"""VoxelStack Studio v1.7.1 — Studio UI/UX, i18n, Aesthetic/Self-Repair API & Frozen Contracts."""

from __future__ import annotations

import asyncio
import json
import re
import shutil
import subprocess
import sys
import unittest
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server  # noqa: E402
from engine import doc_router  # noqa: E402

FRONTEND_DIR = REPO_ROOT / "frontend"
CLI_PY = REPO_ROOT / "cli.py"
TEMPLATE_2D_DIR = REPO_ROOT / "adapters" / "godot" / "template_2d"
SAMPLE_VSVOX = "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox"


async def _asgi_post_json(app: Any, path: str, payload: dict[str, Any]) -> tuple[int, dict[str, Any]]:
    raw_body = json.dumps(payload).encode("utf-8")
    sent = False

    async def receive() -> dict[str, Any]:
        nonlocal sent
        if not sent:
            sent = True
            return {"type": "http.request", "body": raw_body, "more_body": False}
        return {"type": "http.request", "body": b"", "more_body": False}

    status_code = 500
    chunks: list[bytes] = []

    async def send(message: dict[str, Any]) -> None:
        nonlocal status_code
        if message["type"] == "http.response.start":
            status_code = int(message["status"])
        elif message["type"] == "http.response.body":
            chunks.append(message.get("body", b""))

    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": "POST",
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": b"",
        "headers": [
            (b"content-type", b"application/json"),
            (b"content-length", str(len(raw_body)).encode("ascii")),
            (b"host", b"127.0.0.1"),
        ],
        "client": ("127.0.0.1", 12345),
        "server": ("127.0.0.1", 8000),
    }
    await app(scope, receive, send)
    raw_out = b"".join(chunks).decode("utf-8", errors="replace")
    try:
        parsed = json.loads(raw_out) if raw_out else {}
    except json.JSONDecodeError:
        parsed = {"raw": raw_out}
    return status_code, parsed


def _git_diff_bytes(ref: str, pathspecs: list[str]) -> int:
    proc = subprocess.run(
        ["git", "diff", ref, "--", *pathspecs],
        cwd=str(REPO_ROOT),
        capture_output=True,
        check=True,
    )
    return len(proc.stdout)


def _detached_vscsg_spec() -> dict[str, Any]:
    return {
        "schema": "vscsg/2",
        "asset_id": "v171_float_tank",
        "canonical_dz": 1.0,
        "role": "vehicle",
        "palette": {
            "dark": "#232a32",
            "hull": "#4f6578",
            "turret": "#2f3d4a",
            "trim": "#d9a441",
            "barrel": "#b8c7d4",
        },
        "parts": [
            {
                "id": "hull",
                "grid_xyz": [14, 18, 6],
                "pivot_xyz": [7.0, 9.0, 0.0],
                "attach_xyz": [0.0, 0.0, 4.0],
                "caster_layer_default": 0,
                "ops": [
                    {"op": "add", "type": "box", "min": [0, 0, 0], "max": [3, 17, 4], "color": "dark"},
                    {"op": "add", "type": "box", "min": [10, 0, 0], "max": [13, 17, 4], "color": "dark"},
                    {"op": "add", "type": "box", "min": [2, 2, 1], "max": [11, 15, 5], "color": "hull"},
                    {"op": "add", "type": "box", "min": [3, 14, 3], "max": [10, 16, 4], "color": "trim"},
                ],
            },
            {
                "id": "turret",
                "parent_id": "hull",
                "grid_xyz": [8, 12, 5],
                "pivot_xyz": [4.0, 4.0, 0.0],
                "attach_xyz": [0.0, 0.0, 5.0],
                "caster_layer_default": 1,
                "ops": [
                    {"op": "add", "type": "box", "min": [1, 1, 0], "max": [6, 7, 3], "color": "turret"},
                    {"op": "add", "type": "box", "min": [3, 7, 1], "max": [4, 11, 2], "color": "barrel"},
                    {"op": "add", "type": "box", "min": [2, 3, 3], "max": [5, 5, 4], "color": "trim"},
                ],
            },
        ],
    }


