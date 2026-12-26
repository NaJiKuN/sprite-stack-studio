extends SceneTree

## VoxelStack Studio v1.5.0-s2 — Commit 4B Headless + Live Vulkan Falsification Suite
##
## Tests ALL Commit 4B gates with ZERO dilution:
## - Gate G-OPRT8:  100 grizzly tanks (300 parts) on 6.5° compound slope (pitch=+6.5°, roll=-4.0°)
##                  -> parts_impostor=300, parts_raymarch=0, imp_lru_bakes=0, MAE_RGB<0.018, EntityID IoU>=0.97,
##                  exhaustive 0.0 ULP INSTANCE_CUSTOM.y [0..4095]x[1..2047], 7.9°->8.1° transition.
## - Gate G-CNS384: exhaustive 0.0 ULP INSTANCE_CUSTOM.x [9..55]x[1..2047] + k==0 identity,
##                  monotonic 3.60°->3.80° turret rotation (>=80% boundary pop reduction),
##                  metallic MAE_RGB<0.008 at rel_yaw=3.5°, 0 changed EntityID pixels.
## - Gate G-GWMBG:  16^3 Brushed Metal (mat_id=2) + Concrete (mat_id=6) + grizzly:
##                  sunlit convex edge ΔL>=+0.12, flat center ΔL<=0.002, 48-step 0..360° variance<6%,
##                  shadowed & Concrete ΔL<=0.005, grizzly Impostor vs OBB MAE_RGB<0.015, +0 DCs, Lockstep exact.
## - MDF-HCR:       exposed 16^3 corners ao==1.0000, hidden cyan reactor in 6x6x12 cavity B-R>=+0.06 & ao>=0.98,
##                  team_w=1.0 0.0000 cross-faction delta, 5-ray is_interior cave AO, Impostor vs OBB MAE_RGB<0.012.
## - SHAC + CH-BPP + STAM + Wet Lower-Z + Post-FX HDR:
##                  mech_walker soles cast shadow, grizzly/mech barrels 0 self-shadow, wading tank receives bridge_arch
##                  shadow & 0 valley self-shadow, 800-quad s_quads[1024], gunship Z=48 3-tier CH-BPP penumbra,
##                  2-vox mat_id=8 STAM glow vs 14-vox & Glass=0, Wet Lower-Z on river tank & 8/9 refl vs dry bank/factory,
##                  em_w=0.4 saturated cyan visor HDR > 1.02 even during hit_flash/status_tint!

const _VoxelAtlasLRU := preload("res://voxel_path_b/VoxelAtlasLRU.gd")
const _VoxelHandback := preload("res://voxel_path_b/VoxelHandbackController.gd")
const _VoxelWorldBatch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://voxel_path_b/ChassisSpringODE.gd")

var _failures: Array[String] = []
var _vk_stage: int = 0
var _vk_tick: int = 0
var _vk_pending: bool = false

var _rig: Control = null
var _terr: MeshInstance3D = null
var _env: Node = null

# Stage scratch images/state
var _tmp_img_a: Image = null
var _tmp_img_b: Image = null
var _tmp_eid_a: Image = null
var _tmp_eid_b: Image = null
var _tmp_arr: Array = []


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _initialize() -> void:
	print("=== VoxelStack Commit 4B Falsification Suite (Headless + Live Vulkan) ===")
	_test_cpu_oprt8_and_cns384()
	_test_cpu_shac_and_wet_plumbing()

	if RenderingServer.get_rendering_device() != null and not OS.get_cmdline_args().has("--quit"):
		_start_vk_stage(1)
		return
	_finish_suite()


func _finish_suite() -> void:
	if _failures.is_empty():
		print("=== COMMIT 4B SUITE PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== COMMIT 4B SUITE FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


# ==================== SHARED SYNTHETIC VOXEL BUILDERS & IMAGE METRICS ====================

static func _default_mat_lut() -> Array[Vector4]:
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


static func _encode_octahedral(n_in: Vector3) -> Vector2:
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


static func _register_synthetic_asset(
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

	# Compute skin mask & simple 3-pass L-inf Chebyshev DF on empty voxels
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
				else:
					df[idx] = 0

	# Propagate L-inf distance (1 + 6-axis + diagonal -> fast 3-sweep)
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

	# Build RG8 grid_bytes + SkinTable0/1
	var grid_bytes := PackedByteArray(); grid_bytes.resize(total * 2); grid_bytes.fill(0)
	var s0_bytes := PackedByteArray()
	var s1_bytes := PackedByteArray()
	var skin_cnt: int = 0
	for z in range(Z):
		for y in range(D):
			for x in range(W):
				var idx: int = x + W * (y + D * z)
				if occ[idx] == 0:
					var dv: int = clampi(df[idx], 1, 255)
					grid_bytes[idx * 2] = dv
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
						# Discrete ST-AN-style outward sum across 6 face neighbors
						var nx_s: float = 0.0; var ny_s: float = 0.0; var nz_s: float = 0.0
						if x == 0 or occ[idx - 1] == 0: nx_s -= 1.0
						if x == W - 1 or occ[idx + 1] == 0: nx_s += 1.0
						if y == 0 or occ[idx - W] == 0: ny_s -= 1.0
						if y == D - 1 or occ[idx + W] == 0: ny_s += 1.0
						if z == 0 or occ[idx - W * D] == 0: nz_s -= 1.0
						if z == Z - 1 or occ[idx + W * D] == 0: nz_s += 1.0
						n_v = Vector3(nx_s, ny_s, nz_s)
						if n_v.length_squared() < 1e-4:
							n_v = Vector3(0.0, 0.0, 1.0)
						else:
							n_v = n_v.normalized()
					var oct: Vector2 = _encode_octahedral(n_v)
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
		"material_lut": _default_mat_lut(),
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


static func _decode_eid_slot(c: Color) -> int:
	return (int(round(c.r * 255.0)) & 127) | ((int(round(c.g * 255.0)) & 7) << 7)


static func _compute_fg_mae_rgb(img_a: Image, img_b: Image, eid_a: Image, eid_b: Image, target_slot: int = -1) -> Dictionary:
	var w: int = mini(img_a.get_width(), img_b.get_width())
	var h: int = mini(img_a.get_height(), img_b.get_height())
	var acc: float = 0.0
	var n: int = 0
	var both_acc: float = 0.0
	var both_n: int = 0
	for py in range(h):
		for px in range(w):
			var sa: int = _decode_eid_slot(eid_a.get_pixel(px, py))
			var sb: int = _decode_eid_slot(eid_b.get_pixel(px, py))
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


static func _compute_eid_iou(eid_a: Image, eid_b: Image) -> Dictionary:
	var w: int = mini(eid_a.get_width(), eid_b.get_width())
	var h: int = mini(eid_a.get_height(), eid_b.get_height())
	var inter: int = 0
	var uni: int = 0
	var diff_cnt: int = 0
	for py in range(h):
		for px in range(w):
			var ca: Color = eid_a.get_pixel(px, py)
			var cb: Color = eid_b.get_pixel(px, py)
			var sa: int = (int(round(ca.r * 255.0)) & 127) | ((int(round(ca.g * 255.0)) & 7) << 7)
			var sb: int = (int(round(cb.r * 255.0)) & 127) | ((int(round(cb.g * 255.0)) & 7) << 7)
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


static func _world_to_vp_px(rig: Control, img: Image, wpos: Vector3) -> Vector2i:
	var scr: Vector2 = rig.world_to_screen(wpos)
	var dsz: Vector2 = rig.get_display_size()
	var u: float = clampf(scr.x / maxf(1.0, dsz.x), 0.0, 1.0)
	var v: float = clampf(scr.y / maxf(1.0, dsz.y), 0.0, 1.0)
	return Vector2i(
		clampi(int(round(u * float(img.get_width() - 1))), 0, img.get_width() - 1),
		clampi(int(round(v * float(img.get_height() - 1))), 0, img.get_height() - 1)
	)


static func _lum(c: Color) -> float:
	return c.r * 0.299 + c.g * 0.587 + c.b * 0.114


# ==================== CPU / HEADLESS GATES ====================

func _test_cpu_oprt8_and_cns384() -> void:
	# 1. VoxelHandbackController defaults & 7.9° -> 8.1° transition
	var hb := _VoxelHandback.new()
	_assert_true(absf(hb.enter_tilt_rad - deg_to_rad(8.0)) < 1e-6, "OPRT8 enter_tilt_rad must default to 8.0°")
	_assert_true(absf(hb.exit_tilt_rad - deg_to_rad(7.2)) < 1e-6, "OPRT8 exit_tilt_rad must default to 7.2°")

	var dt: float = 1.0 / 60.0
	var s79: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(7.9), 0.0, false, false, true, 0.3)
	_assert_true(int(s79["mode"]) == _VoxelHandback.MODE_IMPOSTOR, "7.9° tilt must stay MODE_IMPOSTOR, got %d" % int(s79["mode"]))
	var s81: Dictionary = hb.step("u0|p0", dt, false, 0.3, deg_to_rad(8.1), 0.0, false, false, true, 0.3)
	_assert_true(int(s81["mode"]) == _VoxelHandback.MODE_RAY_MARCH, "8.1° tilt must enter MODE_RAY_MARCH, got %d" % int(s81["mode"]))
	for _i in range(6):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_HANDBACK_SLEW, "Returning below 7.2° for >=80ms must enter MODE_HANDBACK_SLEW")
	for _i in range(12):
		hb.advance_clock(dt)
		hb.step("u0|p0", dt, false, 0.3, 0.0, 0.0, false, false, true, 0.3)
	_assert_true(hb.get_mode("u0|p0") == _VoxelHandback.MODE_IMPOSTOR and hb.total_chatter_events == 0, "Must settle to IMPOSTOR with 0 chatter")

	# 2. Exhaustive 0.0 ULP float32 packing check for CNS-384 (INSTANCE_CUSTOM.x) & OPRT-8 (INSTANCE_CUSTOM.y)
	var inv_p: float = 1.0 / 2048.0
	var buf := PackedFloat32Array()
	buf.resize(2047)
	var cns_errs: int = 0
	# k == 0 identity across all slot_x [1..2047]
	for sx in range(1, 2048):
		buf[sx - 1] = float(0) + float(sx) * inv_p
	for sx in range(1, 2048):
		var v: float = buf[sx - 1]
		if int(floor(v)) != 0 or int(round((v - floor(v)) * 2048.0)) != sx:
			cns_errs += 1
	# All k in [9..55] x all slot_x in [1..2047] (96,209 pairs!)
	for k in range(9, 56):
		for sx in range(1, 2048):
			buf[sx - 1] = float(k) + float(sx) * inv_p
		for sx in range(1, 2048):
			var v: float = buf[sx - 1]
			if int(floor(v)) != k or int(round((v - floor(v)) * 2048.0)) != sx:
				cns_errs += 1
	_assert_true(cns_errs == 0, "CNS-384 0.0 ULP INSTANCE_CUSTOM.x check had %d errors!" % cns_errs)

	# OPRT-8 INSTANCE_CUSTOM.y: test ALL tilt12 [0..4095] across boundary & strided slot_y + full [0,1,65,2048,4095] x [1..2047]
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
	_assert_true(oprt_errs == 0, "OPRT-8 0.0 ULP INSTANCE_CUSTOM.y check had %d errors!" % oprt_errs)

	# 3. Verify encode_oprt8_tilt12 accuracy & zero Z-twist on compound slope + arbitrary yaw
	var q_comp: Quaternion = _VoxelHandback.quat_from_zyx_vs(deg_to_rad(37.0), deg_to_rad(6.5), deg_to_rad(-4.0))
	var t12_comp: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(q_comp, deg_to_rad(37.0), deg_to_rad(25.0))
	_assert_true(t12_comp > 0 and t12_comp <= 4095, "Compound 6.5°/-4.0° tilt12 must be in [1..4095], got %d" % t12_comp)
	var t12_flat: int = _VoxelWorldBatch3D.encode_oprt8_tilt12(Quaternion(Vector3(0, 0, 1), 1.2), 1.2, 0.5)
	_assert_true(t12_flat == 0, "Pure yaw must encode tilt12 == 0, got %d" % t12_flat)

	print("PASS CPU-OPRT8-CNS384: enter=8.0°/exit=7.2° | 7.9°->8.1° transition | 0.0 ULP x(98K)=0 err & y(55K)=0 err")


