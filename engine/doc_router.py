"""Heading-anchored documentation router shared by CLI (`doc-route`) and REST API v2."""

from __future__ import annotations

from pathlib import Path
import re
from typing import Any

DOC_ROUTE_DESCRIPTIONS: dict[str, str] = {
    "ply": "Declarative slice DSL vsply/1 (ascii_grid, loft, cut, engrave, solid_interior) & --biome aesthetic_qa",
    "csg": "CSG vscsg/1-2 primitives, material_id LUT, BODY_PLANS, --biome aesthetic_qa & agent_loop repair",
    "aseprite": "Aseprite clips[], slices import/export & hot-watch",
    "map": "Deterministic vsmap/1 Q22.10 maps & Q10-FIM validation",
    "roster": "Asset role validation & vsroster/1 Dual-Atlas SB budget",
    "vfx": "VoxelVfxDirector 5-axis GPU particle recipes, declarative 2D pixel VFX (vsvfx/1) & agent_loop/aesthetic_qa",
    "spritesheet": "Path A SpriteStack2D/Batch2D & 2D spritesheet .tres export",
    "tileset": "Voxel-baked 2D tilesets (wang16/blob47), TileMapLayer export, VoxelTerrainCanvas2D (vst2d/1) & headless_scene_critic.py (G35)",
    "terrain2d": "Alias for 'tileset' (VoxelTerrainCanvas2D vst2d/1, template_2d, WebGL2 editor & headless_scene_critic.py G35)",
    "tilemap": "Alias for 'tileset' (export-tileset & export-map-2d)",
    "skill": "Official 2D Sprite-Stacking Craft SKILL.md",
    "stacking": "Alias for 'skill' (SKILL.md)",
    "skills": "Alias for 'skill' (5-skill Agent Skills Suite, npx installer, scripts/voxelstack_mcp.py & aesthetic_qa/agent_loop)",
}

DOC_ROUTE_TOPICS: tuple[str, ...] = tuple(DOC_ROUTE_DESCRIPTIONS.keys())

_FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})")
_HEADING_RE = re.compile(r"^(#{1,6})\s+(.*)$")


def list_doc_route_topics() -> list[str]:
    """Return all supported doc-route topic identifiers in display order."""
    return list(DOC_ROUTE_TOPICS)


def _strip_blank_edges(lines: list[str]) -> list[str]:
    lo = 0
    hi = len(lines)
    while lo < hi and not lines[lo].strip():
        lo += 1
    while hi > lo and not lines[hi - 1].strip():
        hi -= 1
    return lines[lo:hi]


def _extract_heading_section(
    path: Path,
    heading_prefix: str,
    *,
    stop_heading_prefix: str | None = None,
) -> list[str]:
    """Extract a Markdown section starting at `heading_prefix` until next heading of same/higher level.

    Fenced code blocks (` ``` ` / `~~~`) are tracked so `#` comments inside code are never treated as headings.
    """
    if not path.is_file():
        raise FileNotFoundError(f"Documentation file not found: {path}")

    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except UnicodeDecodeError as exc:
        raise ValueError(f"Documentation file is not valid UTF-8: {path}: {exc}") from exc
    in_fence = False
    fence_char = ""
    fence_len = 0
    start_idx: int | None = None
    start_level = 0
    end_idx = len(lines)

    for idx, line in enumerate(lines):
        fm = _FENCE_RE.match(line)
        if fm:
            marker = fm.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len and line.strip() == marker:
                in_fence = False
            continue
        if in_fence:
            continue

        hm = _HEADING_RE.match(line)
        if not hm:
            continue
        level = len(hm.group(1))
        if start_idx is None:
            if line.startswith(heading_prefix):
                start_idx = idx
                start_level = level
        else:
            if stop_heading_prefix and line.startswith(stop_heading_prefix):
                end_idx = idx
                break
            if level <= start_level:
                end_idx = idx
                break

    if start_idx is None:
        return [f"[missing section '{heading_prefix}' in {path.name}]"]

    # Trim trailing horizontal rule separator (`---`) and blank lines.
    out = _strip_blank_edges(lines[start_idx:end_idx])
    while out and out[-1].strip() == "---":
        out.pop()
    return _strip_blank_edges(out)


