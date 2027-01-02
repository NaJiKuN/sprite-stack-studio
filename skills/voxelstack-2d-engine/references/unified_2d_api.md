# Unified 2D GDScript API Reference

Every identifier below is verified directly against the live GDScript files in `adapters/godot/` (and installed into `addons/sprite_stack_2d/` and `template_2d/` by `cli.py install-sdk`). In clean-room or user scripts, type SDK nodes as `Node2D` / `Node` and load them dynamically rather than referencing `class_name` types.

See [SKILL.md](../SKILL.md) for the 4 footgun guards and architecture overview.

---

## 1. `VoxelTerrainCanvas2D` (`VoxelTerrainCanvas2D.gd`, `extends Node2D`)

Single-draw-call (`1 DC`) raymarched 2D voxel-like terrain with runtime craters, unified point lights, tactical layer (`fow_tex`, `tread_tex`, `u_tactical_rings[16]`), P1 conservative height pyramid, and atomic `vst2d/1` state serialization.

### Constants & Presets

| Constant | Value | Notes |
| :--- | :--- | :--- |
| `Q10_SCALE` | `1024` | Fixed-point scale for `vsmap/1` heights/cell size |
| `NO_WATER_Z` | `-900.0` | Sentinel when map has no water plane |
| `SHADER_PATH` | `"res://voxel_terrain_canvas2d.gdshader"` | Terrain raymarch shader |
| `VST2D_SCHEMA` | `"vst2d/1"` | Required schema tag for save/load |
| `MAX_STATE_JSON_BYTES` | `262144` | Hard cap (`256 KiB`) on `vst2d/1` JSON |
| `MAX_CRATERS` | `64` | Max recorded crater entries in state |
| `MAX_UNITS` | `128` | Max unit entries in state |
| `MAX_WORLD_COORD` | `8192.0` | Bound for XY coordinates (`[-8192..8192]`) |
| `MAX_Z_COORD` | `512.0` | Bound for Z coordinates (`[-512..512]`) |
| `MAX_CRATER_RADIUS_VOX` | `512.0` | Max crater / tactical ring radius |
| `MAX_CRATER_DEPTH_VOX` | `256.0` | Max crater depth |
| `MAX_CRATER_RIM_VOX` | `64.0` | Max crater rim height |
| `MAX_POINT_LIGHTS` | `16` | Shared terrain + unit/swarm light array cap |
| `MAX_POINT_LIGHT_RADIUS_VOX` | `512.0` | Max point light radius (`(0..512]`) |
| `MAX_POINT_LIGHT_INTENSITY` | `4.0` | Max point light intensity (`[0..4]`) |
| `MAX_TACTICAL_RINGS` | `16` | Vector tactical ring array cap |
| `MAX_RING_WIDTH_VOX` | `32.0` | Max ring stroke width (`(0..32]`) |
| `PYR_B1` / `PYR_B2` / `PYR_MARGIN` | `8` / `4` / `0.05` | P1 pyramid block sizes (`L1=8x8`, `L2=32x32` cells) & safety margin |
| `BIOME_PRESETS` | `Dictionary` | Keys: `temperate`, `desert`, `arctic`, `archipelago`, `urban_ruins` |

### Exported Properties (`@export`)

| Property | Type & Range | Default |
| :--- | :--- | :--- |
| `camera_center_vs` | `Vector2` | `Vector2.ZERO` |
| `camera_yaw_deg` | `float` (`0.0..360.0`, step `0.5`) | `0.0` |
| `pitch_deg` | `float` (`15.0..80.0`, step `0.5`) | `42.8` |
| `pixel_scale` | `float` (`1.0..8.0`, step `1.0`) | `2.0` |
| `voxel_snap_xy` | `float` (`0.5..8.0`, step `0.5`) | `2.0` |
| `voxel_step_z` | `float` (`0.5..8.0`, step `0.25`) | `1.5` |
| `sun_az_deg` | `float` (`0.0..360.0`, step `1.0`) | `315.0` |
| `sun_elev_deg` | `float` (`5.0..89.0`, step `1.0`) | `56.5` |
| `shadow_strength` | `float` (`0.0..1.0`, step `0.02`) | `0.56` |
| `shading_bands` | `int` (`0..8`) | `5` |
| `hue_shift_strength` | `float` (`0.0..1.0`, step `0.02`) | `0.34` |
| `animate_water` | `bool` | `true` |
| `unit_occlusion_enabled` | `bool` | `true` |
| `unit_occlusion_alpha` | `float` (`0.0..1.0`, step `0.01`) | `0.28` |
| `use_height_pyramid` | `bool` | `true` |
| `water_enhanced` | `bool` | `false` (`v1.6.4` opt-in 6-layer water) |
| `water_layers_mask` | `int` (`0..63`) | `63` (bit0 bed, bit1 caustics, bit2 wavelets, bit3 shore rings, bit4 sun glint, bit5 wakes) |
| `water_quantize_levels` | `float` (`0.0..16.0`, step `1.0`) | `8.0` |
| `caustics_strength` | `float` (`0.0..1.0`, step `0.02`) | `0.32` |
| `ripple_strength` | `float` (`0.0..1.0`, step `0.02`) | `0.55` |
| `shore_foam_rings` | `float` (`0.0..6.0`, step `0.5`) | `3.0` |
| `bed_refraction_strength` | `float` (`0.0..1.0`, step `0.02`) | `0.45` |
| `water_wave_amp` | `float` (`0.0..3.0`, step `0.05`) | `0.45` |
| `wake_trail_budget` | `int` (`20..128`) | `64` |
| `wake_trail_spacing_vox` | `float` (`0.20..1.0`, step `0.05`) | `0.50` |
| `wake_trail_lifetime_sec` | `float` (`1.0..20.0`, step `0.5`) | `9.0` |
| `grass_enhanced` | `bool` | `false` (`v1.6.5` opt-in interactive grass) |
| `grass_density` | `float` (`0.0..1.0`, step `0.02`) | `0.65` |
| `grass_blade_height_px` | `float` (`1.0..6.0`, step `0.25`) | `3.0` |
| `grass_bend_gain` | `float` (`0.0..3.0`, step `0.05`) | `1.0` |
| `wind_vec_xy` | `Vector2` (`[-12..12]` per axis) | `Vector2.ZERO` |
| `wind_gust_strength` | `float` (`0.0..3.0`, step `0.05`) | `0.35` |
| `wind_gust_freq` | `float` (`0.05..4.0`, step `0.05`) | `0.65` |
| `animate_air_field` | `bool` | `true` |
| `vpl_light_steps` | `int` (`0..32`) | `0` (`v1.7.0` chroma-preserving stepped lighting; `0` disabled, `>= 2` bypasses `shading_bands` Bayer dither) |

### Public Methods

**Map, Terrain, Camera & State (`vst2d/1`)**
- `load_vsmap(path: String) -> Dictionary` — loads a `.vsmap.json` from disk.
- `load_vsmap_dict(data: Dictionary) -> Dictionary` — returns `{ok, biome, grid_w, grid_h, vram_bytes, water_level_z}`.
- `sample_height(wx: float, wy: float) -> float`
- `is_flooded(wx: float, wy: float) -> bool`
- `carve_crater(world_xy: Vector2, radius_vox: float, depth_vox: float, rim_vox: float = 1.5) -> Dictionary` — mutates heights, scorch, and affected P1 pyramid blocks.
- `world_to_canvas_pos(world_vs: Vector3) -> Vector2`
- `canvas_to_world_pos(canvas_pos: Vector2) -> Vector3`
- `compute_unit_occlusion(world_vs: Vector3, unit_height_vox: float = 12.0) -> Dictionary`
- `export_scene_state_dict(units_meta: Array[Dictionary] = []) -> Dictionary` — omits `point_lights` when empty and `tactical` when FoW is off and no rings exist.
- `import_scene_state_dict(state: Dictionary, reload_map_if_needed: bool = true, base_dir: String = "") -> Dictionary` — atomic validation before mutation; returns `{ok, biome, map_path, crater_count, units, reloaded_map}`.
- `save_state_json(path: String, units_meta: Array[Dictionary] = []) -> Dictionary`
- `load_state_json(path: String) -> Dictionary`
- `get_telemetry() -> Dictionary` — returns `{draw_calls, child_count, vram_bytes, crater_count, grid_w, grid_h, biome, loaded}`.
- `get_pyramid_stats() -> Dictionary` — returns `{enabled, b1, b2, margin, l1_dims, l2_dims, l1_bytes, l2_bytes, total_bytes}`.