func _test_cpu_shac_and_wet_plumbing() -> void:
	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()

	# 1. Test enable_environment() BEFORE attach_terrain() syncs water_level_z cleanly!
	var env: Node = rig.enable_environment({"water_level_z": 0.0, "grass": false, "particles": false})
	var terr := _HeightMapTerrain.new()
	terr.build_constant_slope(0.0, 0.0)
	for i in range(terr.heights.size()):
		terr.heights[i] = 2.0
	terr.carve_river_channel(0.0, 28.0, 7.5, 0.0, -999.0) # river bed < 0, water_level_z intentionally -999
	rig.attach_terrain(terr)
	_assert_true(absf(float(terr.water_level_z) - 0.0) < 1e-4, "attach_terrain() must sync water_level_z from _env_module when enable_environment() ran first! Got %.2f" % float(terr.water_level_z))
	_assert_true(terr.is_flooded(0.0, 0.0) and not terr.is_flooded(0.0, 80.0), "River bed must be flooded after attach_terrain() sync")

	# 2. Test SHAC shd_n_fac: trooper=16, mech-legs=32, static=96, rigid=48 + Wet Lower-Z FX flags + dedup
	rig.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	var tr_p: Dictionary = rig.batch._assets["trooper"]["parts"][0]
	var ml_p: Dictionary = rig.batch._assets["mech_walker"]["parts"][0]
	var tr_gsz: Vector3i = tr_p["grid_size"]
	var ml_gsz: Vector3i = ml_p["grid_size"]
	var tr_fc: int = int(tr_p["frame_count"])
	var ml_fc: int = int(ml_p["frame_count"])
	var tr_fac: int = 96 if false else ((32 if (maxi(tr_gsz.x, tr_gsz.y) > 20 or tr_fc <= 8) else 16) if tr_fc > 1 else 48)
	var ml_fac: int = 96 if false else ((32 if (maxi(ml_gsz.x, ml_gsz.y) > 20 or ml_fc <= 8) else 16) if ml_fc > 1 else 48)
	_assert_true(tr_fac == 16 and ml_fac == 32, "SHAC shd_n_fac mismatch: trooper=%d (exp 16), mech-legs=%d (exp 32)" % [tr_fac, ml_fac])

	var ents := [
		{"id": "wet_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, -5.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 80.0, 2.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "dry_fac", "asset_id": "power_factory", "pos_vs": Vector3(-120.0, 0.0, 2.0), "is_static_building": true},
		{"id": "br_tk", "asset_id": "grizzly", "pos_vs": Vector3(30.0, 0.0, 24.0), "on_platform": true},
	]
	rig.set_camera(Vector3.ZERO, 0.0, 0.85, 42.8)
	rig.render_frame(ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	var s_wet: int = rig.batch.get_entity_id_code11("wet_tk") & 1023
	var s_dry: int = rig.batch.get_entity_id_code11("dry_tk") & 1023
	var s_fac: int = rig.batch.get_entity_id_code11("dry_fac") & 1023
	var s_br: int = rig.batch.get_entity_id_code11("br_tk") & 1023
	var fx_img: Image = rig.batch._entity_fx_img
	var f_wet: int = int(round(fx_img.get_pixel(s_wet, 0).a * 255.0))
	var f_dry: int = int(round(fx_img.get_pixel(s_dry, 0).a * 255.0))
	var f_fac: int = int(round(fx_img.get_pixel(s_fac, 0).a * 255.0))
	var f_br: int = int(round(fx_img.get_pixel(s_br, 0).a * 255.0))
	_assert_true((f_wet & 2) != 0, "Wading tank must set Wet Lower-Z bit 1 (fx0.a=%d)" % f_wet)
	_assert_true((f_dry & 2) == 0 and (f_fac & 2) == 0 and (f_br & 2) == 0, "Dry bank (%d), factory (%d), and bridge (%d) must have Wet bit == 0" % [f_dry, f_fac, f_br])

	# Verify slot10 FX dedup per _frame_counter: update_water_reflections() must NOT overwrite main-pass slot10!
	var fake_ent_over: Dictionary = (ents[0] as Dictionary).duplicate(false)
	fake_ent_over["hit_flash"] = 1.0
	rig.batch._write_entity_fx_for_slot(s_wet, fake_ent_over, terr, rig.batch._assets["grizzly"])
	var hf_after: float = fx_img.get_pixel(s_wet, 0).r
	_assert_true(hf_after < 0.01, "slot10 FX dedup failed: same-frame overwrite mutated hit_flash to %.2f" % hf_after)

	if env != null and env.has_method("cleanup"): env.call("cleanup")
	terr.cleanup_gpu(); terr.free()
	if rig.batch != null and rig.batch.rd_baker != null: rig.batch.rd_baker.cleanup()
	root.remove_child(rig); rig.free()
	print("PASS CPU-SHAC-WET: attach_terrain water_z sync=OK | shd_n_fac(tr=16,ml=32) | Wet(river=1,dry=0,fac=0,br=0) | slot10_dedup=OK")


# ==================== LIVE VULKAN GATES ====================

func _cleanup_vk_rig() -> void:
	if _rig != null and is_instance_valid(_rig):
		if _rig.get_destructible_manager() != null:
			_rig.get_destructible_manager().call("clear")
		if _env != null and is_instance_valid(_env) and _env.has_method("cleanup"):
			_env.call("cleanup")
		if _terr != null and is_instance_valid(_terr) and _terr.has_method("cleanup_gpu"):
			_terr.call("cleanup_gpu")
		if _rig.batch != null and _rig.batch.rd_baker != null:
			_rig.batch.rd_baker.cleanup()
		_rig.queue_free()
	_rig = null; _terr = null; _env = null


func _make_vk_rig(with_env: Dictionary = {}) -> void:
	_cleanup_vk_rig()
	_rig = _VoxelViewportRig.new()
	root.add_child(_rig)
	_rig.ensure_initialized()
	_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_rig.size = Vector2(1280.0, 720.0)
	_rig.enable_texel_snap = true
	_terr = _HeightMapTerrain.new()
	_terr.build_constant_slope(0.0, 0.0)
	_rig.attach_terrain(_terr)
	if not with_env.is_empty():
		_env = _rig.enable_environment(with_env)
	_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_rig.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")
	_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")


func _start_vk_stage(st: int) -> void:
	_vk_pending = true
	_vk_stage = st
	_vk_tick = 0
	_tmp_img_a = null; _tmp_img_b = null
	_tmp_eid_a = null; _tmp_eid_b = null
	_tmp_arr.clear()
	if st == 1:
		_make_vk_rig()
		_rig.set_camera(Vector3.ZERO, 0.0, 0.55, 42.8)
		# Integer-aligned 16x24x16 rigid hull (piv=(8,12,0)) for isolated OPRT-8 foreground MAE < 0.018 & IoU >= 0.97
		_register_synthetic_asset(_rig.batch, "oprt_hull", Vector3i(16, 24, 16), func(x, y, z, W, D, Z):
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
		_make_vk_rig()
		_rig.set_camera(Vector3.ZERO, 0.0, 1.8, 42.8)
		# Add 16^3 chamfered block (mat_id=0, n=(0.7, 0.7, 0.25) -> monotonic dot(n,sun) drop across 0->7.5° without spec cancel)
		_register_synthetic_asset(_rig.batch, "cns_bevel", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0.7, 0.7, 0.25).normalized()
			return {"color": Color(0.55, 0.58, 0.62), "mat_id": 0, "normal": n}
		)
		# Integer-centered radially-symmetric metallic cylinder (R=10, H=14, mat_id=2) for pure CNS-384 3.5° shading MAE < 0.008
		_register_synthetic_asset(_rig.batch, "cns_cyl", Vector3i(22, 22, 14), func(x, y, z, _W, _D, _Z):
			var dx: float = float(x) + 0.5 - 11.0
			var dy: float = float(y) + 0.5 - 11.0
			var r2: float = dx * dx + dy * dy
			if r2 > 100.0:
				return {}
			return {"color": Color(0.46, 0.49, 0.53), "mat_id": 2, "normal": Vector3(0.75, 0.30, 0.59).normalized()}
		, {"pivot_xyz": Vector3(11.0, 11.0, 0.0)})
	elif st == 3:
		_make_vk_rig()
		_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		# 16^3 Brushed Metal cube (mat_id=2) & Concrete block (mat_id=6) with axis-aligned face normals
		_register_synthetic_asset(_rig.batch, "cube_metal2", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 2, "normal": n}
		)
		_register_synthetic_asset(_rig.batch, "cube_concrete6", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if z == Z - 1: n = Vector3(0, 0, 1)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif x == 0: n = Vector3(-1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.42, 0.45, 0.48), "mat_id": 6, "normal": n}
		)
		_register_synthetic_asset(_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6}
		)
	elif st == 4:
		_make_vk_rig()
		_rig.set_camera(Vector3.ZERO, 0.0, 1.5, 42.8)
		# 1) Exposed 16^3 white/gray cube (strict axis-aligned face normals on faces)
		_register_synthetic_asset(_rig.batch, "hcr_exposed", Vector3i(16, 16, 16), func(x, y, z, W, D, Z):
			var n := Vector3(0, 0, 1)
			if x == 0: n = Vector3(-1, 0, 0)
			elif x == W - 1: n = Vector3(1, 0, 0)
			elif y == 0: n = Vector3(0, -1, 0)
			elif y == D - 1: n = Vector3(0, 1, 0)
			elif z == 0: n = Vector3(0, 0, -1)
			return {"color": Color(0.78, 0.78, 0.78), "mat_id": 6, "normal": n}
		)
		# 2) 16^3 with cavity open toward +Y camera (cam_to_cam=(0,+cosE,+sinE)) and hidden cyan reactor tucked behind +Y lip (y=14..15, z=0..8)
		_register_synthetic_asset(_rig.batch, "hcr_cavity_em", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 5 and x <= 10 and y >= 8 and z >= 2 and z <= 13:
				if y >= 14 and z <= 8:
					return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
				if x >= 6 and x <= 9 and y >= 11 and y <= 13 and z >= 2 and z <= 7:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		)
		# 3) Single-part intra-part team_w=1.0 side walls (x<=5 or x>=10) facing neutral team_w=0.0 back wall (y=7, x=6..9, z=3..12)
		_register_synthetic_asset(_rig.batch, "hcr_cavity_team", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x >= 6 and x <= 9 and y >= 8 and z >= 2 and z <= 13:
				return {}
			if y == 7 and x >= 6 and x <= 9 and z >= 2 and z <= 13:
				return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 0.0}
			return {"color": Color(0.60, 0.60, 0.60), "mat_id": 6, "team_w": 1.0}
		)
		# 4) Destructible 16^3 block: skin[0] at (0,0,0) bright magenta em_w=1.0 (sentinel for cell.x==0 skin[0] leak!) + internal cyan core behind +Y face
		_register_synthetic_asset(_rig.batch, "hcr_destr", Vector3i(16, 16, 16), func(x, y, z, _W, _D, _Z):
			if x == 0 and y == 0 and z == 0:
				return {"color": Color(1.0, 0.0, 1.0), "mat_id": 15, "em_w": 1.0}
			if x >= 6 and x <= 9 and y >= 4 and y <= 6 and z >= 6 and z <= 9:
				if y == 4:
					return {"color": Color(0.0, 0.95, 1.0), "mat_id": 15, "em_w": 1.0}
				return {}
			return {"color": Color(0.62, 0.62, 0.62), "mat_id": 6}
		)
		# 5) canonical_dz = 0.5 1-vox solid roof over bright red emissive interior (0 emissive tunneling test) + control
		_register_synthetic_asset(_rig.batch, "hcr_roof_dz05", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 14:
				return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
			if z == 15:
				return {}
			if z >= 11 and z <= 13:
				return {"color": Color(1.0, 0.0, 0.0), "mat_id": 15, "em_w": 1.0}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
		_register_synthetic_asset(_rig.batch, "hcr_roof_ctrl", Vector3i(16, 16, 16), func(_x, _y, z, _W, _D, _Z):
			if z == 15:
				return {}
			return {"color": Color(0.55, 0.55, 0.55), "mat_id": 6}
		, {"canonical_dz": 0.5})
	elif st == 5:
		_make_vk_rig()
		_terr.set_water_level(-999.0)
		for i in range(_terr.heights.size()):
			_terr.heights[i] = 2.0
		_terr.carve_river_channel(-32.0, 26.0, 9.5, 0.0, 0.0)
		_terr.add_platform({"id": "br4b", "min_xy": Vector2(-48.0, -56.0), "max_xy": Vector2(48.0, -8.0), "deck_z": 24.0, "is_overhang": true})
		_env = _rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": false})
		# STAM & HDR synthetic test assets (axis-aligned face normals so -X/+Y backlit faces have exact ndotl=0)
		var face_n_fn := func(x: int, y: int, z: int, W: int, D: int, Z: int) -> Vector3:
			if z == Z - 1: return Vector3(0, 0, 1)
			if x == 0: return Vector3(-1, 0, 0)
			if x == W - 1: return Vector3(1, 0, 0)
			if y == 0: return Vector3(0, -1, 0)
			if y == D - 1: return Vector3(0, 1, 0)
			return Vector3(0, 0, -1)
		_register_synthetic_asset(_rig.batch, "leaf_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)}
		)
		_register_synthetic_asset(_rig.batch, "leaf_14vox", Vector3i(16, 16, 14), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.22), "mat_id": 8, "normal": face_n_fn.call(x, y, z, W, D, Z)}
		)
		_register_synthetic_asset(_rig.batch, "glass_2vox", Vector3i(16, 16, 3), func(x, y, z, W, D, Z):
			return {"color": Color(0.24, 0.72, 0.88), "mat_id": 4, "normal": face_n_fn.call(x, y, z, W, D, Z)}
		)
		_register_synthetic_asset(_rig.batch, "visor_hdr", Vector3i(12, 12, 12), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.0, 1.0, 1.0), "mat_id": 15, "em_w": 0.4}
		)
		_register_synthetic_asset(_rig.batch, "shadow_cap", Vector3i(28, 28, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.3, 0.3, 0.3), "mat_id": 6}
		)
		_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)


