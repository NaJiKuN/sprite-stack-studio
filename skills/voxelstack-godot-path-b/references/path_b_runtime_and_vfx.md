# Path B Runtime, Destruction & VFX Reference

Back to [SKILL.md](../SKILL.md). Read `LLM_CONTRACT.md` first (`adapters/godot/voxel_path_b/LLM_CONTRACT.md` in Studio Repo, or `addons/voxel_path_b/LLM_CONTRACT.md` in Exported Godot Project).

## Coordinate & Layer Conventions

- **VoxelStack world (`*_vs`):** `+X` right, `+Y` forward, `+Z` up.
- **Godot 3D (`*_gd`):** `+X` right, `+Z` forward, `+Y` up.
- Convert with `VoxelWorldBatch3D.vsvox_to_godot_pos(vs_pos)` -> `(x, z, y)` and `VoxelWorldBatch3D.vsvox_to_godot_quat(vs_q)` -> `Quaternion(-q.x, -q.z, -q.y, q.w)`.
- Visual layer masks (`VoxelWorldBatch3D`):
  - `MAIN_SCENE_LAYER_MASK = 1` (Layer 1 — main art viewport)
  - `ENTITY_ID_LAYER_MASK = 2` (Layer 2 — `0-Frame` linear HDR EntityID mirror)
  - `WATER_REFLECTION_LAYER_MASK = 4` (Layer 3 — planar reflection pass)
- EntityID encoding: `ENTITY_ID_MAX_SLOTS = 1021` (`1..1021` fp16-safe slots, `1022` = valid blueprint, `1023` = invalid blueprint), `ENTITY_ID_SELECT_BIT = 1024` (bit 10, total code `0..2047`).
- Strategic zoom hysteresis: `STRATEGIC_ZOOM_ENTER = 0.42`, `STRATEGIC_ZOOM_EXIT = 0.48`, `ICON_MELT_DURATION_SEC = 0.32`. Icon classes: `ICON_CLASS_ARMOR = 0`, `ICON_CLASS_AIRCRAFT = 1`, `ICON_CLASS_BUILDING = 2`.

## `VoxelViewportRig` (`extends Control`)

- **Exports / Defaults:** `art_base_height = 270`, `max_viewport_height = 540`, `max_viewport_width = 1280`, `enable_texel_snap = true`, `sharp_bilinear_upscale = true`, `enable_gpu_profiling = false`, `trauma_decay_rate = 1.5`.
- **Lifecycle & World Wiring:**
  - `ensure_initialized()` — creates `main_viewport`, `entity_id_viewport`, `main_camera`, `entity_id_camera`, `display_rect`, `outline_effect`, `postfx_effect`, and `batch`.
  - `attach_terrain(terrain: MeshInstance3D)` / `sync_terrain_mesh()` — wires terrain to Layer `1`, `RG16F` shadows, and Layer `2` EntityID mirror.
  - `add_world_node(node: Node3D, layer_mask: int = 1)` — required for all 3D VFX (`GPUParticles3D`, projectiles, decals).
- **Camera & Picking:**
  - `set_camera(center_vs, yaw_rad, zoom = 1.0, elev_deg = 42.8)`
  - `add_camera_trauma(amount)` / `get_trauma()` / `get_trauma_px() -> Vector2i` / `get_subtexel_offset_px() -> Vector2`
  - `screen_delta_to_world_pan(delta_px: Vector2) -> Vector2`
  - `screen_to_ground_vs(screen_pos, height_fn = Callable()) -> Vector3`
  - `world_to_screen(world_vs: Vector3) -> Vector2`
  - `get_entity_hud_rect_px(entity: Dictionary, snap_to_art_grid: bool = true) -> Rect2`
  - `pick_entity_at_screen(screen_pos, entities, min_radius_px = 16.0) -> Dictionary` (hover / `9/9`)
  - `pick_entity_pixel_accurate(screen_pos, entities) -> Dictionary` (1:1 click only)
  - `query_entities_in_rect(screen_rect: Rect2, entities: Array) -> Array[Dictionary]`
- **Frame & Diagnostics:**
  - `render_frame(entities, lighting, dt_sec, camera_opts = {}) -> Dictionary`
  - `run_scene_audit(entities, lighting = {}, height_fn = Callable()) -> Dictionary`
  - `compute_lockstep_hash(entities = [], extra_odes = []) -> int`
  - `set_gpu_profiling(enabled: bool)` / `get_gpu_frame_timings() -> Dictionary` (5 passes: `main_gpu_ms`, `eid_gpu_ms`, `refl_gpu_ms`, `env_compute_ms`, `baker_compute_ms`, `total_gpu_ms`; settle `>= 6` frames)
  - `capture_ai_diagnostic_sheet(save_path = "") -> Image` (`2×2` Final | EntityID | Shadow+ContactAO | Reflections; call outside GPU timing frames)
  - `capture_filmstrip_png(save_path = "", sim_step_fn = Callable(), frames = 6, dt_step = 1.0 / 60.0) -> Image`
