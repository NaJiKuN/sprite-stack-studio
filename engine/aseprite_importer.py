"""Pure-Python Native Binary `.aseprite` / `.ase` Reader, Writer, and Lossless `.vsvox` Bridge.

Implements Commit 4A (Path A Bidirectional Closure) using pure Python (`struct + zlib + numpy`):
- Binary `.aseprite` (`0xA5E0` header, `0xF1FA` frames) reader & writer:
  - `32-bit RGBA`, `16-bit Grayscale`, and `8-bit Indexed` (`0x2019` / `0x0004` / `0x0011` palette)
  - `Raw (0)`, `Linked (1)`, and `Compressed (2)` cels (`0x2005`)
  - Hierarchical `Group Layer` (`0x2004`) visibility (`flags & 1`) and `layer.opacity * cel.opacity`
  - Frame-0 `0x2018 Tags` as sole source of truth for animation `clips`
  - Reorder-proof hidden `@meta` layer (`0x2020 User Data` JSON) scanned by name regardless of index
- RGBA-safe `@team` / `@emissive` decoding, exact RGB LUT / grayscale `@material` decoding,
  un-flipped Y-consistent `occ[z, row_y, col_x]` coordinates, `@pivot` pixel support,
  solid `interior_rgb` fill on `occ & ~skin`, `ao_baked` Zero-AO^2 guard, and shift-free
  `pivot'_p = pivot_meta + (origin_canvas_i - [x'_0, y'_0, z'_0])` reconstruction.
"""

from __future__ import annotations

import json
import struct
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np

from .distance_field import extract_skin_mask
from .maps import compute_sdf_normals, compute_voxel_ao
from .materials import (
    classify_material_ids,
    decode_material_map_rgba,
    encode_material_preview_rgba,
)
from .vsvox import (
    MAX_ANIM_FRAMES,
    MAX_STACKED_Z,
    VsvoxFrameData,
    VsvoxPartData,
    decode_vsvox,
    encode_vsvox,
)

ASE_MAGIC = 0xA5E0
ASE_FRAME_MAGIC = 0xF1FA

MAX_PALETTE_SIZE = 65536
MAX_CEL_DIM = 4096
MAX_CEL_BYTES = 64 * 1024 * 1024
MAX_ASE_FRAMES = 4096

CHUNK_OLD_PALETTE_4 = 0x0004
CHUNK_OLD_PALETTE_11 = 0x0011
CHUNK_LAYER = 0x2004
CHUNK_CEL = 0x2005
CHUNK_COLOR_PROFILE = 0x2007
CHUNK_TAGS = 0x2018
CHUNK_PALETTE = 0x2019
CHUNK_USER_DATA = 0x2020

LAYER_FLAG_VISIBLE = 1
LAYER_FLAG_EDITABLE = 2
LAYER_FLAG_BACKGROUND = 8
LAYER_FLAG_REFERENCE = 64

LAYER_TYPE_NORMAL = 0
LAYER_TYPE_GROUP = 1
LAYER_TYPE_TILEMAP = 2

CEL_TYPE_RAW = 0
CEL_TYPE_LINKED = 1
CEL_TYPE_COMPRESSED = 2

_DEFAULT_CLIP_META: dict[str, dict[str, Any]] = {
    "idle": {"fps": 4.0, "loop": True, "shadow_stride": 2},
    "walk": {"fps": 10.0, "loop": True, "shadow_stride": 2},
    "run": {"fps": 12.0, "loop": True, "shadow_stride": 2},
    "fire": {"fps": 10.0, "loop": True, "shadow_stride": 1},
    "attack": {"fps": 10.0, "loop": True, "shadow_stride": 1},
    "die": {"fps": 8.0, "loop": False, "shadow_stride": 1},
    "death": {"fps": 8.0, "loop": False, "shadow_stride": 1},
}

_HEADER_FMT = "<IHHHHHIHIIB3sHBBhhHH84s"
_HEADER_SIZE = struct.calcsize(_HEADER_FMT)
assert _HEADER_SIZE == 128

_FRAME_HDR_FMT = "<IHHH2sI"
_FRAME_HDR_SIZE = struct.calcsize(_FRAME_HDR_FMT)
assert _FRAME_HDR_SIZE == 16

_CEL_HDR_FMT = "<HhhBH7s"
_CEL_HDR_SIZE = struct.calcsize(_CEL_HDR_FMT)
assert _CEL_HDR_SIZE == 16


@dataclass
class AseLayer:
    index: int
    flags: int
    layer_type: int
    child_level: int
    blend_mode: int
    opacity: int
    name: str
    effective_visible: bool = True
    effective_opacity: float = 1.0
    parent_index: int = -1
    user_data_text: str = ""
    user_data_color: tuple[int, int, int, int] | None = None


@dataclass
class AseCel:
    frame_idx: int
    layer_idx: int
    x_pos: int
    y_pos: int
    opacity: int
    cel_type: int
    width: int = 0
    height: int = 0
    raw_pixels: bytes = b""
    linked_frame: int = -1


@dataclass
class AseTag:
    name: str
    from_frame: int
    to_frame: int
    direction: int = 0
    repeat: int = 0


@dataclass
class AseDocument:
    width: int
    height: int
    color_depth: int
    flags: int
    num_frames: int
    transparent_index: int
    grid_w: int
    grid_h: int
    frame_durations_ms: list[int]
    layers: list[AseLayer]
    tags: list[AseTag]
    palette: np.ndarray  # (N, 4) uint8
    cels: list[dict[int, AseCel]] = field(default_factory=list)  # per frame: layer_idx -> AseCel


def _read_ase_str(buf: bytes, off: int) -> tuple[str, int]:
    if off + 2 > len(buf):
        return ("", len(buf))
    (ln,) = struct.unpack_from("<H", buf, off)
    off += 2
    end = min(len(buf), off + ln)
    return (buf[off:end].decode("utf-8", errors="replace"), end)


def _pack_ase_str(s: str) -> bytes:
    raw = str(s or "").encode("utf-8")[:65535]
    return struct.pack("<H", len(raw)) + raw


