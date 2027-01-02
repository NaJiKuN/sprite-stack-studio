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
import struct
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
from engine.image_safety import open_image_safe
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

    with open_image_safe(input_path) as img:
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
    from PIL import UnidentifiedImageError

    input_path = Path(args.input).expanduser().resolve()
    if not input_path.is_file():
        print(f"[error] Input sheet not found: {input_path}", file=sys.stderr)
        return 1

    try:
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
    except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
        print(f"[error] Bake failed for '{input_path.name}': {exc}", file=sys.stderr)
        return 1

    return 0


def _run_batch(args: argparse.Namespace) -> int:
    from PIL import UnidentifiedImageError

    batch_dir = Path(args.batch_dir).expanduser().resolve()
    out_root = Path(args.out).expanduser().resolve()
    projects_dir = Path(args.projects_dir).expanduser().resolve()
    try:
        out_root.mkdir(parents=True, exist_ok=True)
        items = _discover_batch_items(batch_dir)
    except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
        print(f"[error] Batch discovery failed for '{batch_dir}': {exc}", file=sys.stderr)
        return 1
    if not items:
        print(f"[error] No sprite sheets found in {batch_dir}", file=sys.stderr)
        return 1

    try:
        preset = _apply_cli_preset_overrides(
            copy.deepcopy(engine_presets.get_default_preset(args.preset)),
            args,
        )
        include_maps = _parse_maps_flag(args.maps)
    except (ValueError, KeyError) as exc:
        print(f"[error] Invalid batch options: {exc}", file=sys.stderr)
        return 1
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

        try:
            summary = engine_batch.run_batch_export(**call_kwargs)
        except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
            print(f"[error] Batch export failed: {exc}", file=sys.stderr)
            return 1
    elapsed_s = time.perf_counter() - t0
    print(f"[done] Batch complete in {elapsed_s:.2f}s -> {out_root}")

    if args.json_summary:
        print(json.dumps(summary, indent=2, default=str))

    if args.zip:
        zip_path = out_root.parent / f"{out_root.name}.zip"
        try:
            _zip_dir(out_root, zip_path)
        except OSError as exc:
            print(f"[error] Failed to create zip '{zip_path}': {exc}", file=sys.stderr)
            return 1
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
    p.add_argument(
        "--axis-convention",
        type=str,
        default=None,
        help="Override GLB->Studio axis convention preset (e.g. gltf_y_up_pos_z, z_up_pos_y, auto)",
    )
    p.add_argument(
        "--orientation-sheet",
        action="store_true",
        help="Render 5-view axis-only orientation review PNG and JSON alongside export",
    )
    p.add_argument(
        "--category",
        type=str,
        choices=["any", "humanoid", "vehicle", "weapon", "building"],
        default="any",
        help="Asset category for orientation review rules (default: any)",
    )
    p.add_argument(
        "--animation-clip",
        type=str,
        default=None,
        help="Optional glTF 2.0 skinned animation clip name or index to sample into a multi-frame .vsvox",
    )
    p.add_argument(
        "--fps",
        type=float,
        default=12.0,
        help="Sampling FPS for --animation-clip (default: 12.0)",
    )
    return p


def _run_import_3d(argv: list[str]) -> int:
    parser = _build_import_3d_parser()
    args = parser.parse_args(argv)

    bundle_dir = Path(args.bundle_dir).expanduser().resolve()
    if not bundle_dir.exists():
        print(f"[error] Sculta bundle directory not found: {bundle_dir}", file=sys.stderr)
        return 1

    if getattr(args, "animation_clip", None) is not None:
        from engine import mesh_voxelizer as engine_mv

        glb_file = bundle_dir
        if bundle_dir.is_dir():
            cands = sorted(bundle_dir.glob("*.glb"))
            if not cands:
                print(f"[error] No .glb file found inside {bundle_dir} for --animation-clip", file=sys.stderr)
                return 1
            glb_file = cands[0]
        asset_id = _sanitize_id(args.asset_id or glb_file.stem)
        out_dir = Path(args.out).expanduser().resolve()
        out_dir.mkdir(parents=True, exist_ok=True)
        t0 = time.perf_counter()
        try:
            res = engine_mv.voxelize_glb_animation_to_vsvox(
                glb_file,
                out_dir,
                animation_clip=args.animation_clip,
                fps=float(args.fps),
                target_max_dim=int(args.slices or 32),
                asset_id=asset_id,
            )
        except (ValueError, OSError, FileNotFoundError, struct.error, EOFError, json.JSONDecodeError) as exc:
            print(f"[error] import-3d --animation-clip failed: {exc}", file=sys.stderr)
            return 1
        ms = (time.perf_counter() - t0) * 1000.0
        print(
            f"[import-3d:anim] {glb_file.name} clip='{res['clip_name']}' -> {res['vsvox_path']} "
            f"({res['frame_count']} frames @ {res['fps']} fps, {ms:.1f} ms)"
        )
        return 0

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
    try:
        result = engine_pipeline.run_sculta_bundle_pipeline(
            bundle_dir,
            pipeline_preset=preset,
            asset_overrides=None,
            quality="bake",
            include_maps=include_maps,
            axis_convention_override=args.axis_convention,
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
    except (ValueError, OSError, FileNotFoundError, struct.error, EOFError, json.JSONDecodeError) as exc:
        print(f"[error] {exc}", file=sys.stderr)
        return 1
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

    if getattr(args, "orientation_sheet", False):
        import tempfile
        from engine import motion_qa as engine_mqa

        vs_meta = metadata.get("vsvox") if isinstance(metadata.get("vsvox"), dict) else None
        cand_vs = out_dir / str(vs_meta["file"]) if (vs_meta and vs_meta.get("file")) else None
        try:
            if cand_vs is not None and cand_vs.is_file():
                orient_res = engine_mqa.render_orientation_review_sheet(
                    cand_vs,
                    out_dir,
                    asset_id=asset_id,
                    category=getattr(args, "category", "any"),
                    current_axis_convention=args.axis_convention,
                )
            else:
                from engine import vsvox as engine_vsvox

                tmp_vs_bytes = engine_vsvox.build_vsvox_from_baked_parts(
                    result["baked_parts"],
                    result["view_bundle"],
                    preset,
                    precompute_df=False,
                    has_true_underside=True,
                )
                with tempfile.TemporaryDirectory(prefix="vs_orient_") as tmp_td:
                    tmp_vs_path = engine_vsvox.write_vsvox_file(
                        Path(tmp_td) / f"{asset_id}.vsvox", tmp_vs_bytes
                    )
                    orient_res = engine_mqa.render_orientation_review_sheet(
                        tmp_vs_path,
                        out_dir,
                        asset_id=asset_id,
                        category=getattr(args, "category", "any"),
                        current_axis_convention=args.axis_convention,
                    )
            orient_png = orient_res.get("png_path") or orient_res.get("sheet_path") or ""
            print(f"[orientation] {orient_png}")
        except (ValueError, OSError, EOFError) as exc:
            print(f"[error] orientation-sheet failed: {exc}", file=sys.stderr)
            return 1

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
    try:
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
    except (ValueError, OSError, FileNotFoundError, struct.error, EOFError, json.JSONDecodeError) as exc:
        print(f"[error] {exc}", file=sys.stderr)
        return 1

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
    p.add_argument(
        "--with-template",
        action="store_true",
        help="Also install the cloneable RTS starter template (rts_template/ + starter .vsvox assets + project.godot if missing) into the parent game project root",
    )
    p.add_argument(
        "--with-2d-template",
        action="store_true",
        help="Also install the playable 2D-native starter template (template_2d/ + prebuilt Path A assets + rts_template/maps/*.vsmap.json + project.godot if missing) into the parent game project root",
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
    if out_dir.exists() and not out_dir.is_dir():
        print(f"[error] Output path exists and is not a directory: {out_dir}", file=sys.stderr)
        return 1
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

    # Also bundle AI_MODEL_BUILDER_CONTRACT.md + STUDIO_CLI.json so LLMs inside the game repo can author new .vsvox assets!
    builder_doc = STUDIO_ROOT / "docs" / "AI_MODEL_BUILDER_CONTRACT.md"
    if builder_doc.is_file():
        shutil.copy2(builder_doc, out_dir / "AI_MODEL_BUILDER_CONTRACT.md")
        copied.append("AI_MODEL_BUILDER_CONTRACT.md")
    studio_cli_meta = {
        "sdk_version": APP_VERSION,
        "studio_root": str(STUDIO_ROOT),
        "cli_py": str(STUDIO_ROOT / "cli.py"),
    }
    (out_dir / "STUDIO_CLI.json").write_text(
        json.dumps(studio_cli_meta, indent=2) + "\n", encoding="utf-8"
    )
    copied.append("STUDIO_CLI.json")

    # Install Path A trio strictly into sibling `sprite_stack_2d/` (NEVER inside `voxel_path_b/`)
    path_a_src_dir = STUDIO_ROOT / "adapters" / "godot"
    path_a_dst_dir = out_dir.parent / "sprite_stack_2d"
    if args.clean and path_a_dst_dir.exists():
        shutil.rmtree(path_a_dst_dir)
    path_a_files = (
        "SpriteStack2D.gd",
        "SpriteStackMotion2D.gd",
        "SpriteStackVfx2D.gd",
        "SpriteStackBatch2D.gd",
        "SpriteStackAngleCache2D.gd",
        "VoxelTerrainCanvas2D.gd",
        "sprite_stack.gdshader",
        "sprite_stack_fast.gdshader",
        "voxel_terrain_canvas2d.gdshader",
        "pixel_presenter_2d.gdshader",
    )
    if any((path_a_src_dir / fname).is_file() for fname in path_a_files):
        path_a_dst_dir.mkdir(parents=True, exist_ok=True)
        for fname in path_a_files:
            src_pa = path_a_src_dir / fname
            if src_pa.is_file():
                shutil.copy2(src_pa, path_a_dst_dir / fname)
                copied.append(f"../sprite_stack_2d/{fname}")

    with_template = bool(getattr(args, "with_template", False))
    with_2d_template = bool(getattr(args, "with_2d_template", False))
    if with_template or with_2d_template:
        game_root = out_dir.parent.parent if out_dir.parent.name == "addons" else out_dir.parent
        repo_godot_dir = STUDIO_ROOT / "adapters" / "godot"
        if with_template:
            tpl_src = repo_godot_dir / "rts_template"
            tpl_dst = game_root / "rts_template"
            if tpl_src.is_dir():
                tpl_dst.mkdir(parents=True, exist_ok=True)
                for tf in sorted(tpl_src.rglob("*")):
                    if tf.is_file() and tf.suffix.lower() in {".gd", ".tscn", ".json"}:
                        rel_t = tf.relative_to(tpl_src)
                        dst_t = tpl_dst / rel_t
                        dst_t.parent.mkdir(parents=True, exist_ok=True)
                        shutil.copy2(tf, dst_t)
                        copied.append(f"../rts_template/{str(rel_t).replace(chr(92), '/')}")
            assets_src = repo_godot_dir / "vertical_slice" / "assets"
            assets_dst = game_root / "assets"
            if assets_src.is_dir():
                assets_dst.mkdir(parents=True, exist_ok=True)
                for af in sorted(assets_src.iterdir()):
                    if af.is_file() and (af.name.endswith(".vsvox") or af.name.endswith(".vsvox.json")):
                        dst_a = assets_dst / af.name
                        if args.clean or not dst_a.exists():
                            shutil.copy2(af, dst_a)
                            copied.append(f"../assets/{af.name}")
                mm_src = assets_src / "match_manifests"
                if mm_src.is_dir():
                    mm_dst = assets_dst / "match_manifests"
                    mm_dst.mkdir(parents=True, exist_ok=True)
                    for mf in sorted(mm_src.glob("*.json")):
                        if mf.is_file():
                            dst_m = mm_dst / mf.name
                            if args.clean or not dst_m.exists():
                                shutil.copy2(mf, dst_m)
                                copied.append(f"../assets/match_manifests/{mf.name}")
        else:
            maps_src = repo_godot_dir / "rts_template" / "maps"
            if maps_src.is_dir():
                maps_dst = game_root / "rts_template" / "maps"
                if args.clean and maps_dst.exists():
                    shutil.rmtree(maps_dst)
                maps_dst.mkdir(parents=True, exist_ok=True)
                for mf in sorted(maps_src.glob("*.vsmap.json")):
                    if mf.is_file():
                        shutil.copy2(mf, maps_dst / mf.name)
                        copied.append(f"../rts_template/maps/{mf.name}")

        if with_2d_template:
            tpl2d_src = repo_godot_dir / "template_2d"
            if tpl2d_src.is_dir():
                tpl2d_dst = game_root / "template_2d"
                if args.clean and tpl2d_dst.exists():
                    shutil.rmtree(tpl2d_dst)
                tpl2d_dst.mkdir(parents=True, exist_ok=True)
                for tf in sorted(tpl2d_src.rglob("*")):
                    if tf.is_file() and tf.suffix.lower() in {".gd", ".tscn", ".json", ".png"}:
                        rel_t = tf.relative_to(tpl2d_src)
                        dst_t = tpl2d_dst / rel_t
                        dst_t.parent.mkdir(parents=True, exist_ok=True)
                        shutil.copy2(tf, dst_t)
                        copied.append(f"../template_2d/{str(rel_t).replace(chr(92), '/')}")

        proj_file = game_root / "project.godot"
        if not proj_file.exists():
            cfg_name = "VoxelStackRTS" if with_template else "VoxelStack2D"
            main_scene = (
                "res://rts_template/RtsStarterScene.tscn"
                if with_template
                else "res://template_2d/Game2DStarterScene.tscn"
            )
            proj_file.write_text(
                'config_version=5\n\n'
                '[application]\n'
                f'config/name="{cfg_name}"\n'
                f'run/main_scene="{main_scene}"\n\n'
                '[rendering]\n'
                'renderer/rendering_method="forward_plus"\n'
                'textures/canvas_textures/default_texture_filter=0\n'
                'anti_aliasing/quality/msaa_3d=0\n'
                'anti_aliasing/quality/screen_space_aa=0\n',
                encoding="utf-8",
            )
            copied.append("../project.godot")

    rel_hint = out_dir.name
    if out_dir.parent.name == "addons":
        rel_hint = f"addons/{out_dir.name}"
    print(f"[install-sdk] Installed VoxelStack Path B SDK v{APP_VERSION} ({len(copied)} files) -> {out_dir}")
    for f in copied:
        print(f"  + {f}")
    print("\n--- Paste these 3 lines into your game repository's root AGENTS.md / CLAUDE.md ---")
    print(f"- Voxel rendering & physics use the VoxelStack Path B Drop-In SDK at `{rel_hint}/`.")
    print(f"- ALWAYS read `{rel_hint}/LLM_CONTRACT.md` BEFORE editing any scene, camera, unit, or shader.")
    print(f"- To build/import new `.vsvox` models, read `{rel_hint}/AI_MODEL_BUILDER_CONTRACT.md` and run `python3 {STUDIO_ROOT / 'cli.py'} ...` (path saved in `{rel_hint}/STUDIO_CLI.json`).")
    print("----------------------------------------------------------------------------------")
    return 0


def _parse_target_size_wdz(raw: str | None) -> tuple[int, int, int] | None:
    if not raw:
        return None
    toks = [t.strip() for t in str(raw).lower().replace(",", "x").split("x") if t.strip()]
    if len(toks) != 3:
        raise ValueError(f"Expected --target-size as WxDxZ (e.g. 28x38x17), got {raw!r}")
    return (max(2, int(toks[0])), max(2, int(toks[1])), max(2, int(toks[2])))


def _build_build_csg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py build-csg",
        description="Compile a hierarchical vscsg/1 JSON spec (+ optional --ref numeric fitting & de-lighting) to .vsvox + .vsvox.json.",
    )
    p.add_argument("spec_json", type=str, help="Path to vscsg/1 JSON specification")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    p.add_argument("--ref", type=str, default=None, help="Optional single reference image (.png/.jpg) for critic/fitting")
    p.add_argument("--fit", action="store_true", help="Run deterministic NumPy parametric coordinate-descent fitting against --ref")
    p.add_argument("--project-colors", action="store_true", help="Run normalized Linear-RGB de-lighting & albedo projection from --ref")
    p.add_argument("--strip-outline", type=str, choices=["auto", "0", "1"], default="auto", help="Strip 1px dark outline from --ref")
    p.add_argument("--projection", type=str, choices=["ortho", "perspective"], default="ortho", help="Reference projection gate threshold")
    p.add_argument("--yaw", type=float, default=45.0, help="Initial reference yaw in degrees (default: 45.0)")
    p.add_argument("--elev", type=float, default=42.8, help="Initial reference elevation in degrees (default: 42.8)")
    p.add_argument("--fix-pose", action="store_true", help="Lock --yaw/--elev without 2D pose search")
    p.add_argument("--sun-az", type=float, default=None, help="Optional explicit reference sun azimuth (deg)")
    p.add_argument("--sun-el", type=float, default=None, help="Optional explicit reference sun elevation (deg)")
    p.add_argument("--art-scale", type=int, default=None, help="Explicit integer pixel-art upscale factor on --ref")
    p.add_argument("--target-size", type=str, default=None, help="Optional WxDxZ target voxel size for high-res concept art")
    p.add_argument("--preset", type=str, default="armor", help="Preset category (default: armor)")
    p.add_argument("--kit-dir", type=str, default=None, help="Optional root directory for resolving extends/use relative JSON files")
    p.add_argument("--drop-floating", action="store_true", help="Automatically remove disconnected floating voxel dust")
    p.add_argument("--weld-gaps", type=int, choices=[0, 1, 2], default=0, help="Deterministically bridge 1- or 2-voxel gaps between 6-connected islands (0=off, default: 0)")
    p.add_argument("--weld-max-cells", type=int, default=12, help="Max bridge voxels per part for --weld-gaps (default: 12)")
    return p


def _run_build_csg(argv: list[str]) -> int:
    from engine import csg_voxel as engine_csg
    from engine import distance_field as engine_df
    from engine import inverse_ref as engine_inv
    from engine import palette as engine_palette
    from engine import vsvox as engine_vsvox

    parser = _build_build_csg_parser()
    args = parser.parse_args(argv)

    spec_path = Path(args.spec_json).expanduser().resolve()
    if not spec_path.is_file():
        print(f"[error] CSG spec not found: {spec_path}", file=sys.stderr)
        return 1

    base_dir = Path(args.kit_dir).expanduser().resolve() if args.kit_dir else spec_path.parent
    t0 = time.perf_counter()
    try:
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        if not isinstance(spec, dict):
            print(f"[error] Invalid CSG spec '{spec_path.name}': expected JSON object", file=sys.stderr)
            return 1
        val = engine_csg.csg_validate(spec, base_dir=base_dir)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] Failed to read CSG spec '{spec_path.name}': {exc}", file=sys.stderr)
        return 1
    out_dir = Path(args.out).expanduser().resolve()
    try:
        out_dir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(f"[error] Failed to create output directory '{out_dir}': {exc}", file=sys.stderr)
        return 1
    asset_id = _sanitize_id(args.asset_id or str(spec.get("asset_id") or spec_path.stem))

    if not val["ok"]:
        audit_err = {"pass_gate": False, "csg_validation": val}
        (out_dir / f"{asset_id}_diff_audit.json").write_text(json.dumps(audit_err, indent=2), encoding="utf-8")
        print(f"[error] Invalid CSG spec ({len(val['errors'])} errors):", file=sys.stderr)
        for e in val["errors"]:
            print(f"  - {e}", file=sys.stderr)
        return 2

    try:
        bundle = engine_csg.compile_csg_spec(
            spec,
            drop_floating=bool(args.drop_floating),
            strict=True,
            base_dir=base_dir,
            weld_gaps=int(args.weld_gaps),
            weld_max_cells=int(args.weld_max_cells),
        )
    except (ValueError, OSError, EOFError) as exc:
        print(f"[error] CSG compile failed: {exc}", file=sys.stderr)
        return 1
    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    can_dz = float(bundle["canonical_dz"])

    fit_meta: dict[str, Any] | None = None
    delight_meta: dict[str, Any] | None = None
    norm_info: dict[str, Any] | None = None

    if args.ref:
        from PIL import UnidentifiedImageError

        ref_path = Path(args.ref).expanduser().resolve()
        if not ref_path.is_file():
            print(f"[error] Reference image not found: {ref_path}", file=sys.stderr)
            return 1
        try:
            target_wdz = _parse_target_size_wdz(args.target_size)
            norm = engine_inv.normalize_reference_image(
                str(ref_path),
                art_scale=args.art_scale,
                target_size_wdz=target_wdz,
                yaw_deg=float(args.yaw),
                elev_deg=float(args.elev),
                canonical_dz=can_dz,
                strip_outline=args.strip_outline,
            )
            ref_rgba = norm["rgba"]
            ref_alpha = norm["alpha"]
            norm_info = {"scale_info": norm["scale_info"], "outline_info": norm["outline_info"], "tight_size_hw": list(norm["tight_size_hw"])}

            pose = engine_inv.register_pose_huber_chamfer(
                bundle["parts"],
                ref_alpha,
                canonical_dz=can_dz,
                init_yaw_deg=float(args.yaw),
                init_elev_deg=float(args.elev),
                fix_pose=bool(args.fix_pose),
            )
            use_yaw = float(pose["yaw_deg"])
            use_elev = float(pose["elev_deg"])
            use_sc = pose["screen_center_xy"]

            if args.fit:
                fit_res = engine_inv.fit_csg_spec_to_reference(
                    spec,
                    ref_rgba,
                    yaw_deg=use_yaw,
                    elev_deg=use_elev,
                    screen_center_xy=use_sc,
                    drop_floating=bool(args.drop_floating),
                )
                spec = fit_res["spec"]
                bundle = fit_res["compiled"]
                if "screen_center_xy" in fit_res:
                    use_sc = fit_res["screen_center_xy"]
                fit_meta = {
                    "init_iou": round(float(fit_res["init_iou"]), 4),
                    "final_iou": round(float(fit_res["final_iou"]), 4),
                    "evals": int(fit_res["evals"]),
                    "elapsed_ms": float(fit_res["elapsed_ms"]),
                }

            sun_dir_for_sheet: tuple[float, float, float] | list[float] = (0.42, 0.48, 0.77)
            if args.project_colors:
                pal_colors = bundle.get("palette") or engine_palette.resolve_active_palette_colors(preset) or None
                delight_meta = engine_inv.delight_and_project_albedo(
                    bundle["parts"],
                    ref_rgba,
                    yaw_deg=use_yaw,
                    elev_deg=use_elev,
                    screen_center_xy=use_sc,
                    canonical_dz=can_dz,
                    sun_az_deg=args.sun_az,
                    sun_el_deg=args.sun_el,
                    palette_colors=pal_colors,
                    ao_strength=float(preset.get("ao_strength", 0.35)),
                    use_csg_tags=True,
                )
                sun_dir_for_sheet = delight_meta["sun_dir"]

            sheet, audit = engine_inv.build_critic_sheet_and_audit(
                bundle["parts"],
                ref_rgba,
                yaw_deg=use_yaw,
                elev_deg=use_elev,
                screen_center_xy=use_sc,
                canonical_dz=can_dz,
                projection=args.projection,
                sun_dir_w=sun_dir_for_sheet,
                csg_validation=val,
                extra_meta={
                    "normalization": norm_info,
                    "fit": fit_meta,
                    "delight": delight_meta,
                },
            )
            sheet.save(out_dir / f"{asset_id}_critic_sheet.png")
            (out_dir / f"{asset_id}_diff_audit.json").write_text(json.dumps(audit, indent=2), encoding="utf-8")
            print(
                f"[build-csg] Critic IoU={audit['silhouette_iou']:.4f} (gate={audit['iou_threshold']}) | "
                f"dE={audit['mean_delta_e_oklab']:.4f} | pass={audit['pass_gate']}"
            )
        except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
            print(f"[error] build-csg --ref failed for '{asset_id}': {exc}", file=sys.stderr)
            return 1

    # Save fitted/canonical .vscsg.json + binary .vsvox + anti-hallucination .vsvox.json manifest
    (out_dir / f"{asset_id}.vscsg.json").write_text(json.dumps(spec, indent=2), encoding="utf-8")
    vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
        bundle,
        ao_strength=float(preset.get("ao_strength", 0.35)),
        precompute_df="on",
        has_true_underside=True,
    )
    vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{asset_id}.vsvox", vsvox_bytes)
    man = engine_vsvox.write_vsvox_manifest(vs_path, vsvox_bytes)
    if bundle.get("motion_meta") or bundle.get("review") or bundle.get("clips"):
        from engine import motion_qa as engine_mqa
        man = engine_mqa.enrich_vsvox_manifest_with_motion_meta(vs_path, bundle)
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[build-csg] {asset_id} -> {vs_path} ({len(vsvox_bytes) / 1024.0:.2f} KB, "
        f"{len(man['part_ids'])} parts, {elapsed_ms:.1f} ms)"
    )
    return 0


