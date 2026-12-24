# VoxelStack Studio — AI Model Builder Contract (`vscsg/1` + Inverse Ref)

> **Goal:** Turn a single reference image, 2D slice strip, or procedural `vscsg/1` rig into a **360°-consistent, 6-DOF articulated (and optionally animated `TLV ANIM`) `.vsvox` + `.vsvox.json` + `.vscsg.json`** asset in `<= 2` VLM loops + `< 500 ms` NumPy parametric fitting.
> **Division of Labor:** YOU author **semantic topology, hierarchy, and sockets** (`vscsg/1` JSON). Let **`cli.py build-csg --fit`** snap exact voxel dimensions numerically — NEVER try to count pixels manually or emit raw voxel arrays!

---

## 1. Hard Rules for Authoring `vscsg/1` JSON

1. **Local Part Coordinates Around `(0, 0, 0)`:** Every op inside a part is relative to that part's pivot `(0, 0, 0)` (`+X` right, `+Y` forward, `+Z` up). Bounds expand dynamically at strict `scale = 1.0`.
2. **Use `attach_mode: "roof_locked"` on Turrets / Cupolas:** Automatically locks `attach_xyz[2]` to the parent hull's roof so raising/lowering the hull NEVER breaks turret contact or introduces `Y–Z` drift.
3. **Per-Part Symmetry Only:** Set `"mirror_x": true` on symmetric hulls/turrets (`base_yaw_deg == 0`), and `"mirror_x": false` on asymmetric side radars or rotated turrets (`base_yaw_deg != 0`).
4. **Always Tag Materials (`color_tag` / `material_id`):** Assign distinct `color_tag` strings (e.g. `"armor_light"`, `"treads"`, `"gunmetal"`, `"team_stripe"`) so Linear-RGB de-lighting separates steel armor from dark rubber treads cleanly (`0` track bleaching). Exact `material_id` IDs: **`0` = Matte/Armor, `1` = Gunmetal, `2` = Painted Metal, `3` = Polished Chrome, `4` = Glass/Canopy, `5` = Rubber/Treads (animated by `tread_phase`!), `6` = Emissive**.
5. **Define 3D `sockets[]` Upfront:** Attach `"muzzle_0"`, `"exhaust_l"`, `"headlight_l"` to the moving `parent_id` (e.g. `"gun"` for barrel recoil) so Godot 4 `resolve_sockets_world_vs()` works immediately.
6. **Kinematic `clips[]` (`v1.4.0`):** Author volumetric infantry/mech animations declaratively via `clips[]` (`fps`, `loop`, `shadow_stride`, `frames[]` with `op_transforms` using `side: "left"|"right"` auto-split, `socket_deltas`, and parent `attach_deltas` for Hip Bobbing) — all frames pack automatically into one foot-anchored union box (`<= 30×30 px` for `32 px` infantry slab tier!).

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
| `kitbash_*` (`v1.4.3`) | `kitbash_treads`, `kitbash_turret_octa`, `kitbash_rotor_blades`, `kitbash_biped_rig`, `kitbash_radar_dish`, `kitbash_factory_bay` | `mirror_x`, `color`, `team` | Deterministic RTS sub-assemblies (`kitbash_treads` auto-sets `material_id: 5`!) |

---

## 3. Minimal `vscsg/1` Example (`hull -> turret -> gun`)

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
        {"type": "chamfer_box", "min": [-11, -16, 1], "max": [11, 16, 9], "chamfer_xy": 2, "chamfer_z": 1, "color": "#c8d0d8", "color_tag": "armor"},
        {"type": "box", "min": [8, -17, 0], "max": [13, 17, 7], "mirror_x": true, "color": "#1a1f26", "color_tag": "treads", "material_id": 5}
      ]
    },
    {
      "id": "turret", "parent_id": "hull", "attach_xyz": [0, -1, 9], "attach_mode": "roof_locked", "mirror_x": true,
      "ops": [
        {"type": "chamfer_box", "min": [-6, -7, 0], "max": [6, 6, 6], "chamfer_xy": 2, "chamfer_z": 1, "color": "#a8b4c0", "color_tag": "turret", "team": 0.0}
      ]
    },
    {
      "id": "gun", "parent_id": "turret", "attach_xyz": [0, 6, 3], "mirror_x": true,
      "ops": [
        {"type": "tube", "p0": [0, 0, 0], "p1": [0, 14, 0], "radius": 1.4, "color": "#38404a", "color_tag": "barrel", "material_id": 1}
      ]
    }
  ],
  "sockets": [{"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0, 14], "local_z_px": 0, "fire_group": "main"}]
}
```

---

## 4. Closed-Loop Workflow (`<= 2` VLM Cycles)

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
3. **2D Sprite-Stacking Slices / Aseprite Live Authoring (`v1.4.0`):**
   ```bash
   python3 cli.py import-slices ./trooper_slices_dir --out ./out --watch
   ```
   *(Accepts Mode A Path A `metadata.json` bundles, Mode B raw PNG strips/grids with optional `_normal/_emissive/_team` sidecars, or Mode C named clip folders `idle.png / walk.png / fire.png / die.png` -> emits `VSVX v1 + TLV ANIM` `.vsvox` + `.vsvox.json` with `0` Path A duplication!)*
4. **Organic / `.glb` / `.vox` Path (Alternative):**
   ```bash
   python3 cli.py refine-ref mesh.glb --ref ref.png --out ./out --mirror-x --split auto
   ```
   *(Supply `--split parts.json` for non-standard articulated hierarchies; `splitter.py` runs AFTER de-lighting to keep under-turret roofs spotless.)*
5. **Verify Live Drop-In Readiness:** Run `python3 cli.py validate-asset <id>.vsvox --role infantry|vehicle|aircraft|building` (JSON budget/26-conn/socket QA gate), then load `<id>.vsvox` inside `VoxelViewportRig` and confirm `godot --headless --quit-after 3` reports `run_scene_audit()["ok"] == true` with `0` warnings (or inspect `rig.capture_ai_diagnostic_sheet("diag.png")`).
