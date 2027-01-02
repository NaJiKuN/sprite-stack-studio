# `vscsg/2` Hierarchical Procedural Voxel CSG Reference

Source of truth: `engine/csg_voxel.py`, `engine/rig_kinematics.py`, `engine/spec_kits.py`, `engine/kitbash.py`, `engine/materials.py`, `engine/types.py`.
Valid schemas: `"vscsg/1"`, `"vscsg/2"`. Compiled directly into `.vsvox` via:

```bash
python3 cli.py build-csg <spec.json> --out <dir> [--asset-id <id>] [--ref <img.png>] [--fit] [--project-colors] [--strip-outline auto|0|1] [--projection ortho|perspective] [--yaw 45.0] [--elev 42.8] [--fix-pose] [--sun-az <deg>] [--sun-el <deg>] [--art-scale <n>] [--target-size WxDxZ] [--preset armor] [--kit-dir <dir>] [--drop-floating]
```

REST: `POST /api/v2/csg/build`.

## 1. Root & Part Fields

Root spec fields:
- `schema`: `"vscsg/1"` or `"vscsg/2"`
- `asset_id`: safe ID matching `^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$`
- `canonical_dz`: finite float in `(0, 16.0]` (default `1.0`)
- `default_elev_deg`: float (default `42.8`)
- `voxel_size`: optional finite float in `(0, 16.0]`
- `palette`: optional array of hex colors (triggers Oklab palette lock)
- `surface_patterns`: optional `true` or list (default when `true`: `["panel_seams", "rivet_trim", "bayer_weathering"]`), plus `surface_pattern_seed` (default `1`) and `surface_pattern_max_delta_l` (default `0.07`)
- `parts[]`: non-empty array; at least one root part with `parent_id: null`
- `bones`: optional hierarchical bone dictionary (see §6)
- `ik[]`: optional 2-bone analytic IK constraint list (see §6)
- `snap_voxel_bob` / `snap_bones`: optional integer bob snapping to prevent idle pixel boil (see §6)
- `extends`, `remove`, `use[]`, `defaults`, `with`: optional inheritance/kit composition directives (see §7)
- `review`: optional `{"keep": [...], "strict": false}` feature visibility rules (see [author_check_gates.md](./author_check_gates.md))
- `sockets[]`: optional array referencing valid `parent_id`
- `clips[]`: optional array of articulated frame clips

Part fields (`parts[]`):
- `id`: unique safe ID
- `parent_id`: parent part `id` or `null` (cycles rejected by `csg_validate()`)
- `attach_xyz`: `[x, y, z]` attachment point in parent local space
- `pivot_xyz`: `[x, y, z]` local rotation pivot
- `attach_mode`: `"free"` (default) or `"roof_locked"`
- `base_yaw_deg`: float (default `0.0`)
- `caster_layer_default`: `0` (ground, default) or `1` (elevated/aircraft)
- `motion`: optional dict (`"mode": "static"|"spin"|"sweep"|"scan_pause"|"piston"`, `"axis": "z"`, `"speed_deg_s": 36.0`, `"sweep_deg": 75.0`, `"direction": 1|-1`, plus `v1.6.6` `"pause_sec"` default `0.6` clamped `[0..30]` for `"scan_pause"` and `"stroke_px"` default `4.0` clamped `[0..64]` for `"piston"`; omitted when serializing other modes, NaN/Inf/bool rejected)
- `recoil`: optional dict (e.g. `{"enabled": true, "distance_px": 2.0, "duration_ms": 160, "fire_mode": "simultaneous"|"alternate", "rpm": 120}`)
- `ops[]`: non-empty array with at least one `"mode": "add"` op (or `kitbash_*` macro)

## 2. `BODY_PLANS` Templates (`build_csg_from_body_plan`)

