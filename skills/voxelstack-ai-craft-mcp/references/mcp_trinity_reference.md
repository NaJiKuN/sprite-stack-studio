# MCP Trinity Reference (`12` Tools, `13+4` Resources, `7` Prompts)

Return to [SKILL.md](../SKILL.md). See also [diagnostic_repair_cookbook.md](./diagnostic_repair_cookbook.md).

Source of truth: `scripts/voxelstack_mcp.py` (`protocolVersion: "2024-11-05"`, pure Python `stdlib`, `tools/list <= 14,336 B`, `additionalProperties: false`, zero JSON Schema unions).

---

## 1. Exact `12` Orthogonal Semantic Tools

| # | Tool Name | Key Inputs | Returns & Primary Role |
| :-: | :--- | :--- | :--- |
| 1 | `studio_introspect` | `domain` (`all\|cli\|rest\|schemas\|asset_craft\|vfx\|motion\|terrain_2d\|path_b_3d\|rts_lockstep\|web_studio\|mcp\|skills`), `detail` (`index\|contract\|full`), `query?` | Live AST/module/GDScript reflection from `engine/capabilities.py` (`index < 4 KB`) |
| 2 | `studio_route_doc` | `topic` (any of `21` topics or `list`), `schema_json?` | Targeted Markdown slice + dynamic JSON schema from `engine/doc_router.py` |
| 3 | `craft_build_asset` | `mode` (`csg_plan\|csg_raw\|ply\|import_3d\|import_vox\|import_slices\|refine_ref`), `source_path?`, `inline_spec_json?`, `body_plan?`, `surface_patterns?`, `ref_path?`, `mode_grid_snap?`, `out_dir`, `asset_id?`, `scale?`, `drop_floating?`, `include_image?` | Builds `.vsvox` + `.vsvox.json` from any authoring or import pipeline |
| 4 | `craft_audit_asset` | `source_path?`, `inline_spec_json?`, `role?`, `biome?`, `yaw?`, `elev?`, `ref_path?`, `color_bands?`, `tangent_plane_guard?`, `motion_qa?`, `arcs?`, `focus?`, `changes?`, `include_image?` | Compiles `.vsvox`, runs `vsvox_ndotl` Look-Round, `validate-asset`, `--biome` `aesthetic_qa`, `G5` `--ref`, and Motion QA |
| 5 | `craft_audit_vfx` | `source_path?`, `inline_spec_json?`, `preset?` (any of `24`), `ramp?` (any of `25`), `frames?`, `emit_gif?`, `include_image?` | Compiles `vsvfx/1`, validates `64 px` `visual_qa` (clip/climax/end/loop seam), renders strip & optional GIF |
| 6 | `craft_auto_repair` | `source_path?`, `inline_spec_json?`, `biome?`, `role?`, `out_path?`, `include_spec?`, `include_before_after_image?` | Deterministic RFC-6902 numeric repair (`GROUND_Z_DETACHED` & 4-stage VFX) with convergence/rollback + optional side-by-side PNG |
| 7 | `craft_tournament` | `candidate_paths?`, `candidate_specs_json?` (`2..5` homogeneous), `biome?`, `role?`, `out_dir?`, `include_image?` | Ranks `2..5` variants side-by-side in a `<= 1536 px` `1x` gameplay strip, isolating `[INVALID]` entries last |
| 8 | `craft_export_bundle` | `source_path`, `format` (`path_a\|spritesheet\|aseprite\|single_html\|tileset\|map_2d\|terrain_2d`), `out_dir`, `hd_subpixel_2x?`, `presenter?`, `mode?`, `dedup_slices?`, `scale2x_sizes?`, `maps?`, `shadow?`, `outline?`, `biome?`, `tile_vox?`, `floors?`, `elev_deg?`, `angles?`, `steps?`, `yaw_deg?`, `pitch_deg?`, `pixel_scale?`, `state_json_path?`, `godot_res_dir?`, `include_image?` | Exports any of the `7` target bundles (`2x HD`, `PixelPresenter2D`, `Track A`/`B`, `.aseprite`, Path A) |
| 9 | `world_pipeline` | `action` (`generate_map\|validate_map\|build_roster\|install_sdk`), `source_path?`, `inline_manifest_json?`, `out_path?`, `biome?`, `players?`, `seed?`, `grid?`, `cell_size?`, `splat_size?`, `budget_mode?`, `force?`, `with_template?`, `with_2d_template?`, `clean?` | Deterministic `vsmap/1` maps, `vsroster/1` Dual-Atlas SB builds, and clean-room jailed `install-sdk` |
| 10 | `scene_headless_capture` | `map_name?`, `vfx_preset?`, `playtest_scenario?`, `mode?` (`headless\|vulkan`), `out_dir?`, `water_enhanced?`, `foliage_wind?`, `rotor_demo?`, `searchlights_enabled?`, `vpl_light_steps?`, `sonic_wave?`, `laser_beam?`, `burrow_demo?`, `jumpjet_demo?`, `presenter_mode?`, `check_liveness?`, `include_image?` | Runs `scripts/headless_scene_critic.py` for `640×360` `2×2` proof boards, `tactical_state`, `vsplaytest/1`, and `liveness` |
| 11 | `sim_run_probe` | `factions?`, `ticks?` (`10..2400`), `map?`, `seed?`, `forensics_out?`, `forensics_window?` (`4..2048`) | Runs deterministic headless RTS `sim-probe` + optional `vssyncforensics/1` ring trace export |
| 12 | `sim_diff_forensics` | `trace_a_path?`, `trace_b_path?`, `trace_a_json?`, `trace_b_json?` | Diffs two `vssyncforensics/1` traces via `scripts/lockstep_forensics.py` to pinpoint exact desync tick & subsystem |