**Unified Lights, Sync & Tactical Layer**
- `set_point_lights(lights: Array) -> void` — entries: `{pos_vs: Vector3|[x,y,z], radius_vox: float, color: Color|[r,g,b], intensity: float}` (clamped/capped at `16`).
- `clear_point_lights() -> void`
- `get_point_lights_packed() -> Dictionary`
- `sync_point_lights_to_batch(batch_or_units: Variant) -> void`
- `get_terrain_shader_binding() -> Dictionary` — zero-VRAM binding dict (`enabled`, `heights_wet_tex`, `fow_tex`, `fow_enabled`, `map_min_xy`, `map_size_xy`, `grid_dims`, `cell_size_vox`, `z_min_vox`, `z_max_vox`, `voxel_step_z`, `water_level_z`, `cam_yaw_rad`, `xray_enabled`, `xray_color`, `conforming_shadows`, `terrain_pixel_scale`).
- `sync_sprite_stack_units(units: Array[Dictionary], per_pixel_terrain_binding: bool = true) -> Array[Dictionary]` — entry dict supports optional `use_pose_alt: true` (default `false`) to read vertical lift from `get_composed_pose()`.
- `sync_batch_2d(batch: Node2D, units: Array = [], swarm_specs: Dictionary = {}) -> Dictionary` — broadcasts terrain binding, point lights, camera/sun, unit sync + FoW visibility, and swarm instance transforms; returns `{ok, units, swarm_counts}`.
- `set_fow_enabled(enabled: bool) -> void` / `is_fow_enabled() -> bool`
- `clear_fow(initial_byte: int = 0) -> void`
- `reveal_fow_circle(world_xy: Vector2, radius_vox: float, visible_val: int = 255) -> void`
- `decay_fow_visible_to_explored(explored_val: int = 128) -> void`
- `get_fow_state(world_xy: Vector2) -> int` — `0` unexplored, `128` explored, `255` visible.
- `stamp_tread_mark(world_xy: Vector2, radius_vox: float = 3.0, strength: float = 0.75, skip_flooded: bool = false) -> void` — default behavior unchanged (`G29-CPU` compatible); set `skip_flooded = true` to avoid writing on flooded cells.
- `stamp_scorch_mark(world_xy: Vector2, radius_vox: float = 10.0, strength: float = 0.75) -> bool` (`v1.6.7`) — dry-only ground scorch written directly into existing `_scorch_buf`/`_scorch_tex` (`+0 B` VRAM, `249,418 B`), nearest-dry-vertex fallback for small radii (`r < 5.66` on `cs=8.0`), synchronous upload, survives `carve_crater`.
- `clear_scorch_marks() -> void` (`v1.6.7`)
- `_compute_visible_local_rect()` (`v1.6.7`) widens culling margin to `maxf(ps * 4.0, 24.0)` to prevent Frame-1 viewport-edge clipping under `Camera2D.offset` trauma kicks.
- `stamp_tread_segment(from_xy: Vector2, to_xy: Vector2, radius_vox: float = 3.0, strength: float = 0.75) -> void`
- `clear_tread_marks() -> void`
- `flush_tactical_textures() -> void` — uploads dirty `fow_tex` and `tread_tex` buffers to the GPU.
- `set_tactical_rings(rings: Array) -> void` — entries: `{pos_xy: Vector2|[x,y], radius_vox: float, width_vox: float = 1.5, color: Color|[r,g,b(,a)], dashed: bool = false}` (capped at `16`).
- `clear_tactical_rings() -> void`

**`v1.6.4` 6-Layer Pixel Water & Lazy Sailed-Path Turning Wakes**
- Wave sampler (3-harmonic, matches shader `eval_water_wave_z` verbatim): `static compute_water_wave_offset(world_xy: Vector2, time_sec: float, amp: float) -> float` and `sample_water_wave_z(world_xy: Vector2, time_sec: float = -1.0) -> float`.
- Lazy wake LUT: allocates a `128×8 RGBA16F` (`Image.FORMAT_RGBAH`) texture (`8,192 B` active / `0 B` idle when no wake sources are registered, keeping Track B `<= 262,144 B`). Constants: `WAKE_MAX_ACTIVE = 8`, `WAKE_RESERVED_SLOTS = 2`, `WAKE_MAX_TRAIL_PTS = 128`, `WAKE_FADE_SEC = 0.25`.
- Wake API:
  - `register_water_wake_source(id: String, world_xy: Vector2, dir_xy: Vector2, speed: float, half_len: float = 8.0, half_w: float = 4.0, reserved: bool = false) -> bool`
  - `unregister_water_wake_source(id: String) -> void` — fades out over `WAKE_FADE_SEC`.
  - `step_water_wakes(delta: float) -> void` — advances curved sailed-path trails, applies turn-flux boost, ranks top slots, and lazily uploads the GPU LUT.
  - `clear_water_wakes(release_gpu: bool = false) -> void` — clears sources; `release_gpu = true` frees the `8,192 B` texture back to `0 B`.
  - `static rank_water_wake_sources(sources: Array[Dictionary], cam_center_xy: Vector2, max_slots: int = 8, reserved_slots: int = 2) -> Array[Dictionary]` — permutation-invariant ranking.
- Optional `vst2d/1` `"water"` section: serialized when non-default; validated keys are `enhanced`, `layers_mask`, `quantize_levels`, `caustics_strength`, `ripple_strength`, `shore_foam_rings`, `bed_refraction_strength`, `wave_amp`, `trail_budget` (`WATER_STATE_KEYS`). Defaults omit `"water"` for byte-identical legacy `vst2d/1` exports.

**`v1.6.5` Unified Air Field & Interactive Pixel Grass (`0 B` extra VRAM, `+0 DC`)**
- Uniform-only air field (`AIR_MAX_ROTORS = 4`, `AIR_MAX_BLASTS = 8`, `AIR_BLAST_MAX_AGE_SEC = 8.0`, `AIR_BLAST_MIN_ENV = 0.01`): reuses existing `splat_tex` & `tread_tex` (`249,418 B` unchanged on `129×129`).
- Air-field API:
  - `static compute_rotor_ground_effect(alt_vox: float, ge_height_vox: float) -> float` — `1.0 / (1.0 + (alt / h)^2)` (`1.0` at `alt == 0`, strictly decreasing, NaN/Inf-guarded).
  - `register_rotor_downwash_source(id: String, world_xy: Vector2, alt_vox: float, strength: float, radius_vox: float = 42.0, ge_height_vox: float = 28.0, flutter_amp: float = 0.22) -> bool` — deterministic FNV-1a phase offset, top-4 `(-eff_strength, id)` ranking (permutation-invariant); `flutter_amp` packs into the existing unused `.w` slot of `u_rotor_rad_ge_ph[4]` (`0.22` default matches `v1.6.5`).
  - `register_brush_parting_source(id: String, world_xy: Vector2, radius_vox: float = 10.0, strength: float = 2.4) -> bool` — `v1.6.6` convenience wrapper (`alt = 0.0`, `ge_height = 28.0`, `flutter_amp = 0.0`) for smooth temporary grass & flexible bush parting behind ground units (`+0` uniforms, `+0 B` VRAM).
  - `unregister_rotor_downwash_source(id: String) -> void`
  - `trigger_blast_shockwave(world_xy: Vector2, power: float = 4.0, speed_vox_s: float = 95.0, ring_width_vox: float = 14.0, decay_rate: float = 1.65) -> bool` — cap `8`, FIFO eviction, also fired by live `carve_crater()`.
  - `step_air_field(delta: float) -> void` — clamps `dt` to `[0..0.25]`, expires faded blasts (`age > 8.0` or `exp(-age * decay) < 0.01`).
  - `clear_air_field() -> void` / `get_air_field_stats() -> Dictionary` / `sample_air_force_xy(world_xy: Vector2, time_sec: float = -1.0, phase_seed: float = 0.0) -> Vector2` (exact CPU mirror of shader `eval_air_force_xy`).
- Optional `vst2d/1` `"foliage"` section (7 validated keys in `FOLIAGE_STATE_KEYS`): `grass_enhanced`, `grass_density`, `grass_blade_height_px`, `grass_bend_gain`, `wind_vec_xy`, `wind_gust_strength`, `wind_gust_freq`. Omitted when all 7 match defaults; atomically validated on import (`Phase 1` reject before mutation, `Phase 2` reset + `clear_air_field()`).

**`v1.7.0` Unified Searchlights, FoW-Safe Tactical Waves & `vpl_light_steps` (`+0 DC`, `0 B` VRAM)**
- Searchlights (`MAX_SEARCHLIGHTS = 4`, modes `SEARCHLIGHT_STATIC = 0`, `SEARCHLIGHT_SWEEP = 1`, `SEARCHLIGHT_CIRCLE = 2`, `SEARCHLIGHT_FOLLOW = 3`, uniform `u_searchlights` block in shader):
  - `set_searchlights(lights: Array) -> void` / `clear_searchlights() -> void` / `get_searchlights() -> Array[Dictionary]`
  - `set_searchlight_follow_target(id: String, target_xy: Vector2) -> bool`
  - `step_searchlights(dt: float) -> void`
  - `get_searchlights_packed() -> Dictionary` / `sync_searchlights_to_batch(batch_or_units: Variant) -> void`
  - `query_searchlight_reveal(world_xy: Vector2, respect_fow: bool = false) -> Dictionary` — exact CPU mirror returning `{revealed, strength, light_ids}`.
- Tactical ground waves (`MAX_TACTICAL_WAVES = 4`, gated strictly on `fow_is_vis` in shader for zero shroud/explored leak):
  - `trigger_sonic_wave(origin_xy: Vector2, dir_xy: Vector2, speed_vox_s: float = 140.0, max_range_vox: float = 180.0, half_width_vox: float = 14.0, refract_amp_vox: float = 5.0, color: Color = Color(0.55, 0.92, 1.0)) -> String`
  - `trigger_laser_beam(p0_xy: Vector2, p1_xy: Vector2, duration_s: float = 0.35, core_w: float = 1.8, halo_w: float = 5.5, color: Color = Color(1.0, 0.22, 0.18)) -> String`
  - `step_tactical_waves(dt: float) -> void` / `clear_tactical_waves() -> void` / `get_active_tactical_waves() -> Array[Dictionary]`
