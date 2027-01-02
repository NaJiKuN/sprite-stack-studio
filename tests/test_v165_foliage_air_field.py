"""v1.6.5 Air Field, Interactive Grass, Flexible Swarms & Cross-Stack Contract Tests.

Covers:
1. `engine.tileset_exporter.validate_vst2d_foliage`:
   - Default normalization on `{}`, valid min/max bounds, int-to-float coercion,
     and fresh `wind_vec_xy` list copy.
   - Strict `ValueError` rejections on non-dict, unknown keys, bool-as-float,
     int-as-bool, NaN/Inf/-Inf, wrong-len/non-list/out-of-range `wind_vec_xy`,
     and out-of-range values for every numeric field.
2. Live FastAPI `POST /api/v2/maps/export-canvas2d` ASGI endpoint via
   `httpx.AsyncClient` + `ASGITransport` (clean `async with`, 0 ResourceWarnings):
   - Valid `state.foliage` accepted and preserved in returned `state_json` & zip.
   - Omitted `foliage` stays backward-compatible (not injected).
   - Invalid `state.foliage` (unknown key, raw NaN, out-of-range `wind_vec_xy`,
     bool-as-float, int-as-bool) rejected with HTTP 400.
3. Cross-stack contract parity & protected ecosystem invariants:
   - Exact 7 `foliage` keys parity across Python, Godot `VoxelTerrainCanvas2D.gd`, and JS.
   - Exact air-field math markers (`eval_air_force_xy`, `compute_rotor_ground_effect`,
     `computeRotorGroundEffect`, `v_swarm_bend_xy`, `FlexiblePropBody2D`,
     `RotorcraftBody2D`, `audit_kinematics`, `emit_rotor_dust_ring`, `emit_shockwave_ring`).
   - Protected counts: 22 CLI subcommands, 20 `/api/v2/*` routes, 22 JS files (0 `three.js`),
     16 `skills/**/*.md`, 5 `SKILL.md <= 140` lines, `LLM_CONTRACT.md == 143 <= 144`,
     0 `res://` in `voxel_path_b/*.gd`, 0 SDK `class_name` annotations in `template_2d/*.gd`,
     `voxelstack-shell-v282` cache in `frontend/sw.js` with 0 stale `v280`,
     and dynamic `VERSION == package.json["version"]` parity.

Run:
    python3 -W error::ResourceWarning -m unittest tests.test_v165_foliage_air_field
"""

from __future__ import annotations

import io
import json
import math
import pathlib
import re
import shutil
import sys
import unittest
import zipfile
from typing import Any

import httpx

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.tileset_exporter import VST2D_FOLIAGE_KEYS, validate_vst2d_foliage

EXPORTS_DIR = REPO_ROOT / "exports"
FRONTEND_DIR = REPO_ROOT / "frontend"
SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
CANVAS2D_EXPORT_ENDPOINT = "/api/v2/maps/export-canvas2d"

EXPECTED_FOLIAGE_DEFAULTS: dict[str, Any] = {
    "grass_enhanced": False,
    "grass_density": 0.65,
    "grass_blade_height_px": 3.0,
    "grass_bend_gain": 1.0,
    "wind_vec_xy": [0.0, 0.0],
    "wind_gust_strength": 0.35,
    "wind_gust_freq": 0.65,
}


def _strip_gd_comments(text: str) -> str:
    return "\n".join(line.split("#", 1)[0] for line in text.splitlines())


def _extract_gd_foliage_keys(gd_text: str) -> set[str]:
    m = re.search(
        r"const\s+FOLIAGE_STATE_KEYS\s*:\s*PackedStringArray\s*=\s*\[([\s\S]*?)\]",
        gd_text,
    )
    if not m:
        raise AssertionError("FOLIAGE_STATE_KEYS not found in VoxelTerrainCanvas2D.gd")
    return set(re.findall(r'"([a-z_][a-z0-9_]*)"', m.group(1)))


def _extract_js_default_foliage_keys(js_text: str) -> set[str]:
    m = re.search(
        r"export\s+const\s+DEFAULT_FOLIAGE_STATE\s*=\s*Object\.freeze\(\{([\s\S]*?)\}\);",
        js_text,
    )
    if not m:
        raise AssertionError("DEFAULT_FOLIAGE_STATE not found in track_b_editor_gl.js")
    return set(re.findall(r"^\s*([a-z_][a-z0-9_]*)\s*:", m.group(1), flags=re.MULTILINE))


