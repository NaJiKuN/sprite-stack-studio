---
name: voxelstack-maps-rosters-web
description: >-
  Deterministic RTS map generation (vsmap/1 Q22.10, generate-map, validate-map),
  faction roster budgets (vsroster/1, build-roster), FastAPI /api/v2/ routers and
  security limits, live WebGL2 Track B terrain editor (track_b_editor_gl.js),
  Web Studio UI (sw.js v286, Tactical Lab, Forensics Diff, PixelPresenter2D),
  bidirectional .aseprite bridge (export-aseprite, import-slices), and single-file
  HTML viewer (export-single-html, window.VoxelViewer) in VoxelStack Studio.
  Do NOT use for generic FastAPI, WebGL2, or web-app projects outside VoxelStack Studio.
---

# VoxelStack Maps, Rosters, WebGL2 & REST API v2

Covers the Python/Web toolchain in **Studio Repo** context (`cli.py`, `server_routers/`, `engine/`, `frontend/`). Produced `.vsmap.json`, `.vsroster_cache.json`, `roster_report.json`, `.aseprite`, and `vst2d/1` bundles are consumed inside an **Exported Godot Project** without requiring `cli.py` at runtime.

## 1. Deterministic Maps (`vsmap/1` Q22.10) & Faction Rosters (`vsroster/1`)

- **RTS map generation & validation** (`engine/map_builder.py`):
  - Fixed-point `<i4` Q22.10 heights (`1024 = 1.0 vox`, half-away-from-zero rounding matching GDScript `round()`), RFC-1950 zlib + Base64 payloads, and 5 biomes: `temperate`, `desert` (alias `arid`), `arctic`, `archipelago`, `urban_ruins` (alias `urban`).
  - `python3 cli.py generate-map --biome temperate --players 2 --seed 42 --grid 129 --cell-size 8.0 --splat-size 128 --out map.vsmap.json --json`
  - `python3 cli.py validate-map map.vsmap.json --json` — integer `Q10-FIM` 2-layer validator checking `symmetry_mae_vox`, `build_area_parity_pct`, and `q10_fim_parity_pct`.
- **Batch faction roster & Dual-Atlas SB budgets** (`engine/roster_builder.py`):
  - Hard Dual-Atlas caps mirror `VoxelAtlasLRU.gd`: **Impostor `<= 64 SB`** (4 pages × 16 SB) and **Shadow `<= 16 SB`** (`max_pages = 1`). Verified 3-FFA live RTS gate target: **`Shadow SB <= 13/16`**.
  - Default API/large-roster partitioning uses `budget_mode="match_partitioned"`; enforces `MIN_RIVAL_OKLAB_DE = 0.18` and `MIN_TEAM_MASK_RATIO = 0.01`, incremental SHA-256 cache `.vsroster_cache.json`, and `roster_report.json`.
  - `python3 cli.py build-roster roster.vsroster.json --out out_dir --json` (optional `--force`).

## 2. REST API `/api/v2/` Map & Security Invariants

All 20 `/api/v2/` routes live in three isolated routers (zero circular imports from `server.py`):

| Router | Count | Responsibility |
| :--- | :---: | :--- |
| `server_routers/csg_ref.py` | 7 | `vscsg/2` build, `vsply/1` build, ref refine, look-round audit, `validate-asset`, `llm/author-check` (`biome`, `auto_repair`), `GET /api/v2/doc-route/{topic}` (`21` topics) |
| `server_routers/maps_roster.py` | 8 | `vsmap/1` generate/validate/load/props, `export-2d` & `export-canvas2d`, `roster/build`, `sim/probe` |
| `server_routers/spritesheet.py` | 5 | Spritesheet (`hd_subpixel_2x`), Path A (`hd_subpixel_2x`), `.aseprite`, single-HTML (`presenter`, `view_mode`), and tileset (`wang16`/`blob47`) exporters |

Key `server_routers/security.py` invariants:
- **16 MiB streaming cap (`HTTP 413`)** on JSON/form and `GET /api/v2/maps/load`; **64 MiB** multipart upload cap (`max_fields = 64`, `max_files = 16`, `close_uploads()` cleanup).
- **Strict path traversal & numeric validation:** rejects NUL/`..`/backslashes (`HTTP 400`), workspace escapes (`HTTP 403`), and `NaN`/`Infinity`/booleans (`HTTP 400`).

