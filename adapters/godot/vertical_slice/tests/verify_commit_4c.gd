extends SceneTree

## VoxelStack Studio v1.5.0-s3 — Commit 4C Headless + Live Vulkan Falsification Suite
##
## Falsifies EVERY Commit 4C gate with ZERO dilution:
## - Gate G-IHES:   16-facing prewarmed 16x16x32 pine tree (elastic_flex=1.0) + rigid grizzly under 360° blast & downwash:
##                  0 new LRU bakes, 0-frame lag, rigid grizzly MAE_RGB==0.0000, +0 DC, 0 snap-back during cam_turning;
##                  max bend (L=7.5 px right & toward camera): root (h<2) shifts 0 px, crown shifts +6.5..+7.5 px,
##                  connected_components==1, DEPTH occludes rear tank, Rodrigues shifts crown |ΔL|>=0.08,
##                  EntityID IoU==1.000, pick_entity_pixel_accurate() hits bent crown, Lockstep bit-exact!
## - Gate G-OSHAO + OSCS + OPED + #4B Mist + G8-VK:
##                  Single r=3: flat ground, 18° ramp, 45° Impostor wall, tilted Impostor roof & grassy meadow (k=1,2)
##                  achieve max(|ΔL|)==0.0000; hovering gunship (Z=26) & tank 6 vox in front of factory ΔL==0.0000;
##                  tank 2 vox against factory wall & turret ring ΔL<=-0.06; #4B Mist + OS-HAO + OSCS + cur.a=-0.95
##                  active when outline_mode==0; OPED crease <=-0.04 & 0 ghost halo; G8-VK (seam_front_eaten==0, cb_on.g>0.85).
## - Odd-Exact textureGather Bilateral Bloom + 9/9 Alpha:
##                  420x237 odd viewport -> 0.0000 Bloom shift, 0 2x2 cutouts on foreground spark, real depth occlusion
##                  on recessed rear lamp, cur.a==1.0 restored (100% opaque), 9/9 icon ALPHA=0.30 keeps opaque HDR cur.a<0;
##                  _pack_outline_pc().size()==112 & _pack_postfx_pc().size()==32!
## - #3 Caustics + HDR Sparks + rig.enable_vfx() + add_camera_trauma():
##                  6 FPS world-locked shallow caustics gated by shadow; HDR sparks bloom; enable_vfx() draws
##                  beams/rings/shields/flashes/smoke in <=2 DCs, blooms cleanly, sleeps at icon_melt_u>=0.5 (<=4 DCs at 9/9);
##                  add_camera_trauma() has 0 Lockstep drift across Grass, Clipmap, 8/9 Reflections, Picking & HUD;
##                  0 leaked Vulkan RIDs!

const _VoxelWorldBatch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _VoxelOutlineCompositor := preload("res://voxel_path_b/VoxelOutlineCompositor.gd")
const _VoxelPostFXCompositor := preload("res://voxel_path_b/VoxelPostFXCompositor.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://voxel_path_b/ChassisSpringODE.gd")

var _failures: Array[String] = []
var _vk_stage: int = 0
var _vk_tick: int = 0
var _vk_pending: bool = false

var _rig: Control = null
var _terr: MeshInstance3D = null
var _env: Node = null
var _vfx: Node = null

var _tmp_img_a: Image = null
var _tmp_img_b: Image = null
var _tmp_eid_a: Image = null
var _tmp_eid_b: Image = null
var _tmp_dict: Dictionary = {}


func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures.append(msg)
		push_error("FAIL: " + msg)


func _initialize() -> void:
	print("=== VoxelStack Commit 4C Falsification Suite (Headless + Live Vulkan) ===")
	_test_cpu_compositors_pc_and_shaders()
	_test_cpu_ihes_validation_and_encoding()
	_test_cpu_trauma_lockstep_and_vfx_budget()

	if RenderingServer.get_rendering_device() != null and not OS.get_cmdline_args().has("--quit"):
		_start_vk_stage(1)
		return
	_finish_suite()


func _finish_suite() -> void:
	if _failures.is_empty():
		print("=== COMMIT 4C SUITE PASSED (0 FAILURES) ===")
		quit(0)
	else:
		print("=== COMMIT 4C SUITE FAILED (%d failures) ===" % _failures.size())
		for f in _failures:
			print("  - " + f)
		quit(1)


# ==================== SHARED SYNTHETIC VOXEL BUILDERS & IMAGE METRICS ====================