- Chroma-preserving stepped lighting: `vpl_light_steps` (`0..32`, omitted from `vst2d/1` `"lighting"` when `0`); optional top-level `vst2d/1` `"searchlights"` omitted when empty.

---

## 2. `SpriteStack2D` (`SpriteStack2D.gd`, `extends Node2D`)

Articulated Path A sprite-stack unit renderer. Uses `sprite_stack_fast.gdshader` in `SINGLE_QUAD_FAST` (`1`) mode.

### Constants & Enums

- `EPS: float = 1e-6`
- `MAX_FX_SPECKS: int = 32`
- `enum RenderMode { LEGACY_PER_SLICE = 0, SINGLE_QUAD_FAST = 1 }`

### Key Exported Properties (`@export`)

| Property | Default | Notes |
| :--- | :--- | :--- |
| `render_mode` | `RenderMode.LEGACY_PER_SLICE` (`0`) | **Must set to `SINGLE_QUAD_FAST` (`1`)** for unified 2D parity |
| `use_shared_outline_batch` | `false` | **Must set to `true`** when managed by `SpriteStackBatch2D` |
| `manifest_path` | `""` | Path to Path A `metadata.json` |
| `z_stride` | `1` (`1..8`) | Slice stepping for distant LOD |
| `self_shadow_strength` | `0.0` (`0..1`) | Baked-free self-shadowing intensity |
| `yaw_deg` / `pitch_deg` / `pixel_scale` | `35.0` / `45.0` / `2.0` | Camera projection (rotate unit via `set_part_angle_deg` instead of `yaw_deg`) |
| `z_scale` / `restack_spacing` / `slice_spread` | `1.0` / `1.0` / `1.0` | Vertical scaling and explosion/restack spread |
| `z_cutaway` / `z_clip` | `-1` / `1.0` | Cutaway slice index and normalized clip `[0..1]` |
| `shadow_mode` / `shadow_color` | `0` (`Projected`) / `Color(0,0,0,0.42)` | `0=Projected`, `1=Oval`, `2=Off` |
| `dynamic_sun` / `sun_az_deg` / `sun_elev_deg` | `true` / `45.0` / `55.0` | Sun vector |
| `use_team_color` / `team_color` | `false` / `Color(0.18,0.77,0.84,1)` | Team recolor mask |
| `auto_animate` / `current_clip` | `true` / `""` | Animation playback |
| `turret_angle_deg` | `0.0` (`-180..180`) | Legacy turret yaw shortcut |
| `palette_lock_override` / `shading_bands` / `hue_shift_strength` | `false` / `0` / `0.0` | Quantized cel/hue ramp controls |
| `outline_mode` / `outline_color` | `0` (`Off`) / `Color(0.043,0.055,0.078,1)` | `0=Off`, `1=4-Neighbor`, `2=8-Neighbor` |
| `yaw_snap_steps` | `0` (`0..128`) | Quantize yaw angle when `> 0` |
| `slice_shear_xy` / `squash_stretch` | `Vector2.ZERO` / `1.0` | Kinetic tilt/squash |
| `phase_lag_wave` / `phase_lag_amp` / `phase_lag_freq` | `false` / `0.0` / `2.5` | Secondary motion wave |
| `ghost_opacity` | `1.0` (`0..1`) | Screen-door Bayer dissolve (`< 0.999` triggers X-Ray tag `4`) |
| `pusher_cutout_enabled` / `pusher_local_px` / `pusher_body_half_xy` / `pusher_body_up` | `false` / `ZERO` / `(11,20)` / `15.0` | Occluding-foliage cutout capsule |
| `emissive_blink_period` / `emissive_blink_duty` / `emissive_blink_phase` | `0.0` / `0.5` / `0.0` | Shader emissive blink |
| `palette_row_enabled` / `palette_row_index` | `false` / `0` (`0..63`) | Palette-row swap (`0` atlas duplication) |
| `terrain_occlude_z_vox` / `terrain_occlusion_alpha` | `0.0` / `0.28` | Terrain occlusion fallback Z & alpha |
| `fow_visible_in_explored` | `false` | Keep visible in explored FoW state (`1`) |
| `enable_muzzle_flash_fx` / `enable_dust_fx` | `true` / `true` | Built-in micro FX emitters |
| `deform_shear_xy` / `deform_twist_z` / `deform_squash_z` | `ZERO` / `0.0` / `1.0` | Opt-in inverse deformation (`deform_squash_z` in `0.05..3.0`, `deform_twist_z` in `-π..π`) |
| `deform_wave_amp_xy` / `deform_wave_freq` / `deform_wave_phase` / `deform_wave_anchor_z` | `ZERO` / `1.0` / `0.0` / `0.0` | Analytical wave sway (`freq` `0..16`, `anchor_z` `0..0.99`) |
| `curved_soft_ink` / `curved_soft_ink_strength` | `false` / `0.55` | Softens shading jumps on curved interiors (`0 px` change on axis-aligned cubes; preserves `1 px` outer silhouette) |
| `form_preserving_emissive` | `false` | Keeps `ndotl`/rim 3D shading under emissive boost with soft `max-channel` clamp |
| `buoyancy_enabled` / `buoyancy_radius` / `buoyancy_tilt` / `buoyancy_ease` | `false` / `8.0` / `1.0` / `6.0` | `v1.6.4` 4-point `BuoyancyBody2D` wave heave/pitch/roll |
| `buoyancy_bank_gain` / `buoyancy_bow_rise_gain` / `buoyancy_wave_amp` | `0.25` / `0.12` / `0.45` | Turn bank, bow rise & local fallback wave amplitude |
| `water_reflection_enabled` / `water_reflection_alpha` / `water_reflection_ripple_px` | `false` / `0.48` / `1.8` | `v1.6.4` wet-clipped inverted `mirror_z` reflection pass |
| `water_level_z` / `water_hull_occlude_strength` | `0.0` / `0.40` | Standalone reflection plane Z & hull occlusion dimming (`0.0..0.85`) |
| `flexible_prop_enabled` / `flexible_stiffness` / `flexible_damping` | `false` / `32.0` / `6.5` | `v1.6.5` `FlexiblePropBody2D` spring-damper prop sway (`stiffness` `1..200`, `damping` `0.1..40`) |
| `flexible_max_bend_px` / `flexible_force_gain` | `10.0` / `1.0` | Radial clamp (`0..48 px`) & air-force multiplier (`0..6`) |
| `rotorcraft_enabled` | `false` | `v1.6.5` `RotorcraftBody2D` coupled pitch/roll & downwash/wake integration |
| `pixel_snap_motion` | `true` | `v1.6.6` snap `quantize_micro = true` pose layers to art-pixel steps (`pixel_snap_step = 0.5`, range `0.05..4.0`) |
| `altitude_vox` | `0.0` | `v1.6.6` standalone vertical lift (`0.0` when terrain-bound; lifts stack & offsets flat shadow) |
| `clip_z_offset` | `0.0` (`0.0..128.0`, step `0.25`) | `v1.7.0` ground-plane slice clip wired across main, shadows, water reflection, quad bounds, sockets & `LegacyPerSlice` |
| `vpl_light_steps` | `0` (`0..32`) | `v1.7.0` chroma-preserving stepped lighting on `SINGLE_QUAD_FAST` (`0` disabled) |

### Public Methods

