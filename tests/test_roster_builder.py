"""Automated Verification Tests for Commit M3 — Batch Faction Roster Pipeline & Dual-Atlas LRU Calculator.

Run with:
    python3 -m unittest tests/test_roster_builder.py -v
"""

from __future__ import annotations

import json
import math
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from engine import roster_builder as rb
from engine import vsvox as engine_vsvox

REPO_ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"


def _make_4view_bunker_sheet(path: Path) -> None:
    """Synthesize a crisp 48x48x36 4-view orthographic bunker PNG (TOP|SIDE|FRONT|BACK) with team-colored stripe."""
    panel = 56
    px = np.zeros((panel, panel * 4, 4), dtype=np.uint8)
    # TOP quadrant: 48x48 solid concrete/steel roof with vivid blue team stripe (detected by ATC/default team hue)
    px[4:52, 4:52] = (118, 128, 138, 255)
    px[10:46, 20:36] = (30, 145, 250, 255)
    # SIDE, FRONT, BACK quadrants: 48 wide x 36 tall walls + roof turret cap
    for q in (1, 2, 3):
        x0 = q * panel + 4
        px[16:52, x0 : x0 + 48] = (118, 128, 138, 255)
        px[20:34, x0 + 14 : x0 + 34] = (30, 145, 250, 255)
    Image.fromarray(px, mode="RGBA").save(path)


def _make_csg_scout_spec(path: Path) -> None:
    spec = {
        "schema": "vscsg/1",
        "asset_id": "csg_scout",
        "canonical_dz": 1.0,
        "parts": [
            {
                "id": "scout-hull",
                "parent_id": None,
                "attach_xyz": [0, 0, 0],
                "ops": [
                    {"type": "box", "min": [-8, -10, 0], "max": [8, 10, 8], "color": "#586878", "material_id": 1},
                    {"type": "box", "min": [-5, -5, 8], "max": [5, 5, 11], "color": "#2890f0", "material_id": 1, "team": 1.0},
                ],
            }
        ],
        "sockets": [{"id": "muzzle_0", "parent_id": "scout-hull", "kind": "muzzle", "local_offset_px": [0.0, 10.0], "local_z_px": 9.0}],
    }
    path.write_text(json.dumps(spec, indent=2), encoding="utf-8")


def _make_slices_drone_strip(path: Path) -> None:
    """Synthesize a 16x16 x 8-slice PNG strip (128x16) with team color mask."""
    W, D, Z = 16, 16, 8
    arr = np.zeros((D, W * Z, 4), dtype=np.uint8)
    for z in range(Z):
        x0 = z * W
        arr[3:13, x0 + 3 : x0 + 13] = (95, 108, 122, 255)
        if z >= 5:
            arr[5:11, x0 + 5 : x0 + 11] = (40, 160, 255, 255)
    Image.fromarray(arr, mode="RGBA").save(path)


