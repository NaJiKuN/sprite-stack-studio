"""Batch T3 (`v1.5.8-s3`) Web Terrain 2D API, Security & v282 Cache Contract Tests.

Covers:
1. `POST /api/v2/export/tileset` (`wang16`, `blob47`, `48.59°` / `angles=4`, `maps=[]`).
2. `POST /api/v2/maps/export-2d` (repo `map_path` and inline `vsmap/1` `map` dict).
3. Security & input validation negative controls (path traversal, invalid biome/mode/ranges).
4. Frontend `voxelstack-shell-v282` cache consistency, live ASGI HTTP 200 on every shell asset,
   UI wiring tokens, and `node --check` across `frontend/*.js`, `frontend/modules/*.js`, `runtime/*.js`.

Uses pure Python stdlib + `unittest` + raw ASGI scope (zero `httpx`, zero `pytest`).
"""

from __future__ import annotations

import asyncio
import base64
import io
import json
import pathlib
import re
import shutil
import subprocess
import sys
import unittest
import zipfile
from typing import Any

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.map_builder import load_rts_map

EXPORTS_DIR = REPO_ROOT / "exports"
FRONTEND_DIR = REPO_ROOT / "frontend"
RUNTIME_DIR = REPO_ROOT / "runtime"
SW_JS = FRONTEND_DIR / "sw.js"
SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
PNG_SIG = b"\x89PNG\r\n\x1a\n"
DATA_URL_PREFIX = "data:image/png;base64,"
SHELL_URLS_RE = re.compile(r"const\s+(?:SHELL_URLS|PRECACHE_ASSETS)\s*=\s*(\[[\s\S]*?\]);")


async def _asgi_call(
    app: Any,
    method: str,
    url: str,
    body: bytes = b"",
    headers: list[tuple[bytes, bytes]] | None = None,
) -> tuple[int, dict[str, str], bytes]:
    if "?" in url:
        path, qs = url.split("?", 1)
    else:
        path, qs = url, ""
    raw_headers = [(k.lower(), v) for (k, v) in (headers or [])]
    if not any(k == b"host" for k, _ in raw_headers):
        raw_headers.append((b"host", b"127.0.0.1:8765"))
    scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.3"},
        "http_version": "1.1",
        "method": method.upper(),
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": qs.encode("ascii"),
        "root_path": "",
        "headers": raw_headers,
        "client": ("127.0.0.1", 51580),
        "server": ("127.0.0.1", 8765),
    }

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
    chunks: list[bytes] = []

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
            chunks.append(message.get("body", b""))
            if not message.get("more_body", False):
                response_done.set()

    await app(scope, receive, send)
    response_done.set()
    return status_code, resp_headers, b"".join(chunks)


async def _asgi_json(
    app: Any,
    method: str,
    path: str,
    payload: dict[str, Any] | None = None,
) -> tuple[int, dict[str, Any]]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else b""
    hdrs = [(b"content-type", b"application/json")] if payload is not None else []
    status, _rh, raw = await _asgi_call(app, method, path, body=body, headers=hdrs)
    return status, json.loads(raw.decode("utf-8"))


def _decode_png_b64(val: str) -> bytes:
    if val.startswith(DATA_URL_PREFIX):
        raw_b64 = val[len(DATA_URL_PREFIX) :]
    else:
        raw_b64 = val
    return base64.b64decode(raw_b64, validate=True)


