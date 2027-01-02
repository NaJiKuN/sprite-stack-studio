extends Node2D

## 2D Voxel-Like Playable Starter Template Controller (`Game2DStarterScene.tscn`).
##
## Clean-room contract:
## - ZERO SDK `class_name` type annotations (`VoxelTerrainCanvas2D`, `SpriteStack2D`,
##   `SpriteStackBatch2D`). All SDK nodes are loaded dynamically via `_resolve_sdk_2d_dir()`
##   and typed strictly as built-in `Node2D` / `Node`.
## - Forces `render_mode = SINGLE_QUAD_FAST (1)` and `use_shared_outline_batch = true`
##   on every unit so per-pixel occlusion, X-Ray tag-4, Y-sort batching, and unified
##   point lights work identically across repo and clean-room SDK installs.

const _CameraRigScript := preload("Game2DCameraRig.gd")
const _HudScript := preload("Game2DHud.gd")

const MAP_NAMES: PackedStringArray = [
	"skirmish_valley",
	"urban_ruins",
	"arctic_ridge",
	"archipelago_straits",
	"desert_canyon",
]
const DEFAULT_MAP_NAME: String = "skirmish_valley"
const SWARM_KEY_TREES: String = "pine_tree"
const TREE_COUNT: int = 24
const TREE_SWARM_FLAGS: int = 2 # bit 0 = 0 (no X-Ray), bit 1 = 1 (fow_visible_in_explored = true)
const TREE_SWARM_FLAGS_FLEX: int = TREE_SWARM_FLAGS | 4 # bit 2 = 1 (flexible_foliage bend enabled)
const FOLIAGE_WIND_VEC_XY: Vector2 = Vector2(2.2, 0.8)
const ROTOR_DEMO_ID: String = "tpl2d_rotor_0"
const ROTOR_DEMO_ALT_VOX: float = 18.0
const ROTOR_DEMO_ORBIT_RADIUS: float = 56.0
const ROTOR_DEMO_ORBIT_SPEED_RAD: float = 0.55
const ROTOR_DEMO_DUST_INTERVAL_SEC: float = 0.22
const ROTOR_DEMO_FOW_RADIUS: float = 120.0
const ROTOR_BLUR_RADIUS_PX: float = 16.0
const ROTOR_BLUR_OFFSET_PX: Vector2 = Vector2(0.0, -16.0)
const FIXED_WING_DEMO_ID: String = "tpl2d_jet_0"
const FIXED_WING_ALT_VOX: float = 34.0
const FIXED_WING_ORBIT_RADIUS: float = 92.0
const FIXED_WING_ORBIT_SPEED_RAD: float = 0.85
const FIXED_WING_CONTRAIL_INTERVAL_SEC: float = 0.08
const BEACON_ARC_RADIUS_PX: float = 24.0
const TANK_GYRO_DEFORM_SCALE: float = 0.20
const TANK_RECOIL_IMPULSE: float = 2.8
const BRUSH_PARTING_RADIUS_VOX: float = 10.0
const BRUSH_PARTING_STRENGTH: float = 2.4
const RENDER_MODE_SINGLE_QUAD_FAST: int = 1
const TANK_MOVE_SPEED: float = 42.0
const TROOPER_MOVE_SPEED: float = 28.0
const TANK_FOW_RADIUS: float = 160.0
const TROOPER_FOW_RADIUS: float = 115.0
const TANK_RANGE_VOX: float = 140.0
const TROOPER_RANGE_VOX: float = 82.0
const MAX_TRANSIENT_LIGHTS: int = 16
const MUZZLE_FLASH_SEC: float = 0.16
const EXPLOSION_FLASH_SEC: float = 0.55
const VFX_PRESET_CYCLE: PackedStringArray = [
	"artillery_explosion",
	"emp_pulse",
	"armor_hit_spark",
	"water_impact",
	"building_collapse_dust",
]

@export var initial_map_name: String = DEFAULT_MAP_NAME
@export var quicksave_path: String = "user://game2d_quicksave.vst2d.json"
@export var start_with_fow: bool = true
@export var start_with_xray: bool = true

var _sdk_2d_dir: String = ""
var _terrain_script: Script = null
var _batch_script: Script = null
var _stack_script: Script = null
var _motion_script: Script = null
var _burrow_class: Script = null
var _jumpjet_class: Script = null
var _override_stack_class: Script = null

var _terrain: Node2D = null
var _batch: Node2D = null
var _camera_rig: Camera2D = null
var _hud: CanvasLayer = null

const PRESENTER_MODES: Dictionary = {
	"nearest": 0,
	"sharp_bilinear": 1,
	"integer": 2,
	"crt_subtle": 3,
}

var _presenter_mode: int = 0
var _presenter_src_size: Vector2i = Vector2i(640, 360)
var _presenter_saved_pixel_scale: float = 2.0
var _presenter_viewport: SubViewport = null
var _presenter_mirror_cam: Camera2D = null
var _presenter_layer: CanvasLayer = null
var _presenter_rect: TextureRect = null
var _presenter_material: ShaderMaterial = null
var _presenter_shader: Shader = null

var _current_map_name: String = DEFAULT_MAP_NAME
var _fow_enabled: bool = true
var _xray_enabled: bool = true
var _enhanced_water: bool = false
var _foliage_wind_enabled: bool = false
var _beacon_jet_enabled: bool = false
var _crater_tool_active: bool = false
var _searchlight_demo_enabled: bool = false
var _vpl_light_steps: int = 0
var _initialized: bool = false

var _units: Array[Dictionary] = []
var _selected_ids: Array[String] = []
var _burrow_bodies: Dictionary = {}
var _jumpjet_bodies: Dictionary = {}
var _override_stacks: Dictionary = {}
var _override_tokens: Dictionary = {}
var _trees: Array[Dictionary] = []
var _rotor_demo: Variant = null
var _fixed_wing_craft: Variant = null
var _transient_lights: Array[Dictionary] = []
var _last_cursor_world_xy: Vector2 = Vector2.ZERO
var _has_cursor_world: bool = false
var _last_shot_count: int = 0
var _hud_refresh_accum: float = 0.0
var _tactical_dirty: bool = false
var _sim_time_s: float = 0.0
var _vfx_preset_idx: int = 0
var _last_vfx_preset: String = ""


