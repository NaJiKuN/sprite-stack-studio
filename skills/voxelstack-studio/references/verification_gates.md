# VoxelStack Studio — Verification Gates Reference

Return to [SKILL.md](../SKILL.md). See also [cli_command_map.md](./cli_command_map.md).

Run the narrowest gate matching your change, then widen before closing a milestone.

## 1. CLI Asset, Map & Simulation Gates

```bash
# 1) Closed LLM asset check (builds .vsvox, runs vsvox_ndotl look-round + validate-asset)
python3 cli.py author-check <spec_or_vsvox> --role infantry|vehicle|aircraft|building|any

# 2) Binary .vsvox GPU budget, 32px slab, floating voxel & socket check
python3 cli.py validate-asset <asset.vsvox> --role any --json

# 3) vsmap/1 RFC-1950 bounds, Q10-FIM reachability & symmetry check
python3 cli.py validate-map <map.vsmap.json> --json

# 4) Deterministic headless Godot RTS skirmish probe
python3 cli.py sim-probe --factions vanguard,synapse --ticks 600 --seed 1337 --json
```

Pass expectations:
- `author-check`: JSON `"ok": true`, `"baked_warn": false`, no blocking `diag_codes` (`BAKED_SHADOW`, `FLOATING_PIVOT`, `GROUND_Z_DETACHED`, `SIBLING_REST_OVERLAP`, `THIN_RUN`).
- `validate-asset`: exit `0`, JSON `"ok": true`.
- `validate-map`: exit `0`, JSON `"ok": true`.
- `sim-probe`: exit `0`, JSON `"ok": true`, deterministic `lockstep_hash` across repeated runs with identical seed/ticks.

## 2. Godot Vertical Slice Gates (`G1-G36`)

Orchestrator: `adapters/godot/vertical_slice/tests/verify_vertical_slice.gd`

```bash
# Headless (fast CPU/logic/contract check, all gates G1-G36)
env GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# Headless targeted gate filter (comma-separated tags supported)
env GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29

# Live Vulkan (GPU/shader/VRAM/DC/pixel parity verification)
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29
```

Registered `--gate=` tags in `verify_vertical_slice.gd`:

