---
name: voxelstack-sprite-stacking
description: >-
  Author, audit, auto-repair, import, and export crisp 2D sprite-stacked and
  .vsvox assets using VoxelStack Studio (vscsg/2, vsply/1, build-csg, build-ply,
  author-check, aesthetic_qa, export-path-a, export-spritesheet --hd-subpixel-2x,
  export-single-html --presenter, import-slices, .aseprite). Do NOT use for
  generic pixel-art, MagicaVoxel, or Godot projects without VoxelStack Studio.
---

# VoxelStack 2D Sprite-Stacking Craft Skill

Dual-context scope: **Studio Repo** runs `python3 cli.py ...` / MCP tools and reads `engine/`, `skills/`; **Exported Godot Project** consumes bundled outputs under `addons/sprite_stack_2d/` and `addons/voxel_path_b/` (no local `cli.py`).

## 1. Slice Anatomy & Geometric Invariants

1. **Solid Interior Fill (Never Hollow Shells):** Fill interior voxels (`solid_interior: true` in `vsply/1`, `interior_rgb` in `.vsvox`) across every slice (`z = 0..Z-1`). Hollow shells fracture during `z_clip`, `trigger_slice_build()`, `slice_scatter`, `clip_z_offset` burrowing, and destructible carving.
2. **Minimum `>= 2x2 px` Thickness Guard:** Every antenna, gun barrel, strut, or limb must be at least `2x2` voxels in XY. Single-pixel (`1 px`) runs vanish at 45 deg yaw and drop out in Path A downscales (`THIN_RUN` diagnostic).
3. **Cauchy-Schwarz Projection Envelope:** Match vertical radius to squash and slice spacing via `R_z = R_xy * sqrt(1 - squash^2) / spacing`. Keep `canonical_dz` consistent (`1.0` default).
4. **Symmetric Pivot Contract (CPU vs GPU `Rect2`):**
   - **CPU voxel indexing & `SpriteStackAngleCache2D`:** center of width `w` is `(w - 1) * 0.5` (`16 px` -> `7.5`).
   - **GPU `Rect2` / `SpriteStack2D` draw:** `dst_rect` spans `[0..w]`, center is `w * 0.5` (`16` -> `8.0`). Never mix conventions or turrets orbit off-axis by `0.5 px`.
5. **Hard Edges & Zero Anti-Aliasing:** Binary alpha (`0`/`255`) on slice skins (`NEAREST` only). Use `--hd-subpixel-2x` (symmetric 4-pass quarter-pixel `2x` HD voxel bake, `0` off-palette) or `--scale2x-sizes 1.5,2` (EPX) instead of blurry bilinear scaling.
6. **Slice-Bloom / Re-Stack Entrances:** Use `trigger_slice_build()` (`restack` / `z_clip`) or `ghost_opacity` (front-surface Bayer screen-door) instead of whole-sprite alpha fades.

## 2. Authoring Decision Tree

```text
Need a new 3D / Sprite-Stacked game asset?
 |
 +-- Mechanical / Articulated Vehicle, Mech, Turret, Biped, Creature, or VTOL?
 |     --> Author `vscsg/2` JSON (`13` ops incl. `revolve` & `spline_tube`, `5` `BODY_PLANS`,
 |         `6` morphology templates via `extends`, `6` modular infantry Kits via `use[]`,
 |         `bones`, `2-Bone IK`, safe AST `clips[]`, `snap_voxel_bob: true`).
 |         CLI: `python3 cli.py build-csg <spec.json> --out <dir> [--kit-dir <dir>] [--ref <img.png> --fit]`
 |         MCP: `craft_build_asset(mode="csg_plan"|"csg_raw", ...)`
 |         Ref: [vscsg2_reference.md](./references/vscsg2_reference.md)
 |
 +-- Layered Architectural / Prop / Declarative Slice Stack?
 |     --> Author `vsply/1` JSON (`7` ops: `ascii_grid`, `extrude`, `taper`, `chamfer`,
 |         `loft`, `cut`, `engrave`, `anchor_pins`, `solid_interior: true`).
 |         CLI: `python3 cli.py build-ply <spec.json> --out <dir> [--json]`
 |         MCP: `craft_build_asset(mode="ply", ...)`
 |         Ref: [vsply1_reference.md](./references/vsply1_reference.md)
 |
 +-- Hand-Painted Slices / `.aseprite` / `.vox` / 3D Bundle / Reference Fit?
       --> `python3 cli.py import-slices <input> --out <dir> [--watch]`
       --> `python3 cli.py import-vox <vox_input> --out <dir> [--format vsvox|dual|stack]`
       --> `python3 cli.py import-3d <bundle_dir> --out <dir> [--axis-convention ...] [--orientation-sheet]`
       --> `python3 cli.py refine-ref <model_input> --ref <img.png> --out <dir>`
       --> MCP: `craft_build_asset(mode="import_slices"|"import_vox"|"import_3d"|"refine_ref", ...)`
```

## 3. Closed-Loop QA, Aesthetic Critic & Auto-Repair

