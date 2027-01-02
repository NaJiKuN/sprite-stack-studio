---
name: voxelstack-studio
description: >-
  Quick-start onboarding and architecture router for VoxelStack Studio (.vsvox,
  vscsg/2, vsply/1, vsvfx/1, vst2d/1, vsmap/1, vsroster/1, cli.py, MCP). Use
  when choosing between 2D (SpriteStack2D / VoxelTerrainCanvas2D) and 3D (Path B
  / VoxelViewportRig), running cross-track tasks spanning multiple pipelines, or
  discovering cli.py subcommands, capabilities, and doc-route topics. Do NOT use
  for single-domain tasks covered by a specialized voxelstack-* skill, or for
  generic Godot/pixel-art/web projects without VoxelStack Studio.
---

# VoxelStack Studio — Onboarding & Track Router

Use this skill as the entry point for cross-track work, architecture selection, or CLI/MCP/doc discovery. For single-domain tasks, switch directly to the matching specialized skill below.

## 1. Track Decision Tree (7 Orthogonal Skills)

```text
What are you building in VoxelStack Studio?
 |
 +-- Creating, converting, auditing, or exporting an asset (.vsvox, vscsg/2,
 |   vsply/1, .aseprite, Path A, 2x HD spritesheet, single-HTML)?
 |     --> voxelstack-sprite-stacking
 |
 +-- Building a Godot 2D-native game (SpriteStack2D, SpriteStackBatch2D,
 |   VoxelTerrainCanvas2D, PixelPresenter2D, vst2d/1, tileset, template_2d)?
 |     --> voxelstack-2d-engine
 |
 +-- Authoring 2D PixelFX (vsvfx/1), SpriteStackMotion2D physics (18 classes),
 |   or composing Water / Foliage / Searchlights / VPL / Waves?
 |     --> voxelstack-vfx-motion-tactical
 |
 +-- Building a Godot 3D Path B game (VoxelViewportRig, VoxelWorldBatch3D,
 |   HeightMapTerrain, VoxelVfxDirector, pure-int64 RTS Lockstep, forensics)?
 |     --> voxelstack-godot-path-b
 |
 +-- Generating vsmap/1 maps, vsroster/1 rosters, calling /api/v2/* routes,
 |   or working with track_b_editor_gl.js / Web Studio / window.VoxelViewer?
 |     --> voxelstack-maps-rosters-web
 |
 +-- Running headless AI Craft loops via MCP (12 tools, Resources, Prompts),
 |   live studio_introspect, aesthetic QA, auto-repair, or scene critic?
 |     --> voxelstack-ai-craft-mcp
```

- **2D vs 3D choice:** Pick **Unified 2D** (`voxelstack-2d-engine` + `voxelstack-vfx-motion-tactical`) for `1-DC` `VoxelTerrainCanvas2D` terrain (`249,418 B <= 256 KB` VRAM), `SpriteStack2D` units, `PixelPresenter2D` (`4K` crisp modes), and zero-VRAM tactical layers. Pick **Path B 3D** (`voxelstack-godot-path-b`) for full `6-DOF` raymarched `VoxelViewportRig`, voxel destruction, `VoxelVfxDirector`, and pure-`int64 Q10` RTS lockstep.

## 2. Live Introspection & Targeted Doc Router (`21` Topics)

Fetch only the contract slice you need instead of loading whole docs:

```bash
python3 cli.py doc-route --list
python3 cli.py doc-route <topic> [--schema-json]
```

| Group | Topics (`GET /api/v2/doc-route/{topic}?schema_json=true`) |
| :--- | :--- |
| **Asset & Slice DSLs** | `csg` (`13` ops + `5` `BODY_PLANS`), `ply` (`7` ops), `aseprite`, `spritesheet` |
| **2D Engine & Visuals** | `tileset`, `terrain2d`, `tilemap`, `tactical2d`, `presenter` (`2x HD` + `PixelPresenter2D` + `viewMode`) |
| **VFX & Motion** | `vfx` (3D + 2D), `pixelfx` (`vsvfx/1`, `24` presets, `25` ramps), `motion` (`18` classes) |
| **RTS World & Forensics** | `map` (`vsmap/1`), `roster` (`vsroster/1`), `forensics` (`vssyncforensics/1`) |
| **AI Craft, MCP & Skills** | `aesthetic` (`22` repair codes), `mcp` (`12` tools + Resources + Prompts), `capabilities`, `skill`, `stacking`, `skills` |

