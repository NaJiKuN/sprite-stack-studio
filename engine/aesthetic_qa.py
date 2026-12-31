"""Quantitative Aesthetic Critic & Vision-Safe Candidate Tournament (`v1.6.9`).

Pure Python stdlib + NumPy + Pillow only (zero new dependencies).
Reuses `engine.map_builder.BIOME_CONFIGS` (2D Track B `VoxelTerrainCanvas2D` sRGB parity only;
3D Path B `terrain_pixel.gdshader` writes linear unshaded ALBEDO), `engine.palette.rgb_u8_to_oklab`,
`engine.image_safety.open_image_safe`, `engine.inverse_ref.render_parts_orthographic_dda`,
`engine.vsvox.decode_vsvox`, `engine.spritesheet_exporter.vsvox_decoded_to_compiled_parts`,
and `engine.vfx_tree`.
"""

from __future__ import annotations

import json
import math
import os
import tempfile
from collections import deque
from pathlib import Path
from typing import Any, Sequence

import numpy as np
from PIL import Image, ImageDraw

from .csg_voxel import CompiledCsgPart, compile_csg_spec
from .image_safety import open_image_safe
from .inverse_ref import (
    _dilate4_2d,
    _erode4_2d,
    _shade_rgb,
    camera_basis_vs,
    linear_to_srgb_u8,
    render_parts_orthographic_dda,
    srgb_u8_to_linear,
)
from .map_builder import BIOME_CONFIGS
from .maps import compute_sdf_normals, compute_voxel_ao
from .palette import rgb_u8_to_oklab
from .ply_dsl import compile_ply_spec
from .spritesheet_exporter import vsvox_decoded_to_compiled_parts
from . import vfx_tree as engine_vfx
from .vsvox import decode_vsvox

TOURNAMENT_SCHEMA = "vstournament/1"
MAX_VISION_DIM = 1536

BIOME_ALIASES: dict[str, str] = {
    "temperate": "temperate",
    "desert": "desert",
    "arid": "desert",
    "arctic": "arctic",
    "urban_ruins": "urban_ruins",
    "urban": "urban_ruins",
    "archipelago": "archipelago",
}

ROLE_MAX_DIM_1X: dict[str, int] = {
    "infantry": 16,
    "vehicle": 28,
    "aircraft": 32,
    "building": 44,
    "any": 24,
}

_TRANSPARENT_PIL_MODES = frozenset({"RGBA", "LA", "PA", "RGBa", "La"})
_PANEL_LABELS = ("A", "B", "C", "D", "E")
_DEFAULT_SUN_DIR = np.array([0.42, 0.48, 0.77], dtype=np.float32)


def _json_safe(obj: Any) -> Any:
    if obj is None or isinstance(obj, (bool, str, int)):
        return obj
    if isinstance(obj, float):
        return obj if math.isfinite(obj) else 0.0
    if isinstance(obj, np.bool_):
        return bool(obj)
    if isinstance(obj, np.integer):
        return int(obj)
    if isinstance(obj, np.floating):
        v = float(obj)
        return v if math.isfinite(v) else 0.0
    if isinstance(obj, np.ndarray):
        return _json_safe(obj.tolist())
    if isinstance(obj, (list, tuple)):
        return [_json_safe(x) for x in obj]
    if isinstance(obj, dict):
        return {str(k): _json_safe(v) for k, v in obj.items()}
    return str(obj)


