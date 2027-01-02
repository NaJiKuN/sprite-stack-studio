"""Zero-LLM Single-PNG Extrusion & Deterministic 4-Frame Breathing Idle (`v1.7.2-s2`).

Pure Python stdlib + NumPy + Pillow only (zero SciPy / zero ML dependencies).
Clean-Room MIT Attribution: Accent-preserving majority binning, weighted farthest-point
quantization, exact 2D Euclidean Distance Transform + Union of Inscribed Balls organic
extrusion, and DP seam-carving `breathing_idle_4f` are cleanly inspired by
`linyshdhhcb/PixelForge` (`v0.3.6`, MIT).
"""

from __future__ import annotations

import math
import os
import re
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .csg_voxel import (
    CompiledCsgPart,
    compiled_csg_to_vsvox_bytes,
    label_connected_components_3d,
    weld_voxel_gaps,
)
from .image_safety import open_image_safe
from .palette import rgb_u8_to_oklab
from .vsvox import write_vsvox_file, write_vsvox_manifest

_SAFE_ID_RE = re.compile(r"[^a-zA-Z0-9_-]+")
_INF = 1e20


def _safe_id(raw: str) -> str:
    cleaned = _SAFE_ID_RE.sub("_", str(raw or "").strip()).strip("_")
    return cleaned[:64] if cleaned else "png_asset"


def label_connected_components_2d(mask: np.ndarray, *, connectivity: int = 4) -> tuple[np.ndarray, int]:
    """Label 2D connected components (4-connected default) in pure Python + NumPy."""
    m = np.asarray(mask, dtype=bool)
    h, w = m.shape
    labels = np.zeros((h, w), dtype=np.int32)
    if not m.any():
        return labels, 0
    nbrs = ((-1, 0), (1, 0), (0, -1), (0, 1)) if connectivity == 4 else (
        (-1, 0), (1, 0), (0, -1), (0, 1), (-1, -1), (-1, 1), (1, -1), (1, 1)
    )
    cur = 0
    ys, xs = np.nonzero(m)
    for y0, x0 in zip(ys.tolist(), xs.tolist()):
        if labels[y0, x0] != 0:
            continue
        cur += 1
        stack = [(y0, x0)]
        labels[y0, x0] = cur
        while stack:
            y, x = stack.pop()
            for dy, dx in nbrs:
                ny, nx = y + dy, x + dx
                if 0 <= ny < h and 0 <= nx < w and m[ny, nx] and labels[ny, nx] == 0:
                    labels[ny, nx] = cur
                    stack.append((ny, nx))
    return labels, cur


def _fh_edt_1d(f: np.ndarray) -> np.ndarray:
    """Felzenszwalb-Huttenlocher exact O(N) 1D lower-envelope squared Euclidean distance transform."""
    n = int(f.shape[0])
    if n == 0:
        return np.zeros((0,), dtype=np.float64)
    v = np.zeros(n, dtype=np.int64)
    z = np.empty(n + 1, dtype=np.float64)
    k = 0
    v[0] = 0
    z[0] = -_INF
    z[1] = _INF
    for q in range(1, n):
        fq = float(f[q])
        while True:
            vk = int(v[k])
            s = ((fq + q * q) - (float(f[vk]) + vk * vk)) / (2.0 * (q - vk))
            if s <= z[k]:
                k -= 1
                if k < 0:
                    k = 0
                    break
            else:
                break
        k += 1
        v[k] = q
        z[k] = s
        z[k + 1] = _INF

    out = np.empty(n, dtype=np.float64)
    k = 0
    for q in range(n):
        while z[k + 1] < q:
            k += 1
        dq = q - int(v[k])
        out[q] = dq * dq + float(f[int(v[k])])
    return out


