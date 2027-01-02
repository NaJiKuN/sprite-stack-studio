# Closed-Loop `author-check`, `look-round` & `validate-asset` Gates

Sources of truth: `cli.py`, `engine/inverse_ref.py`, `engine/motion_qa.py`, `engine/ply_dsl.py`, `engine/roster_builder.py`, `engine/spritesheet_exporter.py`.

## 1. CLI Commands & REST Endpoints

```bash
python3 cli.py author-check <source> [--out <dir>] [--role infantry|vehicle|aircraft|building|any] [--biome temperate|desert|arctic|urban_ruins|archipelago] [--yaw 45.0] [--elev <deg>] [--preset armor] [--asset-id <id>] [--drop-floating] [--arcs <clip>] [--focus <bone|part>] [--changes]
python3 cli.py look-round <source> --out <dir> [--biome temperate|desert|arctic|urban_ruins|archipelago] [--yaw 45.0] [--elev <deg>] [--asset-id <id>] [--arcs <clip>] [--focus <bone|part>] [--changes]
python3 cli.py validate-asset <vsvox_file> [--role infantry|vehicle|aircraft|building|any] [--json]
```

REST equivalents (`server_routers/csg_ref.py`):
- `POST /api/v2/llm/author-check`
- `POST /api/v2/ref/look-round`
- `POST /api/v2/validate-asset`

When given a `.json` spec (`vsply/1`, `vscsg/1`, or `vscsg/2`), `author-check` compiles `.vsvox` first so `look-round` runs in `vsvox_ndotl` mode (never raw `vscsg_ao_light` false positives).

## 2. Compact `author-check` JSON Output Contract

| Field | Meaning |
| --- | --- |
| `ok` | `validate_asset.ok && !baked_shadow_audit.warning_flagged` |
| `asset_id`, `schema`, `vsvox`, `strip` | Asset identifiers and output artifact paths |
| `baked_mode` | `"vsvox_ndotl"` (for `.vsvox` input) or `"vscsg_ao_light"` |
| `baked_warn` | `true` when `baked_shadow_corr > 0.65` |
| `l_span` | `oklab_l_span` (warning if `< 0.18`) |
| `speckle` | `orphan_speckle_ratio` |
| `flat_cutout` | `flat_cutout_mass_ratio` (warning if `max_region > 2.5%`) |
| `gap28` | `angle_audit.low_angle_gap_ratio_28deg` (warning hint if `> 0.05`) |
| `sub_draws` | `angle_audit.recommended_sub_draws` |
| `parts`, `bytes` | Part count and `.vsvox` byte size |
| `error_count`, `warn_count` | Totals across validation and look-round |
| `errors`, `warnings` | Top 2 errors and top 2 warnings |
| `diag_codes`, `repair_hints` | Top 4 diagnostic codes and top 3 deterministic repair hints |

## 3. `look_round_audit.json` 5-Metric Audit

| Metric Key | Threshold / Gate | Notes |
| --- | --- | --- |
| `baked_shadow_audit` | `warning_flagged == false` (`baked_shadow_corr <= 0.65`) | Rejects directional `N.L` baked into raw albedo (`mode: "vsvox_ndotl"`) |
| `oklab_l_span` | `>= 0.18` (`oklab_l_span_warning == false`) | Ensures readable light/dark value separation |
| `orphan_speckle_ratio` | Keep low | Fraction of isolated single-pixel albedo speckles |
| `flat_cutout_mass_ratio` / `flat_cutout_max_region_ratio` | `max_region <= 0.025` (`2.5%`) | Flags un-extruded flat billboard slabs |
| `angle_audit` | `low_angle_deg: 28.0`, `gameplay_angle_deg: 42.8` | Reports `low_angle_gap_ratio_28deg`, `recommended_sub_draws`, `silhouette_fill_ratio_42deg` |

## 4. `validate-asset` Role Budgets & Codes (`engine/roster_builder.py`)

