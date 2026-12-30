---
name: voxelstack-godot-path-b
description: >-
  Integrate, debug, and verify VoxelStack Studio Path B 3D rendering and the pure-int64 Lockstep RTS stack in Godot 4.3+ (`VoxelViewportRig`, `VoxelWorldBatch3D`, `HeightMapTerrain`, `VoxelVfxDirector`, `VoxelEnvironmentModule`, `ChassisSpringODE`, `VoxelFogOfWar`, `RtsUnitSim`, `RtsFlowField`, `factions_v1.json`, `.vsrj`, `VSRS v2`, `sim-probe`, `OPRT-8`). Do NOT use for generic Godot 3D projects that do not use VoxelStack Studio Path B addons or rts_template.
---

# VoxelStack Godot Path B & Lockstep RTS

Use this skill for Godot 4.3+ scenes backed by **Path B** `.vsvox` RD Compute rendering (`Forward+` / `Mobile`) and the cloneable 3-faction pure-`int64` Lockstep RTS template (`rts_template`).

> **Mandatory First Step:** Before writing or editing any scene, camera, unit, terrain, shader, or VFX script in a Path B project, read `LLM_CONTRACT.md` completely (in the path matching your active context below). Treat it as authoritative and never modify it from game code.

## Dual-Context Paths

| Surface | Studio Repo | Exported Godot Project (`install-sdk`) |
| :--- | :--- | :--- |
| SDK Contract | `adapters/godot/voxel_path_b/LLM_CONTRACT.md` | `addons/voxel_path_b/LLM_CONTRACT.md` |
| Path B SDK Dir | `adapters/godot/voxel_path_b/` | `addons/voxel_path_b/` |
| Factions Data | `adapters/godot/rts_template/data/factions_v1.json` | `rts_template/data/factions_v1.json` |
| RTS Template | `adapters/godot/rts_template/` | `rts_template/` |
| Maps Dir | `adapters/godot/rts_template/maps/` | `rts_template/maps/` |
| Studio CLI | `python3 cli.py sim-probe ...` / `python3 cli.py install-sdk --out <game>/addons/voxel_path_b --with-template` | Not local (check `addons/voxel_path_b/STUDIO_CLI.json` for `cli_py` path) |

## Core 8 Invariants

1. **Always use `VoxelViewportRig`:** Never place `VoxelWorldBatch3D` under a raw `Camera3D`. `VoxelViewportRig` manages `0-Frame` linear HDR `EntityID`, texel-snapped `ArtPixelViewport`, `VoxelOutlineCompositor`, and `depth_range`.
2. **Coordinate & Quaternion Conversion:** VoxelStack is **Z-up** (`+X` right, `+Y` forward, `+Z` up); Godot 3D is **Y-up** (`+X` right, `+Z` forward, `+Y` up). Always convert via `VoxelWorldBatch3D.vsvox_to_godot_pos(v)` (`(x, z, y)`) and `vsvox_to_godot_quat(q)` (`Quaternion(-q.x, -q.z, -q.y, q.w)`).
3. **Rigid-Tilt `OPRT-8` Clamp (`<= 8.0°`):** Never store Pitch/Roll cells in the `2048^2` LRU Atlas. Tilted units within `<= 8.0°` remain `100% IMPOSTOR` (`OPRT-8`; `RtsUnitSim` clamps `MAX_TILT_BAM = 88`, i.e., `7.734° <= 7.8°`). Steeper tilts (`> 8.0°`) drop to `Instanced OBB` (`1` DC/part type) and melt into `1` instanced icon DC at strategic zoom (`zoom <= 0.42`).
4. **3D VFX via `rig.add_world_node()`:** Never attach `GPUParticles3D`, projectiles, or 3D decals to the root `Control`. Always call `rig.add_world_node(node)` so all `VisualInstance3D` descendants receive Layer `1`.
5. **Stable Unique Entity `"id"`:** Every entity dictionary passed to `rig.render_frame(...)` must have a stable, unique `"id"` (never an array index), plus `"asset_id"` and `"pos_vs"`. Always query `rig.batch.get_asset_schema(asset_id)` or `<asset>.vsvox.json` instead of guessing `part_id` or `socket_id`.
6. **Kinematic Units Only:** Never use `RigidBody3D`, `VehicleBody3D`, or `CharacterBody3D` for units. Drive non-RTS showcases with `ChassisSpringODE` + `HeightMapTerrain.sample_height(x, y)` and RTS matches with pure-`int64` `RtsUnitSim`.
7. **Render & Gate Budgets:**
   - `CombatDC <= 18`
   - `9/9 DC <= 4` (strategic zoom `<= 0.42`; `VoxelEnvironmentModule` and `VoxelVfxDirector` auto-sleep at `0` DCs)
   - `Shadow SB <= 13/16` (dual-atlas roster budget)
   - `G4 = 10/10` (`10/10` RD GLSL 450 compute shaders verified with push constants `80/64/112/32` B)
