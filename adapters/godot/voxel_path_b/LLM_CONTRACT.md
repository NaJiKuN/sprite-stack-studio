# VoxelStack Path B — Godot 4.3+ Drop-In SDK Contract (`LLM_CONTRACT.md`)

> **SDK Version:** `1.5.0` (`Forward+ / Mobile` full RD Compute; `Compatibility` is a degraded Instanced OBB fallback with 0 crashes & no RD shadows/env/outlines — use `runtime/voxel_gl_runtime.js` for full WebGL2; `--headless` safe).
> **Scope:** Read this entire file before writing or editing any Godot 4 scene, unit, camera, terrain, or VFX script.

---

## 1. HARD INVARIANTS (NEVER DO)

1. **NEVER** use `RigidBody3D`, `VehicleBody3D`, or `CharacterBody3D` for units. Solver micro-jitter breaks `Spring Sleep` and causes `RAY_MARCH` chatter. Use kinematic `(x, y, yaw)` + `ChassisSpringODE` + `HeightMapTerrain.sample_height(x, y)`.
2. **NEVER** omit a **stable, unique** `"id"` (string/int) on every entity dictionary. Falling back to array index corrupts `HandbackController` & `EntityID` slots whenever any unit dies.
3. **NEVER** guess `part_id` or `socket_id`. ALWAYS read `<asset>.vsvox.json` or call `rig.batch.get_asset_schema(asset_id)` at startup. (An unsplit `.vox` export has 1 part named `"base_hull"`.)
4. **NEVER** place `VoxelWorldBatch3D` under a raw `Camera3D` without `VoxelViewportRig` (breaks `0-Frame` linear HDR `EntityID`, depth-directed outlines, texel-snapped shadows, and `depth_range`).
5. **NEVER** add 3D VFX (`GPUParticles3D`, projectiles, decals) to the root `Control`. ALWAYS call `rig.add_world_node(node)` (recursively puts all child `VisualInstance3D` nodes on Layer `1`).
6. **NEVER** mix `VoxelStack Z-up` with `Godot Y-up`, and **NEVER** swap quaternion axes without negating imaginary parts (`det = -1`). ALWAYS use `VoxelWorldBatch3D.vsvox_to_godot_pos(v)` and `vsvox_to_godot_quat(q)`.
7. **NEVER** store `Pitch/Roll` cells in the `2048^2 LRU Atlas`. Tilted units (`<= 8.0°`) stay `100% IMPOSTOR` (`OPRT-8`); steeper tilts (`> 8.0°`) use `Instanced OBB` (`1` DC/part type) and melt into `1` instanced icon DC at strategic zoom (`zoom <= 0.42`).
8. **NEVER** hardcode `res://voxel_path_b/` inside SDK scripts, and **NEVER** alter `.vsvox` core binary layout (extensions use `VSVX v1 + TLV` chunks only).

---

## 2. Coordinate Convention

| Space | Right | Forward | Up | Used By |
| :--- | :---: | :---: | :---: | :--- |
| **VoxelStack (`*_vs`)** | `+X` | `+Y` | `+Z` | Entity dicts (`pos_vs`, `quat_vs`), `HeightMapTerrain`, `ChassisSpringODE`, `rig.set_camera()`, `screen_to_ground_vs()`, `screen_delta_to_world_pan()`, `resolve_sockets_world_vs()`. |
| **Godot 3D (`*_gd`)** | `+X` | `+Z` | `+Y` | `Node3D.position`, `GPUParticles3D`, `ArrayMesh`. Convert via `vsvox_to_godot_pos(x,y,z)->(x,z,y)` & `vsvox_to_godot_quat(q)->Quaternion(-q.x,-q.z,-q.y,q.w)`. |

---

## 3. Input Schemas (`render_frame(entities, lighting, dt, camera_opts)`)

