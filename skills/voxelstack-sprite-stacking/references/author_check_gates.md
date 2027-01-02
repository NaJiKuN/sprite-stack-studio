# Closed-Loop `author-check`, `aesthetic_qa`, `G5` & `31` Repair Hints

Sources of truth: `cli.py`, `engine/aesthetic_qa.py`, `engine/agent_loop.py`, `engine/inverse_ref.py`, `engine/motion_qa.py`, `engine/ply_dsl.py`, `engine/roster_builder.py`, `engine/spritesheet_exporter.py`.

## 1. CLI & REST Entry Points

```bash
python3 cli.py author-check <source> [--out <dir>] [--role infantry|vehicle|aircraft|building|any] [--biome temperate|desert|arctic|urban_ruins|archipelago] [--yaw 45.0] [--elev <deg>] [--preset armor] [--asset-id <id>] [--drop-floating] [--ref <ref.png>] [--color-bands <json>] [--arcs <clip>] [--focus <bone|part>] [--changes] [--vfx-frames 8] [--gif]
python3 cli.py look-round <source> --out <dir> [--biome temperate|desert|arctic|urban_ruins|archipelago] [--yaw 45.0] [--elev <deg>] [--asset-id <id>] [--ref <ref.png>] [--color-bands <json>] [--arcs <clip>] [--focus <bone|part>] [--changes] [--orientation-review] [--category <cat>]
python3 cli.py validate-asset <vsvox_file> [--role infantry|vehicle|aircraft|building|any] [--json]
```

REST (`server_routers/csg_ref.py`): `POST /api/v2/llm/author-check` (`biome`, `auto_repair`), `POST /api/v2/ref/look-round`, `POST /api/v2/validate-asset`.
When given `vsply/1` or `vscsg/1-2` JSON, `author-check` compiles `.vsvox` first so `look-round` runs in `vsvox_ndotl` mode (never raw `vscsg_ao_light` false positives).

## 2. Compact `author-check` JSON & 5-Metric Look-Round Gates

| Metric / Field | Pass Bar | Root Meaning |
| :--- | :--- | :--- |
| `ok` | `true` | `validate_asset.ok && !baked_shadow_audit.warning_flagged` |
| `baked_mode` / `baked_warn` | `"vsvox_ndotl"` / `false` | Rejects baked directional `N.L` shading (`baked_shadow_corr <= 0.65`) |
| `l_span` (`oklab_l_span`) | `>= 0.18` | Light/dark material value separation |
| `speckle` (`orphan_speckle_ratio`) | Low | Isolated single-pixel albedo noise |
| `flat_cutout` (`max_region`) | `<= 0.025` (`2.5%`) | Flags un-extruded flat billboard slabs |
| `gap28` / `sub_draws` | `<= 0.05` | `28°` low-angle see-through gap ratio & `recommended_sub_draws` |
| `aesthetic_qa` (`--biome`) | `weighted_de >= 0.12`, `p25_de >= 0.06`, `fg_1x_px >= 16`, `mass_retention >= 0.70`, `largest_cc_ratio >= 0.85`, `brick_flagged == false` | 2D Track B biome ground contrast, `1x` gameplay legibility, chroma (`median <= 0.22`, `p90 <= 0.26`), non-brick form |
| `diag_codes` / `repair_hints` | Empty for clean ship | Top diagnostic codes and deterministic repair hints |

## 3. Role Budgets (`engine/roster_builder.py:validate_vsvox_file`)

| Role | Hard Limits (Errors) | Advisory Warnings |
| :--- | :--- | :--- |
| Any non-building | `total_skin <= 58,000` (`ASSET_SKIN_BUDGET`); per-part `<= 58,000`; `Z * frames <= MAX_STACKED_Z` | `MISSING_PRECOMPUTED_DF` |
| `infantry` | `max_dim <= 28` (`INFANTRY_MAX_DIM`, protects 32 px Slab Tier) | `total_skin > 8,000` (`INFANTRY_HIGH_SKIN`) |
| `vehicle` | `max_dim <= 64` (`VEHICLE_MAX_DIM`) | `total_skin > 24,000` (`VEHICLE_HIGH_SKIN`) |
| `aircraft` | `>= 1` part with `caster_layer_default == 1` (`AIRCRAFT_MISSING_LAYER1`) | Missing `has_true_underside` (`AIRCRAFT_NO_UNDERSIDE`) |
| `building` | — | `total_skin > 58,000` (promotes to RGBA8 / 2x VRAM), `BUILDING_RGBA8` |

