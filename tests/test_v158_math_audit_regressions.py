"""Regression tests for v1.5.8 math audit fixes in engine/map_builder.py (MP-1, MP-3) and engine/vsvox.py (MP-2, MP-4)."""

from __future__ import annotations

import math
import struct
import sys
import tracemalloc
import unittest
import zlib
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import map_builder as mb
from engine import vsvox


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

    @staticmethod
    def _make_4x4x4_vsvox(palette_colors: list[str] | None = None) -> bytes:
        occ = np.zeros((4, 4, 4), dtype=bool)
        occ[1:3, 1:3, 1:3] = True
        albedo = np.full((4, 4, 4, 3), 128, dtype=np.uint8)
        normals = np.zeros((4, 4, 4, 3), dtype=np.float32)
        normals[..., 2] = 1.0
        zero_f = np.zeros((4, 4, 4), dtype=np.float32)
        part = vsvox.VsvoxPartData(
            part_id="box",
            parent_idx=-1,
            occ=occ,
            albedo_ao_rgb=albedo,
            normals=normals,
            team_mask=zero_f,
            emissive_mask=zero_f,
        )
        return vsvox.encode_vsvox(
            [part],
            canonical_size=(4, 4, 4),
            palette_colors=palette_colors,
            precompute_df=True,
        )

    @staticmethod
    def _replace_first_part_occ_zlib(blob: bytes, new_occ_zlib: bytes) -> bytes:
        hdr = struct.unpack_from(vsvox._HEADER_FMT, blob, 0)
        parts_offset = hdr[11]
        (pid_len,) = struct.unpack_from("<H", blob, parts_offset)
        part_fixed_fmt = "<IhHHHfffffffffBBbHffBfHBHBBBBBI"
        part_fixed_sz = struct.calcsize(part_fixed_fmt)
        fixed_off = parts_offset + 2 + pid_len
        fields = list(struct.unpack_from(part_fixed_fmt, blob, fixed_off))
        old_occ_len = fields[-1]
        fields[-1] = len(new_occ_zlib)
        occ_start = fixed_off + part_fixed_sz
        occ_end = occ_start + old_occ_len
        return blob[:fixed_off] + struct.pack(part_fixed_fmt, *fields) + new_occ_zlib + blob[occ_end:]

    def test_mp2_vsvox_zlib_bomb_rejected(self) -> None:
        """MP-2: bounded RFC-1950 decompression rejects zlib bombs and truncated/corrupt streams."""
        valid = self._make_4x4x4_vsvox()
        dec = vsvox.decode_vsvox(valid)
        self.assertEqual(len(dec["parts"]), 1)

        bomb = zlib.compress(b"\x00" * 2097152, 9)
        bomb_blob = self._replace_first_part_occ_zlib(valid, bomb)
        tracemalloc.start()
        try:
            with self.assertRaises(ValueError):
                vsvox.decode_vsvox(bomb_blob)
            _cur, peak = tracemalloc.get_traced_memory()
        finally:
            tracemalloc.stop()
        self.assertLess(peak, 512 * 1024, f"zlib bomb expanded unexpectedly: peak={peak} bytes")

        # Truncated valid zlib stream (missing Adler-32 trailer)
        hdr = struct.unpack_from(vsvox._HEADER_FMT, valid, 0)
        parts_offset = hdr[11]
        (pid_len,) = struct.unpack_from("<H", valid, parts_offset)
        part_fixed_fmt = "<IhHHHfffffffffBBbHffBfHBHBBBBBI"
        part_fixed_sz = struct.calcsize(part_fixed_fmt)
        fixed_off = parts_offset + 2 + pid_len
        old_occ_len = struct.unpack_from(part_fixed_fmt, valid, fixed_off)[-1]
        occ_start = fixed_off + part_fixed_sz
        valid_occ_zlib = valid[occ_start : occ_start + old_occ_len]

        for bad_name, bad_payload in (
            ("truncated_trailer", valid_occ_zlib[:-2]),
            ("corrupt_header", b"\x00\x01\x02\x03"),
        ):
            with self.subTest(case=bad_name):
                bad_blob = self._replace_first_part_occ_zlib(valid, bad_payload)
                with self.assertRaises(ValueError):
                    vsvox.decode_vsvox(bad_blob)

        # Backwards compatibility: every .vsvox asset under adapters/godot decodes cleanly
        godot_vsvox = sorted((REPO_ROOT / "adapters" / "godot").rglob("*.vsvox"))
        self.assertGreater(len(godot_vsvox), 0)
        for path in godot_vsvox:
            with self.subTest(asset=str(path.relative_to(REPO_ROOT))):
                parsed = vsvox.decode_vsvox(path.read_bytes(), build_gpu_grids=False)
                self.assertGreater(len(parsed["parts"]), 0)

    def test_mp4_vsvox_truncated_palette_raises_value_error(self) -> None:
        """MP-4: truncated palette count or RGB triplets raise ValueError, not IndexError/struct.error."""
        valid = self._make_4x4x4_vsvox(palette_colors=["#112233", "#445566", "#778899"])
        dec = vsvox.decode_vsvox(valid)
        self.assertEqual(dec["palette_rgb"], [(0x11, 0x22, 0x33), (0x44, 0x55, 0x66), (0x77, 0x88, 0x99)])

        hdr = struct.unpack_from(vsvox._HEADER_FMT, valid, 0)
        palette_offset = hdr[13]
        self.assertGreater(palette_offset, 0)

        for cut_name, end_pos in (
            ("inside_count", palette_offset + 1),
            ("mid_triplet", palette_offset + 2 + 4),
            ("one_byte_short", palette_offset + 2 + 3 * 3 - 1),
        ):
            with self.subTest(case=cut_name):
                with self.assertRaises(ValueError):
                    vsvox.decode_vsvox(valid[:end_pos])


if __name__ == "__main__":
    unittest.main()
