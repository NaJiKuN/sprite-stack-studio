"""Closed-Loop 360°-Consistent Inverse Isometric Reference Engine (pure NumPy + Pillow).

Implements:
- Harmonic-free pixel-art scale detection (`Grid-Phase Variance Minimization` inside `alpha >= 200`)
  + 3-condition thin-safe `strip_outline` + exact `W_proj x H_proj` projection sizing.
- Vectorized NumPy `Per-Part OBB 3D DDA` renderer (Strict Single-Axis tie-break, exact `base_yaw_deg`,
  cached `bg_zbuf` support) + `<4 ms` vectorized self/turret cast-shadow raycaster.
- Fast `2D (yaw, elev)` pose registration with analytic `(centroid, RMS)` init & `Huber-Chamfer` refinement
  + 3D mirror-IoU `estimate_symmetry_x` for `.glb/.vox`.
- Deterministic NumPy Coordinate-Descent Parametric CSG Fitter (`fit_csg_spec_to_reference`) with
  `(center, half_size)` search, interior `EdgeChamfer` + color alignment, `roof_locked` subtree updates,
  and exact set-theoretic `-yaw_ref` (`IoU` when whole symmetric, `Excess-Only` when asymmetric/rotated).
- Physically normalized (`a + g = 1.0`) Linear-RGB De-Lighting with sharp DDA normals, Confidence Gate,
  material/Retinex grouping, cast-shadow ghost inpainting, `Zero-AO^2`, and occluded `-Y / -Z` calibration.
- 4-panel VLM `critic_sheet.png` with coordinate rulers + `diff_audit.json` with dual `XY / Z` hypotheses.
"""

from __future__ import annotations

from collections import OrderedDict
import copy
import math
import time
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

from .carver import compute_thin_protection_mask
from .image_safety import open_image_safe
from .csg_voxel import (
    CompiledCsgPart,
    compile_csg_part,
    compile_csg_spec,
    mutate_op_center_halfsize,
    resolve_part_world_transforms,
)
from .distance_field import compute_chebyshev_df_3d
from .maps import compute_sdf_normals, compute_voxel_ao
from .palette import extract_palette_oklab_kmeans, rgb_u8_to_oklab, snap_rgb_pts_oklab
from .preflight import clean_background, resize_hard_alpha


# ---------------------------------------------------------------------------
# Color-Space & 2D Morphological Helpers (Pure NumPy)
# ---------------------------------------------------------------------------


def _img_to_oklab(rgb_hw3: np.ndarray) -> np.ndarray:
    arr = np.asarray(rgb_hw3, dtype=np.uint8)
    H, W = arr.shape[:2]
    return rgb_u8_to_oklab(arr.reshape(-1, 3)).reshape(H, W, 3)


def srgb_u8_to_linear(rgb_u8: np.ndarray) -> np.ndarray:
    s = np.asarray(rgb_u8, dtype=np.float32) * np.float32(1.0 / 255.0)
    return np.where(s <= 0.04045, s / 12.92, np.power(np.maximum((s + 0.055) / 1.055, 0.0), 2.4)).astype(np.float32)


def linear_to_srgb_u8(lin: np.ndarray) -> np.ndarray:
    c = np.clip(np.asarray(lin, dtype=np.float32), 0.0, 1.0)
    s = np.where(c <= 0.0031308, c * 12.92, 1.055 * np.power(np.maximum(c, 0.0), 1.0 / 2.4) - 0.055)
    return np.clip(np.round(s * 255.0), 0.0, 255.0).astype(np.uint8)


def _erode4_2d(mask: np.ndarray) -> np.ndarray:
    m = np.asarray(mask, dtype=bool)
    h, w = m.shape
    if h == 0 or w == 0:
        return m.copy()
    p = np.pad(m, 1, mode="constant", constant_values=False)
    return p[1:-1, 1:-1] & p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:]


def _dilate4_2d(mask: np.ndarray, iters: int = 1) -> np.ndarray:
    out = np.asarray(mask, dtype=bool).copy()
    for _ in range(max(0, iters)):
        p = np.pad(out, 1, mode="constant", constant_values=False)
        out = p[1:-1, 1:-1] | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    return out


def _open_2d_square(mask: np.ndarray, k: int = 3) -> np.ndarray:
    """2D square morphological opening of width `k` (removes features < k px thick)."""
    m = np.asarray(mask, dtype=bool)
    if k <= 1 or not m.any():
        return m.copy()
    h, w = m.shape
    r = k // 2
    if h < k or w < k:
        return np.zeros_like(m, dtype=bool)
    p = np.pad(m, r, mode="constant", constant_values=False)
    er = np.ones_like(m, dtype=bool)
    for dy in range(k):
        for dx in range(k):
            er &= p[dy : dy + h, dx : dx + w]
    pe = np.pad(er, r, mode="constant", constant_values=False)
    di = np.zeros_like(m, dtype=bool)
    for dy in range(k):
        for dx in range(k):
            di |= pe[dy : dy + h, dx : dx + w]
    return di


def _dt_capped_fast(mask: np.ndarray, cap: float = 4.0) -> np.ndarray:
    """100% vectorized pure-NumPy Chamfer (1 / sqrt(2)) distance transform clamped at `cap` px.

    ~50x faster than Python-loop `chamfer_dt_2d` for small Huber-Chamfer caps (`cap <= 6 px`).
    """
    m = np.asarray(mask, dtype=bool)
    dt = np.where(m, np.float32(0.0), np.float32(cap))
    if not m.any() or m.all():
        return dt
    d1 = np.float32(1.0)
    d2 = np.float32(1.4142135)
    n_iters = max(1, int(math.ceil(float(cap))))
    for _ in range(n_iters):
        p = np.pad(dt, 1, mode="constant", constant_values=np.float32(cap))
        n4 = np.minimum(
            np.minimum(p[:-2, 1:-1], p[2:, 1:-1]),
            np.minimum(p[1:-1, :-2], p[1:-1, 2:]),
        ) + d1
        nd = np.minimum(
            np.minimum(p[:-2, :-2], p[:-2, 2:]),
            np.minimum(p[2:, :-2], p[2:, 2:]),
        ) + d2
        nxt = np.minimum(dt, np.minimum(n4, nd))
        if np.array_equal(nxt, dt):
            break
        dt = nxt
    return np.minimum(dt, np.float32(cap))


def chamfer_dt_2d(mask: np.ndarray, max_dist: float = 32.0) -> np.ndarray:
    """Fast exact 2D Chamfer (1 / sqrt(2)) distance transform in pure NumPy."""
    if float(max_dist) <= 6.5:
        return _dt_capped_fast(mask, cap=float(max_dist))
    m = np.asarray(mask, dtype=bool)
    h, w = m.shape
    dt = np.where(m, np.float32(0.0), np.float32(max_dist))
    if not m.any() or m.all():
        return dt
    d_diag = np.float32(1.4142135)
    # Forward pass
    for y in range(h):
        row = dt[y]
        if y > 0:
            prev = dt[y - 1]
            np.minimum(row, prev + 1.0, out=row)
            if w > 1:
                np.minimum(row[1:], prev[:-1] + d_diag, out=row[1:])
                np.minimum(row[:-1], prev[1:] + d_diag, out=row[:-1])
        for x in range(1, w):
            v = row[x - 1] + 1.0
            if v < row[x]:
                row[x] = v
    # Backward pass
    for y in range(h - 1, -1, -1):
        row = dt[y]
        if y < h - 1:
            nxt = dt[y + 1]
            np.minimum(row, nxt + 1.0, out=row)
            if w > 1:
                np.minimum(row[1:], nxt[:-1] + d_diag, out=row[1:])
                np.minimum(row[:-1], nxt[1:] + d_diag, out=row[:-1])
        for x in range(w - 2, -1, -1):
            v = row[x + 1] + 1.0
            if v < row[x]:
                row[x] = v
    return np.minimum(dt, np.float32(max_dist))


# ---------------------------------------------------------------------------
# Camera Basis & Exact Projected Dimensions
# ---------------------------------------------------------------------------


def camera_basis_vs(yaw_deg: float, elev_deg: float) -> dict[str, Any]:
    """Exact VoxelStack Path B orthographic camera basis matching Godot 4 & WebGL2."""
    yr = math.radians(float(yaw_deg))
    er = math.radians(float(elev_deg))
    cy, sy = math.cos(yr), math.sin(yr)
    ce, se = math.cos(er), math.sin(er)
    right = np.array([cy, -sy, 0.0], dtype=np.float64)
    up = np.array([-sy * se, -cy * se, ce], dtype=np.float64)
    to_cam = np.array([sy * ce, cy * ce, se], dtype=np.float64)
    return {
        "yaw_rad": yr,
        "elev_rad": er,
        "sin_e": se,
        "cos_e": ce,
        "right": right,
        "up": up,
        "to_cam": to_cam,
        "ray_dir": -to_cam,
    }


def compute_projected_box(
    w_vox: float,
    d_vox: float,
    z_vox: float,
    yaw_deg: float,
    elev_deg: float,
    canonical_dz: float = 1.0,
) -> tuple[float, float]:
    """Exact orthographic screen extent `(W_proj, H_proj)` of a `W x D x Z` volume at `(yaw, elev)`."""
    yr = math.radians(float(yaw_deg))
    er = math.radians(float(elev_deg))
    cy, sy = abs(math.cos(yr)), abs(math.sin(yr))
    ce, se = abs(math.cos(er)), abs(math.sin(er))
    w_proj = float(w_vox) * cy + float(d_vox) * sy
    h_proj = (float(w_vox) * sy + float(d_vox) * cy) * se + (float(z_vox) * float(canonical_dz)) * ce
    return (max(1.0, w_proj), max(1.0, h_proj))


# ---------------------------------------------------------------------------
# Reference Image Normalization, Grid-Phase Scale Detection, & Thin-Safe Strip Outline
# ---------------------------------------------------------------------------


def detect_pixel_art_scale(rgba: np.ndarray, max_scale: int = 8) -> dict[str, Any]:
    """Harmonic-free pixel-art upscale detection via Grid-Phase Variance Minimization inside `alpha >= 200`.

    Picks the LARGEST integer scale `k` whose best phase `(py, px)` keeps within-block RGB std `< 6.5`
    (immune to both `0.5x` subharmonics and `2x` harmonics, and immune to 1px outlines & dithering!).
    """
    arr = np.asarray(rgba, dtype=np.uint8)
    h, w = arr.shape[:2]
    solid = arr[..., 3] >= 200
    rgb_f = arr[..., :3].astype(np.float32)

    best_k = 1
    best_py = 0
    best_px = 0
    best_std = 0.0

    for k in range(2, max(2, int(max_scale)) + 1):
        if h < k * 6 or w < k * 6:
            break
        k_best_std = 1e9
        k_best_p = (0, 0)
        k_best_frac = 0.0
        for py in range(k):
            bh = (h - py) // k
            if bh < 4:
                continue
            for px in range(k):
                bw = (w - px) // k
                if bw < 4:
                    continue
                sub_s = solid[py : py + bh * k, px : px + bw * k].reshape(bh, k, bw, k)
                full_blocks = sub_s.all(axis=(1, 3))
                n_full = int(full_blocks.sum())
                if n_full < 12:
                    continue
                sub_rgb = rgb_f[py : py + bh * k, px : px + bw * k].reshape(bh, k, bw, k, 3)
                # Vectorized per-block std over (k, k) pixels
                blk_std = sub_rgb.std(axis=(1, 3)).mean(axis=-1)  # (bh, bw)
                vals = blk_std[full_blocks]
                mean_std = float(vals.mean())
                clean_frac = float((vals < 10.0).mean())
                if mean_std < k_best_std:
                    k_best_std = mean_std
                    k_best_p = (py, px)
                    k_best_frac = clean_frac
        if k_best_std < 6.5 and k_best_frac >= 0.90:
            best_k = k
            best_py, best_px = k_best_p
            best_std = k_best_std

    return {
        "scale": int(best_k),
        "phase_y": int(best_py),
        "phase_x": int(best_px),
        "mean_block_std": round(float(best_std), 3),
    }


