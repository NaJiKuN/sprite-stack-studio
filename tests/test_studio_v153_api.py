"""Stage S4 (`v1.5.3`) API, Look-Round, Mode Grid-Snap, Single-HTML, Doc-Route & Security Tests.

Uses `unittest.IsolatedAsyncioTestCase` with raw ASGI scope + custom `_build_multipart`
(zero `httpx`, zero `pytest`).
"""

from __future__ import annotations

import base64
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.csg_voxel import build_csg_from_body_plan
from engine.html_exporter import REQUIRED_RUNTIME_SYMBOLS, export_vsvox_single_html
from engine.inverse_ref import render_look_round_strip, snap_reference_grid_mode
from server_routers.security import safe_resolve_path

ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"


def _build_multipart(
    fields: dict[str, str] | None = None,
    files: dict[str, tuple[str, bytes, str]] | None = None,
    boundary: str = "----VoxelStackBoundaryV153",
) -> tuple[bytes, list[tuple[bytes, bytes]]]:
    """Build RFC-7578 multipart/form-data payload using literal CRLF and lowercase headers."""
    chunks: list[bytes] = []
    b_bytes = boundary.encode("ascii")

    for name, val in (fields or {}).items():
        chunks.append(b"--" + b_bytes + b"\r\n")
        chunks.append(f'Content-Disposition: form-data; name="{name}"\r\n\r\n'.encode("utf-8"))
        chunks.append(str(val).encode("utf-8") + b"\r\n")

    for name, (filename, data, ctype) in (files or {}).items():
        chunks.append(b"--" + b_bytes + b"\r\n")
        chunks.append(
            f'Content-Disposition: form-data; name="{name}"; filename="{filename}"\r\n'.encode("utf-8")
        )
        chunks.append(f"Content-Type: {ctype}\r\n\r\n".encode("utf-8"))
        chunks.append(data + b"\r\n")

    chunks.append(b"--" + b_bytes + b"--\r\n")
    body = b"".join(chunks)
    headers = [
        (b"content-type", f"multipart/form-data; boundary={boundary}".encode("ascii")),
        (b"content-length", str(len(body)).encode("ascii")),
    ]
    return body, headers


async def _asgi_call(
    app: Any,
    method: str,
    path: str,
    body: bytes = b"",
    headers: list[tuple[bytes, bytes]] | None = None,
    query_string: bytes = b"",
) -> tuple[int, dict[str, str], bytes]:
    """Invoke a FastAPI/Starlette ASGI app directly with full ASGI scope (zero httpx)."""
    raw_headers = [(k.lower(), v) for (k, v) in (headers or [])]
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
        "headers": raw_headers,
        "client": ("127.0.0.1", 51530),
        "server": ("127.0.0.1", 8765),
    }

    import asyncio

    sent_body = False
    response_done = asyncio.Event()

    async def receive() -> dict[str, Any]:
        nonlocal sent_body
        if not sent_body:
            sent_body = True
            return {"type": "http.request", "body": body, "more_body": False}
        await response_done.wait()
        return {"type": "http.disconnect"}

    status_code = 500
    resp_headers: dict[str, str] = {}
    resp_chunks: list[bytes] = []

    async def send(message: dict[str, Any]) -> None:
        nonlocal status_code, resp_headers
        mtype = message.get("type")
        if mtype == "http.response.start":
            status_code = int(message["status"])
            resp_headers = {
                k.decode("latin-1").lower(): v.decode("latin-1")
                for k, v in message.get("headers", [])
            }
        elif mtype == "http.response.body":
            resp_chunks.append(message.get("body", b""))
            if not message.get("more_body", False):
                response_done.set()

    await app(scope, receive, send)
    response_done.set()
    return status_code, resp_headers, b"".join(resp_chunks)


async def _asgi_json(app: Any, method: str, path: str, payload: dict[str, Any] | None = None) -> tuple[int, dict[str, Any]]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else b""
    hdrs = [(b"content-type", b"application/json")] if payload is not None else []
    status, _rh, raw = await _asgi_call(app, method, path, body=body, headers=hdrs)
    return status, json.loads(raw.decode("utf-8"))


