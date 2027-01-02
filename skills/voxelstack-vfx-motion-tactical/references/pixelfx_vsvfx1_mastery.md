# PixelFX & `vsvfx/1` Mastery Card (`24` Presets, `25` Ramps, `0 B` VRAM)

Return to [SKILL.md](../SKILL.md). See also [motion_primitives_mastery.md](./motion_primitives_mastery.md) and [tactical_env_composability.md](./tactical_env_composability.md).

Sources of truth: `engine/vfx_tree.py`, `adapters/godot/SpriteStackVfx2D.gd`, `runtime/sprite_stack_runtime.js` (clean-room MIT inspiration: `patch-gg/pixelfx`; Apache-2.0 inspiration: `OpenDCAI/GameFactory-3A`).

---

## 1. Causal Model & Cross-Language Determinism

- **Bit-Exact RNG:** 16-bit split `mulberry32_step` (`_mul32(a, b)` with `& 0xFFFFFFFF` masking) yields `14/14` identical golden sequences across Python, GDScript (`SpriteStackVfx2D.gd`), and JS (`runtime/sprite_stack_runtime.js`).
- **Pre-Dither Exterior Outline & Behind-Ink Glow:** For `fade_mode: "bayer4"`, 4 exterior 1-art-px `#0b0f14` border strips are drawn *before* Bayer gating (never filling an interior rect that plugs holes). Dual lazy additive glow RIDs (`_fx_glow_rid` `draw_index = -10` and `_fx_under_glow_rid` `draw_index = 90`, sharing instance `_fx_glow_mat`) render strictly behind ink (`+0 B` VRAM, `MAX_BAYER_RECTS_PER_UNIT = 2048`, `Leaked RIDs == 0`).
- **Palette Lock vs True-Hue Override:** `BUILTIN_PALETTES` embeds `6` palettes (`144` stops: `cyber_neon`, `desert_armor`, `endesga32`, `olive_ops`, `pico8`, `steel_command`) snapped via Ottosson Oklab. Extending a preset with `ramp_preset` and omitting explicit `palette_id`/`palette_colors` clears inherited `palette_id` for true-hue ramps. Unknown `palette_id` sets `degraded = true`, `palette_locked = false` + `schema_notes`.

## 2. `vsvfx/1` Schema, Closed Budgets & Complete Catalogs

- **Schema & Budgets (`SpriteStackVfx2D`):** `VFX_SCHEMA = "vsvfx/1"`, `MAX_NODES = 16`, `MAX_SPECKS_PER_NODE = 48`, `MAX_TOTAL_PEAK_SPECKS = 192`, `MAX_DURATION_S = 10.0`, `MAX_HIT_FLASH_S = 0.4`, `MAX_HITSTOP_S = 0.15`, `MAX_CAMERA_KICK_PX = 12.0`, `MAX_CAMERA_KICK_S = 0.5`, `MAX_RADIUS_PX = 128.0`, `MAX_PIXEL_SIZE = 16`, `MAX_OUTLINE_PX = 2`, `MAX_RAMP_STOPS = 8`, `MAX_GLOW_K = 1.5`, `MAX_ACT_HITS = 8`, `MAX_FADE_OUT_S = 2.0`, `MIN_LOOP_PERIOD_S = 0.05`.
- **`VFX_NODE_KINDS` (`10`):** `arc`, `burst`, `debris`, `decal_scorch`, `flash`, `light_pulse`, `ring`, `shockwave`, `smoke`, `trail` (`GROUND_DEFAULT_KINDS`: `ring`, `shockwave`, `decal_scorch`, `light_pulse`; `VFX_Z_LAYERS`: `ground`, `over`).
- **`VFX_ROLES` (`16`):** `aura_ring`, `beam_pulse`, `debris_burst`, `explosion`, `heal_shimmer`, `hit_spark`, `impact_dust`, `loop_ambient`, `magic_burst`, `melee_slash`, `muzzle_flash`, `signal_beacon`, `smoke_plume`, `ui_feedback`, `water_splash`, `weather`.
- **`VFX_FADE_MODES` (`3`):** `alpha`, `bayer4`, `shrink`. **`VFX_EASE_MODES` (`6`):** `linear`, `outQuad`, `outQuart`, `outExpo`, `inBack`, `outBounce` (spatial travel only; linear `prog` drives ramp/gravity).
- **All `24` Presets (`6` Core + `18` Extended `VFX_EXTENDED_PRESETS`):**
  - *Core (`6`):* `armor_hit_spark`, `artillery_explosion`, `building_collapse_dust`, `cannon_muzzle`, `emp_pulse`, `water_impact`.
  - *Extended One-Shots (`9`):* `blood_splat`, `chain_lightning`, `coin_pickup`, `frost_nova`, `laser_beam`, `level_up_burst`, `melee_slash`, `shadow_dash`, `shield_break`.
  - *Extended Seamless Loops (`9`, `loop: true`):* `ember_drift`, `fire_torch`, `heal_aura`, `lava_bubble`, `leaf_gust`, `poison_cloud`, `portal_vortex`, `rain_splashes`, `steam_vent`.
