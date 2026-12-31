"""Declarative pixel-art VFX effect tree (`vsvfx/1`), bit-exact `mulberry32` PRNG, and Oklab ramp lock.

Clean-room architecture inspired by `OpenDCAI/GameFactory-3A` (Apache-2.0):
  - declarative effect-tree schema with explicit role/node vocabularies,
  - 5-stage monotonic temporal envelope (`start_s -> appear_s -> climax_s -> sustain_s -> dissipate_s`),
  - explicit `degraded` / `schema_notes` verification reporting alongside closed budgets.
Zero code was copied; pure Python stdlib + NumPy + Pillow only (zero new dependencies).
"""

from __future__ import annotations

import copy
import math
import os
import re
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

from engine.palette import BUILTIN_PALETTES, parse_hex_palette, snap_rgb_pts_oklab

VFX_SCHEMA = "vsvfx/1"

VFX_ROLES: tuple[str, ...] = (
    "muzzle_flash",
    "explosion",
    "hit_spark",
    "impact_dust",
    "beam_pulse",
    "signal_beacon",
    "aura_ring",
    "heal_shimmer",
    "smoke_plume",
    "water_splash",
    "debris_burst",
)

VFX_NODE_KINDS: tuple[str, ...] = (
    "flash",
    "burst",
    "ring",
    "arc",
    "trail",
    "shockwave",
    "smoke",
    "debris",
    "light_pulse",
    "decal_scorch",
)

VFX_Z_LAYERS: tuple[str, ...] = ("over", "ground")

GROUND_DEFAULT_KINDS: frozenset[str] = frozenset({
    "ring",
    "shockwave",
    "decal_scorch",
    "water_splash",
})

_SPECK_KINDS: frozenset[str] = frozenset({"burst", "smoke", "debris", "trail", "arc"})

MAX_NODES = 16
MAX_SPECKS_PER_NODE = 48
MAX_TOTAL_PEAK_SPECKS = 192
MAX_DURATION_S = 10.0
MAX_HIT_FLASH_S = 0.4
MAX_HITSTOP_S = 0.15
MAX_CAMERA_KICK_PX = 12.0
MAX_CAMERA_KICK_S = 0.5
MAX_RADIUS_PX = 128.0
MAX_PIXEL_SIZE = 8
MAX_OUTLINE_PX = 2
MAX_RAMP_STOPS = 12

_HEX_COLOR_RE = re.compile(r"^#?(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$")
_ENVELOPE_KEYS: tuple[str, ...] = (
    "start_s",
    "appear_s",
    "climax_s",
    "sustain_s",
    "dissipate_s",
)
_DEFAULT_HIT_FLASH_COLOR = "#fff7e6"
_DEFAULT_INK_OUTLINE_RGB = (11, 15, 20)
_DARK_BG_RGB = (20, 25, 35)
_MID_BG_RGB = (77, 86, 100)


# ---------------------------------------------------------------------------
# Bit-exact mulberry32 PRNG (parity with GDScript _mul32 & JS Math.imul)
# ---------------------------------------------------------------------------


def mulberry32_step(state: int) -> tuple[int, int, float]:
    """Advance `mulberry32` by one step using exact uint32 modular arithmetic.

    Returns `(next_state, u32, unit_float)` where `unit_float = u32 / 2**32`.
    """
    a = (int(state) + 0x6D2B79F5) & 0xFFFFFFFF
    t = ((a ^ (a >> 15)) * (1 | a)) & 0xFFFFFFFF
    t = ((t + (((t ^ (t >> 7)) * (61 | t)) & 0xFFFFFFFF)) ^ t) & 0xFFFFFFFF
    u = (t ^ (t >> 14)) & 0xFFFFFFFF
    return a, u, u / 4294967296.0


class Mulberry32:
    """Deterministic uint32 `mulberry32` PRNG matching Godot 4.4 and Node/Web."""

    __slots__ = ("state",)

    def __init__(self, seed: int = 0) -> None:
        self.state = int(seed) & 0xFFFFFFFF

    def step(self) -> tuple[int, int, float]:
        self.state, u, f = mulberry32_step(self.state)
        return self.state, u, f

    def next_u32(self) -> int:
        self.state, u, _ = mulberry32_step(self.state)
        return u

    def next_float(self) -> float:
        self.state, _, f = mulberry32_step(self.state)
        return f

    def range_float(self, lo: float, hi: float) -> float:
        lo_f = float(lo)
        hi_f = float(hi)
        return lo_f + (hi_f - lo_f) * self.next_float()

    def range_int(self, lo: int, hi: int) -> int:
        lo_i = int(lo)
        hi_i = int(hi)
        if hi_i <= lo_i:
            return lo_i
        return lo_i + (self.next_u32() % (hi_i - lo_i + 1))


# ---------------------------------------------------------------------------
# Color & envelope helpers
# ---------------------------------------------------------------------------


def _normalize_hex_color(value: Any) -> str | None:
    if not isinstance(value, str):
        return None
    s = value.strip()
    if not _HEX_COLOR_RE.match(s):
        return None
    h = s.lstrip("#").lower()
    if len(h) == 3:
        h = f"{h[0]}{h[0]}{h[1]}{h[1]}{h[2]}{h[2]}"
    return f"#{h}"


def _hex_to_rgb(hex_color: str) -> tuple[int, int, int]:
    h = hex_color.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))


def _rgb_to_hex(rgb: tuple[int, int, int] | np.ndarray) -> str:
    return f"#{int(rgb[0]):02x}{int(rgb[1]):02x}{int(rgb[2]):02x}"


def _is_finite_number(value: Any) -> bool:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return False
    return math.isfinite(float(value))


def _clamp(value: float, lo: float, hi: float) -> float:
    return lo if value < lo else (hi if value > hi else value)


def _snap_ramp_oklab(ramp: list[str], palette_colors: list[str]) -> list[str]:
    if not ramp or len(palette_colors) < 2:
        return list(ramp)
    pts = np.asarray([_hex_to_rgb(c) for c in ramp], dtype=np.uint8)
    snapped = snap_rgb_pts_oklab(pts, palette_colors)
    return [_rgb_to_hex(row) for row in snapped]


def _default_z_layer(kind: str) -> str:
    return "ground" if kind in GROUND_DEFAULT_KINDS else "over"


def _default_count_for_kind(kind: str) -> int:
    if kind in ("light_pulse", "decal_scorch"):
        return 0
    if kind in ("flash", "ring", "shockwave"):
        return 1
    return 8