def _build_refine_ref_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py refine-ref",
        description="Refine an imported .glb/.vox/.vsvox asset against a single reference image (Pose -> Carve -> De-Light -> Splitter -> .vsvox).",
    )
    p.add_argument("model_input", type=str, help="Input .glb, .obj, .vox, .vsvox, or .png (with --from-png)")
    p.add_argument("--ref", type=str, required=False, default=None, help="Reference sprite/concept image (.png/.jpg; optional when --from-png is set)")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    p.add_argument("--from-png", action="store_true", help="Zero-LLM single-PNG silhouette extrusion into .vsvox (Union of Inscribed Balls / bevel)")
    p.add_argument("--thickness-profile", choices=["bevel", "rounded"], default="rounded", help="Depth profile for --from-png (default: rounded)")
    p.add_argument("--back-fill", choices=["plain", "mirrored"], default="mirrored", help="Back-face coloring policy for --from-png (default: mirrored)")
    p.add_argument("--breathing-idle-4f", action="store_true", help="Also emit deterministic 4-frame DP seam-carving breathing idle strip & APNG for --from-png")
    p.add_argument("--split", type=str, default="auto", help="Part splitting AFTER de-lighting: 'auto', 'none', or path to parts.json")
    p.add_argument("--mirror-x", action="store_true", help="Enable per-part stereo-mirror carving around estimated x_sym")
    p.add_argument("--max-carve", type=int, default=2, help="Max surface carve depth in voxels (default: 2)")
    p.add_argument("--strip-outline", type=str, choices=["auto", "0", "1"], default="auto")
    p.add_argument("--projection", type=str, choices=["ortho", "perspective"], default="ortho")
    p.add_argument("--yaw", type=float, default=45.0)
    p.add_argument("--elev", type=float, default=42.8)
    p.add_argument("--fix-pose", action="store_true")
    p.add_argument("--sun-az", type=float, default=None)
    p.add_argument("--sun-el", type=float, default=None)
    p.add_argument("--art-scale", type=int, default=None)
    p.add_argument("--target-size", type=str, default=None, help="Optional WxDxZ voxel grid size (default: 36x44x24 for .glb)")
    p.add_argument("--preset", type=str, default="armor")
    return p


