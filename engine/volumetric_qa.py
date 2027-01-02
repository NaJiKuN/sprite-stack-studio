"""Surgical Volumetric QA: 7-View Sightlines, Surface Contrast Proof, 4x4 Thumbnail Cues & <300-Token Telemetry (`v1.7.2-s3`).

Pure Python stdlib + NumPy only (zero SciPy / zero external deps).
Clean-Room MIT Attribution: 7-view sightline negative-space auditing, adjacent-material L1 contrast
`surfaceProof`, `thumbnailCues 4x4` thin-feature detection, and ultra-compact LLM telemetry are
cleanly inspired by `linyshdhhcb/PixelForge` (`v0.3.6`, MIT).
"""

from __future__ import annotations

import math
from typing import Any

import numpy as np

from .csg_voxel import CompiledCsgPart
from .inverse_ref import camera_basis_vs, render_parts_orthographic_dda
from .ply_dsl import get_repair_hint
from .png_extruder import label_connected_components_2d

ISO_2TO1_ELEV_DEG = math.degrees(math.atan(0.5))  # 26.565051 deg (classic 2:1 pixel iso)


def _make_diag(code: str, message: str, *, severity: str = "warning", **extra: Any) -> dict[str, Any]:
    d: dict[str, Any] = {
        "code": code,
        "severity": severity,
        "message": message,
        "repair_hint": get_repair_hint(code),
    }
    d.update(extra)
    return d


def exterior_sky_flood_fill_2d(fg_mask: np.ndarray) -> np.ndarray:
    """Return boolean mask of transparent pixels 4-connected to the outer border of `fg_mask`."""
    m = np.asarray(fg_mask, dtype=bool)
    h, w = m.shape
    if h == 0 or w == 0:
        return np.zeros((h, w), dtype=bool)
    padded = np.pad(m, 1, mode="constant", constant_values=False)
    hp, wp = padded.shape
    ext = np.zeros((hp, wp), dtype=bool)
    stack: list[tuple[int, int]] = [(0, 0)]
    ext[0, 0] = True
    while stack:
        y, x = stack.pop()
        if y > 0 and (not padded[y - 1, x]) and (not ext[y - 1, x]):
            ext[y - 1, x] = True
            stack.append((y - 1, x))
        if y + 1 < hp and (not padded[y + 1, x]) and (not ext[y + 1, x]):
            ext[y + 1, x] = True
            stack.append((y + 1, x))
        if x > 0 and (not padded[y, x - 1]) and (not ext[y, x - 1]):
            ext[y, x - 1] = True
            stack.append((y, x - 1))
        if x + 1 < wp and (not padded[y, x + 1]) and (not ext[y, x + 1]):
            ext[y, x + 1] = True
            stack.append((y, x + 1))
    return ext[1:-1, 1:-1]


def detect_enclosed_openings_2d(fg_mask: np.ndarray) -> list[dict[str, Any]]:
    """Find interior transparent through-openings (`~fg & ~ext_sky`) with width, height, area & bounds."""
    m = np.asarray(fg_mask, dtype=bool)
    if m.size == 0 or not m.any():
        return []
    ext_sky = exterior_sky_flood_fill_2d(m)
    holes = (~m) & (~ext_sky)
    if not holes.any():
        return []
    labels, n_holes = label_connected_components_2d(holes, connectivity=4)
    openings: list[dict[str, Any]] = []
    for hid in range(1, n_holes + 1):
        ys, xs = np.nonzero(labels == hid)
        if ys.size == 0:
            continue
        x0, x1 = int(xs.min()), int(xs.max())
        y0, y1 = int(ys.min()), int(ys.max())
        openings.append(
            {
                "width": int(x1 - x0 + 1),
                "height": int(y1 - y0 + 1),
                "area": int(ys.size),
                "bounds": [x0, y0, x1, y1],
            }
        )
    openings.sort(key=lambda o: (-o["area"], o["bounds"]))
    return openings