| Plan Key | Structure & Rig | Default Motion / Recoil / Clips |
| --- | --- | --- |
| `biped_trooper` | Single root `body` using `smooth_blend` (`k: 1.4`) torso/head/mirrored capsule limbs, visor, team badge, rifle | `sockets`: `muzzle_0`; `clips`: `walk` (`fps: 8.0`, `shadow_stride: 2`, `hip_bob_z`, `leg_l/leg_r/arm_l/arm_r`) |
| `quadruped_mech` | `legs` (root) -> `torso` (`roof_locked`) -> `gun` | `torso` sweep `45 deg`; `gun` recoil `simultaneous`; `clips`: `walk` (`leg_f_l/r`, `leg_b_l/r`) |
| `tracked_hull` | `hull` (root, wedge glacis + mirrored treads) -> `turret` (`roof_locked`) -> `gun` | `turret` sweep `75 deg`; `gun` recoil `simultaneous`; `sockets`: `muzzle_0` |
| `vtol_craft` | `fuselage` (root, `caster_layer_default: 1`) -> `rotor_l` & `rotor_r` (`caster_layer_default: 1`) | Counter-rotating spin `+/-720 deg/s`; `sockets`: `exhaust_l`, `exhaust_r` |
| `turret_bunker` | `bunker` (root, concrete `material_id: 6`) -> `turret` (`roof_locked`) -> `gun` | `turret` sweep `90 deg`; twin tubes, recoil `alternate`; `sockets`: `muzzle_0` |

Overrides supported by `build_csg_from_body_plan(plan_name, overrides)`: `asset_id`, `canonical_dz`, `default_elev_deg`, `palette`, `scale`, `primary_color`, `secondary_color`, `emissive_color`, `surface_patterns` (alias `patterns`), `surface_pattern_seed`, `surface_pattern_max_delta_l`.

## 3. Core `ops[]` Primitives (`VALID_OP_TYPES`)

Shared optional op fields: `mode` (`"add"` default | `"subtract"`), `color` (hex or `[r,g,b]`), `team` (`0..1`), `emissive` (`0..1`), `material_id` (`0..15`), `mirror_x` (`bool`), `bone` (`str`), `bone_pivot` (`[x,y,z]`), `tag` (`str`), `shell` (`float > 0` or `{"thickness": t}` on SDF ops & `smooth_blend`, evaluating `abs(d) - 0.5 * thickness`).

| Op `type` | Required / Key Geometry Params | Notes |
| --- | --- | --- |
| `box` | `min: [x,y,z]`, `max: [x,y,z]` | Axis-aligned box (`min < max`, extent `<= 256`) |
| `chamfer_box` | `min`, `max`, `chamfer_xy?`, `chamfer_z?`, `chamfer_z_bottom?` | Beveled armored block |
| `wedge` | `min`, `max`, `slope_axis?` (`"+y"`, `"y"`, `"-y"`, `"+x"`, `"x"`, `"-x"`), `slope_bottom?` | Sloped glacis/nose; `slope_axis` defaults to `"+y"` |
| `cylinder` | `center?`, `radius` (`> 0`), `height` (`> 0`), `axis?` (`"x"\|"y"\|"z"`, default `"z"`) | Solid cylinder |
| `tube` | `p0: [x,y,z]`, `p1: [x,y,z]`, `radius` (`> 0`), `inner_radius?` | Barrel/pipe segment along `p0->p1` |
| `capsule` | `p0: [x,y,z]`, `p1: [x,y,z]`, `radius` (`> 0`) | Rounded limb/strut along `p0->p1` |
| `polygon_extrude` | `points_2d` (`>= 3` `[u,v]` verts), `t0`, `t1` (`t0 < t1`), `axis?` (`"x"\|"y"\|"z"`, default `"x"`) | Extruded 2D polygon |
| `sphere` | `center?`, `radius` (scalar or `[rx,ry,rz]`) | Sphere primitive |
| `ellipsoid` | `center?`, `radius` (`[rx,ry,rz]` or scalar) | Ellipsoid canopy/hull |
| `voxel_list` | `voxels` (non-empty list of `[x,y,z]`, max `65536` entries) | Explicit sparse voxels |
| `revolve` | `profile` (`>= 2` `[r, h]` pts, `r >= 0`), `axis?` (`"z"\|"x"\|"y"`), `center?`, `angle_range?` (`[deg_min, deg_max]`, default `[0, 360]`), `thickness?` | Exact 2D polygon SDF revolved around `axis` with angular sector clip (helmets, pauldrons, domes) |
| `spline_tube` | `points` (`2..16` `[x,y,z]` pts), `radius` (scalar or `[r0, r1]`) or `radii` (`>= 2`), `samples?` (`4..64`, default `20`) | Piecewise-interpolated `sdRoundCone` SDF chain (cloaks, straps, cables, organic hoses) |
| `smooth_blend` | `k` (default `2.0`, `>= 0`), `blend_mode?` (`"smooth"\|"chamfer"\|"groove"`), `groove_depth?` (`> 0`), `children[]` (non-empty, >= 1 `"add"` child) | Organic SDF blend (`chamfer`: 45° bevel; `groove`: seam cutout at `groove_depth`). Allowed child types: `box`, `chamfer_box`, `cylinder`, `capsule`, `sphere`, `ellipsoid`, `revolve`, `spline_tube`, nested `smooth_blend` |

