@tool
extends RefCounted

## VoxelStack Studio v1.7.0 — Gate G36 (aliases G36-V170, G36-TACTILE) Verification
## Non-vacuous Headless + Live Vulkan verification for Classic Tactile Mastery:
##   C1: PixelPresenter2D (4 modes, exact round-trip < 1e-4 px, template_2d lifecycle)
##   C2: u_searchlights[4], FoW-safe u_tactical_waves[4], vpl_light_steps, vst2d/1 parity
##   C3: SubterraneanBurrow2D, JumpjetBody2D, LocomotionOverrideStack2D, clip_z_offset, 20/60/144 Hz
##   C4: RtsSyncForensics.gd (7-subsystem hex-safe desync forensics, ring wraparound, liveness)

const _PresenterShaderPath := "res://pixel_presenter_2d.gdshader"
const _TerrainScript := preload("res://VoxelTerrainCanvas2D.gd")
const _StackScript := preload("res://SpriteStack2D.gd")
const _BatchScript := preload("res://SpriteStackBatch2D.gd")
const _MotionLib := preload("res://SpriteStackMotion2D.gd")
const _VfxLib := preload("res://SpriteStackVfx2D.gd")
const _CamRigScript := preload("res://template_2d/Game2DCameraRig.gd")
const _Forensics := preload("res://vertical_slice/RtsSyncForensics.gd")
const _PathBTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _Journal := preload("res://rts_template/RtsCommandJournal.gd")
const _GatesG21 := preload("res://vertical_slice/tests/verify_g21_rts.gd")

const CONFORMANCE_PATH := "res://vertical_slice/conformance_v170.json"
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const USER_TEMP_REL := "user://_test_g36_v170"
const QUICKSAVE_REL := "user://_test_g36_v170/qs.vst2d.json"

const EXPECTED_LOCKSTEP_HASH: int = 3592460399058673855
const EXPECTED_LOCKSTEP_HEX := "31dafbb3038ce0bf"
const EXPECTED_VRAM_BASE: int = 249418
const MAX_VRAM_BUDGET: int = 262144
const EXPECTED_BOOT_UNITS: int = 5
const COORD_INV_MAX_ERR: float = 0.0001

const VP_W: int = 320
const VP_H: int = 180

# Live Vulkan state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _user_temp_abs: String = ""

var _vk_pres_vp: SubViewport = null
var _vk_pres_rect: TextureRect = null
var _vk_pres_mat: ShaderMaterial = null
var _vk_pres_src_tex: ImageTexture = null

var _vk_scene_vp: SubViewport = null
var _vk_terrain: Node2D = null
var _vk_cam: Camera2D = null
var _vk_batch: Node2D = null
var _vk_tank: Node2D = null
var _vk_swarm_key: String = "g36_swarm_tank"

var _vk_clip_vp: SubViewport = null
var _vk_clip_tank: Node2D = null
var _vk_clip_cam: Camera2D = null

var _vk_pres_ref_img: Image = null
var _vk_pres_near_img: Image = null
var _vk_pres_sb_img: Image = null
var _vk_pres_int_img: Image = null
var _vk_pres_int_down_img: Image = null
var _vk_pres_crt_img: Image = null

var _vk_neutral_img: Image = null
var _vk_neutral_reset_img: Image = null
var _vk_dusk_unlit_img: Image = null
var _vk_dusk_sl_img: Image = null
var _vk_fow_base_img: Image = null
var _vk_fow_wave_img: Image = null
var _vk_vpl0_img: Image = null
var _vk_vpl8_img: Image = null
var _vk_vpl0_pal_img: Image = null
var _vk_vpl0_pal_chk_img: Image = null
var _vk_live_a_img: Image = null
var _vk_live_b_img: Image = null

var _vk_clip_empty_img: Image = null
var _vk_clip_0_img: Image = null
var _vk_clip_0_chk_img: Image = null
var _vk_clip_12_img: Image = null
var _vk_clip_128_img: Image = null

var _vk_jj_ground_img: Image = null
var _vk_jj_lift_img: Image = null

var _conf_min_luma_u8: float = 4.0
var _conf_min_changed_ratio: float = 0.002

# Handover metrics
var _g36_cpu_ok: bool = false
var _g36_cpu_checks: int = 0
var _g36_cpu_orphans_delta: int = -1
var _g36_vk_ok: bool = false
var _g36_vk_checks: int = 0
var _g36_vk_vram: int = -1
var _g36_vk_dc: int = -1
var _g36_vk_neutral_ssim: float = 0.0
var _g36_vk_sl_diff_px: int = 0
var _g36_vk_wave_vis_px: int = 0
var _g36_vk_wave_shroud_leak: int = -1
var _g36_vk_wave_explored_leak: int = -1
var _g36_vk_vpl_diff_px: int = 0
var _g36_vk_clip12_diff_px: int = 0
var _g36_vk_clip128_vis_px: int = -1
var _g36_vk_jj_lift_diff_px: int = 0
var _g36_vk_liveness_ratio: float = 0.0
var _g36_vk_orphans_delta: int = -1
var _g36_lockstep_hash: int = 0


static func _ensure_temp_dir() -> String:
	var abs_dir: String = ProjectSettings.globalize_path(USER_TEMP_REL)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	return abs_dir


static func _rm_dir_recursive(abs_dir: String) -> void:
	if abs_dir.is_empty() or not DirAccess.dir_exists_absolute(abs_dir):
		return
	var da := DirAccess.open(abs_dir)
	if da == null:
		return
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if fn != "." and fn != "..":
			var p: String = abs_dir.path_join(fn)
			if da.current_is_dir():
				_rm_dir_recursive(p)
			else:
				DirAccess.remove_absolute(p)
		fn = da.get_next()
	da.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


static func _free_sync(node: Node) -> void:
	if node == null or not is_instance_valid(node):
		return
	var p: Node = node.get_parent()
	if p != null:
		p.remove_child(node)
	node.free()


static func _load_json_dict(path: String) -> Dictionary:
	var fa := FileAccess.open(path, FileAccess.READ)
	if fa == null:
		return {}
	var txt: String = fa.get_as_text()
	fa.close()
	var jp := JSON.new()
	if jp.parse(txt) != OK:
		return {}
	return (jp.data as Dictionary) if jp.data is Dictionary else {}


static func _build_flat_map(gw: int = 129, gh: int = 129, cs: float = 4.0, slope_x: float = 0.0) -> Dictionary:
	var n: int = gw * gh
	var hb := PackedByteArray()
	hb.resize(n * 4)
	for gy in range(gh):
		for gx in range(gw):
			var h_vox: float = 8.0 + float(gx - gw / 2) * cs * slope_x
			hb.encode_s32((gy * gw + gx) * 4, int(round(h_vox * 1024.0)))
	var s_sz: int = 128
	var sb := PackedByteArray()
	sb.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		sb[i * 4 + 0] = 255
		sb[i * 4 + 1] = 0
		sb[i * 4 + 2] = 0
		sb[i * 4 + 3] = 0
	return {
		"schema": "vsmap/1",
		"name": "g36_flat_slope",
		"biome": "valley",
		"grid_w": gw,
		"grid_d": gh,
		"cell_size_q10": int(round(cs * 1024.0)),
		"water_level_q10": -1024000,
		"heights_q10_bytes": hb.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(hb.compress(FileAccess.COMPRESSION_DEFLATE)),
		"splat_size": s_sz,
		"splat_rgba8_bytes": sb.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(sb.compress(FileAccess.COMPRESSION_DEFLATE)),
	}


static func _make_presenter_test_image() -> Image:
	var img := Image.create(64, 36, false, Image.FORMAT_RGBA8)
	var palette: Array[Color] = [
		Color(0.95, 0.25, 0.20, 1.0),
		Color(0.18, 0.85, 0.35, 1.0),
		Color(0.20, 0.50, 0.96, 1.0),
		Color(0.96, 0.86, 0.22, 1.0),
	]
	for y in range(36):
		for x in range(64):
			var c_idx: int = ((x / 8) + (y / 6)) % 4
			img.set_pixel(x, y, palette[c_idx])
	return img


static func _luma_01(c: Color) -> float:
	return 0.299 * c.r + 0.587 * c.g + 0.114 * c.b


static func _count_diff_pixels(a: Image, b: Image, rect: Rect2i = Rect2i(), thresh: float = 0.02) -> int:
	if a == null or b == null or a.get_size() != b.get_size():
		return -1
	var w: int = a.get_width()
	var h: int = a.get_height()
	var x0: int = 0
	var y0: int = 0
	var x1: int = w
	var y1: int = h
	if rect.size.x > 0 and rect.size.y > 0:
		x0 = clampi(rect.position.x, 0, w)
		y0 = clampi(rect.position.y, 0, h)
		x1 = clampi(rect.position.x + rect.size.x, 0, w)
		y1 = clampi(rect.position.y + rect.size.y, 0, h)
	var diff: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var ca: Color = a.get_pixel(x, y)
			var cb: Color = b.get_pixel(x, y)
			if maxf(maxf(absf(ca.r - cb.r), absf(ca.g - cb.g)), absf(ca.b - cb.b)) > thresh:
				diff += 1
	return diff


static func _compute_ssim_rgb(a: Image, b: Image) -> float:
	if a == null or b == null or a.get_size() != b.get_size():
		return 0.0
	var w: int = a.get_width()
	var h: int = a.get_height()
	var n: int = w * h
	if n == 0:
		return 0.0
	var c1: float = 0.01 * 0.01
	var c2: float = 0.03 * 0.03
	var sum_x: float = 0.0
	var sum_y: float = 0.0
	var sum_xx: float = 0.0
	var sum_yy: float = 0.0
	var sum_xy: float = 0.0
	for y in range(h):
		for x in range(w):
			var lx: float = _luma_01(a.get_pixel(x, y))
			var ly: float = _luma_01(b.get_pixel(x, y))
			sum_x += lx
			sum_y += ly
			sum_xx += lx * lx
			sum_yy += ly * ly
			sum_xy += lx * ly
	var inv_n: float = 1.0 / float(n)
	var mx: float = sum_x * inv_n
	var my: float = sum_y * inv_n
	var vx: float = maxf(0.0, sum_xx * inv_n - mx * mx)
	var vy: float = maxf(0.0, sum_yy * inv_n - my * my)
	var cov: float = sum_xy * inv_n - mx * my
	return ((2.0 * mx * my + c1) * (2.0 * cov + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))


