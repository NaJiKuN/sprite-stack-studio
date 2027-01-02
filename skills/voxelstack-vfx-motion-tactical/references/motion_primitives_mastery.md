# 2D Kinematic Motion Primitives Mastery Card (`18` Classes, `0 B` VRAM)

Return to [SKILL.md](../SKILL.md). See also [pixelfx_vsvfx1_mastery.md](./pixelfx_vsvfx1_mastery.md) and [tactical_env_composability.md](./tactical_env_composability.md).

Sources of truth: `adapters/godot/SpriteStackMotion2D.gd` (`extends RefCounted`, zero `res://`), `adapters/godot/SpriteStack2D.gd`, `runtime/sprite_stack_runtime.js`.

---

## 1. Causal Model & Mathematical Guarantees

- **Unified `+X` Forward Basis:** All classes operate in VoxelStack 2D ground coordinates where heading `0 rad` faces `+X`: `fwd = Vector2(cos(yaw), sin(yaw))`, `rgt = Vector2(-sin(yaw), cos(yaw))`.
  - Longitudinal acceleration `a > 0` (Squat) -> `+pitch` (`-fwd` shear); braking `a < 0` (Dive) -> `-pitch` (`+fwd` shear).
  - Turret recoil at `Δψ = 0°` -> `+pitch` (`-fwd`); broadside `Δψ = 90°` -> `-roll` (`-rgt`).
- **Closed-Form 2nd-Order Spring ODE + Lyapunov Sleep:** `ChassisBody2D` ports the analytical propagator from `ChassisSpringODE.gd` (exact semigroup across `20 / 60 / 144 Hz`, zero Euler drift) with monotonic Lyapunov energy sleep (`is_sleeping`) so parked vehicles settle to `0` CPU/render jitter while still staying `360°` orbit-invariant via the world-space `Pose Layer Stack`.
- **Substepping & NaN/Inf Immunity:** Every `step(dt, ...)` guards non-finite inputs and substeps `dt <= 0.02 s` (plus `0.5 / c` cap when high damping `c > 25.0`).
- **World-Space 5-Channel Pose Stack (`SpriteStack2D`):** `set_pose_layer(tag, shear_xy, squash_z, twist_z, alt_vox, xy_scale, in_view_space, quantize_micro)` accumulates independent controllers cleanly in world space and rotates once by live `R(view_yaw)`. `pixel_snap_motion` snaps micro-jitter layers to art-pixel increments.

## 2. Complete `18`-Class Catalog (`SpriteStackMotion2D.gd`)

| Group | Class | Key Methods | Physical Behavior & Use Case |
| :--- | :--- | :--- | :--- |
| **Foundation** | `SecondOrderScalar` | `set_params`, `reset`, `step` | Pole-matched `t3ssel8r` `(f, z, r)` 2nd-order spring for scalar anticipation/overshoot |
| **Foundation** | `SecondOrderVec2` | `set_params`, `reset`, `step` | 2D vector `t3ssel8r` spring for inertia, banking, and drag lag |
| **Primitive** | `ChassisBody2D` | `reset`, `sample_ground_targets`, `step` | 4-corner slope pitch/roll, Squat/Dive, 3D recoil torque, 80% gyro coupling, 4-phase differential treads, output-only idle rumble, Lyapunov sleep |
| **Primitive** | `TurretController2D` | `reset`, `step`, `is_on_target` | Continuous unwrapped radians (`±180°` zero whip), max slew cap, hull-local arc clamp |
| **Helper** | `DistanceGait2D` | `reset`, `step` | Zero-slip stride accumulator (`stride_vox = ground_speed * clip_dur` from Path A `metadata.json`), double-freq hip bob & instant stop plant |
| **Primitive** | `ProceduralWalker2D` | `reset`, `step` | Distance-triggered `2/4/6/8`-leg gait (works turning in place), `<= N/2` mutual exclusion, terrain `height_fn`, stomp events, counter-tilt |
| **Primitive** | `FixedWingBody2D` | `reset`, `step`, `audit_kinematics` | Coordinated bank roll, turn radius, climb pitch, contrail trigger |
| **Helper** | `RotorBlurState` | `reset`, `step` | Smooth RPM spin-up/down & Nothke blade-disc alpha cross-fade `[0..1]` |
| **Primitive** | `HoverFloat2D` | `reset`, `step` | Anti-grav/VTOL dual-harmonic hover bob, turn bank, accel lean & downwash coupling |
| **Primitive** | `ChainBody2D` | `reset`, `step` | `TOPOLOGY_TRAILING` (max turn + reverse anti-flip for trains/serpents) & `TOPOLOGY_TETHERED` (PBD Verlet, wind, `pin_tail` for anchored buoys/cables) |
| **Primitive** | `BallisticHopBody2D` | `reset`, `step` | Parabolic jump/dash/drop-pod/bounce + debris tumble (`angular_vel`, `bounce_friction`) + volume-preserving `xy_scale` |
| **Auxiliary** | `SignalBeacon2D` | `reset`, `step` | Periodic/scan-pause expanding radar/comms arc pulse scheduler (apex fallback if socket absent) |
| **Primitive** | `OrganicWave2D` | `reset`, `impulse_squash`, `step` | Soft-body breathing, sinusoidal sway & volume-preserving squash |
| **Auxiliary** | `OrbitPath2D` | `reset`, `step` | 3D elliptical/Lissajous orbital drone/satellite motion with phase lag |
| **Auxiliary** | `Actuator2D` | `set_target`, `reset`, `step` | State-driven `0.0 <-> 1.0` deploy/retract for doors, cranes, silos, MCVs |
| **Primitive** | `SubterraneanBurrow2D` | `reset`, `sync_height_from_stack`, `command_burrow_to`, `command_abort`, `step`, `apply_to_stack` | 7-state underground travel (`SURFACE`, `TURNING`, `DIGGING_IN`, `SUBTERRANEAN`, `ASCENDING`, `EMERGING`, `ABORTING`); drives `clip_z_offset` cleanly without mutating `visible` (FoW-safe) |
| **Primitive** | `JumpjetBody2D` | `reset`, `command_takeoff`, `command_fly_to`, `command_land`, `step`, `apply_to_stack`, `sync_thruster_wash`, `unregister_thruster_wash` | 5-state AGL flight (`GROUNDED`, `ASCENDING`, `HOVERING`, `CRUISING`, `DESCENDING`), radially clamped lean/bank shear, `WeakRef` thruster-wash cleanup on free/landing |
| **Composer** | `LocomotionOverrideStack2D` | `push_override`, `update_override_params`, `pop_override`, `clear_overrides`, `has_active_override`, `get_active_override`, `step`, `apply_to_stack` | Priority override stack (`MAX_STACK_DEPTH = 8`) arbitrating 4 override kinds (shove-spin, magnetic pull, airlift carry, EMP stall) plus exclusive burrow/jumpjet without erasing sibling pose layers |

