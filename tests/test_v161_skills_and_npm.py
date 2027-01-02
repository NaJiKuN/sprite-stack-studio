"""Anti-Drift & Package Contract Tests for v1.6.1 (Batch K3).

Covers:
1. Agent Skills Open Standard frontmatter (multi-line YAML stdlib parser),
   <= 140-line SKILL.md budgets, strict self-contained links inside skills/<name>/,
   and zero file://, /tmp/, /root/ leaks across all 16 skill markdown files.
2. AST-extracted cli.py subcommands (22) and per-subcommand --flag anti-drift
   across all 16 skill markdown files (including cli_command_map.md tables).
3. doc-route CLI (13 topics including "skills") + live ASGI REST verification
   for GET /api/v2/doc-route/skills (with and without ?schema_json=true).
4. REST /api/v2/* route extraction from server_routers/{csg_ref,maps_roster,spritesheet}.py
   and anti-drift matching against all skill markdown references.
5. GDScript symbol extraction (func, @export var, var, const, enum names & members)
   and anti-drift verification across skill markdown references with zero false positives.
6. Package contract (.agents/skills.json, LICENSE, package.json, bin/voxelstack-skills.mjs)
   and protected repository counts (22 CLI subcommands, 22 JS files, LLM_CONTRACT.md <= 144).

Uses stdlib unittest / IsolatedAsyncioTestCase only; passes under `python3 -W default`
with zero ResourceWarnings.
"""

from __future__ import annotations

import ast
import asyncio
import json
import re
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.doc_router import list_doc_route_topics

SKILLS_DIR = REPO_ROOT / "skills"
EXPECTED_SKILLS: tuple[str, ...] = (
    "voxelstack-studio",
    "voxelstack-sprite-stacking",
    "voxelstack-2d-engine",
    "voxelstack-vfx-motion-tactical",
    "voxelstack-godot-path-b",
    "voxelstack-maps-rosters-web",
    "voxelstack-ai-craft-mcp",
)
SKILL_ANCHOR_TOKENS: dict[str, tuple[str, ...]] = {
    "voxelstack-studio": ("VoxelStack Studio", ".vsvox", "cli.py"),
    "voxelstack-sprite-stacking": ("VoxelStack Studio", ".vsvox", "vscsg/2", "vsply/1"),
    "voxelstack-2d-engine": ("VoxelStack Studio", "SpriteStack2D", "VoxelTerrainCanvas2D", "vst2d/1"),
    "voxelstack-vfx-motion-tactical": ("VoxelStack Studio", "vsvfx/1", "SpriteStackVfx2D", "SpriteStackMotion2D"),
    "voxelstack-godot-path-b": ("VoxelStack Studio", "VoxelViewportRig", "VoxelWorldBatch3D", "factions_v1.json"),
    "voxelstack-maps-rosters-web": ("VoxelStack Studio", "vsmap/1", "vsroster/1", "/api/v2/"),
    "voxelstack-ai-craft-mcp": ("VoxelStack Studio", "voxelstack_mcp.py", "studio_introspect", "MCP"),
}
EXPECTED_DOC_ROUTE_TOPICS: tuple[str, ...] = (
    "ply",
    "csg",
    "aseprite",
    "map",
    "roster",
    "vfx",
    "pixelfx",
    "motion",
    "tactical2d",
    "presenter",
    "forensics",
    "aesthetic",
    "mcp",
    "capabilities",
    "spritesheet",
    "tileset",
    "terrain2d",
    "tilemap",
    "skill",
    "stacking",
    "skills",
)
SKILL_NAME_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")
FORBIDDEN_LITERALS: tuple[str, ...] = ("file://", "/tmp/", "/root/")
MD_LINK_RE = re.compile(r"!?\[[^\]]*\]\(([^)]+)\)")
FILE_EXT_ALLOWLIST: frozenset[str] = frozenset({
    "gd", "gdshader", "tscn", "tres", "vsvox", "json", "png", "aseprite", "ase",
    "vsmap", "vsroster", "vsrj", "vsrs", "html", "md", "py", "js", "mjs", "vox",
    "glb", "obj", "txt",
})
GD_NODE_BUILTINS: frozenset[str] = frozenset({
    "add_child", "queue_free", "visible", "position", "scale", "modulate",
    "global_transform", "get_node", "name", "z_index", "call", "get", "set", "new",
})