class TestV158WebTerrain2DApi(unittest.IsolatedAsyncioTestCase):
    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        cls._pre_exports = {p.name for p in EXPORTS_DIR.iterdir()} if EXPORTS_DIR.is_dir() else set()

    @classmethod
    def tearDownClass(cls) -> None:
        if EXPORTS_DIR.is_dir():
            for p in EXPORTS_DIR.iterdir():
                if p.name not in cls._pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    def _cleanup_new_exports(self) -> None:
        if EXPORTS_DIR.is_dir():
            for p in EXPORTS_DIR.iterdir():
                if p.name not in self._pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    def tearDown(self) -> None:
        self._cleanup_new_exports()

    def _assert_png_b64(self, value: Any, label: str) -> None:
        self.assertIsInstance(value, str, f"{label} must be a base64 string")
        self.assertTrue(value.startswith(DATA_URL_PREFIX), f"{label} must be a PNG data URL")
        raw = _decode_png_b64(value)
        self.assertTrue(raw.startswith(PNG_SIG), f"{label} decoded bytes missing PNG signature")

    async def test_01_export_tileset_wang16_blob47_angles4_and_zip(self) -> None:
        cases = [
            {
                "name": "t3_wang16_test",
                "biome": "temperate",
                "mode": "wang16",
                "tile_vox": 16,
                "floors": 2,
                "elev_deg": 42.8,
                "angles": 1,
                "maps": ["normal", "depth", "ao"],
                "seed": 42,
            },
            {
                "name": "t3_blob47_4859_test",
                "biome": "desert",
                "mode": "blob47",
                "tile_vox": 16,
                "floors": 2,
                "elev_deg": 48.59,
                "angles": 4,
                "maps": ["normal", "depth", "ao"],
                "seed": 7,
                "godot_res_dir": "res://assets/terrain/desert_blob47",
            },
        ]

        for payload in cases:
            with self.subTest(mode=payload["mode"], angles=payload["angles"]):
                st, res = await _asgi_json(server.app, "POST", "/api/v2/export/tileset", payload)
                self.assertEqual(st, 200, res)
                self.assertTrue(res.get("ok"))
                self.assertTrue(str(res.get("zip_filename", "")).endswith(".zip"))
                self.assertTrue(str(res.get("zip_url", "")).startswith("/api/download-export/"))

                for field in ("diffuse_b64", "normal_b64", "depth_b64", "ao_b64", "preview_b64"):
                    self._assert_png_b64(res.get(field), field)

                meta = res.get("metadata")
                self.assertIsInstance(meta, dict)
                self.assertEqual(meta.get("biome"), payload["biome"])
                self.assertEqual(meta.get("mode"), payload["mode"])
                self.assertEqual(meta.get("angles"), payload["angles"])
                self.assertGreater(int(meta.get("tile_count", 0)), 0)
                self.assertIn("tile_size_px", meta)
                self.assertIn("atlas_cell_size_px", meta)
                self.assertIn("texture_origin_y", meta)
                self.assertTrue(meta.get("delta_h_even"))

                zst, zhdrs, zbytes = await _asgi_call(server.app, "GET", res["zip_url"])
                self.assertEqual(zst, 200)
                self.assertGreater(len(zbytes), 0)
                self.assertIn("zip", zhdrs.get("content-type", "").lower())

                with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
                    names = zf.namelist()
                    self.assertTrue(any(n.endswith("_tileset.tres") for n in names), names)
                    self.assertTrue(any(n.endswith("_tileset.json") for n in names), names)
                    pngs = [n for n in names if n.endswith(".png")]
                    self.assertGreaterEqual(len(pngs), 4, names)
                    for png_name in pngs:
                        self.assertTrue(zf.read(png_name).startswith(PNG_SIG), png_name)

        # maps=[] omits companion maps cleanly (returned as None)
        st_min, res_min = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/export/tileset",
            {"biome": "arctic", "mode": "wang16", "tile_vox": 12, "floors": 1, "maps": []},
        )
        self.assertEqual(st_min, 200, res_min)
        self.assertTrue(res_min.get("ok"))
        self._assert_png_b64(res_min.get("diffuse_b64"), "diffuse_b64")
        self._assert_png_b64(res_min.get("preview_b64"), "preview_b64")
        self.assertIsNone(res_min.get("normal_b64"))
        self.assertIsNone(res_min.get("depth_b64"))
        self.assertIsNone(res_min.get("ao_b64"))

    async def test_02_maps_export_2d_path_and_inline_dict(self) -> None:
        inline_map = load_rts_map(REPO_ROOT / SAMPLE_MAP_REL)
        requests = [
            ("map_path", {"map_path": SAMPLE_MAP_REL, "mode": "wang16", "tile_vox": 16, "floors": 2, "elev_deg": 42.8}),
            ("inline_map", {"map": inline_map, "mode": "blob47", "tile_vox": 16, "floors": 2, "elev_deg": 48.59}),
        ]

        for label, payload in requests:
            with self.subTest(source=label):
                st, res = await _asgi_json(server.app, "POST", "/api/v2/maps/export-2d", payload)
                self.assertEqual(st, 200, res)
                self.assertTrue(res.get("ok"))
                self._assert_png_b64(res.get("preview_png_b64"), "preview_png_b64")

                layer_counts = res.get("layer_counts")
                self.assertIsInstance(layer_counts, dict)
                self.assertGreater(len(layer_counts), 0)
                self.assertGreater(sum(int(v) for v in layer_counts.values()), 0)

                meta = res.get("metadata")
                self.assertIsInstance(meta, dict)
                self.assertEqual(meta.get("used_cells"), layer_counts)

                zip_url = res.get("zip_url")
                self.assertIsInstance(zip_url, str)
                self.assertTrue(zip_url.startswith("/api/download-export/"))
                zst, zhdrs, zbytes = await _asgi_call(server.app, "GET", zip_url)
                self.assertEqual(zst, 200)
                self.assertIn("zip", zhdrs.get("content-type", "").lower())

                with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
                    names = zf.namelist()
                    self.assertTrue(any(n.endswith("_2d.tscn") for n in names), names)
                    self.assertTrue(any(n.endswith("_tileset.tres") for n in names), names)
                    self.assertIn("map_2d_manifest.json", names)
                    manifest = json.loads(zf.read("map_2d_manifest.json").decode("utf-8"))
                    self.assertEqual(manifest.get("used_cells"), layer_counts)

    async def test_03_security_and_validation_negative_controls(self) -> None:
        tileset_bad: list[tuple[str, dict[str, Any]]] = [
            ("bad_biome", {"biome": "lava_moon"}),
            ("bad_mode", {"mode": "hex99"}),
            ("tile_vox_low", {"tile_vox": 4}),
            ("tile_vox_high", {"tile_vox": 64}),
            ("floors_low", {"floors": 0}),
            ("floors_high", {"floors": 5}),
            ("angles_invalid", {"angles": 3}),
            ("elev_low", {"elev_deg": 5.0}),
            ("elev_high", {"elev_deg": 95.0}),
            ("bad_maps", {"maps": ["specular"]}),
            ("res_dir_traversal", {"godot_res_dir": "../etc/passwd"}),
            ("res_dir_res_traversal", {"godot_res_dir": "res://../../etc/passwd"}),
            ("name_traversal", {"name": "../evil"}),
        ]
        for label, payload in tileset_bad:
            with self.subTest(endpoint="tileset", case=label):
                st, _res = await _asgi_json(server.app, "POST", "/api/v2/export/tileset", payload)
                self.assertIn(st, (400, 422), f"{label} expected 400/422, got {st}")

        maps_bad: list[tuple[str, dict[str, Any], tuple[int, ...]]] = [
            ("missing_map_and_path", {}, (400, 422)),
            ("map_path_traversal", {"map_path": "../etc/passwd"}, (400, 422)),
            ("map_path_outside_repo", {"map_path": "/etc/passwd"}, (400, 403, 422)),
            ("res_dir_traversal", {"map_path": SAMPLE_MAP_REL, "godot_res_dir": "../etc/passwd"}, (400, 422)),
            ("bad_mode", {"map_path": SAMPLE_MAP_REL, "mode": "hex99"}, (400, 422)),
            ("tile_vox_low", {"map_path": SAMPLE_MAP_REL, "tile_vox": 4}, (400, 422)),
            ("tile_vox_high", {"map_path": SAMPLE_MAP_REL, "tile_vox": 64}, (400, 422)),
            ("floors_low", {"map_path": SAMPLE_MAP_REL, "floors": 0}, (400, 422)),
            ("floors_high", {"map_path": SAMPLE_MAP_REL, "floors": 5}, (400, 422)),
        ]
        for label, payload, expected in maps_bad:
            with self.subTest(endpoint="maps_export_2d", case=label):
                st, _res = await _asgi_json(server.app, "POST", "/api/v2/maps/export-2d", payload)
                self.assertIn(st, expected, f"{label} expected {expected}, got {st}")

    async def test_04_frontend_v282_cache_wiring_and_node_check(self) -> None:
        self.assertTrue(SW_JS.is_file())
        sw_text = SW_JS.read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v286";', sw_text)

        stale_hits: list[str] = []
        for path in sorted(FRONTEND_DIR.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {".js", ".mjs", ".html", ".css", ".json", ".webmanifest"}:
                continue
            text = path.read_text(encoding="utf-8")
            if "v278" in text or "?v=278" in text:
                stale_hits.append(str(path.relative_to(REPO_ROOT)))
        self.assertEqual(stale_hits, [], f"Found stale v278 references in frontend/: {stale_hits}")

        m = SHELL_URLS_RE.search(sw_text)
        self.assertIsNotNone(m, "Could not parse SHELL_URLS/PRECACHE_ASSETS from frontend/sw.js")
        shell_urls = json.loads(m.group(1))
        self.assertIsInstance(shell_urls, list)
        self.assertGreater(len(shell_urls), 0)

        for url in shell_urls:
            st, _hdrs, body = await _asgi_call(server.app, "GET", url)
            self.assertEqual(st, 200, f"SW asset failed HTTP 200: {url} (got {st})")
            self.assertGreater(len(body), 0, f"SW asset empty body: {url}")

        api_js = (FRONTEND_DIR / "modules" / "api_client.js").read_text(encoding="utf-8")
        exp_js = (FRONTEND_DIR / "modules" / "tab_universal_export.js").read_text(encoding="utf-8")
        map_js = (FRONTEND_DIR / "modules" / "tab_map_roster.js").read_text(encoding="utf-8")
        self.assertIn("exportTileset", api_js)
        self.assertIn("mapsExport2d", api_js)
        self.assertIn("2D Voxel Tileset", exp_js)
        self.assertIn("exportTileset", exp_js)
        self.assertIn("Export 2D TileMapLayer", map_js)
        self.assertIn("mapsExport2d", map_js)

        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required for JS syntax verification")
        js_files = (
            sorted(FRONTEND_DIR.glob("*.js"))
            + sorted((FRONTEND_DIR / "modules").glob("*.js"))
            + sorted(RUNTIME_DIR.glob("*.js"))
        )
        self.assertGreater(len(js_files), 0)
        for js_path in js_files:
            proc = subprocess.run([str(node_bin), "--check", str(js_path)], capture_output=True, text=True, timeout=20)
            self.assertEqual(proc.returncode, 0, f"node --check failed for {js_path}: {proc.stderr}")


if __name__ == "__main__":
    unittest.main()