def _project_parts_mask_iso(
    parts: list[CompiledCsgPart],
    *,
    yaw_deg: float,
    elev_deg: float,
    canonical_dz: float = 1.0,
) -> np.ndarray:
    """Render an orthographic foreground silhouette mask of `parts` at `(yaw_deg, elev_deg)`."""
    if not parts:
        return np.zeros((1, 1), dtype=bool)
    cb = camera_basis_vs(float(yaw_deg), float(elev_deg))
    # Compute tight screen bounds across occupied voxels
    all_sx: list[np.ndarray] = []
    all_sy: list[np.ndarray] = []
    right_v = cb["right"]
    up_v = cb["up"]
    for cp in parts:
        zz, yy, xx = np.nonzero(cp.occ)
        if zz.size == 0:
            continue
        px, py, pz = cp.pivot_xyz
        wx_p, wy_p, wz_p = cp.world_pos_vs
        yr = math.radians(float(cp.world_yaw_deg))
        cy, sy_r = math.cos(yr), math.sin(yr)
        lx = xx.astype(np.float64) + 0.5 - float(px)
        ly = yy.astype(np.float64) + 0.5 - float(py)
        lz = (zz.astype(np.float64) + 0.5 - float(pz)) * float(canonical_dz)
        wx = wx_p + cy * lx - sy_r * ly
        wy = wy_p + sy_r * lx + cy * ly
        wz = wz_p + lz
        all_sx.append(wx * right_v[0] + wy * right_v[1] + wz * right_v[2])
        all_sy.append(wx * up_v[0] + wy * up_v[1] + wz * up_v[2])
    if not all_sx:
        return np.zeros((1, 1), dtype=bool)
    sx_c = np.concatenate(all_sx)
    sy_c = np.concatenate(all_sy)
    min_sx, max_sx = float(sx_c.min()), float(sx_c.max())
    min_sy, max_sy = float(sy_c.min()), float(sy_c.max())
    pad = 2
    cx = float(math.ceil(-min_sx + pad))
    cy_p = float(math.ceil(max_sy + pad))
    W_out = max(4, int(math.ceil(cx + max_sx + pad)))
    H_out = max(4, int(math.ceil(cy_p - min_sy + pad)))
    dda = render_parts_orthographic_dda(
        parts,
        canvas_hw=(H_out, W_out),
        yaw_deg=float(yaw_deg),
        elev_deg=float(elev_deg),
        canonical_dz=float(canonical_dz),
        screen_center_xy=(cx, cy_p),
        shaded=False,
    )
    return np.asarray(dda["alpha"], dtype=bool)


