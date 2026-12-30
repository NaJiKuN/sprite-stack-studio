@tool
extends RefCounted

## VoxelStack Studio v1.5.3 — Gates G19–G20 Headless + G19/G20 Live Vulkan Module

const _VoxelOutlineCompositor := preload("res://voxel_path_b/VoxelOutlineCompositor.gd")
const _VoxelPostFXCompositor := preload("res://voxel_path_b/VoxelPostFXCompositor.gd")
const _VoxelHandback := preload("res://voxel_path_b/VoxelHandbackController.gd")
const _VoxelWorldBatch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://voxel_path_b/ChassisSpringODE.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _G20_SHADER_PATH := "res://sprite_stack.gdshader"
const _G20_TEMP_DIR := "user://_test_g20_path_a_oklab"

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _g19_pending: bool = false
var _g19_stage: int = 0
var _g19_tick: int = 0
var _g19_rig: Control = null
var _g19_terr: MeshInstance3D = null
var _g19_env: Node = null
var _g19_vfx: Node = null
var _g19_img_a: Image = null
var _g19_img_b: Image = null
var _g19_eid_a: Image = null
var _g19_eid_b: Image = null
var _g19_arr: Array = []
var _g19_dict: Dictionary = {}

var _g20_pending: bool = false
var _g20_tick: int = 0
var _g20_vp: SubViewport = null
var _g20_sprite: Sprite2D = null
var _g20_mat: ShaderMaterial = null
var _g20_stack_vp: SubViewport = null
var _g20_stack: Node2D = null
var _g20_color_img: Image = null
var _g20_normal_img: Image = null
var _g20_palette_colors: Array[Color] = [
	Color8(46, 46, 46, 255),
	Color8(140, 140, 140, 255),
	Color8(77, 128, 204, 255),
	Color8(217, 166, 89, 255),
]
var _g20_img_legacy: Image = null
var _g20_img_banded_0: Image = null
var _g20_img_banded_hs: Image = null
var _g20_img_pal_lock: Image = null
var _g20_img_stack_legacy: Image = null
var _g20_img_stack_oklab: Image = null


func _assert_true(cond: bool, msg: String) -> void:
	if _assert_fn.is_valid():
		_assert_fn.call(cond, msg)


static func _dispose_rig(rig: Object, env: Object = null, terr: Object = null, immediate: bool = false) -> void:
	if rig != null and is_instance_valid(rig):
		var dm = rig.get("_destructible")
		if dm != null:
			dm.call("clear")
			dm.set("_rig", null)
			dm.set("_batch", null)
			dm.set("_env_module", null)
			rig.set("_destructible", null)
	var t_ref = terr
	if t_ref == null and rig != null and is_instance_valid(rig):
		t_ref = rig.get("_terrain")
	if env != null and is_instance_valid(env) and env.has_method("cleanup"):
		env.call("cleanup")
	if t_ref != null and is_instance_valid(t_ref) and t_ref.has_method("cleanup_gpu"):
		t_ref.call("cleanup_gpu")
	if rig != null and is_instance_valid(rig):
		var baker = rig.get("rd_baker")
		if baker == null:
			var b = rig.get("batch")
			if b != null and is_instance_valid(b):
				baker = b.get("rd_baker")
		if baker != null and baker.has_method("cleanup"):
			baker.call("cleanup")
		if immediate:
			if rig is Node:
				var rig_n: Node = rig as Node
				if rig_n.get_parent() != null:
					rig_n.get_parent().remove_child(rig_n)
			rig.free()
		else:
			if rig is Node:
				(rig as Node).queue_free()
	if immediate and t_ref != null and is_instance_valid(t_ref) and (t_ref is Node) and (t_ref as Node).get_parent() == null:
		t_ref.free()
	elif (not immediate) and t_ref != null and is_instance_valid(t_ref) and (t_ref is Node) and (t_ref as Node).get_parent() == null:
		(t_ref as Node).queue_free()


func run_headless_gates(assert_fn: Callable, root_node: Node = null) -> void:
	_assert_fn = assert_fn
	_root_node = root_node
	_test_g19_v150_craft_and_compositors_headless()
	_test_g20_path_a_oklab_headless()
	_root_node = null
	_assert_fn = Callable()


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_start_g19_vulkan_live_check()


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	if _g20_pending:
		return _step_g20_vulkan_live_check()
	if _g19_pending:
		return _step_g19_vulkan_live_check()
	return true


func get_handover_metrics() -> Dictionary:
	return {}


func cleanup() -> void:
	_g19_cleanup_vk_rig()
	_g19_img_a = null; _g19_img_b = null; _g19_eid_a = null; _g19_eid_b = null
	_g19_arr.clear(); _g19_dict.clear()
	_g19_pending = false
	if _g20_vp != null and is_instance_valid(_g20_vp):
		_g20_vp.queue_free()
	if _g20_stack_vp != null and is_instance_valid(_g20_stack_vp):
		_g20_stack_vp.queue_free()
	_g20_vp = null; _g20_stack_vp = null; _g20_sprite = null; _g20_stack = null; _g20_mat = null
	_g20_color_img = null; _g20_normal_img = null
	_g20_img_legacy = null; _g20_img_banded_0 = null; _g20_img_banded_hs = null
	_g20_img_pal_lock = null; _g20_img_stack_legacy = null; _g20_img_stack_oklab = null
	_g20_pending = false
	_g20_cleanup_temp_asset()
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()


# ==================== GATE G19 & G20 (v1.5.0 UNIFIED CRAFT, COMPOSITORS, FILMSTRIP & PATH A OKLAB) ====================

static func _g19_default_mat_lut() -> Array[Vector4]:
	var specs := [
		Vector4(0.82, 0.15, 0.05, 0.04), # 0 Matte Armor
		Vector4(0.58, 0.35, 0.25, 0.08), # 1 Painted Steel
		Vector4(0.38, 0.65, 0.78, 0.18), # 2 Brushed Metal
		Vector4(0.16, 0.92, 0.95, 0.32), # 3 Polished Chrome
		Vector4(0.12, 0.90, 0.10, 0.55), # 4 Glass / Canopy
		Vector4(0.92, 0.06, 0.00, 0.02), # 5 Rubber / Treads
		Vector4(0.88, 0.08, 0.00, 0.03), # 6 Concrete / Stone
		Vector4(0.94, 0.04, 0.00, 0.02), # 7 Sand / Dirt
		Vector4(0.78, 0.12, 0.00, 0.05), # 8 Foliage / Organic
		Vector4(0.80, 0.14, 0.00, 0.04), # 9 Wood / Crate
		Vector4(0.20, 0.85, 0.05, 0.45), # 10 Wet / Gloss
		Vector4(0.42, 0.52, 0.12, 0.14), # 11 Ceramic
		Vector4(0.46, 0.55, 0.72, 0.16), # 12 Dark Gunmetal
		Vector4(0.34, 0.72, 0.88, 0.22), # 13 Copper / Brass
		Vector4(0.45, 0.42, 0.05, 0.10), # 14 Hazard / Plastic
		Vector4(0.15, 0.80, 0.00, 0.30), # 15 Energy / Emissive
	]
	var out: Array[Vector4] = []
	for s in specs:
		out.append(s)
	return out


static func _g19_encode_octahedral(n_in: Vector3) -> Vector2:
	var n: Vector3 = n_in.normalized()
	var s: float = absf(n.x) + absf(n.y) + absf(n.z)
	var px: float = n.x / maxf(1e-6, s)
	var py: float = n.y / maxf(1e-6, s)
	if n.z < 0.0:
		var sx: float = 1.0 if px >= 0.0 else -1.0
		var sy: float = 1.0 if py >= 0.0 else -1.0
		var nx: float = (1.0 - absf(py)) * sx
		var ny: float = (1.0 - absf(px)) * sy
		px = nx
		py = ny
	return Vector2(clampf(px * 0.5 + 0.5, 0.0, 1.0), clampf(py * 0.5 + 0.5, 0.0, 1.0))


static func _g19_register_synthetic_asset(
	batch: Node3D,
	asset_id: String,
	dims: Vector3i,
	voxel_fn: Callable,
	opts: Dictionary = {}
) -> Dictionary:
	var W: int = dims.x
	var D: int = dims.y
	var Z: int = dims.z
	var total: int = W * D * Z
	var occ := PackedByteArray(); occ.resize(total); occ.fill(0)
	var cols: Array[Color] = []; cols.resize(total)
	var mats := PackedInt32Array(); mats.resize(total)
	var team_ws := PackedFloat32Array(); team_ws.resize(total)
	var em_ws := PackedFloat32Array(); em_ws.resize(total)
	var custom_norms: Array[Vector3] = []; custom_norms.resize(total)
	var has_custom_norm := PackedByteArray(); has_custom_norm.resize(total); has_custom_norm.fill(0)

	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var v = voxel_fn.call(x, y, z, W, D, Z)
				if v is Dictionary and not (v as Dictionary).is_empty():
					var idx: int = x + W * (y + D * z)
					occ[idx] = 1
					cols[idx] = v.get("color", Color(0.7, 0.7, 0.72, 1.0))
					mats[idx] = int(v.get("mat_id", 2))
					team_ws[idx] = float(v.get("team_w", 0.0))
					em_ws[idx] = float(v.get("em_w", 0.0))
					if v.has("normal"):
						custom_norms[idx] = (v["normal"] as Vector3).normalized()
						has_custom_norm[idx] = 1

	var df := PackedInt32Array(); df.resize(total)
	var is_skin := PackedByteArray(); is_skin.resize(total); is_skin.fill(0)
	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] == 0:
					df[idx] = 255
					continue
				var sk: bool = (
					x == 0 or x == W - 1 or y == 0 or y == D - 1 or z == 0 or z == Z - 1
					or occ[idx - 1] == 0 or occ[idx + 1] == 0
					or occ[idx - W] == 0 or occ[idx + W] == 0
					or occ[idx - W * D] == 0 or occ[idx + W * D] == 0
				)
				if sk:
					is_skin[idx] = 1
				df[idx] = 0

	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] != 0:
					continue
				var dmin: int = 255
				for dz in range(-1, 2):
					var nz: int = z + dz
					if nz < 0 or nz >= Z: continue
					for dy in range(-1, 2):
						var ny: int = y + dy
						if ny < 0 or ny >= D: continue
						for dx in range(-1, 2):
							var nx: int = x + dx
							if nx < 0 or nx >= W: continue
							var nval: int = df[nx + W * (ny + D * nz)]
							if nval + 1 < dmin:
								dmin = nval + 1
				df[idx] = dmin
	for z in range(Z - 1, -1, -1):
		for y in range(D - 1, -1, -1):
			for x in range(W - 1, -1, -1):
				var idx: int = x + W * (y + D * z)
				if occ[idx] != 0:
					continue
				var dmin: int = df[idx]
				for dz in range(-1, 2):
					var nz: int = z + dz
					if nz < 0 or nz >= Z: continue
					for dy in range(-1, 2):
						var ny: int = y + dy
						if ny < 0 or ny >= D: continue
						for dx in range(-1, 2):
							var nx: int = x + dx
							if nx < 0 or nx >= W: continue
							var nval: int = df[nx + W * (ny + D * nz)]
							if nval + 1 < dmin:
								dmin = nval + 1
				df[idx] = dmin

	var grid_bytes := PackedByteArray(); grid_bytes.resize(total * 2); grid_bytes.fill(0)
	var s0_bytes := PackedByteArray()
	var s1_bytes := PackedByteArray()
	var skin_cnt: int = 0
	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] == 0:
					grid_bytes[idx * 2] = clampi(df[idx], 1, 255)
					grid_bytes[idx * 2 + 1] = 0
				elif is_skin[idx] != 0:
					var v16: int = 256 + skin_cnt
					grid_bytes[idx * 2] = v16 & 255
					grid_bytes[idx * 2 + 1] = (v16 >> 8) & 255
					var c: Color = cols[idx]
					s0_bytes.append(clampi(int(round(c.r * 255.0)), 0, 255))
					s0_bytes.append(clampi(int(round(c.g * 255.0)), 0, 255))
					s0_bytes.append(clampi(int(round(c.b * 255.0)), 0, 255))

					var n_v: Vector3
					if has_custom_norm[idx] != 0:
						n_v = custom_norms[idx]
					else:
						var nx_s: float = 0.0; var ny_s: float = 0.0; var nz_s: float = 0.0
						if x == 0 or occ[idx - 1] == 0: nx_s -= 1.0
						if x == W - 1 or occ[idx + 1] == 0: nx_s += 1.0
						if y == 0 or occ[idx - W] == 0: ny_s -= 1.0
						if y == D - 1 or occ[idx + W] == 0: ny_s += 1.0
						if z == 0 or occ[idx - W * D] == 0: nz_s -= 1.0
						if z == Z - 1 or occ[idx + W * D] == 0: nz_s += 1.0
						n_v = Vector3(nx_s, ny_s, nz_s)
						n_v = Vector3(0.0, 0.0, 1.0) if n_v.length_squared() < 1e-4 else n_v.normalized()
					var oct: Vector2 = _g19_encode_octahedral(n_v)
					var tq: int = clampi(int(round(team_ws[idx] * 15.0)), 0, 15)
					var eq: int = clampi(int(round(em_ws[idx] * 15.0)), 0, 15)
					var mq: int = clampi(mats[idx], 0, 15)
					s1_bytes.append(clampi(int(round(oct.x * 255.0)), 0, 255))
					s1_bytes.append(clampi(int(round(oct.y * 255.0)), 0, 255))
					s1_bytes.append((tq << 4) | eq)
					s1_bytes.append(mq << 4)
					skin_cnt += 1

	var slice_imgs: Array[Image] = []
	var sl_stride: int = W * D * 2
	for z in range(Z):
		slice_imgs.append(Image.create_from_data(W, D, false, Image.FORMAT_RG8, grid_bytes.slice(z * sl_stride, (z + 1) * sl_stride)))
	var gtex := ImageTexture3D.new()
	gtex.create(Image.FORMAT_RG8, W, D, Z, false, slice_imgs)

	var rows: int = maxi(1, int(ceil(float(maxi(1, skin_cnt)) / 1024.0)))
	s0_bytes.resize(1024 * rows * 3)
	s1_bytes.resize(1024 * rows * 4)
	var st0 := ImageTexture.create_from_image(Image.create_from_data(1024, rows, false, Image.FORMAT_RGB8, s0_bytes))
	var st1 := ImageTexture.create_from_image(Image.create_from_data(1024, rows, false, Image.FORMAT_RGBA8, s1_bytes))

	var can_dz: float = float(opts.get("canonical_dz", 1.0))
	var piv: Vector3 = opts.get("pivot_xyz", Vector3(float(W) * 0.5, float(D) * 0.5, 0.0))
	var part_id: String = str(opts.get("part_id", asset_id + "-body"))
	var part_dict := {
		"id": part_id,
		"id_hash": part_id.hash(),
		"parent_idx": -1,
		"grid_size": dims,
		"pivot_xyz": piv,
		"attach_xyz": Vector3.ZERO,
		"z_min_phys": -piv.z * can_dz,
		"z_max_phys": (float(Z) - piv.z) * can_dz,
		"base_yaw_deg": 0.0,
		"motion": {"mode": "static", "axis": "z", "direction": 1, "symmetry_period": 1, "speed_deg_s": 0.0, "sweep_deg": 0.0},
		"recoil": {"enabled": false, "distance_px": 0.0, "duration_ms": 0, "fire_mode": "alternate", "rpm": 0},
		"grid_mode": 0,
		"interior_rgb": opts.get("interior_rgb", Color(0.28, 0.30, 0.33, 1.0)),
		"caster_layer_default": int(opts.get("caster_layer", 0)),
		"skin_count": skin_cnt,
		"total_skin_count": skin_cnt,
		"frame_count": 1,
		"frame_bounds": [[0, 0, 0, W, D, Z]],
		"grid_tex3d": gtex,
		"skin_tex0": st0,
		"skin_tex1": st1,
		"slice_count": Z,
		"raw_grid_bytes": grid_bytes,
	}
	var decoded := {
		"version": 1,
		"flags": 0,
		"has_palette_lock": false,
		"has_offline_impostor": false,
		"has_precomputed_df": true,
		"has_true_underside": bool(opts.get("has_true_underside", false)),
		"has_ext_chunks": false,
		"canonical_size": dims,
		"canonical_dz": can_dz,
		"default_elev_deg": 42.8,
		"material_lut": _g19_default_mat_lut(),
		"palette_rgb": PackedVector3Array(),
		"sockets": [],
		"parts": [part_dict],
		"clips": [],
		"clips_by_id": {},
		"socket_deltas": [],
		"socket_delta_map": {},
		"attach_deltas": [],
		"attach_delta_map": {},
		"_part_ids": [part_id],
		"_part_id_set": {part_id: true},
	}
	decoded["_cached_bounds"] = _VoxelWorldBatch3D._compute_asset_bounds(decoded)
	batch._assets[asset_id] = decoded
	batch._ensure_obb_batches(asset_id, decoded)
	return decoded


static func _g19_register_pine_prop(batch: Node3D, asset_id: String = "pine_16") -> Dictionary:
	return _g19_register_synthetic_asset(batch, asset_id, Vector3i(16, 16, 32), func(x: int, y: int, z: int, W: int, D: int, Z: int):
		var dx: float = float(x) + 0.5 - float(W) * 0.5
		var dy: float = float(y) + 0.5 - float(D) * 0.5
		var r2: float = dx * dx + dy * dy
		if z < 6:
			if r2 <= 2.25 * 2.25:
				return {"color": Color(0.42, 0.28, 0.16, 1.0), "mat_id": 9}
			return null
		var t: float = float(z - 6) / float(Z - 6)
		var rad: float = lerpf(6.5, 3.2, t)
		if r2 <= rad * rad:
			return {"color": Color(0.28, 0.64, 0.30, 1.0), "mat_id": 8}
		return null,
		{"pivot_xyz": Vector3(8.0, 8.0, 0.0)}
	)


static func _g19_decode_eid_slot(c: Color) -> int:
	return (int(round(c.r * 255.0)) & 127) | ((int(round(c.g * 255.0)) & 7) << 7)


static func _g19_compute_fg_mae_rgb(img_a: Image, img_b: Image, eid_a: Image, eid_b: Image, target_slot: int = -1) -> Dictionary:
	var w: int = mini(img_a.get_width(), img_b.get_width())
	var h: int = mini(img_a.get_height(), img_b.get_height())
	var acc: float = 0.0
	var n: int = 0
	var both_acc: float = 0.0
	var both_n: int = 0
	for py in range(h):
		for px in range(w):
			var sa: int = _g19_decode_eid_slot(eid_a.get_pixel(px, py))
			var sb: int = _g19_decode_eid_slot(eid_b.get_pixel(px, py))
			var hit_u: bool = ((sa == target_slot) or (sb == target_slot)) if target_slot > 0 else ((sa > 0) or (sb > 0))
			var hit_i: bool = ((sa == target_slot) and (sb == target_slot)) if target_slot > 0 else ((sa > 0) and (sb > 0))
			if hit_u:
				var a: Color = img_a.get_pixel(px, py)
				var b: Color = img_b.get_pixel(px, py)
				var d: float = (absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b)) / 3.0
				acc += d
				n += 1
				if hit_i:
					both_acc += d
					both_n += 1
	return {
		"mae": acc / float(maxi(1, n)),
		"px": n,
		"both_mae": both_acc / float(maxi(1, both_n)),
		"both_px": both_n,
	}


static func _g19_compute_eid_iou(eid_a: Image, eid_b: Image) -> Dictionary:
	var w: int = mini(eid_a.get_width(), eid_b.get_width())
	var h: int = mini(eid_a.get_height(), eid_b.get_height())
	var inter: int = 0
	var uni: int = 0
	var diff_cnt: int = 0
	for py in range(h):
		for px in range(w):
			var ca: Color = eid_a.get_pixel(px, py)
			var cb: Color = eid_b.get_pixel(px, py)
			var sa: int = _g19_decode_eid_slot(ca)
			var sb: int = _g19_decode_eid_slot(cb)
			if sa > 0 or sb > 0:
				uni += 1
				if sa > 0 and sb > 0:
					inter += 1
			if sa != sb:
				diff_cnt += 1
	return {
		"iou": float(inter) / float(maxi(1, uni)),
		"union": uni,
		"inter": inter,
		"diff_px": diff_cnt,
	}


