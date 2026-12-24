"""Hierarchical Procedural Voxel CSG DSL (`vscsg/1`) with dynamic bounds, 8 mechanical primitives,
self-repairing `csg_validate()`, `roof_locked` attachment, and direct `.vsvox` encoding.

Pure Python + NumPy (zero heavy ML / 3D dependencies).
"""

from __future__ import annotations

import copy
import math
from dataclasses import dataclass, field
from typing import Any

import numpy as np

from .kitbash import KITBASH_MACRO_TYPES, expand_kitbash_macros
from .maps import compute_sdf_normals, compute_voxel_ao
from .materials import classify_material_ids
from .palette import parse_hex_palette, snap_rgb_pts_oklab
from .vsvox import VsvoxFrameData, VsvoxPartData, encode_vsvox

CSG_SCHEMA = "vscsg/1"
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
    }
)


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


def csg_validate(spec: dict[str, Any]) -> dict[str, Any]:
    """Self-repairing schema validator for `vscsg/1` specs.

    Catches common VLM authoring mistakes (`min >= max`, cyclic `parent_id`, non-positive radius,
    empty part ops, missing `socket.parent_id`, out-of-range material/team/emissive) BEFORE
    compilation and returns actionable diagnostics for `diff_audit.json`.
    """
    errors: list[str] = []
    warnings: list[str] = []

    if not isinstance(spec, dict):
        return {"ok": False, "errors": ["CSG spec root must be a JSON object."], "warnings": []}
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
        if pid in seen_ids:
            errors.append(f"Duplicate part id '{pid}'.")
        seen_ids.add(pid)
        par = p.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        parent_map[pid] = par_s
        if par_s is None:
            root_count += 1

        att_mode = str(p.get("attach_mode", "free")).strip().lower()
        if att_mode not in ("free", "roof_locked"):
            warnings.append(f"Part '{pid}' has unknown attach_mode '{att_mode}'; expected 'free' or 'roof_locked'.")

        ops = p.get("ops")
        if not isinstance(ops, list) or len(ops) == 0:
            errors.append(f"Part '{pid}' must contain a non-empty 'ops' array.")
            continue

        add_ops = 0
        for oi, op in enumerate(ops):
            if not isinstance(op, dict):
                errors.append(f"Part '{pid}' ops[{oi}] must be an object.")
                continue
            otype = str(op.get("type", "")).strip().lower()
            if otype not in VALID_OP_TYPES:
                errors.append(
                    f"Part '{pid}' ops[{oi}] invalid type '{otype}'. Valid types: {sorted(VALID_OP_TYPES)}"
                )
                continue
            mode = str(op.get("mode", "add")).strip().lower()
            if mode not in ("add", "subtract"):
                errors.append(f"Part '{pid}' ops[{oi}] invalid mode '{mode}' (expected 'add' or 'subtract').")
            if mode == "add":
                add_ops += 1

            if otype in ("box", "chamfer_box", "wedge"):
                if "min" not in op or "max" not in op:
                    errors.append(f"Part '{pid}' ops[{oi}] ({otype}) requires 'min' and 'max' [x,y,z].")
                else:
                    mn = _vec3_f(op["min"])
                    mx = _vec3_f(op["max"])
                    for ax, an in enumerate(("x", "y", "z")):
                        if mn[ax] >= mx[ax]:
                            errors.append(
                                f"Part '{pid}' ops[{oi}] ({otype}) has min.{an}={mn[ax]} >= max.{an}={mx[ax]}; fix so min < max."
                            )
            elif otype == "cylinder":
                r = float(op.get("radius", 0.0))
                h = float(op.get("height", 0.0))
                if r <= 0.0:
                    errors.append(f"Part '{pid}' ops[{oi}] (cylinder) requires radius > 0 (got {r}).")
                if h <= 0.0:
                    errors.append(f"Part '{pid}' ops[{oi}] (cylinder) requires height > 0 (got {h}).")
                ax = str(op.get("axis", "z")).lower()
                if ax not in ("x", "y", "z"):
                    errors.append(f"Part '{pid}' ops[{oi}] (cylinder) invalid axis '{ax}'.")
            elif otype in ("tube", "capsule"):
                if "p0" not in op or "p1" not in op:
                    errors.append(f"Part '{pid}' ops[{oi}] ({otype}) requires 'p0' and 'p1' [x,y,z].")
                r = float(op.get("radius", 0.0))
                if r <= 0.0:
                    errors.append(f"Part '{pid}' ops[{oi}] ({otype}) requires radius > 0 (got {r}).")
            elif otype == "polygon_extrude":
                pts = op.get("points_2d")
                if not isinstance(pts, list) or len(pts) < 3:
                    errors.append(f"Part '{pid}' ops[{oi}] (polygon_extrude) requires 'points_2d' with >= 3 vertices.")
                t0 = float(op.get("t0", 0.0))
                t1 = float(op.get("t1", 0.0))
                if t0 >= t1:
                    errors.append(f"Part '{pid}' ops[{oi}] (polygon_extrude) requires t0 < t1 (got {t0} >= {t1}).")
                ax = str(op.get("axis", "x")).lower()
                if ax not in ("x", "y", "z"):
                    errors.append(f"Part '{pid}' ops[{oi}] (polygon_extrude) invalid axis '{ax}'.")
            elif otype in ("sphere", "ellipsoid"):
                rad = op.get("radius", 0.0)
                if isinstance(rad, (list, tuple)):
                    if len(rad) < 3 or any(float(v) <= 0.0 for v in rad[:3]):
                        errors.append(f"Part '{pid}' ops[{oi}] ({otype}) requires 3 positive radii.")
                elif float(rad) <= 0.0:
                    errors.append(f"Part '{pid}' ops[{oi}] ({otype}) requires radius > 0.")
            elif otype == "voxel_list":
                vxs = op.get("voxels")
                if not isinstance(vxs, list) or len(vxs) == 0:
                    errors.append(f"Part '{pid}' ops[{oi}] (voxel_list) requires non-empty 'voxels' list.")

            if "team" in op and not (0.0 <= float(op["team"]) <= 1.0):
                warnings.append(f"Part '{pid}' ops[{oi}] team={op['team']} outside [0, 1]; will clamp.")
            if "emissive" in op and not (0.0 <= float(op["emissive"]) <= 1.0):
                warnings.append(f"Part '{pid}' ops[{oi}] emissive={op['emissive']} outside [0, 1]; will clamp.")
            if "material_id" in op and op["material_id"] is not None:
                mid = int(op["material_id"])
                if mid < 0 or mid > 15:
                    errors.append(f"Part '{pid}' ops[{oi}] material_id={mid} out of [0..15].")

        if add_ops == 0:
            errors.append(f"Part '{pid}' has no 'add' operations (would compile empty).")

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

    return {"ok": len(errors) == 0, "errors": errors, "warnings": warnings}


