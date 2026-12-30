"""Path A / Aseprite / Pixelorama 2D Slice-Stack -> `.vsvox` (VSVX v1 + TLV ANIM) Bridge.

Pure Python + NumPy + Pillow compile-time importer keeping `.vsvox + .vsvox.json` as the SOLE
runtime asset container (< 5 ms Godot 4 load, zero GDScript voxel loops).

Supports 3 input modes automatically:
  Mode A: Path A exported bundle folder (`metadata.json` v3.0 + part atlases/maps/sockets/frames)
  Mode B: Raw 2D PNG slice strip or 2D frame-by-slice grid (Aseprite / Pixelorama export)
          with optional sidecar maps (`*_normal.png`, `*_emissive.png`, `*_team.png`) and `--clips-json`
  Mode C: Directory of named clip PNG strips (`idle.png`, `walk.png`, `fire.png`, `die.png`, ...)
          automatically generating union-boxed multi-frame `ANIM` chunks and `clips` metadata.
"""

from __future__ import annotations

import json
import math
import re
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .image_safety import open_image_safe
from .maps import compute_sdf_normals, compute_voxel_ao
from .materials import classify_material_ids, decode_material_map_rgba
from .vsvox import (
    MAX_ANIM_FRAMES,
    MAX_STACKED_Z,
    VsvoxFrameData,
    VsvoxPartData,
    encode_vsvox,
    write_vsvox_file,
    write_vsvox_manifest,
)

_SIDECAR_SUFFIXES = (
    "_normal",
    "_norm",
    "_emissive",
    "_em",
    "_team",
    "_team_mask",
    "_mask",
    "_material",
    "_mat",
)
_DEFAULT_CLIP_META: dict[str, dict[str, Any]] = {
    "idle": {"fps": 4.0, "loop": True, "shadow_stride": 2},
    "walk": {"fps": 10.0, "loop": True, "shadow_stride": 2},
    "run": {"fps": 12.0, "loop": True, "shadow_stride": 2},
    "fire": {"fps": 10.0, "loop": True, "shadow_stride": 1},
    "attack": {"fps": 10.0, "loop": True, "shadow_stride": 1},
    "die": {"fps": 8.0, "loop": False, "shadow_stride": 1},
    "death": {"fps": 8.0, "loop": False, "shadow_stride": 1},
}
_CLIP_ORDER_HINTS = ("idle", "walk", "run", "fire", "attack", "die", "death")


def _load_rgba_u8(path: Path) -> np.ndarray:
    with open_image_safe(path) as im:
        return np.asarray(im.convert("RGBA"), dtype=np.uint8)


def _find_sidecar(base_png: Path, suffixes: tuple[str, ...]) -> Path | None:
    stem = base_png.stem
    parent = base_png.parent
    for suf in suffixes:
        cand = parent / f"{stem}{suf}.png"
        if cand.is_file():
            return cand
    return None


def _is_sidecar_png(path: Path) -> bool:
    low = path.stem.lower()
    return any(low.endswith(s) for s in _SIDECAR_SUFFIXES)


def _decode_normal_rgba(norm_rgba: np.ndarray, normal_conv: str = "opengl") -> np.ndarray:
    nf = norm_rgba[..., :3].astype(np.float32) * (2.0 / 255.0) - 1.0
    if str(normal_conv).strip().lower() == "directx":
        nf[..., 1] = -nf[..., 1]
    n_len = np.sqrt(np.sum(nf * nf, axis=-1, keepdims=True))
    return np.where(n_len > 1e-4, nf / np.maximum(n_len, 1e-4), np.array([0.0, 0.0, 1.0], dtype=np.float32))


