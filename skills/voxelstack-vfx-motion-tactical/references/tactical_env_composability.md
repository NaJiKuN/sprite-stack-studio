# Tactical 2D Environment & Emergent Composability Matrix

Return to [SKILL.md](../SKILL.md). See also [pixelfx_vsvfx1_mastery.md](./pixelfx_vsvfx1_mastery.md) and [motion_primitives_mastery.md](./motion_primitives_mastery.md).

Sources of truth: `adapters/godot/VoxelTerrainCanvas2D.gd`, `voxel_terrain_canvas2d.gdshader`, `SpriteStack2D.gd`, `SpriteStackBatch2D.gd`, `engine/capabilities.py`.

---

## 1. Zero-VRAM Tactical & Environmental Subsystems

All four living-world layers run inside the single `VoxelTerrainCanvas2D` draw call (`draw_calls == 1`, `249,418 B <= 262,144 B` on `129×129`):

| Layer | Opt-In / Cap | Extra VRAM / DC | Key Causal Contracts |
| :--- | :--- | :---: | :--- |
| **6-Layer Pixel Water & Wakes** | `water_enhanced = true`, `water_layers_mask` (`0..63`), `WAKE_MAX_ACTIVE = 8` (`2` reserved) | `0 B` idle / `+8,192 B` active wakes (`+0 DC`) | 3-harmonic wave sampler matches CPU (`compute_water_wave_offset`) to shader verbatim. 4-point `BuoyancyBody2D` drives world-space pose layer. Inverted `mirror_z` reflections clip strictly to wet pixels (`0` dry-land leak). Free wake LUT via `clear_water_wakes(true)`. |
| **Unified Air Field & Interactive Grass** | `grass_enhanced = true`, `AIR_MAX_ROTORS = 4`, `AIR_MAX_BLASTS = 8` | `0 B` / `+0 DC` | Reuses `splat_tex` & `tread_tex`. Ground-effect `1 / (1 + (alt/h)^2)` + hub `smoothstep(0, 2, dist)` prevents center spikes. Pack `flutter_amp = 0.0` via `register_brush_parting_source()` for smooth grass parting behind ground units. Flexible `MultiMesh` trees set swarm `bit 2` (`flags |= 4`) & pad quads by `max_bend_px`. |
| **Searchlights & VPL Stepped Lighting** | `MAX_SEARCHLIGHTS = 4` (`STATIC/SWEEP/CIRCLE/FOLLOW`), `vpl_light_steps` (`0` or `2..32`) | `0 B` / `+0 DC` | Forwarded to terrain, `SpriteStack2D`, and swarms via `terrain.sync_batch_2d()`. `query_searchlight_reveal(world_xy, respect_fow)` mirrors shader cone math exactly on CPU. `vpl_light_steps >= 2` preserves chroma and supersedes `shading_bands` Bayer dither automatically. |
| **FoW-Safe Tactical Waves** | `MAX_TACTICAL_WAVES = 4` (`WAVE_SONIC = 1`, `WAVE_LASER = 2`) | `0 B` / `+0 DC` | `voxel_terrain_canvas2d.gdshader` hoists `fow_is_vis` strictly *before* wave refraction/beam shading — zero shroud/explored leak. Trigger via `trigger_sonic_wave(...)`, `trigger_laser_beam(...)`, or `SpriteStackVfx2D.spawn_tactical_wave_on_terrain(...)`. |

## 2. Six Tested Emergent Composability Recipes

Every recipe below composes multiple systems cleanly without breaking VRAM, draw-call, coordinate, or FoW invariants (also readable via MCP `voxelstack://cookbook/{recipe_id}`):

### Recipe 1: `amphibious_tank_water_turret` — Amphibious Tank + Gyro Turret on 6-Layer Water
- **Systems:** `VoxelTerrainCanvas2D(water_enhanced=true)` + `SpriteStack2D(buoyancy_enabled=true, water_reflection_enabled=true)` + `ChassisBody2D` + `TurretController2D` + `register_water_wake_source(..., reserved=true)`.
- **Causal Rules:** Mark hero craft `reserved = true` so FIFO wake eviction never drops it. Write `buoyancy`, `chassis`, and `recoil` as separate named layers in `Pose Layer Stack` (`world_shear_xy`). Set `unit.set_part_deform_scale(turret_id, 0.20)` so the turret stays 80% level over waves while `part_deform_base_offset_xy` prevents hull-ring gaps. Pass `skip_flooded = true` on `stamp_tread_mark()`.
- **Verify:** `vram_bytes == 257,610 <= 262,144`, `draw_calls == 1`, `0` dry-land reflection pixels (`G30-VK`).

