# `PixelPresenter2D`, `template_2d` Controller/HUD & Scene Critic Card

Return to [SKILL.md](../SKILL.md). See also [terrain_canvas2d_api.md](./terrain_canvas2d_api.md) and [sprite_stack_and_batch_api.md](./sprite_stack_and_batch_api.md).

Sources of truth: `adapters/godot/pixel_presenter_2d.gdshader`, `adapters/godot/template_2d/{Game2DCameraRig,Game2DController,Game2DHud}.gd`, `scripts/headless_scene_critic.py` (Studio Repo Only).

---

## 1. `PixelPresenter2D` (`pixel_presenter_2d.gdshader`, 4 Crisp 4K Modes)

- **Causal Math:** Manual 4-tap `texelFetch` with analytic `fw` (zero `fwidth`/`dFdx`/`dFdy` GPU divergence) and anti-Moiré CRT scanlines with zero barrel curvature.
- **Modes (`PRESENTER_MODES`):** `0 = "nearest"` (zero `SubViewport`, native pass-through), `1 = "sharp_bilinear"` (aspect-fit crisp sub-texel filter), `2 = "integer"` (exact integer pixel scaling + centered letterbox), `3 = "crt_subtle"` (integer/sharp base + gentle scanlines).
- **Exact Pointer Inverse (`< 1e-4 px` error across 5 viewports):**
  - `compute_present_rect(src_size: Vector2, disp_size: Vector2, mode: int) -> Rect2`
  - `screen_to_game_px(screen_xy: Vector2, src_size: Vector2, disp_size: Vector2, mode: int) -> Dictionary` (`{in_bounds, game_px}`)
  - `game_to_screen_px(game_px: Vector2, src_size: Vector2, disp_size: Vector2, mode: int) -> Vector2`
  - Exposed statically on both `Game2DCameraRig` and `Game2DController`; mirrored identically in `runtime/voxel_gl_runtime.js` (`computePresentRect`, `screenToGamePx`).
- **Clean Lifecycle (`orphans_delta == 0`):** `Game2DController.set_presenter_mode(mode_name_or_int, src_size = Vector2i.ZERO) -> int` creates `SubViewport` lazily only for modes `1..3` and frees presenter nodes synchronously when returning to `0` (`"nearest"`) or on `_exit_tree()`.

## 2. `Game2DCameraRig` (`template_2d/Game2DCameraRig.gd`)

- `process_priority = -1` so trauma offsets apply before terrain redraw.
- **Key Methods:** `setup(terrain_node)`, `set_camera_state(new_center, new_yaw_deg, new_pitch_deg, new_pixel_scale)`, `sync_from_terrain()`, `apply_to_terrain(force = false)`, `pick_world_pos(screen_pos)`, `set_presenter_context(mode, src_size, vp, mirror_cam)`, `add_trauma_kick(dir_screen, amplitude_px = 3.0, duration_sec = 0.16)`, `clear_trauma_kick()`, `get_kick_offset_px()`, `step_trauma(delta)` (snaps `Camera2D.offset` to integer `pixel_scale` multiples without mutating `center_vs`), `get_camera_summary()`.

## 3. `Game2DController` (`template_2d/Game2DController.gd`)

Clean-room playable starter (`Game2DStarterScene.tscn`) loading SDK scripts dynamically from `["res://addons/sprite_stack_2d", "res://sprite_stack_2d", "res://"]` with exact `5` dry units at default boot (`tank_0`, `tank_1` amphibious, `trooper_0..2`).

