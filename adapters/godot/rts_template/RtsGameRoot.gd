@tool
extends Control

## VoxelStack Studio v1.4.2 — Cloneable Production RTS Starter Root (`RtsGameRoot.gd`)
##
## Path-agnostic ground truth: automatically resolves SDK from `res://addons/voxel_path_b/` (installed
## game projects via `cli.py install-sdk --with-template`) OR `res://voxel_path_b/` (studio repo),
## wiring VoxelViewportRig, Multi-Biome Splatmap + Road + River, RG8 Fog of War, 128-bit BUILD_GRID +
## Blueprint hologram, pixel-accurate click picking, box-select, decals, and Texel-Snapped HUD + Minimap!

const _RtsUnitSim := preload("RtsUnitSim.gd")
const _RtsHud := preload("RtsHud.gd")

var rig: Control = null
var terrain: MeshInstance3D = null
var env: Node = null
var fow: RefCounted = null
var sim: RefCounted = null
var hud: Control = null

var _sdk_dir: String = ""
var _assets_dir: String = ""
var _cam_center := Vector3(0.0, 12.0, 0.0)
var _cam_yaw: float = deg_to_rad(12.0)
var _cam_zoom: float = 1.0
var _build_mode: bool = false
var _cursor_world_vs := Vector3(18.0, -4.0, 2.0)
var _dragging_box: bool = false
var _drag_start := Vector2.ZERO
var _panning: bool = false
var _last_entities: Array[Dictionary] = []

var lighting: Dictionary = {
	"sun_az_deg": 315.0, "sun_el_deg": 52.0,
	"sun_color": Vector3(1.0, 0.96, 0.88),
	"ambient_color": Vector3(0.32, 0.36, 0.44),
	"shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.36,
}


static func _resolve_sdk_dir() -> String:
	for cand in ["res://addons/voxel_path_b", "res://voxel_path_b"]:
		if ResourceLoader.exists(cand.path_join("VoxelViewportRig.gd")) or FileAccess.file_exists(cand.path_join("VoxelViewportRig.gd")):
			return cand
	return "res://addons/voxel_path_b"


static func _resolve_assets_dir() -> String:
	for cand in ["res://assets", "res://vertical_slice/assets"]:
		if FileAccess.file_exists(cand.path_join("grizzly_v2.vsvox")):
			return cand
	return "res://assets"


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sdk_dir = _resolve_sdk_dir()
	_assets_dir = _resolve_assets_dir()

	var RigCls: GDScript = load(_sdk_dir.path_join("VoxelViewportRig.gd"))
	var TerrCls: GDScript = load(_sdk_dir.path_join("HeightMapTerrain.gd"))

	rig = RigCls.new()
	add_child(rig)
	rig.ensure_initialized()

	terrain = TerrCls.new()
	terrain.build_demo_terrain()
	for i in range(terrain.heights.size()):
		terrain.heights[i] += 2.5
	terrain.carve_river_channel(-64.0, 34.0, 8.5, 10.0, 0.0)
	terrain.set_biome_preset("temperate")
	terrain.paint_biome_circle(Vector2(-110.0, 72.0), 75.0, 1, 0.85)
	terrain.paint_road_polyline(PackedVector2Array([Vector2(-180.0, 12.0), Vector2(-40.0, 18.0), Vector2(96.0, 32.0), Vector2(220.0, 20.0)]), 12.0, 1.0)
	rig.attach_terrain(terrain)

	env = rig.enable_environment({"water_level_z": 0.0, "water_reflections": true, "grass": true, "grass_density": 0.65, "particles": true})
	fow = rig.enable_fog_of_war({"world_half_w": terrain.world_half_w, "world_half_d": terrain.world_half_d})

	for pair in [
		["trooper", "trooper.vsvox"],
		["mech_walker", "mech_walker.vsvox"],
		["grizzly", "grizzly_v2.vsvox"],
		["gunship", "gunship.vsvox"],
		["power_factory", "power_factory_128.vsvox"],
	]:
		var full_p: String = _assets_dir.path_join(pair[1])
		if FileAccess.file_exists(full_p):
			rig.batch.register_vsvox_asset(pair[0], full_p)

	rig.batch.prewarm_clip("trooper", "walk", 42.8, 8)
	rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)

	sim = _RtsUnitSim.new()
	sim.init_sim(_sdk_dir, terrain)

	hud = _RtsHud.new()
	add_child(hud)
	hud.setup_hud(rig, terrain)
	hud.minimap_clicked_vs.connect(func(xy: Vector2) -> void:
		_cam_center = Vector3(xy.x, xy.y, 0.0)
		rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
	)
	hud.build_mode_toggled.connect(func(on: bool) -> void:
		_build_mode = on
		if not on:
			rig.clear_build_grid()
	)


