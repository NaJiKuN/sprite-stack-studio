"""GPU-safe Sprite-Stack Atlas Packer, VRAM Estimator, and Asset Bundle Exporter."""

from __future__ import annotations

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
