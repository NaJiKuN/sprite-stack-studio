"""Declarative 2D-to-3D Slice Compiler (`vsply/1`) — pure Python + NumPy, zero `eval`.

Compiles layered ASCII slice stacks (`ascii_grid`, `extrude`, `taper`/`chamfer`, `loft`,
`cut`/`engrave`, `anchor_pins`, `solid_interior`, `thin_runs >= 2x2`) into the exact same
`CompiledCsgPart` bundle structure produced by `engine/csg_voxel.py`, enabling direct
`.vsvox` encoding, `Look-Round` audits, and Path A/B export with zero duplication.
"""

from __future__ import annotations

import copy
import math
import re
from typing import Any

import numpy as np

from .csg_voxel import (
    CompiledCsgPart,
    _parse_color_u8,
    _vec3_f,
    compiled_csg_to_vsvox_bytes,
    label_connected_components_3d,
    resolve_part_world_transforms,
)
from .palette import parse_hex_palette, snap_rgb_pts_oklab
from .vsvox import write_vsvox_file, write_vsvox_manifest

PLY_SCHEMA = "vsply/1"
SUPPORTED_PLY_SCHEMAS = frozenset({PLY_SCHEMA})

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

VALID_PLY_OPS = frozenset(
    {
        "ascii_grid",
        "extrude",
        "taper",
        "chamfer",
        "loft",
        "cut",
        "engrave",
    }
)

DEFAULT_PLY_LEGEND: dict[str, dict[str, Any] | None] = {
    ".": None,
    " ": None,
    "#": {"color": "#6e7681", "material_id": 6},
    "A": {"color": "#7b8794", "material_id": 0},
    "M": {"color": "#9ca3af", "material_id": 2},
    "D": {"color": "#1f2937", "material_id": 5},
    "G": {"color": "#38bdf8", "material_id": 4},
    "W": {"color": "#a16207", "material_id": 9},
    "T": {"color": "#4b8df8", "team": 1.0, "material_id": 1},
    "E": {"color": "#38e8ff", "emissive": 1.0, "material_id": 15},
    "H": {"color": "#eab308", "material_id": 14},
}


def get_ply_schema_json() -> dict[str, Any]:
    """Return a compact machine-readable schema description for `doc-route ply --schema-json`."""
    return {
        "schema": PLY_SCHEMA,
        "root_fields": {
            "schema": "vsply/1",
            "asset_id": "string",
            "canonical_dz": "float (default 1.0)",
            "default_elev_deg": "float (default 42.8)",
            "solid_interior": "bool (default true)",
            "interior_color": "#rrggbb (optional)",
            "palette": ["#rrggbb"],
            "legend": {"char": "null | #rrggbb | {color, material_id, team, emissive, tag}"},
            "parts": "array<PlyPart>",
            "sockets": "array<SocketSpec>",
        },
        "part_fields": {
            "id": "string",
            "parent_id": "string | null",
            "attach_xyz": "[x, y, z]",
            "attach_mode": "free | roof_locked",
            "attach_pin": "string (references parent anchor_pins key)",
            "anchor_pins": {"pin_name": "[x, y] or [x, y, z]"},
            "solid_interior": "bool (inherits root)",
            "layers": "array<PlyOp> (alias: ops)",
        },
        "ops": {
            "ascii_grid": "grid[], mirror_x?, mirror_xy?, mirror_center?, extrude?, taper?, chamfer?, offset_xy?",
            "extrude": "grid[] | rect[x0,y0,x1,y1] | copy_prev:true, height|extrude, taper?, chamfer?",
            "taper": "height|extrude?, inset? (erodes upward or modifies tail slices)",
            "chamfer": "chamfer|steps? (erodes top slice corners/edges)",
            "loft": "grid_a[], grid_b[], z_height|height, mirror_x?, mirror_xy?",
            "cut": "grid[] | rect[x0,y0,x1,y1] | box[x0,y0,z0,x1,y1,z1], z_range?, all_z?",
            "engrave": "grid[] | rect[x0,y0,x1,y1], z_range?, depth?, color?, material_id?, emissive?",
        },
        "guards": ["solid_interior_fill", "thin_runs>=2x2", "zero_eval"],
    }


REPAIR_HINTS: dict[str, str] = {
    "FLOATING_PIVOT": "Move child attach_xyz or anchor_pin within 2.5 vox of parent geometry.",
    "GROUND_Z_DETACHED": "Seat root ground-layer part so min world Z lies in [-0.5, +1.5] vox.",
    "SIBLING_REST_OVERLAP": "Separate sibling parts or reparent nested sub-parts to reduce overlap.",
    "THIN_RUN": "Thicken 1-vox walls/struts to at least 2x2 so they hold at 45 deg.",
    "FLOATING_COMPONENT": "Bridge disconnected islands or compile with drop_floating=true.",
    "LOW_TEAM_MASK": "Tag >=1% of skin voxels with team=1.0 ('T' glyph or team_color mask).",
    "ATLAS_CLIPPING": "Shrink XY/Z footprint or raise sun_el_deg so cells fit <=254 px.",
    "BAKED_SHADOW": "Remove painted shading/shadows from albedo; keep flat unlit surface colors.",
    "LOW_OKLAB_L_SPAN": "Increase light/dark material value contrast so Oklab L_span >= 0.18.",
    "FLAT_CUTOUT": "Add z-relief, bevels, chamfers, or stepped extrusions to avoid flat slabs.",
    "LOW_ANGLE_GAP": "Fill vertical side gaps or raise slice height to reduce 28 deg see-through.",
    "PLY_ERROR": "Fix vsply/1 schema fields, legend glyphs, layer ops, or parent references.",
    "CSG_ERROR": "Fix vscsg/1-2 primitive params, parent_id hierarchy, or socket references.",
    "INVALID_NUMBER": "Use finite numeric values (no NaN/Inf/booleans) within allowed ranges.",
    "INVALID_HEIGHT": "Set height/extrude/z_height to a finite positive value in (0, 256].",
    "BOUNDS_EXCEEDED": "Keep coordinates in [-512, 512] and part/rect/canvas extents <= 256 voxels.",
    "HIGH_BOIL": "Enable snap_voxel_bob=true on idle/walk clips or soften fractional motion to eliminate A-B-A flicker.",
    "KEEP_FEATURE_BELOW_MIN": "Thicken or reposition the flagged review.keep feature so visible pixels meet min_px across views.",
    "HIDDEN_CRITICAL_FEATURE": "Shift the occluded critical feature outward or adjust pose so it is visible past the occluding part.",
    "UNEVEN_GROUND_SPEED": "Keep grounded foot displacement per frame duration uniform across left and right strides.",
    "LIMB_SELF_INTERSECTION": "Adjust joint pivot, shorten overlapping bone segment, or widen limb lateral offset/stride clearance so limbs do not interpenetrate.",
    "LIMB_TIGHT_CLEARANCE": "Increase lateral gap between neighboring limbs or trim inner faces to improve clearance margin during motion.",
    "GAP_WELDABLE": "Recompile with --weld-gaps 1 or 2 to bridge short 6-connected island gaps while preserving color/material ownership.",
    "SIGHTLINE_BLOCKED": "Clear interior voxels or enable --exterior-outline-only so negative-space openings (hoop/frame/arch) stay open across 7 views.",
    "LOW_MATERIAL_CONTRAST": "Increase RGB separation (L1 >= 70) between adjacent distinct materials so boundaries stay readable at gameplay scale.",
    "THIN_THUMBNAIL_FEATURE": "Thicken narrow protrusions to >= 4x4 px core support or simplify silhouette details that vanish at thumbnail scale.",
    "GAIT_BROKEN": "Anchor shoulder/hip joints to torso, keep at least one stance foot grounded per frame, and enforce arm-leg counter-swing + half-cycle swap.",
    "MOTION_RECOLOR_ONLY": "Animate actual voxel geometry/rig transforms rather than only recoloring static silhouette pixels.",
    "ONE_FRAME_FLICKER": "Remove isolated <=3x3 single-frame pixel noise or snap fractional motion offsets across adjacent animation frames.",
    "IDENTITY_DRIFT": "Keep head/torso/leg height proportions and dominant palette histogram consistent across front, side, back, and isometric views.",
    "PROTECTED_REGION_VIOLATION": "Restrict auto-repair edits strictly inside allowed_region_mask (+1 px margin) without mutating pivot or clip durations.",
}


def get_repair_hint(code: str) -> str:
    """Return a concise, deterministic repair hint for a diagnostic code."""
    c = str(code or "").strip().upper()
    if c in REPAIR_HINTS:
        return REPAIR_HINTS[c]
    if any(tok in c for tok in ("GLYPH", "LOFT", "EXTRUDE", "LAYER", "ANCHOR_PIN")):
        return REPAIR_HINTS["PLY_ERROR"]
    if any(tok in c for tok in ("SOCKET", "PART_", "PARENT", "SCHEMA", "MATERIAL")):
        return REPAIR_HINTS["CSG_ERROR"]
    if "TEAM" in c:
        return REPAIR_HINTS["LOW_TEAM_MASK"]
    if "SHADOW" in c or "BAKED" in c:
        return REPAIR_HINTS["BAKED_SHADOW"]
    if "DF" in c:
        return "Re-encode asset with precompute_df='on' for fast GPU load."
    return "Inspect diagnostics and rebuild with author-check."


