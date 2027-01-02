"""Single-File Standalone HTML Exporter (`v1.5.3`) — Zero-CORS `file://` WebGL2 Interactive Viewer.

Bundles:
- The 10 required Oklab / easing / recoil / shadow symbols extracted dynamically by symbol name +
  brace balancing from `runtime/sprite_stack_runtime.js`.
- `runtime/voxel_atlas_lru.js`, `runtime/vsvox_loader.js`, `runtime/voxel_gl_runtime.js` (with imports
  and `export` keywords stripped) inside a single classic IIFE `<script>` (`0` CORS over `file://`).
- Embedded GLSL ES 3.00 shaders (`voxel_dda.glsl`, `voxel_impostor.glsl`, `voxel_post.glsl`).
- Embedded `.vsvox` binary payload (base64) + compact interactive HUD + `window.VoxelViewer`.
"""

from __future__ import annotations

import base64
import html as _html
import json
import math
import os
import re
import struct
from pathlib import Path
from typing import Any

import numpy as np

from .spritesheet_exporter import vsvox_decoded_to_compiled_parts
from .vsvox import decode_vsvox

STUDIO_ROOT = Path(__file__).resolve().parent.parent
RUNTIME_DIR = STUDIO_ROOT / "runtime"
SHADERS_DIR = RUNTIME_DIR / "shaders"

REQUIRED_RUNTIME_SYMBOLS: tuple[str, ...] = (
    "_OKLAB_LUT32_CACHE",
    "_OKLAB_LUT32_CACHE_MAX",
    "srgbByteToLinear",
    "toHexByte",
    "rgbToOklab",
    "parsePaletteHexColors",
    "buildOklabPaletteLut32",
    "easeInOutCubic",
    "evaluateRecoilCurve",
    "computeShadowThrowVector",
)

_IMPORT_RE = re.compile(r"(?m)^import\s+[\s\S]*?from\s+[\"'][^\"']+[\"'];?\s*\n?")
_EXPORT_RE = re.compile(r"(?m)^export\s+")


def _skip_string_or_comment(src: str, i: int) -> int:
    """If `src[i]` starts a JS string literal or comment, return index just past its end; else `i`."""
    n = len(src)
    ch = src[i]
    if ch in ("'", '"', "`"):
        quote = ch
        i += 1
        while i < n:
            c = src[i]
            if c == "\\":
                i += 2
                continue
            if c == quote:
                return i + 1
            i += 1
        return n
    if ch == "/" and i + 1 < n:
        nxt = src[i + 1]
        if nxt == "/":
            nl = src.find("\n", i + 2)
            return n if nl < 0 else nl + 1
        if nxt == "*":
            end = src.find("*/", i + 2)
            return n if end < 0 else end + 2
    return i


def extract_js_symbol(src: str, symbol: str) -> str:
    """Extract a top-level JS `const`/`let`/`var` or `function` declaration by symbol name + brace balancing."""
    pat_var = re.compile(rf"(?m)^(?:export\s+)?(?:const|let|var)\s+{re.escape(symbol)}\b")
    pat_fn = re.compile(rf"(?m)^(?:export\s+)?(?:async\s+)?function\s+{re.escape(symbol)}\s*\(")

    m_fn = pat_fn.search(src)
    if m_fn is not None:
        start = m_fn.start()
        i = m_fn.end()
        n = len(src)
        # Advance past parameter list (...) to opening '{'
        paren_depth = 1
        while i < n and paren_depth > 0:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            if src[i] == "(":
                paren_depth += 1
            elif src[i] == ")":
                paren_depth -= 1
            i += 1
        while i < n and src[i] != "{":
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            i += 1
        if i >= n or src[i] != "{":
            raise RuntimeError(f"Malformed function declaration for symbol '{symbol}'")
        brace_depth = 0
        while i < n:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            if src[i] == "{":
                brace_depth += 1
            elif src[i] == "}":
                brace_depth -= 1
                if brace_depth == 0:
                    return src[start : i + 1]
            i += 1
        raise RuntimeError(f"Unbalanced braces for function symbol '{symbol}'")

    m_var = pat_var.search(src)
    if m_var is not None:
        start = m_var.start()
        i = m_var.end()
        n = len(src)
        depth = 0
        while i < n:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            ch = src[i]
            if ch in "({[":
                depth += 1
            elif ch in ")}]":
                depth = max(0, depth - 1)
            elif ch == ";" and depth == 0:
                return src[start : i + 1]
            elif ch == "\n" and depth == 0:
                # Handle semicolon-less ASI edge case cleanly if needed
                line_tail = src[start:i].rstrip()
                if line_tail.endswith(";"):
                    return line_tail
            i += 1
        return src[start:n].strip()

    raise RuntimeError(f"Required runtime symbol '{symbol}' not found in sprite_stack_runtime.js")


def _strip_es_module_syntax(src: str) -> str:
    no_imp = _IMPORT_RE.sub("", src)
    return _EXPORT_RE.sub("", no_imp)


def _escape_script_close(js_src: str) -> str:
    return js_src.replace("</", "<\\/")


def _normalize_view_mode(mode: str | None) -> str:
    s = str(mode or "final").strip().lower().replace("-", "_")
    if s in ("sprite_stack", "stack"):
        return "sprite_stack"
    if s in ("normals", "normal"):
        return "normals"
    if s in ("volume_ao", "ao"):
        return "volume_ao"
    if s in ("wipe", "diagonal_wipe"):
        return "wipe"
    return "final"


_PRESENTER_MODES: tuple[str, ...] = ("nearest", "sharp_bilinear", "integer", "crt_subtle")


def _normalize_presenter_mode(mode: str | int | None) -> str:
    if isinstance(mode, int) and not isinstance(mode, bool):
        if 0 <= mode < len(_PRESENTER_MODES):
            return _PRESENTER_MODES[mode]
        raise ValueError(f"Unsupported presenter mode '{mode}'. Expected one of {list(_PRESENTER_MODES)}.")
    s = str("nearest" if mode is None else mode).strip().lower().replace("-", "_")
    if s in _PRESENTER_MODES:
        return s
    raise ValueError(f"Unsupported presenter mode '{mode}'. Expected one of {list(_PRESENTER_MODES)}.")