def _extract_bullet_block(lines: list[str], prefix: str) -> list[str]:
    """Extract a top-level bullet or numbered item starting with `prefix` and its indented continuation lines."""
    start_idx: int | None = None
    for idx, line in enumerate(lines):
        if line.startswith(prefix):
            start_idx = idx
            break
    if start_idx is None:
        return []
    out = [lines[start_idx]]
    for line in lines[start_idx + 1 :]:
        if line.startswith((" ", "\t")):
            out.append(line)
        else:
            break
    return _strip_blank_edges(out)


def _extract_roster_text(readme_doc: Path, builder_doc: Path) -> str:
    sections: list[str] = []

    map_sec = _extract_heading_section(readme_doc, "### 16. Production RTS Maps")
    roster_bullet = _extract_bullet_block(map_sec, "- **Batch Faction Roster Pipeline")
    if roster_bullet:
        sections.append("# vsroster/1 Batch Faction Roster Pipeline")
        sections.extend(roster_bullet)

    build_roster_cmds = [ln for ln in map_sec if "cli.py build-roster" in ln and not ln.lstrip().startswith("-")]
    if build_roster_cmds:
        sections.append("")
        sections.append("CLI:")
        for cmd in build_roster_cmds:
            sections.append(f"  {cmd.strip()}")

    rules_sec = _extract_heading_section(builder_doc, "## 1. Hard Rules")
    budget_rule = _extract_bullet_block(rules_sec, "7. **Shadow-Tier Budget Discipline")
    if budget_rule:
        sections.append("")
        sections.append("Shadow-Tier Budget Discipline:")
        sections.extend(budget_rule)

    if not sections:
        return "[missing roster section]"
    return "\n".join(_strip_blank_edges(sections))


