"""Unit tests for v1.4.3 unified `engine/kitbash.py` macros, `cli.py validate-asset`, and windowed SSIM."""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT))

from engine.csg_voxel import compile_csg_spec, compiled_csg_to_vsvox_bytes, csg_validate
from engine.kitbash import KITBASH_MACRO_TYPES, expand_kitbash_macros
from scripts.verify_visual_golden import compute_windowed_ssim


class TestV143KitbashAndQA(unittest.TestCase):
    def test_01_all_kitbash_macros_expand_and_compile_to_vsvox(self) -> None:
        """All 6 kitbash_* macros expand deterministically inside vscsg/1 and compile with 0 errors."""
        self.assertEqual(len(KITBASH_MACRO_TYPES), 6)

        # Tank built with kitbash_treads + kitbash_turret_octa + kitbash_radar_dish
        tank_spec = {
            "schema": "vscsg/1",
            "asset_id": "kb_tank_test",
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "ops": [
                        {"type": "box", "min": [-7, -14, 2], "max": [7, 14, 9], "color": "#8c96a4", "material_id": 1},
                        {"type": "kitbash_treads", "x_offset": 6, "length": 30, "width": 6, "height": 6, "z0": 0, "team": 0.4},
                    ],
                },
                {
                    "id": "turret",
                    "parent_id": "hull",
                    "attach_xyz": [0.0, 0.0, 9.0],
                    "ops": [
                        {"type": "kitbash_turret_octa", "width": 14, "depth": 16, "height": 7, "z0": 0, "team": 0.8},
                        {"type": "kitbash_radar_dish", "center": [4, -4, 7], "radius": 4, "mast_h": 5},
                    ],
                },
            ],
            "sockets": [
                {"id": "muzzle_0", "parent_id": "turret", "kind": "muzzle", "local_offset_px": [0, 10], "local_z_px": 3}
            ],
        }
        exp = expand_kitbash_macros(tank_spec)
        self.assertGreater(len(exp["parts"][0]["ops"]), 4)
        self.assertEqual(csg_validate(tank_spec)["ok"], True)
        bundle = compile_csg_spec(tank_spec, drop_floating=True, strict=True)
        hull = bundle["parts"][0]
        # Verify treads macro wrote material_id == 5 (Rubber / Treads)!
        self.assertTrue(bool((hull.material_ids == 5).any()), "kitbash_treads must emit material_id==5!")
        raw = compiled_csg_to_vsvox_bytes(bundle, precompute_df="on", has_true_underside=True)
        self.assertGreater(len(raw), 512)

        # Helicopter rotor + biped rig + factory bay macros
        combo_spec = {
            "schema": "vscsg/1",
            "asset_id": "kb_combo_test",
            "parts": [
                {"id": "bay", "parent_id": None, "ops": [{"type": "kitbash_factory_bay", "min": [-18, -14, 0], "max": [18, 14, 20]}]},
                {"id": "rotor", "parent_id": "bay", "attach_xyz": [0, 0, 20], "ops": [{"type": "kitbash_rotor_blades", "radius": 12, "blades": 4}]},
                {"id": "biped", "parent_id": None, "ops": [{"type": "kitbash_biped_rig", "hip_z": 9, "leg_x": 4}]},
            ],
        }
        self.assertEqual(csg_validate(combo_spec)["ok"], True)
        cb = compile_csg_spec(combo_spec, drop_floating=True, strict=True)
        self.assertEqual(len(cb["parts"]), 3)
        for pt in cb["parts"]:
            self.assertGreater(int(pt.occ.sum()), 20)

    def test_02_cli_validate_asset_roles_and_bridge_arch(self) -> None:
        """cli.py validate-asset passes canonical shipped assets & catches role budget mismatches."""
        assets = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
        checks = [
            ("trooper.vsvox", "infantry", 0),
            ("grizzly_v2.vsvox", "vehicle", 0),
            ("gunship.vsvox", "aircraft", 0),
            ("power_factory_128.vsvox", "building", 0),
            ("bridge_arch.vsvox", "building", 0),
            # Negative control: power_factory (128 vox) MUST fail infantry role budget!
            ("power_factory_128.vsvox", "infantry", 1),
        ]
        for fname, role, exp_rc in checks:
            proc = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "validate-asset", str(assets / fname), "--role", role, "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, exp_rc, f"validate-asset {fname} --role {role} rc={proc.returncode}\n{proc.stdout}\n{proc.stderr}")
            rep = json.loads(proc.stdout)
            self.assertEqual(rep["ok"], exp_rc == 0)

    def test_03_windowed_ssim_identity_and_sensitivity(self) -> None:
        """Pure-NumPy windowed SSIM returns 1.0 on identical images and drops sharply on visual changes."""
        rng = np.random.default_rng(42)
        img_a = rng.integers(20, 220, size=(64, 64, 3), dtype=np.uint8)
        self.assertAlmostEqual(compute_windowed_ssim(img_a, img_a), 1.0, places=6)
        img_b = img_a.copy()
        img_b[16:48, 16:48, :] = 255 - img_b[16:48, 16:48, :]
        ssim_diff = compute_windowed_ssim(img_a, img_b)
        self.assertLess(ssim_diff, 0.85)


if __name__ == "__main__":
    unittest.main()