### Entity Dictionary (`entities: Array` of `Dictionary`)
| Key | Type | Required | Notes |
| :--- | :--- | :---: | :--- |
| `"id"` | `String` | **YES** | **Must be stable & unique across the unit's lifetime** (never array index!). |
| `"asset_id"` | `String` | **YES** | Must match key passed to `rig.batch.register_vsvox_asset(asset_id, path)`. |
| `"pos_vs"` | `Vector3` | **YES** | World pivot in VoxelStack Z-up `(x, y, z)`. |
| `"quat_vs"` | `Quaternion` | No | Root orientation in Z-up (default `Quaternion.IDENTITY`). |
| `"scale"` | `float` | No | Uniform scale (default `1.0`). |
| `"use_team"` / `"team_color"` | `bool` / `Color` | No | Faction recolor mask (default `false` / cyan). |
| `"selected"` | `bool` | No | `true` sets `bit 10` (`1024`) atop a lazy collision-free **`10-bit` fp16-safe slot (`1..1021`; `1022/1023` = blueprints)** + `13-bit` depth guard (`0` Blueprint/Particle outline bleed!). |
| `"is_static_building"` | `bool` | No | `true` uses `384` facings + building hex icon in `9/9` view (and allows slope foundation sinking in `run_scene_audit`). |
| `"caster_layer"` | `int` | No | `0` = ground (`G=0`, zero acne), `1` = aircraft (`G=altitude` casts over roofs + aircraft diamond icon). |
| `"icon_class"` | `int` / `String` | No | Optional override: `0`/`"armor"`, `1`/`"aircraft"`, `2`/`"building"`. |
| `"part_poses"` | `Dictionary` | No | `{ part_id: { "world_quat_vs", "yaw_rad"/"pitch_rad"/"roll_rad", "cast_shadow": bool, "tread_phase": float, "rotor_blur": 0..1, "linear_offset_vs": Vector3, "force_raymarch": bool } }`. |
| `"recoil_by_part"` | `Dictionary` | No | `{ part_id: { "offset_px": float } }` (bore `-Y` recoil via Gate 4.1; rapid MG linear recoil stays `100% IMPOSTOR`). |
| `"only_part_id"` / `"hidden_parts"` | `String` / `Array` | No | Filter single detached part around its own pivot (6-DOF turret launch) or omit blown-off parts on wrecks. |
| `"tread_phase"` / `"cutaway_z"` | `float` | No | Closed-loop rubber tread phase (`0..4`, `mat_id=5`, stays `IMPOSTOR`) / building slice cutaway (`-1` off). |
| `"damage_level"` | `float` | No | Progressive 3D volumetric damage (`0..1`: intact -> chipped -> scorched/embers/buoyant smoke -> ruined; `0` LRU Atlas pollution, `0` extra DCs, reflected in `8/9` water). |
| `"clip"` / `"clip_time"` / `"frame_idx"` | `String` / `float` / `int` | No | `v1.4.0` Z-stacked volumetric animation (`ANIM` TLV, `<= 64` frames): plays deterministic clip (e.g. `"idle"`, `"walk"`, `"fire"`, `"die"`) or explicit frame; applies Hip Bobbing (`attach_deltas`) & sparse `socket_deltas` automatically. |
| `"contact_ao"` / `"contact_ao_strength"` | `bool` / `float` | No | Soft Hill-Locked & Night-Safe ground Contact AO under feet/treads (`0.0..0.48`, default `true` for grounded units). |
| `"hit_flash"` / `"stealth_dither"` / `"status_tint"` / `"blueprint_mode"` | `float` / `String\|Color` | No | `v1.4.2` `1024×2 RGBA8` Gameplay FX LUT (`0` extra DCs, `0` LRU pollution, reflected in `8/9` water): `hit_flash` (`0..1`), clickable outline-safe `stealth_dither` (`0..1`), `status_tint` (`"cryo"\|"shield"\|"poison"\|"emp"\|"overcharge"\|Color`), `blueprint_mode` (`"valid"\|"invalid"`). |
| `"fow_team"` | `String` | No | `"enemy"` (or `"requires_fow_visibility": true`) auto-hides entity/debris/shadows/reflections/picks/lights/emitters outside `VoxelFogOfWar` visible cells! |
| `"destructible"` / `"is_overhang"` / `"shadow_caster_z_override"` | `bool` / `float` | No | `v1.5.0`: `"destructible": true` shares `asset_id` (`0` extra DCs) until `rig.carve_entity_sphere()`; `SHAC` computes automatic 3D shadow heights for bridges & elevated casters (`"is_overhang": true` excludes from Hero PointLight blocker; `shadow_caster_z_override` is optional). |
| `"elastic_flex"` | `float` | No | `v1.5.0` `IHES` wind/blast/downwash bending (`0..1`, strictly for single-part ground-rooted props; `16`-facing prewarmed, `+0` DCs). |

