---
name: voxelstack-2d-engine
description: Build, integrate, and debug VoxelStack Studio's unified 2D Voxel-Like engine in Godot 4.4 using SpriteStack2D, SpriteStackBatch2D, SpriteStackAngleCache2D, VoxelTerrainCanvas2D, vst2d/1 scene states, template_2d, and CLI exporters (export-tileset, export-map-2d, export-terrain-2d). Do NOT use for generic Godot 2D projects that do not use VoxelStack Studio addons or vst2d/1.
---

# VoxelStack 2D Engine (`Unified 2D Voxel-Like Runtime`)

Use this skill for crisp 2D voxel-like worlds combining `VoxelTerrainCanvas2D` raymarched terrain, `SpriteStack2D` articulated Path A units, `SpriteStackBatch2D` shared-outline & `MultiMeshInstance2D` swarms, `SpriteStackAngleCache2D` quantized-yaw caches, `vst2d/1` state round-trips, and Track A / Track B exporters.

## Dual-Context Paths

| Concern | Studio Repo | Exported Godot Project (`install-sdk`) |
| :--- | :--- | :--- |
| 2D SDK scripts & shaders | `adapters/godot/` (`SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`, `VoxelTerrainCanvas2D.gd`, `*.gdshader`) | `addons/sprite_stack_2d/` (sibling to `addons/voxel_path_b/`) |
| Playable 2D starter | `adapters/godot/template_2d/` (`Game2DStarterScene.tscn`, `Game2DController.gd`) | `template_2d/` (added via `--with-2d-template`) |
| Sample `.vsmap.json` maps | `adapters/godot/rts_template/maps/` | `rts_template/maps/` (or `template_2d/maps/`) |
| SDK lookup order in GDScript | `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` | Same dynamic `load()` probe; zero hard-coded paths |
| CLI & REST exporters | `python3 cli.py ...` and `/api/v2/maps/export-2d`, `/api/v2/maps/export-canvas2d` | Not bundled in the game project; run from Studio Repo |

## 4 Hard Footgun Guards

1. **Always opt units into `SingleQuadFast` + shared outline batching:**
   Set `unit.render_mode = SpriteStack2D.RenderMode.SINGLE_QUAD_FAST` (`1`) AND `unit.use_shared_outline_batch = true` on every runtime unit. Both default to `SpriteStack2D.RenderMode.LEGACY_PER_SLICE` (`0`) and `false`, which bypass per-pixel terrain occlusion, X-Ray, and unified point-light parity. In clean-room scripts without `class_name`, use `unit.set("render_mode", 1)` and `unit.set("use_shared_outline_batch", true)`.
2. **Never use SDK `class_name` type annotations in user or clean-room scripts:**
   Do not type variables as `VoxelTerrainCanvas2D`, `SpriteStack2D`, or `SpriteStackBatch2D`. Type them as built-in `Node2D` / `Node` and load dynamically via `load()` from the first existing directory in `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` (matching `template_2d/Game2DController.gd`).
3. **Rotate units with `set_part_angle_deg`, never `yaw_deg`:**
   Rotate articulated units via `unit.set_part_angle_deg(unit.get_root_part_id(), deg)`. On `VoxelTerrainCanvas2D`, `camera_yaw_deg` rotates the terrain camera; setting a unit's `yaw_deg` leaves heading-driven parts misaligned or orbits camera projection.
4. **Preserve the `129×129` VRAM budget (`249,418 B <= 262,144 B`, `1 DC`):**
   Default terrain textures fit in `249,418 B`: `height_wet` RGF (`133,128 B`) + `splat` RGBA8 `128×128` (`65,536 B`) + `scorch` R8 (`16,641 B`) + `fow` R8 (`16,641 B`) + packed 2-bit `tread` `256×256` (`16,384 B`) + P1 height pyramid (`1,088 B`). Keep `terrain.get_telemetry()["draw_calls"] == 1` and `vram_bytes <= 262144`.

## Unified 2D Subsystems

- **Unified Point Lights (`u_point_lights[16]`, `+0 DC`):**
  Up to `16` shared lights configured once via `terrain.set_point_lights(lights)` and forwarded by `terrain.sync_point_lights_to_batch(batch)` (or automatically inside `terrain.sync_batch_2d(...)`) into both terrain and unit/swarm shaders (`u_point_light_count`, `u_point_light_pos_rad[16]`, `u_point_light_col_int[16]`).
- **Per-Pixel Cliff Occlusion & X-Ray (`tag_byte = 4`):**
  `sprite_stack_fast.gdshader` samples terrain height per pixel against `heights_wet_tex`. When `encode_xray_alpha_tag` is enabled and a pixel is occluded (or `ghost_opacity < 0.999`), it writes `out_a = 4.0 / 255.0` (`tag_byte = 4`). The shared batch outline pass (`sprite_stack.gdshader`) decodes `tag_byte` in `3..6` as X-Ray without drawing harsh opaque cutouts, while `tag_byte >= 8` carries 5-bit unit IDs for inner-outline separation.