def _run_refine_ref(argv: list[str]) -> int:
    import numpy as np
    from PIL import UnidentifiedImageError
    from engine import csg_voxel as engine_csg
    from engine import distance_field as engine_df
    from engine import inverse_ref as engine_inv
    from engine import maps as engine_maps
    from engine import materials as engine_materials
    from engine import mesh_voxelizer as engine_mv
    from engine import palette as engine_palette
    from engine import splitter as engine_splitter
    from engine import types as engine_types
    from engine import vox_importer as engine_vox
    from engine import slice_importer as engine_slices
    from engine import vsvox as engine_vsvox

    parser = _build_refine_ref_parser()
    args = parser.parse_args(argv)

    src_path = Path(args.model_input).expanduser().resolve()
    if not src_path.is_file():
        print(f"[error] Model input not found: {src_path}", file=sys.stderr)
        return 1

    if bool(args.from_png):
        from engine import png_extruder as engine_png

        out_dir = Path(args.out).expanduser().resolve()
        out_dir.mkdir(parents=True, exist_ok=True)
        asset_id = _sanitize_id(args.asset_id or src_path.stem)
        target_wdz = _parse_target_size_wdz(args.target_size)
        t_max = max(target_wdz[:2]) if target_wdz is not None else 32
        t0 = time.perf_counter()
        try:
            res = engine_png.extrude_png_to_vsvox(
                src_path,
                out_dir,
                asset_id=asset_id,
                target_size=int(t_max),
                thickness_profile=str(args.thickness_profile),
                back_fill=str(args.back_fill),
            )
            if bool(args.breathing_idle_4f):
                idle_res = engine_png.generate_breathing_idle_4f(src_path, out_dir=out_dir, asset_id=asset_id)
                res["breathing_idle_4f"] = {
                    "sheet_path": idle_res["sheet_path"],
                    "apng_path": idle_res["apng_path"],
                }
        except (ValueError, OSError, FileNotFoundError) as exc:
            print(f"[error] refine-ref --from-png failed: {exc}", file=sys.stderr)
            return 1
        ms = (time.perf_counter() - t0) * 1000.0
        print(
            f"[refine-ref:from-png] {src_path.name} -> {res['vsvox_path']} "
            f"({res['dims_wdz']}, {res['voxel_count']} voxels, profile={res['thickness_profile']}, {ms:.1f} ms)"
        )
        return 0

    if not args.ref:
        print("[error] --ref is required unless --from-png is specified", file=sys.stderr)
        return 1
    ref_path = Path(args.ref).expanduser().resolve()
    if not ref_path.is_file():
        print(f"[error] Reference image not found: {ref_path}", file=sys.stderr)
        return 1

    try:
        t0 = time.perf_counter()
        out_dir = Path(args.out).expanduser().resolve()
        out_dir.mkdir(parents=True, exist_ok=True)
        asset_id = _sanitize_id(args.asset_id or src_path.stem)
        preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
        target_wdz = _parse_target_size_wdz(args.target_size)
        can_dz = 1.0

        # 1. Load source 3D volume (.vox, .glb/.obj, or .vsvox)
        ext = src_path.suffix.lower()
        if ext == ".vox":
            vx = engine_vox.load_vox_volume(src_path, target_footprint_px=0, quality="bake", mirror_x=False)
            occ = np.asarray(vx["occ"], dtype=bool)
            base_rgb = np.asarray(vx["base_rgb"], dtype=np.uint8)
            em_raw = np.asarray(vx.get("emissive_override", np.zeros(occ.shape, dtype=np.float32)), dtype=np.float32)
        elif ext in (".glb", ".obj"):
            mesh_dict, _ = engine_mv.load_mesh_parts(src_path)
            verts_list = [v for (v, _f) in mesh_dict.values() if v.size]
            if not verts_list:
                print(f"[error] No mesh geometry found in {src_path}", file=sys.stderr)
                return 1
            all_v = np.concatenate(verts_list, axis=0)
            wmin = all_v.min(axis=0)
            wmax = all_v.max(axis=0)
            span = np.maximum(wmax - wmin, 1e-4)
            if target_wdz is not None:
                W, D, Z = target_wdz
            else:
                max_s = float(span.max())
                W = max(8, int(round(40.0 * span[0] / max_s)))
                D = max(8, int(round(40.0 * span[1] / max_s)))
                Z = max(6, int(round(40.0 * span[2] / max_s)))
            occ = np.zeros((Z, D, W), dtype=bool)
            for verts, faces in mesh_dict.values():
                if verts.size and faces.size:
                    occ |= engine_mv.voxelize_mesh_to_grid(verts, faces, wmin, wmax, (Z, D, W))
            base_rgb = np.full((Z, D, W, 3), 140, dtype=np.uint8)
            em_raw = np.zeros((Z, D, W), dtype=np.float32)
        elif ext == ".vsvox":
            dec = engine_vsvox.decode_vsvox(src_path.read_bytes(), build_gpu_grids=True)
            p0 = dec["parts"][0]
            occ = np.asarray(p0["occ"], dtype=bool)
            Zp, Dp, Wp = occ.shape
            int_rgb = np.asarray(p0.get("interior_rgb", (140, 140, 140)), dtype=np.uint8)
            base_rgb = np.zeros((Zp, Dp, Wp, 3), dtype=np.uint8)
            base_rgb[occ] = int_rgb
            em_raw = np.zeros((Zp, Dp, Wp), dtype=np.float32)
            sc = p0.get("skin_coords")
            if sc is None:
                sc = np.argwhere(engine_df.extract_skin_mask(occ))
            sc = np.asarray(sc, dtype=np.int32)
            if sc.shape[0] > 0:
                s0 = np.asarray(p0["skin_tex0_rgb"], dtype=np.uint8)
                s1 = np.asarray(p0["skin_tex1_rgba"], dtype=np.uint8)
                base_rgb[sc[:, 0], sc[:, 1], sc[:, 2]] = s0
                em_raw[sc[:, 0], sc[:, 1], sc[:, 2]] = (s1[:, 2] & 0x0F).astype(np.float32) / np.float32(15.0)
            can_dz = float(dec.get("canonical_dz", 1.0))
        else:
            print(f"[error] Unsupported model extension '{ext}' (expected .glb/.obj/.vox/.vsvox)", file=sys.stderr)
            return 1

        # 2. Normalize reference image (strip_outline + Grid-Phase or W_proj x H_proj target scaling)
        norm = engine_inv.normalize_reference_image(
            str(ref_path),
            art_scale=args.art_scale,
            target_size_wdz=target_wdz,
            yaw_deg=float(args.yaw),
            elev_deg=float(args.elev),
            canonical_dz=can_dz,
            strip_outline=args.strip_outline,
        )
        ref_rgba = norm["rgba"]
        ref_alpha = norm["alpha"]

        # 3. Estimate exact 3D bilateral symmetry plane `x_sym` via mirror-IoU (immune to side radars!)
        Z, D, W = occ.shape
        x_sym = engine_inv.estimate_symmetry_x(occ)
        cp_single = engine_csg.CompiledCsgPart(
            part_id="base_hull",
            parent_id=None,
            parent_idx=-1,
            occ=occ.copy(),
            rgb=base_rgb.copy(),
            albedo_ao_rgb=None,
            color_tag_ids=np.zeros((Z, D, W), dtype=np.int16),
            color_tag_names=["mesh"],
            team_mask=np.zeros((Z, D, W), dtype=np.float32),
            emissive_mask=em_raw.copy(),
            material_ids=np.full((Z, D, W), -1, dtype=np.int16),
            pivot_xyz=(float(x_sym), float(D) * 0.5, 0.0),
            attach_xyz=(0.0, 0.0, 0.0),
            mirror_x=bool(args.mirror_x),
        )
        parts_work = [cp_single]

        # 4. Register pose via Huber-Chamfer (no centroid bias)
        pose = engine_inv.register_pose_huber_chamfer(
            parts_work,
            ref_alpha,
            canonical_dz=can_dz,
            init_yaw_deg=float(args.yaw),
            init_elev_deg=float(args.elev),
            fix_pose=bool(args.fix_pose),
        )
        use_yaw, use_elev, use_sc = float(pose["yaw_deg"]), float(pose["elev_deg"]), pose["screen_center_xy"]

        # 5. Bounded stereo-mirror carving around exact `u_sym`
        carve_meta = {"voxels_carved": 0}
        if int(args.max_carve) > 0:
            carve_meta = engine_inv.apply_per_part_stereo_carve(
                parts_work,
                ref_alpha,
                yaw_deg=use_yaw,
                elev_deg=use_elev,
                screen_center_xy=use_sc,
                canonical_dz=can_dz,
                max_carve_depth=int(args.max_carve),
            )

        # 6. Physically normalized Linear-RGB de-lighting + cast-shadow ghost inpaint + Zero-AO^2 BEFORE splitting!
        pal_colors = engine_palette.resolve_active_palette_colors(preset) or None
        delight_meta = engine_inv.delight_and_project_albedo(
            parts_work,
            ref_rgba,
            yaw_deg=use_yaw,
            elev_deg=use_elev,
            screen_center_xy=use_sc,
            canonical_dz=can_dz,
            sun_az_deg=args.sun_az,
            sun_el_deg=args.sun_el,
            palette_colors=pal_colors,
            ao_strength=float(preset.get("ao_strength", 0.35)),
            use_csg_tags=False,
        )

        # 7. ONLY NOW: split articulated parts & inpaint clean under-turret roof via fixed `splitter.py`!
        vb = engine_types.ViewBundle(
            views=[],
            W=W,
            D=D,
            H=Z,
            orig_W=W,
            orig_D=D,
            orig_H=Z,
            scale_used=1.0,
            had_bg=False,
            raw_bboxes=[],
        )
        vol = engine_types.VoxelVolume(
            occ=cp_single.occ,
            thin_mask=np.zeros_like(cp_single.occ, dtype=bool),
            view_bundle=vb,
            z_height_px=Z,
        )
        split_mode = str(args.split or "auto").strip()
        split_regions: list[engine_types.PartRegion] = []
        if split_mode.lower() not in ("none", "0", "off", "false"):
            if split_mode.lower() == "auto":
                cat_l = str(preset.get("category", "")).lower()
                tpl = "heli_rotors" if ("heli" in cat_l or "air" in cat_l) else ("warship_guns" if "ship" in cat_l else "defense_turret")
                suggested, _ = engine_splitter.suggest_auto_fit_parts(vol, template=tpl)
                split_regions = [engine_types.part_region_from_dict(d) for d in suggested]
            else:
                p_json = Path(split_mode).expanduser().resolve()
                raw_p = json.loads(p_json.read_text(encoding="utf-8"))
                plist = raw_p.get("parts", raw_p) if isinstance(raw_p, dict) else raw_p
                split_regions = [engine_types.part_region_from_dict(d) for d in plist]

        sheet, audit = engine_inv.build_critic_sheet_and_audit(
            parts_work,
            ref_rgba,
            yaw_deg=use_yaw,
            elev_deg=use_elev,
            screen_center_xy=use_sc,
            canonical_dz=can_dz,
            projection=args.projection,
            sun_dir_w=delight_meta["sun_dir"],
            extra_meta={"carve": carve_meta, "delight": delight_meta, "x_sym": round(x_sym, 2)},
        )
        sheet.save(out_dir / f"{asset_id}_critic_sheet.png")
        (out_dir / f"{asset_id}_diff_audit.json").write_text(json.dumps(audit, indent=2), encoding="utf-8")

        # Encode final .vsvox (either via fixed `split_and_inpaint_parts` or direct single-part bundle)
        if split_regions:
            clean_alb = cp_single.albedo_ao_rgb if cp_single.albedo_ao_rgb is not None else cp_single.rgb
            normals = engine_maps.compute_sdf_normals(cp_single.occ, sigma=1.2, canonical_dz=can_dz)
            ao_arr = engine_maps.compute_voxel_ao(cp_single.occ)
            mat_ids = engine_materials.classify_material_ids(cp_single.occ, clean_alb, cp_single.emissive_mask, cp_single.team_mask, normals)
            alpha_u8 = np.where(cp_single.occ, np.uint8(255), np.uint8(0))[..., None]
            col_rgba = np.concatenate([clean_alb, alpha_u8], axis=-1)
            norm_rgba = engine_maps.encode_normal_map(normals, cp_single.occ, convention="opengl")
            em_u8 = np.clip(np.round(cp_single.emissive_mask * 255.0), 0, 255).astype(np.uint8)
            em_rgba = np.concatenate([clean_alb, em_u8[..., None]], axis=-1)
            tm_u8 = np.clip(np.round(cp_single.team_mask * 255.0), 0, 255).astype(np.uint8)
            tm_rgba = np.stack([tm_u8, tm_u8, tm_u8, tm_u8], axis=-1)
            full_maps = {
                "color_lit": col_rgba,
                "color_unlit": col_rgba.copy(),
                "albedo_ao_rgb": clean_alb.copy(),
                "material_ids": mat_ids,
                "normal_rgba": norm_rgba,
                "emissive_rgba": em_rgba,
                "team_rgba": tm_rgba,
                "ao": ao_arr,
            }
            baked_parts = engine_splitter.split_and_inpaint_parts(vol, full_maps, split_regions, preset)
            vsvox_bytes = engine_vsvox.build_vsvox_from_baked_parts(
                baked_parts,
                vb,
                preset,
                precompute_df="on",
                has_true_underside=True,
                default_elev_deg=float(args.elev),
            )
        else:
            vsvox_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
                {
                    "parts": parts_work,
                    "canonical_dz": can_dz,
                    "default_elev_deg": float(args.elev),
                    "palette": pal_colors or [],
                    "sockets": [],
                },
                ao_strength=float(preset.get("ao_strength", 0.35)),
                precompute_df="on",
                has_true_underside=True,
            )

        vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{asset_id}.vsvox", vsvox_bytes)
        man = engine_vsvox.write_vsvox_manifest(vs_path, vsvox_bytes)
    except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
        print(f"[error] refine-ref failed for '{src_path.name}': {exc}", file=sys.stderr)
        return 1
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[refine-ref] {asset_id} -> {vs_path} (IoU={audit['silhouette_iou']:.4f}, "
        f"{len(man['part_ids'])} parts, {elapsed_ms:.1f} ms)"
    )
    return 0


def _run_import_slices(argv: list[str]) -> int:
    from engine import slice_importer as engine_slices
    from engine import vsvox as engine_vsvox

    parser = argparse.ArgumentParser(
        prog="cli.py import-slices",
        description="Compile native .aseprite/.ase, Path A metadata.json, raw PNG slice strip/grid (+ *_material.png), or named clips dir -> .vsvox (+ TLV ANIM).",
    )
    parser.add_argument("input", help=".aseprite/.ase file, Path A folder/metadata.json, raw PNG strip/sheet, or named clips directory (idle.png, walk.png, ...)")
    parser.add_argument("--out", required=True, help="Output directory for <asset_id>.vsvox and <asset_id>.vsvox.json")
    parser.add_argument("--asset-id", default=None, help="Output asset id (defaults to input stem)")
    parser.add_argument("--part-id", default="base_hull", help="Part id for raw PNG/clips imports")
    parser.add_argument("--slice-size", default=None, help="Explicit WxH slice size (e.g. 16x16; auto-inferred if omitted)")
    parser.add_argument("--frames", type=int, default=None, help="Number of animation frames in a raw PNG sheet")
    parser.add_argument("--z-order", choices=["bottom-to-top", "top-to-bottom"], default="bottom-to-top", help="Slice Z stacking order")
    parser.add_argument("--clips-json", default=None, help="Optional JSON file defining clips array")
    parser.add_argument("--sockets-json", default=None, help="Optional JSON file defining sockets + optional socket_deltas")
    parser.add_argument("--ao-strength", type=float, default=None, help="3D AO strength (default: 0.0 for Path A metadata / @meta ao_baked, 0.25 for raw PNG/.aseprite)")
    parser.add_argument("--normal-sigma", type=float, default=0.85, help="SDF normal smoothing sigma (default 0.85 thin-limb safe)")
    parser.add_argument("--canonical-dz", type=float, default=None, help="Physical Z height per slice (default: 1.0 or @meta canonical_dz)")
    parser.add_argument("--elev", type=float, default=None, help="Default camera elevation deg (default: 42.8 or @meta default_elev_deg)")
    parser.add_argument("--precompute-df", choices=["on", "off", "auto"], default="on", help="Precompute Chebyshev L-inf DF + Grid3D")
    parser.add_argument("--watch", action="store_true", help="Watch input .aseprite/PNGs/JSON and hot-rebuild .vsvox in ~15-30 ms on save")
    parser.add_argument("--watch-once", action="store_true", help="Run a single watch rebuild pass and exit cleanly (useful for CI/scripting)")
    args = parser.parse_args(argv)

    src = Path(args.input)
    if not src.exists():
        print(f"Error: input path does not exist: {src}", file=sys.stderr)
        return 1

    from PIL import UnidentifiedImageError

    asset_id = _sanitize_id(args.asset_id or (src.parent.name if src.name.lower() == "metadata.json" else src.stem))
    try:
        slice_sz = None
        if args.slice_size:
            toks = str(args.slice_size).lower().replace("×", "x").split("x")
            if len(toks) != 2:
                print(f"[error] invalid --slice-size '{args.slice_size}' (expected WxH)", file=sys.stderr)
                return 1
            sw, sh = int(toks[0]), int(toks[1])
            if sw <= 0 or sh <= 0:
                print(f"[error] invalid --slice-size '{args.slice_size}' (width and height must be > 0)", file=sys.stderr)
                return 1
            slice_sz = (sw, sh)

        if args.frames is not None and int(args.frames) <= 0:
            print(f"[error] invalid --frames {args.frames} (must be > 0)", file=sys.stderr)
            return 1

        clips_arg = None
        if args.clips_json:
            raw_c = json.loads(Path(args.clips_json).read_text(encoding="utf-8"))
            clips_arg = raw_c.get("clips", raw_c) if isinstance(raw_c, dict) else list(raw_c)

        sockets_arg = None
        socket_deltas_arg = None
        if args.sockets_json:
            raw_s = json.loads(Path(args.sockets_json).read_text(encoding="utf-8"))
            if isinstance(raw_s, dict):
                sockets_arg = raw_s.get("sockets")
                socket_deltas_arg = raw_s.get("socket_deltas")
            elif isinstance(raw_s, list):
                sockets_arg = raw_s

        kw = dict(
            part_id=str(args.part_id),
            slice_size=slice_sz,
            frames=args.frames,
            z_order=str(args.z_order),
            clips=clips_arg,
            sockets=sockets_arg,
            socket_deltas=socket_deltas_arg,
            ao_strength=args.ao_strength,
            normal_sigma=float(args.normal_sigma),
            canonical_dz=args.canonical_dz,
            default_elev_deg=args.elev,
            precompute_df=str(args.precompute_df),
        )

        if args.watch or args.watch_once:
            engine_slices.watch_and_import_slices(
                src,
                Path(args.out),
                asset_id,
                max_rebuilds=(1 if args.watch_once else 0),
                **kw,
            )
            return 0

        t0 = time.perf_counter()
        payload, info = engine_slices.import_slices_to_vsvox(src, asset_id=asset_id, **kw)
        out_dir = Path(args.out)
        out_dir.mkdir(parents=True, exist_ok=True)
        vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{asset_id}.vsvox", payload)
        man = engine_vsvox.write_vsvox_manifest(vs_path, payload)
    except (json.JSONDecodeError, ValueError, OSError, EOFError, UnidentifiedImageError, Image.DecompressionBombError) as exc:
        print(f"[error] import-slices failed for '{src.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[import-slices] {asset_id} ({info['mode']}) -> {vs_path} "
        f"({len(payload):,} B, {len(man['part_ids'])} parts, {info['frames']} frames, "
        f"clips={man.get('clip_ids', [])}, {ms:.1f} ms)"
    )
    return 0