### Recipe 2: `burrow_ambush_searchlight` — Subterranean Ambush + Sweeping Searchlight + Sonic Wave
- **Systems:** `SubterraneanBurrow2D` + `LocomotionOverrideStack2D` + `u_searchlights[4]` (`SWEEP`/`FOLLOW`) + `query_searchlight_reveal()` + `trigger_sonic_wave()` + `vpl_light_steps = 8`.
- **Causal Rules:** Calibrate depth with `burrow.sync_height_from_stack(unit)` and push onto `LocomotionOverrideStack2D` so `ChassisBody2D` resumes cleanly on emerge. `SubterraneanBurrow2D` drives `clip_z_offset` without mutating `visible`. Call `query_searchlight_reveal(xy, true)` to trigger ambush detection; FoW hoisting ensures `WAVE_SONIC` never reveals shrouded terrain.
- **Verify:** `scene_headless_capture(searchlights_enabled=True, vpl_light_steps=8, burrow_demo=True, sonic_wave=True)` (`G36-VK`).

### Recipe 3: `jumpjet_infantry_vfx_burst` — Jumpjet Infantry + PixelFX Thruster & Impact Dust
- **Systems:** `vscsg/2` (`extends: "infantry_humanoid"`) + `JumpjetBody2D` + `LocomotionOverrideStack2D` + `vsvfx/1` (`ember_drift` loop + `cannon_muzzle` / `building_collapse_dust`) + `SpriteStackVfx2D`.
- **Causal Rules:** `JumpjetBody2D` drives `altitude_vox` (with terrain-aware shadow separation) and registers temporary rotor/thruster downwash (`sync_thruster_wash()`), unregistering automatically on landing or tree exit. Attach `ember_drift` loop while cruising and call `unit.stop_vfx_tree(id, 0.25)` on touchdown to avoid stale looping auras.
- **Verify:** `craft_audit_asset(role="infantry", biome=...)` + `scene_headless_capture(jumpjet_demo=True, check_liveness=True)`.

### Recipe 4: `hd2x_4k_presenter_pipeline` — Crisp 4K `2x HD` Asset + `PixelPresenter2D`
- **Systems:** `export-path-a --hd-subpixel-2x` + `export-spritesheet --hd-subpixel-2x` + `export-single-html --presenter sharp_bilinear` + `Game2DController.set_presenter_mode("sharp_bilinear")`.
- **Causal Rules:** `2x HD` uses symmetric 4-pass `±0.25` quarter-pixel sampling (`0` off-palette, `IoU = 1.0000`, `0.000` orbit wobble). `PixelPresenter2D` uses manual 4-tap `texelFetch` with analytic `fw` and exact `screen_to_game_px()` inverse (`< 1e-4 px`). Returning to `"nearest"` frees the presenter `SubViewport` (`orphans_delta == 0`).
- **Verify:** `G36-CPU` / `G36-VK` + `scripts/mutation_gate_audit.py --json`.

### Recipe 5: `multi_biome_rts_match` — Tournament Map + Dual-Atlas Roster + Clean-Room SDK
- **Systems:** `vsmap/1` (`generate-map` / `validate-map`) + `vsroster/1` (`build-roster`) + `install-sdk --with-template` / `--with-2d-template` + `sim-probe`.
- **Causal Rules:** Keep `Shadow SB <= 13/16` (`match_partitioned`), `Impostor <= 64 SB`, `MIN_RIVAL_OKLAB_DE >= 0.18`. Clean-room `install-sdk` isolates Path B in `addons/voxel_path_b/` and 2D in sibling `addons/sprite_stack_2d/`.
- **Verify:** MCP `world_pipeline` + `sim_run_probe` (`lockstep_hash` reproducible).

### Recipe 6: `lockstep_desync_triage` — Non-Invasive Desync Autopsy
- **Systems:** `RtsSyncForensics.gd` + `cli.py sim-probe --forensics-out` + `scripts/lockstep_forensics.py` + MCP `sim_run_probe` -> `sim_diff_forensics`.
- **Causal Rules:** Zero edits to frozen `rts_template/*` (`Lockstep Hash = 3592460399058673855` untouched). Export 7-part lossless hex/decimal traces (`units`, `projectiles`, `build_queues`, `resources`, `craters`, `flow_meta`, `rng`) and pinpoint exact divergence tick + subsystem + entity.
- **Verify:** Exit `0` identical / exit `2` structured JSON autopsy (`G36-CPU`).

## 3. Dual-Context Verification

- **Studio Repo:** `godot --headless --quit --path adapters/godot --script res://vertical_slice/tests/verify_vertical_slice.gd -- --gate=G30,G31,G32,G33,G34,G35,G36`
- **Live Vulkan Visual Check:** Run `scripts/headless_scene_critic.py --mode vulkan --searchlights --vpl-light-steps 8 --presenter sharp_bilinear --sonic-wave --check-liveness --out <dir>` and inspect `scene_proof_board.png`.