- **Tactical Overlays & Opt-In Subsystems:**
  - `enable_fog_of_war(cfg = {}) -> RefCounted` / `get_fog_of_war()`
  - `enable_environment(cfg = {}) -> Node` / `get_environment_module()`
  - `enable_vfx(cfg = {}) -> Node` / `get_vfx_director()`
  - `set_build_grid(origin_xy, cols, rows, cell_vox, valid_mask_bits)` / `clear_build_grid()`
  - `set_ground_decals(decals: Array)` (`<= 32` decals: `0=RING`, `1=RANGE`, `2=MOVE`)
  - `sync_fow_to_material(mat)` / `sync_tactical_overlays_to_material(mat)`

## `VoxelWorldBatch3D` (`rig.batch`, `extends Node3D`)

- **Asset Registration & Inspection:**
  - `register_vsvox_asset(asset_id: String, path: String) -> Dictionary`
  - `reload_vsvox_asset(asset_id: String, path: String) -> Dictionary`
  - `get_asset_schema(asset_id: String) -> Dictionary` (`part_ids`, `socket_ids`, `clips`, `bounding_radius`, `visual_center_z`)
  - `prewarm_clip(asset_id, clip_name, elev_deg = -1.0, facings = []) -> int`
  - `prewarm_elastic_prop(asset_id, elev_deg = -1.0, frame_idx = 0, flush_immediately = true) -> int`
- **Sockets & Bounds:**
  - `resolve_sockets_world_vs(asset_id: String, entity: Dictionary) -> Array[Dictionary]`
  - `get_socket_world_vs(asset_id: String, entity: Dictionary, socket_id: String) -> Dictionary`
  - `get_entity_pick_bounds_vs(entity: Dictionary) -> Dictionary`
- **EntityID, Lights & Warnings:**
  - `get_entity_id_code11(ent_id_str, selected = false) -> int` / `get_entity_id_from_slot(slot10) -> String` / `prune_entity_id_slots(max_idle_sec = 2.0) -> int`
  - `pack_point_lights_ubo(lighting)` / `sync_point_lights_to_material(mat, lighting)` (`<= 32` dynamic lights, `<= 8` `"hero_shadow": true`, `0` extra DCs)
  - `get_debug_warning_count()` / `get_debug_warnings()` / `clear_debug_warnings()`
- **Destruction Helpers:**
  - `register_destructible_clone(...)` / `unregister_destructible_clone(inst_id)`
- **Math Utilities:** `detect_reversed_z()`, `godot_to_vsvox_pos(gd_pos)`, `quat_to_zyx_vs(q)`, `encode_cns384_k(rel_yaw_true, rel_yaw_baked)`, `encode_oprt8_tilt12(world_quat, world_yaw_rad, cam_yaw_rad)`, `resolve_hierarchy_6dof(decoded, entity)`.

## `HeightMapTerrain`

- **Grid & Map IO:**
  - Exports: `grid_w = 129`, `grid_d = 129`, `cell_size = 8.0`, `water_level_z = -999.0`. Constants: `Q10_SCALE = 1024`, `HERO_BLOCKER_SIZE = 256`, `HERO_BLOCKER_VOX_PER_TEXEL = 3.0`, `HERO_BLOCKER_SNAP_VOX = 24.0`.
  - `load_map(path)` / `load_map_dict(data)` / `save_map(path)` (`vsmap/1` `Q22.10` + `splat_rgba8`)
  - `set_height_grid(new_w, new_d, new_cell_size, new_heights)` (`> 160²` enables 4:1 concentric clipmap)
  - `load_from_heightmap_image(img, max_z = 48.0, new_cell_size = 8.0, min_z = 0.0)`
  - `get_terrain_version()` / `is_clipmap_mode()` / `get_clipmap_inner_half()` / `sync_sliding_origin(render_center_vs)`