def _run_export_aseprite(argv: list[str]) -> int:
    from engine import aseprite_importer as engine_aseprite

    parser = argparse.ArgumentParser(
        prog="cli.py export-aseprite",
        description="Losslessly export a .vsvox binary into a multi-part/animated .aseprite file with @meta.",
    )
    parser.add_argument("vsvox_file", help="Path to input .vsvox binary file")
    parser.add_argument("-o", "--out", required=True, help="Output .aseprite file path")
    args = parser.parse_args(argv)

    src = Path(args.vsvox_file).expanduser().resolve()
    if not src.is_file():
        print(f"Error: .vsvox file not found: {src}", file=sys.stderr)
        return 1

    t0 = time.perf_counter()
    try:
        info = engine_aseprite.export_vsvox_to_aseprite(src, args.out)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] export-aseprite failed for '{src.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[export-aseprite] {src.name} -> {info['file']} "
        f"({info['bytes']:,} B, {info['parts']} parts, {info['frames']} frames, "
        f"union={info['union_grid']}, clips={info['clips']}, {ms:.1f} ms)"
    )
    return 0


def _run_validate_asset(argv: list[str]) -> int:
    """Automated QA gate (`cli.py validate-asset <file.vsvox> [--role infantry|vehicle|aircraft|building]`)."""
    from engine import roster_builder as engine_roster

    parser = argparse.ArgumentParser(
        prog="cli.py validate-asset",
        description="Validate a .vsvox asset's GPU budgets, 32px slab fit, 26-conn floating voxels, sockets, and role invariants.",
    )
    parser.add_argument("vsvox_file", help="Path to .vsvox binary file")
    parser.add_argument(
        "--role",
        choices=["infantry", "vehicle", "aircraft", "building", "any"],
        default="any",
        help="Optional RTS unit role budget profile",
    )
    parser.add_argument("--json", action="store_true", help="Output compact machine-readable JSON only")
    args = parser.parse_args(argv)

    try:
        report = engine_roster.validate_vsvox_file(args.vsvox_file, role=args.role)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        if args.json:
            print(json.dumps({"ok": False, "file": str(args.vsvox_file), "errors": [str(exc)], "warnings": []}, indent=2))
        else:
            print(f"[error] validate-asset failed for '{Path(args.vsvox_file).name}': {exc}", file=sys.stderr)
        return 1
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


def _run_build_roster(argv: list[str]) -> int:
    from engine import roster_builder as engine_roster

    parser = argparse.ArgumentParser(
        prog="cli.py build-roster",
        description="Build, validate, and dual-atlas LRU audit a multi-faction vsroster/1 RTS roster.",
    )
    parser.add_argument("manifest", help="Path to vsroster/1 manifest JSON file")
    parser.add_argument("--out", "-o", type=str, default=None, help="Output directory for built .vsvox + roster_report.json")
    parser.add_argument("--force", action="store_true", help="Ignore SHA-256 incremental cache and rebuild all units")
    parser.add_argument("--json", action="store_true", help="Output machine-readable JSON report only")
    args = parser.parse_args(argv)

    try:
        report = engine_roster.build_faction_roster(args.manifest, out_dir=args.out, force=bool(args.force))
    except Exception as exc:
        err = {"ok": False, "manifest": str(args.manifest), "errors": [str(exc)], "warnings": []}
        print(json.dumps(err, indent=2))
        return 1

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        ab = report["atlas_budget"]
        print(
            f"[build-roster] {report['unit_count']} units (rebuilt={report['rebuilt']}, cached={report['cached']}) "
            f"| imp_sb={ab['impostor_steady_sb']}/{ab['impostor_cap_sb']} (peak={ab['impostor_peak_sb']}) "
            f"| shd_sb={ab['shadow_steady_sb']}/{ab['shadow_cap_sb']} (peak={ab['shadow_peak_sb']}) "
            f"| ok={report['ok']} ({report['elapsed_ms']} ms)"
        )
        for e in report["errors"]:
            print(f"  [error] {e}", file=sys.stderr)
    return 0 if report["ok"] else 1


def _run_generate_map(argv: list[str]) -> int:
    from engine import map_builder as engine_map

    parser = argparse.ArgumentParser(
        prog="cli.py generate-map",
        description="Generate a deterministic Q22.10 multi-biome, multi-layer RTS map (vsmap/1).",
    )
    parser.add_argument("--biome", choices=sorted(engine_map.BIOME_CONFIGS.keys()), default="temperate")
    parser.add_argument("--players", type=int, default=2, help="Number of players (2..8)")
    parser.add_argument("--seed", type=int, default=42, help="Deterministic generation seed")
    parser.add_argument("--name", type=str, default=None, help="Map name (defaults to <biome>_<players>p)")
    parser.add_argument("--grid", type=int, default=129, help="Odd vertex grid width/depth (33..513, default 129)")
    parser.add_argument("--cell-size", type=float, default=8.0, help="Voxel cell size (default 8.0)")
    parser.add_argument("--splat-size", type=int, default=128, help="Splatmap RGBA8 resolution (default 128)")
    parser.add_argument("--out", "-o", type=str, required=True, help="Output .vsmap.json path")
    parser.add_argument("--json", action="store_true", help="Print compact validation JSON summary")
    args = parser.parse_args(argv)

    map_name = args.name or f"{args.biome}_{args.players}p"
    if int(args.splat_size) <= 0:
        err_msg = f"splat-size must be > 0, got {args.splat_size}"
        if args.json:
            print(json.dumps({"ok": False, "map": map_name, "error": err_msg}, indent=2))
        else:
            print(f"[error] {err_msg}", file=sys.stderr)
        return 1
    t0 = time.perf_counter()
    try:
        mdata = engine_map.generate_rts_map(
            name=map_name,
            biome=args.biome,
            players=args.players,
            seed=args.seed,
            grid_w=args.grid,
            grid_d=args.grid,
            cell_size=args.cell_size,
            splat_size=args.splat_size,
        )
        val = engine_map.validate_rts_map(mdata)
        out_path = engine_map.save_rts_map(mdata, args.out)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        if args.json:
            print(json.dumps({"ok": False, "map": map_name, "error": str(exc)}, indent=2))
        else:
            print(f"[error] generate-map failed for '{map_name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    val["file"] = str(out_path)
    val["bytes"] = out_path.stat().st_size
    val["elapsed_ms"] = round(ms, 2)
    if args.json:
        print(json.dumps(val, indent=2))
    else:
        print(
            f"[generate-map] {map_name} ({args.biome}, {args.players}p, {args.grid}x{args.grid}) -> {out_path} "
            f"({val['bytes'] / 1024.0:.2f} KB, ok={val['ok']}, mae={val['symmetry_mae_vox']}, "
            f"fim_parity={val['q10_fim_parity_pct']}%, {ms:.1f} ms)"
        )
    return 0 if val["ok"] else 1


def _run_validate_map(argv: list[str]) -> int:
    from engine import map_builder as engine_map

    parser = argparse.ArgumentParser(
        prog="cli.py validate-map",
        description="Validate a vsmap/1 RTS map's RFC-1950 bounds, 2-layer Q10-FIM reachability, and symmetry.",
    )
    parser.add_argument("map_file", help="Path to .vsmap.json file")
    parser.add_argument("--json", action="store_true", help="Print machine-readable JSON only")
    args = parser.parse_args(argv)

    p = Path(args.map_file).expanduser().resolve()
    if not p.is_file():
        print(json.dumps({"ok": False, "file": str(p), "errors": [f"File not found: {p}"], "warnings": []}, indent=2))
        return 1
    try:
        mdata = engine_map.load_rts_map(p)
    except Exception as exc:
        print(json.dumps({"ok": False, "file": str(p), "errors": [f"Invalid JSON: {exc}"], "warnings": []}, indent=2))
        return 1
    report = engine_map.validate_rts_map(mdata)
    report["file"] = str(p)
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


def _build_export_spritesheet_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py export-spritesheet",
        description="Export a .vsvox asset to multi-direction spritesheet + Godot 4 SpriteFrames .tres + loop-seam audit.",
    )
    p.add_argument("vsvox_file", type=str, help="Input .vsvox file")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--dirs", type=int, default=16, help="Number of yaw directions around 360 deg (default: 16)")
    p.add_argument("--shadow", type=str, choices=["projected", "oval", "none"], default="projected", help="Ground shadow mode")
    p.add_argument("--outline", type=int, choices=[0, 1, 2], default=1, help="Silhouette outline: 0=off, 1=4n, 2=8n")
    p.add_argument("--maps", type=str, default="", help="Comma-separated companion maps (normal,emissive,depth)")
    p.add_argument("--godot-res-dir", type=str, default="", help="Optional Godot res:// directory prefix for .tres ext_resource paths")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    p.add_argument("--fps", type=int, default=12, help="Frames per second for vsvfx/1 VFX spritesheets (default: 12)")
    p.add_argument("--cell-size", type=int, default=64, help="Square frame cell size in px for vsvfx/1 VFX spritesheets (default: 64)")
    p.add_argument("--frames", type=int, default=0, help="Explicit frame count override for vsvfx/1 VFX spritesheets (0 = auto from fps)")
    p.add_argument(
        "--hd-subpixel-2x",
        action="store_true",
        help="Bake true 2x HD spritesheet using symmetric 4-pass quarter-pixel 3D DDA (not supported for vsvfx/1 JSON)",
    )
    p.add_argument(
        "--aseprite-json",
        action=argparse.BooleanOptionalAction,
        default=True,
        help="Emit standard Aseprite JSON with frame durations, tags, events, and ground_speed (default: enabled)",
    )
    p.add_argument(
        "--apng",
        action="store_true",
        help="Also emit a lossless 8-bit RGBA animated PNG (.apng) alongside the spritesheet",
    )
    p.add_argument(
        "--exterior-outline-only",
        action="store_true",
        help="Restrict silhouette outline to exterior border only so interior windows/hoop openings stay open",
    )
    return p


def _run_export_spritesheet(argv: list[str]) -> int:
    from engine import spritesheet_exporter as engine_sheet

    parser = _build_export_spritesheet_parser()
    args = parser.parse_args(argv)
    vp = Path(args.vsvox_file).expanduser().resolve()
    if not vp.is_file():
        print(f"[error] .vsvox file not found: {vp}", file=sys.stderr)
        return 1
    maps_list = [m.strip().lower() for m in str(args.maps or "").split(",") if m.strip()]
    t0 = time.perf_counter()
    try:
        if vp.suffix.lower() == ".json":
            if bool(args.hd_subpixel_2x):
                print("[error] --hd-subpixel-2x is only supported for .vsvox inputs, not vsvfx/1 JSON specs.", file=sys.stderr)
                return 1
            from engine import vfx_tree as engine_vfx

            spec = json.loads(vp.read_text(encoding="utf-8"))
            if not isinstance(spec, dict) or spec.get("schema") != engine_vfx.VFX_SCHEMA:
                raise ValueError(
                    f"JSON input must be a {engine_vfx.VFX_SCHEMA!r} spec object"
                )
            compiled_vfx, vfx_rep = engine_vfx.compile_vfx_tree(spec)
            if not vfx_rep.get("ok", False) or compiled_vfx is None:
                err_txt = "; ".join(vfx_rep.get("errors") or ["invalid vsvfx/1 spec"])
                raise ValueError(err_txt)
            meta = engine_vfx.export_vfx_spritesheet(
                compiled_vfx,
                args.out,
                asset_id=args.asset_id,
                fps=int(args.fps),
                cell_px=int(args.cell_size),
                num_frames=int(args.frames),
                emit_aseprite_json=bool(args.aseprite_json),
                emit_apng=bool(args.apng),
            )
            ms = (time.perf_counter() - t0) * 1000.0
            n_fr = len(meta["animations"]["default"]["frames"])
            print(
                f"[export-spritesheet] {vp.name} -> {Path(args.out).resolve() / meta['sheet_file']} "
                f"({meta['sheet_size'][0]}x{meta['sheet_size'][1]}, {n_fr} frames, {ms:.1f} ms)"
            )
            return 0
        meta = engine_sheet.export_vsvox_spritesheet(
            vp,
            args.out,
            dirs=int(args.dirs),
            shadow=str(args.shadow),
            outline=int(args.outline),
            maps=maps_list,
            godot_res_dir=str(args.godot_res_dir or ""),
            asset_id=args.asset_id,
            emit_aseprite_json=bool(args.aseprite_json),
            hd_subpixel_2x=bool(args.hd_subpixel_2x),
            emit_apng=bool(args.apng),
            exterior_outline_only=bool(args.exterior_outline_only),
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] export-spritesheet failed for '{vp.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[export-spritesheet] {vp.name} -> {Path(args.out).resolve() / meta['sheet_file']} "
        f"({meta['sheet_size'][0]}x{meta['sheet_size'][1]}, {meta['dirs']} dirs, {ms:.1f} ms)"
    )
    return 0


