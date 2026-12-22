"""Idempotent sparse Row-RLE voxel slice patch engine (Stage 2.5) for VoxelStack Studio Pro v3.1.

Supports unified canonical 1.0x patching across:
  - 4-view visual-hull pipeline (`four_view`)
  - MagicaVoxel `.vox` pipeline (`vox`)
  - Direct Sculta 3D multi-part GLB/OBJ pipeline (`sculta_3d_glb`)

All operations are pure NumPy + stdlib (zero SciPy dependency).
"""

from __future__ import annotations

import copy
import math
import re
from typing import Any

import numpy as np

from .types import ViewBundle

SCHEMA_VERSION = 2
VALID_OPS = ("E", "A", "C")
_HEX_RE = re.compile(r"^#?([0-9a-fA-F]{6})$")


def _clamp_int(val: Any, lo: int, hi: int, fallback: int = 0) -> int:
    try:
        n = int(round(float(val)))
    except (TypeError, ValueError):
        n = int(fallback)
    return max(lo, min(hi, n))


def _clamp_float(val: Any, lo: float, hi: float, fallback: float = 0.0) -> float:
    try:
        f = float(val)
    except (TypeError, ValueError):
        f = float(fallback)
    if not math.isfinite(f):
        f = float(fallback)
    return max(lo, min(hi, f))


def normalize_hex_color(raw: Any) -> str | None:
    """Normalize a hex color string to lowercase `#rrggbb`, or return None."""
    if not isinstance(raw, str):
        return None
    m = _HEX_RE.match(raw.strip())
    if not m:
        return None
    return f"#{m.group(1).lower()}"


def parse_hex_rgb_f32(hex_str: str | None) -> tuple[float, float, float] | None:
    """Parse `#rrggbb` into float32-compatible RGB tuple in [0.0, 1.0]."""
    norm = normalize_hex_color(hex_str)
    if norm is None:
        return None
    r = int(norm[1:3], 16) / 255.0
    g = int(norm[3:5], 16) / 255.0
    b = int(norm[5:7], 16) / 255.0
    return (float(r), float(g), float(b))


def format_hex_rgb(r: int | float, g: int | float, b: int | float) -> str:
    """Format 0..255 RGB channels as lowercase `#rrggbb`."""
    ri = max(0, min(255, int(round(float(r)))))
    gi = max(0, min(255, int(round(float(g)))))
    bi = max(0, min(255, int(round(float(b)))))
    return f"#{ri:02x}{gi:02x}{bi:02x}"


def _normalize_view_offsets_4(raw: Any) -> list[list[int]]:
    out = [[0, 0], [0, 0], [0, 0], [0, 0]]
    if isinstance(raw, (list, tuple)):
        for idx in range(min(4, len(raw))):
            item = raw[idx]
            if isinstance(item, (list, tuple)) and len(item) >= 2:
                out[idx] = [_clamp_int(item[0], -2048, 2048, 0), _clamp_int(item[1], -2048, 2048, 0)]
    return out


def normalize_preflight_sig(raw: Any) -> dict[str, Any] | None:
    """Normalize a canonical preflight grid fingerprint dictionary."""
    if not isinstance(raw, dict):
        return None
    try:
        orig_w = max(1, int(raw.get("orig_w", 0) or 0))
        orig_d = max(1, int(raw.get("orig_d", 0) or 0))
        orig_h = max(1, int(raw.get("orig_h", 0) or 0))
    except (TypeError, ValueError):
        return None
    if orig_w <= 0 or orig_d <= 0 or orig_h <= 0:
        return None
    side_nose_raw = str(raw.get("side_nose", "left")).strip().lower()
    return {
        "orig_w": orig_w,
        "orig_d": orig_d,
        "orig_h": orig_h,
        "clean_bg": bool(raw.get("clean_bg", False)),
        "side_nose": "right" if side_nose_raw == "right" else "left",
        "auto_align_fb": bool(raw.get("auto_align_fb", False)),
        "view_offsets": _normalize_view_offsets_4(raw.get("view_offsets")),
    }


