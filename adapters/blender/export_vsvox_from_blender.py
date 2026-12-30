"""Blender-to-VoxelStack Studio `.vsvox` & Path A Bridge Adapter.

Pure Python/NumPy core is 100% usable and testable without Blender (`bpy`).
When run inside Blender (`blender -b asset.blend --python adapters/blender/export_vsvox_from_blender.py -- --out <dir>`),
the guarded `bpy` layer extracts evaluated triangle meshes (split by loose island / material),
parent hierarchies, `socket_*` / `VS_SOCKET_*` empties, and Action / timeline clips, then
compiles them into a binary `.vsvox` v1 container (plus `.vsvox.json` manifest and optional
Path A slice atlases via `engine.spritesheet_exporter.export_vsvox_to_path_a`).

Key invariants:
- Reuses `engine.mesh_voxelizer.voxelize_mesh_to_grid` for 3-axis watertight ray-parity occupancy
  and thin-edge rescue (no duplicated ray-parity code).
- Sorts mesh islands DESCENDING by bbox volume (falling back to surface area for flat 2D islands)
  so smallest detail islands (eyes, visors, badges, headlights) are stamped LAST and always win
  surface color, `material_id`, `emissive`, and `team_mask`.
- Computes ST-AN normals (`compute_sdf_normals`), optional tangent-plane-guarded voxel AO
  (`compute_voxel_ao`), and exact Chebyshev 3D distance field (`compute_chebyshev_df_3d`).
"""

from __future__ import annotations

import argparse
import json
import math
import re
import sys
from pathlib import Path
from typing import Any, Sequence

import numpy as np

try:
    import bpy  # type: ignore[import-not-found]
except ImportError:
    bpy = None

try:
    import bmesh  # type: ignore[import-not-found]
except ImportError:
    bmesh = None

# Ensure VoxelStack Studio repo root is importable when launched from Blender's embedded Python.
_REPO_ROOT = Path(__file__).resolve().parents[2]
try:
    from engine.mesh_voxelizer import voxelize_mesh_to_grid
except ImportError:
    if str(_REPO_ROOT) not in sys.path:
        sys.path.insert(0, str(_REPO_ROOT))
    from engine.mesh_voxelizer import voxelize_mesh_to_grid

from engine.distance_field import compute_chebyshev_df_3d
from engine.maps import compute_sdf_normals, compute_voxel_ao
from engine.spritesheet_exporter import export_vsvox_to_path_a
from engine.vsvox import (
    MAX_ANIM_FRAMES,
    VsvoxFrameData,
    VsvoxPartData,
    encode_vsvox,
    write_vsvox_file,
    write_vsvox_manifest,
)

SOCKET_PREFIXES: tuple[str, ...] = ("VS_SOCKET_", "socket_")
_SAFE_ID_RE = re.compile(r"[^a-zA-Z0-9_\-]+")
_FLAT_VOLUME_EPS = 1e-12


def _sanitize_id(raw: str, fallback: str = "asset") -> str:
    cleaned = _SAFE_ID_RE.sub("_", str(raw or "").strip()).strip("_")
    return cleaned or fallback


def _as_finite_float(
    value: Any,
    name: str,
    *,
    min_val: float | None = None,
    max_val: float | None = None,
    strict_pos: bool = False,
) -> float:
    if isinstance(value, (bool, np.bool_)):
        raise ValueError(f"{name} must be a number, not bool ({value!r})")
    try:
        val = float(value)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"{name} must be a finite number, got {value!r}") from exc
    if not math.isfinite(val):
        raise ValueError(f"{name} must be finite, got {value!r}")
    if strict_pos and val <= 0.0:
        raise ValueError(f"{name} must be > 0, got {value!r}")
    if min_val is not None and val < min_val:
        raise ValueError(f"{name} must be >= {min_val}, got {value!r}")
    if max_val is not None and val > max_val:
        raise ValueError(f"{name} must be <= {max_val}, got {value!r}")
    return val


def _as_strict_int(value: Any, name: str, *, min_val: int | None = None, max_val: int | None = None) -> int:
    if isinstance(value, (bool, np.bool_)) or not isinstance(value, (int, np.integer)):
        raise ValueError(f"{name} must be an integer (not bool), got {value!r}")
    iv = int(value)
    if min_val is not None and iv < min_val:
        raise ValueError(f"{name} must be >= {min_val}, got {iv}")
    if max_val is not None and iv > max_val:
        raise ValueError(f"{name} must be <= {max_val}, got {iv}")
    return iv


def _validate_grid_shape(grid_shape: Any) -> tuple[int, int, int]:
    if not isinstance(grid_shape, (tuple, list, np.ndarray)) or len(grid_shape) != 3:
        raise ValueError(f"grid_shape must be a 3-tuple of ints, got {grid_shape!r}")
    Z = _as_strict_int(grid_shape[0], "grid_shape[0]", min_val=1, max_val=512)
    D = _as_strict_int(grid_shape[1], "grid_shape[1]", min_val=1, max_val=512)
    W = _as_strict_int(grid_shape[2], "grid_shape[2]", min_val=1, max_val=512)
    if Z * D * W > 32_000_000:
        raise ValueError(
            f"grid_shape {(Z, D, W)} ({Z * D * W} voxels) exceeds maximum allowed (32000000)"
        )
    return (Z, D, W)


def _validate_world_bounds(
    world_min: Any,
    world_max: Any,
) -> tuple[np.ndarray, np.ndarray]:
    w_min = np.asarray(_as_vec3(world_min, name="world_min"), dtype=np.float64)
    w_max = np.asarray(_as_vec3(world_max, name="world_max"), dtype=np.float64)
    if not np.all(w_max > w_min):
        raise ValueError(
            f"world_max must be strictly greater than world_min on every axis (got min={w_min.tolist()}, max={w_max.tolist()})"
        )
    return w_min, w_max


