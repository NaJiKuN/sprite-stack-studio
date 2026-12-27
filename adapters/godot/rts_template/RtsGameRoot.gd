@tool
extends Control

## VoxelStack Studio v1.5.2 — Canonical Production RTS Starter Root (`RtsGameRoot.gd`)
##
## - Loads `maps/skirmish_valley.vsmap.json` FIRST -> passes `water_level_z = terrain.water_level_q10 / 1024.0`
##   to `enable_environment()` BEFORE `attach_terrain()` (zero water-level clobber!).
## - Quantizes ALL player click/build inputs to integers BEFORE entering `RtsUnitSim.gd` (`step_fixed_units`).
## - Consumes frozen fire snapshots (`@socket` one-way), carve events (`register_cover_on_rest: false`),
##   FOW-gated env emitters/particles/blast lights, and visible-only HUD bars strictly inside `_process()`.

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
var _map_path: String = ""
var _cam_center := Vector3(0.0, 12.0, 0.0)
var _cam_yaw: float = deg_to_rad(12.0)
var _cam_zoom: float = 1.0
var _build_mode: bool = false
var _cursor_world_vs := Vector3(32.0, -48.0, 2.0)
var _dragging_box: bool = false
var _drag_start := Vector2.ZERO
var _panning: bool = false
var _last_entities: Array[Dictionary] = []
var _transient_lights: Array[Dictionary] = []

var lighting: Dictionary = {
	"sun_az_deg": 315.0, "sun_el_deg": 56.5,
	"sun_color": Vector3(1.0, 0.96, 0.88),
	"ambient_color": Vector3(0.32, 0.36, 0.44),
	"shadow_strength": 0.56, "shading_bands": 5, "hue_shift_strength": 0.36,
	"valley_mist_strength": 0.26, "valley_mist_color": Vector3(0.58, 0.68, 0.78), "valley_mist_max_z": 18.0,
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


static func _resolve_map_path() -> String:
	var base: String = "res://rts_template/maps/skirmish_valley.vsmap.json"
	if FileAccess.file_exists(base):
		return base
	return ""


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sdk_dir = _resolve_sdk_dir()
	_assets_dir = _resolve_assets_dir()
	_map_path = _resolve_map_path()

	var RigCls: GDScript = load(_sdk_dir.path_join("VoxelViewportRig.gd"))
	var TerrCls: GDScript = load(_sdk_dir.path_join("HeightMapTerrain.gd"))

	rig = RigCls.new()
	add_child(rig)
	rig.ensure_initialized()
	lighting["model_scale_mul"] = 1.0 # Locked 1.0 for exact @socket parity!

	terrain = TerrCls.new()
	var map_meta: Dictionary = {}
	if not _map_path.is_empty():
		var load_res: Dictionary = terrain.load_map(_map_path)
		if bool(load_res.get("ok", false)):
			map_meta = load_res.get("map", {})
			var ml = map_meta.get("lighting", {})
			if ml is Dictionary:
				if ml.has("sun_az_deg"): lighting["sun_az_deg"] = float(ml["sun_az_deg"])
				if ml.has("sun_el_deg"): lighting["sun_el_deg"] = float(ml["sun_el_deg"])
				if ml.has("valley_mist_strength"): lighting["valley_mist_strength"] = float(ml["valley_mist_strength"])
				if ml.has("valley_mist_max_z"): lighting["valley_mist_max_z"] = float(ml["valley_mist_max_z"])
				if ml.has("valley_mist_color") and ml["valley_mist_color"] is Array:
					var vc: Array = ml["valley_mist_color"]
					lighting["valley_mist_color"] = Vector3(float(vc[0]), float(vc[1]), float(vc[2]))

	# CRITICAL: Derive water_level_z from authoritative terrain.water_level_q10 BEFORE attach_terrain!
	var wz_auth: float = float(terrain.water_level_q10) / 1024.0
	env = rig.enable_environment({"water_level_z": wz_auth, "water_reflections": true, "grass": true, "grass_density": 0.65, "particles": true})
	rig.attach_terrain(terrain)
	fow = rig.enable_fog_of_war({"world_half_w": terrain.world_half_w, "world_half_d": terrain.world_half_d, "grid_size": 128})
	if rig.has_method("enable_vfx"):
		rig.enable_vfx()

	for pair in [
		["trooper", "trooper.vsvox"],
		["mech_walker", "mech_walker.vsvox"],
		["grizzly", "grizzly_v2.vsvox"],
		["gunship", "gunship.vsvox"],
		["power_factory", "power_factory_128.vsvox"],
		["bridge_arch", "bridge_arch.vsvox"],
		["pine_tree", "pine_tree.vsvox"],
		["hover_skiff", "hover_skiff.vsvox"],
	]:
		var full_p: String = _assets_dir.path_join(pair[1])
		if FileAccess.file_exists(full_p):
			rig.batch.register_vsvox_asset(pair[0], full_p)

	rig.batch.prewarm_clip("trooper", "walk", 42.8, 8)
	rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)

	sim = _RtsUnitSim.new()
	sim.init_sim(_sdk_dir, terrain, map_meta)
	if fow != null:
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(1.0)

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