static func _resolve_sdk_2d_dir() -> String:
	for cand in ["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]:
		var probe: String = cand.path_join("VoxelTerrainCanvas2D.gd")
		if ResourceLoader.exists(probe) or FileAccess.file_exists(probe):
			return cand
	return "res://"


func _resolve_asset_manifest(asset_name: String) -> String:
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		var local_p: String = script_obj.resource_path.get_base_dir().path_join("assets/%s/metadata.json" % asset_name)
		if FileAccess.file_exists(local_p):
			return local_p
	var fallback_p: String = "res://template_2d/assets/%s/metadata.json" % asset_name
	return fallback_p


func _resolve_map_path(map_name: String) -> String:
	var safe_name: String = map_name.strip_edges()
	if safe_name.is_empty() or not MAP_NAMES.has(safe_name):
		safe_name = DEFAULT_MAP_NAME
	for cand in [
		"res://rts_template/maps/%s.vsmap.json" % safe_name,
		"res://template_2d/maps/%s.vsmap.json" % safe_name,
	]:
		if FileAccess.file_exists(cand):
			return cand
	return "res://rts_template/maps/%s.vsmap.json" % safe_name


func _ready() -> void:
	_sdk_2d_dir = _resolve_sdk_2d_dir()
	_terrain_script = load(_sdk_2d_dir.path_join("VoxelTerrainCanvas2D.gd")) as Script
	_batch_script = load(_sdk_2d_dir.path_join("SpriteStackBatch2D.gd")) as Script
	_stack_script = load(_sdk_2d_dir.path_join("SpriteStack2D.gd")) as Script
	_motion_script = load(_sdk_2d_dir.path_join("SpriteStackMotion2D.gd")) as Script
	if _terrain_script == null or _batch_script == null or _stack_script == null or _motion_script == null:
		push_error("[Game2DController] Failed to load 2D SDK scripts from: %s" % _sdk_2d_dir)
		return
	var motion_consts: Dictionary = _motion_script.get_script_constant_map()
	_burrow_class = motion_consts.get("SubterraneanBurrow2D", null) as Script
	_jumpjet_class = motion_consts.get("JumpjetBody2D", null) as Script
	_override_stack_class = motion_consts.get("LocomotionOverrideStack2D", null) as Script

	_fow_enabled = start_with_fow
	_xray_enabled = start_with_xray

	_terrain = _terrain_script.new() as Node2D
	_terrain.name = "TerrainCanvas2D"
	_terrain.z_index = -2
	add_child(_terrain)

	_batch = _batch_script.new() as Node2D
	_batch.name = "UnitsBatch2D"
	_batch.set("y_band_height", 48)
	_batch.set("outline_mode", 1)
	_batch.z_index = 0
	add_child(_batch)

	_camera_rig = _CameraRigScript.new() as Camera2D
	_camera_rig.name = "Game2DCameraRig"
	add_child(_camera_rig)
	_camera_rig.call("setup", _terrain)
	_camera_rig.connect("camera_changed", _on_camera_changed)

	_hud = _HudScript.new() as CanvasLayer
	_hud.name = "Game2DHud"
	add_child(_hud)
	_hud.call("setup_maps", MAP_NAMES, initial_map_name)
	_hud.call("sync_fow_button", _fow_enabled)
	_hud.call("sync_xray_button", _xray_enabled)
	_hud.call("sync_water_button", _enhanced_water)
	_hud.call("sync_foliage_button", _foliage_wind_enabled)
	_hud.call("sync_rotor_button", false)
	_hud.call("sync_beacon_button", false)
	_hud.call("sync_crater_tool_button", _crater_tool_active)
	_hud.call("sync_presenter_mode", _presenter_mode)
	_hud.call("sync_searchlight_button", _searchlight_demo_enabled)
	_hud.call("sync_vpl_steps", _vpl_light_steps)
	_hud.call("sync_burrow_button", false)
	_hud.connect("fow_toggled", set_fow_enabled)
	_hud.connect("xray_toggled", set_xray_enabled)
	_hud.connect("water_toggled", set_enhanced_water)
	_hud.connect("foliage_toggled", set_foliage_wind_enabled)
	_hud.connect("rotor_toggled", set_rotor_demo_enabled)
	_hud.connect("beacon_toggled", set_beacon_jet_demo_enabled)
	_hud.connect("crater_tool_toggled", set_crater_tool_active)
	_hud.connect("map_selected", _on_hud_map_selected)
	_hud.connect("fire_requested", func() -> void: _fire_default_artillery())
	_hud.connect("vfx_preset_pressed", func() -> void: trigger_vfx_preset_cycle())
	_hud.connect("quicksave_requested", func() -> void: quicksave())
	_hud.connect("quickload_requested", func() -> void: quickload())
	_hud.connect("presenter_mode_selected", func(mode_name: String) -> void: set_presenter_mode(mode_name))
	_hud.connect("searchlight_toggled", set_searchlight_demo_enabled)
	_hud.connect("vpl_steps_selected", set_vpl_light_steps)
	_hud.connect("sonic_wave_requested", func() -> void: trigger_demo_sonic_wave())
	_hud.connect("laser_beam_requested", func() -> void: trigger_demo_laser_beam())
	_hud.connect("burrow_toggled", func(on: bool) -> void: set_selected_burrow_enabled(on))
	_hud.connect("jumpjet_requested", func() -> void: trigger_selected_jumpjet())
	_hud.connect("minimap_pan_requested", _on_minimap_pan_requested)

	_initialized = true
	load_map(initial_map_name)
	set_process(true)
	set_process_unhandled_input(true)


func _exit_tree() -> void:
	set_process(false)
	set_process_unhandled_input(false)
	_initialized = false
	_transient_lights.clear()
	_clear_all_unit_motion()
	_clear_all_unit_fx()
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("clear_trauma_kick"):
		_camera_rig.call("clear_trauma_kick")
	set_beacon_jet_demo_enabled(false)
	despawn_rotor_demo_craft()
	_clear_all_trooper_brushes()
	_searchlight_demo_enabled = false
	if _terrain != null and is_instance_valid(_terrain):
		if _terrain.has_method("clear_searchlights"):
			_terrain.call("clear_searchlights")
		if _terrain.has_method("sync_searchlights_to_batch"):
			_terrain.call("sync_searchlights_to_batch", _batch)
		if _terrain.has_method("clear_tactical_waves"):
			_terrain.call("clear_tactical_waves")
		if _terrain.has_method("clear_air_field"):
			_terrain.call("clear_air_field")
		if _terrain.has_method("clear_water_wakes"):
			_terrain.call("clear_water_wakes", true)
		if _terrain.has_method("clear_point_lights"):
			_terrain.call("clear_point_lights")
		if _terrain.has_method("clear_tactical_rings"):
			_terrain.call("clear_tactical_rings")
	_clear_units()
	_trees.clear()
	if _batch != null and is_instance_valid(_batch):
		if _batch.has_method("clear_swarm_batch"):
			_batch.call("clear_swarm_batch")
	_selected_ids.clear()
	if _hud != null and is_instance_valid(_hud) and _hud.has_method("clear_minimap_texture"):
		_hud.call("clear_minimap_texture")
	_teardown_presenter_nodes(false, false)
	_burrow_class = null
	_jumpjet_class = null
	_override_stack_class = null
	_motion_script = null


func _process(delta: float) -> void:
	if not _initialized:
		return
	step_simulation(delta, false)


func _on_camera_changed(_center_vs: Vector2, _yaw_deg: float, _pitch_deg: float, _pixel_scale: float) -> void:
	if not _initialized:
		return
	if _presenter_viewport != null and is_instance_valid(_presenter_viewport):
		_sync_presenter_mirror_camera()
		_update_presenter_uniforms()
	_sync_scene()
	_update_hud_status()


static func resolve_presenter_mode(mode_name_or_int: Variant) -> int:
	if mode_name_or_int is int:
		var m: int = int(mode_name_or_int)
		return m if (m >= 0 and m <= 3) else 0
	if mode_name_or_int is float:
		var mf: int = int(floor(float(mode_name_or_int) + 0.5))
		return mf if (mf >= 0 and mf <= 3) else 0
	var s: String = str(mode_name_or_int).strip_edges().to_lower().replace("-", "_")
	return int(PRESENTER_MODES.get(s, 0))


static func compute_present_rect(src_size: Vector2, disp_size: Vector2, mode: int) -> Rect2:
	return _CameraRigScript.compute_present_rect(src_size, disp_size, mode)


static func screen_to_game_px(screen_xy: Vector2, src_size: Vector2, disp_size: Vector2, mode: int) -> Dictionary:
	return _CameraRigScript.screen_to_game_px(screen_xy, src_size, disp_size, mode)


static func game_to_screen_px(game_px: Vector2, src_size: Vector2, disp_size: Vector2, mode: int) -> Vector2:
	return _CameraRigScript.game_to_screen_px(game_px, src_size, disp_size, mode)


func get_presenter_mode() -> int:
	return _presenter_mode


func get_presenter_src_size() -> Vector2i:
	return _presenter_src_size


func _get_presenter_disp_size() -> Vector2:
	if is_inside_tree() and get_viewport() != null:
		var vs: Vector2 = get_viewport().get_visible_rect().size
		if vs.x > 0.0 and vs.y > 0.0:
			return vs
	return Vector2(1280.0, 720.0)


func _update_presenter_uniforms() -> void:
	if _presenter_material == null:
		return
	var disp_sz: Vector2 = _get_presenter_disp_size()
	_presenter_material.set_shader_parameter("presenter_mode", _presenter_mode)
	_presenter_material.set_shader_parameter("src_size_px", Vector2(_presenter_src_size))
	_presenter_material.set_shader_parameter("dst_size_px", disp_sz)


func _sync_presenter_mirror_camera() -> void:
	if _presenter_mirror_cam == null or not is_instance_valid(_presenter_mirror_cam):
		return
	if _camera_rig != null and is_instance_valid(_camera_rig):
		_presenter_mirror_cam.position = _camera_rig.position
		_presenter_mirror_cam.offset = _camera_rig.offset
		_presenter_mirror_cam.zoom = _camera_rig.zoom
	_presenter_mirror_cam.enabled = true
	if _presenter_mirror_cam.is_inside_tree():
		_presenter_mirror_cam.make_current()


func _snapshot_terrain_dynamic_state() -> Dictionary:
	var snap: Dictionary = {"wakes": [], "rotors": [], "blasts": [], "air_time": 0.0}
	if _terrain == null or not is_instance_valid(_terrain):
		return snap
	var wakes_v: Variant = _terrain.get("_wake_sources")
	if wakes_v is Dictionary:
		var wakes_d: Dictionary = wakes_v as Dictionary
		for wk in wakes_d.keys():
			var entry_v: Variant = wakes_d[wk]
			if entry_v is Dictionary:
				snap["wakes"].append((entry_v as Dictionary).duplicate(true))
	var rotors_v: Variant = _terrain.get("_rotor_sources")
	if rotors_v is Dictionary:
		var rotors_d: Dictionary = rotors_v as Dictionary
		for rk in rotors_d.keys():
			var r_entry: Variant = rotors_d[rk]
			if r_entry is Dictionary:
				snap["rotors"].append((r_entry as Dictionary).duplicate(true))
	var blasts_v: Variant = _terrain.get("_blast_waves")
	if blasts_v is Array:
		for bv in (blasts_v as Array):
			if bv is Dictionary:
				snap["blasts"].append((bv as Dictionary).duplicate(true))
	var at_v: Variant = _terrain.get("_air_time_sec")
	if at_v != null:
		snap["air_time"] = float(at_v)
	return snap


func _restore_terrain_dynamic_state(snap: Dictionary) -> void:
	if _terrain == null or not is_instance_valid(_terrain):
		return
	if _terrain.has_method("register_water_wake_source"):
		for wv in (snap.get("wakes", []) as Array):
			if wv is Dictionary:
				var wd: Dictionary = wv as Dictionary
				_terrain.call(
					"register_water_wake_source",
					str(wd.get("id", "")),
					wd.get("world_xy", Vector2.ZERO) as Vector2,
					wd.get("dir_xy", Vector2.RIGHT) as Vector2,
					float(wd.get("speed", 0.0)),
					float(wd.get("half_len", 8.0)),
					float(wd.get("half_w", 4.0)),
					bool(wd.get("reserved", false))
				)
	if _terrain.has_method("register_rotor_downwash_source"):
		for rv in (snap.get("rotors", []) as Array):
			if rv is Dictionary:
				var rd: Dictionary = rv as Dictionary
				_terrain.call(
					"register_rotor_downwash_source",
					str(rd.get("id", "")),
					rd.get("world_xy", Vector2.ZERO) as Vector2,
					float(rd.get("alt_vox", 0.0)),
					float(rd.get("strength", 0.0)),
					float(rd.get("radius_vox", 42.0)),
					float(rd.get("ge_height_vox", 28.0)),
					float(rd.get("flutter_amp", 0.22))
				)
	var blasts_snap: Array = snap.get("blasts", []) as Array
	if not blasts_snap.is_empty():
		var restored_blasts: Array[Dictionary] = []
		for bv in blasts_snap:
			if bv is Dictionary:
				restored_blasts.append((bv as Dictionary).duplicate(true))
		_terrain.set("_blast_waves", restored_blasts)
	_terrain.set("_air_time_sec", float(snap.get("air_time", 0.0)))
	if _terrain.has_method("step_air_field"):
		_terrain.call("step_air_field", 0.0)


func _reparent_scene_nodes(new_parent: Node, restore_dynamic: bool = true) -> void:
	if new_parent == null or not is_instance_valid(new_parent):
		return
	var snap: Dictionary = _snapshot_terrain_dynamic_state() if restore_dynamic else {}
	if _terrain != null and is_instance_valid(_terrain):
		var tp: Node = _terrain.get_parent()
		if tp != new_parent:
			if tp != null:
				tp.remove_child(_terrain)
			new_parent.add_child(_terrain)
	if _batch != null and is_instance_valid(_batch):
		var bp: Node = _batch.get_parent()
		if bp != new_parent:
			if bp != null:
				bp.remove_child(_batch)
			new_parent.add_child(_batch)
	if restore_dynamic:
		_register_tree_swarm()
		_restore_terrain_dynamic_state(snap)


func _teardown_presenter_nodes(reparent_to_self: bool, restore_dynamic: bool = true) -> void:
	var had_vp: bool = (_presenter_viewport != null and is_instance_valid(_presenter_viewport))
	if reparent_to_self and had_vp:
		_reparent_scene_nodes(self, restore_dynamic)
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("set_presenter_context"):
		_camera_rig.call("set_presenter_context", 0, Vector2.ZERO, null, null)
	if _presenter_rect != null and is_instance_valid(_presenter_rect):
		var rp: Node = _presenter_rect.get_parent()
		if rp != null:
			rp.remove_child(_presenter_rect)
		_presenter_rect.free()
	_presenter_rect = null
	if _presenter_layer != null and is_instance_valid(_presenter_layer):
		var lp: Node = _presenter_layer.get_parent()
		if lp != null:
			lp.remove_child(_presenter_layer)
		_presenter_layer.free()
	_presenter_layer = null
	if _presenter_mirror_cam != null and is_instance_valid(_presenter_mirror_cam):
		var cp: Node = _presenter_mirror_cam.get_parent()
		if cp != null:
			cp.remove_child(_presenter_mirror_cam)
		_presenter_mirror_cam.free()
	_presenter_mirror_cam = null
	if _presenter_viewport != null and is_instance_valid(_presenter_viewport):
		var vp_p: Node = _presenter_viewport.get_parent()
		if vp_p != null:
			vp_p.remove_child(_presenter_viewport)
		_presenter_viewport.free()
	_presenter_viewport = null
	_presenter_material = null
	_presenter_shader = null
	if reparent_to_self:
		if had_vp and _terrain != null and is_instance_valid(_terrain):
			_terrain.set("pixel_scale", _presenter_saved_pixel_scale)
		if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.is_inside_tree():
			_camera_rig.enabled = true
			_camera_rig.make_current()
	elif had_vp:
		if _terrain != null and not is_instance_valid(_terrain):
			_terrain = null
		if _batch != null and not is_instance_valid(_batch):
			_batch = null


func set_presenter_mode(mode_name_or_int: Variant, src_size: Vector2i = Vector2i.ZERO) -> int:
	var mode: int = resolve_presenter_mode(mode_name_or_int)
	if mode == 0:
		_presenter_mode = 0
		_teardown_presenter_nodes(true)
		if _initialized:
			_sync_scene()
			_update_hud_status()
		return 0

	var disp_sz: Vector2 = _get_presenter_disp_size()
	var eff_src: Vector2i = src_size
	if eff_src.x <= 0 or eff_src.y <= 0:
		var ps: int = maxi(1, int(floor(float(_camera_rig.get("pixel_scale")) + 0.5))) if _camera_rig != null else 2
		eff_src = Vector2i(maxi(1, int(floor(disp_sz.x / float(ps)))), maxi(1, int(floor(disp_sz.y / float(ps)))))
	_presenter_src_size = eff_src
	_presenter_mode = mode

	if _presenter_viewport == null or not is_instance_valid(_presenter_viewport):
		if _terrain != null and is_instance_valid(_terrain):
			_presenter_saved_pixel_scale = float(_terrain.get("pixel_scale"))
		if _presenter_shader == null:
			var shader_path: String = _sdk_2d_dir.path_join("pixel_presenter_2d.gdshader")
			_presenter_shader = load(shader_path) as Shader
			if _presenter_shader == null:
				push_error("[Game2DController] Failed to load pixel_presenter_2d.gdshader from: %s" % shader_path)
				_presenter_mode = 0
				return 0

		_presenter_viewport = SubViewport.new()
		_presenter_viewport.name = "PresenterSubViewport2D"
		_presenter_viewport.size = _presenter_src_size
		_presenter_viewport.disable_3d = true
		_presenter_viewport.transparent_bg = false
		_presenter_viewport.handle_input_locally = false
		_presenter_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		add_child(_presenter_viewport)

		_presenter_mirror_cam = Camera2D.new()
		_presenter_mirror_cam.name = "PresenterMirrorCamera2D"
		_presenter_mirror_cam.enabled = true
		_presenter_viewport.add_child(_presenter_mirror_cam)

		_presenter_material = ShaderMaterial.new()
		_presenter_material.shader = _presenter_shader

		_presenter_layer = CanvasLayer.new()
		_presenter_layer.name = "PresenterCanvasLayer2D"
		_presenter_layer.layer = 5
		add_child(_presenter_layer)

		_presenter_rect = TextureRect.new()
		_presenter_rect.name = "PresenterTextureRect2D"
		_presenter_rect.texture = _presenter_viewport.get_texture()
		_presenter_rect.material = _presenter_material
		_presenter_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_presenter_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_presenter_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_presenter_rect.stretch_mode = TextureRect.STRETCH_SCALE
		_presenter_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
		_presenter_layer.add_child(_presenter_rect)

		_reparent_scene_nodes(_presenter_viewport)
		if _terrain != null and is_instance_valid(_terrain):
			_terrain.set("pixel_scale", 1.0)
	else:
		_presenter_viewport.size = _presenter_src_size
		if _terrain != null and is_instance_valid(_terrain):
			_terrain.set("pixel_scale", 1.0)

	_sync_presenter_mirror_camera()
	_update_presenter_uniforms()
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("set_presenter_context"):
		_camera_rig.call("set_presenter_context", _presenter_mode, Vector2(_presenter_src_size), _presenter_viewport, _presenter_mirror_cam)
	if _initialized:
		_sync_scene()
		_update_hud_status()
	if _hud != null and is_instance_valid(_hud) and _hud.has_method("sync_presenter_mode"):
		_hud.call("sync_presenter_mode", _presenter_mode)
	return _presenter_mode


func pick_world_pos(screen_pos: Vector2) -> Vector3:
	if _camera_rig == null or not is_instance_valid(_camera_rig):
		return Vector3.ZERO
	return _camera_rig.call("pick_world_pos", screen_pos) as Vector3


func _on_hud_map_selected(map_name: String) -> void:
	load_map(map_name)


func _unregister_trooper_brush(u: Dictionary) -> void:
	if bool(u.get("brush_registered", false)):
		if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("unregister_rotor_downwash_source"):
			_terrain.call("unregister_rotor_downwash_source", "trooper_brush_%s" % str(u.get("id", "")))
		u["brush_registered"] = false


func _clear_all_unit_fx() -> void:
	for u in _units:
		var unode: Node2D = u.get("node", null) as Node2D
		if unode != null and is_instance_valid(unode) and unode.has_method("clear_fx"):
			unode.call("clear_fx")
	if _rotor_demo is Dictionary:
		var rnode: Node2D = (_rotor_demo as Dictionary).get("node", null) as Node2D
		if rnode != null and is_instance_valid(rnode) and rnode.has_method("clear_fx"):
			rnode.call("clear_fx")
	if _fixed_wing_craft is Dictionary:
		var fnode: Node2D = (_fixed_wing_craft as Dictionary).get("node", null) as Node2D
		if fnode != null and is_instance_valid(fnode) and fnode.has_method("clear_fx"):
			fnode.call("clear_fx")


func _clear_all_trooper_brushes() -> void:
	for u in _units:
		_unregister_trooper_brush(u)


func _clear_units() -> void:
	_clear_all_unit_motion()
	_clear_all_trooper_brushes()
	for u in _units:
		var node: Node2D = u.get("node", null) as Node2D
		if node != null and is_instance_valid(node):
			var p: Node = node.get_parent()
			if p != null:
				p.remove_child(node)
			node.free()
	_units.clear()
	_selected_ids.clear()


func _get_terrain_bounds() -> Vector2:
	var half_w: float = 512.0
	var half_d: float = 512.0
	if _terrain != null and is_instance_valid(_terrain):
		var gw_v: Variant = _terrain.get("_grid_w")
		var gh_v: Variant = _terrain.get("_grid_h")
		var cs_v: Variant = _terrain.get("_cell_size")
		if gw_v != null and gh_v != null and cs_v != null:
			var cs: float = maxf(0.1, float(cs_v))
			half_w = maxf(16.0, float(int(gw_v) - 1) * cs * 0.5)
			half_d = maxf(16.0, float(int(gh_v) - 1) * cs * 0.5)
	return Vector2(half_w, half_d)


func _is_cell_in_bounds(xy: Vector2) -> bool:
	var bounds: Vector2 = _get_terrain_bounds()
	return absf(xy.x) <= bounds.x - 16.0 and absf(xy.y) <= bounds.y - 16.0


func _is_cell_flooded(xy: Vector2) -> bool:
	if _terrain == null or not is_instance_valid(_terrain):
		return false
	if not _terrain.has_method("is_flooded"):
		return false
	return bool(_terrain.call("is_flooded", xy.x, xy.y))


func _get_water_level_z() -> float:
	if _terrain == null or not is_instance_valid(_terrain):
		return 0.0
	var wl_v: Variant = _terrain.get("_water_level_z")
	if wl_v != null and is_finite(float(wl_v)):
		var wl: float = float(wl_v)
		if wl > -900.0:
			return wl
	return 0.0


func _get_water_depth_vox(xy: Vector2) -> float:
	if not _is_cell_flooded(xy):
		return 0.0
	return maxf(0.0, _get_water_level_z() - _sample_ground_z(xy))


func _is_cell_dry(xy: Vector2) -> bool:
	if _terrain == null or not is_instance_valid(_terrain):
		return true
	if not _is_cell_in_bounds(xy):
		return false
	if _is_cell_flooded(xy):
		return false
	var wl_v: Variant = _terrain.get("_water_level_z")
	var wl: float = float(wl_v) if wl_v != null else -900.0
	if wl > -900.0 and _terrain.has_method("sample_height"):
		var hz: float = float(_terrain.call("sample_height", xy.x, xy.y))
		if hz < wl + 0.5:
			return false
	return true


func _find_deep_water_spawn_xy(
	preferred_xy: Vector2,
	min_depth_vox: float,
	min_spacing: float,
	existing_xy: Array[Vector2],
	search_radius: float = 420.0
) -> Dictionary:
	if _is_cell_in_bounds(preferred_xy) and _is_cell_flooded(preferred_xy):
		var pd: float = _get_water_depth_vox(preferred_xy)
		if pd >= min_depth_vox and _has_clear_spacing(preferred_xy, min_spacing, existing_xy):
			return {"ok": true, "xy": preferred_xy, "depth_vox": pd}
	var step_r: float = 16.0
	var ring_count: int = maxi(1, int(ceil(search_radius / step_r)))
	for ri in range(1, ring_count + 1):
		var r: float = float(ri) * step_r
		var samples: int = 16 if ri <= 4 else 24
		for ai in range(samples):
			var ang: float = TAU * float(ai) / float(samples)
			var cand := preferred_xy + Vector2(cos(ang), sin(ang)) * r
			if _is_cell_in_bounds(cand) and _is_cell_flooded(cand):
				var d: float = _get_water_depth_vox(cand)
				if d >= min_depth_vox and _has_clear_spacing(cand, min_spacing, existing_xy):
					return {"ok": true, "xy": cand, "depth_vox": d}
	var bounds: Vector2 = _get_terrain_bounds()
	var wy: float = -bounds.y + 32.0
	while wy <= bounds.y - 32.0:
		var wx: float = -bounds.x + 32.0
		while wx <= bounds.x - 32.0:
			var cand := Vector2(wx, wy)
			if _is_cell_in_bounds(cand) and _is_cell_flooded(cand):
				var d: float = _get_water_depth_vox(cand)
				if d >= min_depth_vox and _has_clear_spacing(cand, min_spacing * 0.5, existing_xy):
					return {"ok": true, "xy": cand, "depth_vox": d}
			wx += 24.0
		wy += 24.0
	return {"ok": false, "xy": preferred_xy, "depth_vox": 0.0}


func _find_dry_spawn_xy(
	preferred_xy: Vector2,
	min_spacing: float,
	existing_xy: Array[Vector2],
	search_radius: float = 360.0
) -> Vector2:
	if _is_cell_dry(preferred_xy) and _has_clear_spacing(preferred_xy, min_spacing, existing_xy):
		return preferred_xy
	var step_r: float = 16.0
	var ring_count: int = maxi(1, int(ceil(search_radius / step_r)))
	for ri in range(1, ring_count + 1):
		var r: float = float(ri) * step_r
		var samples: int = 16 if ri <= 4 else 24
		for ai in range(samples):
			var ang: float = TAU * float(ai) / float(samples)
			var cand := preferred_xy + Vector2(cos(ang), sin(ang)) * r
			if _is_cell_dry(cand) and _has_clear_spacing(cand, min_spacing, existing_xy):
				return cand
	# Wide map fallback sweep so units never spawn in water even on island maps
	var bounds: Vector2 = _get_terrain_bounds()
	var wy: float = -bounds.y + 32.0
	while wy <= bounds.y - 32.0:
		var wx: float = -bounds.x + 32.0
		while wx <= bounds.x - 32.0:
			var cand := Vector2(wx, wy)
			if _is_cell_dry(cand) and _has_clear_spacing(cand, min_spacing * 0.5, existing_xy):
				return cand
			wx += 24.0
		wy += 24.0
	return preferred_xy


static func _has_clear_spacing(cand: Vector2, min_spacing: float, existing_xy: Array[Vector2]) -> bool:
	if min_spacing <= 0.0:
		return true
	var min_sq: float = min_spacing * min_spacing
	for ex in existing_xy:
		if cand.distance_squared_to(ex) < min_sq:
			return false
	return true


func _sample_ground_z(xy: Vector2) -> float:
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("sample_height"):
		return float(_terrain.call("sample_height", xy.x, xy.y))
	return 0.0


func _sample_unit_surface_z(u: Dictionary, xy: Vector2) -> float:
	if bool(u.get("amphibious", false)) and _is_cell_flooded(xy):
		return _get_water_level_z() + float(u.get("buoyancy_heave_z", 0.0))
	return _sample_ground_z(xy)


func _reset_unit_water_state(u: Dictionary, unregister_wake: bool = true) -> void:
	var unode: Node2D = u.get("node", null) as Node2D
	if unode != null and is_instance_valid(unode):
		if bool(unode.get("water_reflection_enabled")):
			unode.set("water_reflection_enabled", false)
		if bool(unode.get("buoyancy_enabled")):
			unode.set("buoyancy_enabled", false)
		if unode.has_method("clear_pose_layer"):
			unode.call("clear_pose_layer", "buoyancy")
		unode.set("deform_shear_xy", Vector2.ZERO)
		unode.set("deform_squash_z", 1.0)
		if unode.has_method("get_buoyancy_body"):
			var bb: Variant = unode.call("get_buoyancy_body")
			if bb != null and bb is Object and (bb as Object).has_method("reset"):
				(bb as Object).call("reset")
	u["buoyancy_heave_z"] = 0.0
	if bool(u.get("on_water", false)):
		if unregister_wake and _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("unregister_water_wake_source"):
			_terrain.call("unregister_water_wake_source", str(u["id"]))
		u["on_water"] = false


func load_map(map_name: String) -> bool:
	if not _initialized or _terrain == null:
		return false
	var target_name: String = map_name if MAP_NAMES.has(map_name) else DEFAULT_MAP_NAME
	var mp: String = _resolve_map_path(target_name)
	var load_res: Dictionary = _terrain.call("load_vsmap", mp) as Dictionary
	if not bool(load_res.get("ok", false)):
		push_error("[Game2DController] Failed to load map %s: %s" % [mp, str(load_res.get("error", "unknown"))])
		if _hud != null:
			_hud.call("set_status_message", "Failed to load map: %s" % target_name)
		return false

	_current_map_name = target_name
	_sim_time_s = 0.0
	_transient_lights.clear()
	_last_shot_count = 0
	_clear_all_unit_fx()
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("clear_trauma_kick"):
		_camera_rig.call("clear_trauma_kick")
	set_beacon_jet_demo_enabled(false)
	despawn_rotor_demo_craft()
	_searchlight_demo_enabled = false
	_clear_all_unit_motion()
	_clear_all_trooper_brushes()
	if _terrain.has_method("clear_searchlights"):
		_terrain.call("clear_searchlights")
	if _terrain.has_method("sync_searchlights_to_batch"):
		_terrain.call("sync_searchlights_to_batch", _batch)
	if _terrain.has_method("clear_tactical_waves"):
		_terrain.call("clear_tactical_waves")
	if _terrain.has_method("clear_air_field"):
		_terrain.call("clear_air_field")
	if _terrain.has_method("clear_water_wakes"):
		_terrain.call("clear_water_wakes", true)
	if _terrain.has_method("clear_point_lights"):
		_terrain.call("clear_point_lights")
	if _terrain.has_method("clear_tread_marks"):
		_terrain.call("clear_tread_marks")
	if _terrain.has_method("clear_tactical_rings"):
		_terrain.call("clear_tactical_rings")

	_terrain.set("unit_occlusion_enabled", _xray_enabled)
	_terrain.set("water_enhanced", _enhanced_water)
	_terrain.set("grass_enhanced", _foliage_wind_enabled)
	_terrain.set("wind_vec_xy", FOLIAGE_WIND_VEC_XY if _foliage_wind_enabled else Vector2.ZERO)
	if _terrain.has_method("set_fow_enabled"):
		_terrain.call("set_fow_enabled", _fow_enabled)
	if _terrain.has_method("clear_fow"):
		_terrain.call("clear_fow", 0)

	_spawn_initial_units()
	_spawn_trees()

	# Center camera on tank_0 (dry cell — never blindly on flooded (0, 0)!)
	if _units.size() > 0 and _camera_rig != null:
		var anchor_xy: Vector2 = _units[0]["world_xy"] as Vector2
		_camera_rig.call(
			"set_camera_state",
			anchor_xy,
			float(_camera_rig.get("orbit_deg")),
			float(_camera_rig.get("pitch_deg")),
			float(_camera_rig.get("pixel_scale"))
		)

	_reveal_all_friendly_fow(true)
	_rebuild_tactical_rings()
	_rebuild_minimap_terrain()
	_sync_scene()
	if _hud != null:
		_hud.call("sync_map_selector", _current_map_name)
		_hud.call("sync_fow_button", _fow_enabled)
		_hud.call("sync_xray_button", _xray_enabled)
		_hud.call("sync_water_button", _enhanced_water)
		_hud.call("sync_foliage_button", _foliage_wind_enabled)
		_hud.call("sync_rotor_button", false)
		_hud.call("sync_beacon_button", false)
		_hud.call("sync_presenter_mode", _presenter_mode)
		_hud.call("sync_searchlight_button", _searchlight_demo_enabled)
		_hud.call("sync_vpl_steps", _vpl_light_steps)
		_hud.call("sync_burrow_button", false)
		_hud.call("set_status_message", "Loaded %s" % _current_map_name)
	_update_hud_status()
	return true


func _spawn_initial_units() -> void:
	_clear_units()
	var tank_manifest: String = _resolve_asset_manifest("grizzly_v2")
	var trooper_manifest: String = _resolve_asset_manifest("trooper")
	var placed_xy: Array[Vector2] = []

	var specs: Array[Dictionary] = [
		{"id": "tank_0", "kind": "tank", "manifest": tank_manifest, "pref": Vector2(-96.0, -48.0), "heading": 25.0, "height": 27.0, "speed": TANK_MOVE_SPEED, "fow_r": TANK_FOW_RADIUS, "range_r": TANK_RANGE_VOX, "sel_r": 18.0, "tread_r": 3.5, "tread_s": 0.85, "amphibious": false},
		{"id": "tank_1", "kind": "tank", "manifest": tank_manifest, "pref": Vector2(-144.0, -16.0), "heading": 15.0, "height": 27.0, "speed": TANK_MOVE_SPEED, "fow_r": TANK_FOW_RADIUS, "range_r": TANK_RANGE_VOX, "sel_r": 18.0, "tread_r": 3.5, "tread_s": 0.85, "amphibious": true},
		{"id": "trooper_0", "kind": "trooper", "manifest": trooper_manifest, "pref": Vector2(-72.0, -8.0), "heading": 35.0, "height": 16.0, "speed": TROOPER_MOVE_SPEED, "fow_r": TROOPER_FOW_RADIUS, "range_r": TROOPER_RANGE_VOX, "sel_r": 11.0, "tread_r": 1.8, "tread_s": 0.4, "amphibious": false},
		{"id": "trooper_1", "kind": "trooper", "manifest": trooper_manifest, "pref": Vector2(-56.0, -32.0), "heading": 35.0, "height": 16.0, "speed": TROOPER_MOVE_SPEED, "fow_r": TROOPER_FOW_RADIUS, "range_r": TROOPER_RANGE_VOX, "sel_r": 11.0, "tread_r": 1.8, "tread_s": 0.4, "amphibious": false},
		{"id": "trooper_2", "kind": "trooper", "manifest": trooper_manifest, "pref": Vector2(-88.0, 20.0), "heading": 20.0, "height": 16.0, "speed": TROOPER_MOVE_SPEED, "fow_r": TROOPER_FOW_RADIUS, "range_r": TROOPER_RANGE_VOX, "sel_r": 11.0, "tread_r": 1.8, "tread_s": 0.4, "amphibious": false},
	]

	for sp in specs:
		var spawn_xy: Vector2 = _find_dry_spawn_xy(sp["pref"] as Vector2, 26.0, placed_xy)
		placed_xy.append(spawn_xy)
		var unit_node: Node2D = _stack_script.new() as Node2D
		unit_node.name = str(sp["id"])
		# Explicit Path A fast-quad & shared outline batch flags (Round-3 required).
		unit_node.set("render_mode", RENDER_MODE_SINGLE_QUAD_FAST)
		unit_node.set("use_shared_outline_batch", true)
		unit_node.set("fow_visible_in_explored", false)
		unit_node.set("auto_animate", false)
		unit_node.set("pixel_scale", float(_camera_rig.get("pixel_scale")) if _camera_rig != null else 2.0)
		unit_node.set("yaw_deg", float(_camera_rig.get("orbit_deg")) if _camera_rig != null else 0.0)
		unit_node.set("pitch_deg", float(_camera_rig.get("pitch_deg")) if _camera_rig != null else 42.8)
		var manifest_path: String = str(sp["manifest"])
		_batch.add_child(unit_node)
		var err: int = int(unit_node.call("load_manifest", manifest_path))
		if err != OK:
			push_error("[Game2DController] Failed to load manifest %s (err=%d)" % [manifest_path, err])
		var root_pid: String = str(unit_node.call("get_root_part_id")) if unit_node.has_method("get_root_part_id") else ""
		var heading_deg: float = float(sp["heading"])
		if not root_pid.is_empty() and unit_node.has_method("set_part_angle_deg"):
			unit_node.call("set_part_angle_deg", root_pid, heading_deg)
		var turret_pid: String = ""
		var kind_s: String = str(sp["kind"])
		if kind_s == "tank":
			if unit_node.has_method("find_part_id_by_motion"):
				turret_pid = str(unit_node.call("find_part_id_by_motion", "turret"))
			if not turret_pid.is_empty() and unit_node.has_method("set_part_deform_scale"):
				unit_node.call("set_part_deform_scale", turret_pid, TANK_GYRO_DEFORM_SCALE)
			if unit_node.has_method("get_turret_controller"):
				var tc_init: Variant = unit_node.call("get_turret_controller")
				if tc_init != null and tc_init is Object and (tc_init as Object).has_method("reset"):
					(tc_init as Object).call("reset", 0.0, deg_to_rad(heading_deg))
		elif kind_s == "trooper":
			if unit_node.has_method("set_external_clip_driver"):
				unit_node.call("set_external_clip_driver", true)
		var wz: float = _sample_ground_z(spawn_xy)
		_units.append({
			"id": str(sp["id"]),
			"kind": kind_s,
			"node": unit_node,
			"root_part_id": root_pid,
			"turret_part_id": turret_pid,
			"world_xy": spawn_xy,
			"world_z": wz,
			"heading_deg": heading_deg,
			"aim_world_yaw_rad": deg_to_rad(heading_deg),
			"prev_speed": 0.0,
			"brush_registered": false,
			"unit_height_vox": float(sp["height"]),
			"speed": float(sp["speed"]),
			"fow_radius": float(sp["fow_r"]),
			"range_radius": float(sp["range_r"]),
			"sel_radius": float(sp["sel_r"]),
			"tread_radius": float(sp["tread_r"]),
			"tread_strength": float(sp["tread_s"]),
			"amphibious": bool(sp.get("amphibious", false)),
			"on_water": false,
			"buoyancy_heave_z": 0.0,
			"has_target": false,
			"move_target": spawn_xy,
		})

	if _units.size() > 0:
		_selected_ids = [str(_units[0]["id"])]


func _register_tree_swarm() -> bool:
	if _batch == null or not is_instance_valid(_batch) or not _batch.has_method("register_swarm_asset"):
		return false
	var pine_manifest: String = _resolve_asset_manifest("pine_tree")
	var cam_ps: float = 1.0 if (_presenter_viewport != null and is_instance_valid(_presenter_viewport)) else (float(_camera_rig.get("pixel_scale")) if _camera_rig != null else 2.0)
	var cam_yaw: float = float(_camera_rig.get("orbit_deg")) if _camera_rig != null else 0.0
	var cam_pitch: float = float(_camera_rig.get("pitch_deg")) if _camera_rig != null else 42.8
	var sun_az: float = float(_terrain.get("sun_az_deg")) if _terrain != null else 315.0
	var sun_el: float = float(_terrain.get("sun_elev_deg")) if _terrain != null else 56.5
	var err: int = int(_batch.call("register_swarm_asset", SWARM_KEY_TREES, pine_manifest, {
		"pixel_scale": cam_ps,
		"yaw_deg": cam_yaw,
		"pitch_deg": cam_pitch,
		"sun_az_deg": sun_az,
		"sun_elev_deg": sun_el,
		"cast_shadow": true,
		"flexible_foliage": true,
		"max_bend_px": 12.0,
		"flex_gain": 1.15,
	}))
	if err != OK:
		push_error("[Game2DController] Failed to register pine_tree swarm (err=%d)" % err)
		return false
	return true


func _spawn_trees() -> void:
	_trees.clear()
	if not _register_tree_swarm():
		return

	var placed_xy: Array[Vector2] = []
	for u in _units:
		placed_xy.append(u["world_xy"] as Vector2)

	var anchor: Vector2 = (_units[0]["world_xy"] as Vector2) if _units.size() > 0 else Vector2(-96.0, -48.0)
	var tree_flags: int = TREE_SWARM_FLAGS_FLEX if _foliage_wind_enabled else TREE_SWARM_FLAGS
	var rng := RandomNumberGenerator.new()
	rng.seed = 1602026
	for i in range(TREE_COUNT):
		var angle: float = TAU * float(i) / float(TREE_COUNT) + rng.randf_range(-0.18, 0.18)
		var dist: float = rng.randf_range(76.0, 260.0)
		var pref := anchor + Vector2(cos(angle), sin(angle)) * dist
		var tree_xy: Vector2 = _find_dry_spawn_xy(pref, 24.0, placed_xy, 380.0)
		placed_xy.append(tree_xy)
		var tz: float = _sample_ground_z(tree_xy)
		_trees.append({
			"world_pos": Vector3(tree_xy.x, tree_xy.y, tz),
			"world_xy": tree_xy,
			"flags": tree_flags, # bit 0 = 0 (no X-Ray), bit 1 = 1 (fow_visible_in_explored), bit 2 = flex
		})


func _reveal_all_friendly_fow(flush: bool = true) -> void:
	if _terrain == null or not is_instance_valid(_terrain):
		return
	if not _terrain.has_method("reveal_fow_circle"):
		return
	for u in _units:
		var uxy: Vector2 = u["world_xy"] as Vector2
		var fr: float = float(u["fow_radius"])
		_terrain.call("reveal_fow_circle", uxy, fr, 255)
	if _rotor_demo is Dictionary:
		var rd: Dictionary = _rotor_demo as Dictionary
		_terrain.call("reveal_fow_circle", rd["world_xy"] as Vector2, ROTOR_DEMO_FOW_RADIUS, 255)
	if flush and _terrain.has_method("flush_tactical_textures"):
		_terrain.call("flush_tactical_textures")
	_tactical_dirty = false


func _rebuild_tactical_rings() -> void:
	if _terrain == null or not is_instance_valid(_terrain):
		return
	if not _terrain.has_method("set_tactical_rings"):
		return
	var rings: Array[Dictionary] = []
	for u in _units:
		var uid: String = str(u["id"])
		if not _selected_ids.has(uid):
			continue
		var uxy: Vector2 = u["world_xy"] as Vector2
		if rings.size() < 16:
			rings.append({
				"pos_xy": [uxy.x, uxy.y],
				"radius_vox": float(u["sel_radius"]),
				"width_vox": 1.8,
				"color": [0.25, 0.95, 0.45, 0.95],
				"dashed": false,
			})
		if rings.size() < 16:
			rings.append({
				"pos_xy": [uxy.x, uxy.y],
				"radius_vox": float(u["range_radius"]),
				"width_vox": 1.2,
				"color": [1.0, 0.78, 0.28, 0.55],
				"dashed": true,
			})
		if bool(u["has_target"]) and rings.size() < 16:
			var txy: Vector2 = u["move_target"] as Vector2
			rings.append({
				"pos_xy": [txy.x, txy.y],
				"radius_vox": 8.0,
				"width_vox": 1.4,
				"color": [0.35, 0.85, 1.0, 0.80],
				"dashed": true,
			})
	if rings.is_empty():
		if _terrain.has_method("clear_tactical_rings"):
			_terrain.call("clear_tactical_rings")
	else:
		_terrain.call("set_tactical_rings", rings)


func _push_transient_lights() -> void:
	if _terrain == null or not is_instance_valid(_terrain):
		return
	if not _terrain.has_method("set_point_lights"):
		return
	if _transient_lights.is_empty():
		if _terrain.has_method("clear_point_lights"):
			_terrain.call("clear_point_lights")
		return
	var packed: Array[Dictionary] = []
	for entry in _transient_lights:
		if packed.size() >= MAX_TRANSIENT_LIGHTS:
			break
		var ttl: float = float(entry["ttl"])
		var max_ttl: float = maxf(0.001, float(entry["max_ttl"]))
		var fade: float = clampf(ttl / max_ttl, 0.0, 1.0)
		var pos_v: Vector3 = entry["pos_vs"] as Vector3
		var col_a: Array = entry["color"] as Array
		packed.append({
			"pos_vs": [pos_v.x, pos_v.y, pos_v.z],
			"radius_vox": float(entry["radius_vox"]),
			"color": [float(col_a[0]), float(col_a[1]), float(col_a[2])],
			"intensity": float(entry["intensity"]) * fade,
		})
	_terrain.call("set_point_lights", packed)


func _sync_scene() -> void:
	if _terrain == null or _batch == null:
		return
	if _presenter_viewport != null and is_instance_valid(_presenter_viewport):
		_terrain.set("pixel_scale", 1.0)
		_sync_presenter_mirror_camera()
		_update_presenter_uniforms()
	var unit_specs: Array[Dictionary] = []
	for u in _units:
		var uxy: Vector2 = u["world_xy"] as Vector2
		var wz: float = _sample_unit_surface_z(u, uxy) + float(u.get("jumpjet_alt_vox", 0.0)) + float(u.get("override_alt_vox", 0.0))
		u["world_z"] = wz
		unit_specs.append({
			"node": u["node"],
			"world_pos": Vector3(uxy.x, uxy.y, wz),
			"unit_height_vox": float(u["unit_height_vox"]),
		})
	if _rotor_demo is Dictionary:
		var rd: Dictionary = _rotor_demo as Dictionary
		var rnode: Node2D = rd.get("node", null) as Node2D
		if rnode != null and is_instance_valid(rnode):
			var rxy: Vector2 = rd["world_xy"] as Vector2
			unit_specs.append({
				"node": rnode,
				"world_pos": Vector3(rxy.x, rxy.y, float(rd["world_z"])),
				"unit_height_vox": float(rd["unit_height_vox"]),
			})
	if _fixed_wing_craft is Dictionary:
		var fd: Dictionary = _fixed_wing_craft as Dictionary
		var fnode: Node2D = fd.get("node", null) as Node2D
		if fnode != null and is_instance_valid(fnode):
			var fxy: Vector2 = fd["world_xy"] as Vector2
			unit_specs.append({
				"node": fnode,
				"world_pos": Vector3(fxy.x, fxy.y, float(fd["world_z"])),
				"unit_height_vox": float(fd["unit_height_vox"]),
			})
	var swarm_specs: Dictionary = {}
	if not _trees.is_empty():
		var tree_list: Array = []
		for t in _trees:
			var txy: Vector2 = t["world_xy"] as Vector2
			var tz: float = _sample_ground_z(txy)
			tree_list.append({
				"world_pos": Vector3(txy.x, txy.y, tz),
				"flags": int(t["flags"]),
			})
		swarm_specs[SWARM_KEY_TREES] = tree_list
	if _terrain.has_method("sync_batch_2d"):
		_terrain.call("sync_batch_2d", _batch, unit_specs, swarm_specs)


func _update_hud_status() -> void:
	if _hud == null or _camera_rig == null:
		return
	var crater_cnt: int = 0
	if _terrain != null and _terrain.has_method("get_telemetry"):
		var tel: Dictionary = _terrain.call("get_telemetry") as Dictionary
		crater_cnt = int(tel.get("crater_count", 0))
	_hud.call(
		"update_status",
		float(_camera_rig.get("orbit_deg")),
		float(_camera_rig.get("pitch_deg")),
		float(_camera_rig.get("pixel_scale")),
		_units.size(),
		_trees.size(),
		crater_cnt,
		_selected_ids.size()
	)
	var sel_state: Dictionary = get_selected_unit_hud_state()
	if _hud.has_method("update_selected_unit_card"):
		_hud.call("update_selected_unit_card", sel_state)
	if _hud.has_method("sync_burrow_button"):
		_hud.call("sync_burrow_button", int(sel_state.get("burrow_raw_state", 0)) != 0)
	if _hud.has_method("update_minimap"):
		_hud.call("update_minimap", get_minimap_snapshot())


func step_simulation(dt: float, step_wakes: bool = true) -> void:
	if not _initialized:
		return
	var step_dt: float = clampf(dt if is_finite(dt) else 0.0, 0.0, 0.25)
	_sim_time_s += step_dt
	var any_moved: bool = false
	var bounds: Vector2 = _get_terrain_bounds()

	for u in _units:
		var cur_xy: Vector2 = u["world_xy"] as Vector2
		var next_xy: Vector2 = cur_xy
		var cur_speed: float = 0.0
		var yaw_rate: float = 0.0
		var moved_unit: bool = false
		var is_amphib: bool = bool(u.get("amphibious", false))

		if bool(u["has_target"]):
			var tgt_xy: Vector2 = u["move_target"] as Vector2
			var delta_xy: Vector2 = tgt_xy - cur_xy
			var dist: float = delta_xy.length()
			if dist <= 1.5:
				u["has_target"] = false
				_tactical_dirty = true
			else:
				var dir: Vector2 = delta_xy / dist
				var move_dist: float = minf(dist, float(u["speed"]) * step_dt)
				var cand_xy: Vector2 = cur_xy + dir * move_dist
				cand_xy.x = clampf(cand_xy.x, -bounds.x + 16.0, bounds.x - 16.0)
				cand_xy.y = clampf(cand_xy.y, -bounds.y + 16.0, bounds.y - 16.0)

				var can_move: bool = true
				# Dry-only units steer around deep/flooded water; amphibious units cross freely.
				if not is_amphib and not _is_cell_dry(cand_xy):
					var steered: bool = false
					for ang_deg in [35.0, -35.0, 70.0, -70.0]:
						var sdir: Vector2 = dir.rotated(deg_to_rad(ang_deg))
						var sc: Vector2 = cur_xy + sdir * move_dist
						if _is_cell_dry(sc):
							cand_xy = sc
							dir = sdir
							steered = true
							break
					if not steered:
						u["has_target"] = false
						_tactical_dirty = true
						can_move = false

				if can_move:
					var old_heading_deg: float = float(u["heading_deg"])
					var heading_deg: float = fposmod(rad_to_deg(atan2(dir.y, dir.x)), 360.0)
					if step_dt > 1e-4:
						yaw_rate = clampf(wrapf(deg_to_rad(heading_deg - old_heading_deg), -PI, PI) / step_dt, -4.0, 4.0)
						cur_speed = cand_xy.distance_to(cur_xy) / step_dt
					next_xy = cand_xy
					u["world_xy"] = next_xy
					u["heading_deg"] = heading_deg
					var unode_m: Node2D = u["node"] as Node2D
					var root_pid: String = str(u["root_part_id"])
					if unode_m != null and is_instance_valid(unode_m) and not root_pid.is_empty() and unode_m.has_method("set_part_angle_deg"):
						unode_m.call("set_part_angle_deg", root_pid, heading_deg)
					moved_unit = true
					any_moved = true

		var prev_speed: float = float(u.get("prev_speed", 0.0))
		var long_accel: float = clampf((cur_speed - prev_speed) / step_dt, -120.0, 120.0) if step_dt > 1e-4 else 0.0
		u["prev_speed"] = cur_speed
		var dist_moved: float = next_xy.distance_to(cur_xy) if moved_unit else 0.0
		var u_kind: String = str(u.get("kind", ""))
		var unode_act: Node2D = u.get("node", null) as Node2D
		var heading_rad_act: float = deg_to_rad(float(u["heading_deg"]))
		if moved_unit and u_kind == "tank":
			u["aim_world_yaw_rad"] = heading_rad_act

		var now_on_water: bool = is_amphib and _is_cell_flooded(next_xy)
		if moved_unit and not now_on_water:
			if _terrain != null and _terrain.has_method("stamp_tread_segment"):
				_terrain.call("stamp_tread_segment", cur_xy, next_xy, float(u["tread_radius"]), float(u["tread_strength"]))

		if now_on_water:
			u["on_water"] = true
			if u_kind == "trooper":
				_unregister_trooper_brush(u)
			var unode_w: Node2D = u["node"] as Node2D
			var speed_norm: float = clampf(cur_speed / maxf(1.0, float(u["speed"])), 0.0, 1.0)
			if unode_w != null and is_instance_valid(unode_w):
				if not bool(unode_w.get("water_reflection_enabled")):
					unode_w.set("water_reflection_enabled", true)
				if not bool(unode_w.get("buoyancy_enabled")):
					unode_w.set("buoyancy_enabled", true)
				if unode_w.has_method("step_buoyancy"):
					unode_w.call("step_buoyancy", step_dt, next_xy, heading_rad_act, _terrain, speed_norm, yaw_rate)
				if unode_w.has_method("get_buoyancy_heave_z"):
					u["buoyancy_heave_z"] = float(unode_w.call("get_buoyancy_heave_z"))
				if u_kind == "tank" and unode_w.has_method("step_turret"):
					unode_w.call("step_turret", step_dt, float(u.get("aim_world_yaw_rad", heading_rad_act)), heading_rad_act, str(u.get("turret_part_id", "")))
			u["world_z"] = _get_water_level_z() + float(u["buoyancy_heave_z"])
			if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("register_water_wake_source"):
				var dir_xy := Vector2(cos(heading_rad_act), sin(heading_rad_act))
				_terrain.call("register_water_wake_source", str(u["id"]), next_xy, dir_xy, cur_speed, 10.0, 5.5, true)
		else:
			if bool(u.get("on_water", false)):
				_reset_unit_water_state(u, true)
			if moved_unit:
				u["world_z"] = _sample_ground_z(next_xy)
			if unode_act != null and is_instance_valid(unode_act):
				if u_kind == "tank":
					# Keep amphibious tank_1 dry-land reset clean for G30-CPU (deform_shear==0, deform_squash==1)
					if not is_amphib and unode_act.has_method("step_chassis"):
						var h_cb := func(wx: float, wy: float) -> float:
							return _sample_ground_z(Vector2(wx, wy))
						unode_act.call("step_chassis", step_dt, next_xy, heading_rad_act, h_cb, long_accel, cur_speed, yaw_rate, str(u.get("turret_part_id", "")))
					if unode_act.has_method("step_turret"):
						unode_act.call("step_turret", step_dt, float(u.get("aim_world_yaw_rad", heading_rad_act)), heading_rad_act, str(u.get("turret_part_id", "")))
				elif u_kind == "trooper":
					if unode_act.has_method("step_distance_gait"):
						unode_act.call("step_distance_gait", step_dt, dist_moved, "walk" if moved_unit else "idle")
					if _foliage_wind_enabled and moved_unit and _is_cell_dry(next_xy) and _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("register_brush_parting_source"):
						_terrain.call("register_brush_parting_source", "trooper_brush_%s" % str(u["id"]), next_xy, BRUSH_PARTING_RADIUS_VOX, BRUSH_PARTING_STRENGTH)
						u["brush_registered"] = true
					else:
						_unregister_trooper_brush(u)

	if _rotor_demo is Dictionary:
		var rd: Dictionary = _rotor_demo as Dictionary
		var rnode: Node2D = rd.get("node", null) as Node2D
		if rnode != null and is_instance_valid(rnode) and rnode.has_method("step_rotorcraft"):
			var ang: float = fposmod(float(rd["orbit_angle"]) + ROTOR_DEMO_ORBIT_SPEED_RAD * step_dt, TAU)
			rd["orbit_angle"] = ang
			var center_xy: Vector2 = rd["center_xy"] as Vector2
			var rad: float = float(rd["orbit_radius"])
			var desired_xy: Vector2 = center_xy + Vector2(cos(ang), sin(ang)) * rad
			var tangent_dir := Vector2(-sin(ang), cos(ang))
			var cur_rxy: Vector2 = rd["world_xy"] as Vector2
			var target_vel: Vector2 = (tangent_dir * (rad * ROTOR_DEMO_ORBIT_SPEED_RAD) + (desired_xy - cur_rxy) * 2.0).limit_length(55.0)
			var target_alt: float = float(rd["target_alt_vox"])
			var r_res: Dictionary = rnode.call("step_rotorcraft", step_dt, target_vel, target_alt, _terrain, str(rd["id"])) as Dictionary
			var pos_xy: Vector2 = r_res.get("pos_xy", cur_rxy) as Vector2
			var alt_vox: float = float(r_res.get("alt_vox", target_alt))
			var heading_rad: float = float(r_res.get("heading_rad", 0.0))
			var r_root_pid: String = str(rd.get("root_part_id", ""))
			if not r_root_pid.is_empty() and rnode.has_method("set_part_angle_deg"):
				rnode.call("set_part_angle_deg", r_root_pid, fposmod(rad_to_deg(heading_rad), 360.0))
			if rnode.has_method("step_rotor_blur"):
				rnode.call("step_rotor_blur", step_dt, 1.0, ROTOR_BLUR_RADIUS_PX, ROTOR_BLUR_OFFSET_PX, 2)
			var over_water: bool = _is_cell_flooded(pos_xy)
			var surf_z: float = _get_water_level_z() if over_water else _sample_ground_z(pos_xy)
			rd["world_xy"] = pos_xy
			rd["alt_vox"] = alt_vox
			rd["world_z"] = surf_z + alt_vox
			var dust_cd: float = float(rd.get("dust_cooldown", 0.0)) - step_dt
			if dust_cd <= 0.0 and alt_vox < 26.0 and not over_water and rnode.has_method("emit_rotor_dust_ring"):
				dust_cd = ROTOR_DEMO_DUST_INTERVAL_SEC
				var dust_off := Vector2.ZERO
				if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("world_to_canvas_pos"):
					var craft_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(pos_xy.x, pos_xy.y, surf_z + alt_vox)) as Vector2
					var ground_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(pos_xy.x, pos_xy.y, surf_z)) as Vector2
					var ps_r: float = maxf(1.0, float(_terrain.get("pixel_scale")))
					dust_off = (ground_cp - craft_cp) / ps_r
				rnode.call("emit_rotor_dust_ring", dust_off, 14.0)
			rd["dust_cooldown"] = dust_cd
			any_moved = true

	if _beacon_jet_enabled:
		if not _units.is_empty():
			var t0_node: Node2D = _units[0].get("node", null) as Node2D
			if t0_node != null and is_instance_valid(t0_node) and t0_node.has_method("step_signal_beacon"):
				t0_node.call("step_signal_beacon", step_dt, "", true, Color(0.28, 0.90, 1.0, 1.0), BEACON_ARC_RADIUS_PX)
		if _fixed_wing_craft is Dictionary:
			var fd: Dictionary = _fixed_wing_craft as Dictionary
			var fnode: Node2D = fd.get("node", null) as Node2D
			if fnode != null and is_instance_valid(fnode) and fnode.has_method("step_fixed_wing"):
				var fang: float = fposmod(float(fd["orbit_angle"]) + FIXED_WING_ORBIT_SPEED_RAD * step_dt, TAU)
				fd["orbit_angle"] = fang
				var fcenter: Vector2 = fd["center_xy"] as Vector2
				var frad: float = float(fd["orbit_radius"])
				var fpos_xy: Vector2 = fcenter + Vector2(cos(fang), sin(fang)) * frad
				var fvel_xy: Vector2 = Vector2(-sin(fang), cos(fang)) * (frad * FIXED_WING_ORBIT_SPEED_RAD)
				var fw_res: Dictionary = fnode.call("step_fixed_wing", step_dt, fvel_xy, FIXED_WING_ORBIT_SPEED_RAD, 0.0, 0.0) as Dictionary
				var f_heading_rad: float = float(fw_res.get("heading_rad", atan2(fvel_xy.y, fvel_xy.x)))
				var f_root_pid: String = str(fd.get("root_part_id", ""))
				if not f_root_pid.is_empty() and fnode.has_method("set_part_angle_deg"):
					fnode.call("set_part_angle_deg", f_root_pid, fposmod(rad_to_deg(f_heading_rad), 360.0))
				var f_surf_z: float = _get_water_level_z() if _is_cell_flooded(fpos_xy) else _sample_ground_z(fpos_xy)
				var f_wz: float = f_surf_z + FIXED_WING_ALT_VOX
				fd["world_xy"] = fpos_xy
				fd["world_z"] = f_wz
				var c_cd: float = float(fd.get("contrail_cooldown", 0.0)) - step_dt
				if c_cd <= 0.0 and fnode.has_method("emit_contrail_dot"):
					c_cd = FIXED_WING_CONTRAIL_INTERVAL_SEC
					var tail_off := Vector2.ZERO
					if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("world_to_canvas_pos"):
						var tail_dir := Vector2(cos(f_heading_rad), sin(f_heading_rad))
						var tail_w := Vector3(fpos_xy.x - tail_dir.x * 16.0, fpos_xy.y - tail_dir.y * 16.0, f_wz)
						var craft_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(fpos_xy.x, fpos_xy.y, f_wz)) as Vector2
						var tail_cp: Vector2 = _terrain.call("world_to_canvas_pos", tail_w) as Vector2
						var ps_f: float = maxf(1.0, float(_terrain.get("pixel_scale")))
						tail_off = (tail_cp - craft_cp) / ps_f
					fnode.call("emit_contrail_dot", tail_off, Color(0.92, 0.96, 1.0, 0.88), 2.0, 0.65)
				fd["contrail_cooldown"] = c_cd

	if _terrain != null and is_instance_valid(_terrain):
		if _searchlight_demo_enabled:
			if _terrain.has_method("step_searchlights"):
				_terrain.call("step_searchlights", step_dt)
			if _terrain.has_method("sync_searchlights_to_batch"):
				_terrain.call("sync_searchlights_to_batch", _batch)
		if _terrain.has_method("step_tactical_waves"):
			_terrain.call("step_tactical_waves", step_dt)

	if _step_unit_motion(step_dt, bounds):
		any_moved = true

	# Guard wake, air-field, and unit FX/hit-state stepping: in SceneTree, nodes step themselves at 1.0x.
	if step_wakes:
		if _terrain != null and is_instance_valid(_terrain):
			if _terrain.has_method("step_water_wakes"):
				_terrain.call("step_water_wakes", step_dt)
			if _terrain.has_method("step_air_field"):
				_terrain.call("step_air_field", step_dt)
		for u in _units:
			var unode_fx: Node2D = u.get("node", null) as Node2D
			if unode_fx != null and is_instance_valid(unode_fx) and unode_fx.has_method("step_fx_and_hit_state"):
				unode_fx.call("step_fx_and_hit_state", step_dt)
		if _rotor_demo is Dictionary:
			var rnode_fx: Node2D = (_rotor_demo as Dictionary).get("node", null) as Node2D
			if rnode_fx != null and is_instance_valid(rnode_fx) and rnode_fx.has_method("step_fx_and_hit_state"):
				rnode_fx.call("step_fx_and_hit_state", step_dt)
		if _fixed_wing_craft is Dictionary:
			var fnode_fx: Node2D = (_fixed_wing_craft as Dictionary).get("node", null) as Node2D
			if fnode_fx != null and is_instance_valid(fnode_fx) and fnode_fx.has_method("step_fx_and_hit_state"):
				fnode_fx.call("step_fx_and_hit_state", step_dt)

	# Camera trauma kick is driven strictly by step_simulation() (not _process) for 1.0x parity.
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("step_trauma"):
		_camera_rig.call("step_trauma", step_dt)

	if any_moved:
		if _fow_enabled and _terrain != null and _terrain.has_method("decay_fow_visible_to_explored"):
			_terrain.call("decay_fow_visible_to_explored", 128)
		_reveal_all_friendly_fow(true)
		_rebuild_tactical_rings()
	elif _tactical_dirty:
		_rebuild_tactical_rings()
		if _terrain != null and _terrain.has_method("flush_tactical_textures"):
			_terrain.call("flush_tactical_textures")
		_tactical_dirty = false

	# Update transient unified point lights (muzzle flash & explosion decay).
	if not _transient_lights.is_empty():
		var remaining: Array[Dictionary] = []
		for l_entry in _transient_lights:
			var nttl: float = float(l_entry["ttl"]) - step_dt
			if nttl > 0.0:
				l_entry["ttl"] = nttl
				remaining.append(l_entry)
		_transient_lights = remaining
		_push_transient_lights()

	_sync_scene()
	_hud_refresh_accum += step_dt
	var hud_interval: float = 0.05 if _searchlight_demo_enabled else 0.15
	if any_moved or _hud_refresh_accum >= hud_interval:
		_hud_refresh_accum = 0.0
		_update_hud_status()


