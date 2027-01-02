@tool
class_name SpriteStack2D
extends Node2D

## VoxelStack Studio v0.01 — Godot 4.2+ Sprite-Stack Runtime & @tool Node.
## Renders multi-part articulated sprite stacks with GPU PBR shading (normal sun,
## emissive glow, team color swap, Oklab palette lock), projected directional
## ground shadows without overlap banding, per-instance recoil, and 3D Ray-AABB
## socket projection.

const EPS: float = 1e-6
const _MotionLib = preload("SpriteStackMotion2D.gd")
const _VfxLib = preload("SpriteStackVfx2D.gd")

enum RenderMode {
	LEGACY_PER_SLICE = 0,
	SINGLE_QUAD_FAST = 1,
}

@export_enum("LegacyPerSlice:0", "SingleQuadFast:1") var render_mode: int = RenderMode.LEGACY_PER_SLICE:
	set(value):
		var nv: int = RenderMode.SINGLE_QUAD_FAST if value == RenderMode.SINGLE_QUAD_FAST else RenderMode.LEGACY_PER_SLICE
		if render_mode == nv:
			return
		render_mode = nv
		_mark_dirty()

@export_range(1, 8, 1) var z_stride: int = 1:
	set(value):
		var nv: int = clampi(value, 1, 8)
		if z_stride == nv:
			return
		z_stride = nv
		_mark_dirty()

@export_range(0.0, 1.0, 0.05) var self_shadow_strength: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		var nv: float = clampf(value, 0.0, 1.0)
		if absf(self_shadow_strength - nv) <= 1e-5:
			return
		self_shadow_strength = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export_file("*.json") var manifest_path: String = "":
	set(value):
		if manifest_path == value:
			return
		manifest_path = value
		if not _loading_manifest and (is_inside_tree() or Engine.is_editor_hint()):
			if not manifest_path.is_empty():
				load_manifest(manifest_path)
			else:
				_clear_loaded_asset()

@export_range(0.0, 360.0, 0.5) var yaw_deg: float = 35.0:
	set(value):
		if not is_finite(value):
			value = 35.0
		if absf(yaw_deg - value) <= 1e-5:
			return
		yaw_deg = value
		if not _pose_layers.is_empty():
			_recompute_composed_pose()
		_mark_dirty()

@export_range(15.0, 80.0, 0.5) var pitch_deg: float = 45.0:
	set(value):
		if not is_finite(value):
			value = 45.0
		var nv: float = clampf(value, 15.0, 80.0)
		if absf(pitch_deg - nv) <= 1e-5:
			return
		pitch_deg = nv
		_mark_dirty()

@export_range(1.0, 8.0, 1.0) var pixel_scale: float = 2.0:
	set(value):
		if not is_finite(value):
			value = 2.0
		var nv: float = clampf(value, 1.0, 8.0)
		if absf(pixel_scale - nv) <= 1e-5:
			return
		pixel_scale = nv
		var uws: float = _resolve_unit_world_scale()
		for p in _parts:
			var fast_mat: ShaderMaterial = p.get("fast_material", null)
			if fast_mat != null:
				fast_mat.set_shader_parameter("unit_world_scale", uws)
			var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
			if fast_sh_mat != null:
				fast_sh_mat.set_shader_parameter("unit_world_scale", uws)
			var fast_refl_mat: ShaderMaterial = p.get("fast_reflection_material", null)
			if fast_refl_mat != null:
				fast_refl_mat.set_shader_parameter("unit_world_scale", uws)
		_mark_dirty()

@export_range(0.25, 3.0, 0.05) var z_scale: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		z_scale = clampf(value, 0.25, 3.0)
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var restack_spacing: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		restack_spacing = clampf(value, 0.0, 1.0)
		_mark_dirty()

@export_range(1.0, 4.8, 0.05) var slice_spread: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		slice_spread = clampf(value, 1.0, 4.8)
		_mark_dirty()

@export var z_cutaway: int = -1:
	set(value):
		z_cutaway = value
		_mark_dirty()

@export_enum("Projected:0", "Oval:1", "Off:2") var shadow_mode: int = 0:
	set(value):
		shadow_mode = value
		_mark_dirty()

@export var shadow_color: Color = Color(0.0, 0.0, 0.0, 0.42):
	set(value):
		shadow_color = value
		_mark_dirty()

@export var dynamic_sun: bool = true:
	set(value):
		dynamic_sun = value
		_update_part_shader_uniforms()

@export_range(0.0, 360.0, 1.0) var sun_az_deg: float = 45.0:
	set(value):
		if not is_finite(value):
			value = 45.0
		if absf(sun_az_deg - value) <= 1e-5:
			return
		sun_az_deg = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(5.0, 89.0, 1.0) var sun_elev_deg: float = 55.0:
	set(value):
		if not is_finite(value):
			value = 55.0
		var nv: float = clampf(value, 5.0, 89.0)
		if absf(sun_elev_deg - nv) <= 1e-5:
			return
		sun_elev_deg = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var use_team_color: bool = false:
	set(value):
		use_team_color = value
		_update_part_shader_uniforms()

@export var team_color: Color = Color(0.18, 0.77, 0.84, 1.0):
	set(value):
		team_color = value
		_update_part_shader_uniforms()

@export var auto_animate: bool = true:
	set(value):
		auto_animate = value
		_mark_dirty()

@export_range(-180.0, 180.0, 0.5) var turret_angle_deg: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		turret_angle_deg = value
		_mark_dirty()

@export var palette_lock_override: bool = false:
	set(value):
		palette_lock_override = value
		_update_part_shader_uniforms()

@export_range(0, 8, 1) var shading_bands: int = 0:
	set(value):
		shading_bands = clampi(value, 0, 8)
		_update_part_shader_uniforms()

## Chroma-preserving classic VPL stepped diffuse lighting (0 = disabled, 2..32 steps).
## Scoped to RenderMode.SINGLE_QUAD_FAST (`sprite_stack_fast.gdshader`).
@export_range(0, 32, 1) var vpl_light_steps: int = 0:
	set(value):
		var nv: int = clampi(value, 0, 32)
		if vpl_light_steps == nv:
			return
		vpl_light_steps = nv
		for p in _parts:
			var fast_mat: ShaderMaterial = p.get("fast_material", null)
			if fast_mat != null:
				fast_mat.set_shader_parameter("vpl_light_steps", vpl_light_steps)
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var hue_shift_strength: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		hue_shift_strength = clampf(value, 0.0, 1.0)
		_update_part_shader_uniforms()

@export_enum("Off:0", "4-Neighbor:1", "8-Neighbor:2") var outline_mode: int = 0:
	set(value):
		outline_mode = clampi(value, 0, 2)
		_mark_dirty()

@export var outline_color: Color = Color(0.043, 0.055, 0.078, 1.0):
	set(value):
		outline_color = value
		_mark_dirty()

@export var use_shared_outline_batch: bool = false:
	set(value):
		if use_shared_outline_batch == value:
			return
		use_shared_outline_batch = value
		if is_inside_tree():
			var parent_node := get_parent()
			if parent_node != null and parent_node.has_method("_sync_child_batch_binding"):
				parent_node.call("_sync_child_batch_binding", self)
			elif not use_shared_outline_batch and _external_outline_parent_rid.is_valid():
				set_external_batch_targets(RID(), RID(), 1.0, true)

@export_range(0, 128, 1) var yaw_snap_steps: int = 0:
	set(value):
		yaw_snap_steps = maxi(0, value)
		if not _pose_layers.is_empty():
			_recompute_composed_pose()
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var z_clip: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		z_clip = clampf(value, 0.0, 1.0)
		_mark_dirty()

## Ground-plane z = 0 clipping offset in voxel units (slices below clip_z_offset are clipped
## and surviving slices shift flush down to the ground plane). Assets with min_z < 0 clip below 0.
@export_range(0.0, 128.0, 0.25) var clip_z_offset: float = 0.0:
	set(value):
		var nv: float = clampf(value if is_finite(value) else 0.0, 0.0, 128.0)
		if absf(clip_z_offset - nv) <= 1e-5:
			return
		clip_z_offset = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var slice_shear_xy: Vector2 = Vector2.ZERO:
	set(value):
		slice_shear_xy = value
		_mark_dirty()

@export_range(0.5, 1.8, 0.01) var squash_stretch: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		squash_stretch = clampf(value, 0.5, 1.8)
		_mark_dirty()

@export var phase_lag_wave: bool = false:
	set(value):
		phase_lag_wave = value
		_mark_dirty()

@export_range(0.0, 24.0, 0.1) var phase_lag_amp: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		phase_lag_amp = maxf(0.0, value)
		phase_lag_wave = phase_lag_amp > 0.001
		_mark_dirty()

@export_range(0.1, 16.0, 0.1) var phase_lag_freq: float = 2.5:
	set(value):
		if not is_finite(value):
			value = 2.5
		phase_lag_freq = maxf(0.1, value)
		_mark_dirty()

@export var current_clip: String = "":
	set(value):
		if current_clip == value:
			return
		current_clip = value
		_clip_time = 0.0
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var ghost_opacity: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		var nv: float = clampf(value, 0.0, 1.0)
		if absf(ghost_opacity - nv) <= 1e-5:
			return
		ghost_opacity = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var pusher_cutout_enabled: bool = false:
	set(value):
		if pusher_cutout_enabled == value:
			return
		pusher_cutout_enabled = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export var pusher_local_px: Vector2 = Vector2.ZERO:
	set(value):
		if pusher_local_px.is_equal_approx(value):
			return
		pusher_local_px = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export var pusher_body_half_xy: Vector2 = Vector2(11.0, 20.0):
	set(value):
		pusher_body_half_xy = Vector2(maxf(1.0, value.x), maxf(1.0, value.y))
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 64.0, 0.5) var pusher_body_up: float = 15.0:
	set(value):
		pusher_body_up = maxf(0.0, value)
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 16.0, 0.05) var emissive_blink_period: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		emissive_blink_period = maxf(0.0, value)
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 1.0, 0.02) var emissive_blink_duty: float = 0.5:
	set(value):
		if not is_finite(value):
			value = 0.5
		emissive_blink_duty = clampf(value, 0.0, 1.0)
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 1.0, 0.02) var emissive_blink_phase: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		emissive_blink_phase = clampf(value, 0.0, 1.0)
		_update_part_shader_uniforms()
		_mark_dirty()

@export var palette_row_enabled: bool = false:
	set(value):
		if palette_row_enabled == value:
			return
		palette_row_enabled = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0, 63, 1) var palette_row_index: int = 0:
	set(value):
		var nv: int = maxi(0, value)
		if palette_row_index == nv:
			return
		palette_row_index = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var terrain_occlude_z_vox: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		var nv: float = maxf(0.0, value)
		if absf(terrain_occlude_z_vox - nv) <= 1e-5:
			return
		terrain_occlude_z_vox = nv
		if render_mode == RenderMode.SINGLE_QUAD_FAST and _terrain_binding_enabled:
			return
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var terrain_occlusion_alpha: float = 0.28:
	set(value):
		if not is_finite(value):
			value = 0.28
		var nv: float = clampf(value, 0.0, 1.0)
		if absf(terrain_occlusion_alpha - nv) <= 1e-5:
			return
		terrain_occlusion_alpha = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var fow_visible_in_explored: bool = false:
	set(value):
		if fow_visible_in_explored == value:
			return
		fow_visible_in_explored = value
		for p in _parts:
			var fast_mat: ShaderMaterial = p.get("fast_material", null)
			if fast_mat != null:
				fast_mat.set_shader_parameter("fow_visible_in_explored", fow_visible_in_explored)
			var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
			if fast_sh_mat != null:
				fast_sh_mat.set_shader_parameter("fow_visible_in_explored", fow_visible_in_explored)
			var fast_refl_mat: ShaderMaterial = p.get("fast_reflection_material", null)
			if fast_refl_mat != null:
				fast_refl_mat.set_shader_parameter("fow_visible_in_explored", fow_visible_in_explored)

@export var enable_muzzle_flash_fx: bool = true
@export var enable_dust_fx: bool = true

# v1.6.2 M1: Opt-in closed-form inverse analytical slice deformation (neutral defaults)
@export var deform_shear_xy: Vector2 = Vector2.ZERO:
	set(value):
		var nv := Vector2(value.x if is_finite(value.x) else 0.0, value.y if is_finite(value.y) else 0.0)
		if not _applying_composed_pose:
			_base_deform_shear_xy = nv
			if not _pose_layers.is_empty():
				_recompute_composed_pose()
				_mark_dirty()
				return
		if deform_shear_xy.is_equal_approx(nv):
			return
		deform_shear_xy = nv
		if not _applying_composed_pose:
			_update_part_shader_uniforms()
			_mark_dirty()

@export_range(-3.14159, 3.14159, 0.01) var deform_twist_z: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		var nv: float = clampf(value, -3.14159, 3.14159)
		if not _applying_composed_pose:
			_base_deform_twist_z = nv
			if not _pose_layers.is_empty():
				_recompute_composed_pose()
				_mark_dirty()
				return
		if absf(deform_twist_z - nv) <= 1e-6:
			return
		deform_twist_z = nv
		if not _applying_composed_pose:
			_update_part_shader_uniforms()
			_mark_dirty()

@export_range(0.05, 3.0, 0.01) var deform_squash_z: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		var nv: float = clampf(value, 0.05, 3.0)
		if not _applying_composed_pose:
			_base_deform_squash_z = nv
			if not _pose_layers.is_empty():
				_recompute_composed_pose()
				_mark_dirty()
				return
		if absf(deform_squash_z - nv) <= 1e-6:
			return
		deform_squash_z = nv
		if not _applying_composed_pose:
			_update_part_shader_uniforms()
			_mark_dirty()

@export var deform_wave_amp_xy: Vector2 = Vector2.ZERO:
	set(value):
		var nv := Vector2(value.x if is_finite(value.x) else 0.0, value.y if is_finite(value.y) else 0.0)
		if deform_wave_amp_xy.is_equal_approx(nv):
			return
		deform_wave_amp_xy = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 16.0, 0.05) var deform_wave_freq: float = 1.0:
	set(value):
		if not is_finite(value):
			value = 1.0
		var nv: float = clampf(value, 0.0, 16.0)
		if absf(deform_wave_freq - nv) <= 1e-6:
			return
		deform_wave_freq = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var deform_wave_phase: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		if absf(deform_wave_phase - value) <= 1e-6:
			return
		deform_wave_phase = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 0.99, 0.01) var deform_wave_anchor_z: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		var nv: float = clampf(value, 0.0, 0.99)
		if absf(deform_wave_anchor_z - nv) <= 1e-6:
			return
		deform_wave_anchor_z = nv
		_update_part_shader_uniforms()
		_mark_dirty()

# v1.6.2 M1: Opt-in 2D surface aesthetics (default false -> 0 px diff)
@export var curved_soft_ink: bool = false:
	set(value):
		if curved_soft_ink == value:
			return
		curved_soft_ink = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_range(0.0, 1.0, 0.05) var curved_soft_ink_strength: float = 0.55:
	set(value):
		if not is_finite(value):
			value = 0.55
		var nv: float = clampf(value, 0.0, 1.0)
		if absf(curved_soft_ink_strength - nv) <= 1e-5:
			return
		curved_soft_ink_strength = nv
		_update_part_shader_uniforms()
		_mark_dirty()

@export var form_preserving_emissive: bool = false:
	set(value):
		if form_preserving_emissive == value:
			return
		form_preserving_emissive = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_group("Water Buoyancy & Reflection")
@export var buoyancy_enabled: bool = false:
	set(value):
		if buoyancy_enabled == value:
			return
		buoyancy_enabled = value
		if not buoyancy_enabled:
			_buoyancy_heave_z = 0.0
			if _buoyancy_body != null:
				_buoyancy_body.reset()
			if _pose_layers.has("buoyancy"):
				clear_pose_layer("buoyancy")
		_sync_process()

@export_range(0.5, 64.0, 0.5) var buoyancy_radius: float = 8.0
@export_range(0.0, 4.0, 0.05) var buoyancy_tilt: float = 1.0
@export_range(0.1, 30.0, 0.5) var buoyancy_ease: float = 6.0
@export_range(0.0, 2.0, 0.05) var buoyancy_bank_gain: float = 0.25
@export_range(0.0, 2.0, 0.02) var buoyancy_bow_rise_gain: float = 0.12
@export_range(0.0, 3.0, 0.05) var buoyancy_wave_amp: float = 0.45

@export var water_reflection_enabled: bool = false:
	set(value):
		if water_reflection_enabled == value:
			return
		water_reflection_enabled = value
		if water_reflection_enabled:
			_has_pose_sig = false
			_update_part_shader_uniforms()
		else:
			_has_active_reflection = false
			_hide_unused_reflection_rids(0)
			if _reflection_root_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_reflection_root_rid, false)
			if _reflection_group != null and is_instance_valid(_reflection_group):
				_reflection_group.visible = false
		_mark_dirty()

@export_range(0.0, 1.0, 0.01) var water_reflection_alpha: float = 0.48:
	set(value):
		if not is_finite(value):
			value = 0.48
		var nv: float = clampf(value, 0.0, 1.0)
		if absf(water_reflection_alpha - nv) <= 1e-5:
			return
		var crossed_zero: bool = (water_reflection_alpha <= 0.001) != (nv <= 0.001)
		water_reflection_alpha = nv
		if _reflection_group != null and is_instance_valid(_reflection_group):
			_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, water_reflection_alpha)
		if water_reflection_enabled and crossed_zero:
			_has_pose_sig = false
			_mark_dirty()

@export_range(0.0, 8.0, 0.1) var water_reflection_ripple_px: float = 1.8:
	set(value):
		if not is_finite(value):
			value = 1.8
		var nv: float = clampf(value, 0.0, 8.0)
		if absf(water_reflection_ripple_px - nv) <= 1e-5:
			return
		water_reflection_ripple_px = nv
		if water_reflection_enabled:
			_update_part_shader_uniforms()
			_mark_dirty()

@export var water_level_z: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		if absf(water_level_z - value) <= 1e-5:
			return
		water_level_z = value
		if water_reflection_enabled:
			_update_part_shader_uniforms()
			_mark_dirty()

@export_range(0.0, 0.85, 0.02) var water_hull_occlude_strength: float = 0.40:
	set(value):
		if not is_finite(value):
			value = 0.40
		var nv: float = clampf(value, 0.0, 0.85)
		if absf(water_hull_occlude_strength - nv) <= 1e-5:
			return
		water_hull_occlude_strength = nv
		if water_reflection_enabled:
			_update_part_shader_uniforms()
			_mark_dirty()

@export_group("Flexible Prop & Rotorcraft (v1.6.5)")
@export var flexible_prop_enabled: bool = false
@export_range(1.0, 200.0, 1.0) var flexible_stiffness: float = 32.0
@export_range(0.1, 40.0, 0.5) var flexible_damping: float = 6.5
@export_range(0.0, 48.0, 0.5) var flexible_max_bend_px: float = 10.0
@export_range(0.0, 6.0, 0.05) var flexible_force_gain: float = 1.0
@export var rotorcraft_enabled: bool = false

@export_group("Universal Motion & Pose Layers (v1.6.6)")
@export var pixel_snap_motion: bool = true:
	set(value):
		if pixel_snap_motion == value:
			return
		pixel_snap_motion = value
		if not _pose_layers.is_empty():
			_recompute_composed_pose()
		_mark_dirty()

@export_range(0.05, 4.0, 0.05) var pixel_snap_step: float = 0.5:
	set(value):
		if not is_finite(value):
			value = 0.5
		var nv: float = clampf(value, 0.05, 4.0)
		if absf(pixel_snap_step - nv) <= 1e-5:
			return
		pixel_snap_step = nv
		if not _pose_layers.is_empty():
			_recompute_composed_pose()
		_mark_dirty()

@export var altitude_vox: float = 0.0:
	set(value):
		if not is_finite(value):
			value = 0.0
		if absf(altitude_vox - value) <= 1e-5:
			return
		altitude_vox = value
		_update_part_shader_uniforms()
		_mark_dirty()

@export_group("")


class SpringVec3:
	var pos: Vector3 = Vector3.ZERO
	var vel: Vector3 = Vector3.ZERO
	var target: Vector3 = Vector3.ZERO
	var stiffness: float = 180.0
	var damping: float = 14.0

	func step(dt: float) -> Vector3:
		var clamped_dt: float = clampf(dt, 0.0, 0.25)
		if clamped_dt <= 0.0:
			return pos
		var steps: int = maxi(1, int(ceilf(clamped_dt * 240.0)))
		var h: float = clamped_dt / float(steps)
		for _i in range(steps):
			var acc: Vector3 = (target - pos) * stiffness - vel * damping
			vel += acc * h
			pos += vel * h
		return pos

	func impulse(dv: Vector3) -> void:
		if is_finite(dv.x) and is_finite(dv.y) and is_finite(dv.z):
			vel += dv

	func reset(p: Vector3 = Vector3.ZERO) -> void:
		pos = p
		vel = Vector3.ZERO
		target = p

	func is_settled(eps: float = 1e-4) -> bool:
		return pos.distance_to(target) <= eps and vel.length() <= eps


class BuoyancyBody2D:
	var heave_z: float = 0.0
	var pitch_rad: float = 0.0
	var roll_rad: float = 0.0

	var radius: float = 8.0
	var tilt_gain: float = 1.0
	var ease_rate: float = 6.0
	var bank_gain: float = 0.25
	var bow_rise_gain: float = 0.12
	var max_tilt_rad: float = 0.55

	func reset() -> void:
		heave_z = 0.0
		pitch_rad = 0.0
		roll_rad = 0.0

	func step(
		world_xy: Vector2,
		heading_rad: float,
		dt: float,
		wave_sampler: Callable,
		forward_speed_norm: float = 0.0,
		yaw_rate_rad: float = 0.0,
		base_water_z: float = 0.0
	) -> Dictionary:
		var safe_xy := Vector2(
			world_xy.x if is_finite(world_xy.x) else 0.0,
			world_xy.y if is_finite(world_xy.y) else 0.0
		)
		var safe_heading: float = heading_rad if is_finite(heading_rad) else 0.0
		var safe_dt: float = clampf(dt if is_finite(dt) else 0.0, 0.0, 0.25)
		var safe_spd: float = forward_speed_norm if is_finite(forward_speed_norm) else 0.0
		var safe_yaw_rate: float = yaw_rate_rad if is_finite(yaw_rate_rad) else 0.0
		var safe_base: float = base_water_z if is_finite(base_water_z) else 0.0
		var r: float = maxf(0.5, radius if is_finite(radius) else 8.0)
		var tg: float = tilt_gain if is_finite(tilt_gain) else 1.0
		var er: float = maxf(0.1, ease_rate if is_finite(ease_rate) else 6.0)
		var bg: float = bank_gain if is_finite(bank_gain) else 0.25
		var brg: float = bow_rise_gain if is_finite(bow_rise_gain) else 0.12
		var mt: float = maxf(0.0, max_tilt_rad if is_finite(max_tilt_rad) else 0.55)

		var fwd := Vector2(cos(safe_heading), sin(safe_heading))
		var rgt := Vector2(-fwd.y, fwd.x)

		var h_bow: float = safe_base
		var h_rear: float = safe_base
		var h_rgt: float = safe_base
		var h_lft: float = safe_base
		if wave_sampler.is_valid():
			var vb: Variant = wave_sampler.call(safe_xy + fwd * r)
			var vr: Variant = wave_sampler.call(safe_xy - fwd * r)
			var vrg: Variant = wave_sampler.call(safe_xy + rgt * r)
			var vl: Variant = wave_sampler.call(safe_xy - rgt * r)
			if (vb is int or vb is float) and is_finite(float(vb)):
				h_bow = float(vb)
			if (vr is int or vr is float) and is_finite(float(vr)):
				h_rear = float(vr)
			if (vrg is int or vrg is float) and is_finite(float(vrg)):
				h_rgt = float(vrg)
			if (vl is int or vl is float) and is_finite(float(vl)):
				h_lft = float(vl)

		var target_heave: float = 0.25 * (h_bow + h_rear + h_rgt + h_lft) - safe_base
		var target_pitch: float = atan2(h_bow - h_rear, 2.0 * r) * tg + clampf(safe_spd, -1.0, 1.0) * brg
		var target_roll: float = atan2(h_lft - h_rgt, 2.0 * r) * tg + clampf(safe_yaw_rate * safe_spd, -2.0, 2.0) * bg
		var tv := Vector2(target_pitch, target_roll).limit_length(mt)

		if not is_finite(heave_z):
			heave_z = 0.0
		if not is_finite(pitch_rad):
			pitch_rad = 0.0
		if not is_finite(roll_rad):
			roll_rad = 0.0

		var k: float = 1.0 - exp(-er * safe_dt)
		heave_z = lerpf(heave_z, target_heave, k)
		pitch_rad = lerpf(pitch_rad, tv.x, k)
		roll_rad = lerpf(roll_rad, tv.y, k)
		return {
			"heave_z": heave_z,
			"pitch_rad": pitch_rad,
			"roll_rad": roll_rad,
			"target_heave_z": target_heave,
			"target_pitch_rad": tv.x,
			"target_roll_rad": tv.y,
		}


## Flexible 2D prop spring-damper with perpendicular flutter.
## Adapted from danielwh2/ply2d (MIT License).
class FlexiblePropBody2D:
	var bend_xy: Vector2 = Vector2.ZERO
	var vel_xy: Vector2 = Vector2.ZERO
	var flutter_time: float = 0.0

	var stiffness: float = 32.0
	var damping: float = 6.5
	var max_bend_px: float = 10.0
	var force_gain: float = 1.0
	var flutter_gain: float = 0.18

	func reset() -> void:
		bend_xy = Vector2.ZERO
		vel_xy = Vector2.ZERO
		flutter_time = 0.0

	func step(force_xy: Vector2, dt: float) -> Dictionary:
		var safe_dt: float = clampf(dt if is_finite(dt) else 0.0, 0.0, 0.25)
		var safe_fx: float = force_xy.x if is_finite(force_xy.x) else 0.0
		var safe_fy: float = force_xy.y if is_finite(force_xy.y) else 0.0
		var k: float = maxf(0.0, stiffness if is_finite(stiffness) else 32.0)
		var c: float = maxf(0.0, damping if is_finite(damping) else 6.5)
		var max_b: float = maxf(0.0, max_bend_px if is_finite(max_bend_px) else 10.0)
		var fg: float = force_gain if is_finite(force_gain) else 1.0
		var flg: float = flutter_gain if is_finite(flutter_gain) else 0.18

		if not is_finite(bend_xy.x) or not is_finite(bend_xy.y):
			bend_xy = Vector2.ZERO
		if not is_finite(vel_xy.x) or not is_finite(vel_xy.y):
			vel_xy = Vector2.ZERO
		if not is_finite(flutter_time):
			flutter_time = 0.0

		var eff_f := Vector2(safe_fx, safe_fy) * fg
		var f_len: float = eff_f.length()
		var perp := Vector2(-eff_f.y / f_len, eff_f.x / f_len) if f_len > 1e-4 else Vector2.ZERO

		if safe_dt > 0.0:
			var h_max: float = 0.02
			if k > 100.0:
				h_max = minf(h_max, 0.5 / sqrt(k))
			if c > 25.0:
				h_max = minf(h_max, 0.5 / c)
			var steps: int = clampi(int(ceilf(safe_dt / h_max)), 1, 64)
			var h: float = safe_dt / float(steps)
			for _i in range(steps):
				flutter_time += h
				var flut: float = sin(flutter_time * 17.3) * flg * f_len
				var target_xy: Vector2 = eff_f + perp * flut
				var acc: Vector2 = (target_xy - bend_xy) * k - vel_xy * c
				vel_xy += acc * h
				bend_xy += vel_xy * h
				var b_len: float = bend_xy.length()
				if max_b <= 0.0:
					bend_xy = Vector2.ZERO
					vel_xy = Vector2.ZERO
				elif b_len > max_b:
					var n: Vector2 = bend_xy / b_len
					bend_xy = n * max_b
					var vr: float = vel_xy.dot(n)
					if vr > 0.0:
						vel_xy -= n * vr
		elif bend_xy.length() > max_b:
			bend_xy = bend_xy.limit_length(max_b)

		var ratio: float = bend_xy.length() / maxf(1.0, max_b)
		var squash_z: float = clampf(1.0 - 0.16 * (ratio * ratio), 0.72, 1.0)
		return {
			"bend_xy": bend_xy,
			"vel_xy": vel_xy,
			"squash_z": squash_z,
		}


## Coupled hover/cruise rotorcraft body with ground-level skid lock & kinematics audit.
## Adapted from danielwh2/ply2d (MIT License).
class RotorcraftBody2D:
	var pos_xy: Vector2 = Vector2.ZERO
	var vel_xy: Vector2 = Vector2.ZERO
	var alt_vox: float = 0.0
	var vel_z: float = 0.0
	var heading_rad: float = 0.0
	var pitch_rad: float = 0.0
	var roll_rad: float = 0.0
	var rotor_spin_rad: float = 0.0
	var air_k: float = 0.0

	var max_speed: float = 75.0
	var accel_gain: float = 4.5
	var drag: float = 2.6
	var pitch_gain: float = 0.008
	var roll_gain: float = 0.010
	var max_tilt_rad: float = 0.38
	var alt_ease: float = 3.5
	var tilt_ease: float = 8.0
	var downwash_strength: float = 3.2
	var downwash_radius_vox: float = 42.0
	var ge_height_vox: float = 28.0

	func reset(p_pos_xy: Vector2 = Vector2.ZERO, p_alt_vox: float = 0.0, p_heading_rad: float = 0.0) -> void:
		pos_xy = Vector2(p_pos_xy.x if is_finite(p_pos_xy.x) else 0.0, p_pos_xy.y if is_finite(p_pos_xy.y) else 0.0)
		vel_xy = Vector2.ZERO
		alt_vox = maxf(0.0, p_alt_vox if is_finite(p_alt_vox) else 0.0)
		vel_z = 0.0
		heading_rad = p_heading_rad if is_finite(p_heading_rad) else 0.0
		pitch_rad = 0.0
		roll_rad = 0.0
		rotor_spin_rad = 0.0
		air_k = clampf(alt_vox / 4.0, 0.0, 1.0)

	func step(target_vel_xy: Vector2, target_alt_vox: float, dt: float) -> Dictionary:
		var safe_dt: float = clampf(dt if is_finite(dt) else 0.0, 0.0, 0.25)
		var safe_ms: float = maxf(0.0, max_speed if is_finite(max_speed) else 75.0)
		var safe_ag: float = maxf(0.1, accel_gain if is_finite(accel_gain) else 4.5)
		var safe_drag: float = maxf(0.1, drag if is_finite(drag) else 2.6)
		var safe_pg: float = pitch_gain if is_finite(pitch_gain) else 0.008
		var safe_rg: float = roll_gain if is_finite(roll_gain) else 0.010
		var safe_mt: float = maxf(0.0, max_tilt_rad if is_finite(max_tilt_rad) else 0.38)
		var safe_ae: float = maxf(0.1, alt_ease if is_finite(alt_ease) else 3.5)
		var safe_te: float = maxf(0.1, tilt_ease if is_finite(tilt_ease) else 8.0)

		if not is_finite(pos_xy.x) or not is_finite(pos_xy.y):
			pos_xy = Vector2.ZERO
		if not is_finite(vel_xy.x) or not is_finite(vel_xy.y):
			vel_xy = Vector2.ZERO
		if not is_finite(alt_vox):
			alt_vox = 0.0
		if not is_finite(heading_rad):
			heading_rad = 0.0
		if not is_finite(pitch_rad):
			pitch_rad = 0.0
		if not is_finite(roll_rad):
			roll_rad = 0.0
		if not is_finite(rotor_spin_rad):
			rotor_spin_rad = 0.0

		var safe_tv := Vector2(
			target_vel_xy.x if is_finite(target_vel_xy.x) else 0.0,
			target_vel_xy.y if is_finite(target_vel_xy.y) else 0.0
		).limit_length(safe_ms)
		var safe_ta: float = maxf(0.0, target_alt_vox if is_finite(target_alt_vox) else 0.0)

		var prev_vel: Vector2 = vel_xy
		var prev_alt: float = alt_vox
		var accel_xy: Vector2 = Vector2.ZERO

		if safe_dt > 0.0:
			var v_rate: float = safe_ag if safe_tv.length_squared() > 1e-4 else safe_drag
			var k_v: float = 1.0 - exp(-v_rate * safe_dt)
			vel_xy = vel_xy.lerp(safe_tv, k_v).limit_length(safe_ms)
			accel_xy = (vel_xy - prev_vel) / safe_dt
			pos_xy += vel_xy * safe_dt

			var k_a: float = 1.0 - exp(-safe_ae * safe_dt)
			alt_vox = maxf(0.0, lerpf(alt_vox, safe_ta, k_a))
			if safe_ta <= 1e-4 and alt_vox < 1e-3:
				alt_vox = 0.0
			vel_z = (alt_vox - prev_alt) / safe_dt
		else:
			vel_z = 0.0

		air_k = clampf(alt_vox / 4.0, 0.0, 1.0)
		var spd: float = vel_xy.length()
		if safe_dt > 0.0 and spd > 2.0:
			var desired_h: float = atan2(vel_xy.y, vel_xy.x)
			var k_h: float = 1.0 - exp(-5.0 * safe_dt)
			heading_rad = wrapf(lerp_angle(heading_rad, desired_h, k_h), -PI, PI)

		var fwd := Vector2(cos(heading_rad), sin(heading_rad))
		var rgt := Vector2(-fwd.y, fwd.x)
		var a_fwd: float = accel_xy.dot(fwd)
		var a_rgt: float = accel_xy.dot(rgt)
		var tgt_tilt := Vector2(-a_fwd * safe_pg * air_k, a_rgt * safe_rg * air_k).limit_length(safe_mt)

		if safe_dt > 0.0:
			var k_t: float = 1.0 - exp(-safe_te * safe_dt)
			pitch_rad = lerpf(pitch_rad, tgt_tilt.x, k_t)
			roll_rad = lerpf(roll_rad, tgt_tilt.y, k_t)
			rotor_spin_rad = wrapf(rotor_spin_rad + (18.0 + 14.0 * air_k) * safe_dt, 0.0, TAU)

		var alt_tilt_cap: float = safe_mt * clampf(alt_vox, 0.0, 1.0)
		var cur_tilt := Vector2(pitch_rad, roll_rad).limit_length(alt_tilt_cap)
		pitch_rad = cur_tilt.x
		roll_rad = cur_tilt.y

		return {
			"pos_xy": pos_xy,
			"vel_xy": vel_xy,
			"alt_vox": alt_vox,
			"vel_z": vel_z,
			"heading_rad": heading_rad,
			"pitch_rad": pitch_rad,
			"roll_rad": roll_rad,
			"rotor_spin_rad": rotor_spin_rad,
			"air_k": air_k,
			"speed": spd,
			"accel_xy": accel_xy,
		}

	static func audit_kinematics(
		samples: Array[Dictionary],
		max_tilt_rad_lim: float = 0.45,
		max_speed_lim: float = 150.0,
		max_accel_jump: float = 400.0
	) -> Dictionary:
		var violations: Array[String] = []
		var seen_max_tilt: float = 0.0
		var seen_max_speed: float = 0.0
		var prev_vel := Vector2.ZERO
		var prev_time: float = 0.0
		var has_prev: bool = false

		for i in range(samples.size()):
			var s: Dictionary = samples[i]
			var p: Variant = s.get("pos_xy", Vector2.ZERO)
			var v: Variant = s.get("vel_xy", Vector2.ZERO)
			var alt_v: Variant = s.get("alt_vox", 0.0)
			var pitch_v: Variant = s.get("pitch_rad", 0.0)
			var roll_v: Variant = s.get("roll_rad", 0.0)
			var head_v: Variant = s.get("heading_rad", 0.0)

			if not (p is Vector2) or not is_finite((p as Vector2).x) or not is_finite((p as Vector2).y):
				violations.append("sample_%d:non_finite_pos_xy" % i)
				has_prev = false
				continue
			if not (v is Vector2) or not is_finite((v as Vector2).x) or not is_finite((v as Vector2).y):
				violations.append("sample_%d:non_finite_vel_xy" % i)
				has_prev = false
				continue
			if not (alt_v is int or alt_v is float) or not is_finite(float(alt_v)):
				violations.append("sample_%d:non_finite_alt_vox" % i)
				continue
			if not (pitch_v is int or pitch_v is float) or not is_finite(float(pitch_v)):
				violations.append("sample_%d:non_finite_pitch_rad" % i)
				continue
			if not (roll_v is int or roll_v is float) or not is_finite(float(roll_v)):
				violations.append("sample_%d:non_finite_roll_rad" % i)
				continue
			if not (head_v is int or head_v is float) or not is_finite(float(head_v)):
				violations.append("sample_%d:non_finite_heading_rad" % i)
				continue

			var vel: Vector2 = v as Vector2
			var alt: float = float(alt_v)
			var pitch: float = float(pitch_v)
			var roll: float = float(roll_v)
			var tilt: float = sqrt(pitch * pitch + roll * roll)
			var spd: float = vel.length()
			seen_max_tilt = maxf(seen_max_tilt, tilt)
			seen_max_speed = maxf(seen_max_speed, spd)

			if alt < -1e-4:
				violations.append("sample_%d:neg_alt(%.5f)" % [i, alt])
			if tilt > max_tilt_rad_lim:
				violations.append("sample_%d:tilt_exceeded(%.4f>%.4f)" % [i, tilt, max_tilt_rad_lim])
			if spd > max_speed_lim:
				violations.append("sample_%d:speed_exceeded(%.2f>%.2f)" % [i, spd, max_speed_lim])
			if alt <= 0.05 and tilt > 0.025:
				violations.append("sample_%d:ground_tilt(alt=%.4f,tilt=%.4f)" % [i, alt, tilt])

			var cur_time: float = float(s.get("time_sec", prev_time + float(s.get("dt", 1.0 / 60.0))))
			if has_prev:
				var dt: float = float(s.get("dt", cur_time - prev_time))
				if is_finite(dt) and dt > 1e-5:
					var accel_mag: float = (vel - prev_vel).length() / dt
					if accel_mag > max_accel_jump:
						violations.append("sample_%d:accel_spike(%.2f>%.2f)" % [i, accel_mag, max_accel_jump])
			prev_vel = vel
			prev_time = cur_time
			has_prev = true

		return {
			"ok": violations.is_empty(),
			"violations": violations,
			"max_tilt": seen_max_tilt,
			"max_speed": seen_max_speed,
			"sample_count": samples.size(),
		}


## Deterministic 3-harmonic wave elevation matching VoxelTerrainCanvas2D.compute_water_wave_offset() verbatim.
static func sample_default_water_wave_z(world_xy: Vector2, time_sec: float, amp: float, base_water_z: float = 0.0) -> float:
	var bz: float = base_water_z if is_finite(base_water_z) else 0.0
	if not is_finite(amp) or amp <= 1e-5 or not is_finite(world_xy.x) or not is_finite(world_xy.y) or not is_finite(time_sec):
		return bz
	var w1: float = sin(world_xy.x * 0.095 + world_xy.y * 0.055 - time_sec * 1.65) * 0.52
	var w2: float = sin(-world_xy.x * 0.060 + world_xy.y * 0.130 + time_sec * 1.20) * 0.31
	var w3: float = cos(world_xy.x * 0.175 - world_xy.y * 0.115 - time_sec * 2.35) * 0.17
	return bz + (w1 + w2 + w3) * amp

const MAX_FX_SPECKS: int = 32

# Loaded manifest metadata
var _asset_id: String = ""
var _canonical_size: Vector3i = Vector3i(96, 96, 48)
var _working_size: Vector3i = Vector3i(96, 96, 48)
var _max_z: int = 1
var _base_slice_count: int = 36
var _base_z_scale: float = 1.0
var _canonical_dz: float = 0.0
var _scale_used: float = 1.0
var _export_scale: float = 1.0
var _normal_convention: String = "opengl"
var _pivot_origin: String = "center"
var _sorting: Dictionary = {}
var _palette_lock: Dictionary = {"enabled": false, "palette_id": "", "colors": []}
var _palette_rgb: PackedVector3Array = PackedVector3Array()
var _palette_oklab: PackedVector3Array = PackedVector3Array()

var _parts: Array[Dictionary] = []
var _sockets: Array[Dictionary] = []
var _clips: Dictionary = {}
var _clip_order: Array[String] = []
var _attach_deltas: Dictionary = {}
var _socket_deltas: Dictionary = {}
var _part_visibility: Dictionary = {}
var _part_angles: Dictionary = {}
var _ground_speed_by_clip: Dictionary = {}

# v1.6.6 M2: 5-channel world-space pose stack, gyro stabilization, follow-through, actuators & collapse
var _pose_layers: Dictionary = {}
var _applying_composed_pose: bool = false
var _pose_xy_scale: float = 1.0
var _pose_alt_vox: float = 0.0
var _base_deform_shear_xy: Vector2 = Vector2.ZERO
var _base_deform_squash_z: float = 1.0
var _base_deform_twist_z: float = 0.0
var _external_clip_driver: bool = false
var _part_deform_scales: Dictionary = {}
var _part_deform_base_part: Dictionary = {}
var _part_follow_through: Dictionary = {}
var _part_follow_through_yaws: Dictionary = {}
var _part_actuators: Dictionary = {}
var _part_actuator_states: Dictionary = {}
var _collapse_active: bool = false
var _collapse_elapsed: float = 0.0
var _collapse_duration: float = 0.85
var _collapse_lateral_shift_px: float = 5.0
var _collapse_dust_timer: float = 0.0
var _rotor_blur_alpha: float = 0.0
var _rotor_blur_angle_rad: float = 0.0
var _rotor_blur_radius_px: float = 16.0
var _rotor_blur_offset_px: Vector2 = Vector2.ZERO
var _rotor_blur_blades: int = 2
var _chassis_body: RefCounted = null
var _turret_ctrl: RefCounted = null
var _distance_gait: RefCounted = null
var _walker_body: RefCounted = null
var _fixed_wing_body: RefCounted = null
var _rotor_blur_state: RefCounted = null
var _hover_float_body: RefCounted = null
var _chain_body: RefCounted = null
var _ballistic_hop_body: RefCounted = null
var _organic_wave_body: RefCounted = null
var _orbit_path_body: RefCounted = null
var _signal_beacon: RefCounted = null
var _last_gyro_turret_id: String = ""
var _last_gyro_turret_scale: float = -1.0

# Per-instance animation, recoil, kinetics, and alternating fire state (never shared across nodes)
var _anim_time: float = 0.0
var _clip_time: float = 0.0
var _wave_time: float = 0.0
var _ripple_active: bool = false
var _ripple_dir: Vector2 = Vector2.RIGHT
var _ripple_amp: float = 0.0
var _ripple_freq: float = 18.0
var _ripple_elapsed: float = 0.0
var _ripple_duration: float = 0.32
var _scatter_active: bool = false
var _scatter_animating: bool = false
var _scatter_time: float = 0.0
var _scatter_impulse: float = 42.0
var _scatter_gravity: float = 140.0
var _scatter_seed: int = 1
var _scatter_max_time: float = 2.0
var _build_active: bool = false
var _build_elapsed: float = 0.0
var _build_duration: float = 0.85
var _build_drop_px: float = 42.0
var _build_twist_rad: float = 0.65
var _blink_time: float = 0.0
var _deform_spring: SpringVec3 = SpringVec3.new()
var _deform_spring_active: bool = false
var _buoyancy_body: BuoyancyBody2D = BuoyancyBody2D.new()
var _buoyancy_heave_z: float = 0.0
var _flexible_prop_body: FlexiblePropBody2D = FlexiblePropBody2D.new()
var _rotorcraft_body: RotorcraftBody2D = RotorcraftBody2D.new()
var _rotor_registered_id: String = ""
var _rotor_wake_registered_id: String = ""
var _rotor_terrain_ref: WeakRef = null
var _water_time_sec: float = 0.0
var _water_shallow_rgb: Vector3 = Vector3(0.20, 0.52, 0.62)
var _palette_rows_tex: Texture2D = null
var _palette_row_count: int = 0
var _palette_row_cols: int = 0
var _socket_decals: Dictionary = {}
var _recoil_by_part: Dictionary = {}
var _fire_cursor_by_key: Dictionary = {}

# Rendering resources & pooled RenderingServer canvas items
var _shader: Shader = null
var _fast_shader: Shader = null
var _fast_ready: bool = true
var _shadow_shader: Shader = null
var _shadow_material: ShaderMaterial = null
var _empty_tex: ImageTexture = null
var _shadow_group: CanvasGroup = null
var _reflection_group: CanvasGroup = null
var _stack_root_rid: RID
var _shadow_root_rid: RID
var _reflection_root_rid: RID
var _fx_rid: RID = RID()
var _fx_under_rid: RID = RID()
var _fx_glow_rid: RID = RID()
var _fx_under_glow_rid: RID = RID()
var _fx_glow_mat: CanvasItemMaterial = null
var _next_vfx_instance_id: int = 1
const MAX_BAYER_RECTS_PER_UNIT: int = 2048
var _oval_shadow_rid: RID
var _slice_rids: Array[RID] = []
var _shadow_rids: Array[RID] = []
var _reflection_rids: Array[RID] = []
var _fx_specks: Array[Dictionary] = []
var _vfx_instances: Array[Dictionary] = []
var _dust_fx_cooldown: float = 0.0
var _fx_rng := RandomNumberGenerator.new()

# v1.6.7 X2: Zero-VRAM silhouette hit-flash & local hitstop state
var _hit_flash_timer: float = 0.0
var _hit_flash_duration: float = 0.0
var _hit_flash_amount: float = 0.0
var _hit_flash_rgb: Vector3 = Vector3(1.0, 0.97, 0.90)
var _hitstop_timer: float = 0.0

var _external_outline_parent_rid: RID
var _external_shadow_parent_rid: RID
var _external_reflection_parent_rid: RID
var _external_eff_scale: float = 1.0
var _has_active_shadow: bool = false
var _has_active_reflection: bool = false

# Persistent batch-ID encoding state (survives _clear_loaded_asset() / load_manifest())
var _batch_encode_id_alpha: bool = false
var _batch_unit_id_5b: int = 0

# Persistent unified-terrain & point-light state (survives _clear_loaded_asset() / load_manifest())
var _unit_world_pos: Vector3 = Vector3.ZERO
var _terrain_pixel_scale: float = 0.0
var _terrain_binding_enabled: bool = false
var _terrain_heights_wet_tex: Texture2D = null
var _terrain_fow_tex: Texture2D = null
var _terrain_fow_enabled: bool = false
var _terrain_map_min_xy: Vector2 = Vector2(-512.0, -512.0)
var _terrain_map_size_xy: Vector2 = Vector2(1024.0, 1024.0)
var _terrain_grid_dims: Vector2 = Vector2(129.0, 129.0)
var _terrain_cell_size_vox: float = 8.0
var _terrain_z_min_vox: float = -32.0
var _terrain_z_max_vox: float = 64.0
var _terrain_voxel_step_z: float = 1.5
var _terrain_water_level_z: float = 0.0
var _terrain_cam_yaw_rad: float = 0.0
var _terrain_xray_enabled: bool = true
var _terrain_xray_color: Color = Color(0.35, 0.78, 1.0, 1.0)
var _terrain_conforming_shadows: bool = true
var _point_light_count: int = 0
var _point_light_pos_rad: PackedVector4Array = PackedVector4Array()
var _point_light_col_int: PackedVector4Array = PackedVector4Array()
var _searchlight_count: int = 0
var _searchlight_origin_cone: PackedVector4Array = PackedVector4Array()
var _searchlight_target_range: PackedVector4Array = PackedVector4Array()
var _searchlight_col_int: PackedVector4Array = PackedVector4Array()

# Dirty-pose CPU sleep signature
var _pose_sig_i64: int = 0
var _has_pose_sig: bool = false

var _outline_viewport: SubViewport = null
var _outline_vp_root: Node2D = null
var _outline_sprite: Sprite2D = null
var _outline_material: ShaderMaterial = null

var _dirty: bool = true
var _loading_manifest: bool = false


func _init() -> void:
	_fx_rng.seed = 15702
	_point_light_pos_rad.resize(16)
	_point_light_pos_rad.fill(Vector4.ZERO)
	_point_light_col_int.resize(16)
	_point_light_col_int.fill(Vector4.ZERO)
	_searchlight_origin_cone.resize(4)
	_searchlight_origin_cone.fill(Vector4.ZERO)
	_searchlight_target_range.resize(4)
	_searchlight_target_range.fill(Vector4.ZERO)
	_searchlight_col_int.resize(4)
	_searchlight_col_int.fill(Vector4.ZERO)


func _ready() -> void:
	_ensure_render_scaffolding()
	if not manifest_path.is_empty() and _parts.is_empty():
		load_manifest(manifest_path)
	_mark_dirty()
	_sync_process()


func _exit_tree() -> void:
	_unregister_rotor_terrain_sources()
	if _fx_glow_rid.is_valid():
		RenderingServer.canvas_item_set_material(_fx_glow_rid, RID())
		RenderingServer.free_rid(_fx_glow_rid)
		_fx_glow_rid = RID()
	if _fx_under_glow_rid.is_valid():
		RenderingServer.canvas_item_set_material(_fx_under_glow_rid, RID())
		RenderingServer.free_rid(_fx_under_glow_rid)
		_fx_under_glow_rid = RID()
	_fx_glow_mat = null
	if _fx_rid.is_valid():
		RenderingServer.free_rid(_fx_rid)
		_fx_rid = RID()
	if _fx_under_rid.is_valid():
		RenderingServer.free_rid(_fx_under_rid)
		_fx_under_rid = RID()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		_unregister_rotor_terrain_sources()
		_free_render_rids()


func _effective_wave_amp() -> float:
	if not phase_lag_wave:
		return 0.0
	return phase_lag_amp if phase_lag_amp > 0.001 else 1.5


func _is_phase_lag_active() -> bool:
	return phase_lag_wave and _effective_wave_amp() > 0.001


func _sync_process() -> void:
	var fx_active: bool = (
		(not _fx_specks.is_empty())
		or (not _vfx_instances.is_empty())
		or (_hit_flash_timer > 0.0)
		or (_hitstop_timer > 0.0)
		or (_dust_fx_cooldown > 0.0)
		or (_rotor_blur_alpha > 0.001)
	)
	var active: bool = fx_active or _deform_spring_active or _collapse_active or (
		not _parts.is_empty() and (
			auto_animate
			or not _recoil_by_part.is_empty()
			or not _part_actuators.is_empty()
			or not _part_follow_through.is_empty()
			or _scatter_animating
			or _build_active
			or _ripple_active
			or _is_phase_lag_active()
			or emissive_blink_period > 0.001
		)
	)
	set_process(active)


func _process(delta: float) -> void:
	var in_hitstop: bool = _hitstop_timer > 0.0
	step_fx_and_hit_state(delta)
	var hitstop_started: bool = (not in_hitstop) and (_hitstop_timer > 0.0)
	if hitstop_started:
		_hitstop_timer = maxf(0.0, _hitstop_timer - maxf(0.0, _safe_finite_float(delta, 0.0)))
	if in_hitstop or hitstop_started:
		if _dirty and not _parts.is_empty():
			_render_stack()
		_sync_process()
		return
	var needs_update: bool = _dirty
	if _deform_spring_active:
		var sp_pos: Vector3 = _deform_spring.step(delta)
		if _deform_spring.is_settled():
			_deform_spring.pos = _deform_spring.target
			_deform_spring.vel = Vector3.ZERO
			sp_pos = _deform_spring.target
			_deform_spring_active = false
		if sp_pos.length_squared() <= 1e-10 and not _deform_spring_active:
			clear_pose_layer("deform_spring")
		else:
			set_pose_layer("deform_spring", Vector2(sp_pos.x, sp_pos.y), clampf(1.0 + sp_pos.z, 0.05, 3.0), 0.0, 0.0, 1.0, false, false)
		needs_update = true
	if _collapse_active:
		step_building_collapse(delta)
		needs_update = true
	if _parts.is_empty():
		_sync_process()
		return
	if not _part_actuators.is_empty():
		var act_res: Dictionary = step_actuators(delta)
		if not act_res.is_empty():
			needs_update = true
	if auto_animate:
		_anim_time += delta
		if not _external_clip_driver:
			_clip_time += delta
		if water_reflection_enabled and not _terrain_binding_enabled:
			_water_time_sec += delta
			for p in _parts:
				var frm: ShaderMaterial = p.get("fast_reflection_material", null)
				if frm != null:
					frm.set_shader_parameter("water_time_sec", _water_time_sec)
		needs_update = true
	if not _part_follow_through.is_empty():
		_step_follow_through(delta)
		needs_update = true
	if _is_phase_lag_active():
		_wave_time += delta
		needs_update = true
	if emissive_blink_period > 0.001:
		_blink_time += delta
		needs_update = true
	if _ripple_active:
		_ripple_elapsed += delta
		if _ripple_elapsed >= _ripple_duration:
			_ripple_active = false
			_ripple_elapsed = 0.0
		needs_update = true
	if _build_active:
		_build_elapsed += delta
		if _build_elapsed >= _build_duration:
			_build_active = false
			_build_elapsed = _build_duration
		needs_update = true
	if _scatter_animating:
		_scatter_time += delta
		if _scatter_time >= _scatter_max_time:
			_scatter_animating = false
		needs_update = true
	if not _recoil_by_part.is_empty():
		_step_recoil(delta)
		needs_update = true
	if needs_update:
		_render_stack()
	_sync_process()


func set_render_mode(mode: int) -> void:
	render_mode = mode


static func _safe_finite_float(val: Variant, fallback: float) -> float:
	var t: int = typeof(val)
	if t != TYPE_INT and t != TYPE_FLOAT:
		return fallback
	var f: float = float(val)
	return f if is_finite(f) else fallback


static func _safe_finite_vec2(val: Variant, fallback: Vector2) -> Vector2:
	if val is Vector2:
		var v: Vector2 = val as Vector2
		if is_finite(v.x) and is_finite(v.y):
			return v
	return fallback


static func _safe_finite_color(val: Variant, fallback: Color) -> Color:
	if val is Color:
		var c: Color = val as Color
		if is_finite(c.r) and is_finite(c.g) and is_finite(c.b) and is_finite(c.a):
			return c
	return fallback


func _resolve_unit_world_scale() -> float:
	return (pixel_scale / _terrain_pixel_scale) if (_terrain_binding_enabled and _terrain_pixel_scale > 0.001) else 1.0


func _push_terrain_uniforms_to_material(fm: ShaderMaterial, include_textures: bool = true) -> void:
	if fm == null:
		return
	fm.set_shader_parameter("terrain_binding_enabled", _terrain_binding_enabled)
	if include_textures:
		fm.set_shader_parameter("terrain_heights_wet_tex", _terrain_heights_wet_tex if _terrain_heights_wet_tex != null else _empty_tex)
		fm.set_shader_parameter("terrain_fow_tex", _terrain_fow_tex if _terrain_fow_tex != null else _empty_tex)
	fm.set_shader_parameter("terrain_fow_enabled", _terrain_fow_enabled)
	fm.set_shader_parameter("fow_visible_in_explored", fow_visible_in_explored)
	fm.set_shader_parameter("terrain_map_min_xy", _terrain_map_min_xy)
	fm.set_shader_parameter("terrain_map_size_xy", _terrain_map_size_xy)
	fm.set_shader_parameter("terrain_grid_dims", _terrain_grid_dims)
	fm.set_shader_parameter("terrain_cell_size_vox", _terrain_cell_size_vox)
	fm.set_shader_parameter("terrain_z_min_vox", _terrain_z_min_vox)
	fm.set_shader_parameter("terrain_z_max_vox", _terrain_z_max_vox)
	fm.set_shader_parameter("terrain_voxel_step_z", _terrain_voxel_step_z)
	fm.set_shader_parameter("terrain_water_level_z", _terrain_water_level_z)
	fm.set_shader_parameter("terrain_cam_yaw_rad", _terrain_cam_yaw_rad)
	fm.set_shader_parameter("terrain_xray_enabled", _terrain_xray_enabled)
	fm.set_shader_parameter("terrain_xray_color", Vector3(_terrain_xray_color.r, _terrain_xray_color.g, _terrain_xray_color.b))
	fm.set_shader_parameter("terrain_conforming_shadows", _terrain_conforming_shadows)
	fm.set_shader_parameter("unit_world_scale", _resolve_unit_world_scale())


func set_terrain_binding(binding: Dictionary) -> void:
	var old_enabled: bool = _terrain_binding_enabled
	var old_conforming: bool = _terrain_conforming_shadows
	var old_z_min: float = _terrain_z_min_vox
	var old_z_max: float = _terrain_z_max_vox
	var old_wl: float = _terrain_water_level_z
	var old_tps: float = _terrain_pixel_scale

	if binding.has("water_time_sec"):
		_water_time_sec = _safe_finite_float(binding.get("water_time_sec", _water_time_sec), _water_time_sec)
	if binding.has("water_shallow_rgb"):
		var ws_v: Variant = binding.get("water_shallow_rgb", null)
		if ws_v is Vector3:
			var ws3: Vector3 = ws_v as Vector3
			if is_finite(ws3.x) and is_finite(ws3.y) and is_finite(ws3.z):
				_water_shallow_rgb = ws3
		elif ws_v is Color:
			var wsc: Color = ws_v as Color
			if is_finite(wsc.r) and is_finite(wsc.g) and is_finite(wsc.b):
				_water_shallow_rgb = Vector3(wsc.r, wsc.g, wsc.b)
	if binding.has("searchlight_count") or binding.has("searchlight_origin_cone") or binding.has("searchlight_target_range") or binding.has("searchlight_col_int"):
		var sl_cnt: int = int(_safe_finite_float(binding.get("searchlight_count", _searchlight_count), float(_searchlight_count)))
		var sl_oc_v: Variant = binding.get("searchlight_origin_cone", _searchlight_origin_cone)
		var sl_tr_v: Variant = binding.get("searchlight_target_range", _searchlight_target_range)
		var sl_ci_v: Variant = binding.get("searchlight_col_int", _searchlight_col_int)
		var sl_oc: PackedVector4Array = (sl_oc_v as PackedVector4Array) if (sl_oc_v is PackedVector4Array) else _searchlight_origin_cone
		var sl_tr: PackedVector4Array = (sl_tr_v as PackedVector4Array) if (sl_tr_v is PackedVector4Array) else _searchlight_target_range
		var sl_ci: PackedVector4Array = (sl_ci_v as PackedVector4Array) if (sl_ci_v is PackedVector4Array) else _searchlight_col_int
		set_searchlights(sl_cnt, sl_oc, sl_tr, sl_ci)
	if binding.has("vpl_light_steps"):
		set_vpl_light_steps(int(_safe_finite_float(binding.get("vpl_light_steps", vpl_light_steps), float(vpl_light_steps))))

	var new_enabled: bool = bool(binding.get("enabled", false))
	_terrain_binding_enabled = new_enabled
	if not new_enabled:
		_terrain_pixel_scale = 0.0
		_terrain_heights_wet_tex = null
		_terrain_fow_tex = null
		_terrain_fow_enabled = false
	else:
		var hw_v: Variant = binding.get("heights_wet_tex", _terrain_heights_wet_tex)
		_terrain_heights_wet_tex = (hw_v as Texture2D) if (hw_v is Texture2D) else null
		var ft_v: Variant = binding.get("fow_tex", null)
		_terrain_fow_tex = (ft_v as Texture2D) if (ft_v is Texture2D) else null
		_terrain_fow_enabled = bool(binding.get("fow_enabled", false))
		_terrain_map_min_xy = _safe_finite_vec2(binding.get("map_min_xy", _terrain_map_min_xy), Vector2(-512.0, -512.0))
		var msz: Vector2 = _safe_finite_vec2(binding.get("map_size_xy", _terrain_map_size_xy), Vector2(1024.0, 1024.0))
		_terrain_map_size_xy = Vector2(maxf(1.0, msz.x), maxf(1.0, msz.y))
		var gds: Vector2 = _safe_finite_vec2(binding.get("grid_dims", _terrain_grid_dims), Vector2(129.0, 129.0))
		_terrain_grid_dims = Vector2(maxf(2.0, gds.x), maxf(2.0, gds.y))
		_terrain_cell_size_vox = maxf(0.1, _safe_finite_float(binding.get("cell_size_vox", _terrain_cell_size_vox), 8.0))
		_terrain_z_min_vox = _safe_finite_float(binding.get("z_min_vox", _terrain_z_min_vox), -32.0)
		_terrain_z_max_vox = _safe_finite_float(binding.get("z_max_vox", _terrain_z_max_vox), 64.0)
		_terrain_voxel_step_z = maxf(0.5, _safe_finite_float(binding.get("voxel_step_z", _terrain_voxel_step_z), 1.5))
		_terrain_water_level_z = _safe_finite_float(binding.get("water_level_z", _terrain_water_level_z), 0.0)
		_terrain_cam_yaw_rad = _safe_finite_float(binding.get("cam_yaw_rad", _terrain_cam_yaw_rad), 0.0)
		_terrain_xray_enabled = bool(binding.get("xray_enabled", _terrain_xray_enabled))
		_terrain_xray_color = _safe_finite_color(binding.get("xray_color", _terrain_xray_color), Color(0.35, 0.78, 1.0, 1.0))
		_terrain_conforming_shadows = bool(binding.get("conforming_shadows", _terrain_conforming_shadows))
		var tps_in: float = _safe_finite_float(binding.get("terrain_pixel_scale", _terrain_pixel_scale), 0.0)
		_terrain_pixel_scale = tps_in if tps_in > 0.001 else 0.0

	for p in _parts:
		_push_terrain_uniforms_to_material(p.get("fast_material", null), true)
		_push_terrain_uniforms_to_material(p.get("fast_shadow_material", null), true)
		var frm: ShaderMaterial = p.get("fast_reflection_material", null)
		if frm != null:
			_push_terrain_uniforms_to_material(frm, true)
			frm.set_shader_parameter("water_time_sec", _water_time_sec)
			frm.set_shader_parameter("water_reflection_tint", _water_shallow_rgb)

	var bounds_dirty: bool = (
		old_enabled != _terrain_binding_enabled
		or old_conforming != _terrain_conforming_shadows
		or absf(old_z_min - _terrain_z_min_vox) > 1e-4
		or absf(old_z_max - _terrain_z_max_vox) > 1e-4
		or absf(old_wl - _terrain_water_level_z) > 1e-4
		or absf(old_tps - _terrain_pixel_scale) > 1e-4
	)
	if bounds_dirty:
		_has_pose_sig = false
		_mark_dirty()


func set_unit_world_pos(wpos: Vector3) -> void:
	if not (is_finite(wpos.x) and is_finite(wpos.y) and is_finite(wpos.z)):
		return
	var old_z: float = _unit_world_pos.z
	_unit_world_pos = wpos
	for p in _parts:
		var fast_mat: ShaderMaterial = p.get("fast_material", null)
		if fast_mat != null:
			fast_mat.set_shader_parameter("unit_world_pos", _unit_world_pos)
		var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
		if fast_sh_mat != null:
			fast_sh_mat.set_shader_parameter("unit_world_pos", _unit_world_pos)
		var fast_refl_mat: ShaderMaterial = p.get("fast_reflection_material", null)
		if fast_refl_mat != null:
			fast_refl_mat.set_shader_parameter("unit_world_pos", _unit_world_pos)
	if _terrain_binding_enabled and _terrain_conforming_shadows and roundi(wpos.z) != roundi(old_z):
		_mark_dirty()
	elif water_reflection_enabled and absf(wpos.z - old_z) > 1e-4:
		_mark_dirty()


func set_unified_point_lights(count: int, pos_rad: PackedVector4Array, col_int: PackedVector4Array) -> void:
	_point_light_count = clampi(mini(count, mini(pos_rad.size(), col_int.size())), 0, 16)
	if _point_light_pos_rad.size() != 16:
		_point_light_pos_rad.resize(16)
	if _point_light_col_int.size() != 16:
		_point_light_col_int.resize(16)
	for i in range(16):
		if i < _point_light_count:
			var pr: Vector4 = pos_rad[i]
			var ci: Vector4 = col_int[i]
			_point_light_pos_rad[i] = pr if (is_finite(pr.x) and is_finite(pr.y) and is_finite(pr.z) and is_finite(pr.w)) else Vector4.ZERO
			_point_light_col_int[i] = ci if (is_finite(ci.x) and is_finite(ci.y) and is_finite(ci.z) and is_finite(ci.w)) else Vector4.ZERO
		else:
			_point_light_pos_rad[i] = Vector4.ZERO
			_point_light_col_int[i] = Vector4.ZERO
	for p in _parts:
		var fast_mat: ShaderMaterial = p.get("fast_material", null)
		if fast_mat != null:
			fast_mat.set_shader_parameter("u_point_light_count", _point_light_count)
			fast_mat.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
			fast_mat.set_shader_parameter("u_point_light_col_int", _point_light_col_int)


func _push_searchlights_to_material(fm: ShaderMaterial) -> void:
	if fm == null:
		return
	fm.set_shader_parameter("u_searchlight_count", _searchlight_count)
	fm.set_shader_parameter("u_searchlight_origin_cone", _searchlight_origin_cone)
	fm.set_shader_parameter("u_searchlight_target_range", _searchlight_target_range)
	fm.set_shader_parameter("u_searchlight_col_int", _searchlight_col_int)


func set_searchlights(
	count: int,
	origin_cone: PackedVector4Array,
	target_range: PackedVector4Array,
	col_int: PackedVector4Array
) -> void:
	_searchlight_count = clampi(mini(count, mini(origin_cone.size(), mini(target_range.size(), col_int.size()))), 0, 4)
	if _searchlight_origin_cone.size() != 4:
		_searchlight_origin_cone.resize(4)
	if _searchlight_target_range.size() != 4:
		_searchlight_target_range.resize(4)
	if _searchlight_col_int.size() != 4:
		_searchlight_col_int.resize(4)
	for i in range(4):
		if i < _searchlight_count:
			var oc: Vector4 = origin_cone[i]
			var tr: Vector4 = target_range[i]
			var ci: Vector4 = col_int[i]
			_searchlight_origin_cone[i] = oc if (is_finite(oc.x) and is_finite(oc.y) and is_finite(oc.z) and is_finite(oc.w)) else Vector4.ZERO
			_searchlight_target_range[i] = tr if (is_finite(tr.x) and is_finite(tr.y) and is_finite(tr.z) and is_finite(tr.w)) else Vector4.ZERO
			_searchlight_col_int[i] = ci if (is_finite(ci.x) and is_finite(ci.y) and is_finite(ci.z) and is_finite(ci.w)) else Vector4.ZERO
		else:
			_searchlight_origin_cone[i] = Vector4.ZERO
			_searchlight_target_range[i] = Vector4.ZERO
			_searchlight_col_int[i] = Vector4.ZERO
	for p in _parts:
		_push_searchlights_to_material(p.get("fast_material", null))
	_mark_dirty()


func set_vpl_light_steps(steps: int) -> void:
	vpl_light_steps = clampi(steps, 0, 32)


func get_root_part_id() -> String:
	if _parts.is_empty():
		return ""
	var ids: Dictionary = {}
	for p in _parts:
		ids[str(p["id"])] = true
	for p in _parts:
		var par_id: String = str(p.get("parent_id", ""))
		if par_id.is_empty() or not ids.has(par_id):
			return str(p["id"])
	return str(_parts[0]["id"])


func set_batch_id_encoding(encode_alpha: bool, uid_5b: int) -> void:
	var clamped_uid: int = clampi(uid_5b, 0, 30)
	if _batch_encode_id_alpha == encode_alpha and _batch_unit_id_5b == clamped_uid:
		return
	_batch_encode_id_alpha = encode_alpha
	_batch_unit_id_5b = clamped_uid
	_has_pose_sig = false
	_update_part_shader_uniforms()


func _mark_dirty() -> void:
	_dirty = true
	if is_inside_tree():
		_render_stack()
	_sync_process()


func get_buoyancy_body() -> BuoyancyBody2D:
	return _buoyancy_body


func get_buoyancy_heave_z() -> float:
	return _buoyancy_body.heave_z if _buoyancy_body != null else _buoyancy_heave_z


func step_buoyancy(
	dt: float,
	world_xy: Vector2,
	heading_rad: float,
	terrain_node: Node = null,
	forward_speed_norm: float = 0.0,
	yaw_rate_rad: float = 0.0,
	time_sec: float = -1.0
) -> Dictionary:
	if not buoyancy_enabled:
		return {
			"heave_z": _buoyancy_heave_z,
			"pitch_rad": _buoyancy_body.pitch_rad,
			"roll_rad": _buoyancy_body.roll_rad,
		}
	_buoyancy_body.radius = buoyancy_radius
	_buoyancy_body.tilt_gain = buoyancy_tilt
	_buoyancy_body.ease_rate = buoyancy_ease
	_buoyancy_body.bank_gain = buoyancy_bank_gain
	_buoyancy_body.bow_rise_gain = buoyancy_bow_rise_gain

	var eff_wl: float = _terrain_water_level_z if _terrain_binding_enabled else water_level_z
	var sampler: Callable
	if terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("sample_water_wave_z"):
		var raw_wl: Variant = terrain_node.get("_water_level_z")
		if (raw_wl is int or raw_wl is float) and is_finite(float(raw_wl)):
			eff_wl = float(raw_wl)
		var t_arg: float = time_sec
		sampler = func(pt: Vector2) -> float:
			return float(terrain_node.call("sample_water_wave_z", pt, t_arg))
	else:
		var t_loc: float = (_water_time_sec if auto_animate else 0.0) if time_sec < 0.0 else time_sec
		var amp_loc: float = buoyancy_wave_amp
		var wl_loc: float = eff_wl
		sampler = func(pt: Vector2) -> float:
			return sample_default_water_wave_z(pt, t_loc, amp_loc, wl_loc)

	var res: Dictionary = _buoyancy_body.step(
		world_xy,
		heading_rad,
		dt,
		sampler,
		forward_speed_norm,
		yaw_rate_rad,
		eff_wl
	)
	var p_rad: float = float(res["pitch_rad"])
	var r_rad: float = float(res["roll_rad"])
	var h_ang: float = heading_rad if is_finite(heading_rad) else 0.0
	var fwd := Vector2(cos(h_ang), sin(h_ang))
	var rgt := Vector2(-fwd.y, fwd.x)
	var tilt_world_xy: Vector2 = -fwd * sin(p_rad) + rgt * sin(r_rad)
	var stack_h: float = maxf(4.0, float(_max_z) * _resolve_world_dz_per_slice() * restack_spacing * slice_spread)
	_buoyancy_heave_z = float(res["heave_z"])
	set_pose_layer("buoyancy", tilt_world_xy * stack_h, clampf(cos(p_rad) * cos(r_rad), 0.65, 1.0), 0.0, 0.0, 1.0, false, false)
	return res


func get_flexible_prop_body() -> FlexiblePropBody2D:
	return _flexible_prop_body


func get_rotorcraft_body() -> RotorcraftBody2D:
	return _rotorcraft_body


func _unregister_rotor_terrain_sources() -> void:
	var terr_obj: Object = _rotor_terrain_ref.get_ref() if _rotor_terrain_ref != null else null
	if terr_obj != null and is_instance_valid(terr_obj):
		if not _rotor_registered_id.is_empty() and terr_obj.has_method("unregister_rotor_downwash_source"):
			terr_obj.call("unregister_rotor_downwash_source", _rotor_registered_id)
		if not _rotor_wake_registered_id.is_empty() and terr_obj.has_method("unregister_water_wake_source"):
			terr_obj.call("unregister_water_wake_source", _rotor_wake_registered_id)
	_rotor_registered_id = ""
	_rotor_wake_registered_id = ""
	_rotor_terrain_ref = null


func reset_flexible_prop() -> void:
	_flexible_prop_body.reset()
	clear_pose_layer("flex_prop")


func reset_rotorcraft() -> void:
	_unregister_rotor_terrain_sources()
	_rotorcraft_body.reset()
	clear_pose_layer("rotorcraft")


func step_flexible_prop(
	dt: float,
	world_xy: Vector2,
	terrain_node: Node = null,
	time_sec: float = -1.0,
	phase_seed: float = 0.0
) -> Dictionary:
	_flexible_prop_body.stiffness = flexible_stiffness
	_flexible_prop_body.damping = flexible_damping
	_flexible_prop_body.max_bend_px = flexible_max_bend_px
	_flexible_prop_body.force_gain = flexible_force_gain

	var force_xy := Vector2.ZERO
	if terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("sample_air_force_xy"):
		var raw_f: Variant = terrain_node.call("sample_air_force_xy", world_xy, time_sec, phase_seed)
		if raw_f is Vector2:
			force_xy = raw_f as Vector2

	var res: Dictionary = _flexible_prop_body.step(force_xy, dt)
	var bend_w: Vector2 = res["bend_xy"]
	set_pose_layer("flex_prop", bend_w, clampf(float(res["squash_z"]), 0.05, 3.0), 0.0, 0.0, 1.0, false, false)
	return res


func step_rotorcraft(
	dt: float,
	target_vel_xy: Vector2,
	target_alt_vox: float,
	terrain_node: Node = null,
	rotor_id: String = ""
) -> Dictionary:
	var res: Dictionary = _rotorcraft_body.step(target_vel_xy, target_alt_vox, dt)
	var p_rad: float = float(res["pitch_rad"])
	var r_rad: float = float(res["roll_rad"])
	var h_ang: float = float(res["heading_rad"])
	var fwd := Vector2(cos(h_ang), sin(h_ang))
	var rgt := Vector2(-fwd.y, fwd.x)
	var tilt_world_xy: Vector2 = -fwd * sin(p_rad) + rgt * sin(r_rad)
	var stack_h: float = maxf(4.0, float(_max_z) * _resolve_world_dz_per_slice() * restack_spacing * slice_spread)
	set_pose_layer("rotorcraft", tilt_world_xy * stack_h, clampf(cos(p_rad) * cos(r_rad), 0.65, 1.0), 0.0, 0.0, 1.0, false, false)

	if terrain_node != null and is_instance_valid(terrain_node):
		var eff_id: String = rotor_id.strip_edges()
		if eff_id.is_empty():
			eff_id = "rotor_%d" % get_instance_id()
		var old_terr: Object = _rotor_terrain_ref.get_ref() if _rotor_terrain_ref != null else null
		if old_terr != null and is_instance_valid(old_terr) and (old_terr != terrain_node or _rotor_registered_id != eff_id):
			if not _rotor_registered_id.is_empty() and old_terr.has_method("unregister_rotor_downwash_source"):
				old_terr.call("unregister_rotor_downwash_source", _rotor_registered_id)
			if not _rotor_wake_registered_id.is_empty() and old_terr.has_method("unregister_water_wake_source"):
				old_terr.call("unregister_water_wake_source", _rotor_wake_registered_id)
			_rotor_wake_registered_id = ""
		_rotor_terrain_ref = weakref(terrain_node)
		var pos_cur: Vector2 = res["pos_xy"]
		var alt_cur: float = float(res["alt_vox"])
		if terrain_node.has_method("register_rotor_downwash_source"):
			terrain_node.call(
				"register_rotor_downwash_source",
				eff_id,
				pos_cur,
				alt_cur,
				_rotorcraft_body.downwash_strength,
				_rotorcraft_body.downwash_radius_vox,
				_rotorcraft_body.ge_height_vox
			)
			_rotor_registered_id = eff_id
		var wake_id: String = eff_id + "_wash"
		var low_over_water: bool = (
			alt_cur < _rotorcraft_body.ge_height_vox * 1.5
			and terrain_node.has_method("is_flooded")
			and bool(terrain_node.call("is_flooded", pos_cur.x, pos_cur.y))
		)
		if low_over_water and terrain_node.has_method("register_water_wake_source"):
			var spd_v: float = float(res["speed"])
			terrain_node.call("register_water_wake_source", wake_id, pos_cur, fwd, maxf(4.0, spd_v * 0.5), 10.0, 10.0, false)
			_rotor_wake_registered_id = wake_id
		elif not _rotor_wake_registered_id.is_empty() and terrain_node.has_method("unregister_water_wake_source"):
			terrain_node.call("unregister_water_wake_source", _rotor_wake_registered_id)
			_rotor_wake_registered_id = ""
	return res


func set_external_batch_targets(outline_rid: RID, shadow_rid: RID, eff_scale: float, rebuild_standalone: bool = true, reflection_rid: RID = RID()) -> void:
	if outline_rid.is_valid():
		if _outline_viewport != null and is_instance_valid(_outline_viewport):
			_outline_viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
			if _outline_viewport.get_parent() == self:
				remove_child(_outline_viewport)
			_outline_viewport.queue_free()
		_outline_viewport = null
		_outline_vp_root = null
		if _outline_sprite != null and is_instance_valid(_outline_sprite):
			if _outline_sprite.get_parent() == self:
				remove_child(_outline_sprite)
			_outline_sprite.queue_free()
		_outline_sprite = null
		_outline_material = null
		if shadow_rid.is_valid() and _shadow_group != null and is_instance_valid(_shadow_group):
			_shadow_group.visible = false
			if _shadow_group.get_parent() == self:
				remove_child(_shadow_group)
			_shadow_group.queue_free()
			_shadow_group = null
		if reflection_rid.is_valid() and _reflection_group != null and is_instance_valid(_reflection_group):
			_reflection_group.visible = false
			if _reflection_group.get_parent() == self:
				remove_child(_reflection_group)
			_reflection_group.queue_free()
			_reflection_group = null

		_external_outline_parent_rid = outline_rid
		_external_shadow_parent_rid = shadow_rid
		_external_reflection_parent_rid = reflection_rid
		_external_eff_scale = maxf(0.05, eff_scale)

		if _stack_root_rid.is_valid():
			RenderingServer.canvas_item_set_parent(_stack_root_rid, _external_outline_parent_rid)
			RenderingServer.canvas_item_set_transform(_stack_root_rid, Transform2D.IDENTITY)
		if _shadow_root_rid.is_valid():
			if _external_shadow_parent_rid.is_valid():
				RenderingServer.canvas_item_set_parent(_shadow_root_rid, _external_shadow_parent_rid)
			elif is_inside_tree():
				RenderingServer.canvas_item_set_parent(_shadow_root_rid, get_canvas_item())
			RenderingServer.canvas_item_set_transform(_shadow_root_rid, Transform2D.IDENTITY)
		if _reflection_root_rid.is_valid():
			if _external_reflection_parent_rid.is_valid():
				RenderingServer.canvas_item_set_parent(_reflection_root_rid, _external_reflection_parent_rid)
			elif is_inside_tree():
				RenderingServer.canvas_item_set_parent(_reflection_root_rid, get_canvas_item())
			RenderingServer.canvas_item_set_transform(_reflection_root_rid, Transform2D.IDENTITY)
		_configure_fx_over_rids()
		if _fx_under_rid.is_valid() and is_inside_tree():
			_configure_fx_under_rid()
		if _fx_under_glow_rid.is_valid() and is_inside_tree():
			_configure_fx_under_glow_rid()
		_mark_dirty()
		return

	_hide_unused_rids(0, 0, 0)
	if _oval_shadow_rid.is_valid():
		RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
	if _shadow_root_rid.is_valid():
		RenderingServer.canvas_item_set_visible(_shadow_root_rid, false)
		if is_inside_tree():
			RenderingServer.canvas_item_set_parent(_shadow_root_rid, get_canvas_item())
			RenderingServer.canvas_item_set_transform(_shadow_root_rid, Transform2D.IDENTITY)
	if _reflection_root_rid.is_valid():
		RenderingServer.canvas_item_set_visible(_reflection_root_rid, false)
		if is_inside_tree():
			RenderingServer.canvas_item_set_parent(_reflection_root_rid, get_canvas_item())
			RenderingServer.canvas_item_set_transform(_reflection_root_rid, Transform2D.IDENTITY)
	if _stack_root_rid.is_valid() and is_inside_tree():
		RenderingServer.canvas_item_set_parent(_stack_root_rid, get_canvas_item())
		RenderingServer.canvas_item_set_transform(_stack_root_rid, Transform2D.IDENTITY)
		RenderingServer.canvas_item_set_visible(_stack_root_rid, true)
	_external_outline_parent_rid = RID()
	_external_shadow_parent_rid = RID()
	_external_reflection_parent_rid = RID()
	_external_eff_scale = 1.0
	_has_pose_sig = false
	_configure_fx_over_rids()
	if _fx_under_rid.is_valid() and is_inside_tree():
		_configure_fx_under_rid()
	if _fx_under_glow_rid.is_valid() and is_inside_tree():
		_configure_fx_under_glow_rid()

	var enc_xray_detach: bool = outline_mode > 0
	for p in _parts:
		var fast_mat: ShaderMaterial = p.get("fast_material", null)
		if fast_mat != null:
			fast_mat.set_shader_parameter("encode_xray_alpha_tag", enc_xray_detach)
		var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
		if fast_sh_mat != null:
			fast_sh_mat.set_shader_parameter("encode_xray_alpha_tag", false)

	if rebuild_standalone and is_inside_tree() and not is_queued_for_deletion():
		_ensure_render_scaffolding()
		_mark_dirty()


func _free_render_rids() -> void:
	for rid in _slice_rids:
		if rid.is_valid():
			RenderingServer.free_rid(rid)
	_slice_rids.clear()
	for rid in _shadow_rids:
		if rid.is_valid():
			RenderingServer.free_rid(rid)
	_shadow_rids.clear()
	for rid in _reflection_rids:
		if rid.is_valid():
			RenderingServer.free_rid(rid)
	_reflection_rids.clear()
	if _oval_shadow_rid.is_valid():
		RenderingServer.free_rid(_oval_shadow_rid)
		_oval_shadow_rid = RID()
	if _shadow_root_rid.is_valid():
		RenderingServer.free_rid(_shadow_root_rid)
		_shadow_root_rid = RID()
	if _reflection_root_rid.is_valid():
		RenderingServer.free_rid(_reflection_root_rid)
		_reflection_root_rid = RID()
	if _stack_root_rid.is_valid():
		RenderingServer.free_rid(_stack_root_rid)
		_stack_root_rid = RID()
	if _fx_glow_rid.is_valid():
		RenderingServer.canvas_item_set_material(_fx_glow_rid, RID())
		RenderingServer.free_rid(_fx_glow_rid)
		_fx_glow_rid = RID()
	if _fx_under_glow_rid.is_valid():
		RenderingServer.canvas_item_set_material(_fx_under_glow_rid, RID())
		RenderingServer.free_rid(_fx_under_glow_rid)
		_fx_under_glow_rid = RID()
	_fx_glow_mat = null
	if _fx_rid.is_valid():
		RenderingServer.free_rid(_fx_rid)
		_fx_rid = RID()
	if _fx_under_rid.is_valid():
		RenderingServer.free_rid(_fx_under_rid)
		_fx_under_rid = RID()
	_fx_specks.clear()
	_vfx_instances.clear()
	_parts.clear()
	_socket_decals.clear()
	_palette_rows_tex = null
	_reflection_group = null
	_fast_shader = null
	_shader = null
	_shadow_shader = null
	_shadow_material = null


func _ensure_render_scaffolding() -> void:
	if _empty_tex == null:
		var empty_img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
		empty_img.set_pixel(0, 0, Color(0.0, 0.0, 0.0, 0.0))
		_empty_tex = ImageTexture.create_from_image(empty_img)

	if _shader == null:
		_shader = _load_stack_shader()

	if _fast_shader == null:
		_fast_shader = _load_fast_shader()

	if _shadow_shader == null:
		_shadow_shader = Shader.new()
		_shadow_shader.code = """shader_type canvas_item;
uniform vec3 shadow_rgb = vec3(0.0);
void fragment() {
	float a = texture(TEXTURE, UV).a;
	COLOR = vec4(shadow_rgb, (a >= 0.5) ? 1.0 : 0.0);
}
"""
	if _shadow_material == null:
		_shadow_material = ShaderMaterial.new()
		_shadow_material.shader = _shadow_shader

	if _shadow_group == null and is_inside_tree() and not _external_shadow_parent_rid.is_valid():
		_shadow_group = CanvasGroup.new()
		_shadow_group.name = "_ShadowGroup"
		_shadow_group.z_index = -1
		_shadow_group.z_as_relative = true
		_shadow_group.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(_shadow_group, false, Node.INTERNAL_MODE_FRONT)

	if not _shadow_root_rid.is_valid() and is_inside_tree():
		_shadow_root_rid = RenderingServer.canvas_item_create()
		var sh_root_parent: RID = _external_shadow_parent_rid if _external_shadow_parent_rid.is_valid() else (_shadow_group.get_canvas_item() if _shadow_group != null else get_canvas_item())
		RenderingServer.canvas_item_set_parent(_shadow_root_rid, sh_root_parent)
		RenderingServer.canvas_item_set_z_index(_shadow_root_rid, 0)
		RenderingServer.canvas_item_set_default_texture_filter(
			_shadow_root_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)

	if not _stack_root_rid.is_valid() and is_inside_tree():
		_stack_root_rid = RenderingServer.canvas_item_create()
		var st_root_parent: RID = _external_outline_parent_rid if _external_outline_parent_rid.is_valid() else get_canvas_item()
		RenderingServer.canvas_item_set_parent(_stack_root_rid, st_root_parent)
		RenderingServer.canvas_item_set_z_index(_stack_root_rid, 0)
		RenderingServer.canvas_item_set_default_texture_filter(
			_stack_root_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)


func _load_stack_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("sprite_stack.gdshader"))
	if not manifest_path.is_empty():
		candidates.append(manifest_path.get_base_dir().path_join("godot/sprite_stack.gdshader"))
	candidates.append("res://adapters/godot/sprite_stack.gdshader")
	candidates.append("res://godot/sprite_stack.gdshader")

	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res := ResourceLoader.load(cand)
			if res is Shader:
				return res
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


func _load_fast_shader() -> Shader:
	var candidates: Array[String] = []
	var script_obj: Script = get_script() as Script
	if script_obj != null and not script_obj.resource_path.is_empty():
		candidates.append(script_obj.resource_path.get_base_dir().path_join("sprite_stack_fast.gdshader"))
	if not manifest_path.is_empty():
		candidates.append(manifest_path.get_base_dir().path_join("godot/sprite_stack_fast.gdshader"))
	candidates.append("res://adapters/godot/sprite_stack_fast.gdshader")
	candidates.append("res://godot/sprite_stack_fast.gdshader")

	for cand in candidates:
		if ResourceLoader.exists(cand):
			var res := ResourceLoader.load(cand)
			if res is Shader:
				return res
		if FileAccess.file_exists(cand):
			var code: String = FileAccess.get_file_as_string(cand)
			if not code.is_empty():
				var sh := Shader.new()
				sh.code = code
				return sh
	return null


static func _pack_12b(lo: int, hi: int) -> float:
	var l_c: int = clampi(lo, 0, 4095)
	var h_c: int = clampi(hi, 0, 4095)
	return float(l_c | (h_c << 12))


static func _build_slice_lut_tex(
	sw: int,
	sh: int,
	fc: int,
	spf: int,
	atlas: Dictionary
) -> ImageTexture:
	var atlas_w: int = int(atlas.get("width", 0))
	var atlas_h: int = int(atlas.get("height", 0))
	if atlas_w > 4095 or atlas_h > 4095 or sw > 4095 or sh > 4095:
		push_warning("SpriteStack2D: atlas/slice (%dx%d, slice %dx%d) exceeds 12-bit LUT limit (4095 px); rejecting fast-mode LUT." % [atlas_w, atlas_h, sw, sh])
		return null
	var total: int = maxi(1, fc * spf)
	var cols: int = int(atlas["cols"])
	var origin_x: int = int(atlas["origin_x"])
	var origin_y: int = int(atlas["origin_y"])
	var stride_x: int = int(atlas["stride_x"])
	var stride_y: int = int(atlas["stride_y"])
	var tight_rects: Array = atlas.get("tight_rects", [])
	var lut: PackedInt32Array = atlas.get("z_remap_lut", PackedInt32Array())

	var src_xs := PackedInt32Array(); src_xs.resize(total)
	var src_ys := PackedInt32Array(); src_ys.resize(total)
	var tr_xs := PackedInt32Array(); tr_xs.resize(total)
	var tr_ys := PackedInt32Array(); tr_ys.resize(total)
	var tr_ws := PackedInt32Array(); tr_ws.resize(total)
	var tr_hs := PackedInt32Array(); tr_hs.resize(total)
	var empties := PackedByteArray(); empties.resize(total)

	for aidx in range(total):
		var phys_idx: int = lut[aidx] if (aidx < lut.size()) else aidx
		var col: int = phys_idx % cols
		var row: int = phys_idx / cols
		var sx: int = origin_x + col * stride_x
		var sy: int = origin_y + row * stride_y
		var tx: int = 0
		var ty: int = 0
		var tw: int = sw
		var th: int = sh
		if phys_idx >= 0 and phys_idx < tight_rects.size():
			var tr: Vector4i = tight_rects[phys_idx]
			tx = tr.x
			ty = tr.y
			tw = tr.z
			th = tr.w
		var tw_c: int = maxi(0, tw)
		var th_c: int = maxi(0, th)
		if (
			sx < 0 or sx > 4095 or sy < 0 or sy > 4095
			or tx < 0 or tx > 4095 or ty < 0 or ty > 4095
			or tw_c > 4095 or th_c > 4095
		):
			push_warning("SpriteStack2D: LUT entry %d (src=%d,%d tight=%d,%d,%d,%d) exceeds 12-bit range [0..4095]; rejecting fast-mode LUT." % [aidx, sx, sy, tx, ty, tw_c, th_c])
			return null
		src_xs[aidx] = sx
		src_ys[aidx] = sy
		tr_xs[aidx] = tx
		tr_ys[aidx] = ty
		tr_ws[aidx] = tw_c
		tr_hs[aidx] = th_c
		empties[aidx] = 1 if (tw <= 0 or th <= 0) else 0

	var img := Image.create(total, 1, false, Image.FORMAT_RGBAF)
	for f in range(maxi(1, fc)):
		var base_idx: int = f * spf
		var prev_run: int = 0
		for lz in range(spf):
			var idx: int = base_idx + lz
			if idx >= total:
				break
			var is_emp: int = empties[idx]
			var run_len: int = 1
			if lz > 0:
				var prev: int = idx - 1
				if is_emp != 0 and empties[prev] != 0:
					run_len = mini(4095, prev_run + 1)
				elif (
					is_emp == 0 and empties[prev] == 0
					and tr_xs[idx] == tr_xs[prev] and tr_ys[idx] == tr_ys[prev]
					and tr_ws[idx] == tr_ws[prev] and tr_hs[idx] == tr_hs[prev]
				):
					run_len = mini(4095, prev_run + 1)
			prev_run = run_len
			img.set_pixel(idx, 0, Color(
				_pack_12b(src_xs[idx], src_ys[idx]),
				_pack_12b(tr_xs[idx], tr_ys[idx]),
				_pack_12b(tr_ws[idx], tr_hs[idx]),
				_pack_12b(run_len, is_emp)
			))
	return ImageTexture.create_from_image(img)


static func _extract_deform_params(params: Dictionary) -> Dictionary:
	var shear_v: Vector2 = Vector2.ZERO
	if params.has("shear_xy") and params["shear_xy"] is Vector2:
		shear_v = params["shear_xy"] as Vector2
	else:
		shear_v = Vector2(
			_safe_finite_float(params.get("shear_x", 0.0), 0.0),
			_safe_finite_float(params.get("shear_y", 0.0), 0.0)
		)
	var wave_amp: Vector2 = Vector2.ZERO
	if params.has("wave_amp_xy") and params["wave_amp_xy"] is Vector2:
		wave_amp = params["wave_amp_xy"] as Vector2
	else:
		wave_amp = Vector2(
			_safe_finite_float(params.get("wave_amp_x", 0.0), 0.0),
			_safe_finite_float(params.get("wave_amp_y", 0.0), 0.0)
		)
	return {
		"shear_xy": shear_v,
		"twist_z": _safe_finite_float(params.get("twist_z", 0.0), 0.0),
		"squash_z": maxf(0.05, _safe_finite_float(params.get("squash_z", 1.0), 1.0)),
		"wave_amp_xy": wave_amp,
		"wave_freq": _safe_finite_float(params.get("wave_freq", 1.0), 1.0),
		"wave_phase": _safe_finite_float(params.get("wave_phase", 0.0), 0.0),
		"wave_anchor_z": clampf(_safe_finite_float(params.get("wave_anchor_z", 0.0), 0.0), 0.0, 0.99),
		"z_base": _safe_finite_float(params.get("z_base", 0.0), 0.0),
		"z_span": maxf(1.0, _safe_finite_float(params.get("z_span", 1.0), 1.0)),
	}


static func deform_point_3d(p: Vector3, params: Dictionary) -> Vector3:
	var dp: Dictionary = _extract_deform_params(params)
	var z_base: float = dp["z_base"]
	var z_span: float = dp["z_span"]
	var safe_dsz: float = dp["squash_z"]
	var anchor: float = dp["wave_anchor_z"]
	var u: float = clampf((p.z - z_base) / z_span, 0.0, 1.0)
	var th: float = float(dp["twist_z"]) * u
	var ct: float = cos(th)
	var st: float = sin(th)
	var rx: float = ct * p.x - st * p.y
	var ry: float = st * p.x + ct * p.y
	var aw: float = maxf(0.0, u - anchor) / maxf(1e-4, 1.0 - anchor)
	var wave_s: float = aw * sin(TAU * (float(dp["wave_freq"]) * u - float(dp["wave_phase"])))
	var shear_xy: Vector2 = dp["shear_xy"]
	var wave_amp_xy: Vector2 = dp["wave_amp_xy"]
	return Vector3(
		rx + shear_xy.x * u + wave_amp_xy.x * wave_s,
		ry + shear_xy.y * u + wave_amp_xy.y * wave_s,
		z_base + (p.z - z_base) * safe_dsz
	)


static func undeform_point_3d(p: Vector3, params: Dictionary) -> Vector3:
	var dp: Dictionary = _extract_deform_params(params)
	var z_base: float = dp["z_base"]
	var z_span: float = dp["z_span"]
	var safe_dsz: float = dp["squash_z"]
	var anchor: float = dp["wave_anchor_z"]
	var z_src: float = z_base + (p.z - z_base) / safe_dsz
	var u: float = clampf((z_src - z_base) / z_span, 0.0, 1.0)
	var aw: float = maxf(0.0, u - anchor) / maxf(1e-4, 1.0 - anchor)
	var wave_s: float = aw * sin(TAU * (float(dp["wave_freq"]) * u - float(dp["wave_phase"])))
	var shear_xy: Vector2 = dp["shear_xy"]
	var wave_amp_xy: Vector2 = dp["wave_amp_xy"]
	var qx: float = p.x - shear_xy.x * u - wave_amp_xy.x * wave_s
	var qy: float = p.y - shear_xy.y * u - wave_amp_xy.y * wave_s
	var th: float = -float(dp["twist_z"]) * u
	var ct: float = cos(th)
	var st: float = sin(th)
	return Vector3(
		ct * qx - st * qy,
		st * qx + ct * qy,
		z_src
	)


func configure_deform_spring(stiffness: float, damping: float) -> void:
	if is_finite(stiffness):
		_deform_spring.stiffness = maxf(0.0, stiffness)
	if is_finite(damping):
		_deform_spring.damping = maxf(0.0, damping)


func trigger_deform_spring_impulse(dv: Vector3) -> void:
	_deform_spring.impulse(dv)
	_deform_spring_active = not _deform_spring.is_settled()
	_sync_process()


func set_deform_spring_target(t: Vector3) -> void:
	if not (is_finite(t.x) and is_finite(t.y) and is_finite(t.z)):
		return
	_deform_spring.target = t
	_deform_spring_active = not _deform_spring.is_settled()
	_sync_process()


func reset_deform_spring() -> void:
	_deform_spring.reset(Vector3.ZERO)
	_deform_spring_active = false
	_base_deform_shear_xy = Vector2.ZERO
	_base_deform_squash_z = 1.0
	_pose_layers.erase("deform_spring")
	_recompute_composed_pose()
	_sync_process()
	_mark_dirty()


static func compute_quad_bounds_for_part(
	sw: int,
	sh: int,
	piv: Vector2,
	world_pos: Vector2,
	sr_eff: float,
	squash_y: float,
	z0_e: int,
	z1_e: int,
	native_eff_step: float,
	world_dz_per_slice: float,
	restack_mul: float,
	k_x: float,
	k_y: float,
	kin_pad_x: float = 0.0,
	kin_pad_y: float = 0.0,
	margin: float = 2.0,
	sh_pad_x: float = 0.0,
	sh_pad_y_up: float = 0.0,
	sh_pad_y_down: float = 0.0,
	deform_squash_z_val: float = 1.0,
	z_water_offset_px: float = 0.0,
	ripple_pad_px: float = 0.0,
	clip_z_offset_val: float = 0.0
) -> Dictionary:
	var dsz_up: float = maxf(1.0, deform_squash_z_val)
	var corner_r: float = Vector2(maxf(piv.x, float(sw) - piv.x), maxf(piv.y, float(sh) - piv.y)).length() * sr_eff
	var part_r: float = world_pos.length() + corner_r
	var half_w: float = ceilf(part_r + kin_pad_x) + margin
	var down_h: float = ceilf(part_r * squash_y + maxf(0.0, float(-z0_e)) * native_eff_step * dsz_up + kin_pad_y) + margin
	var up_h: float = ceilf(part_r * squash_y + maxf(0.0, float(maxi(0, z1_e - 1))) * native_eff_step * dsz_up + kin_pad_y) + margin
	var max_z_abs: float = maxf(absf(float(z0_e)), float(maxi(0, z1_e - 1))) * dsz_up
	var max_z_phys: float = max_z_abs * world_dz_per_slice * restack_mul
	var sh_pad: float = max_z_phys * sqrt(k_x * k_x + k_y * k_y)
	var main_rect := Rect2(-half_w, -up_h, 2.0 * half_w, up_h + down_h)
	var sh_rect := Rect2(
		-(half_w + sh_pad + sh_pad_x),
		-(down_h + sh_pad * squash_y + sh_pad_y_up),
		2.0 * (half_w + sh_pad + sh_pad_x),
		2.0 * (down_h + sh_pad * squash_y) + sh_pad_y_up + sh_pad_y_down
	)
	var r_pad_x: float = ceilf(absf(ripple_pad_px) * 1.5)
	var r_pad_y: float = ceilf(absf(ripple_pad_px))
	var dsz_lo: float = clampf(deform_squash_z_val, 0.05, 1.0)
	var eff_clip_z: float = clip_z_offset_val if clip_z_offset_val > 0.0001 else 0.0
	var z_phys_step_val: float = maxf(1e-4, world_dz_per_slice * restack_mul)
	var clip_shift_px: float = eff_clip_z * (native_eff_step / z_phys_step_val)
	var z_lo_raw: float = float(z0_e) * native_eff_step * (dsz_lo if z0_e >= 0 else dsz_up)
	var z_lo_term: float = maxf(0.0, z_lo_raw - clip_shift_px) if eff_clip_z > 0.0 else z_lo_raw
	var z_hi_raw: float = float(maxi(0, z1_e - 1)) * native_eff_step * dsz_up
	var z_hi_term: float = maxf(0.0, z_hi_raw - clip_shift_px) if eff_clip_z > 0.0 else z_hi_raw
	var stack_h_px: float = float(maxi(0, z1_e - z0_e)) * native_eff_step * dsz_up
	var z_refl_shift: float = -2.0 * z_water_offset_px
	var r_y_lo: float = -part_r * squash_y + z_lo_term + z_refl_shift - kin_pad_y - r_pad_y - margin
	var r_y_hi: float = part_r * squash_y + z_hi_term + z_refl_shift + kin_pad_y + r_pad_y + margin
	var refl_down: float = maxf(r_y_hi, down_h + 2.0 * absf(z_water_offset_px) + stack_h_px + r_pad_y + margin)
	var refl_rect := Rect2(
		-(half_w + r_pad_x),
		minf(r_y_lo, refl_down),
		2.0 * (half_w + r_pad_x),
		maxf(1.0, refl_down - minf(r_y_lo, refl_down))
	)
	return {
		"half_w": half_w,
		"up_h": up_h,
		"down_h": down_h,
		"sh_pad": sh_pad,
		"main_rect": main_rect,
		"shadow_rect": sh_rect,
		"reflection_rect": refl_rect,
	}


func _load_texture_path(img_path: String) -> Texture2D:
	if img_path.is_empty():
		return null
	if ResourceLoader.exists(img_path):
		var res := ResourceLoader.load(img_path)
		if res is Texture2D:
			return res
	if FileAccess.file_exists(img_path):
		var img := Image.load_from_file(img_path)
		if img != null and not img.is_empty():
			return ImageTexture.create_from_image(img)
	return null


func _clear_loaded_asset() -> void:
	_parts.clear()
	_fast_ready = true
	_sockets.clear()
	_clips.clear()
	_clip_order.clear()
	_attach_deltas.clear()
	_socket_deltas.clear()
	current_clip = ""
	_clip_time = 0.0
	_wave_time = 0.0
	_ripple_active = false
	_ripple_elapsed = 0.0
	_scatter_active = false
	_scatter_animating = false
	_scatter_time = 0.0
	_recoil_by_part.clear()
	_fire_cursor_by_key.clear()
	_part_visibility.clear()
	_part_angles.clear()
	_ground_speed_by_clip.clear()
	_part_deform_scales.clear()
	_part_deform_base_part.clear()
	_part_follow_through.clear()
	_part_follow_through_yaws.clear()
	_part_actuators.clear()
	_part_actuator_states.clear()
	_last_gyro_turret_id = ""
	_last_gyro_turret_scale = -1.0
	_palette_rgb = PackedVector3Array()
	_palette_oklab = PackedVector3Array()
	_has_active_shadow = false
	_has_active_reflection = false
	_has_pose_sig = false
	_hide_unused_rids(0, 0, 0)
	if _oval_shadow_rid.is_valid():
		RenderingServer.canvas_item_clear(_oval_shadow_rid)
	if _shadow_root_rid.is_valid():
		RenderingServer.canvas_item_set_visible(_shadow_root_rid, false)
	if _reflection_root_rid.is_valid():
		RenderingServer.canvas_item_set_visible(_reflection_root_rid, false)


func _resolve_atlas_origin(
	img_w: int,
	img_h: int,
	cols: int,
	rows: int,
	sw: int,
	sh: int,
	pad: int
) -> Vector2i:
	var expected_inner_w: int = cols * sw + maxi(0, cols - 1) * pad
	var expected_outer_w: int = cols * sw + (cols + 1) * pad
	var ox: int = pad if (img_w == expected_outer_w and img_w != expected_inner_w) else 0

	var expected_inner_h: int = rows * sh + maxi(0, rows - 1) * pad
	var expected_outer_h: int = rows * sh + (rows + 1) * pad
	var oy: int = pad if (img_h == expected_outer_h and img_h != expected_inner_h) else 0
	return Vector2i(ox, oy)


static func _srgb_to_linear(c: float) -> float:
	var cc: float = clampf(c, 0.0, 1.0)
	return (cc / 12.92) if (cc <= 0.04045) else pow((cc + 0.055) / 1.055, 2.4)


static func _rgb_to_oklab(rgb: Vector3) -> Vector3:
	var r: float = _srgb_to_linear(rgb.x)
	var g: float = _srgb_to_linear(rgb.y)
	var b: float = _srgb_to_linear(rgb.z)

	var l_lin: float = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
	var m_lin: float = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
	var s_lin: float = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

	var l: float = pow(maxf(l_lin, 0.0), 1.0 / 3.0)
	var m: float = pow(maxf(m_lin, 0.0), 1.0 / 3.0)
	var s: float = pow(maxf(s_lin, 0.0), 1.0 / 3.0)

	return Vector3(
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
	)


func _build_palette_arrays(colors_raw: Array) -> void:
	_palette_rgb = PackedVector3Array()
	_palette_oklab = PackedVector3Array()
	for raw_item in colors_raw:
		if _palette_rgb.size() >= 64:
			break
		var hex_str: String = str(raw_item).strip_edges()
		if not hex_str.is_valid_html_color():
			continue
		var col := Color.html(hex_str)
		var v_rgb := Vector3(col.r, col.g, col.b)
		_palette_rgb.append(v_rgb)
		_palette_oklab.append(_rgb_to_oklab(v_rgb))


static func _normalize_motion_spec(raw_motion: Variant, legacy_type: String) -> Dictionary:
	var leg: String = legacy_type.strip_edges().to_lower()
	var defaults: Dictionary = {
		"mode": "static",
		"axis": "z",
		"direction": 1,
		"speed_deg_s": 0.0,
		"sweep_deg": 60.0,
		"frame_count": 1,
		"symmetry_period": 360,
		"pause_sec": 0.6,
		"stroke_px": 4.0,
	}
	if leg == "turret":
		defaults = {"mode": "sweep", "axis": "z", "direction": 1, "speed_deg_s": 83.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360, "pause_sec": 0.6, "stroke_px": 4.0}
	elif leg == "rotor":
		defaults = {"mode": "spin", "axis": "z", "direction": 1, "speed_deg_s": 470.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360, "pause_sec": 0.6, "stroke_px": 4.0}
	elif leg == "radar":
		defaults = {"mode": "spin", "axis": "z", "direction": 1, "speed_deg_s": 106.0, "sweep_deg": 60.0, "frame_count": 1, "symmetry_period": 360, "pause_sec": 0.6, "stroke_px": 4.0}

	if typeof(raw_motion) != TYPE_DICTIONARY:
		return defaults
	var m: Dictionary = raw_motion
	var mode_str: String = str(m.get("mode", defaults["mode"])).strip_edges().to_lower()
	if mode_str != "static" and mode_str != "spin" and mode_str != "sweep" and mode_str != "scan_pause" and mode_str != "piston":
		mode_str = defaults["mode"]
	var axis_str: String = str(m.get("axis", defaults["axis"])).strip_edges().to_lower()
	if axis_str != "z" and axis_str != "x" and axis_str != "y":
		axis_str = defaults["axis"]
	var dir_val: int = -1 if int(m.get("direction", defaults["direction"])) < 0 else 1
	var sym_raw: int = int(m.get("symmetry_period", defaults["symmetry_period"]))
	var sym_val: int = sym_raw if (sym_raw == 90 or sym_raw == 180 or sym_raw == 360) else 360
	var pause_sec: float = clampf(_safe_finite_float(m.get("pause_sec", defaults["pause_sec"]), 0.6), 0.0, 30.0)
	var stroke_px: float = clampf(_safe_finite_float(m.get("stroke_px", defaults["stroke_px"]), 4.0), 0.0, 64.0)
	return {
		"mode": mode_str,
		"axis": axis_str,
		"direction": dir_val,
		"speed_deg_s": float(m.get("speed_deg_s", defaults["speed_deg_s"])),
		"sweep_deg": float(m.get("sweep_deg", defaults["sweep_deg"])),
		"frame_count": maxi(1, int(m.get("frame_count", defaults["frame_count"]))),
		"symmetry_period": sym_val,
		"pause_sec": pause_sec,
		"stroke_px": stroke_px,
	}


static func _normalize_recoil_spec(raw_recoil: Variant) -> Dictionary:
	if typeof(raw_recoil) != TYPE_DICTIONARY:
		return {"enabled": false, "distance_px": 6.0, "duration_ms": 180, "fire_mode": "alternate", "rpm": 120}
	var r: Dictionary = raw_recoil
	var fm: String = str(r.get("fire_mode", "alternate")).strip_edges().to_lower()
	return {
		"enabled": bool(r.get("enabled", false)),
		"distance_px": clampf(float(r.get("distance_px", 6.0)), 0.0, 64.0),
		"duration_ms": clampi(int(r.get("duration_ms", 180)), 40, 2000),
		"fire_mode": "simultaneous" if fm == "simultaneous" else "alternate",
		"rpm": clampi(int(r.get("rpm", 120)), 10, 2400),
	}


## Load an exported VoxelStack `metadata.json` manifest and all part atlases.
func load_manifest(path: String) -> Error:
	if path.is_empty() or not FileAccess.file_exists(path):
		push_error("SpriteStack2D: manifest file not found: %s" % path)
		return ERR_FILE_NOT_FOUND

	var json_text: String = FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(json_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("SpriteStack2D: invalid JSON in manifest: %s" % path)
		return ERR_PARSE_ERROR

	var meta: Dictionary = parsed
	if str(meta.get("schema", "")).begins_with("vsvox-manifest"):
		push_error("SpriteStack2D: Path B vsvox-manifest is not supported by Path A load_manifest(): %s" % path)
		return ERR_INVALID_DATA
	var raw_parts_check: Variant = meta.get("parts", [])
	if typeof(raw_parts_check) != TYPE_ARRAY or (raw_parts_check as Array).is_empty():
		push_error("SpriteStack2D: manifest has no Path A parts array: %s" % path)
		return ERR_INVALID_DATA
	var has_slice_atlas_part: bool = false
	for raw_p_check in (raw_parts_check as Array):
		if typeof(raw_p_check) != TYPE_DICTIONARY:
			continue
		var p_check: Dictionary = raw_p_check
		var files_check: Variant = p_check.get("files", {})
		var color_raw: Variant = (files_check as Dictionary).get("color", null) if typeof(files_check) == TYPE_DICTIONARY else null
		if typeof(color_raw) == TYPE_STRING and not str(color_raw).strip_edges().is_empty():
			has_slice_atlas_part = true
			break
	if not has_slice_atlas_part:
		push_error("SpriteStack2D: manifest missing Path A slice-atlas files.color entries: %s" % path)
		return ERR_INVALID_DATA

	_ensure_render_scaffolding()
	_clear_loaded_asset()
	_loading_manifest = true
	manifest_path = path
	_loading_manifest = false

	var base_dir: String = path.get_base_dir()

	_asset_id = str(meta.get("asset_id", "stacked_asset"))
	var cs_arr: Array = meta.get("canonical_size", [96, 96, 48])
	_canonical_size = Vector3i(
		int(cs_arr[0]) if cs_arr.size() > 0 else 96,
		int(cs_arr[1]) if cs_arr.size() > 1 else 96,
		int(cs_arr[2]) if cs_arr.size() > 2 else 48
	)
	var ws_arr: Array = meta.get("working_size", cs_arr)
	_working_size = Vector3i(
		int(ws_arr[0]) if ws_arr.size() > 0 else _canonical_size.x,
		int(ws_arr[1]) if ws_arr.size() > 1 else _canonical_size.y,
		int(ws_arr[2]) if ws_arr.size() > 2 else _canonical_size.z
	)

	_max_z = maxi(1, int(meta.get("slice_count", 1)))
	_base_slice_count = maxi(1, int(meta.get("base_slice_count", _max_z)))
	_base_z_scale = maxf(0.1, float(meta.get("base_z_scale", meta.get("z_scale", 1.0))))
	_canonical_dz = float(meta.get("canonical_dz", 0.0))
	_scale_used = float(meta.get("scale_used", 1.0))
	if _scale_used <= 0.0:
		_scale_used = 1.0
	_export_scale = float(meta.get("export_scale", 1.0))
	if _export_scale <= 0.0:
		_export_scale = 1.0
	_normal_convention = str(meta.get("normal_convention", "opengl")).strip_edges().to_lower()
	_pivot_origin = str(meta.get("pivot_origin", "center")).strip_edges().to_lower()
	_sorting = meta.get("sorting", {}) if typeof(meta.get("sorting", {})) == TYPE_DICTIONARY else {}

	var raw_pl: Variant = meta.get("palette_lock", {})
	if typeof(raw_pl) == TYPE_DICTIONARY:
		var pl_dict: Dictionary = raw_pl
		var colors_arr: Array = pl_dict.get("colors", []) if typeof(pl_dict.get("colors", [])) == TYPE_ARRAY else []
		_palette_lock = {
			"enabled": bool(pl_dict.get("enabled", false)),
			"palette_id": str(pl_dict.get("palette_id", "")),
			"colors": colors_arr.duplicate(),
		}
		_build_palette_arrays(colors_arr)
		palette_lock_override = bool(_palette_lock["enabled"])
	else:
		_palette_lock = {"enabled": false, "palette_id": "", "colors": []}
		palette_lock_override = false

	var loaded_color_tex_count: int = 0
	var raw_parts: Variant = meta.get("parts", [])
	if typeof(raw_parts) == TYPE_ARRAY:
		for raw_p in raw_parts:
			if typeof(raw_p) != TYPE_DICTIONARY:
				continue
			var p: Dictionary = raw_p
			var pid: String = str(p.get("id", "base_hull"))
			var files_dict: Dictionary = p.get("files", {}) if typeof(p.get("files", {})) == TYPE_DICTIONARY else {}
			var color_rel: Variant = files_dict.get("color", null)
			var normal_rel: Variant = files_dict.get("normal", null)
			var emissive_rel: Variant = files_dict.get("emissive", null)
			var team_rel: Variant = files_dict.get("team_mask", null)

			var color_tex: Texture2D = _load_texture_path(base_dir.path_join(str(color_rel))) if color_rel != null else null
			if color_tex != null:
				loaded_color_tex_count += 1
			var normal_tex: Texture2D = _load_texture_path(base_dir.path_join(str(normal_rel))) if normal_rel != null else null
			var emissive_tex: Texture2D = _load_texture_path(base_dir.path_join(str(emissive_rel))) if emissive_rel != null else null
			var team_tex: Texture2D = _load_texture_path(base_dir.path_join(str(team_rel))) if team_rel != null else null

			var ss_arr: Array = p.get("slice_size", [64, 64])
			var sw: int = maxi(1, int(ss_arr[0]) if ss_arr.size() > 0 else 64)
			var sh: int = maxi(1, int(ss_arr[1]) if ss_arr.size() > 1 else 64)
			var slice_count: int = maxi(1, int(p.get("slice_count", 1)))
			var motion: Dictionary = _normalize_motion_spec(p.get("motion", null), str(p.get("motion_type", "static")))
			var fc: int = maxi(1, int(p.get("frame_count", motion.get("frame_count", 1))))
			var spf: int = maxi(1, int(p.get("slices_per_frame", slice_count / fc)))

			var atlas_dict: Dictionary = p.get("atlas", {}) if typeof(p.get("atlas", {})) == TYPE_DICTIONARY else {}
			var cols: int = maxi(1, int(atlas_dict.get("cols", 1)))
			var rows: int = maxi(1, int(atlas_dict.get("rows", 1)))
			var pad: int = maxi(0, int(atlas_dict.get("cell_padding", 0)))
			var stride_x: int = maxi(sw, int(atlas_dict.get("stride_x", sw + pad)))
			var stride_y: int = maxi(sh, int(atlas_dict.get("stride_y", sh + pad)))
			var tex_w: int = int(color_tex.get_width()) if color_tex != null else int(atlas_dict.get("width", cols * sw))
			var tex_h: int = int(color_tex.get_height()) if color_tex != null else int(atlas_dict.get("height", rows * sh))
			var origin: Vector2i = _resolve_atlas_origin(tex_w, tex_h, cols, rows, sw, sh, pad)

			var piv_arr: Array = p.get("pivot_xy", [sw * 0.5, sh * 0.5])
			var att_arr: Array = p.get("attach_offset_xy", [0.0, 0.0])
			var anc_arr: Array = p.get("local_anchor_xy", [0.0, 0.0])
			var raw_parent: Variant = p.get("parent_id", null)
			var parent_id: String = ""
			if raw_parent != null and str(raw_parent) != "":
				parent_id = str(raw_parent)
			elif pid != "base_hull":
				parent_id = "base_hull"

			var z_offset: int = int(p.get("z_offset", p.get("z_start", 0)))
			_max_z = maxi(_max_z, z_offset + spf)

			var mat := ShaderMaterial.new()
			if _shader != null:
				mat.shader = _shader
			mat.set_shader_parameter("normal_tex", normal_tex if normal_tex != null else _empty_tex)
			mat.set_shader_parameter("emissive_tex", emissive_tex if emissive_tex != null else _empty_tex)
			mat.set_shader_parameter("team_tex", team_tex if team_tex != null else _empty_tex)

			var gs_arr: Array = p.get("grid_size", [_working_size.x, _working_size.y])
			var tb_arr: Array = p.get("tight_box_xy", [0, 0, sw, sh])
			var raw_tr: Variant = atlas_dict.get("tight_rects", [])
			var tight_rects: Array[Vector4i] = []
			if typeof(raw_tr) == TYPE_ARRAY:
				for tr_item in raw_tr:
					if typeof(tr_item) == TYPE_ARRAY and (tr_item as Array).size() >= 4:
						var tr_arr: Array = tr_item
						tight_rects.append(Vector4i(int(tr_arr[0]), int(tr_arr[1]), int(tr_arr[2]), int(tr_arr[3])))
					else:
						tight_rects.append(Vector4i(0, 0, sw, sh))

			var z_remap_lut := PackedInt32Array()
			var raw_lut: Variant = atlas_dict.get("z_remap_lut", [])
			if typeof(raw_lut) == TYPE_ARRAY:
				for lut_item in (raw_lut as Array):
					z_remap_lut.append(int(lut_item))

			var atlas_meta: Dictionary = {
				"layout": str(atlas_dict.get("layout", "grid")),
				"cols": cols,
				"rows": rows,
				"width": tex_w,
				"height": tex_h,
				"cell_padding": pad,
				"stride_x": stride_x,
				"stride_y": stride_y,
				"origin_x": origin.x,
				"origin_y": origin.y,
				"tight_rects": tight_rects,
				"z_remap_lut": z_remap_lut,
			}
			var slice_lut_tex: ImageTexture = null
			var fast_mat: ShaderMaterial = null
			var fast_sh_mat: ShaderMaterial = null
			if tex_w > 4095 or tex_h > 4095 or sw > 4095 or sh > 4095:
				_fast_ready = false
				push_warning("SpriteStack2D: part '%s' atlas (%dx%d, slice %dx%d) exceeds 12-bit LUT limit (4095 px); disabling SINGLE_QUAD_FAST and falling back to LEGACY_PER_SLICE." % [pid, tex_w, tex_h, sw, sh])
			else:
				slice_lut_tex = _build_slice_lut_tex(sw, sh, fc, spf, atlas_meta)
				if slice_lut_tex == null:
					_fast_ready = false
				else:
					# Allocate TWO independent ShaderMaterials per part for SingleQuadFast:
					# fast_material (shadow_only_pass=false permanently) and
					# fast_shadow_material (shadow_only_pass=true permanently).
					fast_mat = ShaderMaterial.new()
					fast_sh_mat = ShaderMaterial.new()
					if _fast_shader != null:
						fast_mat.shader = _fast_shader
						fast_sh_mat.shader = _fast_shader
					for fm in [fast_mat, fast_sh_mat]:
						fm.set_shader_parameter("color_tex", color_tex if color_tex != null else _empty_tex)
						fm.set_shader_parameter("normal_tex", normal_tex if normal_tex != null else _empty_tex)
						fm.set_shader_parameter("emissive_tex", emissive_tex if emissive_tex != null else _empty_tex)
						fm.set_shader_parameter("team_tex", team_tex if team_tex != null else _empty_tex)
						fm.set_shader_parameter("slice_lut_tex", slice_lut_tex)
						fm.set_shader_parameter("lut_count", maxi(1, fc * spf))
						fm.set_shader_parameter("slice_size", Vector2(float(sw), float(sh)))
						fm.set_shader_parameter("pivot_xy", Vector2(
							float(piv_arr[0]) if piv_arr.size() > 0 else sw * 0.5,
							float(piv_arr[1]) if piv_arr.size() > 1 else sh * 0.5
						))
						fm.set_shader_parameter("is_multimesh_swarm", false)
					fast_mat.set_shader_parameter("shadow_only_pass", false)
					fast_sh_mat.set_shader_parameter("shadow_only_pass", true)
					fast_sh_mat.set_shader_parameter("encode_batch_id_alpha", false)
					fast_sh_mat.set_shader_parameter("encode_xray_alpha_tag", false)
					fast_sh_mat.set_shader_parameter("unit_id_5b", 0)

			var part_entry: Dictionary = {
				"id": pid,
				"name": str(p.get("name", pid)),
				"motion_type": str(p.get("motion_type", "static")),
				"parent_id": parent_id,
				"local_anchor_xy": Vector2(
					float(anc_arr[0]) if anc_arr.size() > 0 else 0.0,
					float(anc_arr[1]) if anc_arr.size() > 1 else 0.0
				),
				"base_yaw_deg": float(p.get("base_yaw_deg", 0.0)),
				"motion": motion,
				"frame_count": fc,
				"slices_per_frame": spf,
				"source_kind": str(p.get("source_kind", "cut_part")),
				"slice_w": sw,
				"slice_h": sh,
				"slice_count": slice_count,
				"z_start": int(p.get("z_start", z_offset)),
				"z_end": int(p.get("z_end", z_offset + spf)),
				"z_offset": z_offset,
				"tight_box_xy": tb_arr,
				"grid_size": Vector2i(
					int(gs_arr[0]) if gs_arr.size() > 0 else _working_size.x,
					int(gs_arr[1]) if gs_arr.size() > 1 else _working_size.y
				),
				"baked_layer_scale": float(p.get("baked_layer_scale", 1.0)) if float(p.get("baked_layer_scale", 1.0)) != 0.0 else 1.0,
				"pivot_z_local": float(p.get("pivot_z_local", float(spf) * 0.5)),
				"z_base_local": float(p.get("z_base_local", 0.0)),
				"pivot_xy": Vector2(
					float(piv_arr[0]) if piv_arr.size() > 0 else sw * 0.5,
					float(piv_arr[1]) if piv_arr.size() > 1 else sh * 0.5
				),
				"attach_offset_xy": Vector2(
					float(att_arr[0]) if att_arr.size() > 0 else 0.0,
					float(att_arr[1]) if att_arr.size() > 1 else 0.0
				),
				"recoil": _normalize_recoil_spec(p.get("recoil", null)),
				"atlas": atlas_meta,
				"slice_lut_tex": slice_lut_tex,
				"color_tex": color_tex,
				"normal_tex": normal_tex,
				"emissive_tex": emissive_tex,
				"team_tex": team_tex,
				"material": mat,
				"fast_material": fast_mat,
				"fast_shadow_material": fast_sh_mat,
			}
			_parts.append(part_entry)
			_part_visibility[pid] = true

	if loaded_color_tex_count == 0:
		push_error("SpriteStack2D: manifest failed to load any files.color PNG texture: %s" % path)
		_clear_loaded_asset()
		return ERR_FILE_NOT_FOUND

	var raw_sockets: Variant = meta.get("sockets", [])
	if typeof(raw_sockets) == TYPE_ARRAY:
		var idx: int = 0
		for raw_s in raw_sockets:
			if typeof(raw_s) != TYPE_DICTIONARY:
				continue
			var s: Dictionary = raw_s
			var off1x: Array = s.get("offset_1x_px", [0.0, 0.0])
			var loc_off: Variant = s.get("local_offset_px", null)
			var sock_entry: Dictionary = {
				"id": str(s.get("id", "sock_%d" % idx)),
				"name": str(s.get("name", s.get("id", "sock_%d" % idx))),
				"kind": str(s.get("kind", "muzzle")).strip_edges().to_lower(),
				"parent_id": str(s.get("parent_id", "base_hull")),
				"offset_1x_px": Vector2(
					float(off1x[0]) if off1x.size() > 0 else 0.0,
					float(off1x[1]) if off1x.size() > 1 else 0.0
				),
				"has_local_offset": typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() >= 2,
				"local_offset_px": Vector2(
					float(loc_off[0]) if typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() > 0 else 0.0,
					float(loc_off[1]) if typeof(loc_off) == TYPE_ARRAY and (loc_off as Array).size() > 1 else 0.0
				),
				"z_1x_px": float(s.get("z_1x_px", 0.0)),
				"local_z_px": float(s.get("local_z_px", 0.0)),
				"has_local_z_slice": s.has("local_z_slice") and s.get("local_z_slice") != null,
				"local_z_slice": float(s.get("local_z_slice", 0.0)) if s.get("local_z_slice") != null else 0.0,
				"z_slice": float(s.get("z_slice", 0.0)),
				"yaw_deg": float(s.get("yaw_deg", 0.0)),
				"color": str(s.get("color", "#38e8ff")),
				"fire_group": str(s.get("fire_group", "main")),
				"fire_order": int(s.get("fire_order", idx)),
				"draw_layer": str(s.get("draw_layer", "auto")).strip_edges().to_lower(),
			}
			_sockets.append(sock_entry)
			idx += 1

	var raw_clips: Variant = meta.get("clips", [])
	if typeof(raw_clips) == TYPE_ARRAY:
		for raw_c in raw_clips:
			if typeof(raw_c) != TYPE_DICTIONARY:
				continue
			var c: Dictionary = raw_c
			var cid: String = str(c.get("id", ""))
			if cid.is_empty():
				continue
			_clips[cid] = {
				"id": cid,
				"start": maxi(0, int(c.get("start", 0))),
				"count": maxi(1, int(c.get("count", 1))),
				"fps": maxf(0.1, float(c.get("fps", 8.0))),
				"loop": bool(c.get("loop", true)),
				"shadow_stride": maxi(1, int(c.get("shadow_stride", 1))),
			}
			_clip_order.append(cid)
	elif typeof(raw_clips) == TYPE_DICTIONARY:
		for cid_key in (raw_clips as Dictionary).keys():
			var c: Variant = (raw_clips as Dictionary)[cid_key]
			if typeof(c) != TYPE_DICTIONARY:
				continue
			var cid: String = str(cid_key)
			var cd: Dictionary = c
			_clips[cid] = {
				"id": cid,
				"start": maxi(0, int(cd.get("start", 0))),
				"count": maxi(1, int(cd.get("count", 1))),
				"fps": maxf(0.1, float(cd.get("fps", 8.0))),
				"loop": bool(cd.get("loop", true)),
				"shadow_stride": maxi(1, int(cd.get("shadow_stride", 1))),
			}
			_clip_order.append(cid)

	if not _clip_order.is_empty():
		current_clip = "idle" if _clips.has("idle") else _clip_order[0]
		_clip_time = 0.0

	var raw_gs: Variant = meta.get("ground_speed", {})
	if typeof(raw_gs) == TYPE_DICTIONARY:
		for gk in (raw_gs as Dictionary).keys():
			var gv: Variant = (raw_gs as Dictionary)[gk]
			if gv is int or gv is float:
				var fv: float = float(gv)
				if is_finite(fv) and fv > 0.0:
					_ground_speed_by_clip[str(gk)] = fv
			elif gv is Dictionary:
				var gd: Dictionary = gv
				for key_cand in ["vox_per_s", "px_per_s", "ground_speed_vox_s", "speed_vox_s"]:
					if gd.has(key_cand) and (gd[key_cand] is int or gd[key_cand] is float):
						var fv2: float = float(gd[key_cand])
						if is_finite(fv2) and fv2 > 0.0:
							_ground_speed_by_clip[str(gk)] = fv2
							break

	var raw_ad: Variant = meta.get("attach_deltas", [])
	if typeof(raw_ad) == TYPE_ARRAY:
		for raw_item in raw_ad:
			if typeof(raw_item) != TYPE_DICTIONARY:
				continue
			var ad: Dictionary = raw_item
			var pid: String = str(ad.get("part_id", ""))
			if pid.is_empty() and ad.has("part_idx"):
				var pi: int = int(ad["part_idx"])
				if pi >= 0 and pi < _parts.size():
					pid = str(_parts[pi]["id"])
			if pid.is_empty():
				continue
			var pf_idx: int = int(ad.get("parent_frame_idx", ad.get("frame_idx", 0)))
			var d_arr: Variant = ad.get("delta_xyz", [0.0, 0.0, 0.0])
			var d_vec := Vector3.ZERO
			if typeof(d_arr) == TYPE_ARRAY and (d_arr as Array).size() >= 3:
				var a: Array = d_arr
				d_vec = Vector3(float(a[0]), float(a[1]), float(a[2]))
			if not _attach_deltas.has(pid):
				_attach_deltas[pid] = {}
			(_attach_deltas[pid] as Dictionary)[pf_idx] = d_vec
	elif typeof(raw_ad) == TYPE_DICTIONARY:
		for pid_key in (raw_ad as Dictionary).keys():
			var pid: String = str(pid_key)
			var frame_map: Variant = (raw_ad as Dictionary)[pid_key]
			if typeof(frame_map) != TYPE_DICTIONARY:
				continue
			if not _attach_deltas.has(pid):
				_attach_deltas[pid] = {}
			for fk in (frame_map as Dictionary).keys():
				var d_arr: Variant = (frame_map as Dictionary)[fk]
				if typeof(d_arr) == TYPE_ARRAY and (d_arr as Array).size() >= 3:
					var a: Array = d_arr
					(_attach_deltas[pid] as Dictionary)[int(fk)] = Vector3(float(a[0]), float(a[1]), float(a[2]))

	var raw_sd: Variant = meta.get("socket_deltas", [])
	if typeof(raw_sd) == TYPE_ARRAY:
		for raw_item in raw_sd:
			if typeof(raw_item) != TYPE_DICTIONARY:
				continue
			var sd: Dictionary = raw_item
			var sid: String = str(sd.get("socket_id", ""))
			if sid.is_empty() and sd.has("socket_idx"):
				var si: int = int(sd["socket_idx"])
				if si >= 0 and si < _sockets.size():
					sid = str(_sockets[si]["id"])
			if sid.is_empty():
				continue
			var f_idx: int = int(sd.get("frame_idx", 0))
			var doff_arr: Variant = sd.get("delta_offset_px", [0.0, 0.0])
			var doff := Vector2.ZERO
			if typeof(doff_arr) == TYPE_ARRAY and (doff_arr as Array).size() >= 2:
				var a: Array = doff_arr
				doff = Vector2(float(a[0]), float(a[1]))
			if not _socket_deltas.has(sid):
				_socket_deltas[sid] = {}
			(_socket_deltas[sid] as Dictionary)[f_idx] = {
				"delta_offset": doff,
				"delta_z_px": float(sd.get("delta_z_px", 0.0)),
				"delta_yaw_deg": float(sd.get("delta_yaw_deg", 0.0)),
			}

	_update_part_shader_uniforms()
	_mark_dirty()
	return OK


func play_clip(clip_name: String, restart: bool = false) -> void:
	if clip_name.is_empty() or not _clips.has(clip_name):
		return
	if current_clip != clip_name or restart:
		current_clip = clip_name
		_clip_time = 0.0
		_mark_dirty()


func slice_hit_ripple(dir_xy: Vector2 = Vector2.RIGHT, amp: float = 4.0, freq: float = 18.0, duration_sec: float = 0.32) -> void:
	_ripple_dir = dir_xy.normalized() if dir_xy.length_squared() > 1e-6 else Vector2.RIGHT
	_ripple_amp = maxf(0.0, amp)
	_ripple_freq = maxf(0.1, freq)
	_ripple_duration = maxf(0.05, duration_sec)
	_ripple_elapsed = 0.0
	_ripple_active = _ripple_amp > 0.001
	_mark_dirty()


func trigger_slice_scatter(impulse: float = 42.0, gravity: float = 140.0, seed_val: int = 1) -> void:
	_scatter_impulse = maxf(0.0, impulse)
	_scatter_gravity = maxf(1.0, gravity)
	_scatter_seed = seed_val
	_scatter_time = 0.0
	var max_vz: float = _scatter_impulse * 1.3
	var max_h: float = float(maxi(1, _max_z)) * maxf(0.1, _resolve_world_dz_per_slice()) * maxf(0.5, squash_stretch)
	_scatter_max_time = (max_vz + sqrt(max_vz * max_vz + 2.0 * _scatter_gravity * max_h)) / _scatter_gravity + 0.05
	_scatter_active = true
	_scatter_animating = true
	_mark_dirty()


func reset_slice_scatter() -> void:
	_scatter_active = false
	_scatter_animating = false
	_scatter_time = 0.0
	_mark_dirty()


## Trigger bottom-to-top drop-in slice construction animation (with alternating Z twist).
func trigger_slice_build(duration_sec: float = 0.85, drop_height_px: float = 42.0, twist_rad: float = 0.65) -> void:
	_build_duration = maxf(0.05, duration_sec)
	_build_drop_px = maxf(0.0, drop_height_px)
	_build_twist_rad = twist_rad
	_build_elapsed = 0.0
	_build_active = true
	_mark_dirty()


func reset_slice_build() -> void:
	_build_active = false
	_build_elapsed = 0.0
	_mark_dirty()


## Map 2D movement velocity and acceleration/braking into automatic slice shear and squash-stretch.
func apply_velocity_tilt(
	vel_xy: Vector2,
	accel_xy: Vector2 = Vector2.ZERO,
	max_shear_px: float = 4.5,
	max_squash_delta: float = 0.14,
	vel_ref: float = 120.0,
	accel_ref: float = 240.0
) -> void:
	var v_norm: Vector2 = vel_xy / maxf(1.0, vel_ref)
	var a_norm: Vector2 = accel_xy / maxf(1.0, accel_ref)
	var raw_shear: Vector2 = (v_norm * 0.65 + a_norm * 0.75) * maxf(0.0, max_shear_px)
	var lim: float = maxf(0.0, max_shear_px)
	if raw_shear.length() > lim and lim > 1e-5:
		raw_shear = raw_shear.normalized() * lim
	var yaw_rad: float = _effective_yaw_rad()
	var fwd := Vector2(-sin(yaw_rad), cos(yaw_rad))
	var accel_along: float = clampf(a_norm.dot(fwd), -1.0, 1.0)
	var next_sq: float = clampf(1.0 + accel_along * clampf(max_squash_delta, 0.0, 0.45), 0.5, 1.8)
	var changed: bool = (not slice_shear_xy.is_equal_approx(raw_shear)) or absf(squash_stretch - next_sq) > 1e-4
	slice_shear_xy = raw_shear
	squash_stretch = next_sq
	if changed:
		_mark_dirty()
	if enable_dust_fx and accel_xy.length() >= maxf(1.0, accel_ref) * 0.45 and _dust_fx_cooldown <= 0.0:
		var dust_off: Vector2 = (-vel_xy.normalized() * 3.0) if vel_xy.length() > 1.0 else Vector2.ZERO
		emit_dust_puff(dust_off, Color(0.76, 0.67, 0.52, 0.85), 4, 22.0, 0.34)
		_dust_fx_cooldown = 0.18
		_sync_process()


func _ensure_fx_glow_mat() -> CanvasItemMaterial:
	if _fx_glow_mat == null:
		_fx_glow_mat = CanvasItemMaterial.new()
		_fx_glow_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	return _fx_glow_mat


func _configure_fx_over_rids() -> void:
	if not is_inside_tree():
		return
	var over_z: int = (1 - z_index) if _external_outline_parent_rid.is_valid() else 1
	if _fx_rid.is_valid():
		RenderingServer.canvas_item_set_parent(_fx_rid, get_canvas_item())
		RenderingServer.canvas_item_set_z_as_relative_to_parent(_fx_rid, true)
		RenderingServer.canvas_item_set_z_index(_fx_rid, over_z)
		RenderingServer.canvas_item_set_draw_index(_fx_rid, 0)
	if _fx_glow_rid.is_valid():
		RenderingServer.canvas_item_set_parent(_fx_glow_rid, get_canvas_item())
		RenderingServer.canvas_item_set_z_as_relative_to_parent(_fx_glow_rid, true)
		RenderingServer.canvas_item_set_z_index(_fx_glow_rid, over_z)
		RenderingServer.canvas_item_set_draw_index(_fx_glow_rid, -10)


func _configure_fx_under_rid() -> void:
	if not _fx_under_rid.is_valid() or not is_inside_tree():
		return
	var under_z: int = (-1 - z_index) if _external_outline_parent_rid.is_valid() else -1
	RenderingServer.canvas_item_set_parent(_fx_under_rid, get_canvas_item())
	RenderingServer.canvas_item_set_z_as_relative_to_parent(_fx_under_rid, true)
	RenderingServer.canvas_item_set_z_index(_fx_under_rid, under_z)
	RenderingServer.canvas_item_set_draw_index(_fx_under_rid, 100)


func _configure_fx_under_glow_rid() -> void:
	if not _fx_under_glow_rid.is_valid() or not is_inside_tree():
		return
	var under_z: int = (-1 - z_index) if _external_outline_parent_rid.is_valid() else -1
	RenderingServer.canvas_item_set_parent(_fx_under_glow_rid, get_canvas_item())
	RenderingServer.canvas_item_set_z_as_relative_to_parent(_fx_under_glow_rid, true)
	RenderingServer.canvas_item_set_z_index(_fx_under_glow_rid, under_z)
	RenderingServer.canvas_item_set_draw_index(_fx_under_glow_rid, 90)


func _ensure_fx_under_rid() -> void:
	if not is_inside_tree():
		return
	if not _fx_under_rid.is_valid():
		_fx_under_rid = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(
			_fx_under_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)
	_configure_fx_under_rid()


func _ensure_fx_under_glow_rid() -> void:
	if not is_inside_tree():
		return
	if not _fx_under_glow_rid.is_valid():
		_fx_under_glow_rid = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(
			_fx_under_glow_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)
		RenderingServer.canvas_item_set_material(_fx_under_glow_rid, _ensure_fx_glow_mat().get_rid())
	_configure_fx_under_glow_rid()


func _ensure_fx_glow_rid() -> void:
	if not is_inside_tree():
		return
	if not _fx_glow_rid.is_valid():
		_fx_glow_rid = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(
			_fx_glow_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)
		RenderingServer.canvas_item_set_material(_fx_glow_rid, _ensure_fx_glow_mat().get_rid())
	_configure_fx_over_rids()


func _ensure_fx_rid() -> void:
	if not is_inside_tree():
		return
	if not _fx_rid.is_valid():
		_fx_rid = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(
			_fx_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)
	# Always parent directly to get_canvas_item() (never _external_outline_parent_rid /
	# _external_shadow_parent_rid) so FX never pollute [8..255] alpha unit-ID encoding,
	# and over_z keeps FX strictly above SpriteStackBatch2D._BatchOutlineSprite.
	_configure_fx_over_rids()
	if _fx_under_rid.is_valid():
		_configure_fx_under_rid()
	if _fx_under_glow_rid.is_valid():
		_configure_fx_under_glow_rid()


func emit_dust_puff(
	local_offset_px: Vector2 = Vector2.ZERO,
	color: Color = Color(0.76, 0.67, 0.52, 0.85),
	count: int = 4,
	speed_px: float = 22.0,
	life_sec: float = 0.42
) -> int:
	var n: int = clampi(count, 1, 12)
	var safe_life: float = maxf(0.05, life_sec)
	var safe_speed: float = maxf(0.0, speed_px)
	for _i in range(n):
		while _fx_specks.size() >= MAX_FX_SPECKS:
			_fx_specks.remove_at(0)
		var ang: float = _fx_rng.randf_range(0.0, TAU)
		var spd: float = safe_speed * _fx_rng.randf_range(0.45, 1.0)
		var vel := Vector2(cos(ang) * spd, sin(ang) * spd * 0.65 - 6.0)
		var lmax: float = safe_life * _fx_rng.randf_range(0.75, 1.0)
		_fx_specks.append({
			"kind": "dust",
			"pos": local_offset_px + Vector2(_fx_rng.randf_range(-1.5, 1.5), _fx_rng.randf_range(-1.0, 1.0)),
			"vel": vel,
			"color": color,
			"size": _fx_rng.randf_range(1.5, 2.8),
			"life": lmax,
			"max_life": lmax,
		})
	_sync_process()
	_render_fx_specks()
	return n


func emit_muzzle_flash(
	local_offset_px: Vector2,
	color: Color = Color(1.0, 0.86, 0.44, 1.0),
	radius_px: float = 4.0,
	life_sec: float = 0.09
) -> int:
	var safe_life: float = maxf(0.02, life_sec)
	while _fx_specks.size() >= MAX_FX_SPECKS:
		_fx_specks.remove_at(0)
	_fx_specks.append({
		"kind": "flash",
		"pos": local_offset_px,
		"vel": Vector2.ZERO,
		"color": color,
		"size": maxf(1.0, radius_px),
		"life": safe_life,
		"max_life": safe_life,
	})
	_sync_process()
	_render_fx_specks()
	return 1


func emit_rotor_dust_ring(
	local_offset_px: Vector2 = Vector2.ZERO,
	radius_px: float = 14.0,
	ramp_colors: PackedColorArray = PackedColorArray(),
	count: int = 8,
	speed_px: float = 28.0,
	life_sec: float = 0.45
) -> int:
	var n: int = clampi(count, 1, 16)
	var safe_life: float = maxf(0.05, life_sec if is_finite(life_sec) else 0.45)
	var safe_rad: float = maxf(0.0, radius_px if is_finite(radius_px) else 14.0)
	var safe_spd: float = maxf(0.0, speed_px if is_finite(speed_px) else 28.0)
	var eff_ramp: PackedColorArray = ramp_colors
	if eff_ramp.is_empty():
		eff_ramp = PackedColorArray([
			Color(0.88, 0.82, 0.68, 0.95),
			Color(0.72, 0.63, 0.49, 0.88),
			Color(0.50, 0.44, 0.35, 0.72),
			Color(0.32, 0.28, 0.24, 0.45),
		])
	for i in range(n):
		while _fx_specks.size() >= MAX_FX_SPECKS:
			_fx_specks.remove_at(0)
		var ang: float = (TAU * float(i)) / float(n)
		var dir := Vector2(cos(ang), sin(ang) * 0.70)
		var lmax: float = safe_life * _fx_rng.randf_range(0.85, 1.0)
		_fx_specks.append({
			"kind": "ramp_dust",
			"pos": local_offset_px + dir * safe_rad,
			"vel": dir * safe_spd,
			"color": eff_ramp[0],
			"ramp": eff_ramp,
			"size": _fx_rng.randf_range(2.2, 3.4),
			"life": lmax,
			"max_life": lmax,
		})
	_sync_process()
	_render_fx_specks()
	return n


func emit_shockwave_ring(
	local_offset_px: Vector2 = Vector2.ZERO,
	max_radius_px: float = 36.0,
	ramp_colors: PackedColorArray = PackedColorArray(),
	life_sec: float = 0.38
) -> int:
	var safe_life: float = maxf(0.05, life_sec if is_finite(life_sec) else 0.38)
	var safe_rad: float = maxf(4.0, max_radius_px if is_finite(max_radius_px) else 36.0)
	var eff_ramp: PackedColorArray = ramp_colors
	if eff_ramp.is_empty():
		eff_ramp = PackedColorArray([
			Color(1.0, 0.97, 0.82, 1.0),
			Color(1.0, 0.74, 0.32, 0.92),
			Color(0.82, 0.44, 0.22, 0.78),
			Color(0.42, 0.34, 0.32, 0.50),
		])
	while _fx_specks.size() >= MAX_FX_SPECKS:
		_fx_specks.remove_at(0)
	_fx_specks.append({
		"kind": "shockwave",
		"pos": local_offset_px,
		"vel": Vector2.ZERO,
		"color": eff_ramp[0],
		"ramp": eff_ramp,
		"size": safe_rad,
		"life": safe_life,
		"max_life": safe_life,
	})
	_sync_process()
	_render_fx_specks()
	return 1


func emit_signal_pulse(
	local_offset_px: Vector2,
	dir_yaw_rad: float = 0.0,
	max_radius_px: float = 24.0,
	color: Color = Color(0.28, 0.90, 1.0, 1.0),
	arc_spread_rad: float = 1.05,
	life_sec: float = 0.55
) -> int:
	var safe_life: float = maxf(0.05, life_sec if is_finite(life_sec) else 0.55)
	var safe_rad: float = maxf(4.0, max_radius_px if is_finite(max_radius_px) else 24.0)
	var safe_spread: float = clampf(arc_spread_rad if is_finite(arc_spread_rad) else 1.05, 0.2, TAU)
	while _fx_specks.size() >= MAX_FX_SPECKS:
		_fx_specks.remove_at(0)
	_fx_specks.append({
		"kind": "signal_arc",
		"pos": _safe_finite_vec2(local_offset_px, Vector2.ZERO),
		"vel": Vector2.ZERO,
		"color": color,
		"size": safe_rad,
		"dir_yaw_rad": dir_yaw_rad if is_finite(dir_yaw_rad) else 0.0,
		"arc_spread_rad": safe_spread,
		"life": safe_life,
		"max_life": safe_life,
	})
	_sync_process()
	_render_fx_specks()
	return 1


func emit_contrail_dot(
	local_offset_px: Vector2,
	color: Color = Color(0.92, 0.96, 1.0, 0.90),
	size_px: float = 2.0,
	life_sec: float = 0.65
) -> int:
	var safe_life: float = maxf(0.05, life_sec if is_finite(life_sec) else 0.65)
	while _fx_specks.size() >= MAX_FX_SPECKS:
		_fx_specks.remove_at(0)
	_fx_specks.append({
		"kind": "contrail",
		"pos": _safe_finite_vec2(local_offset_px, Vector2.ZERO),
		"vel": Vector2.ZERO,
		"color": color,
		"size": maxf(1.0, size_px if is_finite(size_px) else 2.0),
		"life": safe_life,
		"max_life": safe_life,
	})
	_sync_process()
	_render_fx_specks()
	return 1


func set_rotor_blur_visual(
	blur_alpha: float,
	angle_rad: float = 0.0,
	radius_px: float = 16.0,
	local_offset_px: Vector2 = Vector2.ZERO,
	blade_count: int = 2
) -> void:
	_rotor_blur_alpha = clampf(_safe_finite_float(blur_alpha, 0.0), 0.0, 1.0)
	_rotor_blur_angle_rad = _safe_finite_float(angle_rad, 0.0)
	_rotor_blur_radius_px = maxf(2.0, _safe_finite_float(radius_px, 16.0))
	_rotor_blur_offset_px = _safe_finite_vec2(local_offset_px, Vector2.ZERO)
	_rotor_blur_blades = clampi(blade_count, 2, 6)
	_sync_process()
	_render_fx_specks()


func _sync_hit_flash_uniforms() -> void:
	for p in _parts:
		var mat: ShaderMaterial = p.get("material", null)
		if mat != null:
			mat.set_shader_parameter("hit_flash_amount", _hit_flash_amount)
			mat.set_shader_parameter("hit_flash_rgb", _hit_flash_rgb)
		var fast_mat: ShaderMaterial = p.get("fast_material", null)
		if fast_mat != null:
			fast_mat.set_shader_parameter("hit_flash_amount", _hit_flash_amount)
			fast_mat.set_shader_parameter("hit_flash_rgb", _hit_flash_rgb)


func trigger_hit_flash(duration_sec: float = 0.08, color: Color = Color(1.0, 0.97, 0.90, 1.0)) -> void:
	var dur: float = _safe_finite_float(duration_sec, 0.0)
	if dur <= 0.0:
		_hit_flash_timer = 0.0
		_hit_flash_duration = 0.0
		_hit_flash_amount = 0.0
		_sync_hit_flash_uniforms()
		_mark_dirty()
		_sync_process()
		return
	if _hit_flash_timer > 0.0:
		var eff_dur: float = maxf(_hit_flash_timer, dur)
		_hit_flash_duration = maxf(_hit_flash_duration, eff_dur)
		_hit_flash_timer = eff_dur
	else:
		_hit_flash_duration = maxf(0.001, dur)
		_hit_flash_timer = _hit_flash_duration
	_hit_flash_amount = 1.0
	_hit_flash_rgb = Vector3(
		clampf(_safe_finite_float(color.r, 1.0), 0.0, 1.0),
		clampf(_safe_finite_float(color.g, 0.97), 0.0, 1.0),
		clampf(_safe_finite_float(color.b, 0.90), 0.0, 1.0)
	)
	_sync_hit_flash_uniforms()
	_mark_dirty()
	_sync_process()


func get_hit_flash_amount() -> float:
	return _hit_flash_amount


func trigger_hitstop(duration_sec: float = 0.045) -> void:
	var dur: float = maxf(0.0, _safe_finite_float(duration_sec, 0.0))
	if dur <= 0.0:
		return
	_hitstop_timer = maxf(_hitstop_timer, dur)
	_sync_process()


func is_in_hitstop() -> bool:
	return _hitstop_timer > 0.0


func get_active_vfx_count() -> int:
	return _vfx_instances.size()


func get_active_fx_count() -> int:
	return _fx_specks.size() + _vfx_instances.size() + (1 if _rotor_blur_alpha > 0.001 else 0)


func clear_fx() -> void:
	_fx_specks.clear()
	_vfx_instances.clear()
	_dust_fx_cooldown = 0.0
	_rotor_blur_alpha = 0.0
	if _fx_glow_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_glow_rid)
		RenderingServer.canvas_item_set_visible(_fx_glow_rid, false)
	if _fx_under_glow_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_under_glow_rid)
		RenderingServer.canvas_item_set_visible(_fx_under_glow_rid, false)
	if _fx_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_rid)
		RenderingServer.canvas_item_set_visible(_fx_rid, false)
	if _fx_under_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_under_rid)
		RenderingServer.canvas_item_set_visible(_fx_under_rid, false)
	_sync_process()


func _step_fx_specks_only(delta: float) -> bool:
	if _fx_specks.is_empty():
		return false
	var dt: float = maxf(0.0, delta)
	var dust_drag: float = pow(0.08, dt)
	for i in range(_fx_specks.size() - 1, -1, -1):
		var sp: Dictionary = _fx_specks[i]
		var life: float = float(sp["life"]) - dt
		if life <= 0.0:
			_fx_specks.remove_at(i)
			continue
		sp["life"] = life
		var kind: String = str(sp["kind"])
		if kind == "dust":
			var vel: Vector2 = sp["vel"]
			var pos: Vector2 = sp["pos"]
			pos += vel * dt
			vel *= dust_drag
			vel.y -= 14.0 * dt
			sp["pos"] = pos
			sp["vel"] = vel
		elif kind == "ramp_dust":
			var rvel: Vector2 = sp["vel"]
			var rpos: Vector2 = sp["pos"]
			rpos += rvel * dt
			rvel *= pow(0.14, dt)
			rvel.y -= 10.0 * dt
			sp["pos"] = rpos
			sp["vel"] = rvel
		_fx_specks[i] = sp
	return true


func _step_fx_specks(delta: float) -> void:
	if _step_fx_specks_only(delta):
		_render_fx_specks()


func step_fx_and_hit_state(delta: float) -> void:
	var dt: float = maxf(0.0, _safe_finite_float(delta, 0.0))
	if _dust_fx_cooldown > 0.0:
		_dust_fx_cooldown = maxf(0.0, _dust_fx_cooldown - dt)
	if _hitstop_timer > 0.0:
		_hitstop_timer = maxf(0.0, _hitstop_timer - dt)
	if _hit_flash_timer > 0.0 or _hit_flash_amount > 0.0:
		var prev_amt: float = _hit_flash_amount
		_hit_flash_timer = maxf(0.0, _hit_flash_timer - dt)
		_hit_flash_amount = clampf(_hit_flash_timer / maxf(0.001, _hit_flash_duration), 0.0, 1.0) if _hit_flash_timer > 0.0 else 0.0
		if absf(_hit_flash_amount - prev_amt) > 1e-6:
			_sync_hit_flash_uniforms()
			_mark_dirty()
	var had_specks: bool = _step_fx_specks_only(dt)
	var had_vfx: bool = not _vfx_instances.is_empty()
	if had_vfx:
		for i in range(_vfx_instances.size() - 1, -1, -1):
			var entry: Dictionary = _vfx_instances[i]
			var inst: RefCounted = entry.get("inst", null) as RefCounted
			if inst == null:
				_vfx_instances.remove_at(i)
				continue
			if dt > 0.0:
				inst.call("step", dt)
			var due_evs: Variant = inst.call("pop_due_events")
			if due_evs is Array and not (due_evs as Array).is_empty():
				_dispatch_vfx_events(due_evs as Array, entry)
			if bool(inst.call("is_finished")):
				_vfx_instances.remove_at(i)
	if had_specks or had_vfx:
		_render_fx_specks()
	_sync_process()


func _is_fow_hidden_at(terrain_node: Node, world_xy: Vector2) -> bool:
	if terrain_node == null or not is_instance_valid(terrain_node):
		return false
	if not terrain_node.has_method("is_fow_enabled") or not bool(terrain_node.call("is_fow_enabled")):
		return false
	if not terrain_node.has_method("get_fow_state"):
		return false
	return int(terrain_node.call("get_fow_state", world_xy)) < 2


func _sample_terrain_surface_z(terrain_node: Node, world_xy: Vector2) -> float:
	if terrain_node != null and is_instance_valid(terrain_node):
		if terrain_node.has_method("is_flooded") and bool(terrain_node.call("is_flooded", world_xy.x, world_xy.y)):
			if _terrain_binding_enabled:
				return _terrain_water_level_z
			var twl: Variant = terrain_node.get("_water_level_z")
			if twl is float or twl is int:
				return float(twl)
			return water_level_z
		if terrain_node.has_method("sample_height"):
			return _safe_finite_float(terrain_node.call("sample_height", world_xy.x, world_xy.y), _unit_world_pos.z)
	return _unit_world_pos.z


func _dispatch_vfx_events(events: Array, entry: Dictionary) -> void:
	var tn_wr: WeakRef = entry.get("terrain_wr", null) as WeakRef
	var tn: Node = (tn_wr.get_ref() as Node) if tn_wr != null else null
	var cam_wr: WeakRef = entry.get("camera_wr", null) as WeakRef
	var cam: Node = (cam_wr.get_ref() as Node) if cam_wr != null else null
	var fx_world_xy: Vector2 = entry.get("fx_world_xy", Vector2.ZERO) as Vector2
	var light_z: float = float(entry.get("light_z", _unit_world_pos.z))
	var yaw_r: float = float(entry.get("yaw_rad", 0.0))
	var light_cb: Callable = entry.get("light_callback", Callable()) as Callable
	var apply_self: bool = bool(entry.get("apply_self_game_feel", true))
	var fow_blocked: bool = _is_fow_hidden_at(tn, fx_world_xy)

	for ev_v in events:
		if not (ev_v is Dictionary):
			continue
		var ev: Dictionary = ev_v as Dictionary
		var kind: String = str(ev.get("kind", ""))
		if kind == "shockwave":
			if not fow_blocked and tn != null and is_instance_valid(tn) and tn.has_method("trigger_blast_shockwave"):
				tn.call(
					"trigger_blast_shockwave",
					fx_world_xy,
					_safe_finite_float(ev.get("power", 4.0), 4.0),
					_safe_finite_float(ev.get("speed", 95.0), 95.0),
					_safe_finite_float(ev.get("width", 14.0), 14.0),
					_safe_finite_float(ev.get("decay", 1.65), 1.65)
				)
		elif kind == "decal_scorch":
			if not fow_blocked and tn != null and is_instance_valid(tn) and tn.has_method("stamp_scorch_mark"):
				tn.call(
					"stamp_scorch_mark",
					fx_world_xy,
					_safe_finite_float(ev.get("radius_vox", 10.0), 10.0),
					_safe_finite_float(ev.get("strength", 0.78), 0.78)
				)
		elif kind == "light_pulse":
			if not fow_blocked and light_cb.is_valid():
				light_cb.call(
					fx_world_xy,
					light_z,
					ev.get("color", Color.WHITE),
					_safe_finite_float(ev.get("radius_vox", 24.0), 24.0),
					_safe_finite_float(ev.get("intensity", 1.65), 1.65),
					_safe_finite_float(ev.get("duration_s", 0.2), 0.2)
				)
		elif kind == "game_feel" or kind == "act_hit":
			if not fow_blocked:
				if apply_self:
					var fl_s: float = _safe_finite_float(ev.get("hit_flash_s", 0.0), 0.0)
					if fl_s > 0.0:
						var fl_col: Color = ev.get("hit_flash_color", Color(1.0, 0.97, 0.90, 1.0)) as Color if ev.get("hit_flash_color") is Color else Color(1.0, 0.97, 0.90, 1.0)
						trigger_hit_flash(fl_s, fl_col)
					var hs_s: float = _safe_finite_float(ev.get("hitstop_s", 0.0), 0.0)
					if hs_s > 0.0:
						trigger_hitstop(hs_s)
				var kick_px: float = _safe_finite_float(ev.get("camera_kick_px", 0.0), 0.0)
				if cam != null and is_instance_valid(cam) and cam.has_method("add_trauma_kick") and kick_px > 0.0:
					var kick_dir := Vector2(cos(yaw_r), sin(yaw_r))
					if kick_dir.length_squared() <= 1e-6:
						kick_dir = Vector2.RIGHT
					cam.call("add_trauma_kick", kick_dir, kick_px, _safe_finite_float(ev.get("camera_kick_s", 0.16), 0.16))


func play_vfx_tree(
	spec_or_preset: Variant,
	origin_or_socket: Variant = "",
	terrain_node: Node = null,
	camera_rig: Node = null,
	yaw_rad: float = 0.0,
	light_callback: Callable = Callable(),
	world_pos_override: Variant = null,
	apply_self_game_feel: bool = true
) -> Dictionary:
	var compiled_res: Dictionary = _VfxLib.validate_and_compile(spec_or_preset)
	if not bool(compiled_res.get("ok", false)):
		return compiled_res

	var has_override: bool = false
	var override_v3: Vector3 = _unit_world_pos
	var fx_world_xy: Vector2 = Vector2(_unit_world_pos.x, _unit_world_pos.y)
	if world_pos_override is Vector3:
		override_v3 = world_pos_override as Vector3
		fx_world_xy = Vector2(override_v3.x, override_v3.y)
		has_override = true
	elif world_pos_override is Vector2:
		var w2: Vector2 = world_pos_override as Vector2
		fx_world_xy = w2
		var ov_z: float = _sample_terrain_surface_z(terrain_node, fx_world_xy) if terrain_node != null else _unit_world_pos.z
		override_v3 = Vector3(w2.x, w2.y, ov_z)
		has_override = true

	if _is_fow_hidden_at(terrain_node, fx_world_xy):
		return {
			"ok": true,
			"skipped_fow": true,
			"report": compiled_res.get("report", {}),
			"active_vfx": _vfx_instances.size(),
			"events_fired": 0,
		}

	var ps: float = maxf(1.0, pixel_scale)
	var has_w2c: bool = terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("world_to_canvas_pos")
	var origin_over_art: Vector2 = Vector2.ZERO
	var is_sock: bool = (origin_or_socket is String) and not (origin_or_socket as String).is_empty()
	if is_sock:
		var sock_d: Dictionary = get_socket_screen_pos(origin_or_socket as String)
		if not sock_d.is_empty():
			origin_over_art = (sock_d["local_position"] as Vector2) / ps
		elif has_override and has_w2c:
			var ov_cp_s: Vector2 = terrain_node.call("world_to_canvas_pos", override_v3) as Vector2
			var u_cp_s: Vector2 = terrain_node.call("world_to_canvas_pos", _unit_world_pos) as Vector2
			origin_over_art = (ov_cp_s - u_cp_s) / ps
		elif not _terrain_binding_enabled:
			origin_over_art = Vector2(0.0, -get_standalone_altitude_lift_px() / ps)
	else:
		var raw_off: Vector2 = _safe_finite_vec2(origin_or_socket as Vector2, Vector2.ZERO) if (origin_or_socket is Vector2) else Vector2.ZERO
		if has_override and has_w2c and raw_off.length_squared() <= 1e-6:
			var ov_cp: Vector2 = terrain_node.call("world_to_canvas_pos", override_v3) as Vector2
			var u_cp: Vector2 = terrain_node.call("world_to_canvas_pos", _unit_world_pos) as Vector2
			origin_over_art = (ov_cp - u_cp) / ps
		else:
			origin_over_art = raw_off
			if not _terrain_binding_enabled:
				origin_over_art.y -= get_standalone_altitude_lift_px() / ps

	var origin_ground_art: Vector2 = Vector2.ZERO
	var surf_z: float = _sample_terrain_surface_z(terrain_node, fx_world_xy)
	if (_terrain_binding_enabled or has_override) and has_w2c:
		var g_cp: Vector2 = terrain_node.call("world_to_canvas_pos", Vector3(fx_world_xy.x, fx_world_xy.y, surf_z)) as Vector2
		var u_cp_g: Vector2 = terrain_node.call("world_to_canvas_pos", _unit_world_pos) as Vector2
		origin_ground_art = (g_cp - u_cp_g) / ps
	elif origin_or_socket is Vector2:
		origin_ground_art = _safe_finite_vec2(origin_or_socket as Vector2, Vector2.ZERO)

	var light_z: float = override_v3.z if has_override else (_unit_world_pos.z if _terrain_binding_enabled else surf_z)
	var safe_yaw: float = _safe_finite_float(yaw_rad, 0.0)
	var inst: RefCounted = _VfxLib.create_instance(
		compiled_res.get("compiled", {}) as Dictionary,
		origin_over_art,
		safe_yaw,
		origin_ground_art
	)
	var inst_id: int = _next_vfx_instance_id
	_next_vfx_instance_id += 1
	var entry: Dictionary = {
		"id": inst_id,
		"inst": inst,
		"fx_world_xy": fx_world_xy,
		"light_z": light_z,
		"yaw_rad": safe_yaw,
		"terrain_wr": weakref(terrain_node) if terrain_node != null else null,
		"camera_wr": weakref(camera_rig) if camera_rig != null else null,
		"light_callback": light_callback,
		"apply_self_game_feel": apply_self_game_feel,
	}
	while _vfx_instances.size() >= 12:
		_vfx_instances.remove_at(0)
	_vfx_instances.append(entry)

	var evs_v: Variant = inst.call("pop_due_events", 0.0)
	var evs: Array = evs_v as Array if evs_v is Array else []
	if not evs.is_empty():
		_dispatch_vfx_events(evs, entry)
	_sync_process()
	_render_fx_specks()
	return {
		"ok": true,
		"skipped_fow": false,
		"report": compiled_res.get("report", {}),
		"active_vfx": _vfx_instances.size(),
		"events_fired": evs.size(),
		"origin_over_art": origin_over_art,
		"origin_ground_art": origin_ground_art,
		"instance_id": inst_id,
		"loop": bool(inst.call("is_looping")),
	}


func stop_vfx_tree(instance_id: int = -1, fade_out_s: float = -1.0) -> int:
	var stopped: int = 0
	for i in range(_vfx_instances.size() - 1, -1, -1):
		var entry: Dictionary = _vfx_instances[i]
		var eid: int = int(entry.get("id", -1))
		if instance_id >= 0 and eid != instance_id:
			continue
		var inst: RefCounted = entry.get("inst", null) as RefCounted
		if inst == null:
			_vfx_instances.remove_at(i)
			continue
		inst.call("stop", fade_out_s)
		stopped += 1
		if bool(inst.call("is_finished")):
			_vfx_instances.remove_at(i)
	_render_fx_specks()
	_sync_process()
	return stopped


func _draw_bayer_rect_cells(
	rid: RID,
	x0: int,
	y0: int,
	w: int,
	h: int,
	alpha: float,
	col: Color,
	ps: float,
	bayer_budget_ref: Array[int]
) -> void:
	if w <= 0 or h <= 0:
		return
	var rem: int = MAX_BAYER_RECTS_PER_UNIT - bayer_budget_ref[0]
	if rem <= 0:
		if _VfxLib.bayer4_keep(x0, y0, alpha):
			RenderingServer.canvas_item_add_rect(rid, Rect2(float(x0) * ps, float(y0) * ps, float(w) * ps, float(h) * ps), col)
			bayer_budget_ref[0] += 1
		return
	var step: int = 1
	if w * h > rem:
		step = 2
		if ((w + 1) / 2) * ((h + 1) / 2) > rem:
			step = 4
	var y_end: int = y0 + h
	var x_end: int = x0 + w
	var y: int = y0
	while y < y_end:
		var ch: int = mini(step, y_end - y)
		var x: int = x0
		while x < x_end:
			var cw: int = mini(step, x_end - x)
			if _VfxLib.bayer4_keep(x, y, alpha):
				RenderingServer.canvas_item_add_rect(rid, Rect2(float(x) * ps, float(y) * ps, float(cw) * ps, float(ch) * ps), col)
				bayer_budget_ref[0] += 1
			x += step
		y += step


func _draw_bayer_rect_outline(
	rid: RID,
	x0: int,
	y0: int,
	w: int,
	h: int,
	alpha: float,
	out_c: Color,
	ps: float,
	bayer_budget_ref: Array[int]
) -> void:
	# Strictly exterior 1-art-px border around [x0..x0+w-1] x [y0..y0+h-1] (4 outer edges)
	# gated by Bayer4 so interior checkerboard holes remain 100% transparent.
	if w <= 0 or h <= 0:
		return
	_draw_bayer_rect_cells(rid, x0 - 1, y0 - 1, w + 2, 1, alpha, out_c, ps, bayer_budget_ref)
	_draw_bayer_rect_cells(rid, x0 - 1, y0 + h, w + 2, 1, alpha, out_c, ps, bayer_budget_ref)
	_draw_bayer_rect_cells(rid, x0 - 1, y0, 1, h, alpha, out_c, ps, bayer_budget_ref)
	_draw_bayer_rect_cells(rid, x0 + w, y0, 1, h, alpha, out_c, ps, bayer_budget_ref)


func _draw_solid_rect_outline(rid: RID, x0: int, y0: int, w: int, h: int, out_c: Color, ps: float) -> void:
	if w <= 0 or h <= 0:
		return
	RenderingServer.canvas_item_add_rect(rid, Rect2(float(x0 - 1) * ps, float(y0 - 1) * ps, float(w + 2) * ps, ps), out_c)
	RenderingServer.canvas_item_add_rect(rid, Rect2(float(x0 - 1) * ps, float(y0 + h) * ps, float(w + 2) * ps, ps), out_c)
	RenderingServer.canvas_item_add_rect(rid, Rect2(float(x0 - 1) * ps, float(y0) * ps, ps, float(h) * ps), out_c)
	RenderingServer.canvas_item_add_rect(rid, Rect2(float(x0 + w) * ps, float(y0) * ps, ps, float(h) * ps), out_c)


func _draw_vfx_glow_primitive(rid: RID, prim: Dictionary, ps: float) -> void:
	var glow_k: float = clampf(float(prim.get("glow_k", 0.0)), 0.0, 1.5)
	if glow_k <= 0.001:
		return
	var alpha: float = clampf(float(prim.get("alpha", 1.0)), 0.0, 1.0)
	var g_alpha: float = clampf(glow_k * alpha, 0.0, 1.0)
	if g_alpha <= 0.01:
		return
	var kind: String = str(prim.get("kind", "burst"))
	var sz_i: int = maxi(1, int(prim.get("size", 1)))
	var fade_mode: String = str(prim.get("fade_mode", "alpha"))
	if fade_mode == "bayer4":
		if alpha <= 0.5 / 16.0:
			return
		if sz_i == 1 and kind != "flash" and kind != "ring" and kind != "shockwave" and kind != "arc" and alpha < 15.5 / 16.0:
			var pi: int = int(prim.get("speck_index", 0))
			if not _VfxLib.bayer4_keep(pi & 3, (pi >> 2) & 3, alpha):
				return
	var cx: float = float(int(prim.get("x", 0)))
	var cy: float = float(int(prim.get("y", 0)))
	var sz: float = float(sz_i)
	var rad: float = maxf(1.0, float(int(prim.get("radius", sz_i))))
	var base_c: Color = prim.get("color", Color.WHITE) as Color if prim.get("color") is Color else Color.WHITE
	var gc := Color(base_c.r, base_c.g, base_c.b, g_alpha)
	if kind == "flash":
		var r_art: float = maxf(1.0, roundf(rad))
		var s_out: float = maxf(2.0, roundf(r_art * 1.15))
		var pad: float = 3.0
		RenderingServer.canvas_item_add_rect(rid, Rect2((cx - r_art - pad) * ps, (cy - 2.0) * ps, (r_art * 2.0 + pad * 2.0) * ps, 4.0 * ps), gc)
		RenderingServer.canvas_item_add_rect(rid, Rect2((cx - 2.0) * ps, (cy - r_art - pad) * ps, 4.0 * ps, (r_art * 2.0 + pad * 2.0) * ps), gc)
		var g_sz: float = s_out + 6.0
		RenderingServer.canvas_item_add_rect(rid, Rect2((cx - floorf(g_sz * 0.5)) * ps, (cy - floorf(g_sz * 0.5)) * ps, g_sz * ps, g_sz * ps), gc)
	elif kind == "ring" or kind == "shockwave":
		var r_sw: float = maxf(2.0, roundf(rad))
		var segs: int = clampi(int(ceilf(r_sw * 1.8)), 16, 48)
		var pad_r: float = 2.0
		var g_sz_r: float = sz + pad_r * 2.0
		for si in range(segs):
			var sa: float = (TAU * float(si)) / float(segs)
			var sx: float = cx + roundf(cos(sa) * r_sw)
			var sy: float = cy + roundf(sin(sa) * r_sw * 0.70)
			RenderingServer.canvas_item_add_rect(rid, Rect2((sx - pad_r) * ps, (sy - pad_r) * ps, g_sz_r * ps, g_sz_r * ps), gc)
	elif kind == "arc":
		var dir_a: float = float(prim.get("angle", 0.0))
		var raw_sp: float = float(prim.get("spread", 1.05))
		var sp_abs: float = maxf(0.15, absf(raw_sp))
		var sp_sign: float = -1.0 if raw_sp < 0.0 else 1.0
		var segs_a: int = clampi(int(ceilf(rad * sp_abs * 0.9)), 4, 18)
		var pad_a: float = 2.0
		var g_sz_a: float = sz + pad_a * 2.0
		for si in range(segs_a):
			var frac_a: float = (float(si) / maxf(1.0, float(segs_a - 1))) - 0.5
			var aa: float = dir_a + frac_a * sp_abs * sp_sign
			var ax: float = cx + roundf(cos(aa) * rad * 0.5)
			var ay: float = cy + roundf(sin(aa) * rad * 0.35)
			RenderingServer.canvas_item_add_rect(rid, Rect2((ax - pad_a) * ps, (ay - pad_a) * ps, g_sz_a * ps, g_sz_a * ps), gc)
	else:
		var pad_d: float = 2.0
		var ox: float = cx - floorf(sz * 0.5) - pad_d
		var oy: float = cy - floorf(sz * 0.5) - pad_d
		RenderingServer.canvas_item_add_rect(rid, Rect2(ox * ps, oy * ps, (sz + pad_d * 2.0) * ps, (sz + pad_d * 2.0) * ps), gc)


func _draw_vfx_primitive(rid: RID, prim: Dictionary, ps: float, bayer_budget_ref: Array[int]) -> void:
	var kind: String = str(prim.get("kind", "burst"))
	var cx: float = float(int(prim.get("x", 0)))
	var cy: float = float(int(prim.get("y", 0)))
	var sz_i: int = maxi(1, int(prim.get("size", 1)))
	var sz: float = float(sz_i)
	var rad: float = maxf(1.0, float(int(prim.get("radius", sz_i))))
	var alpha: float = clampf(float(prim.get("alpha", 1.0)), 0.0, 1.0)
	var fade_mode: String = str(prim.get("fade_mode", "alpha"))
	var use_bayer: bool = false
	var eff_alpha: float = alpha
	if fade_mode == "bayer4":
		if alpha <= 0.5 / 16.0:
			return
		if alpha >= 15.5 / 16.0:
			eff_alpha = 1.0
		else:
			use_bayer = true
			eff_alpha = 1.0
	elif alpha <= 0.01:
		return
	var base_c: Color = prim.get("color", Color.WHITE) as Color if prim.get("color") is Color else Color.WHITE
	var col := Color(base_c.r, base_c.g, base_c.b, base_c.a * eff_alpha)
	var out_raw: Color = prim.get("outline", Color(0.0, 0.0, 0.0, 0.0)) as Color if prim.get("outline") is Color else Color(0.0, 0.0, 0.0, 0.0)
	var has_out: bool = out_raw.a > 0.01
	var out_c := Color(out_raw.r, out_raw.g, out_raw.b, clampf(out_raw.a * eff_alpha, 0.0, 1.0))

	if kind == "flash":
		var r_art: float = maxf(1.0, roundf(rad))
		if use_bayer:
			r_art = minf(r_art, 24.0)
		var s_out: float = maxf(2.0, roundf(r_art * 1.15))
		var s_in: float = maxf(1.0, roundf(r_art * 0.55))
		var core_c := Color(1.0, 0.99, 0.92, clampf(eff_alpha * 1.2, 0.0, 1.0))
		if use_bayer:
			var h_x0: int = int(roundf(cx - r_art))
			var h_y0: int = int(roundf(cy))
			var h_w: int = int(r_art * 2.0)
			var v_x0: int = int(roundf(cx))
			var v_y0: int = int(roundf(cy - r_art))
			var v_h: int = int(r_art * 2.0)
			var so_x: int = int(cx - floorf(s_out * 0.5))
			var so_y: int = int(cy - floorf(s_out * 0.5))
			var so_sz: int = int(s_out)
			var si_x: int = int(cx - floorf(s_in * 0.5))
			var si_y: int = int(cy - floorf(s_in * 0.5))
			var si_sz: int = int(s_in)
			if has_out:
				_draw_bayer_rect_outline(rid, h_x0, h_y0, h_w, 1, alpha, out_c, ps, bayer_budget_ref)
				_draw_bayer_rect_outline(rid, v_x0, v_y0, 1, v_h, alpha, out_c, ps, bayer_budget_ref)
				_draw_bayer_rect_outline(rid, so_x, so_y, so_sz, so_sz, alpha, out_c, ps, bayer_budget_ref)
			_draw_bayer_rect_cells(rid, h_x0, h_y0, h_w, 1, alpha, col, ps, bayer_budget_ref)
			_draw_bayer_rect_cells(rid, v_x0, v_y0, 1, v_h, alpha, col, ps, bayer_budget_ref)
			_draw_bayer_rect_cells(rid, so_x, so_y, so_sz, so_sz, alpha, col, ps, bayer_budget_ref)
			_draw_bayer_rect_cells(rid, si_x, si_y, si_sz, si_sz, alpha, core_c, ps, bayer_budget_ref)
		else:
			if has_out:
				RenderingServer.canvas_item_add_rect(rid, Rect2((cx - r_art - 1.0) * ps, (cy - 1.5) * ps, (r_art * 2.0 + 2.0) * ps, 3.0 * ps), out_c)
				RenderingServer.canvas_item_add_rect(rid, Rect2((cx - 1.5) * ps, (cy - r_art - 1.0) * ps, 3.0 * ps, (r_art * 2.0 + 2.0) * ps), out_c)
			RenderingServer.canvas_item_add_rect(rid, Rect2((cx - r_art) * ps, (cy - 0.5) * ps, (r_art * 2.0) * ps, ps), col)
			RenderingServer.canvas_item_add_rect(rid, Rect2((cx - 0.5) * ps, (cy - r_art) * ps, ps, (r_art * 2.0) * ps), col)
			RenderingServer.canvas_item_add_rect(rid, Rect2((cx - floorf(s_out * 0.5)) * ps, (cy - floorf(s_out * 0.5)) * ps, s_out * ps, s_out * ps), col)
			RenderingServer.canvas_item_add_rect(rid, Rect2((cx - floorf(s_in * 0.5)) * ps, (cy - floorf(s_in * 0.5)) * ps, s_in * ps, s_in * ps), core_c)
	elif kind == "ring" or kind == "shockwave":
		var r_sw: float = maxf(2.0, roundf(rad))
		var segs: int = clampi(int(ceilf(r_sw * 1.8)), 16, 48)
		if has_out:
			for si in range(segs):
				var sa: float = (TAU * float(si)) / float(segs)
				var sx: float = cx + roundf(cos(sa) * r_sw)
				var sy: float = cy + roundf(sin(sa) * r_sw * 0.70)
				if use_bayer:
					_draw_bayer_rect_outline(rid, int(sx), int(sy), sz_i, sz_i, alpha, out_c, ps, bayer_budget_ref)
				else:
					RenderingServer.canvas_item_add_rect(rid, Rect2((sx - 1.0) * ps, (sy - 1.0) * ps, (sz + 2.0) * ps, (sz + 2.0) * ps), out_c)
		for si in range(segs):
			var sa2: float = (TAU * float(si)) / float(segs)
			var sx2: float = cx + roundf(cos(sa2) * r_sw)
			var sy2: float = cy + roundf(sin(sa2) * r_sw * 0.70)
			if use_bayer:
				_draw_bayer_rect_cells(rid, int(sx2), int(sy2), sz_i, sz_i, alpha, col, ps, bayer_budget_ref)
			else:
				RenderingServer.canvas_item_add_rect(rid, Rect2(sx2 * ps, sy2 * ps, sz * ps, sz * ps), col)
	elif kind == "arc":
		var dir_a: float = float(prim.get("angle", 0.0))
		var raw_sp: float = float(prim.get("spread", 1.05))
		var sp_abs: float = maxf(0.15, absf(raw_sp))
		var sp_sign: float = -1.0 if raw_sp < 0.0 else 1.0
		var segs_a: int = clampi(int(ceilf(rad * sp_abs * 0.9)), 4, 18)
		for si in range(segs_a):
			var frac_a: float = (float(si) / maxf(1.0, float(segs_a - 1))) - 0.5
			var aa: float = dir_a + frac_a * sp_abs * sp_sign
			var ax: float = cx + roundf(cos(aa) * rad * 0.5)
			var ay: float = cy + roundf(sin(aa) * rad * 0.35)
			if use_bayer:
				if has_out:
					_draw_bayer_rect_outline(rid, int(ax), int(ay), sz_i, sz_i, alpha, out_c, ps, bayer_budget_ref)
				_draw_bayer_rect_cells(rid, int(ax), int(ay), sz_i, sz_i, alpha, col, ps, bayer_budget_ref)
			else:
				if has_out:
					RenderingServer.canvas_item_add_rect(rid, Rect2((ax - 1.0) * ps, (ay - 1.0) * ps, (sz + 2.0) * ps, (sz + 2.0) * ps), out_c)
				RenderingServer.canvas_item_add_rect(rid, Rect2(ax * ps, ay * ps, sz * ps, sz * ps), col)
	else:
		var ox: float = cx - floorf(sz * 0.5)
		var oy: float = cy - floorf(sz * 0.5)
		var ox_i: int = int(ox)
		var oy_i: int = int(oy)
		if use_bayer:
			if sz_i == 1:
				var pi: int = int(prim.get("speck_index", 0))
				if not _VfxLib.bayer4_keep(pi & 3, (pi >> 2) & 3, alpha):
					return
				if has_out:
					_draw_solid_rect_outline(rid, ox_i, oy_i, 1, 1, out_c, ps)
				RenderingServer.canvas_item_add_rect(rid, Rect2(ox * ps, oy * ps, ps, ps), col)
			else:
				if has_out:
					_draw_bayer_rect_outline(rid, ox_i, oy_i, sz_i, sz_i, alpha, out_c, ps, bayer_budget_ref)
				_draw_bayer_rect_cells(rid, ox_i, oy_i, sz_i, sz_i, alpha, col, ps, bayer_budget_ref)
		else:
			if has_out:
				RenderingServer.canvas_item_add_rect(rid, Rect2((ox - 1.0) * ps, (oy - 1.0) * ps, (sz + 2.0) * ps, (sz + 2.0) * ps), out_c)
			RenderingServer.canvas_item_add_rect(rid, Rect2(ox * ps, oy * ps, sz * ps, sz * ps), col)


func _render_fx_specks() -> void:
	var ground_prims: Array[Dictionary] = []
	var ground_glow_prims: Array[Dictionary] = []
	var over_prims: Array[Dictionary] = []
	var over_glow_prims: Array[Dictionary] = []
	if not _vfx_instances.is_empty():
		for entry in _vfx_instances:
			var tn_wr: WeakRef = entry.get("terrain_wr", null) as WeakRef
			var tn: Node = (tn_wr.get_ref() as Node) if tn_wr != null else null
			var fx_wxy: Vector2 = entry.get("fx_world_xy", Vector2.ZERO) as Vector2
			if _is_fow_hidden_at(tn, fx_wxy):
				continue
			var inst: RefCounted = entry.get("inst", null) as RefCounted
			if inst == null:
				continue
			var gp_v: Variant = inst.call("get_draw_primitives", "ground")
			if gp_v is Array:
				for p_d in (gp_v as Array):
					if p_d is Dictionary:
						var gd: Dictionary = p_d as Dictionary
						ground_prims.append(gd)
						if float(gd.get("glow_k", 0.0)) > 0.001:
							ground_glow_prims.append(gd)
			var op_v: Variant = inst.call("get_draw_primitives", "over")
			if op_v is Array:
				for p_d in (op_v as Array):
					if p_d is Dictionary:
						var od: Dictionary = p_d as Dictionary
						over_prims.append(od)
						if float(od.get("glow_k", 0.0)) > 0.001:
							over_glow_prims.append(od)

	var has_over: bool = (not _fx_specks.is_empty()) or (_rotor_blur_alpha > 0.001) or (not over_prims.is_empty())
	var has_over_glow: bool = not over_glow_prims.is_empty()
	var has_ground: bool = not ground_prims.is_empty()
	var has_ground_glow: bool = not ground_glow_prims.is_empty()
	if not has_over and not has_over_glow and not has_ground and not has_ground_glow:
		if _fx_glow_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_glow_rid)
			RenderingServer.canvas_item_set_visible(_fx_glow_rid, false)
		if _fx_under_glow_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_under_glow_rid)
			RenderingServer.canvas_item_set_visible(_fx_under_glow_rid, false)
		if _fx_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_rid)
			RenderingServer.canvas_item_set_visible(_fx_rid, false)
		if _fx_under_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_under_rid)
			RenderingServer.canvas_item_set_visible(_fx_under_rid, false)
		return
	if not is_inside_tree():
		return
	var ps: float = maxf(1.0, pixel_scale)
	var bayer_budget_ref: Array[int] = [0]
	if has_ground:
		_ensure_fx_under_rid()
		if _fx_under_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_under_rid)
			RenderingServer.canvas_item_set_visible(_fx_under_rid, true)
			for g_prim in ground_prims:
				_draw_vfx_primitive(_fx_under_rid, g_prim, ps, bayer_budget_ref)
	elif _fx_under_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_under_rid)
		RenderingServer.canvas_item_set_visible(_fx_under_rid, false)

	if has_ground_glow:
		_ensure_fx_under_glow_rid()
		if _fx_under_glow_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_under_glow_rid)
			RenderingServer.canvas_item_set_visible(_fx_under_glow_rid, true)
			for gg_prim in ground_glow_prims:
				_draw_vfx_glow_primitive(_fx_under_glow_rid, gg_prim, ps)
	elif _fx_under_glow_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_under_glow_rid)
		RenderingServer.canvas_item_set_visible(_fx_under_glow_rid, false)

	if has_over_glow:
		_ensure_fx_glow_rid()
		if _fx_glow_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_glow_rid)
			RenderingServer.canvas_item_set_visible(_fx_glow_rid, true)
			for og_prim in over_glow_prims:
				_draw_vfx_glow_primitive(_fx_glow_rid, og_prim, ps)
	elif _fx_glow_rid.is_valid():
		RenderingServer.canvas_item_clear(_fx_glow_rid)
		RenderingServer.canvas_item_set_visible(_fx_glow_rid, false)

	if not has_over:
		if _fx_rid.is_valid():
			RenderingServer.canvas_item_clear(_fx_rid)
			RenderingServer.canvas_item_set_visible(_fx_rid, false)
		return
	_ensure_fx_rid()
	if not _fx_rid.is_valid():
		return
	RenderingServer.canvas_item_clear(_fx_rid)
	RenderingServer.canvas_item_set_visible(_fx_rid, true)
	for o_prim in over_prims:
		_draw_vfx_primitive(_fx_rid, o_prim, ps, bayer_budget_ref)
	if _rotor_blur_alpha > 0.001:
		var pitch_rad_rb: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
		var sq_y_rb: float = sin(pitch_rad_rb)
		var lift_art_rb: float = get_standalone_altitude_lift_px() / ps
		var rcx: float = roundf(_rotor_blur_offset_px.x)
		var rcy: float = roundf(_rotor_blur_offset_px.y - lift_art_rb)
		var r_rad: float = maxf(2.0, roundf(_rotor_blur_radius_px))
		var ring_segs: int = clampi(int(ceilf(r_rad * 2.0)), 18, 48)
		var ring_col := Color(0.76, 0.80, 0.86, 0.24 * _rotor_blur_alpha)
		for si in range(ring_segs):
			var sa: float = (TAU * float(si)) / float(ring_segs)
			var sx: float = rcx + roundf(cos(sa) * r_rad)
			var sy: float = rcy + roundf(sin(sa) * r_rad * sq_y_rb)
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2(sx * ps, sy * ps, 2.0 * ps, 2.0 * ps),
				ring_col
			)
		var blade_col := Color(0.92, 0.95, 0.98, 0.56 * _rotor_blur_alpha)
		var smear_arc: float = 0.55
		var rad_steps: int = clampi(int(ceilf(r_rad / 2.0)), 3, 12)
		for bi in range(_rotor_blur_blades):
			var base_a: float = _rotor_blur_angle_rad + (TAU * float(bi)) / float(_rotor_blur_blades)
			for wi in range(3):
				var wa: float = base_a - float(wi) * (smear_arc * 0.45)
				var w_alpha: float = blade_col.a * (1.0 - float(wi) * 0.28)
				var wc := Color(blade_col.r, blade_col.g, blade_col.b, w_alpha)
				for ri in range(1, rad_steps + 1):
					var rr: float = (float(ri) / float(rad_steps)) * r_rad
					var bx: float = rcx + roundf(cos(wa) * rr)
					var by: float = rcy + roundf(sin(wa) * rr * sq_y_rb)
					RenderingServer.canvas_item_add_rect(
						_fx_rid,
						Rect2(bx * ps, by * ps, 2.0 * ps, 2.0 * ps),
						wc
					)
	for sp in _fx_specks:
		var life: float = float(sp["life"])
		var max_life: float = maxf(0.001, float(sp["max_life"]))
		var t: float = clampf(life / max_life, 0.0, 1.0)
		var age_t: float = 1.0 - t
		var pos: Vector2 = sp["pos"]
		var base_col: Color = sp["color"]
		var base_size: float = float(sp["size"])
		var cx: float = roundf(pos.x)
		var cy: float = roundf(pos.y)
		var kind: String = str(sp["kind"])
		if kind == "flash":
			var r_art: float = maxf(1.0, roundf(base_size * (0.65 + 0.35 * t)))
			var outer_col := Color(base_col.r, base_col.g, base_col.b, base_col.a * clampf(t * 1.4, 0.0, 1.0))
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - r_art) * ps, (cy - 0.5) * ps, (r_art * 2.0) * ps, ps),
				outer_col
			)
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - 0.5) * ps, (cy - r_art) * ps, ps, (r_art * 2.0) * ps),
				outer_col
			)
			var s_out: float = maxf(2.0, roundf(r_art * 1.15))
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - s_out * 0.5) * ps, (cy - s_out * 0.5) * ps, s_out * ps, s_out * ps),
				outer_col
			)
			var s_in: float = maxf(1.0, roundf(r_art * 0.55))
			var core_col := Color(1.0, 0.99, 0.92, clampf(t * 1.8, 0.0, 1.0))
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - s_in * 0.5) * ps, (cy - s_in * 0.5) * ps, s_in * ps, s_in * ps),
				core_col
			)
		elif kind == "ramp_dust":
			var ramp_v: Variant = sp.get("ramp", PackedColorArray())
			var q_col: Color = base_col
			if ramp_v is PackedColorArray and not (ramp_v as PackedColorArray).is_empty():
				var ramp: PackedColorArray = ramp_v as PackedColorArray
				var r_idx: int = clampi(int(floor(age_t * float(ramp.size()))), 0, ramp.size() - 1)
				q_col = ramp[r_idx]
			var hs: float = maxf(2.0, roundf(lerpf(base_size, base_size * 1.9, age_t)))
			var ox: float = roundf(cx - hs * 0.5)
			var oy: float = roundf(cy - hs * 0.5)
			var out_col := Color(0.06, 0.05, 0.07, clampf(q_col.a, 0.35, 1.0))
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((ox - 1.0) * ps, (oy - 1.0) * ps, (hs + 2.0) * ps, (hs + 2.0) * ps),
				out_col
			)
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2(ox * ps, oy * ps, hs * ps, hs * ps),
				q_col
			)
		elif kind == "shockwave":
			var ramp_sv: Variant = sp.get("ramp", PackedColorArray())
			var qs_col: Color = base_col
			if ramp_sv is PackedColorArray and not (ramp_sv as PackedColorArray).is_empty():
				var sramp: PackedColorArray = ramp_sv as PackedColorArray
				var sr_idx: int = clampi(int(floor(age_t * float(sramp.size()))), 0, sramp.size() - 1)
				qs_col = sramp[sr_idx]
			var r_sw: float = maxf(2.0, roundf(lerpf(2.0, base_size, 1.0 - t * t)))
			var segs: int = clampi(int(ceilf(r_sw * 1.8)), 16, 48)
			var sw_out_col := Color(0.06, 0.05, 0.07, clampf(qs_col.a, 0.35, 1.0))
			for si in range(segs):
				var sa: float = (TAU * float(si)) / float(segs)
				var sx: float = cx + roundf(cos(sa) * r_sw)
				var sy: float = cy + roundf(sin(sa) * r_sw * 0.70)
				RenderingServer.canvas_item_add_rect(
					_fx_rid,
					Rect2((sx - 1.0) * ps, (sy - 1.0) * ps, 4.0 * ps, 4.0 * ps),
					sw_out_col
				)
			for si in range(segs):
				var sa: float = (TAU * float(si)) / float(segs)
				var sx: float = cx + roundf(cos(sa) * r_sw)
				var sy: float = cy + roundf(sin(sa) * r_sw * 0.70)
				RenderingServer.canvas_item_add_rect(
					_fx_rid,
					Rect2(sx * ps, sy * ps, 2.0 * ps, 2.0 * ps),
					qs_col
				)
		elif kind == "signal_arc":
			var dir_a: float = float(sp.get("dir_yaw_rad", 0.0))
			var spread: float = float(sp.get("arc_spread_rad", 1.05))
			var r_arc: float = maxf(3.0, roundf(lerpf(3.0, base_size, age_t)))
			var segs_a: int = clampi(int(ceilf(r_arc * spread * 0.9)), 5, 20)
			var a_col := Color(base_col.r, base_col.g, base_col.b, base_col.a * clampf(t * 1.25, 0.0, 1.0))
			var a_out := Color(0.04, 0.08, 0.14, clampf(a_col.a * 0.75, 0.0, 1.0))
			for si in range(segs_a):
				var frac_a: float = (float(si) / maxf(1.0, float(segs_a - 1))) - 0.5
				var aa: float = dir_a + frac_a * spread
				var ax: float = cx + roundf(cos(aa) * r_arc)
				var ay: float = cy + roundf(sin(aa) * r_arc * 0.70)
				RenderingServer.canvas_item_add_rect(
					_fx_rid,
					Rect2((ax - 1.0) * ps, (ay - 1.0) * ps, 3.0 * ps, 3.0 * ps),
					a_out
				)
				RenderingServer.canvas_item_add_rect(
					_fx_rid,
					Rect2(ax * ps, ay * ps, 1.0 * ps, 1.0 * ps),
					a_col
				)
		elif kind == "contrail":
			var hs_c: float = maxf(1.0, roundf(lerpf(1.0, base_size, t)))
			var c_col := Color(base_col.r, base_col.g, base_col.b, base_col.a * t)
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - floorf(hs_c * 0.5)) * ps, (cy - floorf(hs_c * 0.5)) * ps, hs_c * ps, hs_c * ps),
				c_col
			)
		else:
			var hs: float = maxf(1.0, roundf(lerpf(base_size, base_size * 2.1, age_t)))
			var d_col := Color(base_col.r, base_col.g, base_col.b, base_col.a * t)
			RenderingServer.canvas_item_add_rect(
				_fx_rid,
				Rect2((cx - hs * 0.5) * ps, (cy - hs * 0.5) * ps, hs * ps, hs * ps),
				d_col
			)


## Set pusher world position (auto-converted to stack-local art pixels) for dithered BODY cutout.
func set_pusher_world_pos(world_pos: Vector2) -> void:
	var ref_pos: Vector2 = global_position if is_inside_tree() else position
	var inv_s: float = 1.0 / maxf(0.05, pixel_scale)
	pusher_local_px = (world_pos - ref_pos) * inv_s


## Bind a W x R RGBA8 palette-rows texture (row 0 = source palette, row k = replacement colors).
func set_palette_rows_texture(tex: Texture2D, row_count: int = 0, col_count: int = 0) -> void:
	_palette_rows_tex = tex
	if tex != null:
		var tw: int = tex.get_width()
		var th: int = tex.get_height()
		_palette_row_cols = col_count if col_count > 0 else tw
		_palette_row_count = row_count if row_count > 0 else th
	else:
		_palette_row_cols = 0
		_palette_row_count = 0
	_update_part_shader_uniforms()
	_mark_dirty()


## Pin a crisp 2D CanvasItem (Sprite2D, Label, badge) to an articulated socket (Billboard-at-Socket).
func attach_socket_decal(
	socket_id: String,
	node: CanvasItem,
	offset_px: Vector2 = Vector2.ZERO,
	hide_when_occluded: bool = true,
	inherit_screen_angle: bool = false
) -> bool:
	if socket_id.is_empty() or node == null or not is_instance_valid(node):
		return false
	_socket_decals[socket_id] = {
		"node": node,
		"offset_px": offset_px,
		"hide_when_occluded": hide_when_occluded,
		"inherit_screen_angle": inherit_screen_angle,
	}
	if not _parts.is_empty():
		var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
		_sync_socket_decals(resolved_by_id)
	return true


func detach_socket_decal(socket_id: String) -> void:
	_socket_decals.erase(socket_id)


func clear_socket_decals() -> void:
	_socket_decals.clear()


func _sync_socket_decals(resolved_by_id: Dictionary) -> void:
	if _socket_decals.is_empty():
		return
	var stale: Array[String] = []
	for sid_key in _socket_decals.keys():
		var sid: String = str(sid_key)
		var entry: Dictionary = _socket_decals[sid]
		var node_v: Variant = entry.get("node", null)
		if node_v == null or not is_instance_valid(node_v):
			stale.append(sid)
			continue
		var ci: CanvasItem = node_v as CanvasItem
		var target_sock: Dictionary = {}
		for s in _sockets:
			if str(s["id"]) == sid:
				target_sock = s
				break
		if target_sock.is_empty():
			ci.visible = false
			continue
		var sw: Dictionary = _resolve_socket_world_pos(target_sock, resolved_by_id)
		var proj: Dictionary = _project_socket_dict(sw, resolved_by_id)
		var off: Vector2 = entry.get("offset_px", Vector2.ZERO)
		var is_child_node: bool = ci.get_parent() == self
		var p_snapped: Vector2 = ((proj["local_position"] as Vector2) + off).round() if is_child_node else ((proj["position"] as Vector2) + off).round()
		if ci is Node2D:
			var n2d: Node2D = ci as Node2D
			if is_child_node:
				n2d.position = p_snapped
			else:
				n2d.global_position = p_snapped
			if bool(entry.get("inherit_screen_angle", false)):
				n2d.rotation = float(proj["screen_angle"])
		elif ci is Control:
			var ctrl: Control = ci as Control
			if is_child_node:
				ctrl.position = p_snapped
			else:
				ctrl.global_position = p_snapped
		if bool(proj.get("clipped", false)):
			ci.visible = false
		elif bool(entry.get("hide_when_occluded", true)):
			ci.visible = not bool(proj["occluded"])
		else:
			ci.visible = true
	for sid in stale:
		_socket_decals.erase(sid)


func set_part_visible(part_id: String, is_visible: bool) -> void:
	_part_visibility[part_id] = is_visible
	_mark_dirty()


func set_part_angle_deg(part_id: String, angle_deg: float) -> void:
	_part_angles[part_id] = deg_to_rad(angle_deg)
	_mark_dirty()


func clear_part_angle(part_id: String) -> void:
	_part_angles.erase(part_id)
	_mark_dirty()


func _compute_sun_dir() -> Vector3:
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(sun_elev_deg)
	return Vector3(
		cos(el_rad) * cos(az_rad),
		cos(el_rad) * sin(az_rad),
		sin(el_rad)
	)


## Compute directional ground shadow throw vector `(kX, kY) = (-lx/lz, -ly/lz)`
## matching runtime `computeShadowThrowVector`.
func compute_shadow_throw_vector() -> Dictionary:
	var el_deg: float = clampf(sun_elev_deg, 28.0, 85.0)
	var az_rad: float = deg_to_rad(sun_az_deg)
	var el_rad: float = deg_to_rad(el_deg)
	var lx: float = cos(el_rad) * cos(az_rad)
	var ly: float = cos(el_rad) * sin(az_rad)
	var lz: float = sin(el_rad)
	return {
		"kX": -lx / lz,
		"kY": -ly / lz,
		"lx": lx,
		"ly": ly,
		"lz": lz,
		"elev_deg": el_deg,
	}


func _ensure_fast_reflection_material(p: Dictionary) -> ShaderMaterial:
	var existing: ShaderMaterial = p.get("fast_reflection_material", null)
	if existing != null:
		return existing
	if _fast_shader == null or p.get("slice_lut_tex", null) == null:
		return null
	var frm := ShaderMaterial.new()
	frm.shader = _fast_shader
	var ctex: Texture2D = p.get("color_tex", null)
	var ntex: Texture2D = p.get("normal_tex", null)
	var etex: Texture2D = p.get("emissive_tex", null)
	var ttex: Texture2D = p.get("team_tex", null)
	frm.set_shader_parameter("color_tex", ctex if ctex != null else _empty_tex)
	frm.set_shader_parameter("normal_tex", ntex if ntex != null else _empty_tex)
	frm.set_shader_parameter("emissive_tex", etex if etex != null else _empty_tex)
	frm.set_shader_parameter("team_tex", ttex if ttex != null else _empty_tex)
	frm.set_shader_parameter("slice_lut_tex", p.get("slice_lut_tex", null))
	var fc: int = int(p.get("frame_count", 1))
	var spf: int = int(p.get("slices_per_frame", 1))
	frm.set_shader_parameter("lut_count", maxi(1, fc * spf))
	frm.set_shader_parameter("slice_size", Vector2(float(int(p.get("slice_w", 64))), float(int(p.get("slice_h", 64)))))
	frm.set_shader_parameter("pivot_xy", p.get("pivot_xy", Vector2(32.0, 32.0)))
	frm.set_shader_parameter("use_normal_sun", dynamic_sun and ntex != null)
	frm.set_shader_parameter("flip_normal_y", _normal_convention == "directx")
	frm.set_shader_parameter("sun_dir", _compute_sun_dir())
	frm.set_shader_parameter("use_team_color", use_team_color and ttex != null)
	frm.set_shader_parameter("team_rgb", Vector3(team_color.r, team_color.g, team_color.b))
	frm.set_shader_parameter("use_emissive", etex != null)
	frm.set_shader_parameter("emissive_boost", 0.34)
	frm.set_shader_parameter("is_multimesh_swarm", false)
	frm.set_shader_parameter("shadow_only_pass", false)
	frm.set_shader_parameter("water_reflection_pass", true)
	frm.set_shader_parameter("encode_batch_id_alpha", false)
	frm.set_shader_parameter("encode_xray_alpha_tag", false)
	frm.set_shader_parameter("unit_id_5b", 0)
	frm.set_shader_parameter("ghost_opacity", 1.0)
	frm.set_shader_parameter("terrain_occlude_z_vox", 0.0)
	frm.set_shader_parameter("pusher_cutout_enabled", false)
	frm.set_shader_parameter("palette_row_enabled", false)
	frm.set_shader_parameter("water_level_z_local", water_level_z)
	frm.set_shader_parameter("water_reflection_ripple_px", water_reflection_ripple_px)
	frm.set_shader_parameter("water_time_sec", _water_time_sec)
	frm.set_shader_parameter("water_hull_occlude_strength", water_hull_occlude_strength)
	frm.set_shader_parameter("water_reflection_tint", _water_shallow_rgb)
	frm.set_shader_parameter("clip_z_offset", clip_z_offset)
	_push_terrain_uniforms_to_material(frm, true)
	p["fast_reflection_material"] = frm
	return frm


func _ensure_reflection_pipeline() -> void:
	if not water_reflection_enabled or not is_inside_tree():
		return
	if _external_outline_parent_rid.is_valid() and not _external_reflection_parent_rid.is_valid():
		var pnode := get_parent()
		if pnode != null and pnode.has_method("ensure_reflection_group"):
			var rrid: RID = pnode.call("ensure_reflection_group")
			if rrid.is_valid():
				_external_reflection_parent_rid = rrid
	if _reflection_group == null and not _external_reflection_parent_rid.is_valid():
		_reflection_group = CanvasGroup.new()
		_reflection_group.name = "_ReflectionGroup"
		_reflection_group.z_index = -1
		_reflection_group.z_as_relative = true
		_reflection_group.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, water_reflection_alpha)
		add_child(_reflection_group, false, Node.INTERNAL_MODE_FRONT)
		move_child(_reflection_group, 0)
	if not _reflection_root_rid.is_valid():
		_reflection_root_rid = RenderingServer.canvas_item_create()
		var r_parent: RID = _external_reflection_parent_rid if _external_reflection_parent_rid.is_valid() else (_reflection_group.get_canvas_item() if _reflection_group != null else get_canvas_item())
		RenderingServer.canvas_item_set_parent(_reflection_root_rid, r_parent)
		RenderingServer.canvas_item_set_z_index(_reflection_root_rid, 0)
		RenderingServer.canvas_item_set_default_texture_filter(
			_reflection_root_rid,
			RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		)


func _update_part_shader_uniforms() -> void:
	var sun_v: Vector3 = _compute_sun_dir()
	var flip_y: bool = _normal_convention == "directx"
	var team_v := Vector3(team_color.r, team_color.g, team_color.b)
	var sh_rgb := Vector3(shadow_color.r, shadow_color.g, shadow_color.b)
	var pal_count: int = mini(64, _palette_rgb.size())
	var pal_active: bool = palette_lock_override and pal_count >= 2

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms() if not _parts.is_empty() else {}
	var bounds_z_u: Vector2i = _compute_static_z_bounds(_parts)
	var eff_alt_u: float = 0.0 if _terrain_binding_enabled else maxf(0.0, altitude_vox + _pose_alt_vox)
	for p in _parts:
		var use_ns: bool = dynamic_sun and p["normal_tex"] != null
		var use_tc: bool = use_team_color and p["team_tex"] != null
		var use_em: bool = p["emissive_tex"] != null
		var pid_u: String = str(p["id"])
		var pd_u: Dictionary = _compute_part_deform_params(pid_u, resolved_by_id, bounds_z_u.x, bounds_z_u.y)

		var mat: ShaderMaterial = p["material"]
		if mat != null:
			mat.set_shader_parameter("use_normal_sun", use_ns)
			mat.set_shader_parameter("flip_normal_y", flip_y)
			mat.set_shader_parameter("sun_dir", sun_v)
			mat.set_shader_parameter("use_team_color", use_tc)
			mat.set_shader_parameter("team_rgb", team_v)
			mat.set_shader_parameter("use_emissive", use_em)
			mat.set_shader_parameter("emissive_boost", 0.34)
			mat.set_shader_parameter("palette_lock_enabled", pal_active)
			mat.set_shader_parameter("palette_count", pal_count)
			if pal_count > 0:
				mat.set_shader_parameter("palette_rgb", _palette_rgb)
				mat.set_shader_parameter("palette_oklab", _palette_oklab)
			mat.set_shader_parameter("outline_mode", 0)
			mat.set_shader_parameter("cell_uv_bounds", Vector4(0.0, 0.0, 1.0, 1.0))
			mat.set_shader_parameter("shading_bands", shading_bands)
			mat.set_shader_parameter("hue_shift_strength", hue_shift_strength)
			mat.set_shader_parameter("occlusion_dither_enabled", terrain_occlude_z_vox > 0.001)
			mat.set_shader_parameter("hit_flash_amount", _hit_flash_amount)
			mat.set_shader_parameter("hit_flash_rgb", _hit_flash_rgb)

		var fast_mat: ShaderMaterial = p.get("fast_material", null)
		var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
		var fast_refl_mat: ShaderMaterial = p.get("fast_reflection_material", null)
		for fm in [fast_mat, fast_sh_mat, fast_refl_mat]:
			if fm == null:
				continue
			fm.set_shader_parameter("use_normal_sun", use_ns)
			fm.set_shader_parameter("flip_normal_y", flip_y)
			fm.set_shader_parameter("sun_dir", sun_v)
			fm.set_shader_parameter("self_shadow_strength", self_shadow_strength)
			fm.set_shader_parameter("use_team_color", use_tc)
			fm.set_shader_parameter("team_rgb", team_v)
			fm.set_shader_parameter("use_emissive", use_em)
			fm.set_shader_parameter("emissive_boost", 0.34)
			fm.set_shader_parameter("palette_lock_enabled", pal_active)
			fm.set_shader_parameter("palette_count", pal_count)
			if pal_count > 0:
				fm.set_shader_parameter("palette_rgb", _palette_rgb)
				fm.set_shader_parameter("palette_oklab", _palette_oklab)
			fm.set_shader_parameter("shading_bands", shading_bands)
			fm.set_shader_parameter("hue_shift_strength", hue_shift_strength)
			fm.set_shader_parameter("shadow_rgb", sh_rgb)
			fm.set_shader_parameter("z_stride", z_stride)
			fm.set_shader_parameter("unit_world_pos", _unit_world_pos)
			fm.set_shader_parameter("unit_world_scale", _resolve_unit_world_scale())
			fm.set_shader_parameter("deform_shear_xy", deform_shear_xy)
			fm.set_shader_parameter("deform_twist_z", deform_twist_z)
			fm.set_shader_parameter("deform_squash_z", maxf(0.05, deform_squash_z))
			fm.set_shader_parameter("deform_wave_amp_xy", deform_wave_amp_xy)
			fm.set_shader_parameter("deform_wave_freq", deform_wave_freq)
			fm.set_shader_parameter("deform_wave_phase", deform_wave_phase)
			fm.set_shader_parameter("deform_wave_anchor_z", deform_wave_anchor_z)
			fm.set_shader_parameter("part_deform_scale", float(pd_u["scale"]))
			fm.set_shader_parameter("part_deform_base_offset_xy", pd_u["base_offset_xy"] as Vector2)
			fm.set_shader_parameter("altitude_vox", eff_alt_u)
			fm.set_shader_parameter("clip_z_offset", clip_z_offset)
			_push_terrain_uniforms_to_material(fm, true)
		var enc_xray: bool = _external_outline_parent_rid.is_valid() or outline_mode > 0
		if fast_mat != null:
			# Unconditionally apply persistent batch-ID encoding state (survives load_manifest())
			fast_mat.set_shader_parameter("shadow_only_pass", false)
			fast_mat.set_shader_parameter("encode_batch_id_alpha", _batch_encode_id_alpha)
			fast_mat.set_shader_parameter("encode_xray_alpha_tag", enc_xray)
			fast_mat.set_shader_parameter("unit_id_5b", _batch_unit_id_5b)
			fast_mat.set_shader_parameter("u_point_light_count", _point_light_count)
			fast_mat.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
			fast_mat.set_shader_parameter("u_point_light_col_int", _point_light_col_int)
			_push_searchlights_to_material(fast_mat)
			fast_mat.set_shader_parameter("vpl_light_steps", vpl_light_steps)
			fast_mat.set_shader_parameter("ghost_opacity", ghost_opacity)
			fast_mat.set_shader_parameter("terrain_occlude_z_vox", terrain_occlude_z_vox)
			fast_mat.set_shader_parameter("terrain_occlusion_alpha", terrain_occlusion_alpha)
			fast_mat.set_shader_parameter("pusher_cutout_enabled", pusher_cutout_enabled)
			fast_mat.set_shader_parameter("pusher_local_xy", pusher_local_px)
			fast_mat.set_shader_parameter("pusher_body_half_xy", pusher_body_half_xy)
			fast_mat.set_shader_parameter("pusher_body_up", pusher_body_up)
			fast_mat.set_shader_parameter("emissive_blink_period", emissive_blink_period)
			fast_mat.set_shader_parameter("emissive_blink_duty", emissive_blink_duty)
			fast_mat.set_shader_parameter("emissive_blink_phase", emissive_blink_phase)
			fast_mat.set_shader_parameter("emissive_blink_time", _blink_time)
			fast_mat.set_shader_parameter("palette_row_enabled", palette_row_enabled and _palette_rows_tex != null and _palette_row_count > 1)
			fast_mat.set_shader_parameter("palette_rows_tex", _palette_rows_tex if _palette_rows_tex != null else _empty_tex)
			fast_mat.set_shader_parameter("palette_row_index", palette_row_index)
			fast_mat.set_shader_parameter("palette_row_count", _palette_row_count)
			fast_mat.set_shader_parameter("palette_row_cols", _palette_row_cols)
			fast_mat.set_shader_parameter("curved_soft_ink", curved_soft_ink)
			fast_mat.set_shader_parameter("curved_soft_ink_strength", curved_soft_ink_strength)
			fast_mat.set_shader_parameter("form_preserving_emissive", form_preserving_emissive)
			fast_mat.set_shader_parameter("hit_flash_amount", _hit_flash_amount)
			fast_mat.set_shader_parameter("hit_flash_rgb", _hit_flash_rgb)
		if fast_sh_mat != null:
			fast_sh_mat.set_shader_parameter("shadow_only_pass", true)
			fast_sh_mat.set_shader_parameter("water_reflection_pass", false)
			fast_sh_mat.set_shader_parameter("encode_batch_id_alpha", false)
			fast_sh_mat.set_shader_parameter("encode_xray_alpha_tag", false)
			fast_sh_mat.set_shader_parameter("unit_id_5b", 0)
			fast_sh_mat.set_shader_parameter("ghost_opacity", 1.0)
			fast_sh_mat.set_shader_parameter("terrain_occlude_z_vox", 0.0)
			fast_sh_mat.set_shader_parameter("pusher_cutout_enabled", false)
			fast_sh_mat.set_shader_parameter("palette_row_enabled", false)
		if fast_refl_mat != null:
			fast_refl_mat.set_shader_parameter("shadow_only_pass", false)
			fast_refl_mat.set_shader_parameter("water_reflection_pass", true)
			fast_refl_mat.set_shader_parameter("encode_batch_id_alpha", false)
			fast_refl_mat.set_shader_parameter("encode_xray_alpha_tag", false)
			fast_refl_mat.set_shader_parameter("unit_id_5b", 0)
			fast_refl_mat.set_shader_parameter("ghost_opacity", 1.0)
			fast_refl_mat.set_shader_parameter("terrain_occlude_z_vox", 0.0)
			fast_refl_mat.set_shader_parameter("pusher_cutout_enabled", false)
			fast_refl_mat.set_shader_parameter("palette_row_enabled", false)
			fast_refl_mat.set_shader_parameter("water_level_z_local", water_level_z)
			fast_refl_mat.set_shader_parameter("water_reflection_ripple_px", water_reflection_ripple_px)
			fast_refl_mat.set_shader_parameter("water_time_sec", _water_time_sec)
			fast_refl_mat.set_shader_parameter("water_hull_occlude_strength", water_hull_occlude_strength)
			fast_refl_mat.set_shader_parameter("water_reflection_tint", _water_shallow_rgb)


func _resolve_world_dz_per_slice() -> float:
	var wh: float = float(_working_size.z if _working_size.z > 0 else 48)
	var base_n: int = maxi(1, _base_slice_count if _base_slice_count > 0 else _max_z)
	if _canonical_dz > 0.0:
		return _canonical_dz * (z_scale / maxf(0.1, _base_z_scale))
	return (wh / float(base_n)) * z_scale


static func _ease_in_out_cubic(t: float) -> float:
	var u: float = clampf(t, 0.0, 1.0)
	if u < 0.5:
		return 4.0 * u * u * u
	var f: float = -2.0 * u + 2.0
	return 1.0 - (f * f * f) * 0.5


static func _evaluate_recoil_curve(u: float) -> float:
	if u <= 0.0 or u >= 1.0:
		return 0.0
	if u < 0.16:
		var k: float = 1.0 - u / 0.16
		return 1.0 - k * k
	return 1.0 - _ease_in_out_cubic((u - 0.16) / 0.84)


func _step_recoil(dt_sec: float) -> void:
	var dt_ms: float = maxf(0.0, dt_sec) * 1000.0
	var done_ids: Array[String] = []
	for pid in _recoil_by_part.keys():
		var rec: Dictionary = _recoil_by_part[pid]
		rec["elapsed_ms"] = float(rec.get("elapsed_ms", 0.0)) + dt_ms
		var dur: float = maxf(1.0, float(rec.get("duration_ms", 180.0)))
		if float(rec["elapsed_ms"]) >= dur:
			done_ids.append(str(pid))
	for pid in done_ids:
		_recoil_by_part.erase(pid)


func _evaluate_part_recoil(part_id: String) -> Dictionary:
	if not _recoil_by_part.has(part_id):
		return {"offset_px": 0.0, "aim_yaw_rad": 0.0}
	var rec: Dictionary = _recoil_by_part[part_id]
	var dur: float = maxf(1.0, float(rec.get("duration_ms", 180.0)))
	var u: float = float(rec.get("elapsed_ms", 0.0)) / dur
	var offset_px: float = float(rec.get("distance_px", 0.0)) * _evaluate_recoil_curve(u)
	return {
		"offset_px": offset_px,
		"aim_yaw_rad": float(rec.get("aim_yaw_rad", 0.0)),
	}


static func _compute_frame_idx_from_deg(angle_deg: float, sym_period: int, frame_count: int) -> int:
	var fc: int = maxi(1, frame_count)
	if fc <= 1:
		return 0
	var sym: float = float(sym_period if (sym_period == 90 or sym_period == 180) else 360)
	var wrapped: float = fposmod(angle_deg, sym)
	return int(floor((wrapped / sym) * float(fc))) % fc


static func _quantize_xy_angle_rad(angle_deg: float, sym_period: int, frame_count: int) -> float:
	var fc: int = maxi(1, frame_count)
	var sym: float = float(sym_period if (sym_period == 90 or sym_period == 180) else 360)
	var step_deg: float = sym / float(fc)
	var full360: float = fposmod(angle_deg, 360.0)
	var snapped_deg: float = floor(full360 / step_deg) * step_deg
	return deg_to_rad(snapped_deg)


func _snap_angle_rad(ang_rad: float) -> float:
	if yaw_snap_steps <= 0:
		return ang_rad
	var step: float = TAU / float(yaw_snap_steps)
	return roundf(ang_rad / step) * step


func _effective_yaw_rad() -> float:
	return _snap_angle_rad(deg_to_rad(yaw_deg))


func _evaluate_part_motion(part: Dictionary) -> Dictionary:
	var pid: String = str(part["id"])
	var motion: Dictionary = part["motion"]
	var fc: int = maxi(1, int(part["frame_count"]))
	var axis: String = str(motion["axis"])
	var sym: int = int(motion["symmetry_period"])
	var is_xy: bool = axis == "x" or axis == "y"

	var clip_frame_idx: int = 0
	if fc > 1 and not current_clip.is_empty() and _clips.has(current_clip):
		var clip_d: Dictionary = _clips[current_clip]
		var c_start: int = maxi(0, int(clip_d.get("start", 0)))
		var c_count: int = maxi(1, int(clip_d.get("count", 1)))
		var c_fps: float = maxf(0.1, float(clip_d.get("fps", 8.0)))
		var c_loop: bool = bool(clip_d.get("loop", true))
		var raw_step: int = int(floor(_clip_time * c_fps))
		var local_step: int = posmod(raw_step, c_count) if c_loop else clampi(raw_step, 0, c_count - 1)
		clip_frame_idx = posmod(c_start + local_step, fc)

	if _part_angles.has(pid):
		var ang_rad: float = float(_part_angles[pid])
		if is_xy:
			var ang_deg: float = rad_to_deg(ang_rad)
			return {
				"yaw_rad": 0.0,
				"frame_idx": _compute_frame_idx_from_deg(ang_deg, sym, fc),
				"xy_axis": axis,
				"xy_angle_rad": _quantize_xy_angle_rad(ang_deg, sym, fc),
			}
		return {"yaw_rad": ang_rad, "frame_idx": clip_frame_idx, "xy_axis": "", "xy_angle_rad": 0.0}

	var mode: String = str(motion["mode"])
	if mode == "static":
		return {"yaw_rad": 0.0, "frame_idx": clip_frame_idx, "xy_axis": axis if is_xy else "", "xy_angle_rad": 0.0, "z_offset_px": 0.0}

	var manual_deg: float = turret_angle_deg
	var manual_rad: float = deg_to_rad(manual_deg)
	var dir_s: float = -1.0 if int(motion["direction"]) < 0 else 1.0
	var speed_deg_s: float = float(motion["speed_deg_s"])
	var sweep_deg: float = float(motion["sweep_deg"])
	var speed_rad: float = deg_to_rad(speed_deg_s)
	var sweep_rad: float = deg_to_rad(sweep_deg)
	var omega: float = speed_rad / maxf(0.15, sweep_rad)

	if mode == "piston":
		var stroke_px: float = maxf(0.0, float(motion.get("stroke_px", 4.0)))
		var z_off_px: float = (dir_s * sin(_anim_time * deg_to_rad(speed_deg_s)) * stroke_px) if auto_animate else 0.0
		return {"yaw_rad": 0.0, "frame_idx": clip_frame_idx, "xy_axis": axis if is_xy else "", "xy_angle_rad": 0.0, "z_offset_px": z_off_px}

	if mode == "scan_pause":
		var sp_deg: float = manual_deg
		if auto_animate:
			var half_sw: float = absf(sweep_deg)
			var sw_dur: float = maxf(0.05, (2.0 * half_sw) / maxf(1.0, absf(speed_deg_s)))
			var pause_dur: float = maxf(0.0, float(motion.get("pause_sec", 0.6)))
			var half_cyc: float = sw_dur + pause_dur
			var full_cyc: float = maxf(0.05, 2.0 * half_cyc)
			var tc: float = fposmod(_anim_time, full_cyc)
			var local_sw: float = 0.0
			if tc < sw_dur:
				local_sw = lerpf(-half_sw, half_sw, 0.5 - 0.5 * cos(PI * (tc / sw_dur)))
			elif tc < half_cyc:
				local_sw = half_sw
			elif tc < half_cyc + sw_dur:
				local_sw = lerpf(half_sw, -half_sw, 0.5 - 0.5 * cos(PI * ((tc - half_cyc) / sw_dur)))
			else:
				local_sw = -half_sw
			sp_deg = manual_deg + dir_s * local_sw
		if is_xy:
			return {
				"yaw_rad": 0.0,
				"frame_idx": _compute_frame_idx_from_deg(sp_deg, sym, fc),
				"xy_axis": axis,
				"xy_angle_rad": _quantize_xy_angle_rad(sp_deg, sym, fc),
				"z_offset_px": 0.0,
			}
		return {"yaw_rad": deg_to_rad(sp_deg), "frame_idx": clip_frame_idx, "xy_axis": "", "xy_angle_rad": 0.0, "z_offset_px": 0.0}

	if is_xy:
		var angle_deg: float = manual_deg
		if mode == "spin":
			angle_deg = (dir_s * speed_deg_s * _anim_time) if auto_animate else manual_deg
		elif mode == "sweep":
			angle_deg = (manual_deg + dir_s * sin(_anim_time * omega) * sweep_deg) if auto_animate else manual_deg
		return {
			"yaw_rad": 0.0,
			"frame_idx": _compute_frame_idx_from_deg(angle_deg, sym, fc),
			"xy_axis": axis,
			"xy_angle_rad": _quantize_xy_angle_rad(angle_deg, sym, fc),
			"z_offset_px": 0.0,
		}

	var out_yaw: float = 0.0
	if mode == "spin":
		out_yaw = (dir_s * speed_rad * _anim_time) if auto_animate else manual_rad
	elif mode == "sweep":
		out_yaw = (manual_rad + dir_s * sin(_anim_time * omega) * sweep_rad) if auto_animate else manual_rad
	return {"yaw_rad": out_yaw, "frame_idx": clip_frame_idx, "xy_axis": "", "xy_angle_rad": 0.0, "z_offset_px": 0.0}


func _resolve_part_hierarchy_transforms() -> Dictionary:
	var by_id: Dictionary = {}
	for p in _parts:
		by_id[str(p["id"])] = p

	var resolved: Dictionary = {}
	var visiting: Dictionary = {}

	for p in _parts:
		_resolve_one_part(str(p["id"]), by_id, resolved, visiting)
	return resolved


func _resolve_one_part(
	part_id: String,
	by_id: Dictionary,
	resolved: Dictionary,
	visiting: Dictionary
) -> Dictionary:
	if resolved.has(part_id):
		return resolved[part_id]
	if not by_id.has(part_id):
		return {}

	var part: Dictionary = by_id[part_id]
	var eff_z_offset: int = int(part["z_offset"])
	var spf: int = maxi(1, int(part["slices_per_frame"]))

	if visiting.has(part_id):
		var fallback: Dictionary = {
			"part": part,
			"parent_id": "",
			"world_x": 0.0,
			"world_y": 0.0,
			"world_yaw": 0.0,
			"anchor_world_x": 0.0,
			"anchor_world_y": 0.0,
			"eff_z_offset": eff_z_offset,
			"dyn_z_delta": 0,
			"frame_idx": 0,
			"slices_per_frame": spf,
			"xy_axis": "",
			"xy_angle_rad": 0.0,
			"scale_ratio": 1.0,
			"local_yaw": 0.0,
		}
		resolved[part_id] = fallback
		return fallback

	visiting[part_id] = true
	var raw_pid: String = str(part["parent_id"])
	var eff_pid: String = raw_pid if (not raw_pid.is_empty() and raw_pid != part_id and by_id.has(raw_pid)) else ""

	var p_world_x: float = 0.0
	var p_world_y: float = 0.0
	var p_yaw: float = 0.0
	var p_frame_idx: int = 0
	var p_dyn_z: int = 0
	if not eff_pid.is_empty():
		var p_node: Dictionary = _resolve_one_part(eff_pid, by_id, resolved, visiting)
		if not p_node.is_empty():
			p_world_x = float(p_node["world_x"])
			p_world_y = float(p_node["world_y"])
			p_yaw = float(p_node["world_yaw"])
			p_frame_idx = int(p_node.get("frame_idx", 0))
			p_dyn_z = int(p_node.get("dyn_z_delta", 0))

	var att: Vector2 = part["attach_offset_xy"]
	var anc: Vector2 = part["local_anchor_xy"]
	var dz: float = 0.0
	if not eff_pid.is_empty() and _attach_deltas.has(part_id):
		var ad_frames: Dictionary = _attach_deltas[part_id]
		if ad_frames.has(p_frame_idx):
			var d_xyz: Vector3 = ad_frames[p_frame_idx]
			att += Vector2(d_xyz.x, d_xyz.y)
			dz = d_xyz.z

	var eval_res: Dictionary = _evaluate_part_motion(part)
	dz += float(eval_res.get("z_offset_px", 0.0))

	var act_yaw_rad: float = 0.0
	if _part_actuators.has(part_id):
		var act_entry: Dictionary = _part_actuators[part_id]
		var last_act: Dictionary = act_entry.get("last_res", {})
		if not last_act.is_empty():
			var adz: Vector3 = last_act.get("delta_xyz", Vector3.ZERO)
			att += Vector2(adz.x, adz.y)
			dz += adz.z
			act_yaw_rad = float(last_act.get("delta_yaw_rad", 0.0))

	var dz_div: float = _canonical_dz if _canonical_dz > 0.0 else maxf(1e-4, _resolve_world_dz_per_slice())
	var dyn_z: int = p_dyn_z + roundi(dz / maxf(1e-4, dz_div))
	eff_z_offset += dyn_z

	var cos_p: float = cos(p_yaw)
	var sin_p: float = sin(p_yaw)

	var world_x: float = p_world_x + att.x * cos_p - att.y * sin_p
	var world_y: float = p_world_y + att.x * sin_p + att.y * cos_p
	var anchor_world_x: float = p_world_x + anc.x * cos_p - anc.y * sin_p
	var anchor_world_y: float = p_world_y + anc.x * sin_p + anc.y * cos_p

	var ft_lag_yaw: float = float(_part_follow_through_yaws.get(part_id, 0.0))
	var local_yaw: float = deg_to_rad(float(part["base_yaw_deg"])) + float(eval_res["yaw_rad"]) + act_yaw_rad + ft_lag_yaw
	var world_yaw: float = p_yaw + local_yaw

	# Per-instance horizontal recoil along negative aim vector before child/socket inheritance
	var rec: Dictionary = _evaluate_part_recoil(part_id)
	var rec_off: float = float(rec["offset_px"])
	if rec_off != 0.0:
		var rec_ang: float = world_yaw + float(rec["aim_yaw_rad"])
		world_x += sin(rec_ang) * rec_off
		world_y -= cos(rec_ang) * rec_off

	visiting.erase(part_id)
	var node: Dictionary = {
		"part": part,
		"parent_id": eff_pid,
		"world_x": world_x,
		"world_y": world_y,
		"world_yaw": world_yaw,
		"anchor_world_x": anchor_world_x,
		"anchor_world_y": anchor_world_y,
		"eff_z_offset": eff_z_offset,
		"dyn_z_delta": dyn_z,
		"frame_idx": int(eval_res["frame_idx"]),
		"slices_per_frame": spf,
		"xy_axis": str(eval_res["xy_axis"]),
		"xy_angle_rad": float(eval_res["xy_angle_rad"]),
		"scale_ratio": 1.0,
		"local_yaw": local_yaw,
	}
	resolved[part_id] = node
	return node


static func _is_ancestor(anc_id: String, desc_id: String, resolved_by_id: Dictionary) -> bool:
	var seen: Dictionary = {}
	var cur: Dictionary = resolved_by_id.get(desc_id, {})
	while not cur.is_empty():
		var pid: String = str(cur.get("parent_id", ""))
		if pid.is_empty() or seen.has(pid):
			break
		if pid == anc_id:
			return true
		seen[pid] = true
		cur = resolved_by_id.get(pid, {})
	return false


func _sort_entries_ancestor_aware(entries: Array[Dictionary], resolved_by_id: Dictionary, invert_z: bool = false) -> Array[Dictionary]:
	var n: int = entries.size()
	if n <= 1:
		return entries.duplicate()

	var adj: Array[Array] = []
	var in_deg: PackedInt32Array = PackedInt32Array()
	adj.resize(n)
	in_deg.resize(n)
	for i in range(n):
		adj[i] = []
		in_deg[i] = 0

	for i in range(n):
		for j in range(i + 1, n):
			var ei: Dictionary = entries[i]
			var ej: Dictionary = entries[j]
			var zi0: int = int(ei["eff_z_offset"])
			var zi1: int = zi0 + int(ei["slices_per_frame"])
			var zj0: int = int(ej["eff_z_offset"])
			var zj1: int = zj0 + int(ej["slices_per_frame"])
			# Z-Disjoint Dominance: upright draws lower Z first; inverted mirror_z draws higher Z first (hull on top)
			if zi1 <= zj0:
				if invert_z:
					adj[j].append(i)
					in_deg[i] += 1
				else:
					adj[i].append(j)
					in_deg[j] += 1
				continue
			if zj1 <= zi0:
				if invert_z:
					adj[i].append(j)
					in_deg[j] += 1
				else:
					adj[j].append(i)
					in_deg[i] += 1
				continue
			var id_i: String = str(ei["part"]["id"])
			var id_j: String = str(ej["part"]["id"])
			if _is_ancestor(id_i, id_j, resolved_by_id):
				var child_above: bool = (zj0 > zi0 and (zj1 > zi1 or zj0 * 2 >= zi0 + zi1))
				var i_before_j: bool = ((not child_above) if zj0 != zi0 else (float(ej["sort_y"]) >= float(ej["anchor_sort_y"]) - EPS)) if invert_z else (child_above or float(ej["sort_y"]) >= float(ej["anchor_sort_y"]) - EPS)
				if i_before_j:
					adj[i].append(j)
					in_deg[j] += 1
				else:
					adj[j].append(i)
					in_deg[i] += 1
			elif _is_ancestor(id_j, id_i, resolved_by_id):
				var child_above_i: bool = (zi0 > zj0 and (zi1 > zj1 or zi0 * 2 >= zj0 + zj1))
				var j_before_i: bool = ((not child_above_i) if zi0 != zj0 else (float(ei["sort_y"]) >= float(ei["anchor_sort_y"]) - EPS)) if invert_z else (child_above_i or float(ei["sort_y"]) >= float(ei["anchor_sort_y"]) - EPS)
				if j_before_i:
					adj[j].append(i)
					in_deg[i] += 1
				else:
					adj[i].append(j)
					in_deg[j] += 1

	var placed: PackedByteArray = PackedByteArray()
	placed.resize(n)
	placed.fill(0)
	var ordered: Array[Dictionary] = []

	for _step in range(n):
		var best: int = -1
		for i in range(n):
			if placed[i] != 0 or in_deg[i] > 0:
				continue
			if best == -1:
				best = i
			else:
				var a: Dictionary = entries[i]
				var b: Dictionary = entries[best]
				var ay: float = float(a["sort_y"])
				var by: float = float(b["sort_y"])
				var az: int = int(a["eff_z_offset"])
				var bz: int = int(b["eff_z_offset"])
				var z_win: bool = (az > bz) if invert_z else (az < bz)
				if ay < by - EPS or (absf(ay - by) <= EPS and (z_win or (az == bz and i < best))):
					best = i

		if best == -1:
			for i in range(n):
				if placed[i] == 0 and (best == -1 or float(entries[i]["sort_y"]) < float(entries[best]["sort_y"])):
					best = i

		placed[best] = 1
		ordered.append(entries[best])
		for nxt in adj[best]:
			in_deg[int(nxt)] -= 1

	return ordered


func _acquire_slice_rid(idx: int, parent_rid: RID) -> RID:
	while _slice_rids.size() <= idx:
		var r: RID = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(r, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
		_slice_rids.append(r)
	var rid: RID = _slice_rids[idx]
	RenderingServer.canvas_item_set_parent(rid, parent_rid)
	RenderingServer.canvas_item_set_visible(rid, true)
	RenderingServer.canvas_item_set_draw_index(rid, idx)
	RenderingServer.canvas_item_clear(rid)
	return rid


func _acquire_shadow_rid(idx: int, parent_rid: RID) -> RID:
	while _shadow_rids.size() <= idx:
		var r: RID = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(r, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
		_shadow_rids.append(r)
	var rid: RID = _shadow_rids[idx]
	RenderingServer.canvas_item_set_parent(rid, parent_rid)
	RenderingServer.canvas_item_set_visible(rid, true)
	RenderingServer.canvas_item_set_draw_index(rid, idx)
	RenderingServer.canvas_item_clear(rid)
	return rid


func _acquire_reflection_rid(idx: int, parent_rid: RID) -> RID:
	while _reflection_rids.size() <= idx:
		var r: RID = RenderingServer.canvas_item_create()
		RenderingServer.canvas_item_set_default_texture_filter(r, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
		_reflection_rids.append(r)
	var rid: RID = _reflection_rids[idx]
	RenderingServer.canvas_item_set_parent(rid, parent_rid)
	RenderingServer.canvas_item_set_visible(rid, true)
	RenderingServer.canvas_item_set_draw_index(rid, idx)
	RenderingServer.canvas_item_clear(rid)
	return rid


func _hide_unused_reflection_rids(used_reflections: int) -> void:
	for i in range(used_reflections, _reflection_rids.size()):
		if _reflection_rids[i].is_valid():
			RenderingServer.canvas_item_set_visible(_reflection_rids[i], false)


func _hide_unused_rids(used_slices: int, used_shadows: int, used_reflections: int = 0) -> void:
	for i in range(used_slices, _slice_rids.size()):
		if _slice_rids[i].is_valid():
			RenderingServer.canvas_item_set_visible(_slice_rids[i], false)
	for i in range(used_shadows, _shadow_rids.size()):
		if _shadow_rids[i].is_valid():
			RenderingServer.canvas_item_set_visible(_shadow_rids[i], false)
	_hide_unused_reflection_rids(used_reflections)


static func _make_slice_xform(draw_x: float, draw_y: float, sc: float, squash_y: float, angle: float, sr: float) -> Transform2D:
	var c: float = cos(angle) * sr * sc
	var s: float = sin(angle) * sr * sc
	var x_axis := Vector2(c, s * squash_y)
	var y_axis := Vector2(-sin(angle) * sr * sc, cos(angle) * sr * sc * squash_y)
	return Transform2D(x_axis, y_axis, Vector2(draw_x * sc, draw_y * sc))


func _ensure_outline_pipeline(buf_w: int, buf_h: int, buf_cx: int, buf_cy: int) -> void:
	if _outline_viewport == null:
		_outline_viewport = SubViewport.new()
		_outline_viewport.name = "_OutlineViewport"
		_outline_viewport.transparent_bg = true
		_outline_viewport.snap_2d_transforms_to_pixel = true
		_outline_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		_outline_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		add_child(_outline_viewport, false, Node.INTERNAL_MODE_FRONT)

		_outline_vp_root = Node2D.new()
		_outline_vp_root.name = "_OutlineVPRoot"
		_outline_viewport.add_child(_outline_vp_root)

		_outline_material = ShaderMaterial.new()
		if _shader != null:
			_outline_material.shader = _shader
		_outline_material.set_shader_parameter("normal_tex", _empty_tex)
		_outline_material.set_shader_parameter("emissive_tex", _empty_tex)
		_outline_material.set_shader_parameter("team_tex", _empty_tex)
		_outline_material.set_shader_parameter("use_normal_sun", false)
		_outline_material.set_shader_parameter("use_team_color", false)
		_outline_material.set_shader_parameter("use_emissive", false)
		_outline_material.set_shader_parameter("palette_lock_enabled", false)
		_outline_material.set_shader_parameter("cell_uv_bounds", Vector4(0.0, 0.0, 1.0, 1.0))
		_outline_material.set_shader_parameter("shading_bands", 0)
		_outline_material.set_shader_parameter("hue_shift_strength", 0.0)
		_outline_material.set_shader_parameter("decode_xray_alpha_tag", true)

		_outline_sprite = Sprite2D.new()
		_outline_sprite.name = "_OutlineSprite"
		_outline_sprite.centered = false
		_outline_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		_outline_sprite.material = _outline_material
		_outline_sprite.texture = _outline_viewport.get_texture()
		add_child(_outline_sprite, false, Node.INTERNAL_MODE_FRONT)

	_outline_viewport.size = Vector2i(maxi(16, buf_w), maxi(16, buf_h))
	_outline_vp_root.position = Vector2(float(buf_cx), float(buf_cy))
	_outline_sprite.visible = true
	_outline_sprite.offset = -Vector2(float(buf_cx), float(buf_cy))
	_outline_sprite.scale = Vector2(pixel_scale, pixel_scale)
	_outline_material.set_shader_parameter("outline_mode", outline_mode)
	_outline_material.set_shader_parameter("outline_color", outline_color)


static func _resolve_slice_rects(p: Dictionary, atlas: Dictionary, atlas_idx: int) -> Array[Rect2]:
	var lut: PackedInt32Array = atlas.get("z_remap_lut", PackedInt32Array())
	var phys_idx: int = lut[atlas_idx] if (atlas_idx >= 0 and atlas_idx < lut.size()) else atlas_idx
	var cols: int = int(atlas["cols"])
	var col: int = phys_idx % cols
	var row: int = phys_idx / cols
	var cell_x: int = int(atlas["origin_x"]) + col * int(atlas["stride_x"])
	var cell_y: int = int(atlas["origin_y"]) + row * int(atlas["stride_y"])
	var sw: int = int(p["slice_w"])
	var sh: int = int(p["slice_h"])
	var piv: Vector2 = p["pivot_xy"]
	var tight_rects: Array = atlas.get("tight_rects", [])
	if phys_idx >= 0 and phys_idx < tight_rects.size():
		var tr: Vector4i = tight_rects[phys_idx]
		if tr.z <= 0 or tr.w <= 0:
			return []
		return [
			Rect2(float(cell_x + tr.x), float(cell_y + tr.y), float(tr.z), float(tr.w)),
			Rect2(-piv + Vector2(float(tr.x), float(tr.y)), Vector2(float(tr.z), float(tr.w))),
		]
	return [
		Rect2(float(cell_x), float(cell_y), float(sw), float(sh)),
		Rect2(-piv, Vector2(float(sw), float(sh))),
	]


func _compute_kinetic_layer(z: int, min_z: int, dyn_max_z: int, wave_amp: float) -> Vector2:
	var off := Vector2.ZERO
	if slice_shear_xy.length_squared() > 1e-8:
		var z_shear: float = maxf(0.0, float(z)) / maxf(1.0, float(dyn_max_z))
		off += slice_shear_xy * z_shear
	if wave_amp > 0.001:
		var z_norm: float = clampf(float(z - min_z) / maxf(1.0, float(dyn_max_z - min_z)), 0.0, 1.0)
		var ph: float = _wave_time * phase_lag_freq * TAU - z_norm * 2.4
		off += Vector2(sin(ph) * wave_amp * z_norm, cos(ph * 0.7) * wave_amp * 0.35 * z_norm)
	if _ripple_active:
		var u_r: float = clampf(_ripple_elapsed / maxf(0.01, _ripple_duration), 0.0, 1.0)
		var env_r: float = (1.0 - u_r) * (1.0 - u_r)
		var z_norm_r: float = clampf(float(z - min_z) / maxf(1.0, float(dyn_max_z - min_z)), 0.0, 1.0)
		var trv: float = sin((_ripple_elapsed * _ripple_freq) - z_norm_r * PI * 2.0)
		off += _ripple_dir * (_ripple_amp * env_r * trv)
	return off


func _compute_scatter_slice(z: int, part_idx: int, z0_phys: float) -> Vector4:
	var h: int = ((_scatter_seed * 73856093) ^ (z * 19349663) ^ (part_idx * 83492791)) & 0x7FFFFFFF
	var ang: float = (float(h & 1023) / 1024.0) * TAU
	var spd: float = _scatter_impulse * (0.45 + 0.55 * (float((h >> 10) & 255) / 255.0))
	var vz0: float = _scatter_impulse * (0.65 + 0.65 * (float((h >> 18) & 255) / 255.0))
	var vrot: float = ((float((h >> 26) & 31) / 15.5) - 1.0) * 6.0
	var g: float = maxf(1.0, _scatter_gravity)
	var t_hit: float = (vz0 + sqrt(maxf(0.0, vz0 * vz0 + 2.0 * g * maxf(0.0, z0_phys)))) / g
	var t_eff: float = minf(_scatter_time, t_hit)
	var dz_cur: float = maxf(0.0, z0_phys + vz0 * t_eff - 0.5 * g * t_eff * t_eff)
	return Vector4(cos(ang) * spd * t_eff, sin(ang) * spd * t_eff, dz_cur, vrot * t_eff)


func _compute_build_slice(z: int, min_z: int, dyn_max_z: int) -> Vector3:
	# Returns Vector3(visible_flag, extra_dz_px, rot_rad)
	var span: float = maxf(1.0, float(dyn_max_z - min_z))
	var z_norm: float = clampf(float(z - min_z) / span, 0.0, 1.0)
	var u: float = clampf(_build_elapsed / maxf(0.05, _build_duration), 0.0, 1.0)
	var l: float = (u - z_norm * 0.75) / 0.25
	if l <= 0.0:
		return Vector3(0.0, 0.0, 0.0)
	var e: float = 0.0 if l >= 1.0 else pow(1.0 - l, 3.0)
	var sign_z: float = 1.0 if ((z & 1) != 0) else -1.0
	return Vector3(1.0, e * _build_drop_px, e * _build_twist_rad * sign_z)


func _compute_pose_sig() -> int:
	var h: int = 1469598103934665603
	var state: Array = [
		render_mode, z_stride, yaw_deg, pitch_deg, pixel_scale, z_scale,
		restack_spacing, slice_spread, z_cutaway, z_clip, shadow_mode, shadow_color,
		sun_az_deg, sun_elev_deg, dynamic_sun, use_team_color, team_color,
		turret_angle_deg, outline_mode, outline_color, yaw_snap_steps,
		slice_shear_xy, squash_stretch, phase_lag_wave, phase_lag_amp, phase_lag_freq,
		deform_shear_xy, deform_twist_z, deform_squash_z,
		deform_wave_amp_xy, deform_wave_freq, deform_wave_phase, deform_wave_anchor_z,
		curved_soft_ink, curved_soft_ink_strength, form_preserving_emissive,
		current_clip, shading_bands, hue_shift_strength, palette_lock_override,
		self_shadow_strength, _anim_time, _clip_time, _wave_time,
		_ripple_active, _ripple_elapsed, _scatter_active, _scatter_time,
		_build_active, _build_elapsed, ghost_opacity,
		pusher_cutout_enabled, pusher_local_px, pusher_body_half_xy, pusher_body_up,
		emissive_blink_period, emissive_blink_duty, emissive_blink_phase, _blink_time,
		palette_row_enabled, palette_row_index, _palette_row_count,
		terrain_occlude_z_vox, terrain_occlusion_alpha,
		_terrain_binding_enabled, _terrain_conforming_shadows,
		_terrain_z_min_vox, _terrain_z_max_vox, _terrain_water_level_z, _terrain_pixel_scale,
		roundi(_unit_world_pos.z),
		water_reflection_enabled, (water_reflection_alpha > 0.001), water_level_z, water_reflection_ripple_px, water_hull_occlude_strength,
		(_water_time_sec if (water_reflection_enabled and not _terrain_binding_enabled) else 0.0),
		_external_eff_scale, _external_outline_parent_rid.get_id(),
		_external_shadow_parent_rid.get_id(), _external_reflection_parent_rid.get_id(),
		_batch_encode_id_alpha, _batch_unit_id_5b,
		altitude_vox, _pose_alt_vox, clip_z_offset, pixel_snap_motion, pixel_snap_step,
		_pose_xy_scale, _collapse_active, _collapse_elapsed,
		(_hit_flash_amount > 0.0001), ceili(_hit_flash_amount * 1000.0), _hit_flash_rgb,
		vpl_light_steps, _searchlight_count, _searchlight_origin_cone, _searchlight_target_range, _searchlight_col_int,
	]
	h = hash([h, state, _recoil_by_part, _part_visibility, _part_angles, _part_deform_scales, _part_follow_through_yaws, _part_actuator_states])
	return h


func _render_stack() -> void:
	_dirty = false
	if _parts.is_empty():
		return
	if not is_inside_tree():
		# Allow headless/off-tree callers (e.g. SceneTree._initialize tests) to keep uniforms & socket decals live
		if emissive_blink_period > 0.001:
			for p in _parts:
				var fm: ShaderMaterial = p.get("fast_material", null)
				if fm != null:
					fm.set_shader_parameter("emissive_blink_time", _blink_time)
		if not _socket_decals.is_empty():
			_sync_socket_decals(_resolve_part_hierarchy_transforms())
		return
	var pose_sig: int = _compute_pose_sig()
	if _has_pose_sig and pose_sig == _pose_sig_i64:
		return
	_pose_sig_i64 = pose_sig
	_has_pose_sig = true
	_ensure_render_scaffolding()

	var yaw_rad: float = _effective_yaw_rad()
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var squash_y: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)

	var sq_s: float = clampf(squash_stretch, 0.5, 1.8)
	var sq_xy_mul: float = (1.0 / sqrt(sq_s)) * _pose_xy_scale
	var wave_amp: float = _effective_wave_amp()
	var eff_alt_vox: float = 0.0 if _terrain_binding_enabled else maxf(0.0, altitude_vox + _pose_alt_vox)
	var lift_px: float = get_standalone_altitude_lift_px()

	var world_dz_per_slice: float = _resolve_world_dz_per_slice()
	var native_full_step: float = world_dz_per_slice * cos_p * sq_s
	var native_eff_step: float = native_full_step * restack_spacing * slice_spread

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	var raw_entries: Array[Dictionary] = []

	for p in _parts:
		var pid: String = str(p["id"])
		if not bool(_part_visibility.get(pid, true)) or p["color_tex"] == null:
			continue
		var node: Dictionary = resolved_by_id.get(pid, {})
		var wx: float = float(node.get("world_x", 0.0))
		var wy: float = float(node.get("world_y", 0.0))
		var w_yaw: float = float(node.get("world_yaw", 0.0))
		var ax: float = float(node.get("anchor_world_x", 0.0))
		var ay: float = float(node.get("anchor_world_y", 0.0))

		var rx: float = wx * cos_y - wy * sin_y
		var ry: float = wx * sin_y + wy * cos_y
		var anchor_sort_y: float = ax * sin_y + ay * cos_y

		raw_entries.append({
			"part": p,
			"world_x": wx,
			"world_y": wy,
			"rx": rx,
			"ry": ry,
			"sort_y": ry,
			"anchor_sort_y": anchor_sort_y,
			"world_yaw": w_yaw,
			"angle": _snap_angle_rad(yaw_rad + w_yaw),
			"eff_z_offset": int(node.get("eff_z_offset", p["z_offset"])),
			"frame_idx": int(node.get("frame_idx", 0)),
			"slices_per_frame": int(node.get("slices_per_frame", p["slices_per_frame"])),
			"scale_ratio": float(node.get("scale_ratio", 1.0)),
		})

	if raw_entries.is_empty():
		_has_active_shadow = false
		_has_active_reflection = false
		_hide_unused_rids(0, 0, 0)
		if _shadow_root_rid.is_valid():
			RenderingServer.canvas_item_set_visible(_shadow_root_rid, false)
		if _shadow_group != null:
			_shadow_group.visible = false
		if _reflection_root_rid.is_valid():
			RenderingServer.canvas_item_set_visible(_reflection_root_rid, false)
		if _reflection_group != null:
			_reflection_group.visible = false
		return

	var part_cache: Array[Dictionary] = _sort_entries_ancestor_aware(raw_entries, resolved_by_id)
	var static_zb: Vector2i = _compute_static_z_bounds(_parts)
	var min_z: int = static_zb.x
	var dyn_max_z: int = static_zb.y
	var by_id_zb: Dictionary = {}
	for p_zb in _parts:
		by_id_zb[str(p_zb["id"])] = p_zb
	for entry in part_cache:
		var ep: Dictionary = entry["part"]
		if _part_piston_stroke_pad(str(ep["id"]), by_id_zb) > 0:
			continue
		var ez: int = int(entry["eff_z_offset"])
		var spf_e: int = int(entry["slices_per_frame"])
		min_z = mini(min_z, ez)
		dyn_max_z = maxi(dyn_max_z, ez + spf_e)

	var draw_max_z: int = dyn_max_z if z_cutaway < 0 else mini(dyn_max_z, z_cutaway)
	if z_clip < 0.9999:
		var clipped_z: int = min_z + int(round(float(maxi(0, draw_max_z - min_z)) * clampf(z_clip, 0.0, 1.0)))
		draw_max_z = mini(draw_max_z, clipped_z)
	if z_clip <= 0.0:
		draw_max_z = min_z
	else:
		draw_max_z = maxi(min_z + 1, draw_max_z)

	var use_fast_quad: bool = (
		render_mode == RenderMode.SINGLE_QUAD_FAST
		and _fast_shader != null
		and _fast_ready
		and not _scatter_active
		and not _build_active
	)

	# 1. Ground Shadow Pass (Projected via CanvasGroup or Shared Batch ShadowGroup, Oval, or Off)
	var used_shadows: int = 0
	var restack_mul: float = restack_spacing * slice_spread * sq_s
	var z_phys_step: float = world_dz_per_slice * restack_mul
	var dsz_up: float = maxf(1.0, deform_squash_z)
	var clip_hides_all: bool = (clip_z_offset > 0.0001 and clip_z_offset >= float(draw_max_z) * z_phys_step * dsz_up)
	var per_pixel_sh_clip: bool = use_fast_quad and shadow_mode == 0 and _terrain_binding_enabled and _terrain_conforming_shadows
	_has_active_shadow = (shadow_mode != 2 and shadow_color.a > 0.001 and not clip_hides_all and (per_pixel_sh_clip or terrain_occlude_z_vox <= 0.5))
	var throw_v: Dictionary = compute_shadow_throw_vector()
	var k_x: float = float(throw_v["kX"])
	var k_y: float = float(throw_v["kY"])
	var sh_rgb_v := Vector3(shadow_color.r, shadow_color.g, shadow_color.b)
	var kin_pad_x: float = absf(slice_shear_xy.x) + wave_amp + (_ripple_amp if _ripple_active else 0.0) + absf(deform_shear_xy.x) + absf(deform_wave_amp_xy.x)
	var kin_pad_y: float = absf(slice_shear_xy.y) + wave_amp * 0.4 + (_ripple_amp if _ripple_active else 0.0) + absf(deform_shear_xy.y) + absf(deform_wave_amp_xy.y)

	if _shadow_group != null or _external_shadow_parent_rid.is_valid():
		var batched_sh: bool = _external_shadow_parent_rid.is_valid()
		var sh_parent: RID = _shadow_root_rid if batched_sh else _shadow_group.get_canvas_item()
		if batched_sh:
			if _shadow_group != null:
				_shadow_group.visible = false
			if _shadow_root_rid.is_valid():
				RenderingServer.canvas_item_set_parent(_shadow_root_rid, _external_shadow_parent_rid)
				RenderingServer.canvas_item_set_visible(_shadow_root_rid, _has_active_shadow)

		if not _has_active_shadow:
			if not batched_sh and _shadow_group != null:
				_shadow_group.visible = false
			if _oval_shadow_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
		elif shadow_mode == 1:
			if not batched_sh and _shadow_group != null:
				_shadow_group.visible = true
				_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_color.a)
			if not _oval_shadow_rid.is_valid():
				_oval_shadow_rid = RenderingServer.canvas_item_create()
			RenderingServer.canvas_item_set_parent(_oval_shadow_rid, sh_parent)
			RenderingServer.canvas_item_set_visible(_oval_shadow_rid, true)
			RenderingServer.canvas_item_clear(_oval_shadow_rid)

			var rad_x: float = float(_working_size.x) * 0.46 * pixel_scale * sq_xy_mul
			var rad_y: float = float(_working_size.y) * 0.46 * pixel_scale * sq_xy_mul
			var pts := PackedVector2Array()
			var segs: int = 28
			for si in range(segs):
				var th: float = (float(si) / float(segs)) * TAU
				var lx_p: float = cos(th) * rad_x
				var ly_p: float = sin(th) * rad_y
				var rx_p: float = lx_p * cos_y - ly_p * sin_y
				var ry_p: float = (lx_p * sin_y + ly_p * cos_y) * squash_y
				pts.append(Vector2(rx_p, ry_p + 2.0 * pixel_scale * 0.5))
			var solid_sh := Color(shadow_color.r, shadow_color.g, shadow_color.b, 1.0)
			RenderingServer.canvas_item_add_polygon(_oval_shadow_rid, pts, PackedColorArray([solid_sh]))
		elif use_fast_quad:
			if not batched_sh and _shadow_group != null:
				_shadow_group.visible = true
				_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_color.a)
			if _oval_shadow_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
			for entry in part_cache:
				var p: Dictionary = entry["part"]
				var fast_sh_mat: ShaderMaterial = p.get("fast_shadow_material", null)
				if fast_sh_mat == null:
					continue
				var eff_z_off: int = int(entry["eff_z_offset"])
				var spf: int = int(entry["slices_per_frame"])
				var z0_e: int = maxi(min_z, eff_z_off)
				var z1_e: int = mini(draw_max_z, eff_z_off + spf)
				if z1_e <= z0_e:
					continue
				var sr_eff: float = float(entry["scale_ratio"]) * sq_xy_mul
				var sh_pad_x: float = 0.0
				var sh_pad_y_up: float = 0.0
				var sh_pad_y_down: float = 0.0
				if _terrain_binding_enabled and _terrain_conforming_shadows:
					var safe_uws: float = maxf(0.05, _resolve_unit_world_scale())
					var max_z_abs_p: float = maxf(absf(float(z0_e)), float(maxi(0, z1_e - 1))) * dsz_up
					var max_z_phys_p: float = max_z_abs_p * world_dz_per_slice * restack_mul
					var max_drop: float = clampf(_unit_world_pos.z - _terrain_z_min_vox + 1.0, 0.0, 256.0)
					var max_rise: float = minf(maxf(0.0, _terrain_z_max_vox - _unit_world_pos.z + 1.0), max_z_phys_p * safe_uws + 1.5)
					var k_len: float = sqrt(k_x * k_x + k_y * k_y)
					sh_pad_x = (max_drop * k_len) / safe_uws
					sh_pad_y_up = maxf(max_rise * cos_p, max_drop * maxf(0.0, k_len * squash_y - cos_p)) / safe_uws
					sh_pad_y_down = (max_drop * (k_len * squash_y + cos_p)) / safe_uws
				elif eff_alt_vox > 0.001:
					var k_len_alt: float = sqrt(k_x * k_x + k_y * k_y)
					var alt_sh_pad: float = eff_alt_vox * k_len_alt
					sh_pad_x += alt_sh_pad
					sh_pad_y_up += alt_sh_pad * squash_y
					sh_pad_y_down += alt_sh_pad * squash_y
				var bounds: Dictionary = compute_quad_bounds_for_part(
					int(p["slice_w"]),
					int(p["slice_h"]),
					p["pivot_xy"],
					Vector2(float(entry["world_x"]), float(entry["world_y"])),
					sr_eff,
					squash_y,
					z0_e,
					z1_e,
					native_eff_step,
					world_dz_per_slice,
					restack_mul,
					k_x,
					k_y,
					kin_pad_x,
					kin_pad_y,
					2.0,
					sh_pad_x,
					sh_pad_y_up,
					sh_pad_y_down,
					deform_squash_z,
					0.0,
					0.0,
					clip_z_offset
				)
				var sh_rect: Rect2 = bounds["shadow_rect"]
				_sync_fast_part_uniforms(
					fast_sh_mat, entry, yaw_rad, squash_y, sr_eff,
					native_eff_step, z_phys_step, min_z, draw_max_z, dyn_max_z,
					wave_amp, k_x, k_y, sh_rgb_v, true, false, resolved_by_id
				)
				var s_rid: RID = _acquire_shadow_rid(used_shadows, sh_parent)
				used_shadows += 1
				RenderingServer.canvas_item_set_material(s_rid, fast_sh_mat.get_rid())
				RenderingServer.canvas_item_set_transform(s_rid, Transform2D(0.0, Vector2(pixel_scale, pixel_scale), 0.0, Vector2.ZERO))
				RenderingServer.canvas_item_add_texture_rect(s_rid, sh_rect, (p["color_tex"] as Texture2D).get_rid())
		else:
			if not batched_sh and _shadow_group != null:
				_shadow_group.visible = true
				_shadow_group.self_modulate = Color(1.0, 1.0, 1.0, shadow_color.a)
			if _oval_shadow_rid.is_valid():
				RenderingServer.canvas_item_set_visible(_oval_shadow_rid, false)
			_shadow_material.set_shader_parameter("shadow_rgb", sh_rgb_v)

			var eff_clip_z_sh: float = clip_z_offset if clip_z_offset > 0.0001 else 0.0
			for z in range(min_z, draw_max_z):
				var z0_phys_sh: float = float(z) * z_phys_step
				if eff_clip_z_sh > 0.0 and z0_phys_sh < eff_clip_z_sh:
					continue
				var z_phys_base: float = z0_phys_sh - eff_clip_z_sh
				var b_extra_z: float = 0.0
				var b_rot: float = 0.0
				if _build_active:
					var bv: Vector3 = _compute_build_slice(z, min_z, dyn_max_z)
					if bv.x < 0.5:
						continue
					b_extra_z = bv.y
					b_rot = bv.z
				var kin_off: Vector2 = _compute_kinetic_layer(z, min_z, dyn_max_z, wave_amp)
				for entry_idx in range(part_cache.size()):
					var entry: Dictionary = part_cache[entry_idx]
					var p: Dictionary = entry["part"]
					var local_z: int = z - int(entry["eff_z_offset"])
					var spf: int = int(entry["slices_per_frame"])
					if local_z < 0 or local_z >= spf:
						continue
					var atlas_idx: int = int(entry["frame_idx"]) * spf + local_z
					var rects: Array[Rect2] = _resolve_slice_rects(p, p["atlas"], atlas_idx)
					if rects.is_empty():
						continue
					var src_rect: Rect2 = rects[0]
					var dst_rect: Rect2 = rects[1]

					var z_phys: float = z_phys_base + b_extra_z
					var sc_dx: float = 0.0
					var sc_dy: float = 0.0
					var sc_drot: float = b_rot
					if _scatter_active:
						var sc_v: Vector4 = _compute_scatter_slice(z, entry_idx, z_phys_base)
						sc_dx = sc_v.x
						sc_dy = sc_v.y
						z_phys = sc_v.z
						sc_drot = sc_v.w

					var sh_wx: float = float(entry["world_x"]) + z_phys * k_x
					var sh_wy: float = float(entry["world_y"]) + z_phys * k_y
					var sh_rx: float = sh_wx * cos_y - sh_wy * sin_y + kin_off.x + sc_dx
					var sh_ry: float = sh_wx * sin_y + sh_wy * cos_y + kin_off.y / maxf(0.1, squash_y) + sc_dy

					var s_rid: RID = _acquire_shadow_rid(used_shadows, sh_parent)
					used_shadows += 1
					RenderingServer.canvas_item_set_material(s_rid, _shadow_material.get_rid())
					RenderingServer.canvas_item_set_transform(
						s_rid,
						_make_slice_xform(
							roundf(sh_rx),
							roundf(sh_ry * squash_y),
							pixel_scale,
							squash_y,
							float(entry["angle"]) + sc_drot,
							float(entry["scale_ratio"]) * sq_xy_mul
						)
					)
					RenderingServer.canvas_item_add_texture_rect_region(
						s_rid,
						dst_rect,
						(p["color_tex"] as Texture2D).get_rid(),
						src_rect
					)

	# 2. Configure shared batch target, post-stack SubViewport outline pass, or direct RenderingServer stack
	var draw_scale: float = pixel_scale
	var stack_parent: RID = get_canvas_item()
	if _external_outline_parent_rid.is_valid():
		if _outline_sprite != null:
			_outline_sprite.visible = false
		stack_parent = _external_outline_parent_rid
		draw_scale = pixel_scale / maxf(0.05, _external_eff_scale)
	elif outline_mode > 0:
		var max_r: float = Vector2(float(_working_size.x), float(_working_size.y)).length() * 0.5
		for entry in part_cache:
			var p: Dictionary = entry["part"]
			var piv: Vector2 = p["pivot_xy"]
			var sw_f: float = float(p["slice_w"])
			var sh_f: float = float(p["slice_h"])
			var corner_r: float = Vector2(maxf(piv.x, sw_f - piv.x), maxf(piv.y, sh_f - piv.y)).length() * float(entry["scale_ratio"])
			var total_r: float = Vector2(float(entry["world_x"]), float(entry["world_y"])).length() + corner_r
			max_r = maxf(max_r, total_r)
		var out_kin_pad_x: float = kin_pad_x + ((_scatter_impulse * 1.5) if _scatter_active else 0.0)
		var out_kin_pad_y: float = kin_pad_y + ((_scatter_impulse * 1.5) if _scatter_active else 0.0)
		var xy_pad_mul: float = maxf(1.0, sq_xy_mul)
		var margin: int = 6
		var half_w: int = int(ceilf(max_r * xy_pad_mul + out_kin_pad_x)) + margin
		var down_h: int = int(ceilf(max_r * xy_pad_mul * squash_y + maxf(0.0, float(-min_z)) * native_eff_step * dsz_up + out_kin_pad_y)) + margin
		var stack_span: float = maxf(0.0, float(draw_max_z - 1) * native_eff_step) * maxf(1.0, sq_s) * dsz_up + ((_scatter_impulse * 1.5) if _scatter_active else 0.0)
		var up_h: int = int(ceilf(max_r * xy_pad_mul * squash_y + stack_span + out_kin_pad_y)) + margin
		_ensure_outline_pipeline(half_w * 2, up_h + down_h, half_w, up_h)
		if _outline_sprite != null:
			_outline_sprite.position = Vector2(0.0, -lift_px)
		draw_scale = 1.0
		stack_parent = _outline_vp_root.get_canvas_item()
	elif _outline_sprite != null:
		_outline_sprite.visible = false
		_outline_sprite.position = Vector2.ZERO

	RenderingServer.canvas_item_set_parent(_stack_root_rid, stack_parent)
	if not _external_outline_parent_rid.is_valid():
		if outline_mode > 0:
			RenderingServer.canvas_item_set_transform(_stack_root_rid, Transform2D.IDENTITY)
		else:
			RenderingServer.canvas_item_set_transform(_stack_root_rid, Transform2D(0.0, Vector2(0.0, -lift_px)))

	# 3. Sub-slice fill prevents Venetian-blind gaps at low pitch; detaches smoothly during slice_spread
	var spread_detach: float = clampf((slice_spread - 1.0) / 0.22, 0.0, 1.0)
	var sub_fill_span: float = native_full_step * minf(1.0, restack_spacing) * (1.0 - spread_detach)
	var max_sub_draws: int = 8 if (sq_s > 1.0 or z_scale > 1.25) else 4
	var sub_draws: int = 1 if _scatter_active else (clampi(int(ceilf(sub_fill_span / 0.85)), 1, max_sub_draws) if sub_fill_span > 0.001 else 1)

	var used_slices: int = 0
	if use_fast_quad:
		for entry in part_cache:
			var p: Dictionary = entry["part"]
			var fast_mat: ShaderMaterial = p.get("fast_material", null)
			if fast_mat == null:
				continue
			var eff_z_off: int = int(entry["eff_z_offset"])
			var spf: int = int(entry["slices_per_frame"])
			var z0_e: int = maxi(min_z, eff_z_off)
			var z1_e: int = mini(draw_max_z, eff_z_off + spf)
			if z1_e <= z0_e:
				continue
			var sr_eff: float = float(entry["scale_ratio"]) * sq_xy_mul
			var bounds: Dictionary = compute_quad_bounds_for_part(
				int(p["slice_w"]),
				int(p["slice_h"]),
				p["pivot_xy"],
				Vector2(float(entry["world_x"]), float(entry["world_y"])),
				sr_eff,
				squash_y,
				z0_e,
				z1_e,
				native_eff_step,
				world_dz_per_slice,
				restack_mul,
				k_x,
				k_y,
				kin_pad_x,
				kin_pad_y,
				2.0,
				0.0,
				0.0,
				0.0,
				deform_squash_z,
				0.0,
				0.0,
				clip_z_offset
			)
			var main_rect: Rect2 = bounds["main_rect"]
			_sync_fast_part_uniforms(
				fast_mat, entry, yaw_rad, squash_y, sr_eff,
				native_eff_step, z_phys_step, min_z, draw_max_z, dyn_max_z,
				wave_amp, k_x, k_y, sh_rgb_v, false, false, resolved_by_id
			)
			var rid: RID = _acquire_slice_rid(used_slices, _stack_root_rid)
			used_slices += 1
			RenderingServer.canvas_item_set_material(rid, fast_mat.get_rid())
			RenderingServer.canvas_item_set_modulate(rid, Color.WHITE)
			RenderingServer.canvas_item_set_transform(rid, Transform2D(0.0, Vector2(draw_scale, draw_scale), 0.0, Vector2.ZERO))
			RenderingServer.canvas_item_add_texture_rect(rid, main_rect, (p["color_tex"] as Texture2D).get_rid())
	else:
		var eff_clip_z_m: float = clip_z_offset if clip_z_offset > 0.0001 else 0.0
		var clip_shift_px_m: float = eff_clip_z_m * (native_eff_step / maxf(1e-4, z_phys_step))
		var occ_slice_alpha: float = clampf(terrain_occlusion_alpha, 0.0, 1.0)
		for z in range(min_z, draw_max_z):
			var z0_phys: float = float(z) * z_phys_step
			if eff_clip_z_m > 0.0 and z0_phys < eff_clip_z_m:
				continue
			var z_y_base: float = float(z) * native_eff_step - clip_shift_px_m
			var z_phys_eff: float = z0_phys - eff_clip_z_m
			var slice_occluded: bool = (terrain_occlude_z_vox > 0.001 and z_phys_eff < terrain_occlude_z_vox)
			if slice_occluded and terrain_occlusion_alpha <= 0.01:
				continue
			var b_extra_y: float = 0.0
			var b_rot_m: float = 0.0
			if _build_active:
				var bvm: Vector3 = _compute_build_slice(z, min_z, dyn_max_z)
				if bvm.x < 0.5:
					continue
				b_extra_y = bvm.y * cos_p
				b_rot_m = bvm.z
			var kin_off: Vector2 = _compute_kinetic_layer(z, min_z, dyn_max_z, wave_amp)
			for entry_idx in range(part_cache.size()):
				var entry: Dictionary = part_cache[entry_idx]
				var p: Dictionary = entry["part"]
				var local_z: int = z - int(entry["eff_z_offset"])
				var spf: int = int(entry["slices_per_frame"])
				if local_z < 0 or local_z >= spf:
					continue

				var atlas_idx: int = int(entry["frame_idx"]) * spf + local_z
				var rects: Array[Rect2] = _resolve_slice_rects(p, p["atlas"], atlas_idx)
				if rects.is_empty():
					continue
				var src_rect: Rect2 = rects[0]
				var dst_rect: Rect2 = rects[1]

				var sc_dx: float = 0.0
				var sc_dy: float = 0.0
				var sc_drot: float = b_rot_m
				var z_y: float = z_y_base + b_extra_y
				if _scatter_active:
					var sc_v: Vector4 = _compute_scatter_slice(z, entry_idx, z_phys_eff)
					sc_dx = sc_v.x
					sc_dy = sc_v.y
					z_y = sc_v.z * cos_p
					sc_drot = sc_v.w

				var draw_x: float = roundf(float(entry["rx"]) + kin_off.x + sc_dx)
				var by_base: float = float(entry["ry"]) * squash_y + kin_off.y + sc_dy * squash_y
				var last_draw_y: float = INF

				for s in range(sub_draws):
					var sub_offset: float = (float(s) / float(sub_draws)) * sub_fill_span
					var draw_y: float = roundf(by_base - z_y - sub_offset)
					if draw_y == last_draw_y:
						continue
					last_draw_y = draw_y

					var rid: RID = _acquire_slice_rid(used_slices, _stack_root_rid)
					used_slices += 1
					RenderingServer.canvas_item_set_material(rid, (p["material"] as ShaderMaterial).get_rid())
					RenderingServer.canvas_item_set_modulate(
						rid,
						Color(0.55, 0.65, 0.78, occ_slice_alpha) if slice_occluded else Color.WHITE
					)
					RenderingServer.canvas_item_set_transform(
						rid,
						_make_slice_xform(
							draw_x,
							draw_y,
							draw_scale,
							squash_y,
							float(entry["angle"]) + sc_drot,
							float(entry["scale_ratio"]) * sq_xy_mul
						)
					)
					RenderingServer.canvas_item_add_texture_rect_region(
						rid,
						dst_rect,
						(p["color_tex"] as Texture2D).get_rid(),
						src_rect
					)

	# 1b. Lazy Water Reflection Pass (inverted mirror_z strictly behind shadow & unit)
	var used_reflections: int = 0
	_has_active_reflection = (water_reflection_enabled and use_fast_quad and water_reflection_alpha > 0.001 and not clip_hides_all)
	if _has_active_reflection:
		_ensure_reflection_pipeline()
		var batched_refl: bool = _external_reflection_parent_rid.is_valid()
		var refl_parent: RID = _reflection_root_rid if batched_refl else (_reflection_group.get_canvas_item() if _reflection_group != null else RID())
		if batched_refl:
			if _reflection_group != null:
				_reflection_group.visible = false
			if _reflection_root_rid.is_valid():
				RenderingServer.canvas_item_set_parent(_reflection_root_rid, _external_reflection_parent_rid)
				RenderingServer.canvas_item_set_visible(_reflection_root_rid, true)
		elif _reflection_group != null:
			_reflection_group.visible = true
			_reflection_group.self_modulate = Color(1.0, 1.0, 1.0, water_reflection_alpha)
		if refl_parent.is_valid():
			var eff_wl_r: float = _terrain_water_level_z if _terrain_binding_enabled else water_level_z
			var safe_uws_r: float = maxf(0.05, _resolve_unit_world_scale())
			var z_to_y_px_r: float = native_eff_step / maxf(1e-4, z_phys_step * safe_uws_r)
			var z_water_off_px_r: float = (eff_wl_r - _unit_world_pos.z) * z_to_y_px_r
			var refl_ripple_pad: float = water_reflection_ripple_px
			var refl_part_cache: Array[Dictionary] = _sort_entries_ancestor_aware(raw_entries, resolved_by_id, true)
			for entry in refl_part_cache:
				var p: Dictionary = entry["part"]
				var fast_refl_mat: ShaderMaterial = _ensure_fast_reflection_material(p)
				if fast_refl_mat == null:
					continue
				var eff_z_off: int = int(entry["eff_z_offset"])
				var spf: int = int(entry["slices_per_frame"])
				var z0_e: int = maxi(min_z, eff_z_off)
				var z1_e: int = mini(draw_max_z, eff_z_off + spf)
				if z1_e <= z0_e:
					continue
				var sr_eff: float = float(entry["scale_ratio"]) * sq_xy_mul
				var bounds_r: Dictionary = compute_quad_bounds_for_part(
					int(p["slice_w"]),
					int(p["slice_h"]),
					p["pivot_xy"],
					Vector2(float(entry["world_x"]), float(entry["world_y"])),
					sr_eff,
					squash_y,
					z0_e,
					z1_e,
					native_eff_step,
					world_dz_per_slice,
					restack_mul,
					k_x,
					k_y,
					kin_pad_x,
					kin_pad_y,
					2.0,
					0.0,
					0.0,
					0.0,
					deform_squash_z,
					z_water_off_px_r,
					refl_ripple_pad,
					clip_z_offset
				)
				var refl_rect: Rect2 = bounds_r["reflection_rect"]
				_sync_fast_part_uniforms(
					fast_refl_mat, entry, yaw_rad, squash_y, sr_eff,
					native_eff_step, z_phys_step, min_z, draw_max_z, dyn_max_z,
					wave_amp, k_x, k_y, sh_rgb_v, false, true, resolved_by_id
				)
				var r_rid: RID = _acquire_reflection_rid(used_reflections, refl_parent)
				used_reflections += 1
				RenderingServer.canvas_item_set_material(r_rid, fast_refl_mat.get_rid())
				RenderingServer.canvas_item_set_modulate(r_rid, Color.WHITE)
				RenderingServer.canvas_item_set_transform(r_rid, Transform2D(0.0, Vector2(pixel_scale, pixel_scale), 0.0, Vector2.ZERO))
				RenderingServer.canvas_item_add_texture_rect(r_rid, refl_rect, (p["color_tex"] as Texture2D).get_rid())
	else:
		if _reflection_root_rid.is_valid():
			RenderingServer.canvas_item_set_visible(_reflection_root_rid, false)
		if _reflection_group != null and is_instance_valid(_reflection_group):
			_reflection_group.visible = false

	_hide_unused_rids(used_slices, used_shadows, used_reflections)
	_sync_socket_decals(resolved_by_id)


func _sync_fast_part_uniforms(
	fm: ShaderMaterial,
	entry: Dictionary,
	yaw_rad: float,
	squash_y: float,
	sr_eff: float,
	native_eff_step: float,
	z_phys_step: float,
	min_z: int,
	draw_max_z: int,
	dyn_max_z: int,
	wave_amp: float,
	k_x: float,
	k_y: float,
	sh_rgb_v: Vector3,
	is_shadow_pass: bool,
	is_reflection_pass: bool = false,
	resolved_by_id: Dictionary = {}
) -> void:
	var pid_s: String = str((entry["part"] as Dictionary)["id"])
	var pd_s: Dictionary = _compute_part_deform_params(pid_s, resolved_by_id, min_z, dyn_max_z)
	var eff_alt_s: float = 0.0 if _terrain_binding_enabled else maxf(0.0, altitude_vox + _pose_alt_vox)
	fm.set_shader_parameter("part_world_xy", Vector2(float(entry["world_x"]), float(entry["world_y"])))
	fm.set_shader_parameter("part_rx_ry", Vector2(float(entry["rx"]), float(entry["ry"])))
	fm.set_shader_parameter("part_angle", float(entry["angle"]))
	fm.set_shader_parameter("part_world_yaw", float(entry["world_yaw"]))
	fm.set_shader_parameter("view_yaw", yaw_rad)
	fm.set_shader_parameter("sr_eff", sr_eff)
	fm.set_shader_parameter("squash_y", squash_y)
	fm.set_shader_parameter("native_eff_step", native_eff_step)
	fm.set_shader_parameter("z_phys_step", z_phys_step)
	fm.set_shader_parameter("min_z", min_z)
	fm.set_shader_parameter("draw_max_z", draw_max_z)
	fm.set_shader_parameter("dyn_max_z", dyn_max_z)
	fm.set_shader_parameter("eff_z_offset", int(entry["eff_z_offset"]))
	fm.set_shader_parameter("frame_idx", int(entry["frame_idx"]))
	fm.set_shader_parameter("slices_per_frame", int(entry["slices_per_frame"]))
	fm.set_shader_parameter("z_stride", z_stride)
	fm.set_shader_parameter("slice_shear_xy", slice_shear_xy)
	fm.set_shader_parameter("wave_amp", wave_amp)
	fm.set_shader_parameter("wave_time", _wave_time)
	fm.set_shader_parameter("wave_freq", phase_lag_freq)
	fm.set_shader_parameter("ripple_dir", _ripple_dir)
	fm.set_shader_parameter("ripple_amp", _ripple_amp if _ripple_active else 0.0)
	fm.set_shader_parameter("ripple_freq", _ripple_freq)
	fm.set_shader_parameter("ripple_elapsed", _ripple_elapsed)
	fm.set_shader_parameter("ripple_duration", _ripple_duration)
	fm.set_shader_parameter("deform_shear_xy", deform_shear_xy)
	fm.set_shader_parameter("deform_twist_z", deform_twist_z)
	fm.set_shader_parameter("deform_squash_z", maxf(0.05, deform_squash_z))
	fm.set_shader_parameter("deform_wave_amp_xy", deform_wave_amp_xy)
	fm.set_shader_parameter("deform_wave_freq", deform_wave_freq)
	fm.set_shader_parameter("deform_wave_phase", deform_wave_phase)
	fm.set_shader_parameter("deform_wave_anchor_z", deform_wave_anchor_z)
	fm.set_shader_parameter("part_deform_scale", float(pd_s["scale"]))
	fm.set_shader_parameter("part_deform_base_offset_xy", pd_s["base_offset_xy"] as Vector2)
	fm.set_shader_parameter("altitude_vox", eff_alt_s)
	fm.set_shader_parameter("clip_z_offset", clip_z_offset)
	fm.set_shader_parameter("shadow_k", Vector2(k_x, k_y))
	fm.set_shader_parameter("shadow_rgb", sh_rgb_v)
	fm.set_shader_parameter("unit_world_pos", _unit_world_pos)
	fm.set_shader_parameter("unit_world_scale", _resolve_unit_world_scale())
	_push_terrain_uniforms_to_material(fm, false)
	fm.set_shader_parameter("shadow_only_pass", is_shadow_pass and not is_reflection_pass)
	fm.set_shader_parameter("water_reflection_pass", is_reflection_pass)
	if is_shadow_pass and not is_reflection_pass:
		fm.set_shader_parameter("encode_xray_alpha_tag", false)
	elif is_reflection_pass:
		fm.set_shader_parameter("encode_batch_id_alpha", false)
		fm.set_shader_parameter("encode_xray_alpha_tag", false)
		fm.set_shader_parameter("unit_id_5b", 0)
		fm.set_shader_parameter("water_level_z_local", water_level_z)
		fm.set_shader_parameter("water_reflection_ripple_px", water_reflection_ripple_px)
		fm.set_shader_parameter("water_time_sec", _water_time_sec)
		fm.set_shader_parameter("water_hull_occlude_strength", water_hull_occlude_strength)
		fm.set_shader_parameter("water_reflection_tint", _water_shallow_rgb)
	else:
		var enc_xray: bool = _external_outline_parent_rid.is_valid() or outline_mode > 0
		fm.set_shader_parameter("encode_batch_id_alpha", _batch_encode_id_alpha)
		fm.set_shader_parameter("encode_xray_alpha_tag", enc_xray)
		fm.set_shader_parameter("unit_id_5b", _batch_unit_id_5b)
		fm.set_shader_parameter("u_point_light_count", _point_light_count)
		fm.set_shader_parameter("u_point_light_pos_rad", _point_light_pos_rad)
		fm.set_shader_parameter("u_point_light_col_int", _point_light_col_int)
		_push_searchlights_to_material(fm)
		fm.set_shader_parameter("vpl_light_steps", vpl_light_steps)
		fm.set_shader_parameter("ghost_opacity", ghost_opacity)
		fm.set_shader_parameter("terrain_occlude_z_vox", terrain_occlude_z_vox)
		fm.set_shader_parameter("terrain_occlusion_alpha", terrain_occlusion_alpha)
		fm.set_shader_parameter("pusher_cutout_enabled", pusher_cutout_enabled)
		fm.set_shader_parameter("pusher_local_xy", pusher_local_px)
		fm.set_shader_parameter("pusher_body_half_xy", pusher_body_half_xy)
		fm.set_shader_parameter("pusher_body_up", pusher_body_up)
		fm.set_shader_parameter("emissive_blink_period", emissive_blink_period)
		fm.set_shader_parameter("emissive_blink_duty", emissive_blink_duty)
		fm.set_shader_parameter("emissive_blink_phase", emissive_blink_phase)
		fm.set_shader_parameter("emissive_blink_time", _blink_time)
		fm.set_shader_parameter("palette_row_enabled", palette_row_enabled and _palette_rows_tex != null and _palette_row_count > 1)
		fm.set_shader_parameter("palette_row_index", palette_row_index)
		fm.set_shader_parameter("palette_row_count", _palette_row_count)
		fm.set_shader_parameter("palette_row_cols", _palette_row_cols)
		fm.set_shader_parameter("curved_soft_ink", curved_soft_ink)
		fm.set_shader_parameter("curved_soft_ink_strength", curved_soft_ink_strength)
		fm.set_shader_parameter("form_preserving_emissive", form_preserving_emissive)
		fm.set_shader_parameter("hit_flash_amount", _hit_flash_amount)
		fm.set_shader_parameter("hit_flash_rgb", _hit_flash_rgb)


func _resolve_socket_world_pos(socket: Dictionary, resolved_by_id: Dictionary) -> Dictionary:
	var req_pid: String = str(socket.get("parent_id", "base_hull"))
	var parent_node: Dictionary = resolved_by_id.get(req_pid, {})
	if parent_node.is_empty():
		parent_node = resolved_by_id.get("base_hull", {})
	if parent_node.is_empty() and not resolved_by_id.is_empty():
		var first_key: Variant = resolved_by_id.keys()[0]
		parent_node = resolved_by_id[first_key]

	var sd_ox: float = 0.0
	var sd_oy: float = 0.0
	var sd_z_px: float = 0.0
	var socket_yaw_rad: float = deg_to_rad(float(socket.get("yaw_deg", 0.0)))
	if not parent_node.is_empty():
		var sock_id: String = str(socket.get("id", ""))
		var p_frame: int = int(parent_node.get("frame_idx", 0))
		if _socket_deltas.has(sock_id):
			var sd_frames: Dictionary = _socket_deltas[sock_id]
			if sd_frames.has(p_frame):
				var sd: Dictionary = sd_frames[p_frame]
				var sd_off: Vector2 = sd.get("delta_offset", Vector2.ZERO)
				sd_ox = sd_off.x
				sd_oy = sd_off.y
				sd_z_px = float(sd.get("delta_z_px", 0.0))
				socket_yaw_rad += deg_to_rad(float(sd.get("delta_yaw_deg", 0.0)))

	var aim_lx: float = -sin(socket_yaw_rad)
	var aim_ly: float = cos(socket_yaw_rad)
	var aim_lz: float = 0.0

	if parent_node.is_empty():
		return {
			"socket": socket,
			"parent_id": req_pid,
			"world_x": 0.0,
			"world_y": 0.0,
			"z_slice": 0.0,
			"aim_world_x": aim_lx,
			"aim_world_y": aim_ly,
			"aim_world_z": aim_lz,
			"aim_yaw_rad": socket_yaw_rad,
		}

	var world_dz_per_slice: float = maxf(1e-4, _resolve_world_dz_per_slice())
	var dz_ref: float = _canonical_dz if _canonical_dz > 0.0 else world_dz_per_slice
	var z_mul: float = 1.0 if _canonical_dz > 0.0 else z_scale
	var parent_part: Dictionary = parent_node["part"]

	var lx: float = 0.0
	var ly: float = 0.0
	var z_local: float = 0.0

	if bool(socket.get("has_local_offset", false)):
		var loc_off: Vector2 = socket["local_offset_px"]
		lx = loc_off.x
		ly = loc_off.y
		if bool(socket.get("has_local_z_slice", false)):
			z_local = float(socket["local_z_slice"])
		else:
			var z_base: float = float(parent_part.get("z_base_local", 0.0))
			z_local = z_base + (float(socket.get("local_z_px", 0.0)) * z_mul) / maxf(1e-4, dz_ref)
	else:
		var off1x: Vector2 = socket["offset_1x_px"]
		var part_baked_scale: float = float(parent_part.get("baked_layer_scale", 1.0))
		var eff_layer_scale: float = part_baked_scale * _export_scale
		lx = off1x.x * _scale_used * eff_layer_scale
		ly = off1x.y * _scale_used * eff_layer_scale
		var z_base: float = float(parent_part.get("z_base_local", 0.0))
		z_local = z_base + (float(socket.get("z_1x_px", 0.0)) * _scale_used * part_baked_scale * z_mul) / maxf(1e-4, dz_ref)

	lx += sd_ox
	ly += sd_oy
	z_local += sd_z_px / maxf(1e-4, dz_ref)

	# Exact 3D X/Y rotation around local Z pivot in isotropic dz space
	var xy_axis: String = str(parent_node.get("xy_axis", ""))
	if xy_axis == "x" or xy_axis == "y":
		var z_piv: float = float(parent_part.get("pivot_z_local", float(parent_node["slices_per_frame"]) * 0.5))
		var dz_phys: float = (z_local - z_piv) * world_dz_per_slice
		var ang: float = float(parent_node.get("xy_angle_rad", 0.0))
		var c: float = cos(ang)
		var s: float = sin(ang)
		if xy_axis == "x":
			var ry: float = ly * c - dz_phys * s
			var rz: float = ly * s + dz_phys * c
			ly = ry
			z_local = z_piv + rz / world_dz_per_slice
			var ary: float = aim_ly * c - aim_lz * s
			var arz: float = aim_ly * s + aim_lz * c
			aim_ly = ary
			aim_lz = arz
		else:
			var rx: float = lx * c + dz_phys * s
			var rz: float = -lx * s + dz_phys * c
			lx = rx
			z_local = z_piv + rz / world_dz_per_slice
			var arx: float = aim_lx * c + aim_lz * s
			var arz: float = -aim_lx * s + aim_lz * c
			aim_lx = arx
			aim_lz = arz

	var p_yaw: float = float(parent_node["world_yaw"])
	var cos_w: float = cos(p_yaw)
	var sin_w: float = sin(p_yaw)
	var world_x: float = float(parent_node["world_x"]) + (lx * cos_w - ly * sin_w)
	var world_y: float = float(parent_node["world_y"]) + (lx * sin_w + ly * cos_w)
	var z_slice: float = float(parent_node["eff_z_offset"]) + z_local

	return {
		"socket": socket,
		"parent_id": str(parent_part.get("id", req_pid)),
		"world_x": world_x,
		"world_y": world_y,
		"z_slice": z_slice,
		"aim_world_x": aim_lx * cos_w - aim_ly * sin_w,
		"aim_world_y": aim_lx * sin_w + aim_ly * cos_w,
		"aim_world_z": aim_lz,
		"aim_yaw_rad": p_yaw + socket_yaw_rad,
	}


func _compute_socket_occlusion_ray_aabb(
	socket_world: Dictionary,
	resolved_by_id: Dictionary,
	yaw_rad: float,
	pitch_rad: float,
	world_dz_per_slice: float
) -> bool:
	var socket: Dictionary = socket_world["socket"]
	var draw_layer: String = str(socket.get("draw_layer", "auto")).strip_edges().to_lower()
	if draw_layer == "front":
		return false
	if draw_layer == "back":
		return true
	if resolved_by_id.is_empty():
		return false

	var candidates: Array[String] = []
	if resolved_by_id.has("base_hull"):
		candidates.append("base_hull")
	var parent_id: String = str(socket_world.get("parent_id", ""))
	if not parent_id.is_empty() and parent_id != "base_hull":
		candidates.append(parent_id)

	var sin_p: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)
	var px_scale: float = maxf(0.05, _scale_used * _export_scale)
	var eps_hit: float = 3.5 * px_scale
	var ins: float = 2.0 * px_scale

	for cid in candidates:
		if not resolved_by_id.has(cid):
			continue
		var occ: Dictionary = resolved_by_id[cid]
		var occ_part: Dictionary = occ.get("part", {})
		if occ_part.is_empty():
			continue

		# Skip union boxes of X/Y multi-frame parts
		var m: Dictionary = occ_part.get("motion", {})
		var axis: String = str(m.get("axis", "z")).strip_edges().to_lower()
		var fc: int = maxi(1, int(occ_part.get("frame_count", m.get("frame_count", 1))))
		if (axis == "x" or axis == "y") and fc > 1:
			continue

		var sw: float = float(occ_part.get("slice_w", 0))
		var sh: float = float(occ_part.get("slice_h", 0))
		if sw <= 0.0 or sh <= 0.0:
			continue

		var piv: Vector2 = occ_part.get("pivot_xy", Vector2(sw * 0.5, sh * 0.5))
		var sr: float = float(occ.get("scale_ratio", 1.0))
		var spf: float = float(occ.get("slices_per_frame", 1))
		var eff_z: float = float(occ.get("eff_z_offset", 0))

		var ins_z: float = minf(ins, 0.25 * spf * world_dz_per_slice)
		var x_min: float = -piv.x * sr + ins
		var x_max: float = (sw - piv.x) * sr - ins
		var y_min: float = -piv.y * sr + ins
		var y_max: float = (sh - piv.y) * sr - ins
		var z_min: float = eff_z * world_dz_per_slice + ins_z
		var z_max: float = (eff_z + spf) * world_dz_per_slice - ins_z
		if x_max <= x_min or y_max <= y_min or z_max <= z_min:
			continue

		var dx: float = float(socket_world["world_x"]) - float(occ["world_x"])
		var dy: float = float(socket_world["world_y"]) - float(occ["world_y"])
		var occ_yaw: float = float(occ["world_yaw"])
		var cos_o: float = cos(occ_yaw)
		var sin_o: float = sin(occ_yaw)
		var ox: float = dx * cos_o + dy * sin_o
		var oy: float = -dx * sin_o + dy * cos_o
		var oz: float = float(socket_world["z_slice"]) * world_dz_per_slice

		var a: float = yaw_rad + occ_yaw
		var dir_x: float = sin(a) * cos_p
		var dir_y: float = cos(a) * cos_p
		var dir_z: float = sin_p

		var t_enter: float = -INF
		var t_exit: float = INF
		var hit: bool = true
		var axes: Array = [
			[ox, dir_x, x_min, x_max],
			[oy, dir_y, y_min, y_max],
			[oz, dir_z, z_min, z_max],
		]

		for ax_data in axes:
			var o: float = float(ax_data[0])
			var d: float = float(ax_data[1])
			var b_min: float = float(ax_data[2])
			var b_max: float = float(ax_data[3])
			if absf(d) < 1e-9:
				if o < b_min or o > b_max:
					hit = false
					break
			else:
				var t1: float = (b_min - o) / d
				var t2: float = (b_max - o) / d
				if t1 > t2:
					var tmp: float = t1
					t1 = t2
					t2 = tmp
				if t1 > t_enter:
					t_enter = t1
				if t2 < t_exit:
					t_exit = t2
				if t_enter > t_exit:
					hit = false
					break

		if hit:
			var t_start: float = maxf(t_enter, 0.0)
			if t_exit >= t_start and (t_exit - t_start) > eps_hit:
				return true

	return false


func _project_socket_dict(socket_world: Dictionary, resolved_by_id: Dictionary) -> Dictionary:
	var yaw_rad: float = _effective_yaw_rad()
	var pitch_rad: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var cos_y: float = cos(yaw_rad)
	var sin_y: float = sin(yaw_rad)
	var sin_p: float = sin(pitch_rad)
	var cos_p: float = cos(pitch_rad)

	var sq_s: float = clampf(squash_stretch, 0.5, 1.8)
	var sq_xy_mul: float = (1.0 / sqrt(sq_s)) * _pose_xy_scale
	var world_dz_per_slice: float = maxf(1e-4, _resolve_world_dz_per_slice())
	var native_eff_step: float = world_dz_per_slice * cos_p * restack_spacing * slice_spread * sq_s

	var wx: float = float(socket_world["world_x"])
	var wy: float = float(socket_world["world_y"])
	var zs: float = float(socket_world["z_slice"])
	var rx: float = (wx * cos_y - wy * sin_y) * sq_xy_mul
	var ry: float = (wx * sin_y + wy * cos_y) * sq_xy_mul

	var z_bounds: Vector2i = _compute_static_z_bounds(_parts)
	var z_base_i: int = z_bounds.x
	var dyn_max_i: int = z_bounds.y
	var dsz: float = maxf(0.05, deform_squash_z)
	var z_out: float = float(z_base_i) + (zs - float(z_base_i)) * dsz
	var u_sock: float = clampf((zs - float(z_base_i)) / maxf(1.0, float(dyn_max_i - z_base_i)), 0.0, 1.0)
	if absf(deform_twist_z) > 1e-5:
		var tw_ang: float = deform_twist_z * u_sock
		var ctw: float = cos(tw_ang)
		var stw: float = sin(tw_ang)
		var trx: float = ctw * rx - stw * ry
		var try_v: float = stw * rx + ctw * ry
		rx = trx
		ry = try_v
	var parent_pid: String = str(socket_world["parent_id"])
	var p_def: Dictionary = _compute_part_deform_params(parent_pid, resolved_by_id, z_base_i, dyn_max_i)
	var p_scale: float = float(p_def["scale"])
	var p_base_off: Vector2 = p_def["base_offset_xy"] as Vector2
	var def_off: Vector2 = p_base_off + deform_shear_xy * p_scale * u_sock
	if deform_wave_amp_xy.length_squared() > 1e-8:
		var aw_s: float = maxf(0.0, u_sock - deform_wave_anchor_z) / maxf(1e-4, 1.0 - deform_wave_anchor_z)
		def_off += deform_wave_amp_xy * (aw_s * sin(TAU * (deform_wave_freq * u_sock - deform_wave_phase)))
	rx += def_off.x
	ry += def_off.y

	var z_phys_step_s: float = maxf(1e-4, world_dz_per_slice * restack_spacing * slice_spread * sq_s)
	var eff_clip_z_s: float = clip_z_offset if clip_z_offset > 0.0001 else 0.0
	var clip_shift_px_s: float = eff_clip_z_s * (native_eff_step / z_phys_step_s)
	var z_slice_phys: float = z_out * z_phys_step_s
	var clipped_by_z: bool = (eff_clip_z_s > 0.0 and z_slice_phys < eff_clip_z_s)
	var lift_px: float = get_standalone_altitude_lift_px()
	var local_pos := Vector2(
		rx * pixel_scale,
		(ry * sin_p - (z_out * native_eff_step - clip_shift_px_s)) * pixel_scale - lift_px
	)
	var screen_pos: Vector2 = to_global(local_pos) if is_inside_tree() else (position + local_pos)

	var awx: float = float(socket_world["aim_world_x"])
	var awy: float = float(socket_world["aim_world_y"])
	var awz: float = float(socket_world["aim_world_z"])
	var fx: float = awx * cos_y - awy * sin_y
	var fy: float = awx * sin_y + awy * cos_y
	var fz: float = awz
	var screen_angle: float = atan2(fy * sin_p - fz * cos_p, fx)
	var depth: float = ry * cos_p + zs * world_dz_per_slice * sin_p

	var occluded: bool = _compute_socket_occlusion_ray_aabb(
		socket_world,
		resolved_by_id,
		yaw_rad,
		pitch_rad,
		world_dz_per_slice
	)

	var sock: Dictionary = socket_world["socket"]
	return {
		"socket_id": str(sock["id"]),
		"id": str(sock["id"]),
		"parent_id": str(socket_world["parent_id"]),
		"position": screen_pos,
		"local_position": local_pos,
		"screen_angle": screen_angle,
		"depth": depth,
		"occluded": occluded,
		"clipped": clipped_by_z,
		"world_pos": Vector3(wx, wy, zs),
		"aim_yaw_rad": float(socket_world["aim_yaw_rad"]),
	}


## Resolve projected 2D position, `screen_angle`, `depth`, and `occluded` state for `socket_id`.
func get_socket_screen_pos(socket_id: String) -> Dictionary:
	var target_sock: Dictionary = {}
	for s in _sockets:
		if str(s["id"]) == socket_id:
			target_sock = s
			break
	if target_sock.is_empty():
		return {}

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	var sw: Dictionary = _resolve_socket_world_pos(target_sock, resolved_by_id)
	return _project_socket_dict(sw, resolved_by_id)


## Trigger muzzle fire & per-instance part recoil, advancing alternating cursors.
## Returns projected socket dictionaries for every muzzle that fired.
func trigger_fire(part_id: String = "", fire_group: String = "") -> Array[Dictionary]:
	var fired: Array[Dictionary] = []
	if _sockets.is_empty():
		return fired

	var muzzles: Array[Dictionary] = []
	for s in _sockets:
		if str(s.get("kind", "muzzle")) != "muzzle":
			continue
		var pid: String = str(s.get("parent_id", "base_hull"))
		if not part_id.is_empty() and pid != part_id:
			continue
		var fg: String = str(s.get("fire_group", "main"))
		if not fire_group.is_empty() and fg != fire_group:
			continue
		muzzles.append(s)

	if muzzles.is_empty():
		return fired

	var by_parent: Dictionary = {}
	for s in muzzles:
		var pid: String = str(s.get("parent_id", "base_hull"))
		if not by_parent.has(pid):
			by_parent[pid] = []
		(by_parent[pid] as Array).append(s)

	var part_map: Dictionary = {}
	for p in _parts:
		part_map[str(p["id"])] = p

	var chosen_sockets: Array[Dictionary] = []
	for pid_key in by_parent.keys():
		var pid: String = str(pid_key)
		var group: Array = by_parent[pid]
		group.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			var oa: int = int(a.get("fire_order", 0))
			var ob: int = int(b.get("fire_order", 0))
			if oa != ob:
				return oa < ob
			return str(a.get("id", "")) < str(b.get("id", ""))
		)

		var parent_part: Dictionary = part_map.get(pid, {})
		var rec: Dictionary = parent_part.get("recoil", {"enabled": false, "distance_px": 6.0, "duration_ms": 180, "fire_mode": "alternate"})
		var fire_mode: String = str(rec.get("fire_mode", "alternate"))

		var fired_group: Array = []
		if fire_mode == "simultaneous":
			fired_group = group
		else:
			var cursor_key: String = "%s:%s" % [pid, fire_group if not fire_group.is_empty() else "all"]
			var cur_idx: int = int(_fire_cursor_by_key.get(cursor_key, 0)) % group.size()
			fired_group = [group[cur_idx]]
			_fire_cursor_by_key[cursor_key] = (cur_idx + 1) % group.size()

		for ms in fired_group:
			chosen_sockets.append(ms)

		if bool(rec.get("enabled", false)):
			var dist: float = float(rec.get("distance_px", 0.0))
			var dur: float = float(rec.get("duration_ms", 180))
			if dist > 0.0:
				var sin_sum: float = 0.0
				var cos_sum: float = 0.0
				for ms in fired_group:
					var rad: float = deg_to_rad(float(ms.get("yaw_deg", 0.0)))
					sin_sum += sin(rad)
					cos_sum += cos(rad)
				_recoil_by_part[pid] = {
					"elapsed_ms": 0.0,
					"duration_ms": dur,
					"distance_px": dist,
					"aim_yaw_rad": atan2(sin_sum, cos_sum),
				}

	var resolved_by_id: Dictionary = _resolve_part_hierarchy_transforms()
	for sock in chosen_sockets:
		var sw: Dictionary = _resolve_socket_world_pos(sock, resolved_by_id)
		fired.append(_project_socket_dict(sw, resolved_by_id))

	if enable_muzzle_flash_fx and not fired.is_empty():
		var inv_ps: float = 1.0 / maxf(1.0, pixel_scale)
		for fdict in fired:
			var lp: Vector2 = fdict.get("local_position", Vector2.ZERO)
			emit_muzzle_flash(lp * inv_ps)

	_mark_dirty()
	return fired


# ---------------------------------------------------------------------------
# v1.6.6 M2 — 5-Channel World-Space Pose Stack, Gyro, Follow-Through, Actuators,
# Collapse & Universal Motion Live Wrappers (delegates to SpriteStackMotion2D)
# ---------------------------------------------------------------------------

func _effective_stack_h() -> float:
	return maxf(4.0, float(_max_z) * _resolve_world_dz_per_slice() * restack_spacing * slice_spread)


## Public helper returning effective stack height in voxel units (for SubterraneanBurrow2D calibration).
func get_effective_stack_height_vox() -> float:
	return _effective_stack_h()


func _part_piston_stroke_pad(part_id: String, by_id: Dictionary) -> int:
	var dz_div: float = maxf(1e-4, _canonical_dz if _canonical_dz > 0.0 else _resolve_world_dz_per_slice())
	var pad_total: int = 0
	var cur_id: String = part_id
	var seen: Dictionary = {}
	while not cur_id.is_empty() and not seen.has(cur_id) and by_id.has(cur_id):
		seen[cur_id] = true
		var p: Dictionary = by_id[cur_id]
		var mot: Dictionary = p.get("motion", {})
		if str(mot.get("mode", "static")) == "piston":
			pad_total += int(ceilf(maxf(0.0, float(mot.get("stroke_px", 4.0))) / dz_div))
		cur_id = str(p.get("parent_id", ""))
	return pad_total


func _compute_static_z_bounds(parts_arr: Array) -> Vector2i:
	var min_z: int = 0
	var max_z: int = maxi(1, _max_z)
	var by_id: Dictionary = {}
	for p_v in parts_arr:
		if p_v is Dictionary:
			by_id[str((p_v as Dictionary).get("id", ""))] = p_v
	for p_v in parts_arr:
		if not (p_v is Dictionary):
			continue
		var p: Dictionary = p_v
		var base_z: int = int(p.get("z_offset", 0))
		var spf_p: int = maxi(1, int(p.get("slices_per_frame", 1)))
		var pad: int = _part_piston_stroke_pad(str(p.get("id", "")), by_id)
		min_z = mini(min_z, base_z - pad)
		max_z = maxi(max_z, base_z + spf_p + pad)
	return Vector2i(min_z, maxi(min_z + 1, max_z))


func _collect_part_descendants(root_id: String) -> Array[String]:
	var out: Array[String] = []
	if root_id.is_empty():
		return out
	var by_parent: Dictionary = {}
	for p in _parts:
		var par_id: String = str(p.get("parent_id", ""))
		if not by_parent.has(par_id):
			by_parent[par_id] = []
		(by_parent[par_id] as Array).append(str(p["id"]))
	var stack: Array[String] = [root_id]
	var seen: Dictionary = {}
	while not stack.is_empty():
		var cur: String = stack.pop_back()
		if seen.has(cur):
			continue
		seen[cur] = true
		out.append(cur)
		if by_parent.has(cur):
			for ch_v in (by_parent[cur] as Array):
				stack.append(str(ch_v))
	return out


func _compute_part_deform_params(
	part_id: String,
	resolved_by_id: Dictionary,
	min_z: int,
	dyn_max_z: int
) -> Dictionary:
	var p_scale: float = float(_part_deform_scales.get(part_id, 1.0))
	var base_off := Vector2.ZERO
	if absf(p_scale - 1.0) > 1e-5:
		var base_pid: String = str(_part_deform_base_part.get(part_id, part_id))
		var base_node: Dictionary = resolved_by_id.get(base_pid, resolved_by_id.get(part_id, {}))
		var z_base_part: float = float(base_node.get("eff_z_offset", 0))
		var u_base: float = clampf((z_base_part - float(min_z)) / maxf(1.0, float(dyn_max_z - min_z)), 0.0, 1.0)
		base_off = deform_shear_xy * (1.0 - p_scale) * u_base
	return {"scale": p_scale, "base_offset_xy": base_off}


func get_standalone_altitude_lift_px() -> float:
	if _terrain_binding_enabled:
		return 0.0
	var eff_alt: float = altitude_vox + _pose_alt_vox
	if not is_finite(eff_alt) or absf(eff_alt) <= 1e-6:
		return 0.0
	var pitch_rad_l: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
	var safe_uws_l: float = maxf(0.05, _resolve_unit_world_scale())
	return eff_alt * cos(pitch_rad_l) * pixel_scale / safe_uws_l


func set_pose_layer(
	tag: String,
	shear_xy: Vector2,
	squash_z: float = 1.0,
	twist_z: float = 0.0,
	alt_vox: float = 0.0,
	xy_scale: float = 1.0,
	in_view_space: bool = false,
	quantize_micro: bool = false
) -> void:
	var key: String = tag.strip_edges()
	if key.is_empty():
		return
	var sh_safe := Vector2(
		shear_xy.x if is_finite(shear_xy.x) else 0.0,
		shear_xy.y if is_finite(shear_xy.y) else 0.0
	)
	var sq_safe: float = clampf(squash_z if is_finite(squash_z) else 1.0, 0.05, 3.0)
	var tw_safe: float = twist_z if is_finite(twist_z) else 0.0
	var alt_safe: float = alt_vox if is_finite(alt_vox) else 0.0
	var xys_safe: float = clampf(xy_scale if is_finite(xy_scale) else 1.0, 0.25, 4.0)
	_pose_layers[key] = {
		"shear_xy": sh_safe,
		"squash_z": sq_safe,
		"twist_z": tw_safe,
		"alt_vox": alt_safe,
		"xy_scale": xys_safe,
		"in_view_space": in_view_space,
		"quantize_micro": quantize_micro,
	}
	_recompute_composed_pose()
	_mark_dirty()


func clear_pose_layer(tag: String) -> void:
	var key: String = tag.strip_edges()
	if _pose_layers.erase(key):
		_recompute_composed_pose()
		_mark_dirty()


func clear_all_pose_layers() -> void:
	if _pose_layers.is_empty() and absf(_pose_alt_vox) <= 1e-6 and absf(_pose_xy_scale - 1.0) <= 1e-6:
		return
	_pose_layers.clear()
	_recompute_composed_pose()
	_mark_dirty()


func get_pose_layer(tag: String) -> Dictionary:
	var key: String = tag.strip_edges()
	if _pose_layers.has(key):
		return (_pose_layers[key] as Dictionary).duplicate()
	return {}


func get_composed_pose() -> Dictionary:
	return {
		"deform_shear_xy": deform_shear_xy,
		"deform_squash_z": deform_squash_z,
		"deform_twist_z": deform_twist_z,
		"alt_vox": altitude_vox + _pose_alt_vox,
		"xy_scale": _pose_xy_scale,
		"layer_count": _pose_layers.size(),
	}


func _recompute_composed_pose() -> void:
	var view_yaw_r: float = _effective_yaw_rad()
	var cy: float = cos(view_yaw_r)
	var sy: float = sin(view_yaw_r)
	var world_shear_sum := Vector2.ZERO
	var view_shear_sum := Vector2.ZERO
	var micro_view_shear := Vector2.ZERO
	var squash_prod: float = _base_deform_squash_z
	var twist_sum: float = _base_deform_twist_z
	var alt_sum: float = 0.0
	var micro_alt: float = 0.0
	var xy_scale_prod: float = 1.0

	for tag_key in _pose_layers.keys():
		var layer: Dictionary = _pose_layers[tag_key]
		var sh_raw: Vector2 = layer.get("shear_xy", Vector2.ZERO)
		var alt_raw: float = float(layer.get("alt_vox", 0.0))
		var sq_raw: float = float(layer.get("squash_z", 1.0))
		var tw_raw: float = float(layer.get("twist_z", 0.0))
		var xys_raw: float = float(layer.get("xy_scale", 1.0))
		var in_view: bool = bool(layer.get("in_view_space", false))
		var q_micro: bool = bool(layer.get("quantize_micro", false))
		if q_micro:
			var sv: Vector2 = sh_raw if in_view else Vector2(sh_raw.x * cy - sh_raw.y * sy, sh_raw.x * sy + sh_raw.y * cy)
			micro_view_shear += sv
			micro_alt += alt_raw
		else:
			if in_view:
				view_shear_sum += sh_raw
			else:
				world_shear_sum += sh_raw
			alt_sum += alt_raw
		squash_prod *= clampf(sq_raw, 0.05, 3.0)
		twist_sum += tw_raw
		xy_scale_prod *= clampf(xys_raw, 0.25, 4.0)

	var rot_world_shear := Vector2(
		world_shear_sum.x * cy - world_shear_sum.y * sy,
		world_shear_sum.x * sy + world_shear_sum.y * cy
	)
	if pixel_snap_motion and (micro_view_shear.length_squared() > 0.0 or absf(micro_alt) > 0.0):
		var st: float = maxf(0.05, pixel_snap_step)
		micro_view_shear = Vector2(roundf(micro_view_shear.x / st) * st, roundf(micro_view_shear.y / st) * st)
		micro_alt = roundf(micro_alt / st) * st

	var total_shear: Vector2 = _base_deform_shear_xy + rot_world_shear + view_shear_sum + micro_view_shear
	var total_squash: float = clampf(squash_prod, 0.05, 3.0)
	var total_twist: float = clampf(twist_sum, -3.14159, 3.14159)
	_pose_alt_vox = alt_sum + micro_alt
	_pose_xy_scale = clampf(xy_scale_prod, 0.25, 4.0)

	_applying_composed_pose = true
	deform_shear_xy = total_shear
	deform_squash_z = total_squash
	deform_twist_z = total_twist
	_applying_composed_pose = false
	_update_part_shader_uniforms()


func set_part_deform_scale(part_id: String, scale: float) -> void:
	if part_id.is_empty():
		return
	var s: float = clampf(_safe_finite_float(scale, 1.0), 0.0, 2.0)
	var targets: Array[String] = _collect_part_descendants(part_id)
	for tid in targets:
		_part_deform_scales[tid] = s
		_part_deform_base_part[tid] = part_id
	_update_part_shader_uniforms()
	_mark_dirty()


func clear_part_deform_scale(part_id: String = "") -> void:
	if part_id.is_empty():
		_part_deform_scales.clear()
		_part_deform_base_part.clear()
		_last_gyro_turret_id = ""
		_last_gyro_turret_scale = -1.0
	else:
		for tid in _collect_part_descendants(part_id):
			_part_deform_scales.erase(tid)
			_part_deform_base_part.erase(tid)
		if _last_gyro_turret_id == part_id:
			_last_gyro_turret_id = ""
			_last_gyro_turret_scale = -1.0
	_update_part_shader_uniforms()
	_mark_dirty()


func get_part_deform_scale(part_id: String) -> float:
	return float(_part_deform_scales.get(part_id, 1.0))


func set_part_follow_through(
	part_id: String,
	freq: float = 4.5,
	damp: float = 0.55,
	max_lag_deg: float = 22.0
) -> void:
	if part_id.is_empty():
		return
	var sp := _MotionLib.SecondOrderScalar.new(freq, damp, 0.0, 0.0)
	_part_follow_through[part_id] = {
		"spring": sp,
		"max_lag_rad": deg_to_rad(clampf(_safe_finite_float(max_lag_deg, 22.0), 0.0, 180.0)),
		"last_p_yaw": 0.0,
		"init": false,
	}
	_part_follow_through_yaws[part_id] = 0.0
	_sync_process()
	_mark_dirty()


func clear_part_follow_through(part_id: String = "") -> void:
	if part_id.is_empty():
		_part_follow_through.clear()
		_part_follow_through_yaws.clear()
	else:
		_part_follow_through.erase(part_id)
		_part_follow_through_yaws.erase(part_id)
	_sync_process()
	_mark_dirty()


func step_follow_through(dt: float) -> void:
	_step_follow_through(dt)


func _step_follow_through(dt: float) -> void:
	if _part_follow_through.is_empty() or _parts.is_empty():
		return
	var safe_dt: float = clampf(dt if is_finite(dt) else 0.0, 0.0, 0.25)
	if safe_dt <= 1e-6:
		return
	var resolved: Dictionary = _resolve_part_hierarchy_transforms()
	var changed: bool = false
	for pid_key in _part_follow_through.keys():
		var pid: String = str(pid_key)
		var ft: Dictionary = _part_follow_through[pid]
		var node: Dictionary = resolved.get(pid, {})
		if node.is_empty():
			continue
		var par_id: String = str(node.get("parent_id", ""))
		var p_yaw: float = 0.0
		if not par_id.is_empty() and resolved.has(par_id):
			p_yaw = float((resolved[par_id] as Dictionary).get("world_yaw", 0.0))
		var sp: RefCounted = ft["spring"]
		var max_lag: float = float(ft["max_lag_rad"])
		var prev_lag: float = float(_part_follow_through_yaws.get(pid, 0.0))
		var new_lag: float = 0.0
		if not bool(ft["init"]):
			sp.call("reset", p_yaw)
			ft["last_p_yaw"] = p_yaw
			ft["init"] = true
			new_lag = 0.0
		else:
			var dy: float = wrapf(p_yaw - float(ft["last_p_yaw"]), -PI, PI)
			var tgt: float = float(sp.get("xp")) + dy
			ft["last_p_yaw"] = p_yaw
			var y_cur: float = float(sp.call("step", tgt, safe_dt))
			new_lag = clampf(y_cur - tgt, -max_lag, max_lag)
		_part_follow_through_yaws[pid] = new_lag
		if absf(new_lag - prev_lag) > 1e-5:
			changed = true
	if changed:
		_mark_dirty()


func set_part_actuator(
	part_id: String,
	target_01: float,
	delta_xyz: Vector3 = Vector3.ZERO,
	delta_yaw_deg: float = 0.0,
	freq: float = 2.5,
	damp: float = 0.85
) -> void:
	if part_id.is_empty():
		return
	var entry: Dictionary
	if _part_actuators.has(part_id):
		entry = _part_actuators[part_id]
	else:
		var act := _MotionLib.Actuator2D.new()
		entry = {"act": act, "last_res": {}}
		_part_actuators[part_id] = entry
	var act_obj: RefCounted = entry["act"]
	var safe_dxyz := Vector3(
		_safe_finite_float(delta_xyz.x, 0.0),
		_safe_finite_float(delta_xyz.y, 0.0),
		_safe_finite_float(delta_xyz.z, 0.0)
	)
	act_obj.set("open_delta_xyz", safe_dxyz)
	act_obj.set("open_delta_yaw_rad", deg_to_rad(_safe_finite_float(delta_yaw_deg, 0.0)))
	act_obj.set("freq", maxf(0.1, _safe_finite_float(freq, 2.5)))
	act_obj.set("damp", maxf(0.05, _safe_finite_float(damp, 0.85)))
	act_obj.call("set_target", clampf(_safe_finite_float(target_01, 0.0), 0.0, 1.0))
	_part_actuator_states[part_id] = float(act_obj.get("progress"))
	_sync_process()
	_mark_dirty()


func step_actuators(dt: float) -> Dictionary:
	var out: Dictionary = {}
	var changed: bool = false
	for pid_key in _part_actuators.keys():
		var pid: String = str(pid_key)
		var entry: Dictionary = _part_actuators[pid]
		var act_obj: RefCounted = entry["act"]
		var prev_p: float = float(_part_actuator_states.get(pid, -999.0))
		var res: Dictionary = act_obj.call("step", dt)
		var cur_p: float = float(res["progress"])
		_part_actuator_states[pid] = cur_p
		entry["last_res"] = res
		out[pid] = res
		if absf(cur_p - prev_p) > 1e-5:
			changed = true
	if changed:
		_mark_dirty()
	return out


func get_part_actuator_state(part_id: String) -> float:
	return float(_part_actuator_states.get(part_id, 0.0))


func trigger_building_collapse(
	duration_sec: float = 0.85,
	lateral_shift_px: float = 5.0,
	terrain_node: Node = null
) -> void:
	_collapse_active = true
	_collapse_elapsed = 0.0
	_collapse_duration = maxf(0.1, _safe_finite_float(duration_sec, 0.85))
	_collapse_lateral_shift_px = _safe_finite_float(lateral_shift_px, 5.0)
	_collapse_dust_timer = 0.0
	set_pose_layer("collapse", Vector2.ZERO, 1.0, 0.0, 0.0, 1.0, false, false)
	emit_rotor_dust_ring(Vector2.ZERO, 10.0, PackedColorArray(), 10, 26.0, 0.55)
	if terrain_node != null and is_instance_valid(terrain_node) and terrain_node.has_method("trigger_blast_shockwave"):
		terrain_node.call("trigger_blast_shockwave", Vector2(_unit_world_pos.x, _unit_world_pos.y), 5.0, 85.0, 14.0, 1.8)
	_sync_process()
	_mark_dirty()


func step_building_collapse(delta: float) -> void:
	if not _collapse_active:
		return
	var dt: float = clampf(delta if is_finite(delta) else 0.0, 0.0, 0.25)
	_collapse_elapsed = minf(_collapse_duration, _collapse_elapsed + dt)
	var u: float = clampf(_collapse_elapsed / maxf(0.05, _collapse_duration), 0.0, 1.0)
	var ease_u: float = u * u
	var sq_z: float = lerpf(1.0, 0.12, ease_u)
	var slip_x: float = sin(u * PI * 3.5) * _collapse_lateral_shift_px * (1.0 - 0.3 * u)
	var slip_y: float = cos(u * PI * 2.5) * _collapse_lateral_shift_px * 0.35 * (1.0 - 0.3 * u)
	var xy_exp: float = lerpf(1.0, 1.18, ease_u)
	set_pose_layer("collapse", Vector2(slip_x, slip_y), sq_z, ease_u * 0.12, 0.0, xy_exp, false, false)
	_collapse_dust_timer -= dt
	if _collapse_dust_timer <= 0.0 and u < 0.98:
		_collapse_dust_timer = 0.12
		emit_dust_puff(Vector2(slip_x * 0.4, 2.0), Color(0.66, 0.60, 0.52, 0.85), 3, 24.0, 0.42)
	if u >= 1.0:
		_collapse_active = false
	_mark_dirty()


func reset_building_collapse() -> void:
	_collapse_active = false
	_collapse_elapsed = 0.0
	_collapse_dust_timer = 0.0
	clear_pose_layer("collapse")
	_sync_process()
	_mark_dirty()


func set_external_clip_driver(enabled: bool) -> void:
	_external_clip_driver = enabled


func is_external_clip_driver() -> bool:
	return _external_clip_driver


func find_part_id_by_motion(motion_mode: String) -> String:
	var target: String = motion_mode.strip_edges().to_lower()
	if target.is_empty():
		return ""
	for p in _parts:
		var m: Dictionary = p.get("motion", {})
		if str(m.get("mode", "")).strip_edges().to_lower() == target:
			return str(p["id"])
	if target == "turret":
		for p in _parts:
			if str(p.get("motion_type", "")).strip_edges().to_lower() == "turret":
				return str(p["id"])
		for p in _parts:
			var mm: String = str((p.get("motion", {}) as Dictionary).get("mode", "")).strip_edges().to_lower()
			if mm == "sweep" or mm == "scan_pause":
				return str(p["id"])
		for p in _parts:
			if str(p["id"]).to_lower().contains("turret"):
				return str(p["id"])
	return ""


func get_clip_ground_speed(clip_name: String = "") -> float:
	var cname: String = clip_name if not clip_name.is_empty() else current_clip
	if _ground_speed_by_clip.has(cname):
		return float(_ground_speed_by_clip[cname])
	return 0.0


func get_chassis_body() -> RefCounted:
	if _chassis_body == null:
		_chassis_body = _MotionLib.ChassisBody2D.new()
	return _chassis_body


func get_turret_controller() -> RefCounted:
	if _turret_ctrl == null:
		_turret_ctrl = _MotionLib.TurretController2D.new()
	return _turret_ctrl


func get_distance_gait() -> RefCounted:
	if _distance_gait == null:
		_distance_gait = _MotionLib.DistanceGait2D.new()
	return _distance_gait


func get_walker_body(leg_count: int = 4) -> RefCounted:
	var eff_legs: int = clampi(leg_count, 2, 8)
	if eff_legs % 2 != 0:
		eff_legs = maxi(2, eff_legs - 1)
	if _walker_body == null or int(_walker_body.get("leg_count")) != eff_legs:
		_walker_body = _MotionLib.ProceduralWalker2D.new(eff_legs)
	return _walker_body


func get_fixed_wing_body() -> RefCounted:
	if _fixed_wing_body == null:
		_fixed_wing_body = _MotionLib.FixedWingBody2D.new()
	return _fixed_wing_body


func get_rotor_blur_state() -> RefCounted:
	if _rotor_blur_state == null:
		_rotor_blur_state = _MotionLib.RotorBlurState.new()
	return _rotor_blur_state


func get_hover_float_body() -> RefCounted:
	if _hover_float_body == null:
		_hover_float_body = _MotionLib.HoverFloat2D.new()
	return _hover_float_body


func get_chain_body(segment_lengths: Array = [], topology: int = 0) -> RefCounted:
	if _chain_body == null:
		_chain_body = _MotionLib.ChainBody2D.new(segment_lengths, topology)
	return _chain_body


func get_ballistic_hop_body() -> RefCounted:
	if _ballistic_hop_body == null:
		_ballistic_hop_body = _MotionLib.BallisticHopBody2D.new()
	return _ballistic_hop_body


func get_organic_wave_body() -> RefCounted:
	if _organic_wave_body == null:
		_organic_wave_body = _MotionLib.OrganicWave2D.new()
	return _organic_wave_body


func get_orbit_path_body() -> RefCounted:
	if _orbit_path_body == null:
		_orbit_path_body = _MotionLib.OrbitPath2D.new()
	return _orbit_path_body


func get_signal_beacon() -> RefCounted:
	if _signal_beacon == null:
		_signal_beacon = _MotionLib.SignalBeacon2D.new()
	return _signal_beacon


func step_chassis(
	dt: float,
	world_xy: Vector2,
	hull_yaw_rad: float,
	height_fn: Callable = Callable(),
	longitudinal_accel: float = 0.0,
	fwd_speed: float = 0.0,
	yaw_rate_rad: float = 0.0,
	turret_part_id: String = ""
) -> Dictionary:
	var ch: RefCounted = get_chassis_body()
	ch.set("pos_xy", world_xy)
	ch.set("hull_yaw_rad", hull_yaw_rad)
	var res: Dictionary = ch.call("step", dt, height_fn, longitudinal_accel, fwd_speed, yaw_rate_rad)
	var stack_h: float = _effective_stack_h()
	var tilt_w: Vector2 = res["tilt_world_xy"]
	set_pose_layer("chassis", tilt_w * stack_h, 1.0, 0.0, 0.0, 1.0, false, false)
	var r_xy: Vector2 = res["rumble_world_xy"]
	var r_sq: float = float(res["rumble_squash_z"])
	if r_xy.length_squared() > 1e-8 or absf(r_sq - 1.0) > 1e-4:
		set_pose_layer("chassis_rumble", r_xy, r_sq, 0.0, 0.0, 1.0, false, true)
	var eff_tid: String = turret_part_id if not turret_part_id.is_empty() else find_part_id_by_motion("turret")
	if not eff_tid.is_empty():
		var gs: float = float(res["gyro_turret_scale"])
		if eff_tid != _last_gyro_turret_id or absf(gs - _last_gyro_turret_scale) > 1e-4:
			_last_gyro_turret_id = eff_tid
			_last_gyro_turret_scale = gs
			set_part_deform_scale(eff_tid, gs)
	return res


func step_turret(
	dt: float,
	target_world_yaw_rad: float,
	hull_yaw_rad: float,
	turret_part_id: String = ""
) -> float:
	var tc: RefCounted = get_turret_controller()
	var rel_yaw: float = float(tc.call("step", target_world_yaw_rad, hull_yaw_rad, dt))
	var eff_tid: String = turret_part_id if not turret_part_id.is_empty() else find_part_id_by_motion("turret")
	if not eff_tid.is_empty():
		_part_angles[eff_tid] = rel_yaw
		_mark_dirty()
	return rel_yaw


func fire_turret_with_recoil(
	turret_part_id: String = "",
	fire_group: String = "",
	recoil_impulse: float = 2.0,
	gun_elev_rad: float = 0.0
) -> Array[Dictionary]:
	var eff_tid: String = turret_part_id if not turret_part_id.is_empty() else find_part_id_by_motion("turret")
	var fired: Array[Dictionary] = trigger_fire(eff_tid, fire_group)
	if fired.is_empty() and not eff_tid.is_empty():
		for desc_id in _collect_part_descendants(eff_tid):
			if desc_id == eff_tid:
				continue
			var desc_fired: Array[Dictionary] = trigger_fire(desc_id, fire_group)
			if not desc_fired.is_empty():
				fired.append_array(desc_fired)
		if fired.is_empty() and turret_part_id.is_empty():
			fired = trigger_fire("", fire_group)
	var rel_yaw: float = 0.0
	if _turret_ctrl != null:
		rel_yaw = float(_turret_ctrl.get("rel_yaw_rad"))
	elif not eff_tid.is_empty() and _part_angles.has(eff_tid):
		rel_yaw = float(_part_angles[eff_tid])
	var ch: RefCounted = get_chassis_body()
	ch.call("apply_recoil_impulse", recoil_impulse, rel_yaw, gun_elev_rad)
	return fired


func step_distance_gait(
	dt: float,
	dist_moved_vox: float,
	clip_name: String = ""
) -> Dictionary:
	_external_clip_driver = true
	var eff_clip: String = clip_name if not clip_name.is_empty() else current_clip
	if not eff_clip.is_empty() and current_clip != eff_clip and _clips.has(eff_clip):
		current_clip = eff_clip
	var fc: int = 8
	var fps: float = 12.0
	if _clips.has(eff_clip):
		var cd: Dictionary = _clips[eff_clip]
		fc = maxi(1, int(cd.get("count", 8)))
		fps = maxf(0.1, float(cd.get("fps", 12.0)))
	var clip_dur: float = float(fc) / maxf(0.1, fps)
	var gait: RefCounted = get_distance_gait()
	var gs: float = get_clip_ground_speed(eff_clip)
	if gs > 0.0:
		gait.set("ground_speed_vox_s", gs)
		gait.set("stride_vox", maxf(1e-3, gs * clip_dur))
	var res: Dictionary = gait.call("step", dist_moved_vox, dt, fc, fps)
	_clip_time = float(res["clip_time"])
	var bob_px: float = float(res["bob_px"])
	var twist_r: float = float(res["twist_rad"])
	if bool(res["moving"]):
		set_pose_layer("gait", Vector2.ZERO, 1.0, twist_r, bob_px, 1.0, false, true)
	else:
		clear_pose_layer("gait")
	_mark_dirty()
	return res


func step_walker(
	dt: float,
	body_xy: Vector2,
	heading_rad: float,
	vel_xy: Vector2,
	height_fn: Callable = Callable(),
	leg_count: int = 4
) -> Dictionary:
	var wk: RefCounted = get_walker_body(leg_count)
	var res: Dictionary = wk.call("step", body_xy, heading_rad, vel_xy, dt, height_fn)
	var p_rad: float = float(res["pitch_rad"])
	var r_rad: float = float(res["roll_rad"])
	var fwd := Vector2(cos(heading_rad), sin(heading_rad))
	var rgt := Vector2(-fwd.y, fwd.x)
	var tilt_w: Vector2 = -fwd * sin(p_rad) + rgt * sin(r_rad)
	set_pose_layer("walker", tilt_w * _effective_stack_h(), float(res["stomp_squash_z"]), 0.0, 0.0, 1.0, false, false)
	var stomps: Array = res.get("stomp_events", [])
	if enable_dust_fx and not stomps.is_empty():
		emit_dust_puff(Vector2.ZERO, Color(0.72, 0.65, 0.52, 0.8), 2, 16.0, 0.28)
	return res


func step_fixed_wing(
	dt: float,
	vel_xy: Vector2,
	yaw_rate_rad: float,
	climb_rate_vox_s: float = 0.0,
	alt_vox_override: float = NAN
) -> Dictionary:
	var fw: RefCounted = get_fixed_wing_body()
	var res: Dictionary = fw.call("step", vel_xy, yaw_rate_rad, climb_rate_vox_s, dt)
	var p_rad: float = float(res["pitch_rad"])
	var r_rad: float = float(res["roll_rad"])
	var h_ang: float = float(res["heading_rad"])
	var fwd := Vector2(cos(h_ang), sin(h_ang))
	var rgt := Vector2(-fwd.y, fwd.x)
	var tilt_w: Vector2 = -fwd * sin(p_rad) + rgt * sin(r_rad)
	var layer_alt: float = alt_vox_override if is_finite(alt_vox_override) else 0.0
	set_pose_layer("fixed_wing", tilt_w * _effective_stack_h(), clampf(cos(p_rad) * cos(r_rad), 0.65, 1.0), 0.0, layer_alt, 1.0, false, false)
	return res


func step_rotor_blur(
	dt: float,
	target_rpm_norm: float,
	radius_px: float = 16.0,
	local_offset_px: Vector2 = Vector2.ZERO,
	blade_count: int = 2
) -> Dictionary:
	var rb: RefCounted = get_rotor_blur_state()
	var res: Dictionary = rb.call("step", target_rpm_norm, dt)
	set_rotor_blur_visual(float(res["blur_alpha"]), float(res["angle_rad"]), radius_px, local_offset_px, blade_count)
	return res


func step_hover_float(
	dt: float,
	speed_vox_s: float = 0.0,
	yaw_rate_rad: float = 0.0,
	longitudinal_accel: float = 0.0,
	heading_rad: float = 0.0
) -> Dictionary:
	var hf: RefCounted = get_hover_float_body()
	var res: Dictionary = hf.call("step", dt, speed_vox_s, yaw_rate_rad, longitudinal_accel)
	var p_rad: float = float(res["pitch_rad"])
	var r_rad: float = float(res["roll_rad"])
	var fwd := Vector2(cos(heading_rad), sin(heading_rad))
	var rgt := Vector2(-fwd.y, fwd.x)
	var tilt_w: Vector2 = -fwd * sin(p_rad) + rgt * sin(r_rad)
	set_pose_layer("hover_float", tilt_w * _effective_stack_h(), 1.0, 0.0, float(res["alt_offset_vox"]), 1.0, false, true)
	return res


func step_chain(
	dt: float,
	head_xy: Vector2,
	head_yaw_rad: float,
	air_force_xy: Vector2 = Vector2.ZERO,
	topology: int = 0
) -> Array[Dictionary]:
	var cb: RefCounted = get_chain_body()
	if int(cb.get("topology")) != topology:
		cb.set("topology", topology)
	return cb.call("step", head_xy, head_yaw_rad, dt, air_force_xy)


func step_ballistic_hop(dt: float, height_fn: Callable = Callable()) -> Dictionary:
	var bh: RefCounted = get_ballistic_hop_body()
	var res: Dictionary = bh.call("step", dt, height_fn)
	set_pose_layer("hop", Vector2.ZERO, float(res["squash_z"]), 0.0, float(res["alt_vox"]), float(res["xy_scale"]), false, false)
	if bool(res["landed"]) and enable_dust_fx:
		emit_dust_puff(Vector2.ZERO, Color(0.76, 0.67, 0.52, 0.85), 4, 24.0, 0.36)
	return res


func step_organic_wave(dt: float, speed_vox_s: float = 0.0) -> Dictionary:
	var ow: RefCounted = get_organic_wave_body()
	var res: Dictionary = ow.call("step", speed_vox_s, dt)
	var amp: float = float(res["wave_amp_xy"])
	deform_wave_amp_xy = Vector2(amp, amp * 0.35)
	deform_wave_freq = float(res["wave_freq"])
	deform_wave_phase = float(res["wave_phase"]) / TAU
	set_pose_layer("organic", Vector2.ZERO, float(res["squash_z"]), 0.0, 0.0, float(res["xy_scale"]), false, false)
	return res


func step_orbit_path(dt: float, parent_xy: Vector2) -> Dictionary:
	var op: RefCounted = get_orbit_path_body()
	var res: Dictionary = op.call("step", parent_xy, dt)
	set_pose_layer("orbit", Vector2.ZERO, 1.0, 0.0, float(res["alt_vox"]), 1.0, false, false)
	return res


func step_signal_beacon(
	dt: float,
	socket_id: String = "",
	emit_fx: bool = false,
	color: Color = Color(0.28, 0.90, 1.0, 1.0),
	arc_radius_px: float = 22.0
) -> Dictionary:
	var sb: RefCounted = get_signal_beacon()
	var res: Dictionary = sb.call("step", dt)
	var origin_local_px := Vector2.ZERO
	var found_sock: bool = false
	if not socket_id.is_empty():
		var sdict: Dictionary = get_socket_screen_pos(socket_id)
		if not sdict.is_empty():
			origin_local_px = (sdict["local_position"] as Vector2) / maxf(1.0, pixel_scale)
			found_sock = true
	if not found_sock:
		var zb: Vector2i = _compute_static_z_bounds(_parts)
		var pitch_rad_b: float = deg_to_rad(clampf(pitch_deg, 15.0, 80.0))
		var sq_s_b: float = clampf(squash_stretch, 0.5, 1.8)
		var native_eff_step_b: float = _resolve_world_dz_per_slice() * cos(pitch_rad_b) * restack_spacing * slice_spread * sq_s_b
		var lift_art_b: float = get_standalone_altitude_lift_px() / maxf(1.0, pixel_scale)
		origin_local_px = Vector2(0.0, -float(zb.y) * native_eff_step_b - lift_art_b)
	res["origin_local_px"] = origin_local_px
	if emit_fx:
		var pulses: Array = res.get("pulses", [])
		for p_v in pulses:
			var pd: Dictionary = p_v as Dictionary
			emit_signal_pulse(origin_local_px, float(pd.get("yaw_rad", 0.0)), arc_radius_px, color)
	return res


func trigger_hit_impact(
	dir_xy: Vector2 = Vector2.RIGHT,
	strength: float = 1.0,
	duration_sec: float = 0.22,
	flash_sec: float = 0.08,
	hitstop_sec: float = 0.0
) -> void:
	var safe_dir: Vector2 = _safe_finite_vec2(dir_xy, Vector2.RIGHT)
	var d_norm: Vector2 = safe_dir.normalized() if safe_dir.length_squared() > 1e-6 else Vector2.RIGHT
	var s: float = maxf(0.0, _safe_finite_float(strength, 1.0))
	var dur: float = maxf(0.05, _safe_finite_float(duration_sec, 0.22))
	var fl_s: float = maxf(0.0, _safe_finite_float(flash_sec, 0.0))
	var hs_s: float = maxf(0.0, _safe_finite_float(hitstop_sec, 0.0))
	configure_deform_spring(220.0, 14.0)
	trigger_deform_spring_impulse(Vector3(d_norm.x * 26.0 * s, d_norm.y * 26.0 * s, -2.4 * s))
	slice_hit_ripple(d_norm, 3.2 * s, 20.0, dur)
	if enable_dust_fx:
		emit_dust_puff(-d_norm * 2.0, Color(0.78, 0.70, 0.56, 0.85), 4, 22.0 * minf(2.0, s), 0.32)
	if fl_s > 0.0:
		trigger_hit_flash(fl_s)
	if hs_s > 0.0:
		if _deform_spring_active:
			var sp_pre: Vector3 = _deform_spring.step(0.025)
			set_pose_layer("deform_spring", Vector2(sp_pre.x, sp_pre.y), clampf(1.0 + sp_pre.z, 0.05, 3.0), 0.0, 0.0, 1.0, false, false)
		if _ripple_active:
			_ripple_elapsed = minf(_ripple_elapsed + 0.025, _ripple_duration * 0.99)
		trigger_hitstop(hs_s)
	_mark_dirty()
	_sync_process()


## Load an exported `<asset>_sheet.json` spritesheet + PNGs into a `SpriteFrames`
## completely outside the Godot editor (via `Image.load_from_file()` + `CanvasTexture`
## when `maps.normal` is present, requiring zero `.import` / `.ctex` files).
static func load_spritesheet_as_spriteframes(sheet_json_path: String) -> SpriteFrames:
	var sf := SpriteFrames.new()
	if sheet_json_path.is_empty() or not FileAccess.file_exists(sheet_json_path):
		push_error("SpriteStack2D.load_spritesheet_as_spriteframes: file not found: %s" % sheet_json_path)
		return sf

	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(sheet_json_path))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("SpriteStack2D.load_spritesheet_as_spriteframes: invalid JSON: %s" % sheet_json_path)
		return sf

	var meta: Dictionary = parsed
	var base_dir: String = sheet_json_path.get_base_dir()
	var maps_dict: Dictionary = meta.get("maps", {}) if typeof(meta.get("maps", {})) == TYPE_DICTIONARY else {}
	var diffuse_rel: String = str(meta.get("sheet_file", maps_dict.get("diffuse", "")))
	if diffuse_rel.is_empty():
		return sf

	var diffuse_img := Image.load_from_file(base_dir.path_join(diffuse_rel))
	if diffuse_img == null or diffuse_img.is_empty():
		push_error("SpriteStack2D.load_spritesheet_as_spriteframes: failed to load sheet image: %s" % diffuse_rel)
		return sf
	var diffuse_tex := ImageTexture.create_from_image(diffuse_img)

	var canvas_tex := CanvasTexture.new()
	canvas_tex.diffuse_texture = diffuse_tex
	canvas_tex.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	var normal_rel: Variant = maps_dict.get("normal", null)
	if normal_rel != null and not str(normal_rel).is_empty():
		var norm_path: String = base_dir.path_join(str(normal_rel))
		if FileAccess.file_exists(norm_path):
			var norm_img := Image.load_from_file(norm_path)
			if norm_img != null and not norm_img.is_empty():
				canvas_tex.normal_texture = ImageTexture.create_from_image(norm_img)
	var atlas_base_tex: Texture2D = canvas_tex

	var animations: Variant = meta.get("animations", {})
	if typeof(animations) != TYPE_DICTIONARY:
		return sf

	var anim_dict: Dictionary = animations
	var anim_names: Array = anim_dict.keys()
	anim_names.sort()
	for anim_key in anim_names:
		var anim_name := StringName(str(anim_key))
		var anim_spec_v: Variant = anim_dict[anim_key]
		if typeof(anim_spec_v) != TYPE_DICTIONARY:
			continue
		var anim_spec: Dictionary = anim_spec_v
		if not sf.has_animation(anim_name):
			sf.add_animation(anim_name)
		sf.set_animation_speed(anim_name, maxf(0.1, float(anim_spec.get("fps", 8.0))))
		sf.set_animation_loop(anim_name, bool(anim_spec.get("loop", true)))
		var frames_v: Variant = anim_spec.get("frames", [])
		if typeof(frames_v) != TYPE_ARRAY:
			continue
		for fr_v in (frames_v as Array):
			if typeof(fr_v) != TYPE_DICTIONARY:
				continue
			var fr: Dictionary = fr_v
			var atlas_tex := AtlasTexture.new()
			atlas_tex.atlas = atlas_base_tex
			atlas_tex.region = Rect2(
				float(fr.get("x", 0)),
				float(fr.get("y", 0)),
				float(fr.get("w", 1)),
				float(fr.get("h", 1))
			)
			sf.add_frame(anim_name, atlas_tex, 1.0)

	if sf.has_animation(&"default") and sf.get_frame_count(&"default") == 0 and not anim_names.is_empty():
		sf.remove_animation(&"default")

	return sf