## 3. Wiring Pattern on `SpriteStack2D`

1. **Ground Tank with 80% Gyro Turret:** Call `unit.set_part_deform_scale(turret_id, 0.20)` once; step `unit.step_chassis(...)` and `unit.step_turret(...)` each frame; fire via `unit.fire_turret_with_recoil(...)` (auto-discovers turret via `find_part_id_by_motion("turret")` and resolves descendant muzzle sockets).
2. **Infantry Zero-Slip Gait:** Call `unit.set_external_clip_driver(true)` so `auto_animate` never double-steps `_clip_time`, then drive `unit.step_distance_gait(...)` using the `ground_speed` baked into Path A `metadata.json`.
3. **Subterranean Burrow & Jumpjet Overrides:** Calibrate `burrow.sync_height_from_stack(unit)` (reads `unit.get_effective_stack_height_vox()`), push exclusive overrides onto `LocomotionOverrideStack2D`, and call `apply_to_stack(unit)` so `clip_z_offset`, `altitude_vox`, and pose layers compose without overwriting `ChassisBody2D` or `BuoyancyBody2D`.
4. **Static `"piston"` & `"scan_pause"` Parts:** Author `"motion": {"mode": "piston", "stroke_px": 4.0}` or `"scan_pause"` (`"pause_sec": 0.6`) in `vscsg/2`; `SpriteStack2D` pads static `min_z`/`dyn_max_z` so neighbor `u_def` never wobbles.

## 4. Failure Modes -> Guard -> Gate

| Failure Mode | Exact Guard | Gate |
| :--- | :--- | :---: |
| Wrapped `[-π, +π]` turret whips `-356°` across `±180°` | Accumulate shortest `wrapf(raw - cmd, -PI, PI)` in unwrapped radians (`TurretController2D`) | `G32-CPU` |
| Tilted sleeping tank breaks on `360°` camera orbit | Store `world_shear_xy` in `Pose Layer Stack`; rotate by live `R(view_yaw)` in `yaw_deg` setter | `G32-VK` |
| `auto_animate` double-steps `DistanceGait2D` | Enable `unit.set_external_clip_driver(true)` when stepping distance gait | `G32-CPU` |
| Burrowed unit mutates `visible` & fights FoW | Drive `unit.clip_z_offset` via `SubterraneanBurrow2D.apply_to_stack()`; never toggle `visible` | `G36-VK` |
| Airborne `JumpjetBody2D` leaks terrain downwash slot | Call `unregister_thruster_wash()` on landing / `_exit_tree()` (backed by `WeakRef`) | `G36-CPU` |
