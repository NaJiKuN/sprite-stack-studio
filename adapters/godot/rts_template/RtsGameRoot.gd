@tool
extends Control

## VoxelStack Studio v1.5.6 — Canonical Production RTS Starter Root (`RtsGameRoot.gd`)
##
## - Loads `maps/skirmish_valley.vsmap.json` FIRST -> passes `water_level_z = terrain.water_level_q10 / 1024.0`
##   to `enable_environment()` BEFORE `attach_terrain()` (zero water-level clobber!).
## - Quantizes ALL player click/build/order inputs to int64 BEFORE entering `sim.apply_command()`.
## - Drains VFX/Carve/Env queues and `RtsAudioBus.drain_and_play()` strictly inside `_process()`.
## - Supports F1–F6 debug overlay, F5/F9 VSRS+VSRJ quick save/restore, F8 dual-AI Autopilot,
##   A/P/S/H tactical orders, factory unit queuing, and `__destr_*` clone rebinding.

const _RtsUnitSim := preload("RtsUnitSim.gd")
const _RtsHud := preload("RtsHud.gd")
const _RtsAudioBus := preload("RtsAudioBus.gd")
const _RtsDebugOverlay := preload("RtsDebugOverlay.gd")
const _RtsCommandJournal := preload("RtsCommandJournal.gd")
const _RtsMatchLobby := preload("RtsMatchLobby.gd")
const _RtsAtmosphereDirector := preload("RtsAtmosphereDirector.gd")
const _RtsHeroLightPool := preload("RtsHeroLightPool.gd")

const MAX_REPLAY_META_BYTES: int = 1_048_576
const MAX_REPLAY_BINARY_BYTES: int = 16_777_216
const MAX_OPRT8_RAD: float = 0.13089969 # 7.5 * PI / 180.0 (< 8.0 deg OPRT-8 impostor cap)

@export var match_factions: PackedStringArray = PackedStringArray()
@export var show_lobby_on_start: bool = false

var replays_dir: String = "user://replays"

var rig: Control = null
var terrain: MeshInstance3D = null
var env: Node = null
var fow: RefCounted = null
var sim: RefCounted = null
var hud: Control = null
var audio_bus: Node2D = null
var debug_overlay: Control = null
var lobby: Control = null
var asset_loader: RefCounted = null
var atmosphere: _RtsAtmosphereDirector = null
var light_pool: _RtsHeroLightPool = null

var autopilot_enabled: bool = false
var _selected_build_code: int = 0
var _replay_target_tick: int = 0

var _sdk_dir: String = ""
var _assets_dir: String = ""
var _map_path: String = ""
var _cam_center := Vector3(0.0, 12.0, 0.0)
var _cam_yaw: float = deg_to_rad(12.0)
var _cam_zoom: float = 1.0
var _build_mode: bool = false
var _pending_order_mode: String = ""
var _cursor_world_vs := Vector3(32.0, -48.0, 2.0)
var _dragging_box: bool = false
var _drag_start := Vector2.ZERO
var _panning: bool = false
var _last_entities: Array[Dictionary] = []
var _last_snapshot_bytes: PackedByteArray = PackedByteArray()
var _last_journal_bytes: PackedByteArray = PackedByteArray()
var _prev_unit_vis_state: Dictionary = {}
var _prev_fx_sim_tick: int = -1
var _v157_fx_telemetry: Dictionary = {
	"wake_emitters_pushed": 0,
	"tread_emitters_pushed": 0,
	"last_half_track_w_by_asset": {},
	"soil_dust_spawned": 0,
	"road_dust_suppressed": 0,
	"asset_debris_spawned": 0,
	"damage_fx_spawned": 0,
	"max_visual_tilt_deg": 0.0,
	"fow_blocked_fx": 0,
}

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


static func _resolve_is_legacy_factions(f_list: Array) -> bool:
	return f_list.is_empty() or (f_list.size() == 2 and str(f_list[0]) == "legacy_skirmish" and str(f_list[1]) == "legacy_skirmish")


func _reset_v157_fx_state() -> void:
	_prev_unit_vis_state.clear()
	_prev_fx_sim_tick = -1
	_v157_fx_telemetry = {
		"wake_emitters_pushed": 0,
		"tread_emitters_pushed": 0,
		"last_half_track_w_by_asset": {},
		"soil_dust_spawned": 0,
		"road_dust_suppressed": 0,
		"asset_debris_spawned": 0,
		"damage_fx_spawned": 0,
		"max_visual_tilt_deg": 0.0,
		"fow_blocked_fx": 0,
	}
	if atmosphere != null:
		atmosphere.reset()
	if light_pool != null:
		light_pool.clear()


func set_weather(mode: String) -> String:
	if atmosphere == null:
		atmosphere = _RtsAtmosphereDirector.new()
	return atmosphere.set_weather(mode)


func get_v157_fx_telemetry() -> Dictionary:
	var out: Dictionary = _v157_fx_telemetry.duplicate(true)
	if atmosphere != null:
		out["atmosphere"] = atmosphere.get_telemetry()
	if light_pool != null:
		out["lights"] = light_pool.get_telemetry()
	return out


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
			_apply_map_lighting(map_meta)

	# CRITICAL: Derive water_level_z from authoritative terrain.water_level_q10 BEFORE attach_terrain!
	var f_init: Array = []
	for f_id in match_factions:
		f_init.append(str(f_id))
	var is_legacy_init: bool = _resolve_is_legacy_factions(f_init)
	if atmosphere == null:
		atmosphere = _RtsAtmosphereDirector.new()
	if light_pool == null:
		light_pool = _RtsHeroLightPool.new()
	else:
		light_pool.clear()
	var atmo_cfg: Dictionary = atmosphere.configure_from_map(map_meta, is_legacy_init)
	var wz_auth: float = float(terrain.water_level_q10) / 1024.0
	env = rig.enable_environment({"water_level_z": wz_auth, "water_reflections": true, "grass": bool(atmo_cfg["grass"]), "grass_density": float(atmo_cfg["grass_density"]), "particles": true})
	if env != null and env.has_method("set_grass_config"):
		env.call("set_grass_config", bool(atmo_cfg["grass"]), float(atmo_cfg["grass_density"]), atmo_cfg["grass_wind_dir"], bool(atmo_cfg["grass_occludes_outline"]))
	rig.attach_terrain(terrain)
	fow = rig.enable_fog_of_war({"world_half_w": terrain.world_half_w, "world_half_d": terrain.world_half_d, "grid_size": 128})
	if rig.has_method("enable_vfx"):
		rig.enable_vfx()

	sim = _RtsUnitSim.new()
	var m_cfg: Dictionary = {}
	if not match_factions.is_empty():
		var f_arr: Array[String] = []
		for f_id in match_factions:
			f_arr.append(str(f_id))
		m_cfg["factions"] = f_arr
	sim.init_sim(_sdk_dir, terrain, map_meta, m_cfg)
	if sim.journal == null:
		sim.journal = _RtsCommandJournal.new()
	sim.set_replay_mode(false)
	sim.autopilot_enabled = autopilot_enabled
	_init_asset_loader()
	_focus_camera_on_faction(0)
	if fow != null:
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(1.0)

	audio_bus = _RtsAudioBus.new()
	audio_bus.name = "RtsAudioBus"
	add_child(audio_bus)

	hud = _RtsHud.new()
	add_child(hud)
	hud.setup_hud(rig, terrain)
	hud.set_autopilot_enabled(autopilot_enabled)
	hud.minimap_clicked_vs.connect(func(xy: Vector2) -> void:
		_cam_center = Vector3(xy.x, xy.y, 0.0)
		rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
	)
	hud.build_mode_toggled.connect(func(on: bool) -> void:
		if on and sim != null and sim.replay_mode:
			_build_mode = false
			if hud != null:
				hud.set_build_mode(false)
			if rig != null:
				rig.clear_build_grid()
			return
		_build_mode = on
		if not on and rig != null:
			rig.clear_build_grid()
	)
	hud.queue_unit_requested.connect(_on_hud_queue_unit)
	hud.autopilot_toggled.connect(func(on: bool) -> void:
		set_autopilot_enabled(on)
	)
	hud.tactical_order_requested.connect(_on_hud_tactical_order)
	if hud.has_signal("ability_requested"):
		hud.ability_requested.connect(_on_hud_ability_requested)
	if hud.has_signal("lobby_requested"):
		hud.lobby_requested.connect(toggle_lobby)

	debug_overlay = _RtsDebugOverlay.new()
	debug_overlay.name = "RtsDebugOverlay"
	debug_overlay.consume_f5_key = false # Root owns F5 Quick-Save; Shift+F5 / F7 toggles ACL layer
	add_child(debug_overlay)
	debug_overlay.bind_context(rig, sim, audio_bus)

	lobby = _RtsMatchLobby.new()
	lobby.name = "RtsMatchLobby"
	add_child(lobby)
	lobby.visible = show_lobby_on_start
	lobby.launch_match_requested.connect(_on_lobby_launch_match)
	lobby.save_replay_requested.connect(func(tag: String) -> void:
		var res: Dictionary = save_replay_bundle_to_disk(tag)
		if lobby != null and is_instance_valid(lobby):
			if bool(res.get("ok", false)):
				lobby.set_feedback("Saved %s (T=%d, #%s)" % [str(res.get("stem", "")), int(res.get("sim_tick", 0)), str(res.get("lockstep_hash", "")).substr(0, 8)])
			else:
				lobby.set_feedback("Save failed: %s" % str(res.get("error", "unknown")))
			lobby.refresh_replays(list_saved_replays())
	)
	lobby.load_snapshot_requested.connect(func(stem: String) -> void:
		var res: Dictionary = load_saved_snapshot(stem)
		if not bool(res.get("ok", false)) and lobby != null and is_instance_valid(lobby):
			lobby.set_feedback("Snapshot load failed: %s" % str(res.get("error", "unknown")))
	)
	lobby.play_replay_requested.connect(func(stem: String) -> void:
		var res: Dictionary = play_saved_replay(stem)
		if not bool(res.get("ok", false)) and lobby != null and is_instance_valid(lobby):
			lobby.set_feedback("Replay load failed: %s" % str(res.get("error", "unknown")))
	)
	lobby.close_requested.connect(func() -> void:
		if lobby != null and is_instance_valid(lobby):
			lobby.visible = false
	)
	if show_lobby_on_start:
		lobby.open_lobby(list_saved_replays())


