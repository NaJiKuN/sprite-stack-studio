# VoxelStack Studio — Complete `cli.py` Command Map (22 Subcommands)

Return to [SKILL.md](../SKILL.md). See also [verification_gates.md](./verification_gates.md).

Every subcommand and `--flag` below matches `cli.py` AST verbatim. Do not invent flags or subcommands.

## 1. Asset Authoring, Auditing & Refinement

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `build-csg` | `spec_json` | `--out` / `-o` (req), `--asset-id`, `--ref`, `--fit`, `--project-colors`, `--strip-outline` (`auto\|0\|1`), `--projection` (`ortho\|perspective`), `--yaw`, `--elev`, `--fix-pose`, `--sun-az`, `--sun-el`, `--art-scale`, `--target-size`, `--preset`, `--kit-dir`, `--drop-floating`, `--weld-gaps` (`0\|1\|2`), `--weld-max-cells` | Compile hierarchical `vscsg/1-2` JSON (+ optional `--ref` fit/de-light or `--weld-gaps`) to `.vsvox` + `.vsvox.json` |
| `build-ply` | `spec_json` | `--out` / `-o` (req), `--asset-id`, `--preset`, `--drop-floating`, `--weld-gaps` (`0\|1\|2`), `--weld-max-cells`, `--json` | Compile declarative `vsply/1` slice spec JSON to `.vsvox` + `.vsvox.json` |
| `author-check` | `source` | `--out` / `-o`, `--role`, `--biome`, `--yaw`, `--elev`, `--preset`, `--asset-id`, `--drop-floating`, `--ref`, `--color-bands`, `--arcs`, `--focus`, `--changes`, `--vfx-frames`, `--gif`, `--apng`, `--sightlines`, `--compact-telemetry`, `--identity-check` | Closed LLM check: build `.vsvox` + `look-round` + `validate-asset` (+ `G5`, `--biome` `aesthetic_qa`, 7-view `--sightlines`, `<300`-tok `--compact-telemetry`, `--identity-check`), or `vsvfx/1` (`--gif`/`--apng`) |
| `look-round` | `source` | `--out` / `-o` (req), `--biome` (`temperate\|desert\|arctic\|urban_ruins\|archipelago`), `--yaw`, `--elev`, `--asset-id`, `--ref`, `--color-bands`, `--arcs`, `--focus`, `--changes`, `--orientation-review`, `--category` | Render 6-pass Look-Round strip (1x + 4x NEAREST), 5-metric audit JSON (+ optional `G5` `multi_cue_diff`, `--biome` `aesthetic_audit`, or 5-view axis-only orientation review sheet) |
| `refine-ref` | `model_input` | `--ref` (opt with `--from-png`), `--out` / `-o` (req), `--asset-id`, `--from-png`, `--thickness-profile` (`bevel\|rounded`), `--back-fill` (`plain\|mirrored`), `--breathing-idle-4f`, `--split`, `--mirror-x`, `--max-carve`, `--strip-outline`, `--projection`, `--yaw`, `--elev`, `--fix-pose`, `--sun-az`, `--sun-el`, `--art-scale`, `--target-size`, `--preset` | Refine `.glb`/`.obj`/`.vox`/`.vsvox` against ref OR zero-LLM single-PNG extrusion (`--from-png`) + 4f breathing idle |
| `validate-asset` | `vsvox_file` | `--role` (`infantry\|vehicle\|aircraft\|building\|any`), `--json` | Validate GPU budgets, 32px slab fit, 26-conn floating voxels, sockets & role invariants |

