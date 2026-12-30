"""Binary .vsvox v1 (VSVX) Container Encoder & Decoder — Single Voxel Source of Truth.

Implements Gate 1.3 of the frozen VoxelStack Dual-Mode contract (v1.0-rc2):
- Little-endian 64-byte header (`magic="VSVX"`, `version=1`, `flags` with
  `bit0=zlib`, `bit1=palette_lock`, `bit2=offline_impostor`, `bit3=has_precomputed_df`,
  `bit4=has_true_underside`).
- 16-entry MaterialLUT (256 bytes float32), optional Oklab palette lock RGBs,
  articulated 3D sockets, and per-part compressed 1-bit occupancy + optional `df_zlib`
  (RFC 1950 zlib for <5 ms C++ decode in Godot 4) + `SkinTable 2×RGBA8` + `interior_rgb`.
"""

from __future__ import annotations

import struct
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np

from .distance_field import (
    RG8_MAX_SKIN_VOXELS,
    build_grid3d,
    compute_chebyshev_df_3d,
    compute_interior_rgb,
    extract_skin_mask,
)
from .materials import (
    classify_material_ids,
    encode_octahedral_u8,
    normalize_material_lut,
    pack_material_lut_bytes,
    unpack_material_lut_bytes,
)

VSVOX_MAGIC = b"VSVX"
VSVOX_VERSION = 1

FLAG_ZLIB_COMPRESSED = 1 << 0
FLAG_HAS_PALETTE_LOCK = 1 << 1
FLAG_HAS_OFFLINE_IMPOSTOR = 1 << 2
FLAG_HAS_PRECOMPUTED_DF = 1 << 3
FLAG_HAS_TRUE_UNDERSIDE = 1 << 4
FLAG_HAS_PRECOMPUTED_GRID = 1 << 5
FLAG_HAS_EXT_CHUNKS = 1 << 6

CHUNK_CRITICAL = 1 << 0
ANIM_CHUNK_TAG = b"ANIM"
ANIM_CHUNK_VERSION = 1
MAX_ANIM_FRAMES = 64
MAX_STACKED_Z = 2048

# 64-byte VSVX v1 header: bytes 0..41 identical to v1.0-v1.3.1;
# bytes 42..45 = ext_offset (u32), bytes 46..47 = ext_count (u16), bytes 48..63 = 16 reserved bytes.
_HEADER_FMT = "<4sHHHHHHHffIIIIIH16s"
_HEADER_SIZE = struct.calcsize(_HEADER_FMT)
assert _HEADER_SIZE == 64, f"Expected 64-byte VSVX header, got {_HEADER_SIZE}"

_MOTION_MODES = ("static", "spin", "sweep")
_MOTION_AXES = ("z", "x", "y")
_SOCKET_KINDS = ("muzzle", "exhaust", "light", "custom")
_DRAW_LAYERS = ("auto", "front", "back")


def fnv1a_32(text: str) -> int:
    """Deterministic 32-bit FNV-1a hash for part IDs across Python/JS/GDScript."""
    h = 0x811C9DC5
    for b in text.encode("utf-8"):
        h ^= b
        h = (h * 0x01000193) & 0xFFFFFFFF
    return h


def _pack_str(s: str) -> bytes:
    raw = str(s or "").encode("utf-8")[:65535]
    return struct.pack("<H", len(raw)) + raw


def _unpack_str(buf: bytes, offset: int) -> tuple[str, int]:
    (ln,) = struct.unpack_from("<H", buf, offset)
    offset += 2
    s = buf[offset : offset + ln].decode("utf-8")
    return s, offset + ln


def _decompress_exact(comp_bytes: bytes, expected_len: int, label: str) -> bytes:
    """Decompress an RFC-1950 zlib stream with an exact output byte bound (MP-2)."""
    if expected_len < 0:
        raise ValueError(f"Invalid/oversized VSVX zlib stream ({label})")
    try:
        dobj = zlib.decompressobj()
        raw = dobj.decompress(comp_bytes, expected_len + 1)
        if len(raw) <= expected_len and not dobj.unconsumed_tail:
            raw += dobj.flush(expected_len + 1 - len(raw))
    except zlib.error as exc:
        raise ValueError(f"Invalid/oversized VSVX zlib stream ({label})") from exc
    if len(raw) != expected_len or not dobj.eof or dobj.unconsumed_tail:
        raise ValueError(f"Invalid/oversized VSVX zlib stream ({label})")
    return raw


@dataclass
class VsvoxFrameData:
    """Single additional animation pose frame (`k >= 1`) matching parent part's `(Z, D, W)` grid."""

    occ: np.ndarray  # (Z, D, W) bool
    albedo_ao_rgb: np.ndarray  # (Z, D, W, 3) uint8
    normals: np.ndarray  # (Z, D, W, 3) float32 physical unit normals
    team_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    emissive_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    material_ids: np.ndarray | None = None  # (Z, D, W) uint8 [0..15]


@dataclass
class VsvoxPartData:
    """Single articulated voxel part in a `.vsvox` container (frame 0 + optional extra_frames)."""

    part_id: str
    parent_idx: int  # -1 for root
    occ: np.ndarray  # (Z, D, W) bool
    albedo_ao_rgb: np.ndarray  # (Z, D, W, 3) uint8 (Albedo * eff_AO)
    normals: np.ndarray  # (Z, D, W, 3) float32 physical unit normals
    team_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    emissive_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    material_ids: np.ndarray | None = None  # (Z, D, W) uint8 [0..15]
    pivot_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0)
    attach_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0)
    z_min_phys: float = 0.0
    z_max_phys: float = 0.0
    base_yaw_deg: float = 0.0
    motion: dict[str, Any] = field(default_factory=dict)
    recoil: dict[str, Any] = field(default_factory=dict)
    caster_layer_default: int = 0  # 0 = GROUND, 1 = ELEVATED
    interior_rgb: tuple[int, int, int] | None = None
    extra_frames: list[VsvoxFrameData] = field(default_factory=list)


def _compute_tight_frame_bounds(occ_b: np.ndarray) -> tuple[int, int, int, int, int, int]:
    """Return tight exclusive voxel AABB `(x0, y0, z0, x1, y1, z1)` inside `(Z, D, W)`."""
    Z, D, W = occ_b.shape
    if not occ_b.any():
        return (0, 0, 0, min(1, W), min(1, D), min(1, Z))
    zs = np.where(occ_b.any(axis=(1, 2)))[0]
    ys = np.where(occ_b.any(axis=(0, 2)))[0]
    xs = np.where(occ_b.any(axis=(0, 1)))[0]
    return (int(xs[0]), int(ys[0]), int(zs[0]), int(xs[-1]) + 1, int(ys[-1]) + 1, int(zs[-1]) + 1)


