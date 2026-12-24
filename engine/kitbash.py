"""Persistent atomic JSON library for reusable Kitbash composite parts."""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
import tempfile
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from .types import (
    LayerSpec,
    RecoilSpec,
    SocketSpec,
    layer_spec_from_dict,
    layer_spec_to_dict,
    recoil_spec_from_dict,
    recoil_spec_to_dict,
    socket_spec_from_dict,
    socket_spec_to_dict,
)

STUDIO_ROOT = Path(__file__).resolve().parent.parent
KITBASH_LIBRARY_PATH = STUDIO_ROOT / "kitbash_library.json"
_KITBASH_LOCK = threading.Lock()


def _normalize_kitbash_entry(raw: Any) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    item_id = str(raw.get("id") or "").strip()
    if not item_id:
        return None
    name = str(raw.get("name") or item_id).strip() or item_id
    created_at = str(raw.get("created_at") or "").strip() or datetime.now(timezone.utc).isoformat(
        timespec="seconds"
    )
    layer = layer_spec_to_dict(layer_spec_from_dict(raw.get("layer")))
    raw_sockets = raw.get("sockets")
    sockets: list[dict[str, Any]] = []
    if isinstance(raw_sockets, list):
        for s in raw_sockets:
            if isinstance(s, (dict, SocketSpec)):
                sockets.append(socket_spec_to_dict(socket_spec_from_dict(s)))
    raw_recoil = raw.get("recoil")
    recoil = (
        recoil_spec_to_dict(recoil_spec_from_dict(raw_recoil))
        if isinstance(raw_recoil, (dict, RecoilSpec))
        else None
    )
    return {
        "id": item_id,
        "name": name,
        "created_at": created_at,
        "layer": layer,
        "sockets": sockets,
        "recoil": recoil,
    }


def _normalize_store(raw: Any) -> dict[str, Any]:
    items: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    if isinstance(raw, dict) and isinstance(raw.get("items"), list):
        for entry in raw["items"]:
            norm = _normalize_kitbash_entry(entry)
            if norm is not None and norm["id"] not in seen_ids:
                seen_ids.add(norm["id"])
                items.append(norm)
    return {"items": items}


def _read_store_unlocked() -> dict[str, Any]:
    if not KITBASH_LIBRARY_PATH.is_file():
        return {"items": []}
    try:
        with KITBASH_LIBRARY_PATH.open("r", encoding="utf-8") as f:
            data = json.load(f)
        return _normalize_store(data)
    except Exception:
        return {"items": []}


def _write_store_unlocked(store: dict[str, Any]) -> None:
    normalized = _normalize_store(store)
    KITBASH_LIBRARY_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        prefix=".kitbash_library_",
        suffix=".tmp",
        dir=str(KITBASH_LIBRARY_PATH.parent),
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(normalized, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp_path, KITBASH_LIBRARY_PATH)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def list_kitbash_items() -> list[dict[str, Any]]:
    """Return all saved Kitbash items from `kitbash_library.json`."""
    with _KITBASH_LOCK:
        return copy.deepcopy(_read_store_unlocked()["items"])


