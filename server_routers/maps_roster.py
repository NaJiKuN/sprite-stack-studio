"""FastAPI v2 Router: Deterministic Q22.10 Map Generator/Validator & Multi-Faction Roster Builder."""

from __future__ import annotations

import asyncio
import json
import math
import os
import re
import shutil
import uuid
import weakref
from pathlib import Path
from typing import Any
from urllib.parse import quote

import numpy as np
from fastapi import APIRouter, HTTPException, Request
from PIL import Image

from engine import map_builder as engine_map
from engine import roster_builder as engine_roster
from engine import tileset_exporter as engine_tileset

from .security import (
    EXPORTS_DIR,
    STUDIO_ROOT,
    UPLOADS_DIR,
    _reject_nonfinite_json,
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
    zip_directory,
)

router = APIRouter(prefix="/api/v2", tags=["maps-roster"])


def _render_map_preview_b64(map_data: dict[str, Any]) -> str:
    gw = int(map_data.get("grid_w", 129))
    gd = int(map_data.get("grid_d", 129))
    s_sz = int(map_data.get("splat_size", 128))
    heights_q10 = engine_map.decode_heights_q10_b64(
        str(map_data["heights_q10_i32_zlib_b64"]), gw * gd * 4
    ).reshape((gd, gw)).astype(np.float32) / float(engine_map.Q10_SCALE)
    splat = engine_map.decode_splat_rgba8_b64(
        str(map_data["splat_rgba8_zlib_b64"]), s_sz * s_sz * 4
    ).reshape((s_sz, s_sz, 4))

    # Colorize splat weights (R=grass/base, G=dirt/road, B=rock/cliff, A=sand/snow) + hillshade
    biome = str(map_data.get("biome", "temperate")).lower()
    palette_map = {
        "temperate": ((64, 112, 62), (126, 102, 74), (104, 110, 118), (184, 166, 118)),
        "desert": ((186, 146, 94), (154, 110, 68), (128, 96, 78), (218, 184, 126)),
        "urban_ruins": ((88, 94, 100), (118, 122, 128), (64, 70, 78), (144, 148, 152)),
        "arctic": ((196, 212, 224), (132, 146, 160), (96, 110, 128), (232, 240, 248)),
        "archipelago": ((72, 134, 78), (142, 118, 86), (110, 114, 118), (214, 198, 144)),
    }
    cols = np.asarray(palette_map.get(biome, palette_map["temperate"]), dtype=np.float32)  # (4, 3)
    w = splat.astype(np.float32) / 255.0
    w_sum = np.maximum(w.sum(axis=-1, keepdims=True), 1e-4)
    w_norm = w / w_sum
    base_rgb = np.einsum("hwc,cd->hwd", w_norm, cols)

    # Simple NW hillshade from heights_q10 resampled to s_sz x s_sz
    h_im = Image.fromarray(heights_q10, mode="F").resize((s_sz, s_sz), Image.Resampling.BILINEAR)
    h_arr = np.asarray(h_im, dtype=np.float32)
    gy, gx = np.gradient(h_arr)
    shade = np.clip(0.82 + 0.25 * (-gx - gy), 0.45, 1.22)
    water_z = float(map_data.get("water_level_q10", -1022976)) / float(engine_map.Q10_SCALE)
    rgb_u8 = np.clip(np.round(base_rgb * shade[..., None]), 0.0, 255.0).astype(np.uint8)
    underwater = h_arr < water_z
    if underwater.any():
        rgb_u8[underwater] = np.clip(
            rgb_u8[underwater] * 0.45 + np.array([28.0, 72.0, 112.0]) * 0.55, 0, 255
        ).astype(np.uint8)

    im = Image.fromarray(rgb_u8, mode="RGB")
    if s_sz < 256:
        im = im.resize((256, 256), Image.Resampling.NEAREST)
    return pil_to_data_url(im)


_BIOME_ALIASES: dict[str, str] = {
    "arid": "desert",
    "urban": "urban_ruins",
}


@router.post("/maps/generate")
async def api_v2_maps_generate(request: Request) -> dict[str, Any]:
    body, files = await parse_json_or_form(request)
    try:
        return await _handle_maps_generate(body)
    finally:
        await close_uploads(files)


