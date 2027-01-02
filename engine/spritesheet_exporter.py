"""Spritesheet & Path-A Exporter (`v1.5.3`) — Single-Pass DDA with Decoded ST-AN Normals,
Projected Ground Shadows, Godot 4.4 SpriteFrames/CanvasTexture `.tres`, Loop-Seam Auditing,
and Articulated Path-A Bundle Export.

Clean-Room MIT Attribution: 4-pass orthographic DDA sub-pixel 2x interleaving inspired by
`sp00nznet/tiberiansun-recomp` (MIT, `hdvox`); pure NumPy clean-room implementation.

Dependencies: NumPy, Pillow, and Python stdlib only.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .csg_voxel import CompiledCsgPart
from .distance_field import extract_skin_mask
from .exporter import (
    SUBPIXEL_4PASS_DDA_OFFSETS,
    export_asset_bundle,
    scale2x_guided_volume,
    subpixel_hd_2x_volume,
)
from .inverse_ref import (
    _shade_rgb,
    camera_basis_vs,
    compute_cast_shadow_mask_dda,
    render_parts_orthographic_dda,
)
from .maps import encode_normal_map
from .materials import decode_octahedral_u8
from .palette import snap_rgb_pts_oklab
from .types import BakedPart, ViewBundle, motion_spec_from_dict
from .vsvox import decode_vsvox


def _safe_id(name: str) -> str:
    cleaned = "".join(c if (c.isalnum() or c in ("_", "-")) else "_" for c in str(name).strip()).strip("_")
    return cleaned or "asset"


def _resolve_parts_world_transforms_memo(
    parts: list[CompiledCsgPart],
    canonical_dz: float = 1.0,
) -> None:
    """Resolve hierarchical `(world_pos_vs, world_yaw_deg)` safely regardless of part ordering."""
    n = len(parts)
    done = [False] * n
    visiting = [False] * n

    def _visit(idx: int) -> None:
        if done[idx] or visiting[idx]:
            return
        visiting[idx] = True
        cp = parts[idx]
        pidx = cp.parent_idx
        if pidx < 0 or pidx >= n or pidx == idx:
            cp.world_pos_vs = (
                float(cp.attach_xyz[0]),
                float(cp.attach_xyz[1]),
                float(cp.attach_xyz[2]) * float(canonical_dz),
            )
            cp.world_yaw_deg = float(cp.base_yaw_deg)
        else:
            _visit(pidx)
            par = parts[pidx]
            ax, ay, az = cp.attach_xyz
            rad = math.radians(float(par.world_yaw_deg))
            c, s = math.cos(rad), math.sin(rad)
            rx = float(ax) * c - float(ay) * s
            ry = float(ax) * s + float(ay) * c
            cp.world_pos_vs = (
                float(par.world_pos_vs[0]) + rx,
                float(par.world_pos_vs[1]) + ry,
                float(par.world_pos_vs[2]) + float(az) * float(canonical_dz),
            )
            cp.world_yaw_deg = float(par.world_yaw_deg) + float(cp.base_yaw_deg)
        visiting[idx] = False
        done[idx] = True

    for i in range(n):
        _visit(i)


def _extract_part_frame_raw(
    part: dict[str, Any],
    frame_idx: int,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Extract `(occ, skin_tex0_rgb, skin_tex1_rgba)` safely for mixed single/multi-frame parts."""
    fc = max(1, int(part.get("frame_count", 1)))
    p_fi = (int(frame_idx) % fc) if fc > 1 else 0
    extras = part.get("extra_frames") or []
    if p_fi > 0 and p_fi <= len(extras):
        ef = extras[p_fi - 1]
        return (
            np.asarray(ef["occ"], dtype=bool),
            np.asarray(ef["skin_tex0_rgb"], dtype=np.uint8),
            np.asarray(ef["skin_tex1_rgba"], dtype=np.uint8),
        )
    return (
        np.asarray(part["occ"], dtype=bool),
        np.asarray(part["skin_tex0_rgb"], dtype=np.uint8),
        np.asarray(part["skin_tex1_rgba"], dtype=np.uint8),
    )


def vsvox_decoded_to_compiled_parts(
    dec: dict[str, Any],
    frame_idx: int = 0,
) -> tuple[list[CompiledCsgPart], list[np.ndarray]]:
    """Convert a decoded `.vsvox` dictionary at `frame_idx` into `(CompiledCsgPart[], normals_w_by_part[])`.

    - Handles mixed multi-frame / single-frame hierarchies (`p_fi = frame_idx % fc if fc > 1 else 0`).
    - Reads `extra_frames[p_fi - 1]` by explicit dict keys (`occ`, `skin_tex0_rgb`, `skin_tex1_rgba`).
    - Scatters skin entries via `np.argwhere(extract_skin_mask(f_occ))`, fills interior with `interior_rgb`.
    - Unpacks `emissive_mask` & `team_mask` from `skin_tex1_rgba[:, 2]`.
    - Accumulates `parent_idx` transforms + `attach_deltas` and decodes `ST-AN` octahedral normals rotated by `world_yaw_deg`.
    """
    raw_parts = list(dec.get("parts") or [])
    can_dz = max(1e-5, float(dec.get("canonical_dz", 1.0)))

    # Index attach_deltas by (part_idx, parent_frame_idx)
    att_delta_map: dict[tuple[int, int], tuple[float, float, float]] = {}
    for ad in dec.get("attach_deltas") or []:
        p_idx = int(ad.get("part_idx", -1))
        pf_idx = int(ad.get("parent_frame_idx", 0))
        dxyz = ad.get("delta_xyz") or (0.0, 0.0, 0.0)
        att_delta_map[(p_idx, pf_idx)] = (float(dxyz[0]), float(dxyz[1]), float(dxyz[2]))

    compiled: list[CompiledCsgPart] = []
    local_normals_list: list[tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]] = []

    for pi, part in enumerate(raw_parts):
        f_occ, f_skin0, f_skin1 = _extract_part_frame_raw(part, frame_idx)
        Z, D, W = f_occ.shape

        rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
        ir, ig, ib = part.get("interior_rgb", (128, 128, 128))
        if f_occ.any():
            rgb[f_occ] = (int(ir), int(ig), int(ib))

        emissive_mask = np.zeros((Z, D, W), dtype=np.float32)
        team_mask = np.zeros((Z, D, W), dtype=np.float32)
        material_ids = np.full((Z, D, W), -1, dtype=np.int16)

        skin_coords = np.argwhere(extract_skin_mask(f_occ)) if f_occ.any() else np.zeros((0, 3), dtype=np.int64)
        n_skin = min(int(skin_coords.shape[0]), int(f_skin0.shape[0]), int(f_skin1.shape[0]))
        if n_skin > 0:
            zz = skin_coords[:n_skin, 0]
            yy = skin_coords[:n_skin, 1]
            xx = skin_coords[:n_skin, 2]
            rgb[zz, yy, xx] = f_skin0[:n_skin, :3]
            byte2 = f_skin1[:n_skin, 2]
            emissive_mask[zz, yy, xx] = (byte2 & 0x0F).astype(np.float32) / np.float32(15.0)
            team_mask[zz, yy, xx] = ((byte2 >> 4) & 0x0F).astype(np.float32) / np.float32(15.0)
            material_ids[zz, yy, xx] = ((f_skin1[:n_skin, 3] >> 4) & 0x0F).astype(np.int16)
            stan_local = decode_octahedral_u8(f_skin1[:n_skin, :2])
        else:
            zz = yy = xx = np.zeros((0,), dtype=np.int64)
            stan_local = np.zeros((0, 3), dtype=np.float32)

        pidx = int(part.get("parent_idx", -1))
        ax, ay, az_phys = (float(v) for v in (part.get("attach_xyz") or (0.0, 0.0, 0.0))[:3])
        if 0 <= pidx < len(raw_parts):
            par_fc = max(1, int(raw_parts[pidx].get("frame_count", 1)))
            par_fi = (int(frame_idx) % par_fc) if par_fc > 1 else 0
            dxyz = att_delta_map.get((pi, par_fi))
            if dxyz is not None:
                ax += dxyz[0]
                ay += dxyz[1]
                az_phys += dxyz[2]

        piv = tuple(float(v) for v in (part.get("pivot_xyz") or (0.0, 0.0, 0.0))[:3])
        parent_id = str(raw_parts[pidx]["id"]) if 0 <= pidx < len(raw_parts) else None
        cp = CompiledCsgPart(
            part_id=str(part["id"]),
            parent_id=parent_id,
            parent_idx=pidx,
            occ=f_occ,
            rgb=rgb,
            albedo_ao_rgb=None,
            color_tag_ids=np.full((Z, D, W), -1, dtype=np.int16),
            color_tag_names=[],
            team_mask=team_mask,
            emissive_mask=emissive_mask,
            material_ids=material_ids,
            pivot_xyz=(piv[0], piv[1], piv[2]),
            attach_xyz=(ax, ay, az_phys / can_dz),
            attach_mode="free",
            base_yaw_deg=float(part.get("base_yaw_deg", 0.0)),
            mirror_x=False,
            caster_layer_default=int(part.get("caster_layer_default", 0)),
            motion=dict(part.get("motion") or {}),
            recoil=dict(part.get("recoil") or {}),
        )
        compiled.append(cp)
        local_normals_list.append((zz, yy, xx, stan_local))

    _resolve_parts_world_transforms_memo(compiled, canonical_dz=can_dz)

    normals_w_by_part: list[np.ndarray] = []
    for cp, (zz, yy, xx, stan_local) in zip(compiled, local_normals_list):
        Z, D, W = cp.occ.shape
        nw_grid = np.zeros((Z, D, W, 3), dtype=np.float32)
        nw_grid[..., 2] = 1.0
        if zz.size > 0:
            wyr = math.radians(float(cp.world_yaw_deg))
            cw, sw = math.cos(wyr), math.sin(wyr)
            nx, ny, nz = stan_local[:, 0], stan_local[:, 1], stan_local[:, 2]
            nw = np.stack((cw * nx - sw * ny, sw * nx + cw * ny, nz), axis=-1)
            nlen = np.sqrt(np.sum(nw * nw, axis=-1, keepdims=True))
            nw_grid[zz, yy, xx] = (nw / np.maximum(nlen, np.float32(1e-6))).astype(np.float32)
        normals_w_by_part.append(nw_grid)

    return compiled, normals_w_by_part


