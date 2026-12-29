"""Two-Layer .ssproj v2 schema, serialization, and canonical 1.0x mask PNG helpers."""

from __future__ import annotations

import base64
import copy
import io
import json
import os
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

from .image_safety import open_image_safe
from .materials import MATERIAL_PREVIEW_COLORS
from .slice_patch import normalize_slice_patches
from .types import (
    LayerSpec,
    PartRegion,
    RecoilSpec,
    SocketSpec,
    layer_spec_from_dict,
    layer_spec_to_dict,
    part_region_from_dict,
    part_region_to_dict,
    recoil_spec_from_dict,
    recoil_spec_to_dict,
    socket_spec_from_dict,
    socket_spec_to_dict,
)

SCHEMA_VERSION = 2
VIEW_KEYS = ("top", "side", "front", "back")


def default_preflight_overrides() -> dict[str, Any]:
    return {
        "clean_bg": False,
        "clean_elevation_holes": True,
        "side_nose": "left",
        "view_offsets": [[0, 0], [0, 0], [0, 0], [0, 0]],
    }


def default_asset_overrides() -> dict[str, Any]:
    return {
        "preflight": default_preflight_overrides(),
        "parts": [],
        "layers": [],
        "sockets": [],
        "recoil_by_part": {},
        "slice_patches": None,
        "masks_b64": {
            "cavity": {},
            "emissive": {},
            "team": {},
            "material": {},
        },
    }


def _normalize_view_offsets(raw: Any) -> list[list[int]]:
    out = [[0, 0], [0, 0], [0, 0], [0, 0]]
    if isinstance(raw, (list, tuple)):
        for idx in range(min(4, len(raw))):
            item = raw[idx]
            if isinstance(item, (list, tuple)) and len(item) >= 2:
                out[idx] = [int(item[0]), int(item[1])]
    return out


def normalize_asset_overrides(raw: dict[str, Any] | None) -> dict[str, Any]:
    base = default_asset_overrides()
    if not isinstance(raw, dict):
        return base

    pf = raw.get("preflight")
    if isinstance(pf, dict):
        base["preflight"]["clean_bg"] = bool(pf.get("clean_bg", base["preflight"]["clean_bg"]))
        base["preflight"]["clean_elevation_holes"] = bool(
            pf.get("clean_elevation_holes", base["preflight"]["clean_elevation_holes"])
        )
        side_nose = str(pf.get("side_nose", base["preflight"]["side_nose"])).lower()
        base["preflight"]["side_nose"] = "right" if side_nose == "right" else "left"
        base["preflight"]["view_offsets"] = _normalize_view_offsets(pf.get("view_offsets"))
        if "auto_align_fb" in pf:
            base["preflight"]["auto_align_fb"] = bool(pf.get("auto_align_fb"))

    parts = raw.get("parts")
    if isinstance(parts, list):
        norm_parts: list[dict[str, Any]] = []
        for item in parts:
            if isinstance(item, (dict, PartRegion)):
                norm_parts.append(part_region_to_dict(part_region_from_dict(item)))
        base["parts"] = norm_parts

    layers = raw.get("layers")
    if isinstance(layers, list):
        norm_layers: list[dict[str, Any]] = []
        for item in layers:
            if isinstance(item, (dict, LayerSpec)):
                norm_layers.append(layer_spec_to_dict(layer_spec_from_dict(item)))
        base["layers"] = norm_layers

    sockets = raw.get("sockets")
    if isinstance(sockets, list):
        norm_sockets: list[dict[str, Any]] = []
        seen_socket_ids: set[str] = set()
        for item in sockets:
            if isinstance(item, (dict, SocketSpec)):
                sd = socket_spec_to_dict(socket_spec_from_dict(item))
                sid = sd["id"]
                if sid in seen_socket_ids:
                    idx = 2
                    while f"{sid}_{idx}" in seen_socket_ids:
                        idx += 1
                    sid = f"{sid}_{idx}"
                    sd["id"] = sid
                seen_socket_ids.add(sid)
                norm_sockets.append(sd)
        base["sockets"] = norm_sockets

    recoil_by_part = raw.get("recoil_by_part")
    if isinstance(recoil_by_part, dict):
        norm_recoil: dict[str, dict[str, Any]] = {}
        for k, v in recoil_by_part.items():
            pid = str(k or "").strip()
            if not pid:
                continue
            if isinstance(v, (dict, RecoilSpec)):
                norm_recoil[pid] = recoil_spec_to_dict(recoil_spec_from_dict(v))
        base["recoil_by_part"] = norm_recoil

    base["slice_patches"] = normalize_slice_patches(raw.get("slice_patches"))

    masks_b64 = raw.get("masks_b64")
    if isinstance(masks_b64, dict):
        for kind in ("cavity", "emissive", "team", "material"):
            sub = masks_b64.get(kind)
            if isinstance(sub, dict):
                base["masks_b64"][kind] = {
                    str(k).lower(): v
                    for k, v in sub.items()
                    if str(k).lower() in VIEW_KEYS
                    and v is not None
                    and not (isinstance(v, str) and not v.strip())
                }

    return base


