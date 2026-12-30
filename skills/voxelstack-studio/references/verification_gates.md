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

## 2. Godot Vertical Slice Gates (`G1-G29`)

Orchestrator: `adapters/godot/vertical_slice/tests/verify_vertical_slice.gd`

```bash
# Headless (fast CPU/logic/contract check, all gates G1-G29)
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
