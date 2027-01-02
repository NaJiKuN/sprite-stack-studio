"""FastAPI v2 Router: CSG Body-Plan Builder, Mode Grid-Snap Refinement, Look-Round 6-Pass Audit, & Asset Validation."""

from __future__ import annotations

import base64
import copy
import io
import json
import math
import shutil
import struct
import time
import uuid
import zlib
from pathlib import Path
from typing import Any
from urllib.parse import quote

import numpy as np
from fastapi import APIRouter, HTTPException, Request
from PIL import Image, UnidentifiedImageError

from engine import aesthetic_qa as engine_aes
from engine import agent_loop as engine_agent
from engine import csg_voxel as engine_csg
from engine import distance_field as engine_df
from engine import doc_router as engine_doc_router
from engine import image_safety as engine_image_safety
from engine import inverse_ref as engine_inv
from engine import maps as engine_maps
from engine import materials as engine_materials
from engine import mesh_voxelizer as engine_mv
from engine import palette as engine_palette
from engine import ply_dsl as engine_ply
from engine import presets as engine_presets
from engine import roster_builder as engine_roster
from engine import splitter as engine_splitter
from engine import types as engine_types
from engine import vox_importer as engine_vox
from engine import vsvox as engine_vsvox

from .security import (
    EXPORTS_DIR,
    STUDIO_ROOT,
    close_uploads,
    parse_bool_field,
    parse_float_field,
    parse_int_field,
    parse_json_field,
    parse_json_or_form,
    pil_to_data_url,
    png_bytes_to_data_url,
    safe_rel_path,
    safe_resolve_path,
    sanitize_id,
)

router = APIRouter(prefix="/api/v2", tags=["csg-ref"])

_VSVOX_DECODE_EXCS = (ValueError, EOFError, KeyError, struct.error, zlib.error)
_IMAGE_DECODE_EXCS = (UnidentifiedImageError, Image.DecompressionBombError, ValueError, OSError)
_MAX_UPLOAD_BYTES = 64 * 1024 * 1024


async def _read_upload_capped(up: Any, max_bytes: int = _MAX_UPLOAD_BYTES) -> bytes:
    buf = bytearray()
    while True:
        chunk = await up.read(1024 * 1024)
        if not chunk:
            break
        buf.extend(chunk)
        if len(buf) > max_bytes:
            raise HTTPException(
                status_code=413,
                detail=f"Uploaded file exceeds maximum allowed size ({max_bytes // (1024 * 1024)} MiB)",
            )
    return bytes(buf)


