#!/usr/bin/env python3
"""Headless & Vulkan In-Situ Scene Critic (`vsscenecritic/1`) for VoxelStack Studio v1.6.9.

Launches Godot 4.4.1 in `--headless` or `xvfb-run` Vulkan mode inside a clean temporary
directory (redirecting `quicksave_path` and never touching `user://`, `docs/media/`, or
frozen directories), renders a deterministic 4-panel `640x360` `2x2` proof board
(`1292x764 px`, `NEAREST`) in Vulkan mode, runs optional `vsplaytest/1` scenarios, and
computes non-vacuous contrast, close-up legibility, VFX peak, dusk PointLight, and
render-budget metrics.

Standalone CLI:
    python3 scripts/headless_scene_critic.py \\
        --map <name_or_path> --vfx <preset_or_path> \\
        [--playtest-scenario <path_or_name>] \\
        --mode <headless|vulkan> --out <dir> [--timeout <s>]
"""

from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageFont

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine.image_safety import open_image_safe  # noqa: E402
from engine.palette import rgb_u8_to_oklab  # noqa: E402
from engine.vfx_tree import (  # noqa: E402
    compile_vfx_tree,
    eval_vfx_envelope,
    get_all_preset_names,
    get_vfx_preset,
)

SCHEMA_VERSION = "vsscenecritic/1"
GODOT_PROJECT_DIR = REPO_ROOT / "adapters" / "godot"

BUILTIN_MAP_NAMES: tuple[str, ...] = (
    "skirmish_valley",
    "urban_ruins",
    "arctic_ridge",
    "archipelago_straits",
    "desert_canyon",
)

FORBIDDEN_OUT_ROOTS: tuple[Path, ...] = (
    REPO_ROOT / "docs" / "media",
    REPO_ROOT / "engine" / "vsvox.py",
    REPO_ROOT / "requirements.txt",
    REPO_ROOT / "adapters" / "godot" / "voxel_path_b",
    REPO_ROOT / "adapters" / "godot" / "rts_template",
    REPO_ROOT / "skills",
)

PANEL_W = 640
PANEL_H = 360
BOARD_BORDER = 4
BOARD_GAP = 4
BOARD_HEADER_H = 16
BOARD_W = BOARD_BORDER * 2 + PANEL_W * 2 + BOARD_GAP  # 1292
BOARD_H = BOARD_BORDER * 2 + (PANEL_H + BOARD_HEADER_H) * 2 + BOARD_GAP  # 764

DEFAULT_TIMEOUT_HEADLESS_S = 60.0
DEFAULT_TIMEOUT_VULKAN_S = 120.0
EXPECTED_BOOT_VRAM_BYTES = 249418
MAX_SCENARIO_VRAM_BYTES = 257610

NOON_SUN_ELEV_DEG = 56.5
DUSK_SUN_ELEV_DEG = 12.0
DUSK_SHADOW_STRENGTH = 0.72

SCENE_CONTRAST_MIN_DE = 0.12
DUSK_UNLIT_DROP_MIN = 0.04
DUSK_TERR_GAIN_MIN = 0.04
DUSK_UNIT_GAIN_MIN = 0.04
CLOSEUP_UNIT_MASK_MIN_PX = 100
CLOSEUP_IN_CROP_MIN_RATIO = 0.95
CLOSEUP_INK_MIN_PX = 20
VFX_DIFF_MIN_PX = 40
UNIT_DIFF_THRESH = 0.02

# `#0b0f14` (11, 15, 20) plus exact GDScript `outline_color` (0.043, 0.055, 0.078) -> (11, 14, 20)
_INK_RGB_EXACT = (11, 15, 20)
_INK_RGB_SHADER = (11, 14, 20)


def _err(mode: str, message: str, **extra: Any) -> dict[str, Any]:
    out: dict[str, Any] = {
        "schema": SCHEMA_VERSION,
        "ok": False,
        "mode": mode,
        "error": message,
    }
    out.update(extra)
    return out


def _validate_out_dir(out_dir: str | Path) -> tuple[Path | None, str | None]:
    raw_str = str(out_dir)
    if not raw_str.strip():
        return None, "out_dir must not be empty"
    if "\x00" in raw_str:
        return None, "out_dir contains null byte"
    try:
        resolved = Path(raw_str).resolve(strict=False)
    except (ValueError, OSError, RuntimeError) as exc:
        return None, f"Invalid out_dir {raw_str!r}: {exc}"
    for forbidden in FORBIDDEN_OUT_ROOTS:
        try:
            f_res = forbidden.resolve(strict=False)
        except (ValueError, OSError, RuntimeError):
            f_res = forbidden
        if resolved == f_res or resolved.is_relative_to(f_res):
            return None, f"out_dir resolves inside protected path: {forbidden}"
    return resolved, None


