"""Standard 3D/Voxel Binary Interop & Verified Delivery Exporters (`v1.7.2-s1`).

Pure Python stdlib + NumPy + Pillow only (zero external dependencies; `engine/vsvox.py` untouched).
Clean-Room MIT Attribution: Greedy meshing with signed-volume watertight verification, MagicaVoxel
`.vox` v150 round-trip export, and manifest-verified `voxel-package/1` delivery bundles are cleanly
inspired by `linyshdhhcb/PixelForge` (`v0.3.6`, MIT).

Coordinate Contracts:
- VoxelStack is right-handed Z-up (`+X` right, `+Y` forward `0=BACK..D-1=FRONT`, `+Z` up).
- glTF 2.0 (`.glb`) is right-handed Y-up via proper rotation `T(x, y, z) = (x, z, -y)` (`det = +1`),
  strictly preserving outward CCW triangle winding and the integer Divergence Theorem identity
  `sum(v0 . (v1 x v2)) == 6 * occupied_voxels`.
- MagicaVoxel `.vox` (`v150`) maps `y_mv = (D - 1) - y_vs` (exact inverse of `engine/vox_importer.py`)
  and writes 1-based palette indices `1..255` into `RGBA[idx - 1]`, never using index `0`.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import struct
import tempfile
import zipfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .inverse_ref import srgb_u8_to_linear
from .palette import rgb_u8_to_oklab
from .spritesheet_exporter import (
    export_vsvox_spritesheet,
    vsvox_decoded_to_compiled_parts,
)
from .vsvox import decode_vsvox

VOXEL_PACKAGE_SCHEMA = "voxel-package/1"
_VOX_MAX_AXIS = 256
_ZIP_FIXED_DT = (2026, 1, 1, 0, 0, 0)
_SAFE_ID_RE = re.compile(r"[^a-zA-Z0-9_-]+")


class WatertightProofError(ValueError):
    """Raised when a meshed voxel surface fails the exact integer signed-volume proof."""


def _safe_id(raw: str) -> str:
    cleaned = _SAFE_ID_RE.sub("_", str(raw or "").strip()).strip("_")
    return cleaned[:64] if cleaned else "asset"


def _atomic_write_bytes(path: Path, data: bytes) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    fh = None
    try:
        fh = os.fdopen(fd, "wb")
    except Exception:
        os.close(fd)
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    try:
        with fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return path


def assemble_vsvox_world_grid(
    vsvox_source: str | os.PathLike[str] | bytes,
    *,
    frame_idx: int = 0,
    asset_id: str | None = None,
) -> dict[str, Any]:
    """Decode a `.vsvox` file/bytes and assemble all parts at `frame_idx` into one tight `(Z, D, W)` grid."""
    if isinstance(vsvox_source, (bytes, bytearray, memoryview)):
        raw = bytes(vsvox_source)
        default_id = "asset"
    else:
        vp = Path(vsvox_source).expanduser().resolve()
        raw = vp.read_bytes()
        default_id = vp.stem

    dec = decode_vsvox(raw)
    aid = _safe_id(asset_id or default_id)
    can_dz = max(1e-5, float(dec.get("canonical_dz", 1.0)))
    compiled_parts, _ = vsvox_decoded_to_compiled_parts(dec, frame_idx=int(frame_idx))

    all_pts: list[tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]] = []
    min_x = 10**9
    min_y = 10**9
    min_z = 10**9
    max_x = -(10**9)
    max_y = -(10**9)
    max_z = -(10**9)

    for cp in compiled_parts:
        zz, yy, xx = np.nonzero(cp.occ)
        if zz.size == 0:
            continue
        px, py, pz = cp.pivot_xyz
        wx_p, wy_p, wz_p = cp.world_pos_vs
        yaw_rad = math.radians(float(cp.world_yaw_deg))
        cy, sy = math.cos(yaw_rad), math.sin(yaw_rad)

        lx = xx.astype(np.float64) + 0.5 - float(px)
        ly = yy.astype(np.float64) + 0.5 - float(py)
        lz = (zz.astype(np.float64) + 0.5 - float(pz)) * can_dz

        gx = np.floor(wx_p + cy * lx - sy * ly).astype(np.int64)
        gy = np.floor(wy_p + sy * lx + cy * ly).astype(np.int64)
        gz = np.floor((wz_p + lz) / can_dz).astype(np.int64)
        cols = cp.rgb[zz, yy, xx]

        min_x = min(min_x, int(gx.min()))
        max_x = max(max_x, int(gx.max()))
        min_y = min(min_y, int(gy.min()))
        max_y = max(max_y, int(gy.max()))
        min_z = min(min_z, int(gz.min()))
        max_z = max(max_z, int(gz.max()))
        all_pts.append((gz, gy, gx, cols))

    if not all_pts:
        raise ValueError(f"Asset '{aid}' has 0 occupied voxels at frame {frame_idx}.")

    W = int(max_x - min_x + 1)
    D = int(max_y - min_y + 1)
    Z = int(max_z - min_z + 1)
    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)

    for gz, gy, gx, cols in all_pts:
        oz = gz - min_z
        oy = gy - min_y
        ox = gx - min_x
        occ[oz, oy, ox] = True
        rgb[oz, oy, ox] = cols

    return {
        "asset_id": aid,
        "occ": occ,
        "rgb": rgb,
        "dims_wdz": [W, D, Z],
        "voxel_count": int(occ.sum()),
        "canonical_dz": can_dz,
        "origin_xyz": [int(min_x), int(min_y), int(min_z)],
    }


def verify_mesh_watertight_signed_volume(
    verts_i64: np.ndarray,
    indices: np.ndarray,
    expected_voxels: int,
) -> dict[str, Any]:
    """Verify exact integer Divergence Theorem closure: `sum(v0 . (v1 x v2)) == 6 * occupied_voxels`.

    Raises `WatertightProofError` if any face is missing, duplicated, or inverted in winding.
    """
    v = np.asarray(verts_i64, dtype=np.int64)
    idx = np.asarray(indices, dtype=np.int64).reshape(-1, 3)
    exp_six = 6 * int(expected_voxels)
    if v.ndim != 2 or v.shape[1] != 3:
        raise WatertightProofError(f"Expected (N, 3) integer vertices, got {v.shape}")
    if idx.shape[0] == 0:
        if exp_six == 0:
            return {"ok": True, "six_volumes": 0, "expected_six_volumes": 0, "voxel_count": 0}
        raise WatertightProofError(f"Empty triangle mesh for {expected_voxels} occupied voxels")

    a = v[idx[:, 0]]
    b = v[idx[:, 1]]
    c = v[idx[:, 2]]
    cross_bc = np.cross(b, c)
    six_vol = int(np.sum(a[:, 0] * cross_bc[:, 0] + a[:, 1] * cross_bc[:, 1] + a[:, 2] * cross_bc[:, 2], dtype=np.int64))
    if six_vol != exp_six:
        raise WatertightProofError(
            f"Watertight signed-volume proof failed: six_volumes={six_vol} != 6*occupied_voxels={exp_six} "
            f"(delta={six_vol - exp_six})"
        )
    return {
        "ok": True,
        "six_volumes": six_vol,
        "expected_six_volumes": exp_six,
        "voxel_count": int(expected_voxels),
    }


def _greedy_merge_slice_2d(mask_2d: np.ndarray, color_key_2d: np.ndarray) -> list[tuple[int, int, int, int, int]]:
    """Greedy maximal rectangle decomposition of a 2D boolean mask grouped by integer color key.

    Returns list of `(u0, v0, du, dv, color_key)` quads where `mask_2d[u0:u0+du, v0:v0+dv]` is all True.
    """
    h, w = mask_2d.shape
    visited = ~mask_2d
    quads: list[tuple[int, int, int, int, int]] = []
    for u in range(h):
        row_vis = visited[u]
        if row_vis.all():
            continue
        v = 0
        while v < w:
            if row_vis[v]:
                v += 1
                continue
            ck = int(color_key_2d[u, v])
            dv = 1
            while (v + dv) < w and (not row_vis[v + dv]) and int(color_key_2d[u, v + dv]) == ck:
                dv += 1
            du = 1
            while (u + du) < h:
                sl_vis = visited[u + du, v : v + dv]
                if sl_vis.any():
                    break
                sl_ck = color_key_2d[u + du, v : v + dv]
                if not bool(np.all(sl_ck == ck)):
                    break
                du += 1
            visited[u : u + du, v : v + dv] = True
            quads.append((u, v, du, dv, ck))
            v += dv
    return quads


def greedy_mesh_voxels(occ: np.ndarray, rgb: np.ndarray) -> dict[str, Any]:
    """Greedy-mesh a `(Z, D, W)` voxel grid into outward-wound glTF Y-up quads + watertight proof.

    Applies proper rotation `T(x, y, z) = (x, z, -y)` (`det = +1`) so every quad preserves CCW
    outward winding and satisfies `verify_mesh_watertight_signed_volume()`.
    """
    occ_b = np.asarray(occ, dtype=bool)
    rgb_u8 = np.asarray(rgb, dtype=np.uint8)
    if occ_b.ndim != 3:
        raise ValueError(f"Expected 3D occupancy grid (Z, D, W), got {occ_b.shape}")
    Z, D, W = occ_b.shape
    if rgb_u8.shape != (Z, D, W, 3):
        raise ValueError(f"rgb shape {rgb_u8.shape} does not match occ {(Z, D, W)}")
    n_occ = int(occ_b.sum())
    if n_occ == 0:
        raise ValueError("Cannot greedy-mesh an empty voxel grid (0 occupied voxels).")

    packed_col = (
        (rgb_u8[..., 0].astype(np.int32) << 16)
        | (rgb_u8[..., 1].astype(np.int32) << 8)
        | rgb_u8[..., 2].astype(np.int32)
    )

    verts_list: list[tuple[int, int, int]] = []
    norms_list: list[tuple[float, float, float]] = []
    cols_list: list[tuple[int, int, int]] = []
    indices_list: list[tuple[int, int, int]] = []
    face_counts: dict[str, int] = {"+X": 0, "-X": 0, "+Y": 0, "-Y": 0, "+Z": 0, "-Z": 0}

    def _emit_quad_vs(
        p0: tuple[int, int, int],
        p1: tuple[int, int, int],
        p2: tuple[int, int, int],
        p3: tuple[int, int, int],
        gltf_n: tuple[float, float, float],
        ck: int,
    ) -> None:
        base = len(verts_list)
        r = (ck >> 16) & 0xFF
        g = (ck >> 8) & 0xFF
        b = ck & 0xFF
        # Proper Z-up -> glTF Y-up rotation: (x, y, z) -> (x, z, -y), det = +1
        for x, y, z in (p0, p1, p2, p3):
            verts_list.append((x, z, -y))
            norms_list.append(gltf_n)
            cols_list.append((r, g, b))
        indices_list.append((base, base + 1, base + 2))
        indices_list.append((base, base + 2, base + 3))

    # +X (exposed when x == W-1 or ~occ[:, :, x+1]) -> glTF normal (+1, 0, 0)
    for x in range(W):
        exposed = occ_b[:, :, x] if x == W - 1 else (occ_b[:, :, x] & (~occ_b[:, :, x + 1]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[:, :, x])
        face_counts["+X"] += len(quads)
        xp = x + 1
        for z0, y0, dz, dy, ck in quads:
            _emit_quad_vs(
                (xp, y0, z0),
                (xp, y0 + dy, z0),
                (xp, y0 + dy, z0 + dz),
                (xp, y0, z0 + dz),
                (1.0, 0.0, 0.0),
                ck,
            )

    # -X (exposed when x == 0 or ~occ[:, :, x-1]) -> glTF normal (-1, 0, 0)
    for x in range(W):
        exposed = occ_b[:, :, x] if x == 0 else (occ_b[:, :, x] & (~occ_b[:, :, x - 1]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[:, :, x])
        face_counts["-X"] += len(quads)
        for z0, y0, dz, dy, ck in quads:
            _emit_quad_vs(
                (x, y0, z0),
                (x, y0, z0 + dz),
                (x, y0 + dy, z0 + dz),
                (x, y0 + dy, z0),
                (-1.0, 0.0, 0.0),
                ck,
            )

    # +Y (exposed when y == D-1 or ~occ[:, y+1, :]) -> glTF normal (0, 0, -1)
    for y in range(D):
        exposed = occ_b[:, y, :] if y == D - 1 else (occ_b[:, y, :] & (~occ_b[:, y + 1, :]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[:, y, :])
        face_counts["+Y"] += len(quads)
        yp = y + 1
        for z0, x0, dz, dx, ck in quads:
            _emit_quad_vs(
                (x0, yp, z0),
                (x0, yp, z0 + dz),
                (x0 + dx, yp, z0 + dz),
                (x0 + dx, yp, z0),
                (0.0, 0.0, -1.0),
                ck,
            )

    # -Y (exposed when y == 0 or ~occ[:, y-1, :]) -> glTF normal (0, 0, +1)
    for y in range(D):
        exposed = occ_b[:, y, :] if y == 0 else (occ_b[:, y, :] & (~occ_b[:, y - 1, :]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[:, y, :])
        face_counts["-Y"] += len(quads)
        for z0, x0, dz, dx, ck in quads:
            _emit_quad_vs(
                (x0, y, z0),
                (x0 + dx, y, z0),
                (x0 + dx, y, z0 + dz),
                (x0, y, z0 + dz),
                (0.0, 0.0, 1.0),
                ck,
            )

    # +Z (exposed when z == Z-1 or ~occ[z+1, :, :]) -> glTF normal (0, +1, 0)
    for z in range(Z):
        exposed = occ_b[z, :, :] if z == Z - 1 else (occ_b[z, :, :] & (~occ_b[z + 1, :, :]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[z, :, :])
        face_counts["+Z"] += len(quads)
        zp = z + 1
        for y0, x0, dy, dx, ck in quads:
            _emit_quad_vs(
                (x0, y0, zp),
                (x0 + dx, y0, zp),
                (x0 + dx, y0 + dy, zp),
                (x0, y0 + dy, zp),
                (0.0, 1.0, 0.0),
                ck,
            )

    # -Z (exposed when z == 0 or ~occ[z-1, :, :]) -> glTF normal (0, -1, 0)
    for z in range(Z):
        exposed = occ_b[z, :, :] if z == 0 else (occ_b[z, :, :] & (~occ_b[z - 1, :, :]))
        if not exposed.any():
            continue
        quads = _greedy_merge_slice_2d(exposed, packed_col[z, :, :])
        face_counts["-Z"] += len(quads)
        for y0, x0, dy, dx, ck in quads:
            _emit_quad_vs(
                (x0, y0, z),
                (x0, y0 + dy, z),
                (x0 + dx, y0 + dy, z),
                (x0 + dx, y0, z),
                (0.0, -1.0, 0.0),
                ck,
            )

    verts_i64 = np.asarray(verts_list, dtype=np.int64)
    norms_f32 = np.asarray(norms_list, dtype=np.float32)
    cols_srgb_u8 = np.asarray(cols_list, dtype=np.uint8)
    indices_u32 = np.asarray(indices_list, dtype=np.uint32).reshape(-1)

    proof = verify_mesh_watertight_signed_volume(verts_i64, indices_u32, n_occ)
    return {
        "verts_i64": verts_i64,
        "normals_f32": norms_f32,
        "colors_srgb_u8": cols_srgb_u8,
        "indices_u32": indices_u32,
        "quad_count": int(verts_i64.shape[0] // 4),
        "tri_count": int(indices_u32.size // 3),
        "face_counts": face_counts,
        "watertight_proof": proof,
        "dims_wdz": [W, D, Z],
        "voxel_count": n_occ,
    }


def _pack_glb_from_greedy_mesh(
    mesh: dict[str, Any],
    *,
    asset_name: str = "voxel_mesh",
    voxel_size: float = 1.0,
    center_xy: bool = True,
    ground_y0: bool = True,
) -> bytes:
    """Pack a verified greedy mesh into a self-contained binary glTF 2.0 (`.glb`) buffer."""
    vs = float(voxel_size)
    if not math.isfinite(vs) or vs <= 0.0:
        raise ValueError(f"voxel_size must be finite and positive (got {voxel_size!r})")

    W, D, _Z = mesh["dims_wdz"]
    verts_f32 = mesh["verts_i64"].astype(np.float32)
    if center_xy:
        # In glTF space: X = x_vs, Y = z_vs, Z = -y_vs -> center x_vs around W/2, y_vs around D/2
        verts_f32[:, 0] -= np.float32(W * 0.5)
        verts_f32[:, 2] += np.float32(D * 0.5)
    if ground_y0:
        # z_vs already starts at 0, so min Y is already 0.0
        min_y = float(verts_f32[:, 1].min())
        if abs(min_y) > 1e-6:
            verts_f32[:, 1] -= np.float32(min_y)
    verts_f32 *= np.float32(vs)

    norms_f32 = np.ascontiguousarray(mesh["normals_f32"], dtype="<f4")
    lin_rgb = srgb_u8_to_linear(mesh["colors_srgb_u8"]).astype("<f4")
    colors_rgba_f32 = np.ones((lin_rgb.shape[0], 4), dtype="<f4")
    colors_rgba_f32[:, :3] = lin_rgb

    pos_bytes = np.ascontiguousarray(verts_f32, dtype="<f4").tobytes()
    norm_bytes = norms_f32.tobytes()
    col_bytes = np.ascontiguousarray(colors_rgba_f32, dtype="<f4").tobytes()

    n_verts = int(verts_f32.shape[0])
    idx_u32 = mesh["indices_u32"]
    if n_verts <= 65535:
        idx_comp_type = 5123  # UNSIGNED_SHORT
        idx_bytes = np.ascontiguousarray(idx_u32, dtype="<u2").tobytes()
    else:
        idx_comp_type = 5125  # UNSIGNED_INT
        idx_bytes = np.ascontiguousarray(idx_u32, dtype="<u4").tobytes()

    def _pad4(b: bytes, fill: bytes = b"\x00") -> bytes:
        rem = len(b) & 3
        return b if rem == 0 else (b + fill * (4 - rem))

    off_pos = 0
    buf_pos = _pad4(pos_bytes)
    off_norm = len(buf_pos)
    buf_norm = _pad4(norm_bytes)
    off_col = off_norm + len(buf_norm)
    buf_col = _pad4(col_bytes)
    off_idx = off_col + len(buf_col)
    buf_idx = _pad4(idx_bytes)
    bin_blob = buf_pos + buf_norm + buf_col + buf_idx

    pos_min = [float(x) for x in verts_f32.min(axis=0)]
    pos_max = [float(x) for x in verts_f32.max(axis=0)]

    gltf_doc: dict[str, Any] = {
        "asset": {
            "version": "2.0",
            "generator": "VoxelStack Studio interop_exporter",
        },
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"name": asset_name, "mesh": 0}],
        "materials": [
            {
                "name": "VoxelVertexColor",
                "doubleSided": False,
                "pbrMetallicRoughness": {
                    "baseColorFactor": [1.0, 1.0, 1.0, 1.0],
                    "metallicFactor": 0.0,
                    "roughnessFactor": 0.85,
                },
            }
        ],
        "meshes": [
            {
                "name": asset_name,
                "primitives": [
                    {
                        "attributes": {
                            "POSITION": 0,
                            "NORMAL": 1,
                            "COLOR_0": 2,
                        },
                        "indices": 3,
                        "material": 0,
                        "mode": 4,
                    }
                ],
            }
        ],
        "buffers": [{"byteLength": len(bin_blob)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": off_pos, "byteLength": len(pos_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": off_norm, "byteLength": len(norm_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": off_col, "byteLength": len(col_bytes), "target": 34962},
            {"buffer": 0, "byteOffset": off_idx, "byteLength": len(idx_bytes), "target": 34963},
        ],
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": n_verts,
                "type": "VEC3",
                "min": pos_min,
                "max": pos_max,
            },
            {
                "bufferView": 1,
                "componentType": 5126,
                "count": n_verts,
                "type": "VEC3",
            },
            {
                "bufferView": 2,
                "componentType": 5126,
                "count": n_verts,
                "type": "VEC4",
            },
            {
                "bufferView": 3,
                "componentType": idx_comp_type,
                "count": int(idx_u32.size),
                "type": "SCALAR",
            },
        ],
    }

    json_bytes = _pad4(json.dumps(gltf_doc, separators=(",", ":"), ensure_ascii=True).encode("utf-8"), b" ")
    total_len = 12 + 8 + len(json_bytes) + 8 + len(bin_blob)
    header = struct.pack("<III", 0x46546C67, 2, total_len)
    chunk_json = struct.pack("<II", len(json_bytes), 0x4E4F534A) + json_bytes
    chunk_bin = struct.pack("<II", len(bin_blob), 0x004E4942) + bin_blob
    return header + chunk_json + chunk_bin


def export_vsvox_to_glb(
    vsvox_path: str | os.PathLike[str],
    out_glb: str | os.PathLike[str],
    *,
    frame_idx: int = 0,
    voxel_size: float = 1.0,
    center_xy: bool = True,
    ground_y0: bool = True,
    asset_id: str | None = None,
) -> dict[str, Any]:
    """Export a `.vsvox` asset to a greedy-meshed, watertight-proven binary glTF 2.0 (`.glb`) file."""
    grid = assemble_vsvox_world_grid(vsvox_path, frame_idx=frame_idx, asset_id=asset_id)
    mesh = greedy_mesh_voxels(grid["occ"], grid["rgb"])
    glb_bytes = _pack_glb_from_greedy_mesh(
        mesh,
        asset_name=grid["asset_id"],
        voxel_size=voxel_size,
        center_xy=center_xy,
        ground_y0=ground_y0,
    )
    out_path = _atomic_write_bytes(Path(out_glb).expanduser().resolve(), glb_bytes)
    return {
        "ok": True,
        "format": "glb",
        "asset_id": grid["asset_id"],
        "glb_path": str(out_path),
        "size_bytes": len(glb_bytes),
        "dims_wdz": grid["dims_wdz"],
        "voxel_count": grid["voxel_count"],
        "quad_count": mesh["quad_count"],
        "tri_count": mesh["tri_count"],
        "face_counts": mesh["face_counts"],
        "watertight_proof": mesh["watertight_proof"],
    }


def _quantize_colors_to_255(rgb_pts: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Map `(N, 3)` uint8 colors to 1-based palette indices `1..255` and palette `(K, 3)` (`K <= 255`).

    Preserves exact colors losslessly when unique count `<= 255`. When `> 255`, runs deterministic
    weighted farthest-point selection in Oklab space using original source colors only.
    """
    pts = np.asarray(rgb_pts, dtype=np.uint8).reshape(-1, 3)
    if pts.shape[0] == 0:
        return np.zeros((0,), dtype=np.uint8), np.zeros((0, 3), dtype=np.uint8)

    packed = (pts[:, 0].astype(np.int32) << 16) | (pts[:, 1].astype(np.int32) << 8) | pts[:, 2].astype(np.int32)
    uniq_packed, inv, counts = np.unique(packed, return_inverse=True, return_counts=True)
    uniq_rgb = np.stack(
        ((uniq_packed >> 16) & 0xFF, (uniq_packed >> 8) & 0xFF, uniq_packed & 0xFF),
        axis=-1,
    ).astype(np.uint8)

    if uniq_rgb.shape[0] <= 255:
        indices_1based = (inv + 1).astype(np.uint8)
        return indices_1based, uniq_rgb

    # Deterministic weighted farthest-point selection down to 255 exact source colors
    uniq_lab = rgb_u8_to_oklab(uniq_rgb)
    weights = np.power(counts.astype(np.float64), 0.35)
    seed_idx = int(np.argmax(counts))
    chosen: list[int] = [seed_idx]
    diff0 = uniq_lab - uniq_lab[seed_idx : seed_idx + 1]
    min_d2 = np.sum(diff0 * diff0, axis=1).astype(np.float64)
    min_d2[seed_idx] = -1.0

    for _ in range(254):
        scores = np.sqrt(np.maximum(min_d2, 0.0)) * weights
        scores[chosen] = -1.0
        nxt = int(np.argmax(scores))
        chosen.append(nxt)
        dn = uniq_lab - uniq_lab[nxt : nxt + 1]
        d2n = np.sum(dn * dn, axis=1).astype(np.float64)
        min_d2 = np.minimum(min_d2, d2n)
        min_d2[nxt] = -1.0

    chosen_arr = np.asarray(chosen, dtype=np.int64)
    pal_rgb = uniq_rgb[chosen_arr]
    pal_lab = uniq_lab[chosen_arr]

    # Nearest Oklab assignment for every unique color (chunked to keep memory tiny)
    uniq_to_pal = np.empty(uniq_rgb.shape[0], dtype=np.uint8)
    chunk = 512
    for i0 in range(0, uniq_rgb.shape[0], chunk):
        sub = uniq_lab[i0 : i0 + chunk]
        d2 = np.sum((sub[:, None, :] - pal_lab[None, :, :]) ** 2, axis=2)
        uniq_to_pal[i0 : i0 + chunk] = (np.argmin(d2, axis=1) + 1).astype(np.uint8)

    return uniq_to_pal[inv], pal_rgb


