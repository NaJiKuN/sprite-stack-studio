# `SpriteStack2D`, `SpriteStackBatch2D` & `SpriteStackAngleCache2D` Mastery Card

Return to [SKILL.md](../SKILL.md). See also [terrain_canvas2d_api.md](./terrain_canvas2d_api.md) and [presenter_and_template2d.md](./presenter_and_template2d.md).

Sources of truth: `adapters/godot/SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`, `sprite_stack_fast.gdshader`, `sprite_stack.gdshader`.

---

## 1. Causal Model & Rendering Stack

- **6-Tier 2D Depth Stack:** `terrain (-2) < reflection (-1) < shadow (-1) < _fx_under_glow_rid (draw_index 90) < _fx_under_rid (draw_index 100) < unit (+0) < _fx_glow_rid (draw_index -10) < _fx_rid (+1)`. Behind-ink additive glow RIDs share lazily allocated instance `_fx_glow_mat` (`BLEND_MODE_ADD`), detached before `free_rid()` (`Leaked RIDs == 0`).
- **World-Space 5-Channel `Pose Layer Stack`:** Every motion controller (`buoyancy`, `chassis`, `recoil`, `burrow`, `jumpjet`, `impact`, `flexible`) writes a named layer in **world space** (`world_shear_xy`, `squash_z`, `twist_z`, `alt_vox`, `xy_scale`) rotated once by live `R(view_yaw)` on write and inside the `yaw_deg` setter — guaranteeing `360°` camera-orbit invariance without layer clobbering.
- **80% Gyro Turret Continuity:** `set_part_deform_scale(turret_id, 0.20)` inherits down to barrels and drives `part_deform_base_offset_xy = deform_shear_xy * (1.0 - p_scale) * u_base` from exact `(min_z, dyn_max_z)` so the turret ring never splits.
- **Modulation & Alpha Tag Parity:** `sprite_stack_fast.gdshader` encodes X-Ray (`tag_byte = 4`) and 5-bit unit IDs (`tag_byte >= 8`) in alpha with `blend_disabled`. `SpriteStackBatch2D` forwards RGB modulation while pinning unit alpha to `1.0` so tags stay intact.

## 2. `SpriteStack2D` (`extends Node2D`) — Key Exports & Methods

Constants & enum: `EPS = 1e-6`, `MAX_FX_SPECKS = 32`, `enum RenderMode { LEGACY_PER_SLICE = 0, SINGLE_QUAD_FAST = 1 }`.

| Category | Verified `@export` Properties (Defaults) |
| :--- | :--- |
| **Core Render** | `render_mode` (`0`, **set to `1`!**), `use_shared_outline_batch` (`false`, **set to `true`!**), `manifest_path`, `z_stride` (`1`), `self_shadow_strength` (`0.0`), `yaw_deg` (`35.0`), `pitch_deg` (`45.0`), `pixel_scale` (`2.0`), `z_scale` (`1.0`), `z_cutaway` (`-1`), `z_clip` (`1.0`), `clip_z_offset` (`0.0`), `altitude_vox` (`0.0`) |
| **Shading & Style** | `shadow_mode` (`0`), `dynamic_sun` (`true`), `sun_az_deg`, `sun_elev_deg`, `use_team_color`, `team_color`, `shading_bands` (`0`), `hue_shift_strength` (`0.0`), `vpl_light_steps` (`0`), `outline_mode` (`0`), `outline_color`, `curved_soft_ink` (`false`), `curved_soft_ink_strength` (`0.55`), `form_preserving_emissive` (`false`) |
| **FX, Cutout & Swap** | `auto_animate` (`true`), `current_clip`, `ghost_opacity` (`1.0`), `pusher_cutout_enabled`, `emissive_blink_period`, `palette_row_enabled`, `palette_row_index`, `fow_visible_in_explored`, `enable_muzzle_flash_fx`, `enable_dust_fx` |
| **Deform & Physics** | `deform_shear_xy`, `deform_twist_z`, `deform_squash_z` (`1.0`), `deform_wave_amp_xy`, `deform_wave_freq`, `buoyancy_enabled`, `buoyancy_radius`, `buoyancy_tilt`, `water_reflection_enabled`, `water_reflection_alpha`, `water_level_z`, `flexible_prop_enabled`, `flexible_stiffness`, `flexible_damping`, `flexible_max_bend_px`, `rotorcraft_enabled`, `pixel_snap_motion` (`true`) |

