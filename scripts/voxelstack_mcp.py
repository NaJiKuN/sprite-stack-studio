#!/usr/bin/env python3
"""Zero-dependency stdlib stdio JSON-RPC 2.0 MCP server for VoxelStack Studio.

Implements MCP protocol version ``2024-11-05`` over binary-framed stdio with:
- OS ``fd=1`` isolation inside ``main()`` (keeping ``McpServer`` stream-injectable).
- Bounded dual transport framing: NDJSON and strict ASCII ``Content-Length``.
- Exact JSON-RPC 2.0 error codes (``-32700``, ``-32600``, ``-32601``, ``-32602``)
  vs recoverable tool ``isError: true`` payloads with self-correction affordances.
- Strict path jail rejecting traversal, symlinks/loops, ``docs/media/``, frozen
  boundaries, and ``sim_run_probe --map`` paths outside ``rts_template/maps/``.
- Non-destructive Vision-safe PNG encoding (``<= 1536 px``, ``<= 1.9 MiB`` Base64)
  with 6-pass Look-Round ``3x2`` re-wrap and compact ``<= 30``-line JSON output.
- Full MCP Trinity:
  * 12 orthogonal semantic tools (non-union ``additionalProperties: false``, ``<= 14 KiB``)
  * 13 static MCP Resources + 4 URI Templates (backed live by ``engine/capabilities.py``)
  * 7 parameterized Mastery Playbook Prompts
"""

from __future__ import annotations

import argparse
import base64
import copy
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
MAX_TOOLS_LIST_BYTES = 14336

_VALID_BIOMES = frozenset({"temperate", "desert", "arctic", "urban_ruins", "archipelago"})
_VALID_ROLES = frozenset({"infantry", "vehicle", "aircraft", "building", "any"})
_VALID_EXPORT_FORMATS = frozenset(
    {"path_a", "spritesheet", "aseprite", "single_html", "tileset", "map_2d", "terrain_2d", "vox", "glb", "package", "apng"}
)
_VALID_BUILD_MODES = frozenset(
    {"csg_plan", "csg_raw", "ply", "import_3d", "import_vox", "import_slices", "refine_ref", "from_png"}
)
_VALID_WORLD_ACTIONS = frozenset({"generate_map", "validate_map", "build_roster", "install_sdk"})
_VALID_SCENE_MODES = frozenset({"headless", "vulkan"})
_VALID_PRESENTER_MODES = frozenset({"nearest", "sharp_bilinear", "integer", "crt_subtle"})
_VALID_HTML_MODES = frozenset({"webgl2", "canvas2d"})
_VALID_TILESET_MODES = frozenset({"wang16", "blob47"})
_VALID_SHADOW_MODES = frozenset({"projected", "oval", "none"})
_VALID_INTROSPECT_DETAILS = frozenset({"index", "contract", "full"})
_ALLOWED_SIM_FACTIONS = frozenset({"vanguard", "synapse", "nomad", "legacy_skirmish"})
_RTS_MAPS_DIR = (REPO_ROOT / "adapters" / "godot" / "rts_template" / "maps").resolve(strict=False)
_FORBIDDEN_WRITE_PATHS = (
    (REPO_ROOT / "docs" / "media").resolve(strict=False),
    (REPO_ROOT / "engine").resolve(strict=False),
    (REPO_ROOT / "scripts").resolve(strict=False),
    (REPO_ROOT / "server_routers").resolve(strict=False),
    (REPO_ROOT / "frontend").resolve(strict=False),
    (REPO_ROOT / "runtime").resolve(strict=False),
    (REPO_ROOT / "bin").resolve(strict=False),
    (REPO_ROOT / "tests").resolve(strict=False),
    (REPO_ROOT / "requirements.txt").resolve(strict=False),
    (REPO_ROOT / "adapters" / "godot" / "voxel_path_b").resolve(strict=False),
    (REPO_ROOT / "adapters" / "godot" / "rts_template").resolve(strict=False),
    (REPO_ROOT / "skills").resolve(strict=False),
)

_SAFE_ID_RE = re.compile(r"[^a-zA-Z0-9_-]+")
_SAFE_SKILL_NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
_HEADER_START_RE = re.compile(rb"^[A-Za-z][A-Za-z0-9-]*:")
_STRICT_DECIMAL_RE = re.compile(r"^[0-9]+$")


class ToolDomainError(Exception):
    """Recoverable domain failure returned as MCP ``isError: true`` with self-recovery hints."""

    def __init__(
        self,
        message: str,
        *,
        valid_values: list[str] | None = None,
        fix_resource: str | None = None,
    ) -> None:
        super().__init__(message)
        self.valid_values = valid_values
        self.fix_resource = fix_resource


_VALID_DIRECTIVES = frozenset({"volume", "walk", "tiles", "effects", "identity"})

TASK_MICRO_DIRECTIVES: dict[str, str] = {
    "volume": (
        "VOLUME DIRECTIVE: Verify 7-view sightlines (open hoops/frames/arches), paint surface details via "
        "`paint_stamp` (never clogs empty air), bridge 1-2 vox gaps via `weld_gaps` before dropping islands, "
        "and confirm watertight `.glb` (`six_volumes == 6 * occupied_voxels`)."
    ),
    "walk": (
        "WALK DIRECTIVE: Keep shoulder/hip joints attached to torso, enforce >=1 grounded stance foot per frame, "
        "verify arm-leg counter-swing and half-cycle leg swap, check ablation (`occ_xor > 0`, never recolor-only), "
        "and lock asymmetric held items to their declared handedness side."
    ),
    "tiles": (
        "TILES DIRECTIVE: Prefer `--autotile-16-verified` for 2-material transitions (monotone 5-pt curve + "
        "0-seam edge-pair proof + explicit `mask5`/`mask10` diagonal policy) and preserve replicated cardinal "
        "AO borders on `wang16`/`blob47` voxel tilesets."
    ),
    "effects": (
        "EFFECTS DIRECTIVE: Structure 3-act `vsvfx/1` timing (anticipation -> impact -> dissipate), lock ramps to "
        "`VFX_RAMPS`, keep behind-ink glow unobstructed, verify `64 px` visual QA (`clip_ok` & clean tail), "
        "and export lossless 8-bit straight-alpha `APNG` alongside spritesheets."
    ),
    "identity": (
        "IDENTITY DIRECTIVE: Preserve head/torso/leg height bands and palette histogram overlap across front, "
        "side, back, and iso views; enable `--exterior-outline-only` to protect 1-px openings; thicken thin "
        "`4x4` thumbnail cues; and enforce `allowed_region_mask` during auto-repair."
    ),
}


def _resolve_micro_directive(explicit: str | None = None, *, role: str = "any", fmt: str = "") -> dict[str, str] | None:
    key = str(explicit or "").strip().lower()
    if key in TASK_MICRO_DIRECTIVES:
        return {"topic": key, "text": TASK_MICRO_DIRECTIVES[key]}
    r = str(role or "").strip().lower()
    f = str(fmt or "").strip().lower()
    if f in ("tileset", "map_2d", "terrain_2d"):
        return {"topic": "tiles", "text": TASK_MICRO_DIRECTIVES["tiles"]}
    if f in ("glb", "vox", "package"):
        return {"topic": "volume", "text": TASK_MICRO_DIRECTIVES["volume"]}
    if r == "infantry":
        return {"topic": "walk", "text": TASK_MICRO_DIRECTIVES["walk"]}
    if r in ("building", "vehicle"):
        return {"topic": "volume", "text": TASK_MICRO_DIRECTIVES["volume"]}
    return None


def _read_server_version() -> str:
    ver_file = REPO_ROOT / "VERSION"
    try:
        text = ver_file.read_text(encoding="utf-8").strip()
        if text:
            return text
    except OSError:
        pass
    return "1.7.1"


def _sanitize_id(raw: str) -> str:
    cleaned = _SAFE_ID_RE.sub("_", str(raw or "").strip()).strip("_")
    return cleaned[:64] if cleaned else "asset"


def _reject_json_constant(token: str) -> Any:
    raise ValueError(f"Invalid JSON constant: {token}")


def _strict_json_loads(raw_text: str) -> Any:
    return json.loads(raw_text, parse_constant=_reject_json_constant)


def _format_mcp_json(payload: Any, max_lines: int = MAX_PRETTY_LINES) -> str:
    pretty = json.dumps(payload, indent=2, ensure_ascii=False)
    if pretty.count("\n") < max_lines:
        return pretty
    return json.dumps(payload, separators=(",", ":"), ensure_ascii=False)


def _atomic_write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=str(path.parent))
    fh = None
    try:
        fh = os.fdopen(fd, "wb")
    except Exception:
        os.close(fd)
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    try:
        with fh:
            fh.write(text.encode("utf-8"))
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _parse_allowed_dirs(
    cli_dirs: list[str] | tuple[str, ...] | None = None,
    env_value: str | None = None,
) -> list[Path]:
    raw_entries: list[str] = []
    for item in cli_dirs or ():
        if item:
            raw_entries.append(str(item))
    env_raw = env_value if env_value is not None else os.environ.get("VOXELSTACK_MCP_ALLOWED_DIRS", "")
    if env_raw:
        raw_entries.extend(env_raw.split(os.pathsep))

    seen: set[Path] = set()
    allowed: list[Path] = []
    for raw in raw_entries:
        tok = raw.strip()
        if not tok:
            continue
        p = Path(tok)
        if not p.is_absolute():
            continue
        try:
            resolved = p.resolve(strict=True)
        except (OSError, RuntimeError):
            continue
        if not resolved.is_dir():
            continue
        if resolved == Path(resolved.anchor):
            continue
        if resolved not in seen:
            seen.add(resolved)
            allowed.append(resolved)
    return allowed


def _rewrap_look_round_6pass(im: Any) -> Any:
    """Re-wrap wide 6-pass horizontal look-round strips into a 3x2 grid."""
    from PIL import Image

    w, h = im.size
    if w <= 0 or h <= 0 or w <= 3 * h:
        return im
    ratio = w / float(h)
    if ratio < 4.5 or ratio > 7.5:
        return im

    cell_w = w // 6
    if cell_w <= 0 or abs(w - cell_w * 6) > 6:
        return im

    cols = 3
    rows = 2
    grid = Image.new("RGBA", (cell_w * cols, h * rows), (14, 17, 22, 255))
    src = im.convert("RGBA")
    for idx in range(6):
        x0 = idx * cell_w
        tile = src.crop((x0, 0, min(w, x0 + cell_w), h))
        r = idx // cols
        c = idx % cols
        grid.paste(tile, (c * cell_w, r * h))
    return grid


