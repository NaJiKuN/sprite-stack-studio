"""v1.6.6 Universal 2D Motion Library, Path A Metadata & Ecosystem Contract Tests.

Covers:
1. `engine.types.MotionSpec` (`"scan_pause"` & `"piston"`):
   - Round-trip serialization (`motion_spec_from_dict` / `motion_spec_to_dict`).
   - Bounds clamping (`pause_sec` in `[0.0, 30.0]`, `stroke_px` in `[0.0, 64.0]`).
   - NaN / Inf / -Inf / bool / non-numeric rejection (clean fallback to defaults `0.6` / `4.0`).
   - Legacy omission (`pause_sec` / `stroke_px` omitted on `"static"`, `"spin"`, `"sweep"`,
     and cross-mode field omitted between `"scan_pause"` and `"piston"`).
2. `engine.spritesheet_exporter.export_vsvox_to_path_a()`:
   - Embeds sidecar `motion_meta.ground_speed` in `metadata.json` when present & non-empty.
   - Omits `"ground_speed"` when sidecar is absent or `ground_speed` is empty `{}`.
3. SDK installation & bundle export copying:
   - `cli.py install-sdk --clean --with-2d-template` copies `SpriteStackMotion2D.gd` into
     `addons/sprite_stack_2d/` and NOT into `addons/voxel_path_b/`.
   - `engine.exporter.export_asset_bundle(..., export_format="dual", include_godot_adapter=True)`
     and `export_vsvox_to_path_a(..., include_godot_adapter=True)` copy `SpriteStackMotion2D.gd`
     into `godot/SpriteStackMotion2D.gd` and NOT into `godot/voxel_path_b/`.
4. Ecosystem, attribution, gate registration & frozen boundary guards:
   - Exact `22` `cli.py` subcommands.
   - Exact `20` `/api/v2/*` routes.
   - Exact `22` JS files across `frontend/*.js`, `frontend/modules/*.js`, `runtime/*.js` (`0` `three.js`).
   - Exact `16` `.md` files under `skills/` with all 5 `SKILL.md <= 140` lines.
   - `adapters/godot/voxel_path_b/LLM_CONTRACT.md <= 144` lines (`== 143`).
   - `0` `res://` in `adapters/godot/SpriteStackMotion2D.gd` (and `voxel_path_b/*.gd`).
   - `0` SDK `class_name` annotations in `adapters/godot/template_2d/*.gd`.
   - `v282` SW cache / `?v=282` across `frontend/sw.js` & `frontend/index.html` (`0` stale `v281` / `?v=281`).
   - MIT attribution headers present in BOTH `adapters/godot/SpriteStackMotion2D.gd` and
     `runtime/sprite_stack_runtime.js`.
   - `G32` registered in `adapters/godot/vertical_slice/tests/verify_vertical_slice.gd` and
     `adapters/godot/vertical_slice/tests/verify_g32_v166.gd` exists.
   - `VERSION == package.json["version"] == .claude-plugin/plugin.json["version"] ==
     .claude-plugin/marketplace.json` (`metadata.version` & `plugins[0].version`) and `>= (1, 6, 6)`.

Run:
    python3 -W error::ResourceWarning -m unittest tests.test_v166_motion_library
"""

from __future__ import annotations

import json
import math
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

import numpy as np

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.exporter import export_asset_bundle
from engine.spritesheet_exporter import export_vsvox_to_path_a
from engine.types import (
    BakedPart,
    MotionSpec,
    ViewBundle,
    motion_spec_from_dict,
    motion_spec_to_dict,
)

CLI_PY = REPO_ROOT / "cli.py"
FRONTEND_DIR = REPO_ROOT / "frontend"
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
MOTION_GD_PATH = REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd"
RUNTIME_JS_PATH = REPO_ROOT / "runtime" / "sprite_stack_runtime.js"
VERIFY_VS_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd"
VERIFY_G32_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_g32_v166.gd"

