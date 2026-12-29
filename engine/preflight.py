"""Pre-flight sprite sheet inspection, background cleaning, and 4-view extraction."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .image_safety import open_image_safe
from .types import ViewBundle


def _ensure_pil(img: Image.Image | str | Path) -> Image.Image:
    if isinstance(img, Image.Image):
        return img
    with open_image_safe(img) as opened:
        opened.load()
        return opened.copy()


def label_connected_components_4(mask: np.ndarray) -> tuple[np.ndarray, int]:
    """Fast exact 4-connected component labeling using horizontal run-length Union-Find.

    Zero SciPy dependency; runs in a few milliseconds even on megapixel sheets.
    Returns (labels_int32, num_components) where background is 0 and labels are 1..num_components.
    """
    mask_b = np.asarray(mask, dtype=bool)
    h, w = mask_b.shape
    if h == 0 or w == 0 or not mask_b.any():
        return np.zeros((h, w), dtype=np.int32), 0

    padded = np.zeros((h, w + 2), dtype=np.int8)
    padded[:, 1:-1] = mask_b
    diff = np.diff(padded, axis=1)
    starts_y, starts_x = np.nonzero(diff == 1)
    _, ends_x = np.nonzero(diff == -1)

    num_runs = int(len(starts_y))
    if num_runs == 0:
        return np.zeros((h, w), dtype=np.int32), 0

    row_offsets = np.searchsorted(starts_y, np.arange(h + 1))
    sx_list = starts_x.tolist()
    ex_list = ends_x.tolist()
    off_list = row_offsets.tolist()

    parent = list(range(num_runs))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for y in range(1, h):
        i = off_list[y - 1]
        i_end = off_list[y]
        j = off_list[y]
        j_end = off_list[y + 1]
        while i < i_end and j < j_end:
            sxi = sx_list[i]
            exi = ex_list[i]
            sxj = sx_list[j]
            exj = ex_list[j]
            if sxi < exj and sxj < exi:
                ri = find(i)
                rj = find(j)
                if ri != rj:
                    if ri < rj:
                        parent[rj] = ri
                    else:
                        parent[ri] = rj
            if exi <= exj:
                i += 1
            else:
                j += 1

    root_to_label: dict[int, int] = {}
    run_labels = [0] * num_runs
    next_label = 1
    for r in range(num_runs):
        root = find(r)
        lab = root_to_label.get(root)
        if lab is None:
            lab = next_label
            root_to_label[root] = lab
            next_label += 1
        run_labels[r] = lab

    labels = np.zeros((h, w), dtype=np.int32)
    sy_list = starts_y.tolist()
    for y, sx, ex, lab in zip(sy_list, sx_list, ex_list, run_labels):
        labels[y, sx:ex] = lab

    return labels, next_label - 1


def _dilate4_2d(mask: np.ndarray, iters: int) -> np.ndarray:
    """Fast vectorized 4-connected binary dilation."""
    out = np.asarray(mask, dtype=bool).copy()
    for _ in range(max(0, iters)):
        g = out.copy()
        g[1:, :] |= out[:-1, :]
        g[:-1, :] |= out[1:, :]
        g[:, 1:] |= out[:, :-1]
        g[:, :-1] |= out[:, 1:]
        out = g
    return out


def _dilate_rgb_into_transparent(arr: np.ndarray, iters: int = 3) -> np.ndarray:
    """Vectorized RGB edge bleed into transparent pixels to avoid dark/white Lanczos halos."""
    rgb = arr[..., :3].astype(np.float32)
    valid = arr[..., 3] >= 128
    if not valid.any() or valid.all():
        return arr[..., :3].copy()

    for _ in range(iters):
        v = valid.astype(np.float32)
        acc_rgb = np.zeros_like(rgb)
        acc_cnt = np.zeros(valid.shape, dtype=np.float32)

        acc_rgb[1:] += rgb[:-1] * v[:-1, :, None]
        acc_cnt[1:] += v[:-1]
        acc_rgb[:-1] += rgb[1:] * v[1:, :, None]
        acc_cnt[:-1] += v[1:]
        acc_rgb[:, 1:] += rgb[:, :-1] * v[:, :-1, None]
        acc_cnt[:, 1:] += v[:, :-1]
        acc_rgb[:, :-1] += rgb[:, 1:] * v[:, 1:, None]
        acc_cnt[:, :-1] += v[:, 1:]

        fill = (~valid) & (acc_cnt > 0)
        if not fill.any():
            break
        rgb[fill] = acc_rgb[fill] / acc_cnt[fill, None]
        valid |= fill

    return np.clip(np.round(rgb), 0, 255).astype(np.uint8)


def resize_hard_alpha(arr: np.ndarray, target_h: int, target_w: int) -> np.ndarray:
    """Resize RGBA numpy array (H, W, 4) to (target_h, target_w, 4) with crisp RGB and hard binary alpha."""
    sh, sw = arr.shape[:2]
    if sh == target_h and sw == target_w:
        out = arr.copy()
        opaque = out[..., 3] >= 128
        out[..., 3] = np.where(opaque, 255, 0).astype(np.uint8)
        out[~opaque, :3] = 0
        return out

    rgb_pad = _dilate_rgb_into_transparent(arr, iters=3)
    rgb_img = Image.fromarray(rgb_pad, mode="RGB").resize(
        (target_w, target_h), Image.Resampling.LANCZOS
    )
    alpha_img = Image.fromarray(arr[..., 3], mode="L").resize(
        (target_w, target_h), Image.Resampling.BILINEAR
    )

    rgb_out = np.asarray(rgb_img, dtype=np.uint8)
    alpha_raw = np.asarray(alpha_img, dtype=np.uint8)
    opaque = alpha_raw >= 110

    out = np.zeros((target_h, target_w, 4), dtype=np.uint8)
    out[opaque, :3] = rgb_out[opaque]
    out[opaque, 3] = 255
    return out


def _segment_components(
    solid: np.ndarray,
    dilate_iters: int = 2,
    min_pixels: int = 20,
) -> list[dict[str, Any]]:
    """Find 2D connected components after 4-connected dilation, returning tight solid bboxes and labels."""
    grown = _dilate4_2d(solid, dilate_iters)
    labels, num = label_connected_components_4(grown)
    if num == 0:
        return []

    ys, xs = np.nonzero(solid)
    if len(ys) == 0:
        return []
    pix_labels = labels[ys, xs]

    comps: list[dict[str, Any]] = []
    # Group solid pixels per component label cleanly via sorting/bincount
    counts = np.bincount(pix_labels, minlength=num + 1)
    valid_labels = np.nonzero(counts >= min_pixels)[0]
    valid_labels = valid_labels[valid_labels > 0]
    if len(valid_labels) == 0:
        return []

    for lab in valid_labels.tolist():
        sel = pix_labels == lab
        cys = ys[sel]
        cxs = xs[sel]
        x0 = int(cxs.min())
        x1 = int(cxs.max()) + 1
        y0 = int(cys.min())
        y1 = int(cys.max()) + 1
        bbox_area = (x1 - x0) * (y1 - y0)
        comps.append(
            {
                "label": lab,
                "bbox": (x0, y0, x1, y1),
                "solid_count": int(counts[lab]),
                "bbox_area": bbox_area,
                "labels_map": labels,
            }
        )
    return comps


def _sort_four_view_comps(comps: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Order 4 view components as [TOP, SIDE, FRONT, BACK] for both 1x4 horizontal strips and 2x2 grids."""
    by_x = sorted(comps, key=lambda c: (c["bbox"][0], c["bbox"][1]))
    if len(by_x) != 4:
        return by_x

    # Detect whether views are laid out in a 1x4 row or 2x2 grid by pairwise horizontal overlap
    max_x_overlap_ratio = 0.0
    for i in range(4):
        ax0, _, ax1, _ = by_x[i]["bbox"]
        aw = max(1, ax1 - ax0)
        for j in range(i + 1, 4):
            bx0, _, bx1, _ = by_x[j]["bbox"]
            bw = max(1, bx1 - bx0)
            ov = max(0, min(ax1, bx1) - max(ax0, bx0))
            ratio = ov / float(min(aw, bw))
            if ratio > max_x_overlap_ratio:
                max_x_overlap_ratio = ratio

    if max_x_overlap_ratio < 0.25:
        # Clean 1x4 horizontal row
        return by_x

    # 2x2 grid: split into top 2 and bottom 2 by vertical center, then sort each row left-to-right
    by_y = sorted(comps, key=lambda c: 0.5 * (c["bbox"][1] + c["bbox"][3]))
    top_row = sorted(by_y[:2], key=lambda c: c["bbox"][0])
    bot_row = sorted(by_y[2:], key=lambda c: c["bbox"][0])
    return top_row + bot_row


