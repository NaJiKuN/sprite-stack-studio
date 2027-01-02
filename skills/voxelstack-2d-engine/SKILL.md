---
name: voxelstack-2d-engine
description: >-
  Build, integrate, and debug VoxelStack Studio's unified 2D Voxel-Like engine
  in Godot 4.4 using SpriteStack2D, SpriteStackBatch2D, SpriteStackAngleCache2D,
  VoxelTerrainCanvas2D, PixelPresenter2D, vst2d/1 scene states, template_2d, and
  CLI exporters (export-tileset, export-map-2d, export-terrain-2d). Do NOT use
  for generic Godot 2D projects that do not use VoxelStack Studio addons or
  vst2d/1.
---

# VoxelStack 2D Engine (`Unified 2D Voxel-Like Runtime`)

Use this skill for crisp 2D voxel-like worlds combining `VoxelTerrainCanvas2D` (`1 DC`, `<= 256 KB` VRAM) raymarched terrain, `SpriteStack2D` articulated Path A units, `SpriteStackBatch2D` shared-outline & `MultiMeshInstance2D` swarms, `SpriteStackAngleCache2D`, `PixelPresenter2D` (`4K` crisp modes), `vst2d/1` state round-trips, and Track A / Track B exporters. For 2D `vsvfx/1` PixelFX, `SpriteStackMotion2D` (`18` classes), and multi-system Water/Foliage/Tactical recipes, pair with `voxelstack-vfx-motion-tactical`.

## Dual-Context Paths

| Concern | Studio Repo | Exported Godot Project (`install-sdk`) |
| :--- | :--- | :--- |
| 2D SDK scripts & shaders | `adapters/godot/` (`SpriteStack*.gd`, `VoxelTerrainCanvas2D.gd`, `*.gdshader`) | `addons/sprite_stack_2d/` (sibling to `addons/voxel_path_b/`) |
| Playable 2D starter | `adapters/godot/template_2d/` (`Game2DStarterScene.tscn`, `Game2DController.gd`, `Game2DHud.gd`, `Game2DCameraRig.gd`) | `template_2d/` (added via `--with-2d-template`) |
| Sample `.vsmap.json` maps | `adapters/godot/rts_template/maps/` | `rts_template/maps/` (or `template_2d/maps/`) |
| SDK lookup order in GDScript | `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` | Same dynamic `load()` probe; zero hard-coded paths |
| CLI & REST exporters | `python3 cli.py ...` and `/api/v2/maps/export-2d`, `/api/v2/maps/export-canvas2d` | Not bundled in the game project; run from Studio Repo |

## 4 Hard Footgun Guards

1. **Always opt units into `SingleQuadFast` + shared outline batching:**
   Set `unit.render_mode = SpriteStack2D.RenderMode.SINGLE_QUAD_FAST` (`1`) AND `unit.use_shared_outline_batch = true` on every runtime unit. Both default to `LEGACY_PER_SLICE` (`0`) and `false`, which bypass per-pixel terrain occlusion, X-Ray, and unified lighting parity. In clean-room scripts without `class_name`, use `unit.set("render_mode", 1)` and `unit.set("use_shared_outline_batch", true)`.
2. **Never use SDK `class_name` type annotations in user or clean-room scripts:**
   Type SDK nodes as built-in `Node2D` / `Node` and load dynamically via `load()` from the first existing directory in `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` (matching `template_2d/Game2DController.gd`).
3. **Rotate units with `set_part_angle_deg`, never `yaw_deg`:**
   Rotate articulated units via `unit.set_part_angle_deg(unit.get_root_part_id(), deg)`. On `VoxelTerrainCanvas2D`, `camera_yaw_deg` rotates the terrain camera; mutating `unit.yaw_deg` orbits the projection camera instead of turning the hull.
4. **Preserve the `129×129` VRAM budget (`249,418 B <= 262,144 B`, `1 DC`):**
   Default terrain textures fit in **`249,418 B`**: `height_wet` RGF (`133,128 B`) + `splat` RGBA8 `128×128` (`65,536 B`) + `scorch` R8 (`16,641 B`) + `fow` R8 (`16,641 B`) + packed 2-bit `tread` `256×256` (`16,384 B`) + P1 height pyramid (`1,088 B`). Keep `terrain.get_telemetry()["draw_calls"] == 1` and `vram_bytes <= 262144` (lazy turning wakes add `8,192 B` only while active -> `257,610 B <= 262,144 B`).

## Unified 2D Subsystems (`+0 DC`, `0 B` Extra VRAM)