def get_doc_route_schema(topic: str) -> dict[str, Any]:
    """Return compact machine-readable schema JSON for a validated doc-route topic."""
    t = str(topic or "").strip().lower()
    if t not in DOC_ROUTE_DESCRIPTIONS:
        raise ValueError(f"Unknown doc-route topic '{topic}'. Valid topics: {', '.join(DOC_ROUTE_TOPICS)}")

    if t == "ply":
        from engine import ply_dsl as engine_ply

        return engine_ply.get_ply_schema_json()
    if t == "csg":
        return {
            "schema": "vscsg/2",
            "body_plans": ["biped_trooper", "quadruped_mech", "tracked_hull", "vtol_craft", "turret_bunker"],
            "ops": [
                "box",
                "chamfer_box",
                "wedge",
                "cylinder",
                "tube",
                "capsule",
                "polygon_extrude",
                "sphere",
                "ellipsoid",
                "voxel_list",
                "smooth_blend",
            ],
            "cli": "python3 cli.py build-csg <spec.json> --out <dir> [--ref ref.png --fit]",
            "mcp_tools": ["craft_tournament", "craft_audit_asset", "craft_auto_repair", "craft_export_bundle"],
            "closed_loop": {
                "aesthetic_qa": "engine/aesthetic_qa.py (--biome on author-check/look-round, <=1536px tournament)",
                "agent_loop": "engine/agent_loop.py (HeadlessCraftSession vscraftsession/1, auto_repair_spec)",
            },
        }
    if t == "roster":
        return {
            "schema": "vsroster/1",
            "limits": {"impostor_sb": 64, "shadow_sb": 16},
            "cli": "python3 cli.py build-roster <manifest.json> [--out <dir>]",
        }
    if t == "map":
        return {
            "schema": "vsmap/1",
            "cli": "python3 cli.py generate-map --biome <biome> --players <2..8> --out <file.vsmap.json>",
        }
    if t == "spritesheet":
        return {
            "topic": "spritesheet",
            "path_a": "python3 cli.py export-path-a <in.vsvox> --out <dir> [--scale 1.0] [--no-dedup]",
            "sheet": "python3 cli.py export-spritesheet <in.vsvox> --out <dir> --dirs 16",
        }
    if t == "vfx":
        return {
            "topic": "vfx",
            "description": DOC_ROUTE_DESCRIPTIONS[t],
            "mcp_tools": ["craft_audit_vfx", "craft_tournament", "craft_auto_repair", "scene_headless_capture"],
            "closed_loop": {
                "aesthetic_qa": "engine/aesthetic_qa.py (homogeneous vsvfx/1 tournament)",
                "agent_loop": "engine/agent_loop.py (4-stage VFX auto_repair_spec)",
            },
        }
    if t in ("tileset", "terrain2d", "tilemap"):
        return {
            "topic": "tileset",
            "aliases": ["terrain2d", "tilemap"],
            "biomes": ["temperate", "desert", "arctic", "archipelago", "urban_ruins"],
            "modes": ["wang16", "blob47"],
            "maps": ["normal", "depth", "ao"],
            "export_tileset": "python3 cli.py export-tileset --biome <biome> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--angles 1|4] [--maps normal,depth,ao] [--seed 42] [--godot-res-dir res://...]",
            "export_map_2d": "python3 cli.py export-map-2d <map.vsmap.json> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--seed 42] [--godot-res-dir res://...]",
            "export_terrain_2d": "python3 cli.py export-terrain-2d <map.vsmap.json> --out <dir> [--yaw-deg DEG] [--pitch-deg DEG] [--pixel-scale SCALE] [--state-json <preset.vst2d.json>] [--godot-res-dir res://...] [--no-bundle-scripts]",
            "api_export_canvas2d": "POST /api/v2/maps/export-canvas2d",
            "api_maps_load": "GET /api/v2/maps/load?map_path=<path>",
            "api_maps_props": "GET /api/v2/maps/props",
            "install_2d_template": "python3 cli.py install-sdk --out <dir>/addons/voxel_path_b --with-2d-template [--clean]",
            "web_editor": {
                "module": "frontend/modules/track_b_editor_gl.js",
                "service_worker_cache": "voxelstack-shell-v285",
                "textures": 7,
                "undo_steps": 20,
            },
            "scene_critic": {
                "script": "scripts/headless_scene_critic.py",
                "proof_board": "640x360 2x2 (1292x764 px)",
                "gate": "G35",
                "scope": "Studio Repo Only",
            },
            "mcp_tools": ["scene_headless_capture", "sim_run_probe"],
            "closed_loop": {
                "aesthetic_qa": "engine/aesthetic_qa.py (BIOME_CONFIGS 2D Track B contrast)",
                "agent_loop": "engine/agent_loop.py (HeadlessCraftSession vscraftsession/1)",
            },
            "godot_runtime": {
                "tilemap_nodes": ["WaterLayer", "GroundLayer", "RoadLayer", "CliffLayer1", "CliffLayer2"],
                "canvas_texture": ["diffuse_texture", "normal_texture"],
                "terrain_canvas_2d": "VoxelTerrainCanvas2D",
                "shader": "voxel_terrain_canvas2d.gdshader",
                "template_2d": "adapters/godot/template_2d/Game2DStarterScene.tscn",
                "state_schema": "vst2d/1",
                "optional_state_fields": ["point_lights", "tactical", "searchlights", "lighting.vpl_light_steps"],
                "unified_features": {
                    "point_lights": "u_point_lights[16] (+0 DC)",
                    "searchlights": "u_searchlights[4] (SWEEP/CIRCLE/FOLLOW/STATIC, +0 DC, query_searchlight_reveal)",
                    "tactical_waves": "u_tactical_waves[4] (FoW-safe sonic refraction & laser beams, +0 DC, 0 B VRAM)",
                    "vpl_light_steps": "chroma-preserving stepped lighting (0 disabled, 2..32)",
                    "per_pixel_occlusion": "heights_wet_tex + X-Ray tag_byte=4",
                    "terrain_conforming_shadows": "top-down march + 5..48 sun taps + 360° MultiMesh swarms",
                    "tactical_layer": "fow_tex (R8) + 2-bit 256^2 tread_tex (R8) + u_tactical_rings[16]",
                    "height_pyramid": "2-level conservative L1/L2 (FixAABB + Analytical 2D Grid DDA, MAX_MARCH_STEPS=512)",
                },
                "methods": [
                    "carve_crater",
                    "set_point_lights",
                    "sync_point_lights_to_batch",
                    "set_fow_enabled",
                    "reveal_fow_circle",
                    "stamp_tread_segment",
                    "set_tactical_rings",
                    "sync_sprite_stack_units",
                    "sync_batch_2d",
                    "export_scene_state_dict",
                    "import_scene_state_dict",
                    "save_state_json",
                    "load_state_json",
                ],
                "draw_calls": 1,
                "vram_bytes_129": 249418,
                "vram_budget_bytes": 262144,
                "rotation": "360°",
            },
        }
    if t in ("skill", "stacking", "skills"):
        return {
            "topic": "skill",
            "aliases": ["stacking", "skills"],
            "skills": [
                {
                    "name": "voxelstack-studio",
                    "purpose": "Studio quick-start onboarding, 2D vs 3D track router, CLI map & verification gates",
                },
                {
                    "name": "voxelstack-sprite-stacking",
                    "purpose": "Asset authoring & QA for .vsvox, vscsg/2, vsply/1, .aseprite, author-check & Path A slices",
                },
                {
                    "name": "voxelstack-2d-engine",
                    "purpose": "Unified 2D engine: SpriteStack2D, SpriteStackBatch2D, VoxelTerrainCanvas2D & vst2d/1",
                },
                {
                    "name": "voxelstack-godot-path-b",
                    "purpose": "Godot 4 Path B 3D runtime (VoxelViewportRig, VFX) & deterministic RTS Lockstep",
                },
                {
                    "name": "voxelstack-maps-rosters-web",
                    "purpose": "vsmap/1 maps, vsroster/1 faction rosters, REST API v2, WebGL2 editor & single-HTML export",
                },
            ],
            "install": [
                "npx skills add NaJiKuN/sprite-stack-studio",
                "npx github:NaJiKuN/sprite-stack-studio install",
                "npx voxelstack-skills install",
            ],
            "mcp_server": {
                "script": "scripts/voxelstack_mcp.py",
                "scope": "Studio Repo Only",
                "transport": "stdio JSON-RPC 2.0 (pure stdlib, OS fd=1 isolated)",
                "allow_dir_flag": "--allow-dir <game_dir>",
                "allow_dir_env": "VOXELSTACK_MCP_ALLOWED_DIRS",
                "tools": [
                    "studio_route_doc",
                    "craft_tournament",
                    "craft_audit_asset",
                    "craft_audit_vfx",
                    "craft_auto_repair",
                    "craft_export_bundle",
                    "scene_headless_capture",
                    "sim_run_probe",
                ],
            },
            "closed_loop_craft": {
                "aesthetic_qa": "engine/aesthetic_qa.py",
                "agent_loop": "engine/agent_loop.py",
                "scene_critic": "scripts/headless_scene_critic.py",
                "gate": "G35",
            },
        }
    return {"topic": t, "description": DOC_ROUTE_DESCRIPTIONS[t]}


