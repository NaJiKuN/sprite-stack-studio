"""Direct 3D Mesh Voxelizer (GLB / OBJ) + Per-Part Visibility-Aware PBR Projection.

Pure Python + NumPy implementation (zero external 3D library dependencies):
- Spec-compliant glTF 2.0 binary (.glb) parser with scene-graph TRS/matrix transforms,
  strided/interleaved accessors, sparse accessors, and multi-part node grouping.
- Wavefront .obj multi-object/group fallback parser.
- Minimal glTF 2.0 .glb writer for deterministic synthetic test generation.
- Fast vectorized 3-axis watertight ray-parity solid voxelizer + thin-feature surface/edge
  rescue (zero barrel-over-hood shelf, zero under-cut holes, zero thin antenna dropout).
- Per-part visibility-aware orthographic 4-view PBR color projection onto the shared
  canonical (Z, D, W) voxel grid.
"""

from __future__ import annotations

import base64
import json
import math
import struct
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .image_safety import open_image_safe
from .maps import (
    _chroma_dist,
    _compute_first_hit_depths,
    _dilate_view_rgb,
    _pow4_pos,
    _quantize_rgb_pts,
    compute_sdf_normals,
    compute_voxel_ao,
    encode_normal_map,
    extract_emissive_and_team_masks,
)
from .palette import resolve_active_palette_colors, snap_rgb_pts_oklab
from .preflight import (
    _find_four_view_components,
    _segment_components,
    clean_background,
    extract_four_views,
    resize_hard_alpha,
)
from .types import ViewBundle, VoxelVolume

# ---------------------------------------------------------------------------
# glTF 2.0 Binary (.glb) Constants & Helpers
# ---------------------------------------------------------------------------

_GLB_MAGIC = 0x46546C67  # b"glTF"
_GLB_CHUNK_JSON = 0x4E4F534A  # b"JSON"
_GLB_CHUNK_BIN = 0x004E4942  # b"BIN\0"

_GLTF_COMPONENT_DTYPES: dict[int, np.dtype[Any]] = {
    5120: np.dtype("<i1"),  # BYTE
    5121: np.dtype("<u1"),  # UNSIGNED_BYTE
    5122: np.dtype("<i2"),  # SHORT
    5123: np.dtype("<u2"),  # UNSIGNED_SHORT
    5125: np.dtype("<u4"),  # UNSIGNED_INT
    5126: np.dtype("<f4"),  # FLOAT
}

_GLTF_TYPE_COUNTS: dict[str, int] = {
    "SCALAR": 1,
    "VEC2": 2,
    "VEC3": 3,
    "VEC4": 4,
    "MAT2": 4,
    "MAT3": 9,
    "MAT4": 16,
}

_CHUNK_PAIR_BUDGET = 500_000

MAX_GLTF_ACCESSOR_COUNT = 4_000_000
MAX_GLTF_ACCESSOR_BYTES = 64 * 1024 * 1024
MAX_GLTF_BYTE_STRIDE = 65536
MAX_GLTF_NODE_DEPTH = 128
_GLTF_SPARSE_INDEX_COMPONENT_TYPES = (5121, 5123, 5125)


def _require_gltf_int(val: Any, label: str) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise ValueError(f"Invalid glTF {label}: expected integer, got {type(val).__name__}")
    return val


def _require_finite_vec(val: Any, expected_len: int, label: str) -> tuple[float, ...]:
    if not isinstance(val, (list, tuple)) or len(val) != expected_len:
        raise ValueError(f"Invalid glTF {label}: expected sequence of length {expected_len}")
    out: list[float] = []
    for item in val:
        if isinstance(item, bool) or not isinstance(item, (int, float)):
            raise ValueError(f"Invalid glTF {label}: non-numeric element")
        f = float(item)
        if not math.isfinite(f):
            raise ValueError(f"Invalid glTF {label}: non-finite element")
        out.append(f)
    return tuple(out)


def _quat_to_mat4(q: list[float] | tuple[float, ...]) -> np.ndarray:
    """Convert glTF unit quaternion [x, y, z, w] into a 4x4 float64 rotation matrix."""
    x, y, z, w = _require_finite_vec(q, 4, "rotation")
    n = math.sqrt(x * x + y * y + z * z + w * w)
    if n > 1e-12:
        inv = 1.0 / n
        x *= inv
        y *= inv
        z *= inv
        w *= inv
    else:
        x, y, z, w = 0.0, 0.0, 0.0, 1.0

    xx, yy, zz = x * x, y * y, z * z
    xy, xz, yz = x * y, x * z, y * z
    wx, wy, wz = w * x, w * y, w * z

    return np.array(
        [
            [1.0 - 2.0 * (yy + zz), 2.0 * (xy - wz), 2.0 * (xz + wy), 0.0],
            [2.0 * (xy + wz), 1.0 - 2.0 * (xx + zz), 2.0 * (yz - wx), 0.0],
            [2.0 * (xz - wy), 2.0 * (yz + wx), 1.0 - 2.0 * (xx + yy), 0.0],
            [0.0, 0.0, 0.0, 1.0],
        ],
        dtype=np.float64,
    )


def _node_local_matrix(node: dict[str, Any]) -> np.ndarray:
    """Compute a glTF node's local 4x4 float64 transform matrix."""
    if "matrix" in node and node["matrix"] is not None:
        # glTF 2.0 stores 4x4 matrices in column-major order
        vals = _require_finite_vec(node["matrix"], 16, "matrix")
        return np.asarray(vals, dtype=np.float64).reshape((4, 4), order="F")

    m = np.eye(4, dtype=np.float64)
    if "translation" in node and node["translation"] is not None:
        tx, ty, tz = _require_finite_vec(node["translation"], 3, "translation")
        m_t = np.eye(4, dtype=np.float64)
        m_t[0, 3] = tx
        m_t[1, 3] = ty
        m_t[2, 3] = tz
        m = m @ m_t

    if "rotation" in node and node["rotation"] is not None:
        m = m @ _quat_to_mat4(node["rotation"])

    if "scale" in node and node["scale"] is not None:
        sx, sy, sz = _require_finite_vec(node["scale"], 3, "scale")
        m_s = np.diag([sx, sy, sz, 1.0])
        m = m @ m_s

    return m


def _read_buffer_bytes(
    gltf: dict[str, Any],
    bin_chunk: bytes | None,
    base_dir: Path | None,
) -> list[bytes]:
    """Resolve glTF buffer entries to raw byte objects."""
    buffers_spec = gltf.get("buffers") or []
    out: list[bytes] = []
    for idx, bspec in enumerate(buffers_spec):
        uri = bspec.get("uri")
        if uri is None:
            out.append(bin_chunk if (idx == 0 and bin_chunk is not None) else b"")
        elif isinstance(uri, str) and uri.startswith("data:"):
            comma = uri.find(",")
            raw = base64.b64decode(uri[comma + 1 :]) if comma >= 0 else b""
            out.append(raw)
        elif isinstance(uri, str) and base_dir is not None:
            if "\x00" in uri or Path(uri).is_absolute():
                raise ValueError("External URI escapes base directory")
            base_resolved = base_dir.resolve()
            ext_path = (base_resolved / uri).resolve()
            if not ext_path.is_relative_to(base_resolved):
                raise ValueError("External URI escapes base directory")
            out.append(ext_path.read_bytes() if ext_path.is_file() else b"")
        else:
            out.append(b"")
    if not out and bin_chunk is not None:
        out.append(bin_chunk)
    return out


def _read_buffer_view_array(
    buf_bytes: bytes,
    byte_offset: int,
    byte_stride: int | None,
    count: int,
    dtype: np.dtype[Any],
    num_comps: int,
) -> np.ndarray:
    """Read a dense or strided glTF accessor array cleanly with zero Python loops."""
    elem_bytes = int(dtype.itemsize) * int(num_comps)
    byte_offset = _require_gltf_int(byte_offset, "byteOffset")
    count = _require_gltf_int(count, "count")
    if byte_offset < 0:
        raise ValueError(f"Invalid glTF byteOffset: {byte_offset}")
    if count < 0 or count > MAX_GLTF_ACCESSOR_COUNT:
        raise ValueError(
            f"Invalid glTF accessor count: {count} (must be 0..{MAX_GLTF_ACCESSOR_COUNT})"
        )
    if count * elem_bytes > MAX_GLTF_ACCESSOR_BYTES:
        raise ValueError(
            f"glTF accessor byte size {count * elem_bytes} exceeds cap ({MAX_GLTF_ACCESSOR_BYTES})"
        )
    if count == 0:
        shape = (0,) if num_comps == 1 else (0, num_comps)
        return np.zeros(shape, dtype=dtype)
    if byte_offset > len(buf_bytes):
        raise ValueError(
            f"glTF byteOffset {byte_offset} exceeds buffer length {len(buf_bytes)}"
        )
    avail = len(buf_bytes) - byte_offset

    if byte_stride is not None:
        byte_stride = _require_gltf_int(byte_stride, "byteStride")
        if byte_stride < elem_bytes or byte_stride > MAX_GLTF_BYTE_STRIDE:
            raise ValueError(
                f"Invalid glTF byteStride: {byte_stride} (must be {elem_bytes}..{MAX_GLTF_BYTE_STRIDE})"
            )

    if byte_stride is None or byte_stride == elem_bytes:
        total_span = count * elem_bytes
        if total_span > avail:
            raise ValueError(
                f"glTF bufferView out of bounds: need {total_span} B at offset {byte_offset}, have {avail} B"
            )
        arr = np.frombuffer(buf_bytes, dtype=dtype, count=count * num_comps, offset=byte_offset)
        arr = arr.copy()
    else:
        total_span = (count - 1) * byte_stride + elem_bytes
        if total_span > avail:
            raise ValueError(
                f"glTF strided bufferView out of bounds: need {total_span} B at offset {byte_offset}, have {avail} B"
            )
        raw = np.frombuffer(buf_bytes, dtype=np.uint8, count=total_span, offset=byte_offset)
        rows = np.lib.stride_tricks.as_strided(
            raw,
            shape=(count, elem_bytes),
            strides=(byte_stride, 1),
        )
        arr = np.ascontiguousarray(rows).view(dtype).reshape(-1)

    if num_comps == 1:
        return arr.reshape((count,))
    return arr.reshape((count, num_comps))


def _decode_accessor(
    gltf: dict[str, Any],
    buffers: list[bytes],
    acc_idx: int,
) -> np.ndarray:
    """Decode a glTF 2.0 accessor (including byteStride, normalized, and sparse overrides)."""
    accessors = gltf.get("accessors")
    if not isinstance(accessors, list):
        raise ValueError("Invalid glTF accessors: expected list")
    acc_idx = _require_gltf_int(acc_idx, "accessor index")
    if acc_idx < 0 or acc_idx >= len(accessors):
        raise ValueError(f"glTF accessor index {acc_idx} out of range (0..{len(accessors) - 1})")
    acc = accessors[acc_idx]
    if not isinstance(acc, dict):
        raise ValueError(f"Invalid glTF accessor at index {acc_idx}: expected object")
    comp_type = _require_gltf_int(acc.get("componentType"), "componentType")
    if comp_type not in _GLTF_COMPONENT_DTYPES:
        raise ValueError(f"Unsupported glTF componentType: {comp_type}")
    dtype = _GLTF_COMPONENT_DTYPES[comp_type]
    acc_type = acc.get("type")
    if not isinstance(acc_type, str) or acc_type not in _GLTF_TYPE_COUNTS:
        raise ValueError(f"Unsupported glTF accessor type: {acc_type}")
    num_comps = _GLTF_TYPE_COUNTS[acc_type]
    elem_bytes = int(dtype.itemsize) * int(num_comps)
    count = _require_gltf_int(acc.get("count"), "accessor.count")
    if count < 0 or count > MAX_GLTF_ACCESSOR_COUNT:
        raise ValueError(
            f"Invalid glTF accessor count: {count} (must be 0..{MAX_GLTF_ACCESSOR_COUNT})"
        )
    if count * elem_bytes > MAX_GLTF_ACCESSOR_BYTES:
        raise ValueError(
            f"glTF accessor byte size {count * elem_bytes} exceeds cap ({MAX_GLTF_ACCESSOR_BYTES})"
        )

    buffer_views = gltf.get("bufferViews")

    def _get_bv(raw_bv_idx: Any, label: str) -> tuple[dict[str, Any], bytes, int]:
        if not isinstance(buffer_views, list):
            raise ValueError("Invalid glTF bufferViews: expected list")
        bv_idx = _require_gltf_int(raw_bv_idx, label)
        if bv_idx < 0 or bv_idx >= len(buffer_views):
            raise ValueError(f"glTF {label} {bv_idx} out of range (0..{len(buffer_views) - 1})")
        bv = buffer_views[bv_idx]
        if not isinstance(bv, dict):
            raise ValueError(f"Invalid glTF bufferView at index {bv_idx}: expected object")
        buf_idx = _require_gltf_int(bv.get("buffer", 0), "bufferView.buffer")
        if buf_idx < 0 or buf_idx >= len(buffers):
            raise ValueError(f"glTF buffer index {buf_idx} out of range (0..{len(buffers) - 1})")
        bv_off = _require_gltf_int(bv.get("byteOffset", 0), "bufferView.byteOffset")
        if bv_off < 0:
            raise ValueError(f"Invalid glTF bufferView.byteOffset: {bv_off}")
        return bv, buffers[buf_idx], bv_off

    if "bufferView" in acc and acc["bufferView"] is not None:
        bv, buf_bytes, bv_off = _get_bv(acc["bufferView"], "bufferView")
        acc_off = _require_gltf_int(acc.get("byteOffset", 0), "accessor.byteOffset")
        if acc_off < 0:
            raise ValueError(f"Invalid glTF accessor.byteOffset: {acc_off}")
        start = bv_off + acc_off
        stride = bv.get("byteStride")
        arr = _read_buffer_view_array(
            buf_bytes=buf_bytes,
            byte_offset=start,
            byte_stride=stride,
            count=count,
            dtype=dtype,
            num_comps=num_comps,
        )
    else:
        shape = (count,) if num_comps == 1 else (count, num_comps)
        arr = np.zeros(shape, dtype=dtype)

    # Optional sparse accessor overrides
    sparse = acc.get("sparse")
    if isinstance(sparse, dict):
        s_count = _require_gltf_int(sparse.get("count", 0), "sparse.count")
        if s_count < 0 or s_count > MAX_GLTF_ACCESSOR_COUNT:
            raise ValueError(
                f"Invalid glTF sparse.count: {s_count} (must be 0..{MAX_GLTF_ACCESSOR_COUNT})"
            )
        if s_count > 0:
            idx_spec = sparse.get("indices")
            val_spec = sparse.get("values")
            if not isinstance(idx_spec, dict) or not isinstance(val_spec, dict):
                raise ValueError("Invalid glTF sparse accessor: indices/values must be objects")
            idx_comp_type = _require_gltf_int(
                idx_spec.get("componentType"), "sparse.indices.componentType"
            )
            if idx_comp_type not in _GLTF_SPARSE_INDEX_COMPONENT_TYPES:
                raise ValueError(
                    f"Unsupported glTF sparse index componentType: {idx_comp_type}"
                )
            idx_dtype = _GLTF_COMPONENT_DTYPES[idx_comp_type]
            _, idx_buf, idx_bv_off = _get_bv(
                idx_spec.get("bufferView"), "sparse.indices.bufferView"
            )
            idx_spec_off = _require_gltf_int(
                idx_spec.get("byteOffset", 0), "sparse.indices.byteOffset"
            )
            if idx_spec_off < 0:
                raise ValueError(f"Invalid glTF sparse.indices.byteOffset: {idx_spec_off}")
            s_indices = _read_buffer_view_array(
                idx_buf,
                idx_bv_off + idx_spec_off,
                None,
                s_count,
                idx_dtype,
                1,
            ).astype(np.int64)

            _, val_buf, val_bv_off = _get_bv(
                val_spec.get("bufferView"), "sparse.values.bufferView"
            )
            val_spec_off = _require_gltf_int(
                val_spec.get("byteOffset", 0), "sparse.values.byteOffset"
            )
            if val_spec_off < 0:
                raise ValueError(f"Invalid glTF sparse.values.byteOffset: {val_spec_off}")
            s_values = _read_buffer_view_array(
                val_buf,
                val_bv_off + val_spec_off,
                None,
                s_count,
                dtype,
                num_comps,
            )
            if s_indices.size != s_values.shape[0]:
                raise ValueError(
                    f"glTF sparse accessor size mismatch: {s_indices.size} indices vs {s_values.shape[0]} values"
                )
            if not np.all((s_indices >= 0) & (s_indices < count)):
                raise ValueError(
                    f"glTF sparse index out of bounds for accessor count {count}"
                )
            arr[s_indices] = s_values

    if bool(acc.get("normalized", False)) and comp_type != 5126:
        arr_f = arr.astype(np.float32)
        if comp_type == 5121:
            arr_f /= 255.0
        elif comp_type == 5123:
            arr_f /= 65535.0
        elif comp_type == 5120:
            arr_f = np.maximum(arr_f / 127.0, -1.0)
        elif comp_type == 5122:
            arr_f = np.maximum(arr_f / 32767.0, -1.0)
        return arr_f

    return arr


