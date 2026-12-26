@tool
class_name VoxelDestructibleVolume
extends RefCounted

## VoxelStack Studio v1.4.3 — Copy-on-First-Carve Volumetric Destruction + Brick-Graph Structural BFS
##
## - Intact `"destructible": true` buildings share the immutable base `asset_id` (0 extra VRAM, 0 extra OBB DCs!).
## - On the FIRST actual `carve_sphere()` / `carve_aabb()`, lazily clones part 0 into a per-instance
##   Vulkan-Core mandatory `RGBA8` (`grid_mode = 1`) `Texture3DRD` (air sentinel r <= 254, NEVER 255!)
##   and compact CPU 8x8x8 brick bitmasks (64 bytes/brick, <= 192 KB for 128x128x96!).
## - Queues <= 32^3 sub-box carve jobs into `VoxelRDComputeBaker.queue_brick_carve()` which executes
##   STRICTLY BEFORE Impostor & Shadow Bake inside `_execute_batch_rt()` (0 stale-wall race!).
## - Invalidates BOTH `imp|inst_id|` AND `shd|inst_id|` so sunlight streams through carved holes immediately.
## - Runs 6-neighbor face-connected Brick-Graph BFS from `z == 0` (< 0.08 ms), detaching unsupported
##   floating chunks into `VoxelDebrisRig` + GPU AABB erase!

const BRICK_DIM := 8
const MAX_SUBBOX_DIM := 32
const _VsvoxLoader := preload("VsvoxLoader.gd")

var _rig: Node = null
var _batch: Node = null
var _env_module: Node = null
var _instances: Dictionary = {} # ent_id -> instance state dict


func _init(rig_node: Node = null, batch_node: Node = null, env_node: Node = null) -> void:
	_rig = rig_node
	_batch = batch_node if batch_node != null else (rig_node.get("batch") if rig_node != null else null)
	_env_module = env_node if env_node != null else (rig_node.call("get_environment_module") if (rig_node != null and rig_node.has_method("get_environment_module")) else null)


func set_environment_module(env_node: Node) -> void:
	_env_module = env_node


func is_cloned(ent_id: String) -> bool:
	return _instances.has(ent_id)


func get_active_clone_count() -> int:
	return _instances.size()


func get_instance_state(ent_id: String) -> Dictionary:
	return _instances.get(ent_id, {})


func get_total_brick_ram_bytes() -> int:
	var tot: int = 0
	for st in _instances.values():
		var bm: PackedByteArray = st.get("brick_bits", PackedByteArray())
		tot += bm.size()
	return tot


func release_instance(ent_id: String) -> void:
	if not _instances.has(ent_id):
		return
	var st: Dictionary = _instances[ent_id]
	var inst_id: String = str(st["inst_id"])
	if _batch != null and is_instance_valid(_batch):
		if _batch.has_method("unregister_destructible_clone"):
			_batch.call("unregister_destructible_clone", inst_id)
		var baker = _batch.get("rd_baker")
		if baker != null and st.has("destr_tex_state") and baker.has_method("free_destructible_volume"):
			baker.call("free_destructible_volume", st["destr_tex_state"])
	_instances.erase(ent_id)


func clear() -> void:
	var keys: Array = _instances.keys().duplicate()
	for k in keys:
		release_instance(str(k))
	_instances.clear()