async def _handle_maps_generate(body: dict[str, Any]) -> dict[str, Any]:
    raw_biome = str(body.get("biome", "temperate")).strip().lower()
    biome = _BIOME_ALIASES.get(raw_biome, raw_biome)
    if biome not in engine_map.BIOME_CONFIGS:
        raise HTTPException(status_code=400, detail=f"Unsupported biome '{raw_biome}' (expected {sorted(engine_map.BIOME_CONFIGS)})")

    players = parse_int_field(body.get("players"), "players", 2, min_val=2, max_val=8)
    seed = parse_int_field(body.get("seed"), "seed", 42)
    grid_w = parse_int_field(body.get("grid_w"), "grid_w", 129, min_val=33, max_val=513)
    if (grid_w % 2) == 0:
        raise HTTPException(status_code=400, detail=f"Field 'grid_w' must be an odd integer in [33, 513] (got {grid_w})")
    grid_d = parse_int_field(body.get("grid_d"), "grid_d", grid_w, min_val=33, max_val=513)
    if (grid_d % 2) == 0:
        raise HTTPException(status_code=400, detail=f"Field 'grid_d' must be an odd integer in [33, 513] (got {grid_d})")
    cell_size = parse_float_field(body.get("cell_size"), "cell_size", 8.0, min_val=4.0, max_val=32.0)
    assert cell_size is not None
    splat_size = parse_int_field(body.get("splat_size"), "splat_size", 128, min_val=64, max_val=512)
    map_name = sanitize_id(str(body.get("name") or f"{biome}_{players}p"))

    try:
        mdata = engine_map.generate_rts_map(
            name=map_name,
            biome=biome,
            players=players,
            seed=seed,
            grid_w=grid_w,
            grid_d=grid_d,
            cell_size=cell_size,
            splat_size=splat_size,
        )
        val = engine_map.validate_rts_map(mdata)
    except (ValueError, KeyError, TypeError) as exc:
        raise HTTPException(status_code=400, detail=f"Map generation failed: {exc}") from exc

    uid = uuid.uuid4().hex[:8]
    map_filename = f"{map_name}_{uid}.vsmap.json"
    out_path = engine_map.save_rts_map(mdata, EXPORTS_DIR / map_filename)
    preview_b64 = _render_map_preview_b64(mdata)

    map_rel_path = safe_rel_path(out_path)

    return {
        "ok": bool(val["ok"]),
        "map": mdata,
        "validation": val,
        "map_path": str(out_path),
        "map_rel_path": map_rel_path,
        "download_url": f"/api/download-export/{quote(map_filename)}",
        "preview_png_b64": preview_b64,
        "bytes": out_path.stat().st_size,
    }


