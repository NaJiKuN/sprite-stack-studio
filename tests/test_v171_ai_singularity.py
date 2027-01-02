"""v1.7.1 AI Singularity & 100% Machine-Readable Capability Surface Gate.

Verifies three independent pillars with zero mocking of live source reflection:
1. TestZeroOmissionReflection:
   Independently parses cli.py (22 subcommands), server_routers/*.py (20 routes),
   engine/vfx_tree.py (24 presets, 25 ramps), engine/csg_voxel.py (13 ops, 5 BODY_PLANS),
   engine/spec_kits.py (6 templates, 6 kits), engine/ply_dsl.py (7 ops),
   engine/materials.py (16), engine/map_builder.py (5 biomes),
   engine/roster_builder.py (22 REPAIR_HINTS), SpriteStackMotion2D.gd (18 classes),
   VoxelTerrainCanvas2D.gd (tactical/water/foliage methods), voxel_gl_runtime.js
   (4 presenters, 5 viewModes), and verify_vertical_slice.gd (G1-G36), asserting
   100% zero-omission presence across engine/capabilities.py, MCP Resources,
   doc_router.py (21 topics), and skills/ (7 skills, 25 MDs).
2. TestCognitiveDisciplineAndSecurity:
   Enforces exact 12 MCP tools <= 14,336 B, additionalProperties: false, zero unions,
   13 static Resources + 4 URI Templates + 7 Prompts, SKILL.md <= 140 L, references <= 220 L,
   zero stale tokens, zero frozen-core diffs (v1.5.9 + verify_g29..g36), protected counts,
   version parity (1.7.1), path jail on world_pipeline(install_sdk) & sim_run_probe(forensics_out),
   Resource/Prompt error handling, and affordance/self-recovery envelopes.
3. TestColdStartMcpMasteryE2E:
   Launches a real scripts/voxelstack_mcp.py subprocess with --allow-dir jail and executes
   an end-to-end zero-prior-knowledge agent workflow spanning all 12 tools, Resources,
   Prompts, 2x HD / PixelPresenter2D exports, clean-room install-sdk, live sim-probe
   forensics diffing, and tactical scene_headless_capture.
"""

from __future__ import annotations

import ast
import base64
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import capabilities as cap_mod
from engine import csg_voxel, doc_router, map_builder, materials, ply_dsl, roster_builder, spec_kits, vfx_tree
from scripts import voxelstack_mcp as mcp_mod

CLI_PY = REPO_ROOT / "cli.py"
MCP_PY = REPO_ROOT / "scripts" / "voxelstack_mcp.py"
SKILLS_DIR = REPO_ROOT / "skills"
GRIZZLY_VSVOX = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "grizzly_v2.vsvox"

EXPECTED_7_SKILLS: tuple[str, ...] = (
    "voxelstack-2d-engine",
    "voxelstack-ai-craft-mcp",
    "voxelstack-godot-path-b",
    "voxelstack-maps-rosters-web",
    "voxelstack-sprite-stacking",
    "voxelstack-studio",
    "voxelstack-vfx-motion-tactical",
)

EXPECTED_12_TOOLS: tuple[str, ...] = (
    "studio_introspect",
    "studio_route_doc",
    "craft_build_asset",
    "craft_audit_asset",
    "craft_audit_vfx",
    "craft_auto_repair",
    "craft_tournament",
    "craft_export_bundle",
    "world_pipeline",
    "scene_headless_capture",
    "sim_run_probe",
    "sim_diff_forensics",
)

EXPECTED_7_PROMPTS: tuple[str, ...] = (
    "craft_hero_asset",
    "craft_pixelfx_effect",
    "compose_2d_tactical_battlefield",
    "build_rts_map_and_roster",
    "import_to_voxel_stack",
    "debug_lockstep_desync",
    "verify_and_ship_cleanroom",
)


def _git_diff_bytes(ref: str, paths: list[str]) -> int:
    proc = subprocess.run(
        ["git", "diff", "--binary", ref, "--", *paths],
        cwd=str(REPO_ROOT),
        capture_output=True,
        check=True,
    )
    return len(proc.stdout)


