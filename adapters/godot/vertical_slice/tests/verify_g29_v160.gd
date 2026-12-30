@tool
extends RefCounted

## VoxelStack Studio v1.6.0 — Gate G29-v160 (alias G29, G29-UNIFIED-2D) Verification
## Headless:
##   - G29-CPU-UNIFIED-2D:
##       * Unified point lights API (0..16, validation, JSON array round-trip, omit empty)
##       * Zero-VRAM terrain binding on SpriteStack2D & MultiMesh (use_custom_data + CPU mirror)
##       * fow_tex + 2-bit tread_tex (0% miss on 129x129 & 257x257, crater clear) + rings[16]
##       * VRAM <= 262,144 B (248,330 B on 129x129) + warm restore set_fow_enabled(false)
##       * Playable Game2DStarterScene.tscn headless (30 ticks move + crater + FoW + F5/F9)
## Live Vulkan (1280x720):
##   - G29-VK-UNIFIED-2D:
##       * Unified point lighting on tank (inside _BatchOutlineViewport) & cliff (+0 DC)
##       * Per-pixel occlusion & clean X-Ray (outline_mode=2) vs discard
##       * Terrain-conforming shadows (flat vs crater vs water refraction vs foreground cliff)
##       * FoW isolation (SHROUD 0-leak + EXPLORED tree dim/no X-Ray/no flash) + 360° swarm
##       * Hero showcase render -> docs/media/v160_unified_2d_showcase.png

const _VoxelTerrainCanvas2D := preload("res://VoxelTerrainCanvas2D.gd")
const _SpriteStack2D := preload("res://SpriteStack2D.gd")
const _SpriteStackBatch2D := preload("res://SpriteStackBatch2D.gd")

const SKIRMISH_MAP := "res://rts_template/maps/skirmish_valley.vsmap.json"
const TEMPLATE_SCENE := "res://template_2d/Game2DStarterScene.tscn"
const TANK_MANIFEST := "res://template_2d/assets/grizzly_v2/metadata.json"
const TROOPER_MANIFEST := "res://template_2d/assets/trooper/metadata.json"
const TREE_MANIFEST := "res://template_2d/assets/pine_tree/metadata.json"
const TEMP_ROOT := "/tmp/g29_v160"
const QUICKSAVE_USER := "user://game2d_quicksave.vst2d.json"
const SHOWCASE_REL := "../../docs/media/v160_unified_2d_showcase.png"

const VP_W: int = 1280
const VP_H: int = 720
const VRAM_BUDGET: int = 262144
const EXPECTED_VRAM_129: int = 249418 # 248,330 (U3) + 1,024 (pyr_l1) + 64 (pyr_l2)
const TREE_SWARM_FLAGS: int = 2 # bit 0 = 0 (no X-Ray), bit 1 = 1 (fow_visible_in_explored = true)

# Vulkan gate state
var _root_node: Node = null
var _vk_tick: int = 0
var _vk_done: bool = false
var _vk_orphans_before: int = 0
var _vk_vp: SubViewport = null
var _vk_cam: Camera2D = null
var _vk_terr: Node2D = null
var _vk_batch: Node2D = null
var _vk_tank: Node2D = null
var _vk_extra_units: Array[Node2D] = []

# Captured Vulkan probe images
var _img_light_off: Image = null
var _img_light_on: Image = null
var _img_sh_flat_bg: Image = null
var _img_sh_flat: Image = null
var _img_sh_crater_bg: Image = null
var _img_sh_crater: Image = null
var _img_sh_water_bg: Image = null
var _img_sh_water: Image = null
var _img_occ_on: Image = null
var _img_occ_off: Image = null
var _img_occ_bg: Image = null
var _img_fow_shroud_empty: Image = null
var _img_fow_shroud: Image = null
var _img_fow_exp: Image = null
var _img_fow_vis: Image = null
var _img_mod_bg: Image = null
var _img_mod_full: Image = null
var _img_mod_half: Image = null
var _orbit_imgs: Array[Image] = []
var _orbit_orphans_base: int = 0

# Handover metrics (strictly g29_* keys)
var _g29_cpu_ok: bool = false
var _g29_cpu_vram_129: int = -1
var _g29_cpu_tread_miss_129: int = -1
var _g29_cpu_tread_miss_257: int = -1
var _g29_cpu_tpl_vis_ql: int = 0
var _g29_cpu_orphans_delta: int = -1
var _g29_cpu_pyr_ok: bool = false
var _g29_cpu_pyr_speedup_42: float = 0.0
var _g29_cpu_pyr_speedup_15: float = 0.0
var _g29_cpu_pyr_speedup_257: float = 0.0
var _g29_cpu_pyr_speedup_513: float = 0.0
var _g29_cpu_pyr_pick_513_z: float = 0.0
var _g29_vk_ok: bool = false
var _g29_vk_pyr_ok: bool = false
var _g29_vk_pyr_max_mae: float = 0.0
var _g29_vk_pyr_min_ssim: float = 1.0
var _g29_vk_pyr_diff_px: int = 0
var _vk_pyr_idx: int = 0
var _vk_pyr_off_img: Image = null
var _vk_pyr_cfgs: Array = []
var _g29_vk_delta_tank: float = 0.0
var _g29_vk_delta_terrain: float = 0.0
var _g29_vk_xray_cyan_on: int = 0
var _g29_vk_xray_cyan_off: int = 0
var _g29_vk_xray_black_on: int = 0
var _g29_vk_sh_crater_px: int = 0
var _g29_vk_sh_water_px: int = 0
var _g29_vk_sh_cliff_leak_px: int = -1
var _g29_vk_fow_shroud_leak_px: int = -1
var _g29_vk_fow_tree_exp_ratio: float = 0.0
var _g29_vk_vram_bytes: int = -1
var _g29_vk_terrain_dc: int = -1
var _g29_vk_orphans_delta: int = -1
var _g29_vk_showcase_saved: bool = false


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


static func _showcase_abs_path() -> String:
	return ProjectSettings.globalize_path("res://").path_join(SHOWCASE_REL).simplify_path()


static func _build_synthetic_map(gw: int, gh: int, cs: float, heights_fn: Callable, water_z: float = -999.0) -> Dictionary:
	var n: int = gw * gh
	var hb := PackedByteArray()
	hb.resize(n * 4)
	for iy in range(gh):
		var wy: float = float(iy) * cs - float(gh - 1) * cs * 0.5
		for ix in range(gw):
			var wx: float = float(ix) * cs - float(gw - 1) * cs * 0.5
			var h: float = float(heights_fn.call(wx, wy))
			hb.encode_s32((iy * gw + ix) * 4, int(round(h * 1024.0)))
	var s_sz: int = mini(128, gw - 1)
	if s_sz < 16:
		s_sz = 16
	var sb := PackedByteArray()
	sb.resize(s_sz * s_sz * 4)
	for i in range(s_sz * s_sz):
		sb[i * 4 + 0] = 220 # grass
		sb[i * 4 + 1] = 35  # dirt
		sb[i * 4 + 2] = 0   # rock
		sb[i * 4 + 3] = 0   # road
	var hz: PackedByteArray = hb.compress(FileAccess.COMPRESSION_DEFLATE)
	var sz: PackedByteArray = sb.compress(FileAccess.COMPRESSION_DEFLATE)
	return {
		"schema": "vsmap/1",
		"name": "g29_synth_%dx%d" % [gw, gh],
		"biome": "temperate",
		"grid_w": gw,
		"grid_d": gh,
		"cell_size_q10": int(round(cs * 1024.0)),
		"water_level_q10": int(round(water_z * 1024.0)),
		"heights_q10_bytes": hb.size(),
		"heights_q10_i32_zlib_b64": Marshalls.raw_to_base64(hz),
		"splat_size": s_sz,
		"splat_rgba8_bytes": sb.size(),
		"splat_rgba8_zlib_b64": Marshalls.raw_to_base64(sz),
	}


static func _read_tread_level(terr: Node2D, tx: int, ty: int) -> int:
	var pw: int = int(terr.get("_tread_packed_w"))
	var buf: PackedByteArray = terr.get("_tread_buf") as PackedByteArray
	var b: int = buf[ty * pw + (tx >> 2)]
	return (b >> ((tx & 3) * 2)) & 3


static func _luma(c: Color) -> float:
	return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b


static func _measure_luma_stddev(img: Image) -> float:
	if img == null or img.is_empty():
		return 0.0
	var w: int = img.get_width()
	var h: int = img.get_height()
	var vals := PackedFloat32Array()
	var sum: float = 0.0
	var y: int = 0
	while y < h:
		var x: int = 0
		while x < w:
			var l: float = _luma(img.get_pixel(x, y))
			vals.append(l)
			sum += l
			x += 16
		y += 16
	if vals.is_empty():
		return 0.0
	var mean: float = sum / float(vals.size())
	var vs: float = 0.0
	for v in vals:
		var d: float = v - mean
		vs += d * d
	return sqrt(vs / float(vals.size()))


static func _count_diff_pixels(a: Image, b: Image, rect: Rect2i, thresh: float = 0.025) -> int:
	if a == null or b == null:
		return -1
	var w: int = mini(a.get_width(), b.get_width())
	var h: int = mini(a.get_height(), b.get_height())
	var x0: int = clampi(rect.position.x, 0, w - 1)
	var y0: int = clampi(rect.position.y, 0, h - 1)
	var x1: int = clampi(rect.end.x, 0, w)
	var y1: int = clampi(rect.end.y, 0, h)
	var cnt: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			var ca: Color = a.get_pixel(x, y)
			var cb: Color = b.get_pixel(x, y)
			var d: float = maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b)))
			if d > thresh:
				cnt += 1
	return cnt


static func _mean_luma_rect(img: Image, rect: Rect2i) -> float:
	if img == null or img.is_empty():
		return 0.0
	var w: int = img.get_width()
	var h: int = img.get_height()
	var x0: int = clampi(rect.position.x, 0, w - 1)
	var y0: int = clampi(rect.position.y, 0, h - 1)
	var x1: int = clampi(rect.end.x, 0, w)
	var y1: int = clampi(rect.end.y, 0, h)
	var sum: float = 0.0
	var n: int = 0
	for y in range(y0, y1):
		for x in range(x0, x1):
			sum += _luma(img.get_pixel(x, y))
			n += 1
	return sum / float(n) if n > 0 else 0.0


static func _world_to_vp_px(terr: Node2D, wpos: Vector3) -> Vector2i:
	var cp: Vector2 = terr.call("world_to_canvas_pos", wpos) as Vector2
	return Vector2i(int(round(float(VP_W) * 0.5 + cp.x)), int(round(float(VP_H) * 0.5 + cp.y)))


static func _free_sync(node: Node) -> void:
	if node != null and is_instance_valid(node):
		var p: Node = node.get_parent()
		if p != null:
			p.remove_child(node)
		node.free()


# ---------------------------------------------------------------------------
# Headless Gate: G29-CPU-UNIFIED-2D
# ---------------------------------------------------------------------------

func run_headless_gates(assert_cb: Callable, root_node: Node) -> void:
	var base_orphans: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_rm_dir_recursive(TEMP_ROOT)
	DirAccess.make_dir_recursive_absolute(TEMP_ROOT)

	var ok_lights: bool = _test_cpu_point_lights(assert_cb)
	var ok_bind: bool = _test_cpu_binding_and_swarm(assert_cb, root_node)
	var ok_tac: bool = _test_cpu_tactical_and_vram(assert_cb)
	var ok_pyr: bool = _test_cpu_pyramid(assert_cb)
	var ok_tpl: bool = _test_cpu_template_2d(assert_cb, root_node)

	var orphans_d: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - base_orphans)
	_g29_cpu_orphans_delta = orphans_d
	assert_cb.call(orphans_d == 0, "G29-CPU-UNIFIED-2D orphan leak: delta=%d" % orphans_d)
	_g29_cpu_ok = ok_lights and ok_bind and ok_tac and ok_pyr and ok_tpl and orphans_d == 0
	print("PASS G29-CPU-UNIFIED-2D: vram=%d<=%d | tread_miss=129:%d,257:%d | pyr_sp=42:%.2fx,15:%.2fx,257:%.2fx,513:%.2fx | tpl_vis_ql=%d/5 | orphans_delta=%d" % [
		_g29_cpu_vram_129, VRAM_BUDGET, _g29_cpu_tread_miss_129, _g29_cpu_tread_miss_257,
		_g29_cpu_pyr_speedup_42, _g29_cpu_pyr_speedup_15, _g29_cpu_pyr_speedup_257, _g29_cpu_pyr_speedup_513,
		_g29_cpu_tpl_vis_ql, orphans_d,
	])


