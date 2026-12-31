#!/usr/bin/env python3
"""Zero-dependency stdlib stdio JSON-RPC 2.0 MCP server for VoxelStack Studio.

Implements MCP protocol version ``2024-11-05`` over binary-framed stdio with:
- OS ``fd=1`` isolation inside ``main()`` (keeping ``McpServer`` stream-injectable).
- Bounded dual transport framing: NDJSON and strict ASCII ``Content-Length``.
- Exact JSON-RPC 2.0 error codes (``-32700``, ``-32600``, ``-32601``, ``-32602``)
  vs recoverable tool ``isError: true`` payloads, and silent notifications.
- Strict path jail rejecting traversal, symlinks/loops, ``docs/media/``, frozen
  boundaries, and ``sim_run_probe --map`` paths outside ``rts_template/maps/``.
- Non-destructive Vision-safe PNG encoding (``<= 1536 px``, ``<= 1.9 MiB`` Base64)
  with 6-pass Look-Round ``3x2`` re-wrap and compact ``<= 30``-line JSON output.
- Exact 8 semantic tools with non-union ``additionalProperties: false`` schemas.
"""

from __future__ import annotations

import argparse
import base64
import errno
import io
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from typing import Any, BinaryIO, Callable
import uuid

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

PROTOCOL_VERSION = "2024-11-05"
MAX_RPC_BYTES = 2 * 1024 * 1024
MAX_HEADER_LINE_BYTES = 8192
MAX_HEADERS = 32
MAX_PNG_RAW_BYTES = 2 * 1024 * 1024
MAX_PNG_DIM = 1536
MAX_PNG_B64_BYTES = 1_900_000
MAX_PRETTY_LINES = 30
MAX_NDJSON_DRAIN_CHUNK = 65536

_VALID_BIOMES = frozenset({"temperate", "desert", "arctic", "urban_ruins", "archipelago"})
_VALID_ROLES = frozenset({"infantry", "vehicle", "aircraft", "building", "any"})
_VALID_EXPORT_FORMATS = frozenset({"path_a", "spritesheet", "aseprite", "single_html", "terrain_2d"})
_VALID_SCENE_MODES = frozenset({"headless", "vulkan"})
_ALLOWED_SIM_FACTIONS = frozenset({"vanguard", "synapse", "nomad", "legacy_skirmish"})
_RTS_MAPS_DIR = (REPO_ROOT / "adapters" / "godot" / "rts_template" / "maps").resolve(strict=False)
_FORBIDDEN_WRITE_PATHS = (
    (REPO_ROOT / "docs" / "media").resolve(strict=False),
    (REPO_ROOT / "engine" / "vsvox.py").resolve(strict=False),
    (REPO_ROOT / "requirements.txt").resolve(strict=False),
    (REPO_ROOT / "adapters" / "godot" / "voxel_path_b").resolve(strict=False),
    (REPO_ROOT / "adapters" / "godot" / "rts_template").resolve(strict=False),
    (REPO_ROOT / "skills").resolve(strict=False),
)

_SAFE_ID_RE = re.compile(r"[^a-zA-Z0-9_-]+")
_HEADER_START_RE = re.compile(rb"^[A-Za-z][A-Za-z0-9-]*:")
_STRICT_DECIMAL_RE = re.compile(r"^[0-9]+$")


class ToolDomainError(Exception):
    """Recoverable domain failure returned as MCP ``isError: true``."""


def _read_server_version() -> str:
    ver_file = REPO_ROOT / "VERSION"
    try:
        text = ver_file.read_text(encoding="utf-8").strip()
        if text:
            return text
    except OSError:
        pass
    return "0.0.0"


def _sanitize_id(raw: str) -> str:
    cleaned = _SAFE_ID_RE.sub("_", raw.strip()).strip("_")
    return cleaned[:64] or "asset"


def _reject_json_constant(token: str) -> Any:
    raise ValueError(f"Non-finite JSON constant rejected: {token}")


def _strict_json_loads(raw_text: str) -> Any:
    return json.loads(raw_text, parse_constant=_reject_json_constant)


def _format_mcp_json(payload: Any, max_lines: int = MAX_PRETTY_LINES) -> str:
    """Format JSON with indent=2 when <= max_lines, else compact single-line."""
    pretty = json.dumps(payload, indent=2, ensure_ascii=False, allow_nan=False)
    if len(pretty.splitlines()) <= max_lines:
        return pretty
    return json.dumps(payload, separators=(",", ":"), ensure_ascii=False, allow_nan=False)


def _atomic_write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    try:
        try:
            fh = os.fdopen(fd, "w", encoding="utf-8")
        except Exception:
            os.close(fd)
            raise
        with fh:
            fh.write(text)
            fh.flush()
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _parse_allowed_dirs(
    extra_dirs: list[str] | tuple[str, ...] | None = None,
    env_value: str | None = None,
) -> list[Path]:
    """Validate absolute, existing, non-root directories from CLI + env."""
    candidates: list[str] = []
    if env_value is None:
        env_value = os.environ.get("VOXELSTACK_MCP_ALLOWED_DIRS", "")
    if env_value:
        candidates.extend(env_value.split(os.pathsep))
    if extra_dirs:
        candidates.extend(extra_dirs)

    validated: list[Path] = []
    seen: set[Path] = set()
    for raw in candidates:
        tok = raw.strip()
        if not tok or "\x00" in tok:
            continue
        p = Path(tok)
        if not p.is_absolute():
            continue
        if p == Path(p.anchor):
            continue
        try:
            if not p.is_dir():
                continue
            rp = p.resolve(strict=True)
        except (ValueError, OSError, RuntimeError):
            continue
        if rp == Path(rp.anchor) or not rp.is_dir():
            continue
        if rp not in seen:
            seen.add(rp)
            validated.append(rp)
    return validated


def _rewrap_look_round_6pass(im: Any) -> Any:
    """Non-destructively re-wrap a 6-pass Look-Round horizontal strip into 3x2."""
    from PIL import Image

    w, h = im.size
    pad_x = 8
    # inverse_ref.render_look_round_strip lays out 6 columns separated by pad_x=8
    if w > 2 * h and w > 7 * pad_x and (w - 7 * pad_x) % 6 == 0:
        col_w = (w - 7 * pad_x) // 6
        if col_w >= 68:
            grid_w = 3 * col_w + 4 * pad_x
            grid_h = 2 * h + 3 * pad_x
            canvas = Image.new("RGB", (grid_w, grid_h), (14, 17, 22))
            for idx in range(6):
                ox = pad_x + idx * (col_w + pad_x)
                crop = im.crop((ox, 0, ox + col_w, h))
                try:
                    row, col = divmod(idx, 3)
                    dx = pad_x + col * (col_w + pad_x)
                    dy = pad_x + row * (h + pad_x)
                    canvas.paste(crop, (dx, dy))
                finally:
                    crop.close()
            return canvas
    return None


