"""Category pipeline presets and quick-split part templates for VoxelStack Studio Pro."""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
import tempfile
import threading
from pathlib import Path
from typing import Any

from .types import PartRegion, part_region_from_dict

STUDIO_ROOT = Path(__file__).resolve().parent.parent
USER_PRESETS_PATH = STUDIO_ROOT / "user_presets.json"
PRESET_EXCLUDED_KEYS = frozenset(
    {
        "side_nose",
        "auto_align_fb",
        "view_offsets",
        "clean_bg",
        "clean_elevation_holes",
        "category",
        "base_category",
        "is_custom",
        "name",
        "label_ar",
        "label_en",
    }
)
_USER_PRESETS_LOCK = threading.Lock()

_BASE_PRESET: dict[str, Any] = {
    "category": "building",
    "slice_count": 36,
    "z_scale": 1.0,
    "side_nose": "left",
    "symmetry": False,
    "rounding": 0.08,
    "bevel": 0.12,
    "thin_protect_px": 3,
    "shell_hollow": False,
    "shell_thickness": 2,
    "cavity_enabled": False,
    "cavity_mode": "relief",
    "relief_depth_px": 4,
    "cavity_contrast": 0.22,
    "cavity_enclosure": 0.65,
    "normal_smooth_sigma": 1.3,
    "normal_convention": "opengl",
    "ao_strength": 0.45,
    "ao_radius": 2,
    "light_strength": 0.30,
    "light_azimuth": 315.0,
    "light_elevation": 52.0,
    "rim_strength": 0.12,
    "emissive_luma_min": 0.62,
    "emissive_sat_min": 0.38,
    "emissive_enabled": True,
    "team_enabled": True,
    "team_hue": 205.0,
    "team_hue_tol": 25.0,
    "team_sat_min": 0.40,
    "team_val_min": 0.25,
    "quantize_colors": 0,
    "atlas_layout": "auto_grid",
    "max_tex_size": 4096,
    "cell_padding": 1,
    "trim_empty_slices": True,
    "export_scale": 1.0,
    "target_footprint_px": 0,
    "target_footprint_auto_slices": True,
    "palette_lock_enabled": False,
    "palette_lock_id": "steel_command",
    "palette_lock_colors": [],
    "pivot_origin": "center",
    "under_cut_inpaint": True,
    "photo_hull_enabled": True,
    "photo_hull_strength": 0.45,
    "auto_align_fb": False,
}


FACTION_TEAM_PRESETS: dict[str, dict[str, Any]] = {
    "atc": {
        "label_ar": "ATC سماوي",
        "label_en": "ATC Cyan",
        "team_hue": 200.0,
        "team_hue_tol": 24.0,
        "team_sat_min": 0.38,
        "team_val_min": 0.25,
    },
    "vid": {
        "label_ar": "VID كهرماني",
        "label_en": "VID Amber",
        "team_hue": 28.0,
        "team_hue_tol": 22.0,
        "team_sat_min": 0.48,
        "team_val_min": 0.30,
    },
    "hfs": {
        "label_ar": "HFS ذهبي",
        "label_en": "HFS Gold",
        "team_hue": 44.0,
        "team_hue_tol": 22.0,
        "team_sat_min": 0.42,
        "team_val_min": 0.30,
    },
}


def _make_preset(category: str, **overrides: Any) -> dict[str, Any]:
    preset = copy.deepcopy(_BASE_PRESET)
    preset["category"] = category
    preset.update(overrides)
    return preset