func _restart_match() -> void:
	if terrain != null and not _map_path.is_empty():
		var lr: Dictionary = terrain.load_map(_map_path)
		if sim != null:
			sim.init_sim(_sdk_dir, terrain, lr.get("map", {}))
		if hud != null:
			hud.refresh_minimap()
	_transient_lights.clear()
	if rig != null:
		rig.clear_build_grid()
	_build_mode = false


func _physics_process(delta: float) -> void:
	if sim == null:
		return
	var dt_units: int = clampi(int(round(delta * float(_RtsUnitSim.LCM_UNITS_PER_SEC))), 1, 720)
	sim.step_fixed_units(dt_units)
	if fow != null:
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(minf(delta, 0.05))


func _clamp_light_radius_to_fow(pos_vs: Vector3, max_r: float) -> float:
	if fow == null:
		return max_r
	var cap_r: float = max_r
	const DIRS8 := [Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1), Vector2(0.7071, 0.7071), Vector2(-0.7071, 0.7071), Vector2(0.7071, -0.7071), Vector2(-0.7071, -0.7071)]
	for d8 in DIRS8:
		for k in range(1, 5):
			var dk: float = float(k) * 8.0
			if dk >= cap_r:
				break
			if not bool(fow.call("is_visible", pos_vs.x + d8.x * dk, pos_vs.y + d8.y * dk)):
				cap_r = minf(cap_r, maxf(6.0, dk - 2.0))
				break
	return cap_r


