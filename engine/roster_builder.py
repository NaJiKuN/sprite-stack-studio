"""VoxelStack Studio v1.5.2 — Batch Faction Roster Pipeline & Exact 1:1 Dual-Atlas LRU Budget Calculator.

Pure Python stdlib + NumPy + Pillow (zero ML/heavy runtime dependencies).

Exports:
- `validate_vsvox_file(path, role="any") -> dict`: Shared objective asset validator (reused by `cli.py validate-asset`).
- `compute_part_atlas_budget(...)` / `compute_roster_atlas_budget(...)`: Exact 1:1 mirror of
  `VoxelWorldBatch3D.gd` (`compute_impostor_bounds`, `compute_sun_shadow_bounds`, `resolve_facing_count`,
  `IHES`, `|rs`, `OPRT-8 = 0 SB`, `cast_shadow_parts`, `destructible_concurrent_clones`), `VoxelAtlasLRU.gd`
  (`SLAB_TIERS`, `GUTTER_PX = 1`, `64 SB` impostor / `16 SB` shadow `max_pages = 1`), and `VsvoxLoader.gd`
  (per-clip `shadow_stride` sum & `ANIM` `frame_bounds` presence guard).
- `build_faction_roster(manifest_path, out_dir=None, force=False) -> dict`: Multi-source incremental
  `vsroster/1` compiler with `SHA-256` `.vsroster_cache.json`, Oklab rival separation (`dE >= 0.18`),
  team-mask coverage (`>= 1%`), footprint audit, and `roster_report.json`.
"""

from __future__ import annotations

import copy
import hashlib
import json
import math
import re
import shutil
import time
from pathlib import Path
from typing import Any

import numpy as np

from engine import csg_voxel as engine_csg
from engine import exporter as engine_exporter
from engine import palette as engine_palette
from engine import pipeline as engine_pipeline
from engine import ply_dsl as engine_ply
from engine import presets as engine_presets
from engine import slice_importer as engine_slices
from engine import vsvox as engine_vsvox

ROSTER_SCHEMA = "vsroster/1"
CACHE_FILENAME = ".vsroster_cache.json"
REPORT_FILENAME = "roster_report.json"