def _build_export_path_a_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py export-path-a",
        description="Export an articulated .vsvox asset to unflattened Path A slice atlases + metadata.json.",
    )
    p.add_argument("vsvox_file", type=str, help="Input .vsvox file")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--scale", type=float, default=1.0, help="Horizontal export scale (default: 1.0)")
    p.add_argument("--scale2x-sizes", type=str, default=None, help="Optional comma-separated crisp Scale2x (EPX) variant sizes, e.g. '1.5,2'")
    p.add_argument(
        "--hd-subpixel-2x",
        action="store_true",
        help="Emit symmetric 4-pass 3D-normal + z±1-guided @2x HD Path-A variant (always includes 2x)",
    )
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    p.add_argument("--no-dedup", action="store_true", help="Disable 4-map composite slice deduplication (z_remap_lut)")
    p.add_argument(
        "--format",
        choices=["path_a", "vox", "glb", "package"],
        default="path_a",
        help="Export target format: path_a (default), vox (MagicaVoxel v150), glb (watertight greedy glTF 2.0), or package (verified voxel-package/1 ZIP)",
    )
    p.add_argument("--source-spec", type=str, default=None, help="Optional source vscsg/vsply spec JSON to bundle into --format package")
    return p


def _run_export_path_a(argv: list[str]) -> int:
    from engine import spritesheet_exporter as engine_sheet

    parser = _build_export_path_a_parser()
    args = parser.parse_args(argv)
    vp = Path(args.vsvox_file).expanduser().resolve()
    if not vp.is_file():
        print(f"[error] .vsvox file not found: {vp}", file=sys.stderr)
        return 1
    fmt = str(args.format or "path_a").strip().lower()
    scale2x_list: list[float] | None = None
    try:
        t0 = time.perf_counter()
        if fmt in ("vox", "glb", "package"):
            from engine import interop_exporter as engine_interop

            out_dir = Path(args.out).expanduser().resolve()
            out_dir.mkdir(parents=True, exist_ok=True)
            aid = _sanitize_id(args.asset_id or vp.stem)
            if fmt == "vox":
                meta = engine_interop.export_vsvox_to_vox(vp, out_dir / f"{aid}.vox", asset_id=aid)
                ms = (time.perf_counter() - t0) * 1000.0
                print(
                    f"[export-path-a:vox] {vp.name} -> {meta['vox_path']} "
                    f"({meta['voxel_count']} voxels, {meta['palette_colors']} colors, {ms:.1f} ms)"
                )
            elif fmt == "glb":
                meta = engine_interop.export_vsvox_to_glb(vp, out_dir / f"{aid}.glb", asset_id=aid)
                ms = (time.perf_counter() - t0) * 1000.0
                print(
                    f"[export-path-a:glb] {vp.name} -> {meta['glb_path']} "
                    f"({meta['tri_count']} tris, watertight six_vol={meta['watertight_proof']['six_volumes']}, {ms:.1f} ms)"
                )
            else:
                meta = engine_interop.export_voxel_package(
                    vp,
                    out_dir / f"{aid}_package.zip",
                    asset_id=aid,
                    source_spec_path=args.source_spec,
                )
                ms = (time.perf_counter() - t0) * 1000.0
                print(
                    f"[export-path-a:package] {vp.name} -> {meta['zip_path']} "
                    f"({meta['verified_files']} verified files, {ms:.1f} ms)"
                )
            return 0
        if args.scale2x_sizes:
            scale2x_list = [float(tok.strip()) for tok in str(args.scale2x_sizes).split(",") if tok.strip()]
        meta = engine_sheet.export_vsvox_to_path_a(
            vp,
            args.out,
            export_scale=float(args.scale),
            asset_id=args.asset_id,
            dedup_slices=(not bool(args.no_dedup)),
            scale2x_sizes=scale2x_list,
            hd_subpixel_2x=bool(args.hd_subpixel_2x),
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError, RuntimeError) as exc:
        print(f"[error] export-path-a failed for '{vp.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    var_cnt = len(meta.get("size_variants") or [])
    print(
        f"[export-path-a] {vp.name} -> {Path(args.out).resolve() / 'metadata.json'} "
        f"({len(meta.get('parts', []))} parts, dedup={not args.no_dedup}, scale2x_variants={var_cnt}, {ms:.1f} ms)"
    )
    return 0


def _build_export_tileset_parser() -> argparse.ArgumentParser:
    from engine import map_builder as engine_map

    p = argparse.ArgumentParser(
        prog="cli.py export-tileset",
        description="Export a voxel-baked 2D biome tileset (wang16/blob47) + Godot 4.4 TileSet .tres + companion maps.",
    )
    p.add_argument(
        "--biome",
        type=str,
        required=True,
        choices=sorted(engine_map.BIOME_CONFIGS.keys()),
        help="Biome name",
    )
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument(
        "--mode",
        type=str,
        choices=["wang16", "blob47"],
        default="wang16",
        help="Autotile mode (default: wang16)",
    )
    p.add_argument("--tile-vox", type=int, default=16, help="Tile footprint in voxels (8..32, default: 16)")
    p.add_argument("--floors", type=int, default=2, help="Max cliff elevation floors (1..3, default: 2)")
    p.add_argument("--elev-deg", type=float, default=42.8, help="Camera elevation in degrees (default: 42.8)")
    p.add_argument("--angles", type=int, choices=[1, 4], default=1, help="Baked yaw angles: 1 or 4 (default: 1)")
    p.add_argument(
        "--maps",
        type=str,
        default="normal,depth,ao",
        help="Comma-separated companion maps (default: normal,depth,ao)",
    )
    p.add_argument("--seed", type=int, default=42, help="Deterministic generation seed (default: 42)")
    p.add_argument(
        "--godot-res-dir",
        type=str,
        default=None,
        help="Optional Godot res:// directory prefix for ExtResource paths (omit for standalone SubResource .tres)",
    )
    p.add_argument("--name", type=str, default=None, help="Optional output asset base name")
    p.add_argument(
        "--autotile-16-verified",
        action="store_true",
        help="Export a verified 16-corner 2-material autotile atlas with monotone 5-pt curve & 0-seam edge-pair proof",
    )
    p.add_argument(
        "--diagonal-policy",
        type=str,
        choices=["bridge_primary", "split_secondary"],
        default="bridge_primary",
        help="Diagonal saddle policy for mask5/mask10 in --autotile-16-verified (default: bridge_primary)",
    )
    return p


def _run_export_tileset(argv: list[str]) -> int:
    parser = _build_export_tileset_parser()
    args = parser.parse_args(argv)
    from engine import tileset_exporter as engine_tileset

    if bool(args.autotile_16_verified):
        t0 = time.perf_counter()
        try:
            meta = engine_tileset.export_verified_autotile_16(
                biome=str(args.biome),
                out_dir=args.out,
                tile_px=int(args.tile_vox),
                seed=int(args.seed),
                diagonal_policy=str(args.diagonal_policy),
                name=args.name,
            )
        except (ValueError, OSError, RuntimeError) as exc:
            print(f"[error] export-tileset --autotile-16-verified failed: {exc}", file=sys.stderr)
            return 1
        ms = (time.perf_counter() - t0) * 1000.0
        sp = meta["seam_proof"]
        print(
            f"[export-tileset:autotile16] {meta['biome']} (16 tiles, pairs={sp['pairs_checked']}, "
            f"seam_mismatches={sp['seam_mismatches']}, policy={meta['diagonal_policy']}) "
            f"-> {meta['files']['atlas']} ({ms:.1f} ms)"
        )
        return 0
    maps_tuple = tuple(m.strip().lower() for m in str(args.maps or "").split(",") if m.strip())
    godot_res_dir = args.godot_res_dir.strip() if isinstance(args.godot_res_dir, str) and args.godot_res_dir.strip() else None

    t0 = time.perf_counter()
    try:
        meta = engine_tileset.export_voxel_tileset(
            biome=str(args.biome),
            out_dir=args.out,
            mode=str(args.mode),
            tile_vox=int(args.tile_vox),
            floors=int(args.floors),
            elev_deg=float(args.elev_deg),
            angles=int(args.angles),
            maps=maps_tuple,
            seed=int(args.seed),
            godot_res_dir=godot_res_dir,
            name=args.name,
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] export-tileset failed for '{args.biome}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    files = meta.get("files") if isinstance(meta.get("files"), dict) else {}
    tres_ref = files.get("tileset_tres") or files.get("tres") or str(Path(args.out).resolve())
    tile_sz = meta.get("tile_size_px") or []
    cell_sz = meta.get("atlas_cell_size_px") or []
    print(
        f"[export-tileset] {meta.get('biome', args.biome)} ({meta.get('mode', args.mode)}, "
        f"{meta.get('tile_count', '?')} tiles, tile={tile_sz}, cell={cell_sz}) "
        f"-> {tres_ref} ({ms:.1f} ms)"
    )
    return 0


def _build_export_map_2d_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py export-map-2d",
        description="Convert a vsmap/1 JSON map into a Godot 4.4 stacked TileMapLayer .tscn + matching voxel tileset.",
    )
    p.add_argument("map_file", type=str, help="Path to input .vsmap.json file")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument(
        "--mode",
        type=str,
        choices=["wang16", "blob47"],
        default="wang16",
        help="Autotile mode (default: wang16)",
    )
    p.add_argument("--tile-vox", type=int, default=16, help="Tile footprint in voxels (8..32, default: 16)")
    p.add_argument("--floors", type=int, default=2, help="Max cliff elevation floors (1..3, default: 2)")
    p.add_argument("--elev-deg", type=float, default=42.8, help="Camera elevation in degrees (default: 42.8)")
    p.add_argument("--seed", type=int, default=42, help="Deterministic generation seed (default: 42)")
    p.add_argument(
        "--godot-res-dir",
        type=str,
        default=None,
        help="Optional Godot res:// directory prefix for ExtResource paths (omit for standalone loading)",
    )
    return p


def _run_export_map_2d(argv: list[str]) -> int:
    parser = _build_export_map_2d_parser()
    args = parser.parse_args(argv)
    from engine import tileset_exporter as engine_tileset
    mp = Path(args.map_file).expanduser().resolve()
    if not mp.is_file():
        print(f"[error] map file not found: {mp}", file=sys.stderr)
        return 1
    godot_res_dir = args.godot_res_dir.strip() if isinstance(args.godot_res_dir, str) and args.godot_res_dir.strip() else None

    t0 = time.perf_counter()
    try:
        meta = engine_tileset.export_vsmap_to_godot_2d(
            map_path_or_dict=mp,
            out_dir=args.out,
            mode=str(args.mode),
            tile_vox=int(args.tile_vox),
            floors=int(args.floors),
            elev_deg=float(args.elev_deg),
            seed=int(args.seed),
            godot_res_dir=godot_res_dir,
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] export-map-2d failed for '{mp.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    files = meta.get("files") if isinstance(meta.get("files"), dict) else {}
    scene_ref = files.get("scene_tscn") or files.get("tscn") or str(Path(args.out).resolve())
    print(
        f"[export-map-2d] {mp.name} ({meta.get('biome', '?')}, {meta.get('mode', args.mode)}, "
        f"{meta.get('tile_count', '?')} tiles) -> {scene_ref} ({ms:.1f} ms)"
    )
    return 0


def _build_export_terrain_2d_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py export-terrain-2d",
        description="Export a vsmap/1 JSON map into a portable Godot 4.4 VoxelTerrainCanvas2D (Track B) bundle.",
    )
    p.add_argument("map_file", type=str, help="Path to input .vsmap.json file")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--yaw-deg", type=float, default=None, help="Override camera yaw_deg (only when explicitly passed)")
    p.add_argument("--pitch-deg", type=float, default=None, help="Override camera pitch_deg in [15..80]")
    p.add_argument("--pixel-scale", type=float, default=None, help="Override camera pixel_scale in [1..8]")
    p.add_argument("--state-json", type=str, default=None, help="Optional vst2d/1 preset JSON file")
    p.add_argument("--godot-res-dir", type=str, default=None, help="Optional Godot res:// directory prefix")
    p.add_argument("--scripts-res-dir", type=str, default="res://", help="Godot res:// prefix for unbundled scripts (default: res://)")
    p.add_argument("--no-bundle-scripts", action="store_true", help="Do not copy GDScript/shader files into scripts/")
    return p


def _run_export_terrain_2d(argv: list[str]) -> int:
    import math
    from engine import tileset_exporter as engine_tileset

    parser = _build_export_terrain_2d_parser()
    args = parser.parse_args(argv)
    mp = Path(args.map_file).expanduser().resolve()
    if not mp.is_file():
        print(f"[error] map file not found: {mp}", file=sys.stderr)
        return 1

    def _reject_nonfinite(token: str) -> None:
        raise ValueError(f"Non-finite JSON constant: {token}")

    state_overrides: dict[str, Any] = {}
    try:
        if args.state_json:
            sp = Path(args.state_json).expanduser().resolve()
            if not sp.is_file():
                print(f"[error] state JSON file not found: {sp}", file=sys.stderr)
                return 1
            if sp.stat().st_size > engine_tileset.VST2D_MAX_STATE_BYTES:
                print(
                    f"[error] state JSON exceeds {engine_tileset.VST2D_MAX_STATE_BYTES} bytes cap",
                    file=sys.stderr,
                )
                return 1
            loaded_state = json.loads(sp.read_text(encoding="utf-8"), parse_constant=_reject_nonfinite)
            if not isinstance(loaded_state, dict):
                print("[error] state JSON root must be an object", file=sys.stderr)
                return 1
            state_overrides = dict(loaded_state)

        cam_raw = state_overrides.get("camera")
        cam_override: dict[str, Any] = dict(cam_raw) if isinstance(cam_raw, dict) else {}
        if cam_raw is not None and not isinstance(cam_raw, dict):
            raise ValueError("state['camera'] must be a JSON object")
        cam_touched = False
        if args.yaw_deg is not None:
            if not math.isfinite(float(args.yaw_deg)):
                raise ValueError("--yaw-deg must be finite")
            cam_override["yaw_deg"] = float(args.yaw_deg)
            cam_touched = True
        if args.pitch_deg is not None:
            p_val = float(args.pitch_deg)
            if not math.isfinite(p_val) or not (15.0 <= p_val <= 80.0):
                raise ValueError(f"--pitch-deg must be finite in [15.0, 80.0] (got {args.pitch_deg})")
            cam_override["pitch_deg"] = p_val
            cam_touched = True
        if args.pixel_scale is not None:
            ps_val = float(args.pixel_scale)
            if not math.isfinite(ps_val) or not (1.0 <= ps_val <= 8.0):
                raise ValueError(f"--pixel-scale must be finite in [1.0, 8.0] (got {args.pixel_scale})")
            cam_override["pixel_scale"] = ps_val
            cam_touched = True
        if cam_touched:
            state_overrides["camera"] = cam_override

        godot_res_dir = (
            args.godot_res_dir.strip()
            if isinstance(args.godot_res_dir, str) and args.godot_res_dir.strip()
            else None
        )
        t0 = time.perf_counter()
        res = engine_tileset.export_vsmap_to_canvas2d_bundle(
            map_path_or_dict=mp,
            out_dir=args.out,
            state_overrides=state_overrides or None,
            bundle_scripts=not bool(args.no_bundle_scripts),
            godot_res_dir=godot_res_dir,
            scripts_res_dir=str(args.scripts_res_dir),
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError, KeyError, TypeError) as exc:
        print(f"[error] export-terrain-2d failed for '{mp.name}': {exc}", file=sys.stderr)
        return 1

    ms = (time.perf_counter() - t0) * 1000.0
    meta = res["metadata"]
    print(
        f"[export-terrain-2d] {mp.name} ({meta['biome']}, craters={meta['crater_count']}, "
        f"units={meta['unit_count']}, bundle_scripts={meta['bundle_scripts']}) "
        f"-> {res['scene_path']} ({ms:.1f} ms)"
    )
    return 0