def _render_preview_png_b64(parts: list[engine_csg.CompiledCsgPart], canonical_dz: float = 1.0, elev_deg: float = 42.8) -> str:
    if not parts:
        return pil_to_data_url(Image.new("RGBA", (64, 64), (16, 19, 24, 255)))
    cb = engine_inv.camera_basis_vs(45.0, elev_deg)
    pts: list[np.ndarray] = []
    for cp in parts:
        if not cp.occ.any():
            continue
        cz, cy, cx = np.nonzero(cp.occ)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * float(canonical_dz)
        wx = cp.world_pos_vs[0] + cw * lx - sw * ly
        wy = cp.world_pos_vs[1] + sw * lx + cw * ly
        wz = cp.world_pos_vs[2] + lz
        pts.append(np.stack((wx, wy, wz), axis=-1))
    if not pts:
        return pil_to_data_url(Image.new("RGBA", (64, 64), (16, 19, 24, 255)))
    ap = np.concatenate(pts, axis=0)
    sx_a = ap @ cb["right"]
    sy_a = ap @ cb["up"]
    pad = 6
    cx_px = float(math.ceil(-float(sx_a.min()) + pad))
    cy_px = float(math.ceil(float(sy_a.max()) + pad))
    W = max(32, int(math.ceil(cx_px + float(sx_a.max()) + pad)))
    H = max(32, int(math.ceil(cy_px - float(sy_a.min()) + pad)))
    rend = engine_inv.render_parts_orthographic_dda(
        parts, canvas_hw=(H, W), yaw_deg=45.0, elev_deg=elev_deg,
        canonical_dz=canonical_dz, screen_center_xy=(cx_px, cy_px), shaded=True,
    )
    rgba = rend.get("rgba")
    if rgba is None:
        return pil_to_data_url(Image.new("RGBA", (W, H), (16, 19, 24, 255)))
    im = Image.fromarray(rgba, mode="RGBA")
    if max(W, H) < 128:
        scale_up = max(1, min(4, 160 // max(W, H)))
        im = im.resize((W * scale_up, H * scale_up), Image.Resampling.NEAREST)
    return pil_to_data_url(im)


def _raise_if_unsafe_validation(val: dict[str, Any]) -> None:
    unsafe_errs = [str(e) for e in (val.get("errors") or []) if str(e).startswith("Unsafe ")]
    if unsafe_errs:
        raise HTTPException(
            status_code=400,
            detail={"message": unsafe_errs[0], "errors": unsafe_errs},
        )


@router.post("/csg/build")
async def api_v2_csg_build(request: Request) -> dict[str, Any]:
    body, files = await parse_json_or_form(request)
    try:
        return await _handle_csg_build(body)
    finally:
        await close_uploads(files)


async def _handle_csg_build(body: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()

    body_plan = body.get("body_plan")
    raw_spec = body.get("spec") if body.get("spec") is not None else body.get("csg_spec")
    if raw_spec is not None:
        raw_spec = parse_json_field(raw_spec, "spec")
    overrides = copy.deepcopy(body.get("overrides")) if isinstance(body.get("overrides"), dict) else {}

    if body.get("asset_id"):
        overrides.setdefault("asset_id", str(body["asset_id"]))
    if body.get("palette"):
        overrides.setdefault("palette", body["palette"])
    scale_val = parse_float_field(body.get("scale"), "scale", None, min_val=0.25, max_val=4.0, allow_none=True)
    if scale_val is not None:
        overrides["scale"] = scale_val
    surf_pat = body.get("surface_patterns")
    if surf_pat is not None:
        overrides["surface_patterns"] = surf_pat

    if body_plan:
        try:
            spec = engine_csg.build_csg_from_body_plan(str(body_plan), overrides=overrides or None)
        except (KeyError, ValueError) as exc:
            raise HTTPException(status_code=400, detail=f"Invalid body_plan '{body_plan}': {exc}") from exc
    elif isinstance(raw_spec, dict):
        spec = copy.deepcopy(raw_spec)
        if body.get("asset_id"):
            spec["asset_id"] = str(body["asset_id"])
    elif isinstance(body.get("parts"), list) and body.get("schema"):
        spec = copy.deepcopy(body)
    else:
        raise HTTPException(status_code=400, detail="Provide either 'body_plan' or a valid 'vscsg/1'/'vscsg/2' 'spec'")

    val = engine_csg.csg_validate(spec)
    if not val["ok"]:
        raise HTTPException(status_code=400, detail={"message": "Invalid CSG spec", "validation": val})

    preset_name = str(body.get("preset", "armor"))
    preset = copy.deepcopy(engine_presets.get_default_preset(preset_name))
    ao_strength = parse_float_field(
        body.get("ao_strength"), "ao_strength", float(preset.get("ao_strength", 0.35)), min_val=0.0, max_val=2.0
    )
    assert ao_strength is not None
    seed_val = parse_int_field(body.get("surface_pattern_seed"), "surface_pattern_seed", 1)

    try:
        bundle = engine_csg.compile_csg_spec(spec, drop_floating=bool(body.get("drop_floating", False)), strict=True)
        # Apply procedural surface patterns when explicitly requested on raw spec
        if not body_plan and surf_pat:
            pat_names = surf_pat if isinstance(surf_pat, (list, tuple)) else ("panel_seams", "rivet_trim", "bayer_weathering")
            pal_cols = bundle.get("palette") or engine_palette.resolve_active_palette_colors(preset) or None
            for pi, cp in enumerate(bundle["parts"]):
                engine_csg.apply_procedural_surface_pattern(
                    cp, patterns=pat_names, palette_colors=pal_cols, max_delta_l=0.07, seed=seed_val + pi * 17
                )
        vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
            bundle, ao_strength=ao_strength, precompute_df="on", has_true_underside=True,
        )
    except _VSVOX_DECODE_EXCS as exc:
        raise HTTPException(status_code=400, detail=f"CSG build failed: {exc}") from exc

    aid = sanitize_id(str(spec.get("asset_id") or body_plan or "csg_asset"))
    uid = uuid.uuid4().hex[:8]
    out_dir = (EXPORTS_DIR / f"v2_csg_{aid}_{uid}").resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    vs_filename = f"{aid}_{uid}.vsvox"
    try:
        vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{aid}.vsvox", vsvox_bytes)
        # Also place a flat downloadable copy in EXPORTS_DIR root for /api/download-export
        (EXPORTS_DIR / vs_filename).write_bytes(vsvox_bytes)
        manifest = engine_vsvox.write_vsvox_manifest(vs_path, vsvox_bytes)
        preview_b64 = _render_preview_png_b64(bundle["parts"], canonical_dz=float(bundle["canonical_dz"]), elev_deg=float(bundle.get("default_elev_deg", 42.8)))
    except BaseException:
        shutil.rmtree(out_dir, ignore_errors=True)
        (EXPORTS_DIR / vs_filename).unlink(missing_ok=True)
        raise

    return {
        "ok": True,
        "asset_id": aid,
        "spec": spec,
        "validation": val,
        "vsvox_path": str(vs_path),
        "vsvox_rel_path": safe_rel_path(vs_path),
        "download_url": f"/api/download-export/{quote(vs_filename)}",
        "vsvox_b64": base64.b64encode(vsvox_bytes).decode("ascii"),
        "bytes": len(vsvox_bytes),
        "manifest": manifest,
        "preview_png_b64": preview_b64,
        "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
    }


@router.post("/ref/refine")
async def api_v2_ref_refine(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_ref_refine(fields, files)
    finally:
        await close_uploads(files)


async def _handle_ref_refine(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:

    ref_up = files.get("ref_file") or files.get("ref_image") or files.get("file")
    ref_path_raw = fields.get("ref_path")
    if ref_up is not None:
        raw_bytes = await _read_upload_capped(ref_up)
        if not raw_bytes:
            raise HTTPException(status_code=400, detail="Uploaded reference image is empty")
        try:
            with engine_image_safety.open_image_safe(io.BytesIO(raw_bytes)) as im:
                raw_rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8)
        except _IMAGE_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt reference image: {exc}") from exc
        ref_stem = Path(str(ref_up.filename or "ref")).stem
    elif ref_path_raw:
        ref_p = safe_resolve_path(str(ref_path_raw), must_exist=True)
        try:
            with engine_image_safety.open_image_safe(ref_p) as im:
                raw_rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8)
        except _IMAGE_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt reference image: {exc}") from exc
        ref_stem = ref_p.stem
    else:
        raise HTTPException(status_code=400, detail="Missing reference image ('ref_file'/'ref_image'/'file' or 'ref_path')")

    mode_grid_snap = parse_bool_field(fields.get("mode_grid_snap"), default=True)
    art_scale_raw = fields.get("art_scale")
    art_scale = (
        parse_int_field(art_scale_raw, "art_scale", 1, min_val=1, max_val=64)
        if art_scale_raw not in (None, "", "null")
        else None
    )
    yaw_deg = parse_float_field(fields.get("yaw"), "yaw", 45.0)
    assert yaw_deg is not None
    elev_deg = parse_float_field(fields.get("elev"), "elev", 42.8, min_val=5.0, max_val=89.0)
    assert elev_deg is not None
    strip_outline = str(fields.get("strip_outline", "auto"))
    max_carve = parse_int_field(fields.get("max_carve"), "max_carve", 2, min_val=0, max_val=16)
    mirror_x = parse_bool_field(fields.get("mirror_x"), default=True)
    aid = sanitize_id(str(fields.get("asset_id") or ref_stem))

    spec_raw = fields.get("spec_json") if fields.get("spec_json") is not None else fields.get("spec")
    parsed_spec: dict[str, Any] | None = None
    if spec_raw:
        spec_val = parse_json_field(spec_raw, "spec_json")
        if not isinstance(spec_val, dict):
            raise HTTPException(status_code=400, detail="Field 'spec_json' must decode to a JSON object")
        val = engine_csg.csg_validate(spec_val)
        if not val["ok"]:
            raise HTTPException(status_code=400, detail={"message": "Invalid CSG spec", "validation": val})
        parsed_spec = spec_val

    scale_info = (
        {"scale": art_scale, "phase_y": 0, "phase_x": 0, "mean_block_std": 0.0}
        if (art_scale is not None and art_scale >= 1)
        else engine_inv.detect_pixel_art_scale(raw_rgba)
    )
    try:
        if mode_grid_snap:
            snapped_rgba = engine_inv.snap_reference_grid_mode(
                raw_rgba, scale=int(scale_info["scale"]),
                phase_y=int(scale_info["phase_y"]), phase_x=int(scale_info["phase_x"]),
            )
            norm = engine_inv.normalize_reference_image(
                snapped_rgba, art_scale=1, yaw_deg=yaw_deg, elev_deg=elev_deg, strip_outline=strip_outline,
            )
        else:
            snapped_rgba = raw_rgba
            norm = engine_inv.normalize_reference_image(
                raw_rgba, art_scale=art_scale, yaw_deg=yaw_deg, elev_deg=elev_deg, strip_outline=strip_outline,
            )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=f"Invalid reference image: {exc}") from exc

    snapped_im = Image.fromarray(norm["rgba"], mode="RGBA")
    snapped_b64 = pil_to_data_url(snapped_im)

    resp: dict[str, Any] = {
        "ok": True,
        "asset_id": aid,
        "mode_grid_snap": mode_grid_snap,
        "grid_snap": {
            **scale_info,
            "tight_size_hw": list(norm["tight_size_hw"]),
        },
        "snapped_png_b64": snapped_b64,
    }

    # Optional full model/CSG refinement if model_file, model_path, or spec_json is provided
    model_up = files.get("model_file")
    model_path_raw = fields.get("model_path") or fields.get("vsvox_path")
    if model_up is None and not model_path_raw and parsed_spec is None:
        return resp

    uid = uuid.uuid4().hex[:8]
    out_dir = (EXPORTS_DIR / f"v2_ref_{aid}_{uid}").resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    flat_name = f"{aid}_ref_{uid}.vsvox"
    try:
        preset = copy.deepcopy(engine_presets.get_default_preset(str(fields.get("preset", "armor"))))
        ref_rgba = norm["rgba"]
        ref_alpha = norm["alpha"]

        if parsed_spec is not None:
            spec = parsed_spec
            val = engine_csg.csg_validate(spec)
            try:
                bundle = engine_csg.compile_csg_spec(spec, strict=True)
            except _VSVOX_DECODE_EXCS as exc:
                raise HTTPException(status_code=400, detail=f"Invalid CSG spec: {exc}") from exc
            can_dz = float(bundle["canonical_dz"])
            pose = engine_inv.register_pose_huber_chamfer(
                bundle["parts"], ref_alpha, canonical_dz=can_dz, init_yaw_deg=yaw_deg, init_elev_deg=elev_deg,
            )
            fit_res = engine_inv.fit_csg_spec_to_reference(
                spec, ref_rgba, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                screen_center_xy=pose["screen_center_xy"],
            )
            bundle = fit_res["compiled"]
            delight_meta = engine_inv.delight_and_project_albedo(
                bundle["parts"], ref_rgba, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                screen_center_xy=fit_res["screen_center_xy"], canonical_dz=can_dz,
                ao_strength=float(preset.get("ao_strength", 0.35)), use_csg_tags=True,
            )
            sheet, audit = engine_inv.build_critic_sheet_and_audit(
                bundle["parts"], ref_rgba, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                screen_center_xy=fit_res["screen_center_xy"], canonical_dz=can_dz,
                sun_dir_w=delight_meta["sun_dir"], csg_validation=val,
            )
            vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(bundle, precompute_df="on", has_true_underside=True)
        else:
            if model_up is not None:
                ext = Path(str(model_up.filename or "model.vsvox")).suffix.lower() or ".vsvox"
                src_p = out_dir / f"input{ext}"
                src_p.write_bytes(await _read_upload_capped(model_up))
            else:
                src_p = safe_resolve_path(str(model_path_raw), must_exist=True)
                ext = src_p.suffix.lower()

            can_dz = 1.0
            if ext == ".vsvox":
                try:
                    dec = engine_vsvox.decode_vsvox(src_p.read_bytes(), build_gpu_grids=True)
                except _VSVOX_DECODE_EXCS as exc:
                    raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox model: {exc}") from exc
                p0 = dec["parts"][0]
                occ = np.asarray(p0["occ"], dtype=bool)
                Zp, Dp, Wp = occ.shape
                base_rgb = np.zeros((Zp, Dp, Wp, 3), dtype=np.uint8)
                base_rgb[occ] = np.asarray(p0.get("interior_rgb", (140, 140, 140)), dtype=np.uint8)
                em_raw = np.zeros((Zp, Dp, Wp), dtype=np.float32)
                sc = np.argwhere(engine_df.extract_skin_mask(occ))
                if sc.shape[0] > 0:
                    base_rgb[sc[:, 0], sc[:, 1], sc[:, 2]] = np.asarray(p0["skin_tex0_rgb"], dtype=np.uint8)[: sc.shape[0]]
                    em_raw[sc[:, 0], sc[:, 1], sc[:, 2]] = (np.asarray(p0["skin_tex1_rgba"], dtype=np.uint8)[: sc.shape[0], 2] & 0x0F).astype(np.float32) / 15.0
                can_dz = float(dec.get("canonical_dz", 1.0))
            elif ext == ".vox":
                try:
                    vx = engine_vox.load_vox_volume(src_p, target_footprint_px=0, quality="bake", mirror_x=False)
                except _VSVOX_DECODE_EXCS as exc:
                    raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vox model: {exc}") from exc
                occ = np.asarray(vx["occ"], dtype=bool)
                base_rgb = np.asarray(vx["base_rgb"], dtype=np.uint8)
                em_raw = np.asarray(vx.get("emissive_override", np.zeros(occ.shape, dtype=np.float32)), dtype=np.float32)
            elif ext in (".glb", ".obj"):
                try:
                    mesh_dict, _ = engine_mv.load_mesh_parts(src_p)
                except (*_VSVOX_DECODE_EXCS, OSError) as exc:
                    raise HTTPException(status_code=400, detail=f"Invalid or corrupt mesh model: {exc}") from exc
                verts_list = [v for (v, _f) in mesh_dict.values() if v.size]
                if not verts_list:
                    raise HTTPException(status_code=400, detail="Mesh contains no geometry")
                all_v = np.concatenate(verts_list, axis=0)
                wmin, wmax = all_v.min(axis=0), all_v.max(axis=0)
                span = np.maximum(wmax - wmin, 1e-4)
                max_s = float(span.max())
                W = max(8, int(round(36.0 * span[0] / max_s)))
                D = max(8, int(round(36.0 * span[1] / max_s)))
                Z = max(6, int(round(36.0 * span[2] / max_s)))
                occ = np.zeros((Z, D, W), dtype=bool)
                for verts, faces in mesh_dict.values():
                    if verts.size and faces.size:
                        occ |= engine_mv.voxelize_mesh_to_grid(verts, faces, wmin, wmax, (Z, D, W))
                base_rgb = np.full((Z, D, W, 3), 140, dtype=np.uint8)
                em_raw = np.zeros((Z, D, W), dtype=np.float32)
            else:
                raise HTTPException(status_code=400, detail=f"Unsupported model extension '{ext}'")

            Z, D, W = occ.shape
            x_sym = engine_inv.estimate_symmetry_x(occ)
            cp = engine_csg.CompiledCsgPart(
                part_id="base_hull", parent_id=None, parent_idx=-1,
                occ=occ.copy(), rgb=base_rgb.copy(), albedo_ao_rgb=None,
                color_tag_ids=np.zeros((Z, D, W), dtype=np.int16), color_tag_names=["mesh"],
                team_mask=np.zeros((Z, D, W), dtype=np.float32), emissive_mask=em_raw.copy(),
                material_ids=np.full((Z, D, W), -1, dtype=np.int16),
                pivot_xyz=(float(x_sym), float(D) * 0.5, 0.0), attach_xyz=(0.0, 0.0, 0.0), mirror_x=mirror_x,
            )
            parts_work = [cp]
            pose = engine_inv.register_pose_huber_chamfer(
                parts_work, ref_alpha, canonical_dz=can_dz, init_yaw_deg=yaw_deg, init_elev_deg=elev_deg,
            )
            if max_carve > 0:
                engine_inv.apply_per_part_stereo_carve(
                    parts_work, ref_alpha, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                    screen_center_xy=pose["screen_center_xy"], canonical_dz=can_dz, max_carve_depth=max_carve,
                )
            delight_meta = engine_inv.delight_and_project_albedo(
                parts_work, ref_rgba, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                screen_center_xy=pose["screen_center_xy"], canonical_dz=can_dz,
                ao_strength=float(preset.get("ao_strength", 0.35)), use_csg_tags=False,
            )
            sheet, audit = engine_inv.build_critic_sheet_and_audit(
                parts_work, ref_rgba, yaw_deg=float(pose["yaw_deg"]), elev_deg=float(pose["elev_deg"]),
                screen_center_xy=pose["screen_center_xy"], canonical_dz=can_dz, sun_dir_w=delight_meta["sun_dir"],
            )
            vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
                {"parts": parts_work, "canonical_dz": can_dz, "default_elev_deg": elev_deg, "palette": [], "sockets": []},
                precompute_df="on", has_true_underside=True,
            )

        vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{aid}.vsvox", vsvox_bytes)
        (EXPORTS_DIR / flat_name).write_bytes(vsvox_bytes)
        manifest = engine_vsvox.write_vsvox_manifest(vs_path, vsvox_bytes)
        sheet.save(out_dir / f"{aid}_critic_sheet.png")
    except BaseException:
        shutil.rmtree(out_dir, ignore_errors=True)
        (EXPORTS_DIR / flat_name).unlink(missing_ok=True)
        raise

    resp.update({
        "critic_sheet_b64": pil_to_data_url(sheet),
        "diff_audit": audit,
        "vsvox_path": str(vs_path),
        "vsvox_rel_path": safe_rel_path(vs_path),
        "download_url": f"/api/download-export/{quote(flat_name)}",
        "manifest": manifest,
    })
    return resp