## 2. Import & Round-Trip Conversion

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `import-3d` | `bundle_dir` | `--out` / `-o`, `--preset` / `-p`, `--asset-id`, `--slices`, `--scale`, `--layout`, `--padding`, `--normal-convention`, `--rounding`, `--symmetry` / `--no-symmetry`, `--faction-team`, `--maps`, `--zip`, `--no-runtime`, `--format`, `--precompute-df`, `--axis-convention`, `--orientation-sheet`, `--category`, `--animation-clip`, `--fps` | Bake 3D GLB bundle or sample skinned glTF 2.0 animations (`--animation-clip`) into multi-frame `.vsvox` |
| `import-vox` | `vox_input` | `--out` / `-o` (req), `--asset-id`, `--preset`, `--format` (`vsvox\|dual\|stack`), `--precompute-df` (`on\|auto\|off`), `--sockets-json`, `--mirror-x`, `--no-runtime`, `--include-adapters` | Convert MagicaVoxel `.vox` file/dir into `.vsvox` + `.vsvox.json` |
| `import-slices` | `input` | `--out` (req), `--asset-id`, `--part-id`, `--slice-size`, `--frames`, `--z-order` (`bottom-to-top\|top-to-bottom`), `--clips-json`, `--sockets-json`, `--ao-strength`, `--normal-sigma`, `--canonical-dz`, `--elev`, `--precompute-df` (`on\|off\|auto`), `--watch`, `--watch-once` | Compile `.aseprite`/`.ase`, Path A `metadata.json`, raw PNG strip, or named clips dir into `.vsvox` |
| `export-aseprite` | `vsvox_file` | `-o` / `--out` (req) | Losslessly export `.vsvox` into multi-part/animated `.aseprite` with hidden `@meta` |

## 3. 2D, Path A, Terrain & Standalone Web Export

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `export-spritesheet` | `vsvox_or_vfx` | `--out` / `-o` (req), `--dirs`, `--shadow`, `--outline`, `--maps`, `--godot-res-dir`, `--asset-id`, `--fps`, `--cell-size`, `--frames`, `--aseprite-json` / `--no-aseprite-json`, `--hd-subpixel-2x`, `--apng`, `--exterior-outline-only` | Export multi-direction `.vsvox` spritesheet (+ 2x HD, `--exterior-outline-only`, lossless `--apng`) + `.tres`/Aseprite JSON, or `vsvfx/1` spritesheet |
| `export-path-a` | `vsvox_file` | `--out` / `-o` (req), `--scale`, `--scale2x-sizes`, `--asset-id`, `--no-dedup`, `--hd-subpixel-2x`, `--format` (`path_a\|vox\|glb\|package`), `--source-spec` | Export articulated Path A slice atlases, MagicaVoxel `.vox v150`, watertight greedy `.glb`, or verified `voxel-package/1` ZIP |
| `export-tileset` | *(none)* | `--biome` (req), `--out` / `-o` (req), `--mode` (`wang16\|blob47`), `--tile-vox`, `--floors`, `--elev-deg`, `--angles` (`1\|4`), `--maps`, `--seed`, `--godot-res-dir`, `--name`, `--autotile-16-verified`, `--diagonal-policy` | Export voxel-baked 2D biome tileset + Godot `.tres`, or 0-seam verified 16-corner 2-material autotile atlas |
| `export-map-2d` | `map_file` | `--out` / `-o` (req), `--mode` (`wang16\|blob47`), `--tile-vox`, `--floors`, `--elev-deg`, `--seed`, `--godot-res-dir` | Convert `vsmap/1` JSON into Godot 4.4 stacked `TileMapLayer` `.tscn` + tileset |
| `export-terrain-2d` | `map_file` | `--out` / `-o` (req), `--yaw-deg`, `--pitch-deg`, `--pixel-scale`, `--state-json`, `--godot-res-dir`, `--scripts-res-dir`, `--no-bundle-scripts` | Export `vsmap/1` JSON into portable Godot 4.4 `VoxelTerrainCanvas2D` (Track B) bundle |
| `export-single-html` | `vsvox_file` | `--out` / `-o` (req), `--title`, `--mode` (`webgl2\|canvas2d`), `--steps`, `--view-mode` (`final\|sprite_stack\|normals\|volume_ao\|wipe`), `--presenter` (`nearest\|sharp_bilinear\|integer\|crt_subtle`) | Export `.vsvox` to zero-CORS self-contained HTML viewer (`window.VoxelViewer`) with 4-mode `PixelPresenter2D` |

## 4. Maps, Rosters, Simulation, SDK & Docs