def _find_four_view_components(solid: np.ndarray) -> list[dict[str, Any]]:
    """Find strictly 4 view components matching views_to_slices.py (2px dilation primary)."""
    h, w = solid.shape
    min_px = 40 if (h * w) >= 20000 else 12

    def filter_comps(comps: list[dict[str, Any]]) -> list[dict[str, Any]]:
        if not comps:
            return []
        big = max(c["bbox_area"] for c in comps)
        # First try standard 0.20 threshold (matches views_to_slices.py)
        f20 = [c for c in comps if c["bbox_area"] >= 0.20 * big]
        if len(f20) == 4:
            return f20
        # Handle very flat/long silhouettes (e.g. thin aircraft/submarines)
        f05 = [c for c in comps if c["bbox_area"] >= 0.05 * big]
        if len(f05) == 4:
            return f05
        return f20 if len(f20) >= 4 else f05

    # Primary pass: exact 2px dilation
    comps = filter_comps(_segment_components(solid, dilate_iters=2, min_pixels=min_px))
    if len(comps) == 4:
        return _sort_four_view_comps(comps)

    # Adaptive fallback if views are slightly closer or slightly fragmented
    if len(comps) > 4:
        for d in (4, 6):
            c2 = filter_comps(_segment_components(solid, dilate_iters=d, min_pixels=min_px))
            if len(c2) == 4:
                return _sort_four_view_comps(c2)
        # Keep the 4 largest solid components
        comps = sorted(comps, key=lambda c: c["solid_count"], reverse=True)[:4]
        return _sort_four_view_comps(comps)

    if len(comps) < 4:
        for d in (1, 0):
            c2 = filter_comps(_segment_components(solid, dilate_iters=d, min_pixels=min_px))
            if len(c2) == 4:
                return _sort_four_view_comps(c2)
            if len(c2) > len(comps):
                comps = c2
        if len(comps) > 4:
            comps = sorted(comps, key=lambda c: c["solid_count"], reverse=True)[:4]
        return _sort_four_view_comps(comps)

    return _sort_four_view_comps(comps)


