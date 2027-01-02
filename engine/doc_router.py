"""Heading-anchored documentation router shared by CLI (`doc-route`), REST API v2, and MCP."""

from __future__ import annotations

from pathlib import Path
import re
from typing import Any

DOC_ROUTE_DESCRIPTIONS: dict[str, str] = {
    "ply": "Declarative slice DSL vsply/1 (ascii_grid, loft, cut, engrave, solid_interior) & --biome aesthetic_qa",
    "csg": "CSG vscsg/1-2 (14 primitives incl. revolve, spline_tube & paint_stamp; 5 arch macros, 9 surface patterns, --weld-gaps & agent_loop repair)",
    "aseprite": "Aseprite clips[], slices import/export & hot-watch",
    "map": "Deterministic vsmap/1 Q22.10 maps & Q10-FIM validation",
    "roster": "Asset role validation & vsroster/1 Dual-Atlas SB budget",
    "vfx": "VoxelVfxDirector 3D GPU particle recipes & 2D declarative PixelFX (vsvfx/1, 24 presets, 25 ramps)",
    "pixelfx": "Declarative 2D PixelFX (vsvfx/1, 24 ALL_VFX_PRESETS, 25 VFX_RAMPS, 3-act timing, Bayer dithering & SpriteStackVfx2D)",
    "motion": "Composable 2D Kinematic Physics (SpriteStackMotion2D.gd: 18 classes / 10 primitives, Pose Layer Stack, LocomotionOverrideStack2D, Burrow & Jumpjet)",
    "tactical2d": "Unified 2D Tactical Terrain (6-layer Water/Wakes, Air Field/Grass, u_searchlights[4], vpl_light_steps, WAVE_SONIC/LASER & Game2DHud)",
    "presenter": "Sub-pixel 2x HD baking (--hd-subpixel-2x), PixelPresenter2D (4 modes), WebGL2 viewMode (5 modes) & D24 Depth Buckets",
    "forensics": "Non-invasive Lockstep Desync Forensics (vssyncforensics/1, RtsSyncForensics.gd, scripts/lockstep_forensics.py & sim-probe --forensics-out)",
    "aesthetic": "Quantitative Aesthetic QA (engine/aesthetic_qa.py), Volumetric 7-View Sightlines, Motion QA 2.0, 31 REPAIR_HINTS & Protected-Region Auto-Repair",
    "mcp": "Stdlib MCP 2024-11-05 Server (12 tools, 13 static Resources + 4 URI templates, 7 Prompts, 5 Micro-Directives & npx mcp-config)",
    "capabilities": "Live machine-readable capability introspection registry (engine/capabilities.py) & Zero-Omission reflection contract",
    "spritesheet": "Path A SpriteStack2D/Batch2D, 2x HD baking, --exterior-outline-only, .glb/.vox/package interop & lossless APNG",
    "tileset": "Voxel-baked 2D tilesets (wang16/blob47/--autotile-16-verified), TileMapLayer export, VoxelTerrainCanvas2D (vst2d/1) & headless_scene_critic.py",
    "terrain2d": "Alias for 'tileset' (VoxelTerrainCanvas2D vst2d/1, template_2d, WebGL2 Tactical Lab & headless_scene_critic.py)",
    "tilemap": "Alias for 'tileset' (export-tileset & export-map-2d)",
    "skill": "Official 2D Sprite-Stacking Craft SKILL.md",
    "stacking": "Alias for 'skill' (SKILL.md)",
    "skills": "Alias for 'skill' (7-skill Agent Skills Suite, npx voxelstack-skills installer & MCP 12-tool trinity)",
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
    """Return live machine-readable schema JSON backed by `engine/capabilities.py`."""
    from engine import capabilities as cap

    t = str(topic or "").strip().lower()
    if t not in DOC_ROUTE_DESCRIPTIONS:
        raise ValueError(f"Unknown doc-route topic '{topic}'. Valid topics: {', '.join(DOC_ROUTE_TOPICS)}")

    if t == "ply":
        return cap.get_schema_spec("vsply1")
    if t == "csg":
        spec = cap.get_schema_spec("vscsg2")
        return {
            **spec,
            "mcp_tools": ["craft_build_asset", "craft_tournament", "craft_audit_asset", "craft_auto_repair", "craft_export_bundle"],
            "closed_loop": {
                "aesthetic_qa": "engine/aesthetic_qa.py (--biome on author-check/look-round, <=1536px tournament)",
                "agent_loop": "engine/agent_loop.py (HeadlessCraftSession vscraftsession/1, auto_repair_spec)",
                "motion_qa": "engine/motion_qa.py (ground_speed, boil, clearance, --arcs/--focus/--changes)",
            },
        }
    if t == "roster":
        return cap.get_schema_spec("vsroster1")
    if t == "map":
        return cap.get_schema_spec("vsmap1")
    if t == "spritesheet":
        return {
            "topic": "spritesheet",
            "path_a": "python3 cli.py export-path-a <in.vsvox> --out <dir> [--scale 1.0] [--scale2x-sizes 1.5,2] [--hd-subpixel-2x] [--no-dedup]",
            "sheet": "python3 cli.py export-spritesheet <in.vsvox> --out <dir> --dirs 16 [--hd-subpixel-2x] [--maps normal,emissive,depth]",
            "single_html": "python3 cli.py export-single-html <in.vsvox> --out <viewer.html> [--mode webgl2|canvas2d] [--presenter nearest|sharp_bilinear|integer|crt_subtle]",
            "presenter_modes": [m["id"] for m in cap.PRESENTER_MODES],
        }
    if t in ("vfx", "pixelfx"):
        vfx_schema = cap.get_schema_spec("vsvfx1")
        vfx_cat = cap.get_catalog("vfx_presets")
        ramps_cat = cap.get_catalog("vfx_ramps")
        return {
            "topic": t,
            "description": DOC_ROUTE_DESCRIPTIONS[t],
            "vsvfx1": vfx_schema,
            "presets": sorted(vfx_cat["presets"].keys()),
            "ramps": ramps_cat["names"],
            "mcp_tools": ["craft_audit_vfx", "craft_tournament", "craft_auto_repair", "craft_export_bundle", "scene_headless_capture"],
            "closed_loop": {
                "aesthetic_qa": "engine/aesthetic_qa.py (homogeneous vsvfx/1 tournament)",
                "agent_loop": "engine/agent_loop.py (4-stage VFX auto_repair_spec)",
            },
        }
    if t == "motion":
        return cap.query_capabilities(domain="motion", detail="contract")["data"]
    if t == "tactical2d":
        return cap.query_capabilities(domain="terrain_2d", detail="contract")["data"]
    if t == "presenter":
        return cap.get_catalog("presenter_viewmodes")
    if t == "forensics":
        return cap.get_schema_spec("vssyncforensics1")
    if t == "aesthetic":
        return {
            "topic": "aesthetic",
            "biomes": cap.get_catalog("biomes")["names"],
            "repair_hints_count": cap.get_catalog("diagnostics")["count"],
            "repair_hints": cap.get_catalog("diagnostics")["codes"],
            "modules": ["engine/aesthetic_qa.py", "engine/agent_loop.py", "engine/motion_qa.py"],
            "mcp_tools": ["craft_audit_asset", "craft_auto_repair", "craft_tournament", "scene_headless_capture"],
        }
    if t == "mcp":
        return cap.query_capabilities(domain="mcp", detail="full")["data"]
    if t == "capabilities":
        return cap.query_capabilities(domain="all", detail="index")
    if t in ("tileset", "terrain2d", "tilemap"):
        t2 = cap.introspect_tactical_2d()
        sw_cache, _ = cap._read_sw_cache_version()
        return {
            "topic": "tileset",
            "aliases": ["terrain2d", "tilemap"],
            "biomes": cap.get_catalog("biomes")["names"],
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
                "service_worker_cache": sw_cache,
                "textures": 7,
                "undo_steps": 20,
            },
            "scene_critic": {
                "script": "scripts/headless_scene_critic.py",
                "proof_board": "640x360 2x2 (1292x764 px)",
                "gate": "G35-G36",
                "scope": "Studio Repo Only",
            },
            "mcp_tools": ["scene_headless_capture", "craft_export_bundle", "world_pipeline", "sim_run_probe"],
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
                "optional_state_fields": ["point_lights", "tactical", "water", "foliage", "searchlights", "lighting.vpl_light_steps"],
                "unified_features": {
                    "point_lights": "u_point_lights[16] (+0 DC)",
                    "searchlights": "u_searchlights[4] (SWEEP/CIRCLE/FOLLOW/STATIC, +0 DC, query_searchlight_reveal)",
                    "tactical_waves": "u_tactical_waves[4] (FoW-safe sonic refraction & laser beams, +0 DC, 0 B VRAM)",
                    "vpl_light_steps": "chroma-preserving stepped lighting (0 disabled, 2..32)",
                    "water": "6-layer pixel water + lazy turning wakes (+8,192 B when active)",
                    "foliage_air": "Unified Air Field (4 rotors + 8 blasts) + interactive grass (+0 B VRAM)",
                    "per_pixel_occlusion": "heights_wet_tex + X-Ray tag_byte=4",
                    "terrain_conforming_shadows": "top-down march + 5..48 sun taps + 360° MultiMesh swarms",
                    "tactical_layer": "fow_tex (R8) + 2-bit 256^2 tread_tex (R8) + u_tactical_rings[16]",
                    "height_pyramid": "2-level conservative L1/L2 (FixAABB + Analytical 2D Grid DDA, MAX_MARCH_STEPS=512)",
                },
                "methods": t2["public_methods"][:20],
                "draw_calls": t2["draw_calls"],
                "vram_bytes_129": t2["vram_bytes_129"],
                "vram_budget_bytes": t2["vram_budget_bytes"],
                "rotation": "360°",
            },
        }
    if t in ("skill", "stacking", "skills"):
        live_skills = cap.introspect_skills()
        mcp_data = cap.query_capabilities(domain="mcp", detail="full")["data"]
        return {
            "topic": "skill",
            "aliases": ["stacking", "skills"],
            "skills": [
                {"name": s["name"], "purpose": s["description"], "lines": s["skill_md_lines"]}
                for s in live_skills
            ],
            "install": [
                "npx skills add NaJiKuN/sprite-stack-studio",
                "npx github:NaJiKuN/sprite-stack-studio install",
                "npx voxelstack-skills install",
                "npx voxelstack-skills mcp-config --client antigravity",
            ],
            "mcp_server": {
                "script": mcp_data["server_script"],
                "scope": "Studio Repo Only",
                "transport": mcp_data["transport"],
                "allow_dir_flag": "--allow-dir <game_dir>",
                "allow_dir_env": "VOXELSTACK_MCP_ALLOWED_DIRS",
                "tools": mcp_data["tools"],
                "static_resources_count": mcp_data["static_resources_count"],
                "prompts": mcp_data["prompts"],
            },
            "closed_loop_craft": {
                "capabilities": "engine/capabilities.py",
                "aesthetic_qa": "engine/aesthetic_qa.py",
                "agent_loop": "engine/agent_loop.py",
                "scene_critic": "scripts/headless_scene_critic.py",
                "gates": cap.introspect_gates()["range"],
            },
        }
    return {"topic": t, "description": DOC_ROUTE_DESCRIPTIONS[t]}


