# Closed-Loop `author-check`, `look-round` & `validate-asset` Gates

Sources of truth: `cli.py`, `engine/inverse_ref.py`, `engine/ply_dsl.py`, `engine/roster_builder.py`.

## 1. CLI Commands & REST Endpoints

```bash
python3 cli.py author-check <source> [--out <dir>] [--role infantry|vehicle|aircraft|building|any] [--yaw 45.0] [--elev <deg>] [--preset armor] [--asset-id <id>] [--drop-floating]
python3 cli.py look-round <source> --out <dir> [--yaw 45.0] [--elev <deg>] [--asset-id <id>]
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

- `export-path-a` -> `import-slices`: verify `attach_z_phys` is preserved on child parts, `canonical_dz` matches, `z_remap_lut` deduplicates identical 4-map slices, and `ao_strength` defaults to `0.0` when Path A metadata marks AO baked.
- `export-aseprite` -> `import-slices`: verify hidden `@meta` layer retains `pivot`, `sockets`, `socket_deltas`, `clips`, and `canonical_dz` even if layers are reordered.
- `export-single-html --mode webgl2|canvas2d`: verify `window.VoxelViewer.setClip()`, `seek()`, `setMood()`, and `getMetrics()` work headlessly with zero external network fetches.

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

Return to [SKILL.md](../SKILL.md).