static func _g19_world_to_vp_px(rig: Control, img: Image, wpos: Vector3) -> Vector2i:
	var scr: Vector2 = rig.world_to_screen(wpos)
	var dsz: Vector2 = rig.get_display_size()
	var u: float = clampf(scr.x / maxf(1.0, dsz.x), 0.0, 1.0)
	var v: float = clampf(scr.y / maxf(1.0, dsz.y), 0.0, 1.0)
	return Vector2i(
		clampi(int(round(u * float(img.get_width() - 1))), 0, img.get_width() - 1),
		clampi(int(round(v * float(img.get_height() - 1))), 0, img.get_height() - 1)
	)


static func _g19_lum(c: Color) -> float:
	return c.r * 0.299 + c.g * 0.587 + c.b * 0.114


static func _g19_count_connected_components(eid_img: Image, target_slot: int) -> Dictionary:
	var w: int = eid_img.get_width()
	var h: int = eid_img.get_height()
	var visited := PackedByteArray(); visited.resize(w * h); visited.fill(0)
	var comps: int = 0
	var total_px: int = 0
	var min_x: int = w; var max_x: int = -1
	var min_y: int = h; var max_y: int = -1
	for sy in range(h):
		for sx in range(w):
			var idx: int = sy * w + sx
			if visited[idx] != 0:
				continue
			if _g19_decode_eid_slot(eid_img.get_pixel(sx, sy)) != target_slot:
				continue
			comps += 1
			var q: Array[Vector2i] = [Vector2i(sx, sy)]
			visited[idx] = 1
			while not q.is_empty():
				var p: Vector2i = q.pop_back()
				total_px += 1
				min_x = mini(min_x, p.x); max_x = maxi(max_x, p.x)
				min_y = mini(min_y, p.y); max_y = maxi(max_y, p.y)
				for dy in range(-1, 2):
					for dx in range(-1, 2):
						if dx == 0 and dy == 0: continue
						var nx: int = p.x + dx; var ny: int = p.y + dy
						if nx < 0 or nx >= w or ny < 0 or ny >= h: continue
						var nidx: int = ny * w + nx
						if visited[nidx] == 0 and _g19_decode_eid_slot(eid_img.get_pixel(nx, ny)) == target_slot:
							visited[nidx] = 1
							q.append(Vector2i(nx, ny))
	return {"components": comps, "px": total_px, "min_x": min_x, "max_x": max_x, "min_y": min_y, "max_y": max_y}


static func _g19_light_oshao_only_dict() -> Dictionary:
	return {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}


## ==================== GATE G19-CPU (v1.5.0 CRAFT, OPRT-8, CNS-384, SHAC, COMPOSITORS, IHES, TRAUMA, VFX, FILMSTRIP) ====================
func _test_g19_v150_craft_and_compositors_headless() -> void:
	# 1. OPRT-8 & CNS-384 CPU invariants (from verify_commit_4b)
	var hb := _VoxelHandback.new()
	_assert_true(absf(hb.enter_tilt_rad - deg_to_rad(8.0)) < 1e-6, "G19 OPRT8 enter_tilt_rad must default to 8.0°")
	_assert_true(absf(hb.exit_tilt_rad - deg_to_rad(7.2)) < 1e-6, "G19 OPRT8 exit_tilt_rad must default to 7.2°")
	var dt: float = 1.0 / 60.0
	var s79: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(7.9), 0.0, false, false, true, 0.3)
	_assert_true(int(s79["mode"]) == _VoxelHandback.MODE_IMPOSTOR, "G19 7.9° tilt must stay MODE_IMPOSTOR, got %d" % int(s79["mode"]))
	var s81: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(8.1), 0.0, false, false, true, 0.3)
	_assert_true(int(s81["mode"]) == _VoxelHandback.MODE_RAY_MARCH, "G19 8.1° tilt must enter MODE_RAY_MARCH, got %d" % int(s81["mode"]))
	for _i in range(6):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_HANDBACK_SLEW, "G19 Returning below 7.2° for >=80ms must enter MODE_HANDBACK_SLEW")
	for _i in range(12):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_IMPOSTOR and hb.total_chatter_events == 0, "G19 Must settle to IMPOSTOR with 0 chatter")

	var inv_p: float = 1.0 / 2048.0
	var buf := PackedFloat32Array(); buf.resize(2047)
	var cns_errs: int = 0
	for sx in range(1, 2048):
		buf[sx - 1] = float(0) + float(sx) * inv_p
	for sx in range(1, 2048):
		var v: float = buf[sx - 1]
		if int(floor(v)) != 0 or int(round((v - floor(v)) * 2048.0)) != sx:
			cns_errs += 1
	for k in range(32, 97):
		for sx in range(1, 2048):
			buf[sx - 1] = float(k) + float(sx) * inv_p
		for sx in range(1, 2048):
			var v: float = buf[sx - 1]
			if int(floor(v)) != k or int(round((v - floor(v)) * 2048.0)) != sx:
				cns_errs += 1
	_assert_true(cns_errs == 0, "G19 CNS-384 0.0 ULP INSTANCE_CUSTOM.x check had %d errors" % cns_errs)
	var cns_k0: int = _VoxelWorldBatch3D.encode_cns384_k(0.0, 0.0)
	var cns_kp: int = _VoxelWorldBatch3D.encode_cns384_k(deg_to_rad(11.25), 0.0)
	var cns_kn: int = _VoxelWorldBatch3D.encode_cns384_k(deg_to_rad(-11.25), 0.0)
	_assert_true(cns_k0 == 64, "G19 CNS-384 encode_cns384_k(0.0, 0.0) must be 64, got %d" % cns_k0)
	_assert_true(cns_kp == 96, "G19 CNS-384 encode_cns384_k(+11.25 deg, 0.0) must be 96, got %d" % cns_kp)
	_assert_true(cns_kn == 32, "G19 CNS-384 encode_cns384_k(-11.25 deg, 0.0) must be 32, got %d" % cns_kn)

	var oprt_errs: int = 0
	var boundary_y := [1, 2, 3, 255, 511, 512, 1023, 1024, 1535, 2046, 2047]
	var fbuf := PackedFloat32Array(); fbuf.resize(16)
	for t12 in range(4096):
		var strided_y: int = 1 + ((t12 * 131 + 17) % 2047)
		for bi in range(boundary_y.size()):
			fbuf[bi] = float(t12) + float(boundary_y[bi]) * inv_p
		fbuf[boundary_y.size()] = float(t12) + float(strided_y) * inv_p
		for bi in range(boundary_y.size()):
			var v: float = fbuf[bi]
			if int(floor(v)) != t12 or int(round((v - floor(v)) * 2048.0)) != int(boundary_y[bi]):
				oprt_errs += 1
		var vs: float = fbuf[boundary_y.size()]
		if int(floor(vs)) != t12 or int(round((vs - floor(vs)) * 2048.0)) != strided_y:
			oprt_errs += 1
	for t12_full in [0, 1, 65, 2048, 4095]:
		for sy in range(1, 2048):
			buf[sy - 1] = float(t12_full) + float(sy) * inv_p
		for sy in range(1, 2048):
			var v: float = buf[sy - 1]
			if int(floor(v)) != t12_full or int(round((v - floor(v)) * 2048.0)) != sy:
				oprt_errs += 1
	_assert_true(oprt_errs == 0, "G19 OPRT-8 0.0 ULP INSTANCE_CUSTOM.y check had %d errors" % oprt_errs)

	var q_comp: Quaternion = _VoxelHandback.quat_from_zyx_vs(deg_to_rad(37.0), deg_to_rad(6.5), deg_to_rad(-4.0))
	var t12_comp: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(q_comp, deg_to_rad(37.0), deg_to_rad(25.0))
	_assert_true(t12_comp > 0 and t12_comp <= 4095, "G19 Compound 6.5°/-4.0° tilt12 must be in [1..4095], got %d" % t12_comp)
	var t12_flat: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(Quaternion(Vector3(0, 0, 1), 1.2), 1.2, 0.5)
	_assert_true(t12_flat == 0, "G19 Pure yaw must encode tilt12 == 0, got %d" % t12_flat)

	# 2. SHAC & Wet Lower-Z plumbing + slot10 FX dedup
	var rig_s := _VoxelViewportRig.new()
	_root_node.add_child(rig_s)
	rig_s.ensure_initialized()
	var env_s: Node = rig_s.enable_environment({"water_level_z": 0.0, "grass": false, "particles": false})
	var terr_s := _HeightMapTerrain.new()
	terr_s.build_constant_slope(0.0, 0.0)
	for i in range(terr_s.heights.size()):
		terr_s.heights[i] = 2.0
	terr_s.carve_river_channel(0.0, 28.0, 7.5, 0.0, -999.0)
	rig_s.attach_terrain(terr_s)
	_assert_true(absf(float(terr_s.water_level_z) - 0.0) < 1e-4, "G19 attach_terrain() must sync water_level_z from _env_module")
	_assert_true(terr_s.is_flooded(0.0, 0.0) and not terr_s.is_flooded(0.0, 80.0), "G19 River bed must be flooded after attach_terrain() sync")
	rig_s.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	rig_s.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	rig_s.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig_s.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	var tr_p: Dictionary = rig_s.batch._assets["trooper"]["parts"][0]
	var ml_p: Dictionary = rig_s.batch._assets["mech_walker"]["parts"][0]
	var tr_gsz: Vector3i = tr_p["grid_size"]; var ml_gsz: Vector3i = ml_p["grid_size"]
	var tr_fc: int = int(tr_p["frame_count"]); var ml_fc: int = int(ml_p["frame_count"])
	var tr_fac: int = (32 if (maxi(tr_gsz.x, tr_gsz.y) > 20 or tr_fc <= 8) else 16) if tr_fc > 1 else 48
	var ml_fac: int = (32 if (maxi(ml_gsz.x, ml_gsz.y) > 20 or ml_fc <= 8) else 16) if ml_fc > 1 else 48
	_assert_true(tr_fac == 16 and ml_fac == 32, "G19 SHAC shd_n_fac mismatch: trooper=%d, mech-legs=%d" % [tr_fac, ml_fac])
	var ents_s := [
		{"id": "wet_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, -5.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 80.0, 2.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_fac", "asset_id": "power_factory", "pos_vs": Vector3(-120.0, 0.0, 2.0), "is_static_building": true},
		{"id": "br_tk", "asset_id": "grizzly", "pos_vs": Vector3(30.0, 0.0, 24.0), "on_platform": true},
	]
	rig_s.set_camera(Vector3.ZERO, 0.0, 0.85, 42.8)
	rig_s.render_frame(ents_s, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt, {"simulate_rd_resident": true})
	var s_wet: int = rig_s.batch.get_entity_id_code11("wet_tk") & 1023
	var s_dry: int = rig_s.batch.get_entity_id_code11("dry_tk") & 1023
	var s_fac: int = rig_s.batch.get_entity_id_code11("dry_fac") & 1023
	var s_br: int = rig_s.batch.get_entity_id_code11("br_tk") & 1023
	var fx_img_s: Image = rig_s.batch._entity_fx_img
	_assert_true((int(round(fx_img_s.get_pixel(s_wet, 0).a * 255.0)) & 2) != 0, "G19 Wading tank must set Wet Lower-Z bit 1")
	_assert_true((int(round(fx_img_s.get_pixel(s_dry, 0).a * 255.0)) & 2) == 0 and (int(round(fx_img_s.get_pixel(s_fac, 0).a * 255.0)) & 2) == 0 and (int(round(fx_img_s.get_pixel(s_br, 0).a * 255.0)) & 2) == 0, "G19 Dry/Factory/Bridge must have Wet bit == 0")
	var fake_ent_over: Dictionary = (ents_s[0] as Dictionary).duplicate(false)
	fake_ent_over["hit_flash"] = 1.0
	rig_s.batch._write_entity_fx_for_slot(s_wet, fake_ent_over, terr_s, rig_s.batch._assets["grizzly"])
	_assert_true(fx_img_s.get_pixel(s_wet, 0).r < 0.01, "G19 slot10 FX dedup failed")
	# Verify capture_filmstrip_png() steps cleanly without errors in headless
	var film_calls := [0]
	var film_cb := func(_idx: int, _step_dt: float) -> void:
		film_calls[0] = int(film_calls[0]) + 1
	var _hs_strip: Image = rig_s.capture_filmstrip_png("", film_cb, 6, dt)
	_assert_true(int(film_calls[0]) == 6, "G19 capture_filmstrip_png() must invoke sim_step_fn 6 times even headlessly (got %d)" % int(film_calls[0]))
	_dispose_rig(rig_s, env_s, terr_s, true)

	# 3. Compositors PC bytes & IHES encoding (from verify_commit_4c)
	var pc_out: PackedByteArray = _VoxelOutlineCompositor._pack_outline_pc({
		"width": 480, "height": 270, "outline_mode": 1, "is_reversed_z": true,
		"oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45,
		"mist_density": 0.35, "bloom_eff": 0.75,
	})
	var pc_pfx: PackedByteArray = _VoxelPostFXCompositor._pack_postfx_pc({
		"width": 420, "height": 237, "bloom_eff": 0.75, "depth_span": 3071.0, "hdr_threshold": 1.02,
	})
	_assert_true(pc_out.size() == 112 and pc_pfx.size() == 32, "G19 Compositor PC size mismatch (%d/%d)" % [pc_out.size(), pc_pfx.size()])

	var rig_i := _VoxelViewportRig.new()
	_root_node.add_child(rig_i)
	rig_i.ensure_initialized()
	rig_i.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g19_register_pine_prop(rig_i.batch, "pine_16")
	_g19_register_synthetic_asset(rig_i.batch, "floating_prop", Vector3i(8, 8, 12), func(_x, _y, _z, _W, _D, _Z):
		return {"color": Color(0.3, 0.7, 0.3), "mat_id": 8}, {"pivot_xyz": Vector3(4.0, 4.0, 3.0)})
	rig_i.batch.clear_debug_warnings()
	rig_i.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	rig_i.render_frame([
		{"id": "bad_multi", "asset_id": "grizzly", "pos_vs": Vector3(-30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "bad_float", "asset_id": "floating_prop", "pos_vs": Vector3(30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "ok_pine", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0},
	], {}, dt)
	_assert_true(rig_i.batch.get_debug_warning_count() >= 2, "G19 CPU-IHES expected >=2 warnings")
	var pine_slot: int = rig_i.batch.get_entity_id_code11("ok_pine", false) & 1023
	var fx_i: Image = rig_i.batch.get("_entity_fx_img") if RenderingServer.get_rendering_device() == null else (rig_i.batch.get_entity_fx_texture() as ImageTexture).get_image()
	_assert_true(fx_i != null and pine_slot > 0, "G19 CPU-IHES missing fx_img or pine_slot")
	if fx_i != null:
		var flex_q: int = (int(round(fx_i.get_pixel(pine_slot, 0).a * 255.0)) >> 2) & 7
		var h_q: int = int(round(fx_i.get_pixel(pine_slot, 1).a * 255.0))
		_assert_true(flex_q == 7 and h_q == 64, "G19 CPU-IHES pine flex_q=%d H_q=%d mismatch" % [flex_q, h_q])
	_dispose_rig(rig_i, null, null, true)

	# 4. Trauma + Lockstep 20/60/144Hz + VFX <= 2 DCs + 9/9 sleep
	var hashes: Array[int] = []
	for run_idx in range(4):
		var fps: float = [20.0, 60.0, 144.0, 60.0][run_idx]
		var use_trauma: bool = (run_idx == 3)
		var rig_t := _VoxelViewportRig.new()
		_root_node.add_child(rig_t)
		rig_t.ensure_initialized()
		var terr_t := _HeightMapTerrain.new()
		rig_t.attach_terrain(terr_t)
		var env_t: Node = rig_t.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
		var vfx_t: Node = rig_t.enable_vfx()
		rig_t.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		var ode := _ChassisSpringODE.new()
		ode.pos_xy = Vector2(20.0, 0.0)
		rig_t.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 1.0, 42.8)
		var sim_c0: Vector3 = rig_t.get_render_center_vs()
		vfx_t.spawn_muzzle_flash(Vector3(20, 0, 8))
		vfx_t.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
		vfx_t.spawn_shockwave(Vector3(20, 0, 1))
		vfx_t.spawn_smoke_plume(Vector3(20, 0, 10))
		vfx_t.spawn_shield_pulse(Vector3(20, 0, 8))
		var n_steps: int = int(round(fps * 0.5))
		var dt_r: float = 1.0 / fps
		var saw_vfx_dc: int = 0
		var ents_r: Array = []
		for si in range(n_steps):
			if use_trauma and si == 1:
				rig_t.add_camera_trauma(0.85)
				_assert_true(rig_t.get_trauma_px() != Vector2i.ZERO, "G19 CPU-TRAUMA _trauma_px must be non-zero")
			ode.step_physics(dt_r, Callable(terr_t, "sample_height"), 12.0)
			var ent_r: Dictionary = ode.to_batch_entity("u1", "grizzly", Color(0.2, 0.7, 1.0), true, false, "grizzly-turret", "grizzly-gun-0")
			ents_r = [ent_r]
			var tel_r: Dictionary = rig_t.render_frame(ents_r, {}, dt_r, {"simulate_rd_resident": true})
			saw_vfx_dc = maxi(saw_vfx_dc, int(tel_r.get("draw_calls_vfx", 0)))
			_assert_true(rig_t.get_render_center_vs().distance_to(sim_c0) <= 1e-4, "G19 CPU-TRAUMA sim_center_vs drifted")
			if use_trauma and si == 1:
				_assert_true(rig_t.world_to_screen(Vector3(20, 0, 0)).length() > 1.0 and rig_t.get_entity_hud_rect_px(ent_r, true).size.x > 0.0, "G19 CPU-TRAUMA projection/HUD invalid")
		_assert_true(saw_vfx_dc >= 1 and saw_vfx_dc <= 2, "G19 CPU-VFX DCs=%d must be in 1..2" % saw_vfx_dc)
		for _di in range(45):
			rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
		if use_trauma:
			_assert_true(rig_t.get_trauma() <= 0.001 and rig_t.get_trauma_px() == Vector2i.ZERO, "G19 CPU-TRAUMA decay failed")
		hashes.append(rig_t.compute_lockstep_hash(ents_r, [ode]))
		if run_idx == 1:
			rig_t.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 0.25, 42.8)
			var mid_audit: Dictionary = rig_t.run_scene_audit(ents_r, {}, Callable(terr_t, "sample_height"), {"simulate_rd_resident": true})
			_assert_true(bool(mid_audit["ok"]), "G19 CPU-AUDIT mid-melt failed: %s" % str(mid_audit["issues"]))
			vfx_t.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
			for _mi in range(25):
				rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
			var tel9: Dictionary = rig_t.render_frame(ents_r, {}, dt, {"simulate_rd_resident": true})
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99 and int(tel9["draw_calls_vfx"]) == 0 and int(tel9["draw_calls_total"]) <= 4, "G19 CPU-9/9 VFX sleep failed")
		_dispose_rig(rig_t, env_t, terr_t, true)
	_assert_true(hashes[0] == hashes[1] and hashes[1] == hashes[2] and hashes[2] == hashes[3], "G19 CPU-TRAUMA Lockstep mismatch across 20/60/144Hz+Trauma")
	print("PASS G19-CPU: OPRT8(8.0°/7.2°,0-ULP) | CNS384(0-ULP) | SHAC+Wet+Dedup | Outline112B+PostFX32B | IHES(flex7,H64) | VFX<=2DC | TraumaLockstep(20/60/144Hz)=MATCH | FilmstripHeadless=OK")


