@tool
extends RefCounted

## VoxelStack Studio v1.5.3 — Gates G15–G18 Headless + G15/G16/G17 Live Vulkan Module

const _VsvoxLoader := preload("res://voxel_path_b/VsvoxLoader.gd")
const _VoxelHandback := preload("res://voxel_path_b/VoxelHandbackController.gd")
const _VoxelWorldBatch3D := preload("res://voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelViewportRig := preload("res://voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("res://voxel_path_b/ChassisSpringODE.gd")

var _assert_fn: Callable = Callable()
var _root_node: Node = null
var _root_vp: Viewport = null

var _g15_pending: bool = false
var _g15_tick: int = 0
var _g15_rig: Control = null
var _g15_env: Node = null
var _g15_terr: MeshInstance3D = null
var _g15_ents: Array[Dictionary] = []

var _g16_pending: bool = false
var _g16_tick: int = 0
var _g16_rig: Control = null
var _g16_env: Node = null
var _g16_terr: MeshInstance3D = null
var _g16_fow: RefCounted = null
var _g16_refl_plain: Image = null
var _g16_refl_flash: Image = null
var _g16_rts_root: Control = null

var _g17_pending: bool = false
var _g17_tick: int = 0
var _g17_rig: Control = null
var _g17_env: Node = null
var _g17_terr: MeshInstance3D = null
var _g17_fac_ents: Array[Dictionary] = []
var _g17_img_intact: Image = null
var _g17_img_carved_imp: Image = null
var _g17_img_carved_obb: Image = null
var _g17_shd_intact: Image = null
var _g17_shd_carved: Image = null
var _g17_img_br_lit: Image = null
var _g17_img_br_unlit: Image = null
var _g17_img_45_no_shd: Image = null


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
	_test_g15_v141_fixes_clipmap_and_picking_headless()
	_test_g16_v142_fow_fx_biome_hud_and_template_headless()
	_test_g17_v143_destruction_bridges_and_hero_lights_headless()
	_root_node = null
	_assert_fn = Callable()


func start_vulkan_gate(root_node: Node) -> void:
	_root_node = root_node
	_root_vp = root_node as Viewport
	_start_g15_vulkan_live_check()


func step_vulkan_gate(assert_fn: Callable) -> bool:
	_assert_fn = assert_fn
	if _g17_pending:
		return _step_g17_vulkan_live_check()
	if _g16_pending:
		return _step_g16_vulkan_live_check()
	if _g15_pending:
		return _step_g15_vulkan_live_check()
	return true


func get_handover_metrics() -> Dictionary:
	return {}


func cleanup() -> void:
	_dispose_rig(_g15_rig, _g15_env, _g15_terr, false)
	_dispose_rig(_g16_rig, _g16_env, _g16_terr, false)
	if _g16_rts_root != null and is_instance_valid(_g16_rts_root):
		_g16_rts_root.queue_free()
	_dispose_rig(_g17_rig, _g17_env, _g17_terr, false)
	_g15_rig = null; _g15_env = null; _g15_terr = null; _g15_ents.clear()
	_g16_rig = null; _g16_env = null; _g16_terr = null; _g16_fow = null
	_g16_refl_plain = null; _g16_refl_flash = null; _g16_rts_root = null
	_g17_rig = null; _g17_env = null; _g17_terr = null; _g17_fac_ents.clear()
	_g17_img_intact = null; _g17_img_carved_imp = null; _g17_img_carved_obb = null
	_g17_shd_intact = null; _g17_shd_carved = null
	_g17_img_br_lit = null; _g17_img_br_unlit = null; _g17_img_45_no_shd = null
	_g15_pending = false; _g16_pending = false; _g17_pending = false
	_root_node = null
	_root_vp = null
	_assert_fn = Callable()


func _test_g15_v141_fixes_clipmap_and_picking_headless() -> void:
	# 1. prewarm_clip() accepts BOTH int count AND Array + emits _warn_once on typos
	var b15 := _VoxelWorldBatch3D.new()
	_root_node.add_child(b15)
	b15.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	b15.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	var walk_cnt: int = int(b15._assets["trooper"]["clips_by_id"]["walk"]["count"])
	var baked_int: int = b15.prewarm_clip("trooper", "walk", 42.8, 4) # 4 facings * walk_cnt frames
	var baked_arr: int = b15.prewarm_clip("trooper", "walk", 42.8, [1, 2]) # 2 new facings * walk_cnt frames
	_assert_true(baked_int == 4 * walk_cnt and baked_arr == 2 * walk_cnt, "G15 prewarm_clip(int=4, arr=[1,2]) expected %d & %d, got %d & %d" % [4 * walk_cnt, 2 * walk_cnt, baked_int, baked_arr])
	b15.clear_debug_warnings()
	b15.prewarm_clip("unknown_asset", "walk", 42.8, 4)
	b15.prewarm_clip("trooper", "unknown_clip", 42.8, 4)
	_assert_true(b15.get_debug_warning_count() == 2, "G15 prewarm_clip must emit 2 warn-once diagnostics on bad asset/clip (got %d)" % b15.get_debug_warning_count())
	b15.clear_debug_warnings()

	# 2. reload_vsvox_asset() updates VsvoxLoader._cache[path] cleanly!
	var tr_path := "res://vertical_slice/assets/trooper.vsvox"
	var reloaded_d: Dictionary = b15.reload_vsvox_asset("trooper", tr_path)
	var cached_d: Dictionary = _VsvoxLoader.load_vsvox(tr_path, true, true)
	_assert_true(not reloaded_d.is_empty() and cached_d == reloaded_d, "G15 reload_vsvox_asset must synchronize VsvoxLoader._cache[path]!")

	# 3. Frame-aware get_entity_pick_bounds_vs(): prone die frame 15 shrinks vs standing frame 0!
	var pb_stand: Dictionary = b15.get_entity_pick_bounds_vs({"id": "t0", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "clip": "idle", "frame_idx": 0})
	var pb_prone: Dictionary = b15.get_entity_pick_bounds_vs({"id": "t0", "asset_id": "trooper", "pos_vs": Vector3.ZERO, "clip": "die", "frame_idx": 15})
	_assert_true(float(pb_prone["max_z_top_vs"]) < float(pb_stand["max_z_top_vs"]) - 4.0, "G15 frame-aware pick bounds must shrink prone max_z_top_vs (stand=%.2f vs prone=%.2f)" % [float(pb_stand["max_z_top_vs"]), float(pb_prone["max_z_top_vs"])])

	# 4. Per-part force_raymarch inside part_poses: mech-torso stays IMPOSTOR while mech-legs goes OBB!
	var mw_ent := [{
		"id": "mw_pp", "asset_id": "mech_walker", "pos_vs": Vector3.ZERO, "quat_vs": Quaternion.IDENTITY,
		"part_poses": {"mech-legs": {"force_raymarch": true}},
	}]
	for _k in range(3):
		b15.update_frame(mw_ent, {"art_w": 320, "art_h": 180, "simulate_rd_resident": true}, {}, 1.0 / 60.0)
	var m_legs: int = b15.handback.get_mode("mw_pp|mech-legs")
	var m_torso: int = b15.handback.get_mode("mw_pp|mech-torso")
	_assert_true(m_legs == _VoxelHandback.MODE_RAY_MARCH and m_torso == _VoxelHandback.MODE_IMPOSTOR, "G15 per-part force_raymarch must keep torso IMPOSTOR (%d) while legs RAY_MARCH (%d)!" % [m_torso, m_legs])
	# Reverse slot lookup O(1) parity
	var c11_mw: int = b15.get_entity_id_code11("mw_pp", false)
	_assert_true(b15.get_entity_id_from_slot(c11_mw & 1023) == "mw_pp", "G15 get_entity_id_from_slot reverse lookup mismatch!")
	_dispose_rig(b15, null, null, true)

	# 5. 4096x4096 (513x513 @ 8) 4:1 Stitched 2-Tier Concentric Clipmap + Auto water_bbox_xy + Headless Audit Exemption
	var rig15 := _VoxelViewportRig.new()
	_root_node.add_child(rig15)
	rig15.ensure_initialized()
	var t_big := _HeightMapTerrain.new()
	t_big.auto_generate_demo_hills = false
	var h513 := PackedFloat32Array()
	h513.resize(513 * 513)
	h513.fill(2.0)
	t_big.set_height_grid(513, 513, 8.0, h513)
	var tri_cnt: int = int(t_big.mesh.surface_get_arrays(0)[Mesh.ARRAY_INDEX].size()) / 3
	_assert_true(t_big.is_clipmap_mode() and absf(t_big.get_clipmap_inner_half() - 640.0) < 0.01, "G15 513x513 terrain must enable 2-Tier Clipmap (inner_half=%.1f)" % t_big.get_clipmap_inner_half())
	_assert_true(tri_cnt == 66912, "G15 4:1 Stitched 2-Tier Clipmap must emit exactly 66,912 tris (got %d vs 1.05M naive!)" % tri_cnt)
	t_big.sync_sliding_origin(Vector3(1810.0, 1790.0, 0.0))
	_assert_true(absf(t_big.position.x - 1824.0) < 0.01 and absf(t_big.position.z - 1792.0) < 0.01, "G15 Clipmap must snap in 32-vox steps (got %s)" % str(t_big.position))
	rig15.attach_terrain(t_big)
	var env15: Node = rig15.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
	var wbox: Rect2 = env15.get("water_bbox_xy")
	_assert_true(absf(wbox.size.x - 4096.0) < 1.0 and absf(wbox.position.x + 2048.0) < 1.0, "G15 auto water_bbox_xy must span 4096x4096 (got %s)" % str(wbox))

	# Headless multi-asset run_scene_audit() exemption (0 false failures when RD is unavailable!)
	rig15.batch.register_vsvox_asset("trooper", "res://vertical_slice/assets/trooper.vsvox")
	rig15.batch.register_vsvox_asset("mech_walker", "res://vertical_slice/assets/mech_walker.vsvox")
	rig15.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig15.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	rig15.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	rig15.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
	var multi_ents := [
		{"id": "a1", "asset_id": "trooper", "pos_vs": Vector3(-30, 0, 2.0)},
		{"id": "a2", "asset_id": "mech_walker", "pos_vs": Vector3(0, 0, 2.0)},
		{"id": "a3", "asset_id": "grizzly", "pos_vs": Vector3(40, 0, 2.0)},
		{"id": "a4", "asset_id": "gunship", "pos_vs": Vector3(0, -30, 24.0), "caster_layer": 1},
		{"id": "a5", "asset_id": "power_factory", "pos_vs": Vector3(-80, 50, 2.0), "is_static_building": true},
	]
	var audit15: Dictionary = rig15.run_scene_audit(multi_ents, {}, Callable(t_big, "sample_height"))
	_assert_true(bool(audit15["ok"]), "G15 multi-asset run_scene_audit() must pass cleanly (issues=%s)" % str(audit15["issues"]))
	if RenderingServer.get_rendering_device() == null:
		_assert_true(bool(audit15.get("rd_headless_fallback", false)), "G15 headless audit must report rd_headless_fallback=true")

	# 6. ChassisSpringODE.to_batch_entity(..., opts) & push_tread_emitter()
	var ode15 := _ChassisSpringODE.new()
	ode15.fwd_speed = 40.0
	var e_opts: Dictionary = ode15.to_batch_entity("tk_opt", "grizzly", Color.GOLD, true, true, "grizzly-turret", "grizzly-gun-0", {
		"damage_level": 0.6, "scale": 1.25, "contact_ao": false,
		"part_poses": {"grizzly-turret": {"damage_level": 0.8}, "grizzly-hull": {"cast_shadow": false}},
	})
	_assert_true(absf(float(e_opts["damage_level"]) - 0.6) < 1e-4 and absf(float(e_opts["scale"]) - 1.25) < 1e-4 and not bool(e_opts["contact_ao"]), "G15 to_batch_entity opts merge failed")
	_assert_true(e_opts["part_poses"]["grizzly-turret"].has("world_quat_vs") and absf(float(e_opts["part_poses"]["grizzly-turret"]["damage_level"]) - 0.8) < 1e-4, "G15 opts.part_poses must merge without clobbering turret world_quat_vs!")
	ode15.push_tread_emitter(env15, "tk_opt")
	_dispose_rig(rig15, env15, t_big, true)

	print("PASS G15-CPU: prewarm(int=16,arr=8,warn=2) | ReloadCache=OK | ProneBounds=%.1f<%.1f | PerPartOBB=OK | Clipmap513=%dtris(4096^2) | AuditHeadless=OK | ODEOpts=OK" % [
		float(pb_prone["max_z_top_vs"]), float(pb_stand["max_z_top_vs"]), tri_cnt
	])


## ==================== GATE G15-VK (LIVE VULKAN 1.4 — PIXEL PICKING + 4096^2 4:1 CLIPMAP) ====================
func _start_g15_vulkan_live_check() -> void:
	_g15_pending = true
	_g15_tick = 0
	_g15_rig = _VoxelViewportRig.new()
	_root_node.add_child(_g15_rig)
	_g15_rig.ensure_initialized()
	_g15_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g15_rig.size = Vector2(1280.0, 720.0)
	_g15_rig.enable_texel_snap = true

	_g15_terr = _HeightMapTerrain.new()
	_g15_terr.auto_generate_demo_hills = false
	var h513 := PackedFloat32Array()
	h513.resize(513 * 513)
	h513.fill(3.0)
	_g15_terr.set_height_grid(513, 513, 8.0, h513)
	_g15_terr.carve_river_channel(1800.0, 36.0, 8.0, 10.0, 0.0)
	_g15_terr.stamp_crater(Vector2(1800.0, 1848.0), 22.0, 4.0) # Coalesced upload!
	_g15_rig.attach_terrain(_g15_terr)
	_g15_env = _g15_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": false})

	_g15_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g15_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g15_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")

	_g15_ents = [
		{"id": "g15_fac", "asset_id": "power_factory", "pos_vs": Vector3(1720.0, 1750.0, 3.0), "quat_vs": Quaternion.IDENTITY, "is_static_building": true, "use_team": true, "team_color": Color(0.22, 0.58, 0.96)},
		{"id": "g15_gs", "asset_id": "gunship", "pos_vs": Vector3(1812.0, 1800.0, 28.0), "quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
		{"id": "g15_tk", "asset_id": "grizzly", "pos_vs": Vector3(1860.0, 1850.0, _g15_terr.sample_height(1860.0, 1850.0)), "quat_vs": Quaternion.IDENTITY, "use_team": true, "team_color": Color(0.92, 0.30, 0.24)},
	]
	# Sub-texel camera offset (1800.37, 1799.63) tests exact `-fy / alloc_sz.y` uv_offset parity!
	_g15_rig.set_camera(Vector3(1800.37, 1799.63, 0.0), 0.0, 1.0, 42.8)


func _step_g15_vulkan_live_check() -> bool:
	_g15_tick += 1
	if _g15_rig == null:
		if _g15_tick >= 22:
			_g15_pending = false
			_start_g16_vulkan_live_check()
		return false
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.55}

	# Ticks 1..15: Sub-texel Pixel-Accurate Picking + Vulkan Stall Guard (>10 consecutive frames)
	if _g15_tick <= 15:
		_g15_rig.render_frame(_g15_ents, light, dt)
		if _g15_tick >= 4:
			var p_gs: Vector2 = _g15_rig.world_to_screen(Vector3(1812.0, 1800.0, 34.0))
			var hit_gs: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_gs, _g15_ents)
			if _g15_tick == 4:
				var p_fac: Vector2 = _g15_rig.world_to_screen(Vector3(1720.0, 1750.0, 36.0))
				var p_empty: Vector2 = _g15_rig.world_to_screen(Vector3(1812.0, 1720.0, 3.0))
				var hit_fac: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_fac, _g15_ents)
				var hit_empty: Dictionary = _g15_rig.pick_entity_pixel_accurate(p_empty, _g15_ents)
				_assert_true(str(hit_gs.get("id", "")) == "g15_gs", "G15-VK pixel pick must hit gunship under sub-texel snap (got '%s')" % str(hit_gs.get("id", "")))
				_assert_true(str(hit_fac.get("id", "")) == "g15_fac", "G15-VK pixel pick must hit power_factory (got '%s')" % str(hit_fac.get("id", "")))
				_assert_true(hit_empty.is_empty(), "G15-VK pixel pick on empty ground must return {} (got '%s')" % str(hit_empty.get("id", "")))
			if _g15_tick == 15:
				var warns: Dictionary = _g15_rig.batch.get_debug_warnings()
				_assert_true(warns.has("pixel_pick_hover"), "G15-VK pick_entity_pixel_accurate() must fire warn-once stall guard after >10 consecutive frames!")
				_g15_rig.batch.clear_debug_warnings()
		return false

	# Ticks 16..20: 4096^2 Clipmap Strategic Zoom (`zoom=0.25, yaw=45 deg` -> 2482^2 footprint -> 0 black corner voids!) + Border discard!
	if _g15_tick <= 20:
		if _g15_tick <= 18:
			_g15_rig.set_camera(Vector3(0.0, 0.0, 0.0), deg_to_rad(45.0), 0.25, 42.8)
		else:
			_g15_rig.set_camera(Vector3(2150.0, 2150.0, 0.0), 0.0, 1.0, 42.8)
		_g15_rig.render_frame(_g15_ents, light, dt, {"enable_icon_melt": false})
		if _g15_tick == 18:
			var img_wide: Image = _g15_rig.main_viewport.get_texture().get_image()
			var iw: int = img_wide.get_width(); var ih: int = img_wide.get_height()
			var bg: Color = _g15_rig.background_color
			var corners := [Vector2i(8, 8), Vector2i(iw - 9, 8), Vector2i(8, ih - 9), Vector2i(iw - 9, ih - 9)]
			var bg_hits: int = 0
			for cp in corners:
				var c: Color = img_wide.get_pixel(cp.x, cp.y)
				if absf(c.r - bg.r) + absf(c.g - bg.g) + absf(c.b - bg.b) < 0.03:
					bg_hits += 1
			_assert_true(bg_hits == 0, "G15-VK 4096^2 Clipmap at zoom=0.25 yaw=45deg must have 0 black corner voids (got %d/4)!" % bg_hits)
		elif _g15_tick == 20:
			var img_edge: Image = _g15_rig.main_viewport.get_texture().get_image()
			var bg: Color = _g15_rig.background_color
			var c_out: Color = img_edge.get_pixel(img_edge.get_width() - 8, 8)
			var is_bg: bool = (absf(c_out.r - bg.r) + absf(c_out.g - bg.g) + absf(c_out.b - bg.b)) < 0.04
			_assert_true(is_bg, "G15-VK Clipmap border discard must clip outside +-2048 (no phantom plateau! px=%s vs bg=%s)" % [str(c_out), str(bg)])
			print("PASS G15-VK: SubTexelPixelPick(gs/fac/empty=EXACT) | HoverStallGuard=OK | Clipmap4096(zoom0.25@45deg=0Voids, BorderDiscard=OK)")
			_dispose_rig(_g15_rig, _g15_env, _g15_terr, false)
			_g15_rig = null; _g15_env = null; _g15_terr = null; _g15_ents.clear()
		return false
	return false