class TestValidateVst2dFoliage(unittest.TestCase):
    """Strict unit tests and negative controls for `validate_vst2d_foliage`."""

    def test_defaults_on_empty_dict_and_fresh_wind_list_copy(self) -> None:
        out_a = validate_vst2d_foliage({})
        out_b = validate_vst2d_foliage({})
        self.assertEqual(set(out_a.keys()), set(EXPECTED_FOLIAGE_DEFAULTS.keys()))
        self.assertEqual(len(out_a), 7)
        self.assertEqual(out_a, EXPECTED_FOLIAGE_DEFAULTS)
        self.assertIs(type(out_a["grass_enhanced"]), bool)
        for key in (
            "grass_density",
            "grass_blade_height_px",
            "grass_bend_gain",
            "wind_gust_strength",
            "wind_gust_freq",
        ):
            self.assertIs(type(out_a[key]), float, f"{key} should be float")
        self.assertIsInstance(out_a["wind_vec_xy"], list)
        self.assertEqual(len(out_a["wind_vec_xy"]), 2)
        self.assertIsNot(out_a["wind_vec_xy"], out_b["wind_vec_xy"])
        out_a["wind_vec_xy"][0] = 9.9
        self.assertEqual(out_b["wind_vec_xy"], [0.0, 0.0])

        src_wind = [2.5, -1.25]
        out_c = validate_vst2d_foliage({"wind_vec_xy": src_wind})
        self.assertIsNot(out_c["wind_vec_xy"], src_wind)
        src_wind[0] = -8.0
        self.assertEqual(out_c["wind_vec_xy"], [2.5, -1.25])

    def test_valid_min_and_max_boundaries(self) -> None:
        low = {
            "grass_enhanced": False,
            "grass_density": 0.0,
            "grass_blade_height_px": 1.0,
            "grass_bend_gain": 0.0,
            "wind_vec_xy": [-12.0, -12.0],
            "wind_gust_strength": 0.0,
            "wind_gust_freq": 0.05,
        }
        high = {
            "grass_enhanced": True,
            "grass_density": 1.0,
            "grass_blade_height_px": 6.0,
            "grass_bend_gain": 3.0,
            "wind_vec_xy": [12.0, 12.0],
            "wind_gust_strength": 3.0,
            "wind_gust_freq": 4.0,
        }
        self.assertEqual(validate_vst2d_foliage(low), low)
        self.assertEqual(validate_vst2d_foliage(high), high)

    def test_int_to_float_coercion(self) -> None:
        out = validate_vst2d_foliage(
            {
                "grass_density": 1,
                "grass_blade_height_px": 4,
                "grass_bend_gain": 2,
                "wind_vec_xy": [-3, 5],
                "wind_gust_strength": 1,
                "wind_gust_freq": 2,
            }
        )
        for key, expected in (
            ("grass_density", 1.0),
            ("grass_blade_height_px", 4.0),
            ("grass_bend_gain", 2.0),
            ("wind_gust_strength", 1.0),
            ("wind_gust_freq", 2.0),
        ):
            self.assertIs(type(out[key]), float, f"{key} should coerce int -> float")
            self.assertEqual(out[key], expected)
        self.assertEqual(out["wind_vec_xy"], [-3.0, 5.0])
        self.assertIs(type(out["wind_vec_xy"][0]), float)
        self.assertIs(type(out["wind_vec_xy"][1]), float)

    def test_rejects_non_dict(self) -> None:
        for bad in ([], ["foliage"], "foliage", 42, 3.14, True, False, None):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage(bad)

    def test_rejects_unknown_keys(self) -> None:
        for bad in (
            {"unknown": 1},
            {"grass_enhanced": True, "extra_flag": False},
            {"wind_vec": [1.0, 0.0]},
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage(bad)

    def test_rejects_bool_as_float_and_int_as_bool(self) -> None:
        cases = (
            {"grass_density": True},
            {"grass_density": False},
            {"grass_blade_height_px": True},
            {"grass_bend_gain": False},
            {"wind_gust_strength": True},
            {"wind_gust_freq": False},
            {"wind_vec_xy": [True, 0.0]},
            {"wind_vec_xy": [0.0, False]},
            {"grass_enhanced": 1},
            {"grass_enhanced": 0},
            {"grass_enhanced": "true"},
        )
        for bad in cases:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage(bad)

    def test_rejects_non_finite_floats(self) -> None:
        float_fields = (
            "grass_density",
            "grass_blade_height_px",
            "grass_bend_gain",
            "wind_gust_strength",
            "wind_gust_freq",
        )
        for field in float_fields:
            for val in (math.nan, math.inf, -math.inf):
                with self.subTest(field=field, val=val):
                    with self.assertRaises(ValueError):
                        validate_vst2d_foliage({field: val})
        for bad_vec in (
            [math.nan, 0.0],
            [0.0, math.nan],
            [math.inf, 0.0],
            [0.0, -math.inf],
        ):
            with self.subTest(wind_vec_xy=bad_vec):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage({"wind_vec_xy": bad_vec})

    def test_rejects_bad_wind_vec_xy_shape_type_and_range(self) -> None:
        bad_vecs = (
            [],
            [1.0],
            [1.0, 2.0, 3.0],
            (1.0, 2.0),
            {"x": 1.0, "y": 2.0},
            "1,2",
            2.0,
            True,
            None,
            [-12.1, 0.0],
            [12.1, 0.0],
            [0.0, -12.1],
            [0.0, 12.1],
            [20.0, 0.0],
            ["1.0", 0.0],
        )
        for vec in bad_vecs:
            with self.subTest(wind_vec_xy=vec):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage({"wind_vec_xy": vec})

    def test_rejects_out_of_range_values_every_field(self) -> None:
        cases = (
            ("grass_density", -0.1),
            ("grass_density", 1.1),
            ("grass_blade_height_px", 0.9),
            ("grass_blade_height_px", 6.1),
            ("grass_bend_gain", -0.1),
            ("grass_bend_gain", 3.1),
            ("wind_gust_strength", -0.1),
            ("wind_gust_strength", 3.1),
            ("wind_gust_freq", 0.04),
            ("wind_gust_freq", 4.1),
        )
        for field, val in cases:
            with self.subTest(field=field, val=val):
                with self.assertRaises(ValueError):
                    validate_vst2d_foliage({field: val})


class TestCanvas2DFoliageApiEndpoint(unittest.IsolatedAsyncioTestCase):
    """Live ASGI tests against `POST /api/v2/maps/export-canvas2d`."""

    _pre_exports: set[str] = set()

    @classmethod
    def setUpClass(cls) -> None:
        cls._pre_exports = {p.name for p in EXPORTS_DIR.iterdir()} if EXPORTS_DIR.is_dir() else set()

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

    async def test_valid_foliage_preserved_and_absent_foliage_not_injected(self) -> None:
        custom_foliage = {
            "grass_enhanced": True,
            "grass_density": 0.9,
            "grass_blade_height_px": 4.5,
            "grass_bend_gain": 1.5,
            "wind_vec_xy": [2.2, 0.8],
            "wind_gust_strength": 0.5,
            "wind_gust_freq": 0.9,
        }
        transport = httpx.ASGITransport(app=server.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:8765") as client:
            r_valid = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                json={"map_path": SAMPLE_MAP_REL, "state": {"foliage": custom_foliage}},
            )
            self.assertEqual(r_valid.status_code, 200, r_valid.text)
            body_valid = r_valid.json()
            self.assertTrue(body_valid.get("ok"))
            self.assertEqual(body_valid["state_json"].get("foliage"), custom_foliage)

            zip_resp = await client.get(body_valid["zip_url"])
            self.assertEqual(zip_resp.status_code, 200)
            with zipfile.ZipFile(io.BytesIO(zip_resp.content), "r") as zf:
                state_in_zip = json.loads(
                    zf.read("skirmish_valley_state.vst2d.json").decode("utf-8")
                )
            self.assertEqual(state_in_zip.get("foliage"), custom_foliage)

            r_omitted = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                json={"map_path": SAMPLE_MAP_REL, "state": {}},
            )
            self.assertEqual(r_omitted.status_code, 200, r_omitted.text)
            body_omitted = r_omitted.json()
            self.assertTrue(body_omitted.get("ok"))
            self.assertNotIn("foliage", body_omitted["state_json"])

    async def test_invalid_foliage_rejected_http_400(self) -> None:
        bad_payloads = (
            ("unknown_key", {"map_path": SAMPLE_MAP_REL, "state": {"foliage": {"bogus": 1}}}),
            (
                "wind_vec_oob",
                {"map_path": SAMPLE_MAP_REL, "state": {"foliage": {"wind_vec_xy": [20, 0]}}},
            ),
            (
                "bool_as_float",
                {"map_path": SAMPLE_MAP_REL, "state": {"foliage": {"grass_density": True}}},
            ),
            (
                "int_as_bool",
                {"map_path": SAMPLE_MAP_REL, "state": {"foliage": {"grass_enhanced": 1}}},
            ),
        )
        transport = httpx.ASGITransport(app=server.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:8765") as client:
            for label, payload in bad_payloads:
                with self.subTest(case=label):
                    resp = await client.post(CANVAS2D_EXPORT_ENDPOINT, json=payload)
                    self.assertEqual(resp.status_code, 400, f"{label}: {resp.text}")

            raw_nan = (
                '{"map_path": "'
                + SAMPLE_MAP_REL
                + '", "state": {"foliage": {"grass_bend_gain": NaN}}}'
            )
            resp_nan = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                content=raw_nan.encode("utf-8"),
                headers={"content-type": "application/json"},
            )
            self.assertEqual(resp_nan.status_code, 400, f"raw_nan: {resp_nan.text}")