PRESETS: dict[str, dict[str, Any]] = {
    "building": _make_preset(
        "building",
        slice_count=36,
        symmetry=False,
        rounding=0.06,
        bevel=0.12,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=2,
        relief_depth_px=4,
        normal_smooth_sigma=1.2,
        ao_strength=0.45,
        ao_radius=2,
        pivot_origin="center",
        photo_hull_enabled=True,
    ),
    "defense": _make_preset(
        "defense",
        slice_count=36,
        symmetry=False,
        rounding=0.08,
        bevel=0.08,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=2,
        relief_depth_px=4,
        normal_smooth_sigma=1.4,
        ao_strength=0.42,
        ao_radius=2,
        pivot_origin="center",
        photo_hull_enabled=True,
    ),
    "infantry": _make_preset(
        "infantry",
        slice_count=24,
        symmetry=True,
        rounding=0.55,
        bevel=0.22,
        thin_protect_px=4,
        shell_hollow=False,
        shell_thickness=1,
        relief_depth_px=2,
        normal_smooth_sigma=1.5,
        ao_strength=0.35,
        ao_radius=1,
        pivot_origin="bottom-center",
        photo_hull_enabled=False,
    ),
    "armor": _make_preset(
        "armor",
        slice_count=28,
        symmetry=True,
        rounding=0.22,
        bevel=0.20,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=2,
        relief_depth_px=3,
        normal_smooth_sigma=1.3,
        ao_strength=0.40,
        ao_radius=2,
        pivot_origin="center",
        photo_hull_enabled=False,
    ),
    "aircraft": _make_preset(
        "aircraft",
        slice_count=24,
        symmetry=True,
        rounding=0.52,
        bevel=0.28,
        thin_protect_px=4,
        shell_hollow=False,
        shell_thickness=1,
        relief_depth_px=2,
        normal_smooth_sigma=1.8,
        ao_strength=0.32,
        ao_radius=1,
        pivot_origin="center",
        photo_hull_enabled=False,
    ),
    "aircraft_heli": _make_preset(
        "aircraft_heli",
        slice_count=28,
        symmetry=True,
        rounding=0.50,
        bevel=0.24,
        thin_protect_px=5,
        shell_hollow=False,
        shell_thickness=1,
        relief_depth_px=2,
        normal_smooth_sigma=1.6,
        ao_strength=0.34,
        ao_radius=1,
        pivot_origin="center",
        photo_hull_enabled=False,
    ),
    "naval": _make_preset(
        "naval",
        slice_count=32,
        symmetry=True,
        rounding=0.28,
        bevel=0.18,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=2,
        relief_depth_px=4,
        normal_smooth_sigma=1.4,
        ao_strength=0.40,
        ao_radius=2,
        pivot_origin="center",
        photo_hull_enabled=True,
    ),
    "naval_sub": _make_preset(
        "naval_sub",
        slice_count=28,
        symmetry=True,
        rounding=0.75,
        bevel=0.32,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=2,
        relief_depth_px=3,
        normal_smooth_sigma=2.0,
        ao_strength=0.38,
        ao_radius=2,
        pivot_origin="center",
        photo_hull_enabled=False,
    ),
    "prop": _make_preset(
        "prop",
        slice_count=24,
        symmetry=False,
        rounding=0.25,
        bevel=0.16,
        thin_protect_px=3,
        shell_hollow=False,
        shell_thickness=1,
        relief_depth_px=3,
        normal_smooth_sigma=1.3,
        ao_strength=0.38,
        ao_radius=1,
        pivot_origin="bottom-center",
        photo_hull_enabled=False,
    ),
}


QUICK_SPLIT_TEMPLATES: dict[str, dict[str, Any]] = {
    "defense_turret": {
        "id": "defense_turret",
        "label": "Defense Turret + Barrel",
        "label_ar": "برج دفاع / دبابة",
        "parts": [
            {
                "id": "turret",
                "name": "Main Turret",
                "motion_type": "turret",
                "pivot": [0.5, 0.5],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.5,
                        "radius": 0.28,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.42,
                        "z1": 1.0,
                    },
                    {
                        "type": "box",
                        "cx": 0.5,
                        "cy": 0.75,
                        "radius": 0.1,
                        "x0": 0.42,
                        "x1": 0.58,
                        "y0": 0.50,
                        "y1": 1.0,
                        "z0": 0.48,
                        "z1": 0.85,
                    },
                ],
                "override_rounding": None,
                "override_hollow": None,
                "visible": True,
            }
        ],
    },
    "heli_rotors": {
        "id": "heli_rotors",
        "label": "Helicopter Main + Tail Rotors",
        "label_ar": "مراوح مروحية",
        "parts": [
            {
                "id": "main_rotor",
                "name": "Main Rotor",
                "motion_type": "rotor",
                "pivot": [0.5, 0.46],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.46,
                        "radius": 0.48,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.78,
                        "z1": 1.0,
                    }
                ],
                "override_rounding": 0.0,
                "override_hollow": False,
                "visible": True,
            },
            {
                "id": "tail_rotor",
                "name": "Tail Rotor",
                "motion_type": "rotor",
                "pivot": [0.5, 0.10],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.10,
                        "radius": 0.15,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.55,
                        "z1": 0.96,
                    }
                ],
                "override_rounding": 0.0,
                "override_hollow": False,
                "visible": True,
            },
        ],
    },
    "warship_guns": {
        "id": "warship_guns",
        "label": "Warship Turrets + Radar",
        "label_ar": "أبراج سفينة + رادار",
        "parts": [
            {
                "id": "front_turret",
                "name": "Front Turret",
                "motion_type": "turret",
                "pivot": [0.5, 0.74],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.74,
                        "radius": 0.16,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.42,
                        "z1": 0.82,
                    },
                    {
                        "type": "box",
                        "cx": 0.5,
                        "cy": 0.86,
                        "radius": 0.08,
                        "x0": 0.44,
                        "x1": 0.56,
                        "y0": 0.74,
                        "y1": 0.98,
                        "z0": 0.48,
                        "z1": 0.76,
                    },
                ],
                "override_rounding": None,
                "override_hollow": None,
                "visible": True,
            },
            {
                "id": "rear_turret",
                "name": "Rear Turret",
                "motion_type": "turret",
                "pivot": [0.5, 0.24],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.24,
                        "radius": 0.15,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.42,
                        "z1": 0.82,
                    },
                    {
                        "type": "box",
                        "cx": 0.5,
                        "cy": 0.13,
                        "radius": 0.08,
                        "x0": 0.44,
                        "x1": 0.56,
                        "y0": 0.02,
                        "y1": 0.24,
                        "z0": 0.48,
                        "z1": 0.76,
                    },
                ],
                "override_rounding": None,
                "override_hollow": None,
                "visible": True,
            },
            {
                "id": "radar_mast",
                "name": "Radar Array",
                "motion_type": "radar",
                "pivot": [0.5, 0.48],
                "shapes": [
                    {
                        "type": "cylinder",
                        "cx": 0.5,
                        "cy": 0.48,
                        "radius": 0.14,
                        "x0": 0.0,
                        "x1": 1.0,
                        "y0": 0.0,
                        "y1": 1.0,
                        "z0": 0.74,
                        "z1": 1.0,
                    }
                ],
                "override_rounding": 0.0,
                "override_hollow": False,
                "visible": True,
            },
        ],
    },
}