def exact_edt_2d_sq(fg_mask: np.ndarray) -> np.ndarray:
    """Exact 2D squared Euclidean Distance Transform to nearest background pixel (Felzenszwalb-Huttenlocher).

    Pads by 1 transparent pixel outside image bounds so border foreground pixels have distance 1.
    Returns `(H, W)` float32 array of exact squared Euclidean distances (`0.0` outside foreground).
    """
    m = np.asarray(fg_mask, dtype=bool)
    h, w = m.shape
    if h == 0 or w == 0 or not m.any():
        return np.zeros((h, w), dtype=np.float32)

    pad = np.pad(m, 1, mode="constant", constant_values=False)
    hp, wp = pad.shape
    g = np.where(pad, _INF, 0.0)
    tmp = np.empty((hp, wp), dtype=np.float64)
    for x in range(wp):
        tmp[:, x] = _fh_edt_1d(g[:, x])
    dt2 = np.empty((hp, wp), dtype=np.float64)
    for y in range(hp):
        dt2[y, :] = _fh_edt_1d(tmp[y, :])
    return dt2[1:-1, 1:-1].astype(np.float32)


def _union_of_inscribed_balls_max_z2(r_sq_2d: np.ndarray) -> np.ndarray:
    """Compute exact 2D upper envelope `U(y, x) = max_{(y0,x0)} [r_sq(y0,x0) - (y-y0)^2 - (x-x0)^2]`.

    Uses exact negation duality with Felzenszwalb-Huttenlocher lower envelope:
    `max[r^2 - d^2] = -min[(-r^2) + d^2]`.
    """
    h, w = r_sq_2d.shape
    if h == 0 or w == 0:
        return np.zeros((h, w), dtype=np.float32)
    f = np.where(r_sq_2d > 0.0, -r_sq_2d.astype(np.float64), _INF)
    tmp = np.empty((h, w), dtype=np.float64)
    for x in range(w):
        tmp[:, x] = _fh_edt_1d(f[:, x])
    env = np.empty((h, w), dtype=np.float64)
    for y in range(h):
        env[y, :] = _fh_edt_1d(tmp[y, :])
    return np.maximum(0.0, -env).astype(np.float32)


def accent_preserving_majority_bin(
    rgba_hw4: np.ndarray,
    *,
    target_max_dim: int = 32,
    alpha_threshold: int = 128,
) -> tuple[np.ndarray, np.ndarray]:
    """Downscale an RGBA silhouette to `<= target_max_dim` preserving rare high-contrast accent pixels.

    Inside each source bin, picks the majority foreground color UNLESS a rare high-contrast accent
    (`global_share <= 0.08`, `bin_share >= 0.15`, `L1 RGB >= 60` from bin mode) is present —
    keeping eyes, visors, buckles, and gems crisp instead of washing them out.
    """
    arr = np.asarray(rgba_hw4, dtype=np.uint8)
    h, w = arr.shape[:2]
    fg_full = arr[..., 3] >= int(alpha_threshold)
    if not fg_full.any():
        raise ValueError("Input PNG has 0 opaque foreground pixels.")

    # Crop tight bounding box
    ys, xs = np.nonzero(fg_full)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    crop_rgb = arr[y0:y1, x0:x1, :3]
    crop_fg = fg_full[y0:y1, x0:x1]
    ch, cw = crop_fg.shape

    max_dim = max(4, min(128, int(target_max_dim)))
    if max(ch, cw) <= max_dim:
        return crop_fg.copy(), crop_rgb.copy()

    scale = max_dim / float(max(ch, cw))
    th = max(2, int(round(ch * scale)))
    tw = max(2, int(round(cw * scale)))

    # Global foreground color frequencies for accent identification
    fg_rgb_all = crop_rgb[crop_fg]
    total_fg = max(1, int(fg_rgb_all.shape[0]))
    packed_all = (
        (fg_rgb_all[:, 0].astype(np.int32) << 16)
        | (fg_rgb_all[:, 1].astype(np.int32) << 8)
        | fg_rgb_all[:, 2].astype(np.int32)
    )
    u_glob, c_glob = np.unique(packed_all, return_counts=True)
    global_share = {int(k): float(c) / float(total_fg) for k, c in zip(u_glob.tolist(), c_glob.tolist())}

    out_fg = np.zeros((th, tw), dtype=bool)
    out_rgb = np.zeros((th, tw, 3), dtype=np.uint8)

    y_edges = np.linspace(0, ch, th + 1)
    x_edges = np.linspace(0, cw, tw + 1)
    for by in range(th):
        sy0 = int(math.floor(y_edges[by]))
        sy1 = max(sy0 + 1, int(math.ceil(y_edges[by + 1])))
        for bx in range(tw):
            sx0 = int(math.floor(x_edges[bx]))
            sx1 = max(sx0 + 1, int(math.ceil(x_edges[bx + 1])))
            sub_fg = crop_fg[sy0:sy1, sx0:sx1]
            fg_cnt = int(sub_fg.sum())
            bin_area = max(1, int(sub_fg.size))
            if fg_cnt * 2 < bin_area and fg_cnt == 0:
                continue
            if fg_cnt / float(bin_area) < 0.35:
                continue
            out_fg[by, bx] = True
            sub_cols = crop_rgb[sy0:sy1, sx0:sx1][sub_fg]
            pk = (
                (sub_cols[:, 0].astype(np.int32) << 16)
                | (sub_cols[:, 1].astype(np.int32) << 8)
                | sub_cols[:, 2].astype(np.int32)
            )
            uk, ck = np.unique(pk, return_counts=True)
            mode_idx = int(np.argmax(ck))
            mode_pk = int(uk[mode_idx])
            mr, mg, mb = (mode_pk >> 16) & 0xFF, (mode_pk >> 8) & 0xFF, mode_pk & 0xFF

            # Check for rare high-contrast accent color in this bin
            best_pk = mode_pk
            best_accent_score = -1.0
            for k_val, k_cnt in zip(uk.tolist(), ck.tolist()):
                if k_val == mode_pk:
                    continue
                b_share = k_cnt / float(fg_cnt)
                g_share = global_share.get(k_val, 1.0)
                if b_share >= 0.15 and g_share <= 0.08:
                    kr, kg, kb = (k_val >> 16) & 0xFF, (k_val >> 8) & 0xFF, k_val & 0xFF
                    l1 = abs(kr - mr) + abs(kg - mg) + abs(kb - mb)
                    if l1 >= 60:
                        score = float(l1) * (0.5 + b_share)
                        if score > best_accent_score:
                            best_accent_score = score
                            best_pk = k_val

            out_rgb[by, bx] = (
                (best_pk >> 16) & 0xFF,
                (best_pk >> 8) & 0xFF,
                best_pk & 0xFF,
            )

    return out_fg, out_rgb


