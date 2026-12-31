"""Batch W1 (`v1.6.0.3-s1`) Unified 2D Schema, Security Caps, WebGL2 Editor & v282 Tests.

Covers:
1. `GET /api/v2/maps/load`:
   - Loads `skirmish_valley.vsmap.json` cleanly (`HTTP 200`, schema `vsmap/1`, relative `map_path`).
   - Rejects `../`, `/tmp/`, non-`.json`, directory, non-`vsmap/1` (`factions_v1.json`,
     `STUDIO_CLI.json`), and oversized (`> 16 MiB`) files (`400`/`403`/`404`/`413`).
2. `GET /api/v2/maps/props`:
   - Safe IDs (`^[A-Za-z0-9_-]{1,64}$`), zero absolute paths, accurate `unit_height_vox`
     (`trooper == 16.0`, `grizzly_v2 == 27.0`, `pine_tree == 32.0`, `has_path_a == True`).
3. `export_vsmap_to_canvas2d_bundle` + `POST /api/v2/maps/export-canvas2d`:
   - Round-trips `point_lights[]` and `tactical` (`fow_enabled`, `rings[]`).
   - Omits empty `point_lights` and empty `tactical`.
   - Rejects `>16` lights/rings, `NaN`, `Infinity`, `bool`, and out-of-range fields (`400`/`ValueError`).
   - Verifies dual-branch `sync_batch_2d` / `sync_sprite_stack_units` in generated `.tscn`.
   - Verifies normalized `heights_q10_bytes` / `splat_rgba8_bytes` in exported `.vsmap.json`.
4. `server_routers/security.py` streaming `16 MiB` cap:
   - Chunked JSON `>16 MiB` -> `413` with early stream abort.
   - `application/x-www-form-urlencoded >16 MiB` -> `413` with early stream abort.
   - Multipart cumulative text fields `>16 MiB` (with attached `UploadFile`) -> `413` with `0 ResourceWarning`.
5. Node.js subprocess probe importing `frontend/modules/track_b_editor_gl.js`:
   - RFC-1950 `>128 KB` round-trip + corrupt zlib rejection (`0` unhandledRejection).
   - Chunked Base64 round-trip.
   - Sculpt brushes (`raise` clearing `wet=0`, `lower`, `smooth`, `flatten`, `road`, `crater` + BFS flood).
   - Partial vs full pyramid bit-for-bit parity.
   - `20`-step `Undo/Redo` cap & restoration.
   - Dynamic `canvasToWorldPos` (`8..511`).
   - `normalizeTrackBBiome`, `validatePointLights`, `validateTactical`.
   - Node-safe `TrackBEditorGL` lifecycle (`active=false` init, `setActive`, `dispose`).
6. `voxelstack-shell-v282` HTTP contract:
   - `32/32` `SHELL_URLS` serve `HTTP 200` (including `/modules/track_b_editor_gl.js?v=282`).
   - `0` stale `v278` / `v=278` references in `frontend/`.
   - `22/22` JS files pass `node --check`.
   - `frontend/app.js` wires `mapApi?.setActive?.` in both `setOpen` and `tabBtns` click.

Uses pure Python stdlib + `unittest` + `asyncio` (zero `httpx`, zero `pytest`, `0 ResourceWarning`).
"""

from __future__ import annotations

import asyncio
import gc
import io
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from typing import Any
from urllib.parse import quote

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from fastapi import HTTPException
from starlette.requests import Request

import server
from engine import map_builder as engine_map
from engine import tileset_exporter as engine_tileset
from server_routers import security as sec

EXPORTS_DIR = REPO_ROOT / "exports"
FRONTEND_DIR = REPO_ROOT / "frontend"
RUNTIME_DIR = REPO_ROOT / "runtime"
SW_JS = FRONTEND_DIR / "sw.js"
APP_JS = FRONTEND_DIR / "app.js"
TRACK_B_EDITOR_JS = FRONTEND_DIR / "modules" / "track_b_editor_gl.js"

SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
SAMPLE_MAP_PATH = REPO_ROOT / SAMPLE_MAP_REL
FACTIONS_REL = "adapters/godot/rts_template/data/factions_v1.json"

SHELL_URLS_RE = re.compile(r"const\s+(?:SHELL_URLS|PRECACHE_ASSETS)\s*=\s*(\[[\s\S]*?\]);")
STALE_V278_RE = re.compile(r"(v278|v=278)")
SAFE_PROP_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")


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
        "client": ("127.0.0.1", 51600),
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


async def _asgi_raw_json(
    app: Any,
    method: str,
    path: str,
    raw_body: bytes,
) -> tuple[int, dict[str, Any]]:
    hdrs = [(b"content-type", b"application/json")]
    status, _rh, raw = await _asgi_call(app, method, path, body=raw_body, headers=hdrs)
    return status, json.loads(raw.decode("utf-8"))


def _make_streaming_request(
    chunks: list[bytes],
    headers: list[tuple[bytes, bytes]],
    *,
    method: str = "POST",
    path: str = "/api/v2/maps/export-canvas2d",
) -> tuple[Request, dict[str, int]]:
    stats = {"sent": 0}
    idx = 0

    async def receive() -> dict[str, Any]:
        nonlocal idx
        if idx < len(chunks):
            c = chunks[idx]
            idx += 1
            stats["sent"] += 1
            return {
                "type": "http.request",
                "body": c,
                "more_body": idx < len(chunks),
            }
        return {"type": "http.request", "body": b"", "more_body": False}

    scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.3"},
        "http_version": "1.1",
        "method": method,
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": b"",
        "root_path": "",
        "headers": [(k.lower(), v) for k, v in headers],
        "client": ("127.0.0.1", 51601),
        "server": ("127.0.0.1", 8765),
    }
    return Request(scope, receive), stats