GD_SOURCE_FILES: dict[str, Path] = {
    "VoxelTerrainCanvas2D": REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd",
    "SpriteStack2D": REPO_ROOT / "adapters" / "godot" / "SpriteStack2D.gd",
    "SpriteStackBatch2D": REPO_ROOT / "adapters" / "godot" / "SpriteStackBatch2D.gd",
    "SpriteStackAngleCache2D": REPO_ROOT / "adapters" / "godot" / "SpriteStackAngleCache2D.gd",
    "Game2DController": REPO_ROOT / "adapters" / "godot" / "template_2d" / "Game2DController.gd",
    "VoxelViewportRig": REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "VoxelViewportRig.gd",
    "VoxelWorldBatch3D": REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "VoxelWorldBatch3D.gd",
    "HeightMapTerrain": REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "HeightMapTerrain.gd",
}

ROUTER_FILES: tuple[Path, ...] = (
    REPO_ROOT / "server_routers" / "csg_ref.py",
    REPO_ROOT / "server_routers" / "maps_roster.py",
    REPO_ROOT / "server_routers" / "spritesheet.py",
)


def _all_skill_md_files() -> list[Path]:
    return sorted(SKILLS_DIR.rglob("*.md"))


def _strip_yaml_quotes(value: str) -> str:
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        inner = value[1:-1]
        if value[0] == '"':
            return inner.replace('\\"', '"').replace("\\\\", "\\")
        return inner.replace("''", "'")
    return value


def _parse_yaml_frontmatter(text: str) -> dict[str, str]:
    """Parse a minimal YAML frontmatter block using stdlib only.

    Supports single-line scalars, quoted strings, and multi-line block scalars
    (`>`, `>-`, `|`, `|-`).
    """
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        raise ValueError("Missing opening YAML frontmatter delimiter '---'")
    end_idx: int | None = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end_idx = idx
            break
    if end_idx is None:
        raise ValueError("Missing closing YAML frontmatter delimiter '---'")

    fm_lines = lines[1:end_idx]
    data: dict[str, str] = {}
    i = 0
    while i < len(fm_lines):
        raw = fm_lines[i]
        if not raw.strip() or raw.lstrip().startswith("#"):
            i += 1
            continue
        if ":" not in raw:
            raise ValueError(f"Invalid YAML frontmatter line: {raw!r}")
        key, rest = raw.split(":", 1)
        key = key.strip()
        val = rest.strip()

        if val in (">", ">-", "|", "|-"):
            folded = val.startswith(">")
            chomp_strip = val.endswith("-")
            block_lines: list[str] = []
            i += 1
            base_indent: int | None = None
            while i < len(fm_lines):
                nxt = fm_lines[i]
                if not nxt.strip():
                    block_lines.append("")
                    i += 1
                    continue
                indent = len(nxt) - len(nxt.lstrip(" "))
                if indent == 0:
                    break
                if base_indent is None:
                    base_indent = indent
                block_lines.append(nxt[min(base_indent, indent):])
                i += 1

            while block_lines and block_lines[-1] == "":
                block_lines.pop()

            if folded:
                parts: list[str] = []
                para: list[str] = []
                for bl in block_lines:
                    if bl == "":
                        if para:
                            parts.append(" ".join(para))
                            para = []
                        parts.append("")
                    else:
                        para.append(bl.strip())
                if para:
                    parts.append(" ".join(para))
                joined = "\n".join(parts)
            else:
                joined = "\n".join(block_lines)

            if not chomp_strip and block_lines:
                joined += "\n"
            data[key] = joined
        else:
            data[key] = _strip_yaml_quotes(val)
            i += 1
    return data


def _is_boolean_optional_action(call_node: ast.Call) -> bool:
    for kw in call_node.keywords:
        if kw.arg != "action":
            continue
        val = kw.value
        if isinstance(val, ast.Name) and val.id == "BooleanOptionalAction":
            return True
        if isinstance(val, ast.Attribute) and val.attr == "BooleanOptionalAction":
            return True
    return False