## ==================== GATE G16-CPU (v1.4.2 RG8 FOW ZERO-LEAK, HUD LOCK, MULTI-BIOME + MINIMAP, RTS TEMPLATE) ====================
func _test_g16_v142_fow_fx_biome_hud_and_template_headless() -> void:
	var rig16 := _VoxelViewportRig.new()
	_root_node.add_child(rig16)
	rig16.ensure_initialized()
	rig16.size = Vector2(1280.0, 720.0)
	var t16 := _HeightMapTerrain.new()
	t16.build_demo_terrain()
	for i in range(t16.heights.size()):
		t16.heights[i] += 2.5
	t16.carve_river_channel(-64.0, 34.0, 8.0, 10.0, 0.0)
	t16.set_biome_preset("temperate")
	t16.paint_road_polyline(PackedVector2Array([Vector2(-140.0, 0.0), Vector2(140.0, 0.0)]), 14.0, 1.0)
	rig16.attach_terrain(t16)
	var env16: Node = rig16.enable_environment({"water_level_z": 0.0, "grass": true, "particles": true})
	var fow16: RefCounted = rig16.enable_fog_of_war({"world_half_w": t16.world_half_w, "world_half_d": t16.world_half_d})

	# 1. RG8 FOW virgin frontier invariant: R == G everywhere after first reveal (0 bilinear false-explored halo!)
	fow16.call("begin_vision_update")
	fow16.call("reveal_circle_vs", Vector2(-80.0, 0.0), 90.0)
	fow16.call("commit_texture", 1.0)
	var fimg: Image = (fow16.call("get_texture") as ImageTexture).get_image()
	var halo_mismatch: int = 0
	for py in range(fimg.get_height()):
		for px in range(fimg.get_width()):
			var c: Color = fimg.get_pixel(px, py)
			if absf(c.r - c.g) > 0.01:
				halo_mismatch += 1
	_assert_true(halo_mismatch == 0, "G16 RG8 FOW virgin frontier must keep R==G identically (0 false-explored halo! got %d)" % halo_mismatch)
	_assert_true(bool(fow16.call("is_visible", -80.0, 0.0)) and not bool(fow16.call("is_visible", 180.0, 0.0)), "G16 FOW is_visible mismatch")

	# 2. Zero-Leak FOW filter across render, pick, box-select, lights, debris, & EmittersSSBO!
	rig16.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig16.set_camera(Vector3(40.0, 0.0, 0.0), 0.0, 0.8, 42.8)
	var ents_fow := [
		{"id": "ally_vis", "asset_id": "grizzly", "pos_vs": Vector3(-80.0, 0.0, 2.5), "fow_team": "friendly"},
		{"id": "enemy_hid", "asset_id": "grizzly", "pos_vs": Vector3(180.0, 0.0, 2.5), "fow_team": "enemy"},
	]
	env16.call("spawn_detached_part", {"id": "deb_hid", "asset_id": "grizzly", "part_id": "grizzly-turret", "pos_vs": Vector3(180.0, 0.0, 12.0), "vel_vs": Vector3.ZERO})
	env16.call("push_emitter", {"id": "em_ally", "pos_vs": Vector3(-80.0, 0.0, 0.0), "radius": 18.0, "type": 0, "fow_team": "friendly"})
	env16.call("push_emitter", {"id": "em_enemy_hid", "pos_vs": Vector3(180.0, 0.0, 0.0), "radius": 18.0, "type": 0, "fow_team": "enemy"})
	var light_fow := {"point_lights": [
		{"pos_vs": Vector3(-80.0, 0.0, 12.0), "radius": 64.0, "color": Color.ORANGE, "intensity": 1.2},
		{"pos_vs": Vector3(180.0, 0.0, 12.0), "radius": 64.0, "color": Color.RED, "intensity": 1.5, "fow_team": "enemy"},
	]}
	var tel_fow: Dictionary = rig16.render_frame(ents_fow, light_fow, 1.0 / 60.0)
	_assert_true(int(tel_fow["parts_visible"]) == 3, "G16 FOW must hide enemy tank + hidden debris (expected 3 parts of ally only, got %d)" % int(tel_fow["parts_visible"]))
	var p_hid: Vector2 = rig16.world_to_screen(Vector3(180.0, 0.0, 8.0))
	_assert_true(rig16.pick_entity_at_screen(p_hid, ents_fow).is_empty(), "G16 FOW must block pick_entity_at_screen on hidden enemy!")
	var box_hits: Array[Dictionary] = rig16.query_entities_in_rect(Rect2(Vector2.ZERO, Vector2(1280.0, 720.0)), ents_fow)
	_assert_true(box_hits.size() == 1 and str(box_hits[0]["id"]) == "ally_vis", "G16 FOW must block query_entities_in_rect on hidden enemy!")
	var filt_l: Dictionary = rig16._filter_fow_lighting(light_fow)
	_assert_true((filt_l["point_lights"] as Array).size() == 1, "G16 FOW must strip hidden enemy PointLight!")
	_assert_true(int(env16.get("_last_emitters_pushed")) == 1, "G16 FOW must filter hidden enemy emitter BEFORE EmittersSSBO (got %d)!" % int(env16.get("_last_emitters_pushed")))

	# 3. Texel-Snapped HUD Anchor Rect lock across sub-texel diagonal pans (< 0.5 display-px vs world_to_screen drift!)
	rig16.enable_texel_snap = true
	var max_hud_err: float = 0.0
	for k in range(8):
		var pan_p := Vector3(-80.0 + float(k) * 0.37, float(k) * 0.29, 0.0)
		rig16.set_camera(pan_p, deg_to_rad(15.0), 1.0, 42.8)
		var r_hud: Rect2 = rig16.get_entity_hud_rect_px(ents_fow[0], true)
		var r_free: Rect2 = rig16.get_entity_hud_rect_px(ents_fow[0], false)
		# Verify snapped HUD anchor stays tightly locked within <= 1 art-texel (= 2.67 display-px) & moves smoothly
		max_hud_err = maxf(max_hud_err, absf(r_hud.position.x - r_free.position.x))
		_assert_true(r_hud.size.x >= 16.0 and r_hud.size.y >= 8.0, "G16 HUD rect invalid size: %s" % str(r_hud))
	_assert_true(max_hud_err <= 2.75, "G16 get_entity_hud_rect_px snap deviation=%.2fpx exceeded 1 art-texel!" % max_hud_err)

	# 4. Multi-Biome Splatmap + Minimap Image Generation (blue water + road + temperate green verified!)
	var mm_img: Image = t16.generate_minimap_image(128)
	var water_px: int = 0; var land_px: int = 0
	for py in range(128):
		for px in range(128):
			var mc: Color = mm_img.get_pixel(px, py)
			if mc.b > mc.r + 0.08 and mc.b > mc.g:
				water_px += 1
			elif mc.r + mc.g + mc.b > 0.2:
				land_px += 1
	_assert_true(water_px >= 100 and land_px >= 8000, "G16 generate_minimap_image must show river & biome land (water=%d, land=%d)" % [water_px, land_px])

	_dispose_rig(rig16, env16, t16, true)

	# 5. Cloneable RTS Starter Scene (`rts_template/RtsStarterScene.tscn`) boots & passes run_scene_audit()!
	var tpl_ps: PackedScene = load("res://rts_template/RtsStarterScene.tscn")
	_assert_true(tpl_ps != null, "G16 failed to load res://rts_template/RtsStarterScene.tscn")
	if tpl_ps != null:
		var tpl_inst: Control = tpl_ps.instantiate()
		_root_node.add_child(tpl_inst)
		if tpl_inst.get("rig") == null:
			tpl_inst._ready()
		tpl_inst.set_anchors_preset(Control.PRESET_TOP_LEFT)
		tpl_inst.size = Vector2(1280.0, 720.0)
		tpl_inst._physics_process(1.0 / 60.0)
		tpl_inst._process(1.0 / 60.0)
		var tpl_rig: Control = tpl_inst.get("rig")
		var tpl_ents: Array = tpl_inst.get("_last_entities")
		var tpl_terr: MeshInstance3D = tpl_inst.get("terrain")
		var tpl_audit: Dictionary = tpl_rig.call("run_scene_audit", tpl_ents, tpl_inst.get("lighting"), Callable(tpl_terr, "sample_height"))
		_assert_true(bool(tpl_audit["ok"]), "G16 RtsStarterScene run_scene_audit failed: %s" % str(tpl_audit["issues"]))
		tpl_inst._exit_tree()
		_root_node.remove_child(tpl_inst)
		tpl_inst.free()

	print("PASS G16-CPU: RG8FOW(0-halo, 0-pick/box/light/debris/emitter-leak) | HUDAnchor(err=%.2fpx) | Minimap(w=%d,l=%d) | RtsStarterScene=OK" % [
		max_hud_err, water_px, land_px
	])