func _apply_map_lighting(map_meta: Dictionary) -> void:
	var ml = map_meta.get("lighting", {})
	if ml is Dictionary:
		if ml.has("sun_az_deg"): lighting["sun_az_deg"] = float(ml["sun_az_deg"])
		if ml.has("sun_el_deg"): lighting["sun_el_deg"] = float(ml["sun_el_deg"])
		if ml.has("shadow_strength"): lighting["shadow_strength"] = float(ml["shadow_strength"])
		if ml.has("shading_bands"): lighting["shading_bands"] = int(ml["shading_bands"])
		if ml.has("hue_shift_strength"): lighting["hue_shift_strength"] = float(ml["hue_shift_strength"])
		if ml.has("valley_mist_strength"): lighting["valley_mist_strength"] = float(ml["valley_mist_strength"])
		if ml.has("valley_mist_max_z"): lighting["valley_mist_max_z"] = float(ml["valley_mist_max_z"])
		for ck in ["sun_color", "ambient_color", "valley_mist_color"]:
			if ml.has(ck) and ml[ck] is Array and (ml[ck] as Array).size() >= 3:
				var vc: Array = ml[ck]
				lighting[ck] = Vector3(float(vc[0]), float(vc[1]), float(vc[2]))
	lighting["model_scale_mul"] = 1.0


func _focus_camera_on_faction(slot: int = 0) -> void:
	if sim == null or sim.is_legacy_mode:
		_cam_center = Vector3(0.0, 12.0, 0.0)
	else:
		var found: bool = false
		for u in sim.units:
			if bool(u["alive"]) and int(u["faction"]) == slot and bool(u["is_static_building"]) and str(u.get("role", "")) == "factory":
				_cam_center = Vector3(float(int(u["x_q10"])) / 1024.0, float(int(u["y_q10"])) / 1024.0, 0.0)
				found = true
				break
		if not found:
			for u in sim.units:
				if bool(u["alive"]) and int(u["faction"]) == slot and bool(u["is_static_building"]):
					_cam_center = Vector3(float(int(u["x_q10"])) / 1024.0, float(int(u["y_q10"])) / 1024.0, 0.0)
					found = true
					break
		if not found:
			for u in sim.units:
				if bool(u["alive"]) and int(u["faction"]) == slot:
					_cam_center = Vector3(float(int(u["x_q10"])) / 1024.0, float(int(u["y_q10"])) / 1024.0, 0.0)
					found = true
					break
		if not found:
			_cam_center = Vector3(0.0, 12.0, 0.0)
	if rig != null and is_instance_valid(rig):
		rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)


func toggle_lobby() -> void:
	if lobby == null or not is_instance_valid(lobby):
		return
	if lobby.visible:
		lobby.visible = false
	else:
		_dragging_box = false
		_panning = false
		if hud != null:
			hud._mm_dragging = false
			hud.show_box_select = false
		queue_redraw()
		lobby.open_lobby(list_saved_replays())


func _on_lobby_launch_match(factions: Array, map_path: String, autopilot: bool) -> void:
	set_autopilot_enabled(autopilot)
	rebuild_match_rig(factions, map_path)
	if lobby != null and is_instance_valid(lobby):
		lobby.visible = false


func _init_asset_loader() -> void:
	if asset_loader != null:
		asset_loader.call("clear")
		asset_loader = null
	if rig == null or sim == null:
		return
	var loader_path: String = "res://rts_template/RtsMatchAssetLoader.gd"
	if not FileAccess.file_exists(loader_path):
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
		if rig.batch.has_method("prewarm_clip"):
			rig.batch.prewarm_clip("trooper", "walk", 42.8, 8)
		return
	var LoaderCls: GDScript = load(loader_path)
	if LoaderCls == null:
		return
	asset_loader = LoaderCls.new()
	var f_arr: Array[String] = []
	for f_id in match_factions:
		f_arr.append(str(f_id))
	var manifests_dir: String = _assets_dir.path_join("match_manifests")
	asset_loader.call("setup", rig, _assets_dir, sim.faction_db, f_arr, manifests_dir if (DirAccess.open(manifests_dir) != null) else null, true)
	if sim.is_legacy_mode:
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
			asset_loader.call("ensure_asset_registered_now", pair[0])
		if rig.batch.has_method("prewarm_clip"):
			rig.batch.prewarm_clip("trooper", "walk", 42.8, 8)
	elif rig.batch.has_method("prewarm_clip"):
		for inf_id in ["vg_trooper", "sy_trooper", "nm_raider", "trooper"]:
			if bool(asset_loader.call("is_asset_registered", inf_id)):
				rig.batch.prewarm_clip(inf_id, "walk", 42.8, 8)


func _ensure_asset_registered(asset_id: String) -> void:
	if asset_loader == null or asset_id.is_empty() or asset_id.begins_with("__destr_"):
		return
	asset_loader.call("ensure_asset_registered_now", asset_id)


static func _dispose_rig(p_rig: Object, p_env: Object = null, p_terr: Object = null, immediate: bool = false, sdk_dir: String = "") -> void:
	if p_rig != null and is_instance_valid(p_rig):
		var dm = p_rig.get("_destructible")
		if dm != null:
			dm.call("clear")
			dm.set("_rig", null)
			dm.set("_batch", null)
			dm.set("_env_module", null)
			p_rig.set("_destructible", null)
	var t_ref = p_terr
	if t_ref == null and p_rig != null and is_instance_valid(p_rig):
		t_ref = p_rig.get("_terrain")
	if p_env != null and is_instance_valid(p_env) and p_env.has_method("cleanup"):
		p_env.call("cleanup")
	if t_ref != null and is_instance_valid(t_ref) and t_ref.has_method("cleanup_gpu"):
		t_ref.call("cleanup_gpu")
	if p_rig != null and is_instance_valid(p_rig):
		var baker = p_rig.get("rd_baker")
		if baker == null:
			var b = p_rig.get("batch")
			if b != null and is_instance_valid(b):
				baker = b.get("rd_baker")
		if baker != null and baker.has_method("cleanup"):
			baker.call("cleanup")
		if immediate:
			if p_rig is Node:
				var rig_n: Node = p_rig as Node
				if rig_n.get_parent() != null:
					rig_n.get_parent().remove_child(rig_n)
			p_rig.free()
		else:
			if p_rig is Node:
				(p_rig as Node).queue_free()
	if immediate and t_ref != null and is_instance_valid(t_ref) and (t_ref is Node) and (t_ref as Node).get_parent() == null:
		t_ref.free()
	elif (not immediate) and t_ref != null and is_instance_valid(t_ref) and (t_ref is Node) and (t_ref as Node).get_parent() == null:
		(t_ref as Node).queue_free()
	if immediate and not sdk_dir.is_empty():
		var vsvox_p: String = sdk_dir.path_join("VsvoxLoader.gd")
		if ResourceLoader.exists(vsvox_p) or FileAccess.file_exists(vsvox_p):
			var VsvoxCls = load(vsvox_p)
			if VsvoxCls != null and VsvoxCls.has_method("clear_cache"):
				VsvoxCls.call("clear_cache")


func rebuild_match_rig(new_factions: Array, new_map_path: String = "", extra_match_cfg: Dictionary = {}) -> void:
	# Step 1: Capture old refs and immediately zero all state/refs BEFORE freeing
	var old_rig: Control = rig
	var old_env: Node = env
	var old_terrain: MeshInstance3D = terrain
	if sim != null:
		sim._terrain_ref = null
	rig = null
	env = null
	fow = null
	terrain = null
	if asset_loader != null:
		asset_loader.call("clear")
		asset_loader = null
	_build_mode = false
	_selected_build_code = 0
	_pending_order_mode = ""
	_replay_target_tick = 0
	_last_entities.clear()
	if light_pool != null:
		light_pool.clear()
	_last_snapshot_bytes = PackedByteArray()
	_last_journal_bytes = PackedByteArray()
	_reset_v157_fx_state()
	if hud != null:
		hud.set_build_mode(false)
		hud.rebind_rig(null, null)
	if debug_overlay != null:
		debug_overlay.bind_context(null, null, audio_bus)

	# Step 2: Dispose old rig, env, terrain, and clear VsvoxLoader cache
	_dispose_rig(old_rig, old_env, old_terrain, true, _sdk_dir)

	# Step 3: Update match_factions / map_path and rebuild rig/terrain/env/fow/vfx/loader/sim/hud/debug
	var f_packed := PackedStringArray()
	var f_arr: Array[String] = []
	for f_id in new_factions:
		var fs: String = str(f_id)
		f_packed.append(fs)
		f_arr.append(fs)
	match_factions = f_packed

	if not new_map_path.is_empty():
		_map_path = new_map_path
	if _sdk_dir.is_empty():
		_sdk_dir = _resolve_sdk_dir()
	if _assets_dir.is_empty():
		_assets_dir = _resolve_assets_dir()
	if _map_path.is_empty():
		_map_path = _resolve_map_path()

	var RigCls: GDScript = load(_sdk_dir.path_join("VoxelViewportRig.gd"))
	var TerrCls: GDScript = load(_sdk_dir.path_join("HeightMapTerrain.gd"))

	rig = RigCls.new()
	add_child(rig)
	rig.ensure_initialized()

	terrain = TerrCls.new()
	var map_meta: Dictionary = {}
	if not _map_path.is_empty():
		var load_res: Dictionary = terrain.load_map(_map_path)
		if bool(load_res.get("ok", false)):
			map_meta = load_res.get("map", {})
			_apply_map_lighting(map_meta)

	var is_legacy_init: bool = _resolve_is_legacy_factions(f_arr)
	if atmosphere == null:
		atmosphere = _RtsAtmosphereDirector.new()
	if light_pool == null:
		light_pool = _RtsHeroLightPool.new()
	var atmo_cfg: Dictionary = atmosphere.configure_from_map(map_meta, is_legacy_init)
	var wz_auth: float = float(terrain.water_level_q10) / 1024.0
	env = rig.enable_environment({"water_level_z": wz_auth, "water_reflections": true, "grass": bool(atmo_cfg["grass"]), "grass_density": float(atmo_cfg["grass_density"]), "particles": true})
	if env != null and env.has_method("set_grass_config"):
		env.call("set_grass_config", bool(atmo_cfg["grass"]), float(atmo_cfg["grass_density"]), atmo_cfg["grass_wind_dir"], bool(atmo_cfg["grass_occludes_outline"]))
	rig.attach_terrain(terrain)
	fow = rig.enable_fog_of_war({"world_half_w": terrain.world_half_w, "world_half_d": terrain.world_half_d, "grid_size": 128})
	if rig.has_method("enable_vfx"):
		rig.enable_vfx()

	move_child(rig, 0)
	if sim == null:
		sim = _RtsUnitSim.new()
	var m_cfg: Dictionary = extra_match_cfg.duplicate(true)
	if not f_arr.is_empty():
		m_cfg["factions"] = f_arr
	sim.init_sim(_sdk_dir, terrain, map_meta, m_cfg)
	if sim.journal == null:
		sim.journal = _RtsCommandJournal.new()
	else:
		sim.journal.clear()
	sim.set_replay_mode(false)
	sim.autopilot_enabled = autopilot_enabled

	_init_asset_loader()
	_focus_camera_on_faction(0)
	if fow != null:
		fow.reset_shroud()
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(1.0)
	if hud != null:
		hud.rebind_rig(rig, terrain)
		hud.update_hud_state(sim, autopilot_enabled, _replay_target_tick)
	if debug_overlay != null:
		debug_overlay.bind_context(rig, sim, audio_bus)