def _pack_frame_payload(
    occ_b: np.ndarray,
    albedo: np.ndarray,
    normals: np.ndarray,
    team_mask: np.ndarray,
    emissive_mask: np.ndarray,
    material_ids: np.ndarray | None,
    *,
    grid_mode: int,
    want_df: bool,
    skin_index_offset: int,
    zlib_level: int,
) -> tuple[bytes, bytes, int, bytes, bytes, bytes]:
    """Compress one frame's occupancy, isolated per-frame L∞ DF, SkinTable, and offset Grid3D."""
    skin_b = extract_skin_mask(occ_b)
    skin_coords = np.argwhere(skin_b)
    skin_count = int(skin_coords.shape[0])

    occ_bits = np.packbits(occ_b.ravel(), bitorder="little").tobytes()
    occ_zlib = zlib.compress(occ_bits, level=zlib_level)

    if want_df:
        df_cap = 255 if grid_mode == 0 else 254
        df_u8 = compute_chebyshev_df_3d(occ_b, max_dist=df_cap)
        df_zlib = zlib.compress(df_u8.tobytes(order="C"), level=zlib_level)
        grid_u8, _gm, _sc, _df = build_grid3d(
            occ_b,
            skin_mask=skin_b,
            df=df_u8,
            force_mode=grid_mode,
            skin_index_offset=skin_index_offset,
        )
        grid_zlib = zlib.compress(grid_u8.tobytes(order="C"), level=zlib_level)
    else:
        df_zlib = b""
        grid_zlib = b""

    if skin_count > 0:
        zz, yy, xx = skin_coords[:, 0], skin_coords[:, 1], skin_coords[:, 2]
        skin_rgb = np.ascontiguousarray(albedo[zz, yy, xx, :3], dtype=np.uint8)
        normals_p = np.asarray(normals[zz, yy, xx], dtype=np.float32)
        oct_u8 = encode_octahedral_u8(normals_p)

        tm_f = np.clip(np.asarray(team_mask[zz, yy, xx], dtype=np.float32), 0.0, 1.0)
        em_f = np.clip(np.asarray(emissive_mask[zz, yy, xx], dtype=np.float32), 0.0, 1.0)
        tm4 = np.clip(np.round(tm_f * 15.0), 0, 15).astype(np.uint8)
        em4 = np.clip(np.round(em_f * 15.0), 0, 15).astype(np.uint8)

        if material_ids is not None:
            mat4 = np.clip(np.asarray(material_ids[zz, yy, xx], dtype=np.uint8), 0, 15)
        else:
            mat_vol = classify_material_ids(occ_b, albedo[..., :3], emissive_mask, team_mask, normals)
            mat4 = mat_vol[zz, yy, xx]

        skin_tex1 = np.empty((skin_count, 4), dtype=np.uint8)
        skin_tex1[:, 0] = oct_u8[:, 0]
        skin_tex1[:, 1] = oct_u8[:, 1]
        skin_tex1[:, 2] = ((tm4 << 4) | em4).astype(np.uint8)
        skin_tex1[:, 3] = (mat4 << 4).astype(np.uint8)

        skin0_zlib = zlib.compress(skin_rgb.tobytes(order="C"), level=zlib_level)
        skin1_zlib = zlib.compress(skin_tex1.tobytes(order="C"), level=zlib_level)
    else:
        skin0_zlib = zlib.compress(b"", level=zlib_level)
        skin1_zlib = zlib.compress(b"", level=zlib_level)

    return occ_zlib, df_zlib, skin_count, skin0_zlib, skin1_zlib, grid_zlib


def resolve_clip_frame(
    clips: list[dict[str, Any]] | dict[str, dict[str, Any]],
    clip_name: str,
    clip_time: float,
    max_frames: int = 1,
) -> tuple[int, int]:
    """Deterministic Lockstep clip frame resolution matching Godot 4 & JS (`+1e-6` epsilon)."""
    clip_d: dict[str, Any] | None = None
    if isinstance(clips, dict):
        clip_d = clips.get(clip_name)
    elif isinstance(clips, list):
        for c in clips:
            if str(c.get("id", "")) == clip_name:
                clip_d = c
                break
    if not clip_d:
        return (0, 1)
    start = max(0, int(clip_d.get("start", 0)))
    cnt = max(1, int(clip_d.get("count", 1)))
    fps = max(0.001, float(clip_d.get("fps", 8.0)))
    loop = bool(clip_d.get("loop", True))
    shd_stride = max(1, int(clip_d.get("shadow_stride", 1)))
    raw = int(np.floor(max(0.0, float(clip_time)) * fps + 1e-6))
    rel = (raw % cnt) if loop else min(raw, cnt - 1)
    idx = start + rel
    if max_frames > 0:
        idx = idx % max_frames if loop else min(idx, max_frames - 1)
    return (int(idx), int(shd_stride))


