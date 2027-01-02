"""Declarative pixel-art VFX effect tree (`vsvfx/1`), bit-exact `mulberry32` PRNG, and Oklab ramp lock.

Clean-room architecture inspired by:
  - `OpenDCAI/GameFactory-3A` (Apache-2.0): declarative effect-tree schema with explicit
    role/node vocabularies, 5-stage monotonic temporal envelope
    (`start_s -> appear_s -> climax_s -> sustain_s -> dissipate_s`), and `degraded` /
    `schema_notes` verification reporting alongside closed budgets.
  - `patch-gg/pixelfx` (MIT): pixel-art ramp fitting, Bayer 4x4 screen-door fading,
    behind-ink additive glow halos, easing curves, seamless anti-blink loops, and
    performance choreography (`act`).
Zero code was copied from either project; pure Python stdlib + NumPy + Pillow only
(zero new dependencies, zero `ffmpeg`).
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
    "melee_slash",
    "magic_burst",
    "loop_ambient",
    "weather",
    "ui_feedback",
)

VFX_FADE_MODES: tuple[str, ...] = ("alpha", "bayer4", "shrink")

VFX_EASE_MODES: tuple[str, ...] = (
    "linear",
    "outQuad",
    "outQuart",
    "outExpo",
    "inBack",
    "outBounce",
)

BAYER4: tuple[int, ...] = (
    0, 8, 2, 10,
    12, 4, 14, 6,
    3, 11, 1, 9,
    15, 7, 13, 5,
)

VFX_RAMPS: dict[str, tuple[str, ...]] = {
    "fire": ("#fff7d6", "#fee761", "#f77622", "#be4a2f", "#5e1c1c"),
    "ember": ("#fee761", "#feae34", "#f77622", "#be4a2f", "#3e2731"),
    "lava": ("#fff1a8", "#feae34", "#e43b44", "#a22633", "#3e2731"),
    "smoke": ("#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988", "#262b44"),
    "dust": ("#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"),
    "ice": ("#ffffff", "#c7f2ff", "#2ce8f5", "#0099db", "#124e89"),
    "water": ("#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"),
    "electric": ("#ffffff", "#c7dbff", "#94c4db", "#7a95cc", "#364570"),
    "volt": ("#ffffff", "#fee761", "#feae34", "#2ce8f5", "#124e89"),
    "poison": ("#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"),
    "holy": ("#ffffff", "#fff7d6", "#fee761", "#feae34", "#d77643"),
    "heal": ("#ffffff", "#c6ffb3", "#63c74d", "#3e8948", "#265c42"),
    "arcane": ("#f2dcff", "#c7dbff", "#9183cf", "#7264ad", "#3d3466"),
    "shadow": ("#b55088", "#68386c", "#3a4466", "#262b44", "#181425"),
    "blood": ("#f6757a", "#e43b44", "#a22633", "#733e39", "#3e2731"),
    "earth": ("#ead4aa", "#e4a672", "#b86f50", "#733e39", "#3e2731"),
    "stone": ("#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466"),
    "gold": ("#ffffff", "#fee761", "#feae34", "#d77643", "#733e39"),
    "leaf": ("#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"),
    "neon": ("#ff77a8", "#ff0044", "#b55088", "#68386c", "#262b44"),
    "cyber": ("#c7dbff", "#94c4db", "#719fb8", "#547c96", "#294052"),
    "plasma": ("#ffffff", "#f6757a", "#b55088", "#68386c", "#262b44"),
    "frost": ("#ffffff", "#c0cbdc", "#2ce8f5", "#5a6988", "#3a4466"),
    "acid": ("#fee761", "#63c74d", "#3e8948", "#265c42", "#181425"),
    "steam": ("#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"),
}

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
MAX_GLOW_K = 1.5
MAX_ACT_HITS = 8
MAX_FADE_OUT_S = 2.0
MIN_LOOP_PERIOD_S = 0.05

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


def bayer4_keep(px: int, py: int, alpha: float) -> bool:
    """Return True if pixel `(px, py)` survives ordered Bayer 4x4 screen-door dithering."""
    thr = (BAYER4[((int(py) & 3) << 2) | (int(px) & 3)] + 0.5) / 16.0
    return float(alpha) > thr


def fit_ramp(ramp: list[str] | tuple[str, ...], n: int) -> list[str]:
    """Resample a color ramp to exactly `n` stops with pinned endpoints and integer half-up rounding.

    Matches GDScript `_Core.fit_ramp` and JS `fitRamp` bit-for-bit across all `(L, n)` pairs.
    """
    src = list(ramp)
    L = len(src)
    n_i = int(n)
    if n_i <= 0 or L == 0:
        return []
    if n_i == 1:
        return [src[0]]
    if L == 1:
        return [src[0]] * n_i
    out: list[str] = []
    for i in range(n_i):
        if i == 0:
            out.append(src[0])
        elif i == n_i - 1:
            out.append(src[-1])
        else:
            idx = (i * (L - 1) * 2 + (n_i - 1)) // (2 * (n_i - 1))
            out.append(src[idx])
    return out


def eval_vfx_ease(mode: str, t: float) -> float:
    """Evaluate one of 6 Penner easing curves with exact `0.0` / `1.0` boundary clamps."""
    try:
        tf = float(t)
    except (TypeError, ValueError):
        return 0.0
    if math.isnan(tf) or tf <= 0.0:
        return 0.0
    if tf >= 1.0:
        return 1.0
    if mode == "outQuad":
        u = 1.0 - tf
        return 1.0 - u * u
    if mode == "outQuart":
        u = 1.0 - tf
        return 1.0 - u * u * u * u
    if mode == "outExpo":
        return 1.0 - math.pow(2.0, -10.0 * tf)
    if mode == "inBack":
        c1 = 1.70158
        c3 = c1 + 1.0
        return c3 * tf * tf * tf - c1 * tf * tf
    if mode == "outBounce":
        n1 = 7.5625
        d1 = 2.75
        if tf < 1.0 / d1:
            return n1 * tf * tf
        if tf < 2.0 / d1:
            u = tf - 1.5 / d1
            return n1 * u * u + 0.75
        if tf < 2.5 / d1:
            u = tf - 2.25 / d1
            return n1 * u * u + 0.9375
        u = tf - 2.625 / d1
        return n1 * u * u + 0.984375
    return tf


def vfx_cycle(t: float, period_s: float) -> float:
    """Return periodic phase in `[0.0, 1.0)` using pure floor arithmetic."""
    if not _is_finite_number(t) or not _is_finite_number(period_s):
        return 0.0
    p = float(period_s)
    if p <= 1e-6:
        return 0.0
    u = float(t) / p
    r = u - math.floor(u)
    if r < 0.0 or r >= 1.0:
        return 0.0
    return r


def vfx_loop_noise(px: float, py: float, phase: float, seed: int = 0) -> float:
    """Closed-form 2-octave pure-float64 periodic loop noise in `[-1.0, 1.0]`.

    Matches GDScript `_Core.loop_noise` and JS `vfxLoopNoise` without float32 intermediates.
    """
    st = (int(seed) ^ 0x517CC1B7) & 0xFFFFFFFF
    st, _, v0 = mulberry32_step(st)
    st, _, v1 = mulberry32_step(st)
    st, _, v2 = mulberry32_step(st)
    st, _, _v3 = mulberry32_step(st)
    st, _, v4 = mulberry32_step(st)
    st, _, v5 = mulberry32_step(st)
    st, _, v6 = mulberry32_step(st)
    _st, _, _v7 = mulberry32_step(st)
    ang = math.tau * vfx_cycle(phase, 1.0)
    cx = math.cos(ang)
    sy = math.sin(ang)
    px_f = float(px)
    py_f = float(py)
    o1 = math.sin(
        px_f * 0.37 + py_f * 0.29 + cx * (1.2 + v0) + sy * (1.2 + v1) + v2 * math.tau
    )
    o2 = math.sin(
        px_f * 0.73
        - py_f * 0.61
        + (2.0 * cx * cx - 1.0) * (1.5 + v4)
        + (2.0 * cx * sy) * (1.5 + v5)
        + v6 * math.tau
    )
    return (2.0 * o1 + o2) / 3.0


def transform_local_xy(
    dx: float,
    dy: float,
    flip_x: bool = False,
    flip_y: bool = False,
    angle_rad: float = 0.0,
) -> tuple[float, float]:
    """Canonical local transform: flip `(flip_x, flip_y)` then rotate by `angle_rad`."""
    fx = -float(dx) if flip_x else float(dx)
    fy = -float(dy) if flip_y else float(dy)
    a = float(angle_rad)
    ca = math.cos(a)
    sa = math.sin(a)
    return (fx * ca - fy * sa, fx * sa + fy * ca)


def transform_local_angle(
    a: float,
    flip_x: bool = False,
    flip_y: bool = False,
    angle_rad: float = 0.0,
) -> float:
    """Canonical local angle transform: reflect by `(flip_x, flip_y)` then add `angle_rad`."""
    sx = -1.0 if flip_x else 1.0
    sy = -1.0 if flip_y else 1.0
    af = float(a)
    return math.atan2(sy * math.sin(af), sx * math.cos(af)) + float(angle_rad)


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


VFX_EXTENDED_PRESETS: dict[str, dict[str, Any]] = {
    # --- 9 Seamless Looping Presets (loop: true, act omitted) ---
    "fire_torch": {
        "schema": VFX_SCHEMA,
        "id": "fire_torch",
        "role": "loop_ambient",
        "palette_id": "endesga32",
        "seed": 7001,
        "loop": True,
        "loop_period_s": 1.2,
        "fade_out_s": 0.25,
        "nodes": [
            {
                "id": "torch_core",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 5.0,
                "pixel_size": 1,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "glow_k": 0.45,
                "ramp": ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
                "envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.4, "sustain_s": 0.8, "dissipate_s": 1.2},
            },
            {
                "id": "torch_flames",
                "kind": "smoke",
                "z_layer": "over",
                "count": 10,
                "radius_px": 6.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 22.0,
                "fade_mode": "bayer4",
                "glow_k": 0.35,
                "ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
                "envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.4, "sustain_s": 0.8, "dissipate_s": 1.2},
            },
            {
                "id": "torch_sparks",
                "kind": "burst",
                "z_layer": "over",
                "count": 6,
                "radius_px": 10.0,
                "pixel_size": 2,
                "outline_px": 0,
                "speed_px_s": 16.0,
                "gravity_px_s2": -18.0,
                "fade_mode": "bayer4",
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
            },
        ],
    },
    "poison_cloud": {
        "schema": VFX_SCHEMA,
        "id": "poison_cloud",
        "role": "smoke_plume",
        "palette_id": "endesga32",
        "seed": 7002,
        "loop": True,
        "loop_period_s": 1.6,
        "fade_out_s": 0.30,
        "nodes": [
            {
                "id": "poison_pool",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 12.0,
                "pixel_size": 2,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
            {
                "id": "poison_puffs",
                "kind": "smoke",
                "z_layer": "over",
                "count": 12,
                "radius_px": 10.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 12.0,
                "fade_mode": "bayer4",
                "ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
        ],
    },
    "heal_aura": {
        "schema": VFX_SCHEMA,
        "id": "heal_aura",
        "role": "heal_shimmer",
        "palette_id": "endesga32",
        "seed": 7003,
        "loop": True,
        "loop_period_s": 1.4,
        "fade_out_s": 0.25,
        "nodes": [
            {
                "id": "heal_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 12.0,
                "pixel_size": 2,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "glow_k": 0.40,
                "ramp": ["#ffffff", "#63c74d", "#3e8948", "#265c42"],
                "envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.55, "sustain_s": 1.0, "dissipate_s": 1.4},
            },
            {
                "id": "heal_motes",
                "kind": "smoke",
                "z_layer": "over",
                "count": 10,
                "radius_px": 10.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 18.0,
                "fade_mode": "bayer4",
                "glow_k": 0.35,
                "ramp": ["#ffffff", "#63c74d", "#3e8948"],
                "envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.55, "sustain_s": 1.0, "dissipate_s": 1.4},
            },
        ],
    },
    "rain_splashes": {
        "schema": VFX_SCHEMA,
        "id": "rain_splashes",
        "role": "weather",
        "palette_id": "endesga32",
        "seed": 7004,
        "loop": True,
        "loop_period_s": 1.2,
        "fade_out_s": 0.20,
        "nodes": [
            {
                "id": "rain_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 13.0,
                "pixel_size": 2,
                "outline_px": 0,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
                "envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
            },
            {
                "id": "rain_drops",
                "kind": "burst",
                "z_layer": "over",
                "count": 8,
                "radius_px": 12.0,
                "pixel_size": 2,
                "outline_px": 0,
                "speed_px_s": 14.0,
                "gravity_px_s2": 32.0,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
                "envelope": {"start_s": 0.0, "appear_s": 0.1, "climax_s": 0.45, "sustain_s": 0.85, "dissipate_s": 1.2},
            },
        ],
    },
    "ember_drift": {
        "schema": VFX_SCHEMA,
        "id": "ember_drift",
        "role": "loop_ambient",
        "palette_id": "endesga32",
        "seed": 7005,
        "loop": True,
        "loop_period_s": 1.6,
        "fade_out_s": 0.30,
        "nodes": [
            {
                "id": "ember_glow",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 4.0,
                "pixel_size": 1,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "glow_k": 0.35,
                "ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
            {
                "id": "ember_motes",
                "kind": "smoke",
                "z_layer": "over",
                "count": 12,
                "radius_px": 10.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 14.0,
                "fade_mode": "bayer4",
                "glow_k": 0.35,
                "ramp": ["#fee761", "#feae34", "#f77622", "#be4a2f"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
        ],
    },
    "lava_bubble": {
        "schema": VFX_SCHEMA,
        "id": "lava_bubble",
        "role": "loop_ambient",
        "palette_id": "endesga32",
        "seed": 7006,
        "loop": True,
        "loop_period_s": 1.4,
        "fade_out_s": 0.25,
        "nodes": [
            {
                "id": "lava_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 12.0,
                "pixel_size": 2,
                "outline_px": 1,
                "glow_k": 0.40,
                "ramp": ["#feae34", "#f77622", "#e43b44", "#a22633"],
                "envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.5, "sustain_s": 1.0, "dissipate_s": 1.4},
            },
            {
                "id": "lava_core",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 5.0,
                "pixel_size": 1,
                "outline_px": 1,
                "glow_k": 0.40,
                "ramp": ["#fee761", "#feae34", "#e43b44", "#a22633"],
                "envelope": {"start_s": 0.0, "appear_s": 0.15, "climax_s": 0.5, "sustain_s": 1.0, "dissipate_s": 1.4},
            },
        ],
    },
    "leaf_gust": {
        "schema": VFX_SCHEMA,
        "id": "leaf_gust",
        "role": "weather",
        "palette_id": "endesga32",
        "seed": 7007,
        "loop": True,
        "loop_period_s": 1.6,
        "fade_out_s": 0.30,
        "nodes": [
            {
                "id": "gust_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 13.0,
                "pixel_size": 2,
                "outline_px": 0,
                "ramp": ["#ead4aa", "#c0cbdc", "#8b9bb4"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
            {
                "id": "leaves",
                "kind": "smoke",
                "z_layer": "over",
                "count": 10,
                "radius_px": 11.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 10.0,
                "ramp": ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
        ],
    },
    "steam_vent": {
        "schema": VFX_SCHEMA,
        "id": "steam_vent",
        "role": "smoke_plume",
        "palette_id": "endesga32",
        "seed": 7008,
        "loop": True,
        "loop_period_s": 1.6,
        "fade_out_s": 0.25,
        "nodes": [
            {
                "id": "vent_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 12.0,
                "pixel_size": 2,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
                "envelope": {"start_s": 0.0, "appear_s": 0.16, "climax_s": 0.56, "sustain_s": 1.12, "dissipate_s": 1.6},
            },
            {
                "id": "steam_puffs",
                "kind": "smoke",
                "z_layer": "over",
                "count": 12,
                "radius_px": 8.0,
                "pixel_size": 2,
                "outline_px": 1,
                "rise_px_s": 14.0,
                "fade_mode": "bayer4",
                "ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
                "envelope": {"start_s": 0.0, "appear_s": 0.16, "climax_s": 0.56, "sustain_s": 1.12, "dissipate_s": 1.6},
            },
        ],
    },
    "portal_vortex": {
        "schema": VFX_SCHEMA,
        "id": "portal_vortex",
        "role": "aura_ring",
        "palette_id": "cyber_neon",
        "seed": 7009,
        "loop": True,
        "loop_period_s": 1.6,
        "fade_out_s": 0.30,
        "nodes": [
            {
                "id": "vortex_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 15.0,
                "pixel_size": 2,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "glow_k": 0.50,
                "ramp": ["#c7dbff", "#9183cf", "#7264ad", "#3d3466"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
            {
                "id": "vortex_core",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 5.0,
                "pixel_size": 1,
                "outline_px": 1,
                "fade_mode": "bayer4",
                "glow_k": 0.50,
                "ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#564a8a"],
                "envelope": {"start_s": 0.0, "appear_s": 0.2, "climax_s": 0.6, "sustain_s": 1.1, "dissipate_s": 1.6},
            },
        ],
    },
    # --- 9 One-Shot Presets (loop: false) ---
    "frost_nova": {
        "schema": VFX_SCHEMA,
        "id": "frost_nova",
        "role": "magic_burst",
        "palette_id": "endesga32",
        "seed": 8001,
        "loop": False,
        "act": {
            "windup_s": 0.05,
            "release_s": 0.12,
            "recovery_s": 0.42,
            "hits": [
                {"t_s": 0.12, "tag": "freeze_pulse", "freeze_s": 0.04, "flash_s": 0.08, "flash_color": "#c0cbdc", "kick_px": 2.5, "kick_s": 0.16},
            ],
        },
        "nodes": [
            {
                "id": "frost_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 18.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outExpo",
                "glow_k": 0.35,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"],
                "envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.28, "dissipate_s": 0.54},
            },
            {
                "id": "frost_shards",
                "kind": "burst",
                "z_layer": "over",
                "count": 14,
                "radius_px": 14.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 72.0,
                "gravity_px_s2": 10.0,
                "ease": "outExpo",
                "glow_k": 0.35,
                "ramp": ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
                "envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.30, "dissipate_s": 0.50},
            },
        ],
    },
    "melee_slash": {
        "schema": VFX_SCHEMA,
        "id": "melee_slash",
        "role": "melee_slash",
        "palette_id": "endesga32",
        "seed": 8002,
        "loop": False,
        "act": {
            "windup_s": 0.04,
            "release_s": 0.09,
            "recovery_s": 0.28,
            "hits": [
                {"t_s": 0.09, "tag": "slash_hit", "freeze_s": 0.05, "flash_s": 0.08, "flash_color": "#ffffff", "kick_px": 3.0, "kick_s": 0.14},
            ],
        },
        "nodes": [
            {
                "id": "slash_arcs",
                "kind": "arc",
                "z_layer": "over",
                "count": 6,
                "radius_px": 16.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outExpo",
                "fade_mode": "bayer4",
                "ramp": ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
                "envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.09, "sustain_s": 0.18, "dissipate_s": 0.36},
            },
            {
                "id": "slash_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 6.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ease": "outExpo",
                "fade_mode": "bayer4",
                "ramp": ["#ffffff", "#fee761", "#f77622"],
                "envelope": {"start_s": 0.02, "appear_s": 0.04, "climax_s": 0.09, "sustain_s": 0.14, "dissipate_s": 0.26},
            },
        ],
    },
    "coin_pickup": {
        "schema": VFX_SCHEMA,
        "id": "coin_pickup",
        "role": "ui_feedback",
        "palette_id": "endesga32",
        "seed": 8003,
        "loop": False,
        "nodes": [
            {
                "id": "coin_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 6.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ease": "outBounce",
                "glow_k": 0.50,
                "ramp": ["#ffffff", "#fee761", "#feae34", "#d77643"],
                "envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.10, "sustain_s": 0.20, "dissipate_s": 0.38},
            },
            {
                "id": "coin_sparkles",
                "kind": "burst",
                "z_layer": "over",
                "count": 10,
                "radius_px": 14.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 62.0,
                "gravity_px_s2": -25.0,
                "ease": "outBounce",
                "glow_k": 0.45,
                "ramp": ["#ffffff", "#fee761", "#feae34", "#d77643"],
                "envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.12, "sustain_s": 0.24, "dissipate_s": 0.44},
            },
        ],
    },
    "level_up_burst": {
        "schema": VFX_SCHEMA,
        "id": "level_up_burst",
        "role": "ui_feedback",
        "palette_id": "endesga32",
        "seed": 8004,
        "loop": False,
        "act": {
            "windup_s": 0.04,
            "release_s": 0.14,
            "recovery_s": 0.48,
            "hits": [
                {"t_s": 0.14, "tag": "chime_peak", "freeze_s": 0.03, "flash_s": 0.10, "flash_color": "#fee761", "kick_px": 2.0, "kick_s": 0.16},
            ],
        },
        "nodes": [
            {
                "id": "lvl_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 17.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outQuart",
                "glow_k": 0.55,
                "ramp": ["#ffffff", "#fee761", "#feae34", "#f77622"],
                "envelope": {"start_s": 0.0, "appear_s": 0.06, "climax_s": 0.18, "sustain_s": 0.36, "dissipate_s": 0.62},
            },
            {
                "id": "lvl_stars",
                "kind": "burst",
                "z_layer": "over",
                "count": 14,
                "radius_px": 14.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 54.0,
                "gravity_px_s2": -30.0,
                "ease": "outQuart",
                "glow_k": 0.50,
                "ramp": ["#ffffff", "#fee761", "#63c74d", "#2ce8f5"],
                "envelope": {"start_s": 0.02, "appear_s": 0.08, "climax_s": 0.22, "sustain_s": 0.40, "dissipate_s": 0.60},
            },
        ],
    },
    "laser_beam": {
        "schema": VFX_SCHEMA,
        "id": "laser_beam",
        "role": "beam_pulse",
        "palette_id": "endesga32",
        "seed": 8005,
        "loop": False,
        "act": {
            "windup_s": 0.04,
            "release_s": 0.10,
            "recovery_s": 0.30,
            "hits": [
                {"t_s": 0.10, "tag": "beam_impact", "freeze_s": 0.04, "flash_s": 0.09, "flash_color": "#f6757a", "kick_px": 3.5, "kick_s": 0.16},
            ],
        },
        "nodes": [
            {
                "id": "beam_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 8.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outExpo",
                "glow_k": 0.70,
                "ramp": ["#ffffff", "#f6757a", "#e43b44", "#a22633"],
                "envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.10, "sustain_s": 0.20, "dissipate_s": 0.36},
            },
            {
                "id": "beam_trail",
                "kind": "trail",
                "z_layer": "over",
                "count": 12,
                "radius_px": 16.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outExpo",
                "glow_k": 0.65,
                "ramp": ["#ffffff", "#f6757a", "#e43b44", "#ff0044"],
                "envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.12, "sustain_s": 0.24, "dissipate_s": 0.40},
            },
        ],
    },
    "shield_break": {
        "schema": VFX_SCHEMA,
        "id": "shield_break",
        "role": "hit_spark",
        "palette_id": "endesga32",
        "seed": 8006,
        "loop": False,
        "act": {
            "windup_s": 0.03,
            "release_s": 0.08,
            "recovery_s": 0.42,
            "hits": [
                {"t_s": 0.08, "tag": "shatter", "freeze_s": 0.06, "flash_s": 0.10, "flash_color": "#2ce8f5", "kick_px": 4.0, "kick_s": 0.18},
            ],
        },
        "nodes": [
            {
                "id": "shield_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 16.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "outQuart",
                "glow_k": 0.45,
                "ramp": ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
                "envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.10, "sustain_s": 0.24, "dissipate_s": 0.48},
            },
            {
                "id": "shield_shards",
                "kind": "debris",
                "z_layer": "over",
                "count": 12,
                "radius_px": 16.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 70.0,
                "gravity_px_s2": 95.0,
                "ease": "outQuart",
                "glow_k": 0.40,
                "ramp": ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
                "envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.30, "dissipate_s": 0.50},
            },
        ],
    },
    "blood_splat": {
        "schema": VFX_SCHEMA,
        "id": "blood_splat",
        "role": "debris_burst",
        "palette_id": "endesga32",
        "seed": 8007,
        "loop": False,
        "nodes": [
            {
                "id": "splat_drops",
                "kind": "debris",
                "z_layer": "over",
                "count": 14,
                "radius_px": 15.0,
                "pixel_size": 2,
                "outline_px": 1,
                "speed_px_s": 66.0,
                "gravity_px_s2": 120.0,
                "ease": "outQuad",
                "fade_mode": "shrink",
                "ramp": ["#f6757a", "#e43b44", "#a22633", "#733e39"],
                "envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.28, "dissipate_s": 0.48},
            },
            {
                "id": "splat_flash",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": 5.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ease": "outQuad",
                "fade_mode": "shrink",
                "ramp": ["#f6757a", "#e43b44", "#a22633"],
                "envelope": {"start_s": 0.0, "appear_s": 0.02, "climax_s": 0.06, "sustain_s": 0.12, "dissipate_s": 0.22},
            },
        ],
    },
    "chain_lightning": {
        "schema": VFX_SCHEMA,
        "id": "chain_lightning",
        "role": "magic_burst",
        "palette_id": "cyber_neon",
        "seed": 8008,
        "loop": False,
        "act": {
            "windup_s": 0.03,
            "release_s": 0.08,
            "recovery_s": 0.36,
            "hits": [
                {"t_s": 0.08, "tag": "zap_1", "freeze_s": 0.03, "flash_s": 0.06, "flash_color": "#c7dbff", "kick_px": 2.0, "kick_s": 0.12},
                {"t_s": 0.22, "tag": "zap_2", "freeze_s": 0.03, "flash_s": 0.06, "flash_color": "#94c4db", "kick_px": 2.5, "kick_s": 0.14},
            ],
        },
        "nodes": [
            {
                "id": "zap_arcs",
                "kind": "arc",
                "z_layer": "over",
                "count": 8,
                "radius_px": 17.0,
                "pixel_size": 1,
                "outline_px": 1,
                "ease": "outQuart",
                "glow_k": 0.65,
                "ramp": ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
                "envelope": {"start_s": 0.0, "appear_s": 0.03, "climax_s": 0.12, "sustain_s": 0.26, "dissipate_s": 0.44},
            },
            {
                "id": "zap_sparks",
                "kind": "burst",
                "z_layer": "over",
                "count": 10,
                "radius_px": 14.0,
                "pixel_size": 1,
                "outline_px": 1,
                "speed_px_s": 60.0,
                "gravity_px_s2": 0.0,
                "ease": "outQuart",
                "glow_k": 0.60,
                "ramp": ["#c7dbff", "#94c4db", "#7a95cc"],
                "envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.14, "sustain_s": 0.28, "dissipate_s": 0.42},
            },
        ],
    },
    "shadow_dash": {
        "schema": VFX_SCHEMA,
        "id": "shadow_dash",
        "role": "aura_ring",
        "palette_id": "cyber_neon",
        "seed": 8009,
        "loop": False,
        "nodes": [
            {
                "id": "dash_ring",
                "kind": "ring",
                "z_layer": "ground",
                "count": 1,
                "radius_px": 15.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "inBack",
                "fade_mode": "bayer4",
                "ramp": ["#9183cf", "#7264ad", "#564a8a", "#282245"],
                "envelope": {"start_s": 0.0, "appear_s": 0.04, "climax_s": 0.14, "sustain_s": 0.26, "dissipate_s": 0.42},
            },
            {
                "id": "dash_trail",
                "kind": "trail",
                "z_layer": "over",
                "count": 10,
                "radius_px": 14.0,
                "pixel_size": 2,
                "outline_px": 1,
                "ease": "inBack",
                "fade_mode": "bayer4",
                "ramp": ["#9183cf", "#7264ad", "#3d3466", "#171429"],
                "envelope": {"start_s": 0.02, "appear_s": 0.06, "climax_s": 0.16, "sustain_s": 0.28, "dissipate_s": 0.44},
            },
        ],
    },
}

ALL_VFX_PRESETS: dict[str, dict[str, Any]] = {**BUILTIN_VFX_PRESETS, **VFX_EXTENDED_PRESETS}


def get_all_preset_names() -> list[str]:
    """Return all built-in and extended `vsvfx/1` preset names (6 core + 18 extended = 24)."""
    return sorted(ALL_VFX_PRESETS.keys())


def get_vfx_preset(name: str) -> dict[str, Any]:
    """Return a deep copy of any `vsvfx/1` preset (core or extended) by name."""
    key = str(name or "").strip()
    if key not in ALL_VFX_PRESETS:
        raise KeyError(
            f"Unknown VFX preset {name!r}; expected one of {sorted(ALL_VFX_PRESETS)}"
        )
    return copy.deepcopy(ALL_VFX_PRESETS[key])


# ---------------------------------------------------------------------------
# Validation & compilation
# ---------------------------------------------------------------------------


def _resolve_extends(spec: dict[str, Any]) -> tuple[dict[str, Any] | None, str | None]:
    parent_name = spec.get("extends")
    if parent_name is None:
        return copy.deepcopy(spec), None
    if not isinstance(parent_name, str) or parent_name not in ALL_VFX_PRESETS:
        return None, (
            f"Unknown extends preset {parent_name!r}; "
            f"expected one of {sorted(ALL_VFX_PRESETS)}"
        )
    merged = copy.deepcopy(ALL_VFX_PRESETS[parent_name])
    for key, val in spec.items():
        if key == "extends":
            continue
        if key == "game_feel" and isinstance(val, dict) and isinstance(merged.get("game_feel"), dict):
            gf = dict(merged["game_feel"])
            gf.update(copy.deepcopy(val))
            merged["game_feel"] = gf
        else:
            merged[key] = copy.deepcopy(val)
    # When child specifies extends + valid ramp_preset without explicit palette_id/palette_colors,
    # clear inherited palette_id so the requested ramp_preset renders true-hue.
    raw_child_rp = spec.get("ramp_preset")
    has_child_rp = isinstance(raw_child_rp, str) and (raw_child_rp.strip().lower() in VFX_RAMPS)
    has_child_palette = ("palette_id" in spec) or ("palette_colors" in spec)
    if has_child_rp and not has_child_palette:
        merged["palette_id"] = None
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

    inherited_nodes = ("extends" in spec) and ("nodes" not in spec)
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

    # Validate root-level v1.6.8 craft fields
    loop_raw = merged.get("loop", False)
    if not isinstance(loop_raw, bool):
        errors.append("loop must be a boolean")
        loop_flag = False
    else:
        loop_flag = loop_raw

    fade_out_raw = merged.get("fade_out_s", 0.25)
    fade_out_s = 0.25
    if fade_out_raw is not None:
        if not _is_finite_number(fade_out_raw):
            errors.append("fade_out_s must be a finite number")
        else:
            fv = float(fade_out_raw)
            if fv < 0.0 or fv > MAX_FADE_OUT_S:
                fade_out_s = _clamp(fv, 0.0, MAX_FADE_OUT_S)
                degraded = True
                schema_notes.append(
                    f"Clamped fade_out_s from {fv:g} to {fade_out_s:g} (range [0, {MAX_FADE_OUT_S:g}])"
                )
            else:
                fade_out_s = fv

    root_rp_key = ""
    root_rp_raw = merged.get("ramp_preset")
    if root_rp_raw is not None:
        if not isinstance(root_rp_raw, str):
            degraded = True
            schema_notes.append(f"Unknown ramp_preset {root_rp_raw!r}; ignored")
        else:
            cand = root_rp_raw.strip().lower()
            if cand and cand in VFX_RAMPS:
                root_rp_key = cand
            elif cand:
                degraded = True
                schema_notes.append(f"Unknown ramp_preset {root_rp_raw!r}; ignored")

    root_fade_mode = "alpha"
    rfm_raw = merged.get("fade_mode")
    if rfm_raw is not None:
        if isinstance(rfm_raw, str) and rfm_raw in VFX_FADE_MODES:
            root_fade_mode = rfm_raw
        else:
            degraded = True
            schema_notes.append(f"Unknown fade_mode {rfm_raw!r}; defaulted to 'alpha'")

    root_ease = "linear"
    rease_raw = merged.get("ease")
    if rease_raw is not None:
        if isinstance(rease_raw, str) and rease_raw in VFX_EASE_MODES:
            root_ease = rease_raw
        else:
            degraded = True
            schema_notes.append(f"Unknown ease {rease_raw!r}; defaulted to 'linear'")

    root_glow_k = 0.0
    rgk_raw = merged.get("glow_k")
    if rgk_raw is not None:
        if not _is_finite_number(rgk_raw):
            errors.append("glow_k must be a finite number")
        else:
            gv = float(rgk_raw)
            if gv < 0.0 or gv > MAX_GLOW_K:
                root_glow_k = _clamp(gv, 0.0, MAX_GLOW_K)
                degraded = True
                schema_notes.append(
                    f"Clamped glow_k from {gv:g} to {root_glow_k:g} (range [0, {MAX_GLOW_K:g}])"
                )
            else:
                root_glow_k = gv

    root_flip_x = bool(merged.get("flip_x", False)) if isinstance(merged.get("flip_x", False), bool) else False
    if "flip_x" in merged and merged["flip_x"] is not None and not isinstance(merged["flip_x"], bool):
        errors.append("flip_x must be a boolean")
    root_flip_y = bool(merged.get("flip_y", False)) if isinstance(merged.get("flip_y", False), bool) else False
    if "flip_y" in merged and merged["flip_y"] is not None and not isinstance(merged["flip_y"], bool):
        errors.append("flip_y must be a boolean")

    root_angle_deg = 0.0
    rang_raw = merged.get("angle_deg")
    if rang_raw is not None:
        if not _is_finite_number(rang_raw):
            errors.append("angle_deg must be a finite number")
        else:
            root_angle_deg = float(rang_raw)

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

        # Ramp validation + 5-level extends/ramp_preset precedence + Oklab palette lock
        # (1) explicit node.ramp_preset
        # (2) explicit child node.ramp (not inherited_nodes)
        # (3) root ramp_preset (overrides inherited parent ramps, fills missing child ramp)
        # (4) inherited node.ramp
        # (5) default ["#ffffff", "#c0cbdc"]
        existing_ramp_raw = node.get("ramp")
        existing_ramp_norm: list[str] | None = None
        if existing_ramp_raw is not None:
            if not isinstance(existing_ramp_raw, list) or len(existing_ramp_raw) == 0:
                errors.append(f"{prefix}.ramp must be a non-empty list of hex colors")
                continue
            tmp_norm: list[str] = []
            bad_hex = False
            for ci, c_val in enumerate(existing_ramp_raw):
                nc = _normalize_hex_color(c_val)
                if nc is None:
                    errors.append(f"{prefix}.ramp[{ci}] invalid hex color {c_val!r}")
                    bad_hex = True
                    break
                tmp_norm.append(nc)
            if bad_hex:
                continue
            existing_ramp_norm = tmp_norm

        node_rp_key = ""
        node_rp_raw = node.get("ramp_preset")
        if node_rp_raw is not None:
            if not isinstance(node_rp_raw, str):
                degraded = True
                schema_notes.append(f"Unknown {prefix}.ramp_preset {node_rp_raw!r}; ignored")
            else:
                cand_nrp = node_rp_raw.strip().lower()
                if cand_nrp and cand_nrp in VFX_RAMPS:
                    node_rp_key = cand_nrp
                elif cand_nrp:
                    degraded = True
                    schema_notes.append(f"Unknown {prefix}.ramp_preset {node_rp_raw!r}; ignored")

        ramp_norm: list[str]
        if node_rp_key:
            src_rp = VFX_RAMPS[node_rp_key]
            target_len = (
                max(2, min(MAX_RAMP_STOPS, len(existing_ramp_norm)))
                if existing_ramp_norm is not None
                else len(src_rp)
            )
            ramp_norm = fit_ramp(src_rp, target_len)
        elif (not inherited_nodes) and (existing_ramp_norm is not None):
            ramp_norm = list(existing_ramp_norm)
        elif root_rp_key:
            src_rp = VFX_RAMPS[root_rp_key]
            target_len = (
                max(2, min(MAX_RAMP_STOPS, len(existing_ramp_norm)))
                if existing_ramp_norm is not None
                else len(src_rp)
            )
            ramp_norm = fit_ramp(src_rp, target_len)
        elif existing_ramp_norm is not None:
            ramp_norm = list(existing_ramp_norm)
        else:
            ramp_norm = ["#ffffff", "#c0cbdc"]
            warnings.append(f"{prefix}.ramp omitted; defaulted to ['#ffffff', '#c0cbdc']")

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

        # Node-level craft fields (inherit root defaults when omitted)
        n_fade_mode = root_fade_mode
        if "fade_mode" in node and node["fade_mode"] is not None:
            nfm = node["fade_mode"]
            if isinstance(nfm, str) and nfm in VFX_FADE_MODES:
                n_fade_mode = nfm
            else:
                degraded = True
                schema_notes.append(f"Unknown {prefix}.fade_mode {nfm!r}; defaulted to {root_fade_mode!r}")

        n_ease = root_ease
        if "ease" in node and node["ease"] is not None:
            ne = node["ease"]
            if isinstance(ne, str) and ne in VFX_EASE_MODES:
                n_ease = ne
            else:
                degraded = True
                schema_notes.append(f"Unknown {prefix}.ease {ne!r}; defaulted to {root_ease!r}")

        n_glow_k = root_glow_k
        if "glow_k" in node and node["glow_k"] is not None:
            ngk = node["glow_k"]
            if not _is_finite_number(ngk):
                errors.append(f"{prefix}.glow_k must be a finite number")
                continue
            gv = float(ngk)
            if gv < 0.0 or gv > MAX_GLOW_K:
                n_glow_k = _clamp(gv, 0.0, MAX_GLOW_K)
                degraded = True
                schema_notes.append(
                    f"Clamped {prefix}.glow_k from {gv:g} to {n_glow_k:g} (range [0, {MAX_GLOW_K:g}])"
                )
            else:
                n_glow_k = gv

        n_flip_x = root_flip_x
        if "flip_x" in node and node["flip_x"] is not None:
            if not isinstance(node["flip_x"], bool):
                errors.append(f"{prefix}.flip_x must be a boolean")
                continue
            n_flip_x = node["flip_x"]

        n_flip_y = root_flip_y
        if "flip_y" in node and node["flip_y"] is not None:
            if not isinstance(node["flip_y"], bool):
                errors.append(f"{prefix}.flip_y must be a boolean")
                continue
            n_flip_y = node["flip_y"]

        n_angle_deg = root_angle_deg
        if "angle_deg" in node and node["angle_deg"] is not None:
            if not _is_finite_number(node["angle_deg"]):
                errors.append(f"{prefix}.angle_deg must be a finite number")
                continue
            n_angle_deg = float(node["angle_deg"])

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
            "fade_mode": n_fade_mode,
            "glow_k": round(n_glow_k, 6),
            "ease": n_ease,
            "flip_x": n_flip_x,
            "flip_y": n_flip_y,
            "angle_deg": round(n_angle_deg, 6),
            "ramp": ramp_locked,
            "ramp_original": ramp_original,
            "envelope": envelope,
        }
        if node_rp_key:
            node_entry["ramp_preset"] = node_rp_key
        elif root_rp_key and (inherited_nodes or existing_ramp_norm is None):
            node_entry["ramp_preset"] = root_rp_key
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

    nodes_duration_s = _compute_total_duration(compiled_nodes)

    # Validate loop_period_s
    loop_period_s = 0.0
    lp_raw = merged.get("loop_period_s")
    if loop_flag:
        if lp_raw is not None:
            if not _is_finite_number(lp_raw) or float(lp_raw) <= 0.0:
                errors.append(f"loop_period_s must be a positive finite number (got {lp_raw!r})")
            else:
                lpv = float(lp_raw)
                if lpv < MIN_LOOP_PERIOD_S:
                    loop_period_s = MIN_LOOP_PERIOD_S
                    degraded = True
                    schema_notes.append(
                        f"Clamped loop_period_s from {lpv:g}s to {MIN_LOOP_PERIOD_S:g}s"
                    )
                elif lpv > MAX_DURATION_S:
                    loop_period_s = MAX_DURATION_S
                    degraded = True
                    schema_notes.append(
                        f"Clamped loop_period_s from {lpv:g}s to {MAX_DURATION_S:g}s"
                    )
                else:
                    loop_period_s = lpv
        else:
            if nodes_duration_s <= 0.0:
                errors.append("loop: true requires loop_period_s > 0 or positive node duration")
            else:
                lpv = nodes_duration_s
                if lpv < MIN_LOOP_PERIOD_S:
                    loop_period_s = MIN_LOOP_PERIOD_S
                    degraded = True
                    schema_notes.append(
                        f"Clamped loop_period_s from {lpv:g}s to {MIN_LOOP_PERIOD_S:g}s"
                    )
                elif lpv > MAX_DURATION_S:
                    loop_period_s = MAX_DURATION_S
                    degraded = True
                    schema_notes.append(
                        f"Clamped loop_period_s from {lpv:g}s to {MAX_DURATION_S:g}s"
                    )
                else:
                    loop_period_s = lpv
    elif lp_raw is not None and _is_finite_number(lp_raw) and float(lp_raw) > 0.0:
        loop_period_s = _clamp(float(lp_raw), MIN_LOOP_PERIOD_S, MAX_DURATION_S)

    # Validate act choreography (hard-rejected with loop: true)
    compiled_act: dict[str, Any] | None = None
    act_raw = merged.get("act")
    max_hit_t = 0.0
    if act_raw is not None:
        if loop_flag:
            errors.append("loop: true cannot be combined with non-null act")
        elif not isinstance(act_raw, dict):
            errors.append("act must be a dict or null")
        else:
            phase_vals: dict[str, float] = {}
            for pk in ("windup_s", "release_s", "recovery_s"):
                pv = act_raw.get(pk, 0.0)
                if not _is_finite_number(pv) or float(pv) < 0.0:
                    errors.append(f"act.{pk} must be a non-negative finite number (got {pv!r})")
                    phase_vals[pk] = 0.0
                else:
                    phase_vals[pk] = float(pv)
            if phase_vals["release_s"] < phase_vals["windup_s"]:
                errors.append(
                    f"act.release_s ({phase_vals['release_s']:g}) < act.windup_s ({phase_vals['windup_s']:g})"
                )
            if phase_vals["release_s"] + phase_vals["recovery_s"] > MAX_DURATION_S:
                errors.append(
                    f"act.release_s + act.recovery_s ({phase_vals['release_s'] + phase_vals['recovery_s']:g}s) "
                    f"exceeds max_duration_s={MAX_DURATION_S:g}s"
                )

            hits_raw = act_raw.get("hits", [])
            compiled_hits: list[dict[str, Any]] = []
            if not isinstance(hits_raw, list):
                errors.append("act.hits must be a list")
            elif len(hits_raw) > MAX_ACT_HITS:
                errors.append(f"act.hits count {len(hits_raw)} exceeds MAX_ACT_HITS={MAX_ACT_HITS}")
            else:
                for hi, h_item in enumerate(hits_raw):
                    hp = f"act.hits[{hi}]"
                    if not isinstance(h_item, dict):
                        errors.append(f"{hp} must be a dict")
                        continue
                    ht_raw = h_item.get("t_s")
                    if not _is_finite_number(ht_raw):
                        errors.append(f"{hp}.t_s must be a finite number")
                        continue
                    ht = float(ht_raw)
                    if ht < 0.0 or ht > MAX_DURATION_S:
                        errors.append(f"{hp}.t_s ({ht:g}) out of range [0, {MAX_DURATION_S:g}]")
                        continue

                    h_tag = str(h_item.get("tag") or f"hit_{hi}").strip() or f"hit_{hi}"
                    h_feel: dict[str, Any] = {
                        "freeze_s": 0.0,
                        "flash_s": 0.0,
                        "flash_color": _DEFAULT_HIT_FLASH_COLOR,
                        "kick_px": 0.0,
                        "kick_s": 0.0,
                    }
                    for fk, fmax in (
                        ("freeze_s", MAX_HITSTOP_S),
                        ("flash_s", MAX_HIT_FLASH_S),
                        ("kick_px", MAX_CAMERA_KICK_PX),
                        ("kick_s", MAX_CAMERA_KICK_S),
                    ):
                        if fk not in h_item or h_item[fk] is None:
                            continue
                        fv_raw = h_item[fk]
                        if not _is_finite_number(fv_raw):
                            errors.append(f"{hp}.{fk} must be a finite number")
                            continue
                        fv = float(fv_raw)
                        if fv < 0.0 or fv > fmax:
                            clamped_fv = _clamp(fv, 0.0, fmax)
                            h_feel[fk] = clamped_fv
                            degraded = True
                            schema_notes.append(
                                f"Clamped {hp}.{fk} from {fv:g} to {clamped_fv:g} (range [0, {fmax:g}])"
                            )
                        else:
                            h_feel[fk] = fv

                    if h_feel["kick_px"] > 0.0 and ("kick_s" not in h_item or h_item.get("kick_s") is None):
                        h_feel["kick_s"] = 0.16

                    if "flash_color" in h_item and h_item["flash_color"] is not None:
                        nc_fc = _normalize_hex_color(h_item["flash_color"])
                        if nc_fc is None:
                            errors.append(f"Invalid {hp}.flash_color {h_item['flash_color']!r}")
                        else:
                            h_feel["flash_color"] = nc_fc

                    compiled_hits.append({
                        "t_s": round(ht, 6),
                        "tag": h_tag,
                        **h_feel,
                    })
                    if ht > max_hit_t:
                        max_hit_t = ht

                # Stable sort ascending by t_s
                compiled_hits.sort(key=lambda h: h["t_s"])

            compiled_act = {
                "windup_s": round(phase_vals["windup_s"], 6),
                "release_s": round(phase_vals["release_s"], 6),
                "recovery_s": round(phase_vals["recovery_s"], 6),
                "hits": compiled_hits,
            }
            if (
                gf_raw is not None
                and compiled_hits
                and any(float(gf_out[k]) > 0.0 for k in ("hit_flash_s", "hitstop_s", "camera_kick_px"))
            ):
                warnings.append(
                    "Both root game_feel and non-empty act.hits are specified; "
                    "act.hits supersedes root game_feel at runtime"
                )
            if max_hit_t > nodes_duration_s:
                warnings.append(
                    f"act hit at {max_hit_t:g}s extends past visual duration {nodes_duration_s:g}s"
                )

    if errors:
        return _fail()

    visual_duration_s = loop_period_s if loop_flag else nodes_duration_s
    effective_duration_s = max(nodes_duration_s, max_hit_t) if compiled_act is not None else visual_duration_s
    budget = {
        "node_count": len(compiled_nodes),
        "max_nodes": MAX_NODES,
        "max_specks_per_node": MAX_SPECKS_PER_NODE,
        "total_peak_specks": peak_specks,
        "max_total_peak_specks": MAX_TOTAL_PEAK_SPECKS,
        "visual_duration_s": round(visual_duration_s, 6),
        "duration_s": round(effective_duration_s, 6),
        "total_duration_s": round(effective_duration_s, 6),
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
        "loop": loop_flag,
        "loop_period_s": round(loop_period_s, 6),
        "fade_out_s": round(fade_out_s, 6),
        "fade_mode": root_fade_mode,
        "glow_k": round(root_glow_k, 6),
        "ease": root_ease,
        "flip_x": root_flip_x,
        "flip_y": root_flip_y,
        "angle_deg": round(root_angle_deg, 6),
        "game_feel": gf_out,
        "act": compiled_act,
        "nodes": compiled_nodes,
        "budget": dict(budget),
    }
    if root_rp_key:
        compiled["ramp_preset"] = root_rp_key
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
    idx = int(math.floor(idx_f + 0.5))
    idx = max(0, min(len(ramp) - 1, idx))
    return _hex_to_rgb(ramp[idx])


def _round_half_up(x: float) -> int:
    return int(math.floor(float(x) + 0.5))


def _dilate4_mask(fg_mask: np.ndarray) -> np.ndarray:
    h, w = fg_mask.shape
    dilated = np.zeros_like(fg_mask)
    if h > 1:
        dilated[:-1, :] |= fg_mask[1:, :]
        dilated[1:, :] |= fg_mask[:-1, :]
    if w > 1:
        dilated[:, :-1] |= fg_mask[:, 1:]
        dilated[:, 1:] |= fg_mask[:, :-1]
    return dilated


def _dilate4_rgb_max(rgb: np.ndarray, mask: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    h, w = mask.shape
    out_m = mask.copy()
    out_c = np.where(mask[..., None], rgb, 0).astype(np.uint8)
    if h > 1:
        m = mask[1:, :]
        out_m[:-1, :] |= m
        out_c[:-1, :] = np.maximum(out_c[:-1, :], np.where(m[..., None], rgb[1:, :], 0))
        m = mask[:-1, :]
        out_m[1:, :] |= m
        out_c[1:, :] = np.maximum(out_c[1:, :], np.where(m[..., None], rgb[:-1, :], 0))
    if w > 1:
        m = mask[:, 1:]
        out_m[:, :-1] |= m
        out_c[:, :-1] = np.maximum(out_c[:, :-1], np.where(m[..., None], rgb[:, 1:], 0))
        m = mask[:, :-1]
        out_m[:, 1:] |= m
        out_c[:, 1:] = np.maximum(out_c[:, 1:], np.where(m[..., None], rgb[:, :-1], 0))
    return out_c, out_m


def _dilate4_alpha_max(alpha_buf: np.ndarray, mask: np.ndarray) -> np.ndarray:
    h, w = mask.shape
    out_a = np.where(mask, alpha_buf, 0.0).astype(np.float32)
    if h > 1:
        m = mask[1:, :]
        out_a[:-1, :] = np.maximum(out_a[:-1, :], np.where(m, alpha_buf[1:, :], 0.0))
        m = mask[:-1, :]
        out_a[1:, :] = np.maximum(out_a[1:, :], np.where(m, alpha_buf[:-1, :], 0.0))
    if w > 1:
        m = mask[:, 1:]
        out_a[:, :-1] = np.maximum(out_a[:, :-1], np.where(m, alpha_buf[:, 1:], 0.0))
        m = mask[:, :-1]
        out_a[:, 1:] = np.maximum(out_a[:, 1:], np.where(m, alpha_buf[:, :-1], 0.0))
    return out_a


def _set_art_alpha(
    alpha_buf: np.ndarray,
    x0: int,
    y0: int,
    w: int,
    h: int,
    val: float,
) -> None:
    ch, cw = alpha_buf.shape
    rx0 = max(0, int(x0))
    ry0 = max(0, int(y0))
    rx1 = min(cw, int(x0) + max(1, int(w)))
    ry1 = min(ch, int(y0) + max(1, int(h)))
    if rx0 < rx1 and ry0 < ry1:
        alpha_buf[ry0:ry1, rx0:rx1] = float(val)


def _bayer4_thr_grid(cell_px: int) -> np.ndarray:
    """Vectorized `(cell_px, cell_px)` float32 Bayer 4x4 threshold grid."""
    idx_arr = np.asarray(BAYER4, dtype=np.int32).reshape(4, 4)
    thr_4x4 = ((idx_arr + 0.5) / 16.0).astype(np.float32)
    ys = np.arange(cell_px, dtype=np.int32) & 3
    xs = np.arange(cell_px, dtype=np.int32) & 3
    return thr_4x4[np.ix_(ys, xs)]


def _bayer4_grid(cell_px: int, alpha: float) -> np.ndarray:
    """Vectorized `(cell_px, cell_px)` bool mask matching `bayer4_keep(x, y, alpha)`."""
    return float(alpha) > _bayer4_thr_grid(cell_px)


def _stamp_glow_halo(
    light_buf: np.ndarray,
    src_rgb: np.ndarray,
    src_mask: np.ndarray,
    glow_k: float,
    alpha: float | np.ndarray,
) -> None:
    if glow_k <= 0.0 or not src_mask.any():
        return
    if isinstance(alpha, np.ndarray):
        c1, m1 = _dilate4_rgb_max(src_rgb, src_mask)
        c2, m2 = _dilate4_rgb_max(c1, m1)
        c3, m3 = _dilate4_rgb_max(c2, m2)
        a1 = _dilate4_alpha_max(alpha, src_mask)
        a2 = _dilate4_alpha_max(a1, m1)
        a3 = _dilate4_alpha_max(a2, m2)
        ring1 = m1 & (~src_mask) & (a1 > 0.01)
        ring2 = m2 & (~m1) & (a2 > 0.01)
        ring3 = m3 & (~m2) & (a3 > 0.01)
        gk = float(glow_k)
        if ring1.any():
            s1 = (0.65 * gk * a1[ring1])[..., None]
            light_buf[ring1] += np.round(c1[ring1].astype(np.float32) * s1).astype(np.uint16)
        if ring2.any():
            s2 = (0.40 * gk * a2[ring2])[..., None]
            light_buf[ring2] += np.round(c2[ring2].astype(np.float32) * s2).astype(np.uint16)
        if ring3.any():
            s3 = (0.18 * gk * a3[ring3])[..., None]
            light_buf[ring3] += np.round(c3[ring3].astype(np.float32) * s3).astype(np.uint16)
        return
    if alpha <= 0.01:
        return
    k_eff = float(glow_k) * float(alpha)
    c1, m1 = _dilate4_rgb_max(src_rgb, src_mask)
    c2, m2 = _dilate4_rgb_max(c1, m1)
    c3, m3 = _dilate4_rgb_max(c2, m2)
    ring1 = m1 & (~src_mask)
    ring2 = m2 & (~m1)
    ring3 = m3 & (~m2)
    if ring1.any():
        light_buf[ring1] += np.round(c1[ring1].astype(np.float32) * (0.65 * k_eff)).astype(np.uint16)
    if ring2.any():
        light_buf[ring2] += np.round(c2[ring2].astype(np.float32) * (0.40 * k_eff)).astype(np.uint16)
    if ring3.any():
        light_buf[ring3] += np.round(c3[ring3].astype(np.float32) * (0.18 * k_eff)).astype(np.uint16)


def _composite_glow_on_bg(
    bg_rgb: tuple[int, int, int],
    color_rgb: np.ndarray,
    opaque_mask: np.ndarray,
    light_buf: np.ndarray,
) -> np.ndarray:
    arr = np.empty_like(color_rgb, dtype=np.uint8)
    arr[:, :] = bg_rgb
    if light_buf.any():
        arr = np.clip(arr.astype(np.uint16) + light_buf, 0, 255).astype(np.uint8)
    if opaque_mask.any():
        arr[opaque_mask] = color_rgb[opaque_mask]
    return arr


def _composite_glow_rgba(
    color_rgb: np.ndarray,
    opaque_mask: np.ndarray,
    light_buf: np.ndarray,
) -> np.ndarray:
    h, w, _ = color_rgb.shape
    rgba = np.zeros((h, w, 4), dtype=np.uint8)
    if light_buf.any():
        l_clip = np.minimum(light_buf, 255)
        l_alpha = l_clip.max(axis=-1)
        glow_only = (~opaque_mask) & (l_alpha > 0)
        if glow_only.any():
            a_vals = l_alpha[glow_only].astype(np.float32)
            l_vals = l_clip[glow_only].astype(np.float32)
            rgb_unpre = np.round(l_vals * (255.0 / a_vals[:, None]))
            rgba[glow_only, :3] = np.clip(rgb_unpre, 0, 255).astype(np.uint8)
            rgba[glow_only, 3] = l_alpha[glow_only].astype(np.uint8)
    if opaque_mask.any():
        rgba[opaque_mask, :3] = color_rgb[opaque_mask]
        rgba[opaque_mask, 3] = 255
    return rgba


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
    dilated = _dilate4_mask(fg_mask)
    outline_mask = dilated & (~fg_mask)
    out_rgb = fg_rgb.copy()
    out_rgb[outline_mask, 0] = ink_rgb[0]
    out_rgb[outline_mask, 1] = ink_rgb[1]
    out_rgb[outline_mask, 2] = ink_rgb[2]
    return out_rgb, (fg_mask | outline_mask)


def _render_frame_dual(
    compiled: dict[str, Any],
    t_s: float,
    cell_px: int,
    *,
    clamp_radius: bool = True,
    exclude_light_pulse: bool = False,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, int]:
    """Render one VFX frame into `(color_rgb, opaque_mask, light_buf_u16, active_prims)`.

    Behind-ink additive glow (`light_buf_u16`) is zeroed strictly inside `opaque_mask`
    so `#0b0f14` outlines and Oklab palette fills remain exact.
    """
    base_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
    base_mask = np.zeros((cell_px, cell_px), dtype=bool)
    light_buf = np.zeros((cell_px, cell_px, 3), dtype=np.uint16)
    cx = cell_px // 2
    cy = (cell_px // 2 + 2) if clamp_radius else (cell_px // 2)
    nodes: list[dict[str, Any]] = compiled.get("nodes", [])
    seed = int(compiled.get("seed", 0)) & 0xFFFFFFFF
    is_loop = bool(compiled.get("loop", False))
    loop_period = float(compiled.get("loop_period_s") or 0.0)
    if is_loop and loop_period <= 1e-6:
        loop_period = max(MIN_LOOP_PERIOD_S, _compute_total_duration(nodes))
    active_prims = 0

    for z_pass in ("ground", "over"):
        layer_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
        layer_mask = np.zeros((cell_px, cell_px), dtype=bool)
        outline_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
        outline_mask = np.zeros((cell_px, cell_px), dtype=bool)

        for ni, node in enumerate(nodes):
            if node.get("z_layer", _default_z_layer(node["kind"])) != z_pass:
                continue
            kind = node["kind"]
            if exclude_light_pulse and kind == "light_pulse":
                continue

            is_particle = kind in _SPECK_KINDS
            env = node["envelope"]
            start_s = float(env["start_s"])
            dissipate_s = float(env["dissipate_s"])
            node_span = max(1e-6, dissipate_s - start_s)

            if is_loop and is_particle:
                prog = 0.0
                alpha = 1.0
                scale = 1.0
                phase = vfx_cycle(t_s, loop_period)
            elif is_loop and not is_particle:
                phase = vfx_cycle(t_s, loop_period)
                s_wave = math.sin(math.tau * phase)
                c_wave = 0.5 - 0.5 * math.cos(math.tau * phase)
                if kind in ("ring", "shockwave"):
                    alpha = 0.70 + 0.30 * c_wave
                    scale = 1.0
                    prog = c_wave
                else:
                    alpha = 0.72 + 0.28 * s_wave
                    scale = 0.90 + 0.15 * s_wave
                    prog = c_wave
            else:
                ev = eval_vfx_envelope(env, t_s)
                if not ev["active"] or ev["alpha"] <= 0.01:
                    continue
                prog = float(ev["progress"])
                alpha = float(ev["alpha"])
                scale = float(ev["scale"])
                phase = 0.0

            fade_mode = str(node.get("fade_mode", "alpha"))
            glow_k = float(node.get("glow_k", 0.0))
            ease_mode = str(node.get("ease", "linear"))
            ease_prog = eval_vfx_ease(ease_mode, prog)
            flip_x = bool(node.get("flip_x", False))
            flip_y = bool(node.get("flip_y", False))
            angle_rad = math.radians(float(node.get("angle_deg", 0.0)))
            det = (-1.0 if flip_x else 1.0) * (-1.0 if flip_y else 1.0)

            ramp = node.get("ramp") or ["#ffffff"]
            radius = float(node.get("radius_px", 12.0))
            ps = max(1, int(node.get("pixel_size", 1)))
            count = int(node.get("count", 0))
            want_outline = int(node.get("outline_px", 0)) > 0
            ox_raw, oy_raw = node.get("offset_xy", (0.0, 0.0))
            ox_t, oy_t = transform_local_xy(float(ox_raw), float(oy_raw), flip_x, flip_y, angle_rad)
            ncx = cx + int(round(ox_t))
            ncy = cy + int(round(oy_t))

            color_rgb = _sample_ramp_rgb(ramp, prog)
            rng = Mulberry32((seed ^ ((ni + 1) * 0x9E3779B1)) & 0xFFFFFFFF)
            dt_local = max(0.0, t_s - start_s)

            # Node-local buffers enable pre-dither exterior outline & behind-ink glow halos.
            nd_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
            nd_mask = np.zeros((cell_px, cell_px), dtype=bool)
            use_per_pixel_alpha = is_loop and is_particle
            nd_alpha = np.zeros((cell_px, cell_px), dtype=np.float32) if use_per_pixel_alpha else None
            # Track surviving 1x1 specks separately for Bayer4 screen-door rule.
            speck1_rgb = np.zeros((cell_px, cell_px, 3), dtype=np.uint8)
            speck1_mask = np.zeros((cell_px, cell_px), dtype=bool)
            speck1_alpha = np.zeros((cell_px, cell_px), dtype=np.float32) if use_per_pixel_alpha else None
            has_speck1_bayer = False
            node_prims = 0

            if kind == "flash":
                base_r = min(radius, cell_px * 0.34) if clamp_radius else radius
                if fade_mode == "shrink":
                    r_f = base_r * scale * alpha
                    if r_f >= 0.5:
                        r = max(1, _round_half_up(r_f))
                        node_prims += _stamp_pixel_ellipse(nd_rgb, nd_mask, ncx, ncy, r, r, color_rgb, filled=True)
                        arm = r + max(2, r // 2)
                        node_prims += _put_art_rect(nd_rgb, nd_mask, ncx - arm, ncy - (ps // 2), arm * 2 + 1, ps, color_rgb)
                        node_prims += _put_art_rect(nd_rgb, nd_mask, ncx - (ps // 2), ncy - arm, ps, arm * 2 + 1, color_rgb)
                        if len(ramp) > 1:
                            core_r = max(1, r // 2)
                            _stamp_pixel_ellipse(nd_rgb, nd_mask, ncx, ncy, core_r, core_r, _hex_to_rgb(ramp[0]), filled=True)
                else:
                    r = max(1, int(round(base_r * scale * max(0.25, alpha))))
                    node_prims += _stamp_pixel_ellipse(nd_rgb, nd_mask, ncx, ncy, r, r, color_rgb, filled=True)
                    arm = r + max(2, r // 2)
                    node_prims += _put_art_rect(nd_rgb, nd_mask, ncx - arm, ncy - (ps // 2), arm * 2 + 1, ps, color_rgb)
                    node_prims += _put_art_rect(nd_rgb, nd_mask, ncx - (ps // 2), ncy - arm, ps, arm * 2 + 1, color_rgb)
                    if len(ramp) > 1:
                        core_r = max(1, r // 2)
                        _stamp_pixel_ellipse(nd_rgb, nd_mask, ncx, ncy, core_r, core_r, _hex_to_rgb(ramp[0]), filled=True)
            elif kind in ("ring", "shockwave"):
                max_r = min(radius, cell_px * 0.44) if clamp_radius else radius
                if is_loop:
                    cur_r = max(2, int(round(max_r * (0.75 + 0.25 * prog))))
                else:
                    cur_r = max(2, int(round(max_r * max(0.05, 0.20 + 0.80 * ease_prog))))
                ry = max(1, int(round(cur_r * 0.55)))
                thick = max(1, ps + (1 if kind == "shockwave" and prog < 0.5 else 0))
                if fade_mode == "shrink":
                    thick_f = thick * alpha
                    if thick_f < 0.5:
                        thick = 0
                    else:
                        thick = max(1, _round_half_up(thick_f))
                if thick > 0:
                    dither = 2 if (fade_mode == "alpha" and alpha < 0.4) else 1
                    node_prims += _stamp_pixel_ellipse(
                        nd_rgb, nd_mask, ncx, ncy + (4 if clamp_radius else 0), cur_r, ry, color_rgb,
                        thickness=thick, filled=False, dither_step=dither,
                    )
            elif kind == "decal_scorch":
                max_r = min(radius, cell_px * 0.34) if clamp_radius else radius
                cur_r = max(2, int(round(max_r * (0.55 + 0.45 * min(1.0, prog * 4.0)))))
                ry = max(1, int(round(cur_r * 0.52)))
                if fade_mode == "shrink":
                    r_f = cur_r * alpha
                    if r_f < 0.5:
                        cur_r = 0
                    else:
                        cur_r = max(1, _round_half_up(r_f))
                        ry = max(1, _round_half_up(ry * alpha))
                if cur_r > 0:
                    dither = 2 if (fade_mode == "alpha" and alpha < 0.45) else 1
                    node_prims += _stamp_pixel_ellipse(
                        nd_rgb, nd_mask, ncx, ncy + (4 if clamp_radius else 0), cur_r, ry, color_rgb,
                        filled=True, dither_step=dither,
                    )
            elif kind == "light_pulse":
                max_r = min(radius * 0.55, cell_px * 0.44) if clamp_radius else radius * 0.55
                cur_r = max(2, int(round(max_r * (0.5 + 0.5 * scale))))
                node_prims += _stamp_pixel_ellipse(
                    nd_rgb, nd_mask, ncx, ncy, cur_r, cur_r, color_rgb,
                    filled=True, dither_step=3 if alpha > 0.5 else 4,
                )
            elif kind == "arc":
                n_arcs = max(1, count)
                segs = 4
                for pi in range(n_arcs):
                    raw_ang = rng.range_float(0.0, math.tau)
                    col_r = rng.next_float()
                    u_p = rng.next_float() if is_loop else 0.0
                    if is_loop:
                        phase_off = (pi + u_p) / float(max(1, n_arcs))
                        p_phase = vfx_cycle(t_s / loop_period + phase_off, 1.0)
                        ev_p = eval_vfx_envelope(env, start_s + p_phase * node_span)
                        p_alpha = float(ev_p["alpha"])
                        p_prog = p_phase
                        p_ease = eval_vfx_ease(ease_mode, p_prog)
                    else:
                        p_alpha = alpha
                        p_prog = prog
                        p_ease = ease_prog
                    ang = transform_local_angle(raw_ang, flip_x, flip_y, angle_rad)
                    base_len = min(radius, cell_px * 0.40) if clamp_radius else radius
                    seg_len = max(2.0, base_len * max(0.05, 0.35 + 0.65 * p_ease))
                    c_arc = _sample_ramp_rgb(ramp, col_r * 0.6 + p_prog * 0.4)
                    for si in range(segs):
                        f0 = si / float(segs)
                        jitter = rng.range_float(-2.5, 2.5) * det
                        if is_loop and p_alpha <= 0.01:
                            continue
                        px = ncx + int(round(math.cos(ang) * seg_len * f0 - math.sin(ang) * jitter))
                        py = ncy + int(round(math.sin(ang) * seg_len * f0 + math.cos(ang) * jitter))
                        sz = ps
                        if fade_mode == "shrink":
                            if sz * p_alpha < 0.5:
                                continue
                            sz = max(1, _round_half_up(sz * p_alpha))
                        elif fade_mode == "bayer4" and sz == 1:
                            if not bayer4_keep(pi & 3, (pi >> 2) & 3, p_alpha):
                                continue
                            node_prims += _put_art_rect(speck1_rgb, speck1_mask, px, py, 1, 1, c_arc)
                            if speck1_alpha is not None:
                                _set_art_alpha(speck1_alpha, px, py, 1, 1, p_alpha)
                            has_speck1_bayer = True
                            continue
                        node_prims += _put_art_rect(nd_rgb, nd_mask, px, py, sz, sz, c_arc)
                        if nd_alpha is not None:
                            _set_art_alpha(nd_alpha, px, py, sz, sz, p_alpha)
            else:
                # burst, smoke, debris, trail
                n_pts = max(0, count)
                speed = float(node.get("speed_px_s", 55.0)) * 0.35
                grav = float(node.get("gravity_px_s2", 40.0 if kind == "debris" else 0.0)) * 0.25
                rise = float(node.get("rise_px_s", 22.0 if kind == "smoke" else 0.0)) * 0.45
                for pi in range(n_pts):
                    raw_ang = rng.range_float(0.0, math.tau)
                    spd = speed * rng.range_float(0.35, 1.15)
                    col_r = rng.next_float()
                    rad0_raw = rng.range_float(0.0, min(radius * 0.45, 9.0) if clamp_radius else radius * 0.45) if kind == "smoke" else 0.0
                    rise_jit = rng.range_float(0.6, 1.2) if kind == "smoke" else 1.0
                    u_p = rng.next_float() if is_loop else 0.0
                    cull_u = rng.next_float() if (is_loop and fade_mode == "alpha") else -1.0
                    if is_loop:
                        phase_off = (pi + u_p) / float(max(1, n_pts))
                        p_phase = vfx_cycle(t_s / loop_period + phase_off, 1.0)
                        ev_p = eval_vfx_envelope(env, start_s + p_phase * node_span)
                        p_alpha = float(ev_p["alpha"])
                        p_scale = float(ev_p["scale"])
                        p_prog = p_phase
                        p_ease = eval_vfx_ease(ease_mode, p_prog)
                        dt_p = p_phase * node_span
                        if p_alpha <= 0.01:
                            continue
                    else:
                        p_alpha = alpha
                        p_scale = scale
                        p_prog = prog
                        p_ease = ease_prog
                        dt_p = dt_local
                    dt_travel = p_ease * node_span
                    ang = transform_local_angle(raw_ang, flip_x, flip_y, angle_rad)
                    col_u = _clamp(p_prog * 0.8 + col_r * 0.25, 0.0, 1.0)
                    c_pt = _sample_ramp_rgb(ramp, col_u)
                    if kind == "smoke":
                        noise_dx = vfx_loop_noise(float(pi), float(ni), p_phase, seed + pi) * 1.5 if is_loop else 0.0
                        px = ncx + int(round(math.cos(ang) * (rad0_raw + max(0.0, p_ease) * 5.0) + noise_dx))
                        py = ncy + int(round(math.sin(ang) * (rad0_raw * 0.5) - dt_p * rise * rise_jit))
                        sz = max(1, int(round(ps * (0.7 + 0.7 * p_scale))))
                    elif kind == "trail":
                        max_tr = min(radius, 18.0) if clamp_radius else radius
                        dx = math.cos(ang) * max_tr * p_ease
                        dy = math.sin(ang) * max_tr * p_ease
                        px = ncx + int(round(dx))
                        py = ncy + int(round(dy))
                        sz = ps
                    else:
                        px = ncx + int(round(math.cos(ang) * spd * dt_travel))
                        py = ncy + int(round(math.sin(ang) * spd * dt_travel + 0.5 * grav * dt_p * dt_p))
                        sz = max(1, ps)

                    if is_loop:
                        if fade_mode == "alpha" and p_alpha < 0.30 and cull_u > p_alpha * 2.5:
                            continue
                    elif fade_mode == "alpha" and p_alpha < 0.30 and rng.next_float() > p_alpha * 2.5:
                        continue
                    if fade_mode == "shrink":
                        if sz * p_alpha < 0.5:
                            continue
                        sz = max(1, _round_half_up(sz * p_alpha))
                    elif fade_mode == "bayer4" and sz == 1:
                        if not bayer4_keep(pi & 3, (pi >> 2) & 3, p_alpha):
                            continue
                        node_prims += _put_art_rect(speck1_rgb, speck1_mask, px - sz // 2, py - sz // 2, 1, 1, c_pt)
                        if speck1_alpha is not None:
                            _set_art_alpha(speck1_alpha, px - sz // 2, py - sz // 2, 1, 1, p_alpha)
                        has_speck1_bayer = True
                        continue
                    node_prims += _put_art_rect(nd_rgb, nd_mask, px - sz // 2, py - sz // 2, sz, sz, c_pt)
                    if nd_alpha is not None:
                        _set_art_alpha(nd_alpha, px - sz // 2, py - sz // 2, sz, sz, p_alpha)

            active_prims += node_prims

            # Apply pre-dither exterior outline & Bayer4 screen-door gating
            if fade_mode == "bayer4":
                if nd_mask.any():
                    if nd_alpha is not None:
                        thr_grid = _bayer4_thr_grid(cell_px)
                        if want_outline:
                            nd_ext = _dilate4_mask(nd_mask) & (~nd_mask)
                            ext_alpha = _dilate4_alpha_max(nd_alpha, nd_mask)
                            kept_out = nd_ext & (ext_alpha > thr_grid)
                            if kept_out.any():
                                layer_rgb[kept_out] = _DEFAULT_INK_OUTLINE_RGB
                                layer_mask |= kept_out
                        kept_fill = nd_mask & (nd_alpha > thr_grid)
                        if kept_fill.any():
                            layer_rgb[kept_fill] = nd_rgb[kept_fill]
                            layer_mask |= kept_fill
                            if glow_k > 0.0:
                                _stamp_glow_halo(light_buf, nd_rgb, kept_fill, glow_k, nd_alpha)
                    else:
                        b_grid = _bayer4_grid(cell_px, alpha)
                        if want_outline:
                            nd_ext = _dilate4_mask(nd_mask) & (~nd_mask)
                            kept_out = nd_ext & b_grid
                            if kept_out.any():
                                layer_rgb[kept_out] = _DEFAULT_INK_OUTLINE_RGB
                                layer_mask |= kept_out
                        kept_fill = nd_mask & b_grid
                        if kept_fill.any():
                            layer_rgb[kept_fill] = nd_rgb[kept_fill]
                            layer_mask |= kept_fill
                            if glow_k > 0.0:
                                _stamp_glow_halo(light_buf, nd_rgb, kept_fill, glow_k, alpha)
                if has_speck1_bayer and speck1_mask.any():
                    if want_outline:
                        sp_ext = _dilate4_mask(speck1_mask) & (~speck1_mask)
                        if sp_ext.any():
                            layer_rgb[sp_ext] = _DEFAULT_INK_OUTLINE_RGB
                            layer_mask |= sp_ext
                    layer_rgb[speck1_mask] = speck1_rgb[speck1_mask]
                    layer_mask |= speck1_mask
                    if glow_k > 0.0:
                        _stamp_glow_halo(
                            light_buf,
                            speck1_rgb,
                            speck1_mask,
                            glow_k,
                            speck1_alpha if speck1_alpha is not None else alpha,
                        )
            else:
                dst_rgb = outline_rgb if want_outline else layer_rgb
                dst_mask = outline_mask if want_outline else layer_mask
                if nd_mask.any():
                    dst_rgb[nd_mask] = nd_rgb[nd_mask]
                    dst_mask |= nd_mask
                    if glow_k > 0.0:
                        _stamp_glow_halo(
                            light_buf,
                            nd_rgb,
                            nd_mask,
                            glow_k,
                            nd_alpha if nd_alpha is not None else alpha,
                        )

        # Composite un-outlined then outlined onto base
        if layer_mask.any():
            base_rgb[layer_mask] = layer_rgb[layer_mask]
            base_mask |= layer_mask
        if outline_mask.any():
            inked_rgb, inked_mask = _apply_1px_outline(outline_rgb, outline_mask, _DEFAULT_INK_OUTLINE_RGB)
            base_rgb[inked_mask] = inked_rgb[inked_mask]
            base_mask |= inked_mask

    # Zero additive glow strictly behind opaque pixels (keeps #0b0f14 ink & Oklab fills exact)
    if base_mask.any() and light_buf.any():
        light_buf[base_mask] = 0

    return base_rgb, base_mask, light_buf, active_prims


def _render_frame_art(
    compiled: dict[str, Any],
    t_s: float,
    cell_px: int,
    *,
    clamp_radius: bool = True,
    exclude_light_pulse: bool = False,
) -> tuple[np.ndarray, np.ndarray, int]:
    """Render one integer art-pixel VFX frame `(cell_px, cell_px)` -> `(rgb, mask, prims)`."""
    rgb, mask, _light, prims = _render_frame_dual(
        compiled, t_s, cell_px, clamp_radius=clamp_radius, exclude_light_pulse=exclude_light_pulse
    )
    return rgb, mask, prims


def _render_frame_rgba(
    compiled: dict[str, Any],
    t_s: float,
    cell_px: int,
    *,
    clamp_radius: bool = False,
    exclude_light_pulse: bool = False,
) -> tuple[np.ndarray, int]:
    """Render one transparent unpremultiplied straight-alpha RGBA VFX frame."""
    rgb, mask, light, prims = _render_frame_dual(
        compiled, t_s, cell_px, clamp_radius=clamp_radius, exclude_light_pulse=exclude_light_pulse
    )
    return _composite_glow_rgba(rgb, mask, light), prims


def audit_vfx_visual_qa(
    compiled: dict[str, Any],
    *,
    cell_px: int = 64,
    sample_frames: int = 8,
) -> dict[str, Any]:
    """Run automated visual QA on a compiled `vsvfx/1` tree at `cell_px` (default 64, unclamped).

    Checks:
      - `clip_ok`: zero silhouette pixels touch frame border across `sample_frames` (excludes `light_pulse`).
      - `climax_nonempty_ok`: peak foreground pixel count > 0.
      - `end_empty_ok` (one-shots only; `None` for loops): `fg(full, dur) == 0` AND no hard-cut tail
        at `0.98 * duration_s` or non-scorch `0.98 * visual_dur`.
      - `loop_seam_ok` & `loop_seam_ratio` (loops only): `fg(0) > 0`, exact periodicity
        `diff(0, period) == 0`, and `diff(period - 0.005, 0) / max(1, union) <= 0.08`.
    """
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    cell_i = max(16, int(cell_px))
    n_samples = max(2, int(sample_frames))
    nodes: list[dict[str, Any]] = compiled.get("nodes", [])
    budget = compiled.get("budget") or {}
    is_loop = bool(compiled.get("loop", False))
    nodes_dur = _compute_total_duration(nodes)
    visual_dur = (
        float(compiled.get("loop_period_s") or nodes_dur)
        if is_loop
        else float(budget.get("visual_duration_s", nodes_dur))
    )
    full_dur = float(budget.get("duration_s", nodes_dur))

    edge_touch_frames = 0
    peak_fg_px = 0
    for i in range(n_samples):
        ts = (i / float(n_samples)) * visual_dur
        _, mask, _ = _render_frame_art(
            compiled, ts, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        fg_cnt = int(mask.sum())
        if fg_cnt > peak_fg_px:
            peak_fg_px = fg_cnt
        if mask[0, :].any() or mask[-1, :].any() or mask[:, 0].any() or mask[:, -1].any():
            edge_touch_frames += 1

    clip_ok = edge_touch_frames == 0
    climax_nonempty_ok = peak_fg_px > 0

    end_empty_ok: bool | None = None
    hard_cut_tail = False
    loop_seam_ok: bool | None = None
    loop_seam_ratio = 0.0

    if is_loop:
        rgb0, m0, _ = _render_frame_art(
            compiled, 0.0, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        rgbp, mp, _ = _render_frame_art(
            compiled, visual_dur, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        t_pre = max(0.0, visual_dur - 0.005)
        rgb_pre, m_pre, _ = _render_frame_art(
            compiled, t_pre, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        fg0 = int(m0.sum())
        period_diff = int(((m0 != mp) | (m0 & mp & np.any(rgb0 != rgbp, axis=-1))).sum())
        union_pre = int((m0 | m_pre).sum())
        diff_pre = int(((m0 != m_pre) | (m0 & m_pre & np.any(rgb0 != rgb_pre, axis=-1))).sum())
        loop_seam_ratio = float(diff_pre) / float(max(1, union_pre))
        loop_seam_ok = (fg0 > 0) and (period_diff == 0) and (loop_seam_ratio <= 0.08)
    else:
        _, m_end, _ = _render_frame_art(
            compiled, full_dur, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        fg_end = int(m_end.sum())
        _, m_tail_full, _ = _render_frame_art(
            compiled, 0.98 * full_dur, cell_i, clamp_radius=False, exclude_light_pulse=True
        )
        fg_tail_full = int(m_tail_full.sum())
        ns_nodes = [n for n in nodes if n.get("kind") != "decal_scorch"]
        if ns_nodes:
            ns_compiled = dict(compiled, nodes=ns_nodes)
            ns_dur = _compute_total_duration(ns_nodes)
            _, m_tail_ns, _ = _render_frame_art(
                ns_compiled, 0.98 * ns_dur, cell_i, clamp_radius=False, exclude_light_pulse=True
            )
            fg_tail_ns = int(m_tail_ns.sum())
        else:
            fg_tail_ns = 0
        thresh = max(4.0, 0.15 * float(peak_fg_px))
        hard_cut_tail = (float(fg_tail_full) > thresh) or (float(fg_tail_ns) > thresh)
        end_empty_ok = (fg_end == 0) and (not hard_cut_tail)

    ok = (
        clip_ok
        and climax_nonempty_ok
        and (end_empty_ok is not False)
        and (loop_seam_ok is not False)
    )
    return {
        "ok": ok,
        "cell_px": cell_i,
        "sample_frames": n_samples,
        "clip_ok": clip_ok,
        "edge_touch_frames": edge_touch_frames,
        "climax_nonempty_ok": climax_nonempty_ok,
        "peak_fg_px": peak_fg_px,
        "end_empty_ok": end_empty_ok,
        "hard_cut_tail": hard_cut_tail,
        "loop_seam_ok": loop_seam_ok,
        "loop_seam_ratio": round(loop_seam_ratio, 6),
    }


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
    *,
    num_frames: int = 4,
    cell_px: int = 48,
) -> dict[str, Any]:
    """Render a crisp keyframe contact strip (default 4-frame v1.6.7 layout, or 5..16 multi-frame grid).

    Draws 1x and 4x NEAREST previews on dark (and mid for 4-frame layout) backgrounds with integer
    art-pixel rects and 1px dark outlines, saving atomically to `out_path`.
    """
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)

    cell_i = max(16, int(cell_px))
    n_frames = max(4, min(16, int(num_frames)))
    scale_4x = 4
    big_px = cell_i * scale_4x
    pad = 8
    header_h = 24
    row_1x_h = cell_i + 12
    peak_active_primitives = 0

    if n_frames == 4:
        labels = ("appearance", "climax", "sustain", "dissipation")
        milestones_s = _compute_contact_milestones(compiled)
        sheet_w = pad + 4 * (big_px + pad)
        sheet_h = header_h + pad + row_1x_h + pad + big_px + pad + big_px + pad

        canvas = Image.new("RGB", (sheet_w, sheet_h), (14, 17, 24))
        draw = ImageDraw.Draw(canvas)
        try:
            for col, (label, ts) in enumerate(zip(labels, milestones_s)):
                col_x = pad + col * (big_px + pad)
                draw.text((col_x + 4, 6), f"{label} {ts:.2f}s", fill=(224, 232, 242))

                fg_rgb, fg_mask, light_buf, prims = _render_frame_dual(
                    compiled, ts, cell_i, clamp_radius=True
                )
                if prims > peak_active_primitives:
                    peak_active_primitives = prims

                arr_dark = _composite_glow_on_bg(_DARK_BG_RGB, fg_rgb, fg_mask, light_buf)
                arr_mid = _composite_glow_on_bg(_MID_BG_RGB, fg_rgb, fg_mask, light_buf)

                im_dark_1x = Image.fromarray(arr_dark, mode="RGB")
                im_mid_1x = Image.fromarray(arr_mid, mode="RGB")
                im_dark_4x = im_dark_1x.resize((big_px, big_px), resample=Image.Resampling.NEAREST)
                im_mid_4x = im_mid_1x.resize((big_px, big_px), resample=Image.Resampling.NEAREST)

                y_1x = header_h + pad
                y_dark_4x = y_1x + row_1x_h + pad
                y_mid_4x = y_dark_4x + big_px + pad

                try:
                    x1_dark = col_x + (big_px - (cell_i * 2 + 12)) // 2
                    x1_mid = x1_dark + cell_i + 12
                    canvas.paste(im_dark_1x, (x1_dark, y_1x + 4))
                    canvas.paste(im_mid_1x, (x1_mid, y_1x + 4))
                    draw.rectangle([x1_dark - 1, y_1x + 3, x1_dark + cell_i, y_1x + 4 + cell_i], outline=(58, 68, 86))
                    draw.rectangle([x1_mid - 1, y_1x + 3, x1_mid + cell_i, y_1x + 4 + cell_i], outline=(58, 68, 86))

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
    else:
        is_loop = bool(compiled.get("loop", False))
        nodes_dur = _compute_total_duration(compiled.get("nodes") or [])
        vis_dur = (
            float(compiled.get("loop_period_s") or nodes_dur)
            if is_loop
            else float((compiled.get("budget") or {}).get("visual_duration_s", nodes_dur))
        )
        milestones_s = [
            round((i / float(n_frames) if is_loop else i / float(max(1, n_frames - 1))) * vis_dur, 4)
            for i in range(n_frames)
        ]
        cols = min(4, n_frames)
        rows = int(math.ceil(n_frames / float(cols)))
        tile_h = header_h + row_1x_h + pad + big_px
        sheet_w = pad + cols * (big_px + pad)
        sheet_h = pad + rows * (tile_h + pad)
        canvas = Image.new("RGB", (sheet_w, sheet_h), (14, 17, 24))
        draw = ImageDraw.Draw(canvas)
        try:
            for idx, ts in enumerate(milestones_s):
                r_i = idx // cols
                c_i = idx % cols
                col_x = pad + c_i * (big_px + pad)
                row_y = pad + r_i * (tile_h + pad)
                draw.text((col_x + 4, row_y + 6), f"f{idx} {ts:.2f}s", fill=(224, 232, 242))

                fg_rgb, fg_mask, light_buf, prims = _render_frame_dual(
                    compiled, ts, cell_i, clamp_radius=True
                )
                if prims > peak_active_primitives:
                    peak_active_primitives = prims

                arr_dark = _composite_glow_on_bg(_DARK_BG_RGB, fg_rgb, fg_mask, light_buf)
                im_1x = Image.fromarray(arr_dark, mode="RGB")
                im_4x = im_1x.resize((big_px, big_px), resample=Image.Resampling.NEAREST)
                try:
                    y_1x = row_y + header_h
                    x_1x = col_x + (big_px - cell_i) // 2
                    y_4x = y_1x + row_1x_h + pad
                    canvas.paste(im_1x, (x_1x, y_1x + 4))
                    draw.rectangle([x_1x - 1, y_1x + 3, x_1x + cell_i, y_1x + 4 + cell_i], outline=(58, 68, 86))
                    canvas.paste(im_4x, (col_x, y_4x))
                    draw.rectangle([col_x - 1, y_4x - 1, col_x + big_px, y_4x + big_px], outline=(58, 68, 86))
                finally:
                    im_1x.close()
                    im_4x.close()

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


def render_vfx_gif(
    compiled: dict[str, Any],
    out_path: str | Path,
    *,
    fps: int = 12,
    cell_px: int = 48,
    scale: int = 4,
    bg_rgb: tuple[int, int, int] = _DARK_BG_RGB,
) -> dict[str, Any]:
    """Render a crisp animated pure-Pillow GIF preview (zero `ffmpeg`, zero `ResourceWarning`).

    Composites behind-ink glow onto opaque `bg_rgb`, quantizes each 1x frame with
    `FASTOCTREE` + `Dither.NONE` BEFORE `scale`x `NEAREST` upscale, and saves atomically.
    """
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    fps_i = max(1, min(60, int(fps)))
    cell_i = max(16, min(256, int(cell_px)))
    scale_i = max(1, min(8, int(scale)))
    is_loop = bool(compiled.get("loop", False))
    nodes_dur = _compute_total_duration(compiled.get("nodes") or [])
    vis_dur = (
        float(compiled.get("loop_period_s") or nodes_dur)
        if is_loop
        else float((compiled.get("budget") or {}).get("visual_duration_s", nodes_dur))
    )
    requested = max(8, min(64, int(round(max(0.05, vis_dur) * fps_i))))
    frame_dur_ms = max(20, int(round(1000.0 / fps_i)))
    out_wh = (cell_i * scale_i, cell_i * scale_i)

    frames: list[Image.Image] = []
    try:
        for i in range(requested):
            ts = (
                (i / float(requested)) * vis_dur
                if is_loop
                else (i / float(max(1, requested - 1))) * vis_dur
            )
            fg_rgb, fg_mask, light_buf, _ = _render_frame_dual(
                compiled, ts, cell_i, clamp_radius=True
            )
            arr_bg = _composite_glow_on_bg(bg_rgb, fg_rgb, fg_mask, light_buf)
            im_1x = Image.fromarray(arr_bg, mode="RGB")
            im_q: Image.Image | None = None
            try:
                im_q = im_1x.quantize(
                    colors=256,
                    method=Image.Quantize.FASTOCTREE,
                    dither=Image.Dither.NONE,
                )
                im_scaled = (
                    im_q.resize(out_wh, resample=Image.Resampling.NEAREST)
                    if scale_i > 1
                    else im_q.copy()
                )
                frames.append(im_scaled)
            finally:
                if im_q is not None:
                    im_q.close()
                im_1x.close()

        fd, tmp_name = tempfile.mkstemp(prefix=".vfx_gif_", suffix=".gif", dir=str(out.parent))
        os.close(fd)
        try:
            frames[0].save(
                tmp_name,
                format="GIF",
                save_all=True,
                append_images=frames[1:],
                duration=frame_dur_ms,
                loop=0,
                disposal=2,
            )
            os.replace(tmp_name, out)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
    finally:
        for fr in frames:
            fr.close()

    return {
        "gif_path": str(out),
        "requested_frames": requested,
        "saved_frames": len(frames),
        "size_wh": [out_wh[0], out_wh[1]],
    }


def render_vfx_apng(
    compiled: dict[str, Any],
    out_path: str | Path,
    *,
    fps: int = 12,
    cell_px: int = 64,
    scale: int = 2,
) -> dict[str, Any]:
    """Render a lossless 8-bit straight-alpha RGBA APNG preview (pure Pillow, zero ffmpeg)."""
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    fps_i = max(1, min(60, int(fps)))
    cell_i = max(16, min(256, int(cell_px)))
    scale_i = max(1, min(8, int(scale)))
    is_loop = bool(compiled.get("loop", False))
    nodes_dur = _compute_total_duration(compiled.get("nodes") or [])
    vis_dur = (
        float(compiled.get("loop_period_s") or nodes_dur)
        if is_loop
        else float((compiled.get("budget") or {}).get("visual_duration_s", nodes_dur))
    )
    requested = max(4, min(64, int(round(max(0.05, vis_dur) * fps_i))))
    frame_dur_ms = max(16, int(round(1000.0 / fps_i)))
    out_wh = (cell_i * scale_i, cell_i * scale_i)

    frames: list[Image.Image] = []
    try:
        for i in range(requested):
            ts = (
                (i / float(requested)) * vis_dur
                if is_loop
                else (i / float(max(1, requested - 1))) * vis_dur
            )
            rgba, _ = _render_frame_rgba(compiled, ts, cell_i, clamp_radius=False)
            im_1x = Image.fromarray(rgba, mode="RGBA")
            try:
                im_scaled = (
                    im_1x.resize(out_wh, resample=Image.Resampling.NEAREST)
                    if scale_i > 1
                    else im_1x.copy()
                )
                frames.append(im_scaled)
            finally:
                im_1x.close()

        fd, tmp_name = tempfile.mkstemp(prefix=".vfx_apng_", suffix=".png", dir=str(out.parent))
        os.close(fd)
        try:
            frames[0].save(
                tmp_name,
                format="PNG",
                save_all=True,
                append_images=frames[1:],
                duration=frame_dur_ms,
                loop=0,
                disposal=2,
                blend=0,
            )
            os.replace(tmp_name, out)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
    finally:
        for fr in frames:
            fr.close()

    return {
        "apng_path": str(out),
        "requested_frames": requested,
        "saved_frames": len(frames),
        "size_wh": [out_wh[0], out_wh[1]],
    }


def export_vfx_spritesheet(
    compiled: dict[str, Any],
    out_dir: str | Path,
    *,
    asset_id: str | None = None,
    fps: int = 12,
    cell_px: int = 64,
    num_frames: int = 0,
    emit_aseprite_json: bool = True,
    emit_apng: bool = False,
) -> dict[str, Any]:
    """Export a compiled `vsvfx/1` tree to a transparent straight-alpha RGBA spritesheet.

    Emits `<aid>_sheet.png`, `<aid>_sheet.json` (compatible with
    `SpriteStack2D.load_spritesheet_as_spriteframes()`), and optionally `<aid>_aseprite.json`
    containing `meta.act`.
    """
    if not isinstance(compiled, dict) or not isinstance(compiled.get("nodes"), list):
        raise ValueError("compiled must be a compiled vsvfx/1 dict with a nodes list")

    import json

    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)
    aid_raw = str(asset_id or compiled.get("id") or "vfx").strip()
    aid = re.sub(r"[^a-zA-Z0-9_-]+", "_", aid_raw).strip("_-") or "vfx"
    is_loop = bool(compiled.get("loop", False))
    nodes_dur = _compute_total_duration(compiled.get("nodes") or [])
    vis_dur = (
        float(compiled.get("loop_period_s") or nodes_dur)
        if is_loop
        else float((compiled.get("budget") or {}).get("visual_duration_s", nodes_dur))
    )
    fps_i = max(1, min(60, int(fps)))
    cell_i = max(16, min(256, int(cell_px)))
    n_frames = (
        max(1, min(64, int(num_frames)))
        if int(num_frames) > 0
        else max(4, min(64, int(round(max(0.05, vis_dur) * fps_i))))
    )
    cols = min(8, n_frames)
    rows = int(math.ceil(n_frames / float(cols)))
    sheet_w = cols * cell_i
    sheet_h = rows * cell_i
    frame_dur_ms = max(16, int(round(1000.0 / fps_i)))

    sheet_filename = f"{aid}_sheet.png"
    sheet_file = out_path / sheet_filename
    anim_frames: list[dict[str, Any]] = []
    ase_frames: dict[str, Any] = {}

    sheet = Image.new("RGBA", (sheet_w, sheet_h), (0, 0, 0, 0))
    try:
        for i in range(n_frames):
            ts = (
                (i / float(n_frames)) * vis_dur
                if is_loop
                else (i / float(max(1, n_frames - 1))) * vis_dur
            )
            rgba, _ = _render_frame_rgba(compiled, ts, cell_i, clamp_radius=False)
            fx = (i % cols) * cell_i
            fy = (i // cols) * cell_i
            im_f = Image.fromarray(rgba, mode="RGBA")
            try:
                sheet.paste(im_f, (fx, fy))
            finally:
                im_f.close()
            anim_frames.append({"x": fx, "y": fy, "w": cell_i, "h": cell_i, "duration_ms": frame_dur_ms})
            ase_frames[f"{aid}_{i:03d}.png"] = {
                "frame": {"x": fx, "y": fy, "w": cell_i, "h": cell_i},
                "rotated": False,
                "trimmed": False,
                "spriteSourceSize": {"x": 0, "y": 0, "w": cell_i, "h": cell_i},
                "sourceSize": {"w": cell_i, "h": cell_i},
                "duration": frame_dur_ms,
            }

        fd, tmp_name = tempfile.mkstemp(prefix=".vfx_sheet_", suffix=".png", dir=str(out_path))
        os.close(fd)
        try:
            sheet.save(tmp_name, format="PNG")
            os.replace(tmp_name, sheet_file)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
    finally:
        sheet.close()

    qa = audit_vfx_visual_qa(compiled, cell_px=cell_i)
    ase_filename: str | None = None
    if emit_aseprite_json:
        ase_filename = f"{aid}_aseprite.json"
        ase_payload: dict[str, Any] = {
            "frames": ase_frames,
            "meta": {
                "app": "VoxelStack Studio",
                "version": VFX_SCHEMA,
                "image": sheet_filename,
                "format": "RGBA8888",
                "size": {"w": sheet_w, "h": sheet_h},
                "scale": "1",
                "act": compiled.get("act"),
                "frameTags": [
                    {
                        "name": "default",
                        "from": 0,
                        "to": n_frames - 1,
                        "direction": "forward",
                    }
                ],
            },
        }
        (out_path / ase_filename).write_text(
            json.dumps(ase_payload, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )

    sheet_meta: dict[str, Any] = {
        "schema": VFX_SCHEMA,
        "asset_id": aid,
        "sheet_file": sheet_filename,
        "sheet_size": [sheet_w, sheet_h],
        "cell_size": [cell_i, cell_i],
        "cols": cols,
        "rows": rows,
        "maps": {"diffuse": sheet_filename},
        "animations": {
            "default": {
                "fps": fps_i,
                "loop": is_loop,
                "frames": anim_frames,
            }
        },
        "act": compiled.get("act"),
        "visual_qa": qa,
        "aseprite_json": ase_filename,
    }
    if emit_apng:
        apng_name = f"{aid}_anim.apng"
        render_vfx_apng(compiled, out_path / apng_name, fps=fps_i, cell_px=cell_i, scale=1)
        sheet_meta["apng_file"] = apng_name
    (out_path / f"{aid}_sheet.json").write_text(
        json.dumps(sheet_meta, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return sheet_meta


__all__ = [
    "ALL_VFX_PRESETS",
    "BAYER4",
    "BUILTIN_VFX_PRESETS",
    "GROUND_DEFAULT_KINDS",
    "MAX_ACT_HITS",
    "MAX_CAMERA_KICK_PX",
    "MAX_CAMERA_KICK_S",
    "MAX_DURATION_S",
    "MAX_FADE_OUT_S",
    "MAX_GLOW_K",
    "MAX_HITSTOP_S",
    "MAX_HIT_FLASH_S",
    "MAX_NODES",
    "MAX_SPECKS_PER_NODE",
    "MAX_TOTAL_PEAK_SPECKS",
    "MIN_LOOP_PERIOD_S",
    "Mulberry32",
    "VFX_EASE_MODES",
    "VFX_EXTENDED_PRESETS",
    "VFX_FADE_MODES",
    "VFX_NODE_KINDS",
    "VFX_RAMPS",
    "VFX_ROLES",
    "VFX_SCHEMA",
    "VFX_Z_LAYERS",
    "audit_vfx_visual_qa",
    "bayer4_keep",
    "compile_vfx_tree",
    "eval_vfx_ease",
    "eval_vfx_envelope",
    "export_vfx_spritesheet",
    "fit_ramp",
    "get_all_preset_names",
    "get_vfx_preset",
    "mulberry32_step",
    "render_vfx_apng",
    "render_vfx_contact_strip",
    "render_vfx_gif",
    "transform_local_angle",
    "transform_local_xy",
    "validate_vfx_tree",
    "vfx_cycle",
    "vfx_loop_noise",
]