# Exact mirror of VoxelAtlasLRU.gd & VoxelWorldBatch3D.gd:100-101
SUPER_BLOCK_SIZE = 512
GUTTER_PX = 1
SLAB_TIERS: tuple[int, ...] = (32, 64, 96, 128, 192, 256)
TIER_CELL_CAPS: dict[int, int] = {t: (SUPER_BLOCK_SIZE // t) ** 2 for t in SLAB_TIERS}
MAX_IMPOSTOR_SUPER_BLOCKS = 64  # 4 pages * 16 SB/page
MAX_SHADOW_SUPER_BLOCKS = 16    # 1 page  * 16 SB/page (max_pages = 1!)
MAX_ATLAS_CELL_INNER_PX = 254   # 256 - 2 * GUTTER_PX

VALID_BUDGET_MODES: tuple[str, ...] = ("auto", "all_facings", "match_partitioned")
MATCH_MANIFESTS_DIRNAME = "match_manifests"
MATCH_MANIFEST_SCHEMA = "vsmatchmanifest/1"
MAX_VRAM_BYTES_1V1 = 64 * 1024 * 1024      # 64 MB cap for 1v1 matchups
MAX_VRAM_BYTES_3FFA = 96 * 1024 * 1024     # 96 MB cap for 3-FFA matchups
IMPOSTOR_BYTES_PER_SB = SUPER_BLOCK_SIZE * SUPER_BLOCK_SIZE * 8  # 2x RGBA8_UNORM (Tex0 + Tex1)
SHADOW_BYTES_PER_SB = SUPER_BLOCK_SIZE * SUPER_BLOCK_SIZE * 1    # R8_UNORM

MIN_RIVAL_OKLAB_DE = 0.18
MIN_TEAM_MASK_RATIO = 0.01

_SAFE_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def _validate_safe_id(value: str, label: str = "asset_id") -> str:
    s = str(value or "").strip()
    if (
        not s
        or "\x00" in s
        or "/" in s
        or "\\" in s
        or ".." in s
        or ":" in s
        or not _SAFE_ID_RE.fullmatch(s)
    ):
        raise ValueError(
            f"Unsafe {label} {value!r}: must match ^[A-Za-z0-9][A-Za-z0-9._-]{{0,127}}$ without '..' or path separators."
        )
    return s


def _safe_child_path(base_dir: Path, filename: str, label: str = "path") -> Path:
    base_resolved = base_dir.resolve()
    candidate = (base_resolved / filename).resolve()
    if not candidate.is_relative_to(base_resolved):
        raise ValueError(f"Refusing {label} outside base directory: {filename!r}")
    return candidate

REPAIR_HINTS: dict[str, str] = engine_ply.REPAIR_HINTS
get_repair_hint = engine_ply.get_repair_hint
attach_repair_hints = engine_ply.attach_repair_hints


def _diag(
    code: str,
    severity: str,
    message: str,
    part_id: str = "",
    **extra: Any,
) -> dict[str, Any]:
    """Build a structured diagnostic dict for automated QA and LLM closed loops."""
    hint = str(extra.pop("repair_hint", "") or get_repair_hint(code))
    d: dict[str, Any] = {
        "code": str(code),
        "severity": str(severity),
        "part_id": str(part_id),
        "message": str(message),
        "repair_hint": hint,
    }
    if extra:
        d.update(extra)
    return d


def _estimate_decoded_gpu_bytes(dec: dict[str, Any]) -> int:
    """Estimate exact GPU resident bytes for a decoded `.vsvox` (`grid_3d` + `skin_tex0/1`)."""
    total = 0
    for pt in dec.get("parts") or []:
        gsz = pt.get("grid_size") or [0, 0, 0]
        w, d, z = int(gsz[0]), int(gsz[1]), int(gsz[2])
        fc = max(1, int(pt.get("frame_count", 1)))
        gm = int(pt.get("grid_mode", 0))
        bpp = 4 if gm == 1 else 2  # RGBA8 vs RG8
        sc = int(pt.get("total_skin_count", pt.get("skin_count", 0)))
        total += w * d * (z * fc) * bpp + sc * 8  # skin_tex0 (RGBA8) + skin_tex1 (RGBA8)
    return int(total)


def _resolve_budget_mode(budget_mode: str, manifest: dict[str, Any], units: list[dict[str, Any]], factions: list[dict[str, Any]]) -> str:
    mode = str(budget_mode or "auto").strip().lower()
    if mode == "auto":
        mode = str(manifest.get("budget_mode", "auto")).strip().lower()
    if mode not in VALID_BUDGET_MODES:
        raise ValueError(f"Unsupported budget_mode '{mode}'. Expected one of {VALID_BUDGET_MODES}.")
    if mode == "auto":
        if len(units) > 24 or (len(factions) >= 3 and len(units) > 16):
            return "match_partitioned"
        return "all_facings"
    return mode


def select_slab_tier(cell_w: float, cell_h: float) -> int:
    """Exact mirror of `VoxelAtlasLRU.select_slab_tier(cell_w, cell_h)`."""
    need = int(math.ceil(max(float(cell_w), float(cell_h)))) + 2 * GUTTER_PX
    for tier in SLAB_TIERS:
        if need <= tier:
            return tier
    return 256


def resolve_facing_count(
    radius_px: float,
    is_static: bool = False,
    adaptive: bool = False,
    is_animated: bool = False,
) -> int:
    """Exact mirror of `VoxelAtlasLRU.resolve_facing_count()`."""
    if is_static:
        return 384
    if is_animated:
        if radius_px <= 18.0:
            return 16
        if radius_px <= 28.0:
            return 24
        return 32
    if not adaptive:
        return 48
    if radius_px <= 18.0:
        return 32
    if radius_px <= 36.0:
        return 48
    return 64


def resolve_shadow_facing_count(gsz: tuple[int, int, int], p_fc: int, is_static: bool) -> int:
    """Exact mirror of `VoxelWorldBatch3D.gd:2154`."""
    if is_static:
        return 96
    if p_fc > 1:
        return 32 if (max(int(gsz[0]), int(gsz[1])) > 20 or p_fc <= 8) else 16
    return 48


def is_part_z_rotor(p: dict[str, Any]) -> bool:
    """Exact mirror of `VoxelWorldBatch3D.is_part_z_rotor(p)`."""
    mot = p.get("motion") or {}
    return str(mot.get("mode", "")) == "spin" and str(mot.get("axis", "z")) == "z"


def compute_part_rotor_sweep_radius(p: dict[str, Any]) -> float:
    """Exact mirror of `VoxelWorldBatch3D.compute_part_rotor_sweep_radius(p)`."""
    gsz = p["grid_size"]
    piv = p["pivot_xyz"]
    return max(
        max(abs(-float(piv[0])), abs(float(gsz[0]) - float(piv[0]))),
        max(abs(-float(piv[1])), abs(float(gsz[1]) - float(piv[1]))),
    )


def _decoded_has_anim_tlv(dec: dict[str, Any]) -> bool:
    """True iff `VsvoxLoader.gd` populates per-part `frame_bounds` from an `ANIM` TLV chunk."""
    if not bool(dec.get("has_ext_chunks", False)):
        return False
    if dec.get("clips") or dec.get("socket_deltas") or dec.get("attach_deltas"):
        return True
    return any(int(p.get("frame_count", 1)) > 1 for p in (dec.get("parts") or []))


def _part_frame_bounds(p: dict[str, Any], frame_idx: int, has_anim_tlv: bool) -> tuple[int, int, int, int, int, int]:
    """Exact mirror of `VsvoxLoader.gd` + `VoxelWorldBatch3D.gd:619-622`:
    uses tight `ANIM` `frame_bounds[f]` ONLY when an `ANIM` TLV chunk is present,
    otherwise falls back to full `[0, 0, 0, W, D, Z]`!"""
    gsz = p["grid_size"]
    if has_anim_tlv:
        fbounds = p.get("frame_bounds") or []
        if 0 <= frame_idx < len(fbounds):
            fb = fbounds[frame_idx]
            return (int(fb[0]), int(fb[1]), int(fb[2]), int(fb[3]), int(fb[4]), int(fb[5]))
    return (0, 0, 0, int(gsz[0]), int(gsz[1]), int(gsz[2]))


def compute_part_frame_c_loc(
    p: dict[str, Any],
    can_dz: float,
    frame_idx: int = 0,
    use_rotor_sweep: bool = False,
    is_elastic: bool = False,
    has_anim_tlv: bool = False,
) -> tuple[float, float, float]:
    """Exact mirror of `VoxelWorldBatch3D.compute_part_frame_c_loc()`."""
    if use_rotor_sweep:
        return (0.0, 0.0, 0.0)
    fb = _part_frame_bounds(p, frame_idx, has_anim_tlv)
    piv = p["pivot_xyz"]
    if is_elastic:
        h_phys = float(fb[5] - fb[2]) * float(can_dz)
        return (0.0, 0.0, float(math.floor(0.5 * h_phys)))
    cx = 0.5 * float(fb[0] + fb[3])
    cy = 0.5 * float(fb[1] + fb[4])
    cz = 0.5 * float(fb[2] + fb[5]) * float(can_dz)
    return (
        float(math.floor(cx - float(piv[0]))),
        float(math.floor(cy - float(piv[1]))),
        float(math.floor(cz - float(piv[2]) * float(can_dz))),
    )


def compute_impostor_bounds(
    p: dict[str, Any],
    can_dz: float,
    rel_yaw_rad: float,
    elev_rad: float,
    use_rotor_sweep: bool = False,
    frame_idx: int = 0,
    is_elastic: bool = False,
    has_anim_tlv: bool = False,
) -> dict[str, Any]:
    """Exact mirror of `VoxelWorldBatch3D.compute_impostor_bounds()` (NO `scale` multiplier!)."""
    gsz = p["grid_size"]
    piv = p["pivot_xyz"]
    sin_e = math.sin(elev_rad)
    cos_e = math.cos(elev_rad)
    if use_rotor_sweep:
        zs_r = (-float(piv[2]) * can_dz, (float(gsz[2]) - float(piv[2])) * can_dz)
        r_sweep = compute_part_rotor_sweep_radius(p)
        z_ext = max(abs(zs_r[0]), abs(zs_r[1]))
        half_x_r = math.ceil(r_sweep) + 2.0
        half_y_r = math.ceil(r_sweep * sin_e + z_ext * cos_e) + 2.0
        return {
            "cell_w": max(4, int(half_x_r * 2.0)),
            "cell_h": max(4, int(half_y_r * 2.0)),
            "c_loc": (0.0, 0.0, 0.0),
        }

    fb = _part_frame_bounds(p, frame_idx, has_anim_tlv)
    c_loc = compute_part_frame_c_loc(p, can_dz, frame_idx, False, is_elastic, has_anim_tlv)
    cy = math.cos(rel_yaw_rad)
    sy = math.sin(rel_yaw_rad)
    xs = (float(fb[0]) - float(piv[0]) - c_loc[0], float(fb[3]) - float(piv[0]) - c_loc[0])
    ys = (float(fb[1]) - float(piv[1]) - c_loc[1], float(fb[4]) - float(piv[1]) - c_loc[1])
    zs = (
        (float(fb[2]) - float(piv[2])) * can_dz - c_loc[2],
        (float(fb[5]) - float(piv[2])) * can_dz - c_loc[2],
    )
    min_x = 1e9
    max_x = -1e9
    min_y = 1e9
    max_y = -1e9
    for lx in xs:
        for ly in ys:
            rx = cy * lx - sy * ly
            ry = sy * lx + cy * ly
            for lz in zs:
                sx = rx
                sy_p = -ry * sin_e + lz * cos_e
                if sx < min_x:
                    min_x = sx
                if sx > max_x:
                    max_x = sx
                if sy_p < min_y:
                    min_y = sy_p
                if sy_p > max_y:
                    max_y = sy_p
    half_x = math.ceil(max(abs(min_x), abs(max_x))) + 2.0
    half_y = math.ceil(max(abs(min_y), abs(max_y))) + 2.0
    return {
        "cell_w": max(4, int(half_x * 2.0)),
        "cell_h": max(4, int(half_y * 2.0)),
        "c_loc": c_loc,
    }


def compute_sun_shadow_bounds(
    p: dict[str, Any],
    can_dz: float,
    sun_rel_yaw_rad: float,
    sun_elev_rad: float,
    frame_idx: int = 0,
    has_anim_tlv: bool = False,
) -> dict[str, Any]:
    """Exact mirror of `VoxelWorldBatch3D.compute_sun_shadow_bounds()` (NO `scale` multiplier!)."""
    piv = p["pivot_xyz"]
    fb = _part_frame_bounds(p, frame_idx, has_anim_tlv)
    el = max(math.radians(28.0), min(math.radians(85.0), float(sun_elev_rad)))
    cot_el = math.cos(el) / math.sin(el)
    cy = math.cos(sun_rel_yaw_rad)
    sy = math.sin(sun_rel_yaw_rad)
    xs = (float(fb[0]) - float(piv[0]), float(fb[3]) - float(piv[0]))
    ys = (float(fb[1]) - float(piv[1]), float(fb[4]) - float(piv[1]))
    zs = ((float(fb[2]) - float(piv[2])) * can_dz, (float(fb[5]) - float(piv[2])) * can_dz)
    min_u = 1e9
    max_u = -1e9
    min_v = 1e9
    max_v = -1e9
    for lx in xs:
        for ly in ys:
            rx = cy * lx - sy * ly
            ry = sy * lx + cy * ly
            for lz in zs:
                u = rx - lz * cot_el
                if u < min_u:
                    min_u = u
                if u > max_u:
                    max_u = u
                if ry < min_v:
                    min_v = ry
                if ry > max_v:
                    max_v = ry
    min_u -= 2.0
    max_u += 2.0
    min_v -= 2.0
    max_v += 2.0
    return {
        "cell_w": max(4, int(math.ceil(max_u - min_u))),
        "cell_h": max(4, int(math.ceil(max_v - min_v))),
    }


def compute_min_safe_sun_el_deg(
    p: dict[str, Any],
    can_dz: float,
    frame_idx: int = 0,
    has_anim_tlv: bool = False,
) -> float | None:
    """Analytical minimum `sun_el_deg` so worst-case `max(cell_w, cell_h) <= 254 px` (returns `None` if XY > 250 px)."""
    fb = _part_frame_bounds(p, frame_idx, has_anim_tlv)
    span_x = float(fb[3] - fb[0])
    span_y = float(fb[4] - fb[1])
    span_z = float(fb[5] - fb[2]) * float(can_dz)
    span_xy_diag = math.hypot(span_x, span_y)
    # Need ceil(span_xy_diag + span_z * cot(el) + 4) <= 254 -> span_xy_diag + span_z * cot(el) <= 250.0
    rem = float(MAX_ATLAS_CELL_INNER_PX - 4) - span_xy_diag
    if rem <= 0.0:
        return None
    if span_z <= 1e-6:
        return 28.0
    el_deg = math.degrees(math.atan2(span_z, rem))
    return round(max(28.0, el_deg), 2)


def validate_vsvox_file(path: str | Path, role: str = "any") -> dict[str, Any]:
    """Automated objective QA gate for a `.vsvox` asset (shared by `cli.py validate-asset` & `build-roster`)."""
    p = Path(path).expanduser().resolve()
    if not p.is_file():
        msg = f"File not found: {p}"
        return {
            "ok": False,
            "file": str(p),
            "role": str(role).lower(),
            "errors": [msg],
            "warnings": [],
            "diagnostics": [_diag("FILE_NOT_FOUND", "error", msg)],
        }

    t0 = time.perf_counter()
    raw = p.read_bytes()
    dec = engine_vsvox.decode_vsvox(raw, build_gpu_grids=True)
    decode_ms = (time.perf_counter() - t0) * 1000.0

    errors: list[str] = []
    warnings: list[str] = []
    diagnostics: list[dict[str, Any]] = []

    def _add_err(code: str, msg: str, part_id: str = "", **extra: Any) -> None:
        errors.append(msg)
        diagnostics.append(_diag(code, "error", msg, part_id=part_id, **extra))

    def _add_warn(code: str, msg: str, part_id: str = "", **extra: Any) -> None:
        warnings.append(msg)
        diagnostics.append(_diag(code, "warning", msg, part_id=part_id, **extra))

    role_l = str(role or "any").lower()
    parts = dec.get("parts") or []
    part_ids = [str(pt.get("id", pt.get("part_id", ""))) for pt in parts]
    part_id_set = set(part_ids)
    sockets = dec.get("sockets") or []

    if not parts:
        _add_err("NO_PARTS", "Asset contains 0 parts.")

    total_skin = 0
    total_team_skin = 0
    max_dim = 0
    floating_total = 0
    has_rgba8 = False
    caster_layers: set[int] = set()
    material_ids_used: set[int] = set()
    parts_report: list[dict[str, Any]] = []
    max_frames = 1

    mat_lut = dec.get("material_lut")
    if mat_lut is not None:
        mat_lut_arr = np.asarray(mat_lut, dtype=np.float32)
        if mat_lut_arr.shape != (16, 4) or not np.isfinite(mat_lut_arr).all():
            _add_err("INVALID_MATERIAL_LUT", f"Invalid material_lut shape/values: {mat_lut_arr.shape}.")

    for pt in parts:
        pid = str(pt.get("id", pt.get("part_id", "")))
        occ = np.asarray(pt["occ"], dtype=bool)
        Z, D, W = occ.shape
        fc = int(pt.get("frame_count", 1))
        max_frames = max(max_frames, fc)
        max_dim = max(max_dim, W, D, Z)
        if W < 1 or D < 1 or Z < 1 or max(W, D, Z) > 256:
            _add_err("PART_DIMS_OUT_OF_RANGE", f"Part '{pid}' slab dimensions {[W, D, Z]} out of [1..256] bounds.", part_id=pid, dims=[W, D, Z])
        if Z * fc > int(engine_vsvox.MAX_STACKED_Z):
            _add_err(
                "PART_STACKED_Z_OVERFLOW",
                f"Part '{pid}' stacked height Z*frames={Z * fc} exceeds MAX_STACKED_Z={engine_vsvox.MAX_STACKED_Z}.",
                part_id=pid,
                value=Z * fc,
                limit=int(engine_vsvox.MAX_STACKED_Z),
            )
        if not occ.any():
            _add_err("PART_EMPTY_OCC", f"Part '{pid}' frame 0 occupancy is empty.", part_id=pid)

        sc = int(pt.get("total_skin_count", pt.get("skin_count", 0)))
        total_skin += sc
        if sc > 58000:
            _add_err("PART_SKIN_BUDGET", f"Part '{pid}' skin_count={sc} exceeds 58,000 RG8 budget.", part_id=pid, value=sc, limit=58000)
        gm = int(pt.get("grid_mode", 0))
        if gm == 1:
            has_rgba8 = True
        cl = int(pt.get("caster_layer_default", 0))
        caster_layers.add(cl)

        s1 = np.asarray(
            pt.get("skin_tex1_stacked_rgba", pt.get("skin_tex1_rgba", np.zeros((0, 4), dtype=np.uint8))),
            dtype=np.uint8,
        )
        if s1.size > 0:
            mids = (s1[:, 3] >> 4).astype(np.int32)
            if bool(((mids < 0) | (mids > 15)).any()):
                _add_err("INVALID_MATERIAL_ID", f"Part '{pid}' contains out-of-range material_id outside 0..15.", part_id=pid)
            material_ids_used.update(int(m) for m in np.unique(mids))
            # Exact channel layout from engine/vsvox.py:191: skin_tex1[:, 2] = (tm4 << 4) | em4
            tm4 = (s1[:, 2] >> 4).astype(np.uint8)
            total_team_skin += int(np.count_nonzero(tm4 > 0))

        flt = 0
        if occ.any():
            _, n_cc = engine_csg.label_connected_components_3d(occ, connectivity=26)
            if n_cc > 1:
                flt += n_cc - 1
                _add_warn(
                    "FLOATING_COMPONENT",
                    f"Part '{pid}' has {n_cc - 1} disconnected 26-connected component(s) on frame 0.",
                    part_id=pid,
                    frame_idx=0,
                    disconnected_count=n_cc - 1,
                )
        for fi_e, ef in enumerate(pt.get("extra_frames") or [], start=1):
            ef_occ = np.asarray(ef.get("occ"), dtype=bool)
            if ef_occ.any():
                _, n_cc_e = engine_csg.label_connected_components_3d(ef_occ, connectivity=26)
                if n_cc_e > 1:
                    flt += n_cc_e - 1
                    _add_warn(
                        "FLOATING_COMPONENT",
                        f"Part '{pid}' has {n_cc_e - 1} disconnected 26-connected component(s) on frame {fi_e}.",
                        part_id=pid,
                        frame_idx=fi_e,
                        disconnected_count=n_cc_e - 1,
                    )
        floating_total += flt
        parts_report.append(
            {
                "id": pid,
                "dims": [W, D, Z],
                "frames": fc,
                "skin_count": sc,
                "grid_mode": "RGBA8" if gm == 1 else "RG8",
                "caster_layer": cl,
                "floating_components": flt,
            }
        )

    seen_sock_ids: set[str] = set()
    valid_kinds = {"muzzle", "exhaust", "light", "custom"}
    for si, s in enumerate(sockets):
        sid = str(s.get("id", "")).strip()
        spid = str(s.get("parent_id", "")).strip()
        if not sid:
            _add_err("SOCKET_MISSING_ID", f"Socket[{si}] is missing non-empty 'id'.", part_id=spid, socket_idx=si)
        elif sid in seen_sock_ids:
            _add_err("SOCKET_DUPLICATE_ID", f"Duplicate socket id '{sid}'.", part_id=spid, socket_id=sid)
        seen_sock_ids.add(sid)
        if not spid or spid not in part_id_set:
            _add_err(
                "SOCKET_BAD_PARENT",
                f"Socket '{sid or si}' references missing parent_id '{spid}' (valid: {part_ids}).",
                part_id=spid,
                socket_id=sid,
            )
        skind = str(s.get("kind", "custom")).lower()
        if skind not in valid_kinds:
            _add_err("SOCKET_INVALID_KIND", f"Socket '{sid or si}' has invalid kind '{skind}'.", part_id=spid, socket_id=sid)
        off_xy = s.get("local_offset_px", [0.0, 0.0])
        if not isinstance(off_xy, (list, tuple)) or len(off_xy) < 2 or not all(
            np.isfinite(float(v)) for v in (off_xy[0], off_xy[1], s.get("local_z_px", 0.0), s.get("yaw_deg", 0.0))
        ):
            _add_err(
                "SOCKET_INVALID_TRANSFORM",
                f"Socket '{sid or si}' has invalid/non-finite local offset or yaw.",
                part_id=spid,
                socket_id=sid,
            )

    for sd in dec.get("socket_deltas") or []:
        s_idx = int(sd.get("socket_idx", -1))
        f_idx = int(sd.get("frame_idx", -1))
        if s_idx < 0 or s_idx >= len(sockets):
            _add_err("SOCKET_DELTA_OOB", f"socket_delta references out-of-range socket_idx={s_idx}.", socket_idx=s_idx)
        if f_idx < 0 or f_idx >= max_frames:
            _add_err(
                "SOCKET_DELTA_FRAME_OOB",
                f"socket_delta references out-of-range frame_idx={f_idx} (max_frames={max_frames}).",
                frame_idx=f_idx,
                limit=max_frames,
            )

    if not bool(dec.get("has_precomputed_df", False)):
        _add_warn("MISSING_PRECOMPUTED_DF", "Asset was encoded without precomputed Chebyshev L-inf DF (re-encode with --precompute-df on).")

    # Structural rig checks (ply2d-derived): FLOATING_PIVOT, GROUND_Z_DETACHED, SIBLING_REST_OVERLAP
    for rd in engine_ply.audit_rig_geometry(
        parts,
        canonical_dz=float(dec.get("canonical_dz", 1.0)),
        role=role_l,
    ):
        extra_kw = {
            k: v for k, v in rd.items()
            if k not in ("code", "severity", "message", "part_id")
        }
        _add_warn(
            str(rd.get("code", "RIG_WARNING")),
            str(rd.get("message", "")),
            part_id=str(rd.get("part_id") or ""),
            **extra_kw,
        )

    if total_skin > 58000 and role_l != "building":
        _add_err("ASSET_SKIN_BUDGET", f"Asset total_skin={total_skin} exceeds 58,000 RG8 budget.", value=total_skin, limit=58000)

    if role_l == "infantry":
        if max_dim > 28:
            _add_err("INFANTRY_MAX_DIM", f"Infantry max_dim={max_dim} exceeds 28 vox (breaks 32 px Slab Tier 4x capacity!).", value=max_dim, limit=28)
        if total_skin > 8000:
            _add_warn("INFANTRY_HIGH_SKIN", f"Infantry total_skin={total_skin} is high for 32px slab infantry (<=8000 recommended).", value=total_skin, limit=8000)
    elif role_l == "vehicle":
        if max_dim > 64:
            _add_err("VEHICLE_MAX_DIM", f"Vehicle max_dim={max_dim} exceeds 64 vox budget.", value=max_dim, limit=64)
        if total_skin > 24000:
            _add_warn("VEHICLE_HIGH_SKIN", f"Vehicle total_skin={total_skin} exceeds 24,000 recommended budget.", value=total_skin, limit=24000)
    elif role_l == "aircraft":
        if 1 not in caster_layers:
            _add_err("AIRCRAFT_MISSING_LAYER1", "Aircraft role requires at least one part with caster_layer_default == 1.")
        if not bool(dec.get("has_true_underside", False)):
            _add_warn("AIRCRAFT_NO_UNDERSIDE", "Aircraft lacks has_true_underside=True (won't reflect in 8/9 water reflections!).")
    elif role_l == "building":
        if total_skin > 58000:
            _add_err("BUILDING_SKIN_BUDGET", f"Building total_skin={total_skin} exceeds RG8 58,000 skin budget (promotes to 2x VRAM RGBA8).", value=total_skin, limit=58000)
        if has_rgba8:
            _add_warn("BUILDING_RGBA8", "Building uses RGBA8 Grid3D instead of compact RG8.")

    team_ratio = float(total_team_skin) / float(max(1, total_skin))
    return {
        "ok": len(errors) == 0,
        "file": str(p),
        "role": role_l,
        "bytes": len(raw),
        "decode_ms": round(decode_ms, 2),
        "part_count": len(parts),
        "socket_count": len(sockets),
        "clip_ids": [str(c.get("id", "")) for c in (dec.get("clips") or [])],
        "max_dim": max_dim,
        "total_skin_count": total_skin,
        "team_mask_skin_count": total_team_skin,
        "team_mask_ratio": round(team_ratio, 5),
        "material_ids_used": sorted(material_ids_used),
        "has_true_underside": bool(dec.get("has_true_underside", False)),
        "has_precomputed_df": bool(dec.get("has_precomputed_df", False)),
        "floating_components": floating_total,
        "parts": parts_report,
        "errors": errors,
        "warnings": warnings,
        "diagnostics": diagnostics,
    }


def _resolve_part_clip_frame_sets(
    p_fc: int,
    clips: list[dict[str, Any]],
    active_clips: list[str] | None = None,
) -> tuple[list[int], list[int], list[int], list[int]]:
    """Return `(imp_combat_frames, imp_total_frames, shd_combat_frames, shd_total_frames)` matching `VsvoxLoader.resolve_clip_frame`."""
    if p_fc <= 1:
        return ([0], [0], [0], [0])
    if not clips:
        all_f = list(range(p_fc))
        return (all_f, all_f, all_f, all_f)

    active_set = {str(c).lower() for c in active_clips} if active_clips else None
    imp_combat: set[int] = set()
    imp_total: set[int] = set()
    shd_combat: set[int] = set()
    shd_total: set[int] = set()

    for c in clips:
        cid = str(c.get("id", "")).lower()
        start = max(0, int(c.get("start", 0)))
        cnt = max(1, int(c.get("count", 1)))
        stride = max(1, int(c.get("shadow_stride", 1)))
        is_combat = (cid in active_set) if active_set is not None else (cid != "die")
        for li in range(cnt):
            fi = (start + li) % p_fc
            sfi = (start + (li // stride) * stride) % p_fc
            imp_total.add(fi)
            shd_total.add(sfi)
            if is_combat:
                imp_combat.add(fi)
                shd_combat.add(sfi)

    if not imp_combat:
        imp_combat = set(imp_total)
        shd_combat = set(shd_total)
    return (sorted(imp_combat), sorted(imp_total), sorted(shd_combat), sorted(shd_total))


def compute_asset_atlas_budget(
    dec: dict[str, Any],
    unit_cfg: dict[str, Any] | None = None,
    elev_deg: float = 42.8,
    sun_el_deg: float = 56.5,
) -> dict[str, Any]:
    """Compute exact 1:1 Impostor & Shadow LRU working-set cells, tiers, and `<= 254 px` guards for one decoded `.vsvox`."""
    cfg = unit_cfg or {}
    parts = dec.get("parts") or []
    clips = dec.get("clips") or []
    can_dz = float(dec.get("canonical_dz", 1.0))
    has_anim_tlv = _decoded_has_anim_tlv(dec)

    sc = max(0.05, float(cfg.get("scale", 1.0)))
    role_l = str(cfg.get("role", "")).strip().lower()
    # Rotating turrets (`role == "turret"`) MUST use dynamic 48-facing budgeting to protect the 16 SB shadow atlas.
    is_static = bool(cfg.get("is_static_building", False)) and (role_l != "turret")
    is_elastic = bool(cfg.get("is_elastic_prop", False) or float(cfg.get("elastic_flex", 0.0)) > 0.0)
    ent_cast_shadow = bool(cfg.get("cast_shadow", True))
    cast_shadow_parts = cfg.get("cast_shadow_parts") or {}
    part_rotor_blur_map = cfg.get("part_rotor_blur") or {}
    default_rotor_blur = float(cfg.get("rotor_blur", 0.0))
    active_clips = cfg.get("active_clips")
    clones = max(0, int(cfg.get("destructible_concurrent_clones", 0)))
    asset_copies = 1 + clones  # 1 intact + N concurrent carved clone asset_ids!
    fixed_orientations = max(1, int(cfg.get("static_orientations", 4)))

    elev_rad = math.radians(float(elev_deg))
    sun_elev_rad = math.radians(float(sun_el_deg))
    # Sample dense yaw sweep (every 1.5° + exact 0/45/90°) to capture worst-case 45° diagonal jump
    sample_angles = [math.radians(a * 1.5) for a in range(61)]
    if math.radians(45.0) not in sample_angles:
        sample_angles.append(math.radians(45.0))

    imp_cells_steady: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    imp_cells_peak: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    shd_cells_steady: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    shd_cells_peak: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    parts_budget: list[dict[str, Any]] = []
    clipping_errors: list[str] = []

    for pt in parts:
        pid = str(pt.get("id", pt.get("part_id", "")))
        gsz = tuple(int(v) for v in pt["grid_size"])
        p_fc = max(1, int(pt.get("frame_count", 1)))
        is_z_rot = is_part_z_rotor(pt)
        r_blur = float(part_rotor_blur_map.get(pid, default_rotor_blur))
        use_r_sweep = (r_blur > 0.01) or is_z_rot
        adds_rs_double_key = (r_blur > 0.01) and (not is_z_rot)

        # Impostor facing count (exact VoxelWorldBatch3D.gd:2185 + VoxelAtlasLRU.gd:77-96)
        r_xy_sc = math.hypot(float(gsz[0]), float(gsz[1])) * 0.5 * sc
        imp_fac_peak = 16 if is_elastic else resolve_facing_count(r_xy_sc, is_static=is_static, adaptive=False, is_animated=(p_fc > 1))
        imp_fac_steady = min(fixed_orientations, imp_fac_peak) if (is_static and not is_elastic) else imp_fac_peak

        # Shadow facing count (exact VoxelWorldBatch3D.gd:2154)
        casts_shd = ent_cast_shadow and bool(cast_shadow_parts.get(pid, True))
        shd_fac_peak = resolve_shadow_facing_count(gsz, p_fc, is_static=is_static) if casts_shd else 0
        shd_fac_steady = min(fixed_orientations, shd_fac_peak) if (is_static and casts_shd) else shd_fac_peak

        imp_combat_f, imp_total_f, shd_combat_f, shd_total_f = _resolve_part_clip_frame_sets(p_fc, clips, active_clips)

        # Compute worst-case cell dimensions & slab tier across active frames and angles (unscaled — NO scale*cell_w!)
        def _worst_imp(frames_list: list[int], rotor_sw: bool) -> tuple[int, int, int]:
            mw, mh = 4, 4
            for fi in frames_list:
                for ang in sample_angles:
                    b = compute_impostor_bounds(pt, can_dz, ang, elev_rad, rotor_sw, fi, is_elastic, has_anim_tlv)
                    if b["cell_w"] > mw:
                        mw = b["cell_w"]
                    if b["cell_h"] > mh:
                        mh = b["cell_h"]
            return (mw, mh, select_slab_tier(mw, mh))

        imp_w, imp_h, imp_tier = _worst_imp(imp_total_f, use_r_sweep)
        if max(imp_w, imp_h) > MAX_ATLAS_CELL_INNER_PX:
            clipping_errors.append(
                f"Part '{pid}' impostor cell {imp_w}x{imp_h} px exceeds <= {MAX_ATLAS_CELL_INNER_PX} px atlas slab limit."
            )

        key_sets_imp = 2 if adds_rs_double_key else 1
        n_imp_steady = imp_fac_steady * len(imp_combat_f) * key_sets_imp * asset_copies
        n_imp_peak = imp_fac_peak * len(imp_total_f) * key_sets_imp * asset_copies
        imp_cells_steady[imp_tier] += n_imp_steady
        imp_cells_peak[imp_tier] += n_imp_peak

        shd_w, shd_h, shd_tier = 0, 0, 32
        min_safe_el: float | None = None
        n_shd_steady = 0
        n_shd_peak = 0
        if casts_shd:
            for fi in shd_total_f:
                el_req = compute_min_safe_sun_el_deg(pt, can_dz, fi, has_anim_tlv)
                if el_req is None:
                    min_safe_el = None
                elif min_safe_el is None and fi == shd_total_f[0]:
                    min_safe_el = el_req
                elif min_safe_el is not None:
                    min_safe_el = max(min_safe_el, el_req)
                for ang in sample_angles:
                    sb = compute_sun_shadow_bounds(pt, can_dz, ang, sun_elev_rad, fi, has_anim_tlv)
                    if sb["cell_w"] > shd_w:
                        shd_w = sb["cell_w"]
                    if sb["cell_h"] > shd_h:
                        shd_h = sb["cell_h"]
            shd_tier = select_slab_tier(shd_w, shd_h)
            if max(shd_w, shd_h) > MAX_ATLAS_CELL_INNER_PX:
                safe_hint = f"raise sun_el_deg >= {min_safe_el:.2f}°" if min_safe_el is not None else "reduce XY footprint <= 250 px"
                clipping_errors.append(
                    f"Part '{pid}' shadow cell {shd_w}x{shd_h} px at sun_el={sun_el_deg}° exceeds <= {MAX_ATLAS_CELL_INNER_PX} px ({safe_hint})."
                )
            n_shd_steady = shd_fac_steady * len(shd_combat_f) * asset_copies
            n_shd_peak = shd_fac_peak * len(shd_total_f) * asset_copies
            shd_cells_steady[shd_tier] += n_shd_steady
            shd_cells_peak[shd_tier] += n_shd_peak

        parts_budget.append(
            {
                "part_id": pid,
                "grid_size": list(gsz),
                "has_anim_frame_bounds": has_anim_tlv,
                "scale": sc,
                "is_static_building": is_static,
                "is_elastic_prop": is_elastic,
                "is_z_rotor": is_z_rot,
                "adds_rs_double_key": adds_rs_double_key,
                "casts_shadow": casts_shd,
                "asset_copies": asset_copies,
                "impostor": {
                    "cell_w": imp_w,
                    "cell_h": imp_h,
                    "tier": imp_tier,
                    "facings_steady": imp_fac_steady,
                    "facings_peak": imp_fac_peak,
                    "frames_combat": len(imp_combat_f),
                    "frames_total": len(imp_total_f),
                    "key_sets": key_sets_imp,
                    "cells_steady": n_imp_steady,
                    "cells_peak": n_imp_peak,
                    "oprt8_extra_sb": 0,
                },
                "shadow": {
                    "cell_w": shd_w,
                    "cell_h": shd_h,
                    "tier": shd_tier if casts_shd else 0,
                    "facings_steady": shd_fac_steady,
                    "facings_peak": shd_fac_peak,
                    "frames_combat": len(shd_combat_f) if casts_shd else 0,
                    "frames_total": len(shd_total_f) if casts_shd else 0,
                    "cells_steady": n_shd_steady,
                    "cells_peak": n_shd_peak,
                    "min_safe_sun_el_deg": min_safe_el,
                },
            }
        )

    return {
        "parts": parts_budget,
        "imp_cells_steady": imp_cells_steady,
        "imp_cells_peak": imp_cells_peak,
        "shd_cells_steady": shd_cells_steady,
        "shd_cells_peak": shd_cells_peak,
        "clipping_errors": clipping_errors,
        "oprt8_extra_sb": 0,
    }


def _pack_tier_super_blocks(tier_cells: dict[int, int]) -> tuple[int, dict[str, dict[str, int]]]:
    total_sb = 0
    breakdown: dict[str, dict[str, int]] = {}
    for t in SLAB_TIERS:
        cnt = int(tier_cells.get(t, 0))
        cap = TIER_CELL_CAPS[t]
        sb = int(math.ceil(cnt / float(cap))) if cnt > 0 else 0
        total_sb += sb
        if cnt > 0:
            breakdown[str(t)] = {"cells": cnt, "cap_per_sb": cap, "super_blocks": sb}
    return total_sb, breakdown


def _sha256_path(path: Path) -> str:
    h = hashlib.sha256()
    if path.is_file():
        h.update(path.read_bytes())
    elif path.is_dir():
        for child in sorted(p for p in path.rglob("*") if p.is_file()):
            rel = child.relative_to(path).as_posix().encode("utf-8")
            h.update(rel + b"\x00")
            h.update(child.read_bytes())
    return h.hexdigest()


def _parse_rgb_color(raw: Any) -> np.ndarray | None:
    if isinstance(raw, str):
        parsed = engine_palette.parse_hex_palette(raw, max_colors=1)
        if not parsed:
            return None
        hx = parsed[0]
        return np.asarray([[int(hx[1:3], 16), int(hx[3:5], 16), int(hx[5:7], 16)]], dtype=np.uint8)
    if isinstance(raw, (list, tuple)) and len(raw) >= 3:
        vals = [float(raw[i]) for i in range(3)]
        if max(vals) <= 1.0:
            vals = [v * 255.0 for v in vals]
        return np.asarray([[max(0, min(255, int(round(v)))) for v in vals]], dtype=np.uint8)
    return None


def _check_rival_oklab_separation(factions: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], list[str]]:
    if not isinstance(factions, list):
        return [], ["Roster manifest 'factions' must be a list of objects."]
    pairs: list[dict[str, Any]] = []
    errors: list[str] = []
    fac_oklab: list[tuple[str, np.ndarray]] = []
    for fac in factions:
        if not isinstance(fac, dict):
            errors.append("Roster faction entry must be a JSON object.")
            continue
        fid = str(fac.get("id", "faction"))
        rgb = _parse_rgb_color(fac.get("team_color"))
        if rgb is None:
            errors.append(f"Faction '{fid}' is missing valid 'team_color' hex/RGB.")
            continue
        lab = engine_palette.rgb_u8_to_oklab(rgb)[0]
        fac_oklab.append((fid, lab))

    for i in range(len(fac_oklab)):
        for j in range(i + 1, len(fac_oklab)):
            fi, li = fac_oklab[i]
            fj, lj = fac_oklab[j]
            de = float(np.linalg.norm(li - lj))
            ok = de >= MIN_RIVAL_OKLAB_DE
            pairs.append({"a": fi, "b": fj, "oklab_de": round(de, 4), "min_de": MIN_RIVAL_OKLAB_DE, "ok": ok})
            if not ok:
                errors.append(
                    f"Rival factions '{fi}' and '{fj}' Oklab separation dE={de:.4f} < {MIN_RIVAL_OKLAB_DE:.2f}."
                )
    return pairs, errors


def _compile_unit_source(
    unit: dict[str, Any],
    manifest_dir: Path,
    out_dir: Path,
    asset_id: str,
) -> tuple[Path, dict[str, Any]]:
    asset_id = _validate_safe_id(asset_id, "asset_id")
    src_type = str(unit.get("source_type", "vsvox")).strip().lower()
    src_raw = unit.get("source") or unit.get("path") or ""
    if "\x00" in str(src_raw):
        raise ValueError(f"Source path for unit '{asset_id}' contains null byte.")
    src_path = Path(str(src_raw))
    if not src_path.is_absolute():
        src_path = (manifest_dir / src_path).resolve()
    if src_type == "slices":
        if not src_raw or not src_path.exists():
            raise FileNotFoundError(f"Source for unit '{asset_id}' ({src_type}) not found: {src_path}")
    elif not src_raw or not src_path.is_file():
        raise FileNotFoundError(
            f"Source file for unit '{asset_id}' ({src_type}) not found or is a directory: {src_path}"
        )

    target_vsvox = _safe_child_path(out_dir, f"{asset_id}.vsvox", "asset output")
    _safe_child_path(out_dir, f"{asset_id}.vsvox.json", "asset manifest output")
    out_dir.mkdir(parents=True, exist_ok=True)
    preset_name = str(unit.get("preset", "armor"))
    preset = copy.deepcopy(engine_presets.get_default_preset(preset_name))
    if isinstance(unit.get("preset_overrides"), dict):
        preset.update(unit["preset_overrides"])

    empty_info: dict[str, Any] = {"errors": [], "warnings": [], "diagnostics": []}

    if src_type == "vsvox":
        payload = src_path.read_bytes()
        if src_path.resolve() != target_vsvox.resolve():
            engine_vsvox.write_vsvox_file(target_vsvox, payload)
        engine_vsvox.write_vsvox_manifest(target_vsvox, payload)
        return target_vsvox, empty_info

    if src_type in ("vsply/1", "ply", "vscsg/1", "vscsg/2", "csg"):
        spec = json.loads(src_path.read_text(encoding="utf-8"))
        is_ply = src_type in ("vsply/1", "ply") or str(spec.get("schema", "")).strip() == engine_ply.PLY_SCHEMA
        if is_ply:
            built = engine_ply.build_vsvox_from_ply(
                spec,
                out_dir=str(out_dir),
                asset_id=asset_id,
                ao_strength=float(unit.get("ao_strength", preset.get("ao_strength", 0.35))),
                precompute_df="on",
                has_true_underside=bool(unit.get("has_true_underside", True)),
                drop_floating=bool(unit.get("drop_floating", False)),
                strict=True,
            )
            diags = attach_repair_hints(list(built.get("diagnostics") or []))
            return Path(built["vsvox_path"]), {
                "errors": list(built.get("errors") or []),
                "warnings": list(built.get("warnings") or []),
                "diagnostics": diags,
            }

        compiled = engine_csg.compile_csg_spec(
            spec,
            drop_floating=bool(unit.get("drop_floating", False)),
            strict=True,
        )
        payload = engine_csg.compiled_csg_to_vsvox_bytes(
            compiled,
            ao_strength=float(unit.get("ao_strength", preset.get("ao_strength", 0.35))),
            precompute_df="on",
            has_true_underside=bool(unit.get("has_true_underside", True)),
        )
        engine_vsvox.write_vsvox_file(target_vsvox, payload)
        engine_vsvox.write_vsvox_manifest(target_vsvox, payload)
        csg_warns = list(compiled.get("warnings") or [])
        csg_errs = list(compiled.get("errors") or [])
        csg_diags = attach_repair_hints(list(compiled.get("diagnostics") or []))
        return target_vsvox, {"errors": csg_errs, "warnings": csg_warns, "diagnostics": csg_diags}

    if src_type in ("aseprite", "slices"):
        slice_sz = None
        if unit.get("slice_size"):
            ss = unit["slice_size"]
            slice_sz = (int(ss[0]), int(ss[1]))
        payload, _info = engine_slices.import_slices_to_vsvox(
            src_path,
            asset_id=asset_id,
            part_id=str(unit.get("part_id", "base_hull")),
            slice_size=slice_sz,
            frames=unit.get("frames"),
            z_order=str(unit.get("z_order", "bottom-to-top")),
            clips=unit.get("clips"),
            sockets=unit.get("sockets"),
            socket_deltas=unit.get("socket_deltas"),
            ao_strength=unit.get("ao_strength"),
            canonical_dz=unit.get("canonical_dz"),
            default_elev_deg=unit.get("elev_deg"),
            precompute_df="on",
        )
        engine_vsvox.write_vsvox_file(target_vsvox, payload)
        engine_vsvox.write_vsvox_manifest(target_vsvox, payload)
        return target_vsvox, empty_info

    if src_type == "4view":
        if unit.get("slices") is not None:
            preset["slice_count"] = int(unit["slices"])
        if unit.get("scale") is not None:
            preset["export_scale"] = float(unit["scale"])
        result = engine_pipeline.run_pipeline(str(src_path), pipeline_preset=preset, quality="bake")
        engine_exporter.export_asset_bundle(
            result["baked_parts"],
            result["view_bundle"],
            preset,
            str(out_dir),
            asset_id,
            include_runtime=False,
            include_godot_adapter=False,
            export_format="vsvox",
            precompute_df="on",
            has_true_underside=bool(unit.get("has_true_underside", True)),
        )
        return target_vsvox, empty_info

    if src_type == "vox":
        result = engine_pipeline.run_vox_pipeline(str(src_path), pipeline_preset=preset, quality="bake")
        engine_exporter.export_asset_bundle(
            result["baked_parts"],
            result["view_bundle"],
            preset,
            str(out_dir),
            asset_id,
            include_runtime=False,
            include_godot_adapter=False,
            export_format="vsvox",
            precompute_df="on",
            has_true_underside=bool(unit.get("has_true_underside", True)),
        )
        return target_vsvox, empty_info

    raise ValueError(f"Unsupported unit source_type '{src_type}' for unit '{asset_id}'")


def _is_shared_faction(fid: str) -> bool:
    return str(fid or "neutral").strip().lower() in ("neutral", "shared", "")


def _collect_unlock_tiers_for_unit(u: dict[str, Any]) -> list[int]:
    out: set[int] = set()
    ut = u.get("unlocks_tier")
    if ut is not None:
        try:
            ti = int(ut)
            if ti in (2, 3):
                out.add(ti)
        except (TypeError, ValueError):
            pass
    for tag in u.get("unlocks_tags") or []:
        tl = str(tag).strip().lower()
        if tl in ("tech_t2", "tier2", "t2"):
            out.add(2)
        elif tl in ("tech_t3", "tier3", "t3"):
            out.add(3)
    role_l = str(u.get("role", "")).strip().lower()
    if role_l == "tech" and not out:
        tier_i = max(1, min(3, int(u.get("tier", 1))))
        if tier_i in (2, 3):
            out.add(tier_i)
    return sorted(out)


def _audit_matchup_phases(
    factions: list[dict[str, Any]],
    unit_budget_entries: list[dict[str, Any]],
) -> tuple[list[dict[str, Any]], list[str], list[str]]:
    """Audit all pairwise `1v1` matchups + `3-FFA` across `early` (T1), `mid` (T1-2), and `late` (T1-3)."""
    fids = [str(f.get("id", "")).strip() for f in factions if isinstance(f, dict) and str(f.get("id", "")).strip()]
    matchups: list[tuple[str, list[str], int]] = []
    for i in range(len(fids)):
        for j in range(i + 1, len(fids)):
            matchups.append((f"{fids[i]}_vs_{fids[j]}", [fids[i], fids[j]], MAX_VRAM_BYTES_1V1))
    if len(fids) >= 3:
        matchups.append((f"{len(fids)}ffa", list(fids[:3]), MAX_VRAM_BYTES_3FFA))
    if not matchups:
        return [], [], []

    phases: list[tuple[str, int]] = [("early", 1), ("mid", 2), ("late", 3)]
    results: list[dict[str, Any]] = []
    errs: list[str] = []
    warns: list[str] = []

    for m_name, m_factions, vram_cap_bytes in matchups:
        m_set = set(m_factions)
        for phase_name, max_tier in phases:
            imp_s: dict[int, int] = {t: 0 for t in SLAB_TIERS}
            imp_p: dict[int, int] = {t: 0 for t in SLAB_TIERS}
            shd_s: dict[int, int] = {t: 0 for t in SLAB_TIERS}
            shd_p: dict[int, int] = {t: 0 for t in SLAB_TIERS}
            asset_gpu_bytes = 0
            asset_count = 0
            for ent in unit_budget_entries:
                efid = str(ent["faction"])
                if not (_is_shared_faction(efid) or efid in m_set):
                    continue
                if int(ent["tier"]) > max_tier:
                    continue
                asset_count += 1
                asset_gpu_bytes += int(ent["gpu_bytes"])
                b = ent["budget"]
                for t in SLAB_TIERS:
                    imp_s[t] += b["imp_cells_steady"][t]
                    imp_p[t] += b["imp_cells_peak"][t]
                    shd_s[t] += b["shd_cells_steady"][t]
                    shd_p[t] += b["shd_cells_peak"][t]

            imp_sb_s, imp_tiers_s = _pack_tier_super_blocks(imp_s)
            imp_sb_p, _ = _pack_tier_super_blocks(imp_p)
            shd_sb_s, shd_tiers_s = _pack_tier_super_blocks(shd_s)
            shd_sb_p, _ = _pack_tier_super_blocks(shd_p)
            imp_atlas_bytes = imp_sb_s * IMPOSTOR_BYTES_PER_SB
            shd_atlas_bytes = shd_sb_s * SHADOW_BYTES_PER_SB
            total_vram_bytes = asset_gpu_bytes + imp_atlas_bytes + shd_atlas_bytes
            vram_cap_mb = round(vram_cap_bytes / (1024.0 * 1024.0), 2)
            total_vram_mb = round(total_vram_bytes / (1024.0 * 1024.0), 3)

            m_errs: list[str] = []
            if imp_sb_s > MAX_IMPOSTOR_SUPER_BLOCKS:
                m_errs.append(
                    f"Matchup '{m_name}' phase '{phase_name}': Impostor {imp_sb_s} SB > {MAX_IMPOSTOR_SUPER_BLOCKS} SB cap."
                )
            if shd_sb_s > MAX_SHADOW_SUPER_BLOCKS:
                m_errs.append(
                    f"Matchup '{m_name}' phase '{phase_name}': Shadow {shd_sb_s} SB > {MAX_SHADOW_SUPER_BLOCKS} SB cap."
                )
            if total_vram_bytes > vram_cap_bytes:
                m_errs.append(
                    f"Matchup '{m_name}' phase '{phase_name}': VRAM {total_vram_mb:.2f} MB > {vram_cap_mb:.2f} MB cap."
                )
            if imp_sb_p > MAX_IMPOSTOR_SUPER_BLOCKS:
                warns.append(
                    f"Matchup '{m_name}' phase '{phase_name}': Impostor peak reaches {imp_sb_p} SB (> {MAX_IMPOSTOR_SUPER_BLOCKS} SB; LRU evicts non-visible facings)."
                )
            errs.extend(m_errs)
            results.append(
                {
                    "matchup": m_name,
                    "factions": m_factions,
                    "phase": phase_name,
                    "max_tier": max_tier,
                    "asset_count": asset_count,
                    "impostor_steady_sb": imp_sb_s,
                    "impostor_peak_sb": imp_sb_p,
                    "shadow_steady_sb": shd_sb_s,
                    "shadow_peak_sb": shd_sb_p,
                    "impostor_steady_tiers": imp_tiers_s,
                    "shadow_steady_tiers": shd_tiers_s,
                    "asset_gpu_bytes": asset_gpu_bytes,
                    "impostor_atlas_bytes": imp_atlas_bytes,
                    "shadow_atlas_bytes": shd_atlas_bytes,
                    "total_vram_bytes": total_vram_bytes,
                    "total_vram_mb": total_vram_mb,
                    "vram_cap_mb": vram_cap_mb,
                    "ok": len(m_errs) == 0,
                    "errors": m_errs,
                }
            )
    return results, errs, warns


def _emit_match_manifests(
    out_root: Path,
    factions: list[dict[str, Any]],
    unit_budget_entries: list[dict[str, Any]],
) -> dict[str, str]:
    """Emit `match_manifests/<faction_id>.json` and `match_manifests/shared.json` with tier lists & `tech_unlock_buildings`."""
    mm_dir = out_root / MATCH_MANIFESTS_DIRNAME
    mm_dir.mkdir(parents=True, exist_ok=True)
    fac_meta: dict[str, dict[str, Any]] = {
        str(f.get("id", "")).strip(): f for f in factions if isinstance(f, dict) and str(f.get("id", "")).strip()
    }

    buckets: dict[str, list[dict[str, Any]]] = {"shared": []}
    for fid in fac_meta:
        buckets[fid] = []
    for ent in unit_budget_entries:
        efid = str(ent["faction"])
        key = "shared" if _is_shared_faction(efid) else efid
        buckets.setdefault(key, []).append(ent)

    emitted: dict[str, str] = {}
    for bucket_id, entries in buckets.items():
        bucket_id = _validate_safe_id(bucket_id, "faction.id")
        tiers: dict[str, list[str]] = {"1": [], "2": [], "3": []}
        tier_gpu_bytes: dict[str, int] = {"1": 0, "2": 0, "3": 0}
        tech_unlock_buildings: dict[str, list[str]] = {}
        assets_map: dict[str, dict[str, Any]] = {}

        if bucket_id in fac_meta:
            raw_tub = fac_meta[bucket_id].get("tech_unlock_buildings")
            if isinstance(raw_tub, dict):
                for tk, tv in raw_tub.items():
                    if isinstance(tv, list):
                        tech_unlock_buildings[str(tk)] = [str(x) for x in tv]

        for ent in entries:
            aid = str(ent["asset_id"])
            tier_i = max(1, min(3, int(ent["tier"])))
            t_key = str(tier_i)
            if aid not in tiers[t_key]:
                tiers[t_key].append(aid)
            tier_gpu_bytes[t_key] += int(ent["gpu_bytes"])
            unlock_tiers = list(ent.get("unlocks_tiers") or [])
            for ut in unlock_tiers:
                ut_k = str(ut)
                lst = tech_unlock_buildings.setdefault(ut_k, [])
                if aid not in lst:
                    lst.append(aid)
                spec_id = str(ent.get("spec_id") or "")
                if spec_id and spec_id not in lst:
                    lst.append(spec_id)
            assets_map[aid] = {
                "file": f"{aid}.vsvox",
                "role": str(ent["role"]),
                "tier": tier_i,
                "bytes": int(ent["file_bytes"]),
                "gpu_bytes": int(ent["gpu_bytes"]),
                "is_static_building": bool(ent["effective_is_static_building"]),
                "unlocks_tiers": unlock_tiers,
                "unlocks_tags": list(ent.get("unlocks_tags") or []),
            }

        payload: dict[str, Any] = {
            "schema": MATCH_MANIFEST_SCHEMA,
            "faction_id": bucket_id,
            "is_shared": (bucket_id == "shared"),
            "tiers": tiers,
            "tier_gpu_bytes": tier_gpu_bytes,
            "tech_unlock_buildings": tech_unlock_buildings,
            "assets": assets_map,
        }
        if bucket_id in fac_meta and fac_meta[bucket_id].get("team_color") is not None:
            payload["team_color"] = str(fac_meta[bucket_id]["team_color"])
        out_p = _safe_child_path(mm_dir, f"{bucket_id}.json", "match manifest output")
        out_p.write_text(json.dumps(payload, indent=2), encoding="utf-8")
        emitted[bucket_id] = str(out_p)
    return emitted


def build_faction_roster(
    manifest_path: str | Path,
    out_dir: str | Path | None = None,
    force: bool = False,
    budget_mode: str = "auto",
) -> dict[str, Any]:
    """Build, validate, and audit a complete multi-faction `vsroster/1` RTS roster."""
    t0 = time.perf_counter()
    mpath = Path(manifest_path).expanduser().resolve()
    manifest = json.loads(mpath.read_text(encoding="utf-8"))
    if str(manifest.get("schema", "")) != ROSTER_SCHEMA:
        raise ValueError(f"Expected schema '{ROSTER_SCHEMA}', got '{manifest.get('schema')}'")

    manifest_dir = mpath.parent
    raw_manifest_out = manifest.get("out_dir", "roster_out")
    if "\x00" in str(raw_manifest_out):
        raise ValueError("Manifest 'out_dir' contains null byte.")
    out_root = Path(out_dir).expanduser().resolve() if out_dir else (manifest_dir / str(raw_manifest_out)).resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    elev_deg = float(manifest.get("elev_deg", 42.8))
    sun_el_deg = float(manifest.get("sun_el_deg", 56.5))
    errors: list[str] = []
    warnings: list[str] = []
    raw_factions = manifest.get("factions")
    if raw_factions is None:
        factions: list[dict[str, Any]] = []
    elif not isinstance(raw_factions, list):
        errors.append("Roster manifest 'factions' must be a list of objects.")
        factions = []
    else:
        factions = []
        for fac in raw_factions:
            if not isinstance(fac, dict):
                errors.append("Roster faction entry must be a JSON object.")
                continue
            fid_raw = fac.get("id")
            if fid_raw is not None and str(fid_raw).strip() != "":
                try:
                    _validate_safe_id(str(fid_raw), "faction.id")
                except ValueError as exc:
                    errors.append(str(exc))
                    continue
            factions.append(fac)
    raw_units = manifest.get("units")
    if raw_units is None:
        units: list[dict[str, Any]] = []
    elif not isinstance(raw_units, list):
        errors.append("Roster manifest 'units' must be a list of objects.")
        units = []
    else:
        units = raw_units
    effective_budget_mode = _resolve_budget_mode(budget_mode, manifest, [u for u in units if isinstance(u, dict)], factions)

    cache_path = out_root / CACHE_FILENAME
    cache_data: dict[str, str] = {}
    if cache_path.is_file() and not force:
        try:
            loaded = json.loads(cache_path.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                cache_data = {str(k): str(v) for k, v in loaded.items()}
        except Exception:
            cache_data = {}

    # 1. Rival Faction Oklab Separation (`dE >= 0.18`)
    oklab_pairs, oklab_errs = _check_rival_oklab_separation(factions)
    errors.extend(oklab_errs)

    # 2. Build / Cache-Hit each unit & run validation + footprint + team-mask + dual-atlas LRU budget
    rebuilt_count = 0
    cached_count = 0
    unit_reports: list[dict[str, Any]] = []
    unit_budget_entries: list[dict[str, Any]] = []
    new_cache: dict[str, str] = {}
    seen_asset_ids: set[str] = set()

    imp_cells_steady_tot: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    imp_cells_peak_tot: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    shd_cells_steady_tot: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    shd_cells_peak_tot: dict[int, int] = {t: 0 for t in SLAB_TIERS}
    total_asset_gpu_bytes = 0

    for u in units:
        if not isinstance(u, dict):
            errors.append("Roster unit entry must be a JSON object.")
            continue
        aid = str(u.get("asset_id") or u.get("id") or "").strip()
        if not aid:
            errors.append("Roster unit entry is missing 'asset_id'.")
            continue
        try:
            aid = _validate_safe_id(aid, "asset_id")
        except ValueError as exc:
            errors.append(str(exc))
            continue
        if aid in seen_asset_ids:
            errors.append(f"Duplicate asset_id '{aid}' in roster units.")
            continue
        seen_asset_ids.add(aid)
        role = str(u.get("role", "any")).lower()
        tier_i = max(1, min(3, int(u.get("tier", 1))))
        faction_s = str(u.get("faction", "neutral")).strip()
        if not _is_shared_faction(faction_s):
            try:
                faction_s = _validate_safe_id(faction_s, "unit.faction")
            except ValueError as exc:
                errors.append(str(exc))
                continue
        src_type = str(u.get("source_type", "vsvox")).strip().lower()
        src_raw = str(u.get("source") or u.get("path") or "").strip()
        if not src_raw:
            errors.append(f"Unit '{aid}' is missing 'source' path.")
            continue
        if "\x00" in src_raw:
            errors.append(f"Unit '{aid}' source path contains null byte.")
            continue
        src_path = Path(src_raw)
        if not src_path.is_absolute():
            src_path = (manifest_dir / src_path).resolve()
        if src_type == "slices":
            if not src_path.exists():
                errors.append(f"Unit '{aid}' source not found: {src_path}")
                continue
        elif not src_path.is_file():
            errors.append(
                f"Unit '{aid}' source must be an existing file (not missing or directory): {src_path}"
            )
            continue

        # Deterministic SHA-256 cache key (unit config + source bytes)
        cfg_blob = json.dumps(u, sort_keys=True, separators=(",", ":")).encode("utf-8")
        src_hash = _sha256_path(src_path) if src_path.is_file() else "DIR"
        unit_hash = hashlib.sha256(cfg_blob + b"|" + src_hash.encode("utf-8")).hexdigest()
        try:
            target_vsvox = _safe_child_path(out_root, f"{aid}.vsvox", "asset output")
            _safe_child_path(out_root, f"{aid}.vsvox.json", "asset manifest output")
        except ValueError as exc:
            errors.append(str(exc))
            continue

        compile_info: dict[str, Any] = {"errors": [], "warnings": [], "diagnostics": []}
        if (not force) and cache_data.get(aid) == unit_hash and target_vsvox.is_file():
            cached_count += 1
            was_rebuilt = False
        else:
            try:
                target_vsvox, compile_info = _compile_unit_source(u, manifest_dir, out_root, aid)
            except (ValueError, OSError, json.JSONDecodeError) as exc:
                errors.append(f"Unit '{aid}' failed to compile: {exc}")
                continue
            rebuilt_count += 1
            was_rebuilt = True
        new_cache[aid] = unit_hash

        # Shared objective `.vsvox` validation
        val = validate_vsvox_file(target_vsvox, role=role)
        unit_errors = list(compile_info["errors"]) + list(val["errors"])
        unit_warnings = list(compile_info["warnings"]) + list(val["warnings"])
        unit_diags = attach_repair_hints(list(compile_info["diagnostics"]) + list(val.get("diagnostics") or []))

        # Team-mask coverage audit (`>= 1%` when `require_team_mask` is true, default true for non-prop units)
        req_team = bool(u.get("require_team_mask", role in ("infantry", "vehicle", "aircraft", "building")))
        if req_team and float(val.get("team_mask_ratio", 0.0)) < MIN_TEAM_MASK_RATIO:
            msg = (
                f"Unit '{aid}' team_mask_ratio={val.get('team_mask_ratio', 0.0):.4f} < {MIN_TEAM_MASK_RATIO:.2f} (1%)."
            )
            unit_errors.append(msg)
            unit_diags.append(
                _diag(
                    "LOW_TEAM_MASK",
                    "error",
                    msg,
                    value=float(val.get("team_mask_ratio", 0.0)),
                    limit=MIN_TEAM_MASK_RATIO,
                )
            )

        # Decode once for footprint & exact 1:1 dual-atlas LRU budget
        dec = engine_vsvox.decode_vsvox(target_vsvox.read_bytes(), build_gpu_grids=False)
        sc = max(0.05, float(u.get("scale", 1.0)))
        parts = dec.get("parts") or []
        gpu_bytes = _estimate_decoded_gpu_bytes(dec)
        total_asset_gpu_bytes += gpu_bytes

        # Footprint audit (`+-tolerance_vox`)
        if u.get("footprint_vox") is not None and parts:
            exp_w, exp_d = float(u["footprint_vox"][0]), float(u["footprint_vox"][1])
            tol = float(u.get("tolerance_vox", 2.0))
            act_w = max(float(p["grid_size"][0]) for p in parts) * sc
            act_d = max(float(p["grid_size"][1]) for p in parts) * sc
            if abs(act_w - exp_w) > tol or abs(act_d - exp_d) > tol:
                unit_errors.append(
                    f"Unit '{aid}' effective XY footprint [{act_w:.1f}, {act_d:.1f}] deviates from "
                    f"expected [{exp_w:.1f}, {exp_d:.1f}] by > +-{tol:.1f} vox."
                )

        budget = compute_asset_atlas_budget(dec, unit_cfg=u, elev_deg=elev_deg, sun_el_deg=sun_el_deg)
        for clip_err in budget["clipping_errors"]:
            unit_errors.append(clip_err)
            unit_diags.append(_diag("ATLAS_CLIPPING", "error", clip_err))
        eff_static = bool(u.get("is_static_building", False)) and (role != "turret")
        unlocks_tiers = _collect_unlock_tiers_for_unit(u)

        for t in SLAB_TIERS:
            imp_cells_steady_tot[t] += budget["imp_cells_steady"][t]
            imp_cells_peak_tot[t] += budget["imp_cells_peak"][t]
            shd_cells_steady_tot[t] += budget["shd_cells_steady"][t]
            shd_cells_peak_tot[t] += budget["shd_cells_peak"][t]

        unit_budget_entries.append(
            {
                "asset_id": aid,
                "spec_id": str(u.get("spec_id") or ""),
                "faction": faction_s,
                "role": role,
                "tier": tier_i,
                "file_bytes": int(val.get("bytes", 0)),
                "gpu_bytes": gpu_bytes,
                "effective_is_static_building": eff_static,
                "unlocks_tiers": unlocks_tiers,
                "unlocks_tags": [str(tg) for tg in (u.get("unlocks_tags") or [])],
                "budget": budget,
            }
        )

        errors.extend(unit_errors)
        warnings.extend(unit_warnings)
        unit_reports.append(
            {
                "asset_id": aid,
                "faction": faction_s,
                "role": role,
                "tier": tier_i,
                "source_type": str(u.get("source_type", "vsvox")).lower(),
                "rebuilt": was_rebuilt,
                "file": str(target_vsvox),
                "bytes": int(val.get("bytes", 0)),
                "gpu_bytes": gpu_bytes,
                "team_mask_ratio": float(val.get("team_mask_ratio", 0.0)),
                "validation_ok": len(unit_errors) == 0,
                "errors": unit_errors,
                "warnings": unit_warnings,
                "diagnostics": unit_diags,
                "atlas_parts": budget["parts"],
            }
        )

    # 3. Dual-Atlas Super-Block Working-Set Caps (`<= 64 SB` impostor & `<= 16 SB` shadow!)
    imp_sb_steady, imp_tiers_steady = _pack_tier_super_blocks(imp_cells_steady_tot)
    imp_sb_peak, imp_tiers_peak = _pack_tier_super_blocks(imp_cells_peak_tot)
    shd_sb_steady, shd_tiers_steady = _pack_tier_super_blocks(shd_cells_steady_tot)
    shd_sb_peak, shd_tiers_peak = _pack_tier_super_blocks(shd_cells_peak_tot)

    matchup_audit: list[dict[str, Any]] = []
    match_manifests: dict[str, str] = {}

    if effective_budget_mode == "match_partitioned":
        matchup_audit, m_errs, m_warns = _audit_matchup_phases(factions, unit_budget_entries)
        errors.extend(m_errs)
        warnings.extend(m_warns)
        match_manifests = _emit_match_manifests(out_root, factions, unit_budget_entries)
    else:
        if imp_sb_steady > MAX_IMPOSTOR_SUPER_BLOCKS:
            errors.append(
                f"Impostor steady working-set uses {imp_sb_steady} Super-Blocks > {MAX_IMPOSTOR_SUPER_BLOCKS} SB cap (4 pages x 16 SB)."
            )
        if shd_sb_steady > MAX_SHADOW_SUPER_BLOCKS:
            errors.append(
                f"Shadow steady working-set uses {shd_sb_steady} Super-Blocks > {MAX_SHADOW_SUPER_BLOCKS} SB cap (max_pages=1 x 16 SB)."
            )
        if imp_sb_peak > MAX_IMPOSTOR_SUPER_BLOCKS:
            warnings.append(
                f"Impostor live-turn peak (384 static facings + die clips) reaches {imp_sb_peak} SB (> {MAX_IMPOSTOR_SUPER_BLOCKS} SB; LRU evicts non-visible static facings)."
            )
        if shd_sb_peak > MAX_SHADOW_SUPER_BLOCKS:
            warnings.append(
                f"Shadow live-turn peak reaches {shd_sb_peak} SB (> {MAX_SHADOW_SUPER_BLOCKS} SB; LRU evicts non-visible facings)."
            )

    cache_path.write_text(json.dumps(new_cache, indent=2, sort_keys=True), encoding="utf-8")

    report = {
        "schema": ROSTER_SCHEMA,
        "ok": len(errors) == 0,
        "manifest": str(mpath),
        "out_dir": str(out_root),
        "budget_mode": effective_budget_mode,
        "elev_deg": elev_deg,
        "sun_el_deg": sun_el_deg,
        "unit_count": len(unit_reports),
        "rebuilt": rebuilt_count,
        "cached": cached_count,
        "elapsed_ms": round((time.perf_counter() - t0) * 1000.0, 2),
        "faction_oklab_pairs": oklab_pairs,
        "atlas_budget": {
            "budget_mode": effective_budget_mode,
            "impostor_cap_sb": MAX_IMPOSTOR_SUPER_BLOCKS,
            "shadow_cap_sb": MAX_SHADOW_SUPER_BLOCKS,
            "vram_cap_1v1_mb": MAX_VRAM_BYTES_1V1 / (1024.0 * 1024.0),
            "vram_cap_3ffa_mb": MAX_VRAM_BYTES_3FFA / (1024.0 * 1024.0),
            "oprt8_extra_sb": 0,
            "asset_gpu_bytes": total_asset_gpu_bytes,
            "impostor_steady_sb": imp_sb_steady,
            "impostor_peak_sb": imp_sb_peak,
            "shadow_steady_sb": shd_sb_steady,
            "shadow_peak_sb": shd_sb_peak,
            "impostor_steady_tiers": imp_tiers_steady,
            "impostor_peak_tiers": imp_tiers_peak,
            "shadow_steady_tiers": shd_tiers_steady,
            "shadow_peak_tiers": shd_tiers_peak,
        },
        "matchup_audit": matchup_audit,
        "match_manifests": match_manifests,
        "units": unit_reports,
        "errors": errors,
        "warnings": warnings,
    }
    (out_root / REPORT_FILENAME).write_text(json.dumps(report, indent=2), encoding="utf-8")
    return report