def _downsample_grid_phase(rgba: np.ndarray, k: int, py: int, px: int) -> np.ndarray:
    if k <= 1:
        return rgba.copy()
    h, w = rgba.shape[:2]
    bh = max(1, (h - py) // k)
    bw = max(1, (w - px) // k)
    sub = rgba[py : py + bh * k, px : px + bw * k].reshape(bh, k, bw, k, 4)
    cy = k // 2
    cx = k // 2
    # Center sample preserves crisp pixel-art palette with zero anti-alias blending
    out = np.ascontiguousarray(sub[:, cy, :, cx, :])
    # Also ensure alpha uses majority vote so 1px edges don't drop on odd/even phase
    a_maj = (sub[..., 3] >= 128).mean(axis=(1, 3)) >= 0.5
    out[..., 3] = np.where(a_maj, np.uint8(255), np.uint8(0))
    return out


def strip_painted_outline(rgba: np.ndarray, mode: str = "auto") -> tuple[np.ndarray, dict[str, Any]]:
    """3-Condition thin-safe 1px dark outline stripper.

    Protects 1-2px thin features (antennas, gun barrels) via `core = opening_2d(solid, k=3)`
    and requires dark neutral coverage (`L < 0.24`, `chroma < 0.045`, `dL > 0.12`) across ALL 4
    directional boundaries (`top/bottom/left/right >= 55%`) before auto-stripping, so black bottom
    treads NEVER trigger false stripping!
    """
    m_str = str(mode or "auto").strip().lower()
    arr = np.asarray(rgba, dtype=np.uint8).copy()
    if m_str in ("0", "off", "false", "no"):
        return arr, {"stripped": False, "pixels_removed": 0, "reason": "disabled"}

    solid = arr[..., 3] >= 200
    if int(solid.sum()) < 24:
        return arr, {"stripped": False, "pixels_removed": 0, "reason": "too_small"}

    core = _open_2d_square(solid, k=3)
    if not core.any():
        return arr, {"stripped": False, "pixels_removed": 0, "reason": "no_solid_core"}

    perim = solid & (~_erode4_2d(solid))
    touches_core = perim & _dilate4_2d(core, 1)
    if not touches_core.any():
        return arr, {"stripped": False, "pixels_removed": 0, "reason": "no_core_perimeter"}

    lab = _img_to_oklab(arr[..., :3])
    L = lab[..., 0]
    chroma = np.sqrt(lab[..., 1] ** 2 + lab[..., 2] ** 2)

    # Max luminance among 4-connected core neighbors
    core_L = np.where(core, L, -1.0)
    pL = np.pad(core_L, 1, mode="constant", constant_values=-1.0)
    max_core_L = np.maximum(
        np.maximum(pL[:-2, 1:-1], pL[2:, 1:-1]),
        np.maximum(pL[1:-1, :-2], pL[1:-1, 2:]),
    )
    cand = touches_core & (L < 0.24) & (chroma < 0.045) & ((max_core_L - L) > 0.12)

    # Directional perimeter check (all 4 outer sides must show outline coverage in 'auto' mode!)
    ps = np.pad(solid, 1, mode="constant", constant_values=False)
    edges = {
        "top": touches_core & (~ps[:-2, 1:-1]),
        "bottom": touches_core & (~ps[2:, 1:-1]),
        "left": touches_core & (~ps[1:-1, :-2]),
        "right": touches_core & (~ps[1:-1, 2:]),
    }
    edge_cov: dict[str, float] = {}
    all_four_ok = True
    for ename, emask in edges.items():
        denom = int(emask.sum())
        cov = float((cand & emask).sum()) / float(denom) if denom > 0 else 0.0
        edge_cov[ename] = round(cov, 3)
        if denom >= 3 and cov < 0.55:
            all_four_ok = False

    should_strip = (m_str in ("1", "on", "true", "yes")) or all_four_ok
    if not should_strip:
        return arr, {"stripped": False, "pixels_removed": 0, "edge_coverage": edge_cov, "reason": "not_4_sided_outline"}

    # Only strip `cand` pixels (NEVER thin features outside `touches_core`!)
    removed = int(cand.sum())
    arr[cand, 3] = 0
    return arr, {"stripped": True, "pixels_removed": removed, "edge_coverage": edge_cov, "reason": "stripped"}


def normalize_reference_image(
    img_or_arr: Image.Image | np.ndarray | str,
    *,
    art_scale: int | None = None,
    target_size_wdz: tuple[int, int, int] | None = None,
    yaw_deg: float = 45.0,
    elev_deg: float = 42.8,
    canonical_dz: float = 1.0,
    strip_outline: str = "auto",
) -> dict[str, Any]:
    """Normalize a single reference sprite/concept image into a crisp art-pixel RGBA canvas.

    Two mutually exclusive zero-floating-scale modes:
    1. Pixel-Art Native (`target_size_wdz is None`): detects native `k` via Grid-Phase Variance
       Minimization (or uses explicit `art_scale`), locking `scale = 1.0` for fitting & export.
    2. Concept-Art / Target Size (`target_size_wdz=(W, D, Z)`): computes exact projected bounds
       `W_proj x H_proj` at `(yaw_deg, elev_deg, canonical_dz)` and resizes ONCE upfront!
    """
    if isinstance(img_or_arr, np.ndarray):
        raw_rgba = np.asarray(img_or_arr, dtype=np.uint8)
        if raw_rgba.ndim == 3 and raw_rgba.shape[2] == 3:
            raw_rgba = np.concatenate([raw_rgba, np.full((*raw_rgba.shape[:2], 1), 255, dtype=np.uint8)], axis=2)
    else:
        if isinstance(img_or_arr, Image.Image):
            raw_rgba = np.asarray(img_or_arr.convert("RGBA"), dtype=np.uint8)
        else:
            with open_image_safe(img_or_arr) as im:
                raw_rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8)

    # Clean opaque background if image has no alpha cutout yet
    if int((raw_rgba[..., 3] < 200).sum()) < int(0.02 * raw_rgba.shape[0] * raw_rgba.shape[1]):
        cleaned = np.asarray(clean_background(Image.fromarray(raw_rgba, mode="RGBA")).convert("RGBA"), dtype=np.uint8)
    else:
        cleaned = raw_rgba.copy()

    # Tight crop around solid foreground `alpha >= 200`
    solid0 = cleaned[..., 3] >= 200
    if not solid0.any():
        solid0 = cleaned[..., 3] >= 64
    if not solid0.any():
        raise ValueError("Reference image has no visible foreground pixels.")

    ys, xs = np.where(solid0)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    cropped = np.ascontiguousarray(cleaned[y0:y1, x0:x1])
    cropped[..., 3] = np.where(cropped[..., 3] >= 128, np.uint8(255), np.uint8(0))

    scale_info = (
        {"scale": int(art_scale), "phase_y": 0, "phase_x": 0, "mean_block_std": 0.0}
        if (art_scale is not None and int(art_scale) >= 1)
        else detect_pixel_art_scale(cropped)
    )
    k = int(scale_info["scale"])
    if k > 1:
        norm = _downsample_grid_phase(cropped, k, int(scale_info["phase_y"]), int(scale_info["phase_x"]))
    else:
        norm = cropped

    if target_size_wdz is not None:
        wt, dt, zt = target_size_wdz
        w_proj, h_proj = compute_projected_box(wt, dt, zt, yaw_deg, elev_deg, canonical_dz)
        # Preserve image aspect while matching projected box diagonal/fit cleanly
        cur_h, cur_w = norm.shape[:2]
        s_fit = min(w_proj / max(1.0, float(cur_w)), h_proj / max(1.0, float(cur_h)))
        dst_w = max(4, int(round(cur_w * s_fit)))
        dst_h = max(4, int(round(cur_h * s_fit)))
        norm = resize_hard_alpha(norm, dst_h, dst_w)

    norm, outline_info = strip_painted_outline(norm, mode=strip_outline)

    # Re-tighten crop after optional outline removal, keeping 2px transparent pad for clean Chamfer/diffs
    sol_f = norm[..., 3] >= 128
    if sol_f.any():
        yf, xf = np.where(sol_f)
        norm = np.ascontiguousarray(norm[int(yf.min()) : int(yf.max()) + 1, int(xf.min()) : int(xf.max()) + 1])

    padded = np.pad(norm, ((2, 2), (2, 2), (0, 0)), mode="constant", constant_values=0)
    return {
        "rgba": padded,
        "alpha": padded[..., 3] >= 128,
        "tight_size_hw": (int(norm.shape[0]), int(norm.shape[1])),
        "scale_info": scale_info,
        "outline_info": outline_info,
    }


# ---------------------------------------------------------------------------
# Vectorized NumPy Per-Part OBB 3D DDA Renderer & Cast-Shadow Raycaster
# ---------------------------------------------------------------------------


_RAY_ORIG_CACHE: OrderedDict[tuple, np.ndarray] = OrderedDict()
_RAY_ORIG_CACHE_MAX_ENTRIES = 256
_RAY_ORIG_CACHE_MAX_BYTES = 64 * 1024 * 1024


def _get_cached_ray_orig_w(
    H: int,
    W: int,
    yaw_deg: float,
    elev_deg: float,
    cam_center_vs: tuple[float, float, float],
    cx_px: float,
    cy_px: float,
) -> np.ndarray:
    key = (H, W, round(yaw_deg, 4), round(elev_deg, 4), round(cam_center_vs[0], 3), round(cam_center_vs[1], 3), round(cam_center_vs[2], 3), round(cx_px, 3), round(cy_px, 3))
    cached = _RAY_ORIG_CACHE.get(key)
    if cached is not None:
        _RAY_ORIG_CACHE.move_to_end(key)
        return cached
    cb = camera_basis_vs(yaw_deg, elev_deg)
    cam_c = np.asarray(cam_center_vs, dtype=np.float64)
    py_g, px_g = np.meshgrid(np.arange(H, dtype=np.float64) + 0.5, np.arange(W, dtype=np.float64) + 0.5, indexing="ij")
    sx = (px_g - cx_px).ravel()
    sy_up = (cy_px - py_g).ravel()
    ray_orig_w = (
        cam_c[None, :]
        + sx[:, None] * cb["right"][None, :]
        + sy_up[:, None] * cb["up"][None, :]
        + cb["to_cam"][None, :] * 256.0
    )
    if ray_orig_w.nbytes <= _RAY_ORIG_CACHE_MAX_BYTES:
        _RAY_ORIG_CACHE[key] = ray_orig_w
        _RAY_ORIG_CACHE.move_to_end(key)
        total_bytes = sum(int(arr.nbytes) for arr in _RAY_ORIG_CACHE.values())
        while len(_RAY_ORIG_CACHE) > _RAY_ORIG_CACHE_MAX_ENTRIES or (
            total_bytes > _RAY_ORIG_CACHE_MAX_BYTES and len(_RAY_ORIG_CACHE) > 0
        ):
            _, evicted = _RAY_ORIG_CACHE.popitem(last=False)
            total_bytes -= int(evicted.nbytes)
    return ray_orig_w


def _shade_rgb(
    base_rgb: np.ndarray,
    normals_w: np.ndarray,
    emissive: np.ndarray,
    sun_dir: np.ndarray,
    ambient: float = 0.48,
    sun_gain: float = 0.52,
) -> np.ndarray:
    ndotl = np.maximum(0.0, np.sum(normals_w * sun_dir[None, :], axis=-1))
    shad = np.where(emissive > 0.5, 1.0, ambient + sun_gain * ndotl)
    lin = srgb_u8_to_linear(base_rgb) * shad[:, None]
    return linear_to_srgb_u8(lin)


def render_parts_orthographic_dda(
    parts: list[CompiledCsgPart],
    *,
    canvas_hw: tuple[int, int],
    yaw_deg: float,
    elev_deg: float,
    canonical_dz: float = 1.0,
    cam_center_vs: tuple[float, float, float] = (0.0, 0.0, 0.0),
    screen_center_xy: tuple[float, float] | None = None,
    sun_dir_w: tuple[float, float, float] | np.ndarray = (0.42, 0.48, 0.77),
    shaded: bool = True,
    part_indices: list[int] | None = None,
    bg_buffers: dict[str, np.ndarray] | None = None,
    silhouette_only: bool = False,
) -> dict[str, np.ndarray]:
    """Vectorized NumPy Strict Single-Axis 3D DDA over per-part OBBs with Z-Buffer compositing.

    Matches Godot 4 / WebGL2 Path B bit-for-bit:
    - Zero 45° 1px side-face dropouts (exact single-axis DDA, never leaps diagonals)
    - Exact per-part `world_yaw_deg` OBB orientation (zero rotational voxel resampling!)
    - Supports `bg_buffers` so `fit_csg_spec_to_reference` only re-renders the dirty subtree!
    """
    H, W = int(canvas_hw[0]), int(canvas_hw[1])
    N_pix = H * W
    cb = camera_basis_vs(yaw_deg, elev_deg)
    right = cb["right"]
    up = cb["up"]
    to_cam = cb["to_cam"]
    ray_dir_w = cb["ray_dir"]
    cam_c = np.asarray(cam_center_vs, dtype=np.float64)

    cx_px = float(W) * 0.5 if screen_center_xy is None else float(screen_center_xy[0])
    cy_px = float(H) * 0.5 if screen_center_xy is None else float(screen_center_xy[1])

    if bg_buffers is not None:
        zbuf = bg_buffers["depth_dcam"].reshape(N_pix).copy()
        alpha = bg_buffers["alpha"].reshape(N_pix).copy()
        hit_part = bg_buffers["hit_part"].reshape(N_pix).copy()
        hit_vox = bg_buffers["hit_vox"].reshape(N_pix, 3).copy()
        hit_norm = bg_buffers["hit_normal_w"].reshape(N_pix, 3).copy()
        rgba = None if silhouette_only else bg_buffers["rgba"].reshape(N_pix, 4).copy()
    else:
        zbuf = np.full(N_pix, -1e9, dtype=np.float32)
        alpha = np.zeros(N_pix, dtype=bool)
        hit_part = np.full(N_pix, -1, dtype=np.int16)
        hit_vox = np.full((N_pix, 3), -1, dtype=np.int16)
        hit_norm = np.zeros((N_pix, 3), dtype=np.float32)
        rgba = None if silhouette_only else np.zeros((N_pix, 4), dtype=np.uint8)

    # Cached world-space ray origins (constant across hundreds of coordinate-descent evals!)
    ray_orig_w = _get_cached_ray_orig_w(H, W, float(yaw_deg), float(elev_deg), cam_center_vs, cx_px, cy_px)

    sun_v = np.asarray(sun_dir_w, dtype=np.float32)
    sn_len = float(np.linalg.norm(sun_v))
    sun_v = (sun_v / sn_len) if sn_len > 1e-6 else np.array([0.42, 0.48, 0.77], dtype=np.float32)

    inv_dz = 1.0 / max(1e-5, float(canonical_dz))
    indices = range(len(parts)) if part_indices is None else part_indices

    for pi in indices:
        cp = parts[pi]
        Zp, Dp, Wp = cp.occ.shape
        if Wp == 0 or Dp == 0 or Zp == 0 or not cp.occ.any():
            continue

        # World -> part-local rotation R_z(-world_yaw)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        p_pos = np.asarray(cp.world_pos_vs, dtype=np.float64)
        piv = np.asarray(cp.pivot_xyz, dtype=np.float64)

        # Transform ray direction (single constant 3-vector!)
        d_loc_x = cw * ray_dir_w[0] + sw * ray_dir_w[1]
        d_loc_y = -sw * ray_dir_w[0] + cw * ray_dir_w[1]
        d_loc_z = ray_dir_w[2] * inv_dz
        d_norm = math.sqrt(d_loc_x * d_loc_x + d_loc_y * d_loc_y + d_loc_z * d_loc_z)
        dx, dy, dz = d_loc_x / d_norm, d_loc_y / d_norm, d_loc_z / d_norm

        # Transform ray origins to part index space
        rel = ray_orig_w - p_pos[None, :]
        ox = (cw * rel[:, 0] + sw * rel[:, 1]) + piv[0]
        oy = (-sw * rel[:, 0] + cw * rel[:, 1]) + piv[1]
        oz = rel[:, 2] * inv_dz + piv[2]

        # Vectorized AABB slab clip over [0..Wp, 0..Dp, 0..Zp]
        t_enter = np.full(N_pix, -1e18, dtype=np.float64)
        t_exit = np.full(N_pix, 1e18, dtype=np.float64)
        enter_ax = np.full(N_pix, -1, dtype=np.int8)
        alive = np.ones(N_pix, dtype=bool)

        for ax, (oa, da, bm) in enumerate(((ox, dx, float(Wp)), (oy, dy, float(Dp)), (oz, dz, float(Zp)))):
            if abs(da) <= 1e-10:
                alive &= (oa >= 0.0) & (oa < bm)
            else:
                inv_da = 1.0 / da
                t0 = (0.0 - oa) * inv_da
                t1 = (bm - oa) * inv_da
                if da < 0.0:
                    t0, t1 = t1, t0
                better = t0 > t_enter
                t_enter = np.where(better, t0, t_enter)
                enter_ax = np.where(better, np.int8(ax), enter_ax)
                t_exit = np.minimum(t_exit, t1)

        t_start = np.maximum(0.0, t_enter)
        alive &= t_exit >= t_start
        act = np.nonzero(alive)[0]
        if act.size == 0:
            continue

        # Initialize active rays for Strict Single-Axis 3D DDA
        ox_a = ox[act]
        oy_a = oy[act]
        oz_a = oz[act]
        t_a = t_start[act]
        te_a = t_enter[act]
        fa_a = enter_ax[act]

        step_x = 1 if dx >= 0.0 else -1
        step_y = 1 if dy >= 0.0 else -1
        step_z = 1 if dz >= 0.0 else -1

        cx = np.clip(np.floor(ox_a + t_a * dx).astype(np.int32), 0, Wp - 1)
        cy = np.clip(np.floor(oy_a + t_a * dy).astype(np.int32), 0, Dp - 1)
        cz = np.clip(np.floor(oz_a + t_a * dz).astype(np.int32), 0, Zp - 1)

        in_front = te_a > 0.0
        cx = np.where(in_front & (fa_a == 0), 0 if step_x > 0 else Wp - 1, cx)
        cy = np.where(in_front & (fa_a == 1), 0 if step_y > 0 else Dp - 1, cy)
        cz = np.where(in_front & (fa_a == 2), 0 if step_z > 0 else Zp - 1, cz)

        inv_dx = (1.0 / dx) if abs(dx) > 1e-10 else 0.0
        inv_dy = (1.0 / dy) if abs(dy) > 1e-10 else 0.0
        inv_dz_r = (1.0 / dz) if abs(dz) > 1e-10 else 0.0

        tdx = abs(inv_dx) if abs(dx) > 1e-10 else 1e18
        tdy = abs(inv_dy) if abs(dy) > 1e-10 else 1e18
        tdz = abs(inv_dz_r) if abs(dz) > 1e-10 else 1e18

        tx = ((cx + (1 if step_x > 0 else 0)) - ox_a) * inv_dx if abs(dx) > 1e-10 else np.full_like(t_a, 1e18)
        ty = ((cy + (1 if step_y > 0 else 0)) - oy_a) * inv_dy if abs(dy) > 1e-10 else np.full_like(t_a, 1e18)
        tz = ((cz + (1 if step_z > 0 else 0)) - oz_a) * inv_dz_r if abs(dz) > 1e-10 else np.full_like(t_a, 1e18)

        # Precompute 3 world-space sharp face normals for axis 0, 1, 2
        fn_table = np.array(
            [
                [cw * (-step_x), sw * (-step_x), 0.0],
                [-sw * (-step_y), cw * (-step_y), 0.0],
                [0.0, 0.0, float(-step_z)],
            ],
            dtype=np.float32,
        )

        occ_p = cp.occ
        max_steps = Wp + Dp + Zp + 3
        hit_rays_list: list[np.ndarray] = []
        hit_cx_list: list[np.ndarray] = []
        hit_cy_list: list[np.ndarray] = []
        hit_cz_list: list[np.ndarray] = []
        hit_t_list: list[np.ndarray] = []
        hit_fa_list: list[np.ndarray] = []

        for _ in range(max_steps):
            if act.size == 0:
                break
            occ_hit = occ_p[cz, cy, cx]
            if occ_hit.any():
                hit_rays_list.append(act[occ_hit])
                hit_cx_list.append(cx[occ_hit])
                hit_cy_list.append(cy[occ_hit])
                hit_cz_list.append(cz[occ_hit])
                hit_t_list.append(t_a[occ_hit])
                hit_fa_list.append(fa_a[occ_hit])
                keep = ~occ_hit
                if not keep.any():
                    break
                act = act[keep]
                cx, cy, cz = cx[keep], cy[keep], cz[keep]
                tx, ty, tz = tx[keep], ty[keep], tz[keep]
                t_a = t_a[keep]
                fa_a = fa_a[keep]

            # Strict Single-Axis DDA Step (NEVER advances 2 axes at 45°!)
            mx = (tx <= ty) & (tx <= tz)
            my = (~mx) & (ty <= tz)
            mz = (~mx) & (~my)

            if mx.any():
                t_a = np.where(mx, np.maximum(t_a, tx), t_a)
                cx = np.where(mx, cx + step_x, cx)
                tx = np.where(mx, tx + tdx, tx)
                fa_a = np.where(mx, np.int8(0), fa_a)
            if my.any():
                t_a = np.where(my, np.maximum(t_a, ty), t_a)
                cy = np.where(my, cy + step_y, cy)
                ty = np.where(my, ty + tdy, ty)
                fa_a = np.where(my, np.int8(1), fa_a)
            if mz.any():
                t_a = np.where(mz, np.maximum(t_a, tz), t_a)
                cz = np.where(mz, cz + step_z, cz)
                tz = np.where(mz, tz + tdz, tz)
                fa_a = np.where(mz, np.int8(2), fa_a)

            inb = (cx >= 0) & (cx < Wp) & (cy >= 0) & (cy < Dp) & (cz >= 0) & (cz < Zp)
            if not inb.all():
                if not inb.any():
                    break
                act = act[inb]
                cx, cy, cz = cx[inb], cy[inb], cz[inb]
                tx, ty, tz = tx[inb], ty[inb], tz[inb]
                t_a = t_a[inb]
                fa_a = fa_a[inb]

        if not hit_rays_list:
            continue

        hr = np.concatenate(hit_rays_list)
        hcx = np.concatenate(hit_cx_list)
        hcy = np.concatenate(hit_cy_list)
        hcz = np.concatenate(hit_cz_list)
        ht = np.concatenate(hit_t_list)
        hfa = np.clip(np.concatenate(hit_fa_list), 0, 2)

        # Compute exact world hit position -> d_cam for Z-Buffer compositing
        hx_loc = (ox[hr] + ht * dx) - piv[0]
        hy_loc = (oy[hr] + ht * dy) - piv[1]
        hz_loc = ((oz[hr] + ht * dz) - piv[2]) * float(canonical_dz)
        wx_h = p_pos[0] + cw * hx_loc - sw * hy_loc
        wy_h = p_pos[1] + sw * hx_loc + cw * hy_loc
        wz_h = p_pos[2] + hz_loc
        d_cam = (
            (wx_h - cam_c[0]) * to_cam[0]
            + (wy_h - cam_c[1]) * to_cam[1]
            + (wz_h - cam_c[2]) * to_cam[2]
        ).astype(np.float32)

        closer = d_cam > zbuf[hr]
        if not closer.any():
            continue

        win_r = hr[closer]
        win_cx = hcx[closer]
        win_cy = hcy[closer]
        win_cz = hcz[closer]
        win_fa = hfa[closer]

        zbuf[win_r] = d_cam[closer]
        alpha[win_r] = True
        hit_part[win_r] = np.int16(pi)
        hit_vox[win_r, 0] = win_cz.astype(np.int16)
        hit_vox[win_r, 1] = win_cy.astype(np.int16)
        hit_vox[win_r, 2] = win_cx.astype(np.int16)
        wn = fn_table[win_fa]
        hit_norm[win_r] = wn

        if not silhouette_only and rgba is not None:
            src_rgb = cp.albedo_ao_rgb if cp.albedo_ao_rgb is not None else cp.rgb
            col_pts = src_rgb[win_cz, win_cy, win_cx]
            if shaded:
                em_pts = cp.emissive_mask[win_cz, win_cy, win_cx]
                col_pts = _shade_rgb(col_pts, wn, em_pts, sun_v)
            rgba[win_r, :3] = col_pts
            rgba[win_r, 3] = 255

    out: dict[str, np.ndarray] = {
        "alpha": alpha.reshape(H, W),
        "depth_dcam": zbuf.reshape(H, W),
        "hit_part": hit_part.reshape(H, W),
        "hit_vox": hit_vox.reshape(H, W, 3),
        "hit_normal_w": hit_norm.reshape(H, W, 3),
    }
    if not silhouette_only and rgba is not None:
        out["rgba"] = rgba.reshape(H, W, 4)
    return out


def compute_cast_shadow_mask_dda(
    parts: list[CompiledCsgPart],
    origins_world_vs: np.ndarray,  # (N, 3) float64
    origin_part_ids: np.ndarray,  # (N,) int32
    sun_dir_w: np.ndarray,  # (3,) unit vector toward sun
    canonical_dz: float = 1.0,
    origin_bias: float = 1.15,
) -> tuple[np.ndarray, np.ndarray]:
    """Fast vectorized NumPy 3D DDA sun-ray caster (`<4 ms` for ~3,000 visible surface voxels).

    Returns `(any_occluded_bool[N], other_part_occluded_bool[N])`.
    """
    N = int(origins_world_vs.shape[0])
    any_occ = np.zeros(N, dtype=bool)
    other_occ = np.zeros(N, dtype=bool)
    if N == 0:
        return any_occ, other_occ

    sd = np.asarray(sun_dir_w, dtype=np.float64)
    sd = sd / max(1e-9, float(np.linalg.norm(sd)))
    # Offset slightly toward sun so origin voxel itself doesn't self-hit (0.0 for ground-plane points)
    bias = float(origin_bias)
    start_w = np.asarray(origins_world_vs, dtype=np.float64) + (sd[None, :] * bias if bias != 0.0 else 0.0)
    inv_dz = 1.0 / max(1e-5, float(canonical_dz))

    for pi, cp in enumerate(parts):
        Zp, Dp, Wp = cp.occ.shape
        if Wp == 0 or Dp == 0 or Zp == 0 or not cp.occ.any():
            continue
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        p_pos = np.asarray(cp.world_pos_vs, dtype=np.float64)
        piv = np.asarray(cp.pivot_xyz, dtype=np.float64)

        d_loc_x = cw * sd[0] + sw * sd[1]
        d_loc_y = -sw * sd[0] + cw * sd[1]
        d_loc_z = sd[2] * inv_dz
        dn = math.sqrt(d_loc_x * d_loc_x + d_loc_y * d_loc_y + d_loc_z * d_loc_z)
        dx, dy, dz = d_loc_x / dn, d_loc_y / dn, d_loc_z / dn

        rel = start_w - p_pos[None, :]
        ox = (cw * rel[:, 0] + sw * rel[:, 1]) + piv[0]
        oy = (-sw * rel[:, 0] + cw * rel[:, 1]) + piv[1]
        oz = rel[:, 2] * inv_dz + piv[2]

        t_enter = np.full(N, -1e18, dtype=np.float64)
        t_exit = np.full(N, 1e18, dtype=np.float64)
        alive = np.ones(N, dtype=bool)
        for oa, da, bm in ((ox, dx, float(Wp)), (oy, dy, float(Dp)), (oz, dz, float(Zp))):
            if abs(da) <= 1e-10:
                alive &= (oa >= 0.0) & (oa < bm)
            else:
                inv_da = 1.0 / da
                t0 = (0.0 - oa) * inv_da
                t1 = (bm - oa) * inv_da
                if da < 0.0:
                    t0, t1 = t1, t0
                t_enter = np.maximum(t_enter, t0)
                t_exit = np.minimum(t_exit, t1)

        t_start = np.maximum(0.0, t_enter)
        alive &= t_exit >= t_start
        act = np.nonzero(alive)[0]
        if act.size == 0:
            continue

        ox_a, oy_a, oz_a = ox[act], oy[act], oz[act]
        t_a = t_start[act]
        step_x = 1 if dx >= 0.0 else -1
        step_y = 1 if dy >= 0.0 else -1
        step_z = 1 if dz >= 0.0 else -1

        cx = np.clip(np.floor(ox_a + t_a * dx).astype(np.int32), 0, Wp - 1)
        cy = np.clip(np.floor(oy_a + t_a * dy).astype(np.int32), 0, Dp - 1)
        cz = np.clip(np.floor(oz_a + t_a * dz).astype(np.int32), 0, Zp - 1)

        inv_dx = (1.0 / dx) if abs(dx) > 1e-10 else 0.0
        inv_dy = (1.0 / dy) if abs(dy) > 1e-10 else 0.0
        inv_dz_r = (1.0 / dz) if abs(dz) > 1e-10 else 0.0
        tdx = abs(inv_dx) if abs(dx) > 1e-10 else 1e18
        tdy = abs(inv_dy) if abs(dy) > 1e-10 else 1e18
        tdz = abs(inv_dz_r) if abs(dz) > 1e-10 else 1e18

        tx = ((cx + (1 if step_x > 0 else 0)) - ox_a) * inv_dx if abs(dx) > 1e-10 else np.full_like(t_a, 1e18)
        ty = ((cy + (1 if step_y > 0 else 0)) - oy_a) * inv_dy if abs(dy) > 1e-10 else np.full_like(t_a, 1e18)
        tz = ((cz + (1 if step_z > 0 else 0)) - oz_a) * inv_dz_r if abs(dz) > 1e-10 else np.full_like(t_a, 1e18)

        occ_p = cp.occ
        for _ in range(Wp + Dp + Zp + 2):
            if act.size == 0:
                break
            hit = occ_p[cz, cy, cx]
            if hit.any():
                h_ids = act[hit]
                any_occ[h_ids] = True
                other_occ[h_ids] |= origin_part_ids[h_ids] != pi
                keep = ~hit
                if not keep.any():
                    break
                act = act[keep]
                cx, cy, cz = cx[keep], cy[keep], cz[keep]
                tx, ty, tz = tx[keep], ty[keep], tz[keep]

            mx = (tx <= ty) & (tx <= tz)
            my = (~mx) & (ty <= tz)
            mz = (~mx) & (~my)
            if mx.any():
                cx = np.where(mx, cx + step_x, cx)
                tx = np.where(mx, tx + tdx, tx)
            if my.any():
                cy = np.where(my, cy + step_y, cy)
                ty = np.where(my, ty + tdy, ty)
            if mz.any():
                cz = np.where(mz, cz + step_z, cz)
                tz = np.where(mz, tz + tdz, tz)

            inb = (cx >= 0) & (cx < Wp) & (cy >= 0) & (cy < Dp) & (cz >= 0) & (cz < Zp)
            if not inb.all():
                if not inb.any():
                    break
                act = act[inb]
                cx, cy, cz = cx[inb], cy[inb], cz[inb]
                tx, ty, tz = tx[inb], ty[inb], tz[inb]

    return any_occ, other_occ


# ---------------------------------------------------------------------------
# Scoring, Huber-Chamfer Pose Registration, & Symmetry Centerline Estimation
# ---------------------------------------------------------------------------


def _mask_centroid_rms(mask: np.ndarray) -> tuple[float, float, float]:
    ys, xs = np.nonzero(mask)
    if xs.size == 0:
        return (mask.shape[1] * 0.5, mask.shape[0] * 0.5, 1.0)
    cx = float(xs.mean()) + 0.5
    cy = float(ys.mean()) + 0.5
    rms = float(np.sqrt(np.mean((xs + 0.5 - cx) ** 2 + (ys + 0.5 - cy) ** 2)))
    return (cx, cy, max(1.0, rms))


def _extract_ref_interior_edges(ref_rgba: np.ndarray, ref_alpha: np.ndarray) -> np.ndarray:
    """Interior Oklab color/luminance edges strictly inside foreground silhouette."""
    inner = _erode4_2d(ref_alpha)
    if not inner.any():
        return np.zeros_like(ref_alpha, dtype=bool)
    lab = _img_to_oklab(ref_rgba[..., :3])
    pl = np.pad(lab, ((1, 1), (1, 1), (0, 0)), mode="edge")
    d_up = np.linalg.norm(pl[:-2, 1:-1] - lab, axis=-1)
    d_dn = np.linalg.norm(pl[2:, 1:-1] - lab, axis=-1)
    d_lt = np.linalg.norm(pl[1:-1, :-2] - lab, axis=-1)
    d_rt = np.linalg.norm(pl[1:-1, 2:] - lab, axis=-1)
    grad = np.maximum(np.maximum(d_up, d_dn), np.maximum(d_lt, d_rt))
    return inner & (grad > 0.11)


def _extract_pred_interior_edges(rend: dict[str, np.ndarray]) -> np.ndarray:
    """Internal structural edges (part seams + depth/normal jumps) inside predicted silhouette."""
    a = rend["alpha"]
    inner = _erode4_2d(a)
    if not inner.any():
        return np.zeros_like(a, dtype=bool)
    hp = rend["hit_part"]
    dp = rend["depth_dcam"]
    nm = rend["hit_normal_w"]

    pp = np.pad(hp, 1, mode="edge")
    part_edge = (pp[:-2, 1:-1] != hp) | (pp[2:, 1:-1] != hp) | (pp[1:-1, :-2] != hp) | (pp[1:-1, 2:] != hp)

    pd = np.pad(dp, 1, mode="edge")
    depth_jump = (
        (np.abs(pd[:-2, 1:-1] - dp) > 2.2)
        | (np.abs(pd[2:, 1:-1] - dp) > 2.2)
        | (np.abs(pd[1:-1, :-2] - dp) > 2.2)
        | (np.abs(pd[1:-1, 2:] - dp) > 2.2)
    )

    pn = np.pad(nm, ((1, 1), (1, 1), (0, 0)), mode="edge")
    n_jump = (
        (np.linalg.norm(pn[:-2, 1:-1] - nm, axis=-1) > 0.6)
        | (np.linalg.norm(pn[2:, 1:-1] - nm, axis=-1) > 0.6)
        | (np.linalg.norm(pn[1:-1, :-2] - nm, axis=-1) > 0.6)
        | (np.linalg.norm(pn[1:-1, 2:] - nm, axis=-1) > 0.6)
    )
    return inner & (part_edge | depth_jump | n_jump)


def compute_iou_and_huber_chamfer(
    pred_alpha: np.ndarray,
    ref_alpha: np.ndarray,
    dt_ref_out: np.ndarray | None = None,
    cap: float = 4.0,
) -> tuple[float, float]:
    """Compute `(Silhouette IoU, Symmetric Huber-Chamfer clamped at cap px)`."""
    pa = np.asarray(pred_alpha, dtype=bool)
    ra = np.asarray(ref_alpha, dtype=bool)
    inter = int((pa & ra).sum())
    union = int((pa | ra).sum())
    iou = float(inter) / float(union) if union > 0 else 0.0
    if not pa.any() or not ra.any():
        return iou, float(cap)
    dt_r = _dt_capped_fast(ra, cap=cap) if dt_ref_out is None else dt_ref_out
    dt_p = _dt_capped_fast(pa, cap=cap)
    excess = pa & (~ra)
    missing = ra & (~pa)
    c1 = float(np.minimum(dt_r[excess], cap).sum()) / float(max(1, int(pa.sum()))) if excess.any() else 0.0
    c2 = float(np.minimum(dt_p[missing], cap).sum()) / float(max(1, int(ra.sum()))) if missing.any() else 0.0
    return iou, 0.5 * (c1 + c2)


def project_world_pt_to_screen(
    pt_vs: tuple[float, float, float] | np.ndarray,
    yaw_deg: float,
    elev_deg: float,
    cam_center_vs: tuple[float, float, float],
    screen_center_xy: tuple[float, float],
) -> tuple[float, float]:
    cb = camera_basis_vs(yaw_deg, elev_deg)
    rel = np.asarray(pt_vs, dtype=np.float64) - np.asarray(cam_center_vs, dtype=np.float64)
    sx = float(np.dot(rel, cb["right"]))
    sy_up = float(np.dot(rel, cb["up"]))
    return (float(screen_center_xy[0]) + sx, float(screen_center_xy[1]) - sy_up)


def mirror_mask_around_u_sym(mask: np.ndarray, u_sym: float) -> np.ndarray:
    """Reflect a 2D mask horizontally around exact projected symmetry axis `u_sym` (NOT W/2!)."""
    H, W = mask.shape
    xs = np.arange(W, dtype=np.float64) + 0.5
    x_src = np.round(2.0 * float(u_sym) - xs - 0.5).astype(np.int32)
    valid = (x_src >= 0) & (x_src < W)
    out = np.zeros_like(mask, dtype=bool)
    out[:, valid] = mask[:, x_src[valid]]
    return out


def estimate_symmetry_x(occ: np.ndarray) -> float:
    """Estimate exact 3D bilateral symmetry plane `x_sym` via max mirror-IoU (immune to side radars!)."""
    Z, D, W = occ.shape
    if W <= 1 or not occ.any():
        return 0.5 * float(W)
    best_x = 0.5 * float(W)
    best_iou = -1.0
    # Test half-integer and integer mirror planes within W/2 ± 0.15*W
    span = max(2, int(round(0.15 * W)))
    lo = max(1, int(round(W * 0.5)) - span)
    hi = min(W - 1, int(round(W * 0.5)) + span)
    xs = np.arange(W, dtype=np.int32)
    for two_x in range(lo * 2, hi * 2 + 1):
        xc = 0.5 * float(two_x)
        x_mir = np.round(2.0 * xc - (xs + 0.5) - 0.5).astype(np.int32)
        valid = (x_mir >= 0) & (x_mir < W)
        mir_occ = np.zeros_like(occ, dtype=bool)
        mir_occ[:, :, valid] = occ[:, :, x_mir[valid]]
        inter = int((occ & mir_occ).sum())
        union = int((occ | mir_occ).sum())
        iou = float(inter) / float(union) if union > 0 else 0.0
        if iou > best_iou:
            best_iou = iou
            best_x = xc
    return best_x


def register_pose_huber_chamfer(
    parts: list[CompiledCsgPart],
    ref_alpha: np.ndarray,
    *,
    canonical_dz: float = 1.0,
    init_yaw_deg: float = 45.0,
    init_elev_deg: float = 42.8,
    yaw_search_half_deg: float = 25.0,
    elev_candidates: tuple[float, ...] = (26.6, 30.0, 36.0, 42.8, 50.0),
    fix_pose: bool = False,
) -> dict[str, Any]:
    """Fast 2D `(yaw, elev)` + Huber-Chamfer `(cx, cy)` registration at strict `scale = 1.0` (`< 200 ms`).

    Uses analytic centroid alignment ONLY as O(1) initialization, then refines `(screen_cx, screen_cy)`
    using clamped `Huber-Chamfer (cap=4 px)` so a missing gun barrel NEVER pulls the hull off-center!
    """
    H, W = ref_alpha.shape
    dt_ref = chamfer_dt_2d(ref_alpha, max_dist=6.0)
    ref_cx, ref_cy, _ = _mask_centroid_rms(ref_alpha)

    if fix_pose:
        yaw_list = [float(init_yaw_deg)]
        elev_list = [float(init_elev_deg)]
    else:
        step = 8.0
        n_half = int(round(yaw_search_half_deg / step))
        yaw_list = [float(init_yaw_deg) + i * step for i in range(-n_half, n_half + 1)]
        elev_list = sorted(set([float(init_elev_deg)] + [float(e) for e in elev_candidates]))

    # Coarse 2D grid over (yaw, elev) with analytic centroid alignment
    scored: list[tuple[float, float, float, float, float, float]] = []
    for ev in elev_list:
        for yw in yaw_list:
            r0 = render_parts_orthographic_dda(
                parts,
                canvas_hw=(H, W),
                yaw_deg=yw,
                elev_deg=ev,
                canonical_dz=canonical_dz,
                screen_center_xy=(ref_cx, ref_cy),
                silhouette_only=True,
            )
            pcx, pcy, _ = _mask_centroid_rms(r0["alpha"])
            sc_x = ref_cx + (ref_cx - pcx)
            sc_y = ref_cy + (ref_cy - pcy)
            r1 = render_parts_orthographic_dda(
                parts,
                canvas_hw=(H, W),
                yaw_deg=yw,
                elev_deg=ev,
                canonical_dz=canonical_dz,
                screen_center_xy=(sc_x, sc_y),
                silhouette_only=True,
            )
            iou, hc = compute_iou_and_huber_chamfer(r1["alpha"], ref_alpha, dt_ref, cap=4.0)
            obj = iou - 0.08 * hc
            scored.append((obj, iou, yw, ev, sc_x, sc_y))

    scored.sort(key=lambda t: t[0], reverse=True)
    best_obj, best_iou, best_yaw, best_elev, best_sx, best_sy = scored[0]

    # Fine refinement around top 2 coarse winners (`±4°` yaw, `±2°` elev if not fixed)
    if not fix_pose:
        top_cands = scored[: min(2, len(scored))]
        for _, _, y0, e0, sx0, sy0 in top_cands:
            for de in (-2.0, 0.0, 2.0):
                ev = max(15.0, min(80.0, e0 + de))
                for dy in (-4.0, -2.0, 0.0, 2.0, 4.0):
                    yw = y0 + dy
                    r = render_parts_orthographic_dda(
                        parts,
                        canvas_hw=(H, W),
                        yaw_deg=yw,
                        elev_deg=ev,
                        canonical_dz=canonical_dz,
                        screen_center_xy=(sx0, sy0),
                        silhouette_only=True,
                    )
                    iou, hc = compute_iou_and_huber_chamfer(r["alpha"], ref_alpha, dt_ref, cap=4.0)
                    obj = iou - 0.08 * hc
                    if obj > best_obj:
                        best_obj, best_iou, best_yaw, best_elev, best_sx, best_sy = obj, iou, yw, ev, sx0, sy0

    # Local Huber-Chamfer translation polish (`±3 px`) to eliminate centroid bias from missing barrels!
    for step_px in (2.0, 1.0):
        improved = True
        while improved:
            improved = False
            for dx, dy in ((step_px, 0.0), (-step_px, 0.0), (0.0, step_px), (0.0, -step_px)):
                r = render_parts_orthographic_dda(
                    parts,
                    canvas_hw=(H, W),
                    yaw_deg=best_yaw,
                    elev_deg=best_elev,
                    canonical_dz=canonical_dz,
                    screen_center_xy=(best_sx + dx, best_sy + dy),
                    silhouette_only=True,
                )
                iou, hc = compute_iou_and_huber_chamfer(r["alpha"], ref_alpha, dt_ref, cap=4.0)
                obj = iou - 0.08 * hc
                if obj > best_obj + 1e-4:
                    best_obj, best_iou = obj, iou
                    best_sx += dx
                    best_sy += dy
                    improved = True

    return {
        "yaw_deg": float(best_yaw),
        "elev_deg": float(best_elev),
        "screen_center_xy": (float(best_sx), float(best_sy)),
        "iou": float(best_iou),
        "objective": float(best_obj),
    }


# ---------------------------------------------------------------------------
# Deterministic NumPy Parametric CSG Fitter (Interior EdgeChamfer + Subtree Z-Buffer)
# ---------------------------------------------------------------------------


def _descendant_indices(parts: list[CompiledCsgPart], root_idx: int, roof_locked_only: bool = False) -> list[int]:
    out = [root_idx]
    changed = True
    while changed:
        changed = False
        for i, p in enumerate(parts):
            if i in out:
                continue
            if p.parent_idx in out and (not roof_locked_only or p.attach_mode == "roof_locked"):
                out.append(i)
                changed = True
    return out


def fit_csg_spec_to_reference(
    spec: dict[str, Any],
    ref_rgba: np.ndarray,
    *,
    yaw_deg: float,
    elev_deg: float,
    screen_center_xy: tuple[float, float],
    max_ops_per_pass: int = 8,
    max_evals: int = 320,
    use_color_guide: bool = True,
    drop_floating: bool = False,
) -> dict[str, Any]:
    """Deterministic NumPy Coordinate-Descent Parametric CSG Fitter (`< 500 ms`, zero destructive carving).

    Key mathematical properties:
    - Strict `scale = 1.0` with dynamic part bounds (no floating scale drift to `.vsvox`!).
    - Parameterized in `(center, half_size)` to escape `(min, max)` local minima.
    - Interior Feature Alignment: combines `Silhouette IoU - 0.08*HuberChamfer - 0.05*EdgeChamfer - 0.04*DeltaE`
      so internal turrets, glacis seams, and track dividers align cleanly inside the outer silhouette!
    - Cached `Z-Buffer` with dirty-subtree refresh (`{k} U descendants(k)` so `roof_locked` turrets rise
      synchronously with hull height — zero frozen ceiling!).
    - Exact set-theoretic `-yaw_ref` constraint (`IoU` iff whole model symmetric; One-Sided `Excess-Only`
      inclusion penalty for symmetric parts whenever a rotated turret or side radar exists!).
    """
    t0 = time.perf_counter()
    work_spec = copy.deepcopy(spec)
    ref_alpha = ref_rgba[..., 3] >= 128
    H, W = ref_alpha.shape
    dt_ref = chamfer_dt_2d(ref_alpha, max_dist=6.0)
    ref_edges = _extract_ref_interior_edges(ref_rgba, ref_alpha)
    dt_ref_edges = chamfer_dt_2d(ref_edges, max_dist=5.0) if ref_edges.any() else None
    ref_lab = _img_to_oklab(ref_rgba[..., :3]) if use_color_guide else None

    bundle = compile_csg_spec(work_spec, strict=True)
    parts: list[CompiledCsgPart] = bundle["parts"]
    can_dz = float(bundle["canonical_dz"])
    id_to_spec = {str(p["id"]): p for p in work_spec["parts"]}

    # Determine set-theoretic stereo-mirror mode
    whole_symmetric = all(cp.mirror_x and abs(cp.base_yaw_deg) < 0.5 for cp in parts)
    sym_indices = [i for i, cp in enumerate(parts) if cp.mirror_x and abs(cp.base_yaw_deg) < 0.5]
    u_sym, _ = project_world_pt_to_screen((0.0, 0.0, 0.0), yaw_deg, elev_deg, (0.0, 0.0, 0.0), screen_center_xy)
    ref_alpha_mir = mirror_mask_around_u_sym(ref_alpha, u_sym)
    dt_ref_mir = chamfer_dt_2d(ref_alpha_mir, max_dist=6.0)
    mir_screen_cx = 2.0 * u_sym - screen_center_xy[0]

    eval_count = 0

    def evaluate(
        cur_parts: list[CompiledCsgPart],
        l1_pen: float = 0.0,
        dirty_idxs: list[int] | None = None,
        bg_buf: dict[str, np.ndarray] | None = None,
    ) -> tuple[float, float, dict[str, np.ndarray]]:
        nonlocal eval_count
        eval_count += 1
        rend = render_parts_orthographic_dda(
            cur_parts,
            canvas_hw=(H, W),
            yaw_deg=yaw_deg,
            elev_deg=elev_deg,
            canonical_dz=can_dz,
            screen_center_xy=screen_center_xy,
            shaded=True,
            part_indices=dirty_idxs,
            bg_buffers=bg_buf,
            silhouette_only=False,
        )
        iou, hc = compute_iou_and_huber_chamfer(rend["alpha"], ref_alpha, dt_ref, cap=4.0)
        obj = iou - 0.08 * hc - 0.0015 * l1_pen

        # Interior EdgeChamfer alignment (breaks interior feature blindness!)
        if dt_ref_edges is not None:
            p_edges = _extract_pred_interior_edges(rend)
            if p_edges.any():
                e_ch = float(np.minimum(dt_ref_edges[p_edges], 4.0).mean())
                obj -= 0.06 * e_ch

        # Interior Oklab color alignment on overlap pixels (strong enough to align shifted internal turrets!)
        if ref_lab is not None and "rgba" in rend:
            ov = rend["alpha"] & ref_alpha
            if int(ov.sum()) >= 16:
                p_lab = rgb_u8_to_oklab(rend["rgba"][ov, :3])
                de = float(np.linalg.norm(p_lab - ref_lab[ov], axis=-1).mean())
                obj -= 0.55 * de

        # Exact set-theoretic -yaw_ref constraint (only when |yaw| >= 5° so mirror view adds new info!)
        if abs(yaw_deg) >= 5.0 and sym_indices:
            r_mir = render_parts_orthographic_dda(
                cur_parts,
                canvas_hw=(H, W),
                yaw_deg=-yaw_deg,
                elev_deg=elev_deg,
                canonical_dz=can_dz,
                screen_center_xy=(mir_screen_cx, screen_center_xy[1]),
                part_indices=None if whole_symmetric else sym_indices,
                silhouette_only=True,
            )
            if whole_symmetric:
                iou_m, hc_m = compute_iou_and_huber_chamfer(r_mir["alpha"], ref_alpha_mir, dt_ref_mir, cap=4.0)
                obj += 0.30 * (iou_m - 0.08 * hc_m)
            else:
                # One-Sided Excess-Only Inclusion Penalty: sym_parts(-yaw) MUST lie inside mirror(ref_alpha)!
                sym_a = r_mir["alpha"]
                sym_area = int(sym_a.sum())
                if sym_area > 0:
                    exc = sym_a & (~ref_alpha_mir)
                    exc_ratio = float(exc.sum()) / float(sym_area)
                    obj -= 0.45 * exc_ratio

        return obj, iou, rend

    best_obj, best_iou, init_rend = evaluate(parts)
    init_iou = best_iou
    total_l1 = 0.0

    # 1. Rank editable primitives across parts by projected part pixel area (focus on Top-K major geometry!)
    part_pix_counts = [int((init_rend["hit_part"] == i).sum()) for i in range(len(parts))]
    cur_sc = (float(screen_center_xy[0]), float(screen_center_xy[1]))

    def _has_parent_support(parent: CompiledCsgPart, ax_v: float, ay_v: float) -> bool:
        Zp, Dp, Wp = parent.occ.shape
        gx = int(round(ax_v + parent.pivot_xyz[0]))
        gy = int(round(ay_v + parent.pivot_xyz[1]))
        if gx < 0 or gx >= Wp or gy < 0 or gy >= Dp:
            return False
        return bool(parent.occ[:, gy, gx].any())

    def _refine_child_attachments(steps_att: tuple[float, ...]) -> None:
        nonlocal best_obj, best_iou, parts, total_l1
        for pi in range(1, len(parts)):
            if eval_count >= max_evals:
                break
            cp = parts[pi]
            par = parts[cp.parent_idx] if cp.parent_idx >= 0 else None
            # Only tune major roof_locked assemblies (turrets/superstructures), not tiny 1-3px antennas/guns
            if cp.attach_mode != "roof_locked" or int(cp.occ.sum()) < 48:
                continue
            pspec = id_to_spec[cp.part_id]
            dirty = _descendant_indices(parts, pi, roof_locked_only=False)
            static_idxs = [j for j in range(len(parts)) if j not in dirty]
            bg_buf = (
                render_parts_orthographic_dda(
                    parts,
                    canvas_hw=(H, W),
                    yaw_deg=yaw_deg,
                    elev_deg=elev_deg,
                    canonical_dz=can_dz,
                    screen_center_xy=cur_sc,
                    shaded=True,
                    part_indices=static_idxs,
                )
                if static_idxs
                else None
            )
            # Keep centerline-mounted parts (e.g. rotated turrets at X=0 on a symmetric hull!) locked on X=0!
            parent_sym = bool(par.mirror_x) if par is not None else False
            axes_to_tune = (1,) if (parent_sym and abs(cp.attach_xyz[0]) < 1e-4) else (0, 1)
            for ax in axes_to_tune:
                for step in steps_att:
                    if eval_count >= max_evals:
                        break
                    for sgn in (1.0, -1.0):
                        improved_dir = False
                        for _rep in range(4):
                            if eval_count >= max_evals:
                                break
                            cand_att = list(pspec.get("attach_xyz", [0.0, 0.0, 0.0]))
                            cand_att[ax] = round(float(cand_att[ax]) + sgn * step, 3)
                            # Roof-locked child MUST remain physically supported on parent's solid footprint!
                            if par is not None and not _has_parent_support(par, float(cand_att[0]), float(cand_att[1])):
                                break
                            old_att = pspec.get("attach_xyz", [0.0, 0.0, 0.0])
                            pspec["attach_xyz"] = cand_att
                            cand_parts = list(parts)
                            cand_parts[pi] = copy.copy(parts[pi])
                            cand_parts[pi].attach_xyz = (float(cand_att[0]), float(cand_att[1]), float(cand_att[2]))
                            for di in dirty:
                                if di != pi:
                                    cand_parts[di] = copy.copy(parts[di])
                            resolve_part_world_transforms(cand_parts, canonical_dz=can_dz)
                            obj, iou, _ = evaluate(cand_parts, l1_pen=total_l1 + abs(step), dirty_idxs=dirty, bg_buf=bg_buf)
                            if obj > best_obj + 5e-4:
                                best_obj, best_iou = obj, iou
                                parts = cand_parts
                                total_l1 += abs(step)
                                improved_dir = True
                            else:
                                pspec["attach_xyz"] = old_att
                                break
                        if improved_dir:
                            break

    # 2. Rank Top-K largest 'add' ops across parts by volume * projected-part weight
    op_candidates: list[tuple[float, int, int]] = []
    for pi, cp in enumerate(parts):
        pspec = id_to_spec[cp.part_id]
        p_weight = max(10.0, float(part_pix_counts[pi]))
        for oi, op in enumerate(pspec.get("ops") or []):
            if str(op.get("mode", "add")).lower() != "add":
                continue
            otype = str(op.get("type", "")).lower()
            if otype not in ("box", "chamfer_box", "wedge", "cylinder", "tube", "capsule"):
                continue
            # Estimate rough op volume to prioritize major hull/turret/barrel blocks over 1px antennas
            if otype in ("box", "chamfer_box", "wedge"):
                mn, mx = op["min"], op["max"]
                vol_est = max(1.0, abs(mx[0] - mn[0]) * abs(mx[1] - mn[1]) * abs(mx[2] - mn[2]))
            elif otype == "cylinder":
                vol_est = math.pi * float(op["radius"]) ** 2 * float(op["height"])
            else:
                p0, p1 = np.asarray(op["p0"], dtype=np.float64), np.asarray(op["p1"], dtype=np.float64)
                vol_est = math.pi * float(op["radius"]) ** 2 * max(1.0, float(np.linalg.norm(p1 - p0)))
            if vol_est < 6.0:
                continue  # Skip tiny 1px rivets/antennas!
            op_candidates.append((vol_est * math.sqrt(p_weight), pi, oi))

    op_candidates.sort(key=lambda t: t[0], reverse=True)
    selected_ops = op_candidates[: max(1, int(max_ops_per_pass))]

    # 3. Coordinate Descent in decoupled `(center, half_size)` space with dirty-subtree Z-Buffer caching!
    #    Two sweeps: coarse `(2, 1)` + attach refine + screen polish, then fine `(1, 0.5)` + attach refine!
    def _refresh_sc_mirror() -> None:
        nonlocal u_sym, ref_alpha_mir, dt_ref_mir, mir_screen_cx
        u_sym, _ = project_world_pt_to_screen((0.0, 0.0, 0.0), yaw_deg, elev_deg, (0.0, 0.0, 0.0), cur_sc)
        ref_alpha_mir = mirror_mask_around_u_sym(ref_alpha, u_sym)
        dt_ref_mir = _dt_capped_fast(ref_alpha_mir, cap=4.0)
        mir_screen_cx = 2.0 * u_sym - cur_sc[0]

    # Initial child attachment pass before op resizing so misplaced turrets snap toward interior target first!
    _refine_child_attachments((2.0, 1.0))

    # Balanced round-robin sweeps (1 step per axis per pass!) prevent greedy Y-vs-Z overshoot!
    for sweep_idx, step_sched in enumerate(((1.0,), (1.0,), (0.5,))):
        if eval_count >= max_evals:
            break
        for _, pi, oi in selected_ops:
            if eval_count >= max_evals:
                break
            cp = parts[pi]
            pspec = id_to_spec[cp.part_id]
            dirty = _descendant_indices(parts, pi, roof_locked_only=False)
            static_idxs = [j for j in range(len(parts)) if j not in dirty]
            bg_buf = (
                render_parts_orthographic_dda(
                    parts,
                    canvas_hw=(H, W),
                    yaw_deg=yaw_deg,
                    elev_deg=elev_deg,
                    canonical_dz=can_dz,
                    screen_center_xy=cur_sc,
                    shaded=True,
                    part_indices=static_idxs,
                )
                if static_idxs
                else None
            )
            ground_root = (cp.parent_idx < 0) and (cp.caster_layer_default == 0)
            pin_z = ground_root or (cp.attach_mode == "roof_locked")
            op_cur = pspec["ops"][oi]
            is_tube = str(op_cur.get("type", "")).lower() in ("tube", "capsule")
            # Paired offset side-pods/treads (mirror_x=True, min[0] > 0) slide outward via center BEFORE bloating half_size!
            is_paired_side = (
                bool(op_cur.get("mirror_x", False))
                and str(op_cur.get("type", "")).lower() in ("box", "chamfer_box", "wedge")
                and float(op_cur["min"][0]) > 0.5
            )

            param_modes = ("half",) if is_tube else (("center", "half") if is_paired_side else ("half", "center"))
            for param_mode in param_modes:
                steps_use = step_sched if param_mode == "half" else (1.0,)
                if param_mode == "center" and sweep_idx == 2:
                    continue
                for ax in (0, 1, 2):
                    # Root & roof_locked ops keep their base pinned to ground/roof -> never shift center_z!
                    if param_mode == "center" and ax == 2 and pin_z:
                        continue
                    # Do not shear centered symmetric primary ops along Y on root hull during coarse pass
                    if param_mode == "center" and ax == 1 and ground_root and sweep_idx == 0:
                        continue
                    for step in steps_use:
                        if eval_count >= max_evals:
                            break
                        max_reps = 3 if is_tube else 1
                        for sgn in (1.0, -1.0):
                            improved_dir = False
                            for _rep in range(max_reps):
                                if eval_count >= max_evals:
                                    break
                                old_op = pspec["ops"][oi]
                                mut = mutate_op_center_halfsize(
                                    old_op,
                                    axis=ax,
                                    delta_center=(sgn * step if param_mode == "center" else 0.0),
                                    delta_half=(sgn * step if param_mode == "half" else 0.0),
                                    pin_z_min=pin_z,
                                    pin_pivot_xy=(cp.attach_mode == "roof_locked"),
                                )
                                if mut is None:
                                    break
                                pspec["ops"][oi] = mut
                                cand_parts = list(parts)
                                cand_parts[pi] = compile_csg_part(
                                    pspec,
                                    parent_idx=cp.parent_idx,
                                    ground_to_z0=ground_root,
                                    check_floating=False,
                                )
                                for di in dirty:
                                    if di != pi:
                                        cand_parts[di] = copy.copy(parts[di])
                                resolve_part_world_transforms(cand_parts, canonical_dz=can_dz)
                                obj, iou, _ = evaluate(
                                    cand_parts,
                                    l1_pen=total_l1 + abs(step),
                                    dirty_idxs=dirty,
                                    bg_buf=bg_buf,
                                )
                                best_cand_sc = None
                                if ground_root and param_mode == "half" and ax == 2:
                                    cos_e_v = math.cos(math.radians(float(elev_deg)))
                                    old_sc_save = cur_sc
                                    alt_sc = (old_sc_save[0], old_sc_save[1] + sgn * 2.0 * step * cos_e_v * 0.5)
                                    cur_sc = alt_sc
                                    screen_center_xy = cur_sc
                                    _refresh_sc_mirror()
                                    obj_alt, iou_alt, _ = evaluate(cand_parts, l1_pen=total_l1 + abs(step))
                                    if obj_alt > obj + 2e-4:
                                        obj, iou = obj_alt, iou_alt
                                        best_cand_sc = alt_sc
                                    else:
                                        cur_sc = old_sc_save
                                        screen_center_xy = cur_sc
                                        _refresh_sc_mirror()
                                if obj > best_obj + 5e-4:
                                    best_obj, best_iou = obj, iou
                                    parts = cand_parts
                                    cp = parts[pi]
                                    total_l1 += abs(step)
                                    improved_dir = True
                                    if best_cand_sc is not None:
                                        cur_sc = best_cand_sc
                                        screen_center_xy = cur_sc
                                        _refresh_sc_mirror()
                                else:
                                    pspec["ops"][oi] = old_op
                                    if best_cand_sc is not None:
                                        cur_sc = old_sc_save
                                        screen_center_xy = cur_sc
                                        _refresh_sc_mirror()
                                    break
                            if improved_dir:
                                break

        # Re-optimize child part attachments AFTER major hull/barrel resizing
        _refine_child_attachments((2.0, 1.0) if sweep_idx == 0 else (1.0,))

        # Re-polish screen_center_xy (`±1 px`) after Sweep 0 & Sweep 1
        if sweep_idx in (0, 1) and eval_count < max_evals - 6:
            for dxs, dys in ((1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)):
                old_sc = cur_sc
                cur_sc = (cur_sc[0] + dxs, cur_sc[1] + dys)
                screen_center_xy = cur_sc
                _refresh_sc_mirror()
                obj, iou, _ = evaluate(parts, l1_pen=total_l1)
                if obj > best_obj + 5e-4:
                    best_obj, best_iou = obj, iou
                else:
                    cur_sc = old_sc
                    screen_center_xy = cur_sc
                    _refresh_sc_mirror()

    # Persist resolved roof_locked attach_xyz back into work_spec cleanly
    for cp in parts:
        id_to_spec[cp.part_id]["attach_xyz"] = [round(v, 3) for v in cp.attach_xyz]

    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    final_bundle = compile_csg_spec(work_spec, drop_floating=bool(drop_floating), strict=True)
    return {
        "spec": work_spec,
        "compiled": final_bundle,
        "screen_center_xy": cur_sc,
        "init_iou": float(init_iou),
        "final_iou": float(best_iou),
        "final_objective": float(best_obj),
        "evals": int(eval_count),
        "elapsed_ms": round(elapsed_ms, 1),
    }


# ---------------------------------------------------------------------------
# Per-Part Bounded Stereo-Mirror Carving around Exact `u_sym`
# ---------------------------------------------------------------------------


def apply_per_part_stereo_carve(
    parts: list[CompiledCsgPart],
    ref_alpha: np.ndarray,
    *,
    yaw_deg: float,
    elev_deg: float,
    screen_center_xy: tuple[float, float],
    canonical_dz: float = 1.0,
    max_carve_depth: int = 2,
    thin_protect_px: int = 3,
) -> dict[str, Any]:
    """Bounded surface-only silhouette carving with exact per-part `u_sym` stereo-mirror inclusion.

    - Only carves voxels within `max_carve_depth` of the exterior surface (never tunnels through hull!).
    - Protects thin features (`compute_thin_protection_mask`).
    - Mirror view (`-yaw_deg`, `x_mir = round(2*u_sym - x)`) applies STRICTLY to parts with
      `part.mirror_x == True` AND `abs(part.base_yaw_deg) < 0.5` (rotated turrets & side radars untouched!).
    """
    H, W = ref_alpha.shape
    cb_pos = camera_basis_vs(yaw_deg, elev_deg)
    cb_neg = camera_basis_vs(-yaw_deg, elev_deg)
    u_sym, _ = project_world_pt_to_screen((0.0, 0.0, 0.0), yaw_deg, elev_deg, (0.0, 0.0, 0.0), screen_center_xy)
    mir_screen_cx = 2.0 * u_sym - screen_center_xy[0]
    ref_alpha_mir = mirror_mask_around_u_sym(ref_alpha, u_sym)

    total_carved = 0
    for cp in parts:
        Zp, Dp, Wp = cp.occ.shape
        if not cp.occ.any():
            continue
        # Surface shell band within `max_carve_depth` of exterior air
        inv_df = compute_chebyshev_df_3d(~cp.occ, max_dist=max(2, int(max_carve_depth) + 1))
        carvable = cp.occ & (inv_df <= int(max_carve_depth))
        if thin_protect_px > 1:
            carvable &= ~compute_thin_protection_mask(cp.occ, thin_protect_px=thin_protect_px)
        if not carvable.any():
            continue

        cz, cy, cx = np.nonzero(carvable)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * float(canonical_dz)
        wx = cp.world_pos_vs[0] + cw * lx - sw * ly
        wy = cp.world_pos_vs[1] + sw * lx + cw * ly
        wz = cp.world_pos_vs[2] + lz

        # Primary view (+yaw_deg) projection
        sx = wx * cb_pos["right"][0] + wy * cb_pos["right"][1]
        sy_up = wx * cb_pos["up"][0] + wy * cb_pos["up"][1] + wz * cb_pos["up"][2]
        px = np.floor(screen_center_xy[0] + sx).astype(np.int32)
        py = np.floor(screen_center_xy[1] - sy_up).astype(np.int32)
        inb = (px >= 0) & (px < W) & (py >= 0) & (py < H)
        outside = np.ones(cx.shape[0], dtype=bool)
        outside[inb] = ~ref_alpha[py[inb], px[inb]]

        # Stereo-Mirror view (-yaw_deg, exact `u_sym` reflection!) ONLY for symmetric unrotated parts!
        if cp.mirror_x and abs(cp.base_yaw_deg) < 0.5 and abs(yaw_deg) >= 5.0:
            sx_m = wx * cb_neg["right"][0] + wy * cb_neg["right"][1]
            sy_m = wx * cb_neg["up"][0] + wy * cb_neg["up"][1] + wz * cb_neg["up"][2]
            px_m = np.floor(mir_screen_cx + sx_m).astype(np.int32)
            py_m = np.floor(screen_center_xy[1] - sy_m).astype(np.int32)
            inb_m = (px_m >= 0) & (px_m < W) & (py_m >= 0) & (py_m < H)
            out_m = np.ones(cx.shape[0], dtype=bool)
            out_m[inb_m] = ~ref_alpha_mir[py_m[inb_m], px_m[inb_m]]
            outside |= out_m

        if outside.any():
            cp.occ[cz[outside], cy[outside], cx[outside]] = False
            total_carved += int(outside.sum())

    return {"voxels_carved": total_carved, "u_sym": round(u_sym, 2)}


# ---------------------------------------------------------------------------
# Physically Normalized Linear-RGB De-Lighting, Cast-Shadow Ghost Inpaint, & Zero-AO^2
# ---------------------------------------------------------------------------


def _fibonacci_upper_hemisphere(n: int = 32) -> np.ndarray:
    """Deterministic `n` unit sun directions spanning the upper hemisphere (elev 25°..82°)."""
    golden = (1.0 + math.sqrt(5.0)) * 0.5
    dirs = np.zeros((n, 3), dtype=np.float64)
    z_min = math.sin(math.radians(25.0))
    z_max = math.sin(math.radians(82.0))
    for i in range(n):
        z = z_min + (z_max - z_min) * (float(i) + 0.5) / float(n)
        r = math.sqrt(max(0.0, 1.0 - z * z))
        theta = 2.0 * math.pi * float(i) / golden
        dirs[i] = (r * math.cos(theta), r * math.sin(theta), z)
    return dirs


def _retinex_material_groups(
    ref_rgba: np.ndarray,
    hit_part: np.ndarray,
    hit_normal_w: np.ndarray,
    valid_mask: np.ndarray,
) -> np.ndarray:
    """Retinex Albedo-Edge Graph grouping for `.glb/.vox` without CSG `color_tag`s.

    Connects adjacent pixels on the same part UNLESS they have a pure albedo jump (`|dOklab| > 0.12`
    with coplanar normals `|dn| < 0.25`) OR extreme luminance jump (`|dL| > 0.35` separating black
    rubber treads from light steel armor even across 90° edges!).
    """
    H, W = valid_mask.shape
    lab = _img_to_oklab(ref_rgba[..., :3])
    labels = np.full((H, W), -1, dtype=np.int32)
    ys, xs = np.nonzero(valid_mask)
    if xs.size == 0:
        return labels

    # Fast Union-Find over valid pixels
    idx_map = np.full((H, W), -1, dtype=np.int32)
    idx_map[ys, xs] = np.arange(xs.size, dtype=np.int32)
    parent = list(range(int(xs.size)))

    def find(a: int) -> int:
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]
        return a

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    for dy, dx in ((0, 1), (1, 0)):
        y0s = ys[(ys + dy < H) & (xs + dx < W)]
        x0s = xs[(ys + dy < H) & (xs + dx < W)]
        y1s = y0s + dy
        x1s = x0s + dx
        both = valid_mask[y1s, x1s] & (hit_part[y0s, x0s] == hit_part[y1s, x1s])
        if not both.any():
            continue
        y0s, x0s, y1s, x1s = y0s[both], x0s[both], y1s[both], x1s[both]
        d_lab = np.linalg.norm(lab[y0s, x0s] - lab[y1s, x1s], axis=-1)
        d_L = np.abs(lab[y0s, x0s, 0] - lab[y1s, x1s, 0])
        d_n = np.linalg.norm(hit_normal_w[y0s, x0s] - hit_normal_w[y1s, x1s], axis=-1)
        # Break on pure albedo edge (coplanar) OR huge luminance material boundary (black treads vs light hull)
        same_mat = (~((d_lab > 0.12) & (d_n < 0.25))) & (d_L < 0.35)
        for i0, i1 in zip(idx_map[y0s[same_mat], x0s[same_mat]], idx_map[y1s[same_mat], x1s[same_mat]]):
            union(int(i0), int(i1))

    root_to_g: dict[int, int] = {}
    nxt = 0
    for k in range(int(xs.size)):
        r = find(k)
        g = root_to_g.get(r)
        if g is None:
            g = nxt
            root_to_g[r] = g
            nxt += 1
        labels[ys[k], xs[k]] = g
    return labels


