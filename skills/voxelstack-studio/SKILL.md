---
name: voxelstack-studio
description: >-
  Quick-start onboarding and architecture router for VoxelStack Studio (.vsvox,
  vscsg/2, vsply/1, vst2d/1, vsmap/1, vsroster/1, cli.py). Use when choosing
  between 2D (SpriteStack2D / VoxelTerrainCanvas2D) and 3D (Path B /
  VoxelViewportRig), running cross-track tasks spanning multiple pipelines, or
  discovering cli.py subcommands and doc-route topics. Do NOT use for
  single-domain tasks covered by a specialized voxelstack-* skill, or for generic
  Godot/pixel-art/web projects without VoxelStack Studio.
---

# VoxelStack Studio — Onboarding & Track Router

Use this skill only as the entry point for cross-track work, architecture selection, or CLI/doc discovery. For single-domain tasks, switch straight to the matching specialized skill below.

## 1. Track Decision Tree (Route to Specialized Skills)

```text
What are you building in VoxelStack Studio?
 |
 +-- Creating, converting, auditing, or round-tripping an asset
 |   (.vsvox, vscsg/2, vsply/1, .aseprite, slices, Path A export, single-HTML)?
 |     --> voxelstack-sprite-stacking
 |
 +-- Building a Godot 2D-native game, SpriteStack2D / SpriteStackBatch2D,
 |   VoxelTerrainCanvas2D, vst2d/1 scene bundle, tileset, or template_2d?
 |     --> voxelstack-2d-engine
 |
 +-- Building a Godot 3D Path B game, VoxelViewportRig, VoxelWorldBatch3D,
 |   VoxelVfxDirector, HeightMapTerrain, RTS Lockstep, or factions_v1.json?
 |     --> voxelstack-godot-path-b
 |
 +-- Generating vsmap/1 maps, vsroster/1 rosters, calling /api/v2/* REST routes,
 |   editing in track_b_editor_gl.js (WebGL2), or exporting single-HTML/Aseprite?
 |     --> voxelstack-maps-rosters-web
```

- **Quick 2D vs 3D choice:** Pick **2D** (`voxelstack-2d-engine`) for low-overhead 1-DC `VoxelTerrainCanvas2D` terrain + `SpriteStack2D` units (`vst2d/1`, crisp pixel look). Pick **3D Path B** (`voxelstack-godot-path-b`) for full 3D raymarched `VoxelViewportRig` camera, destructible volumes, `VoxelVfxDirector` GPU VFX, and `int64 Q10` RTS lockstep.

## 2. Targeted Doc Router (`cli.py doc-route`)

Fetch only the contract slice you need instead of loading whole docs:

```bash
python3 cli.py doc-route --list
python3 cli.py doc-route <topic> [--schema-json]
```

| Topic | Purpose / Alias Target |
| :--- | :--- |
| `ply` | Declarative slice DSL `vsply/1` (`ascii_grid`, `loft`, `cut`, `engrave`, `solid_interior`) |
| `csg` | CSG `vscsg/1-2` primitives, `material_id` LUT, `BODY_PLANS` |
| `aseprite` | Aseprite `clips[]`, slices import/export & hot-watch |
| `map` | Deterministic `vsmap/1` Q22.10 maps & Q10-FIM validation |
| `roster` | Asset role validation & `vsroster/1` Dual-Atlas SB budget |
| `vfx` | `VoxelVfxDirector` 5-axis GPU particle recipes |
| `spritesheet` | Path A `SpriteStack2D`/`Batch2D` & 2D spritesheet `.tres` export |
| `tileset` | Voxel-baked 2D tilesets (`wang16`/`blob47`), `TileMapLayer` & `VoxelTerrainCanvas2D` |
| `terrain2d` | Alias for `tileset` (`VoxelTerrainCanvas2D`, `vst2d/1`, height pyramid, WebGL2 editor) |
| `tilemap` | Alias for `tileset` (`export-tileset` & `export-map-2d`) |
| `skill` | Official 2D Sprite-Stacking Craft `SKILL.md` + 5-skill suite footer |
| `stacking` | Alias for `skill` |
| `skills` | Alias for `skill` (5-skill Agent Skills Suite & `npx` installer commands) |

REST equivalent: `GET /api/v2/doc-route/<topic>` (returns JSON with `ok`, `topic`, `schema` — `null` unless `?schema_json=true` — and `text`).

## 3. Execution Context: Studio Repo vs Exported Godot Project

| Item | Studio Repo | Exported Godot Project (`install-sdk`) |
| :--- | :--- | :--- |
| Path B 3D SDK | `adapters/godot/voxel_path_b/` | `addons/voxel_path_b/` |
| Path B Contract | `adapters/godot/voxel_path_b/LLM_CONTRACT.md` | `addons/voxel_path_b/LLM_CONTRACT.md` |
| 2D Engine Scripts | `adapters/godot/` (`SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `SpriteStackAngleCache2D.gd`, `VoxelTerrainCanvas2D.gd`, `*.gdshader`) | `addons/sprite_stack_2d/` |
| 2D Starter Template | `adapters/godot/template_2d/` | `template_2d/` |
| RTS Starter Template | `adapters/godot/rts_template/` | `rts_template/` |
| CLI Entrypoint | `python3 cli.py <subcommand>` | Not bundled — invoke repo path in `STUDIO_CLI.json` |

## 4. Frozen Invariants & Budgets

| Boundary | Rule |
| :--- | :--- |
| `engine/vsvox.py` | Frozen binary format (`0 B` diff vs `v1.5.9`) |
| `requirements.txt` | Frozen (`6` Python packages only) |
| `adapters/godot/voxel_path_b/` | Frozen SDK (`LLM_CONTRACT.md` `<= 145` lines, `0` `res://` literals in `*.gd`) |
| `adapters/godot/rts_template/` | Frozen lockstep baseline (`hash = 3592460399058673855`) |
| `cli.py` | Exactly `22` dispatched subcommands (do not invent flags or subcommands) |
| `frontend/` & `runtime/` | `22` JS files, Service Worker cache `voxelstack-shell-v279` |
| `skills/*/SKILL.md` | Each file strictly `<= 140` lines; links stay inside its own skill directory |

## 5. Self-Verification Protocol

1. **Before editing:** Route docs via `python3 cli.py doc-route <topic>` and inspect exact source contracts.
2. **Asset / map / RTS changes:** Run `author-check`, `validate-asset`, `validate-map`, or `sim-probe` as appropriate.
3. **Runtime / rendering changes:** Run the relevant Godot gates (`verify_vertical_slice.gd -- --gate=<TAG>`) and Python/Node test suites.
4. **Check frozen boundaries:** Confirm `git diff v1.5.9 -- engine/vsvox.py requirements.txt adapters/godot/voxel_path_b/ adapters/godot/rts_template/` is empty.

## 6. Reference Manuals

- Full table of all 22 CLI subcommands and verified flags: [cli_command_map.md](./references/cli_command_map.md)
- Automated verification gates (`author-check`, `validate-*`, `sim-probe`, `G1-G29`, `G1–G5` negative controls, visual golden, clean-room `install-sdk`): [verification_gates.md](./references/verification_gates.md)
- Claude Code Marketplace (`.claude-plugin/`): `/plugin marketplace add NaJiKuN/sprite-stack-studio` then `/plugin install voxelstack-skills` (no duplicate `"skills"` key in `marketplace.json`).