func _unhandled_input(event: InputEvent) -> void:
	if not _initialized or _camera_rig == null:
		return
	if event is InputEventMouseMotion:
		var mm: InputEventMouseMotion = event as InputEventMouseMotion
		if _presenter_mode != 0 and _presenter_viewport != null and is_instance_valid(_presenter_viewport):
			var mapped_m: Dictionary = screen_to_game_px(mm.position, Vector2(_presenter_src_size), _get_presenter_disp_size(), _presenter_mode)
			if not bool(mapped_m.get("in_bounds", false)):
				return
		var wp: Vector3 = _camera_rig.call("pick_world_pos", mm.position) as Vector3
		_last_cursor_world_xy = Vector2(wp.x, wp.y)
		_has_cursor_world = true
	elif event is InputEventMouseButton:
		var mb: InputEventMouseButton = event as InputEventMouseButton
		if not mb.pressed:
			return
		if _presenter_mode != 0 and _presenter_viewport != null and is_instance_valid(_presenter_viewport):
			var mapped_b: Dictionary = screen_to_game_px(mb.position, Vector2(_presenter_src_size), _get_presenter_disp_size(), _presenter_mode)
			if not bool(mapped_b.get("in_bounds", false)):
				return
		var wp: Vector3 = _camera_rig.call("pick_world_pos", mb.position) as Vector3
		var wxy := Vector2(wp.x, wp.y)
		_last_cursor_world_xy = wxy
		_has_cursor_world = true
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if _crater_tool_active:
				fire_artillery_at(wxy)
			else:
				_handle_left_click_select(wxy, mb.shift_pressed)
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.shift_pressed:
				fire_artillery_at(wxy)
			else:
				issue_move_order(wxy)
	elif event is InputEventKey:
		var ke: InputEventKey = event as InputEventKey
		if not ke.pressed or ke.echo:
			return
		if ke.keycode == KEY_F:
			_fire_default_artillery()
		elif ke.keycode == KEY_K:
			trigger_vfx_preset_cycle()
		elif ke.keycode == KEY_V:
			set_enhanced_water(not _enhanced_water)
		elif ke.keycode == KEY_G:
			set_foliage_wind_enabled(not _foliage_wind_enabled)
		elif ke.keycode == KEY_H:
			set_rotor_demo_enabled(_rotor_demo == null)
		elif ke.keycode == KEY_B:
			set_beacon_jet_demo_enabled(not _beacon_jet_enabled)
		elif ke.keycode == KEY_F5:
			quicksave()
		elif ke.keycode == KEY_F9:
			quickload()


