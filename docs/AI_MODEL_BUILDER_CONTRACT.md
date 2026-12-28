# VoxelStack Studio — AI Model Builder Contract (`vscsg/1`, `vscsg/2`, `vsply/1` + Inverse Ref)

> **Goal:** Turn a single reference image, 2D slice strip, `.aseprite`, declarative `vsply/1` slice spec, or procedural `vscsg/1` / `vscsg/2` rig into a **360°-consistent, 6-DOF articulated (and optionally animated `TLV ANIM`) `.vsvox` + `.vsvox.json` + `.vscsg.json`** asset in `<= 2` VLM loops + `< 500 ms` NumPy parametric fitting.
> **Division of Labor:** YOU author **semantic topology, hierarchy, and sockets** (`vscsg/1`, `vscsg/2`, or `vsply/1` JSON). Let **`cli.py build-csg --fit`**, **`cli.py build-ply`**, and **`cli.py author-check`** snap dimensions and return compact `<= 40`-line JSON diagnostics — NEVER try to count raw voxels manually! Fetch compact topic schemas anytime with `python3 cli.py doc-route <csg|ply|aseprite|map|roster|vfx|spritesheet|skill> --schema-json`.

---

## 1. Hard Rules for Authoring `vscsg/1` & `vscsg/2` JSON

1. **Local Part Coordinates Around `(0, 0, 0)`:** Every op inside a part is relative to that part's pivot `(0, 0, 0)` (`+X` right, `+Y` forward, `+Z` up). Bounds expand dynamically at strict `scale = 1.0`.
2. **Use `attach_mode: "roof_locked"` on Turrets / Cupolas:** Automatically locks `attach_xyz[2]` to the parent hull's roof so raising/lowering the hull NEVER breaks turret contact or introduces `Y–Z` drift.
3. **Per-Part Symmetry Only:** Set `"mirror_x": true` on symmetric hulls/turrets (`base_yaw_deg == 0`), and `"mirror_x": false` on asymmetric side radars or rotated turrets (`base_yaw_deg != 0`).
4. **Always Tag Materials (`color_tag` / `material_id`):** Assign distinct `color_tag` strings and explicit `material_id` (`0..15`) from the synced Section 3 LUT (e.g., `0` = Matte Armor, `1` = Painted Steel, `2` = Brushed Metal, `5` = Rubber / Treads, `12` = Dark Gunmetal, `15` = Energy / Emissive) so Linear-RGB de-lighting separates steel armor from dark rubber treads cleanly.
5. **Define 3D `sockets[]` Upfront:** Attach `"muzzle_0"`, `"exhaust_l"`, `"headlight_l"` to the moving `parent_id` (e.g. `"gun"` for barrel recoil) so Godot 4 `resolve_sockets_world_vs()` works immediately.
6. **Kinematic `clips[]` (`v1.4.0+`):** Author volumetric infantry/mech animations declaratively via `clips[]` (`fps`, `loop`, `shadow_stride`, `frames[]` with `bones` transforms using `mirror_x: true` auto-split into `<bone>_l` / `<bone>_r`, `socket_deltas`, and `hip_bob_z` / `attach_deltas`) — all frames pack automatically into one foot-anchored union box (`<= 28` vox / `<= 30×30 px` for `32 px` infantry slab tier!).
7. **Shadow-Tier Budget Discipline for Large Multi-Faction Rosters (`v1.5.4`):** The Path B shadow LRU is `1` page (`16 SB`). Rotating vehicles/turrets (`48` facings) that cross `> 62 px` projected shadow diameter jump from the `64 px` tier (`0.75 SB` per 48-facing part) into the `96 px` tier (`1.92 SB` per part). For `3-FFA` armies with `18–30+` unique assets, keep dynamic vehicle/turret silhouettes compact (`<= 62 px` shadow footprint) and audit via `cli.py build-roster --json` (`budget_mode: "match_partitioned"`).

---

## 2. Supported CSG Primitives (`ops[]`)