func set_autopilot_enabled(on: bool) -> void:
	autopilot_enabled = on
	if sim != null:
		sim.autopilot_enabled = on
	if hud != null:
		hud.set_autopilot_enabled(on)
	if debug_overlay != null:
		debug_overlay.set_runtime_status(on)


func _selected_friendly_uids(include_buildings: bool = false) -> PackedInt64Array:
	var uids := PackedInt64Array()
	if sim == null:
		return uids
	for u in sim.units:
		if not bool(u["alive"]) or not bool(u["selected"]) or int(u["faction"]) != 0:
			continue
		if not include_buildings and bool(u["is_static_building"]):
			continue
		uids.append(int(u["uid"]))
	return uids


func _find_friendly_factory_uid() -> int:
	if sim == null:
		return -1
	var fallback_uid: int = -1
	for u in sim.units:
		if not bool(u["alive"]) or int(u["faction"]) != 0 or not bool(u["is_static_building"]):
			continue
		if str(u.get("role", "factory")) != "factory":
			continue
		var uid_i: int = int(u["uid"])
		if bool(u["selected"]):
			return uid_i
		if fallback_uid < 0:
			fallback_uid = uid_i
	return fallback_uid


func _issue_unit_order_at_q10(cmd_type: int, x_q10: int, y_q10: int) -> bool:
	var uids: PackedInt64Array = _selected_friendly_uids(false)
	if uids.is_empty():
		return false
	var args := PackedInt64Array([x_q10, y_q10])
	args.append_array(uids)
	return bool(sim.apply_command(_RtsCommandJournal.make_command(sim.sim_tick + 1, 0, cmd_type, args)))


func _on_hud_queue_unit(asset_or_spec_id: String) -> void:
	if sim == null or sim.replay_mode or sim.faction_db == null:
		return
	var ucode: int = sim.faction_db.get_unit_code_by_spec_or_asset(sim.get_faction_archetype(0), asset_or_spec_id)
	if ucode < 0:
		return
	var fac_uid: int = _find_friendly_factory_uid()
	if fac_uid < 0:
		return
	sim.apply_command(_RtsCommandJournal.make_command(
		sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_QUEUE_UNIT, PackedInt64Array([fac_uid, ucode])
	))


func _on_hud_tactical_order(order_name: String) -> void:
	if sim == null or sim.replay_mode:
		_pending_order_mode = ""
		return
	match order_name:
		"attack_move":
			_pending_order_mode = "attack_move"
		"patrol":
			_pending_order_mode = "patrol"
		"stop":
			_pending_order_mode = ""
			var uids_s: PackedInt64Array = _selected_friendly_uids(false)
			if not uids_s.is_empty():
				sim.apply_command(_RtsCommandJournal.make_command(
					sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_STOP, uids_s
				))
		"hold_fire":
			_pending_order_mode = ""
			var uids_h: PackedInt64Array = _selected_friendly_uids(false)
			if not uids_h.is_empty():
				var args_h := PackedInt64Array([-1])
				args_h.append_array(uids_h)
				sim.apply_command(_RtsCommandJournal.make_command(
					sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_HOLD_FIRE, args_h
				))


func _on_hud_ability_requested() -> void:
	if sim == null or sim.replay_mode or sim.faction_db == null:
		return
	for u in sim.units:
		if not bool(u["alive"]) or not bool(u["selected"]) or int(u["faction"]) != 0:
			continue
		var ab_id: String = str(u.get("ability_id", ""))
		if ab_id.is_empty() or int(u.get("ability_cd_ticks", 0)) > 0:
			continue
		var ab_spec: Dictionary = sim.faction_db.get_ability_spec(ab_id)
		var ab_r: int = int(ab_spec.get("range_q10", 0))
		var tx_q10: int = int(u["x_q10"])
		var ty_q10: int = int(u["y_q10"])
		if ab_r > 0:
			tx_q10 = int(round(_cursor_world_vs.x * 1024.0))
			ty_q10 = int(round(_cursor_world_vs.y * 1024.0))
		if sim.apply_command(_RtsCommandJournal.make_command(
			sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_USE_ABILITY,
			PackedInt64Array([int(u["uid"]), tx_q10, ty_q10])
		)):
			return


func _ensure_replays_dir() -> String:
	var abs_dir: String = ProjectSettings.globalize_path(replays_dir)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	return abs_dir


static func _sanitize_replay_stem(raw_tag: String, fallback_tick: int) -> String:
	var cleaned := ""
	for i in range(raw_tag.length()):
		var ch: String = raw_tag.substr(i, 1)
		var code: int = ch.unicode_at(0)
		var ok_char: bool = (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or code == 45 or code == 95
		if ok_char:
			cleaned += ch
		elif ch == " " or ch == "." or ch == "/" or ch == "\\":
			if not cleaned.ends_with("_"):
				cleaned += "_"
	cleaned = cleaned.strip_edges().trim_prefix("_").trim_suffix("_")
	if cleaned.length() > 64:
		cleaned = cleaned.substr(0, 64)
	if cleaned.is_empty():
		cleaned = "match_%d_t%d" % [int(Time.get_unix_time_from_system()), fallback_tick]
	return cleaned


static func _hash_hex(h: int) -> String:
	return String.num_uint64(h, 16).lpad(16, "0")


static func _json_safe_dict(src: Variant) -> Dictionary:
	var out: Dictionary = {}
	if not (src is Dictionary):
		return out
	for k in (src as Dictionary).keys():
		var ks: String = str(k)
		if ks == "faction_db":
			continue
		var v = (src as Dictionary)[k]
		if v is Object:
			continue
		elif v is Dictionary:
			out[ks] = _json_safe_dict(v)
		elif v is Array or v is PackedInt32Array or v is PackedInt64Array or v is PackedStringArray:
			var arr: Array = []
			for el in v:
				if not (el is Object):
					arr.append(el)
			out[ks] = arr
		else:
			out[ks] = v
	return out


static func _is_valid_replay_stem(raw_stem: String) -> bool:
	var n: int = raw_stem.length()
	if n < 1 or n > 96:
		return false
	if raw_stem.contains("..") or raw_stem.contains("/") or raw_stem.contains("\\"):
		return false
	for i in range(n):
		var code: int = raw_stem.unicode_at(i)
		var ok_char: bool = (code >= 48 and code <= 57) or (code >= 65 and code <= 90) or (code >= 97 and code <= 122) or code == 45 or code == 95
		if not ok_char:
			return false
	return true


func _validate_replay_meta(meta: Dictionary) -> Dictionary:
	if meta.is_empty():
		return {"ok": false, "error": "Empty replay metadata"}
	var schema_raw: Variant = meta.get("schema", "")
	if typeof(schema_raw) != TYPE_STRING or str(schema_raw) != "vsreplaymeta/1":
		return {"ok": false, "error": "Unsupported replay schema"}
	var mp_raw: Variant = meta.get("map_path", "")
	if typeof(mp_raw) != TYPE_STRING:
		return {"ok": false, "error": "Invalid map_path type"}
	var map_p: String = str(mp_raw)
	if map_p.is_empty() or map_p.contains("..") or not FileAccess.file_exists(map_p):
		return {"ok": false, "error": "Missing or invalid map_path: %s" % map_p}
	var facs_raw: Variant = meta.get("factions", null)
	if not (facs_raw is Array):
		return {"ok": false, "error": "Invalid factions array"}
	var facs: Array = facs_raw as Array
	if facs.size() < 2 or facs.size() > 3:
		return {"ok": false, "error": "Invalid faction count: %d" % facs.size()}
	if sim == null or sim.faction_db == null:
		return {"ok": false, "error": "Sim faction DB unavailable"}
	for fv in facs:
		if typeof(fv) != TYPE_STRING:
			return {"ok": false, "error": "Non-string faction entry"}
		var fs: String = str(fv)
		if not (sim.faction_db.has_faction(fs) or fs == "legacy_skirmish"):
			return {"ok": false, "error": "Unknown faction: %s" % fs}
	if not meta.has("sim_tick"):
		return {"ok": false, "error": "Missing sim_tick"}
	var st_raw: Variant = meta.get("sim_tick")
	var st_type: int = typeof(st_raw)
	if st_type != TYPE_INT and st_type != TYPE_FLOAT:
		return {"ok": false, "error": "Invalid sim_tick type"}
	var st_f: float = float(st_raw)
	if not is_finite(st_f) or st_f != floor(st_f) or st_f < 0.0 or st_f > 1000000.0:
		return {"ok": false, "error": "sim_tick out of range [0, 1000000]"}
	return {"ok": true, "error": ""}


func _read_replay_meta(stem: String) -> Dictionary:
	if not _is_valid_replay_stem(stem):
		return {"ok": false, "error": "Invalid replay stem"}
	var clean_stem: String = stem
	var abs_dir: String = ProjectSettings.globalize_path(replays_dir)
	var meta_path: String = abs_dir.path_join(clean_stem + ".meta.json")
	if not FileAccess.file_exists(meta_path):
		return {"ok": false, "error": "Missing meta file: %s" % meta_path}
	var f_meta := FileAccess.open(meta_path, FileAccess.READ)
	if f_meta == null:
		return {"ok": false, "error": "Failed to open meta file: %s" % meta_path}
	var m_len: int = f_meta.get_length()
	if m_len < 1 or m_len > MAX_REPLAY_META_BYTES:
		f_meta.close()
		return {"ok": false, "error": "Meta file size out of range: %d" % m_len}
	var txt: String = f_meta.get_as_text()
	f_meta.close()
	var parsed = JSON.parse_string(txt)
	if not (parsed is Dictionary):
		return {"ok": false, "error": "Malformed meta JSON: %s" % meta_path}
	var meta: Dictionary = parsed
	meta["ok"] = true
	meta["stem"] = clean_stem
	meta["_abs_dir"] = abs_dir
	return meta


static func _decode_seed_from_meta(meta: Dictionary) -> int:
	if meta.has("initial_rng_seed_hex"):
		var hx: String = str(meta["initial_rng_seed_hex"]).strip_edges().to_lower()
		if hx.begins_with("0x"):
			hx = hx.substr(2)
		if not hx.is_empty():
			hx = hx.lpad(16, "0")
			if hx.length() > 16:
				hx = hx.substr(hx.length() - 16, 16)
			var hi: int = ("0x" + hx.substr(0, 8)).hex_to_int()
			var lo: int = ("0x" + hx.substr(8, 8)).hex_to_int()
			return (hi << 32) | (lo & 0xFFFFFFFF)
	if meta.has("initial_rng_seed"):
		return int(meta["initial_rng_seed"])
	return 0


func save_replay_bundle_to_disk(tag: String = "") -> Dictionary:
	if sim == null:
		return {"ok": false, "error": "Sim not initialized"}
	var snap_res: Dictionary = save_snapshot_and_journal()
	if not bool(snap_res.get("ok", false)):
		return {"ok": false, "error": "Failed to encode snapshot/journal"}

	var abs_dir: String = _ensure_replays_dir()
	var stem: String = _sanitize_replay_stem(tag, int(sim.sim_tick))
	var vsrs_path: String = abs_dir.path_join(stem + ".vsrs")
	var vsrj_path: String = abs_dir.path_join(stem + ".vsrj")
	var meta_path: String = abs_dir.path_join(stem + ".meta.json")

	var f_vsrs := FileAccess.open(vsrs_path, FileAccess.WRITE)
	if f_vsrs == null:
		return {"ok": false, "error": "Failed to write %s" % vsrs_path}
	f_vsrs.store_buffer(_last_snapshot_bytes)
	f_vsrs.close()

	var f_vsrj := FileAccess.open(vsrj_path, FileAccess.WRITE)
	if f_vsrj == null:
		return {"ok": false, "error": "Failed to write %s" % vsrj_path}
	f_vsrj.store_buffer(_last_journal_bytes)
	f_vsrj.close()

	var f_arr: Array[String] = []
	var arch_raw = sim.get("faction_archetypes")
	if arch_raw is Array and not (arch_raw as Array).is_empty():
		for fa in (arch_raw as Array):
			f_arr.append(str(fa))
	else:
		for mf in match_factions:
			f_arr.append(str(mf))

	var seed_raw = sim.get("initial_rng_seed_u64")
	var seed_i64: int = int(seed_raw) if seed_raw != null else int(sim.rng_state_u64)
	var sp_arr: Array[int] = []
	var sp_raw = sim.get("active_spawn_indices")
	if sp_raw is Array or sp_raw is PackedInt32Array or sp_raw is PackedInt64Array:
		for si in sp_raw:
			sp_arr.append(int(si))
	var m_cfg_safe: Dictionary = _json_safe_dict(sim.get("last_match_cfg"))
	var lock_hex: String = _hash_hex(sim.compute_sim_lockstep_hash())

	var meta := {
		"schema": "vsreplaymeta/1",
		"stem": stem,
		"factions": f_arr,
		"map_path": _map_path,
		"sim_tick": int(sim.sim_tick),
		"lockstep_hash": lock_hex,
		"autopilot": bool(autopilot_enabled),
		"initial_rng_seed": seed_i64,
		"initial_rng_seed_hex": _hash_hex(seed_i64),
		"match_cfg": m_cfg_safe,
		"spawn_indices": sp_arr,
		"saved_unix": int(Time.get_unix_time_from_system()),
	}

	var f_meta := FileAccess.open(meta_path, FileAccess.WRITE)
	if f_meta == null:
		return {"ok": false, "error": "Failed to write %s" % meta_path}
	f_meta.store_string(JSON.stringify(meta, "\t"))
	f_meta.close()

	return {
		"ok": true,
		"stem": stem,
		"dir": abs_dir,
		"vsrs_path": vsrs_path,
		"vsrj_path": vsrj_path,
		"meta_path": meta_path,
		"sim_tick": int(sim.sim_tick),
		"lockstep_hash": lock_hex,
	}


func list_saved_replays() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var abs_dir: String = ProjectSettings.globalize_path(replays_dir)
	if not DirAccess.dir_exists_absolute(abs_dir):
		return out
	var da := DirAccess.open(abs_dir)
	if da == null:
		return out
	da.list_dir_begin()
	var fn: String = da.get_next()
	while not fn.is_empty():
		if not da.current_is_dir() and fn.ends_with(".meta.json"):
			var stem: String = fn.trim_suffix(".meta.json")
			if not _is_valid_replay_stem(stem):
				fn = da.get_next()
				continue
			var meta_p: String = abs_dir.path_join(fn)
			var f_meta := FileAccess.open(meta_p, FileAccess.READ)
			if f_meta == null:
				fn = da.get_next()
				continue
			var m_len: int = f_meta.get_length()
			if m_len < 1 or m_len > MAX_REPLAY_META_BYTES:
				f_meta.close()
				fn = da.get_next()
				continue
			var meta_txt: String = f_meta.get_as_text()
			f_meta.close()
			var parsed = JSON.parse_string(meta_txt)
			if parsed is Dictionary:
				var d: Dictionary = parsed
				d["stem"] = stem
				d["has_vsrs"] = FileAccess.file_exists(abs_dir.path_join(stem + ".vsrs"))
				d["has_vsrj"] = FileAccess.file_exists(abs_dir.path_join(stem + ".vsrj"))
				out.append(d)
		fn = da.get_next()
	da.list_dir_end()
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ta: int = int(a.get("saved_unix", 0))
		var tb: int = int(b.get("saved_unix", 0))
		if ta != tb:
			return ta > tb
		return str(a.get("stem", "")) > str(b.get("stem", ""))
	)
	return out


