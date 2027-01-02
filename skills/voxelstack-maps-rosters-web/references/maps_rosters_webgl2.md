# Maps, Rosters, WebGL2 Track B & Exporters Reference

Back to [SKILL.md](../SKILL.md).

## 1. Deterministic RTS Maps (`vsmap/1`, Q22.10)

Implemented in `engine/map_builder.py` (pure stdlib + NumPy).

### Schema Fields
`schema` (`"vsmap/1"`), `name`, `biome`, `players`, `seed`, `grid_w`, `grid_d`, `cell_size_q10` (default `8192` = `8.0 vox`), `water_level_q10`, `heights_q10_bytes`, `heights_q10_i32_zlib_b64`, `splat_size`, `splat_rgba8_bytes`, `splat_rgba8_zlib_b64`, `biome_colors`, `lighting`, `nav_spec`, `spawns`, `platforms`, `props`.

- **Quantization**: `Q10_SCALE = 1024` (`1024 = 1.0 vox`), little-endian `<i4`, exact half-away-from-zero (`float_to_q10`) matching GDScript `int(round(x * 1024.0))`.
- **Vertex vs dual-cell stride**: height grid is `grid_w × grid_d` (odd `33..513` in generator); dual nav cells are `(grid_w - 1) × (grid_d - 1)`.
- **RFC-1950 bounds**: `rfc1950_max_zlib_bytes(n)` and `rfc1950_max_b64_len(n)` cap compressed and Base64 payload sizes before bounded `zlib.decompressobj().decompress(comp, expected_bytes + 1)`.
- **5 Biomes**: `temperate`, `desert` (alias `arid`), `arctic`, `archipelago`, `urban_ruins` (alias `urban`).
- **Default `nav_spec`** (5 map-specific keys): `slope_tan2_q20` (`249438`), `pier_block_local_x` (`[[0, 28], [68, 96]]`), `water_block_q10` (`1024`), `sun_az_bam` (`3584`), `sun_tan_el_q10` (`1547`).
- **Validation output** (`validate_rts_map`): `ok`, `schema`, `name`, `biome`, `players`, `grid_w`, `grid_d`, `dual_cells`, `platform_count`, `symmetry_mae_vox`, `build_area_parity_pct`, `q10_fim_parity_pct`, `errors`, `warnings`.
- **2D Aesthetic Contrast (`engine/aesthetic_qa.py`, Studio Repo Only)**: reuses `BIOME_CONFIGS[b]["colors"]["c0"]`/`["c1"]` directly for 2D Track B (`VoxelTerrainCanvas2D`) sRGB ground contrast (`weighted_de >= 0.12`, `p25_de >= 0.06`). Do not assume parity with 3D Path B (`terrain_pixel.gdshader`), which writes linear unshaded `ALBEDO`.

### CLI Flags (exact)
- `python3 cli.py generate-map --biome <name> --players 2 --seed 42 --name <id> --grid 129 --cell-size 8.0 --splat-size 128 --out <file> --json`
- `python3 cli.py validate-map <map_file> --json`
- `python3 cli.py export-tileset --biome <name> --mode wang16|blob47 --tile-vox 16 --floors 2 --elev-deg 42.8 --angles 1|4 --maps normal,depth,ao --seed 42 --godot-res-dir <res> --name <id> --out <dir>`
- `python3 cli.py export-map-2d <map_file> --mode wang16|blob47 --tile-vox 16 --floors 2 --elev-deg 42.8 --seed 42 --godot-res-dir <res> --out <dir>`
- `python3 cli.py export-terrain-2d <map_file> --out <dir> --yaw-deg <f> --pitch-deg <f> --pixel-scale <f> --state-json <file> --godot-res-dir <res> --scripts-res-dir res:// --no-bundle-scripts`

## 2. Faction Roster Builder (`vsroster/1`) & Dual-Atlas LRU Budget

Implemented in `engine/roster_builder.py` (exact 1:1 mirror of `VoxelAtlasLRU.gd` + `VoxelWorldBatch3D.gd`).