def attach_repair_hints(diagnostics: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Ensure every diagnostic dict carries a deterministic non-empty `repair_hint`."""
    for d in diagnostics:
        if isinstance(d, dict) and not d.get("repair_hint"):
            d["repair_hint"] = get_repair_hint(str(d.get("code", "")))
    return diagnostics


def _diag(
    code: str,
    message: str,
    *,
    severity: str = "error",
    part_id: str | None = None,
    op_idx: int | None = None,
    **extra: Any,
) -> dict[str, Any]:
    d: dict[str, Any] = {
        "code": code,
        "severity": severity,
        "part_id": part_id,
        "op_idx": op_idx,
        "message": message,
        "repair_hint": str(extra.pop("repair_hint", "") or get_repair_hint(code)),
    }
    d.update(extra)
    return d


def _normalize_legend_entry(raw: Any) -> dict[str, Any] | None:
    if raw is None or raw is False:
        return None
    if isinstance(raw, str):
        s = raw.strip()
        if not s or s.lower() in ("none", "empty", "air"):
            return None
        return {
            "color": _parse_color_u8(s),
            "material_id": -1,
            "team": 0.0,
            "emissive": 0.0,
            "tag": s,
        }
    if isinstance(raw, (list, tuple)) and len(raw) >= 3:
        col = _parse_color_u8(raw)
        return {
            "color": col,
            "material_id": -1,
            "team": 0.0,
            "emissive": 0.0,
            "tag": f"#{col[0]:02x}{col[1]:02x}{col[2]:02x}",
        }
    if isinstance(raw, dict):
        if raw.get("empty") or raw.get("air"):
            return None
        col = _parse_color_u8(raw.get("color", "#6e7681"))
        mid_raw = raw.get("material_id")
        mid = -1 if mid_raw is None else max(0, min(15, int(mid_raw)))
        return {
            "color": col,
            "material_id": mid,
            "team": max(0.0, min(1.0, float(raw.get("team", 0.0)))),
            "emissive": max(0.0, min(1.0, float(raw.get("emissive", 0.0)))),
            "tag": str(raw.get("tag") or f"#{col[0]:02x}{col[1]:02x}{col[2]:02x}"),
        }
    return None


def _build_legend(root_legend: Any, part_legend: Any = None) -> dict[str, dict[str, Any] | None]:
    out: dict[str, dict[str, Any] | None] = {
        k: _normalize_legend_entry(v) for k, v in DEFAULT_PLY_LEGEND.items()
    }
    for src in (root_legend, part_legend):
        if isinstance(src, dict):
            for ch, val in src.items():
                if isinstance(ch, str) and len(ch) >= 1:
                    out[ch[0]] = _normalize_legend_entry(val)
    return out


def _expand_ascii_rows(
    rows: list[str],
    *,
    mirror_x: bool = False,
    mirror_xy: bool = False,
    mirror_center: bool = False,
) -> list[str]:
    clean = [str(r) for r in rows]
    if not clean:
        return []
    max_w = max(len(r) for r in clean)
    padded = [r.ljust(max_w, ".") for r in clean]
    if mirror_x or mirror_xy:
        mirrored: list[str] = []
        for r in padded:
            if mirror_center and len(r) > 1:
                mirrored.append(r + r[-2::-1])
            else:
                mirrored.append(r + r[::-1])
        padded = mirrored
    if mirror_xy:
        if mirror_center and len(padded) > 1:
            padded = padded + padded[-2::-1]
        else:
            padded = padded + padded[::-1]
    return padded


def _rasterize_ascii_grid(
    rows: list[str],
    legend: dict[str, dict[str, Any] | None],
    *,
    mirror_x: bool = False,
    mirror_xy: bool = False,
    mirror_center: bool = False,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Return `(occ, rgb, team, emissive, mat_id)` arrays of shape `(D, W, ...)`."""
    exp = _expand_ascii_rows(rows, mirror_x=mirror_x, mirror_xy=mirror_xy, mirror_center=mirror_center)
    if not exp:
        return (
            np.zeros((0, 0), dtype=bool),
            np.zeros((0, 0, 3), dtype=np.uint8),
            np.zeros((0, 0), dtype=np.float32),
            np.zeros((0, 0), dtype=np.float32),
            np.full((0, 0), -1, dtype=np.int16),
        )
    D = len(exp)
    W = len(exp[0])
    occ = np.zeros((D, W), dtype=bool)
    rgb = np.zeros((D, W, 3), dtype=np.uint8)
    team = np.zeros((D, W), dtype=np.float32)
    emissive = np.zeros((D, W), dtype=np.float32)
    mat_ids = np.full((D, W), -1, dtype=np.int16)

    for y, row in enumerate(exp):
        for x, ch in enumerate(row):
            entry = legend.get(ch)
            if entry is None:
                continue
            occ[y, x] = True
            rgb[y, x] = entry["color"]
            team[y, x] = entry["team"]
            emissive[y, x] = entry["emissive"]
            mat_ids[y, x] = entry["material_id"]
    return occ, rgb, team, emissive, mat_ids


def _erode_2d_4n(mask: np.ndarray, steps: int = 1) -> np.ndarray:
    cur = np.asarray(mask, dtype=bool).copy()
    for _ in range(max(0, int(steps))):
        if not cur.any():
            break
        p = np.pad(cur, 1, mode="constant", constant_values=False)
        cur = cur & p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:]
    return cur


def _erode_2d_8n(mask: np.ndarray, steps: int = 1) -> np.ndarray:
    cur = np.asarray(mask, dtype=bool).copy()
    for _ in range(max(0, int(steps))):
        if not cur.any():
            break
        p = np.pad(cur, 1, mode="constant", constant_values=False)
        nxt = cur.copy()
        for dy in (0, 1, 2):
            for dx in (0, 1, 2):
                if dy == 1 and dx == 1:
                    continue
                nxt &= p[dy : dy + cur.shape[0], dx : dx + cur.shape[1]]
        cur = nxt
    return cur


def _fill_solid_interior_2d(
    occ: np.ndarray,
    rgb: np.ndarray,
    mat_ids: np.ndarray,
    interior_rgb: tuple[int, int, int] | None = None,
) -> int:
    """Fill air pockets strictly enclosed inside a 2D slice (4-connected border flood-fill)."""
    if not occ.any():
        return 0
    air = ~occ
    if not air.any():
        return 0
    D, W = occ.shape
    outside = np.zeros((D, W), dtype=bool)
    outside[0, :] = air[0, :]
    outside[-1, :] = air[-1, :]
    outside[:, 0] = air[:, 0]
    outside[:, -1] = air[:, -1]

    # Iterative 4-connected propagation across air pixels (zero SciPy, deterministic)
    while True:
        p = np.pad(outside, 1, mode="constant", constant_values=False)
        grown = (outside | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]) & air
        if np.array_equal(grown, outside):
            break
        outside = grown

    enclosed = air & (~outside)
    filled = int(enclosed.sum())
    if filled == 0:
        return 0

    if interior_rgb is not None:
        fill_col = np.asarray(interior_rgb, dtype=np.uint8)
    else:
        fill_col = np.round(np.mean(rgb[occ].astype(np.float32), axis=0)).astype(np.uint8)
    occ[enclosed] = True
    rgb[enclosed] = fill_col
    mat_ids[enclosed] = np.where(mat_ids[enclosed] < 0, np.int16(0), mat_ids[enclosed])
    return filled


def _chamfer_distance_2d(mask: np.ndarray) -> np.ndarray:
    """Exact-enough pure-NumPy 3-4 chamfer distance from True pixels (0 on mask, >0 outside)."""
    D, W = mask.shape
    dist = np.where(mask, 0.0, 1e6).astype(np.float32)
    if not mask.any():
        return dist
    if mask.all():
        return np.zeros((D, W), dtype=np.float32)

    # Forward pass
    for y in range(D):
        row = dist[y]
        for x in range(W):
            d = row[x]
            if d == 0.0:
                continue
            if x > 0 and row[x - 1] + 1.0 < d:
                d = row[x - 1] + 1.0
            if y > 0:
                prev = dist[y - 1]
                if prev[x] + 1.0 < d:
                    d = prev[x] + 1.0
                if x > 0 and prev[x - 1] + 1.4142135 < d:
                    d = prev[x - 1] + 1.4142135
                if x + 1 < W and prev[x + 1] + 1.4142135 < d:
                    d = prev[x + 1] + 1.4142135
            row[x] = d

    # Backward pass
    for y in range(D - 1, -1, -1):
        row = dist[y]
        for x in range(W - 1, -1, -1):
            d = row[x]
            if d == 0.0:
                continue
            if x + 1 < W and row[x + 1] + 1.0 < d:
                d = row[x + 1] + 1.0
            if y + 1 < D:
                nxt = dist[y + 1]
                if nxt[x] + 1.0 < d:
                    d = nxt[x] + 1.0
                if x + 1 < W and nxt[x + 1] + 1.4142135 < d:
                    d = nxt[x + 1] + 1.4142135
                if x > 0 and nxt[x - 1] + 1.4142135 < d:
                    d = nxt[x - 1] + 1.4142135
            row[x] = d
    return dist


def _signed_distance_2d(mask: np.ndarray) -> np.ndarray:
    """2D signed distance: negative inside mask, positive outside."""
    pos = _chamfer_distance_2d(mask)
    neg = _chamfer_distance_2d(~mask)
    return pos - neg


def _center_pad_2d(arr: np.ndarray, target_d: int, target_w: int, fill_val: Any = 0) -> np.ndarray:
    d, w = arr.shape[:2]
    if d == target_d and w == target_w:
        return arr.copy()
    out = np.full((target_d, target_w) + arr.shape[2:], fill_val, dtype=arr.dtype)
    oy = (target_d - d) // 2
    ox = (target_w - w) // 2
    out[oy : oy + d, ox : ox + w] = arr
    return out


def _detect_thin_runs_2d(occ_z: np.ndarray) -> tuple[int, np.ndarray]:
    """Return `(count, mask)` of occupied voxels that do NOT belong to any 2x2 occupied block."""
    if occ_z.shape[0] < 2 or occ_z.shape[1] < 2:
        cnt = int(occ_z.sum())
        return cnt, occ_z.copy()
    b2 = occ_z[:-1, :-1] & occ_z[:-1, 1:] & occ_z[1:, :-1] & occ_z[1:, 1:]
    in_2x2 = np.zeros_like(occ_z, dtype=bool)
    in_2x2[:-1, :-1] |= b2
    in_2x2[:-1, 1:] |= b2
    in_2x2[1:, :-1] |= b2
    in_2x2[1:, 1:] |= b2
    thin = occ_z & (~in_2x2)
    return int(thin.sum()), thin


PLY_MAX_COORD = 512.0
PLY_MAX_EXTENT = 256.0
PLY_MAX_HEIGHT = 256.0
PLY_MAX_AXIS_VOXELS = 256
PLY_MAX_VOXEL_SIZE = 16.0


def _ply_check_num(
    val: Any,
    label: str,
    add_err_fn: Any,
    *,
    code: str = "INVALID_NUMBER",
    part_id: str | None = None,
    op_idx: int | None = None,
    min_val: float | None = None,
    max_val: float | None = None,
    min_exclusive: bool = False,
) -> float | None:
    if isinstance(val, bool) or not isinstance(val, (int, float, np.number)):
        add_err_fn(code, f"{label} must be a finite number (got {val!r}).", part_id=part_id, op_idx=op_idx)
        return None
    f = float(val)
    if not math.isfinite(f):
        add_err_fn(code, f"{label} must be finite (got {val!r}).", part_id=part_id, op_idx=op_idx)
        return None
    if min_val is not None:
        if (f <= min_val) if min_exclusive else (f < min_val):
            op_s = ">" if min_exclusive else ">="
            add_err_fn(code, f"{label} must be {op_s} {min_val} (got {f}).", part_id=part_id, op_idx=op_idx)
            return None
    if max_val is not None and f > max_val:
        add_err_fn("BOUNDS_EXCEEDED" if code == "INVALID_NUMBER" else code, f"{label} must be <= {max_val} (got {f}).", part_id=part_id, op_idx=op_idx)
        return None
    return f