## ==================== GATE G20-PathA-CPU (SPRITESTACK2D LINEAR OKLAB SHADER & SYNC) ====================
static func _g20_srgb_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	return (cc / 12.92) if (cc <= 0.04045) else pow((cc + 0.055) / 1.055, 2.4)


static func _g20_rgb_to_oklab(col: Color) -> Vector3:
	var r: float = _g20_srgb_to_linear(col.r)
	var g: float = _g20_srgb_to_linear(col.g)
	var b: float = _g20_srgb_to_linear(col.b)
	var l_lin: float = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
	var m_lin: float = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
	var s_lin: float = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
	var l: float = pow(maxf(l_lin, 0.0), 1.0 / 3.0)
	var m: float = pow(maxf(m_lin, 0.0), 1.0 / 3.0)
	var s: float = pow(maxf(s_lin, 0.0), 1.0 / 3.0)
	return Vector3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	)


func _g20_create_temp_stack_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_G20_TEMP_DIR)
	DirAccess.make_dir_recursive_absolute(dir_abs)
	var col := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	var norm := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	for y in range(8):
		for x in range(8):
			col.set_pixel(x, y, Color8(153, 153, 153, 255))
			norm.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0) if x < 4 else Color(0.9, 0.5, 0.8, 1.0))
	col.save_png(_G20_TEMP_DIR.path_join("hull_color.png"))
	norm.save_png(_G20_TEMP_DIR.path_join("hull_normal.png"))
	var meta := {
		"asset_id": "test_path_a_cube", "canonical_size": [8, 8, 1], "working_size": [8, 8, 1],
		"slice_count": 1, "base_slice_count": 1, "normal_convention": "opengl",
		"palette_lock": {"enabled": false, "palette_id": "test4", "colors": ["#2e2e2e", "#8c8c8c", "#4d80cc", "#d9a659"]},
		"parts": [{"id": "base_hull", "name": "base_hull", "motion_type": "static", "slice_size": [8, 8], "slice_count": 1, "slices_per_frame": 1, "frame_count": 1, "z_offset": 0, "pivot_xy": [4.0, 4.0], "atlas": {"layout": "grid", "cols": 1, "rows": 1, "width": 8, "height": 8, "cell_padding": 0}, "files": {"color": "hull_color.png", "normal": "hull_normal.png"}}],
	}
	var f := FileAccess.open(_G20_TEMP_DIR.path_join("metadata.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify(meta))
	f.close()


func _g20_cleanup_temp_asset() -> void:
	var dir_abs: String = ProjectSettings.globalize_path(_G20_TEMP_DIR)
	if not DirAccess.dir_exists_absolute(dir_abs):
		return
	for fn in ["hull_color.png", "hull_normal.png", "metadata.json"]:
		var p: String = dir_abs.path_join(fn)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	DirAccess.remove_absolute(dir_abs)


func _test_g20_path_a_oklab_headless() -> void:
	_assert_true(FileAccess.file_exists(_G20_SHADER_PATH), "G20-PathA missing shader: " + _G20_SHADER_PATH)
	var shd := ResourceLoader.load(_G20_SHADER_PATH) as Shader
	_assert_true(shd != null, "G20-PathA failed to load sprite_stack.gdshader")
	var ulist: Array = shd.get_shader_uniform_list()
	var unames := {}
	for u in ulist:
		if typeof(u) == TYPE_DICTIONARY:
			unames[str(u.get("name", ""))] = true
	for req in ["normal_tex", "emissive_tex", "team_tex", "use_normal_sun", "sun_dir", "palette_lock_enabled", "palette_count", "palette_rgb", "palette_oklab", "shading_bands", "hue_shift_strength"]:
		_assert_true(unames.has(req), "G20-PathA missing uniform: " + req)
	var code: String = shd.code
	_assert_true(code.find("uniform int shading_bands = 0;") >= 0 and code.find("uniform float hue_shift_strength = 0.0;") >= 0, "G20-PathA shader defaults mismatch")
	_assert_true(code.find("srgb_to_linear_c") >= 0 and code.find("rgb_to_oklab") >= 0 and code.find("linear_to_srgb_c") >= 0 and code.find("oklab_to_srgb") >= 0, "G20-PathA missing Oklab helpers")
	_assert_true(code.find("hue_shift_strength > 0.001 || shading_bands > 1") >= 0, "G20-PathA missing zero-drift gate")
	var idx_oklab_out: int = code.find("oklab_to_srgb(")
	var idx_pal_lock: int = code.find("if (palette_lock_enabled")
	_assert_true(idx_oklab_out >= 0 and idx_pal_lock > idx_oklab_out, "G20-PathA oklab_to_srgb MUST precede palette_lock_enabled")

	_g20_create_temp_stack_asset()
	var stack: Node2D = _SpriteStack2D.new()
	_assert_true(stack.shading_bands == 0 and is_zero_approx(stack.hue_shift_strength), "G20-PathA SpriteStack2D defaults mismatch")
	var err: Error = stack.load_manifest(_G20_TEMP_DIR.path_join("metadata.json"))
	_assert_true(err == OK and stack._parts.size() == 1, "G20-PathA SpriteStack2D.load_manifest failed")
	if stack._parts.size() == 1:
		var mat: ShaderMaterial = stack._parts[0]["material"]
		stack.shading_bands = 5; stack.hue_shift_strength = 0.40
		_assert_true(int(mat.get_shader_parameter("shading_bands")) == 5 and absf(float(mat.get_shader_parameter("hue_shift_strength")) - 0.40) < 1e-5, "G20-PathA uniform sync failed")
		stack.shading_bands = 99; stack.hue_shift_strength = 2.5
		_assert_true(stack.shading_bands == 8 and is_equal_approx(stack.hue_shift_strength, 1.0), "G20-PathA upper clamp failed")
		stack.shading_bands = -3; stack.hue_shift_strength = -0.5
		_assert_true(stack.shading_bands == 0 and is_zero_approx(stack.hue_shift_strength), "G20-PathA lower clamp failed")
	stack.free()
	_g20_cleanup_temp_asset()
	print("PASS G20-PathA-CPU: %d uniforms | defaults=(0, 0.0) | sRGB order | SpriteStack2D clamp & sync=OK" % ulist.size())


## ==================== LIVE VULKAN G19 STAGES (1..12) ====================
func _g19_cleanup_vk_rig() -> void:
	_dispose_rig(_g19_rig, _g19_env, _g19_terr, false)
	_g19_rig = null; _g19_terr = null; _g19_env = null; _g19_vfx = null


func _g19_make_vk_rig(with_env: Dictionary = {}) -> void:
	_g19_cleanup_vk_rig()
	_g19_rig = _VoxelViewportRig.new()
	_root_node.add_child(_g19_rig)
	_g19_rig.ensure_initialized()
	_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g19_rig.size = Vector2(1280.0, 720.0)
	_g19_rig.enable_texel_snap = true
	_g19_terr = _HeightMapTerrain.new()
	_g19_terr.build_constant_slope(0.0, 0.0)
	_g19_rig.attach_terrain(_g19_terr)
	if not with_env.is_empty():
		_g19_env = _g19_rig.enable_environment(with_env)
	_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g19_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g19_rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	_g19_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")
	_g19_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")


func _start_g19_vulkan_live_check() -> void:
	_g19_pending = true
	_g19_start_vk_stage(1)


func _g19_start_vk_stage(st: int) -> void:
	_g19_cleanup_vk_rig()
	_g19_stage = st
	_g19_tick = 0
	_g19_img_a = null; _g19_img_b = null
	_g19_eid_a = null; _g19_eid_b = null
	_g19_arr.clear()
	_g19_dict.clear()
	if st == 1:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.55, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "oprt_hull", Vector3i(16, 24, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.54, 0.57, 0.60), "mat_id": 0, "normal": n}
		, {"pivot_xyz": Vector3(8.0, 12.0, 0.0)})
	elif st == 2:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.8, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "cns_bevel", Vector3i(16, 16, 16), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.55, 0.58, 0.62), "mat_id": 0, "normal": Vector3(0.7, 0.7, 0.25).normalized()})
		_g19_register_synthetic_asset(_g19_rig.batch, "cns_cyl", Vector3i(22, 22, 14), func(x, y, _z, _W, _D, _Z):
			var dx: float = float(x) + 0.5 - 11.0
			var dy: float = float(y) + 0.5 - 11.0
			if dx * dx + dy * dy > 100.0:
				return {}
			return {"color": Color(0.46, 0.49, 0.53), "mat_id": 2, "normal": Vector3(0.75, 0.30, 0.59).normalized()}
		, {"pivot_xyz": Vector3(11.0, 11.0, 0.0)})
	elif st == 3:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_metal2", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 2, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_concrete6", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 6, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6})
	elif st == 4:
		_g19_make_vk_rig()
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.5, 42.8)
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_exposed", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if x == 0: n = Vector3(-1, 0, 0)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.78, 0.78, 0.78), "mat_id": 6, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_cavity_em", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 5 and x <= 10 and y >= 8 and z >= 2 and z <= 13:
				if y >= 14 and z <= 8:
					return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
				if x >= 6 and x <= 9 and y >= 11 and y <= 13 and z >= 2 and z <= 7:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_cavity_team", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 6 and x <= 9 and y >= 8 and z >= 2 and z <= 13:
				return {}
			if y == 7 and x >= 6 and x <= 9 and z >= 2 and z <= 13:
				return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 0.0}
			return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 1.0})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_destr", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x == 0 and y == 0 and z == 0:
				return {"color": Color(1.0, 0.0, 1.0), "mat_id": 15, "em_w": 1.0}
			if x >= 6 and x <= 9 and y >= 4 and y <= 6 and z >= 6 and z <= 9:
				if y == 4:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.62, 0.62, 0.62), "mat_id": 6})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_roof_dz05", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 14: return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
			if z == 15: return {}
			if z >= 11 and z <= 13: return {"color": Color(1.0, 0.0, 0.0), "mat_id": 15, "em_w": 1.0}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
		_g19_register_synthetic_asset(_g19_rig.batch, "hcr_roof_ctrl", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 15: return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
	elif st == 5:
		_g19_make_vk_rig()
		_g19_terr.set_water_level(-999.0)
		for i in range(_g19_terr.heights.size()):
			_g19_terr.heights[i] = 2.0
		_g19_terr.carve_river_channel(-32.0, 26.0, 9.5, 0.0, 0.0)
		_g19_terr.add_platform({"id": "br4b", "min_xy": Vector2(-48.0, -56.0), "max_xy": Vector2(48.0, -8.0), "deck_z": 24.0, "is_overhang": true})
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": false})
		var face_n_fn := func(x: int, y: int, z: int, W: int, D: int, Z: int) -> Vector3:
			if z == Z - 1: return Vector3(0, 0, 1)
			if x == 0: return Vector3(-1, 0, 0)
			if x == W - 1: return Vector3(1, 0, 0)
			if y == 0: return Vector3(0, -1, 0)
			if y == D - 1: return Vector3(0, 1, 0)
			return Vector3(0, 0, -1)
		_g19_register_synthetic_asset(_g19_rig.batch, "leaf_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "leaf_14vox", Vector3i(16, 16, 14), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "glass_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.88), "mat_id": 4, "normal": face_n_fn.call(x, y, z, W, D, Z)})
		_g19_register_synthetic_asset(_g19_rig.batch, "visor_hdr", Vector3i(12, 12, 12), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.0, 1.0, 1.0), "mat_id": 15, "em_w": 0.4})
		_g19_register_synthetic_asset(_g19_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)


func _step_g19_vulkan_live_check() -> bool:
	_g19_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.58}
	var done: bool = false
	match _g19_stage:
		1: return _g19_step_vk_oprt8(dt, light)
		2: return _g19_step_vk_cns384(dt, light)
		3: return _g19_step_vk_gwmbg(dt, light)
		4: return _g19_step_vk_mdfhcr(dt, light)
		5: return _g19_step_vk_shac_stam_wet_hdr(dt, light)
		6: done = _g19_step_vk_stage6_ihes()
		7: done = _g19_step_vk_stage7_oshao_oscs_oped_mist_g8()
		8: done = _g19_step_vk_stage8_bloom_odd_and_9_9()
		9: done = _g19_step_vk_stage9_caustics_sparks_vfx()
		10: done = _g19_step_vk_stage10_trauma()
		11: done = _g19_step_vk_stage11_v150_showcase_filmstrip_gwmbg_gpu()
		12:
			if _g19_tick >= 2:
				_g19_pending = false
				_g20_start_vulkan_live_check()
			return false
	if done:
		_g19_start_vk_stage(_g19_stage + 1)
	return false


func _g19_step_vk_oprt8(dt: float, light: Dictionary) -> bool:
	var make_100 := func(tilted: bool) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var p_deg: float = 6.5 if tilted else 0.0
		var r_deg: float = -4.0 if tilted else 0.0
		for i in range(100):
			var col: int = i % 10; var row: int = i / 10
			var wx: float = -180.0 + float(col) * 40.0
			var wy: float = -150.0 + float(row) * 34.0
			var yaw_i: float = float((i * 5) % 48) * (TAU / 48.0)
			var qi: Quaternion = _VoxelHandback.quat_from_zyx_vs(yaw_i, deg_to_rad(p_deg), deg_to_rad(r_deg))
			out.append({"id": ("oprt_%d" if tilted else "oprt_f_%d") % i, "asset_id": "grizzly", "pos_vs": Vector3(wx, wy, 0.0), "quat_vs": qi, "scale": 1.0})
		return out
	if _g19_tick == 1:
		_g19_rig.batch.impostor_lru.max_bake_cells_per_frame = 256
		_g19_rig.batch.impostor_lru.max_bake_ms_per_frame = 500.0
	elif _g19_tick == 3:
		_g19_rig.batch.impostor_lru.max_bake_cells_per_frame = 8
		_g19_rig.batch.impostor_lru.max_bake_ms_per_frame = 1.5
	if _g19_tick <= 8:
		var ents: Array[Dictionary] = make_100.call(true)
		var tel: Dictionary = _g19_rig.render_frame(ents, light, dt, {"force_raymarch": (_g19_tick >= 6), "enable_icon_melt": false})
		if _g19_tick == 3:
			_g19_arr.append(int(tel["imp_lru_bakes"]))
		elif _g19_tick == 4:
			var delta_bakes: int = int(tel["imp_lru_bakes"]) - int(_g19_arr[0])
			_assert_true(int(tel["parts_impostor"]) == 300 and int(tel["parts_raymarch"]) == 0, "G-OPRT8 expected 300/0 imp/rm")
			_assert_true(delta_bakes == 0, "G-OPRT8 steady state expected 0 new bakes on tick 4, got %d" % delta_bakes)
		elif _g19_tick == 5:
			_assert_true(int(tel["parts_impostor"]) == 300 and int(tel["parts_raymarch"]) == 0, "G-OPRT8 tick 5 must be pure Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 7:
			_assert_true(int(tel["parts_raymarch"]) == 300 and int(tel["parts_impostor"]) == 0, "G-OPRT8 tick 7 must be pure OBB")
		elif _g19_tick == 8:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
			var fg_res: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b)
			var iou_res: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_eid_b)
			_assert_true(int(fg_res["both_px"]) > 5000 and float(iou_res["iou"]) >= 0.97, "G-OPRT8 IoU=%.4f (<0.97)" % float(iou_res["iou"]))
			_g19_arr.append({"tilt_both_mae": float(fg_res["both_mae"]), "tilt_iou": float(iou_res["iou"])})
		return false
	elif _g19_tick <= 14:
		var flat_ents: Array[Dictionary] = make_100.call(false)
		var tel_f: Dictionary = _g19_rig.render_frame(flat_ents, light, dt, {"force_raymarch": (_g19_tick >= 12), "enable_icon_melt": false})
		if _g19_tick == 11:
			_assert_true(int(tel_f["parts_impostor"]) == 300, "G-OPRT8 flat baseline must be pure Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 14:
			_assert_true(int(tel_f["parts_raymarch"]) == 300, "G-OPRT8 flat baseline OBB compare must be pure OBB")
			var fg_flat: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_rig.main_viewport.get_texture().get_image(), _g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			var inc_delta: float = float(_g19_arr[1]["tilt_both_mae"]) - float(fg_flat["both_mae"])
			_assert_true(inc_delta < 0.012, "G-OPRT8 incremental tilt delta=%.5f must be < 0.012" % inc_delta)
			_g19_arr[1]["inc_delta"] = inc_delta
		return false
	elif _g19_tick <= 20:
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		var hull_ent := [{"id": "oh0", "asset_id": "oprt_hull", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(6.5), deg_to_rad(-4.0))}]
		var tel_h: Dictionary = _g19_rig.render_frame(hull_ent, light, dt, {"force_raymarch": (_g19_tick >= 18), "enable_icon_melt": false})
		if _g19_tick == 17:
			_assert_true(int(tel_h["parts_impostor"]) == 1 and int(tel_h["parts_raymarch"]) == 0, "G-OPRT8 oprt_hull must render Impostor")
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		elif _g19_tick == 20:
			_assert_true(int(tel_h["parts_raymarch"]) == 1, "G-OPRT8 oprt_hull OBB compare must render OBB")
			var fg_h: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_rig.main_viewport.get_texture().get_image(), _g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			var iou_h: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_rig.entity_id_viewport.get_texture().get_image())
			_assert_true(int(fg_h["px"]) > 200 and float(fg_h["both_mae"]) < 0.018 and float(fg_h["mae"]) < 0.018, "G-OPRT8 oprt_hull MAE=%.5f must be < 0.018" % float(fg_h["mae"]))
			_assert_true(float(iou_h["iou"]) >= 0.97, "G-OPRT8 oprt_hull EID IoU=%.4f must be >= 0.97" % float(iou_h["iou"]))
			var e79 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(7.9), 0.0)}]
			for _k in range(2): _g19_rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var t79: Dictionary = _g19_rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var e81 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(8.1), 0.0)}]
			var t81: Dictionary = _g19_rig.render_frame(e81, light, dt, {"enable_icon_melt": false})
			_assert_true(int(t79["parts_impostor"]) == 3 and int(t81["parts_raymarch"]) == 3, "G-OPRT8 7.9°->8.1° transition failed")
			print("PASS G-OPRT8-VK: 300/300 Impostor 6.5°/-4° | 0 steady bakes | IoU=%.4f | inc_delta=%.5f | hull_MAE=%.5f | 7.9->8.1=OK" % [
				float(_g19_arr[1]["tilt_iou"]), float(_g19_arr[1]["inc_delta"]), float(fg_h["mae"])
			])
			_g19_start_vk_stage(2)
	return false