class TestV171FrozenAndCounts(unittest.TestCase):
    def test_frozen_v159_and_v169_diffs_are_zero_bytes(self) -> None:
        v159_bytes = _git_diff_bytes(
            "v1.5.9",
            [
                "engine/vsvox.py",
                "requirements.txt",
                "adapters/godot/voxel_path_b/",
                "adapters/godot/rts_template/",
            ],
        )
        self.assertEqual(v159_bytes, 0, f"Frozen v1.5.9 files modified ({v159_bytes} B)")

        verify_g29_g35 = sorted(
            str(p.relative_to(REPO_ROOT))
            for p in (REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests").glob("verify_g*.gd")
            if re.search(r"verify_g(?:29|3[0-5])_", p.name)
        )
        self.assertEqual(len(verify_g29_g35), 7, f"Expected verify_g29..g35, found {verify_g29_g35}")
        v169_bytes = _git_diff_bytes("v1.6.9", verify_g29_g35)
        self.assertEqual(v169_bytes, 0, f"Frozen v1.6.9 verify_g29..g35 files modified ({v169_bytes} B)")

    def test_exact_ecosystem_counts_and_v286_cache(self) -> None:
        # 22 JS files
        js_files = (
            list(FRONTEND_DIR.glob("*.js"))
            + list((FRONTEND_DIR / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22)

        # 20 /api/v2/* routes
        routes: list[str] = []
        for rp in sorted((REPO_ROOT / "server_routers").glob("*.py")):
            rt = rp.read_text(encoding="utf-8")
            routes.extend(re.findall(r'@(?:router|app)\.(?:get|post|put|delete|patch)\("([^"]*)"', rt))
        self.assertEqual(len(routes), 20)

        # 22 CLI subcommands
        cli_text = CLI_PY.read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)), 22)

        # >= 16 skill MDs (each SKILL.md <= 140 lines)
        skill_mds = list((REPO_ROOT / "skills").rglob("*.md"))
        self.assertGreaterEqual(len(skill_mds), 16)
        for smd in (REPO_ROOT / "skills").glob("*/SKILL.md"):
            self.assertLessEqual(len(smd.read_text(encoding="utf-8").splitlines()), 140, str(smd))

        # >= 21 doc_router topics
        self.assertGreaterEqual(len(doc_router.DOC_ROUTE_TOPICS), 21)

        # 32 SHELL_URLS + voxelstack-shell-v286 + zero stale v285
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v286";', sw_text)
        shell_m = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_m)
        assert shell_m is not None
        self.assertEqual(len(re.findall(r'"([^"]+)"', shell_m.group(1))), 32)

        for target in [FRONTEND_DIR, REPO_ROOT / "engine" / "doc_router.py", REPO_ROOT / "tests"]:
            paths = [target] if target.is_file() else sorted(target.rglob("*"))
            for fp in paths:
                if not fp.is_file() or fp.suffix not in {".html", ".js", ".mjs", ".css", ".json", ".py"}:
                    continue
                if fp.resolve() == Path(__file__).resolve():
                    continue
                ftxt = fp.read_text(encoding="utf-8", errors="ignore")
                self.assertNotIn("v285", ftxt, f"Stale v285 in {fp}")
                self.assertNotIn("v=285", ftxt, f"Stale v=285 in {fp}")


class TestV171AuthorCheckApi(unittest.TestCase):
    def test_legacy_call_preserves_schema_without_aesthetic_or_repair(self) -> None:
        status, data = asyncio.run(
            _asgi_post_json(server.app, "/api/v2/llm/author-check", {"vsvox_path": SAMPLE_VSVOX, "role": "vehicle"})
        )
        self.assertEqual(status, 200, data)
        self.assertNotIn("aesthetic_audit", data)
        self.assertNotIn("aesthetic_summary", data)
        self.assertNotIn("self_repair", data)

    def test_biome_desert_returns_aesthetic_audit_and_summary(self) -> None:
        status, data = asyncio.run(
            _asgi_post_json(
                server.app,
                "/api/v2/llm/author-check",
                {"vsvox_path": SAMPLE_VSVOX, "role": "vehicle", "biome": "desert"},
            )
        )
        self.assertEqual(status, 200, data)
        self.assertIn("aesthetic_audit", data)
        self.assertIn("aesthetic_summary", data)
        self.assertIsInstance(data["aesthetic_audit"], dict)
        self.assertEqual(data["aesthetic_audit"].get("biome"), "desert")
        self.assertIsInstance(data["aesthetic_summary"], dict)

    def test_invalid_biome_returns_http_400(self) -> None:
        status, data = asyncio.run(
            _asgi_post_json(
                server.app,
                "/api/v2/llm/author-check",
                {"vsvox_path": SAMPLE_VSVOX, "role": "vehicle", "biome": "invalid_xyz"},
            )
        )
        self.assertEqual(status, 400, data)

    def test_auto_repair_on_detached_vscsg_returns_before_after_strips(self) -> None:
        status, data = asyncio.run(
            _asgi_post_json(
                server.app,
                "/api/v2/llm/author-check",
                {"spec": _detached_vscsg_spec(), "role": "vehicle", "auto_repair": True},
            )
        )
        self.assertEqual(status, 200, data)
        sr = data.get("self_repair")
        self.assertIsInstance(sr, dict, data)
        assert isinstance(sr, dict)
        self.assertTrue(sr.get("applied"), sr)
        self.assertFalse(sr.get("before_ok"), sr)
        self.assertTrue(sr.get("after_ok"), sr)
        self.assertTrue(sr.get("before_strip_png_b64"), sr)
        self.assertTrue(sr.get("after_strip_png_b64"), sr)
        self.assertIsInstance(sr.get("repaired_spec"), dict, sr)