### Lighting Dictionary (`lighting: Dictionary`)
`{ "sun_az_deg": 315.0, "sun_el_deg": 52.0, "sun_color": Vector3(1,0.96,0.88), "ambient_color": Vector3(0.35,0.39,0.46), "shadow_strength": 0.58, "shading_bands": 5, "hue_shift_strength": 0.38, "point_lights": [{ "pos_vs": Vector3, "radius": 72.0, "color": Color, "intensity": 1.4, "hero_shadow": false }] }` (`<= 32` dynamic lights, `<= 8` `"hero_shadow": true` 2D-DDA shadowed lights via `256² R16F` blocker, `<= 4`/px, `0` extra DCs; `shading_bands=0` & `hue_shift_strength=0.0` restore smooth `v1.2.1` shading).

---

## 4. Core SDK API Signatures

### `VoxelViewportRig` (`extends Control`)
- `rig.ensure_initialized()` — Creates `0-Frame` linear HDR `EntityIDViewport` + ground-plane Texel-Snapped `ArtPixelViewport` + Sharp-Bilinear `display_rect` + `VoxelOutlineCompositor` + `rig.batch`.
- `rig.attach_terrain(terrain)` / `rig.sync_terrain_mesh()` — Auto-wires Layer `1` terrain, `RG16F` shadows, and Layer `2` `EntityID` mirror (auto-synced via `terrain.mesh_rebuilt`).
- `rig.add_world_node(node: Node3D, layer_mask: int = 1)` — **Required** for all 3D VFX (`GPUParticles3D`, projectiles); recursively assigns `layers`.
- `rig.set_camera(center_vs, yaw_rad, zoom = 1.0, elev_deg = 42.8)` — `zoom <= 0.42` melts to `9/9` icons (`0.32 s`); `zoom >= 0.48` restores 3D.
- `rig.render_frame(entities, lighting, dt_sec, camera_opts = {}) -> Dictionary` — Live telemetry (`draw_calls_total`, `parts_visible`, `icons_visible`, `eid_slots_used`, `chatter_count`, `debug_warnings: int`).
- `rig.screen_delta_to_world_pan(delta_px: Vector2) -> Vector2` — Exact ground XY delta (`cam_center_vs -= Vector3(pan.x, pan.y, 0)` for mouse drag).
- `rig.screen_to_ground_vs(screen_pos, height_fn = Callable()) -> Vector3` & `rig.world_to_screen(world_vs) -> Vector2` — Unconditional `Ray-March + 8-step Bisection` (`< 0.02` vox on cliffs).
- `rig.pick_entity_at_screen(screen_pos, entities, min_radius_px = 16.0) -> Dictionary` (hover/9-9) & `rig.pick_entity_pixel_accurate(screen_pos, entities) -> Dictionary` (exact 1:1 `EntityID` — **call on `MOUSE_BUTTON` clicks only**, never hover!) & `rig.query_entities_in_rect(rect, entities)` & `rig.get_entity_hud_rect_px(ent, snap = true) -> Rect2` (texel-snapped HUD bar rect `< 0.5 px`!).
- `rig.enable_fog_of_war(cfg = {}) -> VoxelFogOfWar` (`128×128 RG8` zero-leak FOW: `begin_vision_update()`, `reveal_circle_vs(xy, r)`, `commit_texture(dt)`, `is_visible(x, y)`) & `rig.set_build_grid(origin_xy, cols, rows, cell_vox, mask_bits)` (`O(1)` 128-bit!) & `rig.set_ground_decals([{pos_xy: Vector2, radius, type: 0|1|2, color}])` (`<= 32`: `0=RING, 1=RANGE, 2=MOVE`).
- `rig.carve_entity_sphere(ent, world_pos_vs, radius_vox, opts = {}) -> Dictionary` — `v1.4.3` Copy-on-First-Carve separable `RGBA8` destruction (`0` extra DCs until carved, pre-bake GPU sync, `Brick-Graph BFS` collapse -> `VoxelDebrisRig`, auto-invalidates `imp` & `shd`!).
- `rig.run_scene_audit(entities, lighting = {}, height_fn = Callable()) -> Dictionary` — Closed-loop audit (`ok`, `issues`, `draw_calls_total <= 14 + draw_calls_destructible`, `draw_calls_env`, `env_telemetry`, `project_settings_ok`).
- `rig.compute_lockstep_hash(entities, physics_odes = []) -> int` — Deterministic 64-bit FNV-1a multiplayer desync hash (quantized `1e-3`, canonical `q.w >= 0`, `id`-sorted, identical across `20/60/144 Hz`).
- `rig.capture_ai_diagnostic_sheet(out_png_path = "") -> Image` — Captures 2×2 PNG (`Final | EntityID | RG16F Shadow+ContactAO | 8/9 Reflections`) for VLM/agent QA (call outside GPU timing frames).
- `rig.capture_filmstrip_png(save_path = "", sim_step_fn = Callable(), frames = 6, dt_step = 1.0/60.0) -> Image` — Steps `sim_step_fn(i, dt_step)` and captures a `100%`-opaque horizontal N-frame motion strip PNG (`RGB8 -> RGBA8`).
- `rig.enable_vfx(cfg = {}) -> Node` — Opt-in LUT-free 1-shader `MultiMesh` `VoxelVfxDirector` (`<= 2` DCs: `spawn_muzzle_flash`, `spawn_beam`, `spawn_shockwave`, `spawn_smoke_plume`, `spawn_shield_pulse`; sleeps at `9/9`).
- `rig.add_camera_trauma(amount)` — Split-center integer-art-pixel screen shake (`0` drift on Grass, Clipmap, `8/9` Reflections, Picking, HUD & Lockstep).
- `rig.set_gpu_profiling(enabled: bool)` / `rig.get_gpu_frame_timings() -> Dictionary` — Real 5-pass Vulkan GPU timings (`main_gpu_ms`, `eid_gpu_ms`, `refl_gpu_ms`, `env_compute_ms`, `baker_compute_ms`, `total_gpu_ms`, `adapter_name`, `is_software_vulkan`; settle `>= 6` frames).
- `rig.enable_environment(cfg: Dictionary = {}) -> Node` — Single-line opt-in for `VoxelEnvironmentModule` (`{ water_level_z: 0.0, water_reflections: true, water_bbox_xy: Rect2 [auto-derived from terrain extents!], grass: true, grass_density: 0.65, grass_occludes_outline: false, particles: true }`). Exposes `env.stamp_crater(xy, r, depth)`, `env.push_emitter(dict)` (`type: 0=tread, 1=wake, 2=downwash [optional "id"], 3=blast`; `1.00x` Lockstep at `20/30/60/144 Hz`), `env.spawn_particles(burst)` (`buoyant_smoke`, `emissive_spark`, `asset_id` `SkinTable`), `env.spawn_detached_part(spec)` (`1/60 s` Lockstep `6-DOF` wreck + Impostor settlement + ref-counted tactical cover). Auto-sleeps at `9/9` zoom (`0` env DCs).