Validation caps (`engine/csg_voxel.py`): `CSG_MAX_COORD = 512.0`, `CSG_MAX_EXTENT = 256.0`, `CSG_MAX_AXIS_VOXELS = 256`, `CSG_MAX_VOLUME_VOXELS = 16777216` (`256^3`), `CSG_MAX_VOXEL_SIZE = 16.0`, `CSG_MAX_VOXEL_LIST_LEN = 65536`, `MAX_OP_DEPTH = 32`.

## 4. `kitbash_*` Macro Expansion (`engine/kitbash.py`)

`expand_kitbash_macros()` deterministically expands these 6 macro types before validation and compilation:

| Macro `type` | Key Parameters & Defaults | Expanded Output |
| --- | --- | --- |
| `kitbash_treads` | `x_offset` (`6.0`), `width` (`7.0`), `length` (`32.0`), `height` (`6.0`), `z0` (`0.0`), `y_center` (`0.0`), `color` (`#30363e`), `trim_color` (`#6e7682`), `armor_color` (`#9aa4b0`), `material_id` (`5`), `mirror_x` (`true`), `team` (`0.0`) | Rubber tread belt + front/rear sprockets + armored sponson |
| `kitbash_turret_octa` | `width` (`14.0`), `depth` (`18.0`), `height` (`8.0`), `z0` (`0.0`), `y_offset` (`0.0`), `color` (`#aeb6be`), `accent_color` (`#56606c`), `team` (`0.0`), `material_id` (`1`) | Octagonal turret body + crown + cupola + rear bustle |
| `kitbash_rotor_blades` | `radius` (`15.0`), `hub_radius` (`2.5`), `blade_width` (`2.0`), `z0` (`0.0`), `blades` (`4`), `color` (`#2c323a`), `tip_color` (`#ebbc2d`), `material_id` (`12`) | Hub + 2 or 4 blades with hazard tips (`material_id: 14`) |
| `kitbash_biped_rig` | `hip_z` (`10.0`), `leg_x` (`4.0`), `leg_w` (`3.0`), `foot_len` (`6.0`), `color` (`#7e8c9a`), `pelvis_color` (`#566270`), `boot_color` (`#303640`), `team` (`0.35`) | Pelvis + mirrored `leg` bone limbs & boots (`bone_pivot: [leg_x, 0, hip_z]`) |
| `kitbash_radar_dish` | `center` (`[0,0,0]`), `radius` (`6.0`), `mast_h` (`7.0`), `color` (`#ced6e0`), `accent_color` (`#48525e`) | Mast + chamfered dish + feed horn tube |
| `kitbash_factory_bay` | `min` (`[-24,-20,0]`), `max` (`[24,20,28]`), `bay_width` (`w*0.42`), `bay_height` (`h*0.52`), `wall_color` (`#848c98`), `trim_color` (`#4c5460`), `hazard_color` (`#e8ba24`), `team` (`0.0`) | Plinth + factory core + recessed front bay subtract + hazard lintel (`material_id: 14`) |

## 5. 4-Bit `material_id` LUT (`0..15`, `engine/materials.py`)