- **Height, Layers & Mutation:**
  - `sample_height(wx, wy)` / `sample_normal_vs(wx, wy, eps = 2.0)` / `is_flooded(wx, wy)` / `get_water_depth(wx, wy)` / `get_passability_info(...)`
  - `stamp_crater(world_xy, radius, depth, rim_height = 1.5)` / `stamp_crater_q10(cx_q10, cy_q10, radius_q10, depth_q10, rim_q10 = 1536)`
  - `flatten_footprint_q10(cx_q10, cy_q10, half_w_q10, half_d_q10, target_z_q10, blend_q10 = 8192) -> Rect2i`
  - `carve_river_channel(center_y = -96.0, half_width = 34.0, bed_depth = 8.0, meander_amp = 18.0, new_water_level = ...)` / `set_water_level(z)` / `recompute_river_wet_mask(sync_gpu = true)`
  - `add_platform(spec: Dictionary) -> String` / `remove_platform(platform_id)` / `clear_platforms()` / `get_platforms()` / `sample_platform_z(plat, wx, wy)` / `sample_height_layered(wx, wy, current_z, clearance = 14.0)` / `sample_height_at_layer(...)`
- **Wreck Cover, Biomes & Blocker:**
  - `register_wreck_footprint(world_xy, radius = 10.0)` / `unregister_wreck_footprint(...)` / `has_wreck_cover(wx, wy)`
  - `set_biome_preset(preset_name)` / `set_biome_colors(c0, c1, c2, c3)` / `paint_biome_circle(...)` / `paint_road_polyline(...)` / `generate_minimap_image(out_size = 128)`
  - `update_hero_blocker(cam_center_vs, entities, batch)` / `invalidate_hero_blocker()` / `get_hero_blocker_texture()` / `get_hero_blocker_params()` / `get_hero_blocker_rebuild_count()`

## `ChassisSpringODE` (`extends RefCounted`)

Analytical 4-point torsion-bar suspension with closed-form 2nd-order propagator (cross-FPS deterministic across `20/60/144 Hz`) and monotonic Lyapunov sleep (`SLEEP_ANGLE_RAD = deg_to_rad(0.08)`):

- **Fields:** `omega_n = 20.0`, `zeta = 0.65`, `track_half_w = 12.0`, `track_half_l = 16.0`, `stabilize_factor = 0.80`, `accel_pitch_gain = 0.14`, `max_accel_torque = 35.0`, `wheel_radius = 4.0`, `pos_xy`, `ground_z`, `hull_yaw_rad`, `turret_rel_yaw_rad`, `gun_elev_rad`, `fwd_speed`, `tread_phase`, `pitch_rad`, `roll_rad`, `is_sleeping`, `current_recoil_px`.
- **Methods:**
  - `sample_ground_targets(height_fn: Callable)`
  - `step_physics(dt, height_fn = Callable(), longitudinal_accel = 0.0)`
  - `apply_recoil_impulse(impulse_rad_s = 2.0)`
  - `get_axle_offsets_vs() -> Dictionary` (`±1` voxel `+Z`, stays `IMPOSTOR`)
  - `quantize_steering_rad(steer_rad, max_angle_deg = 25.0) -> float` (`-25°/0°/+25°`)
  - `get_hull_tilt_quat_vs()` / `get_hull_world_quat_vs()` / `get_turret_world_quat_vs()` (80% pure slerp gyro) / `get_gun_world_quat_vs()`
  - `to_batch_entity(id, asset_id, team_color, use_team, selected, turret_part_id = "", gun_part_id = "", opts = {}) -> Dictionary`
  - `push_tread_emitter(env, entity_id, radius = 9.0, strength = 1.0, fow_team = "friendly")`

## `VoxelEnvironmentModule` (`rig.enable_environment(cfg)`)

Single-line opt-in living-world RD compute module (`voxel_env_surf.glsl`, `voxel_env_wave.glsl`, `voxel_particles_sim.glsl`). Sleeps at `9/9` zoom (`0` env DCs).

- **Constants:** `SURF_SIZE = 1024`, `WAVE_SIZE = 512`, `MAX_EMITTERS = 256`, `MAX_SPLASHES = 512`, `MAX_PARTICLES = 2048`, `MAX_SPAWN_PER_FRAME = 128`, `GRASS_CELLS = 80`, `GRASS_CELL_SIZE = 8.0`, `FIXED_STEP_SEC = 1.0 / 60.0`, `MAX_SUBSTEPS = 3`.
- **Config dict keys:** `water_level_z`, `water_reflections`, `water_bbox_xy` (auto-derived from terrain if omitted), `grass`, `grass_density`, `grass_occludes_outline`, `particles`.
- **Runtime API:**
  - `set_water_config(level_z, enable_reflections = true)` / `set_grass_config(enabled, density = 0.65, wind_dir = Vector2(1.0, 0.3), occludes_outline = false)`
  - `push_emitter(emitter: Dictionary)` (`type`: `0=tread`, `1=wake`, `2=downwash`, `3=blast`; supports `"id"`, `"pos_vs"`, `"radius"`, `"dir_xy"`, `"strength"`, `"fow_team"`)
  - `stamp_crater(world_xy, radius, depth, rim_height = 1.5)`
  - `spawn_particles(burst: Dictionary)` (color/size packed via `pack_rgb565_size(col, vox_size, buoyant_smoke, emissive_spark)`)
  - `spawn_detached_part(spec: Dictionary) -> String` (`1/60 s` Lockstep `6-DOF` wreck + Impostor settlement + ref-counted tactical cover)
  - `clear_runtime_fx(terrain_ref = null)` / `get_active_draw_calls()` / `get_last_gpu_time_ms()` / `get_telemetry()` / `cleanup()`

