extends Control

## VoxelStack Studio v1.0 — Interactive Physical RTS Vertical Slice (Godot 4.3+ Forward+ / Mobile)
##
## Showcases & validates Traps #1–#4 end-to-end:
## - Low-Res 1:1 Art-Pixel SubViewport + Paired EntityID SubViewport (shared World3D, Layer 2)
##   -> `VoxelOutlineCompositor` (CompositorEffect Compute) -> NEAREST upscale (zero Mixel Pop!)
## - `VoxelWorldBatch3D` with `VoxelRDComputeBaker`, `VoxelAtlasLRU`, `VoxelHandbackController`,
##   and 20-float `RenderingServer.multimesh_set_buffer` bulk upload
## - `HeightMapTerrain` (O(1) bilinear height field + Reversed-Z synchronized terrain shader)
## - `ChassisSpringODE` (4-point suspension, 3D Recoil Torque, Spring Sleep, 80% Zero-Gimbal Gyro)
## - Interactive Controls: Click-to-Move, Mouse Aim, Space to Fire, Q/E Orbit, Wheel Zoom,
##   Tab (Hero <-> 150-Unit Stress), T (Debug Tint), L (Noon <-> Dusk), R (Reset).

const _VsvoxLoader := preload("../voxel_path_b/VsvoxLoader.gd")
const _VoxelWorldBatch3D := preload("../voxel_path_b/VoxelWorldBatch3D.gd")
const _VoxelOutlineCompositor := preload("../voxel_path_b/VoxelOutlineCompositor.gd")
const _HeightMapTerrain := preload("HeightMapTerrain.gd")
const _ChassisSpringODE := preload("ChassisSpringODE.gd")

const ART_BASE_W := 480
const ART_BASE_H := 270
const CAMERA_ELEV_DEG := 42.8
const FIXED_SIM_DT := 1.0 / 60.0

const TEAM_PALETTE := [
	Color(0.95, 0.76, 0.16, 1.0), # GDI Gold
	Color(0.86, 0.24, 0.22, 1.0), # Nod Crimson
	Color(0.22, 0.54, 0.94, 1.0), # Allied Cobalt
	Color(0.20, 0.78, 0.44, 1.0), # Emerald
]

var _main_vp: SubViewport
var _eid_vp: SubViewport
var _main_cam: Camera3D
var _eid_cam: Camera3D
var _display_rect: TextureRect
var _outline_effect: CompositorEffect

var _terrain: MeshInstance3D
var _terrain_id_mirror: MeshInstance3D
var _terrain_mat: ShaderMaterial
var _terrain_id_mat: ShaderMaterial
var _batch: Node3D
var _muzzle_particles: GPUParticles3D

var _hud_label: Label
var _ease_bar: ProgressBar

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
	_build_viewports_and_scene()
	_load_vertical_slice_assets()
	_init_units()
	_build_telemetry_hud()
	_sync_cameras_and_materials()