def normalize_project(project_dict: dict[str, Any]) -> dict[str, Any]:
    """Return a clean deep-copied Two-Layer .ssproj v2 dictionary."""
    if not isinstance(project_dict, dict):
        raise ValueError("project_dict must be a dictionary")

    pipeline_preset = project_dict.get("pipeline_preset")
    if not isinstance(pipeline_preset, dict):
        pipeline_preset = {}

    return {
        "version": SCHEMA_VERSION,
        "asset_id": str(project_dict.get("asset_id", "")),
        "source_path": str(project_dict.get("source_path", "")),
        "pipeline_preset": copy.deepcopy(pipeline_preset),
        "asset_overrides": normalize_asset_overrides(project_dict.get("asset_overrides")),
    }


def save_project(path: str | os.PathLike[str], project_dict: dict[str, Any]) -> str:
    """Validate/normalize and atomically save a Two-Layer .ssproj v2 JSON file."""
    target = Path(path)
    target.parent.mkdir(parents=True, exist_ok=True)
    normalized = normalize_project(project_dict)

    fd, tmp_path = tempfile.mkstemp(prefix=".ssproj_", suffix=".tmp", dir=str(target.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(normalized, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp_path, target)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise

    return str(target)


def load_project(path: str | os.PathLike[str]) -> dict[str, Any]:
    """Load and normalize a Two-Layer .ssproj v2 JSON file."""
    target = Path(path)
    with target.open("r", encoding="utf-8") as f:
        data = json.load(f)
    return normalize_project(data)


def merge_preset_with_overrides(
    base_preset: dict[str, Any] | None,
    project_dict: dict[str, Any] | None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Combine a shared pipeline_preset with per-asset overrides without cross-asset bleed.

    Layer 1 (`base_preset`) controls style/geometry/shading/export settings.
    Layer 2 (`project_dict['asset_overrides']`) strictly supplies asset-specific
    Pre-Flight parameters, 3D PartRegions, and canonical 1.0x brush masks.
    """
    if isinstance(base_preset, dict) and base_preset:
        eff_preset = copy.deepcopy(base_preset)
    elif isinstance(project_dict, dict) and isinstance(project_dict.get("pipeline_preset"), dict):
        eff_preset = copy.deepcopy(project_dict["pipeline_preset"])
    else:
        eff_preset = {}

    if isinstance(project_dict, dict):
        overrides = normalize_asset_overrides(project_dict.get("asset_overrides"))
        # Preserve asset-specific side_nose in effective preset if set in preflight overrides
        if "side_nose" in overrides["preflight"]:
            eff_preset["side_nose"] = overrides["preflight"]["side_nose"]
    else:
        overrides = default_asset_overrides()
        if "side_nose" in eff_preset:
            overrides["preflight"]["side_nose"] = str(eff_preset["side_nose"])

    return eff_preset, overrides


def encode_mask_to_b64(mask: np.ndarray, kind: str = "cavity", with_data_url: bool = True) -> str:
    """Encode a canonical 2D int8 mask into the standardized RGBA PNG base64 string."""
    arr = np.asarray(mask)
    if arr.ndim != 2:
        raise ValueError(f"Expected 2D mask array, got shape {arr.shape}")
    h, w = arr.shape
    rgba = np.zeros((h, w, 4), dtype=np.uint8)
    k = str(kind).lower()

    if k == "cavity":
        # 1=relief (Blue), 2=through (Red), -1=lock_solid (Green)
        rgba[arr == 1] = (40, 140, 255, 190)
        rgba[arr == 2] = (255, 55, 55, 190)
        rgba[arr == -1] = (40, 220, 80, 190)
    elif k == "emissive":
        # +1=force emissive (Yellow/Amber), -1=erase emissive (Cyan/Blue)
        rgba[arr > 0] = (255, 220, 40, 204)
        rgba[arr < 0] = (40, 180, 255, 204)
    elif k == "team":
        # +1=force team (Magenta/Pink), -1=erase team (Cyan)
        rgba[arr > 0] = (235, 60, 220, 204)
        rgba[arr < 0] = (40, 220, 220, 204)
    elif k == "material":
        # 1..16 -> Material ID 0..15 encoded via MATERIAL_PREVIEW_COLORS
        for mid in range(16):
            hx = MATERIAL_PREVIEW_COLORS[mid].lstrip("#")
            rgb = (int(hx[0:2], 16), int(hx[2:4], 16), int(hx[4:6], 16), 210)
            rgba[arr == (mid + 1)] = rgb
    else:
        raise ValueError(f"Unknown mask kind: {kind!r}")

    img = Image.fromarray(rgba, mode="RGBA")
    buf = io.BytesIO()
    img.save(buf, format="PNG", optimize=True)
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    return f"data:image/png;base64,{b64}" if with_data_url else b64


def _resample_int8_nearest(arr: np.ndarray, target_h: int, target_w: int) -> np.ndarray:
    src = np.asarray(arr, dtype=np.int8)
    sh, sw = src.shape
    if sh == target_h and sw == target_w:
        return src.copy()
    yi = np.clip((np.arange(target_h, dtype=np.float32) + 0.5) * (sh / max(1, target_h)), 0, sh - 1).astype(np.int32)
    xi = np.clip((np.arange(target_w, dtype=np.float32) + 0.5) * (sw / max(1, target_w)), 0, sw - 1).astype(np.int32)
    return src[np.ix_(yi, xi)].astype(np.int8)


def decode_mask_from_b64(
    mask_data: str | bytes | np.ndarray | Image.Image | None,
    kind: str = "cavity",
    target_h: int | None = None,
    target_w: int | None = None,
) -> np.ndarray | None:
    """Decode a standardized RGBA PNG base64 string (or raw array) into an int8 mask.

    Always resamples canonical 1.0x masks via NEAREST when working resolution differs
    (e.g., 0.5x Draft mode) so canonical brush precision is never lost.
    """
    if mask_data is None:
        return None

    if isinstance(mask_data, np.ndarray):
        if mask_data.ndim == 2:
            if target_h is not None and target_w is not None:
                return _resample_int8_nearest(mask_data, target_h, target_w)
            return mask_data.astype(np.int8, copy=True)
        if mask_data.ndim == 3 and mask_data.shape[2] == 4:
            img = Image.fromarray(mask_data.astype(np.uint8), mode="RGBA")
        else:
            raise ValueError(f"Unsupported mask ndarray shape: {mask_data.shape}")
    elif isinstance(mask_data, Image.Image):
        img = mask_data.convert("RGBA")
    elif isinstance(mask_data, (str, bytes)):
        if isinstance(mask_data, str):
            s = mask_data.strip()
            if not s:
                return None
            if "," in s and s.lower().startswith("data:"):
                s = s.split(",", 1)[1]
            raw = base64.b64decode(s)
        else:
            if not mask_data:
                return None
            raw = mask_data
        with open_image_safe(io.BytesIO(raw)) as opened:
            img = opened.convert("RGBA")
    else:
        raise TypeError(f"Unsupported mask_data type: {type(mask_data)!r}")

    if target_h is not None and target_w is not None and (img.height != target_h or img.width != target_w):
        img = img.resize((int(target_w), int(target_h)), Image.Resampling.NEAREST)

    rgba = np.asarray(img, dtype=np.uint8)
    r = rgba[..., 0]
    g = rgba[..., 1]
    b = rgba[..., 2]
    a = rgba[..., 3]
    opaque = a >= 32

    out = np.zeros((rgba.shape[0], rgba.shape[1]), dtype=np.int8)
    k = str(kind).lower()
    if k == "cavity":
        # Relief (Blue: R<100, B>150), Through (Red: R>150, B<100), LockSolid (Green: G>150, R<100, B<=120)
        out[opaque & (r < 100) & (b > 150)] = 1
        out[opaque & (r > 150) & (b < 100)] = 2
        out[opaque & (g > 150) & (r < 100) & (b <= 120)] = -1
    elif k == "emissive":
        # Add (Yellow/Amber: R>150, G>150), Erase (Cyan/Blue: B>150, R<100)
        out[opaque & (r > 150) & (g > 150)] = 1
        out[opaque & (b > 150) & (r < 100)] = -1
    elif k == "team":
        # Add (Magenta/Pink: R>150, B>150), Erase (Cyan: G>150, B>150, R<100)
        out[opaque & (r > 150) & (b > 150)] = 1
        out[opaque & (g > 150) & (b > 150) & (r < 100)] = -1
    elif k == "material":
        # Decode opaque pixels to nearest MATERIAL_PREVIEW_COLORS index + 1 (1..16)
        if np.any(opaque):
            pal = np.array(
                [[int(hx[1:3], 16), int(hx[3:5], 16), int(hx[5:7], 16)] for hx in MATERIAL_PREVIEW_COLORS],
                dtype=np.int32,
            )  # (16, 3)
            pts = rgba[opaque, :3].astype(np.int32)
            diff = pts[:, None, :] - pal[None, :, :]
            d2 = np.sum(diff * diff, axis=2)
            nearest = np.argmin(d2, axis=1).astype(np.int8) + np.int8(1)
            out[opaque] = nearest
    else:
        raise ValueError(f"Unknown mask kind: {kind!r}")

    return out


def encode_mask_dict_to_b64(masks: dict[str, np.ndarray] | None, kind: str = "cavity") -> dict[str, str]:
    """Encode a per-view dict of int8 masks to PNG base64 data URLs."""
    out: dict[str, str] = {}
    if not isinstance(masks, dict):
        return out
    for key, arr in masks.items():
        k = str(key).lower()
        if k in VIEW_KEYS and arr is not None:
            out[k] = encode_mask_to_b64(arr, kind=kind, with_data_url=True)
    return out


def decode_mask_dict(
    mask_map: dict[str, Any] | None,
    kind: str,
    view_shapes: dict[str, tuple[int, int]],
) -> dict[str, np.ndarray]:
    """Decode a per-view mask map to working-resolution int8 arrays."""
    out: dict[str, np.ndarray] = {}
    if not isinstance(mask_map, dict):
        return out
    for key, val in mask_map.items():
        k = str(key).lower()
        if k not in view_shapes or val is None or (isinstance(val, str) and not val.strip()):
            continue
        th, tw = view_shapes[k]
        decoded = decode_mask_from_b64(val, kind=kind, target_h=th, target_w=tw)
        if decoded is not None and np.any(decoded != 0):
            out[k] = decoded
    return out