| Constant | Value | Meaning |
| :--- | :---: | :--- |
| `SUPER_BLOCK_SIZE` | `512` | Square super-block texture size (px) |
| `GUTTER_PX` | `1` | Per-cell atlas border (`MAX_ATLAS_CELL_INNER_PX = 254`) |
| `SLAB_TIERS` | `(32, 64, 96, 128, 192, 256)` | Cell tier sizes (px) |
| `MAX_IMPOSTOR_SUPER_BLOCKS` | `64` | 4 pages × 16 SB (`IMPOSTOR_BYTES_PER_SB = 512*512*8`) |
| `MAX_SHADOW_SUPER_BLOCKS` | `16` | 1 page × 16 SB (`max_pages = 1`, `SHADOW_BYTES_PER_SB = 512*512*1`) |
| RTS live gate target | `Shadow SB <= 13/16` | Verified 3-FFA steady headroom (`14/64` Impostor, `12/16` Shadow) |
| `MIN_RIVAL_OKLAB_DE` | `0.18` | Minimum rival faction color separation |
| `MIN_TEAM_MASK_RATIO` | `0.01` | Minimum faction team-mask coverage per unit |
| `MAX_VRAM_BYTES_1V1` / `3FFA` | `64 MiB` / `96 MiB` | Matchup VRAM caps |

- **Budget modes**: engine accepts `auto`, `all_facings`, `match_partitioned` (`auto` chooses `match_partitioned` when `len(units) > 24` or `len(factions) >= 3 and len(units) > 16`). REST `/api/v2/roster/build` defaults to `match_partitioned` and accepts `global` (mapped to `all_facings`).
- **Artifacts**: incremental SHA-256 `.vsroster_cache.json`, `roster_report.json`, and `match_manifests/` (`vsmatchmanifest/1`).
- **CLI**: `python3 cli.py build-roster <manifest> --out <dir> --force --json`

## 3. Live WebGL2 Track B Editor & PWA Shell

Implemented in `frontend/modules/track_b_editor_gl.js` (ES module, Node-importable) and `frontend/modules/tab_map_roster.js`.

### 7 GLSL ES 3.00 (`#version 300 es`) Textures
| Unit | Uniform | Format | Contents |
| :---: | :--- | :--- | :--- |
| 0 | `heights_wet_tex` | `RG32F` | `R = height_vox`, `G = wet (0/1)` |
| 1 | `splat_tex` | `RGBA8` | `R = c0`, `G = c1`, `B = road`, `A = cliff` |
| 2 | `scorch_tex` | `R8` | Scorch marks `[0..1]` |
| 3 | `fow_tex` | `R8` | Fog-of-war: `0 = SHROUD`, `128 = EXPLORED`, `255 = VISIBLE` |
| 4 | `tread_tex` | `R8` | 2-bit packed vehicle tread marks |
| 5 | `pyr_l1_tex` | `R32F` | P1 L1 `8×8` conservative max height (`PYR_B1 = 8`) |
| 6 | `pyr_l2_tex` | `R32F` | P1 L2 `32×32` conservative max height (`PYR_B2 = 4` L1 blocks) |

### Key Constants & Behavior
- **Limits**: `MAX_MARCH_STEPS = 512`, `MAX_POINT_LIGHTS = 16`, `MAX_TACTICAL_RINGS = 16`, `MAX_CRATERS = 64`, `MAX_UNITS = 128`, `PYR_MARGIN = 0.05`, `NO_WATER_Z = -900.0`.
- **Tools**: terrain sculpt brushes `raise`, `lower`, `smooth`, `flatten`, `road`, `crater` (with BFS flood & wet clearing), plus editor modes `orbit`, `prop`, `light`.
- **Undo/Redo**: `MAX_UNDO_STEPS = 20` with full pyramid rebuild and `u_z_min`/`u_z_max` refresh.
- **RFC-1950 Transport**: `zlibCompressRfc1950` / `zlibDecompressRfc1950` use concurrent write/read draining (Web Streams `CompressionStream("deflate")` in browser, `node:zlib` in Node) to avoid deadlocks above 64 KB; `bytesToBase64Chunked` uses `BASE64_CHUNK_BYTES = 16384`.
- **`tab_map_roster.js`**: connects left map/2D/`vst2d/1` panel (enforcing 256 KB limit on imported `vst2d/1` JSON, `yaw_deg`, `pitch_deg` in `15..80`, `pixel_scale` in `1.0..8.0`) and right Dual-Atlas SB gauge + roster builder + `sim/probe` panel.
- **Service Worker (`frontend/sw.js`)**: `CACHE_NAME = "voxelstack-shell-v286"` (`?v=286`), `32` `SHELL_URLS`, network-first, bypasses non-`GET`, cross-origin, and `/api/`.
- **Web Studio UI Shell (`frontend/`)**: Topbar workspace switcher (`Craft`, `World & Track B`, `Export & QA`), Unified Telemetry Bar, `Ctrl+K` command palette, `data-theme` light/dark toggle, Tactical Lab (`u_searchlights[4]` drag targets, `vpl_light_steps`, `WAVE_SONIC`/`WAVE_LASER`), and pure client-side `vssyncforensics/1` Lockstep Diff Viewer (`diffLockstepTraces`).