- `load_manifest(path: String) -> Error`
- `set_render_mode(mode: int) -> void`
- `set_terrain_binding(binding: Dictionary) -> void`
- `set_unit_world_pos(wpos: Vector3) -> void`
- `set_unified_point_lights(count: int, pos_rad: PackedVector4Array, col_int: PackedVector4Array) -> void`
- `set_searchlights(count: int, origin_cone: PackedVector4Array, target_range: PackedVector4Array, col_int: PackedVector4Array) -> void` (`v1.7.0`)
- `set_vpl_light_steps(steps: int) -> void` (`v1.7.0`, clamps `0..32`)
- `get_effective_stack_height_vox() -> float` (`v1.7.0`, returns effective stack height for burrow calibration)
- `get_root_part_id() -> String`
- `set_batch_id_encoding(encode_alpha: bool, uid_5b: int) -> void`
- `set_external_batch_targets(outline_rid: RID, shadow_rid: RID, eff_scale: float, rebuild_standalone: bool = true) -> void`
- `set_part_visible(part_id: String, is_visible: bool) -> void`
- `set_part_angle_deg(part_id: String, angle_deg: float) -> void`
- `clear_part_angle(part_id: String) -> void`
- `play_clip(clip_name: String, restart: bool = false) -> void`
- `slice_hit_ripple(dir_xy: Vector2 = Vector2.RIGHT, amp: float = 4.0, freq: float = 18.0, duration_sec: float = 0.32) -> void`
- `trigger_slice_scatter(impulse: float = 42.0, gravity: float = 140.0, seed_val: int = 1) -> void` / `reset_slice_scatter() -> void`
- `trigger_slice_build(duration_sec: float = 0.85, drop_height_px: float = 42.0, twist_rad: float = 0.65) -> void` / `reset_slice_build() -> void`
- `apply_velocity_tilt(...) -> void`
- `emit_dust_puff(...) -> void` / `emit_muzzle_flash(...) -> void`
- `get_active_fx_count() -> int` / `clear_fx() -> void`
- `set_pusher_world_pos(world_pos: Vector2) -> void`
- `set_palette_rows_texture(tex: Texture2D, row_count: int = 0, col_count: int = 0) -> void`
- `attach_socket_decal(...) -> void` / `detach_socket_decal(socket_id: String) -> void` / `clear_socket_decals() -> void`
- `compute_shadow_throw_vector() -> Dictionary`
- `get_socket_screen_pos(socket_id: String) -> Dictionary`
- `trigger_fire(part_id: String = "", fire_group: String = "") -> Array[Dictionary]`
- `configure_deform_spring(stiffness: float, damping: float) -> void` / `trigger_deform_spring_impulse(dv: Vector3) -> void` / `set_deform_spring_target(t: Vector3) -> void` / `reset_deform_spring() -> void` — drives `deform_shear_xy` and `deform_squash_z` via inner class `SpringVec3` (`ceil(dt * 240)` semi-implicit Euler sub-steps, auto-sleeps when settled).
- `static deform_point_3d(p: Vector3, params: Dictionary) -> Vector3` / `static undeform_point_3d(p: Vector3, params: Dictionary) -> Vector3`
- `static compute_quad_bounds_for_part(...)`
- `static load_spritesheet_as_spriteframes(sheet_json_path: String) -> SpriteFrames`
- **`v1.6.4` Buoyancy & Wet-Clipped `mirror_z` Reflections:**
  - `step_buoyancy(dt: float, world_xy: Vector2, heading_rad: float, terrain_node: Node = null, forward_speed_norm: float = 0.0, yaw_rate_rad: float = 0.0, time_sec: float = -1.0) -> Dictionary` — inner class `BuoyancyBody2D` samples bow/rear/left/right heights (falling back to `sample_default_water_wave_z`), eases heave/pitch/roll, and drives analytical `deform_shear_xy` + `deform_squash_z` (`+0 DC`, clamped `0.65..1.0`).
  - `get_buoyancy_body() -> BuoyancyBody2D` / `get_buoyancy_heave_z() -> float`
  - Reflections render an inverted `mirror_z` pass (higher Z drawn first so the hull sits cleanly on top) clipped strictly to wet pixels (`0` dry-land leak), inside a lazy `_ReflectionGroup` (standalone) or `_BatchReflectionGroup` (`SpriteStackBatch2D`) placed at `z_index = -1` strictly behind shadows and units.
  - `set_external_batch_targets(outline_rid: RID, shadow_rid: RID, eff_scale: float, rebuild_standalone: bool = true, reflection_rid: RID = RID()) -> void`
- **`v1.6.5` `FlexiblePropBody2D`, `RotorcraftBody2D` & Ramp-Quantized `_fx_rid` Rings:**
  - Inner class `FlexiblePropBody2D` (`get_flexible_prop_body()`, `reset_flexible_prop()`, `step_flexible_prop(dt, world_xy, terrain_node = null, time_sec = -1.0, phase_seed = 0.0) -> Dictionary`): NaN/Inf-guarded, `<= 0.02s` substepped spring-damper (with extra `0.5 / c` cap when `damping > 25.0`), perpendicular flutter, radial clamp, and un-squashed `view_yaw`-plane `deform_shear_xy`.
  - Inner class `RotorcraftBody2D` (`get_rotorcraft_body()`, `reset_rotorcraft()`, `step_rotorcraft(dt, target_vel_xy, target_alt_vox, terrain_node = null, rotor_id = "") -> Dictionary`): coupled pitch/roll (`-a_fwd * air_k`, `+a_rgt * air_k`), skid lock at `alt = 0`, downwash registration + low-hover flooded-water wake register/unregister with `WeakRef` cleanup on `_exit_tree()` and `NOTIFICATION_PREDELETE`, and static `audit_kinematics(...)` checking NaN/Inf, negative altitude, max tilt/speed, ground tilt, and accel spikes.
  - Ramp-quantized `_fx_rid` rings (`MAX_FX_SPECKS = 32`, 1 px dark outline, zero batch-ID viewport pollution): `emit_rotor_dust_ring(local_offset_px = ZERO, radius_px = 14.0, ramp_colors = ..., count = 8, speed_px = 28.0, life_sec = 0.45) -> int` and `emit_shockwave_ring(local_offset_px = ZERO, max_radius_px = 36.0, ramp_colors = ..., life_sec = 0.38) -> int`.
- **`v1.6.6` 5-Channel World-Space Pose Stack, Gyro Turret, Altitude, Actuators & Motion Wrappers:**
  - **5-channel Pose Stack:** `set_pose_layer(tag, shear_xy, squash_z = 1.0, twist_z = 0.0, alt_vox = 0.0, xy_scale = 1.0, in_view_space = false, quantize_micro = false)`, `clear_pose_layer(tag)`, `clear_all_pose_layers()`, `get_pose_layer(tag)`. Stores `world_shear_xy` per layer and rotates the sum through live `R(view_yaw)` on layer writes and inside the `yaw_deg` setter (`360°` orbit invariance on sleeping tilted tanks). `xy_scale` preserves volume cleanly without mutating legacy `squash_stretch`.
  - **Dirty pose hashing (`_compute_pose_sig`):** hashes `altitude_vox`, `_pose_alt_vox`, `pixel_snap_motion`, `pixel_snap_step`, `_pose_xy_scale`, `_collapse_active`, `_collapse_elapsed`, `_part_deform_scales`, `_part_follow_through_yaws`, and `_part_actuator_states` so updates never stall behind a stale cached pose.
  - **80% gyro turret & ring continuity:** `set_part_deform_scale(part_id, scale)` (e.g., `0.20` turret vs `1.0` hull, inherited by descendants) drives shader uniforms `part_deform_scale` and `part_deform_base_offset_xy = deform_shear_xy * (1.0 - p_scale) * u_base` (computed from the exact `(min_z, dyn_max_z)` sent to the shader) for exact zero-gap continuity at the turret ring.
  - **Standalone `altitude_vox` lift & `@socket` sync:** `get_standalone_altitude_lift_px() -> float` returns `0.0` when terrain-bound (`_terrain_binding_enabled`), preventing double-lift; otherwise offsets `_outline_sprite.position.y`, `_stack_root_rid`, `SpriteStackBatch2D` instance transform (`-lift_px`), and flat shadow projection (`+altitude_vox * shadow_k`). `get_socket_screen_pos()` / `_sync_socket_decals()` / `trigger_fire()` sync with parent deform offset/shear, squash, and standalone lift.
  - **Static `"piston"` envelope & `"scan_pause"`:** `"piston"` parts pad `min_z`/`dyn_max_z` to their static max stroke envelope (`base_z ± ceil(stroke_px)`) so neighboring `u_def` never wobbles and top slices never clip. `"scan_pause"` pauses turret/dish sweeps smoothly.
  - **Follow-through, `Actuator2D` & collapse:** `set_part_follow_through(part_id, freq = 4.5, damp = 0.55, max_lag_deg = 22.0)`, `set_part_actuator(part_id, target_01, delta_xyz = ZERO, delta_yaw_deg = 0.0, freq = 2.5, damp = 0.85)`, `step_actuators(dt)`, and `trigger_building_collapse(duration_sec = 0.85, lateral_shift_px = 5.0, terrain_node = null)` (vertical compression, lateral slip, ground dust, optional blast shockwave).
  - **Clip driver, auto-discovery & live wrappers:** `set_external_clip_driver(enabled)` / `is_external_clip_driver()` (guards `_clip_time += delta` against double-stepping), `find_part_id_by_motion(motion_mode)` (matches `"turret"`/`"sweep"`/`"scan_pause"`), `step_chassis(...)`, `step_turret(...)`, `fire_turret_with_recoil(...)`, `step_distance_gait(...)`, `step_walker(...)`, `step_fixed_wing(...)`, `step_rotor_blur(...)`, `step_hover_float(...)`, `step_chain(...)`, `step_ballistic_hop(...)`, `step_organic_wave(...)`, `step_orbit_path(...)`, `step_signal_beacon(...)` (stack-apex fallback when socket absent), and `trigger_hit_impact(...)`.
  - **Pixel FX (`_fx_rid`):** `set_rotor_blur_visual(blur_alpha, angle_rad, radius_px, local_offset_px, blade_count = 2)`, `emit_signal_pulse(local_offset_px, dir_yaw_rad, max_radius_px, color, ...)`, and `emit_contrail_dot(local_offset_px, color, ...)` (`clear_fx()` resets all).
