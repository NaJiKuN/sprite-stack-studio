"""4-bit Material LUT, Heuristic Classifier, and Portable Octahedral Normal Encoding.

Implements Gate 1.1 / 1.2 of the frozen VoxelStack Dual-Mode contract:
- 16-entry MaterialLUT (roughness, specular, metallic, fresnel) packed as 16x4 float32.
- Fast vectorized 4-bit Material ID heuristic classifier with optional 2D/3D override.
- Exact Cigolle-et-al. Octahedral unit normal encode/decode matching WebGL2 & Godot 4 (<0.5 deg error).
"""

from __future__ import annotations

import struct
from typing import Any

import numpy as np

# 16 canonical material classes (4-bit MaterialID in 0..15)
# Each tuple: (id, name, roughness, specular, metallic, fresnel)
DEFAULT_MATERIAL_SPECS: tuple[tuple[int, str, float, float, float, float], ...] = (
    (0, "Matte Armor", 0.82, 0.15, 0.05, 0.04),
    (1, "Painted Steel", 0.58, 0.35, 0.25, 0.08),
    (2, "Brushed Metal", 0.38, 0.65, 0.78, 0.18),
    (3, "Polished Chrome", 0.16, 0.92, 0.95, 0.32),
    (4, "Glass / Canopy", 0.12, 0.90, 0.10, 0.55),
    (5, "Rubber / Treads", 0.92, 0.06, 0.00, 0.02),
    (6, "Concrete / Stone", 0.88, 0.08, 0.00, 0.03),
    (7, "Sand / Dirt", 0.94, 0.04, 0.00, 0.02),
    (8, "Foliage / Organic", 0.78, 0.12, 0.00, 0.05),
    (9, "Wood / Crate", 0.80, 0.14, 0.00, 0.04),
    (10, "Wet / Gloss", 0.20, 0.85, 0.05, 0.45),
    (11, "Ceramic / Composite", 0.42, 0.52, 0.12, 0.14),
    (12, "Dark Gunmetal", 0.46, 0.55, 0.72, 0.16),
    (13, "Copper / Brass", 0.34, 0.72, 0.88, 0.22),
    (14, "Hazard / Plastic", 0.45, 0.42, 0.05, 0.10),
    (15, "Energy / Emissive", 0.15, 0.80, 0.00, 0.30),
)

DEFAULT_MATERIAL_LUT: list[dict[str, Any]] = [
    {
        "id": mid,
        "name": name,
        "roughness": rough,
        "specular": spec,
        "metallic": metal,
        "fresnel": fres,
    }
    for (mid, name, rough, spec, metal, fres) in DEFAULT_MATERIAL_SPECS
]

# Distinct editor preview colors for the 16 Material IDs (RGB hex)
MATERIAL_PREVIEW_COLORS: tuple[str, ...] = (
    "#6b7280",  # 0 Matte Armor
    "#3b82f6",  # 1 Painted Steel
    "#cbd5e1",  # 2 Brushed Metal
    "#f8fafc",  # 3 Polished Chrome
    "#38bdf8",  # 4 Glass / Canopy
    "#1f2937",  # 5 Rubber / Treads
    "#9ca3af",  # 6 Concrete
    "#d6b27a",  # 7 Sand / Dirt
    "#22c55e",  # 8 Foliage
    "#a16207",  # 9 Wood
    "#0ea5e9",  # 10 Wet / Gloss
    "#e2e8f0",  # 11 Ceramic
    "#475569",  # 12 Dark Gunmetal
    "#d97706",  # 13 Copper / Brass
    "#eab308",  # 14 Hazard / Plastic
    "#a855f7",  # 15 Energy / Emissive
)


def _hex_to_rgb_u8(hex_str: str) -> tuple[int, int, int]:
    hx = hex_str.strip().lstrip("#")
    return (int(hx[0:2], 16), int(hx[2:4], 16), int(hx[4:6], 16))


MATERIAL_PREVIEW_COLORS_RGB: tuple[tuple[int, int, int], ...] = tuple(
    _hex_to_rgb_u8(hx) for hx in MATERIAL_PREVIEW_COLORS
)