def _as_vec3(
    value: Sequence[float] | np.ndarray | None,
    default: tuple[float, float, float] = (0.0, 0.0, 0.0),
    *,
    name: str = "vector",
) -> tuple[float, float, float]:
    if value is None:
        return default
    if isinstance(value, (str, bytes)) or len(value) != 3:
        raise ValueError(f"{name} must be a 3-element vector, got {value!r}")
    return (
        _as_finite_float(value[0], f"{name}[0]"),
        _as_finite_float(value[1], f"{name}[1]"),
        _as_finite_float(value[2], f"{name}[2]"),
    )


def _triangle_surface_area(vertices: np.ndarray, faces: np.ndarray) -> float:
    if faces.shape[0] == 0 or vertices.shape[0] < 3:
        return 0.0
    v0 = vertices[faces[:, 0]]
    v1 = vertices[faces[:, 1]]
    v2 = vertices[faces[:, 2]]
    cross = np.cross(v1 - v0, v2 - v0)
    return float(0.5 * np.linalg.norm(cross, axis=1).sum())


def compute_island_bbox_volume(
    vertices: np.ndarray,
    faces: np.ndarray | None = None,
) -> float:
    """Compute world AABB volume of a mesh island, falling back to surface area when flat/2D.

    Args:
        vertices: `(N, 3)` finite float coordinates.
        faces: Optional `(M, 3)` integer triangle indices used for flat surface area fallback.

    Returns:
        Non-negative float measure suitable for descending island sorting.
    """
    verts = np.asarray(vertices, dtype=np.float64)
    if verts.ndim != 2 or verts.shape[1] != 3 or verts.shape[0] == 0:
        return 0.0
    if not np.all(np.isfinite(verts)):
        raise ValueError("Island vertices must contain only finite values")

    vmin = verts.min(axis=0)
    vmax = verts.max(axis=0)
    span = np.maximum(vmax - vmin, 0.0)
    vol = float(span[0] * span[1] * span[2])
    if vol > _FLAT_VOLUME_EPS:
        return vol

    if faces is not None:
        tris = np.asarray(faces, dtype=np.int32)
        if tris.ndim == 2 and tris.shape[1] == 3 and tris.shape[0] > 0:
            area = _triangle_surface_area(verts, tris)
            if area > 0.0:
                return area

    # Degenerate/flat point cloud fallback: largest 2D AABB face area
    return float(max(span[0] * span[1], span[1] * span[2], span[0] * span[2]))


def _island_sort_key(island: dict[str, Any]) -> tuple[int, float]:
    """Return `(is_3d_solid, volume_or_area)` so flat decals always paint after 3D solids."""
    verts = np.asarray(island["vertices"], dtype=np.float64)
    faces = np.asarray(island["faces"], dtype=np.int32)
    vmin = verts.min(axis=0)
    vmax = verts.max(axis=0)
    span = np.maximum(vmax - vmin, 0.0)
    vol = float(span[0] * span[1] * span[2])
    if vol > _FLAT_VOLUME_EPS:
        return (1, vol)
    return (0, compute_island_bbox_volume(verts, faces))


def _normalize_rgb_array(rgb_raw: Any, n_verts: int, n_faces: int) -> tuple[str, np.ndarray]:
    """Normalize island color into `('uniform', (3,))`, `('vertex', (N,3))`, or `('face', (M,3))` uint8."""
    if rgb_raw is None:
        return ("uniform", np.array([180, 180, 180], dtype=np.uint8))

    arr = np.asarray(rgb_raw)
    if np.issubdtype(arr.dtype, np.bool_):
        raise ValueError("Island RGB values must be numeric, not bool")
    if not (np.issubdtype(arr.dtype, np.integer) or np.issubdtype(arr.dtype, np.floating)):
        raise ValueError(f"Island RGB dtype must be numeric, got {arr.dtype}")
    is_float = np.issubdtype(arr.dtype, np.floating)

    def _to_u8(x: np.ndarray) -> np.ndarray:
        xf = x.astype(np.float64)
        if not np.all(np.isfinite(xf)):
            raise ValueError("Island RGB values must be finite")
        if is_float and xf.size > 0 and float(xf.max()) <= 1.0 and float(xf.min()) >= 0.0:
            xf = xf * 255.0
        return np.clip(np.round(xf), 0.0, 255.0).astype(np.uint8)

    if arr.ndim == 1 and arr.shape[0] >= 3:
        return ("uniform", _to_u8(arr[:3]))
    if arr.ndim == 2 and arr.shape[1] >= 3:
        if arr.shape[0] == n_faces and n_faces != n_verts:
            return ("face", _to_u8(arr[:, :3]))
        if arr.shape[0] == n_verts:
            return ("vertex", _to_u8(arr[:, :3]))
        if arr.shape[0] == n_faces:
            return ("face", _to_u8(arr[:, :3]))
        raise ValueError(
            f"Island rgb array shape {arr.shape} matches neither vertex count ({n_verts}) nor face count ({n_faces})"
        )
    raise ValueError(f"Unsupported island rgb format with shape {arr.shape!r}")


def _sample_nearest_colors(
    occ_mask: np.ndarray,
    world_min: np.ndarray,
    world_max: np.ndarray,
    ref_points: np.ndarray,
    ref_rgb: np.ndarray,
    chunk_size: int = 4096,
) -> np.ndarray:
    """Assign each occupied voxel in `occ_mask` the RGB of its nearest reference point in world space."""
    Z, D, W = occ_mask.shape
    coords = np.argwhere(occ_mask)
    if coords.shape[0] == 0:
        return np.zeros((0, 3), dtype=np.uint8)

    span = np.maximum(world_max - world_min, 1e-6)
    wx = world_min[0] + (coords[:, 2].astype(np.float64) + 0.5) / float(W) * span[0]
    wy = world_min[1] + (coords[:, 1].astype(np.float64) + 0.5) / float(D) * span[1]
    wz = world_min[2] + (coords[:, 0].astype(np.float64) + 0.5) / float(Z) * span[2]
    vox_pts = np.stack((wx, wy, wz), axis=1)

    out = np.empty((vox_pts.shape[0], 3), dtype=np.uint8)
    pts_ref = np.asarray(ref_points, dtype=np.float64)
    for start in range(0, vox_pts.shape[0], chunk_size):
        end = min(start + chunk_size, vox_pts.shape[0])
        diff = vox_pts[start:end, None, :] - pts_ref[None, :, :]
        dist2 = np.sum(diff * diff, axis=2)
        nearest = np.argmin(dist2, axis=1)
        out[start:end] = ref_rgb[nearest]
    return out