| Gate Module | Accepted `--gate=` Tags |
| :--- | :--- |
| `gates_core_g1_g8.gd` | `CORE`, `G1`, `G2`, `G3`, `G4`, `G5`, `G6`, `G7`, `G8` |
| `gates_env_g9_g14.gd` | `ENV`, `G9`, `G10`, `G11`, `G12`, `G13`, `G14` |
| `gates_rts_g15_g18.gd` | `RTS`, `G15`, `G16`, `G17`, `G18` |
| `gates_v15_g19_g20.gd` | `V15`, `G19`, `G20` |
| `verify_g21_rts.gd` | `G21` |
| `verify_g22_v153.gd` | `G22` |
| `verify_g23_factions.gd` | `G23`, `G23-FACTIONS` |
| `verify_g23_path_a.gd` | `G23`, `G23-PATH-A` |
| `verify_g24_path_a_plus.gd` | `G24`, `G24-PATH-A-PLUS` |
| `verify_g25_v156.gd` | `G25`, `G25-V156`, `G25-V160` |
| `verify_g26_v157.gd` | `G26`, `G26-V157`, `G26-ATMOSPHERE` |
| `verify_g27_v158.gd` | `G27`, `G27-V158`, `G27-TERRAIN2D` |
| `verify_g28_v159.gd` | `G28`, `G28-V159` |
| `verify_g29_v160.gd` | `G29`, `G29-V160`, `G29-UNIFIED-2D` |
| `verify_g30_v164.gd` | `G30`, `G30-V164`, `G30-WATER` (6-layer water, 4-point buoyancy stability/180° flip, zero-land-leak `mirror_z` reflections, deterministic curved turning wakes & lazy `8 KB` VRAM guard) |
| `verify_g31_v165.gd` | `G31`, `G31-V165`, `G31-FOLIAGE` (unified air field, ground-effect & hub singularity guards, blast causality, `FlexiblePropBody2D`, `RotorcraftBody2D` + `audit_kinematics`, `vst2d/1` `"foliage"` & `0 B` VRAM guard, interactive grass/tread/non-grass negative controls, flexible `MultiMesh` swarms & `_fx_rid` dust/shockwave rings) |
| `verify_g32_v166.gd` | `G32`, `G32-V166`, `G32-MOTION` (`G32-CPU`: `SecondOrderScalar/Vec2`, `ChassisBody2D` `+X`/semigroup/Lyapunov sleep/`360°` orbit invariance/5-channel Pose Stack, `TurretController2D` `±180°` unwrapped, `DistanceGait2D` + `ProceduralWalker2D`, `ChainBody2D`/`BallisticHopBody2D`/`OrganicWave2D`/`OrbitPath2D`/`HoverFloat2D`/`FixedWingBody2D`/`RotorBlurState`/`SignalBeacon2D`/`Actuator2D`/collapse, `flutter = 0.0` brush parting, follow-through, `pixel_snap_motion`, `@socket` sync, static `"piston"`/`"scan_pause"`, `_compute_pose_sig` dirty checks, `template_2d` `[B]`; `G32-VK`: 80% gyro turret zero-gap ring, `360°` orbit invariance, `"piston"` Z-stroke & zero neighbor wobble, standalone & batched `altitude_vox` shadow separation, `Actuator2D`/collapse/brush-parting/`vram=249418`/FX `rotor_blur`/`signal_arc`/`contrail`) |
| `verify_g33_v167.gd` | `G33`, `G33-V167`, `G33-VFX` (`G33-CPU-V167`: `SpriteStackVfx2D` 6 presets/`16-bit _mul32` golden vectors/`144`-stop Oklab lock/`degraded`/5-stage envelope/NaN safety, `hit_flash` + `hitstop` + `step_fx_and_hit_state()` + `_compute_pose_sig()` `0.004 -> 0.0`, `decal_scorch` dry vs flooded negative control, integer `pixel_scale` `Game2DCameraRig` kick, `template_2d` `vsplaytest/1` JSON-primitive/`missing_path`/4-verdict precedence `fail > needs_review > pass` + `[K] VFX`; `G33-VK-V167`: `_fx_under_rid` `draw_index=100` vs `_fx_rid` + FoW suppression, dual-shader `fast`/`legacy` 2-frame `hit_flash` with `0 px` shadow/other-unit bleed & post-decay clear, `artillery_explosion` scorch/light/blast/`vram=249418`/`dc=1`/`Leaked RIDs=0`/`orphans_delta=0`, Frame-1 `Camera2D.offset` zero clear-color edge clip) |
| `verify_g34_v168.gd` | `G34`, `G34-V168`, `G34-PIXELFX` (`G34-CPU-V168`: `25` `VFX_RAMPS` + integer half-up `fit_ramp()`/`extends` true-hue override, `6` core + `18` extended = `24` zero-collapse palette-locked presets, `BAYER4` + `6` ease curves + canonical `flip -> rotate -> yaw`/signed `arc`, anti-blink `loop: true` + pure-float64 `loop_noise` + `stop()` fade-out while animating, `act` superseding `game_feel`/hard-reject with `loop: true`/stable-sort/FoW guard, `stop_vfx_tree()` & `apply_test_state()` `"stop_vfx"`; `G34-VK-V168`: dual lazy behind-ink glow RIDs `_fx_glow_rid` `draw_index=-10` & `_fx_under_glow_rid` `draw_index=90` with instance `_fx_glow_mat`, zero `#0b0f14` ink washout/ground-glow bleed, pre-dither exterior `Bayer 4×4` + `MAX_BAYER_RECTS_PER_UNIT = 2048`, zero-lag `act_hit` hitstop freeze, `NEAREST` `CanvasTexture` `SpriteFrames`, `vram=249418`/`dc=1`/`Leaked RIDs=0`/`orphans_delta=0`) |
| `verify_g35_v169.gd` | `G35`, `G35-V169`, `G35-SCENE-CRITIC` (`640×360` `2×2` proof board, `scene_contrast_de>=0.12`, dusk `>=0.04`, `vfx_diff_px>40`, `vsplaytest/1`, `vram=249418`, `dc=1`, `Leaked RIDs=0`, `orphans_delta=0`) |
| `verify_g36_v170.gd` | `G36`, `G36-V170`, `G36-TACTILE` (`pixel_presenter_2d.gdshader` 4 modes + `< 1e-4 px` inverse across 5 viewports, `u_searchlights[4]` + `query_searchlight_reveal()`, FoW-safe `WAVE_SONIC`/`WAVE_LASER`, chroma-preserving `vpl_light_steps`, `clip_z_offset` + `SubterraneanBurrow2D`/`JumpjetBody2D`/`LocomotionOverrideStack2D`, `RtsSyncForensics.gd` hex-safe 7-part partition & `conformance_v170.json` liveness, `vram=249418`, `dc=1`, `Leaked RIDs=0`, `orphans_delta=0`) |

