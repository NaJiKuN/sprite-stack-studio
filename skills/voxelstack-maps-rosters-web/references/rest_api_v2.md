# REST API v2 & Security Reference

Back to [SKILL.md](../SKILL.md).

All 20 `/api/v2/` endpoints are mounted by three isolated routers under `server_routers/`. None of them import `server.py`.

## 1. `server_routers/csg_ref.py` (7 routes, tag `csg-ref`)

| Method | Path | Accepted Params / Fields | Key Response Fields / Notes |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/v2/csg/build` | JSON/form: `body_plan` or `spec` / `csg_spec` (`vscsg/1` or `vscsg/2`), `overrides`, `asset_id`, `palette`, `scale` (`0.25..4.0`), `surface_patterns`, `preset` (`"armor"`), `ao_strength` (`0.0..2.0`), `surface_pattern_seed`, `drop_floating` | `ok`, `asset_id`, `spec`, `validation`, `vsvox_path`, `vsvox_rel_path`, `download_url`, `vsvox_b64`, `bytes`, `manifest`, `preview_png_b64`, `elapsed_ms` |
| `POST` | `/api/v2/ref/refine` | Multipart/JSON: `ref_file` / `ref_image` / `file` or `ref_path`; optional `model_file` / `model_path` / `vsvox_path` or `spec` / `spec_json`; `mode_grid_snap` (`true`), `art_scale` (`1..64`), `yaw` (`45.0`), `elev` (`42.8`, `5..89`), `strip_outline` (`"auto"`), `max_carve` (`2`, `0..16`), `mirror_x` (`true`), `preset`, `asset_id` | `ok`, `asset_id`, `mode_grid_snap`, `grid_snap`, `snapped_png_b64`; when model/spec supplied also adds `critic_sheet_b64`, `diff_audit`, `vsvox_path`, `download_url`, `manifest` |
| `POST` | `/api/v2/ref/look-round` | Multipart/JSON: `vsvox_file` / `file`, `vsvox_path`, or `spec` / `spec_json`; `yaw` (`45.0`), `elev` (`5..89` optional), `asset_id` | `ok`, `asset_id`, `strip_path`, `audit_path`, `strip_png_b64`, `audit` |
| `POST` | `/api/v2/validate-asset` | Multipart/JSON: `vsvox_file` / `file` or `vsvox_path`; `role` (`"any"`) | Returns `engine.roster_builder.validate_vsvox_file(path, role)` report (`ok`, `errors`, `warnings`, `diagnostics`, etc.) |
| `POST` | `/api/v2/ply/build` | JSON/form: `spec` / `ply_spec` (`vsply/1`), `asset_id`, `preset` (`"armor"`), `ao_strength` (`0.0..2.0`), `drop_floating` | `ok`, `schema`, `asset_id`, `spec`, `validation`, `diagnostics`, `errors`, `warnings`, `vsvox_path`, `download_url`, `vsvox_b64`, `bytes`, `manifest`, `preview_png_b64`, `elapsed_ms` |
| `POST` | `/api/v2/llm/author-check` | Multipart/JSON: `vsvox_file` / `file`, `vsvox_path`, or `spec` / `spec_json` / `ply_spec` / `csg_spec`; `role`, `biome` (`temperate\|desert\|arctic\|urban_ruins\|archipelago`), `auto_repair` (`bool`), `yaw` (`45.0`), `elev` (`5..89`), `preset`, `ao_strength`, `drop_floating`, `asset_id` | Closed-loop validation + `vsvox_ndotl` look-round + optional `aesthetic_qa` (`biome`) & `agent_loop` (`auto_repair`) + `repair_hints`; returns `ok`, `source_schema`, `strip_png_b64`, `audit_summary`, `validation`, `diagnostics`, `repair_hints`, `errors`, `warnings`, `elapsed_ms` |
| `GET` | `/api/v2/doc-route/{topic}` | Path `topic` (`list` or any of the `21` topics from `engine/doc_router.py`); query `schema_json` (`bool`, default `false`) | `ok`, `topic`, `schema` (`null` unless `schema_json=true`), `text`. Returns `HTTP 400` on unknown topic. All `21` topics: `ply`, `csg`, `aseprite`, `map`, `roster`, `vfx`, `pixelfx`, `motion`, `tactical2d`, `presenter`, `forensics`, `aesthetic`, `mcp`, `capabilities`, `spritesheet`, `tileset`, `terrain2d`, `tilemap`, `skill`, `stacking`, `skills`. |

## 2. `server_routers/maps_roster.py` (8 routes, tag `maps-roster`)

| Method | Path | Accepted Params / Fields | Key Response Fields / Notes |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/v2/maps/generate` | JSON/form: `biome` (`temperate`, `desert`/`arid`, `arctic`, `archipelago`, `urban_ruins`/`urban`), `players` (`2..8`, default `2`), `seed` (`42`), `grid_w` (odd `33..513`, default `129`), `grid_d` (odd `33..513`, default `grid_w`), `cell_size` (`4.0..32.0`, default `8.0`), `splat_size` (`64..512`, default `128`), `name` | `ok`, `map` (`vsmap/1`), `validation`, `map_path`, `map_rel_path`, `download_url`, `preview_png_b64`, `bytes` |
| `POST` | `/api/v2/maps/validate` | Multipart/JSON: `map_file` / `file`, `map_path`, `map`, `map_json`, or inline `vsmap/1` body | Returns `engine.map_builder.validate_rts_map()` report (`ok`, `symmetry_mae_vox`, `build_area_parity_pct`, `q10_fim_parity_pct`, `errors`, `warnings`) |
| `GET` | `/api/v2/maps/load` | Query: `map_path` (required `.json` file inside `STUDIO_ROOT`, `EXPORTS_DIR`, or `UPLOADS_DIR`, `<= 16 MiB`) | Strictly validates `vsmap/1`, `grid_w`/`grid_d` (`2..513`), `splat_size` (`16..512`), RFC-1950 zlib payloads, and finite JSON. Returns `ok`, `map_path`, `vsmap` |
| `GET` | `/api/v2/maps/props` | None | Scans `adapters/godot/template_2d/assets/*/metadata.json` and `adapters/godot/vertical_slice/assets/*.vsvox`; returns `ok`, `props[]` (`id`, `label`, `source`, `unit_height_vox`, `has_path_a`) |
| `POST` | `/api/v2/maps/export-2d` | JSON/form: `map` or `map_path`; `mode` (`wang16` \| `blob47`), `tile_vox` (`8..32`, default `16`), `floors` (`1..3`, default `2`), `elev_deg` (`15..90`, default `42.8`), `seed` (`42`), `godot_res_dir` (safe `res://` or relative) | `ok`, `zip_filename`, `zip_url`, `preview_png_b64`, `layer_counts`, `metadata` |
| `POST` | `/api/v2/maps/export-canvas2d` | JSON/form: `map` or `map_path`; optional `state` (`vst2d/1` overrides, validated against `VST2D_MAX_STATE_BYTES`, `point_lights`, `tactical`), `bundle_scripts` (`true`), `godot_res_dir`, `scripts_res_dir` (`"res://"`) | `ok`, `zip_filename`, `zip_url`, `preview_png_b64`, `state_json`, `metadata` |
| `POST` | `/api/v2/roster/build` | Multipart/JSON: `manifest_file` / `file`, `manifest_path`, `manifest`, or `manifest_json` (`vsroster/1`); `force` (`false`), `budget_mode` (`"match_partitioned"` default \| `"global"`, mapped internally to `"all_facings"`) | Enriched with `budget_mode`, `atlas_budget` (`impostor_cap_sb: 64`, `shadow_cap_sb: 16`), `matchup_audits`, `match_manifests`; unsafe IDs/paths raise `HTTP 400` |
| `POST` | `/api/v2/sim/probe` | JSON/form: `factions` (2..3 from `vanguard`, `synapse`, `nomad`, `legacy_skirmish`), `map` (bare `.vsmap.json` or `res://rts_template/maps/<name>.vsmap.json`), `ticks` (`10..2400`, default `600`), `seed` (`1337`), `timeout_sec` (clamped `5.0..60.0`, default `45.0`) | Runs headless Godot `run_sim_probe.gd` behind an async semaphore (1 concurrent); parses `SIM_PROBE_JSON:`; `503` if Godot missing, `504` on timeout |