def _slice_strip_to_frames(
    rgba: np.ndarray,
    *,
    slice_w: int | None = None,
    slice_h: int | None = None,
    frames: int | None = None,
    z_order: str = "bottom-to-top",
) -> list[np.ndarray]:
    """Slice a raw 2D PNG strip or `(frames x slices)` 2D grid into a list of `(Z, H, W, 4)` arrays."""
    img_h, img_w = int(rgba.shape[0]), int(rgba.shape[1])
    if img_h <= 0 or img_w <= 0:
        raise ValueError("Empty PNG image")

    req_f = max(1, int(frames)) if frames is not None and int(frames) > 0 else None

    if slice_w is not None and slice_h is not None:
        sw, sh = max(1, int(slice_w)), max(1, int(slice_h))
    elif req_f is not None and req_f > 1:
        # Multi-row grid: each row is one frame, square slice size = img_h // req_f
        sh = max(1, img_h // req_f)
        sw = sh if (img_w % sh == 0) else max(1, int(slice_w or sh))
    else:
        # Auto-infer square slice size along shorter edge (standard Aseprite/Pixelorama strip)
        if img_w >= img_h:
            sh = img_h
            sw = img_h if (img_w % img_h == 0) else img_w
        else:
            sw = img_w
            sh = img_w if (img_h % img_w == 0) else img_h

    cols = max(1, img_w // sw)
    rows = max(1, img_h // sh)

    out_frames: list[np.ndarray] = []
    if req_f is not None and req_f > 1:
        if rows >= req_f:
            # Row = frame, Col = Z slice
            for f in range(req_f):
                slices = [rgba[f * sh : (f + 1) * sh, c * sw : (c + 1) * sw, :] for c in range(cols)]
                if z_order.strip().lower() == "top-to-bottom":
                    slices.reverse()
                out_frames.append(np.stack(slices, axis=0))
        else:
            # Horizontal concatenated strip of req_f frames
            spf = max(1, (cols * rows) // req_f)
            flat = [rgba[r * sh : (r + 1) * sh, c * sw : (c + 1) * sw, :] for r in range(rows) for c in range(cols)]
            for f in range(req_f):
                slices = flat[f * spf : (f + 1) * spf]
                if not slices:
                    break
                if z_order.strip().lower() == "top-to-bottom":
                    slices.reverse()
                out_frames.append(np.stack(slices, axis=0))
    else:
        if rows > 1 and cols > 1:
            # Treat each row as a distinct animation frame if caller didn't specify --frames,
            # UNLESS the image is square-ish single frame? No: Aseprite horizontal strips have rows==1,
            # vertical strips have cols==1; 2D sheets with rows>1 & cols>1 map row=frame, col=Z!
            for r in range(rows):
                slices = [rgba[r * sh : (r + 1) * sh, c * sw : (c + 1) * sw, :] for c in range(cols)]
                if z_order.strip().lower() == "top-to-bottom":
                    slices.reverse()
                out_frames.append(np.stack(slices, axis=0))
        else:
            slices = [rgba[r * sh : (r + 1) * sh, c * sw : (c + 1) * sw, :] for r in range(rows) for c in range(cols)]
            if z_order.strip().lower() == "top-to-bottom":
                slices.reverse()
            out_frames.append(np.stack(slices, axis=0))

    return out_frames


def _pad_frames_to_union_box(
    frame_rgba_list: list[np.ndarray],
    sidecar_lists: dict[str, list[np.ndarray | None]],
) -> tuple[list[np.ndarray], dict[str, list[np.ndarray | None]], tuple[float, float, float]]:
    """Unify all frames (e.g. tall standing `idle` + wide prone `die`) into one foot-anchored union box.

    Anchors every frame horizontally around its XY center `(W_f/2, D_f/2)` and vertically on `z = 0`,
    guaranteeing zero jump when switching clips and valid Z-Stacked single Texture3D upload.
    """
    max_z = max(int(arr.shape[0]) for arr in frame_rgba_list)
    max_d = max(int(arr.shape[1]) for arr in frame_rgba_list)
    max_w = max(int(arr.shape[2]) for arr in frame_rgba_list)

    def _pad_one(arr: np.ndarray) -> np.ndarray:
        fz, fd, fw = int(arr.shape[0]), int(arr.shape[1]), int(arr.shape[2])
        if (fz, fd, fw) == (max_z, max_d, max_w):
            return np.ascontiguousarray(arr)
        out = np.zeros((max_z, max_d, max_w) + arr.shape[3:], dtype=arr.dtype)
        ox = (max_w - fw) // 2
        oy = (max_d - fd) // 2
        out[:fz, oy : oy + fd, ox : ox + fw] = arr
        return out

    padded_color = [_pad_one(a) for a in frame_rgba_list]
    padded_side: dict[str, list[np.ndarray | None]] = {}
    for k, lst in sidecar_lists.items():
        padded_side[k] = [(_pad_one(a) if a is not None else None) for a in lst]

    pivot_xyz = (float(max_w) * 0.5, float(max_d) * 0.5, 0.0)
    return padded_color, padded_side, pivot_xyz


def _build_frame_vsvox_data(
    color_rgba: np.ndarray,
    *,
    normal_rgba: np.ndarray | None,
    emissive_rgba: np.ndarray | None,
    team_rgba: np.ndarray | None,
    material_rgba: np.ndarray | None = None,
    canonical_dz: float,
    ao_strength: float,
    normal_sigma: float,
    normal_conv: str = "opengl",
    conservative_materials: bool = True,
) -> VsvoxFrameData:
    """Convert one `(Z, D, W, 4)` RGBA stack + optional sidecars into `VsvoxFrameData` (Zero-AO^2 safe)."""
    occ = color_rgba[..., 3] >= 128
    Z, D, W = occ.shape

    if emissive_rgba is not None and emissive_rgba.shape[:3] == (Z, D, W):
        em_f = emissive_rgba[..., 3].astype(np.float32) * (1.0 / 255.0)
        # Support black-background RGB emissive sheets (alpha=255 everywhere, dark=0)
        if np.all(emissive_rgba[..., 3] >= 250):
            em_lum = np.max(emissive_rgba[..., :3].astype(np.float32), axis=-1) * (1.0 / 255.0)
            em_f = np.where(occ, em_lum, 0.0)
    else:
        em_f = np.zeros((Z, D, W), dtype=np.float32)

    if team_rgba is not None and team_rgba.shape[:3] == (Z, D, W):
        tm_f = team_rgba[..., 3].astype(np.float32) * (1.0 / 255.0)
        if np.all(team_rgba[..., 3] >= 250):
            tm_lum = np.max(team_rgba[..., :3].astype(np.float32), axis=-1) * (1.0 / 255.0)
            tm_f = np.where(occ, tm_lum, 0.0)
    else:
        tm_f = np.zeros((Z, D, W), dtype=np.float32)

    base_rgb = color_rgba[..., :3].astype(np.float32)
    if float(ao_strength) > 1e-4 and occ.any():
        ao = compute_voxel_ao(occ)
        non_em = 1.0 - np.clip(em_f, 0.0, 1.0)
        eff_ao = 1.0 - non_em * float(ao_strength) * (1.0 - np.clip(ao, 0.0, 1.0))
        albedo_ao = np.clip(np.round(base_rgb * eff_ao[..., None]), 0.0, 255.0).astype(np.uint8)
    else:
        albedo_ao = np.ascontiguousarray(color_rgba[..., :3], dtype=np.uint8)

    # Blend emissive RGB cleanly onto emissive voxels so self-lit visors/muzzles glow accurately
    if emissive_rgba is not None and emissive_rgba.shape[:3] == (Z, D, W):
        em_hit = occ & (em_f > 0.25)
        if em_hit.any():
            em_rgb = emissive_rgba[..., :3]
            has_em_rgb = np.max(em_rgb, axis=-1) > 16
            blend_m = em_hit & has_em_rgb
            if blend_m.any():
                albedo_ao = albedo_ao.copy()
                albedo_ao[blend_m] = np.maximum(albedo_ao[blend_m], em_rgb[blend_m])

    mat_ov = (
        decode_material_map_rgba(material_rgba, occ)
        if material_rgba is not None and material_rgba.shape[:3] == (Z, D, W)
        else None
    )
    mat_ids = classify_material_ids(
        occ,
        albedo_ao,
        em_f,
        tm_f,
        user_material_override=mat_ov,
        conservative=conservative_materials,
    )

    if normal_rgba is not None and normal_rgba.shape[:3] == (Z, D, W):
        normals = _decode_normal_rgba(normal_rgba, normal_conv=normal_conv)
    else:
        # Thin-limb-safe SDF / ST-AN normals with material-boundary awareness
        normals = compute_sdf_normals(
            occ,
            sigma=float(normal_sigma),
            canonical_dz=float(canonical_dz),
            material_ids=mat_ids,
        )

    return VsvoxFrameData(
        occ=occ,
        albedo_ao_rgb=albedo_ao,
        normals=normals,
        team_mask=tm_f,
        emissive_mask=em_f,
        material_ids=mat_ids,
    )


def _import_path_a_metadata_dir(
    meta_path: Path,
    *,
    ao_strength: float | None,
    normal_sigma: float,
    precompute_df: str | bool,
    has_true_underside: bool,
    default_elev_deg: float,
) -> tuple[bytes, dict[str, Any]]:
    """Mode A: Import a complete Path A exported folder (`metadata.json` v3.0)."""
    root_dir = meta_path.parent
    root_resolved = root_dir.resolve()
    meta = json.loads(meta_path.read_text(encoding="utf-8"))
    can_dz = float(meta.get("world_dz_per_slice", meta.get("canonical_dz", 1.0)) or 1.0)
    exp_scale = max(0.05, float(meta.get("export_scale", 1.0) or 1.0))
    normal_conv = str(meta.get("normal_convention", "opengl"))
    eff_ao = 0.0 if ao_strength is None else float(ao_strength)

    raw_parts = list(meta.get("parts") or [])
    if not raw_parts:
        raise ValueError(f"Path A metadata has 0 parts: {meta_path}")

    id_to_idx = {str(p.get("id", f"part_{i}")): i for i, p in enumerate(raw_parts)}
    world_pivot_z: list[float] = []
    for p in raw_parts:
        z_off = float(p.get("z_offset", 0.0) or 0.0)
        pz_l = float(p.get("pivot_z_local", 0.0) or 0.0)
        world_pivot_z.append((z_off + pz_l) * can_dz)

    vs_parts: list[VsvoxPartData] = []
    max_fc = 1

    def _extract_atlas_frames(img_rel: str | None, atlas: dict[str, Any], sw: int, sh: int, fc: int, spf: int) -> list[np.ndarray] | None:
        if not img_rel:
            return None
        img_rel_str = str(img_rel)
        if "\x00" in img_rel_str:
            raise ValueError(f"Atlas image path contains null byte: {img_rel_str!r}")
        img_p = (root_dir / img_rel_str).resolve()
        if not img_p.is_relative_to(root_resolved):
            raise ValueError(f"Atlas image path escapes package directory: {img_rel_str}")
        if not img_p.is_file():
            return None
        if sw <= 0 or sh <= 0:
            raise ValueError(f"Invalid slice_size [{sw}, {sh}] for atlas '{img_rel}': dimensions must be > 0")
        rgba = _load_rgba_u8(img_p)
        img_h, img_w = int(rgba.shape[0]), int(rgba.shape[1])
        cols = max(1, int(atlas.get("cols", 1)))
        ox0 = int(atlas.get("origin_x", 0))
        oy0 = int(atlas.get("origin_y", 0))
        sx = int(atlas.get("stride_x", sw))
        sy = int(atlas.get("stride_y", sh))
        if sx <= 0 or sy <= 0:
            raise ValueError(f"Invalid atlas stride ({sx}, {sy}) for '{img_rel}': stride_x and stride_y must be > 0")
        cols_fit = max(0, (img_w - ox0 - sw) // sx + 1) if (img_w - ox0) >= sw else 0
        rows_fit = max(0, (img_h - oy0 - sh) // sy + 1) if (img_h - oy0) >= sh else 0
        unique_cell_count = min(cols, cols_fit) * rows_fit
        if atlas.get("unique_slice_count") is not None:
            declared_unique = int(atlas["unique_slice_count"])
            if declared_unique <= 0:
                raise ValueError(f"Invalid unique_slice_count ({declared_unique}) for '{img_rel}': must be > 0")
            unique_cell_count = min(unique_cell_count, declared_unique)
        expected_total = int(fc * spf)
        z_lut_raw = atlas.get("z_remap_lut")
        z_lut: list[int] | None = None
        if z_lut_raw is not None:
            if not isinstance(z_lut_raw, list):
                raise ValueError(f"Invalid z_remap_lut for '{img_rel}': expected list, got {type(z_lut_raw).__name__}")
            if expected_total > 0:
                if len(z_lut_raw) != expected_total:
                    raise ValueError(
                        f"Invalid z_remap_lut length {len(z_lut_raw)} for '{img_rel}': expected {expected_total}"
                    )
            elif len(z_lut_raw) == 0:
                raise ValueError(f"Invalid z_remap_lut for '{img_rel}': list must not be empty")
            validated_lut: list[int] = []
            for pos, entry in enumerate(z_lut_raw):
                if isinstance(entry, bool) or not isinstance(entry, int):
                    raise ValueError(
                        f"Invalid z_remap_lut[{pos}]={entry!r} for '{img_rel}': expected int (not bool)"
                    )
                if entry < 0 or entry >= unique_cell_count:
                    raise ValueError(
                        f"Invalid z_remap_lut[{pos}]={entry} for '{img_rel}': out of bounds [0, {unique_cell_count})"
                    )
                validated_lut.append(entry)
            z_lut = validated_lut
        out_f: list[np.ndarray] = []
        for f in range(fc):
            slices = []
            for z in range(spf):
                idx = f * spf + z
                phys_idx = z_lut[idx] if z_lut is not None else idx
                col = phys_idx % cols
                row = phys_idx // cols
                x = ox0 + col * sx
                y = oy0 + row * sy
                if x < 0 or y < 0 or x + sw > img_w or y + sh > img_h:
                    raise ValueError(
                        f"Atlas cell index {phys_idx} ({x},{y},{sw}x{sh}) out of bounds for '{img_rel}' ({img_w}x{img_h})"
                    )
                slices.append(rgba[y : y + sh, x : x + sw, :])
            out_f.append(np.stack(slices, axis=0))
        return out_f

    for i, p in enumerate(raw_parts):
        pid = str(p.get("id", f"part_{i}"))
        ssz = p.get("slice_size")
        if isinstance(ssz, (list, tuple)) and len(ssz) >= 2:
            sw = int(ssz[0])
            sh = int(ssz[1])
        else:
            sw = int(p.get("slice_w", 16))
            sh = int(p.get("slice_h", 16))
        fc = max(1, min(MAX_ANIM_FRAMES, int(p.get("frame_count", 1) or 1)))
        total_slices = int(p.get("slice_count", p.get("slices_per_frame", 1)) or 1)
        spf = int(p.get("slices_per_frame", 0) or 0)
        if spf <= 0:
            spf = max(1, total_slices // fc)
        max_fc = max(max_fc, fc)

        atlas = dict(p.get("atlas") or {})
        maps = dict(p.get("maps") or p.get("files") or {})
        color_frames = _extract_atlas_frames(maps.get("color") or p.get("color_atlas"), atlas, sw, sh, fc, spf)
        if not color_frames:
            raise ValueError(f"Missing color atlas for Path A part '{pid}' in {meta_path}")
        norm_frames = _extract_atlas_frames(maps.get("normal"), atlas, sw, sh, fc, spf)
        em_frames = _extract_atlas_frames(maps.get("emissive"), atlas, sw, sh, fc, spf)
        tm_frames = _extract_atlas_frames(maps.get("team_mask") or maps.get("team"), atlas, sw, sh, fc, spf)
        mat_frames = _extract_atlas_frames(maps.get("material"), atlas, sw, sh, fc, spf)

        built_frames: list[VsvoxFrameData] = []
        for f in range(len(color_frames)):
            built_frames.append(
                _build_frame_vsvox_data(
                    color_frames[f],
                    normal_rgba=(norm_frames[f] if norm_frames else None),
                    emissive_rgba=(em_frames[f] if em_frames else None),
                    team_rgba=(tm_frames[f] if tm_frames else None),
                    material_rgba=(mat_frames[f] if mat_frames else None),
                    canonical_dz=can_dz,
                    ao_strength=eff_ao,
                    normal_sigma=normal_sigma,
                    normal_conv=normal_conv,
                    conservative_materials=False,
                )
            )

        raw_par = p.get("parent_id")
        parent_idx = id_to_idx.get(str(raw_par), -1) if raw_par and str(raw_par) != pid else -1
        piv_xy = p.get("pivot_xy", [sw * 0.5, sh * 0.5])
        piv_z = float(p.get("pivot_z_local", 0.0) or 0.0)
        att_xy = p.get("attach_offset_xy", [0.0, 0.0])
        attach_z = (
            float(p["attach_z_phys"])
            if p.get("attach_z_phys") is not None
            else (world_pivot_z[i] - (world_pivot_z[parent_idx] if parent_idx >= 0 else 0.0))
        )
        z_off_phys = float(p.get("z_offset", 0.0) or 0.0) * can_dz

        f0 = built_frames[0]
        vs_parts.append(
            VsvoxPartData(
                part_id=pid,
                parent_idx=parent_idx,
                occ=f0.occ,
                albedo_ao_rgb=f0.albedo_ao_rgb,
                normals=f0.normals,
                team_mask=f0.team_mask,
                emissive_mask=f0.emissive_mask,
                material_ids=f0.material_ids,
                pivot_xyz=(float(piv_xy[0]), float(piv_xy[1]), piv_z),
                attach_xyz=(float(att_xy[0]), float(att_xy[1]), attach_z),
                z_min_phys=z_off_phys,
                z_max_phys=z_off_phys + float(spf) * can_dz,
                base_yaw_deg=float(p.get("base_yaw_deg", 0.0) or 0.0),
                motion=dict(p.get("motion") or {}),
                recoil=dict(p.get("recoil") or {}),
                caster_layer_default=int(p.get("caster_layer_default", 0) or 0),
                extra_frames=built_frames[1:],
            )
        )

    ws = meta.get("working_size") or meta.get("canonical_size") or [32, 32]
    canon_w = max(1, int(round(float(ws[0]) * exp_scale)))
    canon_d = max(1, int(round(float(ws[1]) * exp_scale)))
    max_part_z = max(int(p.occ.shape[0]) for p in vs_parts)
    if len(ws) >= 3:
        canon_z = max(max_part_z, int(round(float(ws[2]))))
    else:
        canon_z = max_part_z

    clips_meta = list(meta.get("clips") or [])
    if not clips_meta and max_fc > 1:
        clips_meta = [{"id": "default", "start": 0, "count": max_fc, "fps": 10.0, "loop": True, "shadow_stride": 1}]

    norm_sockets: list[dict[str, Any]] = []
    sock_id_to_idx: dict[str, int] = {}
    for si, raw_s in enumerate(meta.get("sockets") or []):
        if not isinstance(raw_s, dict):
            continue
        s = dict(raw_s)
        sid = str(s.get("id", f"sock_{si}"))
        sock_id_to_idx[sid] = len(norm_sockets)
        if "z_1x_px" in s and s["z_1x_px"] is not None:
            s["local_z_px"] = float(s["z_1x_px"])
        elif "local_z_px" in s and s["local_z_px"] is not None:
            s["local_z_px"] = float(s["local_z_px"]) / exp_scale
        norm_sockets.append(s)

    norm_attach_deltas: list[dict[str, Any]] = []
    for ad in meta.get("attach_deltas") or []:
        if not isinstance(ad, dict):
            continue
        if "part_idx" in ad:
            p_idx = int(ad["part_idx"])
        else:
            pid_ref = str(ad.get("part_id", ""))
            if pid_ref not in id_to_idx:
                continue
            p_idx = id_to_idx[pid_ref]
        if 0 <= p_idx < len(vs_parts):
            dxyz = ad.get("delta_xyz") or (0.0, 0.0, 0.0)
            norm_attach_deltas.append(
                {
                    "part_idx": p_idx,
                    "parent_frame_idx": int(ad.get("parent_frame_idx", 0)),
                    "delta_xyz": [float(dxyz[0]), float(dxyz[1]), float(dxyz[2])],
                }
            )

    norm_socket_deltas: list[dict[str, Any]] = []
    for sd in meta.get("socket_deltas") or []:
        if not isinstance(sd, dict):
            continue
        if "socket_idx" in sd:
            s_idx = int(sd["socket_idx"])
        else:
            sid_ref = str(sd.get("socket_id", ""))
            if sid_ref not in sock_id_to_idx:
                continue
            s_idx = sock_id_to_idx[sid_ref]
        if 0 <= s_idx < len(norm_sockets):
            doff = sd.get("delta_offset_px") or (0.0, 0.0)
            norm_socket_deltas.append(
                {
                    "socket_idx": s_idx,
                    "frame_idx": int(sd.get("frame_idx", 0)),
                    "delta_offset_px": [float(doff[0]), float(doff[1])],
                    "delta_z_px": float(sd.get("delta_z_px", 0.0)),
                    "delta_yaw_deg": float(sd.get("delta_yaw_deg", 0.0)),
                }
            )

    pal_raw = meta.get("palette_lock") if isinstance(meta.get("palette_lock"), dict) else {}
    pal_colors = pal_raw.get("colors") if pal_raw.get("enabled") else None

    payload = encode_vsvox(
        vs_parts,
        canonical_size=(canon_w, canon_d, canon_z),
        canonical_dz=can_dz,
        default_elev_deg=default_elev_deg,
        sockets=norm_sockets,
        palette_colors=pal_colors,
        precompute_df=precompute_df,
        has_true_underside=has_true_underside,
        clips=clips_meta or None,
        socket_deltas=norm_socket_deltas or None,
        attach_deltas=norm_attach_deltas or None,
    )
    return payload, {"mode": "path_a_metadata", "parts": len(vs_parts), "frames": max_fc, "clips": clips_meta}


def import_slices_to_vsvox(
    input_path: str | Path,
    *,
    asset_id: str | None = None,
    part_id: str = "base_hull",
    slice_size: tuple[int, int] | None = None,
    frames: int | None = None,
    z_order: str = "bottom-to-top",
    clips: list[dict[str, Any]] | None = None,
    sockets: list[dict[str, Any]] | None = None,
    socket_deltas: list[dict[str, Any]] | None = None,
    attach_deltas: list[dict[str, Any]] | None = None,
    ao_strength: float | None = None,
    normal_sigma: float = 0.85,
    canonical_dz: float | None = None,
    default_elev_deg: float | None = None,
    precompute_df: str | bool = "on",
    has_true_underside: bool | None = None,
    caster_layer_default: int | None = None,
) -> tuple[bytes, dict[str, Any]]:
    """Compile `.aseprite`/`.ase`, Mode A (Path A `metadata.json`), Mode B (raw PNG strip/grid),
    or Mode C (named clips folder) directly into `.vsvox` (VSVX v1 + TLV ANIM).
    """
    src = Path(input_path)
    if not src.exists():
        raise FileNotFoundError(f"Input path does not exist: {src}")

    if canonical_dz is not None:
        if (
            isinstance(canonical_dz, bool)
            or not isinstance(canonical_dz, (int, float))
            or not math.isfinite(float(canonical_dz))
            or float(canonical_dz) <= 0.0
        ):
            raise ValueError(f"canonical_dz must be a finite number > 0, got {canonical_dz!r}")
    if ao_strength is not None:
        if (
            isinstance(ao_strength, bool)
            or not isinstance(ao_strength, (int, float))
            or not math.isfinite(float(ao_strength))
            or float(ao_strength) < 0.0
        ):
            raise ValueError(f"ao_strength must be a finite number >= 0, got {ao_strength!r}")
    if (
        isinstance(normal_sigma, bool)
        or not isinstance(normal_sigma, (int, float))
        or not math.isfinite(float(normal_sigma))
        or float(normal_sigma) < 0.0
    ):
        raise ValueError(f"normal_sigma must be a finite number >= 0, got {normal_sigma!r}")

    # Native `.aseprite` / `.ase` binary file
    if src.is_file() and src.suffix.lower() in (".aseprite", ".ase"):
        from .aseprite_importer import import_aseprite_to_vsvox

        return import_aseprite_to_vsvox(
            src,
            asset_id=asset_id,
            part_id=part_id,
            slice_size=slice_size,
            z_order=z_order,
            clips=clips,
            sockets=sockets,
            socket_deltas=socket_deltas,
            attach_deltas=attach_deltas,
            ao_strength=ao_strength,
            normal_sigma=normal_sigma,
            canonical_dz=canonical_dz,
            default_elev_deg=default_elev_deg,
            precompute_df=precompute_df,
            has_true_underside=has_true_underside,
            caster_layer_default=caster_layer_default,
        )

    eff_elev_a = 42.8 if default_elev_deg is None else float(default_elev_deg)
    eff_underside_a = True if has_true_underside is None else bool(has_true_underside)

    # Mode A: Path A metadata.json file or folder containing metadata.json
    if src.is_file() and src.name.lower() == "metadata.json":
        return _import_path_a_metadata_dir(
            src,
            ao_strength=ao_strength,
            normal_sigma=normal_sigma,
            precompute_df=precompute_df,
            has_true_underside=eff_underside_a,
            default_elev_deg=eff_elev_a,
        )
    if src.is_dir() and (src / "metadata.json").is_file():
        return _import_path_a_metadata_dir(
            src / "metadata.json",
            ao_strength=ao_strength,
            normal_sigma=normal_sigma,
            precompute_df=precompute_df,
            has_true_underside=eff_underside_a,
            default_elev_deg=eff_elev_a,
        )

    eff_dz = 1.0 if canonical_dz is None else float(canonical_dz)
    eff_elev = eff_elev_a
    eff_underside = eff_underside_a
    eff_caster = 0 if caster_layer_default is None else int(caster_layer_default)

    eff_ao = 0.25 if ao_strength is None else float(ao_strength)
    sw = int(slice_size[0]) if slice_size else None
    sh = int(slice_size[1]) if slice_size else None

    all_color_frames: list[np.ndarray] = []
    side_lists: dict[str, list[np.ndarray | None]] = {"normal": [], "emissive": [], "team": [], "material": []}
    auto_clips: list[dict[str, Any]] = []

    if src.is_file():
        # Mode B: single raw PNG strip or 2D frame-by-slice grid
        mode_tag = "raw_png_strip"
        c_rgba = _load_rgba_u8(src)
        c_frames = _slice_strip_to_frames(c_rgba, slice_w=sw, slice_h=sh, frames=frames, z_order=z_order)
        n_path = _find_sidecar(src, ("_normal", "_norm"))
        e_path = _find_sidecar(src, ("_emissive", "_em"))
        t_path = _find_sidecar(src, ("_team", "_team_mask"))
        m_path = _find_sidecar(src, ("_material", "_mat"))
        n_frames = _slice_strip_to_frames(_load_rgba_u8(n_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if n_path else [None] * len(c_frames)
        e_frames = _slice_strip_to_frames(_load_rgba_u8(e_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if e_path else [None] * len(c_frames)
        t_frames = _slice_strip_to_frames(_load_rgba_u8(t_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if t_path else [None] * len(c_frames)
        m_frames = _slice_strip_to_frames(_load_rgba_u8(m_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if m_path else [None] * len(c_frames)

        all_color_frames.extend(c_frames)
        side_lists["normal"].extend(n_frames[: len(c_frames)])
        side_lists["emissive"].extend(e_frames[: len(c_frames)])
        side_lists["team"].extend(t_frames[: len(c_frames)])
        side_lists["material"].extend(m_frames[: len(c_frames)])
        if len(c_frames) > 1 and not clips:
            cname = src.stem.lower()
            meta_d = _DEFAULT_CLIP_META.get(cname, {"fps": 10.0, "loop": True, "shadow_stride": 1})
            auto_clips.append({"id": cname, "start": 0, "count": len(c_frames), **meta_d})
    else:
        # Mode C: folder of named clip PNGs (`idle.png`, `walk.png`, `fire.png`, `die.png`, ...)
        mode_tag = "named_clips_dir"
        pngs = [p for p in sorted(src.glob("*.png")) if not _is_sidecar_png(p)]
        if not pngs:
            raise ValueError(f"No slice PNGs found in directory: {src}")

        def _clip_sort_key(p: Path) -> tuple[int, str]:
            st = p.stem.lower()
            if st in _CLIP_ORDER_HINTS:
                return (_CLIP_ORDER_HINTS.index(st), st)
            return (len(_CLIP_ORDER_HINTS), st)

        pngs.sort(key=_clip_sort_key)
        cursor = 0
        for png in pngs:
            c_rgba = _load_rgba_u8(png)
            c_frames = _slice_strip_to_frames(c_rgba, slice_w=sw, slice_h=sh, frames=frames, z_order=z_order)
            n_path = _find_sidecar(png, ("_normal", "_norm"))
            e_path = _find_sidecar(png, ("_emissive", "_em"))
            t_path = _find_sidecar(png, ("_team", "_team_mask"))
            m_path = _find_sidecar(png, ("_material", "_mat"))
            n_frames = _slice_strip_to_frames(_load_rgba_u8(n_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if n_path else [None] * len(c_frames)
            e_frames = _slice_strip_to_frames(_load_rgba_u8(e_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if e_path else [None] * len(c_frames)
            t_frames = _slice_strip_to_frames(_load_rgba_u8(t_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if t_path else [None] * len(c_frames)
            m_frames = _slice_strip_to_frames(_load_rgba_u8(m_path), slice_w=sw, slice_h=sh, frames=len(c_frames), z_order=z_order) if m_path else [None] * len(c_frames)

            cname = png.stem.lower()
            meta_d = _DEFAULT_CLIP_META.get(cname, {"fps": 10.0, "loop": True, "shadow_stride": 1})
            auto_clips.append({"id": cname, "start": cursor, "count": len(c_frames), **meta_d})
            cursor += len(c_frames)

            all_color_frames.extend(c_frames)
            side_lists["normal"].extend(n_frames[: len(c_frames)])
            side_lists["emissive"].extend(e_frames[: len(c_frames)])
            side_lists["team"].extend(t_frames[: len(c_frames)])
            side_lists["material"].extend(m_frames[: len(c_frames)])

    if len(all_color_frames) > MAX_ANIM_FRAMES:
        raise ValueError(f"Total frames {len(all_color_frames)} exceeds MAX_ANIM_FRAMES ({MAX_ANIM_FRAMES})")

    # Unify across all frames into one foot-anchored union box!
    pad_color, pad_side, pivot_xyz = _pad_frames_to_union_box(all_color_frames, side_lists)
    Z, D, W = int(pad_color[0].shape[0]), int(pad_color[0].shape[1]), int(pad_color[0].shape[2])
    if Z * len(pad_color) > MAX_STACKED_Z:
        raise ValueError(f"Stacked depth Z*F={Z * len(pad_color)} exceeds MAX_STACKED_Z ({MAX_STACKED_Z})")

    built_frames = [
        _build_frame_vsvox_data(
            pad_color[i],
            normal_rgba=pad_side["normal"][i],
            emissive_rgba=pad_side["emissive"][i],
            team_rgba=pad_side["team"][i],
            material_rgba=pad_side["material"][i],
            canonical_dz=eff_dz,
            ao_strength=eff_ao,
            normal_sigma=normal_sigma,
            conservative_materials=True,
        )
        for i in range(len(pad_color))
    ]
    f0 = built_frames[0]
    eff_part_id = str(part_id or (asset_id or src.stem))
    vs_part = VsvoxPartData(
        part_id=eff_part_id,
        parent_idx=-1,
        occ=f0.occ,
        albedo_ao_rgb=f0.albedo_ao_rgb,
        normals=f0.normals,
        team_mask=f0.team_mask,
        emissive_mask=f0.emissive_mask,
        material_ids=f0.material_ids,
        pivot_xyz=pivot_xyz,
        attach_xyz=(0.0, 0.0, 0.0),
        z_min_phys=0.0,
        z_max_phys=float(Z) * float(eff_dz),
        caster_layer_default=eff_caster,
        extra_frames=built_frames[1:],
    )

    final_clips = list(clips) if clips is not None else auto_clips
    payload = encode_vsvox(
        [vs_part],
        canonical_size=(W, D, Z),
        canonical_dz=eff_dz,
        default_elev_deg=eff_elev,
        sockets=sockets,
        precompute_df=precompute_df,
        has_true_underside=eff_underside,
        clips=final_clips or None,
        socket_deltas=socket_deltas,
        attach_deltas=attach_deltas,
    )
    return payload, {
        "mode": mode_tag,
        "parts": 1,
        "frames": len(built_frames),
        "grid_size": [W, D, Z],
        "clips": final_clips,
    }


_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def _validate_safe_asset_id(asset_id: str) -> str:
    s = str(asset_id or "").strip()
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
            f"Unsafe asset_id {asset_id!r}: must match ^[A-Za-z0-9][A-Za-z0-9._-]{{0,127}}$ without '..' or path separators."
        )
    return s


def watch_and_import_slices(
    input_path: str | Path,
    out_dir: str | Path,
    asset_id: str,
    *,
    poll_sec: float = 0.12,
    max_rebuilds: int = 0,
    **import_kwargs: Any,
) -> int:
    """Hot-reload watcher (`cli.py import-slices --watch`) rebuilding `.vsvox` + `.vsvox.json` in ~15-30 ms."""
    asset_id = _validate_safe_asset_id(asset_id)
    src = Path(input_path)
    dest_dir = Path(out_dir).expanduser().resolve()
    out_vs = (dest_dir / f"{asset_id}.vsvox").resolve()
    out_manifest = (dest_dir / f"{asset_id}.vsvox.json").resolve()
    if not out_vs.is_relative_to(dest_dir) or not out_manifest.is_relative_to(dest_dir):
        raise ValueError(f"Refusing slice output outside out_dir: {asset_id!r}")
    dest_dir.mkdir(parents=True, exist_ok=True)

    def _snapshot_mtimes() -> dict[str, int]:
        if src.is_file():
            files = [src]
            for suf in _SIDECAR_SUFFIXES:
                cand = src.parent / f"{src.stem}{suf}.png"
                if cand.is_file():
                    files.append(cand)
        else:
            files = sorted(src.glob("*.png")) + sorted(src.glob("*.json"))
        snap: dict[str, int] = {}
        for f in files:
            try:
                snap[str(f)] = f.stat().st_mtime_ns
            except OSError:
                pass
        return snap

    rebuilds = 0
    prev_snap: dict[str, int] | None = None
    try:
        while True:
            cur_snap = _snapshot_mtimes()
            if prev_snap is None or cur_snap != prev_snap:
                t0 = time.perf_counter()
                try:
                    payload, info = import_slices_to_vsvox(src, asset_id=asset_id, **import_kwargs)
                    write_vsvox_file(out_vs, payload)
                    write_vsvox_manifest(out_vs, payload)
                    ms = (time.perf_counter() - t0) * 1000.0
                    rebuilds += 1
                    print(
                        f"[import-slices --watch] #{rebuilds} {out_vs.name} "
                        f"({len(payload):,} B, {info['frames']} frames, {ms:.1f} ms)",
                        flush=True,
                    )
                except Exception as exc:
                    print(f"[import-slices --watch] rebuild error: {exc}", flush=True)
                prev_snap = cur_snap
                if max_rebuilds > 0 and rebuilds >= max_rebuilds:
                    break
            time.sleep(max(0.02, float(poll_sec)))
    except KeyboardInterrupt:
        pass
    return rebuilds
