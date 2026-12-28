"""FastAPI v2 Router: Universal Exporters (Spritesheet + .tres, Path A, Aseprite, Single-File HTML)."""

from __future__ import annotations

import uuid
from pathlib import Path
from typing import Any
from urllib.parse import quote

from fastapi import APIRouter, HTTPException, Request

from engine import aseprite_importer as engine_aseprite
from engine import html_exporter as engine_html
from engine import spritesheet_exporter as engine_sheet

from .security import (
    EXPORTS_DIR,
    close_uploads,
    parse_bool_field,
    parse_json_or_form,
    png_bytes_to_data_url,
    safe_resolve_path,
    sanitize_id,
    zip_directory,
)

router = APIRouter(prefix="/api/v2", tags=["export-v2"])


async def _resolve_vsvox_source(request: Request, work_dir: Path) -> tuple[Path, dict[str, Any], str]:
    fields, files = await parse_json_or_form(request)
    try:
        vsvox_up = files.get("vsvox_file") or files.get("file")
        vsvox_path_raw = fields.get("vsvox_path")
        aid_hint = fields.get("asset_id")

        if vsvox_up is not None:
            aid = sanitize_id(str(aid_hint or Path(str(vsvox_up.filename or "asset")).stem))
            dst = work_dir / f"{aid}.vsvox"
            dst.write_bytes(await vsvox_up.read())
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
    src, fields, aid = await _resolve_vsvox_source(request, work_dir)

    dirs = max(1, int(fields.get("dirs", 16)))
    shadow = str(fields.get("shadow", "projected")).strip().lower()
    outline = max(0, min(2, int(fields.get("outline", 1))))
    godot_res_dir = str(fields.get("godot_res_dir", ""))

    raw_maps = fields.get("maps", "")
    if isinstance(raw_maps, list):
        maps_list = [str(m).strip().lower() for m in raw_maps if str(m).strip()]
    else:
        maps_list = [m.strip().lower() for m in str(raw_maps or "").split(",") if m.strip()]

    out_dir = work_dir / "out"
    meta = engine_sheet.export_vsvox_spritesheet(
        src,
        out_dir,
        dirs=dirs,
        shadow=shadow,
        outline=outline,
        maps=maps_list,
        godot_res_dir=godot_res_dir,
        asset_id=aid,
    )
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


@router.post("/export/path-a")
async def api_v2_export_path_a(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_path_a_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    src, fields, aid = await _resolve_vsvox_source(request, work_dir)

    scale = float(fields.get("scale", 1.0))
    include_godot = parse_bool_field(fields.get("include_godot_adapter"), default=False)
    dedup_slices = parse_bool_field(fields.get("dedup_slices"), default=True)

    raw_s2x = fields.get("scale2x_sizes")
    scale2x_list: list[float] | None = None
    if isinstance(raw_s2x, list):
        parsed_s2x = [float(v) for v in raw_s2x if str(v).strip()]
        scale2x_list = parsed_s2x or None
    elif raw_s2x not in (None, ""):
        try:
            parsed_s2x = [float(tok.strip()) for tok in str(raw_s2x).split(",") if tok.strip()]
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid scale2x_sizes: {exc}") from exc
        scale2x_list = parsed_s2x or None

    out_dir = work_dir / "out"
    meta = engine_sheet.export_vsvox_to_path_a(
        src,
        out_dir,
        export_scale=scale,
        asset_id=aid,
        include_godot_adapter=include_godot,
        include_runtime=False,
        dedup_slices=dedup_slices,
        scale2x_sizes=scale2x_list,
    )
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


@router.post("/export/aseprite")
async def api_v2_export_aseprite(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_ase_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    src, _fields, aid = await _resolve_vsvox_source(request, work_dir)

    ase_name = f"{aid}_{uid}.aseprite"
    out_ase = EXPORTS_DIR / ase_name
    info = engine_aseprite.export_vsvox_to_aseprite(src, out_ase)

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


@router.post("/export/single-html")
async def api_v2_export_single_html(request: Request) -> dict[str, Any]:
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_html_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)
    src, fields, aid = await _resolve_vsvox_source(request, work_dir)

    title = fields.get("title")
    mode = str(fields.get("mode", "webgl2") or "webgl2").strip().lower()
    if mode not in ("webgl2", "canvas2d"):
        raise HTTPException(status_code=400, detail=f"Invalid mode '{mode}'. Expected 'webgl2' or 'canvas2d'.")
    raw_steps = fields.get("steps", fields.get("turntable_steps", 48))
    turntable_steps = max(8, min(144, int(raw_steps or 48)))

    html_name = f"{aid}_{uid}.html"
    out_html = EXPORTS_DIR / html_name
    info = engine_html.export_vsvox_single_html(
        src,
        out_html,
        title=(str(title) if title else None),
        mode=mode,
        turntable_steps=turntable_steps,
    )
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
