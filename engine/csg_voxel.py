"""Hierarchical Procedural Voxel CSG DSL (`vscsg/1` & `vscsg/2`) with dynamic bounds,
mechanical & smooth_blend organic SDF primitives, self-repairing `csg_validate()`,
`roof_locked` attachment, and direct `.vsvox` encoding.

Pure Python + NumPy (zero heavy ML / 3D dependencies).
"""

from __future__ import annotations

import copy
import math
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np

from .distance_field import extract_skin_mask
from .kitbash import ALL_MACRO_TYPES, ARCH_MACRO_TYPES, KITBASH_MACRO_TYPES, expand_kitbash_macros
from .maps import compute_sdf_normals, compute_voxel_ao
from .materials import classify_material_ids
from .palette import get_all_palettes, oklab_to_rgb_u8, parse_hex_palette, rgb_u8_to_oklab, snap_rgb_pts_oklab
from .rig_kinematics import (
    expand_clips_with_rig,
    has_rig_spec_features,
    normalize_bone_skeleton,
    normalize_ik_list,
    solve_frame_rig,
    validate_bones_and_ik,
)
from .vsvox import VsvoxFrameData, VsvoxPartData, encode_vsvox

CSG_SCHEMA = "vscsg/1"
SUPPORTED_CSG_SCHEMAS = frozenset({"vscsg/1", "vscsg/2"})
_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def _validate_safe_id(value: str, label: str = "asset_id") -> str:
    s = str(value or "").strip()
    if (
        not s
        or "\x00" in s
        or "/" in s
        or "\\" in s
        or ".." in s
        or ":" in s
        or not _SAFE_ID_RE.fullmatch(s)
    ):
        raise ValueError(
            f"Unsafe {label} {value!r}: must match ^[A-Za-z0-9][A-Za-z0-9._-]{{0,127}}$ without '..' or path separators."
        )
    return s
SMOOTH_BLEND_CHILD_TYPES = frozenset(
    {
        "box",
        "chamfer_box",
        "cylinder",
        "capsule",
        "sphere",
        "ellipsoid",
        "revolve",
        "spline_tube",
    }
)
VALID_OP_TYPES = frozenset(
    {
        "box",
        "chamfer_box",
        "wedge",
        "cylinder",
        "tube",
        "capsule",
        "polygon_extrude",
        "sphere",
        "ellipsoid",
        "voxel_list",
        "revolve",
        "spline_tube",
        "smooth_blend",
        "paint_stamp",
    }
)
VALID_PAINT_STAMP_FACES = frozenset({"front", "back", "left", "right", "top"})
_SDF_OP_TYPES = frozenset(
    {
        "box",
        "chamfer_box",
        "cylinder",
        "capsule",
        "tube",
        "sphere",
        "ellipsoid",
        "revolve",
        "spline_tube",
    }
)
VALID_BLEND_MODES = frozenset({"smooth", "chamfer", "groove"})


def _build_bayer_3d_4x4() -> np.ndarray:
    """Return a `(4, 4, 4)` float32 3D ordered-dither threshold cube in `(0, 1)`."""
    b2 = np.array([[[0, 6], [5, 3]], [[4, 2], [1, 7]]], dtype=np.int32)
    b4 = np.empty((4, 4, 4), dtype=np.int32)
    for z in range(4):
        for y in range(4):
            for x in range(4):
                b4[z, y, x] = 8 * b2[z & 1, y & 1, x & 1] + b2[(z >> 1) & 1, (y >> 1) & 1, (x >> 1) & 1]
    return (b4.astype(np.float32) + np.float32(0.5)) / np.float32(64.0)


_BAYER_3D_4X4 = _build_bayer_3d_4x4()


@dataclass
class CompiledCsgPart:
    """Single compiled hierarchical CSG part in its own dynamic local voxel grid `(Z, D, W)`."""

    part_id: str
    parent_id: str | None
    parent_idx: int  # -1 for root
    occ: np.ndarray  # (Z, D, W) bool
    rgb: np.ndarray  # (Z, D, W, 3) uint8 (base semantic albedo)
    albedo_ao_rgb: np.ndarray | None  # optional override (Zero-AO^2 after de-lighting)
    color_tag_ids: np.ndarray  # (Z, D, W) int16 (-1 empty, 0..N-1 tag index)
    color_tag_names: list[str]
    team_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    emissive_mask: np.ndarray  # (Z, D, W) float32 [0..1]
    material_ids: np.ndarray  # (Z, D, W) int16 (-1 = auto classify, 0..15 explicit)
    pivot_xyz: tuple[float, float, float]  # local (0,0,0) inside grid coords (x, y, z)
    attach_xyz: tuple[float, float, float]  # attachment in parent local space
    attach_mode: str = "free"  # "free" | "roof_locked"
    base_yaw_deg: float = 0.0
    mirror_x: bool = True
    caster_layer_default: int = 0
    world_pos_vs: tuple[float, float, float] = (0.0, 0.0, 0.0)
    world_yaw_deg: float = 0.0
    floating_components: int = 0
    motion: dict[str, Any] = field(default_factory=dict)
    recoil: dict[str, Any] = field(default_factory=dict)
    extra_frames: list[dict[str, Any]] = field(default_factory=list)
    op_tag_ids: np.ndarray | None = None  # (Z, D, W) int16 (-1 untagged, 0..M-1 tag index)
    op_tag_names: list[str] = field(default_factory=list)


def _parse_color_u8(val: Any) -> tuple[int, int, int]:
    if isinstance(val, (list, tuple)) and len(val) >= 3:
        return (
            int(max(0, min(255, round(float(val[0]))))),
            int(max(0, min(255, round(float(val[1]))))),
            int(max(0, min(255, round(float(val[2]))))),
        )
    s = str(val or "#9aa4b0").strip().lstrip("#")
    if len(s) == 3:
        s = "".join(c * 2 for c in s)
    if len(s) != 6:
        return (154, 164, 176)
    try:
        return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))
    except ValueError:
        return (154, 164, 176)


def _vec3_f(val: Any, default: tuple[float, float, float] = (0.0, 0.0, 0.0)) -> tuple[float, float, float]:
    if isinstance(val, (list, tuple)) and len(val) >= 3:
        return (float(val[0]), float(val[1]), float(val[2]))
    return default


def label_connected_components_3d(occ: np.ndarray, connectivity: int = 6) -> tuple[np.ndarray, int]:
    """Exact 3D 6-connected or 26-connected component labeling in pure Python/NumPy (zero SciPy)."""
    occ_b = np.asarray(occ, dtype=bool)
    Z, D, W = occ_b.shape
    if not occ_b.any():
        return np.zeros((Z, D, W), dtype=np.int32), 0

    conn26 = int(connectivity) >= 26
    labels = np.zeros((Z, D, W), dtype=np.int32)
    parent: list[int] = [0]
    next_id = 1

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    for z in range(Z):
        sl = occ_b[z]
        if not sl.any():
            continue
        for y in range(D):
            row = sl[y]
            if not row.any():
                continue
            x = 0
            while x < W:
                if not row[x]:
                    x += 1
                    continue
                x0 = x
                while x < W and row[x]:
                    x += 1
                x1 = x
                xa = max(0, x0 - 1) if conn26 else x0
                xb = min(W, x1 + 1) if conn26 else x1
                nbrs: set[int] = set()
                if y > 0:
                    prev_y = labels[z, y - 1, xa:xb]
                    nz = prev_y[prev_y > 0]
                    if nz.size:
                        nbrs.update(int(v) for v in np.unique(nz))
                if z > 0:
                    prev_z = labels[z - 1, y, xa:xb]
                    nz = prev_z[prev_z > 0]
                    if nz.size:
                        nbrs.update(int(v) for v in np.unique(nz))
                    if conn26:
                        if y > 0:
                            prev_zy0 = labels[z - 1, y - 1, xa:xb]
                            nz = prev_zy0[prev_zy0 > 0]
                            if nz.size:
                                nbrs.update(int(v) for v in np.unique(nz))
                        if y + 1 < D:
                            # CRITICAL 26-conn backward-diagonal neighbor (z-1, y+1)!
                            prev_zy1 = labels[z - 1, y + 1, xa:xb]
                            nz = prev_zy1[prev_zy1 > 0]
                            if nz.size:
                                nbrs.update(int(v) for v in np.unique(nz))
                if not nbrs:
                    lab = next_id
                    next_id += 1
                    parent.append(lab)
                else:
                    lab = min(find(n) for n in nbrs)
                    for n in nbrs:
                        union(lab, n)
                labels[z, y, x0:x1] = lab

    # Relabel consecutively 1..num_components
    remap = np.zeros(next_id, dtype=np.int32)
    root_map: dict[int, int] = {}
    comp_cnt = 0
    for i in range(1, next_id):
        r = find(i)
        cid = root_map.get(r)
        if cid is None:
            comp_cnt += 1
            cid = comp_cnt
            root_map[r] = cid
        remap[i] = cid
    return remap[labels], comp_cnt


CSG_MAX_COORD = 512.0
CSG_MAX_EXTENT = 256.0
CSG_MAX_AXIS_VOXELS = 256
CSG_MAX_VOLUME_VOXELS = 256 * 256 * 256
CSG_MAX_VOXEL_SIZE = 16.0
CSG_MAX_VOXEL_LIST_LEN = 65536
MAX_OP_DEPTH = 32


def _check_csg_op_depth(spec: Any, max_depth: int = MAX_OP_DEPTH) -> str | None:
    """Iteratively check CSG op/children nesting depth BEFORE deepcopy or recursion."""
    if not isinstance(spec, dict):
        return None
    parts = spec.get("parts")
    if not isinstance(parts, list):
        return None
    stack: list[tuple[Any, int]] = []
    for p in parts:
        if not isinstance(p, dict):
            continue
        ops = p.get("ops")
        if isinstance(ops, list):
            for op in ops:
                stack.append((op, 1))
    while stack:
        node, depth = stack.pop()
        if depth > max_depth:
            return f"CSG op nesting depth exceeds {max_depth}"
        if isinstance(node, dict):
            children = node.get("children")
            if isinstance(children, list):
                next_depth = depth + 1
                if next_depth > max_depth and children:
                    return f"CSG op nesting depth exceeds {max_depth}"
                for ch in children:
                    stack.append((ch, next_depth))
    return None


def _check_int_field(
    val: Any,
    label: str,
    errors: list[str],
    *,
    min_val: int | None = None,
    max_val: int | None = None,
) -> int | None:
    if isinstance(val, bool) or not isinstance(val, (int, np.integer)):
        errors.append(f"{label} must be a finite integer (got {val!r}).")
        return None
    iv = int(val)
    if min_val is not None and iv < min_val:
        errors.append(f"{label} must be >= {min_val} (got {iv}).")
        return None
    if max_val is not None and iv > max_val:
        errors.append(f"{label} must be <= {max_val} (got {iv}).")
        return None
    return iv


def _check_finite_num(
    val: Any,
    label: str,
    errors: list[str],
    *,
    min_val: float | None = None,
    max_val: float | None = None,
    min_exclusive: bool = False,
    max_exclusive: bool = False,
) -> float | None:
    if isinstance(val, bool) or not isinstance(val, (int, float, np.number)):
        errors.append(f"{label} must be a finite number (got {val!r}).")
        return None
    f = float(val)
    if not math.isfinite(f):
        errors.append(f"{label} must be finite (got {val!r}).")
        return None
    if min_val is not None:
        if (f <= min_val) if min_exclusive else (f < min_val):
            op_s = ">" if min_exclusive else ">="
            errors.append(f"{label} must be {op_s} {min_val} (got {f}).")
            return None
    if max_val is not None:
        if (f >= max_val) if max_exclusive else (f > max_val):
            op_s = "<" if max_exclusive else "<="
            errors.append(f"{label} must be {op_s} {max_val} (got {f}).")
            return None
    return f


def _check_finite_vec(
    val: Any,
    length: int,
    label: str,
    errors: list[str],
    *,
    max_abs: float | None = CSG_MAX_COORD,
    min_val: float | None = None,
    max_val: float | None = None,
    min_exclusive: bool = False,
) -> list[float] | None:
    if not isinstance(val, (list, tuple)) or len(val) < length:
        errors.append(f"{label} must be an array of {length} finite numbers.")
        return None
    out: list[float] = []
    ok = True
    for i in range(length):
        v = _check_finite_num(
            val[i],
            f"{label}[{i}]",
            errors,
            min_val=min_val if min_val is not None else (-max_abs if max_abs is not None else None),
            max_val=max_val if max_val is not None else max_abs,
            min_exclusive=min_exclusive,
        )
        if v is None:
            ok = False
        else:
            out.append(v)
    return out if ok else None


def _extract_shell_thickness(op: dict[str, Any]) -> float | None:
    """Return validated positive shell thickness if present on `op`, else None."""
    sh = op.get("shell")
    if sh is None:
        return None
    if isinstance(sh, dict):
        sh = sh.get("thickness")
    if isinstance(sh, bool) or not isinstance(sh, (int, float, np.number)):
        return None
    val = float(sh)
    if not math.isfinite(val) or val <= 0.0:
        return None
    return val


def _sample_spline_tube(
    points: Any,
    radii: list[float],
    samples: int = 20,
) -> tuple[np.ndarray, np.ndarray]:
    """Sample a 2..16-point spline curve uniformly over `u in [0, 1]` with linearly interpolated radii.

    - 2 pts: linear
    - 3 pts: exact quadratic Bézier
    - 4 pts: exact cubic Bézier
    - >= 5 pts: Catmull-Rom spline with reflected endpoints
    """
    pts = np.asarray(points, dtype=np.float64)
    m = len(pts)
    n_seg = max(4, min(64, int(samples)))
    u = np.linspace(0.0, 1.0, n_seg + 1, dtype=np.float64)
    if m == 2:
        curve = (1.0 - u)[:, None] * pts[0] + u[:, None] * pts[1]
    elif m == 3:
        om = 1.0 - u
        curve = (
            (om * om)[:, None] * pts[0]
            + (2.0 * om * u)[:, None] * pts[1]
            + (u * u)[:, None] * pts[2]
        )
    elif m == 4:
        om = 1.0 - u
        curve = (
            (om ** 3)[:, None] * pts[0]
            + (3.0 * (om ** 2) * u)[:, None] * pts[1]
            + (3.0 * om * (u ** 2))[:, None] * pts[2]
            + (u ** 3)[:, None] * pts[3]
        )
    else:
        ext = np.vstack([2.0 * pts[0] - pts[1], pts, 2.0 * pts[-1] - pts[-2]])
        seg_f = u * float(m - 1)
        seg_i = np.minimum(np.floor(seg_f).astype(np.int32), m - 2)
        t = (seg_f - seg_i)[:, None]
        t2 = t * t
        t3 = t2 * t
        p0 = ext[seg_i]
        p1 = ext[seg_i + 1]
        p2 = ext[seg_i + 2]
        p3 = ext[seg_i + 3]
        curve = 0.5 * (
            (2.0 * p1)
            + (-p0 + p2) * t
            + (2.0 * p0 - 5.0 * p1 + 4.0 * p2 - p3) * t2
            + (-p0 + 3.0 * p1 - 3.0 * p2 + p3) * t3
        )
    r_arr = np.asarray(radii, dtype=np.float64)
    if r_arr.size == 1:
        r_samp = np.full(u.shape, float(r_arr[0]), dtype=np.float64)
    else:
        r_samp = np.interp(u, np.linspace(0.0, 1.0, r_arr.size), r_arr)
    return curve.astype(np.float32), r_samp.astype(np.float32)


def _extract_spline_radii(op: dict[str, Any]) -> list[float]:
    """Return validated positive control radii list from `radii` or `radius`."""
    raw_radii = op.get("radii")
    if isinstance(raw_radii, (list, tuple)) and len(raw_radii) >= 1:
        return [float(r) for r in raw_radii]
    raw_rad = op.get("radius")
    if isinstance(raw_rad, (list, tuple)) and len(raw_rad) >= 1:
        return [float(r) for r in raw_rad]
    if raw_rad is not None and not isinstance(raw_rad, bool):
        return [float(raw_rad)]
    return [1.0]


def _annotate_errors_with_origin(
    errors: list[str],
    origin_map: dict[str, str],
    spec: dict[str, Any] | None = None,
) -> list[str]:
    """Append `[origin: <source>]` to validation error strings matching keys in `origin_map`."""
    if not origin_map or not errors:
        return errors
    clips_list = spec.get("clips") if isinstance(spec, dict) and isinstance(spec.get("clips"), list) else []
    out: list[str] = []
    for err in errors:
        if "[origin:" in err:
            out.append(err)
            continue
        origin: str | None = None
        m = re.search(r"Part '([^']+)' ops\[(\d+)\]", err)
        if m:
            pid, oi = m.group(1), m.group(2)
            origin = origin_map.get(f"parts.{pid}.ops[{oi}]")
        else:
            m = re.search(r"Part '([^']+)'", err)
            if m:
                origin = origin_map.get(f"parts.{m.group(1)}")
        if origin is None:
            m = re.search(r"Socket '([^']+)'", err)
            if m:
                origin = origin_map.get(f"sockets.{m.group(1)}")
        if origin is None:
            m = re.search(r"\bbones\.([A-Za-z0-9._-]+)", err) or re.search(r"[Bb]one '([^']+)'", err)
            if m:
                origin = origin_map.get(f"bones.{m.group(1)}")
        if origin is None:
            m = re.search(r"\bik\.([A-Za-z0-9._-]+)", err) or re.search(r"IK '([^']+)'", err)
            if m:
                origin = origin_map.get(f"ik.{m.group(1)}")
        if origin is None:
            m = re.search(r"\bclips\.([A-Za-z0-9._-]+)", err) or re.search(r"[Cc]lip '([^']+)'", err)
            if m:
                origin = origin_map.get(f"clips.{m.group(1)}")
        if origin is None:
            m = re.search(r"\bclips\[(\d+)\]", err)
            if m:
                ci = int(m.group(1))
                origin = origin_map.get(f"clips[{ci}]")
                if origin is None and 0 <= ci < len(clips_list) and isinstance(clips_list[ci], dict):
                    cid = str(clips_list[ci].get("id") or clips_list[ci].get("name") or "").strip()
                    if cid:
                        origin = origin_map.get(f"clips.{cid}")
        if origin:
            out.append(f"{err} [origin: {origin}]")
        else:
            out.append(err)
    return out