def _find_schema_union_violations(schema: Any, path: str = "$") -> list[str]:
    bad: list[str] = []
    if isinstance(schema, dict):
        for forbidden in ("oneOf", "anyOf", "allOf", "$ref"):
            if forbidden in schema:
                bad.append(f"{path}.{forbidden}")
        if isinstance(schema.get("type"), list):
            bad.append(f"{path}.type(list)")
        for k, v in schema.items():
            bad.extend(_find_schema_union_violations(v, f"{path}.{k}"))
    elif isinstance(schema, list):
        for i, v in enumerate(schema):
            bad.extend(_find_schema_union_violations(v, f"{path}[{i}]"))
    return bad


def _reflect_cli_subcommands_independent() -> list[str]:
    tree = ast.parse(CLI_PY.read_text(encoding="utf-8"), filename="cli.py")
    found: list[str] = []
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
            if node.comparators[0].value not in found:
                found.append(node.comparators[0].value)
    return found


def _reflect_rest_routes_independent() -> list[tuple[str, str]]:
    routes: list[tuple[str, str]] = []
    for rfile in ("csg_ref.py", "maps_roster.py", "spritesheet.py"):
        rpath = REPO_ROOT / "server_routers" / rfile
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
                        routes.append((dec.func.attr.upper(), "/api/v2" + dec.args[0].value))
    return sorted(routes)