def _atomic_write_bytes(path: Path, data: bytes) -> None:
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
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _atomic_write_json(path: Path, payload: dict[str, Any]) -> None:
    raw = (json.dumps(_json_safe(payload), indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    _atomic_write_bytes(path, raw)


def _atomic_save_png(path: Path, img: Image.Image) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp.png", dir=str(path.parent))
    os.close(fd)
    try:
        img.save(tmp_name, format="PNG")
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def _rgb_to_hex(rgb: tuple[int, int, int]) -> str:
    return f"#{rgb[0]:02x}{rgb[1]:02x}{rgb[2]:02x}"


def resolve_biome_ground_rgb(biome: str) -> dict[str, Any]:
    """Resolve a biome (or alias) to `BIOME_CONFIGS` c0/c1 uint8 RGB and Oklab vectors.

    Parity scope: **2D Track B `VoxelTerrainCanvas2D` sRGB parity only**.
    3D Path B `terrain_pixel.gdshader` writes linear unshaded `ALBEDO`.
    """
    if not isinstance(biome, str):
        raise ValueError(f"Unknown biome: {biome!r}")
    key = biome.strip().lower()
    canonical = BIOME_ALIASES.get(key)
    if canonical is None or canonical not in BIOME_CONFIGS:
        valid = ", ".join(sorted(BIOME_CONFIGS.keys()))
        raise ValueError(f"Unknown biome {biome!r} (expected one of: {valid}; aliases: arid, urban)")
    colors = BIOME_CONFIGS[canonical]["colors"]
    c0_f = np.clip(np.asarray(colors["c0"], dtype=np.float32), 0.0, 1.0)
    c1_f = np.clip(np.asarray(colors["c1"], dtype=np.float32), 0.0, 1.0)
    c0_u8 = np.round(c0_f * 255.0).astype(np.uint8)
    c1_u8 = np.round(c1_f * 255.0).astype(np.uint8)
    c0_lab = rgb_u8_to_oklab(c0_u8.reshape(1, 3))[0]
    c1_lab = rgb_u8_to_oklab(c1_u8.reshape(1, 3))[0]
    c0_t = (int(c0_u8[0]), int(c0_u8[1]), int(c0_u8[2]))
    c1_t = (int(c1_u8[0]), int(c1_u8[1]), int(c1_u8[2]))
    return {
        "biome": canonical,
        "c0_rgb": c0_t,
        "c1_rgb": c1_t,
        "c0_hex": _rgb_to_hex(c0_t),
        "c1_hex": _rgb_to_hex(c1_t),
        "c0_oklab": [float(c0_lab[0]), float(c0_lab[1]), float(c0_lab[2])],
        "c1_oklab": [float(c1_lab[0]), float(c1_lab[1]), float(c1_lab[2])],
        "parity_scope": "2d_track_b_srgb",
    }


def _validate_role(role: str) -> str:
    if not isinstance(role, str):
        raise ValueError(f"Unknown role: {role!r}")
    r = role.strip().lower()
    if r not in ROLE_MAX_DIM_1X:
        valid = ", ".join(ROLE_MAX_DIM_1X.keys())
        raise ValueError(f"Unknown role {role!r} (expected one of: {valid})")
    return r


def _is_compiled_bundle(obj: Any) -> bool:
    if not isinstance(obj, dict):
        return False
    parts = obj.get("parts")
    if not isinstance(parts, list):
        return False
    return len(parts) == 0 or isinstance(parts[0], CompiledCsgPart)


def _open_2d_1px(mask: np.ndarray) -> np.ndarray:
    """1 px 2D morphological opening (erode -> dilate) using 4-neighbor kernel."""
    m = np.asarray(mask, dtype=bool)
    if not m.any():
        return m.copy()
    return _dilate4_2d(_erode4_2d(m), iters=1)


def _convex_hull_area_2d(mask: np.ndarray) -> float:
    """Andrew's monotone chain convex hull area for a 2D bool mask (0.0 if < 3 pts)."""
    ys, xs = np.nonzero(mask)
    if ys.size < 3:
        return 0.0
    # Use voxel pixel corners for accurate raster solidity <= 1.0
    # Actually using pixel centers can give hull area < pixel count for thin shapes;
    # include the 4 corners of boundary/all foreground pixels so solidity is strictly in [0, 1].
    p = np.pad(mask, 1, mode="constant", constant_values=False)
    is_edge = mask & ~(p[:-2, 1:-1] & p[2:, 1:-1] & p[1:-1, :-2] & p[1:-1, 2:])
    ey, ex = np.nonzero(is_edge)
    if ey.size == 0:
        return 0.0
    pts_set: set[tuple[int, int]] = set()
    for y, x in zip(ey.tolist(), ex.tolist()):
        pts_set.add((x, y))
        pts_set.add((x + 1, y))
        pts_set.add((x, y + 1))
        pts_set.add((x + 1, y + 1))
    pts = sorted(pts_set)
    if len(pts) < 3:
        return 0.0

    def _cross(o: tuple[int, int], a: tuple[int, int], b: tuple[int, int]) -> int:
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    lower: list[tuple[int, int]] = []
    for pt in pts:
        while len(lower) >= 2 and _cross(lower[-2], lower[-1], pt) <= 0:
            lower.pop()
        lower.append(pt)
    upper: list[tuple[int, int]] = []
    for pt in reversed(pts):
        while len(upper) >= 2 and _cross(upper[-2], upper[-1], pt) <= 0:
            upper.pop()
        upper.append(pt)
    hull = lower[:-1] + upper[:-1]
    if len(hull) < 3:
        return 0.0
    area2 = 0
    n = len(hull)
    for i in range(n):
        x1, y1 = hull[i]
        x2, y2 = hull[(i + 1) % n]
        area2 += x1 * y2 - x2 * y1
    return abs(area2) * 0.5


def _bbox_fill_and_solidity(mask: np.ndarray) -> tuple[float, float]:
    ys, xs = np.nonzero(mask)
    if ys.size == 0:
        return 0.0, 0.0
    bh = int(ys.max() - ys.min() + 1)
    bw = int(xs.max() - xs.min() + 1)
    fill = float(ys.size) / float(max(1, bh * bw))
    hull_a = _convex_hull_area_2d(mask)
    sol = float(ys.size) / hull_a if hull_a > 0.0 else 0.0
    return min(1.0, fill), min(1.0, sol)


def _connected_components_8(mask: np.ndarray) -> tuple[int, int]:
    """Return `(num_components, largest_component_px)` using 8-connectivity."""
    h, w = mask.shape
    if h == 0 or w == 0 or not mask.any():
        return 0, 0
    visited = np.zeros((h, w), dtype=bool)
    count = 0
    largest = 0
    ys, xs = np.nonzero(mask)
    for sy, sx in zip(ys.tolist(), xs.tolist()):
        if visited[sy, sx]:
            continue
        count += 1
        visited[sy, sx] = True
        q: deque[tuple[int, int]] = deque([(sy, sx)])
        size = 0
        while q:
            cy, cx = q.popleft()
            size += 1
            y0 = max(0, cy - 1)
            y1 = min(h - 1, cy + 1)
            x0 = max(0, cx - 1)
            x1 = min(w - 1, cx + 1)
            for ny in range(y0, y1 + 1):
                for nx in range(x0, x1 + 1):
                    if not visited[ny, nx] and mask[ny, nx]:
                        visited[ny, nx] = True
                        q.append((ny, nx))
        if size > largest:
            largest = size
    return count, largest


def _compute_world_voxel_points(
    parts: list[CompiledCsgPart],
    canonical_dz: float,
) -> np.ndarray:
    """Gather all occupied voxel centers in world units with Z normalized by `canonical_dz`."""
    can_dz = max(1e-6, float(canonical_dz))
    chunks: list[np.ndarray] = []
    for cp in parts:
        if not cp.occ.any():
            continue
        cz, cy, cx = np.nonzero(cp.occ)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - float(cp.pivot_xyz[0])
        ly = cy.astype(np.float64) + 0.5 - float(cp.pivot_xyz[1])
        lz = (cz.astype(np.float64) + 0.5 - float(cp.pivot_xyz[2])) * can_dz
        wx = float(cp.world_pos_vs[0]) + cw * lx - sw * ly
        wy = float(cp.world_pos_vs[1]) + sw * lx + cw * ly
        wz_vox = (float(cp.world_pos_vs[2]) + lz) / can_dz
        chunks.append(np.stack((wx, wy, wz_vox), axis=-1))
    if not chunks:
        return np.zeros((0, 3), dtype=np.float64)
    return np.concatenate(chunks, axis=0)


def _compute_vfill3d_core(parts: list[CompiledCsgPart], canonical_dz: float) -> float:
    """Percentile-trimmed (`p02..p98`) 3D core fill ratio (world Z span divided by `canonical_dz`)."""
    if not parts:
        return 0.0
    pts = _compute_world_voxel_points(parts, canonical_dz)
    if pts.shape[0] == 0:
        return 0.0
    # Use single-part raw voxel lattice when possible for exact integer box fill
    if len(parts) == 1 and abs(float(parts[0].world_yaw_deg) % 90.0) < 1e-3:
        cz, cy, cx = np.nonzero(parts[0].occ)
        coords = np.stack((cx, cy, cz), axis=-1).astype(np.float64)
    else:
        coords = pts
    p02 = np.percentile(coords, 2.0, axis=0)
    p98 = np.percentile(coords, 98.0, axis=0)
    # Snap trimmed bounds tightly with inclusive discrete voxel span (+1)
    lo = np.floor(p02)
    hi = np.ceil(p98)
    span = np.maximum(1.0, hi - lo + 1.0)
    inside = np.all((coords >= p02[None, :] - 1e-6) & (coords <= p98[None, :] + 1e-6), axis=-1)
    inside_cnt = int(inside.sum())
    if inside_cnt == 0:
        return 0.0
    sub = coords[inside]
    sub_span = np.maximum(1.0, np.ceil(sub.max(axis=0) - sub.min(axis=0) + 1.0 - 1e-6))
    vol = float(np.prod(np.minimum(span, sub_span)))
    return float(min(1.0, inside_cnt / max(1.0, vol)))


def _compute_part_normals(parts: list[CompiledCsgPart], canonical_dz: float) -> list[np.ndarray]:
    norms_by_part: list[np.ndarray] = []
    for cp in parts:
        n_loc = compute_sdf_normals(cp.occ, sigma=1.2, canonical_dz=canonical_dz)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        nw = np.stack(
            (
                cw * n_loc[..., 0] - sw * n_loc[..., 1],
                sw * n_loc[..., 0] + cw * n_loc[..., 1],
                n_loc[..., 2],
            ),
            axis=-1,
        )
        nlen = np.sqrt(np.sum(nw * nw, axis=-1, keepdims=True))
        norms_by_part.append((nw / np.maximum(nlen, np.float32(1e-6))).astype(np.float32))
    return norms_by_part


def _render_parts_canvas(
    parts: list[CompiledCsgPart],
    norms_by_part: list[np.ndarray],
    canonical_dz: float,
    *,
    yaw_deg: float,
    elev_deg: float,
    source_kind: str,
    silhouette_only: bool = False,
) -> dict[str, Any]:
    cb = camera_basis_vs(yaw_deg, elev_deg)
    sun_unit = _DEFAULT_SUN_DIR / max(1e-6, float(np.linalg.norm(_DEFAULT_SUN_DIR)))
    pts_all: list[np.ndarray] = []
    for cp in parts:
        if not cp.occ.any():
            continue
        cz, cy, cx = np.nonzero(cp.occ)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - float(cp.pivot_xyz[0])
        ly = cy.astype(np.float64) + 0.5 - float(cp.pivot_xyz[1])
        lz = (cz.astype(np.float64) + 0.5 - float(cp.pivot_xyz[2])) * float(canonical_dz)
        wx = float(cp.world_pos_vs[0]) + cw * lx - sw * ly
        wy = float(cp.world_pos_vs[1]) + sw * lx + cw * ly
        wz = float(cp.world_pos_vs[2]) + lz
        pts_all.append(np.stack((wx, wy, wz), axis=-1))

    if pts_all:
        ap = np.concatenate(pts_all, axis=0)
        sx_a = ap @ cb["right"]
        sy_a = ap @ cb["up"]
        pad = 4
        cx_px = float(math.ceil(-float(sx_a.min()) + pad))
        cy_px = float(math.ceil(float(sy_a.max()) + pad))
        w1 = max(16, int(math.ceil(cx_px + float(sx_a.max()) + pad)))
        h1 = max(16, int(math.ceil(cy_px - float(sy_a.min()) + pad)))
    else:
        w1, h1, cx_px, cy_px = 32, 32, 16.0, 16.0

    dda = render_parts_orthographic_dda(
        parts,
        canvas_hw=(h1, w1),
        yaw_deg=yaw_deg,
        elev_deg=elev_deg,
        canonical_dz=canonical_dz,
        screen_center_xy=(cx_px, cy_px),
        sun_dir_w=sun_unit,
        shaded=False,
        silhouette_only=silhouette_only,
    )
    fg = dda["alpha"]
    if silhouette_only:
        return {"alpha": fg}

    hit_part = dda["hit_part"]
    hit_vox = dda["hit_vox"]
    final_rgb = np.zeros((h1, w1, 3), dtype=np.uint8)
    em_mask = np.zeros((h1, w1), dtype=bool)
    team_mask = np.zeros((h1, w1), dtype=bool)
    sec_part_mask = np.zeros((h1, w1), dtype=bool)
    ao_by_part = [compute_voxel_ao(cp.occ) for cp in parts]

    if fg.any():
        for pi, cp in enumerate(parts):
            pm = fg & (hit_part == pi)
            if not pm.any():
                continue
            hv = hit_vox[pm]
            cz, cy, cx = hv[:, 0], hv[:, 1], hv[:, 2]
            raw_rgb = cp.rgb[cz, cy, cx]
            em_pts = cp.emissive_mask[cz, cy, cx]
            tm_pts = cp.team_mask[cz, cy, cx]
            nw = norms_by_part[pi][cz, cy, cx]
            ao_pts = ao_by_part[pi][cz, cy, cx]
            eff_ao = 1.0 - (1.0 - np.clip(em_pts, 0.0, 1.0)) * 0.35 * (1.0 - np.clip(ao_pts, 0.0, 1.0))

            if source_kind == "vsvox":
                final_rgb[pm] = _shade_rgb(raw_rgb, nw, em_pts, sun_unit)
            else:
                alb_ao = linear_to_srgb_u8(srgb_u8_to_linear(raw_rgb) * eff_ao[:, None])
                final_rgb[pm] = _shade_rgb(alb_ao, nw, em_pts, sun_unit)

            em_mask[pm] = em_pts > 0.15
            team_mask[pm] = tm_pts > 0.5
            if pi > 0:
                sec_part_mask[pm] = True

    return {
        "rgb": final_rgb,
        "alpha": fg,
        "emissive_mask": em_mask,
        "team_mask": team_mask,
        "secondary_part_mask": sec_part_mask,
    }


def _load_rgba_image_path(path: Path) -> np.ndarray:
    with open_image_safe(path) as im:
        has_alpha = (im.mode in _TRANSPARENT_PIL_MODES) or (
            im.mode == "P" and "transparency" in im.info
        )
        if not has_alpha:
            raise ValueError(
                f"Expected transparent-alpha RGBA image, got opaque mode {im.mode!r} for '{path.name}'"
            )
        rgba = np.asarray(im.convert("RGBA"), dtype=np.uint8).copy()
    if rgba.ndim != 3 or rgba.shape[2] != 4:
        raise ValueError(f"Expected (H, W, 4) RGBA image for '{path.name}'")
    h, w, _ = rgba.shape
    fg_area = int((rgba[..., 3] > 16).sum())
    if fg_area == h * w:
        raise ValueError(
            f"Opaque image rejected (fg_area == H*W == {fg_area}) for '{path.name}'; provide transparent-alpha RGBA"
        )
    return rgba


def _load_source_for_audit(
    source: Any,
    *,
    yaw_deg: float,
    elev_deg: float | None,
    compiled_bundle: dict[str, Any] | None,
) -> dict[str, Any]:
    """Load source into a unified dict for aesthetic auditing."""
    if isinstance(source, np.ndarray):
        arr = np.asarray(source)
        if arr.ndim != 3 or arr.shape[2] != 4:
            raise ValueError(f"Expected transparent-alpha RGBA ndarray (H, W, 4), got shape {arr.shape}")
        rgba = arr.astype(np.uint8, copy=True)
        h, w, _ = rgba.shape
        fg = rgba[..., 3] > 16
        if int(fg.sum()) == h * w:
            raise ValueError(
                f"Opaque RGBA array rejected (fg_area == H*W == {h * w}); provide transparent-alpha RGBA"
            )
        return {
            "asset_id": "rgba_array",
            "source_kind": "rgba",
            "rgb": rgba[..., :3],
            "alpha": fg,
            "emissive_mask": np.zeros((h, w), dtype=bool),
            "team_mask": np.zeros((h, w), dtype=bool),
            "secondary_part_mask": np.zeros((h, w), dtype=bool),
            "parts": None,
            "norms_by_part": None,
            "canonical_dz": 1.0,
            "elev_deg": float(elev_deg if elev_deg is not None else 42.8),
        }

    if isinstance(source, dict):
        if str(source.get("schema") or "") == engine_vfx.VFX_SCHEMA:
            raise ValueError(
                "audit_asset_aesthetics does not directly audit vsvfx/1 specs; "
                "use engine.vfx_tree.audit_vfx_visual_qa or render_candidate_tournament"
            )
        source_kind = str(source.get("schema") or "vscsg/2")
        aid = str(source.get("asset_id") or "asset")
        if _is_compiled_bundle(compiled_bundle):
            bundle = compiled_bundle  # type: ignore[assignment]
        elif source_kind == "vsply/1":
            bundle = compile_ply_spec(source, strict=True)
        else:
            bundle = compile_csg_spec(source, strict=True)
        parts: list[CompiledCsgPart] = list(bundle["parts"])
        can_dz = float(bundle.get("canonical_dz", 1.0))
        eff_elev = float(elev_deg if elev_deg is not None else bundle.get("default_elev_deg", 42.8))
        norms = _compute_part_normals(parts, can_dz)
        rendered = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=yaw_deg, elev_deg=eff_elev, source_kind=source_kind
        )
        return {
            "asset_id": aid,
            "source_kind": source_kind,
            **rendered,
            "parts": parts,
            "norms_by_part": norms,
            "canonical_dz": can_dz,
            "elev_deg": eff_elev,
        }

    if not isinstance(source, (str, Path)):
        raise ValueError(f"Unsupported aesthetic audit source type: {type(source).__name__}")

    src_p = Path(source).expanduser().resolve()
    if not src_p.is_file():
        raise FileNotFoundError(f"Asset source not found: {src_p}")

    ext = src_p.suffix.lower()
    if ext == ".png":
        rgba = _load_rgba_image_path(src_p)
        h, w, _ = rgba.shape
        return {
            "asset_id": src_p.stem,
            "source_kind": "rgba",
            "rgb": rgba[..., :3],
            "alpha": rgba[..., 3] > 16,
            "emissive_mask": np.zeros((h, w), dtype=bool),
            "team_mask": np.zeros((h, w), dtype=bool),
            "secondary_part_mask": np.zeros((h, w), dtype=bool),
            "parts": None,
            "norms_by_part": None,
            "canonical_dz": 1.0,
            "elev_deg": float(elev_deg if elev_deg is not None else 42.8),
        }

    if ext == ".json":
        spec = json.loads(src_p.read_text(encoding="utf-8"))
        if not isinstance(spec, dict):
            raise ValueError(f"Invalid JSON spec in '{src_p.name}': expected object")
        if str(spec.get("schema") or "") == engine_vfx.VFX_SCHEMA:
            raise ValueError(
                "audit_asset_aesthetics does not directly audit vsvfx/1 specs; "
                "use engine.vfx_tree.audit_vfx_visual_qa or render_candidate_tournament"
            )
        source_kind = str(spec.get("schema") or "vscsg/2")
        aid = str(spec.get("asset_id") or src_p.stem)
        if _is_compiled_bundle(compiled_bundle):
            bundle = compiled_bundle  # type: ignore[assignment]
        elif source_kind == "vsply/1":
            bundle = compile_ply_spec(spec, strict=True)
        else:
            bundle = compile_csg_spec(spec, strict=True, base_dir=src_p.parent)
        parts = list(bundle["parts"])
        can_dz = float(bundle.get("canonical_dz", 1.0))
        eff_elev = float(elev_deg if elev_deg is not None else bundle.get("default_elev_deg", 42.8))
        norms = _compute_part_normals(parts, can_dz)
        rendered = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=yaw_deg, elev_deg=eff_elev, source_kind=source_kind
        )
        return {
            "asset_id": aid,
            "source_kind": source_kind,
            **rendered,
            "parts": parts,
            "norms_by_part": norms,
            "canonical_dz": can_dz,
            "elev_deg": eff_elev,
        }

    if ext == ".vsvox":
        dec = decode_vsvox(src_p.read_bytes())
        can_dz = float(dec.get("canonical_dz", 1.0))
        eff_elev = float(elev_deg if elev_deg is not None else dec.get("default_elev_deg", 42.8))
        parts, norms = vsvox_decoded_to_compiled_parts(dec, frame_idx=0)
        rendered = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=yaw_deg, elev_deg=eff_elev, source_kind="vsvox"
        )
        return {
            "asset_id": src_p.stem,
            "source_kind": "vsvox",
            **rendered,
            "parts": parts,
            "norms_by_part": norms,
            "canonical_dz": can_dz,
            "elev_deg": eff_elev,
        }

    raise ValueError(f"Unsupported asset file extension {ext!r} for '{src_p.name}'")


