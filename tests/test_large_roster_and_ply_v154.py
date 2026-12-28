"""Automated Verification Tests for F3 (`v1.5.4-s3a`):
- Large 132-asset roster (`3` factions x `40` + `12` shared, including rotating turrets `role == "turret"`)
- `budget_mode` (`"auto"`, `"all_facings"`, `"match_partitioned"`)
- Pairwise `1v1` + `3-FFA` x 3 battle phases (`early` T1, `mid` T1-2, `late` T1-3) against `<= 64 SB` Impostor,
  `<= 16 SB` Shadow, `<= 64 MB` (`1v1`) / `<= 96 MB` (`3-FFA`) VRAM caps
- `match_manifests/<faction_id>.json` + `match_manifests/shared.json` with `tech_unlock_buildings`
- `validate_vsvox_file()` backward-compatible `errors: list[str]` + structured `diagnostics: list[dict]`

Run with:
    python3 -m unittest tests/test_large_roster_and_ply_v154.py -v
"""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from engine import csg_voxel as engine_csg
from engine import roster_builder as rb
from engine import vsvox as engine_vsvox

REPO_ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"


def _build_box_vsvox(
    path: Path,
    half_x: int,
    half_y: int,
    height_z: int,
    *,
    frames: int = 1,
    team_color: bool = True,
    with_df: bool = True,
) -> None:
    """Compile a compact deterministic `.vsvox` asset via `csg_voxel` (optionally multi-frame with `shadow_stride=2`)."""
    spec = {
        "schema": "vscsg/1",
        "asset_id": path.stem,
        "canonical_dz": 1.0,
        "parts": [
            {
                "id": "hull",
                "parent_id": None,
                "attach_xyz": [0, 0, 0],
                "ops": [
                    {
                        "type": "box",
                        "min": [-half_x, -half_y, 0],
                        "max": [half_x, half_y, max(2, height_z - 2)],
                        "color": "#586878",
                        "material_id": 1,
                    },
                    {
                        "type": "box",
                        "min": [-max(1, half_x - 2), -max(1, half_y - 2), max(1, height_z - 2)],
                        "max": [max(1, half_x - 2), max(1, half_y - 2), height_z],
                        "color": "#2890f0" if team_color else "#687888",
                        "material_id": 1,
                        "team": 1.0 if team_color else 0.0,
                    },
                ],
            }
        ],
        "sockets": [
            {
                "id": "muzzle_0",
                "parent_id": "hull",
                "kind": "muzzle",
                "local_offset_px": [0.0, float(half_y)],
                "local_z_px": float(max(1, height_z - 1)),
            }
        ],
    }
    compiled = engine_csg.compile_csg_spec(spec)
    if frames > 1:
        p0 = compiled["parts"][0]
        extra = []
        for _ in range(frames - 1):
            extra.append(
                {
                    "occ": p0.occ.copy(),
                    "rgb": p0.rgb.copy(),
                    "emissive_mask": p0.emissive_mask.copy(),
                    "team_mask": p0.team_mask.copy(),
                    "material_ids": p0.material_ids.copy(),
                }
            )
        p0.extra_frames = extra
        compiled["clips"] = [
            {"id": "walk", "start": 0, "count": frames, "fps": 6, "loop": True, "shadow_stride": 2}
        ]
    payload = engine_csg.compiled_csg_to_vsvox_bytes(
        compiled,
        ao_strength=0.25,
        precompute_df="on" if with_df else "off",
        has_true_underside=True,
    )
    engine_vsvox.write_vsvox_file(path, payload)