def _encode_mcp_png(
    png_path: Path,
    *,
    max_dim: int = MAX_PNG_DIM,
    max_b64_bytes: int = MAX_PNG_B64_BYTES,
    max_raw_bytes: int = MAX_PNG_RAW_BYTES,
) -> tuple[dict[str, Any] | None, str | None]:
    """Encode PNG to an MCP image content block without modifying the artifact on disk."""
    try:
        st = png_path.stat()
    except OSError as exc:
        return None, f"png_stat_failed: {exc}"
    if not png_path.is_file():
        return None, "png_not_a_file"

    from PIL import Image
    from engine.image_safety import open_image_safe

    try:
        with open_image_safe(png_path) as im:
            w, h = im.size
            if w <= 0 or h <= 0:
                return None, "png_empty_dimensions"

            # Fast path: file is within raw size & dimension limits -> encode directly.
            if st.st_size <= max_raw_bytes and max(w, h) <= max_dim:
                with png_path.open("rb") as fh:
                    raw = fh.read(max_raw_bytes + 1)
                if len(raw) <= max_raw_bytes:
                    b64 = base64.b64encode(raw).decode("ascii")
                    if len(b64) <= max_b64_bytes:
                        return {"type": "image", "data": b64, "mimeType": "image/png"}, None

            # Non-destructive transform path: re-wrap 6-pass Look-Round or NEAREST downscale.
            work_im = im.copy()
            owns_work = True
            try:
                rewrapped = _rewrap_look_round_6pass(work_im)
                if rewrapped is not None:
                    work_im.close()
                    work_im = rewrapped
                    w, h = work_im.size

                if max(w, h) > max_dim:
                    factor = max(2, math.ceil(max(w, h) / float(max_dim)))
                    new_w = max(1, w // factor)
                    new_h = max(1, h // factor)
                    # Guarantee strictly <= max_dim even for odd sizes.
                    while max(new_w, new_h) > max_dim and max(new_w, new_h) > 1:
                        factor += 1
                        new_w = max(1, w // factor)
                        new_h = max(1, h // factor)
                    resized = work_im.resize((new_w, new_h), Image.Resampling.NEAREST)
                    work_im.close()
                    work_im = resized

                buf = io.BytesIO()
                work_im.save(buf, format="PNG", optimize=True)
                raw = buf.getvalue()
                b64 = base64.b64encode(raw).decode("ascii")
                if len(b64) > max_b64_bytes:
                    return None, f"base64_exceeds_limit ({len(b64)} > {max_b64_bytes})"
                return {"type": "image", "data": b64, "mimeType": "image/png"}, None
            finally:
                if owns_work:
                    work_im.close()
    except Exception as exc:
        return None, f"png_encode_failed: {exc}"


def _read_exact(stream: BinaryIO, count: int) -> bytes | None:
    """Read exactly ``count`` bytes handling short Linux pipe reads."""
    chunks: list[bytes] = []
    remaining = count
    while remaining > 0:
        chunk = stream.read(remaining)
        if not chunk:
            return None
        chunks.append(chunk)
        remaining -= len(chunk)
    return b"".join(chunks)


def _drain_to_newline(stream: BinaryIO, chunk_size: int = MAX_NDJSON_DRAIN_CHUNK) -> bool:
    """Drain up to and including the next ``\\n`` without eating subsequent messages."""
    while True:
        buf = stream.readline(chunk_size)
        if not buf:
            return False
        if buf.endswith(b"\n"):
            return True


def _is_header_first_line(line: bytes) -> bool:
    low = line.lstrip().lower()
    if low.startswith((b"{", b"[", b'"')):
        return False
    if low.startswith((b"content-length:", b"content-type:")):
        return True
    return bool(_HEADER_START_RE.match(line))


def _read_rpc_message(stream: BinaryIO) -> tuple[str, bytes | None, tuple[int, str] | None, bool]:
    """Read one framed RPC message from binary ``stream``.

    Returns ``(framing, payload_bytes, protocol_error, fatal_close)`` where
    ``framing`` is ``"ndjson"``, ``"content-length"``, or ``"eof"``.
    """
    while True:
        first = stream.readline(MAX_HEADER_LINE_BYTES + 1)
        if not first:
            return "eof", None, None, True

        if _is_header_first_line(first):
            headers: list[bytes] = [first]
            if not first.endswith(b"\n") or len(first) > MAX_HEADER_LINE_BYTES:
                return "content-length", None, (-32600, "Invalid Request: header line exceeds limit"), True

            # Read remaining header lines up to blank separator.
            hdr_error: str | None = None
            while True:
                if len(headers) >= MAX_HEADERS:
                    hdr_error = "Invalid Request: too many headers"
                    break
                hline = stream.readline(MAX_HEADER_LINE_BYTES + 1)
                if not hline:
                    return "eof", None, None, True
                if not hline.endswith(b"\n") or len(hline) > MAX_HEADER_LINE_BYTES:
                    return "content-length", None, (-32600, "Invalid Request: header line exceeds limit"), True
                if hline in (b"\r\n", b"\n"):
                    break
                headers.append(hline)

            if hdr_error is not None:
                return "content-length", None, (-32600, hdr_error), True

            content_length: int | None = None
            for raw_hdr in headers:
                try:
                    text = raw_hdr.decode("ascii")
                except UnicodeDecodeError:
                    return "content-length", None, (-32600, "Invalid Request: non-ASCII header"), True
                stripped = text.rstrip("\r\n")
                if ":" not in stripped:
                    return "content-length", None, (-32600, "Invalid Request: malformed header"), True
                name, value = stripped.split(":", 1)
                name_l = name.strip().lower()
                val_s = value.strip()
                if name_l == "content-length":
                    if not _STRICT_DECIMAL_RE.match(val_s):
                        return (
                            "content-length",
                            None,
                            (-32600, "Invalid Request: non-decimal or negative Content-Length"),
                            True,
                        )
                    cl_val = int(val_s)
                    if cl_val <= 0 or cl_val > MAX_RPC_BYTES:
                        return (
                            "content-length",
                            None,
                            (-32600, f"Invalid Request: Content-Length out of bounds (1..{MAX_RPC_BYTES})"),
                            True,
                        )
                    if content_length is not None and content_length != cl_val:
                        return (
                            "content-length",
                            None,
                            (-32600, "Invalid Request: conflicting duplicate Content-Length"),
                            True,
                        )
                    content_length = cl_val

            if content_length is None:
                return "content-length", None, (-32600, "Invalid Request: missing Content-Length header"), True

            body = _read_exact(stream, content_length)
            if body is None:
                return "eof", None, None, True
            return "content-length", body, None, False

        # NDJSON framing path.
        if first.endswith(b"\n"):
            if not first.strip():
                continue
            return "ndjson", first.rstrip(b"\r\n"), None, False

        # Line longer than MAX_HEADER_LINE_BYTES without '\n': read up to MAX_RPC_BYTES + 1 total.
        rem_cap = (MAX_RPC_BYTES + 1) - len(first)
        rest = stream.readline(rem_cap) if rem_cap > 0 else b""
        combined = first + rest
        if not rest and not combined.endswith(b"\n"):
            # Clean EOF without trailing newline: if <= MAX_RPC_BYTES, treat as final line.
            if len(combined) <= MAX_RPC_BYTES:
                if not combined.strip():
                    return "eof", None, None, True
                return "ndjson", combined.rstrip(b"\r\n"), None, False
        if len(combined) > MAX_RPC_BYTES or not combined.endswith(b"\n"):
            got_nl = combined.endswith(b"\n") or _drain_to_newline(stream)
            return (
                "ndjson",
                None,
                (-32600, f"Invalid Request: NDJSON line exceeds {MAX_RPC_BYTES} bytes"),
                not got_nl,
            )
        if not combined.strip():
            continue
        return "ndjson", combined.rstrip(b"\r\n"), None, False


def _write_rpc_message(stream: BinaryIO, framing: str, payload: dict[str, Any]) -> None:
    encoded = json.dumps(payload, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")
    if framing == "content-length":
        header = f"Content-Length: {len(encoded)}\r\n\r\n".encode("ascii")
        stream.write(header + encoded)
    else:
        stream.write(encoded + b"\n")
    stream.flush()


def _error_response(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": code, "message": message},
    }


def _tool_definitions() -> list[dict[str, Any]]:
    """Exact 8 semantic tools with non-union, ``additionalProperties: false`` schemas."""
    biome_desc = "2D Track B biome palette: temperate, desert, arctic, urban_ruins, or archipelago."
    role_desc = "Asset role: infantry, vehicle, aircraft, building, or any."
    return [
        {
            "name": "studio_route_doc",
            "description": "Progressive-disclosure router returning VoxelStack Studio docs or JSON schemas for a topic.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "topic": {"type": "string", "description": "Doc-route topic name or alias (e.g. csg, ply, vfx, skills)."},
                    "schema_json": {"type": "boolean", "description": "Return structured JSON schema payload when true."},
                },
                "required": ["topic"],
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_tournament",
            "description": "Render and rank 2..5 homogeneous asset or VFX candidates at 1x gameplay scale (<= 1536 px PNG).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "candidate_paths": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Paths to candidate .vsvox, vscsg/vsply, or vsvfx JSON files.",
                    },
                    "candidate_specs_json": {
                        "type": "array",
                        "items": {"type": "string"},
                        "description": "Inline JSON spec strings for candidates (total with paths must be 2..5).",
                    },
                    "biome": {"type": "string", "description": biome_desc},
                    "role": {"type": "string", "description": role_desc},
                    "out_dir": {"type": "string", "description": "Optional jailed output directory."},
                    "include_image": {"type": "boolean", "description": "Include Vision-safe PNG image block (default true)."},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_audit_asset",
            "description": "Compile asset to .vsvox, render 6-pass look-round strip, validate, and run aesthetic QA.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Path to .vsvox, vscsg/1-2, or vsply/1 JSON file."},
                    "inline_spec_json": {"type": "string", "description": "Inline vscsg/1-2 or vsply/1 JSON spec string."},
                    "role": {"type": "string", "description": role_desc},
                    "biome": {"type": "string", "description": biome_desc},
                    "yaw": {"type": "number", "description": "Camera yaw angle in degrees (default 45.0)."},
                    "elev": {"type": "number", "description": "Optional camera elevation angle in degrees."},
                    "ref_path": {"type": "string", "description": "Optional jailed reference RGBA PNG path."},
                    "include_image": {"type": "boolean", "description": "Include Vision-safe 3x2 look-round PNG (default true)."},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_audit_vfx",
            "description": "Compile a vsvfx/1 spec, run visual QA, render contact strip, and optionally emit GIF.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Path to vsvfx/1 JSON spec file."},
                    "inline_spec_json": {"type": "string", "description": "Inline vsvfx/1 JSON spec string."},
                    "frames": {"type": "integer", "description": "Contact strip frame count (4..16, default 8)."},
                    "emit_gif": {"type": "boolean", "description": "Also render pure-Pillow preview GIF."},
                    "include_image": {"type": "boolean", "description": "Include Vision-safe contact strip PNG (default true)."},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_auto_repair",
            "description": "Run numerical/structural RFC-6902 auto-repair on a vscsg/vsply or vsvfx/1 spec.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Path to vscsg/1-2, vsply/1, or vsvfx/1 JSON file."},
                    "inline_spec_json": {"type": "string", "description": "Inline spec JSON string."},
                    "biome": {"type": "string", "description": biome_desc},
                    "role": {"type": "string", "description": role_desc},
                    "out_path": {"type": "string", "description": "Optional jailed output path for repaired JSON spec."},
                    "include_spec": {"type": "boolean", "description": "Include repaired_spec inline in JSON response (default false)."},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_export_bundle",
            "description": "Export a validated asset or map into path_a, spritesheet, aseprite, single_html, or terrain_2d format.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Jailed path to .vsvox, vscsg/vsply, vsvfx/1, or .vsmap.json."},
                    "format": {
                        "type": "string",
                        "description": "Export format: path_a, spritesheet, aseprite, single_html, or terrain_2d.",
                    },
                    "out_dir": {"type": "string", "description": "Jailed output directory."},
                    "asset_id": {"type": "string", "description": "Optional sanitized asset identifier."},
                    "dirs": {"type": "integer", "description": "Spritesheet direction count (default 16)."},
                    "fps": {"type": "integer", "description": "VFX spritesheet FPS (default 12)."},
                    "cell_px": {"type": "integer", "description": "VFX spritesheet cell size in px (default 64)."},
                    "export_scale": {"type": "number", "description": "Path A export scale factor (default 1.0)."},
                    "include_image": {"type": "boolean", "description": "Include preview PNG if produced (default true)."},
                },
                "required": ["source_path", "format", "out_dir"],
                "additionalProperties": False,
            },
        },
        {
            "name": "scene_headless_capture",
            "description": "Run headless or Vulkan Godot 4.4.1 in-situ scene critic returning metrics and 2x2 proof board.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "map_name": {"type": "string", "description": "Built-in map name or jailed .vsmap.json path."},
                    "vfx_preset": {"type": "string", "description": "Built-in VFX preset name or jailed .vsvfx.json path."},
                    "playtest_scenario": {"type": "string", "description": "Optional playtest scenario name or jailed JSON path."},
                    "mode": {"type": "string", "description": "Capture mode: headless or vulkan (default headless)."},
                    "out_dir": {"type": "string", "description": "Optional jailed output directory."},
                    "include_image": {"type": "boolean", "description": "Include Vision-safe 2x2 proof board PNG (default true)."},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "sim_run_probe",
            "description": "Run deterministic pure-int64 RTS lockstep simulation probe via cli.py sim-probe.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "factions": {"type": "string", "description": "Comma-separated 2..3 factions (default vanguard,synapse)."},
                    "ticks": {"type": "integer", "description": "Simulation ticks in [10, 2400] (default 600)."},
                    "map": {"type": "string", "description": "Bare .vsmap.json filename or res://rts_template/maps/<name>.vsmap.json."},
                    "seed": {"type": "integer", "description": "Deterministic simulation seed (default 1337)."},
                },
                "additionalProperties": False,
            },
        },
    ]