static func _compute_liveness_ratio(a: Image, b: Image, min_luma_delta_u8: float) -> float:
	if a == null or b == null or a.get_size() != b.get_size():
		return 0.0
	var w: int = a.get_width()
	var h: int = a.get_height()
	var total: int = w * h
	if total <= 0:
		return 0.0
	var changed: int = 0
	for y in range(h):
		for x in range(w):
			var dl: float = absf(_luma_01(a.get_pixel(x, y)) - _luma_01(b.get_pixel(x, y))) * 255.0
			if dl >= min_luma_delta_u8:
				changed += 1
	return float(changed) / float(total)


static func _mean_luma_rect(img: Image, rect: Rect2i) -> float:
	if img == null:
		return 0.0
	var x0: int = clampi(rect.position.x, 0, img.get_width())
	var y0: int = clampi(rect.position.y, 0, img.get_height())
	var x1: int = clampi(rect.position.x + rect.size.x, 0, img.get_width())
	var y1: int = clampi(rect.position.y + rect.size.y, 0, img.get_height())
	var s: float = 0.0
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			s += _luma_01(img.get_pixel(x, y))
			cnt += 1
	return (s / float(cnt)) if cnt > 0 else 0.0


static func _local_stipple_score(img: Image, rect: Rect2i) -> float:
	if img == null:
		return 0.0
	var x0: int = clampi(rect.position.x, 0, img.get_width() - 2)
	var y0: int = clampi(rect.position.y, 0, img.get_height() - 2)
	var x1: int = clampi(rect.position.x + rect.size.x, 0, img.get_width() - 1)
	var y1: int = clampi(rect.position.y + rect.size.y, 0, img.get_height() - 1)
	var sum_d: float = 0.0
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var c: float = _luma_01(img.get_pixel(x, y))
			var r: float = _luma_01(img.get_pixel(x + 1, y))
			var d: float = _luma_01(img.get_pixel(x, y + 1))
			sum_d += absf(c - r) + absf(c - d)
			cnt += 1
	return (sum_d / float(cnt)) if cnt > 0 else 0.0


static func _world_to_vp_px(terr: Node2D, cam: Camera2D, wpos: Vector3, vp_sz: Vector2) -> Vector2i:
	var cpos: Vector2 = terr.call("world_to_canvas_pos", wpos)
	var rel: Vector2 = (cpos - cam.position) * cam.zoom + vp_sz * 0.5
	return Vector2i(int(round(rel.x)), int(round(rel.y)))


static func _build_mini_sim(terr: Node) -> RefCounted:
	var lr: Dictionary = terr.load_map(SKIRMISH_MAP)
	var sim: RefCounted = _Sim.new()
	sim.init_empty_sim(terr, lr.get("map", {}))
	sim.spawn_unit_q10({"asset_id": "power_factory", "faction": 0, "x_q10": -200 * 1024, "y_q10": 120 * 1024, "is_static_building": true, "hp_q10": 1024000})
	sim.spawn_unit_q10({"asset_id": "grizzly", "faction": 0, "x_q10": -120 * 1024, "y_q10": -100 * 1024, "hp_q10": 327680, "range_r_q10": 98304})
	sim.spawn_unit_q10({"asset_id": "grizzly", "faction": 1, "x_q10": -80 * 1024, "y_q10": -100 * 1024, "hp_q10": 327680, "range_r_q10": 98304})
	# Ensure a projectile and build queue exist.
	sim.units[0]["build_queue"] = ["trooper"]
	sim.units[0]["build_progress_ticks"] = 5
	sim.projectiles.append({
		"pid": 1, "kind": 0, "faction": 0, "shooter_uid": int(sim.units[1]["uid"]),
		"target_uid": -1, "target_layer": 0,
		"x0_q10": -120 * 1024, "y0_q10": -100 * 1024, "z0_q10": 0,
		"tx_q10": 120 * 1024, "ty_q10": -100 * 1024, "tz_q10": 0,
		"x_q10": -100 * 1024, "y_q10": -100 * 1024, "z_q10": 1024,
		"vx_q10": 1024, "vy_q10": 0, "vz_q10": 0, "speed_q10": 1024,
		"arc_h_q10": 2048, "turn_blend_q10": 0, "t_elapsed": 1, "t_total": 100,
		"ttl_ticks": 100, "damage_q10": 10240, "splash_r_cells": 0, "blast_p_q10": 0, "crater_r_q10": 0,
	})
	sim._next_proj_id = 2
	sim.refresh_all_vision_now()
	return sim


func _chk(assert_cb: Callable, cond: bool, msg: String, is_vk: bool = false) -> void:
	if is_vk:
		_g36_vk_checks += 1
	else:
		_g36_cpu_checks += 1
	assert_cb.call(cond, msg)


func _run_c1_headless(assert_cb: Callable, root: Node, conf: Dictionary) -> void:
	var pres_conf: Dictionary = conf.get("presenter", {}) as Dictionary
	var viewports: Array = pres_conf.get("viewports", []) as Array
	_chk(assert_cb, viewports.size() == 5, "G36-C1 conformance must define 5 viewports")
	var src_sz := Vector2(640.0, 360.0)
	var test_vps: Array[Vector2] = []
	for vp_v in viewports:
		var vp_a: Array = vp_v as Array
		test_vps.append(Vector2(float(vp_a[0]), float(vp_a[1])))
	test_vps.append(Vector2(320.0, 180.0)) # Downscale check

	var max_err: float = 0.0
	for disp_sz in test_vps:
		for mode in range(4):
			var rect: Rect2 = _CamRigScript.compute_present_rect(src_sz, disp_sz, mode)
			_chk(assert_cb, rect.size.x >= 1.0 and rect.size.y >= 1.0, "G36-C1 invalid rect mode=%d disp=%s" % [mode, str(disp_sz)])
			if mode == 2 and disp_sz == Vector2(320.0, 180.0):
				_chk(assert_cb, absf(rect.size.x - 320.0) < 0.5 and absf(rect.size.y - 180.0) < 0.5,
					"G36-C1 integer downscale fallback failed: %s" % str(rect))
			var sample_pts: Array[Vector2] = [
				Vector2(0.5, 0.5),
				Vector2(320.25, 180.75),
				Vector2(639.5, 359.5),
			]
			for gp in sample_pts:
				var sp: Vector2 = _CamRigScript.game_to_screen_px(gp, src_sz, disp_sz, mode)
				var inv: Dictionary = _CamRigScript.screen_to_game_px(sp, src_sz, disp_sz, mode)
				var gp2: Vector2 = inv.get("game_px", Vector2(-999.0, -999.0)) as Vector2
				var err: float = gp.distance_to(gp2)
				max_err = maxf(max_err, err)
				_chk(assert_cb, bool(inv.get("in_bounds", false)) and err < COORD_INV_MAX_ERR,
					"G36-C1 round-trip err=%.6f mode=%d disp=%s" % [err, mode, str(disp_sz)])
	# Letterbox bar click check (integer 1000x700 -> rect 640x360 centered at (180,170))
	var lb_inv: Dictionary = _CamRigScript.screen_to_game_px(Vector2(10.0, 10.0), src_sz, Vector2(1000.0, 700.0), 2)
	_chk(assert_cb, not bool(lb_inv.get("in_bounds", true)), "G36-C1 letterbox click must be out of bounds")

	# Game2DController dry boot & presenter mode toggle
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var packed: PackedScene = load(TEMPLATE_SCENE) as PackedScene
	_chk(assert_cb, packed != null, "G36-C1 failed to load template_2d scene")
	if packed != null:
		var sc: Node2D = packed.instantiate() as Node2D
		sc.set("quicksave_path", QUICKSAVE_REL)
		sc.set("initial_map_name", "skirmish_valley")
		var need_manual_exit: bool = false
		if root != null and is_instance_valid(root):
			root.add_child(sc)
		if not sc.is_inside_tree():
			need_manual_exit = true
			sc.call("_ready")
		elif not bool(sc.get("_initialized")):
			sc.call("_ready")
		var units_v: Variant = sc.get("_units")
		var u_cnt: int = (units_v as Array).size() if units_v is Array else 0
		_chk(assert_cb, u_cnt == EXPECTED_BOOT_UNITS, "G36-C1 expected %d boot units, got %d" % [EXPECTED_BOOT_UNITS, u_cnt])
		var m1: int = int(sc.call("set_presenter_mode", "sharp_bilinear", Vector2i(640, 360)))
		var m2: int = int(sc.call("set_presenter_mode", "integer", Vector2i(640, 360)))
		var m3: int = int(sc.call("set_presenter_mode", "crt_subtle", Vector2i(640, 360)))
		var m0: int = int(sc.call("set_presenter_mode", "nearest"))
		_chk(assert_cb, m1 == 1 and m2 == 2 and m3 == 3 and m0 == 0 and int(sc.call("get_presenter_mode")) == 0,
			"G36-C1 presenter mode toggle mismatch: %d/%d/%d/%d" % [m1, m2, m3, m0])
		if need_manual_exit:
			sc.call("_exit_tree")
		_free_sync(sc)
	var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_chk(assert_cb, orphans_after - orphans_before == 0, "G36-C1 Game2DController orphan delta=%d" % (orphans_after - orphans_before))