class TestStudioV153Api(unittest.IsolatedAsyncioTestCase):
    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        exp = REPO_ROOT / "exports"
        cls._pre_exports = {p.name for p in exp.iterdir()} if exp.is_dir() else set()

    @classmethod
    def tearDownClass(cls) -> None:
        import shutil
        exp = REPO_ROOT / "exports"
        if exp.is_dir():
            for p in exp.iterdir():
                if p.name not in cls._pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    def test_01_version_skill_and_mode_grid_snap(self) -> None:
        import engine

        ver = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertTrue(ver)
        self.assertEqual(engine.APP_VERSION, ver)

        skill_path = REPO_ROOT / "skills" / "voxelstack-sprite-stacking" / "SKILL.md"
        self.assertTrue(skill_path.is_file())
        self.assertLessEqual(len(skill_path.read_text(encoding="utf-8").splitlines()), 140)

        llm_contract = REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        self.assertLessEqual(len(llm_contract.read_text(encoding="utf-8").splitlines()), 144)

        # Build a 4x upscaled 16x16 pixel-art sprite (64x64) with 1px minority AA corruption per 4x4 cell
        base = np.zeros((16, 16, 4), dtype=np.uint8)
        base[3:13, 4:12] = (72, 128, 196, 255)
        base[5:10, 6:10] = (230, 175, 65, 255)
        up4 = np.repeat(np.repeat(base, 4, axis=0), 4, axis=1)
        # Inject minority speckle in opaque cells + soft edge alpha
        up4[12, 16] = (250, 10, 10, 255)
        up4[12, 17] = (250, 10, 10, 180)
        up4[0, 0] = (200, 200, 200, 90)  # sub-threshold alpha -> snaps to 0

        snapped = snap_reference_grid_mode(up4)
        self.assertEqual(snapped.shape, (16, 16, 4))
        self.assertTrue(set(np.unique(snapped[..., 3]).tolist()).issubset({0, 255}))
        self.assertTrue(np.array_equal(snapped, base))

    def test_02_look_round_5_metrics_and_flat_cutout_detection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            # 1) Binary .vsvox (grizzly_v2.vsvox): valid eff_AO must NOT false-flag baked_shadow_audit
            res_v = render_look_round_strip(ASSETS_DIR / "grizzly_v2.vsvox", Path(td) / "grizzly")
            self.assertTrue(Path(res_v["strip_path"]).is_file())
            self.assertTrue(Path(res_v["audit_path"]).is_file())
            aud = res_v["audit"]
            self.assertEqual(aud["passes"], ["Albedo", "Normal", "Depth", "Emissive", "AO-Light", "Final"])
            self.assertIn("baked_shadow_audit", aud)
            self.assertFalse(aud["baked_shadow_audit"]["warning_flagged"])
            self.assertIn("orphan_speckle_ratio", aud)
            self.assertIn("oklab_l_span", aud)
            self.assertIn("flat_cutout_mass_ratio", aud)
            self.assertIn("flat_cutout_max_region_ratio", aud)
            ang = aud["angle_audit"]
            self.assertEqual(ang["low_angle_deg"], 28.0)
            self.assertEqual(ang["gameplay_angle_deg"], 42.8)
            self.assertGreaterEqual(ang["recommended_sub_draws"], 1)
            self.assertGreater(ang["silhouette_fill_ratio_42deg"], 0.1)

            # Verify 1x top + 4x bottom layout dimensions
            with Image.open(res_v["strip_path"]) as im:
                w1, h1 = aud["size_1x"]
                self.assertGreater(im.width, w1 * 6)
                self.assertGreaterEqual(im.height, h1 * 5)

            # 2) Flat boxy vscsg/2 cutout triggers flat_cutout_mass_ratio > 0.025
            box_spec = {
                "schema": "vscsg/2",
                "asset_id": "flat_slab",
                "parts": [
                    {
                        "id": "slab",
                        "parent_id": None,
                        "ops": [
                            {"type": "box", "min": [-12, -12, 0], "max": [12, 12, 16], "color": "#64748b", "material_id": 0}
                        ],
                    }
                ],
            }
            res_box = render_look_round_strip(box_spec, Path(td) / "flat_box")
            self.assertTrue(res_box["audit"]["flat_cutout_warning"])
            self.assertGreater(res_box["audit"]["flat_cutout_max_region_ratio"], 0.025)

    def test_03_single_html_export_and_node_check(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_html = Path(td) / "trooper_viewer.html"
            info = export_vsvox_single_html(ASSETS_DIR / "trooper.vsvox", out_html)
            self.assertTrue(out_html.is_file())
            self.assertEqual(info["asset_id"], "trooper")
            html_txt = out_html.read_text(encoding="utf-8")
            m = re.search(r"<script>([\s\S]*?)</script>", html_txt)
            self.assertIsNotNone(m)
            script_body = m.group(1)
            for sym in REQUIRED_RUNTIME_SYMBOLS:
                self.assertIn(sym, script_body, f"Missing symbol {sym}")
            self.assertIn("window.VoxelViewer", script_body)
            self.assertIn("vrY = (z_light * cosE - syUp) / sinE", script_body)

            js_chk = Path(td) / "bundle_check.js"
            js_chk.write_text(script_body, encoding="utf-8")
            proc = subprocess.run(["node", "--check", str(js_chk)], capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_04_cli_doc_route_and_look_round(self) -> None:
        for topic in ("--list", "csg", "aseprite", "map", "roster", "vfx", "spritesheet", "skill", "stacking"):
            p = subprocess.run([sys.executable, str(REPO_ROOT / "cli.py"), "doc-route", topic], capture_output=True, text=True)
            self.assertEqual(p.returncode, 0, f"doc-route {topic} failed: {p.stderr}")
            self.assertGreater(len(p.stdout.strip()), 20)

        p_bad = subprocess.run([sys.executable, str(REPO_ROOT / "cli.py"), "doc-route", "unknown_topic"], capture_output=True, text=True)
        self.assertNotEqual(p_bad.returncode, 0)

        with tempfile.TemporaryDirectory() as td:
            p_lr = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "look-round", str(ASSETS_DIR / "grizzly_v2.vsvox"), "--out", td],
                capture_output=True, text=True,
            )
            self.assertEqual(p_lr.returncode, 0, p_lr.stderr)
            self.assertTrue((Path(td) / "look_round_strip.png").is_file())
            self.assertTrue((Path(td) / "look_round_audit.json").is_file())

    async def test_05_asgi_legacy_security_and_modules(self) -> None:
        # Legacy /api/presets non-regression
        st, presets = await _asgi_json(server.app, "GET", "/api/presets")
        self.assertEqual(st, 200)
        self.assertIn("armor", presets.get("presets", presets))

        # Path Traversal rejection
        from fastapi import HTTPException
        with self.assertRaises(HTTPException) as ctx400:
            safe_resolve_path("../../etc/passwd")
        self.assertEqual(ctx400.exception.status_code, 400)
        with self.assertRaises(HTTPException) as ctx403:
            safe_resolve_path("/etc/passwd")
        self.assertEqual(ctx403.exception.status_code, 403)

        st_trav, _ = await _asgi_json(server.app, "POST", "/api/v2/validate-asset", {"vsvox_path": "../../etc/passwd"})
        self.assertEqual(st_trav, 400)
        st_abs, _ = await _asgi_json(server.app, "POST", "/api/v2/validate-asset", {"vsvox_path": "/etc/passwd"})
        self.assertEqual(st_abs, 403)

        # /modules/*.js serving (when frontend/modules/*.js exists)
        mod_dir = REPO_ROOT / "frontend" / "modules"
        js_files = sorted(mod_dir.glob("*.js")) if mod_dir.is_dir() else []
        if js_files:
            st_mod, hdrs_mod, body_mod = await _asgi_call(server.app, "GET", f"/modules/{js_files[0].name}")
            self.assertEqual(st_mod, 200)
            self.assertIn("javascript", hdrs_mod.get("content-type", ""))
            self.assertGreater(len(body_mod), 10)

        st_mod_trav, _, _ = await _asgi_call(server.app, "GET", "/modules/../../server.py")
        self.assertIn(st_mod_trav, (400, 403, 404))

    async def test_06_asgi_v2_csg_ref_validate_routes(self) -> None:
        # 1) POST /api/v2/csg/build with body_plan + surface_patterns
        st, csg_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/csg/build",
            {
                "body_plan": "tracked_hull",
                "overrides": {"asset_id": "v2_tank_test", "palette": "steel_command"},
                "surface_patterns": True,
            },
        )
        self.assertEqual(st, 200, csg_res)
        self.assertTrue(csg_res["ok"])
        self.assertTrue(Path(csg_res["vsvox_path"]).is_file())
        self.assertTrue(csg_res["preview_png_b64"].startswith("data:image/png;base64,"))

        # 2) POST /api/v2/csg/build with raw vscsg/2 spec
        raw_spec = build_csg_from_body_plan("turret_bunker")
        st_raw, raw_res = await _asgi_json(server.app, "POST", "/api/v2/csg/build", {"spec": raw_spec})
        self.assertEqual(st_raw, 200, raw_res)
        self.assertTrue(raw_res["ok"])

        # 3) POST /api/v2/ref/look-round
        st_lr, lr_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/ref/look-round",
            {"vsvox_path": str(ASSETS_DIR / "grizzly_v2.vsvox")},
        )
        self.assertEqual(st_lr, 200, lr_res)
        self.assertTrue(lr_res["strip_png_b64"].startswith("data:image/png;base64,"))
        self.assertIn("angle_audit", lr_res["audit"])

        # 4) POST /api/v2/validate-asset
        st_va, va_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/validate-asset",
            {"vsvox_path": str(ASSETS_DIR / "trooper.vsvox"), "role": "infantry"},
        )
        self.assertEqual(st_va, 200, va_res)
        self.assertTrue(va_res["ok"])

        # 5) POST /api/v2/ref/refine (multipart with Mode Grid-Snap PNG + vsvox_path)
        arr = np.zeros((16, 16, 4), dtype=np.uint8)
        arr[2:14, 3:13] = (110, 130, 150, 255)
        up2 = np.repeat(np.repeat(arr, 2, axis=0), 2, axis=1)
        buf = io.BytesIO()
        Image.fromarray(up2, mode="RGBA").save(buf, format="PNG")
        body, hdrs = _build_multipart(
            fields={
                "mode_grid_snap": "true",
                "model_path": str(ASSETS_DIR / "trooper.vsvox"),
                "max_carve": "0",
            },
            files={"ref_file": ("ref.png", buf.getvalue(), "image/png")},
        )
        st_ref, _, raw_ref = await _asgi_call(server.app, "POST", "/api/v2/ref/refine", body=body, headers=hdrs)
        self.assertEqual(st_ref, 200, raw_ref.decode("utf-8", errors="ignore"))
        ref_res = json.loads(raw_ref.decode("utf-8"))
        self.assertTrue(ref_res["ok"])
        self.assertTrue(ref_res["snapped_png_b64"].startswith("data:image/png;base64,"))
        self.assertTrue(ref_res["critic_sheet_b64"].startswith("data:image/png;base64,"))

    async def test_07_asgi_v2_maps_roster_and_exports(self) -> None:
        # 1) Maps generate + validate
        st_mg, mg_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/maps/generate",
            {"biome": "temperate", "players": 2, "seed": 42, "grid_w": 65, "grid_d": 65, "splat_size": 64},
        )
        self.assertEqual(st_mg, 200, mg_res)
        self.assertTrue(mg_res["ok"])
        self.assertTrue(mg_res["preview_png_b64"].startswith("data:image/png;base64,"))

        st_mv, mv_res = await _asgi_json(server.app, "POST", "/api/v2/maps/validate", {"map": mg_res["map"]})
        self.assertEqual(st_mv, 200, mv_res)
        self.assertTrue(mv_res["ok"])

        st_arid, arid_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/maps/generate",
            {"biome": "arid", "players": 2, "seed": 7, "grid_w": 65, "grid_d": 65, "splat_size": 64},
        )
        self.assertEqual(st_arid, 200, arid_res)
        self.assertTrue(arid_res["ok"])

        # 2) Roster build (Dual-Atlas SB metrics)
        roster_manifest = {
            "schema": "vsroster/1",
            "factions": [
                {"id": "atc", "team_color": "#2ec4d6"},
                {"id": "vid", "team_color": "#e04838"},
            ],
            "units": [
                {
                    "asset_id": "trooper",
                    "faction": "atc",
                    "role": "infantry",
                    "source_type": "vsvox",
                    "source": str(ASSETS_DIR / "trooper.vsvox"),
                    "require_team_mask": False,
                },
                {
                    "asset_id": "grizzly_v2",
                    "faction": "vid",
                    "role": "vehicle",
                    "source_type": "vsvox",
                    "source": str(ASSETS_DIR / "grizzly_v2.vsvox"),
                    "require_team_mask": False,
                },
            ],
        }
        st_rb, rb_res = await _asgi_json(server.app, "POST", "/api/v2/roster/build", {"manifest": roster_manifest})
        self.assertEqual(st_rb, 200, rb_res)
        self.assertTrue(rb_res["ok"])
        self.assertEqual(rb_res["atlas_budget"]["impostor_cap_sb"], 64)
        self.assertEqual(rb_res["atlas_budget"]["shadow_cap_sb"], 16)

        # 3) All 4 export endpoints via ASGI (spritesheet, path-a, aseprite, single-html)
        trooper_bytes = (ASSETS_DIR / "trooper.vsvox").read_bytes()

        st_ss, ss_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/spritesheet",
            {"vsvox_path": str(ASSETS_DIR / "trooper.vsvox"), "dirs": 4, "maps": ["normal", "emissive", "depth"]},
        )
        self.assertEqual(st_ss, 200, ss_res)
        self.assertTrue(ss_res["ok"])
        self.assertIn("walk", ss_res["loop_seam_audit"])

        st_pa, pa_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/path-a",
            {"vsvox_path": str(ASSETS_DIR / "mech_walker.vsvox")},
        )
        self.assertEqual(st_pa, 200, pa_res)
        self.assertGreaterEqual(pa_res["parts_count"], 2)

        body_ase, hdrs_ase = _build_multipart(
            files={"vsvox_file": ("trooper.vsvox", trooper_bytes, "application/octet-stream")},
        )
        st_ase, _, raw_ase = await _asgi_call(server.app, "POST", "/api/v2/export/aseprite", body=body_ase, headers=hdrs_ase)
        self.assertEqual(st_ase, 200, raw_ase.decode("utf-8", errors="ignore"))
        ase_res = json.loads(raw_ase.decode("utf-8"))
        self.assertTrue(ase_res["ok"])
        self.assertTrue(Path(ase_res["file"]).is_file())

        st_ht, ht_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/single-html",
            {"vsvox_path": str(ASSETS_DIR / "trooper.vsvox"), "title": "Trooper Check"},
        )
        self.assertEqual(st_ht, 200, ht_res)
        self.assertTrue(ht_res["ok"])
        m_js = re.search(r"<script>([\s\S]*?)</script>", ht_res["html"])
        self.assertIsNotNone(m_js)
        self.assertIn("window.VoxelViewer", m_js.group(1))
        for sym in REQUIRED_RUNTIME_SYMBOLS:
            self.assertIn(sym, m_js.group(1))


if __name__ == "__main__":
    unittest.main()