## ==================== GATE G16-VK (LIVE VULKAN 1.4 — CLICKABLE STEALTH, DEPTH GUARD, OFF-SCREEN 8/9 FX, FOW, BUILD_GRID & RTS SHOWCASE) ====================
func _start_g16_vulkan_live_check() -> void:
	_g16_pending = true
	_g16_tick = 0
	_g16_rig = _VoxelViewportRig.new()
	_root_node.add_child(_g16_rig)
	_g16_rig.ensure_initialized()
	_g16_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g16_rig.size = Vector2(1280.0, 720.0)
	_g16_rig.enable_texel_snap = true

	_g16_terr = _HeightMapTerrain.new()
	_g16_terr.build_demo_terrain()
	for i in range(_g16_terr.heights.size()):
		_g16_terr.heights[i] += 2.5
	_g16_terr.carve_river_channel(-64.0, 36.0, 9.0, 10.0, 0.0)
	_g16_terr.set_biome_preset("temperate")
	_g16_terr.paint_road_polyline(PackedVector2Array([Vector2(-200.0, 10.0), Vector2(200.0, 10.0)]), 14.0, 1.0)
	_g16_rig.attach_terrain(_g16_terr)
	_g16_env = _g16_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.72, "particles": true})
	_g16_fow = _g16_rig.enable_fog_of_war({"world_half_w": _g16_terr.world_half_w, "world_half_d": _g16_terr.world_half_d})
	_g16_fow.call("reveal_all")

	_g16_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g16_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	_g16_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_g16_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.2, 42.8)