- **`v1.6.7` Declarative `vsvfx/1` Player, Dual-Layer `_fx_under_rid` & Hit-Flash / Hitstop:**
  - `play_vfx_tree(spec_or_preset: Variant, origin_or_socket: Variant = "", terrain_node: Node = null, camera_rig: Node = null, yaw_rad: float = 0.0, light_callback: Callable = Callable(), world_pos_override: Variant = null, apply_self_game_feel: bool = true) -> Dictionary` — validates/compiles via `SpriteStackVfx2D`, fires `start_s == 0.0` triggers synchronously (`shockwave`, dry `decal_scorch` via `stamp_scorch_mark()`, `light_pulse`, `game_feel`, `camera_rig.add_trauma_kick()`), suppresses visual FX/lights/scorch under `FoW < 2`, and uses unit-local delta `(terrain.world_to_canvas_pos(Vector3(w.x, w.y, surf_z)) - terrain.world_to_canvas_pos(_unit_world_pos)) / ps` for airborne ground projection.
  - **6-tier depth stack (`_fx_under_rid` vs `_fx_rid`):** `terrain (-2) < reflection (-1) < shadow (-1) < _fx_under_rid (under_z, draw_index = 100) < unit (+0) < _fx_rid (+1)`. `under_z` is `(-1 - z_index)` when batched under `_external_outline_parent_rid`, else `-1` (`z_as_relative_to_parent = true`).
  - **Dual-shader Hit-Flash & Local Hitstop:** `trigger_hit_flash(duration_sec = 0.08, color = Color(1.0, 0.97, 0.90, 1.0))`, `get_hit_flash_amount() -> float`, `trigger_hitstop(duration_sec = 0.045)`, `is_in_hitstop() -> bool`, and `step_fx_and_hit_state(delta: float)` (called from `_process()` and `Game2DController.step_simulation()` under `if step_wakes:`). Writes `hit_flash_amount`/`hit_flash_rgb` via `_sync_hit_flash_uniforms()` exclusively to per-part `fast_material` & `material` (never shared outline/shadow/reflection), hashes `(_hit_flash_amount > 0.0001)` + `ceili(_hit_flash_amount * 1000.0)` in `_compute_pose_sig()`, and pre-steps `_deform_spring`/`_ripple_elapsed` by `0.025 s` before freezing when `hitstop_sec > 0.0`. Both shaders inject hit-flash after unified lighting and before X-Ray / FoW / alpha tags.
  - `get_active_vfx_count() -> int` (`get_active_fx_count()` sums specks, VFX instances, and active rotor blur).
- **`v1.6.8` PixelFX Craft Upgrades (Behind-Ink Glow, `Bayer 4×4`, Loops, Zero-Lag `act` & `NEAREST` `SpriteFrames`):**
  - **Behind-ink dual lazy additive glow RIDs:** `_fx_glow_rid` (`over_z`, `draw_index = -10` strictly behind `_fx_rid` at `0`) and `_fx_under_glow_rid` (`under_z`, `draw_index = 90` strictly behind `_fx_under_rid` at `100`), sharing lazily allocated instance `var _fx_glow_mat: CanvasItemMaterial = null` (`BLEND_MODE_ADD`, zero `static var`s). Detached via `canvas_item_set_material(rid, RID())` before `free_rid()` and nulling in both `_exit_tree()` and `_free_render_rids()`. Zero ground-glow bleed onto units, zero `#0b0f14` ink washout, `+0 B` VRAM, `Leaked RIDs == 0`.
  - **Pre-dither exterior `Bayer 4×4` & rect budget:** computes 4 exterior 1-art-px outline strips before Bayer gating (never fills an interior `(sz+2)×(sz+2)` rect), gates legacy `alpha < 0.30` cull to `fade_mode == "alpha"`, uses stable `(pi & 3, (pi >> 2) & 3)` for `1×1` specks, caps `flash` Bayer subdivision to `r_art <= 24`, enforces `MAX_BAYER_RECTS_PER_UNIT = 2048` (with fast-paths `>= 15.5/16` and `<= 0.5/16`), preserves signed `arc` spread reflection (`det = sx * sy`), and applies single-pass half-up `"shrink"`.
  - **Loop handle & `stop_vfx_tree()`:** `play_vfx_tree()` returns `"instance_id"` and `"loop"` alongside existing keys; `stop_vfx_tree(instance_id: int = -1, fade_out_s: float = -1.0) -> int` fades/stops matching instances, prunes finished entries immediately, re-renders FX specks, and calls `_sync_process()`.
  - **Zero-lag `act_hit` hitstop & `FoW` guard:** `_dispatch_vfx_events()` handles `kind == "game_feel" or kind == "act_hit"` strictly inside `if not fow_blocked:`; `_process(delta)` checks `hitstop_started` right after `step_fx_and_hit_state(delta)` to freeze the impact frame immediately (zero 1-frame overshoot); `trigger_hit_flash()` preserves `maxf(_hit_flash_timer, dur)` on overlapping hits.
  - **`NEAREST` `CanvasTexture` `SpriteFrames`:** `load_spritesheet_as_spriteframes()` always wraps `diffuse_tex` in a `CanvasTexture` with `texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST` (attaching `normal_texture` when present) so transparent VFX sheets never smear in default-`LINEAR` Godot projects.

### `v1.6.2` Pitfalls & Negative Controls (`G1–G3`)

- **Closed-form inverse deformation (`G3`):** Keep `deform_*` at neutral defaults (`has_deform == false`) when unused so `static_ray` and Z-run skip run at zero extra cost. When active, `sprite_stack_fast.gdshader` scans expanded output slices `z_out` (up to `512` steps, preventing `deform_squash_z > 1.0` clipping/Venetian blinds), normalizes `u` across the whole unit `(min_z..dyn_max_z)`, and applies `undeform_unit_xy` before subtracting `part_rx_ry` in main + both shadow passes (`use_conforming_shadow`, `shadow_only_pass`). Round-trip `||undeform_point_3d(deform_point_3d(p)) - p|| < 1e-5`.
- **`curved_soft_ink` ordering:** Applied strictly after `ndotl` and self-shadowing, and *before* `shading_bands`, `Oklab ΔL=0`, and `palette_lock_enabled`. Always preserves the `1 px` outer silhouette and `SpriteStackBatch2D` alpha tags.
- **Low-angle gaps (`G1`) & sub-half-pixel crawl (`G2`):** At shallow elevation (`14°`), `sub_draws = 1` opens slicing gaps (`gap > 0.15`); use `recommended_sub_draws` from `look-round` / `audit_stack_angles(..., low_angle_deg=14.0)`. Keep integer-snapped projection enabled to guarantee `< 0.5 px` crawl under camera panning.

---

## 3. `SpriteStackBatch2D` (`SpriteStackBatch2D.gd`, `extends Node2D`)

Shared offscreen outline/shadow compositor and Y-banded `MultiMeshInstance2D` swarm manager (recycles idle bands via `free_pool`).

### Exported Properties (`@export`)

| Property | Default | Notes |
| :--- | :--- | :--- |
| `outline_mode` | `1` (`4-Neighbor`) | `0=Off`, `1=4-Neighbor`, `2=8-Neighbor` |
| `inner_outline_enabled` | `false` | Enables ID-based (`tag_byte >= 8`) inner outlines |
| `inner_outline_alpha` | `0.85` (`0..1`) | Inner outline opacity |
| `outline_color` | `Color(0.043, 0.055, 0.078, 1.0)` | Shared outline color |
| `default_pixel_scale` | `2.0` (`1..8`) | Fallback pixel scale |
| `shadow_alpha` | `0.42` (`0..1`) | Shared shadow opacity |
| `max_viewport_dim` | `2048` (`256..4096`) | Shared outline/shadow viewport cap |
| `enable_frustum_culling` | `true` | Frustum cull units |
| `cull_margin_px` | `128.0` (`0..512`) | Cull margin |
| `zoom_adaptive_z_stride` | `true` | Adaptive z-stride at zoom-out |
| `y_band_height` | `0` (`0..2048`) | `0` = single band; `> 0` enables Y-band sorting (e.g. `48`) |

### All 7 Public Methods

1. `set_terrain_binding(binding: Dictionary) -> void`
2. `update_swarm_camera_and_sun(yaw_deg: float, pitch_deg: float, sun_az_deg: float, sun_elev_deg: float, pixel_scale: float, terrain_z_min: float, terrain_z_max: float, swarm_key: String = "") -> void`
3. `set_unified_point_lights(count: int, pos_rad: PackedVector4Array, col_int: PackedVector4Array) -> void`
   - `v1.7.0` additions: `set_searchlights(count: int, origin_cone: PackedVector4Array, target_range: PackedVector4Array, col_int: PackedVector4Array) -> void` and `set_vpl_light_steps(steps: int) -> void` (synced to existing/late child units and MultiMesh swarms).
4. `register_swarm_asset(swarm_key: String, manifest_path: String, config: Dictionary = {}) -> Error` — `config` keys: `pixel_scale`, `yaw_deg`, `pitch_deg`, `sun_az_deg`, `sun_elev_deg`, `z_scale`, `shadow_color`, `shading_bands`, `hue_shift_strength`, `self_shadow_strength`, `part_idx`, plus `v1.6.5` `flexible_foliage` (`bool`, default `false`), `max_bend_px` (`0.0` rigid / `12.0` flexible, clamped `0..48` — pads both main & shadow quads), `flex_gain` (`0..6`).
5. `set_swarm_instances(swarm_key: String, instances: Array) -> void` — accepts `Vector2` or `Dictionary` entries (`pos`, `world_pos`, `flags`, `team_rgb`, `use_team`, `pixel_scale`, `custom_data`). Flag bit `0` = X-Ray, bit `1` = `fow_visible_in_explored`, bit `2` (`4`) = `flexible_foliage` GPU bend (rigid `bit 2 == 0` stays on untouched `0 px` diff path; main, flat shadow, and terrain-conforming shadow bend in lockstep via `eff_deform_shear`/`eff_deform_squash`).
6. `get_swarm_draw_call_count(swarm_key: String = "") -> int`
7. `clear_swarm_batch(swarm_key: String = "") -> void`