## Convert any part's RG8 or RGBA8 ImageTexture3D into Vulkan-Core mandatory RGBA8 bytes (air r <= 254, NEVER 255!)
## AND populate 64 B/brick (8x8x8) CPU occupancy bitmasks simultaneously.
static func _extract_rgba8_and_bricks(part: Dictionary, source_path: String = "", part_idx: int = 0) -> Dictionary:
	var dims: Vector3i = part["grid_size"]
	var W: int = dims.x
	var D: int = dims.y
	var Z: int = dims.z
	var gm: int = int(part.get("grid_mode", 0))
	var ch: int = 2 if gm == 0 else 4
	var total_vox: int = W * D * Z
	var rgba8 := PackedByteArray()
	rgba8.resize(total_vox * 4)

	var bw: int = (W + BRICK_DIM - 1) / BRICK_DIM
	var bd: int = (D + BRICK_DIM - 1) / BRICK_DIM
	var bz: int = (Z + BRICK_DIM - 1) / BRICK_DIM
	var brick_count: int = bw * bd * bz
	var brick_bits := PackedByteArray()
	brick_bits.resize(brick_count * 64)
	brick_bits.fill(0)
	var brick_counts := PackedInt32Array()
	brick_counts.resize(brick_count)
	brick_counts.fill(0)

	# Prefer zero-stall CPU decode from source `.vsvox` (works identically on Vulkan & `--headless`!)
	var raw_bytes := PackedByteArray()
	if not source_path.is_empty():
		var raw_info: Dictionary = _VsvoxLoader.extract_part_raw_grid(source_path, part_idx)
		if not raw_info.is_empty():
			raw_bytes = raw_info["grid_bytes"]
			gm = int(raw_info["grid_mode"])
			ch = 2 if gm == 0 else 4
	var slices: Array = []
	if raw_bytes.size() < total_vox * ch:
		var tex3d = part.get("grid_tex3d", null)
		slices = tex3d.get_data() if (tex3d != null and tex3d.has_method("get_data")) else []

	var use_raw: bool = raw_bytes.size() >= total_vox * ch
	var solid_total: int = 0
	var stride_y: int = W
	var stride_z: int = W * D

	for z in range(Z):
		var sl_bytes := PackedByteArray()
		var has_sl: bool = use_raw
		if not use_raw and z < slices.size() and slices[z] is Image:
			sl_bytes = (slices[z] as Image).get_data()
			has_sl = sl_bytes.size() >= W * D * ch
		var bzi: int = z >> 3
		var lz: int = z & 7
		for y in range(D):
			var byi: int = y >> 3
			var ly: int = y & 7
			var row_off_vox: int = z * stride_z + y * stride_y
			var sl_row_off: int = (row_off_vox if use_raw else (y * W)) * ch
			for x in range(W):
				var o4: int = (row_off_vox + x) * 4
				var is_solid: bool = false
				if has_sl:
					var si: int = sl_row_off + x * ch
					if gm == 0:
						var r8: int = raw_bytes[si] if use_raw else sl_bytes[si]
						var g8: int = raw_bytes[si + 1] if use_raw else sl_bytes[si + 1]
						var v16: int = r8 | (g8 << 8)
						if v16 == 0:
							rgba8[o4] = 0; rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0
							is_solid = true
						elif v16 <= 255:
							rgba8[o4] = mini(254, maxi(1, v16))
							rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0
						else:
							var sidx: int = v16 - 256
							rgba8[o4] = 255
							rgba8[o4 + 1] = sidx & 255
							rgba8[o4 + 2] = (sidx >> 8) & 255
							rgba8[o4 + 3] = (sidx >> 16) & 255
							is_solid = true
					else:
						var r8: int = raw_bytes[si] if use_raw else sl_bytes[si]
						if r8 == 0:
							rgba8[o4] = 0; rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0
							is_solid = true
						elif r8 == 255:
							rgba8[o4] = 255
							rgba8[o4 + 1] = raw_bytes[si + 1] if use_raw else sl_bytes[si + 1]
							rgba8[o4 + 2] = raw_bytes[si + 2] if use_raw else sl_bytes[si + 2]
							rgba8[o4 + 3] = raw_bytes[si + 3] if use_raw else sl_bytes[si + 3]
							is_solid = true
						else:
							rgba8[o4] = mini(254, maxi(1, r8))
							rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0
				else:
					rgba8[o4] = 1
				if is_solid:
					solid_total += 1
					var bxi: int = x >> 3
					var bi: int = bxi + bw * (byi + bd * bzi)
					var byte_idx: int = bi * 64 + (lz << 3) + ly
					brick_bits[byte_idx] = brick_bits[byte_idx] | (1 << (x & 7))
					brick_counts[bi] += 1

	return {
		"rgba8": rgba8,
		"brick_bits": brick_bits,
		"brick_counts": brick_counts,
		"brick_dims": Vector3i(bw, bd, bz),
		"solid_total": solid_total,
	}