def _run_build_ply(argv: list[str]) -> int:
    from engine import ply_dsl as engine_ply

    parser = argparse.ArgumentParser(
        prog="cli.py build-ply",
        description="Compile a declarative vsply/1 slice spec JSON to .vsvox + .vsvox.json.",
    )
    parser.add_argument("spec_json", type=str, help="Path to vsply/1 JSON specification")
    parser.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    parser.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    parser.add_argument("--preset", type=str, default="armor", help="Preset category (default: armor)")
    parser.add_argument("--drop-floating", action="store_true", help="Drop disconnected floating components")
    parser.add_argument("--weld-gaps", type=int, choices=[0, 1, 2], default=0, help="Deterministically bridge 1- or 2-voxel gaps between 6-connected islands (0=off)")
    parser.add_argument("--weld-max-cells", type=int, default=12, help="Max bridge voxels per part for --weld-gaps (default: 12)")
    parser.add_argument("--json", action="store_true", help="Print compact JSON output")
    args = parser.parse_args(argv)

    spec_path = Path(args.spec_json).expanduser().resolve()
    if not spec_path.is_file():
        print(f"[error] PLY spec not found: {spec_path}", file=sys.stderr)
        return 1
    t0 = time.perf_counter()
    try:
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        if not isinstance(spec, dict):
            err_msg = f"Invalid PLY spec '{spec_path.name}': expected JSON object"
            if args.json:
                print(json.dumps({"ok": False, "error": err_msg}, indent=2))
            else:
                print(f"[error] {err_msg}", file=sys.stderr)
            return 1
        val = engine_ply.ply_validate(spec)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        if args.json:
            print(json.dumps({"ok": False, "error": str(exc)}, indent=2))
        else:
            print(f"[error] Failed to read PLY spec '{spec_path.name}': {exc}", file=sys.stderr)
        return 1
    asset_id = _sanitize_id(args.asset_id or str(spec.get("asset_id") or spec_path.stem))
    if not val["ok"]:
        print(json.dumps({"ok": False, "asset_id": asset_id, "errors": val["errors"], "diagnostics": val["diagnostics"]}, indent=2))
        return 2

    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    try:
        built = engine_ply.build_vsvox_from_ply(
            spec,
            out_dir=args.out,
            asset_id=asset_id,
            ao_strength=float(preset.get("ao_strength", 0.35)),
            drop_floating=bool(args.drop_floating),
            weld_gaps=int(args.weld_gaps),
            weld_max_cells=int(args.weld_max_cells),
            strict=True,
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        if args.json:
            print(json.dumps({"ok": False, "asset_id": asset_id, "error": str(exc)}, indent=2))
        else:
            print(f"[error] PLY build failed for '{asset_id}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    if args.json:
        print(json.dumps({
            "ok": built["ok"],
            "asset_id": built["asset_id"],
            "vsvox_path": built["vsvox_path"],
            "bytes": built["bytes"],
            "parts": built["manifest"]["part_ids"],
            "warnings": built["warnings"],
            "diagnostics": built["diagnostics"],
            "elapsed_ms": round(ms, 2),
        }, indent=2))
    else:
        print(
            f"[build-ply] {built['asset_id']} -> {built['vsvox_path']} "
            f"({built['bytes'] / 1024.0:.2f} KB, {len(built['manifest']['part_ids'])} parts, "
            f"warns={len(built['warnings'])}, {ms:.1f} ms)"
        )
    return 0


def _emit_author_check_json(payload: dict[str, Any]) -> None:
    """Emit pretty JSON if <= 40 lines, else compact single-line JSON."""
    out_json = json.dumps(payload, indent=2)
    if len(out_json.splitlines()) > 40:
        out_json = json.dumps(payload)
    print(out_json)


def _run_author_check(argv: list[str]) -> int:
    import tempfile
    from engine import csg_voxel as engine_csg
    from engine import inverse_ref as engine_inv
    from engine import ply_dsl as engine_ply
    from engine import roster_builder as engine_roster
    from engine import vsvox as engine_vsvox

    parser = argparse.ArgumentParser(
        prog="cli.py author-check",
        description="Closed LLM author check: builds .vsvox first, runs look-round (vsvox_ndotl) + validate-asset, prints <=40-line JSON.",
    )
    parser.add_argument("source", type=str, help="Input vsply/1 JSON, vscsg/1-2 JSON, or .vsvox binary")
    parser.add_argument("--out", "-o", type=str, default=None, help="Output directory (defaults to a temp dir)")
    parser.add_argument("--role", choices=["infantry", "vehicle", "aircraft", "building", "any"], default="any")
    parser.add_argument("--yaw", type=float, default=45.0)
    parser.add_argument("--elev", type=float, default=None)
    parser.add_argument("--preset", type=str, default="armor")
    parser.add_argument("--asset-id", type=str, default=None)
    parser.add_argument("--drop-floating", action="store_true")
    parser.add_argument("--ref", type=str, default=None, help="Optional reference RGBA PNG for G5 multi-cue visual diff")
    parser.add_argument("--color-bands", type=str, default=None, help="Optional path to JSON file or inline JSON list of HSV color bands")
    parser.add_argument("--arcs", type=str, default=None, help="Render motion_arcs_<clip>.png for the named clip")
    parser.add_argument("--focus", type=str, default=None, help="Render 6x zoomed focus_<target>.png on a bone, part, or tag")
    parser.add_argument(
        "--changes",
        action="store_true",
        help="Compare against cached renders in --out/.look_round_cache and write changes_strip.png for changed angles only",
    )
    parser.add_argument("--vfx-frames", type=int, default=4, help="Number of frames in vsvfx/1 contact strip (4..16, default: 4)")
    parser.add_argument("--gif", action="store_true", help="Also render animated pure-Pillow GIF preview for vsvfx/1 specs")
    parser.add_argument("--apng", action="store_true", help="Also render lossless 8-bit RGBA APNG preview for vsvfx/1 specs")
    parser.add_argument(
        "--biome",
        choices=["temperate", "desert", "arctic", "urban_ruins", "archipelago"],
        default=None,
        help="Optional 2D biome palette for advisory aesthetic_qa audit (writes aesthetic_audit.json)",
    )
    parser.add_argument(
        "--sightlines",
        action="store_true",
        help="Run 7-view sightline negative-space audit (3 cardinal + 4x 2:1 iso)",
    )
    parser.add_argument(
        "--compact-telemetry",
        action="store_true",
        help="Include ultra-compact (<300 tokens) 16x16 ASCII + Z-bands + op visibility telemetry",
    )
    parser.add_argument(
        "--identity-check",
        action="store_true",
        help="Run multi-view character identity consistency audit across orthographic views",
    )
    args = parser.parse_args(argv)

    src = Path(args.source).expanduser().resolve()
    if not src.is_file():
        _emit_author_check_json({"ok": False, "error": f"Source not found: {src}"})
        return 1

    color_bands: list[dict[str, Any]] | None = None
    if args.color_bands is not None:
        try:
            cb_raw = str(args.color_bands).strip()
            if not cb_raw:
                raise ValueError("--color-bands cannot be empty")
            if cb_raw.startswith("["):
                parsed_cb = json.loads(cb_raw)
            else:
                cb_path = Path(cb_raw).expanduser()
                try:
                    is_cb_file = cb_path.is_file()
                except OSError:
                    is_cb_file = False
                if is_cb_file:
                    parsed_cb = json.loads(cb_path.read_text(encoding="utf-8"))
                else:
                    parsed_cb = json.loads(cb_raw)
            if not isinstance(parsed_cb, list) or not all(isinstance(x, dict) for x in parsed_cb):
                raise ValueError("--color-bands must be a JSON list of band objects")
            color_bands = parsed_cb
        except (json.JSONDecodeError, ValueError, OSError) as exc:
            _emit_author_check_json({"ok": False, "error": f"Invalid --color-bands: {exc}"})
            return 1

    out_dir = Path(args.out).expanduser().resolve() if args.out else Path(tempfile.mkdtemp(prefix="vs_author_check_"))
    out_dir.mkdir(parents=True, exist_ok=True)
    preset = copy.deepcopy(engine_presets.get_default_preset(args.preset))
    ao_strength = float(preset.get("ao_strength", 0.35))
    schema_tag = "vsvox"
    build_diags: list[dict[str, Any]] = []
    ac_bundle: dict[str, Any] | None = None

    try:
        if src.suffix.lower() == ".json":
            spec = json.loads(src.read_text(encoding="utf-8"))
            if not isinstance(spec, dict):
                _emit_author_check_json({"ok": False, "error": f"Invalid spec '{src.name}': expected JSON object"})
                return 1
            schema_tag = str(spec.get("schema") or "vscsg/2")
            aid = _sanitize_id(args.asset_id or str(spec.get("asset_id") or src.stem))
            if schema_tag == "vsvfx/1":
                from engine import vfx_tree as engine_vfx

                compiled_vfx, vfx_rep = engine_vfx.compile_vfx_tree(spec)
                vfx_ok = bool(vfx_rep.get("ok", False)) and compiled_vfx is not None
                vfx_out: dict[str, Any] = {
                    "ok": vfx_ok,
                    "asset_id": aid,
                    "schema": schema_tag,
                    "degraded": bool(vfx_rep.get("degraded", False)),
                    "palette_locked": bool(vfx_rep.get("palette_locked", False)),
                    "error_count": len(vfx_rep.get("errors") or []),
                    "warn_count": len(vfx_rep.get("warnings") or []),
                    "errors": list(vfx_rep.get("errors") or [])[:4],
                    "schema_notes": list(vfx_rep.get("schema_notes") or [])[:4],
                }
                if vfx_ok and compiled_vfx is not None:
                    compiled_path = out_dir / f"{aid}.vsvfx.compiled.json"
                    report_path = out_dir / f"{aid}_vfx_report.json"
                    strip_path = out_dir / f"{aid}_vfx_strip.png"
                    vqa = engine_vfx.audit_vfx_visual_qa(compiled_vfx)
                    vfx_rep_out = dict(vfx_rep)
                    vfx_rep_out["visual_qa"] = vqa
                    compiled_path.write_text(json.dumps(compiled_vfx, indent=2), encoding="utf-8")
                    report_path.write_text(json.dumps(vfx_rep_out, indent=2), encoding="utf-8")
                    n_strip = max(4, min(16, int(args.vfx_frames)))
                    strip_res = engine_vfx.render_vfx_contact_strip(
                        compiled_vfx, strip_path, num_frames=n_strip
                    )
                    budget = vfx_rep.get("budget") or compiled_vfx.get("budget") or {}
                    vfx_out["compiled"] = str(compiled_path)
                    vfx_out["report"] = str(report_path)
                    vfx_out["strip"] = str(strip_res.get("strip_path") or strip_path)
                    vfx_out["visual_qa"] = {
                        "ok": bool(vqa.get("ok", False)),
                        "clip_ok": bool(vqa.get("clip_ok", False)),
                        "climax_nonempty_ok": bool(vqa.get("climax_nonempty_ok", False)),
                        "end_empty_ok": vqa.get("end_empty_ok"),
                        "loop_seam_ok": vqa.get("loop_seam_ok"),
                        "loop_seam_ratio": float(vqa.get("loop_seam_ratio", 0.0)),
                    }
                    if bool(args.gif):
                        gif_path = out_dir / f"{aid}_vfx.gif"
                        gif_res = engine_vfx.render_vfx_gif(compiled_vfx, gif_path)
                        vfx_out["gif"] = str(gif_res.get("gif_path") or gif_path)
                    if bool(args.apng):
                        apng_path = out_dir / f"{aid}_vfx.apng"
                        apng_res = engine_vfx.render_vfx_apng(compiled_vfx, apng_path)
                        vfx_out["apng"] = str(apng_res.get("apng_path") or apng_path)
                    vfx_out["vram_bytes"] = int(budget.get("vram_bytes", 0))
                    vfx_out["extra_dc"] = int(budget.get("extra_dc", 0))
                _emit_author_check_json(vfx_out)
                return 0 if vfx_ok else 2
            if schema_tag == engine_ply.PLY_SCHEMA:
                val = engine_ply.ply_validate(spec)
                if not val["ok"]:
                    _emit_author_check_json({"ok": False, "schema": schema_tag, "errors": val["errors"][:5]})
                    return 2
                built = engine_ply.build_vsvox_from_ply(
                    spec, out_dir=str(out_dir), asset_id=aid,
                    ao_strength=ao_strength, drop_floating=bool(args.drop_floating), strict=True,
                )
                vs_path = Path(built["vsvox_path"])
                build_diags = list(built["diagnostics"])
            else:
                val = engine_csg.csg_validate(spec, base_dir=src.parent)
                if not val["ok"]:
                    _emit_author_check_json({"ok": False, "schema": schema_tag, "errors": val["errors"][:5]})
                    return 2
                bundle = engine_csg.compile_csg_spec(
                    spec,
                    drop_floating=bool(args.drop_floating),
                    strict=True,
                    base_dir=src.parent,
                )
                ac_bundle = bundle
                vs_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
                    bundle, ao_strength=ao_strength, precompute_df="on", has_true_underside=True,
                )
                vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{aid}.vsvox", vs_bytes)
                engine_vsvox.write_vsvox_manifest(vs_path, vs_bytes)
                if bundle.get("motion_meta") or bundle.get("review") or bundle.get("clips"):
                    from engine import motion_qa as engine_mqa
                    engine_mqa.enrich_vsvox_manifest_with_motion_meta(vs_path, bundle)
        else:
            aid = _sanitize_id(args.asset_id or src.stem)
            vs_path = src

        # Pass built .vsvox path so look-round evaluates `vsvox_ndotl`
        lr = engine_inv.render_look_round_strip(
            str(vs_path),
            out_dir,
            yaw_deg=float(args.yaw),
            elev_deg=args.elev,
            asset_id=aid,
            ref_image_path=args.ref,
            color_bands=color_bands,
            arcs_clip=args.arcs,
            focus_target=args.focus,
            changes_only=bool(args.changes),
            compiled_bundle=ac_bundle,
        )
        vr = engine_roster.validate_vsvox_file(vs_path, role=args.role)
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        _emit_author_check_json({"ok": False, "error": str(exc)})
        return 1
    aud = lr["audit"]
    ang = aud["angle_audit"]
    mqa = aud.get("motion_qa") if isinstance(aud.get("motion_qa"), dict) else None
    all_errs = list(vr.get("errors") or [])
    all_warns = list(aud.get("warnings") or []) + list(vr.get("warnings") or [])
    mqa_diags = list((mqa or {}).get("diagnostics") or [])
    all_diags = engine_roster.attach_repair_hints(build_diags + list(vr.get("diagnostics") or []) + mqa_diags)
    diag_codes: list[str] = []
    repair_hints: list[str] = []

    def _add_code(code: str, hint: str = "") -> None:
        if code and code not in diag_codes:
            diag_codes.append(code)
        h = hint or engine_roster.get_repair_hint(code)
        if h and h not in repair_hints:
            repair_hints.append(h)

    # Surface error-severity diagnostics first so strict failures are never truncated by [:4]
    for d in all_diags:
        if d.get("code") and str(d.get("severity", "")).lower() == "error":
            _add_code(str(d["code"]), str(d.get("repair_hint") or ""))
    if bool(aud["baked_shadow_audit"]["warning_flagged"]):
        _add_code("BAKED_SHADOW")
    if bool(aud.get("oklab_l_span_warning")):
        _add_code("LOW_OKLAB_L_SPAN")
    if bool(aud.get("flat_cutout_warning")):
        _add_code("FLAT_CUTOUT")
    if float(ang.get("low_angle_gap_ratio_28deg", 0.0)) > 0.05:
        _add_code("LOW_ANGLE_GAP")
    for d in all_diags:
        if d.get("code"):
            _add_code(str(d["code"]), str(d.get("repair_hint") or ""))
    ok = bool(vr.get("ok", False)) and not bool(aud["baked_shadow_audit"]["warning_flagged"])

    keep_audit = mqa.get("keep_audit") if isinstance(mqa, dict) else None
    clearance_res = mqa.get("clearance") if isinstance(mqa, dict) else None
    is_review_strict = bool(isinstance(keep_audit, dict) and keep_audit.get("strict")) or bool(
        isinstance(ac_bundle, dict)
        and isinstance(ac_bundle.get("review"), dict)
        and ac_bundle["review"].get("strict")
    )
    if isinstance(keep_audit, dict) and bool(keep_audit.get("strict")) and not bool(keep_audit.get("keep_ok", True)):
        ok = False
        fail_msg = "review.keep strict check failed"
        if fail_msg not in all_errs:
            all_errs.append(fail_msg)
    if isinstance(clearance_res, dict) and is_review_strict and not bool(clearance_res.get("ok", True)):
        ok = False
        fail_msg = "review clearance strict check failed"
        if fail_msg not in all_errs:
            all_errs.append(fail_msg)

    summary: dict[str, Any] = {
        "ok": ok,
        "asset_id": aid,
        "schema": schema_tag,
        "vsvox": str(vs_path),
        "strip": str(lr["strip_path"]),
        "baked_mode": aud["baked_shadow_audit"]["mode"],
        "baked_warn": bool(aud["baked_shadow_audit"]["warning_flagged"]),
        "l_span": aud["oklab_l_span"],
        "speckle": aud["orphan_speckle_ratio"],
        "flat_cutout": aud["flat_cutout_mass_ratio"],
        "gap28": ang["low_angle_gap_ratio_28deg"],
        "sub_draws": ang["recommended_sub_draws"],
        "parts": vr.get("part_count", len(vr.get("parts") or [])),
        "bytes": int(vs_path.stat().st_size),
        "error_count": len(all_errs),
        "warn_count": len(all_warns),
        "errors": all_errs[:2],
        "warnings": all_warns[:2],
        "diag_codes": diag_codes[:4],
        "repair_hints": repair_hints[:3],
    }
    if bool(args.sightlines) or bool(args.compact_telemetry) or bool(args.identity_check):
        from engine import spritesheet_exporter as engine_sheet
        from engine import volumetric_qa as engine_vqa

        if ac_bundle is not None and ac_bundle.get("parts"):
            vqa_parts = list(ac_bundle["parts"])
            vqa_dz = float(ac_bundle.get("canonical_dz", 1.0))
        else:
            dec_v = engine_vsvox.decode_vsvox(vs_path.read_bytes())
            vqa_parts, _ = engine_sheet.vsvox_decoded_to_compiled_parts(dec_v, frame_idx=0)
            vqa_dz = float(dec_v.get("canonical_dz", 1.0))
        if bool(args.sightlines):
            sl = engine_vqa.audit_seven_view_sightlines(vqa_parts, canonical_dz=vqa_dz)
            summary["sightlines"] = {
                "total_openings": sl["total_openings"],
                "views_with_openings": sl["views_with_openings"],
            }
        if bool(args.compact_telemetry):
            ct = engine_vqa.build_compact_telemetry(vqa_parts)
            (out_dir / f"{aid}_telemetry.txt").write_text(ct["text"] + "\n", encoding="utf-8")
            summary["compact_telemetry"] = {
                "chars": ct["chars"],
                "approx_tokens": ct["approx_tokens"],
                "path": str(out_dir / f"{aid}_telemetry.txt"),
            }
        if bool(args.identity_check):
            from engine import motion_qa as engine_mqa
            import numpy as np

            view_imgs: dict[str, Any] = {}
            for vn, yw in (("front", 0.0), ("right", 90.0), ("back", 180.0), ("left", 270.0)):
                dda_v = engine_inv.render_parts_orthographic_dda(
                    vqa_parts, canvas_hw=(48, 48), yaw_deg=yw, elev_deg=0.0, canonical_dz=vqa_dz, screen_center_xy=(24.0, 42.0), shaded=False
                )
                view_imgs[vn] = np.asarray(dda_v["rgba"], dtype=np.uint8)
            id_rep = engine_mqa.audit_character_identity_consistency(view_imgs)
            summary["identity_check"] = {
                "ok": id_rep["ok"],
                "height_spread_ratio": id_rep.get("height_spread_ratio", 0.0),
                "min_palette_overlap": id_rep.get("min_palette_overlap", 1.0),
            }
    if isinstance(mqa, dict) and any(
        mqa.get(k) for k in ("ground_speed", "boil", "keep_audit", "clearance", "arcs", "focus", "changes")
    ):
        mq_sum: dict[str, Any] = {}
        gs_map = mqa.get("ground_speed")
        if isinstance(gs_map, dict) and gs_map:
            gs_vox = {
                str(ck): round(float(cv["vox_per_s"]), 4)
                for ck, cv in gs_map.items()
                if isinstance(cv, dict) and "vox_per_s" in cv
            }
            if gs_vox:
                mq_sum["ground_speed_vox_s"] = gs_vox
        boil_map = mqa.get("boil")
        if isinstance(boil_map, dict) and boil_map:
            boil_vals = [
                float(bv["boil_max_frame_ratio"])
                for bv in boil_map.values()
                if isinstance(bv, dict) and "boil_max_frame_ratio" in bv
            ]
            if boil_vals:
                mq_sum["boil_max"] = round(max(boil_vals), 4)
        if isinstance(keep_audit, dict):
            if "keep_ok" in keep_audit:
                mq_sum["keep_ok"] = bool(keep_audit["keep_ok"])
            mq_sum["hidden_count"] = len(keep_audit.get("hidden_findings") or [])
        if isinstance(clearance_res, dict):
            if "ok" in clearance_res:
                mq_sum["clearance_ok"] = bool(clearance_res["ok"])
            mq_sum["clearance_failures"] = len(clearance_res.get("failures") or [])
        arcs_res = mqa.get("arcs")
        if isinstance(arcs_res, dict) and arcs_res.get("path") is not None:
            mq_sum["arcs"] = arcs_res["path"]
        focus_res = mqa.get("focus")
        if isinstance(focus_res, dict) and focus_res.get("path") is not None:
            mq_sum["focus"] = focus_res["path"]
        changes_res = mqa.get("changes")
        if isinstance(changes_res, dict) and changes_res.get("strip_path") is not None:
            mq_sum["changes_strip"] = changes_res["strip_path"]
        if mq_sum:
            summary["motion_qa_summary"] = mq_sum
    if args.ref and isinstance(aud.get("multi_cue_diff"), dict):
        mc = aud["multi_cue_diff"]
        summary["multi_cue_summary"] = {
            "silhouette_iou": mc["silhouette_iou"],
            "internal_sobel_f1": mc["internal_sobel_f1"],
            "baseline_f1": mc["baseline_f1"],
            "hull_only_iou": mc["hull_only_iou"],
            "max_hsv_shift": mc["max_hsv_centroid_shift"],
            "panel_path": mc.get("panel_path"),
        }
    if args.biome is not None:
        from engine import aesthetic_qa as engine_aes

        aes = engine_aes.audit_asset_aesthetics(
            vs_path,
            biome=args.biome,
            role=args.role,
            yaw_deg=float(args.yaw),
            elev_deg=args.elev,
        )
        engine_aes._atomic_write_json(out_dir / "aesthetic_audit.json", aes)
        summary["aesthetic_summary"] = aes["summary"]
    _emit_author_check_json(summary)
    return 0 if ok else 1


def _build_look_round_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py look-round",
        description="Render 6-pass Look-Round diagnostic strip (1x + 4x NEAREST) and 5-metric audit JSON.",
    )
    p.add_argument("source", type=str, help="Input .vsvox binary or vscsg/1|2 .json spec")
    p.add_argument("--out", "-o", type=str, required=True, help="Output directory")
    p.add_argument("--yaw", type=float, default=45.0, help="Camera yaw degrees (default: 45.0)")
    p.add_argument("--elev", type=float, default=None, help="Camera elevation degrees (default: from asset or 42.8)")
    p.add_argument("--asset-id", type=str, default=None, help="Override asset ID")
    p.add_argument("--ref", type=str, default=None, help="Optional reference RGBA PNG for G5 multi-cue visual diff")
    p.add_argument("--color-bands", type=str, default=None, help="Optional path to JSON file or inline JSON list of HSV color bands")
    p.add_argument("--arcs", type=str, default=None, help="Render motion_arcs_<clip>.png for the named clip")
    p.add_argument("--focus", type=str, default=None, help="Render 6x zoomed focus_<target>.png on a bone, part, or tag")
    p.add_argument(
        "--changes",
        action="store_true",
        help="Compare against cached renders in --out/.look_round_cache and write changes_strip.png for changed angles only",
    )
    p.add_argument(
        "--orientation-review",
        action="store_true",
        help="Also render 5-view axis-only orientation review PNG and JSON",
    )
    p.add_argument(
        "--category",
        type=str,
        choices=["any", "humanoid", "vehicle", "weapon", "building"],
        default="any",
        help="Asset category for orientation review rules (default: any)",
    )
    p.add_argument(
        "--biome",
        choices=["temperate", "desert", "arctic", "urban_ruins", "archipelago"],
        default=None,
        help="Optional 2D biome palette for advisory aesthetic_qa audit",
    )
    return p