## 3. `server_routers/spritesheet.py` (5 routes, tag `export-v2`)

| Method | Path | Accepted Params / Fields | Key Response Fields / Notes |
| :--- | :--- | :--- | :--- |
| `POST` | `/api/v2/export/spritesheet` | Multipart/JSON: `vsvox_file` / `file` or `vsvox_path`; `dirs` (`1..64`, default `16`), `shadow` (`projected` \| `oval` \| `none`), `outline` (`0..2`, default `1`), `maps` (CSV or list), `hd_subpixel_2x` (`bool`, default `false`), `godot_res_dir`, `asset_id` | `ok`, `asset_id`, `out_dir`, `metadata`, `loop_seam_audit`, `sheet_png_b64`, `zip_url` |
| `POST` | `/api/v2/export/path-a` | Multipart/JSON: `vsvox_file` / `file` or `vsvox_path`; `scale` (`0.25..4.0`, default `1.0`), `include_godot_adapter` (`false`), `dedup_slices` (`true`), `scale2x_sizes` (list/CSV in `0.25..4.0`), `hd_subpixel_2x` (`bool`, default `false`), `asset_id` | `ok`, `asset_id`, `out_dir`, `metadata`, `parts_count`, `size_variants`, `dedup_summary`, `zip_url` |
| `POST` | `/api/v2/export/aseprite` | Multipart/JSON: `vsvox_file` / `file` or `vsvox_path`; `asset_id` | `ok`, `asset_id`, `file`, `bytes`, `frames`, `parts`, `union_grid`, `clips`, `download_url` |
| `POST` | `/api/v2/export/single-html` | Multipart/JSON: `vsvox_file` / `file` or `vsvox_path`; `title`, `mode` (`webgl2` \| `canvas2d`), `steps` / `turntable_steps` (`8..144`, default `48`), `view_mode` (`final` \| `sprite_stack` \| `normals` \| `volume_ao` \| `wipe`), `presenter` (`nearest` \| `sharp_bilinear` \| `integer` \| `crt_subtle`), `asset_id` | `ok`, `asset_id`, `mode`, `turntable_steps`, `file`, `bytes`, `parts`, `clips`, `html`, `download_url` |
| `POST` | `/api/v2/export/tileset` | JSON/form: `biome` (`BIOME_CONFIGS`), `mode` (`wang16` \| `blob47`), `tile_vox` (`8..32`, default `16`), `floors` (`1..3`, default `2`), `elev_deg` (`15..90`, default `42.8`), `angles` (`1` \| `4`), `maps` (subset of `normal`, `depth`, `ao`), `seed` (`42`), `godot_res_dir`, `name` (`1..64` safe chars) | `ok`, `zip_filename`, `zip_url`, `diffuse_b64`, `normal_b64`, `depth_b64`, `ao_b64`, `preview_b64`, `metadata` |