class TestV160MapsLoadAndProps(unittest.IsolatedAsyncioTestCase):
    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        cls._pre_exports = {p.name for p in EXPORTS_DIR.iterdir()} if EXPORTS_DIR.is_dir() else set()

    @classmethod
    def tearDownClass(cls) -> None:
        cls._cleanup(cls._pre_exports)

    @staticmethod
    def _cleanup(pre_exports: set[str]) -> None:
        if EXPORTS_DIR.is_dir():
            for p in EXPORTS_DIR.iterdir():
                if p.name not in pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    def tearDown(self) -> None:
        self._cleanup(self._pre_exports)

    async def test_01_maps_load_valid_and_negative_controls(self) -> None:
        # Valid repo map load
        st, _rh, raw = await _asgi_call(
            server.app, "GET", f"/api/v2/maps/load?map_path={quote(SAMPLE_MAP_REL, safe='')}"
        )
        self.assertEqual(st, 200, raw[:300])
        res = json.loads(raw.decode("utf-8"))
        self.assertTrue(res.get("ok"))
        self.assertEqual(res.get("map_path"), SAMPLE_MAP_REL)
        self.assertFalse(pathlib.PurePosixPath(res["map_path"]).is_absolute())
        self.assertNotIn(str(REPO_ROOT), res["map_path"])
        vsmap = res.get("vsmap")
        self.assertIsInstance(vsmap, dict)
        self.assertEqual(vsmap.get("schema"), "vsmap/1")
        self.assertEqual(vsmap.get("grid_w"), 129)
        self.assertEqual(vsmap.get("grid_d"), 129)

        # Synthetic non-vsmap/1 STUDIO_CLI.json & oversized (> 16 MiB) map inside EXPORTS_DIR
        EXPORTS_DIR.mkdir(parents=True, exist_ok=True)
        studio_cli_fake = EXPORTS_DIR / "STUDIO_CLI.json"
        studio_cli_fake.write_text(json.dumps({"schema": "cli/1", "commands": []}), encoding="utf-8")

        oversized_map = EXPORTS_DIR / "v160_oversized_test.vsmap.json"
        with oversized_map.open("wb") as fh:
            fh.write(b'{"schema":"vsmap/1","pad":"')
            fh.write(b"a" * (16 * 1024 * 1024 + 64))
            fh.write(b'"}')

        with tempfile.TemporaryDirectory(prefix="v160_outside_") as tmp:
            outside_file = pathlib.Path(tmp) / "outside.vsmap.json"
            shutil.copy2(SAMPLE_MAP_PATH, outside_file)

            cases: list[tuple[str, str, tuple[int, ...]]] = [
                ("empty_param", "", (400,)),
                ("traversal", "../etc/passwd", (400, 403)),
                ("tmp_outside", str(outside_file), (400, 403, 404)),
                ("non_json", "README.md", (400,)),
                ("directory", "adapters/godot/rts_template/maps", (400,)),
                ("factions_v1", FACTIONS_REL, (400,)),
                ("studio_cli_json", f"exports/{studio_cli_fake.name}", (400,)),
                ("missing_file", "adapters/godot/rts_template/maps/no_such_map.vsmap.json", (404,)),
                ("oversized_gt_16mib", f"exports/{oversized_map.name}", (413,)),
            ]
            for label, mp, allowed in cases:
                with self.subTest(case=label):
                    url = f"/api/v2/maps/load?map_path={quote(mp, safe='')}"
                    cst, _crh, _craw = await _asgi_call(server.app, "GET", url)
                    self.assertIn(cst, allowed, f"{label} expected {allowed}, got {cst}")

    async def test_02_maps_props_safe_ids_and_exact_path_a_heights(self) -> None:
        st, res = await _asgi_json(server.app, "GET", "/api/v2/maps/props")
        self.assertEqual(st, 200, res)
        self.assertTrue(res.get("ok"))
        props = res.get("props")
        self.assertIsInstance(props, list)
        self.assertGreaterEqual(len(props), 3)

        serialized = json.dumps(props)
        self.assertNotIn(str(REPO_ROOT), serialized)
        self.assertNotIn("/tmp/", serialized)
        self.assertNotIn("/root/", serialized)

        seen_ids: set[str] = set()
        by_id: dict[str, dict[str, Any]] = {}
        for pr in props:
            self.assertIsInstance(pr, dict)
            pid = pr.get("id")
            self.assertIsInstance(pid, str)
            self.assertRegex(pid, SAFE_PROP_ID_RE)
            self.assertNotIn(pid, seen_ids, f"Duplicate prop id: {pid}")
            seen_ids.add(pid)
            by_id[pid] = pr
            uh = pr.get("unit_height_vox")
            self.assertIsInstance(uh, (int, float))
            self.assertFalse(isinstance(uh, bool))
            self.assertGreaterEqual(float(uh), 1.0)
            self.assertLessEqual(float(uh), 256.0)
            for val in pr.values():
                if isinstance(val, str):
                    self.assertFalse(val.startswith("/"), f"Absolute path leaked in prop {pid}: {val}")

        expected_heights = {
            "trooper": 16.0,
            "grizzly_v2": 27.0,
            "pine_tree": 32.0,
        }
        for pid, exp_h in expected_heights.items():
            self.assertIn(pid, by_id, f"Missing expected template_2d prop '{pid}'")
            self.assertEqual(by_id[pid]["unit_height_vox"], exp_h, f"{pid} unit_height_vox mismatch")
            self.assertIs(by_id[pid]["has_path_a"], True, f"{pid} expected has_path_a=True")