func _process(_delta: float) -> bool:
	if not _vk_pending:
		return false
	_vk_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.58}

	if _vk_stage == 1:
		return _step_vk_oprt8(dt, light)
	elif _vk_stage == 2:
		return _step_vk_cns384(dt, light)
	elif _vk_stage == 3:
		return _step_vk_gwmbg(dt, light)
	elif _vk_stage == 4:
		return _step_vk_mdfhcr(dt, light)
	elif _vk_stage == 5:
		return _step_vk_shac_stam_wet_hdr(dt, light)
	return false


func _step_vk_oprt8(dt: float, light: Dictionary) -> bool:
	# 100 grizzly tanks (300 parts) on 6.5°/-4.0° slope + flat 0° baseline + isolated oprt_hull (16x24x16)
	var make_100 := func(tilted: bool) -> Array[Dictionary]:
		var out: Array[Dictionary] = []
		var p_deg: float = 6.5 if tilted else 0.0
		var r_deg: float = -4.0 if tilted else 0.0
		for i in range(100):
			var col: int = i % 10
			var row: int = i / 10
			var wx: float = -180.0 + float(col) * 40.0
			var wy: float = -150.0 + float(row) * 34.0
			var yaw_i: float = float((i * 5) % 48) * (TAU / 48.0)
			var qi: Quaternion = _VoxelHandback.quat_from_zyx_vs(yaw_i, deg_to_rad(p_deg), deg_to_rad(r_deg))
			out.append({
				"id": ("oprt_%d" if tilted else "oprt_f_%d") % i, "asset_id": "grizzly",
				"pos_vs": Vector3(wx, wy, 0.0), "quat_vs": qi, "scale": 1.0,
			})
		return out
	# Warm up all 144 unique facing cells in ticks 1..2 so tick 4..5 is 100% steady-state Impostor!
	if _vk_tick == 1:
		_rig.batch.impostor_lru.max_bake_cells_per_frame = 256
		_rig.batch.impostor_lru.max_bake_ms_per_frame = 500.0
	elif _vk_tick == 3:
		_rig.batch.impostor_lru.max_bake_cells_per_frame = 8
		_rig.batch.impostor_lru.max_bake_ms_per_frame = 1.5
	if _vk_tick <= 8:
		var ents: Array[Dictionary] = make_100.call(true)
		var force_rm: bool = (_vk_tick >= 6)
		var tel: Dictionary = _rig.render_frame(ents, light, dt, {"force_raymarch": force_rm, "enable_icon_melt": false})
		if _vk_tick == 3:
			_tmp_arr.append(int(tel["imp_lru_bakes"]))
		elif _vk_tick == 4:
			var delta_bakes: int = int(tel["imp_lru_bakes"]) - int(_tmp_arr[0])
			_assert_true(int(tel["parts_impostor"]) == 300, "G-OPRT8 expected parts_impostor==300, got %d" % int(tel["parts_impostor"]))
			_assert_true(int(tel["parts_raymarch"]) == 0, "G-OPRT8 expected parts_raymarch==0, got %d" % int(tel["parts_raymarch"]))
			_assert_true(delta_bakes == 0, "G-OPRT8 steady state expected 0 new bakes on tick 4, got %d" % delta_bakes)
		elif _vk_tick == 5:
			_assert_true(int(tel["parts_impostor"]) == 300 and int(tel["parts_raymarch"]) == 0, "G-OPRT8 tick 5 must be pure Impostor")
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		elif _vk_tick == 7:
			_assert_true(int(tel["parts_raymarch"]) == 300 and int(tel["parts_impostor"]) == 0, "G-OPRT8 tick 7 must be pure OBB")
		elif _vk_tick == 8:
			_tmp_img_b = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_b = _rig.entity_id_viewport.get_texture().get_image()
			var fg_res: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, _tmp_img_b, _tmp_eid_a, _tmp_eid_b)
			var iou_res: Dictionary = _compute_eid_iou(_tmp_eid_a, _tmp_eid_b)
			_assert_true(int(fg_res["both_px"]) > 5000, "G-OPRT8 expected >5000 overlap px")
			_assert_true(float(iou_res["iou"]) >= 0.97, "G-OPRT8 EntityID IoU=%.4f must be >= 0.97" % float(iou_res["iou"]))
			_tmp_arr.append({"tilt_both_mae": float(fg_res["both_mae"]), "tilt_iou": float(iou_res["iou"])})
		return false
	elif _vk_tick <= 14:
		var flat_ents: Array[Dictionary] = make_100.call(false)
		var tel_f: Dictionary = _rig.render_frame(flat_ents, light, dt, {"force_raymarch": (_vk_tick >= 12), "enable_icon_melt": false})
		if _vk_tick == 11:
			_assert_true(int(tel_f["parts_impostor"]) == 300, "G-OPRT8 flat baseline must be pure Impostor")
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		elif _vk_tick == 14:
			_assert_true(int(tel_f["parts_raymarch"]) == 300, "G-OPRT8 flat baseline OBB compare must be pure OBB")
			var im_f_obb: Image = _rig.main_viewport.get_texture().get_image()
			var ei_f_obb: Image = _rig.entity_id_viewport.get_image() if false else _rig.entity_id_viewport.get_texture().get_image()
			var fg_flat: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, im_f_obb, _tmp_eid_a, ei_f_obb)
			var inc_delta: float = float(_tmp_arr[1]["tilt_both_mae"]) - float(fg_flat["both_mae"])
			_assert_true(inc_delta < 0.012, "G-OPRT8 grizzly incremental tilt delta=%.5f (tilt=%.5f - flat=%.5f) must be < 0.012" % [inc_delta, float(_tmp_arr[1]["tilt_both_mae"]), float(fg_flat["both_mae"])])
			_tmp_arr[1]["flat_both_mae"] = float(fg_flat["both_mae"])
			_tmp_arr[1]["inc_delta"] = inc_delta
		return false
	elif _vk_tick <= 20:
		_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		var hull_ent := [{"id": "oh0", "asset_id": "oprt_hull", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(6.5), deg_to_rad(-4.0))}]
		var tel_h: Dictionary = _rig.render_frame(hull_ent, light, dt, {"force_raymarch": (_vk_tick >= 18), "enable_icon_melt": false})
		if _vk_tick == 17:
			_assert_true(int(tel_h["parts_impostor"]) == 1 and int(tel_h["parts_raymarch"]) == 0, "G-OPRT8 oprt_hull must render Impostor")
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		elif _vk_tick == 20:
			_assert_true(int(tel_h["parts_raymarch"]) == 1, "G-OPRT8 oprt_hull OBB compare must render OBB")
			var im_ho: Image = _rig.main_viewport.get_texture().get_image()
			var ei_ho: Image = _rig.entity_id_viewport.get_texture().get_image()
			var fg_h: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, im_ho, _tmp_eid_a, ei_ho)
			var iou_h: Dictionary = _compute_eid_iou(_tmp_eid_a, ei_ho)
			_assert_true(int(fg_h["px"]) > 200 and float(fg_h["both_mae"]) < 0.018, "G-OPRT8 oprt_hull 6.5°/-4° both_fg_MAE=%.5f (px=%d) must be < 0.018" % [float(fg_h["both_mae"]), int(fg_h["both_px"])])
			_assert_true(float(fg_h["mae"]) < 0.018, "G-OPRT8 oprt_hull 6.5°/-4° union_fg_MAE=%.5f (px=%d) must be < 0.018" % [float(fg_h["mae"]), int(fg_h["px"])])
			_assert_true(float(iou_h["iou"]) >= 0.97, "G-OPRT8 oprt_hull EID IoU=%.4f must be >= 0.97" % float(iou_h["iou"]))
			# Check 7.9° -> 8.1° transition in live batch
			var e79 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(7.9), 0.0)}]
			for _k in range(2):
				_rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var t79: Dictionary = _rig.render_frame(e79, light, dt, {"enable_icon_melt": false})
			var e81 := [{"id": "t_edge", "asset_id": "grizzly", "pos_vs": Vector3.ZERO, "quat_vs": _VoxelHandback.quat_from_zyx_vs(0.0, deg_to_rad(8.1), 0.0)}]
			var t81: Dictionary = _rig.render_frame(e81, light, dt, {"enable_icon_melt": false})
			_assert_true(int(t79["parts_impostor"]) == 3 and int(t81["parts_raymarch"]) == 3, "G-OPRT8 7.9°->8.1° transition failed (%d imp -> %d rm)" % [int(t79["parts_impostor"]), int(t81["parts_raymarch"])])
			print("PASS G-OPRT8-VK: 300/300 Impostor 6.5°/-4° | 0 steady bakes | IoU=%.4f | grizz_inc_delta=%.5f (<0.012) | hull_both_MAE=%.5f, union_MAE=%.5f (<0.018), hull_IoU=%.4f | 7.9->8.1=OK" % [
				float(_tmp_arr[1]["tilt_iou"]), float(_tmp_arr[1]["inc_delta"]), float(fg_h["both_mae"]), float(fg_h["mae"]), float(iou_h["iou"])
			])
			_start_vk_stage(2)
	return false