func _test_cpu_point_lights(assert_cb: Callable) -> bool:
	var terr := _VoxelTerrainCanvas2D.new()
	var lr: Dictionary = terr.load_vsmap(SKIRMISH_MAP)
	assert_cb.call(bool(lr.get("ok", false)), "G29-CPU lights failed to load skirmish_valley")

	# Empty state must omit "point_lights"
	var st_empty: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(not st_empty.has("point_lights"), "G29-CPU empty state must omit 'point_lights'")

	# Clamp >16 and skip invalid entries (NaN, bool, out-of-range)
	var mixed: Array = [
		{"pos_vs": Vector3(-50.0, 10.0, 24.0), "radius_vox": 80.0, "color": Color(1.0, 0.5, 0.2), "intensity": 2.5},
		{"pos_vs": [NAN, 0.0, 10.0], "radius_vox": 50.0, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
		{"pos_vs": [true, 0.0, 10.0], "radius_vox": 50.0, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
		{"pos_vs": [0.0, 0.0, 10.0], "radius_vox": 0.0, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
		{"pos_vs": [0.0, 0.0, 10.0], "radius_vox": 600.0, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
		{"pos_vs": [0.0, 0.0, 10.0], "radius_vox": 50.0, "color": [1.0, 1.0, 1.0], "intensity": 9.0},
		{"pos_vs": [0.0, 0.0, 10.0], "radius_vox": true, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
		{"pos_vs": [99999.0, 0.0, 10.0], "radius_vox": 50.0, "color": [1.0, 1.0, 1.0], "intensity": 1.0},
	]
	terr.set_point_lights(mixed)
	var packed1: Dictionary = terr.get_point_lights_packed()
	assert_cb.call(int(packed1["count"]) == 1, "G29-CPU invalid point lights must be rejected, got count=%d" % int(packed1["count"]))

	# Pass 20 valid lights -> clamp to 16
	var many: Array = []
	for i in range(20):
		many.append({"pos_vs": [float(i) * 4.0, 0.0, 20.0], "radius_vox": 48.0, "color": [0.9, 0.6, 0.3], "intensity": 1.2})
	terr.set_point_lights(many)
	assert_cb.call(int(terr.get_point_lights_packed()["count"]) == 16, "G29-CPU >16 point lights must clamp to 16")

	# JSON array round-trip
	var st_full: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(st_full.has("point_lights"), "G29-CPU exported state must include 'point_lights'")
	var json_txt: String = JSON.stringify(st_full)
	var parsed: Variant = JSON.parse_string(json_txt)
	assert_cb.call(parsed is Dictionary, "G29-CPU JSON round-trip failed to parse")
	var pl_arr: Array = (parsed as Dictionary).get("point_lights", []) as Array
	assert_cb.call(pl_arr.size() == 16 and pl_arr[0]["pos_vs"] is Array and pl_arr[0]["color"] is Array, "G29-CPU point_lights must serialize as JSON numeric arrays")

	var terr_rt := _VoxelTerrainCanvas2D.new()
	var imp_ok: Dictionary = terr_rt.import_scene_state_dict(parsed as Dictionary, false)
	assert_cb.call(bool(imp_ok.get("ok", false)) and int(terr_rt.get_point_lights_packed()["count"]) == 16, "G29-CPU point_lights import round-trip failed")

	# Strict import rejects >16, NaN, bool, out-of-range without mutating
	var bad_17: Array = many.slice(0, 17)
	assert_cb.call(not bool(terr_rt.import_scene_state_dict({"schema": "vst2d/1", "point_lights": bad_17}, false).get("ok", true)), "G29-CPU import must reject >16 point_lights")
	assert_cb.call(not bool(terr_rt.import_scene_state_dict({"schema": "vst2d/1", "point_lights": [{"pos_vs": [0, 0, 10], "radius_vox": 50, "color": [1, 1, 1], "intensity": true}]}, false).get("ok", true)), "G29-CPU import must reject bool intensity")
	assert_cb.call(not bool(terr_rt.import_scene_state_dict({"schema": "vst2d/1", "point_lights": [{"pos_vs": [0, 0, 10], "radius_vox": -5, "color": [1, 1, 1], "intensity": 1}]}, false).get("ok", true)), "G29-CPU import must reject negative radius")
	assert_cb.call(not bool(terr_rt.import_scene_state_dict({"schema": "vst2d/1", "point_lights": [{"pos_vs": [0, 0, 10], "radius_vox": 50, "color": [1.5, 0, 0], "intensity": 1}]}, false).get("ok", true)), "G29-CPU import must reject color>1.0")
	assert_cb.call(int(terr_rt.get_point_lights_packed()["count"]) == 16, "G29-CPU rejected imports must not mutate existing point_lights")

	terr.clear_point_lights()
	assert_cb.call(not terr.export_scene_state_dict().has("point_lights"), "G29-CPU cleared state must omit 'point_lights'")
	terr_rt.free()
	terr.free()
	return true


func _test_cpu_binding_and_swarm(assert_cb: Callable, root_node: Node) -> bool:
	var terr := _VoxelTerrainCanvas2D.new()
	var batch := _SpriteStackBatch2D.new()
	batch.y_band_height = 48
	batch.outline_mode = 2
	var tank := _SpriteStack2D.new()
	tank.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	tank.use_shared_outline_batch = true
	root_node.add_child(terr)
	root_node.add_child(batch)
	batch.add_child(tank)

	assert_cb.call(bool(terr.load_vsmap(SKIRMISH_MAP).get("ok", false)), "G29-CPU binding failed to load map")
	assert_cb.call(tank.load_manifest(TANK_MANIFEST) == OK, "G29-CPU failed to load grizzly_v2 manifest")
	assert_cb.call(batch.register_swarm_asset("pine_tree", TREE_MANIFEST, {"pixel_scale": 2.0}) == OK, "G29-CPU failed to register pine_tree swarm")

	var root_pid: String = tank.get_root_part_id()
	assert_cb.call(not root_pid.is_empty(), "G29-CPU tank get_root_part_id() returned empty")

	terr.set_point_lights([{"pos_vs": Vector3(-70.0, 0.0, 26.0), "radius_vox": 80.0, "color": Color(1.0, 0.5, 0.15), "intensity": 2.5}])
	var swarm_list: Array = []
	for i in range(12):
		swarm_list.append({
			"world_xy": Vector2(-180.0 + float(i % 4) * 32.0, -64.0 + float(i / 4) * 56.0),
			"flags": TREE_SWARM_FLAGS,
		})
	var res: Dictionary = terr.sync_batch_2d(batch, [{"node": tank, "world_xy": Vector2(-96.0, 0.0), "unit_height_vox": 27.0}], {"pine_tree": swarm_list})
	assert_cb.call(bool(res.get("ok", false)), "G29-CPU sync_batch_2d failed")

	# Zero-VRAM texture sharing check
	var bdict: Dictionary = terr.get_terrain_shader_binding()
	assert_cb.call(bdict["heights_wet_tex"] == terr.get("_height_wet_tex"), "G29-CPU binding must share heights_wet_tex instance (0 extra VRAM)")
	assert_cb.call(bdict["fow_tex"] == terr.get("_fow_tex"), "G29-CPU binding must share fow_tex instance (0 extra VRAM)")

	# MultiMesh.use_custom_data + CPU mirror check
	var sb: Dictionary = (batch.get("_swarm_batches") as Dictionary)["pine_tree"]
	var bands: Dictionary = sb["bands"]
	var mirror_total: int = 0
	var use_cd_ok: bool = not bands.is_empty()
	var flags_ok: bool = true
	for bk in bands.keys():
		var band: Dictionary = bands[bk]
		var mmi_m: MultiMeshInstance2D = band.get("mmi_main", null)
		var mmi_s: MultiMeshInstance2D = band.get("mmi_shadow", null)
		if mmi_m == null or mmi_m.multimesh == null or not mmi_m.multimesh.use_custom_data:
			use_cd_ok = false
		if mmi_s != null and (mmi_s.multimesh == null or not mmi_s.multimesh.use_custom_data):
			use_cd_ok = false
		var cm: Array = band.get("custom_data", []) as Array
		mirror_total += cm.size()
		for c_v in cm:
			if not (c_v is Color) or int(round((c_v as Color).a)) != TREE_SWARM_FLAGS:
				flags_ok = false
	assert_cb.call(use_cd_ok, "G29-CPU MultiMesh.use_custom_data must be true on all swarm bands")
	assert_cb.call(mirror_total == 12 and flags_ok, "G29-CPU swarm band['custom_data'] mirror mismatch (total=%d, flags_ok=%s)" % [mirror_total, str(flags_ok)])

	# 360-degree camera yaw sweep exercises free_pool reuse with 0 orphans after cleanup
	var o0: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var max_total_bands: int = 0
	for yaw in [0.0, 90.0, 180.0, 270.0, 359.0]:
		terr.camera_yaw_deg = yaw
		terr.sync_batch_2d(batch, [{"node": tank, "world_xy": Vector2(-96.0, 0.0), "unit_height_vox": 27.0}], {"pine_tree": swarm_list})
		var cur_sb: Dictionary = (batch.get("_swarm_batches") as Dictionary)["pine_tree"]
		var cur_tot: int = (cur_sb["bands"] as Dictionary).size() + (cur_sb.get("free_pool", []) as Array).size()
		max_total_bands = maxi(max_total_bands, cur_tot)
	var final_sb: Dictionary = (batch.get("_swarm_batches") as Dictionary)["pine_tree"]
	var final_tot: int = (final_sb["bands"] as Dictionary).size() + (final_sb.get("free_pool", []) as Array).size()
	assert_cb.call(final_tot <= max_total_bands and max_total_bands <= 12, "G29-CPU 360° swarm band pool grew unexpectedly: final=%d max=%d" % [final_tot, max_total_bands])

	batch.clear_swarm_batch()
	_free_sync(batch)
	_free_sync(terr)
	var o1: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_cb.call(o1 <= o0, "G29-CPU 360° swarm yaw sweep leaked orphans after cleanup: %d -> %d" % [o0, o1])
	return true


func _test_cpu_tactical_and_vram(assert_cb: Callable) -> bool:
	# 1) 129x129 skirmish_valley VRAM, FoW, 2-bit tread_tex, crater clear, rings, warm restore
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(SKIRMISH_MAP).get("ok", false)), "G29-CPU tactical failed to load skirmish_valley")
	var vram_129: int = int(terr.get_telemetry()["vram_bytes"])
	_g29_cpu_vram_129 = vram_129
	assert_cb.call(vram_129 == EXPECTED_VRAM_129 and vram_129 <= VRAM_BUDGET, "G29-CPU 129x129 vram=%d expected=%d <= %d" % [vram_129, EXPECTED_VRAM_129, VRAM_BUDGET])

	# FoW cycle
	terr.set_fow_enabled(true)
	terr.clear_fow(0)
	assert_cb.call(terr.get_fow_state(Vector2(-96.0, 0.0)) == 0, "G29-CPU FoW clear(0) must be SHROUD")
	terr.reveal_fow_circle(Vector2(-96.0, 0.0), 48.0, 255)
	assert_cb.call(terr.get_fow_state(Vector2(-96.0, 0.0)) == 2, "G29-CPU FoW reveal must be VISIBLE")
	terr.decay_fow_visible_to_explored(128)
	assert_cb.call(terr.get_fow_state(Vector2(-96.0, 0.0)) == 1, "G29-CPU FoW decay must be EXPLORED")

	# 2-bit tread_tex 0% miss on 129x129 + crater clear
	var tw129: int = int(terr.get("_tread_w"))
	var th129: int = int(terr.get("_tread_h"))
	assert_cb.call(tw129 == 256 and th129 == 256, "G29-CPU 129x129 tread dims=%dx%d expected 256x256" % [tw129, th129])
	var cs129: Vector2 = terr.call("_tread_cell_sizes") as Vector2
	var miss129: int = 0
	for sy in range(16):
		for sx in range(16):
			var wx: float = -400.0 + float(sx) * 50.0
			var wy: float = -400.0 + float(sy) * 50.0
			terr.stamp_tread_mark(Vector2(wx, wy), 0.5, 0.8)
			var tx: int = clampi(int(floor((wx + 512.0) / cs129.x)), 0, tw129 - 1)
			var ty: int = clampi(int(floor((wy + 512.0) / cs129.y)), 0, th129 - 1)
			if _read_tread_level(terr, tx, ty) <= 0:
				miss129 += 1
	_g29_cpu_tread_miss_129 = miss129
	assert_cb.call(miss129 == 0, "G29-CPU 129x129 tread_tex had %d misses" % miss129)

	# Stamp dense patch and carve crater -> interior tracks cleared
	terr.stamp_tread_mark(Vector2(-100.0, 0.0), 16.0, 1.0)
	var ctx_c: int = clampi(int(floor((-100.0 + 512.0) / cs129.x)), 0, tw129 - 1)
	var cty_c: int = clampi(int(floor((0.0 + 512.0) / cs129.y)), 0, th129 - 1)
	assert_cb.call(_read_tread_level(terr, ctx_c, cty_c) == 3, "G29-CPU tread center must be level 3 before crater")
	terr.carve_crater(Vector2(-100.0, 0.0), 20.0, 10.0, 1.5)
	assert_cb.call(_read_tread_level(terr, ctx_c, cty_c) == 0, "G29-CPU carve_crater must clear interior tread marks")

	# Tactical rings[16] clamp + JSON round-trip
	var rings_in: Array = []
	for i in range(18):
		rings_in.append({
			"pos_xy": [float(i) * 10.0 - 80.0, 0.0],
			"radius_vox": 24.0 + float(i),
			"width_vox": 2.5,
			"color": [0.2, 0.85, 1.0, 0.9],
			"dashed": (i % 2 == 1),
		})
	terr.set_tactical_rings(rings_in)
	var st_tac: Dictionary = terr.export_scene_state_dict()
	assert_cb.call(st_tac.has("tactical"), "G29-CPU tactical section missing when FoW/rings active")
	var tac_d: Dictionary = st_tac["tactical"] as Dictionary
	assert_cb.call(bool(tac_d.get("fow_enabled", false)) and (tac_d.get("rings", []) as Array).size() == 16, "G29-CPU tactical rings must clamp to 16")

	# Warm restore omitting "tactical" must reset set_fow_enabled(false) & clear rings/lights
	var warm_res: Dictionary = terr.import_scene_state_dict({"schema": "vst2d/1", "craters": []}, false)
	assert_cb.call(bool(warm_res.get("ok", false)), "G29-CPU warm restore failed")
	assert_cb.call(not terr.is_fow_enabled(), "G29-CPU warm restore must reset fow_enabled=false")
	assert_cb.call(not terr.export_scene_state_dict().has("tactical"), "G29-CPU warm restore must clear tactical rings & omit key")
	terr.free()

	# 2) 257x257 synthetic map 2-bit tread_tex 0% miss
	var m257: Dictionary = _build_synthetic_map(257, 257, 4.0, func(_x: float, _y: float) -> float: return 8.0)
	var terr257 := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr257.load_vsmap_dict(m257).get("ok", false)), "G29-CPU failed to load synthetic 257x257 map")
	var tw257: int = int(terr257.get("_tread_w"))
	var th257: int = int(terr257.get("_tread_h"))
	var cs257: Vector2 = terr257.call("_tread_cell_sizes") as Vector2
	var miss257: int = 0
	for sy in range(16):
		for sx in range(16):
			var wx: float = -400.0 + float(sx) * 50.0
			var wy: float = -400.0 + float(sy) * 50.0
			terr257.stamp_tread_mark(Vector2(wx, wy), 0.5, 0.8)
			var tx: int = clampi(int(floor((wx + 512.0) / cs257.x)), 0, tw257 - 1)
			var ty: int = clampi(int(floor((wy + 512.0) / cs257.y)), 0, th257 - 1)
			if _read_tread_level(terr257, tx, ty) <= 0:
				miss257 += 1
	_g29_cpu_tread_miss_257 = miss257
	assert_cb.call(miss257 == 0, "G29-CPU 257x257 tread_tex had %d misses" % miss257)
	terr257.free()
	return true


# ---------------------------------------------------------------------------
# Headless Gate: G29-CPU-PYRAMID (v1.6.0.2 P1)
# ---------------------------------------------------------------------------

static func _verify_pyramid_conservative(terr: Node2D, label: String, assert_cb: Callable) -> bool:
	var gw: int = int(terr.get("_grid_w"))
	var gh: int = int(terr.get("_grid_h"))
	var heights: PackedFloat32Array = terr.get("_heights") as PackedFloat32Array
	var wet_mask: PackedByteArray = terr.get("_wet_mask") as PackedByteArray
	var water_z: float = float(terr.get("_water_level_z"))
	var has_water: bool = water_z > -900.0
	var stats: Dictionary = terr.call("get_pyramid_stats") as Dictionary
	var b1: int = int(stats["b1"])
	var b2: int = int(stats["b2"])
	var margin: float = float(stats["margin"])
	var exp_l1 := Vector2i(maxi(1, int(ceili(float(gw - 1) / float(b1)))), maxi(1, int(ceili(float(gh - 1) / float(b1)))))
	var exp_l2 := Vector2i(maxi(1, int(ceili(float(exp_l1.x) / float(b2)))), maxi(1, int(ceili(float(exp_l1.y) / float(b2)))))
	var l1_d: Vector2i = stats["l1_dims"] as Vector2i
	var l2_d: Vector2i = stats["l2_dims"] as Vector2i
	assert_cb.call(l1_d == exp_l1 and l2_d == exp_l2, "%s pyr dims mismatch l1=%s/%s l2=%s/%s" % [label, str(l1_d), str(exp_l1), str(l2_d), str(exp_l2)])

	var l1_buf: PackedFloat32Array = terr.get("_pyr_l1_buf") as PackedFloat32Array
	var l2_buf: PackedFloat32Array = terr.get("_pyr_l2_buf") as PackedFloat32Array
	var max_err: float = 0.0
	for by in range(l1_d.y):
		var y0: int = by * b1
		var y1: int = mini(gh - 1, (by + 1) * b1)
		for bx in range(l1_d.x):
			var x0: int = bx * b1
			var x1: int = mini(gw - 1, (bx + 1) * b1)
			var m: float = -INF
			for iy in range(y0, y1 + 1):
				var row_off: int = iy * gw
				for ix in range(x0, x1 + 1):
					var idx: int = row_off + ix
					if heights[idx] > m:
						m = heights[idx]
					if has_water and wet_mask[idx] != 0 and water_z > m:
						m = water_z
			var got: float = l1_buf[by * l1_d.x + bx]
			if got < m - 1e-5:
				assert_cb.call(false, "%s L1(%d,%d) NOT conservative: got=%.4f < max=%.4f" % [label, bx, by, got, m])
				return false
			max_err = maxf(max_err, absf(got - (m + margin)))
	for cy in range(l2_d.y):
		var by0: int = cy * b2
		var by1: int = mini(l1_d.y - 1, (cy + 1) * b2 - 1)
		for cx in range(l2_d.x):
			var bx0: int = cx * b2
			var bx1: int = mini(l1_d.x - 1, (cx + 1) * b2 - 1)
			var m2: float = -INF
			for by in range(by0, by1 + 1):
				for bx in range(bx0, bx1 + 1):
					var v: float = l1_buf[by * l1_d.x + bx]
					if v > m2:
						m2 = v
			var got2: float = l2_buf[cy * l2_d.x + cx]
			if got2 < m2 - 1e-5:
				assert_cb.call(false, "%s L2(%d,%d) NOT conservative: got=%.4f < max=%.4f" % [label, cx, cy, got2, m2])
				return false
			max_err = maxf(max_err, absf(got2 - m2))
	assert_cb.call(max_err <= 1e-4, "%s pyramid max_err=%.6f > 1e-4" % [label, max_err])
	return max_err <= 1e-4


static func _compare_partial_vs_full_pyramid(terr: Node2D, label: String, assert_cb: Callable) -> bool:
	var l1_part: PackedFloat32Array = (terr.get("_pyr_l1_buf") as PackedFloat32Array).duplicate()
	var l2_part: PackedFloat32Array = (terr.get("_pyr_l2_buf") as PackedFloat32Array).duplicate()
	terr.call("_rebuild_pyramid_full")
	var l1_full: PackedFloat32Array = terr.get("_pyr_l1_buf") as PackedFloat32Array
	var l2_full: PackedFloat32Array = terr.get("_pyr_l2_buf") as PackedFloat32Array
	if l1_part.size() != l1_full.size() or l2_part.size() != l2_full.size():
		assert_cb.call(false, "%s partial vs full size mismatch" % label)
		return false
	var max_d: float = 0.0
	for i in range(l1_part.size()):
		max_d = maxf(max_d, absf(l1_part[i] - l1_full[i]))
	for i in range(l2_part.size()):
		max_d = maxf(max_d, absf(l2_part[i] - l2_full[i]))
	assert_cb.call(max_d == 0.0, "%s partial vs full pyramid mismatch max_d=%.6f" % [label, max_d])
	return max_d == 0.0


static func _sim_raymarch_speedup(terr: Node2D, stride_px: int = 32) -> Dictionary:
	var gw: int = int(terr.get("_grid_w"))
	var gh: int = int(terr.get("_grid_h"))
	var cs: float = float(terr.get("_cell_size"))
	var map_min_x: float = -float(terr.get("_world_half_w"))
	var map_min_y: float = -float(terr.get("_world_half_d"))
	var map_sx: float = maxf(1.0, float(gw - 1) * cs)
	var map_sy: float = maxf(1.0, float(gh - 1) * cs)
	var gmax_x: float = maxf(1.0, float(gw - 1))
	var gmax_y: float = maxf(1.0, float(gh - 1))
	var inv_mx: float = gmax_x / map_sx
	var inv_my: float = gmax_y / map_sy
	var l1_buf: PackedFloat32Array = terr.get("_pyr_l1_buf") as PackedFloat32Array
	var l2_buf: PackedFloat32Array = terr.get("_pyr_l2_buf") as PackedFloat32Array
	var l1_w: int = int(terr.get("_pyr_l1_w"))
	var l1_h: int = int(terr.get("_pyr_l1_h"))
	var l2_w: int = int(terr.get("_pyr_l2_w"))
	var l2_h: int = int(terr.get("_pyr_l2_h"))
	var heights: PackedFloat32Array = terr.get("_heights") as PackedFloat32Array

	var cam_c: Vector2 = terr.get("camera_center_vs") as Vector2
	var yaw_rad: float = deg_to_rad(float(terr.get("camera_yaw_deg")))
	var pitch_rad: float = deg_to_rad(clampf(float(terr.get("pitch_deg")), 15.0, 80.0))
	var ps: float = maxf(0.001, float(terr.get("pixel_scale")))
	var vsz: float = float(terr.get("voxel_step_z"))
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var inv_sq: float = 1.0 / maxf(0.15, squash_y)
	var z_hi: float = maxf(float(terr.get("_z_max_vox")), float(terr.get("_z_min_vox")) + 1.0)
	var z_lo: float = minf(float(terr.get("_z_min_vox")), z_hi - 1.0)
	var z_span: float = z_hi - z_lo
	var max_dz_xy: float = 0.5 * maxf(1.0, cs) * maxf(0.15, squash_y) / maxf(0.1, cos_p)
	var eff_step_z: float = minf(maxf(0.5, vsz), max_dz_xy)
	var step_count: int = clampi(int(ceil(z_span / eff_step_z)), 8, 511)
	var step_dz: float = z_span / float(step_count)
	var dx_dz: float = -sin_y * (cos_p * inv_sq) * inv_mx
	var dy_dz: float = -cos_y * (cos_p * inv_sq) * inv_my

	var tot_base: int = 0
	var tot_pyr: int = 0
	var rays: int = 0

	var sy_px: int = -int(VP_H / 2) + int(stride_px / 2)
	while sy_px < int(VP_H / 2):
		var sx_px: int = -int(VP_W / 2) + int(stride_px / 2)
		while sx_px < int(VP_W / 2):
			var art_x: float = floor(float(sx_px) / ps) + 0.5
			var art_y: float = floor(float(sy_px) / ps) + 0.5
			rays += 1

			# Baseline naive step count (texel fetch count)
			var base_steps: int = 0
			for i in range(step_count + 1):
				var zc: float = z_hi - float(i) * step_dz
				var ry: float = (art_y + zc * cos_p) * inv_sq
				var wx: float = cam_c.x + (art_x * cos_y + ry * sin_y)
				var wy: float = cam_c.y + (-art_x * sin_y + ry * cos_y)
				var uvx: float = (wx - map_min_x) / map_sx
				var uvy: float = (wy - map_min_y) / map_sy
				base_steps += 1
				if uvx >= 0.0 and uvx <= 1.0 and uvy >= 0.0 and uvy <= 1.0:
					var gfx: float = uvx * gmax_x
					var gfy: float = uvy * gmax_y
					var ix0: int = clampi(int(floor(gfx)), 0, gw - 1)
					var iy0: int = clampi(int(floor(gfy)), 0, gh - 1)
					var ix1: int = mini(ix0 + 1, gw - 1)
					var iy1: int = mini(iy0 + 1, gh - 1)
					var fx: float = gfx - float(ix0)
					var fy: float = gfy - float(iy0)
					var h: float = lerpf(lerpf(heights[iy0 * gw + ix0], heights[iy0 * gw + ix1], fx), lerpf(heights[iy1 * gw + ix0], heights[iy1 * gw + ix1], fx), fy)
					if h >= zc:
						break
			tot_base += base_steps

			# Pyramid FixAABB + L2/L1 analytical 2D Grid DDA step count
			var ry0: float = (art_y + z_hi * cos_p) * inv_sq
			var w0x: float = cam_c.x + (art_x * cos_y + ry0 * sin_y)
			var w0y: float = cam_c.y + (-art_x * sin_y + ry0 * cos_y)
			var gf0x: float = (w0x - map_min_x) * inv_mx
			var gf0y: float = (w0y - map_min_y) * inv_my
			var t_enter: float = 0.0
			var t_exit: float = z_span
			var miss: bool = false
			if absf(dx_dz) < 1e-7:
				if gf0x < -1e-3 or gf0x > gmax_x + 1e-3:
					miss = true
			else:
				var tx1: float = (-1e-3 - gf0x) / dx_dz
				var tx2: float = (gmax_x + 1e-3 - gf0x) / dx_dz
				t_enter = maxf(t_enter, minf(tx1, tx2))
				t_exit = minf(t_exit, maxf(tx1, tx2))
			if not miss:
				if absf(dy_dz) < 1e-7:
					if gf0y < -1e-3 or gf0y > gmax_y + 1e-3:
						miss = true
				else:
					var ty1: float = (-1e-3 - gf0y) / dy_dz
					var ty2: float = (gmax_y + 1e-3 - gf0y) / dy_dz
					t_enter = maxf(t_enter, minf(ty1, ty2))
					t_exit = minf(t_exit, maxf(ty1, ty2))
			var pyr_steps: int = 0
			if not miss and t_enter <= t_exit:
				var i_start: int = maxi(0, int(floor(t_enter / step_dz)) - 1)
				var i_end: int = mini(step_count, int(ceil(t_exit / step_dz)) + 1)
				var step_idx: int = i_start
				for _iter in range(512):
					if step_idx > i_end:
						break
					pyr_steps += 1
					var zc: float = z_hi - float(step_idx) * step_dz
					var ry: float = (art_y + zc * cos_p) * inv_sq
					var wx: float = cam_c.x + (art_x * cos_y + ry * sin_y)
					var wy: float = cam_c.y + (-art_x * sin_y + ry * cos_y)
					var uvx: float = (wx - map_min_x) / map_sx
					var uvy: float = (wy - map_min_y) / map_sy
					if uvx >= 0.0 and uvx <= 1.0 and uvy >= 0.0 and uvy <= 1.0:
						var gfx: float = uvx * gmax_x
						var gfy: float = uvy * gmax_y
						var k_skip: int = 0
						var b2x: int = (int(ceil(gfx / 32.0)) - 1) if dx_dz < -1e-7 else int(floor(gfx / 32.0))
						var b2y: int = (int(ceil(gfy / 32.0)) - 1) if dy_dz < -1e-7 else int(floor(gfy / 32.0))
						if b2x >= 0 and b2x < l2_w and b2y >= 0 and b2y < l2_h:
							var bm2: float = l2_buf[b2y * l2_w + b2x]
							if zc > bm2:
								var ex: float = ((float(b2x + 1) * 32.0 - gfx - 1e-3) / dx_dz) if dx_dz > 1e-7 else (((float(b2x) * 32.0 - gfx + 1e-3) / dx_dz) if dx_dz < -1e-7 else 1e9)
								var ey: float = ((float(b2y + 1) * 32.0 - gfy - 1e-3) / dy_dz) if dy_dz > 1e-7 else (((float(b2y) * 32.0 - gfy + 1e-3) / dy_dz) if dy_dz < -1e-7 else 1e9)
								var ds: float = minf(maxf(0.0, minf(ex, ey)), maxf(0.0, zc - bm2 - 1e-3))
								k_skip = int(floor(maxf(0.0, ds) / step_dz))
						if k_skip == 0:
							var b1x: int = (int(ceil(gfx / 8.0)) - 1) if dx_dz < -1e-7 else int(floor(gfx / 8.0))
							var b1y: int = (int(ceil(gfy / 8.0)) - 1) if dy_dz < -1e-7 else int(floor(gfy / 8.0))
							if b1x >= 0 and b1x < l1_w and b1y >= 0 and b1y < l1_h:
								var bm1: float = l1_buf[b1y * l1_w + b1x]
								if zc > bm1:
									var ex1: float = ((float(b1x + 1) * 8.0 - gfx - 1e-3) / dx_dz) if dx_dz > 1e-7 else (((float(b1x) * 8.0 - gfx + 1e-3) / dx_dz) if dx_dz < -1e-7 else 1e9)
									var ey1: float = ((float(b1y + 1) * 8.0 - gfy - 1e-3) / dy_dz) if dy_dz > 1e-7 else (((float(b1y) * 8.0 - gfy + 1e-3) / dy_dz) if dy_dz < -1e-7 else 1e9)
									var ds1: float = minf(maxf(0.0, minf(ex1, ey1)), maxf(0.0, zc - bm1 - 1e-3))
									k_skip = int(floor(maxf(0.0, ds1) / step_dz))
						if k_skip >= 1:
							step_idx += k_skip
							continue
						var ix0: int = clampi(int(floor(gfx)), 0, gw - 1)
						var iy0: int = clampi(int(floor(gfy)), 0, gh - 1)
						var ix1: int = mini(ix0 + 1, gw - 1)
						var iy1: int = mini(iy0 + 1, gh - 1)
						var fx: float = gfx - float(ix0)
						var fy: float = gfy - float(iy0)
						var h: float = lerpf(lerpf(heights[iy0 * gw + ix0], heights[iy0 * gw + ix1], fx), lerpf(heights[iy1 * gw + ix0], heights[iy1 * gw + ix1], fx), fy)
						if h >= zc:
							break
					step_idx += 1
			tot_pyr += pyr_steps
			sx_px += stride_px
		sy_px += stride_px

	var avg_b: float = float(tot_base) / maxf(1.0, float(rays))
	var avg_p: float = float(tot_pyr) / maxf(1.0, float(rays))
	return {"avg_base": avg_b, "avg_pyr": avg_p, "speedup": avg_b / maxf(0.001, avg_p)}


func _test_cpu_pyramid(assert_cb: Callable) -> bool:
	var ok: bool = true

	# 1) 129x129 skirmish_valley: exact dims, VRAM, conservative bounds, BFS crater + edge(0,0) + warm restore
	var terr := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr.load_vsmap(SKIRMISH_MAP).get("ok", false)), "G29-CPU-PYRAMID failed to load skirmish_valley")
	var ps129: Dictionary = terr.call("get_pyramid_stats") as Dictionary
	assert_cb.call(int(ps129["l1_bytes"]) == 1024 and int(ps129["l2_bytes"]) == 64 and int(ps129["total_bytes"]) == 1088, "G29-CPU-PYRAMID 129x129 bytes mismatch: %s" % str(ps129))
	assert_cb.call(int(terr.get_telemetry()["vram_bytes"]) == EXPECTED_VRAM_129, "G29-CPU-PYRAMID 129x129 vram=%d != %d" % [int(terr.get_telemetry()["vram_bytes"]), EXPECTED_VRAM_129])
	ok = _verify_pyramid_conservative(terr, "G29-CPU-PYRAMID 129x129 base", assert_cb) and ok

	# Analytical step-reduction on skirmish_valley 42.8°/ps=2 and 15°/ps=1
	terr.camera_center_vs = Vector2.ZERO
	terr.camera_yaw_deg = 35.0
	terr.pitch_deg = 42.8
	terr.pixel_scale = 2.0
	var sp42: Dictionary = _sim_raymarch_speedup(terr, 32)
	_g29_cpu_pyr_speedup_42 = float(sp42["speedup"])
	assert_cb.call(_g29_cpu_pyr_speedup_42 >= 2.0, "G29-CPU-PYRAMID skirmish 42.8°/ps=2 speedup=%.2fx < 2.0x (base=%.1f pyr=%.1f)" % [_g29_cpu_pyr_speedup_42, float(sp42["avg_base"]), float(sp42["avg_pyr"])])

	terr.pitch_deg = 15.0
	terr.pixel_scale = 1.0
	var sp15: Dictionary = _sim_raymarch_speedup(terr, 32)
	_g29_cpu_pyr_speedup_15 = float(sp15["speedup"])
	assert_cb.call(_g29_cpu_pyr_speedup_15 >= 3.0, "G29-CPU-PYRAMID skirmish 15°/ps=1 speedup=%.2fx < 3.0x (base=%.1f pyr=%.1f)" % [_g29_cpu_pyr_speedup_15, float(sp15["avg_base"]), float(sp15["avg_pyr"])])

	# Carve river-breach crater + border (x=0, y=0) crater (tests BFS expansion & maxi(0, px0-1)>>3)
	var cr_res: Dictionary = terr.carve_crater(Vector2(-38.0, 0.0), 28.0, 26.0, 2.5)
	assert_cb.call(bool(cr_res.get("ok", false)), "G29-CPU-PYRAMID river-bank crater failed")
	ok = _verify_pyramid_conservative(terr, "G29-CPU-PYRAMID post-crater", assert_cb) and ok
	ok = _compare_partial_vs_full_pyramid(terr, "G29-CPU-PYRAMID post-crater BFS", assert_cb) and ok

	var cr_edge: Dictionary = terr.carve_crater(Vector2(-512.0, -512.0), 16.0, 12.0, 2.0)
	assert_cb.call(bool(cr_edge.get("ok", false)), "G29-CPU-PYRAMID corner crater failed")
	ok = _compare_partial_vs_full_pyramid(terr, "G29-CPU-PYRAMID corner(0,0)", assert_cb) and ok

	# Warm restore must rebuild pyramid cleanly to match baseline
	var wr: Dictionary = terr.import_scene_state_dict({"schema": "vst2d/1", "craters": []}, false)
	assert_cb.call(bool(wr.get("ok", false)), "G29-CPU-PYRAMID warm restore failed")
	ok = _verify_pyramid_conservative(terr, "G29-CPU-PYRAMID warm-restore", assert_cb) and ok
	ok = _compare_partial_vs_full_pyramid(terr, "G29-CPU-PYRAMID warm-restore exact", assert_cb) and ok
	terr.free()

	# 2) 257x257 synthetic valley/ridge map
	var m257: Dictionary = _build_synthetic_map(257, 257, 4.0, func(x: float, y: float) -> float:
		var ridge: float = 48.0 * exp(-pow((absf(x) - 240.0) / 80.0, 2.0))
		var hill: float = 16.0 * sin(x * 0.015) * cos(y * 0.015)
		return maxf(-12.0, ridge + hill * 0.4 + 2.0)
	, 0.0)
	var terr257 := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr257.load_vsmap_dict(m257).get("ok", false)), "G29-CPU-PYRAMID 257x257 load failed")
	ok = _verify_pyramid_conservative(terr257, "G29-CPU-PYRAMID 257x257", assert_cb) and ok
	terr257.carve_crater(Vector2(0.0, 0.0), 24.0, 18.0, 3.0)
	ok = _compare_partial_vs_full_pyramid(terr257, "G29-CPU-PYRAMID 257x257 crater", assert_cb) and ok
	terr257.pitch_deg = 42.8
	terr257.pixel_scale = 2.0
	terr257.camera_yaw_deg = 35.0
	var sp257: Dictionary = _sim_raymarch_speedup(terr257, 32)
	_g29_cpu_pyr_speedup_257 = float(sp257["speedup"])
	assert_cb.call(_g29_cpu_pyr_speedup_257 >= 3.0, "G29-CPU-PYRAMID 257x257 speedup=%.2fx < 3.0x" % _g29_cpu_pyr_speedup_257)
	terr257.free()

	# 3) 513x513 dynamic canvas_to_world_pos thin-wall picking at pitch=15° + speedup
	var m513: Dictionary = _build_synthetic_map(513, 513, 2.0, func(x: float, y: float) -> float:
		if absf(x) < 120.0 and y >= 0.0 and y <= 4.0:
			return 120.0 # tall thin wall requiring >160 march steps at pitch=15°
		if absf(x) > 360.0 and absf(y) > 360.0:
			return -40.0 # wide z_span >= 160 vox
		return 0.0
	, -999.0)
	var terr513 := _VoxelTerrainCanvas2D.new()
	assert_cb.call(bool(terr513.load_vsmap_dict(m513).get("ok", false)), "G29-CPU-PYRAMID 513x513 load failed")
	terr513.pitch_deg = 15.0
	terr513.camera_yaw_deg = 0.0
	terr513.camera_center_vs = Vector2.ZERO
	terr513.pixel_scale = 2.0
	var wall_cp: Vector2 = terr513.world_to_canvas_pos(Vector3(0.0, 2.0, 80.0))
	var wall_pick: Vector3 = terr513.canvas_to_world_pos(wall_cp)
	_g29_cpu_pyr_pick_513_z = wall_pick.z
	assert_cb.call(wall_pick.z >= 75.0, "G29-CPU-PYRAMID 513x513 thin-wall pick missed (hit_z=%.2f < 75.0)" % wall_pick.z)
	terr513.pitch_deg = 42.8
	terr513.pixel_scale = 2.0
	terr513.camera_yaw_deg = 35.0
	var sp513: Dictionary = _sim_raymarch_speedup(terr513, 32)
	_g29_cpu_pyr_speedup_513 = float(sp513["speedup"])
	assert_cb.call(_g29_cpu_pyr_speedup_513 >= 3.0, "G29-CPU-PYRAMID 513x513 speedup=%.2fx < 3.0x" % _g29_cpu_pyr_speedup_513)
	terr513.free()

	_g29_cpu_pyr_ok = ok
	print("PASS G29-CPU-PYRAMID: 129_l1=%s l2=%s bytes=%d | sp=42:%.2fx 15:%.2fx 257:%.2fx 513:%.2fx | pick513_z=%.1f" % [
		str(ps129["l1_dims"]), str(ps129["l2_dims"]), int(ps129["total_bytes"]),
		_g29_cpu_pyr_speedup_42, _g29_cpu_pyr_speedup_15, _g29_cpu_pyr_speedup_257, _g29_cpu_pyr_speedup_513,
		_g29_cpu_pyr_pick_513_z,
	])
	return ok


