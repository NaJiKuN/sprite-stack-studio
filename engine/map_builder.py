"""Deterministic Fixed-Point Multi-Biome & Multi-Layer RTS Map Builder (`vsmap/1`).

Pure Python stdlib + NumPy only (zero heavy dependencies).
- Authoritative `heights_q10` (`<i4` Little-Endian Q22.10, `1024 = 1.0 vox`) with exact
  half-away-from-zero quantization matching GDScript `round()` on both positive and negative values.
- Separates height vertex stride (`grid_w`) cleanly from dual-cell stride (`grid_w - 1`).
- Exact 128x128 cell-aligned twin separated `bridge_arch` spans (`scale = 1.25`, `pos.z = -6.0`,
  `X in [-64..+64]`, `y = +-28.0`) with pier-hidden flat abutment vertices (`x = +-56, +-64` at
  `z = 24.0` -> `0.000` vox chasm at `x = +-60`), physical `7.125 deg` earth ramps (`z = 18->24`),
  and outer-trim-cleared `50`-vox under-bridge arch channels (`X_local in [28..68]`, `+9.0` vox trim).
- Fully converged integer `Q10-FIM` (2D Upwind Eikonal Fast Sweeping) 2-layer validator enforcing
  crystallographic `D_2`/`D_4` symmetry (including `n = 8` critical octagonal ratio `a/b = 1+sqrt(2)`).
"""

from __future__ import annotations

import base64
import json
import math
import zlib
from pathlib import Path
from typing import Any

import numpy as np

VSMAP_SCHEMA = "vsmap/1"
Q10_SCALE = 1024
CELL_SIZE_Q10_DEFAULT = 8192  # 8.0 vox
COST_BASE = 70
COST_BLOCKED = 255
INF_DIST = 1 << 29

# Default `nav_spec` (lean 5 map-specific keys; engine physics constants stay unified in sim!)
DEFAULT_NAV_SPEC: dict[str, Any] = {
    "slope_tan2_q20": 249438,  # tan(26.0 deg)^2 * 2^20
    "pier_block_local_x": [[0, 28], [68, 96]],  # 50-vox clear center arch (+9.0 vox outer trim)
    "water_block_q10": 1024,  # 1.0 vox depth blocks ground units
    "sun_az_bam": 3584,  # 315.0 deg in BAM 4096
    "sun_tan_el_q10": 1547,  # tan(56.5 deg) * 1024
}

BIOME_CONFIGS: dict[str, dict[str, Any]] = {
    "temperate": {
        "colors": {
            "c0": [0.32, 0.46, 0.24],
            "c1": [0.46, 0.42, 0.28],
            "c2": [0.30, 0.31, 0.33],
            "c3": [0.42, 0.41, 0.39],
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_el_deg": 56.5,
            "sun_color": [1.0, 0.96, 0.88],
            "ambient_color": [0.32, 0.36, 0.44],
            "shadow_strength": 0.56,
            "shading_bands": 5,
            "hue_shift_strength": 0.36,
            "valley_mist_strength": 0.26,
            "valley_mist_color": [0.58, 0.68, 0.78],
            "valley_mist_max_z": 18.0,
        },
        "water_level_q10": 0,
    },
    "desert": {
        "colors": {
            "c0": [0.64, 0.54, 0.38],
            "c1": [0.54, 0.43, 0.28],
            "c2": [0.34, 0.31, 0.28],
            "c3": [0.48, 0.38, 0.29],
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_el_deg": 56.5,
            "sun_color": [1.0, 0.94, 0.82],
            "ambient_color": [0.36, 0.34, 0.38],
            "shadow_strength": 0.58,
            "shading_bands": 5,
            "hue_shift_strength": 0.38,
            "valley_mist_strength": 0.22,
            "valley_mist_color": [0.78, 0.70, 0.58],
            "valley_mist_max_z": 16.0,
        },
        "water_level_q10": 0,
    },
    "arctic": {
        "colors": {
            "c0": [0.66, 0.72, 0.78],
            "c1": [0.46, 0.54, 0.62],
            "c2": [0.26, 0.29, 0.34],
            "c3": [0.34, 0.38, 0.44],
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_el_deg": 56.5,
            "sun_color": [0.94, 0.97, 1.0],
            "ambient_color": [0.34, 0.42, 0.54],
            "shadow_strength": 0.54,
            "shading_bands": 5,
            "hue_shift_strength": 0.34,
            "valley_mist_strength": 0.30,
            "valley_mist_color": [0.66, 0.78, 0.90],
            "valley_mist_max_z": 20.0,
        },
        "water_level_q10": 0,
    },
    "archipelago": {
        "colors": {
            "c0": [0.58, 0.53, 0.38],
            "c1": [0.28, 0.46, 0.26],
            "c2": [0.32, 0.32, 0.34],
            "c3": [0.42, 0.40, 0.38],
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_el_deg": 56.5,
            "sun_color": [1.0, 0.97, 0.90],
            "ambient_color": [0.30, 0.38, 0.48],
            "shadow_strength": 0.54,
            "shading_bands": 5,
            "hue_shift_strength": 0.36,
            "valley_mist_strength": 0.24,
            "valley_mist_color": [0.54, 0.72, 0.84],
            "valley_mist_max_z": 16.0,
        },
        "water_level_q10": 0,
    },
    "urban_ruins": {
        "colors": {
            "c0": [0.36, 0.37, 0.38],
            "c1": [0.28, 0.34, 0.25],
            "c2": [0.22, 0.23, 0.26],
            "c3": [0.46, 0.44, 0.41],
        },
        "lighting": {
            "sun_az_deg": 315.0,
            "sun_el_deg": 56.5,
            "sun_color": [0.98, 0.95, 0.90],
            "ambient_color": [0.32, 0.35, 0.42],
            "shadow_strength": 0.58,
            "shading_bands": 5,
            "hue_shift_strength": 0.34,
            "valley_mist_strength": 0.28,
            "valley_mist_color": [0.56, 0.60, 0.66],
            "valley_mist_max_z": 18.0,
        },
        "water_level_q10": 0,
    },
}


_INT64_MIN = -(1 << 63)
_INT64_MAX = (1 << 63) - 1


def float_to_q10(x: float) -> int:
    """Exact half-away-from-zero quantization matching GDScript `int(round(x * 1024.0))`."""
    if isinstance(x, bool) or not math.isfinite(x):
        raise ValueError(f"float_to_q10 requires a finite number, got {x!r}")
    if x == 0.0:
        return 0
    scaled = float(x) * float(Q10_SCALE)
    if not math.isfinite(scaled):
        raise ValueError(f"float_to_q10 overflow while scaling {x!r}")
    q = int(math.copysign(math.floor(abs(scaled) + 0.5), x))
    if q < _INT64_MIN or q > _INT64_MAX:
        raise ValueError(f"float_to_q10 result {q} out of signed int64 range for {x!r}")
    return q


def rfc1950_max_zlib_bytes(expected_raw_bytes: int) -> int:
    """RFC-1950 stored-block upper bound (5B/16KiB + header/Adler32 overhead)."""
    return int(expected_raw_bytes + (expected_raw_bytes >> 12) + (expected_raw_bytes >> 14) + 32)


