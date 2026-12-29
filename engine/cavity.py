"""Dark-faction-safe cavity suggestion, canonical mask decoding, and relief/through carving."""

from __future__ import annotations

import base64
from io import BytesIO
from typing import Any

import numpy as np
from PIL import Image

from .image_safety import open_image_safe
from .preflight import label_connected_components_4
from .types import ViewBundle


def _box_sum_2d(arr: np.ndarray, radius: int) -> np.ndarray:
    """Fast O(H*W) 2D box sum using integral images (zero SciPy dependency)."""
    r = max(0, int(radius))
    if r == 0:
        return arr.astype(np.float32, copy=True)
    h, w = arr.shape
    a = arr.astype(np.float32, copy=False)

    # Integral image with 1-element zero border
    cs_y = np.zeros((h + 1, w), dtype=np.float64)
    cs_y[1:, :] = np.cumsum(a, axis=0)
    y0 = np.clip(np.arange(h) - r, 0, h)
    y1 = np.clip(np.arange(h) + r + 1, 0, h)
    vsum = cs_y[y1, :] - cs_y[y0, :]

    cs_x = np.zeros((h, w + 1), dtype=np.float64)
    cs_x[:, 1:] = np.cumsum(vsum, axis=1)
    x0 = np.clip(np.arange(w) - r, 0, w)
    x1 = np.clip(np.arange(w) + r + 1, 0, w)
    hsum = cs_x[:, x1] - cs_x[:, x0]
    return hsum.astype(np.float32)


def _dilate_square_2d(mask: np.ndarray, radius: int) -> np.ndarray:
    if radius <= 0:
        return mask.copy()
    return _box_sum_2d(mask.astype(np.float32), radius) > 0.5