func _run_c2_headless(assert_cb: Callable) -> void:
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var terr: Node2D = _TerrainScript.new()
	var map_d: Dictionary = _load_json_dict(SKIRMISH_MAP)
	var lr: Dictionary = terr.call("load_vsmap_dict", map_d)
	_chk(assert_cb, bool(lr.get("ok", false)), "G36-C2 failed to load skirmish_valley vsmap")
	var tele: Dictionary = terr.call("get_telemetry")
	_chk(assert_cb, int(tele.get("draw_calls", -1)) == 1, "G36-C2 expected DC==1, got %d" % int(tele.get("draw_calls", -1)))
	_chk(assert_cb, int(tele.get("vram_bytes", -1)) == EXPECTED_VRAM_BASE and int(tele.get("vram_bytes", -1)) <= MAX_VRAM_BUDGET,
		"G36-C2 VRAM=%d != %d" % [int(tele.get("vram_bytes", -1)), EXPECTED_VRAM_BASE])

	# Empty vst2d/1 must omit searchlights and lighting.vpl_light_steps
	var empty_st: Dictionary = terr.call("export_scene_state_dict")
	_chk(assert_cb, not empty_st.has("searchlights"), "G36-C2 empty vst2d/1 must omit searchlights")
	_chk(assert_cb, not (empty_st.get("lighting", {}) as Dictionary).has("vpl_light_steps"),
		"G36-C2 empty vst2d/1 must omit lighting.vpl_light_steps")

	# Searchlights: SWEEP, CIRCLE, FOLLOW, STATIC
	var lights: Array = [
		{
			"id": "sl_sweep", "origin_vox": [0.0, 0.0, 24.0], "target_xy": [100.0, 0.0],
			"cone_rad": 0.25, "range_vox": 160.0, "color": [1.0, 0.9, 0.6], "intensity": 1.6,
			"behavior_mode": 1, "sweep_amp_rad": 0.5, "sweep_speed": 2.0, "phase": 0.0,
		},
		{
			"id": "sl_circle", "origin_vox": [20.0, 20.0, 20.0], "target_xy": [80.0, 20.0],
			"cone_rad": 0.22, "range_vox": 150.0, "color": [0.6, 0.9, 1.0], "intensity": 1.4,
			"behavior_mode": 2, "orbit_radius_vox": 25.0, "sweep_speed": 2.5, "phase": 0.0,
		},
		{
			"id": "sl_follow", "origin_vox": [-40.0, 0.0, 24.0], "target_xy": [-40.0, 60.0],
			"cone_rad": 0.30, "range_vox": 160.0, "color": [1.0, 0.4, 0.4], "intensity": 1.2,
			"behavior_mode": 3,
		},
		{
			"id": "sl_static", "origin_vox": [0.0, -40.0, 20.0], "target_xy": [0.0, -120.0],
			"cone_rad": 0.25, "range_vox": 160.0, "color": [0.8, 1.0, 0.8], "intensity": 1.5,
			"behavior_mode": 0,
		},
	]
	terr.call("set_searchlights", lights)
	var before_step: Dictionary = terr.call("get_searchlights_packed")
	var tr_before: PackedVector4Array = before_step["target_range"]
	terr.call("step_searchlights", 0.25)
	var after_step: Dictionary = terr.call("get_searchlights_packed")
	var tr_after: PackedVector4Array = after_step["target_range"]
	_chk(assert_cb, Vector2(tr_before[0].x, tr_before[0].y).distance_to(Vector2(tr_after[0].x, tr_after[0].y)) > 1.0,
		"G36-C2 SWEEP searchlight did not move")
	_chk(assert_cb, Vector2(tr_before[1].x, tr_before[1].y).distance_to(Vector2(tr_after[1].x, tr_after[1].y)) > 1.0,
		"G36-C2 CIRCLE searchlight did not move")
	_chk(assert_cb, Vector2(tr_before[3].x, tr_before[3].y).distance_to(Vector2(tr_after[3].x, tr_after[3].y)) < 1e-4,
		"G36-C2 STATIC searchlight moved unexpectedly")
	var fol_ok: bool = bool(terr.call("set_searchlight_follow_target", "sl_follow", Vector2(10.0, 90.0)))
	_chk(assert_cb, fol_ok, "G36-C2 set_searchlight_follow_target failed")

	# query_searchlight_reveal parity + respect_fow
	var rev_on: Dictionary = terr.call("query_searchlight_reveal", Vector2(0.0, -100.0), false)
	_chk(assert_cb, bool(rev_on.get("revealed", false)) and (rev_on.get("light_ids", []) as Array).has("sl_static"),
		"G36-C2 static searchlight pool should reveal (0, -100)")
	var rev_off: Dictionary = terr.call("query_searchlight_reveal", Vector2(220.0, 220.0), false)
	_chk(assert_cb, not bool(rev_off.get("revealed", true)), "G36-C2 far point should not be revealed")
	terr.call("set_fow_enabled", true)
	terr.call("clear_fow", 0)
	var rev_shroud: Dictionary = terr.call("query_searchlight_reveal", Vector2(0.0, -100.0), true)
	_chk(assert_cb, not bool(rev_shroud.get("revealed", true)), "G36-C2 respect_fow must suppress SHROUD reveal")
	terr.call("set_fow_enabled", false)

	# Tactical wave helpers (vswave/1)
	var sonic_spec: Dictionary = _VfxLib.build_sonic_wave_spec(Vector2(-80.0, 0.0), Vector2(1.0, 0.0), 140.0, 160.0, 12.0, 4.0)
	var laser_spec: Dictionary = _VfxLib.build_laser_beam_spec(Vector2(-60.0, 20.0), Vector2(60.0, 20.0), 0.35, 1.8, 5.5)
	_chk(assert_cb, str(sonic_spec.get("schema", "")) == "vswave/1" and str(laser_spec.get("schema", "")) == "vswave/1",
		"G36-C2 wave specs must use vswave/1 schema")
	var w1: String = str(_VfxLib.spawn_tactical_wave_on_terrain(terr, sonic_spec))
	var w2: String = str(_VfxLib.spawn_tactical_wave_on_terrain(terr, laser_spec))
	_chk(assert_cb, not w1.is_empty() and not w2.is_empty() and (terr.call("get_active_tactical_waves") as Array).size() == 2,
		"G36-C2 failed to spawn tactical waves via SpriteStackVfx2D")
	terr.call("step_tactical_waves", 0.1)
	_chk(assert_cb, float(((terr.call("get_active_tactical_waves") as Array)[0] as Dictionary)["dist_vox"]) > 10.0,
		"G36-C2 sonic wave did not advance")
	terr.call("clear_tactical_waves")
	_chk(assert_cb, (terr.call("get_active_tactical_waves") as Array).is_empty(), "G36-C2 clear_tactical_waves failed")

	# vst2d/1 populated round-trip + warm-restore reset
	terr.set("vpl_light_steps", 8)
	var full_st: Dictionary = terr.call("export_scene_state_dict")
	_chk(assert_cb, full_st.has("searchlights") and (full_st["searchlights"] as Array).size() == 4,
		"G36-C2 populated vst2d/1 missing 4 searchlights")
	_chk(assert_cb, int((full_st.get("lighting", {}) as Dictionary).get("vpl_light_steps", 0)) == 8,
		"G36-C2 populated vst2d/1 missing lighting.vpl_light_steps=8")

	var terr2: Node2D = _TerrainScript.new()
	var imp1: Dictionary = terr2.call("import_scene_state_dict", full_st, false)
	_chk(assert_cb, bool(imp1.get("ok", false)) and (terr2.call("get_searchlights") as Array).size() == 4 and int(terr2.get("vpl_light_steps")) == 8,
		"G36-C2 vst2d/1 import failed: %s" % str(imp1))
	var imp_reset: Dictionary = terr2.call("import_scene_state_dict", empty_st, false)
	_chk(assert_cb, bool(imp_reset.get("ok", false)) and (terr2.call("get_searchlights") as Array).is_empty() and int(terr2.get("vpl_light_steps")) == 0,
		"G36-C2 vst2d/1 warm-restore failed to reset searchlights/vpl_light_steps")

	_free_sync(terr2)
	_free_sync(terr)
	var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_chk(assert_cb, orphans_after - orphans_before == 0, "G36-C2 orphan delta=%d" % (orphans_after - orphans_before))


func _step_burrow_run(dt: float, total_s: float) -> Dictionary:
	var b = _MotionLib.SubterraneanBurrow2D.new()
	b.reset(Vector2.ZERO, 0.0)
	b.command_burrow_to(Vector2(60.0, 0.0))
	var t: float = 0.0
	var ev_cnt: int = 0
	var seen_states: Dictionary = {b.state: true}
	while t + 1e-12 < total_s:
		var sdt: float = minf(dt, total_s - t)
		var snap: Dictionary = b.step(sdt)
		ev_cnt += (snap["events"] as Array).size()
		seen_states[int(snap["state"])] = true
		t += sdt
	return {"pos": b.pos_xy, "state": b.state, "ev_cnt": ev_cnt, "seen": seen_states}


func _step_jumpjet_run(dt: float, total_s: float) -> Dictionary:
	var j = _MotionLib.JumpjetBody2D.new()
	j.reset(Vector2.ZERO, 0.0)
	j.command_fly_to(Vector2(80.0, 40.0))
	var slope_fn := func(x: float, _y: float) -> float: return x * 0.1
	var t: float = 0.0
	var seen_states: Dictionary = {j.state: true}
	var last_snap: Dictionary = {}
	while t + 1e-12 < total_s:
		var sdt: float = minf(dt, total_s - t)
		last_snap = j.step(sdt, slope_fn)
		seen_states[int(last_snap["state"])] = true
		t += sdt
	return {"pos": j.pos_xy, "alt": j.altitude_vox, "world_pos": last_snap.get("world_pos", Vector3.ZERO), "seen": seen_states}