def audit_clip_loop_seam(
    frames_rgba: list[np.ndarray] | np.ndarray,
    *,
    max_seam_ratio: float = 2.5,
    min_boundary_iou: float = 0.45,
    pixel_scale: float = 1.0,
) -> dict[str, Any]:
    """Audit visual continuity between last frame and first frame of a looping animation clip."""
    frames = [np.asarray(f, dtype=np.uint8) for f in frames_rgba]
    n = len(frames)
    if n < 2:
        return {
            "frame_count": n,
            "com_delta_px": 0.0,
            "boundary_iou": 1.0,
            "step_com_mean_px": 0.0,
            "seam_ratio": 0.0,
            "seam_ok": True,
        }

    masks: list[np.ndarray] = []
    coms: list[tuple[float, float]] = []
    for fr in frames:
        m = fr[..., 3] > 0
        masks.append(m)
        ys, xs = np.nonzero(m)
        if xs.size > 0:
            coms.append((float(xs.mean()) + 0.5, float(ys.mean()) + 0.5))
        else:
            coms.append((fr.shape[1] * 0.5, fr.shape[0] * 0.5))

    step_dists = [
        math.hypot(coms[i + 1][0] - coms[i][0], coms[i + 1][1] - coms[i][1])
        for i in range(n - 1)
    ]
    step_com_mean_px = float(np.mean(step_dists)) if step_dists else 0.0
    com_delta_px = float(math.hypot(coms[0][0] - coms[-1][0], coms[0][1] - coms[-1][1]))

    inter = int(np.logical_and(masks[-1], masks[0]).sum())
    union = int(np.logical_or(masks[-1], masks[0]).sum())
    boundary_iou = float(inter / union) if union > 0 else 1.0

    seam_ratio = com_delta_px / max(step_com_mean_px, 0.5 * max(0.01, float(pixel_scale)))
    seam_ok = bool((boundary_iou >= float(min_boundary_iou)) and (seam_ratio <= float(max_seam_ratio)))
    return {
        "frame_count": n,
        "com_delta_px": round(com_delta_px, 4),
        "boundary_iou": round(boundary_iou, 4),
        "step_com_mean_px": round(step_com_mean_px, 4),
        "seam_ratio": round(seam_ratio, 4),
        "seam_ok": seam_ok,
    }


def _compute_unified_sheet_bounds(
    frame_bundles: dict[int, tuple[list[CompiledCsgPart], list[np.ndarray]]],
    *,
    dirs: int,
    elev_deg: float,
    canonical_dz: float,
    sun_unit: np.ndarray,
    shadow_mode: str,
    pad_px: int = 4,
) -> tuple[int, int, float, float]:
    """Compute unified `(W, H, cx_px, cy_px)` across all frames and yaw directions (`0 px` anchor jitter)."""
    world_pts_list: list[np.ndarray] = []
    for parts_f, _norms_f in frame_bundles.values():
        for cp in parts_f:
            Z, D, W = cp.occ.shape
            if W == 0 or D == 0 or Z == 0 or not cp.occ.any():
                continue
            zs_nz = np.where(cp.occ.any(axis=(1, 2)))[0]
            ys_nz = np.where(cp.occ.any(axis=(0, 2)))[0]
            xs_nz = np.where(cp.occ.any(axis=(0, 1)))[0]
            x0, x1 = float(xs_nz[0]), float(xs_nz[-1] + 1)
            y0, y1 = float(ys_nz[0]), float(ys_nz[-1] + 1)
            z0, z1 = float(zs_nz[0]), float(zs_nz[-1] + 1)
            piv = cp.pivot_xyz
            lx = np.array([x0 - piv[0], x1 - piv[0]], dtype=np.float64)
            ly = np.array([y0 - piv[1], y1 - piv[1]], dtype=np.float64)
            lz = np.array([(z0 - piv[2]) * canonical_dz, (z1 - piv[2]) * canonical_dz], dtype=np.float64)
            gx, gy, gz = np.meshgrid(lx, ly, lz, indexing="ij")
            wyr = math.radians(float(cp.world_yaw_deg))
            cw, sw = math.cos(wyr), math.sin(wyr)
            wx = cp.world_pos_vs[0] + cw * gx.ravel() - sw * gy.ravel()
            wy = cp.world_pos_vs[1] + sw * gx.ravel() + cw * gy.ravel()
            wz = cp.world_pos_vs[2] + gz.ravel()
            pts = np.stack((wx, wy, wz), axis=-1)
            world_pts_list.append(pts)
            if shadow_mode == "projected" and float(sun_unit[2]) > 0.05:
                k_x = -float(sun_unit[0]) / float(sun_unit[2])
                k_y = -float(sun_unit[1]) / float(sun_unit[2])
                sh_pts = np.stack((wx + wz * k_x, wy + wz * k_y, np.zeros_like(wz)), axis=-1)
                world_pts_list.append(sh_pts)

    if not world_pts_list:
        return (32, 32, 16.0, 20.0)

    all_pts = np.concatenate(world_pts_list, axis=0)
    min_sx, max_sx = 1e9, -1e9
    min_sy, max_sy = 1e9, -1e9
    for d_idx in range(dirs):
        yaw_deg = (360.0 * float(d_idx)) / float(dirs)
        cb = camera_basis_vs(yaw_deg, elev_deg)
        sx = all_pts @ cb["right"]
        sy = all_pts @ cb["up"]
        min_sx = min(min_sx, float(sx.min()))
        max_sx = max(max_sx, float(sx.max()))
        min_sy = min(min_sy, float(sy.min()))
        max_sy = max(max_sy, float(sy.max()))

    cx_px = float(math.ceil(-min_sx + pad_px))
    cy_px = float(math.ceil(max_sy + pad_px))
    W_out = max(4, int(math.ceil(cx_px + max_sx + pad_px)))
    H_out = max(4, int(math.ceil(cy_px - min_sy + pad_px)))
    return (W_out, H_out, cx_px, cy_px)


def _apply_outline_2d(
    fg_mask: np.ndarray,
    mode: int,
    *,
    exterior_only: bool = False,
) -> np.ndarray:
    """Return boolean mask of 4-neighbor (`mode==1`) or 8-neighbor (`mode>=2`) silhouette border.

    When `exterior_only=True`, restricts the outline strictly to transparent pixels 4-connected to the
    outer canvas boundary so interior windows, balconies, and `hoop` negative-space openings never plug.
    """
    if mode <= 0 or not fg_mask.any():
        return np.zeros_like(fg_mask, dtype=bool)
    p = np.pad(fg_mask, 1, mode="constant", constant_values=False)
    dil = p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    if mode >= 2:
        dil |= p[:-2, :-2] | p[:-2, 2:] | p[2:, :-2] | p[2:, 2:]
    out = dil & (~fg_mask)
    if exterior_only and out.any():
        from .volumetric_qa import exterior_sky_flood_fill_2d

        out &= exterior_sky_flood_fill_2d(fg_mask)
    return out


def _build_godot4_frames_tres(
    *,
    asset_id: str,
    sheet_filename: str,
    normal_filename: str | None,
    animations: dict[str, dict[str, Any]],
    godot_res_dir: str = "",
) -> str:
    """Generate strict Godot 4.4 `SpriteFrames` `.tres` (with optional `CanvasTexture` diffuse+normal)."""
    res_clean = str(godot_res_dir or "").strip().strip("/")
    res_prefix = f"res://{res_clean}/" if res_clean else ""
    has_normal = bool(normal_filename)

    unique_cells: list[tuple[str, int, int, int, int]] = []
    seen_cell_ids: set[str] = set()
    for anim in animations.values():
        d_idx = int(anim["dir_idx"])
        for fr in anim["frames"]:
            f_idx = int(fr["frame_idx"])
            sub_id = f"AtlasTexture_d{d_idx:02d}_f{f_idx:02d}"
            if sub_id not in seen_cell_ids:
                seen_cell_ids.add(sub_id)
                unique_cells.append((sub_id, int(fr["x"]), int(fr["y"]), int(fr["w"]), int(fr["h"])))

    n_ext = 2 if has_normal else 1
    n_sub = (1 if has_normal else 0) + len(unique_cells)
    load_steps = 1 + n_ext + n_sub

    lines: list[str] = [
        f'[gd_resource type="SpriteFrames" load_steps={load_steps} format=3]',
        "",
        f'[ext_resource type="Texture2D" path="{res_prefix}{sheet_filename}" id="1_diffuse"]',
    ]
    if has_normal:
        lines.append(f'[ext_resource type="Texture2D" path="{res_prefix}{normal_filename}" id="2_normal"]')
    lines.append("")

    if has_normal:
        lines.extend(
            [
                '[sub_resource type="CanvasTexture" id="CanvasTexture_sheet"]',
                'diffuse_texture = ExtResource("1_diffuse")',
                'normal_texture = ExtResource("2_normal")',
                "texture_filter = 1",
                "",
            ]
        )
        atlas_ref = 'SubResource("CanvasTexture_sheet")'
    else:
        atlas_ref = 'ExtResource("1_diffuse")'

    for sub_id, x, y, w, h in unique_cells:
        lines.extend(
            [
                f'[sub_resource type="AtlasTexture" id="{sub_id}"]',
                f"atlas = {atlas_ref}",
                f"region = Rect2({x}, {y}, {w}, {h})",
                "",
            ]
        )

    lines.append("[resource]")
    anim_blocks: list[str] = []
    for anim_name, anim in animations.items():
        d_idx = int(anim["dir_idx"])
        frame_strs: list[str] = []
        for fr in anim["frames"]:
            f_idx = int(fr["frame_idx"])
            sub_id = f"AtlasTexture_d{d_idx:02d}_f{f_idx:02d}"
            dur_rel = max(0.01, float(fr.get("duration_rel", 1.0)))
            if abs(dur_rel - 1.0) <= 1e-4:
                dur_s = "1.0"
            else:
                dur_s = f"{dur_rel:.4f}".rstrip("0")
                if dur_s.endswith("."):
                    dur_s += "0"
            frame_strs.append(
                "{\n"
                f'"duration": {dur_s},\n'
                f'"texture": SubResource("{sub_id}")\n'
                "}"
            )
        loop_s = "true" if bool(anim["loop"]) else "false"
        fps_f = float(anim["fps"])
        anim_blocks.append(
            "{\n"
            f'"frames": [{", ".join(frame_strs)}],\n'
            f'"loop": {loop_s},\n'
            f'"name": &"{anim_name}",\n'
            f'"speed": {fps_f:.4g}\n'
            "}"
        )
    lines.append(f"animations = [{', '.join(anim_blocks)}]")
    lines.append("")
    return "\n".join(lines)