def eval_vfx_envelope(env: dict[str, Any], t: float) -> dict[str, Any]:
    """Evaluate a 5-stage monotonic VFX envelope at time `t` seconds.

    Returns `{active, stage, alpha, scale, progress}`.
    `start_s == 0.0` triggers synchronously at `t == 0.0`.
    """
    if not isinstance(env, dict) or not _is_finite_number(t):
        return {"active": False, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}

    vals: list[float] = []
    for k in _ENVELOPE_KEYS:
        v = env.get(k)
        if not _is_finite_number(v):
            return {"active": False, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
        vals.append(float(v))
    start_s, appear_s, climax_s, sustain_s, dissipate_s = vals
    t_f = float(t)

    if t_f < start_s:
        return {"active": False, "stage": "idle", "alpha": 0.0, "scale": 0.0, "progress": 0.0}
    if t_f > dissipate_s:
        return {"active": False, "stage": "done", "alpha": 0.0, "scale": 0.0, "progress": 1.0}

    total = dissipate_s - start_s
    progress = 1.0 if total <= 1e-9 else _clamp((t_f - start_s) / total, 0.0, 1.0)

    if total <= 1e-9:
        return {"active": True, "stage": "climax", "alpha": 1.0, "scale": 1.0, "progress": 1.0}

    if t_f < appear_s:
        span = appear_s - start_s
        u = 1.0 if span <= 1e-9 else _clamp((t_f - start_s) / span, 0.0, 1.0)
        eased = u * (2.0 - u)
        return {
            "active": True,
            "stage": "appearance",
            "alpha": eased,
            "scale": 0.35 + 0.65 * eased,
            "progress": progress,
        }

    if t_f <= climax_s:
        span = climax_s - appear_s
        u = 1.0 if span <= 1e-9 else _clamp((t_f - appear_s) / span, 0.0, 1.0)
        return {
            "active": True,
            "stage": "climax",
            "alpha": 1.0,
            "scale": 1.0 + 0.15 * math.sin(u * math.pi),
            "progress": progress,
        }

    if t_f <= sustain_s:
        span = sustain_s - climax_s
        u = 1.0 if span <= 1e-9 else _clamp((t_f - climax_s) / span, 0.0, 1.0)
        return {
            "active": True,
            "stage": "sustain",
            "alpha": 1.0 - 0.15 * u,
            "scale": 1.0 - 0.05 * u,
            "progress": progress,
        }

    span = dissipate_s - sustain_s
    u = 1.0 if span <= 1e-9 else _clamp((t_f - sustain_s) / span, 0.0, 1.0)
    fade = (1.0 - u) * (1.0 - u)
    return {
        "active": True,
        "stage": "dissipation",
        "alpha": 0.85 * fade,
        "scale": 0.95 + 0.25 * u,
        "progress": progress,
    }


def _compute_peak_simultaneous_specks(nodes: list[dict[str, Any]]) -> int:
    if not nodes:
        return 0
    events: list[float] = []
    for node in nodes:
        env = node["envelope"]
        events.append(float(env["start_s"]))
        events.append(float(env["dissipate_s"]))
    sample_times = sorted(set(events))
    peak = 0
    for ts in sample_times:
        total = 0
        for node in nodes:
            env = node["envelope"]
            if float(env["start_s"]) <= ts <= float(env["dissipate_s"]):
                total += int(node.get("count", 0))
        if total > peak:
            peak = total
    return peak


def _compute_total_duration(nodes: list[dict[str, Any]]) -> float:
    if not nodes:
        return 0.0
    return max(float(n["envelope"]["dissipate_s"]) for n in nodes)


# ---------------------------------------------------------------------------
# Built-in vsvfx/1 presets (6 canonical studio VFX presets)
# ---------------------------------------------------------------------------


BUILTIN_VFX_PRESETS: dict[str, dict[str, Any]] = {
    "cannon_muzzle": {
        "schema": VFX_SCHEMA,
        "id": "cannon_muzzle",
        "role": "muzzle_flash",
        "palette_id": "endesga32",
        "seed": 1001,
        "game_feel": {
            "hit_flash_s": 0.0,
            "hit_flash_color": "#ffffff",
            "hitstop_s": 0.0,
            "camera_kick_px": 2.5,
            "camera_kick_s": 0.10,
        },
        "nodes": [
            {
                "id": "core_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 9.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.04,
                    "sustain_s": 0.08,
                    "dissipate_s": 0.14,
                },
            },
            {
                "id": "muzzle_light",
                "kind": "light_pulse",
                "z_layer": "over",
                "count": 0,
                "radius_px": 28.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.05,
                    "sustain_s": 0.09,
                    "dissipate_s": 0.18,
                },
            },
            {
                "id": "sparks",
                "kind": "burst",
                "z_layer": "over",
                "count": 12,
                "radius_px": 18.0,
                "pixel_size": 1,
                "outline_px": 1,
                "spread_deg": 55.0,
                "speed_px_s": 90.0,
                "gravity_px_s2": 30.0,
                "ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.02,
                    "climax_s": 0.06,
                    "sustain_s": 0.14,
                    "dissipate_s": 0.24,
                },
            },
            {
                "id": "muzzle_smoke",
                "kind": "smoke",
                "z_layer": "over",
                "count": 8,
                "radius_px": 14.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 24.0,
                "ramp": ["#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988"],
                "envelope": {
                    "start_s": 0.03,
                    "appear_s": 0.08,
                    "climax_s": 0.16,
                    "sustain_s": 0.30,
                    "dissipate_s": 0.52,
                },
            },
        ],
    },
    "artillery_explosion": {
        "schema": VFX_SCHEMA,
        "id": "artillery_explosion",
        "role": "explosion",
        "palette_id": "endesga32",
        "seed": 2002,
        "game_feel": {
            "hit_flash_s": 0.0,
            "hit_flash_color": "#fee761",
            "hitstop_s": 0.0,
            "camera_kick_px": 7.0,
            "camera_kick_s": 0.28,
        },
        "nodes": [
            {
                "id": "ground_shockwave",
                "kind": "shockwave",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 24.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#fee761", "#ead4aa", "#8b9bb4"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.02,
                    "climax_s": 0.09,
                    "sustain_s": 0.18,
                    "dissipate_s": 0.36,
                },
            },
            {
                "id": "blast_light",
                "kind": "light_pulse",
                "z_layer": "over",
                "count": 0,
                "radius_px": 46.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.08,
                    "sustain_s": 0.18,
                    "dissipate_s": 0.38,
                },
            },
            {
                "id": "scorch_mark",
                "kind": "decal_scorch",
                "z_layer": "ground",
                "count": 0,
                "radius_px": 14.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#181425", "#262b44", "#3e2731"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.02,
                    "climax_s": 0.12,
                    "sustain_s": 1.20,
                    "dissipate_s": 1.60,
                },
            },
            {
                "id": "core_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 13.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.06,
                    "sustain_s": 0.14,
                    "dissipate_s": 0.24,
                },
            },
            {
                "id": "blast_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 20.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#f77622", "#be4a2f", "#3e2731"],
                "envelope": {
                    "start_s": 0.02,
                    "appear_s": 0.06,
                    "climax_s": 0.14,
                    "sustain_s": 0.24,
                    "dissipate_s": 0.44,
                },
            },
            {
                "id": "ember_burst",
                "kind": "burst",
                "z_layer": "over",
                "count": 20,
                "radius_px": 22.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 88.0,
                "gravity_px_s2": 75.0,
                "ramp": ["#ffffff", "#fee761", "#f77622", "#e43b44", "#733e39"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.04,
                    "climax_s": 0.14,
                    "sustain_s": 0.30,
                    "dissipate_s": 0.56,
                },
            },
            {
                "id": "shrapnel",
                "kind": "debris",
                "z_layer": "over",
                "count": 10,
                "radius_px": 22.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 72.0,
                "gravity_px_s2": 140.0,
                "ramp": ["#733e39", "#3e2731", "#262b44", "#181425"],
                "envelope": {
                    "start_s": 0.02,
                    "appear_s": 0.06,
                    "climax_s": 0.20,
                    "sustain_s": 0.46,
                    "dissipate_s": 0.78,
                },
            },
            {
                "id": "smoke_column",
                "kind": "smoke",
                "z_layer": "over",
                "count": 16,
                "radius_px": 18.0,
                "pixel_size": 3,
                "outline_px": 1,
                "rise_px_s": 32.0,
                "ramp": ["#feae34", "#b86f50", "#5a6988", "#3a4466", "#262b44"],
                "envelope": {
                    "start_s": 0.06,
                    "appear_s": 0.16,
                    "climax_s": 0.32,
                    "sustain_s": 0.65,
                    "dissipate_s": 1.10,
                },
            },
        ],
    },
    "armor_hit_spark": {
        "schema": VFX_SCHEMA,
        "id": "armor_hit_spark",
        "role": "hit_spark",
        "palette_id": "endesga32",
        "seed": 3003,
        "game_feel": {
            "hit_flash_s": 0.08,
            "hit_flash_color": "#ffffff",
            "hitstop_s": 0.045,
            "camera_kick_px": 2.0,
            "camera_kick_s": 0.08,
        },
        "nodes": [
            {
                "id": "impact_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 7.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.03,
                    "sustain_s": 0.06,
                    "dissipate_s": 0.12,
                },
            },
            {
                "id": "ricochet_sparks",
                "kind": "burst",
                "z_layer": "over",
                "count": 14,
                "radius_px": 16.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 96.0,
                "gravity_px_s2": 95.0,
                "ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.02,
                    "climax_s": 0.07,
                    "sustain_s": 0.14,
                    "dissipate_s": 0.26,
                },
            },
            {
                "id": "spark_light",
                "kind": "light_pulse",
                "z_layer": "over",
                "count": 0,
                "radius_px": 20.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#fee761", "#f77622"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.04,
                    "sustain_s": 0.07,
                    "dissipate_s": 0.14,
                },
            },
        ],
    },
    "emp_pulse": {
        "schema": VFX_SCHEMA,
        "id": "emp_pulse",
        "role": "aura_ring",
        "palette_id": "cyber_neon",
        "seed": 4004,
        "game_feel": {
            "hit_flash_s": 0.06,
            "hit_flash_color": "#c7dbff",
            "hitstop_s": 0.0,
            "camera_kick_px": 3.0,
            "camera_kick_s": 0.14,
        },
        "nodes": [
            {
                "id": "emp_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 24.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#c7dbff", "#94c4db", "#719fb8", "#547c96"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.03,
                    "climax_s": 0.12,
                    "sustain_s": 0.26,
                    "dissipate_s": 0.48,
                },
            },
            {
                "id": "electric_arcs",
                "kind": "arc",
                "z_layer": "over",
                "count": 8,
                "radius_px": 18.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.02,
                    "climax_s": 0.10,
                    "sustain_s": 0.24,
                    "dissipate_s": 0.42,
                },
            },
            {
                "id": "emp_light",
                "kind": "light_pulse",
                "z_layer": "over",
                "count": 0,
                "radius_px": 38.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#c7dbff", "#7a95cc"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.0,
                    "climax_s": 0.10,
                    "sustain_s": 0.22,
                    "dissipate_s": 0.44,
                },
            },
            {
                "id": "static_specks",
                "kind": "burst",
                "z_layer": "over",
                "count": 12,
                "radius_px": 20.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 56.0,
                "gravity_px_s2": -10.0,
                "ramp": ["#c7dbff", "#94c4db", "#7a95cc"],
                "envelope": {
                    "start_s": 0.02,
                    "appear_s": 0.06,
                    "climax_s": 0.14,
                    "sustain_s": 0.28,
                    "dissipate_s": 0.46,
                },
            },
        ],
    },
    "water_impact": {
        "schema": VFX_SCHEMA,
        "id": "water_impact",
        "role": "water_splash",
        "palette_id": "endesga32",
        "seed": 5005,
        "game_feel": {
            "hit_flash_s": 0.0,
            "hit_flash_color": "#c0cbdc",
            "hitstop_s": 0.0,
            "camera_kick_px": 2.0,
            "camera_kick_s": 0.10,
        },
        "nodes": [
            {
                "id": "splash_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 18.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.03,
                    "climax_s": 0.12,
                    "sustain_s": 0.26,
                    "dissipate_s": 0.50,
                },
            },
            {
                "id": "ripple_wave",
                "kind": "shockwave",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 24.0,
                "pixel_size": 1,
                "outline_px": 0,
                "ramp": ["#c0cbdc", "#2ce8f5", "#124e89"],
                "envelope": {
                    "start_s": 0.04,
                    "appear_s": 0.10,
                    "climax_s": 0.22,
                    "sustain_s": 0.40,
                    "dissipate_s": 0.68,
                },
            },
            {
                "id": "droplets",
                "kind": "burst",
                "z_layer": "over",
                "count": 18,
                "radius_px": 18.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 76.0,
                "gravity_px_s2": 150.0,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.04,
                    "climax_s": 0.14,
                    "sustain_s": 0.30,
                    "dissipate_s": 0.54,
                },
            },
            {
                "id": "spray_mist",
                "kind": "smoke",
                "z_layer": "over",
                "count": 8,
                "radius_px": 14.0,
                "pixel_size": 2,
                "outline_px": 0,
                "rise_px_s": 18.0,
                "ramp": ["#ffffff", "#c0cbdc", "#8b9bb4"],
                "envelope": {
                    "start_s": 0.04,
                    "appear_s": 0.12,
                    "climax_s": 0.24,
                    "sustain_s": 0.42,
                    "dissipate_s": 0.68,
                },
            },
        ],
    },
    "building_collapse_dust": {
        "schema": VFX_SCHEMA,
        "id": "building_collapse_dust",
        "role": "impact_dust",
        "palette_id": "desert_armor",
        "seed": 6006,
        "game_feel": {
            "hit_flash_s": 0.0,
            "hit_flash_color": "#edd2ab",
            "hitstop_s": 0.0,
            "camera_kick_px": 5.5,
            "camera_kick_s": 0.35,
        },
        "nodes": [
            {
                "id": "dust_shockwave",
                "kind": "shockwave",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 26.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#edd2ab", "#d9b88c", "#a37f5a", "#6e6149"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.05,
                    "climax_s": 0.18,
                    "sustain_s": 0.42,
                    "dissipate_s": 0.85,
                },
            },
            {
                "id": "dust_skirt",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 22.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ramp": ["#cdc09e", "#afa07d", "#6e6149"],
                "envelope": {
                    "start_s": 0.04,
                    "appear_s": 0.12,
                    "climax_s": 0.28,
                    "sustain_s": 0.56,
                    "dissipate_s": 0.96,
                },
            },
            {
                "id": "dust_plume",
                "kind": "smoke",
                "z_layer": "over",
                "count": 22,
                "radius_px": 20.0,
                "pixel_size": 3,
                "outline_px": 1,
                "rise_px_s": 22.0,
                "ramp": ["#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"],
                "envelope": {
                    "start_s": 0.02,
                    "appear_s": 0.14,
                    "climax_s": 0.36,
                    "sustain_s": 0.78,
                    "dissipate_s": 1.35,
                },
            },
            {
                "id": "rubble_chunks",
                "kind": "debris",
                "z_layer": "over",
                "count": 14,
                "radius_px": 22.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 62.0,
                "gravity_px_s2": 135.0,
                "ramp": ["#a37f5a", "#694e38", "#4f3b2c", "#382a20"],
                "envelope": {
                    "start_s": 0.0,
                    "appear_s": 0.05,
                    "climax_s": 0.20,
                    "sustain_s": 0.52,
                    "dissipate_s": 0.92,
                },
            },
        ],
    },
}