### `v1.6.4` Water Lab, Turning Wake Parity & `vst2d/1` Validator
- **`track_b_editor_gl.js` water parity**: mirrors `VoxelTerrainCanvas2D`'s 6-layer pixel water (`water_layers_mask` bitfield `0..63`, `water_quantize_levels` `0..16`, `wake_trail_budget` `20..128`) and curved sailed-path wakes via `validateWaterState(raw)`, `computeWaterWaveOffset(wx, wy, timeSec, amp)`, `rankWaterWakeSources(sources, camCenterXY, maxSlots, reservedSlots)`, `registerWaterWakeSource(id, worldXY, dirXY, speed, halfLen, halfW, reserved)`, `unregisterWaterWakeSource(id)`, `stepWaterWakes(dt)`, and `demoWakeEnabled`.
- **Lazy WebGL2 wake LUT & A/B wipe**: allocates a WebGL2 core `128×8 RGBA16F` (`8,192 B`) wake trail texture only when wake sources are active (`0 B` idle); `u_water_wipe_x` drives the live split-screen A/B comparison preview.
- **`tab_map_roster.js` Water Lab controls**: `Enhanced Water`, `Pixel Stepping (0–16)`, `Trail Budget (20–128)`, `Demo Turning Wake`, and `Wipe A/B (0–100)`.
- **Python `vst2d/1` validator parity**: `engine/tileset_exporter.py` exposes `validate_vst2d_water(raw_water)` matching `validateWaterState` and `VoxelTerrainCanvas2D`'s `WATER_STATE_KEYS`.
- **MIT attribution**: `v1.6.4` water layering, wave buoyancy, and sailed-path wake mechanics are cleanly reimplemented in pure JS/GLSL/Python with inspiration from `dominonotesexpert/pixel-summer-harbor` (MIT) and `Cozywater 0.3.3` (`floater.ts`, `wakeState.ts`, MIT).

### `v1.6.5` Track B Air Field, Interactive Grass & Foliage/Air Lab
- **`track_b_editor_gl.js` air-field & grass parity (`0 B` extra VRAM)**: mirrors `VoxelTerrainCanvas2D`'s uniform-only air field (`AIR_MAX_ROTORS = 4`, `AIR_MAX_BLASTS = 8`, `AIR_BLAST_MAX_AGE_SEC = 8.0`, `AIR_BLAST_MIN_ENV = 0.01`, `14` GLSL ES 3.00 uniforms, reuses `splat_tex` & `tread_tex` -> `249,418 B` unchanged on `129×129`) via `DEFAULT_FOLIAGE_STATE`, `validateFoliageState(raw)`, `computeRotorGroundEffect(altVox, geHeightVox)`, `evalAirForceXY(state, wx, wy, timeSec, phaseSeed)`, `registerRotorDownwashSource(...)`, `unregisterRotorDownwashSource(id)`, `triggerBlastShockwave(...)`, `stepAirField(dt)`, `clearAirField()`, `getAirFieldStats()`, and `setRotorDemoEnabled(enabled)` (smoothly orbits `"__demo_rotor"`, cleaned up on disable/`dispose()`).
- **Live crater shockwaves**: interactive `crater` brush strokes call `triggerBlastShockwave()`; static `replayCraters()` never emits shockwaves. Optional `vst2d/1` `"foliage"` (7 keys) is omitted when default and atomically validated on import.
- **`tab_map_roster.js` Foliage & Air Lab controls**: `Interactive Grass` (`#v153-trackb-grass-enh`), `Wind Dir` (`#v153-trackb-wind-dir`), `Wind` (`#v153-trackb-wind-str`), and `Test Rotor Hover` (`#v153-trackb-rotor-demo`; auto-enables `Interactive Grass`), bidirectionally synced across Load/Download/Export/Reset.
- **Python `vst2d/1` validator parity**: `engine/tileset_exporter.py` exposes `validate_vst2d_foliage(raw_foliage)` matching `validateFoliageState` and `VoxelTerrainCanvas2D`'s `FOLIAGE_STATE_KEYS`.
- **MIT attribution**: `v1.6.5` air-field dynamics, flexible-prop springs, coupled rotorcraft kinematics, and ramp-quantized FX rings are cleanly reimplemented in pure JS/GLSL/Python with inspiration from `danielwh2/ply2d` (`stepFlexibleProps`, `stepRotorcraftCoupled`, `auditKinematics`, `FxBuffer`, MIT).