func _run_c3_headless(assert_cb: Callable) -> void:
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))

	# 1. SubterraneanBurrow2D: 7 states + 20/60/144 Hz determinism
	var b20: Dictionary = _step_burrow_run(1.0 / 20.0, 1.5)
	var b60: Dictionary = _step_burrow_run(1.0 / 60.0, 1.5)
	var b144: Dictionary = _step_burrow_run(1.0 / 144.0, 1.5)
	var b_full: Dictionary = _step_burrow_run(1.0 / 60.0, 4.0)
	var drift_b: float = maxf((b20["pos"] as Vector2).distance_to(b60["pos"] as Vector2), (b144["pos"] as Vector2).distance_to(b60["pos"] as Vector2))
	_chk(assert_cb, drift_b < 0.001, "G36-C3 Burrow 20/60/144 Hz drift=%.6f" % drift_b)
	_chk(assert_cb, int(b20["ev_cnt"]) == int(b60["ev_cnt"]) and int(b60["ev_cnt"]) == int(b144["ev_cnt"]),
		"G36-C3 Burrow event count mismatch across Hz: %d/%d/%d" % [int(b20["ev_cnt"]), int(b60["ev_cnt"]), int(b144["ev_cnt"])])
	var b_seen: Dictionary = b_full["seen"]
	for st_i in range(6):
		_chk(assert_cb, b_seen.has(st_i), "G36-C3 Burrow missing state %d in full cycle" % st_i)

	# Complete 7-state command_abort() matrix
	var ab = _MotionLib.SubterraneanBurrow2D.new()
	ab.reset(Vector2.ZERO, 0.0)
	ab.command_abort()
	_chk(assert_cb, ab.state == ab.STATE_SURFACE, "G36-C3 abort from SURFACE must remain SURFACE")
	ab.command_burrow_to(Vector2(50.0, 50.0))
	_chk(assert_cb, ab.state == ab.STATE_TURNING, "G36-C3 expected TURNING")
	ab.command_abort()
	_chk(assert_cb, ab.state == ab.STATE_SURFACE, "G36-C3 abort from TURNING must return to SURFACE")
	# DIGGING_IN -> ABORTING -> SURFACE
	ab.reset(Vector2.ZERO, 0.0)
	ab.command_burrow_to(Vector2(50.0, 0.0))
	ab.step(0.2)
	_chk(assert_cb, ab.state == ab.STATE_DIGGING_IN, "G36-C3 expected DIGGING_IN, got %d" % ab.state)
	ab.command_abort()
	_chk(assert_cb, ab.state == ab.STATE_ABORTING, "G36-C3 abort from DIGGING_IN must enter ABORTING")
	for _k in range(60):
		ab.step(0.05)
	_chk(assert_cb, ab.state == ab.STATE_SURFACE and ab.clip_z_offset <= 1e-4, "G36-C3 ABORTING must finish at SURFACE")
	# SUBTERRANEAN -> ASCENDING -> EMERGING -> SURFACE
	ab.reset(Vector2.ZERO, 0.0)
	ab.command_burrow_to(Vector2(200.0, 0.0))
	for _k in range(30):
		ab.step(0.05)
	_chk(assert_cb, ab.state == ab.STATE_SUBTERRANEAN, "G36-C3 expected SUBTERRANEAN")
	ab.command_abort()
	_chk(assert_cb, ab.state == ab.STATE_ASCENDING, "G36-C3 abort from SUBTERRANEAN must enter ASCENDING")
	ab.command_abort() # Idempotent
	_chk(assert_cb, ab.state == ab.STATE_ASCENDING, "G36-C3 abort from ASCENDING must be idempotent")
	ab.step(0.25)
	_chk(assert_cb, ab.state == ab.STATE_EMERGING, "G36-C3 expected EMERGING")
	ab.command_abort() # Idempotent
	_chk(assert_cb, ab.state == ab.STATE_EMERGING, "G36-C3 abort from EMERGING must be idempotent")
	for _k in range(30):
		ab.step(0.05)
	_chk(assert_cb, ab.state == ab.STATE_SURFACE, "G36-C3 emerged must reach SURFACE")
	# FoW-safe apply_to_stack never mutates visible
	var dummy_stack: Node2D = _StackScript.new()
	dummy_stack.visible = false
	ab.hidden_body = true
	ab.state = ab.STATE_SUBTERRANEAN
	ab.apply_to_stack(dummy_stack)
	_chk(assert_cb, dummy_stack.visible == false and float(dummy_stack.get("clip_z_offset")) == 128.0,
		"G36-C3 Burrow apply_to_stack must set clip_z_offset=128 and NEVER mutate visible")
	dummy_stack.visible = true
	ab.apply_to_stack(dummy_stack)
	_chk(assert_cb, dummy_stack.visible == true, "G36-C3 Burrow must preserve visible=true")
	_free_sync(dummy_stack)

	# 2. JumpjetBody2D: 5 states + AGL world_pos + shear clamp + determinism
	var j20: Dictionary = _step_jumpjet_run(1.0 / 20.0, 1.5)
	var j60: Dictionary = _step_jumpjet_run(1.0 / 60.0, 1.5)
	var j144: Dictionary = _step_jumpjet_run(1.0 / 144.0, 1.5)
	var drift_j: float = maxf((j20["pos"] as Vector2).distance_to(j60["pos"] as Vector2), (j144["pos"] as Vector2).distance_to(j60["pos"] as Vector2))
	_chk(assert_cb, drift_j < 0.001, "G36-C3 Jumpjet 20/60/144 Hz drift=%.6f" % drift_j)
	var j_wp: Vector3 = j60["world_pos"] as Vector3
	_chk(assert_cb, absf(j_wp.z - (j_wp.x * 0.1 + float(j60["alt"]))) < 1e-3 and float(j60["alt"]) >= 0.0,
		"G36-C3 Jumpjet world_pos.z must equal ground_z + AGL altitude_vox")

	var jj_full = _MotionLib.JumpjetBody2D.new()
	jj_full.reset(Vector2.ZERO, 0.0)
	var jj_states: Dictionary = {jj_full.state: true}
	jj_full.command_fly_to(Vector2(60.0, 0.0))
	for _k in range(60):
		jj_states[int(jj_full.step(0.05)["state"])] = true
	jj_full.command_land()
	for _k in range(40):
		jj_states[int(jj_full.step(0.05)["state"])] = true
	for st_i in range(5):
		_chk(assert_cb, jj_states.has(st_i), "G36-C3 Jumpjet missing state %d" % st_i)

	# Negative/NaN max_shear_px safe clamp
	var jj_bad = _MotionLib.JumpjetBody2D.new()
	jj_bad.max_shear_px = -10.0
	jj_bad.command_fly_to(Vector2(100.0, 100.0))
	var sn_neg: Dictionary = jj_bad.step(0.2)
	sn_neg = jj_bad.step(0.2)
	sn_neg = jj_bad.step(0.2)
	sn_neg = jj_bad.step(0.2)
	sn_neg = jj_bad.step(0.2)
	var sh_neg: Vector2 = sn_neg["shear_xy"] as Vector2
	_chk(assert_cb, is_finite(sh_neg.x) and is_finite(sh_neg.y) and sh_neg.length() <= 1e-4,
		"G36-C3 negative max_shear_px must clamp to 0, got %s" % str(sh_neg))
	jj_bad.max_shear_px = NAN
	var sn_nan: Dictionary = jj_bad.step(0.1)
	var sh_nan: Vector2 = sn_nan["shear_xy"] as Vector2
	_chk(assert_cb, is_finite(sh_nan.x) and is_finite(sh_nan.y) and sh_nan.length() <= 5.501,
		"G36-C3 NaN max_shear_px must sanitize safely, got %s" % str(sh_nan))

	# AIR_MAX_ROTORS zero-leak on PREDELETE
	var terr_air: Node2D = _TerrainScript.new()
	terr_air.call("load_vsmap_dict", _build_flat_map())
	var rotors: Array = []
	for ri in range(4):
		var jr = _MotionLib.JumpjetBody2D.new()
		jr.reset(Vector2(float(ri) * 20.0, 0.0), 0.0)
		jr.command_takeoff()
		jr.step(0.2)
		var ok_reg: bool = bool(jr.sync_thruster_wash(terr_air, "jj_leak_%d" % ri))
		_chk(assert_cb, ok_reg, "G36-C3 rotor %d failed to register" % ri)
		rotors.append(jr)
	rotors.clear() # Triggers NOTIFICATION_PREDELETE on all 4 RefCounted JumpjetBody2D
	var stats_after: Dictionary = terr_air.call("get_air_field_stats")
	_chk(assert_cb, int(stats_after.get("rotor_count", -1)) == 0,
		"G36-C3 expected 0 active rotors after PREDELETE, got %s" % str(stats_after))
	var j5 = _MotionLib.JumpjetBody2D.new()
	j5.command_takeoff()
	j5.step(0.2)
	_chk(assert_cb, bool(j5.sync_thruster_wash(terr_air, "jj_5th")), "G36-C3 5th rotor failed after PREDELETE cleanup")
	j5.unregister_thruster_wash()
	_free_sync(terr_air)

	# 3. LocomotionOverrideStack2D: all 4 kinds, update_override_params, LIFO, overflow, sibling layer preservation
	var ov = _MotionLib.LocomotionOverrideStack2D.new()
	_chk(assert_cb, ov.push_override(99, 1, 1.0) == -1, "G36-C3 invalid kind must return -1")
	_chk(assert_cb, ov.push_override(ov.KIND_EMP_STALL, 1, NAN) == -1, "G36-C3 NaN duration must return -1")
	var base_st := {"pos_xy": Vector2(10.0, 20.0), "heading_rad": 0.0, "ground_z": 4.0, "altitude_vox": 0.0}
	var id_emp: int = ov.push_override(ov.KIND_EMP_STALL, 1, 2.0)
	var id_shove: int = ov.push_override(ov.KIND_SHOVE_SPIN, 5, 2.0, {"vel_xy": Vector2(40.0, 0.0)})
	var id_mag: int = ov.push_override(ov.KIND_MAGNETIC_PULL, 5, 2.0, {"anchor_xy": Vector2(100.0, 20.0)})
	_chk(assert_cb, int(ov.get_active_override().get("id", -1)) == id_mag, "G36-C3 LIFO tie-break failed")
	var id_air: int = ov.push_override(ov.KIND_AIRLIFT_CARRY, 10, 0.0, {"carrier_xy": Vector2(50.0, 60.0), "carrier_alt_vox": 28.0})
	var upd_ok: bool = bool(ov.update_override_params(id_air, {"carrier_xy": Vector2(72.0, 84.0)}))
	var osn: Dictionary = ov.step(base_st, 0.05)
	_chk(assert_cb, upd_ok and int(osn["active_id"]) == id_air and (osn["pos_xy"] as Vector2).distance_to(Vector2(72.0, 84.0)) < 1e-3,
		"G36-C3 update_override_params failed")
	_chk(assert_cb, absf((osn["world_pos"] as Vector3).z - 32.0) < 1e-3, "G36-C3 airlift world_pos.z mismatch")
	# Fill to MAX_STACK_DEPTH=8 and test overflow rejection / eviction
	ov.clear_overrides()
	for oi in range(8):
		_chk(assert_cb, ov.push_override(ov.KIND_EMP_STALL, 5 + oi, 2.0) > 0, "G36-C3 fill %d failed" % oi)
	_chk(assert_cb, ov.push_override(ov.KIND_EMP_STALL, 1, 2.0) == -1, "G36-C3 lower-priority overflow must reject")
	_chk(assert_cb, ov.push_override(ov.KIND_SHOVE_SPIN, 20, 2.0) > 0, "G36-C3 higher-priority overflow must evict oldest lowest")
	# Sibling "chassis" Pose Layer preservation
	var s_ov: Node2D = _StackScript.new()
	s_ov.call("set_pose_layer", "chassis", Vector2(1.5, -0.5), 0.97, 0.1, 2.0, 1.0, false, false)
	var chassis_before: Dictionary = s_ov.call("get_pose_layer", "chassis")
	ov.apply_to_stack(s_ov)
	_chk(assert_cb, s_ov.call("get_pose_layer", "chassis") == chassis_before, "G36-C3 apply_to_stack disturbed sibling chassis layer")
	ov.clear_overrides()
	ov.apply_to_stack(s_ov)
	_chk(assert_cb, s_ov.call("get_pose_layer", "chassis") == chassis_before and (s_ov.call("get_pose_layer", "loco_override") as Dictionary).is_empty(),
		"G36-C3 clear_overrides must clear loco_override while preserving chassis")
	_free_sync(s_ov)
	var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_chk(assert_cb, orphans_after - orphans_before == 0, "G36-C3 orphan delta=%d" % (orphans_after - orphans_before))


