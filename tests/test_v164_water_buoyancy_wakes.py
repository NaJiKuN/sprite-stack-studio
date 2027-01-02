"""v1.6.4 Water, Buoyancy, Wakes & Cross-Stack Contract Negative-Control Tests.

Covers:
1. `engine.tileset_exporter.validate_vst2d_water`:
   - Default normalization on `{}`, valid min/max bounds, int-to-float coercion.
   - Strict `ValueError` rejections on non-dict, unknown keys, bool-as-int,
     int-as-bool, NaN/Inf/-Inf, and out-of-range values for every numeric field.
2. Live FastAPI `POST /api/v2/maps/export-canvas2d` ASGI endpoint via
   `httpx.AsyncClient` + `ASGITransport` (clean `async with`, 0 ResourceWarnings):
   - Valid `state.water` accepted and preserved in returned `state_json` & zip.
   - Omitted `water` remains backward compatible (not injected).
   - Invalid `state.water` (unknown key, raw NaN, out-of-range `trail_budget=5`,
     bool-as-int, int-as-bool) rejected with HTTP 400.
3. Cross-stack source contract parity & protected ecosystem invariants:
   - Exact 9 `water` keys across Python, Godot `VoxelTerrainCanvas2D.gd`, and JS.
   - Exact 3-harmonic wave constants across shader, Godot terrain/unit scripts, and JS.
   - `sprite_stack_fast.gdshader` `water_reflection_pass` dry-land clip and ascending `z_out` scan.
   - `VERSION` == `package.json["version"]` parity (no hardcoded version race).
   - Protected counts: 22 CLI subcommands, 20 `/api/v2/*` routes, 22 JS files (0 `three.js`),
     16 `skills/**/*.md` files, 5 `SKILL.md <= 140` lines, `LLM_CONTRACT.md == 143 <= 144`,
     0 `res://` in `voxel_path_b/*.gd`, 0 SDK `class_name` annotations in `template_2d/*.gd`,
     `voxelstack-shell-v282` cache consistency in `frontend/sw.js` with 0 stale `v279`.

Run:
    python3 -W error::ResourceWarning -m unittest tests.test_v164_water_buoyancy_wakes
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
from engine.tileset_exporter import VST2D_WATER_KEYS, validate_vst2d_water

EXPORTS_DIR = REPO_ROOT / "exports"
FRONTEND_DIR = REPO_ROOT / "frontend"
SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
CANVAS2D_EXPORT_ENDPOINT = "/api/v2/maps/export-canvas2d"

EXPECTED_WATER_DEFAULTS: dict[str, Any] = {
    "enhanced": False,
    "layers_mask": 63,
    "quantize_levels": 8.0,
    "caustics_strength": 0.32,
    "ripple_strength": 0.55,
    "shore_foam_rings": 3.0,
    "bed_refraction_strength": 0.45,
    "wave_amp": 0.45,
    "trail_budget": 64,
}


def _strip_gd_comments(text: str) -> str:
    return "\n".join(line.split("#", 1)[0] for line in text.splitlines())


def _extract_js_default_water_keys(js_text: str) -> set[str]:
    m = re.search(
        r"export\s+const\s+DEFAULT_WATER_STATE\s*=\s*Object\.freeze\(\{([\s\S]*?)\}\);",
        js_text,
    )
    if not m:
        raise AssertionError("DEFAULT_WATER_STATE not found in track_b_editor_gl.js")
    return set(re.findall(r"^\s*([a-z_][a-z0-9_]*)\s*:", m.group(1), flags=re.MULTILINE))


def _extract_gd_water_keys(gd_text: str) -> set[str]:
    m = re.search(
        r"const\s+WATER_STATE_KEYS\s*:\s*PackedStringArray\s*=\s*\[([\s\S]*?)\]",
        gd_text,
    )
    if not m:
        raise AssertionError("WATER_STATE_KEYS not found in VoxelTerrainCanvas2D.gd")
    return set(re.findall(r'"([a-z_][a-z0-9_]*)"', m.group(1)))


class TestValidateVst2dWater(unittest.TestCase):
    """Strict unit tests and negative controls for `validate_vst2d_water`."""

    def test_defaults_on_empty_dict(self) -> None:
        out = validate_vst2d_water({})
        self.assertEqual(set(out.keys()), set(EXPECTED_WATER_DEFAULTS.keys()))
        self.assertEqual(len(out), 9)
        self.assertEqual(out, EXPECTED_WATER_DEFAULTS)
        self.assertIsInstance(out["enhanced"], bool)
        self.assertIs(type(out["layers_mask"]), int)
        self.assertIs(type(out["trail_budget"]), int)
        for key in (
            "quantize_levels",
            "caustics_strength",
            "ripple_strength",
            "shore_foam_rings",
            "bed_refraction_strength",
            "wave_amp",
        ):
            self.assertIs(type(out[key]), float, f"{key} should be float")

    def test_valid_min_and_max_boundaries(self) -> None:
        low = {
            "enhanced": False,
            "layers_mask": 0,
            "quantize_levels": 0.0,
            "caustics_strength": 0.0,
            "ripple_strength": 0.0,
            "shore_foam_rings": 0.0,
            "bed_refraction_strength": 0.0,
            "wave_amp": 0.0,
            "trail_budget": 20,
        }
        high = {
            "enhanced": True,
            "layers_mask": 63,
            "quantize_levels": 16.0,
            "caustics_strength": 1.0,
            "ripple_strength": 1.0,
            "shore_foam_rings": 6.0,
            "bed_refraction_strength": 1.0,
            "wave_amp": 3.0,
            "trail_budget": 128,
        }
        self.assertEqual(validate_vst2d_water(low), low)
        self.assertEqual(validate_vst2d_water(high), high)

    def test_int_to_float_coercion(self) -> None:
        out = validate_vst2d_water(
            {
                "quantize_levels": 4,
                "caustics_strength": 1,
                "ripple_strength": 0,
                "shore_foam_rings": 3,
                "bed_refraction_strength": 1,
                "wave_amp": 2,
            }
        )
        for key, expected in (
            ("quantize_levels", 4.0),
            ("caustics_strength", 1.0),
            ("ripple_strength", 0.0),
            ("shore_foam_rings", 3.0),
            ("bed_refraction_strength", 1.0),
            ("wave_amp", 2.0),
        ):
            self.assertIs(type(out[key]), float, f"{key} should coerce int -> float")
            self.assertEqual(out[key], expected)

    def test_rejects_non_dict(self) -> None:
        for bad in ([], ["water"], "water", 42, 3.14, True, False, None):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_water(bad)

    def test_rejects_unknown_keys(self) -> None:
        for bad in ({"unknown": 1}, {"enhanced": True, "extra_flag": False}, {"layer_mask": 63}):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_water(bad)

    def test_rejects_bool_as_int_and_int_as_bool(self) -> None:
        cases = (
            {"layers_mask": True},
            {"layers_mask": False},
            {"trail_budget": True},
            {"trail_budget": False},
            {"wave_amp": True},
            {"quantize_levels": False},
            {"enhanced": 1},
            {"enhanced": 0},
            {"enhanced": "true"},
        )
        for bad in cases:
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    validate_vst2d_water(bad)

    def test_rejects_non_finite_floats(self) -> None:
        float_fields = (
            "quantize_levels",
            "caustics_strength",
            "ripple_strength",
            "shore_foam_rings",
            "bed_refraction_strength",
            "wave_amp",
        )
        for field in float_fields:
            for val in (math.nan, math.inf, -math.inf):
                with self.subTest(field=field, val=val):
                    with self.assertRaises(ValueError):
                        validate_vst2d_water({field: val})

    def test_rejects_out_of_range_values_every_field(self) -> None:
        cases = (
            ("layers_mask", -1),
            ("layers_mask", 64),
            ("layers_mask", 1.5),
            ("quantize_levels", -0.1),
            ("quantize_levels", 16.1),
            ("caustics_strength", -0.1),
            ("caustics_strength", 1.1),
            ("ripple_strength", -0.1),
            ("ripple_strength", 1.1),
            ("shore_foam_rings", -0.1),
            ("shore_foam_rings", 6.1),
            ("bed_refraction_strength", -0.1),
            ("bed_refraction_strength", 1.1),
            ("wave_amp", -0.1),
            ("wave_amp", 3.1),
            ("trail_budget", 19),
            ("trail_budget", 129),
            ("trail_budget", 64.5),
        )
        for field, val in cases:
            with self.subTest(field=field, val=val):
                with self.assertRaises(ValueError):
                    validate_vst2d_water({field: val})


class TestCanvas2DWaterApiEndpoint(unittest.IsolatedAsyncioTestCase):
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

    async def test_valid_water_preserved_and_absent_water_not_injected(self) -> None:
        custom_water = {
            "enhanced": True,
            "layers_mask": 47,
            "quantize_levels": 5.0,
            "caustics_strength": 0.4,
            "ripple_strength": 0.65,
            "shore_foam_rings": 4.0,
            "bed_refraction_strength": 0.5,
            "wave_amp": 0.75,
            "trail_budget": 96,
        }
        transport = httpx.ASGITransport(app=server.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:8765") as client:
            r_valid = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                json={"map_path": SAMPLE_MAP_REL, "state": {"water": custom_water}},
            )
            self.assertEqual(r_valid.status_code, 200, r_valid.text)
            body_valid = r_valid.json()
            self.assertTrue(body_valid.get("ok"))
            self.assertEqual(body_valid["state_json"].get("water"), custom_water)

            zip_resp = await client.get(body_valid["zip_url"])
            self.assertEqual(zip_resp.status_code, 200)
            with zipfile.ZipFile(io.BytesIO(zip_resp.content), "r") as zf:
                state_in_zip = json.loads(
                    zf.read("skirmish_valley_state.vst2d.json").decode("utf-8")
                )
            self.assertEqual(state_in_zip.get("water"), custom_water)

            r_omitted = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                json={"map_path": SAMPLE_MAP_REL, "state": {}},
            )
            self.assertEqual(r_omitted.status_code, 200, r_omitted.text)
            body_omitted = r_omitted.json()
            self.assertTrue(body_omitted.get("ok"))
            self.assertNotIn("water", body_omitted["state_json"])

    async def test_invalid_water_rejected_http_400(self) -> None:
        bad_payloads = (
            ("unknown_key", {"map_path": SAMPLE_MAP_REL, "state": {"water": {"bogus": 1}}}),
            ("trail_budget_oob", {"map_path": SAMPLE_MAP_REL, "state": {"water": {"trail_budget": 5}}}),
            ("bool_as_int", {"map_path": SAMPLE_MAP_REL, "state": {"water": {"layers_mask": True}}}),
            ("bool_as_trail", {"map_path": SAMPLE_MAP_REL, "state": {"water": {"trail_budget": False}}}),
            ("int_as_bool", {"map_path": SAMPLE_MAP_REL, "state": {"water": {"enhanced": 1}}}),
        )
        transport = httpx.ASGITransport(app=server.app)
        async with httpx.AsyncClient(transport=transport, base_url="http://127.0.0.1:8765") as client:
            for label, payload in bad_payloads:
                with self.subTest(case=label):
                    resp = await client.post(CANVAS2D_EXPORT_ENDPOINT, json=payload)
                    self.assertEqual(resp.status_code, 400, f"{label}: {resp.text}")

            raw_nan = (
                '{"map_path": "' + SAMPLE_MAP_REL + '", "state": {"water": {"wave_amp": NaN}}}'
            )
            resp_nan = await client.post(
                CANVAS2D_EXPORT_ENDPOINT,
                content=raw_nan.encode("utf-8"),
                headers={"content-type": "application/json"},
            )
            self.assertEqual(resp_nan.status_code, 400, f"raw_nan: {resp_nan.text}")


class TestCrossStackContractsAndEcosystem(unittest.TestCase):
    """Cross-language parity and protected ecosystem invariants."""

    def test_water_keys_exact_9_parity(self) -> None:
        py_keys = set(VST2D_WATER_KEYS)
        gd_text = (REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd").read_text(encoding="utf-8")
        js_text = (REPO_ROOT / "frontend" / "modules" / "track_b_editor_gl.js").read_text(encoding="utf-8")
        gd_keys = _extract_gd_water_keys(gd_text)
        js_keys = _extract_js_default_water_keys(js_text)
        self.assertEqual(len(py_keys), 9)
        self.assertEqual(py_keys, set(EXPECTED_WATER_DEFAULTS.keys()))
        self.assertEqual(gd_keys, py_keys)
        self.assertEqual(js_keys, py_keys)

    def test_wave_3_harmonic_constants_parity(self) -> None:
        constants = ("0.095", "0.055", "1.65", "0.52", "0.31", "0.17")
        targets = (
            REPO_ROOT / "adapters" / "godot" / "voxel_terrain_canvas2d.gdshader",
            REPO_ROOT / "adapters" / "godot" / "VoxelTerrainCanvas2D.gd",
            REPO_ROOT / "adapters" / "godot" / "SpriteStack2D.gd",
            REPO_ROOT / "frontend" / "modules" / "track_b_editor_gl.js",
        )
        for path in targets:
            text = path.read_text(encoding="utf-8")
            for const in constants:
                with self.subTest(file=path.name, const=const):
                    self.assertIn(const, text, f"Missing wave constant {const} in {path}")

    def test_sprite_stack_fast_reflection_contracts(self) -> None:
        shader = (REPO_ROOT / "adapters" / "godot" / "sprite_stack_fast.gdshader").read_text(
            encoding="utf-8"
        )
        self.assertIn("water_reflection_pass", shader)
        self.assertIn("hw_surf.y < 0.5 || hw_surf.x >= terrain_water_level_z", shader)
        refl_idx = shader.find("if (is_refl_pass)")
        self.assertGreaterEqual(refl_idx, 0, "Missing is_refl_pass reflection branch")
        refl_block = shader[refl_idx : refl_idx + 5000]
        self.assertIn("int z_out = loop_lo;", refl_block)
        self.assertIn("while (z_out <= loop_hi", refl_block)
        self.assertIn("z_out +=", refl_block)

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
        self.assertNotIn("v279", sw_text)
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if fp.is_file() and fp.suffix in {".js", ".html", ".css", ".webmanifest"}:
                txt = fp.read_text(encoding="utf-8")
                self.assertNotIn("v279", txt, f"Stale v279 in {fp}")
                self.assertNotIn("?v=279", txt, f"Stale ?v=279 in {fp}")


if __name__ == "__main__":
    unittest.main()