def weighted_farthest_point_quantize(
    fg_mask: np.ndarray,
    rgb_hw3: np.ndarray,
    *,
    max_colors: int = 16,
) -> tuple[np.ndarray, np.ndarray]:
    """Quantize foreground RGB colors to `<= max_colors` original source colors (zero mid-gray averages)."""
    m = np.asarray(fg_mask, dtype=bool)
    rgb = np.asarray(rgb_hw3, dtype=np.uint8)
    out = rgb.copy()
    pts = rgb[m]
    if pts.shape[0] == 0:
        return out, np.zeros((0, 3), dtype=np.uint8)

    k_cap = max(2, min(255, int(max_colors)))
    pk = (pts[:, 0].astype(np.int32) << 16) | (pts[:, 1].astype(np.int32) << 8) | pts[:, 2].astype(np.int32)
    uniq_pk, inv, counts = np.unique(pk, return_inverse=True, return_counts=True)
    uniq_rgb = np.stack(((uniq_pk >> 16) & 0xFF, (uniq_pk >> 8) & 0xFF, uniq_pk & 0xFF), axis=-1).astype(np.uint8)
    if uniq_rgb.shape[0] <= k_cap:
        return out, uniq_rgb

    uniq_lab = rgb_u8_to_oklab(uniq_rgb)
    weights = np.power(counts.astype(np.float64), 0.35)
    seed = int(np.argmax(counts))
    chosen: list[int] = [seed]
    d0 = uniq_lab - uniq_lab[seed : seed + 1]
    min_d2 = np.sum(d0 * d0, axis=1).astype(np.float64)
    min_d2[seed] = -1.0

    for _ in range(k_cap - 1):
        scores = np.sqrt(np.maximum(min_d2, 0.0)) * weights
        scores[chosen] = -1.0
        nxt = int(np.argmax(scores))
        chosen.append(nxt)
        dn = uniq_lab - uniq_lab[nxt : nxt + 1]
        min_d2 = np.minimum(min_d2, np.sum(dn * dn, axis=1).astype(np.float64))
        min_d2[nxt] = -1.0

    c_arr = np.asarray(chosen, dtype=np.int64)
    pal_rgb = uniq_rgb[c_arr]
    pal_lab = uniq_lab[c_arr]
    d2_all = np.sum((uniq_lab[:, None, :] - pal_lab[None, :, :]) ** 2, axis=2)
    nearest = np.argmin(d2_all, axis=1)
    mapped_pts = pal_rgb[nearest[inv]]
    out[m] = mapped_pts
    return out, pal_rgb