def _triangulate_primitive_indices(
    raw_indices: np.ndarray | None,
    vert_count: int,
    mode: int,
) -> np.ndarray:
    """Convert TRIANGLES (4), TRIANGLE_STRIP (5), or TRIANGLE_FAN (6) into (M, 3) int32 faces."""
    if raw_indices is None:
        idx = np.arange(vert_count, dtype=np.int32)
    else:
        raw_arr = np.asarray(raw_indices).reshape(-1)
        if raw_arr.size > 0:
            if raw_arr.dtype.kind not in ("i", "u"):
                raise ValueError(
                    f"glTF index buffer must use integer indices, got dtype {raw_arr.dtype}"
                )
            if raw_arr.dtype == np.uint64:
                if np.any(raw_arr >= np.uint64(max(0, vert_count))):
                    raise ValueError(
                        f"glTF index out of bounds for vertex count {vert_count}"
                    )
            else:
                idx_i64 = raw_arr.astype(np.int64, copy=False)
                if int(idx_i64.min()) < 0 or int(idx_i64.max()) >= vert_count:
                    raise ValueError(
                        f"glTF index out of bounds for vertex count {vert_count}"
                    )
        idx = raw_arr.astype(np.int32, copy=False)

    if idx.size < 3:
        return np.zeros((0, 3), dtype=np.int32)

    if mode == 4:  # TRIANGLES
        n_tris = idx.size // 3
        return idx[: n_tris * 3].reshape((n_tris, 3)).copy()

    if mode == 5:  # TRIANGLE_STRIP
        n_tris = idx.size - 2
        i0 = idx[:-2]
        i1 = idx[1:-1]
        i2 = idx[2:]
        faces = np.empty((n_tris, 3), dtype=np.int32)
        even = (np.arange(n_tris) & 1) == 0
        faces[even, 0] = i0[even]
        faces[even, 1] = i1[even]
        faces[even, 2] = i2[even]
        odd = ~even
        faces[odd, 0] = i0[odd]
        faces[odd, 1] = i2[odd]
        faces[odd, 2] = i1[odd]
        valid = (faces[:, 0] != faces[:, 1]) & (faces[:, 1] != faces[:, 2]) & (faces[:, 0] != faces[:, 2])
        return faces[valid]

    if mode == 6:  # TRIANGLE_FAN
        n_tris = idx.size - 2
        faces = np.empty((n_tris, 3), dtype=np.int32)
        faces[:, 0] = idx[0]
        faces[:, 1] = idx[1:-1]
        faces[:, 2] = idx[2:]
        return faces

    # Non-triangle modes (POINTS/LINES) cannot form solid 3D surfaces
    return np.zeros((0, 3), dtype=np.int32)


def _parse_glb_chunks(glb_path_or_bytes: str | Path | bytes) -> tuple[dict[str, Any], bytes | None, Path | None]:
    """Read and validate glTF 2.0 binary header and JSON/BIN chunks."""
    base_dir: Path | None = None
    if isinstance(glb_path_or_bytes, (bytes, bytearray, memoryview)):
        data = bytes(glb_path_or_bytes)
    else:
        path = Path(glb_path_or_bytes)
        base_dir = path.parent
        data = path.read_bytes()

    if len(data) < 20:
        raise ValueError("Invalid GLB file: shorter than 20 bytes")

    magic, version, total_len = struct.unpack_from("<III", data, 0)
    if magic != _GLB_MAGIC:
        raise ValueError(f"Invalid GLB magic 0x{magic:08X} (expected 0x{_GLB_MAGIC:08X})")
    if version != 2:
        raise ValueError(f"Unsupported glTF version {version} (expected 2)")

    end_limit = min(len(data), int(total_len))
    offset = 12
    gltf_json: dict[str, Any] | None = None
    bin_chunk: bytes | None = None

    while offset + 8 <= end_limit:
        chunk_len, chunk_type = struct.unpack_from("<II", data, offset)
        offset += 8
        chunk_end = offset + int(chunk_len)
        if chunk_end > len(data):
            raise ValueError(f"Truncated GLB chunk (needed {chunk_end}, file has {len(data)})")
        chunk_bytes = data[offset:chunk_end]
        if chunk_type == _GLB_CHUNK_JSON and gltf_json is None:
            gltf_json = json.loads(chunk_bytes.decode("utf-8"))
        elif chunk_type == _GLB_CHUNK_BIN and bin_chunk is None:
            bin_chunk = chunk_bytes
        offset = chunk_end

    if gltf_json is None:
        raise ValueError("GLB file is missing its JSON chunk")
    if not isinstance(gltf_json, dict):
        raise ValueError("GLB JSON root must be an object")

    return gltf_json, bin_chunk, base_dir


def _merge_mesh_chunks(chunks: list[tuple[np.ndarray, np.ndarray]]) -> tuple[np.ndarray, np.ndarray]:
    """Merge a list of (vertices_Nx3, faces_Mx3) into a single contiguous pair."""
    if not chunks:
        return np.zeros((0, 3), dtype=np.float32), np.zeros((0, 3), dtype=np.int32)
    if len(chunks) == 1:
        v, f = chunks[0]
        return np.asarray(v, dtype=np.float32), np.asarray(f, dtype=np.int32)

    all_v: list[np.ndarray] = []
    all_f: list[np.ndarray] = []
    v_offset = 0
    for v, f in chunks:
        v32 = np.asarray(v, dtype=np.float32)
        f32 = np.asarray(f, dtype=np.int32)
        if v32.shape[0] == 0 or f32.shape[0] == 0:
            continue
        all_v.append(v32)
        all_f.append(f32 + v_offset)
        v_offset += int(v32.shape[0])

    if not all_v:
        return np.zeros((0, 3), dtype=np.float32), np.zeros((0, 3), dtype=np.int32)
    return np.concatenate(all_v, axis=0), np.concatenate(all_f, axis=0)


def load_glb_scene_info(
    glb_path_or_bytes: str | Path | bytes,
    target_part_names: list[str] | tuple[str, ...] | None = None,
) -> tuple[dict[str, tuple[np.ndarray, np.ndarray]], dict[str, tuple[float, float, float]]]:
    """Load named 3D mesh parts AND optional material base RGB colors from a glTF 2.0 .glb.

    Returns:
        (parts_dict, part_colors_rgb01)
        where parts_dict maps `part_name -> (vertices_Nx3_float32, faces_Mx3_int32)`.
    """
    gltf, bin_chunk, base_dir = _parse_glb_chunks(glb_path_or_bytes)
    buffers = _read_buffer_bytes(gltf, bin_chunk, base_dir)
    nodes = gltf.get("nodes") or []
    meshes = gltf.get("meshes") or []
    materials = gltf.get("materials") or []

    target_lut: dict[str, str] = {}
    if target_part_names:
        for name in target_part_names:
            clean = str(name).strip()
            if clean:
                target_lut[clean.lower()] = clean

    part_chunks: dict[str, list[tuple[np.ndarray, np.ndarray]]] = {}
    part_color_accum: dict[str, list[tuple[float, float, float]]] = {}

    def _add_mesh(
        mesh_idx: int,
        world_m: np.ndarray,
        part_name: str,
    ) -> None:
        if mesh_idx < 0 or mesh_idx >= len(meshes):
            return
        mesh = meshes[mesh_idx]
        rot_scale = world_m[:3, :3]
        trans = world_m[:3, 3]
        mirrored = float(np.linalg.det(rot_scale)) < 0.0

        for prim in mesh.get("primitives") or []:
            attrs = prim.get("attributes") or {}
            if "POSITION" not in attrs:
                continue
            pos = _decode_accessor(
                gltf, buffers, _require_gltf_int(attrs["POSITION"], "POSITION")
            ).astype(np.float64)
            if pos.ndim != 2 or pos.shape[1] != 3 or pos.shape[0] == 0:
                continue
            if not np.all(np.isfinite(pos)):
                raise ValueError("Non-finite vertex positions in glTF/GLB")

            mode = int(prim.get("mode", 4))
            raw_idx: np.ndarray | None = None
            if "indices" in prim and prim["indices"] is not None:
                idx_acc_idx = _require_gltf_int(prim["indices"], "indices")
                accessors = gltf.get("accessors")
                if not isinstance(accessors, list) or idx_acc_idx < 0 or idx_acc_idx >= len(accessors):
                    raise ValueError(f"glTF indices accessor index {idx_acc_idx} out of range")
                idx_acc = accessors[idx_acc_idx]
                if not isinstance(idx_acc, dict):
                    raise ValueError(f"Invalid glTF indices accessor at index {idx_acc_idx}: expected object")
                idx_comp_type = _require_gltf_int(idx_acc.get("componentType"), "indices.componentType")
                if idx_comp_type not in _GLTF_SPARSE_INDEX_COMPONENT_TYPES:
                    raise ValueError(
                        f"Invalid glTF indices componentType {idx_comp_type}: expected one of {_GLTF_SPARSE_INDEX_COMPONENT_TYPES}"
                    )
                if bool(idx_acc.get("normalized", False)):
                    raise ValueError("Invalid glTF indices accessor: normalized must be false")
                raw_idx = _decode_accessor(gltf, buffers, idx_acc_idx)
                if raw_idx.ndim != 1:
                    raise ValueError(
                        f"Invalid glTF indices accessor shape {raw_idx.shape}: expected SCALAR"
                    )
                if raw_idx.size > 0:
                    idx_i64 = raw_idx.astype(np.int64, copy=False)
                    if int(idx_i64.min()) < 0 or int(idx_i64.max()) >= int(pos.shape[0]):
                        raise ValueError(
                            f"glTF index out of bounds for vertex count {int(pos.shape[0])}"
                        )
            faces = _triangulate_primitive_indices(raw_idx, int(pos.shape[0]), mode)
            if faces.shape[0] == 0:
                continue

            v_world = (pos @ rot_scale.T) + trans[None, :]
            if mirrored:
                faces = faces[:, [0, 2, 1]].copy()

            part_chunks.setdefault(part_name, []).append((v_world.astype(np.float32), faces))

            # Optional fallback PBR baseColorFactor
            mat_idx = prim.get("material")
            if mat_idx is not None and 0 <= int(mat_idx) < len(materials):
                pbr = materials[int(mat_idx)].get("pbrMetallicRoughness") or {}
                bcf = pbr.get("baseColorFactor")
                if isinstance(bcf, (list, tuple)) and len(bcf) >= 3:
                    rgb_vals: list[float] = []
                    for c_el in bcf[:3]:
                        if isinstance(c_el, bool) or not isinstance(c_el, (int, float)):
                            raise ValueError(
                                "Invalid glTF baseColorFactor: non-numeric element"
                            )
                        cf = float(c_el)
                        if not math.isfinite(cf):
                            raise ValueError(
                                "Invalid glTF baseColorFactor: non-finite element"
                            )
                        rgb_vals.append(min(1.0, max(0.0, cf)))
                    part_color_accum.setdefault(part_name, []).append(
                        (rgb_vals[0], rgb_vals[1], rgb_vals[2])
                    )

    if nodes:
        scenes = gltf.get("scenes") or []
        scene_idx = int(gltf.get("scene", 0))
        if scenes and 0 <= scene_idx < len(scenes) and scenes[scene_idx].get("nodes"):
            root_nodes = [int(i) for i in scenes[scene_idx]["nodes"]]
        else:
            child_set: set[int] = set()
            for nd in nodes:
                for ch in nd.get("children") or []:
                    child_set.add(int(ch))
            root_nodes = [i for i in range(len(nodes)) if i not in child_set]
            if not root_nodes:
                root_nodes = list(range(len(nodes)))

        def _walk(
            node_idx: int,
            parent_m: np.ndarray,
            inherited_target: str | None,
            inherited_name: str | None,
            visiting: set[int],
            depth: int = 0,
        ) -> None:
            if depth > MAX_GLTF_NODE_DEPTH:
                raise ValueError(
                    f"glTF node hierarchy depth exceeds maximum ({MAX_GLTF_NODE_DEPTH})"
                )
            if node_idx in visiting:
                raise ValueError(f"Cycle detected in glTF node hierarchy at node {node_idx}")
            if node_idx < 0 or node_idx >= len(nodes):
                return
            node = nodes[node_idx]
            if not isinstance(node, dict):
                raise ValueError(f"Invalid glTF node at index {node_idx}: expected object")
            visiting.add(node_idx)
            try:
                world_m = parent_m @ _node_local_matrix(node)

                raw_node_name = str(node.get("name") or "").strip()
                matched_target = inherited_target
                if matched_target is None and raw_node_name and raw_node_name.lower() in target_lut:
                    matched_target = target_lut[raw_node_name.lower()]

                cur_name = raw_node_name or inherited_name

                if "mesh" in node and node["mesh"] is not None:
                    m_idx = _require_gltf_int(node["mesh"], "node.mesh")
                    mesh_name = str(meshes[m_idx].get("name") or "").strip() if 0 <= m_idx < len(meshes) else ""
                    if matched_target is not None:
                        part_name = matched_target
                    elif mesh_name and mesh_name.lower() in target_lut:
                        part_name = target_lut[mesh_name.lower()]
                    else:
                        part_name = raw_node_name or mesh_name or cur_name or f"part_{m_idx}"
                    _add_mesh(m_idx, world_m, part_name)

                for ch in node.get("children") or []:
                    _walk(
                        _require_gltf_int(ch, "node child"),
                        world_m,
                        matched_target,
                        cur_name,
                        visiting,
                        depth + 1,
                    )
            finally:
                visiting.discard(node_idx)

        identity = np.eye(4, dtype=np.float64)
        for r_idx in root_nodes:
            _walk(r_idx, identity, None, None, set())
    else:
        identity = np.eye(4, dtype=np.float64)
        for m_idx, mesh in enumerate(meshes):
            m_name = str(mesh.get("name") or f"part_{m_idx}").strip()
            if m_name.lower() in target_lut:
                m_name = target_lut[m_name.lower()]
            _add_mesh(m_idx, identity, m_name)

    parts_out: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    colors_out: dict[str, tuple[float, float, float]] = {}
    for pname, chunks in part_chunks.items():
        v, f = _merge_mesh_chunks(chunks)
        if v.shape[0] > 0 and f.shape[0] > 0:
            parts_out[pname] = (v, f)
            cols = part_color_accum.get(pname)
            if cols:
                arr_c = np.asarray(cols, dtype=np.float32)
                mean_c = np.clip(arr_c.mean(axis=0), 0.0, 1.0)
                colors_out[pname] = (float(mean_c[0]), float(mean_c[1]), float(mean_c[2]))

    return parts_out, colors_out