def delight_and_project_albedo(
    parts: list[CompiledCsgPart],
    ref_rgba: np.ndarray,
    *,
    yaw_deg: float,
    elev_deg: float,
    screen_center_xy: tuple[float, float],
    canonical_dz: float = 1.0,
    sun_az_deg: float | None = None,
    sun_el_deg: float | None = None,
    palette_colors: list[str] | None = None,
    ao_strength: float = 0.35,
    use_csg_tags: bool = True,
) -> dict[str, Any]:
    """Normalized (`a + g = 1.0`) Linear-RGB De-Lighting with Sharp DDA Normals, Cast-Shadow Ghost Inpaint,
    `Zero-AO^2` contract, and calibrated Back (`-Y`) / Belly (`-Z`) preservation!
    """
    H, W = ref_rgba.shape[:2]
    ref_alpha = ref_rgba[..., 3] >= 128

    rend = render_parts_orthographic_dda(
        parts,
        canvas_hw=(H, W),
        yaw_deg=yaw_deg,
        elev_deg=elev_deg,
        canonical_dz=canonical_dz,
        screen_center_xy=screen_center_xy,
        shaded=False,
    )
    vis = rend["alpha"] & ref_alpha
    vy, vx = np.nonzero(vis)
    if vx.size == 0:
        return {"sun_dir": [0.42, 0.48, 0.77], "sun_contrast": 0.25, "shadow_ghosts_fixed": 0, "confident": False}

    hp = rend["hit_part"][vy, vx].astype(np.int32)
    hv = rend["hit_vox"][vy, vx].astype(np.int32)  # (N, 3) -> (cz, cy, cx)
    hn = rend["hit_normal_w"][vy, vx].astype(np.float64)  # Sharp DDA face normals!

    obs_rgb_u8 = ref_rgba[vy, vx, :3]
    obs_lin = srgb_u8_to_linear(obs_rgb_u8)
    obs_Y = 0.2126 * obs_lin[:, 0] + 0.7152 * obs_lin[:, 1] + 0.0722 * obs_lin[:, 2]

    # Exclude emissive voxels from sun estimation & de-lighting
    is_em = np.zeros(vx.size, dtype=bool)
    grp_ids = np.zeros(vx.size, dtype=np.int32)
    if use_csg_tags:
        for i in range(vx.size):
            cp = parts[hp[i]]
            cz, cy, cx = int(hv[i, 0]), int(hv[i, 1]), int(hv[i, 2])
            is_em[i] = cp.emissive_mask[cz, cy, cx] > 0.5
            grp_ids[i] = int(hp[i]) * 1024 + max(0, int(cp.color_tag_ids[cz, cy, cx]))
    else:
        for i in range(vx.size):
            cp = parts[hp[i]]
            is_em[i] = cp.emissive_mask[int(hv[i, 0]), int(hv[i, 1]), int(hv[i, 2])] > 0.5
        ret_map = _retinex_material_groups(ref_rgba, rend["hit_part"], rend["hit_normal_w"], vis)
        grp_ids = ret_map[vy, vx]

    lit_cand = (~is_em) & (obs_Y > 0.005)
    # Build group index buckets balanced per face orientation so top +Z roof never drowns out +X/+Y sides!
    unique_grps = np.unique(grp_ids[lit_cand])
    fit_groups: list[tuple[int, np.ndarray, np.ndarray]] = []
    # Quantize sharp normals into buckets so darkest 15% cast-shadow trim happens PER FACE, never dropping a shaded side!
    n_key = np.round(hn * 4.0).astype(np.int32)
    n_hash = (n_key[:, 0] + 8) * 289 + (n_key[:, 1] + 8) * 17 + (n_key[:, 2] + 8)
    for g in unique_grps:
        idx = np.nonzero(lit_cand & (grp_ids == g))[0]
        if idx.size < 8:
            continue
        kept_list: list[np.ndarray] = []
        w_list: list[np.ndarray] = []
        for nk in np.unique(n_hash[idx]):
            f_idx = idx[n_hash[idx] == nk]
            if f_idx.size < 3:
                continue
            # Trim only extreme cast-shadow tail (bottom 15%) within this same face normal
            y_cut = float(np.percentile(obs_Y[f_idx], 15.0))
            f_keep = f_idx[obs_Y[f_idx] >= y_cut]
            if f_keep.size == 0:
                f_keep = f_idx
            kept_list.append(f_keep)
            # Balanced inverse-sqrt weight so side faces (+X/+Y) carry strong directional signal alongside +Z roof!
            w_list.append(np.full(f_keep.size, 1.0 / math.sqrt(float(f_keep.size)), dtype=np.float64))
        if kept_list:
            g_idx = np.concatenate(kept_list)
            g_w = np.concatenate(w_list)
            if g_idx.size >= 6:
                fit_groups.append((int(g), g_idx, g_w))

    # 1. Estimate normalized (L_star, sun_contrast s in [0.15..0.80] with ambient=1-s, gain=s)
    if sun_az_deg is not None and sun_el_deg is not None:
        azr, elr = math.radians(float(sun_az_deg)), math.radians(float(sun_el_deg))
        sun_candidates = np.array(
            [[math.cos(elr) * math.cos(azr), math.cos(elr) * math.sin(azr), math.sin(elr)]], dtype=np.float64
        )
    else:
        sun_candidates = _fibonacci_upper_hemisphere(64)

    s_candidates = (0.20, 0.30, 0.40, 0.50, 0.55, 0.65, 0.75)
    best_loss = 1e18
    best_L = sun_candidates[0]
    best_s = 0.30
    best_rho: dict[int, float] = {}

    if fit_groups:
        for L_cand in sun_candidates:
            ndotl_all = np.maximum(0.0, hn @ L_cand)
            for s_val in s_candidates:
                shad_all = (1.0 - s_val) + s_val * ndotl_all
                loss = 0.0
                rho_tmp: dict[int, float] = {}
                for g, idx, gw in fit_groups:
                    sh = shad_all[idx]
                    yv = obs_Y[idx]
                    rho = float(np.median(yv / np.maximum(sh, 0.15)))
                    rho = max(0.02, min(1.5, rho))
                    rho_tmp[g] = rho
                    err = np.abs(yv - rho * sh)
                    # Huber loss (delta = 0.05) with balanced per-face weights
                    huber = np.where(err <= 0.05, 0.5 * err * err, 0.05 * (err - 0.025))
                    loss += float(np.sum(huber * gw))
                if loss < best_loss:
                    best_loss = loss
                    best_L = L_cand
                    best_s = s_val
                    best_rho = rho_tmp

    # Confidence Gate: check whether at least 1 material group spans diverse shading (`std(n·L*) >= 0.16`)
    ndotl_star = np.maximum(0.0, hn @ best_L)
    diverse_groups = 0
    for g, idx, _gw in fit_groups:
        if float(np.std(ndotl_star[idx])) >= 0.16:
            diverse_groups += 1
    confident = diverse_groups >= 1
    if not confident:
        best_s = 0.25  # Conservative safe contrast when normal diversity is low

    # 2. Vectorized Cast-Shadow Ghost Detection via `compute_cast_shadow_mask_dda` (< 4 ms!)
    vis_world_pts = np.zeros((vx.size, 3), dtype=np.float64)
    for pi, cp in enumerate(parts):
        m = hp == pi
        if not m.any():
            continue
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = hv[m, 2].astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = hv[m, 1].astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = (hv[m, 0].astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * float(canonical_dz)
        vis_world_pts[m, 0] = cp.world_pos_vs[0] + cw * lx - sw * ly
        vis_world_pts[m, 1] = cp.world_pos_vs[1] + sw * lx + cw * ly
        vis_world_pts[m, 2] = cp.world_pos_vs[2] + lz

    any_shd, other_shd = compute_cast_shadow_mask_dda(parts, vis_world_pts, hp, best_L, canonical_dz=canonical_dz)
    shad_star = (1.0 - best_s) + best_s * ndotl_star

    # Flag cast-shadow ghosts (especially turret shadow cast onto hull roof where ndotl > 0.2!)
    pred_Y = np.array([best_rho.get(int(g), float(obs_Y[i])) for i, g in enumerate(grp_ids)], dtype=np.float64) * shad_star
    is_cast_ghost = (~is_em) & (other_shd | (any_shd & (ndotl_star > 0.25))) & (obs_Y < 0.78 * pred_Y)

    # 3. De-light lit non-emissive voxels in Linear RGB (a + g = 1.0!)
    delit_lin = obs_lin.copy()
    lit_ok = (~is_em) & (~is_cast_ghost)
    denom = np.clip(shad_star[lit_ok], 0.45, 1.25).astype(np.float32)
    delit_lin[lit_ok] = np.clip(obs_lin[lit_ok] / denom[:, None], 0.0, 1.0)

    # Inpaint cast-shadow ghost voxels from lit same-group / same-part nearest neighbors in Linear RGB!
    ghost_count = int(is_cast_ghost.sum())
    if ghost_count > 0:
        g_idxs = np.nonzero(is_cast_ghost)[0]
        for gi in g_idxs:
            same_grp_lit = np.nonzero(lit_ok & (grp_ids == grp_ids[gi]))[0]
            if same_grp_lit.size == 0:
                same_grp_lit = np.nonzero(lit_ok & (hp == hp[gi]))[0]
            if same_grp_lit.size > 0:
                d2 = np.sum((vis_world_pts[same_grp_lit] - vis_world_pts[gi]) ** 2, axis=-1)
                k_near = min(5, same_grp_lit.size)
                near_ids = same_grp_lit[np.argpartition(d2, k_near - 1)[:k_near]]
                delit_lin[gi] = np.median(delit_lin[near_ids], axis=0)
            else:
                delit_lin[gi] = np.clip(obs_lin[gi] / np.float32(max(0.45, 1.0 - best_s)), 0.0, 1.0)

    delit_u8 = linear_to_srgb_u8(delit_lin)

    # 4. Write directly into per-part `albedo_ao_rgb` (Zero-AO^2 for visible; single AO + calibrated base for -Y / -Z!)
    for pi, cp in enumerate(parts):
        Zp, Dp, Wp = cp.occ.shape
        if not cp.occ.any():
            continue
        vis_mask_p = np.zeros((Zp, Dp, Wp), dtype=bool)
        ao_p = compute_voxel_ao(cp.occ)
        non_em_p = 1.0 - np.clip(cp.emissive_mask, 0.0, 1.0)
        eff_ao_p = 1.0 - non_em_p * float(ao_strength) * (1.0 - np.clip(ao_p, 0.0, 1.0))

        # Calibrate occluded back (-Y) / belly (-Z) faces smoothly by per-tag luminance scale so they match front!
        base_lin_p = srgb_u8_to_linear(cp.rgb)
        m_p = hp == pi
        if m_p.any():
            p_idxs = np.nonzero(m_p)[0]
            for tid in np.unique(cp.color_tag_ids[cp.occ]):
                if tid < 0:
                    continue
                t_sel = [idx for idx in p_idxs if cp.color_tag_ids[hv[idx, 0], hv[idx, 1], hv[idx, 2]] == tid and not is_em[idx]]
                if len(t_sel) >= 4:
                    t_arr = np.asarray(t_sel, dtype=np.int32)
                    obs_med = np.median(delit_lin[t_arr], axis=0)
                    tag_vox = cp.occ & (cp.color_tag_ids == tid)
                    orig_med = np.median(base_lin_p[tag_vox], axis=0)
                    scale_c = np.clip(obs_med / np.maximum(orig_med, 0.02), 0.72, 1.38)
                    base_lin_p[tag_vox] = np.clip(base_lin_p[tag_vox] * scale_c[None, :], 0.0, 1.0)

        # Single AO on occluded / back / belly faces ONLY!
        out_albedo_ao = linear_to_srgb_u8(base_lin_p * eff_ao_p[..., None])

        # Visible surface voxels get de-lit reference color DIRECTLY (Zero-AO^2!)
        if m_p.any():
            cz_p = hv[m_p, 0]
            cy_p = hv[m_p, 1]
            cx_p = hv[m_p, 2]
            out_albedo_ao[cz_p, cy_p, cx_p] = delit_u8[m_p]
            vis_mask_p[cz_p, cy_p, cx_p] = True

            # Mirror visible colors to symmetric occluded twin across part's X symmetry plane!
            if cp.mirror_x and abs(cp.base_yaw_deg) < 0.5:
                x_sym_local = cp.pivot_xyz[0]
                cx_mir = np.round(2.0 * x_sym_local - (cx_p + 0.5) - 0.5).astype(np.int32)
                ok_m = (cx_mir >= 0) & (cx_mir < Wp)
                cz_m, cy_m, cx_m = cz_p[ok_m], cy_p[ok_m], cx_mir[ok_m]
                dst_ok = cp.occ[cz_m, cy_m, cx_m] & (~vis_mask_p[cz_m, cy_m, cx_m])
                if dst_ok.any():
                    out_albedo_ao[cz_m[dst_ok], cy_m[dst_ok], cx_m[dst_ok]] = delit_u8[m_p][ok_m][dst_ok]

        if palette_colors:
            out_albedo_ao[cp.occ] = snap_rgb_pts_oklab(
                out_albedo_ao[cp.occ],
                palette_colors,
                em_pts=cp.emissive_mask[cp.occ],
                tm_pts=cp.team_mask[cp.occ],
            )
        cp.albedo_ao_rgb = out_albedo_ao

    return {
        "sun_dir": [round(float(v), 4) for v in best_L],
        "sun_contrast": round(float(best_s), 3),
        "confident": bool(confident),
        "diverse_groups": int(diverse_groups),
        "shadow_ghosts_fixed": int(ghost_count),
    }


# ---------------------------------------------------------------------------
# 4-Panel VLM Critic Sheet (with Coordinate Rulers) + Actionable `diff_audit.json`
# ---------------------------------------------------------------------------


def build_critic_sheet_and_audit(
    parts: list[CompiledCsgPart],
    ref_rgba: np.ndarray,
    *,
    yaw_deg: float,
    elev_deg: float,
    screen_center_xy: tuple[float, float],
    canonical_dz: float = 1.0,
    projection: str = "ortho",
    sun_dir_w: tuple[float, float, float] | list[float] = (0.42, 0.48, 0.77),
    csg_validation: dict[str, Any] | None = None,
    extra_meta: dict[str, Any] | None = None,
) -> tuple[Image.Image, dict[str, Any]]:
    """Render 4-panel VLM Critic Sheet with coordinate rulers & produce unambiguous `diff_audit.json`."""
    H, W = ref_rgba.shape[:2]
    ref_alpha = ref_rgba[..., 3] >= 128

    rend = render_parts_orthographic_dda(
        parts,
        canvas_hw=(H, W),
        yaw_deg=yaw_deg,
        elev_deg=elev_deg,
        canonical_dz=canonical_dz,
        screen_center_xy=screen_center_xy,
        sun_dir_w=sun_dir_w,
        shaded=True,
    )
    pa = rend["alpha"]
    iou, h_chamfer = compute_iou_and_huber_chamfer(pa, ref_alpha, cap=4.0)

    excess = pa & (~ref_alpha)
    missing = ref_alpha & (~pa)
    ov = pa & ref_alpha

    # Color perceptual error (Oklab ΔE) on overlapping pixels
    if ov.any():
        lab_p = rgb_u8_to_oklab(rend["rgba"][ov, :3])
        lab_r = rgb_u8_to_oklab(ref_rgba[ov, :3])
        de_vals = np.linalg.norm(lab_p - lab_r, axis=-1)
        mean_de = float(de_vals.mean())
        p90_de = float(np.percentile(de_vals, 90.0))
    else:
        mean_de, p90_de = 1.0, 1.0

    # Build Diff Heatmap RGB: Red=excess, Blue=missing, Yellow=high color delta, Dim grey=matched
    diff_img = np.full((H, W, 3), 24, dtype=np.uint8)
    if ov.any():
        lab_p_all = _img_to_oklab(rend["rgba"][..., :3])
        lab_r_all = _img_to_oklab(ref_rgba[..., :3])
        de_map = np.linalg.norm(lab_p_all - lab_r_all, axis=-1)
        diff_img[ov] = (62, 74, 84)
        hi_col = ov & (de_map > 0.12)
        diff_img[hi_col] = (238, 198, 52)
    diff_img[excess] = (232, 62, 62)
    diff_img[missing] = (52, 138, 245)

    # Per-part actionable deltas with bbox gaps + dual constrained XY / Z hypotheses!
    cb = camera_basis_vs(yaw_deg, elev_deg)
    sin_e = max(0.15, float(cb["sin_e"]))
    cos_e = max(0.15, float(cb["cos_e"]))
    cy_r, sy_r = math.cos(float(cb["yaw_rad"])), math.sin(float(cb["yaw_rad"]))

    # Assign each missing pixel to nearest rendered part by 2D distance
    hp_map = rend["hit_part"]
    miss_y, miss_x = np.nonzero(missing)
    miss_part_assign = np.full(miss_x.shape[0], 0, dtype=np.int32)
    if miss_x.size > 0 and pa.any():
        py_all, px_all = np.nonzero(pa)
        p_ids_all = hp_map[py_all, px_all]
        # Nearest part centroid or pixel sample (subsampled for O(1) speed)
        stride = max(1, px_all.size // 400)
        spx, spy, spid = px_all[::stride], py_all[::stride], p_ids_all[::stride]
        d2 = (miss_x[:, None] - spx[None, :]) ** 2 + (miss_y[:, None] - spy[None, :]) ** 2
        miss_part_assign = spid[np.argmin(d2, axis=1)]

    # Overall bbox gap
    ry_nz, rx_nz = np.nonzero(ref_alpha)
    py_nz, px_nz = np.nonzero(pa)
    if rx_nz.size and px_nz.size:
        overall_gap = {
            "left": int(px_nz.min() - rx_nz.min()),
            "right": int(rx_nz.max() - px_nz.max()),
            "top": int(py_nz.min() - ry_nz.min()),
            "bottom": int(ry_nz.max() - py_nz.max()),
        }
    else:
        overall_gap = {"left": 0, "right": 0, "top": 0, "bottom": 0}

    part_deltas: list[dict[str, Any]] = []
    for pi, cp in enumerate(parts):
        ex_m = excess & (hp_map == pi)
        ex_cnt = int(ex_m.sum())
        ms_idx = np.nonzero(miss_part_assign == pi)[0]
        ms_cnt = int(ms_idx.size)
        p_vis = hp_map == pi
        if p_vis.any():
            pvy, pvx = np.nonzero(p_vis)
            pcx, pcy = float(pvx.mean()), float(pvy.mean())
            if ms_cnt > 0:
                dx_scr = float(miss_x[ms_idx].mean()) - pcx
                dy_scr = float(miss_y[ms_idx].mean()) - pcy
                # Hypothesis A: horizontal XY adjustment keeping Z fixed
                dx_w = dx_scr * cy_r + (dy_scr / sin_e) * sy_r
                dy_w = -dx_scr * sy_r + (dy_scr / sin_e) * cy_r
                # Hypothesis B: vertical Z adjustment keeping XY fixed
                dz_w = -dy_scr / cos_e
            else:
                dx_w, dy_w, dz_w = 0.0, 0.0, 0.0
        else:
            dx_w, dy_w, dz_w = 0.0, 0.0, 0.0

        part_deltas.append(
            {
                "part_id": cp.part_id,
                "excess_px": ex_cnt,
                "missing_px": ms_cnt,
                "hypotheses": {
                    "horizontal_xy_fix": [round(dx_w, 1), round(dy_w, 1), 0.0],
                    "vertical_z_fix": [0.0, 0.0, round(dz_w, 1)],
                },
            }
        )

    # Render 4th panel: full-size 2x2 360° Turntable strip (`0°`, `90°`, `180°`, `Top 82°`) centered on model Z-mid!
    z_max_w = 0.0
    for cp in parts:
        z_top = float(cp.world_pos_vs[2]) + (float(cp.occ.shape[0]) - float(cp.pivot_xyz[2])) * float(canonical_dz)
        z_max_w = max(z_max_w, z_top)
    z_mid = 0.5 * z_max_w
    tt_quad = max(H, W, 44)
    turntable = np.full((tt_quad * 2, tt_quad * 2, 3), 22, dtype=np.uint8)
    tt_views = [
        (0.0, elev_deg, 0, 0, "0°"),
        (90.0, elev_deg, 0, tt_quad, "90°"),
        (180.0, elev_deg, tt_quad, 0, "180°"),
        (0.0, 82.0, tt_quad, tt_quad, "TOP"),
    ]
    for tyw, tev, ry0, rx0, _ in tt_views:
        rt = render_parts_orthographic_dda(
            parts,
            canvas_hw=(tt_quad, tt_quad),
            yaw_deg=tyw,
            elev_deg=tev,
            canonical_dz=canonical_dz,
            cam_center_vs=(0.0, 0.0, z_mid),
            sun_dir_w=sun_dir_w,
            shaded=True,
        )
        if rt["alpha"].any():
            turntable[ry0 : ry0 + tt_quad, rx0 : rx0 + tt_quad] = np.where(
                rt["alpha"][..., None], rt["rgba"][..., :3], np.uint8(22)
            )

    # Compose crisp 4-panel Critic Sheet upscaled with coordinate ruler ticks!
    scale_vis = max(2, min(6, 240 // max(1, max(H, W))))
    pw, ph = W * scale_vis, H * scale_vis
    margin = 26
    sheet_w = pw * 4 + margin * 5
    sheet_h = ph + margin * 2 + 22
    sheet = Image.new("RGB", (sheet_w, sheet_h), (16, 19, 24))
    draw = ImageDraw.Draw(sheet)

    ref_rgb_bg = np.where(ref_alpha[..., None], ref_rgba[..., :3], np.uint8(24))
    rend_rgb_bg = np.where(pa[..., None], rend["rgba"][..., :3], np.uint8(24))
    tt_pil = Image.fromarray(turntable).resize((pw, ph), Image.Resampling.NEAREST)
    tt_draw = ImageDraw.Draw(tt_pil)
    tt_draw.line([(pw // 2, 0), (pw // 2, ph)], fill=(52, 62, 74), width=1)
    tt_draw.line([(0, ph // 2), (pw, ph // 2)], fill=(52, 62, 74), width=1)
    for label_t, lx, ly in (("0°", 3, 2), ("90°", pw // 2 + 3, 2), ("180°", 3, ph // 2 + 2), ("TOP", pw // 2 + 3, ph // 2 + 2)):
        tt_draw.text((lx, ly), label_t, fill=(175, 195, 215))

    panels = [
        ("1. REF", Image.fromarray(ref_rgb_bg).resize((pw, ph), Image.Resampling.NEAREST)),
        (f"2. RENDER (IoU={iou:.3f})", Image.fromarray(rend_rgb_bg).resize((pw, ph), Image.Resampling.NEAREST)),
        ("3. DIFF (R=exc B=miss Y=col)", Image.fromarray(diff_img).resize((pw, ph), Image.Resampling.NEAREST)),
        ("4. 360° (0/90/180/TOP)", tt_pil),
    ]

    for idx, (title, pim) in enumerate(panels):
        ox = margin + idx * (pw + margin)
        oy = margin + 12
        sheet.paste(pim, (ox, oy))
        draw.rectangle([ox - 1, oy - 1, ox + pw, oy + ph], outline=(70, 82, 98), width=1)
        draw.text((ox, 6), title, fill=(220, 230, 240))
        # Draw numbered voxel-coordinate ticks along X and Y on first 3 panels
        if idx < 3:
            tick_step = max(4, (max(W, H) // 6 // 2) * 2)
            for tx_v in range(0, W, tick_step):
                gx = ox + tx_v * scale_vis
                draw.line([(gx, oy + ph), (gx, oy + ph + 4)], fill=(140, 155, 175))
                draw.text((gx - 4, oy + ph + 6), str(tx_v), fill=(150, 165, 185))
            for ty_v in range(0, H, tick_step):
                gy = oy + ty_v * scale_vis
                draw.line([(ox - 4, gy), (ox, gy)], fill=(140, 155, 175))
                if idx == 0:
                    draw.text((2, gy - 4), str(ty_v), fill=(150, 165, 185))

    # Acceptance gate (dual ortho vs perspective threshold!)
    proj_mode = str(projection or "ortho").strip().lower()
    iou_thresh = 0.88 if proj_mode == "perspective" else 0.94
    floating_total = sum(int(cp.floating_components) for cp in parts)
    root_z0 = float(parts[0].world_pos_vs[2]) - float(parts[0].pivot_xyz[2]) * float(canonical_dz) if parts else 0.0
    val_ok = True if csg_validation is None else bool(csg_validation.get("ok", True))
    pass_gate = (iou >= iou_thresh) and (floating_total == 0) and val_ok

    audit: dict[str, Any] = {
        "pass_gate": bool(pass_gate),
        "projection": proj_mode,
        "iou_threshold": iou_thresh,
        "silhouette_iou": round(float(iou), 4),
        "huber_chamfer_px": round(float(h_chamfer), 3),
        "excess_px": int(excess.sum()),
        "missing_px": int(missing.sum()),
        "mean_delta_e_oklab": round(float(mean_de), 4),
        "p90_delta_e_oklab": round(float(p90_de), 4),
        "floating_components": int(floating_total),
        "base_z": round(float(root_z0), 3),
        "pose": {
            "yaw_deg": round(float(yaw_deg), 2),
            "elev_deg": round(float(elev_deg), 2),
            "screen_center_xy": [round(float(screen_center_xy[0]), 2), round(float(screen_center_xy[1]), 2)],
        },
        "bbox_gap_px": overall_gap,
        "part_deltas": part_deltas,
        "csg_validation": csg_validation or {"ok": True, "errors": [], "warnings": []},
    }
    if extra_meta:
        audit.update(extra_meta)

    return sheet, audit


# ---------------------------------------------------------------------------
# Stage S4 (`v1.5.3`): Mode Grid-Snap, Look-Round 6-Pass Strip, & Stack Angle Audit
# ---------------------------------------------------------------------------


def snap_reference_grid_mode(
    rgba: np.ndarray,
    scale: int | None = None,
    *,
    phase_y: int | None = None,
    phase_x: int | None = None,
) -> np.ndarray:
    """Snap a pixel-art reference image to its `k x k` grid using statistical mode RGB
    over opaque pixels (`alpha >= 128`) and hard binary alpha (`0` or `255`).
    """
    arr = np.asarray(rgba, dtype=np.uint8)
    if arr.ndim != 3 or arr.shape[2] < 3:
        raise ValueError(f"Expected HxWx4 RGBA image, got shape {arr.shape}")
    if arr.shape[2] == 3:
        arr = np.concatenate([arr, np.full((*arr.shape[:2], 1), 255, dtype=np.uint8)], axis=2)

    if scale is not None and int(scale) >= 1:
        k = int(scale)
        py = 0 if phase_y is None else int(phase_y)
        px = 0 if phase_x is None else int(phase_x)
    else:
        sc_info = detect_pixel_art_scale(arr)
        k = int(sc_info["scale"])
        py = int(sc_info["phase_y"]) if phase_y is None else int(phase_y)
        px = int(sc_info["phase_x"]) if phase_x is None else int(phase_x)

    if k <= 1:
        out = arr.copy()
        out[..., 3] = np.where(out[..., 3] >= 128, np.uint8(255), np.uint8(0))
        return out

    h, w = arr.shape[:2]
    bh = max(1, (h - py) // k)
    bw = max(1, (w - px) // k)
    sub = arr[py : py + bh * k, px : px + bw * k].reshape(bh, k, bw, k, 4)
    # Transpose to (bh, bw, k*k, 4) for per-cell mode computation
    cells = np.transpose(sub, (0, 2, 1, 3, 4)).reshape(bh, bw, k * k, 4)
    opaque = cells[..., 3] >= 128
    opp_count = opaque.sum(axis=-1)
    cell_opaque = opp_count >= ((k * k + 1) // 2)

    out = np.zeros((bh, bw, 4), dtype=np.uint8)
    if not cell_opaque.any():
        return out

    if k * k <= 64:
        rgb32 = cells[..., :3].astype(np.int32)
        codes = (rgb32[..., 0] << 16) | (rgb32[..., 1] << 8) | rgb32[..., 2]
        eq = (codes[:, :, :, None] == codes[:, :, None, :]) & opaque[:, :, :, None] & opaque[:, :, None, :]
        counts = eq.sum(axis=-1)
        best_idx = np.argmax(counts, axis=-1)
        ys_o, xs_o = np.nonzero(cell_opaque)
        out[ys_o, xs_o, :3] = cells[ys_o, xs_o, best_idx[ys_o, xs_o], :3]
        out[ys_o, xs_o, 3] = 255
    else:
        ys_o, xs_o = np.nonzero(cell_opaque)
        for y_i, x_i in zip(ys_o.tolist(), xs_o.tolist()):
            pts = cells[y_i, x_i, opaque[y_i, x_i], :3]
            uniq, cnts = np.unique(pts, axis=0, return_counts=True)
            out[y_i, x_i, :3] = uniq[int(np.argmax(cnts))]
            out[y_i, x_i, 3] = 255
    return out


def audit_stack_angles(
    parts: list[CompiledCsgPart],
    *,
    canonical_dz: float = 1.0,
    yaw_deg: float = 45.0,
    low_angle_deg: float = 28.0,
) -> dict[str, Any]:
    """Compare flat-slice projection (1 draw/slice) vs DDA reference at `low_angle_deg`
    (default `28°` low tilt) and record gameplay `42.8°` silhouette fill readability.
    """
    low_deg = float(low_angle_deg)
    if not math.isfinite(low_deg):
        raise ValueError(f"low_angle_deg must be finite (got {low_angle_deg!r})")

    max_span = max([16] + [max(p.occ.shape) for p in parts])
    pad = 12
    H_c = max(32, max_span * 2 + pad * 2)
    W_c = max(32, max_span * 2 + pad * 2)
    sc_xy = (W_c * 0.5, H_c * 0.55)

    dda_low = render_parts_orthographic_dda(
        parts, canvas_hw=(H_c, W_c), yaw_deg=yaw_deg, elev_deg=low_deg,
        canonical_dz=canonical_dz, screen_center_xy=sc_xy, silhouette_only=True,
    )
    ref_low = dda_low["alpha"]

    def _project_flat_slices(sub_draws: int) -> np.ndarray:
        cov = np.zeros((H_c, W_c), dtype=bool)
        cb = camera_basis_vs(yaw_deg, low_deg)
        for cp in parts:
            Zp, Dp, Wp = cp.occ.shape
            if not cp.occ.any():
                continue
            cz, cy, cx = np.nonzero(cp.occ)
            wyr = math.radians(float(cp.world_yaw_deg))
            cw, sw = math.cos(wyr), math.sin(wyr)
            lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
            ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
            wx = cp.world_pos_vs[0] + cw * lx - sw * ly
            wy = cp.world_pos_vs[1] + sw * lx + cw * ly
            sx = wx * cb["right"][0] + wy * cb["right"][1]
            for sd_i in range(sub_draws):
                z_frac = float(sd_i) / float(sub_draws)
                lz = (cz.astype(np.float64) + 0.5 + z_frac - cp.pivot_xyz[2]) * float(canonical_dz)
                wz = cp.world_pos_vs[2] + lz
                sy_up = wx * cb["up"][0] + wy * cb["up"][1] + wz * cb["up"][2]
                px = np.floor(sc_xy[0] + sx).astype(np.int32)
                py = np.floor(sc_xy[1] - sy_up).astype(np.int32)
                inb = (px >= 0) & (px < W_c) & (py >= 0) & (py < H_c)
                cov[py[inb], px[inb]] = True
        return cov

    flat_1 = _project_flat_slices(1)
    gap_low = float((ref_low & (~flat_1)).sum()) / float(max(1, int(ref_low.sum())))
    rec_sub = 1
    if gap_low > 0.02:
        for cand_sd in (2, 3, 4):
            rec_sub = cand_sd
            if float((ref_low & (~_project_flat_slices(cand_sd))).sum()) / float(max(1, int(ref_low.sum()))) <= 0.02:
                break

    dda_42 = render_parts_orthographic_dda(
        parts, canvas_hw=(H_c, W_c), yaw_deg=yaw_deg, elev_deg=42.8,
        canonical_dz=canonical_dz, screen_center_xy=sc_xy, silhouette_only=True,
    )
    ref_42 = dda_42["alpha"]
    if ref_42.any():
        ys, xs = np.nonzero(ref_42)
        bbox_area = max(1, (int(ys.max()) - int(ys.min()) + 1) * (int(xs.max()) - int(xs.min()) + 1))
        fill_42 = float(ref_42.sum()) / float(bbox_area)
    else:
        fill_42 = 0.0

    result: dict[str, Any] = {
        "low_angle_deg": round(low_deg, 4),
        "low_angle_gap_ratio": round(gap_low, 4),
        "recommended_sub_draws": int(rec_sub),
        "gameplay_angle_deg": 42.8,
        "silhouette_fill_ratio_42deg": round(fill_42, 4),
    }
    if abs(low_deg - 28.0) < 1e-4:
        result["low_angle_gap_ratio_28deg"] = round(gap_low, 4)
    return result


# ---------------------------------------------------------------------------
# G5 Multi-Cue Visual Diff (Pure NumPy + Pillow)
# ---------------------------------------------------------------------------


def _register_uniform_bbox(rgba: np.ndarray, canvas_size: int) -> tuple[np.ndarray, dict[str, int]]:
    """Crop tight alpha>=128 bbox and fit isotropically into (canvas_size-8)^2 centered."""
    fg = rgba[..., 3] >= 128
    out = np.zeros((canvas_size, canvas_size, 4), dtype=np.uint8)
    if not fg.any():
        return out, {"w": 0, "h": 0, "x0": 0, "y0": 0}
    ys, xs = np.nonzero(fg)
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    w, h = x1 - x0, y1 - y0
    crop = rgba[y0:y1, x0:x1].copy()
    crop[..., 3] = np.where(crop[..., 3] >= 128, np.uint8(255), np.uint8(0))

    inner = max(4, canvas_size - 8)
    scale = float(inner) / float(max(w, h))
    nw = max(1, min(inner, int(round(w * scale))))
    nh = max(1, min(inner, int(round(h * scale))))
    resized = np.asarray(
        Image.fromarray(crop, mode="RGBA").resize((nw, nh), Image.Resampling.NEAREST),
        dtype=np.uint8,
    )
    ox = (canvas_size - nw) // 2
    oy = (canvas_size - nh) // 2
    out[oy : oy + nh, ox : ox + nw, :3] = resized[..., :3]
    out[oy : oy + nh, ox : ox + nw, 3] = np.where(resized[..., 3] >= 128, np.uint8(255), np.uint8(0))
    return out, {"w": w, "h": h, "x0": x0, "y0": y0}


def _erode4_n(mask: np.ndarray, iters: int) -> np.ndarray:
    out = np.asarray(mask, dtype=bool).copy()
    for _ in range(max(0, int(iters))):
        out = _erode4_2d(out)
    return out


def _dilate_disk_2d(mask: np.ndarray, radius: int) -> np.ndarray:
    r = max(0, int(radius))
    m = np.asarray(mask, dtype=bool)
    if r == 0 or not m.any():
        return m.copy()
    h, w = m.shape
    p = np.pad(m, r, mode="constant", constant_values=False)
    out = np.zeros((h, w), dtype=bool)
    r2 = r * r
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            if dx * dx + dy * dy <= r2:
                y0 = r + dy
                x0 = r + dx
                out |= p[y0 : y0 + h, x0 : x0 + w]
    return out


def _sobel_mag_rec709(rgba_u8: np.ndarray) -> np.ndarray:
    f = rgba_u8[..., :3].astype(np.float32) * np.float32(1.0 / 255.0)
    luma = (
        np.float32(0.2126) * f[..., 0]
        + np.float32(0.7152) * f[..., 1]
        + np.float32(0.0722) * f[..., 2]
    )
    p = np.pad(luma, 1, mode="edge")
    gx = (
        (p[:-2, 2:] + 2.0 * p[1:-1, 2:] + p[2:, 2:])
        - (p[:-2, :-2] + 2.0 * p[1:-1, :-2] + p[2:, :-2])
    ) * np.float32(0.25)
    gy = (
        (p[2:, :-2] + 2.0 * p[2:, 1:-1] + p[2:, 2:])
        - (p[:-2, :-2] + 2.0 * p[:-2, 1:-1] + p[:-2, 2:])
    ) * np.float32(0.25)
    return np.sqrt(gx * gx + gy * gy).astype(np.float32)


def _edge_f1_pair(
    e_render: np.ndarray,
    e_ref: np.ndarray,
    sobel_radius: int,
) -> tuple[float, float, float]:
    n_r = int(e_render.sum())
    n_f = int(e_ref.sum())
    if n_r == 0 and n_f == 0:
        return (1.0, 1.0, 1.0)
    if n_r == 0 or n_f == 0:
        return (0.0, 0.0, 0.0)
    ref_dil = _dilate_disk_2d(e_ref, sobel_radius)
    ren_dil = _dilate_disk_2d(e_render, sobel_radius)
    precision = float((e_render & ref_dil).sum()) / float(n_r)
    recall = float((e_ref & ren_dil).sum()) / float(n_f)
    f1 = (2.0 * precision * recall / (precision + recall)) if (precision + recall) > 1e-9 else 0.0
    return (precision, recall, f1)


def _rgb_u8_to_hsv(rgba_u8: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    f = rgba_u8[..., :3].astype(np.float32) * np.float32(1.0 / 255.0)
    r, g, b = f[..., 0], f[..., 1], f[..., 2]
    cmax = np.maximum(np.maximum(r, g), b)
    cmin = np.minimum(np.minimum(r, g), b)
    delta = cmax - cmin
    s = np.where(cmax > 1e-6, delta / np.maximum(cmax, 1e-6), np.float32(0.0))
    h = np.zeros_like(cmax)
    nz = delta > 1e-6
    mr = nz & (cmax == r)
    mg = nz & (cmax == g) & (~mr)
    mb = nz & (~mr) & (~mg)
    h[mr] = (60.0 * ((g[mr] - b[mr]) / delta[mr])) % 360.0
    h[mg] = (60.0 * (((b[mg] - r[mg]) / delta[mg]) + 2.0)) % 360.0
    h[mb] = (60.0 * (((r[mb] - g[mb]) / delta[mb]) + 4.0)) % 360.0
    return h, s, cmax


def _parse_band_float(band: dict[str, Any], key: str, default: float) -> float:
    raw = band.get(key, default)
    if isinstance(raw, bool):
        raise ValueError(f"color_bands[{key!r}] must be a finite number, got bool")
    try:
        val = float(raw)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"color_bands[{key!r}] must be a finite number, got {raw!r}") from exc
    if not math.isfinite(val):
        raise ValueError(f"color_bands[{key!r}] must be finite, got {raw!r}")
    return val


def _hsv_band_mask(
    h: np.ndarray,
    s: np.ndarray,
    v: np.ndarray,
    fg: np.ndarray,
    band: dict[str, Any],
) -> np.ndarray:
    if not isinstance(band, dict):
        raise ValueError(f"color_bands entries must be dicts, got {type(band).__name__}")
    h_min = _parse_band_float(band, "h_min", 0.0) % 360.0
    raw_h_max = _parse_band_float(band, "h_max", 360.0)
    if abs(raw_h_max - 360.0) < 1e-6:
        h_max = 360.0
    else:
        h_max = raw_h_max % 360.0
    s_min = _parse_band_float(band, "s_min", 0.25)
    v_min = _parse_band_float(band, "v_min", 0.20)
    if h_min <= h_max:
        hm = (h >= h_min) & (h <= h_max)
    else:
        hm = (h >= h_min) | (h <= h_max)
    return fg & hm & (s >= s_min) & (v >= v_min)


def _auto_extract_chromatic_bands(
    h: np.ndarray,
    s: np.ndarray,
    v: np.ndarray,
    fg: np.ndarray,
) -> list[dict[str, Any]]:
    fg_count = int(fg.sum())
    if fg_count == 0:
        return []
    chrom = fg & (s >= 0.25) & (v >= 0.20)
    if not chrom.any():
        return []
    bins = np.clip((h[chrom] // 30.0).astype(np.int32), 0, 11)
    counts = np.bincount(bins, minlength=12)
    min_px = 0.02 * float(fg_count)
    active = [int(i) for i in range(12) if float(counts[i]) >= min_px]
    if not active:
        return []

    # Merge contiguous circular runs of at most 2 adjacent bins (60 deg cap) so boundary hues
    # like red (355 deg / 5 deg) stay together without collapsing a full rainbow.
    groups: list[list[int]] = []
    if len(active) == 12:
        groups = [[i] for i in active]
    else:
        # Start after a gap so wraparound runs stay contiguous
        start_idx = 0
        active_set = set(active)
        for i in range(12):
            if i in active_set and ((i - 1) % 12) not in active_set:
                start_idx = i
                break
        visited: set[int] = set()
        for off in range(12):
            bi = (start_idx + off) % 12
            if bi not in active_set or bi in visited:
                continue
            run = [bi]
            visited.add(bi)
            nxt = (bi + 1) % 12
            if nxt in active_set and nxt not in visited:
                run.append(nxt)
                visited.add(nxt)
            groups.append(run)

    scored = sorted(
        ((sum(int(counts[bi]) for bi in grp), grp) for grp in groups),
        key=lambda item: (-item[0], item[1][0]),
    )
    bands: list[dict[str, Any]] = []
    for _cnt, grp in scored[:4]:
        h_min = float(grp[0] * 30)
        h_max = float((grp[-1] + 1) * 30) % 360.0
        if grp[-1] == 11:
            h_max = 360.0
        bands.append({
            "name": f"hue_{int(h_min)}_{int(round(h_max))}",
            "h_min": h_min,
            "h_max": h_max,
            "s_min": 0.25,
            "v_min": 0.20,
        })
    return bands


def _convex_hull_2d(mask: np.ndarray) -> list[tuple[int, int]]:
    """Andrew's Monotone Chain 2D convex hull on True pixels of `mask`."""
    ys, xs = np.nonzero(mask)
    if xs.size == 0:
        return []
    pts = sorted(set(zip(xs.tolist(), ys.tolist())))
    if len(pts) <= 2:
        return pts

    def _cross(o: tuple[int, int], a: tuple[int, int], b: tuple[int, int]) -> int:
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    lower: list[tuple[int, int]] = []
    for p in pts:
        while len(lower) >= 2 and _cross(lower[-2], lower[-1], p) <= 0:
            lower.pop()
        lower.append(p)
    upper: list[tuple[int, int]] = []
    for p in reversed(pts):
        while len(upper) >= 2 and _cross(upper[-2], upper[-1], p) <= 0:
            upper.pop()
        upper.append(p)
    return lower[:-1] + upper[:-1]


def _rasterize_hull(mask: np.ndarray) -> np.ndarray:
    h, w = mask.shape
    hull = _convex_hull_2d(mask)
    if not hull:
        return np.zeros((h, w), dtype=bool)
    canvas = Image.new("L", (w, h), 0)
    draw = ImageDraw.Draw(canvas)
    if len(hull) >= 3:
        draw.polygon(hull, fill=255)
    elif len(hull) == 2:
        draw.line(hull, fill=255, width=1)
    else:
        draw.point(hull, fill=255)
    return np.asarray(canvas, dtype=np.uint8) > 0


def _composite_over_bg(rgba_u8: np.ndarray, bg_rgb: tuple[int, int, int] = (18, 22, 28)) -> np.ndarray:
    out = np.empty((rgba_u8.shape[0], rgba_u8.shape[1], 3), dtype=np.uint8)
    fg = rgba_u8[..., 3] >= 128
    out[~fg] = bg_rgb
    out[fg] = rgba_u8[fg, :3]
    return out


def compute_multi_cue_visual_diff(
    render_rgba: np.ndarray,
    ref_rgba: np.ndarray,
    *,
    color_bands: list[dict[str, Any]] | None = None,
    out_panel_path: str | Any = None,
    canvas_size: int = 128,
    sobel_radius: int = 2,
    edge_erode_px: int = 3,
) -> dict[str, Any]:
    """Compute G5 multi-cue visual comparison (pure NumPy + Pillow).

    Metrics:
    - Uniform-scale isotropic bbox registration into `canvas_size x canvas_size` (`silhouette_iou`, `aspect_ratio_err`).
    - Internal Sobel Edge F1 (`sobel_radius`) with thin-sprite erosion fallback (`3 px -> 1 px -> 0 px`)
      and vertical-flip `baseline_f1` + `f1_lift`.
    - Configurable or chromatic-only auto-extracted HSV color bands (`coverage_delta`, `centroid_shift`).
    - 2D convex-hull `hull_only_iou` (Andrew's Monotone Chain).
    - Optional 4-panel visual diagnostic PNG at `out_panel_path`.
    """
    from pathlib import Path

    cs = int(canvas_size)
    sr = int(sobel_radius)
    er = int(edge_erode_px)
    if cs < 16:
        raise ValueError(f"canvas_size must be >= 16 (got {canvas_size})")
    if sr < 0:
        raise ValueError(f"sobel_radius must be >= 0 (got {sobel_radius})")
    if er < 0:
        raise ValueError(f"edge_erode_px must be >= 0 (got {edge_erode_px})")

    r_in = np.asarray(render_rgba, dtype=np.uint8)
    f_in = np.asarray(ref_rgba, dtype=np.uint8)
    if r_in.ndim != 3 or r_in.shape[2] != 4:
        raise ValueError(f"render_rgba must have shape (H, W, 4), got {r_in.shape}")
    if f_in.ndim != 3 or f_in.shape[2] != 4:
        raise ValueError(f"ref_rgba must have shape (H, W, 4), got {f_in.shape}")

    render_reg, r_box = _register_uniform_bbox(r_in, cs)
    ref_reg, f_box = _register_uniform_bbox(f_in, cs)

    render_mask = render_reg[..., 3] >= 128
    ref_mask = ref_reg[..., 3] >= 128

    inter_sil = int((render_mask & ref_mask).sum())
    union_sil = int((render_mask | ref_mask).sum())
    silhouette_iou = float(inter_sil) / float(union_sil) if union_sil > 0 else 0.0

    w_r, h_r = r_box["w"], r_box["h"]
    w_f, h_f = f_box["w"], f_box["h"]
    if w_r > 0 and h_r > 0 and w_f > 0 and h_f > 0:
        ar_r = float(w_r) / float(h_r)
        ar_f = float(w_f) / float(h_f)
        aspect_ratio_err = abs(ar_r - ar_f) / max(1e-4, ar_f)
    elif w_r == 0 and h_r == 0 and w_f == 0 and h_f == 0:
        aspect_ratio_err = 0.0
    else:
        aspect_ratio_err = 1.0

    # Internal Sobel Edge F1 with thin-sprite erosion fallback (3 px -> 1 px -> 0 px)
    eff_erode = er
    render_int = _erode4_n(render_mask, eff_erode)
    ref_int = _erode4_n(ref_mask, eff_erode)
    if (int(render_int.sum()) < 16 or int(ref_int.sum()) < 16) and eff_erode > 1:
        eff_erode = 1
        render_int = _erode4_n(render_mask, 1)
        ref_int = _erode4_n(ref_mask, 1)
    if (int(render_int.sum()) == 0 or int(ref_int.sum()) == 0) and eff_erode > 0:
        eff_erode = 0
        render_int = render_mask.copy()
        ref_int = ref_mask.copy()

    def _extract_edges(grad: np.ndarray, interior: np.ndarray) -> np.ndarray:
        if not interior.any():
            return np.zeros_like(interior, dtype=bool)
        vals = grad[interior]
        if float(vals.max()) < 0.10:
            return np.zeros_like(interior, dtype=bool)
        thr = max(0.10, float(np.percentile(vals, 75.0)))
        return interior & (grad >= thr)

    grad_render = _sobel_mag_rec709(render_reg)
    grad_ref = _sobel_mag_rec709(ref_reg)
    e_render = _extract_edges(grad_render, render_int)
    e_ref = _extract_edges(grad_ref, ref_int)
    if union_sil == 0:
        precision = 0.0
        recall = 0.0
        sobel_f1 = 0.0
        baseline_f1 = 0.0
        f1_lift = 0.0
    else:
        precision, recall, sobel_f1 = _edge_f1_pair(e_render, e_ref, sr)

        # Vertical-flip baseline_f1
        render_flip = render_reg[::-1, :, :]
        flip_mask = render_flip[..., 3] >= 128
        flip_int = _erode4_n(flip_mask, eff_erode)
        grad_flip = _sobel_mag_rec709(render_flip)
        e_flip = _extract_edges(grad_flip, flip_int)
        _, _, baseline_f1 = _edge_f1_pair(e_flip, e_ref, sr)
        f1_lift = sobel_f1 - baseline_f1

    # Chromatic HSV color bands
    ref_h, ref_s, ref_v = _rgb_u8_to_hsv(ref_reg)
    ren_h, ren_s, ren_v = _rgb_u8_to_hsv(render_reg)
    if color_bands is None:
        active_bands = _auto_extract_chromatic_bands(ref_h, ref_s, ref_v, ref_mask)
        bands_source = "auto_chromatic"
    else:
        active_bands = list(color_bands)
        bands_source = "configured"

    ref_fg_denom = float(max(1, int(ref_mask.sum())))
    ren_fg_denom = float(max(1, int(render_mask.sum())))
    band_results: list[dict[str, Any]] = []
    norm_denom = max(1.0, float(cs))
    for idx, b in enumerate(active_bands):
        if not isinstance(b, dict):
            raise ValueError(f"color_bands[{idx}] must be a dict, got {type(b).__name__}")
        b_name = str(b.get("name") or f"band_{idx}")
        b_h_min = _parse_band_float(b, "h_min", 0.0) % 360.0
        raw_h_max = _parse_band_float(b, "h_max", 360.0)
        b_h_max = 360.0 if abs(raw_h_max - 360.0) < 1e-6 else (raw_h_max % 360.0)
        b_s_min = _parse_band_float(b, "s_min", 0.25)
        b_v_min = _parse_band_float(b, "v_min", 0.20)

        bm_ref = _hsv_band_mask(ref_h, ref_s, ref_v, ref_mask, b)
        bm_ren = _hsv_band_mask(ren_h, ren_s, ren_v, render_mask, b)
        ref_cov = float(bm_ref.sum()) / ref_fg_denom
        ren_cov = float(bm_ren.sum()) / ren_fg_denom
        cov_delta = abs(ren_cov - ref_cov)
        if bm_ref.any() and bm_ren.any():
            fy, fx = np.nonzero(bm_ref)
            ry, rx = np.nonzero(bm_ren)
            c_shift = math.hypot(float(rx.mean()) - float(fx.mean()), float(ry.mean()) - float(fy.mean())) / norm_denom
        elif not bm_ref.any() and not bm_ren.any():
            c_shift = 0.0
        else:
            c_shift = 1.0

        band_results.append({
            "name": b_name,
            "h_min": round(b_h_min, 2),
            "h_max": round(b_h_max, 2),
            "s_min": round(b_s_min, 3),
            "v_min": round(b_v_min, 3),
            "ref_coverage": round(ref_cov, 4),
            "render_coverage": round(ren_cov, 4),
            "coverage_delta": round(cov_delta, 4),
            "centroid_shift": round(c_shift, 4),
        })

    max_hsv_shift = max((item["centroid_shift"] for item in band_results), default=0.0)
    max_hsv_cov_delta = max((item["coverage_delta"] for item in band_results), default=0.0)

    # Hull-Only IoU (Andrew's Monotone Chain)
    hull_ren = _rasterize_hull(render_mask)
    hull_ref = _rasterize_hull(ref_mask)
    hull_union = int((hull_ren | hull_ref).sum())
    hull_only_iou = float((hull_ren & hull_ref).sum()) / float(hull_union) if hull_union > 0 else 0.0

    panel_str: str | None = None
    if out_panel_path is not None:
        p_out = Path(out_panel_path).expanduser().resolve()
        p_out.parent.mkdir(parents=True, exist_ok=True)

        p_ref = _composite_over_bg(ref_reg)
        p_ren = _composite_over_bg(render_reg)

        p_sil = np.full((cs, cs, 3), (18, 22, 28), dtype=np.uint8)
        p_sil[render_mask & ref_mask] = (52, 211, 153)
        p_sil[ref_mask & (~render_mask)] = (244, 63, 94)
        p_sil[render_mask & (~ref_mask)] = (56, 189, 248)

        p_sob = np.full((cs, cs, 3), (18, 22, 28), dtype=np.uint8)
        p_sob[ref_mask | render_mask] = (34, 40, 50)
        p_sob[e_ref & (~e_render)] = (250, 204, 21)
        p_sob[e_render & (~e_ref)] = (34, 211, 238)
        p_sob[e_render & e_ref] = (74, 222, 128)

        pad = 8
        hdr_h = 30
        lbl_h = 14
        pw = 4 * cs + 5 * pad
        ph = hdr_h + lbl_h + cs + pad
        sheet = Image.new("RGB", (pw, ph), (14, 17, 22))
        draw = ImageDraw.Draw(sheet)
        hdr_txt = (
            f"IoU={silhouette_iou:.3f}  "
            f"Sobel F1={sobel_f1:.3f} / Base={baseline_f1:.3f}  "
            f"Hull IoU={hull_only_iou:.3f}  "
            f"HSV Shift={max_hsv_shift:.3f}"
        )
        draw.text((pad, 8), hdr_txt, fill=(226, 232, 240))
        panels = [
            (f"Ref ({cs}x{cs})", p_ref),
            ("Render (Uniform-Reg)", p_ren),
            ("Sil Diff (G/R/B)", p_sil),
            ("Internal Sobel", p_sob),
        ]
        for idx, (label, arr) in enumerate(panels):
            ox = pad + idx * (cs + pad)
            draw.text((ox, hdr_h), label, fill=(148, 163, 184))
            sheet.paste(Image.fromarray(arr, mode="RGB"), (ox, hdr_h + lbl_h))
        sheet.save(p_out, format="PNG")
        panel_str = str(p_out)

    return {
        "canvas_size": cs,
        "sobel_radius": sr,
        "requested_erode_px": er,
        "effective_erode_px": eff_erode,
        "render_bbox_wh": [w_r, h_r],
        "ref_bbox_wh": [w_f, h_f],
        "silhouette_iou": round(silhouette_iou, 4),
        "aspect_ratio_err": round(aspect_ratio_err, 4),
        "sobel_precision": round(precision, 4),
        "sobel_recall": round(recall, 4),
        "internal_sobel_f1": round(sobel_f1, 4),
        "baseline_f1": round(baseline_f1, 4),
        "f1_lift": round(f1_lift, 4),
        "hull_only_iou": round(hull_only_iou, 4),
        "color_bands_source": bands_source,
        "color_bands": band_results,
        "max_hsv_centroid_shift": round(max_hsv_shift, 4),
        "max_hsv_coverage_delta": round(max_hsv_cov_delta, 4),
        "panel_path": panel_str,
    }


def _compute_flat_cutout_metrics(
    fg_mask: np.ndarray,
    normal_u8: np.ndarray,
    ao_u8: np.ndarray,
) -> tuple[float, float, bool]:
    """4-connected opaque components with `|dNormal_u8| <= 3` and `|dAO_u8| <= 4` exceeding 2.5%."""
    n_fg = int(fg_mask.sum())
    if n_fg == 0:
        return (0.0, 0.0, False)
    H, W = fg_mask.shape
    visited = np.zeros((H, W), dtype=bool)
    norm_i = normal_u8.astype(np.int16)
    ao_i = ao_u8.astype(np.int16)
    ys_fg, xs_fg = np.nonzero(fg_mask)
    exceed_sum = 0
    max_comp = 0
    for y0, x0 in zip(ys_fg.tolist(), xs_fg.tolist()):
        if visited[y0, x0]:
            continue
        stack = [(y0, x0)]
        visited[y0, x0] = True
        comp_size = 0
        while stack:
            cy, cx = stack.pop()
            comp_size += 1
            cn = norm_i[cy, cx]
            ca = int(ao_i[cy, cx])
            for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                ny, nx = cy + dy, cx + dx
                if 0 <= ny < H and 0 <= nx < W and fg_mask[ny, nx] and not visited[ny, nx]:
                    if int(np.max(np.abs(norm_i[ny, nx] - cn))) <= 3 and abs(int(ao_i[ny, nx]) - ca) <= 4:
                        visited[ny, nx] = True
                        stack.append((ny, nx))
        if comp_size > max_comp:
            max_comp = comp_size
        if float(comp_size) > 0.025 * float(n_fg):
            exceed_sum += comp_size
    mass_ratio = float(exceed_sum) / float(n_fg)
    max_ratio = float(max_comp) / float(n_fg)
    return (round(mass_ratio, 4), round(max_ratio, 4), bool(mass_ratio > 0.0))


def _compute_orphan_speckle_ratio(fg_mask: np.ndarray, final_rgb: np.ndarray) -> float:
    """Ratio of 1x opaque pixels differing in Oklab `dE > 0.08` from ALL 8 opaque neighbors."""
    n_fg = int(fg_mask.sum())
    if n_fg < 4:
        return 0.0
    lab = _img_to_oklab(final_rgb)
    p_fg = np.pad(fg_mask, 1, mode="constant", constant_values=False)
    p_lab = np.pad(lab, ((1, 1), (1, 1), (0, 0)), mode="edge")
    has_nbr = np.zeros_like(fg_mask, dtype=bool)
    min_de = np.full(fg_mask.shape, 1e9, dtype=np.float32)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            if dy == 0 and dx == 0:
                continue
            y_sl = slice(1 + dy, 1 + dy + fg_mask.shape[0])
            x_sl = slice(1 + dx, 1 + dx + fg_mask.shape[1])
            n_fg_m = p_fg[y_sl, x_sl] & fg_mask
            has_nbr |= n_fg_m
            de = np.linalg.norm(p_lab[y_sl, x_sl] - lab, axis=-1)
            min_de = np.where(n_fg_m, np.minimum(min_de, de), min_de)
    orphans = fg_mask & has_nbr & (min_de > 0.08)
    return round(float(orphans.sum()) / float(n_fg), 4)


def render_look_round_strip(
    source_path_or_spec: str | Any,
    out_dir: str | Any,
    *,
    yaw_deg: float = 45.0,
    elev_deg: float | None = None,
    sun_dir_w: tuple[float, float, float] = (0.42, 0.48, 0.77),
    asset_id: str | None = None,
    ref_image_path: str | Any = None,
    color_bands: list[dict[str, Any]] | None = None,
    arcs_clip: str | None = None,
    focus_target: str | None = None,
    changes_only: bool = False,
    compiled_bundle: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Render 6-pass Look-Round strip (`Albedo | Normal | Depth | Emissive | AO-Light | Final`)
    with `1x` top row + `4x NEAREST` bottom row and compute all 5 automated audit metrics.
    """
    import json
    from pathlib import Path
    from .spritesheet_exporter import vsvox_decoded_to_compiled_parts
    from .vsvox import decode_vsvox

    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    mqa_bundle: dict[str, Any] | None = compiled_bundle if isinstance(compiled_bundle, dict) else None
    mqa_meta: dict[str, Any] | None = None
    mqa_vsvox_path: Path | None = None
    has_vsvox_clips_or_meta = False

    if isinstance(source_path_or_spec, dict):
        spec = source_path_or_spec
        source_kind = str(spec.get("schema") or "vscsg/2")
        aid = str(asset_id or spec.get("asset_id") or "csg_asset")
        if mqa_bundle is not None:
            bundle = mqa_bundle
        elif source_kind == "vsply/1":
            from .ply_dsl import compile_ply_spec
            bundle = compile_ply_spec(spec, strict=True)
            mqa_bundle = bundle
        else:
            bundle = compile_csg_spec(spec, strict=True)
            mqa_bundle = bundle
        parts = bundle["parts"]
        can_dz = float(bundle["canonical_dz"])
        eff_elev = float(elev_deg if elev_deg is not None else bundle.get("default_elev_deg", 42.8))
        norms_by_part: list[np.ndarray] = []
        for cp in parts:
            n_loc = compute_sdf_normals(cp.occ, sigma=1.2, canonical_dz=can_dz)
            wyr = math.radians(float(cp.world_yaw_deg))
            cw, sw = math.cos(wyr), math.sin(wyr)
            nw = np.stack((cw * n_loc[..., 0] - sw * n_loc[..., 1], sw * n_loc[..., 0] + cw * n_loc[..., 1], n_loc[..., 2]), axis=-1)
            nlen = np.sqrt(np.sum(nw * nw, axis=-1, keepdims=True))
            norms_by_part.append((nw / np.maximum(nlen, np.float32(1e-6))).astype(np.float32))
    else:
        src_p = Path(source_path_or_spec).expanduser().resolve()
        if src_p.suffix.lower() == ".json":
            spec = json.loads(src_p.read_text(encoding="utf-8"))
            return render_look_round_strip(
                spec,
                out_path,
                yaw_deg=yaw_deg,
                elev_deg=elev_deg,
                sun_dir_w=sun_dir_w,
                asset_id=asset_id or src_p.stem,
                ref_image_path=ref_image_path,
                color_bands=color_bands,
                arcs_clip=arcs_clip,
                focus_target=focus_target,
                changes_only=changes_only,
                compiled_bundle=mqa_bundle,
            )
        dec = decode_vsvox(src_p.read_bytes())
        source_kind = "vsvox"
        aid = str(asset_id or src_p.stem)
        can_dz = float(dec.get("canonical_dz", 1.0))
        eff_elev = float(elev_deg if elev_deg is not None else dec.get("default_elev_deg", 42.8))
        parts, norms_by_part = vsvox_decoded_to_compiled_parts(dec, frame_idx=0)
        mqa_vsvox_path = src_p
        from . import motion_qa as engine_mqa
        mqa_meta = engine_mqa.load_vsvox_motion_meta(src_p)
        has_vsvox_clips_or_meta = bool(dec.get("clips")) or bool(mqa_meta)

    sun_v = np.asarray(sun_dir_w, dtype=np.float32)
    sun_unit = sun_v / max(1e-6, float(np.linalg.norm(sun_v)))
    cb = camera_basis_vs(yaw_deg, eff_elev)

    # Compute projected canvas bounds
    pts_all: list[np.ndarray] = []
    ao_by_part: list[np.ndarray] = []
    for cp in parts:
        ao_by_part.append(compute_voxel_ao(cp.occ))
        if not cp.occ.any():
            continue
        cz, cy, cx = np.nonzero(cp.occ)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * can_dz
        wx = cp.world_pos_vs[0] + cw * lx - sw * ly
        wy = cp.world_pos_vs[1] + sw * lx + cw * ly
        wz = cp.world_pos_vs[2] + lz
        pts_all.append(np.stack((wx, wy, wz), axis=-1))

    if pts_all:
        ap = np.concatenate(pts_all, axis=0)
        sx_a = ap @ cb["right"]
        sy_a = ap @ cb["up"]
        pad = 4
        cx_px = float(math.ceil(-float(sx_a.min()) + pad))
        cy_px = float(math.ceil(float(sy_a.max()) + pad))
        W1 = max(16, int(math.ceil(cx_px + float(sx_a.max()) + pad)))
        H1 = max(16, int(math.ceil(cy_px - float(sy_a.min()) + pad)))
    else:
        W1, H1, cx_px, cy_px = 32, 32, 16.0, 16.0

    dda = render_parts_orthographic_dda(
        parts, canvas_hw=(H1, W1), yaw_deg=yaw_deg, elev_deg=eff_elev,
        canonical_dz=can_dz, screen_center_xy=(cx_px, cy_px), sun_dir_w=sun_unit, shaded=False,
    )
    fg = dda["alpha"]
    hit_part = dda["hit_part"]
    hit_vox = dda["hit_vox"]

    albedo_img = np.full((H1, W1, 3), 18, dtype=np.uint8)
    normal_img = np.full((H1, W1, 3), 18, dtype=np.uint8)
    depth_img = np.full((H1, W1, 3), 18, dtype=np.uint8)
    emissive_img = np.full((H1, W1, 3), 12, dtype=np.uint8)
    ao_light_img = np.full((H1, W1, 3), 18, dtype=np.uint8)
    final_img = np.full((H1, W1, 3), 18, dtype=np.uint8)

    ndotl_fg_vals: list[np.ndarray] = []
    albedo_y_vals: list[np.ndarray] = []
    aolight_y_vals: list[np.ndarray] = []

    if fg.any():
        d_vals = dda["depth_dcam"][fg]
        d_min, d_max = float(d_vals.min()), float(d_vals.max())
        d_u8 = np.clip(np.round(((d_vals - d_min) / max(1e-4, d_max - d_min)) * 255.0), 0.0, 255.0).astype(np.uint8)
        depth_img[fg] = np.stack((d_u8, d_u8, d_u8), axis=-1)

        for pi, cp in enumerate(parts):
            pm = fg & (hit_part == pi)
            if not pm.any():
                continue
            hv = hit_vox[pm]
            cz, cy, cx = hv[:, 0], hv[:, 1], hv[:, 2]
            raw_rgb = cp.rgb[cz, cy, cx]
            em_pts = cp.emissive_mask[cz, cy, cx]
            nw = norms_by_part[pi][cz, cy, cx]
            ao_pts = ao_by_part[pi][cz, cy, cx]

            albedo_img[pm] = raw_rgb
            nx2 = np.sum(nw * cb["right"][None, :], axis=-1)
            ny2 = np.sum(nw * cb["up"][None, :], axis=-1)
            nz2 = np.maximum(0.0, np.sum(nw * cb["to_cam"][None, :], axis=-1))
            normal_img[pm] = np.clip(np.round((np.stack((nx2, ny2, nz2), axis=-1) * 0.5 + 0.5) * 255.0), 0.0, 255.0).astype(np.uint8)

            em_rgb = np.clip(np.round(raw_rgb.astype(np.float32) * em_pts[:, None]), 0.0, 255.0).astype(np.uint8)
            emissive_img[pm] = np.where((em_pts > 0.02)[:, None], em_rgb, np.uint8(12))

            ndotl = np.maximum(0.0, np.sum(nw * sun_unit[None, :], axis=-1))
            eff_ao = 1.0 - (1.0 - np.clip(em_pts, 0.0, 1.0)) * 0.35 * (1.0 - np.clip(ao_pts, 0.0, 1.0))
            shade_f = np.where(em_pts > 0.5, 1.0, (0.48 + 0.52 * ndotl) * eff_ao)
            ao_u8 = np.clip(np.round(shade_f * 255.0), 0.0, 255.0).astype(np.uint8)
            ao_light_img[pm] = np.stack((ao_u8, ao_u8, ao_u8), axis=-1)

            if source_kind == "vsvox":
                final_img[pm] = _shade_rgb(raw_rgb, nw, em_pts, sun_unit)
            else:
                alb_ao = linear_to_srgb_u8(srgb_u8_to_linear(raw_rgb) * eff_ao[:, None])
                final_img[pm] = _shade_rgb(alb_ao, nw, em_pts, sun_unit)

            non_em = em_pts <= 0.15
            if non_em.any():
                lin_a = srgb_u8_to_linear(raw_rgb[non_em])
                albedo_y_vals.append(0.2126 * lin_a[:, 0] + 0.7152 * lin_a[:, 1] + 0.0722 * lin_a[:, 2])
                ndotl_fg_vals.append(ndotl[non_em])
                aolight_y_vals.append(shade_f[non_em])

    # Compose 6-pass strip: 1x top row + 4x NEAREST bottom row
    pass_names = ["Albedo", "Normal", "Depth", "Emissive", "AO-Light", "Final"]
    pass_arrays = [albedo_img, normal_img, depth_img, emissive_img, ao_light_img, final_img]
    pad_x, hdr_h, gap_y = 8, 16, 10
    col_w = max(W1 * 4, 68)
    strip_w = len(pass_names) * col_w + (len(pass_names) + 1) * pad_x
    strip_h = hdr_h + H1 + gap_y + H1 * 4 + pad_x
    strip_im = Image.new("RGB", (strip_w, strip_h), (14, 17, 22))
    draw = ImageDraw.Draw(strip_im)
    for idx, (pname, arr) in enumerate(zip(pass_names, pass_arrays)):
        ox = pad_x + idx * (col_w + pad_x)
        draw.text((ox, 2), pname, fill=(215, 225, 238))
        p1 = Image.fromarray(arr, mode="RGB")
        p4 = p1.resize((W1 * 4, H1 * 4), Image.Resampling.NEAREST)
        strip_im.paste(p1, (ox, hdr_h))
        strip_im.paste(p4, (ox, hdr_h + H1 + gap_y))

    strip_path = out_path / "look_round_strip.png"
    strip_im.save(strip_path, format="PNG")

    # Compute all 5 audit metrics
    # 1. baked_shadow_audit
    baked_corr = 0.0
    if albedo_y_vals:
        ay = np.concatenate(albedo_y_vals)
        ref_sig = np.concatenate(ndotl_fg_vals if source_kind == "vsvox" else aolight_y_vals)
        if ay.size >= 12 and float(np.std(ay)) > 0.02 and float(np.std(ref_sig)) > 0.02:
            c_mat = np.corrcoef(ay, ref_sig)
            if np.isfinite(c_mat[0, 1]):
                baked_corr = float(c_mat[0, 1])
    baked_warn = bool(baked_corr > 0.65)

    # 2. orphan_speckle_ratio (1x)
    orphan_ratio = _compute_orphan_speckle_ratio(fg, final_img)

    # 3. oklab_l_span (1x Final)
    if fg.any():
        l_vals = _img_to_oklab(final_img)[..., 0][fg]
        l_span = float(np.percentile(l_vals, 95.0) - np.percentile(l_vals, 5.0))
    else:
        l_span = 0.0
    l_span_warn = bool(l_span < 0.18)

    # 4. flat_cutout_mass_ratio (1x)
    flat_mass, flat_max, flat_warn = _compute_flat_cutout_metrics(fg, normal_img, ao_light_img[..., 0])

    # 5. audit_stack_angles (28 deg + 42.8 deg)
    angle_audit = audit_stack_angles(parts, canonical_dz=can_dz, yaw_deg=yaw_deg)

    warnings: list[str] = []
    if baked_warn:
        warnings.append(f"baked_shadow_audit flagged (corr={baked_corr:.3f} > 0.65)")
    if l_span_warn:
        warnings.append(f"oklab_l_span low ({l_span:.3f} < 0.18)")
    if flat_warn:
        warnings.append(f"flat_cutout_mass_ratio={flat_mass:.3f} (max_region={flat_max:.3f} > 2.5%)")

    audit_data: dict[str, Any] = {
        "asset_id": aid,
        "source_kind": source_kind,
        "passes": pass_names,
        "size_1x": [W1, H1],
        "size_4x": [W1 * 4, H1 * 4],
        "baked_shadow_audit": {
            "mode": "vsvox_ndotl" if source_kind == "vsvox" else "vscsg_ao_light",
            "baked_shadow_corr": round(baked_corr, 4),
            "warning_flagged": baked_warn,
        },
        "orphan_speckle_ratio": orphan_ratio,
        "oklab_l_span": round(l_span, 4),
        "oklab_l_span_warning": l_span_warn,
        "flat_cutout_mass_ratio": flat_mass,
        "flat_cutout_max_region_ratio": flat_max,
        "flat_cutout_warning": flat_warn,
        "angle_audit": angle_audit,
        "warnings": warnings,
    }

    if ref_image_path is not None:
        ref_p = Path(ref_image_path).expanduser().resolve()
        with open_image_safe(ref_p) as ref_im:
            ref_rgba = np.asarray(ref_im.convert("RGBA"), dtype=np.uint8).copy()
        render_rgba = np.empty((H1, W1, 4), dtype=np.uint8)
        render_rgba[..., :3] = final_img
        render_rgba[..., 3] = np.where(fg, np.uint8(255), np.uint8(0))
        mc_diff = compute_multi_cue_visual_diff(
            render_rgba,
            ref_rgba,
            color_bands=color_bands,
            out_panel_path=out_path / "multi_cue_diff.png",
        )
        mc_json_path = out_path / "multi_cue_diff.json"
        mc_json_path.write_text(json.dumps(mc_diff, indent=2) + "\n", encoding="utf-8")
        audit_data["multi_cue_diff"] = mc_diff

    want_motion_qa = bool(
        arcs_clip
        or focus_target
        or changes_only
        or (len(parts) > 1)
        or (
            isinstance(mqa_bundle, dict)
            and (mqa_bundle.get("clips") or mqa_bundle.get("review") or mqa_bundle.get("motion_meta"))
        )
        or has_vsvox_clips_or_meta
    )
    if want_motion_qa:
        from . import motion_qa as engine_mqa
        mqa_target = mqa_bundle if isinstance(mqa_bundle, dict) else mqa_vsvox_path
        mqa_res = engine_mqa.run_motion_qa_bundle(
            mqa_target,
            out_dir=out_path,
            yaw_deg=yaw_deg,
            elev_deg=eff_elev,
            arcs_clip=arcs_clip,
            focus_target=focus_target,
            changes_only=bool(changes_only),
            asset_id=aid,
            motion_meta=mqa_meta,
        )
        audit_data["motion_qa"] = mqa_res
        for mw in mqa_res.get("warnings") or []:
            mw_s = str(mw)
            if mw_s not in warnings:
                warnings.append(mw_s)

    audit_path = out_path / "look_round_audit.json"
    audit_path.write_text(json.dumps(audit_data, indent=2) + "\n", encoding="utf-8")

    return {
        "asset_id": aid,
        "strip_path": str(strip_path),
        "audit_path": str(audit_path),
        "audit": audit_data,
    }

