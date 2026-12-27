"""Oklab Palette Lock, K-Means++ palette extraction, built-in RTS palettes, and atomic user palette store."""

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

import numpy as np

STUDIO_ROOT = Path(__file__).resolve().parent.parent
USER_PALETTES_PATH = STUDIO_ROOT / "user_palettes.json"
_PALETTES_LOCK = threading.Lock()
_HEX_TOKEN_RE = re.compile(r"#?(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b")

BUILTIN_PALETTES: dict[str, dict[str, Any]] = {
    "steel_command": {
        "id": "steel_command",
        "name": "Steel Command (24)",
        "label_ar": "قيادة الفولاذ (24)",
        "label_en": "Steel Command (24)",
        "is_custom": False,
        "colors": [
            "#0b0f14", "#151c24", "#222c38", "#324050", "#46586b", "#5d7287",
            "#7990a6", "#9bb1c4", "#c2d2e0", "#e6eef5", "#1b2128", "#2d353e",
            "#444e59", "#606b77", "#808b96", "#a4aeb8", "#2a312d", "#454f49",
            "#68746c", "#4b382a", "#75563f", "#a37856", "#3d5466", "#6c8aa1",
        ],
    },
    "desert_armor": {
        "id": "desert_armor",
        "name": "Desert Armor (24)",
        "label_ar": "درع الصحراء (24)",
        "label_en": "Desert Armor (24)",
        "is_custom": False,
        "colors": [
            "#14100d", "#241b15", "#382a20", "#4f3b2c", "#694e38", "#856548",
            "#a37f5a", "#bf9b71", "#d9b88c", "#edd2ab", "#f7e5c8", "#332c22",
            "#4f4534", "#6e6149", "#8e7e60", "#afa07d", "#cdc09e", "#4d2318",
            "#733624", "#9c4e33", "#c26c48", "#363b40", "#5b6269", "#878f96",
        ],
    },
    "cyber_neon": {
        "id": "cyber_neon",
        "name": "Cyber Neon (24)",
        "label_ar": "سايبر نيون (24)",
        "label_en": "Cyber Neon (24)",
        "is_custom": False,
        "colors": [
            "#090a14", "#121526", "#1c223b", "#283254", "#364570", "#485c8f",
            "#5e76ad", "#7a95cc", "#9cb7e6", "#c7dbff", "#171429", "#282245",
            "#3d3466", "#564a8a", "#7264ad", "#9183cf", "#1a2936", "#294052",
            "#3c5c73", "#547c96", "#719fb8", "#94c4db", "#3a253d", "#5e3c63",
        ],
    },
    "olive_ops": {
        "id": "olive_ops",
        "name": "Olive Ops (24)",
        "label_ar": "عمليات زيتونية (24)",
        "label_en": "Olive Ops (24)",
        "is_custom": False,
        "colors": [
            "#0d110c", "#1a2117", "#293323", "#3b4731", "#4f5e40", "#657851",
            "#7e9465", "#9bb07d", "#bacca0", "#dae6c3", "#26241c", "#3d392c",
            "#57513f", "#736c54", "#91896d", "#b0a78b", "#24292b", "#394042",
            "#535c5e", "#717b7d", "#939ea1", "#4a3525", "#6e4f36", "#966d4b",
        ],
    },
    "endesga32": {
        "id": "endesga32",
        "name": "Endesga 32",
        "label_ar": "إنديسجا 32 (Endesga-32)",
        "label_en": "Endesga 32",
        "is_custom": False,
        "colors": [
            "#be4a2f", "#d77643", "#ead4aa", "#e4a672", "#b86f50", "#733e39",
            "#3e2731", "#a22633", "#e43b44", "#f77622", "#feae34", "#fee761",
            "#63c74d", "#3e8948", "#265c42", "#193c3e", "#124e89", "#0099db",
            "#2ce8f5", "#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466",
            "#262b44", "#181425", "#ff0044", "#68386c", "#b55088", "#f6757a",
            "#e8b796", "#c28569",
        ],
    },
    "pico8": {
        "id": "pico8",
        "name": "PICO-8 (16)",
        "label_ar": "بيكو-8 (16)",
        "label_en": "PICO-8 (16)",
        "is_custom": False,
        "colors": [
            "#000000", "#1d2b53", "#7e2553", "#008751",
            "#ab5236", "#5f574f", "#c2c3c7", "#fff1e8",
            "#ff004d", "#ffa300", "#ffec27", "#00e436",
            "#29adff", "#83769c", "#ff77a8", "#ffccaa",
        ],
    },
}