def encode_vsvox(
    parts: list[VsvoxPartData],
    canonical_size: tuple[int, int, int],
    canonical_dz: float = 1.0,
    default_elev_deg: float = 45.0,
    sockets: list[dict[str, Any]] | None = None,
    material_lut: Any | None = None,
    palette_colors: list[tuple[int, int, int] | list[int] | str] | None = None,
    precompute_df: bool | str = "auto",
    has_true_underside: bool = False,
    has_offline_impostor: bool = False,
    zlib_level: int = 6,
    clips: list[dict[str, Any]] | None = None,
    socket_deltas: list[dict[str, Any]] | None = None,
    attach_deltas: list[dict[str, Any]] | None = None,
    extra_chunks: list[tuple[bytes, int, bytes]] | None = None,
) -> bytes:
    """Encode multi-part voxel volumes into binary `.vsvox` v1 (+ optional TLV extension chunks)."""
    if not parts:
        raise ValueError("Cannot encode empty .vsvox with 0 parts")

    # Resolve precompute_df policy: "auto" enables precomputed DF when any part exceeds 64^3 voxels
    if isinstance(precompute_df, str):
        mode = precompute_df.strip().lower()
        if mode in ("on", "true", "1", "yes"):
            want_df = True
        elif mode in ("off", "false", "0", "no"):
            want_df = False
        else:
            want_df = any(int(p.occ.size) > (64 * 64 * 64) for p in parts)
    else:
        want_df = bool(precompute_df)

    # Normalize optional palette lock RGB entries
    pal_rgb: list[tuple[int, int, int]] = []
    if palette_colors:
        for item in palette_colors:
            if isinstance(item, str):
                hx = item.strip().lstrip("#")
                if len(hx) == 3:
                    hx = "".join(ch * 2 for ch in hx)
                if len(hx) >= 6:
                    pal_rgb.append((int(hx[0:2], 16), int(hx[2:4], 16), int(hx[4:6], 16)))
            elif isinstance(item, (list, tuple, np.ndarray)) and len(item) >= 3:
                pal_rgb.append(
                    (
                        max(0, min(255, int(round(float(item[0]))))),
                        max(0, min(255, int(round(float(item[1]))))),
                        max(0, min(255, int(round(float(item[2]))))),
                    )
                )

    flags = FLAG_ZLIB_COMPRESSED
    if pal_rgb:
        flags |= FLAG_HAS_PALETTE_LOCK
    if has_offline_impostor:
        flags |= FLAG_HAS_OFFLINE_IMPOSTOR
    if want_df:
        flags |= FLAG_HAS_PRECOMPUTED_DF | FLAG_HAS_PRECOMPUTED_GRID
    if has_true_underside:
        flags |= FLAG_HAS_TRUE_UNDERSIDE

    mat_lut_bytes = pack_material_lut_bytes(material_lut)

    # Encode sockets section
    sock_list = list(sockets or [])
    sock_chunks: list[bytes] = []
    for s in sock_list:
        sid = str(s.get("id", "socket"))
        pid = str(s.get("parent_id", "base_hull"))
        kind_s = str(s.get("kind", "muzzle")).lower()
        kind_i = _SOCKET_KINDS.index(kind_s) if kind_s in _SOCKET_KINDS else 0
        dl_s = str(s.get("draw_layer", "auto")).lower()
        dl_i = _DRAW_LAYERS.index(dl_s) if dl_s in _DRAW_LAYERS else 0
        fg = str(s.get("fire_group", "main"))
        fo = int(s.get("fire_order", 0))
        off = s.get("local_offset_px") or s.get("offset_1x_px") or (0.0, 0.0)
        lz = float(s.get("local_z_px", s.get("z_1x_px", 0.0)))
        yaw = float(s.get("yaw_deg", 0.0))
        col_hex = str(s.get("color", "#38e8ff")).strip().lstrip("#")
        if len(col_hex) == 3:
            col_hex = "".join(ch * 2 for ch in col_hex)
        if len(col_hex) >= 6:
            cr, cg, cb = int(col_hex[0:2], 16), int(col_hex[2:4], 16), int(col_hex[4:6], 16)
        else:
            cr, cg, cb = 56, 232, 255
        sock_chunks.append(
            _pack_str(sid)
            + _pack_str(pid)
            + _pack_str(fg)
            + struct.pack(
                "<BBHffffBBB",
                kind_i,
                dl_i,
                max(0, min(65535, fo)),
                float(off[0]),
                float(off[1]),
                lz,
                yaw,
                cr,
                cg,
                cb,
            )
        )
    sockets_bytes = b"".join(sock_chunks)

    # Encode palette section
    if pal_rgb:
        pal_bytes = struct.pack("<H", len(pal_rgb)) + bytes(
            c for rgb in pal_rgb for c in rgb
        )
    else:
        pal_bytes = b""

    # Check whether we need an ANIM TLV extension chunk
    clip_list = [c for c in (clips or []) if isinstance(c, dict)]
    sock_delta_list = [d for d in (socket_deltas or []) if isinstance(d, dict)]
    att_delta_list = [d for d in (attach_deltas or []) if isinstance(d, dict)]
    has_any_anim = (
        any(len(p.extra_frames) > 0 for p in parts)
        or len(clip_list) > 0
        or len(sock_delta_list) > 0
        or len(att_delta_list) > 0
    )

    # Encode per-part records (and collect ANIM frame payloads when present)
    part_chunks: list[bytes] = []
    anim_part_blobs: list[bytes] = []

    for p in parts:
        occ_b = np.asarray(p.occ, dtype=bool)
        Z, D, W = occ_b.shape
        extra_f = list(p.extra_frames or [])
        total_frames = 1 + len(extra_f)
        if total_frames > MAX_ANIM_FRAMES:
            raise ValueError(f"Part '{p.part_id}' has {total_frames} frames > MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})")
        if Z * total_frames > MAX_STACKED_Z:
            raise ValueError(f"Part '{p.part_id}' Z*F={Z * total_frames} exceeds MAX_STACKED_Z ({MAX_STACKED_Z})")

        albedo = np.asarray(p.albedo_ao_rgb, dtype=np.uint8)
        if albedo.shape[:3] != (Z, D, W) or albedo.shape[3] < 3:
            raise ValueError(f"Part '{p.part_id}' albedo shape mismatch: {albedo.shape} vs {(Z, D, W)}")

        # CRITICAL: Compute total skin count across ALL frames 0..F-1 BEFORE deciding RG8 vs RGBA8!
        skin_b0 = extract_skin_mask(occ_b)
        total_skin_all = int(np.count_nonzero(skin_b0))
        for ef in extra_f:
            ef_occ = np.asarray(ef.occ, dtype=bool)
            if ef_occ.shape != (Z, D, W):
                raise ValueError(f"Part '{p.part_id}' extra frame shape {ef_occ.shape} != {(Z, D, W)}")
            total_skin_all += int(np.count_nonzero(extract_skin_mask(ef_occ)))
        grid_mode = 0 if total_skin_all <= RG8_MAX_SKIN_VOXELS else 1

        interior_rgb = (
            tuple(int(max(0, min(255, c))) for c in p.interior_rgb)
            if p.interior_rgb is not None
            else compute_interior_rgb(occ_b, skin_b0, albedo)
        )

        # Frame 0 -> standard v1 part slot (100% backward compatible with v1.3.1!)
        occ_zlib, df_zlib, skin_count, skin0_zlib, skin1_zlib, grid_zlib = _pack_frame_payload(
            occ_b,
            albedo,
            p.normals,
            p.team_mask,
            p.emissive_mask,
            p.material_ids,
            grid_mode=grid_mode,
            want_df=want_df,
            skin_index_offset=0,
            zlib_level=zlib_level,
        )

        m = p.motion if isinstance(p.motion, dict) else {}
        m_mode_s = str(m.get("mode", "static")).lower()
        m_mode = _MOTION_MODES.index(m_mode_s) if m_mode_s in _MOTION_MODES else 0
        m_axis_s = str(m.get("axis", "z")).lower()
        m_axis = _MOTION_AXES.index(m_axis_s) if m_axis_s in _MOTION_AXES else 0
        m_dir = -1 if int(m.get("direction", 1)) < 0 else 1
        m_sym = int(m.get("symmetry_period", 360))
        m_speed = float(m.get("speed_deg_s", 0.0))
        m_sweep = float(m.get("sweep_deg", 60.0))

        rc = p.recoil if isinstance(p.recoil, dict) else {}
        rc_en = 1 if bool(rc.get("enabled", False)) else 0
        rc_dist = float(rc.get("distance_px", 6.0))
        rc_dur = max(40, min(65535, int(rc.get("duration_ms", 180))))
        rc_mode = 1 if str(rc.get("fire_mode", "alternate")).lower() == "simultaneous" else 0
        rc_rpm = max(1, min(65535, int(rc.get("rpm", 120))))

        z_max_eff = float(p.z_max_phys) if float(p.z_max_phys) > float(p.z_min_phys) else float(p.z_min_phys) + float(Z) * float(canonical_dz)

        part_hdr = (
            _pack_str(p.part_id)
            + struct.pack(
                "<IhHHHfffffffffBBbHffBfHBHBBBBBI",
                fnv1a_32(p.part_id),
                int(p.parent_idx),
                int(W),
                int(D),
                int(Z),
                float(p.pivot_xyz[0]),
                float(p.pivot_xyz[1]),
                float(p.pivot_xyz[2]),
                float(p.attach_xyz[0]),
                float(p.attach_xyz[1]),
                float(p.attach_xyz[2]),
                float(p.z_min_phys),
                z_max_eff,
                float(p.base_yaw_deg),
                m_mode,
                m_axis,
                m_dir,
                m_sym,
                m_speed,
                m_sweep,
                rc_en,
                rc_dist,
                rc_dur,
                rc_mode,
                rc_rpm,
                int(grid_mode),
                int(interior_rgb[0]),
                int(interior_rgb[1]),
                int(interior_rgb[2]),
                int(p.caster_layer_default) & 1,
                len(occ_zlib),
            )
            + occ_zlib
            + struct.pack("<I", len(df_zlib))
            + df_zlib
            + struct.pack("<III", skin_count, len(skin0_zlib), len(skin1_zlib))
            + skin0_zlib
            + skin1_zlib
            + (struct.pack("<I", len(grid_zlib)) + grid_zlib if want_df else b"")
        )
        part_chunks.append(part_hdr)

        if has_any_anim:
            # Tight per-frame bounds[0..F-1] (6 x uint16 = 12 bytes/frame) + extra frames 1..F-1
            bounds_bytes = [struct.pack("<6H", *_compute_tight_frame_bounds(occ_b))]
            extra_blobs: list[bytes] = []
            skin_cursor = skin_count
            for ef in extra_f:
                ef_occ = np.asarray(ef.occ, dtype=bool)
                ef_alb = np.asarray(ef.albedo_ao_rgb, dtype=np.uint8)
                bounds_bytes.append(struct.pack("<6H", *_compute_tight_frame_bounds(ef_occ)))
                fo_z, fd_z, fsc, fs0_z, fs1_z, fg_z = _pack_frame_payload(
                    ef_occ,
                    ef_alb,
                    ef.normals,
                    ef.team_mask,
                    ef.emissive_mask,
                    ef.material_ids,
                    grid_mode=grid_mode,
                    want_df=want_df,
                    skin_index_offset=skin_cursor,
                    zlib_level=zlib_level,
                )
                skin_cursor += fsc
                extra_blobs.append(
                    struct.pack("<I", len(fo_z))
                    + fo_z
                    + struct.pack("<I", len(fd_z))
                    + fd_z
                    + struct.pack("<III", fsc, len(fs0_z), len(fs1_z))
                    + fs0_z
                    + fs1_z
                    + (struct.pack("<I", len(fg_z)) + fg_z if want_df else b"")
                )
            anim_part_blobs.append(struct.pack("<H", total_frames) + b"".join(bounds_bytes) + b"".join(extra_blobs))

    parts_bytes = b"".join(part_chunks)

    # Assemble optional TLV extension chunks
    tlv_entries: list[tuple[bytes, int, bytes]] = []
    if has_any_anim:
        clip_blobs: list[bytes] = []
        for c in clip_list:
            cid = str(c.get("id", "idle"))
            c_start = max(0, min(65535, int(c.get("start", 0))))
            c_cnt = max(1, min(65535, int(c.get("count", 1))))
            c_fps = max(0.001, float(c.get("fps", 8.0)))
            c_loop = 1 if bool(c.get("loop", True)) else 0
            c_stride = max(1, min(255, int(c.get("shadow_stride", 1))))
            clip_blobs.append(_pack_str(cid) + struct.pack("<HHfBB", c_start, c_cnt, c_fps, c_loop, c_stride))

        sdelta_blobs: list[bytes] = []
        for sd in sock_delta_list:
            s_idx = int(sd.get("socket_idx", 0))
            f_idx = int(sd.get("frame_idx", 0))
            d_off = sd.get("delta_offset_px", (0.0, 0.0))
            d_z = float(sd.get("delta_z_px", 0.0))
            d_yaw = float(sd.get("delta_yaw_deg", 0.0))
            if abs(float(d_off[0])) + abs(float(d_off[1])) + abs(d_z) + abs(d_yaw) < 1e-6:
                continue
            sdelta_blobs.append(struct.pack("<HHffff", s_idx, f_idx, float(d_off[0]), float(d_off[1]), d_z, d_yaw))

        adelta_blobs: list[bytes] = []
        for ad in att_delta_list:
            p_idx = int(ad.get("part_idx", 0))
            pf_idx = int(ad.get("parent_frame_idx", 0))
            dxyz = ad.get("delta_xyz", (0.0, 0.0, 0.0))
            if pf_idx == 0:
                continue  # Enforce delta_xyz(frame 0) === (0, 0, 0) for v1 backward compatibility
            if abs(float(dxyz[0])) + abs(float(dxyz[1])) + abs(float(dxyz[2])) < 1e-6:
                continue
            adelta_blobs.append(struct.pack("<HHfff", p_idx, pf_idx, float(dxyz[0]), float(dxyz[1]), float(dxyz[2])))

        anim_payload = (
            struct.pack(
                "<BHHHH",
                ANIM_CHUNK_VERSION,
                len(parts),
                len(clip_blobs),
                len(sdelta_blobs),
                len(adelta_blobs),
            )
            + b"".join(anim_part_blobs)
            + b"".join(clip_blobs)
            + b"".join(sdelta_blobs)
            + b"".join(adelta_blobs)
        )
        tlv_entries.append((ANIM_CHUNK_TAG, 0, anim_payload))  # ADVISORY (bit 0 == 0)

    if extra_chunks:
        for tag, cflags, payload in extra_chunks:
            tag_b = bytes(tag)[:4].ljust(4, b" ")
            tlv_entries.append((tag_b, int(cflags), bytes(payload)))

    tlv_bytes = b""
    ext_offset = 0
    ext_count = 0
    if tlv_entries:
        flags |= FLAG_HAS_EXT_CHUNKS
        ext_count = len(tlv_entries)
        tlv_bytes = b"".join(
            struct.pack("<4sII", tag, cflags, len(pl)) + pl for tag, cflags, pl in tlv_entries
        )

    # Compute exact section offsets
    mat_lut_offset = _HEADER_SIZE
    palette_offset = mat_lut_offset + len(mat_lut_bytes) if pal_bytes else 0
    sockets_offset = mat_lut_offset + len(mat_lut_bytes) + len(pal_bytes)
    parts_offset = sockets_offset + len(sockets_bytes)
    if tlv_entries:
        ext_offset = parts_offset + len(parts_bytes)

    header = struct.pack(
        _HEADER_FMT,
        VSVOX_MAGIC,
        VSVOX_VERSION,
        flags,
        len(parts),
        len(sock_list),
        int(canonical_size[0]),
        int(canonical_size[1]),
        int(canonical_size[2]),
        float(canonical_dz),
        float(default_elev_deg),
        mat_lut_offset,
        parts_offset,
        sockets_offset,
        palette_offset,
        ext_offset,
        ext_count,
        b"\x00" * 16,
    )
    return header + mat_lut_bytes + pal_bytes + sockets_bytes + parts_bytes + tlv_bytes