def _close_interior_pinholes_n4(
    mask: np.ndarray,
    *layers: np.ndarray | None,
) -> tuple[np.ndarray, list[np.ndarray | None]]:
    """Close strictly `n4 == 4` interior pinholes in `mask`, backfilling companion layers identically."""
    out_mask = mask.copy()
    out_layers: list[np.ndarray | None] = [None if ly is None else ly.copy() for ly in layers]
    if mask.shape[0] < 3 or mask.shape[1] < 3:
        return out_mask, out_layers
    p = np.pad(mask, 1, mode="constant", constant_values=False)
    holes = (~mask) & p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:]
    if not holes.any():
        return out_mask, out_layers
    hy, hx = np.nonzero(holes)
    out_mask[hy, hx] = True
    src_y = hy - 1
    src_x = hx.copy()
    rgba_layer = out_layers[0] if (out_layers and out_layers[0] is not None and out_layers[0].ndim == 3) else None
    if rgba_layer is not None:
        n_up = rgba_layer[hy - 1, hx]
        n_dn = rgba_layer[hy + 1, hx]
        n_lf = rgba_layer[hy, hx - 1]
        n_rt = rgba_layer[hy, hx + 1]
        eq_dl = np.all(n_dn == n_lf, axis=-1)
        eq_dr = np.all(n_dn == n_rt, axis=-1)
        eq_lr = np.all(n_lf == n_rt, axis=-1)
        up_match = np.all(n_up == n_dn, axis=-1) | np.all(n_up == n_lf, axis=-1) | np.all(n_up == n_rt, axis=-1)
        use_dn = (eq_dl | eq_dr) & (~up_match)
        use_lf = eq_lr & (~use_dn) & (~up_match)
        src_y = np.where(use_dn, hy + 1, src_y)
        src_x = np.where(use_dn, hx, src_x)
        src_y = np.where(use_lf, hy, src_y)
        src_x = np.where(use_lf, hx - 1, src_x)
    for ly in out_layers:
        if ly is None:
            continue
        if ly.ndim == 3:
            ly[hy, hx] = ly[src_y, src_x]
        else:
            ly[hy, hx] = (
                ly[hy - 1, hx] + ly[hy + 1, hx] + ly[hy, hx - 1] + ly[hy, hx + 1]
            ) * np.float32(0.25)
    return out_mask, out_layers


def _pose_memo_digest(
    parts_f: list[CompiledCsgPart],
    norms_f: list[np.ndarray],
    *,
    cell_w: int,
    cell_h: int,
    cx_px: float,
    cy_px: float,
    yaw_deg: float,
    elev_deg: float,
    can_dz: float,
    sun_unit: np.ndarray,
    shadow_mode: str,
    shadow_alpha: int,
    outline_mode: int,
    outline_color: tuple[int, int, int, int],
    maps_set: set[str],
    canonical_size: tuple[int, ...],
) -> bytes:
    """Content-hash pose key WITHOUT frame index `fi`, enabling cross-frame memoization hits."""
    h = hashlib.blake2b(digest_size=24)
    for cp, nrm in zip(parts_f, norms_f):
        h.update(repr((cp.occ.shape, tuple(round(float(x), 4) for x in cp.world_pos_vs), round(float(cp.world_yaw_deg), 4))).encode("utf-8"))
        h.update(cp.occ.tobytes())
        h.update(cp.rgb.tobytes())
        h.update(nrm.tobytes())
        h.update(cp.emissive_mask.tobytes())
    params = (
        int(cell_w),
        int(cell_h),
        round(float(cx_px), 4),
        round(float(cy_px), 4),
        round(float(yaw_deg), 4),
        round(float(elev_deg), 4),
        round(float(can_dz), 5),
        tuple(round(float(x), 5) for x in sun_unit),
        shadow_mode,
        int(shadow_alpha),
        int(outline_mode),
        tuple(int(x) for x in outline_color),
        tuple(sorted(maps_set)),
        tuple(int(x) for x in canonical_size),
    )
    h.update(repr(params).encode("utf-8"))
    return h.digest()


def _shade_dda_pass(
    dda: dict[str, np.ndarray],
    parts_f: list[CompiledCsgPart],
    norms_f: list[np.ndarray],
    *,
    right_v: np.ndarray,
    up_v: np.ndarray,
    to_cam_v: np.ndarray,
    sun_unit: np.ndarray,
    want_normal: bool,
    want_emissive: bool,
    pal_u8: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray | None, np.ndarray | None]:
    """Shade a single orthographic DDA pass using decoded ST-AN normals (with optional palette lock)."""
    fg_mask = dda["alpha"]
    hit_part = dda["hit_part"]
    hit_vox = dda["hit_vox"]
    h, w = fg_mask.shape

    cell_rgba = np.zeros((h, w, 4), dtype=np.uint8)
    cell_norm = np.zeros((h, w, 4), dtype=np.uint8) if want_normal else None
    cell_em = np.zeros((h, w, 4), dtype=np.uint8) if want_emissive else None

    if fg_mask.any():
        for pi, cp in enumerate(parts_f):
            pmask = fg_mask & (hit_part == pi)
            if not pmask.any():
                continue
            hv = hit_vox[pmask]
            cz, cy, cx = hv[:, 0], hv[:, 1], hv[:, 2]
            base_pts = cp.rgb[cz, cy, cx]
            em_pts = cp.emissive_mask[cz, cy, cx]
            tm_pts = cp.team_mask[cz, cy, cx]
            stan_nw = norms_f[pi][cz, cy, cx]

            lit_pts = _shade_rgb(base_pts, stan_nw, em_pts, sun_unit)
            if pal_u8 is not None and pal_u8.shape[0] >= 2:
                lit_pts = snap_rgb_pts_oklab(lit_pts, pal_u8, em_pts=em_pts, tm_pts=tm_pts)
            cell_rgba[pmask, :3] = lit_pts
            cell_rgba[pmask, 3] = 255

            if cell_norm is not None:
                nx2 = np.sum(stan_nw * right_v[None, :], axis=-1)
                ny2 = np.sum(stan_nw * up_v[None, :], axis=-1)
                nz2 = np.maximum(0.0, np.sum(stan_nw * to_cam_v[None, :], axis=-1))
                n_enc = np.clip(np.round((np.stack((nx2, ny2, nz2), axis=-1) * 0.5 + 0.5) * 255.0), 0.0, 255.0).astype(np.uint8)
                cell_norm[pmask, :3] = n_enc
                cell_norm[pmask, 3] = 255

            if cell_em is not None:
                em_active = em_pts > 0.02
                if em_active.any():
                    py_m, px_m = np.nonzero(pmask)
                    py_e, px_e = py_m[em_active], px_m[em_active]
                    ea = em_pts[em_active]
                    bp = base_pts[em_active].astype(np.float32)
                    cell_em[py_e, px_e, :3] = np.clip(np.round(bp * ea[:, None]), 0.0, 255.0).astype(np.uint8)
                    cell_em[py_e, px_e, 3] = np.clip(np.round(ea * 255.0), 0.0, 255.0).astype(np.uint8)

    return fg_mask, cell_rgba, cell_norm, cell_em


def export_spritesheet_apng(
    frames_rgba: list[np.ndarray],
    out_path: str | os.PathLike[str],
    *,
    fps: float = 12.0,
    durations_ms: list[int] | None = None,
) -> dict[str, Any]:
    """Save a sequence of `(H, W, 4)` RGBA frames as a lossless 8-bit straight-alpha APNG (pure Pillow)."""
    if not frames_rgba:
        raise ValueError("export_spritesheet_apng requires at least 1 RGBA frame.")
    out = Path(out_path).expanduser().resolve()
    out.parent.mkdir(parents=True, exist_ok=True)
    fps_f = max(1.0, min(60.0, float(fps)))
    default_dur = max(16, int(round(1000.0 / fps_f)))
    durs: list[int] | int
    if durations_ms is not None and len(durations_ms) == len(frames_rgba):
        durs = [max(16, int(round(float(d)))) for d in durations_ms]
    else:
        durs = default_dur

    pil_frames: list[Image.Image] = []
    try:
        for arr in frames_rgba:
            a = np.asarray(arr, dtype=np.uint8)
            if a.ndim != 3 or a.shape[2] != 4:
                raise ValueError(f"Expected (H, W, 4) RGBA frame, got {a.shape}")
            pil_frames.append(Image.fromarray(a, mode="RGBA"))
        fd, tmp_name = tempfile.mkstemp(prefix=".sheet_apng_", suffix=".png", dir=str(out.parent))
        os.close(fd)
        try:
            if len(pil_frames) == 1:
                pil_frames[0].save(tmp_name, format="PNG")
            else:
                pil_frames[0].save(
                    tmp_name,
                    format="PNG",
                    save_all=True,
                    append_images=pil_frames[1:],
                    duration=durs,
                    loop=0,
                    disposal=2,
                    blend=0,
                )
            os.replace(tmp_name, out)
        except Exception:
            if os.path.exists(tmp_name):
                os.unlink(tmp_name)
            raise
        w, h = pil_frames[0].size
        n_saved = len(pil_frames)
    finally:
        for fr in pil_frames:
            fr.close()

    return {
        "apng_path": str(out),
        "saved_frames": n_saved,
        "size_wh": [int(w), int(h)],
    }


