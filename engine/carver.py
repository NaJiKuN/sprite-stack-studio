"""Vectorized 3D visual-hull voxel carving, thin-feature protection, rounding, bevel, and hollowing."""

from __future__ import annotations

from typing import Any

import numpy as np

from .cavity import apply_cavity_carving, suggest_cavity_masks
from .preflight import label_connected_components_4
from .presets import get_default_preset
from .types import PartRegion, ViewBundle, VoxelVolume, part_region_from_dict


def _erode_1d(arr: np.ndarray, k: int, axis: int) -> np.ndarray:
    """Exact 1D morphological erosion of width k returning length N-k+1 along `axis`."""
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


def _dilate_from_eroded_1d(eroded: np.ndarray, k: int, n_out: int, axis: int) -> np.ndarray:
    """Exact 1D morphological dilation of width k restoring length `n_out` from `_erode_1d`."""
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


def _open_1d(arr: np.ndarray, k: int, axis: int) -> np.ndarray:
    if k <= 1:
        return arr.astype(bool, copy=True)
    er = _erode_1d(arr, k, axis)
    return _dilate_from_eroded_1d(er, k, arr.shape[axis], axis)


def _open_2d_xy(occ: np.ndarray, k: int) -> np.ndarray:
    """Exact 2D (k x k) square morphological opening on every XY slice simultaneously."""
    if k <= 1:
        return occ.astype(bool, copy=True)
    _, D, W = occ.shape
    er_x = _erode_1d(occ, k, axis=2)
    if er_x.shape[2] == 0:
        return np.zeros_like(occ, dtype=bool)
    er_xy = _erode_1d(er_x, k, axis=1)
    if er_xy.shape[1] == 0:
        return np.zeros_like(occ, dtype=bool)
    di_y = _dilate_from_eroded_1d(er_xy, k, D, axis=1)
    return _dilate_from_eroded_1d(di_y, k, W, axis=2)


def compute_thin_protection_mask(occ: np.ndarray, thin_protect_px: int = 3) -> np.ndarray:
    """Identify thin structural features (< thin_protect_px) via fast vectorized XY & Z opening.

    Any occupied voxel removed by a morphological opening of width `thin_protect_px`
    (radius `max(1, thin_protect_px // 2)`) along XY slices OR Z columns is marked True,
    protecting helicopter blades, gun barrels, antennas, wings, and infantry limbs from
    rounding, bevel, cavity carving, and shell hollowing.
    """
    occ_b = np.asarray(occ, dtype=bool)
    k = int(thin_protect_px)
    if k <= 1 or not occ_b.any():
        return np.zeros_like(occ_b, dtype=bool)

    # Opening of width k removes features with thickness < k (e.g., k=3 protects 1px and 2px features)
    opened_xy = _open_2d_xy(occ_b, k)
    opened_z = _open_1d(occ_b, k, axis=0)
    thin_mask = occ_b & ((~opened_xy) | (~opened_z))
    return thin_mask