| Role | Hard Limits (Errors) | Advisory Warnings |
| --- | --- | --- |
| Any non-building | `total_skin <= 58,000` (`ASSET_SKIN_BUDGET`); per-part `skin_count <= 58,000` (`PART_SKIN_BUDGET`); `Z * frames <= MAX_STACKED_Z` | `MISSING_PRECOMPUTED_DF` |
| `infantry` | `max_dim <= 28` (`INFANTRY_MAX_DIM`, protects 32 px Slab Tier) | `total_skin > 8,000` (`INFANTRY_HIGH_SKIN`) |
| `vehicle` | `max_dim <= 64` (`VEHICLE_MAX_DIM`) | `total_skin > 24,000` (`VEHICLE_HIGH_SKIN`) |
| `aircraft` | `>= 1` part with `caster_layer_default == 1` (`AIRCRAFT_MISSING_LAYER1`) | Missing `has_true_underside` (`AIRCRAFT_NO_UNDERSIDE`) |
| `building` | — | `total_skin > 58,000` (`BUILDING_SKIN_BUDGET`, promotes to RGBA8 / 2x VRAM), `BUILDING_RGBA8` |

Other `validate-asset` codes: `FILE_NOT_FOUND`, `NO_PARTS`, `PART_DIMS_OUT_OF_RANGE`, `PART_EMPTY_OCC`, `INVALID_MATERIAL_ID`, `INVALID_MATERIAL_LUT`, `SOCKET_MISSING_ID`, `SOCKET_DUPLICATE_ID`, `SOCKET_INVALID_KIND`, `SOCKET_DELTA_OOB`.

## 5. Structural Rig Audit Codes (`audit_rig_geometry`)

Shared across `CompiledCsgPart[]` and decoded `.vsvox` parts (`engine/ply_dsl.py`):

| Code | Severity | Condition | Repair Hint |
| --- | --- | --- | --- |
| `FLOATING_PIVOT` | `warning` | Child joint pivot `> 2.5` vox from parent or own geometry, or root pivot `> 2.5` vox outside own AABB | Move child `attach_xyz` or `anchor_pin` within `2.5` vox of parent geometry |
| `GROUND_Z_DETACHED` | `warning` | Non-aircraft ground-layer `min_world_z` outside `[-0.5, +1.5]` vox | Seat root ground-layer part inside `[-0.5, +1.5]` vox |
| `SIBLING_REST_OVERLAP` | `warning` | Non-parent/child parts overlap `> max(32, 35% of smaller part)` voxels at rest | Separate sibling parts or reparent nested sub-parts |
| `THIN_RUN` | `warning` | Occupied voxels not belonging to any `2x2` occupied block | Thicken 1-vox walls/struts to at least `2x2` |
| `FLOATING_COMPONENT` | `warning` | `> 1` 26-connected voxel component in a part | Bridge disconnected islands or compile with `--drop-floating` |

## 6. Lossless Round-Trip Checklist

- `export-path-a` -> `import-slices`: verify `attach_z_phys` is preserved on child parts, `canonical_dz` matches, `z_remap_lut` deduplicates identical 4-map slices, and `ao_strength` defaults to `0.0` when Path A metadata marks AO baked. Optional `--hd-subpixel-2x` runs symmetric 4-pass `±0.25` 3D-normal + `z±1`-guided EPX+ refinement (`sizes/<aid>@2x/`, `0` off-palette pixels, `0.000` turret orbit wobble, frame-clamped `slices_per_frame`).
- `export-spritesheet`: optional `--hd-subpixel-2x` (`.vsvox` inputs only; rejected cleanly on `vsvfx/1` JSON) interleaves 4 symmetric quarter-pixel DDA passes (`±0.25`) with pose-hash memoization, strictly `n4 == 4` interior pinhole closing, and `IoU = 1.0000` on oblique `15°/30°/45°` silhouettes.
- `export-aseprite` -> `import-slices`: verify hidden `@meta` layer retains `pivot`, `sockets`, `socket_deltas`, `clips`, and `canonical_dz` even if layers are reordered.
- `export-single-html --mode webgl2|canvas2d`: verify `window.VoxelViewer.setClip()`, `seek()`, `setMood()`, and `getMetrics()` work headlessly with zero external network fetches. Optional `--presenter` (`nearest|sharp_bilinear|integer|crt_subtle`, default `nearest`) configures the 4-mode `PixelPresenter2D` composite (WebGL2 & `< 45 KB` Canvas2D).