class TestLargeRosterAndDiagnosticsV154(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._td = tempfile.TemporaryDirectory()
        cls.src_dir = Path(cls._td.name) / "templates"
        cls.src_dir.mkdir(parents=True, exist_ok=True)
        cls.building_vsvox = cls.src_dir / "tpl_building.vsvox"
        cls.turret_vsvox = cls.src_dir / "tpl_turret.vsvox"
        cls.infantry_vsvox = cls.src_dir / "tpl_infantry.vsvox"
        cls.vehicle_vsvox = cls.src_dir / "tpl_vehicle.vsvox"
        cls.prop_vsvox = cls.src_dir / "tpl_prop.vsvox"
        # Compact dimensions fit inside the 32 px slab tier (incl. 1 px gutter & 45° shadow skew) for 132-asset budgets.
        _build_box_vsvox(cls.building_vsvox, 6, 6, 8, frames=1, team_color=True, with_df=True)
        _build_box_vsvox(cls.turret_vsvox, 6, 6, 10, frames=1, team_color=True, with_df=True)
        _build_box_vsvox(cls.infantry_vsvox, 4, 4, 10, frames=2, team_color=True, with_df=True)
        _build_box_vsvox(cls.vehicle_vsvox, 5, 6, 8, frames=1, team_color=True, with_df=True)
        _build_box_vsvox(cls.prop_vsvox, 6, 6, 8, frames=1, team_color=False, with_df=True)

    @classmethod
    def tearDownClass(cls) -> None:
        cls._td.cleanup()

    def test_turret_role_forces_dynamic_48_facings(self) -> None:
        """Assets with role=='turret' must use is_static=False (48 facings) instead of 384/96 even if is_static_building=True."""
        dec = engine_vsvox.decode_vsvox(self.turret_vsvox.read_bytes(), build_gpu_grids=False)
        b_static_bldg = rb.compute_asset_atlas_budget(
            dec,
            unit_cfg={"role": "building", "is_static_building": True, "static_orientations": 4},
        )
        b_turret = rb.compute_asset_atlas_budget(
            dec,
            unit_cfg={"role": "turret", "is_static_building": True, "static_orientations": 4},
        )
        p_bldg = b_static_bldg["parts"][0]
        p_tur = b_turret["parts"][0]

        self.assertTrue(p_bldg["is_static_building"])
        self.assertEqual(p_bldg["impostor"]["facings_peak"], 384)
        self.assertEqual(p_bldg["shadow"]["facings_peak"], 96)

        self.assertFalse(p_tur["is_static_building"])
        self.assertEqual(p_tur["impostor"]["facings_steady"], 48)
        self.assertEqual(p_tur["impostor"]["facings_peak"], 48)
        self.assertEqual(p_tur["shadow"]["facings_steady"], 48)
        self.assertEqual(p_tur["shadow"]["facings_peak"], 48)

    def test_132_asset_match_partitioned_roster_and_manifests(self) -> None:
        """132-asset roster (3 factions x 40 + 12 shared) passes all 1v1 + 3-FFA x 3 phase budgets and emits manifests."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            factions = [
                {"id": "vanguard", "team_color": "#2288ff"},
                {"id": "synapse", "team_color": "#ee3b2b"},
                {"id": "nomad", "team_color": "#e8b828"},
            ]
            units: list[dict] = []

            # 12 shared assets (include real repo bridge_arch, pine_tree, and power_factory_128!)
            shared_real = [
                ("shared_bridge_arch", ASSETS_DIR / "bridge_arch.vsvox", True),
                ("shared_pine_tree", ASSETS_DIR / "pine_tree.vsvox", True),
                ("shared_power_factory", ASSETS_DIR / "power_factory_128.vsvox", True),
            ]
            for sid, sp, is_st in shared_real:
                units.append(
                    {
                        "asset_id": sid,
                        "faction": "shared",
                        "role": "any",
                        "tier": 1,
                        "source_type": "vsvox",
                        "source": str(sp),
                        "is_static_building": is_st,
                        "require_team_mask": False,
                    }
                )
            for idx in range(9):
                units.append(
                    {
                        "asset_id": f"shared_prop_{idx:02d}",
                        "faction": "neutral",
                        "role": "any",
                        "tier": 1 if idx < 6 else (2 if idx < 8 else 3),
                        "source_type": "vsvox",
                        "source": str(self.prop_vsvox),
                        "is_static_building": True,
                        "require_team_mask": False,
                    }
                )

            # 3 factions x 40 assets = 120 faction assets (total = 132!)
            for fac in factions:
                fid = fac["id"]
                # 16 static buildings (tier 1: 8, tier 2: 4 incl. tech_t2, tier 3: 4 incl. tech_t3)
                for i in range(16):
                    tier = 1 if i < 8 else (2 if i < 12 else 3)
                    entry: dict = {
                        "asset_id": f"{fid}_bldg_{i:02d}",
                        "spec_id": f"{fid}_bldg_spec_{i:02d}",
                        "faction": fid,
                        "role": "tech" if i in (8, 12) else "building",
                        "tier": tier,
                        "source_type": "vsvox",
                        "source": str(self.building_vsvox),
                        "is_static_building": True,
                    }
                    if i == 8:
                        entry["unlocks_tags"] = ["tech_t2"]
                    elif i == 12:
                        entry["unlocks_tags"] = ["tech_t3"]
                    units.append(entry)

                # 4 rotating turrets (`role == "turret"` + `is_static_building: True` -> must resolve to 48 facings!)
                for i in range(4):
                    units.append(
                        {
                            "asset_id": f"{fid}_turret_{i:02d}",
                            "faction": fid,
                            "role": "turret",
                            "tier": 1 if i < 2 else (2 if i == 2 else 3),
                            "source_type": "vsvox",
                            "source": str(self.turret_vsvox),
                            "is_static_building": True,
                        }
                    )

                # 12 compact animated infantry (2 frames, shadow_stride=2 -> 16 imp/shd facings)
                for i in range(12):
                    units.append(
                        {
                            "asset_id": f"{fid}_inf_{i:02d}",
                            "faction": fid,
                            "role": "infantry",
                            "tier": 1 if i < 5 else (2 if i < 9 else 3),
                            "source_type": "vsvox",
                            "source": str(self.infantry_vsvox),
                        }
                    )

                # 8 compact vehicles
                for i in range(8):
                    units.append(
                        {
                            "asset_id": f"{fid}_veh_{i:02d}",
                            "faction": fid,
                            "role": "vehicle",
                            "tier": 1 if i < 2 else (2 if i < 5 else 3),
                            "source_type": "vsvox",
                            "source": str(self.vehicle_vsvox),
                        }
                    )

            self.assertEqual(len(units), 132)
            manifest = {
                "schema": "vsroster/1",
                "budget_mode": "auto",
                "elev_deg": 42.8,
                "sun_el_deg": 56.5,
                "factions": factions,
                "units": units,
            }
            mpath = root / "roster_132.json"
            out_dir = root / "out"
            mpath.write_text(json.dumps(manifest), encoding="utf-8")

            rep = rb.build_faction_roster(mpath, out_dir=out_dir)
            self.assertTrue(rep["ok"], f"132-asset roster failed: {rep['errors']}")
            self.assertEqual(rep["unit_count"], 132)
            # `auto` must choose `match_partitioned` for 132-asset rosters.
            self.assertEqual(rep["budget_mode"], "match_partitioned")

            # Verify rotating turrets in report resolved to is_static=False, 48 facings!
            turret_rep = next(u for u in rep["units"] if u["asset_id"] == "vanguard_turret_00")
            tp0 = turret_rep["atlas_parts"][0]
            self.assertFalse(tp0["is_static_building"])
            self.assertEqual(tp0["impostor"]["facings_peak"], 48)
            self.assertEqual(tp0["shadow"]["facings_peak"], 48)

            # Verify all 3 pairwise 1v1 + 3-FFA matchups across all 3 phases = 12 entries!
            ma = rep["matchup_audit"]
            self.assertEqual(len(ma), 12)
            matchup_names = {entry["matchup"] for entry in ma}
            self.assertEqual(
                matchup_names,
                {"vanguard_vs_synapse", "vanguard_vs_nomad", "synapse_vs_nomad", "3ffa"},
            )
            for entry in ma:
                self.assertTrue(entry["ok"], f"Matchup budget failed: {entry}")
                self.assertLessEqual(entry["impostor_steady_sb"], 64)
                self.assertLessEqual(entry["shadow_steady_sb"], 16)
                cap_mb = 96.0 if entry["matchup"] == "3ffa" else 64.0
                self.assertEqual(entry["vram_cap_mb"], cap_mb)
                self.assertLessEqual(entry["total_vram_mb"], cap_mb)

            # Verify match_manifests emitted for shared + all 3 factions with tech_unlock_buildings!
            mm_dir = out_dir / "match_manifests"
            self.assertTrue((mm_dir / "shared.json").is_file())
            shared_m = json.loads((mm_dir / "shared.json").read_text(encoding="utf-8"))
            self.assertEqual(shared_m["schema"], "vsmatchmanifest/1")
            self.assertTrue(shared_m["is_shared"])
            self.assertEqual(sum(len(v) for v in shared_m["tiers"].values()), 12)

            for fac in factions:
                fid = fac["id"]
                fm_path = mm_dir / f"{fid}.json"
                self.assertTrue(fm_path.is_file())
                fm = json.loads(fm_path.read_text(encoding="utf-8"))
                self.assertEqual(fm["schema"], "vsmatchmanifest/1")
                self.assertEqual(fm["faction_id"], fid)
                self.assertFalse(fm["is_shared"])
                self.assertEqual(sum(len(v) for v in fm["tiers"].values()), 40)
                self.assertIn(f"{fid}_bldg_08", fm["tech_unlock_buildings"]["2"])
                self.assertIn(f"{fid}_bldg_12", fm["tech_unlock_buildings"]["3"])

    def test_match_partitioned_overflow_and_invalid_budget_mode(self) -> None:
        """Negative checks: invalid budget_mode raises ValueError; 1v1 Shadow overflow fails match_partitioned audit."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            manifest = {
                "schema": "vsroster/1",
                "factions": [{"id": "a", "team_color": "#2288ff"}, {"id": "b", "team_color": "#ee3b2b"}],
                "units": [
                    {
                        "asset_id": "big_factory_overflow",
                        "faction": "a",
                        "role": "building",
                        "tier": 1,
                        "source_type": "vsvox",
                        "source": str(ASSETS_DIR / "power_factory_128.vsvox"),
                        "is_static_building": True,
                        "destructible_concurrent_clones": 18,
                        "require_team_mask": False,
                    }
                ],
            }
            mp = root / "ovf.json"
            mp.write_text(json.dumps(manifest), encoding="utf-8")

            with self.assertRaises(ValueError):
                rb.build_faction_roster(mp, out_dir=root / "out_bad", budget_mode="bogus_mode")

            rep = rb.build_faction_roster(mp, out_dir=root / "out_ovf", budget_mode="match_partitioned")
            self.assertFalse(rep["ok"])
            self.assertTrue(any("a_vs_b" in e and "Shadow" in e for e in rep["errors"]))

    def test_validate_vsvox_structured_diagnostics_and_backcompat(self) -> None:
        """validate_vsvox_file() preserves errors/warnings list[str] and emits structured diagnostics list[dict]."""
        # 1. Missing file
        res_missing = rb.validate_vsvox_file(self.src_dir / "does_not_exist.vsvox")
        self.assertFalse(res_missing["ok"])
        self.assertIsInstance(res_missing["errors"], list)
        self.assertTrue(all(isinstance(e, str) for e in res_missing["errors"]))
        self.assertIsInstance(res_missing["diagnostics"], list)
        self.assertEqual(res_missing["diagnostics"][0]["code"], "FILE_NOT_FOUND")
        self.assertEqual(res_missing["diagnostics"][0]["severity"], "error")
        self.assertIn("part_id", res_missing["diagnostics"][0])
        self.assertIn("message", res_missing["diagnostics"][0])

        # 2. Asset without precomputed DF -> warning diagnostic matches warnings list[str]
        no_df = self.src_dir / "no_df_test.vsvox"
        _build_box_vsvox(no_df, 5, 5, 8, with_df=False)
        res_nodf = rb.validate_vsvox_file(no_df, role="infantry")
        self.assertTrue(res_nodf["ok"])
        self.assertEqual(res_nodf["errors"], [])
        self.assertTrue(any("precomputed" in w.lower() for w in res_nodf["warnings"]))
        self.assertTrue(any(d["code"] == "MISSING_PRECOMPUTED_DF" and d["severity"] == "warning" for d in res_nodf["diagnostics"]))
        self.assertEqual(
            len(res_nodf["diagnostics"]),
            len(res_nodf["errors"]) + len(res_nodf["warnings"]),
        )

        # 3. Role constraint error (building passed as aircraft -> AIRCRAFT_MISSING_LAYER1)
        res_air = rb.validate_vsvox_file(self.building_vsvox, role="aircraft")
        self.assertFalse(res_air["ok"])
        self.assertTrue(all(isinstance(e, str) for e in res_air["errors"]))
        self.assertTrue(
            any(d["code"] == "AIRCRAFT_MISSING_LAYER1" and d["severity"] == "error" for d in res_air["diagnostics"])
        )
        for d in res_air["diagnostics"]:
            self.assertTrue({"code", "severity", "part_id", "message"}.issubset(d.keys()))


if __name__ == "__main__":
    unittest.main()