EXPECTED_MIT_REPOS = (
    "Xerako/2DSecondOrderDynamics",
    "loktar00/sprite-stack-animation",
    "loktar00/sprite-stack-engine",
    "n00begon/godot-2d-tank-tracks",
    "vi4hu/godot-procedural-recoil",
    "paperjack93/GodotNothkeBlur",
    "AryanRajMaurya/fighter-fly",
    "bzdghf/godot-spider",
    "GDQuest/godot-visual-effects",
)


def _strip_gd_comments(text: str) -> str:
    return "\n".join(line.split("#", 1)[0] for line in text.splitlines())


def _make_minimal_dual_bundle_inputs() -> tuple[list[BakedPart], ViewBundle]:
    blank = np.zeros((4, 4, 4), dtype=np.uint8)
    blank[1:3, 1:3, 3] = 255
    color = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    color[:, 1:3, 1:3, 0] = 200
    color[:, 1:3, 1:3, 1] = 120
    color[:, 1:3, 1:3, 2] = 60
    color[:, 1:3, 1:3, 3] = 255
    normal = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    normal[:, :, :, 2] = 255
    normal[:, :, :, 3] = 255
    emissive = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    team = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    ao = np.ones((2, 4, 4), dtype=np.float32)
    part = BakedPart(
        id="base_hull",
        name="Hull",
        motion_type="static",
        color=color,
        normal=normal,
        emissive=emissive,
        team_mask=team,
        ao=ao,
        tight_box_xy=(0, 0, 4, 4),
        z_start=0,
        z_end=2,
        pivot_xy=(2.0, 2.0),
        attach_offset_xy=(0.0, 0.0),
        z_offset=0,
        grid_size=(4, 4),
    )
    vb = ViewBundle(
        views=[blank.copy(), blank.copy(), blank.copy(), blank.copy()],
        W=4,
        D=4,
        H=4,
        orig_W=4,
        orig_D=4,
        orig_H=4,
        scale_used=1.0,
        had_bg=False,
        raw_bboxes=[(1, 1, 3, 3)] * 4,
    )
    return [part], vb