def _clean_preset_settings(settings: dict[str, Any] | None) -> dict[str, Any]:
    if not isinstance(settings, dict):
        return {}
    return {
        str(k): copy.deepcopy(v)
        for k, v in settings.items()
        if str(k) not in PRESET_EXCLUDED_KEYS
    }


def _normalize_store(raw: Any) -> dict[str, Any]:
    out: dict[str, Any] = {"default_preset_id": None, "presets": {}}
    if not isinstance(raw, dict):
        return out
    raw_presets = raw.get("presets")
    if isinstance(raw_presets, dict):
        for raw_pid, raw_entry in raw_presets.items():
            if not isinstance(raw_entry, dict):
                continue
            pid = str(raw_entry.get("id") or raw_pid or "").strip()
            if not pid or pid.lower() in PRESETS:
                continue
            name = str(raw_entry.get("name") or pid).strip() or pid
            bcat = str(raw_entry.get("base_category") or "building").strip().lower()
            if bcat not in PRESETS:
                bcat = "building"
            out["presets"][pid] = {
                "id": pid,
                "name": name,
                "base_category": bcat,
                "is_custom": True,
                "settings": _clean_preset_settings(raw_entry.get("settings")),
            }
    raw_def = raw.get("default_preset_id")
    if raw_def is not None:
        def_id = str(raw_def).strip()
        if def_id and (def_id in PRESETS or def_id in out["presets"]):
            out["default_preset_id"] = def_id
    return out


def _read_user_presets_store_unlocked() -> dict[str, Any]:
    if not USER_PRESETS_PATH.is_file():
        return {"default_preset_id": None, "presets": {}}
    try:
        with USER_PRESETS_PATH.open("r", encoding="utf-8") as f:
            data = json.load(f)
        return _normalize_store(data)
    except Exception:
        return {"default_preset_id": None, "presets": {}}


def load_user_presets_store() -> dict[str, Any]:
    """Load the normalized custom presets store from `user_presets.json`."""
    with _USER_PRESETS_LOCK:
        return _read_user_presets_store_unlocked()


def _save_user_presets_store_unlocked(store: dict[str, Any]) -> None:
    normalized = _normalize_store(store)
    USER_PRESETS_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        prefix=".user_presets_", suffix=".tmp", dir=str(USER_PRESETS_PATH.parent)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(normalized, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp_path, USER_PRESETS_PATH)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def _save_user_presets_store(store: dict[str, Any]) -> None:
    """Atomically write the custom presets store to `user_presets.json`."""
    with _USER_PRESETS_LOCK:
        _save_user_presets_store_unlocked(store)


def _flatten_custom_preset(pid: str, entry: dict[str, Any]) -> dict[str, Any]:
    bcat = str(entry.get("base_category") or "building").strip().lower()
    if bcat not in PRESETS:
        bcat = "building"
    name = str(entry.get("name") or pid).strip() or pid
    merged = copy.deepcopy(PRESETS[bcat])
    merged.update(_clean_preset_settings(entry.get("settings")))
    merged["category"] = pid
    merged["base_category"] = bcat
    merged["is_custom"] = True
    merged["name"] = name
    merged["label_ar"] = name
    merged["label_en"] = name
    return merged


