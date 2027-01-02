# VoxelStack Studio — Complete `cli.py` Command Map (22 Subcommands)

Return to [SKILL.md](../SKILL.md). See also [verification_gates.md](./verification_gates.md).

Every subcommand and `--flag` below is extracted verbatim from `cli.py`. Do not invent flags or subcommands.

## 1. Asset Authoring, Auditing & Refinement

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `build-csg` | `spec_json` | `--out` / `-o` (req), `--asset-id`, `--ref`, `--fit`, `--project-colors`, `--strip-outline` (`auto\|0\|1`), `--projection` (`ortho\|perspective`), `--yaw`, `--elev`, `--fix-pose`, `--sun-az`, `--sun-el`, `--art-scale`, `--target-size`, `--preset`, `--kit-dir`, `--drop-floating` | Compile hierarchical `vscsg/1-2` JSON (+ optional `--ref` fit/de-light) to `.vsvox` + `.vsvox.json` |
| `build-ply` | `spec_json` | `--out` / `-o` (req), `--asset-id`, `--preset`, `--drop-floating`, `--json` | Compile declarative `vsply/1` slice spec JSON to `.vsvox` + `.vsvox.json` |
| `author-check` | `source` | `--out` / `-o`, `--role` (`infantry\|vehicle\|aircraft\|building\|any`), `--biome` (`temperate\|desert\|arctic\|urban_ruins\|archipelago`), `--yaw`, `--elev`, `--preset`, `--asset-id`, `--drop-floating`, `--ref`, `--color-bands`, `--arcs`, `--focus`, `--changes`, `--vfx-frames`, `--gif` | Closed LLM check: build `.vsvox` + `look-round` + `validate-asset` (+ optional `G5` `--ref`, optional advisory `--biome` `aesthetic_qa`), **or** validate/render `vsvfx/1` JSON (`<= 40`-line JSON, advisory `64 px` `visual_qa`, multi-frame strip, pure-Pillow `FASTOCTREE` GIF, `errors[:4]`/`schema_notes[:4]`) |
| `look-round` | `source` | `--out` / `-o` (req), `--biome` (`temperate\|desert\|arctic\|urban_ruins\|archipelago`), `--yaw`, `--elev`, `--asset-id`, `--ref`, `--color-bands`, `--arcs`, `--focus`, `--changes`, `--orientation-review`, `--category` | Render 6-pass Look-Round strip (1x + 4x NEAREST), 5-metric audit JSON (+ optional `G5` `multi_cue_diff`, optional `--biome` `aesthetic_audit`, or 5-view axis-only orientation review sheet) |
| `refine-ref` | `model_input` | `--ref` (req), `--out` / `-o` (req), `--asset-id`, `--split`, `--mirror-x`, `--max-carve`, `--strip-outline` (`auto\|0\|1`), `--projection` (`ortho\|perspective`), `--yaw`, `--elev`, `--fix-pose`, `--sun-az`, `--sun-el`, `--art-scale`, `--target-size`, `--preset` | Refine `.glb`/`.obj`/`.vox`/`.vsvox` against a reference image (pose, carve, de-light, split) |
| `validate-asset` | `vsvox_file` | `--role` (`infantry\|vehicle\|aircraft\|building\|any`), `--json` | Validate GPU budgets, 32px slab fit, 26-conn floating voxels, sockets & role invariants |

## 2. Import & Round-Trip Conversion

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `import-3d` | `bundle_dir` | `--out` / `-o`, `--preset` / `-p`, `--asset-id`, `--slices`, `--scale`, `--layout` (`auto_grid\|grid\|horizontal\|vertical`), `--padding`, `--normal-convention` (`opengl\|directx`), `--rounding`, `--symmetry` / `--no-symmetry`, `--faction-team` (`atc\|vid\|hfs`), `--maps`, `--zip`, `--no-runtime`, `--format` (`dual\|stack\|vsvox`), `--precompute-df` (`auto\|on\|off`), `--axis-convention`, `--orientation-sheet`, `--category` | Bake Sculta 3D GLB bundle (`model.glb` + locked views) with chirality-safe axis override & 5-view orientation sheet |
| `import-vox` | `vox_input` | `--out` / `-o` (req), `--asset-id`, `--preset`, `--format` (`vsvox\|dual\|stack`), `--precompute-df` (`on\|auto\|off`), `--sockets-json`, `--mirror-x`, `--no-runtime`, `--include-adapters` | Convert MagicaVoxel `.vox` file/dir into `.vsvox` + `.vsvox.json` |
| `import-slices` | `input` | `--out` (req), `--asset-id`, `--part-id`, `--slice-size`, `--frames`, `--z-order` (`bottom-to-top\|top-to-bottom`), `--clips-json`, `--sockets-json`, `--ao-strength`, `--normal-sigma`, `--canonical-dz`, `--elev`, `--precompute-df` (`on\|off\|auto`), `--watch`, `--watch-once` | Compile `.aseprite`/`.ase`, Path A `metadata.json`, raw PNG strip, or named clips dir into `.vsvox` |
| `export-aseprite` | `vsvox_file` | `-o` / `--out` (req) | Losslessly export `.vsvox` into multi-part/animated `.aseprite` with `@meta` |