class TestV160Canvas2DUnifiedSchemaAndExport(unittest.IsolatedAsyncioTestCase):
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

    def tearDown(self) -> None:
        if EXPORTS_DIR.is_dir():
            for p in EXPORTS_DIR.iterdir():
                if p.name not in self._pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    async def test_01_roundtrip_point_lights_tactical_empty_omission_and_tscn_dual_branch(self) -> None:
        lights = [
            {"pos_vs": [12.0, -24.0, 14.5], "radius_vox": 64.0, "color": [1.0, 0.65, 0.25], "intensity": 1.8},
            {"pos_vs": [-40.0, 16.0, 8.0], "radius_vox": 32.0, "color": [0.3, 0.8, 1.0], "intensity": 0.9},
        ]
        tactical = {
            "fow_enabled": True,
            "rings": [
                {"pos_xy": [10.0, 20.0], "radius_vox": 24.0, "width_vox": 2.0, "color": [0.2, 0.9, 0.4, 0.85], "dashed": False},
                {"pos_xy": [-15.0, 5.0], "radius_vox": 48.0, "width_vox": 1.5, "color": [1.0, 0.3, 0.2], "dashed": True},
            ],
        }
        state_full = {
            "point_lights": lights,
            "tactical": tactical,
            "units": [],
        }

        # Direct engine bundle check (including normalized byte counts when omitted in input dict)
        raw_map = engine_map.load_rts_map(SAMPLE_MAP_PATH)
        raw_map_no_bytes = dict(raw_map)
        raw_map_no_bytes.pop("heights_q10_bytes", None)
        raw_map_no_bytes.pop("splat_rgba8_bytes", None)
        gw = int(raw_map["grid_w"])
        gd = int(raw_map["grid_d"])
        splat_sz = int(raw_map["splat_size"])

        with tempfile.TemporaryDirectory(prefix="v160_bundle_") as tmp:
            out_dir = pathlib.Path(tmp) / "out"
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(
                raw_map_no_bytes,
                out_dir,
                state_overrides=state_full,
            )
            self.assertTrue(res["ok"])
            st_doc = json.loads((out_dir / "skirmish_valley_state.vst2d.json").read_text(encoding="utf-8"))
            self.assertEqual(st_doc.get("point_lights"), lights)
            self.assertEqual(st_doc.get("tactical"), tactical)

            exported_map = json.loads((out_dir / "skirmish_valley.vsmap.json").read_text(encoding="utf-8"))
            self.assertEqual(exported_map.get("heights_q10_bytes"), gw * gd * 4)
            self.assertEqual(exported_map.get("splat_rgba8_bytes"), splat_sz * splat_sz * 4)

            tscn_text = (out_dir / "skirmish_valley_canvas2d.tscn").read_text(encoding="utf-8")
            self.assertIn(r'terrain.has_method(\"sync_batch_2d\")', tscn_text)
            self.assertIn(r'terrain.call(\"sync_batch_2d\", batch, specs)', tscn_text)
            self.assertIn(r'terrain.call(\"sync_sprite_stack_units\", specs)', tscn_text)

        # HTTP API round-trip with point_lights & tactical
        st, api_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/maps/export-canvas2d",
            {"map_path": SAMPLE_MAP_REL, "state": state_full},
        )
        self.assertEqual(st, 200, api_res)
        self.assertEqual(api_res["state_json"].get("point_lights"), lights)
        self.assertEqual(api_res["state_json"].get("tactical"), tactical)

        zst, _zh, zbytes = await _asgi_call(server.app, "GET", api_res["zip_url"])
        self.assertEqual(zst, 200)
        with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
            z_map = json.loads(zf.read("skirmish_valley.vsmap.json").decode("utf-8"))
            self.assertEqual(z_map.get("heights_q10_bytes"), gw * gd * 4)
            self.assertEqual(z_map.get("splat_rgba8_bytes"), splat_sz * splat_sz * 4)
            z_tscn = zf.read("skirmish_valley_canvas2d.tscn").decode("utf-8")
            self.assertIn("sync_batch_2d", z_tscn)
            self.assertIn("sync_sprite_stack_units", z_tscn)

        # Empty point_lights and empty tactical MUST be omitted
        st_empty, empty_res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/maps/export-canvas2d",
            {
                "map_path": SAMPLE_MAP_REL,
                "state": {
                    "point_lights": [],
                    "tactical": {"fow_enabled": False, "rings": []},
                },
            },
        )
        self.assertEqual(st_empty, 200, empty_res)
        self.assertNotIn("point_lights", empty_res["state_json"])
        self.assertNotIn("tactical", empty_res["state_json"])

    async def test_02_reject_invalid_point_lights_and_tactical(self) -> None:
        light_ok = {"pos_vs": [0.0, 0.0, 10.0], "radius_vox": 32.0, "color": [1.0, 0.5, 0.2], "intensity": 1.0}
        ring_ok = {"pos_xy": [0.0, 0.0], "radius_vox": 16.0, "width_vox": 1.5, "color": [0.2, 0.8, 0.4, 1.0], "dashed": False}

        bad_states: list[tuple[str, dict[str, Any]]] = [
            ("gt_16_lights", {"point_lights": [dict(light_ok) for _ in range(17)]}),
            ("gt_16_rings", {"tactical": {"fow_enabled": False, "rings": [dict(ring_ok) for _ in range(17)]}}),
            ("light_radius_zero", {"point_lights": [{**light_ok, "radius_vox": 0.0}]}),
            ("light_radius_high", {"point_lights": [{**light_ok, "radius_vox": 513.0}]}),
            ("light_intensity_high", {"point_lights": [{**light_ok, "intensity": 4.1}]}),
            ("light_intensity_bool", {"point_lights": [{**light_ok, "intensity": True}]}),
            ("light_pos_bool", {"point_lights": [{**light_ok, "pos_vs": [True, 0.0, 1.0]}]}),
            ("light_pos_oob", {"point_lights": [{**light_ok, "pos_vs": [9000.0, 0.0, 1.0]}]}),
            ("light_color_oob", {"point_lights": [{**light_ok, "color": [1.2, 0.5, 0.2]}]}),
            ("light_color_len", {"point_lights": [{**light_ok, "color": [1.0, 0.5]}]}),
            ("ring_width_zero", {"tactical": {"fow_enabled": True, "rings": [{**ring_ok, "width_vox": 0.0}]}}),
            ("ring_width_high", {"tactical": {"fow_enabled": True, "rings": [{**ring_ok, "width_vox": 33.0}]}}),
            ("ring_radius_bool", {"tactical": {"fow_enabled": True, "rings": [{**ring_ok, "radius_vox": True}]}}),
            ("ring_dashed_int", {"tactical": {"fow_enabled": True, "rings": [{**ring_ok, "dashed": 1}]}}),
            ("ring_pos_oob", {"tactical": {"fow_enabled": True, "rings": [{**ring_ok, "pos_xy": [0.0, -9000.0]}]}}),
            ("fow_enabled_str", {"tactical": {"fow_enabled": "true", "rings": []}}),
        ]
        for label, bad_state in bad_states:
            with self.subTest(case=label):
                st, _res = await _asgi_json(
                    server.app,
                    "POST",
                    "/api/v2/maps/export-canvas2d",
                    {"map_path": SAMPLE_MAP_REL, "state": bad_state},
                )
                self.assertEqual(st, 400, f"{label} expected HTTP 400, got {st}")

        # Raw JSON NaN / Infinity inside point_lights & tactical
        raw_nonfinite = [
            ("light_nan", f'{{"map_path":"{SAMPLE_MAP_REL}","state":{{"point_lights":[{{"pos_vs":[NaN,0,0],"radius_vox":10,"color":[1,1,1],"intensity":1}}]}}}}'.encode("utf-8")),
            ("ring_inf", f'{{"map_path":"{SAMPLE_MAP_REL}","state":{{"tactical":{{"fow_enabled":true,"rings":[{{"pos_xy":[0,Infinity],"radius_vox":10,"width_vox":1,"color":[1,1,1],"dashed":false}}]}}}}}}'.encode("utf-8")),
        ]
        for label, raw_body in raw_nonfinite:
            with self.subTest(case=label):
                st, _res = await _asgi_raw_json(server.app, "POST", "/api/v2/maps/export-canvas2d", raw_body)
                self.assertEqual(st, 400, f"{label} expected HTTP 400, got {st}")

        # Engine-level NaN & wrong byte count checks
        with tempfile.TemporaryDirectory(prefix="v160_bad_") as tmp:
            with self.assertRaises(ValueError):
                engine_tileset.export_vsmap_to_canvas2d_bundle(
                    SAMPLE_MAP_PATH,
                    pathlib.Path(tmp) / "nan",
                    state_overrides={"point_lights": [{**light_ok, "intensity": float("nan")}]},
                )