- **All `25` `VFX_RAMPS` (bright-to-dark 4–6 stop ramps):**
  `acid`, `arcane`, `blood`, `cyber`, `dust`, `earth`, `electric`, `ember`, `fire`, `frost`, `gold`, `heal`, `holy`, `ice`, `lava`, `leaf`, `neon`, `plasma`, `poison`, `shadow`, `smoke`, `steam`, `stone`, `volt`, `water`.
- **3-Act Choreography (`act`) vs Loops (`loop: true`):**
  - `act`: `{windup_s, release_s, hits: [{t_s, hit_flash_s, hitstop_s, camera_kick_px, kick_s}], recovery_s}`. Non-empty `act.hits` supersedes root `game_feel`, stable-sorts by `t_s`, sets `duration_s = max(visual_duration_s, max_hit_t)`, and fires zero-lag `act_hit` events guarded by `FoW`.
  - `loop: true` with non-null `act` is **hard-rejected** (pass `"act": null` when extending a one-shot into a loop). Loops use monotonic elapsed time, staggered phase + pure-float64 `loop_noise`, and smooth fade-out via `stop()`.

## 3. Verified `SpriteStackVfx2D` Public API (`SpriteStackVfx2D.gd`)

- **Core Compile & Playback:** `SpriteStackVfx2D.validate_and_compile(spec_or_preset)`, `SpriteStackVfx2D.create_instance(compiled, origin_local_px, yaw_rad, ground_origin_local_px)`, `SpriteStackVfx2D.eval_envelope(env, t)`.
- **Presets & Palettes:** `SpriteStackVfx2D.get_preset_names()` (`6` core), `SpriteStackVfx2D.get_all_preset_names()` (`24`), `SpriteStackVfx2D.get_preset(preset_name)`, `SpriteStackVfx2D.get_builtin_palette_colors(palette_id)`.
- **PixelFX Primitives:** `SpriteStackVfx2D.mulberry32_step(state)`, `SpriteStackVfx2D.bayer4_keep(px, py, alpha)` (`BAYER4`), `SpriteStackVfx2D.fit_ramp(ramp, n)` (integer half-up), `SpriteStackVfx2D.eval_ease(mode, t)`, `SpriteStackVfx2D.cycle(t, period_s)`, `SpriteStackVfx2D.loop_noise(px, py, phase, seed_val)`, `SpriteStackVfx2D.transform_local_xy(dx, dy, flip_x, flip_y, angle_rad)`, `SpriteStackVfx2D.transform_local_angle(a, flip_x, flip_y, angle_rad)`.
- **Tactical Wave Helpers (`vswave/1`):** `SpriteStackVfx2D.build_sonic_wave_spec(...)`, `SpriteStackVfx2D.build_laser_beam_spec(...)`, `SpriteStackVfx2D.spawn_tactical_wave_on_terrain(terrain, wave_spec)`.
- **Constants:** `VFX_SCHEMA`, `VFX_ROLES`, `VFX_FADE_MODES`, `VFX_EASE_MODES`, `BAYER4`, `VFX_RAMPS`, `VFX_NODE_KINDS`, `VFX_Z_LAYERS`, `GROUND_DEFAULT_KINDS`, `ENVELOPE_KEYS`, `DEFAULT_HIT_FLASH_HEX`, `DEFAULT_INK_OUTLINE`, `VFX_EXTENDED_PRESETS`, plus budget constants above.

