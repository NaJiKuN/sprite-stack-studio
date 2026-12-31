"""Batch H3 (`v1.5.9-s3`) VoxelTerrainCanvas2D (`Track B`) Bridge, CLI, API & v282 Contract Tests.

Covers:
1. `engine.tileset_exporter.export_vsmap_to_canvas2d_bundle()` unit contracts:
   - `bundle_scripts=True` (default) portable bundle, `class_name` stripping, `.gdshader` copies,
     typed `Array[Dictionary]`, relative `scripts/` & `scene_file_path.get_base_dir()`, zero `/tmp`.
   - `bundle_scripts=False` with `godot_res_dir="res://maps/valley"` (always links
     `"res://VoxelTerrainCanvas2D.gd"`, never `"res://maps/valley/VoxelTerrainCanvas2D.gd"`).
   - `state_overrides` with craters & units, portable `map_path` overwrite, strict validation rejections.
2. CLI `python3 cli.py export-terrain-2d` subcommand:
   - Omitting `--yaw-deg/--pitch-deg/--pixel-scale` preserves `--state-json` camera values.
   - Explicitly passing `--yaw-deg 120` overrides only `yaw_deg`.
   - Rejects out-of-range `--pixel-scale`.
3. ASGI `POST /api/v2/maps/export-canvas2d` endpoint:
   - Valid `map_path` and inline `map` dict -> HTTP 200, `vst2d/1` `state_json` dict, PNG preview,
     downloadable portable `.zip` with zero staging paths, clean `EXPORTS_DIR` teardown.
   - Security & validation rejections (path traversal, outside-repo `/tmp`, `NaN`/`Infinity`,
     `state > 256 KB`, `> 64` craters, `radius_vox=1e6`, `pixel_scale=0.5`, `pitch_deg=5`,
     malicious `godot_res_dir`, `state["map_path"]` traversal, bool-as-number).
4. Web Studio & `voxelstack-shell-v282` contract tests:
   - `32/32` `SHELL_URLS` return HTTP 200 via ASGI.
   - `0` matches for `(v278|v=278)` in `frontend/`.
   - Oklab constant `0.7827717662` preserved in `frontend/editor4view.js`.
   - `22/22` JS files pass `node --check`.
   - `api_client.js` & `tab_map_roster.js` expose Track B & `vst2d/1` controls.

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
import tempfile
import unittest
import zipfile
from typing import Any

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine import tileset_exporter as engine_tileset
from engine.map_builder import load_rts_map

EXPORTS_DIR = REPO_ROOT / "exports"
FRONTEND_DIR = REPO_ROOT / "frontend"
RUNTIME_DIR = REPO_ROOT / "runtime"
SW_JS = FRONTEND_DIR / "sw.js"
SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
SAMPLE_MAP_PATH = REPO_ROOT / SAMPLE_MAP_REL
PNG_SIG = b"\x89PNG\r\n\x1a\n"
DATA_URL_PREFIX = "data:image/png;base64,"
SHELL_URLS_RE = re.compile(r"const\s+(?:SHELL_URLS|PRECACHE_ASSETS)\s*=\s*(\[[\s\S]*?\]);")
CLASS_NAME_RE = re.compile(r"^class_name\s+\w+\s*$", re.MULTILINE)
STALE_V278_RE = re.compile(r"(v278|v=278)")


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
        "client": ("127.0.0.1", 51590),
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


async def _asgi_raw_json(
    app: Any,
    method: str,
    path: str,
    raw_body: bytes,
) -> tuple[int, dict[str, Any]]:
    hdrs = [(b"content-type", b"application/json")]
    status, _rh, raw = await _asgi_call(app, method, path, body=raw_body, headers=hdrs)
    return status, json.loads(raw.decode("utf-8"))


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


def _sample_state_overrides() -> dict[str, Any]:
    return {
        "map_path": "user_supplied_name.vsmap.json",
        "biome": "temperate",
        "camera": {
            "center_vs": [12.5, -8.0],
            "yaw_deg": 72.5,
            "pitch_deg": 50.0,
            "pixel_scale": 3.0,
        },
        "lighting": {
            "sun_az_deg": 210.0,
            "sun_elev_deg": 48.0,
            "shadow_strength": 0.4,
            "shading_bands": 4,
            "hue_shift_strength": 0.25,
            "animate_water": False,
        },
        "craters": [
            {"xy": [-24.0, 8.0], "radius_vox": 18.0, "depth_vox": 9.0, "rim_vox": 1.5},
            {"xy": [40.0, -32.0], "radius_vox": 24.0, "depth_vox": 12.0, "rim_vox": 2.0},
        ],
        "units": [
            {"name": "UnitAlpha_1", "world_xy": [-120.0, 24.0], "unit_height_vox": 14.0},
            {"name": "Scout-2", "world_xy": [64.0, -16.0], "unit_height_vox": 10.0},
        ],
    }


def _assert_portable_tscn(
    tc: unittest.TestCase,
    tscn_text: str,
    *,
    expect_terrain_script: str,
    expect_batch_script: str,
    forbid_substrings: tuple[str, ...] = (),
) -> None:
    tc.assertIn(f'"{expect_terrain_script}"', tscn_text)
    tc.assertIn(f'"{expect_batch_script}"', tscn_text)
    tc.assertIn("scene_file_path.get_base_dir()", tscn_text)
    tc.assertIn("Array[Dictionary]", tscn_text)
    tc.assertIn("sync_sprite_stack_units", tscn_text)
    tc.assertNotIn("/tmp", tscn_text)
    for bad in forbid_substrings:
        tc.assertNotIn(bad, tscn_text)


class TestV159Canvas2DBundleUnit(unittest.TestCase):
    def test_01_bundle_scripts_true_default(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v159_h3_bundle_") as tmp:
            out_dir = pathlib.Path(tmp) / "bundle"
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(SAMPLE_MAP_PATH, out_dir)
            self.assertTrue(res.get("ok"), res)

            map_file = out_dir / "skirmish_valley.vsmap.json"
            state_file = out_dir / "skirmish_valley_state.vst2d.json"
            tscn_file = out_dir / "skirmish_valley_canvas2d.tscn"
            preview_file = out_dir / "skirmish_valley_canvas2d_preview.png"
            manifest_file = out_dir / "canvas2d_manifest.json"
            scripts_dir = out_dir / "scripts"

            for f in (map_file, state_file, tscn_file, preview_file, manifest_file):
                self.assertTrue(f.is_file(), f"Missing bundle artifact: {f.name}")
            self.assertTrue(scripts_dir.is_dir(), "Expected scripts/ directory when bundle_scripts=True")

            map_doc = json.loads(map_file.read_text(encoding="utf-8"))
            self.assertEqual(map_doc.get("schema"), "vsmap/1")

            state_doc = json.loads(state_file.read_text(encoding="utf-8"))
            self.assertEqual(state_doc.get("schema"), "vst2d/1")
            self.assertEqual(state_doc.get("map_path"), "skirmish_valley.vsmap.json")
            self.assertEqual(res.get("state_json"), state_doc)

            tscn_text = tscn_file.read_text(encoding="utf-8")
            _assert_portable_tscn(
                self,
                tscn_text,
                expect_terrain_script="scripts/VoxelTerrainCanvas2D.gd",
                expect_batch_script="scripts/SpriteStackBatch2D.gd",
                forbid_substrings=(tmp, str(REPO_ROOT)),
            )

            self.assertTrue(preview_file.read_bytes().startswith(PNG_SIG))

            manifest_text = manifest_file.read_text(encoding="utf-8")
            self.assertNotIn("/tmp", manifest_text)
            self.assertNotIn(tmp, manifest_text)
            manifest = json.loads(manifest_text)
            self.assertEqual(manifest.get("state_file"), "skirmish_valley_state.vst2d.json")
            self.assertEqual(manifest.get("scene_file"), "skirmish_valley_canvas2d.tscn")
            self.assertEqual(manifest.get("biome"), "temperate")

            for gd_name in ("VoxelTerrainCanvas2D.gd", "SpriteStack2D.gd", "SpriteStackBatch2D.gd"):
                gd_path = scripts_dir / gd_name
                self.assertTrue(gd_path.is_file(), f"Missing bundled script: {gd_name}")
                gd_text = gd_path.read_text(encoding="utf-8")
                self.assertIsNone(
                    CLASS_NAME_RE.search(gd_text),
                    f"Bundled script {gd_name} must have class_name stripped",
                )

            for sh_name in (
                "voxel_terrain_canvas2d.gdshader",
                "sprite_stack.gdshader",
                "sprite_stack_fast.gdshader",
            ):
                sh_path = scripts_dir / sh_name
                self.assertTrue(sh_path.is_file(), f"Missing bundled shader: {sh_name}")
                self.assertGreater(sh_path.stat().st_size, 0, f"Empty bundled shader: {sh_name}")

    def test_02_bundle_scripts_false_with_godot_res_dir(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v159_h3_nobundle_") as tmp:
            out_dir = pathlib.Path(tmp) / "valley"
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(
                SAMPLE_MAP_PATH,
                out_dir,
                bundle_scripts=False,
                godot_res_dir="res://maps/valley",
            )
            self.assertTrue(res.get("ok"), res)
            self.assertFalse((out_dir / "scripts").exists(), "scripts/ must not exist when bundle_scripts=False")

            tscn_text = (out_dir / "skirmish_valley_canvas2d.tscn").read_text(encoding="utf-8")
            _assert_portable_tscn(
                self,
                tscn_text,
                expect_terrain_script="res://VoxelTerrainCanvas2D.gd",
                expect_batch_script="res://SpriteStackBatch2D.gd",
                forbid_substrings=(
                    "res://maps/valley/VoxelTerrainCanvas2D.gd",
                    "res://maps/valley/SpriteStackBatch2D.gd",
                    tmp,
                ),
            )

            state_doc = json.loads((out_dir / "skirmish_valley_state.vst2d.json").read_text(encoding="utf-8"))
            self.assertEqual(state_doc.get("map_path"), "res://maps/valley/skirmish_valley.vsmap.json")

        with tempfile.TemporaryDirectory(prefix="v159_h3_resbundle_") as tmp:
            out_dir = pathlib.Path(tmp) / "valley_bundled"
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(
                SAMPLE_MAP_PATH,
                out_dir,
                bundle_scripts=True,
                godot_res_dir="res://maps/valley",
            )
            self.assertTrue(res.get("ok"), res)
            tscn_text = (out_dir / "skirmish_valley_canvas2d.tscn").read_text(encoding="utf-8")
            self.assertIn('"res://maps/valley/scripts/VoxelTerrainCanvas2D.gd"', tscn_text)
            self.assertIn('"res://maps/valley/scripts/SpriteStackBatch2D.gd"', tscn_text)

    def test_03_state_overrides_craters_units_and_portable_map_path(self) -> None:
        overrides = _sample_state_overrides()
        inline_map = load_rts_map(SAMPLE_MAP_PATH)
        with tempfile.TemporaryDirectory(prefix="v159_h3_overrides_") as tmp:
            out_dir = pathlib.Path(tmp) / "ov"
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(
                inline_map,
                out_dir,
                state_overrides=overrides,
            )
            self.assertTrue(res.get("ok"), res)
            state_doc = json.loads((out_dir / "skirmish_valley_state.vst2d.json").read_text(encoding="utf-8"))
            self.assertEqual(state_doc.get("schema"), "vst2d/1")
            self.assertEqual(state_doc.get("map_path"), "skirmish_valley.vsmap.json")
            self.assertEqual(state_doc["camera"]["center_vs"], [12.5, -8.0])
            self.assertEqual(state_doc["camera"]["yaw_deg"], 72.5)
            self.assertEqual(state_doc["camera"]["pitch_deg"], 50.0)
            self.assertEqual(state_doc["camera"]["pixel_scale"], 3.0)
            self.assertEqual(state_doc["lighting"]["shading_bands"], 4)
            self.assertIs(state_doc["lighting"]["animate_water"], False)
            self.assertEqual(state_doc["craters"], overrides["craters"])
            self.assertEqual(state_doc["units"], overrides["units"])

            manifest = json.loads((out_dir / "canvas2d_manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(manifest.get("crater_count"), 2)
            self.assertEqual(manifest.get("unit_count"), 2)

    def test_04_state_overrides_invalid_inputs_rejected(self) -> None:
        bad_crater = {"xy": [0.0, 0.0], "radius_vox": 10.0, "depth_vox": 5.0, "rim_vox": 1.0}
        bad_unit = {"name": "Unit1", "world_xy": [0.0, 0.0], "unit_height_vox": 12.0}
        invalid_cases: list[tuple[str, dict[str, Any]]] = [
            ("radius_too_large", {"craters": [{**bad_crater, "radius_vox": 1e6}]}),
            ("radius_negative", {"craters": [{**bad_crater, "radius_vox": -1.0}]}),
            ("radius_zero", {"craters": [{**bad_crater, "radius_vox": 0.0}]}),
            ("radius_nan", {"craters": [{**bad_crater, "radius_vox": float("nan")}]}),
            ("radius_bool", {"craters": [{**bad_crater, "radius_vox": True}]}),
            ("depth_too_large", {"craters": [{**bad_crater, "depth_vox": 300.0}]}),
            ("rim_too_large", {"craters": [{**bad_crater, "rim_vox": 80.0}]}),
            ("pixel_scale_low", {"camera": {"pixel_scale": 0.5}}),
            ("pixel_scale_high", {"camera": {"pixel_scale": 12.0}}),
            ("pixel_scale_nan", {"camera": {"pixel_scale": float("nan")}}),
            ("pixel_scale_bool", {"camera": {"pixel_scale": True}}),
            ("pitch_high", {"camera": {"pitch_deg": 90.0}}),
            ("pitch_low", {"camera": {"pitch_deg": 5.0}}),
            ("pitch_inf", {"camera": {"pitch_deg": float("inf")}}),
            ("yaw_nan", {"camera": {"yaw_deg": float("nan")}}),
            ("yaw_bool", {"camera": {"yaw_deg": False}}),
            ("too_many_craters", {"craters": [dict(bad_crater) for _ in range(65)]}),
            ("too_many_units", {"units": [{**bad_unit, "name": f"U{i}"} for i in range(129)]}),
            ("unsafe_unit_name", {"units": [{**bad_unit, "name": 'Bad"Name\n[node]'}]}),
            ("unit_height_bool", {"units": [{**bad_unit, "unit_height_vox": True}]}),
            ("lighting_bands_bool", {"lighting": {"shading_bands": True}}),
            ("lighting_bands_float", {"lighting": {"shading_bands": 3.5}}),
            ("lighting_bands_high", {"lighting": {"shading_bands": 9}}),
            ("map_path_traversal", {"map_path": "../secret.vsmap.json"}),
            ("map_path_backslash", {"map_path": r"foo\bar.vsmap.json"}),
            ("bad_biome", {"biome": "lava_moon"}),
        ]

        with tempfile.TemporaryDirectory(prefix="v159_h3_invalid_") as tmp:
            for label, overrides in invalid_cases:
                with self.subTest(case=label):
                    out_dir = pathlib.Path(tmp) / label
                    with self.assertRaises(ValueError, msg=f"Expected ValueError for {label}"):
                        engine_tileset.export_vsmap_to_canvas2d_bundle(
                            SAMPLE_MAP_PATH,
                            out_dir,
                            state_overrides=overrides,
                        )

            for label, bad_res in (
                ("res_traversal", "../etc"),
                ("res_abs", "/etc/passwd"),
                ("res_scheme_traversal", "res://../../etc"),
            ):
                with self.subTest(case=label):
                    out_dir = pathlib.Path(tmp) / label
                    with self.assertRaises(ValueError, msg=f"Expected ValueError for godot_res_dir={bad_res!r}"):
                        engine_tileset.export_vsmap_to_canvas2d_bundle(
                            SAMPLE_MAP_PATH,
                            out_dir,
                            godot_res_dir=bad_res,
                        )


class TestV159Canvas2DCli(unittest.TestCase):
    def _run_cli(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(REPO_ROOT / "cli.py"), *args],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=60,
        )

    def test_01_export_terrain_2d_preserves_and_overrides_state_json(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v159_h3_cli_") as tmp:
            tmp_path = pathlib.Path(tmp)
            preset_path = tmp_path / "preset.vst2d.json"
            preset = {
                "schema": "vst2d/1",
                "map_path": "skirmish_valley.vsmap.json",
                "biome": "temperate",
                "camera": {
                    "center_vs": [5.0, -3.0],
                    "yaw_deg": 67.5,
                    "pitch_deg": 55.25,
                    "pixel_scale": 4.0,
                },
                "craters": [
                    {"xy": [10.0, -12.0], "radius_vox": 16.0, "depth_vox": 8.0, "rim_vox": 1.0}
                ],
                "units": [
                    {"name": "PresetUnit", "world_xy": [-20.0, 14.0], "unit_height_vox": 12.0}
                ],
            }
            preset_path.write_text(json.dumps(preset), encoding="utf-8")

            # Omitting camera flags preserves --state-json values verbatim
            out_keep = tmp_path / "out_keep"
            proc_keep = self._run_cli(
                "export-terrain-2d",
                SAMPLE_MAP_REL,
                "--out",
                str(out_keep),
                "--state-json",
                str(preset_path),
            )
            self.assertEqual(proc_keep.returncode, 0, f"stdout={proc_keep.stdout}\nstderr={proc_keep.stderr}")
            state_keep = json.loads((out_keep / "skirmish_valley_state.vst2d.json").read_text(encoding="utf-8"))
            self.assertEqual(state_keep["camera"]["yaw_deg"], 67.5)
            self.assertEqual(state_keep["camera"]["pitch_deg"], 55.25)
            self.assertEqual(state_keep["camera"]["pixel_scale"], 4.0)
            self.assertEqual(state_keep["craters"], preset["craters"])
            self.assertEqual(state_keep["units"], preset["units"])

            # Explicitly passing --yaw-deg overrides ONLY yaw_deg
            out_yaw = tmp_path / "out_yaw"
            proc_yaw = self._run_cli(
                "export-terrain-2d",
                SAMPLE_MAP_REL,
                "--out",
                str(out_yaw),
                "--state-json",
                str(preset_path),
                "--yaw-deg",
                "120",
            )
            self.assertEqual(proc_yaw.returncode, 0, f"stdout={proc_yaw.stdout}\nstderr={proc_yaw.stderr}")
            state_yaw = json.loads((out_yaw / "skirmish_valley_state.vst2d.json").read_text(encoding="utf-8"))
            self.assertEqual(state_yaw["camera"]["yaw_deg"], 120.0)
            self.assertEqual(state_yaw["camera"]["pitch_deg"], 55.25)
            self.assertEqual(state_yaw["camera"]["pixel_scale"], 4.0)

            # --no-bundle-scripts skips scripts/ and uses res:// links
            out_nob = tmp_path / "out_nobundle"
            proc_nob = self._run_cli(
                "export-terrain-2d",
                SAMPLE_MAP_REL,
                "--out",
                str(out_nob),
                "--no-bundle-scripts",
            )
            self.assertEqual(proc_nob.returncode, 0, f"stdout={proc_nob.stdout}\nstderr={proc_nob.stderr}")
            self.assertFalse((out_nob / "scripts").exists())
            tscn_nob = (out_nob / "skirmish_valley_canvas2d.tscn").read_text(encoding="utf-8")
            self.assertIn('"res://VoxelTerrainCanvas2D.gd"', tscn_nob)

    def test_02_export_terrain_2d_rejects_bad_pixel_scale(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v159_h3_cli_bad_") as tmp:
            for bad_scale in ("0.5", "12.0"):
                with self.subTest(pixel_scale=bad_scale):
                    proc = self._run_cli(
                        "export-terrain-2d",
                        SAMPLE_MAP_REL,
                        "--out",
                        str(pathlib.Path(tmp) / f"s_{bad_scale}"),
                        "--pixel-scale",
                        bad_scale,
                    )
                    self.assertNotEqual(proc.returncode, 0, f"Expected failure for --pixel-scale {bad_scale}")


class TestV159Canvas2DApi(unittest.IsolatedAsyncioTestCase):
    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        cls._pre_exports = {p.name for p in EXPORTS_DIR.iterdir()} if EXPORTS_DIR.is_dir() else set()

    @classmethod
    def tearDownClass(cls) -> None:
        cls._cleanup_exports_from(cls._pre_exports)

    @staticmethod
    def _cleanup_exports_from(pre_exports: set[str]) -> None:
        if EXPORTS_DIR.is_dir():
            for p in EXPORTS_DIR.iterdir():
                if p.name not in pre_exports:
                    if p.is_dir():
                        shutil.rmtree(p, ignore_errors=True)
                    else:
                        p.unlink(missing_ok=True)

    def tearDown(self) -> None:
        self._cleanup_exports_from(self._pre_exports)

    def _assert_png_data_url(self, value: Any, label: str) -> None:
        self.assertIsInstance(value, str, f"{label} must be a base64 PNG data URL string")
        self.assertTrue(value.startswith(DATA_URL_PREFIX), f"{label} missing PNG data URL prefix")
        self.assertTrue(_decode_png_b64(value).startswith(PNG_SIG), f"{label} missing PNG signature")

    async def test_01_export_canvas2d_map_path_and_inline_map(self) -> None:
        inline_map = load_rts_map(SAMPLE_MAP_PATH)
        state_ov = _sample_state_overrides()
        cases = [
            ("map_path", {"map_path": SAMPLE_MAP_REL, "state": state_ov}),
            ("inline_map", {"map": inline_map}),
        ]

        for label, payload in cases:
            with self.subTest(source=label):
                st, res = await _asgi_json(server.app, "POST", "/api/v2/maps/export-canvas2d", payload)
                self.assertEqual(st, 200, res)
                self.assertTrue(res.get("ok"))
                self._assert_png_data_url(res.get("preview_png_b64"), "preview_png_b64")

                state_json = res.get("state_json")
                self.assertIsInstance(state_json, dict, "state_json must be a vst2d/1 dict")
                self.assertEqual(state_json.get("schema"), "vst2d/1")
                self.assertEqual(state_json.get("map_path"), "skirmish_valley.vsmap.json")
                if label == "map_path":
                    self.assertEqual(state_json.get("craters"), state_ov["craters"])
                    self.assertEqual(state_json.get("units"), state_ov["units"])
                    self.assertEqual(state_json["camera"]["yaw_deg"], 72.5)

                zip_filename = str(res.get("zip_filename", ""))
                zip_url = str(res.get("zip_url", ""))
                self.assertTrue(zip_filename.endswith(".zip"), zip_filename)
                self.assertEqual(zip_url, f"/api/download-export/{zip_filename}")

                zst, zhdrs, zbytes = await _asgi_call(server.app, "GET", zip_url)
                self.assertEqual(zst, 200)
                self.assertIn("zip", zhdrs.get("content-type", "").lower())
                with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
                    names = zf.namelist()
                    self.assertIn("skirmish_valley.vsmap.json", names)
                    self.assertIn("skirmish_valley_state.vst2d.json", names)
                    self.assertIn("skirmish_valley_canvas2d.tscn", names)
                    self.assertIn("skirmish_valley_canvas2d_preview.png", names)
                    self.assertIn("canvas2d_manifest.json", names)
                    self.assertTrue(zf.read("skirmish_valley_canvas2d_preview.png").startswith(PNG_SIG))

                    tscn_text = zf.read("skirmish_valley_canvas2d.tscn").decode("utf-8")
                    _assert_portable_tscn(
                        self,
                        tscn_text,
                        expect_terrain_script="scripts/VoxelTerrainCanvas2D.gd",
                        expect_batch_script="scripts/SpriteStackBatch2D.gd",
                        forbid_substrings=(str(EXPORTS_DIR), "v2_canvas2d_"),
                    )

                    zip_state_text = zf.read("skirmish_valley_state.vst2d.json").decode("utf-8")
                    zip_manifest_text = zf.read("canvas2d_manifest.json").decode("utf-8")
                    for fname, text in (
                        ("skirmish_valley_state.vst2d.json", zip_state_text),
                        ("canvas2d_manifest.json", zip_manifest_text),
                    ):
                        self.assertNotIn("/tmp", text, f"Staging path leaked into {fname}")
                        self.assertNotIn(str(EXPORTS_DIR), text, f"Exports path leaked into {fname}")

                    for gd_name in (
                        "scripts/VoxelTerrainCanvas2D.gd",
                        "scripts/SpriteStack2D.gd",
                        "scripts/SpriteStackBatch2D.gd",
                    ):
                        self.assertIn(gd_name, names)
                        self.assertIsNone(CLASS_NAME_RE.search(zf.read(gd_name).decode("utf-8")))
                    for sh_name in (
                        "scripts/voxel_terrain_canvas2d.gdshader",
                        "scripts/sprite_stack.gdshader",
                        "scripts/sprite_stack_fast.gdshader",
                    ):
                        self.assertIn(sh_name, names)

    async def test_02_export_canvas2d_no_bundle_scripts(self) -> None:
        st, res = await _asgi_json(
            server.app,
            "POST",
            "/api/v2/maps/export-canvas2d",
            {
                "map_path": SAMPLE_MAP_REL,
                "bundle_scripts": False,
                "godot_res_dir": "res://maps/valley",
            },
        )
        self.assertEqual(st, 200, res)
        zst, _zhdrs, zbytes = await _asgi_call(server.app, "GET", res["zip_url"])
        self.assertEqual(zst, 200)
        with zipfile.ZipFile(io.BytesIO(zbytes), "r") as zf:
            names = zf.namelist()
            self.assertFalse(any(n.startswith("scripts/") for n in names), names)
            tscn_text = zf.read("skirmish_valley_canvas2d.tscn").decode("utf-8")
            _assert_portable_tscn(
                self,
                tscn_text,
                expect_terrain_script="res://VoxelTerrainCanvas2D.gd",
                expect_batch_script="res://SpriteStackBatch2D.gd",
                forbid_substrings=(
                    "res://maps/valley/VoxelTerrainCanvas2D.gd",
                    "res://maps/valley/SpriteStackBatch2D.gd",
                ),
            )

    async def test_03_export_canvas2d_security_and_validation_rejections(self) -> None:
        crater_ok = {"xy": [0.0, 0.0], "radius_vox": 10.0, "depth_vox": 5.0, "rim_vox": 1.0}
        with tempfile.TemporaryDirectory(prefix="v159_h3_outside_") as tmp:
            outside_map = pathlib.Path(tmp) / "outside.vsmap.json"
            shutil.copy2(SAMPLE_MAP_PATH, outside_map)

            path_bad: list[tuple[str, dict[str, Any]]] = [
                ("map_path_traversal", {"map_path": "../etc/passwd"}),
                ("map_path_tmp_outside", {"map_path": str(outside_map)}),
                ("map_path_missing", {"map_path": "adapters/godot/rts_template/maps/does_not_exist.vsmap.json"}),
            ]
            for label, payload in path_bad:
                with self.subTest(case=label):
                    st, _res = await _asgi_json(server.app, "POST", "/api/v2/maps/export-canvas2d", payload)
                    self.assertIn(st, (400, 403, 404), f"{label} expected 400/403/404, got {st}")

        oversized_state = json.dumps({"schema": "vst2d/1", "padding": "x" * 270000})
        validation_bad: list[tuple[str, dict[str, Any]]] = [
            ("missing_source", {}),
            ("state_over_256kb", {"map_path": SAMPLE_MAP_REL, "state": oversized_state}),
            (
                "too_many_craters",
                {"map_path": SAMPLE_MAP_REL, "state": {"craters": [dict(crater_ok) for _ in range(65)]}},
            ),
            (
                "radius_vox_1e6",
                {"map_path": SAMPLE_MAP_REL, "state": {"craters": [{**crater_ok, "radius_vox": 1e6}]}},
            ),
            (
                "pixel_scale_0_5",
                {"map_path": SAMPLE_MAP_REL, "state": {"camera": {"pixel_scale": 0.5}}},
            ),
            (
                "pitch_deg_5",
                {"map_path": SAMPLE_MAP_REL, "state": {"camera": {"pitch_deg": 5.0}}},
            ),
            (
                "pixel_scale_bool",
                {"map_path": SAMPLE_MAP_REL, "state": {"camera": {"pixel_scale": True}}},
            ),
            (
                "godot_res_dir_traversal",
                {"map_path": SAMPLE_MAP_REL, "godot_res_dir": "../evil"},
            ),
            (
                "godot_res_dir_etc",
                {"map_path": SAMPLE_MAP_REL, "godot_res_dir": "/etc/passwd"},
            ),
            (
                "state_map_path_traversal",
                {"map_path": SAMPLE_MAP_REL, "state": {"map_path": "../secret"}},
            ),
        ]
        for label, payload in validation_bad:
            with self.subTest(case=label):
                st, _res = await _asgi_json(server.app, "POST", "/api/v2/maps/export-canvas2d", payload)
                self.assertEqual(st, 400, f"{label} expected 400, got {st}")

        # Raw non-finite JSON constants (NaN / Infinity) both directly and inside stringified state
        nonfinite_bodies = [
            ("raw_nan", f'{{"map_path": "{SAMPLE_MAP_REL}", "state": {{"camera": {{"yaw_deg": NaN}}}}}}'.encode("utf-8")),
            (
                "raw_inf",
                f'{{"map_path": "{SAMPLE_MAP_REL}", "state": {{"camera": {{"yaw_deg": Infinity}}}}}}'.encode("utf-8"),
            ),
            (
                "str_state_nan",
                json.dumps({"map_path": SAMPLE_MAP_REL, "state": '{"camera":{"yaw_deg":NaN}}'}).encode("utf-8"),
            ),
            (
                "str_state_inf",
                json.dumps({"map_path": SAMPLE_MAP_REL, "state": '{"camera":{"pitch_deg":Infinity}}'}).encode("utf-8"),
            ),
        ]
        for label, raw_body in nonfinite_bodies:
            with self.subTest(case=label):
                st, _res = await _asgi_raw_json(server.app, "POST", "/api/v2/maps/export-canvas2d", raw_body)
                self.assertEqual(st, 400, f"{label} expected 400, got {st}")


class TestV159WebStudioV282Contracts(unittest.IsolatedAsyncioTestCase):
    async def test_01_sw_v282_and_all_32_shell_urls_http_200(self) -> None:
        self.assertTrue(SW_JS.is_file())
        sw_text = SW_JS.read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v282";', sw_text)

        m = SHELL_URLS_RE.search(sw_text)
        self.assertIsNotNone(m, "Could not parse SHELL_URLS from frontend/sw.js")
        shell_urls = json.loads(m.group(1))
        self.assertIsInstance(shell_urls, list)
        self.assertEqual(len(shell_urls), 32, f"Expected 32 SHELL_URLS, got {len(shell_urls)}")

        for url in shell_urls:
            with self.subTest(url=url):
                st, _hdrs, body = await _asgi_call(server.app, "GET", url)
                self.assertEqual(st, 200, f"SW asset failed HTTP 200: {url} (got {st})")
                self.assertGreater(len(body), 0, f"SW asset empty body: {url}")

    def test_02_zero_stale_v278_and_oklab_constant_preserved(self) -> None:
        stale_hits: list[str] = []
        for path in sorted(FRONTEND_DIR.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {".js", ".mjs", ".html", ".css", ".json", ".webmanifest"}:
                continue
            text = path.read_text(encoding="utf-8")
            if STALE_V278_RE.search(text):
                stale_hits.append(str(path.relative_to(REPO_ROOT)))
        self.assertEqual(stale_hits, [], f"Found stale (v278|v=278) matches in frontend/: {stale_hits}")

        editor_text = (FRONTEND_DIR / "editor4view.js").read_text(encoding="utf-8")
        self.assertEqual(
            editor_text.count("0.7827717662"),
            2,
            "Oklab constant 0.7827717662 in frontend/editor4view.js must remain intact (2 occurrences)",
        )

    def test_03_node_check_all_22_js_files(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required for JS syntax verification")
        js_files = (
            sorted(FRONTEND_DIR.glob("*.js"))
            + sorted((FRONTEND_DIR / "modules").glob("*.js"))
            + sorted(RUNTIME_DIR.glob("*.js"))
        )
        self.assertEqual(len(js_files), 22, f"Expected 22 JS files, got {len(js_files)}")
        for js_path in js_files:
            with self.subTest(js=str(js_path.relative_to(REPO_ROOT))):
                proc = subprocess.run(
                    [str(node_bin), "--check", str(js_path)],
                    capture_output=True,
                    text=True,
                    timeout=20,
                )
                self.assertEqual(proc.returncode, 0, f"node --check failed for {js_path}: {proc.stderr}")

    def test_04_api_client_and_tab_map_roster_track_b_wiring(self) -> None:
        api_js = (FRONTEND_DIR / "modules" / "api_client.js").read_text(encoding="utf-8")
        map_js = (FRONTEND_DIR / "modules" / "tab_map_roster.js").read_text(encoding="utf-8")

        self.assertIn("mapsExportCanvas2d", api_js)
        self.assertIn("/api/v2/maps/export-canvas2d", api_js)
        self.assertIn("mapsExportCanvas2d", map_js)
        self.assertIn("Export 2D Live Terrain (Track B)", map_js)
        self.assertIn("Download vst2d/1 JSON", map_js)
        self.assertIn("Load vst2d/1 JSON", map_js)


if __name__ == "__main__":
    unittest.main()