func _physics_process(delta: float) -> void:
	if sim != null:
		sim.step(delta, terrain, env, fow)


func _process(delta: float) -> void:
	if rig == null or sim == null:
		return
	_last_entities = sim.build_batch_entities()
	if _build_mode:
		var grid_o := Vector2(floor(_cursor_world_vs.x / 16.0) * 16.0 - 48.0, floor(_cursor_world_vs.y / 16.0) * 16.0 - 48.0)
		var mask_bits := PackedInt32Array([0, 0, 0, 0])
		var all_ok: bool = true
		for gy in range(6):
			for gx in range(6):
				var cx: float = grid_o.x + (float(gx) + 0.5) * 16.0
				var cy: float = grid_o.y + (float(gy) + 0.5) * 16.0
				var pinfo: Dictionary = terrain.get_passability_info(cx, cy, false, 24.0)
				if bool(pinfo["passable"]):
					var bi: int = gy * 6 + gx
					mask_bits[bi >> 5] |= (1 << (bi & 31))
				else:
					all_ok = false
		rig.set_build_grid(grid_o, 6, 6, 16.0, mask_bits)
		var bp_xy: Vector2 = grid_o + Vector2(48.0, 48.0)
		_last_entities.append({
			"id": "__blueprint_preview", "asset_id": "power_factory",
			"pos_vs": Vector3(bp_xy.x, bp_xy.y, terrain.sample_height(bp_xy.x, bp_xy.y)),
			"quat_vs": Quaternion.IDENTITY, "scale": 0.65, "blueprint_mode": "valid" if all_ok else "invalid",
		})
	rig.set_ground_decals(sim.build_ground_decals())
	rig.render_frame(_last_entities, lighting, minf(delta, 0.05))

	var hud_items: Array[Dictionary] = []
	for i in range(sim.units.size()):
		var u: Dictionary = sim.units[i]
		if str(u.get("team", "")) == "enemy" and fow != null:
			var pv: Vector3 = u["pos_vs"]
			if not bool(fow.call("is_visible", pv.x, pv.y)):
				continue
		if i < _last_entities.size():
			hud_items.append({"ent": _last_entities[i], "hp_frac": float(u["hp"]) / maxf(1.0, float(u["max_hp"]))})
	hud.update_hud_units(hud_items)


func _unhandled_input(event: InputEvent) -> void:
	if rig == null or sim == null:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_B:
		_build_mode = not _build_mode
		if not _build_mode:
			rig.clear_build_grid()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_cam_zoom = clampf(_cam_zoom * 1.12, 0.25, 2.5)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_cam_zoom = clampf(_cam_zoom / 1.12, 0.25, 2.5)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = event.pressed
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_dragging_box = true
				_drag_start = event.position
			else:
				_dragging_box = false
				hud.show_box_select = false
				var drag_dist: float = _drag_start.distance_to(event.position)
				if drag_dist < 6.0:
					# Click-only 1:1 pixel-accurate EntityID pick!
					var hit: Dictionary = rig.pick_entity_pixel_accurate(event.position, _last_entities)
					var hit_id: String = str(hit.get("id", ""))
					for u in sim.units:
						u["selected"] = (str(u["id"]) == hit_id) and str(u.get("team", "")) == "friendly"
				else:
					var hits: Array[Dictionary] = rig.query_entities_in_rect(Rect2(_drag_start, event.position - _drag_start), _last_entities)
					var sel_ids: Dictionary = {}
					for h in hits:
						sel_ids[str(h.get("id", ""))] = true
					for u in sim.units:
						u["selected"] = sel_ids.has(str(u["id"])) and str(u.get("team", "")) == "friendly"
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			var g_hit: Vector3 = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))
			sim.command_move_selected(Vector2(g_hit.x, g_hit.y))
	elif event is InputEventMouseMotion:
		if _panning:
			var pan: Vector2 = rig.screen_delta_to_world_pan(event.relative)
			_cam_center -= Vector3(pan.x, pan.y, 0.0)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif _dragging_box:
			hud.show_box_select = true
			hud.box_select_rect = Rect2(_drag_start, event.position - _drag_start)
		if _build_mode:
			_cursor_world_vs = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))


func _exit_tree() -> void:
	if env != null and is_instance_valid(env) and env.has_method("cleanup"):
		env.call("cleanup")
	if terrain != null and is_instance_valid(terrain) and terrain.has_method("cleanup_gpu"):
		terrain.call("cleanup_gpu")
	if rig != null and is_instance_valid(rig) and rig.batch != null and rig.batch.rd_baker != null:
		rig.batch.rd_baker.cleanup()