### `v1.6.6` JS Motion Library, Canvas2D FX Helpers & Zero-Uniform Brush Parting
- **`runtime/sprite_stack_runtime.js` parity (`0` new JS files -> exact `22` JS files):** exports `SecondOrderScalar`, `SecondOrderVec2`, `DistanceGait2D`, `TurretController2D` (unwrapped `±180°` continuous radians), `RotorBlurState`, `ChainBody2D` (`TOPOLOGY_TRAILING` anti-flip + `TOPOLOGY_TETHERED` Verlet & `pinTail`), `BallisticHopBody2D` (debris tumble & volume preservation), `OrganicWave2D`, `OrbitPath2D`, `Actuator2D`, and `SignalBeacon2D`; extends `normalizeMotionSpec()`, `evaluatePartMotion()`, and `resolvePartHierarchyTransforms()` for `"scan_pause"` (`pause_sec`) & `"piston"` (`stroke_px`, `zOffsetPx`); adds pixel-snapped Canvas2D FX helpers `drawRotorBlurDisc2D(ctx, cx, cy, radiusPx, blurAlpha, angleRad, opts)` and `drawSignalArc2D(ctx, cx, cy, dirRad, radiusPx, arcSpreadRad, alpha, color)`.
- **`track_b_editor_gl.js` brush parting (`+0` uniforms, `+0 B` VRAM = `249,418 B`):** extends `registerRotorDownwashSource(id, worldXY, altVox, strength, radiusVox = 42.0, geHeightVox = 28.0, flutterAmp = 0.22)` and adds `registerBrushPartingSource(id, worldX, worldY, radiusVox = 10.0, strength = 2.4)` packing `flutterAmp = 0.0` into the existing unused `.w` slot of `u_rotor_rad_ge_ph[4]` for time-invariant temporary grass/bush parting matching `VoxelTerrainCanvas2D`.
- **MIT attribution**: `v1.6.6` motion exports match `SpriteStackMotion2D.gd` (`Xerako/2DSecondOrderDynamics`, `loktar00/sprite-stack-animation`, `loktar00/sprite-stack-engine`, `n00begon/godot-2d-tank-tracks`, `vi4hu/godot-procedural-recoil`, `paperjack93/GodotNothkeBlur`, `AryanRajMaurya/fighter-fly`, `bzdghf/godot-spider`, `GDQuest/godot-visual-effects`, and `ChassisSpringODE.gd` 2D port).

### `v1.6.7` Declarative Pixel VFX (`vsvfx/1`) JS Runtime & Track B Integration
- **`runtime/sprite_stack_runtime.js` (`0` new JS files -> exact `22` JS files):** exports `BUILTIN_PALETTES` (`144` hex stops), `BUILTIN_VFX_PRESETS` (6 presets), `mulberry32Step` (bit-exact with Python & Godot), `getVfxPreset`, `validateVfxTree`, `compileVfxTree` (Oklab ramp lock + explicit `degraded`/`schema_notes`), `evalVfxEnvelope`, `VfxTreePlayer2D`, and `drawVfxTree2D(ctx, player, cx, cy, pixelScale = 2, zFilter = "all")`.
- **`frontend/modules/track_b_editor_gl.js` (`sw.js v286`):** imports via Node+browser-safe relative `import { compileVfxTree } from "../../runtime/sprite_stack_runtime.js?v=286";` and exposes `playVfxTree(specOrPreset, worldXY)` routing `shockwave` -> `triggerBlastShockwave()` and `light_pulse` -> transient `pointLights` (`249,418 B` VRAM, `+0` uniforms).
- **Apache-2.0 clean-room inspiration:** `vsvfx/1` declarative schema, 5-stage temporal envelope, and explicit `degraded`/`schema_notes` verification reporting are inspired by `OpenDCAI/GameFactory-3A` (Apache-2.0 — zero copied code or extra deps).

