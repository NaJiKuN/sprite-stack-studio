"""FastAPI v2 Router: Universal Exporters (Spritesheet + .tres, Path A, Aseprite, Single-File HTML)."""

from __future__ import annotations

import re
import shutil
import struct
import uuid
import zlib
from pathlib import Path
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, HTTPException, Request

from engine import aseprite_importer as engine_aseprite
from engine import html_exporter as engine_html
from engine import map_builder as engine_map
from engine import spritesheet_exporter as engine_sheet
from engine import tileset_exporter as engine_tileset

from .security import (
    EXPORTS_DIR,
    close_uploads,
    parse_bool_field,
    parse_float_field,
    parse_int_field,
    parse_json_or_form,
    png_bytes_to_data_url,
    safe_resolve_path,
    sanitize_id,
    zip_directory,
)

router = APIRouter(prefix="/api/v2", tags=["export-v2"])

_VSVOX_DECODE_EXCS = (ValueError, EOFError, KeyError, struct.error, zlib.error)
_ALLOWED_SHADOW_MODES = frozenset({"projected", "oval", "none"})
_ALLOWED_PRESENTER_MODES = frozenset({"nearest", "sharp_bilinear", "integer", "crt_subtle"})
_ALLOWED_TILESET_MODES = frozenset(engine_tileset.SUPPORTED_MODES)
_ALLOWED_TILESET_MAPS = frozenset({"normal", "depth", "ao"})
_SAFE_TILESET_NAME_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_SAFE_RES_SEG_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
_MAX_UPLOAD_BYTES = 64 * 1024 * 1024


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


def _validate_tileset_name(raw: Any) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str):
        raise HTTPException(status_code=400, detail="Field 'name' must be a string or null")
    s = raw.strip()
    if not s:
        return None
    if "\x00" in s or "/" in s or "\\" in s or ".." in s:
        raise HTTPException(status_code=400, detail="Field 'name' must not contain path separators or '..'")
    if not _SAFE_TILESET_NAME_RE.fullmatch(s) or not re.search(r"[A-Za-z0-9]", s):
        raise HTTPException(
            status_code=400,
            detail="Field 'name' must be 1..64 alphanumeric, underscore, or dash characters",
        )
    return s


def _validate_tileset_maps(raw: Any) -> list[str]:
    if raw is None:
        return ["normal", "depth", "ao"]
    if not isinstance(raw, list):
        raise HTTPException(status_code=400, detail="Field 'maps' must be a list of strings")
    out: list[str] = []
    seen: set[str] = set()
    for idx, entry in enumerate(raw):
        if not isinstance(entry, str):
            raise HTTPException(status_code=400, detail=f"Field 'maps[{idx}]' must be a string")
        m = entry.strip().lower()
        if m not in _ALLOWED_TILESET_MAPS:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid map '{m}'. Allowed: {sorted(_ALLOWED_TILESET_MAPS)}",
            )
        if m not in seen:
            seen.add(m)
            out.append(m)
    return out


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


async def _resolve_vsvox_source(request: Request, work_dir: Path) -> tuple[Path, dict[str, Any], str]:
    fields, files = await parse_json_or_form(request)
    try:
        vsvox_up = files.get("vsvox_file") or files.get("file")
        vsvox_path_raw = fields.get("vsvox_path")
        aid_hint = fields.get("asset_id")

        if vsvox_up is not None:
            aid = sanitize_id(str(aid_hint or Path(str(vsvox_up.filename or "asset")).stem))
            dst = work_dir / f"{aid}.vsvox"
            dst.write_bytes(await _read_upload_capped(vsvox_up))
            return dst, fields, aid
        if vsvox_path_raw:
            src = safe_resolve_path(str(vsvox_path_raw), must_exist=True)
            aid = sanitize_id(str(aid_hint or src.stem))
            return src, fields, aid
        raise HTTPException(status_code=400, detail="Provide 'vsvox_path' or 'vsvox_file'")
    finally:
        await close_uploads(files)