def _run_look_round(argv: list[str]) -> int:
    from engine import inverse_ref as engine_inv

    parser = _build_look_round_parser()
    args = parser.parse_args(argv)
    src = Path(args.source).expanduser().resolve()
    if not src.is_file():
        print(f"[error] Source file not found: {src}", file=sys.stderr)
        return 1
    color_bands: list[dict[str, Any]] | None = None
    if args.color_bands is not None:
        try:
            cb_raw = str(args.color_bands).strip()
            if not cb_raw:
                raise ValueError("--color-bands cannot be empty")
            if cb_raw.startswith("["):
                parsed_cb = json.loads(cb_raw)
            else:
                cb_path = Path(cb_raw).expanduser()
                try:
                    is_cb_file = cb_path.is_file()
                except OSError:
                    is_cb_file = False
                if is_cb_file:
                    parsed_cb = json.loads(cb_path.read_text(encoding="utf-8"))
                else:
                    parsed_cb = json.loads(cb_raw)
            if not isinstance(parsed_cb, list) or not all(isinstance(x, dict) for x in parsed_cb):
                raise ValueError("--color-bands must be a JSON list of band objects")
            color_bands = parsed_cb
        except (json.JSONDecodeError, ValueError, OSError) as exc:
            print(f"[error] Invalid --color-bands: {exc}", file=sys.stderr)
            return 1
    t0 = time.perf_counter()
    try:
        lr_source: Path | dict[str, Any] = src
        lr_asset_id: str | None = args.asset_id
        lr_bundle: dict[str, Any] | None = None
        if src.suffix.lower() == ".json":
            spec_raw = json.loads(src.read_text(encoding="utf-8"))
            if isinstance(spec_raw, dict) and str(spec_raw.get("schema") or "") != "vsply/1":
                from engine import csg_voxel as engine_csg
                val = engine_csg.csg_validate(spec_raw, base_dir=src.parent)
                if not val["ok"]:
                    print(f"[error] Invalid CSG spec ({len(val['errors'])} errors):", file=sys.stderr)
                    for e in val["errors"]:
                        print(f"  - {e}", file=sys.stderr)
                    return 2
                lr_bundle = engine_csg.compile_csg_spec(spec_raw, strict=True, base_dir=src.parent)
                lr_source = {
                    "schema": str(spec_raw.get("schema") or "vscsg/2"),
                    "asset_id": str(lr_bundle.get("asset_id") or src.stem),
                }
                if lr_asset_id is None:
                    lr_asset_id = str(lr_bundle.get("asset_id") or src.stem)
        res = engine_inv.render_look_round_strip(
            lr_source,
            args.out,
            yaw_deg=float(args.yaw),
            elev_deg=args.elev,
            asset_id=lr_asset_id,
            ref_image_path=args.ref,
            color_bands=color_bands,
            arcs_clip=args.arcs,
            focus_target=args.focus,
            changes_only=bool(args.changes),
            compiled_bundle=lr_bundle,
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] look-round failed for '{src.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    aud = res["audit"]
    ang = aud["angle_audit"]
    extra = ""
    if isinstance(aud.get("multi_cue_diff"), dict):
        mc = aud["multi_cue_diff"]
        extra = (
            f", iou={mc['silhouette_iou']:.3f}, sobel_f1={mc['internal_sobel_f1']:.3f}, "
            f"base_f1={mc['baseline_f1']:.3f}, hull={mc['hull_only_iou']:.3f}, "
            f"hsv_shift={mc['max_hsv_centroid_shift']:.3f}"
        )
    if args.biome is not None:
        from engine import aesthetic_qa as engine_aes

        aes = engine_aes.audit_asset_aesthetics(
            src if lr_bundle is None else lr_source,
            biome=args.biome,
            yaw_deg=float(args.yaw),
            elev_deg=args.elev,
            compiled_bundle=lr_bundle,
        )
        aud["aesthetic_audit"] = aes
        engine_aes._atomic_write_json(Path(res["audit_path"]), aud)
        extra += f", aes_score={aes['aesthetic_score']:.1f}"
    print(
        f"[look-round] {res['asset_id']} -> {res['strip_path']} "
        f"(L_span={aud['oklab_l_span']:.3f}, flat={aud['flat_cutout_mass_ratio']:.3f}, "
        f"gap28={ang['low_angle_gap_ratio_28deg']:.3f}, sub_draws={ang['recommended_sub_draws']}{extra}, {ms:.1f} ms)"
    )
    if getattr(args, "orientation_review", False):
        from engine import motion_qa as engine_mqa

        orient_src = lr_bundle if lr_bundle is not None else src
        try:
            orient_res = engine_mqa.render_orientation_review_sheet(
                orient_src,
                args.out,
                asset_id=res["asset_id"],
                category=getattr(args, "category", "any"),
            )
            orient_png = orient_res.get("png_path") or orient_res.get("sheet_path") or ""
            print(f"[orientation] {orient_png}")
        except (ValueError, OSError, EOFError) as exc:
            print(f"[error] orientation-review failed for '{src.name}': {exc}", file=sys.stderr)
            return 1
    return 0


