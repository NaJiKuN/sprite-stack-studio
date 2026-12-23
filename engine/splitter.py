"""Composite 3D Part Splitter (Cylinder + Box), Contact-Footprint-Only Under-Cut Inpaint, and Tight XY Crop."""

from __future__ import annotations

from typing import Any

import numpy as np
from PIL import Image

from .palette import resolve_active_palette_colors, snap_rgb_pts_oklab
from .preflight import label_connected_components_4
from .types import (
    BakedPart,
    MotionSpec,
    PartRegion,
    ShapeSpec,
    VoxelVolume,
    motion_spec_from_dict,
    part_region_to_dict,
)


def evaluate_part_mask(shape_zyx: tuple[int, int, int], part: PartRegion) -> np.ndarray:
    """Evaluate the 3D boolean mask (Z, D, W) as the union of all Cylinder and Box shapes in `part`."""
    Z, D, W = shape_zyx
    mask = np.zeros((Z, D, W), dtype=bool)
    if not part.shapes:
        return mask

    zn = (np.arange(Z, dtype=np.float32) + 0.5) / float(max(1, Z))
    yn = (np.arange(D, dtype=np.float32) + 0.5) / float(max(1, D))
    xn = (np.arange(W, dtype=np.float32) + 0.5) / float(max(1, W))

    zn3 = zn[:, None, None]
    yn3 = yn[None, :, None]
    xn3 = xn[None, None, :]

    for s in part.shapes:
        z_lo = min(float(s.z0), float(s.z1))
        z_hi = max(float(s.z0), float(s.z1))
        z_ok = (zn3 >= z_lo) & (zn3 <= z_hi)

        stype = str(s.type).lower()
        if stype == "cylinder":
            r = max(1e-6, float(s.radius))
            cx = float(s.cx)
            cy = float(s.cy)
            xy_ok = (((xn3 - cx) / r) ** 2 + ((yn3 - cy) / r) ** 2) <= 1.0
            mask |= z_ok & xy_ok
        elif stype == "box":
            x_lo = min(float(s.x0), float(s.x1))
            x_hi = max(float(s.x0), float(s.x1))
            y_lo = min(float(s.y0), float(s.y1))
            y_hi = max(float(s.y0), float(s.y1))
            x_ok = (xn3 >= x_lo) & (xn3 <= x_hi)
            y_ok = (yn3 >= y_lo) & (yn3 <= y_hi)
            mask |= z_ok & y_ok & x_ok

    return mask


def _find_enclosed_interior_2d(solid_2d: np.ndarray) -> np.ndarray:
    """Return 2D bool mask of empty pixels strictly enclosed inside `solid_2d` (unreachable from border)."""
    if not solid_2d.any():
        return np.zeros_like(solid_2d, dtype=bool)

    h, w = solid_2d.shape
    padded = np.zeros((h + 2, w + 2), dtype=bool)
    padded[1:-1, 1:-1] = solid_2d
    labels, _ = label_connected_components_4(~padded)
    ext_label = labels[0, 0]
    return (~padded[1:-1, 1:-1]) & (labels[1:-1, 1:-1] != ext_label)