def _empty_audit_result(
    asset_id: str,
    source_kind: str,
    biome_info: dict[str, Any],
    role: str,
    reason: str,
) -> dict[str, Any]:
    warnings = [reason]
    hints = ["Ensure the asset contains visible foreground geometry before running aesthetic QA."]
    return {
        "ok": False,
        "asset_id": asset_id,
        "source_kind": source_kind,
        "biome": biome_info["biome"],
        "biome_parity_scope": biome_info["parity_scope"],
        "role": role,
        "aesthetic_score": 0.0,
        "gameplay_1x_legibility": {
            "target_max_dim": ROLE_MAX_DIM_1X[role],
            "fg_area_src": 0,
            "fg_1x_px": 0,
            "size_1x": [0, 0],
            "mass_retention": 0.0,
            "connected_components_1x": 0,
            "largest_cc_ratio": 0.0,
            "accent_px_1x": 0,
            "gameplay_1x_ok": False,
        },
        "value_hierarchy": {
            "dark_pct": 0.0,
            "mid_pct": 0.0,
            "light_pct": 0.0,
            "max_band_pct": 0.0,
            "l_span": 0.0,
            "muddy_flat": True,
            "confetti_ratio": 0.0,
            "confetti_noise": False,
            "median_chroma": 0.0,
            "p90_chroma": 0.0,
            "neon_oversaturation": False,
            "focal_contrast_oklab": 0.0,
            "value_hierarchy_ok": False,
        },
        "silhouette_complexity": {
            "brick_detector_mode": "empty",
            "fg_area": 0,
            "vfill3d_core": None,
            "cardinal_fill_op": None,
            "sol_34_op": None,
            "bbox_fill_2d_open": 0.0,
            "sol_open": 0.0,
            "brick_flagged": False,
            "silhouette_ok": False,
        },
        "biome_contrast_de": {
            "biome": biome_info["biome"],
            "c0_hex": biome_info["c0_hex"],
            "c1_hex": biome_info["c1_hex"],
            "median_de_c0": 0.0,
            "median_de_c1": 0.0,
            "weighted_de": 0.0,
            "p25_de": 0.0,
            "min_ground_de": 0.0,
            "biome_contrast_ok": False,
        },
        "warnings": warnings,
        "repair_hints": hints,
        "summary": {
            "ok": False,
            "score": 0.0,
            "biome": biome_info["biome"],
            "fg_1x_px": 0,
            "l_span": 0.0,
            "brick": False,
            "neon": False,
            "biome_de": 0.0,
            "p25_de": 0.0,
        },
    }