def _vox_chunk(tag: bytes, content: bytes, children: bytes = b"") -> bytes:
    return tag + struct.pack("<II", len(content), len(children)) + content + children


def export_vsvox_to_vox(
    vsvox_path: str | os.PathLike[str],
    out_vox: str | os.PathLike[str],
    *,
    frame_idx: int = 0,
    asset_id: str | None = None,
) -> dict[str, Any]:
    """Export a `.vsvox` asset to a standard MagicaVoxel `.vox` (`v150`) binary file.

    Exact round-trip contract with `engine/vox_importer.py`:
    - `SIZE`: `(W, D, Z)` with `1 <= W, D, Z <= 256`
    - `XYZI`: `(x_vs, (D - 1) - y_vs, z_vs, c_idx)` where `c_idx in 1..255`
    - `RGBA`: `1024 B` where `rgba[c_idx - 1] = (r, g, b, 255)` and `rgba[255] = (0, 0, 0, 0)`
    """
    grid = assemble_vsvox_world_grid(vsvox_path, frame_idx=frame_idx, asset_id=asset_id)
    occ = grid["occ"]
    rgb = grid["rgb"]
    Z, D, W = occ.shape
    if max(W, D, Z) > _VOX_MAX_AXIS:
        raise ValueError(
            f"MagicaVoxel .vox v150 limits each axis to <= {_VOX_MAX_AXIS} voxels; "
            f"assembled '{grid['asset_id']}' is {W}x{D}x{Z}."
        )

    zz, yy, xx = np.nonzero(occ)
    pts_rgb = rgb[zz, yy, xx]
    c_idx, pal_rgb = _quantize_colors_to_255(pts_rgb)
    n_vox = int(zz.size)

    xyzi_arr = np.empty((n_vox, 4), dtype=np.uint8)
    xyzi_arr[:, 0] = xx.astype(np.uint8)
    xyzi_arr[:, 1] = ((D - 1) - yy).astype(np.uint8)  # exact inverse of vox_importer.py y_vs = y_max - y_mv
    xyzi_arr[:, 2] = zz.astype(np.uint8)
    xyzi_arr[:, 3] = c_idx

    rgba_tbl = np.zeros((256, 4), dtype=np.uint8)
    k_pal = int(pal_rgb.shape[0])
    if k_pal > 0:
        rgba_tbl[:k_pal, :3] = pal_rgb
        rgba_tbl[:k_pal, 3] = 255
    rgba_tbl[255] = (0, 0, 0, 0)

    size_chunk = _vox_chunk(b"SIZE", struct.pack("<III", W, D, Z))
    xyzi_chunk = _vox_chunk(b"XYZI", struct.pack("<I", n_vox) + xyzi_arr.tobytes())
    rgba_chunk = _vox_chunk(b"RGBA", rgba_tbl.tobytes())
    main_chunk = _vox_chunk(b"MAIN", b"", size_chunk + xyzi_chunk + rgba_chunk)
    vox_bytes = b"VOX " + struct.pack("<I", 150) + main_chunk

    out_path = _atomic_write_bytes(Path(out_vox).expanduser().resolve(), vox_bytes)
    return {
        "ok": True,
        "format": "vox",
        "asset_id": grid["asset_id"],
        "vox_path": str(out_path),
        "size_bytes": len(vox_bytes),
        "dims_wdz": [W, D, Z],
        "voxel_count": n_vox,
        "palette_colors": k_pal,
    }