def read_aseprite(path_or_bytes: str | Path | bytes | bytearray | memoryview) -> AseDocument:
    """Parse a binary `.aseprite` / `.ase` file into an `AseDocument`."""
    if isinstance(path_or_bytes, (bytes, bytearray, memoryview)):
        buf = bytes(path_or_bytes)
    else:
        buf = Path(path_or_bytes).read_bytes()

    if len(buf) < _HEADER_SIZE:
        raise ValueError(f"Buffer too small for Aseprite header: {len(buf)} < 128")

    (
        _file_size,
        magic,
        num_frames,
        width,
        height,
        color_depth,
        flags,
        _speed,
        _zero1,
        _zero2,
        transparent_index,
        _ign3,
        num_colors,
        _px_w,
        _px_h,
        _grid_x,
        _grid_y,
        grid_w,
        grid_h,
        _res84,
    ) = struct.unpack_from(_HEADER_FMT, buf, 0)

    if magic != ASE_MAGIC:
        raise ValueError(f"Invalid Aseprite magic 0x{magic:04X} (expected 0xA5E0)")
    if color_depth not in (32, 16, 8):
        raise ValueError(f"Unsupported Aseprite color_depth={color_depth} (expected 32, 16, or 8)")
    if int(width) < 1 or int(width) > MAX_CEL_DIM or int(height) < 1 or int(height) > MAX_CEL_DIM:
        raise ValueError(
            f"Invalid Aseprite canvas dimensions: {int(width)}x{int(height)} (must be 1..{MAX_CEL_DIM})"
        )
    bpp = color_depth // 8

    pal_len = max(256, int(num_colors) if num_colors > 0 else 256)
    palette = np.zeros((pal_len, 4), dtype=np.uint8)
    palette[:, 3] = 255

    has_layer_opacity = bool(flags & 1)
    layers: list[AseLayer] = []
    tags: list[AseTag] = []
    frame_durations: list[int] = []
    cels_per_frame: list[dict[int, AseCel]] = []

    if int(num_frames) > MAX_ASE_FRAMES:
        raise ValueError(f"Aseprite num_frames={int(num_frames)} exceeds cap ({MAX_ASE_FRAMES})")

    off = _HEADER_SIZE
    for f_idx in range(int(num_frames)):
        if off + _FRAME_HDR_SIZE > len(buf):
            raise ValueError(
                f"Truncated Aseprite frame header at frame {f_idx}/{int(num_frames)} (offset {off}, len {len(buf)})"
            )
        f_bytes, f_magic, old_chunks, duration_ms, _f_res, new_chunks = struct.unpack_from(
            _FRAME_HDR_FMT, buf, off
        )
        if f_magic != ASE_FRAME_MAGIC:
            raise ValueError(f"Invalid frame {f_idx} magic 0x{f_magic:04X} at offset {off}")
        if int(f_bytes) < _FRAME_HDR_SIZE or off + int(f_bytes) > len(buf):
            raise ValueError(
                f"Corrupt Aseprite frame byte length {int(f_bytes)} in frame {f_idx} at offset {off} (len {len(buf)})"
            )
        chunk_count = int(new_chunks) if int(new_chunks) != 0 else int(old_chunks)
        frame_end = off + int(f_bytes)
        c_off = off + _FRAME_HDR_SIZE
        frame_durations.append(int(duration_ms))
        f_cels: dict[int, AseCel] = {}

        last_chunk_type = 0
        last_layer_idx = -1

        for _ in range(chunk_count):
            if c_off + 6 > frame_end:
                raise ValueError(
                    f"Truncated Aseprite chunk header in frame {f_idx} at offset {c_off} (frame_end {frame_end})"
                )
            chunk_sz, chunk_type = struct.unpack_from("<IH", buf, c_off)
            if chunk_sz < 6:
                raise ValueError(
                    f"Invalid Aseprite chunk size {chunk_sz} (< 6) in frame {f_idx} at offset {c_off}"
                )
            if c_off + int(chunk_sz) > frame_end:
                raise ValueError(
                    f"Aseprite chunk size {chunk_sz} exceeds frame {f_idx} bounds "
                    f"(offset {c_off}, frame_end {frame_end})"
                )
            data_start = c_off + 6
            data_end = c_off + int(chunk_sz)

            if chunk_type == CHUNK_LAYER:
                if data_start + 16 > data_end:
                    raise ValueError(f"Truncated Aseprite layer chunk in frame {f_idx} at offset {c_off}")
                l_flags, l_type, c_level, _dw, _dh, blend_mode, l_op, _l_res = struct.unpack_from(
                    "<HHHHHHB3s", buf, data_start
                )
                l_name, _ = _read_ase_str(buf, data_start + 16)
                layer_idx = len(layers)
                layers.append(
                    AseLayer(
                        index=layer_idx,
                        flags=int(l_flags),
                        layer_type=int(l_type),
                        child_level=int(c_level),
                        blend_mode=int(blend_mode),
                        opacity=int(l_op) if has_layer_opacity else 255,
                        name=l_name,
                    )
                )
                last_layer_idx = layer_idx

            elif chunk_type == CHUNK_USER_DATA:
                if data_start + 4 > data_end:
                    raise ValueError(f"Truncated Aseprite user data chunk in frame {f_idx} at offset {c_off}")
                (ud_flags,) = struct.unpack_from("<I", buf, data_start)
                u_off = data_start + 4
                ud_text = ""
                ud_color: tuple[int, int, int, int] | None = None
                if ud_flags & 1:
                    ud_text, u_off = _read_ase_str(buf, u_off)
                if (ud_flags & 2) and u_off + 4 <= data_end:
                    r, g, b, a = struct.unpack_from("<4B", buf, u_off)
                    ud_color = (int(r), int(g), int(b), int(a))
                    u_off += 4
                if last_chunk_type == CHUNK_LAYER and 0 <= last_layer_idx < len(layers):
                    layers[last_layer_idx].user_data_text = ud_text
                    layers[last_layer_idx].user_data_color = ud_color

            elif chunk_type == CHUNK_PALETTE:
                if data_start + 20 > data_end:
                    raise ValueError(f"Truncated Aseprite palette chunk in frame {f_idx} at offset {c_off}")
                new_sz, first_i, last_i, _p_res = struct.unpack_from("<III8s", buf, data_start)
                if new_sz > MAX_PALETTE_SIZE:
                    raise ValueError("Aseprite palette size exceeds cap")
                if new_sz > 0:
                    if not (first_i <= last_i < new_sz):
                        raise ValueError("Aseprite palette size exceeds cap")
                elif not (first_i <= last_i < len(palette)):
                    raise ValueError("Aseprite palette size exceeds cap")
                need_len = max(len(palette), int(new_sz), int(last_i) + 1)
                if need_len > MAX_PALETTE_SIZE:
                    raise ValueError("Aseprite palette size exceeds cap")
                if need_len > len(palette):
                    new_pal = np.zeros((need_len, 4), dtype=np.uint8)
                    new_pal[:, 3] = 255
                    new_pal[: len(palette)] = palette
                    palette = new_pal
                p_off = data_start + 20
                for pi in range(int(first_i), int(last_i) + 1):
                    if p_off + 6 > data_end:
                        break
                    e_flags, pr, pg, pb, pa = struct.unpack_from("<H4B", buf, p_off)
                    p_off += 6
                    palette[pi] = (pr, pg, pb, pa)
                    if e_flags & 1:
                        _ename, p_off = _read_ase_str(buf, p_off)

            elif chunk_type in (CHUNK_OLD_PALETTE_4, CHUNK_OLD_PALETTE_11):
                if data_start + 2 > data_end:
                    raise ValueError(f"Truncated Aseprite old palette chunk in frame {f_idx} at offset {c_off}")
                (n_pkts,) = struct.unpack_from("<H", buf, data_start)
                p_off = data_start + 2
                pal_cursor = 0
                scale = 255.0 / 63.0 if chunk_type == CHUNK_OLD_PALETTE_11 else 1.0
                for _pi in range(int(n_pkts)):
                    if p_off + 2 > data_end:
                        break
                    skip_cnt, n_cols = struct.unpack_from("<BB", buf, p_off)
                    p_off += 2
                    pal_cursor += int(skip_cnt)
                    cnt = 256 if n_cols == 0 else int(n_cols)
                    for _ci in range(cnt):
                        if p_off + 3 > data_end:
                            break
                        pr, pg, pb = struct.unpack_from("<3B", buf, p_off)
                        p_off += 3
                        if pal_cursor < len(palette):
                            palette[pal_cursor] = (
                                int(round(pr * scale)),
                                int(round(pg * scale)),
                                int(round(pb * scale)),
                                255,
                            )
                        pal_cursor += 1

            elif chunk_type == CHUNK_TAGS and f_idx == 0:
                if data_start + 10 > data_end:
                    raise ValueError(f"Truncated Aseprite tags chunk in frame {f_idx} at offset {c_off}")
                num_tags, _t_res = struct.unpack_from("<H8s", buf, data_start)
                t_off = data_start + 10
                for _ti in range(int(num_tags)):
                    if t_off + 17 > data_end:
                        break
                    t_from, t_to, t_dir, t_rep, _tr6, _tr3, _tx1 = struct.unpack_from(
                        "<HHBH6s3sB", buf, t_off
                    )
                    t_off += 17
                    t_name, t_off = _read_ase_str(buf, t_off)
                    lo_f = min(int(t_from), int(t_to))
                    hi_f = max(int(t_from), int(t_to))
                    tags.append(
                        AseTag(
                            name=t_name,
                            from_frame=lo_f,
                            to_frame=hi_f,
                            direction=int(t_dir),
                            repeat=int(t_rep),
                        )
                    )

            elif chunk_type == CHUNK_CEL:
                if data_start + _CEL_HDR_SIZE > data_end:
                    raise ValueError(f"Truncated Aseprite cel header in frame {f_idx} at offset {c_off}")
                c_layer, c_x, c_y, c_op, c_type, _c_res = struct.unpack_from(
                    _CEL_HDR_FMT, buf, data_start
                )
                c_body = data_start + _CEL_HDR_SIZE
                if c_type == CEL_TYPE_RAW and c_body + 4 <= data_end:
                    cw, ch = struct.unpack_from("<HH", buf, c_body)
                    if cw <= 0 or ch <= 0 or cw > MAX_CEL_DIM or ch > MAX_CEL_DIM:
                        raise ValueError(f"Invalid Aseprite raw cel dimensions: {cw}x{ch} (max {MAX_CEL_DIM})")
                    expected_len = int(cw) * int(ch) * bpp
                    if expected_len > MAX_CEL_BYTES:
                        raise ValueError(f"Aseprite raw cel byte size exceeds cap: {expected_len} > {MAX_CEL_BYTES}")
                    raw_px = buf[c_body + 4 : data_end]
                    if len(raw_px) < expected_len:
                        raise ValueError(
                            f"Truncated raw Aseprite cel payload: got {len(raw_px)} B, expected >= {expected_len} B"
                        )
                    f_cels[int(c_layer)] = AseCel(
                        frame_idx=f_idx,
                        layer_idx=int(c_layer),
                        x_pos=int(c_x),
                        y_pos=int(c_y),
                        opacity=int(c_op),
                        cel_type=CEL_TYPE_RAW,
                        width=int(cw),
                        height=int(ch),
                        raw_pixels=raw_px,
                    )
                elif c_type == CEL_TYPE_LINKED and c_body + 2 <= data_end:
                    (link_f,) = struct.unpack_from("<H", buf, c_body)
                    f_cels[int(c_layer)] = AseCel(
                        frame_idx=f_idx,
                        layer_idx=int(c_layer),
                        x_pos=int(c_x),
                        y_pos=int(c_y),
                        opacity=int(c_op),
                        cel_type=CEL_TYPE_LINKED,
                        linked_frame=int(link_f),
                    )
                elif c_type == CEL_TYPE_COMPRESSED and c_body + 4 <= data_end:
                    cw, ch = struct.unpack_from("<HH", buf, c_body)
                    if cw <= 0 or ch <= 0 or cw > MAX_CEL_DIM or ch > MAX_CEL_DIM:
                        raise ValueError(
                            f"Invalid Aseprite compressed cel dimensions: {cw}x{ch} (max {MAX_CEL_DIM})"
                        )
                    expected_len = int(cw) * int(ch) * bpp
                    if expected_len > MAX_CEL_BYTES:
                        raise ValueError(
                            f"Aseprite compressed cel byte size exceeds cap: {expected_len} > {MAX_CEL_BYTES}"
                        )
                    comp_slice = buf[c_body + 4 : data_end]
                    try:
                        dobj = zlib.decompressobj()
                        raw_px = dobj.decompress(comp_slice, expected_len + 1)
                        if dobj.unconsumed_tail or len(raw_px) > expected_len:
                            raise ValueError(
                                f"Compressed Aseprite cel payload exceeds expected size ({expected_len} B)"
                            )
                        raw_px += dobj.flush()
                    except zlib.error as exc:
                        raise ValueError(f"Corrupt compressed Aseprite cel payload: {exc}") from exc
                    if len(raw_px) != expected_len:
                        raise ValueError(
                            f"Compressed Aseprite cel payload size mismatch: got {len(raw_px)} B, expected {expected_len} B"
                        )
                    f_cels[int(c_layer)] = AseCel(
                        frame_idx=f_idx,
                        layer_idx=int(c_layer),
                        x_pos=int(c_x),
                        y_pos=int(c_y),
                        opacity=int(c_op),
                        cel_type=CEL_TYPE_COMPRESSED,
                        width=int(cw),
                        height=int(ch),
                        raw_pixels=raw_px,
                    )

            last_chunk_type = int(chunk_type)
            c_off = data_end

        cels_per_frame.append(f_cels)
        off = frame_end

    # Propagate hierarchical Group visibility (`flags & 1`) and opacity down `child_level`
    ancestors: list[AseLayer] = []
    for lyr in layers:
        lvl = max(0, int(lyr.child_level))
        if lvl < len(ancestors):
            ancestors = ancestors[:lvl]
        lyr_vis = bool(lyr.flags & LAYER_FLAG_VISIBLE)
        lyr_op = float(lyr.opacity) / 255.0
        if lvl > 0 and ancestors:
            parent = ancestors[-1]
            lyr.parent_index = parent.index
            lyr.effective_visible = parent.effective_visible and lyr_vis
            lyr.effective_opacity = parent.effective_opacity * lyr_op
        else:
            lyr.parent_index = -1
            lyr.effective_visible = lyr_vis
            lyr.effective_opacity = lyr_op
        ancestors.append(lyr)

    return AseDocument(
        width=int(width),
        height=int(height),
        color_depth=int(color_depth),
        flags=int(flags),
        num_frames=int(num_frames),
        transparent_index=int(transparent_index),
        grid_w=int(grid_w),
        grid_h=int(grid_h),
        frame_durations_ms=frame_durations,
        layers=layers,
        tags=tags,
        palette=palette,
        cels=cels_per_frame,
    )