def decode_material_map_rgba(mat_rgba: np.ndarray, occ: np.ndarray) -> np.ndarray:
    """Decode explicit 4-bit material IDs from an RGBA `@material` / `*_material.png` map.

    Returns an `int16` array matching `occ.shape` where `-1` means unspecified/empty
    and `0..15` means an explicit material ID decoded strictly via:
      1. Exact RGB match in `MATERIAL_PREVIEW_COLORS`, OR
      2. Raw grayscale index (`R == G == B <= 15`)
    on occupied pixels with `alpha > 0` (NO Euclidean nearest-color fallback).
    """
    occ_b = np.asarray(occ, dtype=bool)
    rgba = np.asarray(mat_rgba, dtype=np.uint8)
    if rgba.shape[:-1] != occ_b.shape:
        raise ValueError(f"Material map spatial shape {rgba.shape[:-1]} != occ shape {occ_b.shape}")
    if rgba.ndim < 2 or rgba.shape[-1] < 3:
        raise ValueError(f"Expected trailing channel dim >= 3 for mat_rgba, got {rgba.shape}")

    out = np.full(occ_b.shape, -1, dtype=np.int16)
    active = occ_b & (rgba[..., 3] > 0) if rgba.shape[-1] >= 4 else occ_b
    if not active.any():
        return out

    px = rgba[active, :3]
    res = np.full(px.shape[0], -1, dtype=np.int16)

    gray_mask = (px[:, 0] == px[:, 1]) & (px[:, 1] == px[:, 2]) & (px[:, 0] <= 15)
    if gray_mask.any():
        res[gray_mask] = px[gray_mask, 0].astype(np.int16)

    for mid, (lr, lg, lb) in enumerate(MATERIAL_PREVIEW_COLORS_RGB):
        hit = (px[:, 0] == lr) & (px[:, 1] == lg) & (px[:, 2] == lb)
        if hit.any():
            res[hit] = mid

    out[active] = res
    return out


def encode_material_preview_rgba(material_ids: np.ndarray, occ: np.ndarray) -> np.ndarray:
    """Encode 4-bit material IDs `(0..15)` into exact `MATERIAL_PREVIEW_COLORS` RGBA `(..., 4)`."""
    occ_b = np.asarray(occ, dtype=bool)
    mids = np.clip(np.asarray(material_ids, dtype=np.int32), 0, 15)
    out = np.zeros(occ_b.shape + (4,), dtype=np.uint8)
    if not occ_b.any():
        return out
    lut = np.asarray(MATERIAL_PREVIEW_COLORS_RGB, dtype=np.uint8)
    out[occ_b, :3] = lut[mids[occ_b]]
    out[occ_b, 3] = 255
    return out


def default_material_lut_array() -> np.ndarray:
    """Return canonical (16, 4) float32 MaterialLUT [roughness, specular, metallic, fresnel]."""
    arr = np.zeros((16, 4), dtype=np.float32)
    for mid, _name, rough, spec, metal, fres in DEFAULT_MATERIAL_SPECS:
        arr[mid] = (rough, spec, metal, fres)
    return arr


def normalize_material_lut(lut: Any | None = None) -> np.ndarray:
    """Normalize a list-of-dicts or ndarray into a (16, 4) float32 MaterialLUT."""
    base = default_material_lut_array()
    if lut is None:
        return base
    if isinstance(lut, np.ndarray):
        arr = np.asarray(lut, dtype=np.float32)
        if arr.shape == (16, 4):
            return np.clip(arr, 0.0, 1.0).astype(np.float32, copy=True)
        return base
    if isinstance(lut, (list, tuple)):
        for idx, item in enumerate(lut[:16]):
            if isinstance(item, dict):
                mid = int(item.get("id", idx))
                if 0 <= mid < 16:
                    base[mid, 0] = float(np.clip(float(item.get("roughness", base[mid, 0])), 0.0, 1.0))
                    base[mid, 1] = float(np.clip(float(item.get("specular", base[mid, 1])), 0.0, 1.0))
                    base[mid, 2] = float(np.clip(float(item.get("metallic", base[mid, 2])), 0.0, 1.0))
                    base[mid, 3] = float(np.clip(float(item.get("fresnel", base[mid, 3])), 0.0, 1.0))
            elif isinstance(item, (list, tuple)) and len(item) >= 4:
                base[idx] = np.clip([float(item[0]), float(item[1]), float(item[2]), float(item[3])], 0.0, 1.0)
    return base


def pack_material_lut_bytes(lut: Any | None = None) -> bytes:
    """Pack (16, 4) float32 MaterialLUT into exactly 256 little-endian bytes."""
    arr = normalize_material_lut(lut)
    return struct.pack("<64f", *arr.ravel().tolist())


def unpack_material_lut_bytes(buf: bytes) -> np.ndarray:
    """Unpack 256 little-endian bytes into (16, 4) float32 MaterialLUT."""
    if len(buf) < 256:
        raise ValueError(f"MaterialLUT buffer too short: {len(buf)} < 256")
    vals = struct.unpack("<64f", buf[:256])
    return np.asarray(vals, dtype=np.float32).reshape((16, 4))