def _suggest_view_cavity(
    rgba: np.ndarray,
    view_name: str,
    contrast_delta: float,
    enclosure_min: float,
    relief_max_area_ratio: float,
) -> np.ndarray:
    """Detect enclosed local-contrast recessed bays on a single view without flooding dark factions."""
    vh, vw = rgba.shape[:2]
    out = np.zeros((vh, vw), dtype=np.int8)
    if vh < 6 or vw < 6:
        return out

    opaque = rgba[..., 3] >= 128
    opaque_area = int(opaque.sum())
    if opaque_area < 25:
        return out

    rgb = rgba[..., :3].astype(np.float32) / 255.0
    luma = 0.299 * rgb[..., 0] + 0.587 * rgb[..., 1] + 0.114 * rgb[..., 2]
    cmax = rgb.max(axis=2)
    cmin = rgb.min(axis=2)
    sat = (cmax - cmin) / np.maximum(cmax, 1e-5)

    op_f = opaque.astype(np.float32)
    op_luma = luma * op_f

    # Multi-scale local wall frame luminance (ring 3..9px + wider 12..24px neighborhood)
    min_dim = min(vh, vw)
    r_out = max(5, min(9, int(round(min_dim * 0.09))))
    r_in = max(2, r_out // 3)
    r_wide = max(r_out + 4, min(22, int(round(min_dim * 0.20))))

    ring_cnt = _box_sum_2d(op_f, r_out) - _box_sum_2d(op_f, r_in)
    ring_luma = (_box_sum_2d(op_luma, r_out) - _box_sum_2d(op_luma, r_in)) / np.maximum(ring_cnt, 1.0)

    wide_cnt = _box_sum_2d(op_f, r_wide)
    wide_luma = _box_sum_2d(op_luma, r_wide) / np.maximum(wide_cnt, 1.0)

    # Local reference wall brightness: prefer ring if well-populated, combine with wide wall mean
    ref_wall = np.where(ring_cnt >= 12.0, np.maximum(ring_luma, wide_luma), wide_luma)

    # Pixel must be genuinely recessed: strong drop below surrounding frame AND genuinely dark shadow
    # Uniform dark iron walls (~0.25-0.40) next to ~0.35 walls fail contrast_delta AND luma ceiling!
    luma_cap = min(0.28, max(0.14, float(np.percentile(luma[opaque], 35)) - contrast_delta * 0.35))
    cand = (
        opaque
        & ((ref_wall - luma) >= contrast_delta)
        & (luma <= luma_cap)
        & (~((sat >= 0.55) & (luma > 0.14)))
    )
    if not cand.any():
        return out

    labels, num = label_connected_components_4(cand)
    if num == 0:
        return out

    min_area = max(10, int(round(opaque_area * 0.0025)))
    max_comp_area = max(min_area, int(round(opaque_area * relief_max_area_ratio)))
    ring_pad = max(3, min(6, int(round(min_dim * 0.05))))

    accepted: list[tuple[float, int, int, np.ndarray]] = []
    counts = np.bincount(labels.ravel(), minlength=num + 1)

    for lab in range(1, num + 1):
        area = int(counts[lab])
        if area < min_area or area > max_comp_area:
            continue

        comp_mask = labels == lab
        ys, xs = np.nonzero(comp_mask)
        y0 = max(0, int(ys.min()) - ring_pad)
        y1 = min(vh, int(ys.max()) + ring_pad + 1)
        x0 = max(0, int(xs.min()) - ring_pad)
        x1 = min(vw, int(xs.max()) + ring_pad + 1)

        sub_c = comp_mask[y0:y1, x0:x1]
        sub_op = opaque[y0:y1, x0:x1]
        sub_luma = luma[y0:y1, x0:x1]

        ring = _dilate_square_2d(sub_c, ring_pad) & (~sub_c)
        ring_total = int(ring.sum())
        if ring_total == 0:
            continue

        ring_op = ring & sub_op
        ring_op_cnt = int(ring_op.sum())
        enclosure_opaque = ring_op_cnt / float(ring_total)
        if enclosure_opaque < enclosure_min:
            continue

        comp_luma = float(sub_luma[sub_c].mean())
        frame_luma = float(sub_luma[ring_op].mean()) if ring_op_cnt > 0 else 0.0
        frame_contrast = frame_luma - comp_luma
        if frame_contrast < contrast_delta * 0.85:
            continue

        brighter_ring = ring_op & (sub_luma >= comp_luma + contrast_delta * 0.70)
        brighter_ratio = float(brighter_ring.sum()) / float(ring_total)

        # TOP view cavities (sunken bays/pits) must be tightly enclosed by brighter walls on all sides
        req_bright_enclosure = enclosure_min if view_name == "top" else (enclosure_min * 0.75)
        if brighter_ratio < req_bright_enclosure:
            continue

        score = frame_contrast * brighter_ratio
        accepted.append((score, area, lab, comp_mask))

    if not accepted:
        return out

    # Enforce overall per-view area budget <= relief_max_area_ratio (highest contrast components first)
    accepted.sort(key=lambda item: item[0], reverse=True)
    budget = int(round(opaque_area * relief_max_area_ratio))
    used = 0
    for _score, area, _lab, comp_mask in accepted:
        if used + area <= budget:
            out[comp_mask] = 1  # Suggest Relief (1), never destructive Through (2) automatically
            used += area

    return out


def suggest_cavity_masks(
    vb: ViewBundle,
    contrast_delta: float = 0.22,
    enclosure_min: float = 0.65,
    relief_max_area_ratio: float = 0.25,
) -> dict[str, np.ndarray]:
    """Generate dark-faction-safe Suggested Cavity Overlays for all 4 views.

    Returns dict {"top", "side", "front", "back"} of int8 masks (0=none, 1=relief, 2=through).
    Never modifies voxel occupancy automatically.
    """
    names = ("top", "side", "front", "back")
    result: dict[str, np.ndarray] = {}
    for idx, name in enumerate(names):
        result[name] = _suggest_view_cavity(
            vb.views[idx],
            view_name=name,
            contrast_delta=float(contrast_delta),
            enclosure_min=float(enclosure_min),
            relief_max_area_ratio=float(relief_max_area_ratio),
        )
    return result


def _nearest_resample_2d(mask: np.ndarray, target_h: int, target_w: int) -> np.ndarray:
    sh, sw = mask.shape[:2]
    if sh == target_h and sw == target_w:
        return mask.copy()
    if sh == 0 or sw == 0 or target_h == 0 or target_w == 0:
        return np.zeros((target_h, target_w), dtype=mask.dtype)
    yi = np.clip((np.arange(target_h, dtype=np.int64) * sh) // target_h, 0, sh - 1)
    xi = np.clip((np.arange(target_w, dtype=np.int64) * sw) // target_w, 0, sw - 1)
    return mask[yi[:, None], xi[None, :]].copy()


def _decode_rgba_palette(rgba: np.ndarray, kind: str = "cavity") -> np.ndarray:
    """Decode standardized RGBA brush overlay into int8 codes."""
    r = rgba[..., 0].astype(np.int16)
    g = rgba[..., 1].astype(np.int16)
    b = rgba[..., 2].astype(np.int16)
    a = rgba[..., 3] if rgba.shape[2] >= 4 else np.full(rgba.shape[:2], 255, dtype=np.uint8)
    vis = a >= 64

    out = np.zeros(rgba.shape[:2], dtype=np.int8)
    if not vis.any():
        return out

    k = str(kind or "cavity").strip().lower()
    if k == "emissive":
        # Yellow/Amber -> +1 (force emissive), Cyan/Blue -> -1 (erase emissive)
        add = vis & (r > 150) & (g > 130) & (r > b)
        erase = vis & (b > 150) & (r < 120) & (~add)
        out[add] = 1
        out[erase] = -1
    elif k == "team":
        # Magenta/Pink -> +1 (force team), Cyan -> -1 (erase team)
        add = vis & (r > 150) & (b > 150) & (g < 140)
        erase = vis & (g > 150) & (b > 150) & (r < 120) & (~add)
        out[add] = 1
        out[erase] = -1
    else:
        # Cavity standardized palette:
        #   Blue (relief)      ->  1
        #   Red (through)      ->  2
        #   Green (lock_solid) -> -1
        through = vis & (r > 150) & (r > g) & (r > b)
        relief = vis & (b > 150) & (b > r) & (b >= g) & (~through)
        lock = vis & (g > 150) & (g >= r) & (g >= b) & (~through) & (~relief)
        out[relief] = 1
        out[through] = 2
        out[lock] = -1

    return out


def decode_canonical_mask(
    mask_data: Any,
    target_h: int,
    target_w: int,
    kind: str = "cavity",
) -> np.ndarray:
    """Decode a canonical 1.0x mask (ndarray, PIL Image, or base64 PNG) and resample via NEAREST.

    Guarantees 1.0x user brush precision is never lost during Draft 0.5x builds.
    """
    th = max(1, int(target_h))
    tw = max(1, int(target_w))
    if mask_data is None:
        return np.zeros((th, tw), dtype=np.int8)

    if isinstance(mask_data, str):
        s = mask_data.strip()
        if not s:
            return np.zeros((th, tw), dtype=np.int8)
        if "," in s and s.lower().startswith("data:"):
            s = s.split(",", 1)[1]
        raw_bytes = base64.b64decode(s)
        with open_image_safe(BytesIO(raw_bytes)) as opened:
            pil = opened.convert("RGBA")
        decoded = _decode_rgba_palette(np.asarray(pil, dtype=np.uint8), kind=kind)
        return _nearest_resample_2d(decoded, th, tw)

    if isinstance(mask_data, (bytes, bytearray)):
        if len(mask_data) == 0:
            return np.zeros((th, tw), dtype=np.int8)
        with open_image_safe(BytesIO(mask_data)) as opened:
            pil = opened.convert("RGBA")
        decoded = _decode_rgba_palette(np.asarray(pil, dtype=np.uint8), kind=kind)
        return _nearest_resample_2d(decoded, th, tw)

    if isinstance(mask_data, Image.Image):
        if mask_data.mode in ("RGBA", "RGB", "P", "LA"):
            decoded = _decode_rgba_palette(
                np.asarray(mask_data.convert("RGBA"), dtype=np.uint8), kind=kind
            )
        else:
            decoded = np.asarray(mask_data, dtype=np.int8)
        return _nearest_resample_2d(decoded, th, tw)

    arr = np.asarray(mask_data)
    if arr.size == 0:
        return np.zeros((th, tw), dtype=np.int8)
    if arr.ndim == 3 and arr.shape[2] >= 3:
        decoded = _decode_rgba_palette(arr.astype(np.uint8, copy=False), kind=kind)
        return _nearest_resample_2d(decoded, th, tw)
    if arr.ndim == 2:
        if arr.dtype == np.bool_:
            decoded = arr.astype(np.int8)
        else:
            decoded = np.clip(np.round(arr), -1, 2).astype(np.int8)
        return _nearest_resample_2d(decoded, th, tw)

    return np.zeros((th, tw), dtype=np.int8)


def encode_cavity_mask_png_b64(mask: np.ndarray) -> str:
    """Encode an int8 cavity mask (0=none, 1=relief, 2=through, -1=lock_solid) as a PNG data URL."""
    m = np.asarray(mask, dtype=np.int8)
    h, w = m.shape[:2]
    rgba = np.zeros((h, w, 4), dtype=np.uint8)
    rgba[m == 1] = (40, 140, 255, 191)   # Blue: Relief
    rgba[m == 2] = (255, 55, 55, 191)    # Red: Through
    rgba[m == -1] = (40, 220, 100, 191)  # Green: Lock Solid
    buf = BytesIO()
    Image.fromarray(rgba, mode="RGBA").save(buf, format="PNG")
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    return f"data:image/png;base64,{b64}"


def _carve_along_axis0(
    occ_ax: np.ndarray,
    user_lock_ax: np.ndarray,
    relief_lock_ax: np.ndarray,
    mask_2d: np.ndarray,
    relief_depth_px: int,
) -> np.ndarray:
    """Carve voxels inward along axis 0 (entry i=0 -> back i=L-1).

    Returns boolean mask of carved voxels in axis-0 layout.
    """
    L, A, B = occ_ax.shape
    carve = np.zeros((L, A, B), dtype=bool)
    if L == 0 or A == 0 or B == 0:
        return carve

    # Through (2): explicit destructive cut respects only user lock_solid (-1), never automatic thin_mask
    through_2d = mask_2d == 2
    if through_2d.any():
        carve |= occ_ax & (~user_lock_ax) & through_2d[None, :, :]

    # Relief (1): carve strictly up to relief_depth_px from first hit, keeping >=2px back wall
    # and respecting both user lock_solid (-1) and automatic thin_mask!
    relief_2d = mask_2d == 1
    depth = max(0, int(relief_depth_px))
    if relief_2d.any() and depth > 0 and L > 2:
        has_occ = occ_ax.any(axis=0) & relief_2d
        if has_occ.any():
            first_idx = np.argmax(occ_ax, axis=0)
            last_idx = (L - 1) - np.argmax(occ_ax[::-1], axis=0)

            # Occupied count strictly behind index i (j > i)
            cum_from_back = np.cumsum(occ_ax[::-1].astype(np.int32), axis=0)[::-1]
            remaining_behind = cum_from_back - occ_ax.astype(np.int32)

            idx_grid = np.arange(L, dtype=np.int32)[:, None, None]
            within_depth = (idx_grid >= first_idx[None, :, :]) & (
                idx_grid < (first_idx[None, :, :] + depth)
            )
            # Strictly preserve the backmost 2 voxels (last_idx-1, last_idx) AND >=2 solid voxels behind
            safe_back_wall = (idx_grid <= (last_idx[None, :, :] - 2)) & (remaining_behind >= 2)

            relief_carve = (
                occ_ax
                & (~relief_lock_ax)
                & has_occ[None, :, :]
                & within_depth
                & safe_back_wall
            )
            carve |= relief_carve

    return carve


def apply_cavity_carving(
    occ: np.ndarray,
    thin_mask: np.ndarray,
    masks: dict[str, Any] | None,
    relief_depth_px: int = 4,
    default_mode: str = "relief",
) -> tuple[np.ndarray, np.ndarray]:
    """Apply Relief (1), Through (2), and Lock Solid (-1) cavity masks to a 3D occupancy volume.

    Coordinate mapping:
        - TOP   (D, W) -> carves downward along -Z from z=Z-1 toward z=0
        - FRONT (H, W) -> flipped vertically -> carves inward from y=D-1 toward y=0
        - BACK  (H, W) -> flipped vertically & horizontally -> carves inward from y=0 toward y=D-1
        - SIDE  (H, D) -> flipped vertically & horizontally -> carves inward from x=0 toward x=W-1

    Guarantees:
        - Relief carving (1) NEVER punches through a solid back wall (always preserves >= 2 voxels)
          and respects both `thin_mask` and user `lock_solid` (-1).
        - Through carving (2) respects explicit user `lock_solid` (-1) on ANY view and is NOT
          blocked by automatic `thin_mask`.
    """
    occ_in = np.asarray(occ, dtype=bool)
    Z, D, W = occ_in.shape
    if not masks or not occ_in.any():
        return occ_in.copy(), np.zeros((Z, D, W), dtype=bool)

    thin = np.asarray(thin_mask, dtype=bool)
    mode_is_through = str(default_mode or "relief").strip().lower() == "through"

    def decode_view(key: str, th: int, tw: int) -> np.ndarray | None:
        raw = masks.get(key)
        if raw is None:
            return None
        if isinstance(raw, str) and not raw.strip():
            return None
        is_bool_arr = isinstance(raw, np.ndarray) and raw.dtype == np.bool_
        m = decode_canonical_mask(raw, th, tw, kind="cavity")
        if is_bool_arr and mode_is_through:
            m = np.where(m == 1, 2, m).astype(np.int8)
        return m

    m_top = decode_view("top", D, W)
    m_front_raw = decode_view("front", Z, W)
    m_back_raw = decode_view("back", Z, W)
    m_side_raw = decode_view("side", Z, D)

    # Orient elevation masks into volume (z=0 bottom .. z=Z-1 top, y=0 BACK, x=0 LEFT)
    m_front = m_front_raw[::-1, :] if m_front_raw is not None else None
    m_back = m_back_raw[::-1, ::-1] if m_back_raw is not None else None
    m_side = m_side_raw[::-1, ::-1] if m_side_raw is not None else None

    # Accumulate explicit user lock_solid (-1) across all 4 views
    user_locked = np.zeros((Z, D, W), dtype=bool)
    if m_top is not None:
        user_locked |= (m_top == -1)[None, :, :]
    if m_front is not None:
        user_locked |= (m_front == -1)[:, None, :]
    if m_back is not None:
        user_locked |= (m_back == -1)[:, None, :]
    if m_side is not None:
        user_locked |= (m_side == -1)[:, :, None]

    # Relief (blue / auto-suggested) also respects automatic thin_mask; Through (red) uses user_locked only
    relief_locked = user_locked | thin

    cur = occ_in.copy()

    # 1. FRONT: carve from y=D-1 inward toward y=0 -> axis 0 = reversed Y, shape (D, Z, W)
    if m_front is not None and ((m_front == 1) | (m_front == 2)).any():
        occ_ax = np.transpose(cur[:, ::-1, :], (1, 0, 2))
        user_lock_ax = np.transpose(user_locked[:, ::-1, :], (1, 0, 2))
        relief_lock_ax = np.transpose(relief_locked[:, ::-1, :], (1, 0, 2))
        carve_ax = _carve_along_axis0(occ_ax, user_lock_ax, relief_lock_ax, m_front, relief_depth_px)
        carve_vol = np.transpose(carve_ax, (1, 0, 2))[:, ::-1, :]
        cur &= ~carve_vol

    # 2. BACK: carve from y=0 inward toward y=D-1 -> axis 0 = Y, shape (D, Z, W)
    if m_back is not None and ((m_back == 1) | (m_back == 2)).any():
        occ_ax = np.transpose(cur, (1, 0, 2))
        user_lock_ax = np.transpose(user_locked, (1, 0, 2))
        relief_lock_ax = np.transpose(relief_locked, (1, 0, 2))
        carve_ax = _carve_along_axis0(occ_ax, user_lock_ax, relief_lock_ax, m_back, relief_depth_px)
        carve_vol = np.transpose(carve_ax, (1, 0, 2))
        cur &= ~carve_vol

    # 3. SIDE (left-facing, -X): carve from x=0 inward toward x=W-1 -> axis 0 = X, shape (W, Z, D)
    if m_side is not None and ((m_side == 1) | (m_side == 2)).any():
        occ_ax = np.transpose(cur, (2, 0, 1))
        user_lock_ax = np.transpose(user_locked, (2, 0, 1))
        relief_lock_ax = np.transpose(relief_locked, (2, 0, 1))
        carve_ax = _carve_along_axis0(occ_ax, user_lock_ax, relief_lock_ax, m_side, relief_depth_px)
        carve_vol = np.transpose(carve_ax, (1, 2, 0))
        cur &= ~carve_vol

    # 4. TOP (+Z): carve downward from z=Z-1 toward z=0 -> axis 0 = reversed Z, shape (Z, D, W)
    if m_top is not None and ((m_top == 1) | (m_top == 2)).any():
        occ_ax = cur[::-1, :, :]
        user_lock_ax = user_locked[::-1, :, :]
        relief_lock_ax = relief_locked[::-1, :, :]
        carve_ax = _carve_along_axis0(occ_ax, user_lock_ax, relief_lock_ax, m_top, relief_depth_px)
        carve_vol = carve_ax[::-1, :, :]
        cur &= ~carve_vol

    carved_mask = occ_in & (~cur)
    return cur, carved_mask