func _process(delta: float) -> void:
	if rig == null or sim == null:
		return
	var inv_q10: float = 1.0 / 1024.0
	_last_entities = sim.build_batch_entities()

	# Push FOW-tagged continuous tread/downdraft emitters strictly on render thread
	if env != null:
		for u in sim.units:
			if not bool(u["alive"]) or bool(u["is_static_building"]):
				continue
			var team_s: String = str(u["team"])
			if int(u["faction"]) != 0 and not sim.is_world_visible_q10(0, int(u["x_q10"]), int(u["y_q10"])):
				continue
			var p3 := Vector3(float(int(u["x_q10"])) * inv_q10, float(int(u["y_q10"])) * inv_q10, float(int(u["z_q10"])) * inv_q10)
			if str(u["asset_id"]) == "gunship":
				env.call("push_emitter", {
					"id": str(u["id"]) + "_dw", "pos_vs": Vector3(p3.x, p3.y, 0.0),
					"radius": 36.0, "dir_xy": Vector2.ZERO, "strength": 1.0, "type": 2, "fow_team": team_s,
				})
			elif str(u["asset_id"]) == "grizzly" and (int(u["vx_q10"]) != 0 or int(u["vy_q10"]) != 0) and int(u["layer_id"]) == 0:
				env.call("push_emitter", {
					"id": str(u["id"]) + "_tr", "pos_vs": p3,
					"radius": 9.0, "dir_xy": Vector2(float(int(u["vx_q10"])), float(int(u["vy_q10"]))).normalized(),
					"strength": 1.0, "type": 0, "fow_team": team_s,
				})

	# Drain one-way VFX, carve, and env queues strictly inside _process()!
	var vfx_dir = rig.get_vfx_director() if rig.has_method("get_vfx_director") else null
	for ev in sim.drain_pending_vfx_events():
		var kind: String = str(ev.get("kind", ""))
		if kind == "fire" and vfx_dir != null:
			var snap: Dictionary = ev["shooter_snapshot"]
			var aid_s: String = str(snap.get("asset_id", ""))
			var sock: Dictionary = rig.batch.get_socket_world_vs(aid_s, snap, str(ev.get("socket_id", "muzzle_0")))
			var start_vs: Vector3 = sock.get("world_pos_vs", snap.get("pos_vs", Vector3.ZERO))
			var end_vs := Vector3(float(int(ev["end_x_q10"])) * inv_q10, float(int(ev["end_y_q10"])) * inv_q10, float(int(ev["end_z_q10"])) * inv_q10)
			vfx_dir.call("spawn_muzzle_flash", start_vs, Color(1.0, 0.84, 0.44), 6.0, 2.0, 0.08)
			vfx_dir.call("spawn_beam", start_vs, end_vs, Color(0.28, 0.92, 1.0) if int(ev["faction"]) == 0 else Color(1.0, 0.36, 0.22), 2.4, 2.2, 0.14, 12.0)
		elif kind == "shockwave":
			var sx_q10: int = int(ev["x_q10"]); var sy_q10: int = int(ev["y_q10"])
			if sim.is_world_visible_q10(0, sx_q10, sy_q10):
				var p_sw := Vector3(float(sx_q10) * inv_q10, float(sy_q10) * inv_q10, float(int(ev["z_q10"])) * inv_q10)
				if vfx_dir != null:
					vfx_dir.call("spawn_shockwave", p_sw, float(int(ev["radius_q10"])) * inv_q10, Color(1.0, 0.65, 0.26), 0.24, 1.5, 0.36)
				_transient_lights.append({
					"pos_vs": p_sw + Vector3(0.0, 0.0, 8.0),
					"color": Vector3(1.0, 0.62, 0.24),
					"intensity": 1.6,
					"radius": _clamp_light_radius_to_fow(p_sw, 36.0),
					"ttl": 0.24,
				})

	for cev in sim.drain_pending_carve_events():
		var cid: String = str(cev["entity_id"])
		for ent in _last_entities:
			if str(ent.get("id", "")) == cid:
				var cpos := Vector3(float(int(cev["x_q10"])) * inv_q10, float(int(cev["y_q10"])) * inv_q10, float(int(cev["z_q10"])) * inv_q10)
				rig.carve_entity_sphere(ent, cpos, float(int(cev["r_q10"])) * inv_q10, {"register_cover_on_rest": false})
				break

	if env != null:
		for eev in sim.drain_pending_env_events():
			var ek: String = str(eev["kind"])
			var ex_q10: int = int(eev["x_q10"]); var ey_q10: int = int(eev["y_q10"])
			if int(eev.get("faction", 0)) != 0 and not sim.is_world_visible_q10(0, ex_q10, ey_q10):
				continue
			var ep := Vector3(float(ex_q10) * inv_q10, float(ey_q10) * inv_q10, float(sim.flow.sample_terrain_z_q10(ex_q10, ey_q10)) * inv_q10)
			if ek == "crater_scorch":
				env.call("push_emitter", {
					"pos_vs": ep, "radius": maxf(4.0, float(int(eev["r_q10"])) * inv_q10),
					"dir_xy": Vector2.ZERO, "strength": 1.0, "type": 3, "scorch": 1.0,
					"fow_team": "friendly" if int(eev.get("faction", 0)) == 0 else "enemy",
				})
				if sim.is_world_visible_q10(0, ex_q10, ey_q10):
					env.call("spawn_particles", {"count": 14, "pos_vs": ep + Vector3(0, 0, 3), "speed": 32.0, "spread_z": 30.0, "life": 1.0, "size": 2, "emissive_spark": true, "color": Color(1.0, 0.72, 0.24)})
			elif ek == "tank_wreck":
				if env.has_method("spawn_detached_part"):
					env.call("spawn_detached_part", {
						"id": str(eev["id"]) + "_turret_debris", "asset_id": "grizzly", "part_id": "grizzly-turret",
						"pos_vs": ep + Vector3(0, 0, 8), "vel_vs": Vector3(14.0, -10.0, 32.0), "ang_vel_vs": Vector3(3.0, -2.0, 2.5),
						"damage_level": 1.0, "register_cover_on_rest": false,
					})

	# Build-grid preview strictly via integer `sim.is_build_cell_valid_q10()` (zero float passability!)
	if _build_mode:
		var gx_snap: int = int(floor(_cursor_world_vs.x / 16.0)) * 16 - 48
		var gy_snap: int = int(floor(_cursor_world_vs.y / 16.0)) * 16 - 48
		var grid_o := Vector2(float(gx_snap), float(gy_snap))
		var mask_bits := PackedInt32Array([0, 0, 0, 0])
		var all_ok: bool = true
		for gy in range(6):
			for gx in range(6):
				var cx_q10: int = (gx_snap + gx * 16 + 8) << 10
				var cy_q10: int = (gy_snap + gy * 16 + 8) << 10
				if sim.is_build_cell_valid_q10(cx_q10, cy_q10):
					var bi: int = gy * 6 + gx
					mask_bits[bi >> 5] |= (1 << (bi & 31))
				else:
					all_ok = false
		rig.set_build_grid(grid_o, 6, 6, 16.0, mask_bits)
		var bp_x: int = (gx_snap + 48) << 10
		var bp_y: int = (gy_snap + 48) << 10
		_last_entities.append({
			"id": "__blueprint_preview", "asset_id": "power_factory",
			"pos_vs": Vector3(float(bp_x) * inv_q10, float(bp_y) * inv_q10, float(sim.flow.sample_terrain_z_q10(bp_x, bp_y)) * inv_q10),
			"quat_vs": Quaternion.IDENTITY, "scale": 0.65, "blueprint_mode": "valid" if all_ok else "invalid",
		})

	# Step transient FOW-clamped blast lights
	var active_l: Array[Dictionary] = []
	var frame_lights: Array = []
	for tl in _transient_lights:
		tl["ttl"] = float(tl["ttl"]) - delta
		if float(tl["ttl"]) > 0.0:
			active_l.append(tl)
			frame_lights.append({"pos_vs": tl["pos_vs"], "color": tl["color"], "intensity": float(tl["intensity"]) * clampf(float(tl["ttl"]) / 0.24, 0.0, 1.0), "radius": tl["radius"]})
	_transient_lights = active_l
	var frame_lighting: Dictionary = lighting.duplicate(false)
	if not frame_lights.is_empty():
		frame_lighting["point_lights"] = frame_lights

	rig.set_ground_decals(sim.build_ground_decals())
	rig.render_frame(_last_entities, frame_lighting, minf(delta, 0.05))

	# Sync HUD bars strictly with the visible entity set (including 4-inner-corner revealed factories!)
	var vis_ents: Array = rig._filter_fow_entities(_last_entities) if rig.has_method("_filter_fow_entities") else _last_entities
	var vis_by_id: Dictionary = {}
	for ve in vis_ents:
		vis_by_id[str(ve.get("id", ""))] = ve
	var hud_items: Array[Dictionary] = []
	for u in sim.units:
		if not bool(u["alive"]):
			continue
		var uid_s: String = str(u["id"])
		if vis_by_id.has(uid_s):
			hud_items.append({"ent": vis_by_id[uid_s], "hp_frac": float(int(u["hp_q10"])) / maxf(1.0, float(int(u["max_hp_q10"])))})
	hud.update_hud_units(hud_items, sim.get_victory_state())