def _encode_mcp_png(
    png_path: Path,
    *,
    max_dim: int = MAX_PNG_DIM,
    max_b64_bytes: int = MAX_PNG_B64_BYTES,
    max_raw_bytes: int = MAX_PNG_RAW_BYTES,
) -> tuple[dict[str, Any] | None, str | None]:
    """Encode PNG as a Vision-safe MCP image block without mutating ``png_path``."""
    from PIL import Image

    if not png_path.is_file():
        return None, "missing_png"

    try:
        raw_bytes = png_path.read_bytes()
    except OSError as exc:
        return None, f"read_error:{exc}"

    if len(raw_bytes) <= max_raw_bytes:
        try:
            with Image.open(io.BytesIO(raw_bytes)) as opened:
                im = opened.copy()
        except Exception as exc:
            return None, f"decode_error:{exc}"
    else:
        try:
            with Image.open(png_path) as opened:
                im = opened.copy()
        except Exception as exc:
            return None, f"decode_error:{exc}"

    im = _rewrap_look_round_6pass(im)
    w, h = im.size
    longest = max(w, h)
    if longest > max_dim and longest > 0:
        scale = max_dim / float(longest)
        nw = max(1, int(round(w * scale)))
        nh = max(1, int(round(h * scale)))
        im = im.resize((nw, nh), Image.Resampling.NEAREST)

    def _to_png_bytes(img_obj: Any, quantize_256: bool = False) -> bytes:
        buf = io.BytesIO()
        work = img_obj
        if quantize_256:
            work = img_obj.convert("RGBA").quantize(colors=256, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE)
        work.save(buf, format="PNG", optimize=True)
        return buf.getvalue()

    out_bytes = _to_png_bytes(im, quantize_256=False)
    b64 = base64.b64encode(out_bytes)

    if len(b64) > max_b64_bytes:
        out_bytes = _to_png_bytes(im, quantize_256=True)
        b64 = base64.b64encode(out_bytes)

    cur_im = im
    while len(b64) > max_b64_bytes and max(cur_im.size) > 256:
        nw = max(1, cur_im.size[0] // 2)
        nh = max(1, cur_im.size[1] // 2)
        cur_im = cur_im.resize((nw, nh), Image.Resampling.NEAREST)
        out_bytes = _to_png_bytes(cur_im, quantize_256=True)
        b64 = base64.b64encode(out_bytes)

    if len(b64) > max_b64_bytes:
        return None, f"image_exceeds_b64_cap:{len(b64)}"

    return {"type": "image", "data": b64.decode("ascii"), "mimeType": "image/png"}, None


def _stitch_before_after_png(before_path: Path, after_path: Path, out_path: Path) -> Path:
    """Create a Vision-safe side-by-side Before / After PNG comparison."""
    from PIL import Image

    with Image.open(before_path) as im_b, Image.open(after_path) as im_a:
        b = _rewrap_look_round_6pass(im_b.convert("RGBA"))
        a = _rewrap_look_round_6pass(im_a.convert("RGBA"))
    pad = 8
    w = b.width + a.width + pad
    h = max(b.height, a.height)
    canvas = Image.new("RGBA", (w, h), (14, 17, 22, 255))
    canvas.paste(b, (0, 0))
    canvas.paste(a, (b.width + pad, 0))
    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path, format="PNG")
    return out_path


# ---------------------------------------------------------------------------
# Framing: NDJSON & strict ASCII Content-Length
# ---------------------------------------------------------------------------


def _read_exact(stream: BinaryIO, count: int) -> bytes | None:
    chunks: list[bytes] = []
    remaining = count
    while remaining > 0:
        part = stream.read(remaining)
        if not part:
            return None
        chunks.append(part)
        remaining -= len(part)
    return b"".join(chunks)


def _drain_to_newline(stream: BinaryIO, chunk_size: int = MAX_NDJSON_DRAIN_CHUNK) -> bool:
    while True:
        chunk = stream.readline(chunk_size)
        if not chunk:
            return False
        if chunk.endswith(b"\n"):
            return True


def _is_header_first_line(line: bytes) -> bool:
    stripped = line.lstrip()
    if not stripped or stripped.startswith((b"{", b"[")):
        return False
    return bool(_HEADER_START_RE.match(line))


def _read_rpc_message(stream: BinaryIO) -> tuple[str, bytes | None, tuple[int, str] | None, bool]:
    """Read one framed JSON-RPC message.

    Returns ``(framing, payload_bytes, error_tuple, fatal)`` where ``framing`` is
    ``"ndjson"``, ``"content-length"``, or ``"eof"``.
    """
    while True:
        first = stream.readline(MAX_HEADER_LINE_BYTES + 1)
        if not first:
            return ("eof", None, None, True)
        if not first.strip():
            continue

        if _is_header_first_line(first):
            if not first.endswith(b"\n") or len(first) > MAX_HEADER_LINE_BYTES:
                return ("content-length", None, (-32600, "Invalid Request: oversized header line"), True)
            headers: list[bytes] = [first]
            while True:
                if len(headers) >= MAX_HEADERS:
                    return ("content-length", None, (-32600, "Invalid Request: too many headers"), True)
                hline = stream.readline(MAX_HEADER_LINE_BYTES + 1)
                if not hline:
                    return ("content-length", None, (-32600, "Invalid Request: truncated headers"), True)
                if not hline.endswith(b"\n") or len(hline) > MAX_HEADER_LINE_BYTES:
                    return ("content-length", None, (-32600, "Invalid Request: oversized header line"), True)
                if hline in (b"\r\n", b"\n"):
                    break
                headers.append(hline)

            content_length: int | None = None
            for hline in headers:
                try:
                    h_str = hline.decode("ascii").strip()
                except UnicodeDecodeError:
                    return ("content-length", None, (-32600, "Invalid Request: non-ASCII header"), True)
                if ":" not in h_str:
                    return ("content-length", None, (-32600, "Invalid Request: malformed header"), True)
                k, v = h_str.split(":", 1)
                if k.strip().lower() == "content-length":
                    val_s = v.strip()
                    if not _STRICT_DECIMAL_RE.fullmatch(val_s):
                        return ("content-length", None, (-32600, "Invalid Request: non-decimal Content-Length"), True)
                    cl_val = int(val_s)
                    if content_length is not None and content_length != cl_val:
                        return ("content-length", None, (-32600, "Invalid Request: conflicting Content-Length"), True)
                    content_length = cl_val

            if content_length is None:
                return ("content-length", None, (-32600, "Invalid Request: missing Content-Length header"), True)
            if content_length <= 0 or content_length > MAX_RPC_BYTES:
                return (
                    "content-length",
                    None,
                    (-32600, f"Invalid Request: Content-Length out of bounds (1..{MAX_RPC_BYTES})"),
                    True,
                )

            body = _read_exact(stream, content_length)
            if body is None:
                return ("content-length", None, (-32600, "Invalid Request: truncated Content-Length body"), True)
            return ("content-length", body, None, False)

        # NDJSON framing
        if first.endswith(b"\n"):
            return ("ndjson", first.strip(), None, False)
        if len(first) <= MAX_HEADER_LINE_BYTES:
            return ("ndjson", first.strip(), None, False)

        rem_cap = (MAX_RPC_BYTES + 1) - len(first)
        rest = stream.readline(max(1, rem_cap))
        combined = first + rest
        if not rest:
            if len(combined) <= MAX_RPC_BYTES:
                return ("ndjson", combined.strip(), None, False)
            return ("ndjson", None, (-32600, f"Invalid Request: NDJSON line exceeds {MAX_RPC_BYTES} bytes"), True)

        if len(combined) > MAX_RPC_BYTES or not combined.endswith(b"\n"):
            if not combined.endswith(b"\n"):
                _drain_to_newline(stream)
            return (
                "ndjson",
                None,
                (-32600, f"Invalid Request: NDJSON line exceeds {MAX_RPC_BYTES} bytes"),
                False,
            )
        return ("ndjson", combined.strip(), None, False)


def _write_rpc_message(stream: BinaryIO, framing: str, payload: dict[str, Any]) -> None:
    body = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    if framing == "content-length":
        header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
        stream.write(header + body)
    else:
        stream.write(body + b"\n")
    stream.flush()


def _error_response(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


# ---------------------------------------------------------------------------
# 12 Orthogonal Semantic Tools (strict additionalProperties: false, <= 14 KiB)
# ---------------------------------------------------------------------------


def _tool_definitions() -> list[dict[str, Any]]:
    """Exact 12 orthogonal semantic tools with non-union, ``additionalProperties: false`` schemas."""
    biome_d = "temperate|desert|arctic|urban_ruins|archipelago"
    role_d = "infantry|vehicle|aircraft|building|any"
    return [
        {
            "name": "studio_introspect",
            "description": "Live introspection of capabilities, CLI flags, catalogs, schemas, and invariants.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "domain": {"type": "string", "description": "all|cli|rest|schemas|asset_craft|vfx|motion|terrain_2d|path_b_3d|rts_lockstep|web_studio|mcp|skills"},
                    "detail": {"type": "string", "description": "index|contract|full (default index)"},
                    "query": {"type": "string", "description": "Optional substring filter"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "studio_route_doc",
            "description": "Doc/schema router across all 21 Studio topics.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "topic": {"type": "string", "description": "csg|ply|vfx|pixelfx|motion|tactical2d|presenter|forensics|aesthetic|mcp|capabilities|map|roster|tileset|spritesheet|aseprite|skills"},
                    "schema_json": {"type": "boolean", "description": "Return JSON schema when true"},
                },
                "required": ["topic"],
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_build_asset",
            "description": "Build, import, or refine a .vsvox asset.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "mode": {"type": "string", "description": "csg_plan|csg_raw|ply|import_3d|import_vox|import_slices|refine_ref|from_png"},
                    "source_path": {"type": "string", "description": "Jailed input path"},
                    "inline_spec_json": {"type": "string", "description": "Inline vscsg/2 or vsply/1 JSON"},
                    "body_plan": {"type": "string", "description": "biped_trooper|quadruped_mech|tracked_hull|vtol_craft|turret_bunker"},
                    "surface_patterns": {"type": "array", "items": {"type": "string"}, "description": "panel_seams, rivet_trim, bayer_weathering, wood_planks, stone_masonry, roof_tiles, leaf_clusters, cloth_folds, metal_glints"},
                    "ref_path": {"type": "string", "description": "Jailed reference PNG path"},
                    "mode_grid_snap": {"type": "boolean", "description": "Grid-snap on refine_ref (default true)"},
                    "thickness_profile": {"type": "string", "description": "bevel|rounded for from_png"},
                    "back_fill": {"type": "string", "description": "plain|mirrored for from_png"},
                    "weld_gaps": {"type": "integer", "description": "Bridge 1..2 vox gaps (0=off)"},
                    "animation_clip": {"type": "string", "description": "glTF clip name/idx for import_3d"},
                    "fps": {"type": "integer", "description": "Clip sampling FPS (default 12)"},
                    "out_dir": {"type": "string", "description": "Jailed output dir"},
                    "asset_id": {"type": "string", "description": "Asset id"},
                    "scale": {"type": "number", "description": "Scale factor (default 1.0)"},
                    "drop_floating": {"type": "boolean", "description": "Drop floating islands"},
                    "include_image": {"type": "boolean", "description": "Include preview PNG (default true)"},
                },
                "required": ["mode"],
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_audit_asset",
            "description": "Compile asset, run 6-pass look-round, validate, aesthetic_qa, and motion_qa.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Jailed .vsvox/vscsg/vsply path"},
                    "inline_spec_json": {"type": "string", "description": "Inline vscsg/vsply JSON"},
                    "role": {"type": "string", "description": role_d},
                    "biome": {"type": "string", "description": biome_d},
                    "yaw": {"type": "number", "description": "Yaw deg (default 45.0)"},
                    "elev": {"type": "number", "description": "Elevation deg (default 42.8)"},
                    "ref_path": {"type": "string", "description": "Jailed ref PNG for G5 diff"},
                    "tangent_plane_guard": {"type": "boolean", "description": "AO tangent-plane guard"},
                    "motion_qa": {"type": "boolean", "description": "Run motion_qa"},
                    "arcs": {"type": "string", "description": "Clip name for arcs sheet"},
                    "focus": {"type": "string", "description": "Part id for focus sheet"},
                    "changes": {"type": "boolean", "description": "Changed-frame diff sheet"},
                    "sightlines": {"type": "boolean", "description": "7-view sightline openings"},
                    "compact_telemetry": {"type": "boolean", "description": "<300-tok ASCII telemetry"},
                    "identity_check": {"type": "boolean", "description": "Multi-view identity audit"},
                    "directive": {"type": "string", "description": "volume|walk|tiles|effects|identity"},
                    "include_image": {"type": "boolean", "description": "Include 3x2 PNG (default true)"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_audit_vfx",
            "description": "Compile vsvfx/1 spec or preset+ramp, run 64px visual QA, strip & optional GIF.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Jailed vsvfx/1 JSON path"},
                    "inline_spec_json": {"type": "string", "description": "Inline vsvfx/1 JSON"},
                    "preset": {"type": "string", "description": "Preset from 24 ALL_VFX_PRESETS"},
                    "ramp": {"type": "string", "description": "Ramp from 25 VFX_RAMPS"},
                    "frames": {"type": "integer", "description": "Strip frames 4..16 (default 8)"},
                    "emit_gif": {"type": "boolean", "description": "Emit preview GIF"},
                    "emit_apng": {"type": "boolean", "description": "Emit lossless RGBA APNG"},
                    "include_image": {"type": "boolean", "description": "Include strip PNG (default true)"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_auto_repair",
            "description": "Deterministic RFC-6902 auto-repair for vscsg/vsply/vsvfx with optional before/after PNG.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "source_path": {"type": "string", "description": "Jailed spec JSON path"},
                    "inline_spec_json": {"type": "string", "description": "Inline spec JSON"},
                    "biome": {"type": "string", "description": biome_d},
                    "role": {"type": "string", "description": role_d},
                    "out_path": {"type": "string", "description": "Jailed output path for repaired JSON"},
                    "allowed_region_mask": {"type": "string", "description": "Jailed mask PNG or 'x0,y0,x1,y1'"},
                    "weld_gaps": {"type": "boolean", "description": "Smart 6-conn gap weld"},
                    "include_spec": {"type": "boolean", "description": "Include repaired_spec (default false)"},
                    "include_before_after_image": {"type": "boolean", "description": "Include before/after PNG"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_tournament",
            "description": "Rank 2..5 homogeneous asset or VFX candidates at 1x scale (<= 1536 px PNG).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "candidate_paths": {"type": "array", "items": {"type": "string"}, "description": "Jailed candidate paths"},
                    "candidate_specs_json": {"type": "array", "items": {"type": "string"}, "description": "Inline candidate JSONs (total 2..5)"},
                    "biome": {"type": "string", "description": biome_d},
                    "role": {"type": "string", "description": role_d},
                    "out_dir": {"type": "string", "description": "Jailed output dir"},
                    "include_image": {"type": "boolean", "description": "Include PNG (default true)"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "craft_export_bundle",
            "description": "Export path_a, spritesheet, aseprite, single_html, tileset, map_2d, terrain_2d, vox, glb, package, or apng.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "format": {"type": "string", "description": "path_a|spritesheet|aseprite|single_html|tileset|map_2d|terrain_2d|vox|glb|package|apng"},
                    "out_dir": {"type": "string", "description": "Jailed output dir"},
                    "source_path": {"type": "string", "description": "Jailed input path (optional for tileset)"},
                    "asset_id": {"type": "string", "description": "Asset id"},
                    "hd_subpixel_2x": {"type": "boolean", "description": "2x HD baking (path_a/spritesheet)"},
                    "presenter": {"type": "string", "description": "nearest|sharp_bilinear|integer|crt_subtle"},
                    "mode": {"type": "string", "description": "webgl2|canvas2d or wang16|blob47"},
                    "dirs": {"type": "integer", "description": "Directions 1|4|8|16|32"},
                    "shadow": {"type": "string", "description": "projected|oval|none"},
                    "outline": {"type": "integer", "description": "Outline px 0..2"},
                    "maps": {"type": "array", "items": {"type": "string"}, "description": "normal, emissive, depth, ao"},
                    "export_scale": {"type": "number", "description": "Path A scale"},
                    "dedup_slices": {"type": "boolean", "description": "Path A slice dedup"},
                    "scale2x_sizes": {"type": "array", "items": {"type": "number"}, "description": "Scale2x sizes e.g. [1.5, 2.0]"},
                    "biome": {"type": "string", "description": biome_d},
                    "tile_vox": {"type": "integer", "description": "Tile vox 8..32"},
                    "floors": {"type": "integer", "description": "Floors 1..3"},
                    "elev_deg": {"type": "number", "description": "Elevation deg"},
                    "angles": {"type": "integer", "description": "Tileset angles 1|4"},
                    "steps": {"type": "integer", "description": "Canvas2D steps"},
                    "fps": {"type": "integer", "description": "VFX FPS"},
                    "cell_px": {"type": "integer", "description": "VFX cell px"},
                    "yaw_deg": {"type": "number", "description": "Terrain 2D yaw"},
                    "pitch_deg": {"type": "number", "description": "Terrain 2D pitch"},
                    "pixel_scale": {"type": "number", "description": "Terrain 2D scale 1..8"},
                    "state_json_path": {"type": "string", "description": "Jailed vst2d/1 JSON"},
                    "godot_res_dir": {"type": "string", "description": "Godot res:// dir"},
                    "apng": {"type": "boolean", "description": "Also emit lossless APNG"},
                    "exterior_outline_only": {"type": "boolean", "description": "Keep interior openings un-outlined"},
                    "autotile_16_verified": {"type": "boolean", "description": "0-seam 16-corner autotile"},
                    "include_image": {"type": "boolean", "description": "Include preview PNG"},
                },
                "required": ["format", "out_dir"],
                "additionalProperties": False,
            },
        },
        {
            "name": "world_pipeline",
            "description": "Generate/validate vsmap/1 maps, build vsroster/1 rosters, or install Godot SDK.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "action": {"type": "string", "description": "generate_map|validate_map|build_roster|install_sdk"},
                    "source_path": {"type": "string", "description": "Jailed .vsmap.json or roster path"},
                    "inline_manifest_json": {"type": "string", "description": "Inline vsroster/1 JSON"},
                    "out_path": {"type": "string", "description": "Jailed output file or dir"},
                    "biome": {"type": "string", "description": biome_d},
                    "players": {"type": "integer", "description": "Players 2..8"},
                    "seed": {"type": "integer", "description": "Map seed"},
                    "grid": {"type": "integer", "description": "Grid 129|257|513"},
                    "cell_size": {"type": "number", "description": "Cell size vox"},
                    "splat_size": {"type": "integer", "description": "Splat size"},
                    "budget_mode": {"type": "string", "description": "auto|match_partitioned|global"},
                    "force": {"type": "boolean", "description": "Force rebuild"},
                    "with_template": {"type": "boolean", "description": "Include 3D rts_template"},
                    "with_2d_template": {"type": "boolean", "description": "Include 2D template_2d"},
                    "clean": {"type": "boolean", "description": "Clean target before copy"},
                },
                "required": ["action"],
                "additionalProperties": False,
            },
        },
        {
            "name": "scene_headless_capture",
            "description": "Run Godot 4.4.1 scene critic with tactical toggles & 2x2 proof board.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "map_name": {"type": "string", "description": "Map name or jailed .vsmap.json"},
                    "vfx_preset": {"type": "string", "description": "VFX preset or jailed .vsvfx.json"},
                    "playtest_scenario": {"type": "string", "description": "Scenario name or jailed JSON"},
                    "mode": {"type": "string", "description": "headless|vulkan"},
                    "water_enhanced": {"type": "boolean", "description": "6-layer pixel water"},
                    "foliage_wind": {"type": "boolean", "description": "Foliage wind & grass"},
                    "rotor_demo": {"type": "boolean", "description": "Rotorcraft downwash"},
                    "searchlights_enabled": {"type": "boolean", "description": "u_searchlights[4] demo"},
                    "vpl_light_steps": {"type": "integer", "description": "vpl_light_steps (0 or 2..32)"},
                    "sonic_wave": {"type": "boolean", "description": "WAVE_SONIC refraction"},
                    "laser_beam": {"type": "boolean", "description": "WAVE_LASER beam"},
                    "burrow_demo": {"type": "boolean", "description": "SubterraneanBurrow2D demo"},
                    "jumpjet_demo": {"type": "boolean", "description": "JumpjetBody2D demo"},
                    "presenter_mode": {"type": "string", "description": "nearest|sharp_bilinear|integer|crt_subtle"},
                    "check_liveness": {"type": "boolean", "description": "Static-frame liveness check"},
                    "out_dir": {"type": "string", "description": "Jailed output dir"},
                    "include_image": {"type": "boolean", "description": "Include 2x2 PNG (default true)"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "sim_run_probe",
            "description": "Run deterministic pure-int64 RTS probe with optional vssyncforensics/1 trace.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "factions": {"type": "string", "description": "2..3 factions CSV"},
                    "ticks": {"type": "integer", "description": "Ticks 10..2400"},
                    "map": {"type": "string", "description": "Bare .vsmap.json or res://rts_template/maps/<name>"},
                    "seed": {"type": "integer", "description": "RNG seed"},
                    "forensics_out": {"type": "string", "description": "Jailed vssyncforensics/1 trace output"},
                    "forensics_window": {"type": "integer", "description": "Ring capacity 4..2048"},
                },
                "additionalProperties": False,
            },
        },
        {
            "name": "sim_diff_forensics",
            "description": "Diff two vssyncforensics/1 traces to pinpoint exact desync tick and subsystem.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "trace_a_path": {"type": "string", "description": "Jailed baseline trace path"},
                    "trace_b_path": {"type": "string", "description": "Jailed candidate trace path"},
                    "trace_a_json": {"type": "string", "description": "Inline baseline trace JSON"},
                    "trace_b_json": {"type": "string", "description": "Inline candidate trace JSON"},
                },
                "additionalProperties": False,
            },
        },
    ]