def compute_preflight_sig(
    vb: ViewBundle,
    overrides: dict[str, Any] | None,
    preset: dict[str, Any] | None,
) -> dict[str, Any]:
    """Compute canonical preflight grid fingerprint for a build."""
    ov = overrides if isinstance(overrides, dict) else {}
    pr = preset if isinstance(preset, dict) else {}
    pf = ov.get("preflight") if isinstance(ov.get("preflight"), dict) else {}
    side_nose_raw = str(pf.get("side_nose", pr.get("side_nose", "left"))).strip().lower()
    return {
        "orig_w": max(1, int(getattr(vb, "orig_W", getattr(vb, "W", 1)))),
        "orig_d": max(1, int(getattr(vb, "orig_D", getattr(vb, "D", 1)))),
        "orig_h": max(1, int(getattr(vb, "orig_H", getattr(vb, "H", 1)))),
        "clean_bg": bool(pf.get("clean_bg", pr.get("clean_bg", False))),
        "side_nose": "right" if side_nose_raw == "right" else "left",
        "auto_align_fb": bool(pf.get("auto_align_fb", pr.get("auto_align_fb", False))),
        "view_offsets": _normalize_view_offsets_4(pf.get("view_offsets")),
    }


def evaluate_preflight_sig(
    saved_sig: dict[str, Any] | None,
    current_sig: dict[str, Any],
) -> dict[str, Any]:
    """Compare saved patch fingerprint vs current build fingerprint without silent mutation.

    Returns:
      state: "match" | "mismatch_offset" | "mismatch_grid"
      delta_xy: [dx, dy] when state == "mismatch_offset", else [0, 0]
    """
    cur = normalize_preflight_sig(current_sig)
    if cur is None:
        return {"state": "match", "delta_xy": [0, 0], "saved_sig": None, "current_sig": None}
    sav = normalize_preflight_sig(saved_sig)
    if sav is None:
        return {"state": "match", "delta_xy": [0, 0], "saved_sig": None, "current_sig": cur}

    if sav == cur:
        return {"state": "match", "delta_xy": [0, 0], "saved_sig": sav, "current_sig": cur}

    same_core = (
        sav["orig_w"] == cur["orig_w"]
        and sav["orig_d"] == cur["orig_d"]
        and sav["orig_h"] == cur["orig_h"]
        and sav["clean_bg"] == cur["clean_bg"]
        and sav["side_nose"] == cur["side_nose"]
        and sav["auto_align_fb"] == cur["auto_align_fb"]
        and sav["view_offsets"][1:] == cur["view_offsets"][1:]
    )
    if same_core:
        dx = int(cur["view_offsets"][0][0]) - int(sav["view_offsets"][0][0])
        dy = int(cur["view_offsets"][0][1]) - int(sav["view_offsets"][0][1])
        return {
            "state": "mismatch_offset",
            "delta_xy": [dx, dy],
            "saved_sig": sav,
            "current_sig": cur,
        }

    return {
        "state": "mismatch_grid",
        "delta_xy": [0, 0],
        "saved_sig": sav,
        "current_sig": cur,
    }


def _normalize_row_runs(
    raw_runs: Any,
    ref_w: int,
) -> list[list[Any]]:
    """Resolve overlapping runs via last-write-wins final-state map, sort, and merge adjacent identical runs."""
    if not isinstance(raw_runs, (list, tuple)) or ref_w <= 0:
        return []

    # Final-state per x coordinate (last-write-wins ensures strict idempotency)
    cells: dict[int, tuple[str, str | None, str | None]] = {}
    for run in raw_runs:
        if not isinstance(run, (list, tuple)) or len(run) < 3:
            continue
        try:
            x_start = int(run[0])
            count = int(run[1])
        except (TypeError, ValueError):
            continue
        if count <= 0:
            continue
        op = str(run[2] or "").strip().upper()
        if op not in VALID_OPS:
            continue

        raw_hex = run[3] if len(run) >= 4 else None
        raw_part = run[4] if len(run) >= 5 else None

        hex_val: str | None = None
        if op == "C":
            hex_val = normalize_hex_color(raw_hex)
            if hex_val is None:
                op = "A"
        part_val: str | None = None
        if op in ("A", "C") and raw_part is not None:
            p_str = str(raw_part).strip()
            part_val = p_str if p_str else None

        x0 = max(0, x_start)
        x1 = min(ref_w, x_start + count)
        if x1 <= x0:
            continue
        state = (op, hex_val, part_val)
        for x in range(x0, x1):
            cells[x] = state

    if not cells:
        return []

    xs = sorted(cells.keys())
    out: list[list[Any]] = []
    cur_x0 = xs[0]
    cur_cnt = 1
    cur_state = cells[cur_x0]
    for x in xs[1:]:
        st = cells[x]
        if x == cur_x0 + cur_cnt and st == cur_state:
            cur_cnt += 1
        else:
            out.append([cur_x0, cur_cnt, cur_state[0], cur_state[1], cur_state[2]])
            cur_x0 = x
            cur_cnt = 1
            cur_state = st
    out.append([cur_x0, cur_cnt, cur_state[0], cur_state[1], cur_state[2]])
    return out


