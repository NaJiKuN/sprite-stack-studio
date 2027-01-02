# Diagnostic Repair, Aesthetic QA & Anti-Goodhart Cookbook

Return to [SKILL.md](../SKILL.md). See also [mcp_trinity_reference.md](./mcp_trinity_reference.md).

Sources of truth: `engine/roster_builder.py` (`REPAIR_HINTS`), `engine/aesthetic_qa.py`, `engine/agent_loop.py`, `engine/motion_qa.py`, `scripts/headless_scene_critic.py`, `adapters/godot/vertical_slice/conformance_v170.json`.

---

## 1. Complete `31`-Code Diagnostic Repair Map (`REPAIR_HINTS`)

| Diagnostic Code | Root Cause | Quantitative Trigger | Exact Repair Action |
| :--- | :--- | :--- | :--- |
| `ATLAS_CLIPPING` | Projected atlas cell too large | `cell_px > 254` | Shrink XY/Z footprint or raise `sun_el_deg` so cells fit `<= 254 px` |
| `BAKED_SHADOW` | Directional `N.L` baked in albedo | `baked_shadow_corr > 0.65` | Remove painted directional shading/shadows; keep flat unlit colors |
| `BOUNDS_EXCEEDED` | Coords/extents out of bounds | `|coord| > 512` or `extent > 256` | Keep coords in `[-512, 512]` and part/rect/canvas extents `<= 256` |
| `CSG_ERROR` | Invalid `vscsg/1-2` spec | Schema/op/parent/socket fail | Fix primitive params, `parent_id` tree, or socket parent references |
| `FLAT_CUTOUT` | Un-extruded flat slab | `max_region > 0.025` (`2.5%`) | Add z-relief, bevels, chamfers, or stepped extrusions |
| `FLOATING_COMPONENT` | Disconnected voxel islands | `> 1` 26-conn component | Bridge islands or compile with `drop_floating=true` (`--drop-floating`) |
| `FLOATING_PIVOT` | Detached joint/root pivot | Distance `> 2.5` vox | Move child `attach_xyz` or `anchor_pin` within `2.5` vox of parent |
| `GROUND_Z_DETACHED` | Root hovers or sinks | `min_world_z` outside `[-0.5, +1.5]` | Seat ground root in `[-0.5, +1.5]` vox (auto-fixed by `craft_auto_repair`) |
| `HIDDEN_CRITICAL_FEATURE` | `review.keep` 100% occluded | `projected_px > 0 && visible_px == 0` | Shift occluded feature outward or adjust pose past occluding part |
| `HIGH_BOIL` | Interior 3-frame A-B-A flicker | `> 0.03` idle / `> 0.08` general | Enable `snap_voxel_bob: true` on clips or reduce fractional bob |
| `INVALID_HEIGHT` | Bad extrusion/layer height | `<= 0` or `> 256` or non-finite | Set `height`/`extrude`/`z_height` to finite value in `(0, 256]` |
| `INVALID_NUMBER` | Non-finite or wrong type | `NaN`/`Inf`/`bool`/OOB | Use finite numeric values inside allowed schema ranges |
| `KEEP_FEATURE_BELOW_MIN` | `review.keep` too small | `visible_px < min_px` | Thicken or reposition flagged feature across required views |
| `LIMB_SELF_INTERSECTION` | Animated limbs interpenetrate | `delta_ov > 0` beyond joint guard | Adjust joint pivot, shorten bone segment, or widen lateral stride offset |
| `LIMB_TIGHT_CLEARANCE` | Limbs nearly touching in clip | Clearance below margin | Increase lateral gap between neighboring limbs or trim inner faces |
| `LOW_ANGLE_GAP` | See-through slicing gap | `low_angle_gap_ratio_28deg > 0.05` | Fill vertical side gaps, raise slice height, or use `recommended_sub_draws` |
| `LOW_OKLAB_L_SPAN` | Flat low-contrast values | `oklab_l_span < 0.18` | Increase light/dark material contrast so `L_span >= 0.18` |
| `LOW_TEAM_MASK` | Missing faction color read | `team_ratio < 0.01` (`1%`) | Tag `>= 1%` of skin voxels with `team=1.0` (`'T'` glyph or `team_color`) |
| `PLY_ERROR` | Invalid `vsply/1` spec | Schema/glyph/op/parent fail | Fix `vsply/1` fields, legend glyphs, layer ops, or parent references |
| `SIBLING_REST_OVERLAP` | Non-parent/child rest overlap | `> max(32, 35% smaller part)` | Separate sibling parts or reparent nested sub-parts |
| `THIN_RUN` | 1-vox struts vanish at `45°` | Voxel outside any `2x2` block | Thicken 1-vox walls/struts/barrels to `>= 2x2` voxels |
| `UNEVEN_GROUND_SPEED` | Asymmetric sliding walk cycle | `uneven > 0.25` (`stride_samples >= 2`) | Keep grounded foot displacement per frame duration uniform across L/R strides |
| `GAP_WELDABLE` | Short 1-2 vox island gap | Detached 6-conn island within `<= 2` vox | Compile with `--weld-gaps 1` or `2` (or `craft_auto_repair(weld_gaps=True)`) |
| `SIGHTLINE_BLOCKED` | Interior opening plugged | `0` enclosed openings across 7 views | Clear interior voxels or enable `--exterior-outline-only` on spritesheets |
| `LOW_MATERIAL_CONTRAST` | Muddy adjacent materials | `L1 RGB < 70` on `>= 50%` shared border | Raise RGB separation (`L1 >= 70`) between distinct adjacent material tags |
| `THIN_THUMBNAIL_FEATURE` | Sub-4x4 narrow protrusion | Thin area outside `4x4` opening `>= 12%` | Thicken protruding silhouettes to `>= 4x4 px` core support |
| `GAIT_BROKEN` | Unnatural biped walk cycle | Missing stance, counter-swing, or swap | Anchor shoulder/hip joints, plant 1 foot/frame, enforce arm-leg counter-swing |
| `MOTION_RECOLOR_ONLY` | Fake recolor animation | `occ_xor == 0 && rgb_delta > 0` | Animate real voxel geometry/rig transforms rather than swapping static colors |
| `ONE_FRAME_FLICKER` | Stray 1-frame pixel speck | Isolated `<= 3x3` component in 1 frame | Remove transient stray specks or snap fractional motion offsets |
| `IDENTITY_DRIFT` | Cross-view drift / flip | Height spread `> 15%` or palette `< 0.60` | Keep head/torso/leg ratios, palette overlap, and handedness locked across views |
| `PROTECTED_REGION_VIOLATION` | Repair edited protected area | Any pixel outside `allowed_region_mask + 1px` | Restrict auto-repair strictly inside `allowed_region_mask` without altering pivot/durations |

