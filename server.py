"""FastAPI backend server for VoxelStack Studio.

Serves the bilingual WYSIWYG Web Studio frontend and exposes the REST API for:
- Built-in 48-asset faction library + drag-and-drop sheet uploads
- Pre-Flight 4-view extraction & alignment inspection
- Dark-faction safe cavity mask suggestion
- LRU-cached Draft / Bake live preview slice atlases
- Production 1.0x asset bundle export + ZIP download
- Strict two-layer .ssproj v2 project save / load / list
- Background multi-asset batch export with per-asset override isolation
- Clean portable studio ZIP packaging
"""

from __future__ import annotations

import base64
import copy
import dataclasses
import hashlib
import inspect
import io
import json
import math
import os
import re
import shutil
import struct
import tempfile
import threading
import time
import uuid
import zipfile
from collections import OrderedDict
from pathlib import Path
from typing import Any
from urllib.parse import quote

import numpy as np
from fastapi import FastAPI, File, Form, HTTPException, Query, Request, UploadFile
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response
from PIL import Image
from pydantic import BaseModel, ConfigDict, Field

from engine import APP_VERSION
from engine import batch as engine_batch
from engine import carver as engine_carver
from engine import cavity as engine_cavity
from engine import exporter as engine_exporter
from engine import image_safety as engine_image_safety
from engine import kitbash as engine_kitbash
from engine import materials as engine_materials
from engine import palette as engine_palette
from engine import pipeline as engine_pipeline
from engine import preflight as engine_preflight
from engine import presets as engine_presets
from engine import project as engine_project
from engine import slice_importer as engine_slice_importer
from engine import slice_patch as engine_slice_patch
from engine import splitter as engine_splitter
from engine import types as engine_types
from engine import vox_importer as engine_vox
from engine import vsvox as engine_vsvox

# ---------------------------------------------------------------------------
# Paths & Directories
# ---------------------------------------------------------------------------

STUDIO_ROOT = Path(__file__).resolve().parent
FRONTEND_DIR = STUDIO_ROOT / "frontend"
RUNTIME_DIR = STUDIO_ROOT / "runtime"
UPLOADS_DIR = STUDIO_ROOT / "uploads"
SCULTA_UPLOADS_DIR = UPLOADS_DIR / "sculta_bundles"
VOX_UPLOADS_DIR = UPLOADS_DIR / "vox"
VOX_THUMBS_DIR = VOX_UPLOADS_DIR / ".thumbs"
PROJECTS_DIR = STUDIO_ROOT / "projects"
EXPORTS_DIR = STUDIO_ROOT / "exports"

for _d in (UPLOADS_DIR, SCULTA_UPLOADS_DIR, VOX_UPLOADS_DIR, VOX_THUMBS_DIR, PROJECTS_DIR, EXPORTS_DIR):
    _d.mkdir(parents=True, exist_ok=True)

LIBRARY_PARENT = Path(
    os.environ.get("VOXELSTACK_LIBRARY_ROOT", str(STUDIO_ROOT.parent))
).resolve()

FACTION_SHEET_DIRS: list[tuple[str, Path]] = [
    ("ATC", LIBRARY_PARENT / "atc_realistic_sheets"),
    ("VID", LIBRARY_PARENT / "vid_realistic_sheets"),
    ("HFS", LIBRARY_PARENT / "hfs_realistic_sheets"),
]

VEHICLES_SHEET_DIRS: list[tuple[str, Path]] = [
    ("VEH", LIBRARY_PARENT / "atc_vehicles_sheets"),
]

SCULTA_OUT_DIR = LIBRARY_PARENT / "sculta_pipeline" / "out"

ALLOWED_UPLOAD_EXTS = {".png", ".jpg", ".jpeg", ".webp", ".bmp"}
ALLOWED_VOX_EXTS = {".vox"}
ALLOWED_MESH_EXTS = {".glb", ".obj"}

MAX_UPLOAD_BYTES = 64 * 1024 * 1024
MAX_ZIP_MEMBERS = 512
MAX_ZIP_MEMBER_BYTES = 32 * 1024 * 1024
MAX_ZIP_TOTAL_BYTES = 128 * 1024 * 1024

ACRONYMS = {
    "atc": "ATC",
    "vid": "VID",
    "hfs": "HFS",
    "hq": "HQ",
    "ew": "EW",
    "ciws": "CIWS",
    "sam": "SAM",
    "emcon": "EMCON",
    "tbm": "TBM",
    "atgm": "ATGM",
    "aa": "AA",
    "emp": "EMP",
    "apc": "APC",
    "ifv": "IFV",
    "mbt": "MBT",
    "mcr": "MCR",
    "glb": "GLB",
    "vox": "VOX",
}

VIEW_ORDER = ("top", "side", "front", "back")

# ---------------------------------------------------------------------------
# FastAPI App
# ---------------------------------------------------------------------------

app = FastAPI(
    title="VoxelStack Studio",
    version=APP_VERSION,
    description="WYSIWYG 2D Sprite-Stacking Studio & Direct 3D Mesh PBR Slice Baker",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)


def _sanitize_json_nonfinite(val: Any) -> Any:
    if isinstance(val, float):
        return val if math.isfinite(val) else str(val)
    if isinstance(val, dict):
        return {k: _sanitize_json_nonfinite(v) for k, v in val.items()}
    if isinstance(val, (list, tuple)):
        return [_sanitize_json_nonfinite(v) for v in val]
    if isinstance(val, bytes):
        return val.decode("utf-8", errors="replace")
    return val


def _assert_strict_json(payload: Any, label: str = "Payload") -> None:
    try:
        json.dumps(payload, allow_nan=False)
    except (ValueError, TypeError) as exc:
        raise HTTPException(
            status_code=400,
            detail=f"{label} contains non-finite numbers (NaN/Inf)",
        ) from exc


async def _read_upload_capped(up: Any, max_bytes: int = MAX_UPLOAD_BYTES) -> bytes:
    buf = bytearray()
    while True:
        chunk = await up.read(1024 * 1024)
        if not chunk:
            break
        buf.extend(chunk)
        if len(buf) > max_bytes:
            raise HTTPException(
                status_code=413,
                detail=f"Uploaded file exceeds maximum allowed size ({max_bytes // (1024 * 1024)} MiB)",
            )
    return bytes(buf)


@app.exception_handler(RequestValidationError)
async def _validation_exception_handler(_request: Request, exc: RequestValidationError) -> JSONResponse:
    return JSONResponse(
        status_code=422,
        content={"detail": jsonable_encoder(_sanitize_json_nonfinite(exc.errors()))},
    )

# ---------------------------------------------------------------------------
# Thread-safe Caches & Batch Job Registry
# ---------------------------------------------------------------------------

_DIM_CACHE: dict[tuple[str, int], tuple[int, int]] = {}
_DIM_LOCK = threading.Lock()

_PREVIEW_CACHE_MAX = 24
_PREVIEW_CACHE: OrderedDict[str, dict[str, Any]] = OrderedDict()
_PREVIEW_CACHE_LOCK = threading.Lock()

# Bounded LRU cache for raw voxel slice inspection (max 3 builds to prevent RAM bloat)
_RAW_SLICE_CACHE_MAX = 3
_RAW_SLICE_CACHE: OrderedDict[str, dict[str, Any]] = OrderedDict()
_RAW_SLICE_CACHE_LOCK = threading.Lock()

_VSVOX_CACHE_MAX = 8
_VSVOX_CACHE: OrderedDict[str, bytes] = OrderedDict()
_VSVOX_CACHE_LOCK = threading.Lock()

_SCULTA_SESSIONS_MAX = 64
_SCULTA_SESSIONS: OrderedDict[str, dict[str, Any]] = OrderedDict()
_SCULTA_SESSIONS_LOCK = threading.Lock()

_BATCH_JOBS: dict[str, dict[str, Any]] = {}
_BATCH_LOCK = threading.Lock()

_STUDIO_ZIP_LOCK = threading.Lock()


# ---------------------------------------------------------------------------
# Utility & Serialization Helpers
# ---------------------------------------------------------------------------


def _to_jsonable(obj: Any) -> Any:
    """Recursively convert dataclasses, NumPy types, and Paths to JSON-safe values."""
    if obj is None or isinstance(obj, (bool, int, float, str)):
        return obj
    if isinstance(obj, Path):
        return str(obj)
    if isinstance(obj, np.integer):
        return int(obj)
    if isinstance(obj, np.floating):
        return float(obj)
    if isinstance(obj, np.bool_):
        return bool(obj)
    if isinstance(obj, np.ndarray):
        return obj.tolist()
    if dataclasses.is_dataclass(obj):
        return _to_jsonable(dataclasses.asdict(obj))
    if isinstance(obj, dict):
        return {str(k): _to_jsonable(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple, set)):
        return [_to_jsonable(v) for v in obj]
    return str(obj)


def _sanitize_id(raw: str, fallback: str = "asset") -> str:
    """Return a filesystem-safe asset_id without path separators or traversal."""
    cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "_", (raw or "").strip())
    if not cleaned or cleaned in {".", ".."} or not re.search(r"[a-zA-Z0-9]", cleaned):
        return fallback
    return cleaned[:120]


def _format_asset_name(folder_name: str) -> str:
    """Convert '01_vid_command_hq' -> '01 VID Command HQ'."""
    parts = [p for p in re.split(r"[_\-\s]+", folder_name) if p]
    formatted: list[str] = []
    for p in parts:
        low = p.lower()
        if low in ACRONYMS:
            formatted.append(ACRONYMS[low])
        elif p.isdigit():
            formatted.append(p)
        else:
            formatted.append(p.capitalize())
    return " ".join(formatted) if formatted else folder_name


def _infer_faction_team(name: str, faction: str = "") -> str | None:
    """Infer faction team-color key ('atc'|'vid'|'hfs') from faction label or asset id."""
    f_low = str(faction or "").strip().lower()
    if f_low in ("atc", "vid", "hfs"):
        return f_low
    m = re.search(r"(?:^|_|-)(atc|vid|hfs)(?:_|-|$)", str(name or "").lower())
    return m.group(1) if m else None


def _detect_default_category(name: str, category_group: str | None = None) -> str:
    """Detect smart default RTS preset category from folder or file name."""
    low = name.lower()
    if category_group in ("vehicles", "sculta3d"):
        if any(k in low for k in ("heli", "chopper", "gunship")):
            return "aircraft_heli"
        if any(k in low for k in ("jet", "fighter", "bomber", "aircraft", "plane", "drone")):
            return "aircraft"
        if any(k in low for k in ("sub", "submarine")):
            return "naval_sub"
        if any(k in low for k in ("ship", "destroyer", "cruiser", "frigate", "boat", "naval")):
            return "naval"
        if any(k in low for k in ("turret", "bunker", "pillbox", "casemate", "sam", "flak", "ciws")):
            return "defense"
        return "armor"

    if any(
        k in low
        for k in (
            "tank",
            "apc",
            "ifv",
            "mbt",
            "rover",
            "carrier",
            "harvester",
            "mcr",
            "armor",
            "artillery",
            "vehicle",
            "mech",
            "striker",
            "vanguard",
            "centurion",
            "phalanx",
            "helion",
            "riptide",
            "hound",
            "mule",
        )
    ):
        return "armor"

    m = re.match(r"^(\d+)_", low)
    if m:
        num = int(m.group(1))
        if 11 <= num <= 15:
            return "defense"
        if num == 16:
            return "building"
        if 1 <= num <= 10:
            return "building"

    if any(k in low for k in ("turret", "bunker", "pillbox", "casemate", "sam", "flak", "ciws", "dome", "curtain")):
        return "defense"
    if any(k in low for k in ("heli", "chopper", "gunship")):
        return "aircraft_heli"
    if any(k in low for k in ("jet", "fighter", "bomber", "aircraft", "plane", "drone")):
        return "aircraft"
    if any(k in low for k in ("sub", "submarine")):
        return "naval_sub"
    if any(k in low for k in ("ship", "destroyer", "cruiser", "frigate", "boat", "naval")):
        return "naval"
    if any(k in low for k in ("infantry", "soldier", "trooper", "marine", "commando")):
        return "infantry"
    if any(k in low for k in ("prop", "crate", "rock", "tree", "barrel", "wall")):
        return "prop"
    return "building"


def _get_image_dimensions(path: Path) -> tuple[int, int]:
    """Read (width, height) lazily from image header with mtime caching."""
    try:
        mtime_ns = path.stat().st_mtime_ns
    except OSError:
        return (0, 0)

    key = (str(path), mtime_ns)
    with _DIM_LOCK:
        cached = _DIM_CACHE.get(key)
        if cached is not None:
            return cached

    try:
        with Image.open(path) as img:
            dims = (int(img.width), int(img.height))
    except Exception:
        dims = (0, 0)

    with _DIM_LOCK:
        _DIM_CACHE[key] = dims
    return dims


def _is_within(path: Path, root: Path) -> bool:
    """Return True if resolved path is strictly inside resolved root."""
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def _allowed_processing_roots() -> list[Path]:
    return [
        STUDIO_ROOT,
        LIBRARY_PARENT,
        Path(tempfile.gettempdir()).resolve(),
    ]


def _allowed_asset_image_roots() -> list[Path]:
    """Allowlisted directories for GET /api/asset-image?path=..."""
    roots = [UPLOADS_DIR, SCULTA_OUT_DIR]
    for _, d in FACTION_SHEET_DIRS:
        roots.append(d)
    for _, d in VEHICLES_SHEET_DIRS:
        roots.append(d)
    return roots


def _is_sculta_bundle_dir(path: Path) -> bool:
    """Return True if `path` is a directory containing a Sculta 3D GLB/OBJ bundle."""
    if not path.is_dir():
        return False
    if (path / "model.glb").is_file():
        return True
    if any(path.glob("*.glb")):
        return True
    if (path / "part_metadata.json").is_file() and any(path.glob("*.obj")):
        return True
    return False


def _is_vox_path(path: Path | str | None) -> bool:
    if not path:
        return False
    return Path(path).suffix.lower() in ALLOWED_VOX_EXTS


def _get_or_render_vox_thumbnail(vox_path: Path, size: int = 160) -> Path:
    resolved = vox_path.resolve()
    if _is_within(resolved, VOX_UPLOADS_DIR):
        thumb_path = VOX_THUMBS_DIR / f"{resolved.stem}.png"
    else:
        sig = hashlib.sha1(str(resolved).encode("utf-8")).hexdigest()[:8]
        thumb_path = VOX_THUMBS_DIR / f"{resolved.stem}_{sig}.png"

    try:
        vox_mtime = resolved.stat().st_mtime_ns
    except OSError:
        vox_mtime = 0
    needs_render = not thumb_path.is_file()
    if not needs_render:
        try:
            needs_render = thumb_path.stat().st_mtime_ns < vox_mtime
        except OSError:
            needs_render = True
    if needs_render:
        engine_vox.render_vox_thumbnail(resolved, thumb_path, size=size)
    return thumb_path


def _find_sculta_thumb(bundle_dir: Path) -> Path | None:
    """Pick the best preview/thumbnail image inside a Sculta bundle directory."""
    for rel in (
        "views_hd.png",
        "views.png",
        "stencil_combined.png",
        "locked_2row.png",
        "stencil_2row.png",
        "hull_views_hd.png",
        "hull_views.png",
        "masks/hull_top.png",
    ):
        cand = bundle_dir / rel
        if cand.is_file():
            return cand
    for png in sorted(bundle_dir.glob("*.png")):
        if png.is_file():
            return png
    return None