def audit_seven_view_sightlines(
    occ_or_parts: np.ndarray | list[CompiledCsgPart],
    *,
    canonical_dz: float = 1.0,
    expect_openings: bool = False,
) -> dict[str, Any]:
    """Audit negative-space through-openings across 7 views: 3 cardinal (X/Y/Z) + 4x 2:1 isometric.

    Returns per-view detected enclosed openings `{width, height, area, bounds}` and emits
    `SIGHTLINE_BLOCKED` when `expect_openings=True` yet 0 through-openings remain open.
    """
    if isinstance(occ_or_parts, np.ndarray):
        occ = np.asarray(occ_or_parts, dtype=bool)
        Z, D, W = occ.shape
        parts = [
            CompiledCsgPart(
                part_id="root",
                parent_id=None,
                parent_idx=-1,
                occ=occ,
                rgb=np.full((Z, D, W, 3), 140, dtype=np.uint8),
                albedo_ao_rgb=None,
                color_tag_ids=np.zeros((Z, D, W), dtype=np.int16),
                color_tag_names=["root"],
                team_mask=np.zeros((Z, D, W), dtype=np.float32),
                emissive_mask=np.zeros((Z, D, W), dtype=np.float32),
                material_ids=np.full((Z, D, W), -1, dtype=np.int16),
                pivot_xyz=(W * 0.5, D * 0.5, 0.0),
                attach_xyz=(0.0, 0.0, 0.0),
            )
        ]
    else:
        parts = list(occ_or_parts)
        if not parts:
            occ = np.zeros((1, 1, 1), dtype=bool)
        elif len(parts) == 1:
            occ = np.asarray(parts[0].occ, dtype=bool)
        else:
            # Merge world-aligned occupancy for cardinal projections
            pts_list: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []
            for cp in parts:
                zz, yy, xx = np.nonzero(cp.occ)
                if zz.size == 0:
                    continue
                px, py, pz = cp.pivot_xyz
                wx_p, wy_p, wz_p = cp.world_pos_vs
                yr = math.radians(float(cp.world_yaw_deg))
                cy_r, sy_r = math.cos(yr), math.sin(yr)
                lx = xx.astype(np.float64) + 0.5 - float(px)
                ly = yy.astype(np.float64) + 0.5 - float(py)
                lz = (zz.astype(np.float64) + 0.5 - float(pz)) * float(canonical_dz)
                gx = np.floor(wx_p + cy_r * lx - sy_r * ly).astype(np.int64)
                gy = np.floor(wy_p + sy_r * lx + cy_r * ly).astype(np.int64)
                gz = np.floor((wz_p + lz) / max(1e-5, float(canonical_dz))).astype(np.int64)
                pts_list.append((gz, gy, gx))
            if not pts_list:
                occ = np.zeros((1, 1, 1), dtype=bool)
            else:
                az = np.concatenate([p[0] for p in pts_list])
                ay = np.concatenate([p[1] for p in pts_list])
                ax = np.concatenate([p[2] for p in pts_list])
                z0, y0, x0 = int(az.min()), int(ay.min()), int(ax.min())
                occ = np.zeros((int(az.max()) - z0 + 1, int(ay.max()) - y0 + 1, int(ax.max()) - x0 + 1), dtype=bool)
                occ[az - z0, ay - y0, ax - x0] = True

    # 3 orthogonal cardinal projections (exact voxel projection along X, Y, Z)
    views: dict[str, list[dict[str, Any]]] = {
        "ortho_x": detect_enclosed_openings_2d(occ.any(axis=2)[::-1, :]),
        "ortho_y": detect_enclosed_openings_2d(occ.any(axis=1)[::-1, :]),
        "ortho_z": detect_enclosed_openings_2d(occ.any(axis=0)),
    }
    # 4 classic 2:1 isometric projections
    for name, yaw in (("iso_fr", 45.0), ("iso_br", 135.0), ("iso_bl", 225.0), ("iso_fl", 315.0)):
        iso_mask = _project_parts_mask_iso(parts, yaw_deg=yaw, elev_deg=ISO_2TO1_ELEV_DEG, canonical_dz=canonical_dz)
        views[name] = detect_enclosed_openings_2d(iso_mask)

    total_openings = sum(len(v) for v in views.values())
    views_with_openings = [k for k, v in views.items() if v]
    diagnostics: list[dict[str, Any]] = []
    if expect_openings and total_openings == 0:
        diagnostics.append(
            _make_diag(
                "SIGHTLINE_BLOCKED",
                "Expected negative-space through-opening (hoop/frame/arch) is completely closed across all 7 sightline views.",
                severity="warning",
                views_checked=7,
            )
        )

    return {
        "ok": len(diagnostics) == 0,
        "views": views,
        "total_openings": int(total_openings),
        "views_with_openings": views_with_openings,
        "diagnostics": diagnostics,
    }