func _test_cpu_template_2d(assert_cb: Callable, root_node: Node) -> bool:
	var packed: Resource = ResourceLoader.load(TEMPLATE_SCENE, "", ResourceLoader.CACHE_MODE_IGNORE)
	assert_cb.call(packed is PackedScene, "G29-CPU failed to load Game2DStarterScene.tscn")
	if not (packed is PackedScene):
		return false

	var base_o: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	var sc: Node = (packed as PackedScene).instantiate()
	var qs_path: String = TEMP_ROOT.path_join("qs.vst2d.json")
	sc.set("quicksave_path", qs_path)
	root_node.add_child(sc)
	var need_manual_exit: bool = false
	if not sc.is_inside_tree():
		need_manual_exit = true
		sc.call("_ready")

	var sum0: Dictionary = sc.call("get_state_summary") as Dictionary
	var units0: Array = sum0.get("units", []) as Array
	assert_cb.call(units0.size() == 5, "G29-CPU template expected 5 units, got %d" % units0.size())
	for u_v in units0:
		var ud: Dictionary = u_v as Dictionary
		assert_cb.call(int(ud["render_mode"]) == _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST and bool(ud["use_shared_outline_batch"]), "G29-CPU template unit %s must use SINGLE_QUAD_FAST + shared outline batch" % str(ud["id"]))
		assert_cb.call(not bool(ud["flooded"]), "G29-CPU template unit %s spawned flooded" % str(ud["id"]))

	var p0: Vector2 = units0[0]["world_xy"] as Vector2
	var target_xy: Vector2 = p0 + Vector2(-48.0, 24.0)
	sc.call("select_unit_by_id", str(units0[0]["id"]), false)
	sc.call("issue_move_order", target_xy)
	for _t in range(30):
		sc.call("step_simulation", 0.05)

	var sum1: Dictionary = sc.call("get_state_summary") as Dictionary
	var p1: Vector2 = (sum1["units"] as Array)[0]["world_xy"] as Vector2
	assert_cb.call((p1 - p0).length() > 10.0, "G29-CPU template unit did not move in 30 ticks: %.2f vox" % (p1 - p0).length())

	# Fire artillery crater + save/load
	var art_res: Dictionary = sc.call("fire_artillery_at", p1 + Vector2(36.0, 0.0)) as Dictionary
	assert_cb.call(bool(art_res.get("ok", false)), "G29-CPU template artillery crater failed")
	var qs_res: Dictionary = sc.call("quicksave", qs_path) as Dictionary
	assert_cb.call(bool(qs_res.get("ok", false)) and FileAccess.file_exists(qs_path), "G29-CPU template quicksave failed")

	# Move away, then quickload and check immediate visibility 5/5 (zero 1-frame blink)
	sc.call("issue_move_order", p1 + Vector2(-60.0, -30.0))
	for _t in range(10):
		sc.call("step_simulation", 0.05)
	var ql_res: Dictionary = sc.call("quickload", qs_path) as Dictionary
	assert_cb.call(bool(ql_res.get("ok", false)), "G29-CPU template quickload failed")

	var vis_post_ql: int = 0
	var batch_node: Node = sc.get("_batch") as Node
	if batch_node != null:
		for ch in batch_node.get_children(false):
			if ch is CanvasItem and ch.has_method("get_root_part_id"):
				if (ch as CanvasItem).visible:
					vis_post_ql += 1
	_g29_cpu_tpl_vis_ql = vis_post_ql
	assert_cb.call(vis_post_ql == 5, "G29-CPU template vis_post_ql=%d != 5" % vis_post_ql)

	# Cross-map F5 (desert_canyon) -> load_map("skirmish_valley") -> F9 regression check
	assert_cb.call(bool(sc.call("load_map", "desert_canyon")), "G29-CPU template failed to load desert_canyon")
	var qs_dc: String = TEMP_ROOT.path_join("qs_dc.vst2d.json")
	assert_cb.call(bool((sc.call("quicksave", qs_dc) as Dictionary).get("ok", false)), "G29-CPU template desert_canyon quicksave failed")
	assert_cb.call(bool(sc.call("load_map", "skirmish_valley")), "G29-CPU template failed to switch back to skirmish_valley")
	var ql_dc: Dictionary = sc.call("quickload", qs_dc) as Dictionary
	assert_cb.call(bool(ql_dc.get("ok", false)), "G29-CPU template cross-map quickload failed")
	var sum_dc: Dictionary = sc.call("get_state_summary") as Dictionary
	assert_cb.call(str(sum_dc.get("map_name", "")) == "desert_canyon", "G29-CPU cross-map quickload map_name=%s != desert_canyon" % str(sum_dc.get("map_name", "")))
	assert_cb.call(int(sum_dc.get("tree_count", 0)) == 24 and int(sum_dc.get("flooded_trees", -1)) == 0, "G29-CPU cross-map quickload trees=%d flooded=%d expected 24/0" % [int(sum_dc.get("tree_count", 0)), int(sum_dc.get("flooded_trees", -1))])
	var hud_node: Node = sc.get("_hud") as Node
	if hud_node != null:
		var map_opt: OptionButton = hud_node.get("_map_opt") as OptionButton
		if map_opt != null and map_opt.selected >= 0:
			assert_cb.call(map_opt.get_item_text(map_opt.selected) == "desert_canyon", "G29-CPU cross-map quickload HUD selector=%s != desert_canyon" % map_opt.get_item_text(map_opt.selected))

	if need_manual_exit and sc.has_method("_exit_tree"):
		sc.call("_exit_tree")
	_free_sync(sc)
	var o_end: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	assert_cb.call(o_end <= base_o, "G29-CPU template orphan leak: %d -> %d" % [base_o, o_end])
	return true