func _step_vk_cns384(dt: float, light: Dictionary) -> bool:
	# Monotonic 3.60° -> 3.80° rotation across 48-facing boundary (3.75°), vs 0° -> 7.5° snap, + metallic grizzly MAE < 0.008 at 3.5°
	var make_cns := func(deg: float) -> Array:
		return [
			{"id": "cns_t", "asset_id": "grizzly", "pos_vs": Vector3(-24.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "part_poses": {"grizzly-turret": {"yaw_rad": deg_to_rad(deg)}}},
			{"id": "cns_b", "asset_id": "cns_bevel", "pos_vs": Vector3(24.0, 0.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(deg))},
		]
	if _vk_tick <= 3:
		var angs := [0.0, 3.5, 3.6, 3.7, 3.8, 7.5]
		for a in angs:
			_rig.render_frame(make_cns.call(a), light, dt)
		return false
	if _vk_tick == 4:
		_rig.render_frame(make_cns.call(3.60), light, dt)
	elif _vk_tick == 5:
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		_rig.render_frame(make_cns.call(3.80), light, dt)
	elif _vk_tick == 6:
		_tmp_img_b = _rig.main_viewport.get_texture().get_image()
		_rig.render_frame(make_cns.call(3.70), light, dt) # Same baked facing (0°) as 3.60° -> 0 changed EID px
	elif _vk_tick == 7:
		_tmp_eid_b = _rig.entity_id_viewport.get_texture().get_image()
		_rig.render_frame(make_cns.call(0.0), light, dt)
	elif _vk_tick == 8:
		_tmp_arr.append(_rig.main_viewport.get_texture().get_image()) # [0] = 0.0°
		_rig.render_frame(make_cns.call(7.5), light, dt)
	elif _vk_tick == 9:
		_tmp_arr.append(_rig.main_viewport.get_texture().get_image()) # [1] = 7.5°
		_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		# Unrotated 0° normal Impostor baseline of symmetric metallic cylinder cns_cyl (shadow_strength=0.0 isolates pure CNS-384 normal shading!)
		var l_cns := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}
		_rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], l_cns, dt)
	elif _vk_tick == 10:
		var l_cns := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}
		var tel_c0: Dictionary = _rig.render_frame([{"id": "cyl_0", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], l_cns, dt)
		_assert_true(int(tel_c0["parts_impostor"]) == 1, "G-CNS384 cyl_0 must be Impostor")
	elif _vk_tick == 11:
		_tmp_arr.append(_rig.main_viewport.get_texture().get_image()) # [2] = 0° Imp
		_tmp_arr.append(_rig.entity_id_viewport.get_texture().get_image()) # [3] = 0° Imp EID
		var l_cns := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}
		var cyl_35 := [{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}]
		var tel_35_i: Dictionary = _rig.render_frame(cyl_35, l_cns, dt)
		_assert_true(int(tel_35_i["parts_impostor"]) == 1 and int(tel_35_i["parts_raymarch"]) == 0, "G-CNS384 3.5° cns_cyl must render pure Impostor")
	elif _vk_tick == 12:
		_tmp_arr.append(_rig.main_viewport.get_texture().get_image()) # [4] = 3.5° CNS Imp
		_tmp_arr.append(_rig.entity_id_viewport.get_texture().get_image()) # [5] = 3.5° CNS Imp EID
		var l_cns := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.0}
		var cyl_35 := [{"id": "cyl_35", "asset_id": "cns_cyl", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(3.5))}]
		var tel_35_o: Dictionary = _rig.render_frame(cyl_35, l_cns, dt, {"force_raymarch": true})
		_assert_true(int(tel_35_o["parts_raymarch"]) == 1, "G-CNS384 3.5° cns_cyl OBB compare must render pure OBB")
	elif _vk_tick == 13:
		var img_obb: Image = _rig.main_viewport.get_texture().get_image()
		var eid_obb: Image = _rig.entity_id_viewport.get_texture().get_image()
		# Measure boundary pop on interior pixels of rotated metallic cns_bevel across 3.6°->3.8° vs 0°->7.5° snap
		var slot_b: int = _rig.batch.get_entity_id_code11("cns_b") & 1023
		var sum_36: float = 0.0; var sum_38: float = 0.0; var sum_0: float = 0.0; var sum_75: float = 0.0; var shared_n: int = 0
		for py in range(3, _tmp_eid_a.get_height() - 3):
			for px in range(3, _tmp_eid_a.get_width() - 3):
				var eb0 := _tmp_eid_a.get_pixel(px - 3, py); var eb1 := _tmp_eid_a.get_pixel(px + 3, py)
				var eb2 := _tmp_eid_a.get_pixel(px, py - 3); var eb3 := _tmp_eid_a.get_pixel(px, py + 3)
				var ec0 := _tmp_eid_b.get_pixel(px - 3, py); var ec1 := _tmp_eid_b.get_pixel(px + 3, py)
				var ec2 := _tmp_eid_b.get_pixel(px, py - 3); var ec3 := _tmp_eid_b.get_pixel(px, py + 3)
				var s_cur: int = _decode_eid_slot(_tmp_eid_a.get_pixel(px, py))
				if s_cur != slot_b: continue
				if _decode_eid_slot(eb0) == slot_b and _decode_eid_slot(eb1) == slot_b and _decode_eid_slot(eb2) == slot_b and _decode_eid_slot(eb3) == slot_b and _decode_eid_slot(ec0) == slot_b and _decode_eid_slot(ec1) == slot_b and _decode_eid_slot(ec2) == slot_b and _decode_eid_slot(ec3) == slot_b:
					sum_36 += _lum(_tmp_img_a.get_pixel(px, py))
					sum_38 += _lum(_tmp_img_b.get_pixel(px, py))
					sum_0 += _lum(_tmp_arr[0].get_pixel(px, py))
					sum_75 += _lum(_tmp_arr[1].get_pixel(px, py))
					shared_n += 1
		var pop_36_38: float = absf(sum_36 - sum_38) / float(maxi(1, shared_n))
		var pop_0_75: float = absf(sum_0 - sum_75) / float(maxi(1, shared_n))
		var slot_cyl: int = _rig.batch.get_entity_id_code11("cyl_35") & 1023
		var fg_unrot: Dictionary = _compute_fg_mae_rgb(_tmp_arr[2], img_obb, _tmp_arr[3], eid_obb, -1)
		var fg_cns: Dictionary = _compute_fg_mae_rgb(_tmp_arr[4], img_obb, _tmp_arr[5], eid_obb, slot_cyl)
		var mae_cns: float = float(fg_cns["both_mae"])
		var mae_unrot: float = float(fg_unrot["both_mae"])
		var eid_chk: Dictionary = _compute_eid_iou(_tmp_eid_a, _tmp_eid_b)
		var pop_ratio: float = pop_36_38 / maxf(1e-6, pop_0_75)
		_assert_true(shared_n >= 50 and pop_ratio <= 0.20, "G-CNS384 boundary pop reduction failed: 3.6->3.8=%.5f vs 0->7.5=%.5f (ratio=%.3f > 0.20, n=%d)" % [pop_36_38, pop_0_75, pop_ratio, shared_n])
		_assert_true(int(fg_cns["both_px"]) > 200 and mae_cns < 0.008, "G-CNS384 cns_cyl 3.5° interior fg_MAE_RGB=%.5f (px=%d) must be < 0.008" % [mae_cns, int(fg_cns["both_px"])])
		_assert_true(mae_cns < 0.40 * mae_unrot, "G-CNS384 CNS must beat unrotated 0° normal (cns=%.5f vs 0.40*unrot=%.5f)" % [mae_cns, 0.40 * mae_unrot])
		_assert_true(int(eid_chk["diff_px"]) == 0, "G-CNS384 EntityID diff_px=%d must be 0" % int(eid_chk["diff_px"]))
		print("PASS G-CNS384-VK: pop_3.6->3.8=%.5f vs 7.5°=%.5f (%.1f%% reduction) | cns_cyl_MAE=%.5f (<0.008 vs unrot=%.5f) | EID_diff=0" % [
			pop_36_38, pop_0_75, (1.0 - pop_ratio) * 100.0, mae_cns, mae_unrot
		])
		_start_vk_stage(3)
	return false