class TestFoliageAirFieldContractsAndEcosystem(unittest.TestCase):
    """Cross-language parity and protected ecosystem invariants."""

    def test_foliage_keys_exact_7_parity(self) -> None:
        py_keys = set(VST2D_FOLIAGE_KEYS)
        gd_text = (REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd").read_text(
            encoding="utf-8"
        )
        js_text = (REPO_ROOT / "frontend" / "modules" / "track_b_editor_gl.js").read_text(
            encoding="utf-8"
        )
        gd_keys = _extract_gd_foliage_keys(gd_text)
        js_keys = _extract_js_default_foliage_keys(js_text)
        self.assertEqual(len(py_keys), 7)
        self.assertEqual(py_keys, set(EXPECTED_FOLIAGE_DEFAULTS.keys()))
        self.assertEqual(gd_keys, py_keys)
        self.assertEqual(js_keys, py_keys)

    def test_air_field_and_kinematics_markers_present(self) -> None:
        terrain_gd = (REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd").read_text(
            encoding="utf-8"
        )
        terrain_shader = (
            REPO_ROOT / "adapters" / "godot" / "voxel_terrain_canvas2d.gdshader"
        ).read_text(encoding="utf-8")
        sprite_gd = (REPO_ROOT / "adapters" / "godot" / "SpriteStack2D.gd").read_text(
            encoding="utf-8"
        )
        sprite_shader = (
            REPO_ROOT / "adapters" / "godot" / "sprite_stack_fast.gdshader"
        ).read_text(encoding="utf-8")
        tpl2d_ctrl = (
            REPO_ROOT / "adapters" / "godot" / "template_2d" / "Game2DController.gd"
        ).read_text(encoding="utf-8")
        track_b_js = (REPO_ROOT / "frontend" / "modules" / "track_b_editor_gl.js").read_text(
            encoding="utf-8"
        )

        marker_checks = (
            ("eval_air_force_xy", terrain_gd, "VoxelTerrainCanvas2D.gd"),
            ("eval_air_force_xy", terrain_shader, "voxel_terrain_canvas2d.gdshader"),
            ("eval_air_force_xy", sprite_shader, "sprite_stack_fast.gdshader"),
            ("eval_air_force_xy", track_b_js, "track_b_editor_gl.js"),
            ("compute_rotor_ground_effect", terrain_gd, "VoxelTerrainCanvas2D.gd"),
            ("computeRotorGroundEffect", track_b_js, "track_b_editor_gl.js"),
            ("v_swarm_bend_xy", sprite_shader, "sprite_stack_fast.gdshader"),
            ("FlexiblePropBody2D", sprite_gd, "SpriteStack2D.gd"),
            ("RotorcraftBody2D", sprite_gd, "SpriteStack2D.gd"),
            ("audit_kinematics", sprite_gd, "SpriteStack2D.gd"),
            ("emit_rotor_dust_ring", sprite_gd, "SpriteStack2D.gd"),
            ("emit_rotor_dust_ring", tpl2d_ctrl, "Game2DController.gd"),
            ("emit_shockwave_ring", sprite_gd, "SpriteStack2D.gd"),
            ("emit_shockwave_ring", tpl2d_ctrl, "Game2DController.gd"),
        )
        for symbol, text, label in marker_checks:
            with self.subTest(symbol=symbol, file=label):
                self.assertIn(symbol, text, f"Missing marker {symbol} in {label}")

    def test_version_file_and_package_json_parity(self) -> None:
        version_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        self.assertTrue(version_txt)
        self.assertEqual(version_txt, pkg.get("version"))

    def test_protected_ecosystem_counts_and_caches(self) -> None:
        cli_text = (REPO_ROOT / "cli.py").read_text(encoding="utf-8")
        cli_cmds = re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)
        self.assertEqual(len(cli_cmds), 22, f"Expected 22 CLI subcommands, got {len(cli_cmds)}: {cli_cmds}")

        v2_routes = sorted(
            p for p in server.app.openapi().get("paths", {}).keys() if p.startswith("/api/v2/")
        )
        self.assertEqual(len(v2_routes), 20, f"Expected 20 /api/v2/* routes, got {len(v2_routes)}: {v2_routes}")

        js_files = sorted(
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22, f"Expected 22 JS files, got {len(js_files)}")
        three_hits = [p.name for p in js_files if "three" in p.name.lower()]
        self.assertEqual(three_hits, [], f"Forbidden three.js files found: {three_hits}")

        skills_md = sorted((REPO_ROOT / "skills").rglob("*.md"))
        self.assertGreaterEqual(len(skills_md), 16, f"Expected >= 16 skills/**/*.md files, got {len(skills_md)}")
        skill_entry_files = sorted((REPO_ROOT / "skills").glob("*/SKILL.md"))
        self.assertGreaterEqual(len(skill_entry_files), 5, f"Expected >= 5 SKILL.md files, got {len(skill_entry_files)}")
        for sp in skill_entry_files:
            line_count = len(sp.read_text(encoding="utf-8").splitlines())
            self.assertLessEqual(line_count, 140, f"{sp} exceeds 140 lines ({line_count})")

        llm_contract = REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        llm_lines = len(llm_contract.read_text(encoding="utf-8").splitlines())
        self.assertEqual(llm_lines, 143, f"Expected LLM_CONTRACT.md == 143 lines, got {llm_lines}")
        self.assertLessEqual(llm_lines, 144)

        res_in_path_b = [
            p.name
            for p in sorted((REPO_ROOT / "adapters" / "godot" / "voxel_path_b").glob("*.gd"))
            if "res://" in p.read_text(encoding="utf-8")
        ]
        self.assertEqual(res_in_path_b, [], f"Unexpected res:// in voxel_path_b: {res_in_path_b}")

        sdk_class_re = re.compile(
            r"\b(?:VoxelTerrainCanvas2D|SpriteStack2D|SpriteStackBatch2D|BuoyancyBody2D|VoxelWorldBatch3D|VoxelViewportRig|HeightMapTerrain)\b"
        )
        type_annot_re = re.compile(
            r"(?::\s*|\bas\s+|\bis\s+)(?:VoxelTerrainCanvas2D|SpriteStack2D|SpriteStackBatch2D|BuoyancyBody2D|VoxelWorldBatch3D|VoxelViewportRig|HeightMapTerrain)\b"
        )
        for gp in sorted((REPO_ROOT / "adapters" / "godot" / "template_2d").glob("*.gd")):
            code = _strip_gd_comments(gp.read_text(encoding="utf-8"))
            self.assertIsNone(
                type_annot_re.search(code),
                f"Forbidden SDK class_name type annotation in {gp.name}",
            )
            self.assertFalse(
                re.search(r"^\s*class_name\s+", code, flags=re.MULTILINE) and sdk_class_re.search(code),
                f"Unexpected SDK class_name declaration in {gp.name}",
            )

        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v287";', sw_text)
        self.assertNotIn("v280", sw_text)
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if fp.is_file() and fp.suffix in {".js", ".html", ".css", ".webmanifest"}:
                txt = fp.read_text(encoding="utf-8")
                self.assertNotIn("v280", txt, f"Stale v280 in {fp}")
                self.assertNotIn("?v=280", txt, f"Stale ?v=280 in {fp}")


if __name__ == "__main__":
    unittest.main()