## 7. `G5 Multi-Cue Visual Diff` (`--ref`), Convex `AO` Guard, Blender Bridge & Pitfalls

### `G5 Multi-Cue Visual Diff` (`engine/inverse_ref.py:compute_multi_cue_visual_diff`)

```bash
python3 cli.py look-round <source> --out <dir> --ref <ref.png> [--color-bands <bands.json_or_inline>]
python3 cli.py author-check <source> --out <dir> --role any --ref <ref.png> [--color-bands <bands.json_or_inline>]
```

- **Pipeline:** uniform-scale isotropic bbox registration into `128×128` (`canvas_size=128`, preserves aspect ratio errors) -> Internal Sobel Edge F1 (`sobel_radius=2`, `edge_erode_px=3` with automatic thin-sprite fallback `3 px -> 1 px -> 0 px` logged in `effective_erode_px`) + vertical-flip `baseline_f1` & `f1_lift` -> HSV color bands (auto-extracts chromatic-only pixels `S >= 0.25, V >= 0.20`, excludes `< 2%` coverage, supports wraparound `h_min > h_max`) -> 2D convex-hull `hull_only_iou`.
- **Outputs:** writes full breakdown to `out_dir/multi_cue_diff.json` and 4-panel visual strip to `out_dir/multi_cue_diff.png`. On `author-check --ref`, stdout carries only the compact `multi_cue_summary` (`silhouette_iou`, `internal_sobel_f1`, `baseline_f1`, `hull_only_iou`, `max_hsv_shift`, `panel_path`) and compacts to 1 line whenever pretty JSON would exceed **`40` lines**.
- **Negative controls & pitfalls:**
  - Always pass `--color-bands` as an inline JSON array starting with `[` or a valid file path (malformed/empty/`NaN`/`Inf`/`bool` values exit `1` cleanly).
  - Non-empty flat silhouettes keep `internal_sobel_f1 = 1.0`, while both-empty alpha inputs return `0.0` across all Sobel metrics.
  - **`1`-voxel bounding margin rule:** keep at least `1` transparent voxel margin inside reference/authored grids so Sobel/bbox cropping and `Scale2x` outline extraction never clip edge detail.
  - **`3-View Turnaround` pitfall:** never average or blindly overlay front/side/top turnarounds onto mismatched perspective angles; match `--yaw`/`--elev` and orthographic framing before interpreting `G5` `silhouette_iou` or `aspect_ratio_err`.

### Convex-Staircase `AO` Guard (`engine/maps.py:compute_voxel_ao`)

- Opt-in parameters: `compute_voxel_ao(occ, radius=2, normals=None, *, tangent_plane_guard=False, tangent_plane_threshold=0.75)`.
- When `tangent_plane_guard=True`, neighbor taps are discarded unless `dot(offset_raw_vox, n) > 0.75` (eliminates false self-occlusion along curved convex spheres and `2:1` stepped ramps while keeping concave corner darkening intact). Default remains `False` for zero drift on golden assets.

### Blender Bridge (`adapters/blender/export_vsvox_from_blender.py`)

- Reuses `engine.mesh_voxelizer.voxelize_mesh_to_grid()` for watertight 3-axis occupancy and `engine.spritesheet_exporter.export_vsvox_to_path_a()` for Path A export (no re-implemented ray-parity).
- **Smallest-island color priority:** sorts mesh islands descending by AABB/surface size (largest first -> smallest last) so eyes, visors, badges, and headlights always overwrite overlapping hull voxels for `rgb`, `material_id`, `emissive`, and `team_mask`.
- Pure Python/NumPy core (`bpy` import guarded with `try/except ImportError`) supports multi-part hierarchy (`parent_id`, `attach_xyz`, `pivot_xyz`), `socket_*` / `VS_SOCKET_*` empties, and `clips[]`; verified offline by `tests/test_v162_blender_bridge.py`.