## `VoxelVfxDirector` (`rig.enable_vfx(cfg)`) — 5-Axis GPU Recipes

LUT-free unified 1-shader `MultiMesh` batch (`voxel_vfx_unified.gdshader`, `<= 2` DCs: `1` additive `render_priority=1` + `1` alpha-mix `render_priority=0`, `MAX_VFX_PER_BATCH = 512`). Auto-sleeps at `9/9` (`icon_melt_u >= 0.5`, `0` DCs) and clips against `VoxelFogOfWar` when enabled (including multi-sample segment clipping for beams and 8-direction radius cap for shockwaves).

| Axis (`SHAPE_*`) | Value | Accepted `"kind"` aliases | Default blend | Convenience method |
| :--- | :---: | :--- | :---: | :--- |
| `SHAPE_FLASH` | `0` | `"muzzle_flash"`, fallback | `blend_add` | `spawn_muzzle_flash(pos_vs, color, radius=7.0, hdr=2.0, duration=0.11)` |
| `SHAPE_BEAM` | `1` | `"beam"`, `"laser"`, `"rail"`, `"arc"`, `"ribbon"` | `blend_add` | `spawn_beam(start_vs, end_vs, color, width=3.0, hdr=2.4, duration=0.25, freq=12.0)` |
| `SHAPE_SHOCKWAVE` | `2` | `"shockwave"`, `"ring"`, `"blast_ring"` | `blend_add` | `spawn_shockwave(pos_vs, max_radius=28.0, color, rim=0.22, hdr=1.45, duration=0.42)` |
| `SHAPE_SMOKE` | `3` | `"smoke"`, `"plume"`, `"steam"`, `"dust"` | `blend_mix` | `spawn_smoke_plume(pos_vs, radius=10.0, color, duration=1.2, alpha=0.72)` |
| `SHAPE_SHIELD` | `4` | `"shield"`, `"dome"`, `"emp"`, `"halo"` | `blend_mix` | `spawn_shield_pulse(pos_vs, radius=18.0, color, hdr=1.55, duration=0.38, freq=9.0)` |

Generic call: `spawn_vfx(recipe: Dictionary) -> int` accepts `kind`/`shape`, `additive`/`blend`, `pos_vs`, `start_vs`, `end_vs`, `vel_vs`, `color`, `hdr`/`intensity`, `alpha` (`0.55..1.0` for `blend_mix` safety over `-0.95` HDR tags), `radius`/`width`, `duration`/`life`, `thickness`/`rim` (`0.04..0.90`), and `freq`. Call `clear()` to reset; inspect `get_active_draw_calls()`, `get_active_count()`, and `get_telemetry()`.

## `VoxelFogOfWar` (`rig.enable_fog_of_war(cfg)`)

`128×128 RG8` (`32 KB`) maphack-proof field: `R = explored` (monotonic `0..255`), `G = visible` (`0..255 <= R`) so bilinear filtering never leaks a false `EXPLORED` halo across virgin borders.

- Constants: `STATE_UNEXPLORED = 0`, `STATE_EXPLORED = 1`, `STATE_VISIBLE = 2`.
- Setup/control: `setup(half_w = 512.0, half_d = 512.0, size = 128, smooth_speed = 10.0)`, `reset_shroud()`, `reveal_all()`.
- Authoritative import (used by Lockstep RTS): `set_vision_masks(explored_u8, vis_u8)` followed by `commit_texture(dt_sec)`.
- Direct circle reveal: `begin_vision_update()` -> `reveal_circle_vs(world_xy, radius_vox)` -> `commit_texture(dt_sec)`.
- Queries: `get_visibility(wx, wy)`, `is_visible(wx, wy)`, `is_explored(wx, wy)`, `get_texture()`, `get_bounds_vec4()`.
- Entities with `"fow_team": "enemy"` (or `"requires_fow_visibility": true`) are auto-filtered from rendering, shadows, reflections, picking, lights, and emitters outside visible cells.