def _ply_check_vec(
    val: Any,
    length: int,
    label: str,
    add_err_fn: Any,
    *,
    code: str = "INVALID_NUMBER",
    part_id: str | None = None,
    op_idx: int | None = None,
    max_abs: float | None = PLY_MAX_COORD,
    min_val: float | None = None,
    max_val: float | None = None,
    min_exclusive: bool = False,
) -> list[float] | None:
    if not isinstance(val, (list, tuple)) or len(val) < length:
        add_err_fn(code, f"{label} must be an array of {length} finite numbers.", part_id=part_id, op_idx=op_idx)
        return None
    out: list[float] = []
    ok = True
    lo = min_val if min_val is not None else (-max_abs if max_abs is not None else None)
    hi = max_val if max_val is not None else max_abs
    for i in range(length):
        v = _ply_check_num(
            val[i],
            f"{label}[{i}]",
            add_err_fn,
            code=code,
            part_id=part_id,
            op_idx=op_idx,
            min_val=lo,
            max_val=hi,
            min_exclusive=min_exclusive,
        )
        if v is None:
            ok = False
        else:
            out.append(v)
    return out if ok else None


def _ply_validate_grid_dims(
    grid: Any,
    op: dict[str, Any],
    label: str,
    add_err_fn: Any,
    part_id: str,
    op_idx: int,
) -> None:
    if not isinstance(grid, list) or not grid:
        return
    h = len(grid)
    w = max((len(str(r)) for r in grid), default=0)
    if op.get("mirror_x") or op.get("mirror_xy"):
        w = max(w, 2 * w - (1 if op.get("mirror_center") and w > 1 else 0))
    if op.get("mirror_xy"):
        h = max(h, 2 * h - (1 if op.get("mirror_center") and h > 1 else 0))
    if w > PLY_MAX_AXIS_VOXELS or h > PLY_MAX_AXIS_VOXELS:
        add_err_fn(
            "BOUNDS_EXCEEDED",
            f"{label} expanded grid ({w}x{h}) exceeds max {PLY_MAX_AXIS_VOXELS} voxels per axis.",
            part_id=part_id,
            op_idx=op_idx,
        )


def ply_validate(spec: dict[str, Any]) -> dict[str, Any]:
    """Validate a `vsply/1` specification and emit backward-compatible `errors` + structured `diagnostics`."""
    errors: list[str] = []
    warnings: list[str] = []
    diagnostics: list[dict[str, Any]] = []

    def add_err(code: str, msg: str, part_id: str | None = None, op_idx: int | None = None, **extra: Any) -> None:
        errors.append(msg)
        diagnostics.append(_diag(code, msg, severity="error", part_id=part_id, op_idx=op_idx, **extra))

    def add_warn(code: str, msg: str, part_id: str | None = None, op_idx: int | None = None, **extra: Any) -> None:
        warnings.append(msg)
        diagnostics.append(_diag(code, msg, severity="warning", part_id=part_id, op_idx=op_idx, **extra))

    if not isinstance(spec, dict):
        add_err("INVALID_ROOT", "PLY spec root must be a JSON object.")
        return {"ok": False, "errors": errors, "warnings": warnings, "diagnostics": diagnostics}

    schema = str(spec.get("schema", "")).strip()
    if schema not in SUPPORTED_PLY_SCHEMAS:
        add_err("INVALID_SCHEMA", f"Unsupported schema '{schema}'. Expected '{PLY_SCHEMA}'.")
    raw_asset_id = spec.get("asset_id")
    if raw_asset_id is not None and str(raw_asset_id) != "":
        try:
            _validate_safe_id(str(raw_asset_id), "asset_id")
        except ValueError as exc:
            add_err("UNSAFE_ID", str(exc))
    if "canonical_dz" in spec and spec["canonical_dz"] is not None:
        _ply_check_num(spec["canonical_dz"], "Spec canonical_dz", add_err, min_val=0.0, max_val=PLY_MAX_VOXEL_SIZE, min_exclusive=True)
    if "voxel_size" in spec and spec["voxel_size"] is not None:
        _ply_check_num(spec["voxel_size"], "Spec voxel_size", add_err, min_val=0.0, max_val=PLY_MAX_VOXEL_SIZE, min_exclusive=True)
    if "default_elev_deg" in spec and spec["default_elev_deg"] is not None:
        _ply_check_num(spec["default_elev_deg"], "Spec default_elev_deg", add_err)

    parts = spec.get("parts")
    if not isinstance(parts, list) or len(parts) == 0:
        add_err("EMPTY_PARTS", "PLY spec must contain a non-empty 'parts' array.")
        return {"ok": False, "errors": errors, "warnings": warnings, "diagnostics": diagnostics}

    root_legend = spec.get("legend")
    seen_ids: set[str] = set()
    parent_map: dict[str, str | None] = {}
    pins_by_part: dict[str, dict[str, Any]] = {}
    root_count = 0

    for pi, p in enumerate(parts):
        if not isinstance(p, dict):
            add_err("INVALID_PART", f"parts[{pi}] must be an object.", op_idx=pi)
            continue
        pid = str(p.get("id", "")).strip()
        if not pid:
            add_err("MISSING_PART_ID", f"parts[{pi}] is missing non-empty 'id'.", op_idx=pi)
            continue
        try:
            pid = _validate_safe_id(str(p.get("id", "")), f"parts[{pi}].id")
        except ValueError as exc:
            add_err(
                "UNSAFE_ID",
                str(exc),
                part_id=pid,
                op_idx=pi,
                repair_hint="Use alphanumeric IDs matching ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$ without '..' or path separators.",
            )
            continue
        if pid in seen_ids:
            add_err("DUPLICATE_PART_ID", f"Duplicate part id '{pid}'.", part_id=pid)
        seen_ids.add(pid)
        par = p.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        parent_map[pid] = par_s
        if par_s is None:
            root_count += 1
        pins_by_part[pid] = dict(p.get("anchor_pins") or {})

        if "attach_xyz" in p and p["attach_xyz"] is not None:
            _ply_check_vec(p["attach_xyz"], 3, f"Part '{pid}' attach_xyz", add_err, part_id=pid)
        if "pivot_xyz" in p and p["pivot_xyz"] is not None:
            _ply_check_vec(p["pivot_xyz"], 3, f"Part '{pid}' pivot_xyz", add_err, part_id=pid)
        if "base_yaw_deg" in p and p["base_yaw_deg"] is not None:
            _ply_check_num(p["base_yaw_deg"], f"Part '{pid}' base_yaw_deg", add_err, part_id=pid)
        if "z_base" in p and p["z_base"] is not None:
            _ply_check_num(p["z_base"], f"Part '{pid}' z_base", add_err, part_id=pid, min_val=-PLY_MAX_COORD, max_val=PLY_MAX_COORD)
        if "voxel_size" in p and p["voxel_size"] is not None:
            _ply_check_num(p["voxel_size"], f"Part '{pid}' voxel_size", add_err, part_id=pid, min_val=0.0, max_val=PLY_MAX_VOXEL_SIZE, min_exclusive=True)

        legend = _build_legend(root_legend, p.get("legend"))
        ops = p.get("layers") if p.get("layers") is not None else p.get("ops")
        if not isinstance(ops, list) or len(ops) == 0:
            add_err("EMPTY_LAYERS", f"Part '{pid}' must contain a non-empty 'layers' array.", part_id=pid)
            continue

        additive_ops = 0
        for oi, op in enumerate(ops):
            if not isinstance(op, dict):
                add_err("INVALID_OP", f"Part '{pid}' layers[{oi}] must be an object.", part_id=pid, op_idx=oi)
                continue
            op_name = str(op.get("op", op.get("type", ""))).strip().lower()
            if op_name not in VALID_PLY_OPS:
                add_err(
                    "UNKNOWN_OP",
                    f"Part '{pid}' layers[{oi}] invalid op '{op_name}'. Valid: {sorted(VALID_PLY_OPS)}",
                    part_id=pid,
                    op_idx=oi,
                )
                continue
            lbl = f"Part '{pid}' layers[{oi}] ({op_name})"

            # Validate shared numeric fields whenever present on an op
            if "rect" in op and op["rect"] is not None:
                rv = _ply_check_vec(op["rect"], 4, f"{lbl} rect", add_err, part_id=pid, op_idx=oi)
                if rv is not None:
                    if rv[0] >= rv[2] or rv[1] >= rv[3]:
                        add_err("BOUNDS_EXCEEDED", f"{lbl} rect must satisfy x0 < x1 and y0 < y1 (got {rv}).", part_id=pid, op_idx=oi)
                    elif (rv[2] - rv[0]) > PLY_MAX_EXTENT or (rv[3] - rv[1]) > PLY_MAX_EXTENT:
                        add_err("BOUNDS_EXCEEDED", f"{lbl} rect extent exceeds max {PLY_MAX_EXTENT} voxels per axis.", part_id=pid, op_idx=oi)
            if "box" in op and op["box"] is not None:
                bv = _ply_check_vec(op["box"], 6, f"{lbl} box", add_err, part_id=pid, op_idx=oi)
                if bv is not None:
                    if bv[0] >= bv[3] or bv[1] >= bv[4] or bv[2] >= bv[5]:
                        add_err("BOUNDS_EXCEEDED", f"{lbl} box must satisfy min < max on all axes (got {bv}).", part_id=pid, op_idx=oi)
                    elif max(bv[3] - bv[0], bv[4] - bv[1], bv[5] - bv[2]) > PLY_MAX_EXTENT:
                        add_err("BOUNDS_EXCEEDED", f"{lbl} box extent exceeds max {PLY_MAX_EXTENT} voxels per axis.", part_id=pid, op_idx=oi)
            if "center" in op and op["center"] is not None:
                cv = op["center"]
                _ply_check_vec(cv, len(cv) if isinstance(cv, (list, tuple)) and len(cv) in (2, 3) else 3, f"{lbl} center", add_err, part_id=pid, op_idx=oi)
            if "radius" in op and op["radius"] is not None:
                rad = op["radius"]
                if isinstance(rad, (list, tuple)):
                    _ply_check_vec(rad, 3, f"{lbl} radius", add_err, part_id=pid, op_idx=oi, max_abs=None, min_val=0.0, max_val=PLY_MAX_EXTENT, min_exclusive=True)
                else:
                    _ply_check_num(rad, f"{lbl} radius", add_err, part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_EXTENT, min_exclusive=True)
            if "inner_radius" in op and op["inner_radius"] is not None:
                _ply_check_num(op["inner_radius"], f"{lbl} inner_radius", add_err, part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_EXTENT)
            for z_key in ("z0", "z", "z_start"):
                if z_key in op and op[z_key] is not None:
                    _ply_check_num(op[z_key], f"{lbl} {z_key}", add_err, part_id=pid, op_idx=oi, min_val=-PLY_MAX_COORD, max_val=PLY_MAX_COORD)
            for h_key in ("height", "extrude", "repeat", "z_height"):
                if h_key in op and op[h_key] is not None:
                    _ply_check_num(op[h_key], f"{lbl} {h_key}", add_err, code="INVALID_HEIGHT", part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_HEIGHT, min_exclusive=True)
            for s_key in ("size", "dims"):
                if s_key in op and op[s_key] is not None:
                    sv = op[s_key]
                    if isinstance(sv, (list, tuple)):
                        _ply_check_vec(sv, max(1, len(sv)), f"{lbl} {s_key}", add_err, part_id=pid, op_idx=oi, max_abs=None, min_val=0.0, max_val=PLY_MAX_EXTENT, min_exclusive=True)
                    else:
                        _ply_check_num(sv, f"{lbl} {s_key}", add_err, part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_EXTENT, min_exclusive=True)
            if "attach_xyz" in op and op["attach_xyz"] is not None:
                _ply_check_vec(op["attach_xyz"], 3, f"{lbl} attach_xyz", add_err, part_id=pid, op_idx=oi)
            if "pivot_xyz" in op and op["pivot_xyz"] is not None:
                _ply_check_vec(op["pivot_xyz"], 3, f"{lbl} pivot_xyz", add_err, part_id=pid, op_idx=oi)
            if "offset_xy" in op and op["offset_xy"] is not None:
                _ply_check_vec(op["offset_xy"], 2, f"{lbl} offset_xy", add_err, part_id=pid, op_idx=oi)
            if "voxel_size" in op and op["voxel_size"] is not None:
                _ply_check_num(op["voxel_size"], f"{lbl} voxel_size", add_err, part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_VOXEL_SIZE, min_exclusive=True)
            if "depth" in op and op["depth"] is not None:
                _ply_check_num(op["depth"], f"{lbl} depth", add_err, code="INVALID_HEIGHT", part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_HEIGHT, min_exclusive=True)
            if "z_range" in op and op["z_range"] is not None:
                zr = op["z_range"]
                if isinstance(zr, (list, tuple)):
                    _ply_check_vec(zr, len(zr), f"{lbl} z_range", add_err, part_id=pid, op_idx=oi)
                else:
                    _ply_check_num(zr, f"{lbl} z_range", add_err, part_id=pid, op_idx=oi, min_val=-PLY_MAX_COORD, max_val=PLY_MAX_COORD)
            for p_key in ("points", "points_2d"):
                if p_key in op and op[p_key] is not None and isinstance(op[p_key], list):
                    for idx_pt, pt in enumerate(op[p_key]):
                        if isinstance(pt, (list, tuple)):
                            _ply_check_vec(pt, len(pt), f"{lbl} {p_key}[{idx_pt}]", add_err, part_id=pid, op_idx=oi)
                        else:
                            _ply_check_num(pt, f"{lbl} {p_key}[{idx_pt}]", add_err, part_id=pid, op_idx=oi, min_val=-PLY_MAX_COORD, max_val=PLY_MAX_COORD)
            for m_key in ("team", "emissive"):
                if m_key in op and op[m_key] is not None:
                    _ply_check_num(op[m_key], f"{lbl} {m_key}", add_err, part_id=pid, op_idx=oi)

            if op_name in ("ascii_grid", "extrude", "loft", "taper", "chamfer"):
                additive_ops += 1

            if op_name == "ascii_grid":
                grid = op.get("grid")
                if not isinstance(grid, list) or len(grid) == 0:
                    add_err("MISSING_GRID", f"Part '{pid}' layers[{oi}] (ascii_grid) requires non-empty 'grid'.", part_id=pid, op_idx=oi)
                else:
                    _ply_validate_grid_dims(grid, op, lbl, add_err, pid, oi)
                    unknown_chars: set[str] = set()
                    for row in grid:
                        for ch in str(row):
                            if ch not in legend:
                                unknown_chars.add(ch)
                    if unknown_chars:
                        add_err(
                            "UNKNOWN_GLYPH",
                            f"Part '{pid}' layers[{oi}] contains unmapped legend chars: {sorted(unknown_chars)}",
                            part_id=pid,
                            op_idx=oi,
                            glyphs=sorted(unknown_chars),
                        )
            elif op_name == "loft":
                ga = op.get("grid_a", op.get("from"))
                gb = op.get("grid_b", op.get("to"))
                if not isinstance(ga, list) or not ga or not isinstance(gb, list) or not gb:
                    add_err("MISSING_LOFT_GRIDS", f"Part '{pid}' layers[{oi}] (loft) requires non-empty 'grid_a' and 'grid_b'.", part_id=pid, op_idx=oi)
                else:
                    _ply_validate_grid_dims(ga, op, f"{lbl} grid_a", add_err, pid, oi)
                    _ply_validate_grid_dims(gb, op, f"{lbl} grid_b", add_err, pid, oi)
                raw_zh = op.get("z_height", op.get("height", op.get("extrude", 2)))
                if _ply_check_num(raw_zh, f"{lbl} z_height", add_err, code="INVALID_HEIGHT", part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_HEIGHT, min_exclusive=True) is not None:
                    if int(raw_zh) < 1:
                        add_err("INVALID_HEIGHT", f"Part '{pid}' layers[{oi}] (loft) requires z_height >= 1.", part_id=pid, op_idx=oi)
            elif op_name == "extrude":
                has_src = bool(op.get("grid")) or bool(op.get("rect")) or bool(op.get("copy_prev"))
                if not has_src:
                    add_err("MISSING_EXTRUDE_SOURCE", f"Part '{pid}' layers[{oi}] (extrude) requires 'grid', 'rect', or 'copy_prev: true'.", part_id=pid, op_idx=oi)
                if op.get("grid"):
                    _ply_validate_grid_dims(op["grid"], op, lbl, add_err, pid, oi)
                raw_h = op.get("height", op.get("extrude", 1))
                _ply_check_num(raw_h, f"{lbl} height", add_err, code="INVALID_HEIGHT", part_id=pid, op_idx=oi, min_val=0.0, max_val=PLY_MAX_HEIGHT, min_exclusive=True)
            elif op_name in ("cut", "engrave"):
                has_shape = bool(op.get("grid")) or bool(op.get("rect")) or bool(op.get("box"))
                if not has_shape:
                    add_err("MISSING_CUT_SHAPE", f"Part '{pid}' layers[{oi}] ({op_name}) requires 'grid', 'rect', or 'box'.", part_id=pid, op_idx=oi)
                if op.get("grid"):
                    _ply_validate_grid_dims(op["grid"], op, lbl, add_err, pid, oi)

        if additive_ops == 0:
            add_warn("NO_ADDITIVE_OPS", f"Part '{pid}' has no additive layers.", part_id=pid)

    if root_count == 0:
        add_err("NO_ROOT", "PLY hierarchy has no root part (`parent_id: null`).")

    for pid, par in parent_map.items():
        if par is not None and par not in seen_ids:
            add_err("UNKNOWN_PARENT", f"Part '{pid}' references unknown parent_id '{par}'.", part_id=pid)
            continue
        cur = par
        visited = {pid}
        while cur is not None and cur in parent_map:
            if cur in visited:
                add_err("PARENT_CYCLE", f"Cyclic parent_id hierarchy involving '{pid}' -> '{cur}'.", part_id=pid)
                break
            visited.add(cur)
            cur = parent_map[cur]

    for pi, p in enumerate(parts):
        if not isinstance(p, dict):
            continue
        pid = str(p.get("id", "")).strip()
        par_s = parent_map.get(pid)
        attach_pin = p.get("attach_pin")
        if attach_pin and par_s and par_s in pins_by_part:
            if str(attach_pin) not in pins_by_part[par_s]:
                add_err(
                    "UNKNOWN_ANCHOR_PIN",
                    f"Part '{pid}' references unknown attach_pin '{attach_pin}' on parent '{par_s}'.",
                    part_id=pid,
                )

    for si, s in enumerate(spec.get("sockets") or []):
        if not isinstance(s, dict):
            add_err("INVALID_SOCKET", f"sockets[{si}] must be an object.", op_idx=si)
            continue
        spid = str(s.get("parent_id", "")).strip()
        if spid and spid not in seen_ids:
            add_err("UNKNOWN_SOCKET_PARENT", f"Socket '{s.get('id', si)}' references unknown parent_id '{spid}'.", part_id=spid)
        for sk in ("local_offset_px", "offset_1x_px"):
            if sk in s and s[sk] is not None:
                _ply_check_vec(s[sk], 2, f"Socket '{s.get('id', si)}' {sk}", add_err, part_id=spid or None, op_idx=si)
        for sk in ("local_z_px", "z_1x_px"):
            if sk in s and s[sk] is not None:
                _ply_check_num(s[sk], f"Socket '{s.get('id', si)}' {sk}", add_err, part_id=spid or None, op_idx=si)

    return {
        "ok": len(errors) == 0,
        "errors": errors,
        "warnings": warnings,
        "diagnostics": diagnostics,
    }


