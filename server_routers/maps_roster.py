"""FastAPI v2 Router: Deterministic Q22.10 Map Generator/Validator & Multi-Faction Roster Builder."""

from __future__ import annotations

import json
import uuid
from pathlib import Path
from typing import Any
from urllib.parse import quote

import numpy as np
from fastapi import APIRouter, HTTPException, Request
from PIL import Image

from engine import map_builder as engine_map
from engine import roster_builder as engine_roster

from .security import (
    EXPORTS_DIR,
    STUDIO_ROOT,
    close_uploads,
    parse_bool_field,
    parse_json_or_form,
    pil_to_data_url,
    safe_resolve_path,
    sanitize_id,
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
    body, _ = await parse_json_or_form(request)
    raw_biome = str(body.get("biome", "temperate")).strip().lower()
    biome = _BIOME_ALIASES.get(raw_biome, raw_biome)
    if biome not in engine_map.BIOME_CONFIGS:
        raise HTTPException(status_code=400, detail=f"Unsupported biome '{raw_biome}' (expected {sorted(engine_map.BIOME_CONFIGS)})")

    players = int(body.get("players", 2))
    seed = int(body.get("seed", 42))
    grid_w = int(body.get("grid_w", 129))
    grid_d = int(body.get("grid_d", grid_w))
    cell_size = float(body.get("cell_size", 8.0))
    splat_size = int(body.get("splat_size", 128))
    map_name = sanitize_id(str(body.get("name") or f"{biome}_{players}p"))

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

    uid = uuid.uuid4().hex[:8]
    map_filename = f"{map_name}_{uid}.vsmap.json"
    out_path = engine_map.save_rts_map(mdata, EXPORTS_DIR / map_filename)
    preview_b64 = _render_map_preview_b64(mdata)

    return {
        "ok": bool(val["ok"]),
        "map": mdata,
        "validation": val,
        "map_path": str(out_path),
        "map_rel_path": out_path.relative_to(STUDIO_ROOT).as_posix(),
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


async def _handle_maps_validate(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    map_up = files.get("map_file") or files.get("file")
    if map_up is not None:
        mdata = json.loads((await map_up.read()).decode("utf-8"))
    elif fields.get("map_path"):
        mp = safe_resolve_path(str(fields["map_path"]), must_exist=True)
        mdata = engine_map.load_rts_map(mp)
    elif isinstance(fields.get("map"), dict):
        mdata = fields["map"]
    elif isinstance(fields.get("map_json"), str):
        mdata = json.loads(fields["map_json"])
    elif fields.get("schema") == engine_map.VSMAP_SCHEMA:
        mdata = fields
    else:
        raise HTTPException(status_code=400, detail="Provide 'map', 'map_path', or 'map_file'")

    return engine_map.validate_rts_map(mdata)


@router.post("/roster/build")
async def api_v2_roster_build(request: Request) -> dict[str, Any]:
    fields, files = await parse_json_or_form(request)
    try:
        return await _handle_roster_build(fields, files)
    finally:
        await close_uploads(files)


async def _handle_roster_build(fields: dict[str, Any], files: dict[str, Any]) -> dict[str, Any]:
    force = parse_bool_field(fields.get("force"), default=False)
    uid = uuid.uuid4().hex[:8]
    work_dir = (EXPORTS_DIR / f"v2_roster_{uid}").resolve()
    work_dir.mkdir(parents=True, exist_ok=True)

    man_up = files.get("manifest_file") or files.get("file")
    if man_up is not None:
        manifest = json.loads((await man_up.read()).decode("utf-8"))
    elif fields.get("manifest_path"):
        mp = safe_resolve_path(str(fields["manifest_path"]), must_exist=True)
        return engine_roster.build_faction_roster(mp, out_dir=work_dir / "out", force=force)
    elif isinstance(fields.get("manifest"), dict):
        manifest = dict(fields["manifest"])
    elif isinstance(fields.get("manifest_json"), str):
        manifest = json.loads(fields["manifest_json"])
    elif fields.get("schema") == engine_roster.ROSTER_SCHEMA:
        manifest = dict(fields)
    else:
        raise HTTPException(status_code=400, detail="Provide 'manifest', 'manifest_path', or 'manifest_file'")

    # Resolve any relative unit source paths safely against STUDIO_ROOT before building from temp manifest
    resolved_units: list[dict[str, Any]] = []
    for u in list(manifest.get("units") or []):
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
        return engine_roster.build_faction_roster(man_path, out_dir=work_dir / "out", force=force)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Roster build failed: {exc}") from exc