def _build_export_single_html_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py export-single-html",
        description="Export a .vsvox asset into a self-contained zero-CORS file:// HTML viewer (WebGL2 or lightweight Canvas2D).",
    )
    p.add_argument("vsvox_file", type=str, help="Input .vsvox file")
    p.add_argument("--out", "-o", type=str, required=True, help="Output .html file path")
    p.add_argument("--title", type=str, default=None, help="Optional viewer HTML title")
    p.add_argument("--mode", choices=["webgl2", "canvas2d"], default="webgl2", help="Viewer runtime mode (default: webgl2)")
    p.add_argument("--steps", type=int, default=48, help="Quantized turntable yaw steps for canvas2d mode (default: 48)")
    p.add_argument(
        "--view-mode",
        choices=["final", "sprite_stack", "normals", "volume_ao", "wipe"],
        default="final",
        help="Initial view mode for standalone HTML viewer (default: final)",
    )
    p.add_argument(
        "--presenter",
        choices=["nearest", "sharp_bilinear", "integer", "crt_subtle"],
        default="nearest",
        help="Pixel presenter scaling mode for standalone HTML viewer (default: nearest)",
    )
    return p


def _run_export_single_html(argv: list[str]) -> int:
    from engine import html_exporter as engine_html

    parser = _build_export_single_html_parser()
    args = parser.parse_args(argv)
    vp = Path(args.vsvox_file).expanduser().resolve()
    if not vp.is_file():
        print(f"[error] .vsvox file not found: {vp}", file=sys.stderr)
        return 1
    if int(args.steps) <= 0:
        print(f"[error] invalid --steps {args.steps} (must be > 0)", file=sys.stderr)
        return 1
    t0 = time.perf_counter()
    try:
        res = engine_html.export_vsvox_single_html(
            vp,
            args.out,
            title=args.title,
            mode=str(args.mode),
            turntable_steps=int(args.steps),
            view_mode=str(args.view_mode),
            presenter=str(args.presenter),
        )
    except (json.JSONDecodeError, ValueError, OSError, EOFError) as exc:
        print(f"[error] export-single-html failed for '{vp.name}': {exc}", file=sys.stderr)
        return 1
    ms = (time.perf_counter() - t0) * 1000.0
    print(
        f"[export-single-html] {vp.name} -> {res['file']} "
        f"(mode={res.get('mode', args.mode)}, {res['bytes'] / 1024.0:.1f} KB, {res['parts']} parts, clips={res['clips']}, {ms:.1f} ms)"
    )
    return 0


def _run_doc_route(argv: list[str]) -> int:
    from engine import doc_router as engine_doc_router

    parser = argparse.ArgumentParser(
        prog="cli.py doc-route",
        description="Read-only targeted documentation router for LLM agents (reduces context waste).",
    )
    parser.add_argument("topic", nargs="?", default=None, help="Topic: " + ", ".join(engine_doc_router.DOC_ROUTE_TOPICS))
    parser.add_argument("--list", action="store_true", help="List available doc-route topics")
    parser.add_argument("--schema-json", action="store_true", help="Emit compact machine-readable JSON schema for the topic")
    args = parser.parse_args(argv)

    topics = engine_doc_router.DOC_ROUTE_DESCRIPTIONS
    if args.list or not args.topic:
        topic_list = engine_doc_router.list_doc_route_topics()
        if args.schema_json:
            print(json.dumps({"topics": topic_list, "descriptions": topics}, indent=2))
            return 0
        print("Available doc-route topics:")
        for k in topic_list:
            print(f"  - {k:<12} {topics[k]}")
        return 0 if args.list else 1

    topic = str(args.topic).strip().lower()
    try:
        if args.schema_json:
            print(json.dumps(engine_doc_router.get_doc_route_schema(topic), indent=2))
            return 0
        routed = engine_doc_router.resolve_doc_route(topic, STUDIO_ROOT)
    except (ValueError, FileNotFoundError) as exc:
        print(f"[error] {exc}", file=sys.stderr)
        return 1

    print(routed["text"])
    return 0


def _build_sim_probe_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="cli.py sim-probe",
        description="Run a deterministic headless Godot skirmish balance probe and emit structured JSON.",
    )
    p.add_argument(
        "--factions",
        type=str,
        default="vanguard,synapse",
        help="Comma-separated list of 2 or 3 faction IDs (default: vanguard,synapse)",
    )
    p.add_argument(
        "--ticks",
        type=int,
        default=600,
        help="Maximum fixed simulation ticks to run (default: 600)",
    )
    p.add_argument(
        "--map",
        type=str,
        default="res://rts_template/maps/skirmish_valley.vsmap.json",
        help="Godot map resource path (default: res://rts_template/maps/skirmish_valley.vsmap.json)",
    )
    p.add_argument(
        "--seed",
        type=int,
        default=1337,
        help="Deterministic probe RNG seed (default: 1337)",
    )
    p.add_argument(
        "--godot",
        type=str,
        default="godot",
        help="Path or executable name for Godot 4 binary (default: godot)",
    )
    p.add_argument(
        "--forensics-out",
        type=str,
        default=None,
        help="Optional path to write a vssyncforensics/1 JSON lockstep trace",
    )
    p.add_argument(
        "--forensics-window",
        type=int,
        default=128,
        help="Ring-buffer capacity for --forensics-out traces (4..2048, default: 128)",
    )
    p.add_argument(
        "--json",
        action="store_true",
        help="Print structured JSON payload only",
    )
    return p


def _run_sim_probe(argv: list[str]) -> int:
    import subprocess

    parser = _build_sim_probe_parser()
    args = parser.parse_args(argv)

    godot_bin = shutil.which(args.godot) or args.godot
    if not godot_bin or (not Path(godot_bin).is_file() and shutil.which(godot_bin) is None):
        err = {"ok": False, "error": f"Godot binary not found: {args.godot}"}
        if args.json:
            print(json.dumps(err, indent=2))
        else:
            print(f"[error] {err['error']}", file=sys.stderr)
        return 1

    godot_project_dir = STUDIO_ROOT / "adapters" / "godot"
    cmd = [
        godot_bin,
        "--headless",
        "--quit",
        "--path",
        str(godot_project_dir),
        "--script",
        "res://vertical_slice/tests/run_sim_probe.gd",
        "--",
        "--factions",
        str(args.factions),
        "--ticks",
        str(int(args.ticks)),
        "--map",
        str(args.map),
        "--seed",
        str(int(args.seed)),
    ]
    if args.forensics_out:
        forensics_dst = Path(args.forensics_out).expanduser().resolve()
        forensics_dst.parent.mkdir(parents=True, exist_ok=True)
        cmd.extend(["--forensics-out", str(forensics_dst), "--forensics-window", str(int(args.forensics_window))])
    env = dict(os.environ)
    env["GODOT_SILENCE_ROOT_WARNING"] = "1"
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            env=env,
            timeout=180,
            check=False,
        )
    except subprocess.TimeoutExpired:
        err = {"ok": False, "error": "sim-probe timed out after 180s"}
        if args.json:
            print(json.dumps(err, indent=2))
        else:
            print(f"[error] {err['error']}", file=sys.stderr)
        return 1

    prefix = "SIM_PROBE_JSON:"
    payload: dict[str, Any] | None = None
    parse_error: str | None = None
    for line in reversed(proc.stdout.splitlines()):
        if line.startswith(prefix):
            raw_json = line[len(prefix):].strip()
            try:
                parsed = json.loads(raw_json)
                if isinstance(parsed, dict):
                    payload = parsed
                else:
                    parse_error = f"Expected JSON object after {prefix}"
            except json.JSONDecodeError as exc:
                parse_error = f"Invalid JSON after {prefix}: {exc}"
            break

    if payload is None:
        detail = parse_error or f"Missing {prefix} line in Godot output (rc={proc.returncode})"
        err_out: dict[str, Any] = {"ok": False, "error": detail, "returncode": proc.returncode}
        if args.json:
            print(json.dumps(err_out, indent=2))
        else:
            print(f"[error] {detail}", file=sys.stderr)
            tail = (proc.stderr or proc.stdout).strip().splitlines()[-10:]
            for tline in tail:
                print(tline, file=sys.stderr)
        return proc.returncode if proc.returncode != 0 else 1

    ok = bool(payload.get("ok", False)) and proc.returncode == 0
    if args.json:
        print(json.dumps(payload, indent=2))
    elif ok:
        print(
            f"[sim-probe] factions={','.join(payload.get('factions', []))} "
            f"ticks={payload.get('ticks')} winner={payload.get('winner')} "
            f"state={payload.get('victory_state')} hash={payload.get('lockstep_hash')} "
            f"elapsed={payload.get('elapsed_ms')}ms"
        )
        for key, stats in (payload.get("per_faction") or {}).items():
            tags = ",".join(stats.get("tech_tags") or [])
            print(
                f"  - {key:<10} units={stats.get('alive_units')} blds={stats.get('alive_buildings')} "
                f"credits={stats.get('credits')} power={stats.get('power_net')} "
                f"tier={stats.get('tech_tier')} tags=[{tags}]"
            )
    else:
        print(f"[error] {payload.get('error', f'sim-probe failed (rc={proc.returncode})')}", file=sys.stderr)

    if ok:
        return 0
    return proc.returncode if proc.returncode != 0 else 1


def main(argv: list[str] | None = None) -> int:
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    if raw_argv and raw_argv[0] == "generate-map":
        return _run_generate_map(raw_argv[1:])
    if raw_argv and raw_argv[0] == "validate-map":
        return _run_validate_map(raw_argv[1:])
    if raw_argv and raw_argv[0] == "build-roster":
        return _run_build_roster(raw_argv[1:])
    if raw_argv and raw_argv[0] == "import-3d":
        return _run_import_3d(raw_argv[1:])
    if raw_argv and raw_argv[0] == "import-vox":
        return _run_import_vox(raw_argv[1:])
    if raw_argv and raw_argv[0] == "import-slices":
        return _run_import_slices(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-aseprite":
        return _run_export_aseprite(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-spritesheet":
        return _run_export_spritesheet(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-path-a":
        return _run_export_path_a(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-tileset":
        return _run_export_tileset(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-map-2d":
        return _run_export_map_2d(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-terrain-2d":
        return _run_export_terrain_2d(raw_argv[1:])
    if raw_argv and raw_argv[0] == "look-round":
        return _run_look_round(raw_argv[1:])
    if raw_argv and raw_argv[0] == "export-single-html":
        return _run_export_single_html(raw_argv[1:])
    if raw_argv and raw_argv[0] == "doc-route":
        return _run_doc_route(raw_argv[1:])
    if raw_argv and raw_argv[0] == "install-sdk":
        return _run_install_sdk(raw_argv[1:])
    if raw_argv and raw_argv[0] == "build-csg":
        return _run_build_csg(raw_argv[1:])
    if raw_argv and raw_argv[0] == "build-ply":
        return _run_build_ply(raw_argv[1:])
    if raw_argv and raw_argv[0] == "author-check":
        return _run_author_check(raw_argv[1:])
    if raw_argv and raw_argv[0] == "refine-ref":
        return _run_refine_ref(raw_argv[1:])
    if raw_argv and raw_argv[0] == "validate-asset":
        return _run_validate_asset(raw_argv[1:])
    if raw_argv and raw_argv[0] == "sim-probe":
        return _run_sim_probe(raw_argv[1:])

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
        "  build-csg   <spec.json>    --out <dir> [--ref ref.png --fit --project-colors]\n"
        "  build-ply   <spec.json>    --out <dir> [--preset armor] [--json]\n"
        "  author-check <spec|vsvox>  [--out <dir>] [--role any] [--yaw 45]\n"
        "  refine-ref  <model>        --ref <ref.png> --out <dir> [--split auto|parts.json|none]\n"
        "  validate-asset <file.vsvox> [--role infantry|vehicle|aircraft|building|any] [--json]\n"
        "  import-slices <dir|png|ase> --out <dir> [--slice-size WxH] [--frames F] [--watch]\n"
        "  export-aseprite <in.vsvox> -o <out.aseprite>\n"
        "  export-spritesheet <in.vsvox> --out <dir> [--dirs 16] [--shadow projected] [--outline 1] [--maps normal,emissive,depth]\n"
        "  export-path-a <in.vsvox> --out <dir> [--scale 1.0] [--no-dedup]\n"
        "  export-tileset --biome <biome> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--angles 1|4] [--maps normal,depth,ao] [--seed 42] [--godot-res-dir <res://...>]\n"
        "  export-map-2d <map.vsmap.json> --out <dir> [--mode wang16|blob47] [--tile-vox 16] [--floors 2] [--elev-deg 42.8] [--seed 42] [--godot-res-dir <res://...>]\n"
        "  export-terrain-2d <map.vsmap.json> --out <dir> [--yaw-deg DEG] [--pitch-deg DEG] [--pixel-scale SCALE] [--state-json <preset.vst2d.json>] [--godot-res-dir <res://...>] [--scripts-res-dir res://] [--no-bundle-scripts]\n"
        "  look-round  <in.vsvox|spec.json> --out <dir> [--yaw 45] [--elev 42.8]\n"
        "  export-single-html <in.vsvox> --out <out.html> [--title <title>]\n"
        "  doc-route   <topic|--list> [--schema-json]\n"
        "  import-vox  <file.vox|dir> --out <dir> [--preset armor] [--format vsvox|dual]\n"
        "  import-3d   <bundle_dir>   --out <dir> [--preset armor] [--slices 36]\n"
        "  install-sdk --out <game_dir>/addons/voxel_path_b [--clean] [--with-template] [--with-2d-template]\n"
        "  generate-map --biome <biome> --players <2..8> --out <file.vsmap.json>\n"
        "  validate-map <file.vsmap.json>\n"
        "  build-roster <manifest.json> [--out <dir>] [--force] [--json]\n"
        "  sim-probe   [--factions vanguard,synapse] [--ticks 600] [--map <res://...>] [--seed 1337] [--godot godot] [--json]"
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