func _handle_left_click_select(world_xy: Vector2, additive: bool) -> void:
	var best_id: String = ""
	var best_d: float = 1e9
	for u in _units:
		var uxy: Vector2 = u["world_xy"] as Vector2
		var pick_r: float = float(u["sel_radius"]) + 14.0
		var d: float = uxy.distance_to(world_xy)
		if d <= pick_r and d < best_d:
			best_d = d
			best_id = str(u["id"])
	if best_id.is_empty():
		if not additive:
			_selected_ids.clear()
	else:
		select_unit_by_id(best_id, additive)
	_rebuild_tactical_rings()
	_update_hud_status()


func select_unit_by_id(unit_id: String, additive: bool = false) -> bool:
	var found: bool = false
	for u in _units:
		if str(u["id"]) == unit_id:
			found = true
			break
	if not found:
		return false
	if not additive:
		_selected_ids.clear()
	if not _selected_ids.has(unit_id):
		_selected_ids.append(unit_id)
	_rebuild_tactical_rings()
	_update_hud_status()
	return true


func select_all_units() -> void:
	_selected_ids.clear()
	for u in _units:
		_selected_ids.append(str(u["id"]))
	_rebuild_tactical_rings()
	_update_hud_status()


func issue_move_order(target_xy: Vector2) -> int:
	if _selected_ids.is_empty():
		return 0
	var count: int = 0
	var sel_n: int = _selected_ids.size()
	var idx: int = 0
	for u in _units:
		if not _selected_ids.has(str(u["id"])):
			continue
		var offset := Vector2.ZERO
		if sel_n > 1:
			var ang: float = TAU * float(idx) / float(sel_n)
			offset = Vector2(cos(ang), sin(ang)) * 18.0
		var goal: Vector2 = target_xy + offset
		u["move_target"] = goal
		u["has_target"] = true
		idx += 1
		count += 1
	_tactical_dirty = true
	_rebuild_tactical_rings()
	if _hud != null and count > 0:
		_hud.call("set_status_message", "Move order -> (%.0f, %.0f) for %d unit(s)" % [target_xy.x, target_xy.y, count])
	return count


func _fire_default_artillery() -> Dictionary:
	if _has_cursor_world:
		return fire_artillery_at(_last_cursor_world_xy)
	var shooter: Dictionary = _get_primary_shooter()
	if shooter.is_empty():
		return {"ok": false}
	var sxy: Vector2 = shooter["world_xy"] as Vector2
	var hrad: float = deg_to_rad(float(shooter["heading_deg"]))
	var target_xy: Vector2 = sxy + Vector2(cos(hrad), sin(hrad)) * 56.0
	return fire_artillery_at(target_xy)


func _get_primary_shooter() -> Dictionary:
	for u in _units:
		if _selected_ids.has(str(u["id"])) and str(u["kind"]) == "tank":
			return u
	for u in _units:
		if _selected_ids.has(str(u["id"])):
			return u
	return _units[0] if _units.size() > 0 else {}


func _append_vfx_light(pos_xy: Vector2, light_z: float, col: Variant, radius_vox: float, intensity: float, duration_s: float) -> void:
	if not is_finite(pos_xy.x) or not is_finite(pos_xy.y) or not is_finite(light_z):
		return
	var c: Color = col as Color if col is Color else Color(1.0, 0.72, 0.25, 1.0)
	var dur: float = maxf(0.05, duration_s if is_finite(duration_s) else 0.2)
	var rad: float = maxf(1.0, radius_vox if is_finite(radius_vox) else 32.0)
	var inten: float = maxf(0.0, intensity if is_finite(intensity) else 1.5)
	_transient_lights.append({
		"pos_vs": Vector3(pos_xy.x, pos_xy.y, light_z + 10.0),
		"radius_vox": rad,
		"color": [c.r, c.g, c.b],
		"intensity": inten,
		"ttl": dur,
		"max_ttl": dur,
	})
	while _transient_lights.size() > MAX_TRANSIENT_LIGHTS:
		_transient_lights.pop_front()
	_push_transient_lights()


func trigger_vfx_preset_cycle() -> Dictionary:
	var preset: String = VFX_PRESET_CYCLE[_vfx_preset_idx % VFX_PRESET_CYCLE.size()]
	_vfx_preset_idx = (_vfx_preset_idx + 1) % VFX_PRESET_CYCLE.size()
	return play_vfx_preset_on_selected(preset)


func play_vfx_preset_on_selected(preset_name: String = "") -> Dictionary:
	var target_unit: Dictionary = _get_primary_shooter()
	if target_unit.is_empty():
		return {"ok": false, "error": "no unit selected"}
	var unode: Node2D = target_unit.get("node", null) as Node2D
	if unode == null or not is_instance_valid(unode) or not unode.has_method("play_vfx_tree"):
		return {"ok": false, "error": "selected unit lacks play_vfx_tree"}
	var preset: String = preset_name.strip_edges()
	if preset.is_empty():
		preset = VFX_PRESET_CYCLE[_vfx_preset_idx % VFX_PRESET_CYCLE.size()]
	var aim_rad: float = float(target_unit.get("aim_world_yaw_rad", deg_to_rad(float(target_unit.get("heading_deg", 0.0)))))
	var light_cb := Callable(self, "_append_vfx_light")
	var res: Dictionary = unode.call("play_vfx_tree", preset, Vector2.ZERO, _terrain, _camera_rig, aim_rad, light_cb, null, true) as Dictionary
	res["preset"] = preset
	res["unit_id"] = str(target_unit["id"])
	_last_vfx_preset = preset
	_sync_scene()
	_update_hud_status()
	if _hud != null and is_instance_valid(_hud):
		_hud.call("set_status_message", "VFX preset: %s on %s" % [preset, str(target_unit["id"])])
	return res


func stop_vfx_on_selected(fade_out_s: float = -1.0) -> int:
	var stopped_total: int = 0
	for u in _units:
		if not _selected_ids.has(str(u["id"])):
			continue
		var unode: Node2D = u.get("node", null) as Node2D
		if unode != null and is_instance_valid(unode) and unode.has_method("stop_vfx_tree"):
			stopped_total += int(unode.call("stop_vfx_tree", -1, fade_out_s))
	return stopped_total


func fire_artillery_at(target_xy: Vector2) -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain):
		return {"ok": false, "error": "terrain missing"}
	var shooter: Dictionary = _get_primary_shooter()
	var aim_rad: float = 0.0
	var sxy: Vector2 = target_xy
	if not shooter.is_empty():
		sxy = shooter["world_xy"] as Vector2
		aim_rad = float(shooter.get("aim_world_yaw_rad", deg_to_rad(float(shooter["heading_deg"]))))
		var aim: Vector2 = target_xy - sxy
		if aim.length_squared() > 1e-4:
			aim_rad = atan2(aim.y, aim.x)
			var heading_deg: float = fposmod(rad_to_deg(aim_rad), 360.0)
			shooter["heading_deg"] = heading_deg
			shooter["aim_world_yaw_rad"] = aim_rad
			var snode: Node2D = shooter["node"] as Node2D
			var root_pid: String = str(shooter["root_part_id"])
			if snode != null and is_instance_valid(snode) and not root_pid.is_empty() and snode.has_method("set_part_angle_deg"):
				snode.call("set_part_angle_deg", root_pid, heading_deg)
			if str(shooter.get("kind", "")) == "tank" and snode != null and is_instance_valid(snode) and snode.has_method("step_turret"):
				snode.call("step_turret", 0.0, aim_rad, aim_rad, str(shooter.get("turret_part_id", "")))
		var recoil_unit: Dictionary = shooter
		if str(recoil_unit.get("kind", "")) != "tank":
			var best_dist_sq: float = 1e20
			for u in _units:
				if str(u.get("kind", "")) == "tank" and not bool(u.get("on_water", false)):
					var d_sq: float = (u["world_xy"] as Vector2).distance_squared_to(target_xy)
					if d_sq < best_dist_sq:
						best_dist_sq = d_sq
						recoil_unit = u
		if str(recoil_unit.get("kind", "")) == "tank":
			var rnode_t: Node2D = recoil_unit.get("node", null) as Node2D
			if rnode_t != null and is_instance_valid(rnode_t) and rnode_t.has_method("fire_turret_with_recoil"):
				rnode_t.call("fire_turret_with_recoil", str(recoil_unit.get("turret_part_id", "")), "", TANK_RECOIL_IMPULSE, 0.0)

	var tz: float = _sample_ground_z(target_xy)
	var crater_res: Dictionary = _terrain.call("carve_crater", target_xy, 18.0, 10.0, 2.0, false) as Dictionary
	var light_cb := Callable(self, "_append_vfx_light")
	var snode_fx: Node2D = shooter.get("node", null) as Node2D if not shooter.is_empty() else null
	if snode_fx != null and is_instance_valid(snode_fx) and snode_fx.has_method("play_vfx_tree"):
		snode_fx.call("play_vfx_tree", "cannon_muzzle", Vector2.ZERO, _terrain, _camera_rig, aim_rad, light_cb, null, false)
		snode_fx.call("play_vfx_tree", "artillery_explosion", Vector2.ZERO, _terrain, _camera_rig, aim_rad, light_cb, Vector3(target_xy.x, target_xy.y, tz), false)
	else:
		if not shooter.is_empty():
			var sz: float = _sample_ground_z(sxy)
			_transient_lights.append({
				"pos_vs": Vector3(sxy.x, sxy.y, sz + 10.0),
				"radius_vox": 68.0,
				"color": [1.0, 0.74, 0.28],
				"intensity": 2.6,
				"ttl": MUZZLE_FLASH_SEC,
				"max_ttl": MUZZLE_FLASH_SEC,
			})
		_transient_lights.append({
			"pos_vs": Vector3(target_xy.x, target_xy.y, tz + 12.0),
			"radius_vox": 96.0,
			"color": [1.0, 0.48, 0.14],
			"intensity": 3.4,
			"ttl": EXPLOSION_FLASH_SEC,
			"max_ttl": EXPLOSION_FLASH_SEC,
		})
		while _transient_lights.size() > MAX_TRANSIENT_LIGHTS:
			_transient_lights.pop_front()
		_push_transient_lights()
		if _terrain.has_method("trigger_blast_shockwave"):
			_terrain.call("trigger_blast_shockwave", target_xy, 5.5, 95.0, 14.0, 1.65)
		if snode_fx != null and is_instance_valid(snode_fx) and snode_fx.has_method("emit_shockwave_ring"):
			var offset_art_px := Vector2.ZERO
			if _terrain.has_method("world_to_canvas_pos"):
				var sz_fx: float = _sample_ground_z(sxy)
				var s_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(sxy.x, sxy.y, sz_fx)) as Vector2
				var t_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(target_xy.x, target_xy.y, tz)) as Vector2
				var ps_fx: float = maxf(1.0, float(_terrain.get("pixel_scale")))
				offset_art_px = (t_cp - s_cp) / ps_fx
			snode_fx.call("emit_shockwave_ring", offset_art_px, 38.0)
	_last_shot_count += 1
	_sync_scene()
	_update_hud_status()
	if _hud != null:
		var breach_txt: String = " (flooded!)" if bool(crater_res.get("breached_water", false)) else ""
		_hud.call("set_status_message", "Artillery #%d -> (%.0f, %.0f)%s" % [_last_shot_count, target_xy.x, target_xy.y, breach_txt])
	return {
		"ok": bool(crater_res.get("ok", false)),
		"crater": crater_res,
		"active_lights": _transient_lights.size(),
	}