@router.post("/ref/look-round")
async def api_v2_look_round(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_look_round(fields, files)
    finally:
        await close_uploads(files)


async def _handle_look_round(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    vsvox_up = files.get("vsvox_file") or files.get("file")
    vsvox_path_raw = fields.get("vsvox_path")
    spec_raw = fields.get("spec_json") if fields.get("spec_json") is not None else fields.get("spec")

    yaw_deg = parse_float_field(fields.get("yaw"), "yaw", 45.0)
    assert yaw_deg is not None
    elev_deg = parse_float_field(fields.get("elev"), "elev", None, min_val=5.0, max_val=89.0, allow_none=True)

    aid_hint = fields.get("asset_id")
    work_dir = (EXPORTS_DIR / f"v2_look_round_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        if vsvox_up is not None:
            raw_bytes = await _read_upload_capped(vsvox_up)
            if not raw_bytes:
                raise HTTPException(status_code=400, detail="Uploaded .vsvox file is empty")
            aid = sanitize_id(str(aid_hint or Path(str(vsvox_up.filename or "asset")).stem))
            src_obj: Any = work_dir / f"{aid}.vsvox"
            src_obj.write_bytes(raw_bytes)
        elif vsvox_path_raw:
            src_obj = safe_resolve_path(str(vsvox_path_raw), must_exist=True)
            aid = sanitize_id(str(aid_hint or src_obj.stem))
        elif spec_raw is not None:
            spec = parse_json_field(spec_raw, "spec_json")
            if not isinstance(spec, dict):
                raise HTTPException(status_code=400, detail="Field 'spec_json' must decode to a JSON object")
            val = engine_csg.csg_validate(spec)
            if not val["ok"]:
                raise HTTPException(status_code=400, detail={"message": "Invalid CSG spec", "validation": val})
            src_obj = spec
            aid = sanitize_id(str(aid_hint or spec.get("asset_id") or "csg_asset"))
        elif isinstance(fields.get("parts"), list) and fields.get("schema"):
            src_obj = dict(fields)
            aid = sanitize_id(str(aid_hint or fields.get("asset_id") or "csg_asset"))
        else:
            raise HTTPException(status_code=400, detail="Provide 'vsvox_path', 'vsvox_file', or 'spec'")

        try:
            res = engine_inv.render_look_round_strip(
                src_obj, work_dir, yaw_deg=yaw_deg, elev_deg=elev_deg, asset_id=aid,
            )
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt asset for look-round: {exc}") from exc
        strip_bytes = Path(res["strip_path"]).read_bytes()
        return {
            "ok": True,
            "asset_id": res["asset_id"],
            "strip_path": res["strip_path"],
            "audit_path": res["audit_path"],
            "strip_png_b64": png_bytes_to_data_url(strip_bytes),
            "audit": res["audit"],
        }
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.post("/validate-asset")
async def api_v2_validate_asset(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_validate_asset(fields, files)
    finally:
        await close_uploads(files)


async def _handle_validate_asset(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    role = str(fields.get("role", "any")).lower()
    vsvox_up = files.get("vsvox_file") or files.get("file")
    vsvox_path_raw = fields.get("vsvox_path")

    tmp_dir: Path | None = None
    if vsvox_up is not None:
        raw_bytes = await _read_upload_capped(vsvox_up)
        if not raw_bytes:
            raise HTTPException(status_code=400, detail="Uploaded .vsvox file is empty")
        uid = uuid.uuid4().hex[:8]
        tmp_dir = (EXPORTS_DIR / f"v2_val_{uid}").resolve()
        tmp_dir.mkdir(parents=True, exist_ok=True)
        tmp_p = tmp_dir / f"{sanitize_id(Path(str(vsvox_up.filename or 'asset')).stem)}.vsvox"
        tmp_p.write_bytes(raw_bytes)
        target_p = tmp_p
    elif vsvox_path_raw:
        target_p = safe_resolve_path(str(vsvox_path_raw), must_exist=True)
    else:
        raise HTTPException(status_code=400, detail="Provide 'vsvox_path' or 'vsvox_file'")

    try:
        return engine_roster.validate_vsvox_file(target_p, role=role)
    except _VSVOX_DECODE_EXCS as exc:
        raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
    finally:
        if tmp_dir is not None:
            shutil.rmtree(tmp_dir, ignore_errors=True)


@router.post("/ply/build")
async def api_v2_ply_build(request: Request) -> dict[str, Any]:
    body, files = await parse_json_or_form(request)
    try:
        return await _handle_ply_build(body)
    finally:
        await close_uploads(files)


async def _handle_ply_build(body: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()

    raw_spec = body.get("spec") if body.get("spec") is not None else body.get("ply_spec")
    if raw_spec is not None:
        raw_spec = parse_json_field(raw_spec, "spec")
    if isinstance(raw_spec, dict):
        spec = copy.deepcopy(raw_spec)
    elif isinstance(body.get("parts"), list) and body.get("schema") == engine_ply.PLY_SCHEMA:
        spec = copy.deepcopy(body)
    else:
        raise HTTPException(status_code=400, detail="Provide a valid 'vsply/1' 'spec'")

    if body.get("asset_id"):
        spec["asset_id"] = str(body["asset_id"])

    val = engine_ply.ply_validate(spec)
    if not val["ok"]:
        raise HTTPException(status_code=400, detail={"message": "Invalid PLY spec", "validation": val})

    preset_name = str(body.get("preset", "armor"))
    preset = copy.deepcopy(engine_presets.get_default_preset(preset_name))
    ao_strength = parse_float_field(
        body.get("ao_strength"), "ao_strength", float(preset.get("ao_strength", 0.35)), min_val=0.0, max_val=2.0
    )
    assert ao_strength is not None
    aid = sanitize_id(str(spec.get("asset_id") or "ply_asset"))
    uid = uuid.uuid4().hex[:8]
    out_dir = (EXPORTS_DIR / f"v2_ply_{aid}_{uid}").resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    vs_filename = f"{aid}_{uid}.vsvox"
    try:
        try:
            built = engine_ply.build_vsvox_from_ply(
                spec,
                out_dir=str(out_dir),
                asset_id=aid,
                ao_strength=ao_strength,
                precompute_df="on",
                has_true_underside=True,
                drop_floating=bool(body.get("drop_floating", False)),
                strict=True,
            )
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"PLY build failed: {exc}") from exc
        (EXPORTS_DIR / vs_filename).write_bytes(built["vsvox_bytes"])
        bundle = built["bundle"]
        preview_b64 = _render_preview_png_b64(
            bundle["parts"],
            canonical_dz=float(bundle["canonical_dz"]),
            elev_deg=float(bundle.get("default_elev_deg", 42.8)),
        )
    except BaseException:
        shutil.rmtree(out_dir, ignore_errors=True)
        (EXPORTS_DIR / vs_filename).unlink(missing_ok=True)
        raise

    return {
        "ok": True,
        "schema": engine_ply.PLY_SCHEMA,
        "asset_id": aid,
        "spec": spec,
        "validation": bundle["validation"],
        "diagnostics": built["diagnostics"],
        "errors": built["errors"],
        "warnings": built["warnings"],
        "vsvox_path": built["vsvox_path"],
        "vsvox_rel_path": safe_rel_path(Path(built["vsvox_path"])),
        "download_url": f"/api/download-export/{quote(vs_filename)}",
        "vsvox_b64": base64.b64encode(built["vsvox_bytes"]).decode("ascii"),
        "bytes": built["bytes"],
        "manifest": built["manifest"],
        "preview_png_b64": preview_b64,
        "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
    }


@router.post("/llm/author-check")
async def api_v2_llm_author_check(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_llm_author_check(fields, files)
    finally:
        await close_uploads(files)


def _compile_spec_to_vsvox(
    spec: dict[str, Any],
    out_dir: Path,
    aid: str,
    *,
    ao_strength: float,
    drop_floating: bool,
) -> tuple[Path, list[dict[str, Any]]]:
    schema = str(spec.get("schema") or "vscsg/2")
    if schema == engine_ply.PLY_SCHEMA:
        built = engine_ply.build_vsvox_from_ply(
            spec, out_dir=str(out_dir), asset_id=aid,
            ao_strength=ao_strength, drop_floating=drop_floating, strict=True,
        )
        return Path(built["vsvox_path"]), list(built["diagnostics"])
    bundle = engine_csg.compile_csg_spec(spec, drop_floating=drop_floating, strict=True)
    vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
        bundle, ao_strength=ao_strength, precompute_df="on", has_true_underside=True,
    )
    vp = engine_vsvox.write_vsvox_file(out_dir / f"{aid}.vsvox", vsvox_bytes)
    engine_vsvox.write_vsvox_manifest(vp, vsvox_bytes)
    return vp, []


def _run_self_repair_for_author_check(
    spec_obj: dict[str, Any],
    work_dir: Path,
    aid: str,
    *,
    role: str,
    biome: str | None,
    yaw_deg: float,
    elev_deg: float | None,
    ao_strength: float,
    drop_floating: bool,
    before_score: float | None,
    before_strip_b64: str | None,
) -> dict[str, Any]:
    rep = engine_agent.auto_repair_spec(spec_obj, role=role)
    applied = bool(rep.get("changed", False))
    repaired_spec = rep.get("repaired_spec")
    after_ok = bool(rep.get("after_ok", False))
    after_score: float | None = before_score
    after_strip_b64: str | None = before_strip_b64

    if applied and isinstance(repaired_spec, dict):
        repaired_dir = (work_dir / "repaired").resolve()
        repaired_dir.mkdir(parents=True, exist_ok=True)
        try:
            rep_vsvox, _ = _compile_spec_to_vsvox(
                repaired_spec, repaired_dir, aid,
                ao_strength=ao_strength, drop_floating=drop_floating,
            )
            rep_lr = engine_inv.render_look_round_strip(
                str(rep_vsvox), repaired_dir, yaw_deg=yaw_deg, elev_deg=elev_deg, asset_id=aid,
            )
            after_strip_b64 = png_bytes_to_data_url(Path(rep_lr["strip_path"]).read_bytes())
            rep_aes = engine_aes.audit_asset_aesthetics(
                rep_vsvox, biome=(biome or "temperate"), role=role,
            )
            after_score = rep_aes["aesthetic_score"]
        except (*_VSVOX_DECODE_EXCS, OSError, KeyError):
            after_ok = False
            after_score = None
            after_strip_b64 = None
        finally:
            shutil.rmtree(repaired_dir, ignore_errors=True)

    return {
        "applied": applied,
        "before_ok": bool(rep.get("before_ok", False)),
        "after_ok": after_ok,
        "patches": list(rep.get("patch_log") or []),
        "before_score": before_score,
        "after_score": after_score,
        "before_strip_png_b64": before_strip_b64,
        "after_strip_png_b64": after_strip_b64,
        "repaired_spec": repaired_spec,
    }


async def _handle_llm_author_check(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    t0 = time.perf_counter()
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_author_check_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        role = str(fields.get("role", "any")).lower()
        yaw_deg = parse_float_field(fields.get("yaw"), "yaw", 45.0)
        assert yaw_deg is not None
        elev_deg = parse_float_field(fields.get("elev"), "elev", None, min_val=5.0, max_val=89.0, allow_none=True)
        preset = copy.deepcopy(engine_presets.get_default_preset(str(fields.get("preset", "armor"))))
        ao_strength = parse_float_field(
            fields.get("ao_strength"), "ao_strength", float(preset.get("ao_strength", 0.35)), min_val=0.0, max_val=2.0
        )
        assert ao_strength is not None
        drop_floating = parse_bool_field(fields.get("drop_floating"), default=False)
        auto_repair = parse_bool_field(fields.get("auto_repair"), default=False)

        raw_biome = fields.get("biome")
        biome: str | None = None
        if raw_biome is not None:
            if not isinstance(raw_biome, str):
                raise HTTPException(status_code=400, detail="Field 'biome' must be a string")
            biome_key = raw_biome.strip().lower()
            if biome_key:
                if biome_key not in engine_aes.BIOME_ALIASES:
                    valid_biomes = ", ".join(sorted(engine_aes.BIOME_ALIASES.keys()))
                    raise HTTPException(
                        status_code=400,
                        detail=f"Invalid biome '{raw_biome}'. Expected one of: {valid_biomes}",
                    )
                biome = engine_aes.BIOME_ALIASES[biome_key]

        vsvox_up = files.get("vsvox_file") or files.get("file")
        vsvox_path_raw = fields.get("vsvox_path")
        spec_raw = fields.get("spec_json")
        if spec_raw is None:
            spec_raw = fields.get("spec")
        if spec_raw is None:
            spec_raw = fields.get("ply_spec")
        if spec_raw is None:
            spec_raw = fields.get("csg_spec")
        diagnostics: list[dict[str, Any]] = []
        source_schema = "vsvox"
        spec_for_repair: dict[str, Any] | None = None

        if vsvox_up is not None:
            aid = sanitize_id(str(fields.get("asset_id") or Path(str(vsvox_up.filename or "asset")).stem))
            vsvox_path = work_dir / f"{aid}.vsvox"
            raw_bytes = await _read_upload_capped(vsvox_up)
            if not raw_bytes:
                raise HTTPException(status_code=400, detail="Uploaded .vsvox file is empty")
            vsvox_path.write_bytes(raw_bytes)
            try:
                engine_vsvox.write_vsvox_manifest(vsvox_path, raw_bytes)
            except _VSVOX_DECODE_EXCS as exc:
                raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
        elif vsvox_path_raw:
            vsvox_path = safe_resolve_path(str(vsvox_path_raw), must_exist=True)
            aid = sanitize_id(str(fields.get("asset_id") or vsvox_path.stem))
        else:
            if spec_raw is not None:
                spec = parse_json_field(spec_raw, "spec_json")
                if not isinstance(spec, dict):
                    raise HTTPException(status_code=400, detail="Field 'spec_json' must decode to a JSON object")
            elif isinstance(fields.get("parts"), list) and fields.get("schema"):
                spec = dict(fields)
            else:
                raise HTTPException(status_code=400, detail="Provide 'spec', 'vsvox_path', or 'vsvox_file'")

            spec_for_repair = copy.deepcopy(spec)
            source_schema = str(spec.get("schema") or "vscsg/2")
            aid = sanitize_id(str(fields.get("asset_id") or spec.get("asset_id") or "asset"))
            if source_schema == engine_ply.PLY_SCHEMA:
                val = engine_ply.ply_validate(spec)
                if not val["ok"]:
                    _raise_if_unsafe_validation(val)
                    val_diags = engine_roster.attach_repair_hints(list(val["diagnostics"]))
                    hints: list[str] = []
                    for d in val_diags:
                        h = str(d.get("repair_hint") or "").strip()
                        if h and h not in hints:
                            hints.append(h)
                    fail_resp: dict[str, Any] = {
                        "ok": False,
                        "asset_id": aid,
                        "source_schema": source_schema,
                        "errors": val["errors"],
                        "warnings": val["warnings"],
                        "diagnostics": val_diags,
                        "repair_hints": hints,
                        "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
                    }
                    if auto_repair:
                        fail_resp["self_repair"] = _run_self_repair_for_author_check(
                            spec_for_repair, work_dir, aid,
                            role=role, biome=biome, yaw_deg=yaw_deg, elev_deg=elev_deg,
                            ao_strength=ao_strength, drop_floating=drop_floating,
                            before_score=None, before_strip_b64=None,
                        )
                        fail_resp["elapsed_ms"] = round((time.perf_counter() - t0) * 1000.0, 2)
                    shutil.rmtree(work_dir, ignore_errors=True)
                    return fail_resp
                try:
                    vsvox_path, diagnostics = _compile_spec_to_vsvox(
                        spec, work_dir, aid, ao_strength=ao_strength, drop_floating=drop_floating,
                    )
                except _VSVOX_DECODE_EXCS as exc:
                    if auto_repair:
                        sr = _run_self_repair_for_author_check(
                            spec_for_repair, work_dir, aid,
                            role=role, biome=biome, yaw_deg=yaw_deg, elev_deg=elev_deg,
                            ao_strength=ao_strength, drop_floating=drop_floating,
                            before_score=None, before_strip_b64=None,
                        )
                        val_diags = engine_roster.attach_repair_hints(
                            [{"code": "PLY_BUILD_ERROR", "severity": "error", "message": str(exc)}]
                        )
                        shutil.rmtree(work_dir, ignore_errors=True)
                        return {
                            "ok": False,
                            "asset_id": aid,
                            "source_schema": source_schema,
                            "errors": [f"PLY build failed: {exc}"],
                            "warnings": [],
                            "diagnostics": val_diags,
                            "repair_hints": [str(d["repair_hint"]) for d in val_diags if d.get("repair_hint")],
                            "self_repair": sr,
                            "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
                        }
                    raise HTTPException(status_code=400, detail=f"PLY build failed: {exc}") from exc
            else:
                val = engine_csg.csg_validate(spec)
                if not val["ok"]:
                    _raise_if_unsafe_validation(val)
                    val_diags = engine_roster.attach_repair_hints(
                        [{"code": "CSG_ERROR", "severity": "error", "message": e} for e in val["errors"]]
                    )
                    hints = []
                    for d in val_diags:
                        h = str(d.get("repair_hint") or "").strip()
                        if h and h not in hints:
                            hints.append(h)
                    fail_resp = {
                        "ok": False,
                        "asset_id": aid,
                        "source_schema": source_schema,
                        "errors": val["errors"],
                        "warnings": val["warnings"],
                        "diagnostics": val_diags,
                        "repair_hints": hints,
                        "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
                    }
                    if auto_repair:
                        fail_resp["self_repair"] = _run_self_repair_for_author_check(
                            spec_for_repair, work_dir, aid,
                            role=role, biome=biome, yaw_deg=yaw_deg, elev_deg=elev_deg,
                            ao_strength=ao_strength, drop_floating=drop_floating,
                            before_score=None, before_strip_b64=None,
                        )
                        fail_resp["elapsed_ms"] = round((time.perf_counter() - t0) * 1000.0, 2)
                    shutil.rmtree(work_dir, ignore_errors=True)
                    return fail_resp
                try:
                    vsvox_path, diagnostics = _compile_spec_to_vsvox(
                        spec, work_dir, aid, ao_strength=ao_strength, drop_floating=drop_floating,
                    )
                except _VSVOX_DECODE_EXCS as exc:
                    if auto_repair:
                        sr = _run_self_repair_for_author_check(
                            spec_for_repair, work_dir, aid,
                            role=role, biome=biome, yaw_deg=yaw_deg, elev_deg=elev_deg,
                            ao_strength=ao_strength, drop_floating=drop_floating,
                            before_score=None, before_strip_b64=None,
                        )
                        val_diags = engine_roster.attach_repair_hints(
                            [{"code": "CSG_BUILD_ERROR", "severity": "error", "message": str(exc)}]
                        )
                        shutil.rmtree(work_dir, ignore_errors=True)
                        return {
                            "ok": False,
                            "asset_id": aid,
                            "source_schema": source_schema,
                            "errors": [f"CSG build failed: {exc}"],
                            "warnings": [],
                            "diagnostics": val_diags,
                            "repair_hints": [str(d["repair_hint"]) for d in val_diags if d.get("repair_hint")],
                            "self_repair": sr,
                            "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
                        }
                    raise HTTPException(status_code=400, detail=f"CSG build failed: {exc}") from exc

        # Always pass the built .vsvox path so look-round runs in `vsvox_ndotl` mode!
        try:
            lr = engine_inv.render_look_round_strip(
                str(vsvox_path), work_dir, yaw_deg=yaw_deg, elev_deg=elev_deg, asset_id=aid,
            )
            strip_bytes = Path(lr["strip_path"]).read_bytes()
            val_rep = engine_roster.validate_vsvox_file(vsvox_path, role=role)
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
        aud = lr["audit"]
        ang = aud["angle_audit"]
        val_diags = list(val_rep.get("diagnostics") or [])

        lr_diags: list[dict[str, Any]] = []
        if bool(aud["baked_shadow_audit"]["warning_flagged"]):
            lr_diags.append({
                "code": "BAKED_SHADOW",
                "severity": "error",
                "message": "Look-round audit flagged baked shadow/shading in albedo.",
            })
        if bool(aud.get("oklab_l_span_warning")):
            lr_diags.append({
                "code": "LOW_OKLAB_L_SPAN",
                "severity": "warning",
                "message": f"Oklab L_span={aud.get('oklab_l_span')} is below recommended contrast threshold.",
            })
        if bool(aud.get("flat_cutout_warning")):
            lr_diags.append({
                "code": "FLAT_CUTOUT",
                "severity": "warning",
                "message": f"Flat cutout mass ratio={aud.get('flat_cutout_mass_ratio')} indicates low z-relief.",
            })
        gap28 = float(ang.get("low_angle_gap_ratio_28deg", 0.0))
        if gap28 > 0.05:
            lr_diags.append({
                "code": "LOW_ANGLE_GAP",
                "severity": "warning",
                "message": f"Low-angle (28 deg) gap ratio={gap28:.4f} exceeds 0.05 threshold.",
            })

        all_diags = engine_roster.attach_repair_hints(diagnostics + val_diags + lr_diags)
        repair_hints: list[str] = []
        for d in all_diags:
            h = str(d.get("repair_hint") or "").strip()
            if h and h not in repair_hints:
                repair_hints.append(h)

        strip_b64 = png_bytes_to_data_url(strip_bytes)
        resp: dict[str, Any] = {
            "ok": bool(val_rep.get("ok", False)) and not bool(aud["baked_shadow_audit"]["warning_flagged"]),
            "asset_id": aid,
            "source_schema": source_schema,
            "vsvox_path": str(vsvox_path),
            "strip_path": lr["strip_path"],
            "strip_png_b64": strip_b64,
            "audit_path": lr["audit_path"],
            "audit_summary": {
                "baked_mode": aud["baked_shadow_audit"]["mode"],
                "baked_warn": bool(aud["baked_shadow_audit"]["warning_flagged"]),
                "oklab_l_span": aud["oklab_l_span"],
                "orphan_speckle_ratio": aud["orphan_speckle_ratio"],
                "flat_cutout_mass_ratio": aud["flat_cutout_mass_ratio"],
                "gap28": ang["low_angle_gap_ratio_28deg"],
                "sub_draws": ang["recommended_sub_draws"],
            },
            "validation": val_rep,
            "diagnostics": all_diags,
            "repair_hints": repair_hints,
            "errors": list(val_rep.get("errors") or []),
            "warnings": list(aud.get("warnings") or []) + list(val_rep.get("warnings") or []),
            "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
        }

        aes_score: float | None = None
        if biome is not None:
            aes = engine_aes.audit_asset_aesthetics(vsvox_path, biome=biome, role=role)
            aes_score = aes["aesthetic_score"]
            resp["aesthetic_audit"] = aes
            resp["aesthetic_summary"] = aes["summary"]

        if auto_repair and spec_for_repair is not None:
            if aes_score is None:
                before_aes = engine_aes.audit_asset_aesthetics(
                    vsvox_path, biome=(biome or "temperate"), role=role,
                )
                aes_score = before_aes["aesthetic_score"]
            resp["self_repair"] = _run_self_repair_for_author_check(
                spec_for_repair, work_dir, aid,
                role=role, biome=biome, yaw_deg=yaw_deg, elev_deg=elev_deg,
                ao_strength=ao_strength, drop_floating=drop_floating,
                before_score=aes_score, before_strip_b64=strip_b64,
            )

        if biome is not None or (auto_repair and spec_for_repair is not None):
            resp["elapsed_ms"] = round((time.perf_counter() - t0) * 1000.0, 2)

        return resp
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.get("/doc-route/{topic}")
async def api_v2_doc_route(topic: str, schema_json: bool = False) -> dict[str, Any]:
    t = str(topic or "").strip().lower()
    if t == "list":
        topics = engine_doc_router.list_doc_route_topics()
        descs = engine_doc_router.DOC_ROUTE_DESCRIPTIONS
        schema_obj: dict[str, Any] | None = (
            {"topics": topics, "descriptions": dict(descs)} if schema_json else None
        )
        text = "Available doc-route topics:\n" + "\n".join(
            f"  - {k:<12} {descs[k]}" for k in topics
        )
        return {
            "ok": True,
            "topic": t,
            "schema": schema_obj,
            "text": text,
        }

    try:
        res = engine_doc_router.resolve_doc_route(t, STUDIO_ROOT)
    except ValueError as exc:
        raise HTTPException(
            status_code=400,
            detail=f"Unknown doc-route topic '{topic}'. Valid topics: {', '.join(['list', *engine_doc_router.DOC_ROUTE_TOPICS])}",
        ) from exc

    return {
        "ok": True,
        "topic": res["topic"],
        "schema": res["schema"] if schema_json else None,
        "text": res["text"],
    }
