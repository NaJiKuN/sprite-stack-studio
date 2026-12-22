"""Isotropic Inverse-Mapped 3D Voxel Rotation & Multi-Frame Re-Shading Baker (pure NumPy)."""

from __future__ import annotations

from typing import Any

import numpy as np

from .maps import (
    _quantize_rgb_pts,
    compute_sdf_normals,
    compute_voxel_ao,
    encode_normal_map,
    extract_emissive_and_team_masks,
)
from .palette import resolve_active_palette_colors, snap_rgb_pts_oklab
from .types import ViewBundle, VoxelVolume


def _erode_1d_bool(arr: np.ndarray, k: int, axis: int) -> np.ndarray:
    """Exact 1D boolean erosion of width `k` returning length `N - k + 1` along `axis`."""
    n = arr.shape[axis]
    if k <= 1:
        return arr.astype(bool, copy=True)
    if n < k:
        shape = list(arr.shape)
        shape[axis] = 0
        return np.zeros(shape, dtype=bool)
    m = n - k + 1
    sl = [slice(None)] * arr.ndim
    sl[axis] = slice(0, m)
    out = arr[tuple(sl)].astype(bool, copy=True)
    for offset in range(1, k):
        sl[axis] = slice(offset, offset + m)
        out &= arr[tuple(sl)]
    return out


def _dilate_from_eroded_1d_bool(eroded: np.ndarray, k: int, n_out: int, axis: int) -> np.ndarray:
    """Exact 1D boolean dilation restoring length `n_out` from `_erode_1d_bool`."""
    if k <= 1:
        return eroded.astype(bool, copy=True)
    m = eroded.shape[axis]
    shape = list(eroded.shape)
    shape[axis] = n_out
    out = np.zeros(shape, dtype=bool)
    if m == 0:
        return out
    sl = [slice(None)] * eroded.ndim
    for offset in range(k):
        sl[axis] = slice(offset, offset + m)
        out[tuple(sl)] |= eroded
    return out


def _dilate_3x3_in_plane(mask: np.ndarray, axis_a: int, axis_b: int) -> np.ndarray:
    """Fast 1-voxel dilation in the 2D plane `(axis_a, axis_b)`."""
    if not mask.any():
        return mask.copy()
    pad_w = [(0, 0)] * mask.ndim
    pad_w[axis_a] = (1, 1)
    pad_w[axis_b] = (1, 1)
    padded = np.pad(mask, pad_w, mode="constant", constant_values=False)

    na = mask.shape[axis_a]
    nb = mask.shape[axis_b]
    out = np.zeros_like(mask, dtype=bool)
    sl = [slice(None)] * mask.ndim
    for da in (-1, 0, 1):
        sl[axis_a] = slice(1 + da, 1 + da + na)
        for db in (-1, 0, 1):
            sl[axis_b] = slice(1 + db, 1 + db + nb)
            out |= padded[tuple(sl)]
    return out


def _detect_inplane_thin_mask(occ: np.ndarray, axis: str, dz_ratio: float) -> np.ndarray:
    """Identify genuinely thin 1-2px features in the rotation plane without flagging curved disc rims.

    Uses anisotropic opening width along Z (`k_z = 2` when `dz_ratio >= 1.8`, else `3`)
    paired with width `3` along the in-plane horizontal axis, then excludes a 1-voxel skin
    around the thick core so solid circles/hulls are untouched while thin blades are 100% protected.
    """
    if not occ.any():
        return np.zeros_like(occ, dtype=bool)

    k_z = 2 if dz_ratio >= 1.8 else 3
    k_xy = 3
    inplane_axis = 1 if axis == "x" else (2 if axis == "y" else 1)

    if axis == "z":
        er = _erode_1d_bool(occ, k_xy, axis=1)
        er = _erode_1d_bool(er, k_xy, axis=2)
        di = _dilate_from_eroded_1d_bool(er, k_xy, occ.shape[2], axis=2)
        thick_core = _dilate_from_eroded_1d_bool(di, k_xy, occ.shape[1], axis=1)
        protected_core = _dilate_3x3_in_plane(thick_core, 1, 2)
    else:
        er = _erode_1d_bool(occ, k_z, axis=0)
        er = _erode_1d_bool(er, k_xy, axis=inplane_axis)
        di = _dilate_from_eroded_1d_bool(er, k_xy, occ.shape[inplane_axis], axis=inplane_axis)
        thick_core = _dilate_from_eroded_1d_bool(di, k_z, occ.shape[0], axis=0)
        protected_core = _dilate_3x3_in_plane(thick_core, 0, inplane_axis)

    return occ & (~protected_core)


def _normalize_rgb(base_rgb: np.ndarray, shape_zyx: tuple[int, int, int]) -> np.ndarray:
    """Normalize input base_rgb to float32 (Z, D, W, 3) in [0.0, 1.0]."""
    arr = np.asarray(base_rgb)
    if arr.shape[:3] != shape_zyx or arr.ndim != 4 or arr.shape[3] < 3:
        raise ValueError(f"Expected base_rgb shape {shape_zyx + (3,)}, got {arr.shape}")
    rgb = arr[..., :3].astype(np.float32, copy=False)
    if arr.dtype == np.uint8 or (rgb.size > 0 and float(np.max(rgb)) > 1.5):
        rgb = rgb * np.float32(1.0 / 255.0)
    return np.clip(rgb, 0.0, 1.0).astype(np.float32, copy=False)