## 8. Infantry Craft & Motion QA (`Modeler -> Animator -> Critic`)

### Role Separation Workflow
1. **Modeler:** Start from `extends: "infantry_humanoid"` + modular Kits (`sculpted_head` non-spherical jaw/brow/visor, `combat_helmet`, `assault_rifle`, `shoulder_pauldron`, `tactical_cloak`, `field_backpack`). Keep limbs and barrels `>= 2x2` vox and inspect proportions with `--focus head` before animating.
2. **Animator:** Author locomotion/combat clips with `2-Bone IK` and safe AST expressions. Enable `snap_voxel_bob: true` on `idle` to eliminate fractional pixel boil. Use inverted-pendulum negative `hip_bob_z` on stride peaks (e.g. `"-0.35 * abs(sin(p))"`) so stance feet remain planted. Inspect trajectories with `--arcs walk`.
3. **Critic:** Run `author-check` with `--role infantry` and `--changes` to verify only modified angles against `<out>/.look_round_cache/`, confirm `review.keep` features stay readable across views, and resolve every `diag_codes[]` hint.

### Motion QA Metrics (`engine/motion_qa.py`)

Extended rig/QA metadata is persisted additively under `<asset>.vsvox.json["motion_meta"]` (keeping `engine/vsvox.py` unchanged).

| Metric / Code | Rule / Threshold | Meaning & Repair |
| --- | --- | --- |
| `ground_speed` | `uneven <= 0.25` (`stride_samples >= 2`) | Horizontal grounded foot speed (`vox_per_s`, `px_per_s`, `px_per_s_iso_y`, `source`: `rig_ik` or `voxel_foot_fallback`). Warns `UNEVEN_GROUND_SPEED` on asymmetric or sliding strides. |
| `boil` | `<= 0.03` (`idle`), `<= 0.08` (general) | Interior 3-frame A-B-A flicker ratio (color tol `4/255`, excludes `emissive > 0.15`). Warns `HIGH_BOIL`; fix with `snap_voxel_bob: true`. |
| `KEEP_FEATURE_BELOW_MIN` | `visible_px >= min_px` | `review.keep` entry (`tag`/`part`/`bone`, `min_px`, `views`, `strict`) fell below minimum visible pixels. Thicken or reposition feature. |
| `HIDDEN_CRITICAL_FEATURE` | `projected_px > 0 && visible_px == 0` | Critical feature is completely occluded behind another part (`occluded_by`). Shift outward or adjust pose. |

`review.keep` / `hidden` violations emit warnings by default and fail `author-check` `ok` (`severity: "error"`) when `"strict": true` is set inside `review`.

### Token-Efficient Iteration Flags
- `--arcs <clip>` -> writes `motion_arcs_<clip>.png` (cool-to-warm ghosted 3/4 + side frames, socket/IK/head tracks, and labeled `events`).
- `--focus <bone|part>` -> writes `focus_<target>.png` (`6x NEAREST` padded crops across `0°/45°/90°/180°` matching tag, part, or bone).
- `--changes` -> diffs current renders against `<out>/.look_round_cache/` and writes `changes_strip.png` (`Before | After | Diff`) for changed angles only (`is_baseline: true` on first run).

### Spritesheet Event & Duration Export

```bash
python3 cli.py export-spritesheet <vsvox_file> --out <dir> [--aseprite-json | --no-aseprite-json]
```

Auto-loads `<asset>.vsvox.json["motion_meta"]` and exports `events`, `durations_ms`, and `ground_speed` across:
- `<aid>_aseprite.json` (enabled by default; `frames[].duration` in ms, `meta.frameTags[]`, `meta.events[]`, `meta.ground_speed`)
- Godot `<aid>_frames.tres` (relative per-frame `duration` when durations vary)
- `<aid>_sheet.json` (`clips`, `ground_speed`, `events`, `aseprite_json`)