### `v1.6.8` PixelFX Craft JS/Canvas2D Parity (`v286`, `0` New JS)
- **`runtime/sprite_stack_runtime.js` parity (`22` JS files exact, `+0` deps):** exports `VFX_RAMPS` (`25`), integer half-up `fitRamp(ramp, n)`, `VFX_EXTENDED_PRESETS` (`18`: `9` loops + `9` one-shots), `ALL_VFX_PRESETS` (`24`; `BUILTIN_VFX_PRESETS` stays `6`), `getAllVfxPresetNames()`, `VFX_FADE_MODES`, `VFX_EASE_MODES`, `BAYER4`, `bayer4Keep(px, py, alpha)`, `evalVfxEase(mode, t)`, floor-based `vfxCycle(t, periodS)`, 2-octave pure-float64 `vfxLoopNoise(px, py, phase, seed)`, `transformLocalXY()`, and `transformLocalAngle()`.
- **`VfxTreePlayer2D` & behind-ink `"lighter"` glow in `drawVfxTree2D`:** adds monotonic `_elapsed`, anti-blink loops, `stop()`, `isLooping()`, `isStopping()`, canonical `act_hit` events (superseding `game_feel`, hard-rejected with `loop: true`), pre-dither 4-edge exterior outline for `fade_mode === "bayer4"`, stable `(pi & 3, (pi >> 2) & 3)` on `1×1` specks, single-pass half-up `"shrink"`, and per-z-layer isolated `"lighter"` additive glow strictly behind crisp outlined primitives (preserving `{ saved: 1, restored: 1 }` when `glow_k == 0`).
- **`TrackBEditorState.playVfxTree` (`track_b_editor_gl.js`):** resolves all `24` presets via `compileVfxTree()`, clamps transient `light_pulse` `ttl` to a finite duration even for `loop: true` (prevents leaking `MAX_POINT_LIGHTS = 16`), and returns read-only `act_summary: { hit_count, peak_kick_px, duration_s }` (`249,418 B` VRAM, `+0` GLSL uniforms).
- **MIT attribution:** `v1.6.8` PixelFX craft JS/Canvas2D parity features are clean-room reimplementations inspired by `patch-gg/pixelfx` (MIT — zero copied code or extra deps).

## 4. Bidirectional `.aseprite` Bridge

Implemented in `engine/aseprite_importer.py` (pure Python `struct + zlib + numpy`).

- Binary header magic `0xA5E0` (128 B), frame magic `0xF1FA` (16 B), chunks `0x2004` Layer, `0x2005` Cel (Raw/Linked/Compressed), `0x2018` Tags (frame-0 `clips` source of truth), `0x2019` / `0x0004` / `0x0011` Palette, `0x2020` User Data.
- **Layer contract per part group**: `color`, `@emissive` (`@em`), `@team` (`@team_mask`), `@material` (`@mat`), optional `@pivot`.
- **Reorder-proof `@meta` layer**: hidden layer storing `0x2020` JSON scanned by name regardless of layer index; preserves sockets, clips, `pivot'_p = pivot_meta + (origin_canvas_i - [x'_0, y'_0, z'_0])`, and **`ao_baked`** (Zero-AO² guard: sets `eff_ao = 0.0` on re-import when `ao_baked` is `true`).
- **CLI**:
  - `python3 cli.py export-aseprite <vsvox_file> --out <file.aseprite>` (short flag `-o`)
  - `python3 cli.py import-slices <input> --out <dir> --asset-id <id> --part-id base_hull --slice-size <n> --frames <n> --z-order bottom-to-top|top-to-bottom --clips-json <f> --sockets-json <f> --ao-strength <f> --normal-sigma 0.85 --canonical-dz <f> --elev <f> --precompute-df on|off|auto --watch --watch-once`