## Lazy Copy-on-First-Carve cloning of an intact building into its isolated mutable RGBA8 Texture3DRD.
func _ensure_cloned(entity: Dictionary, opts: Dictionary) -> Dictionary:
	var ent_id: String = str(entity.get("id", ""))
	if ent_id.is_empty():
		return {}
	if _instances.has(ent_id):
		return _instances[ent_id]
	if _batch == null or not is_instance_valid(_batch):
		return {}
	var base_aid: String = str(entity.get("base_asset_id", entity.get("asset_id", "")))
	var assets_map: Dictionary = _batch.get("_assets")
	if not assets_map.has(base_aid):
		return {}
	var base_dec: Dictionary = assets_map[base_aid]
	var parts: Array = base_dec.get("parts", [])
	var part_idx: int = clampi(int(opts.get("part_idx", 0)), 0, maxi(0, parts.size() - 1))
	if parts.is_empty():
		return {}
	var p: Dictionary = parts[part_idx]
	var dims: Vector3i = p["grid_size"]
	var ext: Dictionary = _extract_rgba8_and_bricks(p, str(base_dec.get("source_path", "")), part_idx)
	var rgba8: PackedByteArray = ext["rgba8"]

	var inst_id: String = "__destr_%s" % ent_id
	var baker = _batch.get("rd_baker")
	var rd_avail: bool = baker != null and baker.has_method("is_rd_available") and bool(baker.call("is_rd_available"))
	var destr_tex_state: Dictionary = {}
	var cpu_tex3d: ImageTexture3D = null
	var keep_cpu_mirror: bool = (not rd_avail) or bool(opts.get("keep_cpu_mirror", false))

	if rd_avail:
		destr_tex_state = baker.call("register_destructible_volume", dims, rgba8)
	else:
		# Headless CPU fallback ImageTexture3D
		var sls: Array[Image] = []
		var sl_bytes: int = dims.x * dims.y * 4
		sls.resize(dims.z)
		for z in range(dims.z):
			sls[z] = Image.create_from_data(dims.x, dims.y, false, Image.FORMAT_RGBA8, rgba8.slice(z * sl_bytes, (z + 1) * sl_bytes))
		cpu_tex3d = ImageTexture3D.new()
		cpu_tex3d.create(Image.FORMAT_RGBA8, dims.x, dims.y, dims.z, false, sls)

	_batch.call("register_destructible_clone", base_aid, inst_id, part_idx, destr_tex_state, cpu_tex3d)
	entity["base_asset_id"] = base_aid
	entity["asset_id"] = inst_id

	var st := {
		"ent_id": ent_id,
		"base_asset_id": base_aid,
		"inst_id": inst_id,
		"part_idx": part_idx,
		"part_id": str(p["id"]),
		"grid_size": dims,
		"pivot_xyz": p["pivot_xyz"] as Vector3,
		"canonical_dz": float(base_dec.get("canonical_dz", 1.0)),
		"brick_dims": ext["brick_dims"] as Vector3i,
		"brick_bits": ext["brick_bits"] as PackedByteArray,
		"brick_counts": ext["brick_counts"] as PackedInt32Array,
		"destr_tex_state": destr_tex_state,
		"cpu_rgba8": rgba8 if keep_cpu_mirror else PackedByteArray(),
		"debris_seq": 0,
	}
	_instances[ent_id] = st
	return st


## Exact CPU mirror of `rd/voxel_brick_carve.glsl` (4-pass separable L-inf on <=32^3 sub-box)
## used on `--headless` AND for Gate G17 mathematical `df_new <= df_exact` verification!
static func cpu_separable_carve_subbox(
	rgba8: PackedByteArray,
	dims: Vector3i,
	b_min: Vector3i,
	b_size: Vector3i,
	op_mode: int,
	shape_a: Vector4,
	shape_b: Vector4
) -> void:
	var W: int = dims.x; var D: int = dims.y; var Z: int = dims.z
	var hx: int = b_size.x + 2; var hy: int = b_size.y + 2; var hz: int = b_size.z + 2
	var total_h: int = hx * hy * hz
	var d_a := PackedInt32Array(); d_a.resize(total_h)
	var d_b := PackedInt32Array(); d_b.resize(total_h)

	# Pass 0: Carve + Halo Init
	for lz in range(hz):
		var gpz: int = b_min.z - 1 + lz
		for ly in range(hy):
			var gpy: int = b_min.y - 1 + ly
			for lx in range(hx):
				var gpx: int = b_min.x - 1 + lx
				var li: int = lx + hx * (ly + hy * lz)
				var d0: int = 254
				if gpx >= 0 and gpx < W and gpy >= 0 and gpy < D and gpz >= 0 and gpz < Z:
					var in_box: bool = (lx >= 1 and lx <= b_size.x and ly >= 1 and ly <= b_size.y and lz >= 1 and lz <= b_size.z)
					var carved: bool = false
					if in_box:
						if op_mode == 0:
							var dx: float = (float(gpx) + 0.5) - shape_a.x
							var dy: float = (float(gpy) + 0.5) - shape_a.y
							var dz: float = (float(gpz) + 0.5) - shape_a.z
							carved = (dx * dx + dy * dy + dz * dz) <= shape_a.w * shape_a.w
						elif op_mode == 1:
							carved = (
								float(gpx) >= shape_a.x and float(gpx) < shape_b.x
								and float(gpy) >= shape_a.y and float(gpy) < shape_b.y
								and float(gpz) >= shape_a.z and float(gpz) < shape_b.z
							)
					var o4: int = (gpx + W * (gpy + D * gpz)) * 4
					if carved:
						d0 = 254
						rgba8[o4] = 1; rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0
					else:
						var r8: int = rgba8[o4]
						if r8 == 0 or r8 == 255:
							d0 = 0
						elif in_box:
							d0 = 254
						else:
							d0 = clampi(r8, 1, 254)
				d_a[li] = d0

	# Pass 1: 1D X
	for lz in range(hz):
		for ly in range(hy):
			var row_base: int = hx * (ly + hy * lz)
			for lx in range(hx):
				var best: int = 254
				for kx in range(hx):
					var v: int = maxi(d_a[row_base + kx], absi(lx - kx))
					if v < best: best = v
				d_b[row_base + lx] = best

	# Pass 2: 1D Y
	for lz in range(hz):
		var z_base: int = hx * hy * lz
		for lx in range(hx):
			for ly in range(hy):
				var best: int = 254
				for ky in range(hy):
					var v: int = maxi(d_b[z_base + ky * hx + lx], absi(ly - ky))
					if v < best: best = v
				d_a[z_base + ly * hx + lx] = best

	# Pass 3: 1D Z + Writeback inside B only (air strictly in [1..254])
	for iz in range(b_size.z):
		var gpz: int = b_min.z + iz
		if gpz < 0 or gpz >= Z: continue
		var lz: int = iz + 1
		for iy in range(b_size.y):
			var gpy: int = b_min.y + iy
			if gpy < 0 or gpy >= D: continue
			var ly: int = iy + 1
			for ix in range(b_size.x):
				var gpx: int = b_min.x + ix
				if gpx < 0 or gpx >= W: continue
				var lx: int = ix + 1
				if d_a[lx + hx * (ly + hy * lz)] == 0:
					continue
				var best: int = 254
				for kz in range(hz):
					var v: int = maxi(d_a[lx + hx * (ly + hy * kz)], absi(lz - kz))
					if v < best: best = v
				var o4: int = (gpx + W * (gpy + D * gpz)) * 4
				rgba8[o4] = clampi(best, 1, 254)
				rgba8[o4 + 1] = 0; rgba8[o4 + 2] = 0; rgba8[o4 + 3] = 0