---

## 4. `SpriteStackAngleCache2D` (`SpriteStackAngleCache2D.gd`, `extends Node2D`)

Lazy quantized-yaw 1-quad CPU LRU cache for mobile or low-end GPUs (`0` extra `SubViewport`s).

- **Exported properties:** `steps` (`48`, `4..144`), `pitch_deg` (`45.0`), `z_scale` (`1.0`), `outline_mode` (`1`), `outline_color`, `include_shadow` (`true`), `shadow_color`, `max_cached_angles` (`72`, `8..256`).
- **Public methods:**
  - `load_manifest(path: String) -> Error`
  - `quantize_angle_idx(yaw_deg: float) -> int`
  - `get_angle_entry(yaw_deg: float) -> Dictionary`
  - `prewarm_angles(count: int = -1) -> int`
  - `apply_to_sprite(sprite: Sprite2D, yaw_deg: float, pixel_scale: float = 2.0) -> Dictionary`
  - `clear_cache() -> void`
  - `get_stats() -> Dictionary`

---

## 5. `SpriteStackMotion2D` (`SpriteStackMotion2D.gd`, `extends RefCounted`, `v1.6.6`)

Pure-math, zero-`res://`, zero-VRAM motion library (`11` groups / `15` public classes) unified on VoxelStack 2D **`+X` forward** (`fwd = (cos, sin)`, `rgt = (-sin, cos)`), NaN/Inf-guarded and substepped (`<= 0.02 s`):

| Group | Classes | Summary |
| :--- | :--- | :--- |
| `1a–1b` | `SecondOrderScalar`, `SecondOrderVec2` | `t3ssel8r` pole-matched 2nd-order springs (`f, z, r`), overshoot/overdamped/anticipation, huge-`dt` stability |
| `2` | `ChassisBody2D` | Closed-form 1D spring propagator (`20/60/144 Hz` semigroup), monotonic Lyapunov sleep, 4-corner slope tilt, Squat/Dive (`+X`), 3D recoil torque, 80% gyro, differential 4-phase treads, output-only idle rumble |
| `3` | `TurretController2D` | Unwrapped continuous radians (`±180°` zero whip), max slew cap, hull-local arc clamp, `is_on_target` |
| `4` | `DistanceGait2D` | Zero-slip stride-locked gait (`stride_vox = ground_speed * clip_dur`), double-freq hip bob & twist, instant stop plant |
| `5` | `ProceduralWalker2D` | Distance-triggered `2/4/6/8`-leg gait (works during in-place turning), `<= N/2` mutual exclusion, terrain `height_fn`, stomp events, counter-tilt |
| `6` | `FixedWingBody2D` | Coordinated bank roll & climb pitch + `audit_kinematics` |
| `7` | `RotorBlurState` | Smooth RPM spin-up/down & Nothke blade blur alpha cross-fade `[0..1]` |
| `8` | `HoverFloat2D` | Dual-harmonic hover oscillation, turn bank & accel pitch |
| `9` | `ChainBody2D` | `TOPOLOGY_TRAILING` (max turn + reverse anti-flip) & `TOPOLOGY_TETHERED` (PBD Verlet, wind, `pin_tail`) |
| `10` | `BallisticHopBody2D` | Parabolic jump/dash/drop-pod/bounce + debris tumble (`angular_vel`, `bounce_friction`) + volume-preserving `xy_scale` |
| `11a–11d` | `SignalBeacon2D`, `OrganicWave2D`, `OrbitPath2D`, `Actuator2D` | Periodic/scan-pause pulse scheduler; volume-preserving squash + S-wave; 3D elliptical/Lissajous orbit + lag; state-driven `0.0 <-> 1.0` buildings/doors/MCVs |
| `12` (`v1.7.0`) | `SubterraneanBurrow2D` | 7-state underground burrow (`SURFACE/TURNING/DIGGING_IN/SUBTERRANEAN/ASCENDING/EMERGING/ABORTING`), `command_abort()`, `sync_height_from_stack()`, FoW-safe `clip_z_offset` sinking (never mutates `visible`) |
| `13` (`v1.7.0`) | `JumpjetBody2D` | 5-state AGL flight (`GROUNDED/ASCENDING/HOVERING/CRUISING/DESCENDING`), radially clamped lean/bank shear, `WeakRef` thruster-wash cleanup on free/grounding |
| `14` (`v1.7.0`) | `LocomotionOverrideStack2D` | Priority override stack (`MAX_STACK_DEPTH = 8`, 4 kinds: shove-spin, magnetic pull, airlift carry, EMP stall), `update_override_params()`, non-destructive sibling pose-layer preservation |

Bundled in `addons/sprite_stack_2d/` by `cli.py install-sdk` and `export_asset_bundle` (never in `addons/voxel_path_b/`).

---

## 6. `SpriteStackVfx2D` (`SpriteStackVfx2D.gd`, `extends RefCounted`, `v1.6.7` / `v1.6.8`)

Pure-GDScript, zero-`res://`, zero-VRAM (`vram_bytes == 0`, `extra_dc == 0`) declarative pixel VFX compiler & envelope evaluator (`VFX_SCHEMA = "vsvfx/1"`, no internal global self-reference so `tileset_exporter.py` `class_name` stripping stays parse-clean):

- **Deterministic RNG:** 16-bit split `_mul32(a, b)` with `& 0xFFFFFFFF` masking (`mulberry32` bit-exact with Python `engine/vfx_tree.py` and JS `runtime/sprite_stack_runtime.js`).
- **Palette Locking & `25` `VFX_RAMPS`:** embeds all 6 `BUILTIN_PALETTES` (**`144`** hex stops) + Ottosson Oklab nearest-color ramp snapping (`palette_colors` overrides `BUILTIN_PALETTES[palette_id]`; unknown `palette_id` sets `degraded = true`, `palette_locked = false` + `schema_notes`). `v1.6.8` adds `VFX_RAMPS` (`25` bright-to-dark 4–6 stop ramps) and pure integer half-up `fit_ramp(ramp, n)` (`0/121` rounding divergence vs Python/JS). On `extends` + `ramp_preset` without explicit `palette_id`/`palette_colors`, inherited `palette_id` clears for true-hue rendering.
- **Closed Budgets & `24` Presets (`6` Core + `18` Extended):** `MAX_NODES = 16`, `MAX_SPECKS_PER_NODE = 48`, `MAX_TOTAL_PEAK_SPECKS = 192`, `MAX_DURATION_S = 10.0`, `MAX_HIT_FLASH_S = 0.4`, `MAX_HITSTOP_S = 0.15`, `MAX_CAMERA_KICK_PX = 12.0`, `MAX_CAMERA_KICK_S = 0.5`, `MAX_GLOW_K = 1.5`, `MAX_ACT_HITS = 8`, `MAX_FADE_OUT_S = 2.0`, `MIN_LOOP_PERIOD_S = 0.05`. `VFX_ROLES` expands additively to `16` roles (`melee_slash`, `magic_burst`, `loop_ambient`, `weather`, `ui_feedback`). Core `get_preset_names()` stays exact `6` (`cannon_muzzle`, `artillery_explosion`, `armor_hit_spark`, `emp_pulse`, `water_impact`, `building_collapse_dust`); `VFX_EXTENDED_PRESETS` holds `18` (`9` loops + `9` one-shots); `get_all_preset_names()` returns all `24` (`get_preset()` & `extends` resolve all `24`).
- **`v1.6.8` PixelFX Craft Primitives (pure-float64 parity with Python & JS):** `VFX_FADE_MODES` (`alpha`, `bayer4`, `shrink`), `VFX_EASE_MODES` (`linear`, `outQuad`, `outQuart`, `outExpo`, `inBack`, `outBounce` — spatial travel only, linear `prog` for ramp/gravity), `BAYER4`, `bayer4_keep(px, py, alpha)`, `eval_ease(mode, t)`, `cycle(t, period_s)` (floor-exact), `loop_noise(px, py, phase, seed)` (2-octave pure-float64, zero `Vector2`), `transform_local_xy(dx, dy, flip_x, flip_y, angle_rad)`, and `transform_local_angle(a, flip_x, flip_y, angle_rad)` (canonical `flip -> rotate -> yaw`).
- **Seamless Loops (`loop: true`) & `act` Choreography (`VfxInstance`):**
  - Loops use monotonic `_elapsed`, staggered particle phase + breathing continuous nodes, `loop_period_s >= 0.05`, and smooth fade-out via `VfxInstance.stop(custom_fade_out_s = -1.0)` while continuing to animate (`is_looping()`, `is_stopping()`).
  - `act` (`windup_s`, `release_s`, `hits[]`, `recovery_s`) strictly supersedes root `game_feel` when `act.hits` is non-empty, is **hard-rejected when `loop: true`** (pass `"act": null` to clear inherited `act`), stable-sorts hits by `t_s`, sets `duration_s = max(visual_duration_s, max_hit_t)`, suppresses future hits when stopping/looping, and emits canonical `kind: "act_hit"` events via `pop_due_events()` (never short-circuiting on `_finished`).
