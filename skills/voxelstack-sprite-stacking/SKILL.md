---
name: voxelstack-sprite-stacking
description: Author, audit, and export crisp 2D Sprite-Stacked & 3D VSVX assets for VoxelStack Studio (v1.5.3) without cutout seams, pivot drift, or scale blur.
---

# VoxelStack 2D Sprite-Stacking Craft Skill (`v1.5.3`)

## 1. Slice Anatomy & Geometric Invariants

1. **Solid Interior Fill (Never Hollow Shells):** Fill interior voxels (`interior_rgb`) across every slice (`z = 0..Z-1`). Hollow shells fracture during `z_clip` X-ray cutaway, `slice_scatter` explosions, and `VoxelDestructibleVolume` carving.
2. **Minimum `>= 2x2 px` Thickness Guard:** Every antenna, gun barrel, strut, or limb must be at least `2x2` voxels in XY (or protected via `thin_mask`). Single-pixel (`1 px`) runs vanish at 45-degree yaw under flat projection and drop out in `Path A` mip/integer downscales.
3. **Cauchy-Schwarz Sphere Height Formula:** When stacking circular/ellipsoidal domes or spheres vertically with vertical squash and slice spacing, match slice count and vertical radius using:
   `R_z = R_xy * sqrt(1 - squash^2) / spacing`
   Keep `canonical_dz` consistent between authoring and export (`1.0` default); avoid arbitrary float scaling of `Z`.
4. **Symmetric Pivot Contract (CPU vs GPU `Rect2`):**
   - **CPU voxel/array indexing:** Symmetric center of a grid of width `w` is `(w - 1) * 0.5` (e.g., `16 px` sprite -> `7.5`).
   - **GPU `Rect2` / Canvas `SpriteStack2D` draw:** `dst_rect` spans `[0..w]`, so geometric center is `w * 0.5` (`16 -> 8.0`). Never mix the two conventions or rotating turrets will orbit off-axis by `0.5 px`.
5. **Hard Edges & Zero Anti-Aliasing:** Keep alpha binary (`0` or `255`) on slice skins (`NEAREST` sampling only). Avoid soft painted outlines on raw slices; apply `1 px` `4n`/`8n` outlines post-stack in `SpriteStack2D` / `VoxelOutlineCompositor`.
6. **Slice-Bloom / Re-Stack Entrances:** Animate unit construction, spawn, and teleport via `restack` (`spacing` `0 -> 1`) or `z_clip` slice reveal instead of whole-sprite alpha fades, preserving crisp pixel silhouette edges at every frame.

---

## 2. Authoring Decision Tree (`v1.5.3`)

```
Need a new 3D / Sprite-Stacked RTS asset?
 |
 +-- Mechanical / Articulated Vehicle, Mech, Turret, or Biped?
 |     --> Author `vscsg/2` JSON or start from `BODY_PLANS`
 |         (`biped_trooper`, `quadruped_mech`, `tracked_hull`, `vtol_craft`, `turret_bunker`)
 |         with optional `apply_procedural_surface_pattern()` (`|dL| <= 0.07`).
 |         Compile via: `python3 cli.py build-csg <spec.json> --out <dir> [--ref ref.png --fit]`
 |
 +-- Layered Architectural / Prop / Slice-by-Slice Structure?
 |     --> Use `vsply/1` (planned in `v1.5.4`) for declarative slice stacks,
 |         or multi-part `vscsg/2` + `kitbash_*` primitives today (`v1.5.3`).
 |
 +-- Hand-Painted Pixel Art / 4-View Sheet / External Sprites?
       --> Clean with `Mode Grid-Snap` (`snap_reference_grid_mode`) for hard binary alpha
           and zero AA fringe, then import via:
           `python3 cli.py import-slices <asset.aseprite|views_dir> --out <dir>`
           or `python3 cli.py refine-ref <model> --ref <ref.png> --out <dir>`.
```

---

## 3. Pre-Delivery Audit (`cli.py look-round`) & Export Gates

Before shipping any `.vsvox` or `vscsg/2` asset, run the 6-pass Look-Round inspection and role validator:

```bash
python3 cli.py look-round <asset.vsvox|spec.json> --out /tmp/look_round_check
python3 cli.py validate-asset <asset.vsvox> --role infantry|vehicle|aircraft|building
```

Inspect `look_round_strip.png` (`Albedo | Normal | Depth | Emissive | AO-Light | Final` at `1x` + `4x NEAREST`) and `look_round_audit.json`:
- **`baked_shadow_audit.warning_flagged == false`:** Raw albedo must not bake directional `N.L` lighting (`vscsg/2` checked vs `AO-Light`; `.vsvox` checked vs `N.L` so valid `eff_AO` is never false-flagged).
- **`orphan_speckle_ratio`:** Keep near `0.0`; flags `1x` opaque pixels with `dE > 0.08` from all 8 neighbors.
- **`oklab_l_span >= 0.18`:** Confirms sufficient perceptual luminance contrast on `Final 1x` (no washed-out mud).
- **`flat_cutout_mass_ratio` (`<= 2.5%` per component):** Detects boxy flat cutouts where `|dNormal_u8| <= 3` and `|dAO_u8| <= 4` exceed `2.5%` of silhouette area; break up with `chamfer_box`, `wedge`, or `apply_procedural_surface_pattern()`.
- **`angle_audit` (`28 deg` & `42.8 deg`):** Compares flat-slice (`1` draw/slice) vs DDA at low `28 deg` tilt (`low_angle_gap_ratio_28deg`, `recommended_sub_draws` for `SpriteStack2D`) and verifies gameplay `42.8 deg` `silhouette_fill_ratio_42deg`.

### Target Exports
- **Path A Articulated Slices:** `python3 cli.py export-path-a <in.vsvox> --out <dir>` (`SpriteStack2D` + `SpriteStackBatch2D`).
- **2D Multi-Dir Spritesheet + `.tres`:** `python3 cli.py export-spritesheet <in.vsvox> --out <dir> --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth` (checks `loop_seam_audit`).
- **Standalone `file://` WebGL2 Viewer:** `python3 cli.py export-single-html <in.vsvox> --out <viewer.html>`.
- **Targeted Doc Lookup:** `python3 cli.py doc-route <csg|aseprite|map|roster|vfx|spritesheet|skill>`.