## 9. Iterative AI Pixel VFX Craft Workflow & 15-Row Defect Critique Table (`v1.6.8`)

Clean-room workflow and craft guidance for authoring `vsvfx/1` effects (MIT inspiration credit: `patch-gg/pixelfx` — zero copied code, zero external deps, zero `ffmpeg`).

### Iterative Craft Loop

1. **1-Line Art Direction:** State the gameplay beat, silhouette shape, dominant `VFX_RAMPS` key (e.g., `fire`, `frost`, `electric`, `poison`, `arcane`), `loop` vs one-shot, and target timing (`windup_s -> release_s -> hits[] -> recovery_s`).
2. **Draft 3–5 Variants:** Author compact specs (e.g., `fire_torch.vsvfx.json` or `melee_slash.vsvfx.json`) using `extends`, `ramp_preset`, `fade_mode` (`alpha`/`bayer4`/`shrink`), `ease`, `glow_k`, and `act` choreography. Keep `palette_id` explicit when palette-locked output is required, or omit inherited `palette_id` when overriding via `ramp_preset`.
3. **Render Contact Strip & GIF:** Run `cli.py author-check` with `--vfx-frames 8` and `--gif` to emit an 8-panel strip (`1x` + `4x NEAREST`) and an animated pure-Pillow preview (`effect_preview.gif`, quantized with `FASTOCTREE` + `Dither.NONE` at `1x` before `4x NEAREST` upscale).
   ```bash
   python3 cli.py author-check fire_torch.vsvfx.json --out ./out_vfx --vfx-frames 8 --gif
   ```
4. **Visual Critique via 15-Row Defect Table:** Inspect the strip and GIF against every row below and fix root causes rather than masking symptoms with higher particle counts.
5. **Refine ×3:** Adjust envelopes, ramps, timing curves, bounds, and layering over up to 3 focused passes while re-rendering after each pass.
6. **`author-check` Visual QA (`64 px`):** Verify the advisory `visual_qa` report (`cell_px = 64`, `clamp_radius = False`):
   - `clip_ok`: zero edge-touching silhouette frames across sampled frames (excludes ambient `light_pulse`).
   - `climax_nonempty_ok`: peak foreground pixel count `> 0`.
   - `end_empty_ok` (one-shots only): terminal frame empty and no hard-cut tail (`0 ms` or `5 ms` before end).
   - `loop_seam_ratio` (loops only): non-empty `t = 0`, exact periodicity at `t = period`, and `diff(period - 0.005, 0) / union_px <= 0.08`.
7. **Live `vsvfx/1` or Transparent RGBA SpriteSheet Export:** Keep the verified JSON for live runtime rendering, or bake straight-alpha `melee_slash_sheet.png` + `_sheet.json` + `_aseprite.json` (with `meta.act`):
   ```bash
   python3 cli.py export-spritesheet melee_slash.vsvfx.json --out ./out_sheet --fps 12 --cell-size 64 --frames 0
   ```

### 15-Row Pixel VFX Defect Table