## 3. 2D, Path A, Terrain & Standalone Web Export

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `export-spritesheet` | `vsvox_or_vfx` | `--out` / `-o` (req), `--dirs`, `--shadow` (`projected\|oval\|none`), `--outline` (`0\|1\|2`), `--maps`, `--godot-res-dir`, `--asset-id`, `--fps`, `--cell-size`, `--frames`, `--aseprite-json` / `--no-aseprite-json`, `--hd-subpixel-2x` | Export multi-direction `.vsvox` spritesheet (+ optional symmetric 4-pass `2x` HD bake) + Godot 4 `SpriteFrames` `.tres` + Aseprite JSON, **or** transparent straight-alpha RGBA `vsvfx/1` VFX spritesheet (`64 px` default) + `_sheet.json` + `_aseprite.json` |
| `export-path-a` | `vsvox_file` | `--out` / `-o` (req), `--scale`, `--scale2x-sizes`, `--asset-id`, `--no-dedup`, `--hd-subpixel-2x` | Export articulated `.vsvox` to unflattened Path A slice atlases + `metadata.json` (+ optional symmetric 4-pass `@2x` HD variant) |
| `export-tileset` | *(none)* | `--biome` (req), `--out` / `-o` (req), `--mode` (`wang16\|blob47`), `--tile-vox`, `--floors`, `--elev-deg`, `--angles` (`1\|4`), `--maps`, `--seed`, `--godot-res-dir`, `--name` | Export voxel-baked 2D biome tileset + Godot 4.4 `TileSet` `.tres` + companion maps |
| `export-map-2d` | `map_file` | `--out` / `-o` (req), `--mode` (`wang16\|blob47`), `--tile-vox`, `--floors`, `--elev-deg`, `--seed`, `--godot-res-dir` | Convert `vsmap/1` JSON into Godot 4.4 stacked `TileMapLayer` `.tscn` + tileset |
| `export-terrain-2d` | `map_file` | `--out` / `-o` (req), `--yaw-deg`, `--pitch-deg`, `--pixel-scale`, `--state-json`, `--godot-res-dir`, `--scripts-res-dir`, `--no-bundle-scripts` | Export `vsmap/1` JSON into portable Godot 4.4 `VoxelTerrainCanvas2D` (Track B) bundle |
| `export-single-html` | `vsvox_file` | `--out` / `-o` (req), `--title`, `--mode` (`webgl2\|canvas2d`), `--steps`, `--view-mode` (`final\|sprite_stack\|normals\|volume_ao\|wipe`), `--presenter` (`nearest\|sharp_bilinear\|integer\|crt_subtle`) | Export `.vsvox` to zero-CORS self-contained HTML viewer (`window.VoxelViewer`) with 4-mode `PixelPresenter2D` |

## 4. Maps, Rosters, Simulation, SDK & Docs

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `generate-map` | *(none)* | `--biome`, `--players`, `--seed`, `--name`, `--grid`, `--cell-size`, `--splat-size`, `--out` / `-o` (req), `--json` | Generate deterministic Q22.10 multi-biome RTS map (`vsmap/1`) |
| `validate-map` | `map_file` | `--json` | Validate `vsmap/1` RFC-1950 bounds, 2-layer Q10-FIM reachability & symmetry |
| `build-roster` | `manifest` | `--out` / `-o`, `--force`, `--json` | Build, validate & dual-atlas LRU audit a multi-faction `vsroster/1` roster |
| `sim-probe` | *(none)* | `--factions`, `--ticks`, `--map`, `--seed`, `--godot`, `--json` | Run deterministic headless Godot skirmish balance probe and emit JSON |
| `install-sdk` | *(none)* | `--out` / `-o` (req), `--clean`, `--with-template`, `--with-2d-template` | Install Path B SDK + sibling `sprite_stack_2d/` (+ optional RTS/2D starter templates) |
| `doc-route` | `topic` (opt) | `--list`, `--schema-json` | Read-only targeted documentation & JSON schema router (13 topics) |

### Companion Scripts (Studio Repo Only — Not Subcommands)

| Script | Verified Flags | Purpose |
| :--- | :--- | :--- |
| `scripts/headless_scene_critic.py` | `--map`, `--vfx`, `--playtest-scenario`, `--mode` (`headless\|vulkan`), `--out` (req), `--timeout` | Godot 4.4.1 in-situ `640×360` `2×2` proof board (`1292×764 px`), `scene_contrast_de`, dusk PointLight check & `vsplaytest/1` report (Studio Repo Only) |
| `scripts/voxelstack_mcp.py` | `--allow-dir` (repeatable) | Pure-stdlib OS-isolated `stdio JSON-RPC 2.0` MCP server exposing `8` tools; respects `VOXELSTACK_MCP_ALLOWED_DIRS` path jail (Studio Repo Only) |
| `scripts/lockstep_forensics.py` | *(JSON trace diff CLI)* | Stdlib-only hex/decimal-string `int64` lockstep trace diff autopsy mirroring `RtsSyncForensics.diff_traces()`; fail-closed on non-overlapping ticks and ring truncation (Studio Repo Only) |
| `scripts/mutation_gate_audit.py` | `--json` | Real cross-runtime mutation-proven gate audit (`M01..M10` against `conformance_v170.json` inside a temporary directory, zero repo writes; Studio Repo Only) |

## 5. Legacy Root Bake Mode (Not a Subcommand)

When invoked without a subcommand name, `cli.py` accepts root sprite-sheet baking flags:

- Modes (mutually exclusive): `--input` / `-i`, `--batch-dir` / `-b`, `--list-presets`, `--version`
- Common options: `--out` / `-o`, `--preset` / `-p`, `--asset-id`, `--project`, `--projects-dir`, `--no-overrides`, `--slices`, `--scale`, `--layout`, `--padding`, `--normal-convention`, `--rounding`, `--symmetry`, `--photo-hull` / `--no-photo-hull`, `--photo-hull-strength`, `--auto-align-fb`, `--format` (`dual\|stack\|vsvox`), `--precompute-df` (`auto\|on\|off`), `--auto-split` (`defense_turret\|heli_rotors\|warship_guns`), `--faction-team` (`atc\|vid\|hfs`), `--clean-bg`, `--maps`, `--zip`, `--json-summary`
