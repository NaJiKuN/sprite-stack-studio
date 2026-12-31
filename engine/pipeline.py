"""High-level end-to-end baking pipeline for VoxelStack Studio."""

from __future__ import annotations

import copy
import dataclasses
import inspect
import json
import re
import threading
import time
from collections import OrderedDict
from collections.abc import Callable
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .carver import build_voxel_volume, compute_thin_protection_mask
from .exporter import compute_atlas_metrics
from .image_safety import open_image_safe
from .maps import _apply_2d_brush_overrides_1d, compute_sdf_normals, shade_and_bake_maps
from .mesh_voxelizer import (
    apply_axis_matrix,
    auto_detect_axis_convention,
    extract_rows_of_four_views,
    load_mesh_parts,
    mirror_voxel_grid_x,
    parse_axis_convention,
    project_views_onto_part_voxels,
    shade_part_voxels,
    synthesize_orthographic_view_bundle,
    transform_bounds,
    voxelize_mesh_to_grid,
)
from .palette import resolve_active_palette_colors, snap_rgb_pts_oklab
from .preflight import extract_four_views, resize_hard_alpha
from .presets import get_default_preset
from .project import decode_mask_dict, normalize_asset_overrides
from .rotator import bake_multiframe_rotated_part
from .slice_patch import (
    apply_slice_patches_multipart,
    apply_slice_patches_single,
    compute_preflight_sig,
    diffuse_nearest_occupied_rgb,
    evaluate_preflight_sig,
    migrate_slice_patches_to_ref_z,
    normalize_slice_patches,
    rescale_slice_patches,
    resolve_target_z_indices,
    shift_slice_patches,
)
from .splitter import _crop_part_to_baked, split_and_inpaint_parts
from .vox_importer import load_vox_volume, resample_vox_volume, synthesize_vox_view_bundle
from .types import (
    BakedPart,
    LayerSpec,
    MotionSpec,
    PartRegion,
    ViewBundle,
    VoxelVolume,
    layer_spec_from_dict,
    layer_transform_to_dict,
    motion_spec_from_dict,
    part_region_from_dict,
)

_STUDIO_ROOT = Path(__file__).resolve().parent.parent

_LAYER_BAKE_CACHE_MAX = 32
_LAYER_BAKE_CACHE: OrderedDict[tuple[Any, ...], list[dict[str, Any]]] = OrderedDict()
_LAYER_BAKE_CACHE_LOCK = threading.Lock()

_ALLOWED_LAYER_GEOM_PREFIXES = ("cavity_", "shell_")
_ALLOWED_LAYER_GEOM_KEYS = {
    "rounding",
    "bevel",
    "symmetry",
    "thin_protect_px",
    "photo_hull_enabled",
    "photo_hull_strength",
    "relief_depth_px",
    "side_nose",
}


def _load_source_image(source_img_or_path: Image.Image | str | Path) -> Image.Image:
    if isinstance(source_img_or_path, Image.Image):
        return source_img_or_path.convert("RGBA")
    path = Path(source_img_or_path)
    with open_image_safe(path) as img:
        return img.convert("RGBA")


def _compute_canonical_dz(vb: ViewBundle, eff_preset: dict[str, Any]) -> float:
    """Compute canonical world physical thickness per slice from base asset."""
    base_slices = max(1, int(eff_preset.get("slice_count", 36)))
    z_scale = float(eff_preset.get("z_scale", 1.0))
    return float(vb.H * z_scale) / float(base_slices)


def _compute_total_slices(baked_parts: list[BakedPart], base_slice_count: int) -> int:
    """Compute global maxZ across base slice_count and all elevated/multi-frame parts."""
    max_z = max(1, int(base_slice_count))
    for p in baked_parts:
        spf = int(getattr(p, "slices_per_frame", 0) or 0)
        if spf <= 0:
            fc = max(1, int(getattr(p, "frame_count", 1) or 1))
            spf = int(p.color.shape[0]) // fc
        max_z = max(max_z, int(p.z_offset) + spf)
    return int(max_z)


def _motion_type_from_spec(m: MotionSpec) -> str:
    """Map MotionSpec back to legacy motion_type string for compatibility."""
    if m.mode == "static":
        return "static"
    if m.mode == "sweep":
        return "turret"
    return "rotor" if float(m.speed_deg_s) >= 200.0 else "radar"


def _compute_local_anchor_xy(tx: float, ty: float, base_scale: float) -> tuple[float, float]:
    """Compute parent-spine anchor offset in working pixels (fixes lateral tail-rotor depth)."""
    if abs(tx) > 2.0 and abs(ty) > abs(tx):
        return (0.0, round(float(ty * base_scale), 4))
    if abs(ty) > 2.0 and abs(tx) > abs(ty):
        return (round(float(tx * base_scale), 4), 0.0)
    return (0.0, 0.0)


def _parse_target_footprint_px(eff_preset: dict[str, Any]) -> int:
    """Parse and clamp target_footprint_px (0 = native off, else clamped to [16, 512])."""
    try:
        raw = int(round(float(eff_preset.get("target_footprint_px", 0) or 0)))
    except (TypeError, ValueError):
        return 0
    if raw <= 0:
        return 0
    return max(16, min(512, raw))


def _resolve_target_footprint_dims(
    orig_W: int,
    orig_D: int,
    orig_H: int,
    target_fp: int,
    quality: str,
) -> tuple[int, int, int, float]:
    """Compute working (W, D, H, eff_scale) for a clamped target_fp > 0."""
    fp_scale = float(target_fp) / float(max(1, int(orig_W), int(orig_D)))
    is_draft_down = str(quality or "bake").strip().lower() == "draft" and target_fp > 112
    eff_scale = fp_scale * 0.5 if is_draft_down else fp_scale

    tW = max(2, int(round(orig_W * eff_scale)))
    tD = max(2, int(round(orig_D * eff_scale)))
    tH = max(2, int(round(orig_H * eff_scale)))
    if not is_draft_down:
        if orig_W >= orig_D:
            tW = target_fp
        else:
            tD = target_fp
    return tW, tD, tH, float(eff_scale)


def _build_layer_preset(
    eff_preset: dict[str, Any],
    geom_overrides: dict[str, Any] | None,
) -> dict[str, Any]:
    """Inherit shared world lighting/team palette from eff_preset and apply per-layer geometry overrides."""
    layer_preset = copy.deepcopy(eff_preset)
    layer_preset["target_footprint_px"] = 0
    if isinstance(geom_overrides, dict):
        for k, v in geom_overrides.items():
            if v is None or v == "":
                continue
            if k in _ALLOWED_LAYER_GEOM_KEYS or any(
                k.startswith(pref) for pref in _ALLOWED_LAYER_GEOM_PREFIXES
            ):
                layer_preset[k] = copy.deepcopy(v)
    return layer_preset


def _bundle_mtime_sig(bundle_dir: Path) -> str:
    entries: list[str] = []
    if bundle_dir.is_dir():
        for p in sorted(bundle_dir.iterdir(), key=lambda x: x.name):
            if p.is_file() and p.suffix.lower() in {".glb", ".obj", ".json", ".png", ".jpg", ".webp"}:
                try:
                    st = p.stat()
                    entries.append(f"{p.name}:{st.st_mtime_ns}:{st.st_size}")
                except OSError:
                    continue
        masks_dir = bundle_dir / "masks"
        if masks_dir.is_dir():
            for p in sorted(masks_dir.glob("*.png")):
                try:
                    st = p.stat()
                    entries.append(f"masks/{p.name}:{st.st_mtime_ns}:{st.st_size}")
                except OSError:
                    continue
    return "|".join(entries)


def _default_resolve_layer_asset(layer: LayerSpec) -> dict[str, Any]:
    """Standalone asset resolver fallback when bake_external_layers runs without server resolver."""
    kind = str(layer.source_kind or "four_view").strip().lower()
    if kind == "sculta_3d_glb" or layer.bundle_dir:
        raw = layer.bundle_dir or layer.source_path or layer.asset_id
        cands = [
            Path(raw).expanduser(),
            _STUDIO_ROOT / raw,
            _STUDIO_ROOT.parent / "sculta_pipeline" / "out" / raw,
        ]
        for cand in cands:
            if cand.is_dir():
                bdir = cand.resolve()
                return {
                    "source_kind": "sculta_3d_glb",
                    "bundle_dir": str(bdir),
                    "glb_path": None,
                    "texture_sheet": None,
                    "metadata": None,
                    "mtime_sig": _bundle_mtime_sig(bdir),
                }
        raise FileNotFoundError(f"Sculta layer bundle not found for layer '{layer.id}': {raw}")

    raw_src = layer.source_path or ""
    if kind == "vox_3d" or str(raw_src).strip().lower().endswith(".vox"):
        cands_v: list[Path] = []
        if raw_src:
            cands_v.extend([Path(raw_src).expanduser(), _STUDIO_ROOT / raw_src, _STUDIO_ROOT.parent / raw_src])
        if layer.asset_id:
            cands_v.append(_STUDIO_ROOT / "uploads" / "vox" / f"{layer.asset_id}.vox")
            cands_v.append(_STUDIO_ROOT / "uploads" / f"{layer.asset_id}.vox")
        for cand in cands_v:
            if cand.is_file():
                resolved = cand.resolve()
                try:
                    mtime_ns = str(resolved.stat().st_mtime_ns)
                except OSError:
                    mtime_ns = "0"
                return {
                    "source_kind": "vox_3d",
                    "source_path": str(resolved),
                    "mtime_sig": mtime_ns,
                }
        raise FileNotFoundError(
            f"VOX layer file not found for layer '{layer.id}' (source_path={layer.source_path!r}, asset_id={layer.asset_id!r})"
        )

    cands_f: list[Path] = []
    if raw_src:
        cands_f.extend([Path(raw_src).expanduser(), _STUDIO_ROOT / raw_src, _STUDIO_ROOT.parent / raw_src])
    if layer.asset_id:
        for ext in (".png", ".jpg", ".jpeg", ".webp"):
            cands_f.append(_STUDIO_ROOT / "uploads" / f"{layer.asset_id}{ext}")
    for cand in cands_f:
        if cand.is_file():
            resolved = cand.resolve()
            try:
                mtime_ns = str(resolved.stat().st_mtime_ns)
            except OSError:
                mtime_ns = "0"
            return {
                "source_kind": "four_view",
                "source_path": str(resolved),
                "mtime_sig": mtime_ns,
            }
    raise FileNotFoundError(
        f"Layer source image not found for layer '{layer.id}' (source_path={layer.source_path!r}, asset_id={layer.asset_id!r})"
    )