| # | Symptom | Root Cause | Exact `vsvfx/1` Fix |
| :-: | :--- | :--- | :--- |
| 1 | Edge clipping | `ring`/`arc`/`flash` radius or ballistic reach exceeds `64 px` cell | Lower `radius_px` (`<= 18`), `flash` (`<= 11`), or travel speed so `visual_qa.clip_ok == true` |
| 2 | Muddied semi-alpha | Soft linear opacity blends foreground colors into dirty midtones | Switch `fade_mode` to `"bayer4"` (screen-door dither) or `"shrink"` for crisp pixel edges |
| 3 | Erased dark ink outline | Bayer dither applied before outline plugs interior holes with `#0b0f14` or drops silhouette | Use built-in pre-dither exterior outline (`fade_mode: "bayer4"`); keep `outline_px >= 1` |
| 4 | Loop blink / seam pop | Loop nodes fade to zero at `t = period` or particles restart in unison | Set `loop: true` with valid `loop_period_s >= 0.05` (staggered phase + `vfx_loop_noise`); verify `loop_seam_ratio <= 0.08` |
| 5 | Flat linear timing | Constant-velocity expansion feels mechanical and weightless | Set `ease` to `"outExpo"`/`"outQuart"` (burst/slash), `"inBack"` (dash), `"outBounce"` (pickup), or `"outQuad"` |
| 6 | Unpaletted ramp banding | Ad-hoc hex stops collapse under Oklab snapping or shift luminance unevenly | Bind one of the `25` `VFX_RAMPS` via `ramp_preset` and match `palette_id` (or clear `palette_id: null` for true hue) |
| 7 | Weak anticipation / windup | Effect jumps straight to full blast with no readable telegraph | Add `act` with non-zero `windup_s` before `release_s` (one-shots only; hard-rejected on `loop: true`) |
| 8 | Zero impact punctuation | Climax frame lacks hit-flash, micro-freeze, or camera kick | Add `act.hits[]` (`t_s`, `hit_flash_s`, `hitstop_s`, `camera_kick_px`, `kick_s = 0.16`); note non-empty `act.hits` supersedes root `game_feel` |
| 9 | Unreadable silhouette on mid-bg | Low value contrast or missing dark border against terrain | Use a bright-to-dark `ramp_preset` (high L-span), `outline_px: 1`, and modest behind-ink `glow_k` (`0.35–0.70`) |
| 10 | Oversized 1px speck strobing | Tiny particles toggle position/Bayer pattern randomly every frame | Keep `fade_mode: "bayer4"` (uses stable `(pi & 3, (pi >> 2) & 3)` on `1×1` specks) and reduce erratic high-speed jitter |
| 11 | Double-shrunk flash | Applying alpha shrink twice collapses flash core prematurely | Rely on single-pass `fade_mode: "shrink"` (do not stack extra tiny `scale` decay on short `flash` nodes) |
| 12 | Dark alpha-halo fringe on transparent PNG | Premultiplied or naive RGB+alpha glow darkens semi-transparent pixels | Export via `export-spritesheet` (unpremultiplied straight-alpha glow) and load with `NEAREST` filtering |
| 13 | GIF dithering speckle | Error-diffusion dithering or post-upscale quantization adds noise | Render via `author-check --gif` (quantizes `1x` with `FASTOCTREE` + `Dither.NONE` before `4x NEAREST`) |
| 14 | Ground glow bleeding over units | Additive glow drawn in front of unit ink or ground outline pass | Assign ground kinds (`ring`, `shockwave`, `decal_scorch`, `light_pulse`) to `z_layer: "ground"`; runtimes render glow strictly behind ink |
| 15 | Stale / stuck looping aura | Looping instance spawned without cleanup or `act` mixed with `loop: true` | Omit `act` (or pass `"act": null`) on loops; stop via handle (`stop_vfx_tree(instance_id, fade_out_s)` or `VfxInstance.stop()`) |

## 10. Closed-Loop Aesthetic Critic, Auto-Repair & MCP (`v1.6.9`, Studio Repo Only)

Dual-context scope: `engine/aesthetic_qa.py`, `engine/agent_loop.py`, `scripts/headless_scene_critic.py`, and `scripts/voxelstack_mcp.py` live in the **Studio Repo Only** (excluded from `npx voxelstack-skills`). From an external game directory, invoke via `--allow-dir <game_dir>` (or `VOXELSTACK_MCP_ALLOWED_DIRS`) and resolve the Studio path from `STUDIO_CLI.json`.

### Metric / Defect -> Tool / Flag -> Stop Condition