## 4. `server_routers/security.py` Limits & Helpers

| Constant / Helper | Exact Enforcement |
| :--- | :--- |
| `_MAX_JSON_OR_FORM_BYTES` | `16 * 1024 * 1024` (**16 MiB**) — `_read_stream_capped()` pre-checks `Content-Length` and aborts chunked streaming reads with **`HTTP 413`**. Also caps cumulative multipart text fields. |
| `_MAX_FORM_FIELDS` / `_MAX_FORM_FILES` | `64` fields / `16` files per form request (`parse_json_or_form`). |
| `_MAX_UPLOAD_BYTES` (per-router) | `64 * 1024 * 1024` (**64 MiB**) via `_read_upload_capped()` on multipart binary uploads (`csg_ref.py`, `maps_roster.py`, `spritesheet.py`), returning **`HTTP 413`**. |
| `_MAX_MAP_LOAD_BYTES` (`maps_roster.py`) | `16 * 1024 * 1024` (**16 MiB**) file size cap on `GET /api/v2/maps/load` (`HTTP 413`). |
| `safe_resolve_path(raw_path, base_dirs, must_exist)` | Empty/NUL, `..` traversal, or backslashes -> **`HTTP 400`**. Resolved path escaping allowlisted roots (`STUDIO_ROOT`, `EXPORTS_DIR`, `UPLOADS_DIR`, system temp unless narrowed) -> **`HTTP 403`**. Missing when `must_exist=True` -> **`HTTP 404`**. |
| `_validate_godot_res_dir(raw)` | Rejects control chars, backslashes, quotes, non-`res://` schemes, absolute/tilde paths, and `..` segments (`HTTP 400`). |
| `sanitize_id(raw, fallback)` | Restricts IDs to `[a-zA-Z0-9_-]+`, max `120` chars, rejecting `.` / `..`. |
| `_reject_nonfinite_json` | Rejects `NaN`, `Infinity`, `-Infinity` in JSON bodies (`HTTP 400`). |
| `parse_int_field` / `parse_float_field` | Rejects booleans, non-finite floats, non-integers, and out-of-range values (`HTTP 400`). |
| `close_uploads(files)` | Always runs in `finally` / `except BaseException` to close Starlette `SpooledTemporaryFile` handles without `ResourceWarning`. |
| `safe_rel_path(path)` / `is_within(path, root)` | Never leaks absolute host paths outside `STUDIO_ROOT` in sanitized responses. |