- **Maps & Simulation:** `MAP_NAMES` (`skirmish_valley`, `urban_ruins`, `arctic_ridge`, `archipelago_straits`, `desert_canyon`), `load_map(map_name)`, `step_simulation(dt, step_wakes = true)` (SceneTree `_process()` passes `false` so terrain steps wakes/air at `1.0x`), `quicksave(path = "")`, `quickload(path = "")`, `get_state_summary()`.
- **Unit Control & Combat:** `select_unit_by_id(unit_id, additive = false)`, `select_all_units()`, `issue_move_order(target_xy)`, `fire_artillery_at(target_xy)`, `pick_world_pos(screen_pos)`.
- **Environment & Tactical Demos (all opt-in):**
  - `set_fow_enabled(enabled)` · `set_xray_enabled(enabled)` · `set_crater_tool_active(active)`
  - `set_enhanced_water(enabled)` (`[V]`) · `spawn_water_patrol_craft(preferred_xy = ZERO)`
  - `set_foliage_wind_enabled(enabled)` (`[G]`) · `set_rotor_demo_enabled(enabled)` (`[H]`) · `set_beacon_jet_demo_enabled(enabled)` (`[B]`)
  - `trigger_vfx_preset_cycle()` (`[K]`) · `play_vfx_preset_on_selected(preset_name = "")` · `stop_vfx_on_selected(fade_out_s = -1.0)`
  - `set_searchlight_demo_enabled(enabled)` · `set_vpl_light_steps(steps)` · `trigger_demo_sonic_wave()` · `trigger_demo_laser_beam()` · `set_selected_burrow_enabled(enabled)` · `trigger_selected_jumpjet(target_xy = INF)`
- **HUD & Minimap Readouts:** `get_selected_unit_hud_state() -> Dictionary` · `get_minimap_snapshot() -> Dictionary`.
- **Agent Playtest Contract (`vsplaytest/1`):**
  - `get_test_state() -> Dictionary` — recursive JSON-primitive-only snapshot (zero `Vector2`/`Color`/`Node`/`NaN`/`Inf`).
  - `apply_test_state(requested: Dictionary) -> Dictionary` — idempotent state setup (`map_name`, `flags`, `select_ids`, `units`, `move_order`, `fire_at`, `play_vfx` across all `24` presets, `stop_vfx`, `step_dt`, `steps`).
  - `run_playtest_scenario(scenario: Dictionary) -> Dictionary` — evaluates assertions over `dict.key`, `array.idx`, and `units.<id>.<field>` with strict verdict precedence **`fail > needs_review > pass`**.

## 4. `Game2DHud` (`template_2d/Game2DHud.gd`)

Tactical Command HUD with 4 collapsible groups (`set_group_collapsed(group_id, collapsed)` / `is_group_collapsed(group_id)`), Presenter selector (`PRESENTER_LABELS`, `sync_presenter_mode`), VPL stepped-lighting switcher (`VPL_STEP_OPTIONS`, `sync_vpl_steps`), tactical buttons (`sync_searchlight_button`, `sync_burrow_button`, `sync_water_button`, `sync_foliage_button`, `sync_rotor_button`, `sync_beacon_button`, `sync_fow_button`, `sync_xray_button`, `sync_crater_tool_button`), Selected Unit Status Card (`update_selected_unit_card(info)`), and interactive `168×168` Minimap (`setup_minimap_terrain`, `update_minimap`, `clear_minimap_texture`).

## 5. Headless / Live Vulkan Scene Critic (`scripts/headless_scene_critic.py`, Studio Repo Only)

In-situ Godot 4.4.1 verification harness (also exposed via MCP `scene_headless_capture`):
- Captures a `640×360` `2×2` proof board (`1292×764 px`, `< 2 MiB` base64 PNG), hides HUD, redirects `quicksave_path` to temp dir, calls `clear_trauma_kick()`, and checks `scene_contrast_de >= 0.12`, dusk PointLight gain `>= 0.04`, `vfx_diff_px > 40`, `vram_bytes == 249,418` (`<= 262,144`), and `orphans_delta == 0`.
- Supports all `v1.6.4–v1.7.0` toggles: `--water-enhanced`, `--foliage-wind`, `--rotor-demo`, `--searchlights`, `--vpl-light-steps`, `--sonic-wave`, `--laser-beam`, `--burrow-demo`, `--jumpjet-demo`, `--presenter`, and `--check-liveness` (`evaluate_static_frame_liveness()` against `conformance_v170.json`).