def parse_hex_palette(raw: Any, max_colors: int = 64) -> list[str]:
    """Normalize a list or text blob of hex colors into deduplicated `#rrggbb` strings."""
    if raw is None:
        return []
    tokens: list[str] = []
    if isinstance(raw, str):
        tokens = _HEX_TOKEN_RE.findall(raw)
    elif isinstance(raw, (list, tuple)):
        for item in raw:
            if isinstance(item, str):
                tokens.extend(_HEX_TOKEN_RE.findall(item))
    else:
        return []

    out: list[str] = []
    seen: set[str] = set()
    limit = max(1, int(max_colors))
    for tok in tokens:
        h = tok.lstrip("#").lower()
        if len(h) == 3:
            h = f"{h[0]}{h[0]}{h[1]}{h[1]}{h[2]}{h[2]}"
        if len(h) != 6:
            continue
        norm = f"#{h}"
        if norm not in seen:
            seen.add(norm)
            out.append(norm)
            if len(out) >= limit:
                break
    return out


def _hex_list_to_u8(colors: list[str] | np.ndarray) -> np.ndarray:
    if isinstance(colors, np.ndarray):
        arr = np.asarray(colors, dtype=np.uint8)
        if arr.ndim == 2 and arr.shape[1] >= 3:
            return arr[:, :3]
        return np.zeros((0, 3), dtype=np.uint8)

    norm = parse_hex_palette(colors)
    if not norm:
        return np.zeros((0, 3), dtype=np.uint8)
    rows = [
        (int(h[1:3], 16), int(h[3:5], 16), int(h[5:7], 16))
        for h in norm
    ]
    return np.asarray(rows, dtype=np.uint8)


def _normalize_store(raw: Any) -> dict[str, Any]:
    out: dict[str, Any] = {"palettes": {}}
    if not isinstance(raw, dict):
        return out
    raw_pals = raw.get("palettes")
    if isinstance(raw_pals, dict):
        for raw_pid, raw_entry in raw_pals.items():
            if not isinstance(raw_entry, dict):
                continue
            pid = str(raw_entry.get("id") or raw_pid or "").strip()
            if not pid or pid.lower() in BUILTIN_PALETTES:
                continue
            colors = parse_hex_palette(raw_entry.get("colors"))
            if len(colors) < 2:
                continue
            name = str(raw_entry.get("name") or pid).strip() or pid
            out["palettes"][pid] = {
                "id": pid,
                "name": name,
                "label_ar": name,
                "label_en": name,
                "is_custom": True,
                "colors": colors,
            }
    return out


def _read_store_unlocked() -> dict[str, Any]:
    if not USER_PALETTES_PATH.is_file():
        return {"palettes": {}}
    try:
        with USER_PALETTES_PATH.open("r", encoding="utf-8") as f:
            data = json.load(f)
        return _normalize_store(data)
    except Exception:
        return {"palettes": {}}