def _compute_gameplay_1x_metrics(
    rgb: np.ndarray,
    fg: np.ndarray,
    em_mask: np.ndarray,
    team_mask: np.ndarray,
    sec_part_mask: np.ndarray,
    role: str,
) -> dict[str, Any]:
    ys, xs = np.nonzero(fg)
    fg_area = int(ys.size)
    max_dim = ROLE_MAX_DIM_1X[role]
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    x0, x1 = int(xs.min()), int(xs.max()) + 1
    bh, bw = y1 - y0, x1 - x0

    crop_rgb = rgb[y0:y1, x0:x1]
    crop_fg = fg[y0:y1, x0:x1]
    crop_em = em_mask[y0:y1, x0:x1]
    crop_tm = team_mask[y0:y1, x0:x1]
    crop_sp = sec_part_mask[y0:y1, x0:x1]

    if max(bh, bw) > max_dim:
        scale = float(max_dim) / float(max(bh, bw))
        nw = max(1, int(round(bw * scale)))
        nh = max(1, int(round(bh * scale)))
        im_rgb = Image.fromarray(crop_rgb, mode="RGB")
        im_fg = Image.fromarray((crop_fg.astype(np.uint8) * 255), mode="L")
        im_em = Image.fromarray((crop_em.astype(np.uint8) * 255), mode="L")
        im_tm = Image.fromarray((crop_tm.astype(np.uint8) * 255), mode="L")
        im_sp = Image.fromarray((crop_sp.astype(np.uint8) * 255), mode="L")
        try:
            rgb_1x = np.asarray(im_rgb.resize((nw, nh), Image.Resampling.NEAREST), dtype=np.uint8)
            fg_1x = np.asarray(im_fg.resize((nw, nh), Image.Resampling.NEAREST), dtype=np.uint8) > 127
            em_1x = np.asarray(im_em.resize((nw, nh), Image.Resampling.NEAREST), dtype=np.uint8) > 127
            tm_1x = np.asarray(im_tm.resize((nw, nh), Image.Resampling.NEAREST), dtype=np.uint8) > 127
            sp_1x = np.asarray(im_sp.resize((nw, nh), Image.Resampling.NEAREST), dtype=np.uint8) > 127
        finally:
            im_rgb.close()
            im_fg.close()
            im_em.close()
            im_tm.close()
            im_sp.close()
    else:
        nh, nw = bh, bw
        rgb_1x = crop_rgb
        fg_1x = crop_fg
        em_1x = crop_em
        tm_1x = crop_tm
        sp_1x = crop_sp

    fg_1x_px = int(fg_1x.sum())
    expected_1x = float(fg_area) * (float(nh * nw) / max(1.0, float(bh * bw)))
    mass_retention = float(fg_1x_px) / max(1e-6, expected_1x)
    cc_count, largest_cc = _connected_components_8(fg_1x)
    largest_cc_ratio = float(largest_cc) / float(max(1, fg_1x_px))

    if fg_1x_px > 0:
        ok_1x = rgb_u8_to_oklab(rgb_1x[fg_1x])
        med_ok = np.median(ok_1x, axis=0)
        de_med = np.linalg.norm(ok_1x - med_ok[None, :], axis=-1)
        accent_mask = (
            (de_med >= 0.14)
            | tm_1x[fg_1x]
            | em_1x[fg_1x]
            | sp_1x[fg_1x]
        )
        accent_px_1x = int(accent_mask.sum())
    else:
        accent_px_1x = 0

    gameplay_1x_ok = bool(
        fg_1x_px >= 16
        and mass_retention >= 0.70
        and largest_cc_ratio >= 0.85
        and accent_px_1x >= 4
    )
    return {
        "target_max_dim": max_dim,
        "fg_area_src": fg_area,
        "fg_1x_px": fg_1x_px,
        "size_1x": [nw, nh],
        "mass_retention": round(min(1.5, mass_retention), 4),
        "connected_components_1x": cc_count,
        "largest_cc_ratio": round(largest_cc_ratio, 4),
        "accent_px_1x": accent_px_1x,
        "gameplay_1x_ok": gameplay_1x_ok,
    }