def _resolve_cel_pixels(doc: AseDocument, frame_idx: int, layer_idx: int) -> AseCel | None:
    """Resolve `CEL_TYPE_LINKED` chains safely."""
    visited: set[int] = set()
    cur_f = frame_idx
    while 0 <= cur_f < len(doc.cels):
        if cur_f in visited:
            return None
        visited.add(cur_f)
        cel = doc.cels[cur_f].get(layer_idx)
        if cel is None:
            return None
        if cel.cel_type != CEL_TYPE_LINKED:
            return cel
        cur_f = cel.linked_frame
    return None


def _rasterize_layer_frame_rgba(doc: AseDocument, frame_idx: int, layer: AseLayer) -> np.ndarray:
    """Render a single layer's cel at `frame_idx` onto `(height, width, 4)` uint8 RGBA with opacity."""
    canvas = np.zeros((doc.height, doc.width, 4), dtype=np.uint8)
    cel_orig = doc.cels[frame_idx].get(layer.index) if 0 <= frame_idx < len(doc.cels) else None
    cel = _resolve_cel_pixels(doc, frame_idx, layer.index)
    if cel is None or cel.width <= 0 or cel.height <= 0:
        return canvas

    cw, ch = cel.width, cel.height
    bpp = doc.color_depth // 8
    need = cw * ch * bpp
    if len(cel.raw_pixels) < need:
        return canvas

    if doc.color_depth == 32:
        src = np.frombuffer(cel.raw_pixels[:need], dtype=np.uint8).reshape((ch, cw, 4)).copy()
    elif doc.color_depth == 16:
        ga = np.frombuffer(cel.raw_pixels[:need], dtype=np.uint8).reshape((ch, cw, 2))
        src = np.empty((ch, cw, 4), dtype=np.uint8)
        src[..., 0] = ga[..., 0]
        src[..., 1] = ga[..., 0]
        src[..., 2] = ga[..., 0]
        src[..., 3] = ga[..., 1]
    else:  # 8-bit Indexed
        idxs = np.frombuffer(cel.raw_pixels[:need], dtype=np.uint8).reshape((ch, cw))
        safe_idx = np.clip(idxs.astype(np.int32), 0, len(doc.palette) - 1)
        src = doc.palette[safe_idx].copy()
        if not (layer.flags & LAYER_FLAG_BACKGROUND):
            src[idxs == doc.transparent_index, :] = 0

    cel_op = cel_orig.opacity if cel_orig is not None else cel.opacity
    eff_op = float(layer.effective_opacity) * (float(cel_op) / 255.0)
    if eff_op < 0.999:
        src[..., 3] = np.clip(np.round(src[..., 3].astype(np.float32) * eff_op), 0, 255).astype(np.uint8)

    # Clip cel rect [x0, x1) x [y0, y1) against canvas [0, width) x [0, height)
    x0 = cel.x_pos
    y0 = cel.y_pos
    x1 = x0 + cw
    y1 = y0 + ch
    dx0 = max(0, x0)
    dy0 = max(0, y0)
    dx1 = min(doc.width, x1)
    dy1 = min(doc.height, y1)
    if dx0 >= dx1 or dy0 >= dy1:
        return canvas

    sx0 = dx0 - x0
    sy0 = dy0 - y0
    sx1 = sx0 + (dx1 - dx0)
    sy1 = sy0 + (dy1 - dy0)
    canvas[dy0:dy1, dx0:dx1] = src[sy0:sy1, sx0:sx1]
    return canvas