func _run_c4_headless(assert_cb: Callable) -> void:
	var orphans_before: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var abs_tmp: String = _ensure_temp_dir()

	# 1. G21 180-tick observed run via SyncHistoryRing(256)
	var terr_g21 := _PathBTerrain.new()
	var sim_g21: RefCounted = _GatesG21._build_312_sim(terr_g21)
	var wall_gx: int = sim_g21.flow.world_to_cell_x(-160 * 1024)
	var wall_gy: int = sim_g21.flow.world_to_cell_y(160 * 1024)
	sim_g21.flow.register_destructible_bricks_q10(wall_gx, wall_gy - 2, wall_gx + 1, wall_gy + 2, 0x01FF)
	var ring_g21 = _Forensics.SyncHistoryRing.new(256, false)
	var did_c: bool = false
	var did_cr: bool = false
	var did_bl: bool = false
	for _t in range(180):
		sim_g21.step_fixed_tick()
		if not did_c and sim_g21.sim_tick >= 30:
			did_c = true
			var wz: int = sim_g21.flow.cell_h_q10[wall_gy * sim_g21.flow.cw + wall_gx]
			sim_g21.carve_brick_sphere_q10(-156 * 1024, 160 * 1024, wz + 16384, 18432)
		if not did_cr and sim_g21.sim_tick >= 45:
			did_cr = true
			sim_g21.stamp_crater_q10(-180 * 1024, -100 * 1024, 18432, 6144, 2048, 0)
		if not did_bl and sim_g21.sim_tick >= 60:
			did_bl = true
			sim_g21.detonate_blast_q10(0, 28 * 1024, 0, 102400, 6, 0)
		ring_g21.record_tick(sim_g21)
	var h_g21: int = int(sim_g21.compute_sim_lockstep_hash())
	_g36_lockstep_hash = h_g21
	var tr_g21: Dictionary = ring_g21.export_trace_dict()
	var entries_g21: Array = tr_g21["entries"] as Array
	var last_e: Dictionary = entries_g21[entries_g21.size() - 1] as Dictionary
	_chk(assert_cb, h_g21 == EXPECTED_LOCKSTEP_HASH, "G36-C4 G21 hash=%d != %d" % [h_g21, EXPECTED_LOCKSTEP_HASH])
	_chk(assert_cb, str(last_e.get("total_hash", "")) == EXPECTED_LOCKSTEP_HEX,
		"G36-C4 ring total_hash=%s != %s" % [str(last_e.get("total_hash", "")), EXPECTED_LOCKSTEP_HEX])
	_chk(assert_cb, not last_e.has("details"), "G36-C4 default ring must omit details")
	_free_sync(terr_g21)

	# 2. Live vs .vsrj Replay bijection
	var terr_live := _PathBTerrain.new()
	var sim_live: RefCounted = _build_mini_sim(terr_live)
	var ring_live = _Forensics.SyncHistoryRing.new(64, false)
	for _t in range(12):
		if sim_live.sim_tick == 2:
			sim_live.apply_command({
				"faction": 0,
				"cmd_type": _Journal.CmdType.CMD_MOVE,
				"args": PackedInt64Array([-60 * 1024, -100 * 1024, int(sim_live.units[1]["uid"])]),
			}, true)
		sim_live.step_fixed_tick()
		ring_live.record_tick(sim_live)
	var vsrj_path: String = abs_tmp.path_join("g36_replay.vsrj")
	var saved_j: bool = bool(sim_live.journal.save_journal_file(vsrj_path, sim_live.sim_tick, sim_live.compute_sim_lockstep_hash()))
	_chk(assert_cb, saved_j, "G36-C4 save_journal_file failed")

	var terr_rep := _PathBTerrain.new()
	var sim_rep: RefCounted = _build_mini_sim(terr_rep)
	var jd: Dictionary = _Journal.load_journal_file(vsrj_path)
	_chk(assert_cb, bool(jd.get("ok", false)), "G36-C4 load_journal_file failed")
	if bool(jd.get("ok", false)):
		var j_rep := _Journal.new()
		j_rep.commands = jd["commands"]
		sim_rep.journal = j_rep
	sim_rep.set_replay_mode(true)
	var ring_rep = _Forensics.SyncHistoryRing.new(64, false)
	for _t in range(12):
		sim_rep.step_fixed_tick()
		ring_rep.record_tick(sim_rep)
	var rep_diff: Dictionary = _Forensics.diff_traces(ring_live.export_trace_dict(), ring_rep.export_trace_dict())
	_chk(assert_cb, not bool(rep_diff.get("diverged", true)) and str(rep_diff.get("status", "")) == "identical",
		"G36-C4 Live vs .vsrj replay diverged: %s" % str(rep_diff))
	_free_sync(terr_live)
	_free_sync(terr_rep)

	# 3. 1-bit desync detection across all 7 subsystems through lossless JSON round-trip
	var subsystems: Array[String] = ["units", "projectiles", "build_queues", "resources", "craters", "flow_meta", "rng"]
	for sub in subsystems:
		var t_a := _PathBTerrain.new()
		var s_a: RefCounted = _build_mini_sim(t_a)
		var r_a = _Forensics.SyncHistoryRing.new(16, true)
		s_a.step_fixed_tick()
		if sub == "projectiles" and s_a.projectiles.is_empty():
			var p_fix: Dictionary = {
				"pid": 1, "kind": 0, "faction": 0, "shooter_uid": int(s_a.units[1]["uid"]),
				"target_uid": int(s_a.units[2]["uid"]), "target_layer": 0,
				"x0_q10": -120 * 1024, "y0_q10": -100 * 1024, "z0_q10": 0,
				"tx_q10": -80 * 1024, "ty_q10": -100 * 1024, "tz_q10": 0,
				"x_q10": -100 * 1024, "y_q10": -100 * 1024, "z_q10": 1024,
				"vx_q10": 1024, "vy_q10": 0, "vz_q10": 0, "speed_q10": 1024,
				"arc_h_q10": 2048, "turn_blend_q10": 0, "t_elapsed": 1, "t_total": 100,
				"ttl_ticks": 100, "damage_q10": 10240, "splash_r_cells": 0, "blast_p_q10": 0, "crater_r_q10": 0,
			}
			s_a.projectiles.append(p_fix)
		r_a.record_tick(s_a)

		var t_b := _PathBTerrain.new()
		var s_b: RefCounted = _build_mini_sim(t_b)
		var r_b = _Forensics.SyncHistoryRing.new(16, true)
		s_b.step_fixed_tick()
		if sub == "projectiles" and s_b.projectiles.is_empty():
			var p_fix_b: Dictionary = {
				"pid": 1, "kind": 0, "faction": 0, "shooter_uid": int(s_b.units[1]["uid"]),
				"target_uid": int(s_b.units[2]["uid"]), "target_layer": 0,
				"x0_q10": -120 * 1024, "y0_q10": -100 * 1024, "z0_q10": 0,
				"tx_q10": -80 * 1024, "ty_q10": -100 * 1024, "tz_q10": 0,
				"x_q10": -100 * 1024, "y_q10": -100 * 1024, "z_q10": 1024,
				"vx_q10": 1024, "vy_q10": 0, "vz_q10": 0, "speed_q10": 1024,
				"arc_h_q10": 2048, "turn_blend_q10": 0, "t_elapsed": 1, "t_total": 100,
				"ttl_ticks": 100, "damage_q10": 10240, "splash_r_cells": 0, "blast_p_q10": 0, "crater_r_q10": 0,
			}
			s_b.projectiles.append(p_fix_b)
		match sub:
			"units":
				s_b.units[1]["hp_q10"] = int(s_b.units[1]["hp_q10"]) ^ 1
			"projectiles":
				s_b.projectiles[0]["x_q10"] = int(s_b.projectiles[0]["x_q10"]) ^ 1
			"build_queues":
				s_b.units[0]["build_progress_ticks"] = int(s_b.units[0]["build_progress_ticks"]) ^ 1
			"resources":
				s_b.credits_i64[0] = int(s_b.credits_i64[0]) ^ 1
			"craters":
				s_b.flow.vert_h_q10[0] = int(s_b.flow.vert_h_q10[0]) ^ 1
			"flow_meta":
				s_b.flow._nav_ver = int(s_b.flow._nav_ver) ^ 1
			"rng":
				s_b.rng_state_u64 = int(s_b.rng_state_u64) ^ 1
		r_b.record_tick(s_b)

		var pa: String = abs_tmp.path_join("sub_%s_a.json" % sub)
		var pb: String = abs_tmp.path_join("sub_%s_b.json" % sub)
		_chk(assert_cb, bool(r_a.save_trace_json(pa)) and bool(r_b.save_trace_json(pb)), "G36-C4 save_trace_json failed for %s" % sub)
		var da: Dictionary = _Forensics.load_trace_json(pa)
		var db: Dictionary = _Forensics.load_trace_json(pb)
		var df: Dictionary = _Forensics.diff_traces(da, db)
		_chk(assert_cb, bool(df.get("diverged", false)) and str(df.get("first_subsystem", "")) == sub,
			"G36-C4 1-bit flip miss for %s: %s" % [sub, str(df)])
		_free_sync(t_a)
		_free_sync(t_b)

	# 4. 600-tick SyncHistoryRing(256) chronological wraparound + truncated_before_divergence
	var t_wa := _PathBTerrain.new()
	var s_wa: RefCounted = _build_mini_sim(t_wa)
	var r_wa = _Forensics.SyncHistoryRing.new(256, false)
	var t_wb := _PathBTerrain.new()
	var s_wb: RefCounted = _build_mini_sim(t_wb)
	var r_wb = _Forensics.SyncHistoryRing.new(256, false)
	for tick_i in range(600):
		s_wa.sim_tick = tick_i + 1
		s_wb.sim_tick = tick_i + 1
		if tick_i == 100:
			s_wb.credits_i64[0] = int(s_wb.credits_i64[0]) + 1
		r_wa.record_tick(s_wa)
		r_wb.record_tick(s_wb)
	var tr_wa: Dictionary = r_wa.export_trace_dict()
	var tr_wb: Dictionary = r_wb.export_trace_dict()
	_chk(assert_cb, int(tr_wa.get("total_recorded", -1)) == 600 and int(tr_wa.get("dropped_ticks", -1)) == 344
		and int(tr_wa.get("oldest_tick", -1)) == 345 and int(tr_wa.get("newest_tick", -1)) == 600,
		"G36-C4 ring wraparound metadata mismatch: %s" % str({
			"total": tr_wa.get("total_recorded"), "dropped": tr_wa.get("dropped_ticks"),
			"old": tr_wa.get("oldest_tick"), "new": tr_wa.get("newest_tick"),
		}))
	var ea_list: Array = tr_wa["entries"] as Array
	var chrono_ok: bool = true
	for ei in range(1, ea_list.size()):
		if int((ea_list[ei] as Dictionary)["tick"]) <= int((ea_list[ei - 1] as Dictionary)["tick"]):
			chrono_ok = false
			break
	_chk(assert_cb, chrono_ok, "G36-C4 ring wraparound not strictly chronological")
	var df_trunc: Dictionary = _Forensics.diff_traces(tr_wa, tr_wb)
	_chk(assert_cb, bool(df_trunc.get("diverged", false)) and bool(df_trunc.get("truncated_before_divergence", false))
		and str(df_trunc.get("status", "")) == "diverged_before_window",
		"G36-C4 expected truncated_before_divergence, got %s" % str(df_trunc))

	# 5. Fail-closed no_overlapping_ticks
	var disjoint_a := {"entries": [{"tick": 1, "total_hash": "0000000000000001", "parts": {}}]}
	var disjoint_b := {"entries": [{"tick": 9, "total_hash": "0000000000000001", "parts": {}}]}
	var df_dis: Dictionary = _Forensics.diff_traces(disjoint_a, disjoint_b)
	_chk(assert_cb, bool(df_dis.get("diverged", false)) and str(df_dis.get("reason", "")) == "no_overlapping_ticks",
		"G36-C4 fail-closed no_overlapping_ticks failed: %s" % str(df_dis))

	_free_sync(t_wa)
	_free_sync(t_wb)
	var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_chk(assert_cb, orphans_after - orphans_before == 0, "G36-C4 orphan delta=%d" % (orphans_after - orphans_before))