def decode_vsvox(data: bytes | bytearray | memoryview, build_gpu_grids: bool = True) -> dict[str, Any]:
    """Decode a `.vsvox` v1 (+ optional TLV extension chunks) binary buffer."""
    buf = bytes(data)
    if len(buf) < _HEADER_SIZE:
        raise ValueError(f"Buffer too small for VSVX header: {len(buf)} bytes")

    (
        magic,
        version,
        flags,
        part_count,
        socket_count,
        cw,
        cd,
        ch,
        canonical_dz,
        default_elev_deg,
        mat_lut_offset,
        parts_offset,
        sockets_offset,
        palette_offset,
        ext_offset,
        ext_count,
        _reserved,
    ) = struct.unpack_from(_HEADER_FMT, buf, 0)

    if magic != VSVOX_MAGIC:
        raise ValueError(f"Invalid VSVX magic: {magic!r}")
    if version != VSVOX_VERSION:
        raise ValueError(f"Unsupported VSVX version: {version}")

    mat_lut = unpack_material_lut_bytes(buf[mat_lut_offset : mat_lut_offset + 256])

    palette_rgb: list[tuple[int, int, int]] = []
    if (flags & FLAG_HAS_PALETTE_LOCK) and palette_offset > 0:
        if palette_offset + 2 > len(buf):
            raise ValueError("Truncated VSVX palette section")
        (p_cnt,) = struct.unpack_from("<H", buf, palette_offset)
        p_off = palette_offset + 2
        if p_off + 3 * p_cnt > len(buf):
            raise ValueError("Truncated VSVX palette section")
        for _ in range(p_cnt):
            palette_rgb.append((buf[p_off], buf[p_off + 1], buf[p_off + 2]))
            p_off += 3

    sockets: list[dict[str, Any]] = []
    off = sockets_offset
    for _ in range(socket_count):
        sid, off = _unpack_str(buf, off)
        pid, off = _unpack_str(buf, off)
        fg, off = _unpack_str(buf, off)
        kind_i, dl_i, fo, ox, oy, lz, yaw, cr, cg, cb = struct.unpack_from("<BBHffffBBB", buf, off)
        off += struct.calcsize("<BBHffffBBB")
        sockets.append(
            {
                "id": sid,
                "parent_id": pid,
                "fire_group": fg,
                "kind": _SOCKET_KINDS[kind_i] if kind_i < len(_SOCKET_KINDS) else "custom",
                "draw_layer": _DRAW_LAYERS[dl_i] if dl_i < len(_DRAW_LAYERS) else "auto",
                "fire_order": int(fo),
                "local_offset_px": [float(ox), float(oy)],
                "local_z_px": float(lz),
                "yaw_deg": float(yaw),
                "color": f"#{cr:02x}{cg:02x}{cb:02x}",
            }
        )

    parts_out: list[dict[str, Any]] = []
    off = parts_offset
    part_fixed_fmt = "<IhHHHfffffffffBBbHffBfHBHBBBBBI"
    part_fixed_sz = struct.calcsize(part_fixed_fmt)

    for _ in range(part_count):
        part_id, off = _unpack_str(buf, off)
        (
            pid_hash,
            parent_idx,
            W,
            D,
            Z,
            px,
            py,
            pz,
            ax,
            ay,
            az,
            z_min,
            z_max,
            base_yaw_deg,
            m_mode,
            m_axis,
            m_dir,
            m_sym,
            m_speed,
            m_sweep,
            rc_en,
            rc_dist,
            rc_dur,
            rc_mode,
            rc_rpm,
            grid_mode,
            ir,
            ig,
            ib,
            caster_layer,
            occ_zlib_len,
        ) = struct.unpack_from(part_fixed_fmt, buf, off)
        off += part_fixed_sz

        total_vox = int(W) * int(D) * int(Z)
        occ_bits = _decompress_exact(buf[off : off + occ_zlib_len], (total_vox + 7) // 8, f"part '{part_id}' occ")
        off += occ_zlib_len
        occ_flat = np.unpackbits(np.frombuffer(occ_bits, dtype=np.uint8), bitorder="little")[:total_vox]
        occ = occ_flat.astype(bool).reshape((Z, D, W))

        (df_zlib_len,) = struct.unpack_from("<I", buf, off)
        off += 4
        if df_zlib_len > 0:
            df_raw = _decompress_exact(buf[off : off + df_zlib_len], total_vox, f"part '{part_id}' df")
            off += df_zlib_len
            df_u8 = np.frombuffer(df_raw, dtype=np.uint8).reshape((Z, D, W)).copy()
        else:
            df_u8 = None

        skin_count, skin0_len, skin1_len = struct.unpack_from("<III", buf, off)
        off += 12
        skin0_raw = _decompress_exact(buf[off : off + skin0_len], int(skin_count) * 3, f"part '{part_id}' skin0")
        off += skin0_len
        skin1_raw = _decompress_exact(buf[off : off + skin1_len], int(skin_count) * 4, f"part '{part_id}' skin1")
        off += skin1_len

        pre_grid_u8 = None
        if flags & FLAG_HAS_PRECOMPUTED_GRID:
            (grid_zlib_len,) = struct.unpack_from("<I", buf, off)
            off += 4
            if grid_zlib_len > 0:
                ch = 2 if grid_mode == 0 else 4
                g_raw = _decompress_exact(buf[off : off + grid_zlib_len], total_vox * ch, f"part '{part_id}' grid")
                off += grid_zlib_len
                pre_grid_u8 = np.frombuffer(g_raw, dtype=np.uint8).reshape((Z, D, W, ch)).copy()

        skin_tex0_rgb = (
            np.frombuffer(skin0_raw, dtype=np.uint8).reshape((skin_count, 3)).copy()
            if skin_count > 0
            else np.zeros((0, 3), dtype=np.uint8)
        )
        skin_tex1_rgba = (
            np.frombuffer(skin1_raw, dtype=np.uint8).reshape((skin_count, 4)).copy()
            if skin_count > 0
            else np.zeros((0, 4), dtype=np.uint8)
        )

        grid_u8 = pre_grid_u8
        skin_coords = None
        if build_gpu_grids and grid_u8 is None:
            grid_u8, eff_mode, skin_coords, df_u8 = build_grid3d(
                occ, df=df_u8, force_mode=int(grid_mode)
            )
            if eff_mode != grid_mode:
                raise ValueError(f"Grid mode mismatch for part '{part_id}': {eff_mode} vs {grid_mode}")

        parts_out.append(
            {
                "id": part_id,
                "id_hash": int(pid_hash),
                "parent_idx": int(parent_idx),
                "grid_size": (int(W), int(D), int(Z)),
                "pivot_xyz": (float(px), float(py), float(pz)),
                "attach_xyz": (float(ax), float(ay), float(az)),
                "z_min_phys": float(z_min),
                "z_max_phys": float(z_max),
                "base_yaw_deg": float(base_yaw_deg),
                "motion": {
                    "mode": _MOTION_MODES[m_mode] if m_mode < len(_MOTION_MODES) else "static",
                    "axis": _MOTION_AXES[m_axis] if m_axis < len(_MOTION_AXES) else "z",
                    "direction": int(m_dir),
                    "symmetry_period": int(m_sym),
                    "speed_deg_s": float(m_speed),
                    "sweep_deg": float(m_sweep),
                },
                "recoil": {
                    "enabled": bool(rc_en),
                    "distance_px": float(rc_dist),
                    "duration_ms": int(rc_dur),
                    "fire_mode": "simultaneous" if rc_mode == 1 else "alternate",
                    "rpm": int(rc_rpm),
                },
                "grid_mode": int(grid_mode),
                "interior_rgb": (int(ir), int(ig), int(ib)),
                "caster_layer_default": int(caster_layer),
                "occ": occ,
                "df_u8": df_u8,
                "grid_u8": grid_u8,
                "skin_coords": skin_coords,
                "skin_count": int(skin_count),
                "skin_tex0_rgb": skin_tex0_rgb,
                "skin_tex1_rgba": skin_tex1_rgba,
                "has_precomputed_df": df_zlib_len > 0,
                "frame_count": 1,
                "frame_bounds": [_compute_tight_frame_bounds(occ)],
                "total_skin_count": int(skin_count),
                "extra_frames": [],
                "gpu_grid_stacked": grid_u8,
                "skin_tex0_stacked_rgb": skin_tex0_rgb,
                "skin_tex1_stacked_rgba": skin_tex1_rgba,
            }
        )

    clips_out: list[dict[str, Any]] = []
    socket_deltas_out: list[dict[str, Any]] = []
    attach_deltas_out: list[dict[str, Any]] = []
    unknown_advisory_chunks: list[str] = []

    # Decode optional TLV extension chunks with strict CHUNK_CRITICAL guard!
    if (flags & FLAG_HAS_EXT_CHUNKS) and ext_offset > 0 and ext_count > 0:
        toff = int(ext_offset)
        for _ in range(int(ext_count)):
            if toff + 12 > len(buf):
                raise ValueError("Truncated VSVX TLV chunk header")
            tag_b, cflags, plen = struct.unpack_from("<4sII", buf, toff)
            toff += 12
            if toff + plen > len(buf):
                raise ValueError(f"Truncated VSVX TLV chunk '{tag_b!r}' payload")
            c_end = toff + plen
            if tag_b == ANIM_CHUNK_TAG:
                aoff = toff
                anim_ver, a_parts, a_clips, a_sdeltas, a_adeltas = struct.unpack_from("<BHHHH", buf, aoff)
                aoff += 9
                if anim_ver != ANIM_CHUNK_VERSION:
                    raise ValueError(f"Unsupported ANIM chunk version: {anim_ver}")
                if a_parts != len(parts_out):
                    raise ValueError(f"ANIM part_count {a_parts} != header part_count {len(parts_out)}")

                for pi in range(a_parts):
                    pdict = parts_out[pi]
                    W_p, D_p, Z_p = pdict["grid_size"]
                    gm_p = int(pdict["grid_mode"])
                    ch_p = 2 if gm_p == 0 else 4
                    total_vox_p = W_p * D_p * Z_p

                    (f_cnt,) = struct.unpack_from("<H", buf, aoff)
                    aoff += 2
                    f_cnt = max(1, int(f_cnt))
                    f_bounds: list[tuple[int, int, int, int, int, int]] = []
                    for _fi in range(f_cnt):
                        fb = struct.unpack_from("<6H", buf, aoff)
                        aoff += 12
                        f_bounds.append((int(fb[0]), int(fb[1]), int(fb[2]), int(fb[3]), int(fb[4]), int(fb[5])))

                    grids_stack: list[np.ndarray] = []
                    if pdict["grid_u8"] is not None:
                        grids_stack.append(pdict["grid_u8"])
                    skin0_stack: list[np.ndarray] = [pdict["skin_tex0_rgb"]]
                    skin1_stack: list[np.ndarray] = [pdict["skin_tex1_rgba"]]
                    skin_cursor = int(pdict["skin_count"])
                    extras_dec: list[dict[str, Any]] = []

                    for _k in range(1, f_cnt):
                        (fo_len,) = struct.unpack_from("<I", buf, aoff)
                        aoff += 4
                        fo_bits = _decompress_exact(
                            buf[aoff : aoff + fo_len], (total_vox_p + 7) // 8, f"part '{pdict['id']}' frame {_k} occ"
                        )
                        aoff += fo_len
                        fo_occ = np.unpackbits(np.frombuffer(fo_bits, dtype=np.uint8), bitorder="little")[:total_vox_p].astype(bool).reshape((Z_p, D_p, W_p))

                        (fd_len,) = struct.unpack_from("<I", buf, aoff)
                        aoff += 4
                        if fd_len > 0:
                            fd_raw = _decompress_exact(
                                buf[aoff : aoff + fd_len], total_vox_p, f"part '{pdict['id']}' frame {_k} df"
                            )
                            fd_u8 = np.frombuffer(fd_raw, dtype=np.uint8).reshape((Z_p, D_p, W_p)).copy()
                            aoff += fd_len
                        else:
                            fd_u8 = None

                        fsc, fs0_len, fs1_len = struct.unpack_from("<III", buf, aoff)
                        aoff += 12
                        fs0_raw = _decompress_exact(
                            buf[aoff : aoff + fs0_len], int(fsc) * 3, f"part '{pdict['id']}' frame {_k} skin0"
                        )
                        aoff += fs0_len
                        fs1_raw = _decompress_exact(
                            buf[aoff : aoff + fs1_len], int(fsc) * 4, f"part '{pdict['id']}' frame {_k} skin1"
                        )
                        aoff += fs1_len
                        fs0 = np.frombuffer(fs0_raw, dtype=np.uint8).reshape((fsc, 3)).copy() if fsc > 0 else np.zeros((0, 3), dtype=np.uint8)
                        fs1 = np.frombuffer(fs1_raw, dtype=np.uint8).reshape((fsc, 4)).copy() if fsc > 0 else np.zeros((0, 4), dtype=np.uint8)

                        fg_u8 = None
                        if flags & FLAG_HAS_PRECOMPUTED_GRID:
                            (fg_len,) = struct.unpack_from("<I", buf, aoff)
                            aoff += 4
                            if fg_len > 0:
                                fg_raw = _decompress_exact(
                                    buf[aoff : aoff + fg_len],
                                    total_vox_p * ch_p,
                                    f"part '{pdict['id']}' frame {_k} grid",
                                )
                                fg_u8 = np.frombuffer(fg_raw, dtype=np.uint8).reshape((Z_p, D_p, W_p, ch_p)).copy()
                                aoff += fg_len

                        if build_gpu_grids and fg_u8 is None:
                            fg_u8, _egm, _esc, fd_u8 = build_grid3d(
                                fo_occ, df=fd_u8, force_mode=gm_p, skin_index_offset=skin_cursor
                            )

                        skin_cursor += int(fsc)
                        if fg_u8 is not None:
                            grids_stack.append(fg_u8)
                        skin0_stack.append(fs0)
                        skin1_stack.append(fs1)
                        extras_dec.append(
                            {
                                "occ": fo_occ,
                                "df_u8": fd_u8,
                                "grid_u8": fg_u8,
                                "skin_count": int(fsc),
                                "skin_tex0_rgb": fs0,
                                "skin_tex1_rgba": fs1,
                            }
                        )

                    pdict["frame_count"] = f_cnt
                    pdict["frame_bounds"] = f_bounds
                    pdict["extra_frames"] = extras_dec
                    pdict["total_skin_count"] = skin_cursor
                    pdict["gpu_grid_stacked"] = (
                        np.concatenate(grids_stack, axis=0) if len(grids_stack) == f_cnt else pdict["grid_u8"]
                    )
                    pdict["skin_tex0_stacked_rgb"] = np.concatenate(skin0_stack, axis=0) if skin0_stack else np.zeros((0, 3), dtype=np.uint8)
                    pdict["skin_tex1_stacked_rgba"] = np.concatenate(skin1_stack, axis=0) if skin1_stack else np.zeros((0, 4), dtype=np.uint8)

                for _ci in range(a_clips):
                    cid, aoff = _unpack_str(buf, aoff)
                    c_start, c_cnt, c_fps, c_loop, c_stride = struct.unpack_from("<HHfBB", buf, aoff)
                    aoff += 10
                    clips_out.append(
                        {
                            "id": cid,
                            "start": int(c_start),
                            "count": int(c_cnt),
                            "fps": float(c_fps),
                            "loop": bool(c_loop != 0),
                            "shadow_stride": max(1, int(c_stride)),
                        }
                    )

                for _si in range(a_sdeltas):
                    s_idx, f_idx, dox, doy, doz, dyaw = struct.unpack_from("<HHffff", buf, aoff)
                    aoff += 20
                    socket_deltas_out.append(
                        {
                            "socket_idx": int(s_idx),
                            "frame_idx": int(f_idx),
                            "delta_offset_px": [float(dox), float(doy)],
                            "delta_z_px": float(doz),
                            "delta_yaw_deg": float(dyaw),
                        }
                    )

                for _ai in range(a_adeltas):
                    p_idx, pf_idx, adx, ady, adz = struct.unpack_from("<HHfff", buf, aoff)
                    aoff += 16
                    attach_deltas_out.append(
                        {
                            "part_idx": int(p_idx),
                            "parent_frame_idx": int(pf_idx),
                            "delta_xyz": [float(adx), float(ady), float(adz)],
                        }
                    )
            else:
                tag_s = tag_b.decode("ascii", errors="replace")
                if (cflags & CHUNK_CRITICAL) != 0:
                    raise ValueError(f"Unsupported critical VSVX TLV chunk '{tag_s}'")
                unknown_advisory_chunks.append(tag_s)
            toff = c_end

    return {
        "version": int(version),
        "flags": int(flags),
        "has_palette_lock": bool(flags & FLAG_HAS_PALETTE_LOCK),
        "has_offline_impostor": bool(flags & FLAG_HAS_OFFLINE_IMPOSTOR),
        "has_precomputed_df": bool(flags & FLAG_HAS_PRECOMPUTED_DF),
        "has_true_underside": bool(flags & FLAG_HAS_TRUE_UNDERSIDE),
        "has_ext_chunks": bool(flags & FLAG_HAS_EXT_CHUNKS),
        "canonical_size": (int(cw), int(cd), int(ch)),
        "canonical_dz": float(canonical_dz),
        "default_elev_deg": float(default_elev_deg),
        "material_lut": mat_lut,
        "palette_rgb": palette_rgb,
        "sockets": sockets,
        "parts": parts_out,
        "clips": clips_out,
        "socket_deltas": socket_deltas_out,
        "attach_deltas": attach_deltas_out,
        "unknown_advisory_chunks": unknown_advisory_chunks,
    }


def write_vsvox_file(path: str | Path, payload: bytes) -> Path:
    """Atomically write `.vsvox` payload to disk."""
    out = Path(path)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(payload)
    return out


def build_vsvox_from_baked_parts(
    baked_parts: list[Any],
    vb: Any,
    preset: dict[str, Any],
    *,
    sockets: list[dict[str, Any]] | None = None,
    recoil_by_part: dict[str, dict[str, Any]] | None = None,
    precompute_df: bool | str = "auto",
    has_true_underside: bool = False,
    has_offline_impostor: bool = False,
    default_elev_deg: float = 45.0,
) -> bytes:
    """Build a `.vsvox` v1 binary payload directly from VoxelStack Studio `BakedPart`s.

    Works seamlessly across 4-view sheets, MagicaVoxel `.vox`, Sculta `.glb`, multi-part
    splits, external layers, and Z-Slice Touch-Up patches.
    """
    from .palette import resolve_palette_lock_metadata
    from .types import motion_spec_from_dict, motion_spec_to_dict, recoil_spec_from_dict, recoil_spec_to_dict

    cfg = preset if isinstance(preset, dict) else {}
    base_slice_count = max(1, int(cfg.get("slice_count", 36)))
    z_scale = float(cfg.get("z_scale", 1.0))
    canonical_dz = float(getattr(vb, "H", base_slice_count) * z_scale) / float(base_slice_count)
    normal_conv = str(cfg.get("normal_convention", "opengl")).strip().lower()
    ao_strength = float(cfg.get("ao_strength", 0.45))
    cat_s = str(cfg.get("category", "")).strip().lower()
    default_caster = 1 if cat_s in ("aircraft", "helicopter", "gunship", "vtol", "drone") else 0

    id_to_idx: dict[str, int] = {str(p.id): i for i, p in enumerate(baked_parts)}
    recoil_map = recoil_by_part if isinstance(recoil_by_part, dict) else {}

    # Precompute canonical world Z of each part's rotation pivot so that
    # bottom slice (posGrid.z = 0) rests cleanly at z_offset * canonical_dz (Z=0 for ground root!).
    world_pivot_z: list[float] = []
    for p in baked_parts:
        pz_local = getattr(p, "pivot_z_local", None)
        pz_val = float(pz_local) if pz_local is not None else 0.0
        world_pivot_z.append((float(p.z_offset) + pz_val) * canonical_dz)

    vsvox_parts: list[VsvoxPartData] = []
    for i, p in enumerate(baked_parts):
        fc = max(1, int(getattr(p, "frame_count", 1) or 1))
        total_n = int(p.color.shape[0])
        spf_raw = int(getattr(p, "slices_per_frame", 0) or 0)
        spf = spf_raw if spf_raw > 0 else max(1, total_n // fc)

        # Pack frame 0 + any multi-frame Path A extra_frames (fc > 1) cleanly into ANIM TLV!
        def _slice_frame_arrays(fi_idx: int) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray | None]:
            s0 = fi_idx * spf
            s1 = s0 + spf
            c_arr = p.color[s0:s1]
            n_arr = p.normal[s0:s1]
            e_arr = p.emissive[s0:s1]
            t_arr = p.team_mask[s0:s1]
            ao_arr = p.ao[s0:s1]
            occ_f = c_arr[..., 3] >= 128
            em_f_i = (e_arr[..., 3].astype(np.float32) * (1.0 / 255.0)) if e_arr.ndim == 4 else np.zeros(occ_f.shape, dtype=np.float32)
            tm_f_i = (t_arr[..., 3].astype(np.float32) * (1.0 / 255.0)) if t_arr.ndim == 4 else np.zeros(occ_f.shape, dtype=np.float32)
            albedo_ao_attr = getattr(p, "albedo_ao", None)
            if albedo_ao_attr is not None and albedo_ao_attr.shape[0] >= s1 and albedo_ao_attr[s0:s1].shape[:3] == occ_f.shape:
                alb_i = np.ascontiguousarray(albedo_ao_attr[s0:s1, ..., :3], dtype=np.uint8)
            else:
                base_f = c_arr[..., :3].astype(np.float32)
                non_em = 1.0 - em_f_i
                eff_ao = 1.0 - non_em * ao_strength * (1.0 - np.clip(ao_arr, 0.0, 1.0))
                alb_i = np.clip(np.round(base_f * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)
            nf = n_arr[..., :3].astype(np.float32) * (2.0 / 255.0) - 1.0
            if normal_conv == "directx":
                nf[..., 1] = -nf[..., 1]
            n_len = np.sqrt(np.sum(nf * nf, axis=-1, keepdims=True))
            norms_i = np.where(n_len > 1e-4, nf / np.maximum(n_len, 1e-4), np.array([0.0, 0.0, 1.0], dtype=np.float32))
            mat_ids_attr = getattr(p, "material_ids", None)
            if mat_ids_attr is not None and mat_ids_attr.shape[0] >= s1 and mat_ids_attr[s0:s1].shape == occ_f.shape:
                mats_i = np.asarray(mat_ids_attr[s0:s1], dtype=np.uint8)
            else:
                mats_i = None
            return occ_f, alb_i, norms_i, tm_f_i, em_f_i, mats_i

        occ, albedo_rgb, normals, tm_f, em_f, mat_arr = _slice_frame_arrays(0)
        extra_vframes: list[VsvoxFrameData] = []
        if fc > 1 and total_n >= fc * spf:
            for fi_idx in range(1, min(fc, MAX_ANIM_FRAMES)):
                fo, fa, fn, ft, fe, fm = _slice_frame_arrays(fi_idx)
                extra_vframes.append(
                    VsvoxFrameData(occ=fo, albedo_ao_rgb=fa, normals=fn, team_mask=ft, emissive_mask=fe, material_ids=fm)
                )

        raw_parent = getattr(p, "parent_id", None)
        parent_idx = id_to_idx.get(str(raw_parent), -1) if raw_parent and str(raw_parent) != str(p.id) else -1

        pz_local = getattr(p, "pivot_z_local", None)
        pz_val = float(pz_local) if pz_local is not None else 0.0
        pivot_xyz = (float(p.pivot_xy[0]), float(p.pivot_xy[1]), pz_val)
        z_off_phys = float(p.z_offset) * canonical_dz
        attach_z = world_pivot_z[i] - (world_pivot_z[parent_idx] if parent_idx >= 0 else 0.0)
        attach_xyz = (float(p.attach_offset_xy[0]), float(p.attach_offset_xy[1]), attach_z)

        motion_d = motion_spec_to_dict(
            motion_spec_from_dict(getattr(p, "motion", None), legacy_motion_type=str(p.motion_type))
        )
        recoil_d = recoil_spec_to_dict(recoil_spec_from_dict(recoil_map.get(str(p.id))))
        caster_l = int(getattr(p, "caster_layer_default", default_caster) or default_caster)

        vsvox_parts.append(
            VsvoxPartData(
                part_id=str(p.id),
                parent_idx=parent_idx,
                occ=occ,
                albedo_ao_rgb=albedo_rgb,
                normals=normals,
                team_mask=tm_f,
                emissive_mask=em_f,
                material_ids=mat_arr,
                pivot_xyz=pivot_xyz,
                attach_xyz=attach_xyz,
                z_min_phys=z_off_phys,
                z_max_phys=z_off_phys + float(occ.shape[0]) * canonical_dz,
                base_yaw_deg=float(getattr(p, "base_yaw_deg", 0.0) or 0.0),
                motion=motion_d,
                recoil=recoil_d,
                caster_layer_default=caster_l,
                extra_frames=extra_vframes,
            )
        )

    pal_meta = resolve_palette_lock_metadata(cfg)
    pal_colors = pal_meta.get("colors") if pal_meta.get("enabled") else None

    return encode_vsvox(
        parts=vsvox_parts,
        canonical_size=(int(vb.W), int(vb.D), int(vb.H)),
        canonical_dz=canonical_dz,
        default_elev_deg=default_elev_deg,
        sockets=sockets,
        palette_colors=pal_colors,
        precompute_df=precompute_df,
        has_true_underside=has_true_underside,
        has_offline_impostor=has_offline_impostor,
    )


def build_vsvox_manifest(vsvox_bytes: bytes, filename: str = "") -> dict[str, Any]:
    """Build a compact anti-hallucination JSON schema manifest directly from `.vsvox` bytes."""
    dec = decode_vsvox(vsvox_bytes)
    parts_raw = dec.get("parts", [])
    id_by_idx = [str(p["id"]) for p in parts_raw]
    parts_out: list[dict[str, Any]] = []
    for p in parts_raw:
        pidx = int(p.get("parent_idx", -1))
        parent_id = id_by_idx[pidx] if 0 <= pidx < len(id_by_idx) else None
        parts_out.append(
            {
                "id": str(p["id"]),
                "parent_id": parent_id,
                "grid_size": [int(x) for x in p["grid_size"]],
                "pivot_xyz": [round(float(x), 4) for x in p["pivot_xyz"]],
                "attach_xyz": [round(float(x), 4) for x in p["attach_xyz"]],
                "grid_mode": "RGBA8" if int(p.get("grid_mode", 0)) == 1 else "RG8",
                "skin_count": int(p.get("skin_count", 0)),
                "total_skin_count": int(p.get("total_skin_count", p.get("skin_count", 0))),
                "frame_count": int(p.get("frame_count", 1)),
                "caster_layer_default": int(p.get("caster_layer_default", 0)),
            }
        )
    sockets_out: list[dict[str, Any]] = []
    for s in dec.get("sockets", []):
        sockets_out.append(
            {
                "id": str(s["id"]),
                "parent_id": str(s.get("parent_id", "")),
                "kind": str(s.get("kind", "custom")),
                "fire_group": str(s.get("fire_group", "")),
            }
        )
    clips_out = list(dec.get("clips", []))
    flags = int(dec.get("flags", 0))
    return {
        "schema": "vsvox-manifest/1",
        "file": str(filename),
        "bytes": len(vsvox_bytes),
        "canonical_size": [int(x) for x in dec["canonical_size"]],
        "canonical_dz": round(float(dec["canonical_dz"]), 6),
        "has_precomputed_df": bool(flags & FLAG_HAS_PRECOMPUTED_DF),
        "has_true_underside": bool(flags & FLAG_HAS_TRUE_UNDERSIDE),
        "has_ext_chunks": bool(flags & FLAG_HAS_EXT_CHUNKS),
        "has_socket_deltas": len(dec.get("socket_deltas", [])) > 0,
        "has_attach_deltas": len(dec.get("attach_deltas", [])) > 0,
        "part_ids": [p["id"] for p in parts_out],
        "parts": parts_out,
        "socket_ids": [s["id"] for s in sockets_out],
        "sockets": sockets_out,
        "clip_ids": [str(c["id"]) for c in clips_out],
        "clips": clips_out,
    }


def write_vsvox_manifest(vsvox_path: str | Path, vsvox_bytes: bytes) -> dict[str, Any]:
    """Write `<asset>.vsvox.json` sidecar manifest right beside `vsvox_path` and return its dict."""
    import json as _json

    vp = Path(vsvox_path)
    manifest = build_vsvox_manifest(vsvox_bytes, filename=vp.name)
    out_json = vp.parent / f"{vp.name}.json"
    out_json.write_text(_json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return manifest