- **Unified Lighting (`u_point_lights[16]`, `u_searchlights[4]`, `vpl_light_steps`):** Configure once on `VoxelTerrainCanvas2D` and forward via `terrain.sync_batch_2d(...)` to terrain, `SpriteStack2D`, and `MultiMeshInstance2D` swarms. Setting `vpl_light_steps >= 2` enables single-site chroma-preserving stepped lighting and automatically supersedes `shading_bands` Bayer dither.
- **Per-Pixel Cliff Occlusion, X-Ray (`tag_byte = 4`) & `clip_z_offset`:** `sprite_stack_fast.gdshader` compares per-pixel world Z against `heights_wet_tex` and writes `tag_byte = 4` (`out_a = 4.0 / 255.0`) for X-Ray silhouettes without opaque cutouts. `clip_z_offset` clips units cleanly into the ground plane across main, shadows, water reflections, and sockets.
- **Terrain-Conforming Shadows & `360°` Swarms:** Adaptive `5..48` sun-segment taps conform shadows into craters and water. `SpriteStackBatch2D` renders `y_band_height` bands via `register_swarm_asset(...)` + `set_swarm_instances(...)`, recycling bands through `free_pool` (`0` orphan leaks).
- **Tactical Layer (`fow_tex`, `tread_tex`, `scorch`, `u_tactical_rings[16]`, `u_tactical_waves[4]`):** FoW is hoisted strictly *before* `WAVE_SONIC`/`WAVE_LASER` and lighting so shroud cells (`0`) never leak silhouettes. Batch GPU uploads via `terrain.flush_tactical_textures()`.
- **P1 Conservative 2-Level Height Pyramid (`use_height_pyramid = true`):** `L1` (`8×8`) + `L2` (`32×32`) conservative max heights (`+1,088 B`) traversed by `FixAABB + Analytical 2D Grid DDA`; craters update touched blocks incrementally.
- **4-Mode `PixelPresenter2D` (`pixel_presenter_2d.gdshader`):** `nearest` (`0`, zero `SubViewport`), `sharp_bilinear` (`1`), `integer` (`2`), `crt_subtle` (`3`) with `< 1e-4 px` exact pointer inverse (`screen_to_game_px`).

## Track A vs Track B

| Track | Exporter | Output | Best For |
| :--- | :--- | :--- | :--- |
| **Track A (Autotile)** | `export-tileset` / `export-map-2d` | `wang16` or `blob47` tileset + companion maps (`normal,depth,ao`) + Godot 4.4 stacked `TileMapLayer` `.tscn` + `.tres` | Classic tile grids, lightweight mobile/web games, editor tile painting |
| **Track B (Live Terrain)** | `export-terrain-2d` | Portable `VoxelTerrainCanvas2D` scene + `.vsmap.json` + `vst2d/1` state JSON + bundled scripts | Live `360°` yaw, runtime craters, `16` lights, `4` searchlights, water, grass, FoW, X-Ray & swarms |

## Quick Commands (Studio Repo Only)

```bash
python3 cli.py install-sdk --out ../my_game/addons/voxel_path_b --with-2d-template
python3 cli.py export-tileset --biome temperate --out exports/tiles_temp --mode wang16 --maps normal,depth,ao
python3 cli.py export-map-2d map.vsmap.json --out exports/map_2d --mode blob47
python3 cli.py export-terrain-2d map.vsmap.json --out exports/terrain_2d --pitch-deg 42.8 --pixel-scale 2
```

## 4-Layer Mastery Reference Cards

- [Terrain Canvas 2D API](./references/terrain_canvas2d_api.md) — `VoxelTerrainCanvas2D` constants, exports, P1 pyramid, unified lights, searchlights, waves, water & air field (`<= 175` L).
- [SpriteStack2D, Batch & AngleCache API](./references/sprite_stack_and_batch_api.md) — `SpriteStack2D`, `SpriteStackBatch2D`, `SpriteStackAngleCache2D`, Pose Stack, `clip_z_offset`, reflections & deform (`<= 175` L).
- [PixelPresenter2D & `template_2d` Controller/HUD](./references/presenter_and_template2d.md) — `PixelPresenter2D`, `Game2DCameraRig`, `Game2DController`, `Game2DHud`, `vsplaytest/1` & `headless_scene_critic.py` (`<= 155` L).
- [`vst2d/1` Schema, Exporters & Clean-Room Snippet](./references/vst2d_and_export.md) — complete `vst2d/1` JSON schema, CLI/REST exporters, and copy-paste Godot 4.4 controller.