func set_fow_enabled(enabled: bool) -> void:
	_fow_enabled = enabled
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("set_fow_enabled"):
		_terrain.call("set_fow_enabled", _fow_enabled)
	if _hud != null:
		_hud.call("sync_fow_button", _fow_enabled)
	if _fow_enabled:
		_reveal_all_friendly_fow(true)
	_sync_scene()
	_update_hud_status()


func set_xray_enabled(enabled: bool) -> void:
	_xray_enabled = enabled
	if _terrain != null and is_instance_valid(_terrain):
		_terrain.set("unit_occlusion_enabled", _xray_enabled)
	if _hud != null:
		_hud.call("sync_xray_button", _xray_enabled)
	_sync_scene()
	_update_hud_status()


func set_enhanced_water(enabled: bool) -> void:
	_enhanced_water = enabled
	if _terrain != null and is_instance_valid(_terrain):
		_terrain.set("water_enhanced", _enhanced_water)
	if _hud != null:
		_hud.call("sync_water_button", _enhanced_water)
	_sync_scene()
	_update_hud_status()


func set_foliage_wind_enabled(enabled: bool) -> void:
	_foliage_wind_enabled = enabled
	if _terrain != null and is_instance_valid(_terrain):
		_terrain.set("grass_enhanced", _foliage_wind_enabled)
		_terrain.set("wind_vec_xy", FOLIAGE_WIND_VEC_XY if _foliage_wind_enabled else Vector2.ZERO)
	var tree_flags: int = TREE_SWARM_FLAGS_FLEX if _foliage_wind_enabled else TREE_SWARM_FLAGS
	for t in _trees:
		t["flags"] = tree_flags
	if not _foliage_wind_enabled:
		_clear_all_trooper_brushes()
	if _hud != null:
		_hud.call("sync_foliage_button", _foliage_wind_enabled)
	_sync_scene()
	_update_hud_status()


func spawn_rotor_demo_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary:
	if not _initialized or _terrain == null or _batch == null or _stack_script == null:
		return {"ok": false, "error": "controller not initialized"}
	despawn_rotor_demo_craft()

	var center_xy: Vector2 = preferred_xy
	if center_xy == Vector2.ZERO or not _is_cell_in_bounds(center_xy):
		if not _trees.is_empty():
			center_xy = _trees[0]["world_xy"] as Vector2
		elif not _units.is_empty():
			center_xy = (_units[0]["world_xy"] as Vector2) + Vector2(64.0, 24.0)
		else:
			center_xy = Vector2.ZERO

	var spawn_xy: Vector2 = center_xy + Vector2(ROTOR_DEMO_ORBIT_RADIUS, 0.0)
	var tank_manifest: String = _resolve_asset_manifest("grizzly_v2")
	var rnode: Node2D = _stack_script.new() as Node2D
	rnode.name = ROTOR_DEMO_ID
	rnode.set("render_mode", RENDER_MODE_SINGLE_QUAD_FAST)
	rnode.set("use_shared_outline_batch", true)
	rnode.set("fow_visible_in_explored", false)
	rnode.set("auto_animate", false)
	rnode.set("use_team_color", true)
	rnode.set("team_color", Color(0.22, 0.86, 1.0, 1.0))
	rnode.set("rotorcraft_enabled", true)
	rnode.set("pixel_scale", float(_camera_rig.get("pixel_scale")) if _camera_rig != null else 2.0)
	rnode.set("yaw_deg", float(_camera_rig.get("orbit_deg")) if _camera_rig != null else 0.0)
	rnode.set("pitch_deg", float(_camera_rig.get("pitch_deg")) if _camera_rig != null else 42.8)
	_batch.add_child(rnode)
	var err: int = int(rnode.call("load_manifest", tank_manifest))
	if err != OK:
		if rnode.get_parent() != null:
			rnode.get_parent().remove_child(rnode)
		rnode.free()
		return {"ok": false, "error": "failed to load rotor demo manifest (err=%d)" % err}

	var root_part_id: String = str(rnode.call("get_root_part_id")) if rnode.has_method("get_root_part_id") else ""
	if not root_part_id.is_empty() and rnode.has_method("set_part_angle_deg"):
		rnode.call("set_part_angle_deg", root_part_id, 90.0)
	if rnode.has_method("get_rotorcraft_body"):
		var rbody: Variant = rnode.call("get_rotorcraft_body")
		if rbody != null and rbody is Object and (rbody as Object).has_method("reset"):
			(rbody as Object).call("reset", spawn_xy, ROTOR_DEMO_ALT_VOX, PI * 0.5)
	if rnode.has_method("step_rotorcraft"):
		rnode.call("step_rotorcraft", 0.0, Vector2.ZERO, ROTOR_DEMO_ALT_VOX, _terrain, ROTOR_DEMO_ID)
	if rnode.has_method("step_rotor_blur"):
		rnode.call("step_rotor_blur", 0.0, 0.35, ROTOR_BLUR_RADIUS_PX, ROTOR_BLUR_OFFSET_PX, 2)

	var surf_z: float = _get_water_level_z() if _is_cell_flooded(spawn_xy) else _sample_ground_z(spawn_xy)
	_rotor_demo = {
		"id": ROTOR_DEMO_ID,
		"node": rnode,
		"root_part_id": root_part_id,
		"center_xy": center_xy,
		"orbit_angle": 0.0,
		"orbit_radius": ROTOR_DEMO_ORBIT_RADIUS,
		"target_alt_vox": ROTOR_DEMO_ALT_VOX,
		"world_xy": spawn_xy,
		"world_z": surf_z + ROTOR_DEMO_ALT_VOX,
		"alt_vox": ROTOR_DEMO_ALT_VOX,
		"unit_height_vox": 27.0,
		"dust_cooldown": 0.0,
	}
	_reveal_all_friendly_fow(true)
	_sync_scene()
	_update_hud_status()
	if _hud != null:
		_hud.call("sync_rotor_button", true)
		_hud.call("set_status_message", "Rotor hover demo ON at (%.0f, %.0f)" % [center_xy.x, center_xy.y])
	return {
		"ok": true,
		"id": ROTOR_DEMO_ID,
		"center_xy": center_xy,
		"world_xy": spawn_xy,
		"alt_vox": ROTOR_DEMO_ALT_VOX,
	}


func despawn_rotor_demo_craft() -> void:
	if not (_rotor_demo is Dictionary):
		_rotor_demo = null
		return
	var rd: Dictionary = _rotor_demo as Dictionary
	var rid: String = str(rd.get("id", ROTOR_DEMO_ID))
	var rnode: Node2D = rd.get("node", null) as Node2D
	_rotor_demo = null
	if _terrain != null and is_instance_valid(_terrain):
		if _terrain.has_method("unregister_rotor_downwash_source"):
			_terrain.call("unregister_rotor_downwash_source", rid)
		if _terrain.has_method("unregister_water_wake_source"):
			_terrain.call("unregister_water_wake_source", rid + "_wash")
	if rnode != null and is_instance_valid(rnode):
		if rnode.has_method("reset_rotorcraft"):
			rnode.call("reset_rotorcraft")
		if rnode.has_method("clear_fx"):
			rnode.call("clear_fx")
		var p: Node = rnode.get_parent()
		if p != null:
			p.remove_child(rnode)
		rnode.free()
	if _hud != null and is_instance_valid(_hud):
		_hud.call("sync_rotor_button", false)
	if _initialized:
		_sync_scene()
		_update_hud_status()


func set_rotor_demo_enabled(enabled: bool) -> void:
	if enabled:
		spawn_rotor_demo_craft()
	else:
		despawn_rotor_demo_craft()
		if _hud != null and is_instance_valid(_hud):
			_hud.call("set_status_message", "Rotor hover demo OFF")


func is_beacon_jet_demo_enabled() -> bool:
	return _beacon_jet_enabled


func spawn_fixed_wing_demo_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary:
	if not _initialized or _terrain == null or _batch == null or _stack_script == null:
		return {"ok": false, "error": "controller not initialized"}
	despawn_fixed_wing_demo_craft()

	var center_xy: Vector2 = preferred_xy
	if center_xy == Vector2.ZERO or not _is_cell_in_bounds(center_xy):
		if not _units.is_empty():
			center_xy = _units[0]["world_xy"] as Vector2
		else:
			center_xy = Vector2.ZERO

	var spawn_xy: Vector2 = center_xy + Vector2(FIXED_WING_ORBIT_RADIUS, 0.0)
	var jet_manifest: String = _resolve_asset_manifest("grizzly_v2")
	var fnode: Node2D = _stack_script.new() as Node2D
	fnode.name = FIXED_WING_DEMO_ID
	fnode.set("render_mode", RENDER_MODE_SINGLE_QUAD_FAST)
	fnode.set("use_shared_outline_batch", true)
	fnode.set("fow_visible_in_explored", false)
	fnode.set("auto_animate", false)
	fnode.set("use_team_color", true)
	fnode.set("team_color", Color(1.0, 0.56, 0.16, 1.0))
	fnode.set("pixel_scale", float(_camera_rig.get("pixel_scale")) if _camera_rig != null else 2.0)
	fnode.set("yaw_deg", float(_camera_rig.get("orbit_deg")) if _camera_rig != null else 0.0)
	fnode.set("pitch_deg", float(_camera_rig.get("pitch_deg")) if _camera_rig != null else 42.8)
	_batch.add_child(fnode)
	var err: int = int(fnode.call("load_manifest", jet_manifest))
	if err != OK:
		if fnode.get_parent() != null:
			fnode.get_parent().remove_child(fnode)
		fnode.free()
		return {"ok": false, "error": "failed to load fixed-wing demo manifest (err=%d)" % err}

	var root_part_id: String = str(fnode.call("get_root_part_id")) if fnode.has_method("get_root_part_id") else ""
	var init_vel := Vector2(0.0, FIXED_WING_ORBIT_RADIUS * FIXED_WING_ORBIT_SPEED_RAD)
	if not root_part_id.is_empty() and fnode.has_method("set_part_angle_deg"):
		fnode.call("set_part_angle_deg", root_part_id, 90.0)
	if fnode.has_method("step_fixed_wing"):
		fnode.call("step_fixed_wing", 0.0, init_vel, FIXED_WING_ORBIT_SPEED_RAD, 0.0, 0.0)

	var surf_z: float = _get_water_level_z() if _is_cell_flooded(spawn_xy) else _sample_ground_z(spawn_xy)
	_fixed_wing_craft = {
		"id": FIXED_WING_DEMO_ID,
		"node": fnode,
		"root_part_id": root_part_id,
		"center_xy": center_xy,
		"orbit_angle": 0.0,
		"orbit_radius": FIXED_WING_ORBIT_RADIUS,
		"world_xy": spawn_xy,
		"world_z": surf_z + FIXED_WING_ALT_VOX,
		"alt_vox": FIXED_WING_ALT_VOX,
		"unit_height_vox": 27.0,
		"contrail_cooldown": 0.0,
	}
	_sync_scene()
	_update_hud_status()
	return {
		"ok": true,
		"id": FIXED_WING_DEMO_ID,
		"center_xy": center_xy,
		"world_xy": spawn_xy,
		"alt_vox": FIXED_WING_ALT_VOX,
	}


func despawn_fixed_wing_demo_craft() -> void:
	if not (_fixed_wing_craft is Dictionary):
		_fixed_wing_craft = null
		return
	var fd: Dictionary = _fixed_wing_craft as Dictionary
	var fnode: Node2D = fd.get("node", null) as Node2D
	_fixed_wing_craft = null
	if fnode != null and is_instance_valid(fnode):
		if fnode.has_method("clear_pose_layer"):
			fnode.call("clear_pose_layer", "fixed_wing")
		if fnode.has_method("clear_fx"):
			fnode.call("clear_fx")
		var p: Node = fnode.get_parent()
		if p != null:
			p.remove_child(fnode)
		fnode.free()
	if _initialized:
		_sync_scene()
		_update_hud_status()


func set_beacon_jet_demo_enabled(enabled: bool) -> void:
	_beacon_jet_enabled = enabled
	if enabled:
		spawn_fixed_wing_demo_craft()
		if _hud != null and is_instance_valid(_hud):
			_hud.call("sync_beacon_button", true)
			_hud.call("set_status_message", "Beacon/Jet demo ON")
	else:
		despawn_fixed_wing_demo_craft()
		if not _units.is_empty():
			var t0_node: Node2D = _units[0].get("node", null) as Node2D
			if t0_node != null and is_instance_valid(t0_node) and t0_node.has_method("clear_fx"):
				t0_node.call("clear_fx")
		if _hud != null and is_instance_valid(_hud):
			_hud.call("sync_beacon_button", false)
			_hud.call("set_status_message", "Beacon/Jet demo OFF")


func spawn_water_patrol_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary:
	if not _initialized or _terrain == null or _batch == null or _stack_script == null:
		return {"ok": false, "error": "controller not initialized"}

	var existing_xy: Array[Vector2] = []
	for i in range(_units.size() - 1, -1, -1):
		var u: Dictionary = _units[i]
		if str(u["id"]) == "patrol_0":
			_reset_unit_water_state(u, true)
			var old_node: Node2D = u.get("node", null) as Node2D
			if old_node != null and is_instance_valid(old_node):
				var p: Node = old_node.get_parent()
				if p != null:
					p.remove_child(old_node)
				old_node.free()
			_units.remove_at(i)
			_selected_ids.erase("patrol_0")
		else:
			existing_xy.append(u["world_xy"] as Vector2)

	var found: Dictionary = _find_deep_water_spawn_xy(preferred_xy, 2.0, 26.0, existing_xy)
	if not bool(found.get("ok", false)):
		return {"ok": false, "error": "no deep flooded water cell (depth >= 2.0 vox) found on %s" % _current_map_name}

	var spawn_xy: Vector2 = found["xy"] as Vector2
	var depth_vox: float = float(found["depth_vox"])
	var tank_manifest: String = _resolve_asset_manifest("grizzly_v2")
	var unit_node: Node2D = _stack_script.new() as Node2D
	unit_node.name = "patrol_0"
	unit_node.set("render_mode", RENDER_MODE_SINGLE_QUAD_FAST)
	unit_node.set("use_shared_outline_batch", true)
	unit_node.set("fow_visible_in_explored", false)
	unit_node.set("auto_animate", false)
	unit_node.set("use_team_color", true)
	unit_node.set("team_color", Color(0.12, 0.86, 0.82, 1.0))
	unit_node.set("water_reflection_enabled", true)
	unit_node.set("buoyancy_enabled", true)
	unit_node.set("pixel_scale", float(_camera_rig.get("pixel_scale")) if _camera_rig != null else 2.0)
	unit_node.set("yaw_deg", float(_camera_rig.get("orbit_deg")) if _camera_rig != null else 0.0)
	unit_node.set("pitch_deg", float(_camera_rig.get("pitch_deg")) if _camera_rig != null else 42.8)
	_batch.add_child(unit_node)
	var err: int = int(unit_node.call("load_manifest", tank_manifest))
	if err != OK:
		if unit_node.get_parent() != null:
			unit_node.get_parent().remove_child(unit_node)
		unit_node.free()
		return {"ok": false, "error": "failed to load patrol craft manifest (err=%d)" % err}

	var root_part_id: String = str(unit_node.call("get_root_part_id")) if unit_node.has_method("get_root_part_id") else ""
	var heading_deg: float = 0.0
	if not root_part_id.is_empty() and unit_node.has_method("set_part_angle_deg"):
		unit_node.call("set_part_angle_deg", root_part_id, heading_deg)
	var wl: float = _get_water_level_z()
	var unit_entry: Dictionary = {
		"id": "patrol_0",
		"kind": "tank",
		"node": unit_node,
		"root_part_id": root_part_id,
		"world_xy": spawn_xy,
		"world_z": wl,
		"heading_deg": heading_deg,
		"prev_speed": 0.0,
		"unit_height_vox": 27.0,
		"speed": TANK_MOVE_SPEED,
		"fow_radius": TANK_FOW_RADIUS,
		"range_radius": TANK_RANGE_VOX,
		"sel_radius": 18.0,
		"tread_radius": 3.5,
		"tread_strength": 0.85,
		"amphibious": true,
		"on_water": true,
		"buoyancy_heave_z": 0.0,
		"has_target": false,
		"move_target": spawn_xy,
	}
	_units.append(unit_entry)
	if _terrain.has_method("register_water_wake_source"):
		_terrain.call("register_water_wake_source", "patrol_0", spawn_xy, Vector2(1.0, 0.0), 0.0, 10.0, 5.5, true)
	_reveal_all_friendly_fow(true)
	_rebuild_tactical_rings()
	_sync_scene()
	_update_hud_status()
	if _hud != null:
		_hud.call("set_status_message", "Spawned patrol_0 at (%.0f, %.0f) depth=%.1f" % [spawn_xy.x, spawn_xy.y, depth_vox])
	return {
		"ok": true,
		"id": "patrol_0",
		"world_xy": spawn_xy,
		"depth_vox": depth_vox,
		"water_level_z": wl,
	}


func set_crater_tool_active(active: bool) -> void:
	_crater_tool_active = active
	if _hud != null:
		_hud.call("sync_crater_tool_button", _crater_tool_active)
		_hud.call("set_status_message", "Crater tool ON (LMB to fire)" if _crater_tool_active else "Crater tool OFF")


# --- v1.7.1 Tactical HUD, Minimap, Searchlights, Waves & Motion Controls ---

static func _burrow_state_label(raw_state: int) -> String:
	match raw_state:
		0:
			return "SURFACE"
		1, 2:
			return "BURROWING"
		3:
			return "UNDERGROUND"
		4, 5, 6:
			return "EMERGING"
		_:
			return "SURFACE"


static func _override_kind_name(kind: int, params: Dictionary = {}) -> String:
	var tag_s: String = str(params.get("tag", "")).strip_edges()
	if not tag_s.is_empty():
		return tag_s
	match kind:
		1:
			return "shove_spin"
		2:
			return "magnetic_pull"
		3:
			return "airlift_carry"
		4:
			return "emp_stall"
		_:
			return "NONE"


func _get_unit_dict_by_id(unit_id: String) -> Dictionary:
	for u in _units:
		if str(u["id"]) == unit_id:
			return u
	return {}


func _get_selected_lead_unit(fallback_first: bool = false) -> Dictionary:
	for sid in _selected_ids:
		var ud: Dictionary = _get_unit_dict_by_id(sid)
		if not ud.is_empty():
			return ud
	if fallback_first and not _units.is_empty():
		return _units[0]
	return {}


func _ensure_unit_motion(u: Dictionary) -> void:
	var uid: String = str(u["id"])
	if not _burrow_bodies.has(uid) and _burrow_class != null:
		var b: RefCounted = _burrow_class.new() as RefCounted
		if b != null:
			b.call("reset", u["world_xy"] as Vector2, deg_to_rad(float(u["heading_deg"])))
			var unode: Node2D = u.get("node", null) as Node2D
			if unode != null and is_instance_valid(unode):
				b.call("sync_height_from_stack", unode)
			_burrow_bodies[uid] = b
	if not _jumpjet_bodies.has(uid) and _jumpjet_class != null:
		var jj: RefCounted = _jumpjet_class.new() as RefCounted
		if jj != null:
			jj.call("reset", u["world_xy"] as Vector2, deg_to_rad(float(u["heading_deg"])))
			_jumpjet_bodies[uid] = jj
	if not _override_stacks.has(uid) and _override_stack_class != null:
		var st: RefCounted = _override_stack_class.new() as RefCounted
		if st != null:
			_override_stacks[uid] = st


func _pop_unit_override_token(uid: String, token_key: String) -> void:
	if not _override_tokens.has(uid):
		return
	var tokens: Dictionary = _override_tokens[uid] as Dictionary
	if not tokens.has(token_key):
		return
	var oid: int = int(tokens[token_key])
	tokens.erase(token_key)
	_override_tokens[uid] = tokens
	if _override_stacks.has(uid):
		var st: RefCounted = _override_stacks[uid] as RefCounted
		if st != null and st.has_method("pop_override"):
			st.call("pop_override", oid)