TOOL_DEFINITIONS: list[dict[str, Any]] = _tool_definitions()
TOOL_SCHEMA_MAP: dict[str, dict[str, Any]] = {t["name"]: t["inputSchema"] for t in TOOL_DEFINITIONS}


# ---------------------------------------------------------------------------
# MCP Resources (13 Static + 4 URI Templates) & Prompts (7 Mastery Playbooks)
# ---------------------------------------------------------------------------


def _static_resources() -> list[dict[str, Any]]:
    return [
        {"uri": "voxelstack://capabilities/index", "name": "Capabilities Index", "description": "Compact live index of all domains, catalogs, schemas, and budgets.", "mimeType": "application/json"},
        {"uri": "voxelstack://capabilities/invariants", "name": "Frozen Invariants & Coordinates", "description": "Frozen files, protected budgets, and causal coordinate contracts.", "mimeType": "application/json"},
        {"uri": "voxelstack://capabilities/composability", "name": "Subsystem Composability Matrix", "description": "Causal rules and 6 multi-system composition recipes.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/vfx_presets", "name": "VFX Presets Catalog (24)", "description": "All 24 built-in vsvfx/1 presets (6 core + 18 extended), node kinds, roles, and ease/fade modes.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/vfx_ramps", "name": "VFX Ramps Catalog (25)", "description": "All 25 named PixelFX color ramps (VFX_RAMPS).", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/materials", "name": "Material LUT (16)", "description": "Canonical 16 material_id shading specs (roughness, specular, metallic, fresnel).", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/biomes", "name": "Biomes Catalog (5)", "description": "All 5 Track B / vsmap/1 biomes, aliases, and sRGB/Oklab ground colors.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/body_plans", "name": "CSG/PLY Body Plans & Ops", "description": "5 BODY_PLANS, 13 CSG ops, 9 SDF ops, 6 kitbash macros, 6 spec_kits templates, 7 PLY ops.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/motion_primitives", "name": "2D Motion Primitives (18 Classes)", "description": "All 18 SpriteStackMotion2D.gd classes, groups, and public method signatures.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/tactical_2d", "name": "Tactical 2D Runtime Catalog", "description": "VoxelTerrainCanvas2D water, foliage/air, u_searchlights[4], vpl_light_steps, WAVE_SONIC/LASER, VRAM budgets.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/presenter_viewmodes", "name": "Presenter & ViewModes Catalog", "description": "4 PixelPresenter2D modes, 5 WebGL2 viewModes, D24 Depth Buckets, and HD Sub-Pixel 2x.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/diagnostics", "name": "Diagnostic Repair Codes (22)", "description": "Complete REPAIR_HINTS lookup mapping every error code to its exact fix.", "mimeType": "application/json"},
        {"uri": "voxelstack://catalog/gates", "name": "Verification Gates (G1-G36)", "description": "Live Godot vertical-slice gate registry, mutation audit, and singularity gate.", "mimeType": "application/json"},
    ]


def _resource_templates() -> list[dict[str, Any]]:
    return [
        {"uriTemplate": "voxelstack://capabilities/{domain}", "name": "Domain Capability Contract", "description": "Live contract for one domain (cli|rest|schemas|asset_craft|vfx|motion|terrain_2d|path_b_3d|rts_lockstep|web_studio|mcp|skills).", "mimeType": "application/json"},
        {"uriTemplate": "voxelstack://schemas/{schema_id}", "name": "Declarative Schema Contract", "description": "Machine-readable schema for vscsg2|vsply1|vsvfx1|vst2d1|vsmap1|vsroster1|vssyncforensics1.", "mimeType": "application/json"},
        {"uriTemplate": "voxelstack://skills/{skill_name}", "name": "Agent Skill SKILL.md", "description": "Read any installed VoxelStack Agent Skill SKILL.md (e.g. voxelstack-studio, voxelstack-2d-engine, voxelstack-vfx-motion-tactical).", "mimeType": "text/markdown"},
        {"uriTemplate": "voxelstack://cookbook/{recipe_id}", "name": "Composability Cookbook Recipe", "description": "Tested multi-system recipe (amphibious_tank_water_turret, burrow_ambush_searchlight, jumpjet_infantry_vfx_burst, hd2x_4k_presenter_pipeline, multi_biome_rts_match, lockstep_desync_triage).", "mimeType": "application/json"},
    ]


STATIC_RESOURCES: list[dict[str, Any]] = _static_resources()
RESOURCE_TEMPLATES: list[dict[str, Any]] = _resource_templates()