def _rotated_physical_bounds_for_angle(
    occ_bounds: tuple[int, int, int, int, int, int],
    pivot_zyx: tuple[float, float, float],
    axis: str,
    angle_deg: float,
    dz_ratio: float,
) -> tuple[float, float, float, float, float, float]:
    """Return physical (x_lo, x_hi, y_lo, y_hi, z_lo, z_hi) relative to pivot for `angle_deg`."""
    z0, z1, y0, y1, x0, x1 = occ_bounds
    pz, py, px = pivot_zyx

    dx0, dx1 = float(x0) - px, float(x1) - px
    dy0, dy1 = float(y0) - py, float(y1) - py
    dz0, dz1 = (float(z0) - pz) * dz_ratio, (float(z1) - pz) * dz_ratio

    rad = np.deg2rad(float(angle_deg))
    c = float(np.cos(rad))
    s = float(np.sin(rad))

    if axis == "x":
        rys = (dy0 * c - dz0 * s, dy0 * c - dz1 * s, dy1 * c - dz0 * s, dy1 * c - dz1 * s)
        rzs = (dy0 * s + dz0 * c, dy0 * s + dz1 * c, dy1 * s + dz0 * c, dy1 * s + dz1 * c)
        return dx0, dx1, min(rys), max(rys), min(rzs), max(rzs)
    if axis == "y":
        rxs = (dx0 * c + dz0 * s, dx0 * c + dz1 * s, dx1 * c + dz0 * s, dx1 * c + dz1 * s)
        rzs = (-dx0 * s + dz0 * c, -dx0 * s + dz1 * c, -dx1 * s + dz0 * c, -dx1 * s + dz1 * c)
        return min(rxs), max(rxs), dy0, dy1, min(rzs), max(rzs)
    # axis == "z"
    rxs = (dx0 * c - dy0 * s, dx0 * c - dy1 * s, dx1 * c - dy0 * s, dx1 * c - dy1 * s)
    rys = (dx0 * s + dy0 * c, dx0 * s + dy1 * c, dx1 * s + dy0 * c, dx1 * s + dy1 * c)
    return min(rxs), max(rxs), min(rys), max(rys), dz0, dz1


def _bounds_to_grid_box(
    phys_bounds: tuple[float, float, float, float, float, float],
    pivot_zyx: tuple[float, float, float],
    dz_ratio: float,
    margin: int = 1,
) -> tuple[int, int, int, int, int, int]:
    """Convert physical bounds around pivot into integer output grid `(z_start, z_end, y_start, y_end, x_start, x_end)`."""
    x_lo, x_hi, y_lo, y_hi, z_lo, z_hi = phys_bounds
    pz, py, px = pivot_zyx
    m = max(0, int(margin))

    x_start = int(np.floor(px + x_lo)) - m
    x_end = int(np.ceil(px + x_hi)) + m
    y_start = int(np.floor(py + y_lo)) - m
    y_end = int(np.ceil(py + y_hi)) + m
    z_start = int(np.floor(pz + z_lo / dz_ratio)) - m
    z_end = int(np.ceil(pz + z_hi / dz_ratio)) + m

    x_end = max(x_start + 1, x_end)
    y_end = max(y_start + 1, y_end)
    z_end = max(z_start + 1, z_end)
    return z_start, z_end, y_start, y_end, x_start, x_end


def _build_subvoxel_taps(dz_ratio: float, same_plane_dz: bool) -> list[tuple[float, float]]:
    """Build fast rotation-plane sub-voxel supersampling offsets `(du_inplane, dv_other)`."""
    if same_plane_dz:
        if dz_ratio <= 1.2:
            u_offs = (-0.26, 0.26)
            v_offs = (-0.26 * dz_ratio, 0.26 * dz_ratio)
        else:
            u_offs = (-0.28, 0.28)
            n_z = min(5, max(3, int(np.ceil(dz_ratio * 1.1))))
            v_offs = tuple(float(v) for v in np.linspace(-0.36 * dz_ratio, 0.36 * dz_ratio, n_z))
    else:
        u_offs = (-0.26, 0.26)
        v_offs = (-0.26, 0.26)

    return [(float(u), float(v)) for u in u_offs for v in v_offs]