def _compute_value_hierarchy_metrics(
    rgb: np.ndarray,
    fg: np.ndarray,
    em_mask: np.ndarray,
) -> dict[str, Any]:
    h, w = fg.shape
    ok_full = rgb_u8_to_oklab(rgb.reshape(-1, 3)).reshape(h, w, 3)
    ok_fg = ok_full[fg]
    l_vals = ok_fg[:, 0]

    dark_pct = float(np.mean(l_vals < 0.35))
    mid_pct = float(np.mean((l_vals >= 0.35) & (l_vals <= 0.68)))
    light_pct = float(np.mean(l_vals > 0.68))
    max_band_pct = max(dark_pct, mid_pct, light_pct)
    l_span = float(np.percentile(l_vals, 95.0) - np.percentile(l_vals, 5.0))
    muddy_flat = bool(l_span < 0.16 or max_band_pct > 0.88)

    # 4-neighbor Oklab dE confetti ratio
    edge_diffs: list[np.ndarray] = []
    if w > 1:
        mh = fg[:, :-1] & fg[:, 1:]
        if mh.any():
            dh = np.linalg.norm(ok_full[:, :-1][mh] - ok_full[:, 1:][mh], axis=-1)
            edge_diffs.append(dh)
    if h > 1:
        mv = fg[:-1, :] & fg[1:, :]
        if mv.any():
            dv = np.linalg.norm(ok_full[:-1, :][mv] - ok_full[1:, :][mv], axis=-1)
            edge_diffs.append(dv)
    if edge_diffs:
        all_edges = np.concatenate(edge_diffs, axis=0)
        confetti_ratio = float(np.mean(all_edges > 0.08))
    else:
        confetti_ratio = 0.0
    confetti_noise = bool(confetti_ratio > 0.62)

    # Non-emissive chroma / neon oversaturation guard
    non_em = fg & (~em_mask)
    if non_em.any():
        ok_ne = ok_full[non_em]
        chroma = np.sqrt(ok_ne[:, 1] ** 2 + ok_ne[:, 2] ** 2)
        median_chroma = float(np.median(chroma))
        p90_chroma = float(np.percentile(chroma, 90.0))
        neon_oversaturation = bool(median_chroma > 0.22 or p90_chroma > 0.26)
    else:
        median_chroma = 0.0
        p90_chroma = 0.0
        neon_oversaturation = False

    # Advisory focal contrast (upper 40% vs lower 50% of tight fg bbox)
    ys, _xs = np.nonzero(fg)
    y0, y1 = int(ys.min()), int(ys.max()) + 1
    bh = y1 - y0
    up_end = y0 + max(1, int(math.floor(bh * 0.40)))
    lo_start = y0 + int(math.floor(bh * 0.50))
    up_mask = fg[y0:up_end, :]
    lo_mask = fg[lo_start:y1, :]
    if up_mask.any() and lo_mask.any():
        up_mean = np.mean(ok_full[y0:up_end, :][up_mask], axis=0)
        lo_mean = np.mean(ok_full[lo_start:y1, :][lo_mask], axis=0)
        focal_contrast_oklab = float(np.linalg.norm(up_mean - lo_mean))
    else:
        focal_contrast_oklab = 0.0

    value_hierarchy_ok = bool((not muddy_flat) and (not confetti_noise) and (not neon_oversaturation))
    return {
        "dark_pct": round(dark_pct, 4),
        "mid_pct": round(mid_pct, 4),
        "light_pct": round(light_pct, 4),
        "max_band_pct": round(max_band_pct, 4),
        "l_span": round(l_span, 4),
        "muddy_flat": muddy_flat,
        "confetti_ratio": round(confetti_ratio, 4),
        "confetti_noise": confetti_noise,
        "median_chroma": round(median_chroma, 4),
        "p90_chroma": round(p90_chroma, 4),
        "neon_oversaturation": neon_oversaturation,
        "focal_contrast_oklab": round(focal_contrast_oklab, 4),
        "value_hierarchy_ok": value_hierarchy_ok,
    }


def _compute_silhouette_metrics(
    loaded: dict[str, Any],
    fg: np.ndarray,
) -> tuple[dict[str, Any], list[str]]:
    warnings: list[str] = []
    fg_area = int(fg.sum())
    fg_open = _open_2d_1px(fg)
    bbox_fill_2d_open, sol_open = _bbox_fill_and_solidity(fg_open)

    parts = loaded.get("parts")
    norms = loaded.get("norms_by_part")
    if parts is not None and norms is not None and len(parts) > 0:
        can_dz = float(loaded.get("canonical_dz", 1.0))
        eff_elev = float(loaded.get("elev_deg", 42.8))
        source_kind = str(loaded.get("source_kind", "vsvox"))
        vfill3d_core = _compute_vfill3d_core(parts, can_dz)

        sil_0 = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=0.0, elev_deg=eff_elev, source_kind=source_kind, silhouette_only=True
        )["alpha"]
        sil_90 = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=90.0, elev_deg=eff_elev, source_kind=source_kind, silhouette_only=True
        )["alpha"]
        sil_45 = _render_parts_canvas(
            parts, norms, can_dz, yaw_deg=45.0, elev_deg=eff_elev, source_kind=source_kind, silhouette_only=True
        )["alpha"]
        fill_0_op, _ = _bbox_fill_and_solidity(_open_2d_1px(sil_0))
        fill_90_op, _ = _bbox_fill_and_solidity(_open_2d_1px(sil_90))
        _, sol_34_op = _bbox_fill_and_solidity(_open_2d_1px(sil_45))
        cardinal_fill_op = min(fill_0_op, fill_90_op)
        brick_flagged = bool(
            (vfill3d_core > 0.88)
            or (vfill3d_core > 0.30 and cardinal_fill_op > 0.94 and sol_34_op >= 0.94)
        )
        silhouette_ok = bool((not brick_flagged) and fg_area >= 16)
        return (
            {
                "brick_detector_mode": "3d_core_plus_2d_open",
                "fg_area": fg_area,
                "vfill3d_core": round(vfill3d_core, 4),
                "cardinal_fill_op": round(cardinal_fill_op, 4),
                "sol_34_op": round(sol_34_op, 4),
                "bbox_fill_2d_open": round(bbox_fill_2d_open, 4),
                "sol_open": round(sol_open, 4),
                "brick_flagged": brick_flagged,
                "silhouette_ok": silhouette_ok,
            },
            warnings,
        )

    # 2D-only RGBA fallback
    warnings.append("3D occupancy unavailable; brick detector running in 2d_only_limited mode.")
    brick_flagged = bool(bbox_fill_2d_open > 0.92 and sol_open >= 0.94)
    silhouette_ok = bool((not brick_flagged) and fg_area >= 16)
    return (
        {
            "brick_detector_mode": "2d_only_limited",
            "fg_area": fg_area,
            "vfill3d_core": None,
            "cardinal_fill_op": None,
            "sol_34_op": None,
            "bbox_fill_2d_open": round(bbox_fill_2d_open, 4),
            "sol_open": round(sol_open, 4),
            "brick_flagged": brick_flagged,
            "silhouette_ok": silhouette_ok,
        },
        warnings,
    )


def _compute_biome_contrast_metrics(
    rgb: np.ndarray,
    fg: np.ndarray,
    biome_info: dict[str, Any],
) -> dict[str, Any]:
    ok_fg = rgb_u8_to_oklab(rgb[fg])
    c0_lab = np.asarray(biome_info["c0_oklab"], dtype=np.float32)
    c1_lab = np.asarray(biome_info["c1_oklab"], dtype=np.float32)
    d0 = np.linalg.norm(ok_fg - c0_lab[None, :], axis=-1)
    d1 = np.linalg.norm(ok_fg - c1_lab[None, :], axis=-1)
    de_w = 0.65 * d0 + 0.35 * d1
    median_de_c0 = float(np.median(d0))
    median_de_c1 = float(np.median(d1))
    weighted_de = float(np.median(de_w))
    p25_de = float(np.percentile(de_w, 25.0))
    min_ground_de = min(median_de_c0, median_de_c1)
    biome_contrast_ok = bool(weighted_de >= 0.12 and p25_de >= 0.06)
    return {
        "biome": biome_info["biome"],
        "c0_hex": biome_info["c0_hex"],
        "c1_hex": biome_info["c1_hex"],
        "median_de_c0": round(median_de_c0, 4),
        "median_de_c1": round(median_de_c1, 4),
        "weighted_de": round(weighted_de, 4),
        "p25_de": round(p25_de, 4),
        "min_ground_de": round(min_ground_de, 4),
        "biome_contrast_ok": biome_contrast_ok,
    }