def _border_pixels_rgba(arr: np.ndarray) -> np.ndarray:
    h, w = arr.shape[:2]
    if h == 0 or w == 0:
        return np.zeros((0, 4), dtype=np.uint8)
    parts = [arr[0, :, :], arr[-1, :, :]]
    if h > 2:
        parts.extend([arr[1:-1, 0, :], arr[1:-1, -1, :]])
    return np.concatenate(parts, axis=0)


def inspect_sheet(img: Image.Image | str | Path) -> dict[str, Any]:
    """Inspect a sprite sheet to detect transparency, background cleanliness, and view count."""
    pil = _ensure_pil(img)
    w, h = pil.size
    has_alpha_channel = pil.mode in ("RGBA", "LA", "PA") or ("transparency" in pil.info)
    rgba = np.asarray(pil.convert("RGBA"), dtype=np.uint8)
    alpha = rgba[..., 3]

    transparent_pixels = int((alpha < 128).sum())
    has_transparency = bool(has_alpha_channel and transparent_pixels > 0)

    border = _border_pixels_rgba(rgba)
    border_opaque_ratio = float((border[:, 3] >= 128).mean()) if len(border) else 0.0

    needs_bg_clean = False
    if not has_transparency:
        needs_bg_clean = True
    elif border_opaque_ratio > 0.50:
        # Mostly opaque border even though alpha channel exists -> studio background present
        opaque_b = border[border[:, 3] >= 128, :3].astype(np.float32)
        if len(opaque_b) > 0:
            med = np.median(opaque_b, axis=0)
            dist = np.max(np.abs(opaque_b - med), axis=1)
            if float((dist <= 28).mean()) >= 0.70:
                needs_bg_clean = True

    if needs_bg_clean:
        cleaned = clean_background(pil, clean_elevation_holes=False)
        solid = np.asarray(cleaned, dtype=np.uint8)[..., 3] >= 128
    else:
        solid = alpha >= 128

    comps = _find_four_view_components(solid)
    return {
        "has_transparency": has_transparency,
        "needs_bg_clean": needs_bg_clean,
        "width": int(w),
        "height": int(h),
        "estimated_views": int(len(comps)),
    }