Pass expectations: `0` failures, `Leaked RIDs: 0`, `orphans_delta=0`, `CombatDC <= 18`, `9/9 DC <= 4`, `lockstep_hash = 3592460399058673855` (for RTS baseline), and `vram=249418 <= 262144` / `dc=1` on `G29` `129x129` terrain.

Note: Live Vulkan `G27`/`G29` may rewrite showcase PNGs under `docs/media/`; restore unmodified baselines with `git checkout -- docs/media/` if not intentionally updating showcases.

## 3. Windowed SSIM Visual Golden Gate

Script: `scripts/verify_visual_golden.py` (pure Python + NumPy + Pillow, default `--min-ssim 0.992`).

```bash
# Compare freshly rendered PNGs in <artifact_dir> against tests/golden/
python3 scripts/verify_visual_golden.py --check --artifact-dir <artifact_dir> --min-ssim 0.992

# Compare two specific PNG files directly
python3 scripts/verify_visual_golden.py --pair <img_a.png> <img_b.png> --min-ssim 0.992

# Intentionally update tests/golden/ from approved renders
python3 scripts/verify_visual_golden.py --record --artifact-dir <artifact_dir>
```

## 4. Clean-Room `install-sdk` Verification

Use an isolated empty target directory `<clean_game_dir>` outside the Studio repo to confirm exported projects carry no hidden repo assumptions:

```bash
# Path B 3D + RTS starter template
python3 cli.py install-sdk --out <clean_game_dir>/addons/voxel_path_b --clean --with-template

# 2D-native starter template (installs sibling addons/sprite_stack_2d/ + template_2d/)
python3 cli.py install-sdk --out <clean_game_dir>/addons/voxel_path_b --clean --with-2d-template
```

Confirm:
- Path B files live in `addons/voxel_path_b/` (including `LLM_CONTRACT.md`, `AI_MODEL_BUILDER_CONTRACT.md`, `STUDIO_CLI.json`).
- Path A / Track B 2D files live strictly in sibling `addons/sprite_stack_2d/` (never inside `addons/voxel_path_b/`).
- `--with-template` and `--with-2d-template` clean only their own template folders without clobbering the other.

## 5. Repo Unit, JS & Frozen Boundary Checks

```bash
# Frozen boundary check (must produce empty output)
git diff v1.5.9 -- engine/vsvox.py requirements.txt adapters/godot/voxel_path_b/ adapters/godot/rts_template/

# Python test suite (watch for ResourceWarning)
python3 -W default -m unittest discover -s tests -p "test_*.py"

# Node.js runtime math tests & JS syntax check (22 files)
node --test tests/test_runtime_gl_math.mjs
for f in frontend/*.js frontend/modules/*.js runtime/*.js; do node --check "$f" || exit 1; done
```