def normalize_slice_patches(raw: Any) -> dict[str, Any] | None:
    """Validate and canonicalize sparse Row-RLE slice_patches (version=2). Returns None if empty."""
    if not isinstance(raw, dict):
        return None

    raw_grid = raw.get("ref_grid")
    if not isinstance(raw_grid, (list, tuple)) or len(raw_grid) < 3:
        return None
    try:
        ref_w = max(1, int(raw_grid[0]))
        ref_d = max(1, int(raw_grid[1]))
        ref_z = max(1, int(raw_grid[2]))
    except (TypeError, ValueError):
        return None

    raw_slices = raw.get("slices")
    if not isinstance(raw_slices, (list, tuple)) or len(raw_slices) == 0:
        return None

    # Deduplicate slices sharing identical (z0_norm, z1_norm, layer_id) using last-write-wins per (y, x)
    merged_map: dict[tuple[float, float, str | None], dict[str, Any]] = {}
    for sl in raw_slices:
        if not isinstance(sl, dict):
            continue
        raw_rows = sl.get("rows")
        if not isinstance(raw_rows, dict) or not raw_rows:
            continue

        ref_z_idx_raw = sl.get("ref_z_idx")
        try:
            ref_z_idx = int(ref_z_idx_raw) if ref_z_idx_raw is not None else None
        except (TypeError, ValueError):
            ref_z_idx = None

        z0_raw = sl.get("z0_norm")
        z1_raw = sl.get("z1_norm")
        if z0_raw is not None and z1_raw is not None:
            z0_norm = _clamp_float(z0_raw, 0.0, 1.0, 0.0)
            z1_norm = _clamp_float(z1_raw, z0_norm, 1.0, min(1.0, z0_norm + (1.0 / float(ref_z))))
        elif ref_z_idx is not None:
            idx_c = max(0, min(ref_z - 1, ref_z_idx))
            z0_norm = idx_c / float(ref_z)
            z1_norm = (idx_c + 1) / float(ref_z)
            ref_z_idx = idx_c
        else:
            continue

        if ref_z_idx is None:
            mid = 0.5 * (z0_norm + z1_norm)
            ref_z_idx = max(0, min(ref_z - 1, int(math.floor(mid * float(ref_z)))))

        raw_layer_id = sl.get("layer_id")
        layer_id = str(raw_layer_id).strip() if raw_layer_id is not None and str(raw_layer_id).strip() else None

        z0_key = round(z0_norm, 8)
        z1_key = round(z1_norm, 8)
        skey = (z0_key, z1_key, layer_id)
        entry = merged_map.get(skey)
        if entry is None:
            entry = {
                "z0_norm": z0_key,
                "z1_norm": z1_key,
                "ref_z_idx": int(ref_z_idx),
                "layer_id": layer_id,
                "rows_raw": {},
            }
            merged_map[skey] = entry
        else:
            entry["ref_z_idx"] = int(ref_z_idx)

        rows_raw: dict[int, list[Any]] = entry["rows_raw"]
        for y_key, runs in raw_rows.items():
            try:
                y = int(y_key)
            except (TypeError, ValueError):
                continue
            if y < 0 or y >= ref_d or not isinstance(runs, (list, tuple)):
                continue
            rows_raw.setdefault(y, []).extend(runs)

    norm_slices: list[dict[str, Any]] = []
    for skey in sorted(merged_map.keys(), key=lambda k: (k[0], k[1], k[2] or "")):
        entry = merged_map[skey]
        norm_rows: dict[str, list[list[Any]]] = {}
        for y in sorted(entry["rows_raw"].keys()):
            r_norm = _normalize_row_runs(entry["rows_raw"][y], ref_w)
            if r_norm:
                norm_rows[str(y)] = r_norm
        if norm_rows:
            norm_slices.append(
                {
                    "z0_norm": entry["z0_norm"],
                    "z1_norm": entry["z1_norm"],
                    "ref_z_idx": entry["ref_z_idx"],
                    "layer_id": entry["layer_id"],
                    "rows": norm_rows,
                }
            )

    if not norm_slices:
        return None

    return {
        "version": SCHEMA_VERSION,
        "ref_grid": [ref_w, ref_d, ref_z],
        "preflight_sig": normalize_preflight_sig(raw.get("preflight_sig")),
        "slices": norm_slices,
    }