class TestMotionSpecV166(unittest.TestCase):
    """MotionSpec scan_pause & piston serialization, clamping, fallback rejection, and legacy omission."""

    def test_scan_pause_round_trip_and_clamping(self) -> None:
        raw = {
            "mode": "scan_pause",
            "axis": "z",
            "direction": -1,
            "speed_deg_s": 90.0,
            "sweep_deg": 45.0,
            "frame_count": 1,
            "symmetry_period": 360,
            "pause_sec": 1.75,
        }
        spec = motion_spec_from_dict(raw)
        self.assertIsInstance(spec, MotionSpec)
        self.assertEqual(spec.mode, "scan_pause")
        self.assertEqual(spec.direction, -1)
        self.assertEqual(spec.pause_sec, 1.75)

        out = motion_spec_to_dict(spec)
        self.assertEqual(out["mode"], "scan_pause")
        self.assertEqual(out["pause_sec"], 1.75)
        self.assertNotIn("stroke_px", out)

        # Round-trip from serialized dict
        self.assertEqual(motion_spec_to_dict(motion_spec_from_dict(out)), out)

        # Defaults & clamping [0.0, 30.0]
        self.assertEqual(motion_spec_from_dict({"mode": "scan_pause"}).pause_sec, 0.6)
        self.assertEqual(motion_spec_from_dict({"mode": "scan_pause", "pause_sec": -2.5}).pause_sec, 0.0)
        self.assertEqual(motion_spec_from_dict({"mode": "scan_pause", "pause_sec": 99.0}).pause_sec, 30.0)
        self.assertEqual(motion_spec_from_dict({"mode": "scan_pause", "pause_sec": 0}).pause_sec, 0.0)
        self.assertEqual(motion_spec_from_dict({"mode": "scan_pause", "pause_sec": 30}).pause_sec, 30.0)

    def test_piston_round_trip_and_clamping(self) -> None:
        raw = {
            "mode": "piston",
            "axis": "z",
            "direction": 1,
            "speed_deg_s": 180.0,
            "sweep_deg": 0.0,
            "frame_count": 1,
            "symmetry_period": 360,
            "stroke_px": 7.5,
        }
        spec = motion_spec_from_dict(raw)
        self.assertEqual(spec.mode, "piston")
        self.assertEqual(spec.stroke_px, 7.5)

        out = motion_spec_to_dict(spec)
        self.assertEqual(out["mode"], "piston")
        self.assertEqual(out["stroke_px"], 7.5)
        self.assertNotIn("pause_sec", out)

        self.assertEqual(motion_spec_to_dict(motion_spec_from_dict(out)), out)

        # Defaults & clamping [0.0, 64.0]
        self.assertEqual(motion_spec_from_dict({"mode": "piston"}).stroke_px, 4.0)
        self.assertEqual(motion_spec_from_dict({"mode": "piston", "stroke_px": -5.0}).stroke_px, 0.0)
        self.assertEqual(motion_spec_from_dict({"mode": "piston", "stroke_px": 128.0}).stroke_px, 64.0)
        self.assertEqual(motion_spec_from_dict({"mode": "piston", "stroke_px": 0}).stroke_px, 0.0)
        self.assertEqual(motion_spec_from_dict({"mode": "piston", "stroke_px": 64}).stroke_px, 64.0)

    def test_nan_inf_bool_and_invalid_values_rejected_to_defaults(self) -> None:
        bad_vals = (math.nan, math.inf, -math.inf, True, False, "invalid", None, [1.0], {"v": 1})
        for bad in bad_vals:
            with self.subTest(field="pause_sec", bad=bad):
                spec = motion_spec_from_dict({"mode": "scan_pause", "pause_sec": bad})
                self.assertTrue(math.isfinite(spec.pause_sec))
                self.assertEqual(spec.pause_sec, 0.6)
            with self.subTest(field="stroke_px", bad=bad):
                spec = motion_spec_from_dict({"mode": "piston", "stroke_px": bad})
                self.assertTrue(math.isfinite(spec.stroke_px))
                self.assertEqual(spec.stroke_px, 4.0)

        # Unknown mode falls back to legacy default
        unknown = motion_spec_from_dict({"mode": "teleports"}, legacy_motion_type="rotor")
        self.assertEqual(unknown.mode, "spin")

    def test_legacy_modes_omit_v166_fields(self) -> None:
        for mode in ("static", "spin", "sweep"):
            with self.subTest(mode=mode):
                out = motion_spec_to_dict(
                    {
                        "mode": mode,
                        "axis": "z",
                        "direction": 1,
                        "speed_deg_s": 45.0,
                        "sweep_deg": 60.0,
                        "frame_count": 1,
                        "symmetry_period": 360,
                        "pause_sec": 2.5,
                        "stroke_px": 9.0,
                    }
                )
                self.assertEqual(out["mode"], mode)
                self.assertNotIn("pause_sec", out)
                self.assertNotIn("stroke_px", out)
                self.assertEqual(
                    set(out.keys()),
                    {
                        "mode",
                        "axis",
                        "direction",
                        "speed_deg_s",
                        "sweep_deg",
                        "frame_count",
                        "symmetry_period",
                    },
                )


