"""Procedural 3D Voxel Tileset Exporter & `vsmap/1` -> Godot 4.4 2D Map Converter (`v1.5.8-s1`).

Generates real 3D voxel tile volumes for Wang-16 cardinal autotiles and canonical Blob-47
(`MATCH_CORNERS_AND_SIDES`) autotiles across all 5 `BIOME_CONFIGS` biomes, bakes seamless
orthographic multi-map atlases (Diffuse, Godot 4 `+cb["up"]` Normal, Depth, 26-neighbor AO)
via vectorized NumPy 3D DDA (`render_parts_orthographic_dda`), and emits standalone or
`res://`-linked Godot 4.4.1 `.tres` `TileSet` and `.tscn` multi-`TileMapLayer` scenes.

Dependencies: Python stdlib, NumPy, and Pillow only.
"""

from __future__ import annotations

import json
import math
import os
import re
import struct
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

from .csg_voxel import CompiledCsgPart, apply_procedural_surface_pattern
from .inverse_ref import (
    _shade_rgb,
    camera_basis_vs,
    linear_to_srgb_u8,
    render_parts_orthographic_dda,
    srgb_u8_to_linear,
)
from .map_builder import (
    BIOME_CONFIGS,
    Q10_SCALE,
    decode_heights_q10_b64,
    decode_splat_rgba8_b64,
    load_rts_map,
)
from .maps import compute_voxel_ao

TILESET_SCHEMA = "voxelstack-tileset/1"
MAP2D_SCHEMA = "voxelstack-map2d/1"

SUPPORTED_BIOMES: tuple[str, ...] = tuple(sorted(BIOME_CONFIGS.keys()))
SUPPORTED_MODES: tuple[str, ...] = ("wang16", "blob47")

FLOOR_H_VOX = 8
TILE_VOX_MIN = 8
TILE_VOX_MAX = 32
FLOORS_MIN = 1
FLOORS_MAX = 3
ATLAS_COLS = 16

# Wang-16 cardinal bitmask (N, E, S, W)
WANG_N = 1
WANG_E = 2
WANG_S = 4
WANG_W = 8
WANG16_MASKS: tuple[int, ...] = tuple(range(16))

# Blob-47 8-neighbor bitmask (N, NE, E, SE, S, SW, W, NW)
BLOB_N = 1
BLOB_NE = 2
BLOB_E = 4
BLOB_SE = 8
BLOB_S = 16
BLOB_SW = 32
BLOB_W = 64
BLOB_NW = 128

_SAFE_NAME_RE = re.compile(r"[^A-Za-z0-9._-]+")


def _safe_name(value: str, fallback: str = "tileset") -> str:
    cleaned = _SAFE_NAME_RE.sub("_", str(value or "").strip()).strip("._-")
    return cleaned or fallback


def canonicalize_blob47_mask(mask8: int) -> int:
    """Reduce any 8-neighbor bitmask to its canonical Blob-47 form.

    A diagonal corner bit is retained if and only if BOTH adjacent cardinal bits are set,
    matching Godot 4 `TileSet.TERRAIN_MODE_MATCH_CORNERS_AND_SIDES`.
    """
    m = int(mask8) & 0xFF
    c = m & (BLOB_N | BLOB_E | BLOB_S | BLOB_W)
    if (m & BLOB_NE) and (c & BLOB_N) and (c & BLOB_E):
        c |= BLOB_NE
    if (m & BLOB_SE) and (c & BLOB_S) and (c & BLOB_E):
        c |= BLOB_SE
    if (m & BLOB_SW) and (c & BLOB_S) and (c & BLOB_W):
        c |= BLOB_SW
    if (m & BLOB_NW) and (c & BLOB_N) and (c & BLOB_W):
        c |= BLOB_NW
    return c


BLOB47_MASKS: tuple[int, ...] = tuple(sorted({canonicalize_blob47_mask(m) for m in range(256)}))
BLOB47_TO_INDEX: dict[int, int] = {m: i for i, m in enumerate(BLOB47_MASKS)}


def _validate_params(biome: str, tile_vox: int, floors: int, mode: str) -> tuple[str, int, int, str]:
    b_key = str(biome or "temperate").strip().lower()
    if b_key not in BIOME_CONFIGS:
        raise ValueError(f"Unsupported biome {biome!r}. Supported: {list(SUPPORTED_BIOMES)}")
    if isinstance(tile_vox, bool) or not isinstance(tile_vox, int) or not (TILE_VOX_MIN <= tile_vox <= TILE_VOX_MAX):
        raise ValueError(f"tile_vox must be an integer in [{TILE_VOX_MIN}..{TILE_VOX_MAX}], got {tile_vox!r}")
    if isinstance(floors, bool) or not isinstance(floors, int) or not (FLOORS_MIN <= floors <= FLOORS_MAX):
        raise ValueError(f"floors must be an integer in [{FLOORS_MIN}..{FLOORS_MAX}], got {floors!r}")
    m_key = str(mode or "wang16").strip().lower()
    if m_key not in SUPPORTED_MODES:
        raise ValueError(f"Unsupported mode {mode!r}. Supported: {list(SUPPORTED_MODES)}")
    return b_key, tile_vox, floors, m_key


def _lin_to_u8(rgb: list[float] | tuple[float, float, float]) -> np.ndarray:
    arr = np.clip(np.asarray(rgb[:3], dtype=np.float32), 0.0, 1.0)
    return np.clip(np.round(arr * 255.0), 0.0, 255.0).astype(np.uint8)


def _scale_u8(rgb_u8: np.ndarray, factor: float, tint: tuple[float, float, float] = (1.0, 1.0, 1.0)) -> np.ndarray:
    f = rgb_u8.astype(np.float32) * float(factor) * np.asarray(tint, dtype=np.float32)
    return np.clip(np.round(f), 0.0, 255.0).astype(np.uint8)


def _biome_palette(biome: str) -> dict[str, Any]:
    cfg = BIOME_CONFIGS[biome]
    cols = cfg["colors"]
    c0 = _lin_to_u8(cols["c0"])  # primary ground
    c1 = _lin_to_u8(cols["c1"])  # secondary ground / shore
    c2 = _lin_to_u8(cols["c2"])  # cliff rock
    c3 = _lin_to_u8(cols["c3"])  # road / bridge stone

    if biome == "arctic":
        water_deep = np.array([46, 88, 126], dtype=np.uint8)
        water_shallow = np.array([104, 152, 186], dtype=np.uint8)
        foam = np.array([220, 236, 248], dtype=np.uint8)
    elif biome == "desert":
        water_deep = np.array([38, 108, 134], dtype=np.uint8)
        water_shallow = np.array([76, 156, 168], dtype=np.uint8)
        foam = np.array([226, 218, 194], dtype=np.uint8)
    elif biome == "archipelago":
        water_deep = np.array([24, 96, 138], dtype=np.uint8)
        water_shallow = np.array([58, 164, 178], dtype=np.uint8)
        foam = np.array([216, 240, 242], dtype=np.uint8)
    elif biome == "urban_ruins":
        water_deep = np.array([42, 62, 74], dtype=np.uint8)
        water_shallow = np.array([76, 102, 112], dtype=np.uint8)
        foam = np.array([172, 184, 188], dtype=np.uint8)
    else:  # temperate
        water_deep = np.array([32, 86, 128], dtype=np.uint8)
        water_shallow = np.array([68, 142, 168], dtype=np.uint8)
        foam = np.array([206, 230, 238], dtype=np.uint8)

    return {
        "ground": c0,
        "ground_alt": c1,
        "cliff": c2,
        "cliff_dark": _scale_u8(c2, 0.72),
        "cliff_mid": _scale_u8(c2, 0.96),
        "cliff_light": _scale_u8(c2, 1.24),
        "cliff_lip": _scale_u8(c0, 1.12),
        "road": c3,
        "road_curb": _scale_u8(c2, 0.88),
        "road_hi": _scale_u8(c3, 1.16),
        "bridge_stone": _scale_u8(c3, 1.04),
        "bridge_trim": _scale_u8(c3, 1.26),
        "bridge_shadow": _scale_u8(c2, 0.68),
        "water_deep": water_deep,
        "water_shallow": water_shallow,
        "foam": foam,
        "shore": _scale_u8(c1, 1.08),
    }


def _make_part(
    tile_id: str,
    occ: np.ndarray,
    rgb: np.ndarray,
    *,
    tile_vox: int,
    pivot_z: float = 0.0,
) -> CompiledCsgPart:
    Z, D, W = occ.shape
    return CompiledCsgPart(
        part_id=tile_id,
        parent_id=None,
        parent_idx=-1,
        occ=occ,
        rgb=rgb,
        albedo_ao_rgb=None,
        color_tag_ids=np.full((Z, D, W), -1, dtype=np.int16),
        color_tag_names=[],
        team_mask=np.zeros((Z, D, W), dtype=np.float32),
        emissive_mask=np.zeros((Z, D, W), dtype=np.float32),
        material_ids=np.full((Z, D, W), -1, dtype=np.int16),
        pivot_xyz=(float(tile_vox) * 0.5, float(tile_vox) * 0.5, float(pivot_z)),
        attach_xyz=(0.0, 0.0, 0.0),
    )


def _compute_masked_ao(
    occ: np.ndarray,
    *,
    conn_n: bool = False,
    conn_e: bool = False,
    conn_s: bool = False,
    conn_w: bool = False,
    radius: int = 2,
) -> np.ndarray:
    """Compute 26-neighbor cavity AO while replicating connected cardinal tile borders.

    Prevents dark AO seam lines between adjacent cliff or plateau tiles.
    """
    Z, D, W = occ.shape
    if not occ.any():
        return np.ones((Z, D, W), dtype=np.float32)

    pad = max(1, min(int(radius), 2))
    padded = np.zeros((Z, D + 2 * pad, W + 2 * pad), dtype=bool)
    padded[:, pad : pad + D, pad : pad + W] = occ

    if conn_n:
        padded[:, :pad, pad : pad + W] = occ[:, :1, :]
    if conn_s:
        padded[:, pad + D :, pad : pad + W] = occ[:, -1:, :]
    if conn_w:
        padded[:, pad : pad + D, :pad] = occ[:, :, :1]
    if conn_e:
        padded[:, pad : pad + D, pad + W :] = occ[:, :, -1:]

    # Replicate outer corners only when both adjacent cardinals are connected
    if conn_n and conn_w:
        padded[:, :pad, :pad] = occ[:, :1, :1]
    if conn_n and conn_e:
        padded[:, :pad, pad + W :] = occ[:, :1, -1:]
    if conn_s and conn_w:
        padded[:, pad + D :, :pad] = occ[:, -1:, :1]
    if conn_s and conn_e:
        padded[:, pad + D :, pad + W :] = occ[:, -1:, -1:]

    ao_pad = compute_voxel_ao(padded, radius=pad)
    ao = ao_pad[:, pad : pad + D, pad : pad + W].astype(np.float32)
    # Keep internal cardinal seam faces bright in standalone atlas views while
    # preserving true cavity AO on exposed cliff edges and corners.
    if conn_s:
        ao[:, -1, :] = np.maximum(ao[:, -1, :], 0.88)
    if conn_n:
        ao[:, 0, :] = np.maximum(ao[:, 0, :], 0.88)
    if conn_e:
        ao[:, :, -1] = np.maximum(ao[:, :, -1], 0.88)
    if conn_w:
        ao[:, :, 0] = np.maximum(ao[:, :, 0], 0.88)
    return ao