8. **Zero Hardcoded `res://` in SDK:** Keep `0` `res://` references inside `voxel_path_b/*.gd` so the addon relocates cleanly under `addons/voxel_path_b/` or `voxel_path_b/`. Never alter core `.vsvox` binary layout (extensions use `VSVX v1 + TLV` chunks).

## Mandatory `project.godot` Rendering Settings

```ini
[rendering]
renderer/rendering_method="forward_plus"
textures/canvas_textures/default_texture_filter=0
anti_aliasing/quality/msaa_3d=0
anti_aliasing/quality/screen_space_aa=0
```

## Path B Quick Architecture

- **Viewport & Batch:** `VoxelViewportRig` orchestrates `VoxelWorldBatch3D` (`rig.batch`), `HeightMapTerrain` (`rig.attach_terrain(terrain)`), `VoxelFogOfWar` (`rig.enable_fog_of_war()`), `VoxelEnvironmentModule` (`rig.enable_environment()`), `VoxelVfxDirector` (`rig.enable_vfx()`), and lazy Copy-on-First-Carve destruction (`rig.carve_entity_sphere()`).
- **Picking Discipline:** Use `rig.pick_entity_at_screen(...)` for hover/strategic selection; reserve `rig.pick_entity_pixel_accurate(...)` for explicit click events only.
- **Diagnostics:** Run `rig.run_scene_audit(entities, lighting)` (`["ok"] == true`) and capture `rig.capture_ai_diagnostic_sheet("user://qa_2x2.png")` or `rig.capture_filmstrip_png(...)` in Live Vulkan (`xvfb-run`).

## 3-Faction Pure-`int64` Lockstep RTS Summary

- **Zero-Float Simulation:** `RtsUnitSim.gd` runs pure `int64` **Q10** fixed-point (`Q10 = 1024`, `BAM_MOD = 4096`, `LCM_UNITS_PER_SEC = 7200`, `FIXED_TICK_UNITS = 120` at `60 Hz`) over `RtsFlowField.gd` (`128×128`, `8×8` sectors of `16×16`).
- **Factions (`vsfactions/1`):** `vanguard` (Blue armor), `synapse` (Crimson tech/air), and `nomad` (Gold raiders) in `data/factions_v1.json` — each with **6 buildings + 4 units across `Tier 1..3`** (`30` unique assets total), prerequisite tags (`power`, `factory`, `radar`, `tech_t2`, `tech_t3`), power grid balance (`power_output_i64` vs `power_drain_i64`, `requires_power`), and `4` active abilities (`emp_pulse`, `overcharge`, `smoke_screen`, `repair_pulse`).
- **Replay & Snapshots:** `RtsCommandJournal.gd` stores deterministic command journals in **`VSRJ` v1 (`.vsrj`)** and DEFLATE-compressed FNV-1a-verified state snapshots in **`VSRS` v2 (`.vsrs`)**. Official `v1.5.9` baseline: `Lockstep Hash = 3592460399058673855` across `20/60/144 Hz`, replay, and snapshot restore.
- **Balance Probe:** Run `python3 cli.py sim-probe --factions vanguard,synapse --ticks 600 --json` (Studio Repo context) or inspect `RtsSkirmishAI.gd` and `RtsMatchLobby.gd` (`5` symmetric `vsmap/1` maps).

## Targeted Studio Docs (`doc-route`)

When running in the Studio Repo, prefer targeted slices over loading large docs:

```bash
python3 cli.py doc-route vfx --schema-json
python3 cli.py doc-route map --schema-json
python3 cli.py doc-route roster --schema-json
```

## Detailed References

- [Path B Runtime, Destruction & VFX API](./references/path_b_runtime_and_vfx.md) — `VoxelViewportRig`, `VoxelWorldBatch3D`, `HeightMapTerrain`, `ChassisSpringODE`, `VoxelEnvironmentModule`, `VoxelVfxDirector` (5-axis recipes), `VoxelFogOfWar`, `carve_entity_sphere`, and Godot 4.4 headless / `xvfb-run` Vulkan verification (`G1–G29`).
- [RTS Lockstep, Factions & Replay Formats](./references/rts_lockstep_and_factions.md) — `factions_v1.json` (`vanguard`, `synapse`, `nomad`, `Tier 1..3`, power grid), `RtsUnitSim`, `RtsFlowField`, `RtsCommandJournal` (`.vsrj` / `VSRS v2`), `RtsSkirmishAI`, `RtsMatchLobby`, `Lockstep Hash = 3592460399058673855`, and `cli.py sim-probe`.