def _clear_elevation_sky_holes_inplace(
    arr: np.ndarray,
    bg_tolerance: int = 24,
) -> None:
    """Clear enclosed neutral-white sky holes ONLY on elevation views (SIDE, FRONT, BACK).

    NEVER modifies component 0 (TOP) so roof markings such as white 'H' helipads stay intact.
    """
    solid = arr[..., 3] >= 128
    comps = _find_four_view_components(solid)
    if len(comps) != 4:
        return

    seed_min = max(218, 255 - int(round(bg_tolerance * 1.4)))
    seed_sat = max(14, int(round(bg_tolerance * 0.7)))
    grow_min = max(202, 255 - int(round(bg_tolerance * 2.1)))
    grow_sat = max(18, int(round(bg_tolerance * 0.85)))

    # Views 1, 2, 3 are SIDE, FRONT, BACK; strictly skip view 0 (TOP)!
    for comp in comps[1:]:
        x0, y0, x1, y1 = comp["bbox"]
        sub_labels = comp["labels_map"][y0:y1, x0:x1]
        in_comp = (sub_labels == comp["label"]) & solid[y0:y1, x0:x1]
        sub_rgba = arr[y0:y1, x0:x1]
        rgb = sub_rgba[..., :3]
        mn = rgb.min(axis=2)
        mx = rgb.max(axis=2)
        sat = mx - mn

        seed_mask = in_comp & (mn >= seed_min) & (sat <= seed_sat)
        if not seed_mask.any():
            continue
        grow_mask = in_comp & (mn >= grow_min) & (sat <= grow_sat)
        h_labels, h_num = label_connected_components_4(grow_mask)
        if h_num == 0:
            continue

        max_hole_area = min(6000, max(24, int(0.25 * comp["solid_count"])))
        counts = np.bincount(h_labels.ravel(), minlength=h_num + 1)
        seeded_labels = np.unique(h_labels[seed_mask])

        clear_lut = np.zeros(h_num + 1, dtype=bool)
        for lab in seeded_labels.tolist():
            if lab > 0 and 2 <= counts[lab] <= max_hole_area:
                clear_lut[lab] = True

        if clear_lut.any():
            hole_px = clear_lut[h_labels]
            sub_rgba[hole_px] = (0, 0, 0, 0)