def _write_store_unlocked(store: dict[str, Any]) -> None:
    normalized = _normalize_store(store)
    USER_PALETTES_PATH.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(
        prefix=".user_palettes_",
        suffix=".tmp",
        dir=str(USER_PALETTES_PATH.parent),
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(normalized, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp_path, USER_PALETTES_PATH)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def get_all_palettes() -> dict[str, dict[str, Any]]:
    """Return built-in RTS palettes merged with custom palettes from `user_palettes.json`."""
    all_pals = copy.deepcopy(BUILTIN_PALETTES)
    with _PALETTES_LOCK:
        store = _read_store_unlocked()
    for pid, entry in store["palettes"].items():
        if pid.lower() in BUILTIN_PALETTES:
            continue
        all_pals[pid] = copy.deepcopy(entry)
    return all_pals


def save_user_palette(
    name: str,
    colors: Any,
    palette_id: str | None = None,
) -> dict[str, Any]:
    """Create or update a custom palette in `user_palettes.json` atomically."""
    clean_name = str(name or "").strip()
    if not clean_name:
        raise ValueError("Palette name is required")
    parsed_colors = parse_hex_palette(colors)
    if len(parsed_colors) < 2:
        raise ValueError("Palette must contain at least 2 valid hex colors")

    with _PALETTES_LOCK:
        store = _read_store_unlocked()
        if palette_id is not None and str(palette_id).strip():
            raw_pid = str(palette_id).strip()
            pid = re.sub(r"[^a-zA-Z0-9_\-]+", "_", raw_pid).strip("_").lower()
            if not pid:
                raise ValueError("Invalid palette_id")
            if pid in BUILTIN_PALETTES:
                raise ValueError(f"Cannot overwrite built-in palette: {pid}")
        else:
            slug = re.sub(r"[^a-z0-9]+", "_", clean_name.lower()).strip("_")
            if not slug:
                slug = hashlib.sha1(clean_name.encode("utf-8")).hexdigest()[:8]
            base_pid = f"pal_{slug}"
            pid = base_pid
            if pid in BUILTIN_PALETTES or pid in store["palettes"]:
                idx = 2
                while f"{base_pid}_{idx}" in BUILTIN_PALETTES or f"{base_pid}_{idx}" in store["palettes"]:
                    idx += 1
                pid = f"{base_pid}_{idx}"

        entry = {
            "id": pid,
            "name": clean_name,
            "label_ar": clean_name,
            "label_en": clean_name,
            "is_custom": True,
            "colors": parsed_colors,
        }
        store["palettes"][pid] = entry
        _write_store_unlocked(store)
        return copy.deepcopy(entry)


def delete_user_palette(palette_id: str) -> bool:
    """Delete a custom palette (refusing built-in IDs)."""
    pid = str(palette_id or "").strip()
    if not pid:
        return False
    if pid.lower() in BUILTIN_PALETTES:
        raise ValueError(f"Cannot delete built-in palette: {pid}")

    with _PALETTES_LOCK:
        store = _read_store_unlocked()
        if pid not in store["palettes"]:
            return False
        del store["palettes"][pid]
        _write_store_unlocked(store)
        return True


def resolve_active_palette_colors(preset: dict[str, Any] | None) -> list[str]:
    """Return active palette hex list when `palette_lock_enabled` is True, else `[]`."""
    if not isinstance(preset, dict) or not bool(preset.get("palette_lock_enabled", False)):
        return []
    custom = parse_hex_palette(preset.get("palette_lock_colors"))
    if len(custom) >= 2:
        return custom
    pid = str(preset.get("palette_lock_id") or "steel_command").strip()
    all_pals = get_all_palettes()
    entry = all_pals.get(pid) or all_pals.get(pid.lower())
    if entry and len(entry.get("colors") or []) >= 2:
        return list(entry["colors"])
    return []


def resolve_palette_lock_metadata(preset: dict[str, Any] | None) -> dict[str, Any]:
    """Build normalized `palette_lock` metadata dict for `/api/preview` and `metadata.json`."""
    cfg = preset if isinstance(preset, dict) else {}
    enabled = bool(cfg.get("palette_lock_enabled", False))
    palette_id = str(cfg.get("palette_lock_id") or "steel_command").strip() or "steel_command"
    colors = resolve_active_palette_colors(cfg) if enabled else parse_hex_palette(cfg.get("palette_lock_colors"))
    return {
        "enabled": enabled,
        "palette_id": palette_id,
        "colors": colors,
    }


def rgb_u8_to_oklab(rgb_u8: np.ndarray) -> np.ndarray:
    """Convert `(N, 3)` uint8 sRGB to `(N, 3)` float32 Oklab `(L, a, b)` using exact Ottosson coefficients."""
    arr = np.asarray(rgb_u8, dtype=np.float32)
    if arr.size == 0:
        return np.zeros((0, 3), dtype=np.float32)
    if arr.ndim == 1:
        arr = arr.reshape((1, 3))
    c = np.clip(arr[:, :3] / np.float32(255.0), 0.0, 1.0)
    lin = np.where(c <= np.float32(0.04045), c / np.float32(12.92), np.power((c + np.float32(0.055)) / np.float32(1.055), np.float32(2.4)))
    r = lin[:, 0]
    g = lin[:, 1]
    b = lin[:, 2]

    l = np.cbrt(np.float32(0.4122214708) * r + np.float32(0.5363325363) * g + np.float32(0.0514459929) * b)
    m = np.cbrt(np.float32(0.2119034982) * r + np.float32(0.6806995451) * g + np.float32(0.1073969566) * b)
    s = np.cbrt(np.float32(0.0883024619) * r + np.float32(0.2817188376) * g + np.float32(0.6299787005) * b)

    L = np.float32(0.2104542553) * l + np.float32(0.7936177850) * m - np.float32(0.0040720468) * s
    a = np.float32(1.9779984951) * l - np.float32(2.4285922050) * m + np.float32(0.4505937099) * s
    b_ = np.float32(0.0259040371) * l + np.float32(0.7827717662) * m - np.float32(0.8086757660) * s
    return np.stack((L, a, b_), axis=1).astype(np.float32)


def oklab_to_rgb_u8(oklab: np.ndarray) -> np.ndarray:
    """Convert float32 Oklab `(L, a, b)` `(..., 3)` to uint8 sRGB matching `sprite_stack.gdshader`."""
    arr = np.asarray(oklab, dtype=np.float32)
    if arr.size == 0:
        return np.zeros(arr.shape, dtype=np.uint8) if arr.ndim >= 2 else np.zeros((0, 3), dtype=np.uint8)
    squeezed = arr.ndim == 1
    if squeezed:
        arr = arr.reshape((1, 3))
    L, a, b_ = arr[..., 0], arr[..., 1], arr[..., 2]
    l_ = L + np.float32(0.3963377774) * a + np.float32(0.2158037573) * b_
    m_ = L - np.float32(0.1055613458) * a - np.float32(0.0638541728) * b_
    s_ = L - np.float32(0.0894841775) * a - np.float32(1.2914855480) * b_
    l, m, s = l_ * l_ * l_, m_ * m_ * m_, s_ * s_ * s_
    lin_r = np.maximum(np.float32(0.0), np.float32(4.0767416621) * l - np.float32(3.3077115913) * m + np.float32(0.2309699292) * s)
    lin_g = np.maximum(np.float32(0.0), np.float32(-1.2684380046) * l + np.float32(2.6097574011) * m - np.float32(0.3413193965) * s)
    lin_b = np.maximum(np.float32(0.0), np.float32(-0.0041960863) * l - np.float32(0.7034186147) * m + np.float32(1.7076147010) * s)
    lin = np.clip(np.stack((lin_r, lin_g, lin_b), axis=-1), 0.0, 1.0)
    srgb = np.where(lin <= np.float32(0.0031308), lin * np.float32(12.92), np.float32(1.055) * np.power(lin, np.float32(1.0 / 2.4)) - np.float32(0.055))
    u8 = np.clip(np.round(srgb * np.float32(255.0)), 0.0, 255.0).astype(np.uint8)
    return u8[0] if squeezed else u8


def _non_special_mask(
    n: int,
    em_pts: np.ndarray | None,
    tm_pts: np.ndarray | None,
) -> np.ndarray:
    """Return True where rounded uint8 emissive & team alphas are both <= 38 (~0.15)."""
    mask = np.ones(n, dtype=bool)
    if em_pts is not None:
        em_u8 = np.clip(np.round(np.asarray(em_pts, dtype=np.float32) * np.float32(255.0)), 0.0, 255.0)
        mask &= em_u8 <= np.float32(38.0)
    if tm_pts is not None:
        tm_u8 = np.clip(np.round(np.asarray(tm_pts, dtype=np.float32) * np.float32(255.0)), 0.0, 255.0)
        mask &= tm_u8 <= np.float32(38.0)
    return mask


def snap_rgb_pts_oklab(
    pts_u8: np.ndarray,
    palette_colors: list[str] | np.ndarray,
    em_pts: np.ndarray | None = None,
    tm_pts: np.ndarray | None = None,
) -> np.ndarray:
    """Snap non-emissive, non-team RGB points `(N, 3)` to nearest palette entry in Oklab (zero dither)."""
    out = np.asarray(pts_u8, dtype=np.uint8).copy()
    n = out.shape[0]
    if n == 0:
        return out
    pal_u8 = _hex_list_to_u8(palette_colors)
    if pal_u8.shape[0] < 2:
        return out

    lock_mask = _non_special_mask(n, em_pts, tm_pts)

    idx = np.nonzero(lock_mask)[0]
    if idx.size == 0:
        return out

    pal_lab = rgb_u8_to_oklab(pal_u8)
    chunk_size = 65536
    for start in range(0, idx.size, chunk_size):
        sub_idx = idx[start : start + chunk_size]
        lab = rgb_u8_to_oklab(out[sub_idx])
        diff = lab[:, None, :] - pal_lab[None, :, :]
        dist2 = (diff * diff).sum(axis=2)
        nearest = np.argmin(dist2, axis=1)
        out[sub_idx] = pal_u8[nearest]
    return out


def extract_palette_oklab_kmeans(
    pts_u8: np.ndarray,
    em_pts: np.ndarray | None = None,
    tm_pts: np.ndarray | None = None,
    k: int = 16,
    seed: int = 42,
    max_iters: int = 20,
) -> list[str]:
    """Extract `k` deterministic palette colors via Oklab K-Means++, excluding emissive/team > 0.15."""
    pts = np.asarray(pts_u8, dtype=np.uint8)
    if pts.ndim != 2 or pts.shape[0] == 0:
        return []
    pts = pts[:, :3]

    mask = _non_special_mask(pts.shape[0], em_pts, tm_pts)

    filtered = pts[mask]
    if filtered.shape[0] < 2:
        filtered = pts

    rng = np.random.default_rng(int(seed))
    max_samples = 12000
    if filtered.shape[0] > max_samples:
        sel = rng.choice(filtered.shape[0], size=max_samples, replace=False)
        sel.sort()
        samples_u8 = filtered[sel]
    else:
        samples_u8 = filtered

    uniq_u8 = np.unique(samples_u8, axis=0)
    k_target = max(2, min(64, int(k)))
    if uniq_u8.shape[0] <= k_target:
        uniq_lab = rgb_u8_to_oklab(uniq_u8)
        order = np.argsort(uniq_lab[:, 0], kind="stable")
        return [f"#{int(r):02x}{int(g):02x}{int(b):02x}" for r, g, b in uniq_u8[order]]

    samples_lab = rgb_u8_to_oklab(samples_u8)
    m = samples_lab.shape[0]

    # Deterministic K-Means++ initialization
    centers = np.empty((k_target, 3), dtype=np.float32)
    first_idx = int(rng.integers(0, m))
    centers[0] = samples_lab[first_idx]
    d2 = ((samples_lab - centers[0]) ** 2).sum(axis=1)

    n_init = 1
    for ci in range(1, k_target):
        total = float(d2.sum())
        if total <= 1e-12:
            break
        probs = d2 / total
        nxt = int(rng.choice(m, p=probs))
        centers[ci] = samples_lab[nxt]
        n_init += 1
        d2_new = ((samples_lab - centers[ci]) ** 2).sum(axis=1)
        d2 = np.minimum(d2, d2_new)

    centers = centers[:n_init]
    labels = np.full(m, -1, dtype=np.int32)

    for _ in range(max(1, int(max_iters))):
        diff = samples_lab[:, None, :] - centers[None, :, :]
        dist2 = (diff * diff).sum(axis=2)
        new_labels = np.argmin(dist2, axis=1).astype(np.int32)
        if np.array_equal(new_labels, labels):
            break
        labels = new_labels

        min_d2 = dist2[np.arange(m), labels]
        for ci in range(centers.shape[0]):
            members = samples_lab[labels == ci]
            if members.shape[0] > 0:
                centers[ci] = members.mean(axis=0)
            else:
                far_idx = int(np.argmax(min_d2))
                centers[ci] = samples_lab[far_idx]
                min_d2[far_idx] = 0.0

    # Snap each centroid to its nearest real voxel RGB, preferring unique colors
    uniq_lab = rgb_u8_to_oklab(uniq_u8)
    c_diff = centers[:, None, :] - uniq_lab[None, :, :]
    c_dist2 = (c_diff * c_diff).sum(axis=2)

    chosen_idx: list[int] = []
    used: set[int] = set()
    for ci in range(centers.shape[0]):
        ranked = np.argsort(c_dist2[ci], kind="stable")
        pick = int(ranked[0])
        for cand in ranked:
            cand_i = int(cand)
            if cand_i not in used:
                pick = cand_i
                break
        used.add(pick)
        chosen_idx.append(pick)

    chosen_u8 = uniq_u8[chosen_idx]
    chosen_lab = uniq_lab[chosen_idx]
    order = np.argsort(chosen_lab[:, 0], kind="stable")
    return [f"#{int(r):02x}{int(g):02x}{int(b):02x}" for r, g, b in chosen_u8[order]]