def _prompt_definitions() -> list[dict[str, Any]]:
    return [
        {
            "name": "craft_hero_asset",
            "description": "Closed-loop playbook to design, tournament-rank, audit, auto-repair, and export a 2D/3D hero voxel asset.",
            "arguments": [
                {"name": "role", "description": "infantry|vehicle|aircraft|building", "required": True},
                {"name": "biome", "description": "temperate|desert|arctic|urban_ruins|archipelago", "required": False},
                {"name": "style_brief", "description": "Short silhouette & material brief.", "required": False},
            ],
        },
        {
            "name": "craft_pixelfx_effect",
            "description": "Iterative 3-act PixelFX vsvfx/1 craft playbook with ramp lock, visual QA, GIF/spritesheet export.",
            "arguments": [
                {"name": "effect_brief", "description": "Desired combat or ambient pixel VFX.", "required": True},
                {"name": "base_preset", "description": "Optional starting preset from 24 ALL_VFX_PRESETS.", "required": False},
                {"name": "ramp", "description": "Optional color ramp from 25 VFX_RAMPS.", "required": False},
            ],
        },
        {
            "name": "compose_2d_tactical_battlefield",
            "description": "Compose Water, Foliage/Air, Searchlights, VPL Steps, Sonic/Laser Waves & Motion Primitives in 1 DC <= 256 KB VRAM.",
            "arguments": [
                {"name": "biome", "description": "Target map biome.", "required": True},
                {"name": "tactical_features", "description": "Comma-separated features (water,foliage,searchlights,vpl,sonic,laser,burrow,jumpjet).", "required": False},
            ],
        },
        {
            "name": "build_rts_map_and_roster",
            "description": "Generate & Q10-FIM validate a symmetric vsmap/1 map and audit a vsroster/1 faction Dual-Atlas SB budget.",
            "arguments": [
                {"name": "biome", "description": "Map biome.", "required": True},
                {"name": "players", "description": "Player count 2..8.", "required": False},
                {"name": "factions", "description": "Comma-separated factions (e.g. vanguard,synapse).", "required": False},
            ],
        },
        {
            "name": "import_to_voxel_stack",
            "description": "Import .glb/.obj, .vox, .aseprite/PNG slices, or reference image with grid-snap into validated .vsvox & Path A / HD 2x.",
            "arguments": [
                {"name": "source_kind", "description": "import_3d|import_vox|import_slices|refine_ref", "required": True},
                {"name": "target_track", "description": "2d|3d|html", "required": False},
            ],
        },
        {
            "name": "debug_lockstep_desync",
            "description": "Non-invasive lockstep desync forensic workflow comparing two vssyncforensics/1 traces losslessly.",
            "arguments": [
                {"name": "trace_a_path", "description": "Baseline trace JSON path (or 'capture' to run sim_run_probe).", "required": False},
                {"name": "trace_b_path", "description": "Candidate trace JSON path.", "required": False},
            ],
        },
        {
            "name": "verify_and_ship_cleanroom",
            "description": "Install clean-room Godot SDK/template, run in-situ scene critic + Presenter + HD 2x export, and verify invariants.",
            "arguments": [
                {"name": "target_track", "description": "2d|3d|both", "required": True},
                {"name": "out_dir", "description": "Jailed destination directory for clean-room SDK.", "required": False},
            ],
        },
    ]


PROMPT_DEFINITIONS: list[dict[str, Any]] = _prompt_definitions()
PROMPT_MAP: dict[str, dict[str, Any]] = {p["name"]: p for p in PROMPT_DEFINITIONS}


def _render_prompt_messages(name: str, args: dict[str, Any]) -> dict[str, Any]:
    pdef = PROMPT_MAP[name]
    for arg_spec in pdef.get("arguments") or ():
        an = arg_spec["name"]
        if arg_spec.get("required") and not str(args.get(an, "")).strip():
            raise ValueError(f"Missing required prompt argument '{an}' for prompt '{name}'")

    if name == "craft_hero_asset":
        role = str(args["role"]).strip()
        biome = str(args.get("biome") or "temperate").strip()
        brief = str(args.get("style_brief") or f"crisp tactical {role}").strip()
        text = (
            f"Craft a hero VoxelStack Studio asset (role={role}, biome={biome}, brief={brief}) using the closed-loop Anti-Goodhart protocol:\n"
            f"1. DISCOVER: Read `voxelstack://catalog/body_plans`, `voxelstack://catalog/materials`, and `voxelstack://schemas/vscsg2`.\n"
            f"2. DESIGN & BUILD (2..3 candidates): Author distinct vscsg/2 or vsply/1 silhouettes (`>= 2x2 px` struts, solid interior, `material_id 0..15`, `>= 1%` team mask, zero baked shadow) and build via `craft_build_asset`.\n"
            f"3. TOURNAMENT: Call `craft_tournament(candidate_specs_json=[...], biome='{biome}', role='{role}')` and inspect the 1x gameplay PNG visually.\n"
            f"4. AUDIT + REPAIR: Run `craft_audit_asset(inline_spec_json=winner, role='{role}', biome='{biome}', motion_qa=True)`. If any diagnostic fires (`GROUND_Z_DETACHED`, `THIN_RUN`, `LOW_OKLAB_L_SPAN`, etc.), read `voxelstack://catalog/diagnostics` and run `craft_auto_repair(..., include_before_after_image=True)`.\n"
            f"5. EXPORT & PROVE: Call `craft_export_bundle(format='path_a', hd_subpixel_2x=True)` and `craft_export_bundle(format='single_html', presenter='sharp_bilinear')`, then verify in-situ via `scene_headless_capture(map_name='skirmish_valley', presenter_mode='sharp_bilinear')`."
        )
    elif name == "craft_pixelfx_effect":
        brief = str(args["effect_brief"]).strip()
        preset = str(args.get("base_preset") or "artillery_explosion").strip()
        ramp = str(args.get("ramp") or "fire").strip()
        text = (
            f"Craft a declarative 2D PixelFX effect (`vsvfx/1`) for '{brief}' (base_preset={preset}, ramp={ramp}):\n"
            f"1. DISCOVER: Read `voxelstack://catalog/vfx_presets`, `voxelstack://catalog/vfx_ramps`, and `voxelstack://schemas/vsvfx1`.\n"
            f"2. BASELINE: Call `craft_audit_vfx(preset='{preset}', ramp='{ramp}', frames=8)` and visually inspect the contact strip.\n"
            f"3. AUTHOR: Extend or compose a 3-act `vsvfx/1` tree (anticipation -> impact/sustain -> dissipate with `bayer4`/`shrink` fade, `palette_lock: true`, `outline_px <= 2`, peak specks <= 192).\n"
            f"4. REPAIR & COMPARE: Run `craft_auto_repair` on any framing/fade failure and rank variants via `craft_tournament`.\n"
            f"5. EXPORT & PROVE: Export spritesheet via `craft_export_bundle(format='spritesheet', fps=12, cell_px=64)` and verify in-situ via `scene_headless_capture(vfx_preset=..., mode='headless')`.\n"
            f"{TASK_MICRO_DIRECTIVES['effects']}"
        )
    elif name == "compose_2d_tactical_battlefield":
        biome = str(args["biome"]).strip()
        feats = str(args.get("tactical_features") or "water,foliage,searchlights,vpl,sonic,burrow,jumpjet").strip()
        text = (
            f"Compose a unified 2D tactical battlefield in biome='{biome}' integrating ({feats}):\n"
            f"1. DISCOVER: Read `voxelstack://catalog/tactical_2d`, `voxelstack://catalog/motion_primitives`, and `voxelstack://capabilities/composability`.\n"
            f"2. CAUSAL CONSTRAINTS: Keep Track B at 1 DC and <= 262,144 B VRAM (base 249,418 B + optional 8,192 B lazy wake), use world-space Pose Layer Stack + LocomotionOverrideStack2D, single-site `vpl_light_steps`, and FoW-gated `WAVE_SONIC`/`WAVE_LASER`.\n"
            f"3. BUILD WORLD: Call `world_pipeline(action='generate_map', biome='{biome}')` -> `world_pipeline(action='validate_map')` -> `craft_export_bundle(format='terrain_2d')`.\n"
            f"4. IN-SITU VERIFY: Run `scene_headless_capture(map_name=..., water_enhanced=True, foliage_wind=True, searchlights_enabled=True, vpl_light_steps=8, sonic_wave=True, burrow_demo=True, jumpjet_demo=True, presenter_mode='sharp_bilinear', check_liveness=True)` and verify `orphans_delta == 0`, `dc == 1`, `vram <= 262144`."
        )
    elif name == "build_rts_map_and_roster":
        biome = str(args["biome"]).strip()
        players = str(args.get("players") or "2").strip()
        factions = str(args.get("factions") or "vanguard,synapse").strip()
        text = (
            f"Build a tournament-fair RTS map and faction roster (biome={biome}, players={players}, factions={factions}):\n"
            f"1. Read `voxelstack://schemas/vsmap1` and `voxelstack://schemas/vsroster1`.\n"
            f"2. Generate map: `world_pipeline(action='generate_map', biome='{biome}', players={players}, out_path=...)`.\n"
            f"3. Validate fairness: `world_pipeline(action='validate_map', source_path=...)` (`ok == true`, check `symmetry_mae_vox`, `q10_fim_parity_pct`).\n"
            f"4. Audit roster budgets: `world_pipeline(action='build_roster', ..., budget_mode='match_partitioned')` confirming Impostor `<= 64 SB` and Shadow `<= 16 SB` (live RTS gate `<= 13/16`).\n"
            f"5. Verify deterministic combat balance via `sim_run_probe(factions='{factions}', ticks=600)`."
        )
    elif name == "import_to_voxel_stack":
        kind = str(args["source_kind"]).strip()
        track = str(args.get("target_track") or "2d").strip()
        text = (
            f"Import external art via mode='{kind}' for target_track='{track}':\n"
            f"1. Read `voxelstack://capabilities/invariants` and `voxelstack://catalog/presenter_viewmodes`.\n"
            f"2. Call `craft_build_asset(mode='{kind}', source_path=..., mode_grid_snap=True)` to produce `.vsvox`.\n"
            f"3. Audit with `craft_audit_asset(source_path=..., biome='temperate')`; check for `BAKED_SHADOW`, `THIN_RUN`, `LOW_OKLAB_L_SPAN`, and inspect the 3x2 look-round strip.\n"
            f"4. Export target bundle via `craft_export_bundle` (`path_a` with `hd_subpixel_2x=True` for 2D, `aseprite` for round-trip editing, or `single_html` with `presenter='sharp_bilinear'`)."
        )
    elif name == "debug_lockstep_desync":
        ta = str(args.get("trace_a_path") or "").strip()
        tb = str(args.get("trace_b_path") or "").strip()
        text = (
            f"Run non-invasive lockstep desync forensics (trace_a={ta or 'capture via sim_run_probe'}, trace_b={tb or 'peer trace'}):\n"
            f"1. Read `voxelstack://schemas/vssyncforensics1` and `voxelstack://cookbook/lockstep_desync_triage`.\n"
            f"2. Never mutate frozen `adapters/godot/rts_template/*`. Capture traces via `sim_run_probe(forensics_out=..., forensics_window=128)`.\n"
            f"3. Call `sim_diff_forensics(trace_a_path=..., trace_b_path=...)`.\n"
            f"4. Check `status` (`diverged` vs `diverged_before_window` vs `no_overlapping_ticks`), inspect `first_divergent_tick`, `first_subsystem`, `entity_id`, and `field_diffs` (lossless `i64` decimal / `u64` hex)."
        )
    else:  # verify_and_ship_cleanroom
        track = str(args["target_track"]).strip()
        out_dir = str(args.get("out_dir") or "<jailed_out_dir>").strip()
        text = (
            f"Verify and ship a clean-room Godot integration (target_track={track}, out_dir={out_dir}):\n"
            f"1. Read `voxelstack://capabilities/invariants` and `voxelstack://catalog/gates`.\n"
            f"2. Call `world_pipeline(action='install_sdk', out_path='{out_dir}', with_template={track in ('3d', 'both')}, with_2d_template={track in ('2d', 'both')}, clean=True)`.\n"
            f"3. Verify clean-room runtime via `scene_headless_capture(mode='headless', presenter_mode='sharp_bilinear')` (`orphans_delta == 0`, `dc == 1`, `vram <= 262144`) and `sim_run_probe(ticks=200)`.\n"
            f"4. Confirm frozen core diffs (`engine/vsvox.py`, `requirements.txt`, `voxel_path_b/`, `rts_template/`, `verify_g29..g36`) remain `0 B`."
        )

    return {
        "description": pdef["description"],
        "messages": [{"role": "user", "content": {"type": "text", "text": text}}],
    }


# ---------------------------------------------------------------------------
# Strict Schema Validation & Helpers
# ---------------------------------------------------------------------------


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