def _rotate_into_grid(
    occ: np.ndarray,
    rgb: np.ndarray,
    thin: np.ndarray,
    axis: str,
    angle_deg: float,
    dz_ratio: float,
    pivot_zyx: tuple[float, float, float],
    grid_box: tuple[int, int, int, int, int, int],
    extra_override: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray | None]:
    """Inverse-map `(occ, rgb)` into the specified `(z_start..z_end, y_start..y_end, x_start..x_end)` box."""
    Z, D, W = occ.shape
    pz, py, px = pivot_zyx
    z_start, z_end, y_start, y_end, x_start, x_end = grid_box

    Z_out = z_end - z_start
    D_out = y_end - y_start
    W_out = x_end - x_start

    occ_out = np.zeros((Z_out, D_out, W_out), dtype=bool)
    rgb_out = np.zeros((Z_out, D_out, W_out, 3), dtype=np.float32)
    ov_out = np.zeros((Z_out, D_out, W_out), dtype=np.int8) if extra_override is not None else None

    if not occ.any():
        return occ_out, rgb_out, ov_out

    cz = pz - float(z_start)
    cy = py - float(y_start)
    cx = px - float(x_start)

    rad = np.deg2rad(float(angle_deg))
    c = np.float32(np.cos(rad))
    s = np.float32(np.sin(rad))
    inv_dz = np.float32(1.0 / dz_ratio)
    dz_f = np.float32(dz_ratio)

    taps = _build_subvoxel_taps(dz_ratio, same_plane_dz=(axis in ("x", "y")))
    majority_thresh = (len(taps) // 2) + 1

    if axis == "x":
        xo_arr = np.arange(W_out, dtype=np.int32) + x_start
        valid_x = (xo_arr >= 0) & (xo_arr < W)
        if not valid_x.any():
            return occ_out, rgb_out, ov_out
        xs_val = xo_arr[valid_x]
        W_val = int(xs_val.size)

        occ_s = occ[:, :, xs_val]
        rgb_s = rgb[:, :, xs_val, :]
        thin_s = thin[:, :, xs_val]
        ov_s = extra_override[:, :, xs_val] if extra_override is not None else None

        yo_rel = (np.arange(D_out, dtype=np.float32) + np.float32(0.5) - np.float32(cy))[None, :]
        zo_rel_p = ((np.arange(Z_out, dtype=np.float32) + np.float32(0.5) - np.float32(cz)) * dz_f)[:, None]

        def _sample_x(dy_off: float, dz_off: float) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
            yr = yo_rel + np.float32(dy_off)
            zr = zo_rel_p + np.float32(dz_off)
            ys = yr * c + zr * s + np.float32(py)
            zs = (-yr * s + zr * c) * inv_dz + np.float32(pz)
            yi = np.floor(ys).astype(np.int32)
            zi = np.floor(zs).astype(np.int32)
            inb = (yi >= 0) & (yi < D) & (zi >= 0) & (zi < Z)
            zi_c = np.where(inb, zi, 0)
            yi_c = np.where(inb, yi, 0)
            hit = inb[:, :, None] & occ_s[zi_c, yi_c, :]
            return hit, zi_c, yi_c, thin_s[zi_c, yi_c, :]

        # 1. Exact voxel-center sample
        c_hit, c_zi, c_yi, _ = _sample_x(0.0, 0.0)
        sub_occ = c_hit.copy()
        sub_rgb = np.zeros((Z_out, D_out, W_val, 3), dtype=np.float32)
        if c_hit.any():
            sub_rgb[c_hit] = rgb_s[c_zi, c_yi, :][c_hit]

        sub_ov: np.ndarray | None = None
        if ov_s is not None:
            sub_ov = np.zeros((Z_out, D_out, W_val), dtype=np.int8)
            if c_hit.any():
                sub_ov[c_hit] = ov_s[c_zi, c_yi, :][c_hit]

        # 2. Sub-voxel taps for thin-blade rescue & zero-hole solid continuity
        miss_c = ~c_hit
        if miss_c.any():
            any_thin = np.zeros((Z_out, D_out, W_val), dtype=bool)
            hit_cnt = np.zeros((Z_out, D_out, W_val), dtype=np.int32)
            rgb_acc = np.zeros((Z_out, D_out, W_val, 3), dtype=np.float32)
            ov_acc = np.zeros((Z_out, D_out, W_val), dtype=np.int32) if ov_s is not None else None

            for dy_off, dz_off in taps:
                t_hit, t_zi, t_yi, t_thin = _sample_x(dy_off, dz_off)
                t_miss_hit = t_hit & miss_c
                if not t_miss_hit.any():
                    continue
                any_thin |= t_miss_hit & t_thin
                hit_cnt += t_miss_hit
                mh_z, mh_y, mh_x = np.nonzero(t_miss_hit)
                rgb_acc[mh_z, mh_y, mh_x] += rgb_s[t_zi[mh_z, mh_y], t_yi[mh_z, mh_y], mh_x]
                if ov_acc is not None and ov_s is not None:
                    ov_acc[mh_z, mh_y, mh_x] += ov_s[t_zi[mh_z, mh_y], t_yi[mh_z, mh_y], mh_x]

            rescue = miss_c & (any_thin | (hit_cnt >= majority_thresh))
            if rescue.any():
                sub_occ |= rescue
                rz, ry, rx = np.nonzero(rescue)
                sub_rgb[rz, ry, rx] = rgb_acc[rz, ry, rx] / hit_cnt[rz, ry, rx, None].astype(np.float32)
                if sub_ov is not None and ov_acc is not None:
                    sub_ov[rz, ry, rx] = np.sign(ov_acc[rz, ry, rx]).astype(np.int8)

        occ_out[:, :, valid_x] = sub_occ
        rgb_out[:, :, valid_x, :] = sub_rgb
        if ov_out is not None and sub_ov is not None:
            ov_out[:, :, valid_x] = sub_ov
        return occ_out, rgb_out, ov_out

    if axis == "y":
        yo_arr = np.arange(D_out, dtype=np.int32) + y_start
        valid_y = (yo_arr >= 0) & (yo_arr < D)
        if not valid_y.any():
            return occ_out, rgb_out, ov_out
        ys_val = yo_arr[valid_y]
        D_val = int(ys_val.size)

        occ_s = occ[:, ys_val, :]
        rgb_s = rgb[:, ys_val, :, :]
        thin_s = thin[:, ys_val, :]
        ov_s = extra_override[:, ys_val, :] if extra_override is not None else None

        xo_rel = (np.arange(W_out, dtype=np.float32) + np.float32(0.5) - np.float32(cx))[None, :]
        zo_rel_p = ((np.arange(Z_out, dtype=np.float32) + np.float32(0.5) - np.float32(cz)) * dz_f)[:, None]

        def _sample_y(dx_off: float, dz_off: float) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
            xr = xo_rel + np.float32(dx_off)
            zr = zo_rel_p + np.float32(dz_off)
            xs = xr * c - zr * s + np.float32(px)
            zs = (xr * s + zr * c) * inv_dz + np.float32(pz)
            xi = np.floor(xs).astype(np.int32)
            zi = np.floor(zs).astype(np.int32)
            inb = (xi >= 0) & (xi < W) & (zi >= 0) & (zi < Z)
            zi_c = np.where(inb, zi, 0)
            xi_c = np.where(inb, xi, 0)
            # occ_s[zi_c, :, xi_c] has shape (Z_out, W_out, D_val) -> transpose to (Z_out, D_val, W_out)
            hit = inb[:, None, :] & occ_s[zi_c, :, xi_c].transpose(0, 2, 1)
            th = thin_s[zi_c, :, xi_c].transpose(0, 2, 1)
            return hit, zi_c, xi_c, th

        c_hit, c_zi, c_xi, _ = _sample_y(0.0, 0.0)
        sub_occ = c_hit.copy()
        sub_rgb = np.zeros((Z_out, D_val, W_out, 3), dtype=np.float32)
        if c_hit.any():
            sub_rgb[c_hit] = rgb_s[c_zi, :, c_xi].transpose(0, 2, 1, 3)[c_hit]

        sub_ov = None
        if ov_s is not None:
            sub_ov = np.zeros((Z_out, D_val, W_out), dtype=np.int8)
            if c_hit.any():
                sub_ov[c_hit] = ov_s[c_zi, :, c_xi].transpose(0, 2, 1)[c_hit]

        miss_c = ~c_hit
        if miss_c.any():
            any_thin = np.zeros((Z_out, D_val, W_out), dtype=bool)
            hit_cnt = np.zeros((Z_out, D_val, W_out), dtype=np.int32)
            rgb_acc = np.zeros((Z_out, D_val, W_out, 3), dtype=np.float32)
            ov_acc = np.zeros((Z_out, D_val, W_out), dtype=np.int32) if ov_s is not None else None

            for dx_off, dz_off in taps:
                t_hit, t_zi, t_xi, t_thin = _sample_y(dx_off, dz_off)
                t_miss_hit = t_hit & miss_c
                if not t_miss_hit.any():
                    continue
                any_thin |= t_miss_hit & t_thin
                hit_cnt += t_miss_hit
                mh_z, mh_y, mh_x = np.nonzero(t_miss_hit)
                rgb_acc[mh_z, mh_y, mh_x] += rgb_s[t_zi[mh_z, mh_x], mh_y, t_xi[mh_z, mh_x]]
                if ov_acc is not None and ov_s is not None:
                    ov_acc[mh_z, mh_y, mh_x] += ov_s[t_zi[mh_z, mh_x], mh_y, t_xi[mh_z, mh_x]]

            rescue = miss_c & (any_thin | (hit_cnt >= majority_thresh))
            if rescue.any():
                sub_occ |= rescue
                rz, ry, rx = np.nonzero(rescue)
                sub_rgb[rz, ry, rx] = rgb_acc[rz, ry, rx] / hit_cnt[rz, ry, rx, None].astype(np.float32)
                if sub_ov is not None and ov_acc is not None:
                    sub_ov[rz, ry, rx] = np.sign(ov_acc[rz, ry, rx]).astype(np.int8)

        occ_out[:, valid_y, :] = sub_occ
        rgb_out[:, valid_y, :, :] = sub_rgb
        if ov_out is not None and sub_ov is not None:
            ov_out[:, valid_y, :] = sub_ov
        return occ_out, rgb_out, ov_out

    # Fallback: axis == "z" (yaw in XY plane)
    zo_arr = np.arange(Z_out, dtype=np.int32) + z_start
    valid_z = (zo_arr >= 0) & (zo_arr < Z)
    if not valid_z.any():
        return occ_out, rgb_out, ov_out
    zs_val = zo_arr[valid_z]
    Z_val = int(zs_val.size)

    occ_s = occ[zs_val, :, :]
    rgb_s = rgb[zs_val, :, :, :]
    thin_s = thin[zs_val, :, :]
    ov_s = extra_override[zs_val, :, :] if extra_override is not None else None

    xo_rel = (np.arange(W_out, dtype=np.float32) + np.float32(0.5) - np.float32(cx))[None, :]
    yo_rel = (np.arange(D_out, dtype=np.float32) + np.float32(0.5) - np.float32(cy))[:, None]

    def _sample_z(dx_off: float, dy_off: float) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
        xr = xo_rel + np.float32(dx_off)
        yr = yo_rel + np.float32(dy_off)
        xs = xr * c + yr * s + np.float32(px)
        ys = -xr * s + yr * c + np.float32(py)
        xi = np.floor(xs).astype(np.int32)
        yi = np.floor(ys).astype(np.int32)
        inb = (xi >= 0) & (xi < W) & (yi >= 0) & (yi < D)
        yi_c = np.where(inb, yi, 0)
        xi_c = np.where(inb, xi, 0)
        hit = inb[None, :, :] & occ_s[:, yi_c, xi_c]
        return hit, yi_c, xi_c, thin_s[:, yi_c, xi_c]

    c_hit, c_yi, c_xi, _ = _sample_z(0.0, 0.0)
    sub_occ = c_hit.copy()
    sub_rgb = np.zeros((Z_val, D_out, W_out, 3), dtype=np.float32)
    if c_hit.any():
        sub_rgb[c_hit] = rgb_s[:, c_yi, c_xi, :][c_hit]

    sub_ov = None
    if ov_s is not None:
        sub_ov = np.zeros((Z_val, D_out, W_out), dtype=np.int8)
        if c_hit.any():
            sub_ov[c_hit] = ov_s[:, c_yi, c_xi][c_hit]

    miss_c = ~c_hit
    if miss_c.any():
        any_thin = np.zeros((Z_val, D_out, W_out), dtype=bool)
        hit_cnt = np.zeros((Z_val, D_out, W_out), dtype=np.int32)
        rgb_acc = np.zeros((Z_val, D_out, W_out, 3), dtype=np.float32)
        ov_acc = np.zeros((Z_val, D_out, W_out), dtype=np.int32) if ov_s is not None else None

        for dx_off, dy_off in taps:
            t_hit, t_yi, t_xi, t_thin = _sample_z(dx_off, dy_off)
            t_miss_hit = t_hit & miss_c
            if not t_miss_hit.any():
                continue
            any_thin |= t_miss_hit & t_thin
            hit_cnt += t_miss_hit
            mh_z, mh_y, mh_x = np.nonzero(t_miss_hit)
            rgb_acc[mh_z, mh_y, mh_x] += rgb_s[mh_z, t_yi[mh_y, mh_x], t_xi[mh_y, mh_x]]
            if ov_acc is not None and ov_s is not None:
                ov_acc[mh_z, mh_y, mh_x] += ov_s[mh_z, t_yi[mh_y, mh_x], t_xi[mh_y, mh_x]]

        rescue = miss_c & (any_thin | (hit_cnt >= majority_thresh))
        if rescue.any():
            sub_occ |= rescue
            rz, ry, rx = np.nonzero(rescue)
            sub_rgb[rz, ry, rx] = rgb_acc[rz, ry, rx] / hit_cnt[rz, ry, rx, None].astype(np.float32)
            if sub_ov is not None and ov_acc is not None:
                sub_ov[rz, ry, rx] = np.sign(ov_acc[rz, ry, rx]).astype(np.int8)

    occ_out[valid_z, :, :] = sub_occ
    rgb_out[valid_z, :, :, :] = sub_rgb
    if ov_out is not None and sub_ov is not None:
        ov_out[valid_z, :, :] = sub_ov
    return occ_out, rgb_out, ov_out


def rotate_voxel_volume_isotropic(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    axis: str,
    angle_deg: float,
    dz_ratio: float,
    pivot_zyx: tuple[float, float, float] | None = None,
    thin_mask: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray]:
    """Rotate a 3D voxel occupancy & unlit RGB volume in isotropic physical space.

    Maps each voxel center into isotropic physical coordinates `(x, y, z * dz_ratio)`,
    computes the rotated bounding box with a 1-voxel margin, and inverse-maps (`R(-angle_deg)`)
    back into source coordinates using sub-voxel supersampling in the rotation plane so
    thin 1-2px rotor blades remain 100% solid at 45° and 90° without elliptical distortion
    or Swiss-cheese gaps.

    Args:
        occ: Boolean voxel occupancy array of shape `(Z, D, W)`.
        base_rgb: Unlit float32 RGB array of shape `(Z, D, W, 3)` in `[0.0, 1.0]`.
        axis: Rotation axis (`"x"` for Y-Z pitch, `"y"` for X-Z roll, or `"z"` for yaw).
        angle_deg: Rotation angle in degrees.
        dz_ratio: Physical vertical pixel height per Z-slice (`canonical_dz`, e.g., `H / Z`).
        pivot_zyx: Optional pivot `(pz, py, px)` in source voxel coordinates; defaults to
            volume center `(0.5 * Z, 0.5 * D, 0.5 * W)`.
        thin_mask: Optional boolean mask `(Z, D, W)` of thin 1-2px structural features.

    Returns:
        `(occ_out, rgb_out)` with `occ_out` bool `(Z_out, D_out, W_out)` and `rgb_out`
        float32 `(Z_out, D_out, W_out, 3)` in `[0.0, 1.0]`.
    """
    occ_b = np.asarray(occ, dtype=bool)
    if occ_b.ndim != 3:
        raise ValueError(f"Expected 3D occ array (Z, D, W), got shape {occ_b.shape}")
    Z, D, W = occ_b.shape
    rgb = _normalize_rgb(base_rgb, (Z, D, W))

    ax = str(axis).strip().lower()
    if ax not in ("x", "y", "z"):
        raise ValueError(f"Unsupported rotation axis {axis!r}; expected 'x' or 'y'")

    dz = max(1e-3, float(dz_ratio))

    if not occ_b.any():
        return np.zeros_like(occ_b, dtype=bool), np.zeros((Z, D, W, 3), dtype=np.float32)

    if pivot_zyx is None:
        piv = (0.5 * float(Z), 0.5 * float(D), 0.5 * float(W))
    else:
        piv = (float(pivot_zyx[0]), float(pivot_zyx[1]), float(pivot_zyx[2]))

    thin = (
        np.asarray(thin_mask, dtype=bool)
        if thin_mask is not None
        else _detect_inplane_thin_mask(occ_b, ax, dz)
    )

    zs, ys, xs = np.nonzero(occ_b)
    occ_bounds = (
        int(zs.min()),
        int(zs.max()) + 1,
        int(ys.min()),
        int(ys.max()) + 1,
        int(xs.min()),
        int(xs.max()) + 1,
    )
    phys_bounds = _rotated_physical_bounds_for_angle(occ_bounds, piv, ax, float(angle_deg), dz)
    grid_box = _bounds_to_grid_box(phys_bounds, piv, dz, margin=1)

    occ_out, rgb_out, _ = _rotate_into_grid(
        occ=occ_b,
        rgb=rgb,
        thin=thin,
        axis=ax,
        angle_deg=float(angle_deg),
        dz_ratio=dz,
        pivot_zyx=piv,
        grid_box=grid_box,
    )
    return occ_out, rgb_out


def _extract_user_brush_override_3d(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    vb: ViewBundle,
    preset: dict[str, Any],
    user_emissive_masks: dict[str, Any] | None,
    user_team_masks: dict[str, Any] | None,
) -> tuple[np.ndarray | None, np.ndarray | None]:
    """Capture 2D brush overrides (+1 force, -1 erase) in 3D source voxel space so they rotate with the part."""
    if not user_emissive_masks and not user_team_masks:
        return None, None
    if not occ.any():
        return None, None

    Z, D, W = occ.shape
    vol_src = VoxelVolume(
        occ=occ,
        thin_mask=np.zeros_like(occ, dtype=bool),
        view_bundle=vb,
        z_height_px=vb.H,
    )
    normals_src = compute_sdf_normals(occ, sigma=float(preset.get("normal_smooth_sigma", 1.4)))
    em_base, tm_base = extract_emissive_and_team_masks(
        vb, vol_src, base_rgb, normals_src, preset, user_emissive_masks=None, user_team_masks=None
    )
    em_user, tm_user = extract_emissive_and_team_masks(
        vb,
        vol_src,
        base_rgb,
        normals_src,
        preset,
        user_emissive_masks=user_emissive_masks,
        user_team_masks=user_team_masks,
    )

    em_ov: np.ndarray | None = None
    if user_emissive_masks:
        diff_e = em_user - em_base
        ov = np.zeros((Z, D, W), dtype=np.int8)
        ov[(em_user >= 0.99) & (diff_e > 0.05)] = 1
        ov[(em_user <= 0.01) & (diff_e < -0.05)] = -1
        if ov.any():
            em_ov = ov

    tm_ov: np.ndarray | None = None
    if user_team_masks:
        diff_t = tm_user - tm_base
        ov = np.zeros((Z, D, W), dtype=np.int8)
        ov[(tm_user >= 0.99) & (diff_t > 0.05)] = 1
        ov[(tm_user <= 0.01) & (diff_t < -0.05)] = -1
        if ov.any():
            tm_ov = ov

    return em_ov, tm_ov


def _shade_rotated_frame(
    occ_i: np.ndarray,
    rgb_i: np.ndarray,
    vb: ViewBundle,
    preset: dict[str, Any],
    em_ov_i: np.ndarray | None = None,
    tm_ov_i: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Recompute SDF normals, Voxel AO, emissive/team masks, and directional lighting for one rotated frame."""
    sigma = float(preset.get("normal_smooth_sigma", 1.4))
    ao_radius = int(preset.get("ao_radius", 2))
    ao_strength = float(preset.get("ao_strength", 0.45))
    light_strength = float(preset.get("light_strength", 0.30))
    light_azimuth = float(preset.get("light_azimuth", 315.0))
    light_elevation = float(preset.get("light_elevation", 52.0))
    rim_strength = float(preset.get("rim_strength", 0.12))
    normal_convention = str(preset.get("normal_convention", "opengl"))
    quantize_colors = int(preset.get("quantize_colors", 0))

    normals = compute_sdf_normals(occ_i, sigma=sigma)
    ao = compute_voxel_ao(occ_i, radius=ao_radius, normals=normals)
    ao_clean = np.where(occ_i, ao, 1.0).astype(np.float32)

    vol_i = VoxelVolume(
        occ=occ_i,
        thin_mask=np.zeros_like(occ_i, dtype=bool),
        view_bundle=vb,
        z_height_px=vb.H,
    )
    emissive_mask, team_mask = extract_emissive_and_team_masks(
        vb,
        vol_i,
        rgb_i,
        normals,
        preset,
        user_emissive_masks=None,
        user_team_masks=None,
    )

    if em_ov_i is not None:
        emissive_mask = np.where(em_ov_i > 0, 1.0, np.where(em_ov_i < 0, 0.0, emissive_mask)).astype(np.float32)
    if tm_ov_i is not None:
        team_mask = np.where(tm_ov_i > 0, 1.0, np.where(tm_ov_i < 0, 0.0, team_mask)).astype(np.float32)

    color_lit = np.zeros(occ_i.shape + (4,), dtype=np.uint8)
    emissive_rgba = np.zeros(occ_i.shape + (4,), dtype=np.uint8)
    team_rgba = np.zeros(occ_i.shape + (4,), dtype=np.uint8)
    normal_rgba = encode_normal_map(normals, occ_i, convention=normal_convention)

    zz, yy, xx = np.nonzero(occ_i)
    if zz.size > 0:
        b_pts = rgb_i[zz, yy, xx].astype(np.float32, copy=False)
        n_pts = normals[zz, yy, xx]
        ao_pts = ao_clean[zz, yy, xx]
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

        ndotv = np.abs(ny * 0.55 + nz * 0.83516465)
        rim = ((1.0 - np.clip(ndotv, 0.0, 1.0)) ** 2.5) * np.clip(nz * 0.5 + 0.5, 0.2, 1.0)
        rim_add = rim_strength * rim * 0.30

        non_em = 1.0 - em_pts
        eff_ao = 1.0 - non_em * ao_strength * (1.0 - ao_pts)
        eff_lit = 1.0 + non_em * (lit_factor - 1.0)
        shade_mul = eff_lit * eff_ao

        lit_pts = np.clip(b_pts * shade_mul[:, None] + (non_em * rim_add)[:, None], 0.0, 1.0)
        lit_u8 = np.clip(np.round(lit_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        palette_colors = resolve_active_palette_colors(preset)
        if palette_colors:
            lit_u8 = snap_rgb_pts_oklab(lit_u8, palette_colors, em_pts=em_pts, tm_pts=tm_pts)
        elif quantize_colors > 0:
            lit_u8 = _quantize_rgb_pts(lit_u8, quantize_colors)

        lit_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        lit_rgba_1d[:, :3] = lit_u8
        lit_rgba_1d[:, 3] = 255
        color_lit[zz, yy, xx] = lit_rgba_1d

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

    return color_lit, normal_rgba, emissive_rgba, team_rgba, ao_clean


def bake_multiframe_rotated_part(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    vb: ViewBundle,
    preset: dict[str, Any],
    axis: str,
    frame_count: int,
    symmetry_period: int = 360,
    canonical_dz: float = 1.0,
    pivot_norm: tuple[float, float] = (0.5, 0.5),
    pivot_z_norm: float = 0.5,
    thin_mask: np.ndarray | None = None,
    user_emissive_masks: dict[str, Any] | None = None,
    user_team_masks: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Bake an N-frame X/Y-rotated part stack with unified union bounds and per-frame re-shading.

    All `N` frames share one union bounding box (`slice_size`, `pivot_xy`, `z_start`, `z_end`,
    `z_pivot_offset`) centered on the physical pivot so there is zero frame-to-frame wobble,
    and each frame is independently shaded in 3D so SDF normals, directional sunlight, rim light,
    and Voxel AO stay physically consistent across 360° / 180° / 90° cycles.

    Returns:
        Dict containing sequential stacked maps (`(frame_count * Zs, Yp, Xp, 4)` uint8 for
        `color`, `normal`, `emissive`, `team_mask`; `(frame_count * Zs, Yp, Xp)` float32 for
        `ao`), plus `frame_count`, `slices_per_frame`, `pivot_xy`, `tight_box_xy`,
        `z_start`, `z_end`, and `z_pivot_offset` (signed offset `z_start - pz` so caller
        aligns the stack at `round(target_z_center + z_pivot_offset)`).
    """
    occ_b = np.asarray(occ, dtype=bool)
    if occ_b.ndim != 3:
        raise ValueError(f"Expected 3D occ array (Z, D, W), got shape {occ_b.shape}")
    Z, D, W = occ_b.shape
    rgb = _normalize_rgb(base_rgb, (Z, D, W))

    ax = str(axis).strip().lower()
    if ax not in ("x", "y"):
        raise ValueError(f"bake_multiframe_rotated_part supports axis in {{'x', 'y'}}, got {axis!r}")

    n_frames = max(2, min(16, int(frame_count)))
    sym = int(round(float(symmetry_period)))
    if sym not in (360, 180, 90):
        raise ValueError(f"symmetry_period must be in {{360, 180, 90}}, got {symmetry_period!r}")

    dz = max(1e-3, float(canonical_dz))
    px = float(pivot_norm[0]) * float(W)
    py = float(pivot_norm[1]) * float(D)
    pz = float(pivot_z_norm) * float(Z)
    piv = (pz, py, px)

    if not occ_b.any():
        x0 = max(0, min(W - 1, int(round(px))))
        y0 = max(0, min(D - 1, int(round(py))))
        x1 = min(W, x0 + 1)
        y1 = min(D, y0 + 1)
        hp, wp = max(1, y1 - y0), max(1, x1 - x0)
        z_start = int(round(pz))
        return {
            "color": np.zeros((n_frames, hp, wp, 4), dtype=np.uint8),
            "normal": np.zeros((n_frames, hp, wp, 4), dtype=np.uint8),
            "emissive": np.zeros((n_frames, hp, wp, 4), dtype=np.uint8),
            "team_mask": np.zeros((n_frames, hp, wp, 4), dtype=np.uint8),
            "ao": np.ones((n_frames, hp, wp), dtype=np.float32),
            "frame_count": int(n_frames),
            "slices_per_frame": 1,
            "pivot_xy": (float(px - float(x0)), float(py - float(y0))),
            "tight_box_xy": (int(x0), int(y0), int(x1), int(y1)),
            "z_start": z_start,
            "z_end": z_start + 1,
            "z_pivot_offset": float(float(z_start) - pz),
        }

    thin = (
        np.asarray(thin_mask, dtype=bool)
        if thin_mask is not None
        else _detect_inplane_thin_mask(occ_b, ax, dz)
    )

    em_ov_src, tm_ov_src = _extract_user_brush_override_3d(
        occ_b, rgb, vb, preset, user_emissive_masks, user_team_masks
    )

    # 1. Unified union physical bounding box across ALL N frames
    zs, ys, xs = np.nonzero(occ_b)
    occ_bounds = (
        int(zs.min()),
        int(zs.max()) + 1,
        int(ys.min()),
        int(ys.max()) + 1,
        int(xs.min()),
        int(xs.max()) + 1,
    )

    angles = [float(i) * (float(sym) / float(n_frames)) for i in range(n_frames)]
    u_x_lo, u_x_hi = float("inf"), float("-inf")
    u_y_lo, u_y_hi = float("inf"), float("-inf")
    u_z_lo, u_z_hi = float("inf"), float("-inf")
    for ang in angles:
        x_lo, x_hi, y_lo, y_hi, z_lo, z_hi = _rotated_physical_bounds_for_angle(
            occ_bounds, piv, ax, ang, dz
        )
        if x_lo < u_x_lo:
            u_x_lo = x_lo
        if x_hi > u_x_hi:
            u_x_hi = x_hi
        if y_lo < u_y_lo:
            u_y_lo = y_lo
        if y_hi > u_y_hi:
            u_y_hi = y_hi
        if z_lo < u_z_lo:
            u_z_lo = z_lo
        if z_hi > u_z_hi:
            u_z_hi = z_hi

    union_box = _bounds_to_grid_box(
        (u_x_lo, u_x_hi, u_y_lo, u_y_hi, u_z_lo, u_z_hi), piv, dz, margin=1
    )
    z_start_u, _, y_start_u, _, x_start_u, _ = union_box
    cz_u = pz - float(z_start_u)
    cy_u = py - float(y_start_u)
    cx_u = px - float(x_start_u)

    # 2. Sample all N frames into the shared union grid
    occ_frames: list[np.ndarray] = []
    rgb_frames: list[np.ndarray] = []
    em_ov_frames: list[np.ndarray | None] = []
    tm_ov_frames: list[np.ndarray | None] = []

    for ang in angles:
        o_i, r_i, e_i = _rotate_into_grid(
            occ=occ_b,
            rgb=rgb,
            thin=thin,
            axis=ax,
            angle_deg=ang,
            dz_ratio=dz,
            pivot_zyx=piv,
            grid_box=union_box,
            extra_override=em_ov_src,
        )
        t_i: np.ndarray | None = None
        if tm_ov_src is not None:
            _, _, t_i = _rotate_into_grid(
                occ=occ_b,
                rgb=rgb,
                thin=thin,
                axis=ax,
                angle_deg=ang,
                dz_ratio=dz,
                pivot_zyx=piv,
                grid_box=union_box,
                extra_override=tm_ov_src,
            )
        occ_frames.append(o_i)
        rgb_frames.append(r_i)
        em_ov_frames.append(e_i)
        tm_ov_frames.append(t_i)

    # 3. Tight-crop XY & Z across the UNION of all N frames before shading
    union_occ = occ_frames[0].copy()
    for i in range(1, n_frames):
        union_occ |= occ_frames[i]

    u_zs = np.nonzero(union_occ.any(axis=(1, 2)))[0]
    z0 = int(u_zs[0])
    z1 = int(u_zs[-1]) + 1
    u_ys = np.nonzero(union_occ[z0:z1].any(axis=(0, 2)))[0]
    u_xs = np.nonzero(union_occ[z0:z1].any(axis=(0, 1)))[0]
    y0, y1 = int(u_ys[0]), int(u_ys[-1]) + 1
    x0, x1 = int(u_xs[0]), int(u_xs[-1]) + 1

    Zs = z1 - z0
    Yp = y1 - y0
    Xp = x1 - x0

    # 4. Per-frame 3D re-shading & sequential stacking along axis 0
    color_stack = np.empty((n_frames * Zs, Yp, Xp, 4), dtype=np.uint8)
    normal_stack = np.empty((n_frames * Zs, Yp, Xp, 4), dtype=np.uint8)
    emissive_stack = np.empty((n_frames * Zs, Yp, Xp, 4), dtype=np.uint8)
    team_stack = np.empty((n_frames * Zs, Yp, Xp, 4), dtype=np.uint8)
    ao_stack = np.empty((n_frames * Zs, Yp, Xp), dtype=np.float32)

    for i in range(n_frames):
        occ_crop = occ_frames[i][z0:z1, y0:y1, x0:x1]
        rgb_crop = rgb_frames[i][z0:z1, y0:y1, x0:x1]
        em_crop = em_ov_frames[i][z0:z1, y0:y1, x0:x1] if em_ov_frames[i] is not None else None
        tm_crop = tm_ov_frames[i][z0:z1, y0:y1, x0:x1] if tm_ov_frames[i] is not None else None

        c_i, n_i, e_i, t_i, a_i = _shade_rotated_frame(
            occ_crop, rgb_crop, vb, preset, em_ov_i=em_crop, tm_ov_i=tm_crop
        )
        s0 = i * Zs
        s1 = s0 + Zs
        color_stack[s0:s1] = c_i
        normal_stack[s0:s1] = n_i
        emissive_stack[s0:s1] = e_i
        team_stack[s0:s1] = t_i
        ao_stack[s0:s1] = a_i

    z_start = int(z_start_u + z0)
    z_end = int(z_start_u + z1)
    z_pivot_offset = float(float(z_start) - pz)
    pivot_xy = (float(cx_u - float(x0)), float(cy_u - float(y0)))
    tight_box_xy = (
        int(x_start_u + x0),
        int(y_start_u + y0),
        int(x_start_u + x1),
        int(y_start_u + y1),
    )

    return {
        "color": color_stack,
        "normal": normal_stack,
        "emissive": emissive_stack,
        "team_mask": team_stack,
        "ao": ao_stack,
        "frame_count": int(n_frames),
        "slices_per_frame": int(Zs),
        "pivot_xy": pivot_xy,
        "tight_box_xy": tight_box_xy,
        "z_start": z_start,
        "z_end": z_end,
        "z_pivot_offset": z_pivot_offset,
    }