Run the closed loop (builds `.vsvox` first, runs 6-pass `look-round` in `vsvox_ndotl` mode + `validate-asset` + `--biome` `aesthetic_qa` + Motion QA):

```bash
python3 cli.py author-check <source> --role infantry|vehicle|aircraft|building --biome temperate [--arcs <clip>] [--focus <part>] [--changes]
python3 cli.py look-round <source> --out <dir> --biome temperate [--yaw 45.0] [--elev 42.8] [--ref <ref.png>] [--orientation-review]
python3 cli.py validate-asset <vsvox_file> --role infantry|vehicle|aircraft|building [--json]
```

REST equivalents (`server_routers/csg_ref.py`): `POST /api/v2/csg/build`, `POST /api/v2/ply/build`, `POST /api/v2/llm/author-check` (`biome`, `auto_repair`), `POST /api/v2/ref/look-round`, `POST /api/v2/ref/refine`, `POST /api/v2/validate-asset`, `GET /api/v2/doc-route/{topic}`.

MCP closed loop (`scripts/voxelstack_mcp.py`, Studio Repo Only):
`craft_build_asset` -> `craft_tournament` (2..5 candidates) -> `craft_audit_asset(biome=..., motion_qa=True)` -> `craft_auto_repair(include_before_after_image=True)` -> `craft_export_bundle`.

Core audit gates & Anti-Goodhart rule:
- `baked_shadow_audit.warning_flagged == false` (`vsvox_ndotl`), `oklab_l_span >= 0.18`, `flat_cutout_max_region <= 2.5%`, `angle_audit` (`28°` / `42.8°`).
- Biome ground contrast `weighted_de >= 0.12`, `fg_1x_px >= 16`, `brick_flagged == false`, and `0` blocking rig codes (`FLOATING_PIVOT`, `GROUND_Z_DETACHED`, `SIBLING_REST_OVERLAP`, `THIN_RUN`, `HIGH_BOIL`, `LIMB_SELF_INTERSECTION`).
- **Anti-Goodhart rule:** Always pair quantitative JSON metrics with direct Vision inspection of rendered strips (`<= 1536 px`). Full `22`-code repair table: [author_check_gates.md](./references/author_check_gates.md).

## 4. Lossless Round-Trip Export, `2x HD` Baking & `PixelPresenter2D`

- **Path A Export + `2x HD` / `Scale2x` (`attach_z_phys` lossless):**
  `python3 cli.py export-path-a <vsvox_file> --out <dir> [--scale 1.0] [--scale2x-sizes 1.5,2] [--hd-subpixel-2x] [--no-dedup]`
  Deduplicates identical 4-map slices (`z_remap_lut`), writes symmetric 4-pass quarter-pixel `@2x` HD variants (`0` off-palette, `0.000` orbit wobble), and preserves `motion_meta["ground_speed"]`.
- **2D Multi-Dir Spritesheet + `.tres` + Aseprite JSON:**
  `python3 cli.py export-spritesheet <vsvox_file> --out <dir> --dirs 16 --shadow projected --outline 1 --maps normal,emissive,depth [--hd-subpixel-2x]`
- **Bidirectional `.aseprite` Bridge:**
  `python3 cli.py export-aseprite <vsvox_file> --out <file.aseprite>` · `python3 cli.py import-slices <input.aseprite> --out <dir> [--watch]`
- **Standalone HTML Viewer (`window.VoxelViewer` + 4-Mode `PixelPresenter2D`):**
  `python3 cli.py export-single-html <vsvox_file> --out <viewer.html> [--mode webgl2|canvas2d] [--steps 48] [--view-mode final|sprite_stack|normals|volume_ao|wipe] [--presenter nearest|sharp_bilinear|integer|crt_subtle]`
- **REST Exporters (`server_routers/spritesheet.py`):** `POST /api/v2/export/path-a`, `POST /api/v2/export/spritesheet`, `POST /api/v2/export/aseprite`, `POST /api/v2/export/single-html`.

## 5. Progressive References & Doc Router

- [vscsg2_reference.md](./references/vscsg2_reference.md) — `13` `ops[]`, `5` `BODY_PLANS`, `6` morphology templates, `6` infantry Kits, `6` `kitbash_*` macros, `16` materials, `bones`, `2-Bone IK`, safe AST `clips[]`.
- [vsply1_reference.md](./references/vsply1_reference.md) — `vsply/1` schema, `7` slice ops, `anchor_pins`, `solid_interior`, bounds & safety guards.
- [author_check_gates.md](./references/author_check_gates.md) — `author-check` JSON contract, `22` `REPAIR_HINTS`, `aesthetic_qa`, Motion QA (`--arcs`, `--focus`, `--changes`), `G5` `--ref`, convex AO guard & Blender bridge.
- Doc router (`21` topics): `python3 cli.py doc-route <ply|csg|aseprite|map|roster|vfx|pixelfx|motion|tactical2d|presenter|forensics|aesthetic|mcp|capabilities|spritesheet|tileset|terrain2d|tilemap|skill|stacking|skills> [--schema-json]`