func _g19_step_vk_cns384(dt: float, light: Dictionary) -> bool:
	var make_cns := func(deg: float) -> Array:
		return [
			{"id": "cns_t", "asset_id": "grizzly", "pos_vs": Vector3(-24.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "part_poses": {"grizzly-turret": {"yaw_rad": deg_to_rad(deg)}}},
			{"id": "cns_b", "asset_id": "cns_bevel", "pos_vs": Vector3(24.0, 0.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(deg))},
		]
	if _g19_tick <= 3:
		for a in [0.0, 3.5, 3.6, 3.7, 3.8, 7.5]:
			_g19_rig.render_frame(make_cns.call(a), light, dt)
		return false
	if _g19_tick == 4:
		_g19_rig.render_frame(make_cns.call(3.60), light, dt)
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(3.80), light, dt)
	elif _g19_tick == 6:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(3.70), light, dt)
	elif _g19_tick == 7:
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		_g19_rig.render_frame(make_cns.call(0.0), light, dt)
	elif _g19_tick == 8:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_rig.render_frame(make_cns.call(7.5), light, dt)
	elif _g19_tick == 9:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		_g19_rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
	elif _g19_tick == 10:
		var tel_c0: Dictionary = _g19_rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
		_assert_true(int(tel_c0["parts_impostor"]) == 1, "G-CNS384 cyl_0 must be Impostor")
	elif _g19_tick == 11:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_arr.append(_g19_rig.entity_id_viewport.get_texture().get_image())
		var tel_35_i: Dictionary = _g19_rig.render_frame([{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt)
		_assert_true(int(tel_35_i["parts_impostor"]) == 1 and int(tel_35_i["parts_raymarch"]) == 0, "G-CNS384 3.5° cns_cyl must render Impostor")
	elif _g19_tick == 12:
		_g19_arr.append(_g19_rig.main_viewport.get_texture().get_image())
		_g19_arr.append(_g19_rig.entity_id_viewport.get_texture().get_image())
		var tel_35_o: Dictionary = _g19_rig.render_frame([{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}, dt, {"force_raymarch": true})
		_assert_true(int(tel_35_o["parts_raymarch"]) == 1, "G-CNS384 3.5° OBB compare must render OBB")
	elif _g19_tick == 13:
		var img_obb: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_obb: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var slot_b: int = _g19_rig.batch.get_entity_id_code11("cns_b") & 1023
		var sum_36: float = 0.0; var sum_38: float = 0.0; var sum_0: float = 0.0; var sum_75: float = 0.0; var shared_n: int = 0
		for py in range(3, _g19_eid_a.get_height() - 3):
			for px in range(3, _g19_eid_a.get_width() - 3):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != slot_b: continue
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px - 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px + 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py - 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py + 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px - 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px + 3, py)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px, py - 3)) == slot_b and _g19_decode_eid_slot(_g19_eid_b.get_pixel(px, py + 3)) == slot_b:
					sum_36 += _g19_lum(_g19_img_a.get_pixel(px, py)); sum_38 += _g19_lum(_g19_img_b.get_pixel(px, py))
					sum_0 += _g19_lum(_g19_arr[0].get_pixel(px, py)); sum_75 += _g19_lum(_g19_arr[1].get_pixel(px, py))
					shared_n += 1
		var pop_36_38: float = absf(sum_36 - sum_38) / float(maxi(1, shared_n))
		var pop_0_75: float = absf(sum_0 - sum_75) / float(maxi(1, shared_n))
		var slot_cyl: int = _g19_rig.batch.get_entity_id_code11("cyl_35") & 1023
		var fg_unrot: Dictionary = _g19_compute_fg_mae_rgb(_g19_arr[2], img_obb, _g19_arr[3], eid_obb, -1)
		var fg_cns: Dictionary = _g19_compute_fg_mae_rgb(_g19_arr[4], img_obb, _g19_arr[5], eid_obb, slot_cyl)
		var mae_cns: float = float(fg_cns["both_mae"]); var mae_unrot: float = float(fg_unrot["both_mae"])
		var eid_chk: Dictionary = _g19_compute_eid_iou(_g19_eid_a, _g19_eid_b)
		var pop_ratio: float = pop_36_38 / maxf(1e-6, pop_0_75)
		_assert_true(shared_n >= 50 and pop_ratio <= 0.20, "G-CNS384 boundary pop reduction failed (ratio=%.3f)" % pop_ratio)
		_assert_true(int(fg_cns["both_px"]) > 200 and mae_cns < 0.008 and mae_cns < 0.40 * mae_unrot, "G-CNS384 cns_cyl MAE=%.5f failed" % mae_cns)
		_assert_true(int(eid_chk["diff_px"]) == 0, "G-CNS384 EntityID diff_px=%d must be 0" % int(eid_chk["diff_px"]))
		print("PASS G-CNS384-VK: pop_reduction=%.1f%% | cns_cyl_MAE=%.5f (<0.008 vs unrot=%.5f) | EID_diff=0" % [
			(1.0 - pop_ratio) * 100.0, mae_cns, mae_unrot
		])
		_g19_start_vk_stage(3)
	return false


func _g19_step_vk_gwmbg(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "cc6", "asset_id": "cube_concrete6", "pos_vs": Vector3(30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "g_mbg", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -36.0, 0.0), "quat_vs": Quaternion.IDENTITY},
	]
	if _g19_tick <= 3:
		_g19_rig.render_frame(ents, light, dt); return false
	if _g19_tick == 4:
		var tel_g4: Dictionary = _g19_rig.render_frame(ents, light, dt)
		_assert_true(int(tel_g4["parts_impostor"]) == 5 and int(tel_g4["parts_raymarch"]) == 0, "G-GWMBG tick 4 must be pure Impostor")
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var slot_m2: int = _g19_rig.batch.get_entity_id_code11("cm2") & 1023
		var slot_c6: int = _g19_rig.batch.get_entity_id_code11("cc6") & 1023
		var max_m2: float = 0.0; var max_c6: float = 0.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				var s10: int = _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py))
				if s10 == slot_m2: max_m2 = maxf(max_m2, _g19_lum(_g19_img_a.get_pixel(px, py)))
				elif s10 == slot_c6: max_c6 = maxf(max_c6, _g19_lum(_g19_img_a.get_pixel(px, py)))
		var p_top_m2: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-30.0, 0.0, 16.0))
		var p_top_c6: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(30.0, 0.0, 16.0))
		var dl_m2: float = max_m2 - _g19_lum(_g19_img_a.get_pixel(p_top_m2.x, p_top_m2.y))
		var dl_c6: float = max_c6 - _g19_lum(_g19_img_a.get_pixel(p_top_c6.x, p_top_c6.y))
		var flat_min: float = 9.0; var flat_max: float = -9.0
		for oy in range(-1, 2):
			for ox in range(-1, 2):
				var lv: float = _g19_lum(_g19_img_a.get_pixel(p_top_m2.x + ox, p_top_m2.y + oy))
				flat_min = minf(flat_min, lv); flat_max = maxf(flat_max, lv)
		_assert_true(dl_m2 >= 0.12 and (flat_max - flat_min) <= 0.002 and dl_c6 <= 0.005, "G-GWMBG edge/flat/concrete failed (m2=%.3f, flat=%.5f, c6=%.5f)" % [dl_m2, flat_max - flat_min, dl_c6])
		_g19_arr.append({"dl_m2": dl_m2, "dl_c6": dl_c6, "flat_var": flat_max - flat_min})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		_g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 6:
		var tel_m2i: Dictionary = _g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
		_assert_true(int(tel_m2i["parts_impostor"]) == 1, "G-GWMBG zoom=1.0 must render Impostor")
	elif _g19_tick == 7:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var tel_m2o: Dictionary = _g19_rig.render_frame([{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_m2o["parts_raymarch"]) == 1, "G-GWMBG OBB compare must render OBB")
	elif _g19_tick == 8:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_m2: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b, _g19_rig.batch.get_entity_id_code11("cm2_10") & 1023)
		_assert_true(int(fg_m2["px"]) > 200 and float(fg_m2["mae"]) < 0.015, "G-GWMBG Impostor vs OBB MAE=%.5f must be < 0.015" % float(fg_m2["mae"]))
		_g19_arr[0]["mae_m2"] = float(fg_m2["mae"])
		_g19_rig.max_viewport_height = 270
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.60, 42.8)
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 9:
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _g19_tick == 10:
		var im_z6i: Image = _g19_rig.main_viewport.get_texture().get_image()
		var ei_z6i: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var sl_z6: int = _g19_rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6i: Vector2i = _g19_world_to_vp_px(_g19_rig, im_z6i, Vector3(0.0, 0.0, 16.0))
		var top_z6i: float = _g19_lum(im_z6i.get_pixel(p_top_z6i.x, p_top_z6i.y))
		var max_z6i: float = 0.0
		for py in range(ei_z6i.get_height()):
			for px in range(ei_z6i.get_width()):
				if _g19_decode_eid_slot(ei_z6i.get_pixel(px, py)) == sl_z6:
					max_z6i = maxf(max_z6i, _g19_lum(im_z6i.get_pixel(px, py)))
		_g19_arr[0]["dl_z6i"] = max_z6i - top_z6i
		_assert_true(_g19_arr[0]["dl_z6i"] <= 0.005, "G-GWMBG zoom=0.60 Impostor boost=%.5f must be <= 0.005" % float(_g19_arr[0]["dl_z6i"]))
		_g19_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt, {"force_raymarch": true})
	elif _g19_tick == 11:
		var im_z6o: Image = _g19_rig.main_viewport.get_texture().get_image()
		var ei_z6o: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var sl_z6o: int = _g19_rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6o: Vector2i = _g19_world_to_vp_px(_g19_rig, im_z6o, Vector3(0.0, 0.0, 16.0))
		var top_z6o: float = _g19_lum(im_z6o.get_pixel(p_top_z6o.x, p_top_z6o.y))
		var max_z6o: float = 0.0
		for py in range(ei_z6o.get_height()):
			for px in range(ei_z6o.get_width()):
				if _g19_decode_eid_slot(ei_z6o.get_pixel(px, py)) == sl_z6o:
					max_z6o = maxf(max_z6o, _g19_lum(im_z6o.get_pixel(px, py)))
		_g19_arr[0]["dl_z6o"] = max_z6o - top_z6o
		_assert_true(_g19_arr[0]["dl_z6o"] <= 0.005, "G-GWMBG zoom=0.60 OBB boost=%.5f must be <= 0.005" % float(_g19_arr[0]["dl_z6o"]))
		_g19_rig.max_viewport_height = 540
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		_g19_rig.render_frame([
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _g19_tick == 12:
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		_g19_rig.render_frame([
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _g19_tick == 13:
		var img_shd: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_top: Vector2i = _g19_world_to_vp_px(_g19_rig, img_shd, Vector3(-30.0, 0.0, 16.0))
		var p_edg: Vector2i = _g19_world_to_vp_px(_g19_rig, img_shd, Vector3(-22.5, 0.0, 15.5))
		var dl_shd: float = absf(_g19_lum(img_shd.get_pixel(p_edg.x, p_edg.y)) - _g19_lum(img_shd.get_pixel(p_top.x, p_top.y)))
		_assert_true(dl_shd <= 0.005, "G-GWMBG shadowed mat_id=2 ΔL=%.5f must be <= 0.005" % dl_shd)
		_g19_arr[0]["dl_shd"] = dl_shd
		_g19_arr[0]["rot_peaks"] = []
		return false
	elif _g19_tick >= 14 and _g19_tick < 62:
		var step_i: int = _g19_tick - 14
		var yaw_s: float = float(step_i) * (TAU / 48.0)
		var rot_ent := [{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), yaw_s)}]
		if _g19_tick == 14:
			for k in range(48):
				_g19_rig.render_frame([{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), float(k) * (TAU / 48.0))}], light, dt)
		var tel_r: Dictionary = _g19_rig.render_frame(rot_ent, light, dt)
		_assert_true(int(tel_r["draw_calls_impostor"]) == 1, "G-GWMBG +0 DCs failed")
		if _g19_tick >= 15:
			var im_r: Image = _g19_rig.main_viewport.get_texture().get_image()
			var ei_r: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var sl_r: int = _g19_rig.batch.get_entity_id_code11("cm2_rot") & 1023
			var pk_l: float = 0.0
			for py in range(ei_r.get_height()):
				for px in range(ei_r.get_width()):
					if _g19_decode_eid_slot(ei_r.get_pixel(px, py)) == sl_r:
						pk_l = maxf(pk_l, _g19_lum(im_r.get_pixel(px, py)))
			(_g19_arr[0]["rot_peaks"] as Array).append(pk_l)
		return false
	elif _g19_tick == 62:
		var peaks: Array = _g19_arr[0]["rot_peaks"]
		var mean_p: float = 0.0
		for v in peaks: mean_p += float(v)
		mean_p /= float(maxi(1, peaks.size()))
		var var_acc: float = 0.0
		for v in peaks: var_acc += (float(v) - mean_p) * (float(v) - mean_p)
		var std_ratio: float = sqrt(var_acc / float(maxi(1, peaks.size()))) / maxf(1e-4, mean_p)
		_assert_true(std_ratio < 0.06, "G-GWMBG 48-step variance=%.4f must be < 0.06" % std_ratio)
		var h1: int = _g19_rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		var h2: int = _g19_rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		_assert_true(h1 == h2, "G-GWMBG Lockstep hash mismatch")
		print("PASS G-GWMBG-VK: mat2_edge=+%.3f | flat=%.5f | conc6=%.5f | shd=%.5f | zoom0.60=(%.5f,%.5f) | 48rot_var=%.2f%% | MAE=%.5f" % [
			float(_g19_arr[0]["dl_m2"]), float(_g19_arr[0]["flat_var"]), float(_g19_arr[0]["dl_c6"]), float(_g19_arr[0]["dl_shd"]), float(_g19_arr[0]["dl_z6i"]), float(_g19_arr[0]["dl_z6o"]), std_ratio * 100.0, float(_g19_arr[0]["mae_m2"])
		])
		_g19_start_vk_stage(4)
	return false