- **Live Capability Registry (`engine/capabilities.py`):** Query via MCP `studio_introspect(domain, detail="index"|"contract"|"full")` or `npx voxelstack-skills capabilities --json`.

## 3. Execution Context: Studio Repo vs Exported Godot Project

| Item | Studio Repo | Exported Godot Project (`install-sdk`) |
| :--- | :--- | :--- |
| Path B 3D SDK | `adapters/godot/voxel_path_b/` | `addons/voxel_path_b/` |
| Path B Contract | `adapters/godot/voxel_path_b/LLM_CONTRACT.md` | `addons/voxel_path_b/LLM_CONTRACT.md` |
| 2D Engine Scripts | `adapters/godot/` (`SpriteStack*.gd`, `VoxelTerrainCanvas2D.gd`, `*.gdshader`) | `addons/sprite_stack_2d/` |
| 2D / RTS Templates | `adapters/godot/template_2d/` · `adapters/godot/rts_template/` | `template_2d/` · `rts_template/` |
| CLI, MCP & Critic | `cli.py`, `scripts/voxelstack_mcp.py`, `scripts/headless_scene_critic.py` | Studio Repo Only — resolve path from `STUDIO_CLI.json` |

## 4. Frozen Core Invariants & Protected Budgets

| Boundary | Hard Rule |
| :--- | :--- |
| `engine/vsvox.py` | Frozen binary format (`0 B` diff vs `v1.5.9`) |
| `requirements.txt` | Frozen (`6` Python packages only; MCP is pure stdlib) |
| `adapters/godot/voxel_path_b/` | Frozen SDK (`LLM_CONTRACT.md == 143` lines, `0` `res://` in `*.gd`) |
| `adapters/godot/rts_template/` | Frozen lockstep baseline (`Lockstep Hash = 3592460399058673855`) |
| `verify_g29_v160.gd..g36_v170.gd` | Frozen Godot regression gates (`G1-G36` green) |
| `cli.py` & REST API | Exact **`22`** dispatched subcommands · exact **`20`** `/api/v2/*` routes |
| `frontend/` & `runtime/` | Exact **`22`** JS files · `sw.js` cache **`voxelstack-shell-v287`** (`32` `SHELL_URLS`) |
| `skills/*/SKILL.md` | Every `SKILL.md <= 140` lines · every reference `<= 220` lines · intra-skill links only |

## 5. Self-Verification Protocol

1. **Discover first:** Call `studio_introspect(domain="all", detail="index")` or `python3 cli.py doc-route <topic>` before editing.
2. **Domain QA:** Run `author-check`, `validate-asset`, `validate-map`, `build-roster`, or `sim-probe` (with `--forensics-out` for lockstep audits).
3. **Engine gates:** Run targeted Godot gates (`verify_vertical_slice.gd -- --gate=<TAG>`) plus Python/Node suites.
4. **Frozen check:** Confirm `git diff v1.5.9 -- engine/vsvox.py requirements.txt adapters/godot/voxel_path_b/ adapters/godot/rts_template/` is empty.

## 6. Reference Manuals

- Complete 22-subcommand CLI & companion script map: [cli_command_map.md](./references/cli_command_map.md)
- Verification gates (`G1-G36`, `mutation_gate_audit.py`, `test_v171_ai_singularity.py`, SSIM golden, clean-room `install-sdk`): [verification_gates.md](./references/verification_gates.md)
- Client setup (`npx` & Claude Code Marketplace): `npx voxelstack-skills install --agent antigravity` · `npx voxelstack-skills mcp-config --client antigravity --repo <studio_dir>` · `/plugin marketplace add NaJiKuN/sprite-stack-studio`.