def clean_background(
    img: Image.Image | str | Path,
    clean_elevation_holes: bool = True,
    bg_tolerance: int = 24,
) -> Image.Image:
    """Flood-fill border background cleanly without halo, and clear elevation sky holes only.

    Protected TOP view decals (e.g. white 'H' helipads) are never punched through.
    """
    pil = _ensure_pil(img).convert("RGBA")
    arr = np.asarray(pil, dtype=np.uint8).copy()
    h, w = arr.shape[:2]
    if h == 0 or w == 0:
        return Image.fromarray(arr, mode="RGBA")

    tol = max(4, int(bg_tolerance))
    border = _border_pixels_rgba(arr)
    border_opaque = border[:, 3] >= 128
    opaque_ratio = float(border_opaque.mean()) if len(border) else 0.0

    # Step 1: Exterior flood-fill when opaque border background is detected
    if opaque_ratio >= 0.25:
        border_rgb = border[border_opaque, :3].astype(np.int16)
        bg_rgb = np.median(border_rgb, axis=0).astype(np.int16)
        is_near_white_bg = int(bg_rgb.min()) >= 220 and int(bg_rgb.max() - bg_rgb.min()) <= 20

        rgb16 = arr[..., :3].astype(np.int16)
        alpha = arr[..., 3]
        diff_bg = np.max(np.abs(rgb16 - bg_rgb[None, None, :]), axis=2)

        if is_near_white_bg:
            mn = rgb16.min(axis=2)
            mx = rgb16.max(axis=2)
            sat = mx - mn
            # Neutral bright white check preserves bright saturated glows (cyan/amber)
            bg_cand = (alpha < 128) | (
                (diff_bg <= max(tol, 31)) & (mn >= max(200, 255 - tol - 8)) & (sat <= max(22, tol))
            )
        else:
            bg_cand = (alpha < 128) | (diff_bg <= tol)

        labels, num_lab = label_connected_components_4(bg_cand)
        if num_lab > 0:
            border_labs = np.unique(
                np.concatenate(
                    [labels[0, :], labels[-1, :], labels[:, 0], labels[:, -1]]
                )
            )
            is_ext = np.zeros(num_lab + 1, dtype=bool)
            is_ext[border_labs] = True
            is_ext[0] = False
            ext_bg = is_ext[labels]
        else:
            ext_bg = np.zeros((h, w), dtype=bool)

        # Step 2: 2-pass anti-halo neutral fringe trim on pixels bordering exterior bg
        if ext_bg.any():
            if is_near_white_bg:
                mn = rgb16.min(axis=2)
                sat = rgb16.max(axis=2) - mn
                passes = (
                    (max(195, 255 - tol * 2 - 8), max(26, tol + 2)),
                    (max(182, 255 - tol * 2 - 22), max(22, tol)),
                )
                for thresh_mn, thresh_sat in passes:
                    adj = _dilate4_2d(ext_bg, 1) & (~ext_bg)
                    fringe = adj & (mn >= thresh_mn) & (sat <= thresh_sat)
                    if not fringe.any():
                        break
                    ext_bg |= fringe
            else:
                for extra in (16, 28):
                    adj = _dilate4_2d(ext_bg, 1) & (~ext_bg)
                    fringe = adj & (diff_bg <= tol + extra)
                    if not fringe.any():
                        break
                    ext_bg |= fringe

        # Apply clean hard binary alpha
        arr[ext_bg] = (0, 0, 0, 0)
        solid = (~ext_bg) & (arr[..., 3] >= 128)
        arr[solid, 3] = 255
        arr[~solid] = (0, 0, 0, 0)
    else:
        # Already has transparent exterior; still normalize alpha cleanly
        solid = arr[..., 3] >= 128
        arr[solid, 3] = 255
        arr[~solid] = (0, 0, 0, 0)

    # Step 3: Clean enclosed neutral-white sky holes ONLY on elevation views (SIDE/FRONT/BACK)
    if clean_elevation_holes:
        _clear_elevation_sky_holes_inplace(arr, bg_tolerance=tol)

    return Image.fromarray(arr, mode="RGBA")