## Copy-on-First-Carve Destruction (`carve_entity_sphere`)

Mark intact structures with `"destructible": true` (`0` extra VRAM / `0` extra OBB DCs until hit). On first carve:

```gdscript
var res: Dictionary = rig.carve_entity_sphere(entity, world_pos_vs, radius_vox, {
    "part_idx": 0,
    "enable_structural_bfs": true,
    "register_cover_on_rest": true,
    "keep_cpu_mirror": false,
})
```

- Clones part `0` lazily into a per-instance `RGBA8` (`grid_mode = 1`, air sentinel `r <= 254`) `Texture3DRD` + CPU `8×8×8` brick bitmasks (`BRICK_DIM = 8`, `MAX_SUBBOX_DIM = 32`).
- Queues `voxel_brick_carve.glsl` strictly before impostor/shadow bake (zero stale-wall race), invalidates both `imp|<id>|` and `shd|<id>|` caches, and runs 6-neighbor Brick-Graph BFS from `z == 0` to detach unsupported floating chunks into `VoxelDebrisRig`.
- Also available: `rig.carve_entity_grid_aabb(entity, min_g, max_g, opts)` and `rig.get_destructible_manager()`.

## Shader Suite (`G4 = 10/10`)

- **9 `.gdshader` files** in `voxel_path_b/`: `grass_shell.gdshader`, `terrain_pixel.gdshader`, `voxel_entity_id.gdshader`, `voxel_impostor.gdshader`, `voxel_particle.gdshader`, `voxel_raymarch.gdshader`, `voxel_strategic_icon.gdshader`, `voxel_vfx_unified.gdshader`, `water_pixel.gdshader` (Gate `G4` checks all `9` plus `sprite_stack.gdshader` = `10/10`).
- **10 RD GLSL 450 compute shaders** in `voxel_path_b/rd/`: `voxel_bake_impostor.glsl`, `voxel_bake_shadow.glsl`, `voxel_bloom_down.glsl`, `voxel_brick_carve.glsl`, `voxel_env_surf.glsl`, `voxel_env_wave.glsl`, `voxel_outline_comp.glsl`, `voxel_particles_sim.glsl`, `voxel_postfx_comp.glsl`, `voxel_shadow_compose.glsl`.
- Verified push-constant layouts: impostor `80 B`, shadow `64 B`, outline `112 B`, postfx `32 B`.

## Verification Commands (`G1–G36`)

Gate registry in `adapters/godot/vertical_slice/tests/verify_vertical_slice.gd`:
- `CORE` (`G1–G8`), `ENV` (`G9–G14`), `RTS` (`G15–G18`), `V15` (`G19–G20`), `G21`, `G22`, `G23` (`G23-FACTIONS`, `G23-PATH-A`), `G24` (`G24-PATH-A-PLUS`), `G25` (`G25-V156`), `G26` (`G26-V157`, `G26-ATMOSPHERE`), `G27` (`G27-V158`, `G27-TERRAIN2D`), `G28` (`G28-V159`), `G29` (`G29-V160`, `G29-UNIFIED-2D`), `G30` (`G30-WATER`), `G31` (`G31-FOLIAGE`), `G32` (`G32-MOTION`), `G33` (`G33-VFX`), `G34` (`G34-PIXELFX`), `G35` (`G35-SCENE-CRITIC`), `G36` (`G36-TACTILE`).

```bash
# Fast headless logic/contract pass (Studio Repo)
GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot \
  --script res://vertical_slice/tests/verify_vertical_slice.gd

# Targeted gate filter (e.g. G4, G25, G28, G29)
GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot \
  --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# Full Live Vulkan QA (works headless via xvfb + llvmpipe)
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 godot \
  --rendering-driver vulkan --audio-driver Dummy --path adapters/godot \
  --script res://vertical_slice/tests/verify_vertical_slice.gd
```

For an **Exported Godot Project** (created via `python3 cli.py install-sdk --out <game>/addons/voxel_path_b --with-template`):

```bash
# Headless script/schema check (note: Godot exits 0 even on push_warning)
godot --headless --quit-after 3 --path <your_game_root>

# Live Vulkan render & QA capture
xvfb-run -a -s "-screen 0 1280x720x24" godot \
  --rendering-driver vulkan --audio-driver Dummy --path <your_game_root>
```

Verify **0 `SCRIPT ERROR`**, **0 `SHADER ERROR`**, **0 `[VoxelWorldBatch3D]` warnings**, `rig.run_scene_audit(...)["ok"] == true`, `CombatDC <= 18`, `9/9 DC <= 4`, and `orphans_delta == 0`.