def _op_bounds_local(op: dict[str, Any], mirror_x: bool) -> tuple[float, float, float, float, float, float]:
    otype = str(op.get("type", "")).lower()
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
    elif otype == "voxel_list":
        arr = np.asarray(op["voxels"], dtype=np.float64)
        x0, y0, z0 = float(arr[:, 0].min()), float(arr[:, 1].min()), float(arr[:, 2].min())
        x1, y1, z1 = float(arr[:, 0].max()) + 1.0, float(arr[:, 1].max()) + 1.0, float(arr[:, 2].max()) + 1.0
    else:
        return (0.0, 1.0, 0.0, 1.0, 0.0, 1.0)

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


def compile_csg_part(
    part_spec: dict[str, Any],
    parent_idx: int = -1,
    ground_to_z0: bool = False,
    drop_floating: bool = False,
    check_floating: bool = True,
) -> CompiledCsgPart:
    """Compile a single `vscsg/1` part dict into a tightly bounded dynamic local `(Z, D, W)` grid."""
    pid = str(part_spec["id"])
    par = part_spec.get("parent_id")
    par_s = str(par).strip() if par not in (None, "") else None
    part_mirror = bool(part_spec.get("mirror_x", True))
    ops = list(part_spec.get("ops") or [])

    # 1. Dynamic tight integer bounds across all 'add' ops (never clips when fitting expands dims!)
    bx0, by0, bz0 = 1e9, 1e9, 1e9
    bx1, by1, bz1 = -1e9, -1e9, -1e9
    for op in ops:
        if str(op.get("mode", "add")).lower() != "add":
            continue
        op_mir = bool(op.get("mirror_x", False))
        x0, x1, y0, y1, z0, z1 = _op_bounds_local(op, op_mir)
        bx0 = min(bx0, x0)
        bx1 = max(bx1, x1)
        by0 = min(by0, y0)
        by1 = max(by1, y1)
        bz0 = min(bz0, z0)
        bz1 = max(bz1, z1)

    if bx1 <= bx0:
        bx0, bx1, by0, by1, bz0, bz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0

    ix0 = int(math.floor(bx0))
    ix1 = int(math.ceil(bx1))
    iy0 = int(math.floor(by0))
    iy1 = int(math.ceil(by1))
    iz0 = int(math.floor(bz0))
    iz1 = int(math.ceil(bz1))

    W = max(1, ix1 - ix0)
    D = max(1, iy1 - iy0)
    Z = max(1, iz1 - iz0)

    xs = np.arange(W, dtype=np.float32) + np.float32(ix0 + 0.5)
    ys = np.arange(D, dtype=np.float32) + np.float32(iy0 + 0.5)
    zs = np.arange(Z, dtype=np.float32) + np.float32(iz0 + 0.5)

    occ = np.zeros((Z, D, W), dtype=bool)
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
    tag_names: list[str] = []
    tag_to_id: dict[str, int] = {}
    team = np.zeros((Z, D, W), dtype=np.float32)
    emissive = np.zeros((Z, D, W), dtype=np.float32)
    mat_ids = np.full((Z, D, W), -1, dtype=np.int16)

    for oi, op in enumerate(ops):
        mode = str(op.get("mode", "add")).lower()
        op_mir = bool(op.get("mirror_x", False))
        m = _eval_op_mask(op, xs, ys, zs, mirror_flip=False)
        if op_mir:
            m |= _eval_op_mask(op, xs, ys, zs, mirror_flip=True)
        if not m.any():
            continue
        if mode == "subtract":
            occ[m] = False
            tag_ids[m] = -1
            team[m] = 0.0
            emissive[m] = 0.0
            mat_ids[m] = -1
        else:
            col = _parse_color_u8(op.get("color"))
            tname = str(op.get("color_tag") or f"{pid}:#{col[0]:02x}{col[1]:02x}{col[2]:02x}")
            tid = tag_to_id.get(tname)
            if tid is None:
                tid = len(tag_names)
                tag_to_id[tname] = tid
                tag_names.append(tname)
            occ[m] = True
            rgb[m] = col
            tag_ids[m] = tid
            team[m] = float(max(0.0, min(1.0, float(op.get("team", 0.0)))))
            emissive[m] = float(max(0.0, min(1.0, float(op.get("emissive", 0.0)))))
            if op.get("material_id") is not None:
                mat_ids[m] = int(max(0, min(15, int(op["material_id"]))))
            else:
                mat_ids[m] = -1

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
                team[~keep] = 0.0
                emissive[~keep] = 0.0
                mat_ids[~keep] = -1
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
        team = np.ascontiguousarray(team[cz0:cz1, cy0:cy1, cx0:cx1])
        emissive = np.ascontiguousarray(emissive[cz0:cz1, cy0:cy1, cx0:cx1])
        mat_ids = np.ascontiguousarray(mat_ids[cz0:cz1, cy0:cy1, cx0:cx1])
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


