#!/usr/bin/env python3
"""Headless CLI baker for VoxelStack Studio.

Supports single-file baking and batch folder baking with strict two-layer
.ssproj v2 per-asset override isolation.

Examples:
    # Single asset bake
    python3 cli.py --input views.png --preset defense --out ./out

    # Single asset bake using an existing .ssproj project
    python3 cli.py --input views.png --project ./projects/12_atc_rail_pillbox.ssproj --out ./out --zip

    # Batch folder bake respecting per-asset .ssproj overrides
    python3 cli.py --batch-dir /home/antigravity/vid_realistic_sheets \\
        --preset building --out ./batch_out --projects-dir ./projects
"""

from __future__ import annotations

import argparse
import copy
import inspect
import json
import os
import re
import shutil
import sys
import time
import zipfile
from pathlib import Path
from typing import Any

STUDIO_ROOT = Path(__file__).resolve().parent
if str(STUDIO_ROOT) not in sys.path:
    sys.path.insert(0, str(STUDIO_ROOT))

from PIL import Image

from engine import APP_VERSION
from engine import batch as engine_batch
from engine import carver as engine_carver
from engine import exporter as engine_exporter
from engine import pipeline as engine_pipeline
from engine import preflight as engine_preflight
from engine import presets as engine_presets
from engine import project as engine_project
from engine import splitter as engine_splitter


def _sanitize_id(raw: str, fallback: str = "asset") -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "_", (raw or "").strip())
    if not cleaned or cleaned in {".", ".."} or not re.search(r"[a-zA-Z0-9]", cleaned):
        return fallback
    return cleaned[:120]


def _infer_asset_id(input_path: Path) -> str:
    if input_path.name.lower() == "views.png" and input_path.parent.name:
        return _sanitize_id(input_path.parent.name)
    return _sanitize_id(input_path.stem)


def _zip_dir(src_dir: Path, dst_zip: Path) -> Path:
    dst_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst_zip.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for f in sorted(src_dir.rglob("*")):
            if f.is_file():
                zf.write(f, arcname=f.relative_to(src_dir).as_posix())
    os.replace(tmp, dst_zip)
    return dst_zip


def _parse_maps_flag(maps_arg: str | None) -> dict[str, bool] | None:
    if not maps_arg:
        return None
    tokens = {t.strip().lower() for t in maps_arg.split(",") if t.strip()}
    return {
        "color": "color" in tokens,
        "normal": "normal" in tokens,
        "emissive": "emissive" in tokens,
        "team_mask": ("team_mask" in tokens or "team" in tokens),
    }


_FALLBACK_FACTION_TEAM_PRESETS: dict[str, dict[str, Any]] = {
    "atc": {"team_hue": 200.0, "team_hue_tol": 24.0, "team_sat_min": 0.38, "team_val_min": 0.25},
    "vid": {"team_hue": 28.0, "team_hue_tol": 22.0, "team_sat_min": 0.48, "team_val_min": 0.30},
    "hfs": {"team_hue": 44.0, "team_hue_tol": 22.0, "team_sat_min": 0.42, "team_val_min": 0.30},
}


def _apply_cli_preset_overrides(preset: dict[str, Any], args: argparse.Namespace) -> dict[str, Any]:
    out = copy.deepcopy(preset)
    if args.slices is not None:
        out["slice_count"] = int(args.slices)
    if args.scale is not None:
        out["export_scale"] = float(args.scale)
    if args.layout is not None:
        out["atlas_layout"] = str(args.layout)
    if args.padding is not None:
        out["cell_padding"] = int(args.padding)
    if args.normal_convention is not None:
        out["normal_convention"] = str(args.normal_convention)
    if args.symmetry:
        out["symmetry"] = True
    if args.rounding is not None:
        out["rounding"] = float(args.rounding)
    if getattr(args, "photo_hull", None) is not None:
        out["photo_hull_enabled"] = bool(args.photo_hull)
    if getattr(args, "photo_hull_strength", None) is not None:
        out["photo_hull_strength"] = max(0.0, min(1.0, float(args.photo_hull_strength)))
    if getattr(args, "auto_align_fb", False):
        out["auto_align_fb"] = True
    if getattr(args, "faction_team", None) is not None:
        faction_teams = getattr(
            engine_presets, "FACTION_TEAM_PRESETS", _FALLBACK_FACTION_TEAM_PRESETS
        )
        ft = faction_teams.get(str(args.faction_team).strip().lower())
        if ft:
            out["team_enabled"] = True
            for key in ("team_hue", "team_hue_tol", "team_sat_min", "team_val_min"):
                if key in ft:
                    out[key] = float(ft[key])
    return out


