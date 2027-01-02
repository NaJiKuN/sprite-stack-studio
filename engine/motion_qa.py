"""Infantry Motion QA, Sidecar Manifest Enrichment, and LLM Token-Saver Renderers.

Pure Python stdlib + NumPy + Pillow only (zero new dependencies).
Persists extended motion metadata in `<asset>.vsvox.json["motion_meta"]` while keeping
`engine/vsvox.py` completely frozen (`0 B` diff).
"""

from __future__ import annotations

import copy
import hashlib
import json
import math
import os
import re
import statistics
import tempfile
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw

from .csg_voxel import (
    CompiledCsgPart,
    pack_voxel_keys_i64,
    resolve_part_world_transforms,
    unpack_voxel_keys_i64,
)
from .inverse_ref import (
    _erode4_2d,
    camera_basis_vs,
    render_parts_orthographic_dda,
)
from .ply_dsl import get_repair_hint
from .spritesheet_exporter import vsvox_decoded_to_compiled_parts
from .vsvox import decode_vsvox

NAMED_VIEWS: dict[str, float] = {
    "front": 0.0,
    "iso_fr": 45.0,
    "right": 90.0,
    "iso_br": 135.0,
    "back": 180.0,
    "iso_bl": 225.0,
    "left": 270.0,
    "iso_fl": 315.0,
}

_SAFE_FILE_RE = re.compile(r"[^A-Za-z0-9._-]+")


def _safe_name(value: str, default: str = "item") -> str:
    s = _SAFE_FILE_RE.sub("_", str(value or "").strip()).strip("._-")
    return s[:96] or default


def _json_safe(obj: Any) -> Any:
    if obj is None or isinstance(obj, (bool, str, int)):
        return obj
    if isinstance(obj, float):
        return obj if math.isfinite(obj) else 0.0
    if isinstance(obj, (np.bool_,)):
        return bool(obj)
    if isinstance(obj, (np.integer,)):
        return int(obj)
    if isinstance(obj, (np.floating,)):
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
    try:
        with os.fdopen(fd, "wb") as fh:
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


def _manifest_path_for(vsvox_path: str | Path) -> Path:
    vp = Path(vsvox_path)
    return vp.parent / f"{vp.name}.json"


def _make_diag(
    code: str,
    message: str,
    *,
    severity: str = "warning",
    **extra: Any,
) -> dict[str, Any]:
    d: dict[str, Any] = {
        "code": code,
        "severity": severity,
        "message": message,
        "repair_hint": get_repair_hint(code),
    }
    d.update(extra)
    return d


def _is_compiled_bundle(obj: Any) -> bool:
    if not isinstance(obj, dict):
        return False
    parts = obj.get("parts")
    if not isinstance(parts, list):
        return False
    return len(parts) == 0 or isinstance(parts[0], CompiledCsgPart)


def _total_frames_from_parts_and_clips(
    parts: list[CompiledCsgPart],
    clips_meta: list[dict[str, Any]],
) -> int:
    n = 1
    for cp in parts:
        n = max(n, 1 + len(cp.extra_frames))
    for c in clips_meta:
        n = max(n, int(c.get("start", 0)) + int(c.get("count", 0)))
    return n


def _extract_bundle_parts_at_frame(
    parts: list[CompiledCsgPart],
    frame_idx: int,
    canonical_dz: float,
    attach_deltas: list[dict[str, Any]] | None = None,
) -> list[CompiledCsgPart]:
    """Return world-resolved `CompiledCsgPart` views for `frame_idx` from a compiled CSG bundle."""
    att_map: dict[tuple[int, int], tuple[float, float, float]] = {}
    for ad in attach_deltas or []:
        att_map[(int(ad.get("part_idx", -1)), int(ad.get("parent_frame_idx", 0)))] = tuple(
            float(v) for v in (ad.get("delta_xyz") or (0.0, 0.0, 0.0))[:3]
        )

    can_dz = max(1e-5, float(canonical_dz))
    out: list[CompiledCsgPart] = []
    for pi, cp in enumerate(parts):
        fc = 1 + len(cp.extra_frames)
        p_fi = (int(frame_idx) % fc) if fc > 1 else 0
        if p_fi == 0:
            occ = cp.occ
            rgb = cp.rgb
            albedo_ao = cp.albedo_ao_rgb
            team = cp.team_mask
            em = cp.emissive_mask
            mat = cp.material_ids
            ot_ids = cp.op_tag_ids
            ot_names = cp.op_tag_names
        else:
            ef = cp.extra_frames[p_fi - 1]
            occ = ef["occ"]
            rgb = ef["rgb"]
            albedo_ao = ef.get("albedo_ao_rgb")
            team = ef.get("team_mask", cp.team_mask)
            em = ef.get("emissive_mask", cp.emissive_mask)
            mat = ef.get("material_ids", cp.material_ids)
            ot_ids = ef.get("op_tag_ids", cp.op_tag_ids)
            ot_names = ef.get("op_tag_names", cp.op_tag_names)

        ax, ay, az = cp.attach_xyz
        if 0 <= cp.parent_idx < len(parts):
            par_fc = 1 + len(parts[cp.parent_idx].extra_frames)
            par_fi = (int(frame_idx) % par_fc) if par_fc > 1 else 0
            dxyz = att_map.get((pi, par_fi))
            if dxyz is not None:
                ax += dxyz[0]
                ay += dxyz[1]
                az += dxyz[2] / can_dz

        out.append(
            CompiledCsgPart(
                part_id=cp.part_id,
                parent_id=cp.parent_id,
                parent_idx=cp.parent_idx,
                occ=occ,
                rgb=rgb,
                albedo_ao_rgb=albedo_ao,
                color_tag_ids=cp.color_tag_ids,
                color_tag_names=list(cp.color_tag_names),
                team_mask=team,
                emissive_mask=em,
                material_ids=mat,
                pivot_xyz=cp.pivot_xyz,
                attach_xyz=(ax, ay, az),
                attach_mode=cp.attach_mode,
                base_yaw_deg=cp.base_yaw_deg,
                mirror_x=cp.mirror_x,
                caster_layer_default=cp.caster_layer_default,
                floating_components=cp.floating_components,
                motion=dict(cp.motion),
                recoil=dict(cp.recoil),
                extra_frames=[],
                op_tag_ids=ot_ids,
                op_tag_names=list(ot_names or []),
            )
        )
    resolve_part_world_transforms(out, canonical_dz=can_dz)
    return out


class _MotionSource:
    """Unified read-only adapter over either a `compiled_bundle` dict or a `.vsvox` path."""

    def __init__(self, source_or_bundle: Any, motion_meta: dict[str, Any] | None = None) -> None:
        self.dec: dict[str, Any] | None = None
        self.bundle: dict[str, Any] | None = None
        self._frame_cache: dict[int, list[CompiledCsgPart]] = {}

        if _is_compiled_bundle(source_or_bundle):
            b = source_or_bundle
            self.bundle = b
            self.asset_id = str(b.get("asset_id") or "asset")
            self.canonical_dz = float(b.get("canonical_dz", 1.0))
            self.default_elev_deg = float(b.get("default_elev_deg", 42.8))
            self.attach_deltas = list(b.get("attach_deltas") or [])
            self.sockets = list(b.get("sockets") or [])
            mm = motion_meta if isinstance(motion_meta, dict) else (b.get("motion_meta") if isinstance(b.get("motion_meta"), dict) else {})
            self.clips_meta = list(mm.get("clips") if mm.get("clips") is not None else (b.get("clips") or []))
            self.bones = dict(mm.get("bones") or {})
            self.ik = list(mm.get("ik") or [])
            self.rig_frames = list(mm.get("rig_frames") or [])
            self.review = copy.deepcopy(mm.get("review") if mm.get("review") is not None else b.get("review"))
            self.parts_f0: list[CompiledCsgPart] = list(b.get("parts") or [])
            self.total_frames = _total_frames_from_parts_and_clips(self.parts_f0, self.clips_meta)
        else:
            vp = Path(source_or_bundle).expanduser().resolve()
            dec = decode_vsvox(vp.read_bytes())
            self.dec = dec
            self.asset_id = vp.stem
            self.canonical_dz = float(dec.get("canonical_dz", 1.0))
            self.default_elev_deg = float(dec.get("default_elev_deg", 42.8))
            self.attach_deltas = list(dec.get("attach_deltas") or [])
            self.sockets = list(dec.get("sockets") or [])
            mm = motion_meta if isinstance(motion_meta, dict) else (load_vsvox_motion_meta(vp) or {})
            self.clips_meta = list(mm.get("clips") if mm.get("clips") is not None else (dec.get("clips") or []))
            self.bones = dict(mm.get("bones") or {})
            self.ik = list(mm.get("ik") or [])
            self.rig_frames = list(mm.get("rig_frames") or [])
            self.review = copy.deepcopy(mm.get("review"))
            self.parts_f0, _ = vsvox_decoded_to_compiled_parts(dec, frame_idx=0)
            self._frame_cache[0] = self.parts_f0
            max_fc = max((int(p.get("frame_count", 1)) for p in dec.get("parts") or []), default=1)
            for c in self.clips_meta:
                max_fc = max(max_fc, int(c.get("start", 0)) + int(c.get("count", 0)))
            self.total_frames = max(1, max_fc)

    def parts_at(self, frame_idx: int) -> list[CompiledCsgPart]:
        fi = max(0, int(frame_idx))
        cached = self._frame_cache.get(fi)
        if cached is not None:
            return cached
        if self.bundle is not None:
            pts = _extract_bundle_parts_at_frame(self.parts_f0, fi, self.canonical_dz, self.attach_deltas)
        else:
            assert self.dec is not None
            pts, _ = vsvox_decoded_to_compiled_parts(self.dec, frame_idx=fi)
        self._frame_cache[fi] = pts
        return pts

    def all_parts_by_frame(self) -> dict[int, list[CompiledCsgPart]]:
        return {fi: self.parts_at(fi) for fi in range(self.total_frames)}


def _parts_world_bounds_points(parts: list[CompiledCsgPart], canonical_dz: float) -> np.ndarray:
    """Return `(N, 3)` float64 world voxel centers across all occupied voxels of `parts`."""
    chunks: list[np.ndarray] = []
    for cp in parts:
        if not cp.occ.any():
            continue
        cz, cy, cx = np.nonzero(cp.occ)
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * canonical_dz
        wx = cp.world_pos_vs[0] + cw * lx - sw * ly
        wy = cp.world_pos_vs[1] + sw * lx + cw * ly
        wz = cp.world_pos_vs[2] + lz
        chunks.append(np.stack((wx, wy, wz), axis=-1))
    if not chunks:
        return np.zeros((0, 3), dtype=np.float64)
    return np.concatenate(chunks, axis=0)


def _compute_canvas_for_points(
    pts_w: np.ndarray,
    yaw_deg: float,
    elev_deg: float,
    *,
    pad: int = 4,
    min_size: int = 16,
) -> tuple[tuple[int, int], tuple[float, float]]:
    if pts_w.shape[0] == 0:
        return ((min_size, min_size), (float(min_size) * 0.5, float(min_size) * 0.5))
    cb = camera_basis_vs(yaw_deg, elev_deg)
    sx = pts_w @ cb["right"]
    sy = pts_w @ cb["up"]
    cx_px = float(math.ceil(-float(sx.min()) + pad))
    cy_px = float(math.ceil(float(sy.max()) + pad))
    W = max(min_size, int(math.ceil(cx_px + float(sx.max()) + pad)))
    H = max(min_size, int(math.ceil(cy_px - float(sy.min()) + pad)))
    return ((H, W), (cx_px, cy_px))


def _project_world_point(
    pt_xyz: list[float] | tuple[float, float, float] | np.ndarray,
    cb: dict[str, Any],
    screen_center_xy: tuple[float, float],
    canonical_dz: float = 1.0,
) -> tuple[float, float]:
    p = np.array([float(pt_xyz[0]), float(pt_xyz[1]), float(pt_xyz[2]) * canonical_dz], dtype=np.float64)
    sx = float(screen_center_xy[0] + float(np.dot(p, cb["right"])))
    sy = float(screen_center_xy[1] - float(np.dot(p, cb["up"])))
    return (sx, sy)


# ---------------------------------------------------------------------------
# 1 & 2. Sidecar `.vsvox.json["motion_meta"]` Persistence
# ---------------------------------------------------------------------------


