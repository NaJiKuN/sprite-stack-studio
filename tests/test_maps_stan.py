"""Gate G-STAN falsification unit tests for Structure-Tensor Guided Anisotropic Voxel Normals (ST-AN)."""

from __future__ import annotations

import unittest

import numpy as np

from engine.maps import compute_sdf_normals


def _skin_mask(occ: np.ndarray) -> np.ndarray:
    p = np.pad(occ, 1, mode="constant", constant_values=False)
    adj_air = (
        (~p[:-2, 1:-1, 1:-1])
        | (~p[2:, 1:-1, 1:-1])
        | (~p[1:-1, :-2, 1:-1])
        | (~p[1:-1, 2:, 1:-1])
        | (~p[1:-1, 1:-1, :-2])
        | (~p[1:-1, 1:-1, 2:])
    )
    return occ & adj_air


def _angle_deg(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    dots = np.sum(a * b, axis=-1)
    return np.degrees(np.arccos(np.clip(dots, -1.0, 1.0)))


def _gw_mbg_face_curvature(
    normals: np.ndarray,
    lo: int,
    hi: int,
    axis: int,
    sign: int,
) -> np.ndarray:
    """Compute exact GW-MBG mean curvature H on a cube face (size 16x16) with edge-perpendicular pairing."""
    size = hi - lo + 1
    face_n = np.zeros(3, dtype=np.float64)
    face_n[2 - axis] = float(sign)
    # Tangent axes (u_ax, v_ax) in (z, y, x) order -> note normal channels are (x, y, z)
    axes_zyx = [a for a in (0, 1, 2) if a != axis]
    u_ax, v_ax = axes_zyx[0], axes_zyx[1]
    fixed_idx = hi if sign > 0 else lo

    # Map zyx axis index to (x, y, z) vector component index
    def _pos_vec(z: int, y: int, x: int) -> np.ndarray:
        return np.array([float(x), float(y), float(z)], dtype=np.float64)

    H_map = np.zeros((size, size), dtype=np.float64)
    for ui in range(size):
        for vi in range(size):
            coord = [0, 0, 0]
            coord[axis] = fixed_idx
            coord[u_ax] = lo + ui
            coord[v_ax] = lo + vi
            n_c = normals[coord[0], coord[1], coord[2]].astype(np.float64)

            # GW-MBG flat-face early-out
            if abs(float(np.dot(n_c, face_n))) > 0.995:
                H_map[ui, vi] = 0.0
                continue

            def _tangent_pair(t_ax: int, t_i: int) -> tuple[np.ndarray, np.ndarray]:
                c_m = list(coord)
                c_p = list(coord)
                if t_i == 0:
                    # Edge voxel pairs perpendicular side-face voxel (c - face_n) with interior neighbor
                    c_m[axis] = fixed_idx - sign
                    c_p[t_ax] = coord[t_ax] + 1
                elif t_i == size - 1:
                    c_m[t_ax] = coord[t_ax] - 1
                    c_p[axis] = fixed_idx - sign
                else:
                    c_m[t_ax] = coord[t_ax] - 1
                    c_p[t_ax] = coord[t_ax] + 1
                p_m = _pos_vec(*c_m)
                p_p = _pos_vec(*c_p)
                n_m = normals[c_m[0], c_m[1], c_m[2]].astype(np.float64)
                n_p = normals[c_p[0], c_p[1], c_p[2]].astype(np.float64)
                return 0.5 * (p_p - p_m), 0.5 * (n_p - n_m)

            tu, nu = _tangent_pair(u_ax, ui)
            tv, nv = _tangent_pair(v_ax, vi)
            e_val = float(np.dot(tu, tu))
            f_val = float(np.dot(tu, tv))
            g_val = float(np.dot(tv, tv))
            l_val = float(np.dot(nu, tu))
            m_val = 0.5 * (float(np.dot(nu, tv)) + float(np.dot(nv, tu)))
            n_val = float(np.dot(nv, tv))
            det = max(1e-8, e_val * g_val - f_val * f_val)
            H_map[ui, vi] = 0.5 * (e_val * n_val - 2.0 * f_val * m_val + g_val * l_val) / det
    return H_map


class TestMapsSTAN(unittest.TestCase):
    """Falsification tests for ST-AN (Gate G-STAN)."""

    def test_01_six_cube_faces_exact_interior_and_edge_curvature(self) -> None:
        """ALL 6 faces of 16x16x16 mat=2 cube: [2..13] < 0.5 deg, 1-px edge H >= +0.30, interior H < 0.02."""
        occ = np.zeros((22, 22, 22), dtype=bool)
        lo, hi = 3, 18  # 16x16x16 cube
        occ[lo : hi + 1, lo : hi + 1, lo : hi + 1] = True
        mats = np.full(occ.shape, 2, dtype=np.uint8)
        normals = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mats)

        # Verify unit length on all occupied voxels
        norms = np.linalg.norm(normals[occ], axis=-1)
        self.assertTrue(np.allclose(norms, 1.0, atol=1e-5))

        faces = [
            ("+Z", 0, +1, np.array([0.0, 0.0, 1.0])),
            ("-Z", 0, -1, np.array([0.0, 0.0, -1.0])),
            ("+Y", 1, +1, np.array([0.0, 1.0, 0.0])),
            ("-Y", 1, -1, np.array([0.0, -1.0, 0.0])),
            ("+X", 2, +1, np.array([1.0, 0.0, 0.0])),
            ("-X", 2, -1, np.array([-1.0, 0.0, 0.0])),
        ]
        for label, axis, sign, target in faces:
            fixed = hi if sign > 0 else lo
            sl = [slice(lo + 2, hi - 1)] * 3  # [2..13] in local 0..15 coordinates
            sl[axis] = fixed
            interior_n = normals[tuple(sl)]
            max_err = float(_angle_deg(interior_n, target).max())
            self.assertLess(max_err, 0.5, f"Face {label} [2..13] max error {max_err:.4f} deg >= 0.5")

            h_map = _gw_mbg_face_curvature(normals, lo, hi, axis=axis, sign=sign)
            edge_min = float(
                min(h_map[0, :].min(), h_map[-1, :].min(), h_map[:, 0].min(), h_map[:, -1].min())
            )
            int_max = float(np.abs(h_map[2:14, 2:14]).max())
            self.assertGreaterEqual(
                edge_min, 0.30, f"Face {label} 1-px edge H min {edge_min:.4f} < +0.30"
            )
            self.assertLess(int_max, 0.02, f"Face {label} [2..13] interior H max {int_max:.4f} >= 0.02")

    def test_02_sloped_armor_zero_zebra_and_1vox_fin_noncollapse(self) -> None:
        """2:1 sloped armor (x + 2z <= 30, mat=2) has < 5 deg adj diff; 1-vox fins do not collapse to +Z."""
        occ = np.zeros((18, 16, 34), dtype=bool)
        zz, yy, xx = np.indices(occ.shape)
        occ = (xx >= 2) & (yy >= 2) & (yy < 14) & (zz >= 2) & ((xx - 2) + 2 * (zz - 2) <= 30)
        mats = np.full(occ.shape, 2, dtype=np.uint8)
        normals = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mats)

        # Sample top-slope surface pixels along the central Y slice away from end borders
        slope_normals = []
        for x in range(6, 26):
            zs = np.nonzero(occ[:, 8, x])[0]
            self.assertGreater(zs.size, 0)
            slope_normals.append(normals[int(zs[-1]), 8, x])
        slope_arr = np.asarray(slope_normals, dtype=np.float32)
        adj_diff = _angle_deg(slope_arr[:-1], slope_arr[1:])
        self.assertLess(float(adj_diff.max()), 5.0, f"2:1 slope zebra striping max adj diff {adj_diff.max():.3f} deg")

        # 1-vox thin fin in YZ plane: front/back edges and adjacent fin pixels must NOT collapse to (0, 0, +1)
        occ_fin = np.zeros((16, 16, 16), dtype=bool)
        occ_fin[2:14, 4:12, 8] = True
        mats_fin = np.full(occ_fin.shape, 2, dtype=np.uint8)
        n_fin = compute_sdf_normals(occ_fin, sigma=1.4, canonical_dz=1.0, material_ids=mats_fin)
        # Front edge (y=11) and 1 voxel behind it (y=10) should point +Y, not collapse to (0, 0, +1)
        self.assertGreater(float(n_fin[8, 11, 8, 1]), 0.90)
        self.assertGreater(float(n_fin[8, 10, 8, 1]), 0.90)
        self.assertLess(abs(float(n_fin[8, 10, 8, 2])), 0.10)
        # Back edge (y=4) and y=5 should point -Y
        self.assertLess(float(n_fin[8, 4, 8, 1]), -0.90)
        self.assertLess(float(n_fin[8, 5, 8, 1]), -0.90)

    def test_03_metallic_sphere_and_soft_materials_smooth(self) -> None:
        """R=12 metallic sphere (mat=2) mean error < 2.5 deg; Glass/Foliage/Organic {4,8,10} stay smooth."""
        occ = np.zeros((32, 32, 32), dtype=bool)
        zz, yy, xx = np.indices(occ.shape)
        c = 16.0
        occ = (xx - c) ** 2 + (yy - c) ** 2 + (zz - c) ** 2 <= 12.0 ** 2
        mats = np.full(occ.shape, 2, dtype=np.uint8)
        normals = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mats)

        skin = _skin_mask(occ)
        sz, sy, sx = np.nonzero(skin)
        analytical = np.stack([sx - c, sy - c, sz - c], axis=-1).astype(np.float32)
        analytical /= np.linalg.norm(analytical, axis=-1, keepdims=True)
        mean_err = float(_angle_deg(normals[sz, sy, sx], analytical).mean())
        self.assertLess(mean_err, 2.5, f"R=12 sphere mean normal error {mean_err:.3f} deg >= 2.5")

        # Soft/organic/glass materials {4, 8, 10} disable w_flat & w_crease (remain on g_l)
        occ_c = np.zeros((16, 16, 16), dtype=bool)
        occ_c[2:14, 2:14, 2:14] = True
        for soft_id in (4, 8, 10):
            m_soft = np.full(occ_c.shape, soft_id, dtype=np.uint8)
            n_soft = compute_sdf_normals(occ_c, sigma=1.4, canonical_dz=1.0, material_ids=m_soft)
            # At 2 voxels from cube edge (z=13, y=8, x=4), g_l is tilted slightly outward (not snapped 0.0000)
            self.assertGreater(abs(float(n_soft[13, 8, 4, 0])), 0.05)

    def test_04_thin_barrel_cylindrical_normals(self) -> None:
        """2x16x2 thin barrel (mat_id=12) cylindrical side normal error < 4 deg."""
        occ = np.zeros((12, 24, 12), dtype=bool)
        occ[5:7, 4:20, 5:7] = True
        mats = np.full(occ.shape, 12, dtype=np.uint8)
        normals = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mats)

        # Evaluate mid-barrel cross sections (y=8..15) away from barrel end-caps
        barrel_n = normals[5:7, 8:16, 5:7]
        inv_s2 = 1.0 / np.sqrt(2.0)
        ideal = np.array(
            [
                [[-inv_s2, 0.0, -inv_s2], [inv_s2, 0.0, -inv_s2]],
                [[-inv_s2, 0.0, inv_s2], [inv_s2, 0.0, inv_s2]],
            ],
            dtype=np.float32,
        )
        max_err = float(_angle_deg(barrel_n, ideal[:, None, :, :]).max())
        self.assertLess(max_err, 4.0, f"2x16x2 barrel side max error {max_err:.3f} deg >= 4.0")

    def test_05_material_boundary_isolation(self) -> None:
        """Armor (mat_id=1) adjacent to emissive core (mat_id=15) shifts < 2 deg across BOTH materials."""
        # Case A: Flush 2x2x2 emissive core inlaid into top face of 16x16x16 armor block
        occ = np.zeros((22, 22, 22), dtype=bool)
        occ[3:19, 3:19, 3:19] = True
        skin = _skin_mask(occ)
        mat_all_armor = np.full(occ.shape, 1, dtype=np.uint8)
        mat_with_core = mat_all_armor.copy()
        mat_with_core[17:19, 10:12, 10:12] = 15

        n_a = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mat_all_armor)
        n_b = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mat_with_core)
        max_shift_flush = float(_angle_deg(n_a[skin], n_b[skin]).max())
        self.assertLess(max_shift_flush, 2.0, f"Flush core shift {max_shift_flush:.4f} deg >= 2.0")

        # Case B: Flush half-split 16^3 cube (x<11 mat=1, x>=11 mat=15): < 2 deg shift + flat top [2..13] < 0.5 deg
        mat_half = mat_all_armor.copy()
        mat_half[:, :, 11:] = 15
        n_half = compute_sdf_normals(occ, sigma=1.4, canonical_dz=1.0, material_ids=mat_half)
        max_shift_half = float(_angle_deg(n_a[skin], n_half[skin]).max())
        self.assertLess(max_shift_half, 2.0, f"Flush half-split shift {max_shift_half:.4f} deg >= 2.0")
        top_err_half = float(_angle_deg(n_half[18, 5:17, 5:17], np.array([0.0, 0.0, 1.0])).max())
        self.assertLess(top_err_half, 0.5, f"Half-split top [2..13] error {top_err_half:.4f} deg >= 0.5")

        # Case C: Protruding 4x4x2 emissive core mounted on armor block (BOTH mat=1 and mat=15 skin)
        occ_p = np.zeros((24, 22, 22), dtype=bool)
        occ_p[3:19, 3:19, 3:19] = True
        occ_p[19:21, 9:13, 9:13] = True
        skin_p = _skin_mask(occ_p)
        mp_a = np.full(occ_p.shape, 1, dtype=np.uint8)
        mp_b = mp_a.copy()
        mp_b[19:21, 9:13, 9:13] = 15

        np_a = compute_sdf_normals(occ_p, sigma=1.4, canonical_dz=1.0, material_ids=mp_a)
        np_b = compute_sdf_normals(occ_p, sigma=1.4, canonical_dz=1.0, material_ids=mp_b)
        max_shift_prot = float(_angle_deg(np_a[skin_p], np_b[skin_p]).max())
        self.assertLess(max_shift_prot, 2.0, f"Protruding core shift {max_shift_prot:.4f} deg >= 2.0")

    def test_06_legacy_sigma_zero_anisotropic_false_and_canonical_dz(self) -> None:
        """Verify sigma=0.0 raw diffs, anisotropic=False, empty occ, and canonical_dz consistency."""
        occ = np.zeros((18, 18, 18), dtype=bool)
        occ[2:16, 2:16, 2:16] = True

        # sigma=0.0 returns exact raw outward finite differences
        n_raw = compute_sdf_normals(occ, sigma=0.0)
        # Edge voxel (15, 8, 2) has (-1, 0, +1) normalized -> (-0.7071, 0, +0.7071)
        expected_edge = np.array([-1.0, 0.0, 1.0], dtype=np.float32) / np.sqrt(2.0)
        self.assertTrue(np.allclose(n_raw[15, 8, 2], expected_edge, atol=1e-5))
        # Deep interior falls back to (0, 0, +1)
        self.assertTrue(np.allclose(n_raw[8, 8, 8], [0.0, 0.0, 1.0], atol=1e-6))

        # canonical_dz=2.0 scales raw gz by 0.5 identically across g_raw, g_s, g_l
        n_raw_dz2 = compute_sdf_normals(occ, sigma=0.0, canonical_dz=2.0)
        expected_edge_dz2 = np.array([-1.0, 0.0, 0.5], dtype=np.float32)
        expected_edge_dz2 /= np.linalg.norm(expected_edge_dz2)
        self.assertTrue(np.allclose(n_raw_dz2[15, 8, 2], expected_edge_dz2, atol=1e-5))

        # ST-AN with canonical_dz=2.0 snaps flat +Z face interior cleanly
        n_stan_dz2 = compute_sdf_normals(occ, sigma=1.4, canonical_dz=2.0)
        self.assertLess(float(_angle_deg(n_stan_dz2[15, 5:13, 5:13], np.array([0.0, 0.0, 1.0])).max()), 0.5)
        # ST-AN with canonical_dz=0.5 snaps flat +Z face interior cleanly
        n_stan_dz05 = compute_sdf_normals(occ, sigma=1.4, canonical_dz=0.5)
        self.assertLess(float(_angle_deg(n_stan_dz05[15, 4:14, 4:14], np.array([0.0, 0.0, 1.0])).max()), 0.5)

        # anisotropic=False preserves isotropic Gaussian smoothing
        n_iso = compute_sdf_normals(occ, sigma=1.4, anisotropic=False)
        # 2 voxels inside edge on isotropic sigma=1.4 is visibly tilted (> 2 deg)
        self.assertGreater(float(_angle_deg(n_iso[15, 8, 4], np.array([0.0, 0.0, 1.0]))), 2.0)

        # Empty occupancy returns unit +Z normals cleanly
        n_empty = compute_sdf_normals(np.zeros((4, 4, 4), dtype=bool))
        self.assertEqual(n_empty.shape, (4, 4, 4, 3))
        self.assertTrue(np.allclose(n_empty, [0.0, 0.0, 1.0], atol=1e-6))


if __name__ == "__main__":
    unittest.main()