| ID | Class | Rough | Spec | Metal | Fresnel | Preview Hex |
| --- | --- | --- | --- | --- | --- | --- |
| 0 | Matte Armor | 0.82 | 0.15 | 0.05 | 0.04 | `#6b7280` |
| 1 | Painted Steel | 0.58 | 0.35 | 0.25 | 0.08 | `#3b82f6` |
| 2 | Brushed Metal | 0.38 | 0.65 | 0.78 | 0.18 | `#cbd5e1` |
| 3 | Polished Chrome | 0.16 | 0.92 | 0.95 | 0.32 | `#f8fafc` |
| 4 | Glass / Canopy | 0.12 | 0.90 | 0.10 | 0.55 | `#38bdf8` |
| 5 | Rubber / Treads | 0.92 | 0.06 | 0.00 | 0.02 | `#1f2937` |
| 6 | Concrete / Stone | 0.88 | 0.08 | 0.00 | 0.03 | `#9ca3af` |
| 7 | Sand / Dirt | 0.94 | 0.04 | 0.00 | 0.02 | `#d6b27a` |
| 8 | Foliage / Organic | 0.78 | 0.12 | 0.00 | 0.05 | `#22c55e` |
| 9 | Wood / Crate | 0.80 | 0.14 | 0.00 | 0.04 | `#a16207` |
| 10 | Wet / Gloss | 0.20 | 0.85 | 0.05 | 0.45 | `#0ea5e9` |
| 11 | Ceramic / Composite | 0.42 | 0.52 | 0.12 | 0.14 | `#e2e8f0` |
| 12 | Dark Gunmetal | 0.46 | 0.55 | 0.72 | 0.16 | `#475569` |
| 13 | Copper / Brass | 0.34 | 0.72 | 0.88 | 0.22 | `#d97706` |
| 14 | Hazard / Plastic | 0.45 | 0.42 | 0.05 | 0.10 | `#eab308` |
| 15 | Energy / Emissive | 0.15 | 0.80 | 0.00 | 0.30 | `#a855f7` |

Exact `@material` decoding uses only `MATERIAL_PREVIEW_COLORS` RGB matches or raw grayscale `R==G==B<=15` (no Euclidean nearest-color fallback).

## 6. `bones`, `2-Bone IK`, `clips[]`, Safe AST Expressions & `socket_deltas`

- **Hierarchical `bones` (`engine/rig_kinematics.py`):** map bone name -> `{parent: str|null, pivot: [x,y,z], pos?: [x,y,z], rot?: [rx,ry,rz], inherit_rot?: true, mirror_x?: false}`.
  - Setting `mirror_x: true` auto-generates the `_l`/`_r` mirror pair (negating `pivot[0]`, `pos[0]`, `rot[1]`, `rot[2]` and swapping lateral parent suffixes).
  - Unknown parents and hierarchy cycles are rejected during `csg_validate()`. FK guarantees zero-gap joint continuity in topological order.
- **`2-Bone Analytic IK` (`ik[]`):** `{id, start (bone or [x,y,z]), joint, end?, upper?, lengths?: [l1,l2], pole: [x,y,z], target: [x,y,z], mirror_x?: false}`.
  - Clamps target distance to `[|l1 - l2| + eps, (l1 + l2) * (1 - 1e-5)]` and falls back to a deterministic perpendicular axis if `pole` is parallel to `target - start`. Re-propagates FK to descendant bones (`end` hands/feet) and drives `socket_deltas` from the solved world transform.
- **Sockets:** `id`, `parent_id`, `kind` (`"muzzle"`, `"exhaust"`, `"light"`, `"custom"`), `local_offset_px: [x, y]`, `local_z_px`, `yaw_deg`, optional `fire_group`, `bone`, `bone_pivot`.
- **Clips (`clips[]`):** `id` (or `name`), optional `part_id`, `fps` (`(0, 240]`, default `10.0`), `loop` (default `true`), `shadow_stride` (`1..64`, default `1`), `snap_voxel_bob?`, `snap_bones?`. Total expanded animation frames across a spec must be `<= 64`. Three authoring forms:
  1. **Explicit keyframes:** `frames: [{hip_bob_z?, bob_xyz?, bones?, ik?, duration_ms?, events?, attach_deltas?, socket_deltas?}]`.
  2. **Cyclic AST expressions:** `frames: int (1..64)` + optional `channels: {name: expr}` + expression strings inside `hip_bob_z`, `bob_xyz`, `bones`, `ik`, plus `durations_ms[]` and `events: {"<idx>": [...]}`.
     - Zero `eval()`/`exec()`/`compile()` — strictly `ast.parse(..., mode="eval")` (`<= 256` chars, `<= 64` AST nodes, `|exp| <= 12`, `|base| <= 1e4`, `|result| <= 1e9`).
     - Vars: `f`, `n`, `t`, `p` (`2*pi*t`), `pi`, `tau`, plus earlier `channels`. Functions: `sin`, `cos`, `abs`, `sqrt`, `min`, `max`, `clamp`, `smoothstep`, `pulse`.
  3. **Pose-to-Pose `keys[]`:** `keys: [{pose: {bones?, ik?, hip_bob_z?, bob_xyz?}, tween: 0..16, ease: "linear"|"in"|"out"|"inout", duration_ms?, events?}]`.