func _push_unit_override_token(uid: String, token_key: String, kind: int, priority: int, params: Dictionary) -> void:
	if not _override_stacks.has(uid):
		return
	var st: RefCounted = _override_stacks[uid] as RefCounted
	if st == null:
		return
	var tokens: Dictionary = (_override_tokens.get(uid, {}) as Dictionary)
	if tokens.has(token_key):
		var existing_id: int = int(tokens[token_key])
		if st.has_method("update_override_params") and bool(st.call("update_override_params", existing_id, params)):
			return
		tokens.erase(token_key)
	if st.has_method("push_override"):
		var oid: int = int(st.call("push_override", kind, priority, 0.0, params))
		if oid >= 0:
			tokens[token_key] = oid
			_override_tokens[uid] = tokens


func _clear_all_unit_motion() -> void:
	for uid in _jumpjet_bodies.keys():
		var jj: RefCounted = _jumpjet_bodies[uid] as RefCounted
		if jj != null and jj.has_method("unregister_thruster_wash"):
			jj.call("unregister_thruster_wash")
	_burrow_bodies.clear()
	_jumpjet_bodies.clear()
	_override_stacks.clear()
	_override_tokens.clear()
	for u in _units:
		u["jumpjet_alt_vox"] = 0.0
		u["override_alt_vox"] = 0.0
		var unode: Node2D = u.get("node", null) as Node2D
		if unode != null and is_instance_valid(unode):
			unode.set("clip_z_offset", 0.0)
			if unode.has_method("clear_pose_layer"):
				unode.call("clear_pose_layer", "burrow")
				unode.call("clear_pose_layer", "jumpjet")
				unode.call("clear_pose_layer", "loco_override")


func _step_unit_motion(step_dt: float, bounds: Vector2) -> bool:
	var any_moved: bool = false
	var h_cb := func(wx: float, wy: float) -> float:
		return _sample_ground_z(Vector2(wx, wy))
	for u in _units:
		var uid: String = str(u["id"])
		var unode: Node2D = u.get("node", null) as Node2D
		if unode == null or not is_instance_valid(unode):
			continue
		var root_pid: String = str(u.get("root_part_id", ""))
		var u_moved: bool = false

		if _burrow_bodies.has(uid):
			var b: RefCounted = _burrow_bodies[uid] as RefCounted
			if b != null:
				var prev_bstate: int = int(b.get("state"))
				var prev_bpos: Vector2 = b.get("pos_xy") as Vector2
				if prev_bstate != 0:
					var b_snap: Dictionary = b.call("step", step_dt) as Dictionary
					var new_bpos: Vector2 = b_snap.get("pos_xy", prev_bpos) as Vector2
					new_bpos.x = clampf(new_bpos.x, -bounds.x + 16.0, bounds.x - 16.0)
					new_bpos.y = clampf(new_bpos.y, -bounds.y + 16.0, bounds.y - 16.0)
					u["world_xy"] = new_bpos
					u["heading_deg"] = fposmod(rad_to_deg(float(b_snap.get("heading_rad", 0.0))), 360.0)
					if not root_pid.is_empty() and unode.has_method("set_part_angle_deg"):
						unode.call("set_part_angle_deg", root_pid, float(u["heading_deg"]))
					b.call("apply_to_stack", unode, "burrow")
					if int(b_snap.get("state", 0)) == 0:
						_pop_unit_override_token(uid, "burrow")
					u_moved = true

		if _jumpjet_bodies.has(uid):
			var jj: RefCounted = _jumpjet_bodies[uid] as RefCounted
			if jj != null:
				var prev_jstate: int = int(jj.get("state"))
				if prev_jstate != 0:
					var j_snap: Dictionary = jj.call("step", step_dt, h_cb) as Dictionary
					var new_jpos: Vector2 = j_snap.get("pos_xy", u["world_xy"] as Vector2) as Vector2
					new_jpos.x = clampf(new_jpos.x, -bounds.x + 16.0, bounds.x - 16.0)
					new_jpos.y = clampf(new_jpos.y, -bounds.y + 16.0, bounds.y - 16.0)
					var alt_j: float = float(j_snap.get("altitude_vox", 0.0))
					u["world_xy"] = new_jpos
					u["jumpjet_alt_vox"] = alt_j
					u["heading_deg"] = fposmod(rad_to_deg(float(j_snap.get("heading_rad", 0.0))), 360.0)
					if not root_pid.is_empty() and unode.has_method("set_part_angle_deg"):
						unode.call("set_part_angle_deg", root_pid, float(u["heading_deg"]))
					jj.call("apply_to_stack", unode, "jumpjet")
					if _terrain != null and is_instance_valid(_terrain) and jj.has_method("sync_thruster_wash"):
						jj.call("sync_thruster_wash", _terrain, "jj_wash_%s" % uid)
					if int(j_snap.get("state", 0)) == 0:
						u["jumpjet_alt_vox"] = 0.0
						_pop_unit_override_token(uid, "jumpjet")
					u_moved = true
				elif float(u.get("jumpjet_alt_vox", 0.0)) > 0.0:
					u["jumpjet_alt_vox"] = 0.0
					_pop_unit_override_token(uid, "jumpjet")

		if _override_stacks.has(uid):
			var st: RefCounted = _override_stacks[uid] as RefCounted
			if st != null and bool(st.call("has_active_override")):
				var active_ov: Dictionary = st.call("get_active_override") as Dictionary
				var ov_params: Dictionary = (active_ov.get("params", {}) as Dictionary)
				var is_managed_tag: bool = not str(ov_params.get("tag", "")).is_empty()
				var base_st: Dictionary = {
					"pos_xy": u["world_xy"] as Vector2,
					"heading_rad": deg_to_rad(float(u["heading_deg"])),
					"ground_z": _sample_ground_z(u["world_xy"] as Vector2),
					"altitude_vox": float(u.get("jumpjet_alt_vox", 0.0)),
					"shear_xy": Vector2.ZERO,
					"squash_z": 1.0,
				}
				var ov_res: Dictionary = st.call("step", base_st, step_dt) as Dictionary
				if bool(ov_res.get("override_active", false)):
					if not is_managed_tag:
						var o_pos: Vector2 = ov_res.get("pos_xy", u["world_xy"] as Vector2) as Vector2
						u["world_xy"] = Vector2(
							clampf(o_pos.x, -bounds.x + 16.0, bounds.x - 16.0),
							clampf(o_pos.y, -bounds.y + 16.0, bounds.y - 16.0)
						)
						u["heading_deg"] = fposmod(rad_to_deg(float(ov_res.get("heading_rad", 0.0))), 360.0)
						u["override_alt_vox"] = float(ov_res.get("alt_vox_delta", 0.0))
						st.call("apply_to_stack", unode, "loco_override")
						u_moved = true
					else:
						u["override_alt_vox"] = 0.0
				else:
					u["override_alt_vox"] = 0.0
					st.call("apply_to_stack", unode, "loco_override")
			elif float(u.get("override_alt_vox", 0.0)) != 0.0:
				u["override_alt_vox"] = 0.0

		if u_moved:
			any_moved = true
	return any_moved


func _on_minimap_pan_requested(world_xy: Vector2) -> void:
	if _camera_rig == null or not is_instance_valid(_camera_rig):
		return
	var bounds: Vector2 = _get_terrain_bounds()
	var target := Vector2(
		clampf(world_xy.x, -bounds.x, bounds.x),
		clampf(world_xy.y, -bounds.y, bounds.y)
	)
	_camera_rig.call(
		"set_camera_state",
		target,
		float(_camera_rig.get("orbit_deg")),
		float(_camera_rig.get("pitch_deg")),
		float(_camera_rig.get("pixel_scale"))
	)


func _rebuild_minimap_terrain() -> void:
	if _hud == null or not is_instance_valid(_hud) or _terrain == null or not is_instance_valid(_terrain):
		return
	if not _hud.has_method("setup_minimap_terrain"):
		return
	const MM_SIZE: int = 64
	var bounds: Vector2 = _get_terrain_bounds()
	var img := Image.create(MM_SIZE, MM_SIZE, false, Image.FORMAT_RGBA8)
	var has_water: bool = false
	var wl_z: float = -900.0
	var wl_v: Variant = _terrain.get("_water_level_z")
	if wl_v != null and is_finite(float(wl_v)):
		wl_z = float(wl_v)
		has_water = wl_z > -900.0
	var min_h: float = 1e9
	var max_h: float = -1e9
	var heights := PackedFloat32Array()
	heights.resize(MM_SIZE * MM_SIZE)
	var flooded := PackedByteArray()
	flooded.resize(MM_SIZE * MM_SIZE)
	var can_check_flood: bool = has_water and _terrain.has_method("is_flooded")
	for py in range(MM_SIZE):
		var v: float = (float(py) + 0.5) / float(MM_SIZE)
		var wy: float = lerpf(-bounds.y, bounds.y, v)
		for px in range(MM_SIZE):
			var u: float = (float(px) + 0.5) / float(MM_SIZE)
			var wx: float = lerpf(-bounds.x, bounds.x, u)
			var h: float = _sample_ground_z(Vector2(wx, wy))
			var idx: int = py * MM_SIZE + px
			heights[idx] = h
			var is_fl: bool = can_check_flood and bool(_terrain.call("is_flooded", wx, wy))
			flooded[idx] = 1 if is_fl else 0
			if not is_fl:
				if h < min_h:
					min_h = h
				if h > max_h:
					max_h = h
	var h_span: float = maxf(1.0, max_h - min_h)
	for py in range(MM_SIZE):
		for px in range(MM_SIZE):
			var idx: int = py * MM_SIZE + px
			var h: float = heights[idx]
			var col: Color
			if flooded[idx] != 0:
				var depth: float = clampf((wl_z - h) / 14.0, 0.0, 1.0)
				col = Color(0.08, 0.25, 0.45, 1.0).lerp(Color(0.04, 0.12, 0.26, 1.0), depth)
			else:
				var t: float = clampf((h - min_h) / h_span, 0.0, 1.0)
				var hl: float = heights[py * MM_SIZE + maxi(0, px - 1)]
				var hu: float = heights[maxi(0, py - 1) * MM_SIZE + px]
				var shade: float = clampf(0.88 + ((h - hl) + (h - hu)) * 0.035, 0.65, 1.22)
				var base := Color(0.15, 0.24, 0.19, 1.0).lerp(Color(0.46, 0.48, 0.42, 1.0), t)
				col = Color(clampf(base.r * shade, 0.0, 1.0), clampf(base.g * shade, 0.0, 1.0), clampf(base.b * shade, 0.0, 1.0), 1.0)
			img.set_pixel(px, py, col)
	_hud.call("setup_minimap_terrain", img, bounds)


func get_selected_unit_hud_state() -> Dictionary:
	var u: Dictionary = _get_selected_lead_unit(false)
	if u.is_empty():
		return {
			"has_selection": false,
			"selected_count": 0,
			"id": "",
			"kind": "",
			"world_xy": Vector2.ZERO,
			"altitude_vox": 0.0,
			"burrow_state": "SURFACE",
			"burrow_raw_state": 0,
			"clip_z_offset": 0.0,
			"override_name": "NONE",
			"override_active": false,
		}
	var uid: String = str(u["id"])
	var unode: Node2D = u.get("node", null) as Node2D
	var raw_burrow: int = 0
	if _burrow_bodies.has(uid):
		var b: RefCounted = _burrow_bodies[uid] as RefCounted
		if b != null:
			raw_burrow = int(b.get("state"))
	var alt_vox: float = float(u.get("jumpjet_alt_vox", 0.0)) + float(u.get("override_alt_vox", 0.0))
	var clip_z: float = float(unode.get("clip_z_offset")) if (unode != null and is_instance_valid(unode)) else 0.0
	var ov_name: String = "NONE"
	var ov_active: bool = false
	if _override_stacks.has(uid):
		var st: RefCounted = _override_stacks[uid] as RefCounted
		if st != null and bool(st.call("has_active_override")):
			var ao: Dictionary = st.call("get_active_override") as Dictionary
			ov_active = true
			ov_name = _override_kind_name(int(ao.get("kind", 0)), ao.get("params", {}) as Dictionary)
	return {
		"has_selection": true,
		"selected_count": _selected_ids.size(),
		"id": uid,
		"kind": str(u.get("kind", "")),
		"world_xy": u["world_xy"] as Vector2,
		"altitude_vox": maxf(0.0, alt_vox),
		"burrow_state": _burrow_state_label(raw_burrow),
		"burrow_raw_state": raw_burrow,
		"clip_z_offset": maxf(0.0, clip_z),
		"override_name": ov_name,
		"override_active": ov_active,
	}


func get_minimap_snapshot() -> Dictionary:
	var bounds: Vector2 = _get_terrain_bounds()
	var unit_markers: Array[Dictionary] = []
	for u in _units:
		var uid: String = str(u["id"])
		var raw_b: int = 0
		if _burrow_bodies.has(uid):
			var b: RefCounted = _burrow_bodies[uid] as RefCounted
			if b != null:
				raw_b = int(b.get("state"))
		unit_markers.append({
			"id": uid,
			"kind": str(u.get("kind", "")),
			"world_xy": u["world_xy"] as Vector2,
			"selected": _selected_ids.has(uid),
			"burrow_state": _burrow_state_label(raw_b),
			"altitude_vox": float(u.get("jumpjet_alt_vox", 0.0)),
		})
	if _rotor_demo is Dictionary:
		var rd: Dictionary = _rotor_demo as Dictionary
		unit_markers.append({
			"id": str(rd.get("id", ROTOR_DEMO_ID)),
			"kind": "rotor",
			"world_xy": rd.get("world_xy", Vector2.ZERO) as Vector2,
			"selected": false,
			"burrow_state": "SURFACE",
			"altitude_vox": float(rd.get("alt_vox", 0.0)),
		})
	if _fixed_wing_craft is Dictionary:
		var fd: Dictionary = _fixed_wing_craft as Dictionary
		unit_markers.append({
			"id": str(fd.get("id", FIXED_WING_DEMO_ID)),
			"kind": "jet",
			"world_xy": fd.get("world_xy", Vector2.ZERO) as Vector2,
			"selected": false,
			"burrow_state": "SURFACE",
			"altitude_vox": float(fd.get("alt_vox", 0.0)),
		})

	var sl_markers: Array[Dictionary] = []
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("get_searchlights_packed"):
		var packed: Dictionary = _terrain.call("get_searchlights_packed") as Dictionary
		var cnt: int = int(packed.get("count", 0))
		var oc: PackedVector4Array = packed.get("origin_cone", PackedVector4Array())
		var tr: PackedVector4Array = packed.get("target_range", PackedVector4Array())
		var ci: PackedVector4Array = packed.get("col_int", PackedVector4Array())
		for i in range(mini(cnt, mini(oc.size(), mini(tr.size(), ci.size())))):
			sl_markers.append({
				"origin_xy": Vector2(oc[i].x, oc[i].y),
				"target_xy": Vector2(tr[i].x, tr[i].y),
				"cone_rad": oc[i].w,
				"range_vox": tr[i].z,
				"color": Color(ci[i].x, ci[i].y, ci[i].z, 1.0),
			})

	var cam_center := Vector2.ZERO
	var cam_rect := Rect2()
	if _camera_rig != null and is_instance_valid(_camera_rig):
		var cv: Variant = _camera_rig.get("center_vs")
		if cv is Vector2:
			cam_center = cv as Vector2
		var disp_sz: Vector2 = _get_presenter_disp_size()
		var ps: float = maxf(1.0, float(_camera_rig.get("pixel_scale")))
		var pitch_rad: float = deg_to_rad(clampf(float(_camera_rig.get("pitch_deg")), 15.0, 80.0))
		var half_w: float = disp_sz.x / (2.0 * ps)
		var half_h: float = disp_sz.y / (2.0 * ps * maxf(0.25, sin(pitch_rad)))
		cam_rect = Rect2(cam_center - Vector2(half_w, half_h), Vector2(half_w * 2.0, half_h * 2.0))

	return {
		"bounds_half": bounds,
		"units": unit_markers,
		"searchlights": sl_markers,
		"camera_center_vs": cam_center,
		"camera_rect_world": cam_rect,
	}


func set_searchlight_demo_enabled(enabled: bool) -> void:
	_searchlight_demo_enabled = enabled
	if _terrain != null and is_instance_valid(_terrain):
		if enabled:
			var anchor: Vector2 = (_units[0]["world_xy"] as Vector2) if not _units.is_empty() else Vector2(-96.0, -48.0)
			var lights: Array[Dictionary] = [
				{
					"id": "sl_demo_0",
					"origin_vox": [anchor.x - 90.0, anchor.y - 70.0, 38.0],
					"target_xy": [anchor.x + 24.0, anchor.y + 12.0],
					"cone_rad": 0.34,
					"range_vox": 220.0,
					"color": [1.0, 0.92, 0.68],
					"intensity": 2.0,
					"behavior_mode": 1,
					"sweep_amp_rad": 0.52,
					"sweep_speed": 0.9,
					"phase": 0.0,
				},
				{
					"id": "sl_demo_1",
					"origin_vox": [anchor.x + 110.0, anchor.y - 60.0, 42.0],
					"target_xy": [anchor.x + 16.0, anchor.y + 20.0],
					"cone_rad": 0.28,
					"range_vox": 190.0,
					"color": [0.45, 0.85, 1.0],
					"intensity": 1.7,
					"behavior_mode": 2,
					"orbit_radius_vox": 58.0,
					"sweep_speed": 1.2,
					"phase": 1.2,
				},
			]
			if _terrain.has_method("set_searchlights"):
				_terrain.call("set_searchlights", lights)
		else:
			if _terrain.has_method("clear_searchlights"):
				_terrain.call("clear_searchlights")
		if _terrain.has_method("sync_searchlights_to_batch"):
			_terrain.call("sync_searchlights_to_batch", _batch)
	if _hud != null and is_instance_valid(_hud):
		if _hud.has_method("sync_searchlight_button"):
			_hud.call("sync_searchlight_button", _searchlight_demo_enabled)
		_hud.call("set_status_message", "Searchlights ON" if _searchlight_demo_enabled else "Searchlights OFF")
	_update_hud_status()


func set_vpl_light_steps(steps: int) -> void:
	_vpl_light_steps = clampi(steps, 0, 32)
	if _terrain != null and is_instance_valid(_terrain):
		_terrain.set("vpl_light_steps", _vpl_light_steps)
	if _hud != null and is_instance_valid(_hud):
		if _hud.has_method("sync_vpl_steps"):
			_hud.call("sync_vpl_steps", _vpl_light_steps)
		_hud.call("set_status_message", "VPL light steps: %d" % _vpl_light_steps)


func trigger_demo_sonic_wave() -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain) or not _terrain.has_method("trigger_sonic_wave"):
		return {"ok": false, "error": "terrain lacks trigger_sonic_wave"}
	var u: Dictionary = _get_selected_lead_unit(true)
	if u.is_empty():
		return {"ok": false, "error": "no unit available"}
	var origin: Vector2 = u["world_xy"] as Vector2
	var dir := Vector2(cos(deg_to_rad(float(u["heading_deg"]))), sin(deg_to_rad(float(u["heading_deg"]))))
	if _has_cursor_world and _last_cursor_world_xy.distance_to(origin) > 4.0:
		dir = (_last_cursor_world_xy - origin).normalized()
	var wid: String = str(_terrain.call("trigger_sonic_wave", origin, dir, 145.0, 200.0, 15.0, 5.5, Color(0.55, 0.92, 1.0)))
	if _hud != null and is_instance_valid(_hud):
		_hud.call("set_status_message", "Sonic wave: %s" % wid)
	return {"ok": not wid.is_empty(), "id": wid, "origin_xy": origin, "dir_xy": dir}


func trigger_demo_laser_beam() -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain) or not _terrain.has_method("trigger_laser_beam"):
		return {"ok": false, "error": "terrain lacks trigger_laser_beam"}
	var u: Dictionary = _get_selected_lead_unit(true)
	if u.is_empty():
		return {"ok": false, "error": "no unit available"}
	var p0: Vector2 = u["world_xy"] as Vector2
	var dir := Vector2(cos(deg_to_rad(float(u["heading_deg"]))), sin(deg_to_rad(float(u["heading_deg"]))))
	var p1: Vector2 = _last_cursor_world_xy if (_has_cursor_world and _last_cursor_world_xy.distance_to(p0) > 8.0) else (p0 + dir * 130.0)
	var wid: String = str(_terrain.call("trigger_laser_beam", p0, p1, 0.45, 2.0, 6.0, Color(1.0, 0.24, 0.18)))
	if _hud != null and is_instance_valid(_hud):
		_hud.call("set_status_message", "Laser beam: %s" % wid)
	return {"ok": not wid.is_empty(), "id": wid, "p0_xy": p0, "p1_xy": p1}