def _compute_aesthetic_score(
    g1x: dict[str, Any],
    vh: dict[str, Any],
    sil: dict[str, Any],
    bc: dict[str, Any],
) -> float:
    # 1. Gameplay 1x legibility (0..25)
    s_fg = min(1.0, float(g1x["fg_1x_px"]) / 64.0) * 6.0
    s_mass = min(1.0, float(g1x["mass_retention"]) / 0.90) * 7.0
    s_cc = min(1.0, max(0.0, float(g1x["largest_cc_ratio"]) - 0.50) / 0.50) * 6.0
    s_acc = min(1.0, float(g1x["accent_px_1x"]) / 16.0) * 6.0
    g_score = s_fg + s_mass + s_cc + s_acc
    if not g1x["gameplay_1x_ok"]:
        g_score *= 0.55

    # 2. Value hierarchy (0..25, incl. advisory focal bonus)
    s_span = min(1.0, float(vh["l_span"]) / 0.45) * 10.0
    s_bal = min(1.0, max(0.0, 1.0 - max(0.0, float(vh["max_band_pct"]) - 0.60) / 0.40)) * 7.0
    s_clean = (1.0 - min(1.0, float(vh["confetti_ratio"]) / 0.75)) * 5.0
    s_focal = min(1.0, float(vh["focal_contrast_oklab"]) / 0.16) * 3.0
    v_score = s_span + s_bal + s_clean + s_focal
    if vh["muddy_flat"]:
        v_score *= 0.55
    if vh["confetti_noise"]:
        v_score *= 0.65
    if vh["neon_oversaturation"]:
        v_score *= 0.35

    # 3. Silhouette complexity (0..25)
    if sil["brick_detector_mode"] == "3d_core_plus_2d_open":
        vf = float(sil["vfill3d_core"])
        # Reward expressive volume fill roughly in [0.15, 0.72]
        s_vol = min(1.0, max(0.0, 1.0 - max(0.0, vf - 0.65) / 0.35)) * 15.0
        sol34 = float(sil["sol_34_op"])
        s_prof = min(1.0, max(0.0, 1.0 - max(0.0, sol34 - 0.80) / 0.20)) * 10.0
        sil_score = s_vol + s_prof
    else:
        bf = float(sil["bbox_fill_2d_open"])
        so = float(sil["sol_open"])
        sil_score = (
            min(1.0, max(0.0, 1.0 - max(0.0, bf - 0.65) / 0.35)) * 14.0
            + min(1.0, max(0.0, 1.0 - max(0.0, so - 0.82) / 0.18)) * 11.0
        )
    if sil["brick_flagged"] or int(sil["fg_area"]) < 16:
        sil_score *= 0.30

    # 4. Biome contrast (0..25)
    s_wde = min(1.0, float(bc["weighted_de"]) / 0.28) * 16.0
    s_p25 = min(1.0, float(bc["p25_de"]) / 0.16) * 9.0
    b_score = s_wde + s_p25
    if not bc["biome_contrast_ok"]:
        b_score *= 0.45

    return round(max(0.0, min(100.0, g_score + v_score + sil_score + b_score)), 2)