TOOL_DEFINITIONS: list[dict[str, Any]] = _tool_definitions()
TOOL_SCHEMA_MAP: dict[str, dict[str, Any]] = {t["name"]: t["inputSchema"] for t in TOOL_DEFINITIONS}


def _validate_value_type(value: Any, schema: dict[str, Any], field_name: str) -> str | None:
    expected = schema.get("type")
    if expected == "string":
        return None if isinstance(value, str) else f"Argument '{field_name}' must be a string"
    if expected == "boolean":
        return None if isinstance(value, bool) else f"Argument '{field_name}' must be a boolean"
    if expected == "integer":
        return None if (isinstance(value, int) and not isinstance(value, bool)) else f"Argument '{field_name}' must be an integer"
    if expected == "number":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return f"Argument '{field_name}' must be a finite number"
        if not math.isfinite(float(value)):
            return f"Argument '{field_name}' must be a finite number"
        return None
    if expected == "array":
        if not isinstance(value, list):
            return f"Argument '{field_name}' must be an array"
        item_schema = schema.get("items") or {}
        for idx, item in enumerate(value):
            err = _validate_value_type(item, item_schema, f"{field_name}[{idx}]")
            if err is not None:
                return err
        return None
    return f"Unsupported schema type for '{field_name}'"


def _validate_tool_args(tool_name: str, args: dict[str, Any]) -> str | None:
    schema = TOOL_SCHEMA_MAP[tool_name]
    props = schema.get("properties") or {}
    if schema.get("additionalProperties") is False:
        extra = [k for k in args.keys() if k not in props]
        if extra:
            return f"Unexpected argument(s) for '{tool_name}': {sorted(extra)}"
    for req_key in schema.get("required") or ():
        if req_key not in args:
            return f"Missing required argument '{req_key}' for '{tool_name}'"
    for key, val in args.items():
        if key in props:
            err = _validate_value_type(val, props[key], key)
            if err is not None:
                return err
    return None