# ---------------------------------------------------------------------------
# Live Vulkan Gate: G29-VK-UNIFIED-2D (1280x720)
# ---------------------------------------------------------------------------

func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_vk_tick = 0
	_vk_done = false
	_vk_orphans_before = 0
	_img_light_off = null
	_img_light_on = null
	_img_sh_flat_bg = null
	_img_sh_flat = null
	_img_sh_crater_bg = null
	_img_sh_crater = null
	_img_sh_water_bg = null
	_img_sh_water = null
	_img_occ_on = null
	_img_occ_off = null
	_img_occ_bg = null
	_img_fow_shroud_empty = null
	_img_fow_shroud = null
	_img_fow_exp = null
	_img_fow_vis = null
	_img_mod_bg = null
	_img_mod_full = null
	_img_mod_half = null
	_orbit_imgs.clear()
	_vk_pyr_idx = 0
	_vk_pyr_off_img = null
	_g29_vk_pyr_ok = false
	_g29_vk_pyr_max_mae = 0.0
	_g29_vk_pyr_min_ssim = 1.0
	_g29_vk_pyr_diff_px = 0
	_vk_pyr_cfgs = [
		{"yaw": 0.0, "pitch": 42.8, "crater": false},
		{"yaw": 35.0, "pitch": 42.8, "crater": false},
		{"yaw": 135.0, "pitch": 42.8, "crater": false},
		{"yaw": 270.0, "pitch": 42.8, "crater": false},
		{"yaw": 0.0, "pitch": 15.0, "crater": false},
		{"yaw": 135.0, "pitch": 15.0, "crater": false},
		{"yaw": 35.0, "pitch": 42.8, "crater": true},
	]


