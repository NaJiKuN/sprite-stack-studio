"""Unit tests for VoxelStack Studio v1.5.6 Batch P1 Python pipeline changes."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import cli
from engine import ply_dsl, roster_builder

REQUIRED_HINT_CODES = (
    "FLOATING_PIVOT",
    "GROUND_Z_DETACHED",
    "SIBLING_REST_OVERLAP",
    "THIN_RUN",
    "FLOATING_COMPONENT",
    "LOW_TEAM_MASK",
    "ATLAS_CLIPPING",
    "BAKED_SHADOW",
    "LOW_OKLAB_L_SPAN",
    "FLAT_CUTOUT",
    "LOW_ANGLE_GAP",
    "PLY_ERROR",
    "CSG_ERROR",
)


def _valid_ply_building(asset_id: str, *, include_team: bool = True) -> dict:
    roof = "TTTT" if include_team else "####"
    return {
        "schema": "vsply/1",
        "asset_id": asset_id,
        "role": "building",
        "parts": [
            {
                "id": "base",
                "parent_id": None,
                "attach_xyz": [0, 0, 0],
                "layers": [
                    {"op": "ascii_grid", "grid": ["####", "####", "####", "####"], "extrude": 3},
                    {"op": "ascii_grid", "grid": [roof, roof, roof, roof], "extrude": 2},
                ],
            }
        ],
    }


def _broken_multipart_ply(asset_id: str) -> dict:
    return {
        "schema": "vsply/1",
        "asset_id": asset_id,
        "role": "building",
        "parts": [
            {
                "id": "hull",
                "parent_id": None,
                "attach_xyz": [0, 0, 4],
                "layers": [
                    {"op": "ascii_grid", "grid": ["####", "####", "####", "####"], "extrude": 4},
                    {"op": "ascii_grid", "grid": ["TTTT", "TTTT", "TTTT", "TTTT"], "extrude": 1},
                ],
            },
            {
                "id": "pod",
                "parent_id": "hull",
                "attach_xyz": [12, 0, 2],
                "layers": [
                    {"op": "ascii_grid", "grid": ["####", "####", "####", "####"], "extrude": 3},
                ],
            },
            {
                "id": "sib_a",
                "parent_id": "hull",
                "attach_xyz": [0, 0, 4],
                "layers": [
                    {"op": "ascii_grid", "grid": ["######"] * 6, "extrude": 4},
                ],
            },
            {
                "id": "sib_b",
                "parent_id": "hull",
                "attach_xyz": [0, 0, 4],
                "layers": [
                    {"op": "ascii_grid", "grid": ["######"] * 6, "extrude": 4},
                ],
            },
        ],
    }


class TestV156P1Pipeline(unittest.TestCase):
    def test_repair_hints_table_and_ply_diagnostics(self) -> None:
        self.assertIs(roster_builder.REPAIR_HINTS, ply_dsl.REPAIR_HINTS)
        for code in REQUIRED_HINT_CODES:
            hint = roster_builder.REPAIR_HINTS.get(code)
            self.assertIsInstance(hint, str, f"Missing REPAIR_HINTS['{code}']")
            self.assertTrue(len(hint.strip()) > 10)

        # attach_repair_hints fills missing hints without overwriting explicit ones
        sample = [
            {"code": "THIN_RUN", "message": "thin"},
            {"code": "CUSTOM", "message": "custom", "repair_hint": "Keep me"},
        ]
        roster_builder.attach_repair_hints(sample)
        self.assertEqual(sample[0]["repair_hint"], ply_dsl.REPAIR_HINTS["THIN_RUN"])
        self.assertEqual(sample[1]["repair_hint"], "Keep me")

        # ply_validate attaches repair_hint to every diagnostic
        bad = {"schema": "bad/0", "parts": [{"id": "a", "layers": [{"op": "bogus"}]}]}
        val = ply_dsl.ply_validate(bad)
        self.assertFalse(val["ok"])
        self.assertTrue(val["diagnostics"])
        for d in val["diagnostics"]:
            self.assertTrue(isinstance(d.get("repair_hint"), str) and d["repair_hint"].strip())

    def test_roster_builder_compiles_vsply_aliases_and_low_team_hint(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_p1_roster_") as td:
            root = Path(td)
            (root / "u_vsply.json").write_text(json.dumps(_valid_ply_building("u_vsply")), encoding="utf-8")
            (root / "u_ply.json").write_text(json.dumps(_valid_ply_building("u_ply")), encoding="utf-8")
            (root / "u_auto.json").write_text(json.dumps(_valid_ply_building("u_auto", include_team=False)), encoding="utf-8")

            manifest = {
                "schema": "vsroster/1",
                "factions": [
                    {"id": "vanguard", "team_color": "#3dadea"},
                    {"id": "synapse", "team_color": "#eb4738"},
                ],
                "units": [
                    {"asset_id": "u_vsply", "faction": "vanguard", "role": "building", "tier": 1, "source_type": "vsply/1", "source": "u_vsply.json", "is_static_building": True},
                    {"asset_id": "u_ply", "faction": "synapse", "role": "building", "tier": 1, "source_type": "ply", "source": "u_ply.json", "is_static_building": True},
                    {"asset_id": "u_auto", "faction": "vanguard", "role": "building", "tier": 1, "source_type": "csg", "source": "u_auto.json", "is_static_building": True},
                ],
            }
            mpath = root / "roster.vsroster.json"
            mpath.write_text(json.dumps(manifest), encoding="utf-8")
            out_dir = root / "out"

            report = roster_builder.build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(report["ok"])  # u_auto lacks team mask
            self.assertEqual(report["unit_count"], 3)
            for aid in ("u_vsply", "u_ply", "u_auto"):
                self.assertTrue((out_dir / f"{aid}.vsvox").is_file())
                self.assertTrue((out_dir / f"{aid}.vsvox.json").is_file())

            by_id = {u["asset_id"]: u for u in report["units"]}
            self.assertTrue(by_id["u_vsply"]["validation_ok"])
            self.assertTrue(by_id["u_ply"]["validation_ok"])
            self.assertFalse(by_id["u_auto"]["validation_ok"])
            auto_diags = {d["code"]: d for d in by_id["u_auto"]["diagnostics"]}
            self.assertIn("LOW_TEAM_MASK", auto_diags)
            self.assertEqual(auto_diags["LOW_TEAM_MASK"]["repair_hint"], roster_builder.REPAIR_HINTS["LOW_TEAM_MASK"])

            # Direct validate_vsvox_file preserves errors/warnings list[str] & adds repair_hint
            v_ok = roster_builder.validate_vsvox_file(out_dir / "u_vsply.vsvox", role="building")
            self.assertTrue(v_ok["ok"])
            for d in v_ok["diagnostics"]:
                self.assertTrue(d.get("repair_hint"))

    def test_validate_and_author_check_emit_repair_hints_under_40_lines(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_p1_ac_") as td:
            root = Path(td)
            spec_p = root / "broken.json"
            spec_p.write_text(json.dumps(_broken_multipart_ply("broken_bldg")), encoding="utf-8")
            out_dir = root / "ac_out"

            proc = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "author-check", str(spec_p), "--out", str(out_dir), "--role", "building"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=f"stdout={proc.stdout}\nstderr={proc.stderr}")
            lines = proc.stdout.strip().splitlines()
            self.assertLessEqual(len(lines), 40, f"author-check exceeded 40 lines: {len(lines)}")
            data = json.loads(proc.stdout)
            self.assertIn("repair_hints", data)
            self.assertTrue(len(data["repair_hints"]) >= 1)
            self.assertTrue(len(data["repair_hints"]) <= 3)
            self.assertTrue(any(c in data["diag_codes"] for c in ("FLOATING_PIVOT", "GROUND_Z_DETACHED", "SIBLING_REST_OVERLAP")))

            # Also run author-check directly on the built multi-part .vsvox
            vs_path = Path(data["vsvox"])
            proc_vs = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "author-check", str(vs_path), "--out", str(root / "ac_vs"), "--role", "building"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_vs.returncode, 0, msg=f"stdout={proc_vs.stdout}\nstderr={proc_vs.stderr}")
            vs_lines = proc_vs.stdout.strip().splitlines()
            self.assertLessEqual(len(vs_lines), 40, f"author-check(.vsvox) exceeded 40 lines: {len(vs_lines)}")
            vs_data = json.loads(proc_vs.stdout)
            self.assertEqual(vs_data["baked_mode"], "vsvox_ndotl")
            self.assertTrue(len(vs_data["repair_hints"]) >= 1)

            vr = roster_builder.validate_vsvox_file(vs_path, role="building")
            self.assertTrue(vr["ok"])
            self.assertEqual(vr["errors"], [])
            for d in vr["diagnostics"]:
                self.assertIn("repair_hint", d)
                self.assertTrue(d["repair_hint"].strip())

    def test_install_sdk_with_template_copies_match_manifests(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_p1_sdk_") as td:
            fake_root = Path(td) / "studio"
            sdk_dir = fake_root / "adapters" / "godot" / "voxel_path_b"
            tpl_dir = fake_root / "adapters" / "godot" / "rts_template"
            assets_dir = fake_root / "adapters" / "godot" / "vertical_slice" / "assets"
            mm_dir = assets_dir / "match_manifests"
            for d in (sdk_dir, tpl_dir, mm_dir):
                d.mkdir(parents=True, exist_ok=True)
            (sdk_dir / "LLM_CONTRACT.md").write_text("# contract\n", encoding="utf-8")
            (tpl_dir / "RtsGameRoot.gd").write_text("extends Node\n", encoding="utf-8")
            (assets_dir / "unit.vsvox").write_bytes(b"VSVX")
            (mm_dir / "vanguard.json").write_text('{"schema":"vsmatchmanifest/1"}', encoding="utf-8")
            (mm_dir / "shared.json").write_text('{"schema":"vsmatchmanifest/1"}', encoding="utf-8")

            target_sdk = Path(td) / "game" / "addons" / "voxel_path_b"
            with mock.patch.object(cli, "STUDIO_ROOT", fake_root):
                rc = cli._run_install_sdk(["--out", str(target_sdk), "--with-template"])
            self.assertEqual(rc, 0)
            dst_mm = Path(td) / "game" / "assets" / "match_manifests"
            self.assertTrue((dst_mm / "vanguard.json").is_file())
            self.assertTrue((dst_mm / "shared.json").is_file())
            self.assertTrue((Path(td) / "game" / "assets" / "unit.vsvox").is_file())


if __name__ == "__main__":
    unittest.main()