def _extract_add_argument_flags(fn_node: ast.AST) -> set[str]:
    flags: set[str] = set()
    for node in ast.walk(fn_node):
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Attribute)
            and node.func.attr == "add_argument"
        ):
            is_bool_opt = _is_boolean_optional_action(node)
            for arg in node.args:
                if isinstance(arg, ast.Constant) and isinstance(arg.value, str) and arg.value.startswith("-"):
                    flags.add(arg.value)
                    if is_bool_opt and arg.value.startswith("--"):
                        flags.add(f"--no-{arg.value[2:]}")
    return flags


def _extract_cli_spec() -> tuple[list[str], dict[str, set[str]], set[str]]:
    src = (REPO_ROOT / "cli.py").read_text(encoding="utf-8")
    tree = ast.parse(src, filename="cli.py")

    subcommands: list[str] = []
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Compare)
            and isinstance(node.left, ast.Subscript)
            and isinstance(node.left.value, ast.Name)
            and node.left.value.id == "raw_argv"
            and len(node.ops) == 1
            and isinstance(node.ops[0], ast.Eq)
            and len(node.comparators) == 1
            and isinstance(node.comparators[0], ast.Constant)
            and isinstance(node.comparators[0].value, str)
        ):
            cmd = node.comparators[0].value
            if cmd not in subcommands:
                subcommands.append(cmd)

    funcs = {n.name: n for n in tree.body if isinstance(n, ast.FunctionDef)}
    subcmd_flags: dict[str, set[str]] = {}
    for cmd in subcommands:
        snake = cmd.replace("-", "_")
        flags: set[str] = {"-h", "--help"}
        builder = funcs.get(f"_build_{snake}_parser")
        runner = funcs.get(f"_run_{snake}")
        if builder is not None:
            flags |= _extract_add_argument_flags(builder)
        if runner is not None:
            flags |= _extract_add_argument_flags(runner)
        subcmd_flags[cmd] = flags

    root_flags: set[str] = {"-h", "--help"}
    if "build_parser" in funcs:
        root_flags |= _extract_add_argument_flags(funcs["build_parser"])

    return subcommands, subcmd_flags, root_flags


def _normalize_route_path(path: str) -> str:
    clean = path.split("?", 1)[0].split("#", 1)[0].rstrip(".,;:")
    return re.sub(r"\{[^}]+\}|<[^>]+>", "{param}", clean)


def _extract_api_v2_routes() -> set[tuple[str, str]]:
    routes: set[tuple[str, str]] = set()
    for rpath in ROUTER_FILES:
        tree = ast.parse(rpath.read_text(encoding="utf-8"), filename=str(rpath))
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                for dec in node.decorator_list:
                    if (
                        isinstance(dec, ast.Call)
                        and isinstance(dec.func, ast.Attribute)
                        and isinstance(dec.func.value, ast.Name)
                        and dec.func.value.id == "router"
                        and dec.func.attr in ("get", "post", "put", "delete", "patch")
                        and dec.args
                        and isinstance(dec.args[0], ast.Constant)
                        and isinstance(dec.args[0].value, str)
                    ):
                        full = "/api/v2" + dec.args[0].value
                        routes.add((dec.func.attr.upper(), _normalize_route_path(full)))
    return routes


def _extract_gd_symbols(path: Path) -> set[str]:
    text = path.read_text(encoding="utf-8")
    syms: set[str] = set()
    for m in re.finditer(r"^\s*(?:static\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", text, re.M):
        syms.add(m.group(1))
    for m in re.finditer(
        r"^\s*(?:@export(?:_[a-z_]+)?(?:\([^)]*\))?\s+)?(?:static\s+)?var\s+([A-Za-z_][A-Za-z0-9_]*)\b",
        text,
        re.M,
    ):
        syms.add(m.group(1))
    for m in re.finditer(r"^\s*const\s+([A-Za-z_][A-Za-z0-9_]*)\b", text, re.M):
        syms.add(m.group(1))
    for m in re.finditer(r"^\s*class\s+([A-Za-z_][A-Za-z0-9_]*)\b", text, re.M):
        syms.add(m.group(1))
    for m in re.finditer(r"^\s*enum\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{([^}]*)\}", text, re.M | re.S):
        syms.add(m.group(1))
        for item in m.group(2).split(","):
            tok = item.split("#", 1)[0].split("=", 1)[0].strip()
            if tok and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", tok):
                syms.add(tok)
    return syms