func _g19_step_vk_mdfhcr(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "h_exp", "asset_id": "hcr_exposed", "pos_vs": Vector3(-42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_cav", "asset_id": "hcr_cavity_em", "pos_vs": Vector3(0.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_tm_r", "asset_id": "hcr_cavity_team", "pos_vs": Vector3(42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.95, 0.15, 0.15)},
	]
	if _g19_tick <= 3:
		_g19_rig.render_frame(ents, light, dt); return false
	if _g19_tick == 4:
		var tel_h4: Dictionary = _g19_rig.render_frame(ents, light, dt)
		_assert_true(int(tel_h4["parts_impostor"]) == 3 and int(tel_h4["parts_raymarch"]) == 0, "MDF-HCR tick 4 must be pure Impostor")
	elif _g19_tick == 5:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var p_c: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-42.0, 0.0, 16.0))
		var p_e: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-36.0, -5.0, 16.0))
		var l_c: float = _g19_lum(_g19_img_a.get_pixel(p_c.x, p_c.y)); var l_e: float = _g19_lum(_g19_img_a.get_pixel(p_e.x, p_e.y))
		_assert_true(absf(l_c - l_e) <= 0.002, "MDF-HCR exposed 16^3 corner AO must be 1.0000")
		var slot_cav: int = _g19_rig.batch.get_entity_id_code11("h_cav") & 1023
		var max_br_diff: float = -1.0; var max_lit_r: float = 0.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == slot_cav:
					var col: Color = _g19_img_a.get_pixel(px, py)
					if col.r > 0.40 and col.b - col.r > max_br_diff:
						max_br_diff = col.b - col.r; max_lit_r = col.r
		var p_lip: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(0.0, 7.5, 4.0))
		var lip_r: float = _g19_img_a.get_pixel(p_lip.x, p_lip.y).r
		_assert_true(max_br_diff >= 0.06 and max_lit_r >= lip_r * 0.98, "MDF-HCR hidden cyan reactor B-R=%.4f failed" % max_br_diff)
		_g19_arr.append({"max_br": max_br_diff, "exp_diff": absf(l_c - l_e)})
		var tel_h5: Dictionary = _g19_rig.render_frame(ents, light, dt, {"force_raymarch": true})
		_assert_true(int(tel_h5["parts_raymarch"]) == 3, "MDF-HCR OBB compare must be pure OBB")
	elif _g19_tick == 6:
		_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_hcr: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, _g19_img_b, _g19_eid_a, _g19_eid_b)
		_assert_true(int(fg_hcr["px"]) > 400 and float(fg_hcr["mae"]) < 0.012, "MDF-HCR Impostor vs OBB MAE=%.5f must be < 0.012" % float(fg_hcr["mae"]))
		_g19_arr[0]["mae_hcr"] = float(fg_hcr["mae"])
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 7:
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 8:
		var tel_tr: Dictionary = _g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt)
		_assert_true(int(tel_tr["parts_impostor"]) == 1, "MDF-HCR intra-part team check must render Impostor")
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
	elif _g19_tick == 9:
		var img_blue: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_neutral: Vector2i = _g19_world_to_vp_px(_g19_rig, img_blue, Vector3(0.0, -1.0, 4.5))
		var cr: Color = _g19_img_a.get_pixel(p_neutral.x, p_neutral.y); var cb: Color = img_blue.get_pixel(p_neutral.x, p_neutral.y)
		_assert_true(absf(cr.r - cr.b) < 0.08 and absf(cr.r - cb.r) + absf(cr.g - cb.g) + absf(cr.b - cb.b) <= 0.001, "MDF-HCR intra-part team Impostor delta failed")
		_g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt, {"force_raymarch": true})
	elif _g19_tick == 10:
		var tel_to: Dictionary = _g19_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_to["parts_raymarch"]) == 1, "MDF-HCR intra-part team OBB check must render OBB")
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
	elif _g19_tick == 11:
		var img_blue_o: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_no: Vector2i = _g19_world_to_vp_px(_g19_rig, img_blue_o, Vector3(0.0, -1.0, 4.5))
		var cro: Color = _g19_img_a.get_pixel(p_no.x, p_no.y); var cbo: Color = img_blue_o.get_pixel(p_no.x, p_no.y)
		_assert_true(absf(cro.r - cro.b) < 0.08 and absf(cro.r - cbo.r) + absf(cro.g - cbo.g) + absf(cro.b - cbo.b) <= 0.001, "MDF-HCR intra-part team OBB delta failed")
		_g19_rig.render_frame([{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)}, {"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 12:
		_g19_rig.render_frame([{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)}, {"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)}], light, dt)
	elif _g19_tick == 13:
		var img_rf: Image = _g19_rig.main_viewport.get_texture().get_image()
		var p_rf: Vector2i = _g19_world_to_vp_px(_g19_rig, img_rf, Vector3(-20.0, 0.0, 7.5))
		var p_ct: Vector2i = _g19_world_to_vp_px(_g19_rig, img_rf, Vector3(20.0, 0.0, 7.5))
		var c_rf: Color = img_rf.get_pixel(p_rf.x, p_rf.y); var c_ct: Color = img_rf.get_pixel(p_ct.x, p_ct.y)
		_assert_true(absf(c_rf.r - c_ct.r) + absf(c_rf.g - c_ct.g) + absf(c_rf.b - c_ct.b) <= 0.002, "MDF-HCR canonical_dz=0.5 1-vox solid roof leaked emissive")
		var d_ent := {"id": "d_blk", "asset_id": "hcr_destr", "pos_vs": Vector3(0.0, 0.0, 0.0), "destructible": true}
		_g19_rig.carve_entity_sphere(d_ent, Vector3(0.0, 5.0, 8.0), 4.5)
		_g19_arr[0]["d_ent"] = d_ent
		_g19_rig.render_frame([d_ent], light, dt)
	elif _g19_tick <= 15:
		var tel_di: Dictionary = _g19_rig.render_frame([_g19_arr[0]["d_ent"]], light, dt)
		if _g19_tick == 15:
			_assert_true(int(tel_di["parts_impostor"]) == 1 and int(tel_di["parts_raymarch"]) == 0, "MDF-HCR carved block must render as Impostor")
	elif _g19_tick == 16:
		_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		var tel_do: Dictionary = _g19_rig.render_frame([_g19_arr[0]["d_ent"]], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_do["parts_raymarch"]) == 1, "MDF-HCR carved block OBB compare must be OBB")
	elif _g19_tick == 17:
		var img_d_obb: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_d_obb: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var fg_int: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, img_d_obb, _g19_eid_a, eid_d_obb)
		var mae_int: float = float(fg_int["mae"])
		_assert_true(int(fg_int["px"]) > 200 and mae_int < 0.012, "MDF-HCR 5-ray is_interior MAE=%.5f must be < 0.012" % mae_int)
		var slot_d: int = _g19_rig.batch.get_entity_id_code11("d_blk") & 1023
		var mag_leaks: int = 0; var max_core_br: float = -1.0
		for py in range(_g19_eid_a.get_height()):
			for px in range(_g19_eid_a.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == slot_d:
					var c: Color = _g19_img_a.get_pixel(px, py)
					if c.r - c.g > 0.25 and c.b - c.g > 0.25: mag_leaks += 1
					if c.r > 0.35: max_core_br = maxf(max_core_br, c.b - c.r)
		var p_ctl: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(-2.5, 5.0, 10.0))
		var p_ctr: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(2.5, 5.0, 10.0))
		var corner_asym: float = absf(_g19_lum(_g19_img_a.get_pixel(p_ctl.x, p_ctl.y)) - _g19_lum(_g19_img_a.get_pixel(p_ctr.x, p_ctr.y)))
		_assert_true(mag_leaks == 0 and max_core_br >= 0.06 and corner_asym <= 0.03, "MDF-HCR carved interior validation failed (leaks=%d, br=%.3f, asym=%.4f)" % [mag_leaks, max_core_br, corner_asym])
		print("PASS G-MDFHCR-VK: exposed_ao=0 | cyan_bleed=+%.3f | Imp_vs_OBB=%.5f | team_delta=0 | roof_dz05=0 | 5ray_int_MAE=%.5f" % [
			float(_g19_arr[0]["max_br"]), float(_g19_arr[0]["mae_hcr"]), mae_int
		])
		_g19_start_vk_stage(5)
	return false


func _g19_step_vk_shac_stam_wet_hdr(dt: float, light: Dictionary) -> bool:
	if _g19_tick <= 5:
		_g19_rig.set_camera(Vector3(0.0, -16.0, 0.0), 0.0, 1.0, 42.8)
		var kt_br: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var wade_under_xy := Vector2(0.0, -32.0) + kt_br * 24.0
		var ents_a := [
			{"id": "mw_a", "asset_id": "mech_walker", "pos_vs": Vector3(-56.0, 12.0, 2.0)},
			{"id": "gr_a", "asset_id": "grizzly", "pos_vs": Vector3(56.0, 12.0, 2.0)},
			{"id": "br_a", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -32.0, 0.0), "is_static_building": true, "is_overhang": true},
			{"id": "wade_a", "asset_id": "grizzly", "pos_vs": Vector3(wade_under_xy.x, wade_under_xy.y, -7.5), "quat_vs": Quaternion.IDENTITY},
			{"id": "wade_vis", "asset_id": "grizzly", "pos_vs": Vector3(56.0, -32.0, -5.5), "quat_vs": Quaternion.IDENTITY},
			{"id": "fac_a", "asset_id": "power_factory", "pos_vs": Vector3(-130.0, 28.0, 2.0), "is_static_building": true},
		]
		_g19_rig.render_frame(ents_a, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if (_g19_tick >= 4) else 0.0}, dt)
		if _g19_tick == 3:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 5:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_b = _g19_rig.entity_id_viewport.get_texture().get_image()
			var shd_mask: Image = _g19_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
			var has_sole_shd: bool = false
			if shd_mask != null:
				var sw: int = shd_mask.get_width(); var sh: int = shd_mask.get_height()
				var p_mw: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-56.0, 12.0, 2.0))
				var sx_m: int = clampi(int(float(p_mw.x) / float(_g19_img_b.get_width()) * float(sw)), 8, sw - 9)
				var sy_m: int = clampi(int(float(_g19_img_b.get_height() - 1 - p_mw.y) / float(_g19_img_b.get_height()) * float(sh)), 8, sh - 9)
				for oy in range(-8, 9):
					for ox in range(-8, 9):
						if shd_mask.get_pixel(sx_m + ox, sy_m + oy).r >= 0.75:
							has_sole_shd = true; break
					if has_sole_shd: break
			_assert_true(has_sole_shd, "SHAC mech_walker soles must cast solid ground shadow")
			var slot_gr_a: int = _g19_rig.batch.get_entity_id_code11("gr_a") & 1023
			var slot_mw_a: int = _g19_rig.batch.get_entity_id_code11("mw_a") & 1023
			var p_ggun: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(56.0, 23.5, 15.5))
			var p_mgun: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-56.0, 20.0, 18.0))
			_assert_true(_g19_decode_eid_slot(_g19_eid_b.get_pixel(p_ggun.x, p_ggun.y)) == slot_gr_a and _g19_decode_eid_slot(_g19_eid_b.get_pixel(p_mgun.x, p_mgun.y)) == slot_mw_a, "SHAC gun barrel EID slot mismatch")
			_assert_true(absf(_g19_lum(_g19_img_a.get_pixel(p_ggun.x, p_ggun.y)) - _g19_lum(_g19_img_b.get_pixel(p_ggun.x, p_ggun.y))) <= 0.005 and absf(_g19_lum(_g19_img_a.get_pixel(p_mgun.x, p_mgun.y)) - _g19_lum(_g19_img_b.get_pixel(p_mgun.x, p_mgun.y))) <= 0.005, "SHAC gun barrels must have 0 self-shadowing")
			var p_wade: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(wade_under_xy.x, wade_under_xy.y, 4.0))
			_assert_true(_g19_lum(_g19_img_b.get_pixel(p_wade.x, p_wade.y)) < _g19_lum(_g19_img_a.get_pixel(p_wade.x, p_wade.y)) - 0.05, "SHAC wading tank under bridge_arch must receive bridge shadow")
			var p_dry_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(44.0, 6.0, 7.8))
			var p_wet_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_a, Vector3(44.0, -38.0, 0.3))
			_assert_true(_g19_lum(_g19_img_a.get_pixel(p_wet_hull.x, p_wet_hull.y)) < _g19_lum(_g19_img_a.get_pixel(p_dry_hull.x, p_dry_hull.y)) - 0.04, "Wet Lower-Z must darken wading tank lower hull")
			var refl_has_wet: bool = false
			if _g19_env != null and _g19_env.water_reflection_viewport != null:
				var refl_img: Image = (_g19_env.water_reflection_viewport as SubViewport).get_texture().get_image()
				var refl_non_empty: int = 0
				for py in range(0, refl_img.get_height(), 4):
					for px in range(0, refl_img.get_width(), 4):
						if refl_img.get_pixel(px, py).a > 0.5: refl_non_empty += 1
				refl_has_wet = refl_non_empty >= 10
			_assert_true(refl_has_wet, "8/9 Water Reflection viewport must render active reflections")
			print("PASS SHAC-A: mech_soles=OK | gun_self_shd=0 | bridge_on_wading=OK | WetLowerZ=OK")
		return false

	if _g19_tick <= 9:
		_g19_rig.render_frame([{"id": "wade_only", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -32.0, -7.5)}], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if _g19_tick >= 8 else 0.0}, dt)
		if _g19_tick == 7: _g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 9:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var pw_top: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(0.0, -35.5, 16.5))
			var pw_hull: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(11.0, -45.0, 8.5))
			_assert_true(absf(_g19_lum(_g19_img_a.get_pixel(pw_top.x, pw_top.y)) - _g19_lum(_g19_img_b.get_pixel(pw_top.x, pw_top.y))) <= 0.005 and absf(_g19_lum(_g19_img_a.get_pixel(pw_hull.x, pw_hull.y)) - _g19_lum(_g19_img_b.get_pixel(pw_hull.x, pw_hull.y))) <= 0.005, "SHAC wading tank valley self-shadowing failed")
		return false

	if _g19_tick <= 15:
		_g19_rig.set_camera(Vector3(0.0, 4.0, 0.0), 0.0, 1.0, 42.8)
		var ents_c := [
			{"id": "gs_bpp", "asset_id": "gunship", "pos_vs": Vector3(-55.0, 35.0, 48.0), "caster_layer": 1},
			{"id": "gs_wtr", "asset_id": "gunship", "pos_vs": Vector3(-55.0, -32.0, 48.0), "caster_layer": 1},
			{"id": "tk_bpp", "asset_id": "shadow_cap", "pos_vs": Vector3(55.0, 35.0, 2.0), "caster_layer": 1, "contact_ao": false},
			{"id": "st_l2", "asset_id": "leaf_2vox", "pos_vs": Vector3(0.0, 16.0, 14.0)},
			{"id": "st_l14", "asset_id": "leaf_14vox", "pos_vs": Vector3(-28.0, 16.0, 2.0)},
			{"id": "st_gl4", "asset_id": "glass_2vox", "pos_vs": Vector3(28.0, 16.0, 14.0)},
		]
		_g19_rig.render_frame(ents_c, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0 if _g19_tick <= 13 else 0.65}, dt)
		if _g19_tick == 13:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		elif _g19_tick == 15:
			var img_c: Image = _g19_rig.main_viewport.get_texture().get_image()
			var eid_c: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var kt_c: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
			var p_gs0: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-55.0 + kt_c.x * 46.0, 35.0 + kt_c.y * 46.0, 2.0))
			var p_gsw: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-55.0 + kt_c.x * 48.0, -32.0 + kt_c.y * 48.0, 0.0))
			var uniq_tiers := {}; var uniq_wtr := {}
			for oy in range(-16, 17):
				for ox in range(-16, 17):
					uniq_tiers[int(round(_g19_lum(img_c.get_pixel(clampi(p_gs0.x + ox, 0, img_c.get_width() - 1), clampi(p_gs0.y + oy, 0, img_c.get_height() - 1))) * 40.0))] = true
					uniq_wtr[int(round(_g19_lum(img_c.get_pixel(clampi(p_gsw.x + ox, 0, img_c.get_width() - 1), clampi(p_gsw.y + oy, 0, img_c.get_height() - 1))) * 40.0))] = true
			var p_tk_shd: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(55.0 + kt_c.x * 3.0, 35.0 + kt_c.y * 3.0, 2.0))
			var tk_tiers := {}
			for oy in range(-14, 15):
				for ox in range(-14, 15):
					var tx: int = clampi(p_tk_shd.x + ox, 1, img_c.get_width() - 2); var ty: int = clampi(p_tk_shd.y + oy, 1, img_c.get_height() - 2)
					if _g19_decode_eid_slot(eid_c.get_pixel(tx, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx - 1, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx + 1, ty)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx, ty - 1)) == 0 and _g19_decode_eid_slot(eid_c.get_pixel(tx, ty + 1)) == 0:
						var ratio: float = _g19_lum(img_c.get_pixel(tx, ty)) / maxf(0.02, _g19_lum(_g19_img_a.get_pixel(tx, ty)))
						tk_tiers[int(round(ratio * 20.0))] = true
			_assert_true(uniq_tiers.size() >= 3 and uniq_wtr.size() >= 3 and tk_tiers.size() == 2, "CH-BPP tiers failed (terr=%d, wtr=%d, tk=%d)" % [uniq_tiers.size(), uniq_wtr.size(), tk_tiers.size()])
			var p_st2: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(0.0, 23.0, 14.5))
			var p_st14: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(-28.0, 23.0, 3.0))
			var p_stgl: Vector2i = _g19_world_to_vp_px(_g19_rig, img_c, Vector3(28.0, 23.0, 14.5))
			var dl_l2: float = _g19_lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _g19_lum(_g19_img_a.get_pixel(p_st2.x, p_st2.y))
			var dl_l14: float = _g19_lum(img_c.get_pixel(p_st14.x, p_st14.y)) - _g19_lum(_g19_img_a.get_pixel(p_st14.x, p_st14.y))
			var dl_gl: float = _g19_lum(img_c.get_pixel(p_stgl.x, p_stgl.y)) - _g19_lum(_g19_img_a.get_pixel(p_stgl.x, p_stgl.y))
			var stam_excess: float = _g19_lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _g19_lum(img_c.get_pixel(p_st14.x, p_st14.y))
			_assert_true(dl_l2 > 0.02 and dl_l14 < -0.05 and dl_gl < -0.05 and stam_excess > 0.08, "STAM failed")
			print("PASS CH-BPP-STAM: gunship_Z48(terr=%d,wtr=%d >=3, tk_sharp=%d) | STAM(l2=+%.3f, excess=+%.3f)" % [uniq_tiers.size(), uniq_wtr.size(), tk_tiers.size(), dl_l2, stam_excess])
		return false

	if _g19_tick <= 17:
		_g19_rig.set_camera(Vector3(0.0, 96.0, 0.0), 0.0, 0.45, 42.8)
		var ents_800: Array[Dictionary] = []
		for i in range(200):
			ents_800.append({"id": "q800_%d" % i, "asset_id": "grizzly", "pos_vs": Vector3(-165.0 + float(i % 16) * 22.0, 8.0 + float(i / 16) * 18.0, 2.0)})
		var tel_800: Dictionary = _g19_rig.render_frame(ents_800, light, dt, {"enable_icon_melt": false})
		if _g19_tick == 17:
			_assert_true(int(tel_800["shadow_quads_submitted"]) == 800, "SHAC 800-quad stress expected 800 quads, got %d" % int(tel_800["shadow_quads_submitted"]))
			print("PASS SHAC-800: shadow_quads_submitted=%d (s_quads[1024] zero overflow)" % int(tel_800["shadow_quads_submitted"]))
		return false

	if _g19_tick <= 21:
		_g19_rig.main_viewport.use_hdr_2d = true
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 2.0, 42.8)
		_g19_rig.render_frame([
			{"id": "vis_imp", "asset_id": "visor_hdr", "pos_vs": Vector3(-16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo"},
			{"id": "vis_obb", "asset_id": "visor_hdr", "pos_vs": Vector3(16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo", "force_raymarch": true},
		], light, dt)
		if _g19_tick == 21:
			var hdr_img: Image = _g19_rig.main_viewport.get_texture().get_image()
			var p_vi: Vector2i = _g19_world_to_vp_px(_g19_rig, hdr_img, Vector3(-16.0, 0.0, 12.0))
			var p_vo: Vector2i = _g19_world_to_vp_px(_g19_rig, hdr_img, Vector3(16.0, 0.0, 12.0))
			var c_vi: Color = hdr_img.get_pixel(p_vi.x, p_vi.y); var c_vo: Color = hdr_img.get_pixel(p_vo.x, p_vo.y)
			var max_vi: float = maxf(c_vi.r, maxf(c_vi.g, c_vi.b)); var max_vo: float = maxf(c_vo.r, maxf(c_vo.g, c_vo.b))
			_assert_true(max_vi > 1.02 and max_vo > 1.02, "Post-FX HDR cyan visor must exceed 1.02 (imp=%.3f, obb=%.3f)" % [max_vi, max_vo])
			print("PASS POSTFX-HDR: imp=%.3f, obb=%.3f (>1.02)" % [max_vi, max_vo])
			_g19_start_vk_stage(6)
		return false
	return false


func _g19_step_vk_stage6_ihes() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_root_node.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(480, 270)
		_g19_rig.background_color = Color(0.08, 0.10, 0.14, 1.0)
		_g19_rig.ensure_initialized()
		_g19_env = _g19_rig.enable_environment({"water_level_z": -999.0, "grass": false, "particles": false})
		_g19_env.set("grass_wind_dir", Vector2.ZERO)
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_register_pine_prop(_g19_rig.batch, "pine_16")
		_g19_rig.set_camera(Vector3(12.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var pine := {"id": "pine_hero", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0}
	var tank := {"id": "rigid_tank", "asset_id": "grizzly", "pos_vs": Vector3(44.0, 0.0, 0.0)}
	var rear_tank := {"id": "rear_tank", "asset_id": "grizzly", "pos_vs": Vector3(7.0, -26.0, 0.0)}
	var ents := [pine, tank]
	var ihes_light := {"sun_az_deg": 180.0, "sun_el_deg": 30.0, "shadow_strength": 0.0, "shading_bands": 0, "outline_mode": 0}

	if _g19_tick <= 6:
		_g19_rig.render_frame(ents, ihes_light, dt)
		if _g19_tick == 6:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
			_g19_dict["bakes_base"] = int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"])
			_g19_dict["dc_imp_base"] = int(_g19_rig.batch.last_telemetry["draw_calls_impostor"])
			_g19_dict["hash_base"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 7:
		_g19_env.call("push_emitter", {"pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.5, "type": 3, "scorch": 0.0})
		var tel7: Dictionary = _g19_rig.render_frame(ents, ihes_light, dt)
		_g19_dict["bakes_7"] = int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"])
		_g19_dict["dc_imp_7"] = int(tel7["draw_calls_impostor"])
		_g19_dict["rm_7"] = int(tel7["parts_raymarch"])
		_g19_dict["imp_7"] = int(tel7["parts_impostor"])
		_g19_dict["hash_blast"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 8:
		var img_lag0: Image = _g19_rig.main_viewport.get_texture().get_image()
		var eid_lag0: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
		var p_slot: int = _g19_rig.batch.get_entity_id_code11("pine_hero", false) & 1023
		var t_slot: int = _g19_rig.batch.get_entity_id_code11("rigid_tank", false) & 1023
		var tank_mae: Dictionary = _g19_compute_fg_mae_rgb(_g19_img_a, img_lag0, _g19_eid_a, eid_lag0, t_slot)
		var pine_cc_base: Dictionary = _g19_count_connected_components(_g19_eid_a, p_slot)
		var pine_cc_bend: Dictionary = _g19_count_connected_components(eid_lag0, p_slot)

		_assert_true(int(_g19_dict["bakes_7"]) == int(_g19_dict["bakes_base"]), "G-IHES blast caused new LRU bakes")
		_assert_true(int(_g19_dict["dc_imp_7"]) == int(_g19_dict["dc_imp_base"]) and int(_g19_dict["rm_7"]) == 0 and int(_g19_dict["imp_7"]) > 0, "G-IHES +0 DC / 0 raymarch failed")
		_assert_true(float(tank_mae["mae"]) <= 0.0002, "G-IHES rigid grizzly MAE=%.5f must be 0.0000" % float(tank_mae["mae"]))
		_assert_true(int(pine_cc_bend["components"]) == 1, "G-IHES bent pine connected_components=%d must be 1" % int(pine_cc_bend["components"]))
		_assert_true(int(_g19_dict["hash_base"]) == int(_g19_dict["hash_blast"]), "G-IHES Lockstep hash drifted")

		var cx_base: float = 0.0; var n_base: int = 0
		for py in range(int(pine_cc_base["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == p_slot: cx_base += float(px); n_base += 1
		cx_base /= float(maxi(1, n_base))
		var cx_bend: float = 0.0; var n_bend: int = 0
		for py in range(int(pine_cc_bend["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot: cx_bend += float(px); n_bend += 1
		cx_bend /= float(maxi(1, n_bend))
		var crown_dx: float = cx_bend - cx_base
		var crown_dy: int = int(pine_cc_bend["min_y"]) - int(pine_cc_base["min_y"])
		_assert_true(crown_dx >= 6.0 and crown_dx <= 8.0 and crown_dy >= 1, "G-IHES crown shift=(%.2f, %d) invalid" % [crown_dx, crown_dy])

		var root_y: int = int(pine_cc_base["max_y"]) - 1
		var root_dx: int = 0
		for rx in range(0, eid_lag0.get_width()):
			if (_g19_decode_eid_slot(_g19_eid_a.get_pixel(rx, root_y)) == p_slot) != (_g19_decode_eid_slot(eid_lag0.get_pixel(rx, root_y)) == p_slot):
				root_dx += 1
		_assert_true(root_dx == 0, "G-IHES root (h<2) must shift 0 px")

		var bg_col: Color = _g19_img_a.get_pixel(4, 4)
		var eid_inter: int = 0; var eid_uni: int = 0
		var bx0: int = maxi(0, mini(int(pine_cc_base["min_x"]), int(pine_cc_bend["min_x"])) - 4)
		var bx1: int = mini(eid_lag0.get_width() - 1, maxi(int(pine_cc_base["max_x"]), int(pine_cc_bend["max_x"])) + 4)
		var by0: int = maxi(0, mini(int(pine_cc_base["min_y"]), int(pine_cc_bend["min_y"])) - 4)
		var by1: int = mini(eid_lag0.get_height() - 1, maxi(int(pine_cc_base["max_y"]), int(pine_cc_bend["max_y"])) + 4)
		for py in range(by0, by1 + 1):
			for px in range(bx0, bx1 + 1):
				var is_eid: bool = (_g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot)
				var mc: Color = img_lag0.get_pixel(px, py)
				var is_main_pine: bool = (absf(mc.r - bg_col.r) + absf(mc.g - bg_col.g) + absf(mc.b - bg_col.b)) > 0.04
				if is_eid or is_main_pine:
					eid_uni += 1
					if is_eid and is_main_pine: eid_inter += 1
		var eid_iou: float = float(eid_inter) / float(maxi(1, eid_uni))
		_assert_true(eid_iou >= 0.999, "G-IHES EntityID IoU=%.4f must be 1.000" % eid_iou)

		var crown_pt := Vector2i(int(round(cx_bend)), int(pine_cc_bend["min_y"]) + 3)
		var dsz: Vector2 = _g19_rig.get_display_size()
		var scr_pt := Vector2((float(crown_pt.x) + 0.5) / float(eid_lag0.get_width()) * dsz.x, (float(crown_pt.y) + 0.5) / float(eid_lag0.get_height()) * dsz.y)
		var picked: Dictionary = _g19_rig.pick_entity_pixel_accurate(scr_pt, ents)
		_assert_true(str(picked.get("id", "")) == "pine_hero", "G-IHES pick_entity_pixel_accurate() missed bent crown")

		var base_l_sum: float = 0.0; var base_l_n: int = 0; var cx_b_i: int = int(round(cx_base))
		for py in range(int(pine_cc_base["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(maxi(0, cx_b_i - 1), mini(eid_lag0.get_width(), cx_b_i + 2)):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) == p_slot:
					base_l_sum += _g19_lum(_g19_img_a.get_pixel(px, py)); base_l_n += 1
		var bend_l_sum: float = 0.0; var bend_l_n: int = 0; var cx_d_i: int = int(round(cx_bend))
		for py in range(int(pine_cc_bend["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(maxi(0, cx_d_i - 1), mini(eid_lag0.get_width(), cx_d_i + 2)):
				if _g19_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot:
					bend_l_sum += _g19_lum(img_lag0.get_pixel(px, py)); bend_l_n += 1
		var mean_crown_dl: float = absf((bend_l_sum / float(maxi(1, bend_l_n))) - (base_l_sum / float(maxi(1, base_l_n))))
		_assert_true(base_l_n >= 2 and bend_l_n >= 2 and mean_crown_dl >= 0.08, "G-IHES Rodrigues crown |ΔL_mean|=%.3f must be >= 0.08" % mean_crown_dl)
		_g19_dict["rodrigues_dl"] = mean_crown_dl; _g19_dict["crown_dx"] = crown_dx; _g19_dict["crown_dy"] = crown_dy; _g19_dict["eid_iou"] = eid_iou

		_g19_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_turn: Dictionary = _g19_rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_turn["parts_impostor"]) == 1 and int(tel_turn["parts_raymarch"]) == 6, "G-IHES cam_turning must keep pine Impostor")
		return false

	if _g19_tick >= 9 and _g19_tick <= 13:
		var ang: float = float(_g19_tick - 9) * (PI * 0.5)
		_g19_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-14.0 * cos(ang), -14.0 * sin(ang), 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_t: Dictionary = _g19_rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_t["parts_impostor"]) == 1, "G-IHES 360° turn snapped pine back to OBB")
		if _g19_tick == 13:
			var eid_occ: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var p_slot: int = _g19_rig.batch.get_entity_id_code11("pine_hero", false) & 1023
			var cc_occ: Dictionary = _g19_count_connected_components(eid_occ, p_slot)
			_assert_true(int(_g19_rig.batch.impostor_lru.get_telemetry()["bakes"]) == int(_g19_dict["bakes_base"]), "G-IHES 16-facing turn caused new bakes")
			var occ_pt := Vector2i(int(round(0.5 * float(int(cc_occ["min_x"]) + int(cc_occ["max_x"])))), int(cc_occ["min_y"]) + 4)
			_assert_true(_g19_decode_eid_slot(eid_occ.get_pixel(occ_pt.x, occ_pt.y)) == p_slot, "G-IHES DEPTH failed to occlude rear_tank")
			_g19_dict["occ_pt"] = occ_pt
		return false

	if _g19_tick <= 15:
		_g19_rig.render_frame([tank, rear_tank], ihes_light, dt, {"is_turning": false})
		if _g19_tick == 15:
			var eid_no_pine: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var rear_slot: int = _g19_rig.batch.get_entity_id_code11("rear_tank", false) & 1023
			var occ_pt: Vector2i = _g19_dict["occ_pt"]
			_assert_true(_g19_decode_eid_slot(eid_no_pine.get_pixel(occ_pt.x, occ_pt.y)) == rear_slot, "G-IHES rear_tank not behind occ_pt")
			print("PASS G-IHES-VK: crown=(+%.2f,+%d)px | root_dx=0 | cc=1 | IoU=%.3f | Rodrigues=%.3f | 0-turnBakes | DepthOcc=OK" % [
				float(_g19_dict["crown_dx"]), int(_g19_dict["crown_dy"]), float(_g19_dict["eid_iou"]), float(_g19_dict["rodrigues_dl"])
			])
			return true
	return false


func _g19_step_vk_stage7_oshao_oscs_oped_mist_g8() -> bool:
	var dt: float = 1.0 / 60.0
	var light_base := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 0.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}
	var light_fx := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45, "mist_density": 0.35, "mist_base_z": 0.0, "mist_falloff_h": 18.0}

	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.size = Vector2(480, 270)
		_root_node.add_child(_g19_rig)
		_g19_rig.ensure_initialized()
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.build_demo_terrain()
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": -999.0, "grass": true, "grass_density": 0.9, "grass_occludes_outline": false, "particles": false})
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
		_g19_rig.batch.register_vsvox_asset("factory", "res://vertical_slice/assets/power_factory_128.vsvox")
		_g19_register_synthetic_asset(_g19_rig.batch, "wall_45", Vector3i(24, 24, 24), func(x, y, z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1} if (x + z <= 32 and y >= 4 and y <= 20) else null)
		_g19_register_synthetic_asset(_g19_rig.batch, "roof_box", Vector3i(24, 24, 16), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1})
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_dot_m0", Vector3i(4, 4, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}, {"pivot_xyz": Vector3(2.0, 2.0, 0.0)})
		_g19_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var ents := [
		{"id": "fac", "asset_id": "factory", "pos_vs": Vector3(-72.0, -30.0, 0.0), "is_static_building": true},
		{"id": "tk_near", "asset_id": "grizzly", "pos_vs": Vector3(-72.0, 35.0, 0.0), "selected": false},
		{"id": "tk_far", "asset_id": "grizzly", "pos_vs": Vector3(-136.0, -30.0, 0.0), "selected": false},
		{"id": "gunship_hi", "asset_id": "gunship", "pos_vs": Vector3(42.0, 10.0, 26.0), "caster_layer": 1},
		{"id": "w45", "asset_id": "wall_45", "pos_vs": Vector3(48.0, -48.0, 0.0)},
		{"id": "roof_t", "asset_id": "roof_box", "pos_vs": Vector3(16.0, -56.0, 0.0), "quat_vs": Quaternion(Vector3(1, 0, 0), deg_to_rad(5.5))},
		{"id": "hdr_pt_m0", "asset_id": "hdr_dot_m0", "pos_vs": Vector3(-42.0, 48.0, 4.0)},
		{"id": "g8_back", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 22.0, 0.0), "selected": true},
		{"id": "g8_front", "asset_id": "gunship", "pos_vs": Vector3(4.0, 32.0, 26.0), "caster_layer": 1, "selected": true},
	]

	if _g19_tick <= 6:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, light_base, dt)
		if _g19_tick == 6:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_g19_eid_a = _g19_rig.entity_id_viewport.get_texture().get_image()
		return false

	if _g19_tick <= 9:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, _g19_light_oshao_only_dict(), dt)
		if _g19_tick == 9:
			var img_hao: Image = _g19_rig.main_viewport.get_texture().get_image()
			_g19_img_b = img_hao
			var max_false_dl: float = 0.0
			var zero_specs: Array = [
				{"name": "flat", "pt": Vector3(-12.0, -40.0, 0.0), "slot": 0},
				{"name": "ramp_18", "pt": Vector3(110.0, 0.0, _g19_terr.sample_height(110.0, 0.0)), "slot": 0},
				{"name": "w45", "pt": Vector3(48.0, -48.0, 10.0), "slot": _g19_rig.batch.get_entity_id_code11("w45", false) & 1023},
				{"name": "roof_t", "pt": Vector3(16.0, -56.0, 14.0), "slot": _g19_rig.batch.get_entity_id_code11("roof_t", false) & 1023},
				{"name": "gunship_hi", "pt": Vector3(42.0, 10.0, 29.0), "slot": _g19_rig.batch.get_entity_id_code11("gunship_hi", false) & 1023},
				{"name": "tk_far", "pt": Vector3(-136.0, -33.5, 21.0), "slot": _g19_rig.batch.get_entity_id_code11("tk_far", false) & 1023},
				{"name": "meadow", "pt": Vector3(-16.0, -84.0, 0.0), "slot": 0},
			]
			for zs in zero_specs:
				var p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, zs["pt"])
				for oy in range(-1, 2):
					for ox in range(-1, 2):
						var qx: int = clampi(p.x + ox, 0, img_hao.get_width() - 1); var qy: int = clampi(p.y + oy, 0, img_hao.get_height() - 1)
						_assert_true(_g19_decode_eid_slot(_g19_eid_a.get_pixel(qx, qy)) == int(zs["slot"]), "G-OSHAO '%s' slot mismatch" % str(zs["name"]))
						max_false_dl = maxf(max_false_dl, absf(_g19_lum(img_hao.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy))))
			_assert_true(max_false_dl <= 0.002, "G-OSHAO false darkening max|ΔL|=%.5f" % max_false_dl)

			var near_p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, Vector3(-72.0, 16.0, 8.0))
			var fac_slot: int = _g19_rig.batch.get_entity_id_code11("fac", false) & 1023
			var near_slot: int = _g19_rig.batch.get_entity_id_code11("tk_near", false) & 1023
			var saw_fac: bool = false; var saw_near: bool = false; var min_near_dl: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(near_p.x + ox, 0, img_hao.get_width() - 1); var qy: int = clampi(near_p.y + oy, 0, img_hao.get_height() - 1)
					var sl: int = _g19_decode_eid_slot(_g19_eid_a.get_pixel(qx, qy))
					if sl == fac_slot: saw_fac = true
					if sl == near_slot: saw_near = true
					min_near_dl = minf(min_near_dl, _g19_lum(img_hao.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy)))
			_assert_true(saw_fac and saw_near and min_near_dl <= -0.06, "G-OSHAO wall contact failed (dl=%.4f)" % min_near_dl)

			var ring_p: Vector2i = _g19_world_to_vp_px(_g19_rig, img_hao, Vector3(-136.0, -30.0, 11.0))
			var min_ring_dl: float = 0.0
			for oy in range(-5, 6):
				for ox in range(-5, 6):
					min_ring_dl = minf(min_ring_dl, _g19_lum(img_hao.get_pixel(clampi(ring_p.x + ox, 0, img_hao.get_width() - 1), clampi(ring_p.y + oy, 0, img_hao.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(ring_p.x + ox, 0, img_hao.get_width() - 1), clampi(ring_p.y + oy, 0, img_hao.get_height() - 1))))
			_assert_true(min_ring_dl <= -0.06, "G-OSHAO turret ring failed (dl=%.4f)" % min_ring_dl)
			_g19_dict["max_false_dl"] = max_false_dl; _g19_dict["min_near_dl"] = min_near_dl; _g19_dict["min_ring_dl"] = min_ring_dl
		return false

	if _g19_tick == 10:
		_g19_rig.outline_effect.set("outline_mode", 0)
		_g19_rig.render_frame(ents, _g19_light_oshao_only_dict(), dt)
		var img_off: Image = _g19_rig.main_viewport.get_texture().get_image()
		var img_on: Image = _g19_img_b
		var front_slot: int = _g19_rig.batch.get_entity_id_code11("g8_front", true) & 1023
		var back_slot: int = _g19_rig.batch.get_entity_id_code11("g8_back", true) & 1023
		var seam_total: int = 0; var seam_back_green: int = 0; var seam_front_eaten: int = 0
		const dirs4 := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		for py in range(1, _g19_eid_a.get_height() - 1):
			for px in range(1, _g19_eid_a.get_width() - 1):
				if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != back_slot: continue
				for d4 in dirs4:
					var nx: int = px + d4.x; var ny: int = py + d4.y
					if _g19_decode_eid_slot(_g19_eid_a.get_pixel(nx, ny)) == front_slot:
						seam_total += 1
						var cb_on: Color = img_on.get_pixel(px, py); var cf_on: Color = img_on.get_pixel(nx, ny); var cf_off: Color = img_off.get_pixel(nx, ny)
						if cb_on.g > 0.85 and cb_on.g > cb_on.r + 0.25 and cb_on.g > cb_on.b + 0.15: seam_back_green += 1
						if absf(cf_on.r - cf_off.r) + absf(cf_on.g - cf_off.g) + absf(cf_on.b - cf_off.b) > 1e-3: seam_front_eaten += 1
						break
		_assert_true(seam_total >= 5 and seam_back_green == seam_total and seam_front_eaten == 0, "G8-VK under OS-HAO failed")
		return false

	if _g19_tick <= 13:
		_g19_rig.outline_effect.set("outline_mode", 1)
		_g19_rig.render_frame(ents, light_fx, dt)
		if _g19_tick == 13:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var mist_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-12.0, -40.0, 0.0))
			var c_mb: Color = _g19_img_b.get_pixel(mist_p.x, mist_p.y); var c_ma: Color = _g19_img_a.get_pixel(mist_p.x, mist_p.y)
			_assert_true(maxf(absf(c_mb.r - c_ma.r), maxf(absf(c_mb.g - c_ma.g), absf(c_mb.b - c_ma.b))) >= 0.02, "G-OSHAO #4B Mist failed")
			var fac_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-72.0, -30.0, 24.0))
			var oped_min_dl: float = 0.0
			for oy in range(-8, 9):
				for ox in range(-8, 9):
					oped_min_dl = minf(oped_min_dl, _g19_lum(_g19_img_b.get_pixel(clampi(fac_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(fac_p.y + oy, 0, _g19_img_b.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(fac_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(fac_p.y + oy, 0, _g19_img_b.get_height() - 1))))
			_assert_true(oped_min_dl <= -0.04, "G-OSHAO OPED+OSCS failed (dl=%.4f)" % oped_min_dl)
		return false

	if _g19_tick <= 15:
		_g19_rig.outline_effect.set("outline_mode", 0)
		var light_m0_nb := light_fx.duplicate(true); light_m0_nb["bloom_eff"] = 0.0
		_g19_rig.render_frame(ents, light_m0_nb, dt)
		if _g19_tick == 15:
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			var near_p: Vector2i = _g19_world_to_vp_px(_g19_rig, _g19_img_b, Vector3(-72.0, 16.0, 8.0))
			var diff_m0: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					diff_m0 = maxf(diff_m0, absf(_g19_lum(_g19_img_b.get_pixel(clampi(near_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(near_p.y + oy, 0, _g19_img_b.get_height() - 1))) - _g19_lum(_g19_img_a.get_pixel(clampi(near_p.x + ox, 0, _g19_img_b.get_width() - 1), clampi(near_p.y + oy, 0, _g19_img_b.get_height() - 1)))))
			_assert_true(diff_m0 >= 0.05, "G-OSHAO outline_mode==0 must run OS-HAO/OSCS/Mist")
			var back_slot: int = _g19_rig.batch.get_entity_id_code11("g8_back", true) & 1023
			var front_slot: int = _g19_rig.batch.get_entity_id_code11("g8_front", true) & 1023
			var green_m0: int = 0
			const dirs4b := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
			for py in range(1, _g19_eid_a.get_height() - 1):
				for px in range(1, _g19_eid_a.get_width() - 1):
					if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px, py)) != back_slot: continue
					for d4 in dirs4b:
						if _g19_decode_eid_slot(_g19_eid_a.get_pixel(px + d4.x, py + d4.y)) == front_slot:
							var cb: Color = _g19_img_b.get_pixel(px, py)
							if cb.g > 0.85 and cb.g > cb.r + 0.25 and cb.g > cb.b + 0.15: green_m0 += 1
							break
			_assert_true(green_m0 == 0, "G-OSHAO outline_mode==0 must disable outlines")
		return false

	if _g19_tick <= 18:
		_g19_rig.outline_effect.set("outline_mode", 0)
		var light_m0 := light_fx.duplicate(true); light_m0["bloom_eff"] = 0.80
		_g19_rig.render_frame(ents, light_m0, dt)
		if _g19_tick == 18:
			var img_m0_bl: Image = _g19_rig.main_viewport.get_texture().get_image()
			var hp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m0_bl, Vector3(-42.0, 48.0, 6.0))
			var hdr_slot: int = _g19_rig.batch.get_entity_id_code11("hdr_pt_m0", false) & 1023
			_assert_true(_g19_decode_eid_slot(_g19_eid_a.get_pixel(hp.x, hp.y)) == hdr_slot, "G-OSHAO hdr_pt_m0 occluded")
			var max_m0_bloom: float = 0.0
			for oy in range(-4, 5):
				for ox in range(-4, 5):
					if abs(ox) + abs(oy) >= 2:
						max_m0_bloom = maxf(max_m0_bloom, _g19_lum(img_m0_bl.get_pixel(clampi(hp.x + ox, 0, img_m0_bl.get_width() - 1), clampi(hp.y + oy, 0, img_m0_bl.get_height() - 1))) - _g19_lum(_g19_img_b.get_pixel(clampi(hp.x + ox, 0, img_m0_bl.get_width() - 1), clampi(hp.y + oy, 0, img_m0_bl.get_height() - 1))))
			_assert_true(max_m0_bloom > 0.02, "G-OSHAO outline_mode==0 must tag cur.a=-0.95 for Bloom")
			print("PASS G-OSHAO-VK: falseMax|ΔL|=%.5f | wall=%.4f | ring=%.4f | mode0_active=OK | G8_seam=OK" % [
				float(_g19_dict["max_false_dl"]), float(_g19_dict["min_near_dl"]), float(_g19_dict["min_ring_dl"])
			])
			return true
		return false
	return false


func _g19_step_vk_stage8_bloom_odd_and_9_9() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.art_base_height = 237; _g19_rig.max_viewport_height = 237; _g19_rig.enable_texel_snap = false
		_root_node.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(420, 237)
		_g19_rig.ensure_initialized()
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_lamp", Vector3i(8, 8, 12), func(x, y, z, _W, _D, _Z):
			var em: float = 1.0 if (x >= 2 and x <= 5 and y >= 2 and y <= 5 and z >= 7) else 0.0
			return {"color": Color(0.2, 0.95, 1.0) if em > 0.5 else Color(0.3, 0.32, 0.35), "mat_id": 15 if em > 0.5 else 1, "em_w": em})
		_g19_register_synthetic_asset(_g19_rig.batch, "hdr_point", Vector3i(2, 2, 2), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}, {"pivot_xyz": Vector3(1.0, 1.0, 1.0)})
		_g19_register_synthetic_asset(_g19_rig.batch, "occluder_wall", Vector3i(18, 4, 14), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.18, 0.20, 0.24), "mat_id": 6})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

	var ents := [
		{"id": "lamp_rear", "asset_id": "hdr_lamp", "pos_vs": Vector3(2.0, -6.0, 4.0)},
		{"id": "wall_fg", "asset_id": "occluder_wall", "pos_vs": Vector3(0.0, 0.0, 0.0)},
		{"id": "lamp_fg", "asset_id": "hdr_point", "pos_vs": Vector3(-36.0, 0.0, 9.0)},
	]
	if _g19_tick <= 4:
		_g19_rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		if _g19_tick == 4:
			_g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
			_assert_true(_g19_img_a.get_width() == 420 and _g19_img_a.get_height() == 237, "BLOOM-ODD expected 420x237")
		return false

	if _g19_tick <= 8:
		if _g19_tick == 5:
			_g19_vfx.spawn_muzzle_flash(Vector3(-6.0, 4.0, 9.0), Color(1.0, 0.85, 0.4), 4.0, 2.2, 0.5)
		_g19_rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, dt)
		if _g19_tick == 8:
			var img_bl: Image = _g19_rig.main_viewport.get_texture().get_image()
			var min_a: float = 1.0
			for py in range(img_bl.get_height()):
				for px in range(img_bl.get_width()): min_a = minf(min_a, img_bl.get_pixel(px, py).a)
			_assert_true(min_a >= 0.995, "BLOOM-ODD PostFX must restore cur.a == 1.0")
			var lp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(-36.0, 0.0, 9.0))
			var bg_l: float = _g19_lum(_g19_img_a.get_pixel(4, 4))
			var src_w: float = 0.0; var src_x: float = 0.0; var src_y: float = 0.0
			var sum_w: float = 0.0; var sum_dx: float = 0.0; var sum_dy: float = 0.0; var fg_cutouts: int = 0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(lp.x + ox, 0, img_bl.get_width() - 1); var qy: int = clampi(lp.y + oy, 0, img_bl.get_height() - 1)
					var l_a: float = _g19_lum(_g19_img_a.get_pixel(qx, qy)); var l_b: float = _g19_lum(img_bl.get_pixel(qx, qy))
					if abs(ox) <= 3 and abs(oy) <= 3:
						var ws: float = maxf(0.0, l_a - bg_l - 0.1); src_w += ws; src_x += float(ox) * ws; src_y += float(oy) * ws
					var dl: float = maxf(0.0, l_b - l_a); sum_w += dl; sum_dx += float(ox) * dl; sum_dy += float(oy) * dl
					if abs(ox) <= 1 and abs(oy) <= 1 and dl < 0.015 and l_b < 0.85: fg_cutouts += 1
			var sp_fg: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(-6.0, 4.0, 9.0))
			for oy in range(-1, 2):
				for ox in range(-1, 2):
					var qx: int = clampi(sp_fg.x + ox, 0, img_bl.get_width() - 1); var qy: int = clampi(sp_fg.y + oy, 0, img_bl.get_height() - 1)
					if _g19_lum(img_bl.get_pixel(qx, qy)) - _g19_lum(_g19_img_a.get_pixel(qx, qy)) < 0.03: fg_cutouts += 1
			var cx_off: float = (sum_dx / maxf(1e-4, sum_w)) - (src_x / maxf(1e-4, src_w))
			var cy_off: float = (sum_dy / maxf(1e-4, sum_w)) - (src_y / maxf(1e-4, src_w))
			_assert_true(sum_w > 0.25 and absf(cx_off) <= 0.35 and absf(cy_off) <= 0.25 and fg_cutouts == 0, "BLOOM-ODD 420x237 shift=(%.3f,%.3f) cutouts=%d" % [cx_off, cy_off, fg_cutouts])
			var wp: Vector2i = _g19_world_to_vp_px(_g19_rig, img_bl, Vector3(2.0, -1.5, 13.8))
			var rear_bleed: float = maxf(0.0, _g19_lum(img_bl.get_pixel(wp.x, wp.y)) - _g19_lum(_g19_img_a.get_pixel(wp.x, wp.y)))
			var fg_halo: float = maxf(0.0, _g19_lum(img_bl.get_pixel(lp.x + 2, lp.y)) - _g19_lum(_g19_img_a.get_pixel(lp.x + 2, lp.y)))
			_assert_true(rear_bleed > 0.001 and rear_bleed < fg_halo * 0.65, "BLOOM-ODD recessed rear lamp occlusion failed")
			_g19_dict["cx_off"] = cx_off; _g19_dict["cy_off"] = cy_off; _g19_dict["rear_bleed"] = rear_bleed; _g19_dict["fg_halo"] = fg_halo
		return false

	if _g19_tick == 9:
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
	if not bool(_g19_dict.get("melt_ready", false)):
		var tel_m0: Dictionary = _g19_rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		var mu: float = float(tel_m0.get("icon_melt_u", 0.0))
		if mu >= 0.26:
			_assert_true(mu <= 0.42, "BLOOM-ODD expected 0.25<=icon_melt_u<=0.42")
			_g19_img_b = _g19_rig.main_viewport.get_texture().get_image()
			_g19_dict["melt_u"] = mu; _g19_dict["melt_ready"] = true; _g19_dict["melt_bl_ticks"] = 0
		return false

	var m_ticks: int = int(_g19_dict.get("melt_bl_ticks", 0)) + 1
	_g19_dict["melt_bl_ticks"] = m_ticks
	var tel_m1: Dictionary = _g19_rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, 0.0)
	if m_ticks >= 2:
		_assert_true(absf(float(tel_m1.get("icon_melt_u", 0.0)) - float(_g19_dict["melt_u"])) < 1e-5, "BLOOM-ODD dt=0 freeze failed")
		var img_m: Image = _g19_rig.main_viewport.get_texture().get_image()
		var lp9: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m, Vector3(-36.0, 0.0, 9.0))
		var bloom_under_icon: float = 0.0
		for oy in range(-6, 7):
			for ox in range(-6, 7):
				if abs(ox) + abs(oy) >= 2:
					bloom_under_icon = maxf(bloom_under_icon, _g19_lum(img_m.get_pixel(clampi(lp9.x + ox, 0, img_m.get_width() - 1), clampi(lp9.y + oy, 0, img_m.get_height() - 1))) - _g19_lum(_g19_img_b.get_pixel(clampi(lp9.x + ox, 0, img_m.get_width() - 1), clampi(lp9.y + oy, 0, img_m.get_height() - 1))))
		var wp9: Vector2i = _g19_world_to_vp_px(_g19_rig, img_m, Vector3(2.0, -1.5, 13.8))
		var rear_bleed_9: float = maxf(0.0, _g19_lum(img_m.get_pixel(wp9.x, wp9.y)) - _g19_lum(_g19_img_b.get_pixel(wp9.x, wp9.y)))
		_assert_true(bloom_under_icon > 0.02 and rear_bleed_9 < bloom_under_icon * 0.65, "BLOOM-ODD 9/9 icon ALPHA<=0.48 failed")
		print("PASS BLOOM-ODD-VK: 420x237 shift=(%.2f,%.2f) | cutouts=0 | cur.a=1.0 | 9/9(u=%.2f)_halo=%.3f" % [
			float(_g19_dict["cx_off"]), float(_g19_dict["cy_off"]), float(_g19_dict["melt_u"]), bloom_under_icon
		])
		return true
	return false