### `VoxelWorldBatch3D` (`rig.batch`), `ChassisSpringODE`, & `HeightMapTerrain`
- `batch.register_vsvox_asset(asset_id, path)` / `batch.reload_vsvox_asset(asset_id, path)` (syncs `VsvoxLoader` cache) / `batch.prewarm_clip(asset_id, clip_name, elev_deg = -1.0, facings = [])` (`facings`: `int` count OR `Array`) / `batch.get_asset_schema(asset_id)` — Exact `{ part_ids, socket_ids, clips, bounding_radius, visual_center_z }`.
- `batch.resolve_sockets_world_vs(asset_id, entity)` / `batch.get_socket_world_vs(asset_id, entity, socket_id)` — Returns `world_pos_vs, world_dir_vs, world_quat_vs, world_pos_gd, world_dir_gd`.
- `terrain.sample_height(wx, wy)` / `add_platform({id, min_xy: Vector2, max_xy: Vector2, deck_z, ramp_len=0, ramp_axis="x", is_overhang=true})` / `sample_height_layered(wx, wy, cur_z, clearance=14.0) -> Dictionary {z, on_platform, platform_id, terrain_z}` / `sample_height_at_layer(...) -> float` (use for `ode.step_physics`) / `carve_river_channel(center_y=-96, half_width=34, bed_depth=8, meander_amp=18, water_z=0)` (carves along X) / `set_height_grid(...)` (`>160²` auto 4:1 Clipmap!) / `stamp_crater(xy, r, depth)` / `set_biome_preset("desert"|"temperate"|"arctic"|"urban"|"volcanic")` / `paint_road_polyline(...)` / `generate_minimap_image(128)` / `is_flooded(wx, wy)` / `get_passability_info(wx, wy, amph, slope, cur_z)`.
- `ChassisSpringODE` fields: `pos_xy: Vector2`, `ground_z`, `hull_yaw_rad`, `turret_rel_yaw_rad`, `gun_elev_rad`, `fwd_speed`. Methods: `step_physics(dt, height_fn, longitudinal_accel = 0.0)`, `sample_ground_targets(height_fn)`, `push_tread_emitter(env, id)`, `get_axle_offsets_vs()`, `quantize_steering_rad(rad)`, `apply_recoil_impulse(impulse_rad_s = 2.0)`, `to_batch_entity(id, asset_id, team_col, use_team, selected, turret_part_id = "", gun_part_id = "", opts = {})`.

