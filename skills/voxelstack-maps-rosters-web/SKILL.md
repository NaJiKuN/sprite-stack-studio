---
name: voxelstack-maps-rosters-web
description: >-
  Deterministic RTS map generation (vsmap/1 Q22.10, generate-map, validate-map),
  faction roster budgets (vsroster/1, build-roster), FastAPI /api/v2/ routers and
  security limits, live WebGL2 Track B terrain editor (track_b_editor_gl.js),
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
  - Default API/large-roster partitioning uses `budget_mode="match_partitioned"` (auto-selected when `units > 24` or `factions >= 3` and `units > 16`; `global` aliases `all_facings` in REST).
  - Enforces `MIN_RIVAL_OKLAB_DE = 0.18` and `MIN_TEAM_MASK_RATIO = 0.01`, incremental SHA-256 cache `.vsroster_cache.json`, and `roster_report.json`.
  - `python3 cli.py build-roster roster.vsroster.json --out out_dir --json` (optional `--force`).

## 2. REST API `/api/v2/` Map & Security Invariants

All 20 `/api/v2/` routes live in three isolated routers (zero circular imports from `server.py`):

| Router | Count | Responsibility |
| :--- | :---: | :--- |
| `server_routers/csg_ref.py` | 7 | `vscsg/2` build, `vsply/1` build, ref refine, look-round audit, `validate-asset`, `llm/author-check`, `GET /api/v2/doc-route/{topic}` |
| `server_routers/maps_roster.py` | 8 | `vsmap/1` generate/validate/load/props, `export-2d` & `export-canvas2d`, `roster/build`, `sim/probe` |
| `server_routers/spritesheet.py` | 5 | Spritesheet, Path A, `.aseprite`, single-HTML, and tileset (`wang16`/`blob47`) exporters |

Key `server_routers/security.py` invariants:
- **16 MiB streaming cap (`HTTP 413`)**: `_read_stream_capped()` checks `Content-Length` and aborts mid-stream above `16 MiB` (`_MAX_JSON_OR_FORM_BYTES`); `GET /api/v2/maps/load` also enforces `16 MiB`. Multipart file uploads (`_read_upload_capped`) are capped at `64 MiB` with `max_fields = 64`, `max_files = 16`, and `close_uploads()` cleanup.
- **Strict path traversal rejection**: `safe_resolve_path()` rejects NUL bytes, `..` segments, and backslashes with **`HTTP 400`** and workspace escapes outside allowlisted roots with **`HTTP 403`**. `godot_res_dir` accepts only safe `res://` or relative segments.
- **Strict payload validation**: rejects `NaN`/`Infinity` JSON constants, bools as ints/floats, and out-of-range dimensions with `HTTP 400`.

## 3. Live WebGL2 Track B Editor & PWA Shell

- `frontend/modules/track_b_editor_gl.js` (zero-dependency, Node-importable) mirrors `VoxelTerrainCanvas2D.gd` with **7 GLSL ES 3.00 textures**:
  `heights_wet_tex` (`RG32F`), `splat_tex` (`RGBA8`), `scorch_tex` (`R8`), `fow_tex` (`R8`), `tread_tex` (`R8`, 2-bit packed), `pyr_l1_tex` (`R32F`), `pyr_l2_tex` (`R32F`).
- **Sculpt brushes & P1 pyramid**: `raise`, `lower`, `smooth`, `flatten`, `road`, `crater` (plus `orbit`, `prop`, `light` modes), conservative 2-level max-height pyramid (`PYR_B1 = 8`, `PYR_B2 = 4`), **`MAX_UNDO_STEPS = 20`** Undo/Redo with full pyramid rebuild.
- **Transport**: RFC-1950 (`"deflate"`) concurrent-drain zlib + chunked Base64 (`16384 B` chunks) + little-endian `DataView` to prevent Web Streams deadlocks above 64 KB.
- **Tab integration & offline shell**: `frontend/modules/tab_map_roster.js` drives generation, 2D/`vst2d/1` export (256 KB JSON cap), roster SB gauges, and `sim/probe`. `frontend/sw.js` caches **`32` `SHELL_URLS`** under **`voxelstack-shell-v279`** (network-first, never caches `/api/`).

## 4. Bidirectional `.aseprite` Bridge & Single-File HTML Viewer

- **Native binary `.aseprite` bridge** (`engine/aseprite_importer.py`, magic `0xA5E0`, frame `0xF1FA`):
  - Channel layers per part group: `color`, `@emissive`, `@team`, `@material`, optional `@pivot`, plus reorder-proof hidden `@meta` (`0x2020 User Data` JSON) with `ao_baked` Zero-AO² guard.
  - `python3 cli.py export-aseprite unit.vsvox --out unit.aseprite`
  - `python3 cli.py import-slices unit.aseprite --out out_dir --z-order bottom-to-top` (supports `--watch` / `--watch-once`, `--precompute-df on`).
- **Single-file standalone HTML** (`engine/html_exporter.py`, zero-CORS offline local-file viewer):
  - `python3 cli.py export-single-html unit.vsvox --out viewer.html --mode webgl2 --steps 48` (`--mode canvas2d` for Span-RLE turntable without WebGL).
  - Exposes **`window.VoxelViewer`**: `setClip`, `seek`, `setMood`, `setCursorLight`, `dispose`, `getMetrics` (plus WebGL2-only `setPlaying`, `triggerFire`, `setDustPreview`) and `voxel-viewer:command` / `voxel-viewer:state` `postMessage` bridge.

## 5. Related 2D Export Commands

- `python3 cli.py export-tileset --biome temperate --mode wang16 --tile-vox 16 --floors 2 --out out_dir`
- `python3 cli.py export-map-2d map.vsmap.json --mode wang16 --tile-vox 16 --floors 2 --out out_dir`
- `python3 cli.py export-terrain-2d map.vsmap.json --out out_dir --yaw-deg 35 --pitch-deg 42.8 --pixel-scale 2.0`
- `python3 cli.py doc-route map --schema-json` (topics include `map`, `roster`, `aseprite`, `tileset`, `terrain2d`, `skills`).

## References

- [REST API v2 & Security Reference](./references/rest_api_v2.md) — complete 20-endpoint table across `csg_ref.py`, `maps_roster.py`, `spritesheet.py`, and `security.py` invariants.
- [Maps, Rosters, WebGL2 & Exporters Reference](./references/maps_rosters_webgl2.md) — verified `vsmap/1`, `vsroster/1`, `track_b_editor_gl.js`, `tab_map_roster.js`, `.aseprite`, `D24 Depth-Bucket`, live `SPRITE STACK` (`marchStack`), diagonal wipe `window.VoxelViewer.setViewMode(...)`, and `gl.finish()` pitfalls.

## Quick Self-Check

1. Run `python3 cli.py validate-map <file>.vsmap.json --json` after every map edit; confirm `"ok": true`.
2. Verify roster exports stay inside `Impostor <= 64 SB` and `Shadow <= 16 SB` (RTS gate `<= 13/16`).
3. Keep `frontend/sw.js` at `voxelstack-shell-v279` (`32` `SHELL_URLS`) and `node --check` clean on edited JS modules.
4. For `api_v2_doc_route`, confirm `GET /api/v2/doc-route/{topic}` returns `HTTP 200` for valid topics including `skills`.