func set_selected_burrow_enabled(enabled: bool) -> Dictionary:
	var u: Dictionary = _get_selected_lead_unit(true)
	if u.is_empty():
		return {"ok": false, "error": "no unit available"}
	var uid: String = str(u["id"])
	if _selected_ids.is_empty():
		_selected_ids = [uid]
	_ensure_unit_motion(u)
	if not _burrow_bodies.has(uid):
		return {"ok": false, "error": "motion script unavailable"}
	var b: RefCounted = _burrow_bodies[uid] as RefCounted
	var unode: Node2D = u.get("node", null) as Node2D
	if unode == null or not is_instance_valid(unode):
		return {"ok": false, "error": "unit node invalid"}
	var cur_xy: Vector2 = u["world_xy"] as Vector2
	var hrad: float = deg_to_rad(float(u["heading_deg"]))
	var bounds: Vector2 = _get_terrain_bounds()
	if enabled:
		# Reset any active jumpjet so burrow clip_z_offset does not fight airborne altitude.
		if _jumpjet_bodies.has(uid):
			var jj: RefCounted = _jumpjet_bodies[uid] as RefCounted
			if jj != null and int(jj.get("state")) != 0:
				jj.call("reset", cur_xy, hrad)
				jj.call("apply_to_stack", unode, "jumpjet")
				u["jumpjet_alt_vox"] = 0.0
				_pop_unit_override_token(uid, "jumpjet")
		b.call("sync_height_from_stack", unode)
		if int(b.get("state")) == 0:
			b.call("reset", cur_xy, hrad)
		var tgt: Vector2 = cur_xy + Vector2(cos(hrad), sin(hrad)) * 48.0
		if _has_cursor_world and _last_cursor_world_xy.distance_to(cur_xy) >= 16.0:
			tgt = _last_cursor_world_xy
		tgt.x = clampf(tgt.x, -bounds.x + 16.0, bounds.x - 16.0)
		tgt.y = clampf(tgt.y, -bounds.y + 16.0, bounds.y - 16.0)
		b.call("command_burrow_to", tgt)
		u["has_target"] = false
		_push_unit_override_token(uid, "burrow", 4, 20, {"tag": "burrow", "jitter_amp_px": 0.0, "squash_z": 1.0})
	else:
		b.call("command_abort")
	b.call("apply_to_stack", unode, "burrow")
	var b_state: int = int(b.get("state"))
	if b_state == 0:
		_pop_unit_override_token(uid, "burrow")
	_sync_scene()
	_update_hud_status()
	if _hud != null and is_instance_valid(_hud):
		if _hud.has_method("sync_burrow_button"):
			_hud.call("sync_burrow_button", b_state != 0)
		_hud.call("set_status_message", "Burrow %s: %s (%s)" % ["ON" if enabled else "ABORT", uid, _burrow_state_label(b_state)])
	return {
		"ok": true,
		"unit_id": uid,
		"enabled": enabled,
		"burrow_state": _burrow_state_label(b_state),
		"clip_z_offset": float(unode.get("clip_z_offset")),
	}


func trigger_selected_jumpjet(target_xy: Vector2 = Vector2.INF) -> Dictionary:
	var u: Dictionary = _get_selected_lead_unit(true)
	if u.is_empty():
		return {"ok": false, "error": "no unit available"}
	var uid: String = str(u["id"])
	if _selected_ids.is_empty():
		_selected_ids = [uid]
	_ensure_unit_motion(u)
	if not _jumpjet_bodies.has(uid):
		return {"ok": false, "error": "motion script unavailable"}
	var jj: RefCounted = _jumpjet_bodies[uid] as RefCounted
	var unode: Node2D = u.get("node", null) as Node2D
	if unode == null or not is_instance_valid(unode):
		return {"ok": false, "error": "unit node invalid"}
	var cur_xy: Vector2 = u["world_xy"] as Vector2
	var hrad: float = deg_to_rad(float(u["heading_deg"]))
	var bounds: Vector2 = _get_terrain_bounds()

	# Clear any active burrow so jumpjet launches cleanly from the surface.
	if _burrow_bodies.has(uid):
		var b: RefCounted = _burrow_bodies[uid] as RefCounted
		if b != null and int(b.get("state")) != 0:
			b.call("reset", cur_xy, hrad)
			b.call("apply_to_stack", unode, "burrow")
			_pop_unit_override_token(uid, "burrow")

	var has_explicit: bool = is_finite(target_xy.x) and is_finite(target_xy.y)
	var goal_xy: Vector2 = cur_xy
	if not has_explicit and int(jj.get("state")) != 0:
		jj.call("command_land")
		if _hud != null and is_instance_valid(_hud):
			_hud.call("set_status_message", "Jumpjet landing: %s" % uid)
	else:
		if has_explicit:
			goal_xy = target_xy
		elif _has_cursor_world and _last_cursor_world_xy.distance_to(cur_xy) >= 12.0:
			goal_xy = _last_cursor_world_xy
		else:
			goal_xy = cur_xy + Vector2(cos(hrad), sin(hrad)) * 84.0
		goal_xy.x = clampf(goal_xy.x, -bounds.x + 16.0, bounds.x - 16.0)
		goal_xy.y = clampf(goal_xy.y, -bounds.y + 16.0, bounds.y - 16.0)
		if int(jj.get("state")) == 0:
			jj.call("reset", cur_xy, hrad)
		jj.call("command_fly_to", goal_xy)
		u["has_target"] = false
		_push_unit_override_token(uid, "jumpjet", 3, 30, {"tag": "jumpjet", "carrier_xy": cur_xy, "carrier_alt_vox": float(jj.get("altitude_vox")), "sway_amp_px": 0.0})
		if _hud != null and is_instance_valid(_hud):
			_hud.call("set_status_message", "Jumpjet -> (%.0f, %.0f): %s" % [goal_xy.x, goal_xy.y, uid])
	jj.call("apply_to_stack", unode, "jumpjet")
	_sync_scene()
	_update_hud_status()
	return {
		"ok": true,
		"unit_id": uid,
		"state": int(jj.get("state")),
		"target_xy": goal_xy,
		"altitude_vox": float(jj.get("altitude_vox")),
	}


func quicksave(path: String = "") -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain):
		return {"ok": false, "error": "terrain missing"}
	var target_path: String = quicksave_path if path.is_empty() else path
	var units_meta: Array[Dictionary] = []
	for u in _units:
		var uxy: Vector2 = u["world_xy"] as Vector2
		units_meta.append({
			"name": str(u["id"]),
			"world_xy": [uxy.x, uxy.y],
			"unit_height_vox": float(u["unit_height_vox"]),
		})
	var res: Dictionary = _terrain.call("save_state_json", target_path, units_meta) as Dictionary
	if _hud != null:
		_hud.call("set_status_message", ("Saved %s" % target_path) if bool(res.get("ok", false)) else ("Save failed: %s" % str(res.get("error", ""))))
	return res


func quickload(path: String = "") -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain):
		return {"ok": false, "error": "terrain missing"}
	var target_path: String = quicksave_path if path.is_empty() else path
	var res: Dictionary = _terrain.call("load_state_json", target_path) as Dictionary
	if not bool(res.get("ok", false)):
		if _hud != null:
			_hud.call("set_status_message", "Load failed: %s" % str(res.get("error", "")))
		return res

	# Sync camera, FoW, X-Ray, and unit positions immediately after F9 restore.
	if _camera_rig != null:
		_camera_rig.call("sync_from_terrain")
	if _terrain.has_method("is_fow_enabled"):
		_fow_enabled = bool(_terrain.call("is_fow_enabled"))
	var occ_v: Variant = _terrain.get("unit_occlusion_enabled")
	if occ_v != null:
		_xray_enabled = bool(occ_v)
	var we_v: Variant = _terrain.get("water_enhanced")
	if we_v != null:
		_enhanced_water = bool(we_v)
	var ge_v: Variant = _terrain.get("grass_enhanced")
	if ge_v != null:
		_foliage_wind_enabled = bool(ge_v)
	var ql_tree_flags: int = TREE_SWARM_FLAGS_FLEX if _foliage_wind_enabled else TREE_SWARM_FLAGS
	for t in _trees:
		t["flags"] = ql_tree_flags
	if _hud != null:
		_hud.call("sync_fow_button", _fow_enabled)
		_hud.call("sync_xray_button", _xray_enabled)
		_hud.call("sync_water_button", _enhanced_water)
		_hud.call("sync_foliage_button", _foliage_wind_enabled)

	var restored_units: Variant = res.get("units", [])
	if restored_units is Array:
		var by_name: Dictionary = {}
		for ru in (restored_units as Array):
			if ru is Dictionary:
				var rd: Dictionary = ru as Dictionary
				by_name[str(rd.get("name", ""))] = rd
		for u in _units:
			var uid: String = str(u["id"])
			if by_name.has(uid):
				var wxy_v: Variant = (by_name[uid] as Dictionary).get("world_xy", null)
				if wxy_v is Array and (wxy_v as Array).size() >= 2:
					var wa: Array = wxy_v as Array
					var nxy := Vector2(float(wa[0]), float(wa[1]))
					u["world_xy"] = nxy
					u["has_target"] = false
					u["prev_speed"] = 0.0
					_unregister_trooper_brush(u)
					if bool(u.get("amphibious", false)) and _is_cell_flooded(nxy):
						u["world_z"] = _get_water_level_z() + float(u.get("buoyancy_heave_z", 0.0))
					else:
						_reset_unit_water_state(u, true)
						u["world_z"] = _sample_ground_z(nxy)

	set_beacon_jet_demo_enabled(false)
	_clear_all_unit_motion()
	_clear_all_unit_fx()
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("clear_trauma_kick"):
		_camera_rig.call("clear_trauma_kick")
	_clear_all_trooper_brushes()
	if _terrain.has_method("get_searchlights"):
		_searchlight_demo_enabled = not (_terrain.call("get_searchlights") as Array).is_empty()
	var vpl_v: Variant = _terrain.get("vpl_light_steps")
	if vpl_v != null:
		_vpl_light_steps = int(vpl_v)
	if bool(res.get("reloaded_map", false)):
		if _terrain.has_method("clear_water_wakes"):
			_terrain.call("clear_water_wakes", true)
		var loaded_name: String = str(res.get("map_path", "")).get_file().trim_suffix(".vsmap.json")
		if MAP_NAMES.has(loaded_name):
			_current_map_name = loaded_name
			if _hud != null and _hud.has_method("sync_map_selector"):
				_hud.call("sync_map_selector", _current_map_name)
		_spawn_trees()
	_rebuild_minimap_terrain()

	if _hud != null:
		_hud.call("sync_presenter_mode", _presenter_mode)
		_hud.call("sync_searchlight_button", _searchlight_demo_enabled)
		_hud.call("sync_vpl_steps", _vpl_light_steps)
		_hud.call("sync_burrow_button", false)
	_transient_lights.clear()
	_push_transient_lights()
	_reveal_all_friendly_fow(true)
	_rebuild_tactical_rings()
	_sync_scene()
	_update_hud_status()
	if _hud != null:
		_hud.call("set_status_message", "Loaded %s" % target_path)
	return res


func get_state_summary() -> Dictionary:
	var unit_list: Array[Dictionary] = []
	for u in _units:
		var unode: Node2D = u["node"] as Node2D
		var uxy: Vector2 = u["world_xy"] as Vector2
		unit_list.append({
			"id": str(u["id"]),
			"kind": str(u["kind"]),
			"world_xy": uxy,
			"world_z": float(u["world_z"]),
			"heading_deg": float(u["heading_deg"]),
			"flooded": _terrain.call("is_flooded", uxy.x, uxy.y) if (_terrain != null and _terrain.has_method("is_flooded")) else false,
			"amphibious": bool(u.get("amphibious", false)),
			"render_mode": int(unode.get("render_mode")) if (unode != null and is_instance_valid(unode)) else -1,
			"use_shared_outline_batch": bool(unode.get("use_shared_outline_batch")) if (unode != null and is_instance_valid(unode)) else false,
		})
	var flooded_trees: int = 0
	for t in _trees:
		var txy: Vector2 = t["world_xy"] as Vector2
		if _terrain != null and _terrain.has_method("is_flooded") and bool(_terrain.call("is_flooded", txy.x, txy.y)):
			flooded_trees += 1
	var crater_cnt: int = 0
	if _terrain != null and _terrain.has_method("get_telemetry"):
		crater_cnt = int((_terrain.call("get_telemetry") as Dictionary).get("crater_count", 0))
	return {
		"sdk_2d_dir": _sdk_2d_dir,
		"map_name": _current_map_name,
		"unit_count": _units.size(),
		"tree_count": _trees.size(),
		"flooded_trees": flooded_trees,
		"selected_ids": _selected_ids.duplicate(),
		"crater_count": crater_cnt,
		"fow_enabled": _fow_enabled,
		"xray_enabled": _xray_enabled,
		"enhanced_water": _enhanced_water,
		"foliage_wind_enabled": _foliage_wind_enabled,
		"rotor_demo_active": (_rotor_demo != null),
		"beacon_jet_enabled": _beacon_jet_enabled,
		"fixed_wing_active": (_fixed_wing_craft != null),
		"active_lights": _transient_lights.size(),
		"y_band_height": int(_batch.get("y_band_height")) if (_batch != null and is_instance_valid(_batch)) else 0,
		"quicksave_path": quicksave_path,
		"units": unit_list,
	}


# --- Hardened Agent Playtest Contract (vsplaytest/1) ---

static func _safe_num(v: Variant, fallback: float = 0.0) -> float:
	if v is float or v is int:
		var f: float = float(v)
		if is_finite(f):
			return f
	return fallback


static func _try_as_finite_num(v: Variant) -> Dictionary:
	if v is bool:
		return {"ok": false, "num": 0.0}
	if v is float or v is int:
		var f: float = float(v)
		if is_finite(f):
			return {"ok": true, "num": f}
	return {"ok": false, "num": 0.0}


static func _try_as_vec2(v: Variant) -> Dictionary:
	if v is Vector2:
		var v2: Vector2 = v as Vector2
		if is_finite(v2.x) and is_finite(v2.y):
			return {"ok": true, "vec": v2}
		return {"ok": false, "vec": Vector2.ZERO}
	if v is Array and (v as Array).size() >= 2:
		var arr: Array = v as Array
		var rx: Dictionary = _try_as_finite_num(arr[0])
		var ry: Dictionary = _try_as_finite_num(arr[1])
		if bool(rx["ok"]) and bool(ry["ok"]):
			return {"ok": true, "vec": Vector2(float(rx["num"]), float(ry["num"]))}
	return {"ok": false, "vec": Vector2.ZERO}


static func _vec2_arr(v: Vector2) -> Array:
	return [_safe_num(v.x, 0.0), _safe_num(v.y, 0.0)]


static func _sanitize_json_value(v: Variant) -> Variant:
	if v == null:
		return null
	if v is bool or v is String or v is int:
		return v
	if v is float:
		var f: float = float(v)
		return f if is_finite(f) else 0.0
	if v is Vector2:
		var v2: Vector2 = v as Vector2
		return [_safe_num(v2.x, 0.0), _safe_num(v2.y, 0.0)]
	if v is Vector3:
		var v3: Vector3 = v as Vector3
		return [_safe_num(v3.x, 0.0), _safe_num(v3.y, 0.0), _safe_num(v3.z, 0.0)]
	if v is Color:
		var c: Color = v as Color
		return [_safe_num(c.r, 0.0), _safe_num(c.g, 0.0), _safe_num(c.b, 0.0), _safe_num(c.a, 1.0)]
	if v is Array:
		var out_a: Array = []
		for item in (v as Array):
			out_a.append(_sanitize_json_value(item))
		return out_a
	if v is PackedStringArray:
		var out_s: Array = []
		for s in (v as PackedStringArray):
			out_s.append(str(s))
		return out_s
	if v is Dictionary:
		var out_d: Dictionary = {}
		for k in (v as Dictionary).keys():
			out_d[str(k)] = _sanitize_json_value((v as Dictionary)[k])
		return out_d
	return str(v)


func _find_unit_index(unit_id: String) -> int:
	for i in range(_units.size()):
		if str(_units[i]["id"]) == unit_id:
			return i
	return -1


func get_test_state() -> Dictionary:
	var crater_cnt: int = 0
	var vram_bytes: int = 0
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("get_telemetry"):
		var tel: Dictionary = _terrain.call("get_telemetry") as Dictionary
		crater_cnt = int(tel.get("crater_count", 0))
		vram_bytes = int(tel.get("vram_bytes", 0))

	var cam_center := Vector2.ZERO
	var cam_yaw: float = 0.0
	var cam_pitch: float = 42.8
	var cam_ps: float = 2.0
	var cam_kick := Vector2.ZERO
	if _camera_rig != null and is_instance_valid(_camera_rig):
		var cv: Variant = _camera_rig.get("center_vs")
		if cv is Vector2:
			cam_center = cv as Vector2
		cam_yaw = _safe_num(_camera_rig.get("orbit_deg"), 0.0)
		cam_pitch = _safe_num(_camera_rig.get("pitch_deg"), 42.8)
		cam_ps = _safe_num(_camera_rig.get("pixel_scale"), 2.0)
		if _camera_rig.has_method("get_kick_offset_px"):
			var kv: Variant = _camera_rig.call("get_kick_offset_px")
			if kv is Vector2:
				cam_kick = kv as Vector2

	var sel_ids_arr: Array = []
	for sid in _selected_ids:
		sel_ids_arr.append(str(sid))

	var active_fx_total: int = 0
	var unit_entries: Array = []
	for u in _units:
		var unode: Node2D = u.get("node", null) as Node2D
		var uxy: Vector2 = u["world_xy"] as Vector2
		var u_flooded: bool = false
		if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("is_flooded"):
			u_flooded = bool(_terrain.call("is_flooded", uxy.x, uxy.y))
		var u_fx: int = 0
		var u_flash: float = 0.0
		var u_hitstop: bool = false
		var u_shear := Vector2.ZERO
		var u_squash: float = 1.0
		var u_alt: float = 0.0
		if unode != null and is_instance_valid(unode):
			if unode.has_method("get_active_fx_count"):
				u_fx = int(unode.call("get_active_fx_count"))
			if unode.has_method("get_hit_flash_amount"):
				u_flash = _safe_num(unode.call("get_hit_flash_amount"), 0.0)
			if unode.has_method("is_in_hitstop"):
				u_hitstop = bool(unode.call("is_in_hitstop"))
			var sh_v: Variant = unode.get("deform_shear_xy")
			if sh_v is Vector2:
				u_shear = sh_v as Vector2
			u_squash = _safe_num(unode.get("deform_squash_z"), 1.0)
			u_alt = _safe_num(unode.get("altitude_vox"), 0.0)
		active_fx_total += u_fx
		unit_entries.append({
			"id": str(u["id"]),
			"kind": str(u["kind"]),
			"pos_xy": _vec2_arr(uxy),
			"z": _safe_num(u.get("world_z", 0.0), 0.0),
			"heading_deg": _safe_num(u.get("heading_deg", 0.0), 0.0),
			"flooded": u_flooded,
			"speed": _safe_num(u.get("prev_speed", 0.0), 0.0),
			"active_fx": u_fx,
			"hit_flash": u_flash,
			"hitstop": u_hitstop,
			"pose_shear_xy": _vec2_arr(u_shear),
			"pose_squash_z": u_squash,
			"pose_alt_vox": u_alt,
		})

	if _rotor_demo is Dictionary:
		var rnode: Node2D = (_rotor_demo as Dictionary).get("node", null) as Node2D
		if rnode != null and is_instance_valid(rnode) and rnode.has_method("get_active_fx_count"):
			active_fx_total += int(rnode.call("get_active_fx_count"))
	if _fixed_wing_craft is Dictionary:
		var fnode: Node2D = (_fixed_wing_craft as Dictionary).get("node", null) as Node2D
		if fnode != null and is_instance_valid(fnode) and fnode.has_method("get_active_fx_count"):
			active_fx_total += int(fnode.call("get_active_fx_count"))

	return {
		"schema": "vsplaytest/1",
		"map_name": _current_map_name,
		"sim_time_s": _safe_num(_sim_time_s, 0.0),
		"unit_count": _units.size(),
		"selected_ids": sel_ids_arr,
		"crater_count": crater_cnt,
		"vram_bytes": vram_bytes,
		"active_lights": _transient_lights.size(),
		"active_fx_total": active_fx_total,
		"camera": {
			"center_vs": _vec2_arr(cam_center),
			"yaw_deg": cam_yaw,
			"pitch_deg": cam_pitch,
			"pixel_scale": cam_ps,
			"kick_offset_px": _vec2_arr(cam_kick),
		},
		"flags": {
			"fow": _fow_enabled,
			"xray": _xray_enabled,
			"water": _enhanced_water,
			"foliage": _foliage_wind_enabled,
			"rotor": _rotor_demo != null,
			"beacon_jet": _beacon_jet_enabled,
		},
		"units": unit_entries,
	}