def audit_surface_proof(
    rgb_hw3: np.ndarray,
    tag_id_hw: np.ndarray,
    fg_mask: np.ndarray,
    *,
    tag_names: list[str] | None = None,
    l1_threshold: int = 70,
    min_low_ratio: float = 0.50,
    min_border_px: int = 4,
) -> dict[str, Any]:
    """Detect adjacent distinct materials whose shared boundary lacks readable RGB contrast (`L1 < 70` on `>= 50%`)."""
    rgb = np.asarray(rgb_hw3, dtype=np.int32)
    tags = np.asarray(tag_id_hw, dtype=np.int32)
    fg = np.asarray(fg_mask, dtype=bool)
    H, W = fg.shape
    pair_stats: dict[tuple[int, int], list[int]] = {}  # (t_lo, t_hi) -> [total_adj, low_contrast_adj]

    def _accumulate(m: np.ndarray, ta: np.ndarray, tb: np.ndarray, ca: np.ndarray, cb: np.ndarray) -> None:
        if not m.any():
            return
        a_ids = ta[m]
        b_ids = tb[m]
        lo = np.minimum(a_ids, b_ids)
        hi = np.maximum(a_ids, b_ids)
        l1 = np.sum(np.abs(ca[m] - cb[m]), axis=-1)
        is_low = l1 < int(l1_threshold)
        for u, v, low_f in zip(lo.tolist(), hi.tolist(), is_low.tolist()):
            st = pair_stats.get((u, v))
            if st is None:
                st = [0, 0]
                pair_stats[(u, v)] = st
            st[0] += 1
            if low_f:
                st[1] += 1

    # Horizontal 4-neighbors
    if W > 1:
        mh = fg[:, :-1] & fg[:, 1:] & (tags[:, :-1] >= 0) & (tags[:, 1:] >= 0) & (tags[:, :-1] != tags[:, 1:])
        _accumulate(mh, tags[:, :-1], tags[:, 1:], rgb[:, :-1], rgb[:, 1:])
    # Vertical 4-neighbors
    if H > 1:
        mv = fg[:-1, :] & fg[1:, :] & (tags[:-1, :] >= 0) & (tags[1:, :] >= 0) & (tags[:-1, :] != tags[1:, :])
        _accumulate(mv, tags[:-1, :], tags[1:, :], rgb[:-1, :], rgb[1:, :])

    def _tname(tid: int) -> str:
        if tag_names and 0 <= tid < len(tag_names):
            return str(tag_names[tid])
        return f"tag_{tid}"

    flagged_pairs: list[dict[str, Any]] = []
    diagnostics: list[dict[str, Any]] = []
    for (u, v), (tot, low) in sorted(pair_stats.items()):
        if tot < int(min_border_px):
            continue
        ratio = float(low) / float(tot)
        if ratio >= float(min_low_ratio):
            na, nb = _tname(u), _tname(v)
            entry = {
                "tag_a": na,
                "tag_b": nb,
                "shared_border_px": int(tot),
                "low_contrast_px": int(low),
                "low_contrast_ratio": round(ratio, 4),
            }
            flagged_pairs.append(entry)
            diagnostics.append(
                _make_diag(
                    "LOW_MATERIAL_CONTRAST",
                    f"Adjacent materials '{na}' and '{nb}' have L1 RGB < {l1_threshold} on {ratio * 100.0:.1f}% of their {tot} px shared boundary.",
                    severity="warning",
                    **entry,
                )
            )

    return {
        "ok": len(flagged_pairs) == 0,
        "pairs_checked": len(pair_stats),
        "flagged_pairs": flagged_pairs,
        "diagnostics": diagnostics,
    }


def audit_thumbnail_cues_4x4(fg_mask: np.ndarray, *, min_area: int = 2) -> dict[str, Any]:
    """Identify thin silhouette features outside 4x4 core support that risk vanishing at thumbnail scale."""
    m = np.asarray(fg_mask, dtype=bool)
    H, W = m.shape
    if H < 4 or W < 4 or not m.any():
        return {"ok": True, "thin_features": [], "thin_pixel_ratio": 0.0, "diagnostics": []}

    # 4x4 morphological opening: a pixel is 4x4-supported iff it belongs to at least one solid 4x4 block
    # Pure NumPy integral-image exact 4x4 solid block check (O(HW))
    integ = np.pad(m.astype(np.int32), ((1, 0), (1, 0)), mode="constant").cumsum(axis=0).cumsum(axis=1)
    win4 = integ[4:, 4:] - integ[:-4, 4:] - integ[4:, :-4] + integ[:-4, :-4]
    solid_4x4 = win4 == 16  # shape (H-3, W-3)

    supported = np.zeros((H, W), dtype=bool)
    if solid_4x4.any():
        for dy in range(4):
            for dx in range(4):
                supported[dy : dy + H - 3, dx : dx + W - 3] |= solid_4x4

    thin_mask = m & (~supported)
    total_fg = max(1, int(m.sum()))
    thin_ratio = float(thin_mask.sum()) / float(total_fg)

    thin_features: list[dict[str, Any]] = []
    if thin_mask.any():
        labels, n_cc = label_connected_components_2d(thin_mask, connectivity=4)
        for cid in range(1, n_cc + 1):
            ys, xs = np.nonzero(labels == cid)
            if ys.size < int(min_area):
                continue
            x0, x1 = int(xs.min()), int(xs.max())
            y0, y1 = int(ys.min()), int(ys.max())
            thin_features.append(
                {
                    "area": int(ys.size),
                    "bounds": [x0, y0, x1, y1],
                    "span_wh": [int(x1 - x0 + 1), int(y1 - y0 + 1)],
                }
            )
    thin_features.sort(key=lambda f: (-f["area"], f["bounds"]))

    diagnostics: list[dict[str, Any]] = []
    if thin_features and thin_ratio >= 0.12:
        diagnostics.append(
            _make_diag(
                "THIN_THUMBNAIL_FEATURE",
                f"{len(thin_features)} thin feature(s) ({thin_ratio * 100.0:.1f}% of silhouette) lack 4x4 thumbnail support.",
                severity="warning",
                thin_count=len(thin_features),
                thin_pixel_ratio=round(thin_ratio, 4),
                top_bounds=thin_features[0]["bounds"],
            )
        )

    return {
        "ok": len(diagnostics) == 0,
        "thin_features": thin_features[:12],
        "thin_pixel_ratio": round(thin_ratio, 4),
        "diagnostics": diagnostics,
    }