## 3. Web Studio (`sw.js v286`) & Live WebGL2 Track B Editor

- **Web Studio Shell (`frontend/`, exact `22` JS files, `0` external frameworks):**
  - Topbar workspace switcher (`Craft`, `World & Track B`, `Export & QA`) with **Unified Telemetry Bar** (DC / VRAM / FPS / active shader mode), **`Ctrl+K` Command Palette** (`cmdk`), light/dark `data-theme` switching, `PixelPresenter2D` selector, `ViewMode` diagnostic switcher, and client-side **`vssyncforensics/1` Lockstep Diff Viewer** (`diffLockstepTraces`).
  - `frontend/sw.js` caches **`32` `SHELL_URLS`** under **`voxelstack-shell-v286`** (`?v=286`, network-first, never caches `/api/`).
- **`frontend/modules/track_b_editor_gl.js`** (Node-importable) mirrors `VoxelTerrainCanvas2D.gd` with **7 GLSL ES 3.00 textures** (`heights_wet_tex`, `splat_tex`, `scorch_tex`, `fow_tex`, `tread_tex`, `pyr_l1_tex`, `pyr_l2_tex`), **`MAX_UNDO_STEPS = 20`**, RFC-1950 concurrent-drain zlib + chunked Base64, Water Lab, Foliage/Air Lab, and **Tactical Lab** (`u_searchlights[4]` drag targets, `vpl_light_steps`, `WAVE_SONIC`/`WAVE_LASER`, `playVfxTree`).

## 4. Bidirectional `.aseprite` Bridge & Single-File HTML Viewer

- **Native `.aseprite` bridge (`engine/aseprite_importer.py`):** preserves `color`, `@emissive`, `@team`, `@material`, `@pivot`, and reorder-proof hidden `@meta` (`ao_baked` Zero-AO² guard).
  - `python3 cli.py export-aseprite unit.vsvox --out unit.aseprite`
  - `python3 cli.py import-slices unit.aseprite --out out_dir --z-order bottom-to-top` (`--watch` / `--watch-once`, `--precompute-df on`).
- **Single-file standalone HTML (`engine/html_exporter.py`):** zero-CORS offline viewer (`--mode webgl2` or `< 45 KB` `--mode canvas2d`) with 4-mode `PixelPresenter2D` (`--presenter nearest|sharp_bilinear|integer|crt_subtle`) and 5 `ViewMode`s (`--view-mode final|sprite_stack|normals|volume_ao|wipe`).
  - `python3 cli.py export-single-html unit.vsvox --out viewer.html --mode webgl2 --steps 48 --presenter sharp_bilinear`
  - Exposes **`window.VoxelViewer`** (`setClip`, `seek`, `setMood`, `setViewMode`, `setCursorLight`, `dispose`, `getMetrics`) + `voxel-viewer:command` `postMessage` bridge.

## 5. Related 2D Export & Doc Commands

- `python3 cli.py export-tileset --biome temperate --mode wang16 --tile-vox 16 --floors 2 --out out_dir`
- `python3 cli.py export-map-2d map.vsmap.json --mode wang16 --tile-vox 16 --floors 2 --out out_dir`
- `python3 cli.py export-terrain-2d map.vsmap.json --out out_dir --yaw-deg 35 --pitch-deg 42.8 --pixel-scale 2.0`
- `python3 cli.py doc-route map --schema-json` (also `roster`, `aseprite`, `tileset`, `terrain2d`, `tactical2d`, `presenter`, `forensics`, `skills`).

## References & Self-Check

- [REST API v2 & Security Reference](./references/rest_api_v2.md) — complete 20-endpoint table and `security.py` invariants.
- [Maps, Rosters, WebGL2 & Exporters Reference](./references/maps_rosters_webgl2.md) — `vsmap/1`, `vsroster/1`, `track_b_editor_gl.js` (`v286`), Tactical Lab, Forensics Diff, `.aseprite`, `D24 Depth-Bucket`, and `PixelPresenter2D`.
- **Self-Check:** `validate-map` `"ok": true` · `Shadow SB <= 13/16` · `frontend/sw.js` at **`voxelstack-shell-v286`** (`32` `SHELL_URLS`) · `node --check` clean on `22/22` JS files · `GET /api/v2/doc-route/{topic}` returns `HTTP 200` for all `21` topics.
