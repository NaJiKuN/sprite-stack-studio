# VoxelStack Studio — Verification Gates Reference (`G1-G36` & Singularity Gate)

Return to [SKILL.md](../SKILL.md). See also [cli_command_map.md](./cli_command_map.md).

Run the narrowest gate matching your change, then widen before closing a milestone.

## 1. CLI Asset, Map, Roster & Simulation Gates

```bash
# 1) Closed LLM asset/VFX check (builds .vsvox, runs vsvox_ndotl look-round + validate-asset)
python3 cli.py author-check <spec_or_vsvox> --role infantry|vehicle|aircraft|building|any --biome temperate

# 2) Binary .vsvox GPU budget, 32px slab, floating voxel & socket check
python3 cli.py validate-asset <asset.vsvox> --role any --json

# 3) vsmap/1 RFC-1950 bounds, Q10-FIM reachability & symmetry check
python3 cli.py validate-map <map.vsmap.json> --json

# 4) Deterministic headless Godot RTS skirmish probe (+ optional vssyncforensics/1 trace)
python3 cli.py sim-probe --factions vanguard,synapse --ticks 600 --seed 1337 --json
```

Pass expectations:
- `author-check`: JSON `"ok": true`, `"baked_warn": false`, no blocking `diag_codes`.
- `validate-asset` / `validate-map`: exit `0`, JSON `"ok": true`.
- `sim-probe`: exit `0`, JSON `"ok": true`, deterministic `lockstep_hash` across repeated runs.

## 2. Godot Vertical Slice Gates (`G1-G36`)

Orchestrator: `adapters/godot/vertical_slice/tests/verify_vertical_slice.gd`

```bash
# Headless (fast CPU/logic/contract check, all gates G1-G36)
env GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd

# Headless targeted gate filter (comma-separated tags supported)
env GODOT_SILENCE_ROOT_WARNING=1 godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G36

# Live Vulkan (GPU/shader/VRAM/DC/pixel parity verification)
xvfb-run -a -s "-screen 0 1280x720x24" env GODOT_SILENCE_ROOT_WARNING=1 godot --rendering-driver vulkan --audio-driver Dummy --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G29,G30,G31,G32,G33,G34,G35,G36
```

| Gate Module | Accepted `--gate=` Tags & Scope |
| :--- | :--- |
| `gates_core_g1_g8.gd` | `CORE`, `G1..G8` (`.vsvox`, `10/10` RD GLSL 450, LRU Atlas, `OPRT-8`, `CNS-384`, picking) |
| `gates_env_g9_g14.gd` | `ENV`, `G9..G14` (Water, Grass, Particles, Destruction BFS, `VoxelVfxDirector`, `VoxelFogOfWar`) |
| `gates_rts_g15_g18.gd` | `RTS`, `G15..G18` (`RtsFlowField`, `RtsUnitSim`, `G18-LLM` `LLM_CONTRACT.md <= 145` L) |
| `gates_v15_g19_g20.gd` | `V15`, `G19..G20` (`ChassisSpringODE`, `9/9` Strategic Zoom `<= 4` DCs) |
| `verify_g21_rts.gd` | `G21` (Pure-`int64` Lockstep `20/60/144 Hz`, `.vsrj` replay, `VSRS v2` snapshot) |
| `verify_g22_v153.gd` | `G22` (`vsmap/1` Q22.10, `Q10-FIM` `D4 = 0`, `vsroster/1` Dual-Atlas SB) |
| `verify_g23_factions.gd` / `verify_g23_path_a.gd` | `G23`, `G23-FACTIONS`, `G23-PATH-A` (`30` faction assets, `Shadow SB <= 13/16`, Path A) |
| `verify_g24_path_a_plus.gd` | `G24`, `G24-PATH-A-PLUS` (`SingleQuadFast`, `AngleCache`, `Scale2x`, sockets) |
| `verify_g25_v156.gd` | `G25`, `G25-V156` (`3`-faction live RTS showcase, `CombatDC <= 18`) |
| `verify_g26_v157.gd` | `G26`, `G26-V157`, `G26-ATMOSPHERE` (5-biome pixel weather, soil dust, `2D-DDA` lights) |
| `verify_g27_v158.gd` | `G27`, `G27-V158`, `G27-TERRAIN2D` (`Track A` tilesets + `Track B` `VoxelTerrainCanvas2D`) |
| `verify_g28_v159.gd` | `G28`, `G28-V159` (`Lockstep Hash = 3592460399058673855`, `PB-MATH-04..06`) |
| `verify_g29_v160.gd` | `G29`, `G29-V160`, `G29-UNIFIED-2D` (`1 DC`, `vram=249418 <= 262144`, `u_point_lights[16]`, X-Ray, FoW, P1 pyramid) |
| `verify_g30_v164.gd` | `G30`, `G30-V164`, `G30-WATER` (6-layer water, 4-pt buoyancy, wet-clipped `mirror_z`, lazy `8 KB` wakes) |
| `verify_g31_v165.gd` | `G31`, `G31-V165`, `G31-FOLIAGE` (Unified air field, ground-effect, `FlexiblePropBody2D`, `RotorcraftBody2D`, `0 B` VRAM) |
| `verify_g32_v166.gd` | `G32`, `G32-V166`, `G32-MOTION` (`SpriteStackMotion2D` 15+ classes, Pose Stack `360°`, 80% gyro, `DistanceGait2D`, `altitude_vox`) |
| `verify_g33_v167.gd` | `G33`, `G33-V167`, `G33-VFX` (`vsvfx/1` bit-exact `_mul32`, `_fx_under_rid`, dual-shader hit-flash, `stamp_scorch_mark`, `vsplaytest/1`) |
| `verify_g34_v168.gd` | `G34`, `G34-V168`, `G34-PIXELFX` (`25` `VFX_RAMPS`, `24` presets, behind-ink glow RIDs, pre-dither `Bayer 4×4`, `loop`/`act`) |
| `verify_g35_v169.gd` | `G35`, `G35-V169`, `G35-SCENE-CRITIC` (`640×360` `2×2` proof board, `scene_contrast_de >= 0.12`, dusk `>= 0.04`) |
| `verify_g36_v170.gd` | `G36`, `G36-V170`, `G36-TACTILE` (`PixelPresenter2D`, `u_searchlights[4]`, `WAVE_SONIC`/`LASER`, `vpl_light_steps`, `Burrow`/`Jumpjet`/`OverrideStack`, `RtsSyncForensics`) |