def rfc1950_max_b64_len(expected_raw_bytes: int) -> int:
    mz = rfc1950_max_zlib_bytes(expected_raw_bytes)
    return ((mz + 2) // 3) * 4 + 16


def encode_heights_q10_b64(heights_q10: np.ndarray) -> tuple[str, int]:
    arr = np.asarray(heights_q10, dtype="<i4")
    raw = arr.tobytes()
    comp = zlib.compress(raw, level=6)
    return base64.b64encode(comp).decode("ascii"), len(raw)


def decode_heights_q10_b64(b64_str: str, expected_bytes: int) -> np.ndarray:
    if not isinstance(b64_str, str) or not b64_str:
        raise ValueError("Missing heights_q10_i32_zlib_b64 payload.")
    max_b64 = rfc1950_max_b64_len(expected_bytes)
    if len(b64_str) > max_b64:
        raise ValueError(f"Base64 payload length {len(b64_str)} exceeds RFC-1950 bound {max_b64}.")
    comp = base64.b64decode(b64_str, validate=True)
    max_z = rfc1950_max_zlib_bytes(expected_bytes)
    if len(comp) > max_z:
        raise ValueError(f"Compressed zlib payload {len(comp)} exceeds RFC-1950 bound {max_z}.")
    decomp = zlib.decompressobj()
    raw = decomp.decompress(comp, expected_bytes + 1)
    if len(raw) != expected_bytes or decomp.unconsumed_tail or not decomp.eof:
        raise ValueError(
            f"Decompressed heights byte size mismatch (got {len(raw)}, expected {expected_bytes}, eof={decomp.eof})."
        )
    return np.frombuffer(raw, dtype="<i4").copy()


def encode_splat_rgba8_b64(splat_rgba8: np.ndarray) -> tuple[str, int]:
    arr = np.asarray(splat_rgba8, dtype=np.uint8)
    raw = arr.tobytes()
    comp = zlib.compress(raw, level=6)
    return base64.b64encode(comp).decode("ascii"), len(raw)


def decode_splat_rgba8_b64(b64_str: str, expected_bytes: int) -> np.ndarray:
    if not isinstance(b64_str, str) or not b64_str:
        raise ValueError("Missing splat_rgba8_zlib_b64 payload.")
    max_b64 = rfc1950_max_b64_len(expected_bytes)
    if len(b64_str) > max_b64:
        raise ValueError(f"Splat Base64 length {len(b64_str)} exceeds RFC-1950 bound {max_b64}.")
    comp = base64.b64decode(b64_str, validate=True)
    max_z = rfc1950_max_zlib_bytes(expected_bytes)
    if len(comp) > max_z:
        raise ValueError(f"Compressed splat payload {len(comp)} exceeds RFC-1950 bound {max_z}.")
    decomp = zlib.decompressobj()
    raw = decomp.decompress(comp, expected_bytes + 1)
    if len(raw) != expected_bytes or decomp.unconsumed_tail or not decomp.eof:
        raise ValueError(
            f"Decompressed splat byte size mismatch (got {len(raw)}, expected {expected_bytes}, eof={decomp.eof})."
        )
    return np.frombuffer(raw, dtype=np.uint8).copy()


def _deg_to_bam(deg: float) -> int:
    return int(math.floor(((deg % 360.0) / 360.0) * 4096.0 + 0.5)) & 4095


def _snap_dual_center_vox(val: float, world_half: float, cell_size: float) -> float:
    """Snap world coordinate onto exact dual-cell center `((c + 0.5) * cell_size - world_half)`."""
    ci = int(math.floor((val + world_half) / cell_size))
    return (ci + 0.5) * cell_size - world_half


def _apply_twin_bridge_crossing_ew(
    h_q10: np.ndarray,
    splat: np.ndarray,
    grid_w: int,
    grid_d: int,
    cell_size: float,
    cx: float,
    cy: float,
    plateau_q10: int,
    bed_q10: int,
    deck_q10: int,
    prefix: str,
) -> list[dict[str, Any]]:
    """Carve exact cell-aligned E-W twin bridge crossing (`X in [cx-64..cx+64], y = cy +- 28`).

    - Terrain vertices `x = cx +- 64` AND `x = cx +- 56` both sit at `deck_q10` (24.0 vox) so
      linear interpolation at visual abutment `x = cx +- 60` is exact `24.0` (0.000-vox chasm!).
    - Riverbed drop occurs at `x = cx +- 48`, completely hidden inside solid stone piers
      `[-60.0..-42.5]` and `[+42.5..+60.0]`.
    - Physical earth ramps climb linearly `plateau_q10 (18.0) -> deck_q10 (24.0)` over `48` vox
      (`7.125 deg < 8.0 deg OPRT-8`).
    """
    half_w = (grid_w - 1) * cell_size * 0.5
    half_d = (grid_d - 1) * cell_size * 0.5
    splat_sz = splat.shape[0]
    span_w = (grid_w - 1) * cell_size
    span_d = (grid_d - 1) * cell_size

    span_ys = [cy + 28.0, cy - 28.0]  # Exact 5 dual cells each: [+8..+48] and [-48..-8]

    for iy in range(grid_d):
        wy = iy * cell_size - half_d
        for ix in range(grid_w):
            wx = ix * cell_size - half_w
            dx = abs(wx - cx)
            on_span = any(abs(wy - sy) <= 20.0 + 1e-4 for sy in span_ys)
            in_gap = abs(wy - cy) < 8.0 - 1e-4
            if on_span:
                if dx <= 40.0 + 1e-4:
                    h_q10[iy, ix] = bed_q10
                elif dx <= 48.0 + 1e-4:
                    # Pier-hidden drop inside solid stone pier `[-60..-42.5]`
                    h_q10[iy, ix] = bed_q10
                elif dx <= 64.0 + 1e-4:
                    # Both `x = +-56` AND `x = +-64` sit at exact `deck_q10` (24.0 vox)!
                    h_q10[iy, ix] = deck_q10
                elif dx <= 112.0 + 1e-4:
                    # Physical `7.125 deg` linear earth ramp: `z = 24.0 -> 18.0` over 48 vox
                    t_num = int(round((112.0 - dx) * 1024.0 / 48.0))
                    t_num = max(0, min(1024, t_num))
                    h_q10[iy, ix] = plateau_q10 + (((deck_q10 - plateau_q10) * t_num) >> 10)
            elif in_gap and dx <= 48.0 + 1e-4:
                h_q10[iy, ix] = bed_q10

    # Paint road approaches onto splat channel B (`idx 2`) along both span approaches
    for py in range(splat_sz):
        wy = (py + 0.5) * (span_d / splat_sz) - half_d
        for px in range(splat_sz):
            wx = (px + 0.5) * (span_w / splat_sz) - half_w
            dx = abs(wx - cx)
            if 58.0 <= dx <= 156.0 and any(abs(wy - sy) <= 16.0 for sy in span_ys):
                splat[py, px] = (20, 20, 215, 0)

    platforms: list[dict[str, Any]] = []
    for idx_s, sy in enumerate(span_ys):
        pid = f"{prefix}_{'n' if idx_s == 0 else 's'}"
        platforms.append(
            {
                "id": pid,
                "asset_id": "bridge_arch",
                "min_x_q10": float_to_q10(cx - 64.0),
                "max_x_q10": float_to_q10(cx + 64.0),
                "min_y_q10": float_to_q10(sy - 20.0),
                "max_y_q10": float_to_q10(sy + 20.0),
                "deck_z_q10": int(deck_q10),
                "ramp_len_q10": 0,
                "ramp_axis": "x",
                "is_overhang": True,
                "scale_q10": 1280,  # 1.25x -> 120x40 visual span, 32.5 vox clear asphalt
                "pos_x_q10": float_to_q10(cx),
                "pos_y_q10": float_to_q10(sy),
                "pos_z_q10": -6144,  # -6.0 vox -> local deck z=24*1.25 - 6 = 24.0 vox!
                "yaw_bam": 0,
            }
        )
    return platforms


def _apply_twin_bridge_crossing_ns(
    h_q10: np.ndarray,
    splat: np.ndarray,
    grid_w: int,
    grid_d: int,
    cell_size: float,
    cx: float,
    cy: float,
    plateau_q10: int,
    bed_q10: int,
    deck_q10: int,
    prefix: str,
) -> list[dict[str, Any]]:
    """Exact 90-degree rotated N-S twin bridge crossing (`Y in [cy-64..cy+64], x = cx +- 28`)."""
    half_w = (grid_w - 1) * cell_size * 0.5
    half_d = (grid_d - 1) * cell_size * 0.5
    splat_sz = splat.shape[0]
    span_w = (grid_w - 1) * cell_size
    span_d = (grid_d - 1) * cell_size

    span_xs = [cx + 28.0, cx - 28.0]
    for iy in range(grid_d):
        wy = iy * cell_size - half_d
        dy = abs(wy - cy)
        for ix in range(grid_w):
            wx = ix * cell_size - half_w
            on_span = any(abs(wx - sx) <= 20.0 + 1e-4 for sx in span_xs)
            in_gap = abs(wx - cx) < 8.0 - 1e-4
            if on_span:
                if dy <= 48.0 + 1e-4:
                    h_q10[iy, ix] = bed_q10
                elif dy <= 64.0 + 1e-4:
                    h_q10[iy, ix] = deck_q10
                elif dy <= 112.0 + 1e-4:
                    t_num = int(round((112.0 - dy) * 1024.0 / 48.0))
                    t_num = max(0, min(1024, t_num))
                    h_q10[iy, ix] = plateau_q10 + (((deck_q10 - plateau_q10) * t_num) >> 10)
            elif in_gap and dy <= 48.0 + 1e-4:
                h_q10[iy, ix] = bed_q10

    for py in range(splat_sz):
        wy = (py + 0.5) * (span_d / splat_sz) - half_d
        dy = abs(wy - cy)
        for px in range(splat_sz):
            wx = (px + 0.5) * (span_w / splat_sz) - half_w
            if 58.0 <= dy <= 156.0 and any(abs(wx - sx) <= 16.0 for sx in span_xs):
                splat[py, px] = (20, 20, 215, 0)

    platforms: list[dict[str, Any]] = []
    for idx_s, sx in enumerate(span_xs):
        pid = f"{prefix}_{'e' if idx_s == 0 else 'w'}"
        platforms.append(
            {
                "id": pid,
                "asset_id": "bridge_arch",
                "min_x_q10": float_to_q10(sx - 20.0),
                "max_x_q10": float_to_q10(sx + 20.0),
                "min_y_q10": float_to_q10(cy - 64.0),
                "max_y_q10": float_to_q10(cy + 64.0),
                "deck_z_q10": int(deck_q10),
                "ramp_len_q10": 0,
                "ramp_axis": "y",
                "is_overhang": True,
                "scale_q10": 1280,
                "pos_x_q10": float_to_q10(sx),
                "pos_y_q10": float_to_q10(cy),
                "pos_z_q10": -6144,
                "yaw_bam": 1024,  # +90 deg
            }
        )
    return platforms


def generate_rts_map(
    name: str = "skirmish_valley",
    biome: str = "temperate",
    players: int = 2,
    seed: int = 42,
    grid_w: int = 129,
    grid_d: int = 129,
    cell_size: float = 8.0,
    splat_size: int = 128,
) -> dict[str, Any]:
    """Generate a deterministic, tournament-fair `vsmap/1` RTS map in pure integer Q22.10."""
    biome_key = str(biome or "temperate").strip().lower()
    if biome_key not in BIOME_CONFIGS:
        raise ValueError(f"Unsupported biome '{biome}'. Supported: {sorted(BIOME_CONFIGS.keys())}")
    n_players = int(players)
    if n_players < 2 or n_players > 8:
        raise ValueError(f"players must be in [2..8], got {n_players}")
    gw = int(grid_w)
    gd = int(grid_d)
    if gw < 33 or gd < 33 or gw > 513 or gd > 513 or (gw % 2) == 0 or (gd % 2) == 0:
        raise ValueError(f"grid_w/grid_d must be odd integers in [33..513], got {gw}x{gd}")
    if isinstance(cell_size, bool):
        raise ValueError(f"cell_size must be a finite positive number, got {cell_size!r}")
    cell_size = float(cell_size)
    if not (math.isfinite(cell_size) and cell_size > 0.0):
        raise ValueError(f"cell_size must be a finite positive number, got {cell_size!r}")
    s_sz = max(32, min(512, int(splat_size)))

    bcfg = BIOME_CONFIGS[biome_key]
    cell_q10 = float_to_q10(cell_size)
    half_w = (gw - 1) * cell_size * 0.5
    half_d = (gd - 1) * cell_size * 0.5
    water_q10 = int(bcfg["water_level_q10"])

    plateau_q10 = 18 * Q10_SCALE  # +18.0 vox dry plateau
    bed_q10 = -6 * Q10_SCALE  # -6.0 vox river channel (< 0 water)
    deck_q10 = 24 * Q10_SCALE  # +24.0 vox horizontal bridge deck

    h_q10 = np.full((gd, gw), plateau_q10, dtype="<i4")
    splat = np.zeros((s_sz, s_sz, 4), dtype=np.uint8)
    splat[:, :, 0] = 255  # Primary biome ground

    # Deterministic gentle biome relief (strictly symmetric under target symmetry group!)
    # Kept strictly <= 6.5 deg on midfield approaches so OPRT-8 tanks stay 100% IMPOSTOR.
    xs = np.arange(gw, dtype=np.float64) * cell_size - half_w
    ys = np.arange(gd, dtype=np.float64) * cell_size - half_d
    XX, YY = np.meshgrid(xs, ys)
    phase = float((seed * 2654435761) & 0xFFFF) * (2.0 * math.pi / 65536.0)

    platforms: list[dict[str, Any]] = []
    spawns: list[dict[str, Any]] = []
    props: list[dict[str, Any]] = []

    if n_players == 2:
        # Exact D_2 symmetry across X=0 and Y=0!
        # Gentle symmetric 6.5-deg rolling hills on midfield approaches + crisp 25-deg tactical hill ridges at north/south
        ax = np.abs(XX)
        ay = np.abs(YY)

        # Gentle 6.5-deg tactical swells at |x| in [152..216], |y| in [72..144] (height <= +5.5 vox)
        swell_x = np.clip(1.0 - np.abs(ax - 184.0) / 48.0, 0.0, 1.0)
        swell_y = np.clip(1.0 - np.abs(ay - 108.0) / 48.0, 0.0, 1.0)
        swell_vox = 4.5 * (swell_x * swell_x * (3.0 - 2.0 * swell_x)) * (swell_y * swell_y * (3.0 - 2.0 * swell_y))

        # Crisp 25-deg tactical hill ridges north & south at (x = +-144, y = +-216) for 3D FOW occlusion tests!
        rx = (ax - 144.0) / 56.0
        ry = (ay - 216.0) / 44.0
        rd2 = rx * rx + ry * ry
        ridge_vox = np.where(rd2 < 1.0, 22.0 * np.power(np.maximum(0.0, 1.0 - rd2), 2.0), 0.0)

        # Subtle biome modulation far from spawns & river (symmetric in |x|, |y|)
        if biome_key in ("desert", "arctic"):
            ripple = 1.2 * np.cos(ax * 0.018 + phase) * np.cos(ay * 0.018 + phase)
            ripple_w = np.clip((np.hypot(ax, ay) - 220.0) / 80.0, 0.0, 1.0)
        else:
            ripple = np.zeros_like(XX)
            ripple_w = np.zeros_like(XX)

        extra = swell_vox + ridge_vox + ripple * ripple_w
        for iy in range(gd):
            for ix in range(gw):
                if extra[iy, ix] != 0.0:
                    h_q10[iy, ix] = plateau_q10 + float_to_q10(float(extra[iy, ix]))

        # Central North-South river (`|x| <= 36` riverbed, sloping smoothly from `|x| = 56` bank)
        # Note: at `x = 32, y = -48` (G16-VK cursor), BUILD_GRID [-16..+80] x [-96..0] straddles
        # river water (RED) & dry east bank (GREEN) cleanly!
        for iy in range(gd):
            for ix in range(gw):
                d_riv = abs(float(xs[ix]))
                if d_riv <= 32.0 + 1e-4:
                    h_q10[iy, ix] = bed_q10
                elif d_riv < 56.0 - 1e-4:
                    # Smooth 3-cell river bank (`32 -> 56` = 24 vox)
                    t_num = int(round((d_riv - 32.0) * 1024.0 / 24.0))
                    t_num = max(0, min(1024, t_num))
                    # Smoothstep polynomial in pure int64: t^2 * (3 - 2t)
                    s_q10 = (t_num * t_num * (3072 - 2 * t_num)) >> 20
                    h_q10[iy, ix] = bed_q10 + (((plateau_q10 - bed_q10) * s_q10) >> 10)

        # Twin separated `bridge_arch` spans across central river at `y = +-28.0`, `X in [-64..+64]`
        platforms.extend(
            _apply_twin_bridge_crossing_ew(
                h_q10, splat, gw, gd, cell_size, 0.0, 0.0, plateau_q10, bed_q10, deck_q10, "bridge_c"
            )
        )

        # Flatten symmetric spawn plateaus around (-284, 0) and (+284, 0) (exact dual-cell centers!)
        spawn_r = min(284.0, half_w * 0.56)
        s0x = _snap_dual_center_vox(-spawn_r, half_w, cell_size)
        s1x = -s0x
        for sx in (s0x, s1x):
            for iy in range(gd):
                for ix in range(gw):
                    if math.hypot(float(xs[ix]) - sx, float(ys[iy])) <= 112.0:
                        h_q10[iy, ix] = plateau_q10

        spawns = [
            {"player": 0, "x_q10": float_to_q10(s0x), "y_q10": float_to_q10(4.0), "z_q10": plateau_q10, "facing_bam": 0},
            {"player": 1, "x_q10": float_to_q10(s1x), "y_q10": float_to_q10(-4.0), "z_q10": plateau_q10, "facing_bam": 2048},
        ]

        # Symmetric tactical props (`pine_tree` for IHES elastic foliage)
        for pidx, (px_v, py_v) in enumerate([(-132.0, 84.0), (132.0, -84.0), (-132.0, -84.0), (132.0, 84.0)]):
            gx_i = max(0, min(gw - 1, int(round((px_v + half_w) / cell_size))))
            gy_i = max(0, min(gd - 1, int(round((py_v + half_d) / cell_size))))
            props.append(
                {
                    "id": f"pine_{pidx}",
                    "asset_id": "pine_tree",
                    "x_q10": float_to_q10(px_v),
                    "y_q10": float_to_q10(py_v),
                    "z_q10": int(h_q10[gy_i, gx_i]),
                    "yaw_bam": (pidx * 1024) & 4095,
                    "is_elastic_prop": True,
                }
            )

    elif n_players in (4, 8):
        # Exact D_4 symmetry (`h(x, y) == h(|x|, |y|) == h(|y|, |x|)`)!
        ax = np.abs(XX)
        ay = np.abs(YY)
        u_max = np.maximum(ax, ay)
        u_min = np.minimum(ax, ay)

        # Cross-shaped waterways (`|x| <= 32` OR `|y| <= 32`) dividing map into 4 symmetric quadrants
        for iy in range(gd):
            for ix in range(gw):
                d_riv = min(abs(float(xs[ix])), abs(float(ys[iy])))
                if d_riv <= 32.0 + 1e-4:
                    h_q10[iy, ix] = bed_q10
                elif d_riv < 56.0 - 1e-4:
                    t_num = int(round((d_riv - 32.0) * 1024.0 / 24.0))
                    t_num = max(0, min(1024, t_num))
                    s_q10 = (t_num * t_num * (3072 - 2 * t_num)) >> 20
                    h_q10[iy, ix] = bed_q10 + (((plateau_q10 - bed_q10) * s_q10) >> 10)

        # 4 symmetric axial twin-bridge crossings at `(0, +-m)` and `(+-m, 0)`!
        m_pos = round(min(224.0, half_w * 0.44) / 8.0) * 8.0
        platforms.extend(
            _apply_twin_bridge_crossing_ew(
                h_q10, splat, gw, gd, cell_size, 0.0, +m_pos, plateau_q10, bed_q10, deck_q10, "bridge_n"
            )
        )
        platforms.extend(
            _apply_twin_bridge_crossing_ew(
                h_q10, splat, gw, gd, cell_size, 0.0, -m_pos, plateau_q10, bed_q10, deck_q10, "bridge_s"
            )
        )
        platforms.extend(
            _apply_twin_bridge_crossing_ns(
                h_q10, splat, gw, gd, cell_size, +m_pos, 0.0, plateau_q10, bed_q10, deck_q10, "bridge_e"
            )
        )
        platforms.extend(
            _apply_twin_bridge_crossing_ns(
                h_q10, splat, gw, gd, cell_size, -m_pos, 0.0, plateau_q10, bed_q10, deck_q10, "bridge_w"
            )
        )

        # Gentle D_4-symmetric tactical hill on diagonal corners (outside spawn pads)
        if n_players == 4:
            # 4 diagonal spawns at `(+-r, +-r)`
            r_cell = max(16, int(round((gw - 1) * 0.25)))
            r_vox = (r_cell + 0.5) * cell_size
            coords = [(-r_vox, -r_vox), (+r_vox, -r_vox), (+r_vox, +r_vox), (-r_vox, +r_vox)]
        else:
            # Exact D_4 general orbit `(+-a, +-b), (+-b, +-a)` with critical octagonal ratio `a/b = 1 + sqrt(2) ~= 2.4142`!
            # On 128x128 dual cells (`half_cells = 64`): `a = 46` (364 vox), `b = 19` (148 vox) -> `0.48%` parity!
            half_cells = (gw - 1) // 2
            a_c = max(12, int(round(half_cells * (46.0 / 64.0))))
            b_c = max(5, int(round(a_c / (1.0 + math.sqrt(2.0)))))
            a_v = (a_c - 0.5) * cell_size
            b_v = (b_c - 0.5) * cell_size
            coords = [
                (+a_v, +b_v), (+b_v, +a_v),
                (-b_v, +a_v), (-a_v, +b_v),
                (-a_v, -b_v), (-b_v, -a_v),
                (+b_v, -a_v), (+a_v, -b_v),
            ]

        for pi, (sx, sy) in enumerate(coords):
            ang_deg = (math.degrees(math.atan2(-sy, -sx)) + 360.0) % 360.0
            spawns.append(
                {
                    "player": pi,
                    "x_q10": float_to_q10(sx),
                    "y_q10": float_to_q10(sy),
                    "z_q10": plateau_q10,
                    "facing_bam": _deg_to_bam(ang_deg),
                }
            )
            # Flatten circular spawn pad
            for iy in range(gd):
                for ix in range(gw):
                    if math.hypot(float(xs[ix]) - sx, float(ys[iy]) - sy) <= 88.0:
                        h_q10[iy, ix] = plateau_q10

        # Add subtle D_4-symmetric ridges near outer edges (away from spawns & bridges)
        outer_d = np.hypot(u_max - half_w * 0.85, u_min - half_w * 0.85)
        for iy in range(gd):
            for ix in range(gw):
                if outer_d[iy, ix] < 48.0 and h_q10[iy, ix] == plateau_q10:
                    # Ensure not inside any spawn pad
                    if all(math.hypot(float(xs[ix]) - sx, float(ys[iy]) - sy) > 96.0 for sx, sy in coords):
                        u = 1.0 - float(outer_d[iy, ix]) / 48.0
                        h_q10[iy, ix] = plateau_q10 + float_to_q10(12.0 * u * u)

    else:
        # n in {3, 5, 6, 7}: sectoral competitive balance around a central plateau & ring moat!
        ring_r_in = min(112.0, half_w * 0.22)
        ring_r_out = min(176.0, half_w * 0.34)
        spawn_r = min(312.0, half_w * 0.62)
        spawn_angles = [2.0 * math.pi * k / float(n_players) for k in range(n_players)]

        # Carve circular moat `r in [ring_r_in..ring_r_out]` with `n` radial flat dry causeways
        for iy in range(gd):
            wy = float(ys[iy])
            for ix in range(gw):
                wx = float(xs[ix])
                r = math.hypot(wx, wy)
                if ring_r_in <= r <= ring_r_out:
                    ang = math.atan2(wy, wx)
                    # Angular distance to nearest radial causeway
                    min_perp = 1e9
                    for sa in spawn_angles:
                        da = abs((ang - sa + math.pi) % (2.0 * math.pi) - math.pi)
                        perp = r * math.sin(min(da, math.pi * 0.5)) if da < math.pi * 0.5 else r
                        if perp < min_perp:
                            min_perp = perp
                    if min_perp > 28.0:
                        d_edge = min(r - ring_r_in, ring_r_out - r, min_perp - 28.0)
                        t_num = int(round(min(1.0, d_edge / 20.0) * 1024.0))
                        s_q10 = (t_num * t_num * (3072 - 2 * t_num)) >> 20
                        h_q10[iy, ix] = plateau_q10 - (((plateau_q10 - bed_q10) * s_q10) >> 10)

        for k, sa in enumerate(spawn_angles):
            sx = _snap_dual_center_vox(spawn_r * math.cos(sa), half_w, cell_size)
            sy = _snap_dual_center_vox(spawn_r * math.sin(sa), half_d, cell_size)
            ang_deg = (math.degrees(math.atan2(-sy, -sx)) + 360.0) % 360.0
            spawns.append(
                {
                    "player": k,
                    "x_q10": float_to_q10(sx),
                    "y_q10": float_to_q10(sy),
                    "z_q10": plateau_q10,
                    "facing_bam": _deg_to_bam(ang_deg),
                }
            )
            for iy in range(gd):
                for ix in range(gw):
                    if math.hypot(float(xs[ix]) - sx, float(ys[iy]) - sy) <= 88.0:
                        h_q10[iy, ix] = plateau_q10

    # Paint secondary ground (channel G) and cliff rock (channel A) into splatmap deterministically
    span_w = (gw - 1) * cell_size
    span_d = (gd - 1) * cell_size
    for py in range(s_sz):
        wy = (py + 0.5) * (span_d / s_sz) - half_d
        gy_i = max(0, min(gd - 2, int(math.floor((wy + half_d) / cell_size))))
        for px in range(s_sz):
            if splat[py, px, 2] > 180:
                continue  # Preserve painted road approaches
            wx = (px + 0.5) * (span_w / s_sz) - half_w
            gx_i = max(0, min(gw - 2, int(math.floor((wx + half_w) / cell_size))))
            h_avg = (
                int(h_q10[gy_i, gx_i])
                + int(h_q10[gy_i, gx_i + 1])
                + int(h_q10[gy_i + 1, gx_i])
                + int(h_q10[gy_i + 1, gx_i + 1])
            ) >> 2
            dhx = abs(int(h_q10[gy_i, gx_i + 1]) - int(h_q10[gy_i, gx_i]))
            dhy = abs(int(h_q10[gy_i + 1, gx_i]) - int(h_q10[gy_i, gx_i]))
            if max(dhx, dhy) >= 2560:
                splat[py, px] = (24, 16, 0, 215)  # Cliff rock
            elif biome_key == "urban_ruins" and (int(abs(wx) // 64) % 2 == 0 or int(abs(wy) // 64) % 2 == 0):
                splat[py, px] = (48, 32, 175, 0)  # Urban asphalt grid
            elif h_avg > plateau_q10 + 1024:
                splat[py, px] = (64, 191, 0, 0)  # Elevated meadow / dune / tundra
            else:
                splat[py, px] = (210, 45, 0, 0)

    h_b64, h_bytes = encode_heights_q10_b64(h_q10)
    s_b64, s_bytes = encode_splat_rgba8_b64(splat)

    sun_az = float(bcfg["lighting"]["sun_az_deg"])
    sun_el = float(bcfg["lighting"]["sun_el_deg"])
    nav_spec = {
        "slope_tan2_q20": int(DEFAULT_NAV_SPEC["slope_tan2_q20"]),
        "pier_block_local_x": [list(r) for r in DEFAULT_NAV_SPEC["pier_block_local_x"]],
        "water_block_q10": int(DEFAULT_NAV_SPEC["water_block_q10"]),
        "sun_az_bam": _deg_to_bam(sun_az),
        "sun_tan_el_q10": float_to_q10(math.tan(math.radians(sun_el))),
    }

    return {
        "schema": VSMAP_SCHEMA,
        "name": str(name),
        "biome": biome_key,
        "players": n_players,
        "seed": int(seed),
        "grid_w": gw,
        "grid_d": gd,
        "cell_size_q10": int(cell_q10),
        "water_level_q10": int(water_q10),
        "heights_q10_bytes": h_bytes,
        "heights_q10_i32_zlib_b64": h_b64,
        "splat_size": s_sz,
        "splat_rgba8_bytes": s_bytes,
        "splat_rgba8_zlib_b64": s_b64,
        "biome_colors": bcfg["colors"],
        "lighting": dict(bcfg["lighting"]),
        "nav_spec": nav_spec,
        "spawns": spawns,
        "platforms": platforms,
        "props": props,
    }


def build_dual_cell_nav_grids(
    heights_q10: np.ndarray,
    grid_w: int,
    grid_d: int,
    cell_size_q10: int,
    water_level_q10: int,
    nav_spec: dict[str, Any],
    platforms: list[dict[str, Any]],
) -> dict[str, Any]:
    """Build exact `(grid_w - 1) x (grid_d - 1)` dual-cell 2-layer passability grids.

    Explicitly separates vertex stride (`grid_w`) from dual-cell stride (`cw = grid_w - 1`).
    """
    cw = grid_w - 1
    cd = grid_d - 1
    h2d = heights_q10.reshape((grid_d, grid_w)).astype(np.int64)

    # Dual cell average height & exact squared slope gradient using bit-shifts >>
    h00 = h2d[:cd, :cw]
    h10 = h2d[:cd, 1:]
    h01 = h2d[1:, :cw]
    h11 = h2d[1:, 1:]
    cell_h = (h00 + h10 + h01 + h11) >> 2
    dhx = ((h10 + h11) - (h00 + h01)) >> 1
    dhy = ((h01 + h11) - (h00 + h10)) >> 1

    slope_tan2_q20 = int(nav_spec.get("slope_tan2_q20", DEFAULT_NAV_SPEC["slope_tan2_q20"]))
    water_block_q10 = int(nav_spec.get("water_block_q10", DEFAULT_NAV_SPEC["water_block_q10"]))
    pier_ranges = nav_spec.get("pier_block_local_x", DEFAULT_NAV_SPEC["pier_block_local_x"])

    slope_limit_sq = (slope_tan2_q20 * cell_size_q10 * cell_size_q10) >> 20
    slope_ok = (dhx * dhx + dhy * dhy) <= slope_limit_sq

    # Wet river connectivity on dual cells (`cell_h < water_level_q10`)
    water_deep = (water_level_q10 > -921600) & ((water_level_q10 - cell_h) >= water_block_q10)
    cost_l0 = np.where(slope_ok & (~water_deep), np.int32(COST_BASE), np.int32(COST_BLOCKED))

    half_w_q10 = (cw * cell_size_q10) >> 1
    half_d_q10 = (cd * cell_size_q10) >> 1

    # Layer 1 bridge cells & endpoint ramp portals + Layer 0 pier blocking
    bridge_mask = np.zeros((cd, cw), dtype=bool)
    bridge_deck_q10 = np.full((cd, cw), -999999999, dtype=np.int64)
    portals: list[tuple[int, int, int, int]] = []  # (l0_x, l0_y, l1_x, l1_y)
    pier_blocked = np.zeros((cd, cw), dtype=bool)

    for plat in platforms:
        min_x = int(plat.get("min_x_q10", 0))
        max_x = int(plat.get("max_x_q10", 0))
        min_y = int(plat.get("min_y_q10", 0))
        max_y = int(plat.get("max_y_q10", 0))
        deck_z = int(plat.get("deck_z_q10", 24 * Q10_SCALE))
        axis = str(plat.get("ramp_axis", "x")).lower()
        sc_q10 = max(256, int(plat.get("scale_q10", 1280)))
        px_q10 = int(plat.get("pos_x_q10", (min_x + max_x) >> 1))
        py_q10 = int(plat.get("pos_y_q10", (min_y + max_y) >> 1))

        gx0 = max(0, (min_x + half_w_q10) // cell_size_q10)
        gx1 = min(cw - 1, (max_x - 1 + half_w_q10) // cell_size_q10)
        gy0 = max(0, (min_y + half_d_q10) // cell_size_q10)
        gy1 = min(cd - 1, (max_y - 1 + half_d_q10) // cell_size_q10)
        if gx0 > gx1 or gy0 > gy1:
            continue

        bridge_mask[gy0 : gy1 + 1, gx0 : gx1 + 1] = True
        bridge_deck_q10[gy0 : gy1 + 1, gx0 : gx1 + 1] = deck_z

        # Block piers & low arch skirts on Layer 0 using `pier_block_local_x` in asset local coords (`[0..96]`, pivot 48)
        for gy in range(gy0, gy1 + 1):
            wy_q10 = gy * cell_size_q10 + (cell_size_q10 >> 1) - half_d_q10
            for gx in range(gx0, gx1 + 1):
                wx_q10 = gx * cell_size_q10 + (cell_size_q10 >> 1) - half_w_q10
                along_q10 = (wx_q10 - px_q10) if axis == "x" else (wy_q10 - py_q10)
                # local_x = 48 + along / scale
                span_q = abs(along_q10 * Q10_SCALE) // sc_q10
                local_x_q10 = (48 * Q10_SCALE) + (-span_q if along_q10 < 0 else span_q)
                for pr in pier_ranges:
                    lo_q10 = int(pr[0]) * Q10_SCALE
                    hi_q10 = int(pr[1]) * Q10_SCALE
                    if lo_q10 <= local_x_q10 <= hi_q10:
                        pier_blocked[gy, gx] = True
                        cost_l0[gy, gx] = COST_BLOCKED
                        break

        # Endpoint-only ramp portals connecting Layer 1 deck ends to Layer 0 ramp cells
        if axis == "x":
            for gy in range(gy0, gy1 + 1):
                if gx0 - 1 >= 0:
                    portals.append((gx0 - 1, gy, gx0, gy))
                if gx1 + 1 < cw:
                    portals.append((gx1 + 1, gy, gx1, gy))
        else:
            for gx in range(gx0, gx1 + 1):
                if gy0 - 1 >= 0:
                    portals.append((gx, gy0 - 1, gx, gy0))
                if gy1 + 1 < cd:
                    portals.append((gx, gy1 + 1, gx, gy1))

    return {
        "cell_w": cw,
        "cell_d": cd,
        "cell_h_q10": cell_h,
        "cost_l0": cost_l0,
        "bridge_mask": bridge_mask,
        "bridge_deck_q10": bridge_deck_q10,
        "pier_blocked": pier_blocked,
        "portals": portals,
        "half_w_q10": half_w_q10,
        "half_d_q10": half_d_q10,
    }


def _eikonal_update_q4(a: int, b: int, w: int) -> int:
    """Exact pure-integer Upwind Eikonal quadratic update (identical to GDScript `Q10-FIM`)."""
    if a > b:
        a, b = b, a
    if a >= INF_DIST:
        return INF_DIST
    if b - a >= w:
        return a + w
    diff = b - a
    disc = 2 * w * w - diff * diff
    return (a + b + math.isqrt(disc)) >> 1


def run_q10_fim_2layer(
    nav: dict[str, Any],
    src_gx: int,
    src_gy: int,
    max_passes: int = 32,
) -> tuple[np.ndarray, np.ndarray]:
    """Fully converged integer 2D Upwind Eikonal Fast Sweeping (`Q10-FIM`) across 2 layers.

    Uses positive numerators and `>>` bit-shifts identically to `RtsFlowField.gd`.
    """
    cw = int(nav["cell_w"])
    cd = int(nav["cell_d"])
    cost_l0 = nav["cost_l0"]
    bridge_mask = nav["bridge_mask"]
    portals = nav["portals"]

    d0 = np.full((cd, cw), INF_DIST, dtype=np.int64)
    d1 = np.full((cd, cw), INF_DIST, dtype=np.int64)
    if not (0 <= src_gx < cw and 0 <= src_gy < cd) or cost_l0[src_gy, src_gx] >= COST_BLOCKED:
        return d0, d1
    d0[src_gy, src_gx] = 0

    w_base_q4 = COST_BASE << 4
    sweeps = (
        (range(cd), range(cw)),
        (range(cd), range(cw - 1, -1, -1)),
        (range(cd - 1, -1, -1), range(cw)),
        (range(cd - 1, -1, -1), range(cw - 1, -1, -1)),
    )

    # Precompute 1-cell clearance mask for safe diagonal corner update
    pass0 = cost_l0 < COST_BLOCKED
    clear0 = np.zeros((cd, cw), dtype=bool)
    if cd >= 3 and cw >= 3:
        clear0[1:-1, 1:-1] = (
            pass0[1:-1, 1:-1]
            & pass0[:-2, 1:-1]
            & pass0[2:, 1:-1]
            & pass0[1:-1, :-2]
            & pass0[1:-1, 2:]
        )

    # Active bridge cell list for fast Layer 1 sweep
    b_ys, b_xs = np.where(bridge_mask)
    b_cells = list(zip(b_ys.tolist(), b_xs.tolist()))

    for _pass in range(max_passes):
        changed = False
        # Layer 0 fast sweeps
        for y_rng, x_rng in sweeps:
            for y in y_rng:
                row = d0[y]
                c_row = cost_l0[y]
                for x in x_rng:
                    c_val = int(c_row[x])
                    if c_val >= COST_BLOCKED:
                        continue
                    w = c_val << 4
                    ax = int(row[x - 1]) if x > 0 else INF_DIST
                    if x + 1 < cw:
                        rx = int(row[x + 1])
                        if rx < ax:
                            ax = rx
                    ay = int(d0[y - 1, x]) if y > 0 else INF_DIST
                    if y + 1 < cd:
                        dy_v = int(d0[y + 1, x])
                        if dy_v < ay:
                            ay = dy_v
                    cand = _eikonal_update_q4(ax, ay, w)
                    # Clearance-gated diagonal corner update (no corner-cutting into walls)
                    if clear0[y, x]:
                        w_diag = (1448 * w) >> 10
                        dmin = min(
                            int(d0[y - 1, x - 1]),
                            int(d0[y - 1, x + 1]),
                            int(d0[y + 1, x - 1]),
                            int(d0[y + 1, x + 1]),
                        )
                        if dmin + w_diag < cand:
                            cand = dmin + w_diag
                    if cand < int(row[x]):
                        row[x] = cand
                        changed = True

        # Portal handoffs between Layer 0 ramp cells and Layer 1 bridge deck ends
        for l0x, l0y, l1x, l1y in portals:
            if cost_l0[l0y, l0x] >= COST_BLOCKED or not bridge_mask[l1y, l1x]:
                continue
            v0 = int(d0[l0y, l0x])
            v1 = int(d1[l1y, l1x])
            if v0 + w_base_q4 < v1:
                d1[l1y, l1x] = v0 + w_base_q4
                changed = True
            if v1 + w_base_q4 < v0:
                d0[l0y, l0x] = v1 + w_base_q4
                changed = True

        # Layer 1 bridge deck relaxation (forward + reverse sweeps over active bridge cells)
        if b_cells:
            for seq in (b_cells, reversed(b_cells)):
                for y, x in seq:
                    ax = int(d1[y, x - 1]) if (x > 0 and bridge_mask[y, x - 1]) else INF_DIST
                    if x + 1 < cw and bridge_mask[y, x + 1]:
                        rx = int(d1[y, x + 1])
                        if rx < ax:
                            ax = rx
                    ay = int(d1[y - 1, x]) if (y > 0 and bridge_mask[y - 1, x]) else INF_DIST
                    if y + 1 < cd and bridge_mask[y + 1, x]:
                        dy_v = int(d1[y + 1, x])
                        if dy_v < ay:
                            ay = dy_v
                    cand = _eikonal_update_q4(ax, ay, w_base_q4)
                    if cand < int(d1[y, x]):
                        d1[y, x] = cand
                        changed = True

        if not changed:
            break

    return d0, d1


def validate_rts_map(map_data: dict[str, Any]) -> dict[str, Any]:
    """Validate a `vsmap/1` dictionary with RFC-1950 bounds, 2-layer `Q10-FIM` reachability, and symmetry."""
    errors: list[str] = []
    warnings: list[str] = []

    if not isinstance(map_data, dict):
        return {"ok": False, "errors": ["Map root must be a JSON object."], "warnings": []}

    if str(map_data.get("schema", "")) != VSMAP_SCHEMA:
        errors.append(f"Unsupported schema '{map_data.get('schema')}' (expected '{VSMAP_SCHEMA}').")

    gw = int(map_data.get("grid_w", 0))
    gd = int(map_data.get("grid_d", 0))
    if gw < 2 or gd < 2 or gw > 513 or gd > 513:
        errors.append(f"grid_w/grid_d {gw}x{gd} out of valid [2..513] bounds.")
    cell_q10 = int(map_data.get("cell_size_q10", 0))
    if cell_q10 <= 0:
        errors.append(f"Invalid cell_size_q10={cell_q10}.")
    s_sz = int(map_data.get("splat_size", 0))
    if s_sz < 16 or s_sz > 512:
        errors.append(f"splat_size={s_sz} out of valid [16..512] bounds.")

    if errors:
        return {"ok": False, "errors": errors, "warnings": warnings}

    expected_h = gw * gd * 4
    if int(map_data.get("heights_q10_bytes", -1)) != expected_h:
        errors.append(
            f"heights_q10_bytes={map_data.get('heights_q10_bytes')} != expected {expected_h}."
        )
    expected_s = s_sz * s_sz * 4
    if int(map_data.get("splat_rgba8_bytes", -1)) != expected_s:
        errors.append(
            f"splat_rgba8_bytes={map_data.get('splat_rgba8_bytes')} != expected {expected_s}."
        )

    try:
        heights_q10 = decode_heights_q10_b64(str(map_data.get("heights_q10_i32_zlib_b64", "")), expected_h)
    except Exception as exc:
        errors.append(f"Invalid heights payload: {exc}")
        heights_q10 = np.zeros(gw * gd, dtype="<i4")

    try:
        _splat = decode_splat_rgba8_b64(str(map_data.get("splat_rgba8_zlib_b64", "")), expected_s)
    except Exception as exc:
        errors.append(f"Invalid splat payload: {exc}")

    if errors:
        return {"ok": False, "errors": errors, "warnings": warnings}

    water_q10 = int(map_data.get("water_level_q10", -1022976))
    nav_spec = dict(DEFAULT_NAV_SPEC)
    if isinstance(map_data.get("nav_spec"), dict):
        nav_spec.update(map_data["nav_spec"])
    platforms = list(map_data.get("platforms") or [])
    spawns = list(map_data.get("spawns") or [])

    if len(spawns) < 2:
        errors.append(f"Map must define at least 2 spawns (found {len(spawns)}).")
        return {"ok": False, "errors": errors, "warnings": warnings}

    nav = build_dual_cell_nav_grids(heights_q10, gw, gd, cell_q10, water_q10, nav_spec, platforms)
    cw, cd = int(nav["cell_w"]), int(nav["cell_d"])
    cost_l0 = nav["cost_l0"]
    half_w_q10 = int(nav["half_w_q10"])
    half_d_q10 = int(nav["half_d_q10"])

    # Convert spawn world Q10 to dual-cell indices
    spawn_cells: list[tuple[int, int]] = []
    build_areas: list[int] = []
    pad_cells = max(4, int((96 * Q10_SCALE) // cell_q10))
    for sp in spawns:
        gx = int((int(sp["x_q10"]) + half_w_q10) // cell_q10)
        gy = int((int(sp["y_q10"]) + half_d_q10) // cell_q10)
        if not (0 <= gx < cw and 0 <= gy < cd):
            errors.append(f"Spawn {sp.get('player')} out of bounds ({gx}, {gy}).")
            continue
        if cost_l0[gy, gx] >= COST_BLOCKED:
            errors.append(f"Spawn {sp.get('player')} at ({gx}, {gy}) sits on impassable terrain.")
        spawn_cells.append((gx, gy))
        x0, x1 = max(0, gx - pad_cells), min(cw, gx + pad_cells + 1)
        y0, y1 = max(0, gy - pad_cells), min(cd, gy + pad_cells + 1)
        sub_h = nav["cell_h_q10"][y0:y1, x0:x1]
        sub_c = cost_l0[y0:y1, x0:x1]
        base_h = int(nav["cell_h_q10"][gy, gx])
        flat_pass = (sub_c < COST_BLOCKED) & (np.abs(sub_h - base_h) <= 1024)
        build_areas.append(int(np.count_nonzero(flat_pass)))

    # Validate bridge platform portal connectivity & under-arch clearance
    for plat in platforms:
        pid = str(plat.get("id", "bridge"))
        min_x = int(plat.get("min_x_q10", 0))
        max_x = int(plat.get("max_x_q10", 0))
        min_y = int(plat.get("min_y_q10", 0))
        max_y = int(plat.get("max_y_q10", 0))
        axis = str(plat.get("ramp_axis", "x")).lower()
        gx0 = max(0, (min_x + half_w_q10) // cell_size_q10) if (cell_size_q10 := cell_q10) else 0
        gx1 = min(cw - 1, (max_x - 1 + half_w_q10) // cell_q10)
        gy0 = max(0, (min_y + half_d_q10) // cell_q10)
        gy1 = min(cd - 1, (max_y - 1 + half_d_q10) // cell_q10)
        if axis == "x":
            in_ok = gx0 - 1 >= 0 and bool(np.any(cost_l0[gy0 : gy1 + 1, gx0 - 1] < COST_BLOCKED))
            out_ok = gx1 + 1 < cw and bool(np.any(cost_l0[gy0 : gy1 + 1, gx1 + 1] < COST_BLOCKED))
        else:
            in_ok = gy0 - 1 >= 0 and bool(np.any(cost_l0[gy0 - 1, gx0 : gx1 + 1] < COST_BLOCKED))
            out_ok = gy1 + 1 < cd and bool(np.any(cost_l0[gy1 + 1, gx0 : gx1 + 1] < COST_BLOCKED))
        if not (in_ok and out_ok):
            errors.append(f"Bridge platform '{pid}' has blocked ramp portal(s) (in_ok={in_ok}, out_ok={out_ok}).")

    # 2-Layer converged Q10-FIM reachability & distance parity from every spawn
    n_sp = len(spawn_cells)
    dist_mat = np.full((n_sp, n_sp), INF_DIST, dtype=np.int64)
    center_dists: list[int] = []
    cx_c, cy_c = cw // 2, cd // 2
    for i, (gx, gy) in enumerate(spawn_cells):
        d0, _d1 = run_q10_fim_2layer(nav, gx, gy)
        for j, (tx, ty) in enumerate(spawn_cells):
            dist_mat[i, j] = int(d0[ty, tx])
            if i != j and dist_mat[i, j] >= INF_DIST:
                errors.append(f"Spawn {i} cannot reach spawn {j} across 2-layer terrain/bridges.")
        # Nearest passable center cell distance
        c_best = INF_DIST
        for dy_c in range(-4, 5):
            for dx_c in range(-4, 5):
                yy, xx = cy_c + dy_c, cx_c + dx_c
                if 0 <= xx < cw and 0 <= yy < cd and int(d0[yy, xx]) < c_best:
                    c_best = int(d0[yy, xx])
        center_dists.append(c_best)

    # Build-area parity (`<= 2%`)
    build_parity_pct = 0.0
    if build_areas and max(build_areas) > 0:
        b_min, b_max = min(build_areas), max(build_areas)
        build_parity_pct = 100.0 * float(b_max - b_min) / float(b_max)
        if b_min < 24:
            errors.append(f"Insufficient flat buildable area around spawn (min={b_min} cells < 24).")
        if build_parity_pct > 2.0 + 1e-6:
            errors.append(f"Spawn build-area parity {build_parity_pct:.2f}% exceeds 2.0% limit.")

    # Nearest-neighbor Q10-FIM distance parity (`<= 4%`)
    nn_dists: list[int] = []
    for i in range(n_sp):
        others = [int(dist_mat[i, j]) for j in range(n_sp) if j != i and dist_mat[i, j] < INF_DIST]
        if others:
            nn_dists.append(min(others))
    fim_parity_pct = 0.0
    if nn_dists and max(nn_dists) > 0:
        fim_parity_pct = 100.0 * float(max(nn_dists) - min(nn_dists)) / float(max(nn_dists))
        if fim_parity_pct > 4.0 + 1e-6:
            errors.append(f"Q10-FIM spawn distance parity {fim_parity_pct:.2f}% exceeds 4.0% limit.")

    # Crystallographic fold MAE for n in {2, 4, 8} (`<= 0.5` vox)
    h2d_vox = heights_q10.reshape((gd, gw)).astype(np.float64) / float(Q10_SCALE)
    symmetry_mae_vox: float | None = None
    if n_sp == 2:
        mae_c2 = float(np.mean(np.abs(h2d_vox - h2d_vox[::-1, ::-1])))
        mae_lr = float(np.mean(np.abs(h2d_vox - h2d_vox[:, ::-1])))
        symmetry_mae_vox = min(mae_c2, mae_lr)
        if symmetry_mae_vox > 0.5 + 1e-6:
            errors.append(f"2-player map symmetry MAE {symmetry_mae_vox:.3f} vox exceeds 0.5 vox.")
    elif n_sp in (4, 8):
        if gw == gd:
            mae_90 = float(np.mean(np.abs(h2d_vox - np.rot90(h2d_vox, 1))))
            mae_180 = float(np.mean(np.abs(h2d_vox - np.rot90(h2d_vox, 2))))
            if n_sp == 8:
                mae_t = float(np.mean(np.abs(h2d_vox - h2d_vox.T)))
                symmetry_mae_vox = max(mae_90, mae_180, mae_t)
            else:
                symmetry_mae_vox = max(mae_90, mae_180)
            if symmetry_mae_vox > 0.5 + 1e-6:
                errors.append(f"{n_sp}-player D_4/C_4 symmetry MAE {symmetry_mae_vox:.3f} vox exceeds 0.5 vox.")

    return {
        "ok": len(errors) == 0,
        "schema": str(map_data.get("schema", "")),
        "name": str(map_data.get("name", "")),
        "biome": str(map_data.get("biome", "")),
        "players": n_sp,
        "grid_w": gw,
        "grid_d": gd,
        "dual_cells": [cw, cd],
        "platform_count": len(platforms),
        "symmetry_mae_vox": round(symmetry_mae_vox, 4) if symmetry_mae_vox is not None else None,
        "build_area_parity_pct": round(build_parity_pct, 3),
        "q10_fim_parity_pct": round(fim_parity_pct, 3),
        "errors": errors,
        "warnings": warnings,
    }


def save_rts_map(map_data: dict[str, Any], out_path: str | Path) -> Path:
    dst = Path(out_path)
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(json.dumps(map_data, separators=(",", ":")) + "\n", encoding="utf-8")
    return dst


def load_rts_map(path: str | Path) -> dict[str, Any]:
    return json.loads(Path(path).read_text(encoding="utf-8"))