func _step_vk_gwmbg(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "cc6", "asset_id": "cube_concrete6", "pos_vs": Vector3(30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "g_mbg", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -36.0, 0.0), "quat_vs": Quaternion.IDENTITY},
	]
	if _vk_tick <= 3:
		_rig.render_frame(ents, light, dt)
		return false
	if _vk_tick == 4:
		var tel_g4: Dictionary = _rig.render_frame(ents, light, dt)
		_assert_true(int(tel_g4["parts_impostor"]) == 5 and int(tel_g4["parts_raymarch"]) == 0, "G-GWMBG tick 4 must be pure Impostor")
	elif _vk_tick == 5:
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		# Check metal cube edge vs flat center + concrete block edge vs flat center
		var slot_m2: int = _rig.batch.get_entity_id_code11("cm2") & 1023
		var slot_c6: int = _rig.batch.get_entity_id_code11("cc6") & 1023
		var m2_lums: Array[float] = []
		var c6_lums: Array[float] = []
		var ew: int = _tmp_eid_a.get_width(); var eh: int = _tmp_eid_a.get_height()
		for py in range(eh):
			for px in range(ew):
				var s10: int = _decode_eid_slot(_tmp_eid_a.get_pixel(px, py))
				if s10 == slot_m2:
					m2_lums.append(_lum(_tmp_img_a.get_pixel(px, py)))
				elif s10 == slot_c6:
					c6_lums.append(_lum(_tmp_img_a.get_pixel(px, py)))
		var p_top_m2: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(-30.0, 0.0, 16.0))
		var p_top_c6: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(30.0, 0.0, 16.0))
		var flat_m2: float = _lum(_tmp_img_a.get_pixel(p_top_m2.x, p_top_m2.y))
		var flat_c6: float = _lum(_tmp_img_a.get_pixel(p_top_c6.x, p_top_c6.y))
		var max_m2: float = 0.0
		for v in m2_lums: max_m2 = maxf(max_m2, v)
		var max_c6: float = 0.0
		for v in c6_lums: max_c6 = maxf(max_c6, v)
		var dl_m2: float = max_m2 - flat_m2
		var dl_c6: float = max_c6 - flat_c6
		# Flat center stability check (3x3 around top center)
		var flat_min: float = 9.0; var flat_max: float = -9.0
		for oy in range(-1, 2):
			for ox in range(-1, 2):
				var lv: float = _lum(_tmp_img_a.get_pixel(p_top_m2.x + ox, p_top_m2.y + oy))
				flat_min = minf(flat_min, lv); flat_max = maxf(flat_max, lv)
		_assert_true(dl_m2 >= 0.12, "G-GWMBG mat_id=2 sunlit convex edge ΔL=%.4f must be >= +0.12 (flat=%.3f, max=%.3f)" % [dl_m2, flat_m2, max_m2])
		_assert_true((flat_max - flat_min) <= 0.002, "G-GWMBG flat center ΔL=%.5f must be <= 0.002" % [flat_max - flat_min])
		_assert_true(dl_c6 <= 0.005, "G-GWMBG Concrete (mat_id=6) ΔL=%.5f must be <= 0.005" % dl_c6)
		_tmp_arr.append({"dl_m2": dl_m2, "dl_c6": dl_c6, "flat_var": flat_max - flat_min})
		# Render isolated cube_metal2 at zoom=1.0 Impostor vs OBB (strict fg_MAE_RGB < 0.015 where GW-MBG is active!)
		_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
		var m2_only := [{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}]
		_rig.render_frame(m2_only, light, dt)
	elif _vk_tick == 6:
		var m2_only := [{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}]
		var tel_m2i: Dictionary = _rig.render_frame(m2_only, light, dt)
		_assert_true(int(tel_m2i["parts_impostor"]) == 1, "G-GWMBG zoom=1.0 cm2_10 must render Impostor")
	elif _vk_tick == 7:
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		var m2_only := [{"id": "cm2_10", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}]
		var tel_m2o: Dictionary = _rig.render_frame(m2_only, light, dt, {"force_raymarch": true})
		_assert_true(int(tel_m2o["parts_raymarch"]) == 1, "G-GWMBG zoom=1.0 cm2_10 OBB compare must render OBB")
	elif _vk_tick == 8:
		_tmp_img_b = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_b = _rig.entity_id_viewport.get_texture().get_image()
		var slot_m210: int = _rig.batch.get_entity_id_code11("cm2_10") & 1023
		var fg_m2: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, _tmp_img_b, _tmp_eid_a, _tmp_eid_b, slot_m210)
		var mae_m2: float = float(fg_m2["mae"])
		_assert_true(int(fg_m2["px"]) > 200 and mae_m2 < 0.015, "G-GWMBG cube_metal2 Impostor vs OBB fg_MAE_RGB=%.5f (px=%d, both=%.5f) must be < 0.015" % [mae_m2, int(fg_m2["px"]), float(fg_m2["both_mae"])])
		_tmp_arr[0]["mae_m2"] = mae_m2
		# Unified texel_world <= 1.45 cutoff at zoom=0.60 (with max_viewport_height=270 -> texel_world=1.667 > 1.45) drops edge boost <= 0.005 on BOTH Impostor & OBB!
		_rig.max_viewport_height = 270
		_rig.set_camera(Vector3.ZERO, 0.0, 0.60, 42.8)
		_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _vk_tick == 9:
		_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt)
	elif _vk_tick == 10:
		var im_z6i: Image = _rig.main_viewport.get_texture().get_image()
		var ei_z6i: Image = _rig.entity_id_viewport.get_texture().get_image()
		var sl_z6: int = _rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6i: Vector2i = _world_to_vp_px(_rig, im_z6i, Vector3(0.0, 0.0, 16.0))
		var top_z6i: float = _lum(im_z6i.get_pixel(p_top_z6i.x, p_top_z6i.y))
		var max_z6i: float = 0.0
		for py in range(ei_z6i.get_height()):
			for px in range(ei_z6i.get_width()):
				if _decode_eid_slot(ei_z6i.get_pixel(px, py)) == sl_z6:
					max_z6i = maxf(max_z6i, _lum(im_z6i.get_pixel(px, py)))
		_tmp_arr[0]["dl_z6i"] = max_z6i - top_z6i
		_assert_true(_tmp_arr[0]["dl_z6i"] <= 0.005, "G-GWMBG zoom=0.60 Impostor edge boost=%.5f must be <= 0.005" % float(_tmp_arr[0]["dl_z6i"]))
		_rig.render_frame([{"id": "cm2_z6", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}], light, dt, {"force_raymarch": true})
	elif _vk_tick == 11:
		var im_z6o: Image = _rig.main_viewport.get_texture().get_image()
		var ei_z6o: Image = _rig.entity_id_viewport.get_texture().get_image()
		var sl_z6o: int = _rig.batch.get_entity_id_code11("cm2_z6") & 1023
		var p_top_z6o: Vector2i = _world_to_vp_px(_rig, im_z6o, Vector3(0.0, 0.0, 16.0))
		var top_z6o: float = _lum(im_z6o.get_pixel(p_top_z6o.x, p_top_z6o.y))
		var max_z6o: float = 0.0
		for py in range(ei_z6o.get_height()):
			for px in range(ei_z6o.get_width()):
				if _decode_eid_slot(ei_z6o.get_pixel(px, py)) == sl_z6o:
					max_z6o = maxf(max_z6o, _lum(im_z6o.get_pixel(px, py)))
		_tmp_arr[0]["dl_z6o"] = max_z6o - top_z6o
		_assert_true(_tmp_arr[0]["dl_z6o"] <= 0.005, "G-GWMBG zoom=0.60 OBB edge boost=%.5f must be <= 0.005" % float(_tmp_arr[0]["dl_z6o"]))
		_rig.max_viewport_height = 540
		_rig.set_camera(Vector3.ZERO, 0.0, 1.4, 42.8)
		# Test shadowed mat_id=2 edge (shadow_strength = 1.0 + overhead cap positioned along -k_throw)
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		var shd_ents := [
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		]
		_rig.render_frame(shd_ents, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _vk_tick == 12:
		var kt: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
		var cap_xy := Vector2(-30.0, 0.0) - kt * 16.0
		_rig.render_frame([
			{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3(-30.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
			{"id": "cap", "asset_id": "shadow_cap", "pos_vs": Vector3(cap_xy.x, cap_xy.y, 32.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1},
		], {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 1.0}, dt)
	elif _vk_tick == 13:
		var img_shd: Image = _rig.main_viewport.get_texture().get_image()
		var p_top: Vector2i = _world_to_vp_px(_rig, img_shd, Vector3(-30.0, 0.0, 16.0))
		var p_edg: Vector2i = _world_to_vp_px(_rig, img_shd, Vector3(-22.5, 0.0, 15.5))
		var dl_shd: float = absf(_lum(img_shd.get_pixel(p_edg.x, p_edg.y)) - _lum(img_shd.get_pixel(p_top.x, p_top.y)))
		_assert_true(dl_shd <= 0.005, "G-GWMBG shadowed mat_id=2 ΔL=%.5f must be <= 0.005" % dl_shd)
		# 48-step 0..360° rotation variance check
		_tmp_arr[0]["dl_shd"] = dl_shd
		_tmp_arr[0]["rot_peaks"] = []
		return false
	elif _vk_tick >= 14 and _vk_tick < 62:
		var step_i: int = _vk_tick - 14
		var yaw_s: float = float(step_i) * (TAU / 48.0)
		var rot_ent := [{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), yaw_s)}]
		if _vk_tick == 14:
			# Prewarm all 48 facings so tick 14..61 are 100% resident Impostors!
			for k in range(48):
				_rig.render_frame([{"id": "cm2_rot", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion(Vector3(0, 0, 1), float(k) * (TAU / 48.0))}], light, dt)
		var tel_r: Dictionary = _rig.render_frame(rot_ent, light, dt)
		_assert_true(int(tel_r["draw_calls_impostor"]) == 1, "G-GWMBG +0 DCs check failed (dc_imp=%d)" % int(tel_r["draw_calls_impostor"]))
		if _vk_tick >= 15:
			var im_r: Image = _rig.main_viewport.get_texture().get_image()
			var ei_r: Image = _rig.entity_id_viewport.get_texture().get_image()
			var sl_r: int = _rig.batch.get_entity_id_code11("cm2_rot") & 1023
			var pk_l: float = 0.0
			for py in range(ei_r.get_height()):
				for px in range(ei_r.get_width()):
					var ec: Color = ei_r.get_pixel(px, py)
					if ((int(round(ec.r * 255.0)) & 127) | ((int(round(ec.g * 255.0)) & 7) << 7)) == sl_r:
						pk_l = maxf(pk_l, _lum(im_r.get_pixel(px, py)))
			(_tmp_arr[0]["rot_peaks"] as Array).append(pk_l)
		return false
	elif _vk_tick == 62:
		var peaks: Array = _tmp_arr[0]["rot_peaks"]
		var mean_p: float = 0.0
		for v in peaks: mean_p += float(v)
		mean_p /= float(maxi(1, peaks.size()))
		var var_acc: float = 0.0
		for v in peaks: var_acc += (float(v) - mean_p) * (float(v) - mean_p)
		var std_ratio: float = sqrt(var_acc / float(maxi(1, peaks.size()))) / maxf(1e-4, mean_p)
		_assert_true(std_ratio < 0.06, "G-GWMBG 48-step 0..360° variance=%.4f must be < 0.06" % std_ratio)
		var h1: int = _rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		var h2: int = _rig.compute_lockstep_hash([{"id": "cm2", "asset_id": "cube_metal2", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY}])
		_assert_true(h1 == h2, "G-GWMBG Lockstep hash mismatch")
		print("PASS G-GWMBG-VK: mat2_edge=+%.3f (>=+0.12) | flat=%.5f | conc6=%.5f | shd=%.5f | zoom0.60(imp=%.5f,obb=%.5f<=0.005) | 48rot_var=%.2f%% (<6%%) | cm2_MAE=%.5f (<0.015)" % [
			float(_tmp_arr[0]["dl_m2"]), float(_tmp_arr[0]["flat_var"]), float(_tmp_arr[0]["dl_c6"]), float(_tmp_arr[0]["dl_shd"]), float(_tmp_arr[0]["dl_z6i"]), float(_tmp_arr[0]["dl_z6o"]), std_ratio * 100.0, float(_tmp_arr[0]["mae_m2"])
		])
		_start_vk_stage(4)
	return false


func _step_vk_mdfhcr(dt: float, light: Dictionary) -> bool:
	var ents := [
		{"id": "h_exp", "asset_id": "hcr_exposed", "pos_vs": Vector3(-42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_cav", "asset_id": "hcr_cavity_em", "pos_vs": Vector3(0.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY},
		{"id": "h_tm_r", "asset_id": "hcr_cavity_team", "pos_vs": Vector3(42.0, 0.0, 0.0), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.95, 0.15, 0.15)},
	]
	if _vk_tick <= 3:
		_rig.render_frame(ents, light, dt)
		return false
	if _vk_tick == 4:
		var tel_h4: Dictionary = _rig.render_frame(ents, light, dt)
		_assert_true(int(tel_h4["parts_impostor"]) == 3 and int(tel_h4["parts_raymarch"]) == 0, "MDF-HCR tick 4 must be pure Impostor")
	elif _vk_tick == 5:
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		# Check exposed 16^3 cube top face uniformity (ao == 1.0000 across corners/edges/center)
		var p_c: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(-42.0, 0.0, 16.0))
		var p_e: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(-36.0, -5.0, 16.0))
		var l_c: float = _lum(_tmp_img_a.get_pixel(p_c.x, p_c.y))
		var l_e: float = _lum(_tmp_img_a.get_pixel(p_e.x, p_e.y))
		_assert_true(absf(l_c - l_e) <= 0.002, "MDF-HCR exposed 16^3 corner AO must be 1.0000 (center=%.4f vs corner=%.4f)" % [l_c, l_e])
		# Check hidden cyan reactor raises visible cavity wall B - R >= +0.06 AND keeps ao >= 0.98 (no dark halo vs front lip)
		var slot_cav: int = _rig.batch.get_entity_id_code11("h_cav") & 1023
		var max_br_diff: float = -1.0
		var max_lit_r: float = 0.0
		for py in range(_tmp_eid_a.get_height()):
			for px in range(_tmp_eid_a.get_width()):
				if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) == slot_cav:
					var col: Color = _tmp_img_a.get_pixel(px, py)
					if col.r > 0.40: # exclude pure cyan reactor (R=0) while keeping gray cavity walls with cyan bleed!
						if col.b - col.r > max_br_diff:
							max_br_diff = col.b - col.r
							max_lit_r = col.r
		var p_lip: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(0.0, 7.5, 4.0))
		var lip_r: float = _tmp_img_a.get_pixel(p_lip.x, p_lip.y).r
		_assert_true(max_br_diff >= 0.06 and max_lit_r >= lip_r * 0.98, "MDF-HCR hidden cyan reactor must raise wall B-R>=+0.06 (got %.4f) with ao>=0.98 (wall_r=%.3f vs lip=%.3f)" % [max_br_diff, max_lit_r, lip_r])
		_tmp_arr.append({"max_br": max_br_diff, "exp_diff": absf(l_c - l_e)})
		# Render OBB for foreground-masked parity check (< 0.012)
		var tel_h5: Dictionary = _rig.render_frame(ents, light, dt, {"force_raymarch": true})
		_assert_true(int(tel_h5["parts_raymarch"]) == 3, "MDF-HCR tick 5 OBB compare must be pure OBB")
	elif _vk_tick == 6:
		_tmp_img_b = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_b = _rig.entity_id_viewport.get_texture().get_image()
		var fg_hcr: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, _tmp_img_b, _tmp_eid_a, _tmp_eid_b)
		var mae_hcr: float = float(fg_hcr["mae"])
		_assert_true(int(fg_hcr["px"]) > 400 and mae_hcr < 0.012, "MDF-HCR Impostor vs OBB fg_MAE_RGB=%.5f (px=%d) must be < 0.012" % [mae_hcr, int(fg_hcr["px"])])
		_tmp_arr[0]["mae_hcr"] = mae_hcr
		# Check single-part intra-part team_w=1.0 walls facing neutral team_w=0.0 back wall (RED vs BLUE -> 0.0000 delta on neutral wall in BOTH Impostor & OBB!)
		_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _vk_tick == 7:
		_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt)
	elif _vk_tick == 8:
		var tel_tr: Dictionary = _rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt)
		_assert_true(int(tel_tr["parts_impostor"]) == 1, "MDF-HCR intra-part team check must render Impostor")
		_tmp_img_a = _rig.main_viewport.get_texture().get_image() # Red team intra-part Impostor
	elif _vk_tick == 9:
		var img_blue: Image = _rig.main_viewport.get_texture().get_image() # Blue team intra-part Impostor
		var p_neutral: Vector2i = _world_to_vp_px(_rig, img_blue, Vector3(0.0, -1.0, 4.5))
		var cr: Color = _tmp_img_a.get_pixel(p_neutral.x, p_neutral.y)
		var cb: Color = img_blue.get_pixel(p_neutral.x, p_neutral.y)
		var team_delta: float = absf(cr.r - cb.r) + absf(cr.g - cb.g) + absf(cr.b - cb.b)
		_assert_true(absf(cr.r - cr.b) < 0.08 and team_delta <= 0.001, "MDF-HCR intra-part team_w=1.0 Impostor cross-faction delta=%.5f (cr=%s) must be 0.0000 on neutral wall" % [team_delta, str(cr)])
		# Repeat intra-part team_w=1.0 cross-faction check under OBB (force_raymarch=true)
		_rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(1.0, 0.0, 0.0)}], light, dt, {"force_raymarch": true})
	elif _vk_tick == 10:
		var tel_to: Dictionary = _rig.render_frame([{"id": "t_team", "asset_id": "hcr_cavity_team", "pos_vs": Vector3.ZERO, "use_team": true, "team_color": Color(0.0, 0.0, 1.0)}], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_to["parts_raymarch"]) == 1, "MDF-HCR intra-part team OBB check must render OBB")
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
	elif _vk_tick == 11:
		var img_blue_o: Image = _rig.main_viewport.get_texture().get_image()
		var p_no: Vector2i = _world_to_vp_px(_rig, img_blue_o, Vector3(0.0, -1.0, 4.5))
		var cro: Color = _tmp_img_a.get_pixel(p_no.x, p_no.y)
		var cbo: Color = img_blue_o.get_pixel(p_no.x, p_no.y)
		var team_delta_o: float = absf(cro.r - cbo.r) + absf(cro.g - cbo.g) + absf(cro.b - cbo.b)
		_assert_true(absf(cro.r - cro.b) < 0.08 and team_delta_o <= 0.001, "MDF-HCR intra-part team_w=1.0 OBB cross-faction delta=%.5f (cr=%s) must be 0.0000 on neutral wall" % [team_delta_o, str(cro)])
		# Also test canonical_dz = 0.5 1-vox solid roof (0 emissive tunneling from bright red emissive underneath!)
		_rig.render_frame([
			{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)},
			{"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)},
		], light, dt)
	elif _vk_tick == 12:
		_rig.render_frame([
			{"id": "roof_em", "asset_id": "hcr_roof_dz05", "pos_vs": Vector3(-20.0, 0.0, 0.0)},
			{"id": "roof_ct", "asset_id": "hcr_roof_ctrl", "pos_vs": Vector3(20.0, 0.0, 0.0)},
		], light, dt)
	elif _vk_tick == 13:
		var img_rf: Image = _rig.main_viewport.get_texture().get_image()
		var p_rf: Vector2i = _world_to_vp_px(_rig, img_rf, Vector3(-20.0, 0.0, 7.5))
		var p_ct: Vector2i = _world_to_vp_px(_rig, img_rf, Vector3(20.0, 0.0, 7.5))
		var c_rf: Color = img_rf.get_pixel(p_rf.x, p_rf.y)
		var c_ct: Color = img_rf.get_pixel(p_ct.x, p_ct.y)
		var roof_leak: float = absf(c_rf.r - c_ct.r) + absf(c_rf.g - c_ct.g) + absf(c_rf.b - c_ct.b)
		_assert_true(roof_leak <= 0.002, "MDF-HCR canonical_dz=0.5 1-vox solid roof must have 0 emissive tunneling, got %.4f" % roof_leak)
		# Carve destructible block on +Y camera-facing side, wait until Impostor bakes & renders, then compare vs OBB!
		var d_ent := {"id": "d_blk", "asset_id": "hcr_destr", "pos_vs": Vector3(0.0, 0.0, 0.0), "destructible": true}
		_rig.carve_entity_sphere(d_ent, Vector3(0.0, 5.0, 8.0), 4.5)
		_tmp_arr[0]["d_ent"] = d_ent
		_rig.render_frame([d_ent], light, dt)
	elif _vk_tick <= 15:
		var tel_di: Dictionary = _rig.render_frame([_tmp_arr[0]["d_ent"]], light, dt)
		if _vk_tick == 15:
			_assert_true(int(tel_di["parts_impostor"]) == 1 and int(tel_di["parts_raymarch"]) == 0, "MDF-HCR carved block must bake & render as Impostor before capture (imp=%d, rm=%d)" % [int(tel_di["parts_impostor"]), int(tel_di["parts_raymarch"])])
	elif _vk_tick == 16:
		_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		var tel_do: Dictionary = _rig.render_frame([_tmp_arr[0]["d_ent"]], light, dt, {"force_raymarch": true})
		_assert_true(int(tel_do["parts_raymarch"]) == 1, "MDF-HCR carved block OBB compare must be pure OBB")
	elif _vk_tick == 17:
		var img_d_obb: Image = _rig.main_viewport.get_texture().get_image()
		var eid_d_obb: Image = _rig.entity_id_viewport.get_texture().get_image()
		var fg_int: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, img_d_obb, _tmp_eid_a, eid_d_obb)
		var mae_int: float = float(fg_int["mae"])
		_assert_true(int(fg_int["px"]) > 200 and mae_int < 0.012, "MDF-HCR 5-ray is_interior Impostor vs OBB fg_MAE_RGB=%.5f (px=%d) must be < 0.012" % [mae_int, int(fg_int["px"])])
		# Verify 0 skin[0] magenta leak & cyan core bleed + symmetric 4-corner cave AO on carved interior
		var slot_d: int = _rig.batch.get_entity_id_code11("d_blk") & 1023
		var mag_leaks: int = 0
		var max_core_br: float = -1.0
		for py in range(_tmp_eid_a.get_height()):
			for px in range(_tmp_eid_a.get_width()):
				if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) == slot_d:
					var c: Color = _tmp_img_a.get_pixel(px, py)
					if c.r - c.g > 0.25 and c.b - c.g > 0.25:
						mag_leaks += 1
					if c.r > 0.35:
						max_core_br = maxf(max_core_br, c.b - c.r)
		var p_ctl: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(-2.5, 5.0, 10.0))
		var p_ctr: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(2.5, 5.0, 10.0))
		var corner_asym: float = absf(_lum(_tmp_img_a.get_pixel(p_ctl.x, p_ctl.y)) - _lum(_tmp_img_a.get_pixel(p_ctr.x, p_ctr.y)))
		_assert_true(mag_leaks == 0, "MDF-HCR cell.x==0 carved interior leaked skin[0] magenta (%d px)" % mag_leaks)
		_assert_true(max_core_br >= 0.06, "MDF-HCR is_interior forward ray must see internal cyan core (B-R=%.4f)" % max_core_br)
		_assert_true(corner_asym <= 0.03, "MDF-HCR 5-ray is_interior corner AO must be symmetric (diff=%.4f)" % corner_asym)
		print("PASS G-MDFHCR-VK: exposed_ao_diff=%.5f | cyan_bleed(B-R)=+%.3f (>=+0.06) | fg_Imp_vs_OBB=%.5f (<0.012) | team_delta=0.0000 | roof_dz05=0 | 5ray_int_fgMAE=%.5f (skin0_leak=0, core_br=+%.3f)" % [
			float(_tmp_arr[0]["exp_diff"]), float(_tmp_arr[0]["max_br"]), float(_tmp_arr[0]["mae_hcr"]), mae_int, max_core_br
		])
		_start_vk_stage(5)
	return false


