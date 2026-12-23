extends Control

## VoxelStack Studio v1.2 — Interactive Physical RTS Vertical Slice (Reference SDK Implementation)
##
## Built directly on top of the Drop-In Godot 4.3+ Path B SDK (`VoxelViewportRig`, `HeightMapTerrain`,
## `ChassisSpringODE`, `VoxelWorldBatch3D`) — zero manual SubViewport or socket boilerplate!
## Controls: LMB Move, Mouse Aim, Space/RMB Fire, Q/E or MMB Orbit, Wheel/Z Strategic Zoom,
## Tab (Hero <-> 150-Unit Stress), T Debug Tint, L Noon/Dusk, R Reset.

const _VoxelViewportRig := preload("../voxel_path_b/VoxelViewportRig.gd")
const _HeightMapTerrain := preload("../voxel_path_b/HeightMapTerrain.gd")
const _ChassisSpringODE := preload("../voxel_path_b/ChassisSpringODE.gd")

const CAMERA_ELEV_DEG := 42.8
const FIXED_SIM_DT := 1.0 / 60.0

const TEAM_PALETTE := [
	Color(0.95, 0.76, 0.16, 1.0), # GDI Gold
	Color(0.86, 0.24, 0.22, 1.0), # Nod Crimson
	Color(0.22, 0.54, 0.94, 1.0), # Allied Cobalt
	Color(0.20, 0.78, 0.44, 1.0), # Emerald
]

var _rig: Control
var _terrain: MeshInstance3D
var _muzzle_particles: GPUParticles3D
var _hud_label: Label
var _ease_bar: ProgressBar

# Expose `_batch`, `_main_vp`, `_eid_vp`, `_outline_effect` aliases for existing capture scripts
var _batch: Node3D:
	get: return _rig.batch if _rig != null else null
var _main_vp: SubViewport:
	get: return _rig.main_viewport if _rig != null else null
var _eid_vp: SubViewport:
	get: return _rig.entity_id_viewport if _rig != null else null
var _outline_effect: CompositorEffect:
	get: return _rig.outline_effect if _rig != null else null

# Camera & environment state
var _cam_center_vs := Vector3(16.0, 12.0, 0.0)
var _cam_yaw_rad: float = 0.0
var _cam_yaw_vel: float = 0.0
var _cam_zoom: float = 1.0
var _is_dusk: bool = false
var _stress_mode: bool = false
var _factory_load_ms: float = 0.0

# Hero Grizzly V2 & scene units
var _hero: RefCounted
var _hero_move_target := Vector2.ZERO
var _hero_has_target: bool = false
var _hero_aim_world := Vector2(0.0, 90.0)
var _stress_units: Array[Dictionary] = []

var _gunship_angle: float = 0.0
var _gunship_rotor_yaw: float = 0.0
var _sim_accum: float = 0.0
var _sim_time: float = 0.0
var _mouse_orbiting: bool = false
var _last_mouse_pos := Vector2.ZERO


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_build_rig_and_scene()
	_load_vertical_slice_assets()
	_init_units()
	_build_telemetry_hud()
	_rig.set_camera(_cam_center_vs, _cam_yaw_rad, _cam_zoom, CAMERA_ELEV_DEG)