def get_vfx_preset(name: str) -> dict[str, Any]:
    """Return a deep copy of a built-in `vsvfx/1` preset by name."""
    key = str(name or "").strip()
    if key not in BUILTIN_VFX_PRESETS:
        raise KeyError(
            f"Unknown VFX preset {name!r}; expected one of {sorted(BUILTIN_VFX_PRESETS)}"
        )
    return copy.deepcopy(BUILTIN_VFX_PRESETS[key])


# ---------------------------------------------------------------------------
# Validation & compilation
# ---------------------------------------------------------------------------


def _resolve_extends(spec: dict[str, Any]) -> tuple[dict[str, Any] | None, str | None]:
    parent_name = spec.get("extends")
    if parent_name is None:
        return copy.deepcopy(spec), None
    if not isinstance(parent_name, str) or parent_name not in BUILTIN_VFX_PRESETS:
        return None, (
            f"Unknown extends preset {parent_name!r}; "
            f"expected one of {sorted(BUILTIN_VFX_PRESETS)}"
        )
    merged = copy.deepcopy(BUILTIN_VFX_PRESETS[parent_name])
    for key, val in spec.items():
        if key == "extends":
            continue
        if key == "game_feel" and isinstance(val, dict) and isinstance(merged.get("game_feel"), dict):
            gf = dict(merged["game_feel"])
            gf.update(copy.deepcopy(val))
            merged["game_feel"] = gf
        else:
            merged[key] = copy.deepcopy(val)
    merged["extends"] = parent_name
    return merged, None