## 2. Quantitative Aesthetic QA, Motion QA & Liveness Bars

| Gate / Module | Key Pass Bars | Anti-Goodhart Visual Check |
| :--- | :--- | :--- |
| **`aesthetic_qa.py`** (`--biome`) | `fg_1x_px >= 16`, `mass_retention >= 0.70`, `largest_cc_ratio >= 0.85`, `accent_px_1x >= 4`, `l_span >= 0.16`, `max_band_pct <= 0.88`, `median_chroma <= 0.22`, `p90_chroma <= 0.26`, `brick_flagged == false`, biome `weighted_de >= 0.12`, `p25_de >= 0.06` | Inspect `1x` + `4x` Look-Round strip: verify unmistakable silhouette at `1x` gameplay scale, clear weapon/turret direction, and zero accidental camouflage against ground |
| **`motion_qa.py`** (`--arcs`, `--focus`) | `boil <= 0.03` (idle) / `<= 0.08`, `uneven <= 0.25`, `0` `LIMB_SELF_INTERSECTION`, `review.keep` visible | Inspect `motion_arcs_<clip>.png` & `focus_<part>.png`: verify smooth arc trajectories, planted stance feet, and clear weapon silhouette |
| **`vfx_tree.py`** (`64 px` QA) | `clip_ok == true`, `climax_nonempty_ok == true`, `end_empty_ok == true` (one-shot), `loop_seam_ratio <= 0.08` (loop) | Inspect `8`-frame strip & GIF: verify crisp `#0b0f14` exterior ink, behind-ink glow, readable 3-act beat, zero edge cutoffs |
| **`headless_scene_critic.py`** (`conformance_v170.json`) | `scene_contrast_de >= 0.12`, dusk PointLight gain `>= 0.04`, `vfx_diff_px > 40`, `vram_bytes == 249,418 <= 262,144`, `dc == 1`, `orphans_delta == 0`, `static_frame_liveness`: `changed_pixel_ratio >= 0.002` at `luma_delta >= 4` | Inspect `640×360` `2×2` `scene_proof_board.png`: verify clean terrain/unit integration, crisp `PixelPresenter2D` scaling, zero shroud leak on waves, and legible searchlight cones |

## 3. `agent_loop.py` Convergence & Automatic Rollback

When `craft_auto_repair` runs (`max_iters <= 4`):
1. Evaluates baseline score (`before_score`) and diagnostic list (`GROUND_Z_DETACHED`, VFX `act` bounds, tail cutoff, `clip_ok`, `loop_seam_ratio`).
2. Applies deterministic RFC-6902 numeric patches only (never hallucinates geometry or relaxes gates).
3. Re-runs full audit after each patch: if a patch degrades score or introduces a new `FLOATING_PIVOT` / `SIBLING_REST_OVERLAP`, **automatically rolls back** to the best prior candidate and stops cleanly.
4. Passing `include_before_after_image=True` returns a `<= 1536 px` side-by-side PNG proving visual improvement rather than silent metric gaming.

## 4. Anti-Goodhart Checklist Before Shipping

- [ ] Did I inspect at least one rendered PNG (`craft_tournament`, `craft_audit_asset`, `craft_auto_repair`, or `scene_headless_capture`) in addition to passing JSON gates?
- [ ] Did I test the asset against its actual target biome (`temperate`, `desert`, `arctic`, `urban_ruins`, `archipelago`)?
- [ ] For animated units or dynamic effects, did I confirm liveness (`check_liveness=True`) and zero `HIGH_BOIL` / `LIMB_SELF_INTERSECTION`?
- [ ] For Godot 2D/3D integration, did I confirm `VRAM <= 262,144 B`, `draw_calls == 1` (Track B) or `CombatDC <= 18` (Path B), `Leaked RIDs == 0`, `orphans_delta == 0`, and `0 B` diff on frozen core files?