def audit_asset_aesthetics(
    source: str | Path | dict[str, Any] | np.ndarray,
    *,
    biome: str = "temperate",
    role: str = "any",
    yaw_deg: float = 45.0,
    elev_deg: float | None = None,
    compiled_bundle: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Run quantitative 4-group aesthetic audit on a `.vsvox`, `vscsg/1-2`, `vsply/1`, or transparent RGBA input."""
    biome_info = resolve_biome_ground_rgb(biome)
    norm_role = _validate_role(role)
    loaded = _load_source_for_audit(
        source,
        yaw_deg=float(yaw_deg),
        elev_deg=elev_deg,
        compiled_bundle=compiled_bundle,
    )
    rgb: np.ndarray = loaded["rgb"]
    fg: np.ndarray = loaded["alpha"]
    em_mask: np.ndarray = loaded["emissive_mask"]
    team_mask: np.ndarray = loaded["team_mask"]
    sec_part_mask: np.ndarray = loaded["secondary_part_mask"]
    aid = str(loaded["asset_id"])
    source_kind = str(loaded["source_kind"])

    fg_area = int(fg.sum())
    if fg_area == 0:
        return _empty_audit_result(aid, source_kind, biome_info, norm_role, "Empty foreground (fg_area == 0).")

    g1x = _compute_gameplay_1x_metrics(rgb, fg, em_mask, team_mask, sec_part_mask, norm_role)
    vh = _compute_value_hierarchy_metrics(rgb, fg, em_mask)
    sil, sil_warns = _compute_silhouette_metrics(loaded, fg)
    bc = _compute_biome_contrast_metrics(rgb, fg, biome_info)

    warnings: list[str] = list(sil_warns)
    repair_hints: list[str] = []

    if not g1x["gameplay_1x_ok"]:
        warnings.append(
            f"gameplay_1x_legibility failed (fg_1x={g1x['fg_1x_px']}, "
            f"ret={g1x['mass_retention']:.2f}, lcc={g1x['largest_cc_ratio']:.2f}, accent={g1x['accent_px_1x']})."
        )
        repair_hints.append(
            "Thicken silhouettes/limbs, eliminate tiny detached specks, and add high-contrast accent/team trim."
        )
    if vh["muddy_flat"]:
        warnings.append(
            f"value_hierarchy muddy/flat (l_span={vh['l_span']:.3f}, max_band={vh['max_band_pct']:.2f})."
        )
        repair_hints.append("Widen Oklab luminance separation across dark (<0.35), mid, and light (>0.68) bands.")
    if vh["confetti_noise"]:
        warnings.append(f"value_hierarchy confetti_noise high (ratio={vh['confetti_ratio']:.3f} > 0.62).")
        repair_hints.append("Consolidate single-pixel color chatter into clean material clusters.")
    if vh["neon_oversaturation"]:
        warnings.append(
            f"value_hierarchy neon_oversaturation (med_c={vh['median_chroma']:.3f}, p90_c={vh['p90_chroma']:.3f})."
        )
        repair_hints.append("Lower non-emissive chroma (<=0.22 median, <=0.26 p90) and reserve saturation for emissives.")
    if sil["brick_flagged"]:
        warnings.append(
            f"Boring Brick flagged ({sil['brick_detector_mode']}, vfill3d_core={sil['vfill3d_core']}, "
            f"cardinal_fill_op={sil['cardinal_fill_op']}, sol_34_op={sil['sol_34_op']})."
        )
        repair_hints.append("Break up boxy massing with chamfers, bevels, overhangs, recessed vents, or articulated sub-parts.")
    if fg_area < 16:
        warnings.append(f"Foreground area too small ({fg_area} < 16 px).")
        repair_hints.append("Increase asset voxel dimensions or camera fill.")
    if not bc["biome_contrast_ok"]:
        warnings.append(
            f"biome_contrast_de low vs {biome_info['biome']} "
            f"(weighted_de={bc['weighted_de']:.3f}, p25_de={bc['p25_de']:.3f})."
        )
        repair_hints.append(
            f"Shift primary hull luminance/hue away from {biome_info['biome']} ground ({biome_info['c0_hex']}/{biome_info['c1_hex']})."
        )

    score = _compute_aesthetic_score(g1x, vh, sil, bc)
    ok = bool(
        g1x["gameplay_1x_ok"]
        and vh["value_hierarchy_ok"]
        and sil["silhouette_ok"]
        and bc["biome_contrast_ok"]
    )
    return {
        "ok": ok,
        "asset_id": aid,
        "source_kind": source_kind,
        "biome": biome_info["biome"],
        "biome_parity_scope": biome_info["parity_scope"],
        "role": norm_role,
        "aesthetic_score": score,
        "gameplay_1x_legibility": g1x,
        "value_hierarchy": vh,
        "silhouette_complexity": sil,
        "biome_contrast_de": bc,
        "warnings": warnings,
        "repair_hints": repair_hints,
        "summary": {
            "ok": ok,
            "score": score,
            "biome": biome_info["biome"],
            "fg_1x_px": g1x["fg_1x_px"],
            "l_span": vh["l_span"],
            "brick": bool(sil["brick_flagged"]),
            "neon": bool(vh["neon_oversaturation"]),
            "biome_de": bc["weighted_de"],
            "p25_de": bc["p25_de"],
        },
    }


def _extract_candidate_entry(cand: Any, idx: int) -> tuple[str, str, Any]:
    """Return `(cand_id, label, raw_source)` for a tournament candidate."""
    default_label = _PANEL_LABELS[idx] if idx < len(_PANEL_LABELS) else f"C{idx + 1}"
    if isinstance(cand, dict):
        if any(k in cand for k in ("source", "spec", "path")) and "schema" not in cand:
            raw = cand.get("source")
            if raw is None:
                raw = cand.get("spec")
            if raw is None:
                raw = cand.get("path")
            cid = str(cand.get("id") or cand.get("asset_id") or f"cand_{idx + 1}")
            lbl = str(cand.get("label") or default_label)
            return cid, lbl, raw
        cid = str(cand.get("asset_id") or f"cand_{idx + 1}")
        return cid, default_label, cand
    if isinstance(cand, (str, Path)):
        p = Path(cand)
        return p.stem or f"cand_{idx + 1}", default_label, cand
    return f"cand_{idx + 1}", default_label, cand


def _peek_candidate_kind(raw: Any) -> str | None:
    """Return `'vfx'`, `'asset'`, or `None` if uninspectable."""
    if isinstance(raw, np.ndarray):
        return "asset"
    if isinstance(raw, dict):
        return "vfx" if str(raw.get("schema") or "") == engine_vfx.VFX_SCHEMA else "asset"
    if isinstance(raw, (str, Path)):
        p = Path(raw).expanduser()
        ext = p.suffix.lower()
        if ext in (".vsvox", ".png"):
            return "asset"
        if ext == ".json" and p.is_file():
            try:
                data = json.loads(p.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    return "vfx" if str(data.get("schema") or "") == engine_vfx.VFX_SCHEMA else "asset"
            except Exception:
                return None
    return None


def _compute_vfx_climax_time(compiled: dict[str, Any]) -> float:
    nodes: list[dict[str, Any]] = compiled.get("nodes") or []
    is_loop = bool(compiled.get("loop", False))
    if is_loop:
        period = float(compiled.get("loop_period_s") or engine_vfx._compute_total_duration(nodes))
        return max(0.0, 0.35 * period)
    vis_nodes = [n for n in nodes if n.get("kind") not in ("light_pulse", "decal_scorch")] or nodes
    if not vis_nodes:
        return 0.0
    cand_ts: list[float] = []
    for n in vis_nodes:
        env = n.get("envelope") or {}
        ap = float(env.get("appear_s", 0.0))
        cl = float(env.get("climax_s", ap))
        cand_ts.append(0.5 * (ap + cl))
        cand_ts.append(cl)
    best_t = cand_ts[0]
    best_w = -1.0
    for ts in cand_ts:
        w = 0.0
        for n in vis_nodes:
            env = n.get("envelope") or {}
            if float(env.get("start_s", 0.0)) <= ts <= float(env.get("dissipate_s", 0.0)):
                w += max(1.0, float(n.get("count", 1)))
        if w > best_w:
            best_w = w
            best_t = ts
    return max(0.0, best_t)


def _evaluate_vfx_candidate(
    raw: Any,
    biome_info: dict[str, Any],
) -> tuple[dict[str, Any], np.ndarray]:
    if isinstance(raw, (str, Path)):
        spec = json.loads(Path(raw).expanduser().resolve().read_text(encoding="utf-8"))
    elif isinstance(raw, dict):
        spec = raw
    else:
        raise ValueError(f"Unsupported VFX candidate source: {type(raw).__name__}")
    if not isinstance(spec, dict) or str(spec.get("schema") or "") != engine_vfx.VFX_SCHEMA:
        raise ValueError("Expected a vsvfx/1 JSON object")

    compiled, rep = engine_vfx.compile_vfx_tree(spec)
    if compiled is None or not bool(rep.get("ok", False)):
        errs = "; ".join(str(e) for e in (rep.get("errors") or ["compile_vfx_tree failed"]))
        raise ValueError(errs)

    vqa = engine_vfx.audit_vfx_visual_qa(compiled, cell_px=64)
    t_peak = _compute_vfx_climax_time(compiled)
    rgb, mask, light, _prims = engine_vfx._render_frame_dual(compiled, t_peak, 64)
    c0_rgb = biome_info["c0_rgb"]
    comp = engine_vfx._composite_glow_on_bg(c0_rgb, rgb, mask, light)

    # Climax contrast over biome c0 ground
    c0_lab = np.asarray(biome_info["c0_oklab"], dtype=np.float32)
    fg_or_glow = mask | (light.max(axis=-1) > 12)
    if fg_or_glow.any():
        ok_px = rgb_u8_to_oklab(comp[fg_or_glow])
        climax_de = float(np.median(np.linalg.norm(ok_px - c0_lab[None, :], axis=-1)))
    else:
        climax_de = 0.0

    degraded = bool(rep.get("degraded", False))
    score = (
        (20.0 - (10.0 if degraded else 0.0))
        + (25.0 if vqa.get("clip_ok") else 0.0)
        + (20.0 if vqa.get("climax_nonempty_ok") else 0.0)
        + (
            20.0
            if (vqa.get("end_empty_ok") is not False and vqa.get("loop_seam_ok") is not False)
            else 0.0
        )
        + min(15.0, (climax_de / 0.30) * 15.0)
    )
    ok = bool(vqa.get("ok", False)) and climax_de >= 0.12
    metrics = {
        "ok": ok,
        "score": round(max(0.0, min(100.0, score)), 2),
        "visual_qa": vqa,
        "climax_de": round(climax_de, 4),
        "degraded": degraded,
        "t_peak_s": round(t_peak, 4),
    }
    return metrics, comp


def _composite_asset_preview(
    loaded: dict[str, Any],
    c0_rgb: tuple[int, int, int],
) -> np.ndarray:
    rgb = loaded["rgb"]
    fg = loaded["alpha"]
    out = np.empty_like(rgb, dtype=np.uint8)
    out[:, :] = c0_rgb
    if fg.any():
        out[fg] = rgb[fg]
    return out


def _make_invalid_panel(size_hw: tuple[int, int]) -> np.ndarray:
    h, w = max(24, int(size_hw[0])), max(24, int(size_hw[1]))
    im = Image.new("RGB", (w, h), (38, 16, 18))
    draw = ImageDraw.Draw(im)
    try:
        draw.rectangle([1, 1, w - 2, h - 2], outline=(220, 68, 68), width=2)
        draw.line([4, 4, w - 5, h - 5], fill=(160, 40, 40), width=1)
        draw.line([w - 5, 4, 4, h - 5], fill=(160, 40, 40), width=1)
        arr = np.asarray(im, dtype=np.uint8).copy()
    finally:
        im.close()
    return arr


def _choose_grid_and_scale(
    n_cands: int,
    base_w: int,
    base_h: int,
    *,
    pad: int = 8,
    hdr_h: int = 18,
    max_dim: int = MAX_VISION_DIM,
) -> tuple[int, int, int]:
    """Return `(rows, cols, scale)` guaranteeing strip longest edge `<= max_dim`."""
    single_w4 = n_cands * (base_w * 4) + (n_cands + 1) * pad
    if n_cands >= 4 and single_w4 > max_dim:
        cols = int(math.ceil(n_cands / 2.0))
        rows = 2
    else:
        cols = n_cands
        rows = 1

    for scale in (4, 3, 2, 1):
        cw = max(84, base_w * scale)
        ch = max(base_h * scale, 24)
        tw = cols * cw + (cols + 1) * pad
        th = rows * (hdr_h + ch) + (rows + 1) * pad
        if max(tw, th) <= max_dim:
            return rows, cols, scale
    return rows, cols, 1


def render_candidate_tournament(
    candidates: Sequence[Any],
    out_path: str | Path,
    *,
    biome: str = "temperate",
    role: str = "any",
    yaw_deg: float = 45.0,
    elev_deg: float | None = None,
    report_path: str | Path | None = None,
) -> dict[str, Any]:
    """Evaluate `2..5` homogeneous candidates and render a Vision-safe (`<= 1536 px`) tournament strip."""
    cands = list(candidates)
    if len(cands) < 2 or len(cands) > 5:
        raise ValueError(f"Tournament requires 2..5 candidates, got {len(cands)}")

    biome_info = resolve_biome_ground_rgb(biome)
    norm_role = _validate_role(role)
    c0_rgb: tuple[int, int, int] = biome_info["c0_rgb"]

    entries: list[tuple[str, str, Any]] = [
        _extract_candidate_entry(c, i) for i, c in enumerate(cands)
    ]

    # Enforce homogeneous kind (no mixing vsvfx/1 with 3D/RGBA assets)
    detected_kinds: set[str] = set()
    for _, _, raw in entries:
        k = _peek_candidate_kind(raw)
        if k is not None:
            detected_kinds.add(k)
    if "vfx" in detected_kinds and "asset" in detected_kinds:
        raise ValueError("Tournament candidates must be homogeneous: cannot mix vsvfx/1 with 3D/RGBA assets")
    kind = "vfx" if "vfx" in detected_kinds else "asset"

    results: list[dict[str, Any]] = []
    previews: list[np.ndarray | None] = []
    valid_count = 0

    for idx, (cid, lbl, raw) in enumerate(entries):
        try:
            if kind == "vfx":
                v_metrics, prev = _evaluate_vfx_candidate(raw, biome_info)
                results.append(
                    {
                        "index": idx,
                        "id": cid,
                        "label": lbl,
                        "valid": True,
                        "ok": bool(v_metrics["ok"]),
                        "score": float(v_metrics["score"]),
                        "error": None,
                        "metrics": v_metrics,
                    }
                )
                previews.append(prev)
                valid_count += 1
            else:
                loaded = _load_source_for_audit(
                    raw, yaw_deg=float(yaw_deg), elev_deg=elev_deg, compiled_bundle=None
                )
                audit = audit_asset_aesthetics(
                    raw, biome=biome_info["biome"], role=norm_role, yaw_deg=float(yaw_deg), elev_deg=elev_deg
                )
                prev = _composite_asset_preview(loaded, c0_rgb)
                results.append(
                    {
                        "index": idx,
                        "id": cid,
                        "label": lbl,
                        "valid": True,
                        "ok": bool(audit["ok"]),
                        "score": float(audit["aesthetic_score"]),
                        "error": None,
                        "audit": audit,
                    }
                )
                previews.append(prev)
                valid_count += 1
        except Exception as exc:
            results.append(
                {
                    "index": idx,
                    "id": cid,
                    "label": lbl,
                    "valid": False,
                    "ok": False,
                    "score": -1.0,
                    "error": str(exc),
                }
            )
            previews.append(None)

    if valid_count == 0:
        errs = "; ".join(f"{r['label']}: {r['error']}" for r in results)
        raise ValueError(f"Tournament has 0 valid candidates ({errs})")

    # Compute uniform base panel dimensions from valid previews
    max_h = max(int(p.shape[0]) for p in previews if p is not None)
    max_w = max(int(p.shape[1]) for p in previews if p is not None)
    base_h = max(24, max_h)
    base_w = max(24, max_w)

    pad, hdr_h = 8, 18
    rows, cols, scale = _choose_grid_and_scale(len(entries), base_w, base_h, pad=pad, hdr_h=hdr_h)

    # Cap base cell size if even scale=1 exceeds MAX_VISION_DIM
    max_cell_w = max(24, (MAX_VISION_DIM - (cols + 1) * pad) // max(1, cols))
    max_cell_h = max(24, (MAX_VISION_DIM - (rows + 1) * pad - rows * hdr_h) // max(1, rows))
    draw_w = min(base_w * scale, max_cell_w)
    draw_h = min(base_h * scale, max_cell_h)
    cell_w = max(84, draw_w)
    cell_h = max(24, draw_h)

    rankings = sorted(
        results,
        key=lambda r: (
            1 if r["valid"] else 0,
            1 if r["ok"] else 0,
            round(float(r["score"]), 4),
            -int(r["index"]),
        ),
        reverse=True,
    )
    winner = rankings[0]

    strip_w = cols * cell_w + (cols + 1) * pad
    strip_h = rows * (hdr_h + cell_h) + (rows + 1) * pad

    strip_path = Path(out_path).expanduser().resolve()
    rep_path = (
        Path(report_path).expanduser().resolve()
        if report_path is not None
        else strip_path.parent / "tournament_report.json"
    )

    canvas = Image.new("RGB", (strip_w, strip_h), (14, 17, 22))
    try:
        draw = ImageDraw.Draw(canvas)
        for i, res in enumerate(results):
            r_idx = i // cols
            c_idx = i % cols
            ox = pad + c_idx * (cell_w + pad)
            oy = pad + r_idx * (hdr_h + cell_h + pad)
            is_winner = res["index"] == winner["index"]
            if not res["valid"]:
                header = f"{res['label']} [INVALID]"
                h_col = (240, 100, 100)
                panel_arr = _make_invalid_panel((cell_h, cell_w))
            else:
                star = "*" if is_winner else ""
                header = f"{star}{res['label']} {res['score']:.1f}"
                h_col = (120, 240, 150) if is_winner else (215, 225, 238)
                src_arr = previews[i]
                assert src_arr is not None
                panel_im = Image.fromarray(src_arr, mode="RGB")
                try:
                    # Aspect-preserving NEAREST fit into (cell_w, cell_h)
                    sh, sw = src_arr.shape[:2]
                    fit_s = min(float(cell_w) / max(1.0, float(sw)), float(cell_h) / max(1.0, float(sh)))
                    if scale > 1:
                        fit_s = min(fit_s, float(scale))
                    tw = max(1, min(cell_w, int(round(sw * fit_s))))
                    th = max(1, min(cell_h, int(round(sh * fit_s))))
                    resized = panel_im.resize((tw, th), Image.Resampling.NEAREST)
                    try:
                        bg_im = Image.new("RGB", (cell_w, cell_h), c0_rgb)
                        try:
                            bg_im.paste(resized, ((cell_w - tw) // 2, (cell_h - th) // 2))
                            panel_arr = np.asarray(bg_im, dtype=np.uint8).copy()
                        finally:
                            bg_im.close()
                    finally:
                        resized.close()
                finally:
                    panel_im.close()

            draw.text((ox, oy + 2), header, fill=h_col)
            p_im = Image.fromarray(panel_arr, mode="RGB")
            try:
                canvas.paste(p_im, (ox, oy + hdr_h))
            finally:
                p_im.close()
            if is_winner:
                draw.rectangle(
                    [ox - 1, oy + hdr_h - 1, ox + cell_w, oy + hdr_h + cell_h],
                    outline=(120, 240, 150),
                    width=1,
                )
        _atomic_save_png(strip_path, canvas)
    finally:
        canvas.close()

    report: dict[str, Any] = {
        "schema": TOURNAMENT_SCHEMA,
        "kind": kind,
        "biome": biome_info["biome"],
        "biome_parity_scope": biome_info["parity_scope"],
        "role": norm_role,
        "preview_scale": scale,
        "grid_layout": {"rows": rows, "cols": cols},
        "strip_size": [strip_w, strip_h],
        "winner_label": winner["label"],
        "winner_id": winner["id"],
        "winner_index": int(winner["index"]),
        "strip_path": str(strip_path),
        "report_path": str(rep_path),
        "rankings": [
            {
                "rank": rank_i + 1,
                "index": int(r["index"]),
                "id": r["id"],
                "label": r["label"],
                "valid": bool(r["valid"]),
                "ok": bool(r["ok"]),
                "score": float(r["score"]),
                "error": r["error"],
                **({"audit": r["audit"]} if "audit" in r else {}),
                **({"metrics": r["metrics"]} if "metrics" in r else {}),
            }
            for rank_i, r in enumerate(rankings)
        ],
    }
    _atomic_write_json(rep_path, report)
    return report