class TestGroundSpeedAndSdkPackaging(unittest.TestCase):
    """Path A sidecar ground_speed metadata & SpriteStackMotion2D.gd copy destinations."""

    def test_path_a_sidecar_ground_speed_embed_and_omit(self) -> None:
        src_vsvox = ASSETS_DIR / "grizzly_v2.vsvox"
        self.assertTrue(src_vsvox.is_file(), f"Missing fixture {src_vsvox}")

        with tempfile.TemporaryDirectory(prefix="vs_v166_gs_") as td:
            root = pathlib.Path(td)

            # 1) Sidecar absent -> ground_speed omitted
            vp_absent = root / "absent.vsvox"
            shutil.copy2(src_vsvox, vp_absent)
            out_absent = root / "out_absent"
            meta_absent = export_vsvox_to_path_a(vp_absent, out_absent)
            disk_absent = json.loads((out_absent / "metadata.json").read_text(encoding="utf-8"))
            self.assertNotIn("ground_speed", meta_absent)
            self.assertNotIn("ground_speed", disk_absent)

            # 2) Sidecar present with empty ground_speed -> omitted
            vp_empty = root / "empty.vsvox"
            shutil.copy2(src_vsvox, vp_empty)
            (root / "empty.vsvox.json").write_text(
                json.dumps({"motion_meta": {"ground_speed": {}}}),
                encoding="utf-8",
            )
            out_empty = root / "out_empty"
            meta_empty = export_vsvox_to_path_a(vp_empty, out_empty)
            disk_empty = json.loads((out_empty / "metadata.json").read_text(encoding="utf-8"))
            self.assertNotIn("ground_speed", meta_empty)
            self.assertNotIn("ground_speed", disk_empty)

            # 3) Sidecar present with non-empty ground_speed -> embedded verbatim
            expected_gs = {
                "walk": {"ground_speed_vox_s": 22.5, "stride_vox": 15.0},
                "run": {"ground_speed_vox_s": 44.0, "stride_vox": 22.0},
            }
            vp_present = root / "present.vsvox"
            shutil.copy2(src_vsvox, vp_present)
            (root / "present.vsvox.json").write_text(
                json.dumps({"motion_meta": {"ground_speed": expected_gs}}),
                encoding="utf-8",
            )
            out_present = root / "out_present"
            meta_present = export_vsvox_to_path_a(vp_present, out_present)
            disk_present = json.loads((out_present / "metadata.json").read_text(encoding="utf-8"))
            self.assertEqual(meta_present.get("ground_speed"), expected_gs)
            self.assertEqual(disk_present.get("ground_speed"), expected_gs)

    def test_install_sdk_and_export_asset_bundle_copy_motion_gd_only_to_path_a(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_v166_sdk_") as td:
            root = pathlib.Path(td)
            sdk_out = root / "addons" / "voxel_path_b"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(CLI_PY),
                    "install-sdk",
                    "--out",
                    str(sdk_out),
                    "--clean",
                    "--with-2d-template",
                ],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)

            pa_dir = root / "addons" / "sprite_stack_2d"
            self.assertTrue((pa_dir / "SpriteStackMotion2D.gd").is_file())
            self.assertTrue((pa_dir / "SpriteStack2D.gd").is_file())
            self.assertFalse((sdk_out / "SpriteStackMotion2D.gd").exists())

            # export_vsvox_to_path_a(..., include_godot_adapter=True)
            pa_bundle = root / "pa_bundle"
            export_vsvox_to_path_a(
                ASSETS_DIR / "grizzly_v2.vsvox",
                pa_bundle,
                include_godot_adapter=True,
            )
            self.assertTrue((pa_bundle / "godot" / "SpriteStackMotion2D.gd").is_file())
            self.assertFalse((pa_bundle / "godot" / "voxel_path_b" / "SpriteStackMotion2D.gd").exists())

            # Direct export_asset_bundle(..., export_format="dual", include_godot_adapter=True)
            parts, vb = _make_minimal_dual_bundle_inputs()
            dual_bundle = root / "dual_bundle"
            export_asset_bundle(
                parts,
                vb,
                {"slice_count": 2},
                dual_bundle,
                "motion_smoke",
                include_runtime=False,
                include_godot_adapter=True,
                export_format="dual",
                precompute_df="off",
            )
            self.assertTrue((dual_bundle / "godot" / "SpriteStackMotion2D.gd").is_file())
            self.assertTrue((dual_bundle / "godot" / "voxel_path_b").is_dir())
            self.assertFalse((dual_bundle / "godot" / "voxel_path_b" / "SpriteStackMotion2D.gd").exists())