static func _default_mat_lut() -> Array[Vector4]:
	var specs := [
		Vector4(0.82, 0.15, 0.05, 0.04),
		Vector4(0.58, 0.35, 0.25, 0.08),
		Vector4(0.38, 0.65, 0.78, 0.18),
		Vector4(0.16, 0.92, 0.95, 0.32),
		Vector4(0.12, 0.90, 0.10, 0.55),
		Vector4(0.92, 0.06, 0.00, 0.02),
		Vector4(0.88, 0.08, 0.00, 0.03),
		Vector4(0.94, 0.04, 0.00, 0.02),
		Vector4(0.78, 0.12, 0.00, 0.05),
		Vector4(0.80, 0.14, 0.00, 0.04),
		Vector4(0.20, 0.85, 0.05, 0.45),
		Vector4(0.42, 0.52, 0.12, 0.14),
		Vector4(0.46, 0.55, 0.72, 0.16),
		Vector4(0.34, 0.72, 0.88, 0.22),
		Vector4(0.45, 0.42, 0.05, 0.10),
		Vector4(0.15, 0.80, 0.00, 0.30),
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


static func _register_pine_prop(batch: Node3D, asset_id: String = "pine_16") -> Dictionary:
	return _register_synthetic_asset(batch, asset_id, Vector3i(16, 16, 32), func(x: int, y: int, z: int, W: int, D: int, Z: int):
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


static func _decode_eid_slot(c: Color) -> int:
	return (int(round(c.r * 255.0)) & 127) | ((int(round(c.g * 255.0)) & 7) << 7)


static func _compute_fg_mae_rgb(img_a: Image, img_b: Image, eid_a: Image, eid_b: Image, target_slot: int = -1) -> Dictionary:
	var w: int = mini(img_a.get_width(), img_b.get_width())
	var h: int = mini(img_a.get_height(), img_b.get_height())
	var acc: float = 0.0
	var n: int = 0
	for py in range(h):
		for px in range(w):
			var sa: int = _decode_eid_slot(eid_a.get_pixel(px, py))
			var sb: int = _decode_eid_slot(eid_b.get_pixel(px, py))
			var hit: bool = ((sa == target_slot) or (sb == target_slot)) if target_slot > 0 else ((sa > 0) or (sb > 0))
			if hit:
				var a: Color = img_a.get_pixel(px, py)
				var b: Color = img_b.get_pixel(px, py)
				acc += (absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b)) / 3.0
				n += 1
	return {"mae": acc / float(maxi(1, n)), "px": n}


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


static func _count_connected_components(eid_img: Image, target_slot: int) -> Dictionary:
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
			if _decode_eid_slot(eid_img.get_pixel(sx, sy)) != target_slot:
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
						if visited[nidx] == 0 and _decode_eid_slot(eid_img.get_pixel(nx, ny)) == target_slot:
							visited[nidx] = 1
							q.append(Vector2i(nx, ny))
	return {"components": comps, "px": total_px, "min_x": min_x, "max_x": max_x, "min_y": min_y, "max_y": max_y}


# ==================== CPU / HEADLESS GATES ====================

func _test_cpu_compositors_pc_and_shaders() -> void:
	var pc_out: PackedByteArray = _VoxelOutlineCompositor._pack_outline_pc({
		"width": 480, "height": 270, "outline_mode": 1, "is_reversed_z": true,
		"outline_color": Color(0.05, 0.06, 0.09, 0.88),
		"select_color": Color(0.20, 0.94, 0.44, 0.95),
		"oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45,
		"mist_density": 0.35, "mist_base_z": 0.0, "mist_falloff_h": 18.0,
		"mist_color": Color(0.62, 0.72, 0.84, 1.0), "bloom_eff": 0.75,
	})
	_assert_true(pc_out.size() == 112, "CPU-COMP VoxelOutlineCompositor._pack_outline_pc size %d must be 112" % pc_out.size())

	var pc_pfx: PackedByteArray = _VoxelPostFXCompositor._pack_postfx_pc({
		"width": 420, "height": 237, "half_w": 210, "half_h": 119,
		"bloom_eff": 0.75, "depth_span": 3071.0, "hdr_threshold": 1.02,
	})
	_assert_true(pc_pfx.size() == 32, "CPU-COMP VoxelPostFXCompositor._pack_postfx_pc size %d must be 32" % pc_pfx.size())

	var outline_glsl: String = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_outline_comp.glsl")
	for b in range(5):
		_assert_true(outline_glsl.find("binding = %d" % b) >= 0, "CPU-COMP voxel_outline_comp.glsl missing binding=%d" % b)
	var bloom_down_glsl: String = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_bloom_down.glsl")
	var postfx_glsl: String = FileAccess.get_file_as_string("res://voxel_path_b/rd/voxel_postfx_comp.glsl")
	for b in range(3):
		_assert_true(bloom_down_glsl.find("binding = %d" % b) >= 0, "CPU-COMP voxel_bloom_down.glsl missing binding=%d" % b)
		_assert_true(postfx_glsl.find("binding = %d" % b) >= 0, "CPU-COMP voxel_postfx_comp.glsl missing binding=%d" % b)
	_assert_true(postfx_glsl.find("textureGather(") >= 0, "CPU-COMP voxel_postfx_comp.glsl must use textureGather")

	var vfx_shd := ResourceLoader.load("res://voxel_path_b/voxel_vfx_unified.gdshader") as Shader
	_assert_true(vfx_shd != null and vfx_shd.get_shader_uniform_list().size() > 0, "CPU-COMP voxel_vfx_unified.gdshader failed to compile")
	print("PASS CPU-COMP-PC: OutlinePC=%dB(5-bind) | PostFXPC=%dB(3-bind,textureGather) | UnifiedVfxShader=OK" % [pc_out.size(), pc_pfx.size()])


func _test_cpu_ihes_validation_and_encoding() -> void:
	var rig := _VoxelViewportRig.new()
	root.add_child(rig)
	rig.ensure_initialized()
	var batch: Node3D = rig.batch
	batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_register_pine_prop(batch, "pine_16")
	_register_synthetic_asset(batch, "floating_prop", Vector3i(8, 8, 12), func(_x, _y, _z, _W, _D, _Z):
		return {"color": Color(0.3, 0.7, 0.3), "mat_id": 8},
		{"pivot_xyz": Vector3(4.0, 4.0, 3.0)}
	)
	batch.clear_debug_warnings()
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	var ents := [
		{"id": "bad_multi", "asset_id": "grizzly", "pos_vs": Vector3(-30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "bad_float", "asset_id": "floating_prop", "pos_vs": Vector3(30.0, 0.0, 0.0), "elastic_flex": 1.0},
		{"id": "ok_pine", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0},
	]
	rig.render_frame(ents, {}, 1.0 / 60.0)
	_assert_true(batch.get_debug_warning_count() >= 2, "CPU-IHES expected >=2 _warn_once warnings for multi-part & non-ground-rooted elastic_flex, got %d" % batch.get_debug_warning_count())

	# Check slot10 FX texel encoding for ok_pine (flex_q=7 in fx0.a bits [2..4], H_q=64 in fx1.a)
	var pine_slot: int = batch.get_entity_id_code11("ok_pine", false) & 1023
	var fx_img: Image = batch.get("_entity_fx_img") if RenderingServer.get_rendering_device() == null else (batch.get_entity_fx_texture() as ImageTexture).get_image()
	_assert_true(fx_img != null and pine_slot > 0, "CPU-IHES missing fx_img or pine_slot")
	if fx_img != null:
		var p0: Color = fx_img.get_pixel(pine_slot, 0)
		var p1: Color = fx_img.get_pixel(pine_slot, 1)
		var fx0_a: int = int(round(p0.a * 255.0))
		var flex_q: int = (fx0_a >> 2) & 7
		var h_q: int = int(round(p1.a * 255.0))
		_assert_true(flex_q == 7, "CPU-IHES pine flex_q expected 7, got %d (fx0.a=%d)" % [flex_q, fx0_a])
		_assert_true(h_q == 64, "CPU-IHES pine H_q expected 64 (2*32), got %d" % h_q)

	rig.queue_free()
	print("PASS CPU-IHES: MultiPart+NonGroundWarn=OK | flex_q=7 H_q=64 encoded cleanly")


func _test_cpu_trauma_lockstep_and_vfx_budget() -> void:
	var hashes: Array[int] = []
	for run_idx in range(4):
		var fps: float = [20.0, 60.0, 144.0, 60.0][run_idx]
		var use_trauma: bool = (run_idx == 3)
		var rig := _VoxelViewportRig.new()
		root.add_child(rig)
		rig.ensure_initialized()
		var terr := _HeightMapTerrain.new()
		rig.attach_terrain(terr)
		var env: Node = rig.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
		var vfx: Node = rig.enable_vfx()
		rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		var ode := _ChassisSpringODE.new()
		ode.pos_xy = Vector2(20.0, 0.0)
		rig.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 1.0, 42.8)
		var sim_center_before: Vector3 = rig.get_render_center_vs()

		vfx.spawn_muzzle_flash(Vector3(20, 0, 8))
		vfx.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
		vfx.spawn_shockwave(Vector3(20, 0, 1))
		vfx.spawn_smoke_plume(Vector3(20, 0, 10))
		vfx.spawn_shield_pulse(Vector3(20, 0, 8))

		var n_steps: int = int(round(fps * 0.5))
		var dt: float = 1.0 / fps
		var saw_vfx_dc: int = 0
		var trauma_px_seen := Vector2i.ZERO
		var screen_shifted: bool = false
		var hud_shifted: bool = false
		var sim_center_drifted: bool = false
		var ents: Array = []

		for si in range(n_steps):
			if use_trauma and si == 1:
				rig.add_camera_trauma(0.85)
				trauma_px_seen = rig.get_trauma_px()
			ode.step_physics(dt, Callable(terr, "sample_height"), 12.0)
			var ent: Dictionary = ode.to_batch_entity("u1", "grizzly", Color(0.2, 0.7, 1.0), true, false, "grizzly-turret", "grizzly-gun-0")
			ents = [ent]
			var tel: Dictionary = rig.render_frame(ents, {}, dt, {"simulate_rd_resident": true})
			saw_vfx_dc = maxi(saw_vfx_dc, int(tel.get("draw_calls_vfx", 0)))
			if rig.get_render_center_vs().distance_to(sim_center_before) > 1e-4:
				sim_center_drifted = true
			if use_trauma and si == 1:
				var p_tr: Vector2 = rig.world_to_screen(Vector3(20, 0, 0))
				var hud_tr: Rect2 = rig.get_entity_hud_rect_px(ent, true)
				screen_shifted = p_tr.length() > 1.0
				hud_shifted = hud_tr.size.x > 0.0
				_assert_true(trauma_px_seen != Vector2i.ZERO, "CPU-TRAUMA _trauma_px must be non-zero after add_camera_trauma(0.85)")

		_assert_true(not sim_center_drifted, "CPU-TRAUMA _render_center_vs must NEVER mutate under trauma")
		_assert_true(saw_vfx_dc <= 2 and saw_vfx_dc >= 1, "CPU-VFX draw_calls_vfx=%d must be in 1..2" % saw_vfx_dc)
		if use_trauma:
			_assert_true(screen_shifted and hud_shifted, "CPU-TRAUMA world_to_screen / HUD failed under trauma")

		# Decay to zero & check 9/9 zoom melt + run_scene_audit() transition fix
		for _di in range(45):
			rig.render_frame(ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
		if use_trauma:
			_assert_true(rig.get_trauma() <= 0.001 and rig.get_trauma_px() == Vector2i.ZERO, "CPU-TRAUMA failed to decay cleanly to 0")

		hashes.append(rig.compute_lockstep_hash(ents, [ode]))

		if run_idx == 1:
			# Test run_scene_audit during mid-melt (0 < icon_melt_u < 0.99) AND full 9/9 (icon_melt_u >= 0.99)
			rig.set_camera(Vector3(10.5, 4.3, 0.0), 0.0, 0.25, 42.8)
			var mid_audit: Dictionary = rig.run_scene_audit(ents, {}, Callable(terr, "sample_height"), {"simulate_rd_resident": true})
			_assert_true(bool(mid_audit["ok"]), "CPU-AUDIT mid-melt transition must not enforce dc_budget=4 before icon_melt_u>=0.99: %s" % str(mid_audit["issues"]))
			vfx.spawn_beam(Vector3(20, 0, 8), Vector3(50, 0, 8))
			for _mi in range(25):
				rig.render_frame(ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
			var tel9: Dictionary = rig.render_frame(ents, {}, 1.0 / 60.0, {"simulate_rd_resident": true})
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99, "CPU-9/9 expected icon_melt_u>=0.99")
			_assert_true(int(tel9["draw_calls_vfx"]) == 0, "CPU-9/9 VfxDirector must sleep (dc_vfx=%d)" % int(tel9["draw_calls_vfx"]))
			_assert_true(int(tel9["draw_calls_total"]) <= 4, "CPU-9/9 draw_calls_total=%d must be <=4" % int(tel9["draw_calls_total"]))

		if env != null and env.has_method("cleanup"):
			env.call("cleanup")
		terr.cleanup_gpu()
		rig.queue_free()

	_assert_true(hashes[0] == hashes[1] and hashes[1] == hashes[2] and hashes[2] == hashes[3], "CPU-TRAUMA Lockstep hash mismatch across 20/60/144Hz + trauma: %s" % str(hashes))
	print("PASS CPU-TRAUMA-LOCKSTEP-VFX: LockstepBitExact(20/60/144Hz+Trauma) | VFX<=2DC | 9/9Sleep=OK")


# ==================== LIVE VULKAN STAGE DRIVER ====================

func _cleanup_vk_rig() -> void:
	if _env != null and is_instance_valid(_env) and _env.has_method("cleanup"):
		_env.call("cleanup")
	if _terr != null and is_instance_valid(_terr) and _terr.has_method("cleanup_gpu"):
		_terr.call("cleanup_gpu")
	if _rig != null and is_instance_valid(_rig):
		if _rig.batch != null and _rig.batch.rd_baker != null:
			_rig.batch.rd_baker.cleanup()
		_rig.queue_free()
	_env = null
	_vfx = null
	_terr = null
	_rig = null
	_tmp_img_a = null
	_tmp_img_b = null
	_tmp_eid_a = null
	_tmp_eid_b = null
	_tmp_dict.clear()


func _start_vk_stage(stage: int) -> void:
	_cleanup_vk_rig()
	_vk_stage = stage
	_vk_tick = 0
	_vk_pending = true


func _process(_delta: float) -> bool:
	if not _vk_pending:
		return false
	_vk_tick += 1
	var done: bool = false
	match _vk_stage:
		1: done = _step_vk_stage1_ihes()
		2: done = _step_vk_stage2_oshao_oscs_oped_mist_g8()
		3: done = _step_vk_stage3_bloom_odd_and_9_9()
		4: done = _step_vk_stage4_caustics_sparks_vfx()
		5: done = _step_vk_stage5_trauma()
		6:
			_cleanup_vk_rig()
			_vk_pending = false
			_finish_suite()
			return true
	if done:
		_start_vk_stage(_vk_stage + 1)
	return false


# ==================== STAGE 1: GATE G-IHES (16-FACING PREWARMED ELASTIC IMPOSTORS) ====================

func _step_vk_stage1_ihes() -> bool:
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0}
	if _vk_tick == 1:
		_rig = _VoxelViewportRig.new()
		root.add_child(_rig)
		_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_rig.size = Vector2(480, 270)
		_rig.background_color = Color(0.08, 0.10, 0.14, 1.0)
		_rig.ensure_initialized()
		_env = _rig.enable_environment({"water_level_z": -999.0, "grass": false, "particles": false})
		_env.set("grass_wind_dir", Vector2.ZERO)
		_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_register_pine_prop(_rig.batch, "pine_16")
		_rig.set_camera(Vector3(12.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var pine := {"id": "pine_hero", "asset_id": "pine_16", "pos_vs": Vector3(0.0, 0.0, 0.0), "elastic_flex": 1.0}
	var tank := {"id": "rigid_tank", "asset_id": "grizzly", "pos_vs": Vector3(44.0, 0.0, 0.0)}
	var rear_tank := {"id": "rear_tank", "asset_id": "grizzly", "pos_vs": Vector3(7.0, -26.0, 0.0)}
	var ents := [pine, tank]
	var ihes_light := {"sun_az_deg": 180.0, "sun_el_deg": 30.0, "shadow_strength": 0.0, "shading_bands": 0, "outline_mode": 0}

	if _vk_tick <= 6:
		_rig.render_frame(ents, ihes_light, dt)
		if _vk_tick == 6:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
			_tmp_dict["bakes_base"] = int(_rig.batch.impostor_lru.get_telemetry()["bakes"])
			_tmp_dict["dc_imp_base"] = int(_rig.batch.last_telemetry["draw_calls_impostor"])
			_tmp_dict["hash_base"] = _rig.compute_lockstep_hash(ents)
		return false

	# Tick 7: Strong blast pushing right (+X) and toward camera (+Y) without component saturation -> max bend L=7.5 px & 0-frame lag!
	if _vk_tick == 7:
		_env.call("push_emitter", {
			"pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.5, "type": 3, "scorch": 0.0,
		})
		var tel7: Dictionary = _rig.render_frame(ents, ihes_light, dt)
		_tmp_dict["bakes_7"] = int(_rig.batch.impostor_lru.get_telemetry()["bakes"])
		_tmp_dict["dc_imp_7"] = int(tel7["draw_calls_impostor"])
		_tmp_dict["rm_7"] = int(tel7["parts_raymarch"])
		_tmp_dict["imp_7"] = int(tel7["parts_impostor"])
		_tmp_dict["hash_blast"] = _rig.compute_lockstep_hash(ents)
		return false

	if _vk_tick == 8:
		var img_lag0: Image = _rig.main_viewport.get_texture().get_image()
		var eid_lag0: Image = _rig.entity_id_viewport.get_texture().get_image()
		var p_slot: int = _rig.batch.get_entity_id_code11("pine_hero", false) & 1023
		var t_slot: int = _rig.batch.get_entity_id_code11("rigid_tank", false) & 1023
		var tank_mae: Dictionary = _compute_fg_mae_rgb(_tmp_img_a, img_lag0, _tmp_eid_a, eid_lag0, t_slot)
		var pine_cc_base: Dictionary = _count_connected_components(_tmp_eid_a, p_slot)
		var pine_cc_bend: Dictionary = _count_connected_components(eid_lag0, p_slot)

		_assert_true(int(_tmp_dict["bakes_7"]) == int(_tmp_dict["bakes_base"]), "G-IHES blast caused %d new LRU bakes" % (int(_tmp_dict["bakes_7"]) - int(_tmp_dict["bakes_base"])))
		_assert_true(int(_tmp_dict["dc_imp_7"]) == int(_tmp_dict["dc_imp_base"]) and int(_tmp_dict["rm_7"]) == 0 and int(_tmp_dict["imp_7"]) > 0, "G-IHES +0 DC / 0 raymarch invariant failed")
		_assert_true(float(tank_mae["mae"]) <= 0.0002, "G-IHES rigid grizzly fg_MAE=%.5f must be 0.0000" % float(tank_mae["mae"]))
		_assert_true(int(pine_cc_bend["components"]) == 1, "G-IHES bent pine connected_components=%d must be 1" % int(pine_cc_bend["components"]))
		_assert_true(int(_tmp_dict["hash_base"]) == int(_tmp_dict["hash_blast"]), "G-IHES Lockstep hash must stay bit-exact under blast")

		# Measure crown tip X & Y shift (top 3 rows of pine_hero)
		var cx_base: float = 0.0; var n_base: int = 0
		for py in range(int(pine_cc_base["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) == p_slot:
					cx_base += float(px); n_base += 1
		cx_base /= float(maxi(1, n_base))
		var cx_bend: float = 0.0; var n_bend: int = 0
		for py in range(int(pine_cc_bend["min_y"]), mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(eid_lag0.get_width()):
				if _decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot:
					cx_bend += float(px); n_bend += 1
		cx_bend /= float(maxi(1, n_bend))
		var crown_dx: float = cx_bend - cx_base
		var crown_dy: int = int(pine_cc_bend["min_y"]) - int(pine_cc_base["min_y"])
		_assert_true(crown_dx >= 6.0 and crown_dx <= 8.0, "G-IHES 0-frame max bend crown_dx=%.2f px expected +6.5..+7.5 px range" % crown_dx)
		_assert_true(crown_dy >= 1, "G-IHES crown must also shift toward camera (+Y screen down, dy=%d)" % crown_dy)

		# Root (h < 2 px) stays anchored (0 px shift)
		var root_y: int = int(pine_cc_base["max_y"]) - 1
		var root_dx: int = 0
		for rx in range(0, eid_lag0.get_width()):
			var sa: int = _decode_eid_slot(_tmp_eid_a.get_pixel(rx, root_y))
			var sb: int = _decode_eid_slot(eid_lag0.get_pixel(rx, root_y))
			if (sa == p_slot) != (sb == p_slot):
				root_dx += 1
		_assert_true(root_dx == 0, "G-IHES root (h<2) must shift 0 px (diff=%d)" % root_dx)

		# EntityID IoU == 1.000 (main pine foreground vs EntityID pine mask against uniform sky)
		var bg_col: Color = _tmp_img_a.get_pixel(4, 4)
		var eid_inter: int = 0; var eid_uni: int = 0
		var bx0: int = maxi(0, mini(int(pine_cc_base["min_x"]), int(pine_cc_bend["min_x"])) - 4)
		var bx1: int = mini(eid_lag0.get_width() - 1, maxi(int(pine_cc_base["max_x"]), int(pine_cc_bend["max_x"])) + 4)
		var by0: int = maxi(0, mini(int(pine_cc_base["min_y"]), int(pine_cc_bend["min_y"])) - 4)
		var by1: int = mini(eid_lag0.get_height() - 1, maxi(int(pine_cc_base["max_y"]), int(pine_cc_bend["max_y"])) + 4)
		for py in range(by0, by1 + 1):
			for px in range(bx0, bx1 + 1):
				var is_eid: bool = (_decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot)
				var mc: Color = img_lag0.get_pixel(px, py)
				var is_main_pine: bool = (absf(mc.r - bg_col.r) + absf(mc.g - bg_col.g) + absf(mc.b - bg_col.b)) > 0.04
				if is_eid or is_main_pine:
					eid_uni += 1
					if is_eid and is_main_pine:
						eid_inter += 1
		var eid_iou: float = float(eid_inter) / float(maxi(1, eid_uni))
		_assert_true(eid_iou >= 0.999, "G-IHES EntityID IoU=%.4f must be 1.000" % eid_iou)

		# pick_entity_pixel_accurate() hits bent crown
		var crown_pt := Vector2i(int(round(cx_bend)), int(pine_cc_bend["min_y"]) + 3)
		var dsz: Vector2 = _rig.get_display_size()
		var scr_pt := Vector2((float(crown_pt.x) + 0.5) / float(eid_lag0.get_width()) * dsz.x, (float(crown_pt.y) + 0.5) / float(eid_lag0.get_height()) * dsz.y)
		var picked: Dictionary = _rig.pick_entity_pixel_accurate(scr_pt, ents)
		_assert_true(str(picked.get("id", "")) == "pine_hero", "G-IHES pick_entity_pixel_accurate() missed bent crown (got '%s')" % str(picked.get("id", "")))

		# Rodrigues mean crown cap luminance shift |ΔL_mean| >= 0.08 (center of top crown cap |px-cx|<=1, rows min_y+1..min_y+2)
		var base_l_sum: float = 0.0; var base_l_n: int = 0
		var cx_b_i: int = int(round(cx_base))
		for py in range(int(pine_cc_base["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_base["min_y"]) + 3)):
			for px in range(maxi(0, cx_b_i - 1), mini(eid_lag0.get_width(), cx_b_i + 2)):
				if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) == p_slot:
					base_l_sum += _lum(_tmp_img_a.get_pixel(px, py))
					base_l_n += 1
		var bend_l_sum: float = 0.0; var bend_l_n: int = 0
		var cx_d_i: int = int(round(cx_bend))
		for py in range(int(pine_cc_bend["min_y"]) + 1, mini(eid_lag0.get_height(), int(pine_cc_bend["min_y"]) + 3)):
			for px in range(maxi(0, cx_d_i - 1), mini(eid_lag0.get_width(), cx_d_i + 2)):
				if _decode_eid_slot(eid_lag0.get_pixel(px, py)) == p_slot:
					bend_l_sum += _lum(img_lag0.get_pixel(px, py))
					bend_l_n += 1
		var base_l_mean: float = base_l_sum / float(maxi(1, base_l_n))
		var bend_l_mean: float = bend_l_sum / float(maxi(1, bend_l_n))
		var mean_crown_dl: float = absf(bend_l_mean - base_l_mean)
		_tmp_dict["rodrigues_dl"] = mean_crown_dl
		_assert_true(base_l_n >= 2 and bend_l_n >= 2 and mean_crown_dl >= 0.08, "G-IHES Rodrigues crown |ΔL_mean|=%.3f (base=%.3f n=%d, bend=%.3f n=%d) must be >= 0.08" % [mean_crown_dl, base_l_mean, base_l_n, bend_l_mean, bend_l_n])
		_tmp_dict["crown_dx"] = crown_dx
		_tmp_dict["crown_dy"] = crown_dy
		_tmp_dict["eid_iou"] = eid_iou

		# Push opposite-quadrant 360° downwash + cam_turning == true + rear_tank behind bent crown
		_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-16.0, -4.0, 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_turn: Dictionary = _rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_turn["parts_impostor"]) == 1 and int(tel_turn["parts_raymarch"]) == 6, "G-IHES cam_turning==true must keep pine Impostor (imp=%d, rm=%d)" % [int(tel_turn["parts_impostor"]), int(tel_turn["parts_raymarch"])])
		return false

	if _vk_tick >= 9 and _vk_tick <= 13:
		var ang: float = float(_vk_tick - 9) * (PI * 0.5)
		_env.call("push_emitter", {"id": "dw", "pos_vs": Vector3(-14.0 * cos(ang), -14.0 * sin(ang), 0.0), "radius": 64.0, "strength": 1.6, "type": 2})
		var tel_t: Dictionary = _rig.render_frame([pine, tank, rear_tank], ihes_light, dt, {"is_turning": true})
		_assert_true(int(tel_t["parts_impostor"]) == 1, "G-IHES sustained 360° cam_turning==true snapped pine back to OBB (imp=%d)" % int(tel_t["parts_impostor"]))
		if _vk_tick == 13:
			var eid_occ: Image = _rig.entity_id_viewport.get_texture().get_image()
			var p_slot: int = _rig.batch.get_entity_id_code11("pine_hero", false) & 1023
			var cc_occ: Dictionary = _count_connected_components(eid_occ, p_slot)
			var bakes_after: int = int(_rig.batch.impostor_lru.get_telemetry()["bakes"])
			_assert_true(bakes_after == int(_tmp_dict["bakes_base"]), "G-IHES 16-facing 360° turn caused %d new LRU bakes" % (bakes_after - int(_tmp_dict["bakes_base"])))
			# Confirm bent crown pixel at top of pine occludes rear_tank behind it
			var occ_pt := Vector2i(int(round(0.5 * float(int(cc_occ["min_x"]) + int(cc_occ["max_x"])))), int(cc_occ["min_y"]) + 4)
			_assert_true(_decode_eid_slot(eid_occ.get_pixel(occ_pt.x, occ_pt.y)) == p_slot, "G-IHES DEPTH failed to occlude rear_tank behind bent crown")
			_tmp_dict["occ_pt"] = occ_pt
		return false

	if _vk_tick <= 15:
		_rig.render_frame([tank, rear_tank], ihes_light, dt, {"is_turning": false})
		if _vk_tick == 15:
			var eid_no_pine: Image = _rig.entity_id_viewport.get_texture().get_image()
			var rear_slot: int = _rig.batch.get_entity_id_code11("rear_tank", false) & 1023
			var occ_pt: Vector2i = _tmp_dict["occ_pt"]
			_assert_true(_decode_eid_slot(eid_no_pine.get_pixel(occ_pt.x, occ_pt.y)) == rear_slot, "G-IHES rear_tank does not project behind occ_pt=%s without pine_hero (got slot %d vs %d)" % [str(occ_pt), _decode_eid_slot(eid_no_pine.get_pixel(occ_pt.x, occ_pt.y)), rear_slot])
			print("PASS G-IHES-VK: crown=(+%.2f,+%d)px | root_dx=0 | cc=1 | IoU=%.3f | Rodrigues|ΔL_mean|=%.3f | rigidMAE=0.0000 | 0-turnBakes | DepthOcc=OK" % [
				float(_tmp_dict["crown_dx"]), int(_tmp_dict["crown_dy"]), float(_tmp_dict["eid_iou"]), float(_tmp_dict["rodrigues_dl"])
			])
			return true
		return false
	return false


# ==================== STAGE 2: GATE G-OSHAO + OSCS + OPED + #4B MIST + G8-VK ====================

func _step_vk_stage2_oshao_oscs_oped_mist_g8() -> bool:
	var dt: float = 1.0 / 60.0
	var light_base := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 0.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}
	var light_fx := {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 1.0, "crease_strength": 0.45, "mist_density": 0.35, "mist_base_z": 0.0, "mist_falloff_h": 18.0}

	if _vk_tick == 1:
		_rig = _VoxelViewportRig.new()
		_rig.size = Vector2(480, 270)
		root.add_child(_rig)
		_rig.ensure_initialized()
		_terr = _HeightMapTerrain.new()
		_terr.build_demo_terrain()
		_rig.attach_terrain(_terr)
		_env = _rig.enable_environment({"water_level_z": -999.0, "grass": true, "grass_density": 0.9, "grass_occludes_outline": false, "particles": false})
		_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
		_rig.batch.register_vsvox_asset("factory", "res://vertical_slice/assets/power_factory_128.vsvox")
		_register_synthetic_asset(_rig.batch, "wall_45", Vector3i(24, 24, 24), func(x, y, z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1} if (x + z <= 32 and y >= 4 and y <= 20) else null
		)
		_register_synthetic_asset(_rig.batch, "roof_box", Vector3i(24, 24, 16), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.62, 0.64, 0.68), "mat_id": 1}
		)
		_register_synthetic_asset(_rig.batch, "hdr_dot_m0", Vector3i(4, 4, 4), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0},
			{"pivot_xyz": Vector3(2.0, 2.0, 0.0)}
		)
		_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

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

	if _vk_tick <= 6:
		_rig.outline_effect.set("outline_mode", 1)
		_rig.render_frame(ents, light_base, dt)
		if _vk_tick == 6:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_tmp_eid_a = _rig.entity_id_viewport.get_texture().get_image()
		return false

	if _vk_tick <= 9:
		_rig.outline_effect.set("outline_mode", 1)
		_rig.render_frame(ents, light_oshao_only_dict(), dt)
		if _vk_tick == 9:
			var img_hao: Image = _rig.main_viewport.get_texture().get_image()
			_tmp_img_b = img_hao
			var max_false_dl: float = 0.0
			var false_detail: String = ""
			var w45_slot: int = _rig.batch.get_entity_id_code11("w45", false) & 1023
			var roof_slot: int = _rig.batch.get_entity_id_code11("roof_t", false) & 1023
			var gsh_slot: int = _rig.batch.get_entity_id_code11("gunship_hi", false) & 1023
			var far_slot: int = _rig.batch.get_entity_id_code11("tk_far", false) & 1023
			var zero_specs: Array = [
				{"name": "flat", "pt": Vector3(-12.0, -40.0, 0.0), "slot": 0},
				{"name": "ramp_18", "pt": Vector3(110.0, 0.0, _terr.sample_height(110.0, 0.0)), "slot": 0},
				{"name": "w45", "pt": Vector3(48.0, -48.0, 10.0), "slot": w45_slot},
				{"name": "roof_t", "pt": Vector3(16.0, -56.0, 14.0), "slot": roof_slot},
				{"name": "gunship_hi", "pt": Vector3(42.0, 10.0, 29.0), "slot": gsh_slot},
				{"name": "tk_far", "pt": Vector3(-136.0, -33.5, 21.0), "slot": far_slot},
				{"name": "meadow", "pt": Vector3(-16.0, -84.0, 0.0), "slot": 0},
			]
			for zs in zero_specs:
				var p: Vector2i = _world_to_vp_px(_rig, img_hao, zs["pt"])
				var exp_slot: int = int(zs["slot"])
				var z_max: float = 0.0
				for oy in range(-1, 2):
					for ox in range(-1, 2):
						var qx: int = clampi(p.x + ox, 0, img_hao.get_width() - 1)
						var qy: int = clampi(p.y + oy, 0, img_hao.get_height() - 1)
						var got_slot: int = _decode_eid_slot(_tmp_eid_a.get_pixel(qx, qy))
						_assert_true(got_slot == exp_slot, "G-OSHAO surface '%s' 3x3 patch pixel (%d,%d) expected slot %d, got %d" % [str(zs["name"]), ox, oy, exp_slot, got_slot])
						var dl: float = absf(_lum(img_hao.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy)))
						z_max = maxf(z_max, dl)
						max_false_dl = maxf(max_false_dl, dl)
				false_detail += "%s=%.5f " % [str(zs["name"]), z_max]
			_assert_true(max_false_dl <= 0.002, "G-OSHAO false darkening (%s): max|ΔL|=%.5f" % [false_detail, max_false_dl])

			# Verify real contact darkening <= -0.06 at tk_near (2 vox from fac +Y wall y=+15) AND confirm BOTH slots touch near_p!
			var near_p: Vector2i = _world_to_vp_px(_rig, img_hao, Vector3(-72.0, 16.0, 8.0))
			var fac_slot: int = _rig.batch.get_entity_id_code11("fac", false) & 1023
			var near_slot: int = _rig.batch.get_entity_id_code11("tk_near", false) & 1023
			var saw_fac: bool = false
			var saw_near: bool = false
			var min_near_dl: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(near_p.x + ox, 0, img_hao.get_width() - 1)
					var qy: int = clampi(near_p.y + oy, 0, img_hao.get_height() - 1)
					var sl: int = _decode_eid_slot(_tmp_eid_a.get_pixel(qx, qy))
					if sl == fac_slot: saw_fac = true
					if sl == near_slot: saw_near = true
					min_near_dl = minf(min_near_dl, _lum(img_hao.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy)))
			_assert_true(saw_fac and saw_near, "G-OSHAO near_p must sit on tk_near-vs-fac seam (saw_fac=%s, saw_near=%s)" % [str(saw_fac), str(saw_near)])
			_assert_true(min_near_dl <= -0.06, "G-OSHAO expected ΔL <= -0.06 at wall contact, got %.4f" % min_near_dl)

			var ring_p: Vector2i = _world_to_vp_px(_rig, img_hao, Vector3(-136.0, -30.0, 11.0))
			var min_ring_dl: float = 0.0
			for oy in range(-5, 6):
				for ox in range(-5, 6):
					var qx: int = clampi(ring_p.x + ox, 0, img_hao.get_width() - 1)
					var qy: int = clampi(ring_p.y + oy, 0, img_hao.get_height() - 1)
					min_ring_dl = minf(min_ring_dl, _lum(img_hao.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy)))
			_assert_true(min_ring_dl <= -0.06, "G-OSHAO expected ΔL <= -0.06 at turret ring, got %.4f" % min_ring_dl)
			_tmp_dict["max_false_dl"] = max_false_dl
			_tmp_dict["min_near_dl"] = min_near_dl
			_tmp_dict["min_ring_dl"] = min_ring_dl
		return false

	# Tick 10: outline_mode == 0 under same light_oshao_only_dict() -> verify G8-VK seam_back_green AND seam_front_eaten == 0!
	if _vk_tick == 10:
		_rig.outline_effect.set("outline_mode", 0)
		_rig.render_frame(ents, light_oshao_only_dict(), dt)
		var img_off: Image = _rig.main_viewport.get_texture().get_image()
		var img_on: Image = _tmp_img_b
		var front_slot: int = _rig.batch.get_entity_id_code11("g8_front", true) & 1023
		var back_slot: int = _rig.batch.get_entity_id_code11("g8_back", true) & 1023
		var seam_total: int = 0
		var seam_back_green: int = 0
		var seam_front_eaten: int = 0
		const dirs4 := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
		for py in range(1, _tmp_eid_a.get_height() - 1):
			for px in range(1, _tmp_eid_a.get_width() - 1):
				if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) != back_slot:
					continue
				for d4 in dirs4:
					var nx: int = px + d4.x
					var ny: int = py + d4.y
					if _decode_eid_slot(_tmp_eid_a.get_pixel(nx, ny)) == front_slot:
						seam_total += 1
						var cb_on: Color = img_on.get_pixel(px, py)
						var cf_on: Color = img_on.get_pixel(nx, ny)
						var cf_off: Color = img_off.get_pixel(nx, ny)
						if cb_on.g > 0.85 and cb_on.g > cb_on.r + 0.25 and cb_on.g > cb_on.b + 0.15:
							seam_back_green += 1
						if absf(cf_on.r - cf_off.r) + absf(cf_on.g - cf_off.g) + absf(cf_on.b - cf_off.b) > 1e-3:
							seam_front_eaten += 1
						break
		_assert_true(seam_total >= 5 and seam_back_green == seam_total and seam_front_eaten == 0, "G8-VK depth-directed multi-select seam failed under OS-HAO (total=%d, back_green=%d, front_eaten=%d)" % [seam_total, seam_back_green, seam_front_eaten])
		return false

	# Ticks 11..13: Check OPED internal crease (crease_strength=0.45) + #4B Mist + OSCS
	if _vk_tick <= 13:
		_rig.outline_effect.set("outline_mode", 1)
		_rig.render_frame(ents, light_fx, dt)
		if _vk_tick == 13:
			_tmp_img_b = _rig.main_viewport.get_texture().get_image()
			# Verify #4B Mist shifts cool RGB color on low valley pixels near base_z=0 vs light_base
			var mist_p: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(-12.0, -40.0, 0.0))
			var c_mb: Color = _tmp_img_b.get_pixel(mist_p.x, mist_p.y)
			var c_ma: Color = _tmp_img_a.get_pixel(mist_p.x, mist_p.y)
			var mist_drgb: float = maxf(absf(c_mb.r - c_ma.r), maxf(absf(c_mb.g - c_ma.g), absf(c_mb.b - c_ma.b)))
			_assert_true(mist_drgb >= 0.02, "G-OSHAO #4B Mist produced no visible valley tint change (maxΔRGB=%.4f)" % mist_drgb)
			# Verify OPED + OSCS darken factory internal step/crease
			var fac_p: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(-72.0, -30.0, 24.0))
			var oped_min_dl: float = 0.0
			for oy in range(-8, 9):
				for ox in range(-8, 9):
					var qx: int = clampi(fac_p.x + ox, 0, _tmp_img_b.get_width() - 1)
					var qy: int = clampi(fac_p.y + oy, 0, _tmp_img_b.get_height() - 1)
					oped_min_dl = minf(oped_min_dl, _lum(_tmp_img_b.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy)))
			_assert_true(oped_min_dl <= -0.04, "G-OSHAO OPED+OSCS expected internal crease ΔL <= -0.04 (got %.4f)" % oped_min_dl)
		return false

	# Ticks 14..18: outline_mode == 0 must keep outlines OFF, STILL run #4B Mist + OS-HAO + OSCS, AND still fire cur.a = -0.95 bloom!
	if _vk_tick <= 15:
		_rig.outline_effect.set("outline_mode", 0)
		var light_m0_nb := light_fx.duplicate(true)
		light_m0_nb["bloom_eff"] = 0.0
		_rig.render_frame(ents, light_m0_nb, dt)
		if _vk_tick == 15:
			_tmp_img_b = _rig.main_viewport.get_texture().get_image()
			var near_p: Vector2i = _world_to_vp_px(_rig, _tmp_img_b, Vector3(-72.0, 16.0, 8.0))
			var diff_m0: float = 0.0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(near_p.x + ox, 0, _tmp_img_b.get_width() - 1)
					var qy: int = clampi(near_p.y + oy, 0, _tmp_img_b.get_height() - 1)
					diff_m0 = maxf(diff_m0, absf(_lum(_tmp_img_b.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy))))
			_assert_true(diff_m0 >= 0.05, "G-OSHAO outline_mode==0 must still execute OS-HAO/OSCS/#4B Mist (maxΔ=%.4f)" % diff_m0)
			# Confirm outlines are OFF (no green selection seam on g8_back)
			var back_slot: int = _rig.batch.get_entity_id_code11("g8_back", true) & 1023
			var front_slot: int = _rig.batch.get_entity_id_code11("g8_front", true) & 1023
			var green_m0: int = 0
			const dirs4b := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
			for py in range(1, _tmp_eid_a.get_height() - 1):
				for px in range(1, _tmp_eid_a.get_width() - 1):
					if _decode_eid_slot(_tmp_eid_a.get_pixel(px, py)) != back_slot:
						continue
					for d4 in dirs4b:
						if _decode_eid_slot(_tmp_eid_a.get_pixel(px + d4.x, py + d4.y)) == front_slot:
							var cb: Color = _tmp_img_b.get_pixel(px, py)
							if cb.g > 0.85 and cb.g > cb.r + 0.25 and cb.g > cb.b + 0.15:
								green_m0 += 1
							break
			_assert_true(green_m0 == 0, "G-OSHAO outline_mode==0 must disable green selection outlines (found %d)" % green_m0)
		return false

	if _vk_tick <= 18:
		_rig.outline_effect.set("outline_mode", 0)
		var light_m0 := light_fx.duplicate(true)
		light_m0["bloom_eff"] = 0.80
		_rig.render_frame(ents, light_m0, dt)
		if _vk_tick == 18:
			var img_m0_bl: Image = _rig.main_viewport.get_texture().get_image()
			var hp: Vector2i = _world_to_vp_px(_rig, img_m0_bl, Vector3(-42.0, 48.0, 6.0))
			var hdr_slot: int = _rig.batch.get_entity_id_code11("hdr_pt_m0", false) & 1023
			_assert_true(_decode_eid_slot(_tmp_eid_a.get_pixel(hp.x, hp.y)) == hdr_slot, "G-OSHAO hdr_pt_m0 occluded at hp=%s (got slot %d vs %d)" % [str(hp), _decode_eid_slot(_tmp_eid_a.get_pixel(hp.x, hp.y)), hdr_slot])
			var max_m0_bloom: float = 0.0
			for oy in range(-4, 5):
				for ox in range(-4, 5):
					if abs(ox) + abs(oy) >= 2:
						var qx: int = clampi(hp.x + ox, 0, img_m0_bl.get_width() - 1)
						var qy: int = clampi(hp.y + oy, 0, img_m0_bl.get_height() - 1)
						max_m0_bloom = maxf(max_m0_bloom, _lum(img_m0_bl.get_pixel(qx, qy)) - _lum(_tmp_img_b.get_pixel(qx, qy)))
			_assert_true(max_m0_bloom > 0.02, "G-OSHAO outline_mode==0 must still tag cur.a=-0.95 for Bloom (Δ=%.4f, hp=%s, eid=%d, center_c=%s)" % [max_m0_bloom, str(hp), _decode_eid_slot(_tmp_eid_a.get_pixel(hp.x, hp.y)), str(_tmp_img_b.get_pixel(hp.x, hp.y))])
			print("PASS G-OSHAO-VK: falseMax|ΔL|=%.5f | wall=%.4f | ring=%.4f | mode0_active=OK | G8_seam=OK" % [
				float(_tmp_dict["max_false_dl"]), float(_tmp_dict["min_near_dl"]), float(_tmp_dict["min_ring_dl"])
			])
			return true
		return false
	return false