def _validate_csg_op(
    op: Any,
    pid: str,
    label: str,
    errors: list[str],
    warnings: list[str],
    *,
    allowed_types: frozenset[str] = VALID_OP_TYPES,
    _depth: int = 1,
) -> bool:
    """Validate one CSG op (and recursively validate `smooth_blend.children`). Returns True if mode == 'add'."""
    if _depth > MAX_OP_DEPTH:
        errors.append(f"Part '{pid}' {label}: CSG op nesting depth exceeds {MAX_OP_DEPTH}")
        return False
    if not isinstance(op, dict):
        errors.append(f"Part '{pid}' {label} must be an object.")
        return False
    otype = str(op.get("type", "")).strip().lower()
    if otype not in allowed_types:
        errors.append(
            f"Part '{pid}' {label} invalid type '{otype}'. Valid types: {sorted(allowed_types)}"
        )
        return False
    mode = str(op.get("mode", "add")).strip().lower()
    if mode not in ("add", "subtract"):
        errors.append(f"Part '{pid}' {label} invalid mode '{mode}' (expected 'add' or 'subtract').")

    prefix = f"Part '{pid}' {label} ({otype})"

    # Optional numeric fields shared across primitives
    if "voxel_size" in op and op["voxel_size"] is not None:
        _check_finite_num(
            op["voxel_size"],
            f"{prefix} voxel_size",
            errors,
            min_val=0.0,
            max_val=CSG_MAX_VOXEL_SIZE,
            min_exclusive=True,
        )
    if "attach_xyz" in op and op["attach_xyz"] is not None:
        _check_finite_vec(op["attach_xyz"], 3, f"{prefix} attach_xyz", errors, max_abs=CSG_MAX_COORD)
    if "pivot_xyz" in op and op["pivot_xyz"] is not None:
        _check_finite_vec(op["pivot_xyz"], 3, f"{prefix} pivot_xyz", errors, max_abs=CSG_MAX_COORD)
    if "z0" in op and op["z0"] is not None:
        _check_finite_num(op["z0"], f"{prefix} z0", errors, min_val=-CSG_MAX_COORD, max_val=CSG_MAX_COORD)
    if "z1" in op and op["z1"] is not None:
        _check_finite_num(op["z1"], f"{prefix} z1", errors, min_val=-CSG_MAX_COORD, max_val=CSG_MAX_COORD)
    if "size" in op and op["size"] is not None:
        sz = op["size"]
        if isinstance(sz, (list, tuple)):
            _check_finite_vec(sz, min(3, max(1, len(sz))), f"{prefix} size", errors, max_abs=None, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        else:
            _check_finite_num(sz, f"{prefix} size", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
    if "inner_radius" in op and op["inner_radius"] is not None:
        _check_finite_num(op["inner_radius"], f"{prefix} inner_radius", errors, min_val=0.0, max_val=CSG_MAX_EXTENT)
    if otype != "spline_tube" and "points" in op and op["points"] is not None:
        pts_extra = op["points"]
        if isinstance(pts_extra, list):
            for idx_p, pt in enumerate(pts_extra):
                if isinstance(pt, (list, tuple)):
                    _check_finite_vec(pt, len(pt), f"{prefix} points[{idx_p}]", errors, max_abs=CSG_MAX_COORD)
                else:
                    _check_finite_num(pt, f"{prefix} points[{idx_p}]", errors, min_val=-CSG_MAX_COORD, max_val=CSG_MAX_COORD)

    if "shell" in op and op["shell"] is not None:
        if otype not in _SDF_OP_TYPES and otype != "smooth_blend":
            errors.append(
                f"{prefix} 'shell' modifier is only supported on SDF ops ({sorted(_SDF_OP_TYPES | {'smooth_blend'})})."
            )
        else:
            sh = op["shell"]
            if isinstance(sh, dict):
                if "thickness" not in sh:
                    errors.append(f"{prefix} shell object requires 'thickness' (> 0).")
                else:
                    _check_finite_num(
                        sh["thickness"],
                        f"{prefix} shell.thickness",
                        errors,
                        min_val=0.0,
                        max_val=CSG_MAX_EXTENT,
                        min_exclusive=True,
                    )
            else:
                _check_finite_num(
                    sh,
                    f"{prefix} shell",
                    errors,
                    min_val=0.0,
                    max_val=CSG_MAX_EXTENT,
                    min_exclusive=True,
                )

    if otype in ("box", "chamfer_box", "wedge"):
        if "min" not in op or "max" not in op:
            errors.append(f"{prefix} requires 'min' and 'max' [x,y,z].")
        else:
            mn = _check_finite_vec(op["min"], 3, f"{prefix} min", errors, max_abs=CSG_MAX_COORD)
            mx = _check_finite_vec(op["max"], 3, f"{prefix} max", errors, max_abs=CSG_MAX_COORD)
            if mn is not None and mx is not None:
                for ax, an in enumerate(("x", "y", "z")):
                    if mn[ax] >= mx[ax]:
                        errors.append(
                            f"{prefix} has min.{an}={mn[ax]} >= max.{an}={mx[ax]}; fix so min < max."
                        )
                    elif (mx[ax] - mn[ax]) > CSG_MAX_EXTENT:
                        errors.append(
                            f"{prefix} extent along {an} ({mx[ax] - mn[ax]:.1f}) exceeds max {CSG_MAX_EXTENT}."
                        )
    elif otype == "cylinder":
        if "center" in op and op["center"] is not None:
            _check_finite_vec(op["center"], 3, f"{prefix} center", errors, max_abs=CSG_MAX_COORD)
        _check_finite_num(op.get("radius", 0.0), f"{prefix} radius", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        _check_finite_num(op.get("height", 0.0), f"{prefix} height", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        ax = str(op.get("axis", "z")).lower()
        if ax not in ("x", "y", "z"):
            errors.append(f"{prefix} invalid axis '{ax}'.")
    elif otype in ("tube", "capsule"):
        p0 = None
        p1 = None
        if "p0" not in op or "p1" not in op:
            errors.append(f"{prefix} requires 'p0' and 'p1' [x,y,z].")
        else:
            p0 = _check_finite_vec(op["p0"], 3, f"{prefix} p0", errors, max_abs=CSG_MAX_COORD)
            p1 = _check_finite_vec(op["p1"], 3, f"{prefix} p1", errors, max_abs=CSG_MAX_COORD)
        _check_finite_num(op.get("radius", 0.0), f"{prefix} radius", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        if p0 is not None and p1 is not None:
            for ax, an in enumerate(("x", "y", "z")):
                if abs(p1[ax] - p0[ax]) > CSG_MAX_EXTENT:
                    errors.append(f"{prefix} span along {an} ({abs(p1[ax] - p0[ax]):.1f}) exceeds max {CSG_MAX_EXTENT}.")
    elif otype == "polygon_extrude":
        pts = op.get("points_2d")
        if not isinstance(pts, list) or len(pts) < 3:
            errors.append(f"{prefix} requires 'points_2d' with >= 3 vertices.")
        else:
            us: list[float] = []
            vs: list[float] = []
            for idx_p, pt in enumerate(pts):
                vec = _check_finite_vec(pt, 2, f"{prefix} points_2d[{idx_p}]", errors, max_abs=CSG_MAX_COORD)
                if vec is not None:
                    us.append(vec[0])
                    vs.append(vec[1])
            if us and (max(us) - min(us)) > CSG_MAX_EXTENT:
                errors.append(f"{prefix} points_2d U span exceeds max {CSG_MAX_EXTENT}.")
            if vs and (max(vs) - min(vs)) > CSG_MAX_EXTENT:
                errors.append(f"{prefix} points_2d V span exceeds max {CSG_MAX_EXTENT}.")
        t0 = _check_finite_num(op.get("t0", 0.0), f"{prefix} t0", errors, min_val=-CSG_MAX_COORD, max_val=CSG_MAX_COORD)
        t1 = _check_finite_num(op.get("t1", 0.0), f"{prefix} t1", errors, min_val=-CSG_MAX_COORD, max_val=CSG_MAX_COORD)
        if t0 is not None and t1 is not None:
            if t0 >= t1:
                errors.append(f"{prefix} requires t0 < t1 (got {t0} >= {t1}).")
            elif (t1 - t0) > CSG_MAX_EXTENT:
                errors.append(f"{prefix} span (t1 - t0 = {t1 - t0:.1f}) exceeds max {CSG_MAX_EXTENT}.")
        ax = str(op.get("axis", "x")).lower()
        if ax not in ("x", "y", "z"):
            errors.append(f"{prefix} invalid axis '{ax}'.")
    elif otype in ("sphere", "ellipsoid"):
        if "center" in op and op["center"] is not None:
            _check_finite_vec(op["center"], 3, f"{prefix} center", errors, max_abs=CSG_MAX_COORD)
        rad = op.get("radius", 0.0)
        if isinstance(rad, (list, tuple)):
            if len(rad) < 3:
                errors.append(f"{prefix} requires 3 positive radii.")
            else:
                _check_finite_vec(rad, 3, f"{prefix} radius", errors, max_abs=None, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        else:
            _check_finite_num(rad, f"{prefix} radius", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
    elif otype == "voxel_list":
        vxs = op.get("voxels")
        if not isinstance(vxs, list) or len(vxs) == 0:
            errors.append(f"{prefix} requires non-empty 'voxels' list.")
        elif len(vxs) > CSG_MAX_VOXEL_LIST_LEN:
            errors.append(
                f"{prefix} voxels list length {len(vxs)} exceeds max {CSG_MAX_VOXEL_LIST_LEN}."
            )
        else:
            vxs_coords: list[list[float]] = []
            for idx_v, vx in enumerate(vxs):
                vec = _check_finite_vec(vx, 3, f"{prefix} voxels[{idx_v}]", errors, max_abs=CSG_MAX_COORD)
                if vec is not None:
                    vxs_coords.append(vec)
            if vxs_coords:
                for ax, an in enumerate(("x", "y", "z")):
                    vals = [c[ax] for c in vxs_coords]
                    if (max(vals) - min(vals)) > CSG_MAX_EXTENT:
                        errors.append(f"{prefix} voxel span along {an} exceeds max {CSG_MAX_EXTENT}.")
    elif otype == "revolve":
        prof = op.get("profile")
        if not isinstance(prof, list) or len(prof) < 2:
            errors.append(f"{prefix} requires 'profile' with >= 2 finite [r, h] points.")
        else:
            rs: list[float] = []
            hs: list[float] = []
            for idx_p, pt in enumerate(prof):
                if not isinstance(pt, (list, tuple)) or len(pt) < 2:
                    errors.append(f"{prefix} profile[{idx_p}] must be a [r, h] pair of finite numbers.")
                    continue
                rv = _check_finite_num(
                    pt[0],
                    f"{prefix} profile[{idx_p}][0]",
                    errors,
                    min_val=0.0,
                    max_val=CSG_MAX_EXTENT,
                )
                hv = _check_finite_num(
                    pt[1],
                    f"{prefix} profile[{idx_p}][1]",
                    errors,
                    min_val=-CSG_MAX_COORD,
                    max_val=CSG_MAX_COORD,
                )
                if rv is not None:
                    rs.append(rv)
                if hv is not None:
                    hs.append(hv)
            if rs and (max(rs) - min(rs)) > CSG_MAX_EXTENT:
                errors.append(f"{prefix} profile r span ({max(rs) - min(rs):.1f}) exceeds max {CSG_MAX_EXTENT}.")
            if hs and (max(hs) - min(hs)) > CSG_MAX_EXTENT:
                errors.append(f"{prefix} profile h span ({max(hs) - min(hs):.1f}) exceeds max {CSG_MAX_EXTENT}.")
        if "center" in op and op["center"] is not None:
            _check_finite_vec(op["center"], 3, f"{prefix} center", errors, max_abs=CSG_MAX_COORD)
        ax = str(op.get("axis", "z")).lower()
        if ax not in ("x", "y", "z"):
            errors.append(f"{prefix} invalid axis '{ax}'.")
        if "angle_range" in op and op["angle_range"] is not None:
            ar = op["angle_range"]
            if not isinstance(ar, (list, tuple)) or len(ar) != 2:
                errors.append(f"{prefix} angle_range must be [deg_min, deg_max].")
            else:
                d0 = _check_finite_num(ar[0], f"{prefix} angle_range[0]", errors, min_val=-720.0, max_val=720.0)
                d1 = _check_finite_num(ar[1], f"{prefix} angle_range[1]", errors, min_val=-720.0, max_val=720.0)
                if d0 is not None and d1 is not None and d0 >= d1:
                    errors.append(f"{prefix} angle_range requires deg_min < deg_max (got {d0} >= {d1}).")
        if "thickness" in op and op["thickness"] is not None:
            _check_finite_num(
                op["thickness"],
                f"{prefix} thickness",
                errors,
                min_val=0.0,
                max_val=CSG_MAX_EXTENT,
                min_exclusive=True,
            )
    elif otype == "spline_tube":
        pts = op.get("points")
        if not isinstance(pts, list) or len(pts) < 2 or len(pts) > 16:
            errors.append(f"{prefix} requires 'points' with 2..16 finite [x,y,z] control points.")
        else:
            coords: list[list[float]] = []
            for idx_p, pt in enumerate(pts):
                vec = _check_finite_vec(pt, 3, f"{prefix} points[{idx_p}]", errors, max_abs=CSG_MAX_COORD)
                if vec is not None:
                    coords.append(vec)
            if coords:
                for ax_i, an in enumerate(("x", "y", "z")):
                    vals = [c[ax_i] for c in coords]
                    if (max(vals) - min(vals)) > CSG_MAX_EXTENT:
                        errors.append(f"{prefix} points span along {an} ({max(vals) - min(vals):.1f}) exceeds max {CSG_MAX_EXTENT}.")
        has_radii = "radii" in op and op["radii"] is not None
        has_radius = "radius" in op and op["radius"] is not None
        if has_radii:
            rr = op["radii"]
            if not isinstance(rr, (list, tuple)) or len(rr) < 2:
                errors.append(f"{prefix} 'radii' must be an array of >= 2 positive finite numbers.")
            else:
                for ir, rv in enumerate(rr):
                    _check_finite_num(rv, f"{prefix} radii[{ir}]", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        elif has_radius:
            rad = op["radius"]
            if isinstance(rad, (list, tuple)):
                if len(rad) != 2:
                    errors.append(f"{prefix} 'radius' array must be [r0, r1] with positive finite numbers.")
                else:
                    for ir, rv in enumerate(rad):
                        _check_finite_num(rv, f"{prefix} radius[{ir}]", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
            else:
                _check_finite_num(rad, f"{prefix} radius", errors, min_val=0.0, max_val=CSG_MAX_EXTENT, min_exclusive=True)
        else:
            errors.append(f"{prefix} requires 'radius' or 'radii'.")
        if "samples" in op and op["samples"] is not None:
            _check_int_field(op["samples"], f"{prefix} samples", errors, min_val=4, max_val=64)
    elif otype == "paint_stamp":
        face = str(op.get("face", "front")).strip().lower()
        if face not in VALID_PAINT_STAMP_FACES:
            errors.append(
                f"{prefix} invalid face '{face}'. Valid faces: {sorted(VALID_PAINT_STAMP_FACES)}"
            )
        if op.get("pattern") is not None:
            pat = op["pattern"]
            if not isinstance(pat, list) or not pat or not all(isinstance(r, str) for r in pat):
                errors.append(f"{prefix} 'pattern' must be a non-empty list of ASCII row strings.")
        if op.get("origin") is not None:
            _check_finite_vec(op["origin"], 2, f"{prefix} origin", errors, max_abs=CSG_MAX_COORD)
        return False
    elif otype == "smooth_blend":
        _check_finite_num(op.get("k", 2.0), f"{prefix} k", errors, min_val=0.0, max_val=CSG_MAX_EXTENT)
        bmode = str(op.get("blend_mode", "smooth")).strip().lower()
        if bmode not in VALID_BLEND_MODES:
            errors.append(
                f"{prefix} invalid blend_mode '{bmode}'. Valid modes: {sorted(VALID_BLEND_MODES)}"
            )
        if "groove_depth" in op and op["groove_depth"] is not None:
            _check_finite_num(
                op["groove_depth"],
                f"{prefix} groove_depth",
                errors,
                min_val=0.0,
                max_val=CSG_MAX_EXTENT,
                min_exclusive=True,
            )
        children = op.get("children")
        if not isinstance(children, list) or len(children) == 0:
            errors.append(f"{prefix} requires non-empty 'children' array.")
        else:
            child_adds = 0
            sb_allowed = SMOOTH_BLEND_CHILD_TYPES | {"smooth_blend"}
            for ci, ch in enumerate(children):
                if _validate_csg_op(
                    ch,
                    pid,
                    f"{label}.children[{ci}]",
                    errors,
                    warnings,
                    allowed_types=sb_allowed,
                    _depth=_depth + 1,
                ):
                    child_adds += 1
            if child_adds == 0:
                errors.append(f"{prefix} has no 'add' children.")

    if "team" in op:
        tv = _check_finite_num(op["team"], f"{prefix} team", errors)
        if tv is not None and not (0.0 <= tv <= 1.0):
            warnings.append(f"Part '{pid}' {label} team={op['team']} outside [0, 1]; will clamp.")
    if "emissive" in op:
        ev = _check_finite_num(op["emissive"], f"{prefix} emissive", errors)
        if ev is not None and not (0.0 <= ev <= 1.0):
            warnings.append(f"Part '{pid}' {label} emissive={op['emissive']} outside [0, 1]; will clamp.")
    if "material_id" in op and op["material_id"] is not None:
        raw_mid = op["material_id"]
        if isinstance(raw_mid, bool) or not isinstance(raw_mid, (int, np.integer)):
            errors.append(f"{prefix} material_id={raw_mid!r} must be an integer in [0..15].")
        else:
            mid = int(raw_mid)
            if mid < 0 or mid > 15:
                errors.append(f"Part '{pid}' {label} material_id={mid} out of [0..15].")

    return mode == "add"


def csg_validate(spec: dict[str, Any], *, base_dir: str | Path | None = None) -> dict[str, Any]:
    """Self-repairing schema validator for `vscsg/1` and `vscsg/2` specs.

    Catches common VLM authoring mistakes (`min >= max`, cyclic `parent_id`, non-positive radius,
    empty part ops, missing `socket.parent_id`, out-of-range material/team/emissive) BEFORE
    compilation and returns actionable diagnostics for `diff_audit.json`.
    """
    errors: list[str] = []
    warnings: list[str] = []

    if not isinstance(spec, dict):
        return {"ok": False, "errors": ["CSG spec root must be a JSON object."], "warnings": []}
    depth_err = _check_csg_op_depth(spec)
    if depth_err is not None:
        return {"ok": False, "errors": [depth_err], "warnings": []}
    from .spec_kits import resolve_spec_inheritance

    try:
        spec, origin_map = resolve_spec_inheritance(spec, base_dir=base_dir)
    except ValueError as exc:
        return {"ok": False, "errors": [str(exc)], "warnings": []}
    depth_err = _check_csg_op_depth(spec)
    if depth_err is not None:
        return {"ok": False, "errors": _annotate_errors_with_origin([depth_err], origin_map), "warnings": []}
    if "schema" in spec and str(spec.get("schema")).strip() not in SUPPORTED_CSG_SCHEMAS:
        errors.append(
            f"Unsupported schema '{spec.get('schema')}'. Expected one of {sorted(SUPPORTED_CSG_SCHEMAS)}."
        )
    raw_asset_id = spec.get("asset_id")
    if raw_asset_id is not None and str(raw_asset_id) != "":
        try:
            _validate_safe_id(str(raw_asset_id), "asset_id")
        except ValueError as exc:
            errors.append(str(exc))
    if "voxel_size" in spec and spec["voxel_size"] is not None:
        _check_finite_num(spec["voxel_size"], "Spec voxel_size", errors, min_val=0.0, max_val=CSG_MAX_VOXEL_SIZE, min_exclusive=True)
    if "canonical_dz" in spec and spec["canonical_dz"] is not None:
        _check_finite_num(spec["canonical_dz"], "Spec canonical_dz", errors, min_val=0.0, max_val=CSG_MAX_VOXEL_SIZE, min_exclusive=True)
    spec = expand_kitbash_macros(spec)

    parts = spec.get("parts")
    if not isinstance(parts, list) or len(parts) == 0:
        errors.append("Spec must contain a non-empty 'parts' array.")
        return {"ok": False, "errors": errors, "warnings": warnings}

    seen_ids: set[str] = set()
    parent_map: dict[str, str | None] = {}
    root_count = 0

    for pi, p in enumerate(parts):
        if not isinstance(p, dict):
            errors.append(f"parts[{pi}] must be an object.")
            continue
        pid = str(p.get("id", "")).strip()
        if not pid:
            errors.append(f"parts[{pi}] is missing non-empty 'id'.")
            continue
        try:
            pid = _validate_safe_id(str(p.get("id", "")), f"parts[{pi}].id")
        except ValueError as exc:
            errors.append(str(exc))
            continue
        if pid in seen_ids:
            errors.append(f"Duplicate part id '{pid}'.")
        seen_ids.add(pid)
        par = p.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        parent_map[pid] = par_s
        if par_s is None:
            root_count += 1

        if "attach_xyz" in p and p["attach_xyz"] is not None:
            _check_finite_vec(p["attach_xyz"], 3, f"Part '{pid}' attach_xyz", errors, max_abs=CSG_MAX_COORD)
        if "pivot_xyz" in p and p["pivot_xyz"] is not None:
            _check_finite_vec(p["pivot_xyz"], 3, f"Part '{pid}' pivot_xyz", errors, max_abs=CSG_MAX_COORD)
        if "base_yaw_deg" in p and p["base_yaw_deg"] is not None:
            _check_finite_num(p["base_yaw_deg"], f"Part '{pid}' base_yaw_deg", errors)
        if "voxel_size" in p and p["voxel_size"] is not None:
            _check_finite_num(p["voxel_size"], f"Part '{pid}' voxel_size", errors, min_val=0.0, max_val=CSG_MAX_VOXEL_SIZE, min_exclusive=True)

        att_mode = str(p.get("attach_mode", "free")).strip().lower()
        if att_mode not in ("free", "roof_locked"):
            warnings.append(f"Part '{pid}' has unknown attach_mode '{att_mode}'; expected 'free' or 'roof_locked'.")

        ops = p.get("ops")
        if not isinstance(ops, list) or len(ops) == 0:
            errors.append(f"Part '{pid}' must contain a non-empty 'ops' array.")
            continue

        part_err_start = len(errors)
        add_ops = 0
        for oi, op in enumerate(ops):
            if _validate_csg_op(op, pid, f"ops[{oi}]", errors, warnings):
                add_ops += 1

        if add_ops == 0:
            errors.append(f"Part '{pid}' has no 'add' operations (would compile empty).")
        elif len(errors) == part_err_start:
            # Verify combined part bounding box fits voxel grid caps
            bx0, by0, bz0 = 1e9, 1e9, 1e9
            bx1, by1, bz1 = -1e9, -1e9, -1e9
            for op in ops:
                if str(op.get("mode", "add")).lower() != "add" or str(op.get("type", "")).lower() == "paint_stamp":
                    continue
                x0, x1, y0, y1, z0, z1 = _op_bounds_local(op, bool(op.get("mirror_x", False)))
                bx0, bx1 = min(bx0, x0), max(bx1, x1)
                by0, by1 = min(by0, y0), max(by1, y1)
                bz0, bz1 = min(bz0, z0), max(bz1, z1)
            if bx1 > bx0:
                if not all(math.isfinite(v) for v in (bx0, bx1, by0, by1, bz0, bz1)):
                    errors.append(f"Part '{pid}' bounds are non-finite.")
                else:
                    gw = max(1, int(math.ceil(bx1)) - int(math.floor(bx0)))
                    gd = max(1, int(math.ceil(by1)) - int(math.floor(by0)))
                    gz = max(1, int(math.ceil(bz1)) - int(math.floor(bz0)))
                    if max(gw, gd, gz) > CSG_MAX_AXIS_VOXELS or (gw * gd * gz) > CSG_MAX_VOLUME_VOXELS:
                        errors.append(
                            f"Part '{pid}' grid bounds ({gw}x{gd}x{gz}) exceed max {CSG_MAX_AXIS_VOXELS} voxels/axis."
                        )

    if root_count == 0:
        errors.append("Hierarchy has no root part (`parent_id: null`).")

    # Verify parent references exist and contain NO cycles
    for pid, par in parent_map.items():
        if par is not None and par not in seen_ids:
            errors.append(f"Part '{pid}' references unknown parent_id '{par}'. Valid part_ids: {sorted(seen_ids)}")
            continue
        cur = par
        visited = {pid}
        while cur is not None and cur in parent_map:
            if cur in visited:
                errors.append(f"Cyclic parent_id hierarchy detected involving '{pid}' -> '{cur}'.")
                break
            visited.add(cur)
            cur = parent_map[cur]

    # Verify sockets reference valid part_ids
    for si, s in enumerate(spec.get("sockets") or []):
        if not isinstance(s, dict):
            errors.append(f"sockets[{si}] must be an object.")
            continue
        spid = str(s.get("parent_id", "")).strip()
        if spid and spid not in seen_ids:
            errors.append(
                f"Socket '{s.get('id', si)}' references unknown parent_id '{spid}'. Valid part_ids: {sorted(seen_ids)}"
            )

    # Strictly validate optional `clips` array
    if "clips" in spec and spec["clips"] is not None:
        clips = spec["clips"]
        if not isinstance(clips, list):
            errors.append("Spec 'clips' must be an array of objects.")
        else:
            for ci, clip in enumerate(clips):
                clabel = f"clips[{ci}]"
                if not isinstance(clip, dict):
                    errors.append(f"{clabel} must be an object.")
                    continue
                if "name" in clip and clip["name"] is not None:
                    if not isinstance(clip["name"], str) or not clip["name"].strip():
                        errors.append(f"{clabel}.name must be a non-empty string.")
                if "id" in clip and clip["id"] is not None:
                    if not isinstance(clip["id"], str) or not clip["id"].strip():
                        errors.append(f"{clabel}.id must be a non-empty string.")
                clip_name = (
                    clip.get("name")
                    if clip.get("name") is not None
                    else clip.get("id")
                )
                if not isinstance(clip_name, str) or not clip_name.strip():
                    errors.append(f"{clabel} requires a non-empty 'name' or 'id' string.")
                if "frame_count" in clip and clip["frame_count"] is not None:
                    _check_int_field(clip["frame_count"], f"{clabel}.frame_count", errors, min_val=1, max_val=64)
                if "count" in clip and clip["count"] is not None:
                    _check_int_field(clip["count"], f"{clabel}.count", errors, min_val=1, max_val=64)
                if "start" in clip and clip["start"] is not None:
                    _check_int_field(clip["start"], f"{clabel}.start", errors, min_val=0)
                if "fps" in clip and clip["fps"] is not None:
                    _check_finite_num(clip["fps"], f"{clabel}.fps", errors, min_val=0.0, max_val=240.0, min_exclusive=True)
                if "shadow_stride" in clip and clip["shadow_stride"] is not None:
                    _check_int_field(clip["shadow_stride"], f"{clabel}.shadow_stride", errors, min_val=1, max_val=64)
                for list_key in ("frames", "keyframes"):
                    if list_key not in clip or clip[list_key] is None:
                        continue
                    entries = clip[list_key]
                    if list_key == "frames" and isinstance(entries, int) and not isinstance(entries, bool):
                        _check_int_field(entries, f"{clabel}.frames", errors, min_val=1, max_val=64)
                        continue
                    if not isinstance(entries, list):
                        errors.append(f"{clabel}.{list_key} must be an array of objects.")
                        continue
                    if len(entries) > 64:
                        errors.append(f"{clabel}.{list_key} length ({len(entries)}) exceeds max 64.")
                    for ki, kf in enumerate(entries):
                        klabel = f"{clabel}.{list_key}[{ki}]"
                        if not isinstance(kf, dict):
                            errors.append(f"{klabel} must be an object.")
                            continue
                        if "frame" in kf and kf["frame"] is not None:
                            _check_int_field(kf["frame"], f"{klabel}.frame", errors, min_val=0)

    if has_rig_spec_features(spec):
        rig_errs, rig_warns = validate_bones_and_ik(spec)
        errors.extend(rig_errs)
        warnings.extend(rig_warns)

    if origin_map and errors:
        errors = _annotate_errors_with_origin(errors, origin_map, spec=spec)

    return {"ok": len(errors) == 0, "errors": errors, "warnings": warnings}


def _op_bounds_local(op: dict[str, Any], mirror_x: bool) -> tuple[float, float, float, float, float, float]:
    otype = str(op.get("type", "")).lower()
    if otype == "paint_stamp":
        return 0.0, 0.0, 0.0, 0.0, 0.0, 0.0
    if otype in ("box", "chamfer_box", "wedge"):
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
    elif otype == "cylinder":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        r = float(op["radius"])
        h = float(op["height"])
        ax = str(op.get("axis", "z")).lower()
        if ax == "z":
            x0, x1, y0, y1, z0, z1 = cx - r, cx + r, cy - r, cy + r, cz, cz + h
        elif ax == "y":
            x0, x1, y0, y1, z0, z1 = cx - r, cx + r, cy, cy + h, cz - r, cz + r
        else:
            x0, x1, y0, y1, z0, z1 = cx, cx + h, cy - r, cy + r, cz - r, cz + r
    elif otype in ("tube", "capsule"):
        p0 = _vec3_f(op["p0"])
        p1 = _vec3_f(op["p1"])
        r = float(op["radius"]) + 0.5
        x0, x1 = min(p0[0], p1[0]) - r, max(p0[0], p1[0]) + r
        y0, y1 = min(p0[1], p1[1]) - r, max(p0[1], p1[1]) + r
        z0, z1 = min(p0[2], p1[2]) - r, max(p0[2], p1[2]) + r
    elif otype == "polygon_extrude":
        pts = np.asarray(op["points_2d"], dtype=np.float64)
        u0, u1 = float(pts[:, 0].min()), float(pts[:, 0].max())
        v0, v1 = float(pts[:, 1].min()), float(pts[:, 1].max())
        t0, t1 = float(op["t0"]), float(op["t1"])
        ax = str(op.get("axis", "x")).lower()
        if ax == "x":
            x0, x1, y0, y1, z0, z1 = t0, t1, u0, u1, v0, v1
        elif ax == "y":
            x0, x1, y0, y1, z0, z1 = u0, u1, t0, t1, v0, v1
        else:
            x0, x1, y0, y1, z0, z1 = u0, u1, v0, v1, t0, t1
    elif otype in ("sphere", "ellipsoid"):
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        rad = op["radius"]
        rx, ry, rz = _vec3_f(rad) if isinstance(rad, (list, tuple)) else (float(rad), float(rad), float(rad))
        x0, x1, y0, y1, z0, z1 = cx - rx, cx + rx, cy - ry, cy + ry, cz - rz, cz + rz
    elif otype == "revolve":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        prof = np.asarray(op["profile"], dtype=np.float64)
        r_max = float(prof[:, 0].max())
        h_min, h_max = float(prof[:, 1].min()), float(prof[:, 1].max())
        t_pad = 0.5 * float(op.get("thickness", 0.0)) if op.get("thickness") is not None else 0.0
        r_pad = r_max + t_pad
        ax = str(op.get("axis", "z")).lower()
        if ax == "z":
            x0, x1, y0, y1, z0, z1 = cx - r_pad, cx + r_pad, cy - r_pad, cy + r_pad, cz + h_min - t_pad, cz + h_max + t_pad
        elif ax == "y":
            x0, x1, y0, y1, z0, z1 = cx - r_pad, cx + r_pad, cy + h_min - t_pad, cy + h_max + t_pad, cz - r_pad, cz + r_pad
        else:
            x0, x1, y0, y1, z0, z1 = cx + h_min - t_pad, cx + h_max + t_pad, cy - r_pad, cy + r_pad, cz - r_pad, cz + r_pad
    elif otype == "spline_tube":
        pts_raw = np.asarray(op["points"], dtype=np.float64)
        radii = _extract_spline_radii(op)
        if len(pts_raw) >= 5:
            curve_pts, _ = _sample_spline_tube(pts_raw, radii, int(op.get("samples", 20)))
            all_pts = np.vstack([pts_raw, curve_pts.astype(np.float64)])
        else:
            all_pts = pts_raw
        r_pad = max(radii) + 0.5
        x0, y0, z0 = float(all_pts[:, 0].min()) - r_pad, float(all_pts[:, 1].min()) - r_pad, float(all_pts[:, 2].min()) - r_pad
        x1, y1, z1 = float(all_pts[:, 0].max()) + r_pad, float(all_pts[:, 1].max()) + r_pad, float(all_pts[:, 2].max()) + r_pad
    elif otype == "voxel_list":
        arr = np.asarray(op["voxels"], dtype=np.float64)
        x0, y0, z0 = float(arr[:, 0].min()), float(arr[:, 1].min()), float(arr[:, 2].min())
        x1, y1, z1 = float(arr[:, 0].max()) + 1.0, float(arr[:, 1].max()) + 1.0, float(arr[:, 2].max()) + 1.0
    elif otype == "paint_stamp":
        face = str(op.get("face", "front")).strip().lower()
        if face not in VALID_PAINT_STAMP_FACES:
            errors.append(
                f"{prefix} invalid face '{face}'. Valid faces: {sorted(VALID_PAINT_STAMP_FACES)}"
            )
        if op.get("pattern") is not None:
            pat = op["pattern"]
            if not isinstance(pat, list) or not pat or not all(isinstance(r, str) for r in pat):
                errors.append(f"{prefix} 'pattern' must be a non-empty list of ASCII row strings.")
        if op.get("origin") is not None:
            _check_finite_vec(op["origin"], 2, f"{prefix} origin", errors, max_abs=CSG_MAX_COORD)
        return False
    elif otype == "smooth_blend":
        k_val = max(0.0, float(op.get("k", 2.0)))
        pad = float(math.ceil(0.5 * k_val) + 1)
        shell_t_sb = _extract_shell_thickness(op)
        if shell_t_sb is not None:
            pad += 0.5 * shell_t_sb
        ux0, uy0, uz0 = 1e9, 1e9, 1e9
        ux1, uy1, uz1 = -1e9, -1e9, -1e9
        for ch in op.get("children") or []:
            if str(ch.get("mode", "add")).lower() != "add":
                continue
            cx0, cx1, cy0, cy1, cz0, cz1 = _op_bounds_local(ch, bool(ch.get("mirror_x", False)))
            if bool(ch.get("_side_mirror_flip", False)):
                cx0, cx1 = -cx1, -cx0
            ux0, ux1 = min(ux0, cx0), max(ux1, cx1)
            uy0, uy1 = min(uy0, cy0), max(uy1, cy1)
            uz0, uz1 = min(uz0, cz0), max(uz1, cz1)
        if ux1 <= ux0:
            ux0, ux1, uy0, uy1, uz0, uz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0
        x0, x1 = ux0 - pad, ux1 + pad
        y0, y1 = uy0 - pad, uy1 + pad
        z0, z1 = uz0 - pad, uz1 + pad
    else:
        return (0.0, 1.0, 0.0, 1.0, 0.0, 1.0)

    if otype in _SDF_OP_TYPES:
        shell_t = _extract_shell_thickness(op)
        if shell_t is not None:
            spad = 0.5 * shell_t
            x0, x1 = x0 - spad, x1 + spad
            y0, y1 = y0 - spad, y1 + spad
            z0, z1 = z0 - spad, z1 + spad

    if mirror_x:
        x0, x1 = min(x0, -x1), max(x1, -x0)
    return (x0, x1, y0, y1, z0, z1)


def _point_in_polygon_2d(u: np.ndarray, v: np.ndarray, poly: np.ndarray) -> np.ndarray:
    """Vectorized even-odd point-in-polygon test in pure NumPy."""
    inside = np.zeros(u.shape, dtype=bool)
    n = len(poly)
    for i in range(n):
        u0, v0 = float(poly[i, 0]), float(poly[i, 1])
        u1, v1 = float(poly[(i + 1) % n, 0]), float(poly[(i + 1) % n, 1])
        cond_v = (v0 > v) != (v1 > v)
        denom = (v1 - v0) if abs(v1 - v0) > 1e-12 else 1e-12
        u_int = u0 + (v - v0) * (u1 - u0) / denom
        inside ^= cond_v & (u < u_int)
    return inside


def _eval_op_mask(
    op: dict[str, Any],
    xs: np.ndarray,  # (W,) voxel centers in local space
    ys: np.ndarray,  # (D,)
    zs: np.ndarray,  # (Z,)
    mirror_flip: bool = False,
) -> np.ndarray:
    """Evaluate one CSG primitive onto the `(Z, D, W)` boolean grid."""
    Z, D, W = len(zs), len(ys), len(xs)
    x_eval = -xs if mirror_flip else xs
    otype = str(op.get("type", "")).lower()

    if otype in ("revolve", "spline_tube") or (
        _extract_shell_thickness(op) is not None and otype in _SDF_OP_TYPES
    ):
        bx0, bx1, by0, by1, bz0, bz1 = _op_bounds_local(op, False)
        if mirror_flip:
            bx0, bx1 = -bx1, -bx0
        pad = 1.0
        ix_i = np.nonzero((xs >= bx0 - pad) & (xs <= bx1 + pad))[0]
        iy_i = np.nonzero((ys >= by0 - pad) & (ys <= by1 + pad))[0]
        iz_i = np.nonzero((zs >= bz0 - pad) & (zs <= bz1 + pad))[0]
        out = np.zeros((Z, D, W), dtype=bool)
        if ix_i.size == 0 or iy_i.size == 0 or iz_i.size == 0:
            return out
        gz, gy, gx = np.meshgrid(zs[iz_i], ys[iy_i], xs[ix_i], indexing="ij")
        out[np.ix_(iz_i, iy_i, ix_i)] = (
            _sdf_op_on_3d_coords(op, gx, gy, gz, mirror_flip) <= np.float32(0.0)
        )
        return out

    if otype == "box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        mx = (x_eval >= x0) & (x_eval <= x1)
        my = (ys >= y0) & (ys <= y1)
        mz = (zs >= z0) & (zs <= z1)
        return mz[:, None, None] & my[None, :, None] & mx[None, None, :]

    if otype == "chamfer_box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        cxy = max(0.0, float(op.get("chamfer_xy", 0.0)))
        cz = max(0.0, float(op.get("chamfer_z", 0.0)))
        cz_bot = max(0.0, float(op.get("chamfer_z_bottom", 0.0)))
        mx = (x_eval >= x0) & (x_eval <= x1)
        my = (ys >= y0) & (ys <= y1)
        mz = (zs >= z0) & (zs <= z1)
        mask = mz[:, None, None] & my[None, :, None] & mx[None, None, :]
        if not mask.any():
            return mask
        cx = 0.5 * (x0 + x1)
        cy = 0.5 * (y0 + y1)
        hx = 0.5 * (x1 - x0)
        hy = 0.5 * (y1 - y0)
        dx = np.abs(x_eval - cx)[None, None, :]
        dy = np.abs(ys - cy)[None, :, None]
        if cxy > 1e-4:
            ex = np.maximum(0.0, dx - max(0.0, hx - cxy))
            ey = np.maximum(0.0, dy - max(0.0, hy - cxy))
            mask &= (ex + ey) <= (cxy + 1e-4)
        if cz > 1e-4:
            ez = np.maximum(0.0, zs[:, None, None] - (z1 - cz))
            exz = np.maximum(0.0, dx - max(0.0, hx - cz))
            eyz = np.maximum(0.0, dy - max(0.0, hy - cz))
            mask &= (exz + ez) <= (cz + 1e-4)
            mask &= (eyz + ez) <= (cz + 1e-4)
        if cz_bot > 1e-4:
            ezb = np.maximum(0.0, (z0 + cz_bot) - zs[:, None, None])
            exb = np.maximum(0.0, dx - max(0.0, hx - cz_bot))
            eyb = np.maximum(0.0, dy - max(0.0, hy - cz_bot))
            mask &= (exb + ezb) <= (cz_bot + 1e-4)
            mask &= (eyb + ezb) <= (cz_bot + 1e-4)
        return mask

    if otype == "wedge":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        mx = (x_eval >= x0) & (x_eval <= x1)
        my = (ys >= y0) & (ys <= y1)
        mz = (zs >= z0) & (zs <= z1)
        mask = mz[:, None, None] & my[None, :, None] & mx[None, None, :]
        if not mask.any():
            return mask
        sa = str(op.get("slope_axis", "+y")).strip().lower()
        # t=0 -> full height z1; t=1 -> tapers down to z0 (or inverted if slope_bottom=True)
        if sa in ("+y", "y"):
            t = (ys[None, :, None] - y0) / max(1e-6, y1 - y0)
        elif sa == "-y":
            t = (y1 - ys[None, :, None]) / max(1e-6, y1 - y0)
        elif sa in ("+x", "x"):
            t = (x_eval[None, None, :] - x0) / max(1e-6, x1 - x0)
        else:  # "-x"
            t = (x1 - x_eval[None, None, :]) / max(1e-6, x1 - x0)
        t = np.clip(t, 0.0, 1.0)
        if bool(op.get("slope_bottom", False)):
            z_floor = z0 + t * (z1 - z0)
            mask &= zs[:, None, None] >= z_floor
        else:
            z_ceil = z1 - t * (z1 - z0)
            mask &= zs[:, None, None] <= z_ceil
        return mask

    if otype == "cylinder":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        r = float(op["radius"])
        h = float(op["height"])
        ax = str(op.get("axis", "z")).lower()
        r2 = r * r
        if ax == "z":
            mz = (zs >= cz) & (zs <= cz + h)
            xy = ((x_eval[None, :] - cx) ** 2 + (ys[:, None] - cy) ** 2) <= r2
            return mz[:, None, None] & xy[None, :, :]
        elif ax == "y":
            my = (ys >= cy) & (ys <= cy + h)
            xz = ((x_eval[None, :] - cx) ** 2 + (zs[:, None] - cz) ** 2) <= r2
            return my[None, :, None] & xz[:, None, :]
        else:
            mx = (x_eval >= cx) & (x_eval <= cx + h)
            yz = ((ys[None, :] - cy) ** 2 + (zs[:, None] - cz) ** 2) <= r2
            return mx[None, None, :] & yz[:, :, None]

    if otype in ("tube", "capsule"):
        p0 = np.asarray(_vec3_f(op["p0"]), dtype=np.float32)
        p1 = np.asarray(_vec3_f(op["p1"]), dtype=np.float32)
        r = float(op["radius"])
        cap = str(op.get("cap", "round" if otype == "capsule" else "flat")).lower()
        ab = p1 - p0
        ab2 = float(np.dot(ab, ab))
        # Restrict evaluation to tight index bbox for speed
        pad = r + 1.0
        mx = (x_eval >= min(p0[0], p1[0]) - pad) & (x_eval <= max(p0[0], p1[0]) + pad)
        my = (ys >= min(p0[1], p1[1]) - pad) & (ys <= max(p0[1], p1[1]) + pad)
        mz = (zs >= min(p0[2], p1[2]) - pad) & (zs <= max(p0[2], p1[2]) + pad)
        out = np.zeros((Z, D, W), dtype=bool)
        iz_i = np.nonzero(mz)[0]
        iy_i = np.nonzero(my)[0]
        ix_i = np.nonzero(mx)[0]
        if iz_i.size == 0 or iy_i.size == 0 or ix_i.size == 0:
            return out
        gz, gy, gx = np.meshgrid(zs[iz_i], ys[iy_i], x_eval[ix_i], indexing="ij")
        if ab2 < 1e-8:
            d2 = (gx - p0[0]) ** 2 + (gy - p0[1]) ** 2 + (gz - p0[2]) ** 2
            sub = d2 <= (r * r)
        else:
            t_raw = ((gx - p0[0]) * ab[0] + (gy - p0[1]) * ab[1] + (gz - p0[2]) * ab[2]) / ab2
            t_c = np.clip(t_raw, 0.0, 1.0)
            px = p0[0] + t_c * ab[0]
            py = p0[1] + t_c * ab[1]
            pz = p0[2] + t_c * ab[2]
            d2 = (gx - px) ** 2 + (gy - py) ** 2 + (gz - pz) ** 2
            sub = d2 <= (r * r)
            if cap == "flat":
                sub &= (t_raw >= 0.0) & (t_raw <= 1.0)
        out[np.ix_(iz_i, iy_i, ix_i)] = sub
        return out

    if otype == "polygon_extrude":
        poly = np.asarray(op["points_2d"], dtype=np.float64)
        t0, t1 = float(op["t0"]), float(op["t1"])
        ax = str(op.get("axis", "x")).lower()
        if ax == "x":
            mx = (x_eval >= t0) & (x_eval <= t1)
            vv, uu = np.meshgrid(zs, ys, indexing="ij")  # (Z, D): u=y, v=z
            in2 = _point_in_polygon_2d(uu, vv, poly)
            return in2[:, :, None] & mx[None, None, :]
        elif ax == "y":
            my = (ys >= t0) & (ys <= t1)
            vv, uu = np.meshgrid(zs, x_eval, indexing="ij")  # (Z, W): u=x, v=z
            in2 = _point_in_polygon_2d(uu, vv, poly)
            return in2[:, None, :] & my[None, :, None]
        else:
            mz = (zs >= t0) & (zs <= t1)
            vv, uu = np.meshgrid(ys, x_eval, indexing="ij")  # (D, W): u=x, v=y
            in2 = _point_in_polygon_2d(uu, vv, poly)
            return mz[:, None, None] & in2[None, :, :]

    if otype in ("sphere", "ellipsoid"):
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        rad = op["radius"]
        rx, ry, rz = _vec3_f(rad) if isinstance(rad, (list, tuple)) else (float(rad), float(rad), float(rad))
        d2 = (
            ((x_eval[None, None, :] - cx) / max(1e-5, rx)) ** 2
            + ((ys[None, :, None] - cy) / max(1e-5, ry)) ** 2
            + ((zs[:, None, None] - cz) / max(1e-5, rz)) ** 2
        )
        return d2 <= 1.0

    if otype == "voxel_list":
        out = np.zeros((Z, D, W), dtype=bool)
        if W == 0 or D == 0 or Z == 0:
            return out
        x_base = float(xs[0] - 0.5)
        y_base = float(ys[0] - 0.5)
        z_base = float(zs[0] - 0.5)
        for v in op.get("voxels", []):
            vx, vy, vz = float(v[0]), float(v[1]), float(v[2])
            if mirror_flip:
                vx = -vx - 1.0
            ix = int(round(vx - x_base))
            iy = int(round(vy - y_base))
            iz = int(round(vz - z_base))
            if 0 <= ix < W and 0 <= iy < D and 0 <= iz < Z:
                out[iz, iy, ix] = True
        return out

    return np.zeros((Z, D, W), dtype=bool)


_VOX_KEY_BIAS = 1 << 19
_VOX_KEY_MASK = (1 << 20) - 1


def pack_voxel_keys_i64(ix: np.ndarray, iy: np.ndarray, iz: np.ndarray) -> np.ndarray:
    """Pack integer 3D voxel coordinates into sorted unique non-negative `int64` keys (20 bits/axis)."""
    if ix.size == 0:
        return np.zeros((0,), dtype=np.int64)
    kx = (ix.astype(np.int64) + _VOX_KEY_BIAS) & _VOX_KEY_MASK
    ky = (iy.astype(np.int64) + _VOX_KEY_BIAS) & _VOX_KEY_MASK
    kz = (iz.astype(np.int64) + _VOX_KEY_BIAS) & _VOX_KEY_MASK
    keys = (kx << 40) | (ky << 20) | kz
    return np.unique(keys)


def unpack_voxel_keys_i64(keys: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Unpack `pack_voxel_keys_i64` keys back into integer `(ix, iy, iz)` arrays."""
    k = np.asarray(keys, dtype=np.int64)
    ix = ((k >> 40) & _VOX_KEY_MASK) - _VOX_KEY_BIAS
    iy = ((k >> 20) & _VOX_KEY_MASK) - _VOX_KEY_BIAS
    iz = (k & _VOX_KEY_MASK) - _VOX_KEY_BIAS
    return ix, iy, iz


def _mask_to_world_voxel_keys(
    mask: np.ndarray,
    cp: CompiledCsgPart,
    canonical_dz: float,
    extra_pos_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
) -> np.ndarray:
    if not mask.any():
        return np.zeros((0,), dtype=np.int64)
    cz, cy, cx = np.nonzero(mask)
    wyr = math.radians(float(cp.world_yaw_deg))
    cw, sw = math.cos(wyr), math.sin(wyr)
    lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
    ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
    lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * float(canonical_dz)
    wx = cp.world_pos_vs[0] + extra_pos_xyz[0] + cw * lx - sw * ly
    wy = cp.world_pos_vs[1] + extra_pos_xyz[1] + sw * lx + cw * ly
    wz = cp.world_pos_vs[2] + extra_pos_xyz[2] + lz
    return pack_voxel_keys_i64(
        np.floor(wx).astype(np.int64),
        np.floor(wy).astype(np.int64),
        np.floor(wz).astype(np.int64),
    )


def _apply_paint_stamp_to_grid(
    op: dict[str, Any],
    occ: np.ndarray,
    rgb: np.ndarray,
    tag_ids: np.ndarray,
    tag_names: list[str],
    tag_to_id: dict[str, int],
    team: np.ndarray,
    emissive: np.ndarray,
    mat_ids: np.ndarray,
    ix0: int,
    iy0: int,
    iz0: int,
    pid: str,
) -> int:
    """Paint the first visible occupied voxel along `face` without ever creating occupancy in empty air."""
    Z, D, W = occ.shape
    if not occ.any():
        return 0
    face = str(op.get("face", "front")).strip().lower()
    col = _parse_color_u8(op.get("color"))
    tname = str(op.get("color_tag") or f"{pid}:stamp:#{col[0]:02x}{col[1]:02x}{col[2]:02x}")
    tid = tag_to_id.get(tname)
    if tid is None:
        tid = len(tag_names)
        tag_to_id[tname] = tid
        tag_names.append(tname)
    has_em = op.get("emissive") is not None
    em_val = float(max(0.0, min(1.0, float(op.get("emissive", 0.0))))) if has_em else None
    has_tm = op.get("team") is not None
    tm_val = float(max(0.0, min(1.0, float(op.get("team", 0.0))))) if has_tm else None
    has_mat = op.get("material_id") is not None
    mat_val = int(max(0, min(15, int(op["material_id"])))) if has_mat else None

    # Build 2D stamp mask in (v_row, u_col) where row 0 is top of pattern / highest v
    pat = op.get("pattern")
    if isinstance(pat, list) and pat:
        ph = len(pat)
        pw = max((len(r) for r in pat), default=0)
        mask_2d = np.zeros((ph, pw), dtype=bool)
        for r_i, row_s in enumerate(pat):
            for c_i, ch in enumerate(row_s):
                if ch not in (" ", ".", "0"):
                    mask_2d[r_i, c_i] = True
    else:
        sz = op.get("size", [2, 2])
        if isinstance(sz, (list, tuple)) and len(sz) >= 2:
            pw = max(1, int(round(float(sz[0]))))
            ph = max(1, int(round(float(sz[1]))))
        else:
            pw = ph = max(1, int(round(float(sz))))
        mask_2d = np.ones((ph, pw), dtype=bool)

    orig = op.get("origin")
    # Default origin centers stamp on face
    if orig is not None:
        u0 = int(round(float(orig[0])))
        v0 = int(round(float(orig[1])))
        origin_world = True
    else:
        u0 = 0
        v0 = 0
        origin_world = False

    painted = 0
    ph, pw = mask_2d.shape
    for r_i in range(ph):
        for c_i in range(pw):
            if not mask_2d[r_i, c_i]:
                continue
            # r_i=0 is top (highest v) -> v_off = (ph - 1 - r_i)
            u_off = c_i
            v_off = (ph - 1) - r_i
            if face in ("front", "back"):
                gx = (u0 + u_off - ix0) if origin_world else ((W - pw) // 2 + u_off)
                gz = (v0 + v_off - iz0) if origin_world else ((Z - ph) // 2 + v_off)
                if not (0 <= gx < W and 0 <= gz < Z):
                    continue
                col_occ = occ[gz, :, gx]
                if not col_occ.any():
                    continue
                gy = int((D - 1) - np.argmax(col_occ[::-1])) if face == "front" else int(np.argmax(col_occ))
            elif face in ("left", "right"):
                gy = (u0 + u_off - iy0) if origin_world else ((D - pw) // 2 + u_off)
                gz = (v0 + v_off - iz0) if origin_world else ((Z - ph) // 2 + v_off)
                if not (0 <= gy < D and 0 <= gz < Z):
                    continue
                row_occ = occ[gz, gy, :]
                if not row_occ.any():
                    continue
                gx = int(np.argmax(row_occ)) if face == "left" else int((W - 1) - np.argmax(row_occ[::-1]))
            else:  # top
                gx = (u0 + u_off - ix0) if origin_world else ((W - pw) // 2 + u_off)
                gy = (v0 + v_off - iy0) if origin_world else ((D - ph) // 2 + v_off)
                if not (0 <= gx < W and 0 <= gy < D):
                    continue
                z_occ = occ[:, gy, gx]
                if not z_occ.any():
                    continue
                gz = int((Z - 1) - np.argmax(z_occ[::-1]))

            rgb[gz, gy, gx] = col
            tag_ids[gz, gy, gx] = tid
            if em_val is not None:
                emissive[gz, gy, gx] = em_val
            if tm_val is not None:
                team[gz, gy, gx] = tm_val
            if mat_val is not None:
                mat_ids[gz, gy, gx] = mat_val
            painted += 1
    return painted


def weld_voxel_gaps(
    occ: np.ndarray,
    rgb: np.ndarray,
    *,
    max_gap: int = 1,
    max_cells: int = 12,
    tag_ids: np.ndarray | None = None,
    material_ids: np.ndarray | None = None,
    op_index_grid: np.ndarray | None = None,
    op_tag_ids: np.ndarray | None = None,
    op_tag_names: list[str] | None = None,
) -> dict[str, Any]:
    """Deterministic 6-connected gap welder with Union-Find shortest Manhattan bridges & origin attribution.

    Bridges short 1- or 2-voxel gaps between disconnected 6-connected islands using the adjacent
    owner's color/tag/material instead of destructively deleting detached details.
    """
    gap_cap = int(max_gap)
    if gap_cap not in (1, 2):
        raise ValueError(f"max_gap must be 1 or 2 (got {max_gap!r})")
    cell_cap = max(1, int(max_cells))

    occ_out = np.asarray(occ, dtype=bool).copy()
    rgb_out = np.asarray(rgb, dtype=np.uint8).copy()
    tag_out = np.asarray(tag_ids, dtype=np.int16).copy() if tag_ids is not None else None
    mat_out = np.asarray(material_ids, dtype=np.int16).copy() if material_ids is not None else None
    Z, D, W = occ_out.shape

    labels, n_cc = label_connected_components_3d(occ_out, connectivity=6)
    if n_cc <= 1:
        return {
            "occ": occ_out,
            "rgb": rgb_out,
            "tag_ids": tag_out,
            "material_ids": mat_out,
            "components_before": int(n_cc),
            "components_after": int(n_cc),
            "welded_islands": 0,
            "remaining_islands": 0,
            "bridged_coords": [],
            "detached_origins": [],
        }

    counts = np.bincount(labels.ravel())
    counts[0] = 0
    main_cc = int(np.argmax(counts))

    # Record detached_origin attribution for every non-main island BEFORE welding
    detached_origins: list[dict[str, Any]] = []
    for cid in range(1, n_cc + 1):
        if cid == main_cc:
            continue
        m_c = labels == cid
        zz, yy, xx = np.nonzero(m_c)
        op_idx_val: int | None = None
        op_tag_val: str | None = None
        if op_index_grid is not None:
            vals = op_index_grid[m_c]
            vals = vals[vals >= 0]
            if vals.size > 0:
                u_o, c_o = np.unique(vals, return_counts=True)
                op_idx_val = int(u_o[int(np.argmax(c_o))])
        if op_tag_ids is not None and op_tag_names:
            tvals = op_tag_ids[m_c]
            tvals = tvals[(tvals >= 0) & (tvals < len(op_tag_names))]
            if tvals.size > 0:
                u_t, c_t = np.unique(tvals, return_counts=True)
                op_tag_val = str(op_tag_names[int(u_t[int(np.argmax(c_t))])])
        detached_origins.append(
            {
                "island_id": int(cid),
                "voxel_count": int(zz.size),
                "op_index": op_idx_val,
                "op_tag": op_tag_val,
                "bbox_xyz": [int(xx.min()), int(yy.min()), int(zz.min()), int(xx.max()), int(yy.max()), int(zz.max())],
            }
        )

    # Enumerate candidate 1-cell and 2-cell Manhattan bridges between distinct 6-connected components
    # Bridge tuple: (gap_len, bridge_cells_sorted, comp_a, comp_b, owner_voxel_zyx)
    nbrs6 = ((1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1))
    candidates: list[tuple[int, tuple[tuple[int, int, int], ...], int, int, tuple[int, int, int]]] = []

    # 1-voxel gaps: empty cell (z,y,x) with >= 2 distinct neighboring components
    empty_near = np.zeros((Z, D, W), dtype=bool)
    p = np.pad(occ_out, 1, mode="constant", constant_values=False)
    empty_near |= p[2:, 1:-1, 1:-1] | p[:-2, 1:-1, 1:-1]
    empty_near |= p[1:-1, 2:, 1:-1] | p[1:-1, :-2, 1:-1]
    empty_near |= p[1:-1, 1:-1, 2:] | p[1:-1, 1:-1, :-2]
    empty_near &= ~occ_out

    ez, ey, ex = np.nonzero(empty_near)
    adj_comp_at: dict[tuple[int, int, int], list[tuple[int, tuple[int, int, int]]]] = {}
    for z, y, x in zip(ez.tolist(), ey.tolist(), ex.tolist()):
        seen_c: dict[int, tuple[int, int, int]] = {}
        for dz, dy, dx in nbrs6:
            nz, ny, nx = z + dz, y + dy, x + dx
            if 0 <= nz < Z and 0 <= ny < D and 0 <= nx < W:
                lc = int(labels[nz, ny, nx])
                if lc > 0 and lc not in seen_c:
                    seen_c[lc] = (nz, ny, nx)
        if seen_c:
            items = sorted(seen_c.items(), key=lambda kv: (-int(counts[kv[0]]), kv[0]))
            adj_comp_at[(z, y, x)] = items
            if len(items) >= 2:
                ca, owner_a = items[0]
                for cb, _ in items[1:]:
                    candidates.append((1, ((z, y, x),), ca, cb, owner_a))

    # 2-voxel gaps: pairs of 6-adjacent empty cells in `adj_comp_at` touching distinct components
    if gap_cap >= 2:
        for (z, y, x), items_a in sorted(adj_comp_at.items()):
            for dz, dy, dx in ((1, 0, 0), (0, 1, 0), (0, 0, 1)):
                nb = (z + dz, y + dy, x + dx)
                items_b = adj_comp_at.get(nb)
                if not items_b:
                    continue
                for ca, owner_a in items_a:
                    for cb, _ in items_b:
                        if ca != cb:
                            cells = tuple(sorted(((z, y, x), nb)))
                            candidates.append((2, cells, ca, cb, owner_a))

    # Deterministic Kruskal-style Union-Find bridging (shortest gap first, then lexicographic coords)
    candidates.sort(key=lambda item: (item[0], item[1], min(item[2], item[3]), max(item[2], item[3])))
    uf = list(range(n_cc + 1))

    def _find(u: int) -> int:
        while uf[u] != u:
            uf[u] = uf[uf[u]]
            u = uf[u]
        return u

    bridged_coords: list[list[int]] = []
    bridged_set: set[tuple[int, int, int]] = set()
    welded_merges = 0

    for gap_len, cells, ca, cb, owner_zyx in candidates:
        ra, rb = _find(ca), _find(cb)
        if ra == rb:
            continue
        new_cells = [c for c in cells if c not in bridged_set]
        if len(bridged_coords) + len(new_cells) > cell_cap:
            continue
        oz, oy, ox = owner_zyx
        owner_col = rgb_out[oz, oy, ox].copy()
        owner_tag = int(tag_out[oz, oy, ox]) if tag_out is not None else -1
        owner_mat = int(mat_out[oz, oy, ox]) if mat_out is not None else -1
        for cz, cy, cx in new_cells:
            occ_out[cz, cy, cx] = True
            rgb_out[cz, cy, cx] = owner_col
            if tag_out is not None:
                tag_out[cz, cy, cx] = owner_tag
            if mat_out is not None:
                mat_out[cz, cy, cx] = owner_mat
            bridged_set.add((cz, cy, cx))
            bridged_coords.append([int(cx), int(cy), int(cz)])
        uf[rb] = ra
        welded_merges += 1

    _, n_cc_after = label_connected_components_3d(occ_out, connectivity=6)
    return {
        "occ": occ_out,
        "rgb": rgb_out,
        "tag_ids": tag_out,
        "material_ids": mat_out,
        "components_before": int(n_cc),
        "components_after": int(n_cc_after),
        "welded_islands": max(0, int(n_cc) - int(n_cc_after)),
        "remaining_islands": max(0, int(n_cc_after) - 1),
        "bridged_coords": bridged_coords,
        "detached_origins": detached_origins,
    }


def compile_csg_part(
    part_spec: dict[str, Any],
    parent_idx: int = -1,
    ground_to_z0: bool = False,
    drop_floating: bool = False,
    check_floating: bool = True,
    bone_occ_out: dict[str, np.ndarray] | None = None,
    weld_gaps: int = 0,
    weld_max_cells: int = 12,
    weld_report_out: dict[str, Any] | None = None,
) -> CompiledCsgPart:
    """Compile a single `vscsg/1` part dict into a tightly bounded dynamic local `(Z, D, W)` grid."""
    pid = str(part_spec["id"])
    par = part_spec.get("parent_id")
    par_s = str(par).strip() if par not in (None, "") else None
    part_mirror = bool(part_spec.get("mirror_x", True))
    ops = list(part_spec.get("ops") or [])

    # 1. Dynamic tight integer bounds across all 'add' ops (never clips when fitting expands dims!)
    # Expand any `smooth_blend` ops first so `mirror_x: true` inside `children` expands BEFORE bbox calculation.
    proc_ops: list[dict[str, Any]] = []
    for op in ops:
        if str(op.get("type", "")).lower() == "smooth_blend":
            proc_ops.extend(_expand_ops_side_split([op]))
        else:
            proc_ops.append(op)

    bx0, by0, bz0 = 1e9, 1e9, 1e9
    bx1, by1, bz1 = -1e9, -1e9, -1e9
    for op in proc_ops:
        if str(op.get("mode", "add")).lower() != "add" or str(op.get("type", "")).lower() == "paint_stamp":
            continue
        op_mir = bool(op.get("mirror_x", False))
        x0, x1, y0, y1, z0, z1 = _op_bounds_local(op, op_mir)
        if bool(op.get("_side_mirror_flip", False)):
            x0, x1 = -x1, -x0
        bx0 = min(bx0, x0)
        bx1 = max(bx1, x1)
        by0 = min(by0, y0)
        by1 = max(by1, y1)
        bz0 = min(bz0, z0)
        bz1 = max(bz1, z1)

    if bx1 <= bx0:
        bx0, bx1, by0, by1, bz0, bz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0

    if not all(math.isfinite(v) for v in (bx0, bx1, by0, by1, bz0, bz1)):
        raise ValueError(f"CSG part '{pid}' produced non-finite bounds.")

    ix0 = int(math.floor(bx0))
    ix1 = int(math.ceil(bx1))
    iy0 = int(math.floor(by0))
    iy1 = int(math.ceil(by1))
    iz0 = int(math.floor(bz0))
    iz1 = int(math.ceil(bz1))

    W = max(1, ix1 - ix0)
    D = max(1, iy1 - iy0)
    Z = max(1, iz1 - iz0)
    if max(W, D, Z) > CSG_MAX_AXIS_VOXELS or (W * D * Z) > CSG_MAX_VOLUME_VOXELS:
        raise ValueError(
            f"CSG part '{pid}' grid size ({W}x{D}x{Z}) exceeds limit ({CSG_MAX_AXIS_VOXELS} voxels/axis)."
        )

    xs = np.arange(W, dtype=np.float32) + np.float32(ix0 + 0.5)
    ys = np.arange(D, dtype=np.float32) + np.float32(iy0 + 0.5)
    zs = np.arange(Z, dtype=np.float32) + np.float32(iz0 + 0.5)

    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
    tag_names: list[str] = []
    tag_to_id: dict[str, int] = {}
    op_tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
    op_tag_names: list[str] = []
    op_tag_to_id: dict[str, int] = {}
    team = np.zeros((Z, D, W), dtype=np.float32)
    emissive = np.zeros((Z, D, W), dtype=np.float32)
    mat_ids = np.full((Z, D, W), -1, dtype=np.int16)
    op_index_grid = np.full((Z, D, W), -1, dtype=np.int16)
    paint_stamps: list[dict[str, Any]] = []

    for oi, op in enumerate(proc_ops):
        otype = str(op.get("type", "")).lower()
        mode = str(op.get("mode", "add")).lower()
        if otype == "paint_stamp":
            tpart = str(op.get("target_part") or "").strip()
            if not tpart or tpart == pid:
                paint_stamps.append(op)
            continue
        if otype == "smooth_blend":
            _apply_smooth_blend_to_grid(
                op,
                xs,
                ys,
                zs,
                {},
                (0.0, 0.0, 0.0),
                pid,
                occ,
                rgb,
                tag_ids,
                tag_names,
                tag_to_id,
                team,
                emissive,
                mat_ids,
                op_tag_ids=op_tag_ids,
                op_tag_names=op_tag_names,
                op_tag_to_id=op_tag_to_id,
                bone_occ_out=bone_occ_out,
            )
            continue
        op_mir = bool(op.get("mirror_x", False))
        side_flip = bool(op.get("_side_mirror_flip", False))
        m_a = _eval_op_mask(op, xs, ys, zs, mirror_flip=side_flip)
        m_b = _eval_op_mask(op, xs, ys, zs, mirror_flip=(not side_flip)) if op_mir else None
        m = (m_a | m_b) if m_b is not None else m_a
        if not m.any():
            continue
        if mode == "subtract":
            occ[m] = False
            tag_ids[m] = -1
            op_tag_ids[m] = -1
            op_index_grid[m] = -1
            team[m] = 0.0
            emissive[m] = 0.0
            mat_ids[m] = -1
            if bone_occ_out is not None:
                for b_mask in bone_occ_out.values():
                    b_mask[m] = False
        else:
            col = _parse_color_u8(op.get("color"))
            tname = str(op.get("color_tag") or f"{pid}:#{col[0]:02x}{col[1]:02x}{col[2]:02x}")
            tid = tag_to_id.get(tname)
            if tid is None:
                tid = len(tag_names)
                tag_to_id[tname] = tid
                tag_names.append(tname)
            otname = str(op.get("tag", "") or "").strip()
            if otname:
                otid = op_tag_to_id.get(otname)
                if otid is None:
                    otid = len(op_tag_names)
                    op_tag_to_id[otname] = otid
                    op_tag_names.append(otname)
            else:
                otid = -1
            occ[m] = True
            rgb[m] = col
            tag_ids[m] = tid
            op_tag_ids[m] = otid
            op_index_grid[m] = int(oi)
            team[m] = float(max(0.0, min(1.0, float(op.get("team", 0.0)))))
            emissive[m] = float(max(0.0, min(1.0, float(op.get("emissive", 0.0)))))
            if op.get("material_id") is not None:
                mat_ids[m] = int(max(0, min(15, int(op["material_id"]))))
            else:
                mat_ids[m] = -1
            if bone_occ_out is not None:
                raw_bn = str(op.get("bone", "") or "").strip()
                if not raw_bn:
                    bkey = "__static__"
                    b_mask = bone_occ_out.get(bkey)
                    if b_mask is None:
                        b_mask = np.zeros(occ.shape, dtype=bool)
                        bone_occ_out[bkey] = b_mask
                    b_mask |= m
                elif m_b is not None and not (raw_bn.endswith("_l") or raw_bn.endswith("_r")):
                    bkey_l = f"{raw_bn}_l"
                    bkey_r = f"{raw_bn}_r"
                    bl = bone_occ_out.get(bkey_l)
                    if bl is None:
                        bl = np.zeros(occ.shape, dtype=bool)
                        bone_occ_out[bkey_l] = bl
                    bl |= m_a
                    br = bone_occ_out.get(bkey_r)
                    if br is None:
                        br = np.zeros(occ.shape, dtype=bool)
                        bone_occ_out[bkey_r] = br
                    br |= m_b
                else:
                    b_mask = bone_occ_out.get(raw_bn)
                    if b_mask is None:
                        b_mask = np.zeros(occ.shape, dtype=bool)
                        bone_occ_out[raw_bn] = b_mask
                    b_mask |= m

    # Post-geometry `paint_stamp` ops: paint ONLY existing occupied surface voxels
    for stamp_op in paint_stamps:
        _apply_paint_stamp_to_grid(
            stamp_op,
            occ,
            rgb,
            tag_ids,
            tag_names,
            tag_to_id,
            team,
            emissive,
            mat_ids,
            ix0,
            iy0,
            iz0,
            pid,
        )

    # Optional deterministic 6-connected gap welding BEFORE floating drop
    if occ.any() and int(weld_gaps) in (1, 2):
        wres = weld_voxel_gaps(
            occ,
            rgb,
            max_gap=int(weld_gaps),
            max_cells=int(weld_max_cells),
            tag_ids=tag_ids,
            material_ids=mat_ids,
            op_index_grid=op_index_grid,
            op_tag_ids=op_tag_ids,
            op_tag_names=op_tag_names,
        )
        occ = wres["occ"]
        rgb = wres["rgb"]
        if wres["tag_ids"] is not None:
            tag_ids = wres["tag_ids"]
        if wres["material_ids"] is not None:
            mat_ids = wres["material_ids"]
        if weld_report_out is not None:
            weld_report_out[pid] = {
                "components_before": wres["components_before"],
                "components_after": wres["components_after"],
                "welded_islands": wres["welded_islands"],
                "remaining_islands": wres["remaining_islands"],
                "bridged_coords": wres["bridged_coords"],
                "detached_origins": wres["detached_origins"],
            }

    # Connected component check (skippable during hot inner fitting loop; always enabled in final compile)
    floating_cnt = 0
    if occ.any() and (check_floating or drop_floating):
        cc_labels, n_cc = label_connected_components_3d(occ)
        if n_cc > 1:
            counts = np.bincount(cc_labels.ravel())
            counts[0] = 0
            main_cc = int(np.argmax(counts))
            floating_cnt = n_cc - 1
            if drop_floating:
                keep = cc_labels == main_cc
                occ &= keep
                tag_ids[~keep] = -1
                op_tag_ids[~keep] = -1
                team[~keep] = 0.0
                emissive[~keep] = 0.0
                mat_ids[~keep] = -1
                if bone_occ_out is not None:
                    for b_mask in bone_occ_out.values():
                        b_mask &= keep
                floating_cnt = 0

    # Tighten empty outer margins while preserving exact local pivot_xyz!
    if occ.any():
        zs_nz = np.where(occ.any(axis=(1, 2)))[0]
        ys_nz = np.where(occ.any(axis=(0, 2)))[0]
        xs_nz = np.where(occ.any(axis=(0, 1)))[0]
        cz0, cz1 = int(zs_nz[0]), int(zs_nz[-1]) + 1
        cy0, cy1 = int(ys_nz[0]), int(ys_nz[-1]) + 1
        cx0, cx1 = int(xs_nz[0]), int(xs_nz[-1]) + 1
        occ = np.ascontiguousarray(occ[cz0:cz1, cy0:cy1, cx0:cx1])
        rgb = np.ascontiguousarray(rgb[cz0:cz1, cy0:cy1, cx0:cx1])
        tag_ids = np.ascontiguousarray(tag_ids[cz0:cz1, cy0:cy1, cx0:cx1])
        op_tag_ids = np.ascontiguousarray(op_tag_ids[cz0:cz1, cy0:cy1, cx0:cx1])
        team = np.ascontiguousarray(team[cz0:cz1, cy0:cy1, cx0:cx1])
        emissive = np.ascontiguousarray(emissive[cz0:cz1, cy0:cy1, cx0:cx1])
        mat_ids = np.ascontiguousarray(mat_ids[cz0:cz1, cy0:cy1, cx0:cx1])
        if bone_occ_out is not None:
            for bkey in list(bone_occ_out.keys()):
                cropped = np.ascontiguousarray(bone_occ_out[bkey][cz0:cz1, cy0:cy1, cx0:cx1])
                if cropped.any():
                    bone_occ_out[bkey] = cropped
                else:
                    bone_occ_out.pop(bkey, None)
        ix0 += cx0
        iy0 += cy0
        iz0 += cz0

    piv_x = float(-ix0)
    piv_y = float(-iy0)
    piv_z = 0.0 if ground_to_z0 else float(-iz0)

    att = _vec3_f(part_spec.get("attach_xyz", (0.0, 0.0, 0.0)))
    return CompiledCsgPart(
        part_id=pid,
        parent_id=par_s,
        parent_idx=parent_idx,
        occ=occ,
        rgb=rgb,
        albedo_ao_rgb=None,
        color_tag_ids=tag_ids,
        color_tag_names=tag_names,
        team_mask=team,
        emissive_mask=emissive,
        material_ids=mat_ids,
        pivot_xyz=(piv_x, piv_y, piv_z),
        attach_xyz=att,
        attach_mode=str(part_spec.get("attach_mode", "free")).lower(),
        base_yaw_deg=float(part_spec.get("base_yaw_deg", 0.0)),
        mirror_x=part_mirror,
        caster_layer_default=int(part_spec.get("caster_layer_default", 0)),
        floating_components=floating_cnt,
        motion=dict(part_spec.get("motion") or {}),
        recoil=dict(part_spec.get("recoil") or {}),
        op_tag_ids=op_tag_ids,
        op_tag_names=op_tag_names,
    )


def _sample_parent_roof_z_local(parent: CompiledCsgPart, attach_x: float, attach_y: float) -> float:
    """Query parent part's top solid surface Z in parent-local voxel coords near `(attach_x, attach_y)`."""
    Z, D, W = parent.occ.shape
    gx = int(round(attach_x + parent.pivot_xyz[0]))
    gy = int(round(attach_y + parent.pivot_xyz[1]))
    x0 = max(0, gx - 2)
    x1 = min(W, gx + 3)
    y0 = max(0, gy - 2)
    y1 = min(D, gy + 3)
    patch = parent.occ[:, y0:y1, x0:x1]
    if patch.any():
        top_z = int(np.where(patch.any(axis=(1, 2)))[0][-1]) + 1
        return float(top_z) - parent.pivot_xyz[2]
    if parent.occ.any():
        top_z = int(np.where(parent.occ.any(axis=(1, 2)))[0][-1]) + 1
        return float(top_z) - parent.pivot_xyz[2]
    return float(Z) - parent.pivot_xyz[2]


def resolve_part_world_transforms(parts: list[CompiledCsgPart], canonical_dz: float = 1.0) -> None:
    """Resolve `roof_locked` attachments and world `(pos_vs, yaw_deg)` in topological parent->child order."""
    for p in parts:
        if p.parent_idx < 0:
            p.world_pos_vs = (p.attach_xyz[0], p.attach_xyz[1], p.attach_xyz[2] * canonical_dz)
            p.world_yaw_deg = p.base_yaw_deg
        else:
            par = parts[p.parent_idx]
            ax, ay, az = p.attach_xyz
            if p.attach_mode == "roof_locked":
                az = _sample_parent_roof_z_local(par, ax, ay)
                p.attach_xyz = (ax, ay, az)
            rad = math.radians(par.world_yaw_deg)
            c, s = math.cos(rad), math.sin(rad)
            # Rotate local attach XY by parent's world yaw around +Z
            rx = ax * c - ay * s
            ry = ax * s + ay * c
            p.world_pos_vs = (
                par.world_pos_vs[0] + rx,
                par.world_pos_vs[1] + ry,
                par.world_pos_vs[2] + az * canonical_dz,
            )
            p.world_yaw_deg = par.world_yaw_deg + p.base_yaw_deg


def _rot_mat_zyx_deg(rx_deg: float, ry_deg: float, rz_deg: float) -> np.ndarray:
    """Right-handed 3x3 rotation matrix `R = R_z(rz) @ R_y(ry) @ R_x(rx)` in float32."""
    ax, ay, az = math.radians(rx_deg), math.radians(ry_deg), math.radians(rz_deg)
    cx, sx = math.cos(ax), math.sin(ax)
    cy, sy = math.cos(ay), math.sin(ay)
    cz, sz = math.cos(az), math.sin(az)
    rx = np.array([[1.0, 0.0, 0.0], [0.0, cx, -sx], [0.0, sx, cx]], dtype=np.float32)
    ry = np.array([[cy, 0.0, sy], [0.0, 1.0, 0.0], [-sy, 0.0, cy]], dtype=np.float32)
    rz = np.array([[cz, -sz, 0.0], [sz, cz, 0.0], [0.0, 0.0, 1.0]], dtype=np.float32)
    return (rz @ ry @ rx).astype(np.float32)


def _collect_bone_names(ops: list[dict[str, Any]]) -> set[str]:
    """Recursively collect all bone names across ops and `smooth_blend.children`."""
    names: set[str] = set()
    for o in ops:
        b = str(o.get("bone", "") or "").strip()
        if b:
            names.add(b)
        if str(o.get("type", "")).lower() == "smooth_blend":
            names.update(_collect_bone_names(list(o.get("children") or [])))
    return names


def _expand_ops_side_split(
    ops: list[dict[str, Any]],
    *,
    parent_mirror_flip: bool = False,
    parent_bone: str = "",
    parent_pivot: Any = None,
) -> list[dict[str, Any]]:
    """Expand `mirror_x: true` ops into independent `<bone>_l` and `<bone>_r` ops BEFORE kinematic transforms
    so left/right limbs swing cleanly in anti-phase (`±28 deg`) without Bunny-Hop!
    Recurses cleanly into `smooth_blend["children"]`.
    """
    out: list[dict[str, Any]] = []
    for op in ops:
        otype = str(op.get("type", "")).lower()
        raw_bone = str(op.get("bone", op.get("tag", "")) or "").strip()
        eff_bone = raw_bone or parent_bone
        eff_pivot = op.get("bone_pivot", parent_pivot)

        if otype == "smooth_blend":
            children = list(op.get("children") or [])
            if bool(op.get("mirror_x", False)):
                if eff_bone:
                    op_l = copy.deepcopy(op)
                    op_l["mirror_x"] = False
                    op_l["_side_mirror_flip"] = parent_mirror_flip
                    bone_l = (
                        eff_bone
                        if (eff_bone.endswith("_l") or eff_bone.endswith("_r"))
                        else f"{eff_bone}_l"
                    )
                    op_l["bone"] = bone_l
                    op_l["children"] = _expand_ops_side_split(
                        children,
                        parent_mirror_flip=parent_mirror_flip,
                        parent_bone=bone_l,
                        parent_pivot=eff_pivot,
                    )

                    op_r = copy.deepcopy(op)
                    op_r["mirror_x"] = False
                    op_r["_side_mirror_flip"] = not parent_mirror_flip
                    if eff_bone.endswith("_l"):
                        bone_r = f"{eff_bone[:-2]}_r"
                    elif eff_bone.endswith("_r"):
                        bone_r = f"{eff_bone[:-2]}_l"
                    else:
                        bone_r = f"{eff_bone}_r"
                    op_r["bone"] = bone_r
                    piv_r = eff_pivot
                    if isinstance(piv_r, (list, tuple)) and len(piv_r) >= 3:
                        piv_r = [-float(piv_r[0]), float(piv_r[1]), float(piv_r[2])]
                        op_r["bone_pivot"] = piv_r
                    op_r["children"] = _expand_ops_side_split(
                        children,
                        parent_mirror_flip=(not parent_mirror_flip),
                        parent_bone=bone_r,
                        parent_pivot=piv_r,
                    )
                    out.append(op_l)
                    out.append(op_r)
                else:
                    # Symmetric container: mirror off-center children inside the SAME smooth_blend -> 0 center seam!
                    sym_children: list[dict[str, Any]] = []
                    for ch in children:
                        ch_c = copy.deepcopy(ch)
                        if not bool(ch_c.get("mirror_x", False)):
                            cx0, cx1, _, _, _, _ = _op_bounds_local(ch_c, False)
                            if abs(cx0 + cx1) > 1e-4:
                                ch_c["mirror_x"] = True
                        sym_children.append(ch_c)
                    op_c = copy.deepcopy(op)
                    op_c["mirror_x"] = False
                    op_c["_side_mirror_flip"] = parent_mirror_flip
                    op_c["children"] = _expand_ops_side_split(
                        sym_children,
                        parent_mirror_flip=parent_mirror_flip,
                        parent_bone="",
                        parent_pivot=eff_pivot,
                    )
                    out.append(op_c)
            else:
                op_c = copy.deepcopy(op)
                op_c["mirror_x"] = False
                op_c["_side_mirror_flip"] = parent_mirror_flip
                if eff_bone:
                    op_c["bone"] = eff_bone
                op_c["children"] = _expand_ops_side_split(
                    children,
                    parent_mirror_flip=parent_mirror_flip,
                    parent_bone=eff_bone,
                    parent_pivot=eff_pivot,
                )
                out.append(op_c)
            continue

        if bool(op.get("mirror_x", False)):
            op_l = copy.deepcopy(op)
            op_l["mirror_x"] = False
            op_l["_side_mirror_flip"] = parent_mirror_flip
            if eff_bone and not (eff_bone.endswith("_l") or eff_bone.endswith("_r")):
                op_l["bone"] = f"{eff_bone}_l"
            elif eff_bone:
                op_l["bone"] = eff_bone
            if parent_mirror_flip and isinstance(op_l.get("bone_pivot"), (list, tuple)) and len(op_l["bone_pivot"]) >= 3:
                bp = op_l["bone_pivot"]
                op_l["bone_pivot"] = [-float(bp[0]), float(bp[1]), float(bp[2])]
            elif "bone_pivot" not in op_l and eff_pivot is not None:
                op_l["bone_pivot"] = copy.deepcopy(eff_pivot)

            op_r = copy.deepcopy(op)
            op_r["mirror_x"] = False
            op_r["_side_mirror_flip"] = not parent_mirror_flip
            if eff_bone and eff_bone.endswith("_l"):
                op_r["bone"] = f"{eff_bone[:-2]}_r"
            elif eff_bone and eff_bone.endswith("_r"):
                op_r["bone"] = f"{eff_bone[:-2]}_l"
            elif eff_bone:
                op_r["bone"] = f"{eff_bone}_r"
            if isinstance(op_r.get("bone_pivot"), (list, tuple)) and len(op_r["bone_pivot"]) >= 3:
                bp = op_r["bone_pivot"]
                op_r["bone_pivot"] = [-float(bp[0]), float(bp[1]), float(bp[2])] if not parent_mirror_flip else [float(bp[0]), float(bp[1]), float(bp[2])]
            elif eff_pivot is not None:
                if isinstance(eff_pivot, (list, tuple)) and len(eff_pivot) >= 3:
                    op_r["bone_pivot"] = [-float(eff_pivot[0]), float(eff_pivot[1]), float(eff_pivot[2])]
            out.append(op_l)
            out.append(op_r)
        else:
            op_c = copy.deepcopy(op)
            op_c["_side_mirror_flip"] = parent_mirror_flip
            if eff_bone:
                op_c["bone"] = eff_bone
            if parent_mirror_flip and isinstance(op_c.get("bone_pivot"), (list, tuple)) and len(op_c["bone_pivot"]) >= 3:
                bp = op_c["bone_pivot"]
                op_c["bone_pivot"] = [-float(bp[0]), float(bp[1]), float(bp[2])]
            elif "bone_pivot" not in op_c and eff_pivot is not None:
                op_c["bone_pivot"] = copy.deepcopy(eff_pivot)
            out.append(op_c)
    return out


def _compose_bone_xforms(
    parent_xf: tuple[np.ndarray, np.ndarray, np.ndarray, bool],
    child_xf: tuple[np.ndarray, np.ndarray, np.ndarray, bool],
) -> tuple[np.ndarray, np.ndarray, np.ndarray, bool]:
    """Compose rigid transforms `T_p(T_c(p)) = R_p(R_c(p - piv_c) + piv_c + t_c - piv_p) + piv_p + t_p`."""
    R_p, piv_p, t_p, rot_p = parent_xf
    R_c, piv_c, t_c, rot_c = child_xf
    if not rot_p and float(np.max(np.abs(t_p))) < 1e-7:
        return child_xf
    R = (R_p @ R_c).astype(np.float32)
    t_tot = (R_p @ (piv_c + t_c - piv_p) + piv_p + t_p - piv_c).astype(np.float32)
    return R, piv_c, t_tot, (rot_p or rot_c)


def _resolve_bone_xform(
    bone_name: str,
    op: dict[str, Any],
    frame_bones: dict[str, Any],
    root_bob_xyz: tuple[float, float, float],
    *,
    parent_xform: tuple[np.ndarray, np.ndarray, np.ndarray, bool] | None = None,
    solved_xforms: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, bool]:
    """Return `(R, pivot, translate, is_rotated)` for one op (or composed child in `smooth_blend`) at one keyframe."""
    if solved_xforms is not None and bone_name and bone_name in solved_xforms:
        return solved_xforms[bone_name]
    if str(op.get("type", "")).lower() == "smooth_blend" and "_child_xforms_cache" not in op:
        # Recursive bounds fallback uses _op_bounds_local(op, False) seamlessly below.
        pass
    spec = frame_bones.get(bone_name) if (bone_name and isinstance(frame_bones, dict)) else None
    bob_eff = (0.0, 0.0, 0.0) if parent_xform is not None else root_bob_xyz
    if not isinstance(spec, dict):
        t = np.asarray(bob_eff, dtype=np.float32)
        xf = (np.eye(3, dtype=np.float32), np.zeros(3, dtype=np.float32), t, False)
        return _compose_bone_xforms(parent_xform, xf) if parent_xform is not None else xf

    if isinstance(spec.get("rot"), (list, tuple)) and len(spec["rot"]) >= 3:
        rx, ry, rz = float(spec["rot"][0]), float(spec["rot"][1]), float(spec["rot"][2])
    else:
        rx = float(spec.get("rot_x", 0.0))
        ry = float(spec.get("rot_y", 0.0))
        rz = float(spec.get("rot_z", 0.0))
    if isinstance(spec.get("pos"), (list, tuple)) and len(spec["pos"]) >= 3:
        tr = _vec3_f(spec["pos"])
    else:
        tr = _vec3_f(spec.get("translate", (0.0, 0.0, 0.0)))
    piv_raw = spec.get("pivot", op.get("bone_pivot"))
    if piv_raw is not None:
        piv = np.asarray(_vec3_f(piv_raw), dtype=np.float32)
    else:
        x0, x1, y0, y1, z0, z1 = _op_bounds_local(op, False)
        if bool(op.get("_side_mirror_flip", False)):
            x0, x1 = -x1, -x0
        piv = np.array([0.5 * (x0 + x1), 0.5 * (y0 + y1), z1], dtype=np.float32)

    is_rot = (abs(rx) + abs(ry) + abs(rz)) > 1e-4
    R = _rot_mat_zyx_deg(rx, ry, rz) if is_rot else np.eye(3, dtype=np.float32)
    t_tot = np.array(
        [tr[0] + bob_eff[0], tr[1] + bob_eff[1], tr[2] + bob_eff[2]],
        dtype=np.float32,
    )
    xf = (R, piv, t_tot, is_rot)
    if parent_xform is not None:
        return _compose_bone_xforms(parent_xform, xf)
    return xf


def _transformed_op_bounds_8corners(
    op: dict[str, Any],
    R: np.ndarray,
    piv: np.ndarray,
    trans: np.ndarray,
    *,
    frame_bones: dict[str, Any] | None = None,
    root_bob_xyz: tuple[float, float, float] = (0.0, 0.0, 0.0),
    solved_xforms: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] | None = None,
) -> tuple[float, float, float, float, float, float]:
    """Transform all 8 AABB corners of an expanded op (recursively inside `smooth_blend`) so rotated limbs NEVER clip!"""
    if str(op.get("type", "")).lower() == "smooth_blend":
        k_val = max(0.0, float(op.get("k", 2.0)))
        pad = float(math.ceil(0.5 * k_val) + 1)
        shell_t_sb = _extract_shell_thickness(op)
        if shell_t_sb is not None:
            pad += 0.5 * shell_t_sb
        is_rot_p = bool(np.any(np.abs(R - np.eye(3, dtype=np.float32)) > 1e-5))
        parent_xf = (R, piv, trans, is_rot_p)
        ux0, uy0, uz0 = 1e9, 1e9, 1e9
        ux1, uy1, uz1 = -1e9, -1e9, -1e9
        fb = frame_bones or {}
        for ch in op.get("children") or []:
            if str(ch.get("mode", "add")).lower() != "add":
                continue
            ch_bone = str(ch.get("bone", "") or "")
            R_c, piv_c, t_c, _ = _resolve_bone_xform(
                ch_bone, ch, fb, root_bob_xyz, parent_xform=parent_xf, solved_xforms=solved_xforms
            )
            cx0, cx1, cy0, cy1, cz0, cz1 = _transformed_op_bounds_8corners(
                ch, R_c, piv_c, t_c, frame_bones=fb, root_bob_xyz=root_bob_xyz, solved_xforms=solved_xforms
            )
            ux0, ux1 = min(ux0, cx0), max(ux1, cx1)
            uy0, uy1 = min(uy0, cy0), max(uy1, cy1)
            uz0, uz1 = min(uz0, cz0), max(uz1, cz1)
        if ux1 <= ux0:
            ux0, ux1, uy0, uy1, uz0, uz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0
        return (ux0 - pad, ux1 + pad, uy0 - pad, uy1 + pad, uz0 - pad, uz1 + pad)

    x0, x1, y0, y1, z0, z1 = _op_bounds_local(op, False)
    if bool(op.get("_side_mirror_flip", False)):
        x0, x1 = -x1, -x0
    corners = np.array(
        [
            [x, y, z]
            for x in (x0, x1)
            for y in (y0, y1)
            for z in (z0, z1)
        ],
        dtype=np.float32,
    )
    pts = (corners - piv[None, :]) @ R.T + piv[None, :] + trans[None, :]
    return (
        float(pts[:, 0].min()),
        float(pts[:, 0].max()),
        float(pts[:, 1].min()),
        float(pts[:, 1].max()),
        float(pts[:, 2].min()),
        float(pts[:, 2].max()),
    )


def _sdf_op_on_3d_coords(
    op: dict[str, Any],
    rx: np.ndarray,
    ry: np.ndarray,
    rz: np.ndarray,
    mirror_flip: bool,
) -> np.ndarray:
    """Closed-form analytical Euclidean SDF (`float32`, `sdf <= 0` solid) for `smooth_blend` & shell primitives."""
    x_e = -rx if mirror_flip else rx
    otype = str(op.get("type", "")).lower()
    d_out: np.ndarray | None = None

    if otype == "box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        cx, cy, cz = 0.5 * (x0 + x1), 0.5 * (y0 + y1), 0.5 * (z0 + z1)
        bx, by, bz = 0.5 * (x1 - x0), 0.5 * (y1 - y0), 0.5 * (z1 - z0)
        qx = np.abs(x_e - np.float32(cx)) - np.float32(bx)
        qy = np.abs(ry - np.float32(cy)) - np.float32(by)
        qz = np.abs(rz - np.float32(cz)) - np.float32(bz)
        out_d = np.sqrt(np.maximum(qx, 0.0) ** 2 + np.maximum(qy, 0.0) ** 2 + np.maximum(qz, 0.0) ** 2)
        in_d = np.minimum(np.maximum(qx, np.maximum(qy, qz)), np.float32(0.0))
        d_out = (out_d + in_d).astype(np.float32)

    elif otype == "chamfer_box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        cx, cy, cz_mid = 0.5 * (x0 + x1), 0.5 * (y0 + y1), 0.5 * (z0 + z1)
        hx, hy, hz = 0.5 * (x1 - x0), 0.5 * (y1 - y0), 0.5 * (z1 - z0)
        dx = np.abs(x_e - np.float32(cx))
        dy = np.abs(ry - np.float32(cy))
        dz = np.abs(rz - np.float32(cz_mid))
        qx, qy, qz = dx - np.float32(hx), dy - np.float32(hy), dz - np.float32(hz)
        d = (
            np.sqrt(np.maximum(qx, 0.0) ** 2 + np.maximum(qy, 0.0) ** 2 + np.maximum(qz, 0.0) ** 2)
            + np.minimum(np.maximum(qx, np.maximum(qy, qz)), np.float32(0.0))
        )
        inv_sqrt2 = np.float32(0.70710678)
        cxy = max(0.0, float(op.get("chamfer_xy", 0.0)))
        cz = max(0.0, float(op.get("chamfer_z", 0.0)))
        cz_bot = max(0.0, float(op.get("chamfer_z_bottom", 0.0)))
        if cxy > 1e-4:
            lim_xy = max(0.0, hx - cxy) + max(0.0, hy - cxy) + cxy
            d = np.maximum(d, (dx + dy - np.float32(lim_xy)) * inv_sqrt2)
        if cz > 1e-4:
            lim_xz = max(0.0, hx - cz) + cz
            lim_yz = max(0.0, hy - cz) + cz
            ez = rz - np.float32(z1 - cz)
            d = np.maximum(d, (dx + ez - np.float32(lim_xz)) * inv_sqrt2)
            d = np.maximum(d, (dy + ez - np.float32(lim_yz)) * inv_sqrt2)
        if cz_bot > 1e-4:
            lim_xb = max(0.0, hx - cz_bot) + cz_bot
            lim_yb = max(0.0, hy - cz_bot) + cz_bot
            ezb = np.float32(z0 + cz_bot) - rz
            d = np.maximum(d, (dx + ezb - np.float32(lim_xb)) * inv_sqrt2)
            d = np.maximum(d, (dy + ezb - np.float32(lim_yb)) * inv_sqrt2)
        d_out = d.astype(np.float32)

    elif otype == "cylinder":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        r = float(op["radius"])
        h = float(op["height"])
        ax = str(op.get("axis", "z")).lower()
        if ax == "z":
            radial = np.sqrt((x_e - np.float32(cx)) ** 2 + (ry - np.float32(cy)) ** 2)
            axial = np.abs(rz - np.float32(cz + 0.5 * h))
        elif ax == "y":
            radial = np.sqrt((x_e - np.float32(cx)) ** 2 + (rz - np.float32(cz)) ** 2)
            axial = np.abs(ry - np.float32(cy + 0.5 * h))
        else:
            radial = np.sqrt((ry - np.float32(cy)) ** 2 + (rz - np.float32(cz)) ** 2)
            axial = np.abs(x_e - np.float32(cx + 0.5 * h))
        dx_c = radial - np.float32(r)
        dy_c = axial - np.float32(0.5 * h)
        d_out = (
            np.minimum(np.maximum(dx_c, dy_c), np.float32(0.0))
            + np.sqrt(np.maximum(dx_c, 0.0) ** 2 + np.maximum(dy_c, 0.0) ** 2)
        ).astype(np.float32)

    elif otype in ("capsule", "tube"):
        p0 = np.asarray(_vec3_f(op["p0"]), dtype=np.float32)
        p1 = np.asarray(_vec3_f(op["p1"]), dtype=np.float32)
        r = np.float32(float(op["radius"]))
        pax = x_e - p0[0]
        pay = ry - p0[1]
        paz = rz - p0[2]
        ba = p1 - p0
        ba2 = float(np.dot(ba, ba))
        if ba2 < 1e-8:
            d_out = (np.sqrt(pax * pax + pay * pay + paz * paz) - r).astype(np.float32)
        else:
            h_proj = np.clip((pax * ba[0] + pay * ba[1] + paz * ba[2]) / np.float32(ba2), np.float32(0.0), np.float32(1.0))
            dx = pax - ba[0] * h_proj
            dy = pay - ba[1] * h_proj
            dz = paz - ba[2] * h_proj
            d_out = (np.sqrt(dx * dx + dy * dy + dz * dz) - r).astype(np.float32)

    elif otype in ("sphere", "ellipsoid"):
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        rad = op["radius"]
        rx_r, ry_r, rz_r = _vec3_f(rad) if isinstance(rad, (list, tuple)) else (float(rad), float(rad), float(rad))
        qx = x_e - np.float32(cx)
        qy = ry - np.float32(cy)
        qz = rz - np.float32(cz)
        if abs(rx_r - ry_r) < 1e-5 and abs(rx_r - rz_r) < 1e-5:
            d_out = (np.sqrt(qx * qx + qy * qy + qz * qz) - np.float32(rx_r)).astype(np.float32)
        else:
            rx_s = np.float32(max(1e-5, rx_r))
            ry_s = np.float32(max(1e-5, ry_r))
            rz_s = np.float32(max(1e-5, rz_r))
            k0 = np.sqrt((qx / rx_s) ** 2 + (qy / ry_s) ** 2 + (qz / rz_s) ** 2)
            k1 = np.sqrt((qx / (rx_s * rx_s)) ** 2 + (qy / (ry_s * ry_s)) ** 2 + (qz / (rz_s * rz_s)) ** 2)
            min_r = np.float32(min(rx_r, ry_r, rz_r))
            d_out = np.where(k0 < 1e-5, -min_r, k0 * (k0 - np.float32(1.0)) / np.maximum(k1, np.float32(1e-8))).astype(
                np.float32
            )

    elif otype == "revolve":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        px = x_e - np.float32(cx)
        py = ry - np.float32(cy)
        pz = rz - np.float32(cz)
        ax = str(op.get("axis", "z")).lower()
        if ax == "z":
            u_c, v_c, h_c = px, py, pz
        elif ax == "y":
            u_c, v_c, h_c = px, pz, py
        else:
            u_c, v_c, h_c = py, pz, px
        rho = np.sqrt(u_c * u_c + v_c * v_c)
        prof = np.asarray(op["profile"], dtype=np.float64)
        n_pts = len(prof)
        n_seg = n_pts if n_pts >= 3 else 1
        min_d2 = np.full(rho.shape, np.float32(1e12), dtype=np.float32)
        computed_edge = False
        for pass_skip_axis in (True, False):
            for i in range(n_seg):
                ar, ah = float(prof[i, 0]), float(prof[i, 1])
                br, bh = float(prof[(i + 1) % n_pts, 0]), float(prof[(i + 1) % n_pts, 1])
                if pass_skip_axis and n_pts >= 3 and ar <= 1e-6 and br <= 1e-6:
                    continue
                computed_edge = True
                er, eh = br - ar, bh - ah
                e2 = er * er + eh * eh
                pr = rho - np.float32(ar)
                ph = h_c - np.float32(ah)
                if e2 < 1e-12:
                    d2 = pr * pr + ph * ph
                else:
                    t_seg = np.clip(
                        (pr * np.float32(er) + ph * np.float32(eh)) / np.float32(e2),
                        np.float32(0.0),
                        np.float32(1.0),
                    )
                    dr = pr - np.float32(er) * t_seg
                    dh = ph - np.float32(eh) * t_seg
                    d2 = dr * dr + dh * dh
                min_d2 = np.minimum(min_d2, d2)
            if computed_edge:
                break
        d_abs = np.sqrt(min_d2)
        if n_pts >= 3:
            inside = _point_in_polygon_2d(rho, h_c, prof)
            d_2d = np.where(inside, -d_abs, d_abs).astype(np.float32)
        else:
            thick = float(op.get("thickness", 0.0)) if op.get("thickness") is not None else 0.0
            d_2d = (d_abs - np.float32(0.5 * thick)).astype(np.float32)
        ar_cfg = op.get("angle_range")
        if isinstance(ar_cfg, (list, tuple)) and len(ar_cfg) == 2:
            deg_min, deg_max = float(ar_cfg[0]), float(ar_cfg[1])
            if (deg_max - deg_min) < (360.0 - 1e-4):
                a0 = math.radians(deg_min)
                a1 = math.radians(deg_max)
                span = a1 - a0
                d0 = u_c * np.float32(math.sin(a0)) - v_c * np.float32(math.cos(a0))
                d1 = -u_c * np.float32(math.sin(a1)) + v_c * np.float32(math.cos(a1))
                d_sec = np.maximum(d0, d1) if span <= math.pi else np.minimum(d0, d1)
                d_2d = np.maximum(d_2d, d_sec).astype(np.float32)
        d_out = d_2d

    elif otype == "spline_tube":
        radii = _extract_spline_radii(op)
        n_samples = int(op.get("samples", 20))
        curve, r_samp = _sample_spline_tube(op["points"], radii, n_samples)
        d_acc = np.full(x_e.shape, np.float32(1e6), dtype=np.float32)
        for i in range(len(curve) - 1):
            a = curve[i]
            b = curve[i + 1]
            r1 = float(r_samp[i])
            r2 = float(r_samp[i + 1])
            ba = b - a
            l2 = float(np.dot(ba, ba))
            pax = x_e - a[0]
            pay = ry - a[1]
            paz = rz - a[2]
            if l2 < 1e-12:
                d_seg = np.sqrt(pax * pax + pay * pay + paz * paz) - np.float32(max(r1, r2))
            elif abs(r1 - r2) < 1e-6:
                h_c = np.clip(
                    (pax * ba[0] + pay * ba[1] + paz * ba[2]) / np.float32(l2),
                    np.float32(0.0),
                    np.float32(1.0),
                )
                dx = pax - ba[0] * h_c
                dy = pay - ba[1] * h_c
                dz = paz - ba[2] * h_c
                d_seg = np.sqrt(dx * dx + dy * dy + dz * dz) - np.float32(r1)
            else:
                rr = np.float32(r1 - r2)
                a2 = float(l2) - float(r1 - r2) * float(r1 - r2)
                if a2 <= 1e-10:
                    d1 = np.sqrt(pax * pax + pay * pay + paz * paz) - np.float32(r1)
                    dbx = x_e - b[0]
                    dby = ry - b[1]
                    dbz = rz - b[2]
                    d2 = np.sqrt(dbx * dbx + dby * dby + dbz * dbz) - np.float32(r2)
                    d_seg = np.minimum(d1, d2)
                else:
                    l2_f = np.float32(l2)
                    il2 = np.float32(1.0 / l2)
                    a2_f = np.float32(a2)
                    sqrt_a2 = np.float32(math.sqrt(a2))
                    sqrt_l2 = np.float32(math.sqrt(l2))
                    y = pax * ba[0] + pay * ba[1] + paz * ba[2]
                    z = y - l2_f
                    xx = pax * l2_f - ba[0] * y
                    xy = pay * l2_f - ba[1] * y
                    xz = paz * l2_f - ba[2] * y
                    x2 = xx * xx + xy * xy + xz * xz
                    sqrt_x2 = np.sqrt(x2)
                    y2 = y * y * l2_f
                    z2 = z * z * l2_f
                    d_top = np.sqrt(x2 + z2) * il2 - np.float32(r2)
                    d_bot = np.sqrt(x2 + y2) * il2 - np.float32(r1)
                    mid_x = np.sqrt(np.maximum(np.float32(0.0), x2 * a2_f * il2))
                    d_mid = (mid_x + y * rr) * il2 - np.float32(r1)
                    cond_top = (z * sqrt_a2 * sqrt_l2) > (rr * sqrt_x2)
                    cond_bot = (y * sqrt_a2 * sqrt_l2) < (rr * sqrt_x2)
                    d_seg = np.where(cond_top, d_top, np.where(cond_bot, d_bot, d_mid))
            d_acc = np.minimum(d_acc, d_seg)
        d_out = d_acc.astype(np.float32)

    if d_out is None:
        return np.full(rx.shape, np.float32(1e6), dtype=np.float32)

    shell_t = _extract_shell_thickness(op)
    if shell_t is not None:
        d_out = (np.abs(d_out) - np.float32(0.5 * shell_t)).astype(np.float32)
    return d_out


def _eval_smooth_blend_sdf_and_attrs(
    sb_op: dict[str, Any],
    gx: np.ndarray,
    gy: np.ndarray,
    gz: np.ndarray,
    bayer_sub: np.ndarray,
    frame_bones: dict[str, Any],
    root_bob_xyz: tuple[float, float, float],
    parent_xform: tuple[np.ndarray, np.ndarray, np.ndarray, bool] | None,
    pid: str,
    tag_names: list[str],
    tag_to_id: dict[str, int],
    *,
    fallback_style: dict[str, Any] | None = None,
    solved_xforms: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] | None = None,
    op_tag_names: list[str] | None = None,
    op_tag_to_id: dict[str, int] | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Recursively evaluate `smooth_blend` SDF (`float32`), blended attributes (`3D Bayer 4x4` in `h in [0.25, 0.75]` for features `>= 4 vox`), and per-voxel `op_tag` ids."""
    shape = gx.shape
    k_val = max(0.0, float(sb_op.get("k", 2.0)))
    k_f = np.float32(k_val)
    blend_mode = str(sb_op.get("blend_mode", "smooth")).strip().lower()
    if blend_mode not in VALID_BLEND_MODES:
        blend_mode = "smooth"
    groove_depth = (
        float(sb_op["groove_depth"])
        if sb_op.get("groove_depth") is not None
        else 0.5 * k_val
    )

    fb_s = dict(fallback_style or {})
    if "color" in sb_op:
        fb_s["color"] = sb_op["color"]
    if "color_tag" in sb_op:
        fb_s["color_tag"] = sb_op["color_tag"]
    if "team" in sb_op:
        fb_s["team"] = sb_op["team"]
    if "emissive" in sb_op:
        fb_s["emissive"] = sb_op["emissive"]
    if "material_id" in sb_op:
        fb_s["material_id"] = sb_op["material_id"]
    if sb_op.get("tag"):
        fb_s["tag"] = str(sb_op["tag"]).strip()

    sb_bone = str(sb_op.get("bone", "") or "")
    self_xf = _resolve_bone_xform(
        sb_bone, sb_op, frame_bones, root_bob_xyz, parent_xform=parent_xform, solved_xforms=solved_xforms
    )

    d_acc = np.full(shape, np.float32(1e6), dtype=np.float32)
    rgb_acc = np.zeros(shape + (3,), dtype=np.uint8)
    tag_acc = np.full(shape, -1, dtype=np.int16)
    op_tag_acc = np.full(shape, -1, dtype=np.int16)
    team_acc = np.zeros(shape, dtype=np.float32)
    em_acc = np.zeros(shape, dtype=np.float32)
    mat_acc = np.full(shape, -1, dtype=np.int16)
    feat_acc = np.zeros(shape, dtype=np.float32)
    has_acc = False

    for ch in sb_op.get("children") or []:
        ch_type = str(ch.get("type", "")).lower()
        ch_mode = str(ch.get("mode", "add")).lower()
        if ch_type == "smooth_blend":
            (
                d_i,
                rgb_i,
                tag_i,
                tm_i,
                em_i,
                mat_i,
                feat_i,
                op_tag_i,
            ) = _eval_smooth_blend_sdf_and_attrs(
                ch,
                gx,
                gy,
                gz,
                bayer_sub,
                frame_bones,
                root_bob_xyz,
                self_xf,
                pid,
                tag_names,
                tag_to_id,
                fallback_style=fb_s,
                solved_xforms=solved_xforms,
                op_tag_names=op_tag_names,
                op_tag_to_id=op_tag_to_id,
            )
            uniform_attrs = False
        else:
            ch_bone = str(ch.get("bone", "") or "")
            R_i, piv_i, t_i, is_rot_i = _resolve_bone_xform(
                ch_bone, ch, frame_bones, root_bob_xyz, parent_xform=self_xf, solved_xforms=solved_xforms
            )
            if is_rot_i:
                dx = gx - (piv_i[0] + t_i[0])
                dy = gy - (piv_i[1] + t_i[1])
                dz = gz - (piv_i[2] + t_i[2])
                RT = R_i.T
                rx = piv_i[0] + RT[0, 0] * dx + RT[0, 1] * dy + RT[0, 2] * dz
                ry = piv_i[1] + RT[1, 0] * dx + RT[1, 1] * dy + RT[1, 2] * dz
                rz = piv_i[2] + RT[2, 0] * dx + RT[2, 1] * dy + RT[2, 2] * dz
            else:
                rx = gx - t_i[0]
                ry = gy - t_i[1]
                rz = gz - t_i[2]

            d_i = _sdf_op_on_3d_coords(ch, rx, ry, rz, bool(ch.get("_side_mirror_flip", False)))
            bx0, bx1, by0, by1, bz0, bz1 = _op_bounds_local(ch, False)
            feat_scalar = float(min(bx1 - bx0, by1 - by0, bz1 - bz0))
            col_i = _parse_color_u8(ch.get("color", fb_s.get("color")))
            tname_i = str(ch.get("color_tag", fb_s.get("color_tag")) or f"{pid}:#{col_i[0]:02x}{col_i[1]:02x}{col_i[2]:02x}")
            tid_i = tag_to_id.get(tname_i)
            if tid_i is None:
                tid_i = len(tag_names)
                tag_to_id[tname_i] = tid_i
                tag_names.append(tname_i)
            otname_i = str(ch.get("tag", fb_s.get("tag", "")) or "").strip()
            if otname_i and op_tag_names is not None and op_tag_to_id is not None:
                otid_i = op_tag_to_id.get(otname_i)
                if otid_i is None:
                    otid_i = len(op_tag_names)
                    op_tag_to_id[otname_i] = otid_i
                    op_tag_names.append(otname_i)
            else:
                otid_i = -1
            tm_scalar = float(max(0.0, min(1.0, float(ch.get("team", fb_s.get("team", 0.0))))))
            em_scalar = float(max(0.0, min(1.0, float(ch.get("emissive", fb_s.get("emissive", 0.0))))))
            mid_raw = ch.get("material_id", fb_s.get("material_id"))
            mid_scalar = int(max(0, min(15, int(mid_raw)))) if mid_raw is not None else -1
            uniform_attrs = True

        if ch_mode == "subtract":
            if not has_acc:
                continue
            if k_val > 1e-6:
                if blend_mode == "chamfer":
                    inv_sqrt2 = np.float32(0.70710678)
                    d_acc = np.maximum(
                        np.maximum(d_acc, -d_i),
                        (d_acc + k_f - d_i) * inv_sqrt2,
                    )
                elif blend_mode == "groove":
                    seam = np.maximum(
                        np.float32(0.0),
                        np.float32(1.0) - np.abs(d_acc + d_i) / k_f,
                    )
                    d_acc = np.maximum(d_acc, -d_i) + np.float32(groove_depth) * seam
                else:
                    h_sub = np.clip(
                        np.float32(0.5) + np.float32(0.5) * (d_i + d_acc) / k_f,
                        np.float32(0.0),
                        np.float32(1.0),
                    )
                    d_acc = -(
                        d_i * (np.float32(1.0) - h_sub)
                        + (-d_acc) * h_sub
                        - k_f * h_sub * (np.float32(1.0) - h_sub)
                    )
            else:
                d_acc = np.maximum(d_acc, -d_i)
            continue

        if not has_acc:
            d_acc = d_i
            if uniform_attrs:
                rgb_acc[:] = col_i
                tag_acc[:] = tid_i
                op_tag_acc[:] = otid_i
                team_acc[:] = tm_scalar
                em_acc[:] = em_scalar
                mat_acc[:] = mid_scalar
                feat_acc[:] = np.float32(feat_scalar)
            else:
                rgb_acc = rgb_i
                tag_acc = tag_i
                op_tag_acc = op_tag_i
                team_acc = tm_i
                em_acc = em_i
                mat_acc = mat_i
                feat_acc = feat_i
            has_acc = True
            continue

        if k_val > 1e-6:
            if blend_mode == "chamfer":
                inv_sqrt2 = np.float32(0.70710678)
                d_new = np.minimum(
                    np.minimum(d_acc, d_i),
                    (d_acc - k_f + d_i) * inv_sqrt2,
                )
                choose_acc = d_acc <= d_i
            elif blend_mode == "groove":
                seam = np.maximum(
                    np.float32(0.0),
                    np.float32(1.0) - np.abs(d_acc - d_i) / k_f,
                )
                d_new = np.minimum(d_acc, d_i) + np.float32(groove_depth) * seam
                choose_acc = d_acc <= d_i
            else:
                h = np.clip(
                    np.float32(0.5) + np.float32(0.5) * (d_i - d_acc) / k_f,
                    np.float32(0.0),
                    np.float32(1.0),
                )
                d_new = d_i * (np.float32(1.0) - h) + d_acc * h - k_f * h * (np.float32(1.0) - h)
                blend_zone = (h >= np.float32(0.25)) & (h <= np.float32(0.75))
                if uniform_attrs:
                    large_feat = (feat_acc >= np.float32(4.0)) & (np.float32(feat_scalar) >= np.float32(4.0))
                else:
                    large_feat = (feat_acc >= np.float32(4.0)) & (feat_i >= np.float32(4.0))
                u_bayer = (h - np.float32(0.25)) * np.float32(2.0)
                choose_acc = np.where(blend_zone & large_feat, u_bayer > bayer_sub, h >= np.float32(0.5))
        else:
            d_new = np.minimum(d_acc, d_i)
            choose_acc = d_acc <= d_i

        d_acc = d_new
        pick_i = ~choose_acc
        if pick_i.any():
            if uniform_attrs:
                rgb_acc[pick_i] = col_i
                tag_acc[pick_i] = tid_i
                op_tag_acc[pick_i] = otid_i
                team_acc[pick_i] = tm_scalar
                em_acc[pick_i] = em_scalar
                mat_acc[pick_i] = mid_scalar
                feat_acc[pick_i] = np.float32(feat_scalar)
            else:
                rgb_acc[pick_i] = rgb_i[pick_i]
                tag_acc[pick_i] = tag_i[pick_i]
                op_tag_acc[pick_i] = op_tag_i[pick_i]
                team_acc[pick_i] = tm_i[pick_i]
                em_acc[pick_i] = em_i[pick_i]
                mat_acc[pick_i] = mat_i[pick_i]
                feat_acc[pick_i] = feat_i[pick_i]

    shell_t = _extract_shell_thickness(sb_op)
    if shell_t is not None and has_acc:
        d_acc = (np.abs(d_acc) - np.float32(0.5 * shell_t)).astype(np.float32)

    return d_acc, rgb_acc, tag_acc, team_acc, em_acc, mat_acc, feat_acc, op_tag_acc


def _apply_smooth_blend_to_grid(
    sb_op: dict[str, Any],
    xs: np.ndarray,
    ys: np.ndarray,
    zs: np.ndarray,
    frame_bones: dict[str, Any],
    root_bob_xyz: tuple[float, float, float],
    pid: str,
    occ: np.ndarray,
    rgb: np.ndarray,
    tag_ids: np.ndarray,
    tag_names: list[str],
    tag_to_id: dict[str, int],
    team: np.ndarray,
    emissive: np.ndarray,
    mat_ids: np.ndarray,
    *,
    solved_xforms: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray, bool]] | None = None,
    op_tag_ids: np.ndarray | None = None,
    op_tag_names: list[str] | None = None,
    op_tag_to_id: dict[str, int] | None = None,
    bone_occ_out: dict[str, np.ndarray] | None = None,
) -> None:
    """Evaluate a `smooth_blend` container op inside its tight local merged bbox and apply to `(occ, ...)`."""
    sb_bone = str(sb_op.get("bone", "") or "")
    R_p, piv_p, t_p, _ = _resolve_bone_xform(
        sb_bone, sb_op, frame_bones, root_bob_xyz, solved_xforms=solved_xforms
    )
    bx0, bx1, by0, by1, bz0, bz1 = _transformed_op_bounds_8corners(
        sb_op, R_p, piv_p, t_p, frame_bones=frame_bones, root_bob_xyz=root_bob_xyz, solved_xforms=solved_xforms
    )
    pad = 1.0
    ix_i = np.nonzero((xs >= bx0 - pad) & (xs <= bx1 + pad))[0]
    iy_i = np.nonzero((ys >= by0 - pad) & (ys <= by1 + pad))[0]
    iz_i = np.nonzero((zs >= bz0 - pad) & (zs <= bz1 + pad))[0]
    if ix_i.size == 0 or iy_i.size == 0 or iz_i.size == 0:
        return

    gz, gy, gx = np.meshgrid(zs[iz_i], ys[iy_i], xs[ix_i], indexing="ij")
    ix_m = np.floor(xs[ix_i] - np.float32(0.5)).astype(np.int32) & 3
    iy_m = np.floor(ys[iy_i] - np.float32(0.5)).astype(np.int32) & 3
    iz_m = np.floor(zs[iz_i] - np.float32(0.5)).astype(np.int32) & 3
    bayer_sub = _BAYER_3D_4X4[iz_m[:, None, None], iy_m[None, :, None], ix_m[None, None, :]]

    d_acc, rgb_b, tag_b, tm_b, em_b, mat_b, _feat_b, op_tag_b = _eval_smooth_blend_sdf_and_attrs(
        sb_op,
        gx,
        gy,
        gz,
        bayer_sub,
        frame_bones,
        root_bob_xyz,
        None,
        pid,
        tag_names,
        tag_to_id,
        solved_xforms=solved_xforms,
        op_tag_names=op_tag_names,
        op_tag_to_id=op_tag_to_id,
    )
    solid = d_acc <= np.float32(0.0)
    if not solid.any():
        return

    sub_ix = np.ix_(iz_i, iy_i, ix_i)
    mode = str(sb_op.get("mode", "add")).lower()
    if mode == "subtract":
        occ_sub = occ[sub_ix]
        tag_sub = tag_ids[sub_ix]
        tm_sub = team[sub_ix]
        em_sub = emissive[sub_ix]
        mat_sub = mat_ids[sub_ix]
        occ_sub[solid] = False
        tag_sub[solid] = -1
        tm_sub[solid] = 0.0
        em_sub[solid] = 0.0
        mat_sub[solid] = -1
        occ[sub_ix] = occ_sub
        tag_ids[sub_ix] = tag_sub
        team[sub_ix] = tm_sub
        emissive[sub_ix] = em_sub
        mat_ids[sub_ix] = mat_sub
        if op_tag_ids is not None:
            ot_sub = op_tag_ids[sub_ix]
            ot_sub[solid] = -1
            op_tag_ids[sub_ix] = ot_sub
        if bone_occ_out is not None:
            for b_mask in bone_occ_out.values():
                bm_sub = b_mask[sub_ix]
                bm_sub[solid] = False
                b_mask[sub_ix] = bm_sub
    else:
        occ_sub = occ[sub_ix]
        rgb_sub = rgb[sub_ix]
        tag_sub = tag_ids[sub_ix]
        tm_sub = team[sub_ix]
        em_sub = emissive[sub_ix]
        mat_sub = mat_ids[sub_ix]
        occ_sub[solid] = True
        rgb_sub[solid] = rgb_b[solid]
        tag_sub[solid] = tag_b[solid]
        tm_sub[solid] = tm_b[solid]
        em_sub[solid] = em_b[solid]
        mat_sub[solid] = mat_b[solid]
        occ[sub_ix] = occ_sub
        rgb[sub_ix] = rgb_sub
        tag_ids[sub_ix] = tag_sub
        team[sub_ix] = tm_sub
        emissive[sub_ix] = em_sub
        mat_ids[sub_ix] = mat_sub
        if op_tag_ids is not None:
            ot_sub = op_tag_ids[sub_ix]
            ot_sub[solid] = op_tag_b[solid]
            op_tag_ids[sub_ix] = ot_sub
        if bone_occ_out is not None:
            sb_key = sb_bone if sb_bone else "__static__"
            b_mask = bone_occ_out.get(sb_key)
            if b_mask is None:
                b_mask = np.zeros(occ.shape, dtype=bool)
                bone_occ_out[sb_key] = b_mask
            bm_sub = b_mask[sub_ix]
            bm_sub[solid] = True
            b_mask[sub_ix] = bm_sub


def _eval_op_on_3d_coords(
    op: dict[str, Any],
    rx: np.ndarray,
    ry: np.ndarray,
    rz: np.ndarray,
    mirror_flip: bool,
) -> np.ndarray:
    """Evaluate exact implicit CSG membership on arbitrary inverse-transformed 3D coordinates `(rx, ry, rz)`."""
    x_e = -rx if mirror_flip else rx
    otype = str(op.get("type", "")).lower()

    if otype in ("revolve", "spline_tube") or (
        _extract_shell_thickness(op) is not None and otype in _SDF_OP_TYPES
    ):
        return _sdf_op_on_3d_coords(op, rx, ry, rz, mirror_flip) <= np.float32(0.0)

    if otype == "box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        return (x_e >= x0) & (x_e <= x1) & (ry >= y0) & (ry <= y1) & (rz >= z0) & (rz <= z1)

    if otype == "chamfer_box":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        cxy = max(0.0, float(op.get("chamfer_xy", 0.0)))
        cz = max(0.0, float(op.get("chamfer_z", 0.0)))
        cz_bot = max(0.0, float(op.get("chamfer_z_bottom", 0.0)))
        mask = (x_e >= x0) & (x_e <= x1) & (ry >= y0) & (ry <= y1) & (rz >= z0) & (rz <= z1)
        if not mask.any():
            return mask
        cx, cy = 0.5 * (x0 + x1), 0.5 * (y0 + y1)
        hx, hy = 0.5 * (x1 - x0), 0.5 * (y1 - y0)
        dx = np.abs(x_e - cx)
        dy = np.abs(ry - cy)
        if cxy > 1e-4:
            mask &= (np.maximum(0.0, dx - max(0.0, hx - cxy)) + np.maximum(0.0, dy - max(0.0, hy - cxy))) <= (cxy + 1e-4)
        if cz > 1e-4:
            ez = np.maximum(0.0, rz - (z1 - cz))
            mask &= (np.maximum(0.0, dx - max(0.0, hx - cz)) + ez) <= (cz + 1e-4)
            mask &= (np.maximum(0.0, dy - max(0.0, hy - cz)) + ez) <= (cz + 1e-4)
        if cz_bot > 1e-4:
            ezb = np.maximum(0.0, (z0 + cz_bot) - rz)
            mask &= (np.maximum(0.0, dx - max(0.0, hx - cz_bot)) + ezb) <= (cz_bot + 1e-4)
            mask &= (np.maximum(0.0, dy - max(0.0, hy - cz_bot)) + ezb) <= (cz_bot + 1e-4)
        return mask

    if otype == "wedge":
        x0, y0, z0 = _vec3_f(op["min"])
        x1, y1, z1 = _vec3_f(op["max"])
        mask = (x_e >= x0) & (x_e <= x1) & (ry >= y0) & (ry <= y1) & (rz >= z0) & (rz <= z1)
        if not mask.any():
            return mask
        sa = str(op.get("slope_axis", "+y")).strip().lower()
        if sa in ("+y", "y"):
            t = (ry - y0) / max(1e-6, y1 - y0)
        elif sa == "-y":
            t = (y1 - ry) / max(1e-6, y1 - y0)
        elif sa in ("+x", "x"):
            t = (x_e - x0) / max(1e-6, x1 - x0)
        else:
            t = (x1 - x_e) / max(1e-6, x1 - x0)
        t = np.clip(t, 0.0, 1.0)
        if bool(op.get("slope_bottom", False)):
            mask &= rz >= (z0 + t * (z1 - z0))
        else:
            mask &= rz <= (z1 - t * (z1 - z0))
        return mask

    if otype == "cylinder":
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        r = float(op["radius"])
        h = float(op["height"])
        ax = str(op.get("axis", "z")).lower()
        if ax == "z":
            return (rz >= cz) & (rz <= cz + h) & (((x_e - cx) ** 2 + (ry - cy) ** 2) <= r * r)
        if ax == "y":
            return (ry >= cy) & (ry <= cy + h) & (((x_e - cx) ** 2 + (rz - cz) ** 2) <= r * r)
        return (x_e >= cx) & (x_e <= cx + h) & (((ry - cy) ** 2 + (rz - cz) ** 2) <= r * r)

    if otype in ("tube", "capsule"):
        p0 = np.asarray(_vec3_f(op["p0"]), dtype=np.float32)
        p1 = np.asarray(_vec3_f(op["p1"]), dtype=np.float32)
        r = float(op["radius"])
        cap = str(op.get("cap", "round" if otype == "capsule" else "flat")).lower()
        ab = p1 - p0
        ab2 = float(np.dot(ab, ab))
        if ab2 < 1e-8:
            return ((x_e - p0[0]) ** 2 + (ry - p0[1]) ** 2 + (rz - p0[2]) ** 2) <= (r * r)
        t_raw = ((x_e - p0[0]) * ab[0] + (ry - p0[1]) * ab[1] + (rz - p0[2]) * ab[2]) / ab2
        t_c = np.clip(t_raw, 0.0, 1.0)
        d2 = (x_e - (p0[0] + t_c * ab[0])) ** 2 + (ry - (p0[1] + t_c * ab[1])) ** 2 + (rz - (p0[2] + t_c * ab[2])) ** 2
        sub = d2 <= (r * r)
        if cap == "flat":
            sub &= (t_raw >= 0.0) & (t_raw <= 1.0)
        return sub

    if otype == "polygon_extrude":
        poly = np.asarray(op["points_2d"], dtype=np.float64)
        t0, t1 = float(op["t0"]), float(op["t1"])
        ax = str(op.get("axis", "x")).lower()
        if ax == "x":
            return (x_e >= t0) & (x_e <= t1) & _point_in_polygon_2d(ry, rz, poly)
        if ax == "y":
            return (ry >= t0) & (ry <= t1) & _point_in_polygon_2d(x_e, rz, poly)
        return (rz >= t0) & (rz <= t1) & _point_in_polygon_2d(x_e, ry, poly)

    if otype in ("sphere", "ellipsoid"):
        cx, cy, cz = _vec3_f(op.get("center", (0.0, 0.0, 0.0)))
        rad = op["radius"]
        rx_r, ry_r, rz_r = _vec3_f(rad) if isinstance(rad, (list, tuple)) else (float(rad), float(rad), float(rad))
        return (
            ((x_e - cx) / max(1e-5, rx_r)) ** 2
            + ((ry - cy) / max(1e-5, ry_r)) ** 2
            + ((rz - cz) / max(1e-5, rz_r)) ** 2
        ) <= 1.0

    return np.zeros(rx.shape, dtype=bool)


def _eval_expanded_op_transformed(
    op: dict[str, Any],
    xs: np.ndarray,
    ys: np.ndarray,
    zs: np.ndarray,
    R: np.ndarray,
    piv: np.ndarray,
    trans: np.ndarray,
    is_rot: bool,
) -> np.ndarray:
    """Anti-hole inverse-transform voxelizer for one expanded CSG op."""
    mir = bool(op.get("_side_mirror_flip", False))
    if not is_rot:
        return _eval_op_mask(op, xs - trans[0], ys - trans[1], zs - trans[2], mirror_flip=mir)

    Z, D, W = len(zs), len(ys), len(xs)
    bx0, bx1, by0, by1, bz0, bz1 = _transformed_op_bounds_8corners(op, R, piv, trans)
    pad = 1.0
    ix_i = np.nonzero((xs >= bx0 - pad) & (xs <= bx1 + pad))[0]
    iy_i = np.nonzero((ys >= by0 - pad) & (ys <= by1 + pad))[0]
    iz_i = np.nonzero((zs >= bz0 - pad) & (zs <= bz1 + pad))[0]
    out = np.zeros((Z, D, W), dtype=bool)
    if ix_i.size == 0 or iy_i.size == 0 or iz_i.size == 0:
        return out

    gz, gy, gx = np.meshgrid(zs[iz_i], ys[iy_i], xs[ix_i], indexing="ij")
    dx = gx - (piv[0] + trans[0])
    dy = gy - (piv[1] + trans[1])
    dz = gz - (piv[2] + trans[2])
    # Inverse rotation R^T maps world grid center back into op's rest space -> ZERO holes!
    RT = R.T
    rx = piv[0] + RT[0, 0] * dx + RT[0, 1] * dy + RT[0, 2] * dz
    ry = piv[1] + RT[1, 0] * dx + RT[1, 1] * dy + RT[1, 2] * dz
    rz = piv[2] + RT[2, 0] * dx + RT[2, 1] * dy + RT[2, 2] * dz
    out[np.ix_(iz_i, iy_i, ix_i)] = _eval_op_on_3d_coords(op, rx, ry, rz, mir)
    return out


def _compile_animated_csg_part(
    part_spec: dict[str, Any],
    frame_defs: list[dict[str, Any]],
    *,
    parent_idx: int,
    ground_to_z0: bool,
    drop_floating: bool,
    bone_occ_by_frame_out: list[dict[str, np.ndarray]] | None = None,
) -> CompiledCsgPart:
    """Compile a multi-frame kinematic CSG part with:
    1) Pre-split `mirror_x` into `<bone>_l` / `<bone>_r` (zero Bunny-Hop!)
    2) Rotated-8-corners Union AABB across ALL frames with frozen `pivot_xyz` (preserves `hip_bob_z` & prone `die`!)
    3) Anti-hole inverse-transform voxelization + `26-connected` `drop_floating` (preserves thin tilted limbs!).
    """
    pid = str(part_spec["id"])
    par = part_spec.get("parent_id")
    par_s = str(par).strip() if par not in (None, "") else None
    part_mirror = bool(part_spec.get("mirror_x", True))
    expanded_ops = _expand_ops_side_split(list(part_spec.get("ops") or []))

    # 1. Compute Rotated-8-Corners Union AABB across ALL frames (plus Frame 0 ground anchor)
    bx0, by0, bz0 = 1e9, 1e9, 1e9
    bx1, by1, bz1 = -1e9, -1e9, -1e9
    f0_bz0 = 1e9
    for fi, fd in enumerate(frame_defs):
        fbones = fd.get("bones") or {}
        bob = fd.get("bob_xyz", (0.0, 0.0, 0.0))
        sxf = fd.get("solved_xforms")
        for op in expanded_ops:
            if str(op.get("mode", "add")).lower() != "add":
                continue
            bname = str(op.get("bone", "") or "")
            R, piv, trans, _ = _resolve_bone_xform(bname, op, fbones, bob, solved_xforms=sxf)
            x0, x1, y0, y1, z0, z1 = _transformed_op_bounds_8corners(
                op, R, piv, trans, frame_bones=fbones, root_bob_xyz=bob, solved_xforms=sxf
            )
            bx0 = min(bx0, x0); bx1 = max(bx1, x1)
            by0 = min(by0, y0); by1 = max(by1, y1)
            bz0 = min(bz0, z0); bz1 = max(bz1, z1)
            if fi == 0:
                f0_bz0 = min(f0_bz0, z0)

    if bx1 <= bx0:
        bx0, bx1, by0, by1, bz0, bz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0
        f0_bz0 = 0.0

    if not all(math.isfinite(v) for v in (bx0, bx1, by0, by1, bz0, bz1)):
        raise ValueError(f"Animated CSG part '{pid}' produced non-finite bounds.")

    ix0 = int(math.floor(bx0))
    ix1 = int(math.ceil(bx1))
    iy0 = int(math.floor(by0))
    iy1 = int(math.ceil(by1))
    iz0 = int(math.floor(bz0))
    iz1 = int(math.ceil(bz1))
    W, D, Z = max(1, ix1 - ix0), max(1, iy1 - iy0), max(1, iz1 - iz0)
    if max(W, D, Z) > CSG_MAX_AXIS_VOXELS or (W * D * Z) > CSG_MAX_VOLUME_VOXELS:
        raise ValueError(
            f"Animated CSG part '{pid}' grid size ({W}x{D}x{Z}) exceeds limit ({CSG_MAX_AXIS_VOXELS} voxels/axis)."
        )

    xs = np.arange(W, dtype=np.float32) + np.float32(ix0 + 0.5)
    ys = np.arange(D, dtype=np.float32) + np.float32(iy0 + 0.5)
    zs = np.arange(Z, dtype=np.float32) + np.float32(iz0 + 0.5)

    # Anchor pivot_z from Frame 0 ground level so hip_bob_z > 0 stays elevated cleanly!
    f0_iz0 = int(math.floor(f0_bz0)) if f0_bz0 < 1e8 else iz0
    piv_x = float(-ix0)
    piv_y = float(-iy0)
    piv_z = float(f0_iz0 - iz0) if ground_to_z0 else float(-iz0)

    compiled_frames: list[dict[str, Any]] = []
    tag_names_f0: list[str] = []
    tag_ids_f0: np.ndarray | None = None
    op_tag_names_f0: list[str] = []
    op_tag_ids_f0: np.ndarray | None = None
    floating_f0 = 0

    for fi, fd in enumerate(frame_defs):
        fbones = fd.get("bones") or {}
        bob = fd.get("bob_xyz", (0.0, 0.0, 0.0))
        sxf = fd.get("solved_xforms")
        occ = np.zeros((Z, D, W), dtype=bool)
        rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
        tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
        tag_names: list[str] = []
        tag_to_id: dict[str, int] = {}
        op_tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
        op_tag_names: list[str] = []
        op_tag_to_id: dict[str, int] = {}
        team = np.zeros((Z, D, W), dtype=np.float32)
        emissive = np.zeros((Z, D, W), dtype=np.float32)
        mat_ids = np.full((Z, D, W), -1, dtype=np.int16)
        bone_occ_frame: dict[str, np.ndarray] | None = {} if bone_occ_by_frame_out is not None else None

        for op in expanded_ops:
            otype = str(op.get("type", "")).lower()
            if otype == "smooth_blend":
                _apply_smooth_blend_to_grid(
                    op,
                    xs,
                    ys,
                    zs,
                    fbones,
                    bob,
                    pid,
                    occ,
                    rgb,
                    tag_ids,
                    tag_names,
                    tag_to_id,
                    team,
                    emissive,
                    mat_ids,
                    solved_xforms=sxf,
                    op_tag_ids=op_tag_ids,
                    op_tag_names=op_tag_names,
                    op_tag_to_id=op_tag_to_id,
                    bone_occ_out=bone_occ_frame,
                )
                continue
            mode = str(op.get("mode", "add")).lower()
            bname = str(op.get("bone", "") or "")
            R, piv, trans, is_rot = _resolve_bone_xform(bname, op, fbones, bob, solved_xforms=sxf)
            m = _eval_expanded_op_transformed(op, xs, ys, zs, R, piv, trans, is_rot)
            if not m.any():
                continue
            if mode == "subtract":
                occ[m] = False
                tag_ids[m] = -1
                op_tag_ids[m] = -1
                team[m] = 0.0
                emissive[m] = 0.0
                mat_ids[m] = -1
                if bone_occ_frame is not None:
                    for b_mask in bone_occ_frame.values():
                        b_mask[m] = False
            else:
                col = _parse_color_u8(op.get("color"))
                tname = str(op.get("color_tag") or f"{pid}:#{col[0]:02x}{col[1]:02x}{col[2]:02x}")
                tid = tag_to_id.get(tname)
                if tid is None:
                    tid = len(tag_names)
                    tag_to_id[tname] = tid
                    tag_names.append(tname)
                otname = str(op.get("tag", "") or "").strip()
                if otname:
                    otid = op_tag_to_id.get(otname)
                    if otid is None:
                        otid = len(op_tag_names)
                        op_tag_to_id[otname] = otid
                        op_tag_names.append(otname)
                else:
                    otid = -1
                occ[m] = True
                rgb[m] = col
                tag_ids[m] = tid
                op_tag_ids[m] = otid
                team[m] = float(max(0.0, min(1.0, float(op.get("team", 0.0)))))
                emissive[m] = float(max(0.0, min(1.0, float(op.get("emissive", 0.0)))))
                if op.get("material_id") is not None:
                    mat_ids[m] = int(max(0, min(15, int(op["material_id"]))))
                else:
                    mat_ids[m] = -1
                if bone_occ_frame is not None:
                    bkey = bname.strip() if bname.strip() else "__static__"
                    b_mask = bone_occ_frame.get(bkey)
                    if b_mask is None:
                        b_mask = np.zeros(occ.shape, dtype=bool)
                        bone_occ_frame[bkey] = b_mask
                    b_mask |= m

        fcnt = 0
        if occ.any() and drop_floating:
            # 26-connected labeling prevents deleting thin tilted limbs/rifles!
            cc_labels, n_cc = label_connected_components_3d(occ, connectivity=26)
            if n_cc > 1:
                counts = np.bincount(cc_labels.ravel())
                counts[0] = 0
                main_cc = int(np.argmax(counts))
                keep = cc_labels == main_cc
                occ &= keep
                tag_ids[~keep] = -1
                op_tag_ids[~keep] = -1
                team[~keep] = 0.0
                emissive[~keep] = 0.0
                mat_ids[~keep] = -1
                if bone_occ_frame is not None:
                    for b_mask in bone_occ_frame.values():
                        b_mask &= keep
        if bone_occ_by_frame_out is not None and bone_occ_frame is not None:
            bone_occ_by_frame_out.append({k: v for k, v in bone_occ_frame.items() if v.any()})
        if fi == 0:
            tag_names_f0 = tag_names
            tag_ids_f0 = tag_ids
            op_tag_names_f0 = op_tag_names
            op_tag_ids_f0 = op_tag_ids
            floating_f0 = fcnt
        compiled_frames.append(
            {
                "occ": occ,
                "rgb": rgb,
                "team_mask": team,
                "emissive_mask": emissive,
                "material_ids": mat_ids,
                "op_tag_ids": op_tag_ids,
                "op_tag_names": list(op_tag_names),
            }
        )

    f0 = compiled_frames[0]
    att = _vec3_f(part_spec.get("attach_xyz", (0.0, 0.0, 0.0)))
    return CompiledCsgPart(
        part_id=pid,
        parent_id=par_s,
        parent_idx=parent_idx,
        occ=f0["occ"],
        rgb=f0["rgb"],
        albedo_ao_rgb=None,
        color_tag_ids=tag_ids_f0 if tag_ids_f0 is not None else np.full((Z, D, W), -1, dtype=np.int16),
        color_tag_names=tag_names_f0,
        team_mask=f0["team_mask"],
        emissive_mask=f0["emissive_mask"],
        material_ids=f0["material_ids"],
        pivot_xyz=(piv_x, piv_y, piv_z),
        attach_xyz=att,
        attach_mode=str(part_spec.get("attach_mode", "free")).lower(),
        base_yaw_deg=float(part_spec.get("base_yaw_deg", 0.0)),
        mirror_x=part_mirror,
        caster_layer_default=int(part_spec.get("caster_layer_default", 0)),
        floating_components=floating_f0,
        motion=dict(part_spec.get("motion") or {}),
        recoil=dict(part_spec.get("recoil") or {}),
        extra_frames=compiled_frames[1:],
        op_tag_ids=op_tag_ids_f0 if op_tag_ids_f0 is not None else np.full((Z, D, W), -1, dtype=np.int16),
        op_tag_names=op_tag_names_f0,
    )


def compile_csg_spec(
    spec: dict[str, Any],
    *,
    drop_floating: bool = False,
    strict: bool = True,
    base_dir: str | Path | None = None,
    weld_gaps: int = 0,
    weld_max_cells: int = 12,
) -> dict[str, Any]:
    """Validate and compile a complete `vscsg/1` specification (+ optional parametric `clips`)."""
    depth_err = _check_csg_op_depth(spec)
    if depth_err is not None:
        raise ValueError(depth_err)
    from .spec_kits import resolve_spec_inheritance

    spec, origin_map = resolve_spec_inheritance(spec, base_dir=base_dir)
    depth_err = _check_csg_op_depth(spec)
    if depth_err is not None:
        raise ValueError(_annotate_errors_with_origin([depth_err], origin_map)[0])
    spec = expand_kitbash_macros(spec)
    val = csg_validate(spec, base_dir=base_dir)
    if origin_map and val.get("errors"):
        val["errors"] = _annotate_errors_with_origin(val["errors"], origin_map, spec=spec)
    if strict and not val["ok"]:
        raise ValueError("Invalid CSG spec:\n  - " + "\n  - ".join(val["errors"]))

    raw_parts = list(spec.get("parts") or [])
    by_id = {str(p["id"]): p for p in raw_parts if isinstance(p, dict) and p.get("id")}
    ordered_ids: list[str] = []
    remaining = list(by_id.keys())
    placed: set[str] = set()
    for _ in range(len(remaining) + 1):
        progressed = False
        for pid in list(remaining):
            par = by_id[pid].get("parent_id")
            par_s = str(par).strip() if par not in (None, "") else None
            if par_s is None or par_s in placed:
                ordered_ids.append(pid)
                placed.add(pid)
                remaining.remove(pid)
                progressed = True
        if not remaining or not progressed:
            break
    ordered_ids.extend(remaining)

    id_to_idx = {pid: idx for idx, pid in enumerate(ordered_ids)}
    raw_clips = [c for c in (spec.get("clips") or []) if isinstance(c, dict)]
    can_dz = float(spec.get("canonical_dz", 1.0))

    # Flatten clip keyframes and detect which parts animate (factorized: static children stay 1 frame!)
    has_rig = has_rig_spec_features(spec)
    bones_norm: dict[str, dict[str, Any]] = {}
    topo_order: list[str] = []
    ik_norm: list[dict[str, Any]] = []
    rig_frames_meta: list[dict[str, Any]] = []

    flat_frames: list[dict[str, Any]] = []
    clips_meta: list[dict[str, Any]] = []
    animated_part_ids: set[str] = set()
    if has_rig:
        if spec.get("bones") is not None:
            bones_norm, topo_order = normalize_bone_skeleton(spec.get("bones"))
        if spec.get("ik") is not None and bones_norm:
            ik_norm = normalize_ik_list(spec.get("ik"), bones_norm, spec.get("bones"))
        if raw_clips:
            part_bones: dict[str, set[str]] = {}
            for pid in ordered_ids:
                eops = _expand_ops_side_split(list(by_id[pid].get("ops") or []))
                part_bones[pid] = _collect_bone_names(eops)
            flat_frames, clips_meta = expand_clips_with_rig(spec)
            for fd in flat_frames:
                if bones_norm:
                    rig_res = solve_frame_rig(
                        bones_norm,
                        topo_order,
                        ik_norm,
                        fd["bones"],
                        fd.get("ik"),
                        fd["bob_xyz"],
                        snap_voxel_bob=bool(fd.get("snap_voxel_bob", False)),
                        snap_bones=fd.get("snap_bones"),
                    )
                    fd["solved_xforms"] = rig_res["xforms"]
                    fd["bob_xyz"] = rig_res["bob_xyz"]
                    fd["bone_world_pos"] = rig_res["bone_world_pos"]
                    fd["ik_solved"] = rig_res["ik_solved"]
                    fd["ik_driven_bones"] = rig_res["ik_driven_bones"]
                elif fd.get("snap_voxel_bob", False):
                    b = fd["bob_xyz"]
                    fd["bob_xyz"] = (float(round(b[0])), float(round(b[1])), float(round(b[2])))
                    snap_set = set(fd["snap_bones"]) if isinstance(fd.get("snap_bones"), list) else None
                    for bn, bspec in (fd.get("bones") or {}).items():
                        if not isinstance(bspec, dict):
                            continue
                        if snap_set is not None and bn not in snap_set:
                            continue
                        if isinstance(bspec.get("pos"), list) and len(bspec["pos"]) >= 3:
                            bspec["pos"] = [float(round(float(v))) for v in bspec["pos"][:3]]
                        if isinstance(bspec.get("translate"), list) and len(bspec["translate"]) >= 3:
                            bspec["translate"] = [float(round(float(v))) for v in bspec["translate"][:3]]
                    fd["bone_world_pos"] = {}
                    fd["ik_solved"] = {}
                else:
                    fd["bone_world_pos"] = {}
                    fd["ik_solved"] = {}

                t_pid = str(fd.get("part_id", "") or "").strip()
                if t_pid and t_pid in by_id:
                    animated_part_ids.add(t_pid)
                else:
                    active_b = set((fd.get("bones") or {}).keys())
                    if fd.get("solved_xforms"):
                        active_b.update(fd["solved_xforms"].keys())
                    for pid, bset in part_bones.items():
                        if bset.intersection(active_b):
                            animated_part_ids.add(pid)
            if flat_frames and not animated_part_ids and ordered_ids:
                animated_part_ids.add(ordered_ids[0])
    elif raw_clips:
        # Collect which part owns which expanded bone name (recursing into smooth_blend.children)
        part_bones = {}
        for pid in ordered_ids:
            eops = _expand_ops_side_split(list(by_id[pid].get("ops") or []))
            part_bones[pid] = _collect_bone_names(eops)

        cursor = 0
        for c in raw_clips:
            cid = str(c.get("id", f"clip_{len(clips_meta)}"))
            c_frames = list(c.get("frames") or [])
            if not c_frames:
                continue
            clips_meta.append(
                {
                    "id": cid,
                    "start": cursor,
                    "count": len(c_frames),
                    "fps": float(c.get("fps", 10.0)),
                    "loop": bool(c.get("loop", True)),
                    "shadow_stride": max(1, int(c.get("shadow_stride", 1))),
                }
            )
            c_target_part = str(c.get("part_id", "") or "").strip()
            for kf in c_frames:
                kf_d = kf if isinstance(kf, dict) else {}
                fbones = dict(kf_d.get("bones") or {})
                hbz = float(kf_d.get("hip_bob_z", 0.0))
                bob = _vec3_f(kf_d.get("bob_xyz", (0.0, 0.0, hbz)))
                t_pid = str(kf_d.get("part_id", c_target_part) or "").strip()
                if t_pid and t_pid in by_id:
                    animated_part_ids.add(t_pid)
                else:
                    for pid, bset in part_bones.items():
                        if bset.intersection(fbones.keys()):
                            animated_part_ids.add(pid)
                flat_frames.append(
                    {
                        "bones": fbones,
                        "bob_xyz": bob,
                        "attach_deltas": dict(kf_d.get("attach_deltas") or {}),
                        "socket_deltas": dict(kf_d.get("socket_deltas") or {}),
                    }
                )
            cursor += len(c_frames)
        if flat_frames and not animated_part_ids and ordered_ids:
            animated_part_ids.add(ordered_ids[0])

    # Normalize frame 0 hip_bob baseline so delta_xyz(frame 0) === (0, 0, 0) for v1 compatibility
    bob0 = flat_frames[0]["bob_xyz"] if flat_frames else (0.0, 0.0, 0.0)

    collect_bone_occ = has_rig or any(
        bool(_collect_bone_names(_expand_ops_side_split(list(by_id[pid].get("ops") or []))))
        for pid in ordered_ids
    )
    part_bone_occ_by_frame: dict[str, list[dict[str, np.ndarray]]] = {}

    compiled: list[CompiledCsgPart] = []
    weld_reports: dict[str, Any] = {}
    for pid in ordered_ids:
        ps = by_id[pid]
        par = ps.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        pidx = id_to_idx.get(par_s, -1) if par_s else -1
        ground_root = (pidx < 0) and (int(ps.get("caster_layer_default", 0)) == 0)
        if pid in animated_part_ids and (len(flat_frames) >= 1 if has_rig else len(flat_frames) > 1):
            bocc_list: list[dict[str, np.ndarray]] | None = [] if collect_bone_occ else None
            compiled.append(
                _compile_animated_csg_part(
                    ps,
                    flat_frames,
                    parent_idx=pidx,
                    ground_to_z0=ground_root,
                    drop_floating=drop_floating,
                    bone_occ_by_frame_out=bocc_list,
                )
            )
            if bocc_list:
                part_bone_occ_by_frame[pid] = bocc_list
        else:
            bocc_static: dict[str, np.ndarray] | None = {} if collect_bone_occ else None
            compiled.append(
                compile_csg_part(
                    ps,
                    parent_idx=pidx,
                    ground_to_z0=ground_root,
                    drop_floating=drop_floating,
                    bone_occ_out=bocc_static,
                    weld_gaps=int(weld_gaps),
                    weld_max_cells=int(weld_max_cells),
                    weld_report_out=weld_reports,
                )
            )
            if bocc_static:
                part_bone_occ_by_frame[pid] = [bocc_static]

    # Cross-part `paint_stamp` ops targeting another part_id
    comp_by_id = {cp.part_id: cp for cp in compiled}
    for pid in ordered_ids:
        for op in by_id[pid].get("ops") or []:
            if not isinstance(op, dict) or str(op.get("type", "")).lower() != "paint_stamp":
                continue
            tpart = str(op.get("target_part") or "").strip()
            if tpart and tpart != pid and tpart in comp_by_id:
                tgt = comp_by_id[tpart]
                t_map = {n: i for i, n in enumerate(tgt.color_tag_names)}
                _apply_paint_stamp_to_grid(
                    op,
                    tgt.occ,
                    tgt.rgb,
                    tgt.color_tag_ids,
                    tgt.color_tag_names,
                    t_map,
                    tgt.team_mask,
                    tgt.emissive_mask,
                    tgt.material_ids,
                    int(round(-tgt.pivot_xyz[0])),
                    int(round(-tgt.pivot_xyz[1])),
                    int(round(-tgt.pivot_xyz[2])),
                    tgt.part_id,
                )

    resolve_part_world_transforms(compiled, canonical_dz=can_dz)

    # Derive Sparse Attach Deltas (Hip Bobbing for children of animated parents) & Sparse Socket Deltas!
    attach_deltas_out: list[dict[str, Any]] = []
    socket_deltas_out: list[dict[str, Any]] = []
    sockets_raw = list(spec.get("sockets") or [])

    if has_rig and flat_frames:
        if len(flat_frames) > 1:
            for pi, cp in enumerate(compiled):
                if cp.parent_idx < 0:
                    continue
                par_id = compiled[cp.parent_idx].part_id
                if par_id not in animated_part_ids:
                    continue
                for fi in range(1, len(flat_frames)):
                    fd = flat_frames[fi]
                    expl = fd["attach_deltas"].get(cp.part_id)
                    if expl is not None:
                        dxyz = _vec3_f(expl)
                    else:
                        b = fd["bob_xyz"]
                        dxyz = (b[0] - bob0[0], b[1] - bob0[1], (b[2] - bob0[2]) * can_dz)
                    if abs(dxyz[0]) + abs(dxyz[1]) + abs(dxyz[2]) > 1e-6:
                        attach_deltas_out.append(
                            {"part_idx": pi, "parent_frame_idx": fi, "delta_xyz": [dxyz[0], dxyz[1], dxyz[2]]}
                        )

        for fi, fd in enumerate(flat_frames):
            sock_world_pos: dict[str, list[float]] = {}
            sxf = fd.get("solved_xforms")
            for si, sock in enumerate(sockets_raw):
                if not isinstance(sock, dict):
                    continue
                sid = str(sock.get("id", f"sock_{si}"))
                s_bone = str(sock.get("bone", "") or "").strip()
                s_par = str(sock.get("parent_id", "") or "").strip()
                base_off = sock.get("local_offset_px", (0.0, 0.0))
                base_p = np.array([float(base_off[0]), float(base_off[1]), float(sock.get("local_z_px", 0.0))], dtype=np.float32)
                base_piv = _vec3_f(sock.get("bone_pivot", (0.0, 0.0, 0.0)))

                if sxf is not None and s_bone and s_bone in sxf:
                    R, piv, trans, _ = sxf[s_bone]
                    p_new = piv + (base_p - piv) @ R.T + trans
                    dp = p_new - base_p
                    dyaw = math.degrees(math.atan2(float(R[1, 0]), float(R[0, 0])))
                elif s_bone and s_bone in fd["bones"]:
                    R, piv, trans, _ = _resolve_bone_xform(s_bone, {"bone_pivot": base_piv}, fd["bones"], fd["bob_xyz"])
                    p_new = piv + (base_p - piv) @ R.T + trans
                    dp = p_new - base_p
                    dyaw = math.degrees(math.atan2(float(R[1, 0]), float(R[0, 0])))
                else:
                    bob_f = np.asarray(fd["bob_xyz"], dtype=np.float32) if (not s_par or s_par in animated_part_ids) else np.zeros(3, dtype=np.float32)
                    p_new = base_p + bob_f
                    dp = np.zeros(3, dtype=np.float32)
                    dyaw = 0.0

                sock_world_pos[sid] = [float(p_new[0]), float(p_new[1]), float(p_new[2])]

                if fi >= 1 and (not s_par or s_par in animated_part_ids):
                    if sid in fd["socket_deltas"]:
                        sd_raw = fd["socket_deltas"][sid]
                        doff = sd_raw.get("delta_offset_px", (0.0, 0.0))
                        dz = float(sd_raw.get("delta_z_px", 0.0))
                        dyaw_e = float(sd_raw.get("delta_yaw_deg", 0.0))
                        socket_deltas_out.append(
                            {"socket_idx": si, "frame_idx": fi, "delta_offset_px": [float(doff[0]), float(doff[1])], "delta_z_px": dz, "delta_yaw_deg": dyaw_e}
                        )
                    elif s_bone and (abs(float(dp[0])) + abs(float(dp[1])) + abs(float(dp[2])) + abs(dyaw) > 1e-5):
                        socket_deltas_out.append(
                            {
                                "socket_idx": si,
                                "frame_idx": fi,
                                "delta_offset_px": [float(dp[0]), float(dp[1])],
                                "delta_z_px": float(dp[2]),
                                "delta_yaw_deg": dyaw,
                            }
                        )

            rig_frames_meta.append(
                {
                    "bone_world_pos": fd.get("bone_world_pos") or {},
                    "ik_solved": fd.get("ik_solved") or {},
                    "socket_world_pos": sock_world_pos,
                    "bob_xyz": [float(v) for v in fd["bob_xyz"]],
                    "duration_ms": float(fd.get("duration_ms", 100.0)),
                    "events": list(fd.get("events") or []),
                }
            )
    elif len(flat_frames) > 1:
        for pi, cp in enumerate(compiled):
            if cp.parent_idx < 0:
                continue
            par_id = compiled[cp.parent_idx].part_id
            if par_id not in animated_part_ids:
                continue
            for fi in range(1, len(flat_frames)):
                fd = flat_frames[fi]
                expl = fd["attach_deltas"].get(cp.part_id)
                if expl is not None:
                    dxyz = _vec3_f(expl)
                else:
                    b = fd["bob_xyz"]
                    dxyz = (b[0] - bob0[0], b[1] - bob0[1], (b[2] - bob0[2]) * can_dz)
                if abs(dxyz[0]) + abs(dxyz[1]) + abs(dxyz[2]) > 1e-6:
                    attach_deltas_out.append(
                        {"part_idx": pi, "parent_frame_idx": fi, "delta_xyz": [dxyz[0], dxyz[1], dxyz[2]]}
                    )

        for si, sock in enumerate(sockets_raw):
            if not isinstance(sock, dict):
                continue
            sid = str(sock.get("id", ""))
            s_bone = str(sock.get("bone", "") or "").strip()
            s_par = str(sock.get("parent_id", "") or "").strip()
            if s_par and s_par not in animated_part_ids:
                continue
            base_off = sock.get("local_offset_px", (0.0, 0.0))
            base_p = np.array([float(base_off[0]), float(base_off[1]), float(sock.get("local_z_px", 0.0))], dtype=np.float32)
            base_piv = _vec3_f(sock.get("bone_pivot", (0.0, 0.0, 0.0)))
            for fi in range(1, len(flat_frames)):
                fd = flat_frames[fi]
                if sid in fd["socket_deltas"]:
                    sd_raw = fd["socket_deltas"][sid]
                    doff = sd_raw.get("delta_offset_px", (0.0, 0.0))
                    dz = float(sd_raw.get("delta_z_px", 0.0))
                    dyaw = float(sd_raw.get("delta_yaw_deg", 0.0))
                    socket_deltas_out.append(
                        {"socket_idx": si, "frame_idx": fi, "delta_offset_px": [float(doff[0]), float(doff[1])], "delta_z_px": dz, "delta_yaw_deg": dyaw}
                    )
                elif s_bone and s_bone in fd["bones"]:
                    R, piv, trans, _ = _resolve_bone_xform(s_bone, {"bone_pivot": base_piv}, fd["bones"], fd["bob_xyz"])
                    p_new = piv + (base_p - piv) @ R.T + trans
                    dp = p_new - base_p
                    dyaw = float(fd["bones"][s_bone].get("rot_z", 0.0))
                    if abs(float(dp[0])) + abs(float(dp[1])) + abs(float(dp[2])) + abs(dyaw) > 1e-5:
                        socket_deltas_out.append(
                            {
                                "socket_idx": si,
                                "frame_idx": fi,
                                "delta_offset_px": [float(dp[0]), float(dp[1])],
                                "delta_z_px": float(dp[2]),
                                "delta_yaw_deg": dyaw,
                            }
                        )

    # Apply palette lock if explicitly provided in spec
    pal_hex = parse_hex_palette(spec.get("palette"))
    if pal_hex:
        for cp in compiled:
            if cp.occ.any():
                cp.rgb[cp.occ] = snap_rgb_pts_oklab(
                    cp.rgb[cp.occ],
                    pal_hex,
                    em_pts=cp.emissive_mask[cp.occ],
                    tm_pts=cp.team_mask[cp.occ],
                )
            for ef in cp.extra_frames:
                if ef["occ"].any():
                    ef["rgb"][ef["occ"]] = snap_rgb_pts_oklab(
                        ef["rgb"][ef["occ"]],
                        pal_hex,
                        em_pts=ef["emissive_mask"][ef["occ"]],
                        tm_pts=ef["team_mask"][ef["occ"]],
                    )

    sp_cfg = spec.get("surface_patterns")
    if sp_cfg:
        sp_list = (
            ("panel_seams", "rivet_trim", "bayer_weathering")
            if sp_cfg is True
            else tuple(str(p) for p in sp_cfg)
        )
        sp_seed = int(spec.get("surface_pattern_seed", 1))
        sp_max_dl = float(spec.get("surface_pattern_max_delta_l", 0.07))
        for idx_p, cp in enumerate(compiled):
            apply_procedural_surface_pattern(
                cp,
                patterns=sp_list,
                palette_colors=pal_hex or None,
                max_delta_l=sp_max_dl,
                seed=sp_seed + idx_p * 37,
            )

    bundle_out: dict[str, Any] = {
        "validation": val,
        "asset_id": str(spec.get("asset_id", "csg_unit")),
        "weld_reports": weld_reports,
        "canonical_dz": can_dz,
        "default_elev_deg": float(spec.get("default_elev_deg", 42.8)),
        "palette": pal_hex,
        "parts": compiled,
        "sockets": sockets_raw,
        "clips": clips_meta,
        "socket_deltas": socket_deltas_out,
        "attach_deltas": attach_deltas_out,
        "origin_map": dict(origin_map),
    }
    if "review" in spec and spec.get("review") is not None:
        bundle_out["review"] = copy.deepcopy(spec.get("review"))
    if has_rig:
        bundle_out["motion_meta"] = {
            "clips": clips_meta,
            "bones": bones_norm,
            "ik": ik_norm,
            "rig_frames": rig_frames_meta,
        }
    if part_bone_occ_by_frame:
        att_map: dict[tuple[int, int], tuple[float, float, float]] = {}
        for ad in attach_deltas_out:
            att_map[(int(ad.get("part_idx", -1)), int(ad.get("parent_frame_idx", 0)))] = tuple(
                float(v) for v in (ad.get("delta_xyz") or (0.0, 0.0, 0.0))[:3]
            )
        total_f = max([1] + [len(fl) for fl in part_bone_occ_by_frame.values()])
        bone_keys_by_frame: list[dict[str, dict[str, np.ndarray]]] = []
        for fi in range(total_f):
            frame_entry: dict[str, dict[str, np.ndarray]] = {}
            for pi, cp in enumerate(compiled):
                p_frames = part_bone_occ_by_frame.get(cp.part_id)
                if not p_frames:
                    continue
                p_fi = (fi % len(p_frames)) if len(p_frames) > 1 else 0
                bmap = p_frames[p_fi]
                if len(bmap) < 2 and "__static__" in bmap:
                    continue
                extra_off = (0.0, 0.0, 0.0)
                if 0 <= cp.parent_idx < len(compiled):
                    par_fc = 1 + len(compiled[cp.parent_idx].extra_frames)
                    par_fi = (fi % par_fc) if par_fc > 1 else 0
                    dxyz = att_map.get((pi, par_fi))
                    if dxyz is not None:
                        extra_off = dxyz
                packed_map: dict[str, np.ndarray] = {}
                for bn, b_mask in bmap.items():
                    if b_mask.any():
                        packed_map[bn] = _mask_to_world_voxel_keys(b_mask, cp, can_dz, extra_off)
                if packed_map:
                    frame_entry[cp.part_id] = packed_map
            bone_keys_by_frame.append(frame_entry)
        if any(bool(fe) for fe in bone_keys_by_frame):
            bundle_out["bone_voxel_keys_by_frame"] = bone_keys_by_frame
    return bundle_out


def compiled_csg_to_vsvox_bytes(
    compiled_bundle: dict[str, Any],
    *,
    ao_strength: float = 0.35,
    normal_sigma: float = 1.2,
    precompute_df: bool | str = "on",
    has_true_underside: bool = True,
) -> bytes:
    """Encode a compiled CSG bundle (+ optional animated clips) into `.vsvox` v1 (+ TLV ANIM)."""
    parts: list[CompiledCsgPart] = compiled_bundle["parts"]
    can_dz = float(compiled_bundle.get("canonical_dz", 1.0))
    elev_deg = float(compiled_bundle.get("default_elev_deg", 42.8))
    sockets = list(compiled_bundle.get("sockets") or [])
    pal = compiled_bundle.get("palette") or None
    clips = compiled_bundle.get("clips") or None
    socket_deltas = compiled_bundle.get("socket_deltas") or None
    attach_deltas = compiled_bundle.get("attach_deltas") or None

    # Compute canonical bounding extent across all parts in world coords
    min_x, min_y, min_z = 1e9, 1e9, 1e9
    max_x, max_y, max_z = -1e9, -1e9, -1e9
    for cp in parts:
        Z, D, W = cp.occ.shape
        wx, wy, wz = cp.world_pos_vs
        px, py, pz = cp.pivot_xyz
        min_x = min(min_x, wx - px)
        max_x = max(max_x, wx + (W - px))
        min_y = min(min_y, wy - py)
        max_y = max(max_y, wy + (D - py))
        min_z = min(min_z, wz - pz * can_dz)
        max_z = max(max_z, wz + (Z - pz) * can_dz)
    canon_w = max(1, int(math.ceil(max_x - min_x)))
    canon_d = max(1, int(math.ceil(max_y - min_y)))
    canon_z = max(1, int(math.ceil((max_z - min_z) / max(1e-4, can_dz))))

    def _build_frame_maps(occ_f: np.ndarray, rgb_f: np.ndarray, alb_override: np.ndarray | None, tm_f: np.ndarray, em_f: np.ndarray, mids_f: np.ndarray, sig: float) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
        if alb_override is not None:
            alb = np.ascontiguousarray(alb_override, dtype=np.uint8)
        else:
            ao = compute_voxel_ao(occ_f)
            non_em = 1.0 - np.clip(em_f, 0.0, 1.0)
            eff_ao = 1.0 - non_em * float(ao_strength) * (1.0 - np.clip(ao, 0.0, 1.0))
            alb = np.clip(np.round(rgb_f.astype(np.float32) * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)
        fin_m = classify_material_ids(occ_f, alb, em_f, tm_f, user_material_override=mids_f)
        norms = compute_sdf_normals(occ_f, sigma=sig, canonical_dz=can_dz, material_ids=fin_m)
        return alb, norms, fin_m

    vs_parts: list[VsvoxPartData] = []
    for cp in parts:
        Z, D, W = cp.occ.shape
        eff_sig = min(float(normal_sigma), 0.90) if cp.extra_frames else float(normal_sigma)
        albedo_ao, normals, final_mats = _build_frame_maps(
            cp.occ, cp.rgb, cp.albedo_ao_rgb, cp.team_mask, cp.emissive_mask, cp.material_ids, eff_sig
        )
        extra_vs: list[VsvoxFrameData] = []
        for ef in cp.extra_frames:
            e_alb, e_norm, e_mats = _build_frame_maps(
                ef["occ"], ef["rgb"], None, ef["team_mask"], ef["emissive_mask"], ef["material_ids"], eff_sig
            )
            extra_vs.append(
                VsvoxFrameData(
                    occ=ef["occ"],
                    albedo_ao_rgb=e_alb,
                    normals=e_norm,
                    team_mask=ef["team_mask"],
                    emissive_mask=ef["emissive_mask"],
                    material_ids=e_mats,
                )
            )

        att_phys = (
            float(cp.attach_xyz[0]),
            float(cp.attach_xyz[1]),
            float(cp.attach_xyz[2]) * can_dz,
        )
        z_min_p = -float(cp.pivot_xyz[2]) * can_dz
        z_max_p = (float(Z) - float(cp.pivot_xyz[2])) * can_dz
        vs_parts.append(
            VsvoxPartData(
                part_id=cp.part_id,
                parent_idx=cp.parent_idx,
                occ=cp.occ,
                albedo_ao_rgb=albedo_ao,
                normals=normals,
                team_mask=cp.team_mask,
                emissive_mask=cp.emissive_mask,
                material_ids=final_mats,
                pivot_xyz=cp.pivot_xyz,
                attach_xyz=att_phys,
                z_min_phys=z_min_p,
                z_max_phys=z_max_p,
                base_yaw_deg=cp.base_yaw_deg,
                motion=cp.motion,
                recoil=cp.recoil,
                caster_layer_default=cp.caster_layer_default,
                extra_frames=extra_vs,
            )
        )

    return encode_vsvox(
        vs_parts,
        canonical_size=(canon_w, canon_d, canon_z),
        canonical_dz=can_dz,
        default_elev_deg=elev_deg,
        sockets=sockets,
        palette_colors=pal,
        precompute_df=precompute_df,
        has_true_underside=has_true_underside,
        clips=clips,
        socket_deltas=socket_deltas,
        attach_deltas=attach_deltas,
    )


def mutate_op_center_halfsize(
    op: dict[str, Any],
    axis: int,
    delta_center: float = 0.0,
    delta_half: float = 0.0,
    pin_z_min: bool = False,
    pin_pivot_xy: bool = False,
) -> dict[str, Any] | None:
    """Return a mutated copy of a CSG op parameterized cleanly in `(center, half_size)` space.

    Guarantees non-degenerate minimum thickness (`>= 1.0` voxel) and preserves `mirror_x` symmetry.
    When `pin_z_min=True` and `axis == 2`, vertical resizing adjusts `max[2]` upward/downward
    without pushing `min[2]` underground or lifting a `roof_locked` turret off the hull roof!
    When `pin_pivot_xy=True`, centered ops stay locked to the part's local rotation axis `(0, 0)`
    (position is tuned via `attach_xyz`, never eccentric pivot drift!).
    """
    out = copy.deepcopy(op)
    otype = str(out.get("type", "")).lower()

    if otype in ("box", "chamfer_box", "wedge"):
        mn = list(_vec3_f(out["min"]))
        mx = list(_vec3_f(out["max"]))
        if pin_z_min and axis == 2:
            if abs(delta_center) > 1e-6:
                return None
            new_max_z = round(mx[2] + 2.0 * delta_half, 3)
            if new_max_z - mn[2] < 1.0:
                return None
            mx[2] = new_max_z
            out["max"] = mx
            return out
        c = 0.5 * (mn[axis] + mx[axis]) + delta_center
        h = 0.5 * (mx[axis] - mn[axis]) + delta_half
        if h < 0.5:
            return None
        # Keep symmetric X ops centered around 0 unless explicitly mirror_x (paired side pod)
        if axis == 0 and not bool(out.get("mirror_x", False)) and abs(mn[0] + mx[0]) < 1e-4 and abs(delta_center) > 1e-6:
            return None
        # Keep rotating roof_locked turret main blocks centered on local pivot (0, 0)
        if pin_pivot_xy and axis in (0, 1) and abs(mn[axis] + mx[axis]) < 1.0 and abs(delta_center) > 1e-6:
            return None
        mn[axis] = round(c - h, 3)
        mx[axis] = round(c + h, 3)
        if mn[axis] >= mx[axis] - 0.5:
            return None
        out["min"] = mn
        out["max"] = mx
        return out

    if otype == "cylinder":
        ax_map = {"x": 0, "y": 1, "z": 2}
        c_ax = ax_map.get(str(out.get("axis", "z")).lower(), 2)
        ctr = list(_vec3_f(out.get("center", (0.0, 0.0, 0.0))))
        if axis == c_ax:
            if pin_z_min and axis == 2 and abs(delta_center) > 1e-6:
                return None
            h = float(out["height"]) + 2.0 * delta_half
            if h < 1.0:
                return None
            if not (pin_z_min and axis == 2):
                ctr[axis] = round(ctr[axis] + delta_center - delta_half, 3)
            out["center"] = ctr
            out["height"] = round(h, 3)
        else:
            r = float(out["radius"]) + delta_half
            if r < 0.5:
                return None
            ctr[axis] = round(ctr[axis] + delta_center, 3)
            out["center"] = ctr
            out["radius"] = round(r, 3)
        return out

    if otype in ("tube", "capsule"):
        p0 = list(_vec3_f(out["p0"]))
        p1 = list(_vec3_f(out["p1"]))
        # Keep centered single gun barrel on local X=0 centerline!
        if axis == 0 and not bool(out.get("mirror_x", False)) and abs(p0[0]) < 1e-4 and abs(p1[0]) < 1e-4 and abs(delta_center) > 1e-6:
            return None
        if abs(delta_center) > 1e-6:
            p0[axis] = round(p0[axis] + delta_center, 3)
            p1[axis] = round(p1[axis] + delta_center, 3)
        if abs(delta_half) > 1e-6:
            # Extend p1 along dominant tube axis or grow radius
            ab = [p1[i] - p0[i] for i in range(3)]
            dom = int(np.argmax([abs(v) for v in ab]))
            if axis == dom:
                sgn = 1.0 if ab[dom] >= 0.0 else -1.0
                p1[dom] = round(p1[dom] + sgn * 2.0 * delta_half, 3)
                if abs(p1[dom] - p0[dom]) < 1.0:
                    return None
            else:
                r = float(out["radius"]) + delta_half
                if r < 0.5:
                    return None
                out["radius"] = round(r, 3)
        out["p0"] = p0
        out["p1"] = p1
        return out

    return None


def _apply_surface_pattern_to_frame(
    occ: np.ndarray,
    rgb: np.ndarray,
    emissive_mask: np.ndarray,
    team_mask: np.ndarray,
    *,
    patterns: tuple[str, ...],
    pal_u8: np.ndarray | None,
    pal_lab: np.ndarray | None,
    max_delta_l: float,
    seed: int,
) -> np.ndarray:
    """Apply deterministic Oklab-bounded surface detail patterns to a single voxel frame `(Z, D, W)`."""
    occ_b = np.asarray(occ, dtype=bool)
    out = np.asarray(rgb, dtype=np.uint8).copy()
    if not occ_b.any() or not patterns:
        return out

    pat_set = {str(p).strip().lower() for p in patterns if str(p).strip()}
    if not pat_set:
        return out

    max_dl = max(0.0, float(max_delta_l))
    if max_dl <= 1e-6:
        return out

    skin_b = extract_skin_mask(occ_b)
    protect = (np.asarray(emissive_mask, dtype=np.float32) > 0.15) | (
        np.asarray(team_mask, dtype=np.float32) > 0.15
    )
    active_b = occ_b & skin_b & (~protect)
    zz, yy, xx = np.nonzero(active_b)
    if zz.size == 0:
        return out

    rng = np.random.default_rng(int(seed))
    ox = int(rng.integers(0, 7))
    oy = int(rng.integers(0, 7))
    oz = int(rng.integers(0, 5))
    scale = max_dl / 0.07

    delta_l = np.zeros(zz.size, dtype=np.float32)

    if "panel_seams" in pat_set:
        seam = (((xx + ox) % 6 == 0) ^ ((yy + oy) % 6 == 0)) | ((zz + oz) % 5 == 0)
        delta_l[seam] -= np.float32(0.042 * scale)

    if "rivet_trim" in pat_set:
        rivet = ((xx + ox + 2) % 4 == 0) & ((yy + oy + 2) % 4 == 0) & ((zz + oz) % 3 == 1)
        delta_l[rivet] += np.float32(0.034 * scale)

    if "bayer_weathering" in pat_set:
        bvals = _BAYER_3D_4X4[zz & 3, yy & 3, xx & 3]  # in (0, 1)
        noise = rng.uniform(-0.008, 0.008, size=zz.size).astype(np.float32)
        delta_l += (bvals - np.float32(0.5)) * np.float32(0.046 * scale) + noise * np.float32(scale)

    # Local voxel-space overhang shadow cue (occupied voxel directly above or stepped out above)
    Z_dim = occ_b.shape[0]
    overhang = np.zeros(zz.size, dtype=bool)
    if Z_dim > 1:
        has_above = zz + 1 < Z_dim
        idx_a = np.nonzero(has_above)[0]
        if idx_a.size > 0:
            overhang[idx_a] = occ_b[zz[idx_a] + 1, yy[idx_a], xx[idx_a]]

    if "wood_planks" in pat_set:
        plank_seam = ((zz + oz) % 3 == 0) | (((xx + ox) + ((zz + oz) // 3) * 5) % 9 == 0)
        grain = (((xx + ox + yy + oy) & 3) == 0) & (~plank_seam)
        delta_l[plank_seam] -= np.float32(0.044 * scale)
        delta_l[grain] += np.float32(0.016 * scale)
        delta_l[overhang] -= np.float32(0.018 * scale)

    if "stone_masonry" in pat_set:
        course = (zz + oz) // 3
        mortar_h = (zz + oz) % 3 == 0
        mortar_v = ((xx + ox + yy + oy + (course & 1) * 3) % 6) == 0
        mortar = mortar_h | mortar_v
        delta_l[mortar] -= np.float32(0.046 * scale)
        stone_var = _BAYER_3D_4X4[(course) & 3, ((xx + ox) // 3) & 3, ((yy + oy) // 3) & 3]
        delta_l[~mortar] += (stone_var[~mortar] - np.float32(0.5)) * np.float32(0.036 * scale)
        delta_l[overhang] -= np.float32(0.020 * scale)

    if "roof_tiles" in pat_set:
        shingle_lip = (zz + oz) % 2 == 0
        stagger = ((xx + ox + ((zz + oz) & 1) * 2) % 4) == 0
        delta_l[shingle_lip] += np.float32(0.028 * scale)
        delta_l[~shingle_lip] -= np.float32(0.026 * scale)
        delta_l[stagger] -= np.float32(0.022 * scale)

    if "leaf_clusters" in pat_set:
        # 3D clustered canopy modulation: highlight crown clusters, darken shadowed pockets
        cluster = _BAYER_3D_4X4[(zz + oz) & 3, (yy + oy) & 3, (xx + ox) & 3]
        delta_l += (cluster - np.float32(0.45)) * np.float32(0.056 * scale)
        delta_l[overhang] -= np.float32(0.024 * scale)

    if "cloth_folds" in pat_set:
        fold_phase = np.sin((xx.astype(np.float32) + np.float32(ox)) * np.float32(0.95) + (yy.astype(np.float32) * np.float32(0.55)))
        delta_l += fold_phase * np.float32(0.036 * scale)
        delta_l[overhang] -= np.float32(0.016 * scale)

    if "metal_glints" in pat_set:
        diag = ((xx + ox - zz - oz) % 7) == 0
        edge_hi = (~overhang) & (((xx + ox + yy + oy) % 5) == 0)
        delta_l[diag] += np.float32(0.044 * scale)
        delta_l[edge_hi] += np.float32(0.022 * scale)
        delta_l[overhang] -= np.float32(0.022 * scale)

    # Leave a small margin inside max_dl before uint8 quantization
    safe_cap = np.float32(max_dl * 0.90)
    delta_l = np.clip(delta_l, -safe_cap, safe_cap)

    orig_u8 = out[zz, yy, xx]
    orig_lab = rgb_u8_to_oklab(orig_u8)
    new_lab = orig_lab.copy()
    new_lab[:, 0] = np.clip(orig_lab[:, 0] + delta_l, 0.0, 1.0)
    cand_u8 = oklab_to_rgb_u8(new_lab)

    # Enforce strict post-quantization |ΔL| <= max_delta_l
    actual_dl = np.abs(rgb_u8_to_oklab(cand_u8)[:, 0] - orig_lab[:, 0])
    over = actual_dl > np.float32(max_dl)
    if over.any():
        retry_lab = orig_lab[over].copy()
        retry_lab[:, 0] = np.clip(orig_lab[over, 0] + delta_l[over] * np.float32(0.75), 0.0, 1.0)
        retry_u8 = oklab_to_rgb_u8(retry_lab)
        still_over = np.abs(rgb_u8_to_oklab(retry_u8)[:, 0] - orig_lab[over, 0]) > np.float32(max_dl)
        retry_u8[still_over] = orig_u8[over][still_over]
        cand_u8[over] = retry_u8

    if pal_u8 is not None and pal_lab is not None and pal_u8.shape[0] >= 2:
        # Snap to palette while respecting |ΔL| <= max_delta_l for colors already near palette
        orig_d2 = np.sum((orig_lab[:, None, :] - pal_lab[None, :, :]) ** 2, axis=2)
        orig_nearest = np.argmin(orig_d2, axis=1)
        orig_on_pal = np.min(orig_d2, axis=1) < np.float32(1e-4)

        cand_lab = rgb_u8_to_oklab(cand_u8)
        diff = cand_lab[:, None, :] - pal_lab[None, :, :]
        dist2 = np.sum(diff * diff, axis=2)
        l_ok = np.abs(pal_lab[None, :, 0] - orig_lab[:, None, 0]) <= np.float32(max_dl)
        has_valid = l_ok.any(axis=1)
        masked_d2 = np.where(l_ok, dist2, np.float32(1e9))
        best_constrained = np.argmin(masked_d2, axis=1)
        best_unconstrained = np.argmin(dist2, axis=1)
        pick = np.where(
            orig_on_pal & (~has_valid),
            orig_nearest,
            np.where(has_valid, best_constrained, best_unconstrained),
        )
        cand_u8 = pal_u8[pick]

    out[zz, yy, xx] = cand_u8
    return out


def apply_procedural_surface_pattern(
    part: CompiledCsgPart,
    patterns: tuple[str, ...] | list[str] = ("panel_seams", "rivet_trim", "bayer_weathering"),
    palette_colors: list[str] | np.ndarray | None = None,
    max_delta_l: float = 0.07,
    seed: int = 1,
) -> CompiledCsgPart:
    """Apply deterministic NumPy + `_BAYER_3D_4X4` Oklab surface patterning to `part` in-place.

    Strictly bounds Oklab luminance delta `|ΔL| <= max_delta_l`, optionally locks to `palette_colors`,
    and preserves `occ`, `emissive_mask`, and `team_mask` untouched (`0` geometry edits).
    """
    pat_tuple = tuple(str(p) for p in patterns) if isinstance(patterns, (list, tuple, set)) else (str(patterns),)
    pal_u8: np.ndarray | None = None
    pal_lab: np.ndarray | None = None
    if palette_colors is not None:
        if isinstance(palette_colors, np.ndarray):
            arr = np.asarray(palette_colors, dtype=np.uint8)
            if arr.ndim == 2 and arr.shape[0] >= 2 and arr.shape[1] >= 3:
                pal_u8 = arr[:, :3]
        else:
            parsed = parse_hex_palette(palette_colors)
            if len(parsed) >= 2:
                pal_u8 = np.asarray(
                    [(int(h[1:3], 16), int(h[3:5], 16), int(h[5:7], 16)) for h in parsed],
                    dtype=np.uint8,
                )
        if pal_u8 is not None:
            pal_lab = rgb_u8_to_oklab(pal_u8)

    part.rgb = _apply_surface_pattern_to_frame(
        part.occ,
        part.rgb,
        part.emissive_mask,
        part.team_mask,
        patterns=pat_tuple,
        pal_u8=pal_u8,
        pal_lab=pal_lab,
        max_delta_l=max_delta_l,
        seed=int(seed),
    )
    for fi, ef in enumerate(getattr(part, "extra_frames", ()) or ()):
        ef["rgb"] = _apply_surface_pattern_to_frame(
            ef["occ"],
            ef["rgb"],
            ef["emissive_mask"],
            ef["team_mask"],
            patterns=pat_tuple,
            pal_u8=pal_u8,
            pal_lab=pal_lab,
            max_delta_l=max_delta_l,
            seed=int(seed) + (fi + 1) * 131,
        )
    return part


BODY_PLANS: dict[str, dict[str, Any]] = {
    "biped_trooper": {
        "label": "Biped Trooper",
        "description": "Articulated infantry trooper with smooth_blend torso/limbs, visor, and walk clip.",
        "spec": {
            "schema": "vscsg/2",
            "asset_id": "biped_trooper",
            "canonical_dz": 1.0,
            "default_elev_deg": 42.8,
            "parts": [
                {
                    "id": "body",
                    "parent_id": None,
                    "ops": [
                        {
                            "type": "smooth_blend",
                            "k": 1.4,
                            "children": [
                                {"type": "chamfer_box", "min": [-3.5, -2.2, 7.0], "max": [3.5, 2.2, 12.8], "chamfer_xy": 1.0, "color": "#4f5e40", "material_id": 0},
                                {"type": "sphere", "center": [0.0, 0.0, 14.5], "radius": 2.3, "color": "#657851", "material_id": 1},
                                {"type": "capsule", "p0": [1.8, 0.0, 7.5], "p1": [2.0, 0.0, 0.8], "radius": 1.35, "mirror_x": True, "bone": "leg", "bone_pivot": [1.8, 0.0, 7.5], "color": "#3b4731", "material_id": 0},
                                {"type": "capsule", "p0": [3.6, 0.0, 12.0], "p1": [3.8, 1.5, 8.2], "radius": 1.1, "mirror_x": True, "bone": "arm", "bone_pivot": [3.6, 0.0, 12.0], "color": "#4f5e40", "material_id": 0},
                            ],
                        },
                        {"type": "box", "min": [-1.5, 1.4, 14.0], "max": [1.5, 2.5, 15.1], "color": "#38e8ff", "emissive": 0.9, "material_id": 15},
                        {"type": "box", "min": [-1.6, 1.5, 9.2], "max": [1.6, 2.6, 11.4], "color": "#3b82f6", "team": 0.9, "material_id": 1},
                        {"type": "box", "min": [2.8, 1.2, 8.4], "max": [4.2, 6.4, 9.7], "bone": "arm_r", "bone_pivot": [3.6, 0.0, 12.0], "color": "#2f3842", "material_id": 12},
                    ],
                }
            ],
            "sockets": [
                {"id": "muzzle_0", "parent_id": "body", "kind": "muzzle", "local_offset_px": [3.5, 6.6], "local_z_px": 9.0, "yaw_deg": 0.0, "fire_group": "rifle"}
            ],
            "clips": [
                {
                    "id": "walk",
                    "part_id": "body",
                    "fps": 8.0,
                    "loop": True,
                    "shadow_stride": 2,
                    "frames": [
                        {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}, "arm_l": {"rot_x": 0.0}, "arm_r": {"rot_x": 0.0}}},
                        {"hip_bob_z": 0.6, "bones": {"leg_l": {"rot_x": 26.0}, "leg_r": {"rot_x": -26.0}, "arm_l": {"rot_x": -18.0}, "arm_r": {"rot_x": 12.0}}},
                        {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": -26.0}, "leg_r": {"rot_x": 26.0}, "arm_l": {"rot_x": 18.0}, "arm_r": {"rot_x": -12.0}}},
                    ],
                }
            ],
        },
    },
    "quadruped_mech": {
        "label": "Quadruped Mech",
        "description": "Four-legged walker chassis with roof-locked sweeping torso and recoiling cannon.",
        "spec": {
            "schema": "vscsg/2",
            "asset_id": "quadruped_mech",
            "canonical_dz": 1.0,
            "default_elev_deg": 42.8,
            "parts": [
                {
                    "id": "legs",
                    "parent_id": None,
                    "ops": [
                        {"type": "chamfer_box", "min": [-4.5, -5.5, 6.5], "max": [4.5, 5.5, 10.5], "chamfer_xy": 1.5, "color": "#46586b", "material_id": 1},
                        {"type": "capsule", "p0": [4.0, 4.0, 8.2], "p1": [6.2, 5.2, 1.0], "radius": 1.5, "mirror_x": True, "bone": "leg_f", "bone_pivot": [4.0, 4.0, 8.2], "color": "#324050", "material_id": 12},
                        {"type": "capsule", "p0": [4.0, -4.0, 8.2], "p1": [6.2, -5.2, 1.0], "radius": 1.5, "mirror_x": True, "bone": "leg_b", "bone_pivot": [4.0, -4.0, 8.2], "color": "#324050", "material_id": 12},
                    ],
                },
                {
                    "id": "torso",
                    "parent_id": "legs",
                    "attach_mode": "roof_locked",
                    "attach_xyz": [0.0, 0.0, 10.5],
                    "motion": {"mode": "sweep", "axis": "z", "sweep_deg": 45.0, "speed_deg_s": 30.0},
                    "ops": [
                        {"type": "chamfer_box", "min": [-5.0, -5.0, 0.0], "max": [5.0, 5.0, 6.8], "chamfer_xy": 1.5, "color": "#5d7287", "material_id": 1},
                        {"type": "box", "min": [-2.2, 3.8, 2.8], "max": [2.2, 5.2, 5.0], "color": "#38e8ff", "emissive": 0.9, "material_id": 15},
                        {"type": "box", "min": [-5.2, -2.5, 2.2], "max": [-4.2, 2.5, 4.4], "mirror_x": True, "color": "#3b82f6", "team": 0.9, "material_id": 1},
                    ],
                },
                {
                    "id": "gun",
                    "parent_id": "torso",
                    "attach_xyz": [5.5, 1.0, 3.6],
                    "recoil": {"enabled": True, "distance_px": 2.0, "duration_ms": 160, "fire_mode": "simultaneous", "rpm": 120},
                    "ops": [
                        {"type": "box", "min": [-1.4, -2.0, -1.4], "max": [1.4, 2.0, 1.4], "color": "#324050", "material_id": 12},
                        {"type": "tube", "p0": [0.0, 2.0, 0.0], "p1": [0.0, 8.5, 0.0], "radius": 0.9, "color": "#222c38", "material_id": 12},
                    ],
                },
            ],
            "sockets": [
                {"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0.0, 9.0], "local_z_px": 0.0, "yaw_deg": 0.0, "fire_group": "main"}
            ],
            "clips": [
                {
                    "id": "walk",
                    "part_id": "legs",
                    "fps": 8.0,
                    "loop": True,
                    "shadow_stride": 2,
                    "frames": [
                        {"hip_bob_z": 0.0, "bones": {"leg_f_l": {"rot_x": 0.0}, "leg_f_r": {"rot_x": 0.0}, "leg_b_l": {"rot_x": 0.0}, "leg_b_r": {"rot_x": 0.0}}},
                        {"hip_bob_z": 1.0, "bones": {"leg_f_l": {"rot_x": 20.0}, "leg_f_r": {"rot_x": -20.0}, "leg_b_l": {"rot_x": -20.0}, "leg_b_r": {"rot_x": 20.0}}},
                        {"hip_bob_z": 0.0, "bones": {"leg_f_l": {"rot_x": -20.0}, "leg_f_r": {"rot_x": 20.0}, "leg_b_l": {"rot_x": 20.0}, "leg_b_r": {"rot_x": -20.0}}},
                    ],
                }
            ],
        },
    },
    "tracked_hull": {
        "label": "Tracked Hull",
        "description": "Heavy tracked armored hull with sloped glacis, roof-locked turret, and main cannon.",
        "spec": {
            "schema": "vscsg/2",
            "asset_id": "tracked_hull",
            "canonical_dz": 1.0,
            "default_elev_deg": 42.8,
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "ops": [
                        {"type": "chamfer_box", "min": [-7.5, -11.5, 2.0], "max": [7.5, 10.5, 8.2], "chamfer_xy": 1.5, "color": "#4f5e40", "material_id": 0},
                        {"type": "wedge", "min": [-7.0, 9.5, 2.0], "max": [7.0, 14.0, 8.0], "slope_axis": "+y", "color": "#4f5e40", "material_id": 0},
                        {"type": "box", "min": [6.8, -12.5, 0.0], "max": [10.2, 12.5, 5.2], "mirror_x": True, "color": "#1f2937", "material_id": 5},
                        {"type": "box", "min": [4.5, 11.5, 4.8], "max": [6.5, 13.0, 6.0], "mirror_x": True, "color": "#ffe89e", "emissive": 0.95, "material_id": 15},
                        {"type": "box", "min": [-6.2, -9.0, 7.4], "max": [6.2, -5.0, 8.6], "color": "#3b82f6", "team": 1.0, "material_id": 1},
                    ],
                },
                {
                    "id": "turret",
                    "parent_id": "hull",
                    "attach_mode": "roof_locked",
                    "attach_xyz": [0.0, -1.5, 8.2],
                    "motion": {"mode": "sweep", "axis": "z", "sweep_deg": 75.0, "speed_deg_s": 36.0},
                    "ops": [
                        {"type": "chamfer_box", "min": [-5.2, -6.0, 0.0], "max": [5.2, 5.2, 5.2], "chamfer_xy": 1.8, "color": "#657851", "material_id": 0},
                        {"type": "cylinder", "center": [2.0, -2.2, 5.0], "radius": 1.7, "height": 1.6, "axis": "z", "color": "#3b4731", "material_id": 1},
                    ],
                },
                {
                    "id": "gun",
                    "parent_id": "turret",
                    "attach_xyz": [0.0, 4.8, 2.6],
                    "recoil": {"enabled": True, "distance_px": 3.0, "duration_ms": 180, "fire_mode": "simultaneous", "rpm": 60},
                    "ops": [
                        {"type": "box", "min": [-1.8, -1.4, -1.4], "max": [1.8, 1.4, 1.4], "color": "#3b4731", "material_id": 12},
                        {"type": "tube", "p0": [0.0, 1.2, 0.0], "p1": [0.0, 11.5, 0.0], "radius": 1.0, "color": "#2f3842", "material_id": 12},
                    ],
                },
            ],
            "sockets": [
                {"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0.0, 12.0], "local_z_px": 0.0, "yaw_deg": 0.0, "fire_group": "main"}
            ],
        },
    },
    "vtol_craft": {
        "label": "VTOL Craft",
        "description": "Elevated VTOL airframe with twin spinning tilt-rotors, glass canopy, and thruster glow.",
        "spec": {
            "schema": "vscsg/2",
            "asset_id": "vtol_craft",
            "canonical_dz": 1.0,
            "default_elev_deg": 42.8,
            "parts": [
                {
                    "id": "fuselage",
                    "parent_id": None,
                    "caster_layer_default": 1,
                    "ops": [
                        {"type": "chamfer_box", "min": [-4.2, -9.5, 0.0], "max": [4.2, 7.5, 5.8], "chamfer_xy": 1.4, "color": "#5d7287", "material_id": 1},
                        {"type": "wedge", "min": [-3.8, 7.0, 0.4], "max": [3.8, 13.0, 5.2], "slope_axis": "+y", "color": "#5d7287", "material_id": 1},
                        {"type": "ellipsoid", "center": [0.0, 3.8, 5.0], "radius": [2.6, 4.2, 2.0], "color": "#38bdf8", "material_id": 4},
                        {"type": "box", "min": [3.8, -3.0, 2.2], "max": [11.5, 2.2, 4.2], "mirror_x": True, "color": "#46586b", "material_id": 1},
                        {"type": "box", "min": [9.5, -4.5, 1.2], "max": [13.0, 3.2, 5.2], "mirror_x": True, "color": "#324050", "material_id": 12},
                        {"type": "box", "min": [4.8, -2.2, 3.6], "max": [9.0, 1.4, 4.6], "mirror_x": True, "color": "#3b82f6", "team": 0.9, "material_id": 1},
                        {"type": "box", "min": [10.4, -5.0, 2.2], "max": [12.2, -3.8, 4.2], "mirror_x": True, "color": "#ff8c38", "emissive": 0.95, "material_id": 15},
                    ],
                },
                {
                    "id": "rotor_l",
                    "parent_id": "fuselage",
                    "caster_layer_default": 1,
                    "attach_xyz": [-11.2, -0.5, 5.2],
                    "motion": {"mode": "spin", "axis": "z", "direction": 1, "speed_deg_s": 720.0},
                    "ops": [
                        {"type": "cylinder", "center": [0.0, 0.0, 0.0], "radius": 1.3, "height": 1.4, "axis": "z", "color": "#222c38", "material_id": 12},
                        {"type": "box", "min": [-5.2, -0.7, 0.4], "max": [5.2, 0.7, 1.2], "color": "#9bb1c4", "material_id": 2},
                        {"type": "box", "min": [-0.7, -5.2, 0.4], "max": [0.7, 5.2, 1.2], "color": "#9bb1c4", "material_id": 2},
                    ],
                },
                {
                    "id": "rotor_r",
                    "parent_id": "fuselage",
                    "caster_layer_default": 1,
                    "attach_xyz": [11.2, -0.5, 5.2],
                    "motion": {"mode": "spin", "axis": "z", "direction": -1, "speed_deg_s": 720.0},
                    "ops": [
                        {"type": "cylinder", "center": [0.0, 0.0, 0.0], "radius": 1.3, "height": 1.4, "axis": "z", "color": "#222c38", "material_id": 12},
                        {"type": "box", "min": [-5.2, -0.7, 0.4], "max": [5.2, 0.7, 1.2], "color": "#9bb1c4", "material_id": 2},
                        {"type": "box", "min": [-0.7, -5.2, 0.4], "max": [0.7, 5.2, 1.2], "color": "#9bb1c4", "material_id": 2},
                    ],
                },
            ],
            "sockets": [
                {"id": "exhaust_l", "parent_id": "fuselage", "kind": "exhaust", "local_offset_px": [-11.2, -5.2], "local_z_px": 3.2, "yaw_deg": 180.0},
                {"id": "exhaust_r", "parent_id": "fuselage", "kind": "exhaust", "local_offset_px": [11.2, -5.2], "local_z_px": 3.2, "yaw_deg": 180.0},
            ],
        },
    },
    "turret_bunker": {
        "label": "Turret Bunker",
        "description": "Fortified concrete bunker base with roof-locked sweeping turret and twin cannons.",
        "spec": {
            "schema": "vscsg/2",
            "asset_id": "turret_bunker",
            "canonical_dz": 1.0,
            "default_elev_deg": 42.8,
            "parts": [
                {
                    "id": "bunker",
                    "parent_id": None,
                    "ops": [
                        {"type": "chamfer_box", "min": [-9.0, -9.0, 0.0], "max": [9.0, 9.0, 6.2], "chamfer_xy": 2.5, "color": "#6b7280", "material_id": 6},
                        {"type": "chamfer_box", "min": [-7.2, -7.2, 5.8], "max": [7.2, 7.2, 9.2], "chamfer_xy": 2.0, "color": "#9ca3af", "material_id": 6},
                        {"type": "box", "min": [-3.8, 6.8, 4.2], "max": [3.8, 9.2, 5.6], "color": "#38e8ff", "emissive": 0.85, "material_id": 15},
                        {"type": "box", "min": [-4.5, -9.2, 2.0], "max": [4.5, -8.0, 4.8], "color": "#3b82f6", "team": 0.95, "material_id": 1},
                    ],
                },
                {
                    "id": "turret",
                    "parent_id": "bunker",
                    "attach_mode": "roof_locked",
                    "attach_xyz": [0.0, 0.0, 9.2],
                    "motion": {"mode": "sweep", "axis": "z", "sweep_deg": 90.0, "speed_deg_s": 40.0},
                    "ops": [
                        {"type": "cylinder", "center": [0.0, 0.0, 0.0], "radius": 4.6, "height": 4.4, "axis": "z", "color": "#475569", "material_id": 12},
                        {"type": "box", "min": [1.8, -1.4, 4.0], "max": [3.6, 1.4, 5.6], "color": "#38e8ff", "emissive": 0.8, "material_id": 15},
                    ],
                },
                {
                    "id": "gun",
                    "parent_id": "turret",
                    "attach_xyz": [0.0, 4.0, 2.2],
                    "recoil": {"enabled": True, "distance_px": 2.5, "duration_ms": 150, "fire_mode": "alternate", "rpm": 120},
                    "ops": [
                        {"type": "box", "min": [-2.2, -1.2, -1.2], "max": [2.2, 1.6, 1.2], "color": "#324050", "material_id": 12},
                        {"type": "tube", "p0": [-1.4, 0.0, 0.0], "p1": [-1.4, 8.2, 0.0], "radius": 0.85, "color": "#1f2937", "material_id": 12},
                        {"type": "tube", "p0": [1.4, 0.0, 0.0], "p1": [1.4, 8.2, 0.0], "radius": 0.85, "color": "#1f2937", "material_id": 12},
                    ],
                },
            ],
            "sockets": [
                {"id": "muzzle_0", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [0.0, 8.5], "local_z_px": 0.0, "yaw_deg": 0.0, "fire_group": "main"}
            ],
        },
    },
}


def _scale_op_in_place(op: dict[str, Any], s: float) -> None:
    """Scale CSG op geometry proportionally by scalar `s`."""
    for key in ("min", "max", "center", "p0", "p1", "bone_pivot"):
        if key in op and isinstance(op[key], (list, tuple)) and len(op[key]) >= 3:
            op[key] = [round(float(v) * s, 3) for v in op[key][:3]]
    if "radius" in op:
        rad = op["radius"]
        if isinstance(rad, (list, tuple)):
            op["radius"] = [round(float(v) * s, 3) for v in rad]
        elif rad is not None and not isinstance(rad, bool):
            op["radius"] = round(float(rad) * s, 3)
    if "radii" in op and isinstance(op["radii"], (list, tuple)):
        op["radii"] = [round(float(v) * s, 3) for v in op["radii"]]
    if "profile" in op and isinstance(op["profile"], list):
        op["profile"] = [
            [round(float(pt[0]) * s, 3), round(float(pt[1]) * s, 3)]
            for pt in op["profile"]
            if isinstance(pt, (list, tuple)) and len(pt) >= 2
        ]
    if "points" in op and isinstance(op["points"], list):
        op["points"] = [
            [round(float(v) * s, 3) for v in pt[:3]]
            for pt in op["points"]
            if isinstance(pt, (list, tuple)) and len(pt) >= 3
        ]
    if "shell" in op and op["shell"] is not None:
        sh = op["shell"]
        if isinstance(sh, dict) and "thickness" in sh and not isinstance(sh["thickness"], bool):
            sh["thickness"] = round(float(sh["thickness"]) * s, 3)
        elif not isinstance(sh, (bool, dict)):
            op["shell"] = round(float(sh) * s, 3)
    for skey in ("height", "k", "thickness", "groove_depth"):
        if skey in op and op[skey] is not None and not isinstance(op[skey], bool):
            op[skey] = round(float(op[skey]) * s, 3)
    for ckey in ("chamfer_xy", "chamfer_z", "chamfer_z_bottom"):
        if ckey in op:
            op[ckey] = round(float(op[ckey]) * s, 3)
    for ch in op.get("children") or []:
        if isinstance(ch, dict):
            _scale_op_in_place(ch, s)


def build_csg_from_body_plan(plan_name: str, overrides: dict[str, Any] | None = None) -> dict[str, Any]:
    """Build a validated `vscsg/2` spec from a proportional `BODY_PLANS` template + optional overrides."""
    key = str(plan_name or "").strip().lower()
    if key not in BODY_PLANS:
        raise ValueError(f"Unknown body plan '{plan_name}'. Valid plans: {sorted(BODY_PLANS.keys())}")

    spec = copy.deepcopy(BODY_PLANS[key]["spec"])
    ov = overrides if isinstance(overrides, dict) else {}

    if ov.get("asset_id"):
        spec["asset_id"] = str(ov["asset_id"]).strip()
    if "canonical_dz" in ov:
        spec["canonical_dz"] = max(0.25, float(ov["canonical_dz"]))
    if "default_elev_deg" in ov:
        spec["default_elev_deg"] = float(ov["default_elev_deg"])

    pal = ov.get("palette")
    if isinstance(pal, str) and pal.strip():
        pal_entry = get_all_palettes().get(pal.strip())
        if pal_entry and pal_entry.get("colors"):
            spec["palette"] = list(pal_entry["colors"])
        else:
            parsed = parse_hex_palette(pal)
            if parsed:
                spec["palette"] = parsed
    elif isinstance(pal, (list, tuple)):
        parsed = parse_hex_palette(pal)
        if parsed:
            spec["palette"] = parsed

    scale = float(ov.get("scale", 1.0)) if ov.get("scale") is not None else 1.0
    if abs(scale - 1.0) > 1e-4 and scale > 0.25:
        for p in spec.get("parts") or []:
            if "attach_xyz" in p:
                p["attach_xyz"] = [round(float(v) * scale, 3) for v in p["attach_xyz"][:3]]
            for op in p.get("ops") or []:
                _scale_op_in_place(op, scale)
        for sock in spec.get("sockets") or []:
            if "local_offset_px" in sock:
                sock["local_offset_px"] = [round(float(v) * scale, 3) for v in sock["local_offset_px"][:2]]
            if "local_z_px" in sock:
                sock["local_z_px"] = round(float(sock["local_z_px"]) * scale, 3)
        for clip in spec.get("clips") or []:
            for fr in clip.get("frames") or []:
                if "hip_bob_z" in fr:
                    fr["hip_bob_z"] = round(float(fr["hip_bob_z"]) * scale, 3)

    primary_col = ov.get("primary_color")
    secondary_col = ov.get("secondary_color")
    emissive_col = ov.get("emissive_color")
    if primary_col or secondary_col or emissive_col:
        def _recolor_op(op: dict[str, Any]) -> None:
            if float(op.get("emissive", 0.0)) > 0.2 and emissive_col:
                op["color"] = str(emissive_col)
            elif float(op.get("team", 0.0)) <= 0.2:
                if int(op.get("material_id", 0) or 0) in (12, 5, 2) and secondary_col:
                    op["color"] = str(secondary_col)
                elif primary_col and "color" in op:
                    op["color"] = str(primary_col)
            for ch in op.get("children") or []:
                if isinstance(ch, dict):
                    _recolor_op(ch)

        for p in spec.get("parts") or []:
            for op in p.get("ops") or []:
                _recolor_op(op)

    if "surface_patterns" in ov:
        spec["surface_patterns"] = ov["surface_patterns"]
    elif "patterns" in ov:
        spec["surface_patterns"] = ov["patterns"]
    if "surface_pattern_seed" in ov:
        spec["surface_pattern_seed"] = int(ov["surface_pattern_seed"])
    if "surface_pattern_max_delta_l" in ov:
        spec["surface_pattern_max_delta_l"] = float(ov["surface_pattern_max_delta_l"])

    return spec