| `type` | Required Fields | Optional Fields | Best Used For |
| :--- | :--- | :--- | :--- |
| `box` | `min:[x,y,z]`, `max:[x,y,z]` | `mode`, `mirror_x`, `color`, `color_tag`, `team`, `emissive`, `material_id` | Tracks, blocks, engine decks |
| `chamfer_box` | `min`, `max` | `chamfer_xy`, `chamfer_z`, `chamfer_z_bottom` | Sloped tank hulls & octagonal turrets |
| `wedge` | `min`, `max` | `slope_axis` (`+y/-y/+x/-x`), `slope_bottom` | Front glacis, angled armor skirts |
| `cylinder` | `center`, `radius`, `height` | `axis` (`z/y/x`) | Wheels, circular turret rings, reactors |
| `tube` / `capsule` | `p0`, `p1`, `radius` | `cap` (`flat/round`) | Elevated barrels, skids, exhaust pipes |
| `polygon_extrude` | `points_2d:[[u,v],...]`, `t0`, `t1` | `axis` (`x/y/z`) | Side-profile fuselages & hull silhouettes |
| `sphere` / `ellipsoid` | `center`, `radius` (scalar or `[rx,ry,rz]`) | — | Radar domes, rounded canopies |
| `voxel_list` | `voxels:[[x,y,z],...]` | `mirror_x` | `1 px` antennas, headlights, rivets |
| `smooth_blend` (`vscsg/2`) | `children:[...]` (`box`, `chamfer_box`, `cylinder`, `capsule`, `sphere`, `ellipsoid`) | `k` (default `2.0`), `mirror_x`, `bone`, `bone_pivot`, `mode` | Organic/creature limbs, sculpted joints & curved fuselages (`smin` + `3D Bayer 4x4` in `h ∈ [0.25,0.75]` for `>= 4` vox) |
| `kitbash_*` (`v1.4.3`) | `kitbash_treads`, `kitbash_turret_octa`, `kitbash_rotor_blades`, `kitbash_biped_rig`, `kitbash_radar_dish`, `kitbash_factory_bay` | `mirror_x`, `color`, `team` | Deterministic RTS sub-assemblies (`kitbash_treads` auto-sets `material_id: 5`!) |

---

## 3. Canonical `material_id` Table (`0..15`, Synced Verbatim from `engine/materials.py`)

| `material_id` | Name | `roughness` | `specular` | `metallic` | `fresnel` |
| :---: | :--- | :---: | :---: | :---: | :---: |
| `0` | Matte Armor | `0.82` | `0.15` | `0.05` | `0.04` |
| `1` | Painted Steel | `0.58` | `0.35` | `0.25` | `0.08` |
| `2` | Brushed Metal | `0.38` | `0.65` | `0.78` | `0.18` |
| `3` | Polished Chrome | `0.16` | `0.92` | `0.95` | `0.32` |
| `4` | Glass / Canopy | `0.12` | `0.90` | `0.10` | `0.55` |
| `5` | Rubber / Treads | `0.92` | `0.06` | `0.00` | `0.02` |
| `6` | Concrete / Stone | `0.88` | `0.08` | `0.00` | `0.03` |
| `7` | Sand / Dirt | `0.94` | `0.04` | `0.00` | `0.02` |
| `8` | Foliage / Organic | `0.78` | `0.12` | `0.00` | `0.05` |
| `9` | Wood / Crate | `0.80` | `0.14` | `0.00` | `0.04` |
| `10` | Wet / Gloss | `0.20` | `0.85` | `0.05` | `0.45` |
| `11` | Ceramic / Composite | `0.42` | `0.52` | `0.12` | `0.14` |
| `12` | Dark Gunmetal | `0.46` | `0.55` | `0.72` | `0.16` |
| `13` | Copper / Brass | `0.34` | `0.72` | `0.88` | `0.22` |
| `14` | Hazard / Plastic | `0.45` | `0.42` | `0.05` | `0.10` |
| `15` | Energy / Emissive | `0.15` | `0.80` | `0.00` | `0.30` |

---

## 4. Minimal `vscsg/1` Example (`hull -> turret -> gun`)

```json
{
  "schema": "vscsg/1",
  "asset_id": "light_tank",
  "canonical_dz": 1.0,
  "default_elev_deg": 42.8,
  "parts": [
    {
      "id": "hull", "parent_id": null, "attach_xyz": [0, 0, 0], "mirror_x": true,
      "ops": [
        {"type": "chamfer_box", "min": [-11, -16, 1], "max": [11, 16, 9], "chamfer_xy": 2, "chamfer_z": 1, "color": "#c8d0d8", "color_tag": "armor", "material_id": 0},
        {"type": "box", "min": [8, -17, 0], "max": [13, 17, 7], "mirror_x": true, "color": "#1a1f26", "color_tag": "treads", "material_id": 5}
      ]
    },
    {
      "id": "turret", "parent_id": "hull", "attach_xyz": [0, -1, 9], "attach_mode": "roof_locked", "mirror_x": true,
      "ops": [
        {"type": "chamfer_box", "min": [-6, -7, 0], "max": [6, 6, 6], "chamfer_xy": 2, "chamfer_z": 1, "color": "#a8b4c0", "color_tag": "turret", "material_id": 1, "team": 0.0}
      ]
    },
    {
      "id": "gun", "parent_id": "turret", "attach_xyz": [0, 6, 3], "mirror_x": true,
      "ops": [
        {"type": "tube", "p0": [0, 0, 0], "p1": [0, 14, 0], "radius": 1.4, "color": "#38404a", "color_tag": "barrel", "material_id": 12}
      ]
    }
  ],
  "sockets": [{"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0, 14], "local_z_px": 0, "fire_group": "main"}]
}
```