def _place_slice_into_canvas(
    slices: dict[int, dict[str, np.ndarray]],
    z: int,
    occ_2d: np.ndarray,
    rgb_2d: np.ndarray,
    team_2d: np.ndarray,
    em_2d: np.ndarray,
    mat_2d: np.ndarray,
    *,
    ox: int,
    oy: int,
) -> None:
    """Stamp a 2D slice into a dynamic integer-coordinate slice store keyed by Z."""
    if occ_2d.size == 0 or not occ_2d.any():
        return
    D, W = occ_2d.shape
    entry = slices.get(z)
    if entry is None:
        slices[z] = {
            "x0": ox,
            "y0": oy,
            "occ": occ_2d.copy(),
            "rgb": rgb_2d.copy(),
            "team": team_2d.copy(),
            "em": em_2d.copy(),
            "mat": mat_2d.copy(),
        }
        return

    cur_x0, cur_y0 = int(entry["x0"]), int(entry["y0"])
    cur_d, cur_w = entry["occ"].shape
    new_x0 = min(cur_x0, ox)
    new_y0 = min(cur_y0, oy)
    new_x1 = max(cur_x0 + cur_w, ox + W)
    new_y1 = max(cur_y0 + cur_d, oy + D)
    nd, nw = new_y1 - new_y0, new_x1 - new_x0

    if (new_x0, new_y0, nd, nw) != (cur_x0, cur_y0, cur_d, cur_w):
        def _grow(arr: np.ndarray, fill: Any) -> np.ndarray:
            g = np.full((nd, nw) + arr.shape[2:], fill, dtype=arr.dtype)
            dy, dx = cur_y0 - new_y0, cur_x0 - new_x0
            g[dy : dy + cur_d, dx : dx + cur_w] = arr
            return g
        entry["occ"] = _grow(entry["occ"], False)
        entry["rgb"] = _grow(entry["rgb"], 0)
        entry["team"] = _grow(entry["team"], 0.0)
        entry["em"] = _grow(entry["em"], 0.0)
        entry["mat"] = _grow(entry["mat"], -1)
        entry["x0"] = new_x0
        entry["y0"] = new_y0

    dy, dx = oy - new_y0, ox - new_x0
    m = occ_2d
    entry["occ"][dy : dy + D, dx : dx + W][m] = True
    entry["rgb"][dy : dy + D, dx : dx + W][m] = rgb_2d[m]
    entry["team"][dy : dy + D, dx : dx + W][m] = team_2d[m]
    entry["em"][dy : dy + D, dx : dx + W][m] = em_2d[m]
    entry["mat"][dy : dy + D, dx : dx + W][m] = mat_2d[m]