def _expand_ops_side_split(ops: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Expand `mirror_x: true` ops into independent `<bone>_l` and `<bone>_r` ops BEFORE kinematic transforms
    so left/right limbs swing cleanly in anti-phase (`±28 deg`) without Bunny-Hop!
    """
    out: list[dict[str, Any]] = []
    for op in ops:
        base_bone = str(op.get("bone", op.get("tag", "")) or "").strip()
        if bool(op.get("mirror_x", False)):
            op_l = copy.deepcopy(op)
            op_l["mirror_x"] = False
            op_l["_side_mirror_flip"] = False
            if base_bone and not (base_bone.endswith("_l") or base_bone.endswith("_r")):
                op_l["bone"] = f"{base_bone}_l"
            op_r = copy.deepcopy(op)
            op_r["mirror_x"] = False
            op_r["_side_mirror_flip"] = True
            if base_bone and not (base_bone.endswith("_l") or base_bone.endswith("_r")):
                op_r["bone"] = f"{base_bone}_r"
            if "bone_pivot" in op_r and isinstance(op_r["bone_pivot"], (list, tuple)) and len(op_r["bone_pivot"]) >= 3:
                bp = op_r["bone_pivot"]
                op_r["bone_pivot"] = [-float(bp[0]), float(bp[1]), float(bp[2])]
            out.append(op_l)
            out.append(op_r)
        else:
            op_c = copy.deepcopy(op)
            op_c["_side_mirror_flip"] = False
            if base_bone:
                op_c["bone"] = base_bone
            out.append(op_c)
    return out


def _resolve_bone_xform(
    bone_name: str,
    op: dict[str, Any],
    frame_bones: dict[str, Any],
    root_bob_xyz: tuple[float, float, float],
) -> tuple[np.ndarray, np.ndarray, np.ndarray, bool]:
    """Return `(R, pivot, translate, is_rotated)` for one op at one animation keyframe."""
    spec = frame_bones.get(bone_name) if (bone_name and isinstance(frame_bones, dict)) else None
    if not isinstance(spec, dict):
        t = np.asarray(root_bob_xyz, dtype=np.float32)
        return np.eye(3, dtype=np.float32), np.zeros(3, dtype=np.float32), t, False

    rx = float(spec.get("rot_x", 0.0))
    ry = float(spec.get("rot_y", 0.0))
    rz = float(spec.get("rot_z", 0.0))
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
        [tr[0] + root_bob_xyz[0], tr[1] + root_bob_xyz[1], tr[2] + root_bob_xyz[2]],
        dtype=np.float32,
    )
    return R, piv, t_tot, is_rot


def _transformed_op_bounds_8corners(
    op: dict[str, Any],
    R: np.ndarray,
    piv: np.ndarray,
    trans: np.ndarray,
) -> tuple[float, float, float, float, float, float]:
    """Transform all 8 AABB corners of an expanded op so rotated limbs / prone `die` NEVER clip!"""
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
        for op in expanded_ops:
            if str(op.get("mode", "add")).lower() != "add":
                continue
            bname = str(op.get("bone", "") or "")
            R, piv, trans, _ = _resolve_bone_xform(bname, op, fbones, bob)
            x0, x1, y0, y1, z0, z1 = _transformed_op_bounds_8corners(op, R, piv, trans)
            bx0 = min(bx0, x0); bx1 = max(bx1, x1)
            by0 = min(by0, y0); by1 = max(by1, y1)
            bz0 = min(bz0, z0); bz1 = max(bz1, z1)
            if fi == 0:
                f0_bz0 = min(f0_bz0, z0)

    if bx1 <= bx0:
        bx0, bx1, by0, by1, bz0, bz1 = -1.0, 1.0, -1.0, 1.0, 0.0, 1.0
        f0_bz0 = 0.0

    ix0 = int(math.floor(bx0))
    ix1 = int(math.ceil(bx1))
    iy0 = int(math.floor(by0))
    iy1 = int(math.ceil(by1))
    iz0 = int(math.floor(bz0))
    iz1 = int(math.ceil(bz1))
    W, D, Z = max(1, ix1 - ix0), max(1, iy1 - iy0), max(1, iz1 - iz0)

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
    floating_f0 = 0

    for fi, fd in enumerate(frame_defs):
        fbones = fd.get("bones") or {}
        bob = fd.get("bob_xyz", (0.0, 0.0, 0.0))
        occ = np.zeros((Z, D, W), dtype=bool)
        rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
        tag_ids = np.full((Z, D, W), -1, dtype=np.int16)
        tag_names: list[str] = []
        tag_to_id: dict[str, int] = {}
        team = np.zeros((Z, D, W), dtype=np.float32)
        emissive = np.zeros((Z, D, W), dtype=np.float32)
        mat_ids = np.full((Z, D, W), -1, dtype=np.int16)

        for op in expanded_ops:
            mode = str(op.get("mode", "add")).lower()
            bname = str(op.get("bone", "") or "")
            R, piv, trans, is_rot = _resolve_bone_xform(bname, op, fbones, bob)
            m = _eval_expanded_op_transformed(op, xs, ys, zs, R, piv, trans, is_rot)
            if not m.any():
                continue
            if mode == "subtract":
                occ[m] = False
                tag_ids[m] = -1
                team[m] = 0.0
                emissive[m] = 0.0
                mat_ids[m] = -1
            else:
                col = _parse_color_u8(op.get("color"))
                tname = str(op.get("color_tag") or f"{pid}:#{col[0]:02x}{col[1]:02x}{col[2]:02x}")
                tid = tag_to_id.get(tname)
                if tid is None:
                    tid = len(tag_names)
                    tag_to_id[tname] = tid
                    tag_names.append(tname)
                occ[m] = True
                rgb[m] = col
                tag_ids[m] = tid
                team[m] = float(max(0.0, min(1.0, float(op.get("team", 0.0)))))
                emissive[m] = float(max(0.0, min(1.0, float(op.get("emissive", 0.0)))))
                if op.get("material_id") is not None:
                    mat_ids[m] = int(max(0, min(15, int(op["material_id"]))))
                else:
                    mat_ids[m] = -1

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
                team[~keep] = 0.0
                emissive[~keep] = 0.0
                mat_ids[~keep] = -1
        if fi == 0:
            tag_names_f0 = tag_names
            tag_ids_f0 = tag_ids
            floating_f0 = fcnt
        compiled_frames.append(
            {
                "occ": occ,
                "rgb": rgb,
                "team_mask": team,
                "emissive_mask": emissive,
                "material_ids": mat_ids,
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
    )


def compile_csg_spec(
    spec: dict[str, Any],
    *,
    drop_floating: bool = False,
    strict: bool = True,
) -> dict[str, Any]:
    """Validate and compile a complete `vscsg/1` specification (+ optional parametric `clips`)."""
    spec = expand_kitbash_macros(spec)
    val = csg_validate(spec)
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
    flat_frames: list[dict[str, Any]] = []
    clips_meta: list[dict[str, Any]] = []
    animated_part_ids: set[str] = set()
    if raw_clips:
        # Collect which part owns which expanded bone name
        part_bones: dict[str, set[str]] = {}
        for pid in ordered_ids:
            eops = _expand_ops_side_split(list(by_id[pid].get("ops") or []))
            part_bones[pid] = {str(o.get("bone", "")) for o in eops if str(o.get("bone", ""))}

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

    compiled: list[CompiledCsgPart] = []
    for pid in ordered_ids:
        ps = by_id[pid]
        par = ps.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        pidx = id_to_idx.get(par_s, -1) if par_s else -1
        ground_root = (pidx < 0) and (int(ps.get("caster_layer_default", 0)) == 0)
        if pid in animated_part_ids and len(flat_frames) > 1:
            compiled.append(
                _compile_animated_csg_part(
                    ps,
                    flat_frames,
                    parent_idx=pidx,
                    ground_to_z0=ground_root,
                    drop_floating=drop_floating,
                )
            )
        else:
            compiled.append(
                compile_csg_part(ps, parent_idx=pidx, ground_to_z0=ground_root, drop_floating=drop_floating)
            )

    resolve_part_world_transforms(compiled, canonical_dz=can_dz)

    # Derive Sparse Attach Deltas (Hip Bobbing for children of animated parents) & Sparse Socket Deltas!
    attach_deltas_out: list[dict[str, Any]] = []
    socket_deltas_out: list[dict[str, Any]] = []
    sockets_raw = list(spec.get("sockets") or [])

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

    return {
        "validation": val,
        "asset_id": str(spec.get("asset_id", "csg_unit")),
        "canonical_dz": can_dz,
        "default_elev_deg": float(spec.get("default_elev_deg", 42.8)),
        "palette": pal_hex,
        "parts": compiled,
        "sockets": sockets_raw,
        "clips": clips_meta,
        "socket_deltas": socket_deltas_out,
        "attach_deltas": attach_deltas_out,
    }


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
        norms = compute_sdf_normals(occ_f, sigma=sig, canonical_dz=can_dz)
        if alb_override is not None:
            alb = np.ascontiguousarray(alb_override, dtype=np.uint8)
        else:
            ao = compute_voxel_ao(occ_f)
            non_em = 1.0 - np.clip(em_f, 0.0, 1.0)
            eff_ao = 1.0 - non_em * float(ao_strength) * (1.0 - np.clip(ao, 0.0, 1.0))
            alb = np.clip(np.round(rgb_f.astype(np.float32) * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)
        auto_m = classify_material_ids(occ_f, alb, em_f, tm_f, norms)
        fin_m = np.where(mids_f >= 0, np.clip(mids_f, 0, 15), auto_m).astype(np.uint8)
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