## 5. Single-File HTML Exporter & `window.VoxelViewer`

Implemented in `engine/html_exporter.py` (zero-CORS classic IIFE `<script>` safe when opened directly from disk without a server).

- **Modes**: `webgl2` (embeds `voxel_dda.glsl`, `voxel_impostor.glsl`, `voxel_post.glsl`, runtime modules, and 10 extracted symbols from `runtime/sprite_stack_runtime.js`) and `canvas2d` (compact <= 254-color palette Span-RLE turntable).
- **Moods** (both modes): `studio`, `noon`, `dusk`, `desert-haze`, `cyber-night` (`"night"` aliases `"cyber-night"`).
- **CLI**: `python3 cli.py export-single-html <vsvox_file> --out <viewer.html> --title <str> --mode webgl2|canvas2d --steps 48 --view-mode final|sprite_stack|normals|volume_ao|wipe --presenter nearest|sharp_bilinear|integer|crt_subtle`

### `window.VoxelViewer` API
| Method | Modes | Behavior |
| :--- | :--- | :--- |
| `setClip(clipId)` | `webgl2`, `canvas2d` | Switches active clip if present, resets `clipTime = 0`, resumes playback |
| `seek(timeSec)` | `webgl2`, `canvas2d` | Seeks to `max(0, timeSec)` and pauses |
| `setMood(moodName)` | `webgl2`, `canvas2d` | Applies lighting mood (`"night"` -> `"cyber-night"`, fallback `"noon"`) |
| `setCursorLight(enabled, x, y, color, intensity)` | `webgl2`, `canvas2d` | Toggles dynamic cursor/rim light |
| `dispose()` | `webgl2`, `canvas2d` | Cancels `requestAnimationFrame`, removes listeners, frees GL renderer |
| `getMetrics()` | `webgl2`, `canvas2d` | Returns `assetId`, `clips`, `activeClip`, `clipTime`, `mood`, `partCount`, `fps`, `cursorLight` (+ `paused`, `dustPreview`, `muzzleFlash` in `webgl2`; `mode`, `cachedAngles`, `turntableSteps`, `cacheHits`, `cacheMisses`, `spanCount` in `canvas2d`) |
| `setViewMode(mode, opts)` | `webgl2`, `canvas2d` | Switches view mode (`final`, `sprite_stack`/`stack`, `normals`, `volume_ao`/`ao`, `wipe`/`diagonal_wipe`; `canvas2d` supports `final` & `sprite_stack`). Optional `opts`: `{ stackGap, wipeOffset }` (`stackGap` clamped `0..0.75`) |
| `setPlaying(playing)` | `webgl2` only | Toggles playback state |
| `triggerFire()` | `webgl2` only | Triggers recoil curve + muzzle flash |
| `setDustPreview(enabled)` | `webgl2` only | Toggles tilt/dust preview |

`postMessage` protocol: send `{ type: "voxel-viewer:command", action, value, requestId, ... }` (supports `setViewMode` with `value` and optional `opts`) to receive `{ type: "voxel-viewer:state", requestId, metrics }`.

### `v1.6.2` WebGL2 `D24 Depth-Bucket`, `SPRITE STACK` & Pitfalls (`G4`)