def extrude_png_to_vsvox(
    png_path: str | os.PathLike[str],
    out_dir: str | os.PathLike[str],
    *,
    asset_id: str | None = None,
    target_size: int = 32,
    max_depth: int = 12,
    max_colors: int = 16,
    thickness_profile: str = "rounded",
    back_fill: str = "mirrored",
    weld_gaps: int = 1,
    ao_strength: float = 0.35,
) -> dict[str, Any]:
    """Deterministically extrude a single RGBA PNG silhouette into a `.vsvox` asset (zero LLM)."""
    src = Path(png_path).expanduser().resolve()
    if not src.is_file():
        raise FileNotFoundError(f"PNG file not found: {src}")
    profile = str(thickness_profile or "rounded").strip().lower()
    if profile not in ("bevel", "rounded"):
        raise ValueError(f"thickness_profile must be 'bevel' or 'rounded', got {thickness_profile!r}")
    bfill = str(back_fill or "mirrored").strip().lower()
    if bfill not in ("plain", "mirrored"):
        raise ValueError(f"back_fill must be 'plain' or 'mirrored', got {back_fill!r}")

    aid = _safe_id(asset_id or src.stem)
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    with open_image_safe(src) as im:
        rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8)

    # 1. 4-connected silhouette check on original PNG
    orig_fg = rgba[..., 3] >= 128
    _sil_labels, orig_islands = label_connected_components_2d(orig_fg, connectivity=4)

    # 2. Accent-preserving majority binning
    fg_2d, rgb_2d = accent_preserving_majority_bin(rgba, target_max_dim=int(target_size))
    # 3. Weighted farthest-point quantization using original source colors
    rgb_q, pal_rgb = weighted_farthest_point_quantize(fg_2d, rgb_2d, max_colors=int(max_colors))

    # 4. Exact 2D EDT -> Union of Inscribed Balls (`rounded`) or chamfer (`bevel`)
    H_im, W = fg_2d.shape
    Z = H_im
    # Flip Y so image top row (y=0) maps to voxel top (z=Z-1), image bottom -> z=0
    fg_zx = fg_2d[::-1, :]
    rgb_zx = rgb_q[::-1, :, :]

    edt2 = exact_edt_2d_sq(fg_zx)
    r_px = np.sqrt(np.maximum(edt2, 0.0))
    max_half = max(1, min(int(max_depth) // 2, max(1, int(math.ceil(float(r_px.max()))))))
    r_clamped = np.minimum(r_px, float(max_half))
    D = max(2, 2 * max_half)
    y_mid = (D - 1) * 0.5

    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    if profile == "rounded":
        # Union of Inscribed Balls: exact 2D upper envelope of r_clamped^2 - d^2
        uib_z2 = _union_of_inscribed_balls_max_z2(r_clamped * r_clamped)
        for y in range(D):
            dy = abs(float(y) - y_mid)
            # Ensure center slices always cover the full 2D silhouette even for 1-px thin features
            slice_m = fg_zx & ((uib_z2 >= (dy * dy)) | (dy <= 0.51))
            occ[:, y, :] = slice_m
    else:
        # Linear bevel thickness
        half_d = np.where(fg_zx, np.clip(np.round(r_clamped), 1.0, float(max_half)), 0.0)
        for y in range(D):
            dy = abs(float(y) - y_mid)
            occ[:, y, :] = fg_zx & (dy <= np.maximum(0.51, half_d - 0.25))

    # 5. Back-fill coloring (front is +Y: y >= D // 2, back is -Y: y < D // 2)
    plain_back_rgb = np.clip(np.round(rgb_zx.astype(np.float32) * 0.78), 0, 255).astype(np.uint8)
    for y in range(D):
        m = occ[:, y, :]
        if not m.any():
            continue
        if bfill == "mirrored" or y >= (D // 2):
            rgb[:, y, :][m] = rgb_zx[m]
        else:
            rgb[:, y, :][m] = plain_back_rgb[m]

    # 6. 6-connected topology check + optional gap weld
    _, n_cc_before = label_connected_components_3d(occ, connectivity=6)
    weld_report: dict[str, Any] | None = None
    if n_cc_before > 1 and int(weld_gaps) in (1, 2):
        weld_report = weld_voxel_gaps(occ, rgb, max_gap=int(weld_gaps), max_cells=24)
        occ = weld_report["occ"]
        rgb = weld_report["rgb"]
    _, n_cc_after = label_connected_components_3d(occ, connectivity=6)

    part = CompiledCsgPart(
        part_id=aid,
        parent_id=None,
        parent_idx=-1,
        occ=occ,
        rgb=rgb,
        albedo_ao_rgb=None,
        color_tag_ids=np.zeros((Z, D, W), dtype=np.int16),
        color_tag_names=[aid],
        team_mask=np.zeros((Z, D, W), dtype=np.float32),
        emissive_mask=np.zeros((Z, D, W), dtype=np.float32),
        material_ids=np.full((Z, D, W), -1, dtype=np.int16),
        pivot_xyz=(float(W) * 0.5, float(D) * 0.5, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        floating_components=max(0, n_cc_after - 1),
    )
    bundle = {
        "asset_id": aid,
        "canonical_dz": 1.0,
        "parts": [part],
        "sockets": [],
        "clips": [],
    }
    vs_bytes = compiled_csg_to_vsvox_bytes(
        bundle, ao_strength=float(ao_strength), precompute_df="on", has_true_underside=True
    )
    vs_path = write_vsvox_file(out_path / f"{aid}.vsvox", vs_bytes)
    write_vsvox_manifest(vs_path, vs_bytes)

    return {
        "ok": True,
        "asset_id": aid,
        "vsvox_path": str(vs_path),
        "dims_wdz": [int(W), int(D), int(Z)],
        "voxel_count": int(occ.sum()),
        "palette_colors": int(pal_rgb.shape[0]),
        "thickness_profile": profile,
        "back_fill": bfill,
        "silhouette_islands_2d": int(orig_islands),
        "components_6conn_before": int(n_cc_before),
        "components_6conn_after": int(n_cc_after),
        "weld_report": {
            "welded_islands": int(weld_report["welded_islands"]),
            "bridged_count": len(weld_report["bridged_coords"]),
        }
        if weld_report
        else None,
    }


def generate_breathing_idle_4f(
    png_or_rgba: str | os.PathLike[str] | np.ndarray,
    *,
    out_dir: str | os.PathLike[str] | None = None,
    asset_id: str = "idle",
    alpha_threshold: int = 128,
) -> dict[str, Any]:
    """Deterministic 4-frame pixel breathing idle via pure-NumPy DP horizontal seam carving.

    Finds the minimum-energy horizontal `breathingLine(x)` across the torso band `[25%..65%]` of
    foreground height, shifting pixels strictly above `breathingLine` by `[0, -1, -1, 0]` px while
    keeping feet & lower legs bit-identically anchored.
    """
    if isinstance(png_or_rgba, np.ndarray):
        rgba = np.asarray(png_or_rgba, dtype=np.uint8)
    else:
        with open_image_safe(Path(png_or_rgba).expanduser().resolve()) as im:
            rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8)

    if rgba.ndim != 3 or rgba.shape[2] != 4:
        raise ValueError(f"Expected (H, W, 4) RGBA image, got {rgba.shape}")
    H, W = rgba.shape[:2]
    fg = rgba[..., 3] >= int(alpha_threshold)
    if not fg.any():
        raise ValueError("Cannot generate breathing idle for an empty RGBA sprite.")

    ys = np.nonzero(fg)[0]
    y_top, y_bot = int(ys.min()), int(ys.max())
    fg_h = max(4, y_bot - y_top + 1)
    band_y0 = max(1, y_top + int(round(fg_h * 0.25)))
    band_y1 = min(H - 2, max(band_y0 + 1, y_top + int(round(fg_h * 0.65))))
    bh = band_y1 - band_y0 + 1

    # Compute pixel energy inside torso band: vertical gradient + subtle preference for torso mid-height
    rgb_f = rgba[..., :3].astype(np.float32)
    grad_y = np.zeros((H, W), dtype=np.float32)
    grad_y[1:-1, :] = np.sum(np.abs(rgb_f[2:, :, :] - rgb_f[:-2, :, :]), axis=-1)
    energy = np.where(fg[band_y0 : band_y1 + 1, :], grad_y[band_y0 : band_y1 + 1, :], 0.5).astype(np.float64)
    # Slight quadratic bias toward middle of torso band to keep seam smooth
    mid_r = (bh - 1) * 0.5
    row_bias = 0.05 * ((np.arange(bh, dtype=np.float64) - mid_r) ** 2)
    energy += row_bias[:, None]

    # Left-to-right DP seam carving (`|dy| <= 1` per column)
    dp = np.zeros((bh, W), dtype=np.float64)
    back = np.zeros((bh, W), dtype=np.int32)
    dp[:, 0] = energy[:, 0]
    for x in range(1, W):
        prev = dp[:, x - 1]
        for r in range(bh):
            r_lo = max(0, r - 1)
            r_hi = min(bh - 1, r + 1)
            best_r = r_lo
            best_v = prev[r_lo]
            for cand in range(r_lo + 1, r_hi + 1):
                if prev[cand] < best_v:
                    best_v = prev[cand]
                    best_r = cand
            dp[r, x] = energy[r, x] + best_v
            back[r, x] = best_r

    seam = np.empty(W, dtype=np.int32)
    cur_r = int(np.argmin(dp[:, W - 1]))
    seam[W - 1] = cur_r
    for x in range(W - 2, -1, -1):
        cur_r = int(back[cur_r, x + 1])
        seam[x] = cur_r
    breathing_line = seam + band_y0  # exact y coordinate per column x

    # Pad 1 transparent row at top if foreground touches y=0 so -1 shift never clips head
    pad_top = 1 if y_top == 0 else 0
    if pad_top:
        base = np.zeros((H + 1, W, 4), dtype=np.uint8)
        base[1:, :, :] = rgba
        bline = breathing_line + 1
    else:
        base = rgba.copy()
        bline = breathing_line.copy()
    Hf = base.shape[0]

    shifts = (0, -1, -1, 0)
    frames: list[np.ndarray] = []
    for sh in shifts:
        if sh == 0:
            frames.append(base.copy())
            continue
        fr = base.copy()
        for x in range(W):
            ly = int(bline[x])
            # Shift rows [1..ly-1] up by 1 px into [0..ly-2]; duplicate row ly-1 at ly-1 to seal seam
            if ly >= 2:
                fr[0 : ly - 1, x, :] = base[1:ly, x, :]
                fr[ly - 1, x, :] = base[ly - 1, x, :]
        frames.append(fr)

    sheet_path: str | None = None
    apng_path: str | None = None
    if out_dir is not None:
        od = Path(out_dir).expanduser().resolve()
        od.mkdir(parents=True, exist_ok=True)
        aid = _safe_id(asset_id)
        strip = np.concatenate(frames, axis=1)
        im_s = Image.fromarray(strip, mode="RGBA")
        try:
            sp = od / f"{aid}_breathing_4f.png"
            fd, tmp_s = tempfile.mkstemp(prefix=".breath_", suffix=".png", dir=str(od))
            os.close(fd)
            try:
                im_s.save(tmp_s, format="PNG")
                os.replace(tmp_s, sp)
            except Exception:
                if os.path.exists(tmp_s):
                    os.unlink(tmp_s)
                raise
            sheet_path = str(sp)
        finally:
            im_s.close()

        from .spritesheet_exporter import export_spritesheet_apng

        ap = export_spritesheet_apng(frames, od / f"{aid}_breathing_4f.apng", fps=4.0)
        apng_path = ap["apng_path"]

    return {
        "ok": True,
        "frames": frames,
        "frame_count": 4,
        "frame_size_hw": [int(Hf), int(W)],
        "breathing_line": [int(v) for v in bline.tolist()],
        "sheet_path": sheet_path,
        "apng_path": apng_path,
    }


__all__ = [
    "accent_preserving_majority_bin",
    "exact_edt_2d_sq",
    "extrude_png_to_vsvox",
    "generate_breathing_idle_4f",
    "label_connected_components_2d",
    "weighted_farthest_point_quantize",
]