def _diffuse_inpaint_2d(
    target_mask: np.ndarray,
    donor_mask: np.ndarray,
    lit_rgb: np.ndarray,
    unlit_rgb: np.ndarray,
    team_val: np.ndarray,
    fallback_lit: np.ndarray,
    fallback_unlit: np.ndarray,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Multi-ring 8-neighbor boundary diffusion inward across `target_mask`.

    Returns (out_lit_rgb, out_unlit_rgb, out_team_val, ring_dist).
    """
    h, w = target_mask.shape
    known = donor_mask.copy() & (~target_mask)
    unfilled = target_mask.copy()
    ring_dist = np.zeros((h, w), dtype=np.int32)

    cur_lit = lit_rgb.astype(np.float32, copy=True)
    cur_unlit = unlit_rgb.astype(np.float32, copy=True)
    cur_team = team_val.astype(np.float32, copy=True)

    cur_lit[~known] = 0.0
    cur_unlit[~known] = 0.0
    cur_team[~known] = 0.0

    max_iters = max(h, w) + 2
    for ring in range(1, max_iters + 1):
        if not unfilled.any():
            break

        p_known = np.pad(known.astype(np.float32), 1, mode="constant", constant_values=0.0)
        p_lit = np.pad(cur_lit, ((1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0.0)
        p_unlit = np.pad(cur_unlit, ((1, 1), (1, 1), (0, 0)), mode="constant", constant_values=0.0)
        p_team = np.pad(cur_team, 1, mode="constant", constant_values=0.0)

        cnt = np.zeros((h, w), dtype=np.float32)
        sum_lit = np.zeros((h, w, 3), dtype=np.float32)
        sum_unlit = np.zeros((h, w, 3), dtype=np.float32)
        sum_team = np.zeros((h, w), dtype=np.float32)

        for dy in (-1, 0, 1):
            ys = slice(1 + dy, 1 + dy + h)
            for dx in (-1, 0, 1):
                if dy == 0 and dx == 0:
                    continue
                xs = slice(1 + dx, 1 + dx + w)
                wt = 1.0 if (dy == 0 or dx == 0) else 0.7071
                k = p_known[ys, xs] * wt
                cnt += k
                sum_lit += p_lit[ys, xs] * k[..., None]
                sum_unlit += p_unlit[ys, xs] * k[..., None]
                sum_team += p_team[ys, xs] * k

        frontier = unfilled & (cnt > 0.0)
        if not frontier.any():
            break

        inv_cnt = 1.0 / cnt[frontier]
        cur_lit[frontier] = sum_lit[frontier] * inv_cnt[:, None]
        cur_unlit[frontier] = sum_unlit[frontier] * inv_cnt[:, None]
        cur_team[frontier] = sum_team[frontier] * inv_cnt
        ring_dist[frontier] = ring

        known |= frontier
        unfilled &= ~frontier

    if unfilled.any():
        cur_lit[unfilled] = fallback_lit
        cur_unlit[unfilled] = fallback_unlit
        cur_team[unfilled] = 0.0
        ring_dist[unfilled] = 3

    return cur_lit, cur_unlit, cur_team, ring_dist


def _apply_contact_footprint_inpaint(
    occ_base: np.ndarray,
    claimed: np.ndarray,
    region_union: np.ndarray,
    color_lit: np.ndarray,
    color_unlit: np.ndarray,
    normal_rgba: np.ndarray,
    emissive_rgba: np.ndarray,
    team_rgba: np.ndarray,
    ao: np.ndarray,
    normal_convention: str = "opengl",
) -> np.ndarray:
    """Cap and inpaint ONLY the contact footprint where cut parts sit directly on base_hull.

    Guarantees:
    - ZERO floating discs over empty air under overhanging gun barrels or rotor blades.
    - ZERO hollow alpha=0 holes under turret collars (even when shell_hollow was enabled).
    - Smooth multi-ring boundary diffusion from intact surrounding hull roof pixels.

    Returns:
        Boolean mask (Z, D, W) of ALL voxels modified by inpainting (`direct_contact | hollow_cap | reinforce`)
        so callers can update `albedo_ao_rgb` and `material_ids` on solid AND hollowed hulls alike.
    """
    Z, D, W = occ_base.shape
    inpainted_mask = np.zeros((Z, D, W), dtype=bool)
    if Z < 2:
        return inpainted_mask

    up_normal = (
        np.array([128, 127, 255, 255], dtype=np.uint8)
        if str(normal_convention).lower() == "directx"
        else np.array([128, 128, 255, 255], dtype=np.uint8)
    )

    exposed_base = occ_base.copy()
    if Z >= 2:
        exposed_base[:-1] &= ~claimed[1:]
    if exposed_base.any():
        fallback_lit = np.mean(color_lit[exposed_base, :3].astype(np.float32), axis=0)
        fallback_unlit = np.mean(color_unlit[exposed_base, :3].astype(np.float32), axis=0)
    else:
        fallback_lit = np.array([110.0, 114.0, 120.0], dtype=np.float32)
        fallback_unlit = fallback_lit.copy()

    contact_slices: list[tuple[int, np.ndarray]] = []
    for z in range(Z - 2, -1, -1):
        if not claimed[z + 1].any() or not occ_base[z].any():
            continue

        direct_contact = occ_base[z] & claimed[z + 1]

        # If shell_hollow opened an enclosed interior hole right under the cut part,
        # seal ONLY pixels strictly enclosed inside occ_base[z] AND underneath the cut part
        # region at z + 1, never inside the cut part's own cross-section at slice z.
        hull_interior = _find_enclosed_interior_2d(occ_base[z])
        if hull_interior.any():
            part_above_footprint = claimed[z + 1] | region_union[z + 1]
            part_curr_footprint = claimed[z] | region_union[z]
            hollow_cap = hull_interior & part_above_footprint & (~part_curr_footprint)
        else:
            hollow_cap = np.zeros((D, W), dtype=bool)

        contact_z = direct_contact | hollow_cap
        if contact_z.any():
            contact_slices.append((z, contact_z))

    for z, contact_z in contact_slices:
        occ_base[z, contact_z] = True

        # Donor pixels: intact surrounding base_hull roof pixels NOT covered by cut parts
        donor_mask = occ_base[z] & (~contact_z) & (~claimed[z + 1]) & (~claimed[z])
        donor_lit = color_lit[z, :, :, :3].astype(np.float32)
        donor_unlit = color_unlit[z, :, :, :3].astype(np.float32)
        donor_team = team_rgba[z, :, :, 0].astype(np.float32)

        if not donor_mask.any():
            for dz in (1, 2):
                zd = z - dz
                if zd < 0:
                    break
                alt = occ_base[zd] & (~contact_z) & (~claimed[zd])
                if zd + 1 < Z:
                    alt &= ~claimed[zd + 1]
                if alt.any():
                    donor_mask = alt
                    donor_lit = color_lit[zd, :, :, :3].astype(np.float32)
                    donor_unlit = color_unlit[zd, :, :, :3].astype(np.float32)
                    donor_team = team_rgba[zd, :, :, 0].astype(np.float32)
                    break

        out_lit, out_unlit, out_team, ring_dist = _diffuse_inpaint_2d(
            target_mask=contact_z,
            donor_mask=donor_mask,
            lit_rgb=donor_lit,
            unlit_rgb=donor_unlit,
            team_val=donor_team,
            fallback_lit=fallback_lit,
            fallback_unlit=fallback_unlit,
        )

        # Subtle ~8% mounting-ring crease near the contact edge for machined turret-seat realism
        crease = np.ones((D, W), dtype=np.float32)
        crease[ring_dist == 1] = 0.92
        crease[ring_dist == 2] = 0.95
        crease[ring_dist >= 3] = 0.97

        inpainted_lit = np.clip(np.round(out_lit * crease[..., None]), 0.0, 255.0).astype(np.uint8)
        inpainted_unlit = np.clip(np.round(out_unlit), 0.0, 255.0).astype(np.uint8)
        inpainted_team = np.clip(np.round(out_team), 0.0, 255.0).astype(np.uint8)

        color_lit[z, contact_z, :3] = inpainted_lit[contact_z]
        color_lit[z, contact_z, 3] = 255

        color_unlit[z, contact_z, :3] = inpainted_unlit[contact_z]
        color_unlit[z, contact_z, 3] = 255

        normal_rgba[z, contact_z] = up_normal
        emissive_rgba[z, contact_z] = 0

        t_vals = inpainted_team[contact_z]
        team_rgba[z, contact_z, 0] = t_vals
        team_rgba[z, contact_z, 1] = t_vals
        team_rgba[z, contact_z, 2] = t_vals
        team_rgba[z, contact_z, 3] = t_vals

        ao[z, contact_z] = np.where(ring_dist[contact_z] == 1, 0.84, 0.90).astype(np.float32)
        inpainted_mask[z, contact_z] = True

        # Reinforce cap to 2 voxels thick at z - 1 strictly inside enclosed hull interior
        if z > 0:
            below_interior = _find_enclosed_interior_2d(occ_base[z - 1])
            reinforce = contact_z & (~occ_base[z - 1]) & below_interior & (~claimed[z - 1])
            if reinforce.any():
                occ_base[z - 1, reinforce] = True
                color_lit[z - 1, reinforce, :3] = inpainted_lit[reinforce]
                color_lit[z - 1, reinforce, 3] = 255
                color_unlit[z - 1, reinforce, :3] = inpainted_unlit[reinforce]
                color_unlit[z - 1, reinforce, 3] = 255
                normal_rgba[z - 1, reinforce] = up_normal
                emissive_rgba[z - 1, reinforce] = 0
                rt = inpainted_team[reinforce]
                team_rgba[z - 1, reinforce, 0] = rt
                team_rgba[z - 1, reinforce, 1] = rt
                team_rgba[z - 1, reinforce, 2] = rt
                team_rgba[z - 1, reinforce, 3] = rt
                ao[z - 1, reinforce] = 0.85
                inpainted_mask[z - 1, reinforce] = True

    return inpainted_mask


def _crop_part_to_baked(
    part_id: str,
    name: str,
    motion_type: str,
    occ_p: np.ndarray,
    color_map: np.ndarray,
    normal_map: np.ndarray,
    emissive_map: np.ndarray,
    team_map: np.ndarray,
    ao_map: np.ndarray,
    pivot_norm: tuple[float, float],
    W: int,
    D: int,
    trim_empty_slices: bool,
    parent_id: str | None = None,
    local_anchor_xy: tuple[float, float] = (0.0, 0.0),
    motion: MotionSpec | dict[str, Any] | None = None,
    frame_count: int = 1,
    slices_per_frame: int = 0,
    source_kind: str = "cut_part",
    baked_layer_scale: float = 1.0,
    pivot_z_frac: float | None = None,
    albedo_ao_map: np.ndarray | None = None,
    material_ids_map: np.ndarray | None = None,
    caster_layer_default: int = 0,
) -> BakedPart:
    """Tightly crop a single part in XY (and Z if enabled) from ONE canonical coordinate space."""
    Z = occ_p.shape[0]
    canon_px = float(pivot_norm[0]) * float(W)
    canon_py = float(pivot_norm[1]) * float(D)
    attach_offset_xy = (canon_px - float(W) / 2.0, canon_py - float(D) / 2.0)

    resolved_parent_id: str | None = (
        None if part_id == "base_hull" else (str(parent_id) if parent_id else "base_hull")
    )
    resolved_anchor = (float(local_anchor_xy[0]), float(local_anchor_xy[1]))
    resolved_motion = motion_spec_from_dict(motion, legacy_motion_type=motion_type)
    eff_frames = max(1, int(frame_count))
    resolved_source_kind = str(source_kind or "cut_part")
    eff_grid_size = (int(W), int(D))
    eff_layer_scale = float(baked_layer_scale)

    if not occ_p.any():
        # Safe minimal transparent placeholder preserving canonical attachment coordinates
        x0 = max(0, min(W - 1, int(round(canon_px))))
        y0 = max(0, min(D - 1, int(round(canon_py))))
        x1 = min(W, x0 + 1)
        y1 = min(D, y0 + 1)
        z0, z1 = 0, 1
        zeros4 = np.zeros((1, y1 - y0, x1 - x0, 4), dtype=np.uint8)
        ones_ao = np.ones((1, y1 - y0, x1 - x0), dtype=np.float32)
        eff_spf = int(slices_per_frame) if int(slices_per_frame) > 0 else max(1, 1 // eff_frames)
        pz_frac = 0.5 if pivot_z_frac is None else max(0.0, min(1.0, float(pivot_z_frac)))
        return BakedPart(
            id=part_id,
            name=name,
            motion_type=motion_type,
            color=zeros4.copy(),
            normal=zeros4.copy(),
            emissive=zeros4.copy(),
            team_mask=zeros4.copy(),
            ao=ones_ao,
            tight_box_xy=(x0, y0, x1, y1),
            z_start=z0,
            z_end=z1,
            pivot_xy=(canon_px - float(x0), canon_py - float(y0)),
            attach_offset_xy=attach_offset_xy,
            z_offset=z0,
            parent_id=resolved_parent_id,
            local_anchor_xy=resolved_anchor,
            motion=resolved_motion,
            frame_count=eff_frames,
            slices_per_frame=eff_spf,
            source_kind=resolved_source_kind,
            grid_size=eff_grid_size,
            baked_layer_scale=eff_layer_scale,
            pivot_z_local=round(pz_frac * float(eff_spf), 4),
            z_base_local=0.0,
        )

    zs = np.where(occ_p.any(axis=(1, 2)))[0]
    z_lo = int(zs[0])
    z_hi = int(zs[-1]) + 1
    if trim_empty_slices:
        z_start = z_lo
        z_end = z_hi
    else:
        z_start = 0
        z_end = Z

    ys = np.where(occ_p[z_start:z_end].any(axis=(0, 2)))[0]
    xs = np.where(occ_p[z_start:z_end].any(axis=(0, 1)))[0]
    y0, y1 = int(ys[0]), int(ys[-1]) + 1
    x0, x1 = int(xs[0]), int(xs[-1]) + 1

    sub_occ = occ_p[z_start:z_end, y0:y1, x0:x1]
    sub_occ_u8 = sub_occ.astype(np.uint8)[..., None]

    c_crop = (color_map[z_start:z_end, y0:y1, x0:x1] * sub_occ_u8).astype(np.uint8, copy=True)
    n_crop = (normal_map[z_start:z_end, y0:y1, x0:x1] * sub_occ_u8).astype(np.uint8, copy=True)
    e_crop = (emissive_map[z_start:z_end, y0:y1, x0:x1] * sub_occ_u8).astype(np.uint8, copy=True)
    t_crop = (team_map[z_start:z_end, y0:y1, x0:x1] * sub_occ_u8).astype(np.uint8, copy=True)
    a_crop = np.where(sub_occ, ao_map[z_start:z_end, y0:y1, x0:x1], 1.0).astype(np.float32, copy=True)
    albedo_ao_crop = (
        (albedo_ao_map[z_start:z_end, y0:y1, x0:x1, :3] * sub_occ_u8).astype(np.uint8, copy=True)
        if albedo_ao_map is not None
        else None
    )
    mat_crop = (
        np.where(sub_occ, material_ids_map[z_start:z_end, y0:y1, x0:x1], 0).astype(np.uint8, copy=True)
        if material_ids_map is not None
        else None
    )

    pivot_xy = (canon_px - float(x0), canon_py - float(y0))
    n_slices = int(c_crop.shape[0])
    eff_spf = int(slices_per_frame) if int(slices_per_frame) > 0 else (n_slices // eff_frames)
    z_base_local = float(z_lo - z_start)
    if pivot_z_frac is not None:
        pz_clamped = max(0.0, min(1.0, float(pivot_z_frac)))
        pivot_z_local = round(pz_clamped * float(z_hi - z_lo) + z_base_local, 4)
    else:
        pivot_z_local = round(0.5 * float(eff_spf), 4)

    return BakedPart(
        id=part_id,
        name=name,
        motion_type=motion_type,
        color=c_crop,
        normal=n_crop,
        emissive=e_crop,
        team_mask=t_crop,
        ao=a_crop,
        tight_box_xy=(x0, y0, x1, y1),
        z_start=z_start,
        z_end=z_end,
        pivot_xy=pivot_xy,
        attach_offset_xy=attach_offset_xy,
        z_offset=z_start,
        parent_id=resolved_parent_id,
        local_anchor_xy=resolved_anchor,
        motion=resolved_motion,
        frame_count=eff_frames,
        slices_per_frame=eff_spf,
        source_kind=resolved_source_kind,
        grid_size=eff_grid_size,
        baked_layer_scale=eff_layer_scale,
        pivot_z_local=pivot_z_local,
        z_base_local=z_base_local,
        albedo_ao=albedo_ao_crop,
        material_ids=mat_crop,
        caster_layer_default=int(caster_layer_default),
    )


def split_and_inpaint_parts(
    vol: VoxelVolume,
    full_maps: dict[str, np.ndarray],
    parts: list[PartRegion] | None,
    preset: dict[str, Any],
) -> list[BakedPart]:
    """Split VoxelVolume into Base Hull + articulated PartRegions with contact-footprint inpaint.

    All part pivots and attach offsets derive from ONE canonical asset coordinate space
    (asset_center = (W/2, D/2)) before tight XY cropping, eliminating 0.5px pivot wobble.
    """
    occ_full = vol.occ
    Z, D, W = occ_full.shape
    trim_empty = bool(preset.get("trim_empty_slices", True))
    under_cut_inpaint = bool(preset.get("under_cut_inpaint", True))
    normal_convention = str(preset.get("normal_convention", "opengl"))

    color_lit = full_maps["color_lit"]
    color_unlit = full_maps.get("color_unlit", color_lit)
    albedo_ao_rgb = full_maps.get("albedo_ao_rgb")
    material_ids = full_maps.get("material_ids")
    normal_rgba = full_maps["normal_rgba"]
    emissive_rgba = full_maps["emissive_rgba"]
    team_rgba = full_maps["team_rgba"]
    ao = full_maps["ao"]
    cat_s = str(preset.get("category", "")).strip().lower()
    caster_layer = 1 if cat_s in ("aircraft", "helicopter", "gunship", "vtol", "drone") else 0

    active_parts = [
        p for p in (parts or []) if p is not None and p.visible and p.id != "base_hull" and len(p.shapes) > 0
    ]

    if not active_parts:
        base_baked = _crop_part_to_baked(
            part_id="base_hull",
            name="Base Hull",
            motion_type="static",
            occ_p=occ_full,
            color_map=color_lit,
            normal_map=normal_rgba,
            emissive_map=emissive_rgba,
            team_map=team_rgba,
            ao_map=ao,
            pivot_norm=(0.5, 0.5),
            W=W,
            D=D,
            trim_empty_slices=trim_empty,
            parent_id=None,
            local_anchor_xy=(0.0, 0.0),
            motion=motion_spec_from_dict(None, legacy_motion_type="static"),
            frame_count=1,
            slices_per_frame=0,
            source_kind="cut_part",
            albedo_ao_map=albedo_ao_rgb,
            material_ids_map=material_ids,
            caster_layer_default=caster_layer,
        )
        return [base_baked]

    # Carve each active PartRegion in order (higher priority first)
    claimed = np.zeros((Z, D, W), dtype=bool)
    region_union = np.zeros((Z, D, W), dtype=bool)
    carved_parts: list[tuple[PartRegion, np.ndarray]] = []
    for p in active_parts:
        raw_region = evaluate_part_mask((Z, D, W), p)
        region_union |= raw_region
        pmask = raw_region & occ_full & (~claimed)
        claimed |= pmask
        carved_parts.append((p, pmask))

    occ_base = occ_full & (~claimed)

    # Copy maps for base_hull so inpainting never mutates full_maps or cut parts
    base_lit = color_lit.copy()
    base_unlit = color_unlit.copy()
    base_albedo_ao = albedo_ao_rgb.copy() if albedo_ao_rgb is not None else None
    base_mat_ids = material_ids.copy() if material_ids is not None else None
    base_norm = normal_rgba.copy()
    base_emis = emissive_rgba.copy()
    base_team = team_rgba.copy()
    base_ao = ao.copy()

    if under_cut_inpaint and claimed.any() and occ_base.any():
        inpainted_mask = _apply_contact_footprint_inpaint(
            occ_base=occ_base,
            claimed=claimed,
            region_union=region_union,
            color_lit=base_lit,
            color_unlit=base_unlit,
            normal_rgba=base_norm,
            emissive_rgba=base_emis,
            team_rgba=base_team,
            ao=base_ao,
            normal_convention=normal_convention,
        )
        palette_colors = resolve_active_palette_colors(preset)
        if palette_colors:
            em_b = base_emis[occ_base, 3].astype(np.float32) / np.float32(255.0)
            tm_b = base_team[occ_base, 3].astype(np.float32) / np.float32(255.0)
            base_lit[occ_base, :3] = snap_rgb_pts_oklab(base_lit[occ_base, :3], palette_colors, em_pts=em_b, tm_pts=tm_b)
            base_unlit[occ_base, :3] = snap_rgb_pts_oklab(base_unlit[occ_base, :3], palette_colors, em_pts=em_b, tm_pts=tm_b)

        # Update BOTH solid-hull `direct_contact` AND `hollow_cap`/`reinforce` voxels in base_albedo_ao & base_mat_ids!
        if inpainted_mask.any():
            if base_albedo_ao is not None:
                ao_str = float(preset.get("ao_strength", 0.35))
                em_in = base_emis[inpainted_mask, 3].astype(np.float32) * np.float32(1.0 / 255.0)
                eff_ao = 1.0 - (1.0 - em_in) * ao_str * (1.0 - np.clip(base_ao[inpainted_mask], 0.0, 1.0))
                in_rgb = np.clip(
                    np.round(base_unlit[inpainted_mask, :3].astype(np.float32) * eff_ao[:, None]),
                    0.0,
                    255.0,
                ).astype(np.uint8)
                base_albedo_ao[inpainted_mask, :3] = in_rgb
                if base_albedo_ao.ndim == 4 and base_albedo_ao.shape[-1] >= 4:
                    base_albedo_ao[inpainted_mask, 3] = 255
            if base_mat_ids is not None:
                donor_mat_mask = occ_base & (~inpainted_mask)
                if donor_mat_mask.any():
                    dom_mat = int(np.bincount(base_mat_ids[donor_mat_mask].astype(np.int32), minlength=16).argmax())
                else:
                    dom_mat = 0
                base_mat_ids[inpainted_mask] = np.uint8(dom_mat)

    base_baked = _crop_part_to_baked(
        part_id="base_hull",
        name="Base Hull",
        motion_type="static",
        occ_p=occ_base,
        color_map=base_lit,
        normal_map=base_norm,
        emissive_map=base_emis,
        team_map=base_team,
        ao_map=base_ao,
        pivot_norm=(0.5, 0.5),
        W=W,
        D=D,
        trim_empty_slices=trim_empty,
        parent_id=None,
        local_anchor_xy=(0.0, 0.0),
        motion=motion_spec_from_dict(None, legacy_motion_type="static"),
        frame_count=1,
        slices_per_frame=0,
        source_kind="cut_part",
        albedo_ao_map=base_albedo_ao,
        material_ids_map=base_mat_ids,
        caster_layer_default=caster_layer,
    )
    result: list[BakedPart] = [base_baked]
    baked_by_id: dict[str, BakedPart] = {"base_hull": base_baked}

    for p, pmask in carved_parts:
        p_parent = str(getattr(p, "parent_id", "base_hull") or "base_hull")
        p_motion = motion_spec_from_dict(
            getattr(p, "motion", None),
            legacy_motion_type=p.motion_type,
        )

        p_anchor = (0.0, 0.0)
        if p_parent != "base_hull" and p_parent in baked_by_id:
            p_anchor = baked_by_id[p_parent].attach_offset_xy
        elif (p.id == "tail_rotor" or p_motion.axis in ("x", "y")) and pmask.any() and occ_base.any():
            p_zs = np.where(pmask.any(axis=(1, 2)))[0]
            band = occ_base[int(p_zs[0]) : int(p_zs[-1]) + 1]
            if not band.any():
                band = occ_base
            band_xy = band.any(axis=0)
            bys, bxs = np.where(band_xy)
            cx_px = float(p.pivot[0]) * float(W)
            cy_px = float(p.pivot[1]) * float(D)
            d2 = (bxs.astype(np.float32) + 0.5 - cx_px) ** 2 + (bys.astype(np.float32) + 0.5 - cy_px) ** 2
            nearest = int(np.argmin(d2))
            ny = int(bys[nearest])
            nx = int(bxs[nearest])
            if p_motion.axis == "y":
                col_ys = bys[bxs == nx]
                ay = float(col_ys.mean()) + 0.5 if len(col_ys) > 0 else float(ny) + 0.5
                ax = float(nx) + 0.5
            else:
                row_xs = bxs[bys == ny]
                ax = float(row_xs.mean()) + 0.5 if len(row_xs) > 0 else float(nx) + 0.5
                ay = float(ny) + 0.5
            p_anchor = (round(ax - float(W) / 2.0, 4), round(ay - float(D) / 2.0, 4))

        baked_p = _crop_part_to_baked(
            part_id=p.id,
            name=p.name,
            motion_type=p.motion_type,
            occ_p=pmask,
            color_map=color_lit,
            normal_map=normal_rgba,
            emissive_map=emissive_rgba,
            team_map=team_rgba,
            ao_map=ao,
            pivot_norm=p.pivot,
            W=W,
            D=D,
            trim_empty_slices=trim_empty,
            parent_id=p_parent,
            local_anchor_xy=p_anchor,
            motion=p_motion,
            frame_count=1,
            slices_per_frame=0,
            source_kind="cut_part",
            albedo_ao_map=albedo_ao_rgb,
            material_ids_map=material_ids,
            caster_layer_default=caster_layer,
        )
        result.append(baked_p)
        baked_by_id[baked_p.id] = baked_p

    return result


# ---------------------------------------------------------------------------
# Geometry-Aware Auto-Fit 3D Split (v2.3)
# ---------------------------------------------------------------------------

AUTO_FIT_TEMPLATES = ("defense_turret", "heli_rotors", "warship_guns")


def _fill_slices_solid(occ: np.ndarray) -> np.ndarray:
    """Fill strictly enclosed 2D interior holes per XY slice so hollowing never skews area analysis."""
    Z = occ.shape[0]
    solid = occ.astype(bool, copy=True)
    for z in range(Z):
        if solid[z].any():
            solid[z] |= _find_enclosed_interior_2d(solid[z])
    return solid


def _largest_component_2d(mask_2d: np.ndarray) -> np.ndarray:
    """Return the largest 4-connected component in a 2D boolean mask (or mask_2d if empty)."""
    if not mask_2d.any():
        return mask_2d
    lbl, ncomp = label_connected_components_4(mask_2d)
    if ncomp <= 1:
        return mask_2d
    counts = np.bincount(lbl.ravel())
    counts[0] = 0
    best = int(np.argmax(counts))
    return lbl == best


def _suggest_defense_turret(occ: np.ndarray) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Auto-fit exact turret collar height, true ring pivot, turret radius, and barrel box."""
    Z, D, W = occ.shape
    if Z < 3 or D < 2 or W < 2 or not occ.any():
        fallback_part = PartRegion(
            id="main_turret",
            name="Main Turret",
            motion_type="turret",
            pivot=(0.5, 0.5),
            shapes=[
                ShapeSpec(type="cylinder", cx=0.5, cy=0.5, radius=0.32, z0=0.42, z1=1.0),
            ],
            override_rounding=None,
            override_hollow=None,
            visible=True,
        )
        return [part_region_to_dict(fallback_part)], {
            "template": "defense_turret",
            "z_collar": int(round(0.42 * Z)),
            "z_collar_norm": 0.42,
            "pivot": [0.5, 0.5],
            "radius": 0.32,
            "has_barrel": False,
            "covered_upper_pct": 0.0,
            "stranded_upper_voxels": 0,
        }

    solid = _fill_slices_solid(occ)
    areas = solid.sum(axis=(1, 2)).astype(np.float64)

    # 1. Lower Base Footprint (ignoring overhanging upper gun barrels!)
    base_z_end = max(2, int(round(0.22 * Z)))
    base_xy = solid[:base_z_end].any(axis=0)
    if not base_xy.any():
        base_xy = solid.any(axis=0)
    bys, bxs = np.where(base_xy)
    bx0, bx1 = int(bxs.min()), int(bxs.max())
    by0, by1 = int(bys.min()), int(bys.max())
    base_area = int(base_xy.sum())

    max_base_area = max(1.0, float(areas[: max(2, Z // 4)].max()))
    norm_a = areas / max_base_area

    # 2. Exact Turret Collar Height z_collar
    z_scan_lo = max(2, int(0.18 * Z))
    z_scan_hi = min(Z - 3, int(0.75 * Z))

    z_drop: int | None = None
    for z in range(z_scan_lo, z_scan_hi + 1):
        if z + 1 < Z and norm_a[z] < 0.56 and norm_a[z + 1] < 0.56:
            z_drop = z
            break
    if z_drop is None:
        for z in range(z_scan_lo, z_scan_hi + 1):
            if norm_a[z] < 0.56:
                z_drop = z
                break
    if z_drop is None:
        z_drop = max(2, min(Z - 2, int(round(0.45 * Z))))

    # Locate the first true collar valley at or above z_drop where the turret swells above
    z_collar: int | None = None
    valley_hi = min(Z - 3, int(0.75 * Z))
    for z in range(max(z_drop, 2), valley_hi + 1):
        if norm_a[z] <= 0.44 and norm_a[z] <= norm_a[z - 1] and norm_a[z] <= norm_a[z + 1]:
            win_top = min(Z, z + max(4, Z // 3))
            peak_above = float(norm_a[z + 1 : win_top].max()) if z + 1 < win_top else norm_a[z]
            if (peak_above - norm_a[z]) >= 0.03 and peak_above >= norm_a[z] * 1.15:
                z_collar = z
                break

    if z_collar is None:
        win_hi = min(Z - 2, z_drop + max(3, Z // 10))
        z_collar = z_drop + int(np.argmin(norm_a[z_drop : win_hi + 1]))

    z_collar = max(z_drop, min(Z - 2, int(z_collar)))
    z_collar_norm = round(z_collar / float(Z), 4)

    # 3. True Turret Center (cx, cy) from the collar slice's main ring component inside by0..by1
    collar_sl = solid[z_collar].copy()
    if by1 + 1 < D:
        collar_sl[by1 + 1 :, :] = False
    if by0 > 0:
        collar_sl[:by0, :] = False

    if not collar_sl.any():
        collar_band_hi = min(Z, z_collar + max(3, Z // 12))
        collar_sl = solid[z_collar:collar_band_hi].any(axis=0)
        if by1 + 1 < D:
            collar_sl[by1 + 1 :, :] = False
        if by0 > 0:
            collar_sl[:by0, :] = False

    main_collar = _largest_component_2d(collar_sl) if collar_sl.any() else base_xy
    cys, cxs = np.where(main_collar)
    cx = float((0.5 * (int(cxs.min()) + int(cxs.max()) + 1)) / float(W))
    cy = float((0.5 * (int(cys.min()) + int(cys.max()) + 1)) / float(D))
    cx = max(0.05, min(0.95, cx))
    cy = max(0.05, min(0.95, cy))

    xn = (np.arange(W, dtype=np.float32) + 0.5) / float(W)
    yn = (np.arange(D, dtype=np.float32) + 0.5) / float(D)

    # 4. Separate turret body (including side pods, radar dish, rear antennas) from narrow
    #    overhanging gun barrels extending past the base footprint!
    upper = occ[z_collar:]
    upper_xy = upper.any(axis=0)

    barrel_rows = np.zeros(D, dtype=bool)
    narrow_thresh_w = int(round(0.35 * W))
    if by1 + 1 < D and upper_xy[by1 + 1 :, :].any():
        for y in range(by1 + 1, D):
            xs_row = np.where(upper_xy[y])[0]
            if len(xs_row) > 0 and (int(xs_row.max()) - int(xs_row.min()) + 1) <= narrow_thresh_w:
                barrel_rows[y] = True
    if by0 > 0 and upper_xy[:by0, :].any():
        for y in range(0, by0):
            xs_row = np.where(upper_xy[y])[0]
            if len(xs_row) > 0 and (int(xs_row.max()) - int(xs_row.min()) + 1) <= narrow_thresh_w:
                barrel_rows[y] = True

    body_xy = upper_xy.copy()
    body_xy[barrel_rows, :] = False
    if not body_xy.any():
        body_xy = upper_xy

    px_pad = max(1.5 / float(W), 1.5 / float(D))
    if body_xy.any():
        b_ys, b_xs = np.where(body_xy)
        max_body_r = float(np.hypot(xn[b_xs] - cx, yn[b_ys] - cy).max())
    else:
        max_body_r = 0.28

    r_norm = min(0.58, max(0.10, max_body_r + px_pad))
    if barrel_rows.any():
        ov_ys, ov_xs = np.where(upper_xy & barrel_rows[:, None])
        if len(ov_xs) > 0:
            barrel_max_r = float(np.hypot(xn[ov_xs] - cx, yn[ov_ys] - cy).max())
            if barrel_max_r > max_body_r + px_pad:
                r_norm = min(r_norm, max(0.10, barrel_max_r - 1.5 / float(D)))

    cx_r = round(cx, 4)
    cy_r = round(cy, 4)
    r_r = round(r_norm, 4)

    cyl_shape = ShapeSpec(
        type="cylinder",
        cx=cx_r,
        cy=cy_r,
        radius=r_r,
        z0=z_collar_norm,
        z1=1.0,
    )
    shapes: list[ShapeSpec] = [cyl_shape]

    part_cyl = PartRegion(
        id="main_turret",
        name="Main Turret",
        motion_type="turret",
        pivot=(cx_r, cy_r),
        shapes=[cyl_shape],
        override_rounding=None,
        override_hollow=None,
        visible=True,
    )
    cyl_mask = evaluate_part_mask((Z, D, W), part_cyl)

    z_idx = np.arange(Z)[:, None, None]
    outside = occ & (z_idx >= z_collar) & (~cyl_mask)
    has_barrel = bool(outside.any())

    if has_barrel:
        ozs, oys, oxs = np.where(outside)
        ox0 = max(0, int(oxs.min()) - 2)
        ox1 = min(W, int(oxs.max()) + 3)

        oy0_raw = int(oys.min())
        oy1_raw = int(oys.max()) + 2
        cy_px = int(round(cy * D))
        if oy0_raw >= cy_px:
            oy0 = max(0, cy_px)
            oy1 = min(D, oy1_raw)
        elif oy1_raw <= cy_px:
            oy0 = max(0, oy0_raw - 1)
            oy1 = min(D, cy_px + 1)
        else:
            oy0 = max(0, oy0_raw - 1)
            oy1 = min(D, oy1_raw)

        oz0 = max(z_collar, int(ozs.min()) - 1)
        oz1 = min(Z, int(ozs.max()) + 2)

        bx0_n = round(ox0 / float(W), 4)
        bx1_n = 1.0 if ox1 >= W else round(ox1 / float(W), 4)
        by0_n = round(oy0 / float(D), 4)
        by1_n = 1.0 if oy1 >= D else round(oy1 / float(D), 4)
        bz0_n = max(z_collar_norm, round(oz0 / float(Z), 4))
        bz1_n = 1.0 if oz1 >= Z else round(oz1 / float(Z), 4)

        shapes.append(
            ShapeSpec(
                type="box",
                cx=round(0.5 * (bx0_n + bx1_n), 4),
                cy=round(0.5 * (by0_n + by1_n), 4),
                radius=round(0.5 * max(bx1_n - bx0_n, by1_n - by0_n), 4),
                x0=bx0_n,
                x1=bx1_n,
                y0=by0_n,
                y1=by1_n,
                z0=bz0_n,
                z1=bz1_n,
            )
        )

    part_full = PartRegion(
        id="main_turret",
        name="Main Turret",
        motion_type="turret",
        pivot=(cx_r, cy_r),
        shapes=shapes,
        override_rounding=None,
        override_hollow=None,
        visible=True,
    )
    full_mask = evaluate_part_mask((Z, D, W), part_full)

    # Airtight guard against sub-pixel rounding at shape boundaries
    still_outside = occ & (z_idx >= z_collar) & (~full_mask)
    if still_outside.any():
        ozs, oys, oxs = np.where(still_outside)
        if len(shapes) == 2:
            b = shapes[1]
            b.x0 = min(b.x0, max(0.0, round((int(oxs.min()) - 1) / float(W), 4)))
            b.x1 = max(b.x1, min(1.0, round((int(oxs.max()) + 2) / float(W), 4)))
            b.y0 = min(b.y0, max(0.0, round((int(oys.min()) - 1) / float(D), 4)))
            b.y1 = max(b.y1, min(1.0, round((int(oys.max()) + 2) / float(D), 4)))
            b.z0 = max(z_collar_norm, min(b.z0, round(max(z_collar, int(ozs.min())) / float(Z), 4)))
            b.z1 = max(b.z1, min(1.0, round((int(ozs.max()) + 1) / float(Z), 4)))
        else:
            r_fix = float(np.hypot(xn[oxs] - cx_r, yn[oys] - cy_r).max()) + px_pad
            cyl_shape.radius = round(min(0.85, max(cyl_shape.radius, r_fix)), 4)
            r_r = cyl_shape.radius
        full_mask = evaluate_part_mask((Z, D, W), part_full)

    total_upper = int(occ[z_collar:].sum())
    covered_upper = int((occ[z_collar:] & full_mask[z_collar:]).sum())
    stranded_upper = total_upper - covered_upper
    covered_upper_pct = round(100.0 * covered_upper / float(max(1, total_upper)), 2)

    detected = {
        "template": "defense_turret",
        "z_collar": int(z_collar),
        "z_collar_norm": float(z_collar_norm),
        "pivot": [float(cx_r), float(cy_r)],
        "radius": float(r_r),
        "has_barrel": bool(has_barrel),
        "covered_upper_pct": float(covered_upper_pct),
        "stranded_upper_voxels": int(stranded_upper),
        "base_bbox_xy": [bx0, by0, bx1, by1],
        "base_area": base_area,
    }
    return [part_region_to_dict(part_full)], detected


def _suggest_heli_rotors(occ: np.ndarray) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Auto-fit helicopter main rotor band (top 35% of Z) and optional rear tail rotor."""
    Z, D, W = occ.shape
    if Z < 3 or D < 2 or W < 2 or not occ.any():
        main_fb = PartRegion(
            id="main_rotor",
            name="Main Rotor",
            motion_type="rotor",
            pivot=(0.5, 0.46),
            shapes=[ShapeSpec(type="cylinder", cx=0.5, cy=0.46, radius=0.48, z0=0.78, z1=1.0)],
            override_rounding=0.0,
            override_hollow=False,
            visible=True,
        )
        return [part_region_to_dict(main_fb)], {
            "template": "heli_rotors",
            "z_rotor": int(round(0.78 * Z)),
            "z_rotor_norm": 0.78,
            "z_collar_norm": 0.78,
            "pivot": [0.5, 0.46],
            "radius": 0.48,
            "has_tail_rotor": False,
            "has_barrel": False,
            "covered_upper_pct": 0.0,
        }

    xn = (np.arange(W, dtype=np.float32) + 0.5) / float(W)
    yn = (np.arange(D, dtype=np.float32) + 0.5) / float(D)

    # Scan top 35% of Z to find the widest thin horizontal rotor blade band
    z_scan_lo = max(1, int(round(0.65 * Z)))
    spans = np.zeros(Z, dtype=np.float64)
    for z in range(z_scan_lo, Z):
        if occ[z].any():
            ys, xs = np.where(occ[z])
            xw = (int(xs.max()) - int(xs.min()) + 1) / float(W)
            yw = (int(ys.max()) - int(ys.min()) + 1) / float(D)
            spans[z] = max(xw, yw)

    z_peak = int(z_scan_lo + int(np.argmax(spans[z_scan_lo:])))
    peak_span = float(spans[z_peak])
    if peak_span <= 0.0:
        z_rotor_lo = max(1, int(round(0.78 * Z)))
    else:
        z_rotor_lo = z_peak
        while z_rotor_lo > z_scan_lo and spans[z_rotor_lo - 1] >= 0.65 * peak_span:
            z_rotor_lo -= 1

    rotor_xy = occ[z_rotor_lo:].any(axis=0)
    if rotor_xy.any():
        rys, rxs = np.where(rotor_xy)
        cx = float((0.5 * (int(rxs.min()) + int(rxs.max()) + 1)) / float(W))
        cy = float((0.5 * (int(rys.min()) + int(rys.max()) + 1)) / float(D))

        # Refine hub center using compact rotor mast directly beneath rotor band if present
        if z_rotor_lo > 0 and occ[z_rotor_lo - 1].any():
            mast_c = _largest_component_2d(occ[z_rotor_lo - 1])
            mys, mxs = np.where(mast_c)
            mw = (int(mxs.max()) - int(mxs.min()) + 1) / float(W)
            md = (int(mys.max()) - int(mys.min()) + 1) / float(D)
            if max(mw, md) < 0.45 * max(peak_span, 1e-4):
                mcx = float((0.5 * (int(mxs.min()) + int(mxs.max()) + 1)) / float(W))
                mcy = float((0.5 * (int(mys.min()) + int(mys.max()) + 1)) / float(D))
                if (int(rxs.min()) / float(W) <= mcx <= (int(rxs.max()) + 1) / float(W)) and (
                    int(rys.min()) / float(D) <= mcy <= (int(rys.max()) + 1) / float(D)
                ):
                    cx, cy = mcx, mcy

        px_pad = max(2.0 / float(W), 2.0 / float(D))
        r_rotor = float(np.hypot(xn[rxs] - cx, yn[rys] - cy).max()) + px_pad
        r_rotor = min(0.75, max(0.15, r_rotor))
    else:
        cx, cy, r_rotor = 0.5, 0.46, 0.48

    z0_norm = round(z_rotor_lo / float(Z), 4)
    cx_r = round(cx, 4)
    cy_r = round(cy, 4)
    r_r = round(r_rotor, 4)

    main_rotor = PartRegion(
        id="main_rotor",
        name="Main Rotor",
        motion_type="rotor",
        pivot=(cx_r, cy_r),
        shapes=[
            ShapeSpec(
                type="cylinder",
                cx=cx_r,
                cy=cy_r,
                radius=r_r,
                z0=z0_norm,
                z1=1.0,
            )
        ],
        override_rounding=0.0,
        override_hollow=False,
        visible=True,
    )
    parts: list[PartRegion] = [main_rotor]

    main_mask = evaluate_part_mask((Z, D, W), main_rotor)
    rotor_total = int(occ[z_rotor_lo:].sum())
    rotor_cov = int((occ[z_rotor_lo:] & main_mask[z_rotor_lo:]).sum())
    covered_pct = round(100.0 * rotor_cov / float(max(1, rotor_total)), 2)

    # Optional rear tail rotor if an elongated narrow rear tail exists (y < 0.28 * D)
    has_tail = False
    tail_y_cut = max(2, int(round(0.28 * D)))
    if z_rotor_lo > 1 and tail_y_cut < D:
        below_rotor = occ[:z_rotor_lo]
        tail_zone = below_rotor[:, :tail_y_cut, :]
        if tail_zone.any():
            tzs, tys, txs = np.where(tail_zone)
            ty_min = int(tys.min())
            if ty_min < int(round(0.24 * D)):
                tip_y_hi = min(tail_y_cut - 1, ty_min + max(3, int(round(0.10 * D))))
                tip_zone = below_rotor[:, ty_min : tip_y_hi + 1, :]
                tpzs, tpys, tpxs = np.where(tip_zone)
                tip_w = int(tpxs.max()) - int(tpxs.min()) + 1

                mid_occ = below_rotor[:, int(round(0.32 * D)) : int(round(0.75 * D)), :]
                mid_w = W
                if mid_occ.any():
                    _, _, mxs = np.where(mid_occ)
                    mid_w = max(1, int(mxs.max()) - int(mxs.min()) + 1)

                if tip_w <= int(round(0.65 * mid_w)):
                    has_tail = True
                    tx = float((0.5 * (int(tpxs.min()) + int(tpxs.max()) + 1)) / float(W))
                    ty = float((0.5 * (ty_min + int(tpys.min()) + ty_min + int(tpys.max()) + 1)) / float(D))
                    tr = float(np.hypot(xn[tpxs] - tx, yn[ty_min + tpys] - ty).max()) + max(
                        2.0 / float(W), 2.0 / float(D)
                    )
                    tr = min(0.18, max(0.08, tr))
                    tz0 = max(0, int(tpzs.min()) - 1)
                    tz1 = min(z_rotor_lo, int(tpzs.max()) + 2)
                    tz0_n = round(tz0 / float(Z), 4)
                    tz1_n = min(z0_norm, round(tz1 / float(Z), 4))
                    if tz1_n <= tz0_n:
                        tz1_n = min(1.0, round(min(Z, tz0 + 2) / float(Z), 4))
                    parts.append(
                        PartRegion(
                            id="tail_rotor",
                            name="Tail Rotor",
                            motion_type="rotor",
                            pivot=(round(tx, 4), round(ty, 4)),
                            shapes=[
                                ShapeSpec(
                                    type="cylinder",
                                    cx=round(tx, 4),
                                    cy=round(ty, 4),
                                    radius=round(tr, 4),
                                    z0=tz0_n,
                                    z1=tz1_n,
                                )
                            ],
                            override_rounding=0.0,
                            override_hollow=False,
                            visible=True,
                        )
                    )

    detected = {
        "template": "heli_rotors",
        "z_rotor": int(z_rotor_lo),
        "z_rotor_norm": float(z0_norm),
        "z_collar_norm": float(z0_norm),
        "pivot": [float(cx_r), float(cy_r)],
        "radius": float(r_r),
        "has_tail_rotor": bool(has_tail),
        "has_barrel": False,
        "covered_upper_pct": float(covered_pct),
    }
    return [part_region_to_dict(p) for p in parts], detected


def _suggest_warship_guns(occ: np.ndarray) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Auto-fit warship deck height, front/rear turret cylinders, and peak radar mast cylinder."""
    Z, D, W = occ.shape
    if Z < 3 or D < 2 or W < 2 or not occ.any():
        default_parts = [
            PartRegion(
                id="front_turret",
                name="Front Turret",
                motion_type="turret",
                pivot=(0.5, 0.74),
                shapes=[ShapeSpec(type="cylinder", cx=0.5, cy=0.74, radius=0.16, z0=0.42, z1=0.82)],
            ),
            PartRegion(
                id="rear_turret",
                name="Rear Turret",
                motion_type="turret",
                pivot=(0.5, 0.24),
                shapes=[ShapeSpec(type="cylinder", cx=0.5, cy=0.24, radius=0.15, z0=0.42, z1=0.82)],
            ),
            PartRegion(
                id="radar_mast",
                name="Radar Array",
                motion_type="radar",
                pivot=(0.5, 0.48),
                shapes=[ShapeSpec(type="cylinder", cx=0.5, cy=0.48, radius=0.14, z0=0.74, z1=1.0)],
                override_rounding=0.0,
                override_hollow=False,
            ),
        ]
        return [part_region_to_dict(p) for p in default_parts], {
            "template": "warship_guns",
            "z_deck": int(round(0.42 * Z)),
            "z_deck_norm": 0.42,
            "z_collar_norm": 0.42,
            "pivot": [0.5, 0.74],
            "radius": 0.16,
            "has_barrel": False,
            "parts_count": len(default_parts),
        }

    solid = _fill_slices_solid(occ)
    areas = solid.sum(axis=(1, 2)).astype(np.float64)
    max_base_area = max(1.0, float(areas[: max(2, Z // 3)].max()))
    norm_a = areas / max_base_area

    z_scan_lo = max(2, int(round(0.20 * Z)))
    z_scan_hi = min(Z - 3, int(round(0.75 * Z)))
    z_deck = None
    for z in range(z_scan_lo, z_scan_hi + 1):
        if norm_a[z] < 0.55:
            z_deck = z
            break
    if z_deck is None:
        z_deck = max(2, min(Z - 3, int(round(0.45 * Z))))
    z_deck_norm = round(z_deck / float(Z), 4)

    xn = (np.arange(W, dtype=np.float32) + 0.5) / float(W)
    yn = (np.arange(D, dtype=np.float32) + 0.5) / float(D)
    px_pad = max(1.5 / float(W), 1.5 / float(D))

    # Peak radar mast at top of superstructure
    occ_zs = np.where(occ.any(axis=(1, 2)))[0]
    z_top = int(occ_zs[-1]) if len(occ_zs) > 0 else Z - 1
    z_radar_lo = max(z_deck + 1, min(z_top, z_top - max(2, int(round(0.22 * Z)))))
    if z_radar_lo >= Z:
        z_radar_lo = max(z_deck, Z - 2)

    radar_sub = occ[z_radar_lo:]
    if radar_sub.any():
        r_xy = _largest_component_2d(radar_sub.any(axis=0))
        rys, rxs = np.where(r_xy)
        rx = float((0.5 * (int(rxs.min()) + int(rxs.max()) + 1)) / float(W))
        ry = float((0.5 * (int(rys.min()) + int(rys.max()) + 1)) / float(D))
        rr = float(np.hypot(xn[rxs] - rx, yn[rys] - ry).max()) + px_pad
        rr = min(0.24, max(0.08, rr))
    else:
        rx, ry, rr = 0.5, 0.48, 0.14
    z_radar_norm = round(z_radar_lo / float(Z), 4)

    # Front deck region (y > 0.58 * D) and Rear deck region (y < 0.42 * D)
    y_front_lo = max(0, min(D - 1, int(round(0.58 * D))))
    y_rear_hi = max(1, min(D, int(round(0.42 * D))))
    z_turret_hi = max(z_deck + 1, z_radar_lo)

    def _fit_deck_turret(
        part_id: str,
        name: str,
        y_slice: slice,
        y_offset: int,
        fallback_cy: float,
    ) -> PartRegion:
        sub = occ[z_deck:z_turret_hi, y_slice, :]
        if not sub.any():
            sub = occ[z_deck:, y_slice, :]
            z_hi_eff = Z
        else:
            z_hi_eff = z_turret_hi

        if sub.any():
            sub_zs = np.where(sub.any(axis=(1, 2)))[0]
            tz0 = z_deck + int(sub_zs[0])
            tz1 = min(z_hi_eff, z_deck + int(sub_zs[-1]) + 1)
            sub_xy = _largest_component_2d(sub.any(axis=0))
            sys_idx, sxs_idx = np.where(sub_xy)
            tcx = float((0.5 * (int(sxs_idx.min()) + int(sxs_idx.max()) + 1)) / float(W))
            tcy = float((0.5 * (y_offset + int(sys_idx.min()) + y_offset + int(sys_idx.max()) + 1)) / float(D))
            tr = float(np.hypot(xn[sxs_idx] - tcx, yn[y_offset + sys_idx] - tcy).max()) + px_pad
            tr = min(0.24, max(0.08, tr))
            tz0_n = round(tz0 / float(Z), 4)
            tz1_n = 1.0 if tz1 >= Z else round(tz1 / float(Z), 4)
            if tz1_n <= tz0_n:
                tz1_n = min(1.0, round(min(Z, tz0 + 2) / float(Z), 4))
        else:
            tcx, tcy, tr = 0.5, fallback_cy, 0.15
            tz0_n = z_deck_norm
            tz1_n = min(1.0, max(z_deck_norm + 0.12, z_radar_norm))

        tcx_r = round(max(0.05, min(0.95, tcx)), 4)
        tcy_r = round(max(0.05, min(0.95, tcy)), 4)
        tr_r = round(tr, 4)
        return PartRegion(
            id=part_id,
            name=name,
            motion_type="turret",
            pivot=(tcx_r, tcy_r),
            shapes=[
                ShapeSpec(
                    type="cylinder",
                    cx=tcx_r,
                    cy=tcy_r,
                    radius=tr_r,
                    z0=tz0_n,
                    z1=tz1_n,
                )
            ],
            override_rounding=None,
            override_hollow=None,
            visible=True,
        )

    front_turret = _fit_deck_turret("front_turret", "Front Turret", slice(y_front_lo, D), y_front_lo, 0.74)
    rear_turret = _fit_deck_turret("rear_turret", "Rear Turret", slice(0, y_rear_hi), 0, 0.24)
    radar_mast = PartRegion(
        id="radar_mast",
        name="Radar Array",
        motion_type="radar",
        pivot=(round(rx, 4), round(ry, 4)),
        shapes=[
            ShapeSpec(
                type="cylinder",
                cx=round(rx, 4),
                cy=round(ry, 4),
                radius=round(rr, 4),
                z0=z_radar_norm,
                z1=1.0,
            )
        ],
        override_rounding=0.0,
        override_hollow=False,
        visible=True,
    )

    parts = [front_turret, rear_turret, radar_mast]
    detected = {
        "template": "warship_guns",
        "z_deck": int(z_deck),
        "z_deck_norm": float(z_deck_norm),
        "z_collar_norm": float(z_deck_norm),
        "z_radar": int(z_radar_lo),
        "z_radar_norm": float(z_radar_norm),
        "pivot": [float(front_turret.pivot[0]), float(front_turret.pivot[1])],
        "radius": float(front_turret.shapes[0].radius),
        "has_barrel": False,
        "parts_count": len(parts),
    }
    return [part_region_to_dict(p) for p in parts], detected


def suggest_auto_fit_parts(
    vol: VoxelVolume,
    template: str = "defense_turret",
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Geometry-aware Auto-Fit 3D Split for defense turrets, helicopter rotors, and warship guns.

    Analyzes `vol.occ` `(Z, D, W)` (`z=0` bottom .. `z=Z-1` top, `y=0` BACK .. `y=D-1` FRONT,
    `x=0` LEFT .. `x=W-1` RIGHT) and returns `(parts_dicts, detected_metadata)`.
    """
    tpl = str(template or "defense_turret").strip().lower()
    occ = np.asarray(vol.occ, dtype=bool)
    if tpl == "defense_turret":
        return _suggest_defense_turret(occ)
    if tpl == "heli_rotors":
        return _suggest_heli_rotors(occ)
    if tpl == "warship_guns":
        return _suggest_warship_guns(occ)
    raise ValueError(
        f"Unsupported auto-fit template '{template}'. Expected one of {AUTO_FIT_TEMPLATES}."
    )