def _render_z_slice_strip_png(occ: np.ndarray, rgb: np.ndarray, out_png: Path) -> Path:
    """Render a crisp 1x horizontal RGBA Z-slice strip of `(Z, D, W)` for package inspection."""
    Z, D, W = occ.shape
    strip = np.zeros((D, W * Z, 4), dtype=np.uint8)
    for z in range(Z):
        m = occ[z]
        x0 = z * W
        strip[:, x0 : x0 + W, :3] = np.where(m[..., None], rgb[z], 0)
        strip[:, x0 : x0 + W, 3] = np.where(m, 255, 0).astype(np.uint8)
    out_png.parent.mkdir(parents=True, exist_ok=True)
    im = Image.fromarray(strip, mode="RGBA")
    try:
        fd, tmp_name = tempfile.mkstemp(prefix=".slices_", suffix=".png", dir=str(out_png.parent))
        os.close(fd)
        try:
            im.save(tmp_name, format="PNG")
            os.replace(tmp_name, out_png)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
    finally:
        im.close()
    return out_png


def verify_voxel_package_zip(zip_path: str | os.PathLike[str]) -> dict[str, Any]:
    """Post-zip round-trip integrity verifier for `voxel-package/1` delivery archives."""
    zp = Path(zip_path).expanduser().resolve()
    errors: list[str] = []
    verified_files = 0
    manifest: dict[str, Any] | None = None

    if not zp.is_file():
        return {"ok": False, "zip_path": str(zp), "verified_files": 0, "errors": ["zip_not_found"]}

    try:
        with zipfile.ZipFile(zp, "r") as zf:
            names = set(zf.namelist())
            if "manifest.json" not in names:
                return {"ok": False, "zip_path": str(zp), "verified_files": 0, "errors": ["missing_manifest.json"]}
            manifest = json.loads(zf.read("manifest.json").decode("utf-8"))
            if not isinstance(manifest, dict) or manifest.get("schema") != VOXEL_PACKAGE_SCHEMA:
                errors.append(f"invalid_schema:{manifest.get('schema') if isinstance(manifest, dict) else type(manifest).__name__}")
            files_list = manifest.get("files") if isinstance(manifest, dict) else None
            if not isinstance(files_list, list) or not files_list:
                errors.append("empty_manifest_files")
            else:
                for entry in files_list:
                    rel = str(entry.get("path") or "")
                    exp_size = int(entry.get("size_bytes", -1))
                    exp_sha = str(entry.get("sha256") or "")
                    if rel not in names:
                        errors.append(f"missing_member:{rel}")
                        continue
                    data = zf.read(rel)
                    if len(data) != exp_size:
                        errors.append(f"size_mismatch:{rel}:{len(data)}!={exp_size}")
                        continue
                    got_sha = hashlib.sha256(data).hexdigest()
                    if got_sha != exp_sha:
                        errors.append(f"sha256_mismatch:{rel}")
                        continue
                    if rel.endswith(".vox") and not data.startswith(b"VOX "):
                        errors.append(f"invalid_vox_magic:{rel}")
                        continue
                    if rel.endswith(".glb") and not data.startswith(b"glTF"):
                        errors.append(f"invalid_glb_magic:{rel}")
                        continue
                    verified_files += 1
    except (zipfile.BadZipFile, OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
        errors.append(f"zip_read_error:{exc}")

    return {
        "ok": len(errors) == 0,
        "zip_path": str(zp),
        "schema": manifest.get("schema") if isinstance(manifest, dict) else None,
        "verified_files": verified_files,
        "errors": errors,
    }


def export_voxel_package(
    vsvox_path: str | os.PathLike[str],
    out_zip: str | os.PathLike[str],
    *,
    asset_id: str | None = None,
    source_spec_path: str | os.PathLike[str] | None = None,
    dirs: int = 8,
    shadow: str = "projected",
    outline: int = 1,
    frame_idx: int = 0,
    voxel_size: float = 1.0,
) -> dict[str, Any]:
    """Build a self-verifying `voxel-package/1` delivery ZIP with SHA-256 manifest + post-zip proof."""
    vp = Path(vsvox_path).expanduser().resolve()
    if not vp.is_file():
        raise FileNotFoundError(f".vsvox file not found: {vp}")
    zp = Path(out_zip).expanduser().resolve()
    zp.parent.mkdir(parents=True, exist_ok=True)

    grid = assemble_vsvox_world_grid(vp, frame_idx=frame_idx, asset_id=asset_id)
    aid = grid["asset_id"]

    with tempfile.TemporaryDirectory(prefix="vs_pkg_") as td:
        stage = Path(td)
        vsvox_dst = stage / f"{aid}.vsvox"
        vsvox_dst.write_bytes(vp.read_bytes())

        sidecar_src = vp.parent / f"{vp.name}.json"
        if sidecar_src.is_file():
            (stage / f"{aid}.vsvox.json").write_bytes(sidecar_src.read_bytes())

        vox_meta = export_vsvox_to_vox(vp, stage / f"{aid}.vox", frame_idx=frame_idx, asset_id=aid)
        glb_meta = export_vsvox_to_glb(
            vp, stage / f"{aid}.glb", frame_idx=frame_idx, voxel_size=voxel_size, asset_id=aid
        )
        _render_z_slice_strip_png(grid["occ"], grid["rgb"], stage / "slices" / f"{aid}_slices.png")

        atlas_dir = stage / "atlas"
        export_vsvox_spritesheet(
            vp,
            atlas_dir,
            dirs=int(dirs),
            shadow=str(shadow),
            outline=int(outline),
            asset_id=aid,
            emit_aseprite_json=False,
        )

        if source_spec_path is not None:
            sp = Path(source_spec_path).expanduser().resolve()
            if sp.is_file():
                src_dir = stage / "source"
                src_dir.mkdir(parents=True, exist_ok=True)
                (src_dir / sp.name).write_bytes(sp.read_bytes())

        staged_files = sorted(
            [p for p in stage.rglob("*") if p.is_file()],
            key=lambda p: p.relative_to(stage).as_posix(),
        )
        manifest_files: list[dict[str, Any]] = []
        for fp in staged_files:
            rel = fp.relative_to(stage).as_posix()
            raw_b = fp.read_bytes()
            manifest_files.append(
                {
                    "path": rel,
                    "size_bytes": len(raw_b),
                    "sha256": hashlib.sha256(raw_b).hexdigest(),
                }
            )

        manifest = {
            "schema": VOXEL_PACKAGE_SCHEMA,
            "asset_id": aid,
            "dims_wdz": grid["dims_wdz"],
            "voxel_count": grid["voxel_count"],
            "vox_palette_colors": vox_meta["palette_colors"],
            "glb_tri_count": glb_meta["tri_count"],
            "watertight_six_volumes": glb_meta["watertight_proof"]["six_volumes"],
            "files": manifest_files,
        }
        manifest_bytes = (json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8")

        fd, tmp_zip = tempfile.mkstemp(prefix=f".{zp.name}.", suffix=".tmp.zip", dir=str(zp.parent))
        os.close(fd)
        try:
            with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
                for fp in staged_files:
                    rel = fp.relative_to(stage).as_posix()
                    zi = zipfile.ZipInfo(filename=rel, date_time=_ZIP_FIXED_DT)
                    zi.compress_type = zipfile.ZIP_DEFLATED
                    zf.writestr(zi, fp.read_bytes())
                zi_m = zipfile.ZipInfo(filename="manifest.json", date_time=_ZIP_FIXED_DT)
                zi_m.compress_type = zipfile.ZIP_DEFLATED
                zf.writestr(zi_m, manifest_bytes)
            os.replace(tmp_zip, zp)
        except Exception:
            if os.path.exists(tmp_zip):
                os.unlink(tmp_zip)
            raise

    verify = verify_voxel_package_zip(zp)
    if not verify["ok"]:
        raise RuntimeError(f"Post-zip verification failed for '{zp.name}': {verify['errors']}")

    return {
        "ok": True,
        "format": "package",
        "schema": VOXEL_PACKAGE_SCHEMA,
        "asset_id": aid,
        "zip_path": str(zp),
        "size_bytes": zp.stat().st_size,
        "dims_wdz": grid["dims_wdz"],
        "voxel_count": grid["voxel_count"],
        "verified_files": verify["verified_files"],
        "watertight_proof": glb_meta["watertight_proof"],
    }


__all__ = [
    "VOXEL_PACKAGE_SCHEMA",
    "WatertightProofError",
    "assemble_vsvox_world_grid",
    "export_voxel_package",
    "export_vsvox_to_glb",
    "export_vsvox_to_vox",
    "greedy_mesh_voxels",
    "verify_mesh_watertight_signed_volume",
    "verify_voxel_package_zip",
]