## 4. Complete `31`-Code Diagnostic Repair Map (`REPAIR_HINTS`)

| Diagnostic Code | Root Cause | Exact Repair |
| :--- | :--- | :--- |
| `ATLAS_CLIPPING` | Projected atlas cell exceeds `254 px` | Shrink XY/Z footprint or raise `sun_el_deg` so cells fit `<= 254 px` |
| `BAKED_SHADOW` | `baked_shadow_corr > 0.65` in albedo | Remove painted directional shading/shadows from albedo; keep flat unlit colors |
| `BOUNDS_EXCEEDED` | Coords outside `[-512, 512]` or extent `> 256` | Keep coords in `[-512, 512]` and part/rect/canvas extents `<= 256` voxels |
| `CSG_ERROR` | Malformed `vscsg/1-2` op, hierarchy, or socket | Fix primitive params, `parent_id` tree, or socket parent references |
| `FLAT_CUTOUT` | Un-extruded flat slab `> 2.5%` | Add z-relief, bevels, chamfers, or stepped extrusions |
| `FLOATING_COMPONENT` | `> 1` 26-connected voxel island | Bridge disconnected islands or compile with `--drop-floating` |
| `FLOATING_PIVOT` | Pivot `> 2.5` vox from parent/own geometry | Move child `attach_xyz` or `anchor_pin` within `2.5` vox of parent geometry |
| `GROUND_Z_DETACHED` | Ground root `min_world_z` outside `[-0.5, +1.5]` | Seat root ground-layer part inside `[-0.5, +1.5]` vox (or run `craft_auto_repair`) |
| `HIDDEN_CRITICAL_FEATURE` | `review.keep` feature 100% occluded | Shift occluded feature outward or adjust pose past the occluding part |
| `HIGH_BOIL` | A-B-A flicker `> 0.03` idle / `> 0.08` general | Enable `snap_voxel_bob: true` on clips or soften fractional bob |
| `INVALID_HEIGHT` | Non-positive / non-finite extrusion height | Set `height`/`extrude`/`z_height` to finite value in `(0, 256]` |
| `INVALID_NUMBER` | `NaN`, `Inf`, boolean, or out-of-range numeric | Replace with finite numeric value inside schema range |
| `KEEP_FEATURE_BELOW_MIN` | `review.keep` visible pixels `< min_px` | Thicken or reposition feature so visible px meet `min_px` across views |
| `LIMB_SELF_INTERSECTION` | Multi-bone/part interpenetration in clip | Adjust joint pivot, shorten overlapping bone, or widen lateral stride clearance |
| `LIMB_TIGHT_CLEARANCE` | Narrow gap between adjacent animated limbs | Increase lateral gap between neighboring limbs or trim inner faces |
| `LOW_ANGLE_GAP` | `28°` see-through slicing gap `> 0.05` | Fill vertical side gaps or raise slice height / use `recommended_sub_draws` |
| `LOW_OKLAB_L_SPAN` | `oklab_l_span < 0.18` | Increase light/dark material contrast so `L_span >= 0.18` |
| `LOW_TEAM_MASK` | `< 1%` skin voxels tagged `team` | Tag `>= 1%` of skin voxels with `team: 1.0` (`'T'` glyph or `team_color` mask) |
| `PLY_ERROR` | Malformed `vsply/1` schema, glyph, or op | Fix schema fields, legend glyphs, layer ops, or parent references |
| `SIBLING_REST_OVERLAP` | Non-parent/child overlap `> max(32, 35%)` | Separate sibling parts or reparent nested sub-parts |
| `THIN_RUN` | Occupied voxels not in any `2x2` block | Thicken 1-vox walls/struts/barrels to `>= 2x2` so they hold at `45°` |
| `UNEVEN_GROUND_SPEED` | Grounded foot displacement `uneven > 0.25` | Keep grounded foot displacement per frame duration uniform across L/R strides |
| `GAP_WELDABLE` | Detached island within `1-2` vox gap | Recompile with `--weld-gaps 1|2` instead of destructive `--drop-floating` |
| `SIGHTLINE_BLOCKED` | Expected `hoop`/`frame`/`arch` opening plugged | Clear opening voxels or enable `--exterior-outline-only` |
| `LOW_MATERIAL_CONTRAST` | Adjacent materials `L1 RGB < 70` on `>= 50%` | Increase RGB separation (`L1 >= 70`) between distinct adjacent material tags |
| `THIN_THUMBNAIL_FEATURE` | Narrow protrusion outside `4x4` core | Thicken narrow protrusions to `>= 4x4 px` core support |
| `GAIT_BROKEN` | Walk missing stance/counter-swing/swap | Anchor joints to torso, ground 1 foot/frame, enforce arm-leg counter-swing |
| `MOTION_RECOLOR_ONLY` | Color swap on frozen silhouette (`occ_xor == 0`) | Animate real voxel geometry/rig transforms rather than recoloring static pixels |
| `ONE_FRAME_FLICKER` | Isolated `<= 3x3` pixel speck in 1 frame | Remove transient single-frame specks or snap fractional offsets |
| `IDENTITY_DRIFT` | Cross-view height/palette/handedness drift | Keep head/torso/leg ratios, palette overlap, and handedness locked across views |
| `PROTECTED_REGION_VIOLATION` | Auto-repair mutated outside mask `+ 1 px` | Confine repair inside `allowed_region_mask` and preserve root pivot/durations |