def _rotate_cut_parts_if_needed(
    baked_parts: list[BakedPart],
    parts: list[PartRegion],
    vol: VoxelVolume,
    full_maps: dict[str, np.ndarray],
    vb: ViewBundle,
    eff_preset: dict[str, Any],
    quality: str,
    canonical_dz: float,
    emissive_masks: dict[str, Any] | None,
    team_masks: dict[str, Any] | None,
) -> tuple[list[BakedPart], bool]:
    """Bake multi-frame single-atlas X/Y rotations for any cut PartRegion with axis in ('x', 'y')."""
    q_mode = str(quality or "bake").strip().lower()
    part_by_id = {p.id: p for p in parts}
    Z_vol, D_vol, W_vol = vol.occ.shape
    any_rotated = False
    out: list[BakedPart] = []

    for bp in baked_parts:
        if bp.id == "base_hull":
            out.append(bp)
            continue
        p_spec = part_by_id.get(bp.id)
        m = getattr(bp, "motion", None) or (p_spec.motion if p_spec is not None else None)
        if m is None:
            m = motion_spec_from_dict(None, legacy_motion_type=bp.motion_type)

        if m.axis not in ("x", "y") or m.mode == "static":
            out.append(bp)
            continue

        x0, y0, x1, y1 = bp.tight_box_xy
        occ_p = np.zeros((Z_vol, D_vol, W_vol), dtype=bool)
        occ_p[bp.z_start : bp.z_end, y0:y1, x0:x1] = bp.color[..., 3] >= 128
        if not occ_p.any():
            out.append(bp)
            continue

        any_rotated = True
        zs_p = np.where(occ_p.any(axis=(1, 2)))[0]
        z_lo = int(zs_p[0])
        z_center = 0.5 * float(bp.z_start + bp.z_end)
        pivot_z_norm = z_center / float(max(1, Z_vol))
        pivot_norm = p_spec.pivot if p_spec is not None else (
            (float(x0) + float(bp.pivot_xy[0])) / float(max(1, W_vol)),
            (float(y0) + float(bp.pivot_xy[1])) / float(max(1, D_vol)),
        )
        base_rgb = np.zeros((Z_vol, D_vol, W_vol, 3), dtype=np.float32)
        color_unlit = full_maps.get("color_unlit", full_maps["color_lit"])
        base_rgb[occ_p] = color_unlit[occ_p, :3].astype(np.float32) / np.float32(255.0)

        eff_frames = min(4, int(m.frame_count)) if q_mode == "draft" else int(m.frame_count)
        eff_frames = max(2, min(16, eff_frames))

        rot = bake_multiframe_rotated_part(
            occ=occ_p,
            base_rgb=base_rgb,
            vb=vb,
            preset=eff_preset,
            axis=m.axis,
            frame_count=eff_frames,
            symmetry_period=int(m.symmetry_period),
            canonical_dz=canonical_dz,
            pivot_norm=pivot_norm,
            pivot_z_norm=pivot_z_norm,
            thin_mask=None,
            user_emissive_masks=emissive_masks if emissive_masks else None,
            user_team_masks=team_masks if team_masks else None,
        )
        rot_z_offset = max(0, int(round(z_center + float(rot["z_pivot_offset"]))))
        rot_pivot_z_local = round(-float(rot["z_pivot_offset"]), 4)
        rot_z_base_local = round(rot_pivot_z_local - (float(z_center) - float(z_lo)), 4)
        out.append(
            BakedPart(
                id=bp.id,
                name=bp.name,
                motion_type=bp.motion_type,
                color=rot["color"],
                normal=rot["normal"],
                emissive=rot["emissive"],
                team_mask=rot["team_mask"],
                ao=rot["ao"],
                tight_box_xy=tuple(int(v) for v in rot["tight_box_xy"]),
                z_start=int(rot["z_start"]),
                z_end=int(rot["z_end"]),
                pivot_xy=(float(rot["pivot_xy"][0]), float(rot["pivot_xy"][1])),
                attach_offset_xy=bp.attach_offset_xy,
                z_offset=rot_z_offset,
                parent_id=bp.parent_id,
                local_anchor_xy=bp.local_anchor_xy,
                motion=m,
                frame_count=int(rot["frame_count"]),
                slices_per_frame=int(rot["slices_per_frame"]),
                source_kind=bp.source_kind,
                grid_size=(int(W_vol), int(D_vol)),
                baked_layer_scale=float(getattr(bp, "baked_layer_scale", 1.0) or 1.0),
                pivot_z_local=rot_pivot_z_local,
                z_base_local=rot_z_base_local,
            )
        )

    return out, any_rotated


def _rotate_baked_part_xy(
    bp: BakedPart,
    occ_p: np.ndarray,
    base_rgb: np.ndarray,
    vb: ViewBundle,
    layer_preset: dict[str, Any],
    motion: MotionSpec,
    eff_frames: int,
    canonical_dz: float,
    pivot_norm: tuple[float, float],
    pivot_z_frac: float = 0.5,
    baked_layer_scale: float = 1.0,
) -> tuple[BakedPart, int]:
    """Rotate a single-frame layer volume into a multi-frame X/Y BakedPart and return `(part, rel_z_offset)`."""
    Z_l, D_l, W_l = occ_p.shape
    zs = np.where(occ_p.any(axis=(1, 2)))[0]
    if zs.size == 0:
        return bp, 0

    z_lo = int(zs[0])
    z_hi = int(zs[-1]) + 1
    pz_clamped = max(0.0, min(1.0, float(pivot_z_frac)))
    z_center_local = float(z_lo) + pz_clamped * float(max(1, z_hi - z_lo))
    pivot_z_norm = z_center_local / float(max(1, Z_l))

    rot = bake_multiframe_rotated_part(
        occ=occ_p,
        base_rgb=base_rgb,
        vb=vb,
        preset=layer_preset,
        axis=motion.axis,
        frame_count=eff_frames,
        symmetry_period=int(motion.symmetry_period),
        canonical_dz=canonical_dz,
        pivot_norm=pivot_norm,
        pivot_z_norm=pivot_z_norm,
        thin_mask=None,
    )
    rel_z_offset = int(round((z_center_local - float(z_lo)) + float(rot["z_pivot_offset"])))
    rot_pivot_z_local = round(-float(rot["z_pivot_offset"]), 4)
    rot_z_base_local = round(rot_pivot_z_local - (float(z_center_local) - float(z_lo)), 4)
    rotated_bp = BakedPart(
        id=bp.id,
        name=bp.name,
        motion_type=bp.motion_type,
        color=rot["color"],
        normal=rot["normal"],
        emissive=rot["emissive"],
        team_mask=rot["team_mask"],
        ao=rot["ao"],
        tight_box_xy=tuple(int(v) for v in rot["tight_box_xy"]),
        z_start=int(rot["z_start"]),
        z_end=int(rot["z_end"]),
        pivot_xy=(float(rot["pivot_xy"][0]), float(rot["pivot_xy"][1])),
        attach_offset_xy=bp.attach_offset_xy,
        z_offset=0,
        parent_id=bp.parent_id,
        local_anchor_xy=bp.local_anchor_xy,
        motion=motion,
        frame_count=int(rot["frame_count"]),
        slices_per_frame=int(rot["slices_per_frame"]),
        source_kind=bp.source_kind,
        grid_size=(int(W_l), int(D_l)),
        baked_layer_scale=float(baked_layer_scale),
        pivot_z_local=rot_pivot_z_local,
        z_base_local=rot_z_base_local,
    )
    return rotated_bp, rel_z_offset