func _build_viewports_and_scene() -> void:
	# 1. Low-Res 1:1 Art-Pixel SubViewport (Main Scene: Color + Depth + CompositorEffect Outline)
	var vp_holder := Control.new()
	vp_holder.name = "ViewportHolder"
	vp_holder.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(vp_holder)

	var shared_world := World3D.new()

	_main_vp = SubViewport.new()
	_main_vp.name = "ArtPixelViewport"
	_main_vp.size = Vector2i(ART_BASE_W, ART_BASE_H)
	_main_vp.world_3d = shared_world
	_main_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_main_vp.msaa_3d = Viewport.MSAA_DISABLED
	_main_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_main_vp.transparent_bg = false
	vp_holder.add_child(_main_vp)

	# 2. Paired Low-Res 1:1 EntityID SubViewport sharing the EXACT same World3D (Layer 2 only!)
	_eid_vp = SubViewport.new()
	_eid_vp.name = "EntityIDViewport"
	_eid_vp.size = Vector2i(ART_BASE_W, ART_BASE_H)
	_eid_vp.world_3d = shared_world
	_eid_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_eid_vp.msaa_3d = Viewport.MSAA_DISABLED
	_eid_vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_eid_vp.transparent_bg = false
	vp_holder.add_child(_eid_vp)

	# Crisp NEAREST full-window pixel-art display quad (zero Mixel Pop!)
	_display_rect = TextureRect.new()
	_display_rect.name = "PixelDisplay"
	_display_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_display_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_display_rect.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	_display_rect.texture = _main_vp.get_texture()
	_display_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_display_rect)

	# 3. Orthographic Cameras synchronized 1:1 in both SubViewports
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.08, 0.10, 0.14, 1.0)
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR

	_main_cam = Camera3D.new()
	_main_cam.name = "MainOrthoCam"
	_main_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_main_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_main_cam.size = float(ART_BASE_H)
	_main_cam.near = 1.0
	_main_cam.far = 2048.0
	_main_cam.cull_mask = 1 # Visibility Layer 1 (Main color pass)
	_main_cam.environment = env
	_main_cam.current = true

	# Attach 1-DC EntityID Outline CompositorEffect (Forward+ / Mobile RD)
	_outline_effect = _VoxelOutlineCompositor.new()
	_outline_effect.entity_id_texture = _eid_vp.get_texture()
	var comp := Compositor.new()
	comp.compositor_effects = [_outline_effect]
	_main_cam.compositor = comp
	_main_vp.add_child(_main_cam)

	var eid_env := Environment.new()
	eid_env.background_mode = Environment.BG_COLOR
	eid_env.background_color = Color(0.0, 0.0, 0.0, 1.0)
	eid_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR

	_eid_cam = Camera3D.new()
	_eid_cam.name = "EntityIDOrthoCam"
	_eid_cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	_eid_cam.keep_aspect = Camera3D.KEEP_HEIGHT
	_eid_cam.size = float(ART_BASE_H)
	_eid_cam.near = 1.0
	_eid_cam.far = 2048.0
	_eid_cam.cull_mask = 2 # Visibility Layer 2 (EntityID pass only!)
	_eid_cam.environment = eid_env
	_eid_cam.current = true
	_eid_vp.add_child(_eid_cam)

	# 4. Analytical O(1) HeightMap Terrain + Layer 2 EntityID Mirror
	var terrain_shd := load("res://vertical_slice/terrain_pixel.gdshader") as Shader
	var rev_z: bool = _VoxelWorldBatch3D.detect_reversed_z()

	_terrain_mat = ShaderMaterial.new()
	_terrain_mat.shader = terrain_shd
	_terrain_mat.set_shader_parameter("u_reversed_z", rev_z)
	_terrain_mat.set_shader_parameter("depth_range", Vector2(-1536.0, 511.0))
	_terrain_mat.set_shader_parameter("entity_id_pass", false)

	_terrain = _HeightMapTerrain.new()
	_terrain.name = "HeightMapTerrain"
	_terrain.layers = 1
	_terrain.material_override = _terrain_mat
	_main_vp.add_child(_terrain)

	_terrain_id_mat = ShaderMaterial.new()
	_terrain_id_mat.shader = terrain_shd
	_terrain_id_mat.set_shader_parameter("u_reversed_z", rev_z)
	_terrain_id_mat.set_shader_parameter("depth_range", Vector2(-1536.0, 511.0))
	_terrain_id_mat.set_shader_parameter("entity_id_pass", true)

	_terrain_id_mirror = MeshInstance3D.new()
	_terrain_id_mirror.name = "HeightMapTerrainID"
	_terrain_id_mirror.layers = 2
	_terrain_id_mirror.mesh = _terrain.mesh
	_terrain_id_mirror.material_override = _terrain_id_mat
	_main_vp.add_child(_terrain_id_mirror)

	# 5. Path B Hybrid Batch Renderer (RD Compute Baker + LRU + Handback + 20-float MultiMesh)
	_batch = _VoxelWorldBatch3D.new()
	_batch.name = "VoxelWorldBatch3D"
	_batch.camera_elevation_deg = CAMERA_ELEV_DEG
	_batch.z_shadow_max = 256.0
	_batch.z_struct_max = 96.0
	_batch.z_air_max = 160.0
	_main_vp.add_child(_batch)

	# Ensure terrain material binds the pre-allocated valid RG16F Shadow Mask Texture2DRD
	if _batch.rd_baker != null and _batch.rd_baker.is_rd_available():
		var shd_tex: Texture2DRD = _batch.rd_baker.get_shadow_mask_texture()
		if shd_tex != null and shd_tex.texture_rd_rid.is_valid():
			_terrain_mat.set_shader_parameter("shadow_mask_tex", shd_tex)
			_terrain_id_mat.set_shader_parameter("shadow_mask_tex", shd_tex)

	# 6. GPUParticles3D Muzzle Flash (proves clean depth co-registration with Path B voxels!)
	_muzzle_particles = GPUParticles3D.new()
	_muzzle_particles.name = "MuzzleFlashParticles"
	_muzzle_particles.layers = 1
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
	_main_vp.add_child(_muzzle_particles)