- **Deterministic `D24 Depth-Bucket` (`runtime/voxel_gl_runtime.js`):** Opt-in via `depthBuckets: true` (`depthSlots` clamped `2..256`, default `64` when enabled; `1` when disabled). Computes order-independent `stableSlot` via `computeStableDepthSlot(entityKey, partKey, totalSlots)` and stable `entityId` via `computeStableEntityId(entityKey)` (FNV-1a 32-bit, independent of array index `ei`). Packs `entityId + stableSlot * 256.0` into `aInstMeta.x` (`LIVE_OBB`) and `stableSlot` into `aInstMeta.w` (`IMPOSTOR`), applying `computeD24BucketDepth(rawDepth, slot, totalSlots)` for `G4` `0 px` draw-order invariance on coplanar overlapping instances.
- **Live `SPRITE STACK` (`marchStack`) & Diagonal Wipe (`runtime/shaders/voxel_dda.glsl`, `voxel_post.glsl`):** `uViewMode` (`0=final`, `1=sprite_stack`, `2=normals`, `3=volume_ao`, `4=wipe`), `uStackGap` (default `0.38`), `uWipeOffset`. `marchStack` handles `6-DOF` rays (`dG.z >= 0`, horizontal `|dG.z| < 1e-5`, cutaway `cell.x == 0`), splits `wipe` into 4 bands (`FINAL | SPRITE STACK | NORMALS | VOLUME AO`), disables outlines on modes `1..3` (and masks `wipe` outlines to `FINAL` so `1 px` air gaps stay clean), and quantizes composite wipe seams to art-pixel UV centers with bloom suppressed over `NORMALS`/`VOLUME AO`.
- **Headless WebGL2 / SwiftShader `gl.finish()` readback pitfall:** Before pixel readbacks (`readPixels`, canvas screenshots, or `G4` parity checks) in headless Chromium/SwiftShader, issue `gl.finish()` after `renderFrame()` and read back within the same frame/tick (or with `preserveDrawingBuffer: true`); otherwise asynchronous tiling returns stale or zeroed pixels even when shaders compiled cleanly.

### `v1.7.0` WebGL2 & Canvas2D `PixelPresenter2D` (`--presenter`)
- **`runtime/shaders/voxel_post.glsl` (`DISPLAY_COMPOSITE_FRAG`):** adds `uPresenterMode` (`0=nearest`, `1=sharp_bilinear`, `2=integer`, `3=crt_subtle`), `uDisplaySize`, and `uCrtStrength` (`+16 B`, `0` extra samplers). Mode `0` runs verbatim; modes `1..3` compute the letterboxed present rect with `floor(x + 0.5)` and manual 4-tap `texelFetch` with analytic `fw` (zero `fwidth`/`dFdx`/`dFdy`) and anti-Moiré CRT scanlines with zero barrel curvature.
- **`runtime/voxel_gl_runtime.js` (`0` new JS files):** inline `export function` helpers `computePresentRect(srcW, srcH, dispW, dispH, mode)` and `screenToGamePx(sx, sy, srcW, srcH, dispW, dispH, mode)`, plus optional `opts.presenterMode` (`0..3`) and `opts.artSize` (`[w, h] | null`).
- **Canvas2D HTML & REST validation:** `export-single-html --presenter` supports both WebGL2 and zero-WebGL Canvas2D (`< 45 KB`); `POST /api/v2/export/single-html` validates `presenter` against `{"nearest", "sharp_bilinear", "integer", "crt_subtle"}` and returns HTTP `400` on invalid values.

## 6. Lessons (Failure -> Guard -> Gate)

| Failure Mode | Guard | Gate |
| :--- | :--- | :--- |
| Unloaded-editor `vst2d/1` Load followed by UI toggle wipes loaded `foliage` / `wind_vec_xy` | Sync `editor.state` in the unloaded `else` branch; bind `change` alongside `input` and fall back to `readWindVecFromControls()` when `loadedTrackBFoliage` is null | `test_v160` + Chrome UI |
| Static `replayCraters()` spawns spurious shockwaves on reload/undo | Emit `triggerBlastShockwave()` only on live interactive `crater` brush strokes | `G31` / `test_v165_foliage_editor.mjs` |
| Grass/air textures pushing Track B over `256 KB` VRAM cap | Uniform-only air arrays (`4` rotors, `8` blasts) + reuse `splat_tex`/`tread_tex` (`+0 B` VRAM, `249,418 B`) | `G31-VK` + WebGL2 |
| Ground-unit brush parting causes fan-like rotor flutter or adds uniforms | Pack `flutterAmp = 0.0` into existing unused `.w` slot of `u_rotor_rad_ge_ph[4]` (`0.22` default for rotors; `+0` uniforms / `+0 B` VRAM) | `G32-CPU` / `test_v166_motion_runtime.mjs` |
| Root-relative `/runtime/...` import crashes Node ESM tests | Import via relative `../../runtime/sprite_stack_runtime.js?v=286` and update `sw.js` `voxelstack-shell-v286` (`SHELL_URLS == 32`) + cache-contract tests atomically | `test_v167_vfx_runtime.mjs` / `test_v171_studio_ui_ux.py` |