def _discover_batch_items(batch_dir: Path) -> list[dict[str, str]]:
    """Find */views.png sheets under batch_dir; fall back to direct *.png files."""
    items: list[dict[str, str]] = []
    if not batch_dir.is_dir():
        raise FileNotFoundError(f"Batch directory not found: {batch_dir}")

    for sub in sorted(batch_dir.iterdir(), key=lambda p: p.name):
        if sub.is_dir() and not sub.name.startswith(("_", ".")):
            views_file = sub / "views.png"
            if views_file.is_file():
                items.append(
                    {
                        "asset_id": _sanitize_id(sub.name),
                        "source_path": str(views_file.resolve()),
                    }
                )

    if not items:
        for f in sorted(batch_dir.iterdir(), key=lambda p: p.name):
            if f.is_file() and f.suffix.lower() in {".png", ".jpg", ".jpeg", ".webp"}:
                items.append(
                    {
                        "asset_id": _sanitize_id(f.stem),
                        "source_path": str(f.resolve()),
                    }
                )
    return items


def _compute_auto_split_parts(
    input_path: Path,
    preset: dict[str, Any],
    asset_overrides: dict[str, Any],
    template: str,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Build baseline VoxelVolume (without old parts) and auto-fit articulated 3D split parts."""
    overrides = engine_project.normalize_asset_overrides(asset_overrides)
    pf_norm = overrides["preflight"]
    pf_raw = (
        asset_overrides.get("preflight")
        if isinstance(asset_overrides.get("preflight"), dict)
        else {}
    )
    side_nose = str(pf_raw.get("side_nose", preset.get("side_nose", pf_norm["side_nose"]))).lower()
    clean_bg = bool(pf_norm["clean_bg"])
    clean_elevation_holes = bool(pf_norm["clean_elevation_holes"])
    view_offsets = pf_norm["view_offsets"]
    auto_align_fb = bool(pf_raw.get("auto_align_fb", preset.get("auto_align_fb", False)))

    with Image.open(input_path) as img:
        extract_kwargs: dict[str, Any] = {
            "side_nose": side_nose,
            "view_offsets": view_offsets,
            "clean_bg": clean_bg,
            "clean_elevation_holes": clean_elevation_holes,
            "quality": "bake",
        }
        if "auto_align_fb" in inspect.signature(engine_preflight.extract_four_views).parameters:
            extract_kwargs["auto_align_fb"] = auto_align_fb
        vb = engine_preflight.extract_four_views(img.convert("RGBA"), **extract_kwargs)

    vol = engine_carver.build_voxel_volume(vb, preset, parts=None)
    return engine_splitter.suggest_auto_fit_parts(vol, template=template)


def _run_single(args: argparse.Namespace) -> int:
    input_path = Path(args.input).expanduser().resolve()
    if not input_path.is_file():
        print(f"[error] Input sheet not found: {input_path}", file=sys.stderr)
        return 1

    asset_id = _sanitize_id(args.asset_id) if args.asset_id else _infer_asset_id(input_path)
    out_dir = Path(args.out).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    asset_overrides: dict[str, Any] = {}

    if args.project:
        proj_path = Path(args.project).expanduser().resolve()
        if not proj_path.is_file():
            print(f"[error] Project file not found: {proj_path}", file=sys.stderr)
            return 1
        proj = engine_project.load_project(str(proj_path))
        preset, asset_overrides = engine_project.merge_preset_with_overrides(preset, proj)
        if not args.asset_id and proj.get("asset_id"):
            asset_id = _sanitize_id(str(proj["asset_id"]))

    preset = _apply_cli_preset_overrides(preset, args)
    if args.clean_bg or getattr(args, "auto_align_fb", False):
        pf = dict(asset_overrides.get("preflight", {}))
        if args.clean_bg:
            pf["clean_bg"] = True
        if getattr(args, "auto_align_fb", False):
            pf["auto_align_fb"] = True
        asset_overrides["preflight"] = pf

    include_maps = _parse_maps_flag(args.maps)

    t0 = time.perf_counter()
    auto_split_tpl = getattr(args, "auto_split", None)
    if auto_split_tpl:
        fitted_parts, detected = _compute_auto_split_parts(
            input_path, preset, asset_overrides, str(auto_split_tpl)
        )
        asset_overrides["parts"] = fitted_parts
        piv = detected.get("pivot", [0.5, 0.5])
        z_norm = detected.get("z_collar_norm", detected.get("z_rotor_norm", detected.get("z_deck_norm", 0.0)))
        print(
            f"[auto-split] template={auto_split_tpl} parts={len(fitted_parts)} "
            f"pivot=({piv[0]:.2f}, {piv[1]:.2f}) z>={z_norm * 100.0:.0f}% "
            f"barrel={detected.get('has_barrel', False)}"
        )

    print(f"[bake] Asset: {asset_id} | Preset: {preset.get('category', args.preset)} | Input: {input_path}")
    result = engine_pipeline.run_pipeline(
        str(input_path),
        pipeline_preset=preset,
        asset_overrides=asset_overrides,
        quality="bake",
    )

    metadata = engine_exporter.export_asset_bundle(
        result["baked_parts"],
        result["view_bundle"],
        preset,
        str(out_dir),
        asset_id,
        include_maps=include_maps,
        export_format=getattr(args, "format", "dual"),
        precompute_df=getattr(args, "precompute_df", "auto"),
        has_true_underside=str(result.get("source_mode") or "").lower() in ("vox", "sculta_3d", "glb"),
    )
    elapsed_ms = (time.perf_counter() - t0) * 1000.0

    parts = metadata.get("parts", [])
    vram = metadata.get("vram_estimate_mb", 0.0)
    print(
        f"[done] Exported {len(parts)} part(s) to {out_dir} in {elapsed_ms:.1f} ms "
        f"(VRAM est: {vram:.2f} MB)"
    )
    if metadata.get("gpu_warning"):
        print(f"[warn] GPU warning: {metadata['gpu_warning']}", file=sys.stderr)

    if args.zip:
        zip_path = out_dir.parent / f"{out_dir.name}.zip"
        _zip_dir(out_dir, zip_path)
        print(f"[zip]  Archive written to {zip_path}")

    return 0


def _run_batch(args: argparse.Namespace) -> int:
    batch_dir = Path(args.batch_dir).expanduser().resolve()
    out_root = Path(args.out).expanduser().resolve()
    projects_dir = Path(args.projects_dir).expanduser().resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    items = _discover_batch_items(batch_dir)
    if not items:
        print(f"[error] No sprite sheets found in {batch_dir}", file=sys.stderr)
        return 1

    preset = _apply_cli_preset_overrides(
        copy.deepcopy(engine_presets.get_default_preset(args.preset)),
        args,
    )
    include_maps = _parse_maps_flag(args.maps)
    respect_overrides = not args.no_overrides
    auto_split_tpl = getattr(args, "auto_split", None)

    print(
        f"[batch] Baking {len(items)} asset(s) from {batch_dir} -> {out_root} "
        f"(preset={args.preset}, respect_overrides={respect_overrides}"
        f"{f', auto_split={auto_split_tpl}' if auto_split_tpl else ''})"
    )

    def _progress_cb(*cb_args: Any, **cb_kwargs: Any) -> None:
        if len(cb_args) == 1 and isinstance(cb_args[0], dict):
            ev = cb_args[0]
            done = ev.get("completed", ev.get("index", 0))
            tot = ev.get("total", len(items))
            aid = ev.get("current_asset", ev.get("asset_id", ""))
            print(f"  [{done}/{tot}] {aid}")
        elif len(cb_args) >= 3:
            print(f"  [{cb_args[0]}/{cb_args[1]}] {cb_args[2]}")
        elif cb_kwargs:
            done = cb_kwargs.get("completed", 0)
            tot = cb_kwargs.get("total", len(items))
            aid = cb_kwargs.get("current_asset", cb_kwargs.get("asset_id", ""))
            print(f"  [{done}/{tot}] {aid}")

    t0 = time.perf_counter()
    if auto_split_tpl:
        results: list[dict[str, Any]] = []
        succeeded = 0
        failed = 0
        for idx, item in enumerate(items):
            aid = item["asset_id"]
            src = Path(item["source_path"])
            item_preset = copy.deepcopy(preset)
            item_overrides = engine_project.default_asset_overrides()
            used_proj = False
            try:
                if respect_overrides and projects_dir.is_dir():
                    proj_file = projects_dir / f"{aid}.ssproj"
                    if proj_file.is_file():
                        proj_dict = engine_project.load_project(str(proj_file))
                        item_preset, item_overrides = engine_project.merge_preset_with_overrides(
                            item_preset, proj_dict
                        )
                        used_proj = True

                fitted_parts, detected = _compute_auto_split_parts(
                    src, item_preset, item_overrides, str(auto_split_tpl)
                )
                item_overrides["parts"] = fitted_parts

                pipe_res = engine_pipeline.run_pipeline(
                    str(src),
                    pipeline_preset=item_preset,
                    asset_overrides=item_overrides,
                    quality="bake",
                    include_maps=include_maps,
                )
                asset_out_dir = out_root / _sanitize_id(aid)
                metadata = engine_exporter.export_asset_bundle(
                    pipe_res["baked_parts"],
                    pipe_res["view_bundle"],
                    item_preset,
                    str(asset_out_dir),
                    aid,
                    include_maps=include_maps,
                )
                succeeded += 1
                results.append(
                    {
                        "asset_id": aid,
                        "source_path": str(src),
                        "ok": True,
                        "used_asset_overrides": used_proj,
                        "auto_split": detected,
                        "out_dir": str(asset_out_dir),
                        "timing_ms": pipe_res["timing_ms"],
                        "parts_count": len(pipe_res["baked_parts"]),
                        "vram_estimate_mb": metadata["vram_estimate_mb"],
                        "gpu_warning": metadata["gpu_warning"],
                        "metadata": metadata,
                    }
                )
            except Exception as exc:
                failed += 1
                results.append(
                    {
                        "asset_id": aid,
                        "source_path": str(src),
                        "ok": False,
                        "used_asset_overrides": used_proj,
                        "error": str(exc),
                    }
                )
            _progress_cb(idx + 1, len(items), aid)

        summary: dict[str, Any] = {
            "out_root": str(out_root),
            "total": len(items),
            "succeeded": succeeded,
            "failed": failed,
            "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
            "results": results,
        }
    else:
        sig = inspect.signature(engine_batch.run_batch_export)
        call_kwargs: dict[str, Any] = {
            "items": items,
            "pipeline_preset": preset,
            "out_root": str(out_root),
            "projects_dir": str(projects_dir),
            "respect_asset_overrides": respect_overrides,
            "progress_cb": _progress_cb,
        }
        if "include_maps" in sig.parameters:
            call_kwargs["include_maps"] = include_maps

        summary = engine_batch.run_batch_export(**call_kwargs)
    elapsed_s = time.perf_counter() - t0
    print(f"[done] Batch complete in {elapsed_s:.2f}s -> {out_root}")

    if args.json_summary:
        print(json.dumps(summary, indent=2, default=str))

    if args.zip:
        zip_path = out_root.parent / f"{out_root.name}.zip"
        _zip_dir(out_root, zip_path)
        print(f"[zip]  Batch archive written to {zip_path}")

    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py",
        description=f"VoxelStack Studio v{APP_VERSION} - Headless Single & Batch Sprite-Stack Baker",
    )
    p.add_argument(
        "--version",
        action="version",
        version=f"VoxelStack Studio v{APP_VERSION}",
    )
    mode = p.add_mutually_exclusive_group(required=False)
    mode.add_argument("--input", "-i", type=str, help="Path to a single 4-view sheet image (e.g. views.png)")
    mode.add_argument("--batch-dir", "-b", type=str, help="Folder containing */views.png sheets for batch baking")
    mode.add_argument("--list-presets", action="store_true", help="List available RTS presets and exit")

    p.add_argument("--out", "-o", type=str, default="./exports/cli_out", help="Output directory")
    p.add_argument("--preset", "-p", type=str, default="building", help="Preset category name (default: building)")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset_id for single bake")
    p.add_argument("--project", type=str, default=None, help="Optional .ssproj file for single bake")
    p.add_argument(
        "--projects-dir",
        type=str,
        default=str(STUDIO_ROOT / "projects"),
        help="Directory containing per-asset .ssproj files for batch mode",
    )
    p.add_argument(
        "--no-overrides",
        action="store_true",
        help="Ignore per-asset .ssproj overrides during batch export",
    )

    # Common pipeline parameter overrides
    p.add_argument("--slices", type=int, default=None, help="Override slice_count (e.g. 36, 48)")
    p.add_argument("--scale", type=float, default=None, help="Override export_scale (e.g. 1.0, 0.75, 0.5)")
    p.add_argument(
        "--layout",
        type=str,
        choices=["auto_grid", "grid", "horizontal", "vertical"],
        default=None,
        help="Override atlas_layout",
    )
    p.add_argument("--padding", type=int, default=None, help="Override cell_padding (0, 1, 2)")
    p.add_argument(
        "--normal-convention",
        type=str,
        choices=["opengl", "directx"],
        default=None,
        help="Override normal map Y convention",
    )
    p.add_argument("--rounding", type=float, default=None, help="Override rounding (0.0..1.0)")
    p.add_argument("--symmetry", action="store_true", help="Force L/R symmetry")
    p.add_argument(
        "--photo-hull",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Enable (--photo-hull) or disable (--no-photo-hull) upper-tier Photo-Hull space carving",
    )
    p.add_argument(
        "--photo-hull-strength",
        type=float,
        default=None,
        help="Override photo_hull_strength (0.0..1.0)",
    )
    p.add_argument(
        "--auto-align-fb",
        action="store_true",
        help="Auto-align FRONT/BACK X-shift during Pre-Flight",
    )
    p.add_argument(
        "--format",
        type=str,
        choices=["dual", "stack", "vsvox"],
        default="dual",
        help="Export mode: dual (Path A slices + Path B .vsvox), stack (Path A only), or vsvox (Path B only)",
    )
    p.add_argument(
        "--precompute-df",
        type=str,
        choices=["auto", "on", "off"],
        default="auto",
        help="Precompute Chebyshev L∞ df_zlib in .vsvox (auto/on/off; on recommended for Godot 4)",
    )
    p.add_argument(
        "--auto-split",
        type=str,
        choices=["defense_turret", "heli_rotors", "warship_guns"],
        default=None,
        help="Auto-fit articulated 3D split parts from voxel geometry (defense_turret, heli_rotors, warship_guns)",
    )
    p.add_argument(
        "--faction-team",
        type=str,
        choices=["atc", "vid", "hfs"],
        default=None,
        help="Apply faction team-color hue/sat/val preset (atc, vid, hfs)",
    )
    p.add_argument("--clean-bg", action="store_true", help="Enable Pre-Flight background cleaning")
    p.add_argument(
        "--maps",
        type=str,
        default=None,
        help="Comma-separated maps to export (color,normal,emissive,team_mask)",
    )
    p.add_argument("--zip", action="store_true", help="Also write a .zip archive next to --out")
    p.add_argument("--json-summary", action="store_true", help="Print JSON summary in batch mode")
    return p


def _build_import_3d_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py import-3d",
        description=f"VoxelStack Studio v{APP_VERSION} - Headless Direct Sculta 3D GLB Bundle Baker",
    )
    p.add_argument("bundle_dir", type=str, help="Path to Sculta 3D bundle directory (model.glb + locked views)")
    p.add_argument("--out", "-o", type=str, default="./exports/cli_3d_out", help="Output directory")
    p.add_argument("--preset", "-p", type=str, default="armor", help="Preset category name (default: armor)")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset_id for export")
    p.add_argument("--slices", type=int, default=None, help="Override slice_count (e.g. 28, 36, 48)")
    p.add_argument("--scale", type=float, default=None, help="Override export_scale (e.g. 1.0, 0.5, 0.3333)")
    p.add_argument(
        "--layout",
        type=str,
        choices=["auto_grid", "grid", "horizontal", "vertical"],
        default=None,
        help="Override atlas_layout",
    )
    p.add_argument("--padding", type=int, default=None, help="Override cell_padding (0, 1, 2)")
    p.add_argument(
        "--normal-convention",
        type=str,
        choices=["opengl", "directx"],
        default=None,
        help="Override normal map Y convention",
    )
    p.add_argument("--rounding", type=float, default=None, help="Override rounding (unused for direct 3D mesh)")
    p.add_argument(
        "--symmetry",
        action=argparse.BooleanOptionalAction,
        default=None,
        help="Enable (--symmetry) or disable (--no-symmetry) L/R side texture projection symmetry",
    )
    p.add_argument(
        "--faction-team",
        type=str,
        choices=["atc", "vid", "hfs"],
        default=None,
        help="Apply faction team-color hue/sat/val preset (atc, vid, hfs)",
    )
    p.add_argument(
        "--maps",
        type=str,
        default=None,
        help="Comma-separated maps to export (color,normal,emissive,team_mask)",
    )
    p.add_argument("--zip", action="store_true", help="Also write a .zip archive next to --out")
    p.add_argument("--no-runtime", action="store_true", help="Omit sprite_stack_runtime.js from export")
    p.add_argument(
        "--format",
        type=str,
        choices=["dual", "stack", "vsvox"],
        default="dual",
        help="Export mode: dual, stack, or vsvox",
    )
    p.add_argument(
        "--precompute-df",
        type=str,
        choices=["auto", "on", "off"],
        default="auto",
        help="Precompute Chebyshev L∞ df_zlib in .vsvox (auto/on/off)",
    )
    return p


def _run_import_3d(argv: list[str]) -> int:
    parser = _build_import_3d_parser()
    args = parser.parse_args(argv)

    bundle_dir = Path(args.bundle_dir).expanduser().resolve()
    if not bundle_dir.exists():
        print(f"[error] Sculta bundle directory not found: {bundle_dir}", file=sys.stderr)
        return 1

    meta_asset_id = None
    meta_file = bundle_dir / "part_metadata.json"
    if meta_file.is_file():
        try:
            meta_json = json.loads(meta_file.read_text(encoding="utf-8"))
            meta_asset_id = meta_json.get("asset_id")
        except Exception:
            meta_asset_id = None

    asset_id = _sanitize_id(args.asset_id or meta_asset_id or bundle_dir.name)
    out_dir = Path(args.out).expanduser().resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    if args.symmetry is not None:
        preset["symmetry"] = bool(args.symmetry)
    # Apply shared CLI preset overrides (avoid clobbering symmetry when None)
    args_for_override = copy.copy(args)
    args_for_override.symmetry = False
    preset = _apply_cli_preset_overrides(preset, args_for_override)
    if args.symmetry is not None:
        preset["symmetry"] = bool(args.symmetry)

    include_maps = _parse_maps_flag(args.maps)

    t0 = time.perf_counter()
    print(
        f"[import-3d] Asset: {asset_id} | Preset: {preset.get('category', args.preset)} "
        f"| Slices: {preset.get('slice_count')} | Bundle: {bundle_dir}"
    )
    result = engine_pipeline.run_sculta_bundle_pipeline(
        bundle_dir,
        pipeline_preset=preset,
        quality="bake",
        include_maps=include_maps,
    )

    metadata = engine_exporter.export_asset_bundle(
        result["baked_parts"],
        result["view_bundle"],
        preset,
        str(out_dir),
        asset_id,
        include_maps=include_maps,
        include_runtime=not bool(args.no_runtime),
        export_format=getattr(args, "format", "dual"),
        precompute_df=getattr(args, "precompute_df", "auto"),
        has_true_underside=True,
    )
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    mstats = result.get("mesh_stats", {})
    parts = metadata.get("parts", [])
    vram = metadata.get("vram_estimate_mb", 0.0)
    print(
        f"[done] Exported {len(parts)} 3D part(s) ({mstats.get('triangles', 0)} tris, "
        f"{mstats.get('voxel_count', 0)} voxels) to {out_dir} in {elapsed_ms:.1f} ms "
        f"(VRAM est: {vram:.2f} MB)"
    )
    if metadata.get("vsvox"):
        vs_meta = metadata["vsvox"]
        man_path = out_dir / str(vs_meta.get("manifest_file", ""))
        if man_path.is_file():
            print(f"[manifest] {man_path.name}:")
            print(man_path.read_text(encoding="utf-8").strip())
    if metadata.get("gpu_warning"):
        print(f"[warn] GPU warning: {metadata['gpu_warning']}", file=sys.stderr)

    if args.zip:
        zip_path = out_dir.parent / f"{out_dir.name}.zip"
        _zip_dir(out_dir, zip_path)
        print(f"[zip]  Archive written to {zip_path}")

    return 0


def _build_import_vox_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py import-vox",
        description="Convert MagicaVoxel .vox file (or directory of .vox files) into Path B .vsvox + .vsvox.json manifest.",
    )
    p.add_argument("vox_input", type=str, help="Path to a .vox file or a directory containing .vox files")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory for exported .vsvox & manifest")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID (single file only)")
    p.add_argument("--preset", type=str, default="armor", help="Preset category (default: armor)")
    p.add_argument(
        "--format",
        type=str,
        choices=["vsvox", "dual", "stack"],
        default="vsvox",
        help="Export mode (default: vsvox for lean game assets; use dual for Path A + Path B)",
    )
    p.add_argument(
        "--precompute-df",
        type=str,
        choices=["on", "auto", "off"],
        default="on",
        help="Precompute Chebyshev L-inf df_zlib/grid_zlib inside .vsvox (default: on for <10ms Godot V8 load)",
    )
    p.add_argument(
        "--sockets-json",
        type=str,
        default=None,
        help="Optional JSON file containing a list of socket specs (or {sockets: [...], parts: [...]})",
    )
    p.add_argument("--mirror-x", action="store_true", help="Mirror the voxel volume along X before baking")
    p.add_argument("--no-runtime", action="store_true", help="Omit JS/Godot adapter files from asset output dir")
    p.add_argument("--include-adapters", action="store_true", help="Include runtime/godot adapters alongside asset export")
    return p


def _run_import_vox(argv: list[str]) -> int:
    parser = _build_import_vox_parser()
    args = parser.parse_args(argv)

    src_path = Path(args.vox_input).expanduser().resolve()
    if not src_path.exists():
        print(f"[error] .vox path not found: {src_path}", file=sys.stderr)
        return 1

    vox_files: list[Path] = sorted(src_path.glob("*.vox")) if src_path.is_dir() else [src_path]
    if not vox_files:
        print(f"[error] No .vox files found in {src_path}", file=sys.stderr)
        return 1

    out_root = Path(args.out).expanduser().resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    sockets_list: list[dict[str, Any]] | None = None
    asset_overrides: dict[str, Any] = {}
    if args.sockets_json:
        sp = Path(args.sockets_json).expanduser().resolve()
        raw = json.loads(sp.read_text(encoding="utf-8"))
        if isinstance(raw, list):
            sockets_list = raw
        elif isinstance(raw, dict):
            if isinstance(raw.get("sockets"), list):
                sockets_list = raw["sockets"]
            if isinstance(raw.get("parts"), list):
                asset_overrides["parts"] = raw["parts"]

    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    include_rt = bool(args.include_adapters) and not bool(args.no_runtime)

    for vf in vox_files:
        t0 = time.perf_counter()
        asset_id = _sanitize_id(args.asset_id if (len(vox_files) == 1 and args.asset_id) else vf.stem)
        dest_dir = out_root if len(vox_files) == 1 else (out_root / asset_id)
        dest_dir.mkdir(parents=True, exist_ok=True)

        result = engine_pipeline.run_vox_pipeline(
            vf,
            pipeline_preset=preset,
            asset_overrides=asset_overrides or None,
            quality="bake",
            mirror_x=bool(args.mirror_x),
        )
        metadata = engine_exporter.export_asset_bundle(
            result["baked_parts"],
            result["view_bundle"],
            preset,
            str(dest_dir),
            asset_id,
            include_runtime=include_rt,
            include_godot_adapter=include_rt,
            sockets=sockets_list,
            export_format=args.format,
            precompute_df=args.precompute_df,
            has_true_underside=True,
        )
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        vs_meta = metadata.get("vsvox") or {}
        print(
            f"[import-vox] {vf.name} -> {dest_dir / str(vs_meta.get('file', asset_id + '.vsvox'))} "
            f"({vs_meta.get('bytes', 0) / 1024.0:.2f} KB, {elapsed_ms:.1f} ms)"
        )
        man_path = dest_dir / str(vs_meta.get("manifest_file", ""))
        if man_path.is_file():
            print(man_path.read_text(encoding="utf-8").strip())

    return 0


def _build_install_sdk_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py install-sdk",
        description="Install the self-contained Godot 4.3+ Path B Drop-In SDK (+ LLM_CONTRACT.md) into a game project.",
    )
    p.add_argument(
        "--out",
        "-o",
        type=str,
        required=True,
        help="Destination folder inside your Godot game repo (e.g. ../my_rts_game/addons/voxel_path_b)",
    )
    p.add_argument(
        "--clean",
        action="store_true",
        help="Remove stale SDK files in --out before copying fresh files",
    )
    return p


def _run_install_sdk(argv: list[str]) -> int:
    parser = _build_install_sdk_parser()
    args = parser.parse_args(argv)

    sdk_src = STUDIO_ROOT / "adapters" / "godot" / "voxel_path_b"
    if not sdk_src.is_dir():
        print(f"[error] Godot Path B SDK source not found: {sdk_src}", file=sys.stderr)
        return 1

    out_dir = Path(args.out).expanduser().resolve()
    if args.clean and out_dir.exists():
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    allowed_ext = {".gd", ".gdshader", ".glsl", ".md"}
    copied: list[str] = []
    for pf in sorted(sdk_src.rglob("*")):
        if pf.is_file() and pf.suffix.lower() in allowed_ext:
            rel = pf.relative_to(sdk_src)
            dst = out_dir / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(pf, dst)
            copied.append(str(rel).replace("\\", "/"))

    rel_hint = out_dir.name
    if out_dir.parent.name == "addons":
        rel_hint = f"addons/{out_dir.name}"
    print(f"[install-sdk] Installed VoxelStack Path B SDK v{APP_VERSION} ({len(copied)} files) -> {out_dir}")
    for f in copied:
        print(f"  + {f}")
    print("\n--- Paste these 2 lines into your game repository's root AGENTS.md / CLAUDE.md ---")
    print(f"- Voxel rendering & physics use the VoxelStack Path B Drop-In SDK at `{rel_hint}/`.")
    print(f"- ALWAYS read `{rel_hint}/LLM_CONTRACT.md` BEFORE editing any scene, camera, unit, or shader.")
    print("----------------------------------------------------------------------------------")
    return 0


def main(argv: list[str] | None = None) -> int:
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    if raw_argv and raw_argv[0] == "import-3d":
        return _run_import_3d(raw_argv[1:])
    if raw_argv and raw_argv[0] == "import-vox":
        return _run_import_vox(raw_argv[1:])
    if raw_argv and raw_argv[0] == "install-sdk":
        return _run_install_sdk(raw_argv[1:])

    parser = build_parser()
    args = parser.parse_args(raw_argv)

    if args.list_presets:
        print("Available presets:")
        for key, cfg in engine_presets.PRESETS.items():
            slices = cfg.get("slice_count", "?")
            layout = cfg.get("atlas_layout", "?")
            ph = cfg.get("photo_hull_enabled", False)
            print(f"  - {key:<16} slices={slices} layout={layout} photo_hull={ph}")
        faction_teams = getattr(
            engine_presets, "FACTION_TEAM_PRESETS", _FALLBACK_FACTION_TEAM_PRESETS
        )
        print("\nFaction team presets (--faction-team):")
        for fkey, fcfg in faction_teams.items():
            hue = fcfg.get("team_hue", "?")
            tol = fcfg.get("team_hue_tol", "?")
            sat = fcfg.get("team_sat_min", "?")
            print(f"  - {fkey:<8} hue={hue} tol={tol} sat_min={sat}")
        return 0

    if args.input:
        return _run_single(args)
    if args.batch_dir:
        return _run_batch(args)

    parser.print_help()
    print(
        "\nSubcommands:\n"
        "  import-vox  <file.vox|dir> --out <dir> [--preset armor] [--format vsvox|dual]\n"
        "  import-3d   <bundle_dir>   --out <dir> [--preset armor] [--slices 36]\n"
        "  install-sdk --out <game_dir>/addons/voxel_path_b [--clean]"
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
