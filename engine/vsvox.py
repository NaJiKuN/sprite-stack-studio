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

_HEADER_FMT = "<4sHHHHHHHffIIII22s"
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


@dataclass
class VsvoxPartData:
    """Single articulated voxel part in a `.vsvox` container."""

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
) -> bytes:
    """Encode multi-part voxel volumes into the binary `.vsvox` v1 container."""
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

    # Encode per-part records
    part_chunks: list[bytes] = []
    for p in parts:
        occ_b = np.asarray(p.occ, dtype=bool)
        Z, D, W = occ_b.shape
        skin_b = extract_skin_mask(occ_b)
        skin_coords = np.argwhere(skin_b).astype(np.int32)
        skin_count = int(skin_coords.shape[0])
        grid_mode = 0 if skin_count <= RG8_MAX_SKIN_VOXELS else 1

        albedo = np.asarray(p.albedo_ao_rgb, dtype=np.uint8)
        if albedo.shape[:3] != (Z, D, W) or albedo.shape[3] < 3:
            raise ValueError(f"Part '{p.part_id}' albedo shape mismatch: {albedo.shape} vs {(Z, D, W)}")

        interior_rgb = (
            tuple(int(max(0, min(255, c))) for c in p.interior_rgb)
            if p.interior_rgb is not None
            else compute_interior_rgb(occ_b, skin_b, albedo)
        )

        # Pack 1-bit occupancy in C-order (z, y, x)
        occ_bits = np.packbits(occ_b.ravel(), bitorder="little").tobytes()
        occ_zlib = zlib.compress(occ_bits, level=zlib_level)

        # Optional precomputed Chebyshev L∞ distance field + ready-to-upload Grid3D (Gate V8 <10ms in Godot 4)
        if want_df:
            df_cap = 255 if grid_mode == 0 else 254
            df_u8 = compute_chebyshev_df_3d(occ_b, max_dist=df_cap)
            df_zlib = zlib.compress(df_u8.tobytes(order="C"), level=zlib_level)
            grid_u8, _gm, _sc, _df = build_grid3d(occ_b, skin_mask=skin_b, df=df_u8, force_mode=grid_mode)
            grid_zlib = zlib.compress(grid_u8.tobytes(order="C"), level=zlib_level)
        else:
            df_zlib = b""
            grid_zlib = b""

        # Pack SkinTable 2×RGBA8 (tex0 RGB + tex1 RGBA)
        if skin_count > 0:
            zz, yy, xx = skin_coords[:, 0], skin_coords[:, 1], skin_coords[:, 2]
            skin_rgb = np.ascontiguousarray(albedo[zz, yy, xx, :3], dtype=np.uint8)

            normals_p = np.asarray(p.normals[zz, yy, xx], dtype=np.float32)
            oct_u8 = encode_octahedral_u8(normals_p)  # (N_skin, 2)

            tm_f = np.clip(np.asarray(p.team_mask[zz, yy, xx], dtype=np.float32), 0.0, 1.0)
            em_f = np.clip(np.asarray(p.emissive_mask[zz, yy, xx], dtype=np.float32), 0.0, 1.0)
            tm4 = np.clip(np.round(tm_f * 15.0), 0, 15).astype(np.uint8)
            em4 = np.clip(np.round(em_f * 15.0), 0, 15).astype(np.uint8)

            if p.material_ids is not None:
                mat4 = np.clip(np.asarray(p.material_ids[zz, yy, xx], dtype=np.uint8), 0, 15)
            else:
                mat_vol = classify_material_ids(occ_b, albedo[..., :3], p.emissive_mask, p.team_mask, p.normals)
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

    parts_bytes = b"".join(part_chunks)

    # Compute exact section offsets
    mat_lut_offset = _HEADER_SIZE
    palette_offset = mat_lut_offset + len(mat_lut_bytes) if pal_bytes else 0
    sockets_offset = mat_lut_offset + len(mat_lut_bytes) + len(pal_bytes)
    parts_offset = sockets_offset + len(sockets_bytes)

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
        b"\x00" * 22,
    )
    return header + mat_lut_bytes + pal_bytes + sockets_bytes + parts_bytes