func _build_rig_and_scene() -> void:
	# 1. Single-node Drop-In Viewport Rig (Dual SubViewport + World3D + CompositorEffect + Batch)
	_rig = _VoxelViewportRig.new()
	_rig.name = "VoxelViewportRig"
	add_child(_rig)
	_rig.ensure_initialized()
	_rig.batch.z_shadow_max = 256.0
	_rig.batch.z_struct_max = 96.0
	_rig.batch.z_air_max = 160.0

	# 2. Analytical O(1) HeightMap Terrain attached via rig (auto Layer 2 EntityID mirror + shadows!)
	_terrain = _HeightMapTerrain.new()
	_terrain.name = "HeightMapTerrain"
	_rig.attach_terrain(_terrain)

	# 3. GPUParticles3D Muzzle Flash added via rig.add_world_node() (1:1 depth co-registration!)
	_muzzle_particles = GPUParticles3D.new()
	_muzzle_particles.name = "MuzzleFlashParticles"
	_muzzle_particles.emitting = false
	_muzzle_particles.one_shot = true
	_muzzle_particles.explosiveness = 0.92
	_muzzle_particles.amount = 18
	_muzzle_particles.lifetime = 0.24
	var pm := ParticleProcessMaterial.new()
	pm.direction = Vector3(0.0, 0.25, 1.0)
	pm.spread = 28.0
	pm.initial_velocity_min = 24.0
	pm.initial_velocity_max = 52.0
	pm.gravity = Vector3(0.0, -40.0, 0.0)
	pm.scale_min = 1.6
	pm.scale_max = 3.2
	pm.color = Color(1.0, 0.78, 0.28, 1.0)
	_muzzle_particles.process_material = pm
	var pmesh := BoxMesh.new()
	pmesh.size = Vector3(1.5, 1.5, 1.5)
	var pmat := StandardMaterial3D.new()
	pmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	pmat.albedo_color = Color(1.0, 0.85, 0.35, 1.0)
	pmesh.material = pmat
	_muzzle_particles.draw_pass_1 = pmesh
	_rig.add_world_node(_muzzle_particles, 1)


func _load_vertical_slice_assets() -> void:
	_rig.batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_rig.batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	var t0: int = Time.get_ticks_usec()
	_rig.batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_factory_load_ms = float(Time.get_ticks_usec() - t0) / 1000.0


func _init_units() -> void:
	_hero = _ChassisSpringODE.new()
	_hero.pos_xy = Vector2(0.0, -16.0)
	_hero.hull_yaw_rad = -PI * 0.25
	_hero.sample_ground_targets(Callable(_terrain, "sample_height"))
	_hero.pitch_rad = _hero.target_pitch_rad
	_hero.roll_rad = _hero.target_roll_rad
	_hero.is_sleeping = true

	_stress_units.clear()
	var cols: int = 15
	for i in range(148):
		var row: int = i / cols
		var col: int = i % cols
		var wx: float = -240.0 + float(col) * 34.0 + (12.0 if (row % 2 == 1) else 0.0)
		var wy: float = -180.0 + float(row) * 36.0
		if Vector2(wx, wy).distance_to(Vector2(-75.0, 48.0)) < 75.0:
			wx += 160.0
		var ode = _ChassisSpringODE.new()
		ode.pos_xy = Vector2(wx, wy)
		ode.hull_yaw_rad = float((i * 37) % 360) * PI / 180.0
		ode.turret_rel_yaw_rad = float(((i * 53) % 120) - 60) * PI / 180.0
		ode.sample_ground_targets(Callable(_terrain, "sample_height"))
		ode.pitch_rad = ode.target_pitch_rad
		ode.roll_rad = ode.target_roll_rad
		ode.is_sleeping = true
		_stress_units.append({
			"id": "stress_tank_%d" % i,
			"ode": ode,
			"team": TEAM_PALETTE[i % TEAM_PALETTE.size()],
			"turret_speed": 0.35 * (1.0 if (i % 2 == 0) else -1.0),
		})


