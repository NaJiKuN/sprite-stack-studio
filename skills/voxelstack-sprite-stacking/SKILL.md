---
name: voxelstack-sprite-stacking
description: Author, audit, and export crisp 2D Sprite-Stacked & 3D VSVX assets for VoxelStack Studio (v1.5.6) without cutout seams, pivot drift, or scale blur.
---

# VoxelStack 2D Sprite-Stacking Craft Skill (`v1.5.6`)

## 1. Slice Anatomy & Geometric Invariants

1. **Solid Interior Fill (Never Hollow Shells):** Fill interior voxels (`interior_rgb`, `solid_interior: true` in `vsply/1`) across every slice (`z = 0..Z-1`). Hollow shells fracture during `z_clip` cutaway, `trigger_slice_build()`, `slice_scatter` explosions, and `VoxelDestructibleVolume` carving.
2. **Minimum `>= 2x2 px` Thickness Guard:** Every antenna, gun barrel, strut, or limb must be at least `2x2` voxels in XY (or protected via `thin_mask`). Single-pixel (`1 px`) runs vanish at 45-degree yaw and drop out in `Path A` downscales. `ply_dsl.py` emits structured `THIN_RUN` diagnostics.
3. **Cauchy-Schwarz Sphere Height Formula:** Match vertical radius to squash and slice spacing via `R_z = R_xy * sqrt(1 - squash^2) / spacing`. Keep `canonical_dz` consistent (`1.0` default).
4. **Symmetric Pivot Contract (CPU vs GPU `Rect2`):**
   - **CPU voxel/array indexing & `SpriteStackAngleCache2D`:** Center of width `w` is `(w - 1) * 0.5` (`16 px` -> `7.5`).
   - **GPU `Rect2` / `SpriteStack2D` draw:** `dst_rect` spans `[0..w]`, center is `w * 0.5` (`16` -> `8.0`). Never mix conventions or turrets orbit off-axis by `0.5 px`.
5. **Hard Edges & Zero Anti-Aliasing:** Binary alpha (`0` / `255`) on slice skins (`NEAREST` only). Use `--scale2x-sizes 1.5,2` (`Scale2x`/EPX) for crisp multi-size Path A bundles instead of blurry bilinear scaling.
6. **Slice-Bloom / Re-Stack Entrances:** Use `trigger_slice_build()` (`restack` / `z_clip`) or `ghost_opacity` (front-surface Bayer screen-door) instead of whole-sprite alpha fades.

---

## 2. Authoring Decision Tree (`v1.5.6`)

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

## 3. Closed LLM Author-Check Loop & Structural Rig Audit

Run the single-shot closed loop (builds `.vsvox` first, runs 6-pass `look-round` in `vsvox_ndotl` mode + `validate-asset`, prints compact `<= 40`-line JSON):

```bash
python3 cli.py author-check <spec.json|asset.vsvox> --role infantry|vehicle|aircraft|building
python3 cli.py look-round <asset.vsvox|spec.json> --out /tmp/look_round_check
python3 cli.py validate-asset <asset.vsvox> --role infantry|vehicle|aircraft|building
```

REST equivalents (`server_routers/csg_ref.py`):
- `POST /api/v2/ply/build` — compile `vsply/1` spec -> `.vsvox`, preview PNG, and structured `diagnostics`.
- `POST /api/v2/llm/author-check` — build `.vsvox`, run `vsvox_ndotl` look-round + role validation.

Key audit gates (`look_round_audit.json` & `validate-asset`):
- **`baked_shadow_audit.warning_flagged == false`:** No baked directional `N.L` in raw albedo (`vsvox_ndotl` mode).
- **`orphan_speckle_ratio` / `oklab_l_span >= 0.18` / `flat_cutout_mass_ratio <= 2.5%` / `angle_audit` (`28 deg` & `42.8 deg`).**
- **Structural Rig Diagnostics (`diagnostics[]`):** `FLOATING_PIVOT` (joint pivot `> 2.5` vox detached), `GROUND_Z_DETACHED` (non-aircraft `min_world_z` outside `[-0.5, +1.5]`), `SIBLING_REST_OVERLAP` (non-parent parts overlapping at rest), and `THIN_RUN` (`< 2x2`).

---

## 4. Path A+ Kinetics, Angle Cache, Scale2x & Viewers

- **Path A Export + `Scale2x` Multi-Size:**
  `python3 cli.py export-path-a <in.vsvox> --out <dir> [--scale 1.0] [--scale2x-sizes 1.5,2] [--no-dedup]`
  Deduplicates identical 4-map slices (`z_remap_lut`), writes crisp `Scale2x` (EPX) variants under `sizes/`, and round-trips losslessly through `import-slices`.
- **Path A+ Godot Runtime (`addons/sprite_stack_2d/` via `cli.py install-sdk`):**
  - `SpriteStack2D.gd` + `sprite_stack_fast.gdshader`: `SingleQuadFast` + `MultiMeshInstance2D` Swarm (`1 DC`), `apply_velocity_tilt()`, `trigger_slice_build()`, `attach_socket_decal()` (auto-occluded billboard), `pusher_cutout`, `ghost_opacity`, `emissive_blink_*`, and `palette_row_*` swaps (`0` atlas duplication).
  - `SpriteStackAngleCache2D.gd`: lazy quantized-yaw (`32/48/72`) 1-Quad CPU LRU cache for mobile/weak GPUs (`0` extra SubViewports, `0` leaked RIDs).
- **2D Multi-Dir Spritesheet + `.tres`:**
  `python3 cli.py export-spritesheet <in.vsvox> --out <dir> --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth`
- **Standalone `file://` HTML Viewers (`WebGL2` or ultra-light zero-WebGL `Canvas2D`):**
  `python3 cli.py export-single-html <in.vsvox> --out <viewer.html> [--mode webgl2|canvas2d] [--steps 48]`
- **Targeted Doc / Schema Router:**
  `python3 cli.py doc-route <ply|csg|aseprite|map|roster|vfx|spritesheet|skill|stacking> [--schema-json]`