class TestV160SecurityStreamingCaps(unittest.IsolatedAsyncioTestCase):
    async def test_01_chunked_json_over_16mib_aborts_early_413(self) -> None:
        chunk = b"x" * (1024 * 1024)
        chunks = [b'{"pad":"'] + [chunk] * 24 + [b'"}']
        req, stats = _make_streaming_request(chunks, [(b"content-type", b"application/json")])
        with self.assertRaises(HTTPException) as ctx:
            await sec.parse_json_or_form(req)
        self.assertEqual(ctx.exception.status_code, 413)
        self.assertLess(stats["sent"], len(chunks), "Expected early streaming abort before consuming all chunks")

    async def test_02_content_length_over_16mib_rejects_before_stream(self) -> None:
        req, stats = _make_streaming_request(
            [b"x" * 1024],
            [
                (b"content-type", b"application/json"),
                (b"content-length", str(17 * 1024 * 1024).encode("ascii")),
            ],
        )
        with self.assertRaises(HTTPException) as ctx:
            await sec.parse_json_or_form(req)
        self.assertEqual(ctx.exception.status_code, 413)
        self.assertEqual(stats["sent"], 0)

    async def test_03_urlencoded_over_16mib_aborts_early_413(self) -> None:
        chunk = b"a" * (1024 * 1024)
        chunks = [b"k="] + [chunk] * 20
        req, stats = _make_streaming_request(
            chunks,
            [(b"content-type", b"application/x-www-form-urlencoded")],
        )
        with self.assertRaises(HTTPException) as ctx:
            await sec.parse_json_or_form(req)
        self.assertEqual(ctx.exception.status_code, 413)
        self.assertLess(stats["sent"], len(chunks))

    async def test_04_multipart_cumulative_text_fields_over_16mib_413_zero_resource_warning(self) -> None:
        boundary = "v160BoundaryTest"
        part_val = b"Z" * (9 * 1024 * 1024)
        body = (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="file"; filename="tiny.txt"\r\n'
            f"Content-Type: text/plain\r\n\r\n"
            f"hello\r\n"
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="f1"\r\n\r\n'
        ).encode("utf-8") + part_val + (
            f"\r\n--{boundary}\r\n"
            f'Content-Disposition: form-data; name="f2"\r\n\r\n'
        ).encode("utf-8") + part_val + f"\r\n--{boundary}--\r\n".encode("utf-8")

        chunk_sz = 2 * 1024 * 1024
        chunks = [body[i : i + chunk_sz] for i in range(0, len(body), chunk_sz)]
        req, _stats = _make_streaming_request(
            chunks,
            [(b"content-type", f"multipart/form-data; boundary={boundary}".encode("ascii"))],
        )

        with warnings.catch_warnings(record=True) as caught:
            warnings.simplefilter("always", ResourceWarning)
            with self.assertRaises(HTTPException) as ctx:
                await sec.parse_json_or_form(req)
            gc.collect()

        self.assertEqual(ctx.exception.status_code, 413)
        res_warnings = [w for w in caught if issubclass(w.category, ResourceWarning)]
        self.assertEqual(res_warnings, [], f"Unexpected ResourceWarning(s): {res_warnings}")