def _compile_internal(spec: Any) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    errors: list[str] = []
    warnings: list[str] = []
    schema_notes: list[str] = []
    degraded = False

    empty_budget: dict[str, Any] = {
        "node_count": 0,
        "max_nodes": MAX_NODES,
        "max_specks_per_node": MAX_SPECKS_PER_NODE,
        "total_peak_specks": 0,
        "max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
        "duration_s": 0.0,
        "max_duration_s": MAX_DURATION_S,
        "vram_bytes": 0,
        "extra_dc": 0,
    }

    def _fail() -> tuple[None, dict[str, Any]]:
        return None, {
            "ok": False,
            "errors": errors,
            "warnings": warnings,
            "degraded": degraded,
            "schema_notes": schema_notes,
            "budget": empty_budget,
            "palette_locked": False,
            "palette_id": "",
            "palette_source": "none",
            "resolved_palette_colors": [],
            "schema": VFX_SCHEMA,
        }

    if not isinstance(spec, dict):
        errors.append("spec must be a dict")
        return _fail()

    merged, ext_err = _resolve_extends(spec)
    if ext_err is not None or merged is None:
        errors.append(ext_err or "failed to resolve extends")
        return _fail()

    schema = merged.get("schema", VFX_SCHEMA)
    if schema != VFX_SCHEMA:
        errors.append(f"Unsupported schema {schema!r}; expected {VFX_SCHEMA!r}")

    role = merged.get("role")
    if not isinstance(role, str) or role not in VFX_ROLES:
        errors.append(f"Invalid role {role!r}; expected one of {list(VFX_ROLES)}")

    seed_raw = merged.get("seed", 0)
    if isinstance(seed_raw, bool) or not isinstance(seed_raw, int):
        errors.append(f"Invalid seed {seed_raw!r}; expected integer")
        seed = 0
    else:
        seed = seed_raw & 0xFFFFFFFF

    asset_id = str(merged.get("id") or role or "vfx_effect").strip() or "vfx_effect"

    # Palette resolution: palette_colors override > BUILTIN_PALETTES[palette_id]
    palette_id_raw = merged.get("palette_id")
    palette_id = ""
    if palette_id_raw is not None:
        if not isinstance(palette_id_raw, str):
            errors.append(f"palette_id must be a string, got {type(palette_id_raw).__name__}")
        else:
            palette_id = palette_id_raw.strip()

    palette_colors_raw = merged.get("palette_colors")
    resolved_palette_colors: list[str] = []
    palette_locked = False
    palette_source = "none"

    if palette_colors_raw is not None:
        if not isinstance(palette_colors_raw, (list, tuple)):
            errors.append("palette_colors must be a list of hex strings")
        else:
            parsed = parse_hex_palette(palette_colors_raw, max_colors=64)
            if len(parsed) < 2:
                errors.append("palette_colors must contain at least 2 valid hex colors")
            else:
                resolved_palette_colors = parsed
                palette_locked = True
                palette_source = "override"
    elif palette_id:
        pal_entry = BUILTIN_PALETTES.get(palette_id) or BUILTIN_PALETTES.get(palette_id.lower())
        if pal_entry is not None:
            resolved_palette_colors = list(pal_entry["colors"])
            palette_id = str(pal_entry["id"])
            palette_locked = True
            palette_source = "builtin"
        else:
            degraded = True
            palette_locked = False
            palette_source = "unlocked"
            note = (
                f"Unknown palette_id {palette_id!r} without palette_colors override; "
                "kept original ramp stops unlocked"
            )
            schema_notes.append(note)
            warnings.append(note)

    # Validate game_feel
    gf_raw = merged.get("game_feel")
    gf_out: dict[str, Any] = {
        "hit_flash_s": 0.0,
        "hit_flash_color": _DEFAULT_HIT_FLASH_COLOR,
        "hitstop_s": 0.0,
        "camera_kick_px": 0.0,
        "camera_kick_s": 0.0,
    }
    if gf_raw is not None:
        if not isinstance(gf_raw, dict):
            errors.append("game_feel must be a dict")
        else:
            for field_name, max_val in (
                ("hit_flash_s", MAX_HIT_FLASH_S),
                ("hitstop_s", MAX_HITSTOP_S),
                ("camera_kick_px", MAX_CAMERA_KICK_PX),
                ("camera_kick_s", MAX_CAMERA_KICK_S),
            ):
                if field_name not in gf_raw or gf_raw[field_name] is None:
                    continue
                val = gf_raw[field_name]
                if not _is_finite_number(val):
                    errors.append(f"game_feel.{field_name} must be a finite number")
                    continue
                fv = float(val)
                if fv < 0.0 or fv > max_val:
                    clamped = _clamp(fv, 0.0, max_val)
                    gf_out[field_name] = clamped
                    degraded = True
                    schema_notes.append(
                        f"Clamped game_feel.{field_name} from {fv:g} to {clamped:g} (range [0, {max_val:g}])"
                    )
                else:
                    gf_out[field_name] = fv

            if "hit_flash_color" in gf_raw and gf_raw["hit_flash_color"] is not None:
                norm_c = _normalize_hex_color(gf_raw["hit_flash_color"])
                if norm_c is None:
                    errors.append(f"Invalid game_feel.hit_flash_color {gf_raw['hit_flash_color']!r}")
                else:
                    gf_out["hit_flash_color"] = norm_c

    # Validate nodes
    nodes_raw = merged.get("nodes")
    if not isinstance(nodes_raw, list) or len(nodes_raw) == 0:
        errors.append("nodes must be a non-empty list")
        return _fail()
    if len(nodes_raw) > MAX_NODES:
        errors.append(f"nodes count {len(nodes_raw)} exceeds max_nodes={MAX_NODES}")
        return _fail()

    compiled_nodes: list[dict[str, Any]] = []
    seen_ids: set[str] = set()

    for idx, node in enumerate(nodes_raw):
        prefix = f"nodes[{idx}]"
        if not isinstance(node, dict):
            errors.append(f"{prefix} must be a dict")
            continue

        nid = str(node.get("id") or f"node_{idx}").strip() or f"node_{idx}"
        if nid in seen_ids:
            errors.append(f"{prefix}.id {nid!r} is duplicated")
            continue
        seen_ids.add(nid)

        kind = node.get("kind")
        if not isinstance(kind, str) or kind not in VFX_NODE_KINDS:
            errors.append(f"{prefix}.kind {kind!r} invalid; expected one of {list(VFX_NODE_KINDS)}")
            continue

        z_raw = node.get("z_layer")
        if z_raw is None:
            z_layer = _default_z_layer(kind)
        elif isinstance(z_raw, str) and z_raw in VFX_Z_LAYERS:
            z_layer = z_raw
        else:
            errors.append(f"{prefix}.z_layer {z_raw!r} invalid; expected 'over' or 'ground'")
            continue

        # Envelope validation
        env_raw = node.get("envelope")
        if not isinstance(env_raw, dict):
            errors.append(f"{prefix}.envelope must be a dict")
            continue

        env_vals: list[float] = []
        env_ok = True
        for ek in _ENVELOPE_KEYS:
            if ek not in env_raw:
                errors.append(f"{prefix}.envelope.{ek} is required")
                env_ok = False
                break
            ev = env_raw[ek]
            if not _is_finite_number(ev):
                errors.append(f"{prefix}.envelope.{ek} must be a finite number")
                env_ok = False
                break
            fv = float(ev)
            if fv < 0.0:
                errors.append(f"{prefix}.envelope.{ek} must be non-negative (got {fv:g})")
                env_ok = False
                break
            env_vals.append(fv)
        if not env_ok:
            continue

        for ei in range(1, len(env_vals)):
            if env_vals[ei] < env_vals[ei - 1]:
                errors.append(
                    f"{prefix}.envelope must be monotonic: "
                    f"{_ENVELOPE_KEYS[ei]} ({env_vals[ei]:g}) < {_ENVELOPE_KEYS[ei - 1]} ({env_vals[ei - 1]:g})"
                )
                env_ok = False
                break
        if not env_ok:
            continue

        if env_vals[-1] > MAX_DURATION_S:
            orig_end = env_vals[-1]
            scale = MAX_DURATION_S / orig_end
            env_vals = [min(MAX_DURATION_S, v * scale) for v in env_vals]
            env_vals[-1] = MAX_DURATION_S
            # Enforce exact monotonicity after floating multiplication.
            for ei in range(1, len(env_vals)):
                if env_vals[ei] < env_vals[ei - 1]:
                    env_vals[ei] = env_vals[ei - 1]
            degraded = True
            schema_notes.append(
                f"Scaled {prefix}.envelope from {orig_end:g}s down to {MAX_DURATION_S:g}s"
            )

        envelope = {k: round(v, 6) for k, v in zip(_ENVELOPE_KEYS, env_vals)}

        # Count validation / soft clamping
        if "count" in node and node["count"] is not None:
            c_raw = node["count"]
            if isinstance(c_raw, bool) or not isinstance(c_raw, (int, float)) or not math.isfinite(float(c_raw)):
                errors.append(f"{prefix}.count must be a finite number")
                continue
            count = int(round(float(c_raw)))
            if count < 0 or count > MAX_SPECKS_PER_NODE:
                clamped_c = max(0, min(MAX_SPECKS_PER_NODE, count))
                degraded = True
                schema_notes.append(
                    f"Clamped {prefix}.count from {count} to {clamped_c} (range [0, {MAX_SPECKS_PER_NODE}])"
                )
                count = clamped_c
        else:
            count = _default_count_for_kind(kind)

        # Ramp validation + Oklab palette lock
        ramp_raw = node.get("ramp")
        if ramp_raw is None:
            ramp_norm = ["#ffffff", "#c0cbdc"]
            warnings.append(f"{prefix}.ramp omitted; defaulted to ['#ffffff', '#c0cbdc']")
        elif not isinstance(ramp_raw, list) or len(ramp_raw) == 0:
            errors.append(f"{prefix}.ramp must be a non-empty list of hex colors")
            continue
        else:
            ramp_norm = []
            bad_hex = False
            for ci, c_val in enumerate(ramp_raw):
                nc = _normalize_hex_color(c_val)
                if nc is None:
                    errors.append(f"{prefix}.ramp[{ci}] invalid hex color {c_val!r}")
                    bad_hex = True
                    break
                ramp_norm.append(nc)
            if bad_hex:
                continue
            if len(ramp_norm) > MAX_RAMP_STOPS:
                degraded = True
                schema_notes.append(
                    f"Truncated {prefix}.ramp from {len(ramp_norm)} to {MAX_RAMP_STOPS} stops"
                )
                ramp_norm = ramp_norm[:MAX_RAMP_STOPS]

        ramp_original = list(ramp_norm)
        if palette_locked and resolved_palette_colors:
            ramp_locked = _snap_ramp_oklab(ramp_norm, resolved_palette_colors)
        else:
            ramp_locked = list(ramp_norm)

        # Geometry / motion numeric fields with soft bounds
        radius_raw = node.get("radius_px", 12.0)
        if not _is_finite_number(radius_raw):
            errors.append(f"{prefix}.radius_px must be a finite number")
            continue
        radius_px = float(radius_raw)
        if radius_px < 1.0 or radius_px > MAX_RADIUS_PX:
            clamped_r = _clamp(radius_px, 1.0, MAX_RADIUS_PX)
            degraded = True
            schema_notes.append(
                f"Clamped {prefix}.radius_px from {radius_px:g} to {clamped_r:g} (range [1, {MAX_RADIUS_PX:g}])"
            )
            radius_px = clamped_r

        ps_raw = node.get("pixel_size", 1)
        if not _is_finite_number(ps_raw):
            errors.append(f"{prefix}.pixel_size must be a finite number")
            continue
        pixel_size = int(round(float(ps_raw)))
        if pixel_size < 1 or pixel_size > MAX_PIXEL_SIZE:
            clamped_ps = max(1, min(MAX_PIXEL_SIZE, pixel_size))
            degraded = True
            schema_notes.append(
                f"Clamped {prefix}.pixel_size from {pixel_size} to {clamped_ps} (range [1, {MAX_PIXEL_SIZE}])"
            )
            pixel_size = clamped_ps

        out_raw = node.get("outline_px", 0 if kind in ("light_pulse", "decal_scorch") else 1)
        if not _is_finite_number(out_raw):
            errors.append(f"{prefix}.outline_px must be a finite number")
            continue
        outline_px = int(round(float(out_raw)))
        if outline_px < 0 or outline_px > MAX_OUTLINE_PX:
            clamped_out = max(0, min(MAX_OUTLINE_PX, outline_px))
            degraded = True
            schema_notes.append(
                f"Clamped {prefix}.outline_px from {outline_px} to {clamped_out} (range [0, {MAX_OUTLINE_PX}])"
            )
            outline_px = clamped_out

        node_entry: dict[str, Any] = {
            "id": nid,
            "kind": kind,
            "z_layer": z_layer,
            "count": count,
            "radius_px": radius_px,
            "pixel_size": pixel_size,
            "outline_px": outline_px,
            "ramp": ramp_locked,
            "ramp_original": ramp_original,
            "envelope": envelope,
        }
        for opt_key in ("speed_px_s", "gravity_px_s2", "rise_px_s", "spread_deg"):
            if opt_key in node and node[opt_key] is not None:
                ov = node[opt_key]
                if not _is_finite_number(ov):
                    errors.append(f"{prefix}.{opt_key} must be a finite number")
                    break
                node_entry[opt_key] = float(ov)
        if "offset_xy" in node and node["offset_xy"] is not None:
            oxy = node["offset_xy"]
            if (
                isinstance(oxy, (list, tuple))
                and len(oxy) == 2
                and _is_finite_number(oxy[0])
                and _is_finite_number(oxy[1])
            ):
                node_entry["offset_xy"] = [float(oxy[0]), float(oxy[1])]
            else:
                errors.append(f"{prefix}.offset_xy must be a pair of finite numbers")

        compiled_nodes.append(node_entry)

    if errors:
        return _fail()

    # Enforce closed total_peak_specks <= MAX_TOTAL_PEAK_SPECKS (192)
    peak_specks = _compute_peak_simultaneous_specks(compiled_nodes)
    if peak_specks > MAX_TOTAL_PEAK_SPECKS:
        orig_peak = peak_specks
        # Reduce largest speck-emitting nodes first until peak <= 192
        while peak_specks > MAX_TOTAL_PEAK_SPECKS:
            # Find active nodes at the timestamp achieving the peak
            events = sorted({
                float(n["envelope"]["start_s"]) for n in compiled_nodes
            } | {
                float(n["envelope"]["dissipate_s"]) for n in compiled_nodes
            })
            worst_t = events[0]
            worst_sum = -1
            for ts in events:
                s = sum(
                    int(n["count"])
                    for n in compiled_nodes
                    if float(n["envelope"]["start_s"]) <= ts <= float(n["envelope"]["dissipate_s"])
                )
                if s > worst_sum:
                    worst_sum = s
                    worst_t = ts
            active = [
                n for n in compiled_nodes
                if float(n["envelope"]["start_s"]) <= worst_t <= float(n["envelope"]["dissipate_s"])
                and int(n["count"]) > (1 if n["kind"] not in ("light_pulse", "decal_scorch") else 0)
            ]
            if not active:
                active = [
                    n for n in compiled_nodes
                    if float(n["envelope"]["start_s"]) <= worst_t <= float(n["envelope"]["dissipate_s"])
                    and int(n["count"]) > 0
                ]
            if not active:
                break
            victim = max(active, key=lambda n: int(n["count"]))
            excess = worst_sum - MAX_TOTAL_PEAK_SPECKS
            victim["count"] = max(0, int(victim["count"]) - max(1, min(excess, int(victim["count"]))))
            peak_specks = _compute_peak_simultaneous_specks(compiled_nodes)
        degraded = True
        schema_notes.append(
            f"Reduced node counts so total_peak_specks dropped from {orig_peak} to {peak_specks} "
            f"(budget <= {MAX_TOTAL_PEAK_SPECKS})"
        )

    duration_s = _compute_total_duration(compiled_nodes)
    budget = {
        "node_count": len(compiled_nodes),
        "max_nodes": MAX_NODES,
        "max_specks_per_node": MAX_SPECKS_PER_NODE,
        "total_peak_specks": peak_specks,
        "max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
        "duration_s": round(duration_s, 6),
        "max_duration_s": MAX_DURATION_S,
        "vram_bytes": 0,
        "extra_dc": 0,
    }

    compiled: dict[str, Any] = {
        "schema": VFX_SCHEMA,
        "id": asset_id,
        "role": role,
        "seed": seed,
        "palette_id": palette_id,
        "palette_locked": palette_locked,
        "palette_source": palette_source,
        "palette_colors": list(resolved_palette_colors),
        "game_feel": gf_out,
        "nodes": compiled_nodes,
        "budget": dict(budget),
    }
    if "extends" in merged:
        compiled["extends"] = merged["extends"]

    report: dict[str, Any] = {
        "ok": True,
        "errors": errors,
        "warnings": warnings,
        "degraded": degraded,
        "schema_notes": schema_notes,
        "budget": dict(budget),
        "palette_locked": palette_locked,
        "palette_id": palette_id,
        "palette_source": palette_source,
        "resolved_palette_colors": list(resolved_palette_colors),
        "schema": VFX_SCHEMA,
    }
    return compiled, report