def load_glb_meshes(
    glb_path_or_bytes: str | Path | bytes,
    target_part_names: list[str] | tuple[str, ...] | None = None,
) -> dict[str, tuple[np.ndarray, np.ndarray]]:
    """Parse a glTF 2.0 binary (.glb) and return `{part_name: (vertices_Nx3, faces_Mx3)}`."""
    parts, _ = load_glb_scene_info(glb_path_or_bytes, target_part_names=target_part_names)
    return parts


def write_glb_meshes(
    parts: dict[str, tuple[np.ndarray, np.ndarray]],
    out_path: str | Path | None = None,
    node_transforms: dict[str, dict[str, Any]] | None = None,
    part_colors: dict[str, tuple[float, float, float]] | None = None,
) -> bytes:
    """Write a minimal spec-compliant glTF 2.0 binary (.glb) from `{part_name: (verts, faces)}`.

    Pure Python + NumPy helper useful for deterministic synthetic GLB verification and export.
    """
    bin_buf = bytearray()
    buffer_views: list[dict[str, Any]] = []
    accessors: list[dict[str, Any]] = []
    meshes: list[dict[str, Any]] = []
    nodes: list[dict[str, Any]] = []
    materials: list[dict[str, Any]] = []

    def _pad4(buf: bytearray) -> None:
        rem = len(buf) % 4
        if rem:
            buf.extend(b"\x00" * (4 - rem))

    for part_name, (verts_in, faces_in) in parts.items():
        verts = np.ascontiguousarray(verts_in, dtype=np.float32)
        faces = np.ascontiguousarray(faces_in, dtype=np.int32)
        if verts.ndim != 2 or verts.shape[1] != 3 or faces.ndim != 2 or faces.shape[1] != 3:
            raise ValueError(f"Part '{part_name}' expected verts (N,3) & faces (M,3)")

        # Positions
        _pad4(bin_buf)
        pos_off = len(bin_buf)
        pos_bytes = verts.tobytes()
        bin_buf.extend(pos_bytes)
        pos_bv = len(buffer_views)
        buffer_views.append(
            {
                "buffer": 0,
                "byteOffset": pos_off,
                "byteLength": len(pos_bytes),
                "target": 34962,
            }
        )
        pos_acc = len(accessors)
        vmin = verts.min(axis=0).tolist() if len(verts) else [0.0, 0.0, 0.0]
        vmax = verts.max(axis=0).tolist() if len(verts) else [0.0, 0.0, 0.0]
        accessors.append(
            {
                "bufferView": pos_bv,
                "componentType": 5126,
                "count": int(verts.shape[0]),
                "type": "VEC3",
                "min": [float(x) for x in vmin],
                "max": [float(x) for x in vmax],
            }
        )

        # Indices (uint16 when <= 65535 vertices, else uint32)
        _pad4(bin_buf)
        idx_off = len(bin_buf)
        flat_faces = faces.reshape(-1)
        if verts.shape[0] <= 65535:
            idx_arr = np.ascontiguousarray(flat_faces, dtype="<u2")
            idx_ctype = 5123
        else:
            idx_arr = np.ascontiguousarray(flat_faces, dtype="<u4")
            idx_ctype = 5125
        idx_bytes = idx_arr.tobytes()
        bin_buf.extend(idx_bytes)
        idx_bv = len(buffer_views)
        buffer_views.append(
            {
                "buffer": 0,
                "byteOffset": idx_off,
                "byteLength": len(idx_bytes),
                "target": 34963,
            }
        )
        idx_acc = len(accessors)
        accessors.append(
            {
                "bufferView": idx_bv,
                "componentType": idx_ctype,
                "count": int(flat_faces.size),
                "type": "SCALAR",
            }
        )

        prim: dict[str, Any] = {
            "attributes": {"POSITION": pos_acc},
            "indices": idx_acc,
            "mode": 4,
        }
        if part_colors and part_name in part_colors:
            c = part_colors[part_name]
            mat_idx = len(materials)
            materials.append(
                {
                    "name": f"mat_{part_name}",
                    "pbrMetallicRoughness": {
                        "baseColorFactor": [float(c[0]), float(c[1]), float(c[2]), 1.0],
                        "metallicFactor": 0.2,
                        "roughnessFactor": 0.7,
                    },
                }
            )
            prim["material"] = mat_idx

        mesh_idx = len(meshes)
        meshes.append({"name": str(part_name), "primitives": [prim]})
        node_entry: dict[str, Any] = {"name": str(part_name), "mesh": mesh_idx}
        if node_transforms and part_name in node_transforms:
            for k in ("translation", "rotation", "scale", "matrix"):
                if k in node_transforms[part_name]:
                    node_entry[k] = node_transforms[part_name][k]
        nodes.append(node_entry)

    _pad4(bin_buf)
    gltf: dict[str, Any] = {
        "asset": {"version": "2.0", "generator": "VoxelStack Studio v0.01"},
        "scene": 0,
        "scenes": [{"nodes": list(range(len(nodes)))}],
        "nodes": nodes,
        "meshes": meshes,
        "accessors": accessors,
        "bufferViews": buffer_views,
        "buffers": [{"byteLength": len(bin_buf)}],
    }
    if materials:
        gltf["materials"] = materials

    json_bytes = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    j_pad = (4 - (len(json_bytes) % 4)) % 4
    json_bytes += b" " * j_pad

    total_len = 12 + 8 + len(json_bytes) + 8 + len(bin_buf)
    out = bytearray()
    out.extend(struct.pack("<III", _GLB_MAGIC, 2, total_len))
    out.extend(struct.pack("<II", len(json_bytes), _GLB_CHUNK_JSON))
    out.extend(json_bytes)
    out.extend(struct.pack("<II", len(bin_buf), _GLB_CHUNK_BIN))
    out.extend(bin_buf)
    raw = bytes(out)

    if out_path is not None:
        Path(out_path).write_bytes(raw)
    return raw


def load_obj_meshes(
    obj_path_or_text: str | Path,
    default_part_name: str | None = None,
) -> dict[str, tuple[np.ndarray, np.ndarray]]:
    """Parse a Wavefront .obj file (multi-object/group aware) into `{part_name: (verts, faces)}`."""
    s = str(obj_path_or_text)
    if "\n" not in s and "\r" not in s and len(s) <= 4096:
        p = Path(s)
        if p.is_file():
            text = p.read_text(encoding="utf-8", errors="replace")
            fallback_name = default_part_name or p.stem or "mesh"
        else:
            text = s
            fallback_name = default_part_name or "mesh"
    else:
        text = s
        fallback_name = default_part_name or "mesh"

    verts: list[tuple[float, float, float]] = []
    part_faces: dict[str, list[tuple[int, int, int]]] = {}
    cur_part = fallback_name

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("v "):
            toks = line.split()
            if len(toks) >= 4:
                vx, vy, vz = float(toks[1]), float(toks[2]), float(toks[3])
                if not (math.isfinite(vx) and math.isfinite(vy) and math.isfinite(vz)):
                    raise ValueError("OBJ contains non-finite vertex coordinate")
                verts.append((vx, vy, vz))
        elif line.startswith(("o ", "g ")):
            name = line[2:].strip()
            if name:
                cur_part = name
        elif line.startswith("f "):
            toks = line.split()[1:]
            if len(toks) < 3:
                continue
            n_v = len(verts)
            poly: list[int] = []
            for tok in toks:
                v_str = tok.split("/")[0]
                if not v_str:
                    continue
                vi = int(v_str)
                vi = (vi - 1) if vi > 0 else (n_v + vi)
                if 0 <= vi < n_v:
                    poly.append(vi)
            if len(poly) >= 3:
                flist = part_faces.setdefault(cur_part, [])
                v0 = poly[0]
                for i in range(1, len(poly) - 1):
                    flist.append((v0, poly[i], poly[i + 1]))

    if not verts or not part_faces:
        return {}

    all_v = np.asarray(verts, dtype=np.float32)
    if not np.all(np.isfinite(all_v)):
        raise ValueError("OBJ contains non-finite vertex coordinate")
    out: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    for pname, flist in part_faces.items():
        if not flist:
            continue
        f_arr = np.asarray(flist, dtype=np.int32)
        uniq, inv = np.unique(f_arr.ravel(), return_inverse=True)
        out[pname] = (all_v[uniq].copy(), inv.reshape((-1, 3)).astype(np.int32))
    return out


def load_mesh_parts(
    path_or_dir: str | Path,
    target_part_names: list[str] | tuple[str, ...] | None = None,
) -> tuple[dict[str, tuple[np.ndarray, np.ndarray]], dict[str, tuple[float, float, float]]]:
    """Load named 3D parts from a .glb file, .obj file, or Sculta bundle directory."""
    p = Path(path_or_dir)
    if p.is_file():
        ext = p.suffix.lower()
        if ext == ".glb":
            return load_glb_scene_info(p, target_part_names=target_part_names)
        if ext == ".obj":
            return load_obj_meshes(p), {}
        raise ValueError(f"Unsupported 3D mesh file extension: {ext}")

    if p.is_dir():
        glb = p / "model.glb"
        if not glb.is_file():
            glbs = sorted(p.glob("*.glb"))
            glb = glbs[0] if glbs else glb
        if glb.is_file():
            return load_glb_scene_info(glb, target_part_names=target_part_names)

        # Fallback: load per-part .obj files inside directory
        objs = sorted(p.glob("*.obj"))
        if objs:
            merged: dict[str, tuple[np.ndarray, np.ndarray]] = {}
            for obj_f in objs:
                loaded = load_obj_meshes(obj_f, default_part_name=obj_f.stem)
                if len(loaded) == 1 and obj_f.stem.lower() != "model":
                    only_val = next(iter(loaded.values()))
                    merged[obj_f.stem] = only_val
                else:
                    merged.update(loaded)
            return merged, {}

    raise FileNotFoundError(f"No .glb or .obj 3D mesh found at: {path_or_dir}")


# ---------------------------------------------------------------------------
# Axis Convention Mapping (glTF Y-up / Sculta Z-up / Explicit Metadata / Auto)
# ---------------------------------------------------------------------------