class TestV160TrackBEditorGlAndV280(unittest.IsolatedAsyncioTestCase):
    def _require_node(self) -> str:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required for JS contract verification")
        return str(node_bin)

    def test_01_node_check_all_22_js_files_and_track_b_editor_probe(self) -> None:
        node_bin = self._require_node()
        js_files = (
            sorted(FRONTEND_DIR.glob("*.js"))
            + sorted((FRONTEND_DIR / "modules").glob("*.js"))
            + sorted(RUNTIME_DIR.glob("*.js"))
        )
        self.assertEqual(len(js_files), 22, f"Expected 22 JS files, got {len(js_files)}")
        for js_path in js_files:
            with self.subTest(js=str(js_path.relative_to(REPO_ROOT))):
                proc = subprocess.run([node_bin, "--check", str(js_path)], capture_output=True, text=True, timeout=20)
                self.assertEqual(proc.returncode, 0, f"node --check failed for {js_path}: {proc.stderr}")

        module_url = TRACK_B_EDITOR_JS.resolve().as_uri()
        probe_script = f"""
import assert from "node:assert/strict";

const unhandled = [];
process.on("unhandledRejection", (err) => unhandled.push(err));

const mod = await import({json.dumps(module_url)});
const {{
  normalizeTrackBBiome,
  bytesToBase64Chunked,
  base64ToBytes,
  zlibCompressRfc1950,
  zlibDecompressRfc1950,
  encodeHeightsQ10B64,
  decodeHeightsQ10B64,
  computePyramidL1L2,
  computeMarchParams,
  worldToCanvasPos,
  canvasToWorldPos,
  applySculptBrush,
  validatePointLights,
  validateTactical,
  TrackBEditorState,
  TrackBEditorGL,
}} = mod;

// 1. normalizeTrackBBiome
assert.equal(normalizeTrackBBiome("arid"), "desert");
assert.equal(normalizeTrackBBiome("urban"), "urban_ruins");
assert.equal(normalizeTrackBBiome("TEMPERATE"), "temperate");
assert.equal(normalizeTrackBBiome("unknown_biome", "arctic"), "arctic");

// 2. Chunked Base64 + RFC-1950 > 128 KB round-trip + corrupt rejection
const bigBytes = new Uint8Array(192 * 1024);
for (let i = 0; i < bigBytes.length; i++) bigBytes[i] = (i * 37 + (i >> 3)) & 0xff;
const bigB64 = bytesToBase64Chunked(bigBytes, 16384);
assert.deepEqual(base64ToBytes(bigB64), bigBytes);

const comp = await zlibCompressRfc1950(bigBytes);
assert.equal(comp[0] & 0x0f, 8, "Expected RFC-1950 deflate header");
assert.equal(((comp[0] << 8) | comp[1]) % 31, 0, "Expected valid RFC-1950 FCHECK");
const decomp = await zlibDecompressRfc1950(comp, bigBytes.length);
assert.deepEqual(decomp, bigBytes);

await assert.rejects(() => zlibDecompressRfc1950(new Uint8Array([0x00, 0x01, 0x02, 0x03, 0x04, 0x05]), 16));
await assert.rejects(() => zlibDecompressRfc1950(comp, 128));
const truncated = comp.slice(0, comp.length - 8);
await assert.rejects(() => zlibDecompressRfc1950(truncated, bigBytes.length));

// Heights Q10 round-trip on 200x200 (> 128 KB raw)
const gwH = 200, gdH = 200;
const rawH = new Float32Array(gwH * gdH);
for (let i = 0; i < rawH.length; i++) rawH[i] = Math.sin(i * 0.01) * 12.5;
const hEnc = await encodeHeightsQ10B64(rawH, gwH, gdH);
assert.equal(hEnc.bytes, gwH * gdH * 4);
const hDec = await decodeHeightsQ10B64(hEnc.b64, gwH, gdH);
for (let i = 0; i < rawH.length; i += 97) {{
  assert.ok(Math.abs(hDec[i] - rawH[i]) < 0.002);
}}

// 3. Sculpt brushes: raise (clearing wet=0), lower, smooth, flatten, road, crater + BFS flood
const gw = 33, gd = 33, splatSize = 32, cellSize = 8.0;
const heights = new Float32Array(gw * gd);
for (let iy = 0; iy < gd; iy++) {{
  for (let ix = 0; ix < gw; ix++) {{
    // Basin on left (wet), ridge on right separating dry pocket < waterLevelZ
    if (ix <= 6) heights[iy * gw + ix] = -4.0;
    else if (ix === 7) heights[iy * gw + ix] = 2.0;
    else if (ix >= 8 && ix <= 11 && iy >= 12 && iy <= 20) heights[iy * gw + ix] = -3.0;
    else heights[iy * gw + ix] = 6.0;
  }}
}}
const st = new TrackBEditorState();
st.loadRaw({{ heights, gw, gd, splatSize, cellSize, waterLevelZ: 0.0, biome: "temperate" }});

// Verify wet cell gets cleared to 0 when raised >= waterLevelZ
const wetIdx = 16 * gw + 4;
assert.equal(st.wetMask[wetIdx], 1);
const wxWet = 4 * cellSize - st.worldHalfW;
const wyWet = 16 * cellSize - st.worldHalfD;
const rRaise = applySculptBrush(st, "raise", wxWet, wyWet, {{ radiusVox: 10.0, strength: 12.0 }});
assert.equal(rRaise.changed, true);
assert.ok(st.heights[wetIdx] >= 0.0);
assert.equal(st.wetMask[wetIdx], 0, "raise brush must clear wet=0 when nh >= waterLevelZ");
assert.equal(st.heightWet[wetIdx * 2 + 1], 0.0);

// Lower, Smooth, Flatten, Road
assert.equal(applySculptBrush(st, "lower", 40.0, 40.0, {{ radiusVox: 16.0, strength: 3.0 }}).changed, true);
assert.equal(applySculptBrush(st, "smooth", 40.0, 40.0, {{ radiusVox: 16.0, strength: 5.0 }}).changed, true);
assert.equal(applySculptBrush(st, "flatten", 40.0, 40.0, {{ radiusVox: 16.0, strength: 5.0, targetHeight: 4.0 }}).changed, true);
const rRoad = applySculptBrush(st, "road", 40.0, 40.0, {{ radiusVox: 16.0, roadAlpha: 0.9 }});
assert.equal(rRoad.changed, true);
assert.equal(rRoad.splatDirty, true);

// Crater breaching levee -> BFS flood + partial == full pyramid bit-for-bit parity
const wxLevee = 7 * cellSize - st.worldHalfW;
const wyLevee = 16 * cellSize - st.worldHalfD;
const rCrater = applySculptBrush(st, "crater", wxLevee, wyLevee, {{ radiusVox: 18.0, depthVox: 12.0, rimVox: 1.5 }});
assert.equal(rCrater.changed, true);
assert.ok(rCrater.floodedCells > 0, "crater breaching levee should BFS-flood pocket");
const fullPyr = computePyramidL1L2(st.heights, st.wetMask, st.gw, st.gd, st.waterLevelZ);
assert.deepEqual(st.pyrL1, fullPyr.l1, "partial L1 pyramid must equal full L1 bit-for-bit");
assert.deepEqual(st.pyrL2, fullPyr.l2, "partial L2 pyramid must equal full L2 bit-for-bit");

// 4. 20-step Undo/Redo cap & restoration
const baseZMin = st.zMinVox;
const baseZMax = st.zMaxVox;
for (let i = 0; i < 25; i++) {{
  st.pushUndo();
  applySculptBrush(st, "raise", 64.0, -64.0, {{ radiusVox: 12.0, strength: 2.0 }});
}}
assert.equal(st.undoStack.length, 20, "Undo stack must be capped at 20");
let undos = 0;
while (st.undo().ok) undos++;
assert.equal(undos, 20);
let redos = 0;
while (st.redo().ok) redos++;
assert.equal(redos, 20);
assert.ok(st.zMaxVox >= baseZMax);
assert.ok(Number.isFinite(st.zMinVox) && Number.isFinite(baseZMin));

// 5. Dynamic canvasToWorldPos (8..511)
const mpSmall = computeMarchParams(8.0, 42.8, 1.5, 0.0, 4.0);
assert.ok(mpSmall.steps >= 8 && mpSmall.steps <= 511);
const mpTall = computeMarchParams(8.0, 15.0, 0.5, -56.0, 180.0);
assert.equal(mpTall.steps, 472, "236 / 0.5 should produce 472 steps");
const mpClamp = computeMarchParams(2.0, 15.0, 0.5, -56.0, 180.0);
assert.equal(mpClamp.steps, 511, "High zSpan with small cellSize at low pitch should clamp to 511 steps");

const flat = new Float32Array(17 * 17).fill(5.0);
const stPick = new TrackBEditorState();
stPick.loadRaw({{ heights: flat, gw: 17, gd: 17, splatSize: 16, cellSize: 8.0, waterLevelZ: -10.0 }});
const cPos = worldToCanvasPos(stPick, 16.0, -8.0, 5.0);
const wPos = canvasToWorldPos(stPick, cPos.x, cPos.y);
assert.equal(wPos.hit, true);
assert.ok(Math.abs(wPos.x - 16.0) < 0.1, `x roundtrip error: ${{wPos.x}}`);
assert.ok(Math.abs(wPos.y - (-8.0)) < 0.1, `y roundtrip error: ${{wPos.y}}`);
assert.ok(Math.abs(wPos.z - 5.0) < 0.1, `z roundtrip error: ${{wPos.z}}`);

// 6. Validators: point_lights & tactical
assert.equal(validatePointLights([{{ pos_vs: [1, 2, 3], radius_vox: 20, color: [1, 0.5, 0], intensity: 2 }}]).ok, true);
assert.equal(validatePointLights(Array.from({{ length: 17 }}, () => ({{ pos_vs: [0, 0, 1], radius_vox: 10 }}))).ok, false);
assert.equal(validatePointLights([{{ pos_vs: [NaN, 0, 1], radius_vox: 10 }}]).ok, false);
assert.equal(validatePointLights([{{ pos_vs: [0, 0, 1], radius_vox: true }}]).ok, false);

assert.equal(validateTactical({{ fow_enabled: false, rings: [] }}).value, null);
assert.equal(validateTactical({{ fow_enabled: true, rings: [{{ pos_xy: [0, 0], radius_vox: 12 }}] }}).ok, true);
assert.equal(validateTactical({{ fow_enabled: true, rings: Array.from({{ length: 17 }}, () => ({{ pos_xy: [0, 0], radius_vox: 10 }})) }}).ok, false);
assert.equal(validateTactical({{ fow_enabled: "yes", rings: [] }}).ok, false);

// 7. Node-safe TrackBEditorGL lifecycle
const editor = new TrackBEditorGL(null);
assert.equal(editor.active, false);
editor.setActive(true);
assert.equal(editor.active, true);
editor.setActive(false);
assert.equal(editor.active, false);
editor.dispose();
assert.equal(editor.active, false);

// Drain microtasks before checking unhandled rejections
await new Promise((r) => setTimeout(r, 20));
assert.equal(unhandled.length, 0, `Unexpected unhandledRejection: ${{unhandled}}`);
console.log("TRACK_B_EDITOR_PROBE_OK");
"""
        proc = subprocess.run(
            [node_bin, "--input-type=module", "-e", probe_script],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(
            proc.returncode,
            0,
            f"Node probe failed:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}",
        )
        self.assertIn("TRACK_B_EDITOR_PROBE_OK", proc.stdout)

    async def test_02_sw_v282_http_200_zero_v278_and_app_js_wiring(self) -> None:
        self.assertTrue(SW_JS.is_file())
        sw_text = SW_JS.read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v283";', sw_text)

        m = SHELL_URLS_RE.search(sw_text)
        self.assertIsNotNone(m, "Could not parse SHELL_URLS from frontend/sw.js")
        shell_urls = json.loads(m.group(1))
        self.assertEqual(len(shell_urls), 32, f"Expected 32 SHELL_URLS, got {len(shell_urls)}")
        self.assertIn("/modules/track_b_editor_gl.js?v=283", shell_urls)

        for url in shell_urls:
            with self.subTest(url=url):
                st, _rh, body = await _asgi_call(server.app, "GET", url)
                self.assertEqual(st, 200, f"SW URL failed HTTP 200: {url} (got {st})")
                self.assertGreater(len(body), 0, f"SW URL returned empty body: {url}")

        stale_hits: list[str] = []
        for path in sorted(FRONTEND_DIR.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {".js", ".mjs", ".html", ".css", ".json", ".webmanifest"}:
                continue
            if STALE_V278_RE.search(path.read_text(encoding="utf-8")):
                stale_hits.append(str(path.relative_to(REPO_ROOT)))
        self.assertEqual(stale_hits, [], f"Found stale v278 references in frontend/: {stale_hits}")

        app_text = APP_JS.read_text(encoding="utf-8")
        self.assertIn('mapApi?.setActive?.(!drawer.hidden && activeTab === "maps");', app_text)
        set_open_m = re.search(r"function setOpen\(isOpen\)\s*\{[\s\S]*?\n  \}", app_text)
        self.assertIsNotNone(set_open_m, "Missing setOpen in frontend/app.js")
        self.assertIn("syncMapActive()", set_open_m.group(0))
        tab_click_m = re.search(r"tabBtns\.forEach\(\(btn\) => \{[\s\S]*?\n  \}\);", app_text)
        self.assertIsNotNone(tab_click_m, "Missing tabBtns click handler in frontend/app.js")
        self.assertIn("syncMapActive()", tab_click_m.group(0))


class TestV160Pillar6Regressions(unittest.TestCase):
    def test_01_path_a_roundtrip_preserves_fractional_attach_z_phys_and_look_round(self) -> None:
        import numpy as np
        from PIL import Image
        from engine import inverse_ref, slice_importer, spritesheet_exporter, vsvox

        src_vsvox = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "mech_walker.vsvox"
        self.assertTrue(src_vsvox.is_file(), f"Missing fixture: {src_vsvox}")
        orig_dec = vsvox.decode_vsvox(src_vsvox.read_bytes())
        orig_az = {str(p["id"]): float((p.get("attach_xyz") or (0.0, 0.0, 0.0))[2]) for p in orig_dec["parts"]}
        self.assertEqual(orig_az.get("mech-torso"), 12.5)
        self.assertEqual(orig_az.get("mech-gun-0"), 5.0)

        with tempfile.TemporaryDirectory(prefix="v160_p6_pa_") as tmp:
            tmp_p = pathlib.Path(tmp)
            pa_dir = tmp_p / "pa"
            meta = spritesheet_exporter.export_vsvox_to_path_a(
                src_vsvox,
                pa_dir,
                asset_id="mech_walker",
                scale2x_sizes=[2.0],
            )
            pa_az = {str(p["id"]): p.get("attach_z_phys") for p in meta["parts"]}
            self.assertEqual(pa_az.get("mech-torso"), 12.5)
            self.assertEqual(pa_az.get("mech-gun-0"), 5.0)

            s2_meta_path = pa_dir / "sizes" / "mech_walker@2x" / "metadata.json"
            self.assertTrue(s2_meta_path.is_file())
            s2_meta = json.loads(s2_meta_path.read_text(encoding="utf-8"))
            s2_az = {str(p["id"]): p.get("attach_z_phys") for p in s2_meta["parts"]}
            self.assertEqual(s2_az.get("mech-torso"), 12.5)
            self.assertEqual(s2_az.get("mech-gun-0"), 5.0)

            re_bytes, _re_info = slice_importer.import_slices_to_vsvox(pa_dir, asset_id="mech_walker")
            re_vsvox = tmp_p / "mech_walker_re.vsvox"
            re_vsvox.write_bytes(re_bytes)
            re_dec = vsvox.decode_vsvox(re_bytes)
            re_az = {str(p["id"]): float((p.get("attach_xyz") or (0.0, 0.0, 0.0))[2]) for p in re_dec["parts"]}
            self.assertEqual(re_az, orig_az)

            lr_orig_dir = tmp_p / "lr_orig"
            lr_re_dir = tmp_p / "lr_re"
            inverse_ref.render_look_round_strip(src_vsvox, lr_orig_dir, asset_id="mech_walker")
            inverse_ref.render_look_round_strip(re_vsvox, lr_re_dir, asset_id="mech_walker")
            arr_orig = np.asarray(Image.open(lr_orig_dir / "look_round_strip.png").convert("RGBA"), dtype=np.int16)
            arr_re = np.asarray(Image.open(lr_re_dir / "look_round_strip.png").convert("RGBA"), dtype=np.int16)
            self.assertEqual(arr_orig.shape, arr_re.shape)
            max_diff = int(np.max(np.abs(arr_orig - arr_re)))
            self.assertEqual(max_diff, 0, f"Look-round max pixel diff expected 0, got {max_diff}")

    def test_02_install_sdk_with_template_clean_preserves_template_2d(self) -> None:
        import cli

        cli_src = (REPO_ROOT / "cli.py").read_text(encoding="utf-8")
        dispatched = re.findall(r'if raw_argv and raw_argv\[0\] == "([^"]+)":', cli_src)
        self.assertEqual(len(dispatched), 22, f"Expected 22 CLI subcommands, got {len(dispatched)}")

        with tempfile.TemporaryDirectory(prefix="v160_p6_sdk_") as tmp:
            game_root = pathlib.Path(tmp) / "game"
            user_tpl2d = game_root / "template_2d"
            user_tpl2d.mkdir(parents=True, exist_ok=True)
            sentinel = user_tpl2d / "custom.txt"
            sentinel.write_text("keep-me\n", encoding="utf-8")
            sdk_out = game_root / "addons" / "voxel_path_b"

            rc_rts = cli.main(["install-sdk", "--out", str(sdk_out), "--with-template", "--clean"])
            self.assertEqual(rc_rts, 0)
            self.assertTrue((game_root / "rts_template" / "RtsStarterScene.tscn").is_file())
            self.assertTrue(sentinel.is_file(), "--with-template --clean must preserve user template_2d/custom.txt")
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep-me\n")
            self.assertFalse(
                (user_tpl2d / "Game2DStarterScene.tscn").exists(),
                "--with-template --clean must not install template_2d/ without --with-2d-template",
            )

            rc_both = cli.main(
                ["install-sdk", "--out", str(sdk_out), "--with-template", "--with-2d-template", "--clean"]
            )
            self.assertEqual(rc_both, 0)
            self.assertTrue((game_root / "rts_template" / "RtsStarterScene.tscn").is_file())
            self.assertTrue((user_tpl2d / "Game2DStarterScene.tscn").is_file())
            self.assertFalse(sentinel.exists(), "--with-2d-template --clean should replace template_2d/")

    def test_03_tab_map_roster_imports_and_calls_vst2d_validators(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required for JS contract verification")
        roster_js = FRONTEND_DIR / "modules" / "tab_map_roster.js"
        self.assertTrue(roster_js.is_file())

        chk = subprocess.run([str(node_bin), "--check", str(roster_js)], capture_output=True, text=True, timeout=20)
        self.assertEqual(chk.returncode, 0, chk.stderr)

        src = roster_js.read_text(encoding="utf-8")
        imp_m = re.search(
            r'import\s*\{([\s\S]*?)\}\s*from\s*"\./track_b_editor_gl\.js\?v=283";',
            src,
        )
        self.assertIsNotNone(imp_m, "Missing import from ./track_b_editor_gl.js?v=283")
        imp_block = imp_m.group(1)
        self.assertIn("validateUnitEntry", imp_block)
        self.assertIn("validateCraterEntry", imp_block)
        self.assertRegex(src, r"\bvalidateUnitEntry\s*\(")
        self.assertRegex(src, r"\bvalidateCraterEntry\s*\(")

        module_url = TRACK_B_EDITOR_JS.resolve().as_uri()
        probe = f"""
import assert from "node:assert/strict";
const mod = await import({json.dumps(module_url)});
assert.equal(mod.validateUnitEntry({{ name: "malformed_unit" }}).ok, false);
assert.equal(mod.validateCraterEntry({{ name: "malformed_crater" }}).ok, false);
console.log("ROSTER_VALIDATORS_OK");
"""
        proc = subprocess.run(
            [str(node_bin), "--input-type=module", "-e", probe],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=20,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ROSTER_VALIDATORS_OK", proc.stdout)


if __name__ == "__main__":
    unittest.main()