def export_vsvox_spritesheet(
    vsvox_path: str | os.PathLike[str],
    out_dir: str | os.PathLike[str],
    *,
    dirs: int = 16,
    shadow: str = "projected",
    outline: int = 1,
    maps: tuple[str, ...] | list[str] = (),
    godot_res_dir: str = "",
    elev_deg: float | None = None,
    sun_dir_w: tuple[float, float, float] = (0.42, 0.48, 0.77),
    outline_color: tuple[int, int, int, int] = (11, 14, 20, 255),
    shadow_alpha: int = 96,
    cell_padding: int = 1,
    asset_id: str | None = None,
    emit_aseprite_json: bool = True,
    motion_meta: dict[str, Any] | None = None,
    hd_subpixel_2x: bool = False,
    emit_apng: bool = False,
    exterior_outline_only: bool = False,
) -> dict[str, Any]:
    """Export a `.vsvox` asset to a multi-direction, multi-clip 2D spritesheet + Godot 4 `.tres` + loop-seam audit."""
    if not isinstance(dirs, int) or isinstance(dirs, bool) or not (1 <= dirs <= 128):
        raise ValueError(f"dirs must be an integer in [1, 128] (got {dirs!r}).")
    vp = Path(vsvox_path).expanduser().resolve()
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    dec = decode_vsvox(vp.read_bytes())
    aid = _safe_id(asset_id or vp.stem)
    can_dz = max(1e-5, float(dec.get("canonical_dz", 1.0)))
    eff_elev = float(elev_deg if elev_deg is not None else dec.get("default_elev_deg", 42.8))
    n_dirs = dirs
    shadow_mode = str(shadow or "projected").strip().lower()
    if shadow_mode not in ("none", "oval", "projected"):
        shadow_mode = "projected"
    outline_mode = max(0, min(2, int(outline)))
    maps_set = {str(m).strip().lower() for m in (maps or ()) if str(m).strip()}
    want_normal = "normal" in maps_set
    want_emissive = "emissive" in maps_set
    want_depth = "depth" in maps_set
    pad = max(0, int(cell_padding))
    use_hd_2x = bool(hd_subpixel_2x)

    pal_raw = dec.get("palette_rgb") or []
    pal_u8: np.ndarray | None = None
    if use_hd_2x and dec.get("has_palette_lock") and len(pal_raw) >= 2:
        pal_u8 = np.asarray(pal_raw, dtype=np.uint8).reshape(-1, 3)

    sun_v = np.asarray(sun_dir_w, dtype=np.float32)
    sn_len = float(np.linalg.norm(sun_v))
    sun_unit = (sun_v / sn_len) if sn_len > 1e-6 else np.array([0.42, 0.48, 0.77], dtype=np.float32)

    raw_clips = list(dec.get("clips") or [])
    if not raw_clips:
        raw_clips = [{"id": "default", "start": 0, "count": 1, "fps": 1.0, "loop": True, "shadow_stride": 1}]

    max_fc = max([1] + [int(p.get("frame_count", 1)) for p in dec.get("parts") or []])
    needed_frames: list[int] = []
    seen_f: set[int] = set()
    for c in raw_clips:
        c_start = max(0, int(c.get("start", 0)))
        c_cnt = max(1, int(c.get("count", 1)))
        for k in range(c_cnt):
            fi = (c_start + k) % max_fc if max_fc > 1 else 0
            if fi not in seen_f:
                seen_f.add(fi)
                needed_frames.append(fi)
    if not needed_frames:
        needed_frames = [0]

    frame_col_map: dict[int, int] = {fi: ci for ci, fi in enumerate(needed_frames)}
    frame_bundles: dict[int, tuple[list[CompiledCsgPart], list[np.ndarray]]] = {
        fi: vsvox_decoded_to_compiled_parts(dec, frame_idx=fi) for fi in needed_frames
    }

    cell_w, cell_h, cx_px, cy_px = _compute_unified_sheet_bounds(
        frame_bundles,
        dirs=n_dirs,
        elev_deg=eff_elev,
        canonical_dz=can_dz,
        sun_unit=sun_unit,
        shadow_mode=shadow_mode,
        pad_px=4,
    )

    out_cell_w = cell_w * 2 if use_hd_2x else cell_w
    out_cell_h = cell_h * 2 if use_hd_2x else cell_h
    out_cx = cx_px * 2.0 if use_hd_2x else cx_px
    out_cy = cy_px * 2.0 if use_hd_2x else cy_px

    n_cols = len(needed_frames)
    n_rows = n_dirs
    stride_x = out_cell_w + pad
    stride_y = out_cell_h + pad
    sheet_w = n_cols * out_cell_w + max(0, n_cols - 1) * pad
    sheet_h = n_rows * out_cell_h + max(0, n_rows - 1) * pad

    diffuse_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8)
    normal_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8) if want_normal else None
    emissive_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8) if want_emissive else None
    depth_cells: dict[tuple[int, int], tuple[np.ndarray, np.ndarray]] = {}
    d_global_min = float("inf")
    d_global_max = float("-inf")

    py_g, px_g = np.meshgrid(
        np.arange(cell_h, dtype=np.float64) + 0.5,
        np.arange(cell_w, dtype=np.float64) + 0.5,
        indexing="ij",
    )
    sx_grid = px_g - cx_px
    sy_up_grid = cy_px - py_g

    if use_hd_2x:
        py_g2, px_g2 = np.meshgrid(
            np.arange(out_cell_h, dtype=np.float64) + 0.5,
            np.arange(out_cell_w, dtype=np.float64) + 0.5,
            indexing="ij",
        )
        sx_grid_2x = (px_g2 - 2.0 * cx_px) * 0.5
        sy_up_grid_2x = (2.0 * cy_px - py_g2) * 0.5
    else:
        sx_grid_2x = None
        sy_up_grid_2x = None

    rendered_cells: dict[tuple[int, int], np.ndarray] = {}
    pose_memo: dict[bytes, tuple[np.ndarray, np.ndarray | None, np.ndarray | None, np.ndarray, np.ndarray | None]] = {}
    memo_hits = 0
    memo_misses = 0

    for d_idx in range(n_dirs):
        yaw_deg = (360.0 * float(d_idx)) / float(n_dirs)
        cb = camera_basis_vs(yaw_deg, eff_elev)
        right_v = cb["right"]
        up_v = cb["up"]
        to_cam_v = cb["to_cam"]

        # Precompute ground plane z=0 world intersections for projected shadow mode (1x path)
        if shadow_mode == "projected" and not use_hd_2x:
            t_ground = (sx_grid * right_v[2] + sy_up_grid * up_v[2]) / max(1e-6, float(to_cam_v[2]))
            ground_wx = sx_grid * right_v[0] + sy_up_grid * up_v[0] - t_ground * to_cam_v[0]
            ground_wy = sx_grid * right_v[1] + sy_up_grid * up_v[1] - t_ground * to_cam_v[1]

        for fi in needed_frames:
            parts_f, norms_f = frame_bundles[fi]

            if use_hd_2x:
                memo_key = _pose_memo_digest(
                    parts_f,
                    norms_f,
                    cell_w=cell_w,
                    cell_h=cell_h,
                    cx_px=cx_px,
                    cy_px=cy_px,
                    yaw_deg=yaw_deg,
                    elev_deg=eff_elev,
                    can_dz=can_dz,
                    sun_unit=sun_unit,
                    shadow_mode=shadow_mode,
                    shadow_alpha=shadow_alpha,
                    outline_mode=outline_mode,
                    outline_color=outline_color,
                    maps_set=maps_set,
                    canonical_size=tuple(dec["canonical_size"]),
                )
                cached_cell = pose_memo.get(memo_key)
                if cached_cell is not None:
                    memo_hits += 1
                    cell_rgba, cell_norm, cell_em, fg2_c, d_vals_c = cached_cell
                    cell_rgba = cell_rgba.copy()
                    cell_norm = None if cell_norm is None else cell_norm.copy()
                    cell_em = None if cell_em is None else cell_em.copy()
                    if want_depth and fg2_c.any() and d_vals_c is not None:
                        d_global_min = min(d_global_min, float(d_vals_c.min()))
                        d_global_max = max(d_global_max, float(d_vals_c.max()))
                        depth_cells[(d_idx, fi)] = (fg2_c.copy(), d_vals_c.copy())
                else:
                    memo_misses += 1
                    fg2 = np.zeros((out_cell_h, out_cell_w), dtype=bool)
                    sh2 = np.zeros((out_cell_h, out_cell_w), dtype=bool)
                    cell_rgba = np.zeros((out_cell_h, out_cell_w, 4), dtype=np.uint8)
                    cell_norm = np.zeros((out_cell_h, out_cell_w, 4), dtype=np.uint8) if want_normal else None
                    cell_em = np.zeros((out_cell_h, out_cell_w, 4), dtype=np.uint8) if want_emissive else None
                    depth_2x = np.full((out_cell_h, out_cell_w), -1e9, dtype=np.float32) if want_depth else None

                    for pass_i, (ox, oy) in enumerate(SUBPIXEL_4PASS_DDA_OFFSETS):
                        dy = pass_i >> 1
                        dx = pass_i & 1
                        p_cx = cx_px + float(ox)
                        p_cy = cy_px + float(oy)
                        dda_p = render_parts_orthographic_dda(
                            parts_f,
                            canvas_hw=(cell_h, cell_w),
                            yaw_deg=yaw_deg,
                            elev_deg=eff_elev,
                            canonical_dz=can_dz,
                            cam_center_vs=(0.0, 0.0, 0.0),
                            screen_center_xy=(p_cx, p_cy),
                            sun_dir_w=sun_unit,
                            shaded=False,
                        )
                        fg_p, rgba_p, norm_p, em_p = _shade_dda_pass(
                            dda_p,
                            parts_f,
                            norms_f,
                            right_v=right_v,
                            up_v=up_v,
                            to_cam_v=to_cam_v,
                            sun_unit=sun_unit,
                            want_normal=want_normal,
                            want_emissive=want_emissive,
                            pal_u8=pal_u8,
                        )
                        fg2[dy::2, dx::2] = fg_p
                        cell_rgba[dy::2, dx::2] = rgba_p
                        if cell_norm is not None and norm_p is not None:
                            cell_norm[dy::2, dx::2] = norm_p
                        if cell_em is not None and em_p is not None:
                            cell_em[dy::2, dx::2] = em_p
                        if depth_2x is not None:
                            depth_2x[dy::2, dx::2] = dda_p["depth_dcam"]

                        if shadow_mode == "projected":
                            bg_p = ~fg_p
                            if bg_p.any():
                                sx_p = px_g - p_cx
                                sy_up_p = p_cy - py_g
                                t_g = (sx_p * right_v[2] + sy_up_p * up_v[2]) / max(1e-6, float(to_cam_v[2]))
                                g_wx = sx_p * right_v[0] + sy_up_p * up_v[0] - t_g * to_cam_v[0]
                                g_wy = sx_p * right_v[1] + sy_up_p * up_v[1] - t_g * to_cam_v[1]
                                g_pts = np.stack(
                                    (g_wx[bg_p], g_wy[bg_p], np.zeros(int(bg_p.sum()), dtype=np.float64)),
                                    axis=-1,
                                )
                                any_sh, _ = compute_cast_shadow_mask_dda(
                                    parts_f,
                                    g_pts,
                                    np.full(g_pts.shape[0], -1, dtype=np.int32),
                                    sun_unit,
                                    canonical_dz=can_dz,
                                    origin_bias=0.0,
                                )
                                if any_sh.any():
                                    sh_sub = np.zeros((cell_h, cell_w), dtype=bool)
                                    sy_i, sx_i = np.nonzero(bg_p)
                                    sh_sub[sy_i[any_sh], sx_i[any_sh]] = True
                                    sh2[dy::2, dx::2] = sh_sub

                    if shadow_mode == "oval" and sx_grid_2x is not None and sy_up_grid_2x is not None:
                        cw_s, cd_s, _ = dec["canonical_size"]
                        rx_e = max(3.0, float(cw_s) * 0.45)
                        ry_e = max(2.0, float(cd_s) * 0.45 * math.sin(math.radians(eff_elev)))
                        sh2 = (((sx_grid_2x / rx_e) ** 2 + (sy_up_grid_2x / ry_e) ** 2) <= 1.0) & (~fg2)

                    # Close strictly n4 == 4 interior pinholes separately on fg2 and sh2
                    fg2, closed_layers = _close_interior_pinholes_n4(fg2, cell_rgba, cell_norm, cell_em, depth_2x)
                    cell_rgba = closed_layers[0] if closed_layers[0] is not None else cell_rgba
                    cell_norm = closed_layers[1]
                    cell_em = closed_layers[2]
                    depth_2x = closed_layers[3]

                    sh2 &= ~fg2
                    sh2, _ = _close_interior_pinholes_n4(sh2)

                    out_border = _apply_outline_2d(
                        fg2, outline_mode, exterior_only=bool(exterior_outline_only)
                    )
                    sh_draw = sh2 & (~fg2) & (~out_border)
                    if sh_draw.any():
                        cell_rgba[sh_draw] = (0, 0, 0, int(max(1, min(255, shadow_alpha))))
                    if out_border.any():
                        cell_rgba[out_border] = outline_color

                    d_vals_c: np.ndarray | None = None
                    if want_depth and depth_2x is not None and fg2.any():
                        d_vals_c = depth_2x[fg2].copy()
                        d_global_min = min(d_global_min, float(d_vals_c.min()))
                        d_global_max = max(d_global_max, float(d_vals_c.max()))
                        depth_cells[(d_idx, fi)] = (fg2.copy(), d_vals_c.copy())

                    pose_memo[memo_key] = (
                        cell_rgba.copy(),
                        None if cell_norm is None else cell_norm.copy(),
                        None if cell_em is None else cell_em.copy(),
                        fg2.copy(),
                        d_vals_c,
                    )
            else:
                # Single DDA pass with shaded=False -> shade ONCE using decoded ST-AN normals!
                dda = render_parts_orthographic_dda(
                    parts_f,
                    canvas_hw=(cell_h, cell_w),
                    yaw_deg=yaw_deg,
                    elev_deg=eff_elev,
                    canonical_dz=can_dz,
                    cam_center_vs=(0.0, 0.0, 0.0),
                    screen_center_xy=(cx_px, cy_px),
                    sun_dir_w=sun_unit,
                    shaded=False,
                )

                fg_mask, cell_rgba, cell_norm, cell_em = _shade_dda_pass(
                    dda,
                    parts_f,
                    norms_f,
                    right_v=right_v,
                    up_v=up_v,
                    to_cam_v=to_cam_v,
                    sun_unit=sun_unit,
                    want_normal=want_normal,
                    want_emissive=want_emissive,
                )

                if fg_mask.any() and want_depth:
                    d_vals = dda["depth_dcam"][fg_mask]
                    d_global_min = min(d_global_min, float(d_vals.min()))
                    d_global_max = max(d_global_max, float(d_vals.max()))
                    depth_cells[(d_idx, fi)] = (fg_mask.copy(), d_vals.copy())

                # Ground shadow pass behind body (origin_bias=0.0 on ground plane z=0)
                out_border = _apply_outline_2d(
                    fg_mask, outline_mode, exterior_only=bool(exterior_outline_only)
                )
                bg_mask = (~fg_mask) & (~out_border)
                if shadow_mode == "projected" and bg_mask.any():
                    g_pts = np.stack((ground_wx[bg_mask], ground_wy[bg_mask], np.zeros(int(bg_mask.sum()), dtype=np.float64)), axis=-1)
                    any_sh, _ = compute_cast_shadow_mask_dda(
                        parts_f,
                        g_pts,
                        np.full(g_pts.shape[0], -1, dtype=np.int32),
                        sun_unit,
                        canonical_dz=can_dz,
                        origin_bias=0.0,
                    )
                    if any_sh.any():
                        sh_y, sh_x = np.nonzero(bg_mask)
                        cell_rgba[sh_y[any_sh], sh_x[any_sh]] = (0, 0, 0, int(max(1, min(255, shadow_alpha))))
                elif shadow_mode == "oval" and bg_mask.any():
                    cw_s, cd_s, _ = dec["canonical_size"]
                    rx_e = max(3.0, float(cw_s) * 0.45)
                    ry_e = max(2.0, float(cd_s) * 0.45 * math.sin(math.radians(eff_elev)))
                    ell = ((sx_grid / rx_e) ** 2 + (sy_up_grid / ry_e) ** 2) <= 1.0
                    ov_m = bg_mask & ell
                    if ov_m.any():
                        cell_rgba[ov_m] = (0, 0, 0, int(max(1, min(255, shadow_alpha))))

                if out_border.any():
                    cell_rgba[out_border] = outline_color

            col_i = frame_col_map[fi]
            x0 = col_i * stride_x
            y0 = d_idx * stride_y
            diffuse_sheet[y0 : y0 + out_cell_h, x0 : x0 + out_cell_w] = cell_rgba
            rendered_cells[(d_idx, fi)] = cell_rgba
            if normal_sheet is not None and cell_norm is not None:
                normal_sheet[y0 : y0 + out_cell_h, x0 : x0 + out_cell_w] = cell_norm
            if emissive_sheet is not None and cell_em is not None:
                emissive_sheet[y0 : y0 + out_cell_h, x0 : x0 + out_cell_w] = cell_em

    sheet_filename = f"{aid}_sheet.png"
    Image.fromarray(diffuse_sheet, mode="RGBA").save(out_path / sheet_filename, format="PNG", optimize=True)

    maps_meta: dict[str, str] = {"diffuse": sheet_filename}
    normal_filename: str | None = None
    if normal_sheet is not None:
        normal_filename = f"{aid}_normal.png"
        Image.fromarray(normal_sheet, mode="RGBA").save(out_path / normal_filename, format="PNG", optimize=True)
        maps_meta["normal"] = normal_filename
    if emissive_sheet is not None:
        em_filename = f"{aid}_emissive.png"
        Image.fromarray(emissive_sheet, mode="RGBA").save(out_path / em_filename, format="PNG", optimize=True)
        maps_meta["emissive"] = em_filename
    if want_depth:
        depth_sheet = np.zeros((sheet_h, sheet_w, 4), dtype=np.uint8)
        if math.isfinite(d_global_min) and math.isfinite(d_global_max):
            d_span = max(1e-4, d_global_max - d_global_min)
            for (d_idx, fi), (fg_m, d_vals) in depth_cells.items():
                col_i = frame_col_map[fi]
                x0 = col_i * stride_x
                y0 = d_idx * stride_y
                cell_d = np.zeros((out_cell_h, out_cell_w, 4), dtype=np.uint8)
                d_u8 = np.clip(np.round(((d_vals - d_global_min) / d_span) * 255.0), 0.0, 255.0).astype(np.uint8)
                cell_d[fg_m, 0] = d_u8
                cell_d[fg_m, 1] = d_u8
                cell_d[fg_m, 2] = d_u8
                cell_d[fg_m, 3] = 255
                depth_sheet[y0 : y0 + out_cell_h, x0 : x0 + out_cell_w] = cell_d
        dp_filename = f"{aid}_depth.png"
        Image.fromarray(depth_sheet, mode="RGBA").save(out_path / dp_filename, format="PNG", optimize=True)
        maps_meta["depth"] = dp_filename

    # Auto-load sidecar motion_meta from <asset>.vsvox.json when not explicitly provided
    eff_motion_meta = motion_meta
    if eff_motion_meta is None:
        from . import motion_qa as engine_mqa
        eff_motion_meta = engine_mqa.load_vsvox_motion_meta(vp)

    clip_meta_by_id: dict[str, dict[str, Any]] = {}
    if isinstance(eff_motion_meta, dict):
        raw_cm = eff_motion_meta.get("clips")
        if isinstance(raw_cm, list):
            for cm_entry in raw_cm:
                if isinstance(cm_entry, dict) and cm_entry.get("id") is not None:
                    clip_meta_by_id[str(cm_entry["id"])] = cm_entry
        elif isinstance(raw_cm, dict):
            for cm_k, cm_v in raw_cm.items():
                if isinstance(cm_v, dict):
                    clip_meta_by_id[str(cm_k)] = cm_v

    # Merge sidecar/explicit motion_meta onto raw_clips FIRST so ground_speed fallback preserves all clips
    enriched_clips: list[dict[str, Any]] = []
    clip_records: list[tuple[dict[str, Any], str, int, int, float, bool, float, list[float] | None, dict[str, list[str]]]] = []
    for c in raw_clips:
        cid = str(c.get("id", "default"))
        c_start = max(0, int(c.get("start", 0)))
        c_cnt = max(1, int(c.get("count", 1)))
        raw_fps = c.get("fps", 8.0)
        if isinstance(raw_fps, bool) or not isinstance(raw_fps, (int, float)) or not math.isfinite(float(raw_fps)) or float(raw_fps) <= 0.0:
            c_fps = 8.0
        else:
            c_fps = max(0.001, float(raw_fps))
        c_loop = bool(c.get("loop", True))
        base_frame_ms = 1000.0 / c_fps

        cm = clip_meta_by_id.get(cid) or {}
        raw_durs = cm.get("durations_ms") if isinstance(cm.get("durations_ms"), list) else c.get("durations_ms")
        clip_durs_ms: list[float] | None = None
        if isinstance(raw_durs, list) and len(raw_durs) == c_cnt:
            sanitized_durs: list[float] = []
            for v in raw_durs:
                if (
                    isinstance(v, (int, float))
                    and not isinstance(v, bool)
                    and math.isfinite(float(v))
                    and float(v) > 0.0
                ):
                    sanitized_durs.append(max(1.0, float(v)))
                else:
                    sanitized_durs.append(base_frame_ms)
            clip_durs_ms = sanitized_durs

        raw_ev = cm.get("events") if cm.get("events") is not None else c.get("events")
        clip_events_norm: dict[str, list[str]] = {}
        if isinstance(raw_ev, dict):
            for ek, ev_list in raw_ev.items():
                if isinstance(ev_list, list):
                    names = [str(x) for x in ev_list if str(x)]
                    if names:
                        clip_events_norm[str(ek)] = names

        ec = dict(c)
        if clip_durs_ms is not None:
            ec["durations_ms"] = [round(d, 3) for d in clip_durs_ms]
        if clip_events_norm:
            ec["events"] = {k: list(v) for k, v in clip_events_norm.items()}
        enriched_clips.append(ec)
        clip_records.append((c, cid, c_start, c_cnt, c_fps, c_loop, base_frame_ms, clip_durs_ms, clip_events_norm))

    ground_speed_map: dict[str, Any] = {}
    if isinstance(eff_motion_meta, dict) and isinstance(eff_motion_meta.get("ground_speed"), dict):
        ground_speed_map = dict(eff_motion_meta["ground_speed"])
    elif len(needed_frames) >= 2:
        from . import motion_qa as engine_mqa
        gs_rig = eff_motion_meta.get("rig_frames") if isinstance(eff_motion_meta, dict) else None
        ground_speed_map = engine_mqa.compute_ground_speed(
            gs_rig,
            enriched_clips,
            canonical_dz=can_dz,
            elev_deg=eff_elev,
            parts_by_frame={fi: frame_bundles[fi][0] for fi in needed_frames},
        )

    # Build animations map + Aseprite JSON + run loop-seam audit on looping clips (count >= 2)
    animations: dict[str, dict[str, Any]] = {}
    loop_seam_audit: dict[str, dict[str, Any]] = {}
    ase_frames: list[dict[str, Any]] = []
    ase_frame_tags: list[dict[str, Any]] = []
    ase_events: list[dict[str, Any]] = []

    for _c, cid, c_start, c_cnt, c_fps, c_loop, base_frame_ms, clip_durs_ms, clip_events_norm in clip_records:

        clip_frames_idx = [((c_start + k) % max_fc if max_fc > 1 else 0) for k in range(c_cnt)]
        for d_idx in range(n_dirs):
            anim_name = f"{cid}_d{d_idx:02d}"
            frames_meta: list[dict[str, Any]] = []
            f_start = len(ase_frames)
            for k, fi in enumerate(clip_frames_idx):
                col_i = frame_col_map[fi]
                fx = int(col_i * stride_x)
                fy = int(d_idx * stride_y)
                dur_ms = clip_durs_ms[k] if clip_durs_ms is not None else base_frame_ms
                dur_rel = max(0.01, round(dur_ms / base_frame_ms, 4))
                ev_names = clip_events_norm.get(str(k), [])

                fr_entry: dict[str, Any] = {
                    "frame_idx": int(fi),
                    "x": fx,
                    "y": fy,
                    "w": int(out_cell_w),
                    "h": int(out_cell_h),
                }
                if clip_durs_ms is not None:
                    fr_entry["duration_ms"] = round(dur_ms, 3)
                    fr_entry["duration_rel"] = dur_rel
                if ev_names:
                    fr_entry["events"] = list(ev_names)
                frames_meta.append(fr_entry)

                ase_frames.append(
                    {
                        "filename": f"{aid}_{cid}_d{d_idx:02d}_f{k:02d}.png",
                        "frame": {"x": fx, "y": fy, "w": int(out_cell_w), "h": int(out_cell_h)},
                        "rotated": False,
                        "trimmed": False,
                        "spriteSourceSize": {"x": 0, "y": 0, "w": int(out_cell_w), "h": int(out_cell_h)},
                        "sourceSize": {"w": int(out_cell_w), "h": int(out_cell_h)},
                        "duration": max(1, int(round(dur_ms))),
                    }
                )
                if ev_names:
                    ase_events.append(
                        {
                            "clip": cid,
                            "dir_idx": int(d_idx),
                            "anim": anim_name,
                            "frame_index": int(f_start + k),
                            "clip_frame": int(k),
                            "names": list(ev_names),
                        }
                    )

            f_end = len(ase_frames) - 1
            tag_entry: dict[str, Any] = {
                "name": anim_name,
                "from": int(f_start),
                "to": int(f_end),
                "direction": "forward",
                "clip": cid,
                "dir_idx": int(d_idx),
                "loop": c_loop,
            }
            if not c_loop:
                tag_entry["repeat"] = "1"
            ase_frame_tags.append(tag_entry)

            animations[anim_name] = {
                "clip_id": cid,
                "dir_idx": int(d_idx),
                "yaw_deg": round((360.0 * float(d_idx)) / float(n_dirs), 4),
                "fps": c_fps,
                "loop": c_loop,
                "frames": frames_meta,
            }

        if c_loop and c_cnt >= 2:
            per_dir_audits = [
                audit_clip_loop_seam(
                    [rendered_cells[(d_idx, fi)] for fi in clip_frames_idx],
                    pixel_scale=2.0 if use_hd_2x else 1.0,
                )
                for d_idx in range(n_dirs)
            ]
            loop_seam_audit[cid] = {
                "frame_count": c_cnt,
                "dirs_checked": n_dirs,
                "com_delta_px": max(a["com_delta_px"] for a in per_dir_audits),
                "boundary_iou": min(a["boundary_iou"] for a in per_dir_audits),
                "step_com_mean_px": round(float(np.mean([a["step_com_mean_px"] for a in per_dir_audits])), 4),
                "seam_ratio": max(a["seam_ratio"] for a in per_dir_audits),
                "seam_ok": all(a["seam_ok"] for a in per_dir_audits),
            }

    tres_filename = f"{aid}_frames.tres"
    tres_text = _build_godot4_frames_tres(
        asset_id=aid,
        sheet_filename=sheet_filename,
        normal_filename=normal_filename,
        animations=animations,
        godot_res_dir=godot_res_dir,
    )
    (out_path / tres_filename).write_text(tres_text, encoding="utf-8")

    sheet_meta: dict[str, Any] = {
        "schema": "voxelstack-spritesheet/1",
        "asset_id": aid,
        "sheet_file": sheet_filename,
        "frames_tres": tres_filename,
        "dirs": n_dirs,
        "elev_deg": round(eff_elev, 4),
        "shadow": shadow_mode,
        "outline": outline_mode,
        "cell_size": [out_cell_w, out_cell_h],
        "cell_padding": pad,
        "stride": [stride_x, stride_y],
        "anchor_px": [int(out_cx), int(out_cy)],
        "sheet_size": [sheet_w, sheet_h],
        "cols": n_cols,
        "rows": n_rows,
        "maps": maps_meta,
        "clips": enriched_clips,
        "animations": animations,
        "loop_seam_audit": loop_seam_audit,
        "ground_speed": ground_speed_map,
    }
    if use_hd_2x:
        sheet_meta["hd_subpixel_2x"] = True
        sheet_meta["subpixel_memo_stats"] = {
            "hits": int(memo_hits),
            "misses": int(memo_misses),
        }
    if ase_events:
        sheet_meta["events"] = ase_events

    if emit_aseprite_json:
        ase_filename = f"{aid}_aseprite.json"
        ase_payload: dict[str, Any] = {
            "frames": ase_frames,
            "meta": {
                "app": "VoxelStack Studio",
                "version": "1.6.3",
                "image": sheet_filename,
                "format": "RGBA8888",
                "size": {"w": int(sheet_w), "h": int(sheet_h)},
                "scale": "2" if use_hd_2x else "1",
                "frameTags": ase_frame_tags,
                "events": ase_events,
                "ground_speed": ground_speed_map,
            },
        }
        (out_path / ase_filename).write_text(
            json.dumps(ase_payload, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        sheet_meta["aseprite_json"] = ase_filename

    if emit_apng:
        apng_frames: list[np.ndarray] = []
        apng_durs: list[int] | None = None
        if len(needed_frames) >= 2:
            first_rec = clip_records[0]
            c_start, c_cnt, c_fps, base_ms, durs_ms = (
                first_rec[2],
                first_rec[3],
                first_rec[4],
                first_rec[6],
                first_rec[7],
            )
            for k in range(c_cnt):
                fi = (c_start + k) % max_fc if max_fc > 1 else 0
                apng_frames.append(rendered_cells[(0, fi)])
            if durs_ms is not None:
                apng_durs = [max(16, int(round(d))) for d in durs_ms]
            apng_fps = float(c_fps)
        else:
            for d_idx in range(n_dirs):
                apng_frames.append(rendered_cells[(d_idx, needed_frames[0])])
            apng_fps = 8.0
        apng_filename = f"{aid}_anim.apng"
        apng_info = export_spritesheet_apng(
            apng_frames, out_path / apng_filename, fps=apng_fps, durations_ms=apng_durs
        )
        sheet_meta["apng_file"] = apng_filename
        sheet_meta["apng_frames"] = int(apng_info["saved_frames"])

    json_filename = f"{aid}_sheet.json"
    (out_path / json_filename).write_text(
        json.dumps(sheet_meta, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return sheet_meta


def export_vsvox_to_path_a(
    vsvox_path: str | os.PathLike[str],
    out_dir: str | os.PathLike[str],
    *,
    export_scale: float = 1.0,
    asset_id: str | None = None,
    include_godot_adapter: bool = False,
    include_runtime: bool = False,
    dedup_slices: bool = True,
    scale2x_sizes: list[float] | None = None,
    hd_subpixel_2x: bool = False,
) -> dict[str, Any]:
    """Export an articulated `.vsvox` asset to unflattened Path A slice atlases + `metadata.json`.

    - Preserves independent `parts[]` hierarchy (`parent_id`), `z_base_local`, `pivot_z_local`, and
      cumulative `z_offset = round(world_piv_z / canonical_dz - pivot_xyz[2])`.
    - Translates `part_idx -> part_id` in `attach_deltas` and `socket_idx -> socket_id` in `socket_deltas`.
    - Scales horizontal `(dx, dy)` by `export_scale` while keeping physical voxel `dz` / `delta_z_px`.
    - Packs `C·N·E·T` atlases with `tight_rects` via `export_asset_bundle()`.
    """
    if isinstance(export_scale, bool) or not isinstance(export_scale, (int, float)) or not math.isfinite(float(export_scale)) or float(export_scale) <= 0.0:
        raise ValueError(f"export_scale must be a finite positive number (got {export_scale!r}).")
    vp = Path(vsvox_path).expanduser().resolve()
    out_path = Path(out_dir).expanduser().resolve()
    out_path.mkdir(parents=True, exist_ok=True)

    dec = decode_vsvox(vp.read_bytes())
    aid = _safe_id(asset_id or vp.stem)
    raw_parts = list(dec.get("parts") or [])
    can_dz = max(1e-5, float(dec.get("canonical_dz", 1.0)))
    scale = float(export_scale)
    cw, cd, ch = (max(1, int(v)) for v in dec.get("canonical_size", (16, 16, 16)))

    # Cumulative world pivot Z across parent_idx chain (memoized for any part order)
    n_parts = len(raw_parts)
    world_piv_z = [0.0] * n_parts
    done_z = [False] * n_parts
    vis_z = [False] * n_parts

    def _calc_world_piv_z(idx: int) -> float:
        if done_z[idx]:
            return world_piv_z[idx]
        if vis_z[idx]:
            return 0.0
        vis_z[idx] = True
        p = raw_parts[idx]
        pidx = int(p.get("parent_idx", -1))
        az = float((p.get("attach_xyz") or (0.0, 0.0, 0.0))[2])
        wz = az + (_calc_world_piv_z(pidx) if (0 <= pidx < n_parts and pidx != idx) else 0.0)
        vis_z[idx] = False
        done_z[idx] = True
        world_piv_z[idx] = wz
        return wz

    for pi in range(n_parts):
        _calc_world_piv_z(pi)

    baked_parts: list[BakedPart] = []
    recoil_by_part: dict[str, dict[str, Any]] = {}
    attach_z_phys_by_id: dict[str, float] = {}
    z_offset_by_id: dict[str, int] = {}
    z_base_by_id: dict[str, float] = {}

    for pi, p in enumerate(raw_parts):
        W, D, Z = (max(1, int(v)) for v in p["grid_size"])
        fc = max(1, int(p.get("frame_count", 1)))
        piv = tuple(float(v) for v in (p.get("pivot_xyz") or (0.0, 0.0, 0.0))[:3])
        att = tuple(float(v) for v in (p.get("attach_xyz") or (0.0, 0.0, 0.0))[:3])
        ir, ig, ib = p.get("interior_rgb", (128, 128, 128))
        pidx = int(p.get("parent_idx", -1))
        parent_id = str(raw_parts[pidx]["id"]) if 0 <= pidx < n_parts else None

        z_off = int(round(world_piv_z[pi] / can_dz - piv[2]))
        attach_z_phys_by_id[str(p["id"])] = round(float(att[2]), 4)
        z_offset_by_id[str(p["id"])] = z_off
        z_base_by_id[str(p["id"])] = float(piv[2])

        col_frames: list[np.ndarray] = []
        norm_frames: list[np.ndarray] = []
        em_frames: list[np.ndarray] = []
        tm_frames: list[np.ndarray] = []
        ao_frames: list[np.ndarray] = []

        for fi in range(fc):
            f_occ, f_skin0, f_skin1 = _extract_part_frame_raw(p, fi)
            col_f = np.zeros((Z, D, W, 4), dtype=np.uint8)
            em_f = np.zeros((Z, D, W, 4), dtype=np.uint8)
            tm_f = np.zeros((Z, D, W, 4), dtype=np.uint8)
            norms_loc = np.zeros((Z, D, W, 3), dtype=np.float32)
            norms_loc[..., 2] = 1.0

            if f_occ.any():
                col_f[f_occ, :3] = (int(ir), int(ig), int(ib))
                col_f[f_occ, 3] = 255
                skin_coords = np.argwhere(extract_skin_mask(f_occ))
                n_skin = min(int(skin_coords.shape[0]), int(f_skin0.shape[0]), int(f_skin1.shape[0]))
                if n_skin > 0:
                    zz, yy, xx = skin_coords[:n_skin, 0], skin_coords[:n_skin, 1], skin_coords[:n_skin, 2]
                    rgb_s = f_skin0[:n_skin, :3]
                    col_f[zz, yy, xx, :3] = rgb_s
                    norms_loc[zz, yy, xx] = decode_octahedral_u8(f_skin1[:n_skin, :2])

                    byte2 = f_skin1[:n_skin, 2]
                    em_v = (byte2 & 0x0F).astype(np.float32) / np.float32(15.0)
                    tm_v = ((byte2 >> 4) & 0x0F).astype(np.float32) / np.float32(15.0)

                    em_f[zz, yy, xx, :3] = np.clip(np.round(rgb_s.astype(np.float32) * em_v[:, None]), 0.0, 255.0).astype(np.uint8)
                    em_f[zz, yy, xx, 3] = np.clip(np.round(em_v * 255.0), 0.0, 255.0).astype(np.uint8)

                    tm_u8 = np.clip(np.round(tm_v * 255.0), 0.0, 255.0).astype(np.uint8)
                    tm_f[zz, yy, xx, 0] = tm_u8
                    tm_f[zz, yy, xx, 1] = tm_u8
                    tm_f[zz, yy, xx, 2] = tm_u8
                    tm_f[zz, yy, xx, 3] = tm_u8

            norm_f = encode_normal_map(norms_loc, f_occ, convention="opengl")
            col_frames.append(col_f)
            norm_frames.append(norm_f)
            em_frames.append(em_f)
            tm_frames.append(tm_f)
            ao_frames.append(np.ones((Z, D, W), dtype=np.float32))

        raw_mot = dict(p.get("motion") or {})
        raw_mot["frame_count"] = fc
        mot_spec = motion_spec_from_dict(raw_mot)
        mot_type = "turret" if mot_spec.mode in ("spin", "sweep") else "static"

        bp = BakedPart(
            id=str(p["id"]),
            name=str(p["id"]),
            motion_type=mot_type,
            color=np.concatenate(col_frames, axis=0),
            normal=np.concatenate(norm_frames, axis=0),
            emissive=np.concatenate(em_frames, axis=0),
            team_mask=np.concatenate(tm_frames, axis=0),
            ao=np.concatenate(ao_frames, axis=0),
            tight_box_xy=(0, 0, W, D),
            z_start=z_off,
            z_end=z_off + Z,
            pivot_xy=(piv[0], piv[1]),
            attach_offset_xy=(att[0], att[1]),
            z_offset=z_off,
            parent_id=parent_id,
            local_anchor_xy=(0.0, 0.0),
            motion=mot_spec,
            frame_count=fc,
            slices_per_frame=Z,
            source_kind="vsvox_part",
            grid_size=(W, D),
            baked_layer_scale=1.0,
            pivot_z_local=float(piv[2]),
            z_base_local=float(piv[2]),
            caster_layer_default=int(p.get("caster_layer_default", 0)),
        )
        # Attach base_yaw_deg dynamically (consumed by exporter.py via getattr)
        bp.base_yaw_deg = float(p.get("base_yaw_deg", 0.0))  # type: ignore[attr-defined]
        baked_parts.append(bp)
        if isinstance(p.get("recoil"), dict):
            recoil_by_part[str(p["id"])] = dict(p["recoil"])

    sockets_for_bundle: list[dict[str, Any]] = []
    for s in dec.get("sockets") or []:
        lox, loy = (s.get("local_offset_px") or (0.0, 0.0))[:2]
        sockets_for_bundle.append(
            {
                "id": str(s["id"]),
                "name": str(s["id"]),
                "kind": str(s.get("kind", "muzzle")),
                "parent_id": str(s.get("parent_id", "")),
                "offset_1x_px": [float(lox), float(loy)],
                "z_1x_px": float(s.get("local_z_px", 0.0)),
                "yaw_deg": float(s.get("yaw_deg", 0.0)),
                "color": str(s.get("color", "#38e8ff")),
                "fire_group": str(s.get("fire_group", "main")),
                "fire_order": int(s.get("fire_order", 0)),
                "draw_layer": str(s.get("draw_layer", "auto")),
            }
        )

    vb = ViewBundle(
        views=[np.zeros((cd, cw, 4), dtype=np.uint8) for _ in range(4)],
        W=cw,
        D=cd,
        H=ch,
        orig_W=cw,
        orig_D=cd,
        orig_H=ch,
        scale_used=1.0,
        had_bg=False,
        raw_bboxes=[(0, 0, cw, cd) for _ in range(4)],
    )
    preset = {
        "slice_count": max(1, ch),
        "z_scale": 1.0,
        "export_scale": scale,
        "atlas_layout": "auto_grid",
        "cell_padding": 1,
        "max_tex_size": 4096,
        "normal_convention": "opengl",
        "pivot_origin": "center",
        "emissive_enabled": True,
        "team_enabled": True,
    }
    metadata = export_asset_bundle(
        baked_parts,
        vb,
        preset,
        out_path,
        aid,
        include_runtime=bool(include_runtime),
        include_godot_adapter=bool(include_godot_adapter),
        sockets=sockets_for_bundle,
        recoil_by_part=recoil_by_part,
        export_format="stack",
        dedup_slices=bool(dedup_slices),
    )

    # Preserve exact .vsvox canonical_dz & socket Z slices and enrich with clips/attach_deltas/socket_deltas
    metadata["canonical_dz"] = round(can_dz, 6)
    for pm in metadata.get("parts") or []:
        pid = str(pm.get("id", ""))
        if pid in attach_z_phys_by_id:
            pm["attach_z_phys"] = attach_z_phys_by_id[pid]
    for sm in metadata.get("sockets") or []:
        par_id = str(sm.get("parent_id", ""))
        zb = z_base_by_id.get(par_id, 0.0)
        zoff = z_offset_by_id.get(par_id, 0)
        loc_z_sl = zb + float(sm.get("z_1x_px", 0.0)) / can_dz
        sm["local_z_slice"] = round(loc_z_sl, 4)
        sm["z_slice"] = round(float(zoff) + loc_z_sl, 4)

    id_by_idx = [str(p["id"]) for p in raw_parts]
    sock_ids = [str(s["id"]) for s in (dec.get("sockets") or [])]

    metadata["clips"] = [dict(c) for c in (dec.get("clips") or [])]
    from . import motion_qa as engine_mqa
    eff_motion_meta = engine_mqa.load_vsvox_motion_meta(vp)
    if isinstance(eff_motion_meta, dict):
        gs_map = eff_motion_meta.get("ground_speed")
        if isinstance(gs_map, dict) and gs_map:
            metadata["ground_speed"] = dict(gs_map)
    metadata["attach_deltas"] = [
        {
            "part_id": id_by_idx[int(ad["part_idx"])],
            "parent_frame_idx": int(ad.get("parent_frame_idx", 0)),
            "delta_xyz": [
                round(float(ad["delta_xyz"][0]) * scale, 4),
                round(float(ad["delta_xyz"][1]) * scale, 4),
                round(float(ad["delta_xyz"][2]), 4),
            ],
        }
        for ad in (dec.get("attach_deltas") or [])
        if 0 <= int(ad.get("part_idx", -1)) < len(id_by_idx)
    ]
    metadata["socket_deltas"] = [
        {
            "socket_id": sock_ids[int(sd["socket_idx"])],
            "frame_idx": int(sd.get("frame_idx", 0)),
            "delta_offset_px": [
                round(float(sd["delta_offset_px"][0]) * scale, 4),
                round(float(sd["delta_offset_px"][1]) * scale, 4),
            ],
            "delta_z_px": round(float(sd.get("delta_z_px", 0.0)), 4),
            "delta_yaw_deg": round(float(sd.get("delta_yaw_deg", 0.0)), 4),
        }
        for sd in (dec.get("socket_deltas") or [])
        if 0 <= int(sd.get("socket_idx", -1)) < len(sock_ids)
    ]

    # Optional crisp Scale2x (EPX) / Sub-Pixel 4-Pass 2x HD multi-size sibling bundles
    eff_scale2x_sizes: list[float] = [float(s) for s in (scale2x_sizes or [])]
    if hd_subpixel_2x and not any(abs(s - 2.0) < 1e-4 for s in eff_scale2x_sizes):
        eff_scale2x_sizes.append(2.0)

    if eff_scale2x_sizes:
        size_variants: list[dict[str, Any]] = []
        seen_tags: set[str] = set()
        for raw_sv in eff_scale2x_sizes:
            sv = float(raw_sv)
            if sv <= 0.05:
                continue
            tag = f"{int(round(sv))}x" if abs(sv - round(sv)) < 1e-4 else f"{sv:g}x"
            if tag in seen_tags:
                continue
            seen_tags.add(tag)
            is_hd_variant = bool(hd_subpixel_2x and abs(sv - 2.0) < 1e-4)
            var_rel = f"sizes/{aid}@{tag}"
            var_dir = out_path / "sizes" / f"{aid}@{tag}"
            var_dir.mkdir(parents=True, exist_ok=True)

            scaled_parts: list[BakedPart] = []
            hd_hits = 0
            hd_misses = 0
            for bp in baked_parts:
                old_d, old_w = int(bp.color.shape[1]), int(bp.color.shape[2])
                if is_hd_variant:
                    sc_col, sc_norm, sc_extras, hd_stats = subpixel_hd_2x_volume(
                        bp.color,
                        bp.normal,
                        [bp.emissive, bp.team_mask],
                        slices_per_frame=bp.slices_per_frame,
                    )
                    sc_em, sc_tm = sc_extras[0], sc_extras[1]
                    hd_hits += int(hd_stats.get("cache_hits", 0))
                    hd_misses += int(hd_stats.get("cache_misses", 0))
                else:
                    sc_col, sc_extras = scale2x_guided_volume(
                        bp.color,
                        [bp.normal, bp.emissive, bp.team_mask],
                        scale=sv,
                    )
                    sc_norm, sc_em, sc_tm = sc_extras[0], sc_extras[1], sc_extras[2]
                new_d, new_w = int(sc_col.shape[1]), int(sc_col.shape[2])
                sx = float(new_w) / float(max(1, old_w))
                sy = float(new_d) / float(max(1, old_d))
                sbp = BakedPart(
                    id=bp.id,
                    name=bp.name,
                    motion_type=bp.motion_type,
                    color=sc_col,
                    normal=sc_norm,
                    emissive=sc_em,
                    team_mask=sc_tm,
                    ao=np.ones((sc_col.shape[0], new_d, new_w), dtype=np.float32),
                    tight_box_xy=(0, 0, new_w, new_d),
                    z_start=bp.z_start,
                    z_end=bp.z_end,
                    pivot_xy=(round(float(bp.pivot_xy[0]) * sx, 4), round(float(bp.pivot_xy[1]) * sy, 4)),
                    attach_offset_xy=(round(float(bp.attach_offset_xy[0]) * sv, 4), round(float(bp.attach_offset_xy[1]) * sv, 4)),
                    z_offset=bp.z_offset,
                    parent_id=bp.parent_id,
                    local_anchor_xy=(round(float(bp.local_anchor_xy[0]) * sv, 4), round(float(bp.local_anchor_xy[1]) * sv, 4)),
                    motion=bp.motion,
                    frame_count=bp.frame_count,
                    slices_per_frame=bp.slices_per_frame,
                    source_kind=bp.source_kind,
                    grid_size=(new_w, new_d),
                    baked_layer_scale=bp.baked_layer_scale,
                    pivot_z_local=bp.pivot_z_local,
                    z_base_local=bp.z_base_local,
                    caster_layer_default=bp.caster_layer_default,
                )
                sbp.base_yaw_deg = float(getattr(bp, "base_yaw_deg", 0.0))  # type: ignore[attr-defined]
                scaled_parts.append(sbp)

            scaled_sockets: list[dict[str, Any]] = []
            for sm in sockets_for_bundle:
                sc_s = dict(sm)
                sc_s["offset_1x_px"] = [
                    round(float(sm["offset_1x_px"][0]) * sv, 4),
                    round(float(sm["offset_1x_px"][1]) * sv, 4),
                ]
                scaled_sockets.append(sc_s)

            scaled_recoil: dict[str, dict[str, Any]] = {}
            for rpid, rcfg in recoil_by_part.items():
                rc = dict(rcfg)
                if "distance_px" in rc:
                    rc["distance_px"] = round(float(rc["distance_px"]) * sv, 4)
                scaled_recoil[rpid] = rc

            sc_cw = max(1, int(round(float(cw) * sv)))
            sc_cd = max(1, int(round(float(cd) * sv)))
            sc_vb = ViewBundle(
                views=[np.zeros((sc_cd, sc_cw, 4), dtype=np.uint8) for _ in range(4)],
                W=sc_cw,
                D=sc_cd,
                H=ch,
                orig_W=sc_cw,
                orig_D=sc_cd,
                orig_H=ch,
                scale_used=1.0,
                had_bg=False,
                raw_bboxes=[(0, 0, sc_cw, sc_cd) for _ in range(4)],
            )
            sc_preset = dict(preset)
            sc_preset["export_scale"] = 1.0
            sc_meta = export_asset_bundle(
                scaled_parts,
                sc_vb,
                sc_preset,
                var_dir,
                aid,
                include_runtime=False,
                include_godot_adapter=False,
                sockets=scaled_sockets,
                recoil_by_part=scaled_recoil,
                export_format="stack",
                dedup_slices=bool(dedup_slices),
            )
            sc_meta["canonical_dz"] = round(can_dz, 6)
            sc_meta["scale2x_factor"] = round(sv, 4)
            if is_hd_variant:
                sc_meta["hd_subpixel_2x"] = True
                sc_meta["bake_mode"] = "subpixel_4pass_2x"
                sc_meta["subpixel_memo_stats"] = {
                    "cache_hits": int(hd_hits),
                    "cache_misses": int(hd_misses),
                    "palette_locked": True,
                    "bake_mode": "subpixel_4pass_2x",
                }
            for pm in sc_meta.get("parts") or []:
                pid = str(pm.get("id", ""))
                if pid in attach_z_phys_by_id:
                    pm["attach_z_phys"] = attach_z_phys_by_id[pid]
            for sm in sc_meta.get("sockets") or []:
                par_id = str(sm.get("parent_id", ""))
                zb = z_base_by_id.get(par_id, 0.0)
                zoff = z_offset_by_id.get(par_id, 0)
                loc_z_sl = zb + float(sm.get("z_1x_px", 0.0)) / can_dz
                sm["local_z_slice"] = round(loc_z_sl, 4)
                sm["z_slice"] = round(float(zoff) + loc_z_sl, 4)
            sc_meta["clips"] = [dict(c) for c in (dec.get("clips") or [])]
            sc_meta["attach_deltas"] = [
                {
                    "part_id": id_by_idx[int(ad["part_idx"])],
                    "parent_frame_idx": int(ad.get("parent_frame_idx", 0)),
                    "delta_xyz": [
                        round(float(ad["delta_xyz"][0]) * sv, 4),
                        round(float(ad["delta_xyz"][1]) * sv, 4),
                        round(float(ad["delta_xyz"][2]), 4),
                    ],
                }
                for ad in (dec.get("attach_deltas") or [])
                if 0 <= int(ad.get("part_idx", -1)) < len(id_by_idx)
            ]
            sc_meta["socket_deltas"] = [
                {
                    "socket_id": sock_ids[int(sd["socket_idx"])],
                    "frame_idx": int(sd.get("frame_idx", 0)),
                    "delta_offset_px": [
                        round(float(sd["delta_offset_px"][0]) * sv, 4),
                        round(float(sd["delta_offset_px"][1]) * sv, 4),
                    ],
                    "delta_z_px": round(float(sd.get("delta_z_px", 0.0)), 4),
                    "delta_yaw_deg": round(float(sd.get("delta_yaw_deg", 0.0)), 4),
                }
                for sd in (dec.get("socket_deltas") or [])
                if 0 <= int(sd.get("socket_idx", -1)) < len(sock_ids)
            ]
            (var_dir / "metadata.json").write_text(
                json.dumps(sc_meta, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )
            size_variants.append(
                {
                    "scale": round(sv, 4),
                    "tag": tag,
                    "dir": var_rel,
                    "manifest": f"{var_rel}/metadata.json",
                }
            )
        if size_variants:
            metadata["size_variants"] = size_variants

    (out_path / "metadata.json").write_text(
        json.dumps(metadata, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return metadata
