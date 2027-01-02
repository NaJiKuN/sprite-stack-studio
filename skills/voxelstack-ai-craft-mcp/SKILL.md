---
name: voxelstack-ai-craft-mcp
description: >-
  Drive VoxelStack Studio headlessly via the pure-stdlib MCP server
  (scripts/voxelstack_mcp.py: 12 orthogonal tools, 13 static Resources, 4 URI
  Templates, 7 Mastery Prompts), live studio_introspect (engine/capabilities.py),
  Anti-Goodhart dual verification (aesthetic_qa + Vision critique +
  craft_auto_repair + headless_scene_critic), and npx voxelstack-skills
  mcp-config. Do NOT use for generic MCP servers or non-VoxelStack workflows.
---

# VoxelStack AI Craft Loop & MCP Trinity (`2024-11-05`)

Use this skill whenever an AI agent is operating **VoxelStack Studio** headlessly via MCP (`scripts/voxelstack_mcp.py`), introspecting live capabilities (`engine/capabilities.py`), running closed-loop asset/VFX craft & repair (`aesthetic_qa`, `agent_loop`, `headless_scene_critic.py`), or setting up MCP configs (`npx voxelstack-skills mcp-config`).

> **Dual-Context Scope:** `scripts/voxelstack_mcp.py`, `engine/capabilities.py`, `engine/aesthetic_qa.py`, `engine/agent_loop.py`, and `scripts/headless_scene_critic.py` live in the **Studio Repo Only** (never bundled into exported game projects). When working on an external game repo, launch MCP with `--allow-dir <game_dir>` (or `VOXELSTACK_MCP_ALLOWED_DIRS`) using the Studio path recorded in `addons/voxel_path_b/STUDIO_CLI.json`.

## 1. Golden First-Call Rule (Low-Token Context Economy)

Never guess CLI flags, enum values, presets, ramps, repair codes, or schema fields from memory:

1. **Orient (`< 1.2 KB`):** Call `studio_introspect(domain="all", detail="index")` or read `voxelstack://capabilities/index`.
2. **Pull One Domain Contract (`< 6 KB`):** Call `studio_introspect(domain="<domain>", detail="contract")` or read `voxelstack://catalog/<name>` / `voxelstack://schemas/<id>`.
3. **Load a Playbook Prompt:** Call `prompts/get` for one of the `7` structured Mastery Prompts (`craft_hero_asset`, `craft_pixelfx_effect`, `compose_2d_tactical_battlefield`, `build_rts_map_and_roster`, `import_to_voxel_stack`, `debug_lockstep_desync`, `verify_and_ship_cleanroom`).
4. **Follow Affordances:** Every tool reply returns compact `next_actions[]` and `related_resources[]`; every recoverable domain error (`isError: true`) returns `valid_values` and `fix_resource` for one-hop self-recovery.

## 2. Closed-Loop Craft Protocol (Anti-Goodhart Dual Verification)

```text
Discover (studio_introspect / Resources)
   --> Author (craft_build_asset: csg_plan | csg_raw | ply | import_* | refine_ref)
   --> Compete (craft_tournament: 2..5 variants, <= 1536 px 1x gameplay strip)
   --> Audit (craft_audit_asset w/ biome + motion_qa | craft_audit_vfx w/ preset + ramp)
   --> Vision Critique (inspect returned <= 1536 px PNG strip directly!)
   --> Repair (craft_auto_repair w/ include_before_after_image=True, max_iters <= 4)
   --> Export (craft_export_bundle: path_a hd_2x | spritesheet | single_html presenter | tileset | terrain_2d)
   --> In-Situ Proof (scene_headless_capture w/ tactical toggles + check_liveness | sim_run_probe + sim_diff_forensics)
```

**Anti-Goodhart Law:** Never declare an asset, VFX, or scene "done" from a single scalar metric. Always combine:
- Quantitative gates (`validate-asset`, `aesthetic_qa` biome contrast `weighted_de >= 0.12`, `motion_qa` `boil`/`ground_speed`, `visual_qa` `64 px` VFX clip/seam, `static_frame_liveness`), **AND**
- Direct visual inspection of the rendered contact strip / before-after diff / `640×360` `2×2` in-situ proof board.

## 3. Hard Security, Transport & Frozen-Core Guards

1. **OS `fd=1` Purity:** `scripts/voxelstack_mcp.py` redirects Python `sys.stdout` to `stderr` before importing engine modules so zero engine prints can corrupt JSON-RPC `stdout`. Supports dual framing (NDJSON & `Content-Length`), bounded at `2 MiB` per RPC message.
2. **Strict Path Jail (`--allow-dir`):** All read/write paths (including `world_pipeline(action="install_sdk")` and `sim_run_probe(forensics_out=...)`) are canonicalized via `realpath` against allowlisted roots and reject traversal, symlinks outside jail, and writes to forbidden paths (`docs/media`, `engine/vsvox.py`, `requirements.txt`, `voxel_path_b`, `rts_template`, `skills`).
3. **Vision Token Budget:** Every returned image is capped to `<= 1536 px` longest edge and `<= 1.9 MiB` base64 PNG so visual review never blows up context windows.
4. **Pure Stdlib MCP:** `0` external packages added to `requirements.txt` (`6` packages frozen).

## 4. One-Command Client Setup (`bin/voxelstack-skills.mjs`)

```bash
# Generate validated MCP config JSON for Antigravity, Claude Code, Cursor, Codex, or generic stdio
npx voxelstack-skills mcp-config --client antigravity --repo /path/to/sprite_stack_studio --allow-dir /path/to/your_game
npx voxelstack-skills mcp-config --client claude --repo /path/to/sprite_stack_studio --write

# Query live capabilities index or diagnose skills + MCP readiness
npx voxelstack-skills capabilities --domain all --detail index --json
npx voxelstack-skills doctor --json
```

Safety guard: `mcp-config` validates that `--repo` contains `scripts/voxelstack_mcp.py` and rejects relative `..` traversal or ephemeral `_npx` cache paths.

## 5. Progressive Reference Cards

- [MCP Trinity Reference (`12` Tools, `13+4` Resources, `7` Prompts)](./references/mcp_trinity_reference.md) — exact tool parameters, URI catalog, prompt arguments, and affordance/error envelope schema.
- [Diagnostic Repair & Anti-Goodhart Cookbook](./references/diagnostic_repair_cookbook.md) — complete `22`-code `REPAIR_HINTS` lookup (`Code -> Root Cause -> Trigger -> Exact Repair`), `aesthetic_qa` thresholds, `agent_loop` convergence/rollback, and in-situ scene critic checks.