### Core Public Methods
- **Setup & Terrain Sync:** `load_manifest(path)`, `set_render_mode(mode)`, `set_terrain_binding(binding)`, `set_unit_world_pos(wpos)`, `set_unified_point_lights(count, pos_rad, col_int)`, `set_searchlights(count, origin_cone, target_range, col_int)`, `set_vpl_light_steps(steps)`, `get_effective_stack_height_vox()`, `get_root_part_id()`, `set_batch_id_encoding(encode_alpha, uid_5b)`, `set_external_batch_targets(outline_rid, shadow_rid, eff_scale, rebuild_standalone = true, reflection_rid = RID())`.
- **Parts, Clips & Sockets:** `set_part_visible(part_id, is_visible)`, `set_part_angle_deg(part_id, angle_deg)`, `clear_part_angle(part_id)`, `play_clip(clip_name, restart = false)`, `set_external_clip_driver(enabled)` / `is_external_clip_driver()`, `find_part_id_by_motion(motion_mode)`, `get_socket_screen_pos(socket_id)`, `attach_socket_decal(...)`, `detach_socket_decal(socket_id)`, `clear_socket_decals()`, `trigger_fire(part_id = "", fire_group = "")`, `set_pusher_world_pos(world_pos)`, `set_palette_rows_texture(tex, row_count = 0, col_count = 0)`.
- **Pose Stack, Gyro & Deform:** `set_pose_layer(tag, shear_xy, squash_z = 1.0, twist_z = 0.0, alt_vox = 0.0, xy_scale = 1.0, in_view_space = false, quantize_micro = false)`, `clear_pose_layer(tag)`, `clear_all_pose_layers()`, `get_pose_layer(tag)`, `set_part_deform_scale(part_id, scale)`, `set_part_follow_through(part_id, ...)`, `set_part_actuator(part_id, ...)`, `step_actuators(dt)`, `get_standalone_altitude_lift_px()`, `configure_deform_spring(k, c)`, `trigger_deform_spring_impulse(dv)`, `set_deform_spring_target(t)`, `reset_deform_spring()`, `static deform_point_3d(p, params)`, `static undeform_point_3d(p, params)`, `static load_spritesheet_as_spriteframes(sheet_json_path)` (wraps `NEAREST` `CanvasTexture`).
- **Physics & Motion Wrappers:** `step_buoyancy(...)`, `get_buoyancy_body()`, `get_buoyancy_heave_z()`, `step_flexible_prop(...)`, `step_rotorcraft(...)`, `step_chassis(...)`, `step_turret(...)`, `fire_turret_with_recoil(...)`, `step_distance_gait(...)`, `step_walker(...)`, `step_fixed_wing(...)`, `step_rotor_blur(...)`, `step_hover_float(...)`, `step_chain(...)`, `step_ballistic_hop(...)`, `step_organic_wave(...)`, `step_orbit_path(...)`, `step_signal_beacon(...)`, `trigger_hit_impact(...)`, `trigger_building_collapse(...)`.
- **VFX, Hit-Flash & Hitstop:** `play_vfx_tree(spec_or_preset, ...)`, `stop_vfx_tree(instance_id = -1, fade_out_s = -1.0)`, `get_active_vfx_count()`, `get_active_fx_count()`, `clear_fx()`, `trigger_hit_flash(duration_sec = 0.08, color = ...)`, `get_hit_flash_amount()`, `trigger_hitstop(duration_sec = 0.045)`, `is_in_hitstop()`, `step_fx_and_hit_state(delta)`, `slice_hit_ripple(...)`, `trigger_slice_scatter(...)`, `trigger_slice_build(...)`, `emit_dust_puff(...)`, `emit_muzzle_flash(...)`, `emit_rotor_dust_ring(...)`, `emit_shockwave_ring(...)`, `set_rotor_blur_visual(...)`, `emit_signal_pulse(...)`, `emit_contrail_dot(...)`.

## 3. `SpriteStackBatch2D` (`extends Node2D`) & `SpriteStackAngleCache2D`

### `SpriteStackBatch2D`
- **Exports:** `outline_mode` (`1`), `inner_outline_enabled` (`false`), `inner_outline_alpha` (`0.85`), `outline_color`, `default_pixel_scale` (`2.0`), `shadow_alpha` (`0.42`), `max_viewport_dim` (`2048`), `enable_frustum_culling` (`true`), `cull_margin_px` (`128.0`), `zoom_adaptive_z_stride` (`true`), `y_band_height` (`0`, set `48` for Y-band sorting).
- **Public Methods:** `set_terrain_binding(binding)`, `update_swarm_camera_and_sun(...)`, `set_unified_point_lights(count, pos_rad, col_int)`, `set_searchlights(count, origin_cone, target_range, col_int)`, `set_vpl_light_steps(steps)`, `register_swarm_asset(swarm_key, manifest_path, config = {})` (supports `flexible_foliage`, `max_bend_px`, `flex_gain`), `set_swarm_instances(swarm_key, instances)` (flags: `bit 0` X-Ray, `bit 1` `fow_visible_in_explored`, `bit 2` flexible GPU bend), `get_swarm_draw_call_count(swarm_key = "")`, `clear_swarm_batch(swarm_key = "")`.

### `SpriteStackAngleCache2D` (`extends Node2D`)
Lazy quantized-yaw 1-quad CPU LRU cache (`0` extra `SubViewport`s) for mobile/low-end targets.
- **Exports:** `steps` (`48`), `pitch_deg` (`45.0`), `z_scale` (`1.0`), `outline_mode` (`1`), `include_shadow` (`true`), `max_cached_angles` (`72`).
- **Methods:** `load_manifest(path)`, `quantize_angle_idx(yaw_deg)`, `get_angle_entry(yaw_deg)`, `prewarm_angles(count = -1)`, `apply_to_sprite(sprite, yaw_deg, pixel_scale = 2.0)`, `clear_cache()`, `get_stats()`.

## 4. Failure Modes -> Guard -> Gate

| Failure Mode | Exact Guard | Gate |
| :--- | :--- | :---: |
| Double-lift on terrain with `altitude_vox` | `get_standalone_altitude_lift_px()` returns `0.0` when terrain-bound | `G32-VK` |
| `deform_squash_z > 1.0` clips slices | Shader scans expanded output `z_out` (up to `512` steps); `||undeform(deform(p)) - p|| < 1e-5` | `G3` |
| `MultiMesh` flexible tree clips quad edge | Pad main + shadow swarm quads by `max_bend_px` (`0` when rigid) | `G31-VK` |
| `hit_flash` frozen by `auto_animate = false` | Call `step_fx_and_hit_state(delta)` in `_process()` & `step_simulation()`; hash `ceili(amt * 1000.0)` | `G33-VK` |
| `clip_z_offset` mismatches reflection/shadow | Wired identically across main, shadows, water reflection, quad bounds, sockets & LegacyPerSlice | `G36-VK` |