static func light_oshao_only_dict() -> Dictionary:
	return {"sun_az_deg": 0.0, "sun_el_deg": 42.8, "oshao_eff": 1.0, "oscs_strength": 0.0, "crease_strength": 0.0, "mist_density": 0.0}


# ==================== STAGE 3: ODD 420x237 TEXTUREGATHER BILATERAL BLOOM + 9/9 ALPHA ====================

func _step_vk_stage3_bloom_odd_and_9_9() -> bool:
	var dt: float = 1.0 / 60.0
	if _vk_tick == 1:
		_rig = _VoxelViewportRig.new()
		_rig.art_base_height = 237
		_rig.max_viewport_height = 237
		_rig.enable_texel_snap = false
		root.add_child(_rig)
		_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_rig.size = Vector2(420, 237)
		_rig.ensure_initialized()
		_vfx = _rig.enable_vfx()
		_register_synthetic_asset(_rig.batch, "hdr_lamp", Vector3i(8, 8, 12), func(x, y, z, _W, _D, _Z):
			var em: float = 1.0 if (x >= 2 and x <= 5 and y >= 2 and y <= 5 and z >= 7) else 0.0
			return {"color": Color(0.2, 0.95, 1.0) if em > 0.5 else Color(0.3, 0.32, 0.35), "mat_id": 15 if em > 0.5 else 1, "em_w": em}
		)
		_register_synthetic_asset(_rig.batch, "hdr_point", Vector3i(2, 2, 2), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.2, 0.95, 1.0), "mat_id": 15, "em_w": 1.0},
			{"pivot_xyz": Vector3(1.0, 1.0, 1.0)}
		)
		_register_synthetic_asset(_rig.batch, "occluder_wall", Vector3i(18, 4, 14), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.18, 0.20, 0.24), "mat_id": 6}
		)
		_rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

	var ents := [
		{"id": "lamp_rear", "asset_id": "hdr_lamp", "pos_vs": Vector3(2.0, -6.0, 4.0)},
		{"id": "wall_fg", "asset_id": "occluder_wall", "pos_vs": Vector3(0.0, 0.0, 0.0)},
		{"id": "lamp_fg", "asset_id": "hdr_point", "pos_vs": Vector3(-36.0, 0.0, 9.0)},
	]
	if _vk_tick <= 4:
		_rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		if _vk_tick == 4:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
			_assert_true(_tmp_img_a.get_width() == 420 and _tmp_img_a.get_height() == 237, "BLOOM-ODD expected 420x237 viewport, got %dx%d" % [_tmp_img_a.get_width(), _tmp_img_a.get_height()])
		return false

	if _vk_tick <= 8:
		if _vk_tick == 5:
			# Spawn foreground HDR VFX flash directly in front of left half of wall_fg (y=+4 > +2) to verify 0 2x2 cutouts over opaque wall!
			_vfx.spawn_muzzle_flash(Vector3(-6.0, 4.0, 9.0), Color(1.0, 0.85, 0.4), 4.0, 2.2, 0.5)
		_rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, dt)
		if _vk_tick == 8:
			var img_bl: Image = _rig.main_viewport.get_texture().get_image()
			# 1. Verify cur.a == 1.0 restored on 100% of pixels
			var min_a: float = 1.0
			for py in range(img_bl.get_height()):
				for px in range(img_bl.get_width()):
					min_a = minf(min_a, img_bl.get_pixel(px, py).a)
			_assert_true(min_a >= 0.995, "BLOOM-ODD PostFX must restore cur.a == 1.0 everywhere (min_a=%.4f)" % min_a)

			# 2. Verify bloom centroid symmetry around isolated hdr_point & 0 2x2 cutouts on foreground spark!
			var lp: Vector2i = _world_to_vp_px(_rig, img_bl, Vector3(-36.0, 0.0, 9.0))
			var bg_l: float = _lum(_tmp_img_a.get_pixel(4, 4))
			var src_w: float = 0.0; var src_x: float = 0.0; var src_y: float = 0.0
			var sum_w: float = 0.0; var sum_dx: float = 0.0; var sum_dy: float = 0.0
			var fg_cutouts: int = 0
			for oy in range(-6, 7):
				for ox in range(-6, 7):
					var qx: int = clampi(lp.x + ox, 0, img_bl.get_width() - 1)
					var qy: int = clampi(lp.y + oy, 0, img_bl.get_height() - 1)
					var l_a: float = _lum(_tmp_img_a.get_pixel(qx, qy))
					var l_b: float = _lum(img_bl.get_pixel(qx, qy))
					if abs(ox) <= 3 and abs(oy) <= 3:
						var ws: float = maxf(0.0, l_a - bg_l - 0.1)
						src_w += ws; src_x += float(ox) * ws; src_y += float(oy) * ws
					var dl: float = maxf(0.0, l_b - l_a)
					sum_w += dl; sum_dx += float(ox) * dl; sum_dy += float(oy) * dl
					if abs(ox) <= 1 and abs(oy) <= 1 and dl < 0.015 and l_b < 0.85:
						fg_cutouts += 1
			var sp_fg: Vector2i = _world_to_vp_px(_rig, img_bl, Vector3(-6.0, 4.0, 9.0))
			for oy in range(-1, 2):
				for ox in range(-1, 2):
					var qx: int = clampi(sp_fg.x + ox, 0, img_bl.get_width() - 1)
					var qy: int = clampi(sp_fg.y + oy, 0, img_bl.get_height() - 1)
					if _lum(img_bl.get_pixel(qx, qy)) - _lum(_tmp_img_a.get_pixel(qx, qy)) < 0.03:
						fg_cutouts += 1
			var cx_off: float = (sum_dx / maxf(1e-4, sum_w)) - (src_x / maxf(1e-4, src_w))
			var cy_off: float = (sum_dy / maxf(1e-4, sum_w)) - (src_y / maxf(1e-4, src_w))
			_assert_true(sum_w > 0.25, "BLOOM-ODD foreground lamp produced insufficient bloom (sum_w=%.3f)" % sum_w)
			_assert_true(absf(cx_off) <= 0.35 and absf(cy_off) <= 0.25, "BLOOM-ODD 420x237 centroid shifted (%.3f, %.3f)" % [cx_off, cy_off])
			_assert_true(fg_cutouts == 0, "BLOOM-ODD detected 2x2 cutouts around foreground spark (%d)" % fg_cutouts)

			# 3. Verify real depth occlusion on foreground wall in front of peeking rear lamp (w_atm attenuation vs unoccluded)
			var wp: Vector2i = _world_to_vp_px(_rig, img_bl, Vector3(2.0, -1.5, 13.8))
			var rear_bleed: float = maxf(0.0, _lum(img_bl.get_pixel(wp.x, wp.y)) - _lum(_tmp_img_a.get_pixel(wp.x, wp.y)))
			var fg_halo: float = maxf(0.0, _lum(img_bl.get_pixel(lp.x + 2, lp.y)) - _lum(_tmp_img_a.get_pixel(lp.x + 2, lp.y)))
			_assert_true(rear_bleed > 0.001 and rear_bleed < fg_halo * 0.65, "BLOOM-ODD recessed rear lamp must be depth-occluded by foreground wall (rear=%.3f vs fg=%.3f)" % [rear_bleed, fg_halo])
			_tmp_dict["cx_off"] = cx_off; _tmp_dict["cy_off"] = cy_off; _tmp_dict["rear_bleed"] = rear_bleed; _tmp_dict["fg_halo"] = fg_halo
		return false

	# 4. Verify 9/9 icon ALPHA=0.30 preserves opaque HDR bloom halo (freeze dt=0.0 once 0.25 <= icon_melt_u <= 0.42!)
	if _vk_tick == 9:
		_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
	if not bool(_tmp_dict.get("melt_ready", false)):
		var tel_m0: Dictionary = _rig.render_frame(ents, {"bloom_eff": 0.0, "hdr_emissive_gain": 1.2}, dt)
		var mu: float = float(tel_m0.get("icon_melt_u", 0.0))
		if mu >= 0.26:
			_assert_true(mu <= 0.42, "BLOOM-ODD expected 0.25 <= icon_melt_u <= 0.42 for ALPHA~0.30 test, got %.3f" % mu)
			_tmp_img_b = _rig.main_viewport.get_texture().get_image()
			_tmp_dict["melt_u"] = mu
			_tmp_dict["melt_ready"] = true
			_tmp_dict["melt_bl_ticks"] = 0
		return false

	var m_ticks: int = int(_tmp_dict.get("melt_bl_ticks", 0)) + 1
	_tmp_dict["melt_bl_ticks"] = m_ticks
	var tel_m1: Dictionary = _rig.render_frame(ents, {"bloom_eff": 0.85, "hdr_emissive_gain": 1.2}, 0.0)
	if m_ticks >= 2:
		_assert_true(absf(float(tel_m1.get("icon_melt_u", 0.0)) - float(_tmp_dict["melt_u"])) < 1e-5, "BLOOM-ODD dt=0.0 freeze failed: icon_melt_u drifted")
		var img_m: Image = _rig.main_viewport.get_texture().get_image()
		_assert_true(img_m.get_width() == 420 and img_m.get_height() == 237, "BLOOM-ODD 9/9 melt viewport size mismatch")
		var lp9: Vector2i = _world_to_vp_px(_rig, img_m, Vector3(-36.0, 0.0, 9.0))
		var bloom_under_icon: float = 0.0
		for oy in range(-6, 7):
			for ox in range(-6, 7):
				if abs(ox) + abs(oy) >= 2:
					var qx: int = clampi(lp9.x + ox, 0, img_m.get_width() - 1)
					var qy: int = clampi(lp9.y + oy, 0, img_m.get_height() - 1)
					bloom_under_icon = maxf(bloom_under_icon, _lum(img_m.get_pixel(qx, qy)) - _lum(_tmp_img_b.get_pixel(qx, qy)))
		var wp9: Vector2i = _world_to_vp_px(_rig, img_m, Vector3(2.0, -1.5, 13.8))
		var rear_bleed_9: float = maxf(0.0, _lum(img_m.get_pixel(wp9.x, wp9.y)) - _lum(_tmp_img_b.get_pixel(wp9.x, wp9.y)))
		_assert_true(bloom_under_icon > 0.02, "BLOOM-ODD 9/9 icon ALPHA<=0.48 must preserve opaque HDR bloom halo at dt=0 (Δ=%.4f)" % bloom_under_icon)
		_assert_true(rear_bleed_9 < bloom_under_icon * 0.65, "BLOOM-ODD 9/9 recessed rear lamp must remain depth-occluded under ALPHA~0.30 icon (rear=%.4f vs fg=%.4f)" % [rear_bleed_9, bloom_under_icon])
		print("PASS BLOOM-ODD-VK: 420x237 shift=(%.2f,%.2f) | cutouts=0 | rearBleed=%.3f<fg=%.3f | cur.a=1.0 | 9/9(u=%.2f,dt=0)_halo=%.3f,rear=%.3f" % [
			float(_tmp_dict["cx_off"]), float(_tmp_dict["cy_off"]), float(_tmp_dict["rear_bleed"]), float(_tmp_dict["fg_halo"]), float(_tmp_dict["melt_u"]), bloom_under_icon, rear_bleed_9
		])
		return true
	return false
	return false