def bake_external_layers(
    base_res: dict[str, Any],
    layers: list[LayerSpec | dict[str, Any]],
    eff_preset: dict[str, Any],
    quality: str = "bake",
    resolve_asset_fn: Callable[[LayerSpec], dict[str, Any]] | None = None,
) -> list[BakedPart]:
    """Bake visible external composite layers (`four_view`, `sculta_3d_glb`, or `vox_3d`) with shared lighting,
    unified `canonical_dz`, native 1:1 scale, optional X/Y multi-frame rotation, and per-layer LRU caching.
    """
    if not layers:
        return []

    vb_base: ViewBundle = base_res["view_bundle"]
    base_scale = float(base_res.get("scale_used", getattr(vb_base, "scale_used", 1.0)) or 1.0)
    canonical_dz = float(base_res.get("canonical_dz") or _compute_canonical_dz(vb_base, eff_preset))
    q_mode = str(quality or base_res.get("quality_used", "bake") or "bake").strip().lower()
    if q_mode not in ("draft", "bake"):
        q_mode = "bake"

    resolver = resolve_asset_fn or _default_resolve_layer_asset
    assembled: list[BakedPart] = []

    for raw_layer in layers:
        layer = layer_spec_from_dict(raw_layer)
        if not layer.visible:
            continue

        resolved = resolver(layer)
        eff_source_kind = str(resolved.get("source_kind") or layer.source_kind or "four_view").strip().lower()
        if eff_source_kind not in ("four_view", "sculta_3d_glb", "vox_3d"):
            eff_source_kind = "four_view"
        if eff_source_kind == "four_view" and str(resolved.get("source_path") or layer.source_path or "").lower().endswith(".vox"):
            eff_source_kind = "vox_3d"

        layer_tf = layer_transform_to_dict(layer.transform)
        tx = float(layer_tf.get("x", 0.0))
        ty = float(layer_tf.get("y", 0.0))
        tz = float(layer_tf.get("z", 0.0))
        layer_scale = max(0.05, float(layer_tf.get("scale", 1.0)))
        base_yaw_deg = float(layer_tf.get("yaw_deg", 0.0))
        raw_piv = layer_tf.get("pivot", [0.5, 0.5])
        pivot_norm = (
            (max(0.0, min(1.0, float(raw_piv[0]))), max(0.0, min(1.0, float(raw_piv[1]))))
            if isinstance(raw_piv, (list, tuple)) and len(raw_piv) >= 2
            else (0.5, 0.5)
        )
        try:
            pivot_z_frac = max(0.0, min(1.0, float(layer_tf.get("pivot_z", 0.5))))
        except (TypeError, ValueError):
            pivot_z_frac = 0.5

        motion = motion_spec_from_dict(layer.motion)
        is_xy_rot = motion.axis in ("x", "y") and motion.mode != "static"
        eff_frames = (
            max(2, min(16, min(4, int(motion.frame_count)) if q_mode == "draft" else int(motion.frame_count)))
            if is_xy_rot
            else 1
        )
        xy_motion_bake_key: tuple[Any, ...] = (
            (
                "xy",
                motion.axis,
                eff_frames,
                int(motion.symmetry_period),
                round(pivot_norm[0], 5),
                round(pivot_norm[1], 5),
                round(pivot_z_frac, 5),
            )
            if is_xy_rot
            else ("z_or_static",)
        )

        layer_preset = _build_layer_preset(eff_preset, layer.geometry_overrides)
        z_scale = float(layer_preset.get("z_scale", 1.0))
        mirror_x = bool(getattr(layer, "mirror_x", False))

        if eff_source_kind == "sculta_3d_glb":
            bdir = Path(str(resolved.get("bundle_dir") or layer.bundle_dir or layer.source_path)).resolve()
            resolved_source_key = str(bdir)
        else:
            spath = Path(str(resolved.get("source_path") or layer.source_path)).resolve()
            resolved_source_key = str(spath)

        mtime_sig = str(resolved.get("mtime_sig", "0"))

        # Check cache before baking; note layer_preset slice_count for four_view depends only on
        # resolved source + working_scale + layer_scale + canonical_dz + z_scale, so build preset json
        # deterministically after resolving target slice_count or key on base layer_preset.
        # Compute effective_preset_json excluding transform/parent/Z-motion so moving/Z-tuning always hits!
        effective_preset_json = json.dumps(
            layer_preset, sort_keys=True, separators=(",", ":"), default=str
        )
        cache_key = (
            resolved_source_key,
            mtime_sig,
            eff_source_kind,
            q_mode,
            round(base_scale, 4),
            round(layer_scale, 4),
            round(canonical_dz, 5),
            effective_preset_json,
            xy_motion_bake_key,
            mirror_x,
        )

        templates: list[dict[str, Any]] | None = None
        with _LAYER_BAKE_CACHE_LOCK:
            hit = _LAYER_BAKE_CACHE.get(cache_key)
            if hit is not None:
                _LAYER_BAKE_CACHE.move_to_end(cache_key)
                templates = hit

        if templates is None:
            templates = []
            if eff_source_kind == "sculta_3d_glb":
                glb_p = resolved.get("glb_path")
                tex_p = resolved.get("texture_sheet")
                meta_d = resolved.get("metadata")
                sub_res = run_sculta_bundle_pipeline(
                    resolved_source_key,
                    pipeline_preset=layer_preset,
                    asset_overrides=None,
                    quality=q_mode,
                    glb_path=glb_p,
                    texture_sheet=tex_p,
                    metadata=meta_d,
                    _external_scale=base_scale * layer_scale,
                    _canonical_dz=canonical_dz,
                    _include_external_layers=False,
                    mirror_x=mirror_x,
                )
                sub_parts: list[BakedPart] = sub_res["baked_parts"]
                if sub_parts:
                    root_sub = sub_parts[0]
                    root_z0 = int(root_sub.z_offset)
                    if is_xy_rot:
                        sub_vol: VoxelVolume = sub_res["volume"]
                        Z_s, D_s, W_s = sub_vol.occ.shape
                        rx0, ry0, rx1, ry1 = root_sub.tight_box_xy
                        occ_r = np.zeros((Z_s, D_s, W_s), dtype=bool)
                        occ_r[root_sub.z_start : root_sub.z_end, ry0:ry1, rx0:rx1] = root_sub.color[..., 3] >= 128
                        if occ_r.any():
                            c_unlit = sub_res["full_maps"].get("color_unlit", sub_res["full_maps"]["color_lit"])
                            base_rgb_r = np.zeros((Z_s, D_s, W_s, 3), dtype=np.float32)
                            base_rgb_r[occ_r] = c_unlit[occ_r, :3].astype(np.float32) / np.float32(255.0)
                            rot_bp, rel_z_off = _rotate_baked_part_xy(
                                root_sub,
                                occ_r,
                                base_rgb_r,
                                sub_res["view_bundle"],
                                layer_preset,
                                motion,
                                eff_frames,
                                canonical_dz,
                                pivot_norm,
                                pivot_z_frac=pivot_z_frac,
                                baked_layer_scale=layer_scale,
                            )
                            templates.append(
                                {
                                    "baked": rot_bp,
                                    "rel_z_offset": rel_z_off,
                                    "base_attach_xy": root_sub.attach_offset_xy,
                                    "grid_wd": (int(W_s), int(D_s)),
                                    "is_xy_rot": True,
                                }
                            )
                        else:
                            templates.append(
                                {
                                    "baked": root_sub,
                                    "rel_z_offset": 0,
                                    "base_attach_xy": root_sub.attach_offset_xy,
                                    "grid_wd": (int(W_s), int(D_s)),
                                    "is_xy_rot": False,
                                }
                            )
                    else:
                        sub_vb_sc = sub_res["view_bundle"]
                        templates.append(
                            {
                                "baked": root_sub,
                                "rel_z_offset": 0,
                                "base_attach_xy": root_sub.attach_offset_xy,
                                "grid_wd": (int(sub_vb_sc.W), int(sub_vb_sc.D)),
                                "is_xy_rot": False,
                            }
                        )

                    for child_sub in sub_parts[1:]:
                        templates.append(
                            {
                                "baked": child_sub,
                                "rel_z_offset": int(child_sub.z_offset) - root_z0,
                                "base_attach_xy": child_sub.attach_offset_xy,
                            }
                        )
            elif eff_source_kind == "vox_3d":
                vox_raw = load_vox_volume(
                    resolved_source_key,
                    target_footprint_px=0,
                    quality="bake",
                    mirror_x=False,
                    max_dim=224,
                )
                orig_W, orig_D, orig_H = vox_raw["orig_size"]
                target_W = max(2, int(round(orig_W * base_scale * layer_scale)))
                target_D = max(2, int(round(orig_D * base_scale * layer_scale)))
                target_H = max(2, int(round(orig_H * base_scale * layer_scale)))
                target_slices = max(2, int(round((target_H * z_scale) / max(1e-4, canonical_dz))))
                max_vox_dim = max(target_W, target_D, target_slices)
                eff_vox_scale = base_scale * layer_scale
                if max_vox_dim > 256:
                    cap_r = 256.0 / float(max_vox_dim)
                    target_W = max(2, int(round(target_W * cap_r)))
                    target_D = max(2, int(round(target_D * cap_r)))
                    target_H = max(2, int(round(target_H * cap_r)))
                    target_slices = max(2, int(round(target_slices * cap_r)))
                    eff_vox_scale *= cap_r

                occ_v, base_rgb_v, em_ov_v = resample_vox_volume(
                    vox_raw["occ"],
                    vox_raw["base_rgb"],
                    vox_raw["emissive_override"],
                    target_slices,
                    target_D,
                    target_W,
                )
                if mirror_x:
                    occ_v = occ_v[:, :, ::-1].copy()
                    base_rgb_v = base_rgb_v[:, :, ::-1, :].copy()
                    if em_ov_v is not None:
                        em_ov_v = em_ov_v[:, :, ::-1].copy()

                vb_l = synthesize_vox_view_bundle(
                    occ_v,
                    base_rgb_v,
                    orig_W=orig_W,
                    orig_D=orig_D,
                    orig_H=orig_H,
                    scale_used=eff_vox_scale,
                )
                normals_l = compute_sdf_normals(
                    occ_v, sigma=float(layer_preset.get("normal_smooth_sigma", 1.3))
                )
                maps_l = _shade_vox_maps(
                    occ_v,
                    base_rgb_v,
                    em_ov_v,
                    vb_l,
                    layer_preset,
                    normals=normals_l,
                )
                trim_empty = bool(layer_preset.get("trim_empty_slices", True))
                bp = _crop_part_to_baked(
                    part_id=layer.id,
                    name=layer.name,
                    motion_type=_motion_type_from_spec(motion),
                    occ_p=occ_v,
                    color_map=maps_l["color_lit"],
                    normal_map=maps_l["normal_rgba"],
                    emissive_map=maps_l["emissive_rgba"],
                    team_map=maps_l["team_rgba"],
                    ao_map=maps_l["ao"],
                    pivot_norm=pivot_norm,
                    W=target_W,
                    D=target_D,
                    trim_empty_slices=trim_empty,
                    parent_id=layer.parent_id or "base_hull",
                    local_anchor_xy=(0.0, 0.0),
                    motion=motion,
                    frame_count=1,
                    slices_per_frame=0,
                    source_kind="vox_3d",
                    baked_layer_scale=layer_scale,
                    pivot_z_frac=pivot_z_frac,
                )
                if is_xy_rot and occ_v.any():
                    bp, rel_z_off = _rotate_baked_part_xy(
                        bp,
                        occ_v,
                        base_rgb_v,
                        vb_l,
                        layer_preset,
                        motion,
                        eff_frames,
                        canonical_dz,
                        pivot_norm,
                        pivot_z_frac=pivot_z_frac,
                        baked_layer_scale=layer_scale,
                    )
                    templates.append(
                        {
                            "baked": bp,
                            "rel_z_offset": rel_z_off,
                            "base_attach_xy": (0.0, 0.0),
                            "grid_wd": (int(target_W), int(target_D)),
                            "is_xy_rot": True,
                        }
                    )
                else:
                    templates.append(
                        {
                            "baked": bp,
                            "rel_z_offset": 0,
                            "base_attach_xy": (0.0, 0.0),
                            "grid_wd": (int(target_W), int(target_D)),
                            "is_xy_rot": False,
                        }
                    )
            else:
                img = _load_source_image(resolved_source_key)
                layer_side_nose = str(layer_preset.get("side_nose", "left")).lower()
                extract_kwargs: dict[str, Any] = {
                    "side_nose": layer_side_nose,
                    "clean_bg": False,
                    "clean_elevation_holes": True,
                    "quality": "bake",
                }
                if "auto_align_fb" in inspect.signature(extract_four_views).parameters:
                    extract_kwargs["auto_align_fb"] = bool(layer_preset.get("auto_align_fb", False))
                vb_raw = extract_four_views(img, **extract_kwargs)

                target_W = max(2, int(round(vb_raw.orig_W * base_scale * layer_scale)))
                target_D = max(2, int(round(vb_raw.orig_D * base_scale * layer_scale)))
                target_H = max(2, int(round(vb_raw.orig_H * base_scale * layer_scale)))
                target_slices = max(2, int(round((target_H * z_scale) / max(1e-4, canonical_dz))))

                layer_preset_bake = copy.deepcopy(layer_preset)
                layer_preset_bake["slice_count"] = target_slices

                vb_l = _resize_view_bundle(vb_raw, target_W, target_D, target_H, base_scale * layer_scale)
                if mirror_x:
                    vb_l = _mirror_view_bundle_x(vb_l)
                vol_l = build_voxel_volume(vb_l, layer_preset_bake)
                maps_l = shade_and_bake_maps(vol_l, layer_preset_bake)
                trim_empty = bool(layer_preset_bake.get("trim_empty_slices", True))

                bp = _crop_part_to_baked(
                    part_id=layer.id,
                    name=layer.name,
                    motion_type=_motion_type_from_spec(motion),
                    occ_p=vol_l.occ,
                    color_map=maps_l["color_lit"],
                    normal_map=maps_l["normal_rgba"],
                    emissive_map=maps_l["emissive_rgba"],
                    team_map=maps_l["team_rgba"],
                    ao_map=maps_l["ao"],
                    pivot_norm=pivot_norm,
                    W=target_W,
                    D=target_D,
                    trim_empty_slices=trim_empty,
                    parent_id=layer.parent_id or "base_hull",
                    local_anchor_xy=(0.0, 0.0),
                    motion=motion,
                    frame_count=1,
                    slices_per_frame=0,
                    source_kind="four_view",
                    baked_layer_scale=layer_scale,
                    pivot_z_frac=pivot_z_frac,
                )
                if is_xy_rot and vol_l.occ.any():
                    base_rgb_l = np.zeros(vol_l.occ.shape + (3,), dtype=np.float32)
                    c_unlit = maps_l.get("color_unlit", maps_l["color_lit"])
                    base_rgb_l[vol_l.occ] = c_unlit[vol_l.occ, :3].astype(np.float32) / np.float32(255.0)
                    bp, rel_z_off = _rotate_baked_part_xy(
                        bp,
                        vol_l.occ,
                        base_rgb_l,
                        vb_l,
                        layer_preset_bake,
                        motion,
                        eff_frames,
                        canonical_dz,
                        pivot_norm,
                        pivot_z_frac=pivot_z_frac,
                        baked_layer_scale=layer_scale,
                    )
                    templates.append(
                        {
                            "baked": bp,
                            "rel_z_offset": rel_z_off,
                            "base_attach_xy": (0.0, 0.0),
                            "grid_wd": (int(target_W), int(target_D)),
                            "is_xy_rot": True,
                        }
                    )
                else:
                    templates.append(
                        {
                            "baked": bp,
                            "rel_z_offset": 0,
                            "base_attach_xy": (0.0, 0.0),
                            "grid_wd": (int(target_W), int(target_D)),
                            "is_xy_rot": False,
                        }
                    )

            with _LAYER_BAKE_CACHE_LOCK:
                _LAYER_BAKE_CACHE[cache_key] = templates
                _LAYER_BAKE_CACHE.move_to_end(cache_key)
                while len(_LAYER_BAKE_CACHE) > _LAYER_BAKE_CACHE_MAX:
                    _LAYER_BAKE_CACHE.popitem(last=False)

        if not templates:
            continue

        out_id = str(layer.id or "layer")
        if out_id == "base_hull":
            out_id = "layer_base_hull"

        root_tpl = templates[0]
        root_bp: BakedPart = root_tpl["baked"]
        base_att = root_tpl["base_attach_xy"]
        attach_offset_xy = (
            round(float(tx * base_scale + base_att[0]), 4),
            round(float(ty * base_scale + base_att[1]), 4),
        )
        local_anchor_xy = _compute_local_anchor_xy(tx, ty, base_scale)
        z_offset = max(0, int(round(tz + float(root_tpl["rel_z_offset"]))))
        parent_id = str(layer.parent_id or "base_hull")
        motion_type = _motion_type_from_spec(motion)

        # Apply user pivot_norm & pivot_z post-cache for Z/static layers (0ms cache hit on pivot adjustment!)
        eff_pivot_xy = root_bp.pivot_xy
        eff_pivot_z_local = root_bp.pivot_z_local
        if not root_tpl.get("is_xy_rot", False):
            grid_wd = root_tpl.get("grid_wd")
            if grid_wd and len(grid_wd) >= 2:
                gw, gd = float(grid_wd[0]), float(grid_wd[1])
                tb = root_bp.tight_box_xy
                eff_pivot_xy = (
                    round(float(pivot_norm[0]) * gw - float(tb[0]), 4),
                    round(float(pivot_norm[1]) * gd - float(tb[1]), 4),
                )
            else:
                sh, sw = root_bp.color.shape[1], root_bp.color.shape[2]
                eff_pivot_xy = (
                    round(float(pivot_norm[0]) * float(sw), 4),
                    round(float(pivot_norm[1]) * float(sh), 4),
                )
            occ_slices = np.where((root_bp.color[..., 3] >= 128).any(axis=(1, 2)))[0]
            if occ_slices.size > 0:
                l_z_lo = int(occ_slices[0])
                l_z_hi = int(occ_slices[-1]) + 1
                eff_pivot_z_local = round(pivot_z_frac * float(l_z_hi - l_z_lo) + float(l_z_lo), 4)
            else:
                eff_pivot_z_local = round(pivot_z_frac * float(root_bp.slices_per_frame), 4)

        inst_root = dataclasses.replace(
            root_bp,
            id=out_id,
            name=str(layer.name or out_id),
            motion_type=motion_type,
            pivot_xy=eff_pivot_xy,
            attach_offset_xy=attach_offset_xy,
            z_offset=z_offset,
            parent_id=parent_id,
            local_anchor_xy=local_anchor_xy,
            motion=motion,
            source_kind=eff_source_kind,
            baked_layer_scale=float(layer_scale),
            pivot_z_local=eff_pivot_z_local,
        )
        inst_root.base_yaw_deg = base_yaw_deg
        inst_root.transform = copy.deepcopy(layer_tf)
        assembled.append(inst_root)

        for sub_tpl in templates[1:]:
            sub_bp: BakedPart = sub_tpl["baked"]
            sub_inst = dataclasses.replace(
                sub_bp,
                id=f"{out_id}__{sub_bp.id}",
                name=f"{layer.name or out_id} · {sub_bp.name}",
                z_offset=max(0, int(round(tz + float(sub_tpl["rel_z_offset"])))),
                parent_id=out_id,
                source_kind=eff_source_kind,
                baked_layer_scale=float(layer_scale),
            )
            sub_inst.base_yaw_deg = 0.0
            assembled.append(sub_inst)

    return assembled