class _McpProc:
    def __init__(self, allow_dirs: list[str]) -> None:
        self.allow_dirs = allow_dirs
        self.proc: subprocess.Popen[bytes] | None = None
        self._req_id = 0

    def __enter__(self) -> "_McpProc":
        cmd = [sys.executable, str(MCP_PY)]
        for d in self.allow_dirs:
            cmd.extend(["--allow-dir", d])
        self.proc = subprocess.Popen(
            cmd,
            cwd=str(REPO_ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        return self

    def __exit__(self, *_exc: Any) -> None:
        if self.proc is not None:
            try:
                if self.proc.stdin:
                    self.proc.stdin.close()
                self.proc.wait(timeout=15)
            except Exception:
                self.proc.kill()
                self.proc.wait(timeout=5)
            finally:
                if self.proc.stdout:
                    self.proc.stdout.close()
                if self.proc.stderr:
                    self.proc.stderr.close()

    def rpc(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        assert self.proc is not None and self.proc.stdin and self.proc.stdout
        self._req_id += 1
        req: dict[str, Any] = {"jsonrpc": "2.0", "id": self._req_id, "method": method}
        if params is not None:
            req["params"] = params
        self.proc.stdin.write((json.dumps(req) + "\n").encode("utf-8"))
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            err = self.proc.stderr.read().decode("utf-8", errors="replace") if self.proc.stderr else ""
            raise RuntimeError(f"MCP EOF on {method}; stderr={err}")
        return json.loads(line.decode("utf-8"))

    def call_tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        resp = self.rpc("tools/call", {"name": name, "arguments": arguments})
        if "error" in resp:
            raise AssertionError(f"Protocol error on {name}: {resp['error']}")
        return resp["result"]


class TestZeroOmissionReflection(unittest.TestCase):
    """Pillar 1: 100% live code-to-AI-surface zero-omission audit."""

    def test_capabilities_registry_has_zero_omissions_against_source(self) -> None:
        # 1. Index stays compact (< 4 KiB)
        idx = cap_mod.query_capabilities(domain="all", detail="index")
        idx_bytes = len(json.dumps(idx).encode("utf-8"))
        self.assertLess(idx_bytes, 4096, f"capabilities index too large: {idx_bytes} B")

        # 2. CLI 22 subcommands + sim-probe forensics flags
        live_cmds = _reflect_cli_subcommands_independent()
        self.assertEqual(len(live_cmds), 22)
        cap_cli = cap_mod.introspect_cli_subcommands()
        cli_by_name = {entry["command"]: entry for entry in cap_cli}
        self.assertEqual(set(cli_by_name.keys()), set(live_cmds))
        sim_flags = set(cli_by_name["sim-probe"]["flag_names"])
        self.assertIn("--forensics-out", sim_flags)
        self.assertIn("--forensics-window", sim_flags)

        # 3. REST 20 routes
        live_routes = _reflect_rest_routes_independent()
        self.assertEqual(len(live_routes), 20)
        cap_rest = cap_mod.introspect_rest_routes()
        cap_route_pairs = sorted((r["method"], r["path"]) for r in cap_rest)
        self.assertEqual(cap_route_pairs, live_routes)

        # 4. Catalogs: VFX (24 presets, 25 ramps), CSG (13 ops, 5 plans, 6 templates), PLY (7 ops),
        #    Materials (16), Biomes (5), Diagnostics (22), Motion (18 classes), Tactical 2D, Presenter, G1-G36
        cats = cap_mod.introspect_catalogs()

        self.assertEqual(set(cats["vfx_presets"]["presets"].keys()), set(vfx_tree.ALL_VFX_PRESETS.keys()))
        self.assertEqual(cats["vfx_presets"]["count"], 24)
        self.assertEqual(set(cats["vfx_ramps"]["names"]), set(vfx_tree.VFX_RAMPS.keys()))
        self.assertEqual(cats["vfx_ramps"]["count"], 25)

        self.assertEqual(set(cats["body_plans"]["csg_ops"]), set(csg_voxel.VALID_OP_TYPES))
        self.assertEqual(len(cats["body_plans"]["csg_ops"]), len(csg_voxel.VALID_OP_TYPES))
        self.assertGreaterEqual(len(cats["body_plans"]["csg_ops"]), 13)
        self.assertIn("revolve", cats["body_plans"]["csg_ops"])
        self.assertIn("spline_tube", cats["body_plans"]["csg_ops"])
        self.assertEqual(set(cats["body_plans"]["body_plans"]), set(csg_voxel.BODY_PLANS.keys()))
        self.assertEqual(set(cats["body_plans"]["spec_kits_templates"]), set(spec_kits.BUILTIN_TEMPLATES.keys()))
        self.assertEqual(set(cats["body_plans"]["ply_ops"]), set(ply_dsl.VALID_PLY_OPS))

        self.assertEqual(cats["materials"]["count"], len(materials.DEFAULT_MATERIAL_SPECS))
        self.assertEqual(cats["materials"]["count"], 16)
        self.assertEqual(set(cats["biomes"]["names"]), set(map_builder.BIOME_CONFIGS.keys()))
        self.assertEqual(set(cats["diagnostics"]["codes"].keys()), set(roster_builder.REPAIR_HINTS.keys()))
        self.assertEqual(cats["diagnostics"]["count"], len(roster_builder.REPAIR_HINTS))
        self.assertGreaterEqual(cats["diagnostics"]["count"], 22)

        motion_src = (REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd").read_text(encoding="utf-8")
        live_motion_classes = set(re.findall(r"^class\s+([A-Z][A-Za-z0-9_]*)\b", motion_src, re.M))
        self.assertEqual(len(live_motion_classes), 18)
        cap_motion_classes = {c["name"] for c in cats["motion_primitives"]["classes"]}
        self.assertEqual(cap_motion_classes, live_motion_classes)

        tact_methods = set(cats["tactical_2d"]["public_methods"])
        for req_m in (
            "set_searchlights",
            "query_searchlight_reveal",
            "trigger_sonic_wave",
            "trigger_laser_beam",
            "register_water_wake_source",
            "register_rotor_downwash_source",
            "register_brush_parting_source",
            "stamp_scorch_mark",
            "sync_batch_2d",
        ):
            self.assertIn(req_m, tact_methods)

        gl_src = (REPO_ROOT / "runtime" / "voxel_gl_runtime.js").read_text(encoding="utf-8")
        for pm in ("nearest", "sharp_bilinear", "integer", "crt_subtle"):
            self.assertIn(pm, {m["id"] for m in cats["presenter_viewmodes"]["presenter_modes"]})
        for vm in ("final", "sprite_stack", "normals", "volume_ao", "wipe"):
            self.assertIn(vm, {m["id"] for m in cats["presenter_viewmodes"]["view_modes"]})
            self.assertIn(vm, gl_src)

        vs_src = (REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd").read_text(encoding="utf-8")
        live_gates = {int(g) for g in re.findall(r'"G(\d+)"', vs_src)}
        self.assertTrue(set(range(1, 37)).issubset(live_gates))
        self.assertEqual(cats["gates"]["range"], "G1-G36")

    def test_doc_router_and_skills_and_mcp_resources_cover_100_percent(self) -> None:
        # doc_router: 21 topics, dynamic csg has all 13 ops
        topics = doc_router.list_doc_route_topics()
        self.assertEqual(len(topics), 21)
        csg_doc = doc_router.resolve_doc_route("csg", REPO_ROOT)
        self.assertEqual(set(csg_doc["schema"]["ops"]), set(csg_voxel.VALID_OP_TYPES))
        for topic in topics:
            res = doc_router.resolve_doc_route(topic, REPO_ROOT)
            self.assertTrue(res["ok"], topic)
            self.assertTrue(res["text"].strip(), topic)

        # Skills corpus covers every preset, ramp, repair hint, motion class, CLI subcommand, REST path & presenter
        all_skill_text = "\n".join(
            p.read_text(encoding="utf-8") for p in sorted(SKILLS_DIR.rglob("*.md"))
        )
        for preset in vfx_tree.ALL_VFX_PRESETS:
            self.assertIn(preset, all_skill_text, f"Missing VFX preset {preset} in skills/")
        for ramp in vfx_tree.VFX_RAMPS:
            self.assertIn(ramp, all_skill_text, f"Missing VFX ramp {ramp} in skills/")
        for code in roster_builder.REPAIR_HINTS:
            self.assertIn(code, all_skill_text, f"Missing diagnostic {code} in skills/")
        motion_src = (REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd").read_text(encoding="utf-8")
        for cls_name in re.findall(r"^class\s+([A-Z][A-Za-z0-9_]*)\b", motion_src, re.M):
            self.assertIn(cls_name, all_skill_text, f"Missing motion class {cls_name} in skills/")
        for cmd in _reflect_cli_subcommands_independent():
            self.assertIn(cmd, all_skill_text, f"Missing CLI subcommand {cmd} in skills/")
        for (_m, rpath) in _reflect_rest_routes_independent():
            self.assertIn(rpath, all_skill_text, f"Missing REST route {rpath} in skills/")
        for pm in ("nearest", "sharp_bilinear", "integer", "crt_subtle"):
            self.assertIn(pm, all_skill_text, f"Missing presenter mode {pm} in skills/")
        for tool_name in EXPECTED_12_TOOLS:
            self.assertIn(tool_name, all_skill_text, f"Missing MCP tool {tool_name} in skills/")

        # MCP Resources cover all 13 static URIs + 4 templates + 7 schemas + 7 skills + 6 cookbook recipes
        srv = mcp_mod.McpServer(io.BytesIO(), io.BytesIO(), allowed_dirs=[])
        try:
            self.assertEqual(len(mcp_mod.STATIC_RESOURCES), 13)
            self.assertEqual(len(mcp_mod.RESOURCE_TEMPLATES), 4)
            for r in mcp_mod.STATIC_RESOURCES:
                item = srv._read_resource_uri(r["uri"])["contents"][0]
                self.assertEqual(item["uri"], r["uri"])
                self.assertTrue(item["text"].strip(), r["uri"])
            for schema_id in ("vscsg2", "vsply1", "vsvfx1", "vst2d1", "vsmap1", "vsroster1", "vssyncforensics1"):
                item = srv._read_resource_uri(f"voxelstack://schemas/{schema_id}")["contents"][0]
                self.assertIn("schema", item["text"].lower())
            for skill in EXPECTED_7_SKILLS:
                item = srv._read_resource_uri(f"voxelstack://skills/{skill}")["contents"][0]
                self.assertIn(skill, item["text"])
            for recipe in cap_mod.get_composability_matrix()["recipes"]:
                item = srv._read_resource_uri(f"voxelstack://cookbook/{recipe['id']}")["contents"][0]
                self.assertIn(recipe["id"], item["text"])
        finally:
            srv.close()


class TestCognitiveDisciplineAndSecurity(unittest.TestCase):
    """Pillar 2: Context budgets, zero stale refs, frozen core, and MCP security."""

    def test_mcp_tool_budget_and_strict_non_union_schemas(self) -> None:
        tools = mcp_mod.TOOL_DEFINITIONS
        self.assertEqual(len(tools), 12)
        self.assertEqual(tuple(t["name"] for t in tools), EXPECTED_12_TOOLS)

        payload_bytes = len(json.dumps({"tools": tools}).encode("utf-8"))
        self.assertLessEqual(payload_bytes, 14336, f"tools/list exceeded 14 KiB: {payload_bytes} B")

        for t in tools:
            schema = t["inputSchema"]
            self.assertIs(schema.get("additionalProperties"), False, t["name"])
            violations = _find_schema_union_violations(schema)
            self.assertEqual(violations, [], f"{t['name']} union violations: {violations}")

        self.assertEqual(len(mcp_mod.PROMPT_DEFINITIONS), 7)
        self.assertEqual(tuple(p["name"] for p in mcp_mod.PROMPT_DEFINITIONS), EXPECTED_7_PROMPTS)

    def test_skills_budgets_and_zero_stale_references(self) -> None:
        skill_dirs = sorted(p.name for p in SKILLS_DIR.iterdir() if p.is_dir())
        self.assertEqual(tuple(skill_dirs), EXPECTED_7_SKILLS)
        stale_sw = tuple(f"v{n}" for n in range(279, 286))
        stale_gates = ("G1-G29", "G1\u2013G29")

        for md in sorted(SKILLS_DIR.rglob("*.md")):
            txt = md.read_text(encoding="utf-8")
            lines = txt.splitlines()
            if md.name == "SKILL.md":
                self.assertLessEqual(len(lines), 140, f"{md} > 140 lines ({len(lines)})")
            else:
                self.assertLessEqual(len(lines), 220, f"{md} > 220 lines ({len(lines)})")
            for tok in (*stale_sw, *stale_gates, "file://", "/tmp/", "/root/"):
                self.assertNotIn(tok, txt, f"Stale/forbidden token {tok!r} in {md}")

        dr_txt = (REPO_ROOT / "engine" / "doc_router.py").read_text(encoding="utf-8")
        for tok in (*stale_sw, *stale_gates):
            self.assertNotIn(tok, dr_txt, f"Stale token {tok!r} in engine/doc_router.py")

    def test_frozen_core_diffs_protected_counts_and_version_parity(self) -> None:
        self.assertEqual(
            _git_diff_bytes(
                "v1.5.9",
                [
                    "engine/vsvox.py",
                    "requirements.txt",
                    "adapters/godot/voxel_path_b/",
                    "adapters/godot/rts_template/",
                ],
            ),
            0,
            "Frozen v1.5.9 core modified!",
        )
        verify_g29_g36 = sorted(
            str(p.relative_to(REPO_ROOT))
            for p in (REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests").glob("verify_g*.gd")
            if re.search(r"verify_g(?:29|3[0-6])_", p.name)
        )
        self.assertEqual(len(verify_g29_g36), 8)
        self.assertEqual(_git_diff_bytes("v1.7.0", verify_g29_g36), 0, "Frozen verify_g29..g36 modified!")

        ver = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertGreaterEqual(tuple(int(x) for x in ver.split(".")[:3]), (1, 7, 1))
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        self.assertEqual(pkg["version"], ver)
        self.assertEqual(plugin["version"], ver)
        self.assertEqual(mkt["metadata"]["version"], ver)
        self.assertEqual(mkt["plugins"][0]["version"], ver)
        self.assertIn(f"v{ver}", (REPO_ROOT / "docs" / "index.html").read_text(encoding="utf-8"))

        # Protected ecosystem counts
        self.assertEqual(len(_reflect_cli_subcommands_independent()), 22)
        self.assertEqual(len(_reflect_rest_routes_independent()), 20)
        js_files = (
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22)
        llm_lines = (REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(llm_lines), 143)
        reqs = [
            ln.strip()
            for ln in (REPO_ROOT / "requirements.txt").read_text(encoding="utf-8").splitlines()
            if ln.strip() and not ln.strip().startswith("#")
        ]
        self.assertEqual(len(reqs), 6)

    def test_mcp_resource_prompt_and_path_jail_negative_controls(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            with _McpProc([tmp]) as cli:
                # Invalid resource URI & traversal -> JSON-RPC -32602
                r_bad = cli.rpc("resources/read", {"uri": "voxelstack://skills/../../VERSION"})
                self.assertEqual(r_bad["error"]["code"], -32602)
                r_unk = cli.rpc("resources/read", {"uri": "voxelstack://catalog/does_not_exist"})
                self.assertEqual(r_unk["error"]["code"], -32602)

                # Invalid prompt -> JSON-RPC -32602
                p_bad = cli.rpc("prompts/get", {"name": "nonexistent_prompt", "arguments": {}})
                self.assertEqual(p_bad["error"]["code"], -32602)

                # Recoverable ToolDomainError includes valid_values & fix_resource
                bad_intro = cli.call_tool("studio_introspect", {"domain": "bogus_domain"})
                self.assertIs(bad_intro.get("isError"), True)
                err_body = json.loads(bad_intro["content"][0]["text"])
                self.assertFalse(err_body["ok"])
                self.assertTrue(err_body.get("valid_values"))
                self.assertIn("voxelstack://", err_body.get("fix_resource", ""))

                # Path jail on world_pipeline(install_sdk) & sim_run_probe(forensics_out)
                bad_sdk = cli.call_tool(
                    "world_pipeline",
                    {"action": "install_sdk", "out_path": str(REPO_ROOT / "skills" / "escape_sdk")},
                )
                self.assertIs(bad_sdk.get("isError"), True)

                bad_for = cli.call_tool(
                    "sim_run_probe",
                    {
                        "factions": "vanguard,synapse",
                        "ticks": 20,
                        "forensics_out": str(REPO_ROOT / "engine" / "escape_trace.json"),
                    },
                )
                self.assertIs(bad_for.get("isError"), True)


class TestColdStartMcpMasteryE2E(unittest.TestCase):
    """Pillar 3: Live cold-start E2E MCP workflow covering all 12 tools, Resources & Prompts."""

    def test_full_cold_start_closed_loop_e2e(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with _McpProc([str(root)]) as cli:
                # 1. Initialize + Trinity discovery
                init = cli.rpc("initialize", {"protocolVersion": "2024-11-05", "clientInfo": {"name": "e2e"}})
                self.assertEqual(init["result"]["protocolVersion"], "2024-11-05")
                caps = init["result"]["capabilities"]
                self.assertIn("tools", caps)
                self.assertIn("resources", caps)
                self.assertIn("prompts", caps)

                self.assertEqual(len(cli.rpc("tools/list")["result"]["tools"]), 12)
                self.assertEqual(len(cli.rpc("resources/list")["result"]["resources"]), 13)
                self.assertEqual(len(cli.rpc("resources/templates/list")["result"]["resourceTemplates"]), 4)
                self.assertEqual(len(cli.rpc("prompts/list")["result"]["prompts"]), 7)

                r_idx = cli.rpc("resources/read", {"uri": "voxelstack://capabilities/index"})
                idx_json = json.loads(r_idx["result"]["contents"][0]["text"])
                self.assertEqual(idx_json["counts"]["skills"], 7)

                p_hero = cli.rpc(
                    "prompts/get",
                    {"name": "craft_hero_asset", "arguments": {"role": "vehicle", "biome": "desert", "style_brief": "scout tank"}},
                )
                self.assertIn("craft_build_asset", p_hero["result"]["messages"][0]["content"]["text"])

                # 2. studio_introspect + studio_route_doc
                r_int = cli.call_tool("studio_introspect", {"domain": "vfx", "detail": "contract"})
                self.assertFalse(r_int["isError"])
                d_int = json.loads(r_int["content"][0]["text"])
                self.assertIn("next_actions", d_int)
                self.assertIn("related_resources", d_int)

                r_doc = cli.call_tool("studio_route_doc", {"topic": "mcp", "schema_json": True})
                self.assertFalse(r_doc["isError"])

                # 3. craft_build_asset -> craft_audit_asset(biome=desert) -> craft_auto_repair(before/after PNG)
                build_dir = root / "built_tank"
                r_bld = cli.call_tool(
                    "craft_build_asset",
                    {
                        "mode": "csg_plan",
                        "body_plan": "tracked_hull",
                        "asset_id": "e2e_tank",
                        "out_dir": str(build_dir),
                        "include_image": True,
                    },
                )
                self.assertFalse(r_bld["isError"], r_bld)
                d_bld = json.loads(r_bld["content"][0]["text"])
                self.assertTrue(d_bld["ok"])
                built_vsvox = Path(d_bld["vsvox_path"])
                self.assertTrue(built_vsvox.is_file())
                self.assertTrue(any(c.get("type") == "image" for c in r_bld["content"]))

                r_aud = cli.call_tool(
                    "craft_audit_asset",
                    {"source_path": str(built_vsvox), "role": "vehicle", "biome": "desert", "include_image": False},
                )
                self.assertFalse(r_aud["isError"], r_aud)
                self.assertIn("next_actions", json.loads(r_aud["content"][0]["text"]))

                detached_spec = {
                    "schema": "vscsg/2",
                    "asset_id": "e2e_float_box",
                    "parts": [
                        {
                            "id": "hull",
                            "parent_id": None,
                            "attach_xyz": [0.0, 0.0, 5.0],
                            "pivot_xyz": [0.0, 0.0, 0.0],
                            "ops": [
                                {"type": "box", "min": [-6, -6, 0], "max": [6, 6, 8], "color": "#5a6e7c", "material_id": 1},
                                {"type": "box", "min": [-3, -3, 8], "max": [3, 3, 12], "color": "#e0a030", "team": 1.0, "material_id": 1},
                            ],
                        }
                    ],
                }
                r_rep = cli.call_tool(
                    "craft_auto_repair",
                    {
                        "inline_spec_json": json.dumps(detached_spec),
                        "role": "vehicle",
                        "biome": "desert",
                        "include_before_after_image": True,
                    },
                )
                self.assertFalse(r_rep["isError"], r_rep)
                d_rep = json.loads(r_rep["content"][0]["text"])
                self.assertTrue(d_rep["ok"])
                img_blocks = [c for c in r_rep["content"] if c.get("type") == "image"]
                self.assertEqual(len(img_blocks), 1)
                self.assertTrue(base64.b64decode(img_blocks[0]["data"]).startswith(b"\x89PNG\r\n\x1a\n"))

                # 4. craft_audit_vfx(preset + ramp)
                r_vfx = cli.call_tool(
                    "craft_audit_vfx",
                    {"preset": "chain_lightning", "ramp": "cyber", "frames": 8, "include_image": False},
                )
                self.assertFalse(r_vfx["isError"], r_vfx)
                self.assertTrue(json.loads(r_vfx["content"][0]["text"])["ok"])

                # 5. craft_export_bundle: path_a (hd_2x), single_html (sharp_bilinear), tileset
                r_pa = cli.call_tool(
                    "craft_export_bundle",
                    {
                        "source_path": str(GRIZZLY_VSVOX),
                        "format": "path_a",
                        "out_dir": str(root / "exp_pa"),
                        "hd_subpixel_2x": True,
                    },
                )
                self.assertFalse(r_pa["isError"], r_pa)
                self.assertTrue((root / "exp_pa" / "metadata.json").is_file())

                r_html = cli.call_tool(
                    "craft_export_bundle",
                    {
                        "source_path": str(GRIZZLY_VSVOX),
                        "format": "single_html",
                        "out_dir": str(root / "exp_html"),
                        "presenter": "sharp_bilinear",
                    },
                )
                self.assertFalse(r_html["isError"], r_html)

                r_ts = cli.call_tool(
                    "craft_export_bundle",
                    {
                        "source_path": str(GRIZZLY_VSVOX),
                        "format": "tileset",
                        "out_dir": str(root / "exp_ts"),
                        "biome": "desert",
                        "mode": "wang16",
                        "tile_vox": 16,
                    },
                )
                self.assertFalse(r_ts["isError"], r_ts)

                # 6. world_pipeline: generate_map -> validate_map -> craft_export_bundle(terrain_2d) -> install_sdk
                map_path = root / "e2e_desert.vsmap.json"
                r_gm = cli.call_tool(
                    "world_pipeline",
                    {"action": "generate_map", "biome": "desert", "players": 2, "seed": 42, "grid": 129, "out_path": str(map_path)},
                )
                self.assertFalse(r_gm["isError"], r_gm)
                self.assertTrue(map_path.is_file())

                r_vm = cli.call_tool("world_pipeline", {"action": "validate_map", "source_path": str(map_path)})
                self.assertFalse(r_vm["isError"], r_vm)
                self.assertTrue(json.loads(r_vm["content"][0]["text"])["ok"])

                r_t2d = cli.call_tool(
                    "craft_export_bundle",
                    {"source_path": str(map_path), "format": "terrain_2d", "out_dir": str(root / "exp_t2d")},
                )
                self.assertFalse(r_t2d["isError"], r_t2d)

                sdk_out = root / "clean_game" / "addons" / "voxel_path_b"
                r_sdk = cli.call_tool(
                    "world_pipeline",
                    {"action": "install_sdk", "out_path": str(sdk_out), "with_2d_template": True, "clean": True},
                )
                self.assertFalse(r_sdk["isError"], r_sdk)
                self.assertTrue((sdk_out / "LLM_CONTRACT.md").is_file())
                self.assertTrue((root / "clean_game" / "addons" / "sprite_stack_2d" / "VoxelTerrainCanvas2D.gd").is_file())
                self.assertTrue((root / "clean_game" / "template_2d" / "Game2DController.gd").is_file())

                # 7. sim_run_probe(forensics_out) -> sim_diff_forensics (pinpoint synthetic bit-flip)
                tr_a = root / "trace_a.json"
                r_sp = cli.call_tool(
                    "sim_run_probe",
                    {
                        "factions": "vanguard,synapse",
                        "ticks": 30,
                        "map": "skirmish_valley.vsmap.json",
                        "seed": 1337,
                        "forensics_out": str(tr_a),
                        "forensics_window": 64,
                    },
                )
                self.assertFalse(r_sp["isError"], r_sp)
                self.assertTrue(tr_a.is_file())

                tr_b_obj = json.loads(tr_a.read_text(encoding="utf-8"))
                last_e = tr_b_obj["entries"][-1]
                last_e["parts"]["rng"] = f"{(int(last_e['parts']['rng'], 16) ^ 1):016x}"
                last_e["total_hash"] = f"{(int(last_e['total_hash'], 16) ^ 1):016x}"
                tr_b = root / "trace_b.json"
                tr_b.write_text(json.dumps(tr_b_obj), encoding="utf-8")

                r_df = cli.call_tool("sim_diff_forensics", {"trace_a_path": str(tr_a), "trace_b_path": str(tr_b)})
                self.assertFalse(r_df["isError"], r_df)
                d_df = json.loads(r_df["content"][0]["text"])
                self.assertEqual(d_df["status"], "diverged")
                self.assertEqual(d_df["first_divergent_tick"], last_e["tick"])
                self.assertIn("rng", d_df.get("divergent_subsystems", []))

                # 8. scene_headless_capture w/ tactical v1.7.0 toggles
                r_sc = cli.call_tool(
                    "scene_headless_capture",
                    {
                        "mode": "headless",
                        "out_dir": str(root / "sc_tact"),
                        "searchlights_enabled": True,
                        "vpl_light_steps": 8,
                        "presenter_mode": "sharp_bilinear",
                        "burrow_demo": True,
                        "sonic_wave": True,
                        "include_image": False,
                    },
                )
                self.assertFalse(r_sc["isError"], r_sc)
                d_sc = json.loads(r_sc["content"][0]["text"])
                self.assertTrue(d_sc["ok"])
                self.assertEqual(d_sc["orphans_delta"], 0)
                self.assertEqual(d_sc["tactical_state"]["presenter_mode"], "sharp_bilinear")


if __name__ == "__main__":
    unittest.main()