def _encode_vsvox_canvas2d_payload(dec: dict[str, Any]) -> dict[str, Any]:
    """Composite a decoded `.vsvox` into compact palette-indexed Span-RLE frames for zero-WebGL Canvas2D."""
    raw_parts = list(dec.get("parts") or [])
    can_dz = max(1e-5, float(dec.get("canonical_dz", 1.0)))
    max_fc = max([1] + [max(1, int(p.get("frame_count", 1))) for p in raw_parts])

    # Pass 1: gather world-space integer voxel coords & RGB across all frames to find unified bbox
    frame_pts: list[tuple[np.ndarray, np.ndarray]] = []
    min_xyz = np.array([1e9, 1e9, 1e9], dtype=np.float64)
    max_xyz = np.array([-1e9, -1e9, -1e9], dtype=np.float64)

    for fi in range(max_fc):
        cparts, _ = vsvox_decoded_to_compiled_parts(dec, frame_idx=fi)
        coords_list: list[np.ndarray] = []
        rgbs_list: list[np.ndarray] = []
        for cp in cparts:
            if not cp.occ.any():
                continue
            zs, ys, xs = np.nonzero(cp.occ)
            px, py, pz = cp.pivot_xyz
            lx = xs.astype(np.float64) - float(px)
            ly = ys.astype(np.float64) - float(py)
            lz = zs.astype(np.float64) - float(pz)
            rad = math.radians(float(cp.world_yaw_deg))
            c, s = math.cos(rad), math.sin(rad)
            wx = np.rint(float(cp.world_pos_vs[0]) + lx * c - ly * s).astype(np.int32)
            wy = np.rint(float(cp.world_pos_vs[1]) + lx * s + ly * c).astype(np.int32)
            wz = np.rint(float(cp.world_pos_vs[2]) / can_dz + lz).astype(np.int32)
            pts = np.stack([wx, wy, wz], axis=-1)
            coords_list.append(pts)
            rgbs_list.append(cp.rgb[zs, ys, xs].astype(np.uint8))
        if coords_list:
            all_pts = np.concatenate(coords_list, axis=0)
            all_rgb = np.concatenate(rgbs_list, axis=0)
            min_xyz = np.minimum(min_xyz, all_pts.min(axis=0))
            max_xyz = np.maximum(max_xyz, all_pts.max(axis=0))
            frame_pts.append((all_pts, all_rgb))
        else:
            frame_pts.append((np.zeros((0, 3), dtype=np.int32), np.zeros((0, 3), dtype=np.uint8)))

    if min_xyz[0] > max_xyz[0]:
        min_xyz = np.array([0, 0, 0], dtype=np.int32)
        max_xyz = np.array([0, 0, 0], dtype=np.int32)
    ix0, iy0, iz0 = int(min_xyz[0]), int(min_xyz[1]), int(min_xyz[2])
    ix1, iy1, iz1 = int(max_xyz[0]), int(max_xyz[1]), int(max_xyz[2])

    raw_w = max(1, ix1 - ix0 + 1)
    raw_d = max(1, iy1 - iy0 + 1)
    raw_z = max(1, iz1 - iz0 + 1)
    step = 1
    while max(raw_w // step, raw_d // step, raw_z // step) > 250:
        step += 1
    W = max(1, (raw_w + step - 1) // step)
    D = max(1, (raw_d + step - 1) // step)
    Z = max(1, (raw_z + step - 1) // step)

    # Build compact <= 254 color palette (0 = transparent)
    all_rgb_cat = np.concatenate([r for _, r in frame_pts if r.size > 0], axis=0) if any(r.size > 0 for _, r in frame_pts) else np.zeros((0, 3), dtype=np.uint8)
    palette_list: list[list[int]] = [[0, 0, 0]]
    color_map: dict[int, int] = {}
    pal_arr = np.zeros((1, 3), dtype=np.int32)

    if all_rgb_cat.shape[0] > 0:
        packed_all = (
            (all_rgb_cat[:, 0].astype(np.int32) << 16)
            | (all_rgb_cat[:, 1].astype(np.int32) << 8)
            | all_rgb_cat[:, 2].astype(np.int32)
        )
        uniq_p, counts_p = np.unique(packed_all, return_counts=True)
        if uniq_p.size > 254:
            top_idx = np.argsort(-counts_p)[:254]
            uniq_p = uniq_p[top_idx]
        for idx_i, pk in enumerate(uniq_p.tolist(), start=1):
            r, g, b = (pk >> 16) & 255, (pk >> 8) & 255, pk & 255
            palette_list.append([r, g, b])
            color_map[pk] = idx_i
        pal_arr = np.asarray(palette_list[1:], dtype=np.int32)

    def _map_rgb_to_idx(rgb_pts: np.ndarray) -> np.ndarray:
        if rgb_pts.shape[0] == 0 or len(palette_list) <= 1:
            return np.zeros((0,), dtype=np.uint8)
        pk = (
            (rgb_pts[:, 0].astype(np.int32) << 16)
            | (rgb_pts[:, 1].astype(np.int32) << 8)
            | rgb_pts[:, 2].astype(np.int32)
        )
        out = np.empty((pk.shape[0],), dtype=np.uint8)
        miss_mask = np.zeros((pk.shape[0],), dtype=bool)
        for i_v, val in enumerate(pk.tolist()):
            ci = color_map.get(val)
            if ci is not None:
                out[i_v] = ci
            else:
                miss_mask[i_v] = True
        if miss_mask.any():
            m_rgb = rgb_pts[miss_mask].astype(np.int32)
            # Nearest RGB in top-254 palette (chunked for low memory)
            nearest = np.empty((m_rgb.shape[0],), dtype=np.uint8)
            for s0 in range(0, m_rgb.shape[0], 1024):
                blk = m_rgb[s0 : s0 + 1024]
                diff = blk[:, None, :] - pal_arr[None, :, :]
                d2 = np.sum(diff * diff, axis=-1)
                nearest[s0 : s0 + 1024] = (np.argmin(d2, axis=1) + 1).astype(np.uint8)
            out[miss_mask] = nearest
        return out

    # Encode each frame into byte Span-RLE: per slice z -> uint16 run_count + N*(y_u8, x0_u8, len_u8, col_u8)
    buf = bytearray()
    for pts, rgb_pts in frame_pts:
        vol = np.zeros((Z, D, W), dtype=np.uint8)
        if pts.shape[0] > 0:
            vx = np.clip((pts[:, 0] - ix0) // step, 0, W - 1)
            vy = np.clip((pts[:, 1] - iy0) // step, 0, D - 1)
            vz = np.clip((pts[:, 2] - iz0) // step, 0, Z - 1)
            vol[vz, vy, vx] = _map_rgb_to_idx(rgb_pts)
        for z in range(Z):
            sl = vol[z]
            runs: list[tuple[int, int, int, int]] = []
            if sl.any():
                for y in range(D):
                    row = sl[y]
                    if not row.any():
                        continue
                    x = 0
                    while x < W:
                        c = int(row[x])
                        if c == 0:
                            x += 1
                            continue
                        x1 = x + 1
                        while x1 < W and int(row[x1]) == c and (x1 - x) < 255:
                            x1 += 1
                        runs.append((y, x, x1 - x, c))
                        x = x1
            buf.extend(struct.pack("<H", len(runs)))
            for r_y, r_x0, r_len, r_c in runs:
                buf.append(r_y & 255)
                buf.append(r_x0 & 255)
                buf.append(r_len & 255)
                buf.append(r_c & 255)

    raw_clips = [
        {
            "id": str(c.get("id", "default")),
            "start": max(0, int(c.get("start", 0))),
            "count": max(1, int(c.get("count", 1))),
            "fps": max(0.5, float(c.get("fps", 8.0))),
            "loop": bool(c.get("loop", True)),
        }
        for c in (dec.get("clips") or [])
    ]
    if not raw_clips:
        raw_clips = [{"id": "default", "start": 0, "count": max_fc, "fps": 8.0, "loop": True}]

    return {
        "w": W,
        "d": D,
        "z": Z,
        "frameCount": max_fc,
        "pivotX": round((-ix0) / float(step), 3),
        "pivotY": round((-iy0) / float(step), 3),
        "pivotZ": round((-iz0) / float(step), 3),
        "canonicalDz": round(can_dz * float(step), 4),
        "defaultElevDeg": round(float(dec.get("default_elev_deg", 42.8)), 3),
        "partCount": len(raw_parts),
        "clips": raw_clips,
        "palette": palette_list,
        "rleB64": base64.b64encode(bytes(buf)).decode("ascii"),
    }


def _export_vsvox_single_html_canvas2d(
    dec: dict[str, Any],
    out_p: Path,
    *,
    asset_id: str,
    viewer_title: str,
    turntable_steps: int = 48,
    view_mode: str = "final",
    presenter: str = "nearest",
) -> dict[str, Any]:
    """Generate an ultra-light, zero-GPU standalone `file://` HTML viewer using Canvas2D Span-RLE turntable caching."""
    steps = max(8, min(144, int(turntable_steps)))
    init_view_mode = "sprite_stack" if _normalize_view_mode(view_mode) == "sprite_stack" else "final"
    init_presenter = _normalize_presenter_mode(presenter)
    payload = _encode_vsvox_canvas2d_payload(dec)
    safe_title = _html.escape(viewer_title, quote=True)

    js_runtime = f"""
const __VS_ASSET_ID = {json.dumps(asset_id)};
const __VS_DATA = {json.dumps(payload, separators=(",", ":"))};
const __VS_TURNTABLE_STEPS = {steps};
const __VS_INITIAL_VIEW_MODE = {json.dumps(init_view_mode)};
const __VS_INITIAL_PRESENTER = {json.dumps(init_presenter)};

const __PRES_NAMES = ["nearest", "sharp_bilinear", "integer", "crt_subtle"];
function _presModeInt(m) {{
  if (typeof m === "number" && Number.isFinite(m)) {{
    const n = Math.floor(m + 0.5);
    return n >= 0 && n <= 3 ? n : 0;
  }}
  const s = String(m == null ? "nearest" : m).trim().toLowerCase().replace(/-/g, "_");
  const idx = __PRES_NAMES.indexOf(s);
  return idx >= 0 ? idx : 0;
}}
function computePresentRect(sw, sh, dw, dh, mode) {{
  const dW = Math.max(1, Number(dw) || 1), dH = Math.max(1, Number(dh) || 1);
  const sW = Math.max(1, Number(sw) || 1), sH = Math.max(1, Number(sh) || 1);
  const m = _presModeInt(mode);
  if (m === 0 || Number(sw) <= 0 || Number(sh) <= 0 || Number(dw) <= 0 || Number(dh) <= 0) {{
    return {{ x: 0, y: 0, w: dW, h: dH }};
  }}
  const fit = Math.min(dW / sW, dH / sH);
  const sc = (m === 2 && Math.floor(fit) >= 1) ? Math.floor(fit) : fit;
  const rw = Math.max(1, Math.floor(sW * sc + 0.5));
  const rh = Math.max(1, Math.floor(sH * sc + 0.5));
  return {{ x: Math.floor((dW - rw) * 0.5), y: Math.floor((dH - rh) * 0.5), w: rw, h: rh }};
}}
function screenToGamePx(sx, sy, sw, sh, dw, dh, mode) {{
  const dW = Math.max(1, Number(dw) || 1), dH = Math.max(1, Number(dh) || 1);
  const sW = Math.max(1, Number(sw) || 1), sH = Math.max(1, Number(sh) || 1);
  const m = _presModeInt(mode);
  const rect = computePresentRect(sW, sH, dW, dH, m);
  if (m === 0) {{
    return {{ gameX: sx * (sW / dW), gameY: sy * (sH / dH), inBounds: sx >= 0 && sx <= dW && sy >= 0 && sy <= dH, rect }};
  }}
  const ux = (sx - rect.x) / Math.max(1, rect.w), uy = (sy - rect.y) / Math.max(1, rect.h);
  return {{ gameX: ux * sW, gameY: uy * sH, inBounds: ux >= 0 && ux <= 1 && uy >= 0 && uy <= 1, rect }};
}}

const MOODS = {{
  studio: {{ bg: "#151820", tint: [1.02, 1.01, 0.99], amb: [0.24, 0.25, 0.29], rim: [0.98, 0.96, 0.92], shadowAlpha: 0.34 }},
  noon: {{ bg: "#141a24", tint: [1.04, 1.01, 0.96], amb: [0.22, 0.25, 0.30], rim: [1.0, 0.88, 0.62], shadowAlpha: 0.36 }},
  dusk: {{ bg: "#1a131f", tint: [1.08, 0.78, 0.56], amb: [0.18, 0.14, 0.24], rim: [1.0, 0.62, 0.32], shadowAlpha: 0.42 }},
  "desert-haze": {{ bg: "#1c1813", tint: [1.06, 0.96, 0.82], amb: [0.26, 0.22, 0.18], rim: [1.0, 0.86, 0.58], shadowAlpha: 0.35 }},
  "cyber-night": {{ bg: "#090d16", tint: [0.58, 0.74, 0.98], amb: [0.10, 0.14, 0.22], rim: [0.22, 0.92, 1.0], shadowAlpha: 0.32 }}
}};

function decodeRleFrames(b64, W, D, Z, frameCount) {{
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  const frames = [];
  let off = 0;
  for (let fi = 0; fi < frameCount; fi++) {{
    const slices = [];
    for (let z = 0; z < Z; z++) {{
      if (off + 2 > bytes.length) {{
        throw new Error(`Truncated RLE stream at frame ${{fi}} slice ${{z}} (offset ${{off}}, length ${{bytes.length}})`);
      }}
      const runCount = bytes[off] | (bytes[off + 1] << 8);
      off += 2;
      if (off + runCount * 4 > bytes.length) {{
        throw new Error(`Truncated RLE runs at frame ${{fi}} slice ${{z}} (need ${{off + runCount * 4}}, length ${{bytes.length}})`);
      }}
      const sl = new Uint8Array(W * D);
      for (let r = 0; r < runCount; r++) {{
        const y = bytes[off++];
        const x0 = bytes[off++];
        const len = bytes[off++];
        const col = bytes[off++];
        if (y >= D || x0 + len > W) {{
          throw new Error(`RLE run out of bounds at frame ${{fi}} slice ${{z}}: y=${{y}}, x0=${{x0}}, len=${{len}} (dims ${{W}}x${{D}})`);
        }}
        const rowOff = y * W;
        for (let k = 0; k < len; k++) sl[rowOff + x0 + k] = col;
      }}
      slices.push(sl);
    }}
    frames.push(slices);
  }}
  return frames;
}}

function bakeSpanSprite(rgba, w, h) {{
  const spans = [];
  for (let y = 0; y < h; y++) {{
    const rowBase = y * w * 4;
    let x = 0;
    while (x < w) {{
      if (rgba[rowBase + x * 4 + 3] === 0) {{ x++; continue; }}
      const x0 = x;
      while (x < w && rgba[rowBase + x * 4 + 3] !== 0) x++;
      spans.push(y, x0, x - x0);
    }}
  }}
  return {{ spans, spanCount: spans.length / 3 }};
}}

function createTurntableCache(frames, data, steps, maxEntries) {{
  const cache = new Map();
  let clock = 0;
  let hits = 0;
  let misses = 0;
  const W = data.w, D = data.d, Z = data.z;
  const symCx = (W - 1) * 0.5;
  const symCy = (D - 1) * 0.5;
  const pal = data.palette;

  function quantStep(yawRad) {{
    const twoPi = Math.PI * 2;
    const norm = ((yawRad % twoPi) + twoPi) % twoPi;
    return Math.round((norm / twoPi) * steps) % steps;
  }}

  function bake(frameIdx, stepIdx, elevRad, moodName, cursorLight) {{
    const yawRad = (stepIdx / steps) * Math.PI * 2;
    const cosY = Math.cos(yawRad), sinY = Math.sin(yawRad);
    const squashY = Math.max(0.18, Math.sin(elevRad));
    const stepZ = Math.max(0.2, data.canonicalDz * Math.cos(elevRad));
    const subDraws = Math.max(1, Math.min(3, Math.ceil(stepZ / 0.85)));
    const mood = MOODS[moodName] || MOODS.noon;

    const maxR = Math.hypot(W * 0.5, D * 0.5) + 2;
    const shPad = Math.ceil(Z * 0.42) + 4;
    const halfW = Math.ceil(maxR) + shPad + 4;
    const upH = Math.ceil(maxR * squashY + Z * stepZ) + 6;
    const downH = Math.ceil(maxR * squashY) + shPad + 4;
    const bw = Math.max(8, halfW * 2);
    const bh = Math.max(8, upH + downH);
    const cx = halfW, cy = upH;

    const rgba = new Uint8ClampedArray(bw * bh * 4);
    const occ = new Uint8Array(bw * bh);
    const shMask = new Uint8Array(bw * bh);
    const slices = frames[frameIdx % frames.length];
    const lightGain = cursorLight ? 1.08 : 0.96;

    for (let z = 0; z < Z; z++) {{
      const sl = slices[z];
      const zFrac = Z > 1 ? (z / (Z - 1)) : 1.0;
      const shade = (0.72 + 0.32 * zFrac) * lightGain;
      const baseSy = cy - z * stepZ;
      const minBx = Math.max(1, Math.floor(cx - maxR));
      const maxBx = Math.min(bw - 2, Math.ceil(cx + maxR));
      const minBy = Math.max(1, Math.floor(baseSy - maxR * squashY - stepZ));
      const maxBy = Math.min(bh - 2, Math.ceil(baseSy + maxR * squashY + 1));

      for (let s = 0; s < subDraws; s++) {{
        const drawY = baseSy - (s / subDraws) * stepZ;
        for (let py = minBy; py <= maxBy; py++) {{
          const ry = (py - drawY) / squashY;
          for (let px = minBx; px <= maxBx; px++) {{
            const rx = px - cx;
            const lx = Math.round(rx * cosY + ry * sinY + symCx);
            const ly = Math.round(-rx * sinY + ry * cosY + symCy);
            if (lx < 0 || ly < 0 || lx >= W || ly >= D) continue;
            const ci = sl[ly * W + lx];
            if (ci === 0) continue;
            const rgb = pal[ci];
            const idx4 = (py * bw + px) * 4;
            const rimBoost = (z === Z - 1 && cursorLight) ? 14 : 0;
            rgba[idx4] = Math.min(255, Math.round(rgb[0] * mood.tint[0] * shade + mood.amb[0] * 18 + mood.rim[0] * rimBoost));
            rgba[idx4 + 1] = Math.min(255, Math.round(rgb[1] * mood.tint[1] * shade + mood.amb[1] * 18 + mood.rim[1] * rimBoost));
            rgba[idx4 + 2] = Math.min(255, Math.round(rgb[2] * mood.tint[2] * shade + mood.amb[2] * 18 + mood.rim[2] * rimBoost));
            rgba[idx4 + 3] = 255;
            occ[py * bw + px] = 1;
            if (s === 0) {{
              const shx = Math.round(px + z * 0.35 + 2);
              const shy = Math.round(cy + (py - drawY) + z * 0.18 + 2);
              if (shx >= 0 && shx < bw && shy >= 0 && shy < bh) shMask[shy * bw + shx] = 1;
            }}
          }}
        }}
      }}
    }}

    // Non-double-darkened projected shadow strictly behind opaque pixels
    const shA = Math.round(mood.shadowAlpha * 255);
    for (let i = 0; i < bw * bh; i++) {{
      if (occ[i] === 0 && shMask[i] !== 0) {{
        const i4 = i * 4;
        rgba[i4] = 8; rgba[i4 + 1] = 10; rgba[i4 + 2] = 16; rgba[i4 + 3] = shA;
      }}
    }}

    // Crisp 1px 4-neighbor post-stack outline
    for (let py = 1; py < bh - 1; py++) {{
      const row = py * bw;
      for (let px = 1; px < bw - 1; px++) {{
        if (occ[row + px] !== 0) continue;
        if (occ[row + px - 1] || occ[row + px + 1] || occ[row - bw + px] || occ[row + bw + px]) {{
          const i4 = (row + px) * 4;
          rgba[i4] = 11; rgba[i4 + 1] = 14; rgba[i4 + 2] = 20; rgba[i4 + 3] = 255;
        }}
      }}
    }}

    const spanInfo = bakeSpanSprite(rgba, bw, bh);
    let offscreen = null;
    if (typeof document !== "undefined") {{
      offscreen = document.createElement("canvas");
      offscreen.width = bw;
      offscreen.height = bh;
      const octx = offscreen.getContext("2d");
      if (octx) octx.putImageData(new ImageData(rgba, bw, bh), 0, 0);
    }}
    return {{ canvas: offscreen, w: bw, h: bh, pivotX: cx, pivotY: cy, spanCount: spanInfo.spanCount, lastUsed: clock }};
  }}

  return {{
    get(frameIdx, yawRad, elevRad, moodName, cursorLight) {{
      clock++;
      const stepIdx = quantStep(yawRad);
      const elevQ = Math.round(elevRad * 20);
      const key = `${{frameIdx}}:${{stepIdx}}:${{elevQ}}:${{moodName}}:${{cursorLight ? 1 : 0}}`;
      const hit = cache.get(key);
      if (hit) {{
        hits++;
        hit.lastUsed = clock;
        return hit;
      }}
      misses++;
      if (cache.size >= maxEntries) {{
        let oldestK = null, oldestT = Infinity;
        for (const [k, v] of cache.entries()) {{
          if (v.lastUsed < oldestT) {{ oldestT = v.lastUsed; oldestK = k; }}
        }}
        if (oldestK !== null) cache.delete(oldestK);
      }}
      const entry = bake(frameIdx, stepIdx, elevRad, moodName, cursorLight);
      cache.set(key, entry);
      return entry;
    }},
    stats() {{
      return {{ cachedAngles: cache.size, turntableSteps: steps, cacheHits: hits, cacheMisses: misses }};
    }}
  }};
}}

(function bootCanvas2DViewer() {{
  if (typeof document === "undefined") return;
  const canvas = document.getElementById("vx-canvas");
  const ctx = canvas.getContext("2d");
  const clipSel = document.getElementById("vx-clip");
  const moodSel = document.getElementById("vx-mood");
  const presenterSel = document.getElementById("vx-presenter");
  const lightBtn = document.getElementById("vx-light");
  const metaEl = document.getElementById("vx-meta");

  let frames;
  try {{
    frames = decodeRleFrames(__VS_DATA.rleB64, __VS_DATA.w, __VS_DATA.d, __VS_DATA.z, __VS_DATA.frameCount);
  }} catch (err) {{
    const msg = err && err.message ? err.message : String(err);
    metaEl.textContent = `Viewer error: ${{msg}}`;
    const banner = document.createElement("div");
    banner.setAttribute("role", "alert");
    banner.style.cssText = "position:fixed;inset:0;display:flex;align-items:center;justify-content:center;padding:24px;background:rgba(13,16,22,0.94);color:#fca5a5;font:13px/1.5 ui-monospace,Consolas,monospace;text-align:center;";
    banner.textContent = `Failed to initialize Canvas2D viewer: ${{msg}}`;
    document.body.appendChild(banner);
    return;
  }}
  const turntable = createTurntableCache(frames, __VS_DATA, __VS_TURNTABLE_STEPS, Math.max(72, __VS_TURNTABLE_STEPS * 2));
  const clipList = __VS_DATA.clips || [{{ id: "default", start: 0, count: 1, fps: 8, loop: true }}];

  const state = {{
    assetId: __VS_ASSET_ID,
    clips: clipList.map((c) => c.id),
    activeClip: clipList[0].id,
    clipTime: 0,
    paused: false,
    mood: "noon",
    viewMode: __VS_INITIAL_VIEW_MODE,
    presenterMode: _presModeInt(__VS_INITIAL_PRESENTER),
    camYawRad: 0.785398,
    elevRad: (__VS_DATA.defaultElevDeg * Math.PI) / 180,
    pixelScale: 4,
    cursorLight: true,
    cursorLightX: 0,
    cursorLightY: 0,
    cursorLightColor: null,
    cursorLightIntensity: null,
    pointerActive: false,
    partCount: __VS_DATA.partCount,
    fps: 0,
    lastSpanCount: 0,
    dragging: false,
    lastX: 0,
    lastY: 0
  }};
  let disposed = false;
  let rafId = null;

  clipSel.innerHTML = "";
  for (const cid of state.clips) {{
    const opt = document.createElement("option");
    opt.value = cid;
    opt.textContent = cid;
    clipSel.appendChild(opt);
  }}
  clipSel.value = state.activeClip;
  if (presenterSel) presenterSel.value = __PRES_NAMES[state.presenterMode];

  function activeFrameIndex() {{
    const c = clipList.find((x) => x.id === state.activeClip) || clipList[0];
    const cnt = Math.max(1, c.count | 0);
    const raw = Math.floor(state.clipTime * Math.max(0.5, c.fps || 8));
    const local = c.loop ? (raw % cnt) : Math.min(cnt - 1, raw);
    return ((c.start | 0) + local) % frames.length;
  }}

  function resizeCanvas() {{
    const dpr = Math.max(1, Math.min(2, window.devicePixelRatio || 1));
    const w = Math.max(128, Math.floor((canvas.clientWidth || window.innerWidth) * dpr));
    const h = Math.max(128, Math.floor((canvas.clientHeight || window.innerHeight) * dpr));
    if (canvas.width !== w || canvas.height !== h) {{
      canvas.width = w;
      canvas.height = h;
    }}
  }}
  window.addEventListener("resize", resizeCanvas);
  resizeCanvas();

  function renderOnce() {{
    resizeCanvas();
    const moodCfg = MOODS[state.mood] || MOODS.noon;
    ctx.fillStyle = moodCfg.bg;
    ctx.fillRect(0, 0, canvas.width, canvas.height);

    const fi = activeFrameIndex();
    const entry = turntable.get(fi, state.camYawRad, state.elevRad, state.mood, state.cursorLight);
    state.lastSpanCount = entry.spanCount | 0;
    if (entry.canvas) {{
      ctx.imageSmoothingEnabled = false;
      const sc = state.pixelScale;
      const dx = Math.round(canvas.width * 0.5 - entry.pivotX * sc);
      const dy = Math.round(canvas.height * 0.56 - entry.pivotY * sc);
      ctx.drawImage(entry.canvas, dx, dy, entry.w * sc, entry.h * sc);
      if (state.cursorLight) {{
        const lx = canvas.width * 0.5 + (state.pointerActive ? state.cursorLightX : 14.0) * sc;
        const ly = canvas.height * 0.56 - (state.pointerActive ? state.cursorLightY : 6.0) * sc;
        const lr = Math.max(48, Math.max(entry.w, entry.h) * sc * 0.9);
        const col = state.cursorLightColor || [1.0, 0.78, 0.42];
        const inten = state.cursorLightIntensity !== null && state.cursorLightIntensity !== undefined
          ? Math.max(0, Math.min(2.5, state.cursorLightIntensity))
          : (state.mood === "cyber-night" ? 1.0 : 0.65);
        const alpha = Math.max(0, Math.min(0.65, inten * 0.28));
        if (alpha > 0.001) {{
          const r8 = Math.round(Math.max(0, Math.min(1, col[0])) * 255);
          const g8 = Math.round(Math.max(0, Math.min(1, col[1])) * 255);
          const b8 = Math.round(Math.max(0, Math.min(1, col[2])) * 255);
          ctx.save();
          ctx.globalCompositeOperation = "lighter";
          const grad = ctx.createRadialGradient(lx, ly, 0, lx, ly, lr);
          grad.addColorStop(0, `rgba(${{r8}},${{g8}},${{b8}},${{alpha.toFixed(3)}})`);
          grad.addColorStop(1, `rgba(${{r8}},${{g8}},${{b8}},0)`);
          ctx.fillStyle = grad;
          ctx.fillRect(0, 0, canvas.width, canvas.height);
          ctx.restore();
        }}
      }}
    }}
  }}

  window.VoxelViewer = {{
    setClip(clipId) {{
      const target = String(clipId || "default");
      if (state.clips.includes(target)) {{
        state.activeClip = target;
        state.clipTime = 0;
        state.paused = false;
        clipSel.value = target;
        renderOnce();
        return true;
      }}
      return false;
    }},
    seek(timeSec) {{
      state.clipTime = Math.max(0, Number(timeSec) || 0);
      state.paused = true;
      renderOnce();
      return state.clipTime;
    }},
    setMood(moodName) {{
      let key = String(moodName || "noon").toLowerCase();
      if (key === "night") key = "cyber-night";
      state.mood = MOODS[key] ? key : "noon";
      moodSel.value = state.mood;
      renderOnce();
      return state.mood;
    }},
    setViewMode(mode) {{
      const s = String(mode || "final").trim().toLowerCase().replace(/-/g, "_");
      state.viewMode = (s === "sprite_stack" || s === "stack") ? "sprite_stack" : "final";
      renderOnce();
      return state.viewMode;
    }},
    setPresenterMode(mode) {{
      state.presenterMode = _presModeInt(mode);
      if (presenterSel) presenterSel.value = __PRES_NAMES[state.presenterMode];
      renderOnce();
      return __PRES_NAMES[state.presenterMode];
    }},
    screenToGamePx(sx, sy) {{
      const pm = state.presenterMode;
      const aw = pm === 2 ? Math.max(1, Math.floor(canvas.width / state.pixelScale)) : Math.max(32, Math.ceil(canvas.width / state.pixelScale));
      const ah = pm === 2 ? Math.max(1, Math.floor(canvas.height / state.pixelScale)) : Math.max(32, Math.ceil(canvas.height / state.pixelScale));
      return screenToGamePx(sx, sy, aw, ah, canvas.width, canvas.height, pm);
    }},
    setCursorLight(enabled, x, y, color, intensity) {{
      state.cursorLight = Boolean(enabled);
      if (Number.isFinite(x) && Number.isFinite(y)) {{
        state.pointerActive = true;
        state.cursorLightX = Number(x);
        state.cursorLightY = Number(y);
      }}
      state.cursorLightColor = (Array.isArray(color) && color.length >= 3 && color.slice(0, 3).every(Number.isFinite))
        ? color.slice(0, 3).map((c) => Math.max(0, Math.min(1, Number(c))))
        : null;
      state.cursorLightIntensity = Number.isFinite(intensity) ? Math.max(0, Number(intensity)) : null;
      lightBtn.classList.toggle("on", state.cursorLight);
      lightBtn.textContent = state.cursorLight ? "Rim Light: ON" : "Rim Light: OFF";
      renderOnce();
      return state.cursorLight;
    }},
    dispose() {{
      if (disposed) return;
      disposed = true;
      if (rafId !== null) {{
        cancelAnimationFrame(rafId);
        rafId = null;
      }}
      window.removeEventListener("resize", resizeCanvas);
      window.removeEventListener("message", onMessage);
      clipSel.removeEventListener("change", onClipChange);
      moodSel.removeEventListener("change", onMoodChange);
      if (presenterSel) presenterSel.removeEventListener("change", onPresenterChange);
      lightBtn.removeEventListener("click", onLightClick);
      canvas.removeEventListener("pointerdown", onPointerDown);
      canvas.removeEventListener("pointermove", onPointerMove);
      canvas.removeEventListener("pointerup", onPointerUp);
      canvas.removeEventListener("pointercancel", onPointerUp);
      canvas.removeEventListener("wheel", onWheel);
    }},
    getMetrics() {{
      const st = turntable.stats();
      return {{
        assetId: state.assetId,
        mode: "canvas2d",
        clips: state.clips.slice(),
        activeClip: state.activeClip,
        clipTime: Number(state.clipTime.toFixed(4)),
        mood: state.mood,
        viewMode: state.viewMode,
        presenterMode: __PRES_NAMES[state.presenterMode],
        partCount: state.partCount,
        fps: Math.round(state.fps),
        cursorLight: state.cursorLight,
        cachedAngles: st.cachedAngles,
        turntableSteps: st.turntableSteps,
        cacheHits: st.cacheHits,
        cacheMisses: st.cacheMisses,
        spanCount: state.lastSpanCount
      }};
    }}
  }};

  const onMessage = (ev) => {{
    const msg = ev && ev.data;
    if (!msg || msg.type !== "voxel-viewer:command") return;
    if (msg.action === "setClip") window.VoxelViewer.setClip(msg.value);
    else if (msg.action === "seek") window.VoxelViewer.seek(msg.value);
    else if (msg.action === "setMood") window.VoxelViewer.setMood(msg.value);
    else if (msg.action === "setViewMode") window.VoxelViewer.setViewMode(msg.value);
    else if (msg.action === "setPresenterMode") window.VoxelViewer.setPresenterMode(msg.value);
    else if (msg.action === "setCursorLight") window.VoxelViewer.setCursorLight(msg.value, msg.x, msg.y, msg.color, msg.intensity);
    if (ev.source && typeof ev.source.postMessage === "function") {{
      ev.source.postMessage({{ type: "voxel-viewer:state", requestId: msg.requestId || null, metrics: window.VoxelViewer.getMetrics() }}, "*");
    }}
  }};
  const onClipChange = (e) => window.VoxelViewer.setClip(e.target.value);
  const onMoodChange = (e) => window.VoxelViewer.setMood(e.target.value);
  const onPresenterChange = (e) => window.VoxelViewer.setPresenterMode(e.target.value);
  const onLightClick = () => {{
    state.cursorLight = !state.cursorLight;
    lightBtn.classList.toggle("on", state.cursorLight);
    lightBtn.textContent = state.cursorLight ? "Rim Light: ON" : "Rim Light: OFF";
    renderOnce();
  }};
  const onPointerDown = (e) => {{
    state.dragging = true;
    state.lastX = e.clientX;
    state.lastY = e.clientY;
    canvas.setPointerCapture(e.pointerId);
  }};
  const onPointerMove = (e) => {{
    if (!state.dragging) return;
    state.camYawRad += (e.clientX - state.lastX) * 0.015;
    state.elevRad = Math.max(0.32, Math.min(1.40, state.elevRad + (e.clientY - state.lastY) * 0.008));
    state.lastX = e.clientX;
    state.lastY = e.clientY;
  }};
  const onPointerUp = (e) => {{
    state.dragging = false;
    if (e && e.pointerId !== undefined && typeof canvas.hasPointerCapture === "function" && canvas.hasPointerCapture(e.pointerId)) {{
      canvas.releasePointerCapture(e.pointerId);
    }}
  }};
  const onWheel = (e) => {{
    e.preventDefault();
    state.pixelScale = Math.max(1, Math.min(8, state.pixelScale + (e.deltaY < 0 ? 1 : -1)));
  }};

  window.addEventListener("message", onMessage);
  clipSel.addEventListener("change", onClipChange);
  moodSel.addEventListener("change", onMoodChange);
  if (presenterSel) presenterSel.addEventListener("change", onPresenterChange);
  lightBtn.addEventListener("click", onLightClick);
  canvas.addEventListener("pointerdown", onPointerDown);
  canvas.addEventListener("pointermove", onPointerMove);
  canvas.addEventListener("pointerup", onPointerUp);
  canvas.addEventListener("pointercancel", onPointerUp);
  canvas.addEventListener("wheel", onWheel, {{ passive: false }});

  let prevMs = performance.now();
  let fpsAccum = 0, fpsFrames = 0;
  function tick(nowMs) {{
    if (disposed) return;
    const dt = Math.min(0.1, Math.max(0.001, (nowMs - prevMs) * 0.001));
    prevMs = nowMs;
    if (!state.paused) state.clipTime += dt;
    fpsAccum += dt;
    fpsFrames += 1;
    if (fpsAccum >= 0.4) {{
      state.fps = fpsFrames / fpsAccum;
      fpsAccum = 0;
      fpsFrames = 0;
      const st = turntable.stats();
      metaEl.textContent = `${{state.partCount}} parts · Canvas2D · ${{st.cachedAngles}}/${{st.turntableSteps}} angles · ${{Math.round(state.fps)}} fps`;
    }}
    renderOnce();
    rafId = requestAnimationFrame(tick);
  }}
  renderOnce();
  rafId = requestAnimationFrame(tick);
}})();
"""
    safe_script = _escape_script_close(js_runtime)
    html_doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{safe_title}</title>
  <style>
    :root {{ --bg:#0d1016; --panel:rgba(15,20,28,0.88); --border:#2b3442; --cyan:#38e8ff; --amber:#f59e0b; --ink:#edf2f7; }}
    * {{ box-sizing:border-box; }}
    html,body {{ margin:0; padding:0; width:100%; height:100%; overflow:hidden; background:var(--bg); color:var(--ink); font-family:system-ui,-apple-system,sans-serif; font-size:12px; }}
    #vx-canvas {{ width:100%; height:100%; display:block; cursor:grab; image-rendering:pixelated; }}
    #vx-hud {{ position:fixed; top:10px; left:10px; right:10px; display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:8px; pointer-events:none; }}
    .vx-bar {{ pointer-events:auto; display:flex; flex-wrap:wrap; align-items:center; gap:8px; background:var(--panel); border:1px solid var(--border); border-radius:8px; padding:6px 10px; }}
    .vx-badge {{ background:var(--cyan); color:#0b0f14; font-weight:700; padding:2px 6px; border-radius:4px; font-size:11px; }}
    select,button {{ background:#1e293b; color:var(--ink); border:1px solid #3b4656; border-radius:5px; padding:4px 8px; font-size:11px; cursor:pointer; }}
    button.on {{ border-color:var(--cyan); color:var(--cyan); background:rgba(56,232,255,0.12); }}
    #vx-meta {{ color:#94a3b8; font-family:ui-monospace,Consolas,monospace; font-size:11px; }}
  </style>
</head>
<body>
  <canvas id="vx-canvas"></canvas>
  <div id="vx-hud">
    <div class="vx-bar">
      <span class="vx-badge">2D-RLE</span>
      <strong>{_html.escape(asset_id)}</strong>
      <span id="vx-meta">{payload["partCount"]} parts · Canvas2D · drag=orbit · wheel=zoom</span>
    </div>
    <div class="vx-bar">
      <label>Clip <select id="vx-clip"></select></label>
      <label>Mood <select id="vx-mood">
        <option value="studio">Studio</option>
        <option value="noon" selected>Noon</option>
        <option value="dusk">Dusk</option>
        <option value="desert-haze">Desert Haze</option>
        <option value="cyber-night">Cyber-Night</option>
      </select></label>
      <button id="vx-light" class="on">Rim Light: ON</button>
    </div>
  </div>
  <script>
(function() {{
{safe_script}
}})();
  </script>
</body>
</html>
"""
    out_p.write_text(html_doc, encoding="utf-8")
    return {
        "file": str(out_p),
        "bytes": out_p.stat().st_size,
        "mode": "canvas2d",
        "presenter": init_presenter,
        "turntable_steps": steps,
        "asset_id": asset_id,
        "parts": payload["partCount"],
        "clips": [str(c["id"]) for c in payload["clips"]],
    }


def export_vsvox_single_html(
    vsvox_path: str | os.PathLike[str],
    out_html_path: str | os.PathLike[str],
    title: str | None = None,
    *,
    mode: str = "webgl2",
    turntable_steps: int = 48,
    view_mode: str = "final",
    depth_buckets: bool = True,
    presenter: str = "nearest",
) -> dict[str, Any]:
    """Bundle a `.vsvox` asset into one standalone `file://` HTML viewer (`webgl2` or zero-GPU `canvas2d`)."""
    mode_l = str(mode or "webgl2").strip().lower()
    if mode_l not in ("webgl2", "canvas2d"):
        raise ValueError(f"Unsupported HTML export mode '{mode}'. Expected 'webgl2' or 'canvas2d'.")
    norm_view_mode = _normalize_view_mode(view_mode)
    norm_presenter = _normalize_presenter_mode(presenter)
    vp = Path(vsvox_path).expanduser().resolve()
    if not vp.is_file():
        raise FileNotFoundError(f".vsvox file not found: {vp}")
    out_p = Path(out_html_path).expanduser().resolve()
    out_p.parent.mkdir(parents=True, exist_ok=True)

    raw_vsvox = vp.read_bytes()
    dec = decode_vsvox(raw_vsvox, build_gpu_grids=False)
    asset_id = vp.stem
    viewer_title = str(title or f"VoxelStack Viewer — {asset_id}")

    if mode_l == "canvas2d":
        return _export_vsvox_single_html_canvas2d(
            dec,
            out_p,
            asset_id=asset_id,
            viewer_title=viewer_title,
            turntable_steps=turntable_steps,
            view_mode=norm_view_mode,
            presenter=norm_presenter,
        )

    # 1. Extract the 10 required symbols from sprite_stack_runtime.js & strip `export ` on every chunk
    ssr_src = (RUNTIME_DIR / "sprite_stack_runtime.js").read_text(encoding="utf-8")
    extracted_chunks: list[str] = []
    for sym in REQUIRED_RUNTIME_SYMBOLS:
        chunk = extract_js_symbol(ssr_src, sym)
        extracted_chunks.append(_EXPORT_RE.sub("", chunk))
    ssr_bundle = "\n\n".join(extracted_chunks)

    # 2. Load & strip ES module syntax from the 3 Path B JS runtime files
    lru_bundle = _strip_es_module_syntax((RUNTIME_DIR / "voxel_atlas_lru.js").read_text(encoding="utf-8"))
    loader_bundle = _strip_es_module_syntax((RUNTIME_DIR / "vsvox_loader.js").read_text(encoding="utf-8"))
    gl_bundle = _strip_es_module_syntax((RUNTIME_DIR / "voxel_gl_runtime.js").read_text(encoding="utf-8"))

    # 3. Embed the 3 GLSL shaders + .vsvox base64
    shader_map = {
        "dda": (SHADERS_DIR / "voxel_dda.glsl").read_text(encoding="utf-8"),
        "impostor": (SHADERS_DIR / "voxel_impostor.glsl").read_text(encoding="utf-8"),
        "post": (SHADERS_DIR / "voxel_post.glsl").read_text(encoding="utf-8"),
    }
    vsvox_b64 = base64.b64encode(raw_vsvox).decode("ascii")
    can_w, can_d, can_h = dec.get("canonical_size", (16, 16, 16))
    can_dz = float(dec.get("canonical_dz", 1.0))
    light_z = round(max(6.0, float(can_h) * can_dz * 0.55), 3)
    default_elev_deg = float(dec.get("default_elev_deg", 42.8))

    viewer_bootstrap = f"""
// --- Embedded Asset & Interactive WebGL2 Viewer Bootstrap ---
const __VS_ASSET_ID = {json.dumps(asset_id)};
const __VS_VSVOX_B64 = {json.dumps(vsvox_b64)};
const __VS_SHADERS = {json.dumps(shader_map)};
const __VS_DEFAULT_ELEV_DEG = {default_elev_deg:.4f};
const __VS_CURSOR_LIGHT_Z = {light_z:.3f};
const __VS_INITIAL_VIEW_MODE = {json.dumps(norm_view_mode)};
const __VS_INITIAL_PRESENTER = {json.dumps(norm_presenter)};
const __VS_DEPTH_BUCKETS = {json.dumps(bool(depth_buckets))};
const __PRES_NAMES = ["nearest", "sharp_bilinear", "integer", "crt_subtle"];

const MOODS = {{
  studio: {{ sunAzDeg: 315, sunElevDeg: 52, sunColor: [1.0, 0.98, 0.94], ambientColor: [0.36, 0.38, 0.43], shadowStrength: 0.55, hueShiftStrength: 0.18, bloomStrength: 0.35, groundTheme: 0 }},
  noon: {{ sunAzDeg: 315, sunElevDeg: 56, sunColor: [1.0, 0.97, 0.90], ambientColor: [0.36, 0.40, 0.48], shadowStrength: 0.58, hueShiftStrength: 0.24, bloomStrength: 0.28, groundTheme: 2 }},
  dusk: {{ sunAzDeg: 245, sunElevDeg: 30, sunColor: [1.0, 0.62, 0.34], ambientColor: [0.22, 0.21, 0.34], shadowStrength: 0.65, hueShiftStrength: 0.32, bloomStrength: 0.55, groundTheme: 2 }},
  "desert-haze": {{ sunAzDeg: 305, sunElevDeg: 48, sunColor: [1.0, 0.92, 0.76], ambientColor: [0.38, 0.33, 0.28], shadowStrength: 0.56, hueShiftStrength: 0.36, bloomStrength: 0.32, groundTheme: 1 }},
  "cyber-night": {{ sunAzDeg: 215, sunElevDeg: 40, sunColor: [0.22, 0.32, 0.52], ambientColor: [0.10, 0.14, 0.23], shadowStrength: 0.42, hueShiftStrength: 0.42, bloomStrength: 0.85, groundTheme: 3 }}
}};

function _decodeB64ToBytes(b64) {{
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}}

(async function bootVoxelViewer() {{
  const canvas = document.getElementById("vx-canvas");
  const clipSel = document.getElementById("vx-clip");
  const moodSel = document.getElementById("vx-mood");
  const viewSel = document.getElementById("vx-view");
  const presenterSel = document.getElementById("vx-presenter");
  const playBtn = document.getElementById("vx-play");
  const frameScrub = document.getElementById("vx-frame");
  const frameValEl = document.getElementById("vx-frame-v");
  const fireBtn = document.getElementById("vx-fire");
  const dustBtn = document.getElementById("vx-dust");
  const lightBtn = document.getElementById("vx-light");
  const metaEl = document.getElementById("vx-meta");
  const state = {{
    assetId: __VS_ASSET_ID,
    clips: [],
    activeClip: "default",
    clipTime: 0,
    manualFrameIdx: null,
    maxFrameCount: 1,
    paused: false,
    recoilT: 0,
    muzzleFlash: 0,
    dustPreview: false,
    dustPhase: 0,
    mood: "noon",
    viewMode: __VS_INITIAL_VIEW_MODE,
    presenterMode: resolvePresenterModeInt(__VS_INITIAL_PRESENTER),
    stackGap: 0.38,
    wipeOffset: 0.0,
    depthBuckets: __VS_DEPTH_BUCKETS,
    camYawRad: 0.785398,
    elevRad: (__VS_DEFAULT_ELEV_DEG * Math.PI) / 180,
    pixelScale: 2,
    cursorLight: true,
    cursorLightColor: null,
    cursorLightIntensity: null,
    pointerActive: false,
    sx: 0,
    syUp: 0,
    partCount: 0,
    fps: 0,
    dragging: false,
    lastX: 0,
    lastY: 0,
  }};

  const showViewerError = (err) => {{
    const msg = err && err.message ? err.message : String(err);
    metaEl.textContent = `Viewer error: ${{msg}}`;
    const banner = document.createElement("div");
    banner.setAttribute("role", "alert");
    banner.style.cssText = "position:fixed;inset:0;display:flex;align-items:center;justify-content:center;padding:24px;background:rgba(13,16,22,0.94);color:#fca5a5;font:13px/1.5 ui-monospace,Consolas,monospace;text-align:center;";
    banner.textContent = `Failed to initialize WebGL2 viewer: ${{msg}}`;
    document.body.appendChild(banner);
  }};

  let renderer;
  let decoded;
  try {{
    renderer = new VoxelGLRenderer(canvas, {{ maxBakeCellsPerFrame: 12, maxBakeMsPerFrame: 2.0 }});
    await renderer.init({{
      dda: __VS_SHADERS.dda,
      impostor: __VS_SHADERS.impostor,
      post: __VS_SHADERS.post,
    }});

    const bytes = _decodeB64ToBytes(__VS_VSVOX_B64);
    decoded = await decodeVsvox(bytes);
    renderer.registerAsset(state.assetId, decoded);
  }} catch (err) {{
    if (renderer && typeof renderer.dispose === "function") renderer.dispose();
    showViewerError(err);
    return;
  }}
  let disposed = false;
  let contextLost = false;
  let rafId = null;
  state.partCount = Array.isArray(decoded.parts) ? decoded.parts.length : 0;
  state.maxFrameCount = Math.max(
    1,
    ...(Array.isArray(decoded.parts) ? decoded.parts.map((p) => Math.max(1, Number(p && p.frameCount != null ? p.frameCount : 1) | 0)) : [1])
  );

  const clipMetaList = Array.isArray(decoded.clips) && decoded.clips.length > 0
    ? decoded.clips.map((c) => ({{
        id: String(c.id || "default"),
        start: Math.max(0, Number(c.start) | 0),
        count: Math.max(1, Number(c.count) | 0),
        fps: Math.max(0.5, Number(c.fps ?? 8.0)),
        loop: c.loop !== false,
      }}))
    : [{{ id: "default", start: 0, count: state.maxFrameCount, fps: 8.0, loop: true }}];
  const rawClips = clipMetaList.map((c) => c.id);
  state.clips = rawClips;
  state.activeClip = rawClips[0];
  clipSel.innerHTML = "";
  for (const cid of rawClips) {{
    const opt = document.createElement("option");
    opt.value = cid;
    opt.textContent = cid;
    clipSel.appendChild(opt);
  }}
  clipSel.value = state.activeClip;
  if (viewSel) viewSel.value = state.viewMode;
  if (presenterSel) presenterSel.value = __PRES_NAMES[state.presenterMode];
  frameScrub.min = "0";
  frameScrub.max = String(Math.max(0, state.maxFrameCount - 1));
  frameScrub.value = "0";
  frameValEl.textContent = `0/${{state.maxFrameCount}}`;

  function getActiveClipMeta() {{
    return clipMetaList.find((c) => c.id === state.activeClip) || clipMetaList[0];
  }}

  function computeActiveFrameIdx() {{
    if (state.manualFrameIdx !== null) {{
      return Math.max(0, Math.min(state.maxFrameCount - 1, state.manualFrameIdx | 0));
    }}
    const c = getActiveClipMeta();
    const raw = Math.floor(Math.max(0, state.clipTime) * c.fps + 1e-6);
    const local = c.loop ? (raw % c.count) : Math.min(c.count - 1, raw);
    return Math.max(0, Math.min(state.maxFrameCount - 1, (c.start + local) % state.maxFrameCount));
  }}

  function resizeCanvas() {{
    const dpr = Math.max(1, Math.min(2, window.devicePixelRatio || 1));
    const w = Math.max(128, Math.floor((canvas.clientWidth || window.innerWidth) * dpr));
    const h = Math.max(128, Math.floor((canvas.clientHeight || window.innerHeight) * dpr));
    if (canvas.width !== w || canvas.height !== h) {{
      canvas.width = w;
      canvas.height = h;
    }}
  }}
  window.addEventListener("resize", resizeCanvas);
  resizeCanvas();

  function renderOnce(dtSec) {{
    if (disposed || contextLost || !renderer) return;
    resizeCanvas();
    const stepDt = Math.max(0.001, Number(dtSec) || 0.016);
    const moodCfg = MOODS[state.mood] || MOODS.noon;

    const recoilByPart = {{}};
    if (state.recoilT > 0) {{
      const u = Math.min(1, state.recoilT / 0.24);
      const kick = typeof evaluateRecoilCurve === "function"
        ? evaluateRecoilCurve(u)
        : (u < 0.16 ? 1 - Math.pow(1 - u / 0.16, 2) : 1 - Math.pow((u - 0.16) / 0.84, 3));
      const partsArr = Array.isArray(decoded.parts) ? decoded.parts : [];
      const recoilParts = partsArr.filter((p) => p && p.recoil && p.recoil.enabled);
      const targets = recoilParts.length > 0
        ? recoilParts
        : (partsArr.length > 0 ? [partsArr[partsArr.length - 1]] : []);
      for (const tp of targets) {{
        const distPx = (tp.recoil && Number.isFinite(tp.recoil.distancePx) && tp.recoil.distancePx > 0)
          ? Number(tp.recoil.distancePx)
          : 4.5;
        recoilByPart[tp.id] = {{ offsetPx: distPx * kick, aimYawRad: 0 }};
      }}
      state.recoilT += stepDt;
      if (state.recoilT >= 0.24) state.recoilT = 0;
    }}

    const frameMuzzleFlash = state.muzzleFlash;
    if (state.muzzleFlash > 0) {{
      state.muzzleFlash = Math.max(0, state.muzzleFlash - stepDt * 5.0);
    }}

    let entPitchRad = 0;
    let entRollRad = 0;
    if (state.dustPreview) {{
      state.dustPhase += stepDt;
      const maxRad = (6.5 * Math.PI) / 180;
      let pRad = Math.sin(state.dustPhase * 2.7) * maxRad;
      let rRad = Math.cos(state.dustPhase * 1.9) * maxRad;
      const mag = Math.hypot(pRad, rRad);
      if (mag > maxRad && mag > 1e-6) {{
        const s = maxRad / mag;
        pRad *= s;
        rRad *= s;
      }}
      entPitchRad = pRad;
      entRollRad = rRad;
    }}

    const curFrame = computeActiveFrameIdx();
    frameScrub.value = String(curFrame);
    frameValEl.textContent = `${{curFrame}}/${{state.maxFrameCount}}`;
    if (state.viewMode === "wipe" && !state.paused) {{
      state.wipeOffset = (state.wipeOffset + stepDt * 0.08) % 1.0;
    }}

    const pointLights = [];
    if (state.cursorLight) {{
      const sinE = Math.max(0.15, Math.sin(state.elevRad));
      const cosE = Math.cos(state.elevRad);
      const z_light = __VS_CURSOR_LIGHT_Z;
      const sx = state.pointerActive ? state.sx : 14.0;
      const syUp = state.pointerActive ? state.syUp : 6.0;
      const vrY = (z_light * cosE - syUp) / sinE;
      pointLights.push({{
        x: sx,
        y: vrY,
        z: z_light,
        radius: 110,
        r: state.cursorLightColor ? Number(state.cursorLightColor[0]) : 1.0,
        g: state.cursorLightColor ? Number(state.cursorLightColor[1]) : 0.78,
        b: state.cursorLightColor ? Number(state.cursorLightColor[2]) : 0.42,
        intensity: state.cursorLightIntensity !== null && state.cursorLightIntensity !== undefined ? state.cursorLightIntensity : (state.mood === "cyber-night" ? 2.1 : 1.35),
        viewRelative: true,
      }});
    }}
    const entityPayload = {{
      id: state.assetId,
      assetId: state.assetId,
      x: 0,
      y: 0,
      z: 0,
      yawRad: 0,
      pitchRad: entPitchRad,
      rollRad: entRollRad,
      clip: state.activeClip,
      clipTime: state.clipTime,
      recoilByPart,
      muzzleFlash: frameMuzzleFlash,
      useTeam: true,
      teamRgb: [0.18, 0.77, 0.84],
    }};
    if (state.manualFrameIdx !== null) {{
      entityPayload.frameIdx = curFrame;
    }}
    renderer.renderFrame({{
      entities: [entityPayload],
      camera: {{
        centerX: 0,
        centerY: 0,
        yawRad: state.camYawRad,
        elevRad: state.elevRad,
        pixelScale: state.pixelScale,
      }},
      lighting: {{
        sunAzDeg: moodCfg.sunAzDeg,
        sunElevDeg: moodCfg.sunElevDeg,
        sunColor: moodCfg.sunColor,
        ambientColor: moodCfg.ambientColor,
        shadowStrength: moodCfg.shadowStrength,
        hueShiftStrength: moodCfg.hueShiftStrength,
        pointLights,
      }},
      options: {{
        shadows: true,
        outlineMode: 1,
        groundTheme: moodCfg.groundTheme,
        bloomStrength: moodCfg.bloomStrength,
        viewMode: state.viewMode,
        stackGap: state.stackGap,
        wipeOffset: state.wipeOffset,
        depthBuckets: state.depthBuckets,
        presenterMode: state.presenterMode,
      }},
      dtSec: stepDt,
    }});
  }}

  window.VoxelViewer = {{
    setClip(clipId) {{
      const target = String(clipId || "default");
      if (state.clips.includes(target)) {{
        state.activeClip = target;
        state.clipTime = 0;
        state.manualFrameIdx = null;
        state.paused = false;
        playBtn.textContent = "Pause";
        clipSel.value = target;
        renderOnce(0.016);
        return true;
      }}
      return false;
    }},
    seek(timeSec) {{
      state.clipTime = Math.max(0, Number(timeSec) || 0);
      state.manualFrameIdx = null;
      state.paused = true;
      playBtn.textContent = "Play";
      renderOnce(0.016);
      return state.clipTime;
    }},
    setPlaying(playing) {{
      state.paused = !Boolean(playing);
      if (!state.paused) state.manualFrameIdx = null;
      playBtn.textContent = state.paused ? "Play" : "Pause";
      renderOnce(0.016);
      return !state.paused;
    }},
    triggerFire() {{
      state.recoilT = 0.001;
      state.muzzleFlash = 1.0;
      renderOnce(0.016);
      return true;
    }},
    setDustPreview(enabled) {{
      state.dustPreview = Boolean(enabled);
      dustBtn.classList.toggle("on", state.dustPreview);
      dustBtn.textContent = state.dustPreview ? "Tilt/Dust: ON" : "Tilt/Dust: OFF";
      renderOnce(0.016);
      return state.dustPreview;
    }},
    setMood(moodName) {{
      let key = String(moodName || "noon").toLowerCase();
      if (key === "night") key = "cyber-night";
      state.mood = MOODS[key] ? key : "noon";
      moodSel.value = state.mood;
      renderOnce(0.016);
      return state.mood;
    }},
    setViewMode(mode, opts) {{
      const s = String(mode || "final").trim().toLowerCase().replace(/-/g, "_");
      let norm = "final";
      if (s === "sprite_stack" || s === "stack") norm = "sprite_stack";
      else if (s === "normals" || s === "normal") norm = "normals";
      else if (s === "volume_ao" || s === "ao") norm = "volume_ao";
      else if (s === "wipe" || s === "diagonal_wipe") norm = "wipe";
      state.viewMode = norm;
      if (opts && typeof opts === "object") {{
        if (Number.isFinite(Number(opts.stackGap))) {{
          state.stackGap = Math.max(0, Math.min(0.75, Number(opts.stackGap)));
        }}
        if (Number.isFinite(Number(opts.wipeOffset))) {{
          state.wipeOffset = Number(opts.wipeOffset);
        }}
      }}
      if (viewSel) viewSel.value = state.viewMode;
      renderOnce(0.016);
      return state.viewMode;
    }},
    setPresenterMode(mode) {{
      state.presenterMode = resolvePresenterModeInt(mode);
      if (presenterSel) presenterSel.value = __PRES_NAMES[state.presenterMode];
      renderOnce(0.016);
      return __PRES_NAMES[state.presenterMode];
    }},
    screenToGamePx(sx, sy) {{
      const pm = state.presenterMode;
      const artW = pm === 2
        ? Math.max(1, Math.floor(canvas.width / state.pixelScale))
        : Math.max(32, Math.ceil(canvas.width / state.pixelScale));
      const artH = pm === 2
        ? Math.max(1, Math.floor(canvas.height / state.pixelScale))
        : Math.max(32, Math.ceil(canvas.height / state.pixelScale));
      return screenToGamePx(sx, sy, artW, artH, canvas.width, canvas.height, pm);
    }},
    setCursorLight(enabled, x, y, color, intensity) {{
      state.cursorLight = Boolean(enabled);
      if (Number.isFinite(x) && Number.isFinite(y)) {{
        state.pointerActive = true;
        state.sx = Number(x);
        state.syUp = Number(y);
      }}
      state.cursorLightColor = (Array.isArray(color) && color.length >= 3 && color.slice(0, 3).every(Number.isFinite))
        ? color.slice(0, 3).map((c) => Math.max(0, Math.min(1, Number(c))))
        : null;
      state.cursorLightIntensity = Number.isFinite(intensity) ? Math.max(0, Number(intensity)) : null;
      lightBtn.classList.toggle("on", state.cursorLight);
      lightBtn.textContent = state.cursorLight ? "Cursor Light: ON" : "Cursor Light: OFF";
      renderOnce(0.016);
      return state.cursorLight;
    }},
    dispose() {{
      if (disposed) return;
      disposed = true;
      if (rafId !== null) {{
        cancelAnimationFrame(rafId);
        rafId = null;
      }}
      window.removeEventListener("resize", resizeCanvas);
      window.removeEventListener("message", onMessage);
      clipSel.removeEventListener("change", onClipChange);
      moodSel.removeEventListener("change", onMoodChange);
      if (viewSel) viewSel.removeEventListener("change", onViewChange);
      if (presenterSel) presenterSel.removeEventListener("change", onPresenterChange);
      playBtn.removeEventListener("click", onPlayClick);
      frameScrub.removeEventListener("input", onFrameInput);
      fireBtn.removeEventListener("click", onFireClick);
      dustBtn.removeEventListener("click", onDustClick);
      lightBtn.removeEventListener("click", onLightClick);
      canvas.removeEventListener("pointerdown", onPointerDown);
      canvas.removeEventListener("pointermove", onPointerMove);
      canvas.removeEventListener("pointerup", onPointerUp);
      canvas.removeEventListener("pointercancel", onPointerUp);
      canvas.removeEventListener("wheel", onWheel);
      canvas.removeEventListener("webglcontextlost", onContextLost);
      canvas.removeEventListener("webglcontextrestored", onContextRestored);
      if (renderer && typeof renderer.dispose === "function") renderer.dispose();
      renderer = null;
    }},
    getMetrics() {{
      return {{
        assetId: state.assetId,
        clips: state.clips.slice(),
        activeClip: state.activeClip,
        clipTime: Number(state.clipTime.toFixed(4)),
        paused: state.paused,
        mood: state.mood,
        viewMode: state.viewMode,
        presenterMode: __PRES_NAMES[state.presenterMode],
        partCount: state.partCount,
        fps: Math.round(state.fps),
        cursorLight: state.cursorLight,
        dustPreview: state.dustPreview,
        muzzleFlash: Number(state.muzzleFlash.toFixed(4)),
      }};
    }},
  }};

  const onMessage = (ev) => {{
    const msg = ev && ev.data;
    if (!msg || msg.type !== "voxel-viewer:command") return;
    if (msg.action === "setClip") window.VoxelViewer.setClip(msg.value);
    else if (msg.action === "seek") window.VoxelViewer.seek(msg.value);
    else if (msg.action === "setPlaying") window.VoxelViewer.setPlaying(msg.value);
    else if (msg.action === "triggerFire") window.VoxelViewer.triggerFire();
    else if (msg.action === "setDustPreview") window.VoxelViewer.setDustPreview(msg.value);
    else if (msg.action === "setMood") window.VoxelViewer.setMood(msg.value);
    else if (msg.action === "setViewMode") window.VoxelViewer.setViewMode(msg.value, msg.opts);
    else if (msg.action === "setPresenterMode") window.VoxelViewer.setPresenterMode(msg.value);
    else if (msg.action === "setCursorLight") window.VoxelViewer.setCursorLight(msg.value, msg.x, msg.y, msg.color, msg.intensity);
    if (ev.source && typeof ev.source.postMessage === "function") {{
      ev.source.postMessage({{ type: "voxel-viewer:state", requestId: msg.requestId || null, metrics: window.VoxelViewer.getMetrics() }}, "*");
    }}
  }};
  const onClipChange = (e) => window.VoxelViewer.setClip(e.target.value);
  const onMoodChange = (e) => window.VoxelViewer.setMood(e.target.value);
  const onViewChange = (e) => window.VoxelViewer.setViewMode(e.target.value);
  const onPresenterChange = (e) => window.VoxelViewer.setPresenterMode(e.target.value);
  const onPlayClick = () => window.VoxelViewer.setPlaying(state.paused);
  const onFrameInput = (e) => {{
    const fv = Math.max(0, Math.min(state.maxFrameCount - 1, Math.round(Number(e.target.value) || 0)));
    const c = getActiveClipMeta();
    state.paused = true;
    playBtn.textContent = "Play";
    state.manualFrameIdx = fv;
    state.clipTime = Math.max(0, (fv - c.start) / c.fps);
    frameValEl.textContent = `${{fv}}/${{state.maxFrameCount}}`;
    renderOnce(0.016);
  }};
  const onFireClick = () => window.VoxelViewer.triggerFire();
  const onDustClick = () => window.VoxelViewer.setDustPreview(!state.dustPreview);
  const onLightClick = () => {{
    state.cursorLight = !state.cursorLight;
    lightBtn.classList.toggle("on", state.cursorLight);
    lightBtn.textContent = state.cursorLight ? "Cursor Light: ON" : "Cursor Light: OFF";
    renderOnce(0.016);
  }};
  const onPointerDown = (e) => {{
    state.dragging = true;
    state.lastX = e.clientX;
    state.lastY = e.clientY;
    canvas.setPointerCapture(e.pointerId);
  }};
  const onPointerMove = (e) => {{
    const rect = canvas.getBoundingClientRect();
    const scaleX = canvas.width / Math.max(1, rect.width);
    const scaleY = canvas.height / Math.max(1, rect.height);
    const dispX = (e.clientX - rect.left) * scaleX;
    const dispY = (e.clientY - rect.top) * scaleY;
    const artW = state.presenterMode === 2
      ? Math.max(1, Math.floor(canvas.width / state.pixelScale))
      : Math.max(32, Math.ceil(canvas.width / state.pixelScale));
    const artH = state.presenterMode === 2
      ? Math.max(1, Math.floor(canvas.height / state.pixelScale))
      : Math.max(32, Math.ceil(canvas.height / state.pixelScale));
    const mapped = screenToGamePx(dispX, dispY, artW, artH, canvas.width, canvas.height, state.presenterMode);
    if (mapped.inBounds) {{
      state.pointerActive = true;
      state.sx = mapped.gameX - artW * 0.5;
      state.syUp = artH * 0.5 - mapped.gameY;
    }}
    if (state.dragging) {{
      state.camYawRad += (e.clientX - state.lastX) * 0.012;
      state.elevRad = Math.max(0.30, Math.min(1.42, state.elevRad + (e.clientY - state.lastY) * 0.008));
      state.lastX = e.clientX;
      state.lastY = e.clientY;
    }}
  }};
  const onPointerUp = (e) => {{
    state.dragging = false;
    if (e && e.pointerId !== undefined && typeof canvas.hasPointerCapture === "function" && canvas.hasPointerCapture(e.pointerId)) {{
      canvas.releasePointerCapture(e.pointerId);
    }}
  }};
  const onWheel = (e) => {{
    e.preventDefault();
    state.pixelScale = Math.max(1, Math.min(6, state.pixelScale + (e.deltaY < 0 ? 1 : -1)));
  }};
  const onContextLost = (e) => {{
    e.preventDefault();
    contextLost = true;
    if (rafId !== null) {{
      cancelAnimationFrame(rafId);
      rafId = null;
    }}
    metaEl.textContent = "WebGL2 context lost — waiting to restore…";
  }};
  const onContextRestored = async () => {{
    if (disposed) return;
    contextLost = false;
    try {{
      if (renderer && typeof renderer.dispose === "function") renderer.dispose();
      renderer = new VoxelGLRenderer(canvas, {{ maxBakeCellsPerFrame: 12, maxBakeMsPerFrame: 2.0 }});
      await renderer.init({{
        dda: __VS_SHADERS.dda,
        impostor: __VS_SHADERS.impostor,
        post: __VS_SHADERS.post,
      }});
      renderer.registerAsset(state.assetId, decoded);
      if (!disposed && !contextLost) {{
        prevMs = performance.now();
        renderOnce(0.016);
        if (rafId === null) rafId = requestAnimationFrame(tick);
      }}
    }} catch (err) {{
      showViewerError(err);
    }}
  }};

  window.addEventListener("message", onMessage);
  clipSel.addEventListener("change", onClipChange);
  moodSel.addEventListener("change", onMoodChange);
  if (viewSel) viewSel.addEventListener("change", onViewChange);
  if (presenterSel) presenterSel.addEventListener("change", onPresenterChange);
  playBtn.addEventListener("click", onPlayClick);
  frameScrub.addEventListener("input", onFrameInput);
  fireBtn.addEventListener("click", onFireClick);
  dustBtn.addEventListener("click", onDustClick);
  lightBtn.addEventListener("click", onLightClick);
  canvas.addEventListener("pointerdown", onPointerDown);
  canvas.addEventListener("pointermove", onPointerMove);
  canvas.addEventListener("pointerup", onPointerUp);
  canvas.addEventListener("pointercancel", onPointerUp);
  canvas.addEventListener("wheel", onWheel, {{ passive: false }});
  canvas.addEventListener("webglcontextlost", onContextLost);
  canvas.addEventListener("webglcontextrestored", onContextRestored);

  let prevMs = performance.now();
  let fpsAccum = 0;
  let fpsFrames = 0;
  function tick(nowMs) {{
    if (disposed || contextLost) return;
    const dt = Math.min(0.1, Math.max(0.001, (nowMs - prevMs) * 0.001));
    prevMs = nowMs;
    if (!state.paused) state.clipTime += dt;
    fpsAccum += dt;
    fpsFrames += 1;
    if (fpsAccum >= 0.4) {{
      state.fps = fpsFrames / fpsAccum;
      fpsAccum = 0;
      fpsFrames = 0;
      metaEl.textContent = `${{state.partCount}} parts · ${{Math.round(state.fps)}} fps · ${{state.pixelScale}}x`;
    }}
    renderOnce(dt);
    rafId = requestAnimationFrame(tick);
  }}
  renderOnce(0.016);
  rafId = requestAnimationFrame(tick);
}})();
"""

    combined_script = "\n\n".join(
        [
            ssr_bundle,
            lru_bundle,
            loader_bundle,
            gl_bundle,
            viewer_bootstrap,
        ]
    )
    safe_script = _escape_script_close(combined_script)
    safe_title = _html.escape(viewer_title, quote=True)

    html_doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{safe_title}</title>
  <style>
    :root {{ --bg:#0d1016; --panel:rgba(15,20,28,0.88); --border:#2b3442; --cyan:#38e8ff; --amber:#f59e0b; --ink:#edf2f7; }}
    * {{ box-sizing:border-box; }}
    html,body {{ margin:0; padding:0; width:100%; height:100%; overflow:hidden; background:var(--bg); color:var(--ink); font-family:system-ui,-apple-system,sans-serif; font-size:12px; }}
    #vx-canvas {{ width:100%; height:100%; display:block; cursor:grab; image-rendering:pixelated; }}
    #vx-hud {{ position:fixed; top:10px; left:10px; right:10px; display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:8px; pointer-events:none; }}
    .vx-bar {{ pointer-events:auto; display:flex; flex-wrap:wrap; align-items:center; gap:8px; background:var(--panel); border:1px solid var(--border); border-radius:8px; padding:6px 10px; backdrop-filter:blur(6px); }}
    .vx-badge {{ background:var(--amber); color:#0b0f14; font-weight:700; padding:2px 6px; border-radius:4px; font-size:11px; }}
    select,button {{ background:#1e293b; color:var(--ink); border:1px solid #3b4656; border-radius:5px; padding:4px 8px; font-size:11px; cursor:pointer; }}
    button.on {{ border-color:var(--cyan); color:var(--cyan); background:rgba(56,232,255,0.12); }}
    #vx-frame {{ width:84px; vertical-align:middle; accent-color:var(--cyan); }}
    #vx-frame-v {{ color:#94a3b8; font-family:ui-monospace,Consolas,monospace; font-size:11px; min-width:30px; display:inline-block; }}
    #vx-meta {{ color:#94a3b8; font-family:ui-monospace,Consolas,monospace; font-size:11px; }}
  </style>
</head>
<body>
  <canvas id="vx-canvas"></canvas>
  <div id="vx-hud">
    <div class="vx-bar">
      <span class="vx-badge">VSVX</span>
      <strong>{_html.escape(asset_id)}</strong>
      <span id="vx-meta">{len(dec.get("parts") or [])} parts · drag=orbit · wheel=zoom</span>
    </div>
    <div class="vx-bar">
      <button id="vx-play">Pause</button>
      <label>Clip <select id="vx-clip"></select></label>
      <label>Frame <input id="vx-frame" type="range" min="0" max="0" step="1" value="0" /> <span id="vx-frame-v">0/1</span></label>
      <label>View <select id="vx-view">
        <option value="final"{" selected" if norm_view_mode == "final" else ""}>Final</option>
        <option value="sprite_stack"{" selected" if norm_view_mode == "sprite_stack" else ""}>Sprite Stack</option>
        <option value="normals"{" selected" if norm_view_mode == "normals" else ""}>Normals</option>
        <option value="volume_ao"{" selected" if norm_view_mode == "volume_ao" else ""}>Volume AO</option>
        <option value="wipe"{" selected" if norm_view_mode == "wipe" else ""}>Diagonal Wipe</option>
      </select></label>
      <label>Present <select id="vx-presenter">
        <option value="nearest"{" selected" if norm_presenter == "nearest" else ""}>Nearest</option>
        <option value="sharp_bilinear"{" selected" if norm_presenter == "sharp_bilinear" else ""}>Sharp Bilinear</option>
        <option value="integer"{" selected" if norm_presenter == "integer" else ""}>Integer</option>
        <option value="crt_subtle"{" selected" if norm_presenter == "crt_subtle" else ""}>CRT Subtle</option>
      </select></label>
      <label>Mood <select id="vx-mood">
        <option value="studio">Studio</option>
        <option value="noon" selected>Noon</option>
        <option value="dusk">Dusk</option>
        <option value="desert-haze">Desert Haze</option>
        <option value="cyber-night">Cyber-Night</option>
      </select></label>
      <button id="vx-fire">Fire 6-DOF Recoil</button>
      <button id="vx-dust">Tilt/Dust: OFF</button>
      <button id="vx-light" class="on">Cursor Light: ON</button>
    </div>
  </div>
  <script>
(function() {{
{safe_script}
}})();
  </script>
</body>
</html>
"""
    out_p.write_text(html_doc, encoding="utf-8")
    return {
        "file": str(out_p),
        "bytes": out_p.stat().st_size,
        "mode": "webgl2",
        "presenter": norm_presenter,
        "asset_id": asset_id,
        "parts": len(dec.get("parts") or []),
        "clips": [str(c.get("id", "default")) for c in (dec.get("clips") or [])],
    }
