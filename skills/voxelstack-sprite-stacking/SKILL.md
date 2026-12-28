---
name: voxelstack-sprite-stacking
description: Author, audit, and export crisp 2D Sprite-Stacked & 3D VSVX assets for VoxelStack Studio (v1.5.4) without cutout seams, pivot drift, or scale blur.
---

# VoxelStack 2D Sprite-Stacking Craft Skill (`v1.5.4`)

## 1. Slice Anatomy & Geometric Invariants

1. **Solid Interior Fill (Never Hollow Shells):** Fill interior voxels (`interior_rgb`, `solid_interior: true` in `vsply/1`) across every slice (`z = 0..Z-1`). Hollow shells fracture during `z_clip` X-ray cutaway, `slice_scatter` explosions, and `VoxelDestructibleVolume` carving.
2. **Minimum `>= 2x2 px` Thickness Guard:** Every antenna, gun barrel, strut, or limb must be at least `2x2` voxels in XY (or protected via `thin_mask`). Single-pixel (`1 px`) runs vanish at 45-degree yaw and drop out in `Path A` downscales. `ply_dsl.py` emits structured `THIN_RUN` diagnostics.
3. **Cauchy-Schwarz Sphere Height Formula:** Match vertical radius to squash and slice spacing via `R_z = R_xy * sqrt(1 - squash^2) / spacing`. Keep `canonical_dz` consistent (`1.0` default).
4. **Symmetric Pivot Contract (CPU vs GPU `Rect2`):**
   - **CPU voxel/array indexing:** Center of width `w` is `(w - 1) * 0.5` (`16 px` -> `7.5`).
   - **GPU `Rect2` / `SpriteStack2D` draw:** `dst_rect` spans `[0..w]`, center is `w * 0.5` (`16` -> `8.0`). Never mix conventions or turrets orbit off-axis by `0.5 px`.
5. **Hard Edges & Zero Anti-Aliasing:** Binary alpha (`0` / `255`) on slice skins (`NEAREST` only). Apply `1 px` `4n`/`8n` outlines post-stack in `SpriteStack2D` / `VoxelOutlineCompositor`.
6. **Slice-Bloom / Re-Stack Entrances:** Use `restack` (`spacing 0 -> 1`) or `z_clip` reveals instead of whole-sprite alpha fades.

---

## 2. Authoring Decision Tree (`v1.5.4`)

```
Need a new 3D / Sprite-Stacked RTS asset?
 |
 +-- Mechanical / Articulated Vehicle, Mech, Turret, or Biped?
 |     --> Author `vscsg/2` JSON or start from `BODY_PLANS`
 |         (`biped_trooper`, `quadruped_mech`, `tracked_hull`, `vtol_craft`, `turret_bunker`)
 |         Compile: `python3 cli.py build-csg <spec.json> --out <dir> [--ref ref.png --fit]`
 |
 +-- Layered Architectural / Prop / Declarative Slice Stack?
 |     --> Author `vsply/1` JSON (`ascii_grid` + `mirror_x`/`mirror_xy`, `extrude`,
 |         `taper`/`chamfer`, `loft`, `cut`/`engrave`, `anchor_pins`, `solid_interior: true`).
 |         Compile: `python3 cli.py build-ply <spec.json> --out <dir>`
 |         Schema:  `python3 cli.py doc-route ply --schema-json`
 |
 +-- Hand-Painted Pixel Art / 4-View Sheet / External Sprites?
       --> Import via `python3 cli.py import-slices <asset.aseprite|path_a_dir|views_dir> --out <dir>`
           or `python3 cli.py refine-ref <model> --ref <ref.png> --out <dir>`.
```

---

## 3. Closed LLM Author-Check Loop & Pre-Delivery Audit

Run the single-shot closed loop (builds `.vsvox` first, runs 6-pass `look-round` in `vsvox_ndotl` mode + `validate-asset`, prints compact `<= 40`-line JSON):

```bash
python3 cli.py author-check <spec.json|asset.vsvox> --role infantry|vehicle|aircraft|building
python3 cli.py look-round <asset.vsvox|spec.json> --out /tmp/look_round_check
python3 cli.py validate-asset <asset.vsvox> --role infantry|vehicle|aircraft|building
```

REST equivalents (`server_routers/csg_ref.py`):
- `POST /api/v2/ply/build` — compile `vsply/1` spec -> `.vsvox`, preview PNG, and structured `diagnostics`.
- `POST /api/v2/llm/author-check` — build `.vsvox`, run `vsvox_ndotl` look-round + role validation.

Key audit gates (`look_round_audit.json`):
- **`baked_shadow_audit.warning_flagged == false`:** No baked directional `N.L` in raw albedo (`vsvox_ndotl` mode).
- **`orphan_speckle_ratio`:** Near `0.0` (`1x` pixels with `dE > 0.08` from all 8 neighbors).
- **`oklab_l_span >= 0.18`:** Sufficient perceptual contrast on `Final 1x`.
- **`flat_cutout_mass_ratio` (`<= 2.5%` per component):** Break up flat boxy planes with `chamfer`, `loft`, `engrave`, or surface patterns.
- **`angle_audit` (`28 deg` & `42.8 deg`):** Verify `low_angle_gap_ratio_28deg`, `recommended_sub_draws`, and `silhouette_fill_ratio_42deg`.

---

## 4. Path A Turbo, Dedup Round-Trip & Targeted Docs

- **Path A Articulated Export (4-Map Composite Dedup):**
  `python3 cli.py export-path-a <in.vsvox> --out <dir> [--scale 1.0] [--no-dedup]`
  Deduplicates identical `(color, normal, emissive, team_mask)` slices once, writing `atlas.z_remap_lut`, `atlas.unique_slice_count`, and `atlas.tight_rects` while preserving logical `slice_count`. Supported seamlessly in Godot `SpriteStack2D`, web `sprite_stack_runtime.js` (`zRemapLut`), and lossless `import-slices` round-trip (scaling `canonical_size`, `attach_deltas`, `socket_deltas`, and normalizing `local_z_px -> z_1x_px`).
- **Path A Turbo Rendering (`adapters/godot/`):**
  `sprite_stack_fast.gdshader` (`SingleQuadFast`, Z-run skip, independent `fast_material` / `fast_shadow_material`, `MultiMeshInstance2D` Swarm `1 DC`). Installed into `addons/sprite_stack_2d/` by `cli.py install-sdk`.
- **2D Multi-Dir Spritesheet + `.tres`:**
  `python3 cli.py export-spritesheet <in.vsvox> --out <dir> --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth`
- **Standalone `file://` WebGL2 Viewer:**
  `python3 cli.py export-single-html <in.vsvox> --out <viewer.html>`
- **Targeted Doc / Schema Router:**
  `python3 cli.py doc-route <ply|csg|aseprite|map|roster|vfx|spritesheet|skill> [--schema-json]`
