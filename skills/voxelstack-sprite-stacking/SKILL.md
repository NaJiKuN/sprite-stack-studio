---
name: voxelstack-sprite-stacking
description: Author, audit, import, and export crisp 2D sprite-stacked and .vsvox assets using VoxelStack Studio (vscsg/2, vsply/1, build-csg, build-ply, author-check, export-path-a, import-slices, .aseprite). Do NOT use for generic pixel-art, MagicaVoxel, or Godot projects without VoxelStack Studio.
---

# VoxelStack 2D Sprite-Stacking Craft Skill

Dual-context scope: **Studio Repo** runs `python3 cli.py ...` and reads `engine/`, `skills/`; **Exported Godot Project** consumes bundled outputs under `addons/sprite_stack_2d/` and `addons/voxel_path_b/` (no local `cli.py`).

## 1. Slice Anatomy & Geometric Invariants

1. **Solid Interior Fill (Never Hollow Shells):** Fill interior voxels (`solid_interior: true` in `vsply/1`, `interior_rgb` in `.vsvox`) across every slice (`z = 0..Z-1`). Hollow shells fracture during `z_clip` cutaway, `trigger_slice_build()`, `slice_scatter`, and destructible carving.
2. **Minimum `>= 2x2 px` Thickness Guard:** Every antenna, gun barrel, strut, or limb must be at least `2x2` voxels in XY. Single-pixel (`1 px`) runs vanish at 45 deg yaw and drop out in Path A downscales. `engine/ply_dsl.py` emits structured `THIN_RUN` diagnostics.
3. **Cauchy-Schwarz Projection Envelope:** Match vertical radius to squash and slice spacing via `R_z = R_xy * sqrt(1 - squash^2) / spacing`. Keep `canonical_dz` consistent (`1.0` default).
4. **Symmetric Pivot Contract (CPU vs GPU `Rect2`):**
   - **CPU voxel/array indexing & `SpriteStackAngleCache2D`:** center of width `w` is `(w - 1) * 0.5` (`16 px` -> `7.5`).
   - **GPU `Rect2` / `SpriteStack2D` draw:** `dst_rect` spans `[0..w]`, center is `w * 0.5` (`16` -> `8.0`). Never mix conventions or turrets orbit off-axis by `0.5 px`.
5. **Hard Edges & Zero Anti-Aliasing:** Binary alpha (`0` / `255`) on slice skins (`NEAREST` only). Use `--scale2x-sizes 1.5,2` (`Scale2x`/EPX) for crisp multi-size Path A bundles instead of blurry bilinear scaling.
6. **Slice-Bloom / Re-Stack Entrances:** Use `trigger_slice_build()` (`restack` / `z_clip`) or `ghost_opacity` (front-surface Bayer screen-door) instead of whole-sprite alpha fades.

## 2. Authoring Decision Tree

```
Need a new 3D / Sprite-Stacked RTS asset?
 |
 +-- Mechanical / Articulated Vehicle, Mech, Turret, Biped, or VTOL?
 |     --> Author `vscsg/2` JSON, start from `BODY_PLANS`, or use `extends: "infantry_humanoid"`
 |         + modular Kits (`sculpted_head`, `combat_helmet`, `assault_rifle`, `shoulder_pauldron`,
 |         `tactical_cloak`, `field_backpack`) with `bones`, `2-Bone IK`, and safe AST clips.
 |         CLI: `python3 cli.py build-csg <spec.json> --out <dir> [--kit-dir <dir>] [--ref <img.png> --fit]`
 |         Ref: [vscsg2_reference.md](./references/vscsg2_reference.md)
 |
 +-- Layered Architectural / Prop / Declarative Slice Stack?
 |     --> Author `vsply/1` JSON (`ascii_grid`, `extrude`, `taper`, `chamfer`,
 |         `loft`, `cut`, `engrave`, `anchor_pins`, `solid_interior: true`).
 |         CLI: `python3 cli.py build-ply <spec.json> --out <dir> [--json]`
 |         Ref: [vsply1_reference.md](./references/vsply1_reference.md)
 |
 +-- Hand-Painted Slices / `.aseprite` / `.vox` / 3D Bundle / Reference Fit?
       --> `python3 cli.py import-slices <input> --out <dir> [--watch]`
       --> `python3 cli.py import-vox <vox_input> --out <dir> [--format vsvox|dual|stack]`
       --> `python3 cli.py import-3d <bundle_dir> --out <dir> [--format dual|stack|vsvox]`
       --> `python3 cli.py refine-ref <model_input> --ref <img.png> --out <dir>`
```

## 3. Closed LLM Author-Check Loop & Structural Rig Audit

Run the single-shot closed loop (builds `.vsvox` first, runs 6-pass `look-round` in `vsvox_ndotl` mode + `validate-asset`, prints compact JSON):

```bash
python3 cli.py author-check <source> --role infantry|vehicle|aircraft|building
python3 cli.py look-round <source> --out <dir> [--yaw 45.0] [--elev 42.8]
python3 cli.py validate-asset <vsvox_file> --role infantry|vehicle|aircraft|building [--json]
```