def _validate_island(island: dict[str, Any], index: int) -> dict[str, Any]:
    if not isinstance(island, dict):
        raise ValueError(f"Island #{index} must be a dict, got {type(island).__name__}")
    if "vertices" not in island or "faces" not in island:
        raise ValueError(f"Island #{index} must contain 'vertices' and 'faces'")

    verts = np.asarray(island["vertices"], dtype=np.float64)
    faces = np.asarray(island["faces"], dtype=np.int32)
    if verts.ndim != 2 or verts.shape[1] != 3 or verts.shape[0] < 3:
        raise ValueError(f"Island #{index} must have vertices of shape (N>=3, 3), got {verts.shape}")
    if not np.all(np.isfinite(verts)):
        raise ValueError(f"Island #{index} vertices contain non-finite values")
    if faces.ndim != 2 or faces.shape[1] != 3 or faces.shape[0] < 1:
        raise ValueError(f"Island #{index} must have faces of shape (M>=1, 3), got {faces.shape}")
    if int(faces.min()) < 0 or int(faces.max()) >= int(verts.shape[0]):
        raise ValueError(f"Island #{index} face indices out of bounds for {verts.shape[0]} vertices")

    rgb_mode, rgb_arr = _normalize_rgb_array(island.get("rgb"), int(verts.shape[0]), int(faces.shape[0]))
    mat_id = _as_strict_int(island.get("material_id", 0), f"island[{index}].material_id", min_val=0, max_val=15)
    emissive = _as_finite_float(island.get("emissive", 0.0), f"island[{index}].emissive", min_val=0.0, max_val=1.0)
    team_mask = _as_finite_float(island.get("team_mask", 0.0), f"island[{index}].team_mask", min_val=0.0, max_val=1.0)

    return {
        "name": str(island.get("name", f"island_{index}")),
        "vertices": verts,
        "faces": faces,
        "rgb_mode": rgb_mode,
        "rgb_arr": rgb_arr,
        "material_id": mat_id,
        "emissive": emissive,
        "team_mask": team_mask,
    }


def _infer_socket_kind(socket_id: str, explicit_kind: str | None = None) -> str:
    if explicit_kind:
        k = str(explicit_kind).strip().lower()
        if k in ("muzzle", "exhaust", "light", "custom"):
            return k
    low = socket_id.lower()
    if any(tok in low for tok in ("muzzle", "gun", "barrel", "cannon", "turret_tip")):
        return "muzzle"
    if any(tok in low for tok in ("exhaust", "thruster", "engine", "jet", "vent")):
        return "exhaust"
    if any(tok in low for tok in ("light", "lamp", "headlight", "beacon", "glow", "eye")):
        return "light"
    return "custom"


def strip_socket_prefix(name: str) -> str | None:
    """Return socket ID if `name` starts with `socket_` or `VS_SOCKET_`, else `None`."""
    raw = str(name or "").strip()
    for prefix in SOCKET_PREFIXES:
        if raw.startswith(prefix):
            stripped = raw[len(prefix) :].strip()
            return stripped or None
    return None


def extract_sockets_from_records(
    empty_records: Sequence[dict[str, Any]],
    origin_xyz: Sequence[float] | np.ndarray,
    voxel_size: float,
    *,
    canonical_dz: float = 1.0,
    default_parent_id: str = "",
) -> list[dict[str, Any]]:
    """Extract VoxelStack socket dicts from Blender Empty records (`socket_*` / `VS_SOCKET_*`).

    Each record should contain `name` and `position_xyz` (or `location` / `pos_xyz`), with optional
    `parent_id`, `yaw_deg`, `kind`, `color`, `fire_group`, `fire_order`, `draw_layer`.
    Coordinates are mapped into VoxelStack physical voxel units relative to `origin_xyz`.
    """
    vs = _as_finite_float(voxel_size, "voxel_size", strict_pos=True)
    dz = _as_finite_float(canonical_dz, "canonical_dz", strict_pos=True)
    ox, oy, oz = _as_vec3(origin_xyz, name="origin_xyz")

    sockets_out: list[dict[str, Any]] = []
    for rec in empty_records or []:
        if not isinstance(rec, dict):
            continue
        raw_name = str(rec.get("name", ""))
        sid = strip_socket_prefix(raw_name)
        if sid is None:
            continue
        raw_pos = rec.get("position_xyz", rec.get("location", rec.get("pos_xyz")))
        px, py, pz = _as_vec3(raw_pos, name=f"socket[{sid}].position_xyz")
        dx_vox = (px - ox) / vs
        dy_vox = (py - oy) / vs
        dz_vox = ((pz - oz) / vs) * dz
        parent_id = str(rec.get("parent_id") or default_parent_id or "")
        kind = _infer_socket_kind(sid, rec.get("kind"))
        yaw_deg = _as_finite_float(rec.get("yaw_deg", 0.0), f"socket[{sid}].yaw_deg")
        fire_order = _as_strict_int(rec.get("fire_order", 0), f"socket[{sid}].fire_order", min_val=0, max_val=65535)
        sockets_out.append(
            {
                "id": _sanitize_id(sid, fallback="socket"),
                "parent_id": parent_id,
                "kind": kind,
                "fire_group": str(rec.get("fire_group", "main")),
                "fire_order": fire_order,
                "draw_layer": str(rec.get("draw_layer", "auto")),
                "local_offset_px": [round(dx_vox, 4), round(dy_vox, 4)],
                "local_z_px": round(dz_vox, 4),
                "yaw_deg": yaw_deg,
                "color": str(rec.get("color", "#38e8ff")),
            }
        )
    return sockets_out