- **`snap_voxel_bob` & `socket_deltas`:**
  - Setting `snap_voxel_bob: true` (root or clip level, optionally scoped by `snap_bones[]`) rounds root bob and bone translations to integer voxels to eliminate idle pixel boil.
  - `hip_bob_z`/`bob_xyz` normalize frame 0 so `delta_xyz(frame 0) === (0, 0, 0)`; child parts emit sparse `attach_deltas`. `socket_deltas` are either explicit or derived automatically from the solved bone (including IK-driven hands).
- **Path A `ground_speed` embedding (`v1.6.6`, `engine/spritesheet_exporter.py`):**
  - `export_vsvox_to_path_a()` embeds sidecar `motion_meta["ground_speed"]` directly into Path A `metadata.json` when present and non-empty (omitted when absent/empty), letting `DistanceGait2D` auto-compute `stride_vox = ground_speed * clip_dur`.

## 7. Parametric Inheritance, Morphology Templates & Infantry Kits (`engine/spec_kits.py`)

`resolve_spec_inheritance()` runs before macro expansion and validation, attributing errors with origin labels (`extends:...`, `kit:... (as ...)`) while blocking path traversal and `extends` cycles (`max_depth = 8`).

- **`_META_KEYS` (`v1.6.7`):** `("extends", "remove", "use", "defaults", "with")`. Child `"with"` dicts override base `"defaults"` down `_resolve_recursive()` so both direct `BUILTIN_TEMPLATES[name]` compilation and child overrides resolve cleanly.
- **`extends`:** built-in template key or safe relative `.json` path (rooted at spec parent dir or `--kit-dir`). Merges `template["bones"]` by key and `ik`/`parts`/`sockets`/`clips` by `id` (appends `ops` unless `replace_ops: true`).
- **`remove`:** list of op `tag` strings or structured `{ops?, parts?, bones?, ik?, sockets?, clips?}` object.
- **`use[]`:** `[{kit, as?, at_bone?, at_part?, offset?: [dx,dy,dz], scale?, mirror_x?, with?: {...}}]` with safe typed `"$param"` / `"${param}"` substitution (zero `eval()`). Inherits bone `pivot`, tags ops with `as`, mounts kit `sockets`, and merges kit `review.keep`.
- **`BUILTIN_TEMPLATES` (`infantry_humanoid` + 5 `v1.6.7` Morphology Templates):**
  - `infantry_humanoid`: `role: "infantry"` compliant (`<= 28` vox, `>= 2x2` limbs, `0` floating components), full bone + `2-Bone IK` rig, `6` clips (`idle` with `snap_voxel_bob: true`, `walk`, `run`, `fire`, `melee`, `die`; `27` frames total).
  - `quadruped_walker_rig`: `pelvis`/`chest`/`head`/`tail` + 4 2-bone legs (`leg_fl/fr/bl/br`) + diagonal trot `walk` & `idle` clips.
  - `hexapod_crawler_rig`: `thorax`/`abdomen`/`head` + 6 alternating-tripod legs (`leg_fl/ml/bl/fr/mr/br`) + `walk` & `idle`.
  - `winged_flyer_rig`: `body`/`tail` + `wing_l`/`wing_r` inner+outer flap hierarchy + `fly` & `glide`.
  - `axial_serpent_rig`: `head` + `seg_1..seg_5` sine-propagated `slither`.
  - `mechanical_turret_rig`: multi-part `hull` + `turret` (`scan_pause`) + `barrel` child with `muzzle_0` socket + optional `radar` spin.
- **`BUILTIN_KITS` (6 modular kits enabling `<= 80`-line trooper specs):**
  `sculpted_head` (groove-blended jaw/brow/visor), `combat_helmet` (`revolve` + `shell` + visor), `assault_rifle` (`muzzle_0` socket), `shoulder_pauldron` (sector `revolve` + `team` emblem), `tactical_cloak` (`spline_tube` + `shell`), `field_backpack` (`chamfer_box` + `spline_tube` straps + `emissive` LED).