def resolve_doc_route(topic: str, root_dir: Path) -> dict[str, Any]:
    """Resolve a doc-route topic to heading-anchored Markdown text and live schema metadata."""
    from engine import capabilities as cap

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
        sk_list = schema_obj["skills"]
        mcp_tools = ", ".join(f"`{n}`" for n in schema_obj["mcp_server"]["tools"])
        footer_lines = [
            "",
            "---",
            "",
            f"## VoxelStack Studio Agent Skills Suite ({len(sk_list)} Skills)",
            *[f"- `{entry['name']}` — {entry['purpose']}" for entry in sk_list],
            "",
            "Install commands:",
            *[f"- `{cmd}`" for cmd in schema_obj["install"]],
            "",
            "## Headless Closed-Loop Craft & MCP (Studio Repo Only)",
            f"- MCP server (`scripts/voxelstack_mcp.py`, pure stdlib stdio JSON-RPC 2.0, `12` tools + `13` static Resources + `4` URI templates + `7` Prompts): {mcp_tools}.",
            "- Live capability introspection: `engine/capabilities.py` (`studio_introspect`, `voxelstack://capabilities/index`).",
            "- Critic & repair: `engine/aesthetic_qa.py`, `engine/agent_loop.py`, `engine/motion_qa.py`, `scripts/headless_scene_critic.py` (`G35-G36`), `scripts/lockstep_forensics.py`.",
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
        out.append("ALL_VALID_OP_TYPES (13): " + ", ".join(schema_obj["ops"]))
        out.append("BODY_PLANS: " + ", ".join(schema_obj["body_plans"]))
        text = "\n".join(_strip_blank_edges(out))
    elif t == "aseprite":
        source = "README.md + docs/AI_MODEL_BUILDER_CONTRACT.md"
        ase_sec = _extract_heading_section(readme_doc, "### 15. Bidirectional")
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
        source = "docs/AI_MODEL_BUILDER_CONTRACT.md + engine.vfx_tree"
        base_vfx = _extract_heading_section(builder_doc, "## 6. `VoxelVfxDirector`")
        base_vfx.extend([
            "",
            "### 2D Declarative PixelFX (`vsvfx/1` — `engine/vfx_tree.py`, `SpriteStackVfx2D.gd`)",
            f"- `{len(schema_obj['presets'])}` built-in presets (`6` core + `18` extended) and `{len(schema_obj['ramps'])}` named color ramps (`VFX_RAMPS`).",
            "- Full 2D PixelFX reference: `python3 cli.py doc-route pixelfx --schema-json` or MCP `craft_audit_vfx`.",
        ])
        text = "\n".join(_strip_blank_edges(base_vfx))
    elif t == "pixelfx":
        source = "dynamic:engine.capabilities(vfx)"
        text = "\n".join([
            "# Declarative 2D PixelFX (`vsvfx/1`)",
            f"- Presets (`{len(schema_obj['presets'])}`): " + ", ".join(schema_obj["presets"]),
            f"- Ramps (`{len(schema_obj['ramps'])}`): " + ", ".join(schema_obj["ramps"]),
            "- Node kinds: " + ", ".join(schema_obj["vsvfx1"]["node_kinds"]),
            "- Timing & craft: 3-act choreography (`act`), `fade_mode` (`alpha|bayer4|shrink`), `palette_lock`, `outline_px <= 2`.",
            "- CLI: `python3 cli.py author-check <vfx.json> [--vfx-frames 8] [--gif]` · `export-spritesheet <vfx.json> --out <dir> --fps 12 --cell-size 64`.",
            "- MCP: `craft_audit_vfx(preset=..., ramp=...)`, `craft_auto_repair`, `craft_tournament`, `craft_export_bundle`.",
        ])
    elif t == "motion":
        source = "dynamic:adapters/godot/SpriteStackMotion2D.gd"
        cls_lines = [f"- `{c['name']}` ({c['group']}): {c['purpose']}" for c in schema_obj["classes"]]
        text = "\n".join([
            f"# Composable 2D Kinematic Physics (`SpriteStackMotion2D.gd` — {schema_obj['class_count']} Classes)",
            "- World-space `Pose Layer Stack` in `SpriteStack2D.gd` accumulates named layers (`chassis`, `buoyancy`, `recoil`, `burrow`, `jumpjet`) and rotates once by view yaw.",
            "- `LocomotionOverrideStack2D` arbitrates exclusive overrides (`SubterraneanBurrow2D`, `JumpjetBody2D`, stun) cleanly above base locomotion.",
            "- Heading axis is `+X` unified; closed-form 2nd-order ODE + Lyapunov rest snap matches `ChassisSpringODE.gd` across 20/60/144 Hz.",
            "",
            *cls_lines,
        ])
    elif t == "tactical2d":
        source = "dynamic:adapters/godot/VoxelTerrainCanvas2D.gd"
        subs = schema_obj["key_subsystems"]
        text = "\n".join([
            "# Unified 2D Tactical Terrain & Environment (`VoxelTerrainCanvas2D` + `Game2DHud`)",
            f"- Fixed budget: **{schema_obj['draw_calls']} DC**, **{schema_obj['vram_bytes_129']} B <= {schema_obj['vram_budget_bytes']} B** VRAM on 129x129 maps (+8,192 B lazy wake texture only when wakes active).",
            f"- Searchlights (`u_searchlights[4]`, +0 DC): modes `{', '.join(subs['searchlights']['modes'])}`; methods `{', '.join(subs['searchlights']['methods'])}`.",
            f"- Single-site `vpl_light_steps`: {subs['vpl_lighting']['range']} — {subs['vpl_lighting']['rule']}",
            f"- Tactical Waves (`u_tactical_waves[4]`, +0 DC): `{', '.join(subs['tactical_waves']['kinds'])}`. {subs['tactical_waves']['fow_rule']}",
            "- 6-Layer Pixel Water & Turning Wakes (`water_enhanced`), Unified Air Field (`4` rotors, `8` blasts) & Interactive Grass (`grass_enhanced`), 2-level P1 Height Pyramid.",
            "- Starter HUD (`template_2d/Game2DHud.gd`): 4 collapsible groups, Presenter selector, Tactical v1.7.0 triggers, Selected Unit Status Card, Interactive 168x168 Minimap.",
        ])
    elif t == "presenter":
        source = "dynamic:engine.capabilities(presenter_viewmodes)"
        pm_lines = [f"- `{m['id']}` (`{m['int']}`): {m['desc']}" for m in schema_obj["presenter_modes"]]
        vm_lines = [f"- `{m['id']}` (`{m['int']}`): {m['desc']}" for m in schema_obj["view_modes"]]
        text = "\n".join([
            "# 2x HD Sub-Pixel Baking, PixelPresenter2D & WebGL2 Diagnostics",
            f"- HD Baking: {schema_obj['hd_subpixel_2x']}",
            f"- Depth Buckets: {schema_obj['depth_buckets']}",
            "",
            "## PixelPresenter2D Modes",
            *pm_lines,
            "",
            "## WebGL2 Diagnostic ViewModes",
            *vm_lines,
        ])
    elif t == "forensics":
        source = "dynamic:scripts/lockstep_forensics.py"
        text = "\n".join([
            "# Non-Invasive Lockstep Desync Forensics (`vssyncforensics/1`)",
            "- Subsystems hashed losslessly: " + ", ".join(schema_obj["subsystems"]),
            "- u64 hex fields: " + ", ".join(schema_obj["lossless_rules"]["u64_hex_fields"]),
            "- i64 decimal fields: " + ", ".join(schema_obj["lossless_rules"]["i64_decimal_fields"]),
            "- Statuses: " + ", ".join(schema_obj["statuses"]),
            "- Capture & diff CLI: `" + schema_obj["cli"] + "`",
            "- MCP tools: `sim_run_probe(forensics_out=...)` -> `sim_diff_forensics(trace_a_path=..., trace_b_path=...)`.",
            "- Web Studio UI: pure client-side trace diff viewer in `World & Track B -> Sim Probe` (`diffLockstepTraces`).",
        ])
    elif t == "aesthetic":
        source = "dynamic:engine.capabilities(diagnostics)"
        hint_lines = [f"- `{k}`: {v}" for k, v in schema_obj["repair_hints"].items()]
        text = "\n".join([
            f"# Quantitative Aesthetic QA, Motion QA & {schema_obj['repair_hints_count']} Repair Codes",
            "- Biomes: " + ", ".join(schema_obj["biomes"]),
            "- Anti-Goodhart rule: always combine quantitative QA (`aesthetic_qa` + `motion_qa` + `static_frame_liveness`) with visual inspection of `<= 1536 px` strips/proof boards.",
            "- CLI: `python3 cli.py author-check <src> --role <role> --biome <biome> [--arcs --focus <part>]`",
            "- REST: `POST /api/v2/llm/author-check` (`biome`, `auto_repair: true` for before/after strips).",
            "",
            "## Diagnostic Repair Map",
            *hint_lines,
        ])
    elif t == "mcp":
        source = "dynamic:engine.capabilities(mcp)"
        text = "\n".join([
            f"# VoxelStack Studio MCP Server (`{schema_obj['server_script']}`, `{schema_obj['protocol_version']}`)",
            f"- Transport: {schema_obj['transport']}",
            f"- Tools ({schema_obj['tools_count']}): " + ", ".join(f"`{n}`" for n in schema_obj["tools"]),
            f"- Resources: `{schema_obj['static_resources_count']}` static URIs + templates: " + ", ".join(f"`{u}`" for u in schema_obj["resource_templates"]),
            f"- Prompts ({len(schema_obj['prompts'])}): " + ", ".join(f"`{p}`" for p in schema_obj["prompts"]),
            f"- Auto-configure client: `{schema_obj['installer_cmd']}`",
        ])
    elif t == "capabilities":
        source = "dynamic:engine.capabilities"
        counts = schema_obj["counts"]
        text = "\n".join([
            f"# VoxelStack Studio Live Capabilities Index (v{schema_obj['version']})",
            "- Domains: " + ", ".join(schema_obj["domains"]),
            "- Catalogs: " + ", ".join(schema_obj["catalogs"]),
            "- Schemas: " + ", ".join(schema_obj["schemas"]),
            "- Live counts: " + ", ".join(f"{k}={v}" for k, v in counts.items()),
            "- MCP introspection: `studio_introspect(domain='all'|'<domain>', detail='index'|'contract'|'full', query='...')`.",
        ])
    elif t in ("tileset", "terrain2d", "tilemap"):
        source = "dynamic:engine.tileset_exporter"
        sw_cache = schema_obj["web_editor"]["service_worker_cache"]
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
            "- Biomes: " + ", ".join(schema_obj["biomes"]),
            "- Autotile modes: wang16 (16 cardinal masks + variations/ramps/bridges), blob47 (canonical 47-state MATCH_CORNERS_AND_SIDES)",
            "",
            "## Godot 4.4 TileMapLayer / CanvasTexture Contract",
            "- Elevations: default 42.8 deg (16x11), plus 48.59 deg (16x12) and 90.0 deg (16x16); `(atlas_cell_h - tile_d_px)` is always even to prevent half-pixel seams.",
            "- Outputs: `<name>_diffuse.png`, `<name>_normal.png` (+up Godot 4 canvas.glsl for PointLight2D), `<name>_depth.png`, `<name>_ao.png`, `<name>_tileset.tres`, `<name>_tileset.json`, `<name>_preview.png`.",
            "- Standalone vs project `.tres`: omitting `--godot-res-dir` embeds `SubResource(\"Image\")` + `SubResource(\"ImageTexture\")` inside `CanvasTexture` so `ResourceLoader.load()` works without prior `.import`; setting `--godot-res-dir res://...` emits `ExtResource(\"Texture2D\")`.",
            "- Layers in `<map>_2d.tscn`: stacked `TileMapLayer` nodes (`WaterLayer`, `GroundLayer`, `RoadLayer`, `CliffLayer1`, `CliffLayer2`, `y_sort_enabled = true`) + `SpriteStackBatch2D` for map props, `physics_layer_0`, `navigation_layer_0`, and `terrain_set_0` (`MATCH_CORNERS_AND_SIDES`).",
            "",
            "## Track B: VoxelTerrainCanvas2D (Live 2D Canvas Terrain)",
            "- Files bundled in `addons/sprite_stack_2d/` (never inside `voxel_path_b/`): `VoxelTerrainCanvas2D.gd` + `voxel_terrain_canvas2d.gdshader` + `pixel_presenter_2d.gdshader`.",
            "- Renders full-map 2.5D voxel terrain in **1 DC** with live **360°** rotation/elevation (`15°..80°`, `pixel_scale ∈ [1.0..8.0]`) and **`249,418 B <= 262,144 B (256 KB)`** VRAM on `129×129` maps.",
            "- Unified lighting & tactical uniforms (`+0 DC`, `0 B` VRAM): `u_point_lights[16]`, `u_searchlights[4]` (`STATIC/SWEEP/CIRCLE/FOLLOW`, `query_searchlight_reveal`), single-site `vpl_light_steps` (`0` or `2..32`), and FoW-gated `u_tactical_waves[4]` (`WAVE_SONIC`, `WAVE_LASER`).",
            "- 6-layer Pixel Water + lazy turning wakes (`water_enhanced`), Unified Air Field (`4` rotors + `8` blasts) + Interactive Grass (`grass_enhanced`), per-pixel cliff occlusion + X-Ray (`tag_byte=4`), `fow_tex`, 2-bit `256^2` `tread_tex`, `u_tactical_rings[16]`, and 2-level conservative `P1` height pyramid.",
            f"- Live WebGL2 Track B editor (`frontend/modules/track_b_editor_gl.js`, `sw.js` `{sw_cache}`): 7-texture GLSL ES 3.00 mirror + Tactical Lab (Searchlights drag, VPL, Waves), `20`-step Undo/Redo, and client-side Lockstep Forensics Diff.",
            "- Headless/Vulkan scene critic (`scripts/headless_scene_critic.py`, Gates `G35–G36`, Studio Repo Only): captures `640×360` `2×2` proof boards (`1292×764 px`), static-frame liveness, and all `v1.6.4–v1.7.0` tactical toggles.",
            "- Save/Load State Schema (`vst2d/1`): `export_scene_state_dict`, `import_scene_state_dict`, `save_state_json`, `load_state_json` with optional `point_lights`, `tactical`, `water`, `foliage`, `searchlights`, and `lighting.vpl_light_steps`.",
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