## 2. MCP Resources (`13` Static URIs + `4` URI Templates)

- **Static Capabilities & Rules (`3`):** `voxelstack://capabilities/index`, `voxelstack://capabilities/invariants`, `voxelstack://capabilities/composability`.
- **Static Live Catalogs (`10`):** `voxelstack://catalog/vfx_presets`, `voxelstack://catalog/vfx_ramps`, `voxelstack://catalog/materials`, `voxelstack://catalog/biomes`, `voxelstack://catalog/body_plans`, `voxelstack://catalog/motion_primitives`, `voxelstack://catalog/tactical_2d`, `voxelstack://catalog/presenter_viewmodes`, `voxelstack://catalog/diagnostics`, `voxelstack://catalog/gates`.
- **Parameterized Templates (`4`):**
  - `voxelstack://capabilities/{domain}` — deep contract for any of the `12` domains.
  - `voxelstack://schemas/{schema_id}` — machine-readable contract for `vscsg2`, `vsply1`, `vsvfx1`, `vst2d1`, `vsmap1`, `vsroster1`, `vssyncforensics1`.
  - `voxelstack://skills/{skill_name}` — reads `SKILL.md` for any of the `7` installed skills.
  - `voxelstack://cookbook/{recipe_id}` — reads any of the `6` multi-system composability recipes.

## 3. MCP Mastery Prompts (`7` Parameterized Playbooks)

| Prompt Name | Arguments | Playbook Workflow |
| :--- | :--- | :--- |
| `craft_hero_asset` | `role`, `biome`, `style_brief` | Introspect -> `craft_build_asset` -> `craft_tournament` -> `craft_audit_asset` + Vision -> `craft_auto_repair` -> `craft_export_bundle` (`hd_subpixel_2x`) |
| `craft_pixelfx_effect` | `effect_brief`, `base_preset`, `ramp` | Inspect `vfx_presets`/`vfx_ramps` -> `craft_audit_vfx` -> 15-row defect critique -> `craft_auto_repair` -> `craft_export_bundle(spritesheet)` |
| `compose_2d_tactical_battlefield` | `biome`, `tactical_features` | Inspect `tactical_2d`/`composability` -> `world_pipeline(generate_map)` -> `craft_export_bundle(terrain_2d)` -> `scene_headless_capture` w/ toggles |
| `build_rts_map_and_roster` | `biome`, `players`, `factions` | `world_pipeline(generate_map + validate_map + build_roster)` -> `sim_run_probe` -> verify `Shadow SB <= 13/16` |
| `import_to_voxel_stack` | `source_kind`, `target_track` | `craft_build_asset(import_3d\|import_vox\|import_slices\|refine_ref)` -> orientation review -> `craft_audit_asset` -> `craft_export_bundle` |
| `debug_lockstep_desync` | `trace_a_path`, `trace_b_path` | `sim_run_probe(forensics_out=...)` -> `sim_diff_forensics` -> isolate subsystem (`units..rng`) without touching frozen `rts_template/` |
| `verify_and_ship_cleanroom` | `target_track`, `out_dir` | `world_pipeline(install_sdk)` -> `scene_headless_capture` / `sim_run_probe` -> verify `0` orphans, `VRAM <= 262,144 B`, `0 B` frozen diff |

## 4. Affordance Envelope & Error Self-Recovery

- **Success envelope:** Every tool JSON includes `next_actions` (`1..3` suggested follow-up calls) and `related_resources` (`1..2` `voxelstack://` URIs).
- **Recoverable domain errors (`isError: true`):** `ToolDomainError` returns `{"ok": false, "error": "...", "valid_values": [...], "fix_resource": "voxelstack://..."}` so agents self-correct on the next turn without trial-and-error guessing.
- **Protocol errors:** Unknown methods, malformed URIs, or traversal attempts return standard JSON-RPC errors (`-32601` / `-32602`) without crashing the server loop.