func _build_init_cfg_from_meta(meta: Dictionary) -> Dictionary:
	var init_cfg: Dictionary = _json_safe_dict(meta.get("match_cfg", {}))
	if meta.has("initial_rng_seed_hex") or meta.has("initial_rng_seed"):
		init_cfg["rng_seed_u64"] = _decode_seed_from_meta(meta)
	var sp_raw = meta.get("spawn_indices", [])
	if sp_raw is Array and not (sp_raw as Array).is_empty():
		var sp_ints: Array[int] = []
		for si in (sp_raw as Array):
			sp_ints.append(int(si))
		init_cfg["spawn_indices"] = sp_ints
	return init_cfg


func load_saved_snapshot(stem: String) -> Dictionary:
	if not _is_valid_replay_stem(stem):
		return {"ok": false, "error": "Invalid replay stem"}
	var meta: Dictionary = _read_replay_meta(stem)
	if not bool(meta.get("ok", false)):
		return meta
	var mv: Dictionary = _validate_replay_meta(meta)
	if not bool(mv.get("ok", false)):
		return mv
	var clean_stem: String = str(meta["stem"])
	var abs_dir: String = str(meta["_abs_dir"])
	var vsrs_path: String = abs_dir.path_join(clean_stem + ".vsrs")
	if not FileAccess.file_exists(vsrs_path):
		return {"ok": false, "error": "Missing VSRS file: %s" % vsrs_path}
	var f_vsrs := FileAccess.open(vsrs_path, FileAccess.READ)
	if f_vsrs == null:
		return {"ok": false, "error": "Failed to open VSRS file: %s" % vsrs_path}
	var vsrs_len: int = f_vsrs.get_length()
	if vsrs_len < 4 or vsrs_len > MAX_REPLAY_BINARY_BYTES:
		f_vsrs.close()
		return {"ok": false, "error": "VSRS file size out of range: %d" % vsrs_len}
	var vsrs_bytes: PackedByteArray = f_vsrs.get_buffer(vsrs_len)
	f_vsrs.close()

	var vsrs_check: Dictionary = _RtsCommandJournal.validate_snapshot_bytes(vsrs_bytes)
	if not bool(vsrs_check.get("ok", false)):
		return vsrs_check

	var f_arr: Array[String] = []
	var mf_raw = meta.get("factions", [])
	if mf_raw is Array:
		for fv in (mf_raw as Array):
			f_arr.append(str(fv))
	var map_p: String = str(meta.get("map_path", ""))
	var init_cfg: Dictionary = _build_init_cfg_from_meta(meta)
	var saved_auto: bool = bool(meta.get("autopilot", false))

	set_autopilot_enabled(saved_auto)
	rebuild_match_rig(f_arr, map_p, init_cfg)
	var res: Dictionary = restore_snapshot_bytes(vsrs_bytes)
	if not bool(res.get("ok", false)):
		return res
	if lobby != null and is_instance_valid(lobby):
		lobby.visible = false
	return {
		"ok": true,
		"sim_tick": int(sim.sim_tick),
		"lockstep_hash": _hash_hex(sim.compute_sim_lockstep_hash()),
	}


func play_saved_replay(stem: String) -> Dictionary:
	if not _is_valid_replay_stem(stem):
		return {"ok": false, "error": "Invalid replay stem"}
	var meta: Dictionary = _read_replay_meta(stem)
	if not bool(meta.get("ok", false)):
		return meta
	var mv: Dictionary = _validate_replay_meta(meta)
	if not bool(mv.get("ok", false)):
		return mv
	var clean_stem: String = str(meta["stem"])
	var abs_dir: String = str(meta["_abs_dir"])
	var vsrj_path: String = abs_dir.path_join(clean_stem + ".vsrj")
	if not FileAccess.file_exists(vsrj_path):
		return {"ok": false, "error": "Missing VSRJ file: %s" % vsrj_path}
	var f_vsrj := FileAccess.open(vsrj_path, FileAccess.READ)
	if f_vsrj == null:
		return {"ok": false, "error": "Failed to open VSRJ file: %s" % vsrj_path}
	var vsrj_len: int = f_vsrj.get_length()
	if vsrj_len < 4 or vsrj_len > MAX_REPLAY_BINARY_BYTES:
		f_vsrj.close()
		return {"ok": false, "error": "VSRJ file size out of range: %d" % vsrj_len}
	var vsrj_bytes: PackedByteArray = f_vsrj.get_buffer(vsrj_len)
	f_vsrj.close()

	var jres: Dictionary = _RtsCommandJournal.decode_journal(vsrj_bytes)
	if not bool(jres.get("ok", false)):
		return {"ok": false, "error": "VSRJ decode failed: %s" % str(jres.get("error", "corrupt"))}

	var f_arr: Array[String] = []
	var mf_raw = meta.get("factions", [])
	if mf_raw is Array:
		for fv in (mf_raw as Array):
			f_arr.append(str(fv))
	var map_p: String = str(meta.get("map_path", ""))
	var init_cfg: Dictionary = _build_init_cfg_from_meta(meta)

	# Disable live AI emission BEFORE rebuilding & entering strict replay mode
	set_autopilot_enabled(false)
	rebuild_match_rig(f_arr, map_p, init_cfg)
	_build_mode = false
	_dragging_box = false
	_panning = false
	_pending_order_mode = ""
	if hud != null:
		hud._mm_dragging = false
		hud.show_box_select = false
	if sim.journal == null:
		sim.journal = _RtsCommandJournal.new()
	sim.journal.clear()
	for cmd in (jres.get("commands", []) as Array):
		sim.journal.record(cmd)
	sim.journal.final_tick = int(jres.get("final_tick", 0))
	sim.journal.final_hash_i64 = int(jres.get("final_hash_i64", 0))
	sim.set_replay_mode(true)
	_replay_target_tick = int(meta.get("sim_tick", jres.get("final_tick", 0)))
	if hud != null:
		var empty_hud_items: Array[Dictionary] = []
		hud.update_hud_state(sim, autopilot_enabled, _replay_target_tick)
		hud.update_hud_units(empty_hud_items, sim.get_victory_state())
	if lobby != null and is_instance_valid(lobby):
		lobby.visible = false
	return {
		"ok": true,
		"target_tick": _replay_target_tick,
		"expected_hash": str(meta.get("lockstep_hash", "")),
	}


func save_snapshot_and_journal() -> Dictionary:
	if sim == null:
		return {"ok": false}
	_last_snapshot_bytes = _RtsCommandJournal.encode_snapshot(sim, terrain)
	if sim.journal == null:
		sim.journal = _RtsCommandJournal.new()
	_last_journal_bytes = sim.journal.encode_journal(sim.sim_tick, sim.compute_sim_lockstep_hash())
	return {
		"ok": not _last_snapshot_bytes.is_empty(),
		"snapshot_bytes": _last_snapshot_bytes.size(),
		"journal_bytes": _last_journal_bytes.size(),
		"sim_tick": sim.sim_tick,
	}