def _shift_view(arr: np.ndarray, dx: int, dy: int) -> np.ndarray:
    """Shift opaque pixels by integer (dx, dy) cleanly within the view canvas."""
    dx = int(dx)
    dy = int(dy)
    if dx == 0 and dy == 0:
        return arr
    vh, vw = arr.shape[:2]
    out = np.zeros_like(arr)

    if abs(dx) >= vw or abs(dy) >= vh:
        return out

    src_y0 = max(0, -dy)
    src_y1 = vh - max(0, dy)
    dst_y0 = max(0, dy)
    dst_y1 = vh - max(0, -dy)

    src_x0 = max(0, -dx)
    src_x1 = vw - max(0, dx)
    dst_x0 = max(0, dx)
    dst_x1 = vw - max(0, -dx)

    out[dst_y0:dst_y1, dst_x0:dst_x1] = arr[src_y0:src_y1, src_x0:src_x1]
    return out


def _normalize_offsets(view_offsets: Any) -> list[tuple[int, int]]:
    names = ("top", "side", "front", "back")
    out = [(0, 0), (0, 0), (0, 0), (0, 0)]
    if view_offsets is None:
        return out
    if isinstance(view_offsets, dict):
        for idx, k in enumerate(names):
            val = view_offsets.get(k)
            if isinstance(val, (list, tuple)) and len(val) >= 2:
                out[idx] = (int(round(val[0])), int(round(val[1])))
        return out
    if isinstance(view_offsets, (list, tuple)):
        for idx in range(min(4, len(view_offsets))):
            val = view_offsets[idx]
            if isinstance(val, (list, tuple)) and len(val) >= 2:
                out[idx] = (int(round(val[0])), int(round(val[1])))
    return out