def build_compact_telemetry(
    parts: list[CompiledCsgPart],
    *,
    max_chars: int = 960,
) -> dict[str, Any]:
    """Generate an ultra-compact (<300 tokens / <960 chars) geometric telemetry packet for LLMs.

    Contains:
    1. `16x16` ASCII front/top silhouette density map (`#`, `+`, `.`, space)
    2. 4-layer `Z`-band health summary (`ok|thin|hidden`)
    3. Per-op visibility table (`visible/total` and dominant `top_cover` tag)
    """
    if not parts:
        return {"text": "EMPTY(0 voxels)", "chars": 15, "approx_tokens": 4, "z_bands": [], "op_visibility": []}

    # Merge primary part or world-assembled occupancy + op tags
    if len(parts) == 1:
        cp = parts[0]
        occ = np.asarray(cp.occ, dtype=bool)
        op_ids = np.asarray(cp.op_tag_ids, dtype=np.int16) if cp.op_tag_ids is not None else np.full(occ.shape, -1, dtype=np.int16)
        op_names = list(cp.op_tag_names or [])
    else:
        # Combine across parts with prefixed tag names
        pts_o: list[tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]] = []
        op_names = []
        for cp in parts:
            zz, yy, xx = np.nonzero(cp.occ)
            if zz.size == 0:
                continue
            off = len(op_names)
            local_names = list(cp.op_tag_names or [])
            if not local_names:
                op_names.append(cp.part_id)
                t_vals = np.full(zz.size, off, dtype=np.int16)
            else:
                op_names.extend([f"{cp.part_id}:{n}" for n in local_names])
                raw_t = cp.op_tag_ids[zz, yy, xx] if cp.op_tag_ids is not None else np.full(zz.size, -1, dtype=np.int16)
                t_vals = np.where(raw_t >= 0, raw_t + off, off).astype(np.int16)
            px, py, pz = cp.pivot_xyz
            wx_p, wy_p, wz_p = cp.world_pos_vs
            gx = np.floor(wx_p + xx - px).astype(np.int64)
            gy = np.floor(wy_p + yy - py).astype(np.int64)
            gz = np.floor(wz_p + zz - pz).astype(np.int64)
            pts_o.append((gz, gy, gx, t_vals))
        if not pts_o:
            return {"text": "EMPTY(0 voxels)", "chars": 15, "approx_tokens": 4, "z_bands": [], "op_visibility": []}
        az = np.concatenate([p[0] for p in pts_o])
        ay = np.concatenate([p[1] for p in pts_o])
        ax = np.concatenate([p[2] for p in pts_o])
        at = np.concatenate([p[3] for p in pts_o])
        z0, y0, x0 = int(az.min()), int(ay.min()), int(ax.min())
        Z = int(az.max()) - z0 + 1
        D = int(ay.max()) - y0 + 1
        W = int(ax.max()) - x0 + 1
        occ = np.zeros((Z, D, W), dtype=bool)
        op_ids = np.full((Z, D, W), -1, dtype=np.int16)
        occ[az - z0, ay - y0, ax - x0] = True
        op_ids[az - z0, ay - y0, ax - x0] = at

    Z, D, W = occ.shape
    # 1. 16x16 front-projection ASCII density map (top row = z=Z-1)
    front_depth = occ.sum(axis=1)[::-1, :]  # (Z, W)
    ascii_rows: list[str] = []
    z_bins = np.linspace(0, Z, 17)
    x_bins = np.linspace(0, W, 17)
    max_d = max(1, int(front_depth.max()))
    for r in range(16):
        r0 = int(math.floor(z_bins[r]))
        r1 = max(r0 + 1, int(math.ceil(z_bins[r + 1])))
        row_chars: list[str] = []
        for c in range(16):
            c0 = int(math.floor(x_bins[c]))
            c1 = max(c0 + 1, int(math.ceil(x_bins[c + 1])))
            sub = front_depth[r0:r1, c0:c1]
            val = float(sub.max()) / float(max_d) if sub.size else 0.0
            if val <= 0.0:
                row_chars.append(".")
            elif val < 0.35:
                row_chars.append(":")
            elif val < 0.70:
                row_chars.append("+")
            else:
                row_chars.append("#")
        ascii_rows.append("".join(row_chars))

    # 2. 4-layer Z-band health
    z_bands: list[dict[str, Any]] = []
    for zb0 in range(0, Z, 4):
        zb1 = min(Z, zb0 + 4)
        sub_o = occ[zb0:zb1]
        vox = int(sub_o.sum())
        if vox == 0:
            status = "hidden"
        else:
            # Check if every occupied voxel in band has < 2 XY neighbors (thin)
            xy_any = sub_o.any(axis=0)
            area_xy = int(xy_any.sum())
            status = "thin" if area_xy <= 3 else "ok"
        z_bands.append({"z_range": f"{zb0}-{zb1 - 1}", "voxels": vox, "status": status})

    # 3. Per-op visibility (exposed on any of 6 faces) + top cover attribution
    p_occ = np.pad(occ, 1, mode="constant", constant_values=False)
    exposed_6 = occ & (
        (~p_occ[2:, 1:-1, 1:-1])
        | (~p_occ[:-2, 1:-1, 1:-1])
        | (~p_occ[1:-1, 2:, 1:-1])
        | (~p_occ[1:-1, :-2, 1:-1])
        | (~p_occ[1:-1, 1:-1, 2:])
        | (~p_occ[1:-1, 1:-1, :-2])
    )
    # Highest Z occupied op tag per (y, x) for top_cover attribution
    has_z = occ.any(axis=0)
    top_z = (Z - 1) - np.argmax(occ[::-1, :, :], axis=0)
    top_tag_map = np.full((D, W), -1, dtype=np.int16)
    ty, tx = np.nonzero(has_z)
    top_tag_map[ty, tx] = op_ids[top_z[ty, tx], ty, tx]

    op_visibility: list[dict[str, Any]] = []
    for tid, tname in enumerate(op_names):
        m_t = occ & (op_ids == tid)
        tot = int(m_t.sum())
        if tot == 0:
            continue
        vis = int((m_t & exposed_6).sum())
        # Find dominant tag covering this op from above
        _, my, mx = np.nonzero(m_t)
        covers = top_tag_map[my, mx]
        covers = covers[(covers >= 0) & (covers != tid)]
        top_cov = None
        if covers.size > 0:
            uc, cc = np.unique(covers, return_counts=True)
            top_cov = op_names[int(uc[int(np.argmax(cc))])]
        op_visibility.append(
            {
                "tag": tname[:18],
                "visible": vis,
                "total": tot,
                "pct": int(round(100.0 * vis / float(tot))),
                "top_cover": top_cov[:16] if top_cov else None,
            }
        )

    lines: list[str] = [f"DIM {W}x{D}x{Z} VOX={int(occ.sum())}"]
    lines.extend(ascii_rows)
    zb_str = " ".join(f"Z{b['z_range']}:{b['status']}({b['voxels']})" for b in z_bands[:8])
    lines.append(f"ZBANDS {zb_str}")
    if op_visibility:
        op_str = " | ".join(
            f"{o['tag']}:{o['visible']}/{o['total']}({o['pct']}%)"
            + (f"<{o['top_cover']}" if o["top_cover"] else "")
            for o in op_visibility[:6]
        )
        lines.append(f"OPS {op_str}")

    text = "\n".join(lines)
    if len(text) > int(max_chars):
        text = text[: int(max_chars) - 3] + "..."

    return {
        "text": text,
        "chars": len(text),
        "approx_tokens": int(math.ceil(len(text) / 3.5)),
        "dims_wdz": [W, D, Z],
        "voxel_count": int(occ.sum()),
        "ascii_16x16": ascii_rows,
        "z_bands": z_bands,
        "op_visibility": op_visibility,
    }


__all__ = [
    "ISO_2TO1_ELEV_DEG",
    "audit_seven_view_sightlines",
    "audit_surface_proof",
    "audit_thumbnail_cues_4x4",
    "build_compact_telemetry",
    "detect_enclosed_openings_2d",
    "exterior_sky_flood_fill_2d",
]