func _post_restore_or_restart_sync(replay_carves: bool, saved_wet_mask: PackedByteArray = PackedByteArray()) -> void:
	if terrain != null and sim != null and sim.flow != null:
		terrain.water_level_q10 = sim.flow.water_level_q10
		terrain.water_level_z = float(terrain.water_level_q10) / 1024.0
		if terrain.get("wreck_mask") is PackedByteArray:
			(terrain.get("wreck_mask") as PackedByteArray).fill(0)
		terrain.heights_q10 = sim.flow.vert_h_q10.duplicate()
		if terrain.has_method("_sync_float_from_q10"):
			terrain.call("_sync_float_from_q10")
		var gw_t: int = int(terrain.get("grid_w"))
		var gd_t: int = int(terrain.get("grid_d"))
		if saved_wet_mask.size() == gw_t * gd_t:
			terrain.wet_mask = saved_wet_mask.duplicate()
		elif terrain.has_method("recompute_river_wet_mask"):
			terrain.call("recompute_river_wet_mask", false)
		terrain._terrain_ver = int(terrain.get("_terrain_ver")) + 1
		if terrain.has_method("invalidate_hero_blocker"):
			terrain.call("invalidate_hero_blocker")
		if terrain.has_method("_rebuild_rg_cache_full"):
			terrain.call("_rebuild_rg_cache_full")
		if bool(terrain.get("_clipmap_mode")):
			terrain.set("_height_dirty", true)
		elif terrain.has_method("_sync_gpu_height_texture"):
			terrain.call("_sync_gpu_height_texture")

	if hud != null:
		hud.refresh_minimap()

	_last_entities = sim.build_batch_entities() if sim != null else []

	if replay_carves and sim != null and rig != null:
		var ent_by_id: Dictionary = {}
		for ent in _last_entities:
			ent_by_id[str(ent.get("id", ""))] = ent
		for ch in sim.carve_history:
			var cid: String = str(ch.get("entity_id", ""))
			if ent_by_id.has(cid):
				_ensure_asset_registered(str(ent_by_id[cid].get("asset_id", "")))
				var cpos := Vector3(
					float(int(ch["x_q10"])) / 1024.0,
					float(int(ch["y_q10"])) / 1024.0,
					float(int(ch["z_q10"])) / 1024.0
				)
				rig.carve_entity_sphere(
					ent_by_id[cid],
					cpos,
					float(int(ch["r_q10"])) / 1024.0,
					{"register_cover_on_rest": false, "enable_structural_bfs": true}
				)

	if env != null and is_instance_valid(env) and env.has_method("clear_runtime_fx"):
		env.call("clear_runtime_fx", terrain)
	var vfx_dir = rig.get_vfx_director() if (rig != null and rig.has_method("get_vfx_director")) else null
	if vfx_dir != null and vfx_dir.has_method("clear"):
		vfx_dir.call("clear")
	if fow != null and sim != null:
		fow.reset_shroud()
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(1.0)
	if light_pool != null:
		light_pool.clear()
	_reset_v157_fx_state()
	if sim != null:
		sim.pending_vfx_events.clear()
		sim.pending_carve_events.clear()
		sim.pending_env_events.clear()
		sim.pending_audio_events.clear()
	if rig != null:
		rig.clear_build_grid()
	_build_mode = false
	_pending_order_mode = ""
	_replay_target_tick = 0
	if sim != null:
		sim.set_replay_mode(false)
	if hud != null:
		hud.set_build_mode(false)
		hud.update_hud_state(sim, autopilot_enabled, _replay_target_tick)


func restore_snapshot_bytes(bytes: PackedByteArray) -> Dictionary:
	if sim == null or bytes.is_empty():
		return {"ok": false, "error": "No snapshot bytes"}
	var res: Dictionary = _RtsCommandJournal.decode_snapshot(sim, bytes, terrain)
	if not bool(res.get("ok", false)):
		return res
	if rig != null and is_instance_valid(rig):
		var dm = rig.get("_destructible")
		if dm != null:
			dm.call("clear")
	sim.autopilot_enabled = autopilot_enabled
	var saved_wet: PackedByteArray = res.get("saved_wet_mask", PackedByteArray())
	_post_restore_or_restart_sync(true, saved_wet)
	return res


func _restart_match() -> void:
	if rig != null and is_instance_valid(rig):
		var dm = rig.get("_destructible")
		if dm != null:
			dm.call("clear")
	var saved_wet := PackedByteArray()
	var map_meta_r: Dictionary = {}
	var f_arr_r: Array[String] = []
	if terrain != null and not _map_path.is_empty():
		var lr: Dictionary = terrain.load_map(_map_path)
		if lr.get("map", {}) is Dictionary:
			map_meta_r = lr.get("map", {})
		if terrain.get("wet_mask") is PackedByteArray:
			saved_wet = (terrain.get("wet_mask") as PackedByteArray).duplicate()
		if sim != null:
			var m_cfg_r: Dictionary = {}
			if not match_factions.is_empty():
				for f_id in match_factions:
					f_arr_r.append(str(f_id))
				m_cfg_r["factions"] = f_arr_r
			sim.init_sim(_sdk_dir, terrain, map_meta_r, m_cfg_r)
			if sim.journal == null:
				sim.journal = _RtsCommandJournal.new()
			else:
				sim.journal.clear()
			sim.set_replay_mode(false)
			sim.autopilot_enabled = autopilot_enabled
	_post_restore_or_restart_sync(false, saved_wet)
	if atmosphere == null:
		atmosphere = _RtsAtmosphereDirector.new()
	var atmo_cfg_r: Dictionary = atmosphere.configure_from_map(map_meta_r, _resolve_is_legacy_factions(f_arr_r))
	if env != null and env.has_method("set_grass_config"):
		env.call("set_grass_config", bool(atmo_cfg_r["grass"]), float(atmo_cfg_r["grass_density"]), atmo_cfg_r["grass_wind_dir"], bool(atmo_cfg_r["grass_occludes_outline"]))


func _physics_process(delta: float) -> void:
	if sim == null:
		return
	if sim.replay_mode and _replay_target_tick > 0 and sim.sim_tick >= _replay_target_tick:
		return
	var dt_units: int = clampi(int(round(delta * float(_RtsUnitSim.LCM_UNITS_PER_SEC))), 1, 720)
	if sim.replay_mode and _replay_target_tick > 0:
		sim._accum_units += dt_units
		while sim._accum_units >= _RtsUnitSim.FIXED_TICK_UNITS and sim.sim_tick < _replay_target_tick:
			sim._accum_units -= _RtsUnitSim.FIXED_TICK_UNITS
			sim.step_fixed_tick()
	else:
		sim.step_fixed_units(dt_units)
	if fow != null:
		fow.set_vision_masks(sim.get_explored_mask(0), sim.get_vis_mask(0))
		fow.commit_texture(minf(delta, 0.05))


func _clamp_light_radius_to_fow(pos_vs: Vector3, max_r: float) -> float:
	return _RtsHeroLightPool.clamp_radius_to_fow(pos_vs, max_r, fow)


func _apply_visual_secondary_kinematics(dt_clamped: float, inv_q10: float) -> void:
	if sim == null or _last_entities.is_empty():
		return
	var ent_by_id: Dictionary = {}
	for ent in _last_entities:
		var eid: String = str(ent.get("id", ""))
		if not eid.is_empty() and eid != "__blueprint_preview":
			ent_by_id[eid] = ent
	var dt_kin: float = maxf(dt_clamped, 0.016)
	var alpha: float = 1.0 - exp(-dt_clamped * 11.0)
	var max_tilt_deg: float = float(_v157_fx_telemetry.get("max_visual_tilt_deg", 0.0))
	for u in sim.units:
		if not bool(u["alive"]) or bool(u["is_static_building"]):
			continue
		var id_s: String = str(u["id"])
		if not ent_by_id.has(id_s):
			continue
		var ent: Dictionary = ent_by_id[id_s]
		var uid_i: int = int(u["uid"])
		var vx_vox: float = float(int(u["vx_q10"])) * (60.0 / 1024.0)
		var vy_vox: float = float(int(u["vy_q10"])) * (60.0 / 1024.0)
		var yaw_rad: float = float(int(u["yaw_bam"])) * (TAU / 4096.0)
		var prev: Dictionary = _prev_unit_vis_state.get(uid_i, {})
		if not prev.has("kin_vx_vox"):
			prev["kin_vx_vox"] = vx_vox
			prev["kin_vy_vox"] = vy_vox
			prev["prev_yaw_rad"] = yaw_rad
			prev["vis_pitch"] = 0.0
			prev["vis_roll"] = 0.0
		var prev_vx: float = float(prev["kin_vx_vox"])
		var prev_vy: float = float(prev["kin_vy_vox"])
		var prev_yaw_rad: float = float(prev["prev_yaw_rad"])
		var a_fwd: float = ((vx_vox - prev_vx) * (-sin(yaw_rad)) + (vy_vox - prev_vy) * cos(yaw_rad)) / dt_kin
		var omega: float = angle_difference(prev_yaw_rad, yaw_rad) / dt_kin
		var spd_max: float = maxf(1.0, float(int(u.get("speed_q10", 32768))) * inv_q10)
		var spd_norm: float = clampf(Vector2(vx_vox, vy_vox).length() / spd_max, 0.0, 1.0)
		var dom: int = int(u.get("domain", 0))
		var tgt_p: float = 0.0
		var tgt_r: float = 0.0
		if dom == 2:
			tgt_p = clampf(spd_norm * deg_to_rad(3.8) + a_fwd * 0.0008, -deg_to_rad(4.5), deg_to_rad(5.2))
			tgt_r = clampf(-omega * 0.14, -deg_to_rad(7.2), deg_to_rad(7.2))
		else:
			tgt_p = clampf(-a_fwd * 0.0012, -deg_to_rad(3.2), deg_to_rad(3.2))
			tgt_r = clampf(omega * spd_norm * 0.045, -deg_to_rad(2.2), deg_to_rad(2.2))
		var vis_pitch: float = lerpf(float(prev["vis_pitch"]), tgt_p, alpha)
		var vis_roll: float = lerpf(float(prev["vis_roll"]), tgt_r, alpha)
		if absf(vis_pitch) < 1e-4:
			vis_pitch = 0.0
		if absf(vis_roll) < 1e-4:
			vis_roll = 0.0
		prev["kin_vx_vox"] = vx_vox
		prev["kin_vy_vox"] = vy_vox
		prev["prev_yaw_rad"] = yaw_rad
		prev["vis_pitch"] = vis_pitch
		prev["vis_roll"] = vis_roll
		_prev_unit_vis_state[uid_i] = prev
		var base_p: float = float(int(u["tilt_pitch_bam"])) * (TAU / 4096.0)
		var base_r: float = float(int(u["tilt_roll_bam"])) * (TAU / 4096.0)
		var clamped_pr: Vector2 = Vector2(base_p + vis_pitch, base_r + vis_roll).limit_length(MAX_OPRT8_RAD)
		var total_p: float = clamped_pr.x
		var total_r: float = clamped_pr.y
		if absf(vis_pitch) > 1e-5 or absf(vis_roll) > 1e-5 or Vector2(base_p, base_r).length() > MAX_OPRT8_RAD:
			var q_yaw_v := Quaternion(Vector3(0.0, 0.0, 1.0), yaw_rad)
			var v_mag: float = clamped_pr.length()
			var q_tilt_v: Quaternion = Quaternion(Vector3(total_p / v_mag, total_r / v_mag, 0.0), v_mag) if v_mag >= 1e-7 else Quaternion.IDENTITY
			ent["quat_vs"] = (q_yaw_v * q_tilt_v).normalized()
		max_tilt_deg = maxf(max_tilt_deg, rad_to_deg(clamped_pr.length()))
	_v157_fx_telemetry["max_visual_tilt_deg"] = max_tilt_deg