| Metric / Defect | Exact Tool / Flag | Stop Condition |
| :--- | :--- | :--- |
| `gameplay_1x_legibility` (muddy/fragmented silhouette) | `cli.py author-check` `--biome desert --out ./out_smoke` (or `craft_audit_asset`) | `fg_1x_px >= 16`, `mass_retention >= 0.70`, `largest_cc_ratio >= 0.85`, `accent_px_1x >= 4` |
| `value_hierarchy` / `neon_oversaturation` | `cli.py look-round` `--biome temperate --out ./out_smoke` | `l_span >= 0.16`, `max_band_pct <= 0.88`, `median_chroma <= 0.22`, `p90_chroma <= 0.26` |
| `brick_flagged` (core 3D + `1 px` opening) | `craft_audit_asset` (`engine/aesthetic_qa.py`) | `vfill3d_core <= 0.88` and not (`vfill3d_core > 0.30` and `cardinal_fill_op > 0.94` and `sol_34_op >= 0.94`) |
| `biome_contrast_de` (camouflaged asset on 2D ground) | `cli.py author-check` `--biome <name>` (2D Track B `BIOME_CONFIGS`) | `weighted_de >= 0.12` and `p25_de >= 0.06` |
| Candidate ranking (`2..5`, homogeneous kind) | `craft_tournament` (`out_dir: "./out_smoke"`) | Longest edge `<= 1536 px`, `[INVALID]` isolated last, valid winner selected |
| `GROUND_Z_DETACHED` / VFX `act` / tail / `clip_ok` | `craft_auto_repair` (`engine/agent_loop.py`) | `after_ok == true`, no new `FLOATING_PIVOT` or `SIBLING_REST_OVERLAP`, `max_iters <= 4` |
| In-situ scale, VFX peak, dusk lighting | `scripts/headless_scene_critic.py` `--mode vulkan --out ./out_smoke` | `640×360` `2×2` proof board (`1292×764 px`), `scene_contrast_de >= 0.12`, dusk gain `>= 0.04` |

### 8-Tool Stdlib MCP Server (`scripts/voxelstack_mcp.py`, Studio Repo Only)

Launch: `python3 scripts/voxelstack_mcp.py --allow-dir <game_dir>` (pure stdlib `stdio JSON-RPC 2.0`, OS `fd=1` isolated, non-union schemas, `<= 1536 px` / `<= 1.9 MiB` base64 PNG replies).

| MCP Tool | Key Inputs | Purpose |
| :--- | :--- | :--- |
| `studio_route_doc` | `topic`, `schema_json?` | Resolve `doc-route` Markdown section or schema JSON |
| `craft_tournament` | `candidate_paths?`, `candidate_specs_json?` (`2..5`), `biome?`, `role?`, `out_dir?`, `include_image?` | Homogeneous `<= 1536 px` candidate ranking strip |
| `craft_audit_asset` | `source_path?`, `inline_spec_json?`, `role?`, `biome?`, `yaw?`, `elev?`, `ref_path?`, `include_image?` | Build `.vsvox`, Look-Round, `validate-asset` & aesthetic QA |
| `craft_audit_vfx` | `source_path?`, `inline_spec_json?`, `frames?`, `emit_gif?`, `include_image?` | Compile `vsvfx/1`, run `64 px` visual QA & contact strip |
| `craft_auto_repair` | `source_path?`, `inline_spec_json?`, `biome?`, `role?`, `out_path?`, `include_spec?` | RFC-6902 numeric repair (`GROUND_Z_DETACHED` & 4-stage VFX) |
| `craft_export_bundle` | `source_path`, `format`, `out_dir`, optional params, `include_image?` | Export Path A, spritesheet, HTML viewer, or Aseprite bundle |
| `scene_headless_capture` | `map_name?`, `vfx_preset?`, `playtest_scenario?`, `mode?`, `out_dir?`, `include_image?` | Run `scripts/headless_scene_critic.py` (`headless` or `vulkan`) |
| `sim_run_probe` | `factions?`, `ticks?` (`10..2400`), `map?` (jailed), `seed?` | Run deterministic headless RTS `sim-probe` |

Return to [SKILL.md](../SKILL.md).