REST equivalents (`server_routers/csg_ref.py`):
- `POST /api/v2/csg/build`, `POST /api/v2/ply/build`
- `POST /api/v2/llm/author-check`, `POST /api/v2/ref/look-round`, `POST /api/v2/ref/refine`
- `POST /api/v2/validate-asset`, `GET /api/v2/doc-route/{topic}`

Core audit gates & structural rig diagnostics (`diagnostics[]`):
- `baked_shadow_audit.warning_flagged == false` (no directional `N.L` baked into albedo; `vsvox_ndotl` mode).
- `oklab_l_span >= 0.18`, `orphan_speckle_ratio`, `flat_cutout_mass_ratio <= 2.5%`, `angle_audit` (`28 deg` & `42.8 deg`).
- Rig warnings: `FLOATING_PIVOT` (`> 2.5` vox detached), `GROUND_Z_DETACHED` (min Z outside `[-0.5, +1.5]`), `SIBLING_REST_OVERLAP`, `THIN_RUN` (`< 2x2`).
- Full metric table, role budgets, and all diagnostic codes: [author_check_gates.md](./references/author_check_gates.md).

## 4. Lossless Round-Trip Export & Standalone Viewers

- **Path A Export + `Scale2x` Multi-Size (`attach_z_phys` Lossless Round-Trip):**
  `python3 cli.py export-path-a <vsvox_file> --out <dir> [--scale 1.0] [--scale2x-sizes 1.5,2] [--no-dedup]`
  Deduplicates identical 4-map slices (`z_remap_lut`), writes crisp `Scale2x` (EPX) variants under `sizes/`, and records per-part `attach_z_phys` in metadata so `export-path-a <-> import-slices` preserves physical Z attachment heights losslessly (even when `canonical_dz != 1.0`).
- **Bidirectional `.aseprite` Bridge:**
  `python3 cli.py export-aseprite <vsvox_file> --out <file.aseprite>`
  `python3 cli.py import-slices <input.aseprite> --out <dir> [--watch] [--watch-once]`
  Preserves reorder-proof hidden `@meta` JSON (`pivot`, `sockets`, `socket_deltas`, `clips`, `canonical_dz`).
- **2D Multi-Dir Spritesheet + `.tres`:**
  `python3 cli.py export-spritesheet <vsvox_file> --out <dir> --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth`
- **Standalone HTML Viewer (`window.VoxelViewer` Automation Contract):**
  `python3 cli.py export-single-html <vsvox_file> --out <viewer.html> [--mode webgl2|canvas2d] [--steps 48]`
  Exposes `window.VoxelViewer` (`setClip(clipId)`, `seek(timeSec)`, `setMood(moodName)`, `setCursorLight(...)`, `dispose()`, `getMetrics()`, plus `setPlaying`, `triggerFire`, `setDustPreview` in `webgl2` mode) and accepts `postMessage` `{type: "voxel-viewer:command", action, value}`.
- **REST Export Endpoints (`server_routers/spritesheet.py`):**
  `POST /api/v2/export/path-a`, `POST /api/v2/export/aseprite`, `POST /api/v2/export/spritesheet`, `POST /api/v2/export/single-html`.
- **Godot Path A+ Runtime (`addons/sprite_stack_2d/`):** `SpriteStack2D.gd` (`SingleQuadFast`, `trigger_slice_build()`, `ghost_opacity`, `apply_velocity_tilt()`, `attach_socket_decal()`) and `SpriteStackAngleCache2D.gd` (quantized-yaw 1-Quad LRU cache). Install in Godot games with `python3 cli.py install-sdk --out <dir> --with-2d-template`.

## 5. Progressive References

- [vscsg2_reference.md](./references/vscsg2_reference.md) — `BODY_PLANS`, `ops[]` (`revolve`, `spline_tube`, `shell`, `smooth_blend` `blend_mode`), `kitbash_*` macros, `material_id 0..15`, `bones`, `2-Bone IK`, safe AST `clips[]`, `snap_voxel_bob`, `extends`/`use` Kits.
- [vsply1_reference.md](./references/vsply1_reference.md) — `vsply/1` schema, 7 slice ops, `anchor_pins`, `solid_interior`, bounds & safety guards.
- [author_check_gates.md](./references/author_check_gates.md) — `author-check` JSON contract, `look-round` metrics, infantry `Modeler -> Animator -> Critic` Motion QA (`ground_speed`, `boil`, `review.keep`/`hidden`, `--arcs`, `--focus`, `--changes`, `_aseprite.json`), `G5 Multi-Cue Visual Diff` (`--ref`), Blender bridge, role budgets & repair hints.

## 6. Targeted Doc / Schema Router

`python3 cli.py doc-route <ply|csg|aseprite|map|roster|vfx|spritesheet|tileset|terrain2d|tilemap|skill|stacking|skills> [--schema-json]`