func apply_test_state(requested: Dictionary) -> Dictionary:
	var ok: bool = true
	var applied: Array = []
	var warnings: Array = []
	var degraded_vfx: bool = false
	var bounds: Vector2 = _get_terrain_bounds()

	if requested.has("map_name"):
		var req_map: String = str(requested["map_name"]).strip_edges()
		if not MAP_NAMES.has(req_map):
			ok = false
			warnings.append("unknown map_name: %s" % req_map)
		elif load_map(req_map):
			applied.append("map_name:%s" % req_map)
		else:
			ok = false
			warnings.append("load_map failed: %s" % req_map)

	if requested.has("flags") and requested["flags"] is Dictionary:
		var fl: Dictionary = requested["flags"] as Dictionary
		if fl.has("fow"):
			set_fow_enabled(bool(fl["fow"]))
			applied.append("flags.fow")
		if fl.has("xray"):
			set_xray_enabled(bool(fl["xray"]))
			applied.append("flags.xray")
		if fl.has("water"):
			set_enhanced_water(bool(fl["water"]))
			applied.append("flags.water")
		if fl.has("foliage"):
			set_foliage_wind_enabled(bool(fl["foliage"]))
			applied.append("flags.foliage")
		if fl.has("rotor"):
			set_rotor_demo_enabled(bool(fl["rotor"]))
			applied.append("flags.rotor")
		if fl.has("beacon_jet"):
			set_beacon_jet_demo_enabled(bool(fl["beacon_jet"]))
			applied.append("flags.beacon_jet")

	if requested.has("units"):
		var u_req: Variant = requested["units"]
		var overrides: Array = []
		if u_req is Dictionary:
			var ud: Dictionary = u_req as Dictionary
			for uid_k in ud.keys():
				var entry_v: Variant = ud[uid_k]
				if entry_v is Dictionary:
					var copy_d: Dictionary = (entry_v as Dictionary).duplicate()
					copy_d["id"] = str(uid_k)
					overrides.append(copy_d)
		elif u_req is Array:
			for item in (u_req as Array):
				if item is Dictionary:
					overrides.append(item)
		var units_dirty: bool = false
		for ov_v in overrides:
			var ov: Dictionary = ov_v as Dictionary
			var uid: String = str(ov.get("id", "")).strip_edges()
			var idx: int = _find_unit_index(uid)
			if idx < 0:
				ok = false
				warnings.append("unknown unit id: %s" % uid)
				continue
			var u: Dictionary = _units[idx]
			if ov.has("pos_xy"):
				var pv: Dictionary = _try_as_vec2(ov["pos_xy"])
				if not bool(pv["ok"]):
					ok = false
					warnings.append("invalid pos_xy for %s" % uid)
				else:
					var raw_xy: Vector2 = pv["vec"] as Vector2
					var clamped_xy := Vector2(
						clampf(raw_xy.x, -bounds.x + 16.0, bounds.x - 16.0),
						clampf(raw_xy.y, -bounds.y + 16.0, bounds.y - 16.0)
					)
					u["world_xy"] = clamped_xy
					u["has_target"] = false
					u["move_target"] = clamped_xy
					u["prev_speed"] = 0.0
					if bool(u.get("amphibious", false)) and _is_cell_flooded(clamped_xy):
						u["world_z"] = _get_water_level_z() + float(u.get("buoyancy_heave_z", 0.0))
					else:
						u["world_z"] = _sample_ground_z(clamped_xy)
					units_dirty = true
					applied.append("units.%s.pos_xy" % uid)
			if ov.has("heading_deg"):
				var hv: Dictionary = _try_as_finite_num(ov["heading_deg"])
				if not bool(hv["ok"]):
					ok = false
					warnings.append("invalid heading_deg for %s" % uid)
				else:
					var hd: float = fposmod(float(hv["num"]), 360.0)
					u["heading_deg"] = hd
					u["aim_world_yaw_rad"] = deg_to_rad(hd)
					var unode: Node2D = u.get("node", null) as Node2D
					var root_pid: String = str(u.get("root_part_id", ""))
					if unode != null and is_instance_valid(unode) and not root_pid.is_empty() and unode.has_method("set_part_angle_deg"):
						unode.call("set_part_angle_deg", root_pid, hd)
					units_dirty = true
					applied.append("units.%s.heading_deg" % uid)
		if units_dirty:
			_reveal_all_friendly_fow(true)
			_rebuild_tactical_rings()
			_sync_scene()

	if requested.has("select_ids") and requested["select_ids"] is Array:
		_selected_ids.clear()
		for sid_v in (requested["select_ids"] as Array):
			var sid: String = str(sid_v).strip_edges()
			if not select_unit_by_id(sid, true):
				warnings.append("unknown select_id: %s" % sid)
		applied.append("select_ids")

	if requested.has("move_order"):
		var mo: Variant = requested["move_order"]
		var mo_target: Variant = null
		if mo is Dictionary:
			var mod: Dictionary = mo as Dictionary
			if mod.has("select_ids") and mod["select_ids"] is Array:
				_selected_ids.clear()
				for sid_v in (mod["select_ids"] as Array):
					select_unit_by_id(str(sid_v).strip_edges(), true)
			mo_target = mod.get("target_xy", null)
		else:
			mo_target = mo
		var mv: Dictionary = _try_as_vec2(mo_target)
		if not bool(mv["ok"]):
			ok = false
			warnings.append("invalid move_order target_xy")
		else:
			var moved_cnt: int = issue_move_order(mv["vec"] as Vector2)
			if moved_cnt <= 0:
				ok = false
				warnings.append("move_order affected 0 units")
			else:
				applied.append("move_order")

	if requested.has("fire_at"):
		var fa: Variant = requested["fire_at"]
		var fa_target: Variant = (fa as Dictionary).get("target_xy", null) if (fa is Dictionary) else fa
		var fv: Dictionary = _try_as_vec2(fa_target)
		if not bool(fv["ok"]):
			ok = false
			warnings.append("invalid fire_at target")
		else:
			var f_res: Dictionary = fire_artillery_at(fv["vec"] as Vector2)
			if not bool(f_res.get("ok", false)):
				ok = false
				warnings.append("fire_artillery_at failed")
			else:
				applied.append("fire_at")

	if requested.has("play_vfx"):
		var pv_req: Variant = requested["play_vfx"]
		var preset_or_spec: Variant = null
		var vfx_uid: String = ""
		var has_wxy: bool = false
		var wxy_vec := Vector2.ZERO
		if pv_req is String:
			preset_or_spec = str(pv_req)
		elif pv_req is Dictionary:
			var pvd: Dictionary = pv_req as Dictionary
			preset_or_spec = pvd.get("preset_or_spec", pvd.get("preset", pvd.get("spec", "")))
			vfx_uid = str(pvd.get("unit_id", "")).strip_edges()
			if pvd.has("world_xy") and pvd["world_xy"] != null:
				var wv: Dictionary = _try_as_vec2(pvd["world_xy"])
				if not bool(wv["ok"]):
					ok = false
					warnings.append("invalid play_vfx.world_xy")
				else:
					has_wxy = true
					wxy_vec = wv["vec"] as Vector2
		else:
			ok = false
			warnings.append("invalid play_vfx payload")
		var target_u: Dictionary = {}
		if not vfx_uid.is_empty():
			var vidx: int = _find_unit_index(vfx_uid)
			if vidx >= 0:
				target_u = _units[vidx]
			else:
				ok = false
				warnings.append("unknown play_vfx.unit_id: %s" % vfx_uid)
		else:
			target_u = _get_primary_shooter()
		if ok and not target_u.is_empty() and preset_or_spec != null:
			var vnode: Node2D = target_u.get("node", null) as Node2D
			if vnode == null or not is_instance_valid(vnode) or not vnode.has_method("play_vfx_tree"):
				ok = false
				warnings.append("unit lacks play_vfx_tree")
			else:
				var aim_r: float = float(target_u.get("aim_world_yaw_rad", deg_to_rad(float(target_u.get("heading_deg", 0.0)))))
				var light_cb := Callable(self, "_append_vfx_light")
				var ov_v3: Variant = null
				if has_wxy:
					ov_v3 = Vector3(wxy_vec.x, wxy_vec.y, _sample_ground_z(wxy_vec))
				var vres: Dictionary = vnode.call("play_vfx_tree", preset_or_spec, Vector2.ZERO, _terrain, _camera_rig, aim_r, light_cb, ov_v3, true) as Dictionary
				if not bool(vres.get("ok", false)):
					ok = false
					warnings.append("play_vfx_tree failed: %s" % str(vres.get("errors", vres.get("error", "invalid"))))
				else:
					applied.append("play_vfx")
					if vres.has("instance_id"):
						applied.append("vfx_instance_id:%d" % int(vres["instance_id"]))
					var rep_v: Variant = vres.get("report", {})
					if rep_v is Dictionary and bool((rep_v as Dictionary).get("degraded", false)):
						degraded_vfx = true
						warnings.append("vfx degraded")

	if requested.has("stop_vfx"):
		var sv_req: Variant = requested["stop_vfx"]
		var sv_active: bool = (sv_req != null) and not (sv_req is bool and not bool(sv_req)) and not (sv_req is String and str(sv_req).strip_edges().is_empty())
		if sv_active:
			var stop_uid: String = ""
			var stop_inst_id: int = -1
			var stop_fade_s: float = -1.0
			var stop_valid: bool = true
			if sv_req is bool:
				pass
			elif sv_req is String:
				stop_uid = str(sv_req).strip_edges()
			elif sv_req is Dictionary:
				var svd: Dictionary = sv_req as Dictionary
				if svd.has("unit_id") and svd["unit_id"] != null:
					stop_uid = str(svd["unit_id"]).strip_edges()
				if svd.has("instance_id") and svd["instance_id"] != null:
					var iv: Dictionary = _try_as_finite_num(svd["instance_id"])
					if not bool(iv["ok"]):
						stop_valid = false
						ok = false
						warnings.append("invalid stop_vfx.instance_id")
					else:
						stop_inst_id = int(roundf(float(iv["num"])))
				if svd.has("fade_out_s") and svd["fade_out_s"] != null:
					var fv_s: Dictionary = _try_as_finite_num(svd["fade_out_s"])
					if not bool(fv_s["ok"]):
						stop_valid = false
						ok = false
						warnings.append("invalid stop_vfx.fade_out_s")
					else:
						stop_fade_s = float(fv_s["num"])
			else:
				stop_valid = false
				ok = false
				warnings.append("invalid stop_vfx payload")
			if stop_valid:
				var stopped_total: int = 0
				if not stop_uid.is_empty():
					var sidx: int = _find_unit_index(stop_uid)
					if sidx >= 0:
						var snode_v: Node2D = _units[sidx].get("node", null) as Node2D
						if snode_v != null and is_instance_valid(snode_v) and snode_v.has_method("stop_vfx_tree"):
							stopped_total += int(snode_v.call("stop_vfx_tree", stop_inst_id, stop_fade_s))
						applied.append("stop_vfx_count:%d" % stopped_total)
					else:
						ok = false
						warnings.append("unknown stop_vfx.unit_id: %s" % stop_uid)
				else:
					for u in _units:
						var unode_s: Node2D = u.get("node", null) as Node2D
						if unode_s != null and is_instance_valid(unode_s) and unode_s.has_method("stop_vfx_tree"):
							stopped_total += int(unode_s.call("stop_vfx_tree", stop_inst_id, stop_fade_s))
					if _rotor_demo is Dictionary:
						var rnode_s: Node2D = (_rotor_demo as Dictionary).get("node", null) as Node2D
						if rnode_s != null and is_instance_valid(rnode_s) and rnode_s.has_method("stop_vfx_tree"):
							stopped_total += int(rnode_s.call("stop_vfx_tree", stop_inst_id, stop_fade_s))
					if _fixed_wing_craft is Dictionary:
						var fnode_s: Node2D = (_fixed_wing_craft as Dictionary).get("node", null) as Node2D
						if fnode_s != null and is_instance_valid(fnode_s) and fnode_s.has_method("stop_vfx_tree"):
							stopped_total += int(fnode_s.call("stop_vfx_tree", stop_inst_id, stop_fade_s))
					applied.append("stop_vfx_count:%d" % stopped_total)

	var steps_n: int = 0
	if requested.has("steps"):
		var sv: Dictionary = _try_as_finite_num(requested["steps"])
		if bool(sv["ok"]):
			steps_n = clampi(int(roundf(float(sv["num"]))), 0, 1000)
		else:
			ok = false
			warnings.append("invalid steps")
	var step_dt_s: float = 1.0 / 60.0
	if requested.has("step_dt"):
		var dtv: Dictionary = _try_as_finite_num(requested["step_dt"])
		if bool(dtv["ok"]):
			step_dt_s = clampf(float(dtv["num"]), 0.0, 0.25)
		else:
			ok = false
			warnings.append("invalid step_dt")
	if steps_n > 0:
		for _si in range(steps_n):
			step_simulation(step_dt_s, true)
		applied.append("steps:%d" % steps_n)

	return {
		"ok": ok,
		"applied": applied,
		"warnings": warnings,
		"degraded_vfx": degraded_vfx,
		"state": get_test_state(),
	}


static func _resolve_state_path(state: Dictionary, path: String) -> Dictionary:
	var clean_p: String = path.strip_edges()
	if clean_p.is_empty():
		return {"found": false, "value": null}
	var tokens: PackedStringArray = clean_p.split(".", false)
	if tokens.is_empty():
		return {"found": false, "value": null}
	var cur: Variant = state
	for tok in tokens:
		var t: String = str(tok)
		if cur is Dictionary:
			var d: Dictionary = cur as Dictionary
			if not d.has(t):
				return {"found": false, "value": null}
			cur = d[t]
		elif cur is Array:
			var arr: Array = cur as Array
			if t.is_valid_int():
				var idx: int = int(t)
				if idx < 0 or idx >= arr.size():
					return {"found": false, "value": null}
				cur = arr[idx]
			else:
				var matched: bool = false
				for elem in arr:
					if elem is Dictionary and str((elem as Dictionary).get("id", "")) == t:
						cur = elem
						matched = true
						break
				if not matched:
					return {"found": false, "value": null}
		else:
			return {"found": false, "value": null}
	return {"found": true, "value": cur}


static func _primitives_equal(actual: Variant, expected: Variant, tol: float) -> bool:
	if actual == null or expected == null:
		return actual == null and expected == null
	if actual is bool or expected is bool:
		return (actual is bool) and (expected is bool) and bool(actual) == bool(expected)
	if actual is String or expected is String:
		return (actual is String) and (expected is String) and str(actual) == str(expected)
	var na: Dictionary = _try_as_finite_num(actual)
	var ne: Dictionary = _try_as_finite_num(expected)
	if bool(na["ok"]) and bool(ne["ok"]):
		return absf(float(na["num"]) - float(ne["num"])) <= tol
	return false


func run_playtest_scenario(scenario: Dictionary) -> Dictionary:
	var setup_req: Dictionary = (scenario.get("setup", {}) as Dictionary) if scenario.get("setup") is Dictionary else {}
	var setup_res: Dictionary = apply_test_state(setup_req)
	var initial: Dictionary = get_test_state()

	var actions_req: Dictionary = (scenario.get("actions", {}) as Dictionary) if scenario.get("actions") is Dictionary else {}
	var actions_res: Dictionary = apply_test_state(actions_req)
	var final_state: Dictionary = get_test_state()

	var degraded_vfx: bool = bool(setup_res.get("degraded_vfx", false)) or bool(actions_res.get("degraded_vfx", false))
	var warnings_all: Array = []
	for w in (setup_res.get("warnings", []) as Array):
		warnings_all.append(str(w))
	for w2 in (actions_res.get("warnings", []) as Array):
		warnings_all.append(str(w2))

	var checks: Array = []
	var deltas: Dictionary = {}
	var assertions_v: Variant = scenario.get("assertions", [])
	if assertions_v is Array:
		for av in (assertions_v as Array):
			if not (av is Dictionary):
				checks.append({"path": "", "op": "", "passed": false, "reason": "invalid_assertion", "expected": null, "actual": null})
				continue
			var ad: Dictionary = av as Dictionary
			var path_s: String = str(ad.get("path", "")).strip_edges()
			var op_s: String = str(ad.get("op", "")).strip_edges()
			var exp_v: Variant = ad.get("value", null)
			var tol: float = maxf(0.0, _safe_num(ad.get("tol", 1e-4), 1e-4))
			var fin_r: Dictionary = _resolve_state_path(final_state, path_s)
			var ini_r: Dictionary = _resolve_state_path(initial, path_s)
			var passed: bool = false
			var reason_s: String = "ok"
			var actual_out: Variant = fin_r.get("value", null)

			if op_s == "eq":
				if not bool(fin_r["found"]):
					passed = false
					reason_s = "missing_path"
				else:
					passed = _primitives_equal(actual_out, exp_v, tol)
					reason_s = "ok" if passed else "mismatch"
			elif op_s == "gt" or op_s == "gte" or op_s == "lt" or op_s == "lte":
				if not bool(fin_r["found"]):
					passed = false
					reason_s = "missing_path"
				else:
					var fn_r: Dictionary = _try_as_finite_num(actual_out)
					var en_r: Dictionary = _try_as_finite_num(exp_v)
					if not bool(fn_r["ok"]) or not bool(en_r["ok"]):
						passed = false
						reason_s = "missing_path"
					else:
						var fv: float = float(fn_r["num"])
						var ev: float = float(en_r["num"])
						if op_s == "gt":
							passed = fv > ev
						elif op_s == "gte":
							passed = fv >= ev - tol
						elif op_s == "lt":
							passed = fv < ev
						else:
							passed = fv <= ev + tol
						reason_s = "ok" if passed else "mismatch"
			elif op_s == "delta_eq" or op_s == "delta_gte" or op_s == "delta_lte":
				if not bool(ini_r["found"]) or not bool(fin_r["found"]):
					passed = false
					reason_s = "missing_path"
				else:
					var in_r: Dictionary = _try_as_finite_num(ini_r["value"])
					var fn_r2: Dictionary = _try_as_finite_num(fin_r["value"])
					var en_r2: Dictionary = _try_as_finite_num(exp_v)
					if not bool(in_r["ok"]) or not bool(fn_r2["ok"]) or not bool(en_r2["ok"]):
						passed = false
						reason_s = "missing_path"
					else:
						var dv: float = float(fn_r2["num"]) - float(in_r["num"])
						var ev2: float = float(en_r2["num"])
						deltas[path_s] = _safe_num(dv, 0.0)
						actual_out = _safe_num(dv, 0.0)
						if op_s == "delta_eq":
							passed = absf(dv - ev2) <= tol
						elif op_s == "delta_gte":
							passed = dv >= ev2 - tol
						else:
							passed = dv <= ev2 + tol
						reason_s = "ok" if passed else "mismatch"
			elif op_s == "delta_dist_gte" or op_s == "delta_dist_lte":
				if not bool(ini_r["found"]) or not bool(fin_r["found"]):
					passed = false
					reason_s = "missing_path"
				else:
					var iv_r: Dictionary = _try_as_vec2(ini_r["value"])
					var fv_r: Dictionary = _try_as_vec2(fin_r["value"])
					var ev_r: Dictionary = _try_as_finite_num(exp_v)
					if not bool(iv_r["ok"]) or not bool(fv_r["ok"]) or not bool(ev_r["ok"]):
						passed = false
						reason_s = "missing_path"
					else:
						var dist_v: float = (fv_r["vec"] as Vector2).distance_to(iv_r["vec"] as Vector2)
						var ev3: float = float(ev_r["num"])
						deltas[path_s] = _safe_num(dist_v, 0.0)
						actual_out = _safe_num(dist_v, 0.0)
						if op_s == "delta_dist_gte":
							passed = dist_v >= ev3 - tol
						else:
							passed = dist_v <= ev3 + tol
						reason_s = "ok" if passed else "mismatch"
			else:
				passed = false
				reason_s = "unknown_op"

			checks.append({
				"path": path_s,
				"op": op_s,
				"passed": passed,
				"reason": reason_s,
				"expected": _sanitize_json_value(exp_v),
				"actual": _sanitize_json_value(actual_out),
			})

	var any_failed: bool = (not bool(setup_res.get("ok", false))) or (not bool(actions_res.get("ok", false)))
	for chk in checks:
		if not bool((chk as Dictionary).get("passed", false)):
			any_failed = true
			break

	var visual_review: bool = bool(scenario.get("visual_review_required", false))
	var verdict: String = "pass"
	if any_failed:
		verdict = "fail"
	elif visual_review or degraded_vfx:
		verdict = "needs_review"

	return {
		"schema": "vsplaytest/1",
		"verdict": verdict,
		"degraded_vfx": degraded_vfx,
		"setup_ok": bool(setup_res.get("ok", false)),
		"actions_ok": bool(actions_res.get("ok", false)),
		"warnings": warnings_all,
		"checks": checks,
		"deltas": deltas,
		"initial": initial,
		"final": final_state,
	}