def voxelize_islands_to_volume(
    islands: Sequence[dict[str, Any]],
    world_min: np.ndarray | Sequence[float],
    world_max: np.ndarray | Sequence[float],
    grid_shape: tuple[int, int, int],
) -> dict[str, np.ndarray]:
    """Voxelize and composite mesh islands onto a shared `(Z, D, W)` grid with smallest-island priority.

    Islands are sorted DESCENDING by AABB volume (surface area fallback for flat 2D islands).
    Occupancies are unioned via `engine.mesh_voxelizer.voxelize_mesh_to_grid` while RGB,
    `material_id`, `emissive_mask`, and `team_mask` are stamped largest-first -> smallest-LAST
    so small detail islands (eyes, badges, visors, headlights) never get overwritten by larger hulls.
    """
    Z, D, W = _validate_grid_shape(grid_shape)
    w_min, w_max = _validate_world_bounds(world_min, world_max)
    validated = [_validate_island(isl, idx) for idx, isl in enumerate(islands)]
    if not validated:
        raise ValueError("Cannot voxelize an empty island list")

    part_occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    material_ids = np.zeros((Z, D, W), dtype=np.uint8)
    emissive_mask = np.zeros((Z, D, W), dtype=np.float32)
    team_mask = np.zeros((Z, D, W), dtype=np.float32)

    # Sort DESCENDING by size so smallest detail islands paint LAST and always win!
    ordered = sorted(validated, key=_island_sort_key, reverse=True)
    for isl in ordered:
        island_occ = voxelize_mesh_to_grid(
            isl["vertices"],
            isl["faces"],
            w_min,
            w_max,
            (Z, D, W),
            axis_convention=None,
        )
        if not island_occ.any():
            continue

        part_occ |= island_occ
        mode = isl["rgb_mode"]
        arr = isl["rgb_arr"]
        if mode == "uniform":
            rgb[island_occ] = arr
        elif mode == "vertex":
            rgb[island_occ] = _sample_nearest_colors(
                island_occ, w_min, w_max, isl["vertices"], arr
            )
        else:
            tris = isl["faces"]
            centroids = isl["vertices"][tris].mean(axis=1)
            rgb[island_occ] = _sample_nearest_colors(
                island_occ, w_min, w_max, centroids, arr
            )

        material_ids[island_occ] = np.uint8(isl["material_id"])
        emissive_mask[island_occ] = np.float32(isl["emissive"])
        team_mask[island_occ] = np.float32(isl["team_mask"])

    return {
        "occ": part_occ,
        "rgb": rgb,
        "material_ids": material_ids,
        "emissive_mask": emissive_mask,
        "team_mask": team_mask,
        "sorted_names": np.array([isl["name"] for isl in ordered], dtype=object),
    }


def _compute_part_grid_bounds(
    all_frame_islands: Sequence[Sequence[dict[str, Any]]],
    voxel_size: float,
    explicit_min: Sequence[float] | None = None,
    explicit_max: Sequence[float] | None = None,
) -> tuple[np.ndarray, np.ndarray, tuple[int, int, int]]:
    if (explicit_min is None) != (explicit_max is None):
        raise ValueError("Both world_min and world_max must be provided together (or neither)")
    if explicit_min is not None and explicit_max is not None:
        w_min, w_max = _validate_world_bounds(explicit_min, explicit_max)
        span = w_max - w_min
        W = max(1, min(512, int(math.ceil(span[0] / voxel_size))))
        D = max(1, min(512, int(math.ceil(span[1] / voxel_size))))
        Z = max(1, min(512, int(math.ceil(span[2] / voxel_size))))
        return w_min, w_max, _validate_grid_shape((Z, D, W))

    mins: list[np.ndarray] = []
    maxs: list[np.ndarray] = []
    for frame_isls in all_frame_islands:
        for isl in frame_isls:
            v = np.asarray(isl["vertices"], dtype=np.float64)
            if v.ndim == 2 and v.shape[1] == 3 and v.shape[0] > 0:
                mins.append(v.min(axis=0))
                maxs.append(v.max(axis=0))
    if not mins:
        raise ValueError("Part contains no valid vertex data")

    raw_min = np.min(np.stack(mins, axis=0), axis=0)
    raw_max = np.max(np.stack(maxs, axis=0), axis=0)
    span = np.maximum(raw_max - raw_min, voxel_size)
    W = max(1, min(512, int(math.ceil(span[0] / voxel_size))))
    D = max(1, min(512, int(math.ceil(span[1] / voxel_size))))
    Z = max(1, min(512, int(math.ceil(span[2] / voxel_size))))

    grid_ext = np.array([W, D, Z], dtype=np.float64) * float(voxel_size)
    center = 0.5 * (raw_min + raw_max)
    return center - 0.5 * grid_ext, center + 0.5 * grid_ext, (Z, D, W)