| Subcommand | Positional | Verified Flags | Purpose |
| :--- | :--- | :--- | :--- |
| `generate-map` | *(none)* | `--biome`, `--players`, `--seed`, `--name`, `--grid`, `--cell-size`, `--splat-size`, `--out` / `-o` (req), `--json` | Generate deterministic Q22.10 multi-biome RTS map (`vsmap/1`) |
| `validate-map` | `map_file` | `--json` | Validate `vsmap/1` RFC-1950 bounds, 2-layer Q10-FIM reachability & symmetry |
| `build-roster` | `manifest` | `--out` / `-o`, `--force`, `--json` | Build, validate & dual-atlas LRU audit a multi-faction `vsroster/1` roster |
| `sim-probe` | *(none)* | `--factions`, `--ticks`, `--map`, `--seed`, `--godot`, `--forensics-out`, `--forensics-window`, `--json` | Run deterministic headless Godot skirmish probe (+ optional `vssyncforensics/1` ring trace export) |
| `install-sdk` | *(none)* | `--out` / `-o` (req), `--clean`, `--with-template`, `--with-2d-template` | Install Path B SDK + sibling `sprite_stack_2d/` (+ optional RTS/2D starter templates) |
| `doc-route` | `topic` (opt) | `--list`, `--schema-json` | Dynamic read-only documentation & JSON schema router (**`21`** topics backed by `engine/capabilities.py`) |

### Companion Scripts (Studio Repo Only — Not CLI Subcommands)

| Script | Key Flags / Contract | Purpose |
| :--- | :--- | :--- |
| `scripts/voxelstack_mcp.py` | `--allow-dir <dir>` (repeatable) | Pure-stdlib OS-isolated `stdio JSON-RPC 2.0` (`2024-11-05`) MCP server: **`12`** tools (`<= 14 KiB`), **`13`** static Resources + **`4`** URI Templates, **`7`** Mastery Prompts |
| `scripts/headless_scene_critic.py` | `--map`, `--vfx`, `--playtest-scenario`, `--mode` (`headless\|vulkan`), `--out` (req), `--timeout`, `--water-enhanced`, `--foliage-wind`, `--rotor-demo`, `--searchlights`, `--vpl-light-steps`, `--sonic-wave`, `--laser-beam`, `--burrow-demo`, `--jumpjet-demo`, `--presenter`, `--check-liveness` | Godot 4.4.1 in-situ `640×360` `2×2` proof board (`1292×764 px`), `scene_contrast_de`, dusk PointLight check, tactical toggles, static-frame liveness & `vsplaytest/1` report |
| `scripts/lockstep_forensics.py` | `<trace_a.json> <trace_b.json> [--json]` | Stdlib-only lossless hex/decimal-string `int64` trace diff autopsy (`vssyncforensics/1`); exit `0` identical / `2` diverged |
| `scripts/mutation_gate_audit.py` | `--json` | Cross-runtime mutation-proven gate audit (`M01..M10` vs `conformance_v170.json`, zero repo writes) |
| `bin/voxelstack-skills.mjs` | `list`, `install`, `uninstall`, `doctor`, `mcp-config`, `capabilities` | Zero-dep Node `>= 18` CLI for installing the `7` Agent Skills and generating MCP configs |

## 5. Legacy Root Bake Mode (Not a Subcommand)

When invoked without a subcommand name, `cli.py` accepts root sprite-sheet baking flags:

- Modes (mutually exclusive): `--input` / `-i`, `--batch-dir` / `-b`, `--list-presets`, `--version`
- Common options: `--out` / `-o`, `--preset` / `-p`, `--asset-id`, `--project`, `--projects-dir`, `--no-overrides`, `--slices`, `--scale`, `--layout`, `--padding`, `--normal-convention`, `--rounding`, `--symmetry`, `--photo-hull` / `--no-photo-hull`, `--photo-hull-strength`, `--auto-align-fb`, `--format` (`dual\|stack\|vsvox`), `--precompute-df` (`auto\|on\|off`), `--auto-split` (`defense_turret\|heli_rotors\|warship_guns`), `--faction-team` (`atc\|vid\|hfs`), `--clean-bg`, `--maps`, `--zip`, `--json-summary`