@router.post("/export/spritesheet")
async def api_v2_export_spritesheet(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_sheet_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        src, fields, aid = await _resolve_vsvox_source(request, work_dir)

        dirs = parse_int_field(fields.get("dirs"), "dirs", 16, min_val=1, max_val=64)
        shadow = str(fields.get("shadow") if fields.get("shadow") is not None else "projected").strip().lower()
        if shadow not in _ALLOWED_SHADOW_MODES:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid shadow mode '{shadow}'. Expected one of: {sorted(_ALLOWED_SHADOW_MODES)}",
            )
        outline = parse_int_field(fields.get("outline"), "outline", 1, min_val=0, max_val=2)
        godot_res_dir = str(fields.get("godot_res_dir", ""))
        hd_subpixel_2x = parse_bool_field(fields.get("hd_subpixel_2x"), default=False)
        if hd_subpixel_2x and src.suffix.lower() == ".json":
            raise HTTPException(
                status_code=400,
                detail="Field 'hd_subpixel_2x' is only supported for .vsvox inputs, not vsvfx/1 JSON specs",
            )

        raw_maps = fields.get("maps", "")
        if isinstance(raw_maps, list):
            maps_list = [str(m).strip().lower() for m in raw_maps if str(m).strip()]
        else:
            maps_list = [m.strip().lower() for m in str(raw_maps or "").split(",") if m.strip()]

        out_dir = work_dir / "out"
        try:
            meta = engine_sheet.export_vsvox_spritesheet(
                src,
                out_dir,
                dirs=dirs,
                shadow=shadow,
                outline=outline,
                maps=maps_list,
                godot_res_dir=godot_res_dir,
                asset_id=aid,
                hd_subpixel_2x=hd_subpixel_2x,
            )
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
        zip_name = f"{aid}_spritesheet_{uid}.zip"
        zip_directory(out_dir, EXPORTS_DIR / zip_name)
        sheet_png_b64 = png_bytes_to_data_url((out_dir / meta["sheet_file"]).read_bytes())

        return {
            "ok": True,
            "asset_id": meta["asset_id"],
            "out_dir": str(out_dir),
            "metadata": meta,
            "loop_seam_audit": meta.get("loop_seam_audit", {}),
            "sheet_png_b64": sheet_png_b64,
            "zip_url": f"/api/download-export/{quote(zip_name)}",
        }
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.post("/export/path-a")
async def api_v2_export_path_a(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_path_a_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        src, fields, aid = await _resolve_vsvox_source(request, work_dir)

        scale = parse_float_field(fields.get("scale"), "scale", 1.0, min_val=0.25, max_val=4.0)
        assert scale is not None
        include_godot = parse_bool_field(fields.get("include_godot_adapter"), default=False)
        dedup_slices = parse_bool_field(fields.get("dedup_slices"), default=True)
        hd_subpixel_2x = parse_bool_field(fields.get("hd_subpixel_2x"), default=False)

        raw_s2x = fields.get("scale2x_sizes")
        scale2x_list: list[float] | None = None
        if isinstance(raw_s2x, list):
            parsed_s2x: list[float] = []
            for idx, v in enumerate(raw_s2x):
                if isinstance(v, str) and not v.strip():
                    continue
                fv = parse_float_field(v, f"scale2x_sizes[{idx}]", None, min_val=0.25, max_val=4.0)
                assert fv is not None
                parsed_s2x.append(fv)
            scale2x_list = parsed_s2x or None
        elif raw_s2x not in (None, ""):
            if not isinstance(raw_s2x, str):
                raise HTTPException(status_code=400, detail="Field 'scale2x_sizes' must be a list or comma-separated string")
            parsed_s2x = []
            for idx, tok in enumerate(t.strip() for t in raw_s2x.split(",") if t.strip()):
                fv = parse_float_field(tok, f"scale2x_sizes[{idx}]", None, min_val=0.25, max_val=4.0)
                assert fv is not None
                parsed_s2x.append(fv)
            scale2x_list = parsed_s2x or None

        out_dir = work_dir / "out"
        try:
            meta = engine_sheet.export_vsvox_to_path_a(
                src,
                out_dir,
                export_scale=scale,
                asset_id=aid,
                include_godot_adapter=include_godot,
                include_runtime=False,
                dedup_slices=dedup_slices,
                scale2x_sizes=scale2x_list,
                hd_subpixel_2x=hd_subpixel_2x,
            )
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
        zip_name = f"{aid}_path_a_{uid}.zip"
        zip_directory(out_dir, EXPORTS_DIR / zip_name)

        per_part: list[dict[str, Any]] = []
        total_unique = 0
        total_logical = 0
        for p in meta.get("parts") or []:
            p_total = int(p.get("slice_count", 0))
            atlas = p.get("atlas") if isinstance(p.get("atlas"), dict) else {}
            p_unique = int(atlas.get("unique_slice_count", p_total))
            p_saved = max(0, p_total - p_unique)
            p_pct = round((p_saved / p_total) * 100.0, 2) if p_total > 0 else 0.0
            total_logical += p_total
            total_unique += p_unique
            per_part.append(
                {
                    "id": str(p.get("id", "")),
                    "unique_slices": p_unique,
                    "total_slices": p_total,
                    "saved_pct": p_pct,
                }
            )
        total_saved = max(0, total_logical - total_unique)
        saved_pct = round((total_saved / total_logical) * 100.0, 2) if total_logical > 0 else 0.0
        dedup_summary = {
            "dedup_slices": dedup_slices,
            "unique_slices": total_unique,
            "total_slices": total_logical,
            "saved_slices": total_saved,
            "saved_pct": saved_pct,
            "per_part": per_part,
        }

        return {
            "ok": True,
            "asset_id": aid,
            "out_dir": str(out_dir),
            "metadata": meta,
            "parts_count": len(meta.get("parts") or []),
            "size_variants": meta.get("size_variants", []),
            "dedup_summary": dedup_summary,
            "zip_url": f"/api/download-export/{quote(zip_name)}",
        }
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.post("/export/aseprite")
async def api_v2_export_aseprite(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_ase_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        src, _fields, aid = await _resolve_vsvox_source(request, work_dir)

        ase_name = f"{aid}_{uid}.aseprite"
        out_ase = EXPORTS_DIR / ase_name
        try:
            info = engine_aseprite.export_vsvox_to_aseprite(src, out_ase)
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc

        return {
            "ok": True,
            "asset_id": aid,
            "file": info["file"],
            "bytes": info["bytes"],
            "frames": info["frames"],
            "parts": info["parts"],
            "union_grid": info["union_grid"],
            "clips": info["clips"],
            "download_url": f"/api/download-export/{quote(ase_name)}",
        }
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.post("/export/single-html")
async def api_v2_export_single_html(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_html_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    try:
        src, fields, aid = await _resolve_vsvox_source(request, work_dir)

        title = fields.get("title")
        mode = str(fields.get("mode", "webgl2") or "webgl2").strip().lower()
        if mode not in ("webgl2", "canvas2d"):
            raise HTTPException(status_code=400, detail=f"Invalid mode '{mode}'. Expected 'webgl2' or 'canvas2d'.")
        raw_presenter = fields.get("presenter")
        if raw_presenter is None:
            presenter = "nearest"
        elif not isinstance(raw_presenter, str):
            raise HTTPException(status_code=400, detail="Field 'presenter' must be a string")
        else:
            presenter = raw_presenter.strip().lower()
            if presenter not in _ALLOWED_PRESENTER_MODES:
                raise HTTPException(
                    status_code=400,
                    detail=f"Invalid presenter '{presenter}'. Expected one of: {sorted(_ALLOWED_PRESENTER_MODES)}",
                )
        raw_steps = fields.get("steps")
        if raw_steps is None or (isinstance(raw_steps, str) and not raw_steps.strip()):
            raw_steps = fields.get("turntable_steps")
        turntable_steps = parse_int_field(raw_steps, "steps", 48, min_val=8, max_val=144)

        html_name = f"{aid}_{uid}.html"
        out_html = EXPORTS_DIR / html_name
        try:
            info = engine_html.export_vsvox_single_html(
                src,
                out_html,
                title=(str(title) if title else None),
                mode=mode,
                turntable_steps=turntable_steps,
                presenter=presenter,
            )
        except _VSVOX_DECODE_EXCS as exc:
            raise HTTPException(status_code=400, detail=f"Invalid or corrupt .vsvox asset: {exc}") from exc
        html_text = out_html.read_text(encoding="utf-8")

        return {
            "ok": True,
            "asset_id": info["asset_id"],
            "mode": info.get("mode", mode),
            "turntable_steps": info.get("turntable_steps"),
            "file": info["file"],
            "bytes": info["bytes"],
            "parts": info["parts"],
            "clips": info["clips"],
            "html": html_text,
            "download_url": f"/api/download-export/{quote(html_name)}",
        }
    except BaseException:
        shutil.rmtree(work_dir, ignore_errors=True)
        raise


@router.post("/export/tileset")
async def api_v2_export_tileset(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        raw_biome = fields.get("biome", "temperate")
        if raw_biome is None:
            raw_biome = "temperate"
        if not isinstance(raw_biome, str):
            raise HTTPException(status_code=400, detail="Field 'biome' must be a string")
        biome = raw_biome.strip().lower()
        if biome not in engine_map.BIOME_CONFIGS:
            raise HTTPException(
                status_code=400,
                detail=f"Unsupported biome '{biome}'. Allowed: {sorted(engine_map.BIOME_CONFIGS)}",
            )

        raw_mode = fields.get("mode", "wang16")
        if raw_mode is None:
            raw_mode = "wang16"
        if not isinstance(raw_mode, str):
            raise HTTPException(status_code=400, detail="Field 'mode' must be a string")
        mode = raw_mode.strip().lower()
        if mode not in _ALLOWED_TILESET_MODES:
            raise HTTPException(
                status_code=400,
                detail=f"Invalid mode '{mode}'. Allowed: {sorted(_ALLOWED_TILESET_MODES)}",
            )

        tile_vox = parse_int_field(fields.get("tile_vox"), "tile_vox", 16, min_val=8, max_val=32)
        floors = parse_int_field(fields.get("floors"), "floors", 2, min_val=1, max_val=3)
        elev_deg = parse_float_field(fields.get("elev_deg"), "elev_deg", 42.8, min_val=15.0, max_val=90.0)
        assert elev_deg is not None
        angles = parse_int_field(fields.get("angles"), "angles", 1)
        if angles not in (1, 4):
            raise HTTPException(status_code=400, detail=f"Field 'angles' must be 1 or 4 (got {angles})")
        maps_list = _validate_tileset_maps(fields.get("maps"))
        seed = parse_int_field(fields.get("seed"), "seed", 42)
        godot_res_dir = _validate_godot_res_dir(fields.get("godot_res_dir"))
        ts_name = _validate_tileset_name(fields.get("name"))
    finally:
        await close_uploads(files)

    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_tileset_{uid}").resolve()
    out_dir = work_dir / "out"
    out_dir.mkdir(parents=True, exist_ok=True)
    try:
        try:
            raw_meta = engine_tileset.export_voxel_tileset(
                biome=biome,
                out_dir=out_dir,
                mode=mode,
                tile_vox=tile_vox,
                floors=floors,
                elev_deg=elev_deg,
                angles=angles,
                maps=maps_list,
                seed=seed,
                godot_res_dir=godot_res_dir,
                name=ts_name,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=f"Tileset export failed: {exc}") from exc

        raw_files = dict(raw_meta.get("files") or {})
        diffuse_b64 = png_bytes_to_data_url(Path(raw_files["diffuse"]).read_bytes())
        normal_b64 = png_bytes_to_data_url(Path(raw_files["normal"]).read_bytes()) if "normal" in raw_files else None
        depth_b64 = png_bytes_to_data_url(Path(raw_files["depth"]).read_bytes()) if "depth" in raw_files else None
        ao_b64 = png_bytes_to_data_url(Path(raw_files["ao"]).read_bytes()) if "ao" in raw_files else None
        preview_b64 = png_bytes_to_data_url(Path(raw_files["preview"]).read_bytes())

        safe_export_name = sanitize_id(str(raw_meta.get("name") or f"{biome}_{mode}"), fallback="tileset")
        zip_name = f"{safe_export_name}_tileset_{uid}.zip"
        zip_directory(out_dir, EXPORTS_DIR / zip_name)

        meta = dict(raw_meta)
        meta["files"] = {k: Path(v).name for k, v in raw_files.items()}
        for path_key in ("tileset_tres", "tileset_json"):
            if meta.get(path_key):
                meta[path_key] = Path(str(meta[path_key])).name

        return {
            "ok": True,
            "zip_filename": zip_name,
            "zip_url": f"/api/download-export/{quote(zip_name)}",
            "diffuse_b64": diffuse_b64,
            "normal_b64": normal_b64,
            "depth_b64": depth_b64,
            "ao_b64": ao_b64,
            "preview_b64": preview_b64,
            "metadata": meta,
        }
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)
