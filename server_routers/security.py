"""Isolated filesystem security & request helpers for `server_routers/`.

ZERO imports from `server.py` (prevents circular imports under `python3 server.py`).
"""

from __future__ import annotations

import base64
import io
import json
import math
import os
import re
import tempfile
import zipfile
from pathlib import Path
from typing import Any, Iterable
from urllib.parse import parse_qsl

from fastapi import HTTPException, Request, UploadFile
from PIL import Image

STUDIO_ROOT = Path(__file__).resolve().parent.parent
EXPORTS_DIR = STUDIO_ROOT / "exports"
UPLOADS_DIR = STUDIO_ROOT / "uploads"
FRONTEND_DIR = STUDIO_ROOT / "frontend"

for _d in (EXPORTS_DIR, UPLOADS_DIR):
    _d.mkdir(parents=True, exist_ok=True)


def is_within(path: Path, root: Path) -> bool:
    """Return True if resolved `path` resides strictly inside resolved `root`."""
    try:
        path.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def safe_rel_path(path: Path) -> str:
    """Return POSIX path relative to `STUDIO_ROOT`, or basename when outside it."""
    try:
        return path.resolve().relative_to(STUDIO_ROOT.resolve()).as_posix()
    except ValueError:
        return path.name


def sanitize_id(raw: str | None, fallback: str = "asset") -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9_-]+", "_", (raw or "").strip())
    if not cleaned or cleaned in {".", ".."} or not re.search(r"[a-zA-Z0-9]", cleaned):
        return fallback
    return cleaned[:120]


def safe_resolve_path(
    raw_path: str | Path,
    base_dirs: Iterable[Path] | None = None,
    *,
    must_exist: bool = False,
) -> Path:
    """Safely resolve a client-supplied path against allowlisted directories.

    Rejects `..` traversal components with HTTP 400 and escapes outside `base_dirs` with HTTP 403.
    """
    raw_str = str(raw_path or "").strip()
    if not raw_str or "\x00" in raw_str:
        raise HTTPException(status_code=400, detail="Empty or malformed path")
    # Reject explicit traversal or Windows-style backslashes
    norm_raw = raw_str.replace("\\", "/")
    parts = [p for p in norm_raw.split("/") if p]
    if ".." in parts or raw_str.startswith("..") or "/../" in f"/{norm_raw}/":
        raise HTTPException(status_code=400, detail="Path traversal ('..') is not allowed")

    roots = tuple(Path(r).resolve() for r in base_dirs) if base_dirs is not None else (
        STUDIO_ROOT.resolve(),
        EXPORTS_DIR.resolve(),
        UPLOADS_DIR.resolve(),
        Path(tempfile.gettempdir()).resolve(),
    )

    p = Path(raw_str).expanduser()
    if not p.is_absolute():
        cand = (roots[0] / p).resolve()
        for r in roots:
            rc = (r / p).resolve()
            if rc.exists() and is_within(rc, r):
                cand = rc
                break
        resolved = cand
    else:
        resolved = p.resolve()

    if not any(is_within(resolved, r) for r in roots):
        raise HTTPException(status_code=403, detail="Access denied: path outside allowed workspace")

    if must_exist and not resolved.exists():
        raise HTTPException(status_code=404, detail=f"File not found: {resolved.name}")
    return resolved


def png_bytes_to_data_url(raw_png: bytes) -> str:
    return "data:image/png;base64," + base64.b64encode(raw_png).decode("ascii")


def pil_to_data_url(im: Image.Image) -> str:
    buf = io.BytesIO()
    im.save(buf, format="PNG", optimize=True)
    return png_bytes_to_data_url(buf.getvalue())


def zip_directory(src_dir: Path, dst_zip: Path) -> Path:
    dst_zip.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst_zip.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for f in sorted(src_dir.rglob("*")):
            if f.is_file():
                zf.write(f, arcname=f.relative_to(src_dir).as_posix())
    os.replace(tmp, dst_zip)
    return dst_zip


def _reject_nonfinite_json(token: str) -> None:
    raise ValueError(f"Non-finite JSON constant: {token}")


_MAX_JSON_OR_FORM_BYTES = 16 * 1024 * 1024
_MAX_FORM_FIELDS = 64
_MAX_FORM_FILES = 16


async def _read_stream_capped(request: Request, max_bytes: int = _MAX_JSON_OR_FORM_BYTES) -> bytes:
    """Read request body via streaming with pre-check and immediate HTTP 413 abort."""
    cl_hdr = request.headers.get("content-length")
    if cl_hdr is not None:
        try:
            cl_val = int(str(cl_hdr).strip(), 10)
        except ValueError:
            cl_val = -1
        if cl_val > max_bytes:
            raise HTTPException(
                status_code=413,
                detail=f"Request body exceeds maximum allowed size ({max_bytes // (1024 * 1024)} MiB)",
            )
    buf = bytearray()
    async for chunk in request.stream():
        if not chunk:
            continue
        buf.extend(chunk)
        if len(buf) > max_bytes:
            raise HTTPException(
                status_code=413,
                detail=f"Request body exceeds maximum allowed size ({max_bytes // (1024 * 1024)} MiB)",
            )
    return bytes(buf)