def _shade_frame_volume(
    vol: dict[str, np.ndarray],
    *,
    canonical_dz: float,
    ao_strength: float,
    tangent_plane_guard: bool,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    occ = vol["occ"]
    rgb = vol["rgb"]
    mat_ids = vol["material_ids"]
    em_mask = vol["emissive_mask"]

    normals = compute_sdf_normals(occ, canonical_dz=canonical_dz, material_ids=mat_ids)
    ao = compute_voxel_ao(
        occ,
        radius=2,
        normals=normals,
        tangent_plane_guard=tangent_plane_guard,
    )
    df_u8 = compute_chebyshev_df_3d(occ, max_dist=255)

    non_em = 1.0 - np.clip(em_mask, 0.0, 1.0)
    eff_ao = 1.0 - non_em * float(ao_strength) * (1.0 - np.clip(ao, 0.0, 1.0))
    albedo_ao_rgb = np.clip(np.round(rgb.astype(np.float32) * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)
    return albedo_ao_rgb, normals, df_u8


def _resolve_parent_indices(
    parts_data: Sequence[dict[str, Any]],
    part_ids: Sequence[str],
    id_to_idx: dict[str, int],
) -> list[int]:
    parent_indices: list[int] = []
    for idx, pdict in enumerate(parts_data):
        pid = part_ids[idx]
        raw_parent = pdict.get("parent_id")
        if not raw_parent:
            parent_indices.append(-1)
            continue
        parent_id = _sanitize_id(str(raw_parent))
        if parent_id == pid:
            raise ValueError(f"Cyclic parent_id hierarchy detected: {pid!r} -> {pid!r}")
        parent_indices.append(id_to_idx.get(parent_id, -1))

    # Detect multi-node cycles (e.g. a -> b -> a or a -> b -> c -> a)
    n = len(parent_indices)
    for start in range(n):
        seen: dict[int, int] = {}
        chain: list[str] = []
        cur = start
        while cur != -1:
            if cur in seen:
                cycle = " -> ".join(chain[seen[cur] :] + [part_ids[cur]])
                raise ValueError(f"Cyclic parent_id hierarchy detected: {cycle}")
            seen[cur] = len(chain)
            chain.append(part_ids[cur])
            cur = parent_indices[cur]
    return parent_indices


def compile_blender_parts_to_vsvox(
    parts_data: Sequence[dict[str, Any]],
    out_dir: str | Path,
    *,
    asset_id: str = "blender_asset",
    voxel_size: float = 0.05,
    canonical_dz: float = 1.0,
    sockets: Sequence[dict[str, Any]] | None = None,
    clips: Sequence[dict[str, Any]] | None = None,
    tangent_plane_guard: bool = True,
    ao_strength: float = 0.45,
    export_path_a: bool = False,
    export_scale: float = 1.0,
    default_elev_deg: float = 45.0,
) -> dict[str, Any]:
    """Compile pure-Python/NumPy multi-part mesh data into `.vsvox`, manifest JSON, and optional Path A.

    Args:
        parts_data: Sequence of part dicts, each containing:
            - `id` (str): unique part identifier.
            - `islands` (list[dict]): mesh islands for frame 0 (or supply `frames`: list of island lists).
            - Optional: `parent_id`, `attach_xyz`, `pivot_xyz`, `z_base_local`, `base_yaw_deg`,
              `motion`, `recoil`, `caster_layer_default`, `world_min`, `world_max`.
        out_dir: Output directory where `<asset_id>.vsvox`, `<asset_id>.vsvox.json`, and optional
            `path_a/` are written.
    """
    vs = _as_finite_float(voxel_size, "voxel_size", strict_pos=True)
    dz = _as_finite_float(canonical_dz, "canonical_dz", strict_pos=True)
    scale = _as_finite_float(export_scale, "export_scale", strict_pos=True)
    ao_str = _as_finite_float(ao_strength, "ao_strength", min_val=0.0, max_val=1.0)
    elev_deg = _as_finite_float(default_elev_deg, "default_elev_deg", min_val=-90.0, max_val=90.0)
    if not parts_data:
        raise ValueError("parts_data cannot be empty")

    aid = _sanitize_id(asset_id, fallback="blender_asset")
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    # First pass: validate part IDs and build index lookup for arbitrary parent ordering
    part_ids: list[str] = []
    seen_ids: set[str] = set()
    for idx, pdict in enumerate(parts_data):
        if not isinstance(pdict, dict):
            raise ValueError(f"Part #{idx} must be a dict")
        pid = _sanitize_id(str(pdict.get("id", f"part_{idx}")), fallback=f"part_{idx}")
        if pid in seen_ids:
            raise ValueError(f"Duplicate part id: {pid!r}")
        seen_ids.add(pid)
        part_ids.append(pid)
    id_to_idx = {pid: idx for idx, pid in enumerate(part_ids)}
    parent_indices = _resolve_parent_indices(parts_data, part_ids, id_to_idx)

    vsvox_parts: list[VsvoxPartData] = []
    df_stats: dict[str, dict[str, int]] = {}
    z_base_by_id: dict[str, float] = {}
    max_w, max_d, max_z = 1, 1, 1

    for idx, pdict in enumerate(parts_data):
        pid = part_ids[idx]
        parent_idx = parent_indices[idx]

        raw_frames = pdict.get("frames")
        if raw_frames is not None:
            frame_lists = [list(fl) for fl in raw_frames]
        else:
            frame_lists = [list(pdict.get("islands") or [])]

        if not frame_lists or any(len(fl) == 0 for fl in frame_lists):
            raise ValueError(f"Part {pid!r} has empty mesh islands")
        if len(frame_lists) > MAX_ANIM_FRAMES:
            raise ValueError(f"Part {pid!r} has {len(frame_lists)} frames > MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})")

        w_min, w_max, (Z, D, W) = _compute_part_grid_bounds(
            frame_lists,
            vs,
            explicit_min=pdict.get("world_min"),
            explicit_max=pdict.get("world_max"),
        )
        max_w = max(max_w, W)
        max_d = max(max_d, D)
        max_z = max(max_z, Z)

        # Frame 0
        vol0 = voxelize_islands_to_volume(frame_lists[0], w_min, w_max, (Z, D, W))
        if not vol0["occ"].any():
            raise ValueError(f"Part {pid!r} voxelized to an empty occupancy grid")
        alb0, norm0, df0 = _shade_frame_volume(
            vol0,
            canonical_dz=dz,
            ao_strength=ao_str,
            tangent_plane_guard=tangent_plane_guard,
        )
        df_stats[pid] = {
            "solid_voxels": int(np.count_nonzero(vol0["occ"])),
            "df_max": int(df0.max()),
        }

        extra_frames: list[VsvoxFrameData] = []
        for f_isls in frame_lists[1:]:
            vol_f = voxelize_islands_to_volume(f_isls, w_min, w_max, (Z, D, W))
            alb_f, norm_f, _df_f = _shade_frame_volume(
                vol_f,
                canonical_dz=dz,
                ao_strength=ao_str,
                tangent_plane_guard=tangent_plane_guard,
            )
            extra_frames.append(
                VsvoxFrameData(
                    occ=vol_f["occ"],
                    albedo_ao_rgb=alb_f,
                    normals=norm_f,
                    team_mask=vol_f["team_mask"],
                    emissive_mask=vol_f["emissive_mask"],
                    material_ids=vol_f["material_ids"],
                )
            )

        raw_z_base = pdict.get("z_base_local", 0.0)
        z_base_default = _as_finite_float(raw_z_base, f"part[{pid}].z_base_local")
        pivot_default = (float(W) * 0.5, float(D) * 0.5, z_base_default)
        pivot_xyz = _as_vec3(pdict.get("pivot_xyz"), default=pivot_default, name=f"part[{pid}].pivot_xyz")
        attach_xyz = _as_vec3(pdict.get("attach_xyz"), default=(0.0, 0.0, 0.0), name=f"part[{pid}].attach_xyz")
        z_base_local = _as_finite_float(pdict.get("z_base_local", pivot_xyz[2]), f"part[{pid}].z_base_local")
        base_yaw_deg = _as_finite_float(pdict.get("base_yaw_deg", 0.0), f"part[{pid}].base_yaw_deg")
        caster_layer = _as_strict_int(pdict.get("caster_layer_default", 0), f"part[{pid}].caster_layer_default", min_val=0, max_val=1)
        z_base_by_id[pid] = z_base_local
        z_min_phys = z_base_local * dz
        z_max_phys = z_min_phys + float(Z) * dz

        vsvox_parts.append(
            VsvoxPartData(
                part_id=pid,
                parent_idx=parent_idx,
                occ=vol0["occ"],
                albedo_ao_rgb=alb0,
                normals=norm0,
                team_mask=vol0["team_mask"],
                emissive_mask=vol0["emissive_mask"],
                material_ids=vol0["material_ids"],
                pivot_xyz=pivot_xyz,
                attach_xyz=attach_xyz,
                z_min_phys=z_min_phys,
                z_max_phys=z_max_phys,
                base_yaw_deg=base_yaw_deg,
                motion=dict(pdict.get("motion") or {}),
                recoil=dict(pdict.get("recoil") or {}),
                caster_layer_default=caster_layer,
                extra_frames=extra_frames,
            )
        )

    # Normalize sockets
    socket_list: list[dict[str, Any]] = []
    for s in sockets or []:
        if not isinstance(s, dict):
            continue
        sid = _sanitize_id(str(s.get("id", "socket")), fallback="socket")
        off = s.get("local_offset_px")
        if off is None:
            off = s.get("offset_1x_px", (0.0, 0.0))
        if isinstance(off, (str, bytes)) or len(off) < 2:
            raise ValueError(f"socket[{sid}].local_offset_px must have at least 2 elements, got {off!r}")
        ox_s = _as_finite_float(off[0], f"socket[{sid}].local_offset_px[0]")
        oy_s = _as_finite_float(off[1], f"socket[{sid}].local_offset_px[1]")
        lz_s = _as_finite_float(s.get("local_z_px", s.get("z_1x_px", 0.0)), f"socket[{sid}].local_z_px")
        yaw_s = _as_finite_float(s.get("yaw_deg", 0.0), f"socket[{sid}].yaw_deg")
        fo_s = _as_strict_int(s.get("fire_order", 0), f"socket[{sid}].fire_order", min_val=0, max_val=65535)
        socket_list.append(
            {
                "id": sid,
                "parent_id": str(s.get("parent_id", part_ids[0])),
                "kind": _infer_socket_kind(sid, s.get("kind")),
                "fire_group": str(s.get("fire_group", "main")),
                "fire_order": fo_s,
                "draw_layer": str(s.get("draw_layer", "auto")),
                "local_offset_px": [ox_s, oy_s],
                "local_z_px": lz_s,
                "yaw_deg": yaw_s,
                "color": str(s.get("color", "#38e8ff")),
            }
        )

    clip_list = [dict(c) for c in (clips or []) if isinstance(c, dict)]

    vsvox_bytes = encode_vsvox(
        parts=vsvox_parts,
        canonical_size=(max_w, max_d, max_z),
        canonical_dz=dz,
        default_elev_deg=elev_deg,
        sockets=socket_list,
        precompute_df=True,
        clips=clip_list if clip_list else None,
    )

    vsvox_path = out_path / f"{aid}.vsvox"
    write_vsvox_file(vsvox_path, vsvox_bytes)
    manifest = write_vsvox_manifest(vsvox_path, vsvox_bytes)
    for pm in manifest.get("parts") or []:
        pid = str(pm.get("id", ""))
        if pid in z_base_by_id:
            pm["z_base_local"] = round(z_base_by_id[pid], 4)
    manifest_path = out_path / f"{aid}.vsvox.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    path_a_meta: dict[str, Any] | None = None
    path_a_dir: Path | None = None
    if export_path_a:
        path_a_dir = out_path / "path_a"
        path_a_meta = export_vsvox_to_path_a(
            vsvox_path,
            path_a_dir,
            export_scale=scale,
            asset_id=aid,
            dedup_slices=True,
        )

    return {
        "asset_id": aid,
        "vsvox_path": str(vsvox_path),
        "manifest_path": str(manifest_path),
        "manifest": manifest,
        "bytes": len(vsvox_bytes),
        "part_count": len(vsvox_parts),
        "socket_count": len(socket_list),
        "clip_count": len(clip_list),
        "path_a_dir": str(path_a_dir) if path_a_dir is not None else None,
        "path_a_metadata": path_a_meta,
        "df_stats": df_stats,
    }


# ---------------------------------------------------------------------------
# Guarded Blender (`bpy`) Integration Layer
# ---------------------------------------------------------------------------

def _split_triangles_by_island(faces: np.ndarray) -> list[np.ndarray]:
    """Group triangle indices into connected components sharing at least one vertex."""
    m = int(faces.shape[0])
    if m == 0:
        return []
    parent = list(range(m))

    def _find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def _union(a: int, b: int) -> None:
        ra, rb = _find(a), _find(b)
        if ra != rb:
            parent[rb] = ra

    vert_owner: dict[int, int] = {}
    for fi in range(m):
        for vi in (int(faces[fi, 0]), int(faces[fi, 1]), int(faces[fi, 2])):
            prev = vert_owner.get(vi)
            if prev is None:
                vert_owner[vi] = fi
            else:
                _union(prev, fi)

    groups: dict[int, list[int]] = {}
    for fi in range(m):
        groups.setdefault(_find(fi), []).append(fi)
    return [np.asarray(idxs, dtype=np.int32) for idxs in groups.values()]


def _parse_cli_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    raw = list(sys.argv[1:] if argv is None else argv)
    if "--" in raw:
        raw = raw[raw.index("--") + 1 :]
    parser = argparse.ArgumentParser(
        description="Export evaluated Blender scene meshes, sockets, and clips to VoxelStack .vsvox (+ optional Path A)."
    )
    parser.add_argument("--out", required=True, help="Output directory for .vsvox and manifest JSON.")
    parser.add_argument("--asset-id", default="blender_asset", help="Output asset ID stem.")
    parser.add_argument("--voxel-size", type=float, default=0.05, help="Blender world units per voxel.")
    parser.add_argument("--canonical-dz", type=float, default=1.0, help="Physical Z thickness per voxel slice.")
    parser.add_argument("--path-a", action="store_true", help="Also export unflattened Path A slice atlases.")
    parser.add_argument("--export-scale", type=float, default=1.0, help="Horizontal Path A export scale.")
    parser.add_argument("--clips", default=None, help="Optional JSON string or path defining animation clips[].")
    parser.add_argument("--no-tangent-plane-guard", action="store_true", help="Disable AO tangent-plane guard.")
    return parser.parse_args(raw)


def _load_clips_arg(clips_arg: str | None) -> list[dict[str, Any]]:
    if clips_arg is None:
        return []
    text = str(clips_arg).strip()
    if not text:
        raise ValueError("--clips cannot be empty")
    if text[0] in "[{":
        raw = text
    else:
        cand = Path(text)
        try:
            is_file = cand.is_file()
        except OSError as exc:
            raise ValueError(f"Invalid --clips path {text!r}: {exc}") from exc
        if not is_file:
            raise ValueError(f"--clips file not found: {text!r}")
        raw = cand.read_text(encoding="utf-8")
    parsed = json.loads(raw)
    if isinstance(parsed, list):
        return [dict(c) for c in parsed if isinstance(c, dict)]
    if isinstance(parsed, dict) and isinstance(parsed.get("clips"), list):
        return [dict(c) for c in parsed["clips"] if isinstance(c, dict)]
    raise ValueError("--clips must be a JSON array or an object with a 'clips' list")


if bpy is not None:

    def _extract_material_props(mat: Any) -> tuple[tuple[int, int, int], int, float, float]:
        rgb = (180, 180, 180)
        mat_id = 0
        emissive = 0.0
        team_mask = 0.0
        if mat is None:
            return rgb, mat_id, emissive, team_mask

        mat_id = max(0, min(15, int(mat.get("vs_material_id", 0))))
        team_mask = max(0.0, min(1.0, float(mat.get("vs_team_mask", 0.0))))
        emissive = max(0.0, min(1.0, float(mat.get("vs_emissive", 0.0))))

        if getattr(mat, "use_nodes", False) and mat.node_tree is not None:
            for node in mat.node_tree.nodes:
                if node.type == "BSDF_PRINCIPLED":
                    bc = node.inputs.get("Base Color")
                    if bc is not None and len(bc.default_value) >= 3:
                        rgb = tuple(int(max(0, min(255, round(float(c) * 255.0)))) for c in bc.default_value[:3])
                    es = node.inputs.get("Emission Strength")
                    if es is not None and float(es.default_value) > 0.0:
                        emissive = max(emissive, min(1.0, float(es.default_value)))
                    break
        elif hasattr(mat, "diffuse_color"):
            rgb = tuple(int(max(0, min(255, round(float(c) * 255.0)))) for c in mat.diffuse_color[:3])
        return rgb, mat_id, emissive, team_mask

    def _extract_object_islands(obj: Any, depsgraph: Any) -> list[dict[str, Any]]:
        eval_obj = obj.evaluated_get(depsgraph)
        mesh = eval_obj.to_mesh()
        try:
            mesh.calc_loop_triangles()
            n_verts = len(mesh.vertices)
            n_tris = len(mesh.loop_triangles)
            if n_verts < 3 or n_tris < 1:
                return []

            mat_world = np.asarray(eval_obj.matrix_world, dtype=np.float64)
            verts = np.empty((n_verts, 3), dtype=np.float64)
            mesh.vertices.foreach_get("co", verts.ravel())
            verts_h = np.concatenate((verts, np.ones((n_verts, 1), dtype=np.float64)), axis=1)
            world_verts = (verts_h @ mat_world.T)[:, :3]

            tris = np.empty((n_tris, 3), dtype=np.int32)
            mat_indices = np.empty(n_tris, dtype=np.int32)
            mesh.loop_triangles.foreach_get("vertices", tris.ravel())
            mesh.loop_triangles.foreach_get("material_index", mat_indices)

            islands_out: list[dict[str, Any]] = []
            for mat_slot_idx in np.unique(mat_indices):
                slot_faces = tris[mat_indices == mat_slot_idx]
                mat = eval_obj.material_slots[int(mat_slot_idx)].material if int(mat_slot_idx) < len(eval_obj.material_slots) else None
                rgb, mat_id, emissive, team_mask = _extract_material_props(mat)
                for comp_idx, tri_sel in enumerate(_split_triangles_by_island(slot_faces)):
                    sub_tris = slot_faces[tri_sel]
                    used_verts, remapped = np.unique(sub_tris.ravel(), return_inverse=True)
                    sub_verts = world_verts[used_verts]
                    sub_faces = remapped.reshape((-1, 3)).astype(np.int32)
                    islands_out.append(
                        {
                            "name": f"{obj.name}_mat{int(mat_slot_idx)}_isl{comp_idx}",
                            "vertices": sub_verts,
                            "faces": sub_faces,
                            "rgb": rgb,
                            "material_id": mat_id,
                            "emissive": emissive,
                            "team_mask": team_mask,
                        }
                    )
            return islands_out
        finally:
            eval_obj.to_mesh_clear()

    def _extract_scene_clips(scene: Any) -> list[dict[str, Any]]:
        fps = float(scene.render.fps) / max(1e-4, float(scene.render.fps_base or 1.0))
        clips: list[dict[str, Any]] = []
        actions = list(getattr(bpy.data, "actions", []))
        for act in actions:
            f0, f1 = act.frame_range
            count = max(1, int(round(f1 - f0)) + 1)
            clips.append(
                {
                    "id": _sanitize_id(act.name, fallback="clip"),
                    "start": 0,
                    "count": count,
                    "fps": max(1.0, fps),
                    "loop": True,
                    "shadow_stride": 1,
                }
            )
        if not clips:
            count = max(1, int(scene.frame_end - scene.frame_start) + 1)
            clips.append({"id": "idle", "start": 0, "count": count, "fps": max(1.0, fps), "loop": True, "shadow_stride": 1})
        return clips

    def export_active_blender_scene(
        out_dir: str | Path,
        *,
        asset_id: str = "blender_asset",
        voxel_size: float = 0.05,
        canonical_dz: float = 1.0,
        export_path_a: bool = False,
        export_scale: float = 1.0,
        clips: Sequence[dict[str, Any]] | None = None,
        tangent_plane_guard: bool = True,
    ) -> dict[str, Any]:
        scene = bpy.context.scene
        depsgraph = bpy.context.evaluated_depsgraph_get()
        mesh_objs = [o for o in scene.objects if o.type == "MESH" and not o.hide_render]
        empty_objs = [o for o in scene.objects if o.type == "EMPTY"]

        parts_data: list[dict[str, Any]] = []
        all_mins: list[np.ndarray] = []
        for obj in mesh_objs:
            islands = _extract_object_islands(obj, depsgraph)
            if not islands:
                continue
            for isl in islands:
                all_mins.append(isl["vertices"].min(axis=0))
            parent_name = obj.parent.name if (obj.parent is not None and obj.parent.type == "MESH") else None
            parts_data.append(
                {
                    "id": _sanitize_id(obj.name),
                    "parent_id": _sanitize_id(parent_name) if parent_name else None,
                    "islands": islands,
                    "caster_layer_default": int(obj.get("vs_caster_layer", 0)),
                    "base_yaw_deg": float(obj.get("vs_base_yaw_deg", 0.0)),
                    "motion": dict(obj.get("vs_motion", {})) if isinstance(obj.get("vs_motion"), dict) else {},
                    "recoil": dict(obj.get("vs_recoil", {})) if isinstance(obj.get("vs_recoil"), dict) else {},
                }
            )

        origin_xyz = np.min(np.stack(all_mins, axis=0), axis=0) if all_mins else np.zeros(3, dtype=np.float64)
        empty_records = [
            {
                "name": e.name,
                "position_xyz": tuple(float(c) for c in e.matrix_world.translation),
                "parent_id": _sanitize_id(e.parent.name) if e.parent is not None else "",
                "yaw_deg": float(math.degrees(e.matrix_world.to_euler().z)),
            }
            for e in empty_objs
        ]
        sockets = extract_sockets_from_records(
            empty_records,
            origin_xyz,
            voxel_size,
            canonical_dz=canonical_dz,
            default_parent_id=parts_data[0]["id"] if parts_data else "",
        )
        eff_clips = list(clips) if clips is not None else _extract_scene_clips(scene)
        return compile_blender_parts_to_vsvox(
            parts_data,
            out_dir,
            asset_id=asset_id,
            voxel_size=voxel_size,
            canonical_dz=canonical_dz,
            sockets=sockets,
            clips=eff_clips,
            tangent_plane_guard=tangent_plane_guard,
            export_path_a=export_path_a,
            export_scale=export_scale,
        )

    class VS_OT_export_vsvox(bpy.types.Operator):
        """Export active Blender scene to VoxelStack Studio `.vsvox` (+ optional Path A)."""

        bl_idname = "export_scene.voxelstack_vsvox"
        bl_label = "Export VoxelStack (.vsvox)"
        bl_options = {"REGISTER"}

        out_dir: bpy.props.StringProperty(name="Output Directory", default="//vsvox_out", subtype="DIR_PATH")
        asset_id: bpy.props.StringProperty(name="Asset ID", default="blender_asset")
        voxel_size: bpy.props.FloatProperty(name="Voxel Size", default=0.05, min=1e-4, max=10.0)
        canonical_dz: bpy.props.FloatProperty(name="Canonical dZ", default=1.0, min=0.05, max=10.0)
        export_path_a: bpy.props.BoolProperty(name="Export Path A", default=False)
        export_scale: bpy.props.FloatProperty(name="Path A Scale", default=1.0, min=0.1, max=8.0)
        tangent_plane_guard: bpy.props.BoolProperty(name="AO Tangent-Plane Guard", default=True)

        def execute(self, context: Any) -> set[str]:
            resolved_out = bpy.path.abspath(self.out_dir)
            result = export_active_blender_scene(
                resolved_out,
                asset_id=self.asset_id,
                voxel_size=self.voxel_size,
                canonical_dz=self.canonical_dz,
                export_path_a=self.export_path_a,
                export_scale=self.export_scale,
                tangent_plane_guard=self.tangent_plane_guard,
            )
            self.report({"INFO"}, f"Exported {result['vsvox_path']} ({result['bytes']} bytes)")
            return {"FINISHED"}

    def register() -> None:
        bpy.utils.register_class(VS_OT_export_vsvox)

    def unregister() -> None:
        bpy.utils.unregister_class(VS_OT_export_vsvox)


def main(argv: Sequence[str] | None = None) -> int:
    """CLI entrypoint for `blender -b asset.blend --python adapters/blender/export_vsvox_from_blender.py -- ...`."""
    args = _parse_cli_args(argv)
    if bpy is None:
        raise RuntimeError(
            "Blender ('bpy') is not available in this Python environment. "
            "Run via `blender -b asset.blend --python adapters/blender/export_vsvox_from_blender.py -- --out <dir>` "
            "or call `compile_blender_parts_to_vsvox(...)` directly from Python."
        )
    clips = _load_clips_arg(args.clips) if args.clips is not None else None
    result = export_active_blender_scene(
        args.out,
        asset_id=args.asset_id,
        voxel_size=args.voxel_size,
        canonical_dz=args.canonical_dz,
        export_path_a=args.path_a,
        export_scale=args.export_scale,
        clips=clips,
        tangent_plane_guard=not args.no_tangent_plane_guard,
    )
    print(json.dumps({k: v for k, v in result.items() if k != "path_a_metadata"}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