def resolve_doc_route(topic: str, root_dir: Path) -> dict[str, Any]:
    """Resolve a doc-route topic to heading-anchored Markdown text and schema metadata."""
    t = str(topic or "").strip().lower()
    if t not in DOC_ROUTE_DESCRIPTIONS:
        raise ValueError(f"Unknown doc-route topic '{topic}'. Valid topics: {', '.join(DOC_ROUTE_TOPICS)}")

    root = Path(root_dir)
    builder_doc = root / "docs" / "AI_MODEL_BUILDER_CONTRACT.md"
    godot_doc = root / "adapters" / "godot" / "README_GODOT4.md"
    readme_doc = root / "README.md"
    skill_doc = root / "skills" / "voxelstack-sprite-stacking" / "SKILL.md"

    schema_obj = get_doc_route_schema(t)
    source = ""
    text = ""

    if t in ("skill", "stacking", "skills"):
        source = "skills/voxelstack-sprite-stacking/SKILL.md"
        if not skill_doc.is_file():
            raise FileNotFoundError(f"Documentation file not found: {skill_doc}")
        try:
            text = skill_doc.read_text(encoding="utf-8").strip()
        except UnicodeDecodeError as exc:
            raise ValueError(f"Documentation file is not valid UTF-8: {skill_doc}: {exc}") from exc
        footer_lines = [
            "",
            "---",
            "",
            "## VoxelStack Studio Agent Skills Suite (5 Skills)",
            *[f"- `{entry['name']}` — {entry['purpose']}" for entry in schema_obj["skills"]],
            "",
            "Install commands:",
            *[f"- `{cmd}`" for cmd in schema_obj["install"]],
            "",
            "## Headless Closed-Loop Craft & MCP (`v1.6.9`, Studio Repo Only)",
            "- MCP server (`scripts/voxelstack_mcp.py`, pure stdlib stdio JSON-RPC 2.0, `--allow-dir <game_dir>`): `studio_route_doc`, `craft_tournament`, `craft_audit_asset`, `craft_audit_vfx`, `craft_auto_repair`, `craft_export_bundle`, `scene_headless_capture`, `sim_run_probe`.",
            "- Critic & repair: `engine/aesthetic_qa.py` (`--biome` on `author-check`/`look-round`, `<=1536 px` tournament), `engine/agent_loop.py` (`HeadlessCraftSession`, `max_iters<=4`, `auto_repair_spec`).",
            "- In-situ Godot scene critic: `scripts/headless_scene_critic.py` (`--mode headless|vulkan`, `640x360` `2x2` proof board, Gate `G35`); `engine/` and `scripts/` are Studio Repo Only (excluded from `npx voxelstack-skills`).",
        ]
        text = text + "\n" + "\n".join(footer_lines)
    elif t == "ply":
        source = "dynamic:engine.ply_dsl"
        lines = [
            "# vsply/1 Declarative Slice DSL",
            "CLI: python3 cli.py build-ply <spec.json> --out <dir>",
            "Loop: python3 cli.py author-check <spec.json> --role <role> [--biome temperate|desert|arctic|urban_ruins|archipelago]",
            "Ops:",
        ] + [f"  - {k}: {v}" for k, v in schema_obj["ops"].items()] + [
            "Guards: " + ", ".join(schema_obj["guards"]),
        ]
        text = "\n".join(lines)
    elif t == "csg":
        source = "docs/AI_MODEL_BUILDER_CONTRACT.md"
        s1 = _extract_heading_section(builder_doc, "## 1. Hard Rules")
        s2 = _extract_heading_section(builder_doc, "## 2. Supported CSG Primitives")
        s3 = _extract_heading_section(builder_doc, "## 3. Canonical")
        out = s1 + [""] + s2 + [""] + s3
        out.append("")
        out.append("BODY_PLANS: biped_trooper, quadruped_mech, tracked_hull, vtol_craft, turret_bunker")
        text = "\n".join(_strip_blank_edges(out))
    elif t == "aseprite":
        source = "README.md + docs/AI_MODEL_BUILDER_CONTRACT.md"
        ase_sec = _extract_heading_section(readme_doc, "### 15. Bidirectional")
        # Keep the concise Aseprite bridge overview + CLI workflow from README ### 15.
        # (Stop before the unrelated vscsg/2 JSON block inside ### 15.)
        ase_lines: list[str] = []
        for ln in ase_sec:
            if ln.strip() == "```json":
                break
            ase_lines.append(ln)
        ase_lines = _strip_blank_edges(ase_lines)
        wf_sec = _extract_heading_section(builder_doc, "## 7. Closed-Loop Workflow")
        slices_item = _extract_bullet_block(wf_sec, "3. **2D Sprite-Stacking Slices / `.aseprite`")
        if slices_item:
            ase_lines.extend(["", "Live Slice / `.aseprite` Authoring:", *slices_item])
        text = "\n".join(_strip_blank_edges(ase_lines))
    elif t == "map":
        source = "README.md"
        text = "\n".join(_extract_heading_section(readme_doc, "### 16. Production RTS Maps"))
    elif t == "roster":
        source = "README.md + docs/AI_MODEL_BUILDER_CONTRACT.md"
        text = _extract_roster_text(readme_doc, builder_doc)
    elif t == "vfx":
        source = "docs/AI_MODEL_BUILDER_CONTRACT.md"
        text = "\n".join(_extract_heading_section(builder_doc, "## 6. `VoxelVfxDirector`"))
    elif t in ("tileset", "terrain2d", "tilemap"):
        source = "dynamic:engine.tileset_exporter"
        text = "\n".join([
            "# Voxel-Baked 2D Tilesets, TileMapLayer Export & VoxelTerrainCanvas2D",
            "Aliases: tileset, terrain2d, tilemap",
            "",
            "## CLI",
            "- Tileset export:",
            "  python3 cli.py export-tileset --biome <biome> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--angles 1|4] [--maps normal,depth,ao] [--seed 42] [--godot-res-dir res://...]",
            "- vsmap/1 -> 2D TileMapLayer scene export:",
            "  python3 cli.py export-map-2d <map.vsmap.json> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--seed 42] [--godot-res-dir res://...]",
            "- vsmap/1 -> Track B VoxelTerrainCanvas2D scene bundle export (CLI & REST API):",
            "  python3 cli.py export-terrain-2d <map.vsmap.json> --out <dir> [--yaw-deg DEG] [--pitch-deg DEG] [--pixel-scale SCALE] [--state-json <preset.vst2d.json>] [--godot-res-dir res://...] [--no-bundle-scripts]",
            "  POST /api/v2/maps/export-canvas2d (returns portable .zip bundle, preview_png_b64, state_json vst2d/1 dict, metadata)",
            "- Biomes: temperate, desert, arctic, archipelago, urban_ruins",
            "- Autotile modes: wang16 (16 cardinal masks + variations/ramps/bridges), blob47 (canonical 47-state MATCH_CORNERS_AND_SIDES)",
            "",
            "## Godot 4.4 TileMapLayer / CanvasTexture Contract",
            "- Elevations: default 42.8 deg (16x11), plus 48.59 deg (16x12) and 90.0 deg (16x16); `(atlas_cell_h - tile_d_px)` is always even to prevent half-pixel seams.",
            "- Outputs: `<name>_diffuse.png`, `<name>_normal.png` (+up Godot 4 canvas.glsl for PointLight2D), `<name>_depth.png`, `<name>_ao.png`, `<name>_tileset.tres`, `<name>_tileset.json`, `<name>_preview.png`.",
            "- Standalone vs project `.tres`: omitting `--godot-res-dir` embeds `SubResource(\"Image\")` + `SubResource(\"ImageTexture\")` inside `CanvasTexture` so `ResourceLoader.load()` works without prior `.import`; setting `--godot-res-dir res://...` emits `ExtResource(\"Texture2D\")`.",
            "- Layers in `<map>_2d.tscn`: stacked `TileMapLayer` nodes (`WaterLayer`, `GroundLayer`, `RoadLayer`, `CliffLayer1`, `CliffLayer2`, `y_sort_enabled = true`) + `SpriteStackBatch2D` for map props, `physics_layer_0`, `navigation_layer_0`, and `terrain_set_0` (`MATCH_CORNERS_AND_SIDES`).",
            "",
            "## Track B: VoxelTerrainCanvas2D (Live 2D Canvas Terrain, v1.6.0)",
            "- Files bundled in `addons/sprite_stack_2d/` (never inside `voxel_path_b/`): `VoxelTerrainCanvas2D.gd` + `voxel_terrain_canvas2d.gdshader`.",
            "- Renders full-map 2.5D voxel terrain in **1 DC** with live **360°** rotation/elevation (`15°..80°`, `pixel_scale ∈ [1.0..8.0]`) and **`249,418 B <= 262,144 B (256 KB)`** VRAM on `129×129` maps.",
            "- Unified point lights (`+0 DC`): shared `u_point_lights[16]` (`u_point_light_pos_rad` / `u_point_light_col_int`) across `voxel_terrain_canvas2d.gdshader` and `sprite_stack_fast.gdshader` (added after `Oklab ΔL=0` & Palette Lock; `set_point_lights()`, `sync_point_lights_to_batch()`).",
            "- Per-pixel cliff occlusion & X-Ray (`tag_byte=4`): shares `heights_wet_tex` + `terrain_cam_yaw_rad` with `SpriteStack2D` / `MultiMesh` swarms (`+0 B` VRAM); encodes `tag_byte=4` (`encode_xray_alpha_tag` / `decode_xray_alpha_tag`) so `Bayer4x4` X-Ray never turns into a black outline blob.",
            "- Terrain-conforming shadows & `360°` MultiMesh swarms: top-down relative-Z march + bisection + adaptive `5..48` sun-occlusion taps + analytical `shadow_rect` padding; `sync_batch_2d(batch, units, swarm_specs)` keeps `SpriteStack2D` units, `point_lights`, `tactical` state, and `update_swarm_camera_and_sun()` `MultiMesh` swarms (`free_pool` reuse, `INSTANCE_CUSTOM`) synced across `360°`.",
            "- Hybrid tactical layer (`+0 DC`): `fow_tex` (`129×129 FORMAT_R8`, pre-split `explored/visible` 4-tap filter preventing false `EXPLORED` halos), 2-bit packed `256²` `tread_tex` (`64×256 FORMAT_R8`, monotonic `maxi`, `stamp_tread_segment()`), and terrain-wrapping vector rings `u_tactical_rings[16]` (`set_tactical_rings()`).",
            "- 2-level conservative height pyramid (`P1`, `use_height_pyramid = true`): `pyr_l1_tex` (`8×8` blocks) + `pyr_l2_tex` (`32×32` blocks, `FORMAT_RF`, `+1,088 B` -> `249,418 B <= 256 KB`) with `FixAABB + Analytical 2D Grid DDA` (`MAX_MARCH_STEPS = 512`), signed-zero/negative-dir guards, partial BFS rebuilds on `carve_crater()`, and bit-exact parity vs linear marching.",
            "- Playable `2D-Native` starter template: `adapters/godot/template_2d/Game2DStarterScene.tscn` with 3 pre-baked Path A assets (`grizzly_v2`, `trooper`, `pine_tree`), installable via `python3 cli.py install-sdk --out <dir>/addons/voxel_path_b --with-2d-template [--clean]`.",
            "- Live WebGL2 Track B scene editor (`frontend/modules/track_b_editor_gl.js`, `sw.js` `voxelstack-shell-v285`): 7-texture GLSL ES 3.00 mirror of `U3+P1`, sculpt brushes (`Raise/Lower/Smooth/Flatten/Road/Crater + BFS`), `20`-step `Undo/Redo`, RFC-1950 chunked zlib, `GET /api/v2/maps/load?map_path=...`, and `GET /api/v2/maps/props`.",
            "- Headless/Vulkan scene critic (`scripts/headless_scene_critic.py`, Gate `G35`, Studio Repo Only): captures deterministic `640×360` `2×2` proof boards (`1292×764 px`), checks `scene_contrast_de >= 0.12`, 3-part dusk PointLight gain `>= 0.04`, `vfx_diff_px > 40`, and `vram_bytes == 249,418`.",
            "- Save/Load State Schema (`vst2d/1`): `export_scene_state_dict(units_meta)`, `import_scene_state_dict(state, reload_map_if_needed, base_dir)`, `save_state_json(path, units_meta)`, `load_state_json(path)` — stores `map_path`, `biome`, `camera` (`center_vs`, `yaw_deg`, `pitch_deg ∈ [15..80]`, `pixel_scale ∈ [1.0..8.0]`), `voxel`, `lighting`, `occlusion`, deterministic `craters[]` (`<= 64`), `units[]` (`<= 128`), plus optional `point_lights[]` (`<= 16`, omitted when empty) and `tactical` (`fow_enabled`, `rings[] <= 16`, omitted when default empty).",
        ])
    else:  # spritesheet
        source = "adapters/godot/README_GODOT4.md"
        text = "\n".join(_extract_heading_section(godot_doc, "## 1. Path A & Path A+"))

    return {
        "ok": True,
        "topic": t,
        "description": DOC_ROUTE_DESCRIPTIONS[t],
        "source": source,
        "text": text,
        "schema": schema_obj,
    }
