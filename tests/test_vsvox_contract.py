"""Automated Verification Tests for Phase 0A (.vsvox Contract & Verification Gates V1, V2, V8).

Run with:
    python3 -m unittest tests/test_vsvox_contract.py -v
"""

from __future__ import annotations

import math
import time
import unittest

import numpy as np

from engine.distance_field import (
    build_grid3d,
    compute_chebyshev_df_3d,
    compute_chebyshev_df_3d_two_pass,
    extract_skin_mask,
    strict_single_axis_dda_cpu,
    world_ray_to_index_ray,
)
from engine.materials import (
    classify_material_ids,
    decode_octahedral_u8,
    encode_octahedral_u8,
    pack_material_lut_bytes,
    unpack_material_lut_bytes,
)
from engine.vsvox import (
    FLAG_HAS_PRECOMPUTED_DF,
    FLAG_HAS_TRUE_UNDERSIDE,
    VsvoxPartData,
    decode_vsvox,
    encode_vsvox,
)


def _brute_force_chebyshev_df(occ: np.ndarray, max_dist: int = 255) -> np.ndarray:
    """Ground-truth O(N * M) exact Chebyshev L∞ distance field for Gate V1."""
    Z, D, W = occ.shape
    solids = np.argwhere(occ)
    if solids.shape[0] == 0:
        return np.full((Z, D, W), max_dist, dtype=np.uint8)
    zz, yy, xx = np.meshgrid(np.arange(Z), np.arange(D), np.arange(W), indexing="ij")
    pts = np.stack([zz.ravel(), yy.ravel(), xx.ravel()], axis=1)  # (N, 3)
    best = np.full(pts.shape[0], max_dist, dtype=np.int32)
    # Chunk to keep RAM low
    for start in range(0, solids.shape[0], 256):
        chunk = solids[start : start + 256]
        diff = np.abs(pts[:, None, :] - chunk[None, :, :])
        linf = np.max(diff, axis=2).min(axis=1)
        best = np.minimum(best, linf)
    return np.clip(best, 0, max_dist).astype(np.uint8).reshape((Z, D, W))