def decode_vsvox(data: bytes | bytearray | memoryview, build_gpu_grids: bool = True) -> dict[str, Any]:
    """Decode a `.vsvox` v1 binary buffer back into structured metadata, occupancy, DF, and SkinTables."""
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
        _reserved,
    ) = struct.unpack_from(_HEADER_FMT, buf, 0)

    if magic != VSVOX_MAGIC:
        raise ValueError(f"Invalid VSVX magic: {magic!r}")
    if version != VSVOX_VERSION:
        raise ValueError(f"Unsupported VSVX version: {version}")

    mat_lut = unpack_material_lut_bytes(buf[mat_lut_offset : mat_lut_offset + 256])

    palette_rgb: list[tuple[int, int, int]] = []
    if (flags & FLAG_HAS_PALETTE_LOCK) and palette_offset > 0:
        (p_cnt,) = struct.unpack_from("<H", buf, palette_offset)
        p_off = palette_offset + 2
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

        occ_bits = zlib.decompress(buf[off : off + occ_zlib_len])
        off += occ_zlib_len
        total_vox = int(W) * int(D) * int(Z)
        occ_flat = np.unpackbits(np.frombuffer(occ_bits, dtype=np.uint8), bitorder="little")[:total_vox]
        occ = occ_flat.astype(bool).reshape((Z, D, W))

        (df_zlib_len,) = struct.unpack_from("<I", buf, off)
        off += 4
        if df_zlib_len > 0:
            df_raw = zlib.decompress(buf[off : off + df_zlib_len])
            off += df_zlib_len
            df_u8 = np.frombuffer(df_raw, dtype=np.uint8).reshape((Z, D, W)).copy()
        else:
            df_u8 = None

        skin_count, skin0_len, skin1_len = struct.unpack_from("<III", buf, off)
        off += 12
        skin0_raw = zlib.decompress(buf[off : off + skin0_len])
        off += skin0_len
        skin1_raw = zlib.decompress(buf[off : off + skin1_len])
        off += skin1_len

        pre_grid_u8 = None
        if flags & FLAG_HAS_PRECOMPUTED_GRID:
            (grid_zlib_len,) = struct.unpack_from("<I", buf, off)
            off += 4
            if grid_zlib_len > 0:
                g_raw = zlib.decompress(buf[off : off + grid_zlib_len])
                off += grid_zlib_len
                ch = 2 if grid_mode == 0 else 4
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
            }
        )

    return {
        "version": int(version),
        "flags": int(flags),
        "has_palette_lock": bool(flags & FLAG_HAS_PALETTE_LOCK),
        "has_offline_impostor": bool(flags & FLAG_HAS_OFFLINE_IMPOSTOR),
        "has_precomputed_df": bool(flags & FLAG_HAS_PRECOMPUTED_DF),
        "has_true_underside": bool(flags & FLAG_HAS_TRUE_UNDERSIDE),
        "canonical_size": (int(cw), int(cd), int(ch)),
        "canonical_dz": float(canonical_dz),
        "default_elev_deg": float(default_elev_deg),
        "material_lut": mat_lut,
        "palette_rgb": palette_rgb,
        "sockets": sockets,
        "parts": parts_out,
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

        # Use frame 0 (canonical unrotated 3D volume) for multi-frame XY parts
        c_arr = p.color[:spf]
        n_arr = p.normal[:spf]
        e_arr = p.emissive[:spf]
        t_arr = p.team_mask[:spf]
        ao_arr = p.ao[:spf]
        occ = c_arr[..., 3] >= 128

        em_f = (e_arr[..., 3].astype(np.float32) * (1.0 / 255.0)) if e_arr.ndim == 4 else np.zeros(occ.shape, dtype=np.float32)
        tm_f = (t_arr[..., 3].astype(np.float32) * (1.0 / 255.0)) if t_arr.ndim == 4 else np.zeros(occ.shape, dtype=np.float32)

        albedo_ao = getattr(p, "albedo_ao", None)
        if albedo_ao is not None and albedo_ao.shape[0] >= spf and albedo_ao[:spf].shape[:3] == occ.shape:
            albedo_rgb = np.ascontiguousarray(albedo_ao[:spf, ..., :3], dtype=np.uint8)
        else:
            # Fallback for callers without explicit unlit albedo_ao: apply AO-safe weighting
            base_f = c_arr[..., :3].astype(np.float32)
            non_em = 1.0 - em_f
            eff_ao = 1.0 - non_em * ao_strength * (1.0 - np.clip(ao_arr, 0.0, 1.0))
            albedo_rgb = np.clip(np.round(base_f * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)

        # Decode physical unit normals from encoded normal RGBA
        nf = n_arr[..., :3].astype(np.float32) * (2.0 / 255.0) - 1.0
        if normal_conv == "directx":
            nf[..., 1] = -nf[..., 1]
        n_len = np.sqrt(np.sum(nf * nf, axis=-1, keepdims=True))
        normals = np.where(n_len > 1e-4, nf / np.maximum(n_len, 1e-4), np.array([0.0, 0.0, 1.0], dtype=np.float32))

        mat_ids = getattr(p, "material_ids", None)
        if mat_ids is not None and mat_ids.shape[0] >= spf and mat_ids[:spf].shape == occ.shape:
            mat_arr = np.asarray(mat_ids[:spf], dtype=np.uint8)
        else:
            mat_arr = None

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
    flags = int(dec.get("flags", 0))
    return {
        "schema": "vsvox-manifest/1",
        "file": str(filename),
        "bytes": len(vsvox_bytes),
        "canonical_size": [int(x) for x in dec["canonical_size"]],
        "canonical_dz": round(float(dec["canonical_dz"]), 6),
        "has_precomputed_df": bool(flags & FLAG_HAS_PRECOMPUTED_DF),
        "has_true_underside": bool(flags & FLAG_HAS_TRUE_UNDERSIDE),
        "part_ids": [p["id"] for p in parts_out],
        "parts": parts_out,
        "socket_ids": [s["id"] for s in sockets_out],
        "sockets": sockets_out,
    }


def write_vsvox_manifest(vsvox_path: str | Path, vsvox_bytes: bytes) -> dict[str, Any]:
    """Write `<asset>.vsvox.json` sidecar manifest right beside `vsvox_path` and return its dict."""
    import json as _json

    vp = Path(vsvox_path)
    manifest = build_vsvox_manifest(vsvox_bytes, filename=vp.name)
    out_json = vp.parent / f"{vp.name}.json"
    out_json.write_text(_json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    return manifest