func _load_vertical_slice_assets() -> void:
	_batch.register_vsvox_asset("grizzly", "res://vertical_slice/assets/grizzly_v2.vsvox")
	_batch.register_vsvox_asset("gunship", "res://vertical_slice/assets/gunship.vsvox")
	var t0: int = Time.get_ticks_usec()
	_batch.register_vsvox_asset("power_factory", "res://vertical_slice/assets/power_factory_128.vsvox")
	_factory_load_ms = float(Time.get_ticks_usec() - t0) / 1000.0


func _init_units() -> void:
	_hero = _ChassisSpringODE.new()
	_hero.pos_xy = Vector2(0.0, -16.0)
	_hero.hull_yaw_rad = -PI * 0.25
	_hero.sample_ground_targets(Callable(_terrain, "sample_height"))
	_hero.pitch_rad = _hero.target_pitch_rad
	_hero.roll_rad = _hero.target_roll_rad
	_hero.is_sleeping = true

	# Pre-generate 148 stress-test tanks arranged in neat tactical companies across the valley & hills
	_stress_units.clear()
	var cols: int = 15
	for i in range(148):
		var row: int = i / cols
		var col: int = i % cols
		var wx: float = -240.0 + float(col) * 34.0 + (12.0 if (row % 2 == 1) else 0.0)
		var wy: float = -180.0 + float(row) * 36.0
		if Vector2(wx, wy).distance_to(Vector2(-75.0, 48.0)) < 75.0:
			wx += 160.0 # Keep clear of the 128×128 Power Factory pad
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
				_batch.debug_tint_mode = 1 if _batch.debug_tint_mode == 0 else 0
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
				_batch.handback.reset()
				_batch.reset_icon_melt()
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_cam_zoom = clampf(_cam_zoom * 1.15, 0.24, 2.5)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_cam_zoom = clampf(_cam_zoom / 1.15, 0.24, 2.5)
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_mouse_orbiting = event.pressed
			_last_mouse_pos = event.position
		elif event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			var hit_xy: Vector2 = _screen_to_ground_vs(event.position)
			_hero_move_target = hit_xy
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
			_hero_aim_world = _screen_to_ground_vs(event.position)


func _screen_to_ground_vs(screen_pos: Vector2) -> Vector2:
	var vp_sz: Vector2 = get_viewport_rect().size
	if vp_sz.x <= 1.0 or vp_sz.y <= 1.0:
		return Vector2.ZERO
	var ndc_x: float = (screen_pos.x / vp_sz.x - 0.5) * 2.0
	var ndc_y: float = -(screen_pos.y / vp_sz.y - 0.5) * 2.0
	var elev_rad: float = deg_to_rad(CAMERA_ELEV_DEG)
	var art_h: float = float(ART_BASE_H) / _cam_zoom
	var art_w: float = art_h * (vp_sz.x / vp_sz.y)
	var sx: float = ndc_x * (art_w * 0.5)
	var sy_up: float = ndc_y * (art_h * 0.5)
	var ry: float = -sy_up / maxf(0.15, sin(elev_rad))
	var cy: float = cos(-_cam_yaw_rad)
	var sy: float = sin(-_cam_yaw_rad)
	return Vector2(_cam_center_vs.x + sx * cy - ry * sy, _cam_center_vs.y + sx * sy + ry * cy)


