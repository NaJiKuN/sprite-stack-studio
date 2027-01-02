---
name: voxelstack-vfx-motion-tactical
description: >-
  Author, tune, and compose VoxelStack Studio 2D PixelFX (vsvfx/1,
  SpriteStackVfx2D, 24 presets, 25 ramps), composable 2D kinematic physics
  (SpriteStackMotion2D 18 classes, Pose Layer Stack, LocomotionOverrideStack2D),
  and unified 2D tactical environment layers (6-layer Water, Buoyancy, Wakes,
  Unified Air Field, Grass, u_searchlights[4], vpl_light_steps, WAVE_SONIC,
  WAVE_LASER, VoxelTerrainCanvas2D). Do NOT use for generic Godot particle
  systems or 3D Path B VoxelVfxDirector tasks without VoxelStack Studio 2D.
---

# VoxelStack 2D PixelFX, Kinematic Motion & Tactical Environment

Use this skill to craft crisp pixel-art VFX (`vsvfx/1`), wire composable 2D unit physics (`SpriteStackMotion2D.gd`), and combine Water, Foliage/Air, Searchlights, VPL Stepped Lighting, and Tactical Waves on `VoxelTerrainCanvas2D` (`1 DC`, `<= 256 KB` VRAM).

## 1. Decision Tree (Choose Your Layer)

```text
What 2D gameplay feel or environment layer are you building?
 |
 +-- Declarative Pixel VFX (muzzle, explosion, slash, lightning, torch, aura,
 |   portal, rain, behind-ink glow, Bayer 4x4 fade, 3-act hitstop/kick)?
 |     --> Author/extend `vsvfx/1` (`24` presets, `25` ramps, `0 B` VRAM)
 |         CLI: `python3 cli.py author-check <fx.json> --out <dir> --vfx-frames 8 --gif`
 |         CLI: `python3 cli.py export-spritesheet <fx.json> --out <dir> --fps 12 --cell-size 64`
 |         MCP: `craft_audit_vfx(preset=..., ramp=...)`
 |         Ref: [pixelfx_vsvfx1_mastery.md](./references/pixelfx_vsvfx1_mastery.md)
 |
 +-- Composable 2D Unit Physics (tank suspension + 80% gyro turret, infantry
 |   zero-slip gait, walkers, jets, rotors, chains, burrow, jumpjet, overrides)?
 |     --> Combine `SpriteStackMotion2D.gd` (`18` classes) + `SpriteStack2D` Pose Layer Stack
 |         Ref: [motion_primitives_mastery.md](./references/motion_primitives_mastery.md)
 |
 +-- Living Tactical Battlefield (6-layer water, 4-pt buoyancy, turning wakes,
 |   grass/wind, rotor downwash, searchlights, VPL light steps, sonic/laser waves)?
 |     --> Configure `VoxelTerrainCanvas2D` uniforms (`+0 DC`, `0 B` extra VRAM)
 |         Ref: [tactical_env_composability.md](./references/tactical_env_composability.md)
```

## 2. Seven Causal Invariants (Zero-Conflict Composition)

1. **Unified `+X` 2D Heading Axis:** All `SpriteStackMotion2D.gd` classes share `+X` forward (`fwd = (cos, sin)`, `rgt = (-sin, cos)`). Squat (`a > 0`) pitches backward (`-fwd`), Dive (`a < 0`) pitches forward (`+fwd`). Note: raw `.vsvox` voxel authoring uses `+Y` canonical front (`canonical_voxel_front: "+Y"`).
2. **World-Space `Pose Layer Stack`:** Every motion controller writes a named layer (`buoyancy`, `chassis`, `recoil`, `burrow`, `jumpjet`, `impact`, `flexible`) in **world space** (`world_shear_xy`). `SpriteStack2D` sums layers and rotates once by live `R(view_yaw)` so camera orbit (`0°..360°`) never breaks sleeping tilt and controllers never clobber each other.
3. **Override Arbitration (`LocomotionOverrideStack2D`):** Exclusive states (`SubterraneanBurrow2D`, `JumpjetBody2D`, shove-spin, magnetic pull, airlift, EMP stall) push onto `LocomotionOverrideStack2D` (`MAX_STACK_DEPTH = 8`) above base ground/amphibious movement without erasing sibling pose layers.
4. **`OPRT-8` & 80% Gyro Ring Continuity:** Keep radial tilt clamped cleanly; set `unit.set_part_deform_scale(turret_id, 0.20)` so the turret stays 80% stabilized while `part_deform_base_offset_xy` keeps zero gap at the hull ring.
5. **Zero-VRAM Tactical Uniforms (`249,418 B <= 262,144 B`):** `u_point_lights[16]`, `u_searchlights[4]`, `u_tactical_waves[4]`, `vpl_light_steps`, and Air Field (`4` rotors, `8` blasts) cost `+0 DC` and `0 B` extra VRAM. Only active water wakes allocate a lazy `128×8 RGBA16F` texture (`+8,192 B` -> `257,610 B <= 262,144 B`).
6. **FoW-First & Single-Site Quantization:** `voxel_terrain_canvas2d.gdshader` hoists `fow_is_vis` *before* `WAVE_SONIC`/`WAVE_LASER` and lighting (zero shroud leak). Setting `vpl_light_steps >= 2` supersedes `shading_bands` Bayer dither so color ramps never double-band.
7. **Pixel-Art VFX Purity:** Lock `vsvfx/1` colors via Ottosson Oklab (`144`-stop palettes or `25` `VFX_RAMPS`), render behind-ink additive glow (`_fx_glow_rid` / `_fx_under_glow_rid`) strictly behind `#0b0f14` dark ink, apply `Bayer 4×4` strictly *after* 4-edge exterior outline strips, and reject `act` on `loop: true` effects.

## 3. Studio Context vs Exported Godot Project

- **Exported Game (`addons/sprite_stack_2d/`):** Ships `SpriteStackVfx2D.gd`, `SpriteStackMotion2D.gd`, `SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `VoxelTerrainCanvas2D.gd`, and `pixel_presenter_2d.gdshader` with zero `res://` literals. Load dynamically from `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]`.
- **Studio Repo (`cli.py` / MCP):** Run `doc-route pixelfx`, `doc-route motion`, `doc-route tactical2d`, `author-check <vfx.json> --vfx-frames 8 --gif`, `craft_audit_vfx`, and `scene_headless_capture` with tactical toggles.

## 4. 4-Layer Mastery Reference Cards

- [PixelFX & `vsvfx/1` Mastery Card](./references/pixelfx_vsvfx1_mastery.md) — `vsvfx/1` schema, all `24` presets, all `25` `VFX_RAMPS`, `SpriteStackVfx2D` public API, 3-act choreography, and 15-row defect table.
- [2D Motion Primitives Mastery Card](./references/motion_primitives_mastery.md) — all `18` `SpriteStackMotion2D.gd` classes, closed-form Lyapunov ODE, `LocomotionOverrideStack2D`, `SubterraneanBurrow2D`, `JumpjetBody2D`, and failure guards.
- [Tactical Environment & Composability Matrix](./references/tactical_env_composability.md) — 6-layer Water/Buoyancy/Wakes, Unified Air Field/Grass/Flexible Swarms, `u_searchlights[4]`, `vpl_light_steps`, `WAVE_SONIC`/`WAVE_LASER`, and `6` tested multi-system recipes.
