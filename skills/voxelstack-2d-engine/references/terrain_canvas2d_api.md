# `VoxelTerrainCanvas2D` API Mastery Card (`1 DC`, `<= 256 KB` VRAM)

Return to [SKILL.md](../SKILL.md). See also [sprite_stack_and_batch_api.md](./sprite_stack_and_batch_api.md) and [vst2d_and_export.md](./vst2d_and_export.md).

Source of truth: `adapters/godot/VoxelTerrainCanvas2D.gd` (`extends Node2D`), `adapters/godot/voxel_terrain_canvas2d.gdshader`. In clean-room scripts, type as `Node2D` and load dynamically (never hardcode SDK `class_name` types).

---

## 1. Causal Model & Hard Resource Caps

- **Projection & Coordinate Space:** Terrain lives in Z-up VoxelStack world coordinates `(wx, wy, wz)`. `world_to_canvas_pos(world_vs)` rotates by `camera_yaw_deg`, foreshortens Y by `sin(pitch_deg)`, raises Z by `cos(pitch_deg)`, and scales by `pixel_scale`. Default `pitch_deg = 42.8°` matches Path A / Path B canonical isometric projection.
- **`129×129` VRAM Breakdown (`249,418 B <= 262,144 B`):** `height_wet` RGF (`133,128 B`) + `splat` RGBA8 `128×128` (`65,536 B`) + `scorch` R8 (`16,641 B`) + `fow` R8 (`16,641 B`) + packed 2-bit `tread` `256×256` (`16,384 B`) + P1 height pyramid (`1,088 B`). Lazy `128×8 RGBA16F` wake LUT allocates `+8,192 B` only while wake sources exist (`257,610 B <= 262,144 B`; freed via `clear_water_wakes(true)`).
- **Zero-VRAM Tactical Uniforms (`+0 DC`, `0 B` VRAM):** `u_point_lights[16]`, `u_searchlights[4]`, `u_tactical_waves[4]`, `u_tactical_rings[16]`, `vpl_light_steps`, and Air Field (`4` rotors, `8` blasts) share existing textures.
- **FoW-First & Single-Site Quantization:** `voxel_terrain_canvas2d.gdshader` hoists `fow_is_vis` *before* `WAVE_SONIC`/`WAVE_LASER` and lighting (zero shroud leak). Setting `vpl_light_steps >= 2` supersedes `shading_bands` Bayer dither so color ramps never double-band.

## 2. Constants & Exported Properties (`@export`)

| Group | Verified Constants / `@export` Properties (Defaults) |
| :--- | :--- |
| **Core Caps** | `Q10_SCALE = 1024`, `NO_WATER_Z = -900.0`, `VST2D_SCHEMA = "vst2d/1"`, `MAX_STATE_JSON_BYTES = 262144`, `MAX_CRATERS = 64`, `MAX_UNITS = 128`, `MAX_WORLD_COORD = 8192.0`, `MAX_Z_COORD = 512.0`, `MAX_POINT_LIGHTS = 16`, `MAX_TACTICAL_RINGS = 16`, `PYR_B1 = 8`, `PYR_B2 = 4`, `PYR_MARGIN = 0.05`, `BIOME_PRESETS` (`temperate`, `desert`, `arctic`, `archipelago`, `urban_ruins`) |
| **Camera & Voxel** | `camera_center_vs` (`ZERO`), `camera_yaw_deg` (`0.0`), `pitch_deg` (`42.8`, `15..80`), `pixel_scale` (`2.0`, `1..8`), `voxel_snap_xy` (`2.0`), `voxel_step_z` (`1.5`), `use_height_pyramid` (`true`) |
| **Lighting & Occlusion** | `sun_az_deg` (`315.0`), `sun_elev_deg` (`56.5`), `shadow_strength` (`0.56`), `shading_bands` (`5`), `hue_shift_strength` (`0.34`), `vpl_light_steps` (`0`, `0..32`), `unit_occlusion_enabled` (`true`), `unit_occlusion_alpha` (`0.28`) |
| **6-Layer Water (opt-in)** | `animate_water` (`true`), `water_enhanced` (`false`), `water_layers_mask` (`63`), `water_quantize_levels` (`8.0`), `caustics_strength` (`0.32`), `ripple_strength` (`0.55`), `shore_foam_rings` (`3.0`), `bed_refraction_strength` (`0.45`), `water_wave_amp` (`0.45`), `wake_trail_budget` (`64`), `wake_trail_spacing_vox` (`0.50`), `wake_trail_lifetime_sec` (`9.0`) |
| **Foliage & Air (opt-in)** | `grass_enhanced` (`false`), `grass_density` (`0.65`), `grass_blade_height_px` (`3.0`), `grass_bend_gain` (`1.0`), `wind_vec_xy` (`ZERO`), `wind_gust_strength` (`0.35`), `wind_gust_freq` (`0.65`), `animate_air_field` (`true`) |

## 3. Verified Public Methods

### Map, Coordinates, Craters & `vst2d/1` State
- `load_vsmap(path: String) -> Dictionary` / `load_vsmap_dict(data: Dictionary) -> Dictionary`
- `sample_height(wx: float, wy: float) -> float` / `is_flooded(wx: float, wy: float) -> bool`
- `carve_crater(world_xy: Vector2, radius_vox: float, depth_vox: float, rim_vox: float = 1.5) -> Dictionary` — updates heights, scorch, P1 pyramid blocks, and emits live blast shockwave.
- `world_to_canvas_pos(world_vs: Vector3) -> Vector2` / `canvas_to_world_pos(canvas_pos: Vector2) -> Vector3`
- `compute_unit_occlusion(world_vs: Vector3, unit_height_vox: float = 12.0) -> Dictionary`
- `export_scene_state_dict(units_meta: Array[Dictionary] = []) -> Dictionary` / `import_scene_state_dict(state: Dictionary, reload_map_if_needed: bool = true, base_dir: String = "") -> Dictionary` (atomic Phase 1 validate -> Phase 2 apply)
- `save_state_json(path: String, units_meta: Array[Dictionary] = []) -> Dictionary` / `load_state_json(path: String) -> Dictionary`
- `get_telemetry() -> Dictionary` (`draw_calls`, `vram_bytes`, `crater_count`, `grid_w`, `grid_h`, `biome`, `loaded`) / `get_pyramid_stats() -> Dictionary`

