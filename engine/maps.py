"""Core PBR & Shading Baker — ultra-fast pure vectorized NumPy (SDF normals, visibility-aware projection, AO, masks)."""

from __future__ import annotations

from typing import Any

import numpy as np
from PIL import Image

from .materials import classify_material_ids
from .project import decode_mask_dict
from .palette import resolve_active_palette_colors, snap_rgb_pts_oklab
from .slice_patch import diffuse_nearest_occupied_rgb
from .types import ViewBundle, VoxelVolume


def _sample_z_rows(H: int, Z: int) -> np.ndarray:
    """Map voxel z in [0..Z-1] (0=bottom, Z-1=top) to elevation row [H-1..0] (0=top, H-1=bottom)."""
    if Z <= 1:
        return np.array([max(0, H // 2)], dtype=np.int32)
    return np.clip(np.round(np.linspace(H - 1, 0, Z)), 0, max(0, H - 1)).astype(np.int32)


def _gaussian_kernel_1d(sigma: float) -> np.ndarray:
    if sigma <= 0.0:
        return np.array([1.0], dtype=np.float32)
    radius = max(1, int(np.ceil(2.0 * sigma)))
    x = np.arange(-radius, radius + 1, dtype=np.float32)
    k = np.exp(-0.5 * (x / float(sigma)) ** 2)
    k /= np.sum(k)
    return k.astype(np.float32)


def _convolve1d_symmetric(arr: np.ndarray, kernel: np.ndarray, axis: int) -> np.ndarray:
    """Fast in-place symmetric 1D convolution along `axis` with zero-padding (air outside)."""
    r = len(kernel) // 2
    if r == 0:
        return arr.astype(np.float32, copy=True)

    pad_width = [(0, 0)] * arr.ndim
    pad_width[axis] = (r, r)
    padded = np.pad(arr, pad_width, mode="constant", constant_values=0.0)

    n = arr.shape[axis]
    sl_a: list[slice] = [slice(None)] * arr.ndim
    sl_b: list[slice] = [slice(None)] * arr.ndim

    # Center tap
    sl_a[axis] = slice(r, r + n)
    out = padded[tuple(sl_a)] * float(kernel[r])
    tmp = np.empty_like(out)

    # Exploit Gaussian symmetry: k[r - d] == k[r + d]
    for d in range(1, r + 1):
        w = float(kernel[r + d])
        sl_a[axis] = slice(r - d, r - d + n)
        sl_b[axis] = slice(r + d, r + d + n)
        np.add(padded[tuple(sl_a)], padded[tuple(sl_b)], out=tmp)
        tmp *= w
        out += tmp

    return out


def _gaussian_blur_3d(field: np.ndarray, sigma: float) -> np.ndarray:
    if sigma <= 0.0:
        return field.astype(np.float32, copy=True)
    kernel = _gaussian_kernel_1d(sigma)
    tmp = _convolve1d_symmetric(field, kernel, axis=0)
    tmp = _convolve1d_symmetric(tmp, kernel, axis=1)
    tmp = _convolve1d_symmetric(tmp, kernel, axis=2)
    return tmp


def _smoothstep(edge0: float, edge1: float, x: np.ndarray) -> np.ndarray:
    """Hermite smoothstep supporting both ascending and descending edge thresholds."""
    t = np.clip((x - np.float32(edge0)) / np.float32(edge1 - edge0), 0.0, 1.0)
    return (t * t * (3.0 - 2.0 * t)).astype(np.float32, copy=False)


def _outward_grad_3d(field: np.ndarray, dz_eff: float) -> np.ndarray:
    """Compute outward-pointing central finite differences (occupied=1 toward air=0)."""
    padded = np.pad(field, 1, mode="constant", constant_values=0.0)
    gx = padded[1:-1, 1:-1, :-2] - padded[1:-1, 1:-1, 2:]
    gy = padded[1:-1, :-2, 1:-1] - padded[1:-1, 2:, 1:-1]
    gz = padded[:-2, 1:-1, 1:-1] - padded[2:, 1:-1, 1:-1]
    if abs(dz_eff - 1.0) > 1e-4:
        gz = gz * np.float32(1.0 / dz_eff)
    return np.stack((gx, gy, gz), axis=-1).astype(np.float32, copy=False)


def _normalize_vecs(vecs: np.ndarray, fallback_z: bool = True) -> tuple[np.ndarray, np.ndarray]:
    """Normalize (..., 3) float32 vectors, returning (unit_vecs, raw_norms)."""
    norms = np.sqrt(np.sum(vecs * vecs, axis=-1))
    valid = norms > 1e-6
    inv = np.zeros_like(norms)
    np.divide(1.0, norms, out=inv, where=valid)
    unit = vecs * inv[..., None]
    if fallback_z:
        unit[..., 2] = np.where(valid, unit[..., 2], 1.0)
    return unit.astype(np.float32, copy=False), norms


def _apply_bilateral_material_grad(
    occ: np.ndarray,
    skin: np.ndarray,
    material_ids: np.ndarray,
    g_raw: np.ndarray,
    g_s: np.ndarray,
) -> None:
    """Refine g_s in-place on material-boundary skin voxels via normalized 3x3x3 bilateral filtering of g_raw."""
    mats = np.asarray(material_ids)
    if mats.shape != occ.shape:
        return
    p_occ = np.pad(occ, 1, mode="constant", constant_values=False)
    p_mat = np.pad(mats, 1, mode="constant", constant_values=-1)
    has_diff = skin & (
        (p_occ[:-2, 1:-1, 1:-1] & (p_mat[:-2, 1:-1, 1:-1] != mats))
        | (p_occ[2:, 1:-1, 1:-1] & (p_mat[2:, 1:-1, 1:-1] != mats))
        | (p_occ[1:-1, :-2, 1:-1] & (p_mat[1:-1, :-2, 1:-1] != mats))
        | (p_occ[1:-1, 2:, 1:-1] & (p_mat[1:-1, 2:, 1:-1] != mats))
        | (p_occ[1:-1, 1:-1, :-2] & (p_mat[1:-1, 1:-1, :-2] != mats))
        | (p_occ[1:-1, 1:-1, 2:] & (p_mat[1:-1, 1:-1, 2:] != mats))
    )
    zz, yy, xx = np.nonzero(has_diff)
    if zz.size == 0:
        return

    mc = mats[zz, yy, xx]
    ks3 = np.exp(-0.5 * (np.array([-1.0, 0.0, 1.0], dtype=np.float32) / 0.75) ** 2)
    ks3 /= np.sum(ks3)

    p_graw = np.pad(g_raw, ((1, 1), (1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0.0)
    acc = np.zeros((zz.size, 3), dtype=np.float32)
    wsum = np.zeros(zz.size, dtype=np.float32)
    for dz in (-1, 0, 1):
        wz = float(ks3[dz + 1])
        for dy in (-1, 0, 1):
            wzy = wz * float(ks3[dy + 1])
            for dx in (-1, 0, 1):
                w_sp = np.float32(wzy * float(ks3[dx + 1]))
                no = p_occ[zz + 1 + dz, yy + 1 + dy, xx + 1 + dx]
                nm = p_mat[zz + 1 + dz, yy + 1 + dy, xx + 1 + dx]
                w = np.where(no & (nm != mc), np.float32(0.2) * w_sp, w_sp)
                acc += p_graw[zz + 1 + dz, yy + 1 + dy, xx + 1 + dx] * w[:, None]
                wsum += w

    g_s[zz, yy, xx] = acc / np.maximum(wsum[:, None], np.float32(1e-6))


def compute_sdf_normals(
    occ: np.ndarray,
    sigma: float = 1.4,
    canonical_dz: float = 1.0,
    material_ids: np.ndarray | None = None,
    anisotropic: bool = True,
) -> np.ndarray:
    """Compute outward-pointing physical unit normals using ST-AN or isotropic Gaussian SDF.

    Args:
        occ: Boolean voxel occupancy of shape (Z, D, W).
        sigma: Gaussian smoothing sigma in voxels (<= 0.0 disables smoothing for raw diffs).
        canonical_dz: Physical Z thickness per voxel slice (divides gz before normalizing
            so SkinTable normals are true physical unit vectors under Gate 2.1).
        material_ids: Optional uint8/int array of shape (Z, D, W) with 4-bit Material IDs (0..15).
            Materials {4, 8, 10} (Glass, Foliage, Organic) remain on smooth isotropic normals;
            material boundaries apply 3x3x3 bilateral weighting (w_mat = 0.2).
        anisotropic: Enables Structure-Tensor Guided Anisotropic Voxel Normals (ST-AN) when
            sigma > 0.0; set False to preserve legacy single-scale isotropic smoothing.

    Returns:
        float32 array of shape (Z, D, W, 3) containing unit (nx, ny, nz) where
        +X is right, +Y is front, +Z is up.
    """
    occ_b = np.asarray(occ, dtype=bool)
    dz_eff = float(canonical_dz) if float(canonical_dz) > 1e-4 else 1.0

    if not occ_b.any():
        normals = np.zeros(occ_b.shape + (3,), dtype=np.float32)
        normals[..., 2] = 1.0
        return normals

    occ_f = occ_b.astype(np.float32)
    sig_val = float(sigma) if sigma is not None else 0.0
    if sig_val <= 0.0 or not anisotropic:
        field = _gaussian_blur_3d(occ_f, sig_val) if sig_val > 0.0 else occ_f
        grad = _outward_grad_3d(field, dz_eff)
        normals, _ = _normalize_vecs(grad, fallback_z=True)
        return normals

    # ST-AN: multi-scale gradients (raw, short sigma=0.75, long sigma=1.45)
    g_raw = _outward_grad_3d(occ_f, dz_eff)
    g_s = _outward_grad_3d(_gaussian_blur_3d(occ_f, 0.75), dz_eff)
    g_l = _outward_grad_3d(_gaussian_blur_3d(occ_f, 1.45), dz_eff)

    p_occ = np.pad(occ_b, 1, mode="constant", constant_values=False)
    adj_air = (
        (~p_occ[:-2, 1:-1, 1:-1])
        | (~p_occ[2:, 1:-1, 1:-1])
        | (~p_occ[1:-1, :-2, 1:-1])
        | (~p_occ[1:-1, 2:, 1:-1])
        | (~p_occ[1:-1, 1:-1, :-2])
        | (~p_occ[1:-1, 1:-1, 2:])
    )
    skin = occ_b & adj_air
    if not skin.any():
        normals, _ = _normalize_vecs(g_l, fallback_z=True)
        return normals

    if material_ids is not None:
        _apply_bilateral_material_grad(occ_b, skin, material_ids, g_raw, g_s)

    g_s_hat, norm_s = _normalize_vecs(g_s, fallback_z=False)
    # Strictly mask structure tensor by active gradient magnitude to prevent (0,0,+1) interior poisoning
    w_grad = (occ_b & (norm_s > 0.05)).astype(np.float32)

    sigma_j = 0.70
    den = np.maximum(np.float32(1e-4), _gaussian_blur_3d(w_grad, sigma_j))

    sz, sy, sx = np.nonzero(skin)
    J_skin = np.empty((sz.size, 3, 3), dtype=np.float32)
    for i in range(3):
        for j in range(i, 3):
            chan = (_gaussian_blur_3d(w_grad * g_s_hat[..., i] * g_s_hat[..., j], sigma_j) / den)[sz, sy, sx]
            J_skin[:, i, j] = chan
            if j != i:
                J_skin[:, j, i] = chan

    # eigvalsh returns ascending eigenvalues: lam3 <= lam2 <= lam1
    eig = np.maximum(np.linalg.eigvalsh(J_skin), 0.0).astype(np.float32, copy=False)
    lam1 = eig[:, 2]
    lam2 = eig[:, 1]
    lam3 = eig[:, 0]

    if material_ids is not None:
        ms = np.asarray(material_ids)[sz, sy, sx]
        m_hard = np.where((ms == 4) | (ms == 8) | (ms == 10), 0.0, 1.0).astype(np.float32)
    else:
        m_hard = np.ones(sz.size, dtype=np.float32)

    g_raw_hat_all, norm_raw_all = _normalize_vecs(g_raw, fallback_z=True)
    g_l_hat_all, _ = _normalize_vecs(g_l, fallback_z=True)

    g_s_hat_s = g_s_hat[sz, sy, sx]
    g_raw_hat_s = g_raw_hat_all[sz, sy, sx]
    g_l_hat_s = g_l_hat_all[sz, sy, sx]
    norm_raw_s = norm_raw_all[sz, sy, sx]

    # Axis-aligned non-degenerate flat plate weight (zero zebra on 2:1 slopes, zero collapse on 1-vox fins)
    nr_thresh = 0.5 * min(1.0, 1.0 / dz_eff)
    w_flat = (
        m_hard
        * _smoothstep(0.08, 0.045, lam2 / (lam1 + 1e-6))
        * _smoothstep(0.985, 0.996, np.max(np.abs(g_s_hat_s), axis=-1))
        * (norm_raw_s > nr_thresh).astype(np.float32)
    )

    # Mechanical crease & thin barrel weight
    a_crease = ((lam2 - lam3) / (lam1 + 1e-6)) * (1.0 - lam3 / (lam2 + 1e-6))
    w_crease = m_hard * _smoothstep(0.06, 0.14, a_crease)

    mix_s = g_l_hat_s * (1.0 - w_crease[:, None]) + g_s_hat_s * w_crease[:, None]
    n_blended, _ = _normalize_vecs(mix_s, fallback_z=True)

    mix_f = n_blended * (1.0 - w_flat[:, None]) + g_raw_hat_s * w_flat[:, None]
    n_out, _ = _normalize_vecs(mix_f, fallback_z=True)

    normals = g_l_hat_all
    normals[sz, sy, sx] = n_out
    return normals


def encode_normal_map(
    normals: np.ndarray,
    occ: np.ndarray,
    convention: str = "opengl",
) -> np.ndarray:
    """Encode unit float32 normals (Z, D, W, 3) into uint8 RGBA (Z, D, W, 4).

    Maps [-1, 1] -> [0, 255]. When convention == 'directx', flips the green (Y)
    channel cleanly as `255 - OpenGL_G` on occupied voxels.
    """
    out = np.zeros(occ.shape + (4,), dtype=np.uint8)
    if not occ.any():
        return out

    n_occ = normals[occ]
    nx = np.clip(n_occ[:, 0], -1.0, 1.0)
    ny = np.clip(n_occ[:, 1], -1.0, 1.0)
    nz = np.clip(n_occ[:, 2], -1.0, 1.0)

    r = np.clip(np.round((nx * 0.5 + 0.5) * 255.0), 0.0, 255.0).astype(np.uint8)
    g = np.clip(np.round((ny * 0.5 + 0.5) * 255.0), 0.0, 255.0).astype(np.uint8)
    b = np.clip(np.round((nz * 0.5 + 0.5) * 255.0), 0.0, 255.0).astype(np.uint8)

    if str(convention).lower() == "directx":
        g = (255 - g).astype(np.uint8)

    packed = np.empty((r.shape[0], 4), dtype=np.uint8)
    packed[:, 0] = r
    packed[:, 1] = g
    packed[:, 2] = b
    packed[:, 3] = 255
    out[occ] = packed
    return out


def _compute_first_hit_depths(occ: np.ndarray) -> dict[str, np.ndarray]:
    """Compute 2D first-hit depth maps along all 5 camera rays in pure vectorized NumPy."""
    Z, D, W = occ.shape
    z_top = (Z - 1) - np.argmax(occ[::-1, :, :], axis=0)      # (D, W)
    y_front = (D - 1) - np.argmax(occ[:, ::-1, :], axis=1)    # (Z, W)
    y_back = np.argmax(occ, axis=1)                           # (Z, W)
    x_left = np.argmax(occ, axis=2)                           # (Z, D)
    x_right = (W - 1) - np.argmax(occ[:, :, ::-1], axis=2)    # (Z, D)
    return {
        "z_top": z_top.astype(np.int32),
        "y_front": y_front.astype(np.int32),
        "y_back": y_back.astype(np.int32),
        "x_left": x_left.astype(np.int32),
        "x_right": x_right.astype(np.int32),
    }


def _dilate_view_rgb(rgba: np.ndarray, steps: int = 2) -> tuple[np.ndarray, np.ndarray]:
    """Bleed opaque RGB 1-2px outward into transparent borders to avoid dark halo sampling."""
    rgb = rgba[..., :3].astype(np.float32) * (1.0 / 255.0)
    valid = rgba[..., 3] > 16
    orig_valid = valid.copy()

    cur_rgb = rgb.copy()
    cur_valid = valid.copy()
    h, w = cur_valid.shape
    for _ in range(max(0, int(steps))):
        if cur_valid.all():
            break
        acc = np.zeros_like(cur_rgb)
        cnt = np.zeros((h, w), dtype=np.float32)
        p_rgb = np.pad(cur_rgb, ((1, 1), (1, 1), (0, 0)), mode="edge")
        p_val = np.pad(cur_valid.astype(np.float32), ((1, 1), (1, 1)), mode="constant", constant_values=0.0)
        for dy in (-1, 0, 1):
            ys = slice(1 + dy, 1 + dy + h)
            for dx in (-1, 0, 1):
                if dy == 0 and dx == 0:
                    continue
                xs = slice(1 + dx, 1 + dx + w)
                v = p_val[ys, xs]
                acc += p_rgb[ys, xs] * v[..., None]
                cnt += v
        fill = (~cur_valid) & (cnt > 0.0)
        if not fill.any():
            break
        cur_rgb[fill] = acc[fill] / cnt[fill, None]
        cur_valid |= fill

    return cur_rgb, orig_valid


def _pow4_pos(x: np.ndarray) -> np.ndarray:
    t = np.maximum(0.0, x)
    t *= t
    t *= t
    return t


def _chroma_dist(c1: np.ndarray, c2: np.ndarray) -> np.ndarray:
    """Lighting-invariant chromaticity L2 distance between (N, 3) float32 RGB arrays."""
    ch1 = c1 - c1.mean(axis=-1, keepdims=True)
    ch2 = c2 - c2.mean(axis=-1, keepdims=True)
    diff = ch1 - ch2
    return np.sqrt(diff[:, 0] ** 2 + diff[:, 1] ** 2 + diff[:, 2] ** 2)


def project_visibility_aware_colors(
    vol: VoxelVolume,
    normals: np.ndarray,
    symmetry: bool = False,
    visibility_tol: int = 2,
    return_coverage: bool = False,
) -> np.ndarray | tuple[np.ndarray, np.ndarray]:
    """Project 4-view RGBA colors onto occupied voxels with first-hit visibility and +X protection.

    Evaluates strictly on occupied voxels in compact 1D buffers for ~15x faster throughput.
    Projects SIDE onto visible right-facing (+X) walls when `symmetry=True` OR when local
    left/right outer geometry and TOP/FRONT/BACK rim chromaticity match (preventing smeared
    +X side walls on 4-view uploads while still blocking bleed from asymmetric left wings).
    Returns float32 RGB in [0.0, 1.0] of shape (Z, D, W, 3).
    """
    occ = vol.occ
    vb = vol.view_bundle
    Z, D, W = occ.shape
    H = vb.H
    rgb_out = np.zeros((Z, D, W, 3), dtype=np.float32)

    zz, yy, xx = np.nonzero(occ)
    if zz.size == 0:
        if return_coverage:
            return rgb_out, np.zeros((Z, D, W), dtype=bool)
        return rgb_out

    z_rows = _sample_z_rows(H, Z)
    tol = max(0, int(visibility_tol))

    # 2D view color planes (exact coordinate convention):
    # TOP (D, W): y=0 BACK..D-1 FRONT, x=0 LEFT..W-1 RIGHT
    top_rgb_2d, top_a_2d = _dilate_view_rgb(vb.views[0], steps=2)
    # SIDE (H, D) left-facing: row 0 TOP..H-1 BOTTOM, col 0 FRONT (y=D-1)..D-1 BACK (y=0)
    side_rgb_2d, side_a_2d = _dilate_view_rgb(vb.views[1], steps=2)
    side_rgb_zy = side_rgb_2d[z_rows, ::-1, :]
    side_a_zy = side_a_2d[z_rows, ::-1]
    # FRONT (H, W): row 0 TOP..H-1 BOTTOM, col 0 LEFT (x=0)..W-1 RIGHT (x=W-1)
    front_rgb_2d, front_a_2d = _dilate_view_rgb(vb.views[2], steps=2)
    front_rgb_zx = front_rgb_2d[z_rows, :, :]
    front_a_zx = front_a_2d[z_rows, :]
    # BACK (H, W): row 0 TOP..H-1 BOTTOM, col 0 RIGHT (x=W-1)..W-1 LEFT (x=0)
    back_rgb_2d, back_a_2d = _dilate_view_rgb(vb.views[3], steps=2)
    back_rgb_zx = back_rgb_2d[z_rows, ::-1, :]
    back_a_zx = back_a_2d[z_rows, ::-1]

    # First-hit visibility evaluated directly on occupied coordinates
    depths = _compute_first_hit_depths(occ)
    vis_top = (depths["z_top"][yy, xx] - zz) <= tol
    vis_front = (depths["y_front"][zz, xx] - yy) <= tol
    vis_back = (yy - depths["y_back"][zz, xx]) <= tol
    vis_left = (xx - depths["x_left"][zz, yy]) <= tol

    a_top = top_a_2d[yy, xx]
    a_side = side_a_zy[zz, yy]
    a_front = front_a_zx[zz, xx]
    a_back = back_a_zx[zz, xx]

    n_occ = normals[zz, yy, xx]
    nx = n_occ[:, 0]
    ny = n_occ[:, 1]
    nz = n_occ[:, 2]

    # Sharp Dominant-Face Power Weights (max(0, dot(N, V))^4 * visible_mask * valid_alpha)
    w_top = _pow4_pos(nz) * (vis_top & a_top)
    w_front = _pow4_pos(ny) * (vis_front & a_front)
    w_back = _pow4_pos(-ny) * (vis_back & a_back)
    w_left = _pow4_pos(-nx) * (vis_left & a_side)

    vis_right = (depths["x_right"][zz, yy] - xx) <= tol

    if symmetry:
        w_side = w_left + _pow4_pos(nx) * (vis_right & a_side)
    else:
        w_side = w_left.copy()
        cand_r = vis_right & a_side & (nx > 0.0)
        if cand_r.any():
            r_idx = np.nonzero(cand_r)[0]
            rz, ry = zz[r_idx], yy[r_idx]
            x_l = depths["x_left"][rz, ry]
            x_r = depths["x_right"][rz, ry]
            lr_diff = np.abs(x_l - (W - 1 - x_r))
            sym_tol = max(3, int(round(0.08 * W)))
            occ_x_sum = occ.sum(axis=2)
            span_x = np.maximum(1, x_r - x_l + 1)
            geom_ok = (lr_diff <= sym_tol) | (
                (occ_x_sum[rz, ry] >= 0.85 * span_x) & (span_x <= int(0.45 * W))
            )

            t_ok = (~(top_a_2d[ry, x_l] & top_a_2d[ry, x_r])) | (
                _chroma_dist(top_rgb_2d[ry, x_l], top_rgb_2d[ry, x_r]) <= 0.28
            )
            f_ok = (~(front_a_zx[rz, x_l] & front_a_zx[rz, x_r])) | (
                _chroma_dist(front_rgb_zx[rz, x_l], front_rgb_zx[rz, x_r]) <= 0.30
            )
            b_ok = (~(back_a_zx[rz, x_l] & back_a_zx[rz, x_r])) | (
                _chroma_dist(back_rgb_zx[rz, x_l], back_rgb_zx[rz, x_r]) <= 0.30
            )
            allow_r = geom_ok & t_ok & f_ok & b_ok
            w_side[r_idx] += _pow4_pos(nx[r_idx]) * allow_r

    w_sum = w_top + w_front + w_back + w_side
    has_primary = w_sum > 1e-3

    out_occ = np.empty((zz.size, 3), dtype=np.float32)

    if has_primary.any():
        p_idx = np.nonzero(has_primary)[0]
        pz, py, px = zz[p_idx], yy[p_idx], xx[p_idx]
        num = top_rgb_2d[py, px] * w_top[p_idx, None]
        num += front_rgb_zx[pz, px] * w_front[p_idx, None]
        num += back_rgb_zx[pz, px] * w_back[p_idx, None]
        num += side_rgb_zy[pz, py] * w_side[p_idx, None]
        num /= w_sum[p_idx, None]
        out_occ[p_idx] = num

    # Fallback ONLY for occupied voxels without direct visible primary weight
    # (e.g. +X right walls when symmetry=False, occluded interiors, undersides):
    # Strictly uses {TOP, FRONT, BACK} — NEVER SIDE_L!
    if (~has_primary).any():
        f_idx = np.nonzero(~has_primary)[0]
        fz, fy, fx = zz[f_idx], yy[f_idx], xx[f_idx]
        fnx, fny, fnz = nx[f_idx], ny[f_idx], nz[f_idx]
        y_frac = fy.astype(np.float32) / float(max(1, D - 1))

        fb_top = (0.35 + 1.5 * vis_top[f_idx].astype(np.float32) + np.maximum(0.0, fnz)) * np.where(
            a_top[f_idx], 1.0, 0.15
        )
        fb_front = (0.15 + 0.85 * y_frac + 1.5 * vis_front[f_idx].astype(np.float32) + np.maximum(0.0, fny)) * np.where(
            a_front[f_idx], 1.0, 0.15
        )
        fb_back = (
            0.15 + 0.85 * (1.0 - y_frac) + 1.5 * vis_back[f_idx].astype(np.float32) + np.maximum(0.0, -fny)
        ) * np.where(a_back[f_idx], 1.0, 0.15)

        fb_sum = np.maximum(fb_top + fb_front + fb_back, 1e-6)
        fb_rgb = top_rgb_2d[fy, fx] * fb_top[:, None]
        fb_rgb += front_rgb_zx[fz, fx] * fb_front[:, None]
        fb_rgb += back_rgb_zx[fz, fx] * fb_back[:, None]
        fb_rgb /= fb_sum[:, None]

        if not symmetry:
            # Subtle clean architectural shade on synthesized +X right wall faces
            right_shade = np.where(fnx > 0.45, 0.94, 1.0).astype(np.float32)
            fb_rgb *= right_shade[:, None]

        out_occ[f_idx] = fb_rgb

    np.clip(out_occ, 0.0, 1.0, out=out_occ)
    rgb_out[zz, yy, xx] = out_occ
    if return_coverage:
        cov_occ = a_top | a_side | a_front | a_back
        cov_mask = np.zeros((Z, D, W), dtype=bool)
        cov_mask[zz, yy, xx] = cov_occ
        return rgb_out, cov_mask
    return rgb_out


def _erode_3d_cube(occ: np.ndarray, radius: int) -> np.ndarray:
    """Fast exact 3D box erosion of half-width `radius` (width 2*radius+1)."""
    cur = occ.astype(bool, copy=True)
    for _ in range(max(1, int(radius))):
        if not cur.any():
            return cur
        pz = np.pad(cur, ((1, 1), (0, 0), (0, 0)), mode="constant", constant_values=False)
        ez = pz[:-2] & pz[1:-1] & pz[2:]
        py = np.pad(ez, ((0, 0), (1, 1), (0, 0)), mode="constant", constant_values=False)
        ey = py[:, :-2, :] & py[:, 1:-1, :] & py[:, 2:, :]
        px = np.pad(ey, ((0, 0), (0, 0), (1, 1)), mode="constant", constant_values=False)
        cur = px[:, :, :-2] & px[:, :, 1:-1] & px[:, :, 2:]
    return cur


def compute_voxel_ao(
    occ: np.ndarray,
    radius: int = 2,
    normals: np.ndarray | None = None,
    *,
    tangent_plane_guard: bool = False,
    tangent_plane_threshold: float = 0.75,
) -> np.ndarray:
    """Fast vectorized multi-offset outward-hemisphere 26-neighbor Voxel AO in [0.35, 1.0].

    Uses an exact 3D interior shortcut (voxels completely enclosed within `radius` are
    mathematically 100% occluded -> 0.35) and evaluates 26-neighbor hemisphere sampling
    strictly on the surface band via compact flat 1D indexing.

    When `tangent_plane_guard=True`, neighbor taps are discarded unless their
    unnormalized voxel-unit signed height above the local tangent plane satisfies
    `dot(offset_raw_vox, n) > tangent_plane_threshold` (default `0.75`). This
    eliminates false AO darkening on convex staircases and convex spheres while
    preserving genuine occlusion in concave caves and L-corners.
    """
    Z, D, W = occ.shape
    ao_out = np.ones((Z, D, W), dtype=np.float32)
    if not occ.any():
        return ao_out

    r_max = max(1, min(int(radius), 4))
    deep_interior = _erode_3d_cube(occ, r_max)
    if deep_interior.any():
        ao_out[deep_interior] = 0.35

    surface_band = occ & (~deep_interior)
    zz, yy, xx = np.nonzero(surface_band)
    if zz.size == 0:
        return ao_out

    occ_f = occ.astype(np.float32)

    if normals is not None and normals.shape == (Z, D, W, 3):
        n_occ = normals[zz, yy, xx]
        nx, ny, nz = n_occ[:, 0], n_occ[:, 1], n_occ[:, 2]
    else:
        p1 = np.pad(occ_f, 1, mode="constant", constant_values=0.0)
        gx = p1[zz + 1, yy + 1, xx] - p1[zz + 1, yy + 1, xx + 2]
        gy = p1[zz + 1, yy, xx + 1] - p1[zz + 1, yy + 2, xx + 1]
        gz = p1[zz, yy + 1, xx + 1] - p1[zz + 2, yy + 1, xx + 1]
        gn = np.sqrt(gx * gx + gy * gy + gz * gz)
        valid = gn > 1e-6
        inv = np.where(valid, 1.0 / np.maximum(gn, 1e-6), 0.0)
        nx = gx * inv
        ny = gy * inv
        nz = np.where(valid, gz * inv, 1.0)

    padded_occ = np.pad(occ_f, r_max, mode="constant", constant_values=0.0)
    _, pD, pW = padded_occ.shape
    stride_z = pD * pW
    stride_y = pW
    flat_occ = padded_occ.ravel()

    base_idx = (zz + r_max) * stride_z + (yy + r_max) * stride_y + (xx + r_max)

    occ_sum = np.zeros(zz.size, dtype=np.float32)
    weight_sum = np.zeros(zz.size, dtype=np.float32)
    dot_buf = np.empty(zz.size, dtype=np.float32)
    guard_active = bool(tangent_plane_guard)
    guard_thr = float(tangent_plane_threshold)
    dot_raw_buf = np.empty(zz.size, dtype=np.float32) if guard_active else None

    offsets_26: list[tuple[int, int, int, float, float, float, float]] = []
    for dz in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if dz == 0 and dy == 0 and dx == 0:
                    continue
                dist = float(np.sqrt(dx * dx + dy * dy + dz * dz))
                offsets_26.append((dz, dy, dx, dx / dist, dy / dist, dz / dist, 1.0 / dist))

    for step in range(1, r_max + 1):
        step_w = 1.0 / float(step)
        for dz, dy, dx, ux, uy, uz, inv_d in offsets_26:
            if step >= 2 and (dz != 0 and dy != 0 and dx != 0):
                continue
            up_bias = 1.15 if dz > 0 else 1.0
            scale_w = step_w * inv_d * up_bias

            np.multiply(nx, ux, out=dot_buf)
            if uy != 0.0:
                dot_buf += uy * ny
            if uz != 0.0:
                dot_buf += uz * nz
            dot_buf -= 0.12
            np.maximum(dot_buf, 0.0, out=dot_buf)
            dot_buf *= scale_w

            if guard_active and dot_raw_buf is not None:
                np.multiply(nx, float(dx * step), out=dot_raw_buf)
                if dy != 0:
                    dot_raw_buf += float(dy * step) * ny
                if dz != 0:
                    dot_raw_buf += float(dz * step) * nz
                dot_buf[dot_raw_buf <= guard_thr] = 0.0

            delta_idx = (dz * step) * stride_z + (dy * step) * stride_y + (dx * step)
            weight_sum += dot_buf
            dot_buf *= flat_occ[base_idx + delta_idx]
            occ_sum += dot_buf

    occlusion = np.where(weight_sum > 1e-5, occ_sum / np.maximum(weight_sum, 1e-5), 0.0)
    ao_vals = np.clip(1.0 - np.clip(occlusion * 1.15, 0.0, 1.0) * 0.65, 0.35, 1.0).astype(np.float32)
    ao_out[zz, yy, xx] = ao_vals
    return ao_out


def _rgb_to_hsv_1d(rgb: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Vectorized float32 RGB (N, 3) [0,1] -> (H_deg [0,360), S [0,1], V [0,1])."""
    r = rgb[:, 0]
    g = rgb[:, 1]
    b = rgb[:, 2]

    cmax = np.maximum(np.maximum(r, g), b)
    cmin = np.minimum(np.minimum(r, g), b)
    delta = cmax - cmin

    v = cmax
    s = np.where(cmax > 1e-6, delta / np.maximum(cmax, 1e-6), 0.0)

    h = np.zeros_like(cmax)
    nz = delta > 1e-6
    safe_d = np.where(nz, delta, 1.0)

    r_max = nz & (cmax == r)
    g_max = nz & (~r_max) & (cmax == g)
    b_max = nz & (~r_max) & (~g_max)

    h[r_max] = 60.0 * (((g[r_max] - b[r_max]) / safe_d[r_max]) % 6.0)
    h[g_max] = 60.0 * (((b[g_max] - r[g_max]) / safe_d[g_max]) + 2.0)
    h[b_max] = 60.0 * (((r[b_max] - g[b_max]) / safe_d[b_max]) + 4.0)
    h = np.mod(h, 360.0)
    return h.astype(np.float32), s.astype(np.float32), v.astype(np.float32)


def _apply_2d_brush_overrides_1d(
    vals_1d: np.ndarray,
    zz: np.ndarray,
    yy: np.ndarray,
    xx: np.ndarray,
    occ: np.ndarray,
    vb: ViewBundle,
    user_masks: dict[str, Any] | None,
    kind: str,
    symmetry: bool = False,
    visibility_tol: int = 3,
) -> np.ndarray:
    """Project 2D canonical user brush overrides (+1 force, -1 erase) onto visible occupied voxels."""
    if not user_masks or zz.size == 0:
        return vals_1d

    Z, D, W = occ.shape
    H = vb.H
    view_shapes = {
        "top": (D, W),
        "side": (H, D),
        "front": (H, W),
        "back": (H, W),
    }
    decoded = decode_mask_dict(user_masks, kind=kind, view_shapes=view_shapes)
    if not decoded:
        return vals_1d

    depths = _compute_first_hit_depths(occ)
    z_rows = _sample_z_rows(H, Z)
    tol = max(0, int(visibility_tol))

    out = vals_1d.copy()
    add = np.zeros(zz.size, dtype=bool)
    erase = np.zeros(zz.size, dtype=bool)

    if "top" in decoded:
        vis = (depths["z_top"][yy, xx] - zz) <= tol
        m = decoded["top"][yy, xx]
        add |= vis & (m > 0)
        erase |= vis & (m < 0)

    if "side" in decoded:
        vis_l = (xx - depths["x_left"][zz, yy]) <= tol
        vis = (vis_l | ((depths["x_right"][zz, yy] - xx) <= tol)) if symmetry else vis_l
        m_zy = decoded["side"][z_rows, ::-1]
        m = m_zy[zz, yy]
        add |= vis & (m > 0)
        erase |= vis & (m < 0)

    if "front" in decoded:
        vis = (depths["y_front"][zz, xx] - yy) <= tol
        m_zx = decoded["front"][z_rows, :]
        m = m_zx[zz, xx]
        add |= vis & (m > 0)
        erase |= vis & (m < 0)

    if "back" in decoded:
        vis = (yy - depths["y_back"][zz, xx]) <= tol
        m_zx = decoded["back"][z_rows, ::-1]
        m = m_zx[zz, xx]
        add |= vis & (m > 0)
        erase |= vis & (m < 0)

    out[add] = 1.0
    out[erase] = 0.0
    return out


def extract_emissive_and_team_masks(
    vb: ViewBundle,
    vol: VoxelVolume,
    base_rgb: np.ndarray,
    normals: np.ndarray,
    preset: dict[str, Any],
    user_emissive_masks: dict[str, Any] | None = None,
    user_team_masks: dict[str, Any] | None = None,
) -> tuple[np.ndarray, np.ndarray]:
    """Extract float32 emissive_mask and team_mask in [0, 1] using vectorized HSV + 2D brush overrides."""
    del normals
    occ = vol.occ
    emissive_out = np.zeros(occ.shape, dtype=np.float32)
    team_out = np.zeros(occ.shape, dtype=np.float32)

    zz, yy, xx = np.nonzero(occ)
    if zz.size == 0:
        return emissive_out, team_out

    rgb = base_rgb[zz, yy, xx].astype(np.float32, copy=False)
    if float(np.max(rgb)) > 1.5:
        rgb = rgb * (1.0 / 255.0)

    h_deg, s, v = _rgb_to_hsv_1d(rgb)
    luma = 0.2126 * rgb[:, 0] + 0.7152 * rgb[:, 1] + 0.0722 * rgb[:, 2]

    if bool(preset.get("emissive_enabled", True)):
        luma_min = float(preset.get("emissive_luma_min", 0.62))
        sat_min = float(preset.get("emissive_sat_min", 0.38))
        # Balanced perceptual brightness (Rec.709 luma + HSV value) catches warm
        # molten orange/amber lights (e.g. VID cores) as cleanly as cyan ATC lights,
        # while strict saturation >= sat_min rejects sunlit tan/sandbag walls.
        em_bright = 0.35 * luma + 0.65 * v
        if luma_min <= 1e-6:
            e_bright = np.ones_like(em_bright)
        else:
            e_bright = np.clip((em_bright - (luma_min - 0.04)) / 0.08, 0.0, 1.0)
        if sat_min <= 1e-6:
            e_sat = np.ones_like(s)
        else:
            e_sat = np.clip((s - sat_min) / 0.08, 0.0, 1.0)
        em_1d = (e_bright * e_sat).astype(np.float32)
    else:
        em_1d = np.zeros(zz.size, dtype=np.float32)

    if bool(preset.get("team_enabled", True)):
        team_hue = float(preset.get("team_hue", 205.0))
        team_hue_tol = float(preset.get("team_hue_tol", 25.0))
        if team_hue <= 1.0 and team_hue_tol <= 1.0:
            team_hue *= 360.0
            team_hue_tol *= 360.0
        team_sat_min = float(preset.get("team_sat_min", 0.40))
        team_val_min = float(preset.get("team_val_min", 0.25))

        dh = np.abs(h_deg - (team_hue % 360.0))
        dh = np.minimum(dh, 360.0 - dh)
        t_hue = np.clip(
            1.0 - np.maximum(0.0, dh - team_hue_tol * 0.75) / max(1.0, team_hue_tol * 0.35),
            0.0,
            1.0,
        )
        t_sat = np.clip((s - (team_sat_min - 0.04)) / 0.08, 0.0, 1.0)
        t_val = np.clip((v - (team_val_min - 0.04)) / 0.08, 0.0, 1.0)
        tm_1d = (t_hue * t_sat * t_val).astype(np.float32)
    else:
        tm_1d = np.zeros(zz.size, dtype=np.float32)

    symmetry = bool(preset.get("symmetry", False))
    em_1d = _apply_2d_brush_overrides_1d(em_1d, zz, yy, xx, occ, vb, user_emissive_masks, "emissive", symmetry)
    tm_1d = _apply_2d_brush_overrides_1d(tm_1d, zz, yy, xx, occ, vb, user_team_masks, "team", symmetry)

    emissive_out[zz, yy, xx] = np.clip(em_1d, 0.0, 1.0)
    team_out[zz, yy, xx] = np.clip(tm_1d, 0.0, 1.0)
    return emissive_out, team_out


def _srgb_to_linear_iec(c: np.ndarray) -> np.ndarray:
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.04045, c / 12.92, np.power(np.maximum(0.0, (c + 0.055) / 1.055), 2.4))


def _linear_to_srgb_iec(c: np.ndarray) -> np.ndarray:
    c = np.maximum(0.0, c)
    out = np.where(c <= 0.0031308, c * 12.92, 1.055 * np.power(np.maximum(0.0, c), 1.0 / 2.4) - 0.055)
    return np.clip(out, 0.0, 1.0)


def apply_oklab_hue_shift_linear_np(
    lin_rgb: np.ndarray,
    l_eff: np.ndarray,
    strength: float,
) -> np.ndarray:
    """Exact luminance-preserving Oklab (a, b) Hue-Shifted Ramp in Linear RGB (Delta_L == 0.0000).
    Bit-identical formula shared across Godot 4 Forward+ (6 .gdshader files), WebGL2, and Python Studio."""
    s = float(np.clip(strength, 0.0, 1.0))
    if s <= 0.001:
        return np.clip(lin_rgb, 0.0, 1.0).astype(np.float32)

    cl = np.maximum(0.0, np.asarray(lin_rgb, dtype=np.float64))
    r, g, b = cl[..., 0], cl[..., 1], cl[..., 2]
    l_c = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m_c = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s_c = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l_ = np.cbrt(np.maximum(0.0, l_c))
    m_ = np.cbrt(np.maximum(0.0, m_c))
    s_ = np.cbrt(np.maximum(0.0, s_c))

    ok_L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
    ok_a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
    ok_b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_

    L_c = np.clip(ok_L, 0.0, 1.0)
    env = 4.0 * L_c * (1.0 - L_c)
    le = np.clip(np.asarray(l_eff, dtype=np.float64), 0.0, 1.0)
    sh_w = np.power(np.maximum(0.0, 1.0 - le), 1.4)
    t_hi = np.clip((le - 0.55) / 0.45, 0.0, 1.0)
    hi_w = t_hi * t_hi * (3.0 - 2.0 * t_hi)

    ok_a = ok_a + (s * env) * (0.012 * hi_w - 0.008 * sh_w)
    ok_b = ok_b + (s * env) * (0.032 * hi_w - 0.036 * sh_w)
    mid_boost = 1.0 + 0.12 * s * (4.0 * le * (1.0 - le))
    ok_a = ok_a * mid_boost
    ok_b = ok_b * mid_boost

    lo = ok_L + 0.3963377774 * ok_a + 0.2158037573 * ok_b
    mo = ok_L - 0.1055613458 * ok_a - 0.0638541728 * ok_b
    so = ok_L - 0.0894841775 * ok_a - 1.2914855480 * ok_b
    l3, m3, s3 = lo * lo * lo, mo * mo * mo, so * so * so
    out_r = +4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
    out_g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
    out_b = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
    out = np.stack([out_r, out_g, out_b], axis=-1)
    return np.clip(np.maximum(0.0, out), 0.0, 1.0).astype(np.float32)


def apply_oklab_hue_shift_srgb_np(
    srgb: np.ndarray,
    l_eff: np.ndarray,
    strength: float,
) -> np.ndarray:
    """sRGB-wrapped Oklab Hue-Shifted Ramp matching Godot 4 Forward+ post-OETF displayed pixel bit-for-bit."""
    if float(strength) <= 0.001:
        return np.clip(srgb, 0.0, 1.0).astype(np.float32)
    lin = _srgb_to_linear_iec(np.asarray(srgb, dtype=np.float64))
    shifted_lin = apply_oklab_hue_shift_linear_np(lin, l_eff, strength)
    return _linear_to_srgb_iec(shifted_lin).astype(np.float32)


def _quantize_rgb_pts(pts_u8: np.ndarray, num_colors: int) -> np.ndarray:
    """Fast adaptive palette quantization strictly on occupied RGB points (N, 3)."""
    n = pts_u8.shape[0]
    if n == 0:
        return pts_u8
    k = max(2, min(256, int(num_colors)))
    width = min(n, 4096)
    height = (n + width - 1) // width
    buf = np.empty((height * width, 3), dtype=np.uint8)
    buf[:n] = pts_u8
    if height * width > n:
        buf[n:] = pts_u8[-1]

    img = Image.fromarray(buf.reshape((height, width, 3)), mode="RGB")
    q_img = img.quantize(colors=k, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE).convert("RGB")
    return np.asarray(q_img, dtype=np.uint8).reshape((-1, 3))[:n].copy()


def _apply_2d_material_override_3d(
    occ: np.ndarray,
    vb: ViewBundle,
    user_material_masks: dict[str, Any] | None,
    symmetry: bool = False,
    visibility_tol: int = 3,
) -> np.ndarray | None:
    """Project canonical 2D Material ID brush overrides (1..16 -> 0..15) onto visible voxels."""
    if not user_material_masks:
        return None
    Z, D, W = occ.shape
    H = vb.H
    view_shapes = {"top": (D, W), "side": (H, D), "front": (H, W), "back": (H, W)}
    decoded = decode_mask_dict(user_material_masks, kind="material", view_shapes=view_shapes)
    if not decoded:
        return None
    zz, yy, xx = np.nonzero(occ)
    if zz.size == 0:
        return None
    depths = _compute_first_hit_depths(occ)
    z_rows = _sample_z_rows(H, Z)
    tol = max(0, int(visibility_tol))
    ov = np.full(occ.shape, -1, dtype=np.int16)
    vals = np.full(zz.size, -1, dtype=np.int16)

    def _apply_view(vis_mask: np.ndarray, m_1d: np.ndarray) -> None:
        hit = vis_mask & (m_1d > 0)
        if np.any(hit):
            vals[hit] = (m_1d[hit].astype(np.int16) - 1) & 15

    if "top" in decoded:
        _apply_view((depths["z_top"][yy, xx] - zz) <= tol, decoded["top"][yy, xx])
    if "side" in decoded:
        vis_l = (xx - depths["x_left"][zz, yy]) <= tol
        vis = (vis_l | ((depths["x_right"][zz, yy] - xx) <= tol)) if symmetry else vis_l
        _apply_view(vis, decoded["side"][z_rows, ::-1][zz, yy])
    if "front" in decoded:
        _apply_view((depths["y_front"][zz, xx] - yy) <= tol, decoded["front"][z_rows, :][zz, xx])
    if "back" in decoded:
        _apply_view((yy - depths["y_back"][zz, xx]) <= tol, decoded["back"][z_rows, ::-1][zz, xx])

    ov[zz, yy, xx] = vals
    return ov


def shade_and_bake_maps(
    vol: VoxelVolume,
    preset: dict[str, Any],
    user_emissive_masks: dict[str, Any] | None = None,
    user_team_masks: dict[str, Any] | None = None,
    auto_add_mask: np.ndarray | None = None,
    color_override_mask: np.ndarray | None = None,
    color_override_rgb: np.ndarray | None = None,
    user_material_masks: dict[str, Any] | None = None,
    canonical_dz: float | None = None,
) -> dict[str, np.ndarray]:
    """Bake full PBR slice maps: lit/unlit diffuse, Albedo*AO, SDF normals, emissive, team, and 4-bit material IDs."""
    occ = vol.occ
    vb = vol.view_bundle

    sigma = float(preset.get("normal_smooth_sigma", 1.4))
    symmetry = bool(preset.get("symmetry", False))
    ao_radius = int(preset.get("ao_radius", 2))
    ao_strength = float(preset.get("ao_strength", 0.45))
    light_strength = float(preset.get("light_strength", 0.30))
    light_azimuth = float(preset.get("light_azimuth", 315.0))
    light_elevation = float(preset.get("light_elevation", 52.0))
    rim_strength = float(preset.get("rim_strength", 0.12))
    normal_convention = str(preset.get("normal_convention", "opengl"))
    quantize_colors = int(preset.get("quantize_colors", 0))

    if canonical_dz is None:
        z_scale = float(preset.get("z_scale", 1.0))
        eff_dz = float(vb.H * z_scale) / float(max(1, occ.shape[0]))
    else:
        eff_dz = float(canonical_dz)

    normals = compute_sdf_normals(occ, sigma=sigma, canonical_dz=eff_dz)
    has_auto = auto_add_mask is not None and bool(np.any(auto_add_mask))
    if has_auto:
        base_rgb, cov_mask = project_visibility_aware_colors(
            vol, normals, symmetry=symmetry, visibility_tol=2, return_coverage=True
        )
        auto_occ = np.asarray(auto_add_mask, dtype=bool) & occ
        needs_fill = auto_occ & ((~cov_mask) | (base_rgb.sum(axis=-1) < 1e-4))
        if needs_fill.any():
            seed_valid = occ & (~needs_fill)
            if color_override_mask is not None:
                seed_valid &= ~np.asarray(color_override_mask, dtype=bool)
            base_rgb = diffuse_nearest_occupied_rgb(seed_valid, base_rgb, needs_fill, max_iters=16)
    else:
        base_rgb = project_visibility_aware_colors(vol, normals, symmetry=symmetry, visibility_tol=2)

    # Apply explicit raw unlit color overrides BEFORE emissive/team/AO/lighting/palette!
    if (
        color_override_mask is not None
        and color_override_rgb is not None
        and bool(np.any(color_override_mask))
    ):
        cm = np.asarray(color_override_mask, dtype=bool) & occ
        if cm.any():
            base_rgb[cm] = np.clip(np.asarray(color_override_rgb, dtype=np.float32)[cm], 0.0, 1.0)

    ao = compute_voxel_ao(occ, radius=ao_radius, normals=normals)
    emissive_mask, team_mask = extract_emissive_and_team_masks(
        vb,
        vol,
        base_rgb,
        normals,
        preset,
        user_emissive_masks=user_emissive_masks,
        user_team_masks=user_team_masks,
    )

    color_lit = np.zeros(occ.shape + (4,), dtype=np.uint8)
    color_unlit = np.zeros(occ.shape + (4,), dtype=np.uint8)
    albedo_ao_rgb = np.zeros(occ.shape + (3,), dtype=np.uint8)
    emissive_rgba = np.zeros(occ.shape + (4,), dtype=np.uint8)
    team_rgba = np.zeros(occ.shape + (4,), dtype=np.uint8)
    normal_rgba = encode_normal_map(normals, occ, convention=normal_convention)
    mat_ov_3d = _apply_2d_material_override_3d(occ, vb, user_material_masks, symmetry=symmetry)
    material_ids = classify_material_ids(
        occ, base_rgb, emissive_mask=emissive_mask, team_mask=team_mask, normals=normals, user_material_override=mat_ov_3d
    )

    zz, yy, xx = np.nonzero(occ)
    if zz.size > 0:
        b_pts = base_rgb[zz, yy, xx]
        n_pts = normals[zz, yy, xx]
        ao_pts = ao[zz, yy, xx]
        em_pts = emissive_mask[zz, yy, xx]
        tm_pts = team_mask[zz, yy, xx]

        az = np.deg2rad(light_azimuth)
        el = np.deg2rad(light_elevation)
        lx = float(np.cos(el) * np.cos(az))
        ly = float(np.cos(el) * np.sin(az))
        lz = float(np.sin(el))

        nx, ny, nz = n_pts[:, 0], n_pts[:, 1], n_pts[:, 2]
        ndotl = np.clip(nx * lx + ny * ly + nz * lz, 0.0, 1.0)
        lit_factor = (1.0 - light_strength) + light_strength * (0.48 + 0.78 * ndotl)

        # Subtle grazing rim light oriented toward typical RTS camera
        ndotv = np.abs(ny * 0.55 + nz * 0.83516465)
        rim = ((1.0 - np.clip(ndotv, 0.0, 1.0)) ** 2.5) * np.clip(nz * 0.5 + 0.5, 0.2, 1.0)
        rim_add = rim_strength * rim * 0.30

        # CRITICAL: Gate AO & directional shadowing strictly by (1.0 - emissive_mask)
        # so glowing emissive voxels NEVER darken!
        non_em = 1.0 - em_pts
        eff_ao = 1.0 - non_em * ao_strength * (1.0 - ao_pts)
        eff_lit = 1.0 + non_em * (lit_factor - 1.0)
        shade_mul = eff_lit * eff_ao

        lit_pts = np.clip(b_pts * shade_mul[:, None] + (non_em * rim_add)[:, None], 0.0, 1.0)
        hue_shift_strength = float(preset.get("hue_shift_strength", 0.0))
        if hue_shift_strength > 0.001:
            shifted = apply_oklab_hue_shift_srgb_np(lit_pts, ndotl, hue_shift_strength)
            lit_pts = shifted * non_em[:, None] + lit_pts * em_pts[:, None]
        lit_u8 = np.clip(np.round(lit_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        unlit_u8 = np.clip(np.round(b_pts * 255.0), 0.0, 255.0).astype(np.uint8)

        palette_colors = resolve_active_palette_colors(preset)
        if palette_colors:
            lit_u8 = snap_rgb_pts_oklab(lit_u8, palette_colors, em_pts=em_pts, tm_pts=tm_pts)
            unlit_u8 = snap_rgb_pts_oklab(unlit_u8, palette_colors, em_pts=em_pts, tm_pts=tm_pts)
        elif quantize_colors > 0:
            lit_u8 = _quantize_rgb_pts(lit_u8, quantize_colors)

        lit_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        lit_rgba_1d[:, :3] = lit_u8
        lit_rgba_1d[:, 3] = 255
        color_lit[zz, yy, xx] = lit_rgba_1d

        unlit_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        unlit_rgba_1d[:, :3] = unlit_u8
        unlit_rgba_1d[:, 3] = 255
        color_unlit[zz, yy, xx] = unlit_rgba_1d

        # Pure unlit Albedo * eff_AO (emissive protected from AO) for Path B SkinTable / .vsvox
        albedo_ao_u8 = np.clip(np.round(b_pts * eff_ao[:, None] * 255.0), 0.0, 255.0).astype(np.uint8)
        albedo_ao_rgb[zz, yy, xx] = albedo_ao_u8

        em_u8 = np.clip(np.round(em_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        em_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        em_rgba_1d[:, :3] = np.clip(np.round(b_pts * em_pts[:, None] * 255.0), 0.0, 255.0).astype(np.uint8)
        em_rgba_1d[:, 3] = em_u8
        emissive_rgba[zz, yy, xx] = em_rgba_1d

        tm_u8 = np.clip(np.round(tm_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        tm_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        tm_rgba_1d[:, 0] = tm_u8
        tm_rgba_1d[:, 1] = tm_u8
        tm_rgba_1d[:, 2] = tm_u8
        tm_rgba_1d[:, 3] = tm_u8
        team_rgba[zz, yy, xx] = tm_rgba_1d

    return {
        "color_lit": color_lit,
        "color_unlit": color_unlit,
        "albedo_ao_rgb": albedo_ao_rgb,
        "normal_rgba": normal_rgba,
        "emissive_rgba": emissive_rgba,
        "team_rgba": team_rgba,
        "ao": ao,
        "normals": normals,
        "emissive_mask": emissive_mask,
        "team_mask": team_mask,
        "material_ids": material_ids,
    }