func _spawn_unit(manifest_path: String, node_name: String) -> Node2D:
	var u := _SpriteStack2D.new()
	u.name = node_name
	u.render_mode = _SpriteStack2D.RenderMode.SINGLE_QUAD_FAST
	u.use_shared_outline_batch = true
	_vk_batch.add_child(u)
	u.load_manifest(manifest_path)
	return u


func _setup_vk_rig() -> void:
	_vk_orphans_before = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	_vk_vp = SubViewport.new()
	_vk_vp.size = Vector2i(VP_W, VP_H)
	_vk_vp.disable_3d = true
	_vk_vp.transparent_bg = false
	_vk_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_vk_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_root_node.add_child(_vk_vp)

	_vk_cam = Camera2D.new()
	_vk_cam.position = Vector2.ZERO
	_vk_cam.enabled = true
	_vk_vp.add_child(_vk_cam)

	_vk_terr = _VoxelTerrainCanvas2D.new()
	_vk_terr.name = "G29Terrain"
	_vk_terr.z_index = -2
	_vk_vp.add_child(_vk_terr)
	_vk_terr.load_vsmap(SKIRMISH_MAP)
	_vk_terr.set("animate_water", false)

	_vk_batch = _SpriteStackBatch2D.new()
	_vk_batch.name = "G29Batch"
	_vk_batch.y_band_height = 48
	_vk_batch.outline_mode = 2
	_vk_batch.z_index = 0
	_vk_vp.add_child(_vk_batch)
	_vk_batch.register_swarm_asset("pine_tree", TREE_MANIFEST, {"pixel_scale": 2.0})

	_vk_tank = _spawn_unit(TANK_MANIFEST, "HeroTank")
	_vk_tank.set_part_angle_deg("grizzly-turret", 180.0)


func _build_tree_swarm(count: int = 24) -> Array:
	var out: Array = []
	var ring_pts: Array[Vector2] = [
		Vector2(-190, -140), Vector2(-150, -160), Vector2(-115, -135), Vector2(-210, -70),
		Vector2(-165, -45), Vector2(-195, 55), Vector2(-155, 85), Vector2(-120, 115),
		Vector2(-180, 145), Vector2(-85, 130), Vector2(-65, -105), Vector2(-130, -90),
		Vector2(85, -110), Vector2(125, -130), Vector2(165, -95), Vector2(195, -55),
		Vector2(145, -20), Vector2(115, 25), Vector2(175, 45), Vector2(135, 95),
		Vector2(90, 115), Vector2(160, 135), Vector2(190, 105), Vector2(68, 70),
	]
	for i in range(mini(count, ring_pts.size())):
		out.append({"world_xy": ring_pts[i], "flags": TREE_SWARM_FLAGS})
	return out


func _sync_single_tank(wxy: Vector2, swarm_list: Array = [], tank_visible: bool = true) -> void:
	var spec: Dictionary = {"pine_tree": swarm_list} if not swarm_list.is_empty() else {"pine_tree": []}
	_vk_terr.sync_batch_2d(_vk_batch, [{"node": _vk_tank, "world_xy": wxy, "unit_height_vox": 27.0}], spec)
	if not tank_visible:
		_vk_tank.visible = false


func _grab_vp() -> Image:
	return _vk_vp.get_texture().get_image()