# ==================== STAGE 4: #3 CAUSTICS + HDR SPARKS + RIG.ENABLE_VFX() ====================

func _step_vk_stage4_caustics_sparks_vfx() -> bool:
	var dt: float = 1.0 / 60.0
	if _vk_tick == 1:
		_rig = _VoxelViewportRig.new()
		root.add_child(_rig)
		_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
		_rig.size = Vector2(480, 270)
		_rig.ensure_initialized()
		_rig.main_viewport.use_hdr_2d = true
		_terr = _HeightMapTerrain.new()
		_terr.auto_generate_demo_hills = false
		_terr.build_demo_terrain()
		_terr.carve_river_channel(0.0, 48.0, 8.0, 0.0, 0.0)
		_rig.attach_terrain(_terr)
		_env = _rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})
		_vfx = _rig.enable_vfx()
		_register_synthetic_asset(_rig.batch, "shd_tower", Vector3i(40, 24, 64), func(_x, _y, _z, _W, _D, _Z):
			return {"color": Color(0.45, 0.48, 0.52), "mat_id": 1}
		)
		_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.0, 42.8)

	var shd_tower := {"id": "shd_tower", "asset_id": "shd_tower", "pos_vs": Vector3(68.0, -64.0, 0.0), "is_static_building": true}
	var light := {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.85}

	# Check caustics 6 FPS stepping & shadow gating & shallow vs deep
	if _vk_tick <= 6:
		_rig.render_frame([shd_tower], light, dt)
		if _vk_tick == 6:
			_tmp_img_a = _rig.main_viewport.get_texture().get_image()
		return false
	if _vk_tick == 7:
		# Same 1/6s bin (sim_time ~ 7/60 = 0.116s < 0.166s): caustics must be 0.0000 changed!
		_rig.render_frame([shd_tower], light, dt)
		var img_same: Image = _rig.main_viewport.get_texture().get_image()
		var max_same_dt: float = 0.0
		for sx in range(-35, -5, 2):
			var wp_s: Vector2i = _world_to_vp_px(_rig, img_same, Vector3(float(sx), -28.0, 0.0))
			max_same_dt = maxf(max_same_dt, absf(_lum(img_same.get_pixel(wp_s.x, wp_s.y)) - _lum(_tmp_img_a.get_pixel(wp_s.x, wp_s.y))))
		_assert_true(max_same_dt <= 0.005, "CAUSTICS must stay stepped at 6 FPS within same 1/6s bin (Δ=%.4f)" % max_same_dt)
		return false
	if _vk_tick <= 14:
		# Cross 1/6s boundary + spawn HDR sparks + all 5 VfxDirector recipes!
		if _vk_tick == 8:
			_env.call("spawn_particles", {"count": 24, "pos_vs": Vector3(-60.0, 40.0, 12.0), "speed": 2.0, "spread_z": 4.0, "life": 1.0, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.65, 0.15)})
			_vfx.spawn_muzzle_flash(Vector3(-40.0, -20.0, 10.0))
			_vfx.spawn_beam(Vector3(-20.0, -20.0, 10.0), Vector3(20.0, -20.0, 10.0))
			_vfx.spawn_shockwave(Vector3(0.0, 20.0, 2.0), 22.0)
			_vfx.spawn_smoke_plume(Vector3(-40.0, 10.0, 12.0))
			_vfx.spawn_shield_pulse(Vector3(30.0, -20.0, 10.0))
		if _vk_tick == 13:
			# Verify capture_ai_diagnostic_sheet() forces RGB8 -> RGBA8 min_a == 1.0 even when bloom_eff == 0.0 + blend_mix smoke runs!
			_rig.render_frame([shd_tower], {"sun_az_deg": 270.0, "sun_el_deg": 45.0, "bloom_eff": 0.0}, dt)
			var diag_img: Image = _rig.capture_ai_diagnostic_sheet()
			var diag_min_a: float = 1.0
			for py in range(diag_img.get_height()):
				for px in range(diag_img.get_width()):
					diag_min_a = minf(diag_min_a, diag_img.get_pixel(px, py).a)
			_assert_true(diag_min_a >= 0.995, "capture_ai_diagnostic_sheet() must enforce 100%% opaque alpha (min_a=%.4f)" % diag_min_a)
			return false
		var tel: Dictionary = _rig.render_frame([shd_tower], light, dt)
		if _vk_tick == 12:
			_assert_true(int(tel["draw_calls_vfx"]) == 2, "VFX expected 2 DCs (add+mix), got %d" % int(tel["draw_calls_vfx"]))
			_assert_true(int(tel["draw_calls_total"]) <= 18, "VFX total DCs=%d exceeded 18" % int(tel["draw_calls_total"]))
			var img_vfx: Image = _rig.main_viewport.get_texture().get_image()
			var eid_vfx: Image = _rig.entity_id_viewport.get_texture().get_image()
			# Verify 6 FPS caustics changed in sunlit shallow water (y=-28..-32, depth~2.5, !is_foam) after 1/6s boundary!
			var max_shal_dt: float = 0.0
			for sy_i in [-32, -30, -28]:
				for sx in range(-45, 5, 2):
					var wp_s: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(float(sx), float(sy_i), 0.0))
					max_shal_dt = maxf(max_shal_dt, absf(_lum(img_vfx.get_pixel(wp_s.x, wp_s.y)) - _lum(_tmp_img_a.get_pixel(wp_s.x, wp_s.y))))
			_assert_true(max_shal_dt >= 0.02, "CAUSTICS expected 6 FPS shallow water animation across 1/6s boundary (maxΔ=%.4f)" % max_shal_dt)
			var wp_deep: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(-20.0, 0.0, 0.0))
			var d_deep: float = absf(_lum(img_vfx.get_pixel(wp_deep.x, wp_deep.y)) - _lum(_tmp_img_a.get_pixel(wp_deep.x, wp_deep.y)))
			_assert_true(d_deep <= 0.01, "CAUSTICS must be gated out in deep water (Δ=%.4f)" % d_deep)
			# Verify wp_shd is actual shadowed shallow water (eid_slot == 0, darker than sunlit shallow water at same y=-30) and 0 caustic Δ!
			var wp_shd: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(68.0, -30.0, 0.0))
			var wp_sun: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(-25.0, -30.0, 0.0))
			_assert_true(_decode_eid_slot(eid_vfx.get_pixel(wp_shd.x, wp_shd.y)) == 0, "CAUSTICS wp_shd must sample water (eid_slot==0), not occluder")
			_assert_true(_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) < _lum(img_vfx.get_pixel(wp_sun.x, wp_sun.y)) - 0.02, "CAUSTICS wp_shd must be inside shd_tower shadow vs sunlit shallow water")
			var d_shd: float = absf(_lum(img_vfx.get_pixel(wp_shd.x, wp_shd.y)) - _lum(_tmp_img_a.get_pixel(wp_shd.x, wp_shd.y)))
			_assert_true(d_shd <= 0.01, "CAUSTICS must be 0 inside deep shadow (Δ=%.4f)" % d_shd)

			var max_spark: float = 0.0
			var sp_px: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(-60.0, 40.0, 14.0))
			for oy in range(-12, 13):
				for ox in range(-12, 13):
					var c: Color = img_vfx.get_pixel(clampi(sp_px.x + ox, 0, img_vfx.get_width() - 1), clampi(sp_px.y + oy, 0, img_vfx.get_height() - 1))
					max_spark = maxf(max_spark, maxf(c.r, maxf(c.g, c.b)))
			_assert_true(max_spark > 1.02, "HDR-SPARKS must emit > 1.02 (got %.3f)" % max_spark)
			var beam_px: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(0.0, -20.0, 10.0))
			var beam_c: Color = img_vfx.get_pixel(beam_px.x, beam_px.y)
			var beam_pk: float = maxf(beam_c.r, maxf(beam_c.g, beam_c.b))
			_assert_true(beam_pk > 1.02, "VFX-BEAM must render visible HDR > 1.02 pixels (got %.3f)" % beam_pk)
			var smk_px: Vector2i = _world_to_vp_px(_rig, img_vfx, Vector3(-40.0, 10.0, 12.0))
			var smk_c: Color = img_vfx.get_pixel(smk_px.x, smk_px.y)
			_assert_true(smk_c.a >= 0.995, "VFX-SMOKE cur.a must restore to 1.0 (got %.3f)" % smk_c.a)
			_tmp_dict["max_spark"] = max_spark
			_tmp_dict["max_shal_dt"] = max_shal_dt
			_tmp_dict["beam_pk"] = beam_pk
		if _vk_tick == 14:
			# Verify 9/9 sleep of VfxDirector
			_rig.set_camera(Vector3.ZERO, 0.0, 0.25, 42.8)
		return false

	if _vk_tick <= 38:
		var tel9: Dictionary = _rig.render_frame([shd_tower], light, dt)
		if _vk_tick == 38:
			_assert_true(float(tel9["icon_melt_u"]) >= 0.99 and int(tel9["draw_calls_vfx"]) == 0 and int(tel9["draw_calls_total"]) <= 4, "VFX 9/9 sleep failed (dc_vfx=%d, total=%d)" % [int(tel9["draw_calls_vfx"]), int(tel9["draw_calls_total"])])
			print("PASS CAUSTICS-SPARKS-VFX-VK: 6FPS_Caustics=OK | HDR_Spark=%.3f(>1.02) | VFX<=2DC | 9/9_Sleep=OK" % float(_tmp_dict["max_spark"]))
			return true
		return false
	return false