def _check_enum(
    value: str,
    allowed: frozenset[str],
    name: str,
    *,
    fix_resource: str | None = None,
) -> str:
    if value not in allowed:
        raise ToolDomainError(
            f"Invalid {name} '{value}' (allowed: {sorted(allowed)})",
            valid_values=sorted(allowed),
            fix_resource=fix_resource,
        )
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
            "studio_introspect": self._tool_studio_introspect,
            "studio_route_doc": self._tool_studio_route_doc,
            "craft_build_asset": self._tool_craft_build_asset,
            "craft_audit_asset": self._tool_craft_audit_asset,
            "craft_audit_vfx": self._tool_craft_audit_vfx,
            "craft_auto_repair": self._tool_craft_auto_repair,
            "craft_tournament": self._tool_craft_tournament,
            "craft_export_bundle": self._tool_craft_export_bundle,
            "world_pipeline": self._tool_world_pipeline,
            "scene_headless_capture": self._tool_scene_headless_capture,
            "sim_run_probe": self._tool_sim_run_probe,
            "sim_diff_forensics": self._tool_sim_diff_forensics,
        }

    def close(self) -> None:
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
            raise ToolDomainError(
                f"Path is outside allowed workspace roots: {raw_path!r}",
                fix_resource="voxelstack://capabilities/invariants",
            )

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
                    raise ToolDomainError(
                        f"Write target is in a protected path: {raw_path!r}",
                        fix_resource="voxelstack://capabilities/invariants",
                    )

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
        drop_floating: bool = False,
        weld_gaps: int = 0,
    ) -> tuple[Path, str, dict[str, Any] | None]:
        from engine import csg_voxel as engine_csg
        from engine import ply_dsl as engine_ply
        from engine import presets as engine_presets
        from engine import vsvox as engine_vsvox

        schema_tag = str(spec.get("schema") or "vscsg/2")
        if schema_tag == "vsvfx/1":
            raise ToolDomainError(
                "vsvfx/1 specs are not 3D voxel assets; use craft_audit_vfx",
                fix_resource="voxelstack://schemas/vsvfx1",
            )
        preset = engine_presets.get_default_preset("armor")
        ao_strength = float(preset.get("ao_strength", 0.35))

        if schema_tag == engine_ply.PLY_SCHEMA:
            val = engine_ply.ply_validate(spec)
            if not val.get("ok"):
                raise ToolDomainError(
                    f"Invalid vsply/1 spec: {(val.get('errors') or [])[:3]}",
                    fix_resource="voxelstack://schemas/vsply1",
                )
            built = engine_ply.build_vsvox_from_ply(
                spec,
                out_dir=str(out_dir),
                asset_id=asset_id,
                ao_strength=ao_strength,
                drop_floating=drop_floating,
                weld_gaps=int(weld_gaps),
                strict=True,
            )
            return Path(built["vsvox_path"]), schema_tag, None

        val = engine_csg.csg_validate(spec, base_dir=base_dir)
        if not val.get("ok"):
            raise ToolDomainError(
                f"Invalid {schema_tag} spec: {(val.get('errors') or [])[:3]}",
                fix_resource="voxelstack://schemas/vscsg2",
            )
        bundle = engine_csg.compile_csg_spec(
            spec,
            drop_floating=drop_floating,
            strict=True,
            base_dir=base_dir,
            weld_gaps=int(weld_gaps),
        )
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
        next_actions: list[str] | None = None,
        related_resources: list[str] | None = None,
    ) -> dict[str, Any]:
        out_payload = dict(payload)
        if not is_error:
            if next_actions:
                out_payload.setdefault("next_actions", next_actions[:3])
            if related_resources:
                out_payload.setdefault("related_resources", related_resources[:3])
        content: list[dict[str, Any]] = []
        img_block: dict[str, Any] | None = None
        if include_image and png_path is not None and not is_error:
            img_block, omit_reason = _encode_mcp_png(png_path)
            if omit_reason is not None:
                out_payload["image_omitted_reason"] = omit_reason
        content.append({"type": "text", "text": _format_mcp_json(out_payload)})
        if img_block is not None:
            content.append(img_block)
        return {"content": content, "isError": is_error}

    # --- Tool implementations (12 orthogonal semantic tools) ---

    def _tool_studio_introspect(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import capabilities as cap

        domain = str(args.get("domain", "all")).strip().lower()
        detail = _check_enum(
            str(args.get("detail", "index")).strip().lower(),
            _VALID_INTROSPECT_DETAILS,
            "detail",
            fix_resource="voxelstack://capabilities/index",
        )
        query = args.get("query")
        try:
            res = cap.query_capabilities(domain=domain, detail=detail, query=query)
        except ValueError as exc:
            raise ToolDomainError(
                str(exc),
                valid_values=["all", *cap.CAPABILITY_DOMAINS],
                fix_resource="voxelstack://capabilities/index",
            ) from exc
        return self._make_tool_result(
            {"ok": True, **res},
            next_actions=["resources/read(voxelstack://capabilities/composability)", "studio_route_doc(topic='mcp')"],
            related_resources=["voxelstack://capabilities/index", "voxelstack://capabilities/invariants"],
        )

    def _tool_studio_route_doc(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import doc_router

        topic = args["topic"].strip()
        if not topic:
            raise ToolDomainError(
                "Argument 'topic' must be non-empty",
                valid_values=list(doc_router.DOC_ROUTE_TOPICS),
                fix_resource="voxelstack://capabilities/index",
            )
        schema_json = bool(args.get("schema_json", False))
        try:
            if schema_json:
                data = doc_router.get_doc_route_schema(topic)
            else:
                data = doc_router.resolve_doc_route(topic, REPO_ROOT)
        except (KeyError, ValueError) as exc:
            raise ToolDomainError(
                str(exc),
                valid_values=list(doc_router.DOC_ROUTE_TOPICS),
                fix_resource="voxelstack://capabilities/index",
            ) from exc
        return self._make_tool_result(
            {"ok": True, "topic": topic, "schema_json": schema_json, "result": data},
            next_actions=["studio_introspect(domain='all', detail='index')"],
            related_resources=["voxelstack://capabilities/index"],
        )

    def _tool_craft_build_asset(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import csg_voxel as engine_csg
        from engine import inverse_ref as engine_inv

        mode = _check_enum(
            args["mode"].strip().lower(),
            _VALID_BUILD_MODES,
            "mode",
            fix_resource="voxelstack://catalog/body_plans",
        )
        include_image = bool(args.get("include_image", True))
        drop_floating = bool(args.get("drop_floating", False))
        weld_gaps = int(args.get("weld_gaps", 0))
        if weld_gaps not in (0, 1, 2):
            raise ToolDomainError("weld_gaps must be 0, 1, or 2")
        scale = float(args.get("scale", 1.0))

        if "out_dir" in args:
            out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
            out_dir.mkdir(parents=True, exist_ok=True)
        else:
            out_dir = self._new_work_dir(f"build_{mode}")

        vs_path: Path | None = None
        preview_png: Path | None = None
        extra_meta: dict[str, Any] = {}

        if mode == "csg_plan":
            bp = str(args.get("body_plan") or "").strip()
            if bp not in engine_csg.BODY_PLANS:
                raise ToolDomainError(
                    f"Invalid or missing body_plan '{bp}'",
                    valid_values=sorted(engine_csg.BODY_PLANS.keys()),
                    fix_resource="voxelstack://catalog/body_plans",
                )
            aid = _sanitize_id(args.get("asset_id") or bp)
            overrides: dict[str, Any] = {"asset_id": aid, "scale": scale}
            if args.get("surface_patterns"):
                overrides["surface_patterns"] = list(args["surface_patterns"])
            spec = engine_csg.build_csg_from_body_plan(bp, overrides=overrides)
            vs_path, schema_tag, bundle = self._compile_spec_to_vsvox(
                spec, out_dir, asset_id=aid, drop_floating=drop_floating, weld_gaps=weld_gaps
            )
            extra_meta["schema"] = schema_tag
            extra_meta["body_plan"] = bp
            extra_meta["parts_count"] = len((bundle or {}).get("parts") or [])
            lr = engine_inv.render_look_round_strip(str(vs_path), out_dir, asset_id=aid, compiled_bundle=bundle)
            preview_png = Path(lr["strip_path"])
        elif mode in ("csg_raw", "ply"):
            has_p = "source_path" in args
            has_s = "inline_spec_json" in args
            if has_p == has_s:
                raise ToolDomainError(f"mode='{mode}' requires exactly one of 'source_path' or 'inline_spec_json'")
            base_dir: Path | None = None
            if has_p:
                src = self._resolve_safe_path(args["source_path"], must_exist=True)
                if not src.is_file():
                    raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
                spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                aid = _sanitize_id(args.get("asset_id") or str(spec.get("asset_id") or src.stem))
                base_dir = src.parent
            else:
                spec = _parse_inline_spec(args["inline_spec_json"])
                aid = _sanitize_id(args.get("asset_id") or str(spec.get("asset_id") or mode))
            vs_path, schema_tag, bundle = self._compile_spec_to_vsvox(
                spec, out_dir, asset_id=aid, base_dir=base_dir, drop_floating=drop_floating, weld_gaps=weld_gaps
            )
            extra_meta["schema"] = schema_tag
            lr = engine_inv.render_look_round_strip(str(vs_path), out_dir, asset_id=aid, compiled_bundle=bundle)
            preview_png = Path(lr["strip_path"])
        elif mode == "from_png":
            if "source_path" not in args:
                raise ToolDomainError("mode='from_png' requires 'source_path'")
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            aid = _sanitize_id(args.get("asset_id") or src.stem)
            from engine import png_extruder as engine_png

            res = engine_png.extrude_png_to_vsvox(
                src,
                out_dir,
                asset_id=aid,
                thickness_profile=str(args.get("thickness_profile", "rounded")),
                back_fill=str(args.get("back_fill", "mirrored")),
                weld_gaps=weld_gaps if weld_gaps in (1, 2) else 1,
            )
            vs_path = Path(res["vsvox_path"])
            lr = engine_inv.render_look_round_strip(str(vs_path), out_dir, asset_id=aid)
            preview_png = Path(lr["strip_path"])
            extra_meta["extrude_summary"] = {k: v for k, v in res.items() if k in ("dims_wdz", "voxel_count", "palette_colors", "thickness_profile", "back_fill", "components_6conn_after")}
        elif mode == "import_slices":
            if "source_path" not in args:
                raise ToolDomainError("mode='import_slices' requires 'source_path'")
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            aid = _sanitize_id(args.get("asset_id") or src.stem)
            from engine import slice_importer

            res = slice_importer.import_slices_to_vsvox(src, out_dir, asset_id=aid)
            vp_str = res.get("vsvox_path")
            if isinstance(vp_str, str):
                vs_path = Path(vp_str)
                lr = engine_inv.render_look_round_strip(str(vs_path), out_dir, asset_id=aid)
                preview_png = Path(lr["strip_path"])
            extra_meta["import_summary"] = {k: v for k, v in res.items() if k in ("asset_id", "parts", "frames", "bytes")}
        else:
            # import_3d, import_vox, refine_ref via jailed cli.py invocation
            if "source_path" not in args:
                raise ToolDomainError(f"mode='{mode}' requires 'source_path'")
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            aid = _sanitize_id(args.get("asset_id") or src.stem)
            cli_sub = mode.replace("_", "-")
            cmd = [sys.executable, str(REPO_ROOT / "cli.py"), cli_sub, str(src), "--out", str(out_dir)]
            if mode in ("import_3d", "import_vox"):
                if mode == "import_3d" and args.get("animation_clip") is not None:
                    cmd.extend(["--animation-clip", str(args["animation_clip"]), "--fps", str(int(args.get("fps", 12)))])
                else:
                    cmd.extend(["--format", "vsvox"])
            elif mode == "refine_ref":
                if "ref_path" not in args:
                    raise ToolDomainError("mode='refine_ref' requires 'ref_path'")
                ref_p = self._resolve_safe_path(args["ref_path"], must_exist=True)
                cmd.extend(["--ref", str(ref_p)])
                if bool(args.get("mode_grid_snap", True)):
                    cmd.append("--mode-grid-snap")
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=120, check=False)
            if proc.returncode != 0:
                tail = (proc.stderr or proc.stdout).strip()[:400]
                raise ToolDomainError(f"{cli_sub} failed (rc={proc.returncode}): {tail}")
            found_vs = sorted(out_dir.rglob("*.vsvox"))
            if found_vs:
                vs_path = found_vs[0]
                lr = engine_inv.render_look_round_strip(str(vs_path), out_dir, asset_id=aid)
                preview_png = Path(lr["strip_path"])
            extra_meta["cli_stdout_tail"] = proc.stdout.strip()[-300:]

        payload: dict[str, Any] = {
            "ok": True,
            "mode": mode,
            "asset_id": aid,
            "out_dir": str(out_dir),
            "vsvox_path": str(vs_path) if vs_path is not None else None,
            "bytes": vs_path.stat().st_size if (vs_path is not None and vs_path.is_file()) else 0,
            **extra_meta,
        }
        return self._make_tool_result(
            payload,
            png_path=preview_png,
            include_image=include_image,
            next_actions=[
                f"craft_audit_asset(source_path='{vs_path}', biome='temperate')" if vs_path else "craft_audit_asset(...)",
                "craft_export_bundle(format='path_a', hd_subpixel_2x=True, ...)",
            ],
            related_resources=["voxelstack://schemas/vscsg2", "voxelstack://catalog/diagnostics"],
        )

    def _tool_craft_tournament(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.aesthetic_qa import render_candidate_tournament

        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome", fix_resource="voxelstack://catalog/biomes")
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
        return self._make_tool_result(
            payload,
            png_path=strip_path,
            include_image=include_image,
            next_actions=["craft_audit_asset(source_path=<winner>, biome=...)", "craft_auto_repair(...)"],
            related_resources=["voxelstack://catalog/biomes", "voxelstack://catalog/diagnostics"],
        )

    def _tool_craft_audit_asset(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.aesthetic_qa import audit_asset_aesthetics
        from engine import inverse_ref as engine_inv
        from engine import motion_qa as engine_mqa
        from engine import roster_builder as engine_roster

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        if has_path == has_inline:
            raise ToolDomainError("Specify exactly one of 'source_path' or 'inline_spec_json'")

        role = _check_enum(args.get("role", "any"), _VALID_ROLES, "role")
        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome", fix_resource="voxelstack://catalog/biomes")
        yaw = float(args.get("yaw", 45.0))
        elev = float(args["elev"]) if "elev" in args else None
        include_image = bool(args.get("include_image", True))
        want_motion_qa = bool(args.get("motion_qa", False))
        arcs_clip = str(args["arcs"]).strip() if args.get("arcs") else None
        focus_target = str(args["focus"]).strip() if args.get("focus") else None
        changes_only = bool(args.get("changes", False))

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
                arcs_clip=arcs_clip,
                focus_target=focus_target,
                changes_only=changes_only,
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
            mqa_summary: dict[str, Any] | None = None
            if want_motion_qa:
                mqa_rep = engine_mqa.run_motion_qa_bundle(vs_path, out_dir=work_dir, asset_id=aid)
                mqa_summary = {
                    "ok": bool(mqa_rep.get("ok", True)),
                    "clips_audited": len(mqa_rep.get("clips") or {}),
                    "diagnostics": list(mqa_rep.get("diagnostics") or [])[:6],
                }
        except ToolDomainError:
            raise
        except (ValueError, OSError, EOFError, json.JSONDecodeError) as exc:
            raise ToolDomainError(f"Asset audit failed: {exc}") from exc

        strip_path = Path(lr["strip_path"])
        lr_aud = lr.get("audit") or {}
        payload: dict[str, Any] = {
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
        if mqa_summary is not None:
            payload["motion_qa"] = mqa_summary
        mdir = _resolve_micro_directive(args.get("directive"), role=role)
        if mdir is not None:
            payload["micro_directive"] = mdir
        if bool(args.get("sightlines")) or bool(args.get("compact_telemetry")) or bool(args.get("identity_check")):
            from engine import spritesheet_exporter as engine_sheet
            from engine import volumetric_qa as engine_vqa
            from engine import vsvox as engine_vsvox

            if compiled_bundle is not None and compiled_bundle.get("parts"):
                vqa_parts = list(compiled_bundle["parts"])
                vqa_dz = float(compiled_bundle.get("canonical_dz", 1.0))
            else:
                dec_v = engine_vsvox.decode_vsvox(vs_path.read_bytes())
                vqa_parts, _ = engine_sheet.vsvox_decoded_to_compiled_parts(dec_v, frame_idx=0)
                vqa_dz = float(dec_v.get("canonical_dz", 1.0))
            if bool(args.get("sightlines")):
                payload["sightlines"] = engine_vqa.audit_seven_view_sightlines(vqa_parts, canonical_dz=vqa_dz)
            if bool(args.get("compact_telemetry")):
                ct = engine_vqa.build_compact_telemetry(vqa_parts)
                payload["compact_telemetry"] = ct["text"]
            if bool(args.get("identity_check")):
                import numpy as np

                view_imgs: dict[str, Any] = {}
                for vn, yw in (("front", 0.0), ("right", 90.0), ("back", 180.0), ("left", 270.0)):
                    dda_v = engine_inv.render_parts_orthographic_dda(
                        vqa_parts, canvas_hw=(48, 48), yaw_deg=yw, elev_deg=0.0, canonical_dz=vqa_dz, screen_center_xy=(24.0, 42.0), shaded=False
                    )
                    view_imgs[vn] = np.asarray(dda_v["rgba"], dtype=np.uint8)
                payload["identity_check"] = engine_mqa.audit_character_identity_consistency(view_imgs)
        next_acts = (
            ["craft_auto_repair(...)"]
            if not payload["ok"]
            else ["craft_export_bundle(format='path_a', hd_subpixel_2x=True, ...)", "scene_headless_capture(...)"]
        )
        return self._make_tool_result(
            payload,
            png_path=strip_path,
            include_image=include_image,
            next_actions=next_acts,
            related_resources=["voxelstack://catalog/diagnostics", "voxelstack://catalog/biomes"],
        )

    def _tool_craft_audit_vfx(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import vfx_tree as engine_vfx

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        has_preset = "preset" in args
        if sum((has_path, has_inline, has_preset)) != 1:
            raise ToolDomainError(
                "Specify exactly one of 'source_path', 'inline_spec_json', or 'preset'",
                fix_resource="voxelstack://catalog/vfx_presets",
            )

        frames = int(args.get("frames", 8))
        if frames < 4 or frames > 16:
            raise ToolDomainError(f"frames must be in [4, 16] (got {frames})")
        emit_gif = bool(args.get("emit_gif", False))
        include_image = bool(args.get("include_image", True))

        if has_preset:
            pname = str(args["preset"]).strip()
            if pname not in engine_vfx.ALL_VFX_PRESETS:
                raise ToolDomainError(
                    f"Unknown VFX preset '{pname}'",
                    valid_values=sorted(engine_vfx.ALL_VFX_PRESETS.keys()),
                    fix_resource="voxelstack://catalog/vfx_presets",
                )
            spec = copy.deepcopy(engine_vfx.ALL_VFX_PRESETS[pname])
            aid = _sanitize_id(pname)
        elif has_path:
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            if not src.is_file():
                raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
            spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
            aid = _sanitize_id(str(spec.get("id") or src.stem))
        else:
            spec = _parse_inline_spec(args["inline_spec_json"])
            aid = _sanitize_id(str(spec.get("id") or "inline_vfx"))

        if "ramp" in args:
            rname = str(args["ramp"]).strip()
            if rname not in engine_vfx.VFX_RAMPS:
                raise ToolDomainError(
                    f"Unknown VFX ramp '{rname}'",
                    valid_values=sorted(engine_vfx.VFX_RAMPS.keys()),
                    fix_resource="voxelstack://catalog/vfx_ramps",
                )
            ramp_hex = list(engine_vfx.VFX_RAMPS[rname])
            for node in spec.get("nodes") or []:
                if isinstance(node, dict) and ("ramp" in node or node.get("kind") != "light_pulse"):
                    node["ramp"] = list(ramp_hex)

        if str(spec.get("schema") or "") != "vsvfx/1":
            raise ToolDomainError(
                f"Expected schema 'vsvfx/1' (got {spec.get('schema')!r})",
                fix_resource="voxelstack://schemas/vsvfx1",
            )

        compiled, report = engine_vfx.compile_vfx_tree(spec)
        if not report.get("ok") or compiled is None:
            raise ToolDomainError(
                f"vsvfx/1 compile failed: {(report.get('errors') or [])[:4]}",
                fix_resource="voxelstack://schemas/vsvfx1",
            )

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
        if bool(args.get("emit_apng", False)):
            apng_path = work_dir / f"{aid}_vfx.apng"
            apng_res = engine_vfx.render_vfx_apng(compiled, apng_path)
            payload["apng_path"] = str(apng_res.get("apng_path") or apng_path)
        payload["micro_directive"] = {"topic": "effects", "text": TASK_MICRO_DIRECTIVES["effects"]}

        return self._make_tool_result(
            payload,
            png_path=final_strip,
            include_image=include_image,
            next_actions=["craft_export_bundle(format='spritesheet', ...)", "scene_headless_capture(vfx_preset=...)"],
            related_resources=["voxelstack://catalog/vfx_presets", "voxelstack://catalog/vfx_ramps"],
        )

    def _tool_craft_auto_repair(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine.aesthetic_qa import audit_asset_aesthetics
        from engine.agent_loop import auto_repair_spec
        from engine import inverse_ref as engine_inv

        has_path = "source_path" in args
        has_inline = "inline_spec_json" in args
        if has_path == has_inline:
            raise ToolDomainError("Specify exactly one of 'source_path' or 'inline_spec_json'")

        biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome", fix_resource="voxelstack://catalog/biomes")
        role = _check_enum(args.get("role", "any"), _VALID_ROLES, "role")
        include_spec = bool(args.get("include_spec", False))
        include_ba_img = bool(args.get("include_before_after_image", False))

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

        allowed_mask: Any = None
        if args.get("allowed_region_mask"):
            raw_m = str(args["allowed_region_mask"]).strip()
            parts_csv = [tok.strip() for tok in raw_m.split(",") if tok.strip()]
            if len(parts_csv) == 4 and all(p.lstrip("-").isdigit() for p in parts_csv):
                allowed_mask = [int(p) for p in parts_csv]
            else:
                from PIL import Image
                import numpy as np

                mp = self._resolve_safe_path(raw_m, must_exist=True)
                with Image.open(mp) as im_m:
                    arr_m = np.asarray(im_m.convert("L"), dtype=np.uint8)
                allowed_mask = arr_m >= 128

        try:
            res = auto_repair_spec(
                spec,
                biome=biome,
                role=role,
                base_dir=base_dir,
                allowed_region_mask=allowed_mask,
                weld_gaps=bool(args.get("weld_gaps", False)),
            )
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

        ba_png: Path | None = None
        if include_ba_img and isinstance(repaired, dict) and str(res.get("schema") or "") != "vsvfx/1":
            try:
                tmp_ba = self._new_work_dir("repair_ba")
                vs_b, _, bun_b = self._compile_spec_to_vsvox(spec, tmp_ba / "before", asset_id=f"{aid}_b", base_dir=base_dir)
                vs_a, _, bun_a = self._compile_spec_to_vsvox(repaired, tmp_ba / "after", asset_id=f"{aid}_a", base_dir=base_dir)
                lr_b = engine_inv.render_look_round_strip(str(vs_b), tmp_ba / "before", asset_id=f"{aid}_b", compiled_bundle=bun_b)
                lr_a = engine_inv.render_look_round_strip(str(vs_a), tmp_ba / "after", asset_id=f"{aid}_a", compiled_bundle=bun_a)
                aes_b = audit_asset_aesthetics(vs_b, biome=biome, role=role, compiled_bundle=bun_b)
                aes_a = audit_asset_aesthetics(vs_a, biome=biome, role=role, compiled_bundle=bun_a)
                payload["before_score"] = aes_b.get("aesthetic_score")
                payload["after_score"] = aes_a.get("aesthetic_score")
                ba_png = _stitch_before_after_png(
                    Path(lr_b["strip_path"]), Path(lr_a["strip_path"]), tmp_ba / f"{aid}_before_after.png"
                )
                payload["before_after_png"] = str(ba_png)
            except Exception as exc:
                payload["before_after_warning"] = str(exc)

        if include_spec:
            payload["repaired_spec"] = repaired
        return self._make_tool_result(
            payload,
            png_path=ba_png,
            include_image=include_ba_img and (ba_png is not None),
            next_actions=[f"craft_audit_asset(source_path='{out_path}', biome='{biome}')"],
            related_resources=["voxelstack://catalog/diagnostics"],
        )

    def _tool_craft_export_bundle(self, args: dict[str, Any]) -> dict[str, Any]:
        fmt = _check_enum(args["format"], _VALID_EXPORT_FORMATS, "format", fix_resource="voxelstack://capabilities/asset_craft")
        out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
        out_dir.mkdir(parents=True, exist_ok=True)
        include_image = bool(args.get("include_image", True))
        hd_2x = bool(args.get("hd_subpixel_2x", False))

        src: Path | None = None
        if fmt != "tileset":
            if not args.get("source_path"):
                raise ToolDomainError(f"format='{fmt}' requires 'source_path'")
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            if not src.is_file():
                raise ToolDomainError(f"source_path is not a file: {args['source_path']!r}")
        aid = _sanitize_id(args.get("asset_id") or (src.stem.replace(".vsmap", "") if src else args.get("biome", "tileset")))

        def _ensure_vsvox() -> Path:
            assert src is not None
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
                dedup = bool(args.get("dedup_slices", True))
                s2x = [float(x) for x in args["scale2x_sizes"]] if args.get("scale2x_sizes") else None
                meta = export_vsvox_to_path_a(
                    vs_path,
                    out_dir,
                    export_scale=scale,
                    asset_id=aid,
                    dedup_slices=dedup,
                    scale2x_sizes=s2x,
                    hd_subpixel_2x=hd_2x,
                )
                payload: dict[str, Any] = {
                    "ok": True,
                    "format": fmt,
                    "asset_id": aid,
                    "hd_subpixel_2x": hd_2x,
                    "out_dir": str(out_dir),
                    "manifest_path": str(out_dir / "metadata.json"),
                    "summary": meta.get("summary") or {"export_scale": scale, "hd_subpixel_2x": hd_2x},
                }
            elif fmt == "spritesheet":
                assert src is not None
                if src.suffix.lower() == ".json":
                    spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                    if str(spec.get("schema") or "") == "vsvfx/1":
                        if hd_2x:
                            raise ToolDomainError("hd_subpixel_2x is only supported for 3D .vsvox inputs, not vsvfx/1")
                        from engine import vfx_tree as engine_vfx

                        compiled, rep = engine_vfx.compile_vfx_tree(spec)
                        if not rep.get("ok") or compiled is None:
                            raise ToolDomainError(f"vsvfx/1 compile failed: {(rep.get('errors') or [])[:4]}")
                        fps = int(args.get("fps", 12))
                        cell_px = int(args.get("cell_px", 64))
                        meta = engine_vfx.export_vfx_spritesheet(
                            compiled,
                            out_dir,
                            asset_id=aid,
                            fps=fps,
                            cell_px=cell_px,
                            emit_apng=bool(args.get("apng", False)),
                        )
                        diff_name = (meta.get("maps") or {}).get("diffuse")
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
                shadow = _check_enum(args.get("shadow", "projected"), _VALID_SHADOW_MODES, "shadow")
                outline = int(args.get("outline", 1))
                maps_list = list(args.get("maps") or [])
                meta = export_vsvox_spritesheet(
                    vs_path,
                    out_dir,
                    dirs=dirs,
                    shadow=shadow,
                    outline=outline,
                    maps=maps_list,
                    godot_res_dir=str(args.get("godot_res_dir") or ""),
                    asset_id=aid,
                    hd_subpixel_2x=hd_2x,
                    emit_apng=bool(args.get("apng", False)),
                    exterior_outline_only=bool(args.get("exterior_outline_only", False)),
                )
                diff_name = (meta.get("maps") or {}).get("diffuse")
                if isinstance(diff_name, str):
                    preview_png = out_dir / diff_name
                payload = {
                    "ok": True,
                    "format": fmt,
                    "asset_id": aid,
                    "hd_subpixel_2x": hd_2x,
                    "out_dir": str(out_dir),
                    "sheet_json": str(out_dir / f"{aid}_sheet.json"),
                    "aseprite_json": str(out_dir / meta["aseprite_json"]) if meta.get("aseprite_json") else None,
                    "loop_seam_audit": meta.get("loop_seam_audit", {}),
                    "preview_png": str(preview_png) if preview_png else None,
                }
            elif fmt == "vox":
                from engine.interop_exporter import export_vsvox_to_vox

                vs_path = _ensure_vsvox()
                meta = export_vsvox_to_vox(vs_path, out_dir / f"{aid}.vox", asset_id=aid)
                payload = {"ok": True, "micro_directive": _resolve_micro_directive(fmt="vox"), **meta}
            elif fmt == "glb":
                from engine.interop_exporter import export_vsvox_to_glb

                vs_path = _ensure_vsvox()
                meta = export_vsvox_to_glb(vs_path, out_dir / f"{aid}.glb", asset_id=aid)
                payload = {"ok": True, "micro_directive": _resolve_micro_directive(fmt="glb"), **meta}
            elif fmt == "package":
                from engine.interop_exporter import export_voxel_package

                vs_path = _ensure_vsvox()
                src_spec = src if (src is not None and src.suffix.lower() == ".json") else None
                meta = export_voxel_package(
                    vs_path,
                    out_dir / f"{aid}_package.zip",
                    asset_id=aid,
                    source_spec_path=src_spec,
                    dirs=int(args.get("dirs", 8)),
                )
                payload = {"ok": True, "micro_directive": _resolve_micro_directive(fmt="package"), **meta}
            elif fmt == "apng":
                assert src is not None
                if src.suffix.lower() == ".json":
                    spec = _parse_inline_spec(src.read_text(encoding="utf-8"), label=src.name)
                    if str(spec.get("schema") or "") == "vsvfx/1":
                        from engine import vfx_tree as engine_vfx

                        compiled, rep = engine_vfx.compile_vfx_tree(spec)
                        if not rep.get("ok") or compiled is None:
                            raise ToolDomainError(f"vsvfx/1 compile failed: {(rep.get('errors') or [])[:4]}")
                        apng_res = engine_vfx.render_vfx_apng(
                            compiled, out_dir / f"{aid}_anim.apng", fps=int(args.get("fps", 12)), cell_px=int(args.get("cell_px", 64))
                        )
                        payload = {"ok": True, "format": "apng", "asset_id": aid, **apng_res}
                        return self._make_tool_result(payload, png_path=None, include_image=False)
                from engine.spritesheet_exporter import export_vsvox_spritesheet

                vs_path = _ensure_vsvox()
                meta = export_vsvox_spritesheet(
                    vs_path,
                    out_dir,
                    dirs=int(args.get("dirs", 8)),
                    shadow=_check_enum(args.get("shadow", "projected"), _VALID_SHADOW_MODES, "shadow"),
                    outline=int(args.get("outline", 1)),
                    asset_id=aid,
                    emit_aseprite_json=False,
                    emit_apng=True,
                )
                payload = {
                    "ok": True,
                    "format": "apng",
                    "asset_id": aid,
                    "apng_path": str(out_dir / str(meta.get("apng_file") or f"{aid}_anim.apng")),
                    "sheet_json": str(out_dir / f"{aid}_sheet.json"),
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
                html_mode = _check_enum(args.get("mode", "webgl2"), _VALID_HTML_MODES, "mode")
                presenter = _check_enum(
                    args.get("presenter", "nearest"),
                    _VALID_PRESENTER_MODES,
                    "presenter",
                    fix_resource="voxelstack://catalog/presenter_viewmodes",
                )
                steps = int(args.get("steps", 48))
                out_html = out_dir / f"{aid}.html"
                meta = export_vsvox_single_html(
                    vs_path, out_html, title=aid, mode=html_mode, turntable_steps=steps, presenter=presenter
                )
                payload = {"ok": True, "format": fmt, "presenter": presenter, **meta}
            elif fmt == "tileset":
                from engine.tileset_exporter import export_verified_autotile_16, export_voxel_tileset

                biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome", fix_resource="voxelstack://catalog/biomes")
                if bool(args.get("autotile_16_verified", False)):
                    meta = export_verified_autotile_16(
                        biome=biome,
                        out_dir=out_dir,
                        tile_px=int(args.get("tile_vox", 16)),
                        name=args.get("asset_id"),
                    )
                    preview_png = Path(meta["files"]["atlas"])
                    payload = {"ok": True, "format": fmt, "biome": biome, "mode": "autotile16_verified", "out_dir": str(out_dir), "tile_count": 16, "seam_proof": meta["seam_proof"], "atlas": meta["files"]["atlas"]}
                    return self._make_tool_result(payload, png_path=preview_png, include_image=include_image)
                ts_mode = _check_enum(args.get("mode", "wang16"), _VALID_TILESET_MODES, "mode")
                tile_vox = int(args.get("tile_vox", 16))
                floors = int(args.get("floors", 2))
                elev_deg = float(args.get("elev_deg", 42.8))
                angles = int(args.get("angles", 1))
                maps_list = list(args.get("maps") or ["normal", "depth", "ao"])
                meta = export_voxel_tileset(
                    biome=biome,
                    out_dir=out_dir,
                    mode=ts_mode,
                    tile_vox=tile_vox,
                    floors=floors,
                    elev_deg=elev_deg,
                    angles=angles,
                    maps=maps_list,
                    godot_res_dir=args.get("godot_res_dir"),
                    name=args.get("asset_id"),
                )
                p_path = (meta.get("files") or {}).get("preview")
                if isinstance(p_path, str):
                    preview_png = Path(p_path)
                payload = {"ok": True, "format": fmt, "biome": biome, "mode": ts_mode, "out_dir": str(out_dir), "tile_count": meta.get("tile_count"), "tileset_tres": meta.get("tileset_tres")}
            elif fmt == "map_2d":
                from engine.tileset_exporter import export_vsmap_to_godot_2d

                assert src is not None
                ts_mode = _check_enum(args.get("mode", "wang16"), _VALID_TILESET_MODES, "mode")
                meta = export_vsmap_to_godot_2d(
                    src,
                    out_dir,
                    mode=ts_mode,
                    tile_vox=int(args.get("tile_vox", 16)),
                    floors=int(args.get("floors", 2)),
                    elev_deg=float(args.get("elev_deg", 42.8)),
                    godot_res_dir=args.get("godot_res_dir"),
                )
                payload = {"ok": True, "format": fmt, "mode": ts_mode, "out_dir": str(out_dir), "scene_path": meta.get("scene_path"), "tileset_tres": meta.get("tileset_tres")}
            else:  # terrain_2d
                from engine.tileset_exporter import export_vsmap_to_canvas2d_bundle

                assert src is not None
                state_ov: dict[str, Any] | None = None
                if args.get("state_json_path"):
                    sp = self._resolve_safe_path(args["state_json_path"], must_exist=True)
                    state_ov = _parse_inline_spec(sp.read_text(encoding="utf-8"), label=sp.name)
                cam_ov: dict[str, Any] = {}
                if "yaw_deg" in args:
                    cam_ov["yaw_deg"] = float(args["yaw_deg"])
                if "pitch_deg" in args:
                    cam_ov["pitch_deg"] = float(args["pitch_deg"])
                if "pixel_scale" in args:
                    cam_ov["pixel_scale"] = float(args["pixel_scale"])
                if cam_ov:
                    state_ov = dict(state_ov or {})
                    state_ov["camera"] = {**(state_ov.get("camera") or {}), **cam_ov}
                meta = export_vsmap_to_canvas2d_bundle(
                    src, out_dir, state_overrides=state_ov, godot_res_dir=args.get("godot_res_dir")
                )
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

        return self._make_tool_result(
            payload,
            png_path=preview_png,
            include_image=include_image,
            next_actions=["scene_headless_capture(...)", "world_pipeline(action='install_sdk', ...)"],
            related_resources=["voxelstack://catalog/presenter_viewmodes", "voxelstack://schemas/vst2d1"],
        )

    def _tool_world_pipeline(self, args: dict[str, Any]) -> dict[str, Any]:
        from engine import map_builder as engine_map
        from engine import roster_builder as engine_roster

        action = _check_enum(
            args["action"].strip().lower(),
            _VALID_WORLD_ACTIONS,
            "action",
            fix_resource="voxelstack://schemas/vsmap1",
        )

        if action == "generate_map":
            biome = _check_enum(args.get("biome", "temperate"), _VALID_BIOMES, "biome", fix_resource="voxelstack://catalog/biomes")
            players = int(args.get("players", 2))
            if players < 2 or players > 8:
                raise ToolDomainError(f"players must be in [2, 8] (got {players})")
            seed = int(args.get("seed", 42))
            grid = int(args.get("grid", 129))
            if grid not in (129, 257, 513):
                raise ToolDomainError(f"grid must be 129, 257, or 513 (got {grid})")
            cell_size = float(args.get("cell_size", 8.0))
            splat_size = int(args.get("splat_size", 128))
            if "out_path" in args:
                out_path = self._resolve_safe_path(args["out_path"], for_write=True)
            else:
                out_path = self._new_work_dir("map") / f"{biome}_{players}p.vsmap.json"
            out_path.parent.mkdir(parents=True, exist_ok=True)
            map_name = out_path.stem.replace(".vsmap", "")
            mdata = engine_map.generate_rts_map(
                name=map_name, biome=biome, players=players, seed=seed,
                grid_w=grid, grid_d=grid, cell_size=cell_size, splat_size=splat_size,
            )
            engine_map.save_rts_map(mdata, out_path)
            val = engine_map.validate_rts_map(mdata)
            return self._make_tool_result(
                {
                    "ok": bool(val.get("ok", True)),
                    "action": action,
                    "map_path": str(out_path),
                    "biome": biome,
                    "players": players,
                    "seed": seed,
                    "grid": grid,
                    "validation": val,
                },
                next_actions=[
                    f"craft_export_bundle(format='terrain_2d', source_path='{out_path}', out_dir=...)",
                    f"scene_headless_capture(map_name='{out_path}')",
                ],
                related_resources=["voxelstack://schemas/vsmap1"],
            )

        if action == "validate_map":
            if "source_path" not in args:
                raise ToolDomainError("action='validate_map' requires 'source_path'")
            src = self._resolve_safe_path(args["source_path"], must_exist=True)
            mdata = engine_map.load_rts_map(src)
            val = engine_map.validate_rts_map(mdata)
            return self._make_tool_result(
                {"ok": bool(val.get("ok", False)), "action": action, "map_path": str(src), "validation": val},
                next_actions=["craft_export_bundle(format='terrain_2d', ...)"],
                related_resources=["voxelstack://schemas/vsmap1"],
            )

        if action == "build_roster":
            has_p = "source_path" in args
            has_s = "inline_manifest_json" in args
            if has_p == has_s:
                raise ToolDomainError("action='build_roster' requires exactly one of 'source_path' or 'inline_manifest_json'")
            if has_p:
                manifest_path = self._resolve_safe_path(args["source_path"], must_exist=True)
            else:
                spec = _parse_inline_spec(args["inline_manifest_json"], label="inline_manifest_json")
                manifest_path = self._new_work_dir("roster_in") / "roster.vsroster.json"
                _atomic_write_text(manifest_path, json.dumps(spec, indent=2) + "\n")
            if "out_path" in args:
                out_dir = self._resolve_safe_path(args["out_path"], for_write=True)
            else:
                out_dir = self._new_work_dir("roster_out")
            out_dir.mkdir(parents=True, exist_ok=True)
            bmode = str(args.get("budget_mode", "auto")).strip().lower()
            if bmode not in ("auto", "match_partitioned", "global"):
                raise ToolDomainError(f"Invalid budget_mode '{bmode}'", valid_values=["auto", "match_partitioned", "global"])
            rep = engine_roster.build_faction_roster(
                manifest_path, out_dir=out_dir, force=bool(args.get("force", False)), budget_mode=bmode
            )
            return self._make_tool_result(
                {"ok": bool(rep.get("ok", False)), "action": action, "out_dir": str(out_dir), "report": rep},
                next_actions=["sim_run_probe(factions='vanguard,synapse')"],
                related_resources=["voxelstack://schemas/vsroster1"],
            )

        # install_sdk
        if "out_path" not in args:
            raise ToolDomainError("action='install_sdk' requires 'out_path'")
        dst = self._resolve_safe_path(args["out_path"], for_write=True)
        cmd = [sys.executable, str(REPO_ROOT / "cli.py"), "install-sdk", "--out", str(dst)]
        if bool(args.get("with_template", False)):
            cmd.append("--with-template")
        if bool(args.get("with_2d_template", False)):
            cmd.append("--with-2d-template")
        if bool(args.get("clean", False)):
            cmd.append("--clean")
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60, check=False)
        if proc.returncode != 0:
            raise ToolDomainError(f"install-sdk failed (rc={proc.returncode}): {(proc.stderr or proc.stdout).strip()[:400]}")
        return self._make_tool_result(
            {
                "ok": True,
                "action": action,
                "out_path": str(dst),
                "with_template": bool(args.get("with_template", False)),
                "with_2d_template": bool(args.get("with_2d_template", False)),
                "stdout_tail": proc.stdout.strip()[-400:],
            },
            next_actions=["scene_headless_capture(mode='headless')"],
            related_resources=["voxelstack://capabilities/invariants"],
        )

    def _tool_scene_headless_capture(self, args: dict[str, Any]) -> dict[str, Any]:
        mode = _check_enum(args.get("mode", "headless"), _VALID_SCENE_MODES, "mode")
        presenter_mode = _check_enum(
            args.get("presenter_mode", "nearest"),
            _VALID_PRESENTER_MODES,
            "presenter_mode",
            fix_resource="voxelstack://catalog/presenter_viewmodes",
        )
        vpl_steps = int(args.get("vpl_light_steps", 0))
        if vpl_steps != 0 and (vpl_steps < 2 or vpl_steps > 32):
            raise ToolDomainError(f"vpl_light_steps must be 0 or in [2, 32] (got {vpl_steps})")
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
            playtest_scenario = str(self._resolve_safe_path(ps_raw, must_exist=True)) if _looks_path_like(ps_raw) else ps_raw

        if "out_dir" in args:
            out_dir = self._resolve_safe_path(args["out_dir"], for_write=True)
            out_dir.mkdir(parents=True, exist_ok=True)
        else:
            out_dir = self._new_work_dir("scene_critic")

        from scripts.headless_scene_critic import run_scene_critic

        try:
            report = run_scene_critic(
                out_dir,
                map_name=map_name,
                vfx_preset=vfx_preset,
                playtest_scenario=playtest_scenario,
                mode=mode,
                water_enhanced=bool(args.get("water_enhanced", False)),
                foliage_wind=bool(args.get("foliage_wind", False)),
                rotor_demo=bool(args.get("rotor_demo", False)),
                searchlights_enabled=bool(args.get("searchlights_enabled", False)),
                vpl_light_steps=vpl_steps,
                sonic_wave=bool(args.get("sonic_wave", False)),
                laser_beam=bool(args.get("laser_beam", False)),
                burrow_demo=bool(args.get("burrow_demo", False)),
                jumpjet_demo=bool(args.get("jumpjet_demo", False)),
                presenter_mode=presenter_mode,
                check_liveness=bool(args.get("check_liveness", False)),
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
            next_actions=["craft_export_bundle(format='terrain_2d', ...)"],
            related_resources=["voxelstack://catalog/tactical_2d", "voxelstack://catalog/gates"],
        )

    def _tool_sim_run_probe(self, args: dict[str, Any]) -> dict[str, Any]:
        raw_factions = args.get("factions", "vanguard,synapse")
        factions = [tok.strip().lower() for tok in raw_factions.split(",") if tok.strip()]
        if len(factions) < 2 or len(factions) > 3:
            raise ToolDomainError(f"'factions' must contain 2..3 entries (got {len(factions)})")
        bad_factions = [f for f in factions if f not in _ALLOWED_SIM_FACTIONS]
        if bad_factions:
            raise ToolDomainError(
                f"Unsupported faction(s): {bad_factions}",
                valid_values=sorted(_ALLOWED_SIM_FACTIONS),
            )

        raw_map = str(args.get("map") or "skirmish_valley.vsmap.json").strip()
        if not raw_map or "\x00" in raw_map or "\\" in raw_map:
            raise ToolDomainError("Invalid 'map' parameter")
        res_prefix = "res://rts_template/maps/"
        map_name = raw_map[len(res_prefix) :] if raw_map.startswith(res_prefix) else raw_map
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
        if "forensics_out" in args:
            f_dst = self._resolve_safe_path(args["forensics_out"], for_write=True)
            f_win = int(args.get("forensics_window", 128))
            if f_win < 4 or f_win > 2048:
                raise ToolDomainError(f"'forensics_window' must be in [4, 2048] (got {f_win})")
            cmd.extend(["--forensics-out", str(f_dst), "--forensics-window", str(f_win)])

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
        next_acts = (
            [f"sim_diff_forensics(trace_a_path='{payload['forensics_trace_path']}', trace_b_path=...)"]
            if payload.get("forensics_trace_path")
            else ["sim_run_probe(forensics_out=...)"]
        )
        return self._make_tool_result(
            payload,
            next_actions=next_acts,
            related_resources=["voxelstack://schemas/vssyncforensics1"],
        )

    def _tool_sim_diff_forensics(self, args: dict[str, Any]) -> dict[str, Any]:
        from scripts import lockstep_forensics as lf

        has_ap = "trace_a_path" in args
        has_aj = "trace_a_json" in args
        has_bp = "trace_b_path" in args
        has_bj = "trace_b_json" in args
        if has_ap == has_aj or has_bp == has_bj:
            raise ToolDomainError(
                "Specify exactly one of trace_a_path/trace_a_json AND one of trace_b_path/trace_b_json",
                fix_resource="voxelstack://schemas/vssyncforensics1",
            )

        if has_ap:
            pa = self._resolve_safe_path(args["trace_a_path"], must_exist=True)
            trace_a = _parse_inline_spec(pa.read_text(encoding="utf-8"), label=pa.name)
        else:
            trace_a = _parse_inline_spec(args["trace_a_json"], label="trace_a_json")

        if has_bp:
            pb = self._resolve_safe_path(args["trace_b_path"], must_exist=True)
            trace_b = _parse_inline_spec(pb.read_text(encoding="utf-8"), label=pb.name)
        else:
            trace_b = _parse_inline_spec(args["trace_b_json"], label="trace_b_json")

        diff_res = lf.diff_traces(trace_a, trace_b)
        return self._make_tool_result(
            {"ok": True, **diff_res},
            next_actions=["resources/read(voxelstack://cookbook/lockstep_desync_triage)"],
            related_resources=["voxelstack://schemas/vssyncforensics1"],
        )

    # --- MCP Resources & Prompts dispatch helpers ---

    def _read_resource_uri(self, uri: str) -> dict[str, Any]:
        from engine import capabilities as cap

        if not isinstance(uri, str) or not uri.startswith("voxelstack://"):
            raise ValueError(f"Unsupported resource URI: {uri!r}")
        rel = uri[len("voxelstack://") :]
        if not rel or ".." in rel or "\\" in rel or "\x00" in rel:
            raise ValueError(f"Invalid resource URI: {uri!r}")
        parts = rel.split("/")
        if len(parts) != 2 or not parts[0] or not parts[1]:
            raise ValueError(f"Unknown resource URI: {uri!r}")
        ns, key = parts[0], parts[1]

        if ns == "capabilities":
            if key == "index":
                data = cap.query_capabilities(domain="all", detail="index")
            elif key == "invariants":
                data = cap.get_invariants()
            elif key == "composability":
                data = cap.get_composability_matrix()
            else:
                data = cap.query_capabilities(domain=key, detail="contract")
            return {"contents": [{"uri": uri, "mimeType": "application/json", "text": json.dumps(data, indent=2, ensure_ascii=False)}]}

        if ns == "catalog":
            data = cap.get_catalog(key)
            return {"contents": [{"uri": uri, "mimeType": "application/json", "text": json.dumps(data, indent=2, ensure_ascii=False)}]}

        if ns == "schemas":
            data = cap.get_schema_spec(key)
            return {"contents": [{"uri": uri, "mimeType": "application/json", "text": json.dumps(data, indent=2, ensure_ascii=False)}]}

        if ns == "cookbook":
            data = cap.get_cookbook_recipe(key)
            return {"contents": [{"uri": uri, "mimeType": "application/json", "text": json.dumps(data, indent=2, ensure_ascii=False)}]}

        if ns == "skills":
            if not _SAFE_SKILL_NAME_RE.fullmatch(key):
                raise ValueError(f"Invalid skill name in URI: {key!r}")
            skill_md = (REPO_ROOT / "skills" / key / "SKILL.md").resolve(strict=False)
            skills_root = (REPO_ROOT / "skills").resolve(strict=False)
            if not skill_md.is_relative_to(skills_root) or not skill_md.is_file():
                raise ValueError(f"Skill not found: {key!r}")
            return {"contents": [{"uri": uri, "mimeType": "text/markdown", "text": skill_md.read_text(encoding="utf-8")}]}

        raise ValueError(f"Unknown resource namespace '{ns}' in URI: {uri!r}")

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
                    "capabilities": {
                        "tools": {},
                        "resources": {"subscribe": False, "listChanged": False},
                        "prompts": {"listChanged": False},
                    },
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

        if method == "resources/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"resources": STATIC_RESOURCES}}

        if method == "resources/templates/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"resourceTemplates": RESOURCE_TEMPLATES}}

        if method == "resources/read":
            if not isinstance(params, dict) or not isinstance(params.get("uri"), str):
                return _error_response(req_id, -32602, "Invalid params: 'resources/read' requires string 'uri'")
            try:
                res = self._read_resource_uri(params["uri"])
            except ValueError as exc:
                return _error_response(req_id, -32602, str(exc))
            return {"jsonrpc": "2.0", "id": req_id, "result": res}

        if method == "prompts/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"prompts": PROMPT_DEFINITIONS}}

        if method == "prompts/get":
            if not isinstance(params, dict) or not isinstance(params.get("name"), str):
                return _error_response(req_id, -32602, "Invalid params: 'prompts/get' requires string 'name'")
            pname = params["name"]
            if pname not in PROMPT_MAP:
                return _error_response(req_id, -32602, f"Unknown prompt: {pname!r}")
            pargs = params.get("arguments") or {}
            if not isinstance(pargs, dict):
                return _error_response(req_id, -32602, "Invalid params: 'arguments' must be an object")
            try:
                res = _render_prompt_messages(pname, pargs)
            except ValueError as exc:
                return _error_response(req_id, -32602, str(exc))
            return {"jsonrpc": "2.0", "id": req_id, "result": res}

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
                err_payload: dict[str, Any] = {"ok": False, "error": str(exc)}
                if exc.valid_values is not None:
                    err_payload["valid_values"] = exc.valid_values
                if exc.fix_resource is not None:
                    err_payload["fix_resource"] = exc.fix_resource
                tool_res = self._make_tool_result(err_payload, is_error=True)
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
