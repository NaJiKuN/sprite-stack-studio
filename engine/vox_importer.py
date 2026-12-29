"""Pure-Python MagicaVoxel (.vox) binary importer, scene-graph assembler, and thumbnail renderer."""

from __future__ import annotations

import struct
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .mesh_voxelizer import synthesize_orthographic_view_bundle
from .types import ViewBundle


def _build_default_vox_palette() -> np.ndarray:
    """Build the official 256-entry MagicaVoxel default RGBA palette.

    Entry 0 is unused/transparent (0, 0, 0, 0); entries 1..255 correspond
    to voxel color indices 1..255.
    """
    entries: list[tuple[int, int, int, int]] = [(0, 0, 0, 0)]
    cube_levels = (255, 204, 153, 102, 51, 0)
    for r in cube_levels:
        for g in cube_levels:
            for b in cube_levels:
                if (r, g, b) != (0, 0, 0):
                    entries.append((r, g, b, 255))

    ramp_levels = (238, 221, 187, 170, 136, 119, 85, 68, 34, 17)
    for v in ramp_levels:
        entries.append((v, 0, 0, 255))
    for v in ramp_levels:
        entries.append((0, v, 0, 255))
    for v in ramp_levels:
        entries.append((0, 0, v, 255))
    for v in ramp_levels:
        entries.append((v, v, v, 255))

    return np.asarray(entries, dtype=np.uint8)


DEFAULT_VOX_PALETTE: np.ndarray = _build_default_vox_palette()

MAX_VOX_EXTENT = 256
MAX_VOX_VOLUME = 256 * 256 * 256
MAX_VOX_CHILDREN = 4096
MAX_VOX_GRAPH_DEPTH = 128


def _read_vox_string(buf: memoryview, pos: int) -> tuple[str, int]:
    if pos + 4 > len(buf):
        raise ValueError("Unexpected EOF reading VOX STRING length")
    (length,) = struct.unpack_from("<i", buf, pos)
    pos += 4
    if length < 0 or pos + length > len(buf):
        raise ValueError(f"Invalid VOX STRING length: {length}")
    text = bytes(buf[pos : pos + length]).decode("utf-8", errors="replace")
    return text, pos + length


def _read_vox_dict(buf: memoryview, pos: int) -> tuple[dict[str, str], int]:
    if pos + 4 > len(buf):
        raise ValueError("Unexpected EOF reading VOX DICT count")
    (count,) = struct.unpack_from("<i", buf, pos)
    pos += 4
    if count < 0:
        raise ValueError(f"Invalid VOX DICT pair count: {count}")
    out: dict[str, str] = {}
    for _ in range(count):
        key, pos = _read_vox_string(buf, pos)
        val, pos = _read_vox_string(buf, pos)
        out[key] = val
    return out, pos


def _iter_chunks(buf: memoryview, start: int, end: int):
    pos = start
    while pos < end:
        if pos + 12 > end:
            raise ValueError("Truncated VOX chunk header")
        chunk_id = bytes(buf[pos : pos + 4])
        content_size, children_size = struct.unpack_from("<II", buf, pos + 4)
        pos += 12
        if pos + content_size + children_size > end:
            raise ValueError(f"Truncated VOX chunk {chunk_id!r}")
        content = buf[pos : pos + content_size]
        pos += content_size
        children = buf[pos : pos + children_size]
        pos += children_size
        yield chunk_id, content, children


def decode_vox_rotation(r_byte: int) -> np.ndarray:
    """Decode MagicaVoxel 1-byte `_r` rotation bitfield into a 3x3 int32 matrix."""
    r = int(r_byte) & 0xFF
    row0_idx = r & 3
    row1_idx = (r >> 2) & 3
    row2_idx = 3 - row0_idx - row1_idx
    if row0_idx > 2 or row1_idx > 2 or row0_idx == row1_idx or row2_idx not in (0, 1, 2):
        return np.eye(3, dtype=np.int32)
    sign0 = -1 if ((r >> 4) & 1) else 1
    sign1 = -1 if ((r >> 5) & 1) else 1
    sign2 = -1 if ((r >> 6) & 1) else 1
    mat = np.zeros((3, 3), dtype=np.int32)
    mat[0, row0_idx] = sign0
    mat[1, row1_idx] = sign1
    mat[2, row2_idx] = sign2
    return mat