func _build_telemetry_hud() -> void:
	var layer := CanvasLayer.new()
	layer.name = "TelemetryHUD"
	add_child(layer)

	var panel := PanelContainer.new()
	panel.position = Vector2(14, 14)
	panel.custom_minimum_size = Vector2(360, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.05, 0.07, 0.11, 0.84)
	sb.border_color = Color(0.24, 0.68, 0.82, 0.65)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(6)
	sb.set_content_margin_all(10)
	panel.add_theme_stylebox_override("panel", sb)
	layer.add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	panel.add_child(vbox)

	_hud_label = Label.new()
	_hud_label.add_theme_font_size_override("font_size", 12)
	_hud_label.add_theme_color_override("font_color", Color(0.88, 0.94, 0.98, 1.0))
	vbox.add_child(_hud_label)

	_ease_bar = ProgressBar.new()
	_ease_bar.min_value = 0.0
	_ease_bar.max_value = 1.0
	_ease_bar.custom_minimum_size = Vector2(0, 12)
	_ease_bar.show_percentage = false
	vbox.add_child(_ease_bar)

	var help := Label.new()
	help.text = "LMB: Move | Mouse: Aim | Space: Fire | Q/E: Orbit | Wheel/Z: Strategic Zoom\nTab: 150-Unit Stress | T: Debug Tint | L: Noon/Dusk | R: Reset"
	help.add_theme_font_size_override("font_size", 11)
	help.add_theme_color_override("font_color", Color(0.62, 0.72, 0.82, 0.92))
	vbox.add_child(help)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				_fire_hero_cannon()
			KEY_TAB:
				_stress_mode = not _stress_mode
			KEY_T:
				_rig.batch.debug_tint_mode = 1 if _rig.batch.debug_tint_mode == 0 else 0
			KEY_L:
				_is_dusk = not _is_dusk
			KEY_Z:
				_cam_zoom = 0.28 if _cam_zoom > 0.45 else 1.0
			KEY_R:
				_hero.pos_xy = Vector2(0.0, -16.0)
				_hero.hull_yaw_rad = -PI * 0.25
				_hero.fwd_speed = 0.0
				_hero.pitch_vel = 0.0
				_hero.roll_vel = 0.0
				_hero_has_target = false
				_cam_zoom = 1.0
				_rig.batch.handback.reset()
				_rig.batch.reset_icon_melt()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_cam_zoom = clampf(_cam_zoom * 1.15, 0.24, 2.5)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_cam_zoom = clampf(_cam_zoom / 1.15, 0.24, 2.5)
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_mouse_orbiting = event.pressed
			_last_mouse_pos = event.position
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			var hit_vs: Vector3 = _rig.screen_to_ground_vs(event.position, Callable(_terrain, "sample_height"))
			_hero_move_target = Vector2(hit_vs.x, hit_vs.y)
			_hero_has_target = true
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			_fire_hero_cannon()
	elif event is InputEventMouseMotion:
		if _mouse_orbiting:
			var dx: float = event.position.x - _last_mouse_pos.x
			_cam_yaw_rad = fposmod(_cam_yaw_rad + dx * 0.008, TAU)
			_cam_yaw_vel = absf(dx) * 0.5
			_last_mouse_pos = event.position
		else:
			var hit_vs: Vector3 = _rig.screen_to_ground_vs(event.position, Callable(_terrain, "sample_height"))
			_hero_aim_world = Vector2(hit_vs.x, hit_vs.y)


func _fire_hero_cannon() -> void:
	_hero.apply_recoil_impulse(2.0)
	# Exact 3D socket query from `.vsvox` (zero hardcoded barrel offset!)
	var hero_ent: Dictionary = _hero.to_batch_entity(
		"hero_grizzly", "grizzly", TEAM_PALETTE[0], true, true, "grizzly-turret", "grizzly-gun-0"
	)
	var muzzle: Dictionary = _rig.batch.get_socket_world_vs("grizzly", hero_ent, "muzzle_0")
	if not muzzle.is_empty():
		_muzzle_particles.position = muzzle["world_pos_gd"]
		var pm := _muzzle_particles.process_material as ParticleProcessMaterial
		if pm != null:
			pm.direction = muzzle["world_dir_gd"]
	_muzzle_particles.restart()
	_muzzle_particles.emitting = true


func _process(delta: float) -> void:
	var dt: float = minf(delta, 0.05)

	var orbit_input: float = 0.0
	if Input.is_key_pressed(KEY_Q): orbit_input -= 1.0
	if Input.is_key_pressed(KEY_E): orbit_input += 1.0
	if absf(orbit_input) > 0.01:
		_cam_yaw_rad = fposmod(_cam_yaw_rad + orbit_input * 1.45 * dt, TAU)
		_cam_yaw_vel = 1.45
	elif not _mouse_orbiting:
		_cam_yaw_vel = maxf(0.0, _cam_yaw_vel - dt * 10.0)

	_sim_accum += dt
	while _sim_accum >= FIXED_SIM_DT:
		_step_simulation(FIXED_SIM_DT)
		_sim_accum -= FIXED_SIM_DT

	_cam_center_vs = _cam_center_vs.lerp(Vector3(_hero.pos_xy.x, _hero.pos_xy.y, _hero.ground_z), 1.0 - exp(-dt * 6.0))
	_rig.set_camera(_cam_center_vs, _cam_yaw_rad, _cam_zoom, CAMERA_ELEV_DEG)

	var entities: Array[Dictionary] = _build_entity_list()
	var lighting: Dictionary = _get_lighting_dict()
	var tel: Dictionary = _rig.render_frame(entities, lighting, dt, {"is_turning": _cam_yaw_vel > 0.05})
	_update_hud(tel)