## 6. `v1.6.2` Negative-Control Gates (`G1–G5`), Blender Bridge & Claude Code Marketplace

Dedicated `v1.6.2` regression suites (keep distinct from Godot vertical-slice `G1–G36` tags above):

```bash
python3 -W error::ResourceWarning -m unittest tests/test_v162_gates_and_diff.py tests/test_v162_blender_bridge.py tests/test_v161_skills_and_npm.py -v
node --test tests/test_v162_webgl_deform.mjs tests/test_voxelstack_skills_cli.mjs
```

| Gate | Suite | Contract & Negative Control |
| :--- | :--- | :--- |
| `G1` | `tests/test_v162_gates_and_diff.py` | `audit_stack_angles(..., low_angle_deg=14.0)` flags `14°` gaps (`gap > 0.15` at `sub_draws=1`) and closes them (`<= 0.02`) at `recommended_sub_draws` |
| `G2` | `tests/test_v162_gates_and_diff.py` | Integer-snapped projection eliminates sub-half-pixel crawl (`< 0.5 px`) vs unsnapped negative control |
| `G3` | `tests/test_v162_gates_and_diff.py`, `tests/test_v162_webgl_deform.mjs` | Analytical `deform_point_3d` / `undeform_point_3d` round-trip error `< 1e-5` (including `squash_z = 2.0`, `0.25`, root anchor) + `SpringVec3` `240 Hz` sub-step stability + `curved_soft_ink` `0 px` delta on hard-edged cubes |
| `G4` | `tests/test_v162_webgl_deform.mjs` | `D24 Depth-Bucket` (`depthBuckets: true`, `stableSlot`, deterministic `entityId`) yields `0 px` diff in `oColor`/`oEntityId` on reversed coplanar draw order vs negative control (`depthBuckets: false`) |
| `G5` + `AO` | `tests/test_v162_gates_and_diff.py` | `compute_multi_cue_visual_diff()` (`--ref` on `look-round`/`author-check` with `<= 40`-line stdout) catches aspect stretch, vertical flip, thin-sprite fallback (`3 px -> 1 px`), and HSV badge shift; `compute_voxel_ao(..., tangent_plane_guard=True)` kills convex-sphere & `2:1` ramp self-occlusion |
| Blender Bridge | `tests/test_v162_blender_bridge.py` | `adapters/blender/export_vsvox_from_blender.py` (`voxelize_mesh_to_grid` + smallest-island color priority + `export_vsvox_to_path_a`) passes without `bpy` installed |

Claude Code Marketplace install & manifest check:

```text
/plugin marketplace add NaJiKuN/sprite-stack-studio
/plugin install voxelstack-skills
```

Verify `.claude-plugin/plugin.json` declares `"skills": "./skills/"`, `.claude-plugin/marketplace.json` points `"source": "./"` without duplicating `"skills"`, and both match `VERSION`. `npm pack --dry-run --json` remains exactly `21` files (no `.claude-plugin/` leak).

## 7. `v1.7.0` Conformance Manifest & Mutation-Proven Gate Audit

- **Manifest:** `adapters/godot/vertical_slice/conformance_v170.json` (`"schema": "vsconformance/1"`, `"version": "1.7.0"`, `"license": "MIT"`) defines shared thresholds for `static_frame_liveness` (`min_changed_pixel_ratio: 0.002`, `min_luma_delta_u8: 4`), `subpixel_2x` (`max_off_palette_pixels: 0`, `max_pinholes: 0`, `min_iou_vs_gt_2x: 0.995`, `max_turret_orbit_px: 0.01`), `presenter` (`max_coord_inverse_err_px: 1e-4`), and `mutation_kill_rate_min: 1.0` (`required_mutations: 10`).
- **Audit CLI (Studio Repo Only):** `python3 scripts/mutation_gate_audit.py --json` runs unmutated positive controls and `M01..M10` mutations inside a temporary directory (`0 B` repo writes) across Python, Node ESM, and headless Godot.