## 8. Bone+Part Clearance QA & 5-View Orientation Review (`v1.6.7`, `engine/motion_qa.py` & `engine/mesh_voxelizer.py`)

- **Bone+Part Clearance (`audit_limb_clearance()`):**
  - `csg_voxel.py` records sparse pre-overwrite world-space packed `int64` keys in top-level `bundle["bone_voxel_keys_by_frame"]` (including `smooth_blend` ops via `bone_occ_out`; never inside `motion_meta`).
  - Audits multi-part pairs (bundles + `.vsvox`) and intra-part multi-bone pairs (pure NumPy, `< 2 ms`), collapses zero-voxel bridge bones, applies `joint_guard_vox = 2.0` on sibling pivots only (`lca not in (bone_A, bone_B)`), measures `delta_ov = max(0, ov_f - ov_f0)` on ancestor/descendant pairs, and emits `LIMB_SELF_INTERSECTION` / `LIMB_TIGHT_CLEARANCE` (with `REPAIR_HINTS` in `ply_dsl.py`; advisory unless `review.strict: true`).
- **5-View Axis-Only Orientation Review (`render_orientation_review_sheet()`):**
  - Renders 5 orthographic panels `(90°,0°)`, `(270°,0°)`, `(0°,0°)`, `(180°,0°)`, `(0°,90°)` (`4x NEAREST`) centered on `pts_w - cam_c[None, :]` with per-view headlamp lighting, RGB axis triad, and programmatic axis-only captions from `camera_basis_vs()` (**zero `"Front"`/`"Back"` labels**).
  - Writes `<asset_id>_orientation_review.png` + `.json` with `"canonical_voxel_front": "+Y"` (2D runtime `+X` heading noted separately).
  - Locks 8 chirality-clean `mesh_voxelizer._AXIS_PRESETS` (`z_up_pos_y/rot180/pos_x/neg_x` with `det = +1`; `gltf_y_up_pos_z/rot180/pos_x/neg_x` with `det = -1` so `det(P_sw @ M) = +1`; `parse_axis_convention` uses `r = np.cross(u_vec, f_vec)` and rejects collinear axes).
- **Attribution:** Morphology templates, clearance audits, and axis-only orientation sheets are clean-room designs inspired by `OpenDCAI/GameFactory-3A` (Apache-2.0 — zero copied code or extra deps).

## 9. `v1.7.2` Architectural Macros, `paint_stamp`, Surface Patterns & Gap Welding

- **`paint_stamp` (14th `VALID_OP_TYPES` op):** Post-geometry surface-only stamp (`face: front|back|left|right|top`, optional `target_part`, `origin`, `size`/`pattern`, `color`, `emissive`, `material_id`) painting only the nearest visible occupied voxel — never plugs open windows or `hoop` gaps.
- **`ARCH_MACRO_TYPES` (`engine/kitbash.py`, 5 macros alongside 6 `KITBASH_MACRO_TYPES`):** `beam` (face-to-face 6-conn 3D Bresenham), `hoop` (exterior handle with negative-space clearance), `frame` (hollow window/door frame), `gable` (stepped pitched roof), `arch` (pier + vaulted tunnel).
- **`surface_patterns` (`9` Oklab-bounded patterns):** `panel_seams`, `rivet_trim`, `bayer_weathering`, `wood_planks`, `stone_masonry`, `roof_tiles`, `leaf_clusters`, `cloth_folds`, `metal_glints`.
- **Topological Gap Welder & Zero-LLM Synthesis:** `--weld-gaps {0,1,2}` (`weld_voxel_gaps` with `detached_origins`), `refine-ref --from-png --thickness-profile rounded|bevel --back-fill mirrored|plain --breathing-idle-4f`, `import-3d --animation-clip <name> --fps <n>` (skinned glTF 2.0 LBS 4/8 + morph + slerp), and `export-path-a --format vox|glb|package` + `--apng` / `--exterior-outline-only`.

See [SKILL.md](../SKILL.md) and [author_check_gates.md](./author_check_gates.md) for the closed-loop verification workflow.