def _parse_int_vec3(raw: str | None) -> np.ndarray:
    if not raw:
        return np.zeros(3, dtype=np.int32)
    parts = str(raw).strip().split()
    if len(parts) < 3:
        return np.zeros(3, dtype=np.int32)
    try:
        return np.asarray([int(parts[0]), int(parts[1]), int(parts[2])], dtype=np.int32)
    except ValueError:
        return np.zeros(3, dtype=np.int32)


def _parse_float(raw: str | None, default: float = 0.0) -> float:
    if raw is None or raw == "":
        return float(default)
    try:
        return float(raw)
    except (TypeError, ValueError):
        return float(default)


def parse_vox_file(path_or_bytes: str | Path | bytes) -> dict[str, Any]:
    """Parse a MagicaVoxel `.vox` binary file into assembled VoxelStack-aligned arrays.

    Coordinate mapping:
        MagicaVoxel `(x=right, y=front->back, z=up)` -> VoxelStack `(Z, D, W)`:
        - `z_vs = z_mv - z_min` (`0` bottom .. `Z-1` top)
        - `y_vs = y_max - y_mv` (`0` BACK .. `D-1` FRONT)
        - `x_vs = x_mv - x_min` (`0` LEFT .. `W-1` RIGHT)
    """
    if isinstance(path_or_bytes, (bytes, bytearray, memoryview)):
        raw = bytes(path_or_bytes)
    else:
        raw = Path(path_or_bytes).read_bytes()

    if len(raw) < 20 or raw[:4] != b"VOX ":
        raise ValueError("Not a valid MagicaVoxel .vox file (missing 'VOX ' header)")
    (version,) = struct.unpack_from("<i", raw, 4)
    if version < 100:
        raise ValueError(f"Unsupported .vox format version: {version}")

    mv = memoryview(raw)
    main_children: memoryview | None = None
    for cid, _content, children in _iter_chunks(mv, 8, len(mv)):
        if cid == b"MAIN":
            main_children = children
            break
    if main_children is None:
        raise ValueError("Invalid .vox file: missing MAIN container chunk")

    models: list[dict[str, Any]] = []
    pending_size: tuple[int, int, int] | None = None
    palette = DEFAULT_VOX_PALETTE.copy()
    emissive_by_index = np.zeros(256, dtype=np.float32)

    trn_nodes: dict[int, dict[str, Any]] = {}
    grp_nodes: dict[int, dict[str, Any]] = {}
    shp_nodes: dict[int, dict[str, Any]] = {}
    hidden_layers: set[int] = set()
    child_ids: set[int] = set()

    def _visit_chunks(buf: memoryview) -> None:
        nonlocal pending_size
        for cid, content, children in _iter_chunks(buf, 0, len(buf)):
            if cid == b"SIZE":
                if pending_size is not None:
                    models.append(
                        {"size": pending_size, "voxels": np.zeros((0, 4), dtype=np.uint8)}
                    )
                if len(content) < 12:
                    raise ValueError("Invalid SIZE chunk")
                sx, sy, sz = struct.unpack_from("<iii", content, 0)
                pending_size = (max(1, int(sx)), max(1, int(sy)), max(1, int(sz)))

            elif cid == b"XYZI":
                if len(content) < 4:
                    raise ValueError("Invalid XYZI chunk")
                (num_vox,) = struct.unpack_from("<I", content, 0)
                if 4 + num_vox * 4 > len(content):
                    raise ValueError("Truncated XYZI voxel payload")
                arr = np.frombuffer(content[4 : 4 + num_vox * 4], dtype=np.uint8).reshape((-1, 4))
                if pending_size is None:
                    sx = int(arr[:, 0].max()) + 1 if arr.size else 1
                    sy = int(arr[:, 1].max()) + 1 if arr.size else 1
                    sz = int(arr[:, 2].max()) + 1 if arr.size else 1
                    size_tuple = (sx, sy, sz)
                else:
                    size_tuple = pending_size
                    pending_size = None
                models.append({"size": size_tuple, "voxels": arr.copy()})

            elif cid == b"RGBA":
                if len(content) >= 1024:
                    rgba_tbl = np.frombuffer(content[:1024], dtype=np.uint8).reshape((256, 4))
                    palette[1:256] = rgba_tbl[:255]

            elif cid == b"MATL":
                if len(content) >= 8:
                    (mat_id,) = struct.unpack_from("<i", content, 0)
                    props, _ = _read_vox_dict(content, 4)
                    if 1 <= mat_id <= 255 and props.get("_type") == "_emit":
                        emit_val = _parse_float(props.get("_emit"), default=1.0)
                        flux_val = _parse_float(props.get("_flux"), default=0.0)
                        if emit_val > 0.0:
                            strength = float(
                                np.clip(emit_val * (1.0 + 0.5 * max(0.0, flux_val)), 0.0, 1.0)
                            )
                            emissive_by_index[mat_id] = strength

            elif cid == b"LAYR":
                if len(content) >= 8:
                    (layer_id,) = struct.unpack_from("<i", content, 0)
                    attrs, _ = _read_vox_dict(content, 4)
                    if attrs.get("_hidden") == "1":
                        hidden_layers.add(int(layer_id))

            elif cid == b"nTRN":
                if len(content) < 4:
                    raise ValueError("Truncated VOX nTRN chunk")
                (node_id,) = struct.unpack_from("<i", content, 0)
                attrs, pos = _read_vox_dict(content, 4)
                if pos + 16 > len(content):
                    raise ValueError("Truncated VOX nTRN chunk header")
                child_id, _reserved, layer_id, num_frames = struct.unpack_from("<iiii", content, pos)
                pos += 16
                if num_frames < 0 or num_frames > MAX_VOX_CHILDREN:
                    raise ValueError(f"Invalid VOX nTRN num_frames={num_frames} (max {MAX_VOX_CHILDREN})")
                frames: list[dict[str, str]] = []
                for _ in range(num_frames):
                    fdict, pos = _read_vox_dict(content, pos)
                    frames.append(fdict)
                trn_nodes[int(node_id)] = {
                    "attrs": attrs,
                    "child_id": int(child_id),
                    "layer_id": int(layer_id),
                    "frames": frames,
                }
                child_ids.add(int(child_id))

            elif cid == b"nGRP":
                if len(content) < 4:
                    raise ValueError("Truncated VOX nGRP chunk")
                (node_id,) = struct.unpack_from("<i", content, 0)
                attrs, pos = _read_vox_dict(content, 4)
                if pos + 4 > len(content):
                    raise ValueError("Truncated VOX nGRP child count")
                (num_children,) = struct.unpack_from("<i", content, pos)
                pos += 4
                remaining = len(content) - pos
                if num_children < 0 or num_children > MAX_VOX_CHILDREN or num_children * 4 > remaining:
                    raise ValueError(
                        f"Invalid VOX nGRP num_children={num_children} (max {MAX_VOX_CHILDREN}, remaining={remaining}B)"
                    )
                children_list = list(struct.unpack_from(f"<{num_children}i", content, pos))
                grp_nodes[int(node_id)] = {
                    "attrs": attrs,
                    "children": [int(c) for c in children_list],
                }
                child_ids.update(int(c) for c in children_list)

            elif cid == b"nSHP":
                if len(content) < 4:
                    raise ValueError("Truncated VOX nSHP chunk")
                (node_id,) = struct.unpack_from("<i", content, 0)
                attrs, pos = _read_vox_dict(content, 4)
                if pos + 4 > len(content):
                    raise ValueError("Truncated VOX nSHP model count")
                (num_models,) = struct.unpack_from("<i", content, pos)
                pos += 4
                remaining = len(content) - pos
                if num_models < 0 or num_models > MAX_VOX_CHILDREN or num_models * 8 > remaining:
                    raise ValueError(
                        f"Invalid VOX nSHP num_models={num_models} (max {MAX_VOX_CHILDREN}, remaining={remaining}B)"
                    )
                shp_models: list[tuple[int, dict[str, str]]] = []
                for _ in range(num_models):
                    if pos + 4 > len(content):
                        raise ValueError("Truncated VOX nSHP model id")
                    (mid,) = struct.unpack_from("<i", content, pos)
                    pos += 4
                    mattrs, pos = _read_vox_dict(content, pos)
                    shp_models.append((int(mid), mattrs))
                shp_nodes[int(node_id)] = {
                    "attrs": attrs,
                    "models": shp_models,
                }

            if len(children) > 0:
                _visit_chunks(children)

    _visit_chunks(main_children)
    if pending_size is not None:
        models.append({"size": pending_size, "voxels": np.zeros((0, 4), dtype=np.uint8)})

    if not models:
        raise ValueError("VOX file contains no SIZE/XYZI model chunks")

    placements: list[tuple[int, np.ndarray, np.ndarray, bool]] = []
    has_scene_graph = bool(trn_nodes or grp_nodes or shp_nodes)

    if has_scene_graph:
        all_nodes = set(trn_nodes) | set(grp_nodes) | set(shp_nodes)
        roots = [0] if 0 in all_nodes else sorted(all_nodes - child_ids)
        if not roots:
            roots = [min(all_nodes)]

        def _traverse(
            node_id: int,
            r_mat: np.ndarray,
            t_vec: np.ndarray,
            visited: set[int],
            depth: int = 0,
        ) -> None:
            if depth > MAX_VOX_GRAPH_DEPTH:
                raise ValueError(
                    f"VOX scene graph depth exceeds maximum ({MAX_VOX_GRAPH_DEPTH})"
                )
            if node_id in visited:
                return
            next_visited = visited | {node_id}

            if node_id in trn_nodes:
                node = trn_nodes[node_id]
                if node["attrs"].get("_hidden") == "1" or node["layer_id"] in hidden_layers:
                    return
                frame0 = node["frames"][0] if node["frames"] else {}
                t_local = _parse_int_vec3(frame0.get("_t"))
                if "_r" in frame0:
                    try:
                        r_local = decode_vox_rotation(int(frame0["_r"]))
                    except ValueError:
                        r_local = np.eye(3, dtype=np.int32)
                else:
                    r_local = np.eye(3, dtype=np.int32)
                r_next = r_mat @ r_local
                t_next = t_vec + (r_mat @ t_local)
                _traverse(node["child_id"], r_next, t_next, next_visited, depth + 1)

            elif node_id in grp_nodes:
                node = grp_nodes[node_id]
                if node["attrs"].get("_hidden") == "1":
                    return
                for cid in node["children"]:
                    _traverse(cid, r_mat, t_vec, next_visited, depth + 1)

            elif node_id in shp_nodes:
                node = shp_nodes[node_id]
                if node["attrs"].get("_hidden") == "1":
                    return
                for mid, _mattrs in node["models"]:
                    if 0 <= mid < len(models):
                        placements.append((mid, r_mat, t_vec, True))

        for root_id in roots:
            _traverse(root_id, np.eye(3, dtype=np.int32), np.zeros(3, dtype=np.int32), set())
    else:
        placements.append((0, np.eye(3, dtype=np.int32), np.zeros(3, dtype=np.int32), False))

    world_coords_list: list[np.ndarray] = []
    world_cidx_list: list[np.ndarray] = []

    for mid, r_mat, t_vec, use_center_origin in placements:
        model = models[mid]
        vox = model["voxels"]
        if vox.shape[0] == 0:
            continue
        cidx = vox[:, 3]
        valid = cidx > 0
        if not np.any(valid):
            continue
        xyz = vox[valid, :3].astype(np.int32)
        cidx = cidx[valid]

        if use_center_origin:
            size_arr = np.asarray(model["size"], dtype=np.int32)
            rot_size = np.abs(r_mat) @ size_arr
            centered = xyz.astype(np.float64) + 0.5 - (size_arr.astype(np.float64) * 0.5)
            rot_centered = centered @ r_mat.T
            world_xyz = (
                np.round(rot_centered + (rot_size.astype(np.float64) * 0.5) - 0.5).astype(np.int32)
                - (rot_size // 2)
                + t_vec[None, :]
            )
        else:
            world_xyz = xyz + t_vec[None, :]

        world_coords_list.append(world_xyz)
        world_cidx_list.append(cidx)

    if not world_coords_list:
        raise ValueError("VOX file contains no occupied voxels")

    all_xyz = np.concatenate(world_coords_list, axis=0)
    all_cidx = np.concatenate(world_cidx_list, axis=0)

    x_min, y_min, z_min = (int(v) for v in all_xyz.min(axis=0).tolist())
    x_max, y_max, z_max = (int(v) for v in all_xyz.max(axis=0).tolist())

    W = x_max - x_min + 1
    D = y_max - y_min + 1
    Z = z_max - z_min + 1
    if W <= 0 or D <= 0 or Z <= 0 or max(W, D, Z) > MAX_VOX_EXTENT or (W * D * Z) > MAX_VOX_VOLUME:
        raise ValueError(
            f"VOX assembled scene bounds exceed cap ({W}x{D}x{Z}, max {MAX_VOX_EXTENT} per axis)"
        )

    zz = all_xyz[:, 2] - int(z_min)
    yy = int(y_max) - all_xyz[:, 1]
    xx = all_xyz[:, 0] - int(x_min)

    occ = np.zeros((Z, D, W), dtype=bool)
    color_idx_grid = np.zeros((Z, D, W), dtype=np.uint8)
    occ[zz, yy, xx] = True
    color_idx_grid[zz, yy, xx] = all_cidx

    base_rgb = np.zeros((Z, D, W, 3), dtype=np.float32)
    base_rgb[occ] = palette[color_idx_grid[occ], :3].astype(np.float32) / np.float32(255.0)

    emissive_override = np.zeros((Z, D, W), dtype=np.float32)
    if np.any(emissive_by_index > 0.0):
        emissive_override[occ] = emissive_by_index[color_idx_grid[occ]]

    return {
        "version": int(version),
        "occ": occ,
        "base_rgb": base_rgb,
        "emissive_override": emissive_override,
        "palette": palette,
        "emissive_by_index": emissive_by_index,
        "orig_size": (W, D, Z),
        "model_count": len(models),
    }


def resample_vox_volume(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    emissive_override: np.ndarray | None,
    target_z: int,
    target_d: int,
    target_w: int,
) -> tuple[np.ndarray, np.ndarray, np.ndarray | None]:
    """Nearest-neighbor 3D voxel grid resampling preserving crisp colors and emissive flags."""
    src_z, src_d, src_w = occ.shape
    tz = max(1, int(target_z))
    td = max(1, int(target_d))
    tw = max(1, int(target_w))
    if (tz, td, tw) == (src_z, src_d, src_w):
        return occ, base_rgb, emissive_override

    iz = np.clip(
        np.floor((np.arange(tz, dtype=np.float32) + 0.5) * (src_z / float(tz))).astype(np.int32),
        0,
        src_z - 1,
    )
    iy = np.clip(
        np.floor((np.arange(td, dtype=np.float32) + 0.5) * (src_d / float(td))).astype(np.int32),
        0,
        src_d - 1,
    )
    ix = np.clip(
        np.floor((np.arange(tw, dtype=np.float32) + 0.5) * (src_w / float(tw))).astype(np.int32),
        0,
        src_w - 1,
    )

    occ_out = occ[iz][:, iy][:, :, ix].copy()
    rgb_out = base_rgb[iz][:, iy][:, :, ix].copy()
    em_out = (
        None
        if emissive_override is None
        else emissive_override[iz][:, iy][:, :, ix].copy()
    )
    return occ_out, rgb_out, em_out


def synthesize_vox_view_bundle(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    orig_W: int,
    orig_D: int,
    orig_H: int,
    scale_used: float = 1.0,
) -> ViewBundle:
    """Synthesize an aligned 4-view orthographic ViewBundle directly from `(occ, base_rgb)`."""
    color_rgba = np.zeros(occ.shape + (4,), dtype=np.uint8)
    if occ.any():
        color_rgba[occ, :3] = np.clip(np.round(base_rgb[occ] * 255.0), 0.0, 255.0).astype(np.uint8)
        color_rgba[occ, 3] = 255
    return synthesize_orthographic_view_bundle(
        occ,
        color_rgba,
        orig_W=int(orig_W),
        orig_D=int(orig_D),
        orig_H=int(orig_H),
        scale_used=float(scale_used),
    )


def synthesize_four_view_strip(vb: ViewBundle) -> Image.Image:
    """Pack a ViewBundle's [TOP, SIDE, FRONT, BACK] into a horizontal 4-column RGBA strip."""
    cell_w = max(1, *(int(v.shape[1]) for v in vb.views))
    cell_h = max(1, *(int(v.shape[0]) for v in vb.views))
    strip = np.zeros((cell_h, cell_w * 4, 4), dtype=np.uint8)
    for idx, view in enumerate(vb.views[:4]):
        vh, vw = view.shape[:2]
        ox = idx * cell_w + (cell_w - vw) // 2
        oy = cell_h - vh if idx > 0 else (cell_h - vh) // 2
        strip[oy : oy + vh, ox : ox + vw] = view
    return Image.fromarray(strip, mode="RGBA")


def load_vox_volume(
    path: str | Path,
    target_footprint_px: int = 0,
    quality: str = "bake",
    mirror_x: bool = False,
    max_dim: int = 224,
) -> dict[str, Any]:
    """Load a `.vox` file, apply optional Target Footprint / Draft / max_dim scaling and pre-shade mirror_x,
    and synthesize a 4-view `ViewBundle`.
    """
    parsed = parse_vox_file(path)
    occ: np.ndarray = parsed["occ"]
    base_rgb: np.ndarray = parsed["base_rgb"]
    emissive_override: np.ndarray = parsed["emissive_override"]
    orig_W, orig_D, orig_H = parsed["orig_size"]

    q_mode = str(quality or "bake").strip().lower()
    raw_fp = int(round(float(target_footprint_px or 0)))
    target_fp = max(16, min(512, raw_fp)) if raw_fp > 0 else 0
    cap_dim = int(max_dim) if int(max_dim or 0) > 0 else 0

    if target_fp > 0:
        fp_scale = float(target_fp) / float(max(1, orig_W, orig_D))
        is_draft_down = q_mode == "draft" and target_fp > 112
        scale_used = fp_scale * 0.5 if is_draft_down else fp_scale
        tW = max(2, int(round(orig_W * scale_used)))
        tD = max(2, int(round(orig_D * scale_used)))
        tH = max(2, int(round(orig_H * scale_used)))
        if not is_draft_down:
            if orig_W >= orig_D:
                tW = target_fp
            else:
                tD = target_fp
    else:
        scale_used = 0.5 if (q_mode == "draft" and max(orig_W, orig_D) > 112) else 1.0
        tW = max(1, int(round(orig_W * scale_used)))
        tD = max(1, int(round(orig_D * scale_used)))
        tH = max(1, int(round(orig_H * scale_used)))

    if cap_dim > 0 and max(tW, tD, tH) > cap_dim:
        cap_ratio = float(cap_dim) / float(max(tW, tD, tH))
        scale_used *= cap_ratio
        tW = max(1, int(round(orig_W * scale_used)))
        tD = max(1, int(round(orig_D * scale_used)))
        tH = max(1, int(round(orig_H * scale_used)))

    if (tH, tD, tW) != occ.shape:
        occ, base_rgb, res_em = resample_vox_volume(occ, base_rgb, emissive_override, tH, tD, tW)
        emissive_override = res_em if res_em is not None else np.zeros((tH, tD, tW), dtype=np.float32)

    if mirror_x:
        occ = occ[:, :, ::-1].copy()
        base_rgb = base_rgb[:, :, ::-1, :].copy()
        emissive_override = emissive_override[:, :, ::-1].copy()

    vb = synthesize_vox_view_bundle(
        occ,
        base_rgb,
        orig_W=orig_W,
        orig_D=orig_D,
        orig_H=orig_H,
        scale_used=scale_used,
    )

    return {
        "occ": occ,
        "base_rgb": base_rgb,
        "emissive_override": emissive_override,
        "view_bundle": vb,
        "orig_size": (int(orig_W), int(orig_D), int(orig_H)),
        "scale_used": float(scale_used),
    }


def render_vox_thumbnail(
    vox_path: str | Path,
    out_png_path: str | Path,
    size: int = 160,
) -> Path:
    """Render a crisp shaded isometric PNG preview thumbnail for a `.vox` asset."""
    out_path = Path(out_png_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    thumb_size = max(32, int(size))

    data = load_vox_volume(vox_path, target_footprint_px=0, quality="bake", mirror_x=False, max_dim=96)
    occ: np.ndarray = data["occ"]
    base_rgb: np.ndarray = data["base_rgb"]
    emissive: np.ndarray = data["emissive_override"]
    Z, D, W = occ.shape

    # Extract surface voxels only (at least one empty 6-neighbor)
    p_occ = np.pad(occ, 1, mode="constant", constant_values=False)
    has_top = ~p_occ[2:, 1:-1, 1:-1]
    has_bot = ~p_occ[:-2, 1:-1, 1:-1]
    has_front = ~p_occ[1:-1, 2:, 1:-1]
    has_back = ~p_occ[1:-1, :-2, 1:-1]
    has_right = ~p_occ[1:-1, 1:-1, 2:]
    has_left = ~p_occ[1:-1, 1:-1, :-2]
    surface = occ & (has_top | has_bot | has_front | has_back | has_right | has_left)

    zs, ys, xs = np.nonzero(surface)
    if zs.size == 0:
        img = Image.new("RGBA", (thumb_size, thumb_size), (0, 0, 0, 0))
        img.save(out_path, format="PNG")
        return out_path

    # Simple directional + face-exposure shading (protected by emissive strength)
    shade = np.full(zs.shape, 0.72, dtype=np.float32)
    shade += 0.28 * has_top[zs, ys, xs].astype(np.float32)
    shade += 0.12 * has_front[zs, ys, xs].astype(np.float32)
    shade -= 0.10 * has_back[zs, ys, xs].astype(np.float32)
    shade -= 0.06 * has_left[zs, ys, xs].astype(np.float32)
    shade = np.clip(shade, 0.52, 1.12)
    em_pts = emissive[zs, ys, xs]
    eff_shade = shade * (1.0 - em_pts) + em_pts

    rgb_pts = np.clip(np.round(base_rgb[zs, ys, xs] * eff_shade[:, None] * 255.0), 0.0, 255.0).astype(
        np.uint8
    )

    # Isometric projection from front-right-top:
    # u = (x - y) * 0.866, v = 0.5 * (x + y) - z, depth = x + y + z
    xf = xs.astype(np.float32)
    yf = ys.astype(np.float32)
    zf = zs.astype(np.float32)

    u = (xf - yf) * 0.8660254
    v = 0.5 * (xf + yf) - zf
    depth = xf + yf + zf
    order = np.argsort(depth, kind="mergesort")

    u_ord = u[order]
    v_ord = v[order]
    rgb_ord = rgb_pts[order]

    span_u = max(1.0, float(u_ord.max() - u_ord.min()) + 2.0)
    span_v = max(1.0, float(v_ord.max() - v_ord.min()) + 2.0)
    render_res = max(thumb_size * 2, 256)
    margin = render_res * 0.10
    scale = min((render_res - 2.0 * margin) / span_u, (render_res - 2.0 * margin) / span_v)

    px = np.round((u_ord - u_ord.min()) * scale + (render_res - (u_ord.max() - u_ord.min()) * scale) * 0.5).astype(
        np.int32
    )
    py = np.round((v_ord - v_ord.min()) * scale + (render_res - (v_ord.max() - v_ord.min()) * scale) * 0.5).astype(
        np.int32
    )

    rad = max(1, int(np.ceil(scale * 0.72)))
    canvas = np.zeros((render_res, render_res, 4), dtype=np.uint8)
    for dy in range(-rad, rad + 1):
        yy = np.clip(py + dy, 0, render_res - 1)
        for dx in range(-rad, rad + 1):
            xx = np.clip(px + dx, 0, render_res - 1)
            canvas[yy, xx, :3] = rgb_ord
            canvas[yy, xx, 3] = 255

    # Tight-crop and center in square thumb_size x thumb_size
    solid = canvas[..., 3] > 0
    if solid.any():
        cy, cx = np.nonzero(solid)
        crop = canvas[int(cy.min()) : int(cy.max()) + 1, int(cx.min()) : int(cx.max()) + 1]
        pil_crop = Image.fromarray(crop, mode="RGBA")
        cw, ch = pil_crop.size
        pad_target = max(16, int(round(thumb_size * 0.86)))
        fit_scale = min(pad_target / float(max(1, cw)), pad_target / float(max(1, ch)))
        nw = max(1, int(round(cw * fit_scale)))
        nh = max(1, int(round(ch * fit_scale)))
        resample_mode = Image.Resampling.NEAREST if fit_scale >= 1.5 else Image.Resampling.LANCZOS
        resized = pil_crop.resize((nw, nh), resample_mode)
        out_img = Image.new("RGBA", (thumb_size, thumb_size), (0, 0, 0, 0))
        out_img.paste(resized, ((thumb_size - nw) // 2, (thumb_size - nh) // 2), resized)
    else:
        out_img = Image.new("RGBA", (thumb_size, thumb_size), (0, 0, 0, 0))

    out_img.save(out_path, format="PNG")
    return out_path