_AXIS_PRESETS: dict[str, np.ndarray] = {
    # glTF right-handed Y-up: X=right, Y=up, Z=front -> Studio (X=right, Y=front, Z=up)
    # All 4 gltf_y_up_* presets have det(M) = -1 so det(P_sw @ M) = +1 (unmirrored in Godot/DDA).
    "gltf_y_up": np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "y_up": np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "gltf_y_up_pos_z": np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "gltf_y_up_rot180": np.array([[-1.0, 0.0, 0.0], [0.0, 0.0, -1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "gltf_y_up_pos_x": np.array([[0.0, 0.0, -1.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "gltf_y_up_neg_x": np.array([[0.0, 0.0, 1.0], [-1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    # Legacy alias: glTF Y-up with nose pointing -Z
    "gltf_y_up_neg_z": np.array([[1.0, 0.0, 0.0], [0.0, 0.0, -1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    "y_up_neg_z": np.array([[1.0, 0.0, 0.0], [0.0, 0.0, -1.0], [0.0, 1.0, 0.0]], dtype=np.float64),
    # Sculta / Blender Z-up Studio-native (SO(3) Z-rotations, det(M) = +1): X=right, Y=front, Z=up
    "z_up": np.array([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "z_up_pos_y": np.array([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "z_up_rot180": np.array([[-1.0, 0.0, 0.0], [0.0, -1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "z_up_pos_x": np.array([[0.0, -1.0, 0.0], [1.0, 0.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "z_up_neg_x": np.array([[0.0, 1.0, 0.0], [-1.0, 0.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "sculta_z_up": np.array([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    "blender_z_up": np.array([[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
    # Legacy alias: Z-up with nose pointing -Y
    "z_up_neg_y": np.array([[1.0, 0.0, 0.0], [0.0, -1.0, 0.0], [0.0, 0.0, 1.0]], dtype=np.float64),
}


def _parse_signed_axis_token(tok: str) -> tuple[int, float]:
    """Parse '+x', '-z', 'y', 'pos_y', 'neg_x', etc. into (axis_idx 0..2, sign ±1.0)."""
    s = str(tok).strip().lower().replace(" ", "")
    sign = 1.0
    if s.startswith("-"):
        sign = -1.0
        s = s[1:]
    elif s.startswith("+"):
        s = s[1:]
    elif s.startswith("neg_") or s.startswith("minus_"):
        sign = -1.0
        s = s.split("_", 1)[1]
    elif s.startswith("pos_") or s.startswith("plus_"):
        s = s.split("_", 1)[1]

    # Strip prefixes like "glb_" or "studio_"
    for pref in ("glb_", "world_", "model_", "studio_", "voxel_"):
        if s.startswith(pref):
            s = s[len(pref) :]

    if s in ("x", "0", "right"):
        return 0, sign
    if s in ("y", "1", "front"):
        return 1, sign
    if s in ("z", "2", "up"):
        return 2, sign
    raise ValueError(f"Unrecognized axis token: {tok!r}")


def parse_axis_convention(axis_convention: Any) -> np.ndarray:
    """Resolve `axis_convention` into a 3x3 matrix M where `v_studio = v_glb @ M.T`.

    Studio voxel space:
        - X (col 0): LEFT (0) -> RIGHT (W)
        - Y (col 1): BACK (0) -> FRONT (D)
        - Z (col 2): BOTTOM (0) -> TOP (Z)
    """
    if axis_convention is None:
        return _AXIS_PRESETS["gltf_y_up"].copy()

    if isinstance(axis_convention, np.ndarray):
        if axis_convention.shape == (3, 3):
            return axis_convention.astype(np.float64, copy=True)
        raise ValueError(f"Expected 3x3 axis matrix, got {axis_convention.shape}")

    if isinstance(axis_convention, (list, tuple)) and len(axis_convention) == 3:
        if all(isinstance(r, (list, tuple)) and len(r) == 3 for r in axis_convention):
            return np.asarray(axis_convention, dtype=np.float64)
        # 3-element list of signed axis strings like ["+x", "+z", "+y"]
        mat = np.zeros((3, 3), dtype=np.float64)
        for row, tok in enumerate(axis_convention):
            ax, sgn = _parse_signed_axis_token(str(tok))
            mat[row, ax] = sgn
        return mat

    if isinstance(axis_convention, str):
        key = axis_convention.strip().lower().replace("-", "_")
        if key in _AXIS_PRESETS:
            return _AXIS_PRESETS[key].copy()
        if key == "auto":
            return _AXIS_PRESETS["gltf_y_up"].copy()
        raise ValueError(f"Unknown axis_convention preset: {axis_convention!r}")

    if isinstance(axis_convention, dict):
        # Unwrap nested mapping containers if present
        for wrap_key in ("glb_to_studio", "mapping", "axes", "studio_axes"):
            if isinstance(axis_convention.get(wrap_key), (dict, list)):
                return parse_axis_convention(axis_convention[wrap_key])
        if "matrix" in axis_convention:
            return parse_axis_convention(axis_convention["matrix"])
        if "preset" in axis_convention:
            return parse_axis_convention(axis_convention["preset"])

        # Direction A: Studio axis keys -> GLB signed axis values
        low_map = {str(k).strip().lower(): v for k, v in axis_convention.items()}
        studio_key_sets = [
            ("x", "y", "z"),
            ("studio_x", "studio_y", "studio_z"),
            ("voxel_x", "voxel_y", "voxel_z"),
            ("right", "front", "up"),
            ("left_to_right", "back_to_front", "bottom_to_top"),
        ]
        for kx, ky, kz in studio_key_sets:
            if kx in low_map and ky in low_map and kz in low_map:
                mat = np.zeros((3, 3), dtype=np.float64)
                seen_axes: set[int] = set()
                for row, k in enumerate((kx, ky, kz)):
                    ax, sgn = _parse_signed_axis_token(str(low_map[k]))
                    seen_axes.add(ax)
                    mat[row, ax] = sgn
                if len(seen_axes) != 3:
                    raise ValueError(f"Collinear axes in axis_convention: {axis_convention!r}")
                return mat

        # Direction B: GLB axis keys -> Studio signed axis values
        if "glb_x" in low_map and "glb_y" in low_map and "glb_z" in low_map:
            mat = np.zeros((3, 3), dtype=np.float64)
            seen_axes = set()
            for col, k in enumerate(("glb_x", "glb_y", "glb_z")):
                row, sgn = _parse_signed_axis_token(str(low_map[k]))
                seen_axes.add(row)
                mat[row, col] = sgn
            if len(seen_axes) != 3:
                raise ValueError(f"Collinear axes in axis_convention: {axis_convention!r}")
            return mat

        # Also check "up" + "front" shorthand (e.g. {"up": "+y", "front": "+z"})
        # (3-key {"right", "front", "up"} is already handled and validated in Direction A above.)
        if "up" in low_map and "front" in low_map:
            u_ax, u_sgn = _parse_signed_axis_token(str(low_map["up"]))
            f_ax, f_sgn = _parse_signed_axis_token(str(low_map["front"]))
            if u_ax == f_ax:
                raise ValueError(f"Collinear up and front axes in axis_convention: {axis_convention!r}")
            u_vec = np.zeros(3, dtype=np.float64)
            u_vec[u_ax] = u_sgn
            f_vec = np.zeros(3, dtype=np.float64)
            f_vec[f_ax] = f_sgn
            # r = u x f => det(M) = -1, det(P_sw @ M) = +1 for all 24 right-handed pairs.
            r_vec = np.cross(u_vec, f_vec)
            return np.vstack([r_vec, f_vec, u_vec])

    return _AXIS_PRESETS["gltf_y_up"].copy()


def apply_axis_matrix(points: np.ndarray, axis_matrix: np.ndarray) -> np.ndarray:
    """Transform (N, 3) points using a 3x3 axis convention matrix."""
    pts = np.asarray(points, dtype=np.float64)
    return (pts @ axis_matrix.T).astype(np.float32)


def transform_bounds(
    bmin: np.ndarray | list[float] | tuple[float, ...],
    bmax: np.ndarray | list[float] | tuple[float, ...],
    axis_matrix: np.ndarray,
) -> tuple[np.ndarray, np.ndarray]:
    """Transform an axis-aligned 3D bounding box cleanly through a 3x3 axis matrix."""
    lo = np.asarray(bmin, dtype=np.float64)
    hi = np.asarray(bmax, dtype=np.float64)
    corners = np.array(
        [
            [lo[0], lo[1], lo[2]],
            [lo[0], lo[1], hi[2]],
            [lo[0], hi[1], lo[2]],
            [lo[0], hi[1], hi[2]],
            [hi[0], lo[1], lo[2]],
            [hi[0], lo[1], hi[2]],
            [hi[0], hi[1], lo[2]],
            [hi[0], hi[1], hi[2]],
        ],
        dtype=np.float64,
    )
    t_corners = corners @ axis_matrix.T
    return t_corners.min(axis=0), t_corners.max(axis=0)


def auto_detect_axis_convention(
    parts_raw: dict[str, tuple[np.ndarray, np.ndarray]],
    target_views: list[np.ndarray] | None = None,
    target_dims: tuple[int, int, int] | None = None,
) -> tuple[np.ndarray, str]:
    """Auto-detect the best orthogonal GLB->Studio axis mapping using aspect ratio & view silhouettes."""
    all_verts = [v for v, _ in parts_raw.values() if v.shape[0] > 0]
    if not all_verts:
        return _AXIS_PRESETS["gltf_y_up"].copy(), "gltf_y_up"

    pts = np.concatenate(all_verts, axis=0).astype(np.float64)
    if pts.shape[0] > 4000:
        step = max(1, pts.shape[0] // 4000)
        pts = pts[::step]

    candidates: list[tuple[str, np.ndarray]] = [
        ("gltf_y_up_pos_z", _AXIS_PRESETS["gltf_y_up_pos_z"]),
        ("gltf_y_up_rot180", _AXIS_PRESETS["gltf_y_up_rot180"]),
        ("gltf_y_up_pos_x", _AXIS_PRESETS["gltf_y_up_pos_x"]),
        ("gltf_y_up_neg_x", _AXIS_PRESETS["gltf_y_up_neg_x"]),
        ("z_up_pos_y", _AXIS_PRESETS["z_up_pos_y"]),
        ("z_up_rot180", _AXIS_PRESETS["z_up_rot180"]),
        ("z_up_pos_x", _AXIS_PRESETS["z_up_pos_x"]),
        ("z_up_neg_x", _AXIS_PRESETS["z_up_neg_x"]),
    ]

    if target_views is not None and len(target_views) >= 3:
        top_a = target_views[0][..., 3] >= 128
        side_a = target_views[1][..., 3] >= 128
        front_a = target_views[2][..., 3] >= 128
        D, W = top_a.shape
        H = side_a.shape[0]
        target_aspect = np.array([W, D, H], dtype=np.float64)
        target_aspect /= max(1e-6, target_aspect.max())

        best_score = -1e9
        best_name = "gltf_y_up"
        best_mat = _AXIS_PRESETS["gltf_y_up"]

        for name, mat in candidates:
            tpts = pts @ mat.T
            bmin = tpts.min(axis=0)
            bmax = tpts.max(axis=0)
            span = np.maximum(bmax - bmin, 1e-6)
            norm_span = span / max(1e-6, span.max())
            aspect_err = float(np.abs(norm_span - target_aspect).sum())

            ux = np.clip(((tpts[:, 0] - bmin[0]) / span[0] * (W - 1)).astype(np.int32), 0, W - 1)
            uy = np.clip(((tpts[:, 1] - bmin[1]) / span[1] * (D - 1)).astype(np.int32), 0, D - 1)
            uz = np.clip(((tpts[:, 2] - bmin[2]) / span[2] * (H - 1)).astype(np.int32), 0, H - 1)

            hit_top = float(top_a[uy, ux].mean())
            hit_side = float(side_a[(H - 1) - uz, (D - 1) - uy].mean())
            hit_front = float(front_a[(H - 1) - uz, ux].mean())
            score = (hit_top + hit_side + hit_front) - 1.5 * aspect_err
            if score > best_score:
                best_score = score
                best_name = name
                best_mat = mat

        return best_mat.copy(), best_name

    if target_dims is not None:
        W, D, H = target_dims
        target_aspect = np.array([W, D, H], dtype=np.float64)
        target_aspect /= max(1e-6, target_aspect.max())
        best_err = 1e9
        best_name = "gltf_y_up"
        best_mat = _AXIS_PRESETS["gltf_y_up"]
        for name, mat in candidates:
            tpts = pts @ mat.T
            span = np.maximum(tpts.max(axis=0) - tpts.min(axis=0), 1e-6)
            norm_span = span / max(1e-6, span.max())
            err = float(np.abs(norm_span - target_aspect).sum())
            if err < best_err:
                best_err = err
                best_name = name
                best_mat = mat
        return best_mat.copy(), best_name

    return _AXIS_PRESETS["gltf_y_up"].copy(), "gltf_y_up"


# ---------------------------------------------------------------------------
# Fast Vectorized Solid 3D Triangle-Mesh Voxelizer
# ---------------------------------------------------------------------------


def _ray_parity_along_axis(
    tri_u: np.ndarray,
    tri_v: np.ndarray,
    tri_w: np.ndarray,
    dim_u: int,
    dim_v: int,
    dim_w: int,
) -> tuple[np.ndarray, tuple[np.ndarray, np.ndarray, np.ndarray]]:
    """Vectorized watertight ray-triangle scanline parity along axis `w`.

    Uses CCW orientation + exact top-left half-open edge inclusion + tiny irrational ray
    offsets so shared triangle edges/vertices are NEVER double-counted or missed.

    Returns:
        inside: bool array of shape (dim_w, dim_v, dim_u)
        hits: tuple of (hit_v_int32, hit_u_int32, hit_w_float64) for thin-surface rescue.
    """
    inside_empty = np.zeros((dim_w, dim_v, dim_u), dtype=bool)
    empty_hits = (
        np.zeros(0, dtype=np.int32),
        np.zeros(0, dtype=np.int32),
        np.zeros(0, dtype=np.float64),
    )
    if tri_u.shape[0] == 0 or dim_u <= 0 or dim_v <= 0 or dim_w <= 0:
        return inside_empty, empty_hits

    u0, u1, u2 = tri_u[:, 0], tri_u[:, 1], tri_u[:, 2]
    v0, v1, v2 = tri_v[:, 0], tri_v[:, 1], tri_v[:, 2]
    w0, w1, w2 = tri_w[:, 0], tri_w[:, 1], tri_w[:, 2]

    area2 = (u1 - u0) * (v2 - v0) - (v1 - v0) * (u2 - u0)
    valid = np.abs(area2) > 1e-10
    if not valid.any():
        return inside_empty, empty_hits

    u0, u1, u2 = u0[valid].copy(), u1[valid].copy(), u2[valid].copy()
    v0, v1, v2 = v0[valid].copy(), v1[valid].copy(), v2[valid].copy()
    w0, w1, w2 = w0[valid].copy(), w1[valid].copy(), w2[valid].copy()
    area2 = area2[valid].copy()

    # Orient every triangle CCW in (u, v) so area2 > 0
    neg = area2 < 0.0
    if neg.any():
        u1[neg], u2[neg] = u2[neg].copy(), u1[neg].copy()
        v1[neg], v2[neg] = v2[neg].copy(), v1[neg].copy()
        w1[neg], w2[neg] = w2[neg].copy(), w1[neg].copy()
        area2[neg] = -area2[neg]

    # Tiny deterministic non-rational ray perturbation avoids CAD half-integer edge hits
    ray_off_u = 0.5 + 1.1739e-5
    ray_off_v = 0.5 + 2.3197e-5

    tri_u_min = np.minimum(np.minimum(u0, u1), u2)
    tri_u_max = np.maximum(np.maximum(u0, u1), u2)
    tri_v_min = np.minimum(np.minimum(v0, v1), v2)
    tri_v_max = np.maximum(np.maximum(v0, v1), v2)

    iu0 = np.maximum(0, np.ceil(tri_u_min - ray_off_u).astype(np.int32))
    iu1 = np.minimum(dim_u - 1, np.floor(tri_u_max - ray_off_u).astype(np.int32))
    iv0 = np.maximum(0, np.ceil(tri_v_min - ray_off_v).astype(np.int32))
    iv1 = np.minimum(dim_v - 1, np.floor(tri_v_max - ray_off_v).astype(np.int32))

    du = iu1 - iu0 + 1
    dv = iv1 - iv0 + 1
    active = (du > 0) & (dv > 0)
    if not active.any():
        return inside_empty, empty_hits

    u0, u1, u2 = u0[active], u1[active], u2[active]
    v0, v1, v2 = v0[active], v1[active], v2[active]
    w0, w1, w2 = w0[active], w1[active], w2[active]
    inv_area2 = 1.0 / area2[active]
    iu0, iv0 = iu0[active], iv0[active]
    du, dv = du[active], dv[active]
    counts = (du.astype(np.int64)) * (dv.astype(np.int64))

    # Precompute top-left edge flags per triangle (watertight shared-edge tie-breaker)
    tl0 = ((v1 == v2) & (u2 < u1)) | (v2 < v1)
    tl1 = ((v2 == v0) & (u0 < u2)) | (v0 < v2)
    tl2 = ((v0 == v1) & (u1 < u0)) | (v1 < v0)

    parity = np.zeros((dim_w, dim_v, dim_u), dtype=np.int32)
    col_total_hits = np.zeros((dim_v, dim_u), dtype=np.int32)
    hit_v_parts: list[np.ndarray] = []
    hit_u_parts: list[np.ndarray] = []
    hit_w_parts: list[np.ndarray] = []

    n_active = int(counts.shape[0])
    start = 0
    while start < n_active:
        acc = 0
        end = start
        while end < n_active:
            c = int(counts[end])
            if end > start and acc + c > _CHUNK_PAIR_BUDGET:
                break
            acc += c
            end += 1

        c_counts = counts[start:end]
        total_pairs = int(c_counts.sum())
        if total_pairs <= 0:
            start = end
            continue

        c_tri_local = np.arange(start, end, dtype=np.int32)
        tri_ids = np.repeat(c_tri_local, c_counts)
        offsets = np.cumsum(c_counts, dtype=np.int64) - c_counts
        local_idx = np.arange(total_pairs, dtype=np.int64) - np.repeat(offsets, c_counts)

        du_rep = np.repeat(du[start:end], c_counts)
        iu = np.repeat(iu0[start:end], c_counts) + (local_idx % du_rep).astype(np.int32)
        iv = np.repeat(iv0[start:end], c_counts) + (local_idx // du_rep).astype(np.int32)

        pu = iu.astype(np.float64) + ray_off_u
        pv = iv.astype(np.float64) + ray_off_v

        tu0, tu1, tu2 = u0[tri_ids], u1[tri_ids], u2[tri_ids]
        tv0, tv1, tv2 = v0[tri_ids], v1[tri_ids], v2[tri_ids]

        e0 = (tu2 - tu1) * (pv - tv1) - (tv2 - tv1) * (pu - tu1)
        e1 = (tu0 - tu2) * (pv - tv2) - (tv0 - tv2) * (pu - tu2)
        e2 = (tu1 - tu0) * (pv - tv0) - (tv1 - tv0) * (pu - tu0)

        hit = (
            ((e0 > 0.0) | ((e0 == 0.0) & tl0[tri_ids]))
            & ((e1 > 0.0) | ((e1 == 0.0) & tl1[tri_ids]))
            & ((e2 > 0.0) | ((e2 == 0.0) & tl2[tri_ids]))
        )

        if hit.any():
            h_tri = tri_ids[hit]
            h_iu = iu[hit]
            h_iv = iv[hit]
            ia = inv_area2[h_tri]
            b0 = e0[hit] * ia
            b1 = e1[hit] * ia
            b2 = 1.0 - b0 - b1
            w_hit = b0 * w0[h_tri] + b1 * w1[h_tri] + b2 * w2[h_tri]

            np.add.at(col_total_hits, (h_iv, h_iu), 1)
            iw_toggle = np.floor(w_hit + 0.5).astype(np.int32)
            iw_toggle = np.maximum(0, iw_toggle)
            in_bounds = iw_toggle < dim_w
            if in_bounds.any():
                np.add.at(parity, (iw_toggle[in_bounds], h_iv[in_bounds], h_iu[in_bounds]), 1)

            hit_v_parts.append(h_iv)
            hit_u_parts.append(h_iu)
            hit_w_parts.append(w_hit)

        start = end

    inside = (np.cumsum(parity, axis=0) & 1).astype(bool)
    # Suppress broken odd-parity rays (e.g. non-watertight open sheet edge)
    odd_cols = (col_total_hits & 1) != 0
    if odd_cols.any():
        inside[:, odd_cols] = False

    if hit_v_parts:
        hits = (
            np.concatenate(hit_v_parts),
            np.concatenate(hit_u_parts),
            np.concatenate(hit_w_parts),
        )
    else:
        hits = empty_hits

    return inside, hits


def _rescue_thin_edges(
    occ: np.ndarray,
    solid_occ: np.ndarray,
    v_grid: np.ndarray,
    faces: np.ndarray,
) -> None:
    """Rescue sub-voxel-thin rods/antennas/barrels via vectorized edge sampling without solid bloat."""
    Z, D, W = occ.shape
    if faces.shape[0] == 0:
        return

    # Collect unique edges (a < b) across all triangles
    e01 = faces[:, [0, 1]]
    e12 = faces[:, [1, 2]]
    e20 = faces[:, [2, 0]]
    edges = np.concatenate([e01, e12, e20], axis=0)
    e_lo = np.minimum(edges[:, 0], edges[:, 1])
    e_hi = np.maximum(edges[:, 0], edges[:, 1])
    edge_keys = e_lo.astype(np.int64) * np.int64(v_grid.shape[0] + 1) + e_hi.astype(np.int64)
    _, uniq_idx = np.unique(edge_keys, return_index=True)

    pa = v_grid[e_lo[uniq_idx]]  # (E, 3) -> (x, y, z)
    pb = v_grid[e_hi[uniq_idx]]
    delta = pb - pa
    abs_d = np.abs(delta)
    max_len = abs_d.max(axis=1)
    dom_axis = np.argmax(abs_d, axis=1)  # 0=x, 1=y, 2=z
    steps = np.maximum(2, np.ceil(max_len * 2.0).astype(np.int32) + 1)

    # Precompute 3x3 (8-connected) cross-sectional solid occupancy maps for each dominant axis
    # so corner edges of thick solid boxes never produce stray 1-voxel rim bloat, while
    # detached sub-voxel rods/antennas/barrels are 100% rescued.
    def _dilate_1d_bool(arr: np.ndarray, axis: int) -> np.ndarray:
        pad = [(0, 0), (0, 0), (0, 0)]
        pad[axis] = (1, 1)
        p = np.pad(arr, pad, mode="constant", constant_values=False)
        n = arr.shape[axis]
        sl0 = [slice(None), slice(None), slice(None)]
        sl1 = [slice(None), slice(None), slice(None)]
        sl2 = [slice(None), slice(None), slice(None)]
        sl0[axis] = slice(0, n)
        sl1[axis] = slice(1, n + 1)
        sl2[axis] = slice(2, n + 2)
        return p[tuple(sl0)] | p[tuple(sl1)] | p[tuple(sl2)]

    # Cross-section perpendicular to Z (3x3 XY)
    near_xy = _dilate_1d_bool(_dilate_1d_bool(solid_occ, axis=1), axis=2)
    # Cross-section perpendicular to Y (3x3 XZ)
    near_xz = _dilate_1d_bool(_dilate_1d_bool(solid_occ, axis=0), axis=2)
    # Cross-section perpendicular to X (3x3 YZ)
    near_yz = _dilate_1d_bool(_dilate_1d_bool(solid_occ, axis=0), axis=1)
    # Full 3x3x3 solid neighborhood: thick-solid edges/diagonals always have midpoints adjacent to solid_occ
    near_3d = _dilate_1d_bool(near_xy, axis=0)

    mid = 0.5 * (pa + pb)
    mid_ix = np.clip(np.floor(mid[:, 0]).astype(np.int32), 0, W - 1)
    mid_iy = np.clip(np.floor(mid[:, 1]).astype(np.int32), 0, D - 1)
    mid_iz = np.clip(np.floor(mid[:, 2]).astype(np.int32), 0, Z - 1)
    thin_edge_mask = ~near_3d[mid_iz, mid_iy, mid_ix]
    if not thin_edge_mask.any():
        return

    pa = pa[thin_edge_mask]
    delta = delta[thin_edge_mask]
    dom_axis = dom_axis[thin_edge_mask]
    steps = steps[thin_edge_mask]

    n_edges = int(steps.shape[0])
    start = 0
    while start < n_edges:
        acc = 0
        end = start
        while end < n_edges:
            s = int(steps[end])
            if end > start and acc + s > _CHUNK_PAIR_BUDGET:
                break
            acc += s
            end += 1

        c_steps = steps[start:end]
        total_pts = int(c_steps.sum())
        if total_pts <= 0:
            start = end
            continue

        e_ids = np.repeat(np.arange(start, end, dtype=np.int32), c_steps)
        offsets = np.cumsum(c_steps, dtype=np.int64) - c_steps
        step_i = np.arange(total_pts, dtype=np.int64) - np.repeat(offsets, c_steps)
        denom = np.maximum(1, np.repeat(c_steps, c_steps))
        t = ((step_i.astype(np.float64) + 0.5) / denom.astype(np.float64))[:, None]

        pts = pa[e_ids] + delta[e_ids] * t
        ix = np.clip(np.floor(pts[:, 0]).astype(np.int32), 0, W - 1)
        iy = np.clip(np.floor(pts[:, 1]).astype(np.int32), 0, D - 1)
        iz = np.clip(np.floor(pts[:, 2]).astype(np.int32), 0, Z - 1)
        d_ax = dom_axis[e_ids]

        # Only rescue voxels that have NO solid cross-sectional neighbor along their thin plane
        m_z = (d_ax == 2) & (~near_xy[iz, iy, ix])
        m_y = (d_ax == 1) & (~near_xz[iz, iy, ix])
        m_x = (d_ax == 0) & (~near_yz[iz, iy, ix])
        rescue = m_z | m_y | m_x
        if rescue.any():
            occ[iz[rescue], iy[rescue], ix[rescue]] = True

        start = end


def voxelize_mesh_to_grid(
    vertices: np.ndarray,
    faces: np.ndarray,
    world_min: np.ndarray | list[float] | tuple[float, float, float],
    world_max: np.ndarray | list[float] | tuple[float, float, float],
    grid_shape: tuple[int, int, int],
    axis_convention: Any = None,
) -> np.ndarray:
    """Voxelize a 3D triangle mesh into a solid boolean (Z, D, W) occupancy grid.

    Uses 3-axis watertight ray-triangle parity majority vote OR'd with thin-feature surface
    and edge rescue so thin gun barrels, wheels, and antennas are NEVER dropped while thick
    solids suffer zero 1-voxel boundary bloat.

    Args:
        vertices: (N, 3) float32/float64 mesh vertices. If `axis_convention` is None,
            vertices and `world_min`/`world_max` are assumed already in Studio (X, Y, Z)
            coordinates. Otherwise they are transformed via `parse_axis_convention`.
        faces: (M, 3) int32 triangle indices.
        world_min: Shared scene bounding box minimum `(x0, y0, z0)`.
        world_max: Shared scene bounding box maximum `(x1, y1, z1)`.
        grid_shape: Target voxel grid shape `(Z, D, W)`.
        axis_convention: Optional axis mapping from GLB space to Studio `(X, Y, Z)`.

    Returns:
        Solid boolean numpy array of shape `(Z, D, W)`.
    """
    if len(grid_shape) != 3:
        raise ValueError(f"Invalid grid_shape {grid_shape!r}: expected 3 dimensions")
    dims: list[int] = []
    for d_raw in grid_shape:
        if isinstance(d_raw, bool) or not isinstance(d_raw, (int, np.integer)):
            raise ValueError(f"Invalid grid_shape dimension {d_raw!r}: expected integer")
        d_int = int(d_raw)
        if d_int < 1 or d_int > 512:
            raise ValueError(
                f"Invalid grid_shape dimension {d_int}: must be in 1..512"
            )
        dims.append(d_int)
    Z, D, W = dims[0], dims[1], dims[2]
    if Z * D * W > 32_000_000:
        raise ValueError(
            f"grid_shape {(Z, D, W)} ({Z * D * W} voxels) exceeds maximum allowed (32000000)"
        )

    w_min = np.asarray(world_min, dtype=np.float64)
    w_max = np.asarray(world_max, dtype=np.float64)
    if w_min.shape != (3,) or w_max.shape != (3,):
        raise ValueError(
            f"world_min and world_max must have shape (3,), got {w_min.shape} and {w_max.shape}"
        )
    if not (np.all(np.isfinite(w_min)) and np.all(np.isfinite(w_max))):
        raise ValueError("world_min and world_max must contain only finite values")

    occ_empty = np.zeros((Z, D, W), dtype=bool)
    verts = np.asarray(vertices, dtype=np.float64)
    tris = np.asarray(faces, dtype=np.int32)
    if verts.ndim != 2 or verts.shape[1] != 3 or verts.shape[0] == 0:
        return occ_empty
    if not np.all(np.isfinite(verts)):
        raise ValueError("vertices must contain only finite values")
    if tris.ndim != 2 or tris.shape[1] != 3 or tris.shape[0] == 0:
        return occ_empty
    if int(tris.min()) < 0 or int(tris.max()) >= int(verts.shape[0]):
        raise ValueError(
            f"faces index out of bounds for vertex count {int(verts.shape[0])}"
        )

    if axis_convention is not None:
        amat = parse_axis_convention(axis_convention)
        verts = verts @ amat.T
        w_min, w_max = transform_bounds(w_min, w_max, amat)

    span = np.maximum(w_max - w_min, 1e-6)
    eps = 1e-5
    v_grid = np.empty_like(verts, dtype=np.float64)
    v_grid[:, 0] = (verts[:, 0] - w_min[0]) / span[0] * (float(W) - 2.0 * eps) + eps
    v_grid[:, 1] = (verts[:, 1] - w_min[1]) / span[1] * (float(D) - 2.0 * eps) + eps
    v_grid[:, 2] = (verts[:, 2] - w_min[2]) / span[2] * (float(Z) - 2.0 * eps) + eps

    tri_x = v_grid[tris, 0]
    tri_y = v_grid[tris, 1]
    tri_z = v_grid[tris, 2]

    # 1. Three-axis watertight scanline parity
    inside_z, hits_z = _ray_parity_along_axis(tri_x, tri_y, tri_z, W, D, Z)
    inside_y_raw, hits_y = _ray_parity_along_axis(tri_x, tri_z, tri_y, W, Z, D)
    inside_x_raw, hits_x = _ray_parity_along_axis(tri_y, tri_z, tri_x, D, Z, W)

    inside_y = np.transpose(inside_y_raw, (1, 0, 2))  # (D, Z, W) -> (Z, D, W)
    inside_x = np.transpose(inside_x_raw, (1, 2, 0))  # (W, Z, D) -> (Z, D, W)

    votes = inside_z.astype(np.uint8) + inside_y.astype(np.uint8) + inside_x.astype(np.uint8)
    solid_occ = votes >= 2
    occ = solid_occ.copy()

    # 2. Thin-sheet surface hit rescue along all 3 ray axes (zero bloat on thick solids)
    # Z-rays: hits_z = (iy, ix, z_hit)
    hy, hx, hz_f = hits_z
    if hz_f.size > 0:
        iz = np.clip(np.floor(hz_f).astype(np.int32), 0, Z - 1)
        frac = hz_f - np.floor(hz_f)
        iz_adj = np.where(frac < 0.5, np.maximum(0, iz - 1), np.minimum(Z - 1, iz + 1))
        thin = (~solid_occ[iz, hy, hx]) & (~solid_occ[iz_adj, hy, hx])
        if thin.any():
            occ[iz[thin], hy[thin], hx[thin]] = True

    # Y-rays: hits_y = (iz, ix, y_hit)
    hz, hx, hy_f = hits_y
    if hy_f.size > 0:
        iy = np.clip(np.floor(hy_f).astype(np.int32), 0, D - 1)
        frac = hy_f - np.floor(hy_f)
        iy_adj = np.where(frac < 0.5, np.maximum(0, iy - 1), np.minimum(D - 1, iy + 1))
        thin = (~solid_occ[hz, iy, hx]) & (~solid_occ[hz, iy_adj, hx])
        if thin.any():
            occ[hz[thin], iy[thin], hx[thin]] = True

    # X-rays: hits_x = (iz, iy, x_hit)
    hz, hy, hx_f = hits_x
    if hx_f.size > 0:
        ix = np.clip(np.floor(hx_f).astype(np.int32), 0, W - 1)
        frac = hx_f - np.floor(hx_f)
        ix_adj = np.where(frac < 0.5, np.maximum(0, ix - 1), np.minimum(W - 1, ix + 1))
        thin = (~solid_occ[hz, hy, ix]) & (~solid_occ[hz, hy, ix_adj])
        if thin.any():
            occ[hz[thin], hy[thin], ix[thin]] = True

    # 3. Sub-voxel thin-edge rescue (catches <1px rods/antennas falling between ray centers)
    _rescue_thin_edges(occ, solid_occ, v_grid, tris)
    return occ


# ---------------------------------------------------------------------------
# Multi-Row & Per-Part 4-View Sheet Extraction
# ---------------------------------------------------------------------------


def extract_rows_of_four_views(
    img_or_path: Image.Image | str | Path,
    side_nose: str = "left",
    clean_bg: bool = False,
) -> list[list[np.ndarray]]:
    """Extract 1 or more rows of 4 views [TOP, SIDE, FRONT, BACK] from a 1-row or 2-row sheet.

    Supports:
    - Standard 1-row 4-view RGBA sheets (`views_hd.png`, `hull_views_hd.png`, `stencil_combined.png`)
    - 2-row 8-view sheets (`locked_2row.png`, `stencil_2row.png`) -> returns 2 rows of 4 views!
    """
    if isinstance(img_or_path, Image.Image):
        pil = img_or_path.convert("RGBA")
    else:
        with open_image_safe(img_or_path) as opened:
            pil = opened.convert("RGBA")
    arr = np.asarray(pil, dtype=np.uint8)

    has_transparent = bool((arr[..., 3] < 128).any())
    border_a = np.concatenate([arr[0, :, 3], arr[-1, :, 3], arr[:, 0, 3], arr[:, -1, 3]])
    border_opaque_ratio = float((border_a >= 128).mean()) if border_a.size else 0.0
    if clean_bg or (not has_transparent) or (border_opaque_ratio > 0.50):
        pil_clean = clean_background(pil, clean_elevation_holes=True)
        arr = np.asarray(pil_clean, dtype=np.uint8)

    solid = arr[..., 3] >= 128
    h, w = solid.shape
    min_px = 40 if (h * w) >= 20000 else 12
    comps = _segment_components(solid, dilate_iters=2, min_pixels=min_px)
    if comps:
        big = max(c["bbox_area"] for c in comps)
        major = [c for c in comps if c["bbox_area"] >= 0.03 * big]
    else:
        major = []

    # Detect multi-row (e.g. 2 rows x 4 views = 8 components)
    if len(major) >= 8 and len(major) % 4 == 0:
        n_rows = len(major) // 4
        # Verify vertical separation between rows
        by_y = sorted(major, key=lambda c: 0.5 * (c["bbox"][1] + c["bbox"][3]))
        rows_out: list[list[np.ndarray]] = []
        valid_multi = True
        for r in range(n_rows):
            grp = sorted(by_y[r * 4 : (r + 1) * 4], key=lambda c: c["bbox"][0])
            if len(grp) != 4:
                valid_multi = False
                break
            row_views: list[np.ndarray] = []
            for idx, comp in enumerate(grp):
                x0, y0, x1, y1 = comp["bbox"]
                sub = arr[y0:y1, x0:x1].copy()
                in_c = (comp["labels_map"][y0:y1, x0:x1] == comp["label"]) & (sub[..., 3] >= 128)
                sub[~in_c] = (0, 0, 0, 0)
                sub[in_c, 3] = 255
                if idx == 1 and str(side_nose).strip().lower() == "right":
                    sub = sub[:, ::-1, :].copy()
                row_views.append(sub)
            rows_out.append(row_views)
        if valid_multi and len(rows_out) == n_rows:
            return rows_out

    # Standard single 4-view sheet via existing extract_four_views
    vb = extract_four_views(
        Image.fromarray(arr, mode="RGBA"),
        side_nose=side_nose,
        clean_bg=False,
        clean_elevation_holes=True,
        quality="bake",
    )
    return [list(vb.views)]


# ---------------------------------------------------------------------------
# Per-Part Visibility-Aware Orthographic Texture Projection
# ---------------------------------------------------------------------------


def project_views_onto_part_voxels(
    occ_part: np.ndarray,
    views_or_bundle: ViewBundle | list[np.ndarray] | tuple[np.ndarray, ...],
    normals: np.ndarray | None = None,
    part_voxel_bounds: tuple[tuple[float, float], tuple[float, float], tuple[float, float]] | None = None,
    symmetry: bool = False,
    visibility_tol: int = 2,
    normal_smooth_sigma: float = 1.3,
    default_rgb: tuple[float, float, float] = (0.35, 0.42, 0.50),
) -> tuple[np.ndarray, np.ndarray]:
    """Project locked 4-view RGBA textures onto a single part's occupied voxels with visibility awareness.

    Evaluates first-hit depth maps strictly on `occ_part` so lower parts (e.g. `hull`) receive
    clean, unoccluded TOP textures right underneath upper parts (e.g. `turret`).

    Args:
        occ_part: Boolean occupancy grid `(Z, D, W)` for THIS part in the shared scene grid.
        views_or_bundle: `ViewBundle` or `[TOP, SIDE, FRONT, BACK]` uint8 RGBA arrays.
        normals: Optional precomputed float32 unit normals `(Z, D, W, 3)`.
        part_voxel_bounds: Optional `((x0, x1), (y0, y1), (z0, z1))` float bounds of this part
            inside the `(Z, D, W)` scene grid. Pass the part's mesh voxel bounds for per-part
            tight-cropped sheets (`hull_views_hd.png` / `turret_views_hd.png`), or `None` for
            full-scene combined sheets (`views_hd.png`).
        symmetry: If True, mirror `SIDE` onto right-facing (`+X`) visible surfaces.
        visibility_tol: Depth tolerance (voxels) for first-hit visibility.
        normal_smooth_sigma: SDF Gaussian sigma if `normals` is None.
        default_rgb: Fallback RGB [0..1] if a voxel has no valid view pixels.

    Returns:
        `(occ_part, rgb_f32)` where `rgb_f32` has shape `(Z, D, W, 3)` float32 in `[0.0, 1.0]`.
    """
    occ = np.asarray(occ_part, dtype=bool)
    Z, D, W = occ.shape
    rgb_out = np.zeros((Z, D, W, 3), dtype=np.float32)

    zz, yy, xx = np.nonzero(occ)
    if zz.size == 0:
        return occ, rgb_out

    if normals is None:
        normals = compute_sdf_normals(occ, sigma=float(normal_smooth_sigma))

    views = list(views_or_bundle.views) if isinstance(views_or_bundle, ViewBundle) else list(views_or_bundle)
    if len(views) != 4:
        raise ValueError(f"Expected 4 views [TOP, SIDE, FRONT, BACK], got {len(views)}")

    if part_voxel_bounds is None:
        bx0, bx1 = 0.0, float(W)
        by0, by1 = 0.0, float(D)
        bz0, bz1 = 0.0, float(Z)
    else:
        (bx0, bx1), (by0, by1), (bz0, bz1) = part_voxel_bounds

    span_x = max(1e-5, float(bx1) - float(bx0))
    span_y = max(1e-5, float(by1) - float(by0))
    span_z = max(1e-5, float(bz1) - float(bz0))

    # Downsample overly high-res views with Lanczos so fine stripes/lights stay crisp without aliasing
    target_w = max(1, int(round(span_x)))
    target_d = max(1, int(round(span_y)))
    target_z = max(1, int(round(span_z)))

    def _prep_view(v_rgba: np.ndarray, tgt_h: int, tgt_w: int) -> tuple[np.ndarray, np.ndarray]:
        vh, vw = v_rgba.shape[:2]
        if vh > int(round(tgt_h * 1.5)) or vw > int(round(tgt_w * 1.5)):
            v_use = resize_hard_alpha(v_rgba, max(1, tgt_h), max(1, tgt_w))
        else:
            v_use = v_rgba
        return _dilate_view_rgb(v_use, steps=4)

    top_rgb, top_a = _prep_view(views[0], target_d, target_w)
    side_rgb, side_a = _prep_view(views[1], target_z, target_d)
    front_rgb, front_a = _prep_view(views[2], target_z, target_w)
    back_rgb, back_a = _prep_view(views[3], target_z, target_w)

    # Normalized part-local coordinates in [0, 1]
    ux = np.clip((xx.astype(np.float32) + 0.5 - float(bx0)) / span_x, 0.0, 0.999999)
    uy = np.clip((yy.astype(np.float32) + 0.5 - float(by0)) / span_y, 0.0, 0.999999)
    uz = np.clip((zz.astype(np.float32) + 0.5 - float(bz0)) / span_z, 0.0, 0.999999)

    # Exact pixel coordinates in each view obeying Studio orientation convention:
    # TOP:   row 0=BACK (uy=0)..D-1=FRONT (uy=1), col 0=LEFT (ux=0)..W-1=RIGHT (ux=1)
    top_r = np.clip(np.floor(uy * top_rgb.shape[0]).astype(np.int32), 0, top_rgb.shape[0] - 1)
    top_c = np.clip(np.floor(ux * top_rgb.shape[1]).astype(np.int32), 0, top_rgb.shape[1] - 1)

    # SIDE (left-facing): row 0=TOP (uz=1)..H-1=BOTTOM (uz=0), col 0=FRONT (uy=1)..D-1=BACK (uy=0)
    side_r = np.clip(np.floor((1.0 - uz) * side_rgb.shape[0]).astype(np.int32), 0, side_rgb.shape[0] - 1)
    side_c = np.clip(np.floor((1.0 - uy) * side_rgb.shape[1]).astype(np.int32), 0, side_rgb.shape[1] - 1)

    # FRONT: row 0=TOP (uz=1)..H-1=BOTTOM (uz=0), col 0=LEFT (ux=0)..W-1=RIGHT (ux=1)
    front_r = np.clip(np.floor((1.0 - uz) * front_rgb.shape[0]).astype(np.int32), 0, front_rgb.shape[0] - 1)
    front_c = np.clip(np.floor(ux * front_rgb.shape[1]).astype(np.int32), 0, front_rgb.shape[1] - 1)

    # BACK: row 0=TOP (uz=1)..H-1=BOTTOM (uz=0), col 0=RIGHT (ux=1)..W-1=LEFT (ux=0)
    back_r = np.clip(np.floor((1.0 - uz) * back_rgb.shape[0]).astype(np.int32), 0, back_rgb.shape[0] - 1)
    back_c = np.clip(np.floor((1.0 - ux) * back_rgb.shape[1]).astype(np.int32), 0, back_rgb.shape[1] - 1)

    # First-hit visibility computed strictly on THIS part's occupancy
    depths = _compute_first_hit_depths(occ)
    tol = max(0, int(visibility_tol))
    vis_top = (depths["z_top"][yy, xx] - zz) <= tol
    vis_front = (depths["y_front"][zz, xx] - yy) <= tol
    vis_back = (yy - depths["y_back"][zz, xx]) <= tol
    vis_left = (xx - depths["x_left"][zz, yy]) <= tol

    a_top = top_a[top_r, top_c]
    a_side = side_a[side_r, side_c]
    a_front = front_a[front_r, front_c]
    a_back = back_a[back_r, back_c]

    n_occ = normals[zz, yy, xx]
    nx, ny, nz = n_occ[:, 0], n_occ[:, 1], n_occ[:, 2]

    w_top = _pow4_pos(nz) * (vis_top & a_top)
    w_front = _pow4_pos(ny) * (vis_front & a_front)
    w_back = _pow4_pos(-ny) * (vis_back & a_back)
    w_left = _pow4_pos(-nx) * (vis_left & a_side)

    vis_right = (depths["x_right"][zz, yy] - xx) <= tol

    if symmetry:
        w_side = w_left + _pow4_pos(nx) * (vis_right & a_side)
    else:
        w_side = w_left.copy()
        cand_r = vis_right & a_side & (nx > 0.0)
        if cand_r.any():
            r_idx = np.nonzero(cand_r)[0]
            rz, ry = zz[r_idx], yy[r_idx]
            x_l = depths["x_left"][rz, ry]
            x_r = depths["x_right"][rz, ry]
            lr_diff = np.abs((x_l.astype(np.float32) + x_r.astype(np.float32)) - float(bx0 + bx1 - 1.0))
            sym_tol = max(3.0, 0.08 * span_x)
            occ_x_sum = occ.sum(axis=2)
            span_loc = np.maximum(1, x_r - x_l + 1)
            geom_ok = (lr_diff <= sym_tol) | (
                (occ_x_sum[rz, ry] >= 0.85 * span_loc) & (span_loc <= max(4, int(round(0.45 * span_x))))
            )

            ux_l = np.clip((x_l.astype(np.float32) + 0.5 - float(bx0)) / span_x, 0.0, 0.999999)
            ux_r = np.clip((x_r.astype(np.float32) + 0.5 - float(bx0)) / span_x, 0.0, 0.999999)
            tc_l = np.clip(np.floor(ux_l * top_rgb.shape[1]).astype(np.int32), 0, top_rgb.shape[1] - 1)
            tc_r = np.clip(np.floor(ux_r * top_rgb.shape[1]).astype(np.int32), 0, top_rgb.shape[1] - 1)
            fc_l = np.clip(np.floor(ux_l * front_rgb.shape[1]).astype(np.int32), 0, front_rgb.shape[1] - 1)
            fc_r = np.clip(np.floor(ux_r * front_rgb.shape[1]).astype(np.int32), 0, front_rgb.shape[1] - 1)
            bc_l = np.clip(np.floor((1.0 - ux_l) * back_rgb.shape[1]).astype(np.int32), 0, back_rgb.shape[1] - 1)
            bc_r = np.clip(np.floor((1.0 - ux_r) * back_rgb.shape[1]).astype(np.int32), 0, back_rgb.shape[1] - 1)

            tr_v = top_r[r_idx]
            fr_v = front_r[r_idx]
            br_v = back_r[r_idx]
            t_ok = (~(top_a[tr_v, tc_l] & top_a[tr_v, tc_r])) | (
                _chroma_dist(top_rgb[tr_v, tc_l], top_rgb[tr_v, tc_r]) <= 0.28
            )
            f_ok = (~(front_a[fr_v, fc_l] & front_a[fr_v, fc_r])) | (
                _chroma_dist(front_rgb[fr_v, fc_l], front_rgb[fr_v, fc_r]) <= 0.30
            )
            b_ok = (~(back_a[br_v, bc_l] & back_a[br_v, bc_r])) | (
                _chroma_dist(back_rgb[br_v, bc_l], back_rgb[br_v, bc_r]) <= 0.30
            )
            allow_r = geom_ok & t_ok & f_ok & b_ok
            w_side[r_idx] += _pow4_pos(nx[r_idx]) * allow_r

    w_sum = w_top + w_front + w_back + w_side
    has_primary = w_sum > 1e-3

    out_occ = np.empty((zz.size, 3), dtype=np.float32)

    if has_primary.any():
        p_idx = np.nonzero(has_primary)[0]
        num = top_rgb[top_r[p_idx], top_c[p_idx]] * w_top[p_idx, None]
        num += front_rgb[front_r[p_idx], front_c[p_idx]] * w_front[p_idx, None]
        num += back_rgb[back_r[p_idx], back_c[p_idx]] * w_back[p_idx, None]
        num += side_rgb[side_r[p_idx], side_c[p_idx]] * w_side[p_idx, None]
        num /= w_sum[p_idx, None]
        out_occ[p_idx] = num

    if (~has_primary).any():
        f_idx = np.nonzero(~has_primary)[0]
        fnx, fny, fnz = nx[f_idx], ny[f_idx], nz[f_idx]
        uy_f = uy[f_idx]

        fb_top = (0.35 + 1.5 * vis_top[f_idx].astype(np.float32) + np.maximum(0.0, fnz)) * np.where(
            a_top[f_idx], 1.0, 0.15
        )
        fb_front = (
            0.15 + 0.85 * uy_f + 1.5 * vis_front[f_idx].astype(np.float32) + np.maximum(0.0, fny)
        ) * np.where(a_front[f_idx], 1.0, 0.15)
        fb_back = (
            0.15 + 0.85 * (1.0 - uy_f) + 1.5 * vis_back[f_idx].astype(np.float32) + np.maximum(0.0, -fny)
        ) * np.where(a_back[f_idx], 1.0, 0.15)
        fb_side = (
            (0.25 + 1.2 * np.abs(fnx)) * np.where(a_side[f_idx], 1.0, 0.10)
            if symmetry
            else np.zeros_like(fb_top)
        )

        any_valid = a_top[f_idx] | a_front[f_idx] | a_back[f_idx] | (a_side[f_idx] if symmetry else False)
        fb_sum = np.maximum(fb_top + fb_front + fb_back + fb_side, 1e-6)
        fb_rgb = top_rgb[top_r[f_idx], top_c[f_idx]] * fb_top[:, None]
        fb_rgb += front_rgb[front_r[f_idx], front_c[f_idx]] * fb_front[:, None]
        fb_rgb += back_rgb[back_r[f_idx], back_c[f_idx]] * fb_back[:, None]
        if symmetry:
            fb_rgb += side_rgb[side_r[f_idx], side_c[f_idx]] * fb_side[:, None]
        fb_rgb /= fb_sum[:, None]

        if not any_valid.all():
            def_c = np.asarray(default_rgb, dtype=np.float32)[None, :]
            fb_rgb = np.where(any_valid[:, None], fb_rgb, def_c)

        if not symmetry:
            right_shade = np.where(fnx > 0.45, 0.94, 1.0).astype(np.float32)
            fb_rgb *= right_shade[:, None]

        out_occ[f_idx] = fb_rgb

    np.clip(out_occ, 0.0, 1.0, out=out_occ)
    rgb_out[zz, yy, xx] = out_occ
    return occ, rgb_out


def mirror_voxel_grid_x(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    emissive_mask: np.ndarray | None = None,
    team_mask: np.ndarray | None = None,
) -> tuple[np.ndarray, ...]:
    """Mirror 3D voxel grids along X (axis=2) prior to SDF normal, AO, and directional light shading."""
    occ_m = np.asarray(occ, dtype=bool)[:, :, ::-1].copy()
    rgb_m = np.asarray(base_rgb, dtype=np.float32)[:, :, ::-1, :].copy()
    if emissive_mask is None and team_mask is None:
        return occ_m, rgb_m
    em_m = None if emissive_mask is None else np.asarray(emissive_mask, dtype=np.float32)[:, :, ::-1].copy()
    tm_m = None if team_mask is None else np.asarray(team_mask, dtype=np.float32)[:, :, ::-1].copy()
    return occ_m, rgb_m, em_m, tm_m


def shade_part_voxels(
    occ_part: np.ndarray,
    base_rgb: np.ndarray,
    scene_vb: ViewBundle,
    preset: dict[str, Any],
    normals: np.ndarray | None = None,
    user_emissive_masks: dict[str, Any] | None = None,
    user_team_masks: dict[str, Any] | None = None,
    mirror_x: bool = False,
) -> dict[str, np.ndarray]:
    """Bake full PBR maps (Lit/Unlit Diffuse, SDF Normals, Emissive, Team Mask, 3D AO) for one part.

    Matches `engine.maps.shade_and_bake_maps` math 100%, keeping emissive voxels strictly
    protected from AO & directional shadowing while computing per-part AO so rotating turrets
    never leave frozen static shadows on the hull roof.
    """
    occ = np.asarray(occ_part, dtype=bool)
    sigma = float(preset.get("normal_smooth_sigma", 1.3))
    if mirror_x:
        occ, base_rgb = mirror_voxel_grid_x(occ, base_rgb)
        normals = None
    ao_radius = int(preset.get("ao_radius", 2))
    ao_strength = float(preset.get("ao_strength", 0.45))
    light_strength = float(preset.get("light_strength", 0.30))
    light_azimuth = float(preset.get("light_azimuth", 315.0))
    light_elevation = float(preset.get("light_elevation", 52.0))
    rim_strength = float(preset.get("rim_strength", 0.12))
    normal_convention = str(preset.get("normal_convention", "opengl"))
    quantize_colors = int(preset.get("quantize_colors", 0))

    if normals is None:
        normals = compute_sdf_normals(occ, sigma=sigma)

    ao = compute_voxel_ao(occ, radius=ao_radius, normals=normals)
    part_vol = VoxelVolume(
        occ=occ,
        thin_mask=np.zeros_like(occ, dtype=bool),
        view_bundle=scene_vb,
        z_height_px=scene_vb.H,
    )
    emissive_mask, team_mask = extract_emissive_and_team_masks(
        scene_vb,
        part_vol,
        base_rgb,
        normals,
        preset,
        user_emissive_masks=user_emissive_masks,
        user_team_masks=user_team_masks,
    )

    color_lit = np.zeros(occ.shape + (4,), dtype=np.uint8)
    color_unlit = np.zeros(occ.shape + (4,), dtype=np.uint8)
    emissive_rgba = np.zeros(occ.shape + (4,), dtype=np.uint8)
    team_rgba = np.zeros(occ.shape + (4,), dtype=np.uint8)
    normal_rgba = encode_normal_map(normals, occ, convention=normal_convention)

    zz, yy, xx = np.nonzero(occ)
    if zz.size > 0:
        b_pts = base_rgb[zz, yy, xx].astype(np.float32, copy=False)
        n_pts = normals[zz, yy, xx]
        ao_pts = ao[zz, yy, xx]
        em_pts = emissive_mask[zz, yy, xx]
        tm_pts = team_mask[zz, yy, xx]

        az = np.deg2rad(light_azimuth)
        el = np.deg2rad(light_elevation)
        lx = float(np.cos(el) * np.cos(az))
        ly = float(np.cos(el) * np.sin(az))
        lz = float(np.sin(el))

        nx, ny, nz = n_pts[:, 0], n_pts[:, 1], n_pts[:, 2]
        ndotl = np.clip(nx * lx + ny * ly + nz * lz, 0.0, 1.0)
        lit_factor = (1.0 - light_strength) + light_strength * (0.48 + 0.78 * ndotl)

        ndotv = np.abs(ny * 0.55 + nz * 0.83516465)
        rim = ((1.0 - np.clip(ndotv, 0.0, 1.0)) ** 2.5) * np.clip(nz * 0.5 + 0.5, 0.2, 1.0)
        rim_add = rim_strength * rim * 0.30

        # Gate AO & directional shadowing strictly by (1 - emissive_mask)
        non_em = 1.0 - em_pts
        eff_ao = 1.0 - non_em * ao_strength * (1.0 - ao_pts)
        eff_lit = 1.0 + non_em * (lit_factor - 1.0)
        shade_mul = eff_lit * eff_ao

        lit_pts = np.clip(b_pts * shade_mul[:, None] + (non_em * rim_add)[:, None], 0.0, 1.0)
        lit_u8 = np.clip(np.round(lit_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        unlit_u8 = np.clip(np.round(b_pts * 255.0), 0.0, 255.0).astype(np.uint8)

        palette_colors = resolve_active_palette_colors(preset)
        if palette_colors:
            lit_u8 = snap_rgb_pts_oklab(lit_u8, palette_colors, em_pts=em_pts, tm_pts=tm_pts)
            unlit_u8 = snap_rgb_pts_oklab(unlit_u8, palette_colors, em_pts=em_pts, tm_pts=tm_pts)
        elif quantize_colors > 0:
            lit_u8 = _quantize_rgb_pts(lit_u8, quantize_colors)

        lit_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        lit_rgba_1d[:, :3] = lit_u8
        lit_rgba_1d[:, 3] = 255
        color_lit[zz, yy, xx] = lit_rgba_1d

        unlit_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        unlit_rgba_1d[:, :3] = unlit_u8
        unlit_rgba_1d[:, 3] = 255
        color_unlit[zz, yy, xx] = unlit_rgba_1d

        em_u8 = np.clip(np.round(em_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        em_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        em_rgba_1d[:, :3] = np.clip(np.round(b_pts * em_pts[:, None] * 255.0), 0.0, 255.0).astype(np.uint8)
        em_rgba_1d[:, 3] = em_u8
        emissive_rgba[zz, yy, xx] = em_rgba_1d

        tm_u8 = np.clip(np.round(tm_pts * 255.0), 0.0, 255.0).astype(np.uint8)
        tm_rgba_1d = np.empty((zz.size, 4), dtype=np.uint8)
        tm_rgba_1d[:, 0] = tm_u8
        tm_rgba_1d[:, 1] = tm_u8
        tm_rgba_1d[:, 2] = tm_u8
        tm_rgba_1d[:, 3] = tm_u8
        team_rgba[zz, yy, xx] = tm_rgba_1d

    return {
        "color_lit": color_lit,
        "color_unlit": color_unlit,
        "normal_rgba": normal_rgba,
        "emissive_rgba": emissive_rgba,
        "team_rgba": team_rgba,
        "ao": ao,
        "normals": normals,
        "emissive_mask": emissive_mask,
        "team_mask": team_mask,
    }


def synthesize_orthographic_view_bundle(
    occ: np.ndarray,
    color_rgba: np.ndarray,
    orig_W: int,
    orig_D: int,
    orig_H: int,
    scale_used: float = 1.0,
) -> ViewBundle:
    """Synthesize a clean 4-view ViewBundle directly from a voxelized color volume as fallback."""
    Z, D, W = occ.shape
    H = max(1, int(round(orig_H * scale_used)))

    # TOP (D, W, 4): highest solid Z per (y, x)
    top_v = np.zeros((D, W, 4), dtype=np.uint8)
    any_z = occ.any(axis=0)
    if any_z.any():
        z_top = (Z - 1) - np.argmax(occ[::-1, :, :], axis=0)
        ys, xs = np.nonzero(any_z)
        top_v[ys, xs] = color_rgba[z_top[ys, xs], ys, xs]

    # SIDE (Z, D, 4) -> resize to (H, D, 4): left-most X per (z, y), row 0=TOP, col 0=FRONT
    side_z = np.zeros((Z, D, 4), dtype=np.uint8)
    any_x = occ.any(axis=2)
    if any_x.any():
        x_left = np.argmax(occ, axis=2)
        zs, ys = np.nonzero(any_x)
        side_z[(Z - 1) - zs, (D - 1) - ys] = color_rgba[zs, ys, x_left[zs, ys]]
    side_v = resize_hard_alpha(side_z, H, D)

    # FRONT (Z, W, 4) -> resize to (H, W, 4): front-most Y per (z, x), row 0=TOP, col 0=LEFT
    front_z = np.zeros((Z, W, 4), dtype=np.uint8)
    any_y = occ.any(axis=1)
    if any_y.any():
        y_front = (D - 1) - np.argmax(occ[:, ::-1, :], axis=1)
        zs, xs = np.nonzero(any_y)
        front_z[(Z - 1) - zs, xs] = color_rgba[zs, y_front[zs, xs], xs]
    front_v = resize_hard_alpha(front_z, H, W)

    # BACK (Z, W, 4) -> resize to (H, W, 4): back-most Y per (z, x), row 0=TOP, col 0=RIGHT
    back_z = np.zeros((Z, W, 4), dtype=np.uint8)
    if any_y.any():
        y_back = np.argmax(occ, axis=1)
        zs, xs = np.nonzero(any_y)
        back_z[(Z - 1) - zs, (W - 1) - xs] = color_rgba[zs, y_back[zs, xs], xs]
    back_v = resize_hard_alpha(back_z, H, W)

    return ViewBundle(
        views=[top_v, side_v, front_v, back_v],
        W=int(W),
        D=int(D),
        H=int(H),
        orig_W=int(orig_W),
        orig_D=int(orig_D),
        orig_H=int(orig_H),
        scale_used=float(scale_used),
        had_bg=False,
        raw_bboxes=[(0, 0, W, D), (0, 0, D, H), (0, 0, W, H), (0, 0, W, H)],
    )


# ---------------------------------------------------------------------------
# v1.7.2-s2 Skinned glTF 2.0 Animation Sampler (Pure Python + NumPy, Zero Deps)
# Clean-Room MIT Attribution: glTF 2.0 skinned animation sampling + LBS 4/8 weights
# + morph targets cleanly inspired by `linyshdhhcb/PixelForge` (`v0.3.6`, MIT).
# ---------------------------------------------------------------------------


def _quat_slerp(q0: np.ndarray, q1: np.ndarray, t: float) -> np.ndarray:
    """Shortest-arc unit quaternion spherical linear interpolation (`[x, y, z, w]`)."""
    a = np.asarray(q0, dtype=np.float64)
    b = np.asarray(q1, dtype=np.float64)
    na = float(np.linalg.norm(a))
    nb = float(np.linalg.norm(b))
    a = (a / na) if na > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
    b = (b / nb) if nb > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
    dot = float(np.dot(a, b))
    if dot < 0.0:
        b = -b
        dot = -dot
    if dot > 0.9995:
        out = a + float(t) * (b - a)
        no = float(np.linalg.norm(out))
        return (out / no) if no > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
    dot = max(-1.0, min(1.0, dot))
    theta = math.acos(dot)
    sin_t = math.sin(theta)
    w0 = math.sin((1.0 - float(t)) * theta) / sin_t
    w1 = math.sin(float(t) * theta) / sin_t
    out = w0 * a + w1 * b
    no = float(np.linalg.norm(out))
    return (out / no) if no > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)


def _sample_gltf_channel(
    times: np.ndarray,
    values: np.ndarray,
    t: float,
    interpolation: str,
    path_name: str,
) -> np.ndarray:
    """Sample a glTF 2.0 animation sampler (`STEP`, `LINEAR`, or `CUBICSPLINE`) at timestamp `t`."""
    n = int(times.shape[0])
    if n == 0:
        return np.zeros((1,), dtype=np.float64)
    interp = str(interpolation or "LINEAR").upper()
    is_cubic = interp == "CUBICSPLINE"
    vals = np.asarray(values, dtype=np.float64)

    def _key_val(idx: int) -> np.ndarray:
        if is_cubic:
            return vals[idx * 3 + 1]
        return vals[idx]

    if n == 1 or t <= float(times[0]):
        out = _key_val(0).copy()
        if path_name == "rotation":
            no = float(np.linalg.norm(out))
            out = (out / no) if no > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
        return out
    if t >= float(times[-1]):
        out = _key_val(n - 1).copy()
        if path_name == "rotation":
            no = float(np.linalg.norm(out))
            out = (out / no) if no > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
        return out

    hi = int(np.searchsorted(times, t, side="right"))
    lo = max(0, min(n - 2, hi - 1))
    hi = lo + 1
    t0 = float(times[lo])
    t1 = float(times[hi])
    dt = max(1e-9, t1 - t0)
    alpha = max(0.0, min(1.0, (t - t0) / dt))

    if interp == "STEP":
        return _key_val(lo).copy()

    if is_cubic:
        v0 = vals[lo * 3 + 1]
        b0 = vals[lo * 3 + 2]
        a1 = vals[hi * 3 + 0]
        v1 = vals[hi * 3 + 1]
        s = alpha
        s2 = s * s
        s3 = s2 * s
        out = (
            (2.0 * s3 - 3.0 * s2 + 1.0) * v0
            + dt * (s3 - 2.0 * s2 + s) * b0
            + (-2.0 * s3 + 3.0 * s2) * v1
            + dt * (s3 - s2) * a1
        )
        if path_name == "rotation":
            no = float(np.linalg.norm(out))
            out = (out / no) if no > 1e-12 else np.array([0.0, 0.0, 0.0, 1.0], dtype=np.float64)
        return out

    # LINEAR
    v0 = _key_val(lo)
    v1 = _key_val(hi)
    if path_name == "rotation":
        return _quat_slerp(v0, v1, alpha)
    return v0 + alpha * (v1 - v0)


def list_glb_animation_clips(glb_path_or_bytes: str | Path | bytes) -> list[dict[str, Any]]:
    """List available glTF 2.0 animation clips (`index`, `name`, `duration_s`, `channel_count`)."""
    gltf, bin_chunk, base_dir = _parse_glb_chunks(glb_path_or_bytes)
    buffers = _read_buffer_bytes(gltf, bin_chunk, base_dir)
    anims = gltf.get("animations") or []
    out: list[dict[str, Any]] = []
    for idx, anim in enumerate(anims):
        if not isinstance(anim, dict):
            continue
        dur = 0.0
        for smp in anim.get("samplers") or []:
            if isinstance(smp, dict) and smp.get("input") is not None:
                ts = _decode_accessor(gltf, buffers, int(smp["input"])).reshape(-1)
                if ts.size > 0:
                    dur = max(dur, float(ts.max()))
        out.append(
            {
                "index": idx,
                "name": str(anim.get("name") or f"clip_{idx}"),
                "duration_s": round(dur, 4),
                "channel_count": len(anim.get("channels") or []),
            }
        )
    return out


def sample_glb_skinned_frames(
    glb_path_or_bytes: str | Path | bytes,
    *,
    animation_clip: str | int = 0,
    fps: float = 12.0,
    max_frames: int = 32,
) -> dict[str, Any]:
    """Sample a glTF 2.0 animation clip with full hierarchy, morph targets, and 4/8-weight LBS skinning.

    Returns per-frame world-space triangulated meshes `(verts_Nx3, faces_Mx3, colors_Nx3_u8)` and
    unified global bounding box across all sampled frames.
    """
    gltf, bin_chunk, base_dir = _parse_glb_chunks(glb_path_or_bytes)
    buffers = _read_buffer_bytes(gltf, bin_chunk, base_dir)
    anims = gltf.get("animations") or []
    if not anims:
        raise ValueError("GLB contains no glTF 2.0 animations[].")

    # Select target animation by index or name
    sel_idx: int | None = None
    if isinstance(animation_clip, int) and not isinstance(animation_clip, bool):
        if 0 <= animation_clip < len(anims):
            sel_idx = animation_clip
    else:
        cname = str(animation_clip).strip()
        if cname.isdigit() and 0 <= int(cname) < len(anims):
            sel_idx = int(cname)
        else:
            for i, a in enumerate(anims):
                if isinstance(a, dict) and str(a.get("name") or "").strip().lower() == cname.lower():
                    sel_idx = i
                    break
    if sel_idx is None:
        avail = [str(a.get("name") or f"clip_{i}") for i, a in enumerate(anims) if isinstance(a, dict)]
        raise ValueError(f"Animation clip {animation_clip!r} not found. Available: {avail}")

    anim = anims[sel_idx]
    clip_name = str(anim.get("name") or f"clip_{sel_idx}")
    nodes = gltf.get("nodes") or []
    meshes = gltf.get("meshes") or []
    skins = gltf.get("skins") or []
    materials = gltf.get("materials") or []
    n_nodes = len(nodes)

    # Pre-decode samplers for this animation
    samplers_raw = anim.get("samplers") or []
    decoded_samplers: list[tuple[np.ndarray, np.ndarray, str]] = []
    duration_s = 0.0
    for smp in samplers_raw:
        ts = _decode_accessor(gltf, buffers, int(smp["input"])).astype(np.float64).reshape(-1)
        vs = _decode_accessor(gltf, buffers, int(smp["output"])).astype(np.float64)
        interp = str(smp.get("interpolation") or "LINEAR").upper()
        if ts.size > 0:
            duration_s = max(duration_s, float(ts.max()))
        decoded_samplers.append((ts, vs, interp))

    channels: list[tuple[int, str, int]] = []
    for ch in anim.get("channels") or []:
        tgt = ch.get("target") or {}
        if tgt.get("node") is None or not tgt.get("path"):
            continue
        channels.append((int(tgt["node"]), str(tgt["path"]).lower(), int(ch["sampler"])))

    fps_f = max(1.0, min(60.0, float(fps)))
    n_frames = max(2, min(int(max_frames), max(2, int(round(max(0.05, duration_s) * fps_f)) + 1)))
    timestamps = np.linspace(0.0, duration_s, n_frames, endpoint=False if duration_s > 0 else True)

    # Decompose base node TRS + morph weights
    base_trs: list[dict[str, Any]] = []
    for nd in nodes:
        t_vec = np.asarray(nd.get("translation", [0.0, 0.0, 0.0]), dtype=np.float64)
        r_vec = np.asarray(nd.get("rotation", [0.0, 0.0, 0.0, 1.0]), dtype=np.float64)
        s_vec = np.asarray(nd.get("scale", [1.0, 1.0, 1.0]), dtype=np.float64)
        m_raw = nd.get("matrix")
        base_trs.append(
            {
                "matrix": np.asarray(m_raw, dtype=np.float64).reshape((4, 4), order="F") if m_raw is not None else None,
                "translation": t_vec,
                "rotation": r_vec,
                "scale": s_vec,
                "weights": list(nd.get("weights") or []),
            }
        )

    # Determine scene root nodes
    scenes = gltf.get("scenes") or []
    scene_idx = int(gltf.get("scene", 0))
    if scenes and 0 <= scene_idx < len(scenes):
        roots = [int(i) for i in (scenes[scene_idx].get("nodes") or [])]
    else:
        child_set = {int(c) for nd in nodes for c in (nd.get("children") or [])}
        roots = [i for i in range(n_nodes) if i not in child_set]

    # Pre-decode skin inverseBindMatrices
    skin_ibms: list[np.ndarray] = []
    for sk in skins:
        joints = sk.get("joints") or []
        if sk.get("inverseBindMatrices") is not None:
            raw_ibm = _decode_accessor(gltf, buffers, int(sk["inverseBindMatrices"])).astype(np.float64)
            ibms = np.asarray([m.reshape((4, 4), order="F") for m in raw_ibm], dtype=np.float64)
        else:
            ibms = np.broadcast_to(np.eye(4, dtype=np.float64), (len(joints), 4, 4)).copy()
        skin_ibms.append(ibms)

    def _compute_world_matrices(t_sec: float) -> tuple[list[np.ndarray], list[np.ndarray]]:
        cur_t = [b["translation"].copy() for b in base_trs]
        cur_r = [b["rotation"].copy() for b in base_trs]
        cur_s = [b["scale"].copy() for b in base_trs]
        cur_w = [list(b["weights"]) for b in base_trs]
        overridden = [False] * n_nodes

        for n_idx, path_name, smp_idx in channels:
            if not (0 <= n_idx < n_nodes) or not (0 <= smp_idx < len(decoded_samplers)):
                continue
            ts, vs, interp = decoded_samplers[smp_idx]
            val = _sample_gltf_channel(ts, vs, t_sec, interp, path_name)
            if path_name == "translation":
                cur_t[n_idx] = val.reshape(3)
                overridden[n_idx] = True
            elif path_name == "rotation":
                cur_r[n_idx] = val.reshape(4)
                overridden[n_idx] = True
            elif path_name == "scale":
                cur_s[n_idx] = val.reshape(3)
                overridden[n_idx] = True
            elif path_name == "weights":
                cur_w[n_idx] = [float(x) for x in val.reshape(-1)]

        local_mats: list[np.ndarray] = []
        for i in range(n_nodes):
            if (not overridden[i]) and base_trs[i]["matrix"] is not None:
                local_mats.append(base_trs[i]["matrix"].copy())
            else:
                m_t = np.eye(4, dtype=np.float64)
                m_t[:3, 3] = cur_t[i]
                m_r = _quat_to_mat4(cur_r[i].tolist())
                m_s = np.diag([cur_s[i][0], cur_s[i][1], cur_s[i][2], 1.0])
                local_mats.append(m_t @ m_r @ m_s)

        world_mats = [np.eye(4, dtype=np.float64) for _ in range(n_nodes)]
        visited = [False] * n_nodes

        def _dfs(idx: int, parent_m: np.ndarray, depth: int = 0) -> None:
            if depth > MAX_GLTF_NODE_DEPTH or not (0 <= idx < n_nodes) or visited[idx]:
                return
            visited[idx] = True
            wm = parent_m @ local_mats[idx]
            world_mats[idx] = wm
            for ch_i in nodes[idx].get("children") or []:
                _dfs(int(ch_i), wm, depth + 1)

        ident = np.eye(4, dtype=np.float64)
        for r_i in roots:
            _dfs(r_i, ident, 0)
        for i in range(n_nodes):
            if not visited[i]:
                _dfs(i, ident, 0)

        return world_mats, [np.asarray(w, dtype=np.float64) for w in cur_w]

    frames_out: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []
    all_mins: list[np.ndarray] = []
    all_maxs: list[np.ndarray] = []

    for t_sec in timestamps:
        world_mats, node_weights = _compute_world_matrices(float(t_sec))
        frame_v: list[np.ndarray] = []
        frame_f: list[np.ndarray] = []
        frame_c: list[np.ndarray] = []
        v_off = 0

        for ni, nd in enumerate(nodes):
            mesh_idx = nd.get("mesh")
            if mesh_idx is None or not (0 <= int(mesh_idx) < len(meshes)):
                continue
            mesh = meshes[int(mesh_idx)]
            wm = world_mats[ni]
            skin_idx = nd.get("skin")
            joint_mats: np.ndarray | None = None
            if skin_idx is not None and 0 <= int(skin_idx) < len(skins):
                sk = skins[int(skin_idx)]
                joints = [int(j) for j in (sk.get("joints") or [])]
                ibms = skin_ibms[int(skin_idx)]
                inv_mesh_w = np.linalg.inv(wm) if abs(float(np.linalg.det(wm))) > 1e-12 else np.eye(4)
                jm_list = [inv_mesh_w @ world_mats[j] @ ibms[k] for k, j in enumerate(joints)]
                joint_mats = np.asarray(jm_list, dtype=np.float64) if jm_list else None

            mw = node_weights[ni]
            if mw.size == 0 and mesh.get("weights"):
                mw = np.asarray(mesh["weights"], dtype=np.float64)

            for prim in mesh.get("primitives") or []:
                attrs = prim.get("attributes") or {}
                if "POSITION" not in attrs:
                    continue
                pos = _decode_accessor(gltf, buffers, int(attrs["POSITION"])).astype(np.float64)
                if pos.ndim != 2 or pos.shape[1] != 3 or pos.shape[0] == 0:
                    continue

                # Morph targets (blend shapes)
                targets = prim.get("targets") or []
                for ti, tgt in enumerate(targets):
                    if ti < mw.size and abs(float(mw[ti])) > 1e-8 and isinstance(tgt, dict) and "POSITION" in tgt:
                        delta = _decode_accessor(gltf, buffers, int(tgt["POSITION"])).astype(np.float64)
                        if delta.shape == pos.shape:
                            pos = pos + float(mw[ti]) * delta

                # Linear Blend Skinning (4 or 8 bone weights)
                if joint_mats is not None and "JOINTS_0" in attrs and "WEIGHTS_0" in attrs:
                    j0 = _decode_accessor(gltf, buffers, int(attrs["JOINTS_0"])).astype(np.int64)
                    w0 = _decode_accessor(gltf, buffers, int(attrs["WEIGHTS_0"])).astype(np.float64)
                    if "JOINTS_1" in attrs and "WEIGHTS_1" in attrs:
                        j1 = _decode_accessor(gltf, buffers, int(attrs["JOINTS_1"])).astype(np.int64)
                        w1 = _decode_accessor(gltf, buffers, int(attrs["WEIGHTS_1"])).astype(np.float64)
                        j_all = np.concatenate([j0, j1], axis=1)
                        w_all = np.concatenate([w0, w1], axis=1)
                    else:
                        j_all = j0
                        w_all = w0
                    w_sum = np.sum(w_all, axis=1, keepdims=True)
                    w_norm = np.where(w_sum > 1e-8, w_all / np.maximum(w_sum, 1e-8), 0.0)
                    j_clip = np.clip(j_all, 0, joint_mats.shape[0] - 1)
                    # Vectorized LBS: M_skin[v] = sum_k w_norm[v, k] * joint_mats[j_clip[v, k]]
                    m_skin = np.einsum("vk,vkij->vij", w_norm, joint_mats[j_clip])
                    pos_h = np.concatenate([pos, np.ones((pos.shape[0], 1), dtype=np.float64)], axis=1)
                    pos = np.einsum("vij,vj->vi", m_skin, pos_h)[:, :3]

                # Transform to world space (glTF Y-up) and convert to VoxelStack Z-up: (x, -z, y)
                pos_w = (pos @ wm[:3, :3].T) + wm[:3, 3][None, :]
                pos_vs = np.stack([pos_w[:, 0], -pos_w[:, 2], pos_w[:, 1]], axis=-1).astype(np.float32)

                raw_idx = _decode_accessor(gltf, buffers, int(prim["indices"])) if prim.get("indices") is not None else None
                faces = _triangulate_primitive_indices(raw_idx, int(pos_vs.shape[0]), int(prim.get("mode", 4)))
                if faces.shape[0] == 0:
                    continue

                # Vertex color or material baseColorFactor
                if "COLOR_0" in attrs:
                    c_raw = _decode_accessor(gltf, buffers, int(attrs["COLOR_0"])).astype(np.float32)
                    c_lin = c_raw[:, :3] if c_raw.ndim == 2 and c_raw.shape[1] >= 3 else np.full((pos_vs.shape[0], 3), 0.65, dtype=np.float32)
                    if c_lin.max() > 1.01:
                        c_u8 = np.clip(np.round(c_lin), 0, 255).astype(np.uint8)
                    else:
                        # Linear -> sRGB u8
                        c_s = np.where(c_lin <= 0.0031308, c_lin * 12.92, 1.055 * np.power(np.maximum(c_lin, 0.0), 1.0 / 2.4) - 0.055)
                        c_u8 = np.clip(np.round(np.clip(c_s, 0.0, 1.0) * 255.0), 0, 255).astype(np.uint8)
                else:
                    rgb_f = (0.65, 0.68, 0.72)
                    mat_i = prim.get("material")
                    if mat_i is not None and 0 <= int(mat_i) < len(materials):
                        bcf = (materials[int(mat_i)].get("pbrMetallicRoughness") or {}).get("baseColorFactor")
                        if isinstance(bcf, (list, tuple)) and len(bcf) >= 3:
                            rgb_f = (float(bcf[0]), float(bcf[1]), float(bcf[2]))
                    c_u8 = np.broadcast_to(
                        np.clip(np.round(np.asarray(rgb_f, dtype=np.float32) * 255.0), 0, 255).astype(np.uint8),
                        (pos_vs.shape[0], 3),
                    ).copy()

                frame_v.append(pos_vs)
                frame_f.append(faces + v_off)
                frame_c.append(c_u8)
                v_off += int(pos_vs.shape[0])

        if not frame_v:
            raise ValueError(f"Animation frame at t={t_sec:.3f}s produced 0 triangles.")
        fv = np.concatenate(frame_v, axis=0)
        ff = np.concatenate(frame_f, axis=0)
        fc = np.concatenate(frame_c, axis=0)
        all_mins.append(fv.min(axis=0))
        all_maxs.append(fv.max(axis=0))
        frames_out.append((fv, ff, fc))

    global_min = np.min(np.stack(all_mins, axis=0), axis=0)
    global_max = np.max(np.stack(all_maxs, axis=0), axis=0)
    return {
        "clip_name": clip_name,
        "clip_index": sel_idx,
        "fps": fps_f,
        "duration_s": float(duration_s),
        "frame_count": len(frames_out),
        "frames": frames_out,
        "global_min": global_min,
        "global_max": global_max,
    }


def voxelize_glb_animation_to_vsvox(
    glb_path: str | os.PathLike[str],
    out_dir: str | os.PathLike[str],
    *,
    animation_clip: str | int = 0,
    fps: float = 12.0,
    target_max_dim: int = 32,
    asset_id: str | None = None,
    ao_strength: float = 0.35,
) -> dict[str, Any]:
    """Sample a skinned/morphed glTF 2.0 animation clip and voxelize all frames into a multi-frame `.vsvox`."""
    from .csg_voxel import CompiledCsgPart, compiled_csg_to_vsvox_bytes
    from .vsvox import write_vsvox_file, write_vsvox_manifest

    gp = Path(glb_path).expanduser().resolve()
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)
    aid = "".join(c if (c.isalnum() or c in ("_", "-")) else "_" for c in str(asset_id or gp.stem)).strip("_") or "anim_glb"

    sampled = sample_glb_skinned_frames(gp, animation_clip=animation_clip, fps=fps)
    gmin = sampled["global_min"]
    gmax = sampled["global_max"]
    span = np.maximum(gmax - gmin, 1e-4)
    max_span = float(span.max())
    dim_cap = max(8, min(96, int(target_max_dim)))
    W = max(4, int(round(dim_cap * float(span[0]) / max_span)))
    D = max(4, int(round(dim_cap * float(span[1]) / max_span)))
    Z = max(4, int(round(dim_cap * float(span[2]) / max_span)))

    compiled_frames: list[dict[str, Any]] = []
    for verts, faces, vcols in sampled["frames"]:
        occ = voxelize_mesh_to_grid(verts, faces, gmin, gmax, (Z, D, W))
        # Assign per-voxel color via nearest vertex centroid of each occupied voxel
        rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
        zz, yy, xx = np.nonzero(occ)
        if zz.size > 0:
            # Map occupied voxel centers back to mesh world coords
            vx_c = gmin[0] + (xx.astype(np.float32) + 0.5) * (span[0] / float(W))
            vy_c = gmin[1] + (yy.astype(np.float32) + 0.5) * (span[1] / float(D))
            vz_c = gmin[2] + (zz.astype(np.float32) + 0.5) * (span[2] / float(Z))
            pts = np.stack([vx_c, vy_c, vz_c], axis=-1)
            # Chunked nearest-vertex color lookup
            out_cols = np.empty((pts.shape[0], 3), dtype=np.uint8)
            chunk = 512
            for i0 in range(0, pts.shape[0], chunk):
                sub = pts[i0 : i0 + chunk]
                d2 = np.sum((sub[:, None, :] - verts[None, :, :]) ** 2, axis=2)
                out_cols[i0 : i0 + chunk] = vcols[np.argmin(d2, axis=1)]
            rgb[zz, yy, xx] = out_cols
        compiled_frames.append(
            {
                "occ": occ,
                "rgb": rgb,
                "team_mask": np.zeros((Z, D, W), dtype=np.float32),
                "emissive_mask": np.zeros((Z, D, W), dtype=np.float32),
                "material_ids": np.full((Z, D, W), -1, dtype=np.int16),
            }
        )

    f0 = compiled_frames[0]
    part = CompiledCsgPart(
        part_id=aid,
        parent_id=None,
        parent_idx=-1,
        occ=f0["occ"],
        rgb=f0["rgb"],
        albedo_ao_rgb=None,
        color_tag_ids=np.zeros((Z, D, W), dtype=np.int16),
        color_tag_names=[aid],
        team_mask=f0["team_mask"],
        emissive_mask=f0["emissive_mask"],
        material_ids=f0["material_ids"],
        pivot_xyz=(float(W) * 0.5, float(D) * 0.5, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        extra_frames=compiled_frames[1:],
    )
    clip_id = "".join(c if (c.isalnum() or c in ("_", "-")) else "_" for c in sampled["clip_name"]).strip("_") or "anim"
    bundle = {
        "asset_id": aid,
        "canonical_dz": 1.0,
        "parts": [part],
        "sockets": [],
        "clips": [
            {
                "id": clip_id,
                "start": 0,
                "count": len(compiled_frames),
                "fps": float(sampled["fps"]),
                "loop": True,
                "shadow_stride": 1,
            }
        ],
    }
    vs_bytes = compiled_csg_to_vsvox_bytes(
        bundle, ao_strength=float(ao_strength), precompute_df="on", has_true_underside=True
    )
    vs_path = write_vsvox_file(out_path / f"{aid}.vsvox", vs_bytes)
    manifest = write_vsvox_manifest(vs_path, vs_bytes)

    return {
        "ok": True,
        "asset_id": aid,
        "clip_name": sampled["clip_name"],
        "fps": float(sampled["fps"]),
        "frame_count": len(compiled_frames),
        "dims_wdz": [int(W), int(D), int(Z)],
        "vsvox_path": str(vs_path),
        "manifest": manifest,
    }