def _footprint_from_mask8(tile_vox: int, mask8: int, margin: int) -> np.ndarray:
    """Build `(tile_vox, tile_vox)` boolean plateau mask for a canonical 8-neighbor mask."""
    W = D = tile_vox
    m = max(1, min(margin, W // 3))
    fp = np.zeros((D, W), dtype=bool)

    has_n = bool(mask8 & BLOB_N)
    has_ne = bool(mask8 & BLOB_NE)
    has_e = bool(mask8 & BLOB_E)
    has_se = bool(mask8 & BLOB_SE)
    has_s = bool(mask8 & BLOB_S)
    has_sw = bool(mask8 & BLOB_SW)
    has_w = bool(mask8 & BLOB_W)
    has_nw = bool(mask8 & BLOB_NW)

    # Core plateau always solid
    fp[m : D - m, m : W - m] = True
    # Cardinal extensions
    if has_n:
        fp[:m, m : W - m] = True
    if has_s:
        fp[D - m :, m : W - m] = True
    if has_w:
        fp[m : D - m, :m] = True
    if has_e:
        fp[m : D - m, W - m :] = True
    # Corner quadrants (only active when both adjacent cardinals are active)
    if has_ne:
        fp[:m, W - m :] = True
    if has_se:
        fp[D - m :, W - m :] = True
    if has_sw:
        fp[D - m :, :m] = True
    if has_nw:
        fp[:m, :m] = True
    return fp


def _wang16_to_blob8(wang_mask: int) -> int:
    """Convert a Wang-16 cardinal mask to its full-corner 8-neighbor equivalent."""
    b = 0
    n = bool(wang_mask & WANG_N)
    e = bool(wang_mask & WANG_E)
    s = bool(wang_mask & WANG_S)
    w = bool(wang_mask & WANG_W)
    if n:
        b |= BLOB_N
    if e:
        b |= BLOB_E
    if s:
        b |= BLOB_S
    if w:
        b |= BLOB_W
    if n and e:
        b |= BLOB_NE
    if s and e:
        b |= BLOB_SE
    if s and w:
        b |= BLOB_SW
    if n and w:
        b |= BLOB_NW
    return b


def _build_cliff_tile(
    tile_id: str,
    tile_vox: int,
    height_vox: int,
    mask8: int,
    pal: dict[str, Any],
    seed: int,
    idx_salt: int,
) -> dict[str, Any]:
    W = D = tile_vox
    Z = height_vox
    margin = max(1, W // 8)
    fp = _footprint_from_mask8(W, mask8, margin)

    has_n = bool(mask8 & BLOB_N)
    has_e = bool(mask8 & BLOB_E)
    has_s = bool(mask8 & BLOB_S)
    has_w = bool(mask8 & BLOB_W)

    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    # Fill vertical cliff column
    occ[:, fp] = True

    # Exposed horizontal edges within the tile + outer border where cardinal neighbor is air
    fp_pad = np.pad(fp, 1, mode="constant", constant_values=False)
    if has_n:
        fp_pad[0, 1 : W + 1] = fp[0, :]
    if has_s:
        fp_pad[D + 1, 1 : W + 1] = fp[D - 1, :]
    if has_w:
        fp_pad[1 : D + 1, 0] = fp[:, 0]
    if has_e:
        fp_pad[1 : D + 1, W + 1] = fp[:, W - 1]

    air_adj = (
        (~fp_pad[:-2, 1:-1])
        | (~fp_pad[2:, 1:-1])
        | (~fp_pad[1:-1, :-2])
        | (~fp_pad[1:-1, 2:])
    )
    exposed_edge = fp & air_adj

    # Carve subtle beveled lip on strictly exposed diagonal outer corners (only on top layer z=Z-1)
    if Z >= 4:
        n_air_4 = (
            (~fp_pad[:-2, 1:-1]).astype(np.int8)
            + (~fp_pad[2:, 1:-1]).astype(np.int8)
            + (~fp_pad[1:-1, :-2]).astype(np.int8)
            + (~fp_pad[1:-1, 2:]).astype(np.int8)
        )
        outer_corner_bevel = fp & (n_air_4 >= 2)
        occ[Z - 1, outer_corner_bevel] = False

    # Stratified rock shading across z=0..Z-2
    rng = np.random.default_rng(int(seed) + idx_salt * 97 + 13)
    noise = rng.integers(-10, 11, size=(Z, D, W, 1), dtype=np.int16)
    yy_g, xx_g = np.meshgrid(np.arange(D), np.arange(W), indexing="ij")
    for z in range(max(0, Z - 1)):
        if z == 0:
            base = pal["cliff_dark"]
        elif z == Z - 2:
            base = pal["cliff_light"]
        elif (z % 3) == 1:
            base = pal["cliff_mid"]
        else:
            base = pal["cliff"]
        # Subtle geological wave along horizontal strata
        band = (((xx_g + yy_g // 2 + z) // 4) & 1) * 8 - 4
        layer = np.clip(
            base.astype(np.int16)[None, None, :] + noise[z] + band[:, :, None],
            0,
            255,
        ).astype(np.uint8)
        rgb[z, fp] = layer[fp]

    # Top turf layer z = Z - 1 with beveled highlight rim along exposed cliff lips
    top_base = pal["ground"].astype(np.int16)
    top_layer = np.clip(top_base[None, None, :] + noise[Z - 1] // 2, 0, 255).astype(np.uint8)
    lip_mask = exposed_edge & occ[Z - 1]
    top_layer[lip_mask] = pal["cliff_lip"]
    rgb[Z - 1, occ[Z - 1]] = top_layer[occ[Z - 1]]

    # Apply deterministic Bayer weathering to top turf & rock
    part = _make_part(tile_id, occ, rgb, tile_vox=W, pivot_z=0.0)
    apply_procedural_surface_pattern(
        part,
        patterns=("bayer_weathering",),
        max_delta_l=0.055,
        seed=int(seed) + idx_salt * 31 + 7,
    )

    ao = _compute_masked_ao(
        part.occ,
        conn_n=has_n,
        conn_e=has_e,
        conn_s=has_s,
        conn_w=has_w,
        radius=2,
    )
    return {
        "id": tile_id,
        "category": "cliff",
        "mask": int(mask8),
        "mask_type": "blob47" if (mask8 & (BLOB_NE | BLOB_SE | BLOB_SW | BLOB_NW)) or mask8 > 15 else "wang16",
        "occ": part.occ,
        "rgb": part.rgb,
        "ao": ao,
        "pivot_z": 0.0,
        "has_collision": True,
        "navigable": False,
        "terrain_id": 0,
    }


def _build_water_tile(
    tile_id: str,
    tile_vox: int,
    wang_mask: int,
    pal: dict[str, Any],
    seed: int,
    idx_salt: int,
) -> dict[str, Any]:
    W = D = tile_vox
    Z = 2
    shore_w = max(1, W // 8)
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    # Full base water surface at z = 0
    occ[0, :, :] = True

    has_n = bool(wang_mask & WANG_N)
    has_e = bool(wang_mask & WANG_E)
    has_s = bool(wang_mask & WANG_S)
    has_w = bool(wang_mask & WANG_W)

    # Shoreline bank where cardinal water bit is UNSET
    shore = np.zeros((D, W), dtype=bool)
    if not has_n:
        shore[:shore_w, :] = True
    if not has_s:
        shore[D - shore_w :, :] = True
    if not has_w:
        shore[:, :shore_w] = True
    if not has_e:
        shore[:, W - shore_w :] = True

    # Distance from shore inside water for shallow turquoise + white foam edge
    water_m = ~shore
    yy, xx = np.meshgrid(np.arange(D), np.arange(W), indexing="ij")
    d_shore = np.full((D, W), 999, dtype=np.int32)
    if not has_n:
        d_shore = np.minimum(d_shore, yy - shore_w)
    if not has_s:
        d_shore = np.minimum(d_shore, (D - shore_w - 1) - yy)
    if not has_w:
        d_shore = np.minimum(d_shore, xx - shore_w)
    if not has_e:
        d_shore = np.minimum(d_shore, (W - shore_w - 1) - xx)

    # Deterministic ripple texture on deep water
    ripple = ((xx * 3 + yy * 5 + idx_salt * 7 + int(seed)) % 11 == 0) & ((yy + idx_salt) % 2 == 0)
    w_layer = np.broadcast_to(pal["water_deep"], (D, W, 3)).copy()
    shallow_m = water_m & (d_shore >= 1) & (d_shore <= max(2, W // 6))
    foam_m = water_m & (d_shore == 0)
    w_layer[shallow_m] = pal["water_shallow"]
    w_layer[water_m & ripple & (~foam_m)] = np.clip(
        w_layer[water_m & ripple & (~foam_m)].astype(np.int16) + 22, 0, 255
    ).astype(np.uint8)
    w_layer[foam_m] = pal["foam"]
    w_layer[shore] = pal["shore"]
    rgb[0] = w_layer

    # Raised 1-vox shoreline lip at z = 1 on dry banks
    if shore.any():
        occ[1, shore] = True
        rng = np.random.default_rng(int(seed) + idx_salt * 53 + 29)
        s_noise = rng.integers(-8, 9, size=(D, W, 1), dtype=np.int16)
        s_layer = np.clip(pal["shore"].astype(np.int16)[None, None, :] + s_noise, 0, 255).astype(np.uint8)
        rgb[1, shore] = s_layer[shore]

    ao = _compute_masked_ao(
        occ,
        conn_n=not has_n,
        conn_e=not has_e,
        conn_s=not has_s,
        conn_w=not has_w,
        radius=1,
    )
    return {
        "id": tile_id,
        "category": "water",
        "mask": int(wang_mask),
        "mask_type": "wang16",
        "occ": occ,
        "rgb": rgb,
        "ao": ao,
        "pivot_z": 1.0,
        "has_collision": True,
        "navigable": False,
        "terrain_id": 1,
    }


def _build_road_tile(
    tile_id: str,
    tile_vox: int,
    wang_mask: int,
    pal: dict[str, Any],
    seed: int,
    idx_salt: int,
) -> dict[str, Any]:
    W = D = tile_vox
    Z = 1
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    # Road arm bounds centered around middle
    r_w = max(4, W // 2)
    a0 = (W - r_w) // 2
    a1 = a0 + r_w

    has_n = bool(wang_mask & WANG_N)
    has_e = bool(wang_mask & WANG_E)
    has_s = bool(wang_mask & WANG_S)
    has_w = bool(wang_mask & WANG_W)

    road = np.zeros((D, W), dtype=bool)
    road[a0:a1, a0:a1] = True
    if has_n:
        road[:a0, a0:a1] = True
    if has_s:
        road[a1:, a0:a1] = True
    if has_w:
        road[a0:a1, :a0] = True
    if has_e:
        road[a0:a1, a1:] = True

    occ[0] = road

    # Curb outline on exposed non-connected sides
    r_pad = np.pad(road, 1, mode="constant", constant_values=False)
    if has_n:
        r_pad[0, 1 : W + 1] = road[0, :]
    if has_s:
        r_pad[D + 1, 1 : W + 1] = road[D - 1, :]
    if has_w:
        r_pad[1 : D + 1, 0] = road[:, 0]
    if has_e:
        r_pad[1 : D + 1, W + 1] = road[:, W - 1]
    curb = road & (
        (~r_pad[:-2, 1:-1]) | (~r_pad[2:, 1:-1]) | (~r_pad[1:-1, :-2]) | (~r_pad[1:-1, 2:])
    )

    yy, xx = np.meshgrid(np.arange(D), np.arange(W), indexing="ij")
    cobble = ((xx + (yy // 2)) % 3 == 0) | ((yy % 3) == 0)
    layer = np.broadcast_to(pal["road"], (D, W, 3)).copy()
    layer[cobble & road] = pal["road_hi"]
    layer[curb] = pal["road_curb"]
    rgb[0, road] = layer[road]

    part = _make_part(tile_id, occ, rgb, tile_vox=W, pivot_z=1.0)
    apply_procedural_surface_pattern(
        part,
        patterns=("bayer_weathering",),
        max_delta_l=0.05,
        seed=int(seed) + idx_salt * 19 + 41,
    )
    ao = np.ones((Z, D, W), dtype=np.float32)
    return {
        "id": tile_id,
        "category": "road",
        "mask": int(wang_mask),
        "mask_type": "wang16",
        "occ": part.occ,
        "rgb": part.rgb,
        "ao": ao,
        "pivot_z": 1.0,
        "has_collision": False,
        "navigable": True,
        "terrain_id": 2,
    }


def _build_ground_variation_tile(
    tile_id: str,
    tile_vox: int,
    var_idx: int,
    pal: dict[str, Any],
    biome: str,
    seed: int,
) -> dict[str, Any]:
    W = D = tile_vox
    Z = 1
    occ = np.ones((Z, D, W), dtype=bool)
    rgb = np.broadcast_to(pal["ground"], (Z, D, W, 3)).copy()

    rng = np.random.default_rng(int(seed) + var_idx * 131 + 5)
    # Mix subtle alt-ground patches & biome accent specks
    n_patches = 2 + var_idx * 2
    for _ in range(n_patches):
        cy = int(rng.integers(0, D))
        cx = int(rng.integers(0, W))
        rad = int(rng.integers(1, max(2, W // 5)))
        y0, y1 = max(0, cy - rad), min(D, cy + rad + 1)
        x0, x1 = max(0, cx - rad), min(W, cx + rad + 1)
        rgb[0, y0:y1, x0:x1] = pal["ground_alt"]

    if biome in ("temperate", "archipelago") and var_idx > 0:
        tuft_y = rng.integers(0, D, size=var_idx * 3)
        tuft_x = rng.integers(0, W, size=var_idx * 3)
        rgb[0, tuft_y, tuft_x] = _scale_u8(pal["ground"], 1.18)
    elif biome == "desert":
        yy = np.arange(D)[:, None]
        ripple = ((yy + var_idx) % 4) == 0
        rgb[0, np.broadcast_to(ripple, (D, W))] = _scale_u8(pal["ground"], 1.07)
    elif biome == "arctic" and var_idx > 0:
        ice_y = rng.integers(0, D, size=var_idx * 2)
        ice_x = rng.integers(0, W, size=var_idx * 2)
        rgb[0, ice_y, ice_x] = pal["foam"]
    elif biome == "urban_ruins":
        rgb[0, :: max(4, W // 2), :] = pal["road_curb"]
        rgb[0, :, :: max(4, W // 2)] = pal["road_curb"]

    part = _make_part(tile_id, occ, rgb, tile_vox=W, pivot_z=1.0)
    apply_procedural_surface_pattern(
        part,
        patterns=("bayer_weathering",),
        max_delta_l=0.06,
        seed=int(seed) + var_idx * 47 + 3,
    )
    ao = np.ones((Z, D, W), dtype=np.float32)
    return {
        "id": tile_id,
        "category": "ground",
        "mask": int(var_idx),
        "mask_type": "helper",
        "occ": part.occ,
        "rgb": part.rgb,
        "ao": ao,
        "pivot_z": 1.0,
        "has_collision": False,
        "navigable": True,
        "terrain_id": -1,
    }


def _build_ramp_tile(
    tile_id: str,
    tile_vox: int,
    height_vox: int,
    direction: str,
    pal: dict[str, Any],
    seed: int,
) -> dict[str, Any]:
    """Build directional stepped voxel ramp (`direction` in `{'n', 'e', 's', 'w'}` = uphill dir)."""
    W = D = tile_vox
    Z = height_vox
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    # Canonical ramp climbs toward North (y=0 high, y=D-1 low), then rotate via np.rot90
    for y in range(D):
        t = float(D - 1 - y) / float(max(1, D - 1))
        h = max(1, min(Z, 1 + int(round(t * (Z - 1)))))
        occ[:h, y, :] = True
        for z in range(h):
            is_top = z == h - 1
            rgb[z, y, :, :] = pal["road"] if is_top else pal["cliff_mid"]
        # Side stone curbs along x=0 and x=W-1
        rgb[h - 1, y, 0, :] = pal["road_curb"]
        rgb[h - 1, y, W - 1, :] = pal["road_curb"]
        if h >= 2 and (y % 2 == 0):
            rgb[h - 1, y, 1 : W - 1, :] = pal["road_hi"]

    k_rot = {"n": 0, "w": 1, "s": 2, "e": 3}[direction]
    if k_rot:
        occ = np.rot90(occ, k=k_rot, axes=(1, 2)).copy()
        rgb = np.rot90(rgb, k=k_rot, axes=(1, 2)).copy()

    part = _make_part(tile_id, occ, rgb, tile_vox=W, pivot_z=0.0)
    apply_procedural_surface_pattern(
        part,
        patterns=("bayer_weathering",),
        max_delta_l=0.045,
        seed=int(seed) + k_rot * 23 + 77,
    )
    ao = compute_voxel_ao(part.occ, radius=2)
    return {
        "id": tile_id,
        "category": "ramp",
        "direction": direction,
        "mask": k_rot,
        "mask_type": "helper",
        "occ": part.occ,
        "rgb": part.rgb,
        "ao": ao,
        "pivot_z": 0.0,
        "has_collision": False,
        "navigable": True,
        "terrain_id": -1,
    }


def _build_bridge_tile(
    tile_id: str,
    tile_vox: int,
    height_vox: int,
    orientation: str,
    pal: dict[str, Any],
    seed: int,
) -> dict[str, Any]:
    """Build stone bridge arch spanning `ew` or `ns` with piers, arch opening, and side parapets."""
    W = D = tile_vox
    deck_z = max(4, height_vox - 1)
    Z = deck_z + 3  # deck + 2-vox parapet rails
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    # Canonical EW bridge spanning x in [0..W-1], parapet on y=0..1 and y=D-2..D-1
    rail_w = max(1, W // 12)
    pier_w = max(2, W // 5)
    cx = (W - 1) * 0.5
    arch_rx = max(2.0, cx - pier_w + 0.5)
    arch_rz = max(2.0, float(deck_z) - 1.5)

    for z in range(deck_z):
        for x in range(W):
            dx = (x - cx) / arch_rx
            dz = float(z) / arch_rz
            in_arch = (dx * dx + dz * dz) < 1.0
            if not in_arch:
                occ[z, :, x] = True
                is_keystone = abs(x - cx) <= 1.0 and z >= deck_z - 2
                col = pal["bridge_trim"] if is_keystone else (pal["bridge_shadow"] if z == 0 else pal["cliff_mid"])
                rgb[z, :, x, :] = col

    # Horizontal deck slab at z = deck_z
    occ[deck_z, :, :] = True
    rgb[deck_z, :, :, :] = pal["bridge_stone"]
    # Cobble stripes across deck
    rgb[deck_z, :, ::2, :] = pal["road"]
    rgb[deck_z, :rail_w, :, :] = pal["bridge_trim"]
    rgb[deck_z, D - rail_w :, :, :] = pal["bridge_trim"]

    # Raised parapet rails at z = deck_z + 1 and cap posts at z = deck_z + 2
    occ[deck_z + 1, :rail_w, :] = True
    occ[deck_z + 1, D - rail_w :, :] = True
    rgb[deck_z + 1, :rail_w, :, :] = pal["bridge_stone"]
    rgb[deck_z + 1, D - rail_w :, :, :] = pal["bridge_stone"]

    for px in range(0, W, max(3, W // 4)):
        occ[deck_z + 2, :rail_w, px] = True
        occ[deck_z + 2, D - rail_w :, px] = True
        rgb[deck_z + 2, :rail_w, px, :] = pal["bridge_trim"]
        rgb[deck_z + 2, D - rail_w :, px, :] = pal["bridge_trim"]
    occ[deck_z + 2, :rail_w, W - 1] = True
    occ[deck_z + 2, D - rail_w :, W - 1] = True
    rgb[deck_z + 2, :rail_w, W - 1, :] = pal["bridge_trim"]
    rgb[deck_z + 2, D - rail_w :, W - 1, :] = pal["bridge_trim"]

    if orientation == "ns":
        occ = np.rot90(occ, k=1, axes=(1, 2)).copy()
        rgb = np.rot90(rgb, k=1, axes=(1, 2)).copy()

    part = _make_part(tile_id, occ, rgb, tile_vox=W, pivot_z=0.0)
    apply_procedural_surface_pattern(
        part,
        patterns=("bayer_weathering",),
        max_delta_l=0.045,
        seed=int(seed) + (91 if orientation == "ns" else 59),
    )
    ao = compute_voxel_ao(part.occ, radius=2)
    return {
        "id": tile_id,
        "category": "bridge",
        "orientation": orientation,
        "mask": 1 if orientation == "ns" else 0,
        "mask_type": "helper",
        "occ": part.occ,
        "rgb": part.rgb,
        "ao": ao,
        "pivot_z": 0.0,
        "has_collision": False,
        "navigable": True,
        "terrain_id": -1,
    }


def build_biome_tile_volumes(
    biome: str,
    tile_vox: int = 16,
    floors: int = 2,
    mode: str = "wang16",
    seed: int = 42,
) -> dict[str, Any]:
    """Build real 3D `(Z, D, W)` voxel volumes and 26-neighbor AO for a biome tileset.

    Supports all 5 `BIOME_CONFIGS` biomes, `tile_vox` in `[8..32]`, `floors` in `[1..3]`,
    and `mode` in `{"wang16", "blob47"}`.
    """
    b_key, tv, fl, m_key = _validate_params(biome, tile_vox, floors, mode)
    pal = _biome_palette(b_key)
    floor_h = FLOOR_H_VOX
    tiles: list[dict[str, Any]] = []

    if m_key == "wang16":
        # Row 0: 16 cardinal cliff autotiles
        for i, wm in enumerate(WANG16_MASKS):
            t = _build_cliff_tile(
                f"cliff_w{wm:02d}", tv, floor_h, _wang16_to_blob8(wm), pal, seed, i
            )
            t["mask"] = wm
            t["mask_type"] = "wang16"
            t["atlas_col"] = i
            t["atlas_row"] = 0
            tiles.append(t)
        next_row = 1
    else:
        # Rows 0..2: canonical 47-state Blob autotiles (corners active iff both cardinals set)
        for i, bm in enumerate(BLOB47_MASKS):
            t = _build_cliff_tile(f"cliff_b{bm:03d}", tv, floor_h, bm, pal, seed, i)
            t["mask"] = bm
            t["mask_type"] = "blob47"
            t["atlas_col"] = i % ATLAS_COLS
            t["atlas_row"] = i // ATLAS_COLS
            tiles.append(t)
        next_row = (len(BLOB47_MASKS) + ATLAS_COLS - 1) // ATLAS_COLS  # 3

    # Water / shoreline Wang-16 row
    water_row = next_row
    for wm in WANG16_MASKS:
        t = _build_water_tile(f"water_w{wm:02d}", tv, wm, pal, seed, 200 + wm)
        t["atlas_col"] = wm
        t["atlas_row"] = water_row
        tiles.append(t)

    # Road Wang-16 row
    road_row = water_row + 1
    for wm in WANG16_MASKS:
        t = _build_road_tile(f"road_w{wm:02d}", tv, wm, pal, seed, 300 + wm)
        t["atlas_col"] = wm
        t["atlas_row"] = road_row
        tiles.append(t)

    # Helpers row: 4 flat ground variations, 4 directional ramps, 2 stone bridge arches
    helper_row = road_row + 1
    col = 0
    for vi in range(4):
        t = _build_ground_variation_tile(f"ground_var_{vi}", tv, vi, pal, b_key, seed)
        t["atlas_col"] = col
        t["atlas_row"] = helper_row
        tiles.append(t)
        col += 1

    for direction in ("n", "e", "s", "w"):
        t = _build_ramp_tile(f"ramp_{direction}", tv, floor_h, direction, pal, seed)
        t["atlas_col"] = col
        t["atlas_row"] = helper_row
        tiles.append(t)
        col += 1

    for orient in ("ew", "ns"):
        t = _build_bridge_tile(f"bridge_{orient}", tv, floor_h, orient, pal, seed)
        t["atlas_col"] = col
        t["atlas_row"] = helper_row
        tiles.append(t)
        col += 1

    max_z = max(int(t["occ"].shape[0]) for t in tiles)
    return {
        "schema": TILESET_SCHEMA,
        "biome": b_key,
        "mode": m_key,
        "tile_vox": tv,
        "floors": fl,
        "floor_h_vox": floor_h,
        "max_z_vox": max_z,
        "seed": int(seed),
        "cols": ATLAS_COLS,
        "rows": helper_row + 1,
        "water_row": water_row,
        "road_row": road_row,
        "helper_row": helper_row,
        "palette": {k: v.tolist() for k, v in pal.items()},
        "tiles": tiles,
    }


def _compute_tile_metrics(tile_vox: int, max_z_vox: int, elev_deg: float) -> dict[str, Any]:
    """Compute exact integer cell metrics enforcing even `(atlas_cell_h - tile_d_px)`."""
    e_deg = float(elev_deg)
    if not math.isfinite(e_deg) or not (5.0 <= e_deg <= 90.0):
        raise ValueError(f"elev_deg must be in [5.0..90.0], got {elev_deg!r}")
    elev_rad = math.radians(e_deg)
    sin_e = math.sin(elev_rad)
    cos_e = math.cos(elev_rad)
    if abs(cos_e) < 1e-6:
        cos_e = 0.0

    tile_w_px = int(tile_vox)
    tile_d_px = max(4, int(round(tile_vox * sin_e)))
    atlas_cell_h = tile_d_px + int(math.ceil(max_z_vox * cos_e))
    if (atlas_cell_h - tile_d_px) % 2 != 0:
        atlas_cell_h += 1
    # Verified empirically in Godot 4.4.1 Vulkan SubViewport:
    # POSITIVE texture_origin.y shifts the tall tile UPWARD (-Y) so bottom tile_d_px sits flush!
    texture_origin_y = (atlas_cell_h - tile_d_px) // 2
    floor_step_y = max(1, int(round(FLOOR_H_VOX * cos_e))) if cos_e > 0.0 else 0

    return {
        "elev_deg": e_deg,
        "elev_rad": elev_rad,
        "sin_e": sin_e,
        "cos_e": cos_e,
        "tile_w_px": tile_w_px,
        "tile_d_px": tile_d_px,
        "atlas_cell_w": tile_w_px,
        "atlas_cell_h": atlas_cell_h,
        "delta_h": atlas_cell_h - tile_d_px,
        "texture_origin_y": texture_origin_y,
        "floor_step_y": floor_step_y,
    }


def _pack_rgba_u8_array_str(arr: np.ndarray) -> str:
    """Fast C-level comma-separated byte formatting for Godot `PackedByteArray(...)`."""
    return ",".join(map(str, np.ascontiguousarray(arr, dtype=np.uint8).tobytes()))


def _peering_bits_for_tile(tile: dict[str, Any]) -> dict[str, int]:
    """Return Godot 4.4 `terrains_peering_bit/*` map for an autotile."""
    tid = int(tile.get("terrain_id", -1))
    if tid < 0:
        return {}
    mask = int(tile["mask"])
    mtype = tile.get("mask_type", "wang16")
    if mtype == "wang16":
        b8 = _wang16_to_blob8(mask)
    else:
        b8 = mask

    mapping = (
        (BLOB_N, "top_side"),
        (BLOB_NE, "top_right_corner"),
        (BLOB_E, "right_side"),
        (BLOB_SE, "bottom_right_corner"),
        (BLOB_S, "bottom_side"),
        (BLOB_SW, "bottom_left_corner"),
        (BLOB_W, "left_side"),
        (BLOB_NW, "top_left_corner"),
    )
    return {name: tid for bit, name in mapping if (b8 & bit)}


def _build_tileset_tres(
    *,
    name: str,
    metrics: dict[str, Any],
    tiles: list[dict[str, Any]],
    diffuse_rgba: np.ndarray,
    normal_rgba: np.ndarray | None,
    diffuse_filename: str,
    normal_filename: str | None,
    godot_res_dir: str | None,
    pal: dict[str, Any],
    base_rows: int,
    angles: int,
) -> str:
    """Emit Godot 4.4.1 `TileSet` `.tres` (standalone embedded `ImageTexture` or `res://` `ExtResource`)."""
    tw = int(metrics["tile_w_px"])
    td = int(metrics["tile_d_px"])
    cw = int(metrics["atlas_cell_w"])
    ch = int(metrics["atlas_cell_h"])
    toy = int(metrics["texture_origin_y"])
    hw = tw * 0.5
    hd = td * 0.5

    has_normal = normal_rgba is not None and bool(normal_filename)
    use_res = bool(godot_res_dir and str(godot_res_dir).strip())

    ext_lines: list[str] = []
    sub_lines: list[str] = []
    n_ext = 0
    n_sub = 0

    if use_res:
        res_clean = str(godot_res_dir).strip()
        if res_clean.startswith("res://"):
            res_prefix = res_clean.rstrip("/") + "/"
        else:
            res_prefix = "res://" + res_clean.strip("/") + "/"
        ext_lines.append(
            f'[ext_resource type="Texture2D" path="{res_prefix}{diffuse_filename}" id="1_diffuse"]'
        )
        n_ext += 1
        diff_ref = 'ExtResource("1_diffuse")'
        if has_normal:
            ext_lines.append(
                f'[ext_resource type="Texture2D" path="{res_prefix}{normal_filename}" id="2_normal"]'
            )
            n_ext += 1
            norm_ref = 'ExtResource("2_normal")'
        else:
            norm_ref = ""
    else:
        dh, dw = diffuse_rgba.shape[:2]
        sub_lines.extend(
            [
                '[sub_resource type="Image" id="Image_diffuse"]',
                "data = {",
                f'"data": PackedByteArray({_pack_rgba_u8_array_str(diffuse_rgba)}),',
                '"format": "RGBA8",',
                f'"height": {dh},',
                '"mipmaps": false,',
                f'"width": {dw}',
                "}",
                "",
                '[sub_resource type="ImageTexture" id="ImageTexture_diffuse"]',
                'image = SubResource("Image_diffuse")',
                "",
            ]
        )
        n_sub += 2
        diff_ref = 'SubResource("ImageTexture_diffuse")'
        if has_normal and normal_rgba is not None:
            nh, nw = normal_rgba.shape[:2]
            sub_lines.extend(
                [
                    '[sub_resource type="Image" id="Image_normal"]',
                    "data = {",
                    f'"data": PackedByteArray({_pack_rgba_u8_array_str(normal_rgba)}),',
                    '"format": "RGBA8",',
                    f'"height": {nh},',
                    '"mipmaps": false,',
                    f'"width": {nw}',
                    "}",
                    "",
                    '[sub_resource type="ImageTexture" id="ImageTexture_normal"]',
                    'image = SubResource("Image_normal")',
                    "",
                ]
            )
            n_sub += 2
            norm_ref = 'SubResource("ImageTexture_normal")'
        else:
            norm_ref = ""

    # CanvasTexture wraps diffuse + optional normal map with NEAREST filtering
    sub_lines.extend(
        [
            '[sub_resource type="CanvasTexture" id="CanvasTexture_atlas"]',
            f"diffuse_texture = {diff_ref}",
        ]
    )
    if norm_ref:
        sub_lines.append(f"normal_texture = {norm_ref}")
    sub_lines.extend(["texture_filter = 1", ""])
    n_sub += 1

    # Shared NavigationPolygon for navigable tiles (ground, road, ramp, bridge)
    def _fmt(v: float) -> str:
        return f"{int(v)}" if abs(v - round(v)) < 1e-6 else f"{v:.1f}"

    poly_pts = f"{_fmt(-hw)}, {_fmt(-hd)}, {_fmt(hw)}, {_fmt(-hd)}, {_fmt(hw)}, {_fmt(hd)}, {_fmt(-hw)}, {_fmt(hd)}"
    sub_lines.extend(
        [
            '[sub_resource type="NavigationPolygon" id="NavigationPolygon_cell"]',
            f"vertices = PackedVector2Array({poly_pts})",
            "polygons = Array[PackedInt32Array]([PackedInt32Array(0, 1, 2, 3)])",
            f"outlines = Array[PackedVector2Array]([PackedVector2Array({poly_pts})])",
            "",
        ]
    )
    n_sub += 1

    # TileSetAtlasSource with all tiles (across 1 or 4 yaw bands)
    src_lines = [
        '[sub_resource type="TileSetAtlasSource" id="TileSetAtlasSource_tiles"]',
        'texture = SubResource("CanvasTexture_atlas")',
        f"texture_region_size = Vector2i({cw}, {ch})",
    ]
    n_sub += 1

    for ang_idx in range(angles):
        row_off = ang_idx * base_rows
        for tile in tiles:
            col = int(tile["atlas_col"])
            row = int(tile["atlas_row"]) + row_off
            key = f"{col}:{row}/0"
            src_lines.append(f"{key} = 0")
            if toy != 0:
                src_lines.append(f"{key}/texture_origin = Vector2i(0, {toy})")
            tid = int(tile.get("terrain_id", -1))
            if tid >= 0:
                src_lines.append(f"{key}/terrain_set = 0")
                src_lines.append(f"{key}/terrain = {tid}")
                for bit_name, bval in _peering_bits_for_tile(tile).items():
                    src_lines.append(f"{key}/terrains_peering_bit/{bit_name} = {bval}")
            if tile.get("has_collision", False):
                src_lines.append(f"{key}/physics_layer_0/polygon_0/points = PackedVector2Array({poly_pts})")
            if tile.get("navigable", False):
                src_lines.append(
                    f'{key}/navigation_layer_0/polygon = SubResource("NavigationPolygon_cell")'
                )
    src_lines.append("")
    sub_lines.extend(src_lines)

    def _col_str(rgb_list: list[int]) -> str:
        return f"Color({rgb_list[0] / 255.0:.3f}, {rgb_list[1] / 255.0:.3f}, {rgb_list[2] / 255.0:.3f}, 1)"

    load_steps = 1 + n_ext + n_sub
    out_lines: list[str] = [
        f'[gd_resource type="TileSet" load_steps={load_steps} format=3]',
        "",
    ]
    if ext_lines:
        out_lines.extend(ext_lines)
        out_lines.append("")
    out_lines.extend(sub_lines)
    out_lines.extend(
        [
            "[resource]",
            f"tile_size = Vector2i({tw}, {td})",
            "physics_layer_0/collision_layer = 1",
            "terrain_set_0/mode = 0",
            'terrain_set_0/terrain_0/name = "cliff"',
            f'terrain_set_0/terrain_0/color = {_col_str(pal["cliff"])}',
            'terrain_set_0/terrain_1/name = "water"',
            f'terrain_set_0/terrain_1/color = {_col_str(pal["water_deep"])}',
            'terrain_set_0/terrain_2/name = "road"',
            f'terrain_set_0/terrain_2/color = {_col_str(pal["road"])}',
            "navigation_layer_0/layers = 1",
            'sources/0 = SubResource("TileSetAtlasSource_tiles")',
            "",
        ]
    )
    return "\n".join(out_lines)


def _render_preview_png(
    diffuse_rgba: np.ndarray,
    normal_rgba: np.ndarray | None,
    ao_rgba: np.ndarray | None,
    metrics: dict[str, Any],
    biome: str,
    mode: str,
) -> Image.Image:
    """Build crisp 2x/3x nearest-neighbor visual preview strip of Diffuse / Normal / AO."""
    h, w = diffuse_rgba.shape[:2]
    scale = max(1, min(3, 512 // max(1, w)))
    panels: list[tuple[str, np.ndarray]] = [("DIFFUSE", diffuse_rgba)]
    if normal_rgba is not None:
        panels.append(("NORMAL", normal_rgba))
    if ao_rgba is not None:
        panels.append(("AO", ao_rgba))

    pw, ph = w * scale, h * scale
    pad = 8
    header = 22
    total_w = pw + pad * 2
    total_h = header + len(panels) * (ph + 18) + pad
    canvas = Image.new("RGBA", (total_w, total_h), (20, 24, 30, 255))
    draw = ImageDraw.Draw(canvas)
    draw.text(
        (pad, 5),
        f"{biome} [{mode}] {metrics['tile_w_px']}x{metrics['tile_d_px']} cell={metrics['atlas_cell_w']}x{metrics['atlas_cell_h']} oy=+{metrics['texture_origin_y']}",
        fill=(220, 232, 244, 255),
    )
    y_cur = header
    for label, arr in panels:
        draw.text((pad, y_cur), label, fill=(156, 178, 200, 255))
        y_cur += 14
        im = Image.fromarray(arr, mode="RGBA").resize((pw, ph), Image.Resampling.NEAREST)
        bg = Image.new("RGBA", (pw, ph), (32, 38, 46, 255))
        bg.alpha_composite(im)
        canvas.alpha_composite(bg, (pad, y_cur))
        y_cur += ph + 4
    return canvas


def export_voxel_tileset(
    biome: str,
    out_dir: str | os.PathLike[str],
    mode: str = "wang16",
    tile_vox: int = 16,
    floors: int = 2,
    elev_deg: float = 42.8,
    angles: int = 1,
    maps: tuple[str, ...] | list[str] = ("normal", "depth", "ao"),
    seed: int = 42,
    godot_res_dir: str | None = None,
    name: str | None = None,
) -> dict[str, Any]:
    """Bake a procedural 3D voxel tileset atlas via vectorized NumPy DDA + Godot 4.4 `.tres`."""
    t_start = time.perf_counter()
    b_key, tv, fl, m_key = _validate_params(biome, tile_vox, floors, mode)
    if isinstance(angles, bool) or angles not in (1, 4):
        raise ValueError(f"angles must be 1 or 4, got {angles!r}")

    maps_set = {str(m).strip().lower() for m in (maps or ()) if str(m).strip()}
    want_normal = "normal" in maps_set
    want_depth = "depth" in maps_set
    want_ao = "ao" in maps_set

    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)
    ts_name = _safe_name(name or f"{b_key}_{m_key}", fallback="tileset")

    vol_data = build_biome_tile_volumes(b_key, tile_vox=tv, floors=fl, mode=m_key, seed=seed)
    tiles = vol_data["tiles"]
    max_z = int(vol_data["max_z_vox"])
    cols = int(vol_data["cols"])
    base_rows = int(vol_data["rows"])

    metrics = _compute_tile_metrics(tv, max_z, elev_deg)
    cw = int(metrics["atlas_cell_w"])
    ch = int(metrics["atlas_cell_h"])
    sin_e = float(metrics["sin_e"])

    sheet_w = cols * cw
    sheet_h = base_rows * angles * ch

    diffuse_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8)
    normal_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8) if want_normal else None
    ao_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8) if want_ao else None
    depth_entries: list[tuple[int, int, np.ndarray, np.ndarray]] = []
    d_global_min = float("inf")
    d_global_max = float("-inf")

    lighting = BIOME_CONFIGS[b_key]["lighting"]
    sun_az = math.radians(float(lighting.get("sun_az_deg", 315.0)))
    sun_el = math.radians(float(lighting.get("sun_el_deg", 56.5)))
    sun_v = np.array(
        [
            math.cos(sun_el) * math.cos(sun_az),
            math.cos(sun_el) * math.sin(sun_az),
            math.sin(sun_el),
        ],
        dtype=np.float32,
    )
    sn = float(np.linalg.norm(sun_v))
    sun_unit = (sun_v / sn) if sn > 1e-6 else np.array([0.42, 0.48, 0.77], dtype=np.float32)

    # Pre-wrap CompiledCsgPart once per tile (reused across angles)
    parts: list[CompiledCsgPart] = [
        _make_part(t["id"], t["occ"], t["rgb"], tile_vox=tv, pivot_z=float(t.get("pivot_z", 0.0)))
        for t in tiles
    ]

    cx_px = float(cw) * 0.5
    # Align ground datum z=0 bottom-front edge (y = tv/2) flush with cell bottom (py = ch)
    cy_px = float(ch) - (float(tv) * 0.5) * sin_e
    yaw_list = [0.0] if angles == 1 else [0.0, 90.0, 180.0, 270.0]

    for ang_idx, yaw_deg in enumerate(yaw_list):
        cb = camera_basis_vs(yaw_deg, float(metrics["elev_deg"]))
        right_v = cb["right"]
        up_v = cb["up"]
        to_cam_v = cb["to_cam"]
        row_off = ang_idx * base_rows

        for tile, part in zip(tiles, parts):
            dda = render_parts_orthographic_dda(
                [part],
                canvas_hw=(ch, cw),
                yaw_deg=yaw_deg,
                elev_deg=float(metrics["elev_deg"]),
                canonical_dz=1.0,
                cam_center_vs=(0.0, 0.0, 0.0),
                screen_center_xy=(cx_px, cy_px),
                sun_dir_w=sun_unit,
                shaded=False,
            )
            fg = dda["alpha"]
            col = int(tile["atlas_col"])
            row = int(tile["atlas_row"]) + row_off
            x0, y0 = col * cw, row * ch

            if not fg.any():
                continue

            hv = dda["hit_vox"][fg]
            cz, cy, cx = hv[:, 0], hv[:, 1], hv[:, 2]
            base_pts = part.rgb[cz, cy, cx]
            nw = dda["hit_normal_w"][fg]
            em = np.zeros(base_pts.shape[0], dtype=np.float32)

            # Shade via repo standard _shade_rgb, then blend 26-neighbor cavity AO cleanly
            lit_u8 = _shade_rgb(base_pts, nw, em, sun_unit)
            ao_vals = tile["ao"][cz, cy, cx]
            ao_blend = (0.48 + 0.52 * ao_vals).astype(np.float32)
            diff_u8 = linear_to_srgb_u8(srgb_u8_to_linear(lit_u8) * ao_blend[:, None])

            cell_diff = np.zeros((ch, cw, 4), dtype=np.uint8)
            cell_diff[fg, :3] = diff_u8
            cell_diff[fg, 3] = 255
            diffuse_sheet[y0 : y0 + ch, x0 : x0 + cw] = cell_diff

            if normal_sheet is not None:
                # Strict Godot 4.4.1 canvas.glsl convention: +cb["up"]
                nx2 = np.sum(nw * right_v[None, :], axis=-1)
                ny2 = np.sum(nw * up_v[None, :], axis=-1)
                nz2 = np.maximum(0.0, np.sum(nw * to_cam_v[None, :], axis=-1))
                n_enc = np.clip(
                    np.round((np.stack((nx2, ny2, nz2), axis=-1) * 0.5 + 0.5) * 255.0),
                    0.0,
                    255.0,
                ).astype(np.uint8)
                cell_norm = np.zeros((ch, cw, 4), dtype=np.uint8)
                cell_norm[fg, :3] = n_enc
                cell_norm[fg, 3] = 255
                normal_sheet[y0 : y0 + ch, x0 : x0 + cw] = cell_norm

            if ao_sheet is not None:
                ao_u8 = np.clip(np.round(ao_vals * 255.0), 0.0, 255.0).astype(np.uint8)
                cell_ao = np.zeros((ch, cw, 4), dtype=np.uint8)
                cell_ao[fg, 0] = ao_u8
                cell_ao[fg, 1] = ao_u8
                cell_ao[fg, 2] = ao_u8
                cell_ao[fg, 3] = 255
                ao_sheet[y0 : y0 + ch, x0 : x0 + cw] = cell_ao

            if want_depth:
                d_vals = dda["depth_dcam"][fg]
                d_global_min = min(d_global_min, float(d_vals.min()))
                d_global_max = max(d_global_max, float(d_vals.max()))
                depth_entries.append((x0, y0, fg.copy(), d_vals.copy()))

    # Save PNG outputs
    diffuse_fn = f"{ts_name}_diffuse.png"
    diffuse_path = out_path / diffuse_fn
    Image.fromarray(diffuse_sheet, mode="RGBA").save(diffuse_path, format="PNG", optimize=True)
    files_out: dict[str, str] = {"diffuse": str(diffuse_path)}

    normal_fn: str | None = None
    if normal_sheet is not None:
        normal_fn = f"{ts_name}_normal.png"
        normal_path = out_path / normal_fn
        Image.fromarray(normal_sheet, mode="RGBA").save(normal_path, format="PNG", optimize=True)
        files_out["normal"] = str(normal_path)

    ao_path_str: str | None = None
    if ao_sheet is not None:
        ao_fn = f"{ts_name}_ao.png"
        ao_path = out_path / ao_fn
        Image.fromarray(ao_sheet, mode="RGBA").save(ao_path, format="PNG", optimize=True)
        ao_path_str = str(ao_path)
        files_out["ao"] = ao_path_str

    if want_depth:
        depth_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8)
        if math.isfinite(d_global_min) and math.isfinite(d_global_max):
            d_span = max(1e-4, d_global_max - d_global_min)
            for x0, y0, fg_m, d_vals in depth_entries:
                cell_d = np.zeros((ch, cw, 4), dtype=np.uint8)
                d_u8 = np.clip(np.round(((d_vals - d_global_min) / d_span) * 255.0), 0.0, 255.0).astype(np.uint8)
                cell_d[fg_m, 0] = d_u8
                cell_d[fg_m, 1] = d_u8
                cell_d[fg_m, 2] = d_u8
                cell_d[fg_m, 3] = 255
                depth_sheet[y0 : y0 + ch, x0 : x0 + cw] = cell_d
        depth_fn = f"{ts_name}_depth.png"
        depth_path = out_path / depth_fn
        Image.fromarray(depth_sheet, mode="RGBA").save(depth_path, format="PNG", optimize=True)
        files_out["depth"] = str(depth_path)

    # Preview image
    preview_fn = f"{ts_name}_preview.png"
    preview_path = out_path / preview_fn
    preview_im = _render_preview_png(diffuse_sheet, normal_sheet, ao_sheet, metrics, b_key, m_key)
    preview_im.save(preview_path, format="PNG")
    files_out["preview"] = str(preview_path)

    # Godot 4.4.1 TileSet `.tres`
    tres_fn = f"{ts_name}_tileset.tres"
    tres_path = out_path / tres_fn
    tres_text = _build_tileset_tres(
        name=ts_name,
        metrics=metrics,
        tiles=tiles,
        diffuse_rgba=diffuse_sheet,
        normal_rgba=normal_sheet,
        diffuse_filename=diffuse_fn,
        normal_filename=normal_fn,
        godot_res_dir=godot_res_dir,
        pal=vol_data["palette"],
        base_rows=base_rows,
        angles=angles,
    )
    tres_path.write_text(tres_text, encoding="utf-8")
    files_out["tileset_tres"] = str(tres_path)

    # Metadata manifest JSON
    tiles_meta = [
        {
            "id": t["id"],
            "category": t["category"],
            "mask": int(t["mask"]),
            "mask_type": t["mask_type"],
            "atlas_coords": [int(t["atlas_col"]), int(t["atlas_row"])],
            "has_collision": bool(t["has_collision"]),
            "navigable": bool(t["navigable"]),
            "terrain_id": int(t["terrain_id"]),
        }
        for t in tiles
    ]
    angle_rows = {str(int(y)): i * base_rows for i, y in enumerate(yaw_list)}
    elapsed_ms = (time.perf_counter() - t_start) * 1000.0

    manifest: dict[str, Any] = {
        "ok": True,
        "schema": TILESET_SCHEMA,
        "name": ts_name,
        "biome": b_key,
        "mode": m_key,
        "tile_vox": tv,
        "floors": fl,
        "floor_h_vox": FLOOR_H_VOX,
        "max_z_vox": max_z,
        "elev_deg": round(float(metrics["elev_deg"]), 4),
        "angles": angles,
        "angle_rows": angle_rows,
        "tile_w_px": int(metrics["tile_w_px"]),
        "tile_d_px": int(metrics["tile_d_px"]),
        "tile_size_px": [int(metrics["tile_w_px"]), int(metrics["tile_d_px"])],
        "atlas_cell_w": cw,
        "atlas_cell_h": ch,
        "atlas_cell_size_px": [cw, ch],
        "atlas_size": [sheet_w, sheet_h],
        "delta_h_even": int(metrics["delta_h"]),
        "texture_origin_y": int(metrics["texture_origin_y"]),
        "floor_step_y": int(metrics["floor_step_y"]),
        "cols": cols,
        "base_rows": base_rows,
        "rows": base_rows * angles,
        "water_row": int(vol_data["water_row"]),
        "road_row": int(vol_data["road_row"]),
        "helper_row": int(vol_data["helper_row"]),
        "tile_count": len(tiles),
        "total_cells_exported": len(tiles) * angles,
        "tileset_tres": str(tres_path),
        "standalone_tres": not bool(godot_res_dir and str(godot_res_dir).strip()),
        "godot_res_dir": str(godot_res_dir) if godot_res_dir else None,
        "maps": sorted(maps_set),
        "files": files_out,
        "elapsed_ms": round(elapsed_ms, 2),
        "tiles": tiles_meta,
    }
    json_fn = f"{ts_name}_tileset.json"
    json_path = out_path / json_fn
    json_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    files_out["tileset_json"] = str(json_path)
    manifest["tileset_json"] = str(json_path)
    return manifest


def encode_tile_map_data(cells: list[tuple[int, int, int, int, int, int]]) -> bytes:
    """Encode Godot 4.4 `TileMapLayer.tile_map_data` (`<H` version=0 + `<hhhhhh` per cell).

    Verified empirically in Godot 4.4.1: `(x, y, source_id, atlas_x, atlas_y, alt_tile)`.
    """
    buf = bytearray(2 + 12 * len(cells))
    struct.pack_into("<H", buf, 0, 0)
    off = 2
    for x, y, src_id, ax, ay, alt in cells:
        struct.pack_into("<hhhhhh", buf, off, int(x), int(y), int(src_id), int(ax), int(ay), int(alt))
        off += 12
    return bytes(buf)


def decode_tile_map_data(raw: bytes) -> list[tuple[int, int, int, int, int, int]]:
    """Decode Godot 4.4 `TileMapLayer.tile_map_data` bytes into cell tuples."""
    if len(raw) < 2 or ((len(raw) - 2) % 12) != 0:
        raise ValueError(f"Invalid tile_map_data byte length {len(raw)}")
    version = struct.unpack_from("<H", raw, 0)[0]
    if version != 0:
        raise ValueError(f"Unsupported tile_map_data version {version} (expected 0)")
    count = (len(raw) - 2) // 12
    return [struct.unpack_from("<hhhhhh", raw, 2 + i * 12) for i in range(count)]


def _compute_neighbor_mask4(mask: np.ndarray, y: int, x: int) -> int:
    H, W = mask.shape
    m = 0
    if y > 0 and mask[y - 1, x]:
        m |= WANG_N
    if x + 1 < W and mask[y, x + 1]:
        m |= WANG_E
    if y + 1 < H and mask[y + 1, x]:
        m |= WANG_S
    if x > 0 and mask[y, x - 1]:
        m |= WANG_W
    return m


def _compute_neighbor_mask8_canonical(mask: np.ndarray, y: int, x: int) -> int:
    H, W = mask.shape
    m = 0
    n = y > 0 and bool(mask[y - 1, x])
    e = x + 1 < W and bool(mask[y, x + 1])
    s = y + 1 < H and bool(mask[y + 1, x])
    w = x > 0 and bool(mask[y, x - 1])
    if n:
        m |= BLOB_N
    if e:
        m |= BLOB_E
    if s:
        m |= BLOB_S
    if w:
        m |= BLOB_W
    if n and e and bool(mask[y - 1, x + 1]):
        m |= BLOB_NE
    if s and e and bool(mask[y + 1, x + 1]):
        m |= BLOB_SE
    if s and w and bool(mask[y + 1, x - 1]):
        m |= BLOB_SW
    if n and w and bool(mask[y - 1, x - 1]):
        m |= BLOB_NW
    return canonicalize_blob47_mask(m)


def _render_map_2d_preview(
    cell_w: int,
    cell_d: int,
    water_m: np.ndarray,
    road_m: np.ndarray,
    floor_lvl: np.ndarray,
    bridge_m: np.ndarray,
    pal: dict[str, Any],
    props: list[dict[str, Any]],
) -> Image.Image:
    """Render clean orthographic top-down biome-colored preview of the quantized 2D map."""
    img = np.zeros((cell_d, cell_w, 3), dtype=np.uint8)
    img[:] = pal["ground"]
    img[floor_lvl == 1] = _scale_u8(pal["cliff_mid"], 1.08)
    img[floor_lvl >= 2] = _scale_u8(pal["cliff_light"], 1.15)
    img[water_m] = pal["water_deep"]
    img[road_m] = pal["road"]
    img[bridge_m] = pal["bridge_trim"]

    scale = max(1, min(4, 512 // max(1, cell_w)))
    pil = Image.fromarray(img, mode="RGB").resize((cell_w * scale, cell_d * scale), Image.Resampling.NEAREST)
    draw = ImageDraw.Draw(pil)
    for pr in props:
        px = int(pr["tile_x"] * scale + scale // 2)
        py = int(pr["tile_y"] * scale + scale // 2)
        r = max(2, scale)
        draw.ellipse((px - r, py - r, px + r, py + r), fill=(255, 220, 96), outline=(24, 24, 24))
    return pil


def _build_map_2d_tscn(
    *,
    root_name: str,
    tileset_res_path: str,
    layers: list[tuple[str, int, bytes]],
    props_meta: list[dict[str, Any]],
    tile_w_px: int,
    tile_d_px: int,
) -> str:
    """Emit Godot 4.4.1 `.tscn` containing stacked `TileMapLayer` nodes + props batch node."""
    lines: list[str] = [
        "[gd_scene load_steps=2 format=3]",
        "",
        f'[ext_resource type="TileSet" path="{tileset_res_path}" id="1_tileset"]',
        "",
        f'[node name="{root_name}" type="Node2D"]',
        f'metadata/tile_size_px = Vector2i({tile_w_px}, {tile_d_px})',
        "",
    ]
    for layer_name, pos_y, raw_bytes in layers:
        data_str = ",".join(map(str, raw_bytes))
        lines.extend(
            [
                f'[node name="{layer_name}" type="TileMapLayer" parent="."]',
                "y_sort_enabled = true",
            ]
        )
        if layer_name == "RoadLayer":
            # Avoid duplicate overlapping navmesh edges with GroundLayer in Godot 4.4
            lines.append("navigation_enabled = false")
        if pos_y != 0:
            lines.append(f"position = Vector2(0, {pos_y})")
        lines.extend(
            [
                f"tile_map_data = PackedByteArray({data_str})",
                'tile_set = ExtResource("1_tileset")',
                "",
            ]
        )

    lines.extend(
        [
            '[node name="Props" type="Node2D" parent="."]',
            "y_sort_enabled = true",
            'metadata/node_class = "SpriteStackBatch2D"',
            f"metadata/prop_count = {len(props_meta)}",
            f"metadata/props_json = {json.dumps(json.dumps(props_meta))}",
            "",
        ]
    )
    return "\n".join(lines)


def export_vsmap_to_godot_2d(
    map_path_or_dict: str | os.PathLike[str] | dict[str, Any],
    out_dir: str | os.PathLike[str],
    mode: str = "wang16",
    tile_vox: int = 16,
    floors: int = 2,
    elev_deg: float = 42.8,
    seed: int = 42,
    godot_res_dir: str | None = None,
) -> dict[str, Any]:
    """Convert a `vsmap/1` map file or dict into a Godot 4.4 multi-`TileMapLayer` `.tscn` bundle."""
    if isinstance(map_path_or_dict, dict):
        map_data = map_path_or_dict
        map_name = _safe_name(str(map_data.get("name", "map")), fallback="map")
    else:
        mp = Path(map_path_or_dict).expanduser().resolve()
        map_data = load_rts_map(mp)
        map_name = _safe_name(str(map_data.get("name") or mp.stem.replace(".vsmap", "")), fallback="map")

    if str(map_data.get("schema", "")) != "vsmap/1":
        raise ValueError(f"Expected vsmap/1 schema, got {map_data.get('schema')!r}")

    biome = str(map_data.get("biome", "temperate")).strip().lower()
    b_key, tv, fl, m_key = _validate_params(biome, tile_vox, floors, mode)

    gw = int(map_data["grid_w"])
    gd = int(map_data["grid_d"])
    cell_q10 = int(map_data.get("cell_size_q10", 8192))
    water_q10 = int(map_data.get("water_level_q10", 0))
    splat_sz = int(map_data["splat_size"])

    expected_h = gw * gd * 4
    expected_s = splat_sz * splat_sz * 4
    if "heights_q10_bytes" in map_data and map_data["heights_q10_bytes"] is not None:
        hb = map_data["heights_q10_bytes"]
        if isinstance(hb, bool) or not isinstance(hb, int) or hb != expected_h:
            raise ValueError(f"heights_q10_bytes={hb!r} != expected {expected_h}")
    if "splat_rgba8_bytes" in map_data and map_data["splat_rgba8_bytes"] is not None:
        sb = map_data["splat_rgba8_bytes"]
        if isinstance(sb, bool) or not isinstance(sb, int) or sb != expected_s:
            raise ValueError(f"splat_rgba8_bytes={sb!r} != expected {expected_s}")
    heights_q10 = decode_heights_q10_b64(str(map_data["heights_q10_i32_zlib_b64"]), expected_h).reshape((gd, gw))
    splat = decode_splat_rgba8_b64(str(map_data["splat_rgba8_zlib_b64"]), expected_s).reshape((splat_sz, splat_sz, 4))
    map_data_out = dict(map_data)
    map_data_out["heights_q10_bytes"] = expected_h
    map_data_out["splat_rgba8_bytes"] = expected_s

    cw = gw - 1
    cd = gd - 1
    h_i64 = heights_q10.astype(np.int64)
    cell_h = (h_i64[:cd, :cw] + h_i64[:cd, 1:] + h_i64[1:, :cw] + h_i64[1:, 1:]) >> 2
    dhx = ((h_i64[:cd, 1:] + h_i64[1:, 1:]) - (h_i64[:cd, :cw] + h_i64[1:, :cw])) >> 1
    dhy = ((h_i64[1:, :cw] + h_i64[1:, 1:]) - (h_i64[:cd, :cw] + h_i64[:cd, 1:])) >> 1

    # Export matching biome tileset into out_dir
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)
    ts_manifest = export_voxel_tileset(
        biome=b_key,
        out_dir=out_path,
        mode=m_key,
        tile_vox=tv,
        floors=fl,
        elev_deg=elev_deg,
        angles=1,
        maps=("normal", "depth", "ao"),
        seed=seed,
        godot_res_dir=godot_res_dir,
        name=f"{map_name}_{m_key}",
    )

    water_row = int(ts_manifest["water_row"])
    road_row = int(ts_manifest["road_row"])
    helper_row = int(ts_manifest["helper_row"])
    floor_step_y = int(ts_manifest["floor_step_y"])
    tw = int(ts_manifest["tile_w_px"])
    td = int(ts_manifest["tile_d_px"])

    # Quantize cell heights into water (< water_level_q10), ground (0), cliff_1..cliff_{fl}
    water_m = cell_h < water_q10
    dry_vals = cell_h[~water_m]
    plateau_q10 = int(np.median(dry_vals)) if dry_vals.size > 0 else 18 * Q10_SCALE
    dh_vox = (cell_h - plateau_q10).astype(np.float64) / float(Q10_SCALE)

    floor_lvl = np.zeros((cd, cw), dtype=np.int32)
    thresholds = (3.0, 10.0, 18.0)
    for lvl_idx in range(1, fl + 1):
        thr = thresholds[lvl_idx - 1]
        floor_lvl[(~water_m) & (dh_vox >= thr)] = lvl_idx

    # Sample splat channel B (`> 90`) on dual-cell grid for roads
    sy_idx = np.clip((np.arange(cd) * splat_sz) // max(1, cd), 0, splat_sz - 1)
    sx_idx = np.clip((np.arange(cw) * splat_sz) // max(1, cw), 0, splat_sz - 1)
    road_m = (splat[sy_idx[:, None], sx_idx[None, :], 2] > 90) & (~water_m)

    # Detect bridges from `platforms`
    half_w_q10 = (cw * cell_q10) >> 1
    half_d_q10 = (cd * cell_q10) >> 1
    bridge_ew_m = np.zeros((cd, cw), dtype=bool)
    bridge_ns_m = np.zeros((cd, cw), dtype=bool)
    for plat in map_data.get("platforms") or []:
        gx0 = max(0, (int(plat.get("min_x_q10", 0)) + half_w_q10) // cell_q10)
        gx1 = min(cw - 1, (int(plat.get("max_x_q10", 0)) - 1 + half_w_q10) // cell_q10)
        gy0 = max(0, (int(plat.get("min_y_q10", 0)) + half_d_q10) // cell_q10)
        gy1 = min(cd - 1, (int(plat.get("max_y_q10", 0)) - 1 + half_d_q10) // cell_q10)
        if gx0 <= gx1 and gy0 <= gy1:
            axis = str(plat.get("ramp_axis", "x")).lower()
            if axis == "y":
                bridge_ns_m[gy0 : gy1 + 1, gx0 : gx1 + 1] = True
            else:
                bridge_ew_m[gy0 : gy1 + 1, gx0 : gx1 + 1] = True
    bridge_any = bridge_ew_m | bridge_ns_m

    # Build TileMapLayer cell lists
    water_cells: list[tuple[int, int, int, int, int, int]] = []
    ground_cells: list[tuple[int, int, int, int, int, int]] = []
    road_cells: list[tuple[int, int, int, int, int, int]] = []
    cliff_cells_by_lvl: dict[int, list[tuple[int, int, int, int, int, int]]] = {
        lvl: [] for lvl in range(1, fl + 1)
    }

    slope_ramp_thr = int(1.5 * Q10_SCALE)

    for gy in range(cd):
        for gx in range(cw):
            if water_m[gy, gx]:
                wm = _compute_neighbor_mask4(water_m, gy, gx)
                water_cells.append((gx, gy, 0, wm, water_row, 0))
            else:
                # Deterministic flat ground variation tile
                var_i = int((gx * 73856093 ^ gy * 19349663 ^ int(seed)) & 3)
                ground_cells.append((gx, gy, 0, var_i, helper_row, 0))

            if bridge_ew_m[gy, gx]:
                road_cells.append((gx, gy, 0, 8, helper_row, 0))
            elif bridge_ns_m[gy, gx]:
                road_cells.append((gx, gy, 0, 9, helper_row, 0))
            elif road_m[gy, gx]:
                rm = _compute_neighbor_mask4(road_m | bridge_any, gy, gx)
                road_cells.append((gx, gy, 0, rm, road_row, 0))

    # Populate cliff layers 1..floors (with slope-detected directional ramps on edges)
    ramp_col_map = {"n": 4, "e": 5, "s": 6, "w": 7}
    for lvl in range(1, fl + 1):
        occ_lvl = floor_lvl >= lvl
        ys, xs = np.nonzero(occ_lvl)
        for gy_i, gx_i in zip(ys.tolist(), xs.tolist()):
            # Check if boundary cell is a smooth ramp slope
            ax_dx = int(dhx[gy_i, gx_i])
            ax_dy = int(dhy[gy_i, gx_i])
            on_edge = _compute_neighbor_mask4(occ_lvl, gy_i, gx_i) != 15
            if on_edge and max(abs(ax_dx), abs(ax_dy)) >= slope_ramp_thr and max(abs(ax_dx), abs(ax_dy)) < int(4.5 * Q10_SCALE):
                if abs(ax_dy) >= abs(ax_dx):
                    rdir = "s" if ax_dy > 0 else "n"
                else:
                    rdir = "e" if ax_dx > 0 else "w"
                cliff_cells_by_lvl[lvl].append((gx_i, gy_i, 0, ramp_col_map[rdir], helper_row, 0))
                continue

            if m_key == "wang16":
                wm = _compute_neighbor_mask4(occ_lvl, gy_i, gx_i)
                cliff_cells_by_lvl[lvl].append((gx_i, gy_i, 0, wm, 0, 0))
            else:
                bm = _compute_neighbor_mask8_canonical(occ_lvl, gy_i, gx_i)
                bidx = BLOB47_TO_INDEX[bm]
                cliff_cells_by_lvl[lvl].append(
                    (gx_i, gy_i, 0, bidx % ATLAS_COLS, bidx // ATLAS_COLS, 0)
                )

    # Convert props from Q10 world coords into tile coordinates
    props_meta: list[dict[str, Any]] = []
    for pr in map_data.get("props") or []:
        px_q = int(pr.get("x_q10", 0))
        py_q = int(pr.get("y_q10", 0))
        pz_q = int(pr.get("z_q10", plateau_q10))
        tx = max(0, min(cw - 1, (px_q + half_w_q10) // cell_q10))
        ty = max(0, min(cd - 1, (py_q + half_d_q10) // cell_q10))
        props_meta.append(
            {
                "id": str(pr.get("id", "prop")),
                "asset_id": str(pr.get("asset_id", "pine_tree")),
                "tile_x": int(tx),
                "tile_y": int(ty),
                "pos_px": [int(tx * tw + tw // 2), int(ty * td + td // 2)],
                "z_vox": round(float(pz_q) / float(Q10_SCALE), 3),
                "yaw_deg": round((int(pr.get("yaw_bam", 0)) * 360.0) / 4096.0, 2),
            }
        )

    layers_packed: list[tuple[str, int, bytes]] = [
        ("WaterLayer", 0, encode_tile_map_data(water_cells)),
        ("GroundLayer", 0, encode_tile_map_data(ground_cells)),
        ("RoadLayer", 0, encode_tile_map_data(road_cells)),
    ]
    used_cells: dict[str, int] = {
        "WaterLayer": len(water_cells),
        "GroundLayer": len(ground_cells),
        "RoadLayer": len(road_cells),
    }
    for lvl in range(1, fl + 1):
        lname = f"CliffLayer{lvl}"
        cells = cliff_cells_by_lvl[lvl]
        layers_packed.append((lname, -lvl * floor_step_y, encode_tile_map_data(cells)))
        used_cells[lname] = len(cells)

    tres_path = Path(ts_manifest["tileset_tres"])
    if godot_res_dir and str(godot_res_dir).strip():
        res_clean = str(godot_res_dir).strip()
        prefix = res_clean.rstrip("/") + "/" if res_clean.startswith("res://") else "res://" + res_clean.strip("/") + "/"
        tileset_ref = f"{prefix}{tres_path.name}"
    else:
        # Absolute path loads cleanly via ResourceLoader.load("/tmp/.../map_2d.tscn") with ZERO .import!
        tileset_ref = str(tres_path)

    tscn_fn = f"{map_name}_2d.tscn"
    tscn_path = out_path / tscn_fn
    tscn_text = _build_map_2d_tscn(
        root_name=f"{map_name}_2d",
        tileset_res_path=tileset_ref,
        layers=layers_packed,
        props_meta=props_meta,
        tile_w_px=tw,
        tile_d_px=td,
    )
    tscn_path.write_text(tscn_text, encoding="utf-8")

    # Preview PNG
    preview_fn = f"{map_name}_2d_preview.png"
    preview_path = out_path / preview_fn
    pal = _biome_palette(b_key)
    prev_im = _render_map_2d_preview(cw, cd, water_m, road_m, floor_lvl, bridge_any, pal, props_meta)
    prev_im.save(preview_path, format="PNG")

    manifest: dict[str, Any] = {
        "ok": True,
        "schema": MAP2D_SCHEMA,
        "map_name": map_name,
        "biome": b_key,
        "mode": m_key,
        "grid_w": gw,
        "grid_d": gd,
        "dual_cells": [cw, cd],
        "tile_vox": tv,
        "floors": fl,
        "elev_deg": float(ts_manifest["elev_deg"]),
        "tile_size_px": [tw, td],
        "atlas_cell_size_px": list(ts_manifest["atlas_cell_size_px"]),
        "delta_h_even": int(ts_manifest["delta_h_even"]),
        "texture_origin_y": int(ts_manifest["texture_origin_y"]),
        "floor_step_y": floor_step_y,
        "tile_count": int(ts_manifest["tile_count"]),
        "tileset_tres": str(tres_path),
        "scene_tscn": str(tscn_path),
        "preview_png": str(preview_path),
        "layers": [name for name, _py, _b in layers_packed],
        "used_cells": used_cells,
        "total_used_cells": int(sum(used_cells.values())),
        "bridge_cells": int(bridge_any.sum()),
        "prop_count": len(props_meta),
        "props": props_meta,
        "tileset_manifest": ts_manifest["tileset_json"],
    }
    man_path = out_path / "map_2d_manifest.json"
    manifest["manifest_json"] = str(man_path)
    manifest["files"] = {
        "scene_tscn": str(tscn_path),
        "tileset_tres": str(tres_path),
        "tileset_json": str(ts_manifest["tileset_json"]),
        "preview_png": str(preview_path),
        "manifest_json": str(man_path),
    }
    man_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


VST2D_SCHEMA = "vst2d/1"
VST2D_MAX_STATE_BYTES = 262144
VST2D_MAX_CRATERS = 64
VST2D_MAX_UNITS = 128
VST2D_MAX_POINT_LIGHTS = 16
VST2D_MAX_TACTICAL_RINGS = 16
VST2D_MAX_WORLD_XY = 8192.0
VST2D_MAX_WORLD_Z = 512.0
VST2D_MAX_LIGHT_RADIUS = 512.0
VST2D_MAX_LIGHT_INTENSITY = 4.0
VST2D_MAX_SEARCHLIGHTS = 4
VST2D_MAX_SEARCHLIGHT_RANGE = 512.0
VST2D_MAX_SEARCHLIGHT_INTENSITY = 4.0
VST2D_MAX_SEARCHLIGHT_ORBIT = 512.0
VST2D_MAX_VPL_LIGHT_STEPS = 32
VST2D_MAX_RING_RADIUS = 512.0
VST2D_MAX_RING_WIDTH = 32.0

_CANVAS2D_BIOMES: frozenset[str] = frozenset(
    {"temperate", "desert", "arctic", "archipelago", "urban_ruins"}
)
_SAFE_RES_SEG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
_SAFE_UNIT_NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_CLASS_NAME_LINE_RE = re.compile(r"^[ \t]*class_name[ \t]+\w+[ \t]*\r?\n?", re.MULTILINE)
_CANVAS2D_BUNDLE_SCRIPTS: tuple[str, ...] = (
    "VoxelTerrainCanvas2D.gd",
    "SpriteStack2D.gd",
    "SpriteStackBatch2D.gd",
    "SpriteStackMotion2D.gd",
    "SpriteStackVfx2D.gd",
)
_CANVAS2D_BUNDLE_SHADERS: tuple[str, ...] = (
    "voxel_terrain_canvas2d.gdshader",
    "sprite_stack.gdshader",
    "sprite_stack_fast.gdshader",
    "pixel_presenter_2d.gdshader",
)


def _has_control_chars(s: str) -> bool:
    return any(ord(ch) < 32 or ord(ch) == 127 for ch in s)


def _validate_res_dir_str(
    raw: Any,
    field_name: str,
    *,
    allow_root: bool = False,
) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise ValueError(f"Field '{field_name}' must be a string or null")
    s = raw.strip()
    if not s:
        return None
    if _has_control_chars(s) or "\\" in s or '"' in s or "'" in s:
        raise ValueError(f"Invalid characters in '{field_name}'")
    if "://" in s:
        if not s.startswith("res://"):
            raise ValueError(f"Field '{field_name}' only allows the 'res://' scheme")
        rel = s[len("res://") :]
    else:
        rel = s
    if allow_root and rel.strip("/") == "":
        return "res://"
    if not rel or rel.startswith("/") or rel.startswith("~") or ":" in rel:
        raise ValueError(f"Field '{field_name}' must be a safe 'res://' or relative path")
    parts = [p for p in rel.split("/") if p]
    if not parts:
        raise ValueError(f"Field '{field_name}' must specify a directory path")
    for p in parts:
        if p in (".", "..") or ".." in p or not _SAFE_RES_SEG_RE.fullmatch(p):
            raise ValueError(f"Unsafe path segment in '{field_name}': {p!r}")
    return "res://" + "/".join(parts)


def _req_finite_float(
    val: Any,
    name: str,
    *,
    min_val: float | None = None,
    max_val: float | None = None,
    exclusive_min: bool = False,
) -> float:
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        raise ValueError(f"Field '{name}' must be a finite number (got {type(val).__name__})")
    f = float(val)
    if not math.isfinite(f):
        raise ValueError(f"Field '{name}' must be finite")
    if min_val is not None:
        if exclusive_min and not (f > min_val):
            raise ValueError(f"Field '{name}' must be > {min_val} (got {f})")
        if not exclusive_min and f < min_val:
            raise ValueError(f"Field '{name}' must be >= {min_val} (got {f})")
    if max_val is not None and f > max_val:
        raise ValueError(f"Field '{name}' must be <= {max_val} (got {f})")
    return f


def _req_int_range(val: Any, name: str, *, min_val: int, max_val: int) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise ValueError(f"Field '{name}' must be an integer (got {type(val).__name__})")
    if val < min_val or val > max_val:
        raise ValueError(f"Field '{name}' must be in [{min_val}, {max_val}] (got {val})")
    return int(val)


def _req_bool(val: Any, name: str) -> bool:
    if not isinstance(val, bool):
        raise ValueError(f"Field '{name}' must be a boolean (got {type(val).__name__})")
    return val


def _req_xy(val: Any, name: str, *, max_abs: float | None = None) -> list[float]:
    if not isinstance(val, (list, tuple)) or len(val) != 2:
        raise ValueError(f"Field '{name}' must be a 2-element [x, y] list")
    x = _req_finite_float(val[0], f"{name}[0]")
    y = _req_finite_float(val[1], f"{name}[1]")
    if max_abs is not None and (abs(x) > max_abs or abs(y) > max_abs):
        raise ValueError(f"Field '{name}' coordinates must satisfy |xy| <= {max_abs}")
    return [x, y]


def _req_json_vec(
    val: Any,
    name: str,
    *,
    lengths: tuple[int, ...],
    min_val: float | None = None,
    max_val: float | None = None,
) -> list[float]:
    if not isinstance(val, list) or len(val) not in lengths:
        exp = "/".join(str(n) for n in lengths)
        raise ValueError(f"Field '{name}' must be a list of length {exp}")
    out: list[float] = []
    for idx, item in enumerate(val):
        out.append(
            _req_finite_float(item, f"{name}[{idx}]", min_val=min_val, max_val=max_val)
        )
    return out


def validate_vst2d_point_lights(raw_lights: Any) -> list[dict[str, Any]]:
    """Validate optional `vst2d/1` `point_lights` array (strict JSON parity with VoxelTerrainCanvas2D.gd)."""
    if not isinstance(raw_lights, list):
        raise ValueError("state['point_lights'] must be a list")
    if len(raw_lights) > VST2D_MAX_POINT_LIGHTS:
        raise ValueError(f"state['point_lights'] exceeds max count ({VST2D_MAX_POINT_LIGHTS})")
    out: list[dict[str, Any]] = []
    for idx, item in enumerate(raw_lights):
        if not isinstance(item, dict):
            raise ValueError(f"point_lights[{idx}] must be a dict")
        if "pos_vs" not in item:
            raise ValueError(f"point_lights[{idx}].pos_vs is required")
        pos = _req_json_vec(item["pos_vs"], f"point_lights[{idx}].pos_vs", lengths=(3,))
        if abs(pos[0]) > VST2D_MAX_WORLD_XY or abs(pos[1]) > VST2D_MAX_WORLD_XY:
            raise ValueError(f"point_lights[{idx}].pos_vs xy must satisfy |xy| <= {VST2D_MAX_WORLD_XY}")
        if abs(pos[2]) > VST2D_MAX_WORLD_Z:
            raise ValueError(f"point_lights[{idx}].pos_vs z must satisfy |z| <= {VST2D_MAX_WORLD_Z}")
        if "radius_vox" not in item:
            raise ValueError(f"point_lights[{idx}].radius_vox is required")
        rad = _req_finite_float(
            item["radius_vox"],
            f"point_lights[{idx}].radius_vox",
            min_val=0.0,
            max_val=VST2D_MAX_LIGHT_RADIUS,
            exclusive_min=True,
        )
        if "color" not in item:
            raise ValueError(f"point_lights[{idx}].color is required")
        col = _req_json_vec(item["color"], f"point_lights[{idx}].color", lengths=(3,), min_val=0.0, max_val=1.0)
        inten = (
            _req_finite_float(
                item["intensity"],
                f"point_lights[{idx}].intensity",
                min_val=0.0,
                max_val=VST2D_MAX_LIGHT_INTENSITY,
            )
            if "intensity" in item
            else 1.0
        )
        out.append({"pos_vs": pos, "radius_vox": rad, "color": col, "intensity": inten})
    return out


VST2D_SEARCHLIGHT_KEYS: frozenset[str] = frozenset({
    "id",
    "origin_vox",
    "target_xy",
    "cone_rad",
    "range_vox",
    "color",
    "intensity",
    "behavior_mode",
    "sweep_amp_rad",
    "sweep_speed",
    "orbit_radius_vox",
    "phase",
})


def validate_vst2d_searchlights(raw_lights: Any) -> list[dict[str, Any]]:
    """Validate optional `vst2d/1` `searchlights` array (strict JSON parity with VoxelTerrainCanvas2D.gd)."""
    if not isinstance(raw_lights, list):
        raise ValueError("state['searchlights'] must be a list")
    if len(raw_lights) > VST2D_MAX_SEARCHLIGHTS:
        raise ValueError(f"state['searchlights'] exceeds max count ({VST2D_MAX_SEARCHLIGHTS})")
    out: list[dict[str, Any]] = []
    for idx, item in enumerate(raw_lights):
        if not isinstance(item, dict):
            raise ValueError(f"searchlights[{idx}] must be a dict")
        unknown = set(item.keys()) - VST2D_SEARCHLIGHT_KEYS
        if unknown:
            raise ValueError(
                f"searchlights[{idx}] contains unknown key(s): {sorted(unknown, key=str)}"
            )
        lid = item.get("id")
        if not isinstance(lid, str) or not _SAFE_UNIT_NAME_RE.fullmatch(lid):
            raise ValueError(
                f"searchlights[{idx}].id must match ^[A-Za-z0-9_-]{{1,64}}$ (got {lid!r})"
            )
        if "origin_vox" not in item:
            raise ValueError(f"searchlights[{idx}].origin_vox is required")
        orig = _req_json_vec(item["origin_vox"], f"searchlights[{idx}].origin_vox", lengths=(3,))
        if abs(orig[0]) > VST2D_MAX_WORLD_XY or abs(orig[1]) > VST2D_MAX_WORLD_XY:
            raise ValueError(
                f"searchlights[{idx}].origin_vox xy must satisfy |xy| <= {VST2D_MAX_WORLD_XY}"
            )
        if abs(orig[2]) > VST2D_MAX_WORLD_Z:
            raise ValueError(
                f"searchlights[{idx}].origin_vox z must satisfy |z| <= {VST2D_MAX_WORLD_Z}"
            )
        if "target_xy" not in item:
            raise ValueError(f"searchlights[{idx}].target_xy is required")
        tgt = _req_json_vec(item["target_xy"], f"searchlights[{idx}].target_xy", lengths=(2,))
        if abs(tgt[0]) > VST2D_MAX_WORLD_XY or abs(tgt[1]) > VST2D_MAX_WORLD_XY:
            raise ValueError(
                f"searchlights[{idx}].target_xy must satisfy |xy| <= {VST2D_MAX_WORLD_XY}"
            )
        cone_rad = (
            _req_finite_float(
                item["cone_rad"],
                f"searchlights[{idx}].cone_rad",
                min_val=0.02,
                max_val=1.35,
            )
            if "cone_rad" in item
            else 0.35
        )
        range_vox = (
            _req_finite_float(
                item["range_vox"],
                f"searchlights[{idx}].range_vox",
                min_val=0.0,
                max_val=VST2D_MAX_SEARCHLIGHT_RANGE,
                exclusive_min=True,
            )
            if "range_vox" in item
            else 160.0
        )
        col = (
            _req_json_vec(
                item["color"],
                f"searchlights[{idx}].color",
                lengths=(3,),
                min_val=0.0,
                max_val=1.0,
            )
            if "color" in item
            else [1.0, 0.96, 0.78]
        )
        intensity = (
            _req_finite_float(
                item["intensity"],
                f"searchlights[{idx}].intensity",
                min_val=0.0,
                max_val=VST2D_MAX_SEARCHLIGHT_INTENSITY,
            )
            if "intensity" in item
            else 1.25
        )
        behavior_mode = (
            _req_int_range(
                item["behavior_mode"],
                f"searchlights[{idx}].behavior_mode",
                min_val=0,
                max_val=3,
            )
            if "behavior_mode" in item
            else 0
        )
        sweep_amp_rad = (
            _req_finite_float(
                item["sweep_amp_rad"],
                f"searchlights[{idx}].sweep_amp_rad",
                min_val=0.0,
                max_val=math.pi,
            )
            if "sweep_amp_rad" in item
            else 0.45
        )
        sweep_speed = (
            _req_finite_float(
                item["sweep_speed"],
                f"searchlights[{idx}].sweep_speed",
                min_val=-16.0,
                max_val=16.0,
            )
            if "sweep_speed" in item
            else 1.1
        )
        orbit_radius_vox = (
            _req_finite_float(
                item["orbit_radius_vox"],
                f"searchlights[{idx}].orbit_radius_vox",
                min_val=0.0,
                max_val=VST2D_MAX_SEARCHLIGHT_ORBIT,
            )
            if "orbit_radius_vox" in item
            else 0.0
        )
        phase = (
            _req_finite_float(
                item["phase"],
                f"searchlights[{idx}].phase",
                min_val=-64.0,
                max_val=64.0,
            )
            if "phase" in item
            else 0.0
        )
        out.append(
            {
                "id": lid,
                "origin_vox": orig,
                "target_xy": tgt,
                "cone_rad": cone_rad,
                "range_vox": range_vox,
                "color": col,
                "intensity": intensity,
                "behavior_mode": behavior_mode,
                "sweep_amp_rad": sweep_amp_rad,
                "sweep_speed": sweep_speed,
                "orbit_radius_vox": orbit_radius_vox,
                "phase": phase,
            }
        )
    return out


def validate_vst2d_tactical(raw_tactical: Any) -> dict[str, Any]:
    """Validate optional `vst2d/1` `tactical` object (strict JSON parity with VoxelTerrainCanvas2D.gd)."""
    if not isinstance(raw_tactical, dict):
        raise ValueError("state['tactical'] must be a dict")
    fow_enabled = (
        _req_bool(raw_tactical["fow_enabled"], "tactical.fow_enabled")
        if "fow_enabled" in raw_tactical
        else False
    )
    validated_rings: list[dict[str, Any]] = []
    if "rings" in raw_tactical:
        raw_rings = raw_tactical["rings"]
        if not isinstance(raw_rings, list):
            raise ValueError("tactical.rings must be a list")
        if len(raw_rings) > VST2D_MAX_TACTICAL_RINGS:
            raise ValueError(f"tactical.rings exceeds max count ({VST2D_MAX_TACTICAL_RINGS})")
        for idx, item in enumerate(raw_rings):
            if not isinstance(item, dict):
                raise ValueError(f"tactical.rings[{idx}] must be a dict")
            if "pos_xy" not in item:
                raise ValueError(f"tactical.rings[{idx}].pos_xy is required")
            pos_xy = _req_json_vec(item["pos_xy"], f"tactical.rings[{idx}].pos_xy", lengths=(2,))
            if abs(pos_xy[0]) > VST2D_MAX_WORLD_XY or abs(pos_xy[1]) > VST2D_MAX_WORLD_XY:
                raise ValueError(f"tactical.rings[{idx}].pos_xy must satisfy |xy| <= {VST2D_MAX_WORLD_XY}")
            if "radius_vox" not in item:
                raise ValueError(f"tactical.rings[{idx}].radius_vox is required")
            rad = _req_finite_float(
                item["radius_vox"],
                f"tactical.rings[{idx}].radius_vox",
                min_val=0.0,
                max_val=VST2D_MAX_RING_RADIUS,
                exclusive_min=True,
            )
            width_vox = (
                _req_finite_float(
                    item["width_vox"],
                    f"tactical.rings[{idx}].width_vox",
                    min_val=0.0,
                    max_val=VST2D_MAX_RING_WIDTH,
                    exclusive_min=True,
                )
                if "width_vox" in item
                else 1.5
            )
            if "color" not in item:
                raise ValueError(f"tactical.rings[{idx}].color is required")
            col = _req_json_vec(
                item["color"],
                f"tactical.rings[{idx}].color",
                lengths=(3, 4),
                min_val=0.0,
                max_val=1.0,
            )
            dashed = (
                _req_bool(item["dashed"], f"tactical.rings[{idx}].dashed")
                if "dashed" in item
                else False
            )
            validated_rings.append(
                {
                    "pos_xy": pos_xy,
                    "radius_vox": rad,
                    "width_vox": width_vox,
                    "color": col,
                    "dashed": dashed,
                }
            )
    return {"fow_enabled": fow_enabled, "rings": validated_rings}


VST2D_WATER_KEYS: frozenset[str] = frozenset({
    "enhanced",
    "layers_mask",
    "quantize_levels",
    "caustics_strength",
    "ripple_strength",
    "shore_foam_rings",
    "bed_refraction_strength",
    "wave_amp",
    "trail_budget",
})


def validate_vst2d_water(raw_water: Any) -> dict[str, Any]:
    """Validate optional `vst2d/1` `water` object (strict JSON parity with VoxelTerrainCanvas2D.gd)."""
    if not isinstance(raw_water, dict):
        raise ValueError("state['water'] must be a dict")
    unknown = set(raw_water.keys()) - VST2D_WATER_KEYS
    if unknown:
        raise ValueError(f"state['water'] contains unknown key(s): {sorted(unknown, key=str)}")
    return {
        "enhanced": (
            _req_bool(raw_water["enhanced"], "water.enhanced")
            if "enhanced" in raw_water
            else False
        ),
        "layers_mask": (
            _req_int_range(raw_water["layers_mask"], "water.layers_mask", min_val=0, max_val=63)
            if "layers_mask" in raw_water
            else 63
        ),
        "quantize_levels": (
            _req_finite_float(
                raw_water["quantize_levels"], "water.quantize_levels", min_val=0.0, max_val=16.0
            )
            if "quantize_levels" in raw_water
            else 8.0
        ),
        "caustics_strength": (
            _req_finite_float(
                raw_water["caustics_strength"], "water.caustics_strength", min_val=0.0, max_val=1.0
            )
            if "caustics_strength" in raw_water
            else 0.32
        ),
        "ripple_strength": (
            _req_finite_float(
                raw_water["ripple_strength"], "water.ripple_strength", min_val=0.0, max_val=1.0
            )
            if "ripple_strength" in raw_water
            else 0.55
        ),
        "shore_foam_rings": (
            _req_finite_float(
                raw_water["shore_foam_rings"], "water.shore_foam_rings", min_val=0.0, max_val=6.0
            )
            if "shore_foam_rings" in raw_water
            else 3.0
        ),
        "bed_refraction_strength": (
            _req_finite_float(
                raw_water["bed_refraction_strength"],
                "water.bed_refraction_strength",
                min_val=0.0,
                max_val=1.0,
            )
            if "bed_refraction_strength" in raw_water
            else 0.45
        ),
        "wave_amp": (
            _req_finite_float(raw_water["wave_amp"], "water.wave_amp", min_val=0.0, max_val=3.0)
            if "wave_amp" in raw_water
            else 0.45
        ),
        "trail_budget": (
            _req_int_range(raw_water["trail_budget"], "water.trail_budget", min_val=20, max_val=128)
            if "trail_budget" in raw_water
            else 64
        ),
    }


VST2D_FOLIAGE_KEYS: frozenset[str] = frozenset({
    "grass_enhanced",
    "grass_density",
    "grass_blade_height_px",
    "grass_bend_gain",
    "wind_vec_xy",
    "wind_gust_strength",
    "wind_gust_freq",
})


def validate_vst2d_foliage(raw_foliage: Any) -> dict[str, Any]:
    """Validate optional `vst2d/1` `foliage` object (strict JSON parity with VoxelTerrainCanvas2D.gd)."""
    if not isinstance(raw_foliage, dict):
        raise ValueError("state['foliage'] must be a dict")
    unknown = set(raw_foliage.keys()) - VST2D_FOLIAGE_KEYS
    if unknown:
        raise ValueError(f"state['foliage'] contains unknown key(s): {sorted(unknown, key=str)}")
    return {
        "grass_enhanced": (
            _req_bool(raw_foliage["grass_enhanced"], "foliage.grass_enhanced")
            if "grass_enhanced" in raw_foliage
            else False
        ),
        "grass_density": (
            _req_finite_float(
                raw_foliage["grass_density"], "foliage.grass_density", min_val=0.0, max_val=1.0
            )
            if "grass_density" in raw_foliage
            else 0.65
        ),
        "grass_blade_height_px": (
            _req_finite_float(
                raw_foliage["grass_blade_height_px"],
                "foliage.grass_blade_height_px",
                min_val=1.0,
                max_val=6.0,
            )
            if "grass_blade_height_px" in raw_foliage
            else 3.0
        ),
        "grass_bend_gain": (
            _req_finite_float(
                raw_foliage["grass_bend_gain"], "foliage.grass_bend_gain", min_val=0.0, max_val=3.0
            )
            if "grass_bend_gain" in raw_foliage
            else 1.0
        ),
        "wind_vec_xy": (
            _req_json_vec(
                raw_foliage["wind_vec_xy"],
                "foliage.wind_vec_xy",
                lengths=(2,),
                min_val=-12.0,
                max_val=12.0,
            )
            if "wind_vec_xy" in raw_foliage
            else [0.0, 0.0]
        ),
        "wind_gust_strength": (
            _req_finite_float(
                raw_foliage["wind_gust_strength"],
                "foliage.wind_gust_strength",
                min_val=0.0,
                max_val=3.0,
            )
            if "wind_gust_strength" in raw_foliage
            else 0.35
        ),
        "wind_gust_freq": (
            _req_finite_float(
                raw_foliage["wind_gust_freq"], "foliage.wind_gust_freq", min_val=0.05, max_val=4.0
            )
            if "wind_gust_freq" in raw_foliage
            else 0.65
        ),
    }


def _default_units_from_props(map_data: dict[str, Any], cell_q10: int) -> list[dict[str, Any]]:
    del cell_q10  # props already store world Q10 coordinates
    out: list[dict[str, Any]] = []
    seen_names: set[str] = set()
    for idx, pr in enumerate(map_data.get("props") or []):
        if len(out) >= VST2D_MAX_UNITS:
            break
        if not isinstance(pr, dict):
            continue
        raw_id = str(pr.get("id") or f"prop_{idx}")
        cleaned = re.sub(r"[^A-Za-z0-9_-]+", "_", raw_id).strip("_-")[:56] or f"prop_{idx}"
        uname = cleaned
        suffix = 1
        while uname in seen_names or not _SAFE_UNIT_NAME_RE.fullmatch(uname):
            uname = f"{cleaned[:50]}_{suffix}"
            suffix += 1
        seen_names.add(uname)
        wx = float(int(pr.get("x_q10", 0))) / float(Q10_SCALE)
        wy = float(int(pr.get("y_q10", 0))) / float(Q10_SCALE)
        if not (math.isfinite(wx) and math.isfinite(wy)):
            continue
        if abs(wx) > VST2D_MAX_WORLD_XY or abs(wy) > VST2D_MAX_WORLD_XY:
            continue
        out.append({"name": uname, "world_xy": [round(wx, 3), round(wy, 3)], "unit_height_vox": 12.0})
    return out


def _build_validated_vst2d_state(
    map_data: dict[str, Any],
    portable_map_path: str,
    state_overrides: dict[str, Any] | None,
    *,
    cell_q10: int,
) -> dict[str, Any]:
    map_biome = str(map_data.get("biome", "temperate")).strip().lower()
    if map_biome not in _CANVAS2D_BIOMES:
        map_biome = "temperate"

    state: dict[str, Any] = {
        "schema": VST2D_SCHEMA,
        "map_path": portable_map_path,
        "biome": map_biome,
        "camera": {
            "center_vs": [0.0, 0.0],
            "yaw_deg": 35.0,
            "pitch_deg": 42.8,
            "pixel_scale": 2.0,
        },
        "voxel": {
            "snap_xy": 2.0,
            "step_z": 1.5,
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_elev_deg": 56.5,
            "shadow_strength": 0.56,
            "shading_bands": 5,
            "hue_shift_strength": 0.34,
            "animate_water": True,
        },
        "occlusion": {
            "enabled": True,
            "alpha": 0.28,
        },
        "craters": [],
        "units": _default_units_from_props(map_data, cell_q10),
    }

    if state_overrides is None:
        return state
    if not isinstance(state_overrides, dict):
        raise ValueError("state_overrides must be a dict or null")

    if "schema" in state_overrides and state_overrides["schema"] is not None:
        if str(state_overrides["schema"]) != VST2D_SCHEMA:
            raise ValueError(f"Expected state schema {VST2D_SCHEMA!r}, got {state_overrides['schema']!r}")

    if "map_path" in state_overrides and state_overrides["map_path"] is not None:
        raw_mp = state_overrides["map_path"]
        if not isinstance(raw_mp, str):
            raise ValueError("state['map_path'] must be a string")
        if _has_control_chars(raw_mp) or "\\" in raw_mp or ".." in raw_mp:
            raise ValueError("Unsafe characters or traversal in state['map_path']")
    # Always overwrite exported state's map_path with portable map filename / godot_res_dir path
    state["map_path"] = portable_map_path

    if "biome" in state_overrides and state_overrides["biome"] is not None:
        raw_b = state_overrides["biome"]
        if not isinstance(raw_b, str):
            raise ValueError("state['biome'] must be a string")
        b_norm = raw_b.strip().lower()
        if b_norm not in _CANVAS2D_BIOMES:
            raise ValueError(f"Unsupported biome {raw_b!r}. Allowed: {sorted(_CANVAS2D_BIOMES)}")
        state["biome"] = b_norm

    if "camera" in state_overrides and state_overrides["camera"] is not None:
        cam = state_overrides["camera"]
        if not isinstance(cam, dict):
            raise ValueError("state['camera'] must be a dict")
        if "center_vs" in cam:
            state["camera"]["center_vs"] = _req_xy(cam["center_vs"], "camera.center_vs")
        if "yaw_deg" in cam:
            state["camera"]["yaw_deg"] = _req_finite_float(cam["yaw_deg"], "camera.yaw_deg")
        if "pitch_deg" in cam:
            state["camera"]["pitch_deg"] = _req_finite_float(
                cam["pitch_deg"], "camera.pitch_deg", min_val=15.0, max_val=80.0
            )
        if "pixel_scale" in cam:
            state["camera"]["pixel_scale"] = _req_finite_float(
                cam["pixel_scale"], "camera.pixel_scale", min_val=1.0, max_val=8.0
            )

    if "voxel" in state_overrides and state_overrides["voxel"] is not None:
        vox = state_overrides["voxel"]
        if not isinstance(vox, dict):
            raise ValueError("state['voxel'] must be a dict")
        if "snap_xy" in vox:
            state["voxel"]["snap_xy"] = _req_finite_float(
                vox["snap_xy"], "voxel.snap_xy", min_val=0.5, max_val=8.0
            )
        if "step_z" in vox:
            state["voxel"]["step_z"] = _req_finite_float(
                vox["step_z"], "voxel.step_z", min_val=0.5, max_val=8.0
            )

    if "lighting" in state_overrides and state_overrides["lighting"] is not None:
        lgt = state_overrides["lighting"]
        if not isinstance(lgt, dict):
            raise ValueError("state['lighting'] must be a dict")
        if "sun_az_deg" in lgt:
            state["lighting"]["sun_az_deg"] = _req_finite_float(lgt["sun_az_deg"], "lighting.sun_az_deg")
        if "sun_elev_deg" in lgt:
            state["lighting"]["sun_elev_deg"] = _req_finite_float(
                lgt["sun_elev_deg"], "lighting.sun_elev_deg", min_val=5.0, max_val=89.0
            )
        if "shadow_strength" in lgt:
            state["lighting"]["shadow_strength"] = _req_finite_float(
                lgt["shadow_strength"], "lighting.shadow_strength", min_val=0.0, max_val=1.0
            )
        if "shading_bands" in lgt:
            state["lighting"]["shading_bands"] = _req_int_range(
                lgt["shading_bands"], "lighting.shading_bands", min_val=0, max_val=8
            )
        if "hue_shift_strength" in lgt:
            state["lighting"]["hue_shift_strength"] = _req_finite_float(
                lgt["hue_shift_strength"], "lighting.hue_shift_strength", min_val=0.0, max_val=1.0
            )
        if "animate_water" in lgt:
            state["lighting"]["animate_water"] = _req_bool(lgt["animate_water"], "lighting.animate_water")
        if "vpl_light_steps" in lgt:
            vpl_steps = _req_int_range(
                lgt["vpl_light_steps"],
                "lighting.vpl_light_steps",
                min_val=0,
                max_val=VST2D_MAX_VPL_LIGHT_STEPS,
            )
            if vpl_steps != 0:
                state["lighting"]["vpl_light_steps"] = vpl_steps

    if "occlusion" in state_overrides and state_overrides["occlusion"] is not None:
        occ = state_overrides["occlusion"]
        if not isinstance(occ, dict):
            raise ValueError("state['occlusion'] must be a dict")
        if "enabled" in occ:
            state["occlusion"]["enabled"] = _req_bool(occ["enabled"], "occlusion.enabled")
        if "alpha" in occ:
            state["occlusion"]["alpha"] = _req_finite_float(
                occ["alpha"], "occlusion.alpha", min_val=0.0, max_val=1.0
            )

    if "craters" in state_overrides and state_overrides["craters"] is not None:
        raw_craters = state_overrides["craters"]
        if not isinstance(raw_craters, list):
            raise ValueError("state['craters'] must be a list")
        if len(raw_craters) > VST2D_MAX_CRATERS:
            raise ValueError(f"state['craters'] exceeds max count ({VST2D_MAX_CRATERS})")
        validated_craters: list[dict[str, Any]] = []
        for idx, cr in enumerate(raw_craters):
            if not isinstance(cr, dict):
                raise ValueError(f"craters[{idx}] must be a dict")
            if "xy" not in cr:
                raise ValueError(f"craters[{idx}].xy is required")
            if "radius_vox" not in cr:
                raise ValueError(f"craters[{idx}].radius_vox is required")
            if "depth_vox" not in cr:
                raise ValueError(f"craters[{idx}].depth_vox is required")
            xy = _req_xy(cr["xy"], f"craters[{idx}].xy", max_abs=VST2D_MAX_WORLD_XY)
            rad = _req_finite_float(
                cr["radius_vox"], f"craters[{idx}].radius_vox", min_val=0.0, max_val=512.0, exclusive_min=True
            )
            dep = _req_finite_float(
                cr["depth_vox"], f"craters[{idx}].depth_vox", min_val=0.0, max_val=256.0, exclusive_min=True
            )
            rim = _req_finite_float(
                cr.get("rim_vox", 1.5), f"craters[{idx}].rim_vox", min_val=0.0, max_val=64.0
            )
            validated_craters.append(
                {"xy": xy, "radius_vox": rad, "depth_vox": dep, "rim_vox": rim}
            )
        state["craters"] = validated_craters

    if "units" in state_overrides and state_overrides["units"] is not None:
        raw_units = state_overrides["units"]
        if not isinstance(raw_units, list):
            raise ValueError("state['units'] must be a list")
        if len(raw_units) > VST2D_MAX_UNITS:
            raise ValueError(f"state['units'] exceeds max count ({VST2D_MAX_UNITS})")
        validated_units: list[dict[str, Any]] = []
        for idx, u in enumerate(raw_units):
            if not isinstance(u, dict):
                raise ValueError(f"units[{idx}] must be a dict")
            uname = u.get("name")
            if not isinstance(uname, str) or not _SAFE_UNIT_NAME_RE.fullmatch(uname):
                raise ValueError(f"units[{idx}].name must match ^[A-Za-z0-9_-]{{1,64}}$ (got {uname!r})")
            if "world_xy" not in u:
                raise ValueError(f"units[{idx}].world_xy is required")
            wxy = _req_xy(u["world_xy"], f"units[{idx}].world_xy", max_abs=VST2D_MAX_WORLD_XY)
            uh = _req_finite_float(
                u.get("unit_height_vox", 12.0), f"units[{idx}].unit_height_vox", min_val=1.0, max_val=256.0
            )
            validated_units.append({"name": uname, "world_xy": wxy, "unit_height_vox": uh})
        state["units"] = validated_units

    if "point_lights" in state_overrides and state_overrides["point_lights"] is not None:
        validated_lights = validate_vst2d_point_lights(state_overrides["point_lights"])
        if validated_lights:
            state["point_lights"] = validated_lights

    if "searchlights" in state_overrides and state_overrides["searchlights"] is not None:
        validated_searchlights = validate_vst2d_searchlights(state_overrides["searchlights"])
        if validated_searchlights:
            state["searchlights"] = validated_searchlights

    if "tactical" in state_overrides and state_overrides["tactical"] is not None:
        validated_tactical = validate_vst2d_tactical(state_overrides["tactical"])
        if validated_tactical["fow_enabled"] or validated_tactical["rings"]:
            state["tactical"] = validated_tactical

    if "water" in state_overrides and state_overrides["water"] is not None:
        state["water"] = validate_vst2d_water(state_overrides["water"])

    if "foliage" in state_overrides and state_overrides["foliage"] is not None:
        state["foliage"] = validate_vst2d_foliage(state_overrides["foliage"])

    return state


def _render_canvas2d_preview(
    heights_q10: np.ndarray,
    splat: np.ndarray,
    *,
    biome: str,
    cell_size: float,
    water_level_z: float,
    craters: list[dict[str, Any]],
    units: list[dict[str, Any]],
) -> Image.Image:
    gd, gw = heights_q10.shape
    s_sz = splat.shape[0]
    h_vox = heights_q10.astype(np.float32) / float(Q10_SCALE)

    palette_map = {
        "temperate": ((64, 112, 62), (126, 102, 74), (104, 110, 118), (184, 166, 118)),
        "desert": ((186, 146, 94), (154, 110, 68), (128, 96, 78), (218, 184, 126)),
        "urban_ruins": ((88, 94, 100), (118, 122, 128), (64, 70, 78), (144, 148, 152)),
        "arctic": ((196, 212, 224), (132, 146, 160), (96, 110, 128), (232, 240, 248)),
        "archipelago": ((72, 134, 78), (142, 118, 86), (110, 114, 118), (214, 198, 144)),
    }
    cols = np.asarray(palette_map.get(biome, palette_map["temperate"]), dtype=np.float32)
    w = splat.astype(np.float32) / 255.0
    w_norm = w / np.maximum(w.sum(axis=-1, keepdims=True), 1e-4)
    base_rgb = np.einsum("hwc,cd->hwd", w_norm, cols)

    h_im = Image.fromarray(h_vox, mode="F").resize((s_sz, s_sz), Image.Resampling.BILINEAR)
    h_arr = np.asarray(h_im, dtype=np.float32)
    gy, gx = np.gradient(h_arr)
    shade = np.clip(0.84 + 0.24 * (-gx - gy), 0.45, 1.22)
    rgb_u8 = np.clip(np.round(base_rgb * shade[..., None]), 0.0, 255.0).astype(np.uint8)
    underwater = h_arr < water_level_z
    if underwater.any():
        rgb_u8[underwater] = np.clip(
            rgb_u8[underwater] * 0.45 + np.array([28.0, 72.0, 112.0]) * 0.55, 0.0, 255.0
        ).astype(np.uint8)

    im = Image.fromarray(rgb_u8, mode="RGB")
    target_sz = max(256, min(512, max(s_sz, gw)))
    if im.size != (target_sz, target_sz):
        im = im.resize((target_sz, target_sz), Image.Resampling.NEAREST)

    pw, ph = im.size
    world_w = max(1e-3, float(gw - 1) * cell_size)
    world_d = max(1e-3, float(gd - 1) * cell_size)
    half_w = world_w * 0.5
    half_d = world_d * 0.5
    max_r = max(1, min(pw, ph) // 2)
    draw = ImageDraw.Draw(im)

    for cr in craters:
        cx_w, cy_w = float(cr["xy"][0]), float(cr["xy"][1])
        px = int(round(((cx_w + half_w) / world_w) * float(pw - 1)))
        py = int(round(((cy_w + half_d) / world_d) * float(ph - 1)))
        if px < -max_r or px >= pw + max_r or py < -max_r or py >= ph + max_r:
            continue
        r_px = int(round((float(cr["radius_vox"]) / world_w) * float(pw)))
        r_px = max(3, min(r_px, max_r))
        draw.ellipse((px - r_px, py - r_px, px + r_px, py + r_px), outline=(255, 110, 48), width=2)

    unit_r = max(2, min(4, max_r))
    for u in units:
        ux_w, uy_w = float(u["world_xy"][0]), float(u["world_xy"][1])
        px = int(round(((ux_w + half_w) / world_w) * float(pw - 1)))
        py = int(round(((uy_w + half_d) / world_d) * float(ph - 1)))
        if 0 <= px < pw and 0 <= py < ph:
            draw.ellipse(
                (px - unit_r, py - unit_r, px + unit_r, py + unit_r),
                fill=(255, 224, 96),
                outline=(18, 22, 28),
            )
    return im


def _gd_escape_str(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\r", "").replace("\n", "\\n")


def _build_canvas2d_tscn(
    *,
    root_name: str,
    terrain_script_path: str,
    batch_script_path: str,
    state_file_name: str,
    godot_res_dir: str | None,
) -> str:
    if godot_res_dir is not None:
        state_path_expr = f'"{godot_res_dir}/{state_file_name}"'
    else:
        state_path_expr = (
            "base_dir.path_join(STATE_FILE_NAME) if not base_dir.is_empty() else STATE_FILE_NAME"
        )

    init_code = "\n".join(
        [
            "extends Node2D",
            "",
            f'const STATE_FILE_NAME := "{state_file_name}"',
            "",
            "func _ready() -> void:",
            '\tvar terrain := get_node_or_null("TerrainCanvas")',
            '\tvar batch := get_node_or_null("UnitsBatch")',
            "\tif terrain == null:",
            "\t\treturn",
            "\tvar base_dir: String = scene_file_path.get_base_dir()",
            f"\tvar state_path: String = {state_path_expr}",
            '\tvar res: Dictionary = terrain.call("load_state_json", state_path)',
            '\tif not bool(res.get("ok", false)) or batch == null:',
            "\t\treturn",
            "\tvar f := FileAccess.open(state_path, FileAccess.READ)",
            "\tif f == null:",
            "\t\treturn",
            f"\tif f.get_length() > {VST2D_MAX_STATE_BYTES}:",
            "\t\tf.close()",
            "\t\treturn",
            "\tvar raw_text: String = f.get_as_text()",
            "\tf.close()",
            "\tvar parsed: Variant = JSON.parse_string(raw_text)",
            "\tif not (parsed is Dictionary):",
            "\t\treturn",
            "\tvar st: Dictionary = parsed as Dictionary",
            '\tvar raw_units: Variant = st.get("units", [])',
            "\tif not (raw_units is Array):",
            "\t\treturn",
            "\tvar specs: Array[Dictionary] = []",
            "\tfor item in raw_units:",
            "\t\tif not (item is Dictionary):",
            "\t\t\tcontinue",
            "\t\tvar u: Dictionary = item as Dictionary",
            '\t\tvar uname: String = str(u.get("name", ""))',
            "\t\tvar node_ref: Node = batch.get_node_or_null(uname)",
            "\t\tif node_ref == null or not (node_ref is Node2D):",
            "\t\t\tcontinue",
            '\t\tvar wxy_raw: Variant = u.get("world_xy", [0.0, 0.0])',
            "\t\tvar wxy := Vector2.ZERO",
            "\t\tif wxy_raw is Array and (wxy_raw as Array).size() >= 2:",
            "\t\t\twxy = Vector2(float(wxy_raw[0]), float(wxy_raw[1]))",
            "\t\telif wxy_raw is Vector2:",
            "\t\t\twxy = wxy_raw as Vector2",
            "\t\tspecs.append({",
            '\t\t\t"node": node_ref,',
            '\t\t\t"world_xy": wxy,',
            '\t\t\t"unit_height_vox": float(u.get("unit_height_vox", 12.0)),',
            "\t\t})",
            '\tif terrain.has_method("sync_batch_2d"):',
            '\t\tterrain.call("sync_batch_2d", batch, specs)',
            "\telse:",
            "\t\tif not specs.is_empty():",
            '\t\t\tterrain.call("sync_sprite_stack_units", specs)',
            "",
        ]
    )

    escaped_code = _gd_escape_str(init_code)
    lines = [
        "[gd_scene load_steps=4 format=3]",
        "",
        f'[ext_resource type="Script" path="{terrain_script_path}" id="1_terrain"]',
        f'[ext_resource type="Script" path="{batch_script_path}" id="2_batch"]',
        "",
        '[sub_resource type="GDScript" id="GDScript_init"]',
        f'script/source = "{escaped_code}"',
        "",
        f'[node name="{root_name}" type="Node2D"]',
        'script = SubResource("GDScript_init")',
        "",
        '[node name="TerrainCanvas" type="Node2D" parent="."]',
        "z_index = -2",
        'script = ExtResource("1_terrain")',
        "",
        '[node name="UnitsBatch" type="Node2D" parent="."]',
        "y_sort_enabled = true",
        'script = ExtResource("2_batch")',
        "",
        '[node name="HeroPointLight" type="PointLight2D" parent="."]',
        "position = Vector2(0, -16)",
        "energy = 0.85",
        "color = Color(1, 0.96, 0.88, 1)",
        "",
        '[node name="Camera2D" type="Camera2D" parent="."]',
        "enabled = true",
        "",
    ]
    return "\n".join(lines)


def _copy_canvas2d_bundle_scripts(scripts_dir: Path) -> list[str]:
    studio_root = Path(__file__).resolve().parent.parent
    src_dir = studio_root / "adapters" / "godot"
    scripts_dir.mkdir(parents=True, exist_ok=True)
    rel_files: list[str] = []

    for fname in _CANVAS2D_BUNDLE_SCRIPTS:
        src = src_dir / fname
        if not src.is_file():
            raise FileNotFoundError(f"Missing required Godot script: {src}")
        text = src.read_text(encoding="utf-8")
        # Strip global class_name from bundled copies ONLY so Godot 4.4.1 never hits class hiding errors
        stripped = _CLASS_NAME_LINE_RE.sub("", text)
        dst = scripts_dir / fname
        dst.write_text(stripped, encoding="utf-8")
        rel_files.append(f"scripts/{fname}")

    for fname in _CANVAS2D_BUNDLE_SHADERS:
        src = src_dir / fname
        if not src.is_file():
            raise FileNotFoundError(f"Missing required Godot shader: {src}")
        dst = scripts_dir / fname
        dst.write_text(src.read_text(encoding="utf-8"), encoding="utf-8")
        rel_files.append(f"scripts/{fname}")

    return rel_files


def export_vsmap_to_canvas2d_bundle(
    map_path_or_dict: str | os.PathLike[str] | dict[str, Any],
    out_dir: str | os.PathLike[str],
    state_overrides: dict[str, Any] | None = None,
    bundle_scripts: bool = True,
    godot_res_dir: str | None = None,
    scripts_res_dir: str = "res://",
) -> dict[str, Any]:
    """Export a `vsmap/1` map into a portable Godot 4.4 `VoxelTerrainCanvas2D` (`Track B`) bundle."""
    if not isinstance(bundle_scripts, bool):
        raise ValueError(f"Field 'bundle_scripts' must be a boolean (got {type(bundle_scripts).__name__})")

    norm_godot_res = _validate_res_dir_str(godot_res_dir, "godot_res_dir", allow_root=False)
    norm_scripts_res = _validate_res_dir_str(
        scripts_res_dir if scripts_res_dir is not None else "res://",
        "scripts_res_dir",
        allow_root=True,
    ) or "res://"

    if isinstance(map_path_or_dict, dict):
        map_data = map_path_or_dict
        map_name = _safe_name(str(map_data.get("name", "map")), fallback="map")
    else:
        mp = Path(map_path_or_dict).expanduser().resolve()
        map_data = load_rts_map(mp)
        map_name = _safe_name(str(map_data.get("name") or mp.stem.replace(".vsmap", "")), fallback="map")

    if not isinstance(map_data, dict):
        raise ValueError("map_path_or_dict must resolve to a vsmap/1 dict")
    if str(map_data.get("schema", "")) != "vsmap/1":
        raise ValueError(f"Expected vsmap/1 schema, got {map_data.get('schema')!r}")

    gw = _req_int_range(map_data.get("grid_w"), "grid_w", min_val=2, max_val=513)
    gd = _req_int_range(map_data.get("grid_d"), "grid_d", min_val=2, max_val=513)
    splat_sz = _req_int_range(map_data.get("splat_size"), "splat_size", min_val=16, max_val=512)
    cell_q10 = _req_int_range(map_data.get("cell_size_q10", 8192), "cell_size_q10", min_val=1, max_val=1048576)
    water_q10 = map_data.get("water_level_q10", 0)
    if isinstance(water_q10, bool) or not isinstance(water_q10, int):
        raise ValueError("Field 'water_level_q10' must be an integer")

    expected_h = gw * gd * 4
    expected_s = splat_sz * splat_sz * 4
    if "heights_q10_bytes" in map_data and map_data["heights_q10_bytes"] is not None:
        hb = map_data["heights_q10_bytes"]
        if isinstance(hb, bool) or not isinstance(hb, int) or hb != expected_h:
            raise ValueError(f"heights_q10_bytes={hb!r} != expected {expected_h}")
    if "splat_rgba8_bytes" in map_data and map_data["splat_rgba8_bytes"] is not None:
        sb = map_data["splat_rgba8_bytes"]
        if isinstance(sb, bool) or not isinstance(sb, int) or sb != expected_s:
            raise ValueError(f"splat_rgba8_bytes={sb!r} != expected {expected_s}")
    heights_q10 = decode_heights_q10_b64(str(map_data["heights_q10_i32_zlib_b64"]), expected_h).reshape((gd, gw))
    splat = decode_splat_rgba8_b64(str(map_data["splat_rgba8_zlib_b64"]), expected_s).reshape((splat_sz, splat_sz, 4))
    map_data_out = dict(map_data)
    map_data_out["heights_q10_bytes"] = expected_h
    map_data_out["splat_rgba8_bytes"] = expected_s

    map_fn = f"{map_name}.vsmap.json"
    state_fn = f"{map_name}_state.vst2d.json"
    scene_fn = f"{map_name}_canvas2d.tscn"
    preview_fn = f"{map_name}_canvas2d_preview.png"
    manifest_fn = "canvas2d_manifest.json"

    portable_map_path = f"{norm_godot_res}/{map_fn}" if norm_godot_res is not None else map_fn
    state_dict = _build_validated_vst2d_state(
        map_data,
        portable_map_path,
        state_overrides,
        cell_q10=cell_q10,
    )

    # Determine [ext_resource] paths for all 3 modes
    if bundle_scripts:
        if norm_godot_res is None:
            terrain_script_ref = "scripts/VoxelTerrainCanvas2D.gd"
            batch_script_ref = "scripts/SpriteStackBatch2D.gd"
        else:
            terrain_script_ref = f"{norm_godot_res}/scripts/VoxelTerrainCanvas2D.gd"
            batch_script_ref = f"{norm_godot_res}/scripts/SpriteStackBatch2D.gd"
    else:
        scripts_prefix = norm_scripts_res if norm_scripts_res.endswith("/") else f"{norm_scripts_res}/"
        terrain_script_ref = f"{scripts_prefix}VoxelTerrainCanvas2D.gd"
        batch_script_ref = f"{scripts_prefix}SpriteStackBatch2D.gd"

    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    map_out = out_path / map_fn
    state_out = out_path / state_fn
    scene_out = out_path / scene_fn
    preview_out = out_path / preview_fn
    manifest_out = out_path / manifest_fn

    # 1. Clean portable map copy (with canonical byte counts enforced)
    map_out.write_text(json.dumps(map_data_out, separators=(",", ":"), allow_nan=False), encoding="utf-8")

    # 2. vst2d/1 state JSON
    state_text = json.dumps(state_dict, indent=2, allow_nan=False) + "\n"
    if len(state_text.encode("utf-8")) > VST2D_MAX_STATE_BYTES:
        raise ValueError(f"Exported vst2d/1 state exceeds {VST2D_MAX_STATE_BYTES} bytes cap")
    state_out.write_text(state_text, encoding="utf-8")

    # 3. Godot 4.4 Node2D scene
    scene_root_name = re.sub(r"[^A-Za-z0-9_]", "_", f"{map_name}_canvas2d")
    tscn_text = _build_canvas2d_tscn(
        root_name=scene_root_name,
        terrain_script_path=terrain_script_ref,
        batch_script_path=batch_script_ref,
        state_file_name=state_fn,
        godot_res_dir=norm_godot_res,
    )
    scene_out.write_text(tscn_text, encoding="utf-8")

    # 4. Crisp 2D terrain preview + crater/unit markers (clamped radius)
    cell_size = float(cell_q10) / float(Q10_SCALE)
    water_level_z = float(water_q10) / float(Q10_SCALE)
    preview_im = _render_canvas2d_preview(
        heights_q10,
        splat,
        biome=state_dict["biome"],
        cell_size=cell_size,
        water_level_z=water_level_z,
        craters=state_dict["craters"],
        units=state_dict["units"],
    )
    preview_im.save(preview_out, format="PNG")

    # 5. Optional bundled scripts/shaders (class_name stripped on copied .gd only)
    rel_files = [map_fn, state_fn, scene_fn, preview_fn, manifest_fn]
    if bundle_scripts:
        rel_files.extend(_copy_canvas2d_bundle_scripts(out_path / "scripts"))

    # 6. Portable manifest
    metadata: dict[str, Any] = {
        "schema": VST2D_SCHEMA,
        "map_name": map_name,
        "biome": state_dict["biome"],
        "grid_w": gw,
        "grid_d": gd,
        "cell_size_vox": round(cell_size, 4),
        "crater_count": len(state_dict["craters"]),
        "unit_count": len(state_dict["units"]),
        "bundle_scripts": bool(bundle_scripts),
        "godot_res_dir": norm_godot_res,
        "scripts_res_dir": norm_scripts_res,
        "map_file": map_fn,
        "state_file": state_fn,
        "scene_file": scene_fn,
        "preview_file": preview_fn,
        "manifest_file": manifest_fn,
        "files": rel_files,
    }
    manifest_out.write_text(json.dumps(metadata, indent=2, allow_nan=False) + "\n", encoding="utf-8")

    return {
        "ok": True,
        "schema": VST2D_SCHEMA,
        "out_dir": str(out_path),
        "scene_path": str(scene_out),
        "state_path": str(state_out),
        "map_path": str(map_out),
        "preview_path": str(preview_out),
        "manifest_path": str(manifest_out),
        "state_json": state_dict,
        "metadata": metadata,
    }


# ---------------------------------------------------------------------------
# v1.7.2-s3 Verified 16-Corner 2-Material Autotile (0-Seam Edge-Pair Proof)
# Clean-Room MIT Attribution: 16-corner monotone 5-point transition boundary +
# exhaustive edge-pair seam proof cleanly inspired by `linyshdhhcb/PixelForge` (`v0.3.6`, MIT).
# ---------------------------------------------------------------------------

AUTOTILE_16_SCHEMA = "voxelstack-autotile16/1"
_CORNER_NW = 1
_CORNER_NE = 2
_CORNER_SE = 4
_CORNER_SW = 8

# Deterministic monotone 5-point transition curve along normalized u in [0..1]
# Endpoints (0.0, 0.5) and (1.0, 0.5) guarantee every opposite edge meets at exact midpoint!
_AUTOTILE_CURVE_5PT: tuple[tuple[float, float], ...] = (
    (0.00, 0.50),
    (0.25, 0.44),
    (0.50, 0.40),
    (0.75, 0.44),
    (1.00, 0.50),
)


def _eval_monotone_5pt_curve(t: float) -> float:
    """Evaluate symmetric 5-point piecewise-linear boundary curve on t in [0, 1]."""
    tc = max(0.0, min(1.0, float(t)))
    pts = _AUTOTILE_CURVE_5PT
    for i in range(len(pts) - 1):
        u0, v0 = pts[i]
        u1, v1 = pts[i + 1]
        if tc <= u1 + 1e-12:
            a = (tc - u0) / max(1e-9, u1 - u0)
            return v0 + a * (v1 - v0)
    return pts[-1][1]


def _corner_mask_material_grid(
    mask: int,
    tile_px: int,
    *,
    diagonal_policy: str = "bridge_primary",
) -> np.ndarray:
    """Generate a `(tile_px, tile_px)` uint8 binary material map (`1`=primary, `0`=secondary) for mask `0..15`.

    Corner bit layout: `NW=1, NE=2, SE=4, SW=8`.
    Guarantees exact 1-px edge-class identity on every shared horizontal/vertical edge across all 16 masks!
    """
    m = int(mask) & 0xF
    s = max(8, int(tile_px))
    nw = 1.0 if (m & _CORNER_NW) else 0.0
    ne = 1.0 if (m & _CORNER_NE) else 0.0
    se = 1.0 if (m & _CORNER_SE) else 0.0
    sw = 1.0 if (m & _CORNER_SW) else 0.0

    # Pixel centers in [0, 1] with exact endpoint symmetry: u[0]=0, u[s-1]=1 when s>=2
    u = np.linspace(0.0, 1.0, s, dtype=np.float64)[None, :]  # (1, s) X: 0=W, 1=E
    v = np.linspace(0.0, 1.0, s, dtype=np.float64)[:, None]  # (s, 1) Y: 0=N, 1=S

    # Bilinear corner field; on every border edge (u in {0,1} or v in {0,1}) depends ONLY on that edge's 2 corners!
    bilin = (1.0 - u) * (1.0 - v) * nw + u * (1.0 - v) * ne + u * v * se + (1.0 - u) * v * sw

    # Modulate interior transition with monotone 5-point curve (vanishes identically to 0 on all 4 borders!)
    border_blend = (4.0 * u * (1.0 - u)) * (4.0 * v * (1.0 - v))  # 0 on edges, 1 at center
    curve_shift = np.array([_eval_monotone_5pt_curve(float(x)) - 0.5 for x in u[0]], dtype=np.float64)[None, :]
    field = bilin + 0.35 * border_blend * curve_shift

    # Explicit diagonal saddle policy for mask 5 (NW|SE) and mask 10 (NE|SW)
    if m in (_CORNER_NW | _CORNER_SE, _CORNER_NE | _CORNER_SW):
        pol = str(diagonal_policy or "bridge_primary").strip().lower()
        if pol == "bridge_primary":
            field = field + 0.08 * border_blend
        elif pol == "split_secondary":
            field = field - 0.08 * border_blend
        else:
            raise ValueError(f"Invalid diagonal_policy {diagonal_policy!r}; expected 'bridge_primary' or 'split_secondary'")

    return (field >= 0.5).astype(np.uint8)


def verify_autotile_16_seams(material_tiles: list[np.ndarray]) -> dict[str, Any]:
    """Exhaustively prove 0-seam edge agreement across all compatible adjacent pairs of the 16 corner masks."""
    if len(material_tiles) != 16:
        raise ValueError(f"Expected 16 material tiles, got {len(material_tiles)}")

    mismatches: list[dict[str, Any]] = []
    pairs_checked = 0

    for ma in range(16):
        ta = np.asarray(material_tiles[ma])
        for mb in range(16):
            tb = np.asarray(material_tiles[mb])
            # Horizontal adjacency (A on West, B on East): A's (NE, SE) == B's (NW, SW)
            if bool(ma & _CORNER_NE) == bool(mb & _CORNER_NW) and bool(ma & _CORNER_SE) == bool(mb & _CORNER_SW):
                pairs_checked += 1
                diff_h = int(np.sum(ta[:, -1] != tb[:, 0]))
                if diff_h > 0:
                    mismatches.append({"axis": "EW", "mask_a": ma, "mask_b": mb, "diff_px": diff_h})
            # Vertical adjacency (A on North, B on South): A's (SW, SE) == B's (NW, NE)
            if bool(ma & _CORNER_SW) == bool(mb & _CORNER_NW) and bool(ma & _CORNER_SE) == bool(mb & _CORNER_NE):
                pairs_checked += 1
                diff_v = int(np.sum(ta[-1, :] != tb[0, :]))
                if diff_v > 0:
                    mismatches.append({"axis": "NS", "mask_a": ma, "mask_b": mb, "diff_px": diff_v})

    return {
        "ok": len(mismatches) == 0,
        "pairs_checked": int(pairs_checked),
        "seam_mismatches": len(mismatches),
        "mismatches": mismatches[:16],
    }


def export_verified_autotile_16(
    biome: str,
    out_dir: str | os.PathLike[str],
    *,
    tile_px: int = 16,
    seed: int = 42,
    diagonal_policy: str = "bridge_primary",
    name: str | None = None,
) -> dict[str, Any]:
    """Generate a 16-corner 2-material autotile atlas with exact 0-seam edge-pair proof."""
    b_key = str(biome or "temperate").strip().lower()
    if b_key not in BIOME_CONFIGS:
        raise ValueError(f"Unsupported biome {biome!r}. Supported: {list(SUPPORTED_BIOMES)}")
    s = max(8, min(64, int(tile_px)))
    pol = str(diagonal_policy or "bridge_primary").strip().lower()
    if pol not in ("bridge_primary", "split_secondary"):
        raise ValueError(f"diagonal_policy must be 'bridge_primary' or 'split_secondary', got {diagonal_policy!r}")

    pal = _biome_palette(b_key)
    c_pri = pal["ground"]
    c_sec = pal["road"]
    c_edge = pal["cliff_dark"]

    mat_tiles = [_corner_mask_material_grid(m, s, diagonal_policy=pol) for m in range(16)]
    seam_proof = verify_autotile_16_seams(mat_tiles)
    if not seam_proof["ok"]:
        raise RuntimeError(f"Autotile-16 seam proof failed: {seam_proof['mismatches']}")

    # Deterministic tileable micro-texture noise strictly period-locked at edges so border RGB matches too
    rng = np.random.default_rng(int(seed))
    noise_2d = rng.integers(-6, 7, size=(s, s), dtype=np.int16)
    noise_2d[0, :] = 0
    noise_2d[-1, :] = 0
    noise_2d[:, 0] = 0
    noise_2d[:, -1] = 0

    cols, rows = 4, 4
    atlas = np.zeros((rows * s, cols * s, 4), dtype=np.uint8)
    rgb_tiles: list[np.ndarray] = []
    for m in range(16):
        mt = mat_tiles[m]
        tile_rgb = np.where(mt[..., None] == 1, c_pri[None, None, :], c_sec[None, None, :]).astype(np.int16)
        # Subtle interior transition rim (never touches 1-px outer border!)
        p_mt = np.pad(mt, 1, mode="edge")
        is_trans = (mt == 1) & ((p_mt[:-2, 1:-1] == 0) | (p_mt[2:, 1:-1] == 0) | (p_mt[1:-1, :-2] == 0) | (p_mt[1:-1, 2:] == 0))
        is_trans[0, :] = False
        is_trans[-1, :] = False
        is_trans[:, 0] = False
        is_trans[:, -1] = False
        tile_rgb = np.where(is_trans[..., None], (tile_rgb * 3 + c_edge[None, None, :].astype(np.int16)) // 4, tile_rgb)
        tile_rgb = np.clip(tile_rgb + noise_2d[..., None], 0, 255).astype(np.uint8)
        rgb_tiles.append(tile_rgb)

        r, c = divmod(m, cols)
        atlas[r * s : (r + 1) * s, c * s : (c + 1) * s, :3] = tile_rgb
        atlas[r * s : (r + 1) * s, c * s : (c + 1) * s, 3] = 255

    # Also verify RGB border exact equality across all compatible edge pairs!
    rgb_seam_proof = verify_autotile_16_seams([t[:, :, 0].astype(np.int32) * 65536 + t[:, :, 1].astype(np.int32) * 256 + t[:, :, 2].astype(np.int32) for t in rgb_tiles])
    if not rgb_seam_proof["ok"]:
        raise RuntimeError(f"Autotile-16 RGB seam proof failed: {rgb_seam_proof['mismatches']}")

    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)
    ts_name = _safe_name(name or f"{b_key}_autotile16", fallback="autotile16")
    atlas_file = out_path / f"{ts_name}_atlas.png"
    meta_file = out_path / f"{ts_name}.json"

    im = Image.fromarray(atlas, mode="RGBA")
    try:
        im.save(atlas_file, format="PNG")
    finally:
        im.close()

    meta: dict[str, Any] = {
        "ok": True,
        "schema": AUTOTILE_16_SCHEMA,
        "biome": b_key,
        "mode": "autotile16_verified",
        "tile_count": 16,
        "tile_size_px": [s, s],
        "atlas_size_px": [cols * s, rows * s],
        "diagonal_policy": pol,
        "curve_5pt": [list(pt) for pt in _AUTOTILE_CURVE_5PT],
        "seam_proof": seam_proof,
        "rgb_seam_proof": rgb_seam_proof,
        "files": {
            "atlas": str(atlas_file),
            "manifest": str(meta_file),
        },
    }
    meta_file.write_text(json.dumps(meta, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return meta