func run_headless_gates(assert_cb: Callable, root: Node = null) -> void:
	_g36_cpu_checks = 0
	var orphans_start: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_user_temp_abs = _ensure_temp_dir()

	var conf: Dictionary = _load_json_dict(CONFORMANCE_PATH)
	_chk(assert_cb, str(conf.get("schema", "")) == "vsconformance/1", "G36 conformance schema mismatch")
	_chk(assert_cb, str(conf.get("version", "")) == "1.7.0", "G36 conformance version mismatch")
	_chk(assert_cb, str(conf.get("license", "")) == "MIT", "G36 conformance license mismatch")
	var live_d: Dictionary = conf.get("static_frame_liveness", {}) as Dictionary
	_conf_min_luma_u8 = float(live_d.get("min_luma_delta_u8", 4))
	_conf_min_changed_ratio = float(live_d.get("min_changed_pixel_ratio", 0.002))
	_chk(assert_cb, int(live_d.get("min_luma_delta_u8", -1)) == 4, "G36 min_luma_delta_u8 must be 4")
	_chk(assert_cb, int(conf.get("required_mutations", -1)) == 10, "G36 required_mutations must be 10")

	_run_c1_headless(assert_cb, root, conf)
	_run_c2_headless(assert_cb)
	_run_c3_headless(assert_cb)
	_run_c4_headless(assert_cb)

	_rm_dir_recursive(_user_temp_abs)
	_g36_cpu_orphans_delta = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - orphans_start)
	_chk(assert_cb, _g36_cpu_orphans_delta == 0, "G36-CPU orphan delta=%d" % _g36_cpu_orphans_delta)
	_g36_cpu_ok = (_g36_cpu_orphans_delta == 0)
	print("PASS G36-CPU-V170: checks=%d lockstep=%s(%d) | orphans_delta=%d" % [
		_g36_cpu_checks, EXPECTED_LOCKSTEP_HEX, _g36_lockstep_hash, _g36_cpu_orphans_delta,
	])


func start_vulkan_gate(root: Node) -> void:
	_root_node = root
	_vk_tick = 0
	_vk_done = false
	_g36_vk_checks = 0
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_user_temp_abs = _ensure_temp_dir()

	# 1. C1 Presenter SubViewport
	var src_img: Image = _make_presenter_test_image()
	_vk_pres_src_tex = ImageTexture.create_from_image(src_img)
	_vk_pres_vp = SubViewport.new()
	_vk_pres_vp.size = Vector2i(200, 112)
	_vk_pres_vp.disable_3d = true
	_vk_pres_vp.transparent_bg = false
	_vk_pres_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_root_node.add_child(_vk_pres_vp)

	var p_shader: Shader = load(_PresenterShaderPath) as Shader
	_vk_pres_mat = ShaderMaterial.new()
	_vk_pres_mat.shader = p_shader
	_vk_pres_mat.set_shader_parameter("presenter_mode", 0)
	_vk_pres_mat.set_shader_parameter("src_size_px", Vector2(64.0, 36.0))
	_vk_pres_mat.set_shader_parameter("dst_size_px", Vector2(200.0, 112.0))

	_vk_pres_rect = TextureRect.new()
	_vk_pres_rect.texture = _vk_pres_src_tex
	_vk_pres_rect.material = null
	_vk_pres_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_vk_pres_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_vk_pres_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_vk_pres_rect.position = Vector2.ZERO
	_vk_pres_rect.size = Vector2(200.0, 112.0)
	_vk_pres_vp.add_child(_vk_pres_rect)

	# 2. C2 + C4 Unified Terrain + Batch + Standalone + Swarm SubViewport
	_vk_scene_vp = SubViewport.new()
	_vk_scene_vp.size = Vector2i(VP_W, VP_H)
	_vk_scene_vp.disable_3d = true
	_vk_scene_vp.transparent_bg = false
	_vk_scene_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_root_node.add_child(_vk_scene_vp)

	_vk_cam = Camera2D.new()
	_vk_cam.enabled = true
	_vk_cam.position = Vector2.ZERO
	_vk_cam.zoom = Vector2.ONE
	_vk_scene_vp.add_child(_vk_cam)

	_vk_terrain = _TerrainScript.new()
	_vk_terrain.set("pixel_scale", 1.0)
	_vk_terrain.set("animate_water", false)
	_vk_terrain.set("animate_air_field", false)
	var lr_vk: Dictionary = _vk_terrain.call("load_vsmap_dict", _build_flat_map(129, 129, 4.0, 0.08))
	if not bool(lr_vk.get("ok", false)):
		push_error("G36-VK failed to load flat_slope map: %s" % str(lr_vk))
	_vk_terrain.set("sun_elev_deg", 52.0)
	_vk_scene_vp.add_child(_vk_terrain)
	_vk_terrain.set_process(false)

	_vk_batch = _BatchScript.new()
	_vk_scene_vp.add_child(_vk_batch)
	_vk_batch.call("register_swarm_asset", _vk_swarm_key, TANK_MANIFEST, {"max_instances": 4})

	_vk_tank = _StackScript.new()
	_vk_tank.set("render_backend", 1) # SINGLE_QUAD_FAST
	_vk_tank.call("load_manifest", TANK_MANIFEST)
	_vk_scene_vp.add_child(_vk_tank)
	_vk_tank.set_process(false)

	_sync_vk_scene_units(false)

	# 3. C3 clip_z_offset isolated SubViewport
	_vk_clip_vp = SubViewport.new()
	_vk_clip_vp.size = Vector2i(160, 120)
	_vk_clip_vp.disable_3d = true
	_vk_clip_vp.transparent_bg = true
	_vk_clip_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_root_node.add_child(_vk_clip_vp)

	_vk_clip_cam = Camera2D.new()
	_vk_clip_cam.enabled = true
	_vk_clip_cam.position = Vector2.ZERO
	_vk_clip_cam.zoom = Vector2(2.0, 2.0)
	_vk_clip_vp.add_child(_vk_clip_cam)

	_vk_clip_tank = _StackScript.new()
	_vk_clip_tank.set("render_backend", 1)
	_vk_clip_tank.call("load_manifest", TANK_MANIFEST)
	_vk_clip_tank.position = Vector2.ZERO
	_vk_clip_tank.set("shadow_mode", 0)
	_vk_clip_tank.set("clip_z_offset", 0.0)
	_vk_clip_tank.visible = false
	_vk_clip_vp.add_child(_vk_clip_tank)
	_vk_clip_tank.set_process(false)


func _sync_vk_scene_units(use_pose_alt: bool) -> void:
	var u_list: Array[Dictionary] = [
		{"node": _vk_tank, "world_xy": Vector2(0.0, 0.0), "unit_height_vox": 27.0, "use_pose_alt": use_pose_alt},
	]
	_vk_terrain.call("sync_sprite_stack_units", u_list, true)
	var swarm_pos: Vector3 = Vector3(52.0, 10.0, float(_vk_terrain.call("sample_height", 52.0, 10.0)))
	var swarm_specs: Dictionary = {
		_vk_swarm_key: [
			{"world_pos": swarm_pos, "yaw_deg": 45.0, "team_color": Color(0.25, 0.55, 0.95)},
		],
	}
	_vk_terrain.call("sync_batch_2d", _vk_batch, [], swarm_specs)
	if _vk_tank != null and is_instance_valid(_vk_tank):
		_vk_tank.call("_render_stack")
		_vk_tank.set_process(false)