func _step_tiered_damage_vfx(dt_clamped: float, icon_melt_u: float, inv_q10: float) -> void:
	if sim == null or env == null or icon_melt_u >= 0.5:
		return
	var budget_left: int = 12
	for u in sim.units:
		if not bool(u["alive"]):
			continue
		var dmg: float = clampf(1.0 - float(int(u["hp_q10"])) / maxf(1.0, float(int(u["max_hp_q10"]))), 0.0, 1.0)
		if dmg < 0.35:
			continue
		var ux_q10: int = int(u["x_q10"])
		var uy_q10: int = int(u["y_q10"])
		if not sim.is_world_visible_q10(0, ux_q10, uy_q10):
			_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1
			continue
		var uid_i: int = int(u["uid"])
		var prev: Dictionary = _prev_unit_vis_state.get(uid_i, {})
		var dmg_cd: float = maxf(0.0, float(prev.get("dmg_cd", 0.0)) - dt_clamped)
		var is_bld: bool = bool(u["is_static_building"])
		var p3 := Vector3(float(ux_q10) * inv_q10, float(uy_q10) * inv_q10, float(int(u["z_q10"])) * inv_q10)
		if is_bld and dmg >= 0.70 and light_pool != null:
			light_pool.push_preset("damage_fire", p3 + Vector3(0.0, 0.0, 10.0), {"dedup_key": "dmg_bld_%d" % uid_i})
		if dmg_cd <= 0.0 and budget_left > 0:
			if dmg >= 0.65:
				var smoke_cnt: int = mini(2 if is_bld else 1, budget_left)
				env.call("spawn_particles", {
					"count": smoke_cnt,
					"pos_vs": p3 + Vector3(0.0, 0.0, 8.0 if is_bld else 5.0),
					"speed": 14.0,
					"spread_z": 22.0,
					"life": 1.25,
					"size": 2 if is_bld else 1,
					"buoyant_smoke": true,
					"color": Color(0.22, 0.23, 0.26),
				})
				budget_left -= smoke_cnt
				_v157_fx_telemetry["damage_fx_spawned"] = int(_v157_fx_telemetry["damage_fx_spawned"]) + smoke_cnt
				if budget_left > 0:
					env.call("spawn_particles", {
						"count": 1,
						"pos_vs": p3 + Vector3(0.0, 0.0, 8.0 if is_bld else 5.0),
						"speed": 28.0,
						"spread_z": 24.0,
						"life": 0.55,
						"size": 1,
						"emissive_spark": true,
						"color": Color(1.0, 0.66, 0.20),
					})
					budget_left -= 1
					_v157_fx_telemetry["damage_fx_spawned"] = int(_v157_fx_telemetry["damage_fx_spawned"]) + 1
				dmg_cd = 0.28
			else:
				env.call("spawn_particles", {
					"count": 1,
					"pos_vs": p3 + Vector3(0.0, 0.0, 7.0 if is_bld else 4.5),
					"speed": 10.0,
					"spread_z": 16.0,
					"life": 0.95,
					"size": 1,
					"buoyant_smoke": true,
					"color": Color(0.56, 0.58, 0.60),
				})
				budget_left -= 1
				_v157_fx_telemetry["damage_fx_spawned"] = int(_v157_fx_telemetry["damage_fx_spawned"]) + 1
				dmg_cd = 0.55
		prev["dmg_cd"] = dmg_cd
		_prev_unit_vis_state[uid_i] = prev


func _step_unit_dust_and_deaths(dt_clamped: float, icon_melt_u: float, inv_q10: float) -> void:
	if sim == null:
		return
	var sim_advanced: bool = int(sim.sim_tick) > _prev_fx_sim_tick
	var can_spawn_fx: bool = (env != null and atmosphere != null and icon_melt_u < 0.5)
	var dust_budget_left: int = 16
	var water_z: float = float(terrain.water_level_q10) * inv_q10 if terrain != null else -1e9
	for u in sim.units:
		var uid_i: int = int(u["uid"])
		var alive_now: bool = bool(u["alive"])
		var is_bld: bool = bool(u["is_static_building"])
		var aid_u: String = str(u["asset_id"])
		var ux_q10: int = int(u["x_q10"])
		var uy_q10: int = int(u["y_q10"])
		var uz_q10: int = int(u["z_q10"])
		var p3 := Vector3(float(ux_q10) * inv_q10, float(uy_q10) * inv_q10, float(uz_q10) * inv_q10)
		var vx_vox: float = float(int(u["vx_q10"])) * (60.0 / 1024.0)
		var vy_vox: float = float(int(u["vy_q10"])) * (60.0 / 1024.0)
		var anim_step: int = int(u.get("anim_tick", 0)) / 7
		var prev: Dictionary = _prev_unit_vis_state.get(uid_i, {})
		var dust_cd: float = maxf(0.0, float(prev.get("dust_cd", 0.0)) - dt_clamped)

		# Authoritative actual-death guard (scan sim.units directly, never FOW-filtered render array!)
		if prev.has("alive") and bool(prev["alive"]) == true and (not alive_now) and int(u["hp_q10"]) <= 0 and sim_advanced:
			if sim.is_world_visible_q10(0, ux_q10, uy_q10):
				if can_spawn_fx:
					_ensure_asset_registered(aid_u)
					env.call("spawn_particles", {
						"count": 26 if is_bld else 18,
						"pos_vs": p3 + Vector3(0.0, 0.0, 6.0),
						"speed": 46.0,
						"spread_z": 42.0,
						"life": 1.6,
						"size": 2 if is_bld else 1,
						"asset_id": aid_u,
					})
					if is_bld:
						env.call("spawn_particles", {
							"count": 8,
							"pos_vs": p3 + Vector3(0.0, 0.0, 8.0),
							"speed": 18.0,
							"spread_z": 24.0,
							"life": 1.8,
							"size": 2,
							"buoyant_smoke": true,
							"color": Color(0.18, 0.19, 0.22),
						})
					_v157_fx_telemetry["asset_debris_spawned"] = int(_v157_fx_telemetry["asset_debris_spawned"]) + 1
				if light_pool != null and icon_melt_u < 0.5 and (is_bld or aid_u in ["grizzly", "vg_grizzly", "vg_howitzer", "vg_siege_mech", "sy_aegis_walker", "mech_walker"]):
					light_pool.push_preset("burning_wreck", p3 + Vector3(0.0, 0.0, 8.0), {"radius": 48.0 if is_bld else 34.0, "intensity": 1.45 if is_bld else 1.15})
			elif can_spawn_fx or (light_pool != null and icon_melt_u < 0.5):
				_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1

		# Soil-coupled interactive dust / spray (buoyant_smoke: true, capped <= 16 particles/frame)
		if can_spawn_fx and alive_now and not is_bld:
			var spd_vox: float = Vector2(vx_vox, vy_vox).length()
			var prev_vx: float = float(prev.get("vx_vox", vx_vox))
			var prev_vy: float = float(prev.get("vy_vox", vy_vox))
			var dv_vox: float = Vector2(vx_vox - prev_vx, vy_vox - prev_vy).length()
			var prev_anim_step: int = int(prev.get("anim_step", anim_step))
			var rig_d: Dictionary = sim.faction_db.get_part_rig(aid_u) if sim.faction_db != null else {}
			var etype_d: int = int(rig_d.get("env_emitter_type", -1))
			var is_walker: bool = not str(rig_d.get("legs_part", "")).is_empty()

			var triggered: bool = false
			var base_cnt: int = 0
			var dust_pos := p3 + Vector3(0.0, 0.0, 1.5)
			var dust_vel := Vector3(-vx_vox * 0.20, -vy_vox * 0.20, 0.0)
			var next_cd: float = dust_cd

			if etype_d == 2:
				if not (sim.is_legacy_mode and spd_vox < 1.0) and dust_cd <= 0.0:
					var gh: float = maxf(water_z, float(sim.flow.sample_terrain_z_q10(ux_q10, uy_q10)) * inv_q10)
					triggered = true
					base_cnt = 3
					dust_pos = Vector3(p3.x, p3.y, gh + 2.0)
					dust_vel = Vector3.ZERO
					next_cd = 0.22
			elif is_walker:
				if spd_vox >= 1.0 and anim_step != prev_anim_step:
					triggered = true
					base_cnt = 3
					dust_vel = Vector3(-vx_vox * 0.15, -vy_vox * 0.15, 0.0)
					next_cd = 0.18
			elif dv_vox >= 10.0 or (spd_vox >= 14.0 and dust_cd <= 0.0):
				triggered = true
				base_cnt = 4 if dv_vox >= 10.0 else 2
				next_cd = 0.16

			if triggered:
				if not sim.is_world_visible_q10(0, ux_q10, uy_q10):
					_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1
					dust_cd = next_cd
				else:
					var soil: Dictionary = atmosphere.sample_soil_dust_profile(terrain, sim, p3.x, p3.y)
					if bool(soil["suppressed"]):
						_v157_fx_telemetry["road_dust_suppressed"] = int(_v157_fx_telemetry["road_dust_suppressed"]) + 1
						dust_cd = next_cd
					elif dust_budget_left > 0:
						var cnt: int = base_cnt
						if int(u.get("cargo_i64", 0)) > 0:
							cnt = maxi(cnt, int(ceil(float(cnt) * 1.25)))
						cnt = mini(cnt, dust_budget_left)
						env.call("spawn_particles", {
							"count": cnt,
							"pos_vs": dust_pos,
							"vel_vs": dust_vel,
							"speed": float(soil["speed"]),
							"spread_z": float(soil["spread_z"]),
							"life": float(soil["life"]),
							"size": int(soil["size"]),
							"buoyant_smoke": true,
							"color": soil["color"],
						})
						dust_budget_left -= cnt
						_v157_fx_telemetry["soil_dust_spawned"] = int(_v157_fx_telemetry["soil_dust_spawned"]) + cnt
						dust_cd = next_cd

		prev["alive"] = alive_now
		prev["asset_id"] = aid_u
		prev["is_static_building"] = is_bld
		prev["x_q10"] = ux_q10
		prev["y_q10"] = uy_q10
		prev["z_q10"] = uz_q10
		prev["vx_vox"] = vx_vox
		prev["vy_vox"] = vy_vox
		prev["anim_step"] = anim_step
		prev["dust_cd"] = dust_cd
		_prev_unit_vis_state[uid_i] = prev
	_prev_fx_sim_tick = int(sim.sim_tick)