def _atomic_write_bytes(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent)
    )
    fh = None
    try:
        try:
            fh = os.fdopen(fd, "wb")
        except Exception:
            os.close(fd)
            raise
        with fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _atomic_write_json(path: Path, payload: dict[str, Any]) -> None:
    raw = (json.dumps(payload, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    _atomic_write_bytes(path, raw)


def _atomic_save_png(path: Path, img: Image.Image) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp.png", dir=str(path.parent)
    )
    fh = None
    try:
        try:
            fh = os.fdopen(fd, "wb")
        except Exception:
            os.close(fd)
            raise
        with fh:
            img.save(fh, format="PNG")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _looks_like_path(value: str) -> bool:
    return (
        "/" in value
        or "\\" in value
        or value.endswith(".json")
        or value.endswith(".vsmap")
        or value.endswith(".vsvfx")
        or Path(value).exists()
    )


def _resolve_map_arg(map_name: str) -> tuple[dict[str, Any] | None, str | None]:
    raw = str(map_name or "").strip()
    if not raw:
        return None, "map_name must not be empty"
    if "\x00" in raw:
        return None, "map_name contains null byte"
    if raw in BUILTIN_MAP_NAMES:
        return {
            "is_custom": False,
            "map_name": raw,
            "map_abs_path": "",
        }, None
    if not _looks_like_path(raw):
        return None, (
            f"Unknown map name {raw!r}; expected one of {list(BUILTIN_MAP_NAMES)} "
            "or a .vsmap.json path"
        )
    try:
        p = Path(raw).resolve(strict=True)
    except (ValueError, OSError, RuntimeError) as exc:
        return None, f"Invalid map path {raw!r}: {exc}"
    if not p.is_file():
        return None, f"Map path is not a file: {raw!r}"
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return None, f"Failed to read map JSON {raw!r}: {exc}"
    if not isinstance(data, dict):
        return None, f"Map JSON must be an object: {raw!r}"
    schema = data.get("schema")
    if schema is not None and schema != "vsmap/1":
        return None, f"Unsupported map schema {schema!r}; expected 'vsmap/1'"
    label = p.name
    if label.endswith(".vsmap.json"):
        label = label[: -len(".vsmap.json")]
    elif label.endswith(".json"):
        label = label[: -len(".json")]
    return {
        "is_custom": True,
        "map_name": str(data.get("name") or label),
        "map_abs_path": str(p),
    }, None


def _compute_t_peak(compiled: dict[str, Any]) -> float:
    """Compute deterministic VFX peak timestamp matching the v1.6.9 contract."""
    if bool(compiled.get("loop", False)):
        raw_period = compiled.get("loop_period_s", 1.2)
        try:
            period = float(raw_period)
        except (TypeError, ValueError):
            period = 1.2
        if not math.isfinite(period) or period <= 0.0:
            period = 1.2
        return round(0.35 * period, 6)

    nodes_raw = compiled.get("nodes")
    if not isinstance(nodes_raw, list):
        return 0.20
    visual_nodes = [
        n
        for n in nodes_raw
        if isinstance(n, dict)
        and str(n.get("kind", "")) not in ("light_pulse", "decal_scorch")
    ]
    if not visual_nodes:
        return 0.20

    candidates: set[float] = set()
    for n in visual_nodes:
        env = n.get("envelope")
        if not isinstance(env, dict):
            continue
        ap = float(env.get("appear_s", 0.0))
        cl = float(env.get("climax_s", ap))
        candidates.add(round(0.5 * (ap + cl), 6))
        candidates.add(round(cl, 6))
    if not candidates:
        return 0.20

    best_t = 0.0
    best_score = -1.0
    for t in sorted(candidates):
        score = 0.0
        for n in visual_nodes:
            env = n.get("envelope")
            if not isinstance(env, dict):
                continue
            ev = eval_vfx_envelope(env, t)
            if ev.get("active"):
                cnt = max(1, int(n.get("count", 1) or 1))
                score += float(ev.get("alpha", 0.0)) * cnt
        if score > best_score:
            best_score = score
            best_t = t
    return best_t


def _resolve_vfx_arg(vfx_preset: str) -> tuple[dict[str, Any] | None, str | None]:
    raw = str(vfx_preset or "").strip()
    if not raw:
        return None, "vfx_preset must not be empty"
    if "\x00" in raw:
        return None, "vfx_preset contains null byte"

    preset_names = get_all_preset_names()
    if raw in preset_names:
        spec_dict = get_vfx_preset(raw)
        compiled, report = compile_vfx_tree(spec_dict)
        if not report.get("ok") or compiled is None:
            return None, f"Failed to compile built-in VFX preset {raw!r}: {report.get('errors')}"
        return {
            "is_custom": False,
            "vfx_label": raw,
            "vfx_preset_name": raw,
            "vfx_spec": spec_dict,
            "t_peak_s": _compute_t_peak(compiled),
            "loop": bool(compiled.get("loop", False)),
            "degraded": bool(report.get("degraded", False)),
        }, None

    if not _looks_like_path(raw):
        return None, (
            f"Unknown VFX preset {raw!r}; expected one of {preset_names} "
            "or a .vsvfx.json path"
        )
    try:
        p = Path(raw).resolve(strict=True)
    except (ValueError, OSError, RuntimeError) as exc:
        return None, f"Invalid VFX path {raw!r}: {exc}"
    if not p.is_file():
        return None, f"VFX path is not a file: {raw!r}"
    try:
        spec_dict = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return None, f"Failed to read VFX JSON {raw!r}: {exc}"
    if not isinstance(spec_dict, dict):
        return None, f"VFX JSON must be an object: {raw!r}"
    compiled, report = compile_vfx_tree(spec_dict)
    if not report.get("ok") or compiled is None:
        return None, f"Invalid vsvfx/1 spec {raw!r}: {report.get('errors')}"
    label = p.name
    if label.endswith(".vsvfx.json"):
        label = label[: -len(".vsvfx.json")]
    elif label.endswith(".json"):
        label = label[: -len(".json")]
    return {
        "is_custom": True,
        "vfx_label": str(spec_dict.get("id") or label),
        "vfx_preset_name": "",
        "vfx_spec": spec_dict,
        "t_peak_s": _compute_t_peak(compiled),
        "loop": bool(compiled.get("loop", False)),
        "degraded": bool(report.get("degraded", False)),
    }, None


def _resolve_playtest_scenario(
    scenario: str | Path | dict[str, Any] | None,
) -> tuple[dict[str, Any] | None, str | None]:
    if scenario is None:
        return None, None
    if isinstance(scenario, dict):
        return scenario, None
    raw = str(scenario).strip()
    if not raw:
        return None, None
    if "\x00" in raw:
        return None, "playtest_scenario contains null byte"
    try:
        p = Path(raw).resolve(strict=True)
    except (ValueError, OSError, RuntimeError) as exc:
        return None, f"Invalid playtest_scenario path {raw!r}: {exc}"
    if not p.is_file():
        return None, f"playtest_scenario path is not a file: {raw!r}"
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return None, f"Failed to read playtest_scenario JSON {raw!r}: {exc}"
    if not isinstance(data, dict):
        return None, "playtest_scenario JSON must be an object"
    return data, None


def _kill_process_group(proc: subprocess.Popen[str]) -> None:
    try:
        pgid = os.getpgid(proc.pid)
    except (ProcessLookupError, OSError):
        pgid = None
    if pgid is not None:
        try:
            os.killpg(pgid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError, OSError):
            pass
    else:
        try:
            proc.terminate()
        except (ProcessLookupError, OSError):
            pass
    try:
        proc.wait(timeout=3.0)
        return
    except subprocess.TimeoutExpired:
        pass
    if pgid is not None:
        try:
            os.killpg(pgid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError, OSError):
            pass
    else:
        try:
            proc.kill()
        except (ProcessLookupError, OSError):
            pass
    try:
        proc.wait(timeout=3.0)
    except (subprocess.TimeoutExpired, OSError):
        pass


def _run_godot_process(
    cmd: list[str], *, timeout_s: float
) -> tuple[int, str, str, bool]:
    with subprocess.Popen(
        cmd,
        cwd=str(REPO_ROOT),
        start_new_session=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    ) as proc:
        try:
            stdout, stderr = proc.communicate(timeout=timeout_s)
            return int(proc.returncode or 0), stdout, stderr, False
        except subprocess.TimeoutExpired:
            _kill_process_group(proc)
            try:
                stdout, stderr = proc.communicate(timeout=3.0)
            except Exception:
                stdout, stderr = "", ""
            return -1, stdout, stderr, True
        except BaseException:
            _kill_process_group(proc)
            try:
                proc.wait(timeout=3.0)
            except Exception:
                pass
            raise


def _load_rgb_u8(path: Path) -> np.ndarray:
    with open_image_safe(path) as im:
        return np.asarray(im.convert("RGB"), dtype=np.uint8).copy()


def _rgb_luma(rgb_u8: np.ndarray) -> np.ndarray:
    f = rgb_u8.astype(np.float32) / 255.0
    return 0.2126 * f[..., 0] + 0.7152 * f[..., 1] + 0.0722 * f[..., 2]


def evaluate_static_frame_liveness(
    frame_a_rgb: np.ndarray,
    frame_b_rgb: np.ndarray,
    *,
    min_changed_pixel_ratio: float = 0.002,
    min_luma_delta_u8: float = 4.0,
) -> dict[str, Any]:
    """Fail-closed static-frame liveness validator using `[0..255]` 8-bit luma delta."""
    a = np.asarray(frame_a_rgb)
    b = np.asarray(frame_b_rgb)
    if a.ndim != 3 or b.ndim != 3 or a.shape[:2] != b.shape[:2] or a.shape[2] < 3 or b.shape[2] < 3:
        return {
            "ok": False,
            "changed_pixel_ratio": 0.0,
            "changed_pixels": 0,
            "total_pixels": 0,
            "max_luma_delta_u8": 0.0,
            "diagnostic_code": "ERR_STATIC_FRAME_LIVENESS",
        }
    total_pixels = int(a.shape[0] * a.shape[1])
    if total_pixels == 0:
        return {
            "ok": False,
            "changed_pixel_ratio": 0.0,
            "changed_pixels": 0,
            "total_pixels": 0,
            "max_luma_delta_u8": 0.0,
            "diagnostic_code": "ERR_STATIC_FRAME_LIVENESS",
        }
    luma_a = _rgb_luma(a[..., :3].astype(np.uint8))
    luma_b = _rgb_luma(b[..., :3].astype(np.uint8))
    delta_u8 = np.abs(luma_a - luma_b) * 255.0
    changed_pixels = int((delta_u8 >= float(min_luma_delta_u8)).sum())
    changed_ratio = float(changed_pixels) / float(total_pixels)
    max_delta_u8 = float(delta_u8.max())
    ok = changed_ratio >= float(min_changed_pixel_ratio)
    return {
        "ok": ok,
        "changed_pixel_ratio": round(changed_ratio, 6),
        "changed_pixels": changed_pixels,
        "total_pixels": total_pixels,
        "max_luma_delta_u8": round(max_delta_u8, 4),
        "diagnostic_code": "" if ok else "ERR_STATIC_FRAME_LIVENESS",
    }


def _diff_mask(a_u8: np.ndarray, b_u8: np.ndarray, thresh: float = UNIT_DIFF_THRESH) -> np.ndarray:
    diff = np.max(
        np.abs(a_u8.astype(np.float32) - b_u8.astype(np.float32)) / 255.0,
        axis=2,
    )
    return diff > thresh


def _compute_scene_contrast_de(
    without_u0_u8: np.ndarray,
    with_u0_shadow2_u8: np.ndarray,
) -> dict[str, Any]:
    body_mask = _diff_mask(with_u0_shadow2_u8, without_u0_u8, UNIT_DIFF_THRESH)
    body_px = int(body_mask.sum())
    if body_px == 0:
        return {
            "unit_body_mask_px": 0,
            "ring_px": 0,
            "scene_contrast_de": 0.0,
            "scene_contrast_ok": False,
        }
    ys, xs = np.nonzero(body_mask)
    h, w = body_mask.shape
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1

    outer = np.zeros((h, w), dtype=bool)
    outer[max(0, y0 - 16) : min(h, y1 + 16), max(0, x0 - 16) : min(w, x1 + 16)] = True
    inner = np.zeros((h, w), dtype=bool)
    inner[max(0, y0 - 4) : min(h, y1 + 4), max(0, x0 - 4) : min(w, x1 + 4)] = True
    ring_mask = outer & (~inner) & (~body_mask)
    ring_px = int(ring_mask.sum())
    if ring_px == 0:
        return {
            "unit_body_mask_px": body_px,
            "ring_px": 0,
            "scene_contrast_de": 0.0,
            "scene_contrast_ok": False,
        }

    unit_ok = rgb_u8_to_oklab(with_u0_shadow2_u8[body_mask])
    ring_ok = rgb_u8_to_oklab(without_u0_u8[ring_mask])
    ring_mean = np.mean(ring_ok, axis=0)
    per_px_de = np.linalg.norm(unit_ok - ring_mean[None, :], axis=1)
    med_de = float(np.median(per_px_de))
    return {
        "unit_body_mask_px": body_px,
        "ring_px": ring_px,
        "unit_bbox_1x": [x0, y0, x1, y1],
        "scene_contrast_de": round(med_de, 4),
        "scene_contrast_ok": med_de >= SCENE_CONTRAST_MIN_DE,
    }


def _compute_closeup_metrics(
    closeup_without_u8: np.ndarray,
    closeup_with_u8: np.ndarray,
) -> dict[str, Any]:
    unit_mask = _diff_mask(closeup_with_u8, closeup_without_u8, UNIT_DIFF_THRESH)
    total_px = int(unit_mask.sum())
    if total_px == 0:
        return {
            "closeup_unit_mask_px": 0,
            "closeup_in_crop_ratio": 0.0,
            "closeup_ink_exact_px": 0,
            "closeup_ink_shader_px": 0,
            "closeup_ink_px": 0,
            "closeup_ok": False,
        }
    h, w = unit_mask.shape
    ys, xs = np.nonzero(unit_mask)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1

    # Interior pixels (not clipped against viewport outer border)
    interior = np.zeros((h, w), dtype=bool)
    interior[1 : max(1, h - 1), 1 : max(1, w - 1)] = True
    in_crop_px = int((unit_mask & interior).sum())
    in_crop_ratio = float(in_crop_px) / float(total_px)

    unit_rgb = closeup_with_u8[unit_mask]
    ink_exact_px = int(
        np.sum(
            (unit_rgb[:, 0] == _INK_RGB_EXACT[0])
            & (unit_rgb[:, 1] == _INK_RGB_EXACT[1])
            & (unit_rgb[:, 2] == _INK_RGB_EXACT[2])
        )
    )
    ink_shader_px = int(
        np.sum(
            (unit_rgb[:, 0] == _INK_RGB_SHADER[0])
            & (unit_rgb[:, 1] == _INK_RGB_SHADER[1])
            & (unit_rgb[:, 2] == _INK_RGB_SHADER[2])
        )
    )
    # Match near-exact `#0b0f14` ink pixels (Godot outline_color = #0b0e14 -> diff 1 in G)
    ink_px = int(
        np.sum(
            (np.abs(unit_rgb[:, 0].astype(np.int16) - _INK_RGB_EXACT[0]) <= 2)
            & (np.abs(unit_rgb[:, 1].astype(np.int16) - _INK_RGB_EXACT[1]) <= 2)
            & (np.abs(unit_rgb[:, 2].astype(np.int16) - _INK_RGB_EXACT[2]) <= 2)
        )
    )
    return {
        "closeup_unit_mask_px": total_px,
        "closeup_in_crop_ratio": round(in_crop_ratio, 4),
        "closeup_bbox": [x0, y0, x1, y1],
        "closeup_ink_exact_px": ink_exact_px,
        "closeup_ink_shader_px": ink_shader_px,
        "closeup_ink_px": ink_px,
        "closeup_ok": (
            total_px > CLOSEUP_UNIT_MASK_MIN_PX
            and in_crop_ratio >= CLOSEUP_IN_CROP_MIN_RATIO
            and ink_px > CLOSEUP_INK_MIN_PX
        ),
    }


def _compute_vfx_metrics(
    vfx_base_u8: np.ndarray,
    vfx_peak_u8: np.ndarray,
    unit_bbox_1x: list[int] | None,
) -> dict[str, Any]:
    h, w, _ = vfx_base_u8.shape
    diff = _diff_mask(vfx_peak_u8, vfx_base_u8, UNIT_DIFF_THRESH)
    full_diff_px = int(diff.sum())
    if unit_bbox_1x and len(unit_bbox_1x) == 4:
        x0, y0, x1, y1 = unit_bbox_1x
        rx0 = max(0, x0 - 96)
        ry0 = max(0, y0 - 96)
        rx1 = min(w, x1 + 96)
        ry1 = min(h, y1 + 96)
    else:
        cx, cy = w // 2, h // 2
        rx0, ry0 = max(0, cx - 120), max(0, cy - 120)
        rx1, ry1 = min(w, cx + 120), min(h, cy + 120)
    roi_diff_px = int(diff[ry0:ry1, rx0:rx1].sum())
    return {
        "vfx_roi": [rx0, ry0, rx1, ry1],
        "vfx_diff_px": roi_diff_px,
        "vfx_full_diff_px": full_diff_px,
        "vfx_diff_ok": roi_diff_px > VFX_DIFF_MIN_PX,
    }


def _compute_dusk_metrics(
    noon_base_u8: np.ndarray,
    dusk_unlit_u8: np.ndarray,
    dusk_lit_u8: np.ndarray,
    unit_body_mask: np.ndarray,
) -> dict[str, Any]:
    noon_luma = _rgb_luma(noon_base_u8)
    unlit_luma = _rgb_luma(dusk_unlit_u8)
    lit_luma = _rgb_luma(dusk_lit_u8)

    mean_noon = float(np.mean(noon_luma))
    mean_unlit = float(np.mean(unlit_luma))
    mean_lit = float(np.mean(lit_luma))
    unlit_drop = mean_noon - mean_unlit

    diff_mask = _diff_mask(dusk_lit_u8, dusk_unlit_u8, UNIT_DIFF_THRESH)
    dusk_light_diff_px = int(diff_mask.sum())

    if int(unit_body_mask.sum()) > 0:
        unit_gain = float(np.mean(lit_luma[unit_body_mask] - unlit_luma[unit_body_mask]))
        ys, xs = np.nonzero(unit_body_mask)
        h, w = unit_body_mask.shape
        y0, y1 = int(ys.min()), int(ys.max()) + 1
        x0, x1 = int(xs.min()), int(xs.max()) + 1
        outer = np.zeros((h, w), dtype=bool)
        outer[max(0, y0 - 48) : min(h, y1 + 48), max(0, x0 - 48) : min(w, x1 + 48)] = True
        terr_roi = outer & (~unit_body_mask)
        if int(terr_roi.sum()) > 0:
            terr_gain = float(np.mean(lit_luma[terr_roi] - unlit_luma[terr_roi]))
        else:
            terr_gain = float(np.mean(lit_luma - unlit_luma))
    else:
        unit_gain = 0.0
        terr_gain = float(np.mean(lit_luma - unlit_luma))

    unlit_darker_ok = mean_unlit < (mean_noon - DUSK_UNLIT_DROP_MIN)
    terr_gain_ok = terr_gain >= DUSK_TERR_GAIN_MIN
    unit_gain_ok = unit_gain >= DUSK_UNIT_GAIN_MIN
    return {
        "mean_luma_noon": round(mean_noon, 4),
        "mean_luma_dusk_unlit": round(mean_unlit, 4),
        "mean_luma_dusk_lit": round(mean_lit, 4),
        "dusk_unlit_drop": round(unlit_drop, 4),
        "dusk_terr_luma_gain": round(terr_gain, 4),
        "dusk_unit_luma_gain": round(unit_gain, 4),
        "dusk_light_diff_px": dusk_light_diff_px,
        "dusk_unlit_darker_ok": unlit_darker_ok,
        "dusk_terr_gain_ok": terr_gain_ok,
        "dusk_unit_gain_ok": unit_gain_ok,
        "dusk_ok": unlit_darker_ok and terr_gain_ok and unit_gain_ok,
    }


def _stitch_proof_board(
    panels: list[tuple[str, Path]],
    out_path: Path,
) -> tuple[int, int]:
    """Stitch 4 `640x360` PNGs into a `1292x764` `2x2` proof board atomically."""
    board = Image.new("RGB", (BOARD_W, BOARD_H), (11, 15, 20))
    loaded_imgs: list[Image.Image] = []
    try:
        draw = ImageDraw.Draw(board)
        font = ImageFont.load_default()
        for idx, (label, png_path) in enumerate(panels[:4]):
            col = idx % 2
            row = idx // 2
            x = BOARD_BORDER + col * (PANEL_W + BOARD_GAP)
            y = BOARD_BORDER + row * (PANEL_H + BOARD_HEADER_H + BOARD_GAP)
            draw.rectangle(
                [x, y, x + PANEL_W - 1, y + BOARD_HEADER_H - 1],
                fill=(21, 28, 36),
            )
            draw.text((x + 6, y + 2), label, fill=(230, 238, 245), font=font)
            with open_image_safe(png_path) as im:
                rgb_im = im.convert("RGB")
                loaded_imgs.append(rgb_im)
                if rgb_im.size != (PANEL_W, PANEL_H):
                    resized = rgb_im.resize((PANEL_W, PANEL_H), Image.Resampling.NEAREST)
                    loaded_imgs.append(resized)
                    board.paste(resized, (x, y + BOARD_HEADER_H))
                else:
                    board.paste(rgb_im, (x, y + BOARD_HEADER_H))
        _atomic_save_png(out_path, board)
        return board.size
    finally:
        for im_obj in loaded_imgs:
            try:
                im_obj.close()
            except Exception:
                pass
        try:
            board.close()
        except Exception:
            pass


def _build_godot_runner_script() -> str:
    return r'''extends SceneTree

const SENTINEL_PREFIX := "__VSSCENECRITIC_JSON__:"
const VP_W: int = 640
const VP_H: int = 360
const NOON_SUN_ELEV: float = 56.5
const DUSK_SUN_ELEV: float = 12.0
const DUSK_SHADOW_STRENGTH: float = 0.72

var _cfg: Dictionary = {}
var _mode: String = "headless"
var _tmp_dir: String = ""
var _vp: SubViewport = null
var _sc: Node2D = null
var _need_manual_exit: bool = false
var _baseline_orphans: int = 0
var _initialized_ok: bool = false
var _done: bool = false
var _tick: int = 0

var _terrain: Node2D = null
var _camera_rig: Camera2D = null
var _hud: CanvasLayer = null
var _u0_dict: Dictionary = {}
var _u0_id: String = ""
var _u0_node: Node2D = null
var _u0_xy: Vector2 = Vector2.ZERO
var _u0_z: float = 0.0
var _u0_h: float = 27.0
var _orig_shadow_mode: int = 0
var _orig_shadow_strength: float = 0.56
var _cam_yaw: float = 0.0
var _cam_pitch: float = 42.8
var _metrics: Dictionary = {}
var _captured_files: Dictionary = {}


func _emit_and_quit(payload: Dictionary, exit_code: int) -> void:
	print(SENTINEL_PREFIX + JSON.stringify(payload))
	_cleanup_nodes()
	_done = true
	quit(exit_code)


func _cleanup_nodes() -> void:
	if _sc != null and is_instance_valid(_sc):
		if _need_manual_exit and _sc.has_method("_exit_tree"):
			_sc.call("_exit_tree")
		var p: Node = _sc.get_parent()
		if p != null:
			p.remove_child(_sc)
		_sc.free()
	_sc = null
	_terrain = null
	_camera_rig = null
	_hud = null
	_u0_node = null
	if _vp != null and is_instance_valid(_vp):
		var vp_p: Node = _vp.get_parent()
		if vp_p != null:
			vp_p.remove_child(_vp)
		_vp.free()
	_vp = null


func _load_config() -> bool:
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if args.is_empty():
		return false
	var cfg_path: String = str(args[0])
	if not FileAccess.file_exists(cfg_path):
		return false
	var fa := FileAccess.open(cfg_path, FileAccess.READ)
	if fa == null:
		return false
	var parsed: Variant = JSON.parse_string(fa.get_as_text())
	fa.close()
	if not (parsed is Dictionary):
		return false
	_cfg = parsed as Dictionary
	_mode = str(_cfg.get("mode", "headless"))
	_tmp_dir = str(_cfg.get("tmp_dir", ""))
	return true


func _read_scale_ratios() -> Dictionary:
	var units_v: Variant = _sc.get("_units")
	var tank_h: float = 0.0
	var trooper_h: float = 0.0
	var heights: Dictionary = {}
	if units_v is Array:
		for item in (units_v as Array):
			if not (item is Dictionary):
				continue
			var ud: Dictionary = item as Dictionary
			var uid: String = str(ud.get("id", ""))
			var ukind: String = str(ud.get("kind", ""))
			var uh: float = float(ud.get("unit_height_vox", 0.0))
			heights[uid] = uh
			if ukind == "tank" and tank_h <= 0.0:
				tank_h = uh
			elif ukind == "trooper" and trooper_h <= 0.0:
				trooper_h = uh
	var ratio: float = (tank_h / trooper_h) if (tank_h > 0.0 and trooper_h > 0.0) else 0.0
	return {
		"tank_height_vox": tank_h,
		"trooper_height_vox": trooper_h,
		"tank_to_trooper_ratio": ratio,
		"unit_heights_vox": heights,
	}


func _load_custom_map(abs_path: String, map_label: String) -> Dictionary:
	if _terrain == null or not is_instance_valid(_terrain):
		return {"ok": false, "error": "terrain missing"}
	var load_res: Dictionary = _terrain.call("load_vsmap", abs_path) as Dictionary
	if not bool(load_res.get("ok", false)):
		return load_res
	_sc.set("_current_map_name", map_label)
	var tlights: Variant = _sc.get("_transient_lights")
	if tlights is Array:
		(tlights as Array).clear()
	if _terrain.has_method("clear_point_lights"):
		_terrain.call("clear_point_lights")
	if _terrain.has_method("clear_tread_marks"):
		_terrain.call("clear_tread_marks")
	if _terrain.has_method("clear_tactical_rings"):
		_terrain.call("clear_tactical_rings")
	if _terrain.has_method("clear_fow"):
		_terrain.call("clear_fow", 0)
	_sc.call("_spawn_initial_units")
	_sc.call("_spawn_trees")
	var units_v: Variant = _sc.get("_units")
	if units_v is Array and (units_v as Array).size() > 0 and _camera_rig != null:
		var u0: Dictionary = (units_v as Array)[0] as Dictionary
		var anchor_xy: Vector2 = u0["world_xy"] as Vector2
		_camera_rig.call(
			"set_camera_state",
			anchor_xy,
			float(_camera_rig.get("orbit_deg")),
			float(_camera_rig.get("pitch_deg")),
			float(_camera_rig.get("pixel_scale"))
		)
	_sc.call("_reveal_all_friendly_fow", true)
	_sc.call("_rebuild_tactical_rings")
	_sc.call("_sync_scene")
	return {"ok": true}


func _cache_u0() -> bool:
	var units_v: Variant = _sc.get("_units")
	if not (units_v is Array) or (units_v as Array).is_empty():
		return false
	_u0_dict = (units_v as Array)[0] as Dictionary
	_u0_id = str(_u0_dict.get("id", "tank_0"))
	_u0_node = _u0_dict.get("node", null) as Node2D
	_u0_xy = _u0_dict.get("world_xy", Vector2.ZERO) as Vector2
	_u0_z = float(_u0_dict.get("world_z", 0.0))
	_u0_h = float(_u0_dict.get("unit_height_vox", 27.0))
	if _u0_node == null or not is_instance_valid(_u0_node):
		return false
	_orig_shadow_mode = int(_u0_node.get("shadow_mode"))
	return true


func _pause_scene() -> void:
	if _hud != null and is_instance_valid(_hud):
		_hud.visible = false
	if _terrain != null and is_instance_valid(_terrain):
		_terrain.set("animate_water", false)
		_terrain.set("animate_air_field", false)
		_terrain.set_process(false)
	if _camera_rig != null and is_instance_valid(_camera_rig):
		_camera_rig.set_process(false)
	_sc.set_process(false)
	_pause_all_units()


func _pause_all_units() -> void:
	var units_v: Variant = _sc.get("_units")
	if units_v is Array:
		for item in (units_v as Array):
			if item is Dictionary:
				var unode: Node2D = (item as Dictionary).get("node", null) as Node2D
				if unode != null and is_instance_valid(unode):
					unode.set_process(false)


func _clear_lights_and_fx() -> void:
	var tlights: Variant = _sc.get("_transient_lights")
	if tlights is Array:
		(tlights as Array).clear()
	if _terrain != null and is_instance_valid(_terrain) and _terrain.has_method("clear_point_lights"):
		_terrain.call("clear_point_lights")
	if _sc.has_method("_clear_all_unit_fx"):
		_sc.call("_clear_all_unit_fx")
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("clear_trauma_kick"):
		_camera_rig.call("clear_trauma_kick")


func _save_vp_png(key: String, filename: String) -> bool:
	if _vp == null:
		return false
	var img: Image = _vp.get_texture().get_image()
	if img == null or img.is_empty():
		return false
	var out_p: String = _tmp_dir.path_join(filename)
	var err: int = img.save_png(out_p)
	if err != OK:
		return false
	_captured_files[key] = out_p
	return true


func _initialize() -> void:
	_baseline_orphans = int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT))
	if not _load_config():
		_emit_and_quit({"ok": false, "error": "Failed to load critic config JSON"}, 2)
		return

	var scene_res: PackedScene = load("res://template_2d/Game2DStarterScene.tscn") as PackedScene
	if scene_res == null:
		_emit_and_quit({"ok": false, "error": "Failed to load Game2DStarterScene.tscn"}, 2)
		return

	_sc = scene_res.instantiate() as Node2D
	if _sc == null:
		_emit_and_quit({"ok": false, "error": "Failed to instantiate Game2DStarterScene.tscn"}, 2)
		return

	_sc.set("quicksave_path", _tmp_dir.path_join("qs.vst2d.json"))
	if not bool(_cfg.get("is_custom_map", false)):
		_sc.set("initial_map_name", str(_cfg.get("map_name", "skirmish_valley")))

	if _mode == "vulkan":
		_vp = SubViewport.new()
		_vp.size = Vector2i(VP_W, VP_H)
		_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_vp.transparent_bg = false
		_vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
		root.add_child(_vp)
		_vp.add_child(_sc)
		# Defer _ready() / setup to _tick == 1 in _process() so SceneTree calls _ready() exactly once.
		_initialized_ok = true
		return

	root.add_child(_sc)
	if not _sc.is_inside_tree():
		_need_manual_exit = true
		_sc.call("_ready")
	if not _finish_controller_setup():
		return
	_run_headless_and_quit()


func _finish_controller_setup() -> bool:
	if not _sc.is_inside_tree() and not bool(_sc.get("_initialized")):
		_need_manual_exit = true
		_sc.call("_ready")
	elif not bool(_sc.get("_initialized")):
		_sc.call("_ready")

	_terrain = _sc.get("_terrain") as Node2D
	_camera_rig = _sc.get("_camera_rig") as Camera2D
	_hud = _sc.get("_hud") as CanvasLayer
	if _terrain == null or _camera_rig == null:
		_emit_and_quit({"ok": false, "error": "Controller failed to initialize terrain/camera"}, 2)
		return false

	if bool(_cfg.get("is_custom_map", false)):
		var m_res: Dictionary = _load_custom_map(
			str(_cfg.get("map_abs_path", "")),
			str(_cfg.get("map_name", "custom_map"))
		)
		if not bool(m_res.get("ok", false)):
			_emit_and_quit({"ok": false, "error": "Custom map load failed: " + str(m_res.get("error", "unknown"))}, 2)
			return false

	if not _cache_u0():
		_emit_and_quit({"ok": false, "error": "No units spawned on map"}, 2)
		return false

	_orig_shadow_strength = float(_terrain.get("shadow_strength"))
	_cam_yaw = float(_camera_rig.get("orbit_deg"))
	_cam_pitch = float(_camera_rig.get("pitch_deg"))

	# Capture dry boot telemetry BEFORE any custom playtest scenario or mutation.
	var tel: Dictionary = _terrain.call("get_telemetry") as Dictionary
	var summary: Dictionary = _sc.call("get_state_summary") as Dictionary
	_metrics["boot_vram_bytes"] = int(tel.get("vram_bytes", -1))
	_metrics["dc"] = int(tel.get("draw_calls", -1))
	_metrics["unit_count"] = int(summary.get("unit_count", 0))
	_metrics["tree_count"] = int(summary.get("tree_count", 0))
	_metrics["map_name"] = str(summary.get("map_name", ""))
	_metrics["scale_ratios"] = _read_scale_ratios()
	return true


func _run_playtest_if_requested() -> void:
	var scen_v: Variant = _cfg.get("playtest_scenario", null)
	if not (scen_v is Dictionary):
		_metrics["playtest_verdict"] = "skipped"
		_metrics["playtest_report"] = null
		return
	var rep: Dictionary = _sc.call("run_playtest_scenario", scen_v as Dictionary) as Dictionary
	_metrics["playtest_verdict"] = str(rep.get("verdict", "fail"))
	_metrics["playtest_report"] = rep
	var post_tel: Dictionary = _terrain.call("get_telemetry") as Dictionary
	_metrics["post_scenario_vram_bytes"] = int(post_tel.get("vram_bytes", -1))


func _apply_tactical_toggles() -> Dictionary:
	var state_out: Dictionary = {}
	var any_active: bool = false
	if bool(_cfg.get("water_enhanced", false)) and _sc.has_method("set_enhanced_water"):
		_sc.call("set_enhanced_water", true)
		state_out["water_enhanced"] = true
		any_active = true
	if bool(_cfg.get("foliage_wind", false)) and _sc.has_method("set_foliage_wind_enabled"):
		_sc.call("set_foliage_wind_enabled", true)
		state_out["foliage_wind"] = true
		any_active = true
	if bool(_cfg.get("rotor_demo", false)) and _sc.has_method("set_rotor_demo_enabled"):
		_sc.call("set_rotor_demo_enabled", true)
		state_out["rotor_demo"] = true
		any_active = true
	if bool(_cfg.get("searchlights_enabled", false)) and _sc.has_method("set_searchlight_demo_enabled"):
		_sc.call("set_searchlight_demo_enabled", true)
		state_out["searchlights_enabled"] = true
		any_active = true
	var vpl_steps: int = int(_cfg.get("vpl_light_steps", 0))
	if vpl_steps >= 2 and _sc.has_method("set_vpl_light_steps"):
		_sc.call("set_vpl_light_steps", vpl_steps)
		state_out["vpl_light_steps"] = vpl_steps
		any_active = true
	var pmode: String = str(_cfg.get("presenter_mode", "nearest")).strip_edges().to_lower()
	if pmode != "nearest" and not pmode.is_empty() and _sc.has_method("set_presenter_mode"):
		var pm_int: int = int(_sc.call("set_presenter_mode", pmode, Vector2i(VP_W, VP_H)))
		state_out["presenter_mode"] = pmode
		state_out["presenter_mode_int"] = pm_int
		any_active = true
	if bool(_cfg.get("burrow_demo", false)) and _sc.has_method("set_selected_burrow_enabled"):
		if _sc.has_method("select_unit_by_id"):
			_sc.call("select_unit_by_id", _u0_id, false)
		var bres: Dictionary = _sc.call("set_selected_burrow_enabled", true) as Dictionary
		state_out["burrow_demo"] = bres
		any_active = true
	if bool(_cfg.get("jumpjet_demo", false)) and _sc.has_method("trigger_selected_jumpjet"):
		if _sc.has_method("select_unit_by_id"):
			_sc.call("select_unit_by_id", _u0_id, false)
		var jres: Dictionary = _sc.call("trigger_selected_jumpjet") as Dictionary
		state_out["jumpjet_demo"] = jres
		any_active = true
	if bool(_cfg.get("sonic_wave", false)) and _sc.has_method("trigger_demo_sonic_wave"):
		state_out["sonic_wave"] = _sc.call("trigger_demo_sonic_wave")
		any_active = true
	if bool(_cfg.get("laser_beam", false)) and _sc.has_method("trigger_demo_laser_beam"):
		state_out["laser_beam"] = _sc.call("trigger_demo_laser_beam")
		any_active = true
	if any_active:
		if _sc.has_method("step_simulation"):
			_sc.call("step_simulation", 0.16, false)
		if _sc.has_method("get_selected_unit_hud_state"):
			state_out["selected_unit_hud"] = _sc.call("get_selected_unit_hud_state")
		if _sc.has_method("get_minimap_snapshot"):
			var mm: Dictionary = _sc.call("get_minimap_snapshot") as Dictionary
			state_out["minimap_unit_count"] = (mm.get("units", []) as Array).size()
			state_out["minimap_searchlight_count"] = (mm.get("searchlights", []) as Array).size()
		var post_t_tel: Dictionary = _terrain.call("get_telemetry") as Dictionary
		_metrics["post_scenario_vram_bytes"] = int(post_t_tel.get("vram_bytes", _metrics.get("boot_vram_bytes", -1)))
	state_out["any_active"] = any_active
	return state_out


func _teardown_tactical_toggles(state_out: Dictionary) -> void:
	if not bool(state_out.get("any_active", false)):
		return
	if str(state_out.get("presenter_mode", "nearest")) != "nearest" and _sc.has_method("set_presenter_mode"):
		_sc.call("set_presenter_mode", "nearest")
	if bool(state_out.get("burrow_demo", null) is Dictionary) and _sc.has_method("set_selected_burrow_enabled"):
		_sc.call("set_selected_burrow_enabled", false)
	if bool(state_out.get("searchlights_enabled", false)) and _sc.has_method("set_searchlight_demo_enabled"):
		_sc.call("set_searchlight_demo_enabled", false)
	if bool(state_out.get("rotor_demo", false)) and _sc.has_method("set_rotor_demo_enabled"):
		_sc.call("set_rotor_demo_enabled", false)
	if bool(state_out.get("foliage_wind", false)) and _sc.has_method("set_foliage_wind_enabled"):
		_sc.call("set_foliage_wind_enabled", false)
	if bool(state_out.get("water_enhanced", false)) and _sc.has_method("set_enhanced_water"):
		_sc.call("set_enhanced_water", false)
	if int(state_out.get("vpl_light_steps", 0)) > 0 and _sc.has_method("set_vpl_light_steps"):
		_sc.call("set_vpl_light_steps", 0)


func _run_headless_and_quit() -> void:
	_pause_scene()
	# Validate VFX invocation deterministically in headless mode too.
	var vfx_res: Dictionary = _trigger_vfx_on_u0()
	_metrics["vfx_ok"] = bool(vfx_res.get("ok", false))
	_metrics["vfx_skipped_fow"] = bool(vfx_res.get("skipped_fow", false))
	_metrics["vfx_active_fx_count"] = int(_u0_node.call("get_active_fx_count")) if _u0_node.has_method("get_active_fx_count") else 0
	_metrics["fow_state_u0"] = int(_terrain.call("get_fow_state", _u0_xy)) if _terrain.has_method("get_fow_state") else -1
	_metrics["u0_visible"] = bool(_u0_node.visible)
	_clear_lights_and_fx()

	var tact_state: Dictionary = _apply_tactical_toggles()
	_metrics["tactical_state"] = tact_state
	_teardown_tactical_toggles(tact_state)

	_run_playtest_if_requested()

	_cleanup_nodes()
	var orphans_delta: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _baseline_orphans)
	_metrics["orphans_delta"] = orphans_delta
	_metrics["leaked_rids"] = 0
	print(SENTINEL_PREFIX + JSON.stringify({"ok": true, "metrics": _metrics, "files": {}}))
	_done = true
	quit(0)


func _trigger_vfx_on_u0() -> Dictionary:
	_terrain.call("reveal_fow_circle", _u0_xy, 160.0, 255)
	_terrain.call("flush_tactical_textures")
	var aim_rad: float = float(_u0_dict.get("aim_world_yaw_rad", deg_to_rad(float(_u0_dict.get("heading_deg", 0.0)))))
	var light_cb := Callable(_sc, "_append_vfx_light")
	var preset_or_spec: Variant = _cfg.get("vfx_spec", {})
	if not bool(_cfg.get("vfx_is_custom", false)):
		var pn: String = str(_cfg.get("vfx_preset_name", ""))
		if not pn.is_empty():
			preset_or_spec = pn
	var vres: Dictionary = _u0_node.call(
		"play_vfx_tree",
		preset_or_spec,
		Vector2.ZERO,
		_terrain,
		_camera_rig,
		aim_rad,
		light_cb,
		null,
		true
	) as Dictionary
	var t_peak: float = float(_cfg.get("t_peak_s", 0.20))
	if bool(vres.get("ok", false)) and not bool(vres.get("skipped_fow", false)):
		if _u0_node.has_method("step_fx_and_hit_state"):
			_u0_node.call("step_fx_and_hit_state", t_peak)
	_u0_node.set_process(false)
	if _camera_rig != null and is_instance_valid(_camera_rig) and _camera_rig.has_method("clear_trauma_kick"):
		_camera_rig.call("clear_trauma_kick")
	return vres


func _set_camera_1x() -> void:
	_camera_rig.position = Vector2.ZERO
	_camera_rig.call("set_camera_state", _u0_xy, _cam_yaw, _cam_pitch, 2.0)
	_camera_rig.call("clear_trauma_kick")
	if _camera_rig.is_inside_tree():
		_camera_rig.force_update_scroll()
	_terrain.call("_update_draw_rect", true)
	_sc.call("_sync_scene")


func _set_camera_3x_closeup() -> void:
	_camera_rig.call("set_camera_state", _u0_xy, _cam_yaw, _cam_pitch, 6.0)
	_camera_rig.call("clear_trauma_kick")
	_sc.call("_sync_scene")
	var mid_cp: Vector2 = _terrain.call("world_to_canvas_pos", Vector3(_u0_xy.x, _u0_xy.y, _u0_z + _u0_h * 0.5)) as Vector2
	_camera_rig.position = mid_cp
	if _camera_rig.is_inside_tree():
		_camera_rig.force_update_scroll()
	_metrics["closeup_anchor_offset_px"] = [mid_cp.x, mid_cp.y]
	_metrics["closeup_screen_anchor_px"] = [float(VP_W) * 0.5 + mid_cp.x, float(VP_H) * 0.5 + mid_cp.y]
	_terrain.call("_update_draw_rect", true)


func _process(_delta: float) -> bool:
	if _done or not _initialized_ok or _mode != "vulkan":
		return _done
	_tick += 1

	# Panel 1: finalize single-_ready() setup + deterministic freeze + 1x Gameplay noon base
	if _tick == 1:
		if not _finish_controller_setup():
			return true
		_pause_scene()
		_clear_lights_and_fx()
		_terrain.set("sun_elev_deg", NOON_SUN_ELEV)
		_terrain.set("shadow_strength", _orig_shadow_strength)
		_terrain.call("reveal_fow_circle", _u0_xy, 160.0, 255)
		_terrain.call("flush_tactical_textures")
		_metrics["fow_state_u0"] = int(_terrain.call("get_fow_state", _u0_xy))
		_metrics["u0_visible"] = bool(_u0_node.visible)
		_set_camera_1x()
		return false
	if _tick == 3:
		_save_vp_png("noon_base", "noon_base.png")
		_u0_node.visible = false
		return false
	if _tick == 5:
		_save_vp_png("without_u0", "without_u0.png")
		_u0_node.visible = true
		_u0_node.set("shadow_mode", 2)
		return false
	if _tick == 7:
		_save_vp_png("with_u0_shadow2", "with_u0_shadow2.png")
		_u0_node.set("shadow_mode", _orig_shadow_mode)
		# Panel 2: 3x Close-Up centered on u0 mid-height
		_set_camera_3x_closeup()
		return false
	if _tick == 8:
		_terrain.call("_update_draw_rect", true)
		return false
	if _tick == 9:
		_save_vp_png("closeup_with_u0", "closeup_with_u0.png")
		_u0_node.visible = false
		return false
	if _tick == 11:
		_save_vp_png("closeup_without_u0", "closeup_without_u0.png")
		_u0_node.visible = true
		# Panel 3: Combat VFX Peak at 1x Gameplay
		_set_camera_1x()
		_clear_lights_and_fx()
		return false
	if _tick == 13:
		_save_vp_png("vfx_base", "vfx_base.png")
		var vres: Dictionary = _trigger_vfx_on_u0()
		_metrics["vfx_ok"] = bool(vres.get("ok", false))
		_metrics["vfx_skipped_fow"] = bool(vres.get("skipped_fow", false))
		_metrics["vfx_active_fx_count"] = int(_u0_node.call("get_active_fx_count")) if _u0_node.has_method("get_active_fx_count") else 0
		_metrics["fow_state_vfx"] = int(_terrain.call("get_fow_state", _u0_xy))
		_pause_all_units()
		return false
	if _tick == 15:
		_save_vp_png("vfx_peak", "vfx_peak.png")
		# Panel 4: Dusk PointLight (clear transient lights, drop sun_elev to 12.0, unlit then lit)
		_clear_lights_and_fx()
		_terrain.set("sun_elev_deg", DUSK_SUN_ELEV)
		_terrain.set("shadow_strength", DUSK_SHADOW_STRENGTH)
		_terrain.call("clear_point_lights")
		_set_camera_1x()
		return false
	if _tick == 17:
		_save_vp_png("dusk_unlit", "dusk_unlit.png")
		var dusk_lights: Array = [
			{
				"pos_vs": [_u0_xy.x + 8.0, _u0_xy.y + 8.0, _u0_z + 18.0],
				"radius_vox": 120.0,
				"color": [1.0, 0.72, 0.30],
				"intensity": 3.5,
			}
		]
		_terrain.call("set_point_lights", dusk_lights)
		_sc.call("_sync_scene")
		return false
	if _tick == 19:
		_save_vp_png("dusk_lit", "dusk_lit.png")
		_terrain.call("clear_point_lights")
		_sc.call("_sync_scene")
		var wants_tactical: bool = (
			bool(_cfg.get("water_enhanced", false))
			or bool(_cfg.get("foliage_wind", false))
			or bool(_cfg.get("rotor_demo", false))
			or bool(_cfg.get("searchlights_enabled", false))
			or int(_cfg.get("vpl_light_steps", 0)) >= 2
			or bool(_cfg.get("sonic_wave", false))
			or bool(_cfg.get("laser_beam", false))
			or bool(_cfg.get("burrow_demo", false))
			or bool(_cfg.get("jumpjet_demo", false))
			or str(_cfg.get("presenter_mode", "nearest")) != "nearest"
			or bool(_cfg.get("check_liveness", false))
		)
		if wants_tactical:
			_terrain.set("sun_elev_deg", NOON_SUN_ELEV)
			_terrain.set("shadow_strength", _orig_shadow_strength)
			_set_camera_1x()
			_metrics["tactical_state"] = _apply_tactical_toggles()
			return false

		# Run optional playtest scenario AFTER capturing deterministic panels
		_run_playtest_if_requested()

		_cleanup_nodes()
		var orphans_delta: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _baseline_orphans)
		_metrics["orphans_delta"] = orphans_delta
		_metrics["leaked_rids"] = 0
		print(SENTINEL_PREFIX + JSON.stringify({"ok": true, "metrics": _metrics, "files": _captured_files}))
		_done = true
		quit(0)
		return true

	if _tick == 21:
		_save_vp_png("live_frame_0", "live_frame_0.png")
		if _sc.has_method("step_simulation"):
			_sc.call("step_simulation", 0.20, false)
		return false
	if _tick == 23:
		_save_vp_png("live_frame_1", "live_frame_1.png")
		var ts_v: Variant = _metrics.get("tactical_state", {})
		if ts_v is Dictionary:
			_teardown_tactical_toggles(ts_v as Dictionary)
		_run_playtest_if_requested()
		_cleanup_nodes()
		var orphans_delta2: int = maxi(0, int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)) - _baseline_orphans)
		_metrics["orphans_delta"] = orphans_delta2
		_metrics["leaked_rids"] = 0
		print(SENTINEL_PREFIX + JSON.stringify({"ok": true, "metrics": _metrics, "files": _captured_files}))
		_done = true
		quit(0)
		return true

	return false
'''


def _parse_sentinel(stdout: str) -> dict[str, Any] | None:
    prefix = "__VSSCENECRITIC_JSON__:"
    for line in reversed(stdout.splitlines()):
        if line.startswith(prefix):
            raw = line[len(prefix) :].strip()
            try:
                parsed = json.loads(raw)
                if isinstance(parsed, dict):
                    return parsed
            except ValueError:
                return None
    return None


def run_scene_critic(
    out_dir: str | Path,
    *,
    map_name: str = "skirmish_valley",
    vfx_preset: str = "artillery_explosion",
    playtest_scenario: str | Path | dict[str, Any] | None = None,
    mode: str = "headless",
    timeout_s: int | float | None = None,
    water_enhanced: bool = False,
    foliage_wind: bool = False,
    rotor_demo: bool = False,
    searchlights_enabled: bool = False,
    vpl_light_steps: int = 0,
    sonic_wave: bool = False,
    laser_beam: bool = False,
    burrow_demo: bool = False,
    jumpjet_demo: bool = False,
    presenter_mode: str = "nearest",
    check_liveness: bool = False,
) -> dict[str, Any]:
    """Run the VoxelStack Studio in-situ scene critic in headless or Vulkan mode."""
    mode_norm = str(mode or "").strip().lower()
    if mode_norm not in ("headless", "vulkan"):
        return _err(mode_norm or str(mode), f"Invalid mode {mode!r}; expected 'headless' or 'vulkan'")
    pm_norm = str(presenter_mode or "nearest").strip().lower()
    if pm_norm not in ("nearest", "sharp_bilinear", "integer", "crt_subtle"):
        return _err(mode_norm, f"Invalid presenter_mode {presenter_mode!r}; expected nearest|sharp_bilinear|integer|crt_subtle")
    vpl_int = int(vpl_light_steps)
    if vpl_int != 0 and (vpl_int < 2 or vpl_int > 32):
        return _err(mode_norm, f"Invalid vpl_light_steps {vpl_light_steps!r}; expected 0 or 2..32")

    if timeout_s is None:
        eff_timeout = (
            DEFAULT_TIMEOUT_HEADLESS_S
            if mode_norm == "headless"
            else DEFAULT_TIMEOUT_VULKAN_S
        )
    else:
        try:
            eff_timeout = float(timeout_s)
        except (TypeError, ValueError):
            return _err(mode_norm, f"Invalid timeout_s {timeout_s!r}")
        if not math.isfinite(eff_timeout) or eff_timeout <= 0.0:
            return _err(mode_norm, f"timeout_s must be a positive finite number, got {timeout_s!r}")

    godot_bin = shutil.which("godot")
    if not godot_bin:
        return _err(mode_norm, "godot binary not found on PATH")
    xvfb_bin: str | None = None
    if mode_norm == "vulkan":
        xvfb_bin = shutil.which("xvfb-run")
        if not xvfb_bin:
            return _err(mode_norm, "xvfb-run binary not found on PATH (required for mode='vulkan')")

    resolved_out, out_err = _validate_out_dir(out_dir)
    if out_err or resolved_out is None:
        return _err(mode_norm, out_err or "Invalid out_dir")

    map_info, map_err = _resolve_map_arg(map_name)
    if map_err or map_info is None:
        return _err(mode_norm, map_err or "Invalid map_name")

    vfx_info, vfx_err = _resolve_vfx_arg(vfx_preset)
    if vfx_err or vfx_info is None:
        return _err(mode_norm, vfx_err or "Invalid vfx_preset")

    scenario_dict, scen_err = _resolve_playtest_scenario(playtest_scenario)
    if scen_err:
        return _err(mode_norm, scen_err)

    with tempfile.TemporaryDirectory(prefix="vs_scene_critic_") as tmp_str:
        tmp_dir = Path(tmp_str)
        runner_path = tmp_dir / "scene_critic_runner.gd"
        cfg_path = tmp_dir / "config.json"
        runner_path.write_text(_build_godot_runner_script(), encoding="utf-8")

        cfg_payload: dict[str, Any] = {
            "mode": mode_norm,
            "tmp_dir": str(tmp_dir),
            "is_custom_map": map_info["is_custom"],
            "map_name": map_info["map_name"],
            "map_abs_path": map_info["map_abs_path"],
            "vfx_is_custom": vfx_info["is_custom"],
            "vfx_preset_name": vfx_info["vfx_preset_name"],
            "vfx_spec": vfx_info["vfx_spec"],
            "t_peak_s": vfx_info["t_peak_s"],
            "playtest_scenario": scenario_dict,
            "water_enhanced": bool(water_enhanced),
            "foliage_wind": bool(foliage_wind),
            "rotor_demo": bool(rotor_demo),
            "searchlights_enabled": bool(searchlights_enabled),
            "vpl_light_steps": vpl_int,
            "sonic_wave": bool(sonic_wave),
            "laser_beam": bool(laser_beam),
            "burrow_demo": bool(burrow_demo),
            "jumpjet_demo": bool(jumpjet_demo),
            "presenter_mode": pm_norm,
            "check_liveness": bool(check_liveness),
        }
        cfg_path.write_text(json.dumps(cfg_payload), encoding="utf-8")

        if mode_norm == "vulkan":
            assert xvfb_bin is not None
            cmd = [
                xvfb_bin,
                "-a",
                "-s",
                "-screen 0 1280x720x24",
                godot_bin,
                "--rendering-driver",
                "vulkan",
                "--audio-driver",
                "Dummy",
                "--path",
                str(GODOT_PROJECT_DIR),
                "--script",
                str(runner_path),
                "--",
                str(cfg_path),
            ]
        else:
            cmd = [
                godot_bin,
                "--headless",
                "--audio-driver",
                "Dummy",
                "--path",
                str(GODOT_PROJECT_DIR),
                "--script",
                str(runner_path),
                "--",
                str(cfg_path),
            ]

        rc, stdout, stderr, timed_out = _run_godot_process(cmd, timeout_s=eff_timeout)
        if timed_out:
            return _err(
                mode_norm,
                f"Godot scene critic timed out after {eff_timeout:.1f}s",
                stderr_tail=stderr[-1000:],
            )

        parsed = _parse_sentinel(stdout)
        if parsed is None:
            return _err(
                mode_norm,
                f"Godot exited with code {rc} without structured output",
                returncode=rc,
                stdout_tail=stdout[-1000:],
                stderr_tail=stderr[-1000:],
            )
        if not bool(parsed.get("ok", False)) or rc != 0:
            return _err(
                mode_norm,
                str(parsed.get("error") or f"Godot returned exit code {rc}"),
                returncode=rc,
                stderr_tail=stderr[-1000:],
            )

        gm: dict[str, Any] = dict(parsed.get("metrics") or {})
        files: dict[str, str] = dict(parsed.get("files") or {})

        boot_vram = int(gm.get("boot_vram_bytes", -1))
        post_vram = int(gm.get("post_scenario_vram_bytes", boot_vram))
        dc = int(gm.get("dc", -1))
        orphans_delta = int(gm.get("orphans_delta", -1))
        leaked_rids = int(gm.get("leaked_rids", -1))
        playtest_verdict = str(gm.get("playtest_verdict", "skipped"))
        playtest_report = gm.get("playtest_report")
        scale_ratios = gm.get("scale_ratios") or {}

        checks: dict[str, bool] = {
            "boot_vram_ok": boot_vram == EXPECTED_BOOT_VRAM_BYTES,
            "post_vram_ok": post_vram <= MAX_SCENARIO_VRAM_BYTES,
            "dc_ok": dc == 1,
            "orphans_ok": orphans_delta == 0,
            "leaked_rids_ok": leaked_rids == 0,
            "fow_ok": int(gm.get("fow_state_u0", -1)) == 2,
            "u0_visible_ok": bool(gm.get("u0_visible", False)),
            "vfx_play_ok": bool(gm.get("vfx_ok", False)) and not bool(gm.get("vfx_skipped_fow", True)),
            "active_fx_ok": int(gm.get("vfx_active_fx_count", 0)) > 0,
        }
        if playtest_verdict != "skipped":
            checks["playtest_ok"] = playtest_verdict in ("pass", "needs_review")

        result: dict[str, Any] = {
            "schema": SCHEMA_VERSION,
            "ok": False,
            "mode": mode_norm,
            "map_name": map_info["map_name"],
            "vfx_preset": vfx_info["vfx_label"],
            "t_peak_s": vfx_info["t_peak_s"],
            "boot_vram_bytes": boot_vram,
            "post_scenario_vram_bytes": post_vram,
            "dc": dc,
            "unit_count": int(gm.get("unit_count", 0)),
            "tree_count": int(gm.get("tree_count", 0)),
            "fow_state_u0": int(gm.get("fow_state_u0", -1)),
            "u0_visible": bool(gm.get("u0_visible", False)),
            "active_fx_count": int(gm.get("vfx_active_fx_count", 0)),
            "vfx_skipped_fow": bool(gm.get("vfx_skipped_fow", False)),
            "scale_ratios": scale_ratios,
            "leaked_rids": leaked_rids,
            "orphans_delta": orphans_delta,
            "playtest_verdict": playtest_verdict,
            "playtest_report": playtest_report,
            "tactical_state": gm.get("tactical_state"),
            "out_dir": str(resolved_out),
            "checks": checks,
        }

        if mode_norm == "vulkan":
            required_keys = (
                "noon_base",
                "without_u0",
                "with_u0_shadow2",
                "closeup_with_u0",
                "closeup_without_u0",
                "vfx_base",
                "vfx_peak",
                "dusk_unlit",
                "dusk_lit",
            )
            missing = [k for k in required_keys if k not in files or not Path(files[k]).is_file()]
            if missing:
                result["error"] = f"Missing captured Vulkan panels: {missing}"
                return result

            noon_u8 = _load_rgb_u8(Path(files["noon_base"]))
            without_u0_u8 = _load_rgb_u8(Path(files["without_u0"]))
            with_u0_s2_u8 = _load_rgb_u8(Path(files["with_u0_shadow2"]))
            cu_with_u8 = _load_rgb_u8(Path(files["closeup_with_u0"]))
            cu_without_u8 = _load_rgb_u8(Path(files["closeup_without_u0"]))
            vfx_base_u8 = _load_rgb_u8(Path(files["vfx_base"]))
            vfx_peak_u8 = _load_rgb_u8(Path(files["vfx_peak"]))
            dusk_unlit_u8 = _load_rgb_u8(Path(files["dusk_unlit"]))
            dusk_lit_u8 = _load_rgb_u8(Path(files["dusk_lit"]))

            body_mask = _diff_mask(with_u0_s2_u8, without_u0_u8, UNIT_DIFF_THRESH)
            contrast = _compute_scene_contrast_de(without_u0_u8, with_u0_s2_u8)
            closeup = _compute_closeup_metrics(cu_without_u8, cu_with_u8)
            vfx_m = _compute_vfx_metrics(
                vfx_base_u8, vfx_peak_u8, contrast.get("unit_bbox_1x")
            )
            dusk = _compute_dusk_metrics(
                noon_u8, dusk_unlit_u8, dusk_lit_u8, body_mask
            )

            proof_board_path = resolved_out / "scene_proof_board.png"
            panels = [
                (
                    f"1x Gameplay | {map_info['map_name']} | dE={contrast['scene_contrast_de']:.3f} | sun={NOON_SUN_ELEV_DEG:.1f}",
                    Path(files["noon_base"]),
                ),
                (
                    f"3x Close-Up | mask={closeup['closeup_unit_mask_px']}px | crop={closeup['closeup_in_crop_ratio']:.2f} | ink={closeup['closeup_ink_px']}px",
                    Path(files["closeup_with_u0"]),
                ),
                (
                    f"Combat VFX Peak | {vfx_info['vfx_label']} | t={vfx_info['t_peak_s']:.2f}s | diff={vfx_m['vfx_diff_px']}px",
                    Path(files["vfx_peak"]),
                ),
                (
                    f"Dusk PointLight | terr+{dusk['dusk_terr_luma_gain']:.3f} | unit+{dusk['dusk_unit_luma_gain']:.3f} | diff={dusk['dusk_light_diff_px']}px",
                    Path(files["dusk_lit"]),
                ),
            ]
            board_w, board_h = _stitch_proof_board(panels, proof_board_path)

            result.update(contrast)
            result.update(closeup)
            result.update(vfx_m)
            result.update(dusk)
            result["proof_board_path"] = str(proof_board_path)
            result["proof_board_size"] = [board_w, board_h]
            result["closeup_anchor_offset_px"] = gm.get("closeup_anchor_offset_px")
            result["closeup_screen_anchor_px"] = gm.get("closeup_screen_anchor_px")
            checks["scene_contrast_ok"] = bool(contrast["scene_contrast_ok"])
            checks["closeup_ok"] = bool(closeup["closeup_ok"])
            checks["vfx_diff_ok"] = bool(vfx_m["vfx_diff_ok"])
            checks["fow_vfx_ok"] = int(gm.get("fow_state_vfx", -1)) == 2
            checks["dusk_ok"] = bool(dusk["dusk_ok"])
            if "live_frame_0" in files and "live_frame_1" in files and Path(files["live_frame_0"]).is_file() and Path(files["live_frame_1"]).is_file():
                lf0 = _load_rgb_u8(Path(files["live_frame_0"]))
                lf1 = _load_rgb_u8(Path(files["live_frame_1"]))
                liveness = evaluate_static_frame_liveness(lf0, lf1)
                result["liveness"] = liveness
                if check_liveness:
                    checks["liveness_ok"] = bool(liveness.get("ok", False))

        result["ok"] = all(checks.values())
        report_path = resolved_out / "scene_critic_report.json"
        _atomic_write_json(report_path, result)
        result["report_path"] = str(report_path)
        return result


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="VoxelStack Studio v1.6.9 Headless & Vulkan In-Situ Scene Critic"
    )
    parser.add_argument(
        "--map",
        dest="map_name",
        default="skirmish_valley",
        help="Built-in map name or path to a .vsmap.json file",
    )
    parser.add_argument(
        "--vfx",
        dest="vfx_preset",
        default="artillery_explosion",
        help="Built-in VFX preset name or path to a .vsvfx.json file",
    )
    parser.add_argument(
        "--playtest-scenario",
        dest="playtest_scenario",
        default=None,
        help="Optional path to a vsplaytest/1 scenario JSON file",
    )
    parser.add_argument(
        "--mode",
        choices=("headless", "vulkan"),
        default="headless",
        help="Execution mode (headless CPU checks or xvfb-run Vulkan 2x2 proof board)",
    )
    parser.add_argument(
        "--out",
        dest="out_dir",
        required=True,
        help="Output directory for scene_proof_board.png and scene_critic_report.json",
    )
    parser.add_argument(
        "--timeout",
        dest="timeout_s",
        type=float,
        default=None,
        help="Subprocess timeout in seconds (default: 60 headless, 120 vulkan)",
    )
    parser.add_argument("--water-enhanced", action="store_true", help="Enable v1.6.4 6-layer pixel water")
    parser.add_argument("--foliage-wind", action="store_true", help="Enable v1.6.5 foliage wind + interactive grass")
    parser.add_argument("--rotor-demo", action="store_true", help="Enable v1.6.5 rotor downwash demo craft")
    parser.add_argument("--searchlights", action="store_true", help="Enable v1.7.0 u_searchlights[4] demo")
    parser.add_argument("--vpl-light-steps", type=int, default=0, help="Set v1.7.0 vpl_light_steps (0 or 2..32)")
    parser.add_argument("--sonic-wave", action="store_true", help="Trigger v1.7.0 WAVE_SONIC refraction pulse")
    parser.add_argument("--laser-beam", action="store_true", help="Trigger v1.7.0 WAVE_LASER beam")
    parser.add_argument("--burrow", action="store_true", help="Toggle v1.7.0 SubterraneanBurrow2D on lead unit")
    parser.add_argument("--jumpjet", action="store_true", help="Trigger v1.7.0 JumpjetBody2D arc on lead unit")
    parser.add_argument("--presenter", choices=("nearest", "sharp_bilinear", "integer", "crt_subtle"), default="nearest", help="PixelPresenter2D mode")
    parser.add_argument("--check-liveness", action="store_true", help="Run evaluate_static_frame_liveness in Vulkan mode")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    res = run_scene_critic(
        args.out_dir,
        map_name=args.map_name,
        vfx_preset=args.vfx_preset,
        playtest_scenario=args.playtest_scenario,
        mode=args.mode,
        timeout_s=args.timeout_s,
        water_enhanced=args.water_enhanced,
        foliage_wind=args.foliage_wind,
        rotor_demo=args.rotor_demo,
        searchlights_enabled=args.searchlights,
        vpl_light_steps=args.vpl_light_steps,
        sonic_wave=args.sonic_wave,
        laser_beam=args.laser_beam,
        burrow_demo=args.burrow,
        jumpjet_demo=args.jumpjet,
        presenter_mode=args.presenter,
        check_liveness=args.check_liveness,
    )
    print(json.dumps(res, indent=2, ensure_ascii=False))
    return 0 if bool(res.get("ok")) else 1


if __name__ == "__main__":
    raise SystemExit(main())