Pass bars: `0` failures, `Leaked RIDs: 0`, `orphans_delta=0`, `CombatDC <= 18`, `9/9 DC <= 4`, `lockstep_hash = 3592460399058673855`, `vram=249418 <= 262144`, `dc=1`. Restore any Vulkan-rewritten baselines via `git checkout -- docs/media/`.

## 3. Windowed SSIM Visual Golden & Clean-Room SDK Gates

```bash
# SSIM >= 0.992 check against tests/golden/
python3 scripts/verify_visual_golden.py --check --artifact-dir <artifact_dir> --min-ssim 0.992

# Clean-room Path B + RTS or Unified 2D SDK export into an isolated directory
python3 cli.py install-sdk --out <clean_game_dir>/addons/voxel_path_b --clean --with-template
python3 cli.py install-sdk --out <clean_game_dir>/addons/voxel_path_b --clean --with-2d-template
```

Confirm Path B files stay in `addons/voxel_path_b/` (`LLM_CONTRACT.md`, `STUDIO_CLI.json`), 2D files stay strictly in sibling `addons/sprite_stack_2d/`, and `--with-template` / `--with-2d-template` never clobber each other.

## 4. Repo Unit, JS, Singularity & Mutation Gates

```bash
# Frozen core diff (must be empty)
git diff v1.5.9 -- engine/vsvox.py requirements.txt adapters/godot/voxel_path_b/ adapters/godot/rts_template/

# Full Python suite (0 failures, 0 ResourceWarning) incl. Zero-Omission AI Singularity Gate
python3 -W error::ResourceWarning -m unittest discover -s tests -p "test_*.py"

# All Node.js tests + syntax check across all 22 JS files + CLI bin
node --test tests/*.mjs
for f in frontend/*.js frontend/modules/*.js runtime/*.js bin/*.mjs; do node --check "$f" || exit 1; done

# Mutation-proven gate audit (M01..M10 against conformance_v170.json, 0 B repo writes)
python3 scripts/mutation_gate_audit.py --json
```

## 5. Key Regression Suites Summary

| Suite / Gate | Enforced Contract |
| :--- | :--- |
| `tests/test_v162_gates_and_diff.py` & `test_v162_webgl_deform.mjs` | `G1` low-angle gap, `G2` integer snap `< 0.5 px`, `G3` inverse deform `< 1e-5` & `curved_soft_ink`, `G4` `D24 Depth-Bucket` `0 px` order diff, `G5` multi-cue diff + `tangent_plane_guard` AO |
| `tests/test_v162_blender_bridge.py` | Pure Python/NumPy Blender bridge (`voxelize_mesh_to_grid` + smallest-island color priority + Path A export) without `bpy` |
| `tests/test_v161_skills_and_npm.py` & `test_voxelstack_skills_cli.mjs` | Dynamic Anti-Drift for `7` skills, AST `22` CLI subcommands, `20` `/api/v2/*` routes, GDScript symbols, `.claude-plugin/`, `npm pack --dry-run --json` (`0` leaks), `mcp-config` & `capabilities` CLI |
| `tests/test_v171_ai_singularity.py` | Zero-Omission Reflection (`cli`, `rest`, `vfx`, `csg`, `ply`, `materials`, `biomes`, `diagnostics`, `motion`, `tactical_2d`, `presenter`, `G1-G36`), MCP `12` tools `<= 14 KiB`, `13` static Resources + `4` templates, `7` Prompts, and cold-start E2E MCP mastery |
| `adapters/godot/vertical_slice/conformance_v170.json` | Shared thresholds: `static_frame_liveness`, `subpixel_2x` (`IoU >= 0.995`, `0` off-palette), `presenter` (`< 1e-4 px` inverse), `mutation_kill_rate_min: 1.0` (`10` mutations) |