func _dispose_vk_nodes() -> void:
	_free_sync(_vk_clip_tank)
	_vk_clip_tank = null
	_free_sync(_vk_clip_cam)
	_vk_clip_cam = null
	_free_sync(_vk_clip_vp)
	_vk_clip_vp = null

	_free_sync(_vk_tank)
	_vk_tank = null
	_free_sync(_vk_batch)
	_vk_batch = null
	_free_sync(_vk_terrain)
	_vk_terrain = null
	_free_sync(_vk_cam)
	_vk_cam = null
	_free_sync(_vk_scene_vp)
	_vk_scene_vp = null

	_free_sync(_vk_pres_rect)
	_vk_pres_rect = null
	_vk_pres_mat = null
	_vk_pres_src_tex = null
	_free_sync(_vk_pres_vp)
	_vk_pres_vp = null


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1
	if _vk_tick == 1:
		# Ensure SpriteStack2D deferred _sync_process() stays paused across deterministic captures
		if _vk_tank != null and is_instance_valid(_vk_tank):
			_vk_tank.set_process(false)
		if _vk_clip_tank != null and is_instance_valid(_vk_clip_tank):
			_vk_clip_tank.set_process(false)
		if _vk_terrain != null and is_instance_valid(_vk_terrain):
			_vk_terrain.set_process(false)
		return false

	if _vk_tick == 3:
		_vk_pres_ref_img = _vk_pres_vp.get_texture().get_image()
		_vk_pres_rect.material = _vk_pres_mat
		_vk_pres_mat.set_shader_parameter("presenter_mode", 0)
		_vk_neutral_img = _vk_scene_vp.get_texture().get_image()
		var tele: Dictionary = _vk_terrain.call("get_telemetry")
		_g36_vk_vram = int(tele.get("vram_bytes", -1))
		_g36_vk_dc = int(tele.get("draw_calls", -1))
		_vk_clip_empty_img = _vk_clip_vp.get_texture().get_image()
		_vk_clip_tank.visible = true
		_vk_clip_tank.set("clip_z_offset", 0.0)
		# Trigger temporary C2 overrides and reset right after to confirm SSIM == 1.0
		_vk_terrain.call("set_searchlights", [{
			"id": "tmp", "origin_vox": [0.0, 0.0, 20.0], "target_xy": [40.0, 0.0],
			"cone_rad": 0.3, "range_vox": 100.0, "color": [1.0, 1.0, 0.6], "intensity": 1.5,
			"behavior_mode": 0,
		}])
		_vk_terrain.call("trigger_laser_beam", Vector2(-30.0, 0.0), Vector2(30.0, 0.0), 0.5)
		_vk_terrain.set("vpl_light_steps", 8)
		_vk_terrain.call("clear_searchlights")
		_vk_terrain.call("clear_tactical_waves")
		_vk_terrain.set("vpl_light_steps", 0)
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 6:
		_vk_pres_near_img = _vk_pres_vp.get_texture().get_image()
		_vk_pres_mat.set_shader_parameter("presenter_mode", 1)
		_vk_neutral_reset_img = _vk_scene_vp.get_texture().get_image()
		_vk_clip_0_img = _vk_clip_vp.get_texture().get_image()
		_vk_clip_tank.set("clip_z_offset", 0.0)
		# Dusk unlit baseline for searchlight test
		_vk_terrain.set("sun_elev_deg", 10.0)
		_vk_terrain.set("shadow_strength", 0.72)
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 9:
		_vk_pres_sb_img = _vk_pres_vp.get_texture().get_image()
		_vk_pres_mat.set_shader_parameter("presenter_mode", 2)
		_vk_dusk_unlit_img = _vk_scene_vp.get_texture().get_image()
		_vk_clip_0_chk_img = _vk_clip_vp.get_texture().get_image()
		_vk_clip_tank.set("clip_z_offset", 12.0)
		# Strong colored SWEEP searchlight covering terrain + standalone + MultiMesh swarm
		_vk_terrain.call("set_searchlights", [{
			"id": "vk_sl", "origin_vox": [-50.0, -40.0, 30.0], "target_xy": [25.0, 5.0],
			"cone_rad": 0.45, "range_vox": 200.0, "color": [1.0, 0.85, 0.45], "intensity": 2.4,
			"behavior_mode": 1, "sweep_amp_rad": 0.6, "sweep_speed": 4.0, "phase": 0.0,
		}])
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 12:
		_vk_pres_int_img = _vk_pres_vp.get_texture().get_image()
		_vk_pres_vp.size = Vector2i(48, 27)
		_vk_pres_rect.size = Vector2(48.0, 27.0)
		_vk_pres_mat.set_shader_parameter("dst_size_px", Vector2(48.0, 27.0))
		_vk_dusk_sl_img = _vk_scene_vp.get_texture().get_image()
		_vk_live_a_img = _vk_dusk_sl_img.duplicate() as Image
		_vk_clip_12_img = _vk_clip_vp.get_texture().get_image()
		_vk_clip_tank.set("clip_z_offset", 128.0)
		# Advance sweeping searchlight for Static-Frame Liveness pair
		_vk_terrain.call("step_searchlights", 0.25)
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 15:
		_vk_pres_int_down_img = _vk_pres_vp.get_texture().get_image()
		_vk_pres_vp.size = Vector2i(192, 108)
		_vk_pres_rect.size = Vector2(192.0, 108.0)
		_vk_pres_mat.set_shader_parameter("dst_size_px", Vector2(192.0, 108.0))
		_vk_pres_mat.set_shader_parameter("presenter_mode", 3)
		_vk_live_b_img = _vk_scene_vp.get_texture().get_image()
		_vk_clip_128_img = _vk_clip_vp.get_texture().get_image()
		# FoW-safe WAVE_SONIC + WAVE_LASER test (non-overlapping: SHROUD x<-43, EXPLORED [-43,+13], VISIBLE [+40,+130])
		_vk_terrain.call("clear_searchlights")
		_vk_terrain.set("sun_elev_deg", 52.0)
		_vk_terrain.call("set_fow_enabled", true)
		_vk_terrain.call("clear_fow", 0)
		_vk_terrain.call("reveal_fow_circle", Vector2(-15.0, 0.0), 28.0, 128) # EXPLORED
		_vk_terrain.call("reveal_fow_circle", Vector2(85.0, 0.0), 45.0, 255) # VISIBLE
		_vk_terrain.call("flush_tactical_textures")
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 18:
		_vk_pres_crt_img = _vk_pres_vp.get_texture().get_image()
		_vk_fow_base_img = _vk_scene_vp.get_texture().get_image()
		_vk_terrain.call("trigger_laser_beam", Vector2(-120.0, 0.0), Vector2(120.0, 0.0), 2.5, 2.5, 7.0, Color(1.0, 0.18, 0.15))
		_vk_terrain.call("trigger_sonic_wave", Vector2(-100.0, 0.0), Vector2(1.0, 0.0), 140.0, 260.0, 18.0, 6.0, Color(0.55, 0.95, 1.0))
		for _wi in range(13):
			_vk_terrain.call("step_tactical_waves", 0.1) # Advance wave front ~182 vox into VISIBLE ramp x~82
		return false

	if _vk_tick == 21:
		_vk_fow_wave_img = _vk_scene_vp.get_texture().get_image()
		# VPL stepped lighting test (vpl=0 vs vpl=8 with colored searchlight)
		_vk_terrain.call("clear_tactical_waves")
		_vk_terrain.call("set_fow_enabled", false)
		_vk_terrain.set("sun_elev_deg", 26.0)
		_vk_terrain.set("vpl_light_steps", 0)
		_vk_terrain.call("set_searchlights", [{
			"id": "vpl_sl", "origin_vox": [-60.0, 20.0, 28.0], "target_xy": [40.0, -10.0],
			"cone_rad": 0.55, "range_vox": 220.0, "color": [1.0, 0.55, 0.25], "intensity": 1.8,
			"behavior_mode": 0,
		}])
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 24:
		_vk_vpl0_img = _vk_scene_vp.get_texture().get_image()
		_vk_terrain.set("vpl_light_steps", 8)
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 27:
		_vk_vpl8_img = _vk_scene_vp.get_texture().get_image()
		# Jumpjet AGL lift test (use_pose_alt=false vs true)
		_vk_terrain.set("vpl_light_steps", 0)
		_vk_terrain.call("clear_searchlights")
		_vk_terrain.set("sun_elev_deg", 52.0)
		_vk_tank.call("set_pose_layer", "jumpjet", Vector2(2.0, 0.0), 1.0, 0.0, 26.0, 1.0, false, false)
		_sync_vk_scene_units(false)
		return false

	if _vk_tick == 30:
		_vk_jj_ground_img = _vk_scene_vp.get_texture().get_image()
		_sync_vk_scene_units(true)
		return false

	if _vk_tick == 33:
		_vk_jj_lift_img = _vk_scene_vp.get_texture().get_image()
		# Evaluate all live Vulkan assertions

		# C1 Presenter assertions
		var near_diff: int = _count_diff_pixels(_vk_pres_ref_img, _vk_pres_near_img, Rect2i(), 0.005)
		_chk(assert_cb, near_diff == 0, "G36-VK C1 nearest mode diff=%d != 0" % near_diff, true)
		var lb_c: Color = _vk_pres_int_img.get_pixel(0, 0)
		_chk(assert_cb, lb_c.r < 0.12 and lb_c.g < 0.12 and lb_c.b < 0.14,
			"G36-VK C1 integer mode missing letterbox bars: %s" % str(lb_c), true)
		var down_c: Color = _vk_pres_int_down_img.get_pixel(2, 2)
		_chk(assert_cb, maxf(maxf(down_c.r, down_c.g), down_c.b) > 0.3,
			"G36-VK C1 integer downscale collapsed to black: %s" % str(down_c), true)
		var crt_diff: int = _count_diff_pixels(_vk_pres_sb_img.get_region(Rect2i(4, 2, 192, 108)), _vk_pres_crt_img, Rect2i(), 0.01)
		_chk(assert_cb, crt_diff > 100, "G36-VK C1 crt_subtle scanlines did not modulate image (diff=%d)" % crt_diff, true)

		# C2 Neutral SSIM + Searchlight + FoW Waves + VPL
		_g36_vk_neutral_ssim = _compute_ssim_rgb(_vk_neutral_img, _vk_neutral_reset_img)
		_chk(assert_cb, _g36_vk_neutral_ssim >= 0.999999, "G36-VK C2 neutral SSIM=%.6f < 1.0" % _g36_vk_neutral_ssim, true)
		_chk(assert_cb, _g36_vk_dc == 1 and _g36_vk_vram == EXPECTED_VRAM_BASE,
			"G36-VK C2 DC=%d VRAM=%d" % [_g36_vk_dc, _g36_vk_vram], true)

		_g36_vk_sl_diff_px = _count_diff_pixels(_vk_dusk_unlit_img, _vk_dusk_sl_img, Rect2i(), 0.04)
		_chk(assert_cb, _g36_vk_sl_diff_px > 200, "G36-VK C2 searchlight failed to illuminate scene: diff_px=%d" % _g36_vk_sl_diff_px, true)

		var vp_sz := Vector2(float(VP_W), float(VP_H))
		var p_shroud: Vector2i = _world_to_vp_px(_vk_terrain, _vk_cam, Vector3(-95.0, 0.0, float(_vk_terrain.call("sample_height", -95.0, 0.0))), vp_sz)
		var p_expl: Vector2i = _world_to_vp_px(_vk_terrain, _vk_cam, Vector3(-15.0, 0.0, float(_vk_terrain.call("sample_height", -15.0, 0.0))), vp_sz)
		var p_vis: Vector2i = _world_to_vp_px(_vk_terrain, _vk_cam, Vector3(85.0, 0.0, float(_vk_terrain.call("sample_height", 85.0, 0.0))), vp_sz)
		_g36_vk_wave_shroud_leak = _count_diff_pixels(_vk_fow_base_img, _vk_fow_wave_img, Rect2i(p_shroud.x - 10, p_shroud.y - 10, 20, 20), 0.03)
		_g36_vk_wave_explored_leak = _count_diff_pixels(_vk_fow_base_img, _vk_fow_wave_img, Rect2i(p_expl.x - 10, p_expl.y - 10, 20, 20), 0.03)
		_g36_vk_wave_vis_px = _count_diff_pixels(_vk_fow_base_img, _vk_fow_wave_img, Rect2i(p_vis.x - 24, p_vis.y - 16, 48, 32), 0.03)
		_chk(assert_cb, _g36_vk_wave_shroud_leak == 0 and _g36_vk_wave_explored_leak == 0 and _g36_vk_wave_vis_px > 20,
			"G36-VK C2 FoW wave leak/vis failed: shroud=%d explored=%d vis=%d" % [
				_g36_vk_wave_shroud_leak, _g36_vk_wave_explored_leak, _g36_vk_wave_vis_px,
			], true)

		_g36_vk_vpl_diff_px = _count_diff_pixels(_vk_vpl0_img, _vk_vpl8_img, Rect2i(), 0.015)
		var st0: float = _local_stipple_score(_vk_vpl0_img, Rect2i(100, 60, 120, 60))
		var st8: float = _local_stipple_score(_vk_vpl8_img, Rect2i(100, 60, 120, 60))
		var c_vpl8: Color = _vk_vpl8_img.get_pixel(160, 90)
		_chk(assert_cb, _g36_vk_vpl_diff_px > 100 and st8 <= st0 + 0.02 and (c_vpl8.r >= c_vpl8.b),
			"G36-VK C2 vpl_light_steps=8 failed: diff=%d st0=%.4f st8=%.4f" % [_g36_vk_vpl_diff_px, st0, st8], true)

		# C3 clip_z_offset & Jumpjet AGL lift
		var clip0_diff: int = _count_diff_pixels(_vk_clip_0_img, _vk_clip_0_chk_img, Rect2i(), 0.005)
		_g36_vk_clip12_diff_px = _count_diff_pixels(_vk_clip_0_img, _vk_clip_12_img, Rect2i(), 0.02)
		_g36_vk_clip128_vis_px = _count_diff_pixels(_vk_clip_empty_img, _vk_clip_128_img, Rect2i(), 0.01)
		_chk(assert_cb, clip0_diff == 0 and _g36_vk_clip12_diff_px > 40 and _g36_vk_clip128_vis_px == 0,
			"G36-VK C3 clip_z_offset failed: clip0=%d clip12=%d clip128=%d" % [clip0_diff, _g36_vk_clip12_diff_px, _g36_vk_clip128_vis_px], true)

		_g36_vk_jj_lift_diff_px = _count_diff_pixels(_vk_jj_ground_img, _vk_jj_lift_img, Rect2i(), 0.02)
		_chk(assert_cb, _g36_vk_jj_lift_diff_px > 40,
			"G36-VK C3 Jumpjet AGL lift diff_px=%d <= 40" % _g36_vk_jj_lift_diff_px, true)

		# C4 Static-Frame Liveness (conformance_v170.json min_luma_delta_u8=4, min_changed_pixel_ratio=0.002)
		_g36_vk_liveness_ratio = _compute_liveness_ratio(_vk_live_a_img, _vk_live_b_img, _conf_min_luma_u8)
		var live_same_ratio: float = _compute_liveness_ratio(_vk_live_a_img, _vk_live_a_img, _conf_min_luma_u8)
		_chk(assert_cb, _g36_vk_liveness_ratio >= _conf_min_changed_ratio and live_same_ratio == 0.0,
			"G36-VK C4 static-frame liveness failed: live=%.5f same=%.5f" % [_g36_vk_liveness_ratio, live_same_ratio], true)

		_dispose_vk_nodes()
		_rm_dir_recursive(_user_temp_abs)
		_g36_vk_orphans_delta = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _vk_orphans_before)
		_chk(assert_cb, _g36_vk_orphans_delta == 0, "G36-VK orphan delta=%d" % _g36_vk_orphans_delta, true)

		_g36_vk_ok = (
			near_diff == 0
			and _g36_vk_neutral_ssim >= 0.999999
			and _g36_vk_dc == 1
			and _g36_vk_vram == EXPECTED_VRAM_BASE
			and _g36_vk_sl_diff_px > 200
			and _g36_vk_wave_shroud_leak == 0
			and _g36_vk_wave_explored_leak == 0
			and _g36_vk_wave_vis_px > 20
			and _g36_vk_vpl_diff_px > 100
			and _g36_vk_clip12_diff_px > 40
			and _g36_vk_clip128_vis_px == 0
			and _g36_vk_jj_lift_diff_px > 40
			and _g36_vk_liveness_ratio >= _conf_min_changed_ratio
			and _g36_vk_orphans_delta == 0
		)
		print("PASS G36-VK-V170: checks=%d ssim=%.6f dc=%d vram=%d sl_px=%d wave=(sh=%d,ex=%d,vis=%d) vpl_px=%d clip12=%d clip128=%d jj_px=%d live=%.4f | orphans_delta=%d" % [
			_g36_vk_checks, _g36_vk_neutral_ssim, _g36_vk_dc, _g36_vk_vram, _g36_vk_sl_diff_px,
			_g36_vk_wave_shroud_leak, _g36_vk_wave_explored_leak, _g36_vk_wave_vis_px,
			_g36_vk_vpl_diff_px, _g36_vk_clip12_diff_px, _g36_vk_clip128_vis_px,
			_g36_vk_jj_lift_diff_px, _g36_vk_liveness_ratio, _g36_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func get_handover_metrics() -> Dictionary:
	return {
		"lockstep_hash": _g36_lockstep_hash,
		"g36_cpu_ok": _g36_cpu_ok,
		"g36_cpu_checks": _g36_cpu_checks,
		"g36_cpu_orphans_delta": _g36_cpu_orphans_delta,
		"g36_vk_ok": _g36_vk_ok,
		"g36_vk_checks": _g36_vk_checks,
		"g36_vk_vram": _g36_vk_vram,
		"g36_vk_dc": _g36_vk_dc,
		"g36_vk_neutral_ssim": _g36_vk_neutral_ssim,
		"g36_vk_sl_diff_px": _g36_vk_sl_diff_px,
		"g36_vk_wave_vis_px": _g36_vk_wave_vis_px,
		"g36_vk_wave_shroud_leak": _g36_vk_wave_shroud_leak,
		"g36_vk_wave_explored_leak": _g36_vk_wave_explored_leak,
		"g36_vk_vpl_diff_px": _g36_vk_vpl_diff_px,
		"g36_vk_clip12_diff_px": _g36_vk_clip12_diff_px,
		"g36_vk_clip128_vis_px": _g36_vk_clip128_vis_px,
		"g36_vk_jj_lift_diff_px": _g36_vk_jj_lift_diff_px,
		"g36_vk_liveness_ratio": _g36_vk_liveness_ratio,
		"g36_vk_orphans_delta": _g36_vk_orphans_delta,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_vk_pres_ref_img = null
	_vk_pres_near_img = null
	_vk_pres_sb_img = null
	_vk_pres_int_img = null
	_vk_pres_int_down_img = null
	_vk_pres_crt_img = null
	_vk_neutral_img = null
	_vk_neutral_reset_img = null
	_vk_dusk_unlit_img = null
	_vk_dusk_sl_img = null
	_vk_fow_base_img = null
	_vk_fow_wave_img = null
	_vk_vpl0_img = null
	_vk_vpl8_img = null
	_vk_vpl0_pal_img = null
	_vk_vpl0_pal_chk_img = null
	_vk_live_a_img = null
	_vk_live_b_img = null
	_vk_clip_empty_img = null
	_vk_clip_0_img = null
	_vk_clip_0_chk_img = null
	_vk_clip_12_img = null
	_vk_clip_128_img = null
	_vk_jj_ground_img = null
	_vk_jj_lift_img = null
	if _user_temp_abs.is_empty():
		_user_temp_abs = ProjectSettings.globalize_path(USER_TEMP_REL)
	_rm_dir_recursive(_user_temp_abs)
	_root_node = null
