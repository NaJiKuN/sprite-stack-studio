"""Isolated Two-Layer Batch Exporter for VoxelStack Studio."""

from __future__ import annotations

import copy
import os
import re
import time
from pathlib import Path
from typing import Any, Callable

from .exporter import export_asset_bundle
from .pipeline import run_pipeline
from .project import default_asset_overrides, load_project, merge_preset_with_overrides


_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def _validate_safe_project_id(asset_id: str) -> str:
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


def _safe_asset_dir(asset_id: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_\-]+", "_", str(asset_id).strip()).strip("_")
    return cleaned or "asset"


def run_batch_export(
    items: list[dict[str, Any]],
    pipeline_preset: dict[str, Any],
    out_root: str | os.PathLike[str],
    projects_dir: str | os.PathLike[str] | None = None,
    respect_asset_overrides: bool = True,
    progress_cb: Callable[[int, int, str, str], None] | None = None,
    include_maps: dict[str, Any] | None = None,
    include_godot_adapter: bool = True,
) -> dict[str, Any]:
    """Export a batch of assets with strict per-asset Layer-2 override isolation.

    For each item `{asset_id, source_path}`, if `respect_asset_overrides` is True and
    `<projects_dir>/<asset_id>.ssproj` exists, ONLY that asset's `asset_overrides`
    (Pre-Flight offsets, 3D Parts, and canonical 1.0x brush masks) are loaded while applying
    the shared `pipeline_preset`. Assets without a `.ssproj` receive fresh empty overrides,
    guaranteeing zero cross-asset bleed.
    """
    t0 = time.perf_counter()
    out_root_path = Path(out_root)
    out_root_path.mkdir(parents=True, exist_ok=True)
    proj_root = Path(projects_dir) if projects_dir else None

    total = len(items)
    results: list[dict[str, Any]] = []
    succeeded = 0
    failed = 0

    for idx, item in enumerate(items):
        asset_id = str(item.get("asset_id") or Path(str(item.get("source_path", f"asset_{idx}"))).parent.name)
        source_path = str(item["source_path"])

        if progress_cb is not None:
            try:
                progress_cb(idx, total, asset_id, "running")
            except Exception:
                pass

        # Always start from a fresh deep copy of the shared pipeline_preset and clean overrides
        base_preset_copy = copy.deepcopy(pipeline_preset) if isinstance(pipeline_preset, dict) else {}
        item_preset = base_preset_copy
        item_overrides = default_asset_overrides()
        used_project = False

        try:
            if respect_asset_overrides and proj_root is not None:
                proj_root_resolved = proj_root.resolve()
                safe_proj_id = _validate_safe_project_id(asset_id)
                proj_file = (proj_root_resolved / f"{safe_proj_id}.ssproj").resolve()
                if not proj_file.is_relative_to(proj_root_resolved):
                    raise ValueError(f"Refusing project override outside projects_dir: {asset_id!r}")
                if proj_file.is_file():
                    proj_dict = load_project(proj_file)
                    item_preset, item_overrides = merge_preset_with_overrides(base_preset_copy, proj_dict)
                    used_project = True

            pipe_res = run_pipeline(
                source_path,
                pipeline_preset=item_preset,
                asset_overrides=item_overrides,
                quality="bake",
                include_maps=include_maps,
            )

            asset_out_dir = out_root_path / _safe_asset_dir(asset_id)
            metadata = export_asset_bundle(
                baked_parts=pipe_res["baked_parts"],
                vb=pipe_res["view_bundle"],
                preset=item_preset,
                out_dir=asset_out_dir,
                asset_id=asset_id,
                include_maps=include_maps,
                sockets=item_overrides.get("sockets"),
                recoil_by_part=item_overrides.get("recoil_by_part"),
                include_godot_adapter=bool(include_godot_adapter),
            )

            succeeded += 1
            results.append(
                {
                    "asset_id": asset_id,
                    "source_path": source_path,
                    "ok": True,
                    "used_asset_overrides": used_project,
                    "out_dir": str(asset_out_dir),
                    "timing_ms": pipe_res["timing_ms"],
                    "parts_count": len(pipe_res["baked_parts"]),
                    "vram_estimate_mb": metadata["vram_estimate_mb"],
                    "gpu_warning": metadata["gpu_warning"],
                    "metadata": metadata,
                }
            )
            status = "done"
        except Exception as exc:
            failed += 1
            results.append(
                {
                    "asset_id": asset_id,
                    "source_path": source_path,
                    "ok": False,
                    "used_asset_overrides": used_project,
                    "error": str(exc),
                }
            )
            status = "error"

        if progress_cb is not None:
            try:
                progress_cb(idx + 1, total, asset_id, status)
            except Exception:
                pass

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    return {
        "out_root": str(out_root_path),
        "total": total,
        "succeeded": succeeded,
        "failed": failed,
        "elapsed_ms": elapsed_ms,
        "results": results,
    }