### Unified Lights, Sync & Tactical Layer (`FoW`, `tread`, `scorch`, `rings`)
- `set_point_lights(lights: Array)` / `clear_point_lights()` / `get_point_lights_packed() -> Dictionary` / `sync_point_lights_to_batch(batch_or_units: Variant)`
- `get_terrain_shader_binding() -> Dictionary` — zero-VRAM binding forwarded to `SpriteStack2D` & `SpriteStackBatch2D`.
- `sync_sprite_stack_units(units: Array[Dictionary], per_pixel_terrain_binding: bool = true) -> Array[Dictionary]` — entry dict supports optional `use_pose_alt: true`.
- `sync_batch_2d(batch: Node2D, units: Array = [], swarm_specs: Dictionary = {}) -> Dictionary` — single-call sync of terrain binding, point lights, searchlights, VPL steps, camera/sun, units + FoW, and swarms.
- `set_fow_enabled(enabled: bool)` / `is_fow_enabled() -> bool` / `clear_fow(initial_byte: int = 0)` / `reveal_fow_circle(world_xy: Vector2, radius_vox: float, visible_val: int = 255)` / `decay_fow_visible_to_explored(explored_val: int = 128)` / `get_fow_state(world_xy: Vector2) -> int` (`0`/`128`/`255`)
- `stamp_tread_mark(world_xy: Vector2, radius_vox: float = 3.0, strength: float = 0.75, skip_flooded: bool = false)` / `stamp_tread_segment(from_xy: Vector2, to_xy: Vector2, ...)` / `clear_tread_marks()`
- `stamp_scorch_mark(world_xy: Vector2, radius_vox: float = 10.0, strength: float = 0.75) -> bool` (dry-only, `+0 B` VRAM, survives `carve_crater`) / `clear_scorch_marks()`
- `flush_tactical_textures()` — batch-uploads dirty `fow_tex` and `tread_tex`.
- `set_tactical_rings(rings: Array)` / `clear_tactical_rings()`

### Water Wakes, Air Field, Searchlights & Tactical Waves
- **Water & Wakes:** `static compute_water_wave_offset(world_xy, time_sec, amp)`, `sample_water_wave_z(world_xy, time_sec = -1.0)`, `register_water_wake_source(id, world_xy, dir_xy, speed, half_len = 8.0, half_w = 4.0, reserved = false)`, `unregister_water_wake_source(id)`, `step_water_wakes(delta)`, `clear_water_wakes(release_gpu = false)`, `get_water_wake_stats()`, `static rank_water_wake_sources(...)`.
- **Air Field & Grass:** `static compute_rotor_ground_effect(alt_vox, ge_height_vox)`, `register_rotor_downwash_source(id, world_xy, alt_vox, strength, radius_vox = 42.0, ge_height_vox = 28.0, flutter_amp = 0.22)`, `register_brush_parting_source(id, world_xy, radius_vox = 10.0, strength = 2.4)` (`flutter_amp = 0.0`, `+0` uniforms), `unregister_rotor_downwash_source(id)`, `trigger_blast_shockwave(world_xy, power = 4.0, ...)`, `step_air_field(delta)`, `clear_air_field()`, `get_air_field_stats()`, `sample_air_force_xy(world_xy, time_sec = -1.0, phase_seed = 0.0)`.
- **Searchlights (`u_searchlights[4]`):** `set_searchlights(lights)`, `clear_searchlights()`, `get_searchlights()`, `set_searchlight_follow_target(id, target_xy)`, `step_searchlights(dt)`, `get_searchlights_packed()`, `sync_searchlights_to_batch(batch_or_units)`, `query_searchlight_reveal(world_xy, respect_fow = false)` (exact CPU mirror `{revealed, strength, light_ids}`).
- **Tactical Waves (`u_tactical_waves[4]`):** `trigger_sonic_wave(origin_xy, dir_xy, ...)`, `trigger_laser_beam(p0_xy, p1_xy, ...)`, `step_tactical_waves(dt)`, `clear_tactical_waves()`, `get_active_tactical_waves()`.

## 4. Failure Modes -> Guard -> Gate

| Failure Mode | Exact Guard | Gate |
| :--- | :--- | :---: |
| SceneTree `2x` double-step on wakes/air | Pass `step_simulation(delta, false)` in `_process(delta)` when terrain is in SceneTree | `G30` / `G31` |
| Rotor/blast hub `dist -> 0` NaN/spike | Smoothstep radial fade `smoothstep(0.0, 2.0, dist)` (rotor) / `1.5` (blast) | `G31-CPU` |
| Frame-1 edge clip under camera trauma | `_compute_visible_local_rect()` widens margin to `maxf(ps * 4.0, 24.0)` | `G33-VK` |
| `stamp_tread_mark()` mutating water | Pass `skip_flooded = true` on amphibious units; use `stamp_scorch_mark()` for dry burns | `G29` / `G33` |
| Shroud leaking sonic/laser silhouettes | FoW evaluated *before* waves & lighting; `vram_bytes <= 262144` & `draw_calls == 1` | `G36-VK` |