def save_kitbash_item(
    name: str,
    layer: dict[str, Any] | LayerSpec,
    sockets: list[dict[str, Any] | SocketSpec] | None = None,
    recoil: dict[str, Any] | RecoilSpec | None = None,
    item_id: str | None = None,
) -> dict[str, Any]:
    """Create or update a Kitbash part (`layer + sockets + recoil`) atomically."""
    clean_name = str(name or "").strip()
    if not clean_name:
        raise ValueError("Kitbash item name is required")

    norm_layer = layer_spec_to_dict(layer_spec_from_dict(layer))
    norm_sockets: list[dict[str, Any]] = []
    for raw_s in sockets or []:
        if isinstance(raw_s, (dict, SocketSpec)):
            norm_sockets.append(socket_spec_to_dict(socket_spec_from_dict(raw_s)))

    norm_recoil = (
        recoil_spec_to_dict(recoil_spec_from_dict(recoil))
        if isinstance(recoil, (dict, RecoilSpec))
        else None
    )

    with _KITBASH_LOCK:
        store = _read_store_unlocked()
        items = store["items"]
        existing_ids = {it["id"] for it in items}

        if item_id is not None and str(item_id).strip():
            clean_id = re.sub(r"[^a-zA-Z0-9_\-]+", "_", str(item_id).strip()).strip("_").lower()
            if not clean_id:
                raise ValueError("Invalid item_id")
        else:
            slug = re.sub(r"[^a-z0-9]+", "_", clean_name.lower()).strip("_")
            if not slug:
                slug = hashlib.sha1(clean_name.encode("utf-8")).hexdigest()[:8]
            base_id = f"kb_{slug}"
            clean_id = base_id
            if clean_id in existing_ids:
                idx = 2
                while f"{base_id}_{idx}" in existing_ids:
                    idx += 1
                clean_id = f"{base_id}_{idx}"

        now_iso = datetime.now(timezone.utc).isoformat(timespec="seconds")
        existing_idx = next((i for i, it in enumerate(items) if it["id"] == clean_id), None)
        created_at = items[existing_idx]["created_at"] if existing_idx is not None else now_iso

        entry = {
            "id": clean_id,
            "name": clean_name,
            "created_at": created_at,
            "layer": norm_layer,
            "sockets": norm_sockets,
            "recoil": norm_recoil,
        }
        if existing_idx is not None:
            items[existing_idx] = entry
        else:
            items.append(entry)

        _write_store_unlocked(store)
        return copy.deepcopy(entry)


def delete_kitbash_item(item_id: str) -> bool:
    """Delete a Kitbash item by ID from `kitbash_library.json`."""
    clean_id = str(item_id or "").strip()
    if not clean_id:
        return False

    with _KITBASH_LOCK:
        store = _read_store_unlocked()
        items = store["items"]
        new_items = [it for it in items if it["id"] != clean_id]
        if len(new_items) == len(items):
            return False
        store["items"] = new_items
        _write_store_unlocked(store)
        return True


# ==================== v1.4.3 DETERMINISTIC vscsg/1 KITBASH MACRO EXPANSION ====================

KITBASH_MACRO_TYPES = frozenset(
    {
        "kitbash_treads",
        "kitbash_turret_octa",
        "kitbash_rotor_blades",
        "kitbash_biped_rig",
        "kitbash_radar_dish",
        "kitbash_factory_bay",
    }
)