## 5. `G5 Multi-Cue Visual Diff`, Convex `AO` Guard & Blender Bridge

- **`G5` (`--ref` on `look-round`/`author-check`):** Uniform isotropic `128×128` bbox fit -> Internal Sobel F1 (`edge_erode_px` `3 -> 1 -> 0` thin-sprite fallback) + vertical-flip `baseline_f1` + chromatic HSV color bands (`--color-bands`) + 2D convex-hull `hull_only_iou`. Writes `multi_cue_diff.json` + 4-panel PNG; stdout stays `<= 40` lines. Keep `>= 1` transparent voxel margin; match `--yaw`/`--elev` before comparing turnarounds.
- **Convex-Staircase `AO` Guard (`engine/maps.py:compute_voxel_ao`):** Opt-in `tangent_plane_guard=True` (`tangent_plane_threshold=0.75`) discards taps unless `dot(offset_raw_vox, n) > 0.75`, removing false sphere/ramp self-occlusion while keeping concave corner darkening (`False` default for golden parity).
- **Blender Bridge (`adapters/blender/export_vsvox_from_blender.py`):** Reuses `voxelize_mesh_to_grid()` + `export_vsvox_to_path_a()` with smallest-island color priority so eyes/visors/badges overwrite hull voxels; works headlessly without `bpy`.

## 6. Infantry Motion QA, Lossless Export & Anti-Goodhart Discipline

- **Role Separation (`Modeler -> Animator -> Critic`):** Start from `extends: "infantry_humanoid"` + kits -> inspect `--focus head` -> author `2-Bone IK` + `snap_voxel_bob: true` + negative `hip_bob_z` -> verify `--arcs walk` and `--changes` against `<out>/.look_round_cache/`.
- **Motion QA (`engine/motion_qa.py`):** Persists `ground_speed`, `boil`, `events`, `durations_ms` in `<asset>.vsvox.json["motion_meta"]` (`0 B` diff on `engine/vsvox.py`). `export-spritesheet` emits `_aseprite.json` (by default), Godot `.tres`, and `_sheet.json` with `events` & `ground_speed`.
- **2x HD & Round-Trip Checks:**
  - `export-path-a --hd-subpixel-2x` -> symmetric 4-pass `±0.25` 3D-normal + `z±1` EPX+ (`sizes/<aid>@2x/`, `0` off-palette, `0.000` orbit wobble); `import-slices` preserves `attach_z_phys` & `canonical_dz`.
  - `export-spritesheet --hd-subpixel-2x` (`.vsvox` only; rejected on `vsvfx/1`) -> `IoU = 1.0000`, `n4 == 4` pinhole close.
  - `export-single-html --presenter nearest|sharp_bilinear|integer|crt_subtle` -> WebGL2 & `< 45 KB` Canvas2D offline viewers.
- **Anti-Goodhart Rule:** Never optimize a single numeric metric at the expense of readability; pair `author-check` + `aesthetic_qa` + `agent_loop` auto-repair (`max_iters <= 4`, automatic rollback on regression) with direct visual review of rendered contact strips and `640×360` `2×2` in-situ proof boards.

Return to [SKILL.md](../SKILL.md). For 2D `vsvfx/1` craft (15-row defect table & `24` presets), use the `voxelstack-vfx-motion-tactical` skill; for MCP 12-tool workflows, use `voxelstack-ai-craft-mcp`.