func _g19_step_vk_stage9_caustics_sparks_vfx() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_root_node.add_child(_g19_rig)
		_g19_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_g19_rig.size = Vector2(480, 270)
		_g19_rig.ensure_initialized()
		_g19_rig.main_viewport.use_hdr_2d = true
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.auto_generate_demo_hills = false
		_g19_terr.build_demo_terrain()
		_g19_terr.carve_river_channel(0.0, 48.0, 8.0, 0.0, 0.0)
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_synthetic_asset(_g19_rig.batch, "shd_tower", Vector3i(40, 24, 64), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.45, 0.48, 0.52), "mat_id": 1})
		_g19_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var shd_tower := {"id": "shd_tower", "asset_id": "shd_tower", "pos_vs": Vector3(68.0, -64.0, 0.0), "is_static_building": true}
	var light := {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.85}

	if _g19_tick <= 6:
		_g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 6: _g19_img_a = _g19_rig.main_viewport.get_texture().get_image()
		return false
	if _g19_tick == 7:
		_g19_rig.render_frame([shd_tower], light, dt)
		var img_same: Image = _g19_rig.main_viewport.get_texture().get_image()
		var max_same_dt: float = 0.0
		for sx in range(-35, -5, 2):
			var wp_s: Vector2i = _g19_world_to_vp_px(_g19_rig, img_same, Vector3(float(sx), -28.0, 0.0))
			max_same_dt = maxf(max_same_dt, absf(_g19_lum(img_same.get_pixel(wp_s.x, wp_s.y)) - _g19_lum(_g19_img_a.get_pixel(wp_s.x, wp_s.y))))
		_assert_true(max_same_dt <= 0.005, "CAUSTICS must stay stepped at 6 FPS within same 1/6s bin")
		return false
	if _g19_tick <= 14:
		if _g19_tick == 8:
			_g19_env.call("spawn_particles", {"count": 24, "pos_vs": Vector3(-60.0, 40.0, 12.0), "speed": 2.0, "spread_z": 4.0, "life": 1.0, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.65, 0.15)})
			_g19_vfx.spawn_muzzle_flash(Vector3(-40.0, -20.0, 10.0))
			_g19_vfx.spawn_beam(Vector3(-20.0, -20.0, 10.0), Vector3(20.0, -20.0, 10.0))
			_g19_vfx.spawn_shockwave(Vector3(0.0, 20.0, 2.0), 22.0)
			_g19_vfx.spawn_smoke_plume(Vector3(-40.0, 10.0, 12.0))
			_g19_vfx.spawn_shield_pulse(Vector3(30.0, -20.0, 10.0))
		if _g19_tick == 13:
			_g19_rig.render_frame([shd_tower], {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.0}, dt)
			var diag_img: Image = _g19_rig.capture_ai_diagnostic_sheet()
			var diag_min_a: float = 1.0
			for py in range(diag_img.get_height()):
				for px in range(diag_img.get_width()): diag_min_a = minf(diag_min_a, diag_img.get_pixel(px, py).a)
			_assert_true(diag_min_a >= 0.995, "capture_ai_diagnostic_sheet() must enforce 100%% opaque alpha")
			return false
		var tel: Dictionary = _g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 12:
			_assert_true(int(tel["draw_calls_vfx"]) == 2 and int(tel["draw_calls_total"]) <= 18, "VFX DCs invalid")
			var img_vfx: Image = _g19_rig.main_viewport.get_texture().get_image()
			var eid_vfx: Image = _g19_rig.entity_id_viewport.get_texture().get_image()
			var max_shal_dt: float = 0.0
			for sy_i in [-32, -30, -28]:
				for sx in range(-45, 5, 2):
					var wp_s: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(float(sx), float(sy_i), 0.0))
					max_shal_dt = maxf(max_shal_dt, absf(_g19_lum(img_vfx.get_pixel(wp_s.x, wp_s.y)) - _g19_lum(_g19_img_a.get_pixel(wp_s.x, wp_s.y))))
			var wp_deep: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-20.0, 0.0, 0.0))
			var wp_shd: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(68.0, -30.0, 0.0))
			var wp_sun: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-25.0, -30.0, 0.0))
			_assert_true(max_shal_dt >= 0.02 and absf(_g19_lum(img_vfx.get_pixel(wp_deep.x, wp_deep.y)) - _g19_lum(_g19_img_a.get_pixel(wp_deep.x, wp_deep.y))) <= 0.01, "CAUSTICS shallow/deep check failed")
			_assert_true(_g19_decode_eid_slot(eid_vfx.get_pixel(wp_shd.x, wp_shd.y)) == 0 and _g19_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) < _g19_lum(img_vfx.get_pixel(wp_sun.x, wp_sun.y)) - 0.02 and absf(_g19_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) - _g19_lum(_g19_img_a.get_pixel(wp_shd.x, wp_shd.y))) <= 0.01, "CAUSTICS shadow check failed")
			var max_spark: float = 0.0
			var sp_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-60.0, 40.0, 14.0))
			for oy in range(-12, 13):
				for ox in range(-12, 13):
					var c: Color = img_vfx.get_pixel(clampi(sp_px.x + ox, 0, img_vfx.get_width() - 1), clampi(sp_px.y + oy, 0, img_vfx.get_height() - 1))
					max_spark = maxf(max_spark, maxf(c.r, maxf(c.g, c.b)))
			var beam_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(0.0, -20.0, 10.0))
			var beam_c: Color = img_vfx.get_pixel(beam_px.x, beam_px.y)
			var smk_px: Vector2i = _g19_world_to_vp_px(_g19_rig, img_vfx, Vector3(-40.0, 10.0, 12.0))
			_assert_true(max_spark > 1.02 and maxf(beam_c.r, maxf(beam_c.g, beam_c.b)) > 1.02 and img_vfx.get_pixel(smk_px.x, smk_px.y).a >= 0.995, "HDR-SPARKS/BEAM/SMOKE failed")
			_g19_dict["max_spark"] = max_spark
		if _g19_tick == 14: _g19_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
		return false

	if _g19_tick <= 38:
		var tel9: Dictionary = _g19_rig.render_frame([shd_tower], light, dt)
		if _g19_tick == 38:
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99 and int(tel9["draw_calls_vfx"]) == 0 and int(tel9["draw_calls_total"]) <= 4, "VFX 9/9 sleep failed")
			print("PASS CAUSTICS-SPARKS-VFX-VK: 6FPS_Caustics=OK | HDR_Spark=%.3f | VFX<=2DC | 9/9_Sleep=OK" % float(_g19_dict["max_spark"]))
			return true
		return false
	return false