---

## 5. Canonical `clips[]` Examples (Infantry Walk/Fire & Mech Walk with `smooth_blend`)

### A. Infantry Walk & Fire (`32 px` Slab Tier, `bone` + `socket_deltas`)
```json
{
  "schema": "vscsg/1",
  "asset_id": "rifleman",
  "parts": [{"id": "body", "parent_id": null, "ops": [
    {"type": "box", "min": [-3, -2, 6], "max": [3, 2, 13], "color": "#7b8a72", "material_id": 0, "team": 0.6},
    {"type": "box", "min": [1, -1, 0], "max": [3, 1, 6], "mirror_x": true, "bone": "leg", "bone_pivot": [2, 0, 6], "material_id": 5},
    {"type": "box", "min": [2, 0, 8], "max": [4, 7, 10], "bone": "rifle", "bone_pivot": [3, 1, 9], "material_id": 12}
  ]}],
  "sockets": [{"id": "muzzle_0", "parent_id": "body", "bone": "rifle", "bone_pivot": [3, 1, 9], "kind": "muzzle", "local_offset_px": [3, 7], "local_z_px": 9}],
  "clips": [
    {"id": "walk", "part_id": "body", "fps": 10.0, "loop": true, "shadow_stride": 2, "frames": [
      {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}}},
      {"hip_bob_z": 1.0, "bones": {"leg_l": {"rot_x": 24.0}, "leg_r": {"rot_x": -24.0}}},
      {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": -24.0}, "leg_r": {"rot_x": 24.0}}}
    ]},
    {"id": "fire", "part_id": "body", "fps": 12.0, "loop": false, "frames": [
      {"bones": {"rifle": {"rot_x": 0.0}}, "socket_deltas": {}},
      {"bones": {"rifle": {"translate": [0, -1, 0]}}, "socket_deltas": {"muzzle_0": {"delta_offset_px": [0, -1], "delta_z_px": 0, "delta_yaw_deg": 0}}}
    ]}
  ]
}
```

### B. Articulated Mech Walk (`vscsg/2` `smooth_blend` + `bone` + Child Hip Bobbing)
```json
{
  "schema": "vscsg/2",
  "asset_id": "bio_mech",
  "parts": [
    {"id": "legs", "parent_id": null, "ops": [
      {"type": "smooth_blend", "k": 2.0, "children": [
        {"type": "chamfer_box", "min": [-4, -3, 8], "max": [4, 3, 12], "chamfer_xy": 1, "material_id": 1},
        {"type": "capsule", "p0": [4, 0, 9], "p1": [4, 0, 1], "radius": 2.0, "mirror_x": true, "bone": "leg", "bone_pivot": [4, 0, 9], "material_id": 8}
      ]}
    ]},
    {"id": "torso", "parent_id": "legs", "attach_xyz": [0, 0, 12], "ops": [
      {"type": "chamfer_box", "min": [-6, -5, 0], "max": [6, 6, 8], "chamfer_xy": 2, "material_id": 1}
    ]}
  ],
  "clips": [{"id": "walk", "part_id": "legs", "fps": 10.0, "loop": true, "shadow_stride": 2, "frames": [
    {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}}},
    {"hip_bob_z": 1.5, "bones": {"leg_l": {"rot_x": 25.0}, "leg_r": {"rot_x": -25.0}}},
    {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": -25.0}, "leg_r": {"rot_x": 25.0}}}
  ]}]
}
```

---

## 6. `VoxelVfxDirector` 5-Axis Recipe Reference (`rig.enable_vfx()`, `<= 2` DCs)

Unified LUT-free 1-shader `MultiMesh` (`COLOR` + `INSTANCE_CUSTOM`, sleeps when `icon_melt_u >= 0.5`). Keep `HDR > 1.02` for Bilateral Bloom (`blend_add` uses `ALPHA = 1.0`, `blend_mix` uses `ALPHA >= 0.55` so `dst.a >= 0.0`):