def _check_enum(value: str, allowed: frozenset[str], name: str) -> str:
    if value not in allowed:
        raise ToolDomainError(f"Invalid {name} '{value}' (allowed: {sorted(allowed)})")
    return value


def _looks_path_like(raw: str) -> bool:
    return ("/" in raw) or ("\\" in raw) or raw.lower().endswith(".json") or raw.startswith(".")


def _parse_inline_spec(raw_json: str, label: str = "inline_spec_json") -> dict[str, Any]:
    try:
        parsed = _strict_json_loads(raw_json)
    except (json.JSONDecodeError, ValueError) as exc:
        raise ToolDomainError(f"Invalid JSON in {label}: {exc}") from exc
    if not isinstance(parsed, dict):
        raise ToolDomainError(f"{label} must decode to a JSON object")
    return parsed


def _check_symlink_loop(candidate: Path) -> None:
    """Detect symlink loops explicitly even when resolve(strict=False) would skip them."""
    cur = candidate
    for part_check in (cur, *cur.parents):
        try:
            is_sym = part_check.is_symlink()
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                raise ToolDomainError(f"Symlink loop rejected: {candidate}") from exc
            raise ToolDomainError(f"Invalid path '{candidate}': {exc}") from exc
        if is_sym:
            try:
                part_check.resolve(strict=True)
            except FileNotFoundError:
                # Broken symlink is handled separately by caller (must_exist / for_write).
                continue
            except (OSError, RuntimeError) as exc:
                raise ToolDomainError(f"Unresolvable or cyclic symlink rejected: {candidate} ({exc})") from exc


