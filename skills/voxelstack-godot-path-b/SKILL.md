---
name: voxelstack-godot-path-b
description: >-
  Integrate, debug, and verify VoxelStack Studio Path B 3D rendering and the
  pure-int64 Lockstep RTS stack in Godot 4.3+ (`VoxelViewportRig`,
  `VoxelWorldBatch3D`, `HeightMapTerrain`, `VoxelVfxDirector`,
  `VoxelEnvironmentModule`, `ChassisSpringODE`, `VoxelFogOfWar`, `RtsUnitSim`,
  `RtsFlowField`, `factions_v1.json`, `.vsrj`, `VSRS v2`, `sim-probe`,
  `RtsSyncForensics`, `OPRT-8`). Do NOT use for generic Godot 3D projects that
  do not use VoxelStack Studio Path B addons or rts_template.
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
| RTS Template & Maps | `adapters/godot/rts_template/` & `maps/` | `rts_template/` & `rts_template/maps/` |
| Forensics & CLI | `RtsSyncForensics.gd`, `scripts/lockstep_forensics.py`, `python3 cli.py sim-probe ...` | Studio Repo Only (resolve `cli_py` via `addons/voxel_path_b/STUDIO_CLI.json`) |

## Core 8 Invariants

1. **Always use `VoxelViewportRig`:** Never place `VoxelWorldBatch3D` under a raw `Camera3D`. `VoxelViewportRig` manages `0-Frame` linear HDR `EntityID`, texel-snapped `ArtPixelViewport`, `VoxelOutlineCompositor`, and `depth_range`.
2. **Coordinate & Quaternion Conversion:** VoxelStack is **Z-up** (`+X` right, `+Y` forward, `+Z` up); Godot 3D is **Y-up** (`+X` right, `+Z` forward, `+Y` up). Always convert via `VoxelWorldBatch3D.vsvox_to_godot_pos(v)` (`(x, z, y)`) and `vsvox_to_godot_quat(q)` (`Quaternion(-q.x, -q.z, -q.y, q.w)`).
3. **Rigid-Tilt `OPRT-8` Clamp (`<= 8.0°`):** Never store Pitch/Roll cells in the `2048^2` LRU Atlas. Tilted units within `<= 8.0°` remain `100% IMPOSTOR` (`OPRT-8`; `RtsUnitSim` clamps `MAX_TILT_BAM = 88`, i.e., `7.734° <= 7.8°`). Steeper tilts (`> 8.0°`) drop to `Instanced OBB` (`1` DC/part type) and melt into `1` instanced icon DC at strategic zoom (`zoom <= 0.42`).
4. **3D VFX via `rig.add_world_node()`:** Never attach `GPUParticles3D`, projectiles, or 3D decals to the root `Control`. Always call `rig.add_world_node(node)` so all `VisualInstance3D` descendants receive Layer `1`.
5. **Stable Unique Entity `"id"`:** Every entity dictionary passed to `rig.render_frame(...)` must have a stable, unique `"id"` (never an array index), plus `"asset_id"` and `"pos_vs"`. Always query `rig.batch.get_asset_schema(asset_id)` or `<asset>.vsvox.json` instead of guessing `part_id` or `socket_id`.
6. **Kinematic Units Only:** Never use `RigidBody3D`, `VehicleBody3D`, or `CharacterBody3D` for units. Drive non-RTS showcases with `ChassisSpringODE` + `HeightMapTerrain.sample_height(x, y)` and RTS matches with pure-`int64` `RtsUnitSim`.
7. **Render & Gate Budgets:** `CombatDC <= 18` · `9/9 DC <= 4` (`zoom <= 0.42`; env/VFX sleep at `0` DCs) · `Shadow SB <= 13/16` · `G4 = 10/10` (`10/10` RD GLSL 450 compute shaders, push constants `80/64/112/32` B) · `Leaked RIDs = 0`.
8. **Zero Hardcoded `res://` in SDK:** Keep `0` `res://` references inside `voxel_path_b/*.gd` so the addon relocates cleanly. Never alter core `.vsvox` binary layout (`VSVX v1 + TLV`).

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
- **Picking & Diagnostics:** Use `rig.pick_entity_at_screen(...)` for hover/strategic selection and `rig.pick_entity_pixel_accurate(...)` for clicks only. Verify with `rig.run_scene_audit(entities, lighting)["ok"] == true`, `rig.capture_ai_diagnostic_sheet(...)`, or `rig.capture_filmstrip_png(...)`.

## 3-Faction Pure-`int64` Lockstep RTS & Forensics Summary

- **Zero-Float Simulation:** `RtsUnitSim.gd` runs pure `int64` **Q10** fixed-point (`Q10 = 1024`, `BAM_MOD = 4096`, `LCM_UNITS_PER_SEC = 7200`, `FIXED_TICK_UNITS = 120` at `60 Hz`) over `RtsFlowField.gd` (`128×128`, `8×8` sectors of `16×16`).
- **Factions (`vsfactions/1`):** `vanguard`, `synapse`, and `nomad` in `data/factions_v1.json` — `6` buildings + `4` units (`Tier 1..3`) per faction (`30` unique assets), prerequisites, power grid, and `4` abilities (`emp_pulse`, `overcharge`, `smoke_screen`, `repair_pulse`).
- **Replay, Snapshots & Non-Invasive Forensics:** `RtsCommandJournal.gd` stores `.vsrj` (`VSRJ v1`) journals and `.vsrs` (`VSRS v2`) snapshots with official baseline **`Lockstep Hash = 3592460399058673855`**. Capture 7-subsystem traces without modifying `rts_template/` via `python3 cli.py sim-probe --factions vanguard,synapse --ticks 120 --forensics-out trace.json --json` and diff via `scripts/lockstep_forensics.py` or MCP `sim_diff_forensics`.

## Targeted Studio Docs (`doc-route`)

```bash
python3 cli.py doc-route vfx --schema-json
python3 cli.py doc-route forensics --schema-json
python3 cli.py doc-route map --schema-json
python3 cli.py doc-route roster --schema-json
```

## Detailed References

- [Path B Runtime, Destruction & VFX API](./references/path_b_runtime_and_vfx.md) — `VoxelViewportRig`, `VoxelWorldBatch3D`, `HeightMapTerrain`, `ChassisSpringODE`, `VoxelEnvironmentModule`, `VoxelVfxDirector` (5-axis recipes), `VoxelFogOfWar`, `carve_entity_sphere`, and Godot 4.4 headless / `xvfb-run` Vulkan verification (`G1–G36`).
- [RTS Lockstep, Factions, Replay & Forensics](./references/rts_lockstep_and_factions.md) — `factions_v1.json` (`vanguard`, `synapse`, `nomad`, `Tier 1..3`, power grid), `RtsUnitSim`, `RtsFlowField`, `RtsCommandJournal` (`.vsrj` / `VSRS v2`), `RtsSyncForensics` (`vssyncforensics/1`), `RtsSkirmishAI`, `RtsMatchLobby`, `Lockstep Hash = 3592460399058673855`, and `cli.py sim-probe --forensics-out`.
