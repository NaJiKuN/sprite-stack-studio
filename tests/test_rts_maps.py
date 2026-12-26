"""Comprehensive verification suite for Commit M1 (`vsmap/1` RTS maps + HeightMapTerrain Q22.10)."""

from __future__ import annotations

import base64
import copy
import json
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import map_builder as mb

CANONICAL_MAP = REPO_ROOT / "adapters" / "godot" / "rts_template" / "maps" / "skirmish_valley.vsmap.json"
GODOT_PROJECT = REPO_ROOT / "adapters" / "godot"


class TestRtsMaps(unittest.TestCase):
    def test_half_away_from_zero_rounding_parity(self) -> None:
        # Must match GDScript `int(round(x * 1024.0))` on BOTH positive and negative half-steps!
        self.assertEqual(mb.float_to_q10(0.00048828125), 1)
        self.assertEqual(mb.float_to_q10(-0.00048828125), -1)
        self.assertEqual(mb.float_to_q10(0.00146484375), 2)
        self.assertEqual(mb.float_to_q10(-0.00146484375), -2)
        self.assertEqual(mb.float_to_q10(0.0), 0)
        self.assertEqual(mb.float_to_q10(-10.0), -10240)

    def test_canonical_skirmish_valley_map_valid_and_bridge_geometry(self) -> None:
        self.assertTrue(CANONICAL_MAP.is_file(), f"Missing canonical map: {CANONICAL_MAP}")
        mdata = mb.load_rts_map(CANONICAL_MAP)
        report = mb.validate_rts_map(mdata)
        self.assertTrue(report["ok"], f"skirmish_valley validation failed: {report}")
        self.assertEqual(report["dual_cells"], [128, 128])
        self.assertEqual(report["platform_count"], 2)
        self.assertLessEqual(float(report["symmetry_mae_vox"]), 0.001)
        self.assertLessEqual(float(report["q10_fim_parity_pct"]), 0.1)

        # Verify pier-hidden abutment vertices at x = +-64 AND x = +-56 sit at z = 24.0 (0-vox chasm at x = +-60!)
        hq = mb.decode_heights_q10_b64(mdata["heights_q10_i32_zlib_b64"], mdata["heights_q10_bytes"]).reshape(
            (mdata["grid_d"], mdata["grid_w"])
        )
        # x = -64 -> ix = 56; x = -56 -> ix = 57; x = +56 -> ix = 71; x = +64 -> ix = 72
        # y = +28 -> iy = 67..68 (span_0 covers y in [+8..+48] -> iy in [65..70])
        for iy in (66, 67, 68, 69):
            for ix in (56, 57, 71, 72):
                self.assertEqual(int(hq[iy, ix]), 24 * 1024, f"Abutment vertex ({ix},{iy}) != 24.0 vox")
            # Under-bridge center channel (x = 0 -> ix = 64) sits at riverbed -6.0 vox
            self.assertEqual(int(hq[iy, 64]), -6 * 1024)

        # Verify lean 5-key nav_spec contract
        self.assertEqual(
            set(mdata["nav_spec"].keys()),
            {"slope_tan2_q20", "pier_block_local_x", "water_block_q10", "sun_az_bam", "sun_tan_el_q10"},
        )

    def test_four_biomes_by_player_counts_valid(self) -> None:
        biomes = ("desert", "arctic", "archipelago", "urban_ruins")
        for biome in biomes:
            for players in (2, 3, 4, 6, 8):
                with self.subTest(biome=biome, players=players):
                    mdata = mb.generate_rts_map(
                        name=f"{biome}_{players}p",
                        biome=biome,
                        players=players,
                        seed=101 + players,
                        grid_w=129,
                        grid_d=129,
                    )
                    rep = mb.validate_rts_map(mdata)
                    self.assertTrue(rep["ok"], f"{biome}/{players}p failed: {rep}")
                    self.assertLessEqual(float(rep["build_area_parity_pct"]), 2.0)
                    self.assertLessEqual(float(rep["q10_fim_parity_pct"]), 4.0)
                    if players in (2, 4, 8):
                        self.assertLessEqual(float(rep["symmetry_mae_vox"]), 0.5)

    def test_negative_falsification_validators(self) -> None:
        base = mb.generate_rts_map(name="neg_base", biome="desert", players=2, seed=7)

        # 1. Blocked bridge portal -> FAIL
        bad_bridge = copy.deepcopy(base)
        hq = mb.decode_heights_q10_b64(bad_bridge["heights_q10_i32_zlib_b64"], bad_bridge["heights_q10_bytes"]).reshape(
            (129, 129)
        )
        # Drop wall around bridge portals (`ix in [50..56]`) into deep water -> blocks portals & splits spawns!
        hq[:, 52:57] = -20 * 1024
        bad_bridge["heights_q10_i32_zlib_b64"], _ = mb.encode_heights_q10_b64(hq)
        rep1 = mb.validate_rts_map(bad_bridge)
        self.assertFalse(rep1["ok"])

        # 2. Asymmetric terrain -> FAIL
        bad_asym = copy.deepcopy(base)
        hq2 = mb.decode_heights_q10_b64(bad_asym["heights_q10_i32_zlib_b64"], bad_asym["heights_q10_bytes"]).reshape(
            (129, 129)
        )
        hq2[:, :60] += 10 * 1024
        bad_asym["heights_q10_i32_zlib_b64"], _ = mb.encode_heights_q10_b64(hq2)
        rep2 = mb.validate_rts_map(bad_asym)
        self.assertFalse(rep2["ok"])
        self.assertTrue(any("symmetry MAE" in e for e in rep2["errors"]))

        # 3. Truncated 400-byte zlib stream -> FAIL
        bad_trunc = copy.deepcopy(base)
        comp = base64.b64decode(bad_trunc["heights_q10_i32_zlib_b64"])
        bad_trunc["heights_q10_i32_zlib_b64"] = base64.b64encode(comp[:400]).decode("ascii")
        self.assertFalse(mb.validate_rts_map(bad_trunc)["ok"])

        # 4. Oversized decompressed payload (`expected + 64` bytes) -> FAIL
        bad_over = copy.deepcopy(base)
        raw_over = np.zeros(129 * 129 + 16, dtype="<i4").tobytes()
        bad_over["heights_q10_i32_zlib_b64"] = base64.b64encode(zlib.compress(raw_over)).decode("ascii")
        self.assertFalse(mb.validate_rts_map(bad_over)["ok"])

        # 5. Oversized Base64 zip-bomb -> FAIL
        bad_b64 = copy.deepcopy(base)
        bad_b64["heights_q10_i32_zlib_b64"] = "A" * (mb.rfc1950_max_b64_len(bad_b64["heights_q10_bytes"]) + 100)
        self.assertFalse(mb.validate_rts_map(bad_b64)["ok"])

        # 6. grid_w = 4096 out of [2..513] -> FAIL
        bad_dim = copy.deepcopy(base)
        bad_dim["grid_w"] = 4096
        self.assertFalse(mb.validate_rts_map(bad_dim)["ok"])

    def test_cli_generate_and_validate_map(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_p = Path(td) / "cli_arctic_4p.vsmap.json"
            r1 = subprocess.run(
                [
                    sys.executable,
                    str(REPO_ROOT / "cli.py"),
                    "generate-map",
                    "--biome",
                    "arctic",
                    "--players",
                    "4",
                    "--seed",
                    "99",
                    "--out",
                    str(out_p),
                    "--json",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(r1.returncode, 0, r1.stderr + r1.stdout)
            j1 = json.loads(r1.stdout)
            self.assertTrue(j1["ok"])

            r2 = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "validate-map", str(out_p), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(r2.returncode, 0, r2.stderr + r2.stdout)
            j2 = json.loads(r2.stdout)
            self.assertTrue(j2["ok"])

    def test_godot_headless_roundtrip_513_noisy_truncation_and_sync(self) -> None:
        """Live Godot --headless test verifying exact <i4 Q10 roundtrip, noisy 513x513 RFC-1950,
        negative riverbed -10.0 (-10240), decompress_dynamic(expected+1) truncation/oversize guard,
        stamp_crater_q10/flatten_footprint_q10 _clipmap_mode, and legacy float API _terrain_ver sync."""
        with tempfile.TemporaryDirectory() as td:
            td_p = Path(td)
            # Build canonical map + negative -10.0 riverbed check
            m129 = mb.load_rts_map(CANONICAL_MAP)
            hq129 = mb.decode_heights_q10_b64(m129["heights_q10_i32_zlib_b64"], m129["heights_q10_bytes"])
            hq129[0] = -10240  # Exact -10.0 negative signed <i4 riverbed test
            m129["heights_q10_i32_zlib_b64"], m129["heights_q10_bytes"] = mb.encode_heights_q10_b64(hq129)
            p_in = td_p / "in_129.vsmap.json"
            p_out = td_p / "out_129.vsmap.json"
            mb.save_rts_map(m129, p_in)

            # Build incompressible noisy 513x513 map (worst-case RFC-1950 stored-block bound!)
            rng = np.random.default_rng(12345)
            noisy_h = rng.integers(-12000, 48000, size=(513 * 513,), dtype="<i4")
            noisy_s = rng.integers(0, 256, size=(64 * 64 * 4,), dtype=np.uint8)
            h513_b64, h513_bytes = mb.encode_heights_q10_b64(noisy_h)
            s513_b64, s513_bytes = mb.encode_splat_rgba8_b64(noisy_s)
            m513 = {
                "schema": "vsmap/1",
                "name": "noisy_513",
                "biome": "desert",
                "players": 2,
                "seed": 1,
                "grid_w": 513,
                "grid_d": 513,
                "cell_size_q10": 8192,
                "water_level_q10": 0,
                "heights_q10_bytes": h513_bytes,
                "heights_q10_i32_zlib_b64": h513_b64,
                "splat_size": 64,
                "splat_rgba8_bytes": s513_bytes,
                "splat_rgba8_zlib_b64": s513_b64,
                "biome_colors": mb.BIOME_CONFIGS["desert"]["colors"],
                "platforms": [],
            }
            p_513 = td_p / "noisy_513.vsmap.json"
            mb.save_rts_map(m513, p_513)

            # Truncated 400-byte stream + oversized expected+64 stream + zip-bomb
            p_trunc = td_p / "trunc.vsmap.json"
            m_tr = copy.deepcopy(m129)
            comp = base64.b64decode(m_tr["heights_q10_i32_zlib_b64"])
            m_tr["heights_q10_i32_zlib_b64"] = base64.b64encode(comp[:400]).decode("ascii")
            mb.save_rts_map(m_tr, p_trunc)

            p_over = td_p / "over.vsmap.json"
            m_ov = copy.deepcopy(m129)
            raw_ov = np.zeros(129 * 129 + 16, dtype="<i4").tobytes()
            m_ov["heights_q10_i32_zlib_b64"] = base64.b64encode(zlib.compress(raw_ov)).decode("ascii")
            mb.save_rts_map(m_ov, p_over)

            p_bomb = td_p / "bomb.vsmap.json"
            m_bm = copy.deepcopy(m129)
            m_bm["heights_q10_i32_zlib_b64"] = "A" * (mb.rfc1950_max_b64_len(m_bm["heights_q10_bytes"]) + 128)
            mb.save_rts_map(m_bm, p_bomb)

            gd_script = td_p / "verify_m1.gd"
            gd_script.write_text(
                f'''extends SceneTree
const HMT := preload("res://voxel_path_b/HeightMapTerrain.gd")

func _init() -> void:
	var t := HMT.new()
	# 1. Exact roundtrip 129x129 including negative signed -10240 (-10.0)
	var r1: Dictionary = t.load_map("{p_in.as_posix()}")
	if not bool(r1.get("ok", false)):
		push_error("load_map 129 failed: " + str(r1))
		quit(2)
		return
	if int(t.heights_q10[0]) != -10240:
		push_error("Signed i32 riverbed mismatch: got %d expected -10240" % int(t.heights_q10[0]))
		quit(3)
		return
	if not t.save_map("{p_out.as_posix()}"):
		push_error("save_map failed")
		quit(4)
		return

	# 2. Truncated 400B, oversized expected+64B, and Base64 zip-bomb MUST FAIL without mutating terrain!
	var prev_ver: int = t.get_terrain_version()
	if bool(t.load_map("{p_trunc.as_posix()}").get("ok", false)):
		push_error("Truncated zlib stream was wrongly accepted!")
		quit(5)
		return
	if bool(t.load_map("{p_over.as_posix()}").get("ok", false)):
		push_error("Oversized decompressed stream was wrongly accepted!")
		quit(6)
		return
	if bool(t.load_map("{p_bomb.as_posix()}").get("ok", false)):
		push_error("Base64 zip-bomb was wrongly accepted!")
		quit(7)
		return
	if t.get_terrain_version() != prev_ver:
		push_error("Failed load_map mutated terrain version!")
		quit(8)
		return

	# 3. Incompressible noisy 513x513 acceptance + _clipmap_mode coalescing on stamp_crater_q10/flatten_footprint_q10
	var r513: Dictionary = t.load_map("{p_513.as_posix()}")
	if not bool(r513.get("ok", false)) or not t.is_clipmap_mode():
		push_error("Noisy 513x513 load or clipmap mode failed: " + str(r513))
		quit(9)
		return
	var v_before: int = t.get_terrain_version()
	var cr: Dictionary = t.stamp_crater_q10(0, 0, 20480, 6144, 1536)
	if not bool(cr.get("vertex_deformed", false)) or t.get_terrain_version() <= v_before or not t._height_dirty:
		push_error("stamp_crater_q10 clipmap/version check failed")
		quit(10)
		return
	t.flush_gpu_height_if_dirty()
	var v_fl: int = t.get_terrain_version()
	t.flatten_footprint_q10(65536, 65536, 16384, 16384, 18432, 8192)
	if t.get_terrain_version() <= v_fl or not t._height_dirty:
		push_error("flatten_footprint_q10 clipmap/version check failed")
		quit(11)
		return

	# 4. Legacy float APIs (carve_river_channel + set_water_level + add_platform) MUST sync heights_q10 & _terrain_ver!
	var t2 := HMT.new()
	t2.build_demo_terrain()
	var v0: int = t2.get_terrain_version()
	t2.carve_river_channel(-64.0, 34.0, 8.5, 10.0, 0.0)
	var v1: int = t2.get_terrain_version()
	if v1 <= v0 or not t2.is_flooded(0.0, -64.0):
		push_error("carve_river_channel q10/wet_mask sync failed")
		quit(12)
		return
	t2.set_water_level(4.0)
	var v2: int = t2.get_terrain_version()
	if v2 <= v1 or t2.water_level_q10 != 4096:
		push_error("set_water_level q10/ver sync failed")
		quit(13)
		return
	t2.add_platform({{"id": "p_test", "min_xy": Vector2(-32, -16), "max_xy": Vector2(32, 16), "deck_z": 24.0}})
	if t2.get_terrain_version() <= v2:
		push_error("add_platform _terrain_ver increment failed")
		quit(14)
		return

	t.cleanup_gpu(); t2.cleanup_gpu()
	t.free(); t2.free()
	print("PASS M1_GODOT_HEADLESS")
	quit(0)
''',
                encoding="utf-8",
            )
            res = subprocess.run(
                ["godot", "--headless", "--quit", "--path", str(GODOT_PROJECT), "--script", str(gd_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, f"Godot headless M1 check failed:\n{res.stdout}\n{res.stderr}")
            self.assertIn("PASS M1_GODOT_HEADLESS", res.stdout)

            # Verify ZERO integer diff on heights_q10 after Python -> Godot -> Python roundtrip!
            m_rt = mb.load_rts_map(p_out)
            hq_rt = mb.decode_heights_q10_b64(m_rt["heights_q10_i32_zlib_b64"], m_rt["heights_q10_bytes"])
            np.testing.assert_array_equal(hq_rt, hq129)


if __name__ == "__main__":
    unittest.main()