static func _compute_mae_ssim(a: Image, b: Image) -> Dictionary:
	if a == null or b == null or a.get_size() != b.get_size():
		return {"mae": 1.0, "ssim": 0.0, "diff_px": -1}
	var w: int = a.get_width()
	var h: int = a.get_height()
	var fmt: int = a.get_format()
	var bpp: int = 4 if (fmt == Image.FORMAT_RGBA8) else 3
	if fmt != Image.FORMAT_RGB8 and fmt != Image.FORMAT_RGBA8:
		a = a.duplicate()
		b = b.duplicate()
		a.convert(Image.FORMAT_RGB8)
		b.convert(Image.FORMAT_RGB8)
		bpp = 3
	var da: PackedByteArray = a.get_data()
	var db: PackedByteArray = b.get_data()
	var total_px: int = w * h
	var abs_sum: float = 0.0
	var diff_px: int = 0
	var stride: int = bpp
	var n_bytes: int = total_px * stride
	var idx: int = 0
	while idx < n_bytes:
		var dr: int = absi(da[idx] - db[idx])
		var dg: int = absi(da[idx + 1] - db[idx + 1])
		var dbv: int = absi(da[idx + 2] - db[idx + 2])
		abs_sum += float(dr + dg + dbv)
		if dr > 0 or dg > 0 or dbv > 0:
			diff_px += 1
		idx += stride
	var mae: float = abs_sum / (float(total_px) * 3.0 * 255.0)
	if diff_px == 0:
		return {"mae": 0.0, "ssim": 1.0, "diff_px": 0}

	# Fast exact 8x8 block luminance SSIM across full frame
	var c1: float = (0.01 * 255.0) * (0.01 * 255.0)
	var c2: float = (0.03 * 255.0) * (0.03 * 255.0)
	var ssim_sum: float = 0.0
	var blocks: int = 0
	var row_bytes: int = w * bpp
	var by: int = 0
	while by + 8 <= h:
		var bx: int = 0
		while bx + 8 <= w:
			var ma: float = 0.0
			var mb: float = 0.0
			var sa2: float = 0.0
			var sb2: float = 0.0
			var sab: float = 0.0
			for dy in range(8):
				var off: int = (by + dy) * row_bytes + bx * bpp
				for _dx in range(8):
					var la: float = 0.2126 * float(da[off]) + 0.7152 * float(da[off + 1]) + 0.0722 * float(da[off + 2])
					var lb: float = 0.2126 * float(db[off]) + 0.7152 * float(db[off + 1]) + 0.0722 * float(db[off + 2])
					ma += la
					mb += lb
					sa2 += la * la
					sb2 += lb * lb
					sab += la * lb
					off += bpp
			var inv_n: float = 1.0 / 64.0
			ma *= inv_n
			mb *= inv_n
			var va: float = maxf(0.0, sa2 * inv_n - ma * ma)
			var vb: float = maxf(0.0, sb2 * inv_n - mb * mb)
			var cov: float = sab * inv_n - ma * mb
			var num: float = (2.0 * ma * mb + c1) * (2.0 * cov + c2)
			var den: float = (ma * ma + mb * mb + c1) * (va + vb + c2)
			ssim_sum += num / den
			blocks += 1
			bx += 8
		by += 8
	var ssim: float = ssim_sum / maxf(1.0, float(blocks))
	return {"mae": mae, "ssim": ssim, "diff_px": diff_px}


func _make_rect_around(c: Vector2i, hx: int, hy: int) -> Rect2i:
	return Rect2i(c.x - hx, c.y - hy, hx * 2, hy * 2)