func _unhandled_input(event: InputEvent) -> void:
	if rig == null or sim == null:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_B:
			_build_mode = not _build_mode
			if not _build_mode:
				rig.clear_build_grid()
		elif event.keycode == KEY_R:
			_restart_match()
		elif event.keycode >= KEY_1 and event.keycode <= KEY_5:
			sim.select_control_group(event.keycode - KEY_0)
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
			if _build_mode and event.pressed:
				var g_b: Vector3 = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))
				# Integer-quantized build coordinates BEFORE entering RtsUnitSim!
				var bx_q10: int = int(floor(g_b.x / 16.0)) * 16384
				var by_q10: int = int(floor(g_b.y / 16.0)) * 16384
				if sim.place_building_q10("power_factory", bx_q10, by_q10, 0) >= 0:
					_build_mode = false
					rig.clear_build_grid()
					if hud != null:
						hud.refresh_minimap()
				return
			if event.pressed:
				_dragging_box = true
				_drag_start = event.position
			else:
				_dragging_box = false
				hud.show_box_select = false
				var drag_dist: float = _drag_start.distance_to(event.position)
				if drag_dist < 6.0:
					var hit: Dictionary = rig.pick_entity_pixel_accurate(event.position, _last_entities)
					var hit_id: String = str(hit.get("id", ""))
					for u in sim.units:
						u["selected"] = bool(u["alive"]) and (str(u["id"]) == hit_id) and int(u["faction"]) == 0
				else:
					var hits: Array[Dictionary] = rig.query_entities_in_rect(Rect2(_drag_start, event.position - _drag_start), _last_entities)
					var sel_ids: Dictionary = {}
					for h in hits:
						sel_ids[str(h.get("id", ""))] = true
					for u in sim.units:
						u["selected"] = bool(u["alive"]) and sel_ids.has(str(u["id"])) and int(u["faction"]) == 0
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			var g_hit: Vector3 = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))
			# Integer-quantized move command at input boundary BEFORE entering RtsUnitSim!
			sim.command_move_selected_q10(int(round(g_hit.x * 1024.0)), int(round(g_hit.y * 1024.0)))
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
	if rig != null and is_instance_valid(rig):
		var dm = rig.get("_destructible")
		if dm != null:
			dm.call("clear")
			dm.set("_rig", null)
			dm.set("_batch", null)
			dm.set("_env_module", null)
			rig.set("_destructible", null)
	if env != null and is_instance_valid(env) and env.has_method("cleanup"):
		env.call("cleanup")
	if terrain != null and is_instance_valid(terrain) and terrain.has_method("cleanup_gpu"):
		terrain.call("cleanup_gpu")
	if rig != null and is_instance_valid(rig):
		var b = rig.get("batch")
		if b != null and is_instance_valid(b):
			var baker = b.get("rd_baker")
			if baker != null and baker.has_method("cleanup"):
				baker.call("cleanup")
	rig = null
	env = null
	terrain = null
	fow = null