func _g19_step_vk_stage10_trauma() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_rig = _VoxelViewportRig.new()
		_g19_rig.size = Vector2(480, 270)
		_root_node.add_child(_g19_rig)
		_g19_rig.ensure_initialized()
		_g19_terr = _HeightMapTerrain.new()
		_g19_terr.grid_w = 161; _g19_terr.grid_d = 161
		_g19_terr.build_demo_terrain()
		_g19_terr.carve_river_channel(-32.0, 36.0, 8.0, 0.0, 0.0)
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "particles": false})
		_g19_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_g19_rig.set_camera(Vector3(10.3, 5.7, 0.0), 0.0, 1.0, 42.8)

	var tk := {"id": "tk_tr", "asset_id": "grizzly", "pos_vs": Vector3(12.0, 4.0, _g19_terr.sample_height(12.0, 4.0)), "use_team": true, "team_color": Color(0.2, 0.85, 1.0)}
	var ents := [tk]
	if _g19_tick <= 5:
		_g19_rig.render_frame(ents, {}, dt)
		if _g19_tick == 5:
			_g19_dict["hash_clean"] = _g19_rig.compute_lockstep_hash(ents)
			_g19_dict["sim_c0"] = _g19_rig.get_render_center_vs()
			_g19_dict["grass_pos0"] = (_g19_env.get("grass_mmi") as Node3D).position
			_g19_dict["terr_pos0"] = _g19_terr.position
			_g19_dict["scr0"] = _g19_rig.world_to_screen(tk["pos_vs"])
			_g19_dict["hud0"] = _g19_rig.get_entity_hud_rect_px(tk, true)
			_g19_dict["refl_pos0"] = (_g19_env.get("water_reflection_camera") as Camera3D).global_position
		return false

	if _g19_tick == 6:
		_g19_rig.add_camera_trauma(0.90)
		var tpx: Vector2i = _g19_rig.get_trauma_px()
		_assert_true(tpx != Vector2i.ZERO, "TRAUMA-VK expected non-zero integer _trauma_px")
		_g19_rig.render_frame(ents, {}, dt)
		_assert_true(_g19_rig.get_render_center_vs().distance_to(_g19_dict["sim_c0"]) < 1e-4, "TRAUMA-VK sim_center_vs drifted")
		_assert_true((_g19_env.get("grass_mmi") as Node3D).position.distance_to(_g19_dict["grass_pos0"]) < 1e-4, "TRAUMA-VK grass drifted")
		_assert_true(_g19_terr.position.distance_to(_g19_dict["terr_pos0"]) < 1e-4, "TRAUMA-VK clipmap drifted")
		_g19_dict["tpx"] = tpx
		var scr1: Vector2 = _g19_rig.world_to_screen(tk["pos_vs"])
		var hud1: Rect2 = _g19_rig.get_entity_hud_rect_px(tk, true)
		var hud_delta: Vector2 = hud1.position - (_g19_dict["hud0"] as Rect2).position
		var scr_delta: Vector2 = scr1 - (_g19_dict["scr0"] as Vector2)
		_assert_true(scr_delta.length() > 1.0 and hud_delta.distance_to(scr_delta) <= 1.0, "TRAUMA-VK HUD delta mismatch")
		var wrc1: Camera3D = _g19_env.get("water_reflection_camera")
		var trauma_vs: Vector3 = _g19_rig.get_present_center_vs() - _g19_rig.get_render_center_vs()
		var expected_refl_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(Vector3(trauma_vs.x, trauma_vs.y, -trauma_vs.z))
		_assert_true(trauma_vs.length() > 1.0 and (wrc1.global_position - (_g19_dict["refl_pos0"] as Vector3)).distance_to(expected_refl_gd) < 1e-3, "TRAUMA-VK reflection camera mismatch")
		_g19_dict["scr1"] = scr1; _g19_dict["hash_trauma"] = _g19_rig.compute_lockstep_hash(ents)
		return false

	if _g19_tick == 7:
		var picked: Dictionary = _g19_rig.pick_entity_pixel_accurate((_g19_dict["scr1"] as Vector2) + Vector2(0.0, -6.0), ents)
		_assert_true(str(picked.get("id", "")) == "tk_tr" and int(_g19_dict["hash_clean"]) == int(_g19_dict["hash_trauma"]), "TRAUMA-VK picking/lockstep failed")
		print("PASS TRAUMA-VK: tpx=%s | Grass+Clipmap+8/9+HUD+Picking=0Drift | Lockstep=BitExact" % str(_g19_dict["tpx"]))
		return true
	return false