func _fire_hero_cannon() -> void:
	_hero.apply_recoil_impulse(2.0)
	# Position GPUParticles3D at gun barrel tip in Godot Y-up space
	var q_gun: Quaternion = _hero.get_gun_world_quat_vs()
	var muzzle_vs: Vector3 = Vector3(_hero.pos_xy.x, _hero.pos_xy.y, _hero.ground_z + 11.0) + (q_gun * Vector3(0.0, 20.0, 0.0))
	_muzzle_particles.global_position = _VoxelWorldBatch3D.vsvox_to_godot_pos(muzzle_vs)
	_muzzle_particles.restart()
	_muzzle_particles.emitting = true


func _process(delta: float) -> void:
	var dt: float = minf(delta, 0.05)

	# Keyboard Q/E camera orbit
	var orbit_input: float = 0.0
	if Input.is_key_pressed(KEY_Q): orbit_input -= 1.0
	if Input.is_key_pressed(KEY_E): orbit_input += 1.0
	if absf(orbit_input) > 0.01:
		_cam_yaw_rad = fposmod(_cam_yaw_rad + orbit_input * 1.45 * dt, TAU)
		_cam_yaw_vel = 1.45
	elif not _mouse_orbiting:
		_cam_yaw_vel = maxf(0.0, _cam_yaw_vel - dt * 10.0)

	# Fixed 60 Hz deterministic analytical physics accumulator
	_sim_accum += dt
	while _sim_accum >= FIXED_SIM_DT:
		_step_simulation(FIXED_SIM_DT)
		_sim_accum -= FIXED_SIM_DT

	# Smooth camera follow onto Hero Tank
	_cam_center_vs = _cam_center_vs.lerp(Vector3(_hero.pos_xy.x, _hero.pos_xy.y, _hero.ground_z), 1.0 - exp(-dt * 6.0))
	_sync_cameras_and_materials()

	# Assemble entity list & run full Path B hybrid frame update
	var entities: Array[Dictionary] = _build_entity_list()
	var world_view_h: int = maxi(120, int(round(float(ART_BASE_H) / _cam_zoom)))
	var world_view_w: int = maxi(214, int(round(float(ART_BASE_W) / _cam_zoom)))
	# Cap SubViewport RT at 960x540 when zoomed far out so strategic overview stays crisp & low-fillrate!
	var vp_w: int = clampi(world_view_w, 214, 960)
	var vp_h: int = clampi(world_view_h, 120, 540)
	if _main_vp.size != Vector2i(vp_w, vp_h):
		_main_vp.size = Vector2i(vp_w, vp_h)
		_eid_vp.size = Vector2i(vp_w, vp_h)

	var lighting: Dictionary = _get_lighting_dict()
	var tel: Dictionary = _batch.update_frame(
		entities,
		{
			"center_vs": _cam_center_vs,
			"yaw_rad": _cam_yaw_rad,
			"elev_rad": deg_to_rad(CAMERA_ELEV_DEG),
			"art_w": world_view_w,
			"art_h": world_view_h,
			"zoom": _cam_zoom,
			"is_turning": _cam_yaw_vel > 0.05,
		},
		lighting,
		dt
	)
	_sync_terrain_shader(tel["shadow_layout"], lighting)
	_update_hud(tel)


func _step_simulation(dt: float) -> void:
	_sim_time += dt
	var hfn := Callable(_terrain, "sample_height")

	# 1. Hero Tank kinematic click-to-move with finite acceleration/braking -> Squat & Dive ODE!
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
			# Braking ramp near destination for realistic armored nose-dive stop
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

	# Turret smooth aim toward mouse cursor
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

	# 2. Orbiting Gunship (540°/s Pure-Yaw rotor -> stays 100% IMPOSTOR!)
	_gunship_angle = fposmod(_gunship_angle + 0.42 * dt, TAU)
	_gunship_rotor_yaw = fposmod(_gunship_rotor_yaw + deg_to_rad(540.0) * dt, TAU)

	# 3. Optional 150-unit stress mode (light turret sweeps, pure-yaw exempt!)
	if _stress_mode:
		for u in _stress_units:
			var ode = u["ode"]
			ode.turret_rel_yaw_rad = fposmod(ode.turret_rel_yaw_rad + float(u["turret_speed"]) * dt, TAU)
			ode.step_physics(dt)