def get_all_presets() -> dict[str, dict[str, Any]]:
    """Return built-in PRESETS merged with custom presets (built-in keys cannot be overwritten)."""
    all_presets: dict[str, dict[str, Any]] = copy.deepcopy(PRESETS)
    store = load_user_presets_store()
    for pid, entry in store["presets"].items():
        if pid.lower() in PRESETS:
            continue
        all_presets[pid] = _flatten_custom_preset(pid, entry)
    return all_presets


def save_user_preset(
    name: str,
    settings: dict[str, Any],
    base_category: str = "building",
    preset_id: str | None = None,
) -> dict[str, Any]:
    """Create or update a custom preset in `user_presets.json` atomically."""
    clean_name = str(name or "").strip()
    if not clean_name:
        raise ValueError("Preset name is required")

    bcat = str(base_category or "building").strip().lower()
    if bcat not in PRESETS:
        bcat = "building"

    clean_settings = _clean_preset_settings(settings)

    with _USER_PRESETS_LOCK:
        store = _read_user_presets_store_unlocked()
        if preset_id is not None and str(preset_id).strip():
            raw_pid = str(preset_id).strip()
            pid = re.sub(r"[^a-zA-Z0-9_\-]+", "_", raw_pid).strip("_").lower()
            if not pid:
                raise ValueError("Invalid preset_id")
            if pid in PRESETS:
                raise ValueError(f"Cannot overwrite built-in preset: {pid}")
        else:
            slug = re.sub(r"[^a-z0-9]+", "_", clean_name.lower()).strip("_")
            if not slug:
                slug = hashlib.sha1(clean_name.encode("utf-8")).hexdigest()[:8]
            base_pid = f"custom_{slug}"
            pid = base_pid
            if pid in PRESETS or pid in store["presets"]:
                idx = 2
                while f"{base_pid}_{idx}" in PRESETS or f"{base_pid}_{idx}" in store["presets"]:
                    idx += 1
                pid = f"{base_pid}_{idx}"

        entry = {
            "id": pid,
            "name": clean_name,
            "base_category": bcat,
            "is_custom": True,
            "settings": clean_settings,
        }
        store["presets"][pid] = entry
        _save_user_presets_store_unlocked(store)
        return _flatten_custom_preset(pid, entry)


def delete_user_preset(preset_id: str) -> bool:
    """Delete a custom preset (refusing built-in IDs) and clear default_preset_id if needed."""
    pid = str(preset_id or "").strip()
    if not pid:
        return False
    if pid.lower() in PRESETS:
        raise ValueError(f"Cannot delete built-in preset: {pid}")

    with _USER_PRESETS_LOCK:
        store = _read_user_presets_store_unlocked()
        if pid not in store["presets"]:
            return False
        del store["presets"][pid]
        if store.get("default_preset_id") == pid:
            store["default_preset_id"] = None
        _save_user_presets_store_unlocked(store)
        return True


def set_default_user_preset(preset_id: str | None) -> str | None:
    """Set or clear `default_preset_id` after validating it exists in `get_all_presets()`."""
    with _USER_PRESETS_LOCK:
        store = _read_user_presets_store_unlocked()
        if preset_id is None or not str(preset_id).strip():
            target: str | None = None
        else:
            target = str(preset_id).strip()
            if target in PRESETS:
                pass
            elif target.lower() in PRESETS:
                target = target.lower()
            elif target in store["presets"]:
                pass
            else:
                raise ValueError(f"Preset not found: {target}")
        store["default_preset_id"] = target
        _save_user_presets_store_unlocked(store)
        return target


def get_default_preset(category: str = "building", base_category: str | None = None) -> dict[str, Any]:
    """Return a deep copy of the complete pipeline_preset dict for a built-in or custom category."""
    raw_key = str(category or "building").strip()
    low_key = raw_key.lower()
    if low_key in PRESETS:
        return copy.deepcopy(PRESETS[low_key])

    store = load_user_presets_store()
    if raw_key in store["presets"]:
        return _flatten_custom_preset(raw_key, store["presets"][raw_key])
    if low_key in store["presets"]:
        return _flatten_custom_preset(low_key, store["presets"][low_key])

    bkey = str(base_category or "").strip().lower()
    if bkey in PRESETS:
        return copy.deepcopy(PRESETS[bkey])

    return copy.deepcopy(PRESETS["building"])


def get_quick_split_parts(template_name: str) -> list[PartRegion]:
    """Instantiate PartRegion objects for a named quick-split template."""
    tmpl = QUICK_SPLIT_TEMPLATES.get(template_name)
    if not tmpl:
        return []
    return [part_region_from_dict(p) for p in tmpl["parts"]]