| Recipe | Axis 1: Shape | Axis 2: Color / HDR | Axis 3: Timing / Progress | Axis 4: Thickness / Freq | Axis 5: Additive vs Mix |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Muzzle Flash** | Cone / Starburst | `#ffd27a` (`HDR 1.6–2.4`) | `0.08–0.14 s`, fast decay | Tight core, `0` scroll freq | `blend_add` (`ALPHA = 1.0`) |
| **Laser / Rail Beam** | Oriented Quad Beam | `#38e8ff` (`HDR 1.8–3.0`) | `0.15–0.35 s`, ease-out width | `1.5–4 px` width, high-freq pulse | `blend_add` (`ALPHA = 1.0`) |
| **Shockwave Ring** | Expanding Ground Ring | `#ffaa44` (`HDR 1.2–1.6`) | `0.30–0.60 s`, `r(t) ~ t^0.6` | `2–4 px` rim, `1` pulse | `blend_add` (`ALPHA = 1.0`) |
| **Smoke / Steam Plume** | Soft Billboard Disc | `#565e68` (`LDR <= 0.85`) | `0.80–1.80 s`, slow rise | Wide radius, low-freq curl | `blend_mix` (`ALPHA >= 0.55`) |
| **Shield / EMP Pulse** | Dome / Hex Halo | `#60a5fa` (`HDR 1.3–1.8`) | `0.25–0.50 s`, snap-in/fade | `1–2 px` edge, `6–12 Hz` shimmer | `blend_mix` (`ALPHA >= 0.55`) |

---

## 7. Closed-Loop Workflow (`<= 2` VLM Cycles)

1. **Draft & Numeric Snap (Mechanical Units — Preferred):**
   ```bash
   python3 cli.py build-csg draft.vscsg.json --ref ref.png --out ./out --fit --project-colors --projection ortho
   ```
   *(Pass `--projection perspective --target-size 28x38x17` for high-res concept art; pass `--sun-az 315 --sun-el 52` if you can see the light direction clearly.)*
2. **Inspect `<id>_critic_sheet.png` + `<id>_diff_audit.json`:**
   - Check `csg_validation.errors` (fix any schema errors first).
   - Check `pass_gate` (`IoU >= 0.94` ortho / `>= 0.88` perspective, `floating_components == 0`).
   - Check Panel 4 (`360°: 0°/90°/180°/TOP`) to confirm zero cardboard overfit or distorted rear/side geometry.
   - If `pass_gate == false`, use `part_deltas` (`bbox_gap_px` + `horizontal_xy_fix` / `vertical_z_fix`) to refine topology once and re-run `--fit`.
3. **2D Sprite-Stacking Slices / `.aseprite` Live Authoring (`v1.4.0+`):**
   ```bash
   python3 cli.py import-slices ./trooper_slices_dir --out ./out --watch
   ```
   *(Accepts `.aseprite`/`.ase` files, Mode A Path A `metadata.json` bundles, Mode B raw PNG strips/grids with optional `_normal/_emissive/_team/_material` sidecars, or Mode C named clip folders `idle.png / walk.png / fire.png / die.png` -> emits `VSVX v1 + TLV ANIM` `.vsvox` + `.vsvox.json`!)*
4. **Organic / `.glb` / `.vox` Path (Alternative):**
   ```bash
   python3 cli.py refine-ref mesh.glb --ref ref.png --out ./out --mirror-x --split auto
   ```
   *(Supply `--split parts.json` for non-standard articulated hierarchies; `splitter.py` runs AFTER de-lighting to keep under-turret roofs spotless.)*
5. **Declarative `vsply/1` Slice Compiler & Closed-Loop `author-check` (`v1.5.4`, Preferred for Crisp Sprite-Stack Profiles):**
   ```bash
   # Inspect machine-readable vsply/1 JSON schema (ascii_grid w/ mirror_x/xy, extrude, taper/chamfer, loft, cut/engrave, anchor_pins, solid_interior)
   python3 cli.py doc-route ply --schema-json
   # Compile pure-NumPy vsply/1 -> .vsvox (zero eval) and run 1-shot closed-loop QA (<= 40-line JSON card w/ live vsvox_ndotl + diagnostics[])
   python3 cli.py build-ply draft.vsply.json --out ./out
   python3 cli.py author-check draft.vsply.json --out ./out_check
   ```
   *(Also accepts `vscsg/1` & `vscsg/2` specs in `author-check`, and runs via `POST /api/v2/ply/build` & `POST /api/v2/llm/author-check`.)*
6. **Verify Live Drop-In Readiness:** Run `python3 cli.py validate-asset <id>.vsvox --role infantry|vehicle|aircraft|building` (returns backward-compatible `errors: list[str]` + structured `diagnostics: list[dict]`), then load `<id>.vsvox` inside `VoxelViewportRig` and confirm `godot --headless --quit-after 3` reports `run_scene_audit()["ok"] == true` with `0` warnings (or inspect `rig.capture_ai_diagnostic_sheet("diag.png")`).