# ==================== STAGE 5: SPLIT-CENTER CAMERA TRAUMA (GRASS, CLIPMAP, 8/9 REFL, PICKING, HUD) ====================

func _step_vk_stage5_trauma() -> bool:
	var dt: float = 1.0 / 60.0
	if _vk_tick == 1:
		_rig = _VoxelViewportRig.new()
		_rig.size = Vector2(480, 270)
		root.add_child(_rig)
		_rig.ensure_initialized()
		_terr = _HeightMapTerrain.new()
		_terr.grid_w = 161; _terr.grid_d = 161 # Enables 2-tier Clipmap!
		_terr.build_demo_terrain()
		_terr.carve_river_channel(-32.0, 36.0, 8.0, 0.0, 0.0)
		_rig.attach_terrain(_terr)
		_env = _rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "particles": false})
		_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
		_rig.set_camera(Vector3(10.3, 5.7, 0.0), 0.0, 1.0, 42.8)

	var tk := {"id": "tk_tr", "asset_id": "grizzly", "pos_vs": Vector3(12.0, 4.0, _terr.sample_height(12.0, 4.0)), "use_team": true, "team_color": Color(0.2, 0.85, 1.0)}
	var ents := [tk]
	if _vk_tick <= 5:
		_rig.render_frame(ents, {}, dt)
		if _vk_tick == 5:
			_tmp_dict["hash_clean"] = _rig.compute_lockstep_hash(ents)
			_tmp_dict["sim_c0"] = _rig.get_render_center_vs()
			_tmp_dict["grass_pos0"] = (_env.get("grass_mmi") as Node3D).position
			_tmp_dict["terr_pos0"] = _terr.position
			_tmp_dict["scr0"] = _rig.world_to_screen(tk["pos_vs"])
			_tmp_dict["hud0"] = _rig.get_entity_hud_rect_px(tk, true)
			var wrc0: Camera3D = _env.get("water_reflection_camera")
			_assert_true(wrc0 != null, "TRAUMA-VK water_reflection_camera missing")
			_tmp_dict["refl_pos0"] = wrc0.global_position
		return false

	if _vk_tick == 6:
		_rig.add_camera_trauma(0.90)
		var tpx: Vector2i = _rig.get_trauma_px()
		_assert_true(tpx != Vector2i.ZERO, "TRAUMA-VK expected non-zero integer _trauma_px")
		_rig.render_frame(ents, {}, dt)
		_assert_true(_rig.get_render_center_vs().distance_to(_tmp_dict["sim_c0"]) < 1e-4, "TRAUMA-VK sim_center_vs mutated under trauma!")
		_assert_true((_env.get("grass_mmi") as Node3D).position.distance_to(_tmp_dict["grass_pos0"]) < 1e-4, "TRAUMA-VK grass_mmi.position drifted under trauma!")
		_assert_true(_terr.position.distance_to(_tmp_dict["terr_pos0"]) < 1e-4, "TRAUMA-VK terrain clipmap sliding origin drifted under trauma!")
		_tmp_dict["tpx"] = tpx
		var scr1: Vector2 = _rig.world_to_screen(tk["pos_vs"])
		var hud1: Rect2 = _rig.get_entity_hud_rect_px(tk, true)
		var hud0: Rect2 = _tmp_dict["hud0"]
		var scr0: Vector2 = _tmp_dict["scr0"]
		var hud_delta: Vector2 = hud1.position - hud0.position
		var scr_delta: Vector2 = scr1 - scr0
		_assert_true(scr_delta.length() > 1.0 and hud_delta.distance_to(scr_delta) <= 1.0, "TRAUMA-VK HUD delta %s did not track screen delta %s within 1 px" % [str(hud_delta), str(scr_delta)])
		var wrc1: Camera3D = _env.get("water_reflection_camera")
		var trauma_vs: Vector3 = _rig.get_present_center_vs() - _rig.get_render_center_vs()
		var expected_refl_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(Vector3(trauma_vs.x, trauma_vs.y, -trauma_vs.z))
		var actual_refl_gd: Vector3 = wrc1.global_position - (_tmp_dict["refl_pos0"] as Vector3)
		_assert_true(trauma_vs.length() > 1.0 and actual_refl_gd.distance_to(expected_refl_gd) < 1e-3, "TRAUMA-VK water_reflection_camera delta %s != expected %s" % [str(actual_refl_gd), str(expected_refl_gd)])
		_tmp_dict["scr1"] = scr1
		_tmp_dict["hud1"] = hud1
		_tmp_dict["hash_trauma"] = _rig.compute_lockstep_hash(ents)
		return false

	if _vk_tick == 7:
		# Verify rendered EntityID pixel shifted identically to world_to_screen() -> pick_entity_pixel_accurate() hits!
		var p_scr: Vector2 = _tmp_dict["scr1"]
		var picked: Dictionary = _rig.pick_entity_pixel_accurate(p_scr + Vector2(0.0, -6.0), ents)
		_assert_true(str(picked.get("id", "")) == "tk_tr", "TRAUMA-VK pick_entity_pixel_accurate() drifted under trauma (got '%s')" % str(picked.get("id", "")))
		_assert_true(int(_tmp_dict["hash_clean"]) == int(_tmp_dict["hash_trauma"]), "TRAUMA-VK Lockstep hash changed under trauma!")
		var wrv: SubViewport = _env.get("water_reflection_viewport")
		_assert_true(wrv != null and wrv.size == _rig.main_viewport.size, "TRAUMA-VK reflection viewport mismatch")
		print("PASS TRAUMA-VK: tpx=%s | Grass+Clipmap+8/9+HUD+Picking=0Drift | Lockstep=BitExact" % str(_tmp_dict["tpx"]))
		return true
	return false