def _compute_fb_alignment(
    front_rgba: np.ndarray,
    back_rgba: np.ndarray,
    max_shift: int = 8,
) -> dict[str, Any]:
    """Compute optimal raw-BACK horizontal shift maximizing upper-50% FRONT vs flip_x(BACK) IoU.

    Uses zero-padded integer shifts (never circular wraparound). Because `extract_four_views`
    applies `view_offsets[3]` to raw `BACK` BEFORE `carver.py` flips `BACK[:, ::-1]`,
    a shift of `raw_dx` on raw `BACK` shifts `flip_x(BACK)` by `-raw_dx` in FRONT-space.
    Returned `back_dx` equals `view_offsets[3][0]` directly so callers can pass `view_offsets`
    straight back into `extract_four_views`.
    """
    front_a = front_rgba[..., 3] >= 128
    back_a = back_rgba[..., 3] >= 128
    h, w = front_a.shape
    if h == 0 or w == 0 or back_a.shape != (h, w):
        return {
            "back_dx": 0,
            "back_dy": 0,
            "iou_before": 0.0,
            "iou_after": 0.0,
            "view_offsets": [[0, 0], [0, 0], [0, 0], [0, 0]],
        }

    upper_h = max(1, h // 2)
    f_up = front_a[:upper_h, :]
    b_raw_up = back_a[:upper_h, :]

    def _iou_for_raw_dx(raw_dx: int) -> float:
        b_shifted = _shift_view(b_raw_up, raw_dx, 0) if raw_dx != 0 else b_raw_up
        b_flip = b_shifted[:, ::-1]
        union = int((f_up | b_flip).sum())
        if union == 0:
            return 1.0
        inter = int((f_up & b_flip).sum())
        return float(inter) / float(union)

    iou_before = _iou_for_raw_dx(0)
    best_iou = iou_before
    best_raw_dx = 0

    m = max(0, int(max_shift))
    # Search in increasing |dx| order so smaller shifts cleanly win exact ties
    candidates = [0]
    for d in range(1, m + 1):
        candidates.append(d)
        candidates.append(-d)

    for raw_dx in candidates[1:]:
        iou = _iou_for_raw_dx(raw_dx)
        if iou > best_iou + 1e-9:
            best_iou = iou
            best_raw_dx = raw_dx

    return {
        "back_dx": int(best_raw_dx),
        "back_dy": 0,
        "iou_before": round(float(iou_before), 4),
        "iou_after": round(float(best_iou), 4),
        "view_offsets": [[0, 0], [0, 0], [0, 0], [int(best_raw_dx), 0]],
    }


def suggest_fb_alignment(vb: ViewBundle, max_shift: int = 8) -> dict[str, Any]:
    """Suggest optimal horizontal BACK view alignment offset from an extracted ViewBundle.

    Evaluates upper-50% silhouette IoU between `FRONT` and horizontally flipped, zero-padded
    shifted `BACK` across `dx in [-max_shift, +max_shift]` (canonical 1.0x pixels).
    Returns `{"back_dx", "back_dy", "iou_before", "iou_after", "view_offsets"}` where
    `view_offsets[3] == [back_dx, 0]` can be passed directly into `extract_four_views`.
    """
    scale = float(getattr(vb, "scale_used", 1.0) or 1.0)
    eff_max = max(1, int(round(max(0, int(max_shift)) * scale))) if max_shift > 0 else 0
    res = _compute_fb_alignment(vb.views[2], vb.views[3], max_shift=eff_max)
    if abs(scale - 1.0) > 1e-4 and res["back_dx"] != 0:
        canon_dx = int(round(res["back_dx"] / scale))
        res["back_dx"] = canon_dx
        res["view_offsets"] = [[0, 0], [0, 0], [0, 0], [canon_dx, 0]]
    return res


def extract_four_views(
    img: Image.Image | str | Path,
    side_nose: str = "left",
    view_offsets: list[list[int]] | dict[str, list[int]] | None = None,
    clean_bg: bool = False,
    clean_elevation_holes: bool = True,
    quality: str = "bake",
    auto_align_fb: bool = False,
) -> ViewBundle:
    """Extract, align, and optionally draft-downsample [TOP, SIDE, FRONT, BACK] into a ViewBundle.

    Smart Draft Rule:
        - If quality == "draft" AND orig_W > 112: downsample working views to 0.5x (scale_used = 0.5).
        - If orig_W <= 112: ALWAYS keep scale_used = 1.0 even in draft mode.
    """
    pil = _ensure_pil(img)
    rgba_raw = np.asarray(pil.convert("RGBA"), dtype=np.uint8)
    has_transparent = bool((rgba_raw[..., 3] < 128).any())
    border = _border_pixels_rgba(rgba_raw)
    border_opaque_ratio = float((border[:, 3] >= 128).mean()) if len(border) else 0.0
    had_bg = bool((not has_transparent) or (border_opaque_ratio > 0.50))

    if clean_bg or not has_transparent or had_bg:
        if clean_bg or not has_transparent:
            pil_clean = clean_background(
                pil,
                clean_elevation_holes=clean_elevation_holes,
            )
            arr = np.asarray(pil_clean, dtype=np.uint8)
        else:
            # Border looks opaque even though some alpha exists: clean only if requested,
            # otherwise try segmentation first and fall back to cleaning if != 4 views.
            arr = rgba_raw.copy()
            if len(_find_four_view_components(arr[..., 3] >= 128)) != 4:
                pil_clean = clean_background(
                    pil,
                    clean_elevation_holes=clean_elevation_holes,
                )
                arr = np.asarray(pil_clean, dtype=np.uint8)
    else:
        arr = rgba_raw.copy()

    solid = arr[..., 3] >= 128
    comps = _find_four_view_components(solid)
    if len(comps) != 4:
        raise ValueError(
            f"Expected 4 view components [TOP, SIDE, FRONT, BACK], found {len(comps)} "
            f"(bboxes={[c['bbox'] for c in comps]})."
        )

    raw_bboxes: list[tuple[int, int, int, int]] = []
    extracted: list[np.ndarray] = []
    for comp in comps:
        x0, y0, x1, y1 = comp["bbox"]
        raw_bboxes.append((x0, y0, x1, y1))
        sub = arr[y0:y1, x0:x1].copy()
        in_comp = (comp["labels_map"][y0:y1, x0:x1] == comp["label"]) & (sub[..., 3] >= 128)
        sub[~in_comp] = (0, 0, 0, 0)
        sub[in_comp, 3] = 255
        extracted.append(sub)

    top_v, side_v, front_v, back_v = extracted

    # Ensure SIDE always faces LEFT (col 0 = FRONT / nose, col D-1 = BACK / tail)
    if str(side_nose or "left").strip().lower() == "right":
        side_v = side_v[:, ::-1, :].copy()

    # Determine canonical (orig_W, orig_D, orig_H)
    orig_D, orig_W = top_v.shape[:2]
    sh, sw = side_v.shape[:2]
    fh, fw = front_v.shape[:2]
    bh, bw = back_v.shape[:2]

    # When FRONT/BACK widths already match TOP width (all standard sheets), preserve exact H;
    # for unscaled raw renders whose views have different pixel scales, normalize H via aspect ratio.
    width_diff_ratio = max(abs(fw - orig_W), abs(bw - orig_W)) / float(max(1, orig_W))
    if width_diff_ratio <= 0.05:
        orig_H = int(round(np.median([sh, fh, bh])))
    else:
        avg_aspect = 0.5 * ((fh / max(1.0, float(fw))) + (bh / max(1.0, float(bw))))
        orig_H = max(8, int(round(avg_aspect * orig_W)))

    top_v = resize_hard_alpha(top_v, orig_D, orig_W)
    side_v = resize_hard_alpha(side_v, orig_H, orig_D)
    front_v = resize_hard_alpha(front_v, orig_H, orig_W)
    back_v = resize_hard_alpha(back_v, orig_H, orig_W)

    # Apply per-view integer (dx, dy) alignment offsets at canonical 1.0x resolution
    offsets = _normalize_offsets(view_offsets)
    canon_views = [
        _shift_view(top_v, offsets[0][0], offsets[0][1]),
        _shift_view(side_v, offsets[1][0], offsets[1][1]),
        _shift_view(front_v, offsets[2][0], offsets[2][1]),
        _shift_view(back_v, offsets[3][0], offsets[3][1]),
    ]

    # Optional automatic FRONT/BACK X-alignment when BACK offset is unedited ([0, 0])
    if bool(auto_align_fb) and offsets[3] == (0, 0):
        align = _compute_fb_alignment(canon_views[2], canon_views[3], max_shift=8)
        if align["back_dx"] != 0 and (align["iou_after"] > align["iou_before"] + 0.03):
            canon_views[3] = _shift_view(canon_views[3], align["back_dx"], align["back_dy"])

    # Smart Draft Rule: ONLY downsample when quality=="draft" AND orig_W > 112
    q_mode = str(quality or "bake").strip().lower()
    if q_mode == "draft" and orig_W > 112:
        scale_used = 0.5
        W = max(1, int(round(orig_W * 0.5)))
        D = max(1, int(round(orig_D * 0.5)))
        H = max(1, int(round(orig_H * 0.5)))
        work_views = [
            resize_hard_alpha(canon_views[0], D, W),
            resize_hard_alpha(canon_views[1], H, D),
            resize_hard_alpha(canon_views[2], H, W),
            resize_hard_alpha(canon_views[3], H, W),
        ]
    else:
        scale_used = 1.0
        W, D, H = orig_W, orig_D, orig_H
        work_views = canon_views

    return ViewBundle(
        views=work_views,
        W=int(W),
        D=int(D),
        H=int(H),
        orig_W=int(orig_W),
        orig_D=int(orig_D),
        orig_H=int(orig_H),
        scale_used=float(scale_used),
        had_bg=had_bg,
        raw_bboxes=raw_bboxes,
    )