## 4. Iterative Craft Loop, `64 px` QA & 15-Row Defect Fix Table

```bash
python3 cli.py author-check fire_torch.vsvfx.json --out ./out_vfx --vfx-frames 8 --gif
python3 cli.py export-spritesheet melee_slash.vsvfx.json --out ./out_sheet --fps 12 --cell-size 64 --frames 0
```

QA Pass Bars (`visual_qa` at `cell_px = 64`): `clip_ok == true` (zero edge touches), `climax_nonempty_ok == true`, `end_empty_ok == true` (one-shots), `loop_seam_ratio <= 0.08` (loops), plus MCP `craft_audit_vfx` / `craft_auto_repair` (4-stage numeric VFX repair).

| # | Defect Symptom | Root Cause | Exact `vsvfx/1` Fix |
| :-: | :--- | :--- | :--- |
| 1 | Edge clipping | Radius/reach exceeds `64 px` cell | Lower `radius_px <= 18` / `flash <= 11` so `clip_ok == true` |
| 2 | Muddied semi-alpha | Soft linear opacity blends dirty midtones | Set `fade_mode: "bayer4"` or `"shrink"` |
| 3 | Erased dark ink | Bayer before outline plugs holes | Rely on pre-dither exterior outline (`outline_px >= 1`) |
| 4 | Loop blink / seam pop | Loop hits `0` at `t = period` | Set `loop: true`, `loop_period_s >= 0.05`, check `loop_seam_ratio <= 0.08` |
| 5 | Mechanical flat timing | Constant-velocity linear expansion | Use `ease`: `outExpo`/`outQuart` (burst), `inBack` (dash), `outBounce` (pickup) |
| 6 | Unpaletted ramp banding | Ad-hoc hex stops collapse in Oklab | Bind `ramp_preset` from `25` `VFX_RAMPS`; set `palette_id: null` for true hue |
| 7 | No anticipation telegraph | Instant full climax | Add `act.windup_s > 0` before `release_s` (one-shots only) |
| 8 | Weightless impact | Climax lacks flash/freeze/kick | Add `act.hits[]` (`hit_flash_s`, `hitstop_s`, `camera_kick_px`) |
| 9 | Low mid-bg readability | Weak contrast / missing ink | Pick high L-span `ramp_preset`, `outline_px: 1`, behind-ink `glow_k: 0.35..0.70` |
| 10 | 1px speck strobing | Random Bayer toggle on tiny specks | Keep `fade_mode: "bayer4"` (stable `(pi & 3, (pi >> 2) & 3)`) |
| 11 | Premature core collapse | Double-shrunk short flash | Use single-pass `fade_mode: "shrink"` without stacked scale decay |
| 12 | Dark alpha halo on PNG | Premultiplied glow fringes | Export via `export-spritesheet` (straight-alpha) + `NEAREST` `CanvasTexture` |
| 13 | GIF dithering speckle | Error diffusion after upscale | Render via `author-check --gif` (`1x` `FASTOCTREE` + `Dither.NONE` -> `4x NEAREST`) |
| 14 | Ground glow over units | Additive glow drawn above unit ink | Put ground kinds on `z_layer: "ground"` (renders on `_fx_under_glow_rid`) |
| 15 | Stuck looping aura | Loop lacks stop or mixes `act` | Omit `act` on loops; stop via `unit.stop_vfx_tree(id, fade_out_s)` |