def _apply_cut_or_engrave(
    slices: dict[int, dict[str, np.ndarray]],
    op: dict[str, Any],
    legend: dict[str, dict[str, Any] | None],
    *,
    is_engrave: bool,
    z_cursor: int,
) -> None:
    if not slices:
        return
    all_zs = sorted(slices.keys())
    if op.get("all_z"):
        z_range = all_zs
    elif op.get("z_range") is not None:
        zr = op["z_range"]
        if isinstance(zr, (list, tuple)) and len(zr) >= 2:
            z0, z1 = int(zr[0]), int(zr[1])
            z_range = [z for z in range(z0, z1) if z in slices]
        else:
            z_single = int(zr[0] if isinstance(zr, (list, tuple)) else zr)
            z_range = [z_single] if z_single in slices else []
    elif op.get("box") is not None and isinstance(op["box"], (list, tuple)) and len(op["box"]) >= 6:
        z0, z1 = int(op["box"][2]), int(op["box"][5])
        z_range = [z for z in range(z0, z1) if z in slices]
    else:
        depth = max(1, int(op.get("depth", 1))) if is_engrave else 1
        hi = z_cursor if z_cursor > all_zs[0] else (all_zs[-1] + 1)
        lo = max(all_zs[0], hi - depth)
        z_range = [z for z in range(lo, hi) if z in slices]

    if not z_range:
        return

    depth_val = int(op.get("depth", 1)) if is_engrave else 1
    recolor_rgb = _parse_color_u8(op["color"]) if op.get("color") is not None else None
    recolor_mat = int(op["material_id"]) if op.get("material_id") is not None else None
    recolor_em = float(op["emissive"]) if op.get("emissive") is not None else None

    if op.get("grid"):
        g_occ, _, _, _, _ = _rasterize_ascii_grid(
            list(op["grid"]),
            legend,
            mirror_x=bool(op.get("mirror_x", False)),
            mirror_xy=bool(op.get("mirror_xy", False)),
            mirror_center=bool(op.get("mirror_center", False)),
        )
        off_xy = op.get("offset_xy") or (0, 0)
        gx0 = -int(g_occ.shape[1] // 2) + int(round(float(off_xy[0])))
        gy0 = -int(g_occ.shape[0] // 2) + int(round(float(off_xy[1])))
        rect_mode = False
    else:
        rect = op.get("box") if op.get("box") is not None else op.get("rect")
        if rect is None:
            return
        if len(rect) >= 6:
            rx0, ry0, rx1, ry1 = int(rect[0]), int(rect[1]), int(rect[3]), int(rect[4])
        else:
            rx0, ry0, rx1, ry1 = int(rect[0]), int(rect[1]), int(rect[2]), int(rect[3])
        if rx1 <= rx0:
            rx1 = rx0 + 1
        if ry1 <= ry0:
            ry1 = ry0 + 1
        rect_mode = True

    for z in z_range:
        entry = slices.get(z)
        if entry is None:
            continue
        ex0, ey0 = int(entry["x0"]), int(entry["y0"])
        ed, ew = entry["occ"].shape
        hit = np.zeros((ed, ew), dtype=bool)
        if rect_mode:
            cx0 = max(0, rx0 - ex0)
            cx1 = min(ew, rx1 - ex0)
            cy0 = max(0, ry0 - ey0)
            cy1 = min(ed, ry1 - ey0)
            if cx1 > cx0 and cy1 > cy0:
                hit[cy0:cy1, cx0:cx1] = True
        else:
            gd, gw = g_occ.shape
            ix0 = max(ex0, gx0)
            iy0 = max(ey0, gy0)
            ix1 = min(ex0 + ew, gx0 + gw)
            iy1 = min(ey0 + ed, gy0 + gd)
            if ix1 > ix0 and iy1 > iy0:
                hit[iy0 - ey0 : iy1 - ey0, ix0 - ex0 : ix1 - ex0] = g_occ[
                    iy0 - gy0 : iy1 - gy0, ix0 - gx0 : ix1 - gx0
                ]

        if not hit.any():
            continue

        if is_engrave and depth_val == 0:
            mask = entry["occ"] & hit
            if recolor_rgb is not None:
                entry["rgb"][mask] = recolor_rgb
            if recolor_mat is not None:
                entry["mat"][mask] = max(0, min(15, recolor_mat))
            if recolor_em is not None:
                entry["em"][mask] = max(0.0, min(1.0, recolor_em))
            continue

        entry["occ"][hit] = False
        entry["team"][hit] = 0.0
        entry["em"][hit] = 0.0
        entry["mat"][hit] = -1

        if is_engrave and (recolor_rgb is not None or recolor_mat is not None or recolor_em is not None):
            # Tint exposed rim around the engraved cut AND floor directly below (z-1)
            p = np.pad(hit, 1, mode="constant", constant_values=False)
            rim = (p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]) & entry["occ"] & (~hit)
            if rim.any():
                if recolor_rgb is not None:
                    entry["rgb"][rim] = recolor_rgb
                if recolor_mat is not None:
                    entry["mat"][rim] = max(0, min(15, recolor_mat))
                if recolor_em is not None:
                    entry["em"][rim] = max(0.0, min(1.0, recolor_em))
            below = slices.get(z - 1)
            if below is not None:
                bx0, by0 = int(below["x0"]), int(below["y0"])
                bd, bw = below["occ"].shape
                hy, hx = np.nonzero(hit)
                wy = hy + ey0 - by0
                wx = hx + ex0 - bx0
                valid = (wy >= 0) & (wy < bd) & (wx >= 0) & (wx < bw)
                wy, wx = wy[valid], wx[valid]
                b_hit = below["occ"][wy, wx]
                wy, wx = wy[b_hit], wx[b_hit]
                if wy.size > 0:
                    if recolor_rgb is not None:
                        below["rgb"][wy, wx] = recolor_rgb
                    if recolor_mat is not None:
                        below["mat"][wy, wx] = max(0, min(15, recolor_mat))
                    if recolor_em is not None:
                        below["em"][wy, wx] = max(0.0, min(1.0, recolor_em))


def _compile_ply_part(
    part_spec: dict[str, Any],
    root_legend: Any,
    root_solid_interior: bool,
    root_interior_rgb: tuple[int, int, int] | None,
    parent_idx: int,
    parent_pins: dict[str, list[float]] | None,
    ground_to_z0: bool,
    drop_floating: bool,
    diagnostics: list[dict[str, Any]],
) -> tuple[CompiledCsgPart, dict[str, list[float]]]:
    pid = str(part_spec["id"])
    par = part_spec.get("parent_id")
    par_s = str(par).strip() if par not in (None, "") else None
    legend = _build_legend(root_legend, part_spec.get("legend"))
    part_solid = bool(part_spec.get("solid_interior", root_solid_interior))
    part_int_rgb = (
        _parse_color_u8(part_spec["interior_color"])
        if part_spec.get("interior_color") is not None
        else root_interior_rgb
    )
    ops = list(part_spec.get("layers") if part_spec.get("layers") is not None else (part_spec.get("ops") or []))

    slices: dict[int, dict[str, np.ndarray]] = {}
    z_cursor = int(part_spec.get("z_base", 0))

    def _stamp_extruded(
        occ_2d: np.ndarray,
        rgb_2d: np.ndarray,
        team_2d: np.ndarray,
        em_2d: np.ndarray,
        mat_2d: np.ndarray,
        z_start: int,
        height: int,
        taper_val: Any,
        chamfer_val: Any,
        ox: int,
        oy: int,
        solid_flag: bool,
    ) -> int:
        if solid_flag and occ_2d.any():
            _fill_solid_interior_2d(occ_2d, rgb_2d, mat_2d, part_int_rgb)

        h = int(height)
        if h < 1 or h > int(PLY_MAX_HEIGHT):
            raise ValueError(f"PLY part '{pid}' extrude height {h} out of allowed range [1, {int(PLY_MAX_HEIGHT)}].")
        if occ_2d.shape[0] > PLY_MAX_AXIS_VOXELS or occ_2d.shape[1] > PLY_MAX_AXIS_VOXELS:
            raise ValueError(
                f"PLY part '{pid}' slice size ({occ_2d.shape[1]}x{occ_2d.shape[0]}) exceeds max {PLY_MAX_AXIS_VOXELS}."
            )
        t_inset_total = 0
        if isinstance(taper_val, dict):
            t_inset_total = max(0, int(taper_val.get("inset", taper_val.get("inset_xy", 0))))
        elif taper_val is not None:
            t_inset_total = max(0, int(round(float(taper_val))))

        c_steps = max(0, int(round(float(chamfer_val)))) if chamfer_val else 0

        for k in range(h):
            cur_occ = occ_2d.copy()
            if t_inset_total > 0 and h > 1:
                steps_k = int(round(float(t_inset_total) * float(k) / float(h - 1)))
                if steps_k > 0:
                    cur_occ = _erode_2d_4n(cur_occ, steps_k)
            if c_steps > 0 and k == h - 1:
                cur_occ = _erode_2d_8n(cur_occ, c_steps)
            if not cur_occ.any():
                continue
            _place_slice_into_canvas(
                slices,
                z_start + k,
                cur_occ,
                rgb_2d,
                team_2d,
                em_2d,
                mat_2d,
                ox=ox,
                oy=oy,
            )
        return z_start + h

    for oi, op in enumerate(ops):
        op_name = str(op.get("op", op.get("type", ""))).strip().lower()
        solid_op = bool(op.get("solid_interior", part_solid))
        off_xy = op.get("offset_xy") or (0, 0)
        off_x, off_y = int(round(float(off_xy[0]))), int(round(float(off_xy[1])))

        if op_name == "ascii_grid":
            g_occ, g_rgb, g_tm, g_em, g_mat = _rasterize_ascii_grid(
                list(op["grid"]),
                legend,
                mirror_x=bool(op.get("mirror_x", False)),
                mirror_xy=bool(op.get("mirror_xy", False)),
                mirror_center=bool(op.get("mirror_center", False)),
            )
            ox = -int(g_occ.shape[1] // 2) + off_x
            oy = -int(g_occ.shape[0] // 2) + off_y
            z_start = int(op.get("z_start", op.get("z", z_cursor)))
            height = max(1, int(op.get("extrude", op.get("height", op.get("repeat", 1)))))
            z_cursor = _stamp_extruded(
                g_occ, g_rgb, g_tm, g_em, g_mat,
                z_start, height, op.get("taper"), op.get("chamfer"),
                ox, oy, solid_op,
            )

        elif op_name == "extrude":
            height = max(1, int(op.get("height", op.get("extrude", 1))))
            z_start = int(op.get("z_start", op.get("z", z_cursor)))
            if op.get("grid"):
                g_occ, g_rgb, g_tm, g_em, g_mat = _rasterize_ascii_grid(
                    list(op["grid"]),
                    legend,
                    mirror_x=bool(op.get("mirror_x", False)),
                    mirror_xy=bool(op.get("mirror_xy", False)),
                    mirror_center=bool(op.get("mirror_center", False)),
                )
                ox = -int(g_occ.shape[1] // 2) + off_x
                oy = -int(g_occ.shape[0] // 2) + off_y
                z_cursor = _stamp_extruded(
                    g_occ, g_rgb, g_tm, g_em, g_mat,
                    z_start, height, op.get("taper"), op.get("chamfer"),
                    ox, oy, solid_op,
                )
            elif op.get("rect"):
                x0, y0, x1, y1 = (int(v) for v in op["rect"][:4])
                if x1 <= x0:
                    x1 = x0 + 1
                if y1 <= y0:
                    y1 = y0 + 1
                rw, rd = x1 - x0, y1 - y0
                col = _parse_color_u8(op.get("color", "#6e7681"))
                g_occ = np.ones((rd, rw), dtype=bool)
                g_rgb = np.broadcast_to(np.asarray(col, dtype=np.uint8), (rd, rw, 3)).copy()
                g_tm = np.full((rd, rw), float(max(0.0, min(1.0, float(op.get("team", 0.0))))), dtype=np.float32)
                g_em = np.full((rd, rw), float(max(0.0, min(1.0, float(op.get("emissive", 0.0))))), dtype=np.float32)
                mid_v = int(op["material_id"]) if op.get("material_id") is not None else -1
                g_mat = np.full((rd, rw), mid_v, dtype=np.int16)
                z_cursor = _stamp_extruded(
                    g_occ, g_rgb, g_tm, g_em, g_mat,
                    z_start, height, op.get("taper"), op.get("chamfer"),
                    x0 + off_x, y0 + off_y, solid_op,
                )
            elif op.get("copy_prev") and slices:
                prev_z = max(slices.keys())
                prev = slices[prev_z]
                z_cursor = _stamp_extruded(
                    prev["occ"].copy(), prev["rgb"].copy(), prev["team"].copy(),
                    prev["em"].copy(), prev["mat"].copy(),
                    prev_z + 1, height, op.get("taper"), op.get("chamfer"),
                    int(prev["x0"]) + off_x, int(prev["y0"]) + off_y, solid_op,
                )

        elif op_name in ("taper", "chamfer"):
            if op.get("grid"):
                g_occ, g_rgb, g_tm, g_em, g_mat = _rasterize_ascii_grid(
                    list(op["grid"]),
                    legend,
                    mirror_x=bool(op.get("mirror_x", False)),
                    mirror_xy=bool(op.get("mirror_xy", False)),
                    mirror_center=bool(op.get("mirror_center", False)),
                )
                ox = -int(g_occ.shape[1] // 2) + off_x
                oy = -int(g_occ.shape[0] // 2) + off_y
                height = max(1, int(op.get("height", op.get("extrude", 2))))
                z_start = int(op.get("z_start", op.get("z", z_cursor)))
                t_val = op.get("inset", op.get("taper", 1)) if op_name == "taper" else None
                c_val = op.get("steps", op.get("chamfer", 1)) if op_name == "chamfer" else op.get("chamfer")
                z_cursor = _stamp_extruded(
                    g_occ, g_rgb, g_tm, g_em, g_mat,
                    z_start, height, t_val, c_val, ox, oy, solid_op,
                )
            elif slices:
                top_z = max(slices.keys())
                top = slices[top_z]
                steps = max(1, int(op.get("steps", op.get("inset", op.get("chamfer", 1)))))
                if op_name == "chamfer":
                    top["occ"] = _erode_2d_8n(top["occ"], steps)
                else:
                    height = int(op.get("height", op.get("extrude", 0)))
                    if height > 0:
                        z_cursor = _stamp_extruded(
                            top["occ"].copy(), top["rgb"].copy(), top["team"].copy(),
                            top["em"].copy(), top["mat"].copy(),
                            top_z + 1, height, steps, op.get("chamfer"),
                            int(top["x0"]) + off_x, int(top["y0"]) + off_y, solid_op,
                        )
                    else:
                        top["occ"] = _erode_2d_4n(top["occ"], steps)

        elif op_name == "loft":
            ga = list(op.get("grid_a", op.get("from")))
            gb = list(op.get("grid_b", op.get("to")))
            oa, ra, ta, ea, ma = _rasterize_ascii_grid(
                ga, legend,
                mirror_x=bool(op.get("mirror_x", False)),
                mirror_xy=bool(op.get("mirror_xy", False)),
                mirror_center=bool(op.get("mirror_center", False)),
            )
            ob, rb, tb, eb, mb = _rasterize_ascii_grid(
                gb, legend,
                mirror_x=bool(op.get("mirror_x", False)),
                mirror_xy=bool(op.get("mirror_xy", False)),
                mirror_center=bool(op.get("mirror_center", False)),
            )
            if solid_op:
                _fill_solid_interior_2d(oa, ra, ma, part_int_rgb)
                _fill_solid_interior_2d(ob, rb, mb, part_int_rgb)
            td = max(oa.shape[0], ob.shape[0])
            tw = max(oa.shape[1], ob.shape[1])
            oa_p = _center_pad_2d(oa, td, tw, False)
            ob_p = _center_pad_2d(ob, td, tw, False)
            ra_p = _center_pad_2d(ra, td, tw, 0)
            rb_p = _center_pad_2d(rb, td, tw, 0)
            ta_p = _center_pad_2d(ta, td, tw, 0.0)
            tb_p = _center_pad_2d(tb, td, tw, 0.0)
            ea_p = _center_pad_2d(ea, td, tw, 0.0)
            eb_p = _center_pad_2d(eb, td, tw, 0.0)
            ma_p = _center_pad_2d(ma, td, tw, -1)
            mb_p = _center_pad_2d(mb, td, tw, -1)

            sdf_a = _signed_distance_2d(oa_p)
            sdf_b = _signed_distance_2d(ob_p)
            zh = max(1, int(op.get("z_height", op.get("height", op.get("extrude", 4)))))
            z_start = int(op.get("z_start", op.get("z", z_cursor)))
            ox = -int(tw // 2) + off_x
            oy = -int(td // 2) + off_y

            # Fallback fill color for SDF-interpolated border voxels
            col_a = np.round(np.mean(ra_p[oa_p].astype(np.float32), axis=0)).astype(np.uint8) if oa_p.any() else np.array([110, 118, 129], dtype=np.uint8)
            col_b = np.round(np.mean(rb_p[ob_p].astype(np.float32), axis=0)).astype(np.uint8) if ob_p.any() else col_a

            for k in range(zh):
                t = float(k) / float(max(1, zh - 1)) if zh > 1 else 0.0
                interp = (1.0 - t) * sdf_a + t * sdf_b
                l_occ = interp <= 0.0
                if not l_occ.any():
                    continue
                use_b = t >= 0.5
                src_occ = ob_p if use_b else oa_p
                l_rgb = (rb_p if use_b else ra_p).copy()
                l_tm = (tb_p if use_b else ta_p).copy()
                l_em = (eb_p if use_b else ea_p).copy()
                l_mat = (mb_p if use_b else ma_p).copy()
                # Fill voxels created between A and B silhouettes from opposite end or mean color
                missing = l_occ & (~src_occ)
                if missing.any():
                    alt_occ = oa_p if use_b else ob_p
                    take_alt = missing & alt_occ
                    if take_alt.any():
                        l_rgb[take_alt] = (ra_p if use_b else rb_p)[take_alt]
                        l_tm[take_alt] = (ta_p if use_b else tb_p)[take_alt]
                        l_em[take_alt] = (ea_p if use_b else eb_p)[take_alt]
                        l_mat[take_alt] = (ma_p if use_b else mb_p)[take_alt]
                    rem = missing & (~alt_occ)
                    if rem.any():
                        l_rgb[rem] = col_b if use_b else col_a
                        l_mat[rem] = 0
                if solid_op:
                    _fill_solid_interior_2d(l_occ, l_rgb, l_mat, part_int_rgb)
                _place_slice_into_canvas(slices, z_start + k, l_occ, l_rgb, l_tm, l_em, l_mat, ox=ox, oy=oy)
            z_cursor = z_start + zh

        elif op_name in ("cut", "engrave"):
            _apply_cut_or_engrave(
                slices,
                op,
                legend,
                is_engrave=(op_name == "engrave"),
                z_cursor=z_cursor,
            )

    # Assemble tight 3D (Z, D, W) arrays from dynamic Z slice dictionary
    non_empty_zs = [z for z in sorted(slices.keys()) if slices[z]["occ"].any()]
    if not non_empty_zs:
        occ = np.zeros((1, 1, 1), dtype=bool)
        rgb = np.zeros((1, 1, 1, 3), dtype=np.uint8)
        team = np.zeros((1, 1, 1), dtype=np.float32)
        emissive = np.zeros((1, 1, 1), dtype=np.float32)
        mat_ids = np.full((1, 1, 1), -1, dtype=np.int16)
        ix0, iy0, iz0 = 0, 0, 0
    else:
        iz0 = non_empty_zs[0]
        iz1 = non_empty_zs[-1] + 1
        ix0 = min(int(slices[z]["x0"]) for z in non_empty_zs)
        iy0 = min(int(slices[z]["y0"]) for z in non_empty_zs)
        ix1 = max(int(slices[z]["x0"]) + int(slices[z]["occ"].shape[1]) for z in non_empty_zs)
        iy1 = max(int(slices[z]["y0"]) + int(slices[z]["occ"].shape[0]) for z in non_empty_zs)
        Z, D, W = iz1 - iz0, iy1 - iy0, ix1 - ix0
        occ = np.zeros((Z, D, W), dtype=bool)
        rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
        team = np.zeros((Z, D, W), dtype=np.float32)
        emissive = np.zeros((Z, D, W), dtype=np.float32)
        mat_ids = np.full((Z, D, W), -1, dtype=np.int16)

        for z in non_empty_zs:
            e = slices[z]
            lz = z - iz0
            dy = int(e["y0"]) - iy0
            dx = int(e["x0"]) - ix0
            ed, ew = e["occ"].shape
            m = e["occ"]
            occ[lz, dy : dy + ed, dx : dx + ew][m] = True
            rgb[lz, dy : dy + ed, dx : dx + ew][m] = e["rgb"][m]
            team[lz, dy : dy + ed, dx : dx + ew][m] = e["team"][m]
            emissive[lz, dy : dy + ed, dx : dx + ew][m] = e["em"][m]
            mat_ids[lz, dy : dy + ed, dx : dx + ew][m] = e["mat"][m]

    # Thin-run guard (thin_runs >= 2x2): emit structured warning diagnostic if any voxel lacks a 2x2 block
    thin_total = 0
    for lz in range(occ.shape[0]):
        cnt, _ = _detect_thin_runs_2d(occ[lz])
        thin_total += cnt
    if thin_total > 0:
        diagnostics.append(
            _diag(
                "THIN_RUN",
                f"Part '{pid}' has {thin_total} voxel(s) thinner than 2x2 (may drop out at 45 deg).",
                severity="warning",
                part_id=pid,
                op_idx=None,
                count=thin_total,
            )
        )

    floating_cnt = 0
    if occ.any():
        cc_labels, n_cc = label_connected_components_3d(occ, connectivity=26)
        if n_cc > 1:
            counts = np.bincount(cc_labels.ravel())
            counts[0] = 0
            main_cc = int(np.argmax(counts))
            floating_cnt = n_cc - 1
            if drop_floating:
                keep = cc_labels == main_cc
                occ &= keep
                team[~keep] = 0.0
                emissive[~keep] = 0.0
                mat_ids[~keep] = -1
                floating_cnt = 0
            else:
                diagnostics.append(
                    _diag(
                        "FLOATING_COMPONENT",
                        f"Part '{pid}' has {floating_cnt} disconnected voxel component(s).",
                        severity="warning",
                        part_id=pid,
                        count=floating_cnt,
                    )
                )

    # Tighten outer margins while preserving exact pivot_xyz
    if occ.any():
        zs_nz = np.where(occ.any(axis=(1, 2)))[0]
        ys_nz = np.where(occ.any(axis=(0, 2)))[0]
        xs_nz = np.where(occ.any(axis=(0, 1)))[0]
        cz0, cz1 = int(zs_nz[0]), int(zs_nz[-1]) + 1
        cy0, cy1 = int(ys_nz[0]), int(ys_nz[-1]) + 1
        cx0, cx1 = int(xs_nz[0]), int(xs_nz[-1]) + 1
        occ = np.ascontiguousarray(occ[cz0:cz1, cy0:cy1, cx0:cx1])
        rgb = np.ascontiguousarray(rgb[cz0:cz1, cy0:cy1, cx0:cx1])
        team = np.ascontiguousarray(team[cz0:cz1, cy0:cy1, cx0:cx1])
        emissive = np.ascontiguousarray(emissive[cz0:cz1, cy0:cy1, cx0:cx1])
        mat_ids = np.ascontiguousarray(mat_ids[cz0:cz1, cy0:cy1, cx0:cx1])
        ix0 += cx0
        iy0 += cy0
        iz0 += cz0

    piv_x = float(-ix0)
    piv_y = float(-iy0)
    piv_z = 0.0 if ground_to_z0 else float(-iz0)

    # Resolve attach_xyz + optional attach_pin on parent
    att_x, att_y, att_z = _vec3_f(part_spec.get("attach_xyz", (0.0, 0.0, 0.0)))
    attach_pin = part_spec.get("attach_pin")
    if attach_pin and parent_pins and str(attach_pin) in parent_pins:
        pv = parent_pins[str(attach_pin)]
        att_x = float(pv[0]) + att_x
        att_y = float(pv[1]) + att_y
        if len(pv) >= 3:
            att_z = float(pv[2]) + att_z

    # Normalize this part's anchor_pins to [x, y, z] local coordinates
    own_pins: dict[str, list[float]] = {}
    for pk, pval in (part_spec.get("anchor_pins") or {}).items():
        if isinstance(pval, (list, tuple)) and len(pval) >= 2:
            if len(pval) >= 3:
                own_pins[str(pk)] = [float(pval[0]), float(pval[1]), float(pval[2])]
            else:
                own_pins[str(pk)] = [float(pval[0]), float(pval[1]), float(occ.shape[0]) - piv_z]

    tag_ids = np.where(occ, np.int16(0), np.int16(-1))
    cp = CompiledCsgPart(
        part_id=pid,
        parent_id=par_s,
        parent_idx=parent_idx,
        occ=occ,
        rgb=rgb,
        albedo_ao_rgb=None,
        color_tag_ids=tag_ids,
        color_tag_names=[f"{pid}:ply"],
        team_mask=team,
        emissive_mask=emissive,
        material_ids=mat_ids,
        pivot_xyz=(piv_x, piv_y, piv_z),
        attach_xyz=(att_x, att_y, att_z),
        attach_mode=str(part_spec.get("attach_mode", "free")).lower(),
        base_yaw_deg=float(part_spec.get("base_yaw_deg", 0.0)),
        mirror_x=False,
        caster_layer_default=int(part_spec.get("caster_layer_default", 0)),
        floating_components=floating_cnt,
        motion=dict(part_spec.get("motion") or {}),
        recoil=dict(part_spec.get("recoil") or {}),
    )
    return cp, own_pins


def compile_ply_spec(
    spec: dict[str, Any],
    *,
    drop_floating: bool = False,
    strict: bool = True,
    weld_gaps: int = 0,
    weld_max_cells: int = 12,
) -> dict[str, Any]:
    """Compile a `vsply/1` specification into the same internal bundle format as `csg_voxel.compile_csg_spec()`."""
    val = ply_validate(spec)
    if strict and not val["ok"]:
        raise ValueError("Invalid PLY spec:\n  - " + "\n  - ".join(val["errors"]))

    diagnostics: list[dict[str, Any]] = list(val["diagnostics"])
    raw_parts = list(spec.get("parts") or [])
    by_id = {str(p["id"]): p for p in raw_parts if isinstance(p, dict) and p.get("id")}

    # Topological parent -> child ordering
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

    can_dz = float(spec.get("canonical_dz", 1.0))
    root_solid = bool(spec.get("solid_interior", True))
    root_int_rgb = (
        _parse_color_u8(spec["interior_color"])
        if spec.get("interior_color") is not None
        else None
    )
    root_legend = spec.get("legend")

    compiled: list[CompiledCsgPart] = []
    weld_reports: dict[str, Any] = {}
    pins_by_part: dict[str, dict[str, list[float]]] = {}
    for pid in ordered_ids:
        ps = by_id[pid]
        par = ps.get("parent_id")
        par_s = str(par).strip() if par not in (None, "") else None
        pidx = id_to_idx.get(par_s, -1) if par_s else -1
        ground_root = (pidx < 0) and (int(ps.get("caster_layer_default", 0)) == 0)
        cp, own_pins = _compile_ply_part(
            ps,
            root_legend=root_legend,
            root_solid_interior=root_solid,
            root_interior_rgb=root_int_rgb,
            parent_idx=pidx,
            parent_pins=(pins_by_part.get(par_s) if par_s else None),
            ground_to_z0=ground_root,
            drop_floating=(False if int(weld_gaps) in (1, 2) else drop_floating),
            diagnostics=diagnostics,
        )
        if cp.occ.any() and int(weld_gaps) in (1, 2):
            from .csg_voxel import weld_voxel_gaps

            wres = weld_voxel_gaps(
                cp.occ,
                cp.rgb,
                max_gap=int(weld_gaps),
                max_cells=int(weld_max_cells),
                tag_ids=cp.color_tag_ids,
                material_ids=cp.material_ids,
            )
            cp.occ = wres["occ"]
            cp.rgb = wres["rgb"]
            if wres["tag_ids"] is not None:
                cp.color_tag_ids = wres["tag_ids"]
            if wres["material_ids"] is not None:
                cp.material_ids = wres["material_ids"]
            cp.floating_components = int(wres["remaining_islands"])
            weld_reports[pid] = {
                "components_before": wres["components_before"],
                "components_after": wres["components_after"],
                "welded_islands": wres["welded_islands"],
                "remaining_islands": wres["remaining_islands"],
                "bridged_coords": wres["bridged_coords"],
                "detached_origins": wres["detached_origins"],
            }
        compiled.append(cp)
        pins_by_part[pid] = own_pins

    resolve_part_world_transforms(compiled, canonical_dz=can_dz)

    # Structural rig audit (ply2d-derived): FLOATING_PIVOT, GROUND_Z_DETACHED, SIBLING_REST_OVERLAP
    diagnostics.extend(audit_rig_geometry(compiled, canonical_dz=can_dz, role=str(spec.get("role", "any"))))

    # Optional palette lock (exact Oklab snap, matching csg_voxel.py)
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

    # Resolve optional anchor_pin references on sockets
    sockets_out: list[dict[str, Any]] = []
    for raw_s in (spec.get("sockets") or []):
        if not isinstance(raw_s, dict):
            continue
        s = copy.deepcopy(raw_s)
        spid = str(s.get("parent_id", "")).strip()
        spin = s.pop("anchor_pin", None)
        if spin and spid in pins_by_part and str(spin) in pins_by_part[spid]:
            pv = pins_by_part[spid][str(spin)]
            base_off = s.get("local_offset_px", s.get("offset_1x_px", (0.0, 0.0)))
            s["local_offset_px"] = [float(pv[0]) + float(base_off[0]), float(pv[1]) + float(base_off[1])]
            if "local_z_px" not in s and "z_1x_px" not in s and len(pv) >= 3:
                s["local_z_px"] = float(pv[2]) * can_dz
        sockets_out.append(s)

    warn_msgs = [str(d["message"]) for d in diagnostics if d.get("severity") == "warning"]
    err_msgs = [str(d["message"]) for d in diagnostics if d.get("severity") == "error"]

    return {
        "schema": PLY_SCHEMA,
        "validation": {
            "ok": len(err_msgs) == 0,
            "errors": err_msgs,
            "warnings": warn_msgs,
            "diagnostics": diagnostics,
        },
        "errors": err_msgs,
        "warnings": warn_msgs,
        "diagnostics": diagnostics,
        "asset_id": str(spec.get("asset_id", "ply_unit")),
        "canonical_dz": can_dz,
        "default_elev_deg": float(spec.get("default_elev_deg", 42.8)),
        "palette": pal_hex,
        "parts": compiled,
        "sockets": sockets_out,
        "anchor_pins": pins_by_part,
        "clips": [],
        "socket_deltas": [],
        "attach_deltas": [],
        "weld_reports": weld_reports,
    }


def build_vsvox_from_ply(
    spec: dict[str, Any],
    *,
    out_dir: str | None = None,
    asset_id: str | None = None,
    ao_strength: float = 0.35,
    normal_sigma: float = 1.2,
    precompute_df: bool | str = "on",
    has_true_underside: bool = True,
    drop_floating: bool = False,
    strict: bool = True,
    weld_gaps: int = 0,
    weld_max_cells: int = 12,
) -> dict[str, Any]:
    """Validate, compile, and encode a `vsply/1` spec into `.vsvox` bytes (and optionally write files)."""
    bundle = compile_ply_spec(
        spec,
        drop_floating=drop_floating,
        strict=strict,
        weld_gaps=weld_gaps,
        weld_max_cells=weld_max_cells,
    )
    if asset_id:
        bundle["asset_id"] = str(asset_id)
    aid = str(bundle["asset_id"])
    if out_dir is not None:
        aid = _validate_safe_id(aid, "asset_id")
        bundle["asset_id"] = aid
    vsvox_bytes = compiled_csg_to_vsvox_bytes(
        bundle,
        ao_strength=ao_strength,
        normal_sigma=normal_sigma,
        precompute_df=precompute_df,
        has_true_underside=has_true_underside,
    )
    res: dict[str, Any] = {
        "ok": bool(bundle["validation"]["ok"]),
        "asset_id": aid,
        "schema": PLY_SCHEMA,
        "bytes": len(vsvox_bytes),
        "vsvox_bytes": vsvox_bytes,
        "bundle": bundle,
        "errors": list(bundle["errors"]),
        "warnings": list(bundle["warnings"]),
        "diagnostics": list(bundle["diagnostics"]),
    }
    if out_dir is not None:
        from pathlib import Path
        out_p = Path(out_dir).expanduser().resolve()
        vs_target = (out_p / f"{aid}.vsvox").resolve()
        manifest_target = (out_p / f"{aid}.vsvox.json").resolve()
        if not vs_target.is_relative_to(out_p) or not manifest_target.is_relative_to(out_p):
            raise ValueError(f"Refusing PLY output outside out_dir: {aid!r}")
        out_p.mkdir(parents=True, exist_ok=True)
        vs_path = write_vsvox_file(vs_target, vsvox_bytes)
        manifest = write_vsvox_manifest(vs_path, vsvox_bytes)
        res["vsvox_path"] = str(vs_path)
        res["manifest"] = manifest
    return res


def audit_rig_geometry(
    parts: list[Any],
    *,
    canonical_dz: float = 1.0,
    role: str = "any",
    pivot_max_dist: float = 2.5,
) -> list[dict[str, Any]]:
    """Shared structural rig audit (works on `CompiledCsgPart[]` and decoded `.vsvox` part dicts).

    Emits structured warning diagnostics (never mutating `errors: list[str]`):
    - `FLOATING_PIVOT`: child joint pivot detached > 2.5 vox from parent or own geometry, or root pivot
      detached > 2.5 vox outside its own 3D bounding box.
    - `GROUND_Z_DETACHED`: non-aircraft ground-layer asset whose minimum world Z sits outside `[-0.5, +1.5]`.
    - `SIBLING_REST_OVERLAP`: non-parent/child parts overlapping > `max(32, 35% of smaller part voxels)` at rest.
    """
    out: list[dict[str, Any]] = []
    if not parts:
        return out

    can_dz = max(1e-5, float(canonical_dz))
    role_l = str(role or "any").strip().lower()
    n = len(parts)

    def _get(p: Any, key: str, default: Any = None) -> Any:
        if isinstance(p, dict):
            return p.get(key, default)
        return getattr(p, key, default)

    # Normalize per-part descriptors
    pids: list[str] = []
    par_idxs: list[int] = []
    layers: list[int] = []
    occs: list[np.ndarray] = []
    pivs: list[tuple[float, float, float]] = []
    atts: list[tuple[float, float, float]] = []
    byaws: list[float] = []
    is_dict_mode = isinstance(parts[0], dict)

    for i, p in enumerate(parts):
        pid = str(_get(p, "part_id", None) or _get(p, "id", f"part_{i}"))
        pids.append(pid)
        par_idxs.append(int(_get(p, "parent_idx", -1)))
        layers.append(int(_get(p, "caster_layer_default", 0)))
        occs.append(np.asarray(_get(p, "occ"), dtype=bool))
        pv = _get(p, "pivot_xyz", (0.0, 0.0, 0.0))
        pivs.append((float(pv[0]), float(pv[1]), float(pv[2])))
        av = _get(p, "attach_xyz", (0.0, 0.0, 0.0))
        atts.append((float(av[0]), float(av[1]), float(av[2])))
        byaws.append(float(_get(p, "base_yaw_deg", 0.0)))

    # Resolve cumulative world pivot + yaw safely (any part order)
    wpos: list[tuple[float, float, float]] = [(0.0, 0.0, 0.0)] * n
    wyaw: list[float] = [0.0] * n
    done = [False] * n
    visiting = [False] * n

    def _resolve(idx: int) -> None:
        if done[idx] or visiting[idx]:
            return
        visiting[idx] = True
        par = par_idxs[idx]
        ax, ay, az = atts[idx]
        # In decoded .vsvox dicts attach_xyz[2] is already in physical Z; in CompiledCsgPart multiply by can_dz
        az_phys = az if is_dict_mode else (az * can_dz)
        if 0 <= par < n and par != idx:
            _resolve(par)
            rad = math.radians(wyaw[par])
            c, s = math.cos(rad), math.sin(rad)
            wpos[idx] = (
                wpos[par][0] + ax * c - ay * s,
                wpos[par][1] + ax * s + ay * c,
                wpos[par][2] + az_phys,
            )
            wyaw[idx] = wyaw[par] + byaws[idx]
        else:
            wpos[idx] = (ax, ay, az_phys)
            wyaw[idx] = byaws[idx]
        visiting[idx] = False
        done[idx] = True

    for i in range(n):
        _resolve(i)

    # Compute world-space voxel point clouds per part
    world_pts: list[np.ndarray] = []
    world_keys: list[np.ndarray] = []
    for i in range(n):
        occ = occs[i]
        if not occ.any():
            world_pts.append(np.zeros((0, 3), dtype=np.float32))
            world_keys.append(np.zeros((0,), dtype=np.int64))
            continue
        zs, ys, xs = np.nonzero(occ)
        px, py, pz = pivs[i]
        lx = xs.astype(np.float32) - np.float32(px)
        ly = ys.astype(np.float32) - np.float32(py)
        lz = (zs.astype(np.float32) - np.float32(pz)) * np.float32(can_dz)
        rad = math.radians(wyaw[i])
        c, s = np.float32(math.cos(rad)), np.float32(math.sin(rad))
        wx = np.float32(wpos[i][0]) + lx * c - ly * s
        wy = np.float32(wpos[i][1]) + lx * s + ly * c
        wz = np.float32(wpos[i][2]) + lz
        pts = np.stack([wx, wy, wz], axis=-1)
        world_pts.append(pts)
        # Packed integer world-voxel keys for exact sibling overlap
        ix = np.clip(np.rint(wx).astype(np.int64) + 4096, 0, 8191)
        iy = np.clip(np.rint(wy).astype(np.int64) + 4096, 0, 8191)
        iz = np.clip(np.rint(wz).astype(np.int64) + 4096, 0, 8191)
        world_keys.append(np.unique((ix << 26) | (iy << 13) | iz))

    # 1. FLOATING_PIVOT check
    for i in range(n):
        pts = world_pts[i]
        if pts.shape[0] == 0:
            continue
        pv = np.asarray(wpos[i], dtype=np.float32)
        d_own = float(np.sqrt(np.min(np.sum((pts - pv) ** 2, axis=-1))))
        par = par_idxs[i]
        if 0 <= par < n and par != i:
            par_pts = world_pts[par]
            d_par = (
                float(np.sqrt(np.min(np.sum((par_pts - pv) ** 2, axis=-1))))
                if par_pts.shape[0] > 0
                else 0.0
            )
            if d_par > pivot_max_dist or d_own > pivot_max_dist:
                out.append(
                    _diag(
                        "FLOATING_PIVOT",
                        (
                            f"Part '{pids[i]}' joint pivot is detached "
                            f"(dist_parent={d_par:.2f}, dist_own={d_own:.2f} > {pivot_max_dist:.1f} vox)."
                        ),
                        severity="warning",
                        part_id=pids[i],
                        dist_parent=round(d_par, 3),
                        dist_own=round(d_own, 3),
                        limit=pivot_max_dist,
                    )
                )
        else:
            # Root part: allow centered arch / split-limb pivots inside part AABB, flag outside-AABB detachment
            pmin = pts.min(axis=0)
            pmax = pts.max(axis=0)
            dx = max(0.0, float(pmin[0] - pv[0]), float(pv[0] - pmax[0]))
            dy = max(0.0, float(pmin[1] - pv[1]), float(pv[1] - pmax[1]))
            dz = max(0.0, float(pmin[2] - pv[2]), float(pv[2] - pmax[2]))
            d_aabb = math.sqrt(dx * dx + dy * dy + dz * dz)
            if d_aabb > pivot_max_dist:
                out.append(
                    _diag(
                        "FLOATING_PIVOT",
                        f"Root part '{pids[i]}' pivot lies {d_aabb:.2f} vox outside its own AABB (> {pivot_max_dist:.1f}).",
                        severity="warning",
                        part_id=pids[i],
                        dist_aabb=round(d_aabb, 3),
                        dist_own=round(d_own, 3),
                        limit=pivot_max_dist,
                    )
                )

    # 2. GROUND_Z_DETACHED check (non-aircraft assets with ground-layer parts)
    if role_l != "aircraft":
        ground_min_zs = [
            float(world_pts[i][:, 2].min())
            for i in range(n)
            if layers[i] == 0 and world_pts[i].shape[0] > 0
        ]
        if ground_min_zs:
            min_gz = min(ground_min_zs)
            if min_gz > 1.5 or min_gz < -0.5:
                out.append(
                    _diag(
                        "GROUND_Z_DETACHED",
                        f"Ground-layer asset minimum world Z={min_gz:.2f} is outside [-0.5, +1.5] vox ground contact band.",
                        severity="warning",
                        part_id=pids[0],
                        min_world_z=round(min_gz, 3),
                    )
                )

    # 3. SIBLING_REST_OVERLAP check (non-parent/child part pairs)
    for i in range(n):
        ki = world_keys[i]
        if ki.size == 0:
            continue
        for j in range(i + 1, n):
            if par_idxs[i] == j or par_idxs[j] == i:
                continue
            kj = world_keys[j]
            if kj.size == 0:
                continue
            # Fast AABB reject before set intersection
            pi_min, pi_max = world_pts[i].min(axis=0), world_pts[i].max(axis=0)
            pj_min, pj_max = world_pts[j].min(axis=0), world_pts[j].max(axis=0)
            if bool(np.any(pi_max < pj_min - 1.0) or np.any(pj_max < pi_min - 1.0)):
                continue
            ov = int(np.intersect1d(ki, kj, assume_unique=True).size)
            limit = max(32, int(0.35 * min(int(ki.size), int(kj.size))))
            if ov > limit:
                out.append(
                    _diag(
                        "SIBLING_REST_OVERLAP",
                        f"Non-parent parts '{pids[i]}' and '{pids[j]}' overlap by {ov} voxels at rest (limit={limit}).",
                        severity="warning",
                        part_id=pids[i],
                        other_part_id=pids[j],
                        overlap_voxels=ov,
                        limit=limit,
                    )
                )

    return out