def _rgb_to_hsv_1d(rgb: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Vectorized float32 RGB (N, 3) in [0, 1] -> (H_deg [0, 360), S [0, 1], V [0, 1])."""
    r, g, b = rgb[:, 0], rgb[:, 1], rgb[:, 2]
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


def classify_material_ids(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    emissive_mask: np.ndarray | None = None,
    team_mask: np.ndarray | None = None,
    normals: np.ndarray | None = None,
    user_material_override: np.ndarray | None = None,
    *,
    conservative: bool = False,
) -> np.ndarray:
    """Heuristically classify occupied voxels into 4-bit Material IDs (uint8 in 0..15).

    Args:
        occ: Boolean occupancy (Z, D, W).
        base_rgb: Unlit RGB (Z, D, W, 3) float32 [0..1] or uint8 [0..255].
        emissive_mask: Optional float32 [0..1] (Z, D, W).
        team_mask: Optional float32 [0..1] (Z, D, W).
        normals: Optional float32 (Z, D, W, 3).
        user_material_override: Optional int16/int8 (Z, D, W) where >= 0 overrides class ID (0..15), < 0 means auto.
        conservative: If True (used for 2D slice / .aseprite imports), avoid aggressive albedo
            guesses so bright white/gray/olive armor stays `0` (Matte Armor) instead of
            being falsely tagged as chrome/foliage; `team_mask`, `emissive_mask`, and
            explicit `user_material_override` still apply with override taking absolute priority.

    Returns:
        uint8 array of shape (Z, D, W) with values in 0..15 (0 on empty voxels).
    """
    occ_b = np.asarray(occ, dtype=bool)
    Z, D, W = occ_b.shape
    out = np.zeros((Z, D, W), dtype=np.uint8)
    zz, yy, xx = np.nonzero(occ_b)
    if zz.size == 0:
        return out

    mat = np.zeros(zz.size, dtype=np.uint8)  # 0 = Matte Armor default

    if not conservative:
        rgb = np.asarray(base_rgb[zz, yy, xx], dtype=np.float32)
        if rgb.size > 0 and float(np.max(rgb)) > 1.5:
            rgb = rgb * np.float32(1.0 / 255.0)
        rgb = np.clip(rgb, 0.0, 1.0)

        h, s, v = _rgb_to_hsv_1d(rgb)

        # Low saturation structural & metallic classes
        low_sat = s < 0.18
        mat[low_sat & (v >= 0.78)] = 3   # Polished Chrome
        mat[low_sat & (v >= 0.55) & (v < 0.78)] = 2  # Brushed Metal
        mat[low_sat & (v >= 0.34) & (v < 0.55)] = 6  # Concrete / Stone
        mat[low_sat & (v >= 0.19) & (v < 0.34)] = 12 # Dark Gunmetal

        # Very dark rubber/treads near base vs gunmetal upper
        very_dark = (v < 0.19) & (s < 0.25)
        z_frac = zz.astype(np.float32) / float(max(1, Z))
        mat[very_dark & (z_frac < 0.38)] = 5   # Rubber / Treads
        mat[very_dark & (z_frac >= 0.38)] = 12 # Dark Gunmetal

        # Warm metallic copper / brass & wood / sand / hazard
        mat[(h >= 24.0) & (h <= 48.0) & (s >= 0.42) & (v >= 0.46)] = 13  # Copper / Brass
        mat[(h >= 48.0) & (h <= 65.0) & (s >= 0.55) & (v >= 0.55)] = 14  # Hazard / Plastic
        mat[(h >= 25.0) & (h <= 46.0) & (s >= 0.18) & (s < 0.42) & (v >= 0.48)] = 7  # Sand / Dirt
        mat[(h >= 16.0) & (h <= 38.0) & (s >= 0.32) & (v >= 0.22) & (v < 0.46)] = 9  # Wood / Crate

        # Foliage / Organic green
        mat[(h >= 78.0) & (h <= 155.0) & (s >= 0.28) & (v >= 0.18) & (v < 0.62)] = 8

        # Glass / Canopy (bluish-cyan moderately saturated smooth upper faces)
        glass = (h >= 182.0) & (h <= 228.0) & (s >= 0.24) & (v >= 0.42) & (z_frac >= 0.32)
        if normals is not None and normals.shape == (Z, D, W, 3):
            nz = normals[zz, yy, xx, 2]
            glass &= nz > -0.1
        mat[glass] = 4

    # Painted Steel for team-colored regions
    if team_mask is not None:
        tm = np.asarray(team_mask[zz, yy, xx], dtype=np.float32)
        mat[tm > 0.35] = 1

    # Energy / Emissive overrides all heuristic surface materials
    if emissive_mask is not None:
        em = np.asarray(emissive_mask[zz, yy, xx], dtype=np.float32)
        mat[em > 0.35] = 15

    # Explicit user brush override takes absolute priority
    if user_material_override is not None and user_material_override.shape == (Z, D, W):
        ov = np.asarray(user_material_override[zz, yy, xx])
        has_ov = ov >= 0
        if np.any(has_ov):
            mat[has_ov] = np.clip(ov[has_ov], 0, 15).astype(np.uint8)

    out[zz, yy, xx] = mat
    return out


def encode_octahedral_u8(normals: np.ndarray) -> np.ndarray:
    """Encode unit 3D float32 normals `(..., 3)` into uint8 Octahedral `(..., 2)`.

    Exact portable mapping matching GLSL ES 3.00 and Godot 4 shaders (<0.5 deg error).
    """
    n = np.asarray(normals, dtype=np.float32)
    if n.shape[-1] != 3:
        raise ValueError(f"Expected trailing dimension 3 for normals, got {n.shape}")

    length = np.sqrt(np.sum(n * n, axis=-1, keepdims=True))
    safe = length > 1e-6
    unit = np.where(safe, n / np.where(safe, length, 1.0), np.array([0.0, 0.0, 1.0], dtype=np.float32))

    nx = unit[..., 0]
    ny = unit[..., 1]
    nz = unit[..., 2]

    l1 = np.maximum(np.abs(nx) + np.abs(ny) + np.abs(nz), 1e-6)
    ox = nx / l1
    oy = ny / l1

    neg_z = nz < 0.0
    sx = np.where(ox >= 0.0, 1.0, -1.0)
    sy = np.where(oy >= 0.0, 1.0, -1.0)
    ox_wrap = (1.0 - np.abs(oy)) * sx
    oy_wrap = (1.0 - np.abs(ox)) * sy

    ox = np.where(neg_z, ox_wrap, ox)
    oy = np.where(neg_z, oy_wrap, oy)

    # Cigolle et al. (JCGT 2014) Oct-Precise: evaluate the 4 neighboring uint8 corners
    # at encode time and pick the one maximizing dot(unit, decoded) — zero decode cost!
    fx_q = np.clip((ox * 0.5 + 0.5) * 255.0, 0.0, 255.0)
    fy_q = np.clip((oy * 0.5 + 0.5) * 255.0, 0.0, 255.0)
    bx = np.floor(fx_q).astype(np.int32)
    by = np.floor(fy_q).astype(np.int32)

    best_dot = np.full(unit.shape[:-1], -2.0, dtype=np.float32)
    best_x = np.clip(np.round(fx_q), 0, 255).astype(np.uint8)
    best_y = np.clip(np.round(fy_q), 0, 255).astype(np.uint8)

    for dx in (0, 1):
        cx = np.clip(bx + dx, 0, 255).astype(np.uint8)
        for dy in (0, 1):
            cy = np.clip(by + dy, 0, 255).astype(np.uint8)
            cand_u8 = np.stack((cx, cy), axis=-1)
            cand_n = decode_octahedral_u8(cand_u8)
            d = np.sum(unit * cand_n, axis=-1)
            better = d > best_dot
            best_dot = np.where(better, d, best_dot)
            best_x = np.where(better, cx, best_x)
            best_y = np.where(better, cy, best_y)

    u8 = np.empty(n.shape[:-1] + (2,), dtype=np.uint8)
    u8[..., 0] = best_x
    u8[..., 1] = best_y
    return u8


def decode_octahedral_u8(oct_u8: np.ndarray) -> np.ndarray:
    """Decode uint8 Octahedral `(..., 2)` back to unit 3D float32 normals `(..., 3)`."""
    o = np.asarray(oct_u8, dtype=np.float32)
    if o.shape[-1] != 2:
        raise ValueError(f"Expected trailing dimension 2 for oct_u8, got {o.shape}")

    fx = o[..., 0] * (2.0 / 255.0) - 1.0
    fy = o[..., 1] * (2.0 / 255.0) - 1.0
    fz = 1.0 - np.abs(fx) - np.abs(fy)

    neg = fz < 0.0
    t = np.maximum(-fz, 0.0)
    nx = np.where(neg, fx + np.where(fx >= 0.0, -t, t), fx)
    ny = np.where(neg, fy + np.where(fy >= 0.0, -t, t), fy)
    nz = fz

    vec = np.stack((nx, ny, nz), axis=-1)
    length = np.sqrt(np.sum(vec * vec, axis=-1, keepdims=True))
    return vec / np.maximum(length, 1e-6)