async def _asgi_json(
    app: Any,
    method: str,
    path: str,
    query_string: bytes = b"",
) -> tuple[int, dict[str, Any]]:
    scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.3"},
        "http_version": "1.1",
        "method": method.upper(),
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": query_string,
        "root_path": "",
        "headers": [],
        "client": ("127.0.0.1", 51610),
        "server": ("127.0.0.1", 8765),
    }

    sent_body = False
    response_done = asyncio.Event()

    async def receive() -> dict[str, Any]:
        nonlocal sent_body
        if not sent_body:
            sent_body = True
            return {"type": "http.request", "body": b"", "more_body": False}
        await response_done.wait()
        return {"type": "http.disconnect"}

    status_code = 500
    resp_chunks: list[bytes] = []

    async def send(message: dict[str, Any]) -> None:
        nonlocal status_code
        mtype = message.get("type")
        if mtype == "http.response.start":
            status_code = int(message["status"])
        elif mtype == "http.response.body":
            resp_chunks.append(message.get("body", b""))
            if not message.get("more_body", False):
                response_done.set()

    await app(scope, receive, send)
    response_done.set()
    raw = b"".join(resp_chunks)
    return status_code, json.loads(raw.decode("utf-8"))


class TestYamlFrontmatterParser(unittest.TestCase):
    """Self-test the stdlib YAML frontmatter parser on block scalars and quotes."""

    def test_parses_folded_literal_and_quoted_scalars(self) -> None:
        sample = (
            "---\n"
            "name: 'voxelstack-demo'\n"
            'title: "Quoted \\"Value\\""\n'
            "folded: >-\n"
            "  first line\n"
            "  second line\n"
            "folded_clip: >\n"
            "  alpha\n"
            "  beta\n"
            "literal_strip: |-\n"
            "  line1\n"
            "  line2\n"
            "literal_clip: |\n"
            "  row1\n"
            "  row2\n"
            "---\n"
            "# Body\n"
        )
        parsed = _parse_yaml_frontmatter(sample)
        self.assertEqual(parsed["name"], "voxelstack-demo")
        self.assertEqual(parsed["title"], 'Quoted "Value"')
        self.assertEqual(parsed["folded"], "first line second line")
        self.assertEqual(parsed["folded_clip"], "alpha beta\n")
        self.assertEqual(parsed["literal_strip"], "line1\nline2")
        self.assertEqual(parsed["literal_clip"], "row1\nrow2\n")