## Chunk any grid box [gmin, gmax) into <= 32^3 sub-boxes and queue GPU (or CPU mirror) carve passes.
func _dispatch_chunked_carve(st: Dictionary, gmin: Vector3i, gmax: Vector3i, op_mode: int, shape_a: Vector4, shape_b: Vector4) -> int:
	var dims: Vector3i = st["grid_size"]
	var x0: int = clampi(gmin.x, 0, dims.x)
	var y0: int = clampi(gmin.y, 0, dims.y)
	var z0: int = clampi(gmin.z, 0, dims.z)
	var x1: int = clampi(gmax.x, 0, dims.x)
	var y1: int = clampi(gmax.y, 0, dims.y)
	var z1: int = clampi(gmax.z, 0, dims.z)
	if x0 >= x1 or y0 >= y1 or z0 >= z1:
		return 0

	var baker = _batch.get("rd_baker") if _batch != null else null
	var rd_avail: bool = baker != null and baker.has_method("is_rd_available") and bool(baker.call("is_rd_available"))
	var cpu_buf: PackedByteArray = st["cpu_rgba8"]
	var has_cpu: bool = not cpu_buf.is_empty()
	var queued: int = 0

	var cz: int = z0
	while cz < z1:
		var sz_z: int = mini(MAX_SUBBOX_DIM, z1 - cz)
		var cy: int = y0
		while cy < y1:
			var sz_y: int = mini(MAX_SUBBOX_DIM, y1 - cy)
			var cx: int = x0
			while cx < x1:
				var sz_x: int = mini(MAX_SUBBOX_DIM, x1 - cx)
				var bmin := Vector3i(cx, cy, cz)
				var bsz := Vector3i(sz_x, sz_y, sz_z)
				if rd_avail:
					baker.call("queue_brick_carve", {
						"destr_tex_state": st["destr_tex_state"],
						"box_min": bmin,
						"box_size": bsz,
						"grid_size": dims,
						"frame_z_offset": 0,
						"op_mode": op_mode,
						"shape_a": shape_a,
						"shape_b": shape_b,
					})
				if has_cpu:
					cpu_separable_carve_subbox(cpu_buf, dims, bmin, bsz, op_mode, shape_a, shape_b)
				queued += 1
				cx += MAX_SUBBOX_DIM
			cy += MAX_SUBBOX_DIM
		cz += MAX_SUBBOX_DIM
	return queued


## Exact 6-neighbor face-voxel connectivity test between two adjacent 8x8x8 bricks (8 byte ops, 0 false diagonal ties!).
static func _bricks_face_connected(bits: PackedByteArray, bi_a: int, bi_b: int, axis: int, dir_sign: int) -> bool:
	var off_a: int = bi_a * 64
	var off_b: int = bi_b * 64
	if axis == 2:
		# Z face: z=7 of lower brick vs z=0 of upper brick
		var za: int = 7 if dir_sign > 0 else 0
		var zb: int = 0 if dir_sign > 0 else 7
		var row_a: int = off_a + (za << 3)
		var row_b: int = off_b + (zb << 3)
		for y in range(8):
			if (bits[row_a + y] & bits[row_b + y]) != 0:
				return true
		return false
	elif axis == 1:
		# Y face: y=7 of -Y brick vs y=0 of +Y brick
		var ya: int = 7 if dir_sign > 0 else 0
		var yb: int = 0 if dir_sign > 0 else 7
		for z in range(8):
			if (bits[off_a + (z << 3) + ya] & bits[off_b + (z << 3) + yb]) != 0:
				return true
		return false
	else:
		# X face: bit 7 of -X brick vs bit 0 of +X brick
		var ma: int = 128 if dir_sign > 0 else 1
		var mb: int = 1 if dir_sign > 0 else 128
		for idx in range(64):
			if ((bits[off_a + idx] & ma) != 0) and ((bits[off_b + idx] & mb) != 0):
				return true
		return false