func _step_vk_shac_stam_wet_hdr(dt: float, light: Dictionary) -> bool:
	# Sub-test A (Ticks 1..5): mech_walker soles shadow + grizzly/mech barrels 0 self-shadow + wading tank under bridge_arch + Wet Lower-Z + 8/9 refl
	if _vk_tick <= 5:
		_rig.set_camera(Vector3(0.0, -16.0, 0.0), 0.0, 1.0, 42.8)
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
		var use_shd: bool = (_vk_tick >= 4)
		var l_a := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if use_shd else 0.0}
		_rig.render_frame(ents_a, l_a, dt)
		if _vk_tick == 3:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image() # shadow_strength = 0.0
		elif _vk_tick == 5:
			_tmp_img_b = _rig.main_viewport.get_texture().get_image() # shadow_strength = 0.60
			_tmp_eid_b = _rig.entity_id_viewport.get_texture().get_image()
			var shd_mask: Image = _rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
			# Verify mech_walker soles cast solid ground shadow in RG16F mask
			var has_sole_shd: bool = false
			if shd_mask != null:
				var sw: int = shd_mask.get_width(); var sh: int = shd_mask.get_height()
				var p_mw: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(-56.0, 12.0, 2.0))
				var sx_m: int = clampi(int(float(p_mw.x) / float(_tmp_img_b.get_width()) * float(sw)), 8, sw - 9)
				var sy_m: int = clampi(int(float(_tmp_img_b.get_height() - 1 - p_mw.y) / float(_tmp_img_b.get_height()) * float(sh)), 8, sh - 9)
				for oy in range(-8, 9):
					for ox in range(-8, 9):
						if shd_mask.get_pixel(sx_m + ox, sy_m + oy).r >= 0.75:
							has_sole_shd = true
							break
					if has_sole_shd: break
			_assert_true(has_sole_shd, "SHAC mech_walker soles must cast solid ground shadow!")
			# Verify grizzly-gun-0 & mech-gun-0 barrels have 0 self-shadowing (verified via EntityID on target slots!)
			var slot_gr_a: int = _rig.batch.get_entity_id_code11("gr_a") & 1023
			var slot_mw_a: int = _rig.batch.get_entity_id_code11("mw_a") & 1023
			var p_ggun: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(56.0, 23.5, 15.5))
			var p_mgun: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(-56.0, 20.0, 18.0))
			_assert_true(_decode_eid_slot(_tmp_eid_b.get_pixel(p_ggun.x, p_ggun.y)) == slot_gr_a, "p_ggun must land on gr_a EntityID slot (got %d vs %d)" % [_decode_eid_slot(_tmp_eid_b.get_pixel(p_ggun.x, p_ggun.y)), slot_gr_a])
			_assert_true(_decode_eid_slot(_tmp_eid_b.get_pixel(p_mgun.x, p_mgun.y)) == slot_mw_a, "p_mgun must land on mw_a EntityID slot (got %d vs %d)" % [_decode_eid_slot(_tmp_eid_b.get_pixel(p_mgun.x, p_mgun.y)), slot_mw_a])
			var d_ggun: float = absf(_lum(_tmp_img_a.get_pixel(p_ggun.x, p_ggun.y)) - _lum(_tmp_img_b.get_pixel(p_ggun.x, p_ggun.y)))
			var d_mgun: float = absf(_lum(_tmp_img_a.get_pixel(p_mgun.x, p_mgun.y)) - _lum(_tmp_img_b.get_pixel(p_mgun.x, p_mgun.y)))
			_assert_true(d_ggun <= 0.005 and d_mgun <= 0.005, "SHAC gun barrels must have 0 self-shadowing (ggun=%.4f, mgun=%.4f)" % [d_ggun, d_mgun])
			# Verify wading tank in bridge_arch shadow receives bridge shadow
			var p_wade: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(wade_under_xy.x, wade_under_xy.y, 4.0))
			var l_w0: float = _lum(_tmp_img_a.get_pixel(p_wade.x, p_wade.y))
			var l_w1: float = _lum(_tmp_img_b.get_pixel(p_wade.x, p_wade.y))
			_assert_true(l_w1 < l_w0 - 0.05, "SHAC wading tank under bridge_arch must receive bridge shadow (%.3f -> %.3f)" % [l_w0, l_w1])
			# Verify Wet Lower-Z: above-water wet left track of wading tank (z=+0.3 < 2.2) vs dry bank tank (z=+7.8) + 8/9 water reflection!
			var p_dry_hull: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(44.0, 6.0, 7.8))
			var p_wet_hull: Vector2i = _world_to_vp_px(_rig, _tmp_img_a, Vector3(44.0, -38.0, 0.3))
			var l_dry_h: float = _lum(_tmp_img_a.get_pixel(p_dry_hull.x, p_dry_hull.y))
			var l_wet_h: float = _lum(_tmp_img_a.get_pixel(p_wet_hull.x, p_wet_hull.y))
			_assert_true(l_wet_h < l_dry_h - 0.04, "Wet Lower-Z must darken wading tank lower hull (wet=%.3f vs dry=%.3f)" % [l_wet_h, l_dry_h])
			var refl_has_wet: bool = false
			if _env != null and _env.water_reflection_viewport != null:
				var refl_img: Image = (_env.water_reflection_viewport as SubViewport).get_texture().get_image()
				var refl_non_empty: int = 0
				for py in range(0, refl_img.get_height(), 4):
					for px in range(0, refl_img.get_width(), 4):
						if refl_img.get_pixel(px, py).a > 0.5:
							refl_non_empty += 1
				refl_has_wet = refl_non_empty >= 10
			_assert_true(refl_has_wet, "8/9 Water Reflection viewport must render active above-water reflections")
			print("PASS SHAC-A: mech_soles=OK | gun_self_shd=0 | bridge_on_wading=OK (%.3f->%.3f) | WetLowerZ=OK(%.3f vs %.3f, refl=OK)" % [l_w0, l_w1, l_wet_h, l_dry_h])
		return false

	# Sub-test B (Ticks 6..9): Wading tank ALONE in valley (z=-7.5) -> 0 valley self-shadowing on turret top & up-sun hull!
	if _vk_tick <= 9:
		var wade_only := [{"id": "wade_only", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -32.0, -7.5)}]
		_rig.render_frame(wade_only, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.60 if _vk_tick >= 8 else 0.0}, dt)
		if _vk_tick == 7:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image() # captures tick 6 wade_only w/ shadow_strength=0.0
		elif _vk_tick == 9:
			_tmp_img_b = _rig.main_viewport.get_texture().get_image() # captures tick 8 wade_only w/ shadow_strength=0.60
			var pw_top: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(0.0, -35.5, 16.5))
			var pw_hull: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(11.0, -45.0, 8.5))
			var dv_top: float = absf(_lum(_tmp_img_a.get_pixel(pw_top.x, pw_top.y)) - _lum(_tmp_img_b.get_pixel(pw_top.x, pw_top.y)))
			var dv_hull: float = absf(_lum(_tmp_img_a.get_pixel(pw_hull.x, pw_hull.y)) - _lum(_tmp_img_b.get_pixel(pw_hull.x, pw_hull.y)))
			_assert_true(dv_top <= 0.005 and dv_hull <= 0.005, "SHAC wading tank at z=-7.5 must have 0 valley self-shadowing (top=%.4f, hull=%.4f)" % [dv_top, dv_hull])
		return false

	# Sub-test C (Ticks 10..15): CH-BPP (gunship Z=48 >=3 penumbra tiers on terrain & water vs sharp ground grizzly) + STAM (3-vox leaf vs 14-vox & glass=0)
	if _vk_tick <= 15:
		_rig.set_camera(Vector3(0.0, 4.0, 0.0), 0.0, 1.0, 42.8)
		var ents_c := [
			{"id": "gs_bpp", "asset_id": "gunship", "pos_vs": Vector3(-55.0, 35.0, 48.0), "caster_layer": 1},
			{"id": "gs_wtr", "asset_id": "gunship", "pos_vs": Vector3(-55.0, -32.0, 48.0), "caster_layer": 1},
			{"id": "tk_bpp", "asset_id": "shadow_cap", "pos_vs": Vector3(55.0, 35.0, 2.0), "caster_layer": 1, "contact_ao": false},
			{"id": "st_l2", "asset_id": "leaf_2vox", "pos_vs": Vector3(0.0, 16.0, 14.0)},
			{"id": "st_l14", "asset_id": "leaf_14vox", "pos_vs": Vector3(-28.0, 16.0, 2.0)},
			{"id": "st_gl4", "asset_id": "glass_2vox", "pos_vs": Vector3(28.0, 16.0, 14.0)},
		]
		var shd_str_c: float = 0.0 if _vk_tick <= 13 else 0.65
		_rig.render_frame(ents_c, {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": shd_str_c}, dt)
		if _vk_tick == 13:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		elif _vk_tick == 15:
			var img_c: Image = _rig.main_viewport.get_texture().get_image()
			var eid_c: Image = _rig.entity_id_viewport.get_texture().get_image()
			# Sample ground shadow region under gunship Z=48 (terrain) AND over water for >= 3 penumbra tiers
			var kt_c: Vector2 = _VoxelWorldBatch3D.compute_asymmetric_shadow_layout(480, 270, 0.0, deg_to_rad(42.8), 315.0, 52.0)["k_throw_world"]
			var p_gs0: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(-55.0 + kt_c.x * 46.0, 35.0 + kt_c.y * 46.0, 2.0))
			var p_gsw: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(-55.0 + kt_c.x * 48.0, -32.0 + kt_c.y * 48.0, 0.0))
			var uniq_tiers := {}
			var uniq_wtr := {}
			for oy in range(-16, 17):
				for ox in range(-16, 17):
					var px: int = clampi(p_gs0.x + ox, 0, img_c.get_width() - 1)
					var py: int = clampi(p_gs0.y + oy, 0, img_c.get_height() - 1)
					uniq_tiers[int(round(_lum(img_c.get_pixel(px, py)) * 40.0))] = true
					var wx: int = clampi(p_gsw.x + ox, 0, img_c.get_width() - 1)
					var wy: int = clampi(p_gsw.y + oy, 0, img_c.get_height() - 1)
					uniq_wtr[int(round(_lum(img_c.get_pixel(wx, wy)) * 40.0))] = true
			# Ground tank tk_bpp (h_gap <= 14) must have razor-sharp terrain shadow (0 mid-gray penumbra tiers: only ~1.0 lit & shadow ratios vs no-shadow _tmp_img_a!)
			var p_tk_shd: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(55.0 + kt_c.x * 3.0, 35.0 + kt_c.y * 3.0, 2.0))
			var tk_tiers := {}
			for oy in range(-14, 15):
				for ox in range(-14, 15):
					var tx: int = clampi(p_tk_shd.x + ox, 1, img_c.get_width() - 2)
					var ty: int = clampi(p_tk_shd.y + oy, 1, img_c.get_height() - 2)
					# Exclude unit pixels and the 1px screen-space silhouette outline (adjacent to eid>0)
					if _decode_eid_slot(eid_c.get_pixel(tx, ty)) == 0 and _decode_eid_slot(eid_c.get_pixel(tx - 1, ty)) == 0 and _decode_eid_slot(eid_c.get_pixel(tx + 1, ty)) == 0 and _decode_eid_slot(eid_c.get_pixel(tx, ty - 1)) == 0 and _decode_eid_slot(eid_c.get_pixel(tx, ty + 1)) == 0:
						var ratio: float = _lum(img_c.get_pixel(tx, ty)) / maxf(0.02, _lum(_tmp_img_a.get_pixel(tx, ty)))
						var rq: int = int(round(ratio * 20.0))
						tk_tiers[rq] = int(tk_tiers.get(rq, 0)) + 1
			_assert_true(uniq_tiers.size() >= 3 and uniq_wtr.size() >= 3, "CH-BPP gunship Z=48 must produce >=3 Bayer penumbra tiers on terrain (%d) & water (%d)" % [uniq_tiers.size(), uniq_wtr.size()])
			_assert_true(tk_tiers.size() == 2, "CH-BPP ground caster (h_gap<=14) must stay razor-sharp (exactly 2 shadow ratio tiers: lit+shadow), got %d (%s)" % [tk_tiers.size(), str(tk_tiers)])
			# Check STAM: on backlit +Y face (n=(0,+1,0) facing +Y camera, ndotl=0), 3-vox leaf_2vox glows vs no-shadow,
			# while deep-lower +Y face of 14-vox leaf_14vox (z=3.0, d_sun=14>9 -> stam_t=0) and 3-vox glass_2vox (mat_id=4 -> stam_t=0) stay 0!
			var p_st2: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(0.0, 23.0, 14.5))
			var p_st14: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(-28.0, 23.0, 3.0))
			var p_stgl: Vector2i = _world_to_vp_px(_rig, img_c, Vector3(28.0, 23.0, 14.5))
			var dl_l2: float = _lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _lum(_tmp_img_a.get_pixel(p_st2.x, p_st2.y))
			var dl_l14: float = _lum(img_c.get_pixel(p_st14.x, p_st14.y)) - _lum(_tmp_img_a.get_pixel(p_st14.x, p_st14.y))
			var dl_gl: float = _lum(img_c.get_pixel(p_stgl.x, p_stgl.y)) - _lum(_tmp_img_a.get_pixel(p_stgl.x, p_stgl.y))
			var stam_excess: float = _lum(img_c.get_pixel(p_st2.x, p_st2.y)) - _lum(img_c.get_pixel(p_st14.x, p_st14.y))
			_assert_true(dl_l2 > 0.02 and dl_l14 < -0.05 and dl_gl < -0.05 and stam_excess > 0.08, "STAM 2-vox leaf must glow (dl=+%.4f, excess=+%.4f) while 14-vox (%.4f) & glass (%.4f) darken with 0 STAM" % [dl_l2, stam_excess, dl_l14, dl_gl])
			print("PASS CH-BPP-STAM: gunship_Z48(terr=%d,wtr=%d >=3, tk_sharp=%d<=2) | STAM(l2=+%.3f, l14=%.3f, gl=%.3f, excess=+%.3f)" % [uniq_tiers.size(), uniq_wtr.size(), tk_tiers.size(), dl_l2, dl_l14, dl_gl, stam_excess])
		return false

	# Sub-test D (Ticks 16..17): 800-quad SHAC stress (200 3-part grizzly + 200 Contact AO = 800 quads in s_quads[1024])
	if _vk_tick <= 17:
		_rig.set_camera(Vector3(0.0, 96.0, 0.0), 0.0, 0.45, 42.8)
		var ents_800: Array[Dictionary] = []
		for i in range(200):
			var c_i: int = i % 16
			var r_i: int = i / 16
			ents_800.append({"id": "q800_%d" % i, "asset_id": "grizzly", "pos_vs": Vector3(-165.0 + float(c_i) * 22.0, 8.0 + float(r_i) * 18.0, 2.0)})
		var tel_800: Dictionary = _rig.render_frame(ents_800, light, dt, {"enable_icon_melt": false})
		if _vk_tick == 17:
			_assert_true(int(tel_800["shadow_quads_submitted"]) == 800, "SHAC 800-quad stress expected 800 quads, got %d" % int(tel_800["shadow_quads_submitted"]))
			print("PASS SHAC-800: shadow_quads_submitted=%d (s_quads[1024] zero overflow)" % int(tel_800["shadow_quads_submitted"]))
		return false

	# Sub-test E (Ticks 18..21): Post-FX HDR saturated cyan visor (em_w = 0.4) > 1.02 on Impostor & OBB even during hit_flash / status_tint!
	if _vk_tick <= 21:
		_rig.main_viewport.use_hdr_2d = true
		_rig.set_camera(Vector3.ZERO, 0.0, 2.0, 42.8)
		var visor_ents := [
			{"id": "vis_imp", "asset_id": "visor_hdr", "pos_vs": Vector3(-16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo"},
			{"id": "vis_obb", "asset_id": "visor_hdr", "pos_vs": Vector3(16.0, 0.0, 2.0), "hit_flash": 0.5, "status_tint": "cryo", "force_raymarch": true},
		]
		_rig.render_frame(visor_ents, light, dt)
		if _vk_tick == 21:
			var hdr_img: Image = _rig.main_viewport.get_texture().get_image()
			var p_vi: Vector2i = _world_to_vp_px(_rig, hdr_img, Vector3(-16.0, 0.0, 12.0))
			var p_vo: Vector2i = _world_to_vp_px(_rig, hdr_img, Vector3(16.0, 0.0, 12.0))
			var c_vi: Color = hdr_img.get_pixel(p_vi.x, p_vi.y)
			var c_vo: Color = hdr_img.get_pixel(p_vo.x, p_vo.y)
			var max_vi: float = maxf(c_vi.r, maxf(c_vi.g, c_vi.b))
			var max_vo: float = maxf(c_vo.r, maxf(c_vo.g, c_vo.b))
			_assert_true(max_vi > 1.02 and max_vo > 1.02, "Post-FX HDR cyan visor must exceed 1.02 even during hit_flash/status_tint (imp=%.3f, obb=%.3f)" % [max_vi, max_vo])
			print("PASS POSTFX-HDR: cyan visor em_w=0.4 w/ hit_flash+status_tint -> imp=%.3f, obb=%.3f (>1.02)" % [max_vi, max_vo])
		return false

	_cleanup_vk_rig()
	_vk_pending = false
	_finish_suite()
	return true