async def parse_json_or_form(request: Request) -> tuple[dict[str, Any], dict[str, UploadFile]]:
    """Parse either `application/json` or `multipart/form-data` / `urlencoded` with strict size caps."""
    ctype = str(request.headers.get("content-type", "")).lower()
    if "application/x-www-form-urlencoded" in ctype:
        raw = await _read_stream_capped(request, _MAX_JSON_OR_FORM_BYTES)
        if not raw:
            return {}, {}
        try:
            decoded = raw.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid UTF-8 form body: {exc}") from exc
        pairs = parse_qsl(decoded, keep_blank_values=True)
        if len(pairs) > _MAX_FORM_FIELDS:
            raise HTTPException(
                status_code=400,
                detail=f"Form exceeds maximum allowed field count ({_MAX_FORM_FIELDS})",
            )
        fields = {k: v for k, v in pairs}
        return fields, {}
    if "multipart/form-data" in ctype:
        form = await request.form(
            max_fields=_MAX_FORM_FIELDS,
            max_files=_MAX_FORM_FILES,
            max_part_size=_MAX_JSON_OR_FORM_BYTES,
        )
        fields = {}
        files: dict[str, UploadFile] = {}
        text_bytes = 0
        try:
            for k, v in form.multi_items():
                if hasattr(v, "read") and hasattr(v, "filename"):
                    prev = files.get(k)
                    if prev is not None:
                        try:
                            await prev.close()
                        except Exception:
                            pass
                    files[k] = v  # type: ignore[assignment]
                else:
                    text_bytes += len(str(v).encode("utf-8"))
                    if text_bytes > _MAX_JSON_OR_FORM_BYTES:
                        raise HTTPException(
                            status_code=413,
                            detail=(
                                f"Cumulative form field size exceeds maximum allowed size "
                                f"({_MAX_JSON_OR_FORM_BYTES // (1024 * 1024)} MiB)"
                            ),
                        )
                    fields[k] = v
        except BaseException:
            # Close every UploadFile opened by Starlette so no ResourceWarning leaks
            for _fk, fv in form.multi_items():
                if hasattr(fv, "read") and hasattr(fv, "filename"):
                    try:
                        await fv.close()
                    except Exception:
                        pass
            raise
        return fields, files
    raw = await _read_stream_capped(request, _MAX_JSON_OR_FORM_BYTES)
    if not raw.strip():
        return {}, {}
    try:
        data = json.loads(raw.decode("utf-8"), parse_constant=_reject_nonfinite_json)
    except Exception as exc:
        raise HTTPException(status_code=400, detail=f"Invalid JSON payload: {exc}") from exc
    if not isinstance(data, dict):
        raise HTTPException(status_code=400, detail="JSON root must be an object")
    return data, {}


async def close_uploads(files: dict[str, UploadFile]) -> None:
    """Close any UploadFile SpooledTemporaryFile handles cleanly."""
    for up in files.values():
        try:
            await up.close()
        except Exception:
            pass


def parse_bool_field(val: Any, default: bool = False) -> bool:
    if val is None:
        return default
    if isinstance(val, bool):
        return val
    s = str(val).strip().lower()
    if s in ("1", "true", "yes", "on"):
        return True
    if s in ("0", "false", "no", "off", ""):
        return False
    return default


def parse_int_field(
    val: Any,
    name: str,
    default: int,
    *,
    min_val: int | None = None,
    max_val: int | None = None,
) -> int:
    """Parse an integer request field, rejecting bools, floats, non-ints, and out-of-range values."""
    if val is None or (isinstance(val, str) and val.strip().lower() in ("", "null")):
        return default
    if isinstance(val, bool):
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be an integer, not boolean")
    if isinstance(val, int):
        parsed = val
    elif isinstance(val, str):
        s = val.strip()
        try:
            parsed = int(s, 10)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid integer for '{name}': {val!r}") from exc
    else:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be an integer, got {type(val).__name__}")

    if min_val is not None and parsed < min_val:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be >= {min_val} (got {parsed})")
    if max_val is not None and parsed > max_val:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be <= {max_val} (got {parsed})")
    return parsed


def parse_float_field(
    val: Any,
    name: str,
    default: float | None,
    *,
    min_val: float | None = None,
    max_val: float | None = None,
    allow_none: bool = False,
) -> float | None:
    """Parse a finite float request field, rejecting bools, NaN/Inf, non-floats, and out-of-range values."""
    if val is None or (isinstance(val, str) and val.strip().lower() in ("", "null")):
        if default is None:
            if allow_none:
                return None
            raise HTTPException(status_code=400, detail=f"Missing required numeric field '{name}'")
        return float(default)
    if isinstance(val, bool):
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be a finite number, not boolean")
    if isinstance(val, (int, float, str)):
        try:
            parsed = float(val)
        except (TypeError, ValueError) as exc:
            raise HTTPException(status_code=400, detail=f"Invalid number for '{name}': {val!r}") from exc
    else:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be a number, got {type(val).__name__}")

    if not math.isfinite(parsed):
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be finite (got {val!r})")
    if min_val is not None and parsed < min_val:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be >= {min_val} (got {parsed})")
    if max_val is not None and parsed > max_val:
        raise HTTPException(status_code=400, detail=f"Field '{name}' must be <= {max_val} (got {parsed})")
    return parsed


def parse_json_field(val: Any, name: str) -> Any:
    """Parse a JSON string field into Python data, raising HTTP 400 on malformed JSON."""
    if isinstance(val, (bytes, bytearray)):
        try:
            val = val.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid UTF-8 in '{name}': {exc}") from exc
    if isinstance(val, str):
        try:
            return json.loads(val)
        except json.JSONDecodeError as exc:
            raise HTTPException(status_code=400, detail=f"Invalid JSON in '{name}': {exc}") from exc
    return val