def validate_vfx_tree(spec: dict[str, Any]) -> dict[str, Any]:
    """Validate a `vsvfx/1` spec dict and return `{ok, errors, warnings, degraded, schema_notes, budget}`."""
    _, report = _compile_internal(spec)
    return {
        "ok": bool(report["ok"]),
        "errors": list(report["errors"]),
        "warnings": list(report["warnings"]),
        "degraded": bool(report["degraded"]),
        "schema_notes": list(report["schema_notes"]),
        "budget": dict(report["budget"]),
    }


def compile_vfx_tree(spec: dict[str, Any]) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Compile a `vsvfx/1` spec dict into `(compiled, report)`.

    Supports `"extends"` from `BUILTIN_VFX_PRESETS`, Oklab palette locking against
    `palette_colors` override or `BUILTIN_PALETTES[palette_id]`, soft clamping with
    `degraded=True` + `schema_notes`, and structural rejection (`ok=False, compiled=None`).
    """
    return _compile_internal(spec)


# ---------------------------------------------------------------------------
# Pure-Pillow 4-frame keyframe contact strip renderer
# ---------------------------------------------------------------------------


def _sample_ramp_rgb(ramp: list[str], u: float) -> tuple[int, int, int]:
    if not ramp:
        return (255, 255, 255)
    idx_f = _clamp(u, 0.0, 1.0) * (len(ramp) - 1)
    idx = int(round(idx_f))
    idx = max(0, min(len(ramp) - 1, idx))
    return _hex_to_rgb(ramp[idx])


def _put_art_rect(
    px_buf: np.ndarray,
    alpha_buf: np.ndarray,
    x0: int,
    y0: int,
    w: int,
    h: int,
    rgb: tuple[int, int, int],
) -> int:
    """Stamp an integer art-pixel rectangle into `(H, W, 3)` RGB + `(H, W)` bool mask."""
    ch, cw = alpha_buf.shape
    rx0 = max(0, int(x0))
    ry0 = max(0, int(y0))
    rx1 = min(cw, int(x0) + max(1, int(w)))
    ry1 = min(ch, int(y0) + max(1, int(h)))
    if rx0 >= rx1 or ry0 >= ry1:
        return 0
    px_buf[ry0:ry1, rx0:rx1, 0] = rgb[0]
    px_buf[ry0:ry1, rx0:rx1, 1] = rgb[1]
    px_buf[ry0:ry1, rx0:rx1, 2] = rgb[2]
    alpha_buf[ry0:ry1, rx0:rx1] = True
    return 1


def _stamp_pixel_ellipse(
    px_buf: np.ndarray,
    alpha_buf: np.ndarray,
    cx: int,
    cy: int,
    rx: int,
    ry: int,
    rgb: tuple[int, int, int],
    *,
    thickness: int = 1,
    filled: bool = False,
    dither_step: int = 1,
) -> int:
    ch, cw = alpha_buf.shape
    rx_i = max(1, int(rx))
    ry_i = max(1, int(ry))
    prims = 0
    for dy in range(-ry_i, ry_i + 1):
        py = cy + dy
        if py < 0 or py >= ch:
            continue
        for dx in range(-rx_i, rx_i + 1):
            px = cx + dx
            if px < 0 or px >= cw:
                continue
            if dither_step > 1 and ((px + py) % dither_step != 0):
                continue
            norm = (dx * dx) / float(rx_i * rx_i) + (dy * dy) / float(ry_i * ry_i)
            if filled:
                hit = norm <= 1.0
            else:
                inner_rx = max(0.0, rx_i - thickness)
                inner_ry = max(0.0, ry_i - thickness)
                inner = (
                    (dx * dx) / max(0.25, inner_rx * inner_rx)
                    + (dy * dy) / max(0.25, inner_ry * inner_ry)
                )
                hit = norm <= 1.0 and inner >= 1.0
            if hit:
                px_buf[py, px, 0] = rgb[0]
                px_buf[py, px, 1] = rgb[1]
                px_buf[py, px, 2] = rgb[2]
                alpha_buf[py, px] = True
                prims += 1
    return 1 if prims > 0 else 0


def _apply_1px_outline(
    fg_rgb: np.ndarray,
    fg_mask: np.ndarray,
    ink_rgb: tuple[int, int, int],
) -> tuple[np.ndarray, np.ndarray]:
    """Composite a crisp 1px 4-connected dark ink outline strictly around foreground pixels."""
    h, w = fg_mask.shape
    dilated = np.zeros_like(fg_mask)
    if h > 1:
        dilated[:-1, :] |= fg_mask[1:, :]
        dilated[1:, :] |= fg_mask[:-1, :]
    if w > 1:
        dilated[:, :-1] |= fg_mask[:, 1:]
        dilated[:, 1:] |= fg_mask[:, :-1]
    outline_mask = dilated & (~fg_mask)
    out_rgb = fg_rgb.copy()
    out_rgb[outline_mask, 0] = ink_rgb[0]
    out_rgb[outline_mask, 1] = ink_rgb[1]
    out_rgb[outline_mask, 2] = ink_rgb[2]
    return out_rgb, (fg_mask | outline_mask)


def _render_frame_art(
    compiled: dict[str, Any],
    t_s: float,
    cell_px: int,
) -> tuple[np.ndarray, np.ndarray, int]:
    """Render one integer art-pixel VFX frame `(cell_px, cell_px)` -> `(rgb, mask, prims)`."""
    base_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
    base_mask = np.zeros((cell_px, cell_px), dtype=bool)
    cx = cell_px // 2
    cy = cell_px // 2 + 2
    nodes: list[dict[str, Any]] = compiled.get("nodes", [])
    seed = int(compiled.get("seed", 0)) & 0xFFFFFFFF
    active_prims = 0

    for z_pass in ("ground", "over"):
        layer_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
        layer_mask = np.zeros((cell_px, cell_px), dtype=bool)
        outline_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
        outline_mask = np.zeros((cell_px, cell_px), dtype=bool)

        for ni, node in enumerate(nodes):
            if node.get("z_layer", _default_z_layer(node["kind"])) != z_pass:
                continue
            ev = eval_vfx_envelope(node["envelope"], t_s)
            if not ev["active"] or ev["alpha"] <= 0.01:
                continue

            kind = node["kind"]
            ramp = node.get("ramp") or ["#ffffff"]
            radius = float(node.get("radius_px", 12.0))
            ps = max(1, int(node.get("pixel_size", 1)))
            count = int(node.get("count", 0))
            want_outline = int(node.get("outline_px", 0)) > 0
            prog = float(ev["progress"])
            alpha = float(ev["alpha"])
            scale = float(ev["scale"])
            ox_raw, oy_raw = node.get("offset_xy", (0.0, 0.0))
            ncx = cx + int(round(float(ox_raw)))
            ncy = cy + int(round(float(oy_raw)))

            color_rgb = _sample_ramp_rgb(ramp, prog)
            dst_rgb = outline_rgb if want_outline else layer_rgb
            dst_mask = outline_mask if want_outline else layer_mask
            rng = Mulberry32((seed ^ ((ni + 1) * 0x9E3779B1)) & 0xFFFFFFFF)
            dt_local = max(0.0, t_s - float(node["envelope"]["start_s"]))

            if kind == "flash":
                r = max(1, int(round(min(radius, cell_px * 0.34) * scale * max(0.25, alpha))))
                active_prims += _stamp_pixel_ellipse(
                    dst_rgb, dst_mask, ncx, ncy, r, r, color_rgb, filled=True
                )
                # Crisp 4-point star cross
                arm = r + max(2, r // 2)
                active_prims += _put_art_rect(dst_rgb, dst_mask, ncx - arm, ncy - (ps // 2), arm * 2 + 1, ps, color_rgb)
                active_prims += _put_art_rect(dst_rgb, dst_mask, ncx - (ps // 2), ncy - arm, ps, arm * 2 + 1, color_rgb)
                if len(ramp) > 1:
                    core_r = max(1, r // 2)
                    _stamp_pixel_ellipse(
                        dst_rgb, dst_mask, ncx, ncy, core_r, core_r, _hex_to_rgb(ramp[0]), filled=True
                    )
            elif kind in ("ring", "shockwave"):
                max_r = min(radius, cell_px * 0.44)
                cur_r = max(2, int(round(max_r * (0.20 + 0.80 * prog))))
                ry = max(1, int(round(cur_r * 0.55)))
                thick = max(1, ps + (1 if kind == "shockwave" and prog < 0.5 else 0))
                dither = 2 if alpha < 0.4 else 1
                active_prims += _stamp_pixel_ellipse(
                    dst_rgb, dst_mask, ncx, ncy + 4, cur_r, ry, color_rgb,
                    thickness=thick, filled=False, dither_step=dither,
                )
            elif kind == "decal_scorch":
                max_r = min(radius, cell_px * 0.34)
                cur_r = max(2, int(round(max_r * (0.55 + 0.45 * min(1.0, prog * 4.0)))))
                ry = max(1, int(round(cur_r * 0.52)))
                active_prims += _stamp_pixel_ellipse(
                    dst_rgb, dst_mask, ncx, ncy + 4, cur_r, ry, color_rgb,
                    filled=True, dither_step=2 if alpha < 0.45 else 1,
                )
            elif kind == "light_pulse":
                max_r = min(radius * 0.55, cell_px * 0.44)
                cur_r = max(2, int(round(max_r * (0.5 + 0.5 * scale))))
                active_prims += _stamp_pixel_ellipse(
                    dst_rgb, dst_mask, ncx, ncy, cur_r, cur_r, color_rgb,
                    filled=True, dither_step=3 if alpha > 0.5 else 4,
                )
            elif kind == "arc":
                n_arcs = max(1, count)
                for _ in range(n_arcs):
                    ang = rng.range_float(0.0, math.tau)
                    seg_len = min(radius, cell_px * 0.40) * (0.35 + 0.65 * prog)
                    c_arc = _sample_ramp_rgb(ramp, rng.next_float() * 0.6 + prog * 0.4)
                    segs = 4
                    for si in range(segs):
                        f0 = si / float(segs)
                        jitter = rng.range_float(-2.5, 2.5)
                        px = ncx + int(round(math.cos(ang) * seg_len * f0 - math.sin(ang) * jitter))
                        py = ncy + int(round(math.sin(ang) * seg_len * f0 + math.cos(ang) * jitter))
                        active_prims += _put_art_rect(dst_rgb, dst_mask, px, py, ps, ps, c_arc)
            else:
                # burst, smoke, debris, trail
                n_pts = max(0, count)
                speed = float(node.get("speed_px_s", 55.0)) * 0.35
                grav = float(node.get("gravity_px_s2", 40.0 if kind == "debris" else 0.0)) * 0.25
                rise = float(node.get("rise_px_s", 22.0 if kind == "smoke" else 0.0)) * 0.45
                for _ in range(n_pts):
                    ang = rng.range_float(0.0, math.tau)
                    spd = speed * rng.range_float(0.35, 1.15)
                    col_u = _clamp(prog * 0.8 + rng.next_float() * 0.25, 0.0, 1.0)
                    c_pt = _sample_ramp_rgb(ramp, col_u)
                    if kind == "smoke":
                        rad0 = rng.range_float(0.0, min(radius * 0.45, 9.0))
                        px = ncx + int(round(math.cos(ang) * (rad0 + prog * 5.0)))
                        py = ncy + int(round(math.sin(ang) * (rad0 * 0.5) - dt_local * rise * rng.range_float(0.6, 1.2)))
                        sz = max(1, int(round(ps * (0.7 + 0.7 * scale))))
                    elif kind == "trail":
                        dx = math.cos(ang) * min(radius, 18.0) * prog
                        dy = math.sin(ang) * min(radius, 18.0) * prog
                        px = ncx + int(round(dx))
                        py = ncy + int(round(dy))
                        sz = ps
                    else:
                        px = ncx + int(round(math.cos(ang) * spd * dt_local))
                        py = ncy + int(round(math.sin(ang) * spd * dt_local + 0.5 * grav * dt_local * dt_local))
                        sz = max(1, ps)
                    if alpha < 0.30 and rng.next_float() > alpha * 2.5:
                        continue
                    active_prims += _put_art_rect(dst_rgb, dst_mask, px - sz // 2, py - sz // 2, sz, sz, c_pt)

        # Composite un-outlined then outlined onto base
        if layer_mask.any():
            base_rgb[layer_mask] = layer_rgb[layer_mask]
            base_mask |= layer_mask
        if outline_mask.any():
            inked_rgb, inked_mask = _apply_1px_outline(outline_rgb, outline_mask, _DEFAULT_INK_OUTLINE_RGB)
            base_rgb[inked_mask] = inked_rgb[inked_mask]
            base_mask |= inked_mask

    return base_rgb, base_mask, active_prims


def _compute_contact_milestones(compiled: dict[str, Any]) -> list[float]:
    nodes: list[dict[str, Any]] = compiled.get("nodes", [])
    if not nodes:
        return [0.0, 0.1, 0.2, 0.3]
    # Primary visual duration excludes lingering scorch-only decals for punchier keyframes.
    vis_nodes = [n for n in nodes if n.get("kind") != "decal_scorch"] or nodes
    t_start = min(float(n["envelope"]["start_s"]) for n in vis_nodes)
    t_end = max(float(n["envelope"]["dissipate_s"]) for n in vis_nodes)
    span = max(1e-4, t_end - t_start)
    return [
        round(t_start + span * 0.06, 4),
        round(t_start + span * 0.22, 4),
        round(t_start + span * 0.52, 4),
        round(t_start + span * 0.84, 4),
    ]


def render_vfx_contact_strip(
    compiled: dict[str, Any],
    out_path: str | Path,
) -> dict[str, Any]:
    """Render a crisp 4-frame keyframe contact strip (`appearance | climax | sustain | dissipation`).

    Draws 1x and 4x NEAREST previews on both dark and mid backgrounds with integer art-pixel
    rects and 1px dark outlines, saving atomically to `out_path`.
    """
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)

    cell_px = 48
    scale_4x = 4
    big_px = cell_px * scale_4x  # 192
    pad = 8
    header_h = 24
    row_1x_h = cell_px + 12
    labels = ("appearance", "climax", "sustain", "dissipation")
    milestones_s = _compute_contact_milestones(compiled)

    sheet_w = pad + 4 * (big_px + pad)
    sheet_h = header_h + pad + row_1x_h + pad + big_px + pad + big_px + pad

    canvas = Image.new("RGB", (sheet_w, sheet_h), (14, 17, 24))
    draw = ImageDraw.Draw(canvas)
    peak_active_primitives = 0

    try:
        for col, (label, ts) in enumerate(zip(labels, milestones_s)):
            col_x = pad + col * (big_px + pad)
            draw.text((col_x + 4, 6), f"{label} {ts:.2f}s", fill=(224, 232, 242))

            fg_rgb, fg_mask, prims = _render_frame_art(compiled, ts, cell_px)
            if prims > peak_active_primitives:
                peak_active_primitives = prims

            # Prepare 1x dark & mid tiles
            arr_dark = np.empty((cell_px, cell_px, 3), dtype=np.uint8)
            arr_dark[:, :] = _DARK_BG_RGB
            arr_dark[fg_mask] = fg_rgb[fg_mask]

            arr_mid = np.empty((cell_px, cell_px, 3), dtype=np.uint8)
            arr_mid[:, :] = _MID_BG_RGB
            arr_mid[fg_mask] = fg_rgb[fg_mask]

            # Subtle ground cross hair behind frame where empty
            im_dark_1x = Image.fromarray(arr_dark, mode="RGB")
            im_mid_1x = Image.fromarray(arr_mid, mode="RGB")
            im_dark_4x = im_dark_1x.resize((big_px, big_px), resample=Image.Resampling.NEAREST)
            im_mid_4x = im_mid_1x.resize((big_px, big_px), resample=Image.Resampling.NEAREST)

            y_1x = header_h + pad
            y_dark_4x = y_1x + row_1x_h + pad
            y_mid_4x = y_dark_4x + big_px + pad

            try:
                # 1x row: dark + mid side-by-side centered in column
                x1_dark = col_x + (big_px - (cell_px * 2 + 12)) // 2
                x1_mid = x1_dark + cell_px + 12
                canvas.paste(im_dark_1x, (x1_dark, y_1x + 4))
                canvas.paste(im_mid_1x, (x1_mid, y_1x + 4))
                draw.rectangle([x1_dark - 1, y_1x + 3, x1_dark + cell_px, y_1x + 4 + cell_px], outline=(58, 68, 86))
                draw.rectangle([x1_mid - 1, y_1x + 3, x1_mid + cell_px, y_1x + 4 + cell_px], outline=(58, 68, 86))

                # 4x rows: dark then mid
                canvas.paste(im_dark_4x, (col_x, y_dark_4x))
                canvas.paste(im_mid_4x, (col_x, y_mid_4x))
                draw.rectangle([col_x - 1, y_dark_4x - 1, col_x + big_px, y_dark_4x + big_px], outline=(58, 68, 86))
                draw.rectangle([col_x - 1, y_mid_4x - 1, col_x + big_px, y_mid_4x + big_px], outline=(58, 68, 86))
            finally:
                im_dark_1x.close()
                im_mid_1x.close()
                im_dark_4x.close()
                im_mid_4x.close()

        fd, tmp_name = tempfile.mkstemp(prefix=".vfx_strip_", suffix=".png", dir=str(out.parent))
        os.close(fd)
        try:
            canvas.save(tmp_name, format="PNG")
            os.replace(tmp_name, out)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
    finally:
        canvas.close()

    return {
        "strip_path": str(out),
        "size_wh": [sheet_w, sheet_h],
        "milestones_s": milestones_s,
        "peak_active_primitives": int(peak_active_primitives),
    }


__all__ = [
    "BUILTIN_VFX_PRESETS",
    "GROUND_DEFAULT_KINDS",
    "MAX_CAMERA_KICK_PX",
    "MAX_CAMERA_KICK_S",
    "MAX_DURATION_S",
    "MAX_HITSTOP_S",
    "MAX_HIT_FLASH_S",
    "MAX_NODES",
    "MAX_SPECKS_PER_NODE",
    "MAX_TOTAL_PEAK_SPECKS",
    "Mulberry32",
    "VFX_NODE_KINDS",
    "VFX_ROLES",
    "VFX_SCHEMA",
    "VFX_Z_LAYERS",
    "compile_vfx_tree",
    "eval_vfx_envelope",
    "get_vfx_preset",
    "mulberry32_step",
    "render_vfx_contact_strip",
    "validate_vfx_tree",
]