class TestRosterBuilderM3(unittest.TestCase):
    def test_exact_1to1_dual_atlas_unit_formulas(self) -> None:
        """Verify exact 1:1 parity with VoxelWorldBatch3D.gd, VoxelAtlasLRU.gd, and VsvoxLoader.gd on real assets."""
        # 1. power_factory_128: has_ext_chunks=False -> full [128,128,96] -> 256 imp tier (186x198, need=200>192)
        pf_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "power_factory_128.vsvox").read_bytes(), build_gpu_grids=False)
        pf_565 = rb.compute_asset_atlas_budget(
            pf_dec,
            unit_cfg={"is_static_building": True, "destructible_concurrent_clones": 4},
            elev_deg=42.8,
            sun_el_deg=56.5,
        )
        p0 = pf_565["parts"][0]
        self.assertFalse(p0["has_anim_frame_bounds"])
        self.assertEqual(p0["impostor"]["cell_w"], 186)
        self.assertEqual(p0["impostor"]["cell_h"], 198)
        self.assertEqual(p0["impostor"]["tier"], 256)
        self.assertEqual(p0["impostor"]["facings_steady"], 4)
        self.assertEqual(p0["impostor"]["facings_peak"], 384)
        self.assertEqual(p0["asset_copies"], 5)  # 1 intact + 4 clones
        self.assertEqual(p0["shadow"]["cell_w"], 249)
        self.assertEqual(p0["shadow"]["tier"], 256)
        self.assertEqual(pf_565["clipping_errors"], [])
        self.assertAlmostEqual(float(p0["shadow"]["min_safe_sun_el_deg"]), 54.30, delta=0.05)

        # Clipping guard at sun_el = 28° and 52° MUST fail (> 254 px) and report safe sun_el >= 54.30°
        for bad_el in (28.0, 52.0):
            pf_bad = rb.compute_asset_atlas_budget(pf_dec, unit_cfg={"is_static_building": True}, sun_el_deg=bad_el)
            self.assertEqual(len(pf_bad["clipping_errors"]), 1, f"Expected clipping error at sun_el={bad_el}")
            self.assertIn("54.30", pf_bad["clipping_errors"][0])

        # 2. mech_walker: mech-legs [16,17,16] p_fc=6 -> 16 imp / 32 shd facings; mech-torso [18,18,10] -> 48 imp / 48 shd
        mw_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "mech_walker.vsvox").read_bytes(), build_gpu_grids=False)
        mw_b = rb.compute_asset_atlas_budget(mw_dec, elev_deg=42.8, sun_el_deg=56.5)
        by_pid = {p["part_id"]: p for p in mw_b["parts"]}
        self.assertEqual(by_pid["mech-legs"]["impostor"]["facings_steady"], 16)
        self.assertEqual(by_pid["mech-legs"]["shadow"]["facings_steady"], 32)
        self.assertEqual(by_pid["mech-legs"]["impostor"]["frames_combat"], 6)
        self.assertEqual(by_pid["mech-legs"]["shadow"]["frames_combat"], 3)
        self.assertEqual(by_pid["mech-torso"]["impostor"]["facings_steady"], 48)
        self.assertEqual(by_pid["mech-torso"]["shadow"]["facings_steady"], 48)

        # 3. trooper: per-clip shadow stride -> 8 active combat shadow frames, 12 total with die
        tr_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "trooper.vsvox").read_bytes(), build_gpu_grids=False)
        tr_b = rb.compute_asset_atlas_budget(tr_dec, elev_deg=42.8, sun_el_deg=56.5)
        tp0 = tr_b["parts"][0]
        self.assertEqual(tp0["impostor"]["tier"], 32)
        self.assertEqual(tp0["shadow"]["frames_combat"], 8)
        self.assertEqual(tp0["shadow"]["frames_total"], 12)
        self.assertEqual(tp0["impostor"]["frames_combat"], 12)
        self.assertEqual(tp0["impostor"]["frames_total"], 16)

        # 4. bridge_arch @ scale=1.25: NO scale multiplier on cell_w/cell_h!
        br_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "bridge_arch.vsvox").read_bytes(), build_gpu_grids=False)
        br_s1 = rb.compute_asset_atlas_budget(br_dec, unit_cfg={"scale": 1.0}, elev_deg=42.8, sun_el_deg=56.5)
        br_s125 = rb.compute_asset_atlas_budget(br_dec, unit_cfg={"scale": 1.25}, elev_deg=42.8, sun_el_deg=56.5)
        self.assertEqual(br_s1["parts"][0]["impostor"]["cell_w"], br_s125["parts"][0]["impostor"]["cell_w"])
        self.assertEqual(br_s1["parts"][0]["impostor"]["cell_h"], br_s125["parts"][0]["impostor"]["cell_h"])
        self.assertEqual(br_s1["parts"][0]["shadow"]["cell_w"], br_s125["parts"][0]["shadow"]["cell_w"])

        # 5. pine_tree IHES: 16 imp / 48 shd facings (96 shd if static), c_loc = (0,0,floor(0.5*H))
        pt_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "pine_tree.vsvox").read_bytes(), build_gpu_grids=False)
        pt_b = rb.compute_asset_atlas_budget(pt_dec, unit_cfg={"is_elastic_prop": True}, elev_deg=42.8, sun_el_deg=56.5)
        pt_p = pt_b["parts"][0]
        self.assertEqual(pt_p["impostor"]["facings_steady"], 16)
        self.assertEqual(pt_p["shadow"]["facings_steady"], 48)
        pt_static = rb.compute_asset_atlas_budget(
            pt_dec, unit_cfg={"is_elastic_prop": True, "is_static_building": True}, elev_deg=42.8, sun_el_deg=56.5
        )
        self.assertEqual(pt_static["parts"][0]["shadow"]["facings_peak"], 96)

        # 6. gunship: cast_shadow_parts={"gunship-rotor": False}, native spin single key set vs non-spin |rs double key set
        gs_dec = engine_vsvox.decode_vsvox((ASSETS_DIR / "gunship.vsvox").read_bytes(), build_gpu_grids=False)
        gs_b = rb.compute_asset_atlas_budget(
            gs_dec,
            unit_cfg={"cast_shadow_parts": {"gunship-rotor": False}, "part_rotor_blur": {"gunship-rotor": 0.9, "gunship-hull": 0.5}},
            elev_deg=42.8,
            sun_el_deg=56.5,
        )
        gs_by = {p["part_id"]: p for p in gs_b["parts"]}
        self.assertTrue(gs_by["gunship-rotor"]["is_z_rotor"])
        self.assertFalse(gs_by["gunship-rotor"]["adds_rs_double_key"])
        self.assertEqual(gs_by["gunship-rotor"]["impostor"]["key_sets"], 1)
        self.assertEqual(gs_by["gunship-rotor"]["shadow"]["cells_steady"], 0)
        # Non-spin hull with rotor_blur > 0.01 MUST add |rs double key set!
        self.assertFalse(gs_by["gunship-hull"]["is_z_rotor"])
        self.assertTrue(gs_by["gunship-hull"]["adds_rs_double_key"])
        self.assertEqual(gs_by["gunship-hull"]["impostor"]["key_sets"], 2)

    def test_full_2faction_8unit_mixed_roster_and_incremental_cache_and_cli(self) -> None:
        """Build 2-faction 8-unit mixed-source roster (incl. 4-view 48x48x36 bunker 45° jump & clones), cache hit, CLI."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bunker_png = root / "bunker_4view.png"
            csg_json = root / "scout_csg.json"
            drone_png = root / "drone_slices.png"
            _make_4view_bunker_sheet(bunker_png)
            _make_csg_scout_spec(csg_json)
            _make_slices_drone_strip(drone_png)

            manifest = {
                "schema": "vsroster/1",
                "elev_deg": 42.8,
                "sun_el_deg": 56.5,
                "factions": [
                    {"id": "azure", "team_color": "#2288ff"},
                    {"id": "crimson", "team_color": "#ee3b2b"},
                ],
                "units": [
                    {
                        "asset_id": "grizzly_v2",
                        "faction": "azure",
                        "role": "vehicle",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "grizzly_v2.vsvox"),
                        "footprint_vox": [28, 38],
                        "tolerance_vox": 2.0,
                    },
                    {
                        "asset_id": "trooper",
                        "faction": "azure",
                        "role": "infantry",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "trooper.vsvox"),
                    },
                    {
                        "asset_id": "mech_walker",
                        "faction": "crimson",
                        "role": "vehicle",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "mech_walker.vsvox"),
                    },
                    {
                        "asset_id": "gunship",
                        "faction": "crimson",
                        "role": "aircraft",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "gunship.vsvox"),
                        "cast_shadow_parts": {"gunship-rotor": False},
                    },
                    {
                        "asset_id": "power_factory_128",
                        "faction": "azure",
                        "role": "building",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "power_factory_128.vsvox"),
                        "is_static_building": True,
                        "destructible_concurrent_clones": 4,
                        "require_team_mask": False,
                    },
                    {
                        "asset_id": "bridge_arch",
                        "faction": "neutral",
                        "role": "any",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "bridge_arch.vsvox"),
                        "scale": 1.25,
                        "is_static_building": True,
                        "require_team_mask": False,
                        "footprint_vox": [120, 40],
                        "tolerance_vox": 1.0,
                    },
                    {
                        "asset_id": "pine_tree",
                        "faction": "neutral",
                        "role": "any",
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "pine_tree.vsvox"),
                        "is_elastic_prop": True,
                        "require_team_mask": False,
                    },
                    {
                        "asset_id": "bunker_4view",
                        "faction": "crimson",
                        "role": "building",
                        "source_type": "4view",
                        "source": str(bunker_png),
                        "preset": "building",
                        "slices": 36,
                        "scale": 1.0,
                        "is_static_building": True,
                        "require_team_mask": False,
                    },
                ],
            }
            # Also validate vscsg/1 and slices builders work cleanly inside build_faction_roster
            manifest["units"].append(
                {
                    "asset_id": "csg_scout",
                    "faction": "azure",
                    "role": "vehicle",
                    "source_type": "vscsg/1",
                    "source": str(csg_json),
                }
            )
            manifest["units"].append(
                {
                    "asset_id": "slice_drone",
                    "faction": "crimson",
                    "role": "any",
                    "source_type": "slices",
                    "source": str(drone_png),
                    "slice_size": [16, 16],
                    "require_team_mask": False,
                }
            )

            mpath = root / "roster.json"
            out_dir = root / "out"
            mpath.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

            # Run 1: cold build
            rep1 = rb.build_faction_roster(mpath, out_dir=out_dir)
            self.assertTrue(rep1["ok"], f"Roster failed: {rep1['errors']}")
            self.assertEqual(rep1["rebuilt"], 10)
            self.assertEqual(rep1["cached"], 0)
            self.assertEqual(rep1["atlas_budget"]["oprt8_extra_sb"], 0)
            self.assertLessEqual(rep1["atlas_budget"]["impostor_steady_sb"], 64)
            self.assertLessEqual(rep1["atlas_budget"]["shadow_steady_sb"], 16)
            self.assertTrue((out_dir / "roster_report.json").is_file())

            # Verify 4-view 48x48x36 bunker 45° diagonal jump from 0° (<=64/66) -> 96 px slab tier!
            bunker_u = next(u for u in rep1["units"] if u["asset_id"] == "bunker_4view")
            bunker_part = bunker_u["atlas_parts"][0]
            self.assertEqual(bunker_part["impostor"]["tier"], 96)
            self.assertGreater(bunker_part["impostor"]["cell_w"], 64)

            # Run 2: warm incremental SHA-256 cache hit -> rebuilt == 0!
            rep2 = rb.build_faction_roster(mpath, out_dir=out_dir)
            self.assertTrue(rep2["ok"])
            self.assertEqual(rep2["rebuilt"], 0)
            self.assertEqual(rep2["cached"], 10)

            # Run 3: CLI `build-roster --json`
            proc = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "build-roster", str(mpath), "--out", str(out_dir), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            cli_rep = json.loads(proc.stdout)
            self.assertTrue(cli_rep["ok"])
            self.assertEqual(cli_rep["rebuilt"], 0)

    def test_negative_falsifications(self) -> None:
        """4 strict negative falsifications: Oklab clash, missing team_mask, bad footprint, Shadow 16 SB overflow."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)

            def _run(manifest: dict) -> dict:
                mp = root / "bad.json"
                mp.write_text(json.dumps(manifest), encoding="utf-8")
                return rb.build_faction_roster(mp, out_dir=root / "out", force=True)

            # 1. Rival Oklab separation < 0.18 -> FAIL
            r1 = _run(
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": "a", "team_color": "#2288ff"}, {"id": "b", "team_color": "#268ef8"}],
                    "units": [],
                }
            )
            self.assertFalse(r1["ok"])
            self.assertTrue(any("Oklab" in e for e in r1["errors"]))

            # 2. Missing team_mask (< 1%) on unit with require_team_mask=True -> FAIL
            r2 = _run(
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": "a", "team_color": "#2288ff"}, {"id": "b", "team_color": "#ee3b2b"}],
                    "units": [
                        {
                            "asset_id": "pine_no_team",
                            "role": "building",
                            "source_type": "vsvox",
                            "source": str(ASSETS_DIR / "pine_tree.vsvox"),
                            "require_team_mask": True,
                        }
                    ],
                }
            )
            self.assertFalse(r2["ok"])
            self.assertTrue(any("team_mask_ratio" in e for e in r2["errors"]))

            # 3. Footprint mismatch (> +-tolerance_vox) -> FAIL
            r3 = _run(
                {
                    "schema": "vsroster/1",
                    "factions": [{"id": "a", "team_color": "#2288ff"}, {"id": "b", "team_color": "#ee3b2b"}],
                    "units": [
                        {
                            "asset_id": "bridge_bad_fp",
                            "role": "any",
                            "source_type": "vsvox",
                            "source": str(ASSETS_DIR / "bridge_arch.vsvox"),
                            "scale": 1.25,
                            "footprint_vox": [80, 32],
                            "tolerance_vox": 2.0,
                            "require_team_mask": False,
                        }
                    ],
                }
            )
            self.assertFalse(r3["ok"])
            self.assertTrue(any("footprint" in e for e in r3["errors"]))

            # 4. Shadow LRU 16 SB overflow (max_pages = 1) via concurrent destructible clones -> FAIL
            r4 = _run(
                {
                    "schema": "vsroster/1",
                    "sun_el_deg": 56.5,
                    "factions": [{"id": "a", "team_color": "#2288ff"}, {"id": "b", "team_color": "#ee3b2b"}],
                    "units": [
                        {
                            "asset_id": "factory_overflow",
                            "role": "building",
                            "source_type": "vsvox",
                            "source": str(ASSETS_DIR / "power_factory_128.vsvox"),
                            "is_static_building": True,
                            "destructible_concurrent_clones": 18,
                            "require_team_mask": False,
                        }
                    ],
                }
            )
            self.assertFalse(r4["ok"])
            self.assertGreater(r4["atlas_budget"]["shadow_steady_sb"], 16)
            self.assertTrue(any("Shadow steady working-set" in e for e in r4["errors"]))


if __name__ == "__main__":
    unittest.main()