---

## 5. Minimal Working Scene (`~28` Lines)

```gdscript
extends Control
const _Rig := preload("res://addons/voxel_path_b/VoxelViewportRig.gd")
const _Terrain := preload("res://addons/voxel_path_b/HeightMapTerrain.gd")
const _ODE := preload("res://addons/voxel_path_b/ChassisSpringODE.gd")

var rig: Control
var terrain: MeshInstance3D
var tank := _ODE.new()
var lighting := {"sun_az_deg": 315.0, "sun_el_deg": 52.0}

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rig = _Rig.new(); add_child(rig)
	terrain = _Terrain.new(); rig.attach_terrain(terrain)
	rig.batch.register_vsvox_asset("grizzly", "res://assets/grizzly_v2.vsvox")
	var schema: Dictionary = rig.batch.get_asset_schema("grizzly")
	print("Parts: ", schema["part_ids"], " Sockets: ", schema["socket_ids"])
	rig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)

func _physics_process(delta: float) -> void:
	tank.step_physics(delta, Callable(terrain, "sample_height"))

func _process(delta: float) -> void:
	var ent: Dictionary = tank.to_batch_entity("unit_001", "grizzly", Color(0.95, 0.76, 0.16), true, true, "grizzly-turret", "grizzly-gun-0")
	rig.render_frame([ent], lighting, minf(delta, 0.05))
```

---

## 6. Mandatory `project.godot`, Asset CLI & Headless Self-Check

```ini
[rendering]
renderer/rendering_method="forward_plus"
textures/canvas_textures/default_texture_filter=0
anti_aliasing/quality/msaa_3d=0
anti_aliasing/quality/screen_space_aa=0
```

- **Cloneable RTS Starter & Asset CLI:** run `cli.py install-sdk --out <game>/addons/voxel_path_b --with-template` for a playable starter scene (`rts_template/RtsStarterScene.tscn`); see bundled `AI_MODEL_BUILDER_CONTRACT.md` + `STUDIO_CLI.json` for `build-csg` (`kitbash_*` macros), `validate-asset --role <role>`, `import-slices --watch`, `import-vox`, and `refine-ref`.
- **1) Fast Logic/Contract CI Check (`--headless` — verifies scripts, schemas & warnings, draws 0 pixels):**
  ```bash
  godot --headless --quit-after 3 --path <your_game_root>
  ```
- **2) Visual Vulkan QA (renders real frames + `rig.capture_ai_diagnostic_sheet("user://qa_2x2.png")` even without a display/GPU via `xvfb + llvmpipe`):**
  ```bash
  xvfb-run -a -s "-screen 0 1280x720x24" godot --rendering-driver vulkan --audio-driver Dummy --path <your_game_root>
  ```
  **Note:** Godot exits `0` even on `push_warning`! Confirm **0 `SCRIPT ERROR`**, **0 `SHADER ERROR`**, **0 `[VoxelWorldBatch3D]` warnings** (checks `asset_id`, `id`, `part_poses`, `recoil_by_part`, `only_part_id`, `hidden_parts`, `clip`, `sockets`), and `rig.run_scene_audit(...)["ok"] == true`.