def run_pipeline(
    source_img_or_path: Image.Image | str | Path,
    pipeline_preset: dict[str, Any] | None = None,
    asset_overrides: dict[str, Any] | None = None,
    quality: str = "bake",
    include_maps: dict[str, Any] | None = None,
    resolve_asset_fn: Callable[[LayerSpec], dict[str, Any]] | None = None,
) -> dict[str, Any]:
    """Run the full 4-view -> voxel carve -> PBR bake -> part split -> atlas metrics pipeline.

    Args:
        source_img_or_path: PIL Image or path to a 4-view sprite sheet.
        pipeline_preset: Layer-1 style/geometry/lighting/export preset dictionary.
        asset_overrides: Layer-2 per-asset overrides (`preflight`, `parts`, `masks_b64`).
        quality: `"draft"` (0.5x when orig_W > 112, 1.0x when orig_W <= 112) or `"bake"` (1.0x).
        include_maps: Optional dict toggling exported maps for atlas VRAM estimation.

    Returns:
        Dict with `view_bundle`, `volume`, `full_maps`, `baked_parts`, `atlas_metrics`,
        `timing_ms`, `stage_ms`, `quality_used`, and `scale_used`.
    """
    t0 = time.perf_counter()
    stage_ms: dict[str, float] = {}

    category = (pipeline_preset or {}).get("category", "building") if isinstance(pipeline_preset, dict) else "building"
    eff_preset = get_default_preset(str(category))
    if isinstance(pipeline_preset, dict):
        eff_preset.update(copy.deepcopy(pipeline_preset))

    raw_overrides = asset_overrides if isinstance(asset_overrides, dict) else {}
    overrides = normalize_asset_overrides(raw_overrides)
    pf = overrides["preflight"]

    # Respect preset side_nose unless preflight explicitly overrides it
    pf_raw = raw_overrides.get("preflight") if isinstance(raw_overrides.get("preflight"), dict) else {}
    side_nose = str(pf_raw.get("side_nose", eff_preset.get("side_nose", pf["side_nose"]))).lower()
    clean_bg = bool(pf["clean_bg"])
    clean_elevation_holes = bool(pf["clean_elevation_holes"])
    view_offsets = pf["view_offsets"]
    auto_align_fb = bool(
        pf_raw.get("auto_align_fb", eff_preset.get("auto_align_fb", False))
    )

    # Parse 3D PartRegions cleanly from dicts or PartRegion instances
    raw_parts = raw_overrides.get("parts") if isinstance(raw_overrides.get("parts"), list) else []
    parts: list[PartRegion] = []
    for p in raw_parts:
        if isinstance(p, PartRegion):
            parts.append(part_region_from_dict(p))
        elif isinstance(p, dict):
            parts.append(part_region_from_dict(p))

    # Stage 1: Load & Pre-Flight 4-view extraction
    ts = time.perf_counter()
    img = _load_source_image(source_img_or_path)
    target_fp = _parse_target_footprint_px(eff_preset)
    extract_kwargs: dict[str, Any] = {
        "side_nose": side_nose,
        "view_offsets": view_offsets,
        "clean_bg": clean_bg,
        "clean_elevation_holes": clean_elevation_holes,
        "quality": "bake" if target_fp > 0 else str(quality or "bake"),
    }
    if "auto_align_fb" in inspect.signature(extract_four_views).parameters:
        extract_kwargs["auto_align_fb"] = auto_align_fb
    vb = extract_four_views(img, **extract_kwargs)
    if target_fp > 0:
        tW, tD, tH, eff_scale = _resolve_target_footprint_dims(
            vb.orig_W, vb.orig_D, vb.orig_H, target_fp, str(quality or "bake")
        )
        vb = _resize_view_bundle(vb, tW, tD, tH, scale_used=eff_scale)
    stage_ms["preflight"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # Decode canonical 1.0x brush masks to working view dimensions using NEAREST
    view_shapes = {
        "top": (vb.D, vb.W),
        "side": (vb.H, vb.D),
        "front": (vb.H, vb.W),
        "back": (vb.H, vb.W),
    }
    masks_b64 = overrides["masks_b64"]
    raw_cavity = raw_overrides.get("cavity_masks") or masks_b64.get("cavity")
    raw_emissive = raw_overrides.get("emissive_masks") or masks_b64.get("emissive")
    raw_team = raw_overrides.get("team_masks") or masks_b64.get("team")
    raw_material = raw_overrides.get("material_masks") or masks_b64.get("material")

    cavity_masks = decode_mask_dict(raw_cavity, kind="cavity", view_shapes=view_shapes)
    emissive_masks = decode_mask_dict(raw_emissive, kind="emissive", view_shapes=view_shapes)
    team_masks = decode_mask_dict(raw_team, kind="team", view_shapes=view_shapes)
    material_masks = decode_mask_dict(raw_material, kind="material", view_shapes=view_shapes)

    # Stage 2: 3D visual-hull carving, thin protection, rounding/bevel, cavity, hollowing
    ts = time.perf_counter()
    vol = build_voxel_volume(
        vb,
        eff_preset,
        parts=parts if parts else None,
        cavity_masks=cavity_masks if cavity_masks else None,
    )
    stage_ms["carve"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # Stage 2.5: Canonical sparse Row-RLE voxel slice patch (four_view)
    current_sig = compute_preflight_sig(vb, overrides, eff_preset)
    occ_patched, auto_add_mask, color_ov_mask, color_ov_rgb, patch_status = (
        apply_slice_patches_single(
            vol.occ,
            overrides.get("slice_patches"),
            vb.orig_W,
            vb.orig_D,
            current_sig,
        )
    )
    vol.occ = occ_patched
    vol.thin_mask = vol.thin_mask & vol.occ

    # Stage 3: SDF normals, visibility-aware 4-view color projection, Voxel AO, emissive, team & material masks
    ts = time.perf_counter()
    full_maps = shade_and_bake_maps(
        vol,
        eff_preset,
        user_emissive_masks=emissive_masks if emissive_masks else None,
        user_team_masks=team_masks if team_masks else None,
        auto_add_mask=auto_add_mask if auto_add_mask.any() else None,
        color_override_mask=color_ov_mask if color_ov_mask.any() else None,
        color_override_rgb=color_ov_rgb if color_ov_mask.any() else None,
        user_material_masks=material_masks if material_masks else None,
        canonical_dz=_compute_canonical_dz(vb, eff_preset),
    )
    stage_ms["bake_maps"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # Stage 4: Multi-region part split, contact-footprint-only under-cut inpaint, tight XY crop
    ts = time.perf_counter()
    baked_parts = split_and_inpaint_parts(vol, full_maps, parts, eff_preset)
    stage_ms["split"] = round((time.perf_counter() - ts) * 1000.0, 2)

    base_slice_count = max(1, int(eff_preset.get("slice_count", 36)))
    z_scale = float(eff_preset.get("z_scale", 1.0))
    canonical_dz = _compute_canonical_dz(vb, eff_preset)

    # Stage 4b: Multi-frame X/Y isotropic rotation for cut PartRegions when requested
    ts = time.perf_counter()
    baked_parts, any_xy_rot = _rotate_cut_parts_if_needed(
        baked_parts=baked_parts,
        parts=parts,
        vol=vol,
        full_maps=full_maps,
        vb=vb,
        eff_preset=eff_preset,
        quality=str(quality or "bake"),
        canonical_dz=canonical_dz,
        emissive_masks=emissive_masks if emissive_masks else None,
        team_masks=team_masks if team_masks else None,
    )
    if any_xy_rot:
        stage_ms["rotate_xy"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # Stage 4c: External unified layers (four_view + sculta_3d_glb) with LRU cache
    raw_layers = overrides.get("layers") or []
    if any(bool(l.get("visible", True)) for l in raw_layers if isinstance(l, dict)):
        ts = time.perf_counter()
        base_res_ctx = {
            "view_bundle": vb,
            "scale_used": float(vb.scale_used),
            "quality_used": str(quality or "bake"),
            "canonical_dz": canonical_dz,
        }
        ext_parts = bake_external_layers(
            base_res_ctx,
            raw_layers,
            eff_preset,
            quality=str(quality or "bake"),
            resolve_asset_fn=resolve_asset_fn,
        )
        existing_ids = {p.id for p in baked_parts}
        for ep in ext_parts:
            if ep.id in existing_ids:
                ep.id = f"{ep.id}_{len(existing_ids)}"
            existing_ids.add(ep.id)
            baked_parts.append(ep)
        stage_ms["layers"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # Stage 5: GPU atlas metrics & VRAM estimation
    ts = time.perf_counter()
    atlas_metrics = compute_atlas_metrics(baked_parts, eff_preset, include_maps=include_maps)
    stage_ms["metrics"] = round((time.perf_counter() - ts) * 1000.0, 2)

    total_slices = _compute_total_slices(baked_parts, base_slice_count)
    total_ms = round((time.perf_counter() - t0) * 1000.0, 2)

    return {
        "view_bundle": vb,
        "volume": vol,
        "full_maps": full_maps,
        "baked_parts": baked_parts,
        "atlas_metrics": atlas_metrics,
        "canonical_dz": round(canonical_dz, 6),
        "total_slices": int(total_slices),
        "base_slice_count": int(base_slice_count),
        "base_z_start": 0,
        "preflight_sig": current_sig,
        "patch_status": patch_status,
        "z_scale": float(z_scale),
        "timing_ms": total_ms,
        "stage_ms": stage_ms,
        "quality_used": str(quality or "bake"),
        "scale_used": float(vb.scale_used),
        "source_mode": "four_view",
    }


# ---------------------------------------------------------------------------
# v2.4 Direct Sculta 3D Mesh Voxelization + Silhouette-Locked PBR Pipeline
# ---------------------------------------------------------------------------

_STATIC_HULL_ALIASES = {"base_hull", "hull", "chassis", "body", "base", "fuselage"}


def _clean_part_id(raw: str, fallback: str = "part") -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_\-]+", "_", str(raw or "").strip()).strip("_").lower()
    return cleaned or fallback


def _infer_motion_type(name: str) -> str:
    low = str(name or "").lower()
    if any(k in low for k in ("turret", "gun", "cannon", "barrel", "weapon", "launcher")):
        return "turret"
    if any(k in low for k in ("rotor", "blade", "propeller", "fan")):
        return "rotor"
    if any(k in low for k in ("radar", "dish", "sensor", "scanner", "antenna")):
        return "radar"
    return "static"


def _infer_sculta_category(name: str) -> str:
    low = str(name or "").lower()
    if any(k in low for k in ("heli", "chopper", "gunship")):
        return "aircraft_heli"
    if any(k in low for k in ("jet", "fighter", "bomber", "aircraft", "drone")):
        return "aircraft"
    if any(k in low for k in ("sub", "submarine")):
        return "naval_sub"
    if any(k in low for k in ("ship", "destroyer", "cruiser", "frigate", "boat", "naval")):
        return "naval"
    if any(k in low for k in ("turret", "bunker", "pillbox", "casemate", "sam", "flak", "ciws")):
        return "defense"
    if any(
        k in low
        for k in (
            "ifv",
            "mbt",
            "apc",
            "tank",
            "rover",
            "carrier",
            "harvester",
            "mcr",
            "armor",
            "vehicle",
            "striker",
            "vanguard",
            "centurion",
            "phalanx",
            "helion",
            "riptide",
            "hound",
            "mule",
        )
    ):
        return "armor"
    return "armor"


def _estimate_collar_pivot_norm(occ_part: np.ndarray) -> tuple[float, float]:
    """Estimate normalized (px, py) pivot from the lowest 20% slices of an articulated part."""
    Z, D, W = occ_part.shape
    zs = np.nonzero(occ_part.any(axis=(1, 2)))[0]
    if zs.size == 0:
        return (0.5, 0.5)
    z0 = int(zs[0])
    z_span = max(1, int(zs[-1]) - z0 + 1)
    band_hi = min(Z, z0 + max(1, int(round(z_span * 0.25))))
    collar = occ_part[z0:band_hi].any(axis=0)
    if not collar.any():
        collar = occ_part.any(axis=0)
    ys, xs = np.nonzero(collar)
    cx = (0.5 * (int(xs.min()) + int(xs.max()) + 1)) / float(max(1, W))
    cy = (0.5 * (int(ys.min()) + int(ys.max()) + 1)) / float(max(1, D))
    return (round(float(cx), 5), round(float(cy), 5))


def _load_individual_mask_views(
    bundle_path: Path,
    raw_id: str,
    side_nose: str = "left",
) -> list[np.ndarray] | None:
    """Load masks/<raw_id>_{top,side,front,back}.png if all 4 exist."""
    masks_dir = bundle_path / "masks"
    if not masks_dir.is_dir():
        return None
    paths = [masks_dir / f"{raw_id}_{v}.png" for v in ("top", "side", "front", "back")]
    if not all(p.is_file() for p in paths):
        return None
    views: list[np.ndarray] = []
    for idx, p in enumerate(paths):
        with open_image_safe(p) as im:
            arr = np.asarray(im.convert("RGBA"), dtype=np.uint8)
        # Tight-crop to non-transparent bounding box if needed
        solid = arr[..., 3] >= 128
        if solid.any():
            ys, xs = np.nonzero(solid)
            arr = arr[int(ys.min()) : int(ys.max()) + 1, int(xs.min()) : int(xs.max()) + 1].copy()
            arr[arr[..., 3] < 128] = (0, 0, 0, 0)
            arr[arr[..., 3] >= 128, 3] = 255
        if idx == 1 and str(side_nose).strip().lower() == "right":
            arr = arr[:, ::-1, :].copy()
        views.append(arr)
    return views


def _mirror_view_bundle_x(vb: ViewBundle) -> ViewBundle:
    """Flip TOP (0), FRONT (2), and BACK (3) horizontally (pre-shade X mirror); SIDE (1) is unchanged."""
    views = [
        vb.views[0][:, ::-1, :].copy(),
        vb.views[1].copy(),
        vb.views[2][:, ::-1, :].copy(),
        vb.views[3][:, ::-1, :].copy(),
    ]
    return ViewBundle(
        views=views,
        W=int(vb.W),
        D=int(vb.D),
        H=int(vb.H),
        orig_W=int(vb.orig_W),
        orig_D=int(vb.orig_D),
        orig_H=int(vb.orig_H),
        scale_used=float(vb.scale_used),
        had_bg=bool(vb.had_bg),
        raw_bboxes=list(vb.raw_bboxes),
    )


def _resize_view_bundle(vb: ViewBundle, W: int, D: int, H: int, scale_used: float) -> ViewBundle:
    views = [
        resize_hard_alpha(vb.views[0], D, W),
        resize_hard_alpha(vb.views[1], H, D),
        resize_hard_alpha(vb.views[2], H, W),
        resize_hard_alpha(vb.views[3], H, W),
    ]
    return ViewBundle(
        views=views,
        W=int(W),
        D=int(D),
        H=int(H),
        orig_W=int(vb.orig_W),
        orig_D=int(vb.orig_D),
        orig_H=int(vb.orig_H),
        scale_used=float(scale_used),
        had_bg=bool(vb.had_bg),
        raw_bboxes=list(vb.raw_bboxes),
    )


def run_sculta_bundle_pipeline(
    bundle_dir: str | Path,
    pipeline_preset: dict[str, Any] | None = None,
    asset_overrides: dict[str, Any] | None = None,
    quality: str = "bake",
    include_maps: dict[str, Any] | None = None,
    glb_path: str | Path | None = None,
    texture_sheet: Image.Image | str | Path | None = None,
    metadata: dict[str, Any] | None = None,
    resolve_asset_fn: Callable[[LayerSpec], dict[str, Any]] | None = None,
    _external_scale: float | None = None,
    _canonical_dz: float | None = None,
    _include_external_layers: bool = True,
    mirror_x: bool = False,
    axis_convention_override: Any = None,
) -> dict[str, Any]:
    """Direct 3D GLB/OBJ Mesh Voxelization + Per-Part Visibility-Aware PBR Baking Pipeline (v2.4).

    Eliminates visual-hull barrel-over-hood shelves and under-cut holes by voxelizing each
    named 3D mesh part independently in a shared canonical (Z, D, W) voxel frame, projecting
    its locked 4-view PBR colors with per-part first-hit visibility, baking SDF normals,
    3D Voxel AO, HSV Emissive, and Faction Team Masks, and tightly cropping each BakedPart
    with exact 0.00px canonical pivot error.

    Returns the exact same result dict schema as `run_pipeline(...)` PLUS:
        - `"source_mode": "sculta_3d_glb"`
        - `"mesh_stats": {"triangles": int, "parts": list[str], "voxel_count": int, ...}`
    """
    t0 = time.perf_counter()
    stage_ms: dict[str, float] = {}
    bundle_path = Path(bundle_dir).expanduser().resolve()

    # 1. Load optional part_metadata.json
    meta: dict[str, Any] = {}
    if isinstance(metadata, dict):
        meta = copy.deepcopy(metadata)
    else:
        meta_file = bundle_path / "part_metadata.json"
        if meta_file.is_file():
            try:
                meta = json.loads(meta_file.read_text(encoding="utf-8"))
            except Exception:
                meta = {}

    # Merge effective preset (defaulting to armor/vehicle category unless specified)
    if isinstance(pipeline_preset, dict) and pipeline_preset.get("category"):
        category = str(pipeline_preset["category"])
    elif meta.get("category"):
        category = str(meta["category"])
    else:
        category = _infer_sculta_category(str(meta.get("asset_id") or bundle_path.name))

    eff_preset = get_default_preset(category)
    if isinstance(pipeline_preset, dict):
        eff_preset.update(copy.deepcopy(pipeline_preset))

    raw_overrides = asset_overrides if isinstance(asset_overrides, dict) else {}
    overrides = normalize_asset_overrides(raw_overrides)
    pf_raw = raw_overrides.get("preflight") if isinstance(raw_overrides.get("preflight"), dict) else {}
    side_nose = str(pf_raw.get("side_nose", eff_preset.get("side_nose", "left"))).lower()
    symmetry = bool(eff_preset.get("symmetry", True))
    trim_empty = bool(eff_preset.get("trim_empty_slices", True))
    sigma = float(eff_preset.get("normal_smooth_sigma", 1.3))

    # 2. Load 3D mesh parts from GLB / OBJ
    ts = time.perf_counter()
    meta_parts_raw = meta.get("parts") if isinstance(meta.get("parts"), list) else []
    target_names: list[str] = []
    for mp in meta_parts_raw:
        if isinstance(mp, dict):
            for key in ("node_name", "id"):
                val = str(mp.get(key) or "").strip()
                if val and val not in target_names:
                    target_names.append(val)

    mesh_src = Path(glb_path).expanduser().resolve() if glb_path else bundle_path
    raw_mesh_parts, mesh_base_colors = load_mesh_parts(
        mesh_src,
        target_part_names=target_names if target_names else None,
    )
    if not raw_mesh_parts:
        raise ValueError(f"No valid 3D triangle meshes found in {mesh_src}")

    # Match metadata parts to loaded mesh parts
    mesh_key_lut = {k.lower(): k for k in raw_mesh_parts.keys()}
    matched_mesh_keys: set[str] = set()
    ordered_specs: list[dict[str, Any]] = []

    def _find_mesh_key(cand_names: list[str]) -> str | None:
        for cn in cand_names:
            low = cn.lower()
            if low in mesh_key_lut and mesh_key_lut[low] not in matched_mesh_keys:
                return mesh_key_lut[low]
        for cn in cand_names:
            low = cn.lower()
            for mk_low, mk in mesh_key_lut.items():
                if mk not in matched_mesh_keys and (low in mk_low or mk_low in low):
                    return mk
        return None

    for idx, mp in enumerate(meta_parts_raw):
        if not isinstance(mp, dict):
            continue
        raw_id = str(mp.get("id") or mp.get("node_name") or f"part_{idx}").strip()
        node_name = str(mp.get("node_name") or raw_id).strip()
        mk = _find_mesh_key([node_name, raw_id])
        if mk is None:
            continue
        matched_mesh_keys.add(mk)
        ordered_specs.append(
            {
                "raw_id": raw_id,
                "mesh_key": mk,
                "node_name": node_name,
                "name": str(mp.get("name") or raw_id.replace("_", " ").title()),
                "motion_type": str(mp.get("motion_type") or _infer_motion_type(raw_id)).lower(),
                "pivot_norm": mp.get("pivot_norm"),
                "world_bounds": mp.get("world_bounds"),
                "meta_index": idx,
            }
        )

    # Append any remaining GLB parts not explicitly listed in metadata
    for mk in raw_mesh_parts.keys():
        if mk in matched_mesh_keys:
            continue
        raw_id = _clean_part_id(mk, fallback="part")
        ordered_specs.append(
            {
                "raw_id": raw_id,
                "mesh_key": mk,
                "node_name": mk,
                "name": mk.replace("_", " ").title(),
                "motion_type": _infer_motion_type(mk),
                "pivot_norm": None,
                "world_bounds": None,
                "meta_index": len(ordered_specs),
            }
        )

    # Identify primary static hull part -> emit as id="base_hull" for viewer3d.js Hide Upper Parts compatibility
    primary_idx = 0
    for i, sp in enumerate(ordered_specs):
        if sp["raw_id"].lower() in _STATIC_HULL_ALIASES or sp["mesh_key"].lower() in _STATIC_HULL_ALIASES:
            primary_idx = i
            break
    else:
        for i, sp in enumerate(ordered_specs):
            if sp["motion_type"] == "static":
                primary_idx = i
                break

    if primary_idx != 0:
        primary = ordered_specs.pop(primary_idx)
        ordered_specs.insert(0, primary)

    used_ids: set[str] = set()
    for i, sp in enumerate(ordered_specs):
        if i == 0:
            sp["emit_id"] = "base_hull"
            if sp["raw_id"].lower() in _STATIC_HULL_ALIASES:
                sp["name"] = "Base Hull"
            sp["motion_type"] = "static"
        else:
            cand = _clean_part_id(sp["raw_id"], fallback=f"part_{i}")
            if cand == "base_hull" or cand in used_ids:
                cand = f"{cand}_{i}"
            sp["emit_id"] = cand
        used_ids.add(sp["emit_id"])

    stage_ms["load_mesh"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # 3. Discover & extract per-part and/or combined 4-view texture sheets
    ts = time.perf_counter()
    part_views_map: dict[str, tuple[list[np.ndarray], bool]] = {}  # emit_id -> (views4, is_per_part)
    combined_vb: ViewBundle | None = None
    combined_is_hd = False

    if texture_sheet is not None:
        rows = extract_rows_of_four_views(texture_sheet, side_nose=side_nose, clean_bg=False)
        native_max_xy = max(int(meta.get("W", 0) or 0), int(meta.get("D", 0) or 0))
        if len(rows) >= len(ordered_specs) and len(ordered_specs) > 1:
            max_row_dim = 0
            for sp, row_views in zip(ordered_specs, rows):
                part_views_map[sp["emit_id"]] = (row_views, True)
                for rv in row_views:
                    max_row_dim = max(max_row_dim, int(rv.shape[0]), int(rv.shape[1]))
            combined_is_hd = (native_max_xy <= 0) or (max_row_dim > int(round(native_max_xy * 1.25)))
        elif rows:
            try:
                combined_vb = extract_four_views(
                    _load_source_image(texture_sheet),
                    side_nose=side_nose,
                    clean_bg=False,
                    clean_elevation_holes=True,
                    quality="bake",
                )
            except Exception:
                r0 = rows[0]
                t_d, t_w = r0[0].shape[:2]
                s_h = r0[1].shape[0]
                combined_vb = ViewBundle(
                    views=[
                        resize_hard_alpha(r0[0], t_d, t_w),
                        resize_hard_alpha(r0[1], s_h, t_d),
                        resize_hard_alpha(r0[2], s_h, t_w),
                        resize_hard_alpha(r0[3], s_h, t_w),
                    ],
                    W=t_w,
                    D=t_d,
                    H=s_h,
                    orig_W=t_w,
                    orig_D=t_d,
                    orig_H=s_h,
                    scale_used=1.0,
                    had_bg=False,
                    raw_bboxes=[(0, 0, t_w, t_d)] * 4,
                )
            comb_max_xy = max(int(combined_vb.orig_W), int(combined_vb.orig_D))
            combined_is_hd = (native_max_xy <= 0) or (comb_max_xy > int(round(native_max_xy * 1.25)))
    elif bundle_path.is_dir():
        # Check for combined sheet (useful for canonical dimensions, auto-axis, and fallback)
        for comb_name, is_hd in (
            ("views_hd.png", True),
            ("views.png", False),
            ("stencil_combined.png", True),
        ):
            cand = bundle_path / comb_name
            if cand.is_file():
                try:
                    combined_vb = extract_four_views(
                        cand,
                        side_nose=side_nose,
                        clean_bg=False,
                        clean_elevation_holes=True,
                        quality="bake",
                    )
                    combined_is_hd = is_hd
                    break
                except Exception:
                    continue

        # Check for per-part locked 4-view sheets (priority: *_views_hd.png -> *_views.png -> masks/)
        any_hd_part = False
        for sp in ordered_specs:
            rid = sp["raw_id"]
            eid = sp["emit_id"]
            found_views: list[np.ndarray] | None = None
            for cand_name, is_hd in (
                (f"{rid}_views_hd.png", True),
                (f"{rid}_views.png", False),
                (f"{eid}_views_hd.png", True),
                (f"{eid}_views.png", False),
            ):
                p_img = bundle_path / cand_name
                if p_img.is_file():
                    try:
                        p_vb = extract_four_views(
                            p_img,
                            side_nose=side_nose,
                            clean_bg=False,
                            clean_elevation_holes=True,
                            quality="bake",
                        )
                        found_views = list(p_vb.views)
                        if is_hd:
                            any_hd_part = True
                        break
                    except Exception:
                        continue

            if found_views is None:
                found_views = _load_individual_mask_views(bundle_path, rid, side_nose=side_nose)
                if found_views is not None:
                    any_hd_part = True

            if found_views is not None:
                part_views_map[eid] = (found_views, True)

        # Fallback: 2-row locked or stencil sheet if per-part sheets are missing
        if len(part_views_map) < len(ordered_specs) and len(ordered_specs) > 1:
            for two_row_name in ("locked_2row.png", "stencil_2row.png"):
                tr_path = bundle_path / two_row_name
                if tr_path.is_file():
                    try:
                        rows = extract_rows_of_four_views(tr_path, side_nose=side_nose, clean_bg=False)
                        if len(rows) >= len(ordered_specs):
                            for sp, row_views in zip(ordered_specs, rows):
                                if sp["emit_id"] not in part_views_map:
                                    part_views_map[sp["emit_id"]] = (row_views, True)
                            any_hd_part = True
                            break
                    except Exception:
                        continue
        if any_hd_part:
            combined_is_hd = True

    stage_ms["load_views"] = round((time.perf_counter() - ts) * 1000.0, 2)

    # 4. Axis Convention & Shared Scene World Bounding Box in Studio (X=right, Y=front, Z=up)
    ts = time.perf_counter()
    meta_dims: tuple[int, int, int] | None = None
    if all(k in meta for k in ("W", "D", "H")):
        meta_dims = (int(meta["W"]), int(meta["D"]), int(meta["H"]))

    raw_axis_conv = (
        axis_convention_override
        if axis_convention_override is not None
        else meta.get("axis_convention")
    )
    if raw_axis_conv is not None and str(raw_axis_conv).strip().lower() != "auto":
        axis_mat = parse_axis_convention(raw_axis_conv)
    else:
        axis_mat, _ = auto_detect_axis_convention(
            raw_mesh_parts,
            target_views=combined_vb.views if combined_vb is not None else None,
            target_dims=meta_dims,
        )

    studio_meshes: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    all_studio_v: list[np.ndarray] = []
    total_triangles = 0
    for sp in ordered_specs:
        v_raw, f_raw = raw_mesh_parts[sp["mesh_key"]]
        v_st = apply_axis_matrix(v_raw, axis_mat)
        studio_meshes[sp["emit_id"]] = (v_st, f_raw)
        all_studio_v.append(v_st)
        total_triangles += int(f_raw.shape[0])

    concat_v = np.concatenate(all_studio_v, axis=0)
    actual_min = concat_v.min(axis=0).astype(np.float64)
    actual_max = concat_v.max(axis=0).astype(np.float64)

    # Honor explicit scene world_bounds from metadata when consistent with mesh vertices
    scene_min = actual_min
    scene_max = actual_max
    wb_meta = meta.get("world_bounds")
    if isinstance(wb_meta, dict) and "min" in wb_meta and "max" in wb_meta:
        try:
            m_lo = np.asarray(wb_meta["min"], dtype=np.float64)
            m_hi = np.asarray(wb_meta["max"], dtype=np.float64)
            if m_lo.shape == (3,) and m_hi.shape == (3,):
                t_lo, t_hi = transform_bounds(m_lo, m_hi, axis_mat)
                err_t = float(np.abs(t_lo - actual_min).sum() + np.abs(t_hi - actual_max).sum())
                err_r = float(np.abs(m_lo - actual_min).sum() + np.abs(m_hi - actual_max).sum())
                diag = float(np.linalg.norm(actual_max - actual_min)) + 1e-6
                if min(err_t, err_r) <= 0.25 * diag:
                    if err_t <= err_r:
                        scene_min = np.minimum(t_lo, actual_min)
                        scene_max = np.maximum(t_hi, actual_max)
                    else:
                        scene_min = np.minimum(m_lo, actual_min)
                        scene_max = np.maximum(m_hi, actual_max)
        except Exception:
            pass

    scene_span = np.maximum(scene_max - scene_min, 1e-6)

    # 5. Determine Canonical (orig_W, orig_D, orig_H) and Working (W, D, H, Z)
    if meta_dims is not None:
        hd_scale = float(meta.get("hd_scale", 1.0)) if combined_is_hd else 1.0
        hd_scale = max(1.0, min(4.0, hd_scale))
        orig_W = max(4, int(round(meta_dims[0] * hd_scale)))
        orig_D = max(4, int(round(meta_dims[1] * hd_scale)))
        orig_H = max(4, int(round(meta_dims[2] * hd_scale)))
        # Keep working canonical size within snappy interactive bounds
        max_xy = max(orig_W, orig_D)
        if max_xy > 192:
            shrink = 192.0 / float(max_xy)
            orig_W = max(4, int(round(orig_W * shrink)))
            orig_D = max(4, int(round(orig_D * shrink)))
            orig_H = max(4, int(round(orig_H * shrink)))
    elif combined_vb is not None:
        orig_W = int(combined_vb.orig_W)
        orig_D = int(combined_vb.orig_D)
        orig_H = int(combined_vb.orig_H)
        max_xy = max(orig_W, orig_D)
        if max_xy > 192:
            shrink = 192.0 / float(max_xy)
            orig_W = max(4, int(round(orig_W * shrink)))
            orig_D = max(4, int(round(orig_D * shrink)))
            orig_H = max(4, int(round(orig_H * shrink)))
    else:
        max_span_xy = max(float(scene_span[0]), float(scene_span[1]), 1e-6)
        base_target = 96.0
        orig_W = max(8, int(round(scene_span[0] / max_span_xy * base_target)))
        orig_D = max(8, int(round(scene_span[1] / max_span_xy * base_target)))
        orig_H = max(8, int(round(scene_span[2] / max_span_xy * base_target)))

    q_mode = str(quality or "bake").strip().lower()
    target_fp = _parse_target_footprint_px(eff_preset)
    if _external_scale is not None:
        scale_used = max(0.05, float(_external_scale))
        W = max(2, int(round(orig_W * scale_used)))
        D = max(2, int(round(orig_D * scale_used)))
        H = max(2, int(round(orig_H * scale_used)))
    elif target_fp > 0:
        W, D, H, scale_used = _resolve_target_footprint_dims(
            orig_W, orig_D, orig_H, target_fp, q_mode
        )
    elif q_mode == "draft" and orig_W > 112:
        scale_used = 0.5
        W = max(2, int(round(orig_W * 0.5)))
        D = max(2, int(round(orig_D * 0.5)))
        H = max(2, int(round(orig_H * 0.5)))
    else:
        scale_used = 1.0
        W, D, H = orig_W, orig_D, orig_H

    if _canonical_dz is not None and float(_canonical_dz) > 0.0:
        z_sc = float(eff_preset.get("z_scale", 1.0))
        Z = max(2, int(round((float(H) * z_sc) / max(1e-4, float(_canonical_dz)))))
    else:
        Z = max(2, int(eff_preset.get("slice_count", 36)))

    # Prepare working scene ViewBundle (used for optional brush overrides & export metadata)
    if combined_vb is not None:
        scene_vb = _resize_view_bundle(combined_vb, W, D, H, scale_used)
        scene_vb.orig_W = int(orig_W)
        scene_vb.orig_D = int(orig_D)
        scene_vb.orig_H = int(orig_H)
        if mirror_x:
            scene_vb = _mirror_view_bundle_x(scene_vb)
    else:
        scene_vb = ViewBundle(
            views=[
                np.zeros((D, W, 4), dtype=np.uint8),
                np.zeros((H, D, 4), dtype=np.uint8),
                np.zeros((H, W, 4), dtype=np.uint8),
                np.zeros((H, W, 4), dtype=np.uint8),
            ],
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

    view_shapes = {
        "top": (D, W),
        "side": (H, D),
        "front": (H, W),
        "back": (H, W),
    }
    masks_b64 = overrides["masks_b64"]
    raw_emissive = raw_overrides.get("emissive_masks") or masks_b64.get("emissive")
    raw_team = raw_overrides.get("team_masks") or masks_b64.get("team")
    emissive_masks = decode_mask_dict(raw_emissive, kind="emissive", view_shapes=view_shapes)
    team_masks = decode_mask_dict(raw_team, kind="team", view_shapes=view_shapes)

    # 6. Two-Phase Per-Part 3D Mesh Voxelization -> Stage 2.5 slice_patches -> Shading & Crop
    full_occ = np.zeros((Z, D, W), dtype=bool)
    full_color_lit = np.zeros((Z, D, W, 4), dtype=np.uint8)
    full_color_unlit = np.zeros((Z, D, W, 4), dtype=np.uint8)
    full_normal_rgba = np.zeros((Z, D, W, 4), dtype=np.uint8)
    full_emissive_rgba = np.zeros((Z, D, W, 4), dtype=np.uint8)
    full_team_rgba = np.zeros((Z, D, W, 4), dtype=np.uint8)
    full_ao = np.ones((Z, D, W), dtype=np.float32)
    full_normals = np.zeros((Z, D, W, 3), dtype=np.float32)
    full_normals[..., 2] = 1.0
    full_emissive_mask = np.zeros((Z, D, W), dtype=np.float32)
    full_team_mask = np.zeros((Z, D, W), dtype=np.float32)

    baked_parts: list[BakedPart] = []
    part_details: list[dict[str, Any]] = []
    total_voxels = 0

    t_vox_total = 0.0
    t_bake_total = 0.0

    # Phase 1: Voxelize + mirror_x + initial view color projection for ALL parts
    part_order: list[str] = []
    part_occ_map: dict[str, np.ndarray] = {}
    part_pre_occ_map: dict[str, np.ndarray] = {}
    part_rgb_map: dict[str, np.ndarray] = {}
    part_meta_map: dict[str, dict[str, Any]] = {}

    for sp in ordered_specs:
        eid = sp["emit_id"]
        mk = sp["mesh_key"]
        v_st, f_raw = studio_meshes[eid]

        tv0 = time.perf_counter()
        occ_p = voxelize_mesh_to_grid(
            v_st,
            f_raw,
            world_min=scene_min,
            world_max=scene_max,
            grid_shape=(Z, D, W),
            axis_convention=None,
        )
        t_vox_total += (time.perf_counter() - tv0) * 1000.0

        tb0 = time.perf_counter()
        normals_p_pre = compute_sdf_normals(occ_p, sigma=sigma)
        def_rgb = mesh_base_colors.get(mk, (0.34, 0.42, 0.50))

        # Select per-part views if available, else fall back to combined scene views
        pv_entry = part_views_map.get(eid)
        if pv_entry is not None:
            p_views, is_per_part = pv_entry
        elif combined_vb is not None:
            p_views, is_per_part = list(scene_vb.views), False
        else:
            p_views, is_per_part = None, False

        if p_views is not None:
            if is_per_part:
                p_min = v_st.min(axis=0).astype(np.float64)
                p_max = v_st.max(axis=0).astype(np.float64)
                bx0 = float((p_min[0] - scene_min[0]) / scene_span[0] * float(W))
                bx1 = float((p_max[0] - scene_min[0]) / scene_span[0] * float(W))
                by0 = float((p_min[1] - scene_min[1]) / scene_span[1] * float(D))
                by1 = float((p_max[1] - scene_min[1]) / scene_span[1] * float(D))
                bz0 = float((p_min[2] - scene_min[2]) / scene_span[2] * float(Z))
                bz1 = float((p_max[2] - scene_min[2]) / scene_span[2] * float(Z))
                part_vbounds = ((bx0, bx1), (by0, by1), (bz0, bz1))
            else:
                part_vbounds = None

            _, base_rgb_p = project_views_onto_part_voxels(
                occ_p,
                p_views,
                normals=normals_p_pre,
                part_voxel_bounds=part_vbounds,
                symmetry=symmetry,
                visibility_tol=2,
                normal_smooth_sigma=sigma,
                default_rgb=def_rgb,
            )
        else:
            base_rgb_p = np.zeros((Z, D, W, 3), dtype=np.float32)
            base_rgb_p[occ_p] = np.asarray(def_rgb, dtype=np.float32)

        if mirror_x:
            occ_p, base_rgb_p = mirror_voxel_grid_x(occ_p, base_rgb_p)

        part_order.append(eid)
        part_occ_map[eid] = occ_p
        part_pre_occ_map[eid] = occ_p.copy()
        part_rgb_map[eid] = base_rgb_p
        part_meta_map[eid] = {
            "sp": sp,
            "f_raw": f_raw,
            "def_rgb": def_rgb,
            "is_per_part": is_per_part,
        }
        t_bake_total += (time.perf_counter() - tb0) * 1000.0

    # Stage 2.5: Apply canonical sparse Row-RLE slice patches (erase ALL, add strictly ONE owner)
    current_sig = compute_preflight_sig(scene_vb, overrides, eff_preset)
    patched_occ_by, auto_add_by, col_mask_by, col_rgb_by, patch_status = (
        apply_slice_patches_multipart(
            part_occ_map,
            part_order,
            overrides.get("slice_patches"),
            orig_W,
            orig_D,
            current_sig,
        )
    )

    # Combined pre-patch seed RGB fallback for detached auto-added voxels on empty parts
    scene_seed_rgb: np.ndarray | None = None
    scene_seed_mask: np.ndarray | None = None
    if patch_status.get("state") == "match":
        any_auto = any(auto_add_by[pid].any() for pid in part_order)
        if any_auto:
            scene_seed_rgb = np.zeros((Z, D, W, 3), dtype=np.float32)
            scene_seed_mask = np.zeros((Z, D, W), dtype=bool)
            for pid in part_order:
                valid_p = part_pre_occ_map[pid] & patched_occ_by[pid]
                if valid_p.any():
                    scene_seed_rgb[valid_p] = part_rgb_map[pid][valid_p]
                    scene_seed_mask |= valid_p

    # Phase 2: Recompute SDF normals on patched geometry, diffuse/override RGB, shade & crop
    for eid in part_order:
        tb0 = time.perf_counter()
        meta = part_meta_map[eid]
        sp = meta["sp"]
        f_raw = meta["f_raw"]
        def_rgb = meta["def_rgb"]
        is_per_part = meta["is_per_part"]

        occ_p = patched_occ_by[eid]
        pre_occ_p = part_pre_occ_map[eid]
        base_rgb_p = part_rgb_map[eid]
        base_rgb_p[~occ_p] = 0.0

        if patch_status.get("state") == "match":
            auto_p = auto_add_by[eid] & occ_p
            if auto_p.any():
                seed_p = pre_occ_p & occ_p & (~col_mask_by[eid])
                if seed_p.any():
                    base_rgb_p = diffuse_nearest_occupied_rgb(
                        seed_p, base_rgb_p, auto_p, max_iters=16, fallback_rgb=def_rgb
                    )
                elif scene_seed_mask is not None and scene_seed_rgb is not None and scene_seed_mask.any():
                    merged_rgb = base_rgb_p.copy()
                    merged_rgb[scene_seed_mask] = scene_seed_rgb[scene_seed_mask]
                    base_rgb_p = diffuse_nearest_occupied_rgb(
                        scene_seed_mask, merged_rgb, auto_p, max_iters=16, fallback_rgb=def_rgb
                    )
                else:
                    base_rgb_p[auto_p] = np.asarray(def_rgb, dtype=np.float32)

            col_p = col_mask_by[eid] & occ_p
            if col_p.any():
                base_rgb_p[col_p] = np.clip(col_rgb_by[eid][col_p], 0.0, 1.0)

        normals_p = compute_sdf_normals(occ_p, sigma=sigma)

        maps_p = shade_part_voxels(
            occ_p,
            base_rgb_p,
            scene_vb,
            eff_preset,
            normals=normals_p,
            user_emissive_masks=emissive_masks if emissive_masks else None,
            user_team_masks=team_masks if team_masks else None,
        )

        # Exact canonical pivot_norm from part_metadata.json (0.00px pivot error)
        raw_piv = sp.get("pivot_norm")
        if isinstance(raw_piv, (list, tuple)) and len(raw_piv) >= 2:
            px_n = float(raw_piv[0])
            pivot_norm = (1.0 - px_n if mirror_x else px_n, float(raw_piv[1]))
        elif eid == "base_hull" or sp["motion_type"] == "static":
            pivot_norm = (0.5, 0.5)
        else:
            pivot_norm = _estimate_collar_pivot_norm(occ_p)

        baked_p = _crop_part_to_baked(
            part_id=eid,
            name=str(sp["name"]),
            motion_type=str(sp["motion_type"]),
            occ_p=occ_p,
            color_map=maps_p["color_lit"],
            normal_map=maps_p["normal_rgba"],
            emissive_map=maps_p["emissive_rgba"],
            team_map=maps_p["team_rgba"],
            ao_map=maps_p["ao"],
            pivot_norm=pivot_norm,
            W=W,
            D=D,
            trim_empty_slices=trim_empty,
            parent_id=None if eid == "base_hull" else "base_hull",
            local_anchor_xy=(0.0, 0.0),
            motion=motion_spec_from_dict(None, legacy_motion_type=str(sp["motion_type"])),
            frame_count=1,
            slices_per_frame=0,
            source_kind="sculta_3d_glb",
        )
        baked_parts.append(baked_p)

        # Composite into combined scene volume & full_maps
        vox_cnt = int(occ_p.sum())
        total_voxels += vox_cnt
        if vox_cnt > 0:
            full_occ |= occ_p
            full_color_lit[occ_p] = maps_p["color_lit"][occ_p]
            full_color_unlit[occ_p] = maps_p["color_unlit"][occ_p]
            full_normal_rgba[occ_p] = maps_p["normal_rgba"][occ_p]
            full_emissive_rgba[occ_p] = maps_p["emissive_rgba"][occ_p]
            full_team_rgba[occ_p] = maps_p["team_rgba"][occ_p]
            full_ao[occ_p] = maps_p["ao"][occ_p]
            full_normals[occ_p] = maps_p["normals"][occ_p]
            full_emissive_mask[occ_p] = maps_p["emissive_mask"][occ_p]
            full_team_mask[occ_p] = maps_p["team_mask"][occ_p]

        part_details.append(
            {
                "id": eid,
                "raw_id": sp["raw_id"],
                "node_name": sp["node_name"],
                "motion_type": sp["motion_type"],
                "triangles": int(f_raw.shape[0]),
                "voxels": vox_cnt,
                "pivot_norm": [round(pivot_norm[0], 5), round(pivot_norm[1], 5)],
                "used_per_part_views": bool(is_per_part),
            }
        )
        t_bake_total += (time.perf_counter() - tb0) * 1000.0

    stage_ms["voxelize_3d"] = round(t_vox_total, 2)
    stage_ms["bake_maps"] = round(t_bake_total, 2)

    if combined_vb is None:
        scene_vb = synthesize_orthographic_view_bundle(
            full_occ,
            full_color_lit,
            orig_W=orig_W,
            orig_D=orig_D,
            orig_H=orig_H,
            scale_used=scale_used,
        )

    thin_mask = compute_thin_protection_mask(full_occ, thin_protect_px=int(eff_preset.get("thin_protect_px", 3))) & full_occ
    full_vol = VoxelVolume(
        occ=full_occ,
        thin_mask=thin_mask,
        view_bundle=scene_vb,
        z_height_px=int(H),
    )
    full_maps = {
        "color_lit": full_color_lit,
        "color_unlit": full_color_unlit,
        "normal_rgba": full_normal_rgba,
        "emissive_rgba": full_emissive_rgba,
        "team_rgba": full_team_rgba,
        "ao": full_ao,
        "normals": full_normals,
        "emissive_mask": full_emissive_mask,
        "team_mask": full_team_mask,
    }

    z_scale = float(eff_preset.get("z_scale", 1.0))
    base_slice_count = int(Z)
    canonical_dz = float(scene_vb.H * z_scale) / float(max(1, base_slice_count))

    if _include_external_layers:
        raw_layers = overrides.get("layers") or []
        if any(bool(l.get("visible", True)) for l in raw_layers if isinstance(l, dict)):
            ts_layers = time.perf_counter()
            base_res_ctx = {
                "view_bundle": scene_vb,
                "scale_used": float(scale_used),
                "quality_used": q_mode,
                "canonical_dz": canonical_dz,
            }
            ext_parts = bake_external_layers(
                base_res_ctx,
                raw_layers,
                eff_preset,
                quality=q_mode,
                resolve_asset_fn=resolve_asset_fn,
            )
            existing_ids = {p.id for p in baked_parts}
            for ep in ext_parts:
                if ep.id in existing_ids:
                    ep.id = f"{ep.id}_{len(existing_ids)}"
                existing_ids.add(ep.id)
                baked_parts.append(ep)
            stage_ms["layers"] = round((time.perf_counter() - ts_layers) * 1000.0, 2)

    ts = time.perf_counter()
    atlas_metrics = compute_atlas_metrics(baked_parts, eff_preset, include_maps=include_maps)
    stage_ms["metrics"] = round((time.perf_counter() - ts) * 1000.0, 2)

    total_slices = _compute_total_slices(baked_parts, base_slice_count)
    total_ms = round((time.perf_counter() - t0) * 1000.0, 2)

    return {
        "view_bundle": scene_vb,
        "volume": full_vol,
        "full_maps": full_maps,
        "baked_parts": baked_parts,
        "atlas_metrics": atlas_metrics,
        "canonical_dz": round(canonical_dz, 6),
        "total_slices": int(total_slices),
        "base_slice_count": int(base_slice_count),
        "base_z_start": 0,
        "preflight_sig": current_sig,
        "patch_status": patch_status,
        "z_scale": float(z_scale),
        "timing_ms": total_ms,
        "stage_ms": stage_ms,
        "quality_used": q_mode,
        "scale_used": float(scale_used),
        "source_mode": "sculta_3d_glb",
        "mesh_stats": {
            "triangles": int(total_triangles),
            "parts": [p.id for p in baked_parts],
            "voxel_count": int(total_voxels),
            "part_details": part_details,
        },
    }


def _shade_vox_maps(
    occ: np.ndarray,
    base_rgb: np.ndarray,
    emissive_override: np.ndarray | None,
    scene_vb: ViewBundle,
    eff_preset: dict[str, Any],
    normals: np.ndarray | None = None,
    user_emissive_masks: dict[str, Any] | None = None,
    user_team_masks: dict[str, Any] | None = None,
) -> dict[str, np.ndarray]:
    """Shade a voxel grid via `shade_part_voxels` and merge MATL `emissive_override` with user masks & Oklab Palette Lock."""
    maps = shade_part_voxels(
        occ,
        base_rgb,
        scene_vb,
        eff_preset,
        normals=normals,
        user_emissive_masks=user_emissive_masks,
        user_team_masks=user_team_masks,
    )
    if emissive_override is None or not np.any(emissive_override > 0.0):
        return _attach_path_b_maps(maps, occ, eff_preset)

    zz, yy, xx = np.nonzero(occ)
    if zz.size == 0:
        return _attach_path_b_maps(maps, occ, eff_preset)

    old_em_1d = maps["emissive_mask"][zz, yy, xx]
    ov_1d = np.clip(emissive_override[zz, yy, xx].astype(np.float32, copy=False), 0.0, 1.0)
    eff_em_1d = np.maximum(old_em_1d, ov_1d)
    if user_emissive_masks:
        symmetry = bool(eff_preset.get("symmetry", False))
        eff_em_1d = _apply_2d_brush_overrides_1d(
            eff_em_1d, zz, yy, xx, occ, scene_vb, user_emissive_masks, "emissive", symmetry
        )
        eff_em_1d = np.clip(eff_em_1d, 0.0, 1.0)

    changed = np.abs(eff_em_1d - old_em_1d) > 1e-5
    if not np.any(changed):
        return _attach_path_b_maps(maps, occ, eff_preset)

    cz, cy, cx = zz[changed], yy[changed], xx[changed]
    em_c = eff_em_1d[changed]
    b_c = base_rgb[cz, cy, cx].astype(np.float32, copy=False)
    n_c = maps["normals"][cz, cy, cx]
    ao_c = maps["ao"][cz, cy, cx]
    tm_c = maps["team_mask"][cz, cy, cx]

    ao_strength = float(eff_preset.get("ao_strength", 0.45))
    light_strength = float(eff_preset.get("light_strength", 0.30))
    light_azimuth = float(eff_preset.get("light_azimuth", 315.0))
    light_elevation = float(eff_preset.get("light_elevation", 52.0))
    rim_strength = float(eff_preset.get("rim_strength", 0.12))

    az = np.deg2rad(light_azimuth)
    el = np.deg2rad(light_elevation)
    lx = float(np.cos(el) * np.cos(az))
    ly = float(np.cos(el) * np.sin(az))
    lz = float(np.sin(el))

    nx, ny, nz = n_c[:, 0], n_c[:, 1], n_c[:, 2]
    ndotl = np.clip(nx * lx + ny * ly + nz * lz, 0.0, 1.0)
    lit_factor = (1.0 - light_strength) + light_strength * (0.48 + 0.78 * ndotl)

    ndotv = np.abs(ny * 0.55 + nz * 0.83516465)
    rim = ((1.0 - np.clip(ndotv, 0.0, 1.0)) ** 2.5) * np.clip(nz * 0.5 + 0.5, 0.2, 1.0)
    rim_add = rim_strength * rim * 0.30

    non_em = 1.0 - em_c
    eff_ao = 1.0 - non_em * ao_strength * (1.0 - ao_c)
    eff_lit = 1.0 + non_em * (lit_factor - 1.0)
    shade_mul = eff_lit * eff_ao

    lit_pts = np.clip(b_c * shade_mul[:, None] + (non_em * rim_add)[:, None], 0.0, 1.0)
    lit_u8 = np.clip(np.round(lit_pts * 255.0), 0.0, 255.0).astype(np.uint8)
    unlit_u8 = np.clip(np.round(b_c * 255.0), 0.0, 255.0).astype(np.uint8)

    palette_colors = resolve_active_palette_colors(eff_preset)
    if palette_colors:
        lit_u8 = snap_rgb_pts_oklab(lit_u8, palette_colors, em_pts=em_c, tm_pts=tm_c)
        unlit_u8 = snap_rgb_pts_oklab(unlit_u8, palette_colors, em_pts=em_c, tm_pts=tm_c)

    maps["color_lit"][cz, cy, cx, :3] = lit_u8
    maps["color_lit"][cz, cy, cx, 3] = 255
    maps["color_unlit"][cz, cy, cx, :3] = unlit_u8
    maps["color_unlit"][cz, cy, cx, 3] = 255
    maps["emissive_mask"][cz, cy, cx] = em_c

    em_u8 = np.clip(np.round(em_c * 255.0), 0.0, 255.0).astype(np.uint8)
    maps["emissive_rgba"][cz, cy, cx, :3] = np.clip(
        np.round(b_c * em_c[:, None] * 255.0), 0.0, 255.0
    ).astype(np.uint8)
    maps["emissive_rgba"][cz, cy, cx, 3] = em_u8
    return _attach_path_b_maps(maps, occ, eff_preset)


def _attach_path_b_maps(
    maps: dict[str, np.ndarray],
    occ: np.ndarray,
    eff_preset: dict[str, Any],
) -> dict[str, np.ndarray]:
    """Attach pure unlit `albedo_ao_rgb` (uint8) and heuristic 4-bit `material_ids` for `.vsvox` Path B."""
    from .materials import classify_material_ids

    unlit = maps.get("color_unlit")
    if unlit is not None and "albedo_ao_rgb" not in maps:
        ao_strength = float(eff_preset.get("ao_strength", 0.45))
        em_m = maps.get("emissive_mask")
        ao_m = maps.get("ao")
        non_em = (1.0 - np.clip(em_m, 0.0, 1.0)) if em_m is not None else 1.0
        eff_ao = (1.0 - non_em * ao_strength * (1.0 - np.clip(ao_m, 0.0, 1.0))) if ao_m is not None else 1.0
        albedo_ao = np.zeros(occ.shape + (3,), dtype=np.uint8)
        albedo_ao[occ] = np.clip(
            np.round(unlit[occ, :3].astype(np.float32) * (eff_ao[occ, None] if isinstance(eff_ao, np.ndarray) else eff_ao)),
            0.0,
            255.0,
        ).astype(np.uint8)
        maps["albedo_ao_rgb"] = albedo_ao
    if "material_ids" not in maps and unlit is not None:
        maps["material_ids"] = classify_material_ids(
            occ,
            unlit[..., :3],
            emissive_mask=maps.get("emissive_mask"),
            team_mask=maps.get("team_mask"),
            normals=maps.get("normals"),
        )
    return maps


def run_vox_pipeline(
    vox_path: str | Path,
    pipeline_preset: dict[str, Any] | None = None,
    asset_overrides: dict[str, Any] | None = None,
    quality: str = "bake",
    include_maps: dict[str, Any] | None = None,
    resolve_asset_fn: Callable[[LayerSpec], dict[str, Any]] | None = None,
    mirror_x: bool = False,
) -> dict[str, Any]:
    """Run the native MagicaVoxel `.vox` -> PBR map shading -> part split -> layer baking pipeline."""
    t0 = time.perf_counter()
    stage_ms: dict[str, float] = {}

    category = (
        (pipeline_preset or {}).get("category", "building")
        if isinstance(pipeline_preset, dict)
        else "building"
    )
    eff_preset = get_default_preset(str(category))
    if isinstance(pipeline_preset, dict):
        eff_preset.update(copy.deepcopy(pipeline_preset))

    raw_overrides = asset_overrides if isinstance(asset_overrides, dict) else {}
    overrides = normalize_asset_overrides(raw_overrides)
    q_mode = "draft" if str(quality or "bake").strip().lower() == "draft" else "bake"
    target_fp = _parse_target_footprint_px(eff_preset)
    eff_mirror_x = bool(
        mirror_x or raw_overrides.get("mirror_x", False) or eff_preset.get("mirror_x", False)
    )

    raw_parts = raw_overrides.get("parts") if isinstance(raw_overrides.get("parts"), list) else []
    parts: list[PartRegion] = [
        part_region_from_dict(p) for p in raw_parts if isinstance(p, (PartRegion, dict))
    ]

    ts = time.perf_counter()
    vox_data = load_vox_volume(
        vox_path,
        target_footprint_px=target_fp,
        quality=q_mode,
        mirror_x=eff_mirror_x,
        max_dim=224,
    )
    occ: np.ndarray = vox_data["occ"]
    base_rgb: np.ndarray = vox_data["base_rgb"]
    emissive_override: np.ndarray = vox_data["emissive_override"]
    vb: ViewBundle = vox_data["view_bundle"]
    stage_ms["load_vox"] = round((time.perf_counter() - ts) * 1000.0, 2)

    view_shapes = {
        "top": (vb.D, vb.W),
        "side": (vb.H, vb.D),
        "front": (vb.H, vb.W),
        "back": (vb.H, vb.W),
    }
    masks_b64 = overrides["masks_b64"]
    raw_emissive = raw_overrides.get("emissive_masks") or masks_b64.get("emissive")
    raw_team = raw_overrides.get("team_masks") or masks_b64.get("team")
    emissive_masks = decode_mask_dict(raw_emissive, kind="emissive", view_shapes=view_shapes)
    team_masks = decode_mask_dict(raw_team, kind="team", view_shapes=view_shapes)

    # Stage 2.5: Canonical sparse Row-RLE voxel slice patch (.vox)
    current_sig = compute_preflight_sig(vb, overrides, eff_preset)
    prev_occ = occ.copy()
    occ, auto_add_mask, color_ov_mask, color_ov_rgb, patch_status = (
        apply_slice_patches_single(
            occ,
            overrides.get("slice_patches"),
            vb.orig_W,
            vb.orig_D,
            current_sig,
        )
    )
    if patch_status.get("state") == "match":
        base_rgb[~occ] = 0.0
        auto_occ = auto_add_mask & occ
        if auto_occ.any():
            seed_valid = prev_occ & occ & (~color_ov_mask)
            base_rgb = diffuse_nearest_occupied_rgb(seed_valid, base_rgb, auto_occ, max_iters=16)
        col_occ = color_ov_mask & occ
        if col_occ.any():
            base_rgb[col_occ] = np.clip(color_ov_rgb[col_occ], 0.0, 1.0)
        if emissive_override is not None:
            emissive_override = emissive_override.copy()
            emissive_override[~occ] = 0.0
            if col_occ.any():
                emissive_override[col_occ] = 0.0

    ts = time.perf_counter()
    sigma = float(eff_preset.get("normal_smooth_sigma", 1.3))
    normals = compute_sdf_normals(occ, sigma=sigma)
    full_maps = _shade_vox_maps(
        occ,
        base_rgb,
        emissive_override,
        vb,
        eff_preset,
        normals=normals,
        user_emissive_masks=emissive_masks if emissive_masks else None,
        user_team_masks=team_masks if team_masks else None,
    )
    stage_ms["bake_maps"] = round((time.perf_counter() - ts) * 1000.0, 2)

    thin_mask = compute_thin_protection_mask(
        occ, thin_protect_px=int(eff_preset.get("thin_protect_px", 3))
    ) & occ
    vol = VoxelVolume(
        occ=occ,
        thin_mask=thin_mask,
        view_bundle=vb,
        z_height_px=int(vb.H),
    )

    ts = time.perf_counter()
    baked_parts = split_and_inpaint_parts(vol, full_maps, parts, eff_preset)
    stage_ms["split"] = round((time.perf_counter() - ts) * 1000.0, 2)

    base_slice_count = max(1, int(occ.shape[0]))
    z_scale = float(eff_preset.get("z_scale", 1.0))
    canonical_dz = float(vb.H * z_scale) / float(base_slice_count)

    ts = time.perf_counter()
    baked_parts, any_xy_rot = _rotate_cut_parts_if_needed(
        baked_parts=baked_parts,
        parts=parts,
        vol=vol,
        full_maps=full_maps,
        vb=vb,
        eff_preset=eff_preset,
        quality=q_mode,
        canonical_dz=canonical_dz,
        emissive_masks=emissive_masks if emissive_masks else None,
        team_masks=team_masks if team_masks else None,
    )
    if any_xy_rot:
        stage_ms["rotate_xy"] = round((time.perf_counter() - ts) * 1000.0, 2)

    raw_layers = overrides.get("layers") or []
    if any(bool(l.get("visible", True)) for l in raw_layers if isinstance(l, dict)):
        ts_layers = time.perf_counter()
        base_res_ctx = {
            "view_bundle": vb,
            "scale_used": float(vb.scale_used),
            "quality_used": q_mode,
            "canonical_dz": canonical_dz,
        }
        ext_parts = bake_external_layers(
            base_res_ctx,
            raw_layers,
            eff_preset,
            quality=q_mode,
            resolve_asset_fn=resolve_asset_fn,
        )
        existing_ids = {p.id for p in baked_parts}
        for ep in ext_parts:
            if ep.id in existing_ids:
                ep.id = f"{ep.id}_{len(existing_ids)}"
            existing_ids.add(ep.id)
            baked_parts.append(ep)
        stage_ms["layers"] = round((time.perf_counter() - ts_layers) * 1000.0, 2)

    ts = time.perf_counter()
    atlas_metrics = compute_atlas_metrics(baked_parts, eff_preset, include_maps=include_maps)
    stage_ms["metrics"] = round((time.perf_counter() - ts) * 1000.0, 2)

    total_slices = _compute_total_slices(baked_parts, base_slice_count)
    total_ms = round((time.perf_counter() - t0) * 1000.0, 2)

    return {
        "view_bundle": vb,
        "volume": vol,
        "full_maps": full_maps,
        "baked_parts": baked_parts,
        "atlas_metrics": atlas_metrics,
        "canonical_dz": round(canonical_dz, 6),
        "total_slices": int(total_slices),
        "base_slice_count": int(base_slice_count),
        "base_z_start": 0,
        "preflight_sig": current_sig,
        "patch_status": patch_status,
        "z_scale": float(z_scale),
        "timing_ms": total_ms,
        "stage_ms": stage_ms,
        "quality_used": q_mode,
        "scale_used": float(vb.scale_used),
        "source_mode": "vox",
    }