- **Public API:** `validate_and_compile(spec_or_preset: Variant) -> Dictionary`, `create_instance(...)`, `eval_envelope(env: Dictionary, t: float) -> Dictionary`, `get_preset_names()`, `get_all_preset_names()`, `get_preset(preset_name)`, NaN/Inf/`dt=0`/`dt=100` guarded; fires `start_s == 0.0` triggers synchronously on spawn.
- **`v1.7.0` Tactical Wave Helpers (`vswave/1` schema):** `build_sonic_wave_spec(origin_xy, dir_xy, ...)` , `build_laser_beam_spec(p0_xy, p1_xy, ...)` , and `spawn_tactical_wave_on_terrain(terrain, wave_spec) -> String`.

---

## 7. `Game2DCameraRig` & `Game2DController` (`template_2d/`, `extends Node2D`)

Clean-room playable starter attached to `template_2d/Game2DStarterScene.tscn`. Loads SDK scripts dynamically from `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` with zero SDK `class_name` annotations and exact `5` dry units at default boot.

- **`Game2DCameraRig.gd` (`v1.6.7` / `v1.7.0`):** `process_priority = -1`; `add_trauma_kick(dir_screen: Vector2, amplitude_px: float = 3.0, duration_sec: float = 0.16)`, `clear_trauma_kick()`, `step_trauma(delta: float)` snaps `Camera2D.offset` to integer `pixel_scale` multiples, refreshes `force_update_scroll()` + `terrain._update_draw_rect(true)` on offset change, and never mutates `center_vs`.
- **`PixelPresenter2D` (`v1.7.0`, `pixel_presenter_2d.gdshader`):** 4-mode presenter (`0=nearest`, `1=sharp_bilinear`, `2=integer`, `3=crt_subtle`) using manual 4-tap `texelFetch` with analytic `fw` (zero `fwidth`/`dFdx`/`dFdy`) and anti-Moiré CRT scanlines without barrel curvature. Static helpers (on both `Game2DCameraRig.gd` and forwarded on `Game2DController.gd`): `compute_present_rect(src_size, disp_size, mode) -> Rect2`, `screen_to_game_px(screen_xy, src_size, disp_size, mode) -> Dictionary`, and `game_to_screen_px(game_px, src_size, disp_size, mode) -> Vector2`. Lifecycle switcher: `Game2DController.set_presenter_mode(mode_name_or_int, src_size = Vector2i.ZERO) -> int` (default `"nearest"` creates zero `SubViewport`; returning to `0` and `_exit_tree()` free presenter nodes synchronously with `orphans_delta == 0`).

- **Constants:** `MAP_NAMES` (`skirmish_valley`, `urban_ruins`, `arctic_ridge`, `archipelago_straits`, `desert_canyon`), `DEFAULT_MAP_NAME` (`"skirmish_valley"`), `SWARM_KEY_TREES` (`"pine_tree"`), `TREE_COUNT` (`24`), `TREE_SWARM_FLAGS` (`2`), `TREE_SWARM_FLAGS_FLEX` (`6`, `TREE_SWARM_FLAGS | 4`), `RENDER_MODE_SINGLE_QUAD_FAST` (`1`), `TANK_MOVE_SPEED` (`42.0`), `TROOPER_MOVE_SPEED` (`28.0`), `TANK_FOW_RADIUS` (`160.0`), `TROOPER_FOW_RADIUS` (`115.0`), `TANK_RANGE_VOX` (`140.0`), `TROOPER_RANGE_VOX` (`82.0`), `MAX_TRANSIENT_LIGHTS` (`16`), `MUZZLE_FLASH_SEC` (`0.16`), `EXPLOSION_FLASH_SEC` (`0.55`).
- **Exported properties:** `initial_map_name` (`DEFAULT_MAP_NAME`), `quicksave_path` (`"user://game2d_quicksave.vst2d.json"`), `start_with_fow` (`true`), `start_with_xray` (`true`).
- **Public methods:**
  - `load_map(map_name: String) -> bool`
  - `step_simulation(dt: float, step_wakes: bool = true) -> void` — SceneTree `_process(delta)` passes `false` so child terrain steps wakes and air field at exact `1.0x`.
  - `select_unit_by_id(unit_id: String, additive: bool = false) -> bool` / `select_all_units() -> void`
  - `issue_move_order(target_xy: Vector2) -> int`
  - `fire_artillery_at(target_xy: Vector2) -> Dictionary` — also triggers `trigger_blast_shockwave()` and `emit_shockwave_ring()`.
  - `set_fow_enabled(enabled: bool) -> void` / `set_xray_enabled(enabled: bool) -> void` / `set_crater_tool_active(active: bool) -> void`
  - `set_enhanced_water(enabled: bool) -> void` — toggles 6-layer pixel water (`[V] Water FX` / `KEY_V`).
  - `set_foliage_wind_enabled(enabled: bool) -> void` — toggles interactive grass, wind, and tree swarm `flags` `2 <-> 6` (`[G] Wind/Grass` / `KEY_G`).
  - `spawn_rotor_demo_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary` / `despawn_rotor_demo_craft() -> void` / `set_rotor_demo_enabled(enabled: bool) -> void` — opt-in hovering rotorcraft kept separate from the `5` default dry-land units (`[H] Rotor Hover` / `KEY_H`), orbiting with downwash, `step_rotor_blur()` Nothke disc, and periodic dry-land dust rings.
  - `spawn_fixed_wing_demo_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary` / `despawn_fixed_wing_demo_craft() -> void` / `set_beacon_jet_demo_enabled(enabled: bool) -> void` — `v1.6.6` opt-in `[B] Beacon/Jet` (`KEY_B`): pulses directional radio arcs from `tank_0`'s stack apex and flies an orbiting `FixedWingBody2D` jet with `@socket`-synced contrails (kept outside `_units` so default boot stays exact `5` dry units; cleared on `load_map()`, same-map `quickload()`, and `_exit_tree()`).
  - `v1.6.6` live unit wiring: dry `tank_0`/`tank_1` run `+X`-basis `step_chassis()`, aligned `TurretController2D` (`reset(0.0, heading_rad)`), 80% gyro `"grizzly-turret"`, and recoil on `fire_artillery_at()`; `trooper_0..2` run zero-slip `step_distance_gait()` (`_external_clip_driver`) and temporary dry-grass `register_brush_parting_source()` when foliage wind is active.
  - `spawn_water_patrol_craft(preferred_xy: Vector2 = Vector2.ZERO) -> Dictionary` — spawns/respawns `patrol_0` on water with buoyancy, reflections, and turning wakes (`entry["prev_speed"] = 0.0` seeded for JSON-safe readback); `tank_1` is flagged `"amphibious": true`.
  - `v1.6.7` / `v1.6.8` `[K] VFX` (`KEY_K` + HUD button) cycles `VFX_PRESET_CYCLE` on the primary selected unit; `stop_vfx_on_selected(fade_out_s: float = -1.0) -> int` stops active VFX instances on selected units; `fire_artillery_at()` routes muzzle & explosion through `play_vfx_tree()` (`apply_self_game_feel = false`, `carve_crater(..., emit_shockwave = false)`, `emit_shockwave_ring` fallback); `load_map()`, `quickload()`, and `_exit_tree()` call `clear_fx()` and `clear_trauma_kick()`.
  - **`v1.6.7` / `v1.6.8` Agent Playtest Contract (`vsplaytest/1`):**
    - `get_test_state() -> Dictionary` — recursive JSON-primitive-only snapshot (`[x, y]`, finite floats/ints/bools/strings, zero `Vector2`/`Color`/`Node`/`NaN`/`Inf`; e.g., `entry["hit_flash"]` / `units[i].hit_flash`, `units[i].speed` from `prev_speed`).
    - `apply_test_state(requested: Dictionary) -> Dictionary` — idempotent setup (`map_name`, `flags`, `select_ids`, `units`, `move_order`, `fire_at`, `play_vfx` accepting all `24` presets, `"stop_vfx"` accepting `true`, unit id string, or `{unit_id, instance_id, fade_out_s}`, `step_dt`, `steps`) returning `{ok, applied, warnings, degraded_vfx, state}`.
    - `run_playtest_scenario(scenario: Dictionary) -> Dictionary` — runs `setup -> initial = get_test_state() -> actions + steps -> final = get_test_state()`, supports `dict.key`, `array.idx`, and `units.<unit_id>.<field>` paths (primitive `eq`, numeric `gt/gte/lt/lte/delta_*`, `reason: "missing_path"` on missing/non-numeric), and enforces strict verdict precedence **`fail > needs_review > pass`**.
  - `quicksave(path: String = "") -> Dictionary`
  - `quickload(path: String = "") -> Dictionary` — updates active map name, syncs HUD selector, syncs foliage wind state, and respawns trees on dry cells when `reloaded_map` is `true`.
  - `get_state_summary() -> Dictionary` — includes `foliage_wind_enabled` and `rotor_demo_active`.
  - **`v1.6.9` Headless Scene Critic (`scripts/headless_scene_critic.py`, Studio Repo Only):** launches Godot 4.4.1 (`--mode headless|vulkan`, manual `_ready()`/`_exit_tree()`, process-group cleanup, temp `quicksave_path`), hides HUD, pauses water/air, calls `clear_trauma_kick()`, and renders a `640×360` `2×2` proof board (`1292×764 px`, `< 2 MiB` base64) verifying `scene_contrast_de >= 0.12`, 3-part dusk PointLight gain `>= 0.04`, `vfx_diff_px > 40`, and `vram_bytes == 249,418`.