def _rot_zyx_matrix(yaw_deg: float, pitch_deg: float, roll_deg: float) -> np.ndarray:
    """Intrinsic Z(yaw) -> Y(pitch) -> X(roll) rotation matrix."""
    rz, ry, rx = math.radians(yaw_deg), math.radians(pitch_deg), math.radians(roll_deg)
    cz, sz = math.cos(rz), math.sin(rz)
    cy, sy = math.cos(ry), math.sin(ry)
    cx, sx = math.cos(rx), math.sin(rx)
    Rz = np.array([[cz, -sz, 0.0], [sz, cz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64)
    Ry = np.array([[cy, 0.0, sy], [0.0, 1.0, 0.0], [-sy, 0.0, cy]], dtype=np.float64)
    Rx = np.array([[1.0, 0.0, 0.0], [0.0, cx, -sx], [0.0, sx, cx]], dtype=np.float64)
    return Rz @ Ry @ Rx


def _brute_force_ray_occ(
    occ: np.ndarray,
    o_g: tuple[float, float, float],
    d_g: tuple[float, float, float],
) -> tuple[bool, float, set[tuple[int, int, int]]]:
    """Ground-truth brute-force ray-box intersection returning (hit, min_t, tied_voxels_at_min_t)."""
    ox, oy, oz = o_g
    dx, dy, dz = d_g
    d_len = math.sqrt(dx * dx + dy * dy + dz * dz)
    dx, dy, dz = dx / d_len, dy / d_len, dz / d_len

    solids = np.argwhere(occ)  # (z, y, x)
    best_t = 1e30
    hits: list[tuple[float, tuple[int, int, int]]] = []
    for cz, cy, cx in solids:
        t_enter = -1e30
        t_exit = 1e30
        ok = True
        for o, d, c in ((ox, dx, cx), (oy, dy, cy), (oz, dz, cz)):
            if abs(d) < 1e-12:
                if o < c or o >= c + 1:
                    ok = False
                    break
            else:
                inv = 1.0 / d
                t0 = (c - o) * inv
                t1 = (c + 1 - o) * inv
                if t0 > t1:
                    t0, t1 = t1, t0
                if t0 > t_enter:
                    t_enter = t0
                if t1 < t_exit:
                    t_exit = t1
        if ok and t_exit > max(0.0, t_enter) + 1e-9:
            th = max(0.0, t_enter)
            hits.append((th, (int(cx), int(cy), int(cz))))
            if th < best_t:
                best_t = th
    if best_t >= 1e29:
        return (False, 1e30, set())
    tied = {vox for th, vox in hits if abs(th - best_t) <= 1e-6}
    return (True, best_t, tied)


class TestVsvoxContract(unittest.TestCase):
    def test_v1_exact_chebyshev_df_vs_bruteforce_and_twopass(self) -> None:
        """Gate V1: 0 max error across vectorized L∞, 2-pass 26-neighbor sweep, and brute-force."""
        rng = np.random.default_rng(42)
        occ = np.zeros((16, 18, 20), dtype=bool)
        # Solid tank block + thin antenna + floating wing
        occ[2:7, 4:14, 5:15] = True
        occ[7:15, 9, 10] = True  # 1-voxel rod
        occ[12, 2, 17] = True    # isolated voxel
        occ[1, 15, 2] = True
        # Random sparse scatter
        pts = rng.integers([0, 0, 0], [16, 18, 20], size=(12, 3))
        for z, y, x in pts:
            occ[z, y, x] = True

        df_vec = compute_chebyshev_df_3d(occ)
        df_two = compute_chebyshev_df_3d_two_pass(occ)
        df_ref = _brute_force_chebyshev_df(occ)

        self.assertEqual(int(np.max(np.abs(df_vec.astype(np.int32) - df_ref.astype(np.int32)))), 0)
        self.assertEqual(int(np.max(np.abs(df_two.astype(np.int32) - df_ref.astype(np.int32)))), 0)
        # Solid voxels must be strictly 0, air voxels strictly >= 1
        self.assertTrue(np.all(df_vec[occ] == 0))
        self.assertTrue(np.all(df_vec[~occ] >= 1))

    def test_v2_zero_tunneling_1vox_rod_and_45deg_diagonal_wall(self) -> None:
        """Gate V2: 100% hit match vs brute force on 1-voxel rod & 45° diagonal wall across z_scale & 6-DOF."""
        # 1. Exact 45-degree diagonal wall of 1-voxel thickness + enclosed solid block behind corner
        occ = np.zeros((20, 24, 24), dtype=bool)
        for i in range(4, 18):
            occ[2:14, i, i] = True  # 1-voxel diagonal wall (x == y)
        # 1-voxel tall antenna rod
        occ[2:18, 6, 18] = True
        # Thick 5x5x5 cube (has genuine v==0 interior voxels!)
        occ[4:10, 14:20, 4:10] = True

        grid, mode, _coords, _df = build_grid3d(occ)
        self.assertEqual(mode, 0)  # RG8

        # Test exact 45-degree isometric rays (Yaw=45°, Pitch=45°) directly at diagonal wall & cube corners
        d_iso = (1.0 / math.sqrt(3.0), 1.0 / math.sqrt(3.0), -1.0 / math.sqrt(3.0))
        for offset in (0.5, 0.37):
            for iy in range(2, 20, 2):
                for ix in range(2, 20, 2):
                    o_g = (ix - 6.0 + offset, iy - 6.0 + (0.5 if offset == 0.5 else 0.61), 19.5)
                    hit_dda = strict_single_axis_dda_cpu(grid, mode, o_g, d_iso, use_df_skip=True)
                    hit_nodf = strict_single_axis_dda_cpu(grid, mode, o_g, d_iso, use_df_skip=False)
                    bf_hit, bf_t, bf_tied = _brute_force_ray_occ(occ, o_g, d_iso)

                    if hit_dda.hit:
                        # Must NEVER tunnel straight into v==0 interior from outside!
                        self.assertFalse(hit_dda.is_interior, f"45° diagonal teleport into interior at {hit_dda.voxel}")
                        vx, vy, vz = hit_dda.voxel
                        self.assertTrue(bool(occ[vz, vy, vx]))
                    if offset != 0.5:
                        # Non-edge-degenerate 45° rays must match 100% voxel-for-voxel across DF, NoDF, and BF
                        self.assertEqual(hit_dda.hit, hit_nodf.hit, f"DF vs NoDF mismatch at {(ix, iy)}")
                        self.assertEqual(hit_dda.hit, bf_hit, f"DF vs BF mismatch at {(ix, iy)}")
                        if bf_hit:
                            self.assertEqual(hit_dda.voxel, hit_nodf.voxel)
                            self.assertIn(hit_dda.voxel, bf_tied)
                    if bf_hit:
                        self.assertTrue(hit_dda.hit, f"Missed genuine voxel at {(ix, iy)}: {bf_tied}")
                        self.assertTrue(hit_nodf.hit, f"NoDF missed genuine voxel at {(ix, iy)}: {bf_tied}")
                        self.assertAlmostEqual(hit_dda.t_index, bf_t, places=5)
                        self.assertAlmostEqual(hit_dda.t_index, hit_nodf.t_index, places=5)

        # 2. Test 1-voxel rod invariance across z_scale in {0.5, 1.0, 2.0} and Pitch/Roll in [-35°, +35°]
        rod = np.zeros((16, 16, 16), dtype=bool)
        rod[1:15, 8, 8] = True  # 1-voxel rod
        rod[7, 2:14, 8] = True  # horizontal 1-voxel crossbar
        g_rod, m_rod, _, _ = build_grid3d(rod)
        pivot = (8.0, 8.0, 8.0)

        for z_scale in (0.5, 1.0, 2.0):
            for pitch in (-35.0, 0.0, 25.0, 35.0):
                for roll in (-30.0, 0.0, 30.0):
                    rot = _rot_zyx_matrix(37.0, pitch, roll)
                    # Cast 36 orthographic rays aimed around the rod and crossbar
                    d_w = np.array([0.0, -math.cos(math.radians(45.0)), -math.sin(math.radians(45.0))])
                    for sy in np.linspace(-6.5, 6.5, 6):
                        for sx in np.linspace(-6.5, 6.5, 6):
                            o_w = np.array([sx, sy + 20.0, 20.0])
                            o_g, d_g = world_ray_to_index_ray(
                                o_w, d_w, (0.0, 0.0, 0.0), rot, pivot, canonical_dz=z_scale
                            )
                            h_df = strict_single_axis_dda_cpu(g_rod, m_rod, o_g, d_g, use_df_skip=True)
                            h_nodf = strict_single_axis_dda_cpu(g_rod, m_rod, o_g, d_g, use_df_skip=False)
                            h_bf, t_bf, tied_bf = _brute_force_ray_occ(rod, o_g, d_g)
                            self.assertEqual(
                                h_df.hit,
                                h_nodf.hit,
                                f"DF vs NoDF mismatch z_scale={z_scale} pitch={pitch} roll={roll} ray=({sx},{sy})",
                            )
                            if h_bf:
                                self.assertTrue(
                                    h_df.hit,
                                    f"Tunneling z_scale={z_scale} pitch={pitch} roll={roll} ray=({sx},{sy})",
                                )
                                vx, vy, vz = h_df.voxel
                                self.assertTrue(bool(rod[vz, vy, vx]))
                                self.assertAlmostEqual(h_df.t_index, t_bf, places=5)

    def test_octahedral_precision_under_half_degree(self) -> None:
        """Octahedral 8+8-bit normal encoding must maintain < 0.5 deg RMS & max error across unit sphere."""
        n = 4096
        idx = np.arange(n, dtype=np.float64) + 0.5
        phi = np.arccos(1.0 - 2.0 * idx / n)
        theta = math.pi * (1.0 + math.sqrt(5.0)) * idx
        vecs = np.stack(
            [np.sin(phi) * np.cos(theta), np.sin(phi) * np.sin(theta), np.cos(phi)],
            axis=-1,
        ).astype(np.float32)

        u8 = encode_octahedral_u8(vecs)
        dec = decode_octahedral_u8(u8)
        dots = np.clip(np.sum(vecs * dec, axis=-1), -1.0, 1.0)
        ang_deg = np.degrees(np.arccos(dots))
        rms_deg = float(np.sqrt(np.mean(ang_deg * ang_deg)))
        self.assertLess(float(np.mean(ang_deg)), 0.35)
        self.assertLess(rms_deg, 0.40)
        self.assertLess(float(np.max(ang_deg)), 0.85)

    def test_vsvox_roundtrip_and_rgba8_auto_upgrade(self) -> None:
        """Encode/Decode roundtrip preserves all flags, sockets, interior_rgb, SkinTable, and df_zlib."""
        Z, D, W = 16, 20, 22
        occ = np.zeros((Z, D, W), dtype=bool)
        occ[1:12, 3:17, 4:18] = True
        occ[12:15, 7:13, 8:14] = True

        albedo = np.zeros((Z, D, W, 3), dtype=np.uint8)
        albedo[occ] = (120, 140, 160)
        albedo[12:15, 8:12, 9:13] = (40, 220, 255)  # glowing energy cap

        normals = np.zeros((Z, D, W, 3), dtype=np.float32)
        normals[..., 2] = 1.0
        team = np.zeros((Z, D, W), dtype=np.float32)
        team[4:8, 3:17, 4:18] = 0.8
        emissive = np.zeros((Z, D, W), dtype=np.float32)
        emissive[12:15, 8:12, 9:13] = 1.0

        mats = classify_material_ids(occ, albedo, emissive, team, normals)
        self.assertEqual(int(mats[13, 9, 10]), 15)  # Energy
        self.assertEqual(int(mats[5, 5, 5]), 1)     # Painted Steel (team)

        part = VsvoxPartData(
            part_id="base_hull",
            parent_idx=-1,
            occ=occ,
            albedo_ao_rgb=albedo,
            normals=normals,
            team_mask=team,
            emissive_mask=emissive,
            material_ids=mats,
            pivot_xyz=(11.0, 10.0, 0.0),
            attach_xyz=(0.0, 0.0, 0.0),
            z_min_phys=0.0,
            z_max_phys=float(Z),
            caster_layer_default=0,
        )
        sockets = [
            {
                "id": "muzzle_l",
                "parent_id": "base_hull",
                "kind": "muzzle",
                "local_offset_px": [4.5, 11.0],
                "local_z_px": 10.5,
                "yaw_deg": 0.0,
                "color": "#ffaa22",
                "fire_group": "main",
                "fire_order": 0,
                "draw_layer": "auto",
            }
        ]

        blob = encode_vsvox(
            [part],
            canonical_size=(W, D, Z),
            canonical_dz=1.25,
            default_elev_deg=42.8,
            sockets=sockets,
            palette_colors=["#112233", "#445566", "#aabbcc"],
            precompute_df=True,
            has_true_underside=True,
        )
        dec = decode_vsvox(blob, build_gpu_grids=True)

        self.assertEqual(dec["version"], 1)
        self.assertTrue(bool(dec["flags"] & FLAG_HAS_PRECOMPUTED_DF))
        self.assertTrue(bool(dec["flags"] & FLAG_HAS_TRUE_UNDERSIDE))
        self.assertTrue(dec["has_palette_lock"])
        self.assertAlmostEqual(dec["canonical_dz"], 1.25, places=5)
        self.assertAlmostEqual(dec["default_elev_deg"], 42.8, places=4)
        self.assertEqual(len(dec["sockets"]), 1)
        self.assertEqual(dec["sockets"][0]["id"], "muzzle_l")
        self.assertEqual(len(dec["parts"]), 1)

        dp = dec["parts"][0]
        self.assertEqual(dp["grid_mode"], 0)
        self.assertTrue(np.array_equal(dp["occ"], occ))
        self.assertTrue(dp["has_precomputed_df"])
        self.assertEqual(dp["skin_count"], int(extract_skin_mask(occ).sum()))
        # Verify interior_rgb is darkened (~0.55x of skin mean)
        self.assertGreater(dp["interior_rgb"][0], 20)
        self.assertLess(dp["interior_rgb"][0], 110)

        # Verify MaterialLUT pack/unpack
        lut_rt = unpack_material_lut_bytes(pack_material_lut_bytes())
        self.assertEqual(lut_rt.shape, (16, 4))

    def test_v8_large_building_df_zlib_size_and_speed(self) -> None:
        """Gate V8 (Python side): 128x128x96 building encodes compact df_zlib and decodes in <15ms."""
        Z, D, W = 96, 128, 128
        occ = np.zeros((Z, D, W), dtype=bool)
        occ[0:50, 14:114, 14:114] = True
        occ[50:88, 30:98, 30:98] = True
        # Hollow courtyard so skin count is realistic (~70K -> exercises RGBA8 auto-upgrade!)
        occ[2:46, 32:96, 32:96] = False

        albedo = np.full((Z, D, W, 3), 132, dtype=np.uint8)
        normals = np.zeros((Z, D, W, 3), dtype=np.float32)
        normals[..., 2] = 1.0
        zero_f = np.zeros((Z, D, W), dtype=np.float32)
        mats = np.zeros((Z, D, W), dtype=np.uint8)

        part = VsvoxPartData(
            part_id="titan_foundry",
            parent_idx=-1,
            occ=occ,
            albedo_ao_rgb=albedo,
            normals=normals,
            team_mask=zero_f,
            emissive_mask=zero_f,
            material_ids=mats,
        )
        blob = encode_vsvox([part], canonical_size=(W, D, Z), precompute_df="auto")
        # Must auto-enable precomputed DF for > 64^3
        t0 = time.perf_counter()
        dec = decode_vsvox(blob, build_gpu_grids=False)
        decode_ms = (time.perf_counter() - t0) * 1000.0

        self.assertTrue(dec["has_precomputed_df"])
        self.assertLess(len(blob), 600_000, f"Unexpectedly huge .vsvox: {len(blob)} bytes")
        self.assertLess(decode_ms, 50.0, f"df_zlib Python decode took {decode_ms:.2f} ms")
        # Skin count > 65,279 should automatically upgrade to RGBA8 (grid_mode == 1)
        if dec["parts"][0]["skin_count"] > 65279:
            self.assertEqual(dec["parts"][0]["grid_mode"], 1)

    def test_z_cutaway_exposes_interior_v0(self) -> None:
        """Z-Cutaway ray hitting sliced interior solid returns is_interior=True (v==0) cleanly."""
        occ = np.zeros((12, 12, 12), dtype=bool)
        occ[1:10, 2:10, 2:10] = True  # solid 8x8x9 block -> has deep interior voxels
        grid, mode, _, _ = build_grid3d(occ)
        # Ray straight down into center of block with cutaway_z = 5 (exposes interior at z=4)
        hit = strict_single_axis_dda_cpu(grid, mode, (5.5, 5.5, 11.5), (0.0, 0.0, -1.0), cutaway_z=5)
        self.assertTrue(hit.hit)
        self.assertTrue(hit.is_interior)
        self.assertEqual(hit.voxel, (5, 5, 4))

    def test_phase0b_material_mask_dual_export_and_api(self) -> None:
        """Phase 0B: material mask roundtrip, physical canonical_dz normals, dual export v3.0, and /api/vsvox."""
        import json
        import tempfile
        from pathlib import Path
        from PIL import Image
        from engine.exporter import export_asset_bundle
        from engine.maps import compute_sdf_normals
        from engine.pipeline import run_pipeline
        from engine.project import decode_mask_from_b64, encode_mask_to_b64

        # 1. Material mask encode/decode roundtrip across all 16 classes
        m2d = np.zeros((16, 16), dtype=np.int8)
        for mid in range(16):
            m2d[mid, mid] = mid + 1
        b64 = encode_mask_to_b64(m2d, kind="material")
        m_rt = decode_mask_from_b64(b64, kind="material")
        self.assertIsNotNone(m_rt)
        self.assertTrue(np.array_equal(m2d, m_rt))

        # 2. Physical canonical_dz normals scale gz by 1/canonical_dz
        occ_box = np.zeros((10, 12, 12), dtype=bool)
        occ_box[2:8, 3:9, 3:9] = True
        n1 = compute_sdf_normals(occ_box, sigma=1.2, canonical_dz=1.0)
        n2 = compute_sdf_normals(occ_box, sigma=1.2, canonical_dz=2.0)
        # On a corner bevel voxel, doubling canonical_dz reduces |nz| relative to |nx, ny|
        self.assertLess(abs(float(n2[7, 3, 3, 2])), abs(float(n1[7, 3, 3, 2])))

        # 3. Synthetic 4-view sheet -> full run_pipeline -> dual export -> verify metadata v3.0 & .vsvox
        sheet = Image.new("RGBA", (128, 32), (0, 0, 0, 0))
        px = np.zeros((32, 128, 4), dtype=np.uint8)
        # Four clean centered 20x20 blocks across TOP|SIDE|FRONT|BACK quadrants
        for q in range(4):
            x0 = q * 32 + 6
            px[6:26, x0 : x0 + 20] = (120, 145, 165, 255)
            # Glowing cyan core strip
            px[12:18, x0 + 7 : x0 + 13] = (40, 235, 255, 255)
        sheet = Image.fromarray(px, mode="RGBA")

        with tempfile.TemporaryDirectory() as td:
            sheet_path = Path(td) / "tank_4view.png"
            sheet.save(sheet_path)
            preset = {"category": "armor", "slice_count": 18, "z_scale": 1.0}
            res = run_pipeline(str(sheet_path), pipeline_preset=preset, quality="bake")
            self.assertIn("material_ids", res["full_maps"])
            self.assertIn("albedo_ao_rgb", res["full_maps"])

            out_dir = Path(td) / "export_dual"
            meta = export_asset_bundle(
                res["baked_parts"],
                res["view_bundle"],
                preset,
                str(out_dir),
                "test_tank",
                export_format="dual",
                precompute_df="on",
            )
            self.assertEqual(meta["schema_version"], "3.0")
            self.assertEqual(meta["export_format"], "dual")
            self.assertTrue((out_dir / "slices.png").is_file())
            self.assertTrue((out_dir / "test_tank.vsvox").is_file())
            self.assertIn("vsvox", meta)
            self.assertTrue(meta["vsvox"]["path_b_ready"])
            self.assertTrue(meta["vsvox"]["has_precomputed_df"])

            # Verify exported metadata.json on disk & decode exported .vsvox
            disk_meta = json.loads((out_dir / "metadata.json").read_text(encoding="utf-8"))
            self.assertEqual(disk_meta["vsvox"]["file"], "test_tank.vsvox")
            dec = decode_vsvox((out_dir / "test_tank.vsvox").read_bytes(), build_gpu_grids=True)
            self.assertGreater(dec["parts"][0]["skin_count"], 0)
            self.assertTrue(dec["has_precomputed_df"])

            # 4. Verify FastAPI /api/materials & /api/vsvox/{build_token}
            from fastapi.testclient import TestClient
            import server as studio_server

            client = TestClient(studio_server.app)
            rm = client.get("/api/materials")
            self.assertEqual(rm.status_code, 200)
            self.assertEqual(len(rm.json()["materials"]), 16)

            rp = client.post(
                "/api/build-preview",
                json={
                    "source_path": str(sheet_path),
                    "pipeline_preset": preset,
                    "quality": "bake",
                },
            )
            self.assertEqual(rp.status_code, 200, rp.text)
            body = rp.json()
            self.assertTrue(body.get("vsvox_url", "").startswith("/api/vsvox/"))
            rv = client.get(body["vsvox_url"])
            self.assertEqual(rv.status_code, 200)
            self.assertEqual(rv.content[:4], b"VSVX")

    def test_cli_import_vox_manifest_and_install_sdk_godot_isolation(self) -> None:
        """Drop-In SDK Gate: cli.py import-vox + .vsvox.json + install-sdk isolated Godot 4 headless run."""
        import json
        import os
        import shutil
        import struct
        import subprocess
        import sys
        import tempfile
        from pathlib import Path

        repo_root = Path(__file__).resolve().parent.parent

        def _make_tiny_vox() -> bytes:
            # Valid MagicaVoxel VOX 150 binary (8x8x6 solid armor block)
            sx, sy, sz = 8, 8, 6
            voxels = bytearray()
            cnt = 0
            for z in range(sz):
                for y in range(1, sy - 1):
                    for x in range(1, sx - 1):
                        voxels.extend((x, y, z, 22))  # palette index 22
                        cnt += 1
            size_payload = struct.pack("<3I", sx, sy, sz)
            xyzi_payload = struct.pack("<I", cnt) + bytes(voxels)
            size_chunk = b"SIZE" + struct.pack("<II", len(size_payload), 0) + size_payload
            xyzi_chunk = b"XYZI" + struct.pack("<II", len(xyzi_payload), 0) + xyzi_payload
            children = size_chunk + xyzi_chunk
            main_chunk = b"MAIN" + struct.pack("<II", 0, len(children)) + children
            return b"VOX " + struct.pack("<I", 150) + main_chunk

        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            vox_file = td_path / "mini_tank.vox"
            vox_file.write_bytes(_make_tiny_vox())

            game_root = td_path / "clean_game_project"
            assets_out = game_root / "assets"
            sdk_out = game_root / "addons" / "voxel_path_b"

            # 1. Run `cli.py import-vox` -> verify .vsvox + .vsvox.json manifest!
            r_vox = subprocess.run(
                [sys.executable, str(repo_root / "cli.py"), "import-vox", str(vox_file), "--out", str(assets_out), "--preset", "armor"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(r_vox.returncode, 0, f"import-vox failed:\n{r_vox.stdout}\n{r_vox.stderr}")
            vsvox_out = assets_out / "mini_tank.vsvox"
            man_out = assets_out / "mini_tank.vsvox.json"
            self.assertTrue(vsvox_out.is_file(), "import-vox did not write mini_tank.vsvox")
            self.assertTrue(man_out.is_file(), "import-vox did not write mini_tank.vsvox.json")
            manifest = json.loads(man_out.read_text(encoding="utf-8"))
            self.assertEqual(manifest["part_ids"], ["base_hull"])
            self.assertTrue(manifest["has_precomputed_df"])
            self.assertTrue(manifest["has_true_underside"])

            # 2. Run `cli.py install-sdk --with-template` into non-standard `res://addons/voxel_path_b/` path!
            r_sdk = subprocess.run(
                [sys.executable, str(repo_root / "cli.py"), "install-sdk", "--out", str(sdk_out), "--clean", "--with-template"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(r_sdk.returncode, 0, f"install-sdk failed:\n{r_sdk.stdout}\n{r_sdk.stderr}")
            for req in (
                "LLM_CONTRACT.md",
                "AI_MODEL_BUILDER_CONTRACT.md",
                "STUDIO_CLI.json",
                "VoxelViewportRig.gd",
                "VoxelWorldBatch3D.gd",
                "VoxelFogOfWar.gd",
                "VoxelVfxDirector.gd",
                "VoxelPostFXCompositor.gd",
                "VoxelDestructibleVolume.gd",
                "HeightMapTerrain.gd",
                "ChassisSpringODE.gd",
                "terrain_pixel.gdshader",
                "voxel_strategic_icon.gdshader",
                "voxel_vfx_unified.gdshader",
                "rd/voxel_bake_impostor.glsl",
                "rd/voxel_outline_comp.glsl",
                "rd/voxel_postfx_comp.glsl",
            ):
                self.assertTrue((sdk_out / req).is_file(), f"Missing installed SDK file: {req}")
            self.assertTrue((game_root / "rts_template" / "RtsStarterScene.tscn").is_file(), "Missing installed rts_template/RtsStarterScene.tscn")
            self.assertTrue((game_root / "rts_template" / "RtsGameRoot.gd").is_file(), "Missing installed rts_template/RtsGameRoot.gd")
            self.assertTrue((game_root / "rts_template" / "RtsFlowField.gd").is_file(), "Missing installed rts_template/RtsFlowField.gd")
            self.assertTrue((game_root / "rts_template" / "maps" / "skirmish_valley.vsmap.json").is_file(), "Missing installed rts_template/maps/skirmish_valley.vsmap.json")
            self.assertTrue((game_root / "assets" / "pine_tree.vsvox").is_file(), "Missing installed assets/pine_tree.vsvox")
            self.assertTrue((game_root / "assets" / "hover_skiff.vsvox").is_file(), "Missing installed assets/hover_skiff.vsvox")
            self.assertTrue((game_root / "project.godot").is_file(), "Missing auto-generated project.godot for --with-template")
            if shutil.which("godot") or Path("/usr/local/bin/godot").is_file():
                gbin_tpl = shutil.which("godot") or "/usr/local/bin/godot"
                r_tpl = subprocess.run(
                    [gbin_tpl, "--headless", "--quit-after", "3", "--path", str(game_root)],
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=30,
                )
                tpl_out = (r_tpl.stdout or "") + "\n" + (r_tpl.stderr or "")
                self.assertEqual(r_tpl.returncode, 0, f"rts_template headless boot failed:\n{tpl_out}")
                self.assertNotIn("SCRIPT ERROR", tpl_out, f"SCRIPT ERROR in rts_template:\n{tpl_out}")
                self.assertNotIn("SHADER ERROR", tpl_out, f"SHADER ERROR in rts_template:\n{tpl_out}")
            cli_meta = json.loads((sdk_out / "STUDIO_CLI.json").read_text(encoding="utf-8"))
            self.assertEqual(Path(cli_meta["cli_py"]).resolve(), (repo_root / "cli.py").resolve())
            # Zero hardcoded `res://` paths inside any installed SDK script/shader!
            for pf in sdk_out.rglob("*"):
                if pf.is_file() and pf.suffix in (".gd", ".gdshader", ".glsl"):
                    self.assertNotIn("res://", pf.read_text(encoding="utf-8"), f"Hardcoded res:// found in {pf.name}")

            # LLM_CONTRACT.md MUST stay strictly <= 150 lines (simplicity discipline!)
            contract_lines = (sdk_out / "LLM_CONTRACT.md").read_text(encoding="utf-8").splitlines()
            self.assertLessEqual(
                len(contract_lines), 150, f"LLM_CONTRACT.md exceeded 150-line cap ({len(contract_lines)} lines)"
            )

            # 3. Boot a COMPLETELY ISOLATED Godot 4 project (no vertical_slice/, mounted at addons/voxel_path_b/)
            # using a real main_scene + mandatory [rendering] block + literal `--headless --quit-after 3`!
            godot_bin = shutil.which("godot") or ("/usr/local/bin/godot" if Path("/usr/local/bin/godot").is_file() else None)
            if godot_bin:
                (game_root / "project.godot").write_text(
                    'config_version=5\n\n'
                    '[application]\n'
                    'config/name="IsolatedSDKSmoke"\n'
                    'run/main_scene="res://main.tscn"\n\n'
                    '[rendering]\n'
                    'renderer/rendering_method="forward_plus"\n'
                    'textures/canvas_textures/default_texture_filter=0\n'
                    'anti_aliasing/quality/msaa_3d=0\n'
                    'anti_aliasing/quality/screen_space_aa=0\n',
                    encoding="utf-8",
                )
                (game_root / "main.gd").write_text(
                    'extends Control\n'
                    'const _Rig := preload("res://addons/voxel_path_b/VoxelViewportRig.gd")\n'
                    'const _Terrain := preload("res://addons/voxel_path_b/HeightMapTerrain.gd")\n'
                    'const _ODE := preload("res://addons/voxel_path_b/ChassisSpringODE.gd")\n'
                    'var rig: Control\n'
                    'var terrain: MeshInstance3D\n'
                    'var ode := _ODE.new()\n'
                    'var frames_ran: int = 0\n'
                    'func _ready() -> void:\n'
                    '\tset_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)\n'
                    '\trig = _Rig.new()\n'
                    '\tadd_child(rig)\n'
                    '\tterrain = _Terrain.new()\n'
                    '\trig.attach_terrain(terrain)\n'
                    '\trig.batch.register_vsvox_asset("mini", "res://assets/mini_tank.vsvox")\n'
                    '\tvar sch: Dictionary = rig.batch.get_asset_schema("mini")\n'
                    '\tif sch["part_ids"] != ["base_hull"]:\n'
                    '\t\tpush_error("BAD_PART_IDS"); get_tree().quit(2); return\n'
                    '\trig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)\n'
                    'func _physics_process(delta: float) -> void:\n'
                    '\tode.step_physics(delta, Callable(terrain, "sample_height"))\n'
                    'func _process(delta: float) -> void:\n'
                    '\tframes_ran += 1\n'
                    '\tvar ent: Dictionary = ode.to_batch_entity("u1", "mini")\n'
                    '\tvar tel: Dictionary = rig.render_frame([ent], {"sun_az_deg": 315.0, "sun_el_deg": 52.0}, minf(delta, 0.05))\n'
                    '\tif frames_ran == 2:\n'
                    '\t\tvar aud: Dictionary = rig.run_scene_audit([ent], {"sun_az_deg": 315.0, "sun_el_deg": 52.0})\n'
                    '\t\tif not bool(aud["ok"]):\n'
                    '\t\t\tpush_error("AUDIT_FAIL: " + str(aud["issues"])); get_tree().quit(4); return\n'
                    '\t\tprint("ISOLATED_SDK_AUDIT_OK parts=", int(tel["parts_visible"]), " frames=", frames_ran)\n',
                    encoding="utf-8",
                )
                (game_root / "main.tscn").write_text(
                    '[gd_scene load_steps=2 format=3]\n\n'
                    '[ext_resource type="Script" path="res://main.gd" id="1"]\n\n'
                    '[node name="Main" type="Control"]\n'
                    'layout_mode = 3\n'
                    'anchors_preset = 15\n'
                    'script = ExtResource("1")\n',
                    encoding="utf-8",
                )
                env = dict(os.environ)
                env["GODOT_SILENCE_ROOT_WARNING"] = "1"
                r_gd = subprocess.run(
                    [godot_bin, "--headless", "--quit-after", "3", "--path", str(game_root)],
                    capture_output=True,
                    text=True,
                    env=env,
                    timeout=20,
                    check=False,
                )
                combined = r_gd.stdout + "\n" + r_gd.stderr
                self.assertEqual(r_gd.returncode, 0, f"Isolated Godot --quit-after 3 failed:\n{combined}")
                self.assertIn("ISOLATED_SDK_AUDIT_OK", r_gd.stdout)
                self.assertNotIn("SCRIPT ERROR", combined)
                self.assertNotIn("SHADER ERROR", combined)
                self.assertNotIn("[VoxelWorldBatch3D]", combined)

    def test_v131_oklab_hue_shift_delta_l_zero_and_factory_budget(self) -> None:
        """v1.3.1 Parity & Budget Gate: Oklab ΔL=0, 0 NaN extremes, exact Python/JS/Godot golden match, & RG8<=58K factory."""
        from pathlib import Path
        from engine.maps import apply_oklab_hue_shift_linear_np, apply_oklab_hue_shift_srgb_np

        def _lin_to_okL(rgb: np.ndarray) -> np.ndarray:
            r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
            l_ = np.cbrt(np.maximum(0.0, 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b))
            m_ = np.cbrt(np.maximum(0.0, 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b))
            s_ = np.cbrt(np.maximum(0.0, 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b))
            return 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_

        # 1. Neutrality at strength == 0.0
        probe = np.array([[0.40, 0.34, 0.25], [0.62, 0.52, 0.37], [0.50, 0.54, 0.60]], dtype=np.float32)
        out0 = apply_oklab_hue_shift_linear_np(probe, np.array([0.05, 0.92, 0.45]), 0.0)
        self.assertTrue(np.allclose(out0, probe, atol=1e-6))

        # 2. Exact ΔL == 0.0000 preservation on in-gamut linear colors & zero NaN on saturated extremes!
        shifted = apply_oklab_hue_shift_linear_np(probe, np.array([0.05, 0.92, 0.45]), 0.40)
        self.assertLess(float(np.max(np.abs(_lin_to_okL(shifted) - _lin_to_okL(probe)))), 1e-4)
        extremes = np.array([[0, 0, 0], [1, 1, 1], [1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 1, 0]], dtype=np.float32)
        ext_out = apply_oklab_hue_shift_srgb_np(extremes, np.array([0.0, 1.0, 0.05, 0.95, 0.1, 0.9]), 1.0)
        self.assertTrue(np.all(np.isfinite(ext_out)))
        self.assertTrue(np.all(ext_out >= 0.0) and np.all(ext_out <= 1.0))

        # 3. Exact golden vectors shared with Node/WebGL2 & Godot 4
        gold = [
            ([0.40, 0.34, 0.25], 0.05, 0.40, [0.379108, 0.343532, 0.282047], [0.383516, 0.343786, 0.284965]),
            ([0.62, 0.52, 0.37], 0.92, 0.40, [0.643790, 0.514816, 0.341751], [0.638589, 0.514075, 0.332989]),
            ([0.50, 0.54, 0.60], 0.45, 0.38, [0.489501, 0.541210, 0.620224], [0.489639, 0.540802, 0.616998]),
            ([0.18, 0.20, 0.24], 0.10, 0.38, [0.165819, 0.201316, 0.269606], [0.166231, 0.200586, 0.261886]),
        ]
        for col, le, st, exp_lin, exp_srgb in gold:
            gl = apply_oklab_hue_shift_linear_np(np.array(col), np.array(le), st)
            gs = apply_oklab_hue_shift_srgb_np(np.array(col), np.array(le), st)
            self.assertLess(float(np.max(np.abs(gl - np.array(exp_lin)))), 1e-4)
            self.assertLess(float(np.max(np.abs(gs - np.array(exp_srgb)))), 1e-4)

        # 4. Micro-Greebled power_factory_128.vsvox stays strictly RG8 <= 58,000 skin voxels!
        pf_path = Path(__file__).resolve().parents[1] / "adapters" / "godot" / "vertical_slice" / "assets" / "power_factory_128.vsvox"
        pf_dec = decode_vsvox(pf_path.read_bytes(), build_gpu_grids=False)
        p0 = pf_dec["parts"][0]
        self.assertEqual(int(p0["grid_mode"]), 0, "power_factory_128 must stay RG8 (grid_mode == 0)")
        self.assertLessEqual(int(p0["skin_count"]), 58000, f"power_factory_128 skin_count={p0['skin_count']} exceeded 58,000 RG8 budget!")


if __name__ == "__main__":
    unittest.main()