- **Terrain-Conforming Shadows & 360° `MultiMeshInstance2D` Swarms:**
  Raymarched unit/swarm shadows perform `5..48` adaptive sun-segment terrain taps (`sun_taps`) so shadows wrap cleanly into craters and onto water. `SpriteStackBatch2D` renders arbitrary prop/tree swarms via `register_swarm_asset(...)` + `set_swarm_instances(...)` in `y_band_height` bands, recycling idle `MultiMeshInstance2D` band slots through `free_pool` for zero-leak streaming. Always sync camera/sun via `batch.update_swarm_camera_and_sun(...)` (done inside `terrain.sync_batch_2d(...)`).
- **Tactical Layer (`fow_tex`, 2-bit `256^2` `tread_tex`, `u_tactical_rings[16]`):**
  - `fow_tex`: `R8` grid (`0` unexplored, `128` explored, `255` visible) with 4-tap pre-split sampling preventing false explored halos on `255 <-> 0` borders. Static props opt into explored visibility with `fow_visible_in_explored = true` (swarm flag bit `1`, e.g., `flags = 2`).
  - `tread_tex`: cell-centered, edge-clamped 2-bit packed `R8` buffer (`256×256` logical pixels -> `64×256` bytes = `16,384 B` for `129×129` maps) stamped via `terrain.stamp_tread_mark(...)` / `terrain.stamp_tread_segment(...)`.
  - `u_tactical_rings[16]`: up to `16` terrain-projected vector rings (solid or dashed) via `terrain.set_tactical_rings(rings)`.
  - Batch GPU uploads once per tick with `terrain.flush_tactical_textures()`.
- **P1 Conservative 2-Level Height Pyramid (`use_height_pyramid`):**
  Enabled by default (`terrain.use_height_pyramid = true`). Stores `L1` (`PYR_B1 = 8`, `16×16`) and `L2` (`PYR_B2 = 4`, `4×4`) conservative max-height textures (`PYR_MARGIN = 0.05`, `1,088 B` total on `129×129`) traversed via `FixAABB + Analytical 2D Grid DDA` in `voxel_terrain_canvas2d.gdshader`. Crater carving updates only touched blocks incrementally. Check stats with `terrain.get_pyramid_stats()`.
- **Modulation Parity in Batched Mode:**
  When dimming batched units with `unit.modulate`, `SpriteStackBatch2D` forwards RGB while pinning alpha to `1.0` so `blend_disabled` ID/X-Ray alpha tags (`tag_byte = 4`, `8..240`) stay intact; batch-level alpha modulation (`batch.modulate.a`) applies uniformly to opaque body and X-Ray pixels even when `inner_outline_enabled == true`.

## Track A vs Track B

| Track | Exporter | Output | Best For |
| :--- | :--- | :--- | :--- |
| **Track A (Autotile)** | `export-tileset` / `export-map-2d` | `wang16` or `blob47` tileset + companion maps (`normal,depth,ao`) + Godot 4.4 stacked `TileMapLayer` `.tscn` + `.tres` | Classic tile grids, lightweight 2D mobile/web games, custom tile editing in Godot |
| **Track B (Live Terrain)** | `export-terrain-2d` | Portable `VoxelTerrainCanvas2D` scene + `.vsmap.json` + `vst2d/1` state JSON + optional bundled scripts | Dynamic 360° camera yaw, real-time craters, unified `16`-light shading, X-Ray, FoW, treads & swarms |

## Quick Commands (Studio Repo Only)

```bash
# Install 2D SDK (+ sibling sprite_stack_2d/) and playable starter template into a Godot project
python3 cli.py install-sdk --out ../my_game/addons/voxel_path_b --with-2d-template

# Track A: voxel-baked biome tileset & TileMapLayer scene
python3 cli.py export-tileset --biome temperate --out exports/tiles_temp --mode wang16 --maps normal,depth,ao
python3 cli.py export-map-2d map.vsmap.json --out exports/map_2d --mode blob47

# Track B: live VoxelTerrainCanvas2D + vst2d/1 bundle
python3 cli.py export-terrain-2d map.vsmap.json --out exports/terrain_2d --pitch-deg 42.8 --pixel-scale 2
```

## References

- [Unified 2D GDScript API Reference](./references/unified_2d_api.md) — verified public `func`, `@export var`, `const`, and `enum` signatures for `VoxelTerrainCanvas2D`, `SpriteStack2D` (incl. `v1.6.2` opt-in `deform_*`, `SpringVec3`, `curved_soft_ink`, `form_preserving_emissive`), `SpriteStackBatch2D`, `SpriteStackAngleCache2D`, and `Game2DController`.
- [`vst2d/1` Schema, Exporters & Clean-Room Godot 4.4 Snippet](./references/vst2d_and_export.md) — complete `vst2d/1` JSON schema, exact `cli.py` flags, `/api/v2/maps/export-2d` & `/api/v2/maps/export-canvas2d` REST endpoints, and a copy-paste exported-project GDScript controller.