class TestV171FrontendAndGodotContracts(unittest.TestCase):
    def test_index_html_and_styles_contracts(self) -> None:
        html = (FRONTEND_DIR / "index.html").read_text(encoding="utf-8")
        self.assertIn("<title>VoxelStack Studio v1.7.0</title>", html)
        self.assertIn('id="studio-workspace-switcher"', html)
        self.assertIn('id="unified-telemetry-bar"', html)
        self.assertIn('id="command-palette-dialog"', html)
        compat_m = re.search(
            r'<div[^>]*class="[^"]*topbar-compat-hidden[^"]*"[^>]*>([\s\S]*?)</div>',
            html,
        )
        self.assertIsNotNone(compat_m, "Missing .topbar-compat-hidden wrapper")
        assert compat_m is not None
        inner = compat_m.group(1)
        for btn_id in ("btn-save-proj", "btn-batch-modal", "btn-export-zip"):
            self.assertIn(f'id="{btn_id}"', inner, f"{btn_id} must be inside .topbar-compat-hidden")

        css = (FRONTEND_DIR / "styles.css").read_text(encoding="utf-8")
        self.assertIn('[data-theme="high-contrast"]', css)
        self.assertIn("prefers-reduced-motion", css)

    def test_i18n_parity_and_zero_missing_keys_via_node(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required")
        script = r"""
import fs from "node:fs";
import assert from "node:assert/strict";
const src = fs.readFileSync("frontend/i18n.js", "utf8");
const m = src.match(/export const I18N\s*=\s*(\{[\s\S]*?\n\});/);
assert.ok(m, "Could not locate I18N export");
const I18N = new Function("return " + m[1])();
const arKeys = new Set(Object.keys(I18N.ar));
const enKeys = new Set(Object.keys(I18N.en));
assert.deepEqual([...arKeys].filter((k) => !enKeys.has(k)), []);
assert.deepEqual([...enKeys].filter((k) => !arKeys.has(k)), []);
for (const k of arKeys) {
  assert.ok(String(I18N.ar[k] ?? "").trim().length > 0, `Empty AR key: ${k}`);
  assert.ok(String(I18N.en[k] ?? "").trim().length > 0, `Empty EN key: ${k}`);
}
const files = [
  "frontend/index.html",
  "frontend/modules/tab_csg_ref.js",
  "frontend/modules/tab_universal_export.js",
  "frontend/modules/tab_map_roster.js",
  "frontend/viewer3d_gl.js",
];
for (const f of files) {
  const txt = fs.readFileSync(f, "utf8");
  const used = new Set();
  for (const re of [/data-i18n(?:-[a-z]+)?="([^"]+)"/g, /\btr\(\s*["']([a-zA-Z0-9_.-]+)["']/g]) {
    let mm;
    while ((mm = re.exec(txt)) !== null) used.add(mm[1]);
  }
  const missing = [...used].filter((k) => !enKeys.has(k)).sort();
  assert.deepEqual(missing, [], `Missing i18n keys in ${f}: ${missing.join(", ")}`);
}
console.log("I18N_ZERO_MISSING_OK");
"""
        proc = subprocess.run(
            [str(node_bin), "--input-type=module", "-e", script],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("I18N_ZERO_MISSING_OK", proc.stdout)

    def test_template_2d_hud_and_controller_contracts(self) -> None:
        hud_txt = (TEMPLATE_2D_DIR / "Game2DHud.gd").read_text(encoding="utf-8")
        ctrl_txt = (TEMPLATE_2D_DIR / "Game2DController.gd").read_text(encoding="utf-8")

        sdk_class_names: list[str] = []
        for sub in ("voxel_path_b", "rts_template"):
            for gd in (REPO_ROOT / "adapters" / "godot" / sub).glob("*.gd"):
                for cn in re.findall(r"^class_name\s+([A-Za-z_][A-Za-z0-9_]*)", gd.read_text(encoding="utf-8"), flags=re.M):
                    sdk_class_names.append(cn)
        self.assertGreater(len(sdk_class_names), 0)
        for label, txt in (("Game2DHud.gd", hud_txt), ("Game2DController.gd", ctrl_txt)):
            for cn in sdk_class_names:
                self.assertNotRegex(txt, rf"\b{re.escape(cn)}\b", f"{label} must not reference SDK class_name {cn}")

        # Collapsible groups, unit status card, minimap, new signals
        for token in (
            "func _create_collapsible_group(",
            "func set_group_collapsed(",
            "func update_selected_unit_card(",
            "func setup_minimap_terrain(",
            "func update_minimap(",
            "signal searchlight_toggled(",
            "signal vpl_steps_selected(",
            "signal sonic_wave_requested(",
            "signal laser_beam_requested(",
            "signal burrow_toggled(",
            "signal jumpjet_requested(",
            "signal minimap_pan_requested(",
        ):
            self.assertIn(token, hud_txt, f"Missing {token} in Game2DHud.gd")

        for token in (
            "func _on_minimap_pan_requested(",
            "func get_selected_unit_hud_state(",
            "func get_minimap_snapshot(",
            "func set_searchlight_demo_enabled(",
            "func set_vpl_light_steps(",
            "func trigger_demo_sonic_wave(",
            "func trigger_demo_laser_beam(",
            "func set_selected_burrow_enabled(",
            "func trigger_selected_jumpjet(",
        ):
            self.assertIn(token, ctrl_txt, f"Missing {token} in Game2DController.gd")


if __name__ == "__main__":
    unittest.main()