class TestSkillsStandardAndIsolation(unittest.TestCase):
    """Section 1: Agent Skills frontmatter, line budgets, and self-contained links."""

    def test_exact_seven_skills_and_markdown_budgets(self) -> None:
        found_dirs = sorted(p.name for p in SKILLS_DIR.iterdir() if p.is_dir())
        self.assertEqual(found_dirs, sorted(EXPECTED_SKILLS))
        md_files = _all_skill_md_files()
        self.assertGreaterEqual(len(md_files), 25, f"Expected >= 25 skill markdown files, got {len(md_files)}")
        for ref_md in md_files:
            if ref_md.name != "SKILL.md":
                self.assertLessEqual(
                    len(ref_md.read_text(encoding="utf-8").splitlines()),
                    220,
                    f"{ref_md} exceeds 220-line reference card budget",
                )

    def test_skill_md_frontmatter_and_line_budgets(self) -> None:
        for skill_name in EXPECTED_SKILLS:
            skill_md = SKILLS_DIR / skill_name / "SKILL.md"
            self.assertTrue(skill_md.is_file(), f"Missing {skill_md}")
            text = skill_md.read_text(encoding="utf-8")
            lines = text.splitlines()
            self.assertLessEqual(
                len(lines), 140, f"{skill_md} exceeds 140-line cap ({len(lines)} lines)"
            )

            fm = _parse_yaml_frontmatter(text)
            name = fm.get("name", "")
            self.assertEqual(name, skill_name, f"{skill_md} frontmatter name mismatch")
            self.assertLessEqual(len(name), 64)
            self.assertNotIn("--", name)
            self.assertRegex(name, SKILL_NAME_RE)

            desc = fm.get("description", "").strip()
            self.assertGreaterEqual(len(desc), 30, f"{skill_md} description too short")
            self.assertLessEqual(len(desc), 1024, f"{skill_md} description too long")
            self.assertIn("do not use", desc.lower(), f"{skill_md} missing negative boundary")
            for token in SKILL_ANCHOR_TOKENS[skill_name]:
                self.assertIn(token, desc, f"{skill_md} missing anchor token {token!r}")

    def test_zero_forbidden_literals_and_self_contained_links(self) -> None:
        checked_links = 0
        for md_path in _all_skill_md_files():
            text = md_path.read_text(encoding="utf-8")
            for literal in FORBIDDEN_LITERALS:
                self.assertNotIn(literal, text, f"Forbidden literal {literal!r} in {md_path}")

            rel = md_path.relative_to(SKILLS_DIR)
            skill_dir = (SKILLS_DIR / rel.parts[0]).resolve()
            for match in MD_LINK_RE.finditer(text):
                raw_target = match.group(1).strip().split()[0]
                if raw_target.startswith(("http://", "https://", "mailto:", "#")):
                    continue
                target_file = raw_target.split("#", 1)[0]
                if not target_file:
                    continue
                resolved = (md_path.parent / target_file).resolve()
                self.assertTrue(
                    resolved.is_relative_to(skill_dir),
                    f"Link {raw_target!r} in {md_path} escapes {skill_dir}",
                )
                self.assertTrue(
                    resolved.is_file(),
                    f"Broken relative link {raw_target!r} in {md_path} -> {resolved}",
                )
                checked_links += 1

        self.assertGreaterEqual(checked_links, 10, f"Expected >= 10 relative links, got {checked_links}")

    def test_sprite_stacking_skill_specific_guards(self) -> None:
        text = (SKILLS_DIR / "voxelstack-sprite-stacking" / "SKILL.md").read_text(encoding="utf-8")
        self.assertNotIn("v1.5.5", text)
        for required in ("voxelstack-sprite-stacking", "doc-route", "stacking", "skills"):
            self.assertIn(required, text)