def expand_kitbash_op(op: dict[str, Any]) -> list[dict[str, Any]]:
    """Expand a single high-level `kitbash_*` macro op into deterministic `vscsg/1` primitives.

    Non-macro ops are returned untouched as `[copy.deepcopy(op)]`.
    """
    if not isinstance(op, dict):
        return []
    otype = str(op.get("type", "")).strip().lower()
    if otype not in KITBASH_MACRO_TYPES:
        return [copy.deepcopy(op)]

    if otype == "kitbash_treads":
        x_off = float(op.get("x_offset", 6.0))
        width = max(2.0, float(op.get("width", 7.0)))
        length = max(6.0, float(op.get("length", 32.0)))
        height = max(3.0, float(op.get("height", 6.0)))
        z0 = float(op.get("z0", 0.0))
        y_center = float(op.get("y_center", 0.0))
        y0 = y_center - length * 0.5
        y1 = y_center + length * 0.5
        col = str(op.get("color", "#30363e"))
        trim = str(op.get("trim_color", "#6e7682"))
        armor = str(op.get("armor_color", "#9aa4b0"))
        mat_id = int(op.get("material_id", 5))  # 5 = Rubber / Treads!
        mir = bool(op.get("mirror_x", True))
        return [
            # Lower ground-contact rubber tread belt (material_id=5 for animated tread lugs!)
            {
                "type": "chamfer_box",
                "min": [x_off, y0 + 1.0, z0],
                "max": [x_off + width, y1 - 1.0, z0 + height],
                "chamfer_xy": 1.0,
                "chamfer_z_bottom": 1.0,
                "mirror_x": mir,
                "color": col,
                "material_id": mat_id,
                "tag": "treads",
            },
            # Front & rear steel drive sprockets
            {
                "type": "box",
                "min": [x_off + 1.0, y1 - 2.0, z0 + 1.0],
                "max": [x_off + width - 1.0, y1 + 0.5, z0 + height - 1.0],
                "mirror_x": mir,
                "color": trim,
                "material_id": 2,
                "tag": "sprocket",
            },
            {
                "type": "box",
                "min": [x_off + 1.0, y0 - 0.5, z0 + 1.0],
                "max": [x_off + width - 1.0, y0 + 2.0, z0 + height - 1.0],
                "mirror_x": mir,
                "color": trim,
                "material_id": 2,
                "tag": "sprocket",
            },
            # Armored mudguard sponson cap above treads
            {
                "type": "chamfer_box",
                "min": [x_off - 0.5, y0 + 1.5, z0 + height - 1.0],
                "max": [x_off + width + 0.5, y1 - 1.5, z0 + height + 2.5],
                "chamfer_xy": 1.0,
                "chamfer_z": 1.0,
                "mirror_x": mir,
                "color": armor,
                "material_id": 1,
                "team": float(op.get("team", 0.0)),
                "tag": "sponson",
            },
        ]

    if otype == "kitbash_turret_octa":
        w = max(6.0, float(op.get("width", 14.0)))
        d = max(6.0, float(op.get("depth", 18.0)))
        h = max(4.0, float(op.get("height", 8.0)))
        z0 = float(op.get("z0", 0.0))
        y_off = float(op.get("y_offset", 0.0))
        col = str(op.get("color", "#aeb6be"))
        acc = str(op.get("accent_color", "#56606c"))
        team = float(op.get("team", 0.0))
        mat_id = int(op.get("material_id", 1))
        hw = w * 0.5
        hd = d * 0.5
        return [
            {
                "type": "chamfer_box",
                "min": [-hw, y_off - hd, z0],
                "max": [hw, y_off + hd, z0 + h * 0.68],
                "chamfer_xy": max(1.5, min(hw, hd) * 0.35),
                "chamfer_z": 1.0,
                "color": col,
                "material_id": mat_id,
                "team": team,
                "tag": "turret_body",
            },
            {
                "type": "chamfer_box",
                "min": [-hw * 0.72, y_off - hd * 0.70, z0 + h * 0.60],
                "max": [hw * 0.72, y_off + hd * 0.58, z0 + h],
                "chamfer_xy": 1.5,
                "chamfer_z": 1.0,
                "color": col,
                "material_id": mat_id,
                "tag": "turret_crown",
            },
            # Commander cupola & rear ammo bustle
            {
                "type": "cylinder",
                "center": [-hw * 0.28, y_off - hd * 0.15, z0 + h],
                "radius": max(1.5, hw * 0.25),
                "height": max(1.5, h * 0.25),
                "color": acc,
                "material_id": 2,
                "tag": "cupola",
            },
            {
                "type": "box",
                "min": [-hw * 0.65, y_off - hd - 2.0, z0 + 1.0],
                "max": [hw * 0.65, y_off - hd + 1.5, z0 + h * 0.62],
                "color": acc,
                "material_id": 2,
                "tag": "bustle",
            },
        ]

    if otype == "kitbash_rotor_blades":
        r = max(6.0, float(op.get("radius", 15.0)))
        hub_r = max(1.5, float(op.get("hub_radius", 2.5)))
        bw = max(1.0, float(op.get("blade_width", 2.0)))
        z0 = float(op.get("z0", 0.0))
        blades = int(op.get("blades", 4))
        col = str(op.get("color", "#2c323a"))
        tip = str(op.get("tip_color", "#ebbc2d"))
        mat_id = int(op.get("material_id", 12))
        hbw = bw * 0.5
        out_ops: list[dict[str, Any]] = [
            {
                "type": "cylinder",
                "center": [0.0, 0.0, z0],
                "radius": hub_r,
                "height": 3.0,
                "color": "#444c56",
                "material_id": mat_id,
                "tag": "rotor_hub",
            },
            {
                "type": "box",
                "min": [-r, -hbw, z0 + 1.0],
                "max": [r, hbw, z0 + 2.0],
                "color": col,
                "material_id": mat_id,
                "tag": "rotor_blade",
            },
            {
                "type": "box",
                "min": [-r, -hbw, z0 + 1.0],
                "max": [-r + 2.0, hbw, z0 + 2.0],
                "color": tip,
                "material_id": 14,
                "tag": "rotor_tip",
            },
            {
                "type": "box",
                "min": [r - 2.0, -hbw, z0 + 1.0],
                "max": [r, hbw, z0 + 2.0],
                "color": tip,
                "material_id": 14,
                "tag": "rotor_tip",
            },
        ]
        if blades >= 4:
            out_ops.append(
                {
                    "type": "box",
                    "min": [-hbw, -r, z0 + 1.0],
                    "max": [hbw, r, z0 + 2.0],
                    "color": col,
                    "material_id": mat_id,
                    "tag": "rotor_blade",
                }
            )
            out_ops.append(
                {
                    "type": "box",
                    "min": [-hbw, r - 2.0, z0 + 1.0],
                    "max": [hbw, r, z0 + 2.0],
                    "color": tip,
                    "material_id": 14,
                    "tag": "rotor_tip",
                }
            )
        return out_ops

    if otype == "kitbash_biped_rig":
        hip_z = max(6.0, float(op.get("hip_z", 10.0)))
        leg_x = max(2.0, float(op.get("leg_x", 4.0)))
        leg_w = max(2.0, float(op.get("leg_w", 3.0)))
        foot_len = max(3.0, float(op.get("foot_len", 6.0)))
        col = str(op.get("color", "#7e8c9a"))
        pelvis_col = str(op.get("pelvis_color", "#566270"))
        boot_col = str(op.get("boot_color", "#303640"))
        team = float(op.get("team", 0.35))
        hlw = leg_w * 0.5
        return [
            {
                "type": "chamfer_box",
                "min": [-(leg_x + 1.0), -3.5, hip_z - 1.5],
                "max": [leg_x + 1.0, 3.5, hip_z + 2.5],
                "chamfer_xy": 1.0,
                "chamfer_z": 1.0,
                "color": pelvis_col,
                "material_id": 1,
                "tag": "pelvis",
            },
            {
                "type": "box",
                "min": [leg_x - hlw, -hlw, 2.0],
                "max": [leg_x + hlw, hlw, hip_z + 0.5],
                "mirror_x": True,
                "bone": "leg",
                "bone_pivot": [leg_x, 0.0, hip_z],
                "color": col,
                "material_id": 1,
                "team": team,
                "tag": "leg_limb",
            },
            {
                "type": "chamfer_box",
                "min": [leg_x - hlw - 0.5, -foot_len * 0.4, 0.0],
                "max": [leg_x + hlw + 0.5, foot_len * 0.6, 2.5],
                "chamfer_xy": 1.0,
                "mirror_x": True,
                "bone": "leg",
                "bone_pivot": [leg_x, 0.0, hip_z],
                "color": boot_col,
                "material_id": 5,
                "tag": "boot",
            },
        ]

    if otype == "kitbash_radar_dish":
        cx, cy, cz = op.get("center", [0.0, 0.0, 0.0])
        cx, cy, cz = float(cx), float(cy), float(cz)
        r = max(3.0, float(op.get("radius", 6.0)))
        mast_h = max(3.0, float(op.get("mast_h", 7.0)))
        col = str(op.get("color", "#ced6e0"))
        acc = str(op.get("accent_color", "#48525e"))
        dish_z = cz + mast_h
        return [
            {
                "type": "cylinder",
                "center": [cx, cy, cz],
                "radius": 1.4,
                "height": mast_h + 1.0,
                "color": acc,
                "material_id": 2,
                "tag": "radar_mast",
            },
            {
                "type": "chamfer_box",
                "min": [cx - r, cy - 1.5, dish_z - r * 0.45],
                "max": [cx + r, cy + 1.0, dish_z + r * 0.55],
                "chamfer_xy": 1.0,
                "chamfer_z": 1.5,
                "color": col,
                "material_id": 1,
                "tag": "radar_dish",
            },
            {
                "type": "tube",
                "p0": [cx, cy + 0.5, dish_z],
                "p1": [cx, cy + max(2.5, r * 0.65), dish_z + 1.0],
                "radius": 0.9,
                "color": acc,
                "material_id": 3,
                "tag": "radar_horn",
            },
        ]

    if otype == "kitbash_factory_bay":
        mn = op.get("min", [-24.0, -20.0, 0.0])
        mx = op.get("max", [24.0, 20.0, 28.0])
        x0, y0, z0 = float(mn[0]), float(mn[1]), float(mn[2])
        x1, y1, z1 = float(mx[0]), float(mx[1]), float(mx[2])
        w = max(12.0, x1 - x0)
        h = max(10.0, z1 - z0)
        cx = 0.5 * (x0 + x1)
        bay_w = min(w * 0.55, max(6.0, float(op.get("bay_width", w * 0.42))))
        bay_h = min(h * 0.65, max(6.0, float(op.get("bay_height", h * 0.52))))
        wall_col = str(op.get("wall_color", "#848c98"))
        trim_col = str(op.get("trim_color", "#4c5460"))
        haz_col = str(op.get("hazard_color", "#e8ba24"))
        team = float(op.get("team", 0.0))
        return [
            # Fortified steel plinth
            {
                "type": "box",
                "min": [x0 - 2.0, y0 - 2.0, z0],
                "max": [x1 + 2.0, y1 + 2.0, z0 + min(4.0, h * 0.2)],
                "color": trim_col,
                "material_id": 2,
                "tag": "plinth",
            },
            # Main armored factory volume
            {
                "type": "chamfer_box",
                "min": [x0, y0, z0 + min(3.0, h * 0.15)],
                "max": [x1, y1, z1],
                "chamfer_xy": 2.0,
                "chamfer_z": 1.5,
                "color": wall_col,
                "material_id": 6,
                "team": team,
                "tag": "factory_core",
            },
            # Recessed front (+Y) bay cutout
            {
                "type": "box",
                "mode": "subtract",
                "min": [cx - bay_w * 0.5, y1 - 4.0, z0 + 2.0],
                "max": [cx + bay_w * 0.5, y1 + 1.0, z0 + 2.0 + bay_h],
            },
            # Hazard lintel over intake bay
            {
                "type": "box",
                "min": [cx - bay_w * 0.5 - 1.0, y1 - 1.5, z0 + 2.0 + bay_h],
                "max": [cx + bay_w * 0.5 + 1.0, y1 + 1.5, z0 + 4.5 + bay_h],
                "color": haz_col,
                "material_id": 14,
                "tag": "hazard_lintel",
            },
        ]

    return [copy.deepcopy(op)]


def expand_kitbash_macros(spec: dict[str, Any]) -> dict[str, Any]:
    """Return a deep-copied `vscsg/1` spec with all `kitbash_*` macro ops deterministically expanded."""
    if not isinstance(spec, dict):
        return spec
    out = copy.deepcopy(spec)
    parts = out.get("parts")
    if not isinstance(parts, list):
        return out
    for p in parts:
        if not isinstance(p, dict):
            continue
        raw_ops = p.get("ops")
        if not isinstance(raw_ops, list):
            continue
        expanded: list[dict[str, Any]] = []
        for op in raw_ops:
            expanded.extend(expand_kitbash_op(op))
        p["ops"] = expanded
    return out