class TestV166EcosystemAndContracts(unittest.TestCase):
    """Protected ecosystem counts, cache version, MIT attributions, G32 registration, and version parity."""

    def test_protected_ecosystem_counts_and_boundaries(self) -> None:
        cli_text = CLI_PY.read_text(encoding="utf-8")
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
        self.assertEqual([p.name for p in js_files if "three" in p.name.lower()], [])

        skills_md = sorted((REPO_ROOT / "skills").rglob("*.md"))
        self.assertGreaterEqual(len(skills_md), 16, f"Expected >= 16 skills/**/*.md files, got {len(skills_md)}")
        skill_entries = sorted((REPO_ROOT / "skills").glob("*/SKILL.md"))
        self.assertGreaterEqual(len(skill_entries), 5, f"Expected >= 5 SKILL.md files, got {len(skill_entries)}")
        for sp in skill_entries:
            line_count = len(sp.read_text(encoding="utf-8").splitlines())
            self.assertLessEqual(line_count, 140, f"{sp} exceeds 140 lines ({line_count})")

        llm_contract = REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        llm_lines = len(llm_contract.read_text(encoding="utf-8").splitlines())
        self.assertEqual(llm_lines, 143, f"Expected LLM_CONTRACT.md == 143 lines, got {llm_lines}")
        self.assertLessEqual(llm_lines, 144)

        self.assertNotIn("res://", MOTION_GD_PATH.read_text(encoding="utf-8"))
        res_in_path_b = [
            p.name
            for p in sorted((REPO_ROOT / "adapters" / "godot" / "voxel_path_b").glob("*.gd"))
            if "res://" in p.read_text(encoding="utf-8")
        ]
        self.assertEqual(res_in_path_b, [])

        sdk_class_re = re.compile(
            r"\b(?:VoxelTerrainCanvas2D|SpriteStack2D|SpriteStackMotion2D|SpriteStackBatch2D|BuoyancyBody2D|VoxelWorldBatch3D|VoxelViewportRig|HeightMapTerrain)\b"
        )
        type_annot_re = re.compile(
            r"(?::\s*|\bas\s+|\bis\s+)(?:VoxelTerrainCanvas2D|SpriteStack2D|SpriteStackMotion2D|SpriteStackBatch2D|BuoyancyBody2D|VoxelWorldBatch3D|VoxelViewportRig|HeightMapTerrain)\b"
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

    def test_v282_cache_version_and_no_stale_v281(self) -> None:
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        index_text = (FRONTEND_DIR / "index.html").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v287";', sw_text)
        self.assertIn("?v=287", index_text)
        self.assertNotIn("?v=281", index_text)
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if fp.is_file() and fp.suffix in {".js", ".html", ".css", ".webmanifest"}:
                txt = fp.read_text(encoding="utf-8")
                self.assertNotIn("v281", txt, f"Stale v281 in {fp}")
                self.assertNotIn("?v=281", txt, f"Stale ?v=281 in {fp}")

    def test_mit_attributions_present_in_gd_and_js(self) -> None:
        gd_text = MOTION_GD_PATH.read_text(encoding="utf-8")
        js_text = RUNTIME_JS_PATH.read_text(encoding="utf-8")
        for label, text in (("SpriteStackMotion2D.gd", gd_text), ("sprite_stack_runtime.js", js_text)):
            self.assertIn("MIT-Licensed", text, f"Missing MIT attribution header in {label}")
            for repo in EXPECTED_MIT_REPOS:
                with self.subTest(file=label, repo=repo):
                    self.assertIn(repo, text, f"Missing attribution {repo} in {label}")

    def test_g32_registered_and_script_exists(self) -> None:
        self.assertTrue(VERIFY_G32_PATH.is_file(), f"Missing gate script {VERIFY_G32_PATH}")
        vs_text = VERIFY_VS_PATH.read_text(encoding="utf-8")
        self.assertIn("verify_g32_v166.gd", vs_text)
        self.assertIn("G32", vs_text)

    def test_version_parity_across_manifests_at_least_166(self) -> None:
        ver_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        mkt_meta_ver = mkt.get("metadata", {}).get("version")
        mkt_plugin_ver = mkt.get("plugins", [{}])[0].get("version")

        self.assertEqual(ver_txt, pkg.get("version"))
        self.assertEqual(ver_txt, plugin.get("version"))
        self.assertEqual(ver_txt, mkt_meta_ver)
        self.assertEqual(ver_txt, mkt_plugin_ver)
        parsed = tuple(int(x) for x in ver_txt.split("."))
        self.assertGreaterEqual(parsed, (1, 6, 6), f"Expected version >= 1.6.6, got {ver_txt}")


if __name__ == "__main__":
    unittest.main()