---

## 8. Lessons (Failure -> Guard -> Gate)

| Failure Mode | Guard | Gate |
| :--- | :--- | :--- |
| Rotor hub `dist -> 0` radial direction singularity / spike | Multiply rotor push by `smoothstep(0.0, 2.0, dist)` (blast `smoothstep(0.0, 1.5, dist)`) | `G31-CPU` |
| Double-squashed `deform_shear_xy.y` under pitched camera projection | Rotate wind/tilt vectors into the un-squashed `view_yaw` plane without applying pitch squash twice | `G30` / `G31` |
| Inverted rotorcraft pitch sign (forward accel leaning nose up) | Negate forward accel in `RotorcraftBody2D` tilt target (`-a_fwd * air_k`, matching `-fwd * sin(p_rad)`) | `G31-CPU` |
| SceneTree `2x` double-step on wakes & air field | Pass `step_simulation(delta, false)` from `_process(delta)` so child terrain advances both at `1.0x` | `G30` / `G31` |
| `MultiMesh` quad clipping when flexible trees bend past static bounds | Pad both main and shadow swarm meshes by `max_bend_px` (`0` when `flexible_foliage = false`) | `G31-VK` |
| High damping (`c > 25`) Euler blow-up or off-tree rotor/wake leak | Substep cap `0.5 / c` when `c > 25.0`; WeakRef unregister in `_exit_tree()` & `NOTIFICATION_PREDELETE` | `G31-CPU` |
| Stale `_compute_pose_sig()` freezes new pose/part fields | Hash all 9 new fields (`altitude_vox`, `pixel_snap_*`, `_pose_xy_scale`, `_collapse_*`, `_part_deform_scales`, `_part_follow_through_yaws`, `_part_actuator_states`) | `G32-CPU` / `G32-VK` |
| View-space shear breaks on `360°` camera orbit while tank sleeps | Store `world_shear_xy` per layer; rotate by live `R(view_yaw)` on layer write and inside `yaw_deg` setter | `G32-CPU` / `G32-VK` |
| `+Y` vs `+X` forward/recoil sign mismatch in `ChassisBody2D` | Unify on `+X` forward: Squat (`a>0`) -> `+pitch` (`-fwd`), Dive (`a<0`) -> `-pitch` (`+fwd`), recoil `Δψ=0°` -> `+pitch`/`-fwd`, `90°` -> `-roll`/`-rgt` | `G32-CPU` |
| Wrapped `[-π, +π]` turret angles whip `-356°` across `±180°` | Accumulate shortest `wrapf(raw - cmd, -PI, PI)` in unwrapped radians (or clamp hull-local arc before spring) | `G32-CPU` |
| `auto_animate` double-steps `DistanceGait2D` / mismatched stride | Set `_external_clip_driver = true` and compute `stride_vox = ground_speed * clip_dur` from Path A `metadata.json` | `G32-CPU` |
| Turret recoil fails when muzzle socket lives on descendant gun part | Auto-discover turret via `find_part_id_by_motion("turret")` and resolve descendant muzzle sockets (apex fallback for beacons) | `G32-CPU` |
| Standalone `altitude_vox` double-lifts on terrain or clips in SubViewport | `get_standalone_altitude_lift_px()` returns `0.0` when terrain-bound; apply `-lift_px` to `_outline_sprite` / `_stack_root_rid` / `SpriteStackBatch2D` `st_rid` | `G32-VK` |
| Naive GDScript 64-bit `mulberry32` diverges from Python/JS & overflows `INT64_MAX` | 16-bit split `_mul32(a, b)` + `& 0xFFFFFFFF` masking after every op (`14/14` golden vectors) | `G33-CPU-V167` |
| `hit_flash` placed before point lights or frozen by `roundi(0.004 * 100) == 0` / `auto_animate = false` | Inject after unified lighting & before X-Ray/FoW in both shaders; `_sync_hit_flash_uniforms()` per-part only; `ceili(_hit_flash_amount * 1000.0)` in `_compute_pose_sig()`; `step_fx_and_hit_state()` called from `_process()` & `step_simulation()` | `G33-CPU-V167` / `G33-VK-V167` |
| Standalone `_ReflectionGroup` overwrites `_fx_under_rid` (`692–835 px`) or airborne ground FX mis-project | `under_z = (-1 - z_index)` if batched else `-1` + `canvas_item_set_draw_index(_fx_under_rid, 100)`; unit-local `(w_cp - unit_cp) / ps`; suppress when `FoW < 2` | `G33-VK-V167` |
| Unconditional `!is_flooded()` in `stamp_tread_mark()` breaks `G29-CPU` or `Camera2D.offset` clips Frame 1 | Keep `stamp_tread_mark()` default untouched; route `decal_scorch` to dry-only `stamp_scorch_mark()` (`+0 B` VRAM); widen terrain margin to `maxf(ps * 4.0, 24.0)` + `process_priority = -1` | `G33-CPU-V167` / `G33-VK-V167` |
| Single `_fx_glow_rid` above ink bleeds ground glow over units & washes out `#0b0f14` ink | Split into dual lazy behind-ink RIDs (`_fx_glow_rid` `draw_index = -10`, `_fx_under_glow_rid` `draw_index = 90`) sharing instance `_fx_glow_mat`; detach material before `free_rid()` | `G34-VK-V168` |
| `Bayer 4×4` after outline plugs interior holes with `#0b0f14` ink or exceeds rect budget | Compute 4 exterior border strips before Bayer gating, cap `flash` subdiv `r_art <= 24`, enforce `MAX_BAYER_RECTS_PER_UNIT = 2048` | `G34-CPU-V168` / `G34-VK-V168` |
| `act` double-fires with `game_feel`, lags 1 frame on hitstop, or collides with `loop: true` | Non-empty `act.hits` supersedes `game_feel`; hard-reject `loop: true` + non-null `act`; check `hitstop_started` right after `step_fx_and_hit_state()`; guard `act_hit` with `if not fow_blocked:` | `G34-CPU-V168` / `G34-VK-V168` |
| `SpriteFrames` atlas smears in default-`LINEAR` Godot projects | Always wrap `diffuse_tex` inside `CanvasTexture` with `texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST` in `load_spritesheet_as_spriteframes()` | `G34-VK-V168` |
| Headless scene critic leaks `user://` quicksave, smears `>1568 px` boards, or blurs VFX via camera kick | `scripts/headless_scene_critic.py` (Studio Repo Only) redirects `quicksave_path`, renders `640×360` `2×2` (`1292×764 px`), hides HUD, clears trauma kick, and checks 3-part dusk gain + `scene_contrast_de >= 0.12` | `G35` |

---

## 9. Attribution (`v1.6.4`, `v1.6.5`, `v1.6.6`, `v1.6.7` & `v1.6.8`)

- **`v1.6.8`:** Pixel-art VFX craft features (`25` `VFX_RAMPS`, `fit_ramp`, `Bayer 4×4` screen-door fade, behind-ink additive glow, `6` easing curves, seamless loops + `loop_noise`, `act` choreography, `18` extended presets, iterative defect critique workflow) are clean-room, zero-dependency reimplementations inspired by `patch-gg/pixelfx` (MIT — zero copied code or extra deps).
- **`v1.6.7`:** `vsvfx/1` declarative effect-tree schema, 5-stage temporal envelope, explicit `degraded`/`schema_notes` reporting, and `vsplaytest/1` contract are clean-room, zero-dependency reimplementations inspired by `OpenDCAI/GameFactory-3A` (Apache-2.0 — zero copied code or extra deps).

- **`v1.6.4`:** Unified 2D pixel water layering, 4-point `BuoyancyBody2D`, and sailed-path turning wake algorithms are cleanly reimplemented in pure GDScript/GLSL with inspiration from `dominonotesexpert/pixel-summer-harbor` (MIT) and `Cozywater 0.3.3` (`floater.ts`, `wakeState.ts`, MIT).
- **`v1.6.5`:** Unified air field, `FlexiblePropBody2D`, `RotorcraftBody2D` + `audit_kinematics`, and ramp-quantized `_fx_rid` dust/shockwave rings are cleanly reimplemented in pure GDScript/GLSL with inspiration from `danielwh2/ply2d` (`stepFlexibleProps`, `stepRotorcraftCoupled`, `auditKinematics`, `FxBuffer`, MIT).
- **`v1.6.6`:** `SpriteStackMotion2D.gd` is a clean pure-GDScript/JS reimplementation with MIT attribution to `Xerako/2DSecondOrderDynamics` (`t3ssel8r`), `loktar00/sprite-stack-animation`, `loktar00/sprite-stack-engine`, `n00begon/godot-2d-tank-tracks`, `vi4hu/godot-procedural-recoil`, `paperjack93/GodotNothkeBlur`, `AryanRajMaurya/fighter-fly`, `bzdghf/godot-spider`, `GDQuest/godot-visual-effects`, and a clean 2D port of `ChassisSpringODE.gd`.