@router.post("/maps/validate")
async def api_v2_maps_validate(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_maps_validate(fields, files)
    finally:
        await close_uploads(files)


_MAX_UPLOAD_BYTES = 64 * 1024 * 1024
_MAX_MAP_LOAD_BYTES = 16 * 1024 * 1024
_SAFE_PROP_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_TEMPLATE_2D_ASSETS_DIR = (STUDIO_ROOT / "adapters" / "godot" / "template_2d" / "assets").resolve()
_VS_ASSETS_DIR = (STUDIO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets").resolve()


def _finite_pos_float(val: Any, fallback: float) -> float:
    if isinstance(val, bool) or not isinstance(val, (int, float)):
        return fallback
    f = float(val)
    if not math.isfinite(f) or f <= 0.0:
        return fallback
    return f


def _compute_path_a_unit_height_vox(meta: dict[str, Any]) -> float:
    dz = _finite_pos_float(meta.get("canonical_dz", 1.0), 1.0)
    max_h = 0.0
    for part in meta.get("parts") or []:
        if not isinstance(part, dict):
            continue
        raw_spf = part.get("slices_per_frame")
        if not isinstance(raw_spf, bool) and isinstance(raw_spf, (int, float)) and int(raw_spf) > 0:
            spf = int(raw_spf)
        else:
            raw_sc = part.get("slice_count", 0)
            raw_fc = part.get("frame_count", 1)
            sc = int(raw_sc) if (not isinstance(raw_sc, bool) and isinstance(raw_sc, (int, float))) else 0
            fc = int(raw_fc) if (not isinstance(raw_fc, bool) and isinstance(raw_fc, (int, float))) else 1
            spf = sc // max(1, fc)
        raw_zo = part.get("z_offset", 0.0)
        zo = float(raw_zo) if (not isinstance(raw_zo, bool) and isinstance(raw_zo, (int, float)) and math.isfinite(float(raw_zo))) else 0.0
        h = (zo + float(spf)) * dz
        if math.isfinite(h) and h > max_h:
            max_h = h
    if max_h <= 0.0:
        return 12.0
    return round(max(1.0, min(256.0, max_h)), 3)


def _compute_vsvox_sidecar_height_vox(meta: dict[str, Any]) -> float:
    dz = _finite_pos_float(meta.get("canonical_dz", 1.0), 1.0)
    max_h = 0.0
    for part in meta.get("parts") or []:
        if not isinstance(part, dict):
            continue
        att = part.get("attach_xyz")
        gs = part.get("grid_size")
        az = (
            float(att[2])
            if isinstance(att, list) and len(att) >= 3 and not isinstance(att[2], bool) and isinstance(att[2], (int, float)) and math.isfinite(float(att[2]))
            else 0.0
        )
        gz = (
            float(gs[2])
            if isinstance(gs, list) and len(gs) >= 3 and not isinstance(gs[2], bool) and isinstance(gs[2], (int, float)) and math.isfinite(float(gs[2]))
            else 0.0
        )
        if gz <= 0.0:
            continue
        h = (az + gz) * dz
        if math.isfinite(h) and h > max_h:
            max_h = h
    if max_h <= 0.0:
        return 12.0
    return round(max(1.0, min(256.0, max_h)), 3)


def _validate_loaded_vsmap_dict(data: Any) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise HTTPException(status_code=400, detail="Map JSON root must be an object")
    if data.get("schema") != engine_map.VSMAP_SCHEMA:
        raise HTTPException(
            status_code=400,
            detail=f"Expected schema '{engine_map.VSMAP_SCHEMA}', got {data.get('schema')!r}",
        )
    try:
        gw = engine_tileset._req_int_range(data.get("grid_w"), "grid_w", min_val=2, max_val=513)
        gd = engine_tileset._req_int_range(data.get("grid_d"), "grid_d", min_val=2, max_val=513)
        splat_sz = engine_tileset._req_int_range(data.get("splat_size"), "splat_size", min_val=16, max_val=512)
        if "cell_size_q10" in data and data["cell_size_q10"] is not None:
            engine_tileset._req_int_range(data["cell_size_q10"], "cell_size_q10", min_val=1, max_val=1048576)
        if "water_level_q10" in data and data["water_level_q10"] is not None:
            wq = data["water_level_q10"]
            if isinstance(wq, bool) or not isinstance(wq, int):
                raise ValueError("Field 'water_level_q10' must be an integer")
        expected_h = gw * gd * 4
        expected_s = splat_sz * splat_sz * 4
        if "heights_q10_bytes" in data and data["heights_q10_bytes"] is not None:
            hb = data["heights_q10_bytes"]
            if isinstance(hb, bool) or not isinstance(hb, int) or hb != expected_h:
                raise ValueError(f"heights_q10_bytes={hb!r} != expected {expected_h}")
        if "splat_rgba8_bytes" in data and data["splat_rgba8_bytes"] is not None:
            sb = data["splat_rgba8_bytes"]
            if isinstance(sb, bool) or not isinstance(sb, int) or sb != expected_s:
                raise ValueError(f"splat_rgba8_bytes={sb!r} != expected {expected_s}")
        h_b64 = data.get("heights_q10_i32_zlib_b64")
        s_b64 = data.get("splat_rgba8_zlib_b64")
        if not isinstance(h_b64, str) or not h_b64:
            raise ValueError("Missing or invalid 'heights_q10_i32_zlib_b64'")
        if not isinstance(s_b64, str) or not s_b64:
            raise ValueError("Missing or invalid 'splat_rgba8_zlib_b64'")
        engine_map.decode_heights_q10_b64(h_b64, expected_h)
        engine_map.decode_splat_rgba8_b64(s_b64, expected_s)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=f"Invalid vsmap/1 payload: {exc}") from exc
    return data


@router.get("/maps/load")
async def api_v2_maps_load(map_path: str = "") -> dict[str, Any]:
    raw_mp = (map_path or "").strip()
    if not raw_mp:
        raise HTTPException(status_code=400, detail="Query parameter 'map_path' is required")
    mp = safe_resolve_path(
        raw_mp,
        base_dirs=(STUDIO_ROOT, EXPORTS_DIR, UPLOADS_DIR),
        must_exist=True,
    )
    if not mp.is_file():
        raise HTTPException(status_code=400, detail=f"Map path is not a file: {mp.name}")
    if mp.suffix.lower() != ".json":
        raise HTTPException(status_code=400, detail="Map file must have a .json extension")
    st = mp.stat()
    if st.st_size > _MAX_MAP_LOAD_BYTES:
        raise HTTPException(
            status_code=413,
            detail=f"Map file exceeds maximum allowed size ({_MAX_MAP_LOAD_BYTES // (1024 * 1024)} MiB)",
        )
    try:
        raw_text = mp.read_text(encoding="utf-8")
        data = json.loads(raw_text, parse_constant=_reject_nonfinite_json)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid JSON map file: {exc}") from exc
    validated = _validate_loaded_vsmap_dict(data)
    return {
        "ok": True,
        "map_path": safe_rel_path(mp),
        "vsmap": validated,
    }


@router.get("/maps/props")
async def api_v2_maps_props() -> dict[str, Any]:
    props: list[dict[str, Any]] = []
    seen: set[str] = set()

    if _TEMPLATE_2D_ASSETS_DIR.is_dir():
        for meta_path in sorted(_TEMPLATE_2D_ASSETS_DIR.glob("*/metadata.json")):
            if not meta_path.is_file():
                continue
            prop_id = meta_path.parent.name
            if not _SAFE_PROP_ID_RE.fullmatch(prop_id) or prop_id in seen:
                continue
            try:
                meta = json.loads(meta_path.read_text(encoding="utf-8"))
            except Exception:
                continue
            if not isinstance(meta, dict):
                continue
            seen.add(prop_id)
            props.append(
                {
                    "id": prop_id,
                    "label": prop_id.replace("_", " ").title(),
                    "source": "template_2d",
                    "unit_height_vox": _compute_path_a_unit_height_vox(meta),
                    "has_path_a": True,
                }
            )

    if _VS_ASSETS_DIR.is_dir():
        for vsvox_path in sorted(_VS_ASSETS_DIR.glob("*.vsvox")):
            if not vsvox_path.is_file():
                continue
            prop_id = vsvox_path.stem
            if not _SAFE_PROP_ID_RE.fullmatch(prop_id) or prop_id in seen:
                continue
            unit_h = 12.0
            sidecar = vsvox_path.with_name(f"{vsvox_path.name}.json")
            if sidecar.is_file():
                try:
                    sc_meta = json.loads(sidecar.read_text(encoding="utf-8"))
                    if isinstance(sc_meta, dict):
                        unit_h = _compute_vsvox_sidecar_height_vox(sc_meta)
                except Exception:
                    unit_h = 12.0
            seen.add(prop_id)
            props.append(
                {
                    "id": prop_id,
                    "label": prop_id.replace("_", " ").title(),
                    "source": "vertical_slice",
                    "unit_height_vox": unit_h,
                    "has_path_a": False,
                }
            )

    return {"ok": True, "props": props}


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


async def _handle_maps_validate(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    map_up = files.get("map_file") or files.get("file")
    if map_up is not None:
        raw_bytes = await _read_upload_capped(map_up)
        if not raw_bytes:
            raise HTTPException(status_code=400, detail="Uploaded map file is empty")
        mdata = parse_json_field(raw_bytes, "map_file")
    elif fields.get("map_path"):
        mp = safe_resolve_path(str(fields["map_path"]), must_exist=True)
        try:
            mdata = engine_map.load_rts_map(mp)
        except (ValueError, OSError) as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or unreadable .vsmap.json: {exc}") from exc
    elif isinstance(fields.get("map"), dict):
        mdata = fields["map"]
    elif fields.get("map_json") is not None:
        mdata = parse_json_field(fields["map_json"], "map_json")
    elif fields.get("schema") == engine_map.VSMAP_SCHEMA:
        mdata = fields
    else:
        raise HTTPException(status_code=400, detail="Provide 'map', 'map_path', or 'map_file'")

    if not isinstance(mdata, dict):
        raise HTTPException(status_code=400, detail="Map payload must be a JSON object")
    try:
        return engine_map.validate_rts_map(mdata)
    except (ValueError, TypeError, KeyError) as exc:
        raise HTTPException(status_code=400, detail=f"Invalid .vsmap.json structure: {exc}") from exc


_ALLOWED_MAP2D_MODES = frozenset(engine_tileset.SUPPORTED_MODES)
_SAFE_RES_SEG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")


def _validate_godot_res_dir(raw: Any) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise HTTPException(status_code=400, detail="Field 'godot_res_dir' must be a string or null")
    s = raw.strip()
    if not s:
        return None
    if "\x00" in s or "\\" in s or "\r" in s or "\n" in s or '"' in s or "'" in s:
        raise HTTPException(status_code=400, detail="Invalid characters in 'godot_res_dir'")
    if "://" in s:
        if not s.startswith("res://"):
            raise HTTPException(status_code=400, detail="Field 'godot_res_dir' only allows the 'res://' scheme")
        rel = s[len("res://"):]
    else:
        rel = s
    if not rel or rel.startswith("/") or rel.startswith("~") or ":" in rel:
        raise HTTPException(status_code=400, detail="Field 'godot_res_dir' must be a safe 'res://' or relative path")
    parts = [p for p in rel.split("/") if p]
    if not parts:
        raise HTTPException(status_code=400, detail="Field 'godot_res_dir' must specify a directory path")
    for p in parts:
        if p in (".", "..") or ".." in p or not _SAFE_RES_SEG_RE.fullmatch(p):
            raise HTTPException(status_code=400, detail=f"Unsafe path segment in 'godot_res_dir': {p!r}")
    return "res://" + "/".join(parts)


@router.post("/maps/export-2d")
async def api_v2_maps_export_2d(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        raw_mode = fields.get("mode", "wang16")
        if raw_mode is None:
            raw_mode = "wang16"
        if not isinstance(raw_mode, str):
            raise HTTPException(status_code=400, detail="Field 'mode' must be a string")
        mode = raw_mode.strip().lower()
        if mode not in _ALLOWED_MAP2D_MODES:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid mode '{mode}'. Allowed: {sorted(_ALLOWED_MAP2D_MODES)}",
            )

        tile_vox = parse_int_field(fields.get("tile_vox"), "tile_vox", 16, min_val=8, max_val=32)
        floors = parse_int_field(fields.get("floors"), "floors", 2, min_val=1, max_val=3)
        elev_deg = parse_float_field(fields.get("elev_deg"), "elev_deg", 42.8, min_val=15.0, max_val=90.0)
        assert elev_deg is not None
        seed = parse_int_field(fields.get("seed"), "seed", 42)
        godot_res_dir = _validate_godot_res_dir(fields.get("godot_res_dir"))

        map_source: dict[str, Any] | Path
        if fields.get("map") is not None:
            if not isinstance(fields["map"], dict):
                raise HTTPException(status_code=400, detail="Field 'map' must be a JSON object")
            map_source = fields["map"]
        elif fields.get("map_path") is not None:
            if not isinstance(fields["map_path"], str):
                raise HTTPException(status_code=400, detail="Field 'map_path' must be a string")
            raw_mp = fields["map_path"].strip()
            if not raw_mp:
                raise HTTPException(status_code=400, detail="Provide 'map' or non-empty 'map_path'")
            map_source = safe_resolve_path(
                raw_mp,
                base_dirs=(STUDIO_ROOT, EXPORTS_DIR, UPLOADS_DIR),
                must_exist=True,
            )
            if not map_source.is_file():
                raise HTTPException(status_code=400, detail=f"Map path is not a file: {map_source.name}")
        else:
            raise HTTPException(status_code=400, detail="Provide 'map' (vsmap/1 object) or 'map_path'")
    finally:
        await close_uploads(files)

    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_map2d_{uid}").resolve()
    out_dir = work_dir / "out"
    out_dir.mkdir(parents=True, exist_ok=True)
    try:
        try:
            raw_meta = engine_tileset.export_vsmap_to_godot_2d(
                map_source,
                out_dir,
                mode=mode,
                tile_vox=tile_vox,
                floors=floors,
                elev_deg=elev_deg,
                seed=seed,
                godot_res_dir=godot_res_dir,
            )
        except (ValueError, KeyError, TypeError, OSError) as exc:
            raise HTTPException(status_code=400, detail=f"2D map export failed: {exc}") from exc

        # Replace deleted staging directory path in .tscn with portable sibling filename
        if godot_res_dir is None:
            tscn_file = Path(str(raw_meta["scene_tscn"]))
            tres_abs = str(raw_meta["tileset_tres"])
            tres_name = Path(tres_abs).name
            tscn_text = tscn_file.read_text(encoding="utf-8")
            if tres_abs in tscn_text:
                tscn_file.write_text(tscn_text.replace(f'path="{tres_abs}"', f'path="{tres_name}"'), encoding="utf-8")

        preview_png_b64 = png_bytes_to_data_url(Path(str(raw_meta["preview_png"])).read_bytes())
        layer_counts = dict(raw_meta.get("used_cells") or {})

        safe_map_name = sanitize_id(str(raw_meta.get("map_name") or "map"), fallback="map")
        zip_name = f"{safe_map_name}_{mode}_2d_{uid}.zip"
        zip_directory(out_dir, EXPORTS_DIR / zip_name)

        raw_files = dict(raw_meta.get("files") or {})
        meta = dict(raw_meta)
        meta["files"] = {k: Path(v).name for k, v in raw_files.items()}
        for path_key in ("tileset_tres", "scene_tscn", "preview_png", "tileset_manifest", "manifest_json"):
            if meta.get(path_key):
                meta[path_key] = Path(str(meta[path_key])).name

        return {
            "ok": True,
            "zip_filename": zip_name,
            "zip_url": f"/api/download-export/{quote(zip_name)}",
            "preview_png_b64": preview_png_b64,
            "layer_counts": layer_counts,
            "metadata": meta,
        }
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def _check_no_nonfinite_or_bad_bool(obj: Any, path: str = "state") -> None:
    if isinstance(obj, float) and not math.isfinite(obj):
        raise HTTPException(status_code=400, detail=f"Non-finite float in '{path}'")
    if isinstance(obj, dict):
        for k, v in obj.items():
            _check_no_nonfinite_or_bad_bool(v, f"{path}.{k}")
    elif isinstance(obj, list):
        for idx, item in enumerate(obj):
            _check_no_nonfinite_or_bad_bool(item, f"{path}[{idx}]")


def _validate_vst2d_optional_sections(obj: dict[str, Any]) -> None:
    try:
        if "point_lights" in obj and obj["point_lights"] is not None:
            engine_tileset.validate_vst2d_point_lights(obj["point_lights"])
        if "searchlights" in obj:
            if obj["searchlights"] is None:
                obj.pop("searchlights", None)
            else:
                validated_sl = engine_tileset.validate_vst2d_searchlights(obj["searchlights"])
                if validated_sl:
                    obj["searchlights"] = validated_sl
                else:
                    obj.pop("searchlights", None)
        if "lighting" in obj and isinstance(obj["lighting"], dict) and "vpl_light_steps" in obj["lighting"]:
            vpl_steps = engine_tileset._req_int_range(
                obj["lighting"]["vpl_light_steps"],
                "lighting.vpl_light_steps",
                min_val=0,
                max_val=engine_tileset.VST2D_MAX_VPL_LIGHT_STEPS,
            )
            if vpl_steps == 0:
                obj["lighting"].pop("vpl_light_steps", None)
            else:
                obj["lighting"]["vpl_light_steps"] = vpl_steps
        if "tactical" in obj and obj["tactical"] is not None:
            engine_tileset.validate_vst2d_tactical(obj["tactical"])
        if "water" in obj:
            if obj["water"] is None:
                obj.pop("water", None)
            else:
                obj["water"] = engine_tileset.validate_vst2d_water(obj["water"])
        if "foliage" in obj:
            if obj["foliage"] is None:
                obj.pop("foliage", None)
            else:
                obj["foliage"] = engine_tileset.validate_vst2d_foliage(obj["foliage"])
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


def _parse_canvas2d_state_field(raw_state: Any) -> dict[str, Any] | None:
    if raw_state is None or (isinstance(raw_state, str) and not raw_state.strip()):
        return None
    max_bytes = engine_tileset.VST2D_MAX_STATE_BYTES
    if isinstance(raw_state, str):
        raw_bytes = raw_state.encode("utf-8")
        if len(raw_bytes) > max_bytes:
            raise HTTPException(
                status_code=400,
                detail=f"Field 'state' exceeds maximum size of {max_bytes} bytes",
            )
        try:
            parsed = json.loads(raw_state, parse_constant=_reject_nonfinite_json)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Invalid JSON in 'state': {exc}") from exc
        if not isinstance(parsed, dict):
            raise HTTPException(status_code=400, detail="Field 'state' must be a JSON object")
        _check_no_nonfinite_or_bad_bool(parsed, "state")
        _validate_vst2d_optional_sections(parsed)
        return parsed
    if isinstance(raw_state, dict):
        parsed = dict(raw_state)
        _check_no_nonfinite_or_bad_bool(parsed, "state")
        _validate_vst2d_optional_sections(parsed)
        try:
            encoded = json.dumps(parsed, allow_nan=False).encode("utf-8")
        except (TypeError, ValueError) as exc:
            raise HTTPException(status_code=400, detail=f"Invalid 'state' object: {exc}") from exc
        if len(encoded) > max_bytes:
            raise HTTPException(
                status_code=400,
                detail=f"Field 'state' exceeds maximum size of {max_bytes} bytes",
            )
        return parsed
    raise HTTPException(status_code=400, detail="Field 'state' must be a JSON object or JSON string")


def _parse_strict_bool_field(val: Any, name: str, *, default: bool) -> bool:
    if val is None:
        return default
    if isinstance(val, bool):
        return val
    if isinstance(val, str):
        s = val.strip().lower()
        if s in ("1", "true", "yes", "on"):
            return True
        if s in ("0", "false", "no", "off"):
            return False
        if s == "":
            return default
    raise HTTPException(status_code=400, detail=f"Field '{name}' must be a boolean")


@router.post("/maps/export-canvas2d")
async def api_v2_maps_export_canvas2d(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        state_overrides = _parse_canvas2d_state_field(fields.get("state"))
        bundle_scripts = _parse_strict_bool_field(
            fields.get("bundle_scripts"), "bundle_scripts", default=True
        )
        godot_res_dir = _validate_godot_res_dir(fields.get("godot_res_dir"))
        raw_scripts_res = fields.get("scripts_res_dir", "res://")
        if raw_scripts_res is None:
            scripts_res_dir = "res://"
        elif isinstance(raw_scripts_res, str):
            scripts_res_dir = raw_scripts_res
        else:
            raise HTTPException(status_code=400, detail="Field 'scripts_res_dir' must be a string or null")

        map_source: dict[str, Any] | Path
        if fields.get("map") is not None:
            if not isinstance(fields["map"], dict):
                raise HTTPException(status_code=400, detail="Field 'map' must be a JSON object")
            map_source = fields["map"]
        elif fields.get("map_path") is not None:
            if not isinstance(fields["map_path"], str):
                raise HTTPException(status_code=400, detail="Field 'map_path' must be a string")
            raw_mp = fields["map_path"].strip()
            if not raw_mp:
                raise HTTPException(status_code=400, detail="Provide 'map' or non-empty 'map_path'")
            map_source = safe_resolve_path(
                raw_mp,
                base_dirs=(STUDIO_ROOT, EXPORTS_DIR, UPLOADS_DIR),
                must_exist=True,
            )
            if not map_source.is_file():
                raise HTTPException(status_code=400, detail=f"Map path is not a file: {map_source.name}")
        else:
            raise HTTPException(status_code=400, detail="Provide 'map' (vsmap/1 object) or 'map_path'")
    finally:
        await close_uploads(files)

    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_canvas2d_{uid}").resolve()
    out_dir = work_dir / "out"
    out_dir.mkdir(parents=True, exist_ok=True)
    try:
        try:
            res = engine_tileset.export_vsmap_to_canvas2d_bundle(
                map_source,
                out_dir,
                state_overrides=state_overrides,
                bundle_scripts=bundle_scripts,
                godot_res_dir=godot_res_dir,
                scripts_res_dir=scripts_res_dir,
            )
        except (ValueError, KeyError, TypeError, OSError) as exc:
            raise HTTPException(status_code=400, detail=f"Canvas2D export failed: {exc}") from exc

        preview_png_b64 = png_bytes_to_data_url(Path(str(res["preview_path"])).read_bytes())
        meta = dict(res["metadata"])
        safe_map_name = sanitize_id(str(meta.get("map_name") or "map"), fallback="map")
        zip_name = f"{safe_map_name}_canvas2d_{uid}.zip"
        zip_directory(out_dir, EXPORTS_DIR / zip_name)

        return {
            "ok": True,
            "zip_filename": zip_name,
            "zip_url": f"/api/download-export/{quote(zip_name)}",
            "preview_png_b64": preview_png_b64,
            "state_json": res["state_json"],
            "metadata": meta,
        }
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


@router.post("/roster/build")
async def api_v2_roster_build(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_roster_build(fields, files)
    finally:
        await close_uploads(files)


_ALLOWED_BUDGET_MODES = frozenset({"match_partitioned", "global"})
_ALLOWED_SIM_FACTIONS = frozenset({"vanguard", "synapse", "nomad", "legacy_skirmish"})
_RTS_MAPS_DIR = (STUDIO_ROOT / "adapters" / "godot" / "rts_template" / "maps").resolve()
_GODOT_PROJECT_DIR = (STUDIO_ROOT / "adapters" / "godot").resolve()
_SIM_PROBE_PREFIX = "SIM_PROBE_JSON:"
_SIM_PROBE_SEMAPHORES: weakref.WeakKeyDictionary[asyncio.AbstractEventLoop, asyncio.Semaphore] = (
    weakref.WeakKeyDictionary()
)


def _get_sim_probe_semaphore() -> asyncio.Semaphore:
    loop = asyncio.get_running_loop()
    sem = _SIM_PROBE_SEMAPHORES.get(loop)
    if sem is None:
        sem = asyncio.Semaphore(1)
        _SIM_PROBE_SEMAPHORES[loop] = sem
    return sem


def _resolve_budget_mode_param(fields: dict[str, Any], manifest: dict[str, Any]) -> str:
    raw_bm = fields.get("budget_mode")
    if raw_bm is None or str(raw_bm).strip() == "":
        raw_bm = manifest.get("budget_mode")
    if raw_bm is None or str(raw_bm).strip() == "":
        return "match_partitioned"
    bm = str(raw_bm).strip().lower()
    if bm not in _ALLOWED_BUDGET_MODES:
        raise HTTPException(
            status_code=400,
            detail=f"Invalid budget_mode '{bm}' (expected {sorted(_ALLOWED_BUDGET_MODES)})",
        )
    return bm


def _enrich_roster_response(res: dict[str, Any], budget_mode: str) -> dict[str, Any]:
    res["budget_mode"] = budget_mode
    ab = res.get("atlas_budget")
    if not isinstance(ab, dict):
        ab = {}
        res["atlas_budget"] = ab
    ab["impostor_cap_sb"] = 64
    ab["shadow_cap_sb"] = 16
    audits = res.get("matchup_audits")
    if not isinstance(audits, list):
        audits = list(res.get("matchup_audit") or [])
    res["matchup_audits"] = audits
    mm = res.get("match_manifests")
    res["match_manifests"] = dict(mm) if isinstance(mm, dict) else {}
    return res


def _check_unsafe_roster_result(res: dict[str, Any]) -> None:
    if not res.get("ok"):
        unsafe_errs = [str(e) for e in (res.get("errors") or []) if str(e).startswith("Unsafe ")]
        if unsafe_errs:
            raise HTTPException(
                status_code=400,
                detail={"message": unsafe_errs[0], "errors": unsafe_errs},
            )


async def _handle_roster_build(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    force = parse_bool_field(fields.get("force"), default=False)
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_roster_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        man_up = files.get("manifest_file") or files.get("file")
        if man_up is not None:
            raw_bytes = await _read_upload_capped(man_up)
            if not raw_bytes:
                raise HTTPException(status_code=400, detail="Uploaded roster manifest is empty")
            manifest = parse_json_field(raw_bytes, "manifest_file")
            if not isinstance(manifest, dict):
                raise HTTPException(status_code=400, detail="Roster manifest root must be a JSON object")
        elif fields.get("manifest_path"):
            mp = safe_resolve_path(str(fields["manifest_path"]), must_exist=True)
            try:
                manifest_disk = json.loads(mp.read_text(encoding="utf-8"))
            except Exception as exc:
                raise HTTPException(status_code=400, detail=f"Invalid roster manifest JSON: {exc}") from exc
            if not isinstance(manifest_disk, dict):
                raise HTTPException(status_code=400, detail="Roster manifest root must be an object")
            budget_mode = _resolve_budget_mode_param(fields, manifest_disk)
            engine_bm = "all_facings" if budget_mode == "global" else budget_mode
            try:
                res = engine_roster.build_faction_roster(
                    mp, out_dir=work_dir / "out", force=force, budget_mode=engine_bm
                )
            except Exception as exc:
                raise HTTPException(status_code=400, detail=f"Roster build failed: {exc}") from exc
            _check_unsafe_roster_result(res)
            return _enrich_roster_response(res, budget_mode)
        elif isinstance(fields.get("manifest"), dict):
            manifest = dict(fields["manifest"])
        elif fields.get("manifest_json") is not None:
            manifest = parse_json_field(fields["manifest_json"], "manifest_json")
            if not isinstance(manifest, dict):
                raise HTTPException(status_code=400, detail="Roster manifest root must be a JSON object")
        elif fields.get("schema") == engine_roster.ROSTER_SCHEMA:
            manifest = dict(fields)
        else:
            raise HTTPException(status_code=400, detail="Provide 'manifest', 'manifest_path', or 'manifest_file'")

        budget_mode = _resolve_budget_mode_param(fields, manifest)
        engine_bm = "all_facings" if budget_mode == "global" else budget_mode

        raw_units = manifest.get("units")
        if raw_units is not None and not isinstance(raw_units, list):
            raise HTTPException(status_code=400, detail="Roster manifest 'units' must be a list")

        # Resolve any relative unit source paths safely against STUDIO_ROOT before building from temp manifest
        resolved_units: list[dict[str, Any]] = []
        for idx, u in enumerate(list(raw_units or [])):
            if not isinstance(u, dict):
                raise HTTPException(status_code=400, detail=f"Roster manifest units[{idx}] must be an object")
            uc = dict(u)
            src_val = uc.get("source") or uc.get("path")
            if src_val:
                sp = safe_resolve_path(str(src_val), must_exist=True)
                uc["source"] = str(sp)
            resolved_units.append(uc)
        manifest["units"] = resolved_units

        man_path = work_dir / "roster.vsroster.json"
        man_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        try:
            res = engine_roster.build_faction_roster(
                man_path, out_dir=work_dir / "out", force=force, budget_mode=engine_bm
            )
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Roster build failed: {exc}") from exc
        _check_unsafe_roster_result(res)
        return _enrich_roster_response(res, budget_mode)
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


def _validate_sim_probe_request(body: dict[str, Any]) -> tuple[list[str], str, int, int, float]:
    # 1. factions: 2..3 strings in allowlist
    raw_factions = body.get("factions", ["vanguard", "synapse"])
    if isinstance(raw_factions, str):
        factions = [tok.strip().lower() for tok in raw_factions.split(",") if tok.strip()]
    elif isinstance(raw_factions, list):
        factions = [str(tok).strip().lower() for tok in raw_factions if str(tok).strip()]
    else:
        raise HTTPException(status_code=400, detail="'factions' must be a list or comma-separated string")
    if len(factions) < 2 or len(factions) > 3:
        raise HTTPException(status_code=400, detail=f"'factions' must contain 2..3 entries (got {len(factions)})")
    bad_factions = [f for f in factions if f not in _ALLOWED_SIM_FACTIONS]
    if bad_factions:
        raise HTTPException(
            status_code=400,
            detail=f"Unsupported faction(s): {bad_factions} (allowed: {sorted(_ALLOWED_SIM_FACTIONS)})",
        )

    # 2. map: bare filename or res://rts_template/maps/<name>.vsmap.json strictly inside _RTS_MAPS_DIR
    raw_map = str(body.get("map") or "skirmish_valley.vsmap.json").strip()
    if not raw_map or "\x00" in raw_map or "\\" in raw_map:
        raise HTTPException(status_code=400, detail="Invalid 'map' parameter")
    res_prefix = "res://rts_template/maps/"
    map_name = raw_map[len(res_prefix):] if raw_map.startswith(res_prefix) else raw_map
    if ".." in map_name or "/" in map_name or not map_name.endswith(".vsmap.json"):
        raise HTTPException(
            status_code=400,
            detail="Invalid 'map': must be a .vsmap.json filename inside rts_template/maps/",
        )
    map_path = (_RTS_MAPS_DIR / map_name).resolve()
    if map_path.parent != _RTS_MAPS_DIR or not map_path.is_file():
        raise HTTPException(status_code=400, detail=f"Map not found inside rts_template/maps/: {map_name}")
    godot_map_res = f"{res_prefix}{map_name}"

    # 3. ticks: int in [10, 2400]
    raw_ticks = body.get("ticks", 600)
    if isinstance(raw_ticks, bool):
        raise HTTPException(status_code=400, detail="'ticks' must be an integer")
    try:
        ticks = int(raw_ticks)
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=400, detail=f"Invalid 'ticks': {exc}") from exc
    if ticks < 10 or ticks > 2400:
        raise HTTPException(status_code=400, detail=f"'ticks' must be in [10, 2400] (got {ticks})")

    # 4. seed: int
    raw_seed = body.get("seed", 1337)
    if isinstance(raw_seed, bool):
        raise HTTPException(status_code=400, detail="'seed' must be an integer")
    try:
        seed = int(raw_seed)
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=400, detail=f"Invalid 'seed': {exc}") from exc

    # 5. timeout_sec: finite float clamped to [5.0, 60.0]
    raw_timeout = body.get("timeout_sec", 45.0)
    if isinstance(raw_timeout, bool):
        raise HTTPException(status_code=400, detail="'timeout_sec' must be a number")
    try:
        timeout_val = float(raw_timeout)
    except (TypeError, ValueError) as exc:
        raise HTTPException(status_code=400, detail=f"Invalid 'timeout_sec': {exc}") from exc
    if not math.isfinite(timeout_val):
        raise HTTPException(status_code=400, detail="'timeout_sec' must be finite")
    timeout_sec = max(5.0, min(60.0, timeout_val))

    return factions, godot_map_res, ticks, seed, timeout_sec


@router.post("/sim/probe")
async def api_v2_sim_probe(request: Request) -> dict[str, Any]:
    body, files = await parse_json_or_form(request)
    try:
        return await _handle_sim_probe(body)
    finally:
        await close_uploads(files)


async def _handle_sim_probe(body: dict[str, Any]) -> dict[str, Any]:
    factions, godot_map_res, ticks, seed, timeout_sec = _validate_sim_probe_request(body)

    godot_bin = shutil.which("godot")
    if not godot_bin:
        raise HTTPException(status_code=503, detail="Godot 4 binary not found on PATH")

    env = dict(os.environ)
    env["GODOT_SILENCE_ROOT_WARNING"] = "1"

    sem = _get_sim_probe_semaphore()
    async with sem:
        proc = await asyncio.create_subprocess_exec(
            godot_bin,
            "--headless",
            "--quit",
            "--path",
            str(_GODOT_PROJECT_DIR),
            "--script",
            "res://vertical_slice/tests/run_sim_probe.gd",
            "--",
            "--factions",
            ",".join(factions),
            "--ticks",
            str(ticks),
            "--map",
            godot_map_res,
            "--seed",
            str(seed),
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
            env=env,
        )
        try:
            stdout_bytes, stderr_bytes = await asyncio.wait_for(proc.communicate(), timeout=timeout_sec)
        except (asyncio.TimeoutError, TimeoutError) as exc:
            if proc.returncode is None:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
                await proc.wait()
            raise HTTPException(
                status_code=504,
                detail=f"Godot sim-probe timed out after {timeout_sec:.1f}s and was terminated",
            ) from exc
        except asyncio.CancelledError:
            if proc.returncode is None:
                try:
                    proc.kill()
                except ProcessLookupError:
                    pass
                await proc.wait()
            raise

    stdout_text = (stdout_bytes or b"").decode("utf-8", errors="replace")
    stderr_text = (stderr_bytes or b"").decode("utf-8", errors="replace")

    payload: dict[str, Any] | None = None
    parse_error: str | None = None
    for line in reversed(stdout_text.splitlines()):
        if line.startswith(_SIM_PROBE_PREFIX):
            raw_json = line[len(_SIM_PROBE_PREFIX):].strip()
            try:
                parsed = json.loads(raw_json)
                if isinstance(parsed, dict):
                    payload = parsed
                else:
                    parse_error = f"Expected JSON object after {_SIM_PROBE_PREFIX}"
            except json.JSONDecodeError as exc:
                parse_error = f"Invalid JSON after {_SIM_PROBE_PREFIX}: {exc}"
            break

    if payload is None:
        tail = (stderr_text or stdout_text).strip().splitlines()[-5:]
        detail = parse_error or f"Missing {_SIM_PROBE_PREFIX} line in Godot output (rc={proc.returncode})"
        if tail:
            detail = f"{detail} | {' ; '.join(tail)}"
        raise HTTPException(status_code=500, detail=detail)

    if not bool(payload.get("ok", False)) or proc.returncode != 0:
        raise HTTPException(
            status_code=500,
            detail=f"sim-probe failed (rc={proc.returncode}): {payload.get('error', 'unknown error')}",
        )

    return payload