def _bundle_mtime_signature(
    bundle_dir: Path,
    glb_path: Path | None = None,
    texture_sheet: Path | None = None,
) -> str:
    """Compute a lightweight mtime+size signature for cache invalidation on Sculta bundles."""
    entries: list[str] = []
    if bundle_dir.is_dir():
        for p in sorted(bundle_dir.iterdir(), key=lambda x: x.name):
            if p.is_file() and p.suffix.lower() in {".glb", ".obj", ".json", ".png", ".jpg", ".webp"}:
                try:
                    st = p.stat()
                    entries.append(f"{p.name}:{st.st_mtime_ns}:{st.st_size}")
                except OSError:
                    continue
        masks_dir = bundle_dir / "masks"
        if masks_dir.is_dir():
            for p in sorted(masks_dir.glob("*.png")):
                try:
                    st = p.stat()
                    entries.append(f"masks/{p.name}:{st.st_mtime_ns}:{st.st_size}")
                except OSError:
                    continue
    for extra in (glb_path, texture_sheet):
        if extra is not None and extra.is_file():
            try:
                st = extra.stat()
                entries.append(f"extra:{extra}:{st.st_mtime_ns}:{st.st_size}")
            except OSError:
                continue
    return "|".join(entries)


def _register_sculta_session(
    asset_id: str,
    bundle_dir: Path,
    glb_path: Path | None = None,
    texture_sheet: Path | None = None,
    metadata: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Register or refresh a Sculta 3D bundle session in the thread-safe LRU cache."""
    resolved_dir = bundle_dir.resolve()
    thumb = texture_sheet.resolve() if (texture_sheet and texture_sheet.is_file()) else _find_sculta_thumb(resolved_dir)
    display_src = str(thumb) if thumb is not None else str(resolved_dir)
    session: dict[str, Any] = {
        "asset_id": asset_id,
        "bundle_dir": resolved_dir,
        "glb_path": glb_path.resolve() if glb_path else None,
        "texture_sheet": texture_sheet.resolve() if texture_sheet else None,
        "metadata": copy.deepcopy(metadata) if isinstance(metadata, dict) else None,
        "display_source_path": display_src,
        "thumb_path": thumb,
    }
    with _SCULTA_SESSIONS_LOCK:
        _SCULTA_SESSIONS[asset_id] = session
        _SCULTA_SESSIONS.move_to_end(asset_id)
        while len(_SCULTA_SESSIONS) > _SCULTA_SESSIONS_MAX:
            _SCULTA_SESSIONS.popitem(last=False)
    return session


def _resolve_sculta_session(
    asset_id: str | None = None,
    source_path: str | None = None,
) -> dict[str, Any] | None:
    """Resolve an active or library Sculta 3D bundle session from asset_id or source_path."""
    if (asset_id and "\x00" in asset_id) or (source_path and "\x00" in source_path):
        raise HTTPException(status_code=400, detail="Malformed path or asset_id: null byte not allowed")
    if asset_id:
        with _SCULTA_SESSIONS_LOCK:
            sess = _SCULTA_SESSIONS.get(asset_id)
            if sess is not None:
                _SCULTA_SESSIONS.move_to_end(asset_id)
                return sess

        lib_item = _find_library_item(asset_id)
        if lib_item is not None and lib_item.get("asset_type") == "sculta_bundle" and lib_item.get("bundle_dir"):
            bdir = Path(lib_item["bundle_dir"]).resolve()
            if _is_sculta_bundle_dir(bdir):
                return _register_sculta_session(asset_id, bdir)

    if source_path:
        p = Path(source_path).expanduser()
        if not p.is_absolute():
            cand_s = (STUDIO_ROOT / p).resolve()
            cand_p = (LIBRARY_PARENT / p).resolve()
            p = cand_s if cand_s.exists() else cand_p
        else:
            p = p.resolve()

        if any(_is_within(p, r) for r in _allowed_processing_roots()):
            if _is_sculta_bundle_dir(p):
                aid = asset_id or f"sculta_{_sanitize_id(p.name)}"
                return _register_sculta_session(aid, p)
            if p.is_file() and p.suffix.lower() in ALLOWED_MESH_EXTS and _is_sculta_bundle_dir(p.parent):
                aid = asset_id or f"sculta_{_sanitize_id(p.parent.name)}"
                return _register_sculta_session(aid, p.parent, glb_path=p)

    return None


def _scan_library() -> list[dict[str, Any]]:
    """Scan built-in 48 buildings + ATC vehicles + Sculta 3D bundles + uploaded sheets."""
    items: list[dict[str, Any]] = []
    seen_ids: set[str] = set()

    # 1. Built-in 48 Faction Buildings (ATC / VID / HFS) — 100% backward compatible
    for faction, base_dir in FACTION_SHEET_DIRS:
        if not base_dir.is_dir():
            continue
        for sub in sorted(base_dir.iterdir(), key=lambda p: p.name):
            if not sub.is_dir() or sub.name.startswith(("_", ".")):
                continue
            views_path = sub / "views.png"
            if not views_path.is_file():
                continue
            asset_id = sub.name
            seen_ids.add(asset_id)
            w, h = _get_image_dimensions(views_path)
            category = _detect_default_category(asset_id, category_group="buildings")
            has_proj = (PROJECTS_DIR / f"{asset_id}.ssproj").is_file()
            items.append(
                {
                    "asset_id": asset_id,
                    "faction": faction,
                    "faction_team": faction.lower(),
                    "name": _format_asset_name(asset_id),
                    "source_path": str(views_path.resolve()),
                    "width": w,
                    "height": h,
                    "has_project": has_proj,
                    "default_category": category,
                    "category": category,
                    "category_group": "buildings",
                    "asset_type": "sheet",
                    "thumb_url": f"/api/asset-image?asset_id={quote(asset_id)}",
                }
            )

    # 2. Vehicles Sprite Sheets (/home/antigravity/atc_vehicles_sheets/)
    for veh_faction, base_dir in VEHICLES_SHEET_DIRS:
        if not base_dir.is_dir():
            continue
        for sub in sorted(base_dir.iterdir(), key=lambda p: p.name):
            if not sub.is_dir() or sub.name.startswith(("_", ".")):
                continue
            views_path = sub / "views.png"
            if not views_path.is_file():
                views_path = sub / "views_hd.png"
            if not views_path.is_file():
                continue
            raw_id = sub.name
            asset_id = f"veh_{raw_id}" if raw_id in seen_ids else raw_id
            seen_ids.add(asset_id)
            w, h = _get_image_dimensions(views_path)
            category = _detect_default_category(raw_id, category_group="vehicles")
            has_proj = (PROJECTS_DIR / f"{asset_id}.ssproj").is_file()
            items.append(
                {
                    "asset_id": asset_id,
                    "faction": veh_faction,
                    "faction_team": _infer_faction_team(raw_id),
                    "name": _format_asset_name(raw_id),
                    "source_path": str(views_path.resolve()),
                    "width": w,
                    "height": h,
                    "has_project": has_proj,
                    "default_category": category,
                    "category": category,
                    "category_group": "vehicles",
                    "asset_type": "sheet",
                    "thumb_url": f"/api/asset-image?asset_id={quote(asset_id)}",
                }
            )

    # 3. Sculta 3D GLB + Locked PBR Bundles (/home/antigravity/sculta_pipeline/out/)
    if SCULTA_OUT_DIR.is_dir():
        for sub in sorted(SCULTA_OUT_DIR.iterdir(), key=lambda p: p.name):
            if not sub.is_dir() or sub.name.startswith(("_", ".")):
                continue
            if not _is_sculta_bundle_dir(sub):
                continue
            raw_id = _sanitize_id(sub.name, fallback="sculta_asset")
            asset_id = f"sculta_{raw_id}"
            if asset_id in seen_ids:
                asset_id = f"sculta3d_{raw_id}"
            seen_ids.add(asset_id)
            thumb_path = _find_sculta_thumb(sub)
            w, h = _get_image_dimensions(thumb_path) if thumb_path is not None else (0, 0)
            category = _detect_default_category(sub.name, category_group="sculta3d")
            has_proj = (PROJECTS_DIR / f"{asset_id}.ssproj").is_file()
            source_path = (
                str(thumb_path.resolve())
                if thumb_path is not None
                else str((sub / "model.glb").resolve())
            )
            items.append(
                {
                    "asset_id": asset_id,
                    "faction": "SCULTA",
                    "faction_team": _infer_faction_team(sub.name),
                    "name": _format_asset_name(sub.name),
                    "source_path": source_path,
                    "bundle_dir": str(sub.resolve()),
                    "width": w,
                    "height": h,
                    "has_project": has_proj,
                    "default_category": category,
                    "category": category,
                    "category_group": "sculta3d",
                    "asset_type": "sculta_bundle",
                    "thumb_url": (
                        f"/api/asset-image?asset_id={quote(asset_id)}"
                        if thumb_path is not None
                        else None
                    ),
                }
            )

    # 4. User Uploaded 2D Sheets (uploads/*)
    if UPLOADS_DIR.is_dir():
        for fpath in sorted(UPLOADS_DIR.iterdir(), key=lambda p: p.name):
            if not fpath.is_file() or fpath.suffix.lower() not in ALLOWED_UPLOAD_EXTS:
                continue
            raw_id = _sanitize_id(fpath.stem, fallback="upload")
            asset_id = f"upload_{raw_id}" if raw_id in seen_ids else raw_id
            seen_ids.add(asset_id)
            w, h = _get_image_dimensions(fpath)
            category = _detect_default_category(fpath.stem)
            has_proj = (PROJECTS_DIR / f"{asset_id}.ssproj").is_file()
            items.append(
                {
                    "asset_id": asset_id,
                    "faction": "Uploads",
                    "faction_team": _infer_faction_team(fpath.stem),
                    "name": _format_asset_name(fpath.stem),
                    "source_path": str(fpath.resolve()),
                    "width": w,
                    "height": h,
                    "has_project": has_proj,
                    "default_category": category,
                    "category": category,
                    "category_group": "uploads",
                    "asset_type": "sheet",
                    "thumb_url": f"/api/asset-image?asset_id={quote(asset_id)}",
                }
            )

    # 5. Uploaded MagicaVoxel .vox models (uploads/vox/*.vox)
    if VOX_UPLOADS_DIR.is_dir():
        for fpath in sorted(VOX_UPLOADS_DIR.iterdir(), key=lambda p: p.name):
            if not fpath.is_file() or fpath.suffix.lower() not in ALLOWED_VOX_EXTS:
                continue
            raw_id = _sanitize_id(fpath.stem, fallback="vox_asset")
            asset_id = f"vox_{raw_id}" if raw_id in seen_ids else raw_id
            seen_ids.add(asset_id)
            try:
                thumb_path = _get_or_render_vox_thumbnail(fpath, size=160)
                w, h = _get_image_dimensions(thumb_path)
                thumb_url = f"/api/asset-image?asset_id={quote(asset_id)}"
            except Exception:
                w, h = (0, 0)
                thumb_url = None
            category = _detect_default_category(fpath.stem)
            has_proj = (PROJECTS_DIR / f"{asset_id}.ssproj").is_file()
            items.append(
                {
                    "asset_id": asset_id,
                    "faction": "VOX",
                    "faction_team": _infer_faction_team(fpath.stem),
                    "name": _format_asset_name(fpath.stem),
                    "source_path": str(fpath.resolve()),
                    "width": w,
                    "height": h,
                    "has_project": has_proj,
                    "default_category": category,
                    "category": category,
                    "category_group": "vox",
                    "asset_type": "vox",
                    "thumb_url": thumb_url,
                }
            )

    return items


def _find_library_item(asset_id: str) -> dict[str, Any] | None:
    for item in _scan_library():
        if item["asset_id"] == asset_id:
            return item
    return None


def _resolve_source_path(
    source_path: str | None = None,
    asset_id: str | None = None,
) -> Path:
    """Resolve an input sheet path from source_path or asset_id."""
    if (source_path and "\x00" in source_path) or (asset_id and "\x00" in asset_id):
        raise HTTPException(status_code=400, detail="Malformed path or asset_id: null byte not allowed")
    if source_path:
        p = Path(source_path).expanduser()
        if not p.is_absolute():
            # Try relative to STUDIO_ROOT first, then LIBRARY_PARENT
            cand_studio = (STUDIO_ROOT / p).resolve()
            cand_parent = (LIBRARY_PARENT / p).resolve()
            p = cand_studio if cand_studio.is_file() else cand_parent
        else:
            p = p.resolve()

        if not any(_is_within(p, r) for r in _allowed_processing_roots()):
            raise HTTPException(status_code=403, detail="source_path is outside allowed directories")
        if p.is_dir() and _is_sculta_bundle_dir(p):
            thumb = _find_sculta_thumb(p)
            if thumb is not None and thumb.is_file():
                return thumb
        if not p.is_file():
            raise HTTPException(status_code=404, detail=f"Source sheet not found: {source_path}")
        return p

    if asset_id:
        item = _find_library_item(asset_id)
        if item is not None:
            p = Path(item["source_path"]).resolve()
            if p.is_file():
                return p
            raise HTTPException(status_code=404, detail=f"Asset image missing on disk: {asset_id}")
        sess = _resolve_sculta_session(asset_id=asset_id)
        if sess is not None and sess.get("thumb_path") is not None:
            tp = Path(sess["thumb_path"]).resolve()
            if tp.is_file():
                return tp
        raise HTTPException(status_code=404, detail=f"Asset not found: {asset_id}")

    raise HTTPException(status_code=400, detail="Either source_path or asset_id must be provided")


def _resolve_layer_asset(layer: Any) -> dict[str, Any]:
    """Resolve an external composite layer's four_view image or sculta_3d_glb bundle cleanly."""
    spec = engine_types.layer_spec_from_dict(layer)
    kind = str(spec.source_kind or "four_view").strip().lower()
    asset_id = str(spec.asset_id or "").strip() or None
    source_path = str(spec.source_path or "").strip() or None
    bundle_dir = str(spec.bundle_dir or "").strip() or None
    if (
        (asset_id and "\x00" in asset_id)
        or (source_path and "\x00" in source_path)
        or (bundle_dir and "\x00" in bundle_dir)
    ):
        raise HTTPException(status_code=400, detail="Malformed layer path: null byte not allowed")

    # Check if this layer references a Sculta 3D GLB bundle
    if kind == "sculta_3d_glb" or bundle_dir:
        if bundle_dir:
            bdir = Path(bundle_dir).expanduser()
            if not bdir.is_absolute():
                cand_s = (STUDIO_ROOT / bdir).resolve()
                cand_p = (LIBRARY_PARENT / bdir).resolve()
                bdir = cand_s if cand_s.exists() else cand_p
            else:
                bdir = bdir.resolve()
            if any(_is_within(bdir, r) for r in _allowed_processing_roots()) and _is_sculta_bundle_dir(bdir):
                return {
                    "source_kind": "sculta_3d_glb",
                    "bundle_dir": str(bdir),
                    "glb_path": None,
                    "texture_sheet": None,
                    "metadata": None,
                    "mtime_sig": _bundle_mtime_signature(bdir),
                }

        sess = _resolve_sculta_session(asset_id=asset_id, source_path=source_path or bundle_dir)
        if sess is not None:
            bdir = Path(sess["bundle_dir"]).resolve()
            glb_p = Path(sess["glb_path"]).resolve() if sess.get("glb_path") else None
            tex_p = Path(sess["texture_sheet"]).resolve() if sess.get("texture_sheet") else None
            return {
                "source_kind": "sculta_3d_glb",
                "bundle_dir": str(bdir),
                "glb_path": str(glb_p) if glb_p else None,
                "texture_sheet": str(tex_p) if tex_p else None,
                "metadata": sess.get("metadata"),
                "mtime_sig": _bundle_mtime_signature(bdir, glb_path=glb_p, texture_sheet=tex_p),
            }
        raise HTTPException(
            status_code=404,
            detail=f"Sculta 3D layer bundle not found for layer '{spec.id}'",
        )

    # four_view layer: prefer source_path if valid on disk, else fall back to asset_id lookup
    resolved_path: Path | None = None
    if source_path:
        try:
            resolved_path = _resolve_source_path(source_path=source_path, asset_id=None)
        except HTTPException as exc:
            if asset_id and exc.status_code == 404:
                resolved_path = _resolve_source_path(source_path=None, asset_id=asset_id)
            else:
                raise
    else:
        resolved_path = _resolve_source_path(source_path=None, asset_id=asset_id)

    try:
        mtime_ns = str(resolved_path.stat().st_mtime_ns)
    except OSError:
        mtime_ns = "0"
    resolved_kind = "vox_3d" if (kind == "vox_3d" or _is_vox_path(resolved_path)) else "four_view"
    return {
        "source_kind": resolved_kind,
        "source_path": str(resolved_path),
        "mtime_sig": mtime_ns,
    }


def _layers_mtime_signature(layers: Any) -> str:
    """Compute lightweight disk-mtime signature for visible external layers in preview cache keys."""
    if not isinstance(layers, list) or not layers:
        return ""
    sigs: list[str] = []
    for raw in layers:
        if not isinstance(raw, (dict, engine_types.LayerSpec)):
            continue
        spec = engine_types.layer_spec_from_dict(raw)
        if not spec.visible:
            continue
        try:
            info = _resolve_layer_asset(spec)
            sigs.append(f"{spec.id}:{info.get('source_kind')}:{info.get('mtime_sig')}")
        except Exception:
            sigs.append(f"{spec.id}:missing")
    return ";".join(sigs)


def _pil_to_data_url(img: Image.Image, compress_level: int = 1) -> str:
    """Encode a PIL Image to a data:image/png;base64,... string."""
    buf = io.BytesIO()
    img.save(buf, format="PNG", compress_level=compress_level)
    b64 = base64.b64encode(buf.getvalue()).decode("ascii")
    return f"data:image/png;base64,{b64}"


def _rgba_array_to_data_url(arr: np.ndarray, compress_level: int = 1) -> str:
    """Encode an (H, W, 4) uint8 RGBA array to a PNG data URL."""
    img = Image.fromarray(np.asarray(arr, dtype=np.uint8), mode="RGBA")
    return _pil_to_data_url(img, compress_level=compress_level)


def _encode_cavity_mask_png(mask: np.ndarray) -> str:
    """Encode an int8 cavity mask (0=none, 1=relief, 2=through, -1=lock_solid) to RGBA PNG data URL.

    Standardized RGBA encoding shared with frontend/editor4view.js and engine/project.py:
      - 0 (none):        (0, 0, 0, 0)
      - 1 (relief):      (40, 140, 255, 191)   Blue  (R<100, B>150)
      - 2 (through):     (255, 55, 55, 191)    Red   (R>150, B<100)
      - -1 (lock_solid): (40, 220, 90, 191)    Green (G>150, R<100, B<100)
    """
    m = np.asarray(mask, dtype=np.int8)
    h, w = m.shape[:2]
    rgba = np.zeros((h, w, 4), dtype=np.uint8)

    relief = m == 1
    through = m == 2
    lock_solid = m == -1

    rgba[relief] = (40, 140, 255, 191)
    rgba[through] = (255, 55, 55, 191)
    rgba[lock_solid] = (40, 220, 90, 191)

    return _rgba_array_to_data_url(rgba, compress_level=1)


def _merge_preset(partial_preset: dict[str, Any] | None, asset_id: str | None = None) -> dict[str, Any]:
    """Merge a partial preset dict onto defaults from engine.presets."""
    category = "building"
    if partial_preset and partial_preset.get("category"):
        category = str(partial_preset["category"])
    elif asset_id:
        category = _detect_default_category(asset_id)

    base_cat = partial_preset.get("base_category") if isinstance(partial_preset, dict) else None
    all_presets = engine_presets.get_all_presets()
    base = copy.deepcopy(
        engine_presets.get_default_preset(
            category,
            base_category=str(base_cat) if base_cat else None,
        )
    )
    resolved_category = str(base.get("category", "building"))
    category_exists = (category.strip().lower() in engine_presets.PRESETS) or (category in all_presets)

    if partial_preset:
        base.update(partial_preset)

    if not category_exists:
        base["category"] = resolved_category
        base.pop("is_custom", None)

    # Never let custom preset metadata pollute per-image preflight keys
    if base.get("is_custom"):
        for pf_key, pf_def in (
            ("side_nose", "left"),
            ("auto_align_fb", False),
        ):
            if not (isinstance(partial_preset, dict) and pf_key in partial_preset):
                base[pf_key] = pf_def
        for pf_drop in ("view_offsets", "clean_bg", "clean_elevation_holes"):
            if not (isinstance(partial_preset, dict) and pf_drop in partial_preset):
                base.pop(pf_drop, None)

    return base


def _zip_directory(src_dir: Path, dst_zip: Path) -> Path:
    """Create a ZIP archive from all files under src_dir atomically."""
    dst_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp_zip = dst_zip.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for file_path in sorted(src_dir.rglob("*")):
            if file_path.is_file():
                arcname = file_path.relative_to(src_dir).as_posix()
                zf.write(file_path, arcname=arcname)
    os.replace(tmp_zip, dst_zip)
    return dst_zip


def _pack_part_preview_atlas(
    slices_rgba: np.ndarray,
    max_tex_size: int,
    cell_padding: int,
    hard_alpha: bool = True,
) -> tuple[str, int, int, int]:
    """Pack a single part's slice stack (Zs, H, W, 4) into a grid PNG data URL for live preview."""
    arr = np.asarray(slices_rgba, dtype=np.uint8)
    if arr.ndim != 4 or arr.shape[0] == 0 or arr.shape[1] == 0 or arr.shape[2] == 0:
        blank = Image.new("RGBA", (1, 1), (0, 0, 0, 0))
        return _pil_to_data_url(blank, compress_level=1), 1, 1, 0

    atlas_img, info = engine_exporter.pack_slice_atlas(
        arr,
        layout="grid",
        max_tex_size=max_tex_size,
        cell_padding=cell_padding,
        export_scale=1.0,
        hard_alpha=hard_alpha,
    )
    cols = int(info.get("cols", info.get("grid_cols", 1)))
    rows = int(info.get("rows", info.get("grid_rows", 1)))
    pad = int(info.get("cell_padding", cell_padding))
    return _pil_to_data_url(atlas_img, compress_level=1), cols, rows, pad


def _build_portable_studio_zip() -> Path:
    """Build or refresh exports/sprite_stack_studio.zip cleanly excluding caches, uploads, and exports."""
    dst_zip = EXPORTS_DIR / "sprite_stack_studio.zip"
    tmp_zip = EXPORTS_DIR / f"sprite_stack_studio.{uuid.uuid4().hex[:6]}.tmp.zip"

    include_files = [
        "server.py",
        "cli.py",
        "requirements.txt",
        "start.sh",
        "start.bat",
        "README.md",
    ]
    include_dirs = ["engine", "frontend", "runtime"]
    excluded_dir_names = {"__pycache__", ".venv", "venv", ".git", ".pytest_cache", "exports", "uploads"}
    excluded_suffixes = {".pyc", ".pyo", ".tmp"}

    with _STUDIO_ZIP_LOCK:
        with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for rel_name in include_files:
                fpath = STUDIO_ROOT / rel_name
                if not fpath.is_file():
                    continue
                zinfo = zipfile.ZipInfo(rel_name)
                zinfo.compress_type = zipfile.ZIP_DEFLATED
                st = fpath.stat()
                zinfo.date_time = time.localtime(st.st_mtime)[:6]
                mode = (st.st_mode & 0o777)
                if rel_name == "start.sh":
                    mode |= 0o755
                zinfo.external_attr = (mode & 0xFFFF) << 16
                zf.writestr(zinfo, fpath.read_bytes())

            for dir_name in include_dirs:
                root_dir = STUDIO_ROOT / dir_name
                if not root_dir.is_dir():
                    continue
                for fpath in sorted(root_dir.rglob("*")):
                    if not fpath.is_file():
                        continue
                    rel_parts = fpath.relative_to(STUDIO_ROOT).parts
                    if any(part in excluded_dir_names or part.startswith(".") for part in rel_parts):
                        continue
                    if fpath.suffix.lower() in excluded_suffixes:
                        continue
                    arcname = fpath.relative_to(STUDIO_ROOT).as_posix()
                    zf.write(fpath, arcname=arcname)

        os.replace(tmp_zip, dst_zip)
    return dst_zip


# ---------------------------------------------------------------------------
# Pydantic Request Schemas
# ---------------------------------------------------------------------------


_FALLBACK_FACTION_TEAM_PRESETS: dict[str, dict[str, Any]] = {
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


def _extract_four_views_from_preflight(
    img: Image.Image,
    pf: "PreflightOptions",
    *,
    view_offsets: Any = None,
    use_pf_offsets: bool = True,
    auto_align_fb: bool | None = None,
    quality: str = "bake",
) -> Any:
    """Invoke engine.preflight.extract_four_views cleanly forwarding auto_align_fb if supported."""
    kwargs: dict[str, Any] = {
        "side_nose": pf.side_nose,
        "view_offsets": pf.view_offsets if use_pf_offsets else view_offsets,
        "clean_bg": pf.clean_bg,
        "clean_elevation_holes": pf.clean_elevation_holes,
        "quality": quality,
    }
    eff_auto_align = bool(pf.auto_align_fb) if auto_align_fb is None else bool(auto_align_fb)
    if use_pf_offsets and "auto_align_fb" in inspect.signature(engine_preflight.extract_four_views).parameters:
        kwargs["auto_align_fb"] = eff_auto_align
    return engine_preflight.extract_four_views(img, **kwargs)


class PreflightOptions(BaseModel):
    model_config = ConfigDict(extra="allow")

    clean_bg: bool = False
    clean_elevation_holes: bool = True
    side_nose: str = "left"
    view_offsets: list[list[int]] | None = None
    auto_align_fb: bool = False


class InspectViewsRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    source_path: str | None = None
    asset_id: str | None = None
    preflight: PreflightOptions = Field(default_factory=PreflightOptions)
    pipeline_preset: dict[str, Any] | None = None


class AutoAlignRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    source_path: str | None = None
    asset_id: str | None = None
    preflight: PreflightOptions = Field(default_factory=PreflightOptions)
    max_shift: int = 8


class SuggestCavityRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    source_path: str | None = None
    asset_id: str | None = None
    preflight: PreflightOptions = Field(default_factory=PreflightOptions)
    contrast_delta: float = 0.22
    enclosure_min: float = 0.65
    relief_max_area_ratio: float = 0.25


class AutoFitSplitRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    source_path: str | None = None
    asset_id: str | None = None
    template: str = "defense_turret"
    pipeline_preset: dict[str, Any] = Field(default_factory=dict)
    asset_overrides: dict[str, Any] | None = None


class BuildPreviewRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    source_path: str | None = None
    asset_id: str | None = None
    pipeline_preset: dict[str, Any] = Field(default_factory=dict)
    asset_overrides: dict[str, Any] | None = None
    quality: str = "draft"
    include_maps: dict[str, bool] | None = None


class RawSliceBundleRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    build_token: str | None = None
    z: int = 0
    fallback_build_req: BuildPreviewRequest | None = None


class SlicePatchResolveRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    slice_patches: dict[str, Any] | None = None
    action: str = "shift"  # "shift" | "rescale" | "migrate_z"
    dx: int = 0
    dy: int = 0
    new_w: int | None = None
    new_d: int | None = None
    new_z: int | None = None
    new_sig: dict[str, Any] | None = None


class ExportRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    asset_id: str
    source_path: str | None = None
    pipeline_preset: dict[str, Any] = Field(default_factory=dict)
    asset_overrides: dict[str, Any] | None = None
    include_maps: dict[str, bool] | None = None
    include_runtime: bool = True
    include_godot_adapter: bool = True
    export_format: str = "dual"
    precompute_df: str = "auto"


class ProjectSaveRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    version: int = 2
    asset_id: str
    source_path: str | None = ""
    pipeline_preset: dict[str, Any] = Field(default_factory=dict)
    asset_overrides: dict[str, Any] = Field(default_factory=dict)


class BatchRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    faction_or_ids: str | list[Any] = "ALL"
    pipeline_preset: dict[str, Any] = Field(default_factory=dict)
    respect_asset_overrides: bool = True
    include_maps: dict[str, bool] | None = None
    include_godot_adapter: bool = True


class CustomPresetSaveRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    preset_id: str | None = None
    name: str
    base_category: str = "building"
    settings: dict[str, Any] = Field(default_factory=dict)


class DefaultPresetRequest(BaseModel):
    preset_id: str | None = None


class KitbashSaveRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    item_id: str | None = None
    name: str
    layer: dict[str, Any]
    sockets: list[dict[str, Any]] = Field(default_factory=list)
    recoil: dict[str, Any] | None = None


class CustomPaletteSaveRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    palette_id: str | None = None
    name: str
    colors: list[str] | str


class PaletteExtractRequest(BaseModel):
    model_config = ConfigDict(extra="allow")

    asset_id: str | None = None
    source_path: str | None = None
    pipeline_preset: dict[str, Any] | None = None
    asset_overrides: dict[str, Any] | None = None
    num_colors: int = 16


# ---------------------------------------------------------------------------
# API Endpoints (1..17)
# ---------------------------------------------------------------------------


@app.get("/api/health")
def api_health() -> dict[str, Any]:
    items = _scan_library()
    return {
        "ok": True,
        "version": f"v{APP_VERSION}",
        "numpy_version": np.__version__,
        "library_count": len(items),
    }


@app.get("/api/presets")
def api_presets() -> dict[str, Any]:
    faction_teams = getattr(
        engine_presets, "FACTION_TEAM_PRESETS", _FALLBACK_FACTION_TEAM_PRESETS
    )
    store = engine_presets.load_user_presets_store()
    return {
        "presets": _to_jsonable(engine_presets.get_all_presets()),
        "default_preset_id": store.get("default_preset_id"),
        "quick_splits": _to_jsonable(engine_presets.QUICK_SPLIT_TEMPLATES),
        "faction_teams": _to_jsonable(faction_teams),
    }


@app.post("/api/presets/custom")
def api_save_custom_preset(req: CustomPresetSaveRequest) -> dict[str, Any]:
    _assert_strict_json(
        {
            "name": req.name,
            "settings": req.settings,
            "base_category": req.base_category,
            "preset_id": req.preset_id,
        },
        label="Preset payload",
    )
    try:
        saved = engine_presets.save_user_preset(
            name=req.name,
            settings=req.settings,
            base_category=req.base_category,
            preset_id=req.preset_id,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    store = engine_presets.load_user_presets_store()
    return {
        "status": "ok",
        "preset": _to_jsonable(saved),
        "presets": _to_jsonable(engine_presets.get_all_presets()),
        "default_preset_id": store.get("default_preset_id"),
    }


@app.delete("/api/presets/custom/{preset_id}")
def api_delete_custom_preset(preset_id: str) -> dict[str, Any]:
    try:
        deleted = engine_presets.delete_user_preset(preset_id)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if not deleted:
        raise HTTPException(status_code=404, detail=f"Custom preset not found: {preset_id}")
    store = engine_presets.load_user_presets_store()
    return {
        "status": "ok",
        "deleted": preset_id,
        "presets": _to_jsonable(engine_presets.get_all_presets()),
        "default_preset_id": store.get("default_preset_id"),
    }


@app.post("/api/presets/default")
def api_set_default_preset(req: DefaultPresetRequest) -> dict[str, Any]:
    try:
        active = engine_presets.set_default_user_preset(req.preset_id)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return {
        "status": "ok",
        "default_preset_id": active,
    }


@app.get("/api/kitbash")
def api_list_kitbash() -> dict[str, Any]:
    return {"items": _to_jsonable(engine_kitbash.list_kitbash_items())}


@app.post("/api/kitbash")
def api_save_kitbash(req: KitbashSaveRequest) -> dict[str, Any]:
    _assert_strict_json(
        {
            "name": req.name,
            "layer": req.layer,
            "sockets": req.sockets,
            "recoil": req.recoil,
            "item_id": req.item_id,
        },
        label="Kitbash payload",
    )
    try:
        item = engine_kitbash.save_kitbash_item(
            name=req.name,
            layer=req.layer,
            sockets=req.sockets,
            recoil=req.recoil,
            item_id=req.item_id,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return {
        "status": "ok",
        "item": _to_jsonable(item),
        "items": _to_jsonable(engine_kitbash.list_kitbash_items()),
    }


@app.delete("/api/kitbash/{item_id}")
def api_delete_kitbash(item_id: str) -> dict[str, Any]:
    deleted = engine_kitbash.delete_kitbash_item(item_id)
    if not deleted:
        raise HTTPException(status_code=404, detail=f"Kitbash item not found: {item_id}")
    return {
        "status": "ok",
        "deleted": item_id,
        "items": _to_jsonable(engine_kitbash.list_kitbash_items()),
    }


@app.get("/api/palettes")
def api_list_palettes() -> dict[str, Any]:
    return {"palettes": _to_jsonable(engine_palette.get_all_palettes())}


@app.post("/api/palettes/custom")
def api_save_custom_palette(req: CustomPaletteSaveRequest) -> dict[str, Any]:
    _assert_strict_json(
        {
            "name": req.name,
            "colors": req.colors,
            "palette_id": req.palette_id,
        },
        label="Palette payload",
    )
    try:
        saved = engine_palette.save_user_palette(
            name=req.name,
            colors=req.colors,
            palette_id=req.palette_id,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    return {
        "status": "ok",
        "palette": _to_jsonable(saved),
        "palettes": _to_jsonable(engine_palette.get_all_palettes()),
    }


@app.delete("/api/palettes/custom/{palette_id}")
def api_delete_custom_palette(palette_id: str) -> dict[str, Any]:
    try:
        deleted = engine_palette.delete_user_palette(palette_id)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if not deleted:
        raise HTTPException(status_code=404, detail=f"Custom palette not found: {palette_id}")
    return {
        "status": "ok",
        "deleted": palette_id,
        "palettes": _to_jsonable(engine_palette.get_all_palettes()),
    }


@app.post("/api/palettes/extract")
def api_extract_palette(req: PaletteExtractRequest) -> dict[str, Any]:
    overrides = req.asset_overrides or {}
    sculta_session = _resolve_sculta_session(asset_id=req.asset_id, source_path=req.source_path)

    try:
        if sculta_session is not None:
            partial_preset = dict(req.pipeline_preset or {})
            if not partial_preset.get("category"):
                partial_preset["category"] = _detect_default_category(
                    sculta_session["bundle_dir"].name, category_group="sculta3d"
                )
            preset = _merge_preset(partial_preset, asset_id=sculta_session["asset_id"])
            preset["palette_lock_enabled"] = False
            res = engine_pipeline.run_sculta_bundle_pipeline(
                sculta_session["bundle_dir"],
                pipeline_preset=preset,
                asset_overrides=overrides,
                quality="bake",
                glb_path=sculta_session.get("glb_path"),
                texture_sheet=sculta_session.get("texture_sheet"),
                metadata=sculta_session.get("metadata"),
                resolve_asset_fn=_resolve_layer_asset,
            )
        else:
            src_path = _resolve_source_path(req.source_path, req.asset_id)
            preset = _merge_preset(req.pipeline_preset, asset_id=req.asset_id)
            preset["palette_lock_enabled"] = False
            if _is_vox_path(src_path):
                res = engine_pipeline.run_vox_pipeline(
                    str(src_path),
                    pipeline_preset=preset,
                    asset_overrides=overrides,
                    quality="bake",
                    resolve_asset_fn=_resolve_layer_asset,
                )
            else:
                res = engine_pipeline.run_pipeline(
                    str(src_path),
                    pipeline_preset=preset,
                    asset_overrides=overrides,
                    quality="bake",
                    resolve_asset_fn=_resolve_layer_asset,
                )
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Palette extraction failed: {exc}") from exc

    rgb_chunks: list[np.ndarray] = []
    em_chunks: list[np.ndarray] = []
    tm_chunks: list[np.ndarray] = []
    for part in res.get("baked_parts") or []:
        occ = part.color[..., 3] >= 128
        if not occ.any():
            continue
        rgb_chunks.append(part.color[occ, :3])
        em_chunks.append(part.emissive[occ, 3].astype(np.float32) / np.float32(255.0))
        tm_chunks.append(part.team_mask[occ, 3].astype(np.float32) / np.float32(255.0))

    if not rgb_chunks:
        colors: list[str] = []
    else:
        pts_u8 = np.concatenate(rgb_chunks, axis=0)
        em_pts = np.concatenate(em_chunks, axis=0)
        tm_pts = np.concatenate(tm_chunks, axis=0)
        k_req = max(2, min(64, int(req.num_colors or 16)))
        colors = engine_palette.extract_palette_oklab_kmeans(
            pts_u8,
            em_pts=em_pts,
            tm_pts=tm_pts,
            k=k_req,
        )

    return {
        "status": "ok",
        "colors": colors,
        "count": len(colors),
    }


@app.get("/api/library")
def api_library(
    faction: str | None = Query(default=None),
    category_group: str | None = Query(default=None),
    q: str | None = Query(default=None),
) -> dict[str, Any]:
    items = _scan_library()
    if faction and faction.upper() != "ALL":
        f_up = faction.upper()
        items = [it for it in items if it["faction"].upper() == f_up]
    if category_group and category_group.lower() != "all":
        cg_low = category_group.strip().lower()
        items = [it for it in items if str(it.get("category_group", "")).lower() == cg_low]
    if q:
        q_low = q.strip().lower()
        items = [
            it
            for it in items
            if q_low in it["asset_id"].lower() or q_low in it["name"].lower()
        ]
    return {"items": items}


@app.get("/api/asset-image")
def api_asset_image(
    asset_id: str | None = Query(default=None),
    path: str | None = Query(default=None),
    views: bool = Query(default=False),
    mode: str | None = Query(default=None),
) -> Response:
    target: Path | None = None
    if (asset_id and "\x00" in asset_id) or (path and "\x00" in path):
        raise HTTPException(status_code=400, detail="Malformed path or asset_id: null byte not allowed")
    if asset_id:
        item = _find_library_item(asset_id)
        if item is not None:
            target = Path(item["source_path"]).resolve()
        else:
            sess = _resolve_sculta_session(asset_id=asset_id)
            if sess is not None and sess.get("thumb_path") is not None:
                target = Path(sess["thumb_path"]).resolve()
            else:
                raise HTTPException(status_code=404, detail=f"Asset not found: {asset_id}")
    elif path:
        cand = Path(path).expanduser().resolve()
        if not any(_is_within(cand, root) for root in _allowed_asset_image_roots()):
            raise HTTPException(status_code=403, detail="Requested image path is not in allowed directories")
        target = cand
    else:
        raise HTTPException(status_code=400, detail="Provide asset_id or path")

    if not target.is_file():
        raise HTTPException(status_code=404, detail="Image file not found")

    if _is_vox_path(target):
        try:
            want_views = bool(views) or str(mode or "").strip().lower() in (
                "views",
                "four_view",
                "4view",
            )
            if want_views:
                vox_data = engine_vox.load_vox_volume(target, max_dim=224)
                strip_img = engine_vox.synthesize_four_view_strip(vox_data["view_bundle"])
                buf = io.BytesIO()
                strip_img.save(buf, format="PNG")
                return Response(content=buf.getvalue(), media_type="image/png")
            thumb_path = _get_or_render_vox_thumbnail(target, size=160)
            return FileResponse(thumb_path, media_type="image/png")
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Invalid .vox file: {exc}") from exc

    if target.suffix.lower() == ".png":
        return FileResponse(target, media_type="image/png")

    try:
        with engine_image_safety.open_image_safe(target) as img:
            buf = io.BytesIO()
            img.convert("RGBA").save(buf, format="PNG")
            return Response(content=buf.getvalue(), media_type="image/png")
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid image file: {exc}") from exc


@app.post("/api/upload")
@app.post("/api/upload-layer")
async def api_upload(file: UploadFile = File(...)) -> dict[str, Any]:
    orig_name = Path(file.filename or "sheet.png").name
    ext = Path(orig_name).suffix.lower() or ".png"
    allowed_exts = ALLOWED_UPLOAD_EXTS | ALLOWED_VOX_EXTS
    if ext not in allowed_exts:
        raise HTTPException(status_code=400, detail=f"Unsupported file type: {ext}")

    safe_stem = _sanitize_id(Path(orig_name).stem, fallback=f"upload_{uuid.uuid4().hex[:6]}")
    safe_name = f"{safe_stem}{ext}"
    raw_bytes = await _read_upload_capped(file, MAX_UPLOAD_BYTES)
    if not raw_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty")

    non_vox_ids = {
        it["asset_id"]
        for it in _scan_library()
        if it.get("asset_type") != "vox"
    }

    if ext in ALLOWED_VOX_EXTS:
        dest_path = (VOX_UPLOADS_DIR / safe_name).resolve()
        if not _is_within(dest_path, VOX_UPLOADS_DIR):
            raise HTTPException(status_code=400, detail="Invalid upload filename")
        try:
            parsed_vox = engine_vox.parse_vox_file(raw_bytes)
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Could not decode uploaded .vox file: {exc}") from exc

        dest_path.write_bytes(raw_bytes)
        try:
            _get_or_render_vox_thumbnail(dest_path, size=160)
        except Exception as exc:
            dest_path.unlink(missing_ok=True)
            raise HTTPException(status_code=400, detail=f"Failed to render .vox thumbnail: {exc}") from exc

        orig_W, orig_D, orig_H = parsed_vox["orig_size"]
        asset_id = f"vox_{safe_stem}" if safe_stem in non_vox_ids else safe_stem
        return {
            "asset_id": asset_id,
            "name": _format_asset_name(safe_stem),
            "source_path": str(dest_path),
            "asset_type": "vox",
            "source_kind": "vox_3d",
            "category_group": "vox",
            "faction": "VOX",
            "width": int(orig_W),
            "height": int(orig_D),
            "orig_size": [int(orig_W), int(orig_D), int(orig_H)],
            "inspect": {
                "needs_bg_clean": False,
                "is_vox": True,
                "orig_size": [int(orig_W), int(orig_D), int(orig_H)],
            },
            "thumb_url": f"/api/asset-image?asset_id={quote(asset_id)}",
        }

    dest_path = (UPLOADS_DIR / safe_name).resolve()
    if not _is_within(dest_path, UPLOADS_DIR):
        raise HTTPException(status_code=400, detail="Invalid upload filename")

    try:
        with engine_image_safety.open_image_safe(io.BytesIO(raw_bytes)) as img:
            img.load()
            img_w, img_h = int(img.width), int(img.height)
            inspect_info = engine_preflight.inspect_sheet(img)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Could not decode uploaded image: {exc}") from exc

    dest_path.write_bytes(raw_bytes)

    builtin_ids = {
        sub.name
        for _, d in FACTION_SHEET_DIRS
        if d.is_dir()
        for sub in d.iterdir()
        if sub.is_dir() and (sub / "views.png").is_file()
    }
    asset_id = f"upload_{safe_stem}" if safe_stem in builtin_ids else safe_stem

    return {
        "asset_id": asset_id,
        "name": _format_asset_name(safe_stem),
        "source_path": str(dest_path),
        "asset_type": "sheet",
        "source_kind": "four_view",
        "width": img_w,
        "height": img_h,
        "inspect": _to_jsonable(inspect_info),
        "thumb_url": f"/api/asset-image?asset_id={quote(asset_id)}",
    }


@app.post("/api/inspect-views")
def api_inspect_views(req: InspectViewsRequest) -> dict[str, Any]:
    src_path = _resolve_source_path(req.source_path, req.asset_id)
    pf = req.preflight
    if "auto_align_fb" in pf.model_fields_set:
        eff_auto_align = bool(pf.auto_align_fb)
    elif isinstance(req.pipeline_preset, dict) and "auto_align_fb" in req.pipeline_preset:
        eff_auto_align = bool(req.pipeline_preset.get("auto_align_fb", False))
    else:
        eff_auto_align = bool(pf.auto_align_fb)

    try:
        if _is_vox_path(src_path):
            vox_data = engine_vox.load_vox_volume(
                src_path,
                target_footprint_px=0,
                quality="bake",
                mirror_x=False,
                max_dim=224,
            )
            vb = vox_data["view_bundle"]
        else:
            with engine_image_safety.open_image_safe(src_path) as img:
                vb = _extract_four_views_from_preflight(
                    img,
                    pf,
                    use_pf_offsets=True,
                    auto_align_fb=eff_auto_align,
                    quality="bake",
                )
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Failed to extract four views: {exc}") from exc

    views_b64 = {
        name: _rgba_array_to_data_url(vb.views[idx], compress_level=1)
        for idx, name in enumerate(VIEW_ORDER)
    }

    return {
        "W": int(vb.W),
        "D": int(vb.D),
        "H": int(vb.H),
        "orig_W": int(vb.orig_W),
        "orig_D": int(vb.orig_D),
        "orig_H": int(vb.orig_H),
        "had_bg": bool(vb.had_bg),
        "views_b64": views_b64,
    }


@app.post("/api/auto-align")
def api_auto_align(req: AutoAlignRequest) -> dict[str, Any]:
    src_path = _resolve_source_path(req.source_path, req.asset_id)
    pf = req.preflight

    suggest_fn = getattr(engine_preflight, "suggest_fb_alignment", None)
    if suggest_fn is None:
        raise HTTPException(
            status_code=501,
            detail="Auto-align helper engine.preflight.suggest_fb_alignment is not available",
        )

    max_shift = max(1, min(32, int(req.max_shift)))
    try:
        with engine_image_safety.open_image_safe(src_path) as img:
            vb = _extract_four_views_from_preflight(
                img, pf, view_offsets=None, use_pf_offsets=False, quality="bake"
            )
        sig = inspect.signature(suggest_fn)
        if "max_shift" in sig.parameters:
            res = suggest_fn(vb, max_shift=max_shift)
        else:
            res = suggest_fn(vb)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Auto-align failed: {exc}") from exc

    return {
        "back_dx": int(res.get("back_dx", 0)),
        "back_dy": int(res.get("back_dy", 0)),
        "iou_before": float(res.get("iou_before", 0.0)),
        "iou_after": float(res.get("iou_after", 0.0)),
        "view_offsets": _to_jsonable(
            res.get("view_offsets", [[0, 0], [0, 0], [0, 0], [0, 0]])
        ),
    }


@app.post("/api/suggest-cavity")
def api_suggest_cavity(req: SuggestCavityRequest) -> dict[str, Any]:
    src_path = _resolve_source_path(req.source_path, req.asset_id)
    pf = req.preflight

    try:
        if _is_vox_path(src_path):
            vb = engine_vox.load_vox_volume(src_path, max_dim=224)["view_bundle"]
        else:
            with engine_image_safety.open_image_safe(src_path) as img:
                vb = _extract_four_views_from_preflight(img, pf, use_pf_offsets=True, quality="bake")
        masks = engine_cavity.suggest_cavity_masks(
            vb,
            contrast_delta=float(req.contrast_delta),
            enclosure_min=float(req.enclosure_min),
            relief_max_area_ratio=float(req.relief_max_area_ratio),
        )
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Cavity suggestion failed: {exc}") from exc

    masks_b64: dict[str, str] = {}
    flagged_per_view: dict[str, int] = {}
    total_flagged = 0

    for name in VIEW_ORDER:
        m = masks.get(name)
        if m is None:
            idx = VIEW_ORDER.index(name)
            vh, vw = vb.views[idx].shape[:2]
            m = np.zeros((vh, vw), dtype=np.int8)
        masks_b64[name] = _encode_cavity_mask_png(m)
        cnt = int(np.count_nonzero(np.asarray(m) > 0))
        flagged_per_view[name] = cnt
        total_flagged += cnt

    return {
        "masks_b64": masks_b64,
        "stats": {
            "flagged_pixels_per_view": flagged_per_view,
            "total_flagged": total_flagged,
        },
    }


@app.post("/api/auto-fit-split")
def api_auto_fit_split(req: AutoFitSplitRequest) -> dict[str, Any]:
    src_path = _resolve_source_path(req.source_path, req.asset_id)
    template = str(req.template or "defense_turret").strip().lower()
    if template not in engine_splitter.AUTO_FIT_TEMPLATES:
        raise HTTPException(
            status_code=400,
            detail=f"Unsupported auto-fit template: {template}. Expected one of {list(engine_splitter.AUTO_FIT_TEMPLATES)}",
        )

    preset = _merge_preset(req.pipeline_preset, asset_id=req.asset_id)
    raw_overrides = req.asset_overrides if isinstance(req.asset_overrides, dict) else {}
    overrides = engine_project.normalize_asset_overrides(raw_overrides)
    pf_norm = overrides["preflight"]
    pf_raw = raw_overrides.get("preflight") if isinstance(raw_overrides.get("preflight"), dict) else {}

    side_nose = str(pf_raw.get("side_nose", preset.get("side_nose", pf_norm["side_nose"]))).lower()
    clean_bg = bool(pf_norm["clean_bg"])
    clean_elevation_holes = bool(pf_norm["clean_elevation_holes"])
    view_offsets = pf_norm["view_offsets"]
    auto_align_fb = bool(pf_raw.get("auto_align_fb", preset.get("auto_align_fb", False)))

    try:
        if _is_vox_path(src_path):
            vox_data = engine_vox.load_vox_volume(src_path, max_dim=224)
            vb = vox_data["view_bundle"]
            thin_mask = engine_carver.compute_thin_protection_mask(
                vox_data["occ"], thin_protect_px=int(preset.get("thin_protect_px", 3))
            )
            vol = engine_types.VoxelVolume(
                occ=vox_data["occ"],
                thin_mask=thin_mask,
                view_bundle=vb,
                z_height_px=int(vb.H),
            )
        else:
            with engine_image_safety.open_image_safe(src_path) as img:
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
        parts, detected = engine_splitter.suggest_auto_fit_parts(vol, template=template)
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Auto-fit split failed: {exc}") from exc

    return {
        "template": template,
        "parts": _to_jsonable(parts),
        "detected": _to_jsonable(detected),
    }


def _store_raw_volume_cache(
    res: dict[str, Any],
    preset: dict[str, Any],
    quality: str,
) -> tuple[str, dict[str, Any]]:
    """Store compact raw (occ, color_lit, color_unlit) snapshot in bounded LRU (max=3)."""
    vol = res.get("volume")
    vb = res["view_bundle"]
    full_maps = res.get("full_maps") or {}

    occ = np.asarray(vol.occ, dtype=bool)
    Z, D, W = occ.shape
    c_lit = np.asarray(full_maps.get("color_lit"), dtype=np.uint8)
    c_unlit = np.asarray(full_maps.get("color_unlit"), dtype=np.uint8)
    if c_lit.shape[:3] != (Z, D, W):
        c_lit = np.zeros((Z, D, W, 4), dtype=np.uint8)
    if c_unlit.shape[:3] != (Z, D, W):
        c_unlit = c_lit.copy()

    occ_zs = np.where(occ.any(axis=(1, 2)))[0]
    if occ_zs.size > 0:
        occ_min_z = int(occ_zs[0])
        occ_max_z = int(occ_zs[-1])
    else:
        occ_min_z = 0
        occ_max_z = 0

    base_z_start = int(res.get("base_z_start", 0) or 0)
    preflight_sig = _to_jsonable(res.get("preflight_sig"))
    patch_status = _to_jsonable(res.get("patch_status") or {"state": "none", "delta_xy": [0, 0]})
    source_mode = str(res.get("source_mode") or "four_view")
    scale_used = float(res.get("scale_used") or getattr(vb, "scale_used", 1.0) or 1.0)

    token = uuid.uuid4().hex[:16]
    entry = {
        "build_token": token,
        "occ": occ.copy(),
        "color_lit": c_lit.copy(),
        "color_unlit": c_unlit.copy(),
        "working_size": [int(W), int(D), int(getattr(vb, "H", Z))],
        "canonical_size": [int(vb.orig_W), int(vb.orig_D), int(vb.orig_H)],
        "scale_used": round(scale_used, 6),
        "z_count": int(Z),
        "base_z_start": base_z_start,
        "occupied_min_z": occ_min_z,
        "occupied_max_z": occ_max_z,
        "preflight_sig": preflight_sig,
        "patch_status": patch_status,
        "source_mode": source_mode,
        "quality_used": str(quality),
    }

    with _RAW_SLICE_CACHE_LOCK:
        _RAW_SLICE_CACHE[token] = entry
        _RAW_SLICE_CACHE.move_to_end(token)
        while len(_RAW_SLICE_CACHE) > _RAW_SLICE_CACHE_MAX:
            _RAW_SLICE_CACHE.popitem(last=False)

    meta = {
        "build_token": token,
        "preflight_sig": preflight_sig,
        "patch_status": patch_status,
        "main_volume_z": {
            "base_z_start": base_z_start,
            "z_count": int(Z),
            "occupied_min_z": occ_min_z,
            "occupied_max_z": occ_max_z,
        },
    }
    return token, meta


def _encode_raw_slice_png_b64(occ_2d: np.ndarray, rgba_2d: np.ndarray) -> str:
    """Encode a 2D slice RGBA PNG where alpha is 255 strictly iff `occ_2d` is True."""
    h, w = occ_2d.shape[:2]
    out = np.zeros((h, w, 4), dtype=np.uint8)
    if occ_2d.any():
        out[occ_2d, :3] = rgba_2d[occ_2d, :3]
        out[occ_2d, 3] = 255
    buf = io.BytesIO()
    Image.fromarray(out, mode="RGBA").save(buf, format="PNG")
    return f"data:image/png;base64,{base64.b64encode(buf.getvalue()).decode('ascii')}"


def _encode_mask_overlay_png_b64(mask_2d: np.ndarray, rgba_color: tuple[int, int, int, int]) -> str | None:
    if not mask_2d.any():
        return None
    h, w = mask_2d.shape[:2]
    out = np.zeros((h, w, 4), dtype=np.uint8)
    out[mask_2d] = rgba_color
    buf = io.BytesIO()
    Image.fromarray(out, mode="RGBA").save(buf, format="PNG")
    return f"data:image/png;base64,{base64.b64encode(buf.getvalue()).decode('ascii')}"


def _compute_thin_wall_1px_2d(occ_2d: np.ndarray, hollow_2d: np.ndarray) -> np.ndarray:
    """Return occupied voxels forming 1px walls separating enclosed hollow interior from exterior."""
    if not occ_2d.any() or not hollow_2d.any():
        return np.zeros_like(occ_2d, dtype=bool)
    exterior = (~occ_2d) & (~hollow_2d)

    def _dilate4(m: np.ndarray) -> np.ndarray:
        out = m.copy()
        if m.shape[0] > 1:
            out[1:, :] |= m[:-1, :]
            out[:-1, :] |= m[1:, :]
        if m.shape[1] > 1:
            out[:, 1:] |= m[:, :-1]
            out[:, :-1] |= m[:, 1:]
        return out

    return occ_2d & _dilate4(hollow_2d) & _dilate4(exterior)


def _format_preview_response(
    res: dict[str, Any],
    preset: dict[str, Any],
    quality: str,
    elapsed_ms: float,
    *,
    asset_id: str | None = None,
    source_path: str | None = None,
    bundle_dir: str | None = None,
) -> dict[str, Any]:
    """Pack BakedPart preview atlases into the exact JSON payload expected by Studio frontend."""
    vb = res["view_bundle"]
    baked_parts = res["baked_parts"]
    atlas_metrics = _to_jsonable(res.get("atlas_metrics", {}))

    preview_padding = int(preset.get("cell_padding", 1))
    max_tex = int(preset.get("max_tex_size", 4096))

    parts_out: list[dict[str, Any]] = []
    for part in baked_parts:
        slice_count = int(part.color.shape[0])
        slice_h = int(part.color.shape[1]) if part.color.ndim >= 3 else 0
        slice_w = int(part.color.shape[2]) if part.color.ndim >= 3 else 0

        color_url, cols, rows, pad = _pack_part_preview_atlas(
            part.color, max_tex_size=max_tex, cell_padding=preview_padding, hard_alpha=True
        )
        normal_url, _, _, _ = _pack_part_preview_atlas(
            part.normal, max_tex_size=max_tex, cell_padding=preview_padding, hard_alpha=True
        )
        emissive_url, _, _, _ = _pack_part_preview_atlas(
            part.emissive, max_tex_size=max_tex, cell_padding=preview_padding, hard_alpha=False
        )
        team_url, _, _, _ = _pack_part_preview_atlas(
            part.team_mask, max_tex_size=max_tex, cell_padding=preview_padding, hard_alpha=False
        )

        fc = max(1, int(getattr(part, "frame_count", 1) or 1))
        spf = int(getattr(part, "slices_per_frame", 0) or 0)
        if spf <= 0:
            spf = slice_count // fc
        raw_parent = getattr(part, "parent_id", None)
        raw_anchor = getattr(part, "local_anchor_xy", (0.0, 0.0)) or (0.0, 0.0)
        part_motion = engine_types.motion_spec_to_dict(
            engine_types.motion_spec_from_dict(
                getattr(part, "motion", None),
                legacy_motion_type=str(part.motion_type),
            )
        )

        raw_grid = getattr(part, "grid_size", None)
        if isinstance(raw_grid, (tuple, list)) and len(raw_grid) >= 2 and int(raw_grid[0]) > 0 and int(raw_grid[1]) > 0:
            gw, gd = int(raw_grid[0]), int(raw_grid[1])
        else:
            gw, gd = int(vb.W), int(vb.D)
        raw_z_base = getattr(part, "z_base_local", 0.0)
        z_base_val = 0.0 if raw_z_base is None else float(raw_z_base)

        part_entry: dict[str, Any] = {
            "id": str(part.id),
            "name": str(part.name),
            "motion_type": str(part.motion_type),
            "parent_id": None if raw_parent is None else str(raw_parent),
            "local_anchor_xy": [float(raw_anchor[0]), float(raw_anchor[1])],
            "motion": part_motion,
            "frame_count": fc,
            "slices_per_frame": spf,
            "source_kind": str(getattr(part, "source_kind", "cut_part") or "cut_part"),
            "base_yaw_deg": float(getattr(part, "base_yaw_deg", 0.0) or 0.0),
            "slice_w": slice_w,
            "slice_h": slice_h,
            "slice_count": slice_count,
            "z_start": int(part.z_start),
            "z_end": int(part.z_end),
            "z_offset": int(part.z_offset),
            "pivot_xy": [float(part.pivot_xy[0]), float(part.pivot_xy[1])],
            "attach_offset_xy": [
                float(part.attach_offset_xy[0]),
                float(part.attach_offset_xy[1]),
            ],
            "tight_box_xy": [int(v) for v in part.tight_box_xy],
            "grid_size": [int(gw), int(gd)],
            "baked_layer_scale": round(float(getattr(part, "baked_layer_scale", 1.0) or 1.0), 4),
            "pivot_z_local": (
                round(float(part.pivot_z_local), 4)
                if getattr(part, "pivot_z_local", None) is not None
                else round(float(spf) * 0.5, 4)
            ),
            "z_base_local": round(z_base_val, 4),
            "grid_cols": cols,
            "grid_rows": rows,
            "cell_padding": pad,
            "color_url": color_url,
            "normal_url": normal_url,
            "emissive_url": emissive_url,
            "team_url": team_url,
        }
        part_transform = getattr(part, "transform", None)
        if part_transform is not None:
            part_entry["transform"] = _to_jsonable(part_transform)
        parts_out.append(part_entry)

    base_slice_count = int(
        res.get("base_slice_count") or max(1, int(preset.get("slice_count", 36)))
    )
    z_scale = float(
        res.get("z_scale") if res.get("z_scale") is not None else preset.get("z_scale", 1.0)
    )
    canonical_dz = float(
        res.get("canonical_dz")
        if res.get("canonical_dz") is not None
        else (float(vb.H) * z_scale / float(max(1, base_slice_count)))
    )
    total_slices = int(
        res.get("total_slices")
        or max(
            [base_slice_count]
            + [
                int(p.z_offset)
                + (
                    int(getattr(p, "slices_per_frame", 0) or 0)
                    or (int(p.color.shape[0]) // max(1, int(getattr(p, "frame_count", 1) or 1)))
                )
                for p in baked_parts
            ]
        )
    )

    _, raw_meta = _store_raw_volume_cache(res, preset, quality)
    build_tok = str(raw_meta["build_token"])

    # Cache live Path B `.vsvox` binary keyed by build_token so viewer3d_gl.js can fetch immediately
    vsvox_url: str | None = None
    try:
        src_mode = str(res.get("source_mode") or "four_view").lower()
        has_underside = src_mode in ("vox", "sculta_3d", "glb")
        vsvox_payload = engine_vsvox.build_vsvox_from_baked_parts(
            baked_parts,
            vb,
            preset,
            precompute_df=False,  # WebGL2 runs <2ms 2-pass L∞ DF on load for smallest wire payload
            has_true_underside=has_underside,
        )
        with _VSVOX_CACHE_LOCK:
            _VSVOX_CACHE[build_tok] = vsvox_payload
            _VSVOX_CACHE.move_to_end(build_tok)
            while len(_VSVOX_CACHE) > _VSVOX_CACHE_MAX:
                _VSVOX_CACHE.popitem(last=False)
        vsvox_url = f"/api/vsvox/{build_tok}"
    except Exception:
        vsvox_url = None

    response_body: dict[str, Any] = {
        "timing_ms": elapsed_ms,
        "pipeline_ms": round(float(res.get("timing_ms", elapsed_ms)), 2),
        "quality_used": quality,
        "scale_used": float(vb.scale_used),
        "canonical_size": [int(vb.orig_W), int(vb.orig_D), int(vb.orig_H)],
        "orig_size": [int(vb.orig_W), int(vb.orig_D), int(vb.orig_H)],
        "working_size": [int(vb.W), int(vb.D), int(vb.H)],
        "canonical_dz": round(canonical_dz, 6),
        "slice_count": total_slices,
        "base_slice_count": base_slice_count,
        "z_scale": z_scale,
        "build_token": build_tok,
        "vsvox_url": vsvox_url,
        "preflight_sig": raw_meta["preflight_sig"],
        "patch_status": raw_meta["patch_status"],
        "main_volume_z": raw_meta["main_volume_z"],
        "palette_lock": _to_jsonable(engine_palette.resolve_palette_lock_metadata(preset)),
        "atlas_metrics": atlas_metrics,
        "parts": parts_out,
    }
    if asset_id:
        response_body["asset_id"] = asset_id
    if source_path is not None:
        response_body["source_path"] = source_path
    if bundle_dir is not None:
        response_body["bundle_dir"] = bundle_dir
    if res.get("source_mode"):
        response_body["source_mode"] = str(res["source_mode"])
    if res.get("mesh_stats") is not None:
        response_body["mesh_stats"] = _to_jsonable(res["mesh_stats"])

    return response_body


def _build_sculta_preview_cached(
    session: dict[str, Any],
    preset: dict[str, Any],
    overrides: dict[str, Any],
    quality: str,
    include_maps: dict[str, bool] | None = None,
) -> dict[str, Any]:
    """Run (or fetch from LRU cache) a Sculta 3D mesh voxelization preview build."""
    bdir = Path(session["bundle_dir"]).resolve()
    glb_p = Path(session["glb_path"]).resolve() if session.get("glb_path") else None
    tex_p = Path(session["texture_sheet"]).resolve() if session.get("texture_sheet") else None
    meta_dict = session.get("metadata")
    sig = _bundle_mtime_signature(bdir, glb_path=glb_p, texture_sheet=tex_p)
    layers_sig = _layers_mtime_signature(overrides.get("layers"))

    cache_payload = json.dumps(
        {
            "mode": "sculta_3d_glb",
            "bundle_dir": str(bdir),
            "sig": sig,
            "layers_sig": layers_sig,
            "metadata": meta_dict,
            "preset": preset,
            "overrides": overrides,
            "quality": quality,
            "include_maps": include_maps,
        },
        sort_keys=True,
        separators=(",", ":"),
        default=str,
    )
    cache_key = hashlib.sha256(cache_payload.encode("utf-8")).hexdigest()

    with _PREVIEW_CACHE_LOCK:
        cached = _PREVIEW_CACHE.get(cache_key)
        if cached is not None:
            _PREVIEW_CACHE.move_to_end(cache_key)
            return cached

    t0 = time.perf_counter()
    try:
        res = engine_pipeline.run_sculta_bundle_pipeline(
            bdir,
            pipeline_preset=preset,
            asset_overrides=overrides,
            quality=quality,
            include_maps=include_maps,
            glb_path=glb_p,
            texture_sheet=tex_p,
            metadata=meta_dict,
            resolve_asset_fn=_resolve_layer_asset,
        )
    except HTTPException:
        raise
    except (ValueError, EOFError, struct.error, OSError) as exc:
        raise HTTPException(status_code=400, detail=f"Invalid Sculta 3D bundle or mesh: {exc}") from exc
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Sculta 3D pipeline failed: {exc}") from exc

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    response_body = _format_preview_response(
        res,
        preset,
        quality,
        elapsed_ms,
        asset_id=str(session["asset_id"]),
        source_path=str(session.get("display_source_path") or bdir),
        bundle_dir=str(bdir),
    )

    with _PREVIEW_CACHE_LOCK:
        _PREVIEW_CACHE[cache_key] = response_body
        _PREVIEW_CACHE.move_to_end(cache_key)
        while len(_PREVIEW_CACHE) > _PREVIEW_CACHE_MAX:
            _PREVIEW_CACHE.popitem(last=False)

    return response_body


@app.post("/api/import-sculta-bundle")
async def api_import_sculta_bundle(request: Request) -> dict[str, Any]:
    """Import a Sculta 3D GLB + locked PBR texture bundle via JSON OR multipart/form-data.

    Caches the bundle under a fresh/canonical `asset_id` so subsequent `/api/build-preview`,
    `/api/preview`, and `/api/export` calls re-bake live from the 3D mesh.
    """
    content_type = (request.headers.get("content-type") or "").lower()

    if "multipart/form-data" in content_type:
        form = await request.form()
        try:
            glb_file = form.get("glb_file")
            texture_sheet = form.get("texture_sheet")
            if glb_file is None or not hasattr(glb_file, "read"):
                raise HTTPException(status_code=400, detail="Missing required file field 'glb_file'")
            if texture_sheet is None or not hasattr(texture_sheet, "read"):
                raise HTTPException(status_code=400, detail="Missing required file field 'texture_sheet'")

            glb_name = Path(getattr(glb_file, "filename", None) or "model.glb").name
            glb_ext = Path(glb_name).suffix.lower() or ".glb"
            if glb_ext not in ALLOWED_MESH_EXTS:
                raise HTTPException(status_code=400, detail=f"Unsupported mesh extension: {glb_ext} (expected .glb or .obj)")

            tex_name = Path(getattr(texture_sheet, "filename", None) or "views_hd.png").name
            tex_ext = Path(tex_name).suffix.lower() or ".png"
            if tex_ext not in ALLOWED_UPLOAD_EXTS:
                raise HTTPException(status_code=400, detail=f"Unsupported texture sheet extension: {tex_ext}")

            glb_bytes = await _read_upload_capped(glb_file, MAX_UPLOAD_BYTES)
            tex_bytes = await _read_upload_capped(texture_sheet, MAX_UPLOAD_BYTES)
            if not glb_bytes:
                raise HTTPException(status_code=400, detail="Uploaded glb_file is empty")
            if not tex_bytes:
                raise HTTPException(status_code=400, detail="Uploaded texture_sheet is empty")

            # Validate uploaded texture sheet decodes cleanly as an image
            try:
                with engine_image_safety.open_image_safe(io.BytesIO(tex_bytes)) as test_im:
                    test_im.load()
            except Exception as exc:
                raise HTTPException(status_code=400, detail=f"Could not decode texture_sheet image: {exc}") from exc

            meta_dict: dict[str, Any] | None = None
            meta_field = form.get("metadata_json")
            if meta_field is not None:
                if hasattr(meta_field, "read"):
                    raw_meta = (await _read_upload_capped(meta_field, MAX_UPLOAD_BYTES)).decode("utf-8", errors="replace").strip()
                else:
                    raw_meta = str(meta_field).strip()
                if raw_meta:
                    try:
                        parsed_meta = json.loads(raw_meta)
                        if isinstance(parsed_meta, dict):
                            meta_dict = parsed_meta
                    except Exception as exc:
                        raise HTTPException(status_code=400, detail=f"Invalid metadata_json: {exc}") from exc

            partial_preset: dict[str, Any] = {}
            preset_field = form.get("pipeline_preset_json") or form.get("pipeline_preset")
            if preset_field is not None:
                raw_pr = (
                    (await _read_upload_capped(preset_field, MAX_UPLOAD_BYTES)).decode("utf-8", errors="replace").strip()
                    if hasattr(preset_field, "read")
                    else str(preset_field).strip()
                )
                if raw_pr:
                    try:
                        parsed_pr = json.loads(raw_pr)
                        if isinstance(parsed_pr, dict):
                            partial_preset = parsed_pr
                    except Exception as exc:
                        raise HTTPException(status_code=400, detail=f"Invalid pipeline_preset_json: {exc}") from exc

            quality_val = str(form.get("quality") or "bake").strip().lower()
            quality = "draft" if quality_val == "draft" else "bake"

            req_aid = str(form.get("asset_id") or "").strip()
        finally:
            await form.close()

        base_stem = (
            req_aid
            or (str(meta_dict.get("asset_id") or "") if meta_dict else "")
            or Path(glb_name).stem
        )
        safe_stem = _sanitize_id(base_stem, fallback="sculta_upload")
        session_uid = uuid.uuid4().hex[:6]
        base_id = safe_stem if safe_stem.startswith("sculta_") else f"sculta_{safe_stem}"
        asset_id = f"{base_id}_{session_uid}"

        session_dir = (SCULTA_UPLOADS_DIR / _sanitize_id(asset_id, fallback=f"sculta_{session_uid}")).resolve()
        if not _is_within(session_dir, SCULTA_UPLOADS_DIR):
            raise HTTPException(status_code=400, detail="Invalid Sculta session directory")
        session_dir.mkdir(parents=True, exist_ok=True)
        try:
            glb_dest = session_dir / f"model{glb_ext}"
            tex_dest = session_dir / f"views_hd{tex_ext}"
            glb_dest.write_bytes(glb_bytes)
            tex_dest.write_bytes(tex_bytes)
            if meta_dict is not None:
                (session_dir / "part_metadata.json").write_text(
                    json.dumps(meta_dict, indent=2, ensure_ascii=False) + "\n",
                    encoding="utf-8",
                )

            session = _register_sculta_session(
                asset_id=asset_id,
                bundle_dir=session_dir,
                glb_path=glb_dest,
                texture_sheet=tex_dest,
                metadata=meta_dict,
            )
            default_cat = _detect_default_category(base_stem, category_group="sculta3d")
            if not partial_preset.get("category"):
                partial_preset = {**partial_preset, "category": default_cat}
            preset = _merge_preset(partial_preset, asset_id=asset_id)
            return _build_sculta_preview_cached(session, preset, overrides={}, quality=quality)
        except BaseException:
            shutil.rmtree(session_dir, ignore_errors=True)
            with _SCULTA_SESSIONS_LOCK:
                _SCULTA_SESSIONS.pop(asset_id, None)
            raise

    # JSON body path
    try:
        body = await request.json()
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid JSON request body: {exc}") from exc

    if not isinstance(body, dict):
        raise HTTPException(status_code=400, detail="Expected JSON object body")

    raw_bundle_dir = body.get("bundle_dir") or body.get("source_path")
    req_aid = body.get("asset_id")
    if not raw_bundle_dir and req_aid:
        lib_item = _find_library_item(str(req_aid))
        if lib_item and lib_item.get("bundle_dir"):
            raw_bundle_dir = lib_item["bundle_dir"]

    if not raw_bundle_dir:
        raise HTTPException(status_code=400, detail="bundle_dir is required")
    if "\x00" in str(raw_bundle_dir) or (req_aid is not None and "\x00" in str(req_aid)):
        raise HTTPException(status_code=400, detail="Malformed bundle_dir or asset_id: null byte not allowed")

    bdir = Path(str(raw_bundle_dir)).expanduser()
    if not bdir.is_absolute():
        cand_s = (STUDIO_ROOT / bdir).resolve()
        cand_p = (LIBRARY_PARENT / bdir).resolve()
        bdir = cand_s if cand_s.exists() else cand_p
    else:
        bdir = bdir.resolve()

    if not any(_is_within(bdir, r) for r in _allowed_processing_roots()):
        raise HTTPException(status_code=403, detail="bundle_dir is outside allowed directories")
    if not _is_sculta_bundle_dir(bdir):
        raise HTTPException(status_code=404, detail=f"Valid Sculta 3D bundle not found at: {raw_bundle_dir}")

    raw_id = _sanitize_id(str(req_aid or bdir.name), fallback="sculta_asset")
    asset_id = raw_id if raw_id.startswith("sculta_") else f"sculta_{raw_id}"
    session = _register_sculta_session(asset_id=asset_id, bundle_dir=bdir)

    partial_preset = body.get("pipeline_preset") if isinstance(body.get("pipeline_preset"), dict) else {}
    if not partial_preset.get("category"):
        default_cat = _detect_default_category(bdir.name, category_group="sculta3d")
        partial_preset = {**partial_preset, "category": default_cat}
    preset = _merge_preset(partial_preset, asset_id=asset_id)
    overrides = body.get("asset_overrides") if isinstance(body.get("asset_overrides"), dict) else {}
    quality = "draft" if str(body.get("quality", "bake")).lower() == "draft" else "bake"
    include_maps = body.get("include_maps") if isinstance(body.get("include_maps"), dict) else None

    return _build_sculta_preview_cached(
        session,
        preset,
        overrides=overrides,
        quality=quality,
        include_maps=include_maps,
    )


@app.post("/api/build-preview")
@app.post("/api/preview")
def api_build_preview(req: BuildPreviewRequest) -> dict[str, Any]:
    quality = "draft" if str(req.quality).lower() == "draft" else "bake"
    overrides = req.asset_overrides or {}

    # Seamless live re-bake for cached or library Sculta 3D bundles
    sculta_session = _resolve_sculta_session(asset_id=req.asset_id, source_path=req.source_path)
    if sculta_session is not None:
        partial_preset = dict(req.pipeline_preset or {})
        if not partial_preset.get("category"):
            partial_preset["category"] = _detect_default_category(
                sculta_session["bundle_dir"].name, category_group="sculta3d"
            )
        preset = _merge_preset(partial_preset, asset_id=sculta_session["asset_id"])
        return _build_sculta_preview_cached(
            sculta_session,
            preset,
            overrides=overrides,
            quality=quality,
            include_maps=req.include_maps,
        )

    src_path = _resolve_source_path(req.source_path, req.asset_id)
    preset = _merge_preset(req.pipeline_preset, asset_id=req.asset_id)

    try:
        mtime_ns = src_path.stat().st_mtime_ns
    except OSError:
        mtime_ns = 0

    layers_sig = _layers_mtime_signature(overrides.get("layers"))
    cache_payload = json.dumps(
        {
            "src": str(src_path),
            "mtime": mtime_ns,
            "layers_sig": layers_sig,
            "preset": preset,
            "overrides": overrides,
            "quality": quality,
            "include_maps": req.include_maps,
        },
        sort_keys=True,
        separators=(",", ":"),
        default=str,
    )
    cache_key = hashlib.sha256(cache_payload.encode("utf-8")).hexdigest()

    with _PREVIEW_CACHE_LOCK:
        cached = _PREVIEW_CACHE.get(cache_key)
        if cached is not None:
            _PREVIEW_CACHE.move_to_end(cache_key)
            return cached

    t0 = time.perf_counter()
    try:
        if _is_vox_path(src_path):
            res = engine_pipeline.run_vox_pipeline(
                str(src_path),
                pipeline_preset=preset,
                asset_overrides=overrides,
                quality=quality,
                include_maps=req.include_maps,
                resolve_asset_fn=_resolve_layer_asset,
            )
        else:
            res = engine_pipeline.run_pipeline(
                str(src_path),
                pipeline_preset=preset,
                asset_overrides=overrides,
                quality=quality,
                include_maps=req.include_maps,
                resolve_asset_fn=_resolve_layer_asset,
            )
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Pipeline build failed: {exc}") from exc

    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    response_body = _format_preview_response(res, preset, quality, elapsed_ms)

    with _PREVIEW_CACHE_LOCK:
        _PREVIEW_CACHE[cache_key] = response_body
        _PREVIEW_CACHE.move_to_end(cache_key)
        while len(_PREVIEW_CACHE) > _PREVIEW_CACHE_MAX:
            _PREVIEW_CACHE.popitem(last=False)

    return response_body


def _run_preview_build_bypass_cache(req: BuildPreviewRequest) -> dict[str, Any]:
    """Execute a fresh preview build bypassing `_PREVIEW_CACHE` to populate `_RAW_SLICE_CACHE`."""
    quality = "draft" if str(req.quality).lower() == "draft" else "bake"
    overrides = req.asset_overrides or {}

    sculta_session = _resolve_sculta_session(asset_id=req.asset_id, source_path=req.source_path)
    if sculta_session is not None:
        partial_preset = dict(req.pipeline_preset or {})
        if not partial_preset.get("category"):
            partial_preset["category"] = _detect_default_category(
                sculta_session["bundle_dir"].name, category_group="sculta3d"
            )
        preset = _merge_preset(partial_preset, asset_id=sculta_session["asset_id"])
        t0 = time.perf_counter()
        res = engine_pipeline.run_sculta_bundle_pipeline(
            sculta_session["bundle_dir"],
            pipeline_preset=preset,
            asset_overrides=overrides,
            quality=quality,
            include_maps=req.include_maps,
            glb_path=sculta_session.get("glb_path"),
            texture_sheet=sculta_session.get("texture_sheet"),
            metadata=sculta_session.get("metadata"),
            resolve_asset_fn=_resolve_layer_asset,
        )
        elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
        return _format_preview_response(
            res,
            preset,
            quality,
            elapsed_ms,
            asset_id=str(sculta_session["asset_id"]),
            source_path=str(sculta_session.get("display_source_path") or sculta_session["bundle_dir"]),
            bundle_dir=str(sculta_session["bundle_dir"]),
        )

    src_path = _resolve_source_path(req.source_path, req.asset_id)
    preset = _merge_preset(req.pipeline_preset, asset_id=req.asset_id)
    t0 = time.perf_counter()
    if _is_vox_path(src_path):
        res = engine_pipeline.run_vox_pipeline(
            str(src_path),
            pipeline_preset=preset,
            asset_overrides=overrides,
            quality=quality,
            include_maps=req.include_maps,
            resolve_asset_fn=_resolve_layer_asset,
        )
    else:
        res = engine_pipeline.run_pipeline(
            str(src_path),
            pipeline_preset=preset,
            asset_overrides=overrides,
            quality=quality,
            include_maps=req.include_maps,
            resolve_asset_fn=_resolve_layer_asset,
        )
    elapsed_ms = round((time.perf_counter() - t0) * 1000.0, 2)
    return _format_preview_response(res, preset, quality, elapsed_ms)


@app.post("/api/raw-slice-bundle")
def api_raw_slice_bundle(req: RawSliceBundleRequest) -> dict[str, Any]:
    """Return raw server-truth PNG slices (lit + unlit + hollow + 1px wall) for (z-1, z, z+1)."""
    entry: dict[str, Any] | None = None
    tok = (req.build_token or "").strip()
    if tok:
        with _RAW_SLICE_CACHE_LOCK:
            hit = _RAW_SLICE_CACHE.get(tok)
            if hit is not None:
                _RAW_SLICE_CACHE.move_to_end(tok)
                entry = hit

    rebuilt_from_fallback = False
    if entry is None:
        if req.fallback_build_req is None:
            raise HTTPException(
                status_code=404,
                detail="RAW_SLICE_CACHE_MISS: build_token expired; send fallback_build_req to rebuild.",
            )
        rebuilt = _run_preview_build_bypass_cache(req.fallback_build_req)
        tok = str(rebuilt.get("build_token") or "")
        rebuilt_from_fallback = True
        with _RAW_SLICE_CACHE_LOCK:
            entry = _RAW_SLICE_CACHE.get(tok)
        if entry is None:
            raise HTTPException(status_code=500, detail="Failed to cache rebuilt raw voxel volume.")

    occ = entry["occ"]
    c_lit = entry["color_lit"]
    c_unlit = entry["color_unlit"]
    z_count = int(entry["z_count"])
    zc = max(0, min(max(0, z_count - 1), int(req.z)))

    def _pack_slice(zi: int) -> dict[str, Any]:
        o2 = occ[zi]
        return {
            "z": int(zi),
            "voxel_count": int(o2.sum()),
            "lit_b64": _encode_raw_slice_png_b64(o2, c_lit[zi]),
            "unlit_b64": _encode_raw_slice_png_b64(o2, c_unlit[zi]),
        }

    prev_slice = _pack_slice(zc - 1) if zc > 0 else None
    curr_slice = _pack_slice(zc)
    next_slice = _pack_slice(zc + 1) if zc < z_count - 1 else None

    hollow_2d = engine_splitter._find_enclosed_interior_2d(occ[zc])
    thin_wall_2d = _compute_thin_wall_1px_2d(occ[zc], hollow_2d)

    return {
        "build_token": str(entry["build_token"]),
        "rebuilt": rebuilt_from_fallback,
        "z": zc,
        "z_count": z_count,
        "base_z_start": int(entry["base_z_start"]),
        "occupied_min_z": int(entry["occupied_min_z"]),
        "occupied_max_z": int(entry["occupied_max_z"]),
        "working_size": entry["working_size"],
        "canonical_size": entry["canonical_size"],
        "scale_used": entry["scale_used"],
        "source_mode": entry["source_mode"],
        "preflight_sig": entry["preflight_sig"],
        "patch_status": entry["patch_status"],
        "prev": prev_slice,
        "curr": curr_slice,
        "next": next_slice,
        "has_hollow": bool(hollow_2d.any()),
        "hollow_b64": _encode_mask_overlay_png_b64(hollow_2d, (56, 178, 172, 92)),
        "thin_wall_b64": _encode_mask_overlay_png_b64(thin_wall_2d, (240, 140, 40, 150)),
    }


@app.post("/api/slice-patch/resolve")
def api_slice_patch_resolve(req: SlicePatchResolveRequest) -> dict[str, Any]:
    """Deterministically shift, rescale, or Z-migrate canonical sparse Row-RLE slice_patches."""
    act = str(req.action or "").strip().lower()
    raw_patches = req.slice_patches
    if act == "shift":
        resolved = engine_slice_patch.shift_slice_patches(
            raw_patches, dx=int(req.dx), dy=int(req.dy), new_sig=req.new_sig
        )
    elif act == "rescale":
        norm = engine_slice_patch.normalize_slice_patches(raw_patches)
        if norm is None:
            resolved = None
        else:
            rw, rd, rz = norm["ref_grid"]
            resolved = engine_slice_patch.rescale_slice_patches(
                norm,
                new_w=int(req.new_w or rw),
                new_d=int(req.new_d or rd),
                new_z=int(req.new_z or rz),
                new_sig=req.new_sig,
            )
    elif act == "migrate_z":
        norm = engine_slice_patch.normalize_slice_patches(raw_patches)
        if norm is None:
            resolved = None
        else:
            tz = int(req.new_z or norm["ref_grid"][2])
            resolved = engine_slice_patch.migrate_slice_patches_to_ref_z(norm, target_z=tz)
            if resolved is not None and req.new_sig is not None:
                resolved["preflight_sig"] = engine_slice_patch.normalize_preflight_sig(req.new_sig)
    else:
        raise HTTPException(status_code=400, detail=f"Unsupported slice-patch action: {act}")

    return {"slice_patches": resolved}


@app.get("/api/materials")
def api_materials() -> dict[str, Any]:
    """Return canonical 16-entry MaterialLUT and preview colors for Path B studio masking."""
    return {
        "materials": engine_materials.DEFAULT_MATERIAL_LUT,
        "preview_colors": list(engine_materials.MATERIAL_PREVIEW_COLORS),
    }


@app.get("/api/vsvox/{build_token}")
def api_get_vsvox(build_token: str) -> Response:
    """Serve live cached `.vsvox` v1 binary for Path B WebGL2 preview viewport."""
    tok = (build_token or "").strip()
    with _VSVOX_CACHE_LOCK:
        payload = _VSVOX_CACHE.get(tok)
        if payload is not None:
            _VSVOX_CACHE.move_to_end(tok)
    if payload is None:
        raise HTTPException(status_code=404, detail="VSVOX_CACHE_MISS: rebuild preview to refresh token.")
    return Response(content=payload, media_type="application/octet-stream")


@app.post("/api/import-slices")
async def api_import_slices(
    files: list[UploadFile] = File(...),
    asset_id: str | None = Form(None),
    part_id: str = Form("base_hull"),
    slice_w: int | None = Form(None),
    slice_h: int | None = Form(None),
    frames: int | None = Form(None),
    z_order: str = Form("bottom-to-top"),
    canonical_dz: float = Form(1.0),
    ao_strength: float | None = Form(None),
    precompute_df: str = Form("on"),
) -> dict[str, Any]:
    """Compile 2D Sprite-Stacking slices (Mode A metadata.json bundle, Mode B PNG strip/grid, or Mode C named clips)
    into a live cached `.vsvox` (VSVX v1 + TLV ANIM) binary for immediate Path B WebGL2 preview."""
    if not files:
        raise HTTPException(status_code=400, detail="No slice files uploaded")
    if not math.isfinite(float(canonical_dz)) or not (0.0 < float(canonical_dz) <= 16.0):
        raise HTTPException(status_code=400, detail="canonical_dz must be a finite number in (0.0, 16.0]")
    if ao_strength is not None and (not math.isfinite(float(ao_strength)) or not (0.0 <= float(ao_strength) <= 2.0)):
        raise HTTPException(status_code=400, detail="ao_strength must be a finite number in [0.0, 2.0]")
    if slice_w is not None and not (0 <= int(slice_w) <= 512):
        raise HTTPException(status_code=400, detail="slice_w must be an integer in [0, 512]")
    if slice_h is not None and not (0 <= int(slice_h) <= 512):
        raise HTTPException(status_code=400, detail="slice_h must be an integer in [0, 512]")
    if frames is not None and not (0 <= int(frames) <= 64):
        raise HTTPException(status_code=400, detail="frames must be an integer in [0, 64]")
    z_order_norm = str(z_order or "").strip().lower()
    if z_order_norm not in {"bottom-to-top", "top-to-bottom"}:
        raise HTTPException(status_code=400, detail="z_order must be 'bottom-to-top' or 'top-to-bottom'")
    z_order = z_order_norm

    with tempfile.TemporaryDirectory(prefix="vsvox_slices_") as tmp_str:
        tmp_dir = Path(tmp_str)
        saved_paths: list[Path] = []
        for uf in files:
            raw_name = Path(uf.filename or "slices.png").name
            if not raw_name or raw_name in (".", ".."):
                continue
            if "\x00" in raw_name:
                raise HTTPException(status_code=400, detail="Malformed filename: null byte not allowed")
            data = await _read_upload_capped(uf, MAX_UPLOAD_BYTES)
            if not data:
                continue
            dest = (tmp_dir / raw_name).resolve()
            if not _is_within(dest, tmp_dir):
                raise HTTPException(status_code=400, detail=f"Invalid filename: {raw_name}")
            dest.write_bytes(data)
            saved_paths.append(dest)

        if not saved_paths:
            raise HTTPException(status_code=400, detail="Uploaded slice files were empty")

        # Handle single ZIP bundle (extract safely with zip-slip and zip-bomb protection)
        target_path: Path
        if len(saved_paths) == 1 and saved_paths[0].suffix.lower() == ".zip":
            ext_dir = tmp_dir / "extracted"
            ext_dir.mkdir(parents=True, exist_ok=True)
            try:
                with zipfile.ZipFile(saved_paths[0], "r") as zf:
                    members = zf.infolist()
                    if len(members) > MAX_ZIP_MEMBERS:
                        raise HTTPException(
                            status_code=400,
                            detail=f"ZIP archive contains too many entries (max {MAX_ZIP_MEMBERS})",
                        )
                    total_bytes = 0
                    for member in members:
                        if member.is_dir():
                            continue
                        if "\x00" in member.filename:
                            raise HTTPException(status_code=400, detail="Malformed path inside ZIP archive")
                        if member.file_size > MAX_ZIP_MEMBER_BYTES:
                            raise HTTPException(
                                status_code=400,
                                detail=f"ZIP member exceeds maximum allowed size ({MAX_ZIP_MEMBER_BYTES // (1024 * 1024)} MiB)",
                            )
                        rel = Path(member.filename)
                        out_p = (ext_dir / rel).resolve()
                        if not _is_within(out_p, ext_dir):
                            raise HTTPException(status_code=400, detail="Unsafe path inside ZIP archive")
                        out_p.parent.mkdir(parents=True, exist_ok=True)
                        member_bytes = 0
                        with zf.open(member, "r") as src_f, out_p.open("wb") as dst_f:
                            while True:
                                chunk = src_f.read(65536)
                                if not chunk:
                                    break
                                member_bytes += len(chunk)
                                total_bytes += len(chunk)
                                if member_bytes > MAX_ZIP_MEMBER_BYTES:
                                    raise HTTPException(
                                        status_code=400,
                                        detail=f"ZIP member exceeds maximum allowed size ({MAX_ZIP_MEMBER_BYTES // (1024 * 1024)} MiB)",
                                    )
                                if total_bytes > MAX_ZIP_TOTAL_BYTES:
                                    raise HTTPException(
                                        status_code=400,
                                        detail=f"ZIP archive exceeds maximum total uncompressed size ({MAX_ZIP_TOTAL_BYTES // (1024 * 1024)} MiB)",
                                    )
                                dst_f.write(chunk)
            except HTTPException:
                raise
            except Exception as exc:
                raise HTTPException(status_code=400, detail=f"Invalid ZIP archive: {exc}") from exc
            # Descend into single nested folder if archive wrapped everything in one subdir
            top_entries = [p for p in ext_dir.iterdir() if not p.name.startswith(".")]
            target_path = top_entries[0] if (len(top_entries) == 1 and top_entries[0].is_dir()) else ext_dir
        elif len(saved_paths) == 1 and saved_paths[0].suffix.lower() == ".png":
            target_path = saved_paths[0]
        else:
            target_path = tmp_dir

        slice_sz = (int(slice_w), int(slice_h)) if (slice_w and slice_h and slice_w > 0 and slice_h > 0) else None
        safe_asset_id = _sanitize_id(asset_id or saved_paths[0].stem, fallback=f"slices_{uuid.uuid4().hex[:6]}")
        eff_part_id = _sanitize_id(part_id, fallback="base_hull")
        try:
            payload, info = engine_slice_importer.import_slices_to_vsvox(
                target_path,
                asset_id=safe_asset_id,
                part_id=eff_part_id,
                slice_size=slice_sz,
                frames=int(frames) if (frames and frames > 0) else None,
                z_order=z_order,
                ao_strength=ao_strength,
                canonical_dz=float(canonical_dz),
                precompute_df=precompute_df,
            )
        except Exception as exc:
            raise HTTPException(status_code=400, detail=f"Slice import failed: {exc}") from exc

    build_tok = f"slc_{uuid.uuid4().hex[:12]}"
    with _VSVOX_CACHE_LOCK:
        _VSVOX_CACHE[build_tok] = payload
        _VSVOX_CACHE.move_to_end(build_tok)
        while len(_VSVOX_CACHE) > _VSVOX_CACHE_MAX:
            _VSVOX_CACHE.popitem(last=False)

    manifest = engine_vsvox.build_vsvox_manifest(payload, filename=f"{safe_asset_id}.vsvox")
    return {
        "ok": True,
        "build_token": build_tok,
        "vsvox_url": f"/api/vsvox/{build_tok}",
        "asset_id": safe_asset_id,
        "bytes": len(payload),
        "info": _to_jsonable(info),
        "manifest": _to_jsonable(manifest),
        "clips": _to_jsonable(manifest.get("clips") or []),
    }


@app.post("/api/export")
def api_export(req: ExportRequest) -> dict[str, Any]:
    safe_asset_id = _sanitize_id(req.asset_id, fallback="export_asset")
    overrides = req.asset_overrides or {}
    sculta_session = _resolve_sculta_session(asset_id=req.asset_id, source_path=req.source_path)

    try:
        if sculta_session is not None:
            partial_preset = dict(req.pipeline_preset or {})
            if not partial_preset.get("category"):
                partial_preset["category"] = _detect_default_category(
                    sculta_session["bundle_dir"].name, category_group="sculta3d"
                )
            preset = _merge_preset(partial_preset, asset_id=safe_asset_id)
            res = engine_pipeline.run_sculta_bundle_pipeline(
                sculta_session["bundle_dir"],
                pipeline_preset=preset,
                asset_overrides=overrides,
                quality="bake",
                include_maps=req.include_maps,
                glb_path=sculta_session.get("glb_path"),
                texture_sheet=sculta_session.get("texture_sheet"),
                metadata=sculta_session.get("metadata"),
                resolve_asset_fn=_resolve_layer_asset,
            )
        else:
            src_path = _resolve_source_path(req.source_path, req.asset_id)
            preset = _merge_preset(req.pipeline_preset, asset_id=safe_asset_id)
            if _is_vox_path(src_path):
                res = engine_pipeline.run_vox_pipeline(
                    str(src_path),
                    pipeline_preset=preset,
                    asset_overrides=overrides,
                    quality="bake",
                    include_maps=req.include_maps,
                    resolve_asset_fn=_resolve_layer_asset,
                )
            else:
                res = engine_pipeline.run_pipeline(
                    str(src_path),
                    pipeline_preset=preset,
                    asset_overrides=overrides,
                    quality="bake",
                    include_maps=req.include_maps,
                    resolve_asset_fn=_resolve_layer_asset,
                )

        out_dir = (EXPORTS_DIR / safe_asset_id).resolve()
        if not _is_within(out_dir, EXPORTS_DIR):
            raise HTTPException(status_code=400, detail="Invalid export target")
        EXPORTS_DIR.mkdir(parents=True, exist_ok=True)
        staging_dir = (EXPORTS_DIR / f".staging_{out_dir.name}_{uuid.uuid4().hex[:8]}").resolve()
        if not _is_within(staging_dir, EXPORTS_DIR):
            raise HTTPException(status_code=400, detail="Invalid staging target")
        staging_dir.mkdir(parents=True, exist_ok=True)

        norm_overrides = engine_project.normalize_asset_overrides(overrides)
        export_preset = (
            {**preset, "slice_count": int(res["base_slice_count"])}
            if res.get("source_mode") == "vox" and res.get("base_slice_count")
            else preset
        )
        export_kwargs: dict[str, Any] = {
            "include_maps": req.include_maps,
            "include_runtime": bool(req.include_runtime),
            "sockets": norm_overrides.get("sockets"),
            "recoil_by_part": norm_overrides.get("recoil_by_part"),
            "export_format": str(getattr(req, "export_format", "dual") or "dual"),
            "precompute_df": str(getattr(req, "precompute_df", "auto") or "auto"),
            "has_true_underside": str(res.get("source_mode") or "").lower() in ("vox", "sculta_3d", "glb"),
        }
        if "include_godot_adapter" in inspect.signature(engine_exporter.export_asset_bundle).parameters:
            export_kwargs["include_godot_adapter"] = bool(req.include_godot_adapter)
        zip_name = f"{safe_asset_id}.zip"
        staging_zip = EXPORTS_DIR / f".staging_{safe_asset_id}_{uuid.uuid4().hex[:8]}.zip"
        backup_dir: Path | None = None
        try:
            metadata = engine_exporter.export_asset_bundle(
                res["baked_parts"],
                res["view_bundle"],
                export_preset,
                str(staging_dir),
                safe_asset_id,
                **export_kwargs,
            )
            _zip_directory(staging_dir, staging_zip)
            if out_dir.exists():
                backup_dir = (EXPORTS_DIR / f".backup_{out_dir.name}_{uuid.uuid4().hex[:8]}").resolve()
                os.replace(out_dir, backup_dir)
            try:
                os.replace(staging_dir, out_dir)
            except Exception:
                if backup_dir is not None and backup_dir.exists() and not out_dir.exists():
                    os.replace(backup_dir, out_dir)
                raise
            os.replace(staging_zip, EXPORTS_DIR / zip_name)
            if backup_dir is not None and backup_dir.exists():
                shutil.rmtree(backup_dir, ignore_errors=True)
        except Exception:
            if staging_dir.exists():
                shutil.rmtree(staging_dir, ignore_errors=True)
            staging_zip.unlink(missing_ok=True)
            staging_zip.with_suffix(".zip.tmp").unlink(missing_ok=True)
            raise
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Export failed: {exc}") from exc

    out_resp: dict[str, Any] = {
        "out_dir": str(out_dir),
        "zip_url": f"/api/download-export/{quote(zip_name)}",
        "metadata": _to_jsonable(metadata),
    }
    if res.get("source_mode"):
        out_resp["source_mode"] = str(res["source_mode"])
    if res.get("mesh_stats") is not None:
        out_resp["mesh_stats"] = _to_jsonable(res["mesh_stats"])
    return out_resp


@app.get("/api/download-export/{filename}")
def api_download_export(filename: str) -> FileResponse:
    if "\x00" in filename or "/" in filename or "\\" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="Invalid filename")
    target = (EXPORTS_DIR / filename).resolve()
    if not _is_within(target, EXPORTS_DIR):
        raise HTTPException(status_code=403, detail="Access denied")
    if not target.is_file():
        raise HTTPException(status_code=404, detail="Export archive not found")

    media_type = "application/zip" if target.suffix.lower() == ".zip" else "application/octet-stream"
    return FileResponse(target, media_type=media_type, filename=target.name)


@app.post("/api/project/save")
def api_project_save(req: ProjectSaveRequest) -> dict[str, Any]:
    safe_asset_id = _sanitize_id(req.asset_id, fallback="untitled_asset")
    proj_path = (PROJECTS_DIR / f"{safe_asset_id}.ssproj").resolve()
    if not _is_within(proj_path, PROJECTS_DIR):
        raise HTTPException(status_code=400, detail="Invalid asset_id")

    project_dict = {
        "version": 2,
        "asset_id": safe_asset_id,
        "source_path": req.source_path,
        "pipeline_preset": _to_jsonable(req.pipeline_preset),
        "asset_overrides": _to_jsonable(req.asset_overrides),
    }
    try:
        json.dumps(project_dict, indent=2, ensure_ascii=False, allow_nan=False)
    except ValueError as exc:
        raise HTTPException(
            status_code=400, detail="Project payload contains non-finite numbers (NaN/Inf)"
        ) from exc
    try:
        engine_project.save_project(str(proj_path), project_dict)
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to save project: {exc}") from exc

    return {
        "ok": True,
        "path": str(proj_path),
        "asset_id": safe_asset_id,
    }


@app.get("/api/project/list")
def api_project_list() -> dict[str, Any]:
    projects: list[dict[str, Any]] = []
    if PROJECTS_DIR.is_dir():
        for p in sorted(PROJECTS_DIR.glob("*.ssproj"), key=lambda x: x.name):
            entry: dict[str, Any] = {
                "asset_id": p.stem,
                "filename": p.name,
                "path": str(p.resolve()),
                "modified_at": p.stat().st_mtime,
                "version": 2,
                "source_path": "",
            }
            try:
                data = engine_project.load_project(str(p))
                entry["asset_id"] = data.get("asset_id", p.stem)
                entry["version"] = data.get("version", 2)
                entry["source_path"] = data.get("source_path", "")
            except Exception:
                pass
            projects.append(entry)
    return {"projects": projects}


@app.get("/api/project/load/{asset_id}")
def api_project_load(asset_id: str) -> dict[str, Any]:
    safe_asset_id = _sanitize_id(asset_id, fallback="")
    if not safe_asset_id:
        raise HTTPException(status_code=400, detail="Invalid asset_id")
    proj_path = (PROJECTS_DIR / f"{safe_asset_id}.ssproj").resolve()
    if not _is_within(proj_path, PROJECTS_DIR):
        raise HTTPException(status_code=403, detail="Access denied")
    if not proj_path.is_file():
        raise HTTPException(status_code=404, detail=f"Project not found: {safe_asset_id}")

    try:
        data = engine_project.load_project(str(proj_path))
    except (json.JSONDecodeError, ValueError, KeyError, UnicodeDecodeError) as exc:
        raise HTTPException(status_code=400, detail=f"Corrupt or invalid project file: {exc}") from exc
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"Failed to load project: {exc}") from exc
    return _to_jsonable(data)


def _resolve_batch_items(faction_or_ids: str | list[Any]) -> list[dict[str, str]]:
    """Resolve batch request selector into list[{asset_id, source_path}]."""
    lib = _scan_library()
    by_id = {it["asset_id"]: it for it in lib}

    if isinstance(faction_or_ids, list):
        resolved: list[dict[str, str]] = []
        for elem in faction_or_ids:
            if isinstance(elem, dict) and elem.get("source_path"):
                aid = _sanitize_id(str(elem.get("asset_id") or Path(elem["source_path"]).parent.name))
                src = str(_resolve_source_path(str(elem["source_path"]), aid))
                resolved.append({"asset_id": aid, "source_path": src})
            elif isinstance(elem, str) and elem in by_id:
                it = by_id[elem]
                resolved.append({"asset_id": it["asset_id"], "source_path": it["source_path"]})
        return resolved

    sel = str(faction_or_ids or "ALL").strip().upper()
    if sel == "ALL":
        return [
            {"asset_id": it["asset_id"], "source_path": it["source_path"]}
            for it in lib
            if it.get("asset_type", "sheet") == "sheet"
        ]
    if sel in {"UPLOAD", "UPLOADS"}:
        return [
            {"asset_id": it["asset_id"], "source_path": it["source_path"]}
            for it in lib
            if it["faction"].upper() == "UPLOADS"
        ]
    return [
        {"asset_id": it["asset_id"], "source_path": it["source_path"]}
        for it in lib
        if it["faction"].upper() == sel and it.get("asset_type", "sheet") == "sheet"
    ]


def _run_batch_worker(
    job_id: str,
    items: list[dict[str, str]],
    preset: dict[str, Any],
    respect_asset_overrides: bool,
    include_maps: dict[str, bool] | None,
    include_godot_adapter: bool = True,
) -> None:
    out_root = (EXPORTS_DIR / f"batch_{job_id}").resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    def _progress_cb(*args: Any, **kwargs: Any) -> None:
        # Flexible callback adapter supporting common signatures:
        # (completed, total, current_asset) or (event_dict) or kwargs
        completed: int | None = None
        current_asset: str | None = None
        if len(args) == 1 and isinstance(args[0], dict):
            ev = args[0]
            completed = ev.get("completed", ev.get("index"))
            current_asset = ev.get("current_asset", ev.get("asset_id"))
        elif len(args) >= 3:
            completed = int(args[0])
            current_asset = str(args[2])
        elif len(args) == 2:
            completed = int(args[0])
            current_asset = str(args[1])

        if "completed" in kwargs:
            completed = int(kwargs["completed"])
        if "current_asset" in kwargs:
            current_asset = str(kwargs["current_asset"])
        elif "asset_id" in kwargs:
            current_asset = str(kwargs["asset_id"])

        with _BATCH_LOCK:
            job = _BATCH_JOBS.get(job_id)
            if job is not None:
                if completed is not None:
                    job["completed"] = completed
                if current_asset is not None:
                    job["current_asset"] = current_asset

    try:
        sig = inspect.signature(engine_batch.run_batch_export)
        call_kwargs: dict[str, Any] = {
            "items": items,
            "pipeline_preset": preset,
            "out_root": str(out_root),
            "projects_dir": str(PROJECTS_DIR),
            "respect_asset_overrides": respect_asset_overrides,
            "progress_cb": _progress_cb,
        }
        if "include_maps" in sig.parameters:
            call_kwargs["include_maps"] = include_maps
        if "include_godot_adapter" in sig.parameters:
            call_kwargs["include_godot_adapter"] = bool(include_godot_adapter)

        batch_res = engine_batch.run_batch_export(**call_kwargs)

        zip_name = f"batch_{job_id}.zip"
        _zip_directory(out_root, EXPORTS_DIR / zip_name)

        results_list = (
            batch_res.get("results", batch_res.get("items", []))
            if isinstance(batch_res, dict)
            else []
        )
        with _BATCH_LOCK:
            job = _BATCH_JOBS[job_id]
            job["status"] = "done"
            job["completed"] = len(items)
            job["current_asset"] = ""
            job["results"] = _to_jsonable(results_list)
            job["zip_url"] = f"/api/download-export/{quote(zip_name)}"
    except Exception as exc:
        with _BATCH_LOCK:
            job = _BATCH_JOBS[job_id]
            job["status"] = "error"
            job["error"] = str(exc)


@app.post("/api/batch")
def api_batch_start(req: BatchRequest) -> dict[str, Any]:
    items = _resolve_batch_items(req.faction_or_ids)
    if not items:
        raise HTTPException(status_code=400, detail="No assets matched batch selection")

    preset = _merge_preset(req.pipeline_preset)
    job_id = uuid.uuid4().hex[:10]

    with _BATCH_LOCK:
        _BATCH_JOBS[job_id] = {
            "job_id": job_id,
            "status": "running",
            "completed": 0,
            "total": len(items),
            "current_asset": items[0]["asset_id"],
            "results": [],
            "zip_url": None,
            "error": None,
        }

    worker = threading.Thread(
        target=_run_batch_worker,
        args=(
            job_id,
            items,
            preset,
            bool(req.respect_asset_overrides),
            req.include_maps,
            bool(req.include_godot_adapter),
        ),
        daemon=True,
        name=f"batch-{job_id}",
    )
    worker.start()

    return {"job_id": job_id, "total": len(items)}


@app.get("/api/batch/{job_id}")
def api_batch_status(job_id: str) -> dict[str, Any]:
    with _BATCH_LOCK:
        job = _BATCH_JOBS.get(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail=f"Batch job not found: {job_id}")
        return copy.deepcopy(job)


@app.get("/api/download-studio-zip")
def api_download_studio_zip() -> FileResponse:
    zip_path = _build_portable_studio_zip()
    return FileResponse(
        zip_path,
        media_type="application/zip",
        filename="sprite_stack_studio.zip",
    )


# ---------------------------------------------------------------------------
# Runtime & Frontend Static Routes (served cleanly at /, /static/..., /runtime/...)
# ---------------------------------------------------------------------------

_RUNTIME_MIME_TYPES: dict[str, str] = {
    ".js": "application/javascript",
    ".mjs": "application/javascript",
    ".html": "text/html",
    ".htm": "text/html",
    ".css": "text/css",
    ".json": "application/json",
    ".png": "image/png",
    ".svg": "image/svg+xml",
}


def _serve_runtime_file(filename: str) -> Response:
    if not filename or "\x00" in filename or ".." in filename or filename.startswith(("/", "\\")) or "\\" in filename:
        raise HTTPException(status_code=400, detail="Invalid runtime path")
    target = (RUNTIME_DIR / filename).resolve()
    if not _is_within(target, RUNTIME_DIR):
        raise HTTPException(status_code=403, detail="Access denied")
    if not target.is_file():
        raise HTTPException(status_code=404, detail=f"Runtime file not found: {filename}")
    media_type = _RUNTIME_MIME_TYPES.get(target.suffix.lower())
    return FileResponse(target, media_type=media_type)


_FRONTEND_MIME_TYPES: dict[str, str] = {
    ".webmanifest": "application/manifest+json",
    ".json": "application/json",
    ".js": "application/javascript",
    ".css": "text/css",
    ".html": "text/html",
    ".png": "image/png",
    ".svg": "image/svg+xml",
    ".ico": "image/x-icon",
}


def _serve_frontend_file(rel_path: str) -> Response:
    if not rel_path or "\x00" in rel_path or ".." in rel_path or rel_path.startswith(("/", "\\")) or "\\" in rel_path:
        raise HTTPException(status_code=400, detail="Invalid asset path")
    target = (FRONTEND_DIR / rel_path).resolve()
    if not _is_within(target, FRONTEND_DIR):
        raise HTTPException(status_code=403, detail="Access denied")
    if not target.is_file():
        if rel_path == "favicon.ico":
            return Response(status_code=204)
        raise HTTPException(status_code=404, detail=f"Frontend file not found: {rel_path}")
    media_type = _FRONTEND_MIME_TYPES.get(target.suffix.lower())
    headers: dict[str, str] = {}
    if rel_path == "sw.js":
        headers["Service-Worker-Allowed"] = "/"
        headers["Cache-Control"] = "no-cache"
    elif rel_path == "manifest.webmanifest":
        headers["Cache-Control"] = "no-cache"
    return FileResponse(target, media_type=media_type, headers=headers or None)


from server_routers import csg_ref_router, maps_roster_router, spritesheet_router

app.include_router(csg_ref_router)
app.include_router(maps_roster_router)
app.include_router(spritesheet_router)


@app.get("/modules/{file_path:path}")
def serve_frontend_modules(file_path: str) -> Response:
    return _serve_frontend_file(f"modules/{file_path}")


@app.get("/")
def serve_index() -> Response:
    index_path = FRONTEND_DIR / "index.html"
    if not index_path.is_file():
        raise HTTPException(status_code=503, detail="Frontend index.html not found")
    return FileResponse(index_path, media_type="text/html")


@app.get("/runtime/{filename:path}")
def serve_runtime(filename: str) -> Response:
    return _serve_runtime_file(filename)


@app.get("/static/{file_path:path}")
def serve_static(file_path: str) -> Response:
    return _serve_frontend_file(file_path)


@app.get("/{file_path:path}")
def serve_root_frontend(file_path: str) -> Response:
    if file_path.startswith("api/") or file_path == "api":
        raise HTTPException(status_code=404, detail="API route not found")
    if file_path.startswith("runtime/") or file_path == "runtime":
        raise HTTPException(status_code=404, detail="Runtime file not found")
    return _serve_frontend_file(file_path)


if __name__ == "__main__":
    import uvicorn

    host = os.environ.get("VOXELSTACK_HOST", "0.0.0.0")
    port = int(os.environ.get("VOXELSTACK_PORT", "8765"))
    uvicorn.run("server:app", host=host, port=port, reload=False)