func _process(delta: float) -> void:
	if rig == null or sim == null:
		return
	var inv_q10: float = 1.0 / 1024.0
	var dt_clamped: float = minf(delta, 0.05)
	var icon_melt_raw: Variant = rig.batch.get("icon_melt_u") if (rig != null and rig.batch != null) else 0.0
	var icon_melt_u: float = float(icon_melt_raw) if icon_melt_raw != null else 0.0
	_last_entities = sim.build_batch_entities()
	if asset_loader != null:
		asset_loader.call("update_tech_staging", sim)
		asset_loader.call("step_streaming_budget", 2)
		for ent_reg in _last_entities:
			_ensure_asset_registered(str(ent_reg.get("asset_id", "")))

	# Rebind active destructible clones so carved volumes remain visible across frames!
	var dm = rig.get("_destructible")
	if dm != null:
		for ent in _last_entities:
			var cid_r: String = str(ent.get("id", ""))
			if not cid_r.is_empty() and bool(dm.call("is_cloned", cid_r)):
				ent["base_asset_id"] = ent["asset_id"]
				ent["asset_id"] = "__destr_" + cid_r

	# Push FOW-tagged continuous tread/wake/downdraft emitters strictly on render thread (data-driven via part_rig)
	if env != null and sim.faction_db != null:
		for u in sim.units:
			if not bool(u["alive"]) or bool(u["is_static_building"]):
				continue
			var team_s: String = str(u["team"])
			var ux_q10: int = int(u["x_q10"])
			var uy_q10: int = int(u["y_q10"])
			if int(u["faction"]) != 0 and not sim.is_world_visible_q10(0, ux_q10, uy_q10):
				_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1
				continue
			var aid_e: String = str(u["asset_id"])
			var rig_e: Dictionary = sim.faction_db.get_part_rig(aid_e)
			if not rig_e.has("env_emitter_type"):
				continue
			var etype: int = int(rig_e["env_emitter_type"])
			var erad: float = float(int(rig_e.get("env_emitter_radius_q10", 9216))) * inv_q10
			var htw: float = float(rig_e.get("half_track_w", 9.0))
			var vx_q10: int = int(u["vx_q10"])
			var vy_q10: int = int(u["vy_q10"])
			var p3 := Vector3(float(ux_q10) * inv_q10, float(uy_q10) * inv_q10, float(int(u["z_q10"])) * inv_q10)
			if etype == 2:
				env.call("push_emitter", {
					"id": str(u["id"]) + "_dw", "pos_vs": Vector3(p3.x, p3.y, 0.0),
					"radius": erad, "dir_xy": Vector2.ZERO, "strength": 1.0, "type": 2, "fow_team": team_s,
				})
			elif etype == 1 and (vx_q10 != 0 or vy_q10 != 0) and int(u["layer_id"]) == 0:
				var dir_wk := Vector2(float(vx_q10), float(vy_q10)).normalized()
				var spd_vox_wk: float = Vector2(float(vx_q10), float(vy_q10)).length() * (60.0 / 1024.0)
				var max_spd_wk: float = maxf(1.0, float(int(u.get("speed_q10", 32768))) * inv_q10)
				var spd_norm: float = clampf(spd_vox_wk / max_spd_wk, 0.0, 1.0)
				env.call("push_emitter", {
					"id": str(u["id"]) + "_wk", "pos_vs": p3,
					"radius": erad, "dir_xy": dir_wk,
					"strength": clampf(spd_norm, 0.45, 1.0), "type": 1, "fow_team": team_s,
				})
				_v157_fx_telemetry["wake_emitters_pushed"] = int(_v157_fx_telemetry["wake_emitters_pushed"]) + 1
			elif etype == 0 and (vx_q10 != 0 or vy_q10 != 0) and int(u["layer_id"]) == 0:
				var dir_tr := Vector2(float(vx_q10), float(vy_q10)).normalized()
				env.call("push_emitter", {
					"id": str(u["id"]) + "_tr", "pos_vs": p3,
					"radius": erad, "dir_xy": dir_tr,
					"strength": 1.0, "type": 0, "half_track_w": htw, "fow_team": team_s,
				})
				_v157_fx_telemetry["tread_emitters_pushed"] = int(_v157_fx_telemetry["tread_emitters_pushed"]) + 1
				(_v157_fx_telemetry["last_half_track_w_by_asset"] as Dictionary)[aid_e] = htw

	# Drain one-way VFX, carve, env, and audio queues strictly inside `_process()`!
	var vfx_dir = rig.get_vfx_director() if rig.has_method("get_vfx_director") else null
	for ev in sim.drain_pending_vfx_events():
		var kind: String = str(ev.get("kind", ""))
		if kind == "fire" and (vfx_dir != null or light_pool != null):
			var snap: Dictionary = ev["shooter_snapshot"]
			var aid_s: String = str(snap.get("asset_id", ""))
			_ensure_asset_registered(aid_s)
			var sock: Dictionary = rig.batch.get_socket_world_vs(aid_s, snap, str(ev.get("socket_id", "muzzle_0")))
			var start_vs: Vector3 = sock.get("world_pos_vs", snap.get("pos_vs", Vector3.ZERO))
			var end_vs := Vector3(float(int(ev["end_x_q10"])) * inv_q10, float(int(ev["end_y_q10"])) * inv_q10, float(int(ev["end_z_q10"])) * inv_q10)
			if vfx_dir != null:
				vfx_dir.call("spawn_muzzle_flash", start_vs, Color(1.0, 0.84, 0.44), 6.0, 2.0, 0.08)
				vfx_dir.call("spawn_beam", start_vs, end_vs, Color(0.28, 0.92, 1.0) if int(ev["faction"]) == 0 else Color(1.0, 0.36, 0.22), 2.4, 2.2, 0.14, 12.0)
			if light_pool != null and sim.is_world_visible_q10(0, int(round(start_vs.x * 1024.0)), int(round(start_vs.y * 1024.0))):
				light_pool.push_preset("muzzle_flash", start_vs + Vector3(0.0, 0.0, 2.0))
		elif kind == "shockwave":
			var sx_q10: int = int(ev["x_q10"]); var sy_q10: int = int(ev["y_q10"])
			if sim.is_world_visible_q10(0, sx_q10, sy_q10):
				var p_sw := Vector3(float(sx_q10) * inv_q10, float(sy_q10) * inv_q10, float(int(ev["z_q10"])) * inv_q10)
				if vfx_dir != null:
					vfx_dir.call("spawn_shockwave", p_sw, float(int(ev["radius_q10"])) * inv_q10, Color(1.0, 0.65, 0.26), 0.24, 1.5, 0.36)
				if light_pool != null:
					light_pool.push_preset("artillery_blast", p_sw + Vector3(0.0, 0.0, 8.0), {"radius": maxf(44.0, float(int(ev["radius_q10"])) * inv_q10 * 1.4)})
		elif kind == "projectile_trail":
			var px_q10: int = int(ev["x_q10"]); var py_q10: int = int(ev["y_q10"])
			var proj_vis: bool = sim.is_world_visible_q10(0, px_q10, py_q10)
			if int(ev.get("faction", 0)) == 0 or proj_vis:
				var p_cur := Vector3(float(px_q10) * inv_q10, float(py_q10) * inv_q10, float(int(ev["z_q10"])) * inv_q10)
				if vfx_dir != null:
					var p_prev := Vector3(float(int(ev["prev_x_q10"])) * inv_q10, float(int(ev["prev_y_q10"])) * inv_q10, float(int(ev["prev_z_q10"])) * inv_q10)
					var p_col := Color(1.0, 0.72, 0.24) if int(ev.get("proj_kind", 1)) == 1 else Color(0.92, 0.96, 1.0)
					vfx_dir.call("spawn_beam", p_prev, p_cur, p_col, 2.0, 2.0, 0.09, 6.0)
				if light_pool != null and proj_vis:
					light_pool.push_preset("projectile_glow", p_cur, {"color": Vector3(1.0, 0.72, 0.24) if int(ev.get("proj_kind", 1)) == 1 else Vector3(0.85, 0.92, 1.0), "dedup_key": "proj_%d_%d" % [int(ev.get("faction", 0)), int(ev.get("proj_kind", 1))]})
		elif kind in ["emp_pulse", "overcharge", "repair_pulse", "smoke_screen"]:
			var ax_q10: int = int(ev["x_q10"]); var ay_q10: int = int(ev["y_q10"])
			var ab_vis: bool = sim.is_world_visible_q10(0, ax_q10, ay_q10)
			if int(ev.get("faction", 0)) == 0 or ab_vis:
				var p_ab := Vector3(float(ax_q10) * inv_q10, float(ay_q10) * inv_q10, float(int(ev["z_q10"])) * inv_q10)
				var rad_ab: float = float(int(ev.get("radius_q10", 65536))) * inv_q10
				if vfx_dir != null:
					if kind == "smoke_screen":
						vfx_dir.call("spawn_smoke_plume", p_ab, rad_ab, Color(0.46, 0.49, 0.54), 1.6, 0.76)
					elif kind == "emp_pulse":
						vfx_dir.call("spawn_shield_pulse", p_ab, rad_ab, Color(0.26, 0.84, 1.0), 1.8, 0.45, 11.0)
					elif kind == "overcharge":
						vfx_dir.call("spawn_shield_pulse", p_ab, rad_ab, Color(1.0, 0.76, 0.22), 1.7, 0.40, 10.0)
					else:
						vfx_dir.call("spawn_shield_pulse", p_ab, rad_ab, Color(0.28, 0.96, 0.56), 1.5, 0.42, 8.0)
				if light_pool != null and kind != "smoke_screen" and ab_vis:
					light_pool.push_preset(kind, p_ab + Vector3(0.0, 0.0, 10.0), {"radius": clampf(rad_ab, 36.0, 68.0)})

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
				_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1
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
					var c_soil_col := Color(0.55, 0.46, 0.34)
					if atmosphere != null:
						var c_soil: Dictionary = atmosphere.sample_soil_dust_profile(terrain, sim, ep.x, ep.y)
						c_soil_col = c_soil.get("color", c_soil_col)
					env.call("spawn_particles", {
						"count": 14, "pos_vs": ep + Vector3(0.0, 0.0, 2.5),
						"speed": 38.0, "spread_z": 36.0, "life": 1.3, "size": 1,
						"buoyant_smoke": false, "emissive_spark": false, "color": c_soil_col,
					})
				else:
					_v157_fx_telemetry["fow_blocked_fx"] = int(_v157_fx_telemetry["fow_blocked_fx"]) + 1
			elif ek == "tank_wreck":
				if env.has_method("spawn_detached_part"):
					var wreck_aid: String = str(eev.get("asset_id", "grizzly"))
					_ensure_asset_registered(wreck_aid)
					env.call("spawn_detached_part", {
						"id": str(eev["id"]) + "_turret_debris",
						"asset_id": wreck_aid,
						"part_id": str(eev.get("part_id", "grizzly-turret")),
						"pos_vs": ep + Vector3(0, 0, 8), "vel_vs": Vector3(14.0, -10.0, 32.0), "ang_vel_vs": Vector3(3.0, -2.0, 2.5),
						"damage_level": 1.0, "register_cover_on_rest": false,
					})

	if audio_bus != null:
		audio_bus.call("drain_and_play", sim, _cam_center, _cam_yaw, rig)

	# Build-grid preview strictly via integer `sim.is_build_cell_valid_q10()` (zero float passability!)
	if _build_mode:
		var gx_snap: int = int(floor(_cursor_world_vs.x / 16.0)) * 16 - 48
		var gy_snap: int = int(floor(_cursor_world_vs.y / 16.0)) * 16 - 48
		var grid_o := Vector2(float(gx_snap), float(gy_snap))
		var mask_bits := PackedInt32Array([0, 0, 0, 0])
		for gy in range(6):
			for gx in range(6):
				var cx_q10: int = (gx_snap + gx * 16 + 8) << 10
				var cy_q10: int = (gy_snap + gy * 16 + 8) << 10
				if sim.is_build_cell_valid_q10(cx_q10, cy_q10):
					var bi: int = gy * 6 + gx
					mask_bits[bi >> 5] |= (1 << (bi & 31))
		rig.set_build_grid(grid_o, 6, 6, 16.0, mask_bits)
		var bp_x: int = (gx_snap + 48) << 10
		var bp_y: int = (gy_snap + 48) << 10
		var bp_spec: Dictionary = sim.faction_db.get_building_spec_by_code(sim.get_faction_archetype(0), _selected_build_code) if sim.faction_db != null else {}
		var bp_half: int = int(bp_spec.get("footprint_half_q10", 40960))
		var all_ok: bool = sim.is_build_footprint_valid_q10(bp_x, bp_y, bp_half)
		var bp_aid: String = str(bp_spec.get("asset_id", "power_factory"))
		_ensure_asset_registered(bp_aid)
		_last_entities.append({
			"id": "__blueprint_preview", "asset_id": bp_aid,
			"pos_vs": Vector3(float(bp_x) * inv_q10, float(bp_y) * inv_q10, float(sim.flow.sample_terrain_z_q10(bp_x, bp_y)) * inv_q10),
			"quat_vs": Quaternion.IDENTITY, "scale": 0.65, "blueprint_mode": "valid" if all_ok else "invalid",
		})

	_step_unit_dust_and_deaths(dt_clamped, icon_melt_u, inv_q10)
	_step_tiered_damage_vfx(dt_clamped, icon_melt_u, inv_q10)
	_apply_visual_secondary_kinematics(dt_clamped, inv_q10)

	# Step priority hero shadow light pool (FOW-gated, OPRT-safe at 9/9 zoom)
	var frame_lighting: Dictionary = lighting.duplicate(false)
	if light_pool != null:
		var frame_lights: Array[Dictionary] = light_pool.step_and_build(dt_clamped, _cam_center, sim, fow, icon_melt_u)
		if not frame_lights.is_empty():
			frame_lighting["point_lights"] = frame_lights
	if atmosphere != null:
		atmosphere.step_weather_and_mist(dt_clamped, _cam_center, terrain, sim, env, icon_melt_u, frame_lighting)
	rig.set_ground_decals(sim.build_ground_decals())
	rig.render_frame(_last_entities, frame_lighting, dt_clamped)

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
	hud.update_hud_state(sim, autopilot_enabled, _replay_target_tick)
	hud.update_hud_units(hud_items, sim.get_victory_state())

	if debug_overlay != null and debug_overlay.visible:
		var ai_arr: Array = sim.get("ai_factions") if sim.get("ai_factions") is Array else []
		var phases := PackedInt32Array()
		var nf_dbg: int = maxi(ai_arr.size(), int(sim.get("num_factions")))
		for fi in range(nf_dbg):
			var ph: int = int(ai_arr[fi].get("phase")) if fi < ai_arr.size() and ai_arr[fi] != null else 0
			phases.append(ph)
		debug_overlay.set_runtime_status(autopilot_enabled, phases)
		debug_overlay.queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if rig == null or sim == null:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if get_viewport() != null:
			var fo: Control = get_viewport().gui_get_focus_owner()
			if fo is LineEdit or fo is TextEdit:
				return
		var ke := event as InputEventKey
		if ke.keycode == KEY_L:
			toggle_lobby()
			return
		if lobby != null and is_instance_valid(lobby) and lobby.visible:
			if ke.keycode == KEY_ESCAPE:
				lobby.visible = false
			return
		if ke.keycode == KEY_F9:
			if not _last_snapshot_bytes.is_empty():
				restore_snapshot_bytes(_last_snapshot_bytes)
			return
		if sim.replay_mode:
			if ke.keycode == KEY_ESCAPE:
				sim.set_replay_mode(false)
				_replay_target_tick = 0
				_pending_order_mode = ""
				if hud != null:
					hud.update_hud_state(sim, autopilot_enabled, _replay_target_tick)
					hud.update_hud_units(hud._hud_units, sim.get_victory_state())
			return
		if ke.keycode == KEY_B:
			_build_mode = not _build_mode
			if hud != null:
				hud.set_build_mode(_build_mode)
			if not _build_mode:
				rig.clear_build_grid()
		elif ke.keycode == KEY_R:
			_restart_match()
		elif ke.keycode == KEY_A:
			_on_hud_tactical_order("attack_move")
		elif ke.keycode == KEY_P:
			_on_hud_tactical_order("patrol")
		elif ke.keycode == KEY_S:
			_on_hud_tactical_order("stop")
		elif ke.keycode == KEY_H:
			_on_hud_tactical_order("hold_fire")
		elif ke.keycode == KEY_Q:
			_on_hud_ability_requested()
		elif ke.keycode == KEY_F8:
			set_autopilot_enabled(not autopilot_enabled)
		elif ke.keycode == KEY_F5 and not ke.shift_pressed:
			save_snapshot_and_journal()
		elif ke.keycode >= KEY_1 and ke.keycode <= KEY_5:
			sim.select_control_group(ke.keycode - KEY_0)
	elif event is InputEventMouseButton:
		if lobby != null and is_instance_valid(lobby) and lobby.visible:
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_cam_zoom = clampf(_cam_zoom * 1.12, 0.25, 2.5)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_cam_zoom = clampf(_cam_zoom / 1.12, 0.25, 2.5)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = event.pressed
		elif sim.replay_mode:
			return
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if _build_mode and event.pressed:
				var g_b: Vector3 = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))
				# Integer-quantized build coordinates BEFORE entering `sim.apply_command`!
				var bx_q10: int = int(floor(g_b.x / 16.0)) * 16384
				var by_q10: int = int(floor(g_b.y / 16.0)) * 16384
				if sim.apply_command(_RtsCommandJournal.make_command(
					sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_PLACE_BUILDING, PackedInt64Array([_selected_build_code, bx_q10, by_q10])
				)):
					_build_mode = false
					if hud != null:
						hud.set_build_mode(false)
					rig.clear_build_grid()
					if hud != null:
						hud.refresh_minimap()
				return
			if not _pending_order_mode.is_empty() and event.pressed:
				var g_ord: Vector3 = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))
				var ox_q10: int = int(round(g_ord.x * 1024.0))
				var oy_q10: int = int(round(g_ord.y * 1024.0))
				var ctype: int = _RtsCommandJournal.CmdType.CMD_PATROL if _pending_order_mode == "patrol" else _RtsCommandJournal.CmdType.CMD_ATTACK_MOVE
				_issue_unit_order_at_q10(ctype, ox_q10, oy_q10)
				_pending_order_mode = ""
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
			var gx_q10: int = int(round(g_hit.x * 1024.0))
			var gy_q10: int = int(round(g_hit.y * 1024.0))
			if not _pending_order_mode.is_empty():
				var ctype_r: int = _RtsCommandJournal.CmdType.CMD_PATROL if _pending_order_mode == "patrol" else _RtsCommandJournal.CmdType.CMD_ATTACK_MOVE
				_issue_unit_order_at_q10(ctype_r, gx_q10, gy_q10)
				_pending_order_mode = ""
			else:
				var sel_mobile: PackedInt64Array = _selected_friendly_uids(false)
				if not sel_mobile.is_empty():
					# Check if right-clicked near an active resource node -> CMD_HARVEST; otherwise CMD_MOVE
					var hit_node_id: int = -1
					var rn_raw = sim.get("resource_nodes")
					if rn_raw is Array:
						for rn in rn_raw:
							if rn is Dictionary and int(rn.get("remaining_i64", 0)) > 0:
								var dx_n: int = gx_q10 - int(rn.get("x_q10", 0))
								var dy_n: int = gy_q10 - int(rn.get("y_q10", 0))
								if dx_n * dx_n + dy_n * dy_n <= 24576 * 24576:
									hit_node_id = int(rn.get("id", -1))
									break
					if hit_node_id >= 0:
						var args_hv := PackedInt64Array([hit_node_id])
						args_hv.append_array(sel_mobile)
						sim.apply_command(_RtsCommandJournal.make_command(sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_HARVEST, args_hv))
					else:
						_issue_unit_order_at_q10(_RtsCommandJournal.CmdType.CMD_MOVE, gx_q10, gy_q10)
				else:
					var fac_uid: int = _find_friendly_factory_uid()
					if fac_uid >= 0:
						for u in sim.units:
							if int(u["uid"]) == fac_uid and bool(u["selected"]):
								sim.apply_command(_RtsCommandJournal.make_command(
									sim.sim_tick + 1, 0, _RtsCommandJournal.CmdType.CMD_SET_RALLY, PackedInt64Array([fac_uid, gx_q10, gy_q10])
								))
								break
	elif event is InputEventMouseMotion:
		if lobby != null and is_instance_valid(lobby) and lobby.visible:
			return
		if _panning:
			var pan: Vector2 = rig.screen_delta_to_world_pan(event.relative)
			_cam_center -= Vector3(pan.x, pan.y, 0.0)
			rig.set_camera(_cam_center, _cam_yaw, _cam_zoom, 42.8)
		elif _dragging_box and not sim.replay_mode:
			hud.show_box_select = true
			hud.box_select_rect = Rect2(_drag_start, event.position - _drag_start)
		_cursor_world_vs = rig.screen_to_ground_vs(event.position, Callable(terrain, "sample_height"))


func _exit_tree() -> void:
	if asset_loader != null:
		asset_loader.call("clear")
		asset_loader = null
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
	rig = null
	env = null
	terrain = null
	fow = null
	lobby = null
	atmosphere = null
	light_pool = null
