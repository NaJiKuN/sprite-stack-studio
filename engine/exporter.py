"""GPU-safe Sprite-Stack Atlas Packer, VRAM Estimator, and Asset Bundle Exporter.

Clean-Room MIT Attribution: 4-pass sub-pixel 2x baking concept inspired by
`sp00nznet/tiberiansun-recomp` (MIT, `hdvox`); pure NumPy clean-room implementation.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import shutil
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .materials import DEFAULT_MATERIAL_LUT
from .palette import resolve_palette_lock_metadata
from .vsvox import (
    FLAG_HAS_PRECOMPUTED_DF,
    FLAG_HAS_TRUE_UNDERSIDE,
    build_vsvox_from_baked_parts,
    write_vsvox_file,
    write_vsvox_manifest,
)
from .types import (
    BakedPart,
    SocketSpec,
    ViewBundle,
    motion_spec_from_dict,
    motion_spec_to_dict,
    recoil_spec_from_dict,
    recoil_spec_to_dict,
    socket_spec_from_dict,
    socket_spec_to_dict,
)

EXPORT_SCHEMA_VERSION = "3.0"
STUDIO_ROOT = Path(__file__).resolve().parent.parent


def _scale2x_masks_batch(vol_rgba: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Compute exact Eric's Pixel Expansion (`Scale2x` / `EPX`) 4-subpixel routing masks on `(N, H, W, 4)`."""
    arr = np.asarray(vol_rgba, dtype=np.uint8)
    pad = np.pad(arr, ((0, 0), (1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0)
    A = pad[:, :-2, 1:-1, :]  # up
    B = pad[:, 1:-1, 2:, :]   # right
    C = pad[:, 1:-1, :-2, :]  # left
    D = pad[:, 2:, 1:-1, :]   # down

    ca = np.all(C == A, axis=-1)
    cd = np.all(C == D, axis=-1)
    ab = np.all(A == B, axis=-1)
    bd = np.all(B == D, axis=-1)

    m0 = ca & (~cd) & (~ab)
    m1 = ab & (~ca) & (~bd)
    m2 = cd & (~bd) & (~ca)
    m3 = bd & (~ab) & (~cd)
    return m0, m1, m2, m3


def _apply_scale2x_masks_batch(
    vol_rgba: np.ndarray,
    masks: tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray],
) -> np.ndarray:
    arr = np.asarray(vol_rgba, dtype=np.uint8)
    N, H, W, ch = arr.shape
    pad = np.pad(arr, ((0, 0), (1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0)
    A = pad[:, :-2, 1:-1, :]
    B = pad[:, 1:-1, 2:, :]
    C = pad[:, 1:-1, :-2, :]
    D = pad[:, 2:, 1:-1, :]
    m0, m1, m2, m3 = masks
    out = np.empty((N, H * 2, W * 2, ch), dtype=np.uint8)
    out[:, 0::2, 0::2, :] = np.where(m0[..., None], A, arr)
    out[:, 0::2, 1::2, :] = np.where(m1[..., None], B, arr)
    out[:, 1::2, 0::2, :] = np.where(m2[..., None], C, arr)
    out[:, 1::2, 1::2, :] = np.where(m3[..., None], D, arr)
    return out


def scale2x_slice_rgba(img_rgba: np.ndarray) -> np.ndarray:
    """Pure-NumPy vectorized `Scale2x` (EPX) 2x pixel-art upscaler for a `(H, W, 4)` RGBA slice."""
    arr = np.asarray(img_rgba, dtype=np.uint8)
    if arr.ndim != 3 or arr.shape[2] != 4:
        raise ValueError(f"Expected (H, W, 4) RGBA slice, got shape {arr.shape}")
    batch = arr[None, ...]
    masks = _scale2x_masks_batch(batch)
    return _apply_scale2x_masks_batch(batch, masks)[0]


def scale2x_guided_volume(
    color_vol: np.ndarray,
    companion_vols: list[np.ndarray] | None = None,
    *,
    scale: float = 2.0,
) -> tuple[np.ndarray, list[np.ndarray]]:
    """Scale `(N, H, W, 4)` color + silhouette-locked companion volumes (`normal`, `emissive`, `team`)
    via pure-NumPy `Scale2x` (EPX) passes followed by exact nearest index sampling for fractional scales
    (e.g. `1.5`), guaranteeing zero blur and zero newly invented colors.
    """
    s = max(0.25, float(scale))
    cur_c = np.asarray(color_vol, dtype=np.uint8)
    if cur_c.ndim != 4 or cur_c.shape[3] != 4:
        raise ValueError(f"Expected (N, H, W, 4) color volume, got {cur_c.shape}")
    cur_extras = [np.asarray(v, dtype=np.uint8) for v in (companion_vols or [])]

    _, h0, w0, _ = cur_c.shape
    target_h = max(1, int(round(float(h0) * s)))
    target_w = max(1, int(round(float(w0) * s)))

    # Apply enough Scale2x 2x passes to meet or exceed target resolution (up to 4x)
    passes = 0
    if s > 1.001:
        passes = 1 if s <= 2.001 else 2
    for _ in range(passes):
        masks = _scale2x_masks_batch(cur_c)
        cur_c = _apply_scale2x_masks_batch(cur_c, masks)
        cur_extras = [_apply_scale2x_masks_batch(ev, masks) for ev in cur_extras]

    _, ch_cur, cw_cur, _ = cur_c.shape
    if ch_cur != target_h or cw_cur != target_w:
        iy = np.clip(np.floor((np.arange(target_h, dtype=np.float64) + 0.5) * (float(ch_cur) / float(target_h))).astype(np.int64), 0, ch_cur - 1)
        ix = np.clip(np.floor((np.arange(target_w, dtype=np.float64) + 0.5) * (float(cw_cur) / float(target_w))).astype(np.int64), 0, cw_cur - 1)
        cur_c = np.ascontiguousarray(cur_c[:, iy, :, :][:, :, ix, :])
        cur_extras = [np.ascontiguousarray(ev[:, iy, :, :][:, :, ix, :]) for ev in cur_extras]

    return cur_c, cur_extras


def scale2x_volume_rgba(vol_rgba: np.ndarray, scale: float = 2.0) -> np.ndarray:
    """Convenience wrapper applying pure-NumPy `Scale2x` to a single `(N, H, W, 4)` RGBA volume."""
    out_c, _ = scale2x_guided_volume(vol_rgba, None, scale=scale)
    return out_c


# Symmetric quarter-pixel 4-pass sub-pixel offset tables (exact 0.5 px inter-pass spacing, 0.000 anchor drift).
SUBPIXEL_4PASS_DDA_OFFSETS: tuple[tuple[float, float], ...] = (
    (0.25, 0.25),
    (-0.25, 0.25),
    (0.25, -0.25),
    (-0.25, -0.25),
)
SUBPIXEL_4PASS_SLICE_OFFSETS: tuple[tuple[float, float], ...] = (
    (-0.25, -0.25),
    (0.25, -0.25),
    (-0.25, 0.25),
    (0.25, 0.25),
)


def _decode_slice_normal_xy(norm_rgba: np.ndarray) -> np.ndarray:
    """Decode OpenGL-encoded `(H, W, 4)` uint8 slice normals to float32 XY in `[-1, 1]`."""
    n = np.asarray(norm_rgba[..., :2], dtype=np.float32) * np.float32(2.0 / 255.0) - np.float32(1.0)
    occ = norm_rgba[..., 3] >= 128
    return np.where(occ[..., None], n, np.float32(0.0))


def _close_2x_pinholes_locked(
    c2: np.ndarray,
    n2: np.ndarray,
    comps2: list[np.ndarray],
) -> None:
    """Close strictly `n4 == 4` interior pinholes on a 2x slice in-place, tuple-locked across all maps."""
    h2, w2 = c2.shape[:2]
    if h2 < 3 or w2 < 3:
        return
    occ = c2[..., 3] >= 128
    p = np.pad(occ, 1, mode="constant", constant_values=False)
    holes = (~occ) & p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:]
    if not holes.any():
        return
    hy, hx = np.nonzero(holes)
    n_up = c2[hy - 1, hx]
    n_dn = c2[hy + 1, hx]
    n_lf = c2[hy, hx - 1]
    n_rt = c2[hy, hx + 1]
    # Deterministic, 180°-symmetric cardinal source index (0=up, 1=dn, 2=lf, 3=rt)
    eq_dl = np.all(n_dn == n_lf, axis=-1)
    eq_dr = np.all(n_dn == n_rt, axis=-1)
    eq_lr = np.all(n_lf == n_rt, axis=-1)
    eq_ud = np.all(n_up == n_dn, axis=-1)
    eq_ul = np.all(n_up == n_lf, axis=-1)
    eq_ur = np.all(n_up == n_rt, axis=-1)
    up_match = eq_ud | eq_ul | eq_ur
    src_y = hy - 1
    src_x = hx.copy()
    use_dn = (eq_dl | eq_dr) & (~up_match)
    use_lf = eq_lr & (~use_dn) & (~up_match)
    src_y = np.where(use_dn, hy + 1, src_y)
    src_x = np.where(use_dn, hx, src_x)
    src_y = np.where(use_lf, hy, src_y)
    src_x = np.where(use_lf, hx - 1, src_x)
    c2[hy, hx] = c2[src_y, src_x]
    n2[hy, hx] = n2[src_y, src_x]
    for ev in comps2:
        ev[hy, hx] = ev[src_y, src_x]


def _subpixel_hd_2x_slice_route(
    c_prev: np.ndarray,
    c_cur: np.ndarray,
    c_next: np.ndarray,
    n_cur: np.ndarray,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Compute symmetric 3D-normal + `z±1`-guided EPX+ source-routing indices `(r0, r1, r2, r3)`.

    Source codes: `0 = P (center)`, `1 = A (up)`, `2 = B (right)`, `3 = C (left)`, `4 = D (down)`.
    Strictly preserves all occupied source pixels (0% wall erosion) and stays 180°-equivariant.
    """
    h, w = c_cur.shape[:2]
    p_c = np.pad(c_cur, ((1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0)
    P = c_cur
    A = p_c[:-2, 1:-1, :]
    B = p_c[1:-1, 2:, :]
    C = p_c[1:-1, :-2, :]
    D = p_c[2:, 1:-1, :]

    # Initialize from exact symmetric Scale2x (EPX) routing masks
    m0, m1, m2, m3 = _scale2x_masks_batch(c_cur[None, ...])
    r = [
        np.where(m0[0], np.uint8(1), np.uint8(0)),
        np.where(m1[0], np.uint8(2), np.uint8(0)),
        np.where(m2[0], np.uint8(3), np.uint8(0)),
        np.where(m3[0], np.uint8(4), np.uint8(0)),
    ]

    p_occ = P[..., 3] >= 128
    a_occ = A[..., 3] >= 128
    b_occ = B[..., 3] >= 128
    c_occ = C[..., 3] >= 128
    d_occ = D[..., 3] >= 128

    z_supp = (c_prev[..., 3] >= 128) | (c_next[..., 3] >= 128)

    n_xy = _decode_slice_normal_xy(n_cur)
    p_n = np.pad(n_xy, ((1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0.0)
    cand_c = (P, A, B, C, D)
    cand_occ = (p_occ, a_occ, b_occ, c_occ, d_occ)
    cand_n = (n_xy, p_n[:-2, 1:-1, :], p_n[1:-1, 2:, :], p_n[1:-1, :-2, :], p_n[2:, 1:-1, :])

    # (sub_idx, v_code, h_code, v_opp_code, h_opp_code) matching SUBPIXEL_4PASS_SLICE_OFFSETS
    quads = (
        (0, 1, 3, 4, 2),  # TL (-0.25, -0.25): V=A, H=C
        (1, 1, 2, 4, 3),  # TR (+0.25, -0.25): V=A, H=B
        (2, 4, 3, 1, 2),  # BL (-0.25, +0.25): V=D, H=C
        (3, 4, 2, 1, 3),  # BR (+0.25, +0.25): V=D, H=B
    )

    for s_idx, v_code, h_code, vo_code, ho_code in quads:
        ox, oy = SUBPIXEL_4PASS_SLICE_OFFSETS[s_idx]
        V = cand_c[v_code]
        H = cand_c[h_code]
        VO = cand_c[vo_code]
        HO = cand_c[ho_code]
        vh_occ = cand_occ[v_code] & cand_occ[h_code]
        vh_eq = np.all(V == H, axis=-1)
        not_flat = (~np.all(VO == V, axis=-1)) | (~np.all(HO == H, axis=-1))
        n_vh = (cand_n[v_code] + cand_n[h_code]) * np.float32(0.5)
        dot_vh = n_vh[..., 0] * np.float32(ox) + n_vh[..., 1] * np.float32(oy)

        # Refine empty-corner concave 2:1 / 4:1 slopes & multi-color slope junctions without eroding walls
        unassigned = r[s_idx] == 0
        fill_empty = unassigned & (~p_occ) & vh_occ & vh_eq & (z_supp | (dot_vh > np.float32(0.02)))
        refine_solid = (
            unassigned
            & p_occ
            & vh_occ
            & vh_eq
            & (~np.all(P == V, axis=-1))
            & not_flat
            & (dot_vh > np.float32(0.08))
            & z_supp
        )
        take = fill_empty | refine_solid
        if take.any():
            r[s_idx] = np.where(take, np.uint8(v_code), r[s_idx])

    # Strictly n4 == 4 interior pinhole closing on input 1x slice
    pinhole = (~p_occ) & a_occ & b_occ & c_occ & d_occ
    if pinhole.any():
        for s_idx, v_code, h_code, vo_code, ho_code in quads:
            ox, oy = SUBPIXEL_4PASS_SLICE_OFFSETS[s_idx]
            V = cand_c[v_code]
            H = cand_c[h_code]
            VO = cand_c[vo_code]
            HO = cand_c[ho_code]
            dot_v = cand_n[v_code][..., 0] * np.float32(ox) + cand_n[v_code][..., 1] * np.float32(oy)
            dot_h = cand_n[h_code][..., 0] * np.float32(ox) + cand_n[h_code][..., 1] * np.float32(oy)
            pick_h = (~np.all(V == H, axis=-1)) & (
                (np.all(H == HO, axis=-1) & (~np.all(V == VO, axis=-1)))
                | ((~np.all(V == VO, axis=-1)) & (dot_h > dot_v))
            )
            p_src = np.where(pick_h, np.uint8(h_code), np.uint8(v_code))
            r[s_idx] = np.where(pinhole, p_src, r[s_idx])

    # Enforce strict zero-erosion invariant: occupied P must never route to an empty neighbor
    for s_idx in range(4):
        rs = r[s_idx]
        for code in (1, 2, 3, 4):
            bad = p_occ & (rs == code) & (~cand_occ[code])
            if bad.any():
                rs = np.where(bad, np.uint8(0), rs)
        r[s_idx] = rs

    return r[0], r[1], r[2], r[3]


def _apply_route_2x_slice(
    sl_rgba: np.ndarray,
    route: tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray],
) -> np.ndarray:
    """Apply `(r0, r1, r2, r3)` routing indices (`0..4`) to a single `(H, W, 4)` uint8 slice."""
    h, w, ch = sl_rgba.shape
    pad = np.pad(sl_rgba, ((1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0)
    stack = np.stack(
        (sl_rgba, pad[:-2, 1:-1, :], pad[1:-1, 2:, :], pad[1:-1, :-2, :], pad[2:, 1:-1, :]),
        axis=0,
    )
    yi = np.arange(h, dtype=np.intp)[:, None]
    xi = np.arange(w, dtype=np.intp)[None, :]
    out = np.empty((h * 2, w * 2, ch), dtype=np.uint8)
    out[0::2, 0::2, :] = stack[route[0], yi, xi]
    out[0::2, 1::2, :] = stack[route[1], yi, xi]
    out[1::2, 0::2, :] = stack[route[2], yi, xi]
    out[1::2, 1::2, :] = stack[route[3], yi, xi]
    return out


def subpixel_hd_2x_volume(
    color_vol: np.ndarray,
    normal_vol: np.ndarray,
    companion_vols: list[np.ndarray] | None = None,
    *,
    slices_per_frame: int | None = None,
    cache: dict[bytes, tuple[np.ndarray, np.ndarray, list[np.ndarray]]] | None = None,
) -> tuple[np.ndarray, np.ndarray, list[np.ndarray], dict[str, Any]]:
    """Upscale `(N, H, W, 4)` color + normal + companion volumes 2x via symmetric 3D-normal + `z±1`-guided EPX+.

    - Exact shared source-voxel routing across color, normal, and companion volumes (100% palette- & tuple-locked).
    - Clamps `(z-1, z+1)` stencil strictly inside each `[f * spf, (f + 1) * spf)` animation frame block.
    - Content-hash memoization (`blake2b`) over per-slice `(z-1, z, z+1)` color/normal bytes + companion bytes.
    """
    c_arr = np.asarray(color_vol, dtype=np.uint8)
    n_arr = np.asarray(normal_vol, dtype=np.uint8)
    if c_arr.ndim != 4 or c_arr.shape[3] != 4:
        raise ValueError(f"Expected (N, H, W, 4) color_vol, got {c_arr.shape}")
    if n_arr.shape != c_arr.shape:
        raise ValueError(f"normal_vol shape {n_arr.shape} must match color_vol shape {c_arr.shape}")

    comps = [np.asarray(v, dtype=np.uint8) for v in (companion_vols or [])]
    for ci, cv in enumerate(comps):
        if cv.shape != c_arr.shape:
            raise ValueError(f"companion_vols[{ci}] shape {cv.shape} must match color_vol shape {c_arr.shape}")

    num_z, h, w, _ = c_arr.shape
    spf = int(slices_per_frame) if (slices_per_frame is not None and int(slices_per_frame) > 0) else max(1, num_z)

    out_c = np.empty((num_z, h * 2, w * 2, 4), dtype=np.uint8)
    out_n = np.empty((num_z, h * 2, w * 2, 4), dtype=np.uint8)
    out_comps = [np.empty((num_z, h * 2, w * 2, 4), dtype=np.uint8) for _ in comps]
    zeros_sl = np.zeros((h, w, 4), dtype=np.uint8)

    memo: dict[bytes, tuple[np.ndarray, np.ndarray, list[np.ndarray]]] = cache if cache is not None else {}
    hits = 0
    misses = 0

    for z in range(num_z):
        f_start = (z // spf) * spf
        f_end = min(num_z, f_start + spf)
        c_prev = c_arr[z - 1] if z > f_start else zeros_sl
        c_cur = c_arr[z]
        c_next = c_arr[z + 1] if (z + 1) < f_end else zeros_sl
        n_prev = n_arr[z - 1] if z > f_start else zeros_sl
        n_cur = n_arr[z]
        n_next = n_arr[z + 1] if (z + 1) < f_end else zeros_sl
        cc_cur = [cv[z] for cv in comps]

        hasher = hashlib.blake2b(digest_size=16)
        hasher.update(c_prev.tobytes())
        hasher.update(c_cur.tobytes())
        hasher.update(c_next.tobytes())
        hasher.update(n_prev.tobytes())
        hasher.update(n_cur.tobytes())
        hasher.update(n_next.tobytes())
        for cc in cc_cur:
            hasher.update(cc.tobytes())
        key = hasher.digest()

        cached = memo.get(key)
        if cached is not None:
            hits += 1
            c2, n2, cs2 = cached
        else:
            misses += 1
            route = _subpixel_hd_2x_slice_route(c_prev, c_cur, c_next, n_cur)
            c2 = _apply_route_2x_slice(c_cur, route)
            n2 = _apply_route_2x_slice(n_cur, route)
            cs2 = [_apply_route_2x_slice(cc, route) for cc in cc_cur]
            _close_2x_pinholes_locked(c2, n2, cs2)
            memo[key] = (c2, n2, cs2)

        out_c[z] = c2
        out_n[z] = n2
        for ci, c_sl in enumerate(cs2):
            out_comps[ci][z] = c_sl

    stats: dict[str, Any] = {
        "cache_hits": int(hits),
        "cache_misses": int(misses),
        "palette_locked": True,
        "bake_mode": "subpixel_4pass_2x",
    }
    return out_c, out_n, out_comps, stats


def measure_hd_edge_quality(
    img_2x_rgba: np.ndarray,
    ref_palette_rgb: Any = None,
    *,
    ignore_rgb: tuple[tuple[int, int, int], ...] = ((11, 14, 20),),
) -> dict[str, Any]:
    """Measure edge continuity, subpixel shimmer, strictly `n4 == 4` pinholes, and off-palette pixels.

    Evaluates palette compliance strictly on opaque foreground body pixels (`alpha == 255`, excluding `ignore_rgb`).
    """
    arr = np.asarray(img_2x_rgba, dtype=np.uint8)
    if arr.ndim != 3 or arr.shape[2] != 4:
        raise ValueError(f"Expected (H, W, 4) RGBA image, got {arr.shape}")

    opaque = arr[..., 3] == 255
    ignored = np.zeros(arr.shape[:2], dtype=bool)
    for ir, ig, ib in (ignore_rgb or ()):
        ignored |= (arr[..., 0] == ir) & (arr[..., 1] == ig) & (arr[..., 2] == ib)
    body = opaque & (~ignored)

    # Strictly n4 == 4 interior pinholes inside opaque pixels
    p_op = np.pad(opaque, 1, mode="constant", constant_values=False)
    n4_op = (
        p_op[:-2, 1:-1].astype(np.uint8)
        + p_op[2:, 1:-1].astype(np.uint8)
        + p_op[1:-1, :-2].astype(np.uint8)
        + p_op[1:-1, 2:].astype(np.uint8)
    )
    pinhole_count = int(((~opaque) & (n4_op == 4)).sum())

    # Edge continuity & shimmer on opaque silhouette boundary
    perim = opaque & (n4_op < 4)
    n_perim = int(perim.sum())
    if n_perim > 0:
        p_per = np.pad(perim, 1, mode="constant", constant_values=False)
        n8_per = (
            p_per[:-2, :-2].astype(np.uint8)
            + p_per[:-2, 1:-1].astype(np.uint8)
            + p_per[:-2, 2:].astype(np.uint8)
            + p_per[1:-1, :-2].astype(np.uint8)
            + p_per[1:-1, 2:].astype(np.uint8)
            + p_per[2:, :-2].astype(np.uint8)
            + p_per[2:, 1:-1].astype(np.uint8)
            + p_per[2:, 2:].astype(np.uint8)
        )
        edge_continuity = float((perim & (n8_per >= 2)).sum()) / float(n_perim)
        subpixel_shimmer = float((perim & (n4_op <= 1)).sum()) / float(n_perim)
    else:
        edge_continuity = 1.0
        subpixel_shimmer = 0.0

    off_palette_pixels = 0
    if ref_palette_rgb is not None and body.any():
        pal_keys: set[int] = set()
        for entry in ref_palette_rgb:
            if isinstance(entry, str):
                h_str = entry.strip().lstrip("#")
                if len(h_str) == 3:
                    h_str = "".join(ch * 2 for ch in h_str)
                if len(h_str) == 6:
                    pal_keys.add(int(h_str, 16))
            else:
                r, g, b = int(entry[0]), int(entry[1]), int(entry[2])
                pal_keys.add((r << 16) | (g << 8) | b)
        rgb_body = arr[body, :3].astype(np.uint32)
        packed = (rgb_body[:, 0] << 16) | (rgb_body[:, 1] << 8) | rgb_body[:, 2]
        pal_arr = np.fromiter(pal_keys, dtype=np.uint32, count=len(pal_keys))
        if pal_arr.size > 0:
            off_palette_pixels = int((~np.isin(packed, pal_arr)).sum())
        else:
            off_palette_pixels = int(packed.size)

    return {
        "edge_continuity": round(edge_continuity, 6),
        "subpixel_shimmer": round(subpixel_shimmer, 6),
        "pinhole_count": pinhole_count,
        "off_palette_pixels": off_palette_pixels,
        "foreground_pixels": int(body.sum()),
    }


def _part_frame_layout(part: BakedPart) -> tuple[int, int]:
    """Return `(frame_count, slices_per_frame)` safely for single- and multi-frame BakedParts."""
    total_n = int(part.color.shape[0])
    fc = max(1, int(getattr(part, "frame_count", 1) or 1))
    spf_raw = int(getattr(part, "slices_per_frame", 0) or 0)
    spf = spf_raw if spf_raw > 0 else (total_n // fc)
    return fc, spf


def _safe_id(name: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_\-]+", "_", str(name).strip()).strip("_")
    return cleaned or "part"


def _resolve_include_maps(preset: dict[str, Any], include_maps: dict[str, Any] | None = None) -> dict[str, bool]:
    defaults = {
        "color": True,
        "normal": True,
        "emissive": bool(preset.get("emissive_enabled", True)),
        "team_mask": bool(preset.get("team_enabled", True)),
    }
    if isinstance(include_maps, dict):
        for key in ("color", "normal", "emissive", "team_mask"):
            if key in include_maps:
                defaults[key] = bool(include_maps[key])
        # Support alias "team" from UI/API callers
        if "team" in include_maps and "team_mask" not in include_maps:
            defaults["team_mask"] = bool(include_maps["team"])
    return defaults


def resolve_atlas_grid(
    slice_count: int,
    cell_w: int,
    cell_h: int,
    layout: str = "auto_grid",
    max_tex_size: int = 4096,
    cell_padding: int = 1,
) -> dict[str, Any]:
    """Compute exact atlas grid columns, rows, pixel dimensions, and gutter stride."""
    n = max(1, int(slice_count))
    cw = max(1, int(cell_w))
    ch = max(1, int(cell_h))
    pad = max(0, int(cell_padding))
    max_tex = max(64, int(max_tex_size))

    req_layout = str(layout or "auto_grid").lower()
    if req_layout == "auto_grid":
        horiz_w = n * cw + max(0, n - 1) * pad
        if horiz_w > max_tex or cw >= 128 or n > 16:
            eff_layout = "grid"
        else:
            eff_layout = "horizontal"
    elif req_layout in ("grid", "horizontal", "vertical"):
        eff_layout = req_layout
    else:
        eff_layout = "grid"

    if eff_layout == "horizontal":
        cols, rows = n, 1
    elif eff_layout == "vertical":
        cols, rows = 1, n
    else:
        aspect = float(ch) / float(cw)
        cols = max(1, min(n, int(math.ceil(math.sqrt(float(n) * aspect)))))
        # Clamp columns so grid width fits within max_tex_size whenever possible
        max_cols_fit = max(1, (max_tex + pad) // (cw + pad))
        if cols > max_cols_fit:
            cols = max_cols_fit
        rows = int(math.ceil(float(n) / float(cols)))

    stride_x = cw + pad
    stride_y = ch + pad
    width = cols * cw + max(0, cols - 1) * pad
    height = rows * ch + max(0, rows - 1) * pad

    return {
        "layout": eff_layout,
        "cols": cols,
        "rows": rows,
        "width": width,
        "height": height,
        "cell_padding": pad,
        "stride_x": stride_x,
        "stride_y": stride_y,
        "slice_w": cw,
        "slice_h": ch,
        "slice_count": n,
        "exceeds_max_tex": (width > max_tex) or (height > max_tex),
    }


def _dilate_rgba_1px(sl: np.ndarray) -> np.ndarray:
    """Fill 1px border around opaque pixels with neighbor RGB before resizing to prevent dark fringes."""
    alpha = sl[..., 3]
    opaque = alpha >= 128
    if opaque.all() or not opaque.any():
        return sl
    rgb = sl[..., :3].astype(np.float32)
    p_rgb = np.pad(rgb, ((1, 1), (1, 1), (0, 0)), mode="edge")
    p_m = np.pad(opaque.astype(np.float32), ((1, 1), (1, 1)), mode="constant", constant_values=0.0)
    h, w = opaque.shape
    acc = np.zeros_like(rgb)
    cnt = np.zeros((h, w), dtype=np.float32)
    for dy in (-1, 0, 1):
        ys = slice(1 + dy, 1 + dy + h)
        for dx in (-1, 0, 1):
            if dy == 0 and dx == 0:
                continue
            xs = slice(1 + dx, 1 + dx + w)
            m = p_m[ys, xs]
            acc += p_rgb[ys, xs] * m[..., None]
            cnt += m
    out = sl.copy()
    fill = (~opaque) & (cnt > 0.0)
    if fill.any():
        out[fill, :3] = np.clip(np.round(acc[fill] / cnt[fill, None]), 0.0, 255.0).astype(np.uint8)
    return out


def _resize_slice_rgba(sl: np.ndarray, sw: int, sh: int, hard_alpha: bool = True) -> np.ndarray:
    if sl.shape[1] == sw and sl.shape[0] == sh:
        return sl
    src = _dilate_rgba_1px(sl) if hard_alpha else sl
    resample = Image.Resampling.BILINEAR
    rgb_img = Image.fromarray(src[..., :3], mode="RGB").resize((sw, sh), resample)
    a_img = Image.fromarray(sl[..., 3], mode="L").resize((sw, sh), resample)

    rgb_arr = np.asarray(rgb_img, dtype=np.uint8)
    a_arr = np.asarray(a_img, dtype=np.uint8)

    out = np.zeros((sh, sw, 4), dtype=np.uint8)
    if hard_alpha:
        mask = a_arr >= 128
        out[mask, :3] = rgb_arr[mask]
        out[mask, 3] = 255
    else:
        out[..., :3] = rgb_arr
        out[..., 3] = a_arr
    return out


def pack_slice_atlas(
    slices_rgba: np.ndarray,
    layout: str = "auto_grid",
    max_tex_size: int = 4096,
    cell_padding: int = 1,
    export_scale: float = 1.0,
    hard_alpha: bool = True,
) -> tuple[Image.Image, dict[str, Any]]:
    """Pack a stack of RGBA slices `(N, H, W, 4)` into a padded GPU-safe sprite-sheet atlas.

    Cell `(col, row)` sits at `x = col * (slice_w + cell_padding)`,
    `y = row * (slice_h + cell_padding)` with transparent `cell_padding` gutters between cells.
    """
    arr = np.asarray(slices_rgba, dtype=np.uint8)
    if arr.ndim != 4 or arr.shape[3] != 4:
        raise ValueError(f"Expected slices_rgba shape (N, H, W, 4), got {arr.shape}")

    n, orig_h, orig_w, _ = arr.shape
    scale = max(0.05, float(export_scale))
    sw = max(1, int(round(orig_w * scale)))
    sh = max(1, int(round(orig_h * scale)))

    info = resolve_atlas_grid(
        slice_count=n,
        cell_w=sw,
        cell_h=sh,
        layout=layout,
        max_tex_size=max_tex_size,
        cell_padding=cell_padding,
    )
    info["export_scale"] = scale

    cols = info["cols"]
    stride_x = info["stride_x"]
    stride_y = info["stride_y"]
    atlas = np.zeros((info["height"], info["width"], 4), dtype=np.uint8)

    need_resize = (sw != orig_w) or (sh != orig_h)
    tight_rects: list[list[int]] = []
    for i in range(n):
        row = i // cols
        col = i % cols
        sl = _resize_slice_rgba(arr[i], sw, sh, hard_alpha=hard_alpha) if need_resize else arr[i]
        y0 = row * stride_y
        x0 = col * stride_x
        atlas[y0 : y0 + sh, x0 : x0 + sw] = sl
        nz_y, nz_x = np.nonzero(sl[..., 3] > 0)
        if nz_x.size > 0:
            ox = int(nz_x.min())
            oy = int(nz_y.min())
            tw = int(nz_x.max()) - ox + 1
            th = int(nz_y.max()) - oy + 1
            tight_rects.append([ox, oy, tw, th])
        else:
            tight_rects.append([0, 0, 0, 0])

    info["tight_rects"] = tight_rects
    img = Image.fromarray(atlas, mode="RGBA")
    return img, info


def compute_atlas_metrics(
    parts: list[BakedPart],
    preset: dict[str, Any],
    include_maps: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Calculate atlas dimensions, grid layout, VRAM usage (MB), and GPU texture size warnings."""
    layout = str(preset.get("atlas_layout", "auto_grid"))
    max_tex_size = int(preset.get("max_tex_size", 4096))
    cell_padding = int(preset.get("cell_padding", 1))
    export_scale = max(0.05, float(preset.get("export_scale", 1.0)))

    maps_cfg = _resolve_include_maps(preset, include_maps)
    active_maps = sum(1 for enabled in maps_cfg.values() if enabled)

    per_part: list[dict[str, Any]] = []
    total_vram_bytes = 0
    total_slices = 0
    max_w = 0
    max_h = 0
    warnings: list[str] = []

    for part in parts:
        n, orig_h, orig_w, _ = part.color.shape
        fc, spf = _part_frame_layout(part)
        sw = max(1, int(round(orig_w * export_scale)))
        sh = max(1, int(round(orig_h * export_scale)))
        grid = resolve_atlas_grid(
            slice_count=n,
            cell_w=sw,
            cell_h=sh,
            layout=layout,
            max_tex_size=max_tex_size,
            cell_padding=cell_padding,
        )
        part_vram_bytes = grid["width"] * grid["height"] * 4 * active_maps
        total_vram_bytes += part_vram_bytes
        total_slices += n
        max_w = max(max_w, grid["width"])
        max_h = max(max_h, grid["height"])

        if grid["exceeds_max_tex"]:
            warnings.append(
                f"Part '{part.id}' atlas {grid['width']}x{grid['height']} exceeds max_tex_size {max_tex_size}"
            )

        per_part.append(
            {
                "id": part.id,
                "name": part.name,
                "layout": grid["layout"],
                "cols": grid["cols"],
                "rows": grid["rows"],
                "width": grid["width"],
                "height": grid["height"],
                "slice_w": sw,
                "slice_h": sh,
                "slice_count": n,
                "frame_count": fc,
                "slices_per_frame": spf,
                "cell_padding": cell_padding,
                "vram_estimate_mb": round(part_vram_bytes / (1024.0 * 1024.0), 3),
            }
        )

    primary = per_part[0] if per_part else {
        "layout": "grid",
        "cols": 0,
        "rows": 0,
        "width": 0,
        "height": 0,
    }
    vram_mb = round(total_vram_bytes / (1024.0 * 1024.0), 3)
    gpu_warning = "; ".join(warnings) if warnings else None

    return {
        "layout": primary["layout"],
        "cols": primary["cols"],
        "rows": primary["rows"],
        "width": primary["width"],
        "height": primary["height"],
        "max_width": max_w,
        "max_height": max_h,
        "cell_padding": cell_padding,
        "export_scale": export_scale,
        "max_tex_size": max_tex_size,
        "active_maps": active_maps,
        "maps_enabled": maps_cfg,
        "part_count": len(parts),
        "total_slices": total_slices,
        "vram_estimate_mb": vram_mb,
        "gpu_warning": gpu_warning,
        "per_part": per_part,
    }


def compute_sorting_metadata(
    vb: ViewBundle,
    preset: dict[str, Any] | None = None,
    export_scale: float = 1.0,
) -> dict[str, Any]:
    """Compute RTS depth-sorting, footprint, base anchor, and runtime rendering hints."""
    scale = max(0.05, float(export_scale))
    fw = max(1, int(round(vb.W * scale)))
    fd = max(1, int(round(vb.D * scale)))
    cfg = preset if isinstance(preset, dict) else {}
    pivot_origin = str(cfg.get("pivot_origin", "center")).strip().lower()

    if pivot_origin == "bottom-center":
        base_anchor_xy = [round(fw / 2.0, 3), round(float(fd), 3)]
    elif pivot_origin == "top-left":
        base_anchor_xy = [0.0, 0.0]
    else:
        base_anchor_xy = [round(fw / 2.0, 3), round(fd / 2.0, 3)]

    aspect_ratio = round(max(fw, fd) / float(max(1, min(fw, fd))), 3)
    is_rectangular = bool(aspect_ratio >= 1.25)
    recommended_sort = "iso_footprint" if is_rectangular else "pos_y"

    return {
        "base_anchor_xy": base_anchor_xy,
        "footprint_xy": [fw, fd],
        "aspect_ratio": aspect_ratio,
        "is_rectangular": is_rectangular,
        "recommended_sort": recommended_sort,
        "restack_default_duration_ms": 650,
        "outline_mode_recommended": "post_stack_lowres_4n",
        "outline_baked_in_slices": False,
    }


def export_asset_bundle(
    baked_parts: list[BakedPart],
    vb: ViewBundle,
    preset: dict[str, Any],
    out_dir: str | os.PathLike[str],
    asset_id: str,
    include_maps: dict[str, Any] | None = None,
    include_runtime: bool = True,
    sockets: list[dict[str, Any]] | None = None,
    recoil_by_part: dict[str, dict[str, Any]] | None = None,
    include_godot_adapter: bool = True,
    export_format: str = "dual",
    precompute_df: bool | str = "auto",
    has_true_underside: bool = False,
    dedup_slices: bool = False,
) -> dict[str, Any]:
    """Write per-part (or root for single-part) pure un-outlined PNG slice atlases, `.vsvox`, metadata.json v3.0, and optional runtime/Godot adapters."""
    out_path = Path(out_dir)
    out_path.mkdir(parents=True, exist_ok=True)
    cfg = preset if isinstance(preset, dict) else {}

    fmt = str(export_format or "dual").strip().lower()
    if fmt not in ("dual", "stack", "vsvox"):
        fmt = "dual"
    write_stack = fmt in ("dual", "stack")
    write_vsvox = fmt in ("dual", "vsvox")

    layout = str(cfg.get("atlas_layout", "auto_grid"))
    max_tex_size = int(cfg.get("max_tex_size", 4096))
    cell_padding = int(cfg.get("cell_padding", 1))
    export_scale = max(0.05, float(cfg.get("export_scale", 1.0)))
    normal_convention = str(cfg.get("normal_convention", "opengl"))
    pivot_origin = str(cfg.get("pivot_origin", "center"))

    maps_cfg = _resolve_include_maps(cfg, include_maps)
    metrics = compute_atlas_metrics(baked_parts, cfg, include_maps=maps_cfg)
    single_part = len(baked_parts) == 1
    scale_used = float(getattr(vb, "scale_used", 1.0) or 1.0)
    recoil_map = recoil_by_part if isinstance(recoil_by_part, dict) else {}

    parts_meta: list[dict[str, Any]] = []
    for part in baked_parts:
        if single_part:
            part_dir = out_path
            rel_prefix = ""
        else:
            subdir = _safe_id(part.id)
            part_dir = out_path / subdir
            part_dir.mkdir(parents=True, exist_ok=True)
            rel_prefix = f"{subdir}/"

        files: dict[str, str | None] = {
            "color": None,
            "normal": None,
            "emissive": None,
            "team_mask": None,
        }

        atlas_info: dict[str, Any] | None = None
        color_tight_rects: list[list[int]] | None = None
        logical_slice_count = int(part.color.shape[0])
        unique_idx_arr: np.ndarray | None = None
        z_remap_lut: list[int] | None = None
        unique_slice_count = logical_slice_count

        if dedup_slices and write_stack and logical_slice_count > 0:
            enabled_arrays: list[np.ndarray] = []
            if maps_cfg["color"]:
                enabled_arrays.append(np.ascontiguousarray(part.color, dtype=np.uint8))
            if maps_cfg["normal"]:
                enabled_arrays.append(np.ascontiguousarray(part.normal, dtype=np.uint8))
            if maps_cfg["emissive"]:
                enabled_arrays.append(np.ascontiguousarray(part.emissive, dtype=np.uint8))
            if maps_cfg["team_mask"]:
                enabled_arrays.append(np.ascontiguousarray(part.team_mask, dtype=np.uint8))
            if enabled_arrays:
                seen_keys: dict[bytes, int] = {}
                unique_indices: list[int] = []
                z_remap_lut = []
                for i in range(logical_slice_count):
                    key = b"".join(arr[i].tobytes() for arr in enabled_arrays)
                    phys = seen_keys.get(key)
                    if phys is None:
                        phys = len(unique_indices)
                        seen_keys[key] = phys
                        unique_indices.append(i)
                    z_remap_lut.append(phys)
                unique_idx_arr = np.asarray(unique_indices, dtype=np.int32)
                unique_slice_count = len(unique_indices)

        if write_stack and maps_cfg["color"]:
            src_color = part.color[unique_idx_arr] if unique_idx_arr is not None else part.color
            img, info = pack_slice_atlas(
                src_color,
                layout=layout,
                max_tex_size=max_tex_size,
                cell_padding=cell_padding,
                export_scale=export_scale,
                hard_alpha=True,
            )
            img.save(part_dir / "slices.png", format="PNG", optimize=True)
            files["color"] = f"{rel_prefix}slices.png"
            atlas_info = info
            color_tight_rects = info.get("tight_rects")

        if write_stack and maps_cfg["normal"]:
            src_normal = part.normal[unique_idx_arr] if unique_idx_arr is not None else part.normal
            img, info = pack_slice_atlas(
                src_normal,
                layout=layout,
                max_tex_size=max_tex_size,
                cell_padding=cell_padding,
                export_scale=export_scale,
                hard_alpha=True,
            )
            img.save(part_dir / "normal.png", format="PNG", optimize=True)
            files["normal"] = f"{rel_prefix}normal.png"
            if atlas_info is None:
                atlas_info = info

        if write_stack and maps_cfg["emissive"]:
            src_emissive = part.emissive[unique_idx_arr] if unique_idx_arr is not None else part.emissive
            img, info = pack_slice_atlas(
                src_emissive,
                layout=layout,
                max_tex_size=max_tex_size,
                cell_padding=cell_padding,
                export_scale=export_scale,
                hard_alpha=False,
            )
            img.save(part_dir / "emissive.png", format="PNG", optimize=True)
            files["emissive"] = f"{rel_prefix}emissive.png"
            if atlas_info is None:
                atlas_info = info

        if write_stack and maps_cfg["team_mask"]:
            src_team = part.team_mask[unique_idx_arr] if unique_idx_arr is not None else part.team_mask
            img, info = pack_slice_atlas(
                src_team,
                layout=layout,
                max_tex_size=max_tex_size,
                cell_padding=cell_padding,
                export_scale=export_scale,
                hard_alpha=False,
            )
            img.save(part_dir / "team_mask.png", format="PNG", optimize=True)
            files["team_mask"] = f"{rel_prefix}team_mask.png"
            if atlas_info is None:
                atlas_info = info

        if atlas_info is None:
            n, orig_h, orig_w, _ = part.color.shape
            atlas_info = resolve_atlas_grid(
                slice_count=n,
                cell_w=max(1, int(round(orig_w * export_scale))),
                cell_h=max(1, int(round(orig_h * export_scale))),
                layout=layout,
                max_tex_size=max_tex_size,
                cell_padding=cell_padding,
            )

        scaled_pivot = [
            round(float(part.pivot_xy[0]) * export_scale, 4),
            round(float(part.pivot_xy[1]) * export_scale, 4),
        ]
        scaled_attach = [
            round(float(part.attach_offset_xy[0]) * export_scale, 4),
            round(float(part.attach_offset_xy[1]) * export_scale, 4),
        ]
        raw_anchor = getattr(part, "local_anchor_xy", (0.0, 0.0)) or (0.0, 0.0)
        scaled_anchor = [
            round(float(raw_anchor[0]) * export_scale, 4),
            round(float(raw_anchor[1]) * export_scale, 4),
        ]
        fc, spf = _part_frame_layout(part)
        part_motion = motion_spec_to_dict(
            motion_spec_from_dict(
                getattr(part, "motion", None),
                legacy_motion_type=part.motion_type,
            )
        )
        raw_parent = getattr(part, "parent_id", None)
        part_parent_id = None if raw_parent is None else str(raw_parent)
        source_kind = str(getattr(part, "source_kind", "cut_part") or "cut_part")
        base_yaw_deg = float(getattr(part, "base_yaw_deg", 0.0) or 0.0)

        raw_grid = getattr(part, "grid_size", None)
        if isinstance(raw_grid, (tuple, list)) and len(raw_grid) >= 2 and int(raw_grid[0]) > 0 and int(raw_grid[1]) > 0:
            gw, gd = int(raw_grid[0]), int(raw_grid[1])
        else:
            gw, gd = int(vb.W), int(vb.D)
        raw_z_base = getattr(part, "z_base_local", 0.0)
        z_base_val = 0.0 if raw_z_base is None else float(raw_z_base)

        rec_dict = recoil_spec_to_dict(recoil_spec_from_dict(recoil_map.get(part.id)))
        rec_dict["distance_px"] = round(float(rec_dict["distance_px"]) * scale_used * export_scale, 4)

        atlas_meta: dict[str, Any] = {
            "layout": atlas_info["layout"],
            "cols": int(atlas_info["cols"]),
            "rows": int(atlas_info["rows"]),
            "width": int(atlas_info["width"]),
            "height": int(atlas_info["height"]),
            "cell_padding": int(atlas_info["cell_padding"]),
            "stride_x": int(atlas_info["stride_x"]),
            "stride_y": int(atlas_info["stride_y"]),
        }
        if color_tight_rects is not None:
            atlas_meta["tight_rects"] = color_tight_rects
        if z_remap_lut is not None:
            atlas_meta["z_remap_lut"] = z_remap_lut
            atlas_meta["unique_slice_count"] = int(unique_slice_count)

        parts_meta.append(
            {
                "id": part.id,
                "name": part.name,
                "motion_type": part.motion_type,
                "parent_id": part_parent_id,
                "local_anchor_xy": scaled_anchor,
                "base_yaw_deg": base_yaw_deg,
                "motion": part_motion,
                "frame_count": fc,
                "slices_per_frame": spf,
                "source_kind": source_kind,
                "slice_size": [atlas_info["slice_w"], atlas_info["slice_h"]],
                "slice_count": int(part.color.shape[0]),
                "z_start": int(part.z_start),
                "z_end": int(part.z_end),
                "z_offset": int(part.z_offset),
                "tight_box_xy": [int(v) for v in part.tight_box_xy],
                "grid_size": [int(gw), int(gd)],
                "baked_layer_scale": round(float(getattr(part, "baked_layer_scale", 1.0) or 1.0), 4),
                "pivot_z_local": (
                    round(float(part.pivot_z_local), 4)
                    if getattr(part, "pivot_z_local", None) is not None
                    else round(float(spf) * 0.5, 4)
                ),
                "z_base_local": round(z_base_val, 4),
                "pivot_xy": scaled_pivot,
                "attach_offset_xy": scaled_attach,
                "recoil": rec_dict,
                "atlas": atlas_meta,
                "files": files,
            }
        )

    runtime_file: str | None = None
    if include_runtime:
        rt_dir = STUDIO_ROOT / "runtime"
        runtime_src = rt_dir / "sprite_stack_runtime.js"
        if runtime_src.is_file():
            runtime_dst = out_path / "sprite_stack_runtime.js"
            if runtime_src.resolve() != runtime_dst.resolve():
                shutil.copy2(runtime_src, runtime_dst)
            runtime_file = "sprite_stack_runtime.js"
        if write_vsvox:
            for extra_rt in ("vsvox_loader.js", "voxel_atlas_lru.js", "voxel_gl_runtime.js"):
                src_rt = rt_dir / extra_rt
                if src_rt.is_file():
                    dst_rt = out_path / extra_rt
                    if src_rt.resolve() != dst_rt.resolve():
                        shutil.copy2(src_rt, dst_rt)
            shaders_src = rt_dir / "shaders"
            if shaders_src.is_dir():
                shaders_dst = out_path / "shaders"
                shaders_dst.mkdir(parents=True, exist_ok=True)
                for sh_f in shaders_src.glob("*.glsl"):
                    dst_f = shaders_dst / sh_f.name
                    if sh_f.resolve() != dst_f.resolve():
                        shutil.copy2(sh_f, dst_f)

    godot_adapter_file: str | None = None
    if include_godot_adapter:
        godot_src_dir = STUDIO_ROOT / "adapters" / "godot"
        godot_files = (
            "SpriteStack2D.gd",
            "SpriteStackMotion2D.gd",
            "SpriteStackVfx2D.gd",
            "SpriteStackBatch2D.gd",
            "SpriteStackAngleCache2D.gd",
            "VoxelTerrainCanvas2D.gd",
            "sprite_stack.gdshader",
            "sprite_stack_fast.gdshader",
            "voxel_terrain_canvas2d.gdshader",
            "pixel_presenter_2d.gdshader",
            "README_GODOT4.md",
        )
        if godot_src_dir.is_dir() and (godot_src_dir / "SpriteStack2D.gd").is_file():
            godot_dst_dir = out_path / "godot"
            godot_dst_dir.mkdir(parents=True, exist_ok=True)
            for fname in godot_files:
                src_f = godot_src_dir / fname
                if src_f.is_file():
                    dst_f = godot_dst_dir / fname
                    if src_f.resolve() != dst_f.resolve():
                        shutil.copy2(src_f, dst_f)
            godot_adapter_file = "godot/SpriteStack2D.gd"
            path_b_src = godot_src_dir / "voxel_path_b"
            if write_vsvox and path_b_src.is_dir():
                path_b_dst = godot_dst_dir / "voxel_path_b"
                path_b_dst.mkdir(parents=True, exist_ok=True)
                for pf in path_b_src.rglob("*"):
                    if pf.is_file() and pf.suffix in (".gd", ".gdshader", ".glsl", ".md"):
                        rel_p = pf.relative_to(path_b_src)
                        dst_f = path_b_dst / rel_p
                        dst_f.parent.mkdir(parents=True, exist_ok=True)
                        if pf.resolve() != dst_f.resolve():
                            shutil.copy2(pf, dst_f)

    sorting_meta = compute_sorting_metadata(vb, cfg, export_scale)

    total_slices = max(
        [int(cfg.get("slice_count", 0))]
        + [
            int(p.z_offset)
            + (
                int(p.slices_per_frame)
                if int(getattr(p, "slices_per_frame", 0)) > 0
                else int(p.color.shape[0]) // max(1, int(getattr(p, "frame_count", 1)))
            )
            for p in baked_parts
        ]
    )
    base_slice_count = int(cfg.get("slice_count", 36))
    z_scale = float(cfg.get("z_scale", 1.0))
    canonical_dz = round(
        float(vb.H * z_scale) / float(max(1, base_slice_count)),
        6,
    )

    parts_by_id: dict[str, BakedPart] = {p.id: p for p in baked_parts}
    fallback_bp: BakedPart | None = parts_by_id.get("base_hull") or (baked_parts[0] if baked_parts else None)
    sockets_meta: list[dict[str, Any]] = []
    seen_sock_ids: set[str] = set()
    for raw_s in (sockets or []):
        if not isinstance(raw_s, (dict, SocketSpec)):
            continue
        s = socket_spec_to_dict(socket_spec_from_dict(raw_s))
        sid = s["id"]
        if sid in seen_sock_ids:
            idx = 2
            while f"{sid}_{idx}" in seen_sock_ids:
                idx += 1
            sid = f"{sid}_{idx}"
            s["id"] = sid
        seen_sock_ids.add(sid)

        parent_bp = parts_by_id.get(s["parent_id"]) or fallback_bp
        if parent_bp is not None:
            resolved_parent_id = str(parent_bp.id)
            part_layer_scale = float(getattr(parent_bp, "baked_layer_scale", 1.0) or 1.0)
            raw_p_z_base = getattr(parent_bp, "z_base_local", 0.0)
            part_z_base_local = 0.0 if raw_p_z_base is None else float(raw_p_z_base)
            part_z_offset = float(parent_bp.z_offset)
        else:
            resolved_parent_id = str(s["parent_id"])
            part_layer_scale = 1.0
            part_z_base_local = 0.0
            part_z_offset = 0.0

        px_factor = scale_used * part_layer_scale * export_scale
        dx = float(s["offset_1x_px"][0])
        dy = float(s["offset_1x_px"][1])
        z_1x_px = float(s["z_1x_px"])
        z_slices_from_base = (z_1x_px * scale_used * part_layer_scale * z_scale) / max(1e-4, float(canonical_dz))
        local_z_slice = part_z_base_local + z_slices_from_base

        sockets_meta.append(
            {
                "id": sid,
                "name": s["name"],
                "kind": s["kind"],
                "parent_id": resolved_parent_id,
                "offset_1x_px": [round(dx, 4), round(dy, 4)],
                "local_offset_px": [round(dx * px_factor, 4), round(dy * px_factor, 4)],
                "z_1x_px": round(z_1x_px, 4),
                "local_z_px": round(z_1x_px * px_factor, 4),
                "local_z_slice": round(local_z_slice, 4),
                "z_slice": round(part_z_offset + local_z_slice, 4),
                "yaw_deg": round(float(s["yaw_deg"]), 4),
                "color": s["color"],
                "fire_group": s["fire_group"],
                "fire_order": int(s["fire_order"]),
                "draw_layer": s["draw_layer"],
            }
        )

    vsvox_meta: dict[str, Any] | None = None
    if write_vsvox and baked_parts:
        # Default precompute_df=True when bundling Godot 4 adapter so V8 (<10ms) works out of the box
        eff_pre_df: bool | str = True if (precompute_df == "auto" and include_godot_adapter) else precompute_df
        vsvox_filename = f"{_safe_id(asset_id)}.vsvox"
        vsvox_bytes = build_vsvox_from_baked_parts(
            baked_parts,
            vb,
            cfg,
            sockets=sockets_meta,
            recoil_by_part=recoil_map,
            precompute_df=eff_pre_df,
            has_true_underside=bool(has_true_underside),
        )
        vsvox_file_path = out_path / vsvox_filename
        write_vsvox_file(vsvox_file_path, vsvox_bytes)
        vsvox_manifest = write_vsvox_manifest(vsvox_file_path, vsvox_bytes)
        hdr_flags = int.from_bytes(vsvox_bytes[6:8], "little")
        vsvox_meta = {
            "file": vsvox_filename,
            "manifest_file": f"{vsvox_filename}.json",
            "bytes": len(vsvox_bytes),
            "version": 1,
            "path_b_ready": True,
            "has_precomputed_df": bool(hdr_flags & FLAG_HAS_PRECOMPUTED_DF),
            "has_true_underside": bool(hdr_flags & FLAG_HAS_TRUE_UNDERSIDE),
            "part_ids": vsvox_manifest["part_ids"],
            "socket_ids": vsvox_manifest["socket_ids"],
            "impostor_snapshot": None,
            "material_lut": DEFAULT_MATERIAL_LUT,
        }

    metadata: dict[str, Any] = {
        "schema_version": EXPORT_SCHEMA_VERSION,
        "export_format": fmt,
        "asset_id": str(asset_id),
        "canonical_size": [int(vb.orig_W), int(vb.orig_D), int(vb.orig_H)],
        "working_size": [int(vb.W), int(vb.D), int(vb.H)],
        "slice_count": total_slices,
        "base_slice_count": base_slice_count,
        "z_scale": z_scale,
        "canonical_dz": canonical_dz,
        "scale_used": round(scale_used, 4),
        "export_scale": round(export_scale, 4),
        "normal_convention": normal_convention,
        "pivot_origin": pivot_origin,
        "palette_lock": resolve_palette_lock_metadata(cfg),
        "sorting": sorting_meta,
        "vram_estimate_mb": metrics["vram_estimate_mb"],
        "gpu_warning": metrics["gpu_warning"],
        "parts": parts_meta,
        "sockets": sockets_meta,
    }
    if vsvox_meta is not None:
        metadata["vsvox"] = vsvox_meta
    if runtime_file is not None:
        metadata["runtime_file"] = runtime_file
    if godot_adapter_file is not None:
        metadata["godot_adapter"] = godot_adapter_file

    with (out_path / "metadata.json").open("w", encoding="utf-8") as f:
        json.dump(metadata, f, indent=2, ensure_ascii=False)
        f.write("\n")

    return metadata