func _step_simulation(dt: float) -> void:
	_sim_time += dt
	var hfn := Callable(_terrain, "sample_height")

	var prev_v: float = _hero.fwd_speed
	var desired_v: float = 0.0
	if _hero_has_target:
		var to_t: Vector2 = _hero_move_target - _hero.pos_xy
		var dist: float = to_t.length()
		if dist < 3.0:
			_hero_has_target = false
		else:
			var desired_yaw: float = atan2(-to_t.x, to_t.y)
			var dyaw: float = fmod(desired_yaw - _hero.hull_yaw_rad + PI, TAU)
			if dyaw < 0.0: dyaw += TAU
			dyaw -= PI
			_hero.hull_yaw_rad += clampf(dyaw, -2.4 * dt, 2.4 * dt)
			var align: float = maxf(0.15, cos(dyaw))
			var stop_ramp: float = clampf(dist / 16.0, 0.0, 1.0)
			desired_v = 48.0 * align * stop_ramp

	if desired_v > _hero.fwd_speed:
		_hero.fwd_speed = minf(desired_v, _hero.fwd_speed + 95.0 * dt)
	else:
		_hero.fwd_speed = maxf(desired_v, _hero.fwd_speed - 175.0 * dt)

	var a_fwd: float = (_hero.fwd_speed - prev_v) / maxf(0.0001, dt)
	if _hero.fwd_speed > 0.01:
		var fwd := Vector2(-sin(_hero.hull_yaw_rad), cos(_hero.hull_yaw_rad))
		_hero.pos_xy += fwd * (_hero.fwd_speed * dt)
		_hero.pos_xy.x = clampf(_hero.pos_xy.x, -420.0, 420.0)
		_hero.pos_xy.y = clampf(_hero.pos_xy.y, -420.0, 420.0)

	var to_aim: Vector2 = _hero_aim_world - _hero.pos_xy
	if to_aim.length_squared() > 4.0:
		var aim_world_yaw: float = atan2(-to_aim.x, to_aim.y)
		var target_rel: float = fmod(aim_world_yaw - _hero.hull_yaw_rad + PI, TAU)
		if target_rel < 0.0: target_rel += TAU
		target_rel -= PI
		var diff: float = fmod(target_rel - _hero.turret_rel_yaw_rad + PI, TAU)
		if diff < 0.0: diff += TAU
		diff -= PI
		_hero.turret_rel_yaw_rad += clampf(diff, -3.2 * dt, 3.2 * dt)

	_hero.step_physics(dt, hfn, a_fwd)

	_gunship_angle = fposmod(_gunship_angle + 0.42 * dt, TAU)
	_gunship_rotor_yaw = fposmod(_gunship_rotor_yaw + deg_to_rad(540.0) * dt, TAU)

	if _stress_mode:
		for u in _stress_units:
			var ode = u["ode"]
			ode.turret_rel_yaw_rad = fposmod(ode.turret_rel_yaw_rad + float(u["turret_speed"]) * dt, TAU)
			ode.step_physics(dt)