func _g19_step_vk_stage11_v150_showcase_filmstrip_gwmbg_gpu() -> bool:
	var dt: float = 1.0 / 60.0
	if _g19_tick == 1:
		_g19_make_vk_rig()
		_g19_rig.set_gpu_profiling(true)
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_metal2", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 2, "normal": n})
		_g19_register_synthetic_asset(_g19_rig.batch, "cube_concrete6", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 6, "normal": n})
		_g19_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		var off_ents: Array[Dictionary] = []
		var on_ents: Array[Dictionary] = []
		for i in range(40):
			var p := Vector3(-140.0 + float(i % 8) * 38.0, -80.0 + float(i / 8) * 38.0, 0.0)
			off_ents.append({"id": "c6_%d" % i, "asset_id": "cube_concrete6", "pos_vs": p})
			on_ents.append({"id": "m2_%d" % i, "asset_id": "cube_metal2", "pos_vs": p})
		_g19_dict["off_ents"] = off_ents
		_g19_dict["on_ents"] = on_ents

	# Phase A (Ticks 1..16): Identical-resolution steady-state GW-MBG main_gpu_ms delta (Concrete vs Brushed Metal)
	if _g19_tick <= 8:
		_g19_rig.render_frame(_g19_dict["off_ents"], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt)
		if _g19_tick == 8:
			_g19_dict["gpu_off"] = _g19_rig.get_gpu_frame_timings()
		return false
	if _g19_tick <= 16:
		_g19_rig.render_frame(_g19_dict["on_ents"], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, dt)
		if _g19_tick == 16:
			var gpu_off: Dictionary = _g19_dict["gpu_off"]
			var gpu_on: Dictionary = _g19_rig.get_gpu_frame_timings()
			var d_main: float = float(gpu_on["main_gpu_ms"]) - float(gpu_off["main_gpu_ms"])
			var is_sw: bool = bool(gpu_on["is_software_vulkan"])
			if not is_sw:
				_assert_true(d_main < 0.05, "GW-MBG GPU main_gpu_ms delta=%.4f ms exceeded < 0.05 ms budget" % d_main)
			print("PASS GW-MBG-GPU: off=%.3f ms -> on=%.3f ms (delta=%+.3f ms | %s)" % [
				float(gpu_off["main_gpu_ms"]), float(gpu_on["main_gpu_ms"]), d_main,
				"software_llvmpipe" if is_sw else "hardware_gpu_<0.05ms"
			])
		return false

	# Phase B (Ticks 17..26): Rich v1.5.0 Showcase + capture_ai_diagnostic_sheet() + capture_filmstrip_png()
	if _g19_tick == 17:
		_g19_rig.set_gpu_profiling(false)
		_g19_terr.build_demo_terrain()
		for i in range(_g19_terr.heights.size()):
			_g19_terr.heights[i] += 2.5
		_g19_terr.carve_river_channel(-64.0, 32.0, 8.5, 10.0, 0.0)
		_g19_terr.set_biome_preset("temperate")
		_g19_terr.add_platform({"id": "v150_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
		_g19_rig.attach_terrain(_g19_terr)
		_g19_env = _g19_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.75, "particles": true})
		_g19_vfx = _g19_rig.enable_vfx()
		_g19_register_pine_prop(_g19_rig.batch, "pine_16")
		_g19_rig.set_camera(Vector3(-8.0, -18.0, 0.0), 0.0, 0.95, 42.8)

	var v150_light := {
		"sun_az_deg": 315.0, "sun_el_deg": 42.0, "shadow_strength": 0.58,
		"shading_bands": 5, "hue_shift_strength": 0.38,
		"oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45,
		"mist_density": 0.22, "mist_base_z": 0.0, "mist_falloff_h": 18.0, "bloom_eff": 0.85,
		"point_lights": [
			{"pos_vs": Vector3(-38.0, 14.0, 18.0), "radius": 88.0, "color": Color(1.0, 0.56, 0.18), "intensity": 2.2, "hero_shadow": true},
			{"pos_vs": Vector3(0.0, -64.0, 8.0), "radius": 72.0, "color": Color(0.24, 0.88, 1.0), "intensity": 2.0, "hero_shadow": true},
		],
	}
	var make_v150_ents := func(step_idx: int) -> Array[Dictionary]:
		var tk_x: float = -34.0 + float(step_idx) * 3.8
		var tur_yaw: float = deg_to_rad(-25.0 + float(step_idx) * 7.5)
		var gs_x: float = -64.0 + float(step_idx) * 6.5
		var q_slope: Quaternion = _VoxelHandback.quat_from_zyx_vs(deg_to_rad(18.0), deg_to_rad(6.5), deg_to_rad(-4.0))
		return [
			{"id": "v150_fac", "asset_id": "power_factory", "pos_vs": Vector3(-92.0, 22.0, _g19_terr.sample_height(-92.0, 22.0) - 2.0), "is_static_building": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "v150_br", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -64.0, 0.0), "is_static_building": true, "is_overhang": true},
			{"id": "v150_tk_tilt", "asset_id": "grizzly", "pos_vs": Vector3(tk_x, 12.0, _g19_terr.sample_height(tk_x, 12.0)), "quat_vs": q_slope, "selected": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16), "part_poses": {"grizzly-turret": {"yaw_rad": tur_yaw}}},
			{"id": "v150_tk_wade", "asset_id": "grizzly", "pos_vs": Vector3(44.0, -54.0, _g19_terr.sample_height(44.0, -54.0)), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-135.0)), "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "v150_mech", "asset_id": "mech_walker", "pos_vs": Vector3(-28.0, -24.0, _g19_terr.sample_height(-28.0, -24.0)), "clip": "walk", "clip_time": float(step_idx) * 0.12, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
			{"id": "v150_gs", "asset_id": "gunship", "pos_vs": Vector3(gs_x, -36.0, 38.0), "caster_layer": 1, "use_team": true, "team_color": Color(0.24, 0.80, 0.98)},
			{"id": "v150_pine_a", "asset_id": "pine_16", "pos_vs": Vector3(-4.0, 26.0, _g19_terr.sample_height(-4.0, 26.0)), "elastic_flex": 1.0},
			{"id": "v150_pine_b", "asset_id": "pine_16", "pos_vs": Vector3(22.0, 22.0, _g19_terr.sample_height(22.0, 22.0)), "elastic_flex": 1.0},
			{"id": "v150_pine_c", "asset_id": "pine_16", "pos_vs": Vector3(42.0, 10.0, _g19_terr.sample_height(42.0, 10.0)), "elastic_flex": 1.0},
		]

	if _g19_tick <= 24:
		var e_show: Array[Dictionary] = make_v150_ents.call(0)
		if _g19_tick == 20:
			_g19_env.call("push_emitter", {"pos_vs": Vector3(-18.0, 18.0, 4.0), "radius": 72.0, "strength": 1.5, "type": 3, "scorch": 0.2})
			_g19_vfx.spawn_beam(Vector3(-34.0, 12.0, 14.0), Vector3(44.0, -54.0, 8.0), Color(0.25, 0.95, 1.0), 2.5, 2.2, 0.6)
			_g19_vfx.spawn_shockwave(Vector3(-12.0, 16.0, 4.0), 28.0, Color(1.0, 0.72, 0.22), 0.22, 1.6, 0.6)
			_g19_vfx.spawn_muzzle_flash(Vector3(-24.0, 14.0, 14.0), Color(1.0, 0.85, 0.35), 4.5, 2.0, 0.5)
			_g19_vfx.spawn_smoke_plume(Vector3(-42.0, 20.0, 12.0), 6.0, Color(0.32, 0.34, 0.38), 0.8, 0.72)
			_g19_env.call("spawn_particles", {"count": 20, "pos_vs": Vector3(-20.0, 14.0, 12.0), "speed": 4.0, "spread_z": 6.0, "life": 0.8, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.65, 0.18)})
		_g19_rig.render_frame(e_show, v150_light, dt)
		return false

	if _g19_tick == 25:
		var sheet: Image = _g19_rig.capture_ai_diagnostic_sheet("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_ai_diagnostic_sheet.png")
		_assert_true(sheet != null and not sheet.is_empty(), "G19 v150_ai_diagnostic_sheet.png capture failed")
		if sheet != null:
			var s_min_a: float = 1.0
			for py in range(sheet.get_height()):
				for px in range(sheet.get_width()): s_min_a = minf(s_min_a, sheet.get_pixel(px, py).a)
			_assert_true(s_min_a >= 0.995, "G19 v150_ai_diagnostic_sheet.png must be 100%% opaque (min_a=%.4f)" % s_min_a)
		return false

	if _g19_tick == 26:
		var sim_step := func(i: int, step_dt: float) -> void:
			_g19_env.call("push_emitter", {"id": "film_dw", "pos_vs": Vector3(-16.0 + float(i) * 4.0, 18.0, 4.0), "radius": 68.0, "strength": 1.6, "type": 2})
			if i == 2:
				_g19_vfx.spawn_shockwave(Vector3(10.0, -10.0, 4.0), 34.0, Color(0.25, 0.92, 1.0), 0.22, 1.6, 0.5)
				_g19_vfx.spawn_beam(Vector3(-34.0 + float(i) * 3.8, 12.0, 14.0), Vector3(44.0, -54.0, 8.0), Color(0.35, 0.98, 1.0), 2.8, 2.4, 0.4)
			var tel_f: Dictionary = _g19_rig.render_frame(make_v150_ents.call(i), v150_light, step_dt)
			_assert_true(int(tel_f["parts_raymarch"]) == 0, "G19 showcase OPRT-8 tilted tank & IHES pine must stay 0 raymarch")
		var strip: Image = _g19_rig.capture_filmstrip_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_filmstrip_6f.png", sim_step, 6, 0.04)
		_assert_true(strip != null and not strip.is_empty(), "G19 capture_filmstrip_png() returned null/empty")
		if strip != null:
			var vp_sz: Vector2i = _g19_rig.main_viewport.size
			_assert_true(strip.get_width() == vp_sz.x * 6 and strip.get_height() == vp_sz.y, "G19 filmstrip dimensions %dx%d != %dx%d" % [strip.get_width(), strip.get_height(), vp_sz.x * 6, vp_sz.y])
			var f_min_a: float = 1.0
			for py in range(0, strip.get_height(), 2):
				for px in range(0, strip.get_width(), 2):
					f_min_a = minf(f_min_a, strip.get_pixel(px, py).a)
			_assert_true(f_min_a >= 0.995, "G19 capture_filmstrip_png() must be 100%% opaque (min_a=%.4f)" % f_min_a)
			var min_motion: float = 999.0
			for fi in range(1, 6):
				var acc_d: float = 0.0; var cnt_d: int = 0
				for py in range(0, vp_sz.y, 4):
					for px in range(0, vp_sz.x, 4):
						var ca: Color = strip.get_pixel((fi - 1) * vp_sz.x + px, py)
						var cb: Color = strip.get_pixel(fi * vp_sz.x + px, py)
						acc_d += absf(ca.r - cb.r) + absf(ca.g - cb.g) + absf(ca.b - cb.b)
						cnt_d += 1
				min_motion = minf(min_motion, acc_d / float(maxi(1, cnt_d)))
			_assert_true(min_motion > 0.002, "G19 filmstrip expected visible frame-to-frame motion (min_diff=%.5f)" % min_motion)
			print("PASS G19-SHOWCASE-FILMSTRIP: DiagSheet=v150_ai_diagnostic_sheet.png(a=1.0) | Filmstrip=v150_filmstrip_6f.png(%dx%d, a=1.0, min_motion=%.5f)" % [
				strip.get_width(), strip.get_height(), min_motion
			])
		return true
	return false


## ==================== LIVE VULKAN G20-PathA (SPRITESTACK2D OKLAB) ====================
func _g20_build_synthetic_test_images() -> void:
	_g20_color_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)
	_g20_normal_img = Image.create(64, 32, false, Image.FORMAT_RGBA8)
	for y in range(32):
		for x in range(64):
			if y < 16:
				_g20_color_img.set_pixel(x, y, Color(0.60, 0.60, 0.60, 1.0))
				if x < 16:
					_g20_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 32:
					_g20_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					var t: float = float(x - 32) / 31.0
					var nx: float = lerpf(-0.45, 0.80, t)
					var nz: float = 0.6
					var ny: float = sqrt(maxf(0.0, 1.0 - nx * nx - nz * nz))
					_g20_normal_img.set_pixel(x, y, Color(nx * 0.5 + 0.5, ny * 0.5 + 0.5, nz * 0.5 + 0.5, 1.0))
			else:
				if x < 16:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[1])
					_g20_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))
				elif x < 32:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[2])
					_g20_normal_img.set_pixel(x, y, Color(0.1, 0.5, 0.8, 1.0))
				elif x < 48:
					_g20_color_img.set_pixel(x, y, _g20_palette_colors[3])
					_g20_normal_img.set_pixel(x, y, Color(0.9, 0.5, 0.8, 1.0))
				else:
					_g20_color_img.set_pixel(x, y, Color(0.52, 0.62, 0.72, 1.0))
					_g20_normal_img.set_pixel(x, y, Color(0.5, 0.5, 1.0, 1.0))


func _g20_start_vulkan_live_check() -> void:
	_g20_pending = true
	_g20_tick = 0
	_g20_create_temp_stack_asset()
	_g20_build_synthetic_test_images()
	var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
	var empty_tex := ImageTexture.create_from_image(empty_img)

	_g20_vp = SubViewport.new()
	_g20_vp.size = Vector2i(64, 32)
	_g20_vp.transparent_bg = true; _g20_vp.use_hdr_2d = false; _g20_vp.snap_2d_transforms_to_pixel = true
	_g20_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_g20_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_root_node.add_child(_g20_vp)

	_g20_mat = ShaderMaterial.new()
	_g20_mat.shader = ResourceLoader.load(_G20_SHADER_PATH) as Shader
	_g20_mat.set_shader_parameter("normal_tex", ImageTexture.create_from_image(_g20_normal_img))
	_g20_mat.set_shader_parameter("emissive_tex", empty_tex)
	_g20_mat.set_shader_parameter("team_tex", empty_tex)
	_g20_mat.set_shader_parameter("use_normal_sun", true)
	_g20_mat.set_shader_parameter("sun_dir", Vector3(0.8, 0.0, 0.6))
	_g20_mat.set_shader_parameter("use_team_color", false)
	_g20_mat.set_shader_parameter("use_emissive", false)
	_g20_mat.set_shader_parameter("palette_lock_enabled", false)
	_g20_mat.set_shader_parameter("shading_bands", 0)
	_g20_mat.set_shader_parameter("hue_shift_strength", 0.0)
	var pal_rgb := PackedVector3Array(); var pal_ok := PackedVector3Array()
	for c in _g20_palette_colors:
		pal_rgb.append(Vector3(c.r, c.g, c.b)); pal_ok.append(_g20_rgb_to_oklab(c))
	_g20_mat.set_shader_parameter("palette_count", _g20_palette_colors.size())
	_g20_mat.set_shader_parameter("palette_rgb", pal_rgb)
	_g20_mat.set_shader_parameter("palette_oklab", pal_ok)

	_g20_sprite = Sprite2D.new()
	_g20_sprite.centered = false; _g20_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_g20_sprite.texture = ImageTexture.create_from_image(_g20_color_img)
	_g20_sprite.material = _g20_mat
	_g20_vp.add_child(_g20_sprite)

	_g20_stack_vp = SubViewport.new()
	_g20_stack_vp.size = Vector2i(32, 32)
	_g20_stack_vp.transparent_bg = true; _g20_stack_vp.use_hdr_2d = false
	_g20_stack_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_g20_stack_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_root_node.add_child(_g20_stack_vp)

	_g20_stack = _SpriteStack2D.new()
	_g20_stack.position = Vector2(16.0, 16.0)
	_g20_stack.auto_animate = false; _g20_stack.yaw_deg = 0.0; _g20_stack.pitch_deg = 45.0
	_g20_stack.pixel_scale = 2.0; _g20_stack.sun_az_deg = 0.0; _g20_stack.sun_elev_deg = 37.0; _g20_stack.shadow_mode = 2
	_g20_stack_vp.add_child(_g20_stack)
	_g20_stack.load_manifest(_G20_TEMP_DIR.path_join("metadata.json"))


func _step_g20_vulkan_live_check() -> bool:
	_g20_tick += 1
	if _g20_tick == 3:
		_g20_img_legacy = _g20_vp.get_texture().get_image()
		_g20_img_stack_legacy = _g20_stack_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 5)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.0)
		return false
	if _g20_tick == 6:
		_g20_img_banded_0 = _g20_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 5)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_g20_stack.shading_bands = 5; _g20_stack.hue_shift_strength = 0.40
		return false
	if _g20_tick == 9:
		_g20_img_banded_hs = _g20_vp.get_texture().get_image()
		_g20_img_stack_oklab = _g20_stack_vp.get_texture().get_image()
		_g20_mat.set_shader_parameter("shading_bands", 0)
		_g20_mat.set_shader_parameter("hue_shift_strength", 0.40)
		_g20_mat.set_shader_parameter("palette_lock_enabled", true)
		return false
	if _g20_tick == 12:
		_g20_img_pal_lock = _g20_vp.get_texture().get_image()
		_g20_evaluate_vulkan_results()
		_g20_vp.queue_free(); _g20_stack_vp.queue_free()
		_g20_vp = null; _g20_stack_vp = null; _g20_sprite = null; _g20_stack = null; _g20_mat = null
		_g20_color_img = null; _g20_normal_img = null
		_g20_img_legacy = null; _g20_img_banded_0 = null; _g20_img_banded_hs = null
		_g20_img_pal_lock = null; _g20_img_stack_legacy = null; _g20_img_stack_oklab = null
		return false
	if _g20_tick >= 14:
		_g20_cleanup_temp_asset()
		_g20_pending = false
		return true
	return false


func _g20_evaluate_vulkan_results() -> void:
	_assert_true(_g20_img_legacy != null and not _g20_img_legacy.is_empty(), "G20-PathA missing legacy frame")
	_assert_true(_g20_img_banded_0 != null and not _g20_img_banded_0.is_empty(), "G20-PathA missing banded_0 frame")
	_assert_true(_g20_img_banded_hs != null and not _g20_img_banded_hs.is_empty(), "G20-PathA missing banded_hs frame")
	_assert_true(_g20_img_pal_lock != null and not _g20_img_pal_lock.is_empty(), "G20-PathA missing palette_lock frame")
	if _g20_img_legacy == null or _g20_img_pal_lock == null:
		return

	var sun_u := Vector3(0.8, 0.0, 0.6)
	var max_legacy_drift: float = 0.0
	var smooth_lums := {}
	for x in range(64):
		var c_in: Color = _g20_color_img.get_pixel(x, 4)
		var n_enc: Color = _g20_normal_img.get_pixel(x, 4)
		var n_vec := Vector3(n_enc.r * 2.0 - 1.0, n_enc.g * 2.0 - 1.0, n_enc.b * 2.0 - 1.0).normalized()
		var mul: float = 0.68 + 0.56 * maxf(0.0, n_vec.dot(sun_u)) + maxf(0.0, 1.0 - absf(n_vec.z)) * 0.08
		var exp_r: float = clampf(c_in.r * mul, 0.0, 1.0)
		var got: Color = _g20_img_legacy.get_pixel(x, 4)
		max_legacy_drift = maxf(max_legacy_drift, maxf(absf(got.r - exp_r), maxf(absf(got.g - exp_r), absf(got.b - exp_r))))
		if x >= 32: smooth_lums[int(round(got.g * 255.0))] = true

	var sh_byte_err: int = abs(int(round(_g20_img_legacy.get_pixel(8, 4).r * 255.0)) - int(round(0.60 * (0.68 + 0.032) * 255.0)))
	var hi_byte_err: int = abs(int(round(_g20_img_legacy.get_pixel(24, 4).r * 255.0)) - int(round(0.60 * (0.68 + 0.56 + 0.032) * 255.0)))
	_assert_true(max_legacy_drift <= 0.0045 and sh_byte_err <= 1 and hi_byte_err <= 1, "G20-PathA legacy drift failed")

	var banded_lums := {}; var max_delta_l: float = 0.0
	for y in range(16):
		for x in range(64):
			var c0: Color = _g20_img_banded_0.get_pixel(x, y); var c1: Color = _g20_img_banded_hs.get_pixel(x, y)
			max_delta_l = maxf(max_delta_l, absf(_g20_rgb_to_oklab(c1).x - _g20_rgb_to_oklab(c0).x))
			if y == 4 and x >= 32: banded_lums[int(round(c0.g * 255.0))] = true
	var sh_db: float = _g20_rgb_to_oklab(_g20_img_banded_hs.get_pixel(8, 4)).z - _g20_rgb_to_oklab(_g20_img_banded_0.get_pixel(8, 4)).z
	var hi_db: float = _g20_rgb_to_oklab(_g20_img_banded_hs.get_pixel(24, 4)).z - _g20_rgb_to_oklab(_g20_img_banded_0.get_pixel(24, 4)).z
	_assert_true(sh_db < -0.008 and hi_db > 0.005 and max_delta_l < 0.008 and banded_lums.size() <= 7 and smooth_lums.size() >= 16, "G20-PathA Oklab/bands failed")

	var max_pal_byte_err: int = 0; var p1_exact_hits: int = 0
	for y in range(16, 32):
		for x in range(64):
			var px: Color = _g20_img_pal_lock.get_pixel(x, y)
			var best_err: int = 999
			for p in _g20_palette_colors:
				best_err = mini(best_err, maxi(abs(int(round(px.r * 255.0)) - int(round(p.r * 255.0))), maxi(abs(int(round(px.g * 255.0)) - int(round(p.g * 255.0))), abs(int(round(px.b * 255.0)) - int(round(p.b * 255.0))))))
			max_pal_byte_err = maxi(max_pal_byte_err, best_err)
			if x < 16 and abs(int(round(px.r * 255.0)) - int(round(_g20_palette_colors[1].r * 255.0))) == 0:
				p1_exact_hits += 1
	_assert_true(max_pal_byte_err == 0 and p1_exact_hits == 16 * 16, "G20-PathA palette lock double-gamma check failed")

	var stack_sh_db: float = _g20_rgb_to_oklab(_g20_img_stack_oklab.get_pixel(12, 16)).z - _g20_rgb_to_oklab(_g20_img_stack_legacy.get_pixel(12, 16)).z
	var stack_hi_db: float = _g20_rgb_to_oklab(_g20_img_stack_oklab.get_pixel(20, 16)).z - _g20_rgb_to_oklab(_g20_img_stack_legacy.get_pixel(20, 16)).z
	_assert_true(_g20_img_stack_oklab.get_pixel(12, 16).a > 0.9 and stack_sh_db < -0.008 and stack_hi_db > 0.005, "G20-PathA SpriteStack2D Vulkan render mismatch")
	print("PASS G20-PathA-VK: LegacyDrift=%.5f | Oklab(sh=%.5f, hi=+%.5f, max|ΔL|=%.5f) | PalLock(err=0, P1=256/256) | SpriteStack2D=OK" % [
		max_legacy_drift, sh_db, hi_db, max_delta_l
	])