class TestCliAndDocRouteAntiDrift(unittest.TestCase):
    """Sections 2 & 3 (CLI): cli.py subcommands/flags and doc-route topic anti-drift."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.subcommands, cls.subcmd_flags, cls.root_flags = _extract_cli_spec()
        cls.subcmd_set = set(cls.subcommands)

    def test_cli_has_exactly_22_subcommands(self) -> None:
        self.assertEqual(len(self.subcommands), 22, f"Expected 22 subcommands, got {self.subcommands}")

    def test_skill_cli_invocations_and_flags_match_ast(self) -> None:
        inv_re = re.compile(r"cli\.py\s+([a-z0-9][a-z0-9-]*)([^\n`]*)")
        flag_re = re.compile(r"(?<![A-Za-z0-9_-])(--[a-z0-9][a-z0-9_-]*)")
        checked_invocations = 0
        checked_flags = 0

        for md_path in _all_skill_md_files():
            raw_text = md_path.read_text(encoding="utf-8")
            text = re.sub(r"\\\r?\n[ \t]*", " ", raw_text)
            for match in inv_re.finditer(text):
                subcmd = match.group(1)
                if subcmd == "subcommands":
                    continue
                tail = match.group(2).replace("[", " ").replace("]", " ")
                # Stop at markdown table separator or shell command chaining.
                for sep in ("|", "&&", ";"):
                    if sep in tail:
                        tail = tail.split(sep, 1)[0]
                self.assertIn(
                    subcmd,
                    self.subcmd_set,
                    f"Unknown cli.py subcommand {subcmd!r} in {md_path}",
                )
                checked_invocations += 1
                valid_flags = self.subcmd_flags[subcmd]
                for flag in flag_re.findall(tail):
                    self.assertIn(
                        flag,
                        valid_flags,
                        f"Unknown flag {flag!r} for 'cli.py {subcmd}' in {md_path}; valid={sorted(valid_flags)}",
                    )
                    checked_flags += 1

        self.assertGreaterEqual(
            checked_invocations, 50, f"Expected >= 50 cli.py invocations, got {checked_invocations}"
        )
        self.assertGreaterEqual(
            checked_flags, 100, f"Expected >= 100 cli.py flags, got {checked_flags}"
        )

    def test_cli_command_map_reference_matches_ast(self) -> None:
        cmd_map = SKILLS_DIR / "voxelstack-studio" / "references" / "cli_command_map.md"
        text = cmd_map.read_text(encoding="utf-8")
        row_re = re.compile(r"^\|\s*`([a-z0-9-]+)`\s*\|[^|]*\|([^|]*)\|", re.M)
        flag_re = re.compile(r"`(--[a-z0-9][a-z0-9-]*|-[a-zA-Z])`")

        seen_subcmds: set[str] = set()
        for match in row_re.finditer(text):
            subcmd = match.group(1)
            flags_col = match.group(2)
            self.assertIn(subcmd, self.subcmd_set, f"Unknown subcommand {subcmd!r} in cli_command_map.md")
            seen_subcmds.add(subcmd)
            valid_flags = self.subcmd_flags[subcmd]
            for flag in flag_re.findall(flags_col):
                self.assertIn(
                    flag,
                    valid_flags,
                    f"cli_command_map.md flag {flag!r} missing from cli.py {subcmd}",
                )

        self.assertEqual(seen_subcmds, self.subcmd_set)

        legacy_section = text.split("## 5. Legacy Root Bake Mode", 1)[1]
        for flag in flag_re.findall(legacy_section):
            self.assertIn(
                flag,
                self.root_flags,
                f"Legacy root flag {flag!r} in cli_command_map.md missing from cli.py build_parser",
            )

    def test_doc_route_topics_and_skill_references(self) -> None:
        topics = list_doc_route_topics()
        self.assertEqual(len(topics), 21)
        self.assertEqual(set(topics), set(EXPECTED_DOC_ROUTE_TOPICS))
        self.assertIn("skills", topics)

        dr_re = re.compile(r"doc-route\s+([^\s`)]+)")
        valid_topics = set(topics)
        checked_doc_routes = 0
        for md_path in _all_skill_md_files():
            text = md_path.read_text(encoding="utf-8")
            for match in dr_re.finditer(text):
                raw_tok = match.group(1).strip().rstrip(".,;:")
                if raw_tok in ("--list", "--schema-json", "<topic>", "topics"):
                    continue
                if raw_tok.startswith("<") and raw_tok.endswith(">") and "|" in raw_tok:
                    for part in raw_tok[1:-1].split("|"):
                        self.assertIn(
                            part,
                            valid_topics,
                            f"Invalid doc-route pipe topic {part!r} in {md_path}",
                        )
                        checked_doc_routes += 1
                else:
                    self.assertIn(
                        raw_tok,
                        valid_topics,
                        f"Invalid doc-route topic {raw_tok!r} in {md_path}",
                    )
                    checked_doc_routes += 1

        self.assertGreaterEqual(
            checked_doc_routes, 10, f"Expected >= 10 doc-route topic checks, got {checked_doc_routes}"
        )

    def test_cli_doc_route_skills_schema_json(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(REPO_ROOT / "cli.py"), "doc-route", "skills", "--schema-json"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        payload = json.loads(proc.stdout)
        skill_names = {entry["name"] for entry in payload["skills"]}
        self.assertEqual(skill_names, set(EXPECTED_SKILLS))


class TestRestApiAndDocRouteAsgi(unittest.IsolatedAsyncioTestCase):
    """Sections 3 (REST) & 4: /api/v2/* anti-drift and live ASGI doc-route/skills."""

    async def test_live_asgi_doc_route_skills(self) -> None:
        status, body = await _asgi_json(server.app, "GET", "/api/v2/doc-route/skills")
        self.assertEqual(status, 200)
        self.assertTrue(body.get("ok"))
        self.assertEqual(body.get("topic"), "skills")
        self.assertIsInstance(body.get("text"), str)
        for skill_name in EXPECTED_SKILLS:
            self.assertIn(skill_name, body["text"])

        status_s, body_s = await _asgi_json(
            server.app,
            "GET",
            "/api/v2/doc-route/skills",
            query_string=b"schema_json=true",
        )
        self.assertEqual(status_s, 200)
        self.assertTrue(body_s.get("ok"))
        schema = body_s.get("schema")
        self.assertIsInstance(schema, dict)
        skill_names = {entry["name"] for entry in schema["skills"]}
        self.assertEqual(skill_names, set(EXPECTED_SKILLS))

    def test_skill_api_v2_paths_match_server_routers(self) -> None:
        routes = _extract_api_v2_routes()
        route_paths = {path for (_method, path) in routes}
        self.assertEqual(len(routes), 20, f"Expected 20 /api/v2 routes, got {sorted(routes)}")

        api_re = re.compile(r"/api/v2/[A-Za-z0-9_{}<>./?=&-]+")
        method_api_re = re.compile(r"\b(GET|POST|PUT|DELETE|PATCH)\s+`?(/api/v2/[A-Za-z0-9_{}<>./?=&-]+)")
        checked = 0
        method_checked = 0

        for md_path in _all_skill_md_files():
            text = md_path.read_text(encoding="utf-8")
            for match in api_re.finditer(text):
                norm = _normalize_route_path(match.group(0))
                self.assertIn(
                    norm,
                    route_paths,
                    f"Unknown REST endpoint {match.group(0)!r} (norm={norm!r}) in {md_path}",
                )
                checked += 1
            for match in method_api_re.finditer(text):
                method = match.group(1)
                norm = _normalize_route_path(match.group(2))
                self.assertIn(
                    (method, norm),
                    routes,
                    f"Method/path mismatch {method} {norm} in {md_path}",
                )
                method_checked += 1

        self.assertGreaterEqual(checked, 20, f"Expected >= 20 /api/v2 refs, got {checked}")
        self.assertGreaterEqual(
            method_checked, 15, f"Expected >= 15 method+path /api/v2 refs, got {method_checked}"
        )


class TestGdscriptSymbolAntiDrift(unittest.TestCase):
    """Section 5: Verify GDScript symbols referenced across all 16 skill files."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.symbols: dict[str, set[str]] = {
            name: _extract_gd_symbols(path) | GD_NODE_BUILTINS
            for name, path in GD_SOURCE_FILES.items()
        }
        cls.path_b_batch_symbols = cls.symbols["VoxelWorldBatch3D"]

        cls.alias_map: dict[str, set[str]] = {
            "terrain": cls.symbols["VoxelTerrainCanvas2D"],
            "_terrain": cls.symbols["VoxelTerrainCanvas2D"],
            "batch": cls.symbols["SpriteStackBatch2D"],
            "_batch": cls.symbols["SpriteStackBatch2D"],
            "unit": cls.symbols["SpriteStack2D"],
            "_unit": cls.symbols["SpriteStack2D"],
            "rig": cls.symbols["VoxelViewportRig"],
            **cls.symbols,
        }

    def test_referenced_gdscript_symbols_exist(self) -> None:
        prefixes = "|".join(sorted(self.alias_map.keys(), key=len, reverse=True))
        ref_re = re.compile(rf"(?<![A-Za-z0-9_])({prefixes})\.([A-Za-z_][A-Za-z0-9_]*)")
        rig_batch_re = re.compile(r"\brig\.batch\.([A-Za-z_][A-Za-z0-9_]*)")
        checked = 0

        for md_path in _all_skill_md_files():
            text = md_path.read_text(encoding="utf-8")
            for match in rig_batch_re.finditer(text):
                sym = match.group(1)
                self.assertIn(
                    sym,
                    self.path_b_batch_symbols,
                    f"Unknown rig.batch symbol {sym!r} in {md_path}",
                )
                checked += 1

            for match in ref_re.finditer(text):
                prefix, sym = match.group(1), match.group(2)
                if sym.lower() in FILE_EXT_ALLOWLIST:
                    continue
                # Skip `rig.batch.<sym>`, already checked against VoxelWorldBatch3D.
                start = match.start()
                if prefix == "batch" and start >= 4 and text[start - 4 : start] == "rig.":
                    continue
                self.assertIn(
                    sym,
                    self.alias_map[prefix],
                    f"Unknown GDScript symbol {prefix}.{sym} in {md_path}",
                )
                checked += 1

        self.assertGreaterEqual(checked, 30, f"Expected >= 30 GDScript symbol refs, got {checked}")


class TestPackageAndProtectedCounts(unittest.TestCase):
    """Section 6: .agents/skills.json, LICENSE, package.json, CLI bin & protected counts."""

    def test_agents_skills_json_resolves_all_five_skills(self) -> None:
        cfg_path = REPO_ROOT / ".agents" / "skills.json"
        self.assertTrue(cfg_path.is_file(), "Missing .agents/skills.json")
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        entries = cfg.get("entries")
        self.assertIsInstance(entries, list)
        self.assertTrue(entries, ".agents/skills.json entries must be non-empty")

        discovered: set[str] = set()
        for entry in entries:
            entry_path = (REPO_ROOT / entry["path"]).resolve()
            self.assertEqual(entry_path, SKILLS_DIR.resolve())
            for child in entry_path.iterdir():
                if child.is_dir() and (child / "SKILL.md").is_file():
                    discovered.add(child.name)
        self.assertEqual(discovered, set(EXPECTED_SKILLS))

    def test_license_exists_and_is_mit(self) -> None:
        lic_path = REPO_ROOT / "LICENSE"
        self.assertTrue(lic_path.is_file(), "Missing LICENSE")
        self.assertIn("MIT License", lic_path.read_text(encoding="utf-8"))

    def test_package_json_and_bin_contract(self) -> None:
        version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))

        self.assertEqual(pkg.get("version"), version)
        self.assertEqual(pkg.get("type"), "module")
        self.assertEqual(pkg.get("license"), "MIT")
        self.assertFalse(pkg.get("dependencies"), "package.json must have zero dependencies")
        self.assertFalse(pkg.get("devDependencies"), "package.json must have zero devDependencies")
        self.assertIn("LICENSE", pkg.get("files", []))

        bin_path = REPO_ROOT / "bin" / "voxelstack-skills.mjs"
        self.assertTrue(bin_path.is_file(), "Missing bin/voxelstack-skills.mjs")
        proc = subprocess.run(
            ["node", "--check", str(bin_path)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, f"node --check failed: {proc.stderr}")

    def test_claude_plugin_and_marketplace_manifests(self) -> None:
        version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()

        plugin_path = REPO_ROOT / ".claude-plugin" / "plugin.json"
        self.assertTrue(plugin_path.is_file(), "Missing .claude-plugin/plugin.json")
        plugin = json.loads(plugin_path.read_text(encoding="utf-8"))
        self.assertEqual(plugin.get("name"), "voxelstack-skills")
        self.assertEqual(plugin.get("version"), version)
        self.assertEqual(plugin.get("license"), "MIT")
        skills_rel = plugin.get("skills")
        self.assertIsInstance(skills_rel, str)
        skills_path = (REPO_ROOT / skills_rel).resolve()
        self.assertEqual(skills_path, SKILLS_DIR.resolve())
        discovered = {
            child.name
            for child in skills_path.iterdir()
            if child.is_dir() and (child / "SKILL.md").is_file()
        }
        self.assertEqual(discovered, set(EXPECTED_SKILLS))

        mkt_path = REPO_ROOT / ".claude-plugin" / "marketplace.json"
        self.assertTrue(mkt_path.is_file(), "Missing .claude-plugin/marketplace.json")
        mkt = json.loads(mkt_path.read_text(encoding="utf-8"))
        self.assertEqual(mkt.get("name"), "voxelstack-studio")
        self.assertEqual(mkt.get("metadata", {}).get("version"), version)
        plugins = mkt.get("plugins")
        self.assertIsInstance(plugins, list)
        matches = [p for p in plugins if p.get("name") == "voxelstack-skills"]
        self.assertEqual(len(matches), 1, "marketplace.json must declare voxelstack-skills once")
        entry = matches[0]
        self.assertEqual(entry.get("source"), "./")
        self.assertEqual(entry.get("version"), version)
        self.assertEqual(entry.get("license"), "MIT")
        self.assertNotIn(
            "skills",
            entry,
            "marketplace.json plugin entry must not duplicate 'skills' from plugin.json",
        )

    def test_protected_counts_unchanged(self) -> None:
        subcommands, _flags, _root = _extract_cli_spec()
        self.assertEqual(len(subcommands), 22)

        js_files = (
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22, f"Expected 22 JS files, got {len(js_files)}")

        llm_contract = REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        line_count = len(llm_contract.read_text(encoding="utf-8").splitlines())
        self.assertLessEqual(line_count, 144, f"LLM_CONTRACT.md exceeds 144 lines ({line_count})")


if __name__ == "__main__":
    unittest.main()