def load_vsvox_motion_meta(vsvox_path: str | Path) -> dict[str, Any] | None:
    """Safely load `motion_meta` from `<vsvox_path>.json` if present and valid."""
    vp = Path(vsvox_path)
    if vp.suffix.lower() != ".vsvox":
        return None
    mp = _manifest_path_for(vp)
    if not mp.is_file():
        return None
    try:
        data = json.loads(mp.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    mm = data.get("motion_meta") if isinstance(data, dict) else None
    return mm if isinstance(mm, dict) else None


def enrich_vsvox_manifest_with_motion_meta(
    vsvox_path: str | Path,
    compiled_bundle: dict[str, Any],
    *,
    ground_speed: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Attach additive `"motion_meta"` to `<vsvox_path>.json` while keeping `vsvox-manifest/1` keys untouched."""
    vp = Path(vsvox_path)
    mp = _manifest_path_for(vp)
    manifest = json.loads(mp.read_text(encoding="utf-8"))

    mm = compiled_bundle.get("motion_meta") if isinstance(compiled_bundle.get("motion_meta"), dict) else {}
    clips_meta = list(mm.get("clips") if mm.get("clips") is not None else (compiled_bundle.get("clips") or []))
    bones = dict(mm.get("bones") or {})
    ik = list(mm.get("ik") or [])
    rig_frames = list(mm.get("rig_frames") or [])
    review = copy.deepcopy(mm.get("review") if mm.get("review") is not None else compiled_bundle.get("review"))
    can_dz = float(compiled_bundle.get("canonical_dz", 1.0))
    elev_deg = float(compiled_bundle.get("default_elev_deg", 42.8))

    gs = ground_speed
    if gs is None:
        parts_by_frame: dict[int, list[CompiledCsgPart]] | None = None
        if not rig_frames and _is_compiled_bundle(compiled_bundle) and clips_meta:
            src = _MotionSource(compiled_bundle)
            parts_by_frame = src.all_parts_by_frame()
        gs = compute_ground_speed(
            rig_frames,
            clips_meta,
            canonical_dz=can_dz,
            elev_deg=elev_deg,
            parts_by_frame=parts_by_frame,
        )

    manifest["motion_meta"] = _json_safe(
        {
            "clips": clips_meta,
            "bones": bones,
            "ik": ik,
            "rig_frames": rig_frames,
            "ground_speed": gs,
            "review": review,
        }
    )
    _atomic_write_json(mp, manifest)
    return manifest


# ---------------------------------------------------------------------------
# 3. Ground Speed Metric (Rig IK primary + Voxel Foot Fallback)
# ---------------------------------------------------------------------------


def _track_side(name: str) -> str:
    low = name.lower()
    if low.endswith("_l") or "left" in low or "_l_" in low:
        return "l"
    if low.endswith("_r") or "right" in low or "_r_" in low:
        return "r"
    return "c"


def _is_finite_real(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(float(val))


def _parse_point3(raw: Any) -> tuple[float, float, float] | None:
    if not isinstance(raw, (list, tuple)) or len(raw) < 3:
        return None
    if not (_is_finite_real(raw[0]) and _is_finite_real(raw[1]) and _is_finite_real(raw[2])):
        return None
    return (float(raw[0]), float(raw[1]), float(raw[2]))


def _discover_foot_tracks(
    rig_frames: list[dict[str, Any]],
    foot_bones: list[str] | None = None,
) -> dict[str, dict[int, tuple[float, float, float]]]:
    """Return `{track_name: {global_frame_idx: (x, y, z)}}` from `ik_solved` or `bone_world_pos`."""
    ik_tracks: dict[str, dict[int, tuple[float, float, float]]] = {}
    bone_tracks: dict[str, dict[int, tuple[float, float, float]]] = {}
    explicit_set = {str(b) for b in foot_bones} if foot_bones else None

    for fi, rf in enumerate(rig_frames):
        if not isinstance(rf, dict):
            continue
        ik_s = rf.get("ik_solved") or {}
        if isinstance(ik_s, dict):
            for key, entry in ik_s.items():
                klow = str(key).lower()
                if ("leg" in klow or "foot" in klow) and isinstance(entry, dict):
                    pt = _parse_point3(entry.get("end"))
                    if pt is not None:
                        ik_tracks.setdefault(str(key), {})[fi] = pt
        bwp = rf.get("bone_world_pos") or {}
        if isinstance(bwp, dict):
            for key, pos in bwp.items():
                ks = str(key)
                klow = ks.lower()
                match = (
                    (explicit_set is not None and ks in explicit_set)
                    or (explicit_set is None and (klow in ("foot_l", "foot_r") or "foot" in klow))
                )
                if match:
                    pt = _parse_point3(pos)
                    if pt is not None:
                        bone_tracks.setdefault(ks, {})[fi] = pt

    if explicit_set is not None and bone_tracks:
        return bone_tracks
    if ik_tracks:
        return ik_tracks
    return bone_tracks


def _fallback_voxel_foot_tracks(
    parts_by_frame: dict[int, list[Any]],
    canonical_dz: float,
) -> dict[str, dict[int, tuple[float, float, float]]]:
    """Extract left (`x < 0`) and right (`x >= 0`) bottom-slice (`z in [0, 2]`) voxel centroids."""
    tracks: dict[str, dict[int, tuple[float, float, float]]] = {"foot_l": {}, "foot_r": {}}
    for fi, parts in parts_by_frame.items():
        if not parts:
            continue
        pts = _parts_world_bounds_points(parts, canonical_dz)
        if pts.shape[0] == 0:
            continue
        # Bottom slice z in [0, 2] (small float tolerance for voxel centers)
        bm = (pts[:, 2] >= -0.5) & (pts[:, 2] <= 2.5)
        if not bm.any():
            z0 = float(pts[:, 2].min())
            bm = pts[:, 2] <= z0 + 2.0
        sub = pts[bm]
        lm = sub[:, 0] < 0.0
        rm = sub[:, 0] >= 0.0
        if lm.any():
            c = sub[lm].mean(axis=0)
            tracks["foot_l"][int(fi)] = (float(c[0]), float(c[1]), float(c[2]))
        if rm.any():
            c = sub[rm].mean(axis=0)
            tracks["foot_r"][int(fi)] = (float(c[0]), float(c[1]), float(c[2]))
    return {k: v for k, v in tracks.items() if v}


def compute_ground_speed(
    rig_frames: list[dict[str, Any]] | None,
    clips_meta: list[dict[str, Any]] | None,
    *,
    canonical_dz: float = 1.0,
    elev_deg: float = 42.8,
    foot_bones: list[str] | None = None,
    ground_tol: float = 0.5,
    parts_by_frame: dict[int, list[Any]] | None = None,
) -> dict[str, dict[str, Any]]:
    """Measure horizontal grounded foot speed (`vox_per_s`, `px_per_s`, `px_per_s_iso_y`, `uneven`) per clip."""
    clips = list(clips_meta or [])
    if not clips:
        return {}

    rframes = list(rig_frames or [])
    tracks = _discover_foot_tracks(rframes, foot_bones=foot_bones) if rframes else {}
    source = "rig_ik"
    if not tracks and parts_by_frame:
        tracks = _fallback_voxel_foot_tracks(parts_by_frame, canonical_dz)
        source = "voxel_foot_fallback"

    tol_f = float(ground_tol) if _is_finite_real(ground_tol) and float(ground_tol) >= 0.0 else 0.5
    elev_f = float(elev_deg) if _is_finite_real(elev_deg) else 42.8
    sin_elev = math.sin(math.radians(elev_f))
    out: dict[str, dict[str, Any]] = {}

    for c in clips:
        if not isinstance(c, dict):
            continue
        cid = str(c.get("id", ""))
        start_raw = c.get("start", 0)
        count_raw = c.get("count", 0)
        fps_raw = c.get("fps", 0.0)
        start = int(start_raw) if _is_finite_real(start_raw) else 0
        count = int(count_raw) if _is_finite_real(count_raw) else 0
        fps = float(fps_raw) if _is_finite_real(fps_raw) else 0.0
        loop = bool(c.get("loop", True))

        if not cid or count < 2 or not (math.isfinite(fps) and fps > 0.0) or not tracks:
            if cid:
                out[cid] = {
                    "vox_per_s": 0.0,
                    "px_per_s": 0.0,
                    "px_per_s_iso_y": 0.0,
                    "uneven": 0.0,
                    "stride_samples": 0,
                    "source": source,
                    "warning_flagged": False,
                }
            continue

        base_dur_ms = 1000.0 / fps
        raw_durs = c.get("durations_ms")
        if isinstance(raw_durs, list) and len(raw_durs) == count:
            dur_ms = [
                float(x) if (_is_finite_real(x) and float(x) > 0.0) else base_dur_ms
                for x in raw_durs
            ]
        else:
            dur_ms = [base_dur_ms] * count
        dt_s = [max(1e-4, d / 1000.0) for d in dur_ms]

        pairs = [(k, k + 1) for k in range(count - 1)]
        if loop:
            pairs.append((count - 1, 0))

        all_samples: list[tuple[str, float]] = []
        for tname, tmap in tracks.items():
            side = _track_side(tname)
            pts: list[tuple[float, float, float] | None] = [tmap.get(start + k) for k in range(count)]
            valid_pts = [p for p in pts if p is not None]
            if len(valid_pts) < 2:
                continue
            z_min = min(p[2] for p in valid_pts)
            grounded = [(p is not None and p[2] <= z_min + tol_f) for p in pts]
            for k, kn in pairs:
                if grounded[k] and grounded[kn]:
                    p0 = pts[k]
                    p1 = pts[kn]
                    assert p0 is not None and p1 is not None
                    ds = math.hypot(p1[0] - p0[0], p1[1] - p0[1])
                    v = ds / dt_s[k]
                    if math.isfinite(v):
                        all_samples.append((side, v))

        pos_speeds = [v for _, v in all_samples if v > 1e-4]
        if pos_speeds:
            vox_per_s = round(float(statistics.median(pos_speeds)), 4)
            mean_v = float(sum(pos_speeds)) / float(len(pos_speeds))
            cv_or_spread = (
                (max(pos_speeds) - min(pos_speeds)) / max(mean_v, 1e-4)
                if len(pos_speeds) >= 2
                else 0.0
            )
            l_speeds = [v for s, v in all_samples if s == "l" and v > 1e-4]
            r_speeds = [v for s, v in all_samples if s == "r" and v > 1e-4]
            if l_speeds and r_speeds:
                med_l = float(statistics.median(l_speeds))
                med_r = float(statistics.median(r_speeds))
                lr_asym = abs(med_l - med_r) / max(0.5 * (med_l + med_r), 1e-4)
            else:
                lr_asym = 0.0
            uneven = round(float(max(cv_or_spread, lr_asym)), 4)
            stride_samples = len(pos_speeds)
        else:
            vox_per_s = 0.0
            uneven = 0.0
            stride_samples = 0

        out[cid] = {
            "vox_per_s": vox_per_s,
            "px_per_s": round(vox_per_s, 4),
            "px_per_s_iso_y": round(vox_per_s * sin_elev, 4),
            "uneven": uneven,
            "stride_samples": stride_samples,
            "source": source,
            "warning_flagged": bool(uneven > 0.25 and stride_samples >= 2),
        }

    return out


# ---------------------------------------------------------------------------
# 4. Interior Pixel Boil (A-B-A Flicker) Metric
# ---------------------------------------------------------------------------


def compute_boil_metric(
    frames_rgba: list[np.ndarray] | np.ndarray,
    frames_emissive: list[np.ndarray] | np.ndarray | None = None,
    *,
    loop: bool = True,
    color_tol: int = 4,
    idle_thresh: float = 0.03,
    general_thresh: float = 0.08,
    is_idle: bool = False,
) -> dict[str, Any]:
    """Measure interior 3-frame A-B-A flicker ratio, excluding emissive pixels (`> 0.15`)."""
    frames = [np.asarray(f, dtype=np.uint8) for f in frames_rgba]
    n = len(frames)
    thresh = float(idle_thresh if is_idle else general_thresh)
    if n < 3:
        return {
            "boil_ratio": 0.0,
            "boil_max_frame_ratio": 0.0,
            "boil_pixel_count": 0,
            "interior_pixel_count": 0,
            "frames_checked": 0,
            "threshold": thresh,
            "warning_flagged": False,
        }

    em_list: list[np.ndarray] | None = None
    if frames_emissive is not None:
        em_list = [np.asarray(e, dtype=np.float32) for e in frames_emissive]

    triplets = [(i - 1, i, i + 1) for i in range(1, n - 1)]
    if loop:
        triplets.append((n - 1, 0, 1))
        triplets.append((n - 2, n - 1, 0))

    ratios: list[float] = []
    total_boil = 0
    total_interior = 0
    tol = int(color_tol)

    for ip, ic, inx in triplets:
        fp, fc, fn = frames[ip], frames[ic], frames[inx]
        shared = (fp[..., 3] >= 128) & (fc[..., 3] >= 128) & (fn[..., 3] >= 128)
        interior = _erode4_2d(shared)
        if int(interior.sum()) < 8:
            interior = shared
        if em_list is not None:
            em_mask = (em_list[ip] > 0.15) | (em_list[ic] > 0.15) | (em_list[inx] > 0.15)
            interior = interior & (~em_mask)
        int_cnt = int(interior.sum())
        if int_cnt == 0:
            ratios.append(0.0)
            continue

        rgb_p = fp[..., :3].astype(np.int16)
        rgb_c = fc[..., :3].astype(np.int16)
        rgb_n = fn[..., :3].astype(np.int16)
        diff_ab = np.max(np.abs(rgb_c - rgb_p), axis=-1)
        diff_ac = np.max(np.abs(rgb_n - rgb_p), axis=-1)
        flicker = interior & (diff_ab > tol) & (diff_ac <= tol)
        fcnt = int(flicker.sum())
        ratios.append(float(fcnt) / float(int_cnt))
        total_boil += fcnt
        total_interior += int_cnt

    boil_ratio = float(np.mean(ratios)) if ratios else 0.0
    boil_max = float(np.max(ratios)) if ratios else 0.0
    return {
        "boil_ratio": round(boil_ratio, 5),
        "boil_max_frame_ratio": round(boil_max, 5),
        "boil_pixel_count": int(total_boil),
        "interior_pixel_count": int(total_interior),
        "frames_checked": len(triplets),
        "threshold": thresh,
        "warning_flagged": bool(boil_ratio > thresh),
    }


# ---------------------------------------------------------------------------
# 5. Review `keep` & `hidden` Feature Visibility Audit
# ---------------------------------------------------------------------------


def _parse_view_angles(views_raw: Any, dirs: int) -> list[float]:
    if isinstance(views_raw, (list, tuple)) and views_raw:
        out: list[float] = []
        for v in views_raw:
            if isinstance(v, str):
                key = v.strip().lower()
                if key in NAMED_VIEWS:
                    out.append(NAMED_VIEWS[key])
                else:
                    try:
                        out.append(float(key))
                    except ValueError:
                        continue
            elif isinstance(v, (int, float)) and not isinstance(v, bool):
                out.append(float(v))
        if out:
            return out
    n = max(1, int(dirs))
    return [float(i) * (360.0 / float(n)) for i in range(n)]


def _sample_representative_frames(total_frames: int, max_samples: int = 6) -> list[int]:
    if total_frames <= 1:
        return [0]
    if total_frames <= max_samples:
        return list(range(total_frames))
    idxs = {0}
    step = float(total_frames - 1) / float(max(1, max_samples - 1))
    for k in range(max_samples):
        idxs.add(int(round(k * step)))
    return sorted(idxs)


def _match_feature_masks(
    parts: list[CompiledCsgPart],
    feat_name: str,
    rule: dict[str, Any],
    *,
    bones: dict[str, Any] | None = None,
    rig_frame: dict[str, Any] | None = None,
    canonical_dz: float = 1.0,
) -> list[np.ndarray]:
    """Return per-part boolean masks selecting voxels belonging to `feat_name`."""
    explicit_tag = str(rule.get("tag") or "").strip()
    explicit_part = str(rule.get("part") or "").strip()
    explicit_bone = str(rule.get("bone") or "").strip()
    can_dz = max(1e-5, float(canonical_dz))

    def _tag_mask(cp: CompiledCsgPart, tname: str) -> np.ndarray | None:
        if cp.op_tag_ids is None or not cp.op_tag_names or tname not in cp.op_tag_names:
            return None
        tid = cp.op_tag_names.index(tname)
        m = cp.occ & (cp.op_tag_ids == tid)
        return m if m.any() else None

    def _bone_sphere_masks(bname: str, radius: float = 3.0) -> list[np.ndarray]:
        out_m = [np.zeros_like(cp.occ, dtype=bool) for cp in parts]
        bpos: tuple[float, float, float] | None = None
        if isinstance(rig_frame, dict):
            bwp = rig_frame.get("bone_world_pos") or {}
            if isinstance(bwp, dict) and bname in bwp:
                bpos = _parse_point3(bwp[bname])
        if bpos is None and isinstance(bones, dict) and isinstance(bones.get(bname), dict):
            bpos = _parse_point3(bones[bname].get("pivot"))
        if bpos is None:
            return out_m
        bx, by, bz = bpos
        r2 = float(radius) * float(radius)
        for pi, cp in enumerate(parts):
            if not cp.occ.any():
                continue
            cz, cy, cx = np.nonzero(cp.occ)
            wyr = math.radians(float(cp.world_yaw_deg))
            cw, sw = math.cos(wyr), math.sin(wyr)
            lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
            ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
            lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * can_dz
            wx = cp.world_pos_vs[0] + cw * lx - sw * ly
            wy = cp.world_pos_vs[1] + sw * lx + cw * ly
            wz = (cp.world_pos_vs[2] + lz) / can_dz
            d2 = (wx - bx) ** 2 + (wy - by) ** 2 + (wz - bz) ** 2
            hit = d2 <= r2
            if hit.any():
                out_m[pi][cz[hit], cy[hit], cx[hit]] = True
        return out_m

    masks: list[np.ndarray] = [np.zeros_like(cp.occ, dtype=bool) for cp in parts]
    matched = False

    if explicit_tag:
        for pi, cp in enumerate(parts):
            tm = _tag_mask(cp, explicit_tag)
            if tm is not None:
                masks[pi] = tm
                matched = True
        if (
            not matched
            and explicit_tag.lower() in ("visor", "eyes", "glow")
            and all(cp.op_tag_ids is None for cp in parts)
        ):
            for pi, cp in enumerate(parts):
                em_m = cp.occ & (cp.emissive_mask > 0.5)
                if em_m.any():
                    masks[pi] = em_m
                    matched = True
        return masks

    if explicit_part:
        for pi, cp in enumerate(parts):
            if cp.part_id == explicit_part and cp.occ.any():
                masks[pi] = cp.occ.copy()
                matched = True
        return masks

    if explicit_bone:
        for pi, cp in enumerate(parts):
            tm = _tag_mask(cp, explicit_bone)
            if tm is not None:
                masks[pi] = tm
                matched = True
        if matched:
            return masks
        for pi, cp in enumerate(parts):
            if cp.part_id == explicit_bone and cp.occ.any():
                masks[pi] = cp.occ.copy()
                matched = True
        if matched:
            return masks
        if isinstance(bones, dict) and explicit_bone in bones:
            return _bone_sphere_masks(explicit_bone)
        return masks

    # Implicit lookup by feature name: exact tag -> exact part -> emissive fallback
    for pi, cp in enumerate(parts):
        tm = _tag_mask(cp, feat_name)
        if tm is not None:
            masks[pi] = tm
            matched = True
    if matched:
        return masks

    for pi, cp in enumerate(parts):
        if cp.part_id == feat_name and cp.occ.any():
            masks[pi] = cp.occ.copy()
            matched = True
    if matched:
        return masks

    if feat_name.lower() in ("visor", "eyes", "glow"):
        for pi, cp in enumerate(parts):
            em_m = cp.occ & (cp.emissive_mask > 0.5)
            if em_m.any():
                masks[pi] = em_m
                matched = True
    return masks


def _clone_part_masked(cp: CompiledCsgPart, mask: np.ndarray) -> CompiledCsgPart:
    return CompiledCsgPart(
        part_id=cp.part_id,
        parent_id=cp.parent_id,
        parent_idx=cp.parent_idx,
        occ=mask,
        rgb=cp.rgb,
        albedo_ao_rgb=cp.albedo_ao_rgb,
        color_tag_ids=cp.color_tag_ids,
        color_tag_names=cp.color_tag_names,
        team_mask=cp.team_mask,
        emissive_mask=cp.emissive_mask,
        material_ids=cp.material_ids,
        pivot_xyz=cp.pivot_xyz,
        attach_xyz=cp.attach_xyz,
        attach_mode=cp.attach_mode,
        base_yaw_deg=cp.base_yaw_deg,
        mirror_x=cp.mirror_x,
        caster_layer_default=cp.caster_layer_default,
        world_pos_vs=cp.world_pos_vs,
        world_yaw_deg=cp.world_yaw_deg,
        op_tag_ids=cp.op_tag_ids,
        op_tag_names=cp.op_tag_names,
    )


def _dominant_occluder_label(
    parts: list[CompiledCsgPart],
    full_dda: dict[str, np.ndarray],
    feat_proj_mask: np.ndarray,
) -> str:
    hit_part = full_dda["hit_part"]
    hit_vox = full_dda["hit_vox"]
    valid = feat_proj_mask & full_dda["alpha"] & (hit_part >= 0)
    if not valid.any():
        return "unknown"
    counts: dict[str, int] = {}
    ys, xs = np.nonzero(valid)
    for y, x in zip(ys.tolist(), xs.tolist()):
        pi = int(hit_part[y, x])
        if not (0 <= pi < len(parts)):
            continue
        cp = parts[pi]
        vz, vy, vx = int(hit_vox[y, x, 0]), int(hit_vox[y, x, 1]), int(hit_vox[y, x, 2])
        label = cp.part_id
        if (
            cp.op_tag_ids is not None
            and cp.op_tag_names
            and 0 <= vz < cp.op_tag_ids.shape[0]
            and 0 <= vy < cp.op_tag_ids.shape[1]
            and 0 <= vx < cp.op_tag_ids.shape[2]
        ):
            tid = int(cp.op_tag_ids[vz, vy, vx])
            if 0 <= tid < len(cp.op_tag_names):
                label = cp.op_tag_names[tid]
        counts[label] = counts.get(label, 0) + 1
    if not counts:
        return "unknown"
    return max(counts.items(), key=lambda kv: kv[1])[0]


def _audit_keep_and_hidden_src(
    src: _MotionSource,
    review_cfg: dict[str, Any] | None = None,
    *,
    dirs: int = 8,
    elev_deg: float = 42.8,
) -> dict[str, Any]:
    """Internal `audit_keep_and_hidden` operating directly on an already-loaded `_MotionSource`."""
    rcfg = review_cfg if isinstance(review_cfg, dict) else (src.review if isinstance(src.review, dict) else {})
    strict = bool(rcfg.get("strict", False))

    keep_rules: dict[str, dict[str, Any]] = {}
    raw_keep = rcfg.get("keep")
    if isinstance(raw_keep, dict):
        for fname, rval in raw_keep.items():
            if isinstance(rval, dict):
                keep_rules[str(fname)] = dict(rval)
            elif isinstance(rval, (int, float)) and not isinstance(rval, bool):
                keep_rules[str(fname)] = {"min_px": int(rval)}
    elif isinstance(raw_keep, list):
        for idx, entry in enumerate(raw_keep):
            if isinstance(entry, dict):
                fname = str(
                    entry.get("name")
                    or entry.get("tag")
                    or entry.get("part")
                    or entry.get("bone")
                    or f"feature_{idx}"
                ).strip()
                if not fname:
                    fname = f"feature_{idx}"
                keep_rules[fname] = dict(entry)
            elif isinstance(entry, str) and entry.strip():
                keep_rules[entry.strip()] = {"min_px": 4}
    for cp_name in rcfg.get("critical_parts") or []:
        cs = str(cp_name).strip()
        if cs and cs not in keep_rules:
            keep_rules[cs] = {"part": cs, "min_px": 4}

    if not keep_rules:
        return {
            "keep_ok": True,
            "strict": strict,
            "features": {},
            "hidden_findings": [],
            "diagnostics": [],
        }

    eff_elev = float(elev_deg)
    rep_frames = _sample_representative_frames(src.total_frames, max_samples=6)
    can_dz = src.canonical_dz

    # Precompute union canvas per angle across representative frames
    full_dda_cache: dict[tuple[int, float], dict[str, np.ndarray]] = {}
    canvas_cache: dict[float, tuple[tuple[int, int], tuple[float, float]]] = {}

    def _get_canvas(yaw: float) -> tuple[tuple[int, int], tuple[float, float]]:
        key = round(float(yaw) % 360.0, 3)
        if key not in canvas_cache:
            pts_list = [_parts_world_bounds_points(src.parts_at(fi), can_dz) for fi in rep_frames]
            pts_u = np.concatenate([p for p in pts_list if p.shape[0] > 0], axis=0) if any(p.shape[0] > 0 for p in pts_list) else np.zeros((0, 3), dtype=np.float64)
            canvas_cache[key] = _compute_canvas_for_points(pts_u, yaw, eff_elev, pad=4)
        return canvas_cache[key]

    def _get_full_dda(fi: int, yaw: float) -> dict[str, np.ndarray]:
        key = (fi, round(float(yaw) % 360.0, 3))
        if key not in full_dda_cache:
            hw, cxy = _get_canvas(yaw)
            full_dda_cache[key] = render_parts_orthographic_dda(
                src.parts_at(fi),
                canvas_hw=hw,
                yaw_deg=yaw,
                elev_deg=eff_elev,
                canonical_dz=can_dz,
                screen_center_xy=cxy,
                silhouette_only=True,
            )
        return full_dda_cache[key]

    features_out: dict[str, dict[str, Any]] = {}
    hidden_findings: list[dict[str, Any]] = []
    diagnostics: list[dict[str, Any]] = []
    keep_ok = True

    for feat_name, rule in keep_rules.items():
        raw_min_px = rule.get("min_px", 4)
        min_px = max(0, int(raw_min_px)) if _is_finite_real(raw_min_px) else 4
        view_angles = _parse_view_angles(rule.get("views"), dirs)
        min_vis_seen = 10**9
        max_vis_seen = 0
        min_proj_seen = 10**9
        worst_view = view_angles[0] if view_angles else 0.0
        worst_frame = rep_frames[0]
        feat_hidden_count = 0
        found_any_voxel = False

        for fi in rep_frames:
            parts = src.parts_at(fi)
            rf_i = src.rig_frames[fi] if fi < len(src.rig_frames) and isinstance(src.rig_frames[fi], dict) else None
            feat_masks = _match_feature_masks(
                parts,
                feat_name,
                rule,
                bones=src.bones,
                rig_frame=rf_i,
                canonical_dz=can_dz,
            )
            has_voxels = any(m.any() for m in feat_masks)
            if has_voxels:
                found_any_voxel = True
            feat_subset = [_clone_part_masked(cp, m) for cp, m in zip(parts, feat_masks) if m.any()]
            feat_orig_indices = [pi for pi, m in enumerate(feat_masks) if m.any()]

            for yaw in view_angles:
                full_dda = _get_full_dda(fi, yaw)
                hw, cxy = _get_canvas(yaw)
                if not feat_subset:
                    proj_px = 0
                    vis_px = 0
                else:
                    f_dda = render_parts_orthographic_dda(
                        feat_subset,
                        canvas_hw=hw,
                        yaw_deg=yaw,
                        elev_deg=eff_elev,
                        canonical_dz=can_dz,
                        screen_center_xy=cxy,
                        silhouette_only=True,
                    )
                    proj_mask = f_dda["alpha"]
                    proj_px = int(proj_mask.sum())
                    vis_mask = np.zeros_like(proj_mask, dtype=bool)
                    if proj_px > 0:
                        hp = full_dda["hit_part"]
                        hv = full_dda["hit_vox"]
                        for pi in feat_orig_indices:
                            pm = proj_mask & full_dda["alpha"] & (hp == pi)
                            if not pm.any():
                                continue
                            hvp = hv[pm]
                            vz, vy, vx = hvp[:, 0], hvp[:, 1], hvp[:, 2]
                            fm = feat_masks[pi]
                            ok_b = (
                                (vz >= 0) & (vz < fm.shape[0])
                                & (vy >= 0) & (vy < fm.shape[1])
                                & (vx >= 0) & (vx < fm.shape[2])
                            )
                            hit_feat = np.zeros(vz.shape[0], dtype=bool)
                            if ok_b.any():
                                hit_feat[ok_b] = fm[vz[ok_b], vy[ok_b], vx[ok_b]]
                            vis_mask[pm] |= hit_feat
                    vis_px = int(vis_mask.sum())

                    if proj_px > 0 and vis_px == 0:
                        feat_hidden_count += 1
                        occluder = _dominant_occluder_label(parts, full_dda, proj_mask)
                        hidden_findings.append(
                            {
                                "feature": feat_name,
                                "yaw_deg": round(float(yaw), 2),
                                "frame_idx": int(fi),
                                "projected_px": proj_px,
                                "occluded_by": occluder,
                            }
                        )
                        diagnostics.append(
                            _make_diag(
                                "HIDDEN_CRITICAL_FEATURE",
                                f"Critical feature '{feat_name}' is completely hidden ({proj_px} projected px) by '{occluder}' at yaw={yaw:.1f}°, frame={fi}.",
                                severity="error" if strict else "warning",
                                feature=feat_name,
                                yaw_deg=round(float(yaw), 2),
                                frame_idx=int(fi),
                                occluded_by=occluder,
                            )
                        )

                if vis_px < min_vis_seen:
                    min_vis_seen = vis_px
                    worst_view = float(yaw)
                    worst_frame = int(fi)
                max_vis_seen = max(max_vis_seen, vis_px)
                min_proj_seen = min(min_proj_seen, proj_px)

        if min_vis_seen == 10**9:
            min_vis_seen = 0
        if min_proj_seen == 10**9:
            min_proj_seen = 0
        feat_ok = found_any_voxel and (min_vis_seen >= min_px) and (feat_hidden_count == 0)
        if not feat_ok:
            keep_ok = False
        if not found_any_voxel:
            diagnostics.append(
                _make_diag(
                    "KEEP_FEATURE_BELOW_MIN",
                    f"Feature '{feat_name}' matched 0 voxels across sampled frames (min_px={min_px}).",
                    severity="error" if strict else "warning",
                    feature=feat_name,
                    visible_px=0,
                    min_px=int(min_px),
                    yaw_deg=round(worst_view, 2),
                    frame_idx=int(worst_frame),
                )
            )
        elif min_vis_seen < min_px:
            diagnostics.append(
                _make_diag(
                    "KEEP_FEATURE_BELOW_MIN",
                    f"Feature '{feat_name}' visible pixels {min_vis_seen} < min_px {min_px} at yaw={worst_view:.1f}°, frame={worst_frame}.",
                    severity="error" if strict else "warning",
                    feature=feat_name,
                    visible_px=int(min_vis_seen),
                    min_px=int(min_px),
                    yaw_deg=round(worst_view, 2),
                    frame_idx=int(worst_frame),
                )
            )
        features_out[feat_name] = {
            "ok": feat_ok,
            "found_voxels": found_any_voxel,
            "min_px": int(min_px),
            "min_visible_px": int(min_vis_seen),
            "max_visible_px": int(max_vis_seen),
            "min_projected_px": int(min_proj_seen),
            "worst_yaw_deg": round(worst_view, 2),
            "worst_frame_idx": int(worst_frame),
            "hidden_views": int(feat_hidden_count),
        }

    return {
        "keep_ok": keep_ok,
        "strict": strict,
        "features": features_out,
        "hidden_findings": hidden_findings,
        "diagnostics": diagnostics,
    }


def audit_keep_and_hidden(
    compiled_bundle: dict[str, Any],
    review_cfg: dict[str, Any] | None = None,
    *,
    dirs: int = 8,
    elev_deg: float = 42.8,
) -> dict[str, Any]:
    """Audit `review.keep` minimum visibility and detect critical features hidden behind occluders."""
    src = _MotionSource(compiled_bundle)
    return _audit_keep_and_hidden_src(src, review_cfg, dirs=dirs, elev_deg=elev_deg)


# ---------------------------------------------------------------------------
# 6. LLM Token-Saver Diagnostic Renderers (`--arcs`, `--focus`, `--changes`)
# ---------------------------------------------------------------------------


def _cool_to_warm_rgb(u: float) -> tuple[int, int, int]:
    """Progressive cool (blue/cyan) -> mid (yellow) -> warm (orange/red) tint in [0, 1]."""
    u = max(0.0, min(1.0, float(u)))
    if u < 0.5:
        t = u * 2.0
        r = int(round(45 + t * (245 - 45)))
        g = int(round(145 + t * (215 - 145)))
        b = int(round(255 + t * (70 - 255)))
    else:
        t = (u - 0.5) * 2.0
        r = int(round(245 + t * (255 - 245)))
        g = int(round(215 + t * (82 - 215)))
        b = int(round(70 + t * (55 - 70)))
    return (r, g, b)


def _draw_dashed_polyline(
    draw: ImageDraw.ImageDraw,
    pts: list[tuple[float, float]],
    color: tuple[int, int, int],
    width: int = 2,
) -> None:
    if len(pts) < 2:
        return
    for i in range(len(pts) - 1):
        x0, y0 = pts[i]
        x1, y1 = pts[i + 1]
        draw.line([(x0, y0), (x1, y1)], fill=color, width=width)


def _top_centroid_world(parts: list[CompiledCsgPart], canonical_dz: float) -> list[float] | None:
    pts = _parts_world_bounds_points(parts, canonical_dz)
    if pts.shape[0] == 0:
        return None
    z_max = float(pts[:, 2].max())
    top = pts[pts[:, 2] >= z_max - 2.0]
    c = top.mean(axis=0)
    return [float(c[0]), float(c[1]), float(c[2]) / max(1e-5, canonical_dz)]


def render_motion_arcs_sheet(
    source_or_bundle: Any,
    clip_name: str,
    out_path: str | Path,
    *,
    yaw_deg: float = 45.0,
    elev_deg: float = 42.8,
    scale: int = 4,
    motion_meta: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Render side-by-side 3/4 + side-profile ghosted motion arcs with IK/socket/head trajectories & events."""
    src = _MotionSource(source_or_bundle, motion_meta=motion_meta)
    available = [str(c.get("id", "")) for c in src.clips_meta if isinstance(c, dict)]
    clip = next((c for c in src.clips_meta if isinstance(c, dict) and str(c.get("id", "")) == clip_name), None)
    if clip is None:
        raise ValueError(f"Unknown clip {clip_name!r}. Available clips: {available}")

    start = int(clip.get("start", 0))
    count = max(1, int(clip.get("count", 1)))
    sc = max(2, int(scale))
    out_p = Path(out_path)
    eff_elev = float(elev_deg)
    can_dz = src.canonical_dz

    frame_indices = [start + k for k in range(count)]
    pts_union_list = [_parts_world_bounds_points(src.parts_at(fi), can_dz) for fi in frame_indices]
    pts_union = (
        np.concatenate([p for p in pts_union_list if p.shape[0] > 0], axis=0)
        if any(p.shape[0] > 0 for p in pts_union_list)
        else np.zeros((0, 3), dtype=np.float64)
    )

    # Collect 3D tracks across clip frames
    tracks_3d: dict[str, list[tuple[int, list[float]]]] = {}
    clip_events: dict[int, list[str]] = {}
    raw_ev = clip.get("events") or {}
    if isinstance(raw_ev, dict):
        for k_str, ev_list in raw_ev.items():
            try:
                ki = int(k_str)
            except (TypeError, ValueError):
                continue
            if ev_list:
                clip_events.setdefault(ki, []).extend(str(e) for e in ev_list)

    for k, fi in enumerate(frame_indices):
        rf = src.rig_frames[fi] if fi < len(src.rig_frames) and isinstance(src.rig_frames[fi], dict) else {}
        for ev in rf.get("events") or []:
            evs = str(ev)
            if evs not in clip_events.get(k, []):
                clip_events.setdefault(k, []).append(evs)

        for sid, sp in (rf.get("socket_world_pos") or {}).items():
            if isinstance(sp, (list, tuple)) and len(sp) >= 3:
                tracks_3d.setdefault(f"socket:{sid}", []).append((k, [float(sp[0]), float(sp[1]), float(sp[2])]))
        for cid, ik_e in (rf.get("ik_solved") or {}).items():
            if isinstance(ik_e, dict):
                if isinstance(ik_e.get("joint"), (list, tuple)) and len(ik_e["joint"]) >= 3:
                    tracks_3d.setdefault(f"ik_joint:{cid}", []).append((k, [float(v) for v in ik_e["joint"][:3]]))
                if isinstance(ik_e.get("end"), (list, tuple)) and len(ik_e["end"]) >= 3:
                    tracks_3d.setdefault(f"ik_end:{cid}", []).append((k, [float(v) for v in ik_e["end"][:3]]))
        bwp = rf.get("bone_world_pos") or {}
        if "head" in bwp and isinstance(bwp["head"], (list, tuple)) and len(bwp["head"]) >= 3:
            tracks_3d.setdefault("head", []).append((k, [float(v) for v in bwp["head"][:3]]))
        else:
            tc = _top_centroid_world(src.parts_at(fi), can_dz)
            if tc is not None:
                tracks_3d.setdefault("head", []).append((k, tc))

    def _track_color(tname: str) -> tuple[int, int, int]:
        if tname.startswith("socket:"):
            return (255, 224, 64)
        if tname.startswith("ik_end:"):
            return (255, 90, 210)
        if tname.startswith("ik_joint:"):
            return (70, 235, 255)
        return (120, 255, 140)

    panels: list[tuple[str, Image.Image]] = []
    events_marked = 0
    for label, view_yaw in ((f"{clip_name} @ {yaw_deg:.0f}°", float(yaw_deg)), (f"{clip_name} side @ {(yaw_deg + 90.0) % 360.0:.0f}°", float(yaw_deg) + 90.0)):
        hw, cxy = _compute_canvas_for_points(pts_union, view_yaw, eff_elev, pad=6, min_size=20)
        H1, W1 = hw
        cb = camera_basis_vs(view_yaw, eff_elev)

        acc = np.full((H1, W1, 3), 18.0, dtype=np.float32)
        for k, fi in enumerate(frame_indices):
            u = float(k) / float(max(1, count - 1))
            dda = render_parts_orthographic_dda(
                src.parts_at(fi),
                canvas_hw=(H1, W1),
                yaw_deg=view_yaw,
                elev_deg=eff_elev,
                canonical_dz=can_dz,
                screen_center_xy=cxy,
                shaded=True,
            )
            fg = dda["alpha"]
            if not fg.any():
                continue
            tint = np.asarray(_cool_to_warm_rgb(u), dtype=np.float32)
            base = dda["rgba"][..., :3].astype(np.float32)
            ghost = base * 0.55 + tint * 0.45
            a_blend = 0.22 + 0.68 * (u ** 1.4)
            acc[fg] = acc[fg] * (1.0 - a_blend) + ghost[fg] * a_blend

        p_im = Image.fromarray(np.clip(np.round(acc), 0, 255).astype(np.uint8), mode="RGB").resize(
            (W1 * sc, H1 * sc), Image.Resampling.NEAREST
        )
        draw = ImageDraw.Draw(p_im)

        # Draw trajectories
        for tname, samples in tracks_3d.items():
            pts_2d = []
            for _k, p3 in samples:
                sx, sy = _project_world_point(p3, cb, cxy, can_dz)
                pts_2d.append((sx * sc, sy * sc))
            col = _track_color(tname)
            _draw_dashed_polyline(draw, pts_2d, col, width=max(1, sc // 2))
            for idx_p, (px, py) in enumerate(pts_2d):
                r = 2 if idx_p < len(pts_2d) - 1 else 3
                draw.ellipse([(px - r, py - r), (px + r, py + r)], fill=col)

        # Draw enlarged event rings & labels
        ev_offsets = 0
        for k in sorted(clip_events.keys()):
            if not (0 <= k < count):
                continue
            ev_names = clip_events[k]
            for ev_nm in ev_names:
                anchor_3d: list[float] | None = None
                el = ev_nm.lower()
                if "muzzle" in el or "fire" in el:
                    for tn, smp in tracks_3d.items():
                        if tn.startswith("socket:"):
                            m = next((p for kk, p in smp if kk == k), None)
                            if m is not None:
                                anchor_3d = m
                                break
                elif "footstep" in el:
                    want = "_l" if el.endswith("_l") else ("_r" if el.endswith("_r") else "")
                    for tn, smp in tracks_3d.items():
                        if tn.startswith("ik_end:") and (not want or want in tn.lower()):
                            m = next((p for kk, p in smp if kk == k), None)
                            if m is not None:
                                anchor_3d = m
                                break
                if anchor_3d is None and "head" in tracks_3d:
                    anchor_3d = next((p for kk, p in tracks_3d["head"] if kk == k), None)
                if anchor_3d is None:
                    anchor_3d = _top_centroid_world(src.parts_at(frame_indices[k]), can_dz) or [0.0, 0.0, 0.0]

                sx, sy = _project_world_point(anchor_3d, cb, cxy, can_dz)
                px, py = sx * sc, sy * sc
                rr = max(5, sc + 2)
                draw.ellipse([(px - rr, py - rr), (px + rr, py + rr)], outline=(255, 240, 90), width=2)
                lbl = f"f{k}:{ev_nm}"
                lx = max(2, min(W1 * sc - 80, px + rr + 2))
                ly = max(2, min(H1 * sc - 12, py - 6 + (ev_offsets % 3) * 10))
                draw.text((lx, ly), lbl, fill=(255, 246, 150))
                ev_offsets += 1
                if label == f"{clip_name} @ {yaw_deg:.0f}°":
                    events_marked += 1

        panels.append((label, p_im))

    pad_x, hdr_h = 10, 18
    total_w = pad_x + sum(im.width + pad_x for _, im in panels)
    total_h = hdr_h + max(im.height for _, im in panels) + pad_x
    sheet = Image.new("RGB", (total_w, total_h), (12, 15, 20))
    sd = ImageDraw.Draw(sheet)
    x_cur = pad_x
    for lbl, im in panels:
        sd.text((x_cur, 3), lbl, fill=(220, 232, 245))
        sheet.paste(im, (x_cur, hdr_h))
        x_cur += im.width + pad_x

    _atomic_save_png(out_p, sheet)
    return {
        "clip": clip_name,
        "path": str(out_p),
        "frame_count": count,
        "events_marked": events_marked,
        "tracks": sorted(tracks_3d.keys()),
    }


def _locate_focus_aabb(
    src: _MotionSource,
    focus_target: str,
) -> tuple[np.ndarray, np.ndarray, str]:
    """Return `(world_min_xyz, world_max_xyz, matched_kind)` for a tag, part, or bone name."""
    parts = src.parts_f0
    can_dz = src.canonical_dz

    # 1. op_tag_names
    pts_match: list[np.ndarray] = []
    for cp in parts:
        if cp.op_tag_ids is not None and cp.op_tag_names and focus_target in cp.op_tag_names:
            tid = cp.op_tag_names.index(focus_target)
            m = cp.occ & (cp.op_tag_ids == tid)
            if m.any():
                cz, cy, cx = np.nonzero(m)
                wyr = math.radians(float(cp.world_yaw_deg))
                cw, sw = math.cos(wyr), math.sin(wyr)
                lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
                ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
                lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * can_dz
                pts_match.append(
                    np.stack(
                        (
                            cp.world_pos_vs[0] + cw * lx - sw * ly,
                            cp.world_pos_vs[1] + sw * lx + cw * ly,
                            cp.world_pos_vs[2] + lz,
                        ),
                        axis=-1,
                    )
                )
    if pts_match:
        all_p = np.concatenate(pts_match, axis=0)
        return all_p.min(axis=0), all_p.max(axis=0), "tag"

    # 2. part_id
    for cp in parts:
        if cp.part_id == focus_target and cp.occ.any():
            all_p = _parts_world_bounds_points([cp], can_dz)
            return all_p.min(axis=0), all_p.max(axis=0), "part"

    # 3. bone name
    if focus_target in src.bones:
        bdef = src.bones[focus_target]
        piv = bdef.get("pivot") or [0.0, 0.0, 0.0]
        if src.rig_frames and isinstance(src.rig_frames[0], dict):
            bwp = src.rig_frames[0].get("bone_world_pos") or {}
            if focus_target in bwp:
                piv = bwp[focus_target]
        p_c = np.array([float(piv[0]), float(piv[1]), float(piv[2]) * can_dz], dtype=np.float64)
        half = np.array([4.0, 4.0, 4.0 * can_dz], dtype=np.float64)
        return p_c - half, p_c + half, "bone"

    avail_tags = sorted({t for cp in parts for t in (cp.op_tag_names or [])})
    avail_parts = sorted({cp.part_id for cp in parts})
    avail_bones = sorted(src.bones.keys())
    raise ValueError(
        f"Unknown focus target {focus_target!r}. "
        f"Available tags={avail_tags}, parts={avail_parts}, bones={avail_bones}"
    )


def render_focus_sheet(
    source_or_bundle: Any,
    focus_target: str,
    out_path: str | Path,
    *,
    elev_deg: float = 42.8,
    scale: int = 6,
    motion_meta: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Render tight padded crops around `focus_target` across 0°/45°/90°/180° at `scale`x NEAREST."""
    src = _MotionSource(source_or_bundle, motion_meta=motion_meta)
    wmin, wmax, matched_kind = _locate_focus_aabb(src, focus_target)
    sc = max(4, min(8, int(scale)))
    eff_elev = float(elev_deg)
    can_dz = src.canonical_dz
    out_p = Path(out_path)

    # 8 corners of target 3D AABB
    corners = np.array(
        [[x, y, z] for x in (wmin[0], wmax[0]) for y in (wmin[1], wmax[1]) for z in (wmin[2], wmax[2])],
        dtype=np.float64,
    )
    angles = [0.0, 45.0, 90.0, 180.0]
    labels = ["0° Front", "45° 3/4", "90° Side", "180° Back"]
    panels: list[tuple[str, Image.Image]] = []

    for lbl, yaw in zip(labels, angles):
        hw, cxy = _compute_canvas_for_points(corners, yaw, eff_elev, pad=3, min_size=12)
        dda = render_parts_orthographic_dda(
            src.parts_f0,
            canvas_hw=hw,
            yaw_deg=yaw,
            elev_deg=eff_elev,
            canonical_dz=can_dz,
            screen_center_xy=cxy,
            shaded=True,
        )
        rgb = np.full((hw[0], hw[1], 3), 18, dtype=np.uint8)
        fg = dda["alpha"]
        rgb[fg] = dda["rgba"][fg, :3]
        im = Image.fromarray(rgb, mode="RGB").resize((hw[1] * sc, hw[0] * sc), Image.Resampling.NEAREST)
        panels.append((lbl, im))

    pad_x, hdr_h, foot_h = 10, 20, 18
    total_w = pad_x + sum(max(im.width, 72) + pad_x for _, im in panels)
    max_h = max(im.height for _, im in panels)
    total_h = hdr_h + max_h + foot_h
    sheet = Image.new("RGB", (total_w, total_h), (12, 15, 20))
    sd = ImageDraw.Draw(sheet)
    x_cur = pad_x
    for lbl, im in panels:
        col_w = max(im.width, 72)
        sd.text((x_cur, 4), f"{lbl} ({focus_target})", fill=(220, 232, 245))
        sheet.paste(im, (x_cur, hdr_h))
        x_cur += col_w + pad_x

    # 4-voxel scale bar at bottom
    bar_px = 4 * sc
    by = hdr_h + max_h + 7
    sd.line([(pad_x, by), (pad_x + bar_px, by)], fill=(120, 220, 255), width=2)
    sd.text((pad_x + bar_px + 6, by - 5), f"4 vox ({sc}x, {matched_kind})", fill=(170, 200, 225))

    _atomic_save_png(out_p, sheet)
    return {
        "target": focus_target,
        "matched_kind": matched_kind,
        "path": str(out_p),
        "scale": sc,
        "angles": [int(a) for a in angles],
    }


def _pad_rgba_to(arr: np.ndarray, target_h: int, target_w: int) -> np.ndarray:
    h, w = arr.shape[:2]
    if h == target_h and w == target_w:
        return arr
    out = np.zeros((target_h, target_w, 4), dtype=np.uint8)
    oy = (target_h - h) // 2
    ox = (target_w - w) // 2
    out[oy : oy + h, ox : ox + w] = arr
    return out


def render_changes_sheet(
    source_or_bundle: Any,
    out_dir: str | Path,
    *,
    asset_id: str = "asset",
    elev_deg: float = 42.8,
    angles: tuple[float, ...] = (0.0, 45.0, 90.0, 180.0),
    motion_meta: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Compare current 1x views against cached previous renders and write `changes_strip.png` for changed angles only."""
    src = _MotionSource(source_or_bundle, motion_meta=motion_meta)
    out_p = Path(out_dir).expanduser().resolve()
    out_p.mkdir(parents=True, exist_ok=True)
    cache_dir = out_p / ".look_round_cache"
    cache_dir.mkdir(parents=True, exist_ok=True)

    safe_aid = _safe_name(asset_id or src.asset_id, default="asset")
    state_path = cache_dir / f"{safe_aid}_state.json"

    prev_state: dict[str, Any] | None = None
    if state_path.is_file():
        try:
            prev_state = json.loads(state_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            prev_state = None
    is_baseline = prev_state is None

    pts_w = _parts_world_bounds_points(src.parts_f0, src.canonical_dz)
    eff_elev = float(elev_deg)

    cur_hashes: dict[str, str] = {}
    changed_angles: list[float] = []
    unchanged_angles: list[float] = []
    total_changed_px = 0
    diff_rows: list[tuple[float, Image.Image, Image.Image, Image.Image, int]] = []
    cur_pngs_to_save: list[tuple[Path, Image.Image]] = []

    prev_angles_map = (prev_state or {}).get("angles") or {}

    for ang in angles:
        ang_f = float(ang)
        ang_key = f"{ang_f:.1f}"
        ang_tag = _safe_name(ang_key.replace(".", "p"))
        hw, cxy = _compute_canvas_for_points(pts_w, ang_f, eff_elev, pad=4, min_size=16)
        dda = render_parts_orthographic_dda(
            src.parts_f0,
            canvas_hw=hw,
            yaw_deg=ang_f,
            elev_deg=eff_elev,
            canonical_dz=src.canonical_dz,
            screen_center_xy=cxy,
            shaded=True,
        )
        cur_rgba = dda["rgba"]
        cur_hash = hashlib.sha256(cur_rgba.tobytes()).hexdigest()
        cur_hashes[ang_key] = cur_hash

        cached_png = cache_dir / f"{safe_aid}_angle_{ang_tag}.png"
        cur_pngs_to_save.append((cached_png, Image.fromarray(cur_rgba, mode="RGBA")))

        if is_baseline:
            unchanged_angles.append(ang_f)
            continue

        prev_entry = prev_angles_map.get(ang_key)
        if not cached_png.is_file() or not isinstance(prev_entry, dict):
            changed_angles.append(ang_f)
            continue

        with Image.open(cached_png) as pim:
            prev_rgba = np.asarray(pim.convert("RGBA"), dtype=np.uint8)

        mh = max(prev_rgba.shape[0], cur_rgba.shape[0])
        mw = max(prev_rgba.shape[1], cur_rgba.shape[1])
        p_pad = _pad_rgba_to(prev_rgba, mh, mw)
        c_pad = _pad_rgba_to(cur_rgba, mh, mw)
        diff_mask = np.any(c_pad != p_pad, axis=-1)
        changed_px = int(diff_mask.sum())

        if changed_px == 0 and prev_entry.get("sha256") == cur_hash:
            unchanged_angles.append(ang_f)
            continue
        if changed_px == 0:
            unchanged_angles.append(ang_f)
            continue

        changed_angles.append(ang_f)
        total_changed_px += changed_px

        def _flatten_rgb(arr: np.ndarray) -> np.ndarray:
            bg = np.full((arr.shape[0], arr.shape[1], 3), 18, dtype=np.uint8)
            m = arr[..., 3] >= 128
            bg[m] = arr[m, :3]
            return bg

        bef_rgb = _flatten_rgb(p_pad)
        aft_rgb = _flatten_rgb(c_pad)
        dif_rgb = np.full((mh, mw, 3), 18, dtype=np.uint8)
        dif_rgb[diff_mask] = np.array([255, 72, 160], dtype=np.uint8)

        sc = 4
        diff_rows.append(
            (
                ang_f,
                Image.fromarray(bef_rgb, mode="RGB").resize((mw * sc, mh * sc), Image.Resampling.NEAREST),
                Image.fromarray(aft_rgb, mode="RGB").resize((mw * sc, mh * sc), Image.Resampling.NEAREST),
                Image.fromarray(dif_rgb, mode="RGB").resize((mw * sc, mh * sc), Image.Resampling.NEAREST),
                changed_px,
            )
        )

    strip_path_out: str | None = None
    if (not is_baseline) and diff_rows:
        pad_x, hdr_h, gap_y = 8, 18, 10
        row_w = max(b.width + a.width + d.width + 4 * pad_x for _, b, a, d, _ in diff_rows)
        row_h = sum(hdr_h + b.height + gap_y for _, b, _, _, _ in diff_rows) + pad_x
        strip_im = Image.new("RGB", (row_w, row_h), (12, 15, 20))
        sd = ImageDraw.Draw(strip_im)
        y_cur = pad_x
        for ang_f, bef_im, aft_im, dif_im, cpx in diff_rows:
            sd.text((pad_x, y_cur), f"{ang_f:.0f}°  Before | After | Diff ({cpx} px changed)", fill=(225, 232, 244))
            y_img = y_cur + hdr_h
            strip_im.paste(bef_im, (pad_x, y_img))
            strip_im.paste(aft_im, (pad_x * 2 + bef_im.width, y_img))
            strip_im.paste(dif_im, (pad_x * 3 + bef_im.width + aft_im.width, y_img))
            y_cur = y_img + bef_im.height + gap_y

        sp = out_p / "changes_strip.png"
        _atomic_save_png(sp, strip_im)
        strip_path_out = str(sp)

    # Atomically update cached PNGs + state manifest
    for png_path, im in cur_pngs_to_save:
        _atomic_save_png(png_path, im)
    _atomic_write_json(
        state_path,
        {
            "asset_id": safe_aid,
            "angles": {k: {"sha256": v} for k, v in cur_hashes.items()},
        },
    )

    return {
        "is_baseline": is_baseline,
        "changed_angles": changed_angles,
        "unchanged_angles": unchanged_angles,
        "total_changed_px": total_changed_px,
        "strip_path": strip_path_out,
    }


# ---------------------------------------------------------------------------
# 6b. Bone + Multi-Part Limb Clearance QA (Pure NumPy, 0 SciPy)
# ---------------------------------------------------------------------------


def _part_world_voxel_keys(cp: CompiledCsgPart, canonical_dz: float) -> np.ndarray:
    if not cp.occ.any():
        return np.zeros((0,), dtype=np.int64)
    cz, cy, cx = np.nonzero(cp.occ)
    wyr = math.radians(float(cp.world_yaw_deg))
    cw, sw = math.cos(wyr), math.sin(wyr)
    lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
    ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
    lz = (cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]) * float(canonical_dz)
    wx = cp.world_pos_vs[0] + cw * lx - sw * ly
    wy = cp.world_pos_vs[1] + sw * lx + cw * ly
    wz = cp.world_pos_vs[2] + lz
    return pack_voxel_keys_i64(
        np.floor(wx).astype(np.int64),
        np.floor(wy).astype(np.int64),
        np.floor(wz).astype(np.int64),
    )


def _filter_guard_sphere(
    overlap_keys: np.ndarray,
    guard_center_xyz: tuple[float, float, float] | None,
    joint_guard_vox: float,
    canonical_dz: float,
) -> int:
    if overlap_keys.size == 0:
        return 0
    if guard_center_xyz is None or joint_guard_vox <= 0.0:
        return int(overlap_keys.size)
    ix, iy, iz = unpack_voxel_keys_i64(overlap_keys)
    gx, gy, gz = guard_center_xyz
    dx = (ix.astype(np.float64) + 0.5) - gx
    dy = (iy.astype(np.float64) + 0.5) - gy
    dz = (iz.astype(np.float64) + 0.5) - (gz * canonical_dz)
    r2 = float(joint_guard_vox) * float(joint_guard_vox)
    return int(np.sum((dx * dx + dy * dy + dz * dz) > r2))


def _effective_bone_parent(
    bone: str,
    bones_def: dict[str, Any],
    occ_bones: set[str],
) -> str | None:
    if bone == "__static__":
        return None
    visited = {bone}
    cur = bones_def.get(bone, {}).get("parent") if isinstance(bones_def.get(bone), dict) else None
    while cur is not None:
        cs = str(cur).strip()
        if not cs or cs in visited:
            break
        visited.add(cs)
        if cs in occ_bones:
            return cs
        bentry = bones_def.get(cs)
        cur = bentry.get("parent") if isinstance(bentry, dict) else None
    if "__static__" in occ_bones:
        return "__static__"
    return None


def _effective_ancestors(
    node: str,
    eff_parent_map: dict[str, str | None],
) -> list[str]:
    chain = [node]
    seen = {node}
    cur = eff_parent_map.get(node)
    while cur is not None and cur not in seen:
        seen.add(cur)
        chain.append(cur)
        cur = eff_parent_map.get(cur)
    return chain


def _effective_lca(
    a: str,
    b: str,
    eff_parent_map: dict[str, str | None],
) -> str | None:
    anc_a = set(_effective_ancestors(a, eff_parent_map))
    for node in _effective_ancestors(b, eff_parent_map):
        if node in anc_a:
            return node
    return None


def _bone_pivot_world_at_frame(
    bone_name: str,
    bones_def: dict[str, Any],
    rig_frames: list[dict[str, Any]],
    frame_idx: int,
) -> tuple[float, float, float] | None:
    if not bone_name or bone_name == "__static__":
        return None
    if 0 <= frame_idx < len(rig_frames) and isinstance(rig_frames[frame_idx], dict):
        bwp = rig_frames[frame_idx].get("bone_world_pos") or {}
        if isinstance(bwp, dict) and bone_name in bwp:
            pt = _parse_point3(bwp[bone_name])
            if pt is not None:
                return pt
    bdef = bones_def.get(bone_name)
    if isinstance(bdef, dict):
        return _parse_point3(bdef.get("pivot"))
    return None


def _audit_limb_clearance_src(
    src: _MotionSource,
    *,
    joint_guard_vox: float = 2.0,
    fail_overlap_ratio: float = 0.08,
    fail_min_vox: int = 4,
    warn_near_contact_vox: int = 6,
    max_frames: int = 8,
) -> dict[str, Any]:
    rep_frames = _sample_representative_frames(src.total_frames, max_samples=max(1, int(max_frames)))
    if 0 not in rep_frames:
        rep_frames = [0] + rep_frames
    can_dz = max(1e-5, float(src.canonical_dz))
    guard_r = max(0.0, float(joint_guard_vox))
    min_fail_v = max(1, int(fail_min_vox))
    fail_rat = max(0.0, float(fail_overlap_ratio))
    warn_v = max(1, int(warn_near_contact_vox))

    failures: list[dict[str, Any]] = []
    warnings_out: list[dict[str, Any]] = []
    diagnostics: list[dict[str, Any]] = []
    checked_pairs = 0
    max_ov_vox = 0
    max_ov_ratio = 0.0

    def _evaluate_pair(
        scope: str,
        pair_label: str,
        is_anc_desc: bool,
        ov_f0: int,
        worst_ov: int,
        worst_ratio: float,
        worst_fi: int,
        extra: dict[str, Any],
    ) -> None:
        nonlocal max_ov_vox, max_ov_ratio
        eff_ov = worst_ov
        if eff_ov > max_ov_vox:
            max_ov_vox = eff_ov
        if worst_ratio > max_ov_ratio:
            max_ov_ratio = worst_ratio
        if eff_ov >= min_fail_v and worst_ratio > fail_rat:
            msg = (
                f"{scope} clearance failure on {pair_label}: overlap={eff_ov} vox "
                f"(ratio={worst_ratio:.3f} > {fail_rat:.3f}) at frame {worst_fi}."
            )
            entry = {
                "scope": scope,
                "pair": pair_label,
                "overlap_vox": int(eff_ov),
                "overlap_ratio": round(float(worst_ratio), 4),
                "rest_overlap_vox": int(ov_f0),
                "ancestor_descendant": bool(is_anc_desc),
                "frame_idx": int(worst_fi),
                **extra,
            }
            failures.append(entry)
            diagnostics.append(
                _make_diag("LIMB_SELF_INTERSECTION", msg, severity="error", **entry)
            )
        elif eff_ov >= warn_v:
            msg = (
                f"{scope} tight clearance on {pair_label}: overlap={eff_ov} vox "
                f"(ratio={worst_ratio:.3f}) at frame {worst_fi}."
            )
            entry = {
                "scope": scope,
                "pair": pair_label,
                "overlap_vox": int(eff_ov),
                "overlap_ratio": round(float(worst_ratio), 4),
                "rest_overlap_vox": int(ov_f0),
                "ancestor_descendant": bool(is_anc_desc),
                "frame_idx": int(worst_fi),
                **extra,
            }
            warnings_out.append(entry)
            diagnostics.append(
                _make_diag("LIMB_TIGHT_CLEARANCE", msg, severity="warning", **entry)
            )

    # 1. Multi-part pairs (bundles + .vsvox)
    parts_f0 = src.parts_at(0)
    if len(parts_f0) > 1:
        part_parent_map: dict[str, str | None] = {
            cp.part_id: (parts_f0[cp.parent_idx].part_id if 0 <= cp.parent_idx < len(parts_f0) else None)
            for cp in parts_f0
        }
        part_keys_by_fi: dict[int, dict[str, np.ndarray]] = {}
        for fi in rep_frames:
            pts_f = src.parts_at(fi)
            part_keys_by_fi[fi] = {
                cp.part_id: _part_world_voxel_keys(cp, can_dz) for cp in pts_f if cp.occ.any()
            }
        part_ids = [cp.part_id for cp in parts_f0]
        for i in range(len(part_ids)):
            for j in range(i + 1, len(part_ids)):
                pa, pb = part_ids[i], part_ids[j]
                lca = _effective_lca(pa, pb, part_parent_map)
                is_anc = lca in (pa, pb)
                child_part = pb if lca == pa else (pa if lca == pb else None)
                is_direct_pc = bool(
                    is_anc and child_part is not None and part_parent_map.get(child_part) == lca
                )
                # Baseline rest overlap (frame 0)
                ka0 = part_keys_by_fi[0].get(pa)
                kb0 = part_keys_by_fi[0].get(pb)
                ov_f0 = int(np.intersect1d(ka0, kb0, assume_unique=True).size) if (ka0 is not None and kb0 is not None and ka0.size and kb0.size) else 0
                worst_ov = 0
                worst_ratio = 0.0
                worst_fi = 0
                any_checked = False
                for fi in rep_frames:
                    ka = part_keys_by_fi[fi].get(pa)
                    kb = part_keys_by_fi[fi].get(pb)
                    if ka is None or kb is None or ka.size == 0 or kb.size == 0:
                        continue
                    any_checked = True
                    inter = np.intersect1d(ka, kb, assume_unique=True)
                    ov_raw = int(inter.size)
                    if is_anc:
                        eff_ov = max(0, ov_raw - ov_f0)
                    else:
                        guard_c: tuple[float, float, float] | None = None
                        if lca is not None:
                            cp_lca = next((c for c in src.parts_at(fi) if c.part_id == lca), None)
                            if cp_lca is not None:
                                guard_c = (
                                    float(cp_lca.world_pos_vs[0]),
                                    float(cp_lca.world_pos_vs[1]),
                                    float(cp_lca.world_pos_vs[2]) / can_dz,
                                )
                        eff_ov = _filter_guard_sphere(inter, guard_c, guard_r, can_dz)
                    denom = max(
                        1,
                        (int(ka.size) + int(kb.size) - ov_raw)
                        if is_direct_pc
                        else min(int(ka.size), int(kb.size)),
                    )
                    rat = float(eff_ov) / float(denom)
                    if eff_ov > worst_ov or (eff_ov == worst_ov and rat > worst_ratio):
                        worst_ov = eff_ov
                        worst_ratio = rat
                        worst_fi = fi
                if any_checked:
                    checked_pairs += 1
                    _evaluate_pair(
                        "part",
                        f"{pa}<->{pb}",
                        is_anc,
                        ov_f0,
                        worst_ov,
                        worst_ratio,
                        worst_fi,
                        {"part_a": pa, "part_b": pb},
                    )

    # 2. Intra-part multi-bone pairs (compiled bundles via bundle["bone_voxel_keys_by_frame"])
    bone_keys_all = src.bundle.get("bone_voxel_keys_by_frame") if isinstance(src.bundle, dict) else None
    if isinstance(bone_keys_all, list) and bone_keys_all:
        # Union of occupied bone names per part across sampled frames so bridge bones collapse consistently
        part_occ_bones: dict[str, set[str]] = {}
        for fi in rep_frames:
            idx_f = fi if fi < len(bone_keys_all) else 0
            fmap = bone_keys_all[idx_f]
            if not isinstance(fmap, dict):
                continue
            for pid, bmap in fmap.items():
                if not isinstance(bmap, dict):
                    continue
                bset = part_occ_bones.setdefault(str(pid), set())
                for bn, keys in bmap.items():
                    if keys is not None and len(keys) > 0:
                        bset.add(str(bn))

        bones_def = src.bones or {}
        for pid, occ_bset in sorted(part_occ_bones.items()):
            bnames = sorted(occ_bset)
            if len(bnames) < 2:
                continue
            eff_parent_map = {bn: _effective_bone_parent(bn, bones_def, occ_bset) for bn in bnames}
            f0_map = bone_keys_all[0].get(pid, {}) if isinstance(bone_keys_all[0], dict) else {}

            for i in range(len(bnames)):
                for j in range(i + 1, len(bnames)):
                    ba, bb = bnames[i], bnames[j]
                    lca = _effective_lca(ba, bb, eff_parent_map)
                    is_anc = lca in (ba, bb)
                    child_bone = bb if lca == ba else (ba if lca == bb else None)
                    parent_bone = lca if is_anc else None
                    is_direct_pc = bool(
                        is_anc and child_bone is not None and eff_parent_map.get(child_bone) == parent_bone
                    )
                    ka0 = f0_map.get(ba)
                    kb0 = f0_map.get(bb)
                    if ka0 is not None and kb0 is not None and len(ka0) and len(kb0):
                        ov0_arr = np.intersect1d(
                            np.asarray(ka0, dtype=np.int64),
                            np.asarray(kb0, dtype=np.int64),
                            assume_unique=True,
                        )
                    else:
                        ov0_arr = np.zeros((0,), dtype=np.int64)
                    ov_f0 = int(ov0_arr.size)
                    ov_f0_eff = (
                        _filter_guard_sphere(
                            ov0_arr,
                            _bone_pivot_world_at_frame(child_bone, bones_def, src.rig_frames, 0)
                            if child_bone is not None
                            else None,
                            guard_r,
                            can_dz,
                        )
                        if is_direct_pc
                        else ov_f0
                    )
                    worst_ov = 0
                    worst_ratio = 0.0
                    worst_fi = 0
                    any_checked = False
                    for fi in rep_frames:
                        idx_f = fi if fi < len(bone_keys_all) else 0
                        fmap = bone_keys_all[idx_f]
                        bmap = fmap.get(pid, {}) if isinstance(fmap, dict) else {}
                        ka = bmap.get(ba)
                        kb = bmap.get(bb)
                        if ka is None or kb is None or len(ka) == 0 or len(kb) == 0:
                            continue
                        any_checked = True
                        ka_a = np.asarray(ka, dtype=np.int64)
                        kb_a = np.asarray(kb, dtype=np.int64)
                        inter = np.intersect1d(ka_a, kb_a, assume_unique=True)
                        ov_raw = int(inter.size)
                        if is_direct_pc and child_bone is not None:
                            guard_c = _bone_pivot_world_at_frame(child_bone, bones_def, src.rig_frames, fi)
                            ov_g = _filter_guard_sphere(inter, guard_c, guard_r, can_dz)
                            eff_ov = max(0, ov_g - ov_f0_eff)
                        elif is_anc:
                            eff_ov = max(0, ov_raw - ov_f0)
                        else:
                            guard_c = (
                                _bone_pivot_world_at_frame(lca, bones_def, src.rig_frames, fi)
                                if lca is not None
                                else None
                            )
                            eff_ov = _filter_guard_sphere(inter, guard_c, guard_r, can_dz)
                        denom = max(
                            1,
                            (int(ka_a.size) + int(kb_a.size) - ov_raw)
                            if is_direct_pc
                            else min(int(ka_a.size), int(kb_a.size)),
                        )
                        rat = float(eff_ov) / float(denom)
                        if eff_ov > worst_ov or (eff_ov == worst_ov and rat > worst_ratio):
                            worst_ov = eff_ov
                            worst_ratio = rat
                            worst_fi = fi
                    if any_checked:
                        checked_pairs += 1
                        _evaluate_pair(
                            "bone",
                            f"{pid}:{ba}<->{bb}",
                            is_anc,
                            ov_f0,
                            worst_ov,
                            worst_ratio,
                            worst_fi,
                            {"part_id": pid, "bone_a": ba, "bone_b": bb, "lca": lca},
                        )

    return _json_safe(
        {
            "ok": len(failures) == 0,
            "checked_pairs": checked_pairs,
            "checked_frames": len(rep_frames),
            "max_overlap_vox": int(max_ov_vox),
            "max_overlap_ratio": round(float(max_ov_ratio), 4),
            "failures": failures,
            "warnings": warnings_out,
            "diagnostics": diagnostics,
        }
    )


def audit_limb_clearance(
    source_or_bundle: Any,
    *,
    joint_guard_vox: float = 2.0,
    fail_overlap_ratio: float = 0.08,
    fail_min_vox: int = 4,
    warn_near_contact_vox: int = 6,
    max_frames: int = 8,
) -> dict[str, Any]:
    """Audit multi-part and intra-part multi-bone voxel overlap for limb self-intersection (pure NumPy)."""
    src = _MotionSource(source_or_bundle)
    return _audit_limb_clearance_src(
        src,
        joint_guard_vox=joint_guard_vox,
        fail_overlap_ratio=fail_overlap_ratio,
        fail_min_vox=fail_min_vox,
        warn_near_contact_vox=warn_near_contact_vox,
        max_frames=max_frames,
    )


# ---------------------------------------------------------------------------
# 6c. 5-View Axis-Only Orientation Review Sheet (ZERO "Front"/"Back" Labels)
# ---------------------------------------------------------------------------

_ORIENTATION_VIEWS: tuple[tuple[float, float], ...] = (
    (90.0, 0.0),
    (270.0, 0.0),
    (0.0, 0.0),
    (180.0, 0.0),
    (0.0, 90.0),
)

_DISCRIMINATION_RULES: dict[str, list[str]] = {
    "humanoid": [
        "Locate visor/face/eyes, chest plate, and forward-pointing toes or weapon muzzle.",
        "Note which camera axis (+X, -X, +Y, -Y) looks straight onto the face.",
    ],
    "vehicle": [
        "Locate cockpit/headlights/sloped glacis armor/gun barrel vs. rear exhaust or engine deck.",
        "Note which camera axis (+X, -X, +Y, -Y) looks straight onto the nose/bow.",
    ],
    "weapon": [
        "Locate the muzzle/emitter tip vs. stock/grip/rear receiver.",
        "Note which camera axis (+X, -X, +Y, -Y) looks down the barrel tip.",
    ],
    "building": [
        "Locate main doorway/bay entrance, facade signage, or sloped ramp vs. blank back wall.",
        "Note which camera axis (+X, -X, +Y, -Y) faces the entrance.",
    ],
    "any": [
        "Identify the primary forward feature (face, headlights, muzzle, entrance, or directional emblem).",
        "Match the observed forward axis (+Y, -Y, +X, -X) to axis_fix_table for --axis-convention.",
    ],
}

_AXIS_FIX_TABLE: dict[str, dict[str, str]] = {
    "gltf_y_up": {
        "+Y": "gltf_y_up_pos_z",
        "-Y": "gltf_y_up_rot180",
        "+X": "gltf_y_up_pos_x",
        "-X": "gltf_y_up_neg_x",
    },
    "z_up": {
        "+Y": "z_up_pos_y",
        "-Y": "z_up_rot180",
        "+X": "z_up_pos_x",
        "-X": "z_up_neg_x",
    },
}


def _axis_label_from_vec(vec: np.ndarray) -> str:
    idx = int(np.argmax(np.abs(vec)))
    sign = "+" if float(vec[idx]) >= 0.0 else "-"
    return f"{sign}{('X', 'Y', 'Z')[idx]}"


def _draw_axis_triad(
    draw: ImageDraw.ImageDraw,
    cb: dict[str, Any],
    origin_xy: tuple[float, float],
    arm_len: float = 16.0,
) -> None:
    ox, oy = origin_xy
    right = cb["right"]
    up = cb["up"]
    axes = (
        ("+X", np.array([1.0, 0.0, 0.0], dtype=np.float64), (255, 76, 76)),
        ("+Y", np.array([0.0, 1.0, 0.0], dtype=np.float64), (72, 235, 102)),
        ("+Z", np.array([0.0, 0.0, 1.0], dtype=np.float64), (82, 152, 255)),
    )
    for lbl, vec, col in axes:
        dx = float(np.dot(vec, right)) * arm_len
        dy = float(-np.dot(vec, up)) * arm_len
        ex, ey = ox + dx, oy + dy
        draw.line([(ox, oy), (ex, ey)], fill=col, width=2)
        draw.text((ex + (2 if dx >= 0 else -12), ey - 5), lbl, fill=col)


def render_orientation_review_sheet(
    source_or_bundle: Any,
    out_dir: str | Path,
    *,
    asset_id: str | None = None,
    category: str = "any",
    current_axis_convention: str | None = None,
) -> dict[str, Any]:
    """Render a 5-view orthographic axis-only review sheet with projected RGB triads & centered headlamp lighting.

    Accepts a `.vsvox` path, a compiled CSG/PLY bundle dict, OR a `list[CompiledCsgPart]`.
    Never prints `"Front"` or `"Back"` anywhere on the rendered image.
    """
    if isinstance(source_or_bundle, (list, tuple)) and (
        len(source_or_bundle) == 0 or isinstance(source_or_bundle[0], CompiledCsgPart)
    ):
        parts = list(source_or_bundle)
        can_dz = 1.0
        eff_aid = _safe_name(asset_id or "asset", default="asset")
    else:
        src = _MotionSource(source_or_bundle)
        parts = src.parts_f0
        can_dz = float(src.canonical_dz)
        eff_aid = _safe_name(asset_id or src.asset_id, default="asset")

    out_p = Path(out_dir).expanduser().resolve()
    out_p.mkdir(parents=True, exist_ok=True)
    cat_key = str(category or "any").strip().lower()
    if cat_key not in _DISCRIMINATION_RULES:
        cat_key = "any"

    pts_w = _parts_world_bounds_points(parts, can_dz)
    if pts_w.shape[0] > 0:
        bmin = [round(float(v), 3) for v in pts_w.min(axis=0)]
        bmax = [round(float(v), 3) for v in pts_w.max(axis=0)]
        cam_c = pts_w.mean(axis=0)
        pts_centered = pts_w - cam_c[None, :]
    else:
        bmin = [0.0, 0.0, 0.0]
        bmax = [0.0, 0.0, 0.0]
        cam_c = np.zeros(3, dtype=np.float64)
        pts_centered = np.zeros((0, 3), dtype=np.float64)

    cam_center_tuple = (float(cam_c[0]), float(cam_c[1]), float(cam_c[2]))
    sc = 4
    panels: list[tuple[str, Image.Image]] = []
    views_meta: list[dict[str, Any]] = []

    for yaw, elev in _ORIENTATION_VIEWS:
        cb = camera_basis_vs(yaw, elev)
        cam_ax = _axis_label_from_vec(cb["to_cam"])
        right_ax = _axis_label_from_vec(cb["right"])
        up_ax = _axis_label_from_vec(cb["up"])
        caption = f"Cam on {cam_ax} | Right = {right_ax} | Up = {up_ax}"

        sun_raw = 0.60 * cb["to_cam"] + 0.35 * cb["up"] + 0.25 * cb["right"]
        sun_len = float(np.linalg.norm(sun_raw))
        sun_dir_w = (sun_raw / sun_len) if sun_len > 1e-6 else np.array([0.42, 0.48, 0.77], dtype=np.float64)

        hw, cxy = _compute_canvas_for_points(pts_centered, yaw, elev, pad=6, min_size=24)
        dda = render_parts_orthographic_dda(
            parts,
            canvas_hw=hw,
            yaw_deg=yaw,
            elev_deg=elev,
            canonical_dz=can_dz,
            cam_center_vs=cam_center_tuple,
            screen_center_xy=cxy,
            sun_dir_w=sun_dir_w,
            shaded=True,
        )
        fg = dda["alpha"]
        opaque_px = int(fg.sum())
        rgb = np.full((hw[0], hw[1], 3), 20, dtype=np.uint8)
        rgb[fg] = dda["rgba"][fg, :3]
        p_im = Image.fromarray(rgb, mode="RGB").resize((hw[1] * sc, hw[0] * sc), Image.Resampling.NEAREST)
        p_draw = ImageDraw.Draw(p_im)
        _draw_axis_triad(p_draw, cb, (28.0, float(p_im.height - 28)), arm_len=16.0)
        panels.append((caption, p_im))
        views_meta.append(
            {
                "yaw_deg": float(yaw),
                "elev_deg": float(elev),
                "cam_axis": cam_ax,
                "right_axis": right_ax,
                "up_axis": up_ax,
                "caption": caption,
                "opaque_px": opaque_px,
            }
        )

    pad_x, hdr_h, title_h, min_col_w = 12, 20, 24, 210
    col_widths = [max(min_col_w, im.width) for _, im in panels]
    total_w = pad_x + sum(cw + pad_x for cw in col_widths)
    max_h = max((im.height for _, im in panels), default=64)
    total_h = title_h + hdr_h + max_h + pad_x

    sheet = Image.new("RGB", (total_w, total_h), (12, 15, 20))
    sd = ImageDraw.Draw(sheet)
    conv_txt = f" | preset={current_axis_convention}" if current_axis_convention else ""
    sd.text(
        (pad_x, 6),
        f"{eff_aid} axis review (category={cat_key}, target_heading=+Y){conv_txt}",
        fill=(225, 236, 248),
    )

    x_cur = pad_x
    for (caption, im), cw in zip(panels, col_widths):
        sd.text((x_cur, title_h + 3), caption, fill=(210, 224, 238))
        px_off = x_cur + (cw - im.width) // 2
        py_off = title_h + hdr_h + (max_h - im.height) // 2
        sheet.paste(im, (px_off, py_off))
        x_cur += cw + pad_x

    png_path = out_p / f"{eff_aid}_orientation_review.png"
    json_path = out_p / f"{eff_aid}_orientation_review.json"
    _atomic_save_png(png_path, sheet)

    payload: dict[str, Any] = _json_safe(
        {
            "asset_id": eff_aid,
            "canonical_voxel_front": "+Y",
            "canonical_2d_heading": "+X (exported 2D stacks rotate voxel +Y axis to heading +X)",
            "studio_bounds_min": bmin,
            "studio_bounds_max": bmax,
            "category": cat_key,
            "discrimination_rules": list(_DISCRIMINATION_RULES[cat_key]),
            "current_axis_convention": current_axis_convention,
            "views": views_meta,
            "axis_fix_table": _AXIS_FIX_TABLE,
            "sheet_path": str(png_path),
            "json_path": str(json_path),
        }
    )
    _atomic_write_json(json_path, payload)
    return payload


# ---------------------------------------------------------------------------
# 7. Unified Motion QA Entrypoint
# ---------------------------------------------------------------------------


def _render_clip_rgba_and_emissive(
    src: _MotionSource,
    clip: dict[str, Any],
    yaw_deg: float,
    elev_deg: float,
) -> tuple[list[np.ndarray], list[np.ndarray]]:
    start = int(clip.get("start", 0))
    count = int(clip.get("count", 0))
    if count < 1:
        return [], []
    fidxs = [start + k for k in range(count)]
    pts_list = [_parts_world_bounds_points(src.parts_at(fi), src.canonical_dz) for fi in fidxs]
    pts_u = (
        np.concatenate([p for p in pts_list if p.shape[0] > 0], axis=0)
        if any(p.shape[0] > 0 for p in pts_list)
        else np.zeros((0, 3), dtype=np.float64)
    )
    hw, cxy = _compute_canvas_for_points(pts_u, yaw_deg, elev_deg, pad=4, min_size=16)

    rgba_frames: list[np.ndarray] = []
    em_frames: list[np.ndarray] = []
    for fi in fidxs:
        parts = src.parts_at(fi)
        dda = render_parts_orthographic_dda(
            parts,
            canvas_hw=hw,
            yaw_deg=yaw_deg,
            elev_deg=elev_deg,
            canonical_dz=src.canonical_dz,
            screen_center_xy=cxy,
            shaded=True,
        )
        rgba_frames.append(dda["rgba"])
        em_img = np.zeros(hw, dtype=np.float32)
        hp = dda["hit_part"]
        hv = dda["hit_vox"]
        for pi, cp in enumerate(parts):
            pm = dda["alpha"] & (hp == pi)
            if not pm.any():
                continue
            hvp = hv[pm]
            em_img[pm] = cp.emissive_mask[hvp[:, 0], hvp[:, 1], hvp[:, 2]]
        em_frames.append(em_img)
    return rgba_frames, em_frames


def run_motion_qa_bundle(
    source_or_bundle: Any,
    *,
    out_dir: str | Path | None = None,
    yaw_deg: float = 45.0,
    elev_deg: float | None = None,
    arcs_clip: str | None = None,
    focus_target: str | None = None,
    changes_only: bool = False,
    asset_id: str | None = None,
    motion_meta: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Run ground speed, per-clip boil, review keep/hidden audit, and optional diagnostic sheet renderers."""
    src = _MotionSource(source_or_bundle, motion_meta=motion_meta)
    eff_elev = float(elev_deg if elev_deg is not None else src.default_elev_deg)
    eff_aid = str(asset_id or src.asset_id)

    parts_by_frame: dict[int, list[CompiledCsgPart]] | None = None
    if not src.rig_frames and src.clips_meta:
        parts_by_frame = src.all_parts_by_frame()

    ground_speed = compute_ground_speed(
        src.rig_frames,
        src.clips_meta,
        canonical_dz=src.canonical_dz,
        elev_deg=eff_elev,
        parts_by_frame=parts_by_frame,
    )

    warnings: list[str] = []
    diagnostics: list[dict[str, Any]] = []

    for cid, gs in ground_speed.items():
        if gs.get("warning_flagged"):
            msg = f"Clip '{cid}' has uneven grounded stride speed (uneven={gs['uneven']:.3f} > 0.25)."
            warnings.append(msg)
            diagnostics.append(_make_diag("UNEVEN_GROUND_SPEED", msg, clip=cid, uneven=gs["uneven"]))

    boil: dict[str, dict[str, Any]] = {}
    for clip in src.clips_meta:
        if not isinstance(clip, dict):
            continue
        cid = str(clip.get("id", ""))
        if not cid or int(clip.get("count", 0)) < 3:
            continue
        rgba_f, em_f = _render_clip_rgba_and_emissive(src, clip, yaw_deg, eff_elev)
        b_res = compute_boil_metric(
            rgba_f,
            em_f,
            loop=bool(clip.get("loop", True)),
            is_idle=("idle" in cid.lower()),
        )
        boil[cid] = b_res
        if b_res["warning_flagged"]:
            msg = f"Clip '{cid}' boil ratio {b_res['boil_ratio']:.4f} exceeds {b_res['threshold']:.3f}."
            warnings.append(msg)
            diagnostics.append(_make_diag("HIGH_BOIL", msg, clip=cid, boil_ratio=b_res["boil_ratio"]))

    keep_audit: dict[str, Any] | None = None
    if isinstance(src.review, dict) and (src.review.get("keep") or src.review.get("critical_parts")):
        keep_audit = _audit_keep_and_hidden_src(src, src.review, elev_deg=eff_elev)
        for d in keep_audit.get("diagnostics") or []:
            diagnostics.append(d)
            warnings.append(str(d.get("message", "")))

    strict_review = bool(isinstance(src.review, dict) and src.review.get("strict", False))
    clearance_res = _audit_limb_clearance_src(src)
    for d in clearance_res.get("diagnostics") or []:
        d_fwd = dict(d)
        if not strict_review and d_fwd.get("severity") == "error":
            d_fwd["severity"] = "warning"
        diagnostics.append(d_fwd)
        warnings.append(str(d_fwd.get("message", "")))

    arcs_res: dict[str, Any] | None = None
    focus_res: dict[str, Any] | None = None
    changes_res: dict[str, Any] | None = None

    if out_dir is not None:
        od = Path(out_dir).expanduser().resolve()
        od.mkdir(parents=True, exist_ok=True)
        if arcs_clip:
            arcs_res = render_motion_arcs_sheet(
                source_or_bundle,
                arcs_clip,
                od / f"motion_arcs_{_safe_name(arcs_clip)}.png",
                yaw_deg=yaw_deg,
                elev_deg=eff_elev,
                motion_meta=motion_meta,
            )
        if focus_target:
            focus_res = render_focus_sheet(
                source_or_bundle,
                focus_target,
                od / f"focus_{_safe_name(focus_target)}.png",
                elev_deg=eff_elev,
                motion_meta=motion_meta,
            )
        if changes_only:
            changes_res = render_changes_sheet(
                source_or_bundle,
                od,
                asset_id=eff_aid,
                elev_deg=eff_elev,
                motion_meta=motion_meta,
            )

    return _json_safe(
        {
            "ground_speed": ground_speed,
            "boil": boil,
            "keep_audit": keep_audit,
            "clearance": clearance_res,
            "arcs": arcs_res,
            "focus": focus_res,
            "changes": changes_res,
            "warnings": warnings,
            "diagnostics": diagnostics,
        }
    )


# ---------------------------------------------------------------------------
# v1.7.2-s3 Motion QA 2.0: Biped Gait, Ablation, Handedness, Flicker & Identity
# Clean-Room MIT Attribution: Motion & identity QA gates cleanly inspired by
# `linyshdhhcb/PixelForge` (`v0.3.6`, MIT).
# ---------------------------------------------------------------------------


def audit_biped_walk_gait(
    rig_frames: list[dict[str, Any]],
    *,
    ground_z_tol: float = 1.5,
    attach_max_dist: float = 6.0,
) -> dict[str, Any]:
    """Audit biped walk gait across frame-wise joint positions (`arm_l`, `arm_r`, `leg_l`, `leg_r`, `torso`).

    Each entry in `rig_frames` is a dict mapping bone/part names to `[x, y, z]` world/local positions
    (and optional `foot_l_z`/`foot_r_z` or `shoulder_l`/`hip_l` attachment positions).
    Checks:
    1. Shoulder/hip attachment proximity to torso (`<= attach_max_dist`).
    2. Grounded stance foot on every frame (`min(leg_l_z, leg_r_z) <= ground_z_tol`).
    3. Arm-to-leg counter-swing (negative correlation / opposite sign of forward Y offset).
    4. Half-cycle phase swap (`frame[0]` vs `frame[N // 2]` reverses leading leg).
    """
    n = len(rig_frames)
    if n < 2:
        return {"ok": True, "frames_checked": n, "failures": [], "diagnostics": []}

    failures: list[str] = []
    leg_l_y: list[float] = []
    leg_r_y: list[float] = []
    arm_l_y: list[float] = []
    arm_r_y: list[float] = []
    min_foot_zs: list[float] = []
    max_attach_err = 0.0

    def _pt(fr: dict[str, Any], *keys: str) -> np.ndarray | None:
        for k in keys:
            v = fr.get(k)
            if isinstance(v, (list, tuple, np.ndarray)) and len(v) >= 3:
                return np.asarray(v[:3], dtype=np.float64)
        return None

    for fi, fr in enumerate(rig_frames):
        torso = _pt(fr, "torso", "chest", "pelvis", "root")
        ll = _pt(fr, "leg_l", "foot_l")
        lr = _pt(fr, "leg_r", "foot_r")
        al = _pt(fr, "arm_l", "hand_l")
        ar = _pt(fr, "arm_r", "hand_r")

        if torso is not None:
            for jname in ("shoulder_l", "shoulder_r", "hip_l", "hip_r"):
                jp = _pt(fr, jname)
                if jp is not None:
                    d = float(np.linalg.norm(jp - torso))
                    max_attach_err = max(max_attach_err, d)
                    if d > float(attach_max_dist):
                        failures.append(f"frame_{fi}:{jname}_detached({d:.2f}>{attach_max_dist:.1f})")

        if ll is not None and lr is not None:
            ty = float(torso[1]) if torso is not None else 0.0
            leg_l_y.append(float(ll[1]) - ty)
            leg_r_y.append(float(lr[1]) - ty)
            fz_l = float(fr.get("foot_l_z", ll[2]))
            fz_r = float(fr.get("foot_r_z", lr[2]))
            mz = min(fz_l, fz_r)
            min_foot_zs.append(mz)
            if mz > float(ground_z_tol):
                failures.append(f"frame_{fi}:no_grounded_stance_foot(min_z={mz:.2f})")

        if al is not None and ar is not None:
            ty = float(torso[1]) if torso is not None else 0.0
            arm_l_y.append(float(al[1]) - ty)
            arm_r_y.append(float(ar[1]) - ty)

    # Counter-swing check: arm_l moves opposite leg_l, arm_r moves opposite leg_r
    counter_swing_ok = True
    if len(leg_l_y) == len(arm_l_y) and len(leg_l_y) >= 2:
        ll_arr = np.asarray(leg_l_y, dtype=np.float64) - float(np.mean(leg_l_y))
        al_arr = np.asarray(arm_l_y, dtype=np.float64) - float(np.mean(arm_l_y))
        lr_arr = np.asarray(leg_r_y, dtype=np.float64) - float(np.mean(leg_r_y))
        ar_arr = np.asarray(arm_r_y, dtype=np.float64) - float(np.mean(arm_r_y))
        if float(np.linalg.norm(ll_arr)) > 1e-4 and float(np.linalg.norm(al_arr)) > 1e-4:
            corr_l = float(np.dot(ll_arr, al_arr) / (np.linalg.norm(ll_arr) * np.linalg.norm(al_arr)))
            if corr_l > -0.15:
                counter_swing_ok = False
                failures.append(f"counter_swing_left_broken(corr={corr_l:.2f})")
        if float(np.linalg.norm(lr_arr)) > 1e-4 and float(np.linalg.norm(ar_arr)) > 1e-4:
            corr_r = float(np.dot(lr_arr, ar_arr) / (np.linalg.norm(lr_arr) * np.linalg.norm(ar_arr)))
            if corr_r > -0.15:
                counter_swing_ok = False
                failures.append(f"counter_swing_right_broken(corr={corr_r:.2f})")

    # Half-cycle swap check: leg lead flips between frame 0 and frame N // 2
    half_swap_ok = True
    if len(leg_l_y) >= 4:
        mid = len(leg_l_y) // 2
        lead_0 = leg_l_y[0] - leg_r_y[0]
        lead_m = leg_l_y[mid] - leg_r_y[mid]
        if abs(lead_0) > 0.25 and abs(lead_m) > 0.25:
            if (lead_0 * lead_m) >= 0.0:
                half_swap_ok = False
                failures.append(f"half_cycle_swap_missing(lead0={lead_0:.2f},lead_mid={lead_m:.2f})")
        elif max(abs(a - b) for a, b in zip(leg_l_y, leg_r_y)) < 0.25:
            half_swap_ok = False
            failures.append("zero_leg_stride_separation")

    diagnostics: list[dict[str, Any]] = []
    if failures:
        diagnostics.append(
            _make_diag(
                "GAIT_BROKEN",
                f"Biped walk gait failed {len(failures)} check(s): {', '.join(failures[:4])}",
                severity="warning",
                failures=failures,
            )
        )

    return _json_safe(
        {
            "ok": len(failures) == 0,
            "frames_checked": n,
            "max_attach_err": round(max_attach_err, 4),
            "counter_swing_ok": counter_swing_ok,
            "half_cycle_swap_ok": half_swap_ok,
            "failures": failures,
            "diagnostics": diagnostics,
        }
    )


def audit_primary_motion_ablation(
    frames_full_rgba: list[np.ndarray],
    frames_frozen_rgba: list[np.ndarray],
    frames_without_rgba: list[np.ndarray] | None = None,
    *,
    part_id: str = "primary_part",
    alpha_threshold: int = 128,
) -> dict[str, Any]:
    """Prove animated part undergoes real geometric displacement rather than recolor-only pixel swapping.

    Compares `frames_full_rgba` against a `frozen` baseline (target part pinned to frame 0) and optional
    `without` baseline (target part removed). Emits `MOTION_RECOLOR_ONLY` if RGB pixels change across
    frames while silhouette occupancy XOR against `frozen` stays 0.
    """
    n = min(len(frames_full_rgba), len(frames_frozen_rgba))
    if n < 2:
        return {"ok": True, "part_id": part_id, "occ_xor_total": 0, "rgb_delta_total": 0, "diagnostics": []}

    occ_xor_total = 0
    rgb_delta_total = 0
    without_delta_total = 0

    for i in range(n):
        f_full = np.asarray(frames_full_rgba[i], dtype=np.uint8)
        f_froz = np.asarray(frames_frozen_rgba[i], dtype=np.uint8)
        m_full = f_full[..., 3] >= int(alpha_threshold)
        m_froz = f_froz[..., 3] >= int(alpha_threshold)
        occ_xor_total += int(np.logical_xor(m_full, m_froz).sum())
        both = m_full & m_froz
        if both.any():
            rgb_diff = np.any(f_full[both, :3] != f_froz[both, :3], axis=-1)
            rgb_delta_total += int(rgb_diff.sum())
        if frames_without_rgba is not None and i < len(frames_without_rgba):
            m_wo = np.asarray(frames_without_rgba[i], dtype=np.uint8)[..., 3] >= int(alpha_threshold)
            without_delta_total += int(np.logical_xor(m_full, m_wo).sum())

    recolor_only = (occ_xor_total == 0) and (rgb_delta_total > 0)
    diagnostics: list[dict[str, Any]] = []
    if recolor_only:
        diagnostics.append(
            _make_diag(
                "MOTION_RECOLOR_ONLY",
                f"Part '{part_id}' changed {rgb_delta_total} RGB pixels vs frozen baseline with 0 silhouette displacement (recolor-only fake motion).",
                severity="warning",
                part_id=part_id,
                occ_xor_total=occ_xor_total,
                rgb_delta_total=rgb_delta_total,
            )
        )

    return _json_safe(
        {
            "ok": not recolor_only,
            "part_id": part_id,
            "frames_checked": n,
            "occ_xor_total": int(occ_xor_total),
            "rgb_delta_total": int(rgb_delta_total),
            "without_presence_px": int(without_delta_total),
            "recolor_only": recolor_only,
            "diagnostics": diagnostics,
        }
    )


def audit_handedness_side_lock(
    part_centroids_by_frame: list[dict[str, list[float] | tuple[float, float, float]]],
    *,
    side_part_id: str,
    torso_part_id: str = "torso",
    expected_side: str = "right",
    min_offset: float = 0.25,
) -> dict[str, Any]:
    """Verify an asymmetric held item stays consistently locked to its declared side (`right` = +X, `left` = -X)."""
    exp = str(expected_side or "right").strip().lower()
    if exp not in ("left", "right"):
        raise ValueError(f"expected_side must be 'left' or 'right', got {expected_side!r}")
    sign = 1.0 if exp == "right" else -1.0

    violating_frames: list[int] = []
    signed_offsets: list[float] = []
    for fi, fr in enumerate(part_centroids_by_frame):
        sp = fr.get(side_part_id)
        if sp is None:
            continue
        tp = fr.get(torso_part_id, (0.0, 0.0, 0.0))
        dx = float(sp[0]) - float(tp[0])
        signed_offsets.append(round(dx, 4))
        if (dx * sign) < float(min_offset):
            violating_frames.append(fi)

    ok = len(violating_frames) == 0 and len(signed_offsets) > 0
    diagnostics: list[dict[str, Any]] = []
    if not ok and violating_frames:
        diagnostics.append(
            _make_diag(
                "IDENTITY_DRIFT",
                f"Handedness side-lock broken for '{side_part_id}' (expected {exp}): flipped on frame(s) {violating_frames[:6]}.",
                severity="warning",
                part_id=side_part_id,
                expected_side=exp,
                violating_frames=violating_frames,
            )
        )

    return _json_safe(
        {
            "ok": ok,
            "side_part_id": side_part_id,
            "expected_side": exp,
            "signed_offsets": signed_offsets,
            "violating_frames": violating_frames,
            "diagnostics": diagnostics,
        }
    )


def detect_one_frame_flicker(
    frames_rgba: list[np.ndarray],
    *,
    loop: bool = True,
    alpha_threshold: int = 128,
    max_box_dim: int = 3,
) -> dict[str, Any]:
    """Detect isolated <=3x3 pixel specks that appear in frame `t` only (absent in both `t-1` and `t+1`)."""
    from .png_extruder import label_connected_components_2d

    n = len(frames_rgba)
    if n < 3:
        return {"ok": True, "frames_checked": n, "flickers": [], "diagnostics": []}

    masks = [(np.asarray(f, dtype=np.uint8)[..., 3] >= int(alpha_threshold)) for f in frames_rgba]
    flickers: list[dict[str, Any]] = []
    t_range = range(n) if loop else range(1, n - 1)
    for t in t_range:
        prev_m = masks[(t - 1) % n]
        cur_m = masks[t]
        next_m = masks[(t + 1) % n]
        # Pixels present ONLY in frame t (absent in both neighbors)
        transient = cur_m & (~prev_m) & (~next_m)
        if not transient.any():
            continue
        # Only flag components isolated from the persistent core (not touching prev_m | next_m via 8-nbr)
        persist = prev_m | next_m
        p_per = np.pad(persist, 1, mode="constant", constant_values=False)
        near_persist = (
            p_per[:-2, :-2] | p_per[:-2, 1:-1] | p_per[:-2, 2:]
            | p_per[1:-1, :-2] | p_per[1:-1, 1:-1] | p_per[1:-1, 2:]
            | p_per[2:, :-2] | p_per[2:, 1:-1] | p_per[2:, 2:]
        )
        labels, n_cc = label_connected_components_2d(transient, connectivity=8)
        for cid in range(1, n_cc + 1):
            cm = labels == cid
            if (cm & near_persist).any():
                continue
            ys, xs = np.nonzero(cm)
            w = int(xs.max() - xs.min() + 1)
            h = int(ys.max() - ys.min() + 1)
            if w <= int(max_box_dim) and h <= int(max_box_dim):
                flickers.append(
                    {
                        "frame": int(t),
                        "area": int(ys.size),
                        "bounds": [int(xs.min()), int(ys.min()), int(xs.max()), int(ys.max())],
                    }
                )

    diagnostics: list[dict[str, Any]] = []
    if flickers:
        diagnostics.append(
            _make_diag(
                "ONE_FRAME_FLICKER",
                f"Detected {len(flickers)} isolated <=3x3 one-frame flicker speck(s) (first at frame {flickers[0]['frame']} {flickers[0]['bounds']}).",
                severity="warning",
                flicker_count=len(flickers),
                first_flicker=flickers[0],
            )
        )

    return _json_safe(
        {
            "ok": len(flickers) == 0,
            "frames_checked": n,
            "flickers": flickers[:16],
            "diagnostics": diagnostics,
        }
    )


def audit_character_identity_consistency(
    view_frames_rgba: dict[str, np.ndarray],
    *,
    alpha_threshold: int = 128,
    max_height_spread_ratio: float = 0.15,
    min_palette_overlap: float = 0.60,
) -> dict[str, Any]:
    """Audit character identity coherence across multiple views (`front`, `right`, `back`, `left`, `iso_*`).

    Checks:
    1. Vertical silhouette height consistency (`(max_h - min_h) / median_h <= max_height_spread_ratio`).
    2. Head / torso / leg third-band mass proportions across views.
    3. Quantized 4-bit RGB palette histogram intersection (`>= min_palette_overlap` between every view pair).
    """
    if len(view_frames_rgba) < 2:
        return {"ok": True, "views_checked": len(view_frames_rgba), "failures": [], "diagnostics": []}

    heights: dict[str, int] = {}
    band_ratios: dict[str, tuple[float, float, float]] = {}
    hists: dict[str, np.ndarray] = {}

    for vname, raw in sorted(view_frames_rgba.items()):
        arr = np.asarray(raw, dtype=np.uint8)
        fg = arr[..., 3] >= int(alpha_threshold)
        if not fg.any():
            continue
        ys, _ = np.nonzero(fg)
        y0, y1 = int(ys.min()), int(ys.max())
        vh = max(1, y1 - y0 + 1)
        heights[vname] = vh

        # 3 vertical bands: head [0..30%), torso [30..65%), legs [65..100%]
        crop_fg = fg[y0 : y1 + 1, :]
        b1 = max(1, int(round(vh * 0.30)))
        b2 = max(b1 + 1, int(round(vh * 0.65)))
        tot = float(max(1, int(crop_fg.sum())))
        band_ratios[vname] = (
            float(crop_fg[:b1].sum()) / tot,
            float(crop_fg[b1:b2].sum()) / tot,
            float(crop_fg[b2:].sum()) / tot,
        )

        # 4x4x4 = 64-bin quantized RGB color histogram
        pts = arr[fg, :3]
        bins = ((pts[:, 0] >> 6).astype(np.int32) << 4) | ((pts[:, 1] >> 6).astype(np.int32) << 2) | (pts[:, 2] >> 6).astype(np.int32)
        h_vec = np.bincount(bins, minlength=64).astype(np.float64)
        h_vec /= max(1.0, float(h_vec.sum()))
        hists[vname] = h_vec

    names = sorted(heights.keys())
    if len(names) < 2:
        return {"ok": True, "views_checked": len(names), "failures": [], "diagnostics": []}

    failures: list[str] = []
    h_vals = [heights[k] for k in names]
    med_h = float(statistics.median(h_vals))
    height_spread = (float(max(h_vals) - min(h_vals)) / max(1.0, med_h))
    if height_spread > float(max_height_spread_ratio):
        failures.append(f"height_spread={height_spread:.3f}>{max_height_spread_ratio:.2f}")

    min_pal_ov = 1.0
    worst_pair: tuple[str, str] | None = None
    for i in range(len(names)):
        for j in range(i + 1, len(names)):
            va, vb = names[i], names[j]
            ov = float(np.minimum(hists[va], hists[vb]).sum())
            if ov < min_pal_ov:
                min_pal_ov = ov
                worst_pair = (va, vb)
    if min_pal_ov < float(min_palette_overlap):
        failures.append(f"palette_overlap={min_pal_ov:.3f}<{min_palette_overlap:.2f}({worst_pair})")

    diagnostics: list[dict[str, Any]] = []
    if failures:
        diagnostics.append(
            _make_diag(
                "IDENTITY_DRIFT",
                f"Character identity drift across {len(names)} views: {', '.join(failures)}",
                severity="warning",
                height_spread=round(height_spread, 4),
                min_palette_overlap=round(min_pal_ov, 4),
                failures=failures,
            )
        )

    return _json_safe(
        {
            "ok": len(failures) == 0,
            "views_checked": len(names),
            "heights": heights,
            "height_spread_ratio": round(height_spread, 4),
            "min_palette_overlap": round(min_pal_ov, 4),
            "band_ratios": {k: [round(x, 3) for x in v] for k, v in band_ratios.items()},
            "failures": failures,
            "diagnostics": diagnostics,
        }
    )