func _build_entity_list() -> Array[Dictionary]:
	var list: Array[Dictionary] = []

	list.append(_hero.to_batch_entity(
		"hero_grizzly", "grizzly", TEAM_PALETTE[0], true, true, "grizzly-turret", "grizzly-gun-0"
	))

	var pf_xy := Vector2(-78.0, 48.0)
	list.append({
		"id": "power_factory_main",
		"asset_id": "power_factory",
		"pos_vs": Vector3(pf_xy.x, pf_xy.y, _terrain.sample_height(pf_xy.x, pf_xy.y)),
		"quat_vs": Quaternion.IDENTITY,
		"scale": 1.0,
		"is_static_building": true,
		"use_team": true,
		"team_color": TEAM_PALETTE[2],
		"caster_layer": 0,
	})

	var gx: float = -40.0 + cos(_gunship_angle) * 95.0
	var gy: float = 35.0 + sin(_gunship_angle) * 70.0
	var gz: float = maxf(68.0, _terrain.sample_height(gx, gy) + 54.0)
	var g_yaw: float = _gunship_angle + PI * 0.5
	list.append({
		"id": "gunship_alpha",
		"asset_id": "gunship",
		"pos_vs": Vector3(gx, gy, gz),
		"quat_vs": Quaternion(Vector3(0.0, 0.0, 1.0), g_yaw),
		"scale": 1.0,
		"use_team": true,
		"team_color": TEAM_PALETTE[1],
		"caster_layer": 1,
		"part_poses": {
			"gunship-rotor": {"yaw_rad": _gunship_rotor_yaw},
		},
	})

	if _stress_mode:
		for u in _stress_units:
			list.append(u["ode"].to_batch_entity(
				u["id"], "grizzly", u["team"], true, false, "grizzly-turret", "grizzly-gun-0"
			))

	return list


func _get_lighting_dict() -> Dictionary:
	if _is_dusk:
		return {
			"sun_az_deg": 245.0,
			"sun_el_deg": 32.0,
			"sun_color": Vector3(1.0, 0.58, 0.34),
			"ambient_color": Vector3(0.22, 0.26, 0.42),
			"shadow_strength": 0.64,
		}
	return {
		"sun_az_deg": 315.0,
		"sun_el_deg": 52.0,
		"sun_color": Vector3(1.0, 0.96, 0.88),
		"ambient_color": Vector3(0.35, 0.39, 0.46),
		"shadow_strength": 0.58,
	}


func _update_hud(tel: Dictionary) -> void:
	var rd_tag: String = "Forward+ RD Compute" if (_rig.batch.rd_baker != null and _rig.batch.rd_baker.is_rd_available()) else "Compatibility OBB"
	var mode_tag: String = "150-UNIT STRESS" if _stress_mode else "HERO SHOWCASE"
	var tod_tag: String = "DUSK" if _is_dusk else "NOON"
	var sleep_tag: String = "SLEEP" if _hero.is_sleeping else "ACTIVE"
	var melt_pct: float = float(tel.get("icon_melt_u", 0.0)) * 100.0
	_ease_bar.value = float(tel.get("icon_melt_u", 0.0)) if melt_pct > 0.5 else float(tel.get("avg_ease", 0.0))
	_hud_label.text = (
		"VOXELSTACK PATH B — GODOT 4 (%s)\n"
		+ "Mode: %s | %s | Zoom: %.2fx | FPS: %d\n"
		+ "Draw Calls: %d (Imp:%d OBB:%d Icon:%d) | Pack: %.2f ms\n"
		+ "Parts Vis: %d (Imp:%d RM:%d Slew:%d) | Icons: %d (Melt:%.0f%%)\n"
		+ "LRU Hit: %.1f%% (Bakes:%d) | Chatter: %d | Culled: %d/%d\n"
		+ "Hero Pitch/Roll: %.2f° / %.2f° [%s] | Gyro: 80%%\n"
		+ "Power Factory 128×128×96 Load (V8): %.2f ms"
	) % [
		rd_tag, mode_tag, tod_tag, _cam_zoom, Engine.get_frames_per_second(),
		int(tel.get("draw_calls_total", 0)), int(tel.get("draw_calls_impostor", 0)), int(tel.get("draw_calls_obb", 0)), int(tel.get("draw_calls_icons", 0)),
		float(tel.get("pack_ms", 0.0)),
		int(tel.get("parts_visible", 0)), int(tel.get("parts_impostor", 0)), int(tel.get("parts_raymarch", 0)), int(tel.get("parts_slew", 0)),
		int(tel.get("icons_visible", 0)), melt_pct,
		float(tel.get("imp_lru_hit_rate", 1.0)) * 100.0, int(tel.get("imp_lru_bakes", 0)),
		int(tel.get("chatter_count", 0)), int(tel.get("culled_stage1", 0)), int(tel.get("culled_stage2", 0)),
		rad_to_deg(_hero.pitch_rad), rad_to_deg(_hero.roll_rad), sleep_tag,
		_factory_load_ms,
	]
