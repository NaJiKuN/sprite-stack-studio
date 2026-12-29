"""Heading-anchored documentation router shared by CLI (`doc-route`) and REST API v2."""

from __future__ import annotations

from pathlib import Path
import re
from typing import Any

DOC_ROUTE_DESCRIPTIONS: dict[str, str] = {
    "ply": "Declarative slice DSL vsply/1 (ascii_grid, loft, cut, engrave, solid_interior)",
    "csg": "CSG vscsg/1-2 primitives, material_id LUT, BODY_PLANS",
    "aseprite": "Aseprite clips[], slices import/export & hot-watch",
    "map": "Deterministic vsmap/1 Q22.10 maps & Q10-FIM validation",
    "roster": "Asset role validation & vsroster/1 Dual-Atlas SB budget",
    "vfx": "VoxelVfxDirector 5-axis GPU particle recipes",
    "spritesheet": "Path A SpriteStack2D/Batch2D & 2D spritesheet .tres export",
    "skill": "Official 2D Sprite-Stacking Craft SKILL.md",
    "stacking": "Alias for 'skill' (SKILL.md)",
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

    if t in ("skill", "stacking"):
        source = "skills/voxelstack-sprite-stacking/SKILL.md"
        if not skill_doc.is_file():
            raise FileNotFoundError(f"Documentation file not found: {skill_doc}")
        try:
            text = skill_doc.read_text(encoding="utf-8").strip()
        except UnicodeDecodeError as exc:
            raise ValueError(f"Documentation file is not valid UTF-8: {skill_doc}: {exc}") from exc
    elif t == "ply":
        source = "dynamic:engine.ply_dsl"
        lines = [
            "# vsply/1 Declarative Slice DSL",
            "CLI: python3 cli.py build-ply <spec.json> --out <dir>",
            "Loop: python3 cli.py author-check <spec.json> --role <role>",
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