def _composite_straight_alpha(layers_rgba: list[np.ndarray]) -> np.ndarray:
    """Porter-Duff `over` composite of bottom-to-top straight-alpha RGBA images."""
    if not layers_rgba:
        raise ValueError("Need at least one layer to composite")
    if len(layers_rgba) == 1:
        return np.ascontiguousarray(layers_rgba[0], dtype=np.uint8)

    out = layers_rgba[0].astype(np.float32)
    out[..., :3] *= 1.0 / 255.0
    out[..., 3] *= 1.0 / 255.0

    for nxt in layers_rgba[1:]:
        src = nxt.astype(np.float32) * (1.0 / 255.0)
        sa = src[..., 3]
        da = out[..., 3]
        oa = sa + da * (1.0 - sa)
        safe_oa = np.maximum(oa, 1e-6)
        out[..., :3] = (
            src[..., :3] * sa[..., None] + out[..., :3] * (da * (1.0 - sa))[..., None]
        ) / safe_oa[..., None]
        out[..., 3] = oa

    return np.clip(np.round(out * 255.0), 0.0, 255.0).astype(np.uint8)


def _unslice_canvas(
    canvas_rgba: np.ndarray,
    slice_w: int,
    slice_h: int,
    z_order: str = "bottom-to-top",
) -> np.ndarray:
    """Convert a 2D slice strip `(slice_h, Z * slice_w, 4)` into `(Z, slice_h, slice_w, 4)`."""
    h, w, _ = canvas_rgba.shape
    cols = max(1, w // slice_w)
    slices = [canvas_rgba[:slice_h, c * slice_w : (c + 1) * slice_w, :] for c in range(cols)]
    if str(z_order).strip().lower() == "top-to-bottom":
        slices.reverse()
    return np.stack(slices, axis=0)


def _decode_mask_stack(
    ch_stack_rgba: np.ndarray,
    occ_stack: np.ndarray,
    color_depth: int,
) -> np.ndarray:
    """RGBA-safe `@team` / `@emissive` mask decoding across a `(Z, D, W, 4)` layer stack.

    In `32-bit RGBA`, uses `alpha / 255.0` (so saturated `#1e3a8a` at `alpha = 255` decodes
    `1.0`), falling back to `max(R, G, B) / 255.0` STRICTLY when `color_depth == 8` (Indexed)
    OR when the entire layer is opaque (`np.all(alpha >= 250)`).
    """
    alpha = ch_stack_rgba[..., 3]
    if color_depth == 8:
        lum = np.max(ch_stack_rgba[..., :3].astype(np.float32), axis=-1) * (1.0 / 255.0)
        op_f = alpha.astype(np.float32) * (1.0 / 255.0)
        return np.where(occ_stack & (alpha > 0), lum * op_f, 0.0).astype(np.float32)
    if bool(np.all(alpha >= 250)):
        lum = np.max(ch_stack_rgba[..., :3].astype(np.float32), axis=-1) * (1.0 / 255.0)
        return np.where(occ_stack, lum, 0.0).astype(np.float32)
    return np.where(occ_stack, alpha.astype(np.float32) * (1.0 / 255.0), 0.0).astype(np.float32)


def _decode_normal_stack(norm_rgba: np.ndarray, normal_conv: str = "opengl") -> np.ndarray:
    nf = norm_rgba[..., :3].astype(np.float32) * (2.0 / 255.0) - 1.0
    if str(normal_conv).strip().lower() == "directx":
        nf[..., 1] = -nf[..., 1]
    n_len = np.sqrt(np.sum(nf * nf, axis=-1, keepdims=True))
    return np.where(n_len > 1e-4, nf / np.maximum(n_len, 1e-4), np.array([0.0, 0.0, 1.0], dtype=np.float32))


def _special_channel(name: str) -> str | None:
    low = name.strip().lower()
    if low == "@meta":
        return "meta"
    if low in ("@normal", "@normals"):
        return "normal"
    if low in ("@emissive", "@em"):
        return "emissive"
    if low in ("@team", "@team_mask"):
        return "team"
    if low in ("@material", "@mat"):
        return "material"
    if low == "@pivot":
        return "pivot"
    if low.startswith("@"):
        return "other_at"
    return None


def _infer_slice_size(doc: AseDocument, meta_json: dict[str, Any] | None, slice_size: tuple[int, int] | None) -> tuple[int, int]:
    if slice_size is not None:
        return (max(1, int(slice_size[0])), max(1, int(slice_size[1])))
    if meta_json and isinstance(meta_json.get("slice_size"), (list, tuple)) and len(meta_json["slice_size"]) >= 2:
        sw = max(1, int(meta_json["slice_size"][0]))
        sh = max(1, int(meta_json["slice_size"][1]))
        return (sw, sh)
    if doc.grid_w > 0 and doc.grid_h > 0 and doc.width % doc.grid_w == 0 and doc.height >= doc.grid_h:
        return (int(doc.grid_w), int(doc.grid_h))
    sh = max(1, doc.height)
    sw = sh if (doc.width % sh == 0) else max(1, doc.width)
    return (sw, sh)


def import_aseprite_to_vsvox(
    input_path: str | Path,
    *,
    asset_id: str | None = None,
    part_id: str = "base_hull",
    slice_size: tuple[int, int] | None = None,
    z_order: str = "bottom-to-top",
    clips: list[dict[str, Any]] | None = None,
    sockets: list[dict[str, Any]] | None = None,
    socket_deltas: list[dict[str, Any]] | None = None,
    attach_deltas: list[dict[str, Any]] | None = None,
    ao_strength: float | None = None,
    normal_sigma: float = 0.85,
    canonical_dz: float | None = None,
    default_elev_deg: float | None = None,
    precompute_df: str | bool = "on",
    has_true_underside: bool | None = None,
    caster_layer_default: int | None = None,
) -> tuple[bytes, dict[str, Any]]:
    """Compile a native binary `.aseprite` / `.ase` file directly into `.vsvox` (VSVX v1 + TLV ANIM)."""
    src = Path(input_path)
    doc = read_aseprite(src)
    num_frames = max(1, doc.num_frames)
    if num_frames > MAX_ANIM_FRAMES:
        raise ValueError(f"Aseprite frame count {num_frames} exceeds MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})")

    # 1. Scan ALL layers by name (reorder-proof!) for `@meta` (never voxelized!)
    meta_json: dict[str, Any] = {}
    for lyr in doc.layers:
        if lyr.name.strip().lower() == "@meta" and lyr.user_data_text.strip():
            try:
                parsed = json.loads(lyr.user_data_text)
                if isinstance(parsed, dict):
                    meta_json = parsed
                    break
            except Exception:
                pass

    sw, sh = _infer_slice_size(doc, meta_json, slice_size)
    Z_canvas = max(1, doc.width // sw)
    if Z_canvas * num_frames > MAX_STACKED_Z:
        raise ValueError(f"Stacked depth Z*F={Z_canvas * num_frames} exceeds MAX_STACKED_Z ({MAX_STACKED_Z})")

    eff_dz = float(canonical_dz) if canonical_dz is not None else float(meta_json.get("canonical_dz", 1.0) or 1.0)
    eff_elev = float(default_elev_deg) if default_elev_deg is not None else float(meta_json.get("default_elev_deg", 42.8) or 42.8)
    eff_underside = bool(has_true_underside) if has_true_underside is not None else bool(meta_json.get("has_true_underside", True))
    if ao_strength is not None:
        eff_ao = float(ao_strength)
    else:
        eff_ao = 0.0 if bool(meta_json.get("ao_baked", False)) else 0.25

    # 2. Frame-0 0x2018 Tags as sole source of truth for `clips`
    clip_props = meta_json.get("clip_props") if isinstance(meta_json.get("clip_props"), dict) else {}
    final_clips: list[dict[str, Any]] = []
    if doc.tags:
        for tg in doc.tags:
            props = clip_props.get(tg.name) if isinstance(clip_props.get(tg.name), dict) else None
            if props is None:
                props = _DEFAULT_CLIP_META.get(tg.name.lower(), {"fps": 10.0, "loop": True, "shadow_stride": 1})
            c_start = max(0, min(num_frames - 1, int(tg.from_frame)))
            c_end = max(c_start, min(num_frames - 1, int(tg.to_frame)))
            final_clips.append(
                {
                    "id": tg.name,
                    "start": c_start,
                    "count": c_end - c_start + 1,
                    "fps": float(props.get("fps", 10.0)),
                    "loop": bool(props.get("loop", True)),
                    "shadow_stride": max(1, int(props.get("shadow_stride", 1))),
                }
            )
    elif clips is not None:
        final_clips = list(clips)
    elif num_frames > 1:
        cname = src.stem.lower()
        props = _DEFAULT_CLIP_META.get(cname, {"fps": 10.0, "loop": True, "shadow_stride": 1})
        final_clips = [{"id": cname, "start": 0, "count": num_frames, **props}]

    # 3. Map descendant layers to Group ancestors
    def _collect_group_descendants(group_idx: int) -> list[AseLayer]:
        g_lvl = doc.layers[group_idx].child_level
        out_l: list[AseLayer] = []
        for lyr in doc.layers[group_idx + 1 :]:
            if lyr.child_level <= g_lvl:
                break
            out_l.append(lyr)
        return out_l

    def _is_voxelizable_image_layer(lyr: AseLayer) -> bool:
        return (
            lyr.layer_type == LAYER_TYPE_NORMAL
            and lyr.effective_visible
            and not bool(lyr.flags & LAYER_FLAG_REFERENCE)
            and _special_channel(lyr.name) is None
        )

    def _is_channel_layer(lyr: AseLayer) -> str | None:
        if lyr.layer_type != LAYER_TYPE_NORMAL or not lyr.effective_visible:
            return None
        ch = _special_channel(lyr.name)
        return ch if ch in ("normal", "emissive", "team", "material", "pivot") else None

    # Identify part buckets: (part_name, p_meta_dict | None, member_layers)
    part_buckets: list[tuple[str, dict[str, Any] | None, list[AseLayer]]] = []
    meta_parts = list(meta_json.get("parts") or []) if isinstance(meta_json.get("parts"), list) else []
    top_groups = [l for l in doc.layers if l.child_level == 0 and l.layer_type == LAYER_TYPE_GROUP]
    group_by_name = {g.name: g for g in top_groups}

    if meta_parts:
        for pm in meta_parts:
            pname = str(pm.get("id", "part"))
            grp = group_by_name.get(pname)
            if grp is not None:
                if not grp.effective_visible:
                    continue
                part_buckets.append((pname, pm, _collect_group_descendants(grp.index)))
            elif len(meta_parts) == 1:
                part_buckets.append((pname, pm, [l for l in doc.layers if _special_channel(l.name) != "meta"]))
    else:
        vis_part_groups = [
            g
            for g in top_groups
            if g.effective_visible and any(_is_voxelizable_image_layer(c) for c in _collect_group_descendants(g.index))
        ]
        ungrouped_color = [
            l for l in doc.layers if l.child_level == 0 and _is_voxelizable_image_layer(l)
        ]
        if len(vis_part_groups) >= 2 or (len(vis_part_groups) >= 1 and not ungrouped_color):
            for g in vis_part_groups:
                part_buckets.append((g.name, None, _collect_group_descendants(g.index)))
        else:
            eff_pid = str(part_id or (asset_id or src.stem))
            part_buckets.append((eff_pid, None, [l for l in doc.layers if _special_channel(l.name) != "meta"]))

    if not part_buckets:
        raise ValueError(f"No visible voxel layers found in {src}")

    # Global top-level fallback channel layers (used only if a part lacks its own channel layer)
    global_channels: dict[str, AseLayer] = {}
    for lyr in doc.layers:
        if lyr.child_level == 0:
            ch = _is_channel_layer(lyr)
            if ch:
                global_channels[ch] = lyr

    # Build part name -> idx mapping for parent resolution
    bucket_names = [b[0] for b in part_buckets]
    name_to_idx = {n: i for i, n in enumerate(bucket_names)}

    vs_parts: list[VsvoxPartData] = []
    max_fc = 1
    hidden_voxel_count = 0

    for p_idx, (pname, p_meta, member_layers) in enumerate(part_buckets):
        color_layers = [l for l in member_layers if _is_voxelizable_image_layer(l)]
        if not color_layers:
            raise ValueError(f"Part '{pname}' has 0 visible color layers in {src}")

        ch_layers: dict[str, list[AseLayer]] = {k: [] for k in ("normal", "emissive", "team", "material", "pivot")}
        for lyr in member_layers:
            ch = _is_channel_layer(lyr)
            if ch:
                ch_layers[ch].append(lyr)
        for ch_name, g_lyr in global_channels.items():
            if not ch_layers[ch_name]:
                ch_layers[ch_name].append(g_lyr)

        # Check if ALL cels of this part on frames 1..F-1 are Linked Cels -> frame 0
        all_part_layers = color_layers + [l for lst in ch_layers.values() for l in lst]
        all_linked_static = num_frames > 1
        if all_linked_static:
            for f_i in range(1, num_frames):
                f_cels = doc.cels[f_i]
                for lyr in all_part_layers:
                    c0 = doc.cels[0].get(lyr.index)
                    cf = f_cels.get(lyr.index)
                    if c0 is None and cf is None:
                        continue
                    if cf is None or cf.cel_type != CEL_TYPE_LINKED or cf.linked_frame != 0:
                        all_linked_static = False
                        break
                if not all_linked_static:
                    break

        is_static_collapsed = (len(part_buckets) > 1 and all_linked_static) or (
            p_meta is not None and int(p_meta.get("frame_count", 1) or 1) == 1 and all_linked_static
        )
        active_frames = 1 if is_static_collapsed else num_frames
        max_fc = max(max_fc, active_frames)

        # Rasterize & unslice all active frames on the global canvas first
        frame_color_stacks: list[np.ndarray] = []
        frame_ch_stacks: dict[str, list[np.ndarray | None]] = {
            k: [] for k in ("normal", "emissive", "team", "material", "pivot")
        }
        frame_occ_stacks: list[np.ndarray] = []

        for f_i in range(active_frames):
            col_imgs = [_rasterize_layer_frame_rgba(doc, f_i, lyr) for lyr in color_layers]
            comp_col = _composite_straight_alpha(col_imgs)
            c_stack = _unslice_canvas(comp_col, sw, sh, z_order=z_order)
            frame_color_stacks.append(c_stack)
            frame_occ_stacks.append(c_stack[..., 3] >= 128)

            for ch_name in ("normal", "emissive", "team", "material", "pivot"):
                lst = ch_layers[ch_name]
                if not lst:
                    frame_ch_stacks[ch_name].append(None)
                else:
                    imgs = [_rasterize_layer_frame_rgba(doc, f_i, lyr) for lyr in lst]
                    comp = _composite_straight_alpha(imgs)
                    frame_ch_stacks[ch_name].append(_unslice_canvas(comp, sw, sh, z_order=z_order))

        # Tight crop union across all active frames of this part
        occ_union = np.zeros_like(frame_occ_stacks[0], dtype=bool)
        for fo in frame_occ_stacks:
            occ_union |= fo

        if occ_union.any():
            zs = np.where(occ_union.any(axis=(1, 2)))[0]
            ys = np.where(occ_union.any(axis=(0, 2)))[0]
            xs = np.where(occ_union.any(axis=(0, 1)))[0]
            x0_p, x1_p = int(xs[0]), int(xs[-1]) + 1
            y0_p, y1_p = int(ys[0]), int(ys[-1]) + 1
            z0_p, z1_p = int(zs[0]), int(zs[-1]) + 1
        else:
            x0_p, y0_p, z0_p, x1_p, y1_p, z1_p = 0, 0, 0, 1, 1, 1

        W_p = x1_p - x0_p
        D_p = y1_p - y0_p
        Z_p = z1_p - z0_p

        # Reconstruct exact pivot:
        # 1) `@pivot` pixel placement (`z = round(pivot_z)`) if present
        # 2) `@meta` `pivot'_p = pivot_meta + (origin_canvas_i - [x'_0, y'_0, z'_0])`
        # 3) default center-bottom `(W_p / 2, D_p / 2, 0.0)`
        piv0_stack = frame_ch_stacks["pivot"][0]
        if piv0_stack is not None and bool((piv0_stack[..., 3] > 0).any()):
            pz_i, py_i, px_i = np.nonzero(piv0_stack[..., 3] > 0)
            piv_canvas = (float(np.mean(px_i)), float(np.mean(py_i)), float(np.round(np.mean(pz_i))))
            pivot_xyz = (piv_canvas[0] - x0_p, piv_canvas[1] - y0_p, piv_canvas[2] - z0_p)
        elif p_meta is not None and "origin_canvas_i" in p_meta and "pivot_xyz" in p_meta:
            ox, oy, oz = [int(v) for v in p_meta["origin_canvas_i"]]
            pmx, pmy, pmz = [float(v) for v in p_meta["pivot_xyz"]]
            pivot_xyz = (pmx + float(ox - x0_p), pmy + float(oy - y0_p), pmz + float(oz - z0_p))
        else:
            pivot_xyz = (float(W_p) * 0.5, float(D_p) * 0.5, 0.0)

        # Build per-frame VsvoxFrameData
        built_frames: list[VsvoxFrameData] = []
        for f_i in range(active_frames):
            c_full = frame_color_stacks[f_i]
            occ_full = frame_occ_stacks[f_i]
            occ_crop = occ_full[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p]
            c_crop = c_full[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p]

            em_full = frame_ch_stacks["emissive"][f_i]
            if em_full is not None:
                em_f = _decode_mask_stack(em_full, occ_full, doc.color_depth)[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p]
                em_crop = em_full[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p]
            else:
                em_f = np.zeros((Z_p, D_p, W_p), dtype=np.float32)
                em_crop = None

            tm_full = frame_ch_stacks["team"][f_i]
            if tm_full is not None:
                tm_f = _decode_mask_stack(tm_full, occ_full, doc.color_depth)[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p]
            else:
                tm_f = np.zeros((Z_p, D_p, W_p), dtype=np.float32)

            base_rgb = c_crop[..., :3].astype(np.float32)
            if eff_ao > 1e-4 and occ_crop.any():
                ao = compute_voxel_ao(occ_crop)
                non_em = 1.0 - np.clip(em_f, 0.0, 1.0)
                ao_mul = 1.0 - non_em * eff_ao * (1.0 - np.clip(ao, 0.0, 1.0))
                albedo_ao = np.clip(np.round(base_rgb * ao_mul[..., None]), 0.0, 255.0).astype(np.uint8)
            else:
                albedo_ao = np.ascontiguousarray(c_crop[..., :3], dtype=np.uint8)

            if em_crop is not None:
                em_hit = occ_crop & (em_f > 0.25)
                if em_hit.any():
                    em_rgb = em_crop[..., :3]
                    has_em_rgb = np.max(em_rgb, axis=-1) > 16
                    blend_m = em_hit & has_em_rgb
                    if blend_m.any():
                        albedo_ao = albedo_ao.copy()
                        albedo_ao[blend_m] = np.maximum(albedo_ao[blend_m], em_rgb[blend_m])

            mat_full = frame_ch_stacks["material"][f_i]
            mat_ov = (
                decode_material_map_rgba(mat_full[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p], occ_crop)
                if mat_full is not None
                else None
            )
            mat_ids = classify_material_ids(
                occ_crop,
                albedo_ao,
                em_f,
                tm_f,
                user_material_override=mat_ov,
                conservative=True,
            )

            norm_full = frame_ch_stacks["normal"][f_i]
            if norm_full is not None:
                normals = _decode_normal_stack(norm_full[z0_p:z1_p, y0_p:y1_p, x0_p:x1_p])
            else:
                normals = compute_sdf_normals(
                    occ_crop,
                    sigma=float(normal_sigma),
                    canonical_dz=float(eff_dz),
                    material_ids=mat_ids,
                )

            built_frames.append(
                VsvoxFrameData(
                    occ=occ_crop,
                    albedo_ao_rgb=albedo_ao,
                    normals=normals,
                    team_mask=tm_f,
                    emissive_mask=em_f,
                    material_ids=mat_ids,
                )
            )

        # Metadata reconstruction from `@meta`
        if p_meta is not None:
            raw_par = p_meta.get("parent_id")
            parent_idx = name_to_idx.get(str(raw_par), -1) if raw_par and str(raw_par) != pname else -1
            att_raw = p_meta.get("attach_xyz", [0.0, 0.0, 0.0])
            attach_xyz = (float(att_raw[0]), float(att_raw[1]), float(att_raw[2]))
            base_yaw = float(p_meta.get("base_yaw_deg", 0.0) or 0.0)
            motion_d = dict(p_meta.get("motion") or {})
            recoil_d = dict(p_meta.get("recoil") or {})
            c_layer = int(caster_layer_default) if caster_layer_default is not None else int(p_meta.get("caster_layer_default", 0) or 0)
            int_rgb_raw = p_meta.get("interior_rgb")
            int_rgb = (
                (int(int_rgb_raw[0]), int(int_rgb_raw[1]), int(int_rgb_raw[2]))
                if isinstance(int_rgb_raw, (list, tuple)) and len(int_rgb_raw) >= 3
                else None
            )
        else:
            parent_idx = -1
            attach_xyz = (0.0, 0.0, 0.0)
            base_yaw = 0.0
            motion_d = {}
            recoil_d = {}
            c_layer = int(caster_layer_default) if caster_layer_default is not None else 0
            int_rgb = None

        z_min_phys = -float(pivot_xyz[2]) * eff_dz
        z_max_phys = (float(Z_p) - float(pivot_xyz[2])) * eff_dz

        f0 = built_frames[0]
        vs_parts.append(
            VsvoxPartData(
                part_id=pname,
                parent_idx=parent_idx,
                occ=f0.occ,
                albedo_ao_rgb=f0.albedo_ao_rgb,
                normals=f0.normals,
                team_mask=f0.team_mask,
                emissive_mask=f0.emissive_mask,
                material_ids=f0.material_ids,
                pivot_xyz=pivot_xyz,
                attach_xyz=attach_xyz,
                z_min_phys=z_min_phys,
                z_max_phys=z_max_phys,
                base_yaw_deg=base_yaw,
                motion=motion_d,
                recoil=recoil_d,
                caster_layer_default=c_layer,
                interior_rgb=int_rgb,
                extra_frames=built_frames[1:],
            )
        )

    final_sockets = list(sockets) if sockets is not None else list(meta_json.get("sockets") or [])
    sock_id_to_idx = {str(s.get("id", "")): i for i, s in enumerate(final_sockets)}

    raw_sdeltas = socket_deltas if socket_deltas is not None else meta_json.get("socket_deltas")
    final_sdeltas: list[dict[str, Any]] | None = None
    if isinstance(raw_sdeltas, list):
        final_sdeltas = []
        for sd in raw_sdeltas:
            d = dict(sd)
            if "socket_id" in d and str(d["socket_id"]) in sock_id_to_idx:
                d["socket_idx"] = sock_id_to_idx[str(d["socket_id"])]
            final_sdeltas.append(d)

    raw_adeltas = attach_deltas if attach_deltas is not None else meta_json.get("attach_deltas")
    final_adeltas: list[dict[str, Any]] | None = None
    if isinstance(raw_adeltas, list):
        final_adeltas = []
        for ad in raw_adeltas:
            d = dict(ad)
            if "part_id" in d and str(d["part_id"]) in name_to_idx:
                d["part_idx"] = name_to_idx[str(d["part_id"])]
            final_adeltas.append(d)

    pal_colors = meta_json.get("palette_rgb") if isinstance(meta_json.get("palette_rgb"), list) else None
    canon_w = max(int(p.occ.shape[2]) for p in vs_parts)
    canon_d = max(int(p.occ.shape[1]) for p in vs_parts)
    canon_z = max(int(p.occ.shape[0]) for p in vs_parts)

    payload = encode_vsvox(
        vs_parts,
        canonical_size=(canon_w, canon_d, canon_z),
        canonical_dz=eff_dz,
        default_elev_deg=eff_elev,
        sockets=final_sockets,
        palette_colors=pal_colors,
        precompute_df=precompute_df,
        has_true_underside=eff_underside,
        clips=final_clips or None,
        socket_deltas=final_sdeltas,
        attach_deltas=final_adeltas,
    )
    return payload, {
        "mode": "aseprite",
        "parts": len(vs_parts),
        "frames": max_fc,
        "grid_size": [canon_w, canon_d, canon_z],
        "clips": final_clips,
        "hidden_layers_skipped": sum(1 for l in doc.layers if not l.effective_visible),
        "ao_baked": bool(meta_json.get("ao_baked", False)),
        "hidden_voxel_count": hidden_voxel_count,
    }


def _pack_chunk(chunk_type: int, body: bytes) -> bytes:
    return struct.pack("<IH", 6 + len(body), chunk_type) + body


def _pack_layer_chunk(
    name: str,
    *,
    flags: int,
    layer_type: int,
    child_level: int,
    opacity: int = 255,
) -> bytes:
    body = (
        struct.pack(
            "<HHHHHHB3s",
            int(flags),
            int(layer_type),
            int(child_level),
            0,
            0,
            0,
            int(opacity),
            b"\x00\x00\x00",
        )
        + _pack_ase_str(name)
    )
    return _pack_chunk(CHUNK_LAYER, body)


def _pack_user_data_chunk(text: str) -> bytes:
    body = struct.pack("<I", 1) + _pack_ase_str(text)
    return _pack_chunk(CHUNK_USER_DATA, body)


def _pack_tags_chunk(clips: list[dict[str, Any]]) -> bytes:
    entries: list[bytes] = []
    for c in clips:
        cid = str(c.get("id", "idle"))
        c_from = max(0, int(c.get("start", 0)))
        c_cnt = max(1, int(c.get("count", 1)))
        c_to = c_from + c_cnt - 1
        entries.append(
            struct.pack("<HHBH6s3sB", c_from, c_to, 0, 0, b"\x00" * 6, b"\x40\x90\xff", 0)
            + _pack_ase_str(cid)
        )
    body = struct.pack("<H8s", len(entries), b"\x00" * 8) + b"".join(entries)
    return _pack_chunk(CHUNK_TAGS, body)


def _pack_compressed_cel_chunk(layer_idx: int, rgba_2d: np.ndarray, opacity: int = 255) -> bytes | None:
    """Crop tight non-transparent rect of `rgba_2d` (H, W, 4) and emit a `cel_type == 2` chunk."""
    nz = np.nonzero(rgba_2d[..., 3] > 0)
    if nz[0].size == 0:
        return None
    y0, y1 = int(nz[0].min()), int(nz[0].max()) + 1
    x0, x1 = int(nz[1].min()), int(nz[1].max()) + 1
    sub = np.ascontiguousarray(rgba_2d[y0:y1, x0:x1, :4], dtype=np.uint8)
    cw, ch = int(sub.shape[1]), int(sub.shape[0])
    comp = zlib.compress(sub.tobytes(order="C"), level=6)
    body = (
        struct.pack(_CEL_HDR_FMT, int(layer_idx), x0, y0, int(opacity), CEL_TYPE_COMPRESSED, b"\x00" * 7)
        + struct.pack("<HH", cw, ch)
        + comp
    )
    return _pack_chunk(CHUNK_CEL, body)


def _pack_linked_cel_chunk(layer_idx: int, linked_frame: int = 0, opacity: int = 255) -> bytes:
    body = (
        struct.pack(_CEL_HDR_FMT, int(layer_idx), 0, 0, int(opacity), CEL_TYPE_LINKED, b"\x00" * 7)
        + struct.pack("<H", int(linked_frame))
    )
    return _pack_chunk(CHUNK_CEL, body)


def _slice_stack_to_canvas(stack_rgba: np.ndarray) -> np.ndarray:
    """Convert `(Z, D, W, 4)` RGBA stack (bottom-to-top, un-flipped Y) into 2D `(D, Z * W, 4)`."""
    Z, D, W, _ = stack_rgba.shape
    return np.ascontiguousarray(np.transpose(stack_rgba, (1, 0, 2, 3)).reshape((D, Z * W, 4)), dtype=np.uint8)


def export_vsvox_to_aseprite(
    vsvox_path: str | Path,
    out_ase_path: str | Path,
) -> dict[str, Any]:
    """Losslessly export a binary `.vsvox` (single or multi-part, static or animated) to `.aseprite`."""
    vp = Path(vsvox_path)
    dec = decode_vsvox(vp.read_bytes(), build_gpu_grids=True)
    parts = list(dec.get("parts") or [])
    if not parts:
        raise ValueError(f"Cannot export .vsvox with 0 parts: {vp}")

    can_dz = float(dec.get("canonical_dz", 1.0) or 1.0)
    clips = list(dec.get("clips") or [])
    sockets = list(dec.get("sockets") or [])
    socket_deltas = list(dec.get("socket_deltas") or [])
    attach_deltas = list(dec.get("attach_deltas") or [])
    max_fc = max(int(p.get("frame_count", 1) or 1) for p in parts)
    for c in clips:
        max_fc = max(max_fc, int(c.get("start", 0)) + int(c.get("count", 1)))
    max_fc = max(1, max_fc)

    # Compute each part's world-space pivot and integer placement on the global union canvas
    world_piv_grid: list[tuple[float, float, float]] = []
    rel_round: list[tuple[int, int, int]] = []
    part_dims: list[tuple[int, int, int]] = []

    for i, p in enumerate(parts):
        pidx = int(p.get("parent_idx", -1))
        ax, ay, az = [float(v) for v in p["attach_xyz"]]
        base = world_piv_grid[pidx] if 0 <= pidx < i else (0.0, 0.0, 0.0)
        wp = (base[0] + ax, base[1] + ay, base[2] + az / max(1e-6, can_dz))
        world_piv_grid.append(wp)

        px, py, pz = [float(v) for v in p["pivot_xyz"]]
        W_p, D_p, Z_p = [int(v) for v in p["grid_size"]]
        part_dims.append((W_p, D_p, Z_p))
        rel_round.append(
            (
                int(round(wp[0] - px)),
                int(round(wp[1] - py)),
                int(round(wp[2] - pz)),
            )
        )

    min_x = min(r[0] for r in rel_round)
    min_y = min(r[1] for r in rel_round)
    min_z = min(r[2] for r in rel_round)
    max_x = max(rel_round[i][0] + part_dims[i][0] for i in range(len(parts)))
    max_y = max(rel_round[i][1] + part_dims[i][1] for i in range(len(parts)))
    max_z = max(rel_round[i][2] + part_dims[i][2] for i in range(len(parts)))

    W_u = max(1, max_x - min_x)
    D_u = max(1, max_y - min_y)
    Z_u = max(1, max_z - min_z)
    canvas_w = Z_u * W_u
    canvas_h = D_u
    if canvas_w > 65535 or canvas_h > 65535:
        raise ValueError(f"Union canvas {canvas_w}x{canvas_h} exceeds 16-bit Aseprite limit")

    origins_i = [
        [rel_round[i][0] - min_x, rel_round[i][1] - min_y, rel_round[i][2] - min_z]
        for i in range(len(parts))
    ]

    # Build `@meta` JSON preserving all lossless metadata
    id_by_idx = [str(p["id"]) for p in parts]
    meta_parts: list[dict[str, Any]] = []
    for i, p in enumerate(parts):
        pidx = int(p.get("parent_idx", -1))
        meta_parts.append(
            {
                "id": str(p["id"]),
                "parent_id": id_by_idx[pidx] if 0 <= pidx < len(id_by_idx) else None,
                "origin_canvas_i": origins_i[i],
                "grid_size": [int(x) for x in p["grid_size"]],
                "pivot_xyz": [float(x) for x in p["pivot_xyz"]],
                "attach_xyz": [float(x) for x in p["attach_xyz"]],
                "base_yaw_deg": float(p.get("base_yaw_deg", 0.0) or 0.0),
                "motion": dict(p.get("motion") or {}),
                "recoil": dict(p.get("recoil") or {}),
                "caster_layer_default": int(p.get("caster_layer_default", 0) or 0),
                "interior_rgb": [int(c) for c in p.get("interior_rgb", (72, 76, 84))],
                "frame_count": int(p.get("frame_count", 1) or 1),
            }
        )

    clip_props = {
        str(c["id"]): {
            "fps": float(c.get("fps", 10.0)),
            "loop": bool(c.get("loop", True)),
            "shadow_stride": max(1, int(c.get("shadow_stride", 1))),
        }
        for c in clips
    }

    ad_meta: list[dict[str, Any]] = []
    for ad in attach_deltas:
        pi = int(ad.get("part_idx", 0))
        d = dict(ad)
        if 0 <= pi < len(id_by_idx):
            d["part_id"] = id_by_idx[pi]
        ad_meta.append(d)

    sd_meta: list[dict[str, Any]] = []
    for sd in socket_deltas:
        si = int(sd.get("socket_idx", 0))
        d = dict(sd)
        if 0 <= si < len(sockets):
            d["socket_id"] = str(sockets[si].get("id", ""))
        sd_meta.append(d)

    meta_payload = {
        "schema": "vsvox-ase-meta/1",
        "slice_size": [W_u, D_u],
        "canonical_size": [int(x) for x in dec["canonical_size"]],
        "canonical_dz": can_dz,
        "default_elev_deg": float(dec.get("default_elev_deg", 42.8)),
        "ao_baked": True,
        "has_true_underside": bool(dec.get("has_true_underside", False)),
        "palette_rgb": [[int(c) for c in rgb] for rgb in (dec.get("palette_rgb") or [])],
        "clip_props": clip_props,
        "parts": meta_parts,
        "sockets": sockets,
        "socket_deltas": sd_meta,
        "attach_deltas": ad_meta,
    }

    # Layer layout in Frame 0:
    # For each part: Group(part_id), color, @emissive, @team, @material
    # Plus hidden `@meta` layer at the end.
    layer_chunks: list[bytes] = []
    part_layer_indices: list[dict[str, int]] = []
    cur_layer_idx = 0

    for p in parts:
        pid = str(p["id"])
        layer_chunks.append(
            _pack_layer_chunk(pid, flags=LAYER_FLAG_VISIBLE | LAYER_FLAG_EDITABLE, layer_type=LAYER_TYPE_GROUP, child_level=0)
        )
        cur_layer_idx += 1

        lmap: dict[str, int] = {}
        for ch_name in ("color", "@emissive", "@team", "@material"):
            layer_chunks.append(
                _pack_layer_chunk(ch_name, flags=LAYER_FLAG_VISIBLE | LAYER_FLAG_EDITABLE, layer_type=LAYER_TYPE_NORMAL, child_level=1)
            )
            lmap[ch_name] = cur_layer_idx
            cur_layer_idx += 1
        part_layer_indices.append(lmap)

    layer_chunks.append(_pack_layer_chunk("@meta", flags=0, layer_type=LAYER_TYPE_NORMAL, child_level=0, opacity=0))
    layer_chunks.append(_pack_user_data_chunk(json.dumps(meta_payload, separators=(",", ":"), ensure_ascii=False)))

    # Helper to materialize frame `f` stacks for one part on the global union canvas
    def _build_part_frame_canvases(p_idx: int, f_idx: int) -> dict[str, np.ndarray]:
        p = parts[p_idx]
        W_p, D_p, Z_p = [int(v) for v in p["grid_size"]]
        ox, oy, oz = origins_i[p_idx]
        int_rgb = tuple(int(c) for c in p.get("interior_rgb", (72, 76, 84)))

        if f_idx == 0:
            occ_p = np.asarray(p["occ"], dtype=bool)
            s0 = np.asarray(p["skin_tex0_rgb"], dtype=np.uint8)
            s1 = np.asarray(p["skin_tex1_rgba"], dtype=np.uint8)
        else:
            ef = p["extra_frames"][f_idx - 1]
            occ_p = np.asarray(ef["occ"], dtype=bool)
            s0 = np.asarray(ef["skin_tex0_rgb"], dtype=np.uint8)
            s1 = np.asarray(ef["skin_tex1_rgba"], dtype=np.uint8)

        skin_b = extract_skin_mask(occ_p)
        skin_coords = np.argwhere(skin_b)
        interior_b = occ_p & (~skin_b)

        col_vol = np.zeros((Z_u, D_u, W_u, 4), dtype=np.uint8)
        em_vol = np.zeros((Z_u, D_u, W_u, 4), dtype=np.uint8)
        tm_vol = np.zeros((Z_u, D_u, W_u, 4), dtype=np.uint8)
        mat_vol = np.zeros((Z_u, D_u, W_u, 4), dtype=np.uint8)

        # Fill solid interior voxels with opaque interior_rgb (alpha = 255)
        if interior_b.any():
            iz, iy, ix = np.nonzero(interior_b)
            col_vol[iz + oz, iy + oy, ix + ox, :3] = int_rgb
            col_vol[iz + oz, iy + oy, ix + ox, 3] = 255

        if skin_coords.shape[0] > 0:
            sz = skin_coords[:, 0] + oz
            sy = skin_coords[:, 1] + oy
            sx = skin_coords[:, 2] + ox
            col_vol[sz, sy, sx, :3] = s0
            col_vol[sz, sy, sx, 3] = 255

            tm4 = ((s1[:, 2] >> 4) & 0x0F).astype(np.uint8)
            em4 = (s1[:, 2] & 0x0F).astype(np.uint8)
            mat4 = ((s1[:, 3] >> 4) & 0x0F).astype(np.uint8)

            em_hit = em4 > 0
            if em_hit.any():
                em_vol[sz[em_hit], sy[em_hit], sx[em_hit], :3] = s0[em_hit]
                em_vol[sz[em_hit], sy[em_hit], sx[em_hit], 3] = (em4[em_hit] * 17).astype(np.uint8)

            tm_hit = tm4 > 0
            if tm_hit.any():
                tm_rgb = np.where(np.max(s0[tm_hit], axis=-1, keepdims=True) > 0, s0[tm_hit], 255)
                tm_vol[sz[tm_hit], sy[tm_hit], sx[tm_hit], :3] = tm_rgb
                tm_vol[sz[tm_hit], sy[tm_hit], sx[tm_hit], 3] = (tm4[tm_hit] * 17).astype(np.uint8)

            mat_local = np.zeros((Z_p, D_p, W_p), dtype=np.uint8)
            mat_local[skin_coords[:, 0], skin_coords[:, 1], skin_coords[:, 2]] = mat4
            mat_rgba_local = encode_material_preview_rgba(mat_local, skin_b)
            mat_vol[oz : oz + Z_p, oy : oy + D_p, ox : ox + W_p] = mat_rgba_local

        return {
            "color": _slice_stack_to_canvas(col_vol),
            "@emissive": _slice_stack_to_canvas(em_vol),
            "@team": _slice_stack_to_canvas(tm_vol),
            "@material": _slice_stack_to_canvas(mat_vol),
        }

    # Build Frame 0..max_fc-1 blobs
    duration_ms = int(round(1000.0 / max(1.0, float(clips[0].get("fps", 10.0))))) if clips else 100
    frame_blobs: list[bytes] = []
    f0_has_cel: list[dict[str, bool]] = [{} for _ in range(len(parts))]

    for f_idx in range(max_fc):
        chunks: list[bytes] = []
        if f_idx == 0:
            chunks.extend(layer_chunks)
            if clips:
                chunks.append(_pack_tags_chunk(clips))

        for p_idx, p in enumerate(parts):
            p_fc = int(p.get("frame_count", 1) or 1)
            lmap = part_layer_indices[p_idx]
            if f_idx > 0 and p_fc == 1:
                # Static single-frame part -> Linked Cels pointing to Frame 0!
                for ch_name in ("color", "@emissive", "@team", "@material"):
                    if f0_has_cel[p_idx].get(ch_name, False):
                        chunks.append(_pack_linked_cel_chunk(lmap[ch_name], linked_frame=0))
            else:
                src_f = min(f_idx, p_fc - 1)
                canvases = _build_part_frame_canvases(p_idx, src_f)
                for ch_name in ("color", "@emissive", "@team", "@material"):
                    cel_blob = _pack_compressed_cel_chunk(lmap[ch_name], canvases[ch_name])
                    if cel_blob is not None:
                        chunks.append(cel_blob)
                        if f_idx == 0:
                            f0_has_cel[p_idx][ch_name] = True

        n_chunks = len(chunks)
        frame_body = b"".join(chunks)
        frame_len = _FRAME_HDR_SIZE + len(frame_body)
        f_hdr = struct.pack(
            _FRAME_HDR_FMT,
            frame_len,
            ASE_FRAME_MAGIC,
            min(0xFFFF, n_chunks),
            duration_ms,
            b"\x00\x00",
            n_chunks,
        )
        frame_blobs.append(f_hdr + frame_body)

    all_frames = b"".join(frame_blobs)
    total_size = _HEADER_SIZE + len(all_frames)
    header = struct.pack(
        _HEADER_FMT,
        total_size,
        ASE_MAGIC,
        max_fc,
        canvas_w,
        canvas_h,
        32,  # 32-bit RGBA
        1,   # Layer opacity valid flag
        duration_ms,
        0,
        0,
        0,
        b"\x00\x00\x00",
        0,
        1,
        1,
        0,
        0,
        W_u,
        D_u,
        b"\x00" * 84,
    )

    out_p = Path(out_ase_path)
    out_p.parent.mkdir(parents=True, exist_ok=True)
    out_p.write_bytes(header + all_frames)

    return {
        "file": str(out_p),
        "bytes": total_size,
        "frames": max_fc,
        "parts": len(parts),
        "union_grid": [W_u, D_u, Z_u],
        "canvas_size": [canvas_w, canvas_h],
        "clips": [str(c["id"]) for c in clips],
    }