## Run fast Brick-Graph BFS from foundation (`bz == 0`), detaching unsupported floating brick islands!
func _run_brick_graph_bfs_and_detach(st: Dictionary, entity: Dictionary, opts: Dictionary) -> Dictionary:
	var t0_usec: int = Time.get_ticks_usec()
	var bdims: Vector3i = st["brick_dims"]
	var bw: int = bdims.x; var bd: int = bdims.y; var bz: int = bdims.z
	var total_b: int = bw * bd * bz
	var counts: PackedInt32Array = st["brick_counts"]
	var bits: PackedByteArray = st["brick_bits"]

	var visited := PackedByteArray()
	visited.resize(total_b)
	visited.fill(0)

	var queue := PackedInt32Array()
	for byi in range(bd):
		for bxi in range(bw):
			var bi: int = bxi + bw * byi # bz == 0 foundation layer!
			if counts[bi] > 0:
				visited[bi] = 1
				queue.append(bi)

	var head: int = 0
	var bw_bd: int = bw * bd
	while head < queue.size():
		var cur: int = queue[head]
		head += 1
		var bzi: int = cur / bw_bd
		var rem: int = cur - bzi * bw_bd
		var byi: int = rem / bw
		var bxi: int = rem - byi * bw

		# 6 face neighbors
		if bxi + 1 < bw:
			var ni: int = cur + 1
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 0, 1):
				visited[ni] = 1; queue.append(ni)
		if bxi - 1 >= 0:
			var ni: int = cur - 1
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 0, -1):
				visited[ni] = 1; queue.append(ni)
		if byi + 1 < bd:
			var ni: int = cur + bw
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 1, 1):
				visited[ni] = 1; queue.append(ni)
		if byi - 1 >= 0:
			var ni: int = cur - bw
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 1, -1):
				visited[ni] = 1; queue.append(ni)
		if bzi + 1 < bz:
			var ni: int = cur + bw_bd
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 2, 1):
				visited[ni] = 1; queue.append(ni)
		if bzi - 1 >= 0:
			var ni: int = cur - bw_bd
			if visited[ni] == 0 and counts[ni] > 0 and _bricks_face_connected(bits, cur, ni, 2, -1):
				visited[ni] = 1; queue.append(ni)

	var bfs_ms: float = float(Time.get_ticks_usec() - t0_usec) / 1000.0

	# Group unvisited non-empty bricks into connected detached islands & greedily merge runs along X/Y/Z!
	var detached_bricks: int = 0
	var detached_islands: int = 0
	var sub_boxes_erased: int = 0
	var debris_ids: Array[String] = []
	var dims: Vector3i = st["grid_size"]
	var piv: Vector3 = st["pivot_xyz"]
	var can_dz: float = float(st["canonical_dz"])
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var ent_pos: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var ent_q: Quaternion = (entity.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()

	for bi in range(total_b):
		if counts[bi] <= 0 or visited[bi] != 0:
			continue
		detached_islands += 1
		var isl_q := PackedInt32Array([bi])
		visited[bi] = 2
		var ih: int = 0
		var imin := Vector3i(dims.x, dims.y, dims.z)
		var imax := Vector3i(0, 0, 0)
		var isl_vox: int = 0
		var isl_set: Dictionary = {}

		while ih < isl_q.size():
			var cbi: int = isl_q[ih]
			ih += 1
			var c_z: int = cbi / bw_bd
			var c_r: int = cbi - c_z * bw_bd
			var c_y: int = c_r / bw
			var c_x: int = c_r - c_y * bw
			isl_set[Vector3i(c_x, c_y, c_z)] = true
			isl_vox += counts[cbi]
			detached_bricks += 1
			imin.x = mini(imin.x, c_x * BRICK_DIM)
			imin.y = mini(imin.y, c_y * BRICK_DIM)
			imin.z = mini(imin.z, c_z * BRICK_DIM)
			imax.x = maxi(imax.x, mini(dims.x, (c_x + 1) * BRICK_DIM))
			imax.y = maxi(imax.y, mini(dims.y, (c_y + 1) * BRICK_DIM))
			imax.z = maxi(imax.z, mini(dims.z, (c_z + 1) * BRICK_DIM))

			# Clear brick bits immediately
			counts[cbi] = 0
			var boff: int = cbi * 64
			for k in range(64):
				bits[boff + k] = 0

			# Expand 6-connected unvisited neighbors into same island
			for nb_off in [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]:
				var nx: int = c_x + int(nb_off[0])
				var ny: int = c_y + int(nb_off[1])
				var nz: int = c_z + int(nb_off[2])
				if nx >= 0 and nx < bw and ny >= 0 and ny < bd and nz >= 0 and nz < bz:
					var nbi: int = nx + bw * (ny + bd * nz)
					if visited[nbi] == 0 and counts[nbi] > 0:
						visited[nbi] = 2
						isl_q.append(nbi)

		# Fast check: if NO surviving solid brick lies inside [imin..imax), erase entire island AABB in <= 32^3 chunks!
		var has_survivor_inside: bool = false
		var bx_lo: int = imin.x / BRICK_DIM; var bx_hi: int = (imax.x + BRICK_DIM - 1) / BRICK_DIM
		var by_lo: int = imin.y / BRICK_DIM; var by_hi: int = (imax.y + BRICK_DIM - 1) / BRICK_DIM
		var bz_lo: int = imin.z / BRICK_DIM; var bz_hi: int = (imax.z + BRICK_DIM - 1) / BRICK_DIM
		for cz in range(bz_lo, bz_hi):
			for cy in range(by_lo, by_hi):
				for cx in range(bx_lo, bx_hi):
					if counts[cx + bw * (cy + bd * cz)] > 0:
						has_survivor_inside = true
						break
				if has_survivor_inside: break
			if has_survivor_inside: break

		if not has_survivor_inside:
			sub_boxes_erased += _dispatch_chunked_carve(
				st, imin, imax, 1,
				Vector4(float(imin.x), float(imin.y), float(imin.z), 0.0),
				Vector4(float(imax.x), float(imax.y), float(imax.z), 0.0)
			)
		else:
			for bcoord in isl_set.keys():
				var bc: Vector3i = bcoord
				var bx0: int = bc.x * BRICK_DIM; var by0: int = bc.y * BRICK_DIM; var bz0: int = bc.z * BRICK_DIM
				var bx1: int = mini(dims.x, bx0 + BRICK_DIM); var by1: int = mini(dims.y, by0 + BRICK_DIM); var bz1: int = mini(dims.z, bz0 + BRICK_DIM)
				sub_boxes_erased += _dispatch_chunked_carve(
					st, Vector3i(bx0, by0, bz0), Vector3i(bx1, by1, bz1), 1,
					Vector4(float(bx0), float(by0), float(bz0), 0.0),
					Vector4(float(bx1), float(by1), float(bz1), 0.0)
				)

		# Spawn tumbling 6-DOF debris piece into VoxelDebrisRig + voxel rubble burst!
		var ic_g := Vector3(float(imin.x + imax.x) * 0.5, float(imin.y + imax.y) * 0.5, float(imin.z + imax.z) * 0.5)
		var ic_loc := Vector3((ic_g.x - piv.x) * sc, (ic_g.y - piv.y) * sc, (ic_g.z - piv.z) * can_dz * sc)
		var ic_world: Vector3 = ent_pos + (ent_q * ic_loc)
		var env_ref = _env_module
		if env_ref == null and _rig != null and _rig.has_method("get_environment_module"):
			env_ref = _rig.call("get_environment_module")
		if env_ref != null and is_instance_valid(env_ref):
			st["debris_seq"] = int(st["debris_seq"]) + 1
			var d_asset: String = str(opts.get("debris_asset_id", st["base_asset_id"]))
			var d_part: String = str(opts.get("debris_part_id", st["part_id"]))
			var isz_diag: float = Vector3(float(imax.x - imin.x), float(imax.y - imin.y), float(imax.z - imin.z)).length()
			var bld_diag: float = maxf(16.0, Vector3(float(dims.x), float(dims.y), float(dims.z)).length())
			var d_scale: float = clampf((isz_diag / bld_diag) * sc * 0.65, 0.14, 0.34)
			var out_xy := Vector2(ic_world.x - ent_pos.x, ic_world.y - ent_pos.y)
			if out_xy.length() < 0.5:
				out_xy = Vector2(1.0, 0.35)
			out_xy = out_xy.normalized()
			if env_ref.has_method("spawn_detached_part"):
				var did: String = str(env_ref.call("spawn_detached_part", {
					"id": "%s_chunk_%d" % [str(st["ent_id"]), int(st["debris_seq"])],
					"asset_id": d_asset,
					"part_id": d_part,
					"pos_vs": ic_world,
					"quat_vs": ent_q,
					"vel_vs": Vector3(out_xy.x * 24.0, out_xy.y * 24.0, 26.0),
					"ang_vel_vs": Vector3(3.6, -2.8, 2.4),
					"scale": d_scale,
					"use_team": bool(entity.get("use_team", false)),
					"team_color": entity.get("team_color", Color(0.45, 0.44, 0.42)),
					"damage_level": 1.0,
					"cover_radius": maxf(4.0, isz_diag * 0.25),
					"register_cover_on_rest": bool(opts.get("register_cover_on_rest", true)),
				}))
				debris_ids.append(did)
			var fow_vis_ok: bool = true
			if _rig != null and is_instance_valid(_rig) and _rig.has_method("get_fog_of_war"):
				var fow_ref = _rig.call("get_fog_of_war")
				if fow_ref != null and not bool(fow_ref.call("is_visible", ic_world.x, ic_world.y)):
					fow_vis_ok = false
			if fow_vis_ok and env_ref.has_method("spawn_particles"):
				env_ref.call("spawn_particles", {
					"count": clampi(14 + isl_vox / 24, 14, 48),
					"pos_vs": ic_world,
					"speed": 28.0, "spread_z": 36.0, "life": 1.4, "size": 2,
					"color": Color(0.44, 0.42, 0.39, 1.0),
				})

	return {
		"detached_bricks": detached_bricks,
		"detached_islands": detached_islands,
		"sub_boxes_erased": sub_boxes_erased,
		"debris_ids": debris_ids,
		"bfs_ms": bfs_ms,
	}


func _invalidate_instance_atlases(inst_id: String) -> void:
	if _batch == null or not is_instance_valid(_batch):
		return
	var imp_lru = _batch.get("impostor_lru")
	var shd_lru = _batch.get("shadow_lru")
	if imp_lru != null:
		imp_lru.call("invalidate_prefix", "imp|%s|" % inst_id)
	if shd_lru != null:
		shd_lru.call("invalidate_prefix", "shd|%s|" % inst_id)
	var miss_map: Dictionary = _batch.get("_imp_miss_first_frame")
	if miss_map != null:
		var pref := "imp|%s|" % inst_id
		var drop: Array = []
		for mk in miss_map.keys():
			if str(mk).begins_with(pref):
				drop.append(mk)
		for mk in drop:
			miss_map.erase(mk)


## Carve a 3D world-space sphere out of a destructible building (lazy Copy-on-First-Carve + GPU separable DF + BFS collapse!).
func carve_sphere(entity: Dictionary, world_pos_vs: Vector3, radius_vox: float, opts: Dictionary = {}) -> Dictionary:
	var ent_id: String = str(entity.get("id", ""))
	var was_cloned: bool = _instances.has(ent_id)
	var st: Dictionary = _ensure_cloned(entity, opts)
	if st.is_empty():
		return {"ok": false, "voxels_carved": 0}

	var dims: Vector3i = st["grid_size"]
	var piv: Vector3 = st["pivot_xyz"]
	var can_dz: float = maxf(1e-4, float(st["canonical_dz"]))
	var sc: float = maxf(0.05, float(entity.get("scale", 1.0)))
	var ent_pos: Vector3 = entity.get("pos_vs", Vector3.ZERO)
	var ent_q: Quaternion = (entity.get("quat_vs", Quaternion.IDENTITY) as Quaternion).normalized()
	var loc_phys: Vector3 = (ent_q.inverse() * (world_pos_vs - ent_pos)) / sc
	var center_g := Vector3(loc_phys.x + piv.x, loc_phys.y + piv.y, loc_phys.z / can_dz + piv.z)
	var rad_g: float = maxf(1.0, radius_vox / sc)

	var x0: int = clampi(int(floor(center_g.x - rad_g)), 0, dims.x)
	var x1: int = clampi(int(ceil(center_g.x + rad_g)), 0, dims.x)
	var y0: int = clampi(int(floor(center_g.y - rad_g)), 0, dims.y)
	var y1: int = clampi(int(ceil(center_g.y + rad_g)), 0, dims.y)
	var z0: int = clampi(int(floor(center_g.z - rad_g)), 0, dims.z)
	var z1: int = clampi(int(ceil(center_g.z + rad_g)), 0, dims.z)

	# 1. Update CPU 8x8x8 brick bitmasks
	var bdims: Vector3i = st["brick_dims"]
	var bw: int = bdims.x; var bd: int = bdims.y
	var bits: PackedByteArray = st["brick_bits"]
	var counts: PackedInt32Array = st["brick_counts"]
	var r2: float = rad_g * rad_g
	var carved_cnt: int = 0
	for z in range(z0, z1):
		var dz: float = (float(z) + 0.5) - center_g.z
		var bzi: int = z >> 3; var lz: int = z & 7
		for y in range(y0, y1):
			var dy: float = (float(y) + 0.5) - center_g.y
			var byi: int = y >> 3; var ly: int = y & 7
			for x in range(x0, x1):
				var dx: float = (float(x) + 0.5) - center_g.x
				if dx * dx + dy * dy + dz * dz > r2:
					continue
				var bxi: int = x >> 3
				var bi: int = bxi + bw * (byi + bd * bzi)
				var byte_idx: int = bi * 64 + (lz << 3) + ly
				var mask: int = 1 << (x & 7)
				if (bits[byte_idx] & mask) != 0:
					bits[byte_idx] = bits[byte_idx] & (~mask)
					counts[bi] = maxi(0, counts[bi] - 1)
					carved_cnt += 1

	# 2. Queue <= 32^3 chunked GPU sphere carve + separable L-inf recompute (runs BEFORE Bake!)
	var sub_boxes: int = _dispatch_chunked_carve(
		st, Vector3i(x0, y0, z0), Vector3i(x1, y1, z1), 0,
		Vector4(center_g.x, center_g.y, center_g.z, rad_g), Vector4.ZERO
	)

	# 3. Structural Brick-Graph BFS from z == 0 -> detach floating islands into VoxelDebrisRig + GPU erase!
	var bfs_res: Dictionary = {"detached_bricks": 0, "detached_islands": 0, "sub_boxes_erased": 0, "debris_ids": [], "bfs_ms": 0.0}
	if bool(opts.get("enable_structural_bfs", true)):
		bfs_res = _run_brick_graph_bfs_and_detach(st, entity, opts)

	# 4. Invalidate BOTH Impostor AND Sun-Shadow LRU caches for this instance!
	_invalidate_instance_atlases(str(st["inst_id"]))

	return {
		"ok": true,
		"inst_id": str(st["inst_id"]),
		"cloned_now": not was_cloned,
		"voxels_carved": carved_cnt,
		"sub_boxes_queued": sub_boxes + int(bfs_res["sub_boxes_erased"]),
		"detached_bricks": int(bfs_res["detached_bricks"]),
		"detached_islands": int(bfs_res["detached_islands"]),
		"debris_ids": bfs_res["debris_ids"],
		"bfs_ms": float(bfs_res["bfs_ms"]),
		"brick_ram_bytes": bits.size(),
		"total_active_clones": _instances.size(),
	}


## Carve a grid-local AABB `[min_g, max_g)` out of a destructible building (useful for precision breaches & tests!).
func carve_grid_aabb(entity: Dictionary, min_g: Vector3i, max_g: Vector3i, opts: Dictionary = {}) -> Dictionary:
	var ent_id: String = str(entity.get("id", ""))
	var was_cloned: bool = _instances.has(ent_id)
	var st: Dictionary = _ensure_cloned(entity, opts)
	if st.is_empty():
		return {"ok": false, "voxels_carved": 0}

	var dims: Vector3i = st["grid_size"]
	var x0: int = clampi(min_g.x, 0, dims.x)
	var y0: int = clampi(min_g.y, 0, dims.y)
	var z0: int = clampi(min_g.z, 0, dims.z)
	var x1: int = clampi(max_g.x, 0, dims.x)
	var y1: int = clampi(max_g.y, 0, dims.y)
	var z1: int = clampi(max_g.z, 0, dims.z)

	var bdims: Vector3i = st["brick_dims"]
	var bw: int = bdims.x; var bd: int = bdims.y
	var bits: PackedByteArray = st["brick_bits"]
	var counts: PackedInt32Array = st["brick_counts"]
	var carved_cnt: int = 0
	for z in range(z0, z1):
		var bzi: int = z >> 3; var lz: int = z & 7
		for y in range(y0, y1):
			var byi: int = y >> 3; var ly: int = y & 7
			for x in range(x0, x1):
				var bxi: int = x >> 3
				var bi: int = bxi + bw * (byi + bd * bzi)
				var byte_idx: int = bi * 64 + (lz << 3) + ly
				var mask: int = 1 << (x & 7)
				if (bits[byte_idx] & mask) != 0:
					bits[byte_idx] = bits[byte_idx] & (~mask)
					counts[bi] = maxi(0, counts[bi] - 1)
					carved_cnt += 1

	var sub_boxes: int = _dispatch_chunked_carve(
		st, Vector3i(x0, y0, z0), Vector3i(x1, y1, z1), 1,
		Vector4(float(x0), float(y0), float(z0), 0.0),
		Vector4(float(x1), float(y1), float(z1), 0.0)
	)
	var bfs_res: Dictionary = {"detached_bricks": 0, "detached_islands": 0, "sub_boxes_erased": 0, "debris_ids": [], "bfs_ms": 0.0}
	if bool(opts.get("enable_structural_bfs", true)):
		bfs_res = _run_brick_graph_bfs_and_detach(st, entity, opts)
	_invalidate_instance_atlases(str(st["inst_id"]))

	return {
		"ok": true,
		"inst_id": str(st["inst_id"]),
		"cloned_now": not was_cloned,
		"voxels_carved": carved_cnt,
		"sub_boxes_queued": sub_boxes + int(bfs_res["sub_boxes_erased"]),
		"detached_bricks": int(bfs_res["detached_bricks"]),
		"detached_islands": int(bfs_res["detached_islands"]),
		"debris_ids": bfs_res["debris_ids"],
		"bfs_ms": float(bfs_res["bfs_ms"]),
		"brick_ram_bytes": bits.size(),
		"total_active_clones": _instances.size(),
	}