func _build_entity_list() -> Array[Dictionary]:
	var list: Array[Dictionary] = []

	# 1. Hero Grizzly V2 (selected -> bright green EntityID 255 outline!)
	list.append(_hero.to_batch_entity("hero_grizzly", "grizzly", TEAM_PALETTE[0], true, true))

	# 2. Power Factory 128×128×96 (static building, 384 facings, RG8 V8 <10 ms!)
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

	# 3. Orbiting Aerial Gunship (Z=68, caster_layer=1 casts altitude-aware yellow shadow on roof & ground!)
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
			list.append(u["ode"].to_batch_entity(u["id"], "grizzly", u["team"], true, false))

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


func _sync_cameras_and_materials() -> void:
	var elev_rad: float = deg_to_rad(CAMERA_ELEV_DEG)
	var sin_e: float = sin(elev_rad)
	var cos_e: float = cos(elev_rad)
	var cy: float = cos(_cam_yaw_rad)
	var sy: float = sin(_cam_yaw_rad)

	var cam_right_vs := Vector3(cy, -sy, 0.0)
	var cam_up_vs := Vector3(-sy * sin_e, -cy * sin_e, cos_e).normalized()
	var cam_to_cam_vs := Vector3(sy * cos_e, cy * cos_e, sin_e).normalized()

	var cam_pos_vs: Vector3 = _cam_center_vs + cam_to_cam_vs * 512.0
	var cam_pos_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_pos_vs)
	var right_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_right_vs)
	var up_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_up_vs)
	var back_gd: Vector3 = _VoxelWorldBatch3D.vsvox_to_godot_pos(cam_to_cam_vs)
	var xf := Transform3D(Basis(right_gd, up_gd, back_gd), cam_pos_gd)

	var ortho_h: float = float(ART_BASE_H) / _cam_zoom
	_main_cam.global_transform = xf
	_main_cam.size = ortho_h
	_eid_cam.global_transform = xf
	_eid_cam.size = ortho_h


func _sync_terrain_shader(shadow_layout: Dictionary, lighting: Dictionary) -> void:
	var elev_rad: float = deg_to_rad(CAMERA_ELEV_DEG)
	var sin_e: float = sin(elev_rad)
	var cos_e: float = cos(elev_rad)
	var sy: float = sin(_cam_yaw_rad)
	var cy: float = cos(_cam_yaw_rad)
	var cam_to_cam_vs := Vector3(sy * cos_e, cy * cos_e, sin_e).normalized()
	var sun_az_rad: float = deg_to_rad(float(lighting["sun_az_deg"]))
	var sun_el_rad: float = deg_to_rad(clampf(float(lighting["sun_el_deg"]), 28.0, 85.0))
	var sun_vr_az: float = sun_az_rad + _cam_yaw_rad
	var sun_dir_vr := Vector3(cos(sun_el_rad) * cos(sun_vr_az), cos(sun_el_rad) * sin(sun_vr_az), sin(sun_el_rad)).normalized()

	var eff_shd: float = float(lighting["shadow_strength"]) * (1.0 - float(_batch.icon_melt_u))
	for m in [_terrain_mat, _terrain_id_mat]:
		m.set_shader_parameter("cam_center_vs", _cam_center_vs)
		m.set_shader_parameter("cam_to_cam_vs", cam_to_cam_vs)
		m.set_shader_parameter("cam_yaw_rad", _cam_yaw_rad)
		m.set_shader_parameter("elev_rad", elev_rad)
		m.set_shader_parameter("sun_dir_vr", sun_dir_vr)
		m.set_shader_parameter("sun_color", lighting["sun_color"])
		m.set_shader_parameter("ambient_color", lighting["ambient_color"])
		m.set_shader_parameter("shadow_strength", eff_shd)
		m.set_shader_parameter("k_throw_world", shadow_layout["k_throw_world"])
		m.set_shader_parameter("shadow_uv_xform", shadow_layout["uv_xform"])


func _update_hud(tel: Dictionary) -> void:
	var rd_tag: String = "Forward+ RD Compute" if (_batch.rd_baker != null and _batch.rd_baker.is_rd_available()) else "Compatibility OBB"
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