def _sample_vertical_silhouette(alpha_2d: np.ndarray, slice_count: int) -> np.ndarray:
    """Sample elevation silhouette (H, L) onto Z slices (z=0 bottom .. z=Z-1 top).

    Preserves thin horizontal features (e.g. 2px helicopter rotor blades) when H > Z
    so they never fall between Z sampling rows.
    """
    H, L = alpha_2d.shape
    Z = max(1, int(slice_count))
    if Z == 1:
        return alpha_2d[H // 2 : H // 2 + 1, :].copy()

    rows = np.clip(np.round(np.linspace(H - 1, 0, Z)).astype(np.int32), 0, H - 1)
    sampled = alpha_2d[rows, :].copy()

    # If downsampling along Z, protect thin horizontal bands from being skipped between rows
    if H > Z:
        stride = int(np.ceil(H / float(Z)))
        if stride >= 2:
            opened_v = _open_1d(alpha_2d, stride + 1, axis=0)
            thin_v = alpha_2d & (~opened_v)
            if thin_v.any():
                thin_r, thin_c = np.nonzero(thin_v)
                mapped_z = np.clip(
                    np.round((H - 1 - thin_r) * (Z - 1) / float(max(1, H - 1))).astype(np.int32),
                    0,
                    Z - 1,
                )
                sampled[mapped_z, thin_c] = True

    return sampled


def _eval_part_mask(shape_zyx: tuple[int, int, int], part: PartRegion) -> np.ndarray:
    """Evaluate a PartRegion's union of Cylinder and Box ShapeSpecs in normalized 0..1 space."""
    Z, D, W = shape_zyx
    mask = np.zeros((Z, D, W), dtype=bool)
    if not part.visible or not part.shapes:
        return mask

    xs = (np.arange(W, dtype=np.float32) + 0.5) / float(max(1, W))
    ys = (np.arange(D, dtype=np.float32) + 0.5) / float(max(1, D))
    zs = (np.arange(Z, dtype=np.float32) + 0.5) / float(max(1, Z))

    for s in part.shapes:
        z_in = (zs >= s.z0) & (zs <= s.z1)
        if not z_in.any():
            continue
        if s.type == "box":
            x_in = (xs >= s.x0) & (xs <= s.x1)
            y_in = (ys >= s.y0) & (ys <= s.y1)
            if x_in.any() and y_in.any():
                mask |= z_in[:, None, None] & y_in[None, :, None] & x_in[None, None, :]
        else:
            r = max(1e-6, float(s.radius))
            dx = (xs[None, :] - float(s.cx)) / r
            dy = (ys[:, None] - float(s.cy)) / r
            xy_in = (dx * dx + dy * dy) <= 1.0
            if xy_in.any():
                mask |= z_in[:, None, None] & xy_in[None, :, :]

    return mask


def _apply_superellipse_rounding_subset(
    occ: np.ndarray,
    subset_mask: np.ndarray,
    protected_mask: np.ndarray,
    rounding: float,
) -> np.ndarray:
    """Apply per-slice active-bbox superellipse rounding strictly within `subset_mask`."""
    r = float(np.clip(rounding, 0.0, 1.0))
    if r <= 1e-4:
        return occ

    Z, D, W = occ.shape
    p = float(np.clip(2.0 / (r ** 0.75), 2.0, 40.0))
    xs = np.arange(W, dtype=np.float32)[None, :]
    ys = np.arange(D, dtype=np.float32)[:, None]

    out = occ.copy()
    for z in range(Z):
        sl_target = out[z] & subset_mask[z]
        if not sl_target.any():
            continue
        row_any = sl_target.any(axis=1)
        col_any = sl_target.any(axis=0)
        y_idx = np.nonzero(row_any)[0]
        x_idx = np.nonzero(col_any)[0]
        y0, y1 = int(y_idx[0]), int(y_idx[-1])
        x0, x1 = int(x_idx[0]), int(x_idx[-1])

        # Skip tiny regions that are too narrow to round sensibly
        if (x1 - x0) < 3 or (y1 - y0) < 3:
            continue

        cx = 0.5 * (x0 + x1)
        cy = 0.5 * (y0 + y1)
        rx = max(1.0, 0.5 * (x1 - x0) + 0.5)
        ry = max(1.0, 0.5 * (y1 - y0) + 0.5)

        nx = np.abs(xs - cx) / rx
        ny = np.abs(ys - cy) / ry
        inside = (np.power(nx, p) + np.power(ny, p)) <= 1.0

        # Remove corners ONLY inside subset_mask and NEVER inside protected_mask (thin_mask / exempt)
        remove = sl_target & (~inside) & (~protected_mask[z])
        if remove.any():
            out[z] &= ~remove

    return out


def _apply_edge_bevel(
    occ: np.ndarray,
    protected_mask: np.ndarray,
    bevel: float,
) -> np.ndarray:
    """Apply subtle top-rim edge bevel strictly preserving thin features and solid bases."""
    b = float(np.clip(bevel, 0.0, 1.0))
    Z, D, W = occ.shape
    if b <= 1e-4 or Z < 3:
        return occ

    out = occ.copy()
    # Number of bevel passes: 1 for subtle/medium bevel, 2 for strong bevel >= 0.70
    passes = 2 if b >= 0.70 else 1

    for step in range(passes):
        p = np.pad(out, ((1, 1), (1, 1), (1, 1)), mode="constant", constant_values=False)
        occ_above = p[2:, 1:-1, 1:-1]
        occ_below = p[:-2, 1:-1, 1:-1]
        exposed_top = out & (~occ_above) & occ_below

        # Count 4-connected XY neighbors on same slice
        n_xy = (
            p[1:-1, :-2, 1:-1].astype(np.int8)
            + p[1:-1, 2:, 1:-1].astype(np.int8)
            + p[1:-1, 1:-1, :-2].astype(np.int8)
            + p[1:-1, 1:-1, 2:].astype(np.int8)
        )
        if b < 0.35 and step == 0:
            # Subtle architectural bevel: soften sharp 90-degree outer top corners only
            rim = exposed_top & (n_xy <= 2)
        else:
            # Full perimeter chamfer on exposed top rim
            rim = exposed_top & (n_xy <= 3)

        # Never bevel bottom slice (z=0), thin features, or rounding-exempt parts
        rim[0, :, :] = False
        rim &= ~protected_mask
        if not rim.any():
            break
        out &= ~rim

    return out


def _erode_3d_box(occ: np.ndarray, thickness: int) -> np.ndarray:
    """Vectorized 3D separable (3x3x3) box erosion repeated `thickness` times."""
    t = max(1, int(thickness))
    cur = occ.astype(bool, copy=True)
    for _ in range(t):
        if not cur.any():
            return cur
        pz = np.pad(cur, ((1, 1), (0, 0), (0, 0)), mode="constant", constant_values=False)
        ez = pz[:-2] & pz[1:-1] & pz[2:]
        py = np.pad(ez, ((0, 0), (1, 1), (0, 0)), mode="constant", constant_values=False)
        ey = py[:, :-2, :] & py[:, 1:-1, :] & py[:, 2:, :]
        px = np.pad(ey, ((0, 0), (0, 0), (1, 1)), mode="constant", constant_values=False)
        cur = px[:, :, :-2] & px[:, :, 1:-1] & px[:, :, 2:]
    return cur


def _rgb_and_sat(rgba: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Return normalized float32 RGB [0..1], HSV saturation [0..1], and binary alpha mask."""
    rgb = rgba[..., :3].astype(np.float32)
    rgb *= 1.0 / 255.0
    mx = rgb.max(axis=-1)
    mn = rgb.min(axis=-1)
    sat = np.where(mx > 1e-6, (mx - mn) / np.maximum(mx, 1e-6), 0.0)
    return rgb, sat, rgba[..., 3] >= 128


def apply_photo_hull_carving(
    occ: np.ndarray,
    thin_mask: np.ndarray,
    vb: ViewBundle,
    strength: float = 0.45,
) -> np.ndarray:
    """True silhouette-preserving Photo-Hull Space Carving on upper tiers above wide bases.

    Prunes extruded visual-hull ghost walls on narrower upper structures (such as side radar
    dishes or detached pods whose TOP view shows the lower bunker deck/lights) while strictly
    preserving FRONT, BACK, and SIDE silhouettes (>= 98% invariant) and keeping `thin_mask`
    structural features exempt.

    Args:
        occ: Boolean occupancy volume of shape (Z, D, W).
        thin_mask: Boolean thin-feature protection mask of shape (Z, D, W).
        vb: Aligned 4-view ViewBundle.
        strength: Upper-tier carving aggressiveness in [0.0, 1.0] (default 0.45).

    Returns:
        Carved boolean occupancy volume of shape (Z, D, W).
    """
    occ_b = np.asarray(occ, dtype=bool)
    thin_b = np.asarray(thin_mask, dtype=bool)
    s = float(np.clip(strength, 0.0, 1.0))
    if s <= 1e-3 or not occ_b.any():
        return occ_b.copy()

    Z, D, W = occ_b.shape
    H = int(vb.H)
    if Z < 4 or D < 3 or W < 3 or H < 1:
        return occ_b.copy()

    # STEP 1 — Detect Upper-Tier Slices (narrower than 72% of ground base footprint)
    base_z_end = max(2, Z // 6)
    base_area = int(occ_b[:base_z_end].any(axis=0).sum())
    if base_area <= 0:
        return occ_b.copy()

    z_min_cand = max(2, Z // 4)
    z_areas = occ_b.sum(axis=(1, 2))
    upper_z_mask = np.zeros(Z, dtype=bool)
    upper_z_mask[z_min_cand:] = z_areas[z_min_cand:] < (0.72 * base_area)
    upper_zs = np.nonzero(upper_z_mask)[0]
    if len(upper_zs) == 0:
        return occ_b.copy()

    z0 = int(upper_zs[0])
    z1 = int(upper_zs[-1]) + 1

    # Crop once to the tight XY union of upper slices for fast vectorized throughput
    upper_xy = occ_b[z0:z1].any(axis=0)
    ys_u = np.nonzero(upper_xy.any(axis=1))[0]
    xs_u = np.nonzero(upper_xy.any(axis=0))[0]
    if len(ys_u) < 3 or len(xs_u) < 3:
        return occ_b.copy()
    uy0, uy1 = int(ys_u[0]), int(ys_u[-1]) + 1
    ux0, ux1 = int(xs_u[0]), int(xs_u[-1]) + 1

    # STEP 2 — Perceptual Color Comparison (TOP vs FRONT/BACK with RGB + saturation distance)
    z_rows = np.clip(np.round(np.linspace(H - 1, 0, Z)), 0, max(0, H - 1)).astype(np.int32)
    z_rows_u = z_rows[z0:z1]

    top_rgb, top_sat, _ = _rgb_and_sat(vb.views[0][uy0:uy1, ux0:ux1])
    f_rgb, f_sat, f_a = _rgb_and_sat(vb.views[2][z_rows_u, ux0:ux1])
    b_rgb, b_sat, b_a = _rgb_and_sat(vb.views[3][z_rows_u, ::-1][:, ux0:ux1])

    Uz, Du, Wu = z1 - z0, uy1 - uy0, ux1 - ux0
    em_raw = np.zeros((Uz, Du, Wu), dtype=np.float32)

    df = np.empty((Du, Wu, 3), dtype=np.float32)
    ef = np.empty((Du, Wu), dtype=np.float32)
    eb = np.empty((Du, Wu), dtype=np.float32)
    tmp = np.empty((Du, Wu), dtype=np.float32)

    for zi in range(Uz):
        np.subtract(top_rgb, f_rgb[zi][None, :, :], out=df)
        np.multiply(df[..., 0], df[..., 0], out=ef)
        np.multiply(df[..., 1], df[..., 1], out=tmp)
        ef += tmp
        np.multiply(df[..., 2], df[..., 2], out=tmp)
        ef += tmp
        np.sqrt(ef, out=ef)
        np.subtract(top_sat, f_sat[zi][None, :], out=tmp)
        np.abs(tmp, out=tmp)
        tmp *= 0.55
        ef += tmp

        np.subtract(top_rgb, b_rgb[zi][None, :, :], out=df)
        np.multiply(df[..., 0], df[..., 0], out=eb)
        np.multiply(df[..., 1], df[..., 1], out=tmp)
        eb += tmp
        np.multiply(df[..., 2], df[..., 2], out=tmp)
        eb += tmp
        np.sqrt(eb, out=eb)
        np.subtract(top_sat, b_sat[zi][None, :], out=tmp)
        np.abs(tmp, out=tmp)
        tmp *= 0.55
        eb += tmp

        fa = f_a[zi]
        ba = b_a[zi]
        both = fa & ba
        em_slice = em_raw[zi]
        em_slice[:, both] = np.minimum(ef[:, both], eb[:, both])
        only_f = fa & (~ba)
        if only_f.any():
            em_slice[:, only_f] = ef[:, only_f]
        only_b = ba & (~fa)
        if only_b.any():
            em_slice[:, only_b] = eb[:, only_b]

    # 3-slice vertical min prevents isolated 1-slice highlight rims from over-carving solid roofs
    em_3z = em_raw.copy()
    if Uz > 1:
        np.minimum(em_3z[1:], em_raw[:-1], out=em_3z[1:])
        np.minimum(em_3z[:-1], em_raw[1:], out=em_3z[:-1])

    # Identify detached narrow secondary X-islands occluded in SIDE by a wider main structure
    occ_u = occ_b[z0:z1, uy0:uy1, ux0:ux1]
    sec_islands_per_z: list[list[tuple[int, int, int]] | None] = [None] * Uz
    any_island_x = np.zeros(Wu, dtype=bool)
    for zi in range(Uz):
        if not upper_z_mask[z0 + zi]:
            continue
        sl_c = occ_u[zi]
        col_any = sl_c.any(axis=0)
        pad_c = np.zeros(Wu + 2, dtype=np.int8)
        pad_c[1:-1] = col_any
        dc = np.diff(pad_c)
        r_starts = np.nonzero(dc == 1)[0]
        r_ends = np.nonzero(dc == -1)[0]
        if len(r_starts) >= 2:
            widths = r_ends - r_starts
            max_w = int(widths.max())
            found: list[tuple[int, int, int]] = []
            for rs, re, rw in zip(r_starts.tolist(), r_ends.tolist(), widths.tolist()):
                if rw < int(0.85 * max_w) and rw <= int(0.30 * W):
                    ys_isl = np.nonzero(sl_c[:, rs:re].any(axis=1))[0]
                    if len(ys_isl) > int(1.5 * rw):
                        found.append((rs, re, rw))
                        any_island_x[rs:re] = True
            if found:
                sec_islands_per_z[zi] = found

    # Compute chromaticity-boosted directional error strictly on secondary island columns (on-demand)
    ecf_i = ecb_i = col_ecf_i = col_ecb_i = x_to_loc = None
    if any_island_x.any():
        ix = np.nonzero(any_island_x)[0]
        top_rgb_i = top_rgb[:, ix, :]
        top_sat_i = top_sat[:, ix]
        top_ch_i = top_rgb_i - top_rgb_i.mean(axis=-1, keepdims=True)
        f_rgb_i = f_rgb[:, ix, :]
        f_sat_i = f_sat[:, ix]
        f_ch_i = f_rgb_i - f_rgb_i.mean(axis=-1, keepdims=True)
        f_a_i = f_a[:, ix]
        b_rgb_i = b_rgb[:, ix, :]
        b_sat_i = b_sat[:, ix]
        b_ch_i = b_rgb_i - b_rgb_i.mean(axis=-1, keepdims=True)
        b_a_i = b_a[:, ix]

        Ni = len(ix)
        ecf_i = np.empty((Uz, Du, Ni), dtype=np.float32)
        ecb_i = np.empty((Uz, Du, Ni), dtype=np.float32)
        for zi in range(Uz):
            d1 = top_rgb_i - f_rgb_i[zi][None, :, :]
            e1 = np.sqrt(
                d1[..., 0] * d1[..., 0] + d1[..., 1] * d1[..., 1] + d1[..., 2] * d1[..., 2]
            ) + 0.55 * np.abs(top_sat_i - f_sat_i[zi][None, :])
            dc1 = top_ch_i - f_ch_i[zi][None, :, :]
            c1 = np.sqrt(
                dc1[..., 0] * dc1[..., 0] + dc1[..., 1] * dc1[..., 1] + dc1[..., 2] * dc1[..., 2]
            )
            d2 = top_rgb_i - b_rgb_i[zi][None, :, :]
            e2 = np.sqrt(
                d2[..., 0] * d2[..., 0] + d2[..., 1] * d2[..., 1] + d2[..., 2] * d2[..., 2]
            ) + 0.55 * np.abs(top_sat_i - b_sat_i[zi][None, :])
            dc2 = top_ch_i - b_ch_i[zi][None, :, :]
            c2 = np.sqrt(
                dc2[..., 0] * dc2[..., 0] + dc2[..., 1] * dc2[..., 1] + dc2[..., 2] * dc2[..., 2]
            )
            fa = f_a_i[zi][None, :]
            ba = b_a_i[zi][None, :]
            ecf_i[zi] = np.where(fa, e1 + 1.8 * c1, np.where(ba, e2 + 1.8 * c2, 0.0))
            ecb_i[zi] = np.where(ba, e2 + 1.8 * c2, np.where(fa, e1 + 1.8 * c1, 0.0))

        occ_i = occ_u[:, :, ix]
        vf = occ_i & f_a_i[:, None, :]
        vb_m = occ_i & b_a_i[:, None, :]
        cnt_f = vf.sum(axis=0).astype(np.float32)
        cnt_b = vb_m.sum(axis=0).astype(np.float32)
        col_ecf_i = np.where(cnt_f > 0, (ecf_i * vf).sum(axis=0) / np.maximum(cnt_f, 1.0), 0.0)
        col_ecb_i = np.where(cnt_b > 0, (ecb_i * vb_m).sum(axis=0) / np.maximum(cnt_b, 1.0), 0.0)
        x_to_loc = np.full(Wu, -1, dtype=np.int32)
        x_to_loc[ix] = np.arange(Ni, dtype=np.int32)

    # STEP 3 — Single-Sweep Top-Down Silhouette-Preserving Prefix-Peak Peeling
    # Top-down sweep converges to the exact fixed-point of multi-pass top-down peeling in 1 pass.
    color_thresh = float(np.clip(0.58 - 0.36 * s, 0.18, 0.55))
    rel_margin = max(0.03, 0.10 - 0.10 * s)

    out = occ_b.copy()
    sub = out[z0:z1, uy0:uy1, ux0:ux1]
    thin_u = thin_b[z0:z1, uy0:uy1, ux0:ux1]
    peeled_3d = np.zeros_like(sub)

    for zi in range(Uz - 1, -1, -1):
        z = z0 + zi
        if not upper_z_mask[z]:
            continue
        sl_full = sub[zi]
        ys_s = np.nonzero(sl_full.any(axis=1))[0]
        if len(ys_s) < 3:
            continue
        xs_s = np.nonzero(sl_full.any(axis=0))[0]
        if len(xs_s) < 3:
            continue
        sy0, sy1 = int(ys_s[0]), int(ys_s[-1]) + 1
        sx0, sx1 = int(xs_s[0]), int(xs_s[-1]) + 1

        sl_c = sl_full[sy0:sy1, sx0:sx1]
        th_c = thin_u[zi, sy0:sy1, sx0:sx1]
        if z + 1 < Z:
            ab_full = sub[zi + 1] if (zi + 1) < Uz else out[z + 1, uy0:uy1, ux0:ux1]
            not_above = ~ab_full[sy0:sy1, sx0:sx1]
        else:
            not_above = np.ones_like(sl_c)
        if not (sl_c & not_above & (~th_c)).any():
            continue

        sec = sec_islands_per_z[zi]
        if sec and x_to_loc is not None and ecb_i is not None and ecf_i is not None:
            err_back_use = em_3z[zi, sy0:sy1, sx0:sx1].copy()
            err_front_use = em_3z[zi, sy0:sy1, sx0:sx1].copy()
            for rs, re, rw in sec:
                ls0, ls1 = rs - sx0, re - sx0
                if ls0 < 0 or ls1 > (sx1 - sx0):
                    continue
                occ_p = sl_c[:, ls0:ls1]
                ys_isl = np.nonzero(occ_p.any(axis=1))[0]
                if len(ys_isl) <= int(1.5 * rw):
                    continue
                loc_cols = x_to_loc[rs:re]
                row_cnt = occ_p.sum(axis=1).astype(np.float32)
                win_len = max(6, min(len(ys_isl) // 2, int(round(1.15 * rw))))
                for target_arr, ec_slice, col_ec in (
                    (err_back_use, ecb_i[zi, sy0:sy1][:, loc_cols], col_ecb_i[sy0:sy1][:, loc_cols]),
                    (err_front_use, ecf_i[zi, sy0:sy1][:, loc_cols], col_ecf_i[sy0:sy1][:, loc_cols]),
                ):
                    ec_p = 0.25 * ec_slice + 0.75 * col_ec
                    row_mean = np.where(
                        row_cnt > 0, (ec_p * occ_p).sum(axis=1) / np.maximum(row_cnt, 1.0), 0.0
                    )
                    rm_sub = row_mean[ys_isl]
                    if len(rm_sub) > win_len:
                        cs_rm = np.concatenate([[0.0], np.cumsum(rm_sub)])
                        win_means = (cs_rm[win_len:] - cs_rm[:-win_len]) / float(win_len)
                        best_win_err = float(win_means.min())
                    else:
                        best_win_err = float(rm_sub.min())
                    shifted_row = color_thresh + (row_mean - (best_win_err + rel_margin))
                    shifted_pix = color_thresh + (ec_p - (best_win_err + rel_margin))
                    target_arr[:, ls0:ls1] = 0.85 * shifted_row[:, None] + 0.15 * shifted_pix
        else:
            err_back_use = em_3z[zi, sy0:sy1, sx0:sx1]
            err_front_use = err_back_use

        h_s = sy1 - sy0
        y_loc = np.arange(h_s, dtype=np.int32)[:, None]
        init_cnt_y = sl_c.sum(axis=0)
        min_keep_y = np.maximum(2, (0.15 * init_cnt_y).astype(np.int32))
        init_cnt_x = sl_c.sum(axis=1)
        min_keep_x = np.maximum(2, (0.15 * init_cnt_x).astype(np.int32))
        peeled_s = peeled_3d[zi, sy0:sy1, sx0:sx1]

        def _peel_side(from_front: bool, err_2d: np.ndarray) -> None:
            el_all = sl_c & not_above & (~th_c)
            act_cols = np.nonzero((el_all & (err_2d > color_thresh)).any(axis=0))[0]
            if len(act_cols) == 0:
                return
            sc = sl_c[::-1, act_cols] if from_front else sl_c[:, act_cols]
            th = th_c[::-1, act_cols] if from_front else th_c[:, act_cols]
            nab = not_above[::-1, act_cols] if from_front else not_above[:, act_cols]
            er = err_2d[::-1, act_cols] if from_front else err_2d[:, act_cols]
            mk_y = min_keep_y[act_cols]

            el = sc & nab & (~th)
            ab_block = sc & (~nab) & (~th)
            past_blocker = np.cumsum(ab_block.astype(np.int16), axis=0) > 0
            occ_cs = np.cumsum((sc & (~th)).astype(np.int16), axis=0)
            tot_y = sc.sum(axis=0, keepdims=True)
            max_peel = np.maximum(0, tot_y - mk_y[None, :])
            valid = el & (~past_blocker) & (occ_cs <= max_peel)

            excess = np.where(valid, er - color_thresh, np.where(ab_block, -1e4, 0.0)).astype(
                np.float32
            )
            cs = np.cumsum(excess, axis=0)
            best_val = cs.max(axis=0)
            best_pos = np.argmax(cs, axis=0)
            has_peel = best_val > 0.05
            if not has_peel.any():
                return
            peel_sub = has_peel[None, :] & (y_loc <= best_pos[None, :]) & valid
            if from_front:
                peel_sub = peel_sub[::-1, :]
            if not peel_sub.any():
                return

            peel = np.zeros_like(sl_c)
            peel[:, act_cols] = peel_sub
            # Enforce SIDE silhouette invariant along every (z, y) row: keep >= min_keep_x voxels
            cnt_x = sl_c.sum(axis=1)
            peel_x = peel.sum(axis=1)
            over = (peel_x > 0) & ((cnt_x - peel_x) < min_keep_x)
            if over.any():
                for yi in np.nonzero(over)[0].tolist():
                    allow = int(cnt_x[yi] - min_keep_x[yi])
                    if allow <= 0:
                        peel[yi, :] = False
                    else:
                        xs = np.nonzero(peel[yi])[0]
                        if len(xs) > allow:
                            errs = err_2d[yi, xs]
                            drop_idx = np.argpartition(errs, -allow)[-allow:]
                            peel[yi, :] = False
                            peel[yi, xs[drop_idx]] = True
            sl_c[peel] = False
            peeled_s[peel] = True

        _peel_side(False, err_back_use)
        _peel_side(True, err_front_use)

    # STEP 4 — Bottom-up cleanup of tiny unsupported 1-2px edge whiskers stranded strictly adjacent
    # to peeled wings (never touches real thin features like rotors/antennas that had no wing peeled)
    if peeled_3d.any():
        for zi in range(Uz):
            p_sl = peeled_3d[zi]
            if not p_sl.any():
                continue
            z = z0 + zi
            sl_c = sub[zi]
            if not sl_c.any():
                continue
            below_occ = (
                sub[zi - 1]
                if zi > 0
                else (out[z - 1, uy0:uy1, ux0:ux1] if z > 0 else np.ones_like(sl_c))
            )
            adj_p = np.zeros_like(sl_c)
            adj_p[1:, :] |= p_sl[:-1, :]
            adj_p[:-1, :] |= p_sl[1:, :]
            adj_p[:, 1:] |= p_sl[:, :-1]
            adj_p[:, :-1] |= p_sl[:, 1:]
            if not (sl_c & adj_p).any():
                continue

            labels, num = label_connected_components_4(sl_c)
            if num <= 1:
                continue
            counts = np.bincount(labels.ravel(), minlength=num + 1)
            touch_labs = np.unique(labels[sl_c & adj_p])
            dust = np.zeros_like(sl_c)
            for lab in touch_labs.tolist():
                if lab <= 0 or counts[lab] > 48:
                    continue
                comp_m = labels == lab
                # Must be pure thin-skin edge shell (zero solid non-thin core) AND completely
                # unsupported from below (floating stranded whisker, never a roof-mounted antenna!)
                if (comp_m & (~thin_u[zi])).any():
                    continue
                if (comp_m & below_occ).any():
                    continue
                dust |= comp_m
            if dust.any():
                cnt_y_now = sl_c.sum(axis=0)
                cnt_x_now = sl_c.sum(axis=1)
                dy_cnt = dust.sum(axis=0)
                dx_cnt = dust.sum(axis=1)
                bad_c = (dy_cnt > 0) & ((cnt_y_now - dy_cnt) < 2)
                bad_r = (dx_cnt > 0) & ((cnt_x_now - dx_cnt) < 2)
                if bad_c.any():
                    dust[:, bad_c] = False
                if bad_r.any():
                    dust[bad_r, :] = False
                if dust.any():
                    sl_c[dust] = False

    return out


def _has_any_cavity_mask(cavity_masks: dict[str, Any] | None) -> bool:
    if not cavity_masks:
        return False
    for val in cavity_masks.values():
        if val is None:
            continue
        if isinstance(val, str):
            if val.strip():
                return True
        elif isinstance(val, np.ndarray):
            if val.size > 0 and bool(np.any(val != 0)):
                return True
        else:
            return True
    return False


def _runs_1d_bool(vec: np.ndarray) -> list[tuple[int, int]]:
    """Return contiguous True (start, end) half-open intervals in a 1D bool array."""
    if vec.size == 0 or not vec.any():
        return []
    pad = np.zeros(vec.size + 2, dtype=np.int8)
    pad[1:-1] = vec
    d = np.diff(pad)
    starts = np.nonzero(d == 1)[0].tolist()
    ends = np.nonzero(d == -1)[0].tolist()
    return list(zip(starts, ends))


def _prune_cartesian_thin_ghosts(occ: np.ndarray, vb: ViewBundle) -> np.ndarray:
    """Top-down silhouette-preserving removal of upper-tier thin-mast Cartesian ghost walls.

    In 4-view visual hulls (`TOP & SIDE & FRONT & BACK`), whenever narrow vertical poles
    (e.g. roof antennas, masts, pipes) share Z slices with a longer upper structure (e.g. a
    crane boom or turret), the intersection extrudes every 1-3px antenna along the entire
    length of the boom into razor-thin ghost fin-walls, and extrudes the wide boom into
    detached thin wafers at the antenna's depth.

    Runs strictly on upper-tier slices (area < 72% of base footprint) before thin-feature
    protection, preserving >= 99.9% of SIDE, FRONT, and BACK silhouettes and never pruning
    wide solid structures (e.g. symmetric 4-corner towers, roof decks, or hatches).
    """
    out = occ.astype(bool, copy=True)
    Z, D, W = out.shape
    H = int(vb.H)
    if Z < 4 or D < 3 or W < 3 or H < 1 or not out.any():
        return out

    base_z_end = max(2, Z // 6)
    base_area = int(out[:base_z_end].any(axis=0).sum())
    if base_area <= 0:
        return out

    z_min_cand = max(2, Z // 4)
    z_areas = out.sum(axis=(1, 2))
    upper_z_mask = np.zeros(Z, dtype=bool)
    upper_z_mask[z_min_cand:] = z_areas[z_min_cand:] < (0.72 * base_area)
    if not upper_z_mask.any():
        return out

    z_rows = np.clip(np.round(np.linspace(H - 1, 0, Z)), 0, max(0, H - 1)).astype(np.int32)
    top_rgb, top_sat, _ = _rgb_and_sat(vb.views[0])
    f_rgb, f_sat, f_a = _rgb_and_sat(vb.views[2][z_rows])
    b_rgb, b_sat, b_a = _rgb_and_sat(vb.views[3][z_rows, ::-1])

    thin_lim = max(3, int(round(0.055 * min(W, D))))

    for z in range(Z - 1, z_min_cand - 1, -1):
        if not upper_z_mask[z]:
            continue
        sl = out[z]
        if not sl.any():
            continue

        orig_row_cov = sl.any(axis=1)
        orig_col_cov = sl.any(axis=0)
        yr = _runs_1d_bool(orig_row_cov)
        xr = _runs_1d_bool(orig_col_cov)
        M, N = len(yr), len(xr)
        above = out[z + 1] if (z + 1 < Z) else np.zeros_like(sl)

        # Pass 1: Disjoint Cartesian product (M >= 2 Y-runs x N >= 2 X-runs)
        if M >= 2 and N >= 2:
            exists = np.zeros((M, N), dtype=bool)
            sup_above = np.zeros((M, N), dtype=bool)
            cell_err = np.full((M, N), 1e3, dtype=np.float32)
            cell_wy = np.zeros((M, N), dtype=np.int32)
            cell_wx = np.zeros((M, N), dtype=np.int32)

            for i, (y0, y1) in enumerate(yr):
                ly = y1 - y0
                for j, (x0, x1) in enumerate(xr):
                    wx = x1 - x0
                    patch = sl[y0:y1, x0:x1]
                    if not patch.any():
                        continue
                    exists[i, j] = True
                    cell_wy[i, j] = ly
                    cell_wx[i, j] = wx
                    if (patch & above[y0:y1, x0:x1]).any():
                        sup_above[i, j] = True

                    tp = top_rgb[y0:y1, x0:x1][patch]
                    ts = top_sat[y0:y1, x0:x1][patch]
                    _, px_loc = np.nonzero(patch)
                    px_abs = x0 + px_loc

                    df = tp - f_rgb[z, px_abs]
                    ef_v = np.sqrt(df[:, 0] ** 2 + df[:, 1] ** 2 + df[:, 2] ** 2) + 0.55 * np.abs(
                        ts - f_sat[z, px_abs]
                    )
                    db = tp - b_rgb[z, px_abs]
                    eb_v = np.sqrt(db[:, 0] ** 2 + db[:, 1] ** 2 + db[:, 2] ** 2) + 0.55 * np.abs(
                        ts - b_sat[z, px_abs]
                    )
                    fa_v = f_a[z, px_abs]
                    ba_v = b_a[z, px_abs]
                    if i == M - 1 and i != 0:
                        e_use = np.where(fa_v, ef_v, eb_v)
                    elif i == 0 and i != M - 1:
                        e_use = np.where(ba_v, eb_v, ef_v)
                    else:
                        e_use = np.where(
                            fa_v & ba_v,
                            np.minimum(ef_v, eb_v),
                            np.where(fa_v, ef_v, eb_v),
                        )
                    cell_err[i, j] = float(e_use.mean()) if e_use.size else 1e3

            kept = sup_above.copy()
            score = cell_err.copy()
            for i in range(M):
                for j in range(N):
                    if not exists[i, j]:
                        score[i, j] = 1e6
                        continue
                    ly, wx = int(cell_wy[i, j]), int(cell_wx[i, j])
                    mn = max(1, min(ly, wx))
                    mx = max(ly, wx)
                    if mn <= thin_lim and mx >= 2.5 * mn:
                        score[i, j] += 0.50 * float(np.log(mx / float(mn)))

            # Greedy silhouette cover: ensure every non-empty Y-run and X-run has >= 1 kept cell
            while True:
                row_cov = kept.any(axis=1)
                col_cov = kept.any(axis=0)
                uncov_r = [i for i in range(M) if exists[i].any() and not row_cov[i]]
                uncov_c = [j for j in range(N) if exists[:, j].any() and not col_cov[j]]
                if not uncov_r and not uncov_c:
                    break
                best = None
                best_key = None
                for i in range(M):
                    for j in range(N):
                        if not exists[i, j] or kept[i, j]:
                            continue
                        gains = (1 if (i in uncov_r) else 0) + (1 if (j in uncov_c) else 0)
                        if gains == 0:
                            continue
                        key = (-gains, float(score[i, j]))
                        if best_key is None or key < best_key:
                            best_key = key
                            best = (i, j)
                if best is None:
                    break
                kept[best[0], best[1]] = True

            # Prune strictly thin-blade extrusion ghosts and redundant tiny cross-dots
            for i in range(M):
                for j in range(N):
                    if not exists[i, j] or kept[i, j]:
                        continue
                    ly, wx = int(cell_wy[i, j]), int(cell_wx[i, j])
                    mn = max(1, min(ly, wx))
                    mx = max(ly, wx)
                    is_thin_blade = (mn <= thin_lim) and (mx >= 2.5 * mn)
                    is_tiny_cross_dot = (
                        (mx <= thin_lim + 1)
                        and sup_above[:, j].any()
                        and kept[i, :].any()
                    )
                    if not (is_thin_blade or is_tiny_cross_dot):
                        continue

                    y0, y1 = yr[i]
                    x0, x1 = xr[j]
                    saved = sl[y0:y1, x0:x1].copy()
                    sl[y0:y1, x0:x1] = False
                    lost_r = int((orig_row_cov[y0:y1] & (~sl[y0:y1].any(axis=1))).sum())
                    lost_c = int((orig_col_cov[x0:x1] & (~sl[:, x0:x1].any(axis=0))).sum())
                    if lost_r > max(1, int(0.05 * ly)) or lost_c > max(1, int(0.05 * wx)):
                        sl[y0:y1, x0:x1] = saved

        # Pass 2: Continuous-SIDE thin-mast un-extrusion (handles 0px gap between antenna & boom)
        if N >= 2 and above.any():
            xr_now = _runs_1d_bool(sl.any(axis=0))
            if len(xr_now) >= 2:
                for x0, x1 in xr_now:
                    wx = x1 - x0
                    if wx > thin_lim:
                        continue
                    col_occ_y = sl[:, x0:x1].any(axis=1)
                    ys_now = np.nonzero(col_occ_y)[0]
                    if ys_now.size == 0:
                        continue
                    ly_now = int(ys_now[-1] - ys_now[0] + 1)
                    if ly_now < max(8, 3 * wx):
                        continue
                    ab_y = above[:, x0:x1].any(axis=1)
                    ys_ab = np.nonzero(ab_y)[0]
                    if ys_ab.size == 0:
                        continue
                    ya0, ya1 = int(ys_ab[0]), int(ys_ab[-1]) + 1
                    ly_ab = ya1 - ya0
                    if ly_ab > max(4, 2 * wx) or ly_now < 3 * ly_ab:
                        continue
                    # Only clear Y-rows outside the antenna's exact anchored [ya0..ya1] band
                    # that are already covered by another column on slice z (100% SIDE-safe,
                    # and avoids +2px/slice dilation drift down tall masts)
                    keep_y = np.zeros(D, dtype=bool)
                    keep_y[ya0:ya1] = True
                    other_row_cov = sl[:, :x0].any(axis=1) | sl[:, x1:].any(axis=1)
                    clear_y = col_occ_y & (~keep_y) & other_row_cov
                    if not clear_y.any():
                        continue
                    # Ensure every X pixel inside [x0:x1] remains covered inside keep_y
                    saved_col = sl[:, x0:x1].copy()
                    orig_x_cov = saved_col.any(axis=0)
                    sl[clear_y, x0:x1] = False
                    if (orig_x_cov & (~sl[:, x0:x1].any(axis=0))).any():
                        # Fallback to +-1px band if mast stepped slightly horizontally
                        sl[:, x0:x1] = saved_col
                        keep_y[max(0, ya0 - 1) : min(D, ya1 + 1)] = True
                        clear_y = col_occ_y & (~keep_y) & other_row_cov
                        sl[clear_y, x0:x1] = False
                        if (orig_x_cov & (~sl[:, x0:x1].any(axis=0))).any():
                            sl[:, x0:x1] = saved_col

    return out


def build_voxel_volume(
    vb: ViewBundle,
    preset: dict[str, Any] | None,
    parts: list[PartRegion] | list[dict[str, Any]] | None = None,
    cavity_masks: dict[str, Any] | None = None,
) -> VoxelVolume:
    """Build a 3D VoxelVolume from an aligned 4-view ViewBundle via vectorized NumPy carving.

    Coordinate convention (occ shape (Z, D, W)):
        - z=0 bottom .. z=Z-1 top
        - y=0 BACK (TOP row 0) .. y=D-1 FRONT (TOP row D-1)
        - x=0 LEFT (TOP col 0) .. x=W-1 RIGHT (TOP col W-1)
        - TOP   (D, W) -> top_alpha[y, x]
        - SIDE  (H, D) -> left-facing (col 0=FRONT, col D-1=BACK) -> side_sampled[:, ::-1] -> [z, y]
        - FRONT (H, W) -> col 0=LEFT, col W-1=RIGHT -> front_sampled -> [z, x]
        - BACK  (H, W) -> col 0=RIGHT, col W-1=LEFT -> back_sampled[:, ::-1] -> [z, x]
    """
    base_cat = preset.get("category", "building") if isinstance(preset, dict) else "building"
    cfg = get_default_preset(str(base_cat))
    if preset:
        cfg.update(preset)

    Z = max(2, int(cfg.get("slice_count", 36)))
    W, D, H = int(vb.W), int(vb.D), int(vb.H)

    # 1. Extract binary alpha silhouettes
    top_a = vb.views[0][..., 3] >= 128        # (D, W)
    side_a = vb.views[1][..., 3] >= 128       # (H, D)
    front_a = vb.views[2][..., 3] >= 128      # (H, W)
    back_a = vb.views[3][..., 3] >= 128       # (H, W)

    # Sample elevations onto Z slices (z=0 bottom .. z=Z-1 top) with thin-feature protection
    side_zy = _sample_vertical_silhouette(side_a, Z)[:, ::-1]   # (Z, D): col 0=FRONT -> y=D-1
    front_zx = _sample_vertical_silhouette(front_a, Z)          # (Z, W): col 0=LEFT  -> x=0
    back_zx = _sample_vertical_silhouette(back_a, Z)[:, ::-1]   # (Z, W): col 0=RIGHT -> x=W-1

    # Pure vectorized visual hull intersection: TOP(y,x) & SIDE(z,y) & FRONT(z,x) & BACK(z,x)
    occ = (
        top_a[None, :, :]
        & side_zy[:, :, None]
        & front_zx[:, None, :]
        & back_zx[:, None, :]
    )

    # 1b. Silhouette-preserving de-ghosting of upper-tier thin-mast Cartesian extrusions
    occ = _prune_cartesian_thin_ghosts(occ, vb)

    # 2. Optional Left/Right symmetry enforcement
    if bool(cfg.get("symmetry", False)):
        occ = occ | occ[:, :, ::-1]

    # 3. Thin-feature protection mask (computed before rounding, bevel, photo-hull, cavity, hollowing!)
    thin_protect_px = int(cfg.get("thin_protect_px", 3))
    # Scale thin protection cleanly when in draft mode, keeping minimum 2px if enabled
    eff_thin_px = (
        max(2, int(round(thin_protect_px * vb.scale_used)))
        if thin_protect_px > 1
        else thin_protect_px
    )
    thin_mask = compute_thin_protection_mask(occ, thin_protect_px=eff_thin_px)

    # Normalize optional PartRegions and precompute masks for per-part overrides
    parsed_parts: list[PartRegion] = []
    part_masks: list[tuple[PartRegion, np.ndarray]] = []
    if parts:
        for p in parts:
            pr = part_region_from_dict(p) if isinstance(p, dict) else p
            if pr.visible:
                parsed_parts.append(pr)
                part_masks.append((pr, _eval_part_mask((Z, D, W), pr)))

    # 4. Distance-Field Superellipse Rounding & Edge Bevel (respecting thin_mask & part overrides)
    global_rounding = float(cfg.get("rounding", 0.0))
    global_bevel = float(cfg.get("bevel", 0.0))

    override_round_any = np.zeros((Z, D, W), dtype=bool)
    bevel_exempt = np.zeros((Z, D, W), dtype=bool)
    for pr, pmask in part_masks:
        if pr.override_rounding is not None:
            override_round_any |= pmask
            if float(pr.override_rounding) <= 1e-4:
                bevel_exempt |= pmask

    if global_rounding > 1e-4:
        occ = _apply_superellipse_rounding_subset(
            occ,
            subset_mask=~override_round_any,
            protected_mask=thin_mask | override_round_any,
            rounding=global_rounding,
        )

    for pr, pmask in part_masks:
        if pr.override_rounding is not None and float(pr.override_rounding) > 1e-4:
            occ = _apply_superellipse_rounding_subset(
                occ,
                subset_mask=pmask,
                protected_mask=thin_mask,
                rounding=float(pr.override_rounding),
            )

    if global_bevel > 1e-4:
        occ = _apply_edge_bevel(
            occ,
            protected_mask=thin_mask | bevel_exempt,
            bevel=global_bevel,
        )

    # 4b. Silhouette-Preserving Photo-Hull Space Carving on narrower upper tiers
    photo_hull_strength = float(cfg.get("photo_hull_strength", 0.45))
    if bool(cfg.get("photo_hull_enabled", False)) and photo_hull_strength > 1e-3:
        occ = apply_photo_hull_carving(
            occ,
            thin_mask=thin_mask,
            vb=vb,
            strength=photo_hull_strength,
        )

    # 5. Cavity Carving (applied if cavity_enabled OR user painted cavity masks are provided)
    cavity_applied_mask: np.ndarray | None = None
    has_user_cavity = _has_any_cavity_mask(cavity_masks)
    cavity_enabled = bool(cfg.get("cavity_enabled", False))

    if has_user_cavity or cavity_enabled:
        active_masks = cavity_masks if has_user_cavity else suggest_cavity_masks(
            vb,
            contrast_delta=float(cfg.get("cavity_contrast", 0.22)),
            enclosure_min=float(cfg.get("cavity_enclosure", 0.65)),
        )
        raw_relief = int(cfg.get("relief_depth_px", 4))
        eff_relief = max(1, int(round(raw_relief * vb.scale_used))) if raw_relief > 0 else 0
        occ, carved_mask = apply_cavity_carving(
            occ,
            thin_mask=thin_mask,
            masks=active_masks,
            relief_depth_px=eff_relief,
            default_mode=str(cfg.get("cavity_mode", "relief")),
        )
        cavity_applied_mask = carved_mask

    # 6. Optional Shell Hollowing (3D interior erosion keeping wall `shell_thickness` voxels thick)
    shell_hollow = bool(cfg.get("shell_hollow", False))
    shell_thickness = max(1, int(cfg.get("shell_thickness", 2)))
    has_override_hollow_true = any(
        pr.override_hollow is True for pr, _ in part_masks
    )

    if shell_hollow or has_override_hollow_true:
        interior = _erode_3d_box(occ, thickness=shell_thickness)
        hollow_allowed = np.full((Z, D, W), shell_hollow, dtype=bool)
        for pr, pmask in part_masks:
            if pr.override_hollow is False:
                hollow_allowed &= ~pmask
            elif pr.override_hollow is True:
                hollow_allowed |= pmask
        to_hollow = interior & hollow_allowed & (~thin_mask)
        occ = occ & (~to_hollow)

    # Ensure thin_mask only marks surviving occupied voxels
    thin_mask = thin_mask & occ
    z_height_px = max(1, int(round(H * float(cfg.get("z_scale", 1.0)))))

    return VoxelVolume(
        occ=occ,
        thin_mask=thin_mask,
        view_bundle=vb,
        z_height_px=z_height_px,
        cavity_applied_mask=cavity_applied_mask,
    )