def resolve_target_z_indices(z0_norm: float, z1_norm: float, target_z: int) -> list[int]:
    """Map physical Z interval [z0_norm, z1_norm) onto target_z slice indices bidirectionally.

    - Upsampling (target_z >= ref_z): applies to every slice k whose center (k + 0.5) / target_z
      lies inside [z0_norm, z1_norm), preventing horizontal dust stripes.
    - Downsampling (target_z < ref_z): guarantees at least the nearest slice index
      clamp(floor(0.5 * (z0 + z1) * target_z), 0, target_z - 1) so patches never vanish.
    """
    tz = int(target_z)
    if tz <= 0:
        return []
    z0 = max(0.0, min(1.0, float(z0_norm)))
    z1 = max(z0, min(1.0, float(z1_norm)))
    eps = 1e-9
    hits = [k for k in range(tz) if (z0 - eps) <= ((k + 0.5) / float(tz)) < (z1 - eps)]
    if not hits:
        mid = 0.5 * (z0 + z1)
        k_near = max(0, min(tz - 1, int(math.floor(mid * float(tz)))))
        hits = [k_near]
    return hits


def migrate_slice_patches_to_ref_z(
    patches: dict[str, Any] | None,
    target_z: int,
) -> dict[str, Any] | None:
    """Remap existing sparse slice patches into a new ref_Z binning."""
    norm = normalize_slice_patches(patches)
    if norm is None:
        return None
    tz = max(1, int(target_z))
    ref_w, ref_d, old_z = norm["ref_grid"]
    if old_z == tz:
        return copy.deepcopy(norm)

    bins: dict[tuple[int, str | None], dict[int, list[Any]]] = {}
    for sl in norm["slices"]:
        if sl.get("layer_id") is not None:
            continue
        targets = resolve_target_z_indices(sl["z0_norm"], sl["z1_norm"], tz)
        for k in targets:
            bkey = (k, sl.get("layer_id"))
            b_rows = bins.setdefault(bkey, {})
            for y_str, runs in sl["rows"].items():
                y = int(y_str)
                b_rows.setdefault(y, []).extend(runs)

    new_slices: list[dict[str, Any]] = []
    for (k, layer_id) in sorted(bins.keys(), key=lambda t: (t[0], t[1] or "")):
        rows_out = {
            str(y): runs
            for y, runs in sorted(bins[(k, layer_id)].items())
            if runs
        }
        if rows_out:
            new_slices.append(
                {
                    "z0_norm": round(k / float(tz), 8),
                    "z1_norm": round((k + 1) / float(tz), 8),
                    "ref_z_idx": int(k),
                    "layer_id": layer_id,
                    "rows": rows_out,
                }
            )

    return normalize_slice_patches(
        {
            "version": SCHEMA_VERSION,
            "ref_grid": [ref_w, ref_d, tz],
            "preflight_sig": copy.deepcopy(norm["preflight_sig"]),
            "slices": new_slices,
        }
    )


def shift_slice_patches(
    patches: dict[str, Any] | None,
    dx: int,
    dy: int,
    new_sig: dict[str, Any] | None = None,
) -> dict[str, Any] | None:
    """Explicitly shift all canonical (x, y) patch runs by (dx, dy) after TOP view_offset change."""
    norm = normalize_slice_patches(patches)
    if norm is None:
        return None
    ref_w, ref_d, ref_z = norm["ref_grid"]
    ix = int(round(dx))
    iy = int(round(dy))

    new_slices: list[dict[str, Any]] = []
    for sl in norm["slices"]:
        shifted_rows: dict[str, list[list[Any]]] = {}
        for y_str, runs in sl["rows"].items():
            ny = int(y_str) + iy
            if ny < 0 or ny >= ref_d:
                continue
            out_runs: list[list[Any]] = []
            for run in runs:
                x0, cnt, op, hex_val, part_val = run
                nx0 = x0 + ix
                nx1 = min(ref_w, nx0 + cnt)
                cx0 = max(0, nx0)
                if nx1 > cx0:
                    out_runs.append([cx0, nx1 - cx0, op, hex_val, part_val])
            if out_runs:
                shifted_rows[str(ny)] = out_runs
        if shifted_rows:
            new_slices.append(
                {
                    "z0_norm": sl["z0_norm"],
                    "z1_norm": sl["z1_norm"],
                    "ref_z_idx": sl["ref_z_idx"],
                    "layer_id": sl["layer_id"],
                    "rows": shifted_rows,
                }
            )

    sig = normalize_preflight_sig(new_sig) if new_sig is not None else copy.deepcopy(norm["preflight_sig"])
    return normalize_slice_patches(
        {
            "version": SCHEMA_VERSION,
            "ref_grid": [ref_w, ref_d, ref_z],
            "preflight_sig": sig,
            "slices": new_slices,
        }
    )