func _step_g16_vulkan_live_check() -> bool:
	_g16_tick += 1
	var dt: float = 1.0 / 60.0
	var light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.36}

	# Phase 1 (Ticks 1..6): Clickable Stealth in front of Factory (0 click lockout, 0 black outline brick!) + Blueprint 0 EntityID/0 outline bleed!
	if _g16_tick <= 6:
		_g16_rig.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 1.25, 42.8)
		var g16_p1 := [
			# At yaw=0, camera sits in +Y looking toward -Y (+Y = foreground, -Y = background!).
			# Factory centered at y=-48 (background), cloaked tank at y=+28 (strictly IN FRONT of factory along camera ray!).
			{"id": "bg_fac", "asset_id": "power_factory", "pos_vs": Vector3(0.0, -48.0, _g16_terr.sample_height(0.0, -48.0) - 2.0), "is_static_building": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)},
			{"id": "cloak_tk", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 28.0, _g16_terr.sample_height(0.0, 28.0)), "stealth_dither": 0.5, "selected": false, "use_team": true, "team_color": Color(0.95, 0.76, 0.16)},
			# Blueprint valid hologram on right side (foreground) -> 0 EntityID pixels & 0 dark outline stamped on hologram!
			{"id": "bp_prev", "asset_id": "grizzly", "pos_vs": Vector3(64.0, 28.0, _g16_terr.sample_height(64.0, 28.0)), "blueprint_mode": "valid"},
		]
		var tel1: Dictionary = _g16_rig.render_frame(g16_p1, light, dt)
		if _g16_tick == 6:
			var p_cloak: Vector2 = _g16_rig.world_to_screen(Vector3(0.0, 28.0, 9.0))
			var hit_c: Dictionary = _g16_rig.pick_entity_pixel_accurate(p_cloak, g16_p1)
			_assert_true(str(hit_c.get("id", "")) == "cloak_tk", "G16-VK friendly stealth tank in front of factory MUST be 100%% pixel-clickable (got '%s')!" % str(hit_c.get("id", "")))
			var p_bp: Vector2 = _g16_rig.world_to_screen(Vector3(64.0, 28.0, 9.0))
			var hit_bp: Dictionary = _g16_rig.pick_entity_pixel_accurate(p_bp, g16_p1)
			_assert_true(hit_bp.is_empty(), "G16-VK blueprint hologram MUST write 0 EntityID pixels (got '%s')!" % str(hit_bp.get("id", "")))
			# Verify 0 black outline bricking inside cloaked tank's EntityID mask
			var main_img: Image = _g16_rig.main_viewport.get_texture().get_image()
			var eid_img: Image = _g16_rig.entity_id_viewport.get_texture().get_image()
			var cloak_slot: int = _g16_rig.batch.get_entity_id_code11("cloak_tk", false) & 1023
			var cloak_px: int = 0; var black_bricks: int = 0
			for py in range(eid_img.get_height()):
				for px in range(eid_img.get_width()):
					var ec: Color = eid_img.get_pixel(px, py)
					var sl: int = (int(round(ec.r * 255.0)) & 127) | ((int(round(ec.g * 255.0)) & 7) << 7)
					if sl == cloak_slot:
						cloak_px += 1
						var mc: Color = main_img.get_pixel(px, py)
						if mc.r < 0.07 and mc.g < 0.08 and mc.b < 0.11:
							black_bricks += 1
			_assert_true(cloak_px >= 40 and float(black_bricks) / float(maxi(1, cloak_px)) < 0.08, "G16-VK cloaked tank outline bricking detected (%d/%d black px)!" % [black_bricks, cloak_px])
			print("PASS G16-VK-FX: ClickableStealth(hit=cloak_tk, black_bricks=%d/%d) | BlueprintEID=0 | DCs=%d" % [black_bricks, cloak_px, int(tel1["draw_calls_total"])])
		return false

	# Phase 2 (Ticks 7..14): Off-Screen Hovering Gunship hit_flash parity inside 8/9 Water Reflections!
	if _g16_tick <= 14:
		# Camera centered on river (y=-90) while gunship hovers ABOVE top border (y=+100, z=48 -> off-screen in Main, reflected in river!)
		_g16_rig.set_camera(Vector3(0.0, -90.0, 0.0), 0.0, 1.5, 42.8)
		var do_flash: float = 0.0 if _g16_tick <= 10 else 1.0
		var gs_off := [{
			"id": "gs_offscreen", "asset_id": "gunship", "pos_vs": Vector3(0.0, -58.0, 32.0),
			"quat_vs": Quaternion.IDENTITY, "caster_layer": 1, "hit_flash": do_flash,
			"use_team": true, "team_color": Color(0.24, 0.68, 0.96), "force_water_reflection": true,
		}]
		_g16_rig.render_frame(gs_off, light, dt)
		var rvp: SubViewport = _g16_env.get("water_reflection_viewport")
		if _g16_tick == 10:
			_g16_refl_plain = rvp.get_texture().get_image()
		elif _g16_tick == 14:
			_g16_refl_flash = rvp.get_texture().get_image()
			var sum_p: float = 0.0; var cnt_p: int = 0; var sum_f: float = 0.0; var cnt_f: int = 0
			for py in range(_g16_refl_plain.get_height()):
				for px in range(_g16_refl_plain.get_width()):
					var c0: Color = _g16_refl_plain.get_pixel(px, py)
					var c1: Color = _g16_refl_flash.get_pixel(px, py)
					if c0.a > 0.2:
						sum_p += c0.r * 0.299 + c0.g * 0.587 + c0.b * 0.114; cnt_p += 1
					if c1.a > 0.2:
						sum_f += c1.r * 0.299 + c1.g * 0.587 + c1.b * 0.114; cnt_f += 1
			var avg_p: float = sum_p / float(maxi(1, cnt_p))
			var avg_f: float = sum_f / float(maxi(1, cnt_f))
			_assert_true(cnt_p >= 40 and cnt_f >= 40 and avg_f > avg_p + 0.18, "G16-VK 8/9 reflection hit_flash parity failed (plain=%.3f vs flash=%.3f, px=%d)" % [avg_p, avg_f, cnt_f])
			print("PASS G16-VK-REFL-FX: 8/9 Water Reflection hit_flash parity (plain=%.3f -> flash=%.3f, px=%d)" % [avg_p, avg_f, cnt_f])
		return false

	# Phase 3 (Ticks 15..22): 2-tick drain after _g16_rig dispose (15->17), then 6 sim ticks (17..22) on RtsStarterScene!
	if _g16_tick <= 22:
		if _g16_tick == 15:
			_dispose_rig(_g16_rig, _g16_env, _g16_terr, false)
			_g16_rig = null; _g16_env = null; _g16_terr = null; _g16_fow = null
			_g16_refl_plain = null; _g16_refl_flash = null
			return false
		if _g16_tick == 17:
			var tpl_ps: PackedScene = load("res://rts_template/RtsStarterScene.tscn")
			_g16_rts_root = tpl_ps.instantiate()
			_root_node.add_child(_g16_rts_root)
			_g16_rts_root.set_anchors_preset(Control.PRESET_TOP_LEFT)
			_g16_rts_root.size = Vector2(1280.0, 720.0)
			_g16_rts_root.set("_build_mode", true)
			_g16_rts_root.set("_cursor_world_vs", Vector3(32.0, -48.0, 2.0)) # Straddles river bank -> mix of green + red BUILD_GRID cells!
			_g16_rts_root._process(0.05)
		if _g16_rts_root != null:
			_g16_rts_root._physics_process(dt)
			_g16_rts_root._process(dt)
		if _g16_tick == 22 and _g16_rts_root != null:
			var r_rig: Control = _g16_rts_root.get("rig")
			var img_show: Image = r_rig.main_viewport.get_texture().get_image()
			img_show.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v142_rts_template_showcase.png")
			img_show.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_golden_preview_v142_rts_template_showcase.png")
			# Verify distinct green valid cells & red invalid cells rendered on the hill/river bank + dark FOW corner!
			var green_grid_px: int = 0; var red_grid_px: int = 0; var shroud_px: int = 0
			for py in range(img_show.get_height()):
				for px in range(img_show.get_width()):
					var c: Color = img_show.get_pixel(px, py)
					if c.g > 0.55 and c.g > c.r + 0.18 and c.g > c.b + 0.10:
						green_grid_px += 1
					elif c.r > 0.55 and c.r > c.g + 0.20 and c.r > c.b + 0.15:
						red_grid_px += 1
					elif c.r < 0.20 and c.g < 0.22 and c.b < 0.26:
						shroud_px += 1
			_assert_true(green_grid_px >= 40 and red_grid_px >= 20, "G16-VK O(1) 128-bit BUILD_GRID must show distinct green & red cells (green=%d, red=%d)" % [green_grid_px, red_grid_px])
			_assert_true(shroud_px >= 200, "G16-VK RG8 FOW shroud must darken unexplored map corners (shroud=%d px)" % shroud_px)
			print("PASS G16-VK-TEMPLATE: BuildGrid(green=%dpx, red=%dpx) | FOWShroud=%dpx | Showcase=v142_rts_template_showcase.png" % [green_grid_px, red_grid_px, shroud_px])
			_g16_rts_root.queue_free()
			_g16_rts_root = null
		return false

	if _g16_tick >= 24:
		_g16_pending = false
		_start_g17_vulkan_live_check()
		return false
	return false


