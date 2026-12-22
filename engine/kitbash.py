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
