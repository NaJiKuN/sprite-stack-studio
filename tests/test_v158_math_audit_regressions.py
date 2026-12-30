"""Regression tests for v1.5.8 math audit fixes in engine/map_builder.py (MP-1, MP-3)."""

from __future__ import annotations

import math
import sys
import unittest
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import map_builder as mb


def _make_linear_slope_heights_q10(
    grid_w: int,
    grid_d: int,
    cell_size: float,
    angle_deg: float,
) -> np.ndarray:
    """Build a vertex height grid with constant slope along +X at angle_deg."""
    tan_a = math.tan(math.radians(angle_deg))
    heights = np.zeros((grid_d, grid_w), dtype=np.int32)
    for ix in range(grid_w):
        heights[:, ix] = mb.float_to_q10(ix * cell_size * tan_a)
    return heights.reshape(-1)


class TestV158MathAuditRegressions(unittest.TestCase):
    def test_mp1_fractional_cell_size_slope_limit(self) -> None:
        """MP-1: fractional cell_size must not truncate slope_limit_sq to 0 or lose precision."""
        grid_w, grid_d = 5, 5
        water_level_q10 = -1000 * mb.Q10_SCALE  # disable water blocking
        slope_tan2_q20 = mb.DEFAULT_NAV_SPEC["slope_tan2_q20"]
        nav_spec = dict(mb.DEFAULT_NAV_SPEC)

        # Bit-for-bit parity check on integer cell_size = 8.0
        cs8 = mb.float_to_q10(8.0)
        old_sq_8 = ((slope_tan2_q20 * cs8) >> 10) * (cs8 >> 10)
        new_sq_8 = (slope_tan2_q20 * cs8 * cs8) >> 20
        self.assertEqual(new_sq_8, old_sq_8)

        # Old buggy formula collapses to 0 for cell_size < 1.0
        for small_cs in (0.5, 0.9):
            q = mb.float_to_q10(small_cs)
            self.assertEqual(((slope_tan2_q20 * q) >> 10) * (q >> 10), 0)
            self.assertGreater((slope_tan2_q20 * q * q) >> 20, 0)

        for cell_size in (0.5, 0.9, 1.5, 8.0, 8.5, 9.9):
            cell_size_q10 = mb.float_to_q10(cell_size)
            with self.subTest(cell_size=cell_size, slope_deg=10.0):
                h_gentle = _make_linear_slope_heights_q10(grid_w, grid_d, cell_size, 10.0)
                nav_gentle = mb.build_dual_cell_nav_grids(
                    heights_q10=h_gentle,
                    grid_w=grid_w,
                    grid_d=grid_d,
                    cell_size_q10=cell_size_q10,
                    water_level_q10=water_level_q10,
                    nav_spec=nav_spec,
                    platforms=[],
                )
                self.assertTrue(np.all(nav_gentle["cost_l0"] < mb.COST_BLOCKED))
                self.assertTrue(np.all(nav_gentle["cost_l0"] == mb.COST_BASE))

            with self.subTest(cell_size=cell_size, slope_deg=35.0):
                h_steep = _make_linear_slope_heights_q10(grid_w, grid_d, cell_size, 35.0)
                nav_steep = mb.build_dual_cell_nav_grids(
                    heights_q10=h_steep,
                    grid_w=grid_w,
                    grid_d=grid_d,
                    cell_size_q10=cell_size_q10,
                    water_level_q10=water_level_q10,
                    nav_spec=nav_spec,
                    platforms=[],
                )
                self.assertTrue(np.all(nav_steep["cost_l0"] == mb.COST_BLOCKED))

    def test_mp3_bridge_pier_local_x_trunc_toward_zero_parity(self) -> None:
        """MP-3: negative along_q10 division must truncate toward zero (GDScript parity)."""
        sc_q10 = 1280
        # Exact reference check for the counterexample values from #580
        expected_cases = [
            (-1, 49152, 49151),
            (-1023, 48334, 48333),
            (-1281, 48128, 48127),
        ]
        for along_q10, gd_trunc_expected, py_floor_buggy in expected_cases:
            with self.subTest(formula_along_q10=along_q10):
                span_q = abs(along_q10 * mb.Q10_SCALE) // sc_q10
                fixed_local_x = (48 * mb.Q10_SCALE) + (-span_q if along_q10 < 0 else span_q)
                old_floor_local_x = (48 * mb.Q10_SCALE) + (along_q10 * mb.Q10_SCALE) // sc_q10
                self.assertEqual(fixed_local_x, gd_trunc_expected)
                self.assertEqual(old_floor_local_x, py_floor_buggy)
                self.assertEqual(old_floor_local_x - fixed_local_x, -1)

        # End-to-end build_dual_cell_nav_grids checks on pier_blocked boundaries (x and y axes)
        grid_w, grid_d = 5, 5  # 4x4 dual cells
        cell_size_q10 = 8 * mb.Q10_SCALE
        water_level_q10 = -1000 * mb.Q10_SCALE
        flat_heights = np.zeros(grid_w * grid_d, dtype=np.int32)
        # Dual cell (gx=1, gy=1) has center (wx, wy) = (-4096, -4096) and bounds [-8192, 0] x [-8192, 0]
        wx_q10, wy_q10 = -4096, -4096

        # (along_q10, pier_range, should_block)
        # -1 -> 49152 == 48 * Q10_SCALE (old floor gave 49151 -> missed [48, 48])
        # -1281 -> 48128 == 47 * Q10_SCALE (old floor gave 48127 -> missed [47, 47])
        # -1023 -> 48334 in (47, 48) (strictly inside [47, 48], outside [47, 47] and [48, 48])
        pier_cases = [
            (-1, [[48, 48]], True),
            (-1, [[47, 47]], False),
            (-1281, [[47, 47]], True),
            (-1281, [[48, 48]], False),
            (-1023, [[47, 48]], True),
            (-1023, [[47, 47]], False),
            (-1023, [[48, 48]], False),
        ]
        for axis in ("x", "y"):
            for along_q10, pier_ranges, should_block in pier_cases:
                with self.subTest(axis=axis, along_q10=along_q10, pier_ranges=pier_ranges):
                    nav_spec = dict(mb.DEFAULT_NAV_SPEC)
                    nav_spec["pier_block_local_x"] = pier_ranges
                    plat = {
                        "min_x_q10": -8192,
                        "max_x_q10": 0,
                        "min_y_q10": -8192,
                        "max_y_q10": 0,
                        "deck_z_q10": 24 * mb.Q10_SCALE,
                        "ramp_axis": axis,
                        "scale_q10": sc_q10,
                        "pos_x_q10": wx_q10 - along_q10 if axis == "x" else wx_q10,
                        "pos_y_q10": wy_q10 - along_q10 if axis == "y" else wy_q10,
                    }
                    nav = mb.build_dual_cell_nav_grids(
                        heights_q10=flat_heights,
                        grid_w=grid_w,
                        grid_d=grid_d,
                        cell_size_q10=cell_size_q10,
                        water_level_q10=water_level_q10,
                        nav_spec=nav_spec,
                        platforms=[plat],
                    )
                    self.assertEqual(bool(nav["pier_blocked"][1, 1]), should_block)
                    expected_cost = mb.COST_BLOCKED if should_block else mb.COST_BASE
                    self.assertEqual(int(nav["cost_l0"][1, 1]), expected_cost)


if __name__ == "__main__":
    unittest.main()