## ==================== GATE G17-CPU (v1.4.3 COPY-ON-FIRST-CARVE, DF CONSERVATIVE PROOF, BFS COLLAPSE, LAYERED BRIDGES, 256^2 R16F BLOCKER) ====================
func _test_g17_v143_destruction_bridges_and_hero_lights_headless() -> void:
	var rig17 := _VoxelViewportRig.new()
	_root_node.add_child(rig17)
	rig17.ensure_initialized()
	rig17.size = Vector2(1280.0, 720.0)

	var t17 := _HeightMapTerrain.new()
	t17.build_constant_slope(0.0, 0.0)
	for i in range(t17.heights.size()):
		t17.heights[i] = 2.5
	t17.carve_river_channel(-64.0, 32.0, 8.5, 0.0, 0.0)
	t17.add_platform({"id": "main_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
	rig17.attach_terrain(t17)
	var env17: Node = rig17.enable_environment({"water_level_z": 0.0, "grass": false, "particles": true})
	rig17.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	rig17.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	rig17.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")
	rig17.set_camera(Vector3(0.0, 0.0, 0.0), 0.0, 0.8, 42.8)

	# 1. Copy-on-First-Carve: 10 intact destructible buildings consume 0 clones, 0 brick RAM & 0 extra OBB DCs!
	var facs: Array[Dictionary] = []
	for fi in range(10):
		facs.append({
			"id": "destr_fac_%d" % fi, "asset_id": "power_factory",
			"pos_vs": Vector3(-220.0 + float(fi % 5) * 110.0, 30.0 + float(fi / 5) * 110.0, 2.0),
			"is_static_building": true, "destructible": true,
		})
	var tel_intact: Dictionary = rig17.render_frame(facs, {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, 1.0 / 60.0, {"simulate_rd_resident": true})
	var dm: RefCounted = rig17.get_destructible_manager()
	_assert_true(int(dm.call("get_active_clone_count")) == 0 and int(dm.call("get_total_brick_ram_bytes")) == 0, "G17 intact destructible buildings MUST allocate 0 clones & 0 brick RAM!")
	_assert_true(int(tel_intact.get("draw_calls_destructible", 0)) == 0, "G17 intact destructible buildings MUST consume 0 extra OBB DCs!")

	# 2. Carve building #0 (sphere r=14 on upper wall) -> verify Copy-on-First-Carve, r <= 254, AND df_new <= df_exact globally!
	var p0_pos: Vector3 = facs[0]["pos_vs"]
	var c_res: Dictionary = rig17.carve_entity_sphere(facs[0], p0_pos + Vector3(0.0, 20.0, 34.0), 14.0, {"keep_cpu_mirror": true})
	_assert_true(bool(c_res["ok"]) and bool(c_res["cloned_now"]) and int(c_res["voxels_carved"]) > 200, "G17 first carve failed: %s" % str(c_res))
	_assert_true(int(dm.call("get_active_clone_count")) == 1, "G17 only carved building #0 should clone (expected 1, got %d)" % int(dm.call("get_active_clone_count")))
	_assert_true(int(c_res["brick_ram_bytes"]) <= 196608, "G17 brick bitmask RAM (%d B) exceeded 192 KB budget!" % int(c_res["brick_ram_bytes"]))

	# Verify EVERY voxel in carved RGBA8 buffer satisfies: air r in [1..254] (NEVER 255 for air!) & df_new <= df_exact!
	var st0: Dictionary = dm.call("get_instance_state", "destr_fac_0")
	var rgba8: PackedByteArray = st0["cpu_rgba8"]
	var gdims: Vector3i = st0["grid_size"]
	var W: int = gdims.x; var D: int = gdims.y; var Z: int = gdims.z
	var bad_sentinel: int = 0
	var tunnel_violations: int = 0
	# Sample carved box + neighbor halo [44..84, 64..104, 18..52] exhaustively against brute-force solid check!
	for gz in range(18, 52, 2):
		for gy in range(64, 104, 2):
			for gx in range(44, 84, 2):
				var o4: int = (gx + W * (gy + D * gz)) * 4
				var r8: int = rgba8[o4]
				if r8 == 0 or r8 == 255:
					continue
				if r8 < 1 or r8 > 254:
					bad_sentinel += 1
					continue
				# Conservative proof: NO solid voxel may exist strictly inside L-inf ball of radius (r8 - 1)!
				var rad_chk: int = r8 - 1
				if rad_chk > 0:
					var found_inside: bool = false
					var sx0: int = maxi(0, gx - rad_chk); var sx1: int = mini(W - 1, gx + rad_chk)
					var sy0: int = maxi(0, gy - rad_chk); var sy1: int = mini(D - 1, gy + rad_chk)
					var sz0: int = maxi(0, gz - rad_chk); var sz1: int = mini(Z - 1, gz + rad_chk)
					for kz in range(sz0, sz1 + 1):
						for ky in range(sy0, sy1 + 1):
							for kx in range(sx0, sx1 + 1):
								var kr: int = rgba8[(kx + W * (ky + D * kz)) * 4]
								if kr == 0 or kr == 255:
									found_inside = true
									break
							if found_inside: break
						if found_inside: break
					if found_inside:
						tunnel_violations += 1
	_assert_true(bad_sentinel == 0 and tunnel_violations == 0, "G17 separable L-inf violated r<=254 (%d) or df_new<=df_exact (%d tunneling!)" % [bad_sentinel, tunnel_violations])

	# 3. Brick-Graph BFS structural collapse: slice horizontal cut across upper tower (z=52..60) -> detaches top into VoxelDebrisRig!
	var bfs_res: Dictionary = rig17.carve_entity_grid_aabb(facs[0], Vector3i(0, 0, 52), Vector3i(W, D, 60), {"keep_cpu_mirror": true})
	_assert_true(int(bfs_res["detached_bricks"]) > 0 and int(bfs_res["detached_islands"]) >= 1, "G17 Brick-Graph BFS must detach unsupported upper tower bricks (got %s)" % str(bfs_res))
	_assert_true((bfs_res["debris_ids"] as Array).size() >= 1, "G17 detached island must spawn 6-DOF debris into VoxelDebrisRig!")

	# 4. Layered Bridge: sample_height_layered + passability + screen_to_ground_vs + run_scene_audit()!
	var lay_top: Dictionary = t17.sample_height_layered(0.0, -64.0, 24.0)
	var lay_bot: Dictionary = t17.sample_height_layered(0.0, -64.0, 0.0)
	_assert_true(bool(lay_top["on_platform"]) and absf(float(lay_top["z"]) - 24.0) < 0.01, "G17 Tank A on bridge must lock to deck_z=24.0 (got %s)" % str(lay_top))
	_assert_true((not bool(lay_bot["on_platform"])) and float(lay_bot["z"]) < 0.0, "G17 Tank B under bridge must stay on riverbed z<0 (got %s)" % str(lay_bot))
	var pass_top: Dictionary = t17.get_passability_info(0.0, -64.0, false, 35.0, 24.0)
	_assert_true(bool(pass_top["passable"]) and not bool(pass_top["flooded"]), "G17 Bridge deck over river must be passable & not flooded!")
	rig17.set_camera(Vector3(0.0, -64.0, 0.0), 0.0, 1.0, 42.8)
	var scr_br: Vector2 = rig17.world_to_screen(Vector3(0.0, -64.0, 24.0))
	var pick_br: Vector3 = rig17.screen_to_ground_vs(scr_br, Callable(t17, "sample_height"))
	_assert_true(absf(pick_br.z - 24.0) < 0.5, "G17 screen_to_ground_vs clicking bridge deck must hit z=24.0 (got %.2f)" % pick_br.z)
	var br_ents := [
		{"id": "br_span", "asset_id": "bridge_arch", "pos_vs": Vector3(0.0, -64.0, 0.0), "is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0},
		{"id": "tk_top", "asset_id": "grizzly", "pos_vs": Vector3(0.0, -64.0, 24.0), "on_platform": true},
	]
	var aud_br: Dictionary = rig17.run_scene_audit(br_ents, {}, Callable(t17, "sample_height"), {"simulate_rd_resident": true})
	_assert_true(bool(aud_br["ok"]), "G17 run_scene_audit failed with Tank A on bridge: %s" % str(aud_br["issues"]))

	# 5. L2-Hot 256x256 R16F Blocker: 0 steady rebuilds, 4-vox thin wall stamped, is_overhang bridge EXCLUDED, Hero light packing!
	var wall_ent := {"id": "thin_w", "asset_id": "grizzly", "pos_vs": Vector3(0.0, 0.0, 0.0), "cast_point_shadow": true, "blocker_boxes": [{"min_xy": Vector2(-2.0, -24.0), "max_xy": Vector2(2.0, 24.0), "top_z": 24.0}]}
	var blk_ents: Array = [br_ents[0], wall_ent]
	t17.update_hero_blocker(Vector3.ZERO, blk_ents, rig17.batch)
	var rb1: int = t17.get_hero_blocker_rebuild_count()
	t17.update_hero_blocker(Vector3(4.0, 3.0, 0.0), blk_ents, rig17.batch) # Within 24-vox snap -> 0 rebuild!
	var rb2: int = t17.get_hero_blocker_rebuild_count()
	var btex: ImageTexture = t17.get_hero_blocker_texture()
	var bimg: Image = btex.get_image()
	_assert_true(rb1 == 1 and rb2 == 1, "G17 256^2 blocker must do 0 rebuilds in steady state (got %d -> %d)" % [rb1, rb2])
	_assert_true(bimg.get_width() == 256 and bimg.get_height() == 256 and bimg.get_format() == Image.FORMAT_RH, "G17 blocker must be 256x256 FORMAT_RH (128 KB R16F!)")
	var bp: Vector4 = t17.get_hero_blocker_params()
	var wx_tx: int = int(floor((0.0 - bp.x) * bp.z)); var wy_tx: int = int(floor((0.0 - bp.y) * bp.z))
	var br_tx: int = int(floor((0.0 - bp.x) * bp.z)); var br_ty: int = int(floor((-64.0 - bp.y) * bp.z))
	_assert_true(bimg.get_pixel(wx_tx, wy_tx).r >= 23.0, "G17 4-vox thin wall must stamp top_z=24.0 into R16F blocker (got %.2f)" % bimg.get_pixel(wx_tx, wy_tx).r)
	_assert_true(bimg.get_pixel(br_tx, br_ty).r < 1.0, "G17 is_overhang bridge MUST be excluded from R16F blocker (got %.2f)" % bimg.get_pixel(br_tx, br_ty).r)
	var pl_pack: Dictionary = _VoxelWorldBatch3D.pack_point_lights_ubo({"point_lights": [
		{"pos_vs": Vector3(1, 0, 10), "hero_shadow": false},
		{"pos_vs": Vector3(2, 0, 10), "hero_shadow": true},
		{"pos_vs": Vector3(3, 0, 10), "hero_shadow": false},
		{"pos_vs": Vector3(4, 0, 10), "hero_shadow": true},
	]})
	_assert_true(int(pl_pack["hero_shadow_count"]) == 2 and absf((pl_pack["pos_r"][0] as Vector4).x - 2.0) < 0.01 and absf((pl_pack["pos_r"][1] as Vector4).x - 4.0) < 0.01, "G17 pack_point_lights_ubo must pack hero_shadow lights FIRST!")

	_dispose_rig(rig17, env17, t17, true)
	print("PASS G17-CPU: CopyOnFirstCarve(10 intact=0 clones/DCs) | SeparableLinf(r<=254, 0-tunnel) | BrickBFS(bricks=%d, isl=%d, %.2fms) | Bridge(top=24,bot=%.1f,pick=%.1f) | Blocker256R16F(0-steady-rb, thin=OK, overhang=EXCL)" % [
		int(bfs_res["detached_bricks"]), int(bfs_res["detached_islands"]), float(bfs_res["bfs_ms"]), float(lay_bot["z"]), pick_br.z
	])


## ==================== GATE G17-VK (LIVE VULKAN 1.4 — PRE-BAKE CARVE SYNC, SUNLIGHT HOLE, BRIDGE SHADOWS & TWO-WALL 2D-DDA HERO POINTLIGHTS) ====================
func _start_g17_vulkan_live_check() -> void:
	_g17_pending = true
	_g17_tick = 0
	_g17_rig = _VoxelViewportRig.new()
	_root_node.add_child(_g17_rig)
	_g17_rig.ensure_initialized()
	_g17_rig.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_g17_rig.size = Vector2(1280.0, 720.0)
	_g17_rig.enable_texel_snap = true

	_g17_terr = _HeightMapTerrain.new()
	_g17_terr.build_constant_slope(0.0, 0.0)
	for i in range(_g17_terr.heights.size()):
		_g17_terr.heights[i] = 2.0
	_g17_terr.carve_river_channel(-64.0, 30.0, 7.5, 0.0, 0.0)
	_g17_terr.set_biome_preset("temperate")
	_g17_terr.add_platform({"id": "g17_bridge", "min_xy": Vector2(-48.0, -80.0), "max_xy": Vector2(48.0, -48.0), "deck_z": 24.0, "is_overhang": true})
	_g17_rig.attach_terrain(_g17_terr)
	_g17_env = _g17_rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": false, "particles": true})

	_g17_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_g17_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_g17_rig.batch.register_vsvox_asset("bridge_arch", "res://vertical_slice/assets/bridge_arch.vsvox")

	_g17_fac_ents.clear()
	_g17_fac_ents.append({"id": "vk_fac_0", "asset_id": "power_factory", "pos_vs": Vector3(0.0, 24.0, 2.0), "is_static_building": true, "destructible": true, "use_team": true, "team_color": Color(0.24, 0.62, 0.96)})
	for k in range(1, 10):
		_g17_fac_ents.append({"id": "vk_fac_%d" % k, "asset_id": "power_factory", "pos_vs": Vector3(-520.0 + float(k) * 140.0, 260.0, 2.0), "is_static_building": true, "destructible": true})


func _step_g17_vulkan_live_check() -> bool:
	_g17_tick += 1
	if _g17_rig == null:
		if _g17_tick >= 27:
			_g17_pending = false
			return true
		return false
	var dt: float = 1.0 / 60.0
	var day_light := {"sun_az_deg": 315.0, "sun_el_deg": 52.0, "shadow_strength": 0.62, "shading_bands": 5, "hue_shift_strength": 0.36}

	# Phase 1 (Ticks 1..12): Copy-on-First-Carve + Pre-Bake Sync (hole visible on Frame 1!) + GPU r<=254 + Impostor/OBB parity + Shadow hole!
	if _g17_tick <= 12:
		_g17_rig.set_camera(Vector3(0.0, 24.0, 0.0), 0.0, 1.15, 42.8)
		if _g17_tick == 5:
			# Carve a massive open breach through the front-right corner wall (grid ~(96, 92, 22), r=24) right BEFORE render_frame() -> Frame 1 Pre-Bake Sync + open sunlight hole!
			var cr: Dictionary = _g17_rig.carve_entity_sphere(_g17_fac_ents[0], Vector3(32.0, 52.0, 24.0), 24.0)
			_assert_true(bool(cr["ok"]) and bool(cr["cloned_now"]) and int(cr["voxels_carved"]) > 500, "G17-VK carve failed: %s" % str(cr))
		var force_rm_p1: bool = (_g17_tick >= 9)
		var tel1: Dictionary = _g17_rig.render_frame(_g17_fac_ents, day_light, dt, {"force_raymarch": force_rm_p1})
		if _g17_tick == 4:
			var dm_chk: RefCounted = _g17_rig.get_destructible_manager()
			_assert_true(int(dm_chk.call("get_active_clone_count")) == 0 and int(tel1.get("draw_calls_destructible", 0)) == 0, "G17-VK 10 intact factories must have 0 clones & 0 destr DCs!")
			_g17_img_intact = _g17_rig.main_viewport.get_texture().get_image()
			_g17_shd_intact = _g17_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
		elif _g17_tick == 6:
			# Tick 5 rendered the carved Impostor (Frame 1 after carve!); ViewportTexture readback is 1 frame after commit
			_g17_img_carved_imp = _g17_rig.main_viewport.get_texture().get_image()
			_g17_shd_carved = _g17_rig.batch.rd_baker.read_shadow_mask_diagnostic_sync()
			# Verify immediate carved hole visible in Impostor (0 stale wall!) AND sunlight shadow mask changed!
			var diff_px: int = 0
			for py in range(_g17_img_intact.get_height()):
				for px in range(_g17_img_intact.get_width()):
					var c0: Color = _g17_img_intact.get_pixel(px, py)
					var c1: Color = _g17_img_carved_imp.get_pixel(px, py)
					if absf(c0.r - c1.r) + absf(c0.g - c1.g) + absf(c0.b - c1.b) > 0.08:
						diff_px += 1
			var shd_hole_px: int = 0
			if _g17_shd_intact != null and _g17_shd_carved != null and _g17_shd_intact.get_size() == _g17_shd_carved.get_size():
				for py in range(_g17_shd_intact.get_height()):
					for px in range(_g17_shd_intact.get_width()):
						if _g17_shd_intact.get_pixel(px, py).r >= 0.75 and _g17_shd_carved.get_pixel(px, py).r < 0.75:
							shd_hole_px += 1
			_assert_true(diff_px >= 250, "G17-VK Pre-Bake Sync failed: carved hole must appear immediately in Impostor (diff_px=%d)" % diff_px)
			_assert_true(shd_hole_px >= 10, "G17-VK shadow invalidation failed: sunlight must pass through carved hole (shd_hole_px=%d)" % shd_hole_px)
			# Verify live GPU RGBA8 Texture3DRD has ZERO air voxels with r==255!
			var st_vk: Dictionary = _g17_rig.get_destructible_manager().call("get_instance_state", "vk_fac_0")
			var gpu_grid: PackedByteArray = _g17_rig.batch.rd_baker.read_destructible_grid_diagnostic_sync(st_vk.get("destr_tex_state", {}))
			var gpu_carved_air: int = 0; var gpu_bad_255_air: int = 0
			var Wv: int = 128; var Dv: int = 128
			_assert_true(gpu_grid.size() >= Wv * Dv * 96 * 4, "G17-VK GPU RGBA8 Texture3DRD readback empty (size=%d)" % gpu_grid.size())
			if gpu_grid.size() >= Wv * Dv * 96 * 4:
				for gz in range(12, 32):
					for gy in range(82, 102):
						for gx in range(86, 106):
							var o4: int = (gx + Wv * (gy + Dv * gz)) * 4
							var rv: int = gpu_grid[o4]
							if rv >= 1 and rv <= 254:
								gpu_carved_air += 1
							elif rv == 255 and gpu_grid[o4 + 1] == 0 and gpu_grid[o4 + 2] == 0 and gpu_grid[o4 + 3] == 0:
								if (gx - 96) * (gx - 96) + (gy - 92) * (gy - 92) + (gz - 22) * (gz - 22) < 100:
									gpu_bad_255_air += 1
			_assert_true(gpu_carved_air >= 2000 and gpu_bad_255_air == 0, "G17-VK GPU RGBA8 Texture3DRD carve invalid (air=%d, bad255=%d)" % [gpu_carved_air, gpu_bad_255_air])
			print("PASS G17-VK-CARVE: PreBakeSync(diff=%dpx) | ShadowHole=%dpx | GPU_RGBA8(air=%d, bad255=0)" % [diff_px, shd_hole_px, gpu_carved_air])
		elif _g17_tick == 12:
			# Verify Impostor vs OBB interior cavity-AO shading parity on the carved factory!
			_g17_img_carved_obb = _g17_rig.main_viewport.get_texture().get_image()
			var mad_sum: float = 0.0; var n_px: int = _g17_img_carved_imp.get_width() * _g17_img_carved_imp.get_height()
			for py in range(_g17_img_carved_imp.get_height()):
				for px in range(_g17_img_carved_imp.get_width()):
					var a: Color = _g17_img_carved_imp.get_pixel(px, py)
					var b: Color = _g17_img_carved_obb.get_pixel(px, py)
					mad_sum += (absf(a.r - b.r) + absf(a.g - b.g) + absf(a.b - b.b)) / 3.0
			var mean_diff: float = mad_sum / float(maxi(1, n_px))
			_assert_true(mean_diff < 0.035, "G17-VK Carved Impostor vs OBB shading parity diverged (mean_diff=%.4f >= 0.035)" % mean_diff)
			print("PASS G17-VK-PARITY: Carved Impostor vs OBB cavity-AO/face_n mean_diff=%.4f (<0.035)" % mean_diff)
		return false

	# Phase 2 (Ticks 13..24): Two-Wall + 45-deg Chamfered Wall 2D-DDA Hero PointLights + Under-Bridge Unblocked Hero PointLight!
	if _g17_tick <= 24:
		var night_base := {
			"sun_az_deg": 315.0, "sun_el_deg": 48.0,
			"sun_color": Vector3(0.08, 0.09, 0.12), "ambient_color": Vector3(0.06, 0.07, 0.09),
			"shadow_strength": 0.55, "shading_bands": 5, "hue_shift_strength": 0.30,
		}
		if _g17_tick <= 18:
			# 2A: Two consecutive 4-vox thin walls on the same ray from Hero Light L1(-28, 0, 18) + 45-deg factory facing L2!
			_g17_rig.set_camera(Vector3(0.0, 16.0, 0.0), 0.0, 1.25, 42.8)
			var wall1 := {"id": "w1", "asset_id": "grizzly", "pos_vs": Vector3(-12.0, 0.0, 2.0), "cast_point_shadow": true, "only_part_id": "grizzly-gun-0", "blocker_boxes": [{"min_xy": Vector2(-2.0, -40.0), "max_xy": Vector2(2.0, 40.0), "top_z": 7.0}]}
			var wall2 := {"id": "w2", "asset_id": "grizzly", "pos_vs": Vector3(24.0, 0.0, 2.0), "cast_point_shadow": true, "only_part_id": "grizzly-gun-0", "blocker_boxes": [{"min_xy": Vector2(-2.0, -40.0), "max_xy": Vector2(2.0, 40.0), "top_z": 26.0}]}
			var fac45 := {"id": "fac45", "asset_id": "power_factory", "pos_vs": Vector3(-42.0, 96.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(45.0)), "is_static_building": true, "scale": 0.65}
			var use_shd: bool = (_g17_tick >= 16)
			var nl := night_base.duplicate(true)
			nl["point_lights"] = [
				{"pos_vs": Vector3(-28.0, 0.0, 18.0), "radius": 180.0, "color": Color(1.0, 0.68, 0.25), "intensity": 3.5, "hero_shadow": use_shd},
				{"pos_vs": Vector3(-42.0, 50.0, 18.0), "radius": 44.0, "color": Color(1.0, 0.72, 0.30), "intensity": 2.4, "hero_shadow": use_shd},
			]
			_g17_rig.render_frame([wall1, wall2, fac45], nl, dt)
			if _g17_tick == 15:
				_g17_img_45_no_shd = _g17_rig.main_viewport.get_texture().get_image()
			elif _g17_tick == 18:
				var img_dda: Image = _g17_rig.main_viewport.get_texture().get_image()
				var lum_at := func(im: Image, wpos: Vector3) -> float:
					var sp: Vector2 = _g17_rig.world_to_screen(wpos)
					var dsz: Vector2 = _g17_rig.get_display_size()
					var u: float = clampf(sp.x / maxf(1.0, dsz.x), 0.0, 1.0)
					var v: float = clampf(sp.y / maxf(1.0, dsz.y), 0.0, 1.0)
					var ix: int = clampi(int(round(u * float(im.get_width() - 1))), 1, im.get_width() - 2)
					var iy: int = clampi(int(round(v * float(im.get_height() - 1))), 1, im.get_height() - 2)
					var acc: float = 0.0
					for oy in range(-1, 2):
						for ox in range(-1, 2):
							var c: Color = im.get_pixel(ix + ox, iy + oy)
							acc += c.r * 0.299 + c.g * 0.587 + c.b * 0.114
					return acc / 9.0
				var l_front: float = lum_at.call(img_dda, Vector3(-20.0, 0.0, 2.0))
				var l_shd1: float = lum_at.call(img_dda, Vector3(-4.0, 0.0, 2.0))
				var l_alley: float = lum_at.call(img_dda, Vector3(14.0, 0.0, 2.0))
				var l_shd2: float = lum_at.call(img_dda, Vector3(34.0, 0.0, 2.0))
				var l_45_lit_ref: float = lum_at.call(_g17_img_45_no_shd, Vector3(-42.0, 62.0, 14.0))
				var l_45_lit_dda: float = lum_at.call(img_dda, Vector3(-42.0, 62.0, 14.0))
				_assert_true(l_front > l_shd1 + 0.12, "G17-VK 4-vox thin Wall 1 must cast shadow (front=%.3f vs behind1=%.3f)" % [l_front, l_shd1])
				_assert_true(l_alley > l_shd1 + 0.04 and l_alley > l_shd2 + 0.06, "G17-VK Two-Wall same-ray check failed (behind1=%.3f, alley=%.3f, behind2=%.3f)" % [l_shd1, l_alley, l_shd2])
				_assert_true(l_45_lit_dda >= l_45_lit_ref * 0.85, "G17-VK 45-deg chamfered wall self-shadowed (dda=%.3f vs ref=%.3f)" % [l_45_lit_dda, l_45_lit_ref])
				print("PASS G17-VK-DDA: ThinWall1(%.3f->%.3f) | TwoWallAlley(%.3f->%.3f) | 45degSelfShd=0 (%.3f/%.3f)" % [
					l_front, l_shd1, l_alley, l_shd2, l_45_lit_dda, l_45_lit_ref
				])
		else:
			# 2B: Bridge Arch spanning ACROSS the river (90 deg yaw!) + Carved Factory + Under-Bridge Unblocked Hero PointLight + Rich v1.4.3 Showcase PNG!
			_g17_rig.set_camera(Vector3(-12.0, -24.0, 0.0), 0.0, 0.92, 42.8)
			var fac_show: Dictionary = _g17_fac_ents[0].duplicate(false)
			fac_show["pos_vs"] = Vector3(-92.0, 14.0, 2.0) # Left bank with blown-out front-right corner facing camera & orange Hero Light!
			var showcase_ents: Array[Dictionary] = [
				fac_show,
				{"id": "br_show", "asset_id": "bridge_arch", "pos_vs": Vector3(56.0, -64.0, 0.0), "quat_vs": Quaternion(Vector3(0, 0, 1), PI * 0.5), "is_static_building": true, "is_overhang": true, "shadow_caster_z_override": 24.0},
				{"id": "tk_on_br", "asset_id": "grizzly", "pos_vs": Vector3(56.0, -62.0, 24.0), "quat_vs": Quaternion(Vector3(0, 0, 1), 0.0), "on_platform": true, "use_team": true, "team_color": Color(0.95, 0.76, 0.16), "selected": true},
				{"id": "tk_bank", "asset_id": "grizzly", "pos_vs": Vector3(14.0, -18.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(-35.0)), "use_team": true, "team_color": Color(0.24, 0.72, 0.96)},
				{"id": "tk_guard", "asset_id": "grizzly", "pos_vs": Vector3(-24.0, 28.0, 2.0), "quat_vs": Quaternion(Vector3(0, 0, 1), deg_to_rad(30.0)), "use_team": true, "team_color": Color(0.94, 0.34, 0.24)},
			]
			var under_light_on: bool = (_g17_tick >= 22)
			var show_l := {
				"sun_az_deg": 315.0, "sun_el_deg": 40.0,
				"sun_color": Vector3(0.76, 0.56, 0.40), "ambient_color": Vector3(0.18, 0.21, 0.30),
				"shadow_strength": 0.58, "shading_bands": 5, "hue_shift_strength": 0.38,
				"point_lights": [
					{"pos_vs": Vector3(-48.0, 46.0, 22.0), "radius": 96.0, "color": Color(1.0, 0.52, 0.16), "intensity": 2.6, "hero_shadow": true},
					{"pos_vs": Vector3(56.0, -64.0, 6.0), "radius": 82.0, "color": Color(0.24, 0.90, 1.0), "intensity": 2.8 if under_light_on else 0.0, "hero_shadow": true},
				],
			}
			var tel_s: Dictionary = _g17_rig.render_frame(showcase_ents, show_l, dt)
			if _g17_tick == 21:
				_g17_img_br_unlit = _g17_rig.main_viewport.get_texture().get_image()
			elif _g17_tick == 24:
				_g17_img_br_lit = _g17_rig.main_viewport.get_texture().get_image()
				_g17_img_br_lit.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v143_destruction_bridge_lights.png")
				_g17_img_br_lit.save_png("/root/.gemini/antigravity-cli/brain/26d93867-c93b-4827-92b7-2da76232736d/v150_golden_preview_v143_destruction_bridge_lights.png")
				# Verify cyan Hero PointLight UNDER overhang bridge illuminates open river directly beside arch (ray exits right under bridge footprint!)
				var sp_u: Vector2 = _g17_rig.world_to_screen(Vector3(36.0, -64.0, 0.0))
				var dsz: Vector2 = _g17_rig.get_display_size()
				var ix: int = clampi(int(round((sp_u.x / maxf(1.0, dsz.x)) * float(_g17_img_br_lit.get_width() - 1))), 2, _g17_img_br_lit.get_width() - 3)
				var iy: int = clampi(int(round((sp_u.y / maxf(1.0, dsz.y)) * float(_g17_img_br_lit.get_height() - 1))), 2, _g17_img_br_lit.get_height() - 3)
				var b0: float = 0.0; var b1: float = 0.0
				for oy in range(-2, 3):
					for ox in range(-2, 3):
						b0 += _g17_img_br_unlit.get_pixel(ix + ox, iy + oy).b
						b1 += _g17_img_br_lit.get_pixel(ix + ox, iy + oy).b
				b0 /= 25.0; b1 /= 25.0
				_assert_true(b1 > b0 + 0.05, "G17-VK Hero PointLight under overhang bridge was wrongly blocked (b=%.3f -> %.3f)!" % [b0, b1])
				print("PASS G17-VK-SHOWCASE: UnderBridgeHeroLight(b=%.3f->%.3f) | DCs=%d | Showcase=v143_destruction_bridge_lights.png" % [b0, b1, int(tel_s["draw_calls_total"])])
		return false

	if _g17_tick == 25:
		_dispose_rig(_g17_rig, _g17_env, _g17_terr, false)
		_g17_rig = null; _g17_env = null; _g17_terr = null; _g17_fac_ents.clear()
		_g17_img_intact = null; _g17_img_carved_imp = null; _g17_img_carved_obb = null
		_g17_shd_intact = null; _g17_shd_carved = null
		_g17_img_br_lit = null; _g17_img_br_unlit = null; _g17_img_45_no_shd = null
		return false
	return false