def rescale_slice_patches(
    patches: dict[str, Any] | None,
    new_w: int,
    new_d: int,
    new_z: int,
    new_sig: dict[str, Any] | None = None,
) -> dict[str, Any] | None:
    """Proportionally rescale canonical (x, y) coordinates via NEAREST and migrate Z to new_z."""
    norm = normalize_slice_patches(patches)
    if norm is None:
        return None
    old_w, old_d, _old_z = norm["ref_grid"]
    tw = max(1, int(new_w))
    td = max(1, int(new_d))
    tz = max(1, int(new_z))

    yi = np.clip((np.arange(td, dtype=np.int64) * old_d) // td, 0, old_d - 1)
    xi = np.clip((np.arange(tw, dtype=np.int64) * old_w) // tw, 0, old_w - 1)

    rescaled_slices: list[dict[str, Any]] = []
    for sl in norm["slices"]:
        # Decode canonical slice onto small (old_d, old_w) grid only for touched rows
        old_op = np.zeros((old_d, old_w), dtype=np.int8)
        old_meta: dict[tuple[int, int], tuple[str, str | None, str | None]] = {}
        for y_str, runs in sl["rows"].items():
            y = int(y_str)
            for x0, cnt, op, hex_val, part_val in runs:
                code = 1 if op == "E" else (2 if op == "A" else 3)
                old_op[y, x0 : x0 + cnt] = code
                for x in range(x0, x0 + cnt):
                    old_meta[(y, x)] = (op, hex_val, part_val)

        if not old_op.any():
            continue

        new_op = old_op[yi[:, None], xi[None, :]]
        rows_out: dict[str, list[list[Any]]] = {}
        nz_ys = np.nonzero(new_op.any(axis=1))[0]
        for ny in nz_ys:
            oy = int(yi[ny])
            nz_xs = np.nonzero(new_op[ny] > 0)[0]
            runs_y: list[list[Any]] = []
            for nx in nz_xs:
                ox = int(xi[nx])
                st = old_meta.get((oy, ox))
                if st is not None:
                    runs_y.append([int(nx), 1, st[0], st[1], st[2]])
            if runs_y:
                rows_out[str(int(ny))] = runs_y

        if rows_out:
            rescaled_slices.append(
                {
                    "z0_norm": sl["z0_norm"],
                    "z1_norm": sl["z1_norm"],
                    "ref_z_idx": sl["ref_z_idx"],
                    "layer_id": sl["layer_id"],
                    "rows": rows_out,
                }
            )

    sig = normalize_preflight_sig(new_sig) if new_sig is not None else copy.deepcopy(norm["preflight_sig"])
    shifted = normalize_slice_patches(
        {
            "version": SCHEMA_VERSION,
            "ref_grid": [tw, td, norm["ref_grid"][2]],
            "preflight_sig": sig,
            "slices": rescaled_slices,
        }
    )
    return migrate_slice_patches_to_ref_z(shifted, tz)


def _rasterize_slice_to_working(
    slice_dict: dict[str, Any],
    ref_w: int,
    ref_d: int,
    work_w: int,
    work_d: int,
) -> tuple[np.ndarray, np.ndarray, list[tuple[int, int, int, str | None]]]:
    """Rasterize one canonical RLE slice onto working (work_d, work_w) via exact NEAREST mapping.

    Returns:
      op_2d: uint8 (work_d, work_w) with 0=none, 1=E, 2=A, 3=C
      rgb_2d: float32 (work_d, work_w, 3) in [0, 1] for op==3
      add_part_entries: list of (y, x, op_code, target_part_id) for op in (2, 3)
    """
    can_op = np.zeros((ref_d, ref_w), dtype=np.uint8)
    can_rgb = np.zeros((ref_d, ref_w, 3), dtype=np.float32)
    can_part_map: dict[tuple[int, int], str] = {}

    for y_str, runs in slice_dict["rows"].items():
        y = int(y_str)
        if y < 0 or y >= ref_d:
            continue
        for run in runs:
            x0, cnt, op, hex_val, part_val = run
            x1 = min(ref_w, x0 + cnt)
            cx0 = max(0, x0)
            if x1 <= cx0:
                continue
            if op == "E":
                can_op[y, cx0:x1] = 1
            elif op == "A":
                can_op[y, cx0:x1] = 2
                if part_val:
                    for x in range(cx0, x1):
                        can_part_map[(y, x)] = part_val
            elif op == "C":
                rgb = parse_hex_rgb_f32(hex_val)
                if rgb is not None:
                    can_op[y, cx0:x1] = 3
                    can_rgb[y, cx0:x1, 0] = rgb[0]
                    can_rgb[y, cx0:x1, 1] = rgb[1]
                    can_rgb[y, cx0:x1, 2] = rgb[2]
                else:
                    can_op[y, cx0:x1] = 2
                if part_val:
                    for x in range(cx0, x1):
                        can_part_map[(y, x)] = part_val

    if ref_d == work_d and ref_w == work_w:
        op_2d = can_op
        rgb_2d = can_rgb
        ay, ax = np.nonzero(op_2d >= 2)
        add_entries = [
            (int(y), int(x), int(op_2d[y, x]), can_part_map.get((int(y), int(x))))
            for y, x in zip(ay.tolist(), ax.tolist())
        ]
        return op_2d, rgb_2d, add_entries

    yi = np.clip((np.arange(work_d, dtype=np.int64) * ref_d) // work_d, 0, ref_d - 1)
    xi = np.clip((np.arange(work_w, dtype=np.int64) * ref_w) // work_w, 0, ref_w - 1)
    op_2d = can_op[yi[:, None], xi[None, :]]
    rgb_2d = can_rgb[yi[:, None], xi[None, :]]

    ay, ax = np.nonzero(op_2d >= 2)
    add_entries: list[tuple[int, int, int, str | None]] = []
    if ay.size > 0:
        for wy, wx in zip(ay.tolist(), ax.tolist()):
            oy = int(yi[wy])
            ox = int(xi[wx])
            add_entries.append((wy, wx, int(op_2d[wy, wx]), can_part_map.get((oy, ox))))

    return op_2d, rgb_2d, add_entries


def apply_slice_patches_single(
    occ: np.ndarray,
    patches: dict[str, Any] | None,
    orig_w: int,
    orig_d: int,
    current_sig: dict[str, Any] | None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, dict[str, Any]]:
    """Apply canonical sparse Row-RLE patches to a single (Z, D, W) occupancy volume.

    Returns:
      (occ_out, auto_add_mask, color_override_mask, color_override_rgb, patch_status)
    """
    occ_in = np.asarray(occ, dtype=bool)
    Z, D, W = occ_in.shape
    auto_add = np.zeros((Z, D, W), dtype=bool)
    col_mask = np.zeros((Z, D, W), dtype=bool)
    col_rgb = np.zeros((Z, D, W, 3), dtype=np.float32)

    norm = normalize_slice_patches(patches)
    if norm is None:
        return occ_in.copy(), auto_add, col_mask, col_rgb, {
            "state": "none",
            "delta_xy": [0, 0],
            "applied_slices": 0,
            "patch_count": 0,
        }

    sig_check = evaluate_preflight_sig(norm.get("preflight_sig"), current_sig or {})
    if sig_check["state"] != "match":
        return occ_in.copy(), auto_add, col_mask, col_rgb, {
            "state": sig_check["state"],
            "delta_xy": sig_check["delta_xy"],
            "saved_sig": sig_check["saved_sig"],
            "current_sig": sig_check["current_sig"],
            "applied_slices": 0,
            "patch_count": len(norm["slices"]),
        }

    occ_out = occ_in.copy()
    ref_w, ref_d, _ref_z = norm["ref_grid"]
    applied_slices: set[int] = set()

    for sl in norm["slices"]:
        if sl.get("layer_id") is not None:
            continue
        target_zs = resolve_target_z_indices(sl["z0_norm"], sl["z1_norm"], Z)
        if not target_zs:
            continue
        op_2d, rgb_2d, _ = _rasterize_slice_to_working(sl, ref_w, ref_d, W, D)
        m_e = op_2d == 1
        m_a = op_2d == 2
        m_c = op_2d == 3
        if not (m_e.any() or m_a.any() or m_c.any()):
            continue

        for z in target_zs:
            applied_slices.add(z)
            if m_e.any():
                occ_out[z, m_e] = False
                auto_add[z, m_e] = False
                col_mask[z, m_e] = False
                col_rgb[z, m_e] = 0.0
            if m_a.any():
                occ_out[z, m_a] = True
                auto_add[z, m_a] = True
                col_mask[z, m_a] = False
                col_rgb[z, m_a] = 0.0
            if m_c.any():
                occ_out[z, m_c] = True
                auto_add[z, m_c] = False
                col_mask[z, m_c] = True
                col_rgb[z, m_c] = rgb_2d[m_c]

    return occ_out, auto_add, col_mask, col_rgb, {
        "state": "match",
        "delta_xy": [0, 0],
        "saved_sig": sig_check["saved_sig"],
        "current_sig": sig_check["current_sig"],
        "applied_slices": len(applied_slices),
        "patch_count": len(norm["slices"]),
    }


def _find_owner_part_for_voxel(
    z: int,
    y: int,
    x: int,
    target_part_id: str | None,
    pre_part_occ: dict[str, np.ndarray],
    part_order: list[str],
    shape: tuple[int, int, int],
) -> str:
    """Resolve exactly one owning part for an added voxel in multi-part Sculta 3D volumes."""
    if target_part_id and target_part_id in pre_part_occ:
        return target_part_id

    for pid in part_order:
        if pre_part_occ[pid][z, y, x]:
            return pid

    Z, D, W = shape
    # 6-connected immediate neighbors first
    offsets_6 = (
        (-1, 0, 0), (1, 0, 0),
        (0, -1, 0), (0, 1, 0),
        (0, 0, -1), (0, 0, 1),
    )
    for dz, dy, dx in offsets_6:
        nz, ny, nx = z + dz, y + dy, x + dx
        if 0 <= nz < Z and 0 <= ny < D and 0 <= nx < W:
            for pid in part_order:
                if pre_part_occ[pid][nz, ny, nx]:
                    return pid

    # 26-connected neighbors fallback
    for dz in (-1, 0, 1):
        nz = z + dz
        if nz < 0 or nz >= Z:
            continue
        for dy in (-1, 0, 1):
            ny = y + dy
            if ny < 0 or ny >= D:
                continue
            for dx in (-1, 0, 1):
                if dz == 0 and dy == 0 and dx == 0:
                    continue
                nx = x + dx
                if 0 <= nx < W:
                    for pid in part_order:
                        if pre_part_occ[pid][nz, ny, nx]:
                            return pid

    if "base_hull" in pre_part_occ:
        return "base_hull"
    return part_order[0]


def apply_slice_patches_multipart(
    part_occ_map: dict[str, np.ndarray],
    part_order: list[str],
    patches: dict[str, Any] | None,
    orig_w: int,
    orig_d: int,
    current_sig: dict[str, Any] | None,
) -> tuple[
    dict[str, np.ndarray],
    dict[str, np.ndarray],
    dict[str, np.ndarray],
    dict[str, np.ndarray],
    dict[str, Any],
]:
    """Apply slice patches across multi-part Sculta 3D grids (erase ALL, add strictly ONE owner).

    Returns:
      (patched_occ_by_part, auto_add_by_part, col_mask_by_part, col_rgb_by_part, patch_status)
    """
    if not part_order:
        return part_occ_map, {}, {}, {}, {"state": "none", "delta_xy": [0, 0], "applied_slices": 0, "patch_count": 0}

    sample = part_occ_map[part_order[0]]
    Z, D, W = sample.shape
    patched_occ = {pid: np.asarray(part_occ_map[pid], dtype=bool).copy() for pid in part_order}
    auto_add_by = {pid: np.zeros((Z, D, W), dtype=bool) for pid in part_order}
    col_mask_by = {pid: np.zeros((Z, D, W), dtype=bool) for pid in part_order}
    col_rgb_by = {pid: np.zeros((Z, D, W, 3), dtype=np.float32) for pid in part_order}

    norm = normalize_slice_patches(patches)
    if norm is None:
        return patched_occ, auto_add_by, col_mask_by, col_rgb_by, {
            "state": "none",
            "delta_xy": [0, 0],
            "applied_slices": 0,
            "patch_count": 0,
        }

    sig_check = evaluate_preflight_sig(norm.get("preflight_sig"), current_sig or {})
    if sig_check["state"] != "match":
        return patched_occ, auto_add_by, col_mask_by, col_rgb_by, {
            "state": sig_check["state"],
            "delta_xy": sig_check["delta_xy"],
            "saved_sig": sig_check["saved_sig"],
            "current_sig": sig_check["current_sig"],
            "applied_slices": 0,
            "patch_count": len(norm["slices"]),
        }

    # Snapshot pre-patch occupancy for deterministic neighbor ownership lookup
    pre_part_occ = {pid: patched_occ[pid].copy() for pid in part_order}
    ref_w, ref_d, _ref_z = norm["ref_grid"]
    applied_slices: set[int] = set()

    for sl in norm["slices"]:
        if sl.get("layer_id") is not None:
            continue
        target_zs = resolve_target_z_indices(sl["z0_norm"], sl["z1_norm"], Z)
        if not target_zs:
            continue
        op_2d, rgb_2d, add_entries = _rasterize_slice_to_working(sl, ref_w, ref_d, W, D)
        m_e = op_2d == 1
        if not m_e.any() and not add_entries:
            continue

        for z in target_zs:
            applied_slices.add(z)
            if m_e.any():
                for pid in part_order:
                    patched_occ[pid][z, m_e] = False
                    auto_add_by[pid][z, m_e] = False
                    col_mask_by[pid][z, m_e] = False
                    col_rgb_by[pid][z, m_e] = 0.0

            for y, x, op_code, target_pid in add_entries:
                owner = _find_owner_part_for_voxel(
                    z, y, x, target_pid, pre_part_occ, part_order, (Z, D, W)
                )
                for pid in part_order:
                    if pid == owner:
                        patched_occ[pid][z, y, x] = True
                        if op_code == 2:
                            auto_add_by[pid][z, y, x] = True
                            col_mask_by[pid][z, y, x] = False
                            col_rgb_by[pid][z, y, x] = 0.0
                        else:
                            auto_add_by[pid][z, y, x] = False
                            col_mask_by[pid][z, y, x] = True
                            col_rgb_by[pid][z, y, x] = rgb_2d[y, x]
                    else:
                        patched_occ[pid][z, y, x] = False
                        auto_add_by[pid][z, y, x] = False
                        col_mask_by[pid][z, y, x] = False
                        col_rgb_by[pid][z, y, x] = 0.0

    return patched_occ, auto_add_by, col_mask_by, col_rgb_by, {
        "state": "match",
        "delta_xy": [0, 0],
        "saved_sig": sig_check["saved_sig"],
        "current_sig": sig_check["current_sig"],
        "applied_slices": len(applied_slices),
        "patch_count": len(norm["slices"]),
    }


def diffuse_nearest_occupied_rgb(
    seed_valid_mask: np.ndarray,
    rgb_vol: np.ndarray,
    fill_mask: np.ndarray,
    max_iters: int = 16,
    fallback_rgb: tuple[float, float, float] = (0.45, 0.48, 0.52),
) -> np.ndarray:
    """Vectorized 3D 6-connected nearest-neighbor RGB diffusion into `fill_mask` voxels.

    Ensures added auto-color voxels outside 2D silhouette dilation (or inside .vox / Sculta 3D)
    never bake as pitch-black (0, 0, 0).
    """
    out = np.asarray(rgb_vol, dtype=np.float32).copy()
    target = np.asarray(fill_mask, dtype=bool)
    if not target.any():
        return out

    filled = np.asarray(seed_valid_mask, dtype=bool).copy()
    remaining = target & (~filled)
    if not remaining.any():
        return out

    Z, D, W = filled.shape
    for _ in range(max(1, int(max_iters))):
        if not remaining.any():
            break
        acc = np.zeros_like(out)
        cnt = np.zeros((Z, D, W), dtype=np.float32)

        # 6-connected neighbors via padded slices (zero SciPy)
        if Z > 1:
            v = filled[:-1, :, :]
            acc[1:, :, :][v] += out[:-1, :, :][v]
            cnt[1:, :, :][v] += 1.0
            v = filled[1:, :, :]
            acc[:-1, :, :][v] += out[1:, :, :][v]
            cnt[:-1, :, :][v] += 1.0
        if D > 1:
            v = filled[:, :-1, :]
            acc[:, 1:, :][v] += out[:, :-1, :][v]
            cnt[:, 1:, :][v] += 1.0
            v = filled[:, 1:, :]
            acc[:, :-1, :][v] += out[:, 1:, :][v]
            cnt[:, :-1, :][v] += 1.0
        if W > 1:
            v = filled[:, :, :-1]
            acc[:, :, 1:][v] += out[:, :, :-1][v]
            cnt[:, :, 1:][v] += 1.0
            v = filled[:, :, 1:]
            acc[:, :, :-1][v] += out[:, :, 1:][v]
            cnt[:, :, :-1][v] += 1.0

        step_fill = remaining & (cnt > 0.0)
        if not step_fill.any():
            break
        out[step_fill] = acc[step_fill] / cnt[step_fill, None]
        filled |= step_fill
        remaining &= ~step_fill

    # Detached islands beyond max_iters fall back to mean seed color (or neutral steel)
    if remaining.any():
        seed_all = np.asarray(seed_valid_mask, dtype=bool)
        if seed_all.any():
            mean_rgb = out[seed_all].mean(axis=0).astype(np.float32)
            if float(mean_rgb.sum()) < 1e-4:
                mean_rgb = np.asarray(fallback_rgb, dtype=np.float32)
        else:
            mean_rgb = np.asarray(fallback_rgb, dtype=np.float32)
        out[remaining] = mean_rgb

    np.clip(out, 0.0, 1.0, out=out)
    return out