class McpServer:
    """Stream-injectable MCP stdio JSON-RPC 2.0 server with strict path jail."""

    def __init__(
        self,
        in_stream: BinaryIO,
        out_stream: BinaryIO,
        *,
        allowed_dirs: list[str] | tuple[str, ...] | None = None,
        env_allowed_dirs: str | None = None,
    ) -> None:
        self._in = in_stream
        self._out = out_stream
        self._temp_dir_obj = tempfile.TemporaryDirectory(prefix="vs_mcp_")
        self._session_dir = Path(self._temp_dir_obj.name).resolve(strict=True)
        self._closed = False

        roots: list[Path] = [REPO_ROOT.resolve(strict=True), self._session_dir]
        for extra in _parse_allowed_dirs(allowed_dirs, env_allowed_dirs):
            if extra not in roots:
                roots.append(extra)
        self._allowed_roots: tuple[Path, ...] = tuple(roots)
        self._server_version = _read_server_version()

        self._handlers: dict[str, Callable[[dict[str, Any]], dict[str, Any]]] = {
            "studio_route_doc": self._tool_studio_route_doc,
            "craft_tournament": self._tool_craft_tournament,
            "craft_audit_asset": self._tool_craft_audit_asset,
            "craft_audit_vfx": self._tool_craft_audit_vfx,
            "craft_auto_repair": self._tool_craft_auto_repair,
            "craft_export_bundle": self._tool_craft_export_bundle,
            "scene_headless_capture": self._tool_scene_headless_capture,
            "sim_run_probe": self._tool_sim_run_probe,
        }

    def close(self) -> None:
        """Clean up server-owned temporary directory only (never caller streams)."""
        if not self._closed:
            self._closed = True
            self._temp_dir_obj.cleanup()

    def __enter__(self) -> McpServer:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.close()

    def _new_work_dir(self, prefix: str) -> Path:
        d = self._session_dir / f"{prefix}_{uuid.uuid4().hex[:10]}"
        d.mkdir(parents=True, exist_ok=True)
        return d

    def _resolve_safe_path(
        self,
        raw_path: str,
        *,
        for_write: bool = False,
        must_exist: bool = False,
    ) -> Path:
        if not raw_path or "\x00" in raw_path:
            raise ToolDomainError("Invalid empty or NUL-containing path")
        if "\\" in raw_path:
            raise ToolDomainError(f"Backslashes are not permitted in paths: {raw_path!r}")
        if any(seg == ".." for seg in raw_path.split("/")):
            raise ToolDomainError(f"Parent traversal '..' is not permitted: {raw_path!r}")

        p = Path(raw_path)
        candidate = p if p.is_absolute() else (REPO_ROOT / p)

        _check_symlink_loop(candidate)

        try:
            resolved = candidate.resolve(strict=False)
        except (ValueError, OSError, RuntimeError) as exc:
            raise ToolDomainError(f"Path resolution failed for {raw_path!r}: {exc}") from exc

        if not any(resolved.is_relative_to(root) for root in self._allowed_roots):
            raise ToolDomainError(f"Path is outside allowed workspace roots: {raw_path!r}")

        if for_write:
            if candidate.is_symlink():
                try:
                    exists_ok = candidate.exists()
                except OSError as exc:
                    raise ToolDomainError(f"Invalid write-target symlink {raw_path!r}: {exc}") from exc
                if not exists_ok:
                    raise ToolDomainError(f"Broken write-target symlink rejected: {raw_path!r}")
            for forbidden in _FORBIDDEN_WRITE_PATHS:
                if resolved.is_relative_to(forbidden):
                    raise ToolDomainError(f"Write target is in a protected path: {raw_path!r}")

        if must_exist:
            try:
                resolved_strict = candidate.resolve(strict=True)
            except FileNotFoundError as exc:
                raise ToolDomainError(f"File not found: {raw_path!r}") from exc
            except (ValueError, OSError, RuntimeError) as exc:
                raise ToolDomainError(f"Path resolution failed for {raw_path!r}: {exc}") from exc
            if not any(resolved_strict.is_relative_to(root) for root in self._allowed_roots):
                raise ToolDomainError(f"Resolved symlink escapes allowed workspace roots: {raw_path!r}")
            return resolved_strict

        return resolved

    def _compile_spec_to_vsvox(
        self,
        spec: dict[str, Any],
        out_dir: Path,
        *,
        asset_id: str,
        base_dir: Path | None = None,
    ) -> tuple[Path, str, dict[str, Any] | None]:
        from engine import csg_voxel as engine_csg
        from engine import ply_dsl as engine_ply
        from engine import presets as engine_presets
        from engine import vsvox as engine_vsvox

        schema_tag = str(spec.get("schema") or "vscsg/2")
        if schema_tag == "vsvfx/1":
            raise ToolDomainError("vsvfx/1 specs are not 3D voxel assets; use craft_audit_vfx")
        preset = engine_presets.get_default_preset("armor")
        ao_strength = float(preset.get("ao_strength", 0.35))

        if schema_tag == engine_ply.PLY_SCHEMA:
            val = engine_ply.ply_validate(spec)
            if not val.get("ok"):
                raise ToolDomainError(f"Invalid vsply/1 spec: {(val.get('errors') or [])[:3]}")
            built = engine_ply.build_vsvox_from_ply(
                spec,
                out_dir=str(out_dir),
                asset_id=asset_id,
                ao_strength=ao_strength,
                strict=True,
            )
            return Path(built["vsvox_path"]), schema_tag, None

        val = engine_csg.csg_validate(spec, base_dir=base_dir)
        if not val.get("ok"):
            raise ToolDomainError(f"Invalid {schema_tag} spec: {(val.get('errors') or [])[:3]}")
        bundle = engine_csg.compile_csg_spec(spec, strict=True, base_dir=base_dir)
        vs_bytes = engine_csg.compiled_csg_to_vsvox_bytes(
            bundle,
            ao_strength=ao_strength,
            precompute_df="on",
            has_true_underside=True,
        )
        vs_path = engine_vsvox.write_vsvox_file(out_dir / f"{asset_id}.vsvox", vs_bytes)
        engine_vsvox.write_vsvox_manifest(vs_path, vs_bytes)
        return vs_path, schema_tag, bundle

    def _make_tool_result(
        self,
        payload: dict[str, Any],
        *,
        is_error: bool = False,
        png_path: Path | None = None,
        include_image: bool = False,
    ) -> dict[str, Any]:
        content: list[dict[str, Any]] = []
        img_block: dict[str, Any] | None = None
        if include_image and png_path is not None and not is_error:
            img_block, omit_reason = _encode_mcp_png(png_path)
            if omit_reason is not None:
                payload = dict(payload)
                payload["image_omitted_reason"] = omit_reason
        content.append({"type": "text", "text": _format_mcp_json(payload)})
        if img_block is not None:
            content.append(img_block)
        return {"content": content, "isError": is_error}

    # --- Tool implementations ---

    def _tool_studio_route_doc(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import doc_router

        topic = args["topic"].strip()
        if not topic:
            raise ToolDomainError("Argument 'topic' must be non-empty")
        schema_json = bool(args.get("schema_json", False))
        try:
            if schema_json:
                data = doc_router.get_doc_route_schema(topic)
            else:
                data = doc_router.resolve_doc_route(topic, REPO_ROOT)
        except (KeyError, ValueError) as exc:
            raise ToolDomainError(str(exc)) from exc
        payload = {"ok": True, "topic": topic, "schema_json": schema_json, "result": data}
        return self._make_tool_result(payload)

    def _tool_craft_tournament(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.aesthetic_qa import render_candidate_tournament

        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome")
        role = _check_enum(args.get("role", "any"), _VALID_ROLES, "role")
        include_image = bool(args.get("include_image", True))

        candidates: list[Any] = []
        for raw_p in args.get("candidate_paths") or []:
            rp = self._resolve_safe_path(raw_p, must_exist=True)
            if not rp.is_file():
                raise ToolDomainError(f"Candidate path is not a file: {raw_p!r}")
            candidates.append(rp)
        for idx, raw_s in enumerate(args.get("candidate_specs_json") or []):
            spec = _parse_inline_spec(raw_s, label=f"candidate_specs_json[{idx}]")
            candidates.append(spec)

        if len(candidates) < 2 or len(candidates) > 5:
            raise ToolDomainError(f"craft_tournament requires 2..5 total candidates (got {len(candidates)})")

        if "out_dir" in args:
            out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
            out_dir.mkdir(parents=True, exist_ok=True)
        else:
            out_dir = self._new_work_dir("tournament")

        strip_path = out_dir / "tournament_strip.png"
        report_path = out_dir / "tournament_report.json"
        try:
            report = render_candidate_tournament(
                candidates,
                strip_path,
                biome=biome,
                role=role,
                report_path=report_path,
            )
        except (ValueError, OSError, json.JSONDecodeError) as exc:
            raise ToolDomainError(f"Tournament failed: {exc}") from exc

        payload = {
            "ok": True,
            "schema": report.get("schema"),
            "biome": biome,
            "role": role,
            "winner_label": report.get("winner_label"),
            "winner_id": report.get("winner_id"),
            "winner_index": report.get("winner_index"),
            "preview_scale": report.get("preview_scale"),
            "grid_layout": report.get("grid_layout"),
            "strip_path": str(strip_path),
            "report_path": str(report_path),
            "rankings": report.get("rankings"),
        }
        return self._make_tool_result(payload, png_path=strip_path, include_image=include_image)

    def _tool_craft_audit_asset(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.aesthetic_qa import audit_asset_aesthetics
        from engine import inverse_ref as engine_inv
        from engine import roster_builder as engine_roster

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        if has_path == has_inline:
            raise ToolDomainError("Specify exactly one of 'source_path' or 'inline_spec_json'")

        role = _check_enum(args.get("role", "any"), _VALID_ROLES, "role")
        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome")
        yaw = float(args.get("yaw", 45.0))
        elev = float(args["elev"]) if "elev" in args else None
        include_image = bool(args.get("include_image", True))

        ref_path_resolved: Path | None = None
        if "ref_path" in args:
            ref_path_resolved = self._resolve_safe_path(args["ref_path"], must_exist=True)
            if not ref_path_resolved.is_file():
                raise ToolDomainError(f"ref_path is not a file: {args['ref_path']!r}")

        work_dir = self._new_work_dir("audit_asset")
        compiled_bundle: dict[str, Any] | None = None
        schema_tag = "vsvox"

        try:
            if has_path:
                src = self._resolve_safe_path(args["source_path"], must_exist=True)
                if not src.is_file():
                    raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
                if src.suffix.lower() == ".json":
                    spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                    aid = _sanitize_id(str(spec.get("asset_id") or src.stem))
                    vs_path, schema_tag, compiled_bundle = self._compile_spec_to_vsvox(
                        spec, work_dir, asset_id=aid, base_dir=src.parent
                    )
                else:
                    aid = _sanitize_id(src.stem)
                    vs_path = src
            else:
                spec = _parse_inline_spec(args["inline_spec_json"])
                aid = _sanitize_id(str(spec.get("asset_id") or "inline_asset"))
                vs_path, schema_tag, compiled_bundle = self._compile_spec_to_vsvox(
                    spec, work_dir, asset_id=aid, base_dir=None
                )

            lr = engine_inv.render_look_round_strip(
                str(vs_path),
                work_dir,
                yaw_deg=yaw,
                elev_deg=elev,
                asset_id=aid,
                ref_image_path=str(ref_path_resolved) if ref_path_resolved is not None else None,
                compiled_bundle=compiled_bundle,
            )
            vr = engine_roster.validate_vsvox_file(vs_path, role=role)
            aes = audit_asset_aesthetics(
                vs_path,
                biome=biome,
                role=role,
                yaw_deg=yaw,
                elev_deg=elev,
                compiled_bundle=compiled_bundle,
            )
        except ToolDomainError:
            raise
        except (ValueError, OSError, EOFError, json.JSONDecodeError) as exc:
            raise ToolDomainError(f"Asset audit failed: {exc}") from exc

        strip_path = Path(lr["strip_path"])
        lr_aud = lr.get("audit") or {}
        payload = {
            "ok": bool(vr.get("ok", False)) and bool(aes.get("ok", False)),
            "asset_id": aid,
            "schema": schema_tag,
            "role": role,
            "biome": biome,
            "validation_ok": bool(vr.get("ok", False)),
            "errors": list(vr.get("errors") or [])[:6],
            "warnings": (list(lr_aud.get("warnings") or []) + list(vr.get("warnings") or []))[:8],
            "aesthetic_summary": aes.get("summary"),
            "aesthetic_score": aes.get("aesthetic_score"),
            "strip_path": str(strip_path),
            "audit_path": str(lr.get("audit_path")),
        }
        return self._make_tool_result(payload, png_path=strip_path, include_image=include_image)

    def _tool_craft_audit_vfx(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import vfx_tree as engine_vfx

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        if has_path == has_inline:
            raise ToolDomainError("Specify exactly one of 'source_path' or 'inline_spec_json'")

        frames = int(args.get("frames", 8))
        if frames < 4 or frames > 16:
            raise ToolDomainError(f"frames must be in [4, 16] (got {frames})")
        emit_gif = bool(args.get("emit_gif", False))
        include_image = bool(args.get("include_image", True))

        if has_path:
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            if not src.is_file():
                raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
            spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
            aid = _sanitize_id(str(spec.get("id") or src.stem))
        else:
            spec = _parse_inline_spec(args["inline_spec_json"])
            aid = _sanitize_id(str(spec.get("id") or "inline_vfx"))

        if str(spec.get("schema") or "") != "vsvfx/1":
            raise ToolDomainError(f"Expected schema 'vsvfx/1' (got {spec.get('schema')!r})")

        compiled, report = engine_vfx.compile_vfx_tree(spec)
        if not report.get("ok") or compiled is None:
            raise ToolDomainError(f"vsvfx/1 compile failed: {(report.get('errors') or [])[:4]}")

        work_dir = self._new_work_dir("audit_vfx")
        strip_path = work_dir / f"{aid}_vfx_strip.png"
        vqa = engine_vfx.audit_vfx_visual_qa(compiled)
        strip_res = engine_vfx.render_vfx_contact_strip(compiled, strip_path, num_frames=frames)
        final_strip = Path(strip_res.get("strip_path") or strip_path)

        payload: dict[str, Any] = {
            "ok": bool(vqa.get("ok", False)),
            "asset_id": aid,
            "schema": "vsvfx/1",
            "degraded": bool(report.get("degraded", False)),
            "palette_locked": bool(report.get("palette_locked", False)),
            "visual_qa": vqa,
            "budget": report.get("budget") or compiled.get("budget") or {},
            "warnings": list(report.get("warnings") or [])[:6],
            "strip_path": str(final_strip),
        }
        if emit_gif:
            gif_path = work_dir / f"{aid}_vfx.gif"
            gif_res = engine_vfx.render_vfx_gif(compiled, gif_path)
            payload["gif_path"] = str(gif_res.get("gif_path") or gif_path)

        return self._make_tool_result(payload, png_path=final_strip, include_image=include_image)

    def _tool_craft_auto_repair(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.agent_loop import auto_repair_spec

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        if has_path == has_inline:
            raise ToolDomainError("Specify exactly one of 'source_path' or 'inline_spec_json'")

        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome")
        role = _check_enum(args.get("role", "any"), _VALID_ROLES, "role")
        include_spec = bool(args.get("include_spec", False))

        base_dir: Path | None = None
        if has_path:
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            if not src.is_file():
                raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
            spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
            aid = _sanitize_id(str(spec.get("asset_id") or spec.get("id") or src.stem))
            base_dir = src.parent
        else:
            spec = _parse_inline_spec(args["inline_spec_json"])
            aid = _sanitize_id(str(spec.get("asset_id") or spec.get("id") or "repaired"))

        if "out_path" in args:
            out_path = self._resolve_safe_path(args["out_path"], for_write=True)
        else:
            out_path = self._new_work_dir("auto_repair") / f"{aid}.repaired.json"

        try:
            res = auto_repair_spec(spec, biome=biome, role=role, base_dir=base_dir)
        except (ValueError, OSError, KeyError) as exc:
            raise ToolDomainError(f"Auto-repair failed: {exc}") from exc

        repaired = res.get("repaired_spec")
        if isinstance(repaired, dict):
            _atomic_write_text(out_path, json.dumps(repaired, indent=2, ensure_ascii=False) + "\n")

        payload: dict[str, Any] = {
            "ok": bool(res.get("ok", False)),
            "schema": res.get("schema"),
            "changed": bool(res.get("changed", False)),
            "before_ok": bool(res.get("before_ok", False)),
            "after_ok": bool(res.get("after_ok", False)),
            "patch_count": len(res.get("patch_log") or []),
            "patch_log": list(res.get("patch_log") or [])[:12],
            "out_path": str(out_path),
        }
        if include_spec:
            payload["repaired_spec"] = repaired
        return self._make_tool_result(payload)

    def _tool_craft_export_bundle(self, args: dict[str, Any]) -> dict[str, Any]:
        fmt = _check_enum(args["format"], _VALID_EXPORT_FORMATS, "format")
        src = self._resolve_safe_path(args["source_path"], must_exist=True)
        if not src.is_file():
            raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
        out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
        out_dir.mkdir(parents=True, exist_ok=True)
        include_image = bool(args.get("include_image", True))
        aid = _sanitize_id(args.get("asset_id") or src.stem.replace(".vsmap", ""))

        def _ensure_vsvox() -> Path:
            if src.suffix.lower() == ".vsvox":
                return src
            if src.suffix.lower() == ".json":
                spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                tmp_dir = self._new_work_dir("export_src")
                vs_p, _, _ = self._compile_spec_to_vsvox(spec, tmp_dir, asset_id=aid, base_dir=src.parent)
                return vs_p
            raise ToolDomainError(f"Unsupported source extension for format '{fmt}': {src.suffix}")

        preview_png: Path | None = None
        try:
            if fmt == "path_a":
                from engine.spritesheet_exporter import export_vsvox_to_path_a

                vs_path = _ensure_vsvox()
                scale = float(args.get("export_scale", 1.0))
                meta = export_vsvox_to_path_a(vs_path, out_dir, export_scale=scale, asset_id=aid)
                payload: dict[str, Any] = {
                    "ok": True,
                    "format": fmt,
                    "asset_id": aid,
                    "out_dir": str(out_dir),
                    "manifest_path": str(out_dir / "metadata.json"),
                    "summary": meta.get("summary") or {"export_scale": scale},
                }
            elif fmt == "spritesheet":
                if src.suffix.lower() == ".json":
                    spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                    if str(spec.get("schema") or "") == "vsvfx/1":
                        from engine import vfx_tree as engine_vfx

                        compiled, rep = engine_vfx.compile_vfx_tree(spec)
                        if not rep.get("ok") or compiled is None:
                            raise ToolDomainError(f"vsvfx/1 compile failed: {(rep.get('errors') or [])[:4]}")
                        fps = int(args.get("fps", 12))
                        cell_px = int(args.get("cell_px", 64))
                        meta = engine_vfx.export_vfx_spritesheet(
                            compiled, out_dir, asset_id=aid, fps=fps, cell_px=cell_px
                        )
                        diff_name = ((meta.get("maps") or {}).get("diffuse"))
                        if isinstance(diff_name, str):
                            preview_png = out_dir / diff_name
                        payload = {
                            "ok": True,
                            "format": fmt,
                            "asset_id": aid,
                            "out_dir": str(out_dir),
                            "sheet_json": str(out_dir / f"{aid}_sheet.json"),
                            "aseprite_json": str(out_dir / meta["aseprite_json"]) if meta.get("aseprite_json") else None,
                            "preview_png": str(preview_png) if preview_png else None,
                        }
                        return self._make_tool_result(payload, png_path=preview_png, include_image=include_image)

                from engine.spritesheet_exporter import export_vsvox_spritesheet

                vs_path = _ensure_vsvox()
                dirs = int(args.get("dirs", 16))
                if dirs not in (1, 4, 8, 16, 32):
                    raise ToolDomainError(f"dirs must be one of 1, 4, 8, 16, 32 (got {dirs})")
                meta = export_vsvox_spritesheet(vs_path, out_dir, dirs=dirs, asset_id=aid)
                diff_name = ((meta.get("maps") or {}).get("diffuse"))
                if isinstance(diff_name, str):
                    preview_png = out_dir / diff_name
                payload = {
                    "ok": True,
                    "format": fmt,
                    "asset_id": aid,
                    "out_dir": str(out_dir),
                    "sheet_json": str(out_dir / f"{aid}_sheet.json"),
                    "aseprite_json": str(out_dir / meta["aseprite_json"]) if meta.get("aseprite_json") else None,
                    "preview_png": str(preview_png) if preview_png else None,
                }
            elif fmt == "aseprite":
                from engine.aseprite_importer import export_vsvox_to_aseprite

                vs_path = _ensure_vsvox()
                out_ase = out_dir / f"{aid}.aseprite"
                meta = export_vsvox_to_aseprite(vs_path, out_ase)
                payload = {"ok": True, "format": fmt, "asset_id": aid, **meta}
            elif fmt == "single_html":
                from engine.html_exporter import export_vsvox_single_html

                vs_path = _ensure_vsvox()
                out_html = out_dir / f"{aid}.html"
                meta = export_vsvox_single_html(vs_path, out_html, title=aid)
                payload = {"ok": True, "format": fmt, **meta}
            else:  # terrain_2d
                from engine.tileset_exporter import export_vsmap_to_canvas2d_bundle

                meta = export_vsmap_to_canvas2d_bundle(src, out_dir)
                p_path = meta.get("preview_path")
                if isinstance(p_path, str):
                    preview_png = Path(p_path)
                payload = {
                    "ok": bool(meta.get("ok", True)),
                    "format": fmt,
                    "schema": meta.get("schema"),
                    "out_dir": str(out_dir),
                    "scene_path": meta.get("scene_path"),
                    "state_path": meta.get("state_path"),
                    "manifest_path": meta.get("manifest_path"),
                    "preview_path": meta.get("preview_path"),
                }
        except ToolDomainError:
            raise
        except (ValueError, OSError, KeyError, json.JSONDecodeError) as exc:
            raise ToolDomainError(f"Export '{fmt}' failed: {exc}") from exc

        return self._make_tool_result(payload, png_path=preview_png, include_image=include_image)

    def _tool_scene_headless_capture(self, args: dict[str, Any]) -> dict[str, Any]:
        mode = _check_enum(args.get("mode", "headless"), _VALID_SCENE_MODES, "mode")
        include_image = bool(args.get("include_image", True))

        map_name = args.get("map_name", "skirmish_valley")
        if not map_name or "\x00" in map_name or "\\" in map_name or ".." in map_name:
            raise ToolDomainError(f"Invalid map_name: {map_name!r}")
        if _looks_path_like(map_name):
            map_name = str(self._resolve_safe_path(map_name, must_exist=True))

        vfx_preset = args.get("vfx_preset", "artillery_explosion")
        if not vfx_preset or "\x00" in vfx_preset or "\\" in vfx_preset or ".." in vfx_preset:
            raise ToolDomainError(f"Invalid vfx_preset: {vfx_preset!r}")
        if _looks_path_like(vfx_preset):
            vfx_preset = str(self._resolve_safe_path(vfx_preset, must_exist=True))

        playtest_scenario: str | None = None
        if "playtest_scenario" in args:
            ps_raw = args["playtest_scenario"]
            if not ps_raw or "\x00" in ps_raw or "\\" in ps_raw or ".." in ps_raw:
                raise ToolDomainError(f"Invalid playtest_scenario: {ps_raw!r}")
            if _looks_path_like(ps_raw):
                playtest_scenario = str(self._resolve_safe_path(ps_raw, must_exist=True))
            else:
                playtest_scenario = ps_raw

        if "out_dir" in args:
            out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
            out_dir.mkdir(parents=True, exist_ok=True)
        else:
            out_dir = self._new_work_dir("scene_critic")

        # Lazy import so unit tests/startup don't fail before Godot is needed.
        from scripts.headless_scene_critic import run_scene_critic

        try:
            report = run_scene_critic(
                out_dir,
                map_name=map_name,
                vfx_preset=vfx_preset,
                playtest_scenario=playtest_scenario,
                mode=mode,
            )
        except Exception as exc:
            raise ToolDomainError(f"scene_headless_capture failed: {exc}") from exc

        if not isinstance(report, dict):
            raise ToolDomainError("scene_headless_capture returned non-dict report")
        is_ok = bool(report.get("ok", False))
        board_raw = report.get("proof_board_path") or report.get("board_path")
        board_path = Path(board_raw) if isinstance(board_raw, str) else None
        if board_path is not None and not board_path.is_file():
            board_path = None
        return self._make_tool_result(
            report,
            is_error=not is_ok,
            png_path=board_path,
            include_image=include_image and (board_path is not None),
        )

    def _tool_sim_run_probe(self, args: dict[str, Any]) -> dict[str, Any]:
        # 1. Factions validation (mirror server_routers/maps_roster.py)
        raw_factions = args.get("factions", "vanguard,synapse")
        factions = [tok.strip().lower() for tok in raw_factions.split(",") if tok.strip()]
        if len(factions) < 2 or len(factions) > 3:
            raise ToolDomainError(f"'factions' must contain 2..3 entries (got {len(factions)})")
        bad_factions = [f for f in factions if f not in _ALLOWED_SIM_FACTIONS]
        if bad_factions:
            raise ToolDomainError(
                f"Unsupported faction(s): {bad_factions} (allowed: {sorted(_ALLOWED_SIM_FACTIONS)})"
            )

        # 2. Strict map jail: bare filename or res://rts_template/maps/<name>.vsmap.json
        raw_map = str(args.get("map") or "skirmish_valley.vsmap.json").strip()
        if not raw_map or "\x00" in raw_map or "\\" in raw_map:
            raise ToolDomainError("Invalid 'map' parameter")
        res_prefix = "res://rts_template/maps/"
        map_name = raw_map[len(res_prefix):] if raw_map.startswith(res_prefix) else raw_map
        if ".." in map_name or "/" in map_name or not map_name.endswith(".vsmap.json"):
            raise ToolDomainError("Invalid 'map': must be a .vsmap.json filename inside rts_template/maps/")
        try:
            map_path = (_RTS_MAPS_DIR / map_name).resolve(strict=False)
            if map_path.parent != _RTS_MAPS_DIR or not map_path.is_file():
                raise ToolDomainError(f"Map not found inside rts_template/maps/: {map_name}")
        except ToolDomainError:
            raise
        except (ValueError, OSError, RuntimeError) as exc:
            raise ToolDomainError(f"Invalid 'map' path: {exc}") from exc
        godot_map_res = f"{res_prefix}{map_name}"

        # 3. ticks in [10, 2400]
        ticks = int(args.get("ticks", 600))
        if ticks < 10 or ticks > 2400:
            raise ToolDomainError(f"'ticks' must be in [10, 2400] (got {ticks})")

        seed = int(args.get("seed", 1337))
        cmd = [
            sys.executable,
            str(REPO_ROOT / "cli.py"),
            "sim-probe",
            "--factions",
            ",".join(factions),
            "--ticks",
            str(ticks),
            "--map",
            godot_map_res,
            "--seed",
            str(seed),
            "--json",
        ]
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60, check=False)
        except subprocess.TimeoutExpired as exc:
            raise ToolDomainError("sim-probe timed out after 60s") from exc

        try:
            payload = _strict_json_loads(proc.stdout) if proc.stdout.strip() else None
        except (json.JSONDecodeError, ValueError):
            payload = None

        if not isinstance(payload, dict):
            err_tail = (proc.stderr or proc.stdout).strip()[:400]
            raise ToolDomainError(f"sim-probe failed (rc={proc.returncode}): {err_tail}")

        if proc.returncode != 0 or not payload.get("ok", False):
            return self._make_tool_result(payload, is_error=True)
        return self._make_tool_result(payload)

    # --- JSON-RPC dispatch ---

    def handle_request(self, req: Any) -> dict[str, Any] | None:
        if not isinstance(req, dict):
            return _error_response(None, -32600, "Invalid Request: expected JSON object")

        has_id = "id" in req
        req_id = req.get("id")
        if has_id and (isinstance(req_id, bool) or not isinstance(req_id, (str, int, type(None)))):
            return _error_response(None, -32600, "Invalid Request: invalid 'id' type")

        if req.get("jsonrpc") != "2.0":
            return _error_response(req_id if has_id else None, -32600, "Invalid Request: 'jsonrpc' must be '2.0'")

        method = req.get("method")
        if not isinstance(method, str) or not method:
            return _error_response(req_id if has_id else None, -32600, "Invalid Request: missing or non-string 'method'")

        # JSON-RPC notifications: emit 0 bytes (never check truthiness of req_id so id=0 and id="" reply!).
        if not has_id:
            return None

        params = req.get("params")
        if "params" in req and params is not None and not isinstance(params, dict):
            return _error_response(req_id, -32602, "Invalid params: expected JSON object")

        if method == "initialize":
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": PROTOCOL_VERSION,
                    "capabilities": {"tools": {}},
                    "serverInfo": {
                        "name": "voxelstack-studio",
                        "version": self._server_version,
                    },
                },
            }

        if method == "ping":
            return {"jsonrpc": "2.0", "id": req_id, "result": {}}

        if method == "tools/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOL_DEFINITIONS}}

        if method == "tools/call":
            if not isinstance(params, dict):
                return _error_response(req_id, -32602, "Invalid params: 'tools/call' requires an object")
            tool_name = params.get("name")
            if not isinstance(tool_name, str) or tool_name not in self._handlers:
                return _error_response(req_id, -32602, f"Unknown tool: {tool_name!r}")
            raw_args = params.get("arguments", {})
            if raw_args is None:
                return _error_response(req_id, -32602, "Invalid params: 'arguments' must be an object")
            if not isinstance(raw_args, dict):
                return _error_response(req_id, -32602, "Invalid params: 'arguments' must be an object")
            arg_err = _validate_tool_args(tool_name, raw_args)
            if arg_err is not None:
                return _error_response(req_id, -32602, arg_err)

            try:
                tool_res = self._handlers[tool_name](raw_args)
            except ToolDomainError as exc:
                tool_res = self._make_tool_result({"ok": False, "error": str(exc)}, is_error=True)
            except Exception as exc:
                tool_res = self._make_tool_result(
                    {"ok": False, "error": f"{type(exc).__name__}: {exc}"},
                    is_error=True,
                )
            return {"jsonrpc": "2.0", "id": req_id, "result": tool_res}

        return _error_response(req_id, -32601, f"Method not found: {method!r}")

    def serve_forever(self) -> int:
        while True:
            framing, raw_bytes, proto_err, fatal = _read_rpc_message(self._in)
            if framing == "eof":
                return 0
            if proto_err is not None:
                code, msg = proto_err
                _write_rpc_message(self._out, framing, _error_response(None, code, msg))
                if fatal:
                    return 0
                continue
            assert raw_bytes is not None
            try:
                text = raw_bytes.decode("utf-8", errors="strict")
                req = _strict_json_loads(text)
            except (UnicodeDecodeError, json.JSONDecodeError, ValueError) as exc:
                _write_rpc_message(self._out, framing, _error_response(None, -32700, f"Parse error: {exc}"))
                continue

            resp = self.handle_request(req)
            if resp is not None:
                _write_rpc_message(self._out, framing, resp)


def _parse_cli_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="voxelstack_mcp.py",
        description="VoxelStack Studio stdlib stdio JSON-RPC 2.0 MCP server (protocol 2024-11-05).",
    )
    parser.add_argument(
        "--allow-dir",
        action="append",
        default=[],
        help="Additional absolute directory permitted by the path jail (repeatable).",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse_cli_args(argv)

    # Isolate OS fd=1 strictly to framed JSON-RPC output; redirect all accidental stdout/C/child prints to stderr.
    sys.stdout.flush()
    rpc_fd = os.dup(1)
    try:
        os.set_inheritable(rpc_fd, False)
        os.dup2(2, 1)
        sys.stdout = sys.stderr
        rpc_out = os.fdopen(rpc_fd, "wb")
    except Exception:
        os.close(rpc_fd)
        raise

    with rpc_out:
        with McpServer(sys.stdin.buffer, rpc_out, allowed_dirs=args.allow_dir) as server:
            return server.serve_forever()


if __name__ == "__main__":
    raise SystemExit(main())