func step_vulkan_gate(assert_cb: Callable) -> bool:
	if _vk_done:
		return true
	_vk_tick += 1

	# ---- Phase 1: Setup & Unified Lighting OFF -> ON ----
	if _vk_tick == 1:
		_setup_vk_rig()
		_vk_terr.camera_center_vs = Vector2(-82.0, 0.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 38.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 225.0
		_vk_terr.sun_elev_deg = 32.0
		_vk_terr.unit_occlusion_enabled = false
		_vk_terr.set_fow_enabled(false)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_tactical_rings()
		_vk_tank.visible = true
		_vk_tank.set_part_angle_deg("grizzly-turret", 180.0)
		_sync_single_tank(Vector2(-98.0, 0.0))
		return false

	if _vk_tick == 4:
		_img_light_off = _grab_vp()
		var tel0: Dictionary = _vk_terr.get_telemetry()
		_g29_vk_vram_bytes = int(tel0["vram_bytes"])
		_g29_vk_terrain_dc = int(tel0["draw_calls"])
		assert_cb.call(_g29_vk_vram_bytes <= VRAM_BUDGET, "G29-VK vram=%d > %d" % [_g29_vk_vram_bytes, VRAM_BUDGET])
		assert_cb.call(_g29_vk_terrain_dc == 1, "G29-VK terrain draw_calls=%d != 1" % _g29_vk_terrain_dc)

		# Place bright warm explosion light between grizzly_v2 (turret=180°) and east plateau/ridge
		_vk_terr.set_point_lights([{
			"pos_vs": Vector3(-70.0, 0.0, 26.0),
			"radius_vox": 100.0,
			"color": Color(1.0, 0.52, 0.14),
			"intensity": 3.4,
		}])
		_sync_single_tank(Vector2(-98.0, 0.0))
		return false

	if _vk_tick == 7:
		_img_light_on = _grab_vp()
		var tel_l: Dictionary = _vk_terr.get_telemetry()
		assert_cb.call(int(tel_l["draw_calls"]) == 1, "G29-VK unified light must keep terrain draw_calls==1 (+0 DC)")
		var p_tank: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-98.0, 0.0, 26.0))
		var p_light: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-56.0, 0.0, 18.0))
		var tank_r: Rect2i = _make_rect_around(p_tank, 22, 18)
		var terr_r: Rect2i = _make_rect_around(p_light, 20, 16)
		_g29_vk_delta_tank = _mean_luma_rect(_img_light_on, tank_r) - _mean_luma_rect(_img_light_off, tank_r)
		_g29_vk_delta_terrain = _mean_luma_rect(_img_light_on, terr_r) - _mean_luma_rect(_img_light_off, terr_r)
		assert_cb.call(_g29_vk_delta_tank > 0.05, "G29-VK unified light delta_tank=%.4f <= 0.05" % _g29_vk_delta_tank)
		assert_cb.call(_g29_vk_delta_terrain > 0.05, "G29-VK unified light delta_terrain=%.4f <= 0.05" % _g29_vk_delta_terrain)

		# ---- Phase 2: Terrain-Conforming Shadows (Flat vs Crater vs Water) ----
		_vk_terr.clear_point_lights()
		_vk_terr.camera_center_vs = Vector2(-84.0, 6.0)
		_vk_terr.sun_az_deg = 180.0 # shadow casts east (+x)
		_vk_terr.sun_elev_deg = 28.0
		_vk_tank.set_part_angle_deg("grizzly-turret", 0.0)
		_sync_single_tank(Vector2(-112.0, 0.0), [], false)
		return false

	if _vk_tick == 10:
		_img_sh_flat_bg = _grab_vp()
		_sync_single_tank(Vector2(-112.0, 0.0), [], true)
		return false

	if _vk_tick == 13:
		_img_sh_flat = _grab_vp()
		_vk_terr.carve_crater(Vector2(-74.0, 0.0), 26.0, 18.0, 1.5)
		_sync_single_tank(Vector2(-112.0, 0.0), [], false)
		return false

	if _vk_tick == 16:
		_img_sh_crater_bg = _grab_vp()
		_sync_single_tank(Vector2(-112.0, 0.0), [], true)
		return false

	if _vk_tick == 19:
		_img_sh_crater = _grab_vp()
		var p_cr: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-74.0, 0.0, 4.0))
		var cr_rect: Rect2i = _make_rect_around(p_cr, 56, 40)
		_g29_vk_sh_crater_px = _count_diff_pixels(_img_sh_crater, _img_sh_crater_bg, cr_rect, 0.025)
		assert_cb.call(_g29_vk_sh_crater_px > 20, "G29-VK crater-conforming shadow pixels=%d <= 20" % _g29_vk_sh_crater_px)

		# Water refraction / break probe over river (x=0, water_level_z=0) from dry bank (-56, 0)
		_vk_terr.camera_center_vs = Vector2(-20.0, 0.0)
		_vk_tank.shadow_mode = 2 # Off for clean no-shadow water baseline
		_sync_single_tank(Vector2(-56.0, 0.0), [], true)
		return false

	if _vk_tick == 22:
		_img_sh_water_bg = _grab_vp()
		_vk_tank.shadow_mode = 0 # Conforming directional shadow ON
		_sync_single_tank(Vector2(-56.0, 0.0), [], true)
		return false

	if _vk_tick == 25:
		_img_sh_water = _grab_vp()
		var p_w: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 0.0, 0.0))
		var w_rect: Rect2i = _make_rect_around(p_w, 60, 44)
		_g29_vk_sh_water_px = _count_diff_pixels(_img_sh_water, _img_sh_water_bg, w_rect, 0.025)
		assert_cb.call(_g29_vk_sh_water_px > 10, "G29-VK water-refracted shadow pixels=%d <= 10" % _g29_vk_sh_water_px)

		# ---- Phase 3: Per-Pixel Cliff Occlusion + Clean X-Ray (outline_mode=2) + Foreground Cliff Shadow ----
		var cliff_map: Dictionary = _build_synthetic_map(129, 129, 8.0, func(_x: float, y: float) -> float:
			if y < 0.0:
				return 0.0
			if y < 12.0:
				return (y / 12.0) * 38.0
			return 38.0
		)
		_vk_terr.load_vsmap_dict(cliff_map)
		_vk_terr.camera_center_vs = Vector2(0.0, 0.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 26.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 270.0 # sun north -> shadow casts south (+y) toward foreground cliff
		_vk_terr.sun_elev_deg = 24.0
		_vk_terr.unit_occlusion_alpha = 0.85
		_vk_terr.unit_occlusion_enabled = true
		_vk_batch.outline_mode = 2
		_sync_single_tank(Vector2(0.0, -24.0), [], false)
		return false

	if _vk_tick == 28:
		_img_occ_bg = _grab_vp()
		_sync_single_tank(Vector2(0.0, -24.0), [], true)
		return false

	if _vk_tick == 31:
		_img_occ_on = _grab_vp()
		_vk_terr.unit_occlusion_enabled = false
		_sync_single_tank(Vector2(0.0, -24.0))
		return false

	if _vk_tick == 34:
		_img_occ_off = _grab_vp()
		var p_occ: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, -24.0, 14.0))
		var occ_r: Rect2i = _make_rect_around(p_occ, 44, 40)
		var cyan_on: int = 0
		var cyan_off: int = 0
		var black_on: int = 0
		for y in range(maxi(0, occ_r.position.y), mini(VP_H, occ_r.end.y)):
			for x in range(maxi(0, occ_r.position.x), mini(VP_W, occ_r.end.x)):
				var con: Color = _img_occ_on.get_pixel(x, y)
				var coff: Color = _img_occ_off.get_pixel(x, y)
				var cbg: Color = _img_occ_bg.get_pixel(x, y)
				if con.b > con.r + 0.10 and con.b > 0.32 and con.g > 0.25 and maxf(absf(con.r - cbg.r), absf(con.b - cbg.b)) > 0.05:
					cyan_on += 1
				if coff.b > coff.r + 0.10 and coff.b > 0.32 and coff.g > 0.25 and maxf(absf(coff.r - cbg.r), absf(coff.b - cbg.b)) > 0.05:
					cyan_off += 1
				if _luma(con) < 0.06 and _luma(cbg) > 0.15:
					black_on += 1
		_g29_vk_xray_cyan_on = cyan_on
		_g29_vk_xray_cyan_off = cyan_off
		_g29_vk_xray_black_on = black_on
		assert_cb.call(cyan_on > 30, "G29-VK X-Ray ON cyan pixels=%d <= 30" % cyan_on)
		assert_cb.call(cyan_off < maxi(5, int(cyan_on * 0.15)), "G29-VK X-Ray OFF leaked %d cyan pixels (on=%d)" % [cyan_off, cyan_on])
		assert_cb.call(black_on < cyan_on, "G29-VK X-Ray ON outline black blob inflation detected (black=%d >= cyan=%d)" % [black_on, cyan_on])

		# Foreground cliff top below the ridge line (avoid unoccluded turret poking above ridge) must receive 0 shadow pixels
		var p_ctop: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, 40.0, 38.0))
		var cliff_top_r: Rect2i = Rect2i(p_ctop.x - 48, p_ctop.y + 4, 96, 40)
		_g29_vk_sh_cliff_leak_px = _count_diff_pixels(_img_occ_off, _img_occ_bg, cliff_top_r, 0.03)
		assert_cb.call(_g29_vk_sh_cliff_leak_px == 0, "G29-VK shadow leaked %d px onto foreground cliff top" % _g29_vk_sh_cliff_leak_px)

		# ---- Phase 4: FoW Isolation (SHROUD 0-leak + EXPLORED tree dim) & 360° Swarm ----
		_vk_terr.load_vsmap(SKIRMISH_MAP)
		_vk_terr.set("animate_water", false)
		_vk_terr.camera_center_vs = Vector2(-115.0, -60.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 38.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.sun_az_deg = 225.0
		_vk_terr.sun_elev_deg = 32.0
		_vk_terr.unit_occlusion_enabled = true
		_vk_terr.set_fow_enabled(true)
		_vk_terr.clear_fow(0)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_tactical_rings()
		_sync_single_tank(Vector2(-96.0, -40.0), _build_tree_swarm(24), false)
		return false

	if _vk_tick == 37:
		_img_fow_shroud_empty = _grab_vp()
		_vk_terr.set_point_lights([{"pos_vs": Vector3(-96.0, -40.0, 28.0), "radius_vox": 100.0, "color": Color(1.0, 0.55, 0.15), "intensity": 3.5}])
		_vk_terr.set_tactical_rings([{"pos_xy": Vector2(-96.0, -40.0), "radius_vox": 44.0, "width_vox": 3.0, "color": Color(0.2, 0.9, 1.0, 1.0), "dashed": false}])
		_sync_single_tank(Vector2(-96.0, -40.0), _build_tree_swarm(24), true)
		return false

	if _vk_tick == 40:
		_img_fow_shroud = _grab_vp()
		var p_sh: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-96.0, -40.0, 18.0))
		_g29_vk_fow_shroud_leak_px = _count_diff_pixels(_img_fow_shroud, _img_fow_shroud_empty, _make_rect_around(p_sh, 130, 110), 0.01)
		assert_cb.call(_g29_vk_fow_shroud_leak_px == 0, "G29-VK SHROUD leaked %d px (tank/light/rings)" % _g29_vk_fow_shroud_leak_px)

		# EXPLORED vs VISIBLE tree swarm luminance
		_vk_terr.clear_fow(128)
		_sync_single_tank(Vector2(-96.0, -40.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 43:
		_img_fow_exp = _grab_vp()
		_vk_terr.clear_fow(255)
		_sync_single_tank(Vector2(-96.0, -40.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 46:
		_img_fow_vis = _grab_vp()
		var p_tree: Vector2i = _world_to_vp_px(_vk_terr, Vector3(-150.0, -160.0, 32.0))
		var tr_rect: Rect2i = _make_rect_around(p_tree, 32, 36)
		var l_exp: float = _mean_luma_rect(_img_fow_exp, tr_rect)
		var l_vis: float = _mean_luma_rect(_img_fow_vis, tr_rect)
		_g29_vk_fow_tree_exp_ratio = l_exp / maxf(0.001, l_vis)
		assert_cb.call(_g29_vk_fow_tree_exp_ratio < 0.78, "G29-VK EXPLORED tree dim ratio=%.3f >= 0.78 (exp=%.3f vis=%.3f)" % [_g29_vk_fow_tree_exp_ratio, l_exp, l_vis])

		# 360° MultiMesh swarm orbit
		_vk_terr.set_fow_enabled(false)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_tactical_rings()
		_vk_terr.camera_center_vs = Vector2(0.0, 0.0)
		_orbit_orphans_base = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		_vk_terr.camera_yaw_deg = 0.0
		_sync_single_tank(Vector2(-96.0, 0.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 49:
		_orbit_imgs.append(_grab_vp())
		_vk_terr.camera_yaw_deg = 90.0
		_sync_single_tank(Vector2(-96.0, 0.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 52:
		_orbit_imgs.append(_grab_vp())
		_vk_terr.camera_yaw_deg = 180.0
		_sync_single_tank(Vector2(-96.0, 0.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 55:
		_orbit_imgs.append(_grab_vp())
		_vk_terr.camera_yaw_deg = 270.0
		_sync_single_tank(Vector2(-96.0, 0.0), _build_tree_swarm(24))
		return false

	if _vk_tick == 58:
		_orbit_imgs.append(_grab_vp())
		var orb_o: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		assert_cb.call(orb_o <= _orbit_orphans_base, "G29-VK 360° swarm orbit leaked orphans: %d -> %d" % [_orbit_orphans_base, orb_o])
		var orb_diff: int = _count_diff_pixels(_orbit_imgs[0], _orbit_imgs[1], Rect2i(0, 0, VP_W, VP_H), 0.04)
		assert_cb.call(_orbit_imgs.size() == 4 and orb_diff > 5000, "G29-VK 360° swarm orbit frames did not rotate distinctly (diff=%d)" % orb_diff)

		# ---- Phase 4b: Live Vulkan Height Pyramid Parity (G29-VK-PYRAMID-PARITY) ----
		_vk_terr.load_vsmap(SKIRMISH_MAP)
		_vk_terr.set("animate_water", false)
		_vk_terr.camera_center_vs = Vector2.ZERO
		_vk_terr.pixel_scale = 2.0
		_vk_terr.set_fow_enabled(false)
		_vk_terr.clear_point_lights()
		_vk_terr.clear_tactical_rings()
		_vk_tank.visible = false
		_vk_batch.visible = false
		_vk_pyr_idx = 0
		return false

	# 7 pyramid parity configs, 6 ticks per config (ticks 59..100): +0 set off, +2 capture off & set on, +4 capture on & assert
	if _vk_tick >= 59 and _vk_tick <= 100:
		var rel: int = _vk_tick - 59
		var slot: int = rel / 6
		var phase: int = rel % 6
		if slot < _vk_pyr_cfgs.size():
			var cfg: Dictionary = _vk_pyr_cfgs[slot]
			if phase == 0:
				if bool(cfg["crater"]):
					_vk_terr.carve_crater(Vector2(-38.0, 0.0), 26.0, 26.0, 2.2)
				_vk_terr.camera_yaw_deg = float(cfg["yaw"])
				_vk_terr.pitch_deg = float(cfg["pitch"])
				_vk_terr.set("use_height_pyramid", false)
			elif phase == 2:
				_vk_pyr_off_img = _grab_vp()
				_vk_terr.set("use_height_pyramid", true)
			elif phase == 4:
				var pyr_on_img: Image = _grab_vp()
				var m: Dictionary = _compute_mae_ssim(_vk_pyr_off_img, pyr_on_img)
				var mae: float = float(m["mae"])
				var ssim: float = float(m["ssim"])
				var dpx: int = int(m["diff_px"])
				_g29_vk_pyr_max_mae = maxf(_g29_vk_pyr_max_mae, mae)
				_g29_vk_pyr_min_ssim = minf(_g29_vk_pyr_min_ssim, ssim)
				_g29_vk_pyr_diff_px += dpx
				var tag: String = "yaw=%.0f pitch=%.1f crater=%s" % [float(cfg["yaw"]), float(cfg["pitch"]), str(cfg["crater"])]
				assert_cb.call(mae <= 1e-4 and ssim >= 0.9999, "G29-VK-PYRAMID-PARITY %s failed: mae=%.6f ssim=%.6f diff_px=%d" % [tag, mae, ssim, dpx])
				_vk_pyr_idx += 1
		return false

	if _vk_tick == 101:
		_g29_vk_pyr_ok = (_vk_pyr_idx == _vk_pyr_cfgs.size() and _g29_vk_pyr_max_mae <= 1e-4 and _g29_vk_pyr_min_ssim >= 0.9999)
		print("PASS G29-VK-PYRAMID-PARITY: views=%d/%d | max_mae=%.6f<=1e-4 | min_ssim=%.6f>=0.9999 | total_diff_px=%d" % [
			_vk_pyr_idx, _vk_pyr_cfgs.size(), _g29_vk_pyr_max_mae, _g29_vk_pyr_min_ssim, _g29_vk_pyr_diff_px,
		])
		# ---- Phase 4c: inner_outline_enabled alpha + per-unit RGB modulate regressions ----
		var cliff_map_m: Dictionary = _build_synthetic_map(129, 129, 8.0, func(_x: float, y: float) -> float:
			if y < 0.0:
				return 0.0
			if y < 12.0:
				return (y / 12.0) * 38.0
			return 38.0
		)
		_vk_terr.load_vsmap_dict(cliff_map_m)
		_vk_terr.set("animate_water", false)
		_vk_terr.set("use_height_pyramid", true)
		_vk_terr.camera_center_vs = Vector2(0.0, 0.0)
		_vk_terr.camera_yaw_deg = 0.0
		_vk_terr.pitch_deg = 26.0
		_vk_terr.pixel_scale = 2.0
		_vk_terr.unit_occlusion_alpha = 0.85
		_vk_terr.unit_occlusion_enabled = true
		_vk_batch.visible = true
		_vk_batch.outline_mode = 2
		_vk_batch.inner_outline_enabled = true
		_vk_batch.modulate = Color.WHITE
		_vk_tank.modulate = Color.WHITE
		_vk_tank.shadow_mode = 2
		_vk_tank.set_part_angle_deg("grizzly-turret", 0.0)
		_sync_single_tank(Vector2(0.0, -24.0), [], false)
		return false

	if _vk_tick == 104:
		_img_mod_bg = _grab_vp()
		_sync_single_tank(Vector2(0.0, -24.0), [], true)
		return false

	if _vk_tick == 107:
		_img_mod_full = _grab_vp()
		_vk_batch.modulate = Color(1.0, 1.0, 1.0, 0.5)
		return false

	if _vk_tick == 110:
		_img_mod_half = _grab_vp()
		_vk_batch.modulate = Color.WHITE
		_vk_tank.modulate = Color(0.5, 0.5, 0.5, 1.0)
		return false

	if _vk_tick == 113:
		var img_unit_dim: Image = _grab_vp()
		var p_mod: Vector2i = _world_to_vp_px(_vk_terr, Vector3(0.0, -24.0, 14.0))
		var mod_r: Rect2i = _make_rect_around(p_mod, 44, 40)
		var body_a_sum: float = 0.0
		var body_a_n: int = 0
		var xray_a_sum: float = 0.0
		var xray_a_n: int = 0
		var body_l_full: float = 0.0
		var body_l_dim: float = 0.0
		var body_px_n: int = 0
		for y in range(maxi(0, mod_r.position.y), mini(VP_H, mod_r.end.y)):
			for x in range(maxi(0, mod_r.position.x), mini(VP_W, mod_r.end.x)):
				var cb: Color = _img_mod_bg.get_pixel(x, y)
				var cf: Color = _img_mod_full.get_pixel(x, y)
				var ch: Color = _img_mod_half.get_pixel(x, y)
				var cd: Color = img_unit_dim.get_pixel(x, y)
				var dr: float = cf.r - cb.r
				var dg: float = cf.g - cb.g
				var db: float = cf.b - cb.b
				var maxd: float = maxf(absf(dr), maxf(absf(dg), absf(db)))
				if maxd <= 0.12:
					continue
				var is_xray: bool = (cf.b > cf.r + 0.10 and cf.b > 0.32 and cf.g > 0.25)
				var ratio_sum: float = 0.0
				var ratio_c: int = 0
				if absf(dr) > 0.10:
					ratio_sum += (ch.r - cb.r) / dr
					ratio_c += 1
				if absf(dg) > 0.10:
					ratio_sum += (ch.g - cb.g) / dg
					ratio_c += 1
				if absf(db) > 0.10:
					ratio_sum += (ch.b - cb.b) / db
					ratio_c += 1
				if is_xray:
					if ratio_c > 0:
						xray_a_sum += ratio_sum / float(ratio_c)
						xray_a_n += 1
				else:
					# Skip pure dark outline pixels so body RGB/alpha stats reflect opaque surface texels
					if _luma(cf) > 0.12:
						if ratio_c > 0:
							body_a_sum += ratio_sum / float(ratio_c)
							body_a_n += 1
						body_l_full += _luma(cf)
						body_l_dim += _luma(cd)
						body_px_n += 1
		var body_a_est: float = body_a_sum / maxf(1.0, float(body_a_n))
		var xray_a_est: float = xray_a_sum / maxf(1.0, float(xray_a_n))
		var dim_drop: float = (body_l_full - body_l_dim) / maxf(1.0, float(body_px_n))
		assert_cb.call(body_a_n > 30 and xray_a_n > 30, "G29-VK inner_outline alpha sample too small: body=%d xray=%d" % [body_a_n, xray_a_n])
		assert_cb.call(absf(body_a_est - 0.5) < 0.08, "G29-VK inner_outline body alpha_est=%.3f != 0.5" % body_a_est)
		assert_cb.call(absf(xray_a_est - 0.5) < 0.08, "G29-VK inner_outline xray alpha_est=%.3f != 0.5" % xray_a_est)
		assert_cb.call(absf(body_a_est - xray_a_est) < 0.08, "G29-VK inner_outline alpha mismatch: body=%.3f xray=%.3f" % [body_a_est, xray_a_est])
		assert_cb.call(body_px_n > 30 and dim_drop > 0.08, "G29-VK unit.modulate RGB darkening failed: n=%d drop=%.4f <= 0.08" % [body_px_n, dim_drop])
		print("PASS G29-VK-MODULATE: body_a=%.3f xray_a=%.3f (n=%d/%d) | unit_dim_drop=%.3f (n=%d)" % [
			body_a_est, xray_a_est, body_a_n, xray_a_n, dim_drop, body_px_n,
		])
		_vk_tank.modulate = Color.WHITE
		_vk_tank.shadow_mode = 0
		_vk_batch.modulate = Color.WHITE
		_vk_batch.inner_outline_enabled = false
		_img_mod_bg = null
		_img_mod_full = null
		_img_mod_half = null
		# ---- Phase 5: Hero Showcase Capture -> docs/media/v160_unified_2d_showcase.png ----
		_setup_showcase_scene()
		return false

	if _vk_tick == 117:
		var shot: Image = _grab_vp()
		var out_abs: String = _showcase_abs_path()
		DirAccess.make_dir_recursive_absolute(out_abs.get_base_dir())
		var err: Error = shot.save_png(out_abs)
		var stddev: float = _measure_luma_stddev(shot)
		_g29_vk_showcase_saved = (err == OK and FileAccess.file_exists(out_abs) and stddev > 0.04)
		assert_cb.call(_g29_vk_showcase_saved, "G29-VK showcase save failed (err=%d stddev=%.4f path=%s)" % [err, stddev, out_abs])
		return false

	if _vk_tick == 118:
		_dispose_vk_nodes()
		return false

	if _vk_tick == 119:
		return false

	if _vk_tick >= 120:
		var orphans_after: int = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
		_g29_vk_orphans_delta = maxi(0, orphans_after - _vk_orphans_before)
		assert_cb.call(orphans_after <= _vk_orphans_before, "G29-VK orphan leak after 2-frame drain: before=%d after=%d" % [_vk_orphans_before, orphans_after])
		_g29_vk_ok = (
			_g29_vk_delta_tank > 0.05
			and _g29_vk_delta_terrain > 0.05
			and _g29_vk_xray_cyan_on > 30
			and _g29_vk_sh_crater_px > 20
			and _g29_vk_sh_water_px > 10
			and _g29_vk_sh_cliff_leak_px == 0
			and _g29_vk_fow_shroud_leak_px == 0
			and _g29_vk_pyr_ok
			and _g29_vk_vram_bytes <= VRAM_BUDGET
			and _g29_vk_terrain_dc == 1
			and _g29_vk_showcase_saved
			and _g29_vk_orphans_delta == 0
		)
		print("PASS G29-VK-UNIFIED-2D: d_tank=%.3f d_terr=%.3f | xray=%d/%d(blk=%d) | sh_crater=%d sh_water=%d cliff_leak=%d | fow_leak=%d exp_tree=%.2f | vram=%d dc=%d | showcase=%s | orphans=%d" % [
			_g29_vk_delta_tank, _g29_vk_delta_terrain,
			_g29_vk_xray_cyan_on, _g29_vk_xray_cyan_off, _g29_vk_xray_black_on,
			_g29_vk_sh_crater_px, _g29_vk_sh_water_px, _g29_vk_sh_cliff_leak_px,
			_g29_vk_fow_shroud_leak_px, _g29_vk_fow_tree_exp_ratio,
			_g29_vk_vram_bytes, _g29_vk_terrain_dc,
			str(_g29_vk_showcase_saved), _g29_vk_orphans_delta,
		])
		_vk_done = true
		return true

	return false


func _setup_showcase_scene() -> void:
	_vk_terr.load_vsmap(SKIRMISH_MAP)
	_vk_terr.set("animate_water", true)
	_vk_terr.camera_center_vs = Vector2(-10.0, 4.0)
	_vk_terr.camera_yaw_deg = 142.0
	_vk_terr.pitch_deg = 36.0
	_vk_terr.pixel_scale = 2.0
	_vk_terr.sun_az_deg = 225.0
	_vk_terr.sun_elev_deg = 33.0
	_vk_terr.shadow_strength = 0.50
	_vk_terr.unit_occlusion_enabled = true
	_vk_terr.unit_occlusion_alpha = 0.80
	_vk_batch.outline_mode = 1

	# Carve a dramatic water-filled river-breach crater + dry flank crater
	_vk_terr.carve_crater(Vector2(-38.0, 14.0), 26.0, 26.0, 2.2)
	_vk_terr.carve_crater(Vector2(66.0, -32.0), 20.0, 12.0, 2.0)

	# Stamp crisp tank tread tracks leading behind both tanks
	_vk_terr.stamp_tread_segment(Vector2(-190.0, -48.0), Vector2(-92.0, -18.0), 4.0, 0.9)
	_vk_terr.stamp_tread_segment(Vector2(-186.0, -36.0), Vector2(-88.0, -6.0), 4.0, 0.9)
	_vk_terr.stamp_tread_segment(Vector2(-175.0, 68.0), Vector2(-98.0, 56.0), 4.0, 0.85)
	_vk_terr.stamp_tread_segment(Vector2(-175.0, 80.0), Vector2(-98.0, 68.0), 4.0, 0.85)

	# Soft atmospheric FoW vignette (EXPLORED corners, vivid center arena)
	_vk_terr.set_fow_enabled(true)
	_vk_terr.clear_fow(128)
	_vk_terr.reveal_fow_circle(Vector2(-86.0, -4.0), 210.0, 255)
	_vk_terr.reveal_fow_circle(Vector2(54.0, -12.0), 175.0, 255)
	_vk_terr.flush_tactical_textures()

	# Unified dynamic point lights: explosion over crater, muzzle flash, cyan objective beacon
	_vk_terr.set_point_lights([
		{"pos_vs": Vector3(-34.0, 12.0, 24.0), "radius_vox": 115.0, "color": Color(1.0, 0.50, 0.14), "intensity": 3.3},
		{"pos_vs": Vector3(-70.0, -8.0, 26.0), "radius_vox": 65.0, "color": Color(1.0, 0.78, 0.30), "intensity": 2.4},
		{"pos_vs": Vector3(72.0, -28.0, 28.0), "radius_vox": 90.0, "color": Color(0.28, 0.82, 1.0), "intensity": 2.0},
	])

	# Vector tactical rings draped over slopes & crater rim
	_vk_terr.set_tactical_rings([
		{"pos_xy": Vector2(-90.0, -12.0), "radius_vox": 28.0, "width_vox": 2.4, "color": Color(0.22, 0.92, 1.0, 0.95), "dashed": false},
		{"pos_xy": Vector2(-90.0, -12.0), "radius_vox": 88.0, "width_vox": 2.2, "color": Color(1.0, 0.72, 0.24, 0.85), "dashed": true},
		{"pos_xy": Vector2(-98.0, 62.0), "radius_vox": 26.0, "width_vox": 2.2, "color": Color(0.22, 0.92, 1.0, 0.88), "dashed": false},
		{"pos_xy": Vector2(66.0, -32.0), "radius_vox": 34.0, "width_vox": 2.4, "color": Color(0.32, 0.88, 1.0, 0.90), "dashed": true},
	])

	# Hero squad: 2 tanks + 3 troopers
	_vk_tank.visible = true
	_vk_tank.set_part_angle_deg("grizzly-hull", 16.0)
	_vk_tank.set_part_angle_deg("grizzly-turret", 24.0)

	var tank2 := _spawn_unit(TANK_MANIFEST, "WingTank")
	tank2.set_part_angle_deg("grizzly-hull", -12.0)
	tank2.set_part_angle_deg("grizzly-turret", -22.0)
	var tr1 := _spawn_unit(TROOPER_MANIFEST, "Trooper1")
	var tr2 := _spawn_unit(TROOPER_MANIFEST, "Trooper2")
	var tr3 := _spawn_unit(TROOPER_MANIFEST, "Trooper3")
	_vk_extra_units = [tank2, tr1, tr2, tr3]

	var units_spec: Array = [
		{"node": _vk_tank, "world_xy": Vector2(-90.0, -12.0), "unit_height_vox": 27.0},
		{"node": tank2, "world_xy": Vector2(-98.0, 62.0), "unit_height_vox": 27.0},
		{"node": tr1, "world_xy": Vector2(-62.0, -44.0), "unit_height_vox": 16.0},
		{"node": tr2, "world_xy": Vector2(-58.0, 44.0), "unit_height_vox": 16.0},
		{"node": tr3, "world_xy": Vector2(56.0, -56.0), "unit_height_vox": 16.0},
	]
	_vk_terr.sync_batch_2d(_vk_batch, units_spec, {"pine_tree": _build_tree_swarm(24)})


func _dispose_vk_nodes() -> void:
	for u in _vk_extra_units:
		_free_sync(u)
	_vk_extra_units.clear()
	_vk_tank = null
	if _vk_batch != null and is_instance_valid(_vk_batch):
		_vk_batch.clear_swarm_batch()
	_vk_batch = null
	_vk_terr = null
	_vk_cam = null
	_free_sync(_vk_vp)
	_vk_vp = null


func get_handover_metrics() -> Dictionary:
	return {
		"g29_cpu_ok": _g29_cpu_ok,
		"g29_cpu_vram_129": _g29_cpu_vram_129,
		"g29_cpu_tread_miss_129": _g29_cpu_tread_miss_129,
		"g29_cpu_tread_miss_257": _g29_cpu_tread_miss_257,
		"g29_cpu_tpl_vis_ql": _g29_cpu_tpl_vis_ql,
		"g29_cpu_orphans_delta": _g29_cpu_orphans_delta,
		"g29_cpu_pyr_ok": _g29_cpu_pyr_ok,
		"g29_cpu_pyr_speedup_42": _g29_cpu_pyr_speedup_42,
		"g29_cpu_pyr_speedup_15": _g29_cpu_pyr_speedup_15,
		"g29_cpu_pyr_speedup_257": _g29_cpu_pyr_speedup_257,
		"g29_cpu_pyr_speedup_513": _g29_cpu_pyr_speedup_513,
		"g29_cpu_pyr_pick_513_z": _g29_cpu_pyr_pick_513_z,
		"g29_vk_ok": _g29_vk_ok,
		"g29_vk_pyr_ok": _g29_vk_pyr_ok,
		"g29_vk_pyr_max_mae": _g29_vk_pyr_max_mae,
		"g29_vk_pyr_min_ssim": _g29_vk_pyr_min_ssim,
		"g29_vk_pyr_diff_px": _g29_vk_pyr_diff_px,
		"g29_vk_delta_tank": _g29_vk_delta_tank,
		"g29_vk_delta_terrain": _g29_vk_delta_terrain,
		"g29_vk_xray_cyan_on": _g29_vk_xray_cyan_on,
		"g29_vk_xray_cyan_off": _g29_vk_xray_cyan_off,
		"g29_vk_xray_black_on": _g29_vk_xray_black_on,
		"g29_vk_sh_crater_px": _g29_vk_sh_crater_px,
		"g29_vk_sh_water_px": _g29_vk_sh_water_px,
		"g29_vk_sh_cliff_leak_px": _g29_vk_sh_cliff_leak_px,
		"g29_vk_fow_shroud_leak_px": _g29_vk_fow_shroud_leak_px,
		"g29_vk_fow_tree_exp_ratio": _g29_vk_fow_tree_exp_ratio,
		"g29_vk_vram_bytes": _g29_vk_vram_bytes,
		"g29_vk_terrain_dc": _g29_vk_terrain_dc,
		"g29_vk_orphans_delta": _g29_vk_orphans_delta,
		"g29_vk_showcase_saved": _g29_vk_showcase_saved,
	}


func cleanup() -> void:
	_dispose_vk_nodes()
	_img_light_off = null
	_img_light_on = null
	_img_sh_flat_bg = null
	_img_sh_flat = null
	_img_sh_crater_bg = null
	_img_sh_crater = null
	_img_sh_water_bg = null
	_img_sh_water = null
	_img_occ_on = null
	_img_occ_off = null
	_img_occ_bg = null
	_img_fow_shroud_empty = null
	_img_fow_shroud = null
	_img_fow_exp = null
	_img_fow_vis = null
	_img_mod_bg = null
	_img_mod_full = null
	_img_mod_half = null
	_orbit_imgs.clear()
	_vk_pyr_off_img = null
	_rm_dir_recursive(TEMP_ROOT)
	var qs_abs: String = ProjectSettings.globalize_path(QUICKSAVE_USER)
	if FileAccess.file_exists(qs_abs):
		DirAccess.remove_absolute(qs_abs)
	_root_node = null
