"""Shared data structures and serialization helpers for VoxelStack Studio."""

from __future__ import annotations

import copy
from dataclasses import dataclass, field
import math
from typing import Any

import numpy as np


@dataclass
class ViewBundle:
    """Aligned 4-view orthographic sprite sheet bundle.

    Coordinate convention:
        - views = [TOP, SIDE, FRONT, BACK], each uint8 RGBA:
          - TOP:   (D, W, 4) — row 0=BACK (y=0), row D-1=FRONT (y=D-1), col 0=LEFT (x=0), col W-1=RIGHT (x=W-1)
          - SIDE:  (H, D, 4) — left-facing; row 0=TOP (z=Z-1), row H-1=BOTTOM (z=0), col 0=FRONT (y=D-1), col D-1=BACK (y=0)
          - FRONT: (H, W, 4) — row 0=TOP (z=Z-1), row H-1=BOTTOM (z=0), col 0=LEFT (x=0), col W-1=RIGHT (x=W-1)
          - BACK:  (H, W, 4) — row 0=TOP (z=Z-1), row H-1=BOTTOM (z=0), col 0=RIGHT (x=W-1), col W-1=LEFT (x=0)
    """

    views: list[np.ndarray]
    W: int
    D: int
    H: int
    orig_W: int
    orig_D: int
    orig_H: int
    scale_used: float
    had_bg: bool
    raw_bboxes: list[tuple[int, int, int, int]]

    @property
    def top(self) -> np.ndarray:
        return self.views[0]

    @property
    def side(self) -> np.ndarray:
        return self.views[1]

    @property
    def front(self) -> np.ndarray:
        return self.views[2]

    @property
    def back(self) -> np.ndarray:
        return self.views[3]


@dataclass
class VoxelVolume:
    """Carved 3D voxel occupancy volume and protection metadata.

    Array layout (Z, D, W):
        - z=0 bottom .. z=Z-1 top
        - y=0 BACK (top of TOP view) .. y=D-1 FRONT (bottom of TOP view)
        - x=0 LEFT .. x=W-1 RIGHT
    """

    occ: np.ndarray
    thin_mask: np.ndarray
    view_bundle: ViewBundle
    z_height_px: int
    cavity_applied_mask: np.ndarray | None = None


@dataclass
class ShapeSpec:
    """Normalized 3D primitive (0..1 canonical space) for part region carving."""

    type: str = "cylinder"  # "cylinder" | "box"
    cx: float = 0.5
    cy: float = 0.5
    radius: float = 0.2
    x0: float = 0.0
    x1: float = 1.0
    y0: float = 0.0
    y1: float = 1.0
    z0: float = 0.0
    z1: float = 1.0


@dataclass
class MotionSpec:
    """Articulation and animation specification for a part or composite layer."""

    mode: str = "static"       # "static" | "spin" | "sweep" | "scan_pause" | "piston"
    axis: str = "z"            # "z" | "x" | "y"
    direction: int = 1         # 1 | -1
    speed_deg_s: float = 0.0
    sweep_deg: float = 60.0
    frame_count: int = 1
    symmetry_period: int = 360  # 360 | 180 | 90
    pause_sec: float = 0.6
    stroke_px: float = 4.0


@dataclass
class LayerTransform:
    """3D placement and pivot transform for a composite LayerSpec."""

    x: float = 0.0
    y: float = 0.0
    z: int | float = 0
    scale: float = 1.0
    yaw_deg: float = 0.0
    pivot: tuple[float, float] = (0.5, 0.5)
    pivot_z: float = 0.5


def _default_layer_transform_dict() -> dict[str, Any]:
    return {
        "x": 0.0,
        "y": 0.0,
        "z": 0,
        "scale": 1.0,
        "yaw_deg": 0.0,
        "pivot": [0.5, 0.5],
        "pivot_z": 0.5,
    }


@dataclass
class LayerSpec:
    """Unified composite layer entry stored in `asset_overrides['layers']`."""

    id: str = "layer_1"
    name: str = "Layer"
    source_kind: str = "four_view"  # "four_view" | "sculta_3d_glb" | "vox_3d"
    asset_id: str = ""
    source_path: str = ""
    bundle_dir: str = ""
    parent_id: str = "base_hull"
    visible: bool = True
    transform: dict[str, Any] = field(default_factory=_default_layer_transform_dict)
    geometry_overrides: dict[str, Any] = field(default_factory=dict)
    motion: MotionSpec = field(default_factory=MotionSpec)
    mirror_x: bool = False


@dataclass
class SocketSpec:
    """Articulated muzzle, exhaust, light, or custom attachment point in canonical 1.0x space."""

    id: str = "socket_1"
    name: str = "Socket"
    kind: str = "muzzle"       # "muzzle" | "exhaust" | "light" | "custom"
    parent_id: str = "base_hull"
    offset_1x_px: tuple[float, float] = (0.0, 0.0)
    z_1x_px: float = 0.0
    yaw_deg: float = 0.0
    color: str = "#38e8ff"
    fire_group: str = "main"
    fire_order: int = 0
    draw_layer: str = "auto"   # "auto" | "front" | "back"


@dataclass
class RecoilSpec:
    """Per-part recoil impulse and firing cadence specification."""

    enabled: bool = False
    distance_px: float = 6.0   # clamped 0..64
    duration_ms: int = 180     # clamped 40..2000
    fire_mode: str = "alternate"  # "alternate" | "simultaneous"
    rpm: int = 120             # clamped 10..2400


@dataclass
class PartRegion:
    """Articulated or isolated 3D part region defined as a union of ShapeSpecs."""

    id: str
    name: str
    motion_type: str = "turret"  # "static" | "turret" | "rotor" | "radar"
    pivot: tuple[float, float] = (0.5, 0.5)
    shapes: list[ShapeSpec] = field(default_factory=list)
    override_rounding: float | None = None
    override_hollow: bool | None = None
    visible: bool = True
    parent_id: str = "base_hull"
    motion: MotionSpec | None = None


@dataclass
class BakedPart:
    """Shaded, tight-cropped multi-map slice stack for a single asset part."""

    id: str
    name: str
    motion_type: str
    color: np.ndarray        # (Zs, Yp, Xp, 4) uint8
    normal: np.ndarray       # (Zs, Yp, Xp, 4) uint8
    emissive: np.ndarray     # (Zs, Yp, Xp, 4) uint8
    team_mask: np.ndarray    # (Zs, Yp, Xp, 4) uint8
    ao: np.ndarray           # (Zs, Yp, Xp) float32
    tight_box_xy: tuple[int, int, int, int]  # (x0, y0, x1, y1) in working grid
    z_start: int
    z_end: int
    pivot_xy: tuple[float, float]            # in part-local pixels
    attach_offset_xy: tuple[float, float]    # part pivot minus canonical asset center in working pixels
    z_offset: int
    parent_id: str | None = None
    local_anchor_xy: tuple[float, float] = (0.0, 0.0)
    motion: MotionSpec | None = None
    frame_count: int = 1
    slices_per_frame: int = 0
    source_kind: str = "cut_part"
    grid_size: tuple[int, int] = (0, 0)  # full (gw, gd) before tight_box_xy crop
    baked_layer_scale: float = 1.0       # layer.transform.scale baked into this part
    pivot_z_local: float | None = None   # local Z pivot slice in 0..slices_per_frame
    z_base_local: float = 0.0            # physical solid base z_lo inside local 0..slices_per_frame
    albedo_ao: np.ndarray | None = None      # optional (Zs, Yp, Xp, 3) uint8 unlit Albedo * eff_AO for Path B .vsvox
    material_ids: np.ndarray | None = None   # optional (Zs, Yp, Xp) uint8 4-bit MaterialID (0..15)
    caster_layer_default: int = 0            # 0 = GROUND (G=0 shadow), 1 = ELEVATED (aircraft G=altitude)

    def __post_init__(self) -> None:
        self.frame_count = max(1, int(self.frame_count))
        if int(self.slices_per_frame) <= 0:
            n_slices = int(self.color.shape[0]) if hasattr(self.color, "shape") and len(self.color.shape) >= 1 else 0
            self.slices_per_frame = n_slices // max(1, self.frame_count)
        else:
            self.slices_per_frame = int(self.slices_per_frame)


@dataclass
class MeshPartSpec:
    """Metadata and 3D mesh geometry for a named Sculta/GLB part."""

    id: str
    raw_id: str
    name: str
    node_name: str
    motion_type: str = "static"  # "static" | "turret" | "rotor" | "radar"
    pivot_norm: tuple[float, float] = (0.5, 0.5)
    triangle_count: int = 0
    voxel_count: int = 0
    world_bounds_min: tuple[float, float, float] | None = None
    world_bounds_max: tuple[float, float, float] | None = None


def shape_spec_from_dict(d: dict[str, Any] | ShapeSpec) -> ShapeSpec:
    """Deserialize a ShapeSpec from a JSON-compatible dictionary."""
    if isinstance(d, ShapeSpec):
        return ShapeSpec(
            type=str(d.type),
            cx=float(d.cx),
            cy=float(d.cy),
            radius=float(d.radius),
            x0=float(d.x0),
            x1=float(d.x1),
            y0=float(d.y0),
            y1=float(d.y1),
            z0=float(d.z0),
            z1=float(d.z1),
        )
    stype = str(d.get("type", "cylinder")).lower()
    if stype not in ("cylinder", "box"):
        stype = "cylinder"
    return ShapeSpec(
        type=stype,
        cx=float(d.get("cx", 0.5)),
        cy=float(d.get("cy", 0.5)),
        radius=float(d.get("radius", 0.2)),
        x0=float(d.get("x0", 0.0)),
        x1=float(d.get("x1", 1.0)),
        y0=float(d.get("y0", 0.0)),
        y1=float(d.get("y1", 1.0)),
        z0=float(d.get("z0", 0.0)),
        z1=float(d.get("z1", 1.0)),
    )


def shape_spec_to_dict(s: ShapeSpec) -> dict[str, Any]:
    """Serialize a ShapeSpec to a clean JSON-compatible dictionary."""
    return {
        "type": str(s.type),
        "cx": float(s.cx),
        "cy": float(s.cy),
        "radius": float(s.radius),
        "x0": float(s.x0),
        "x1": float(s.x1),
        "y0": float(s.y0),
        "y1": float(s.y1),
        "z0": float(s.z0),
        "z1": float(s.z1),
    }


_LEGACY_MOTION_DEFAULTS: dict[str, dict[str, Any]] = {
    "static": {
        "mode": "static",
        "axis": "z",
        "direction": 1,
        "speed_deg_s": 0.0,
        "sweep_deg": 60.0,
        "frame_count": 1,
        "symmetry_period": 360,
    },
    "turret": {
        "mode": "sweep",
        "axis": "z",
        "direction": 1,
        "speed_deg_s": 83.0,
        "sweep_deg": 60.0,
        "frame_count": 1,
        "symmetry_period": 360,
    },
    "rotor": {
        "mode": "spin",
        "axis": "z",
        "direction": 1,
        "speed_deg_s": 470.0,
        "sweep_deg": 60.0,
        "frame_count": 1,
        "symmetry_period": 360,
    },
    "radar": {
        "mode": "spin",
        "axis": "z",
        "direction": 1,
        "speed_deg_s": 106.0,
        "sweep_deg": 60.0,
        "frame_count": 1,
        "symmetry_period": 360,
    },
}


def motion_spec_from_dict(
    d: dict[str, Any] | MotionSpec | None,
    legacy_motion_type: str = "static",
) -> MotionSpec:
    """Deserialize a MotionSpec from a dictionary or MotionSpec with legacy motion_type fallback."""
    legacy_key = str(legacy_motion_type or "static").strip().lower()
    base = _LEGACY_MOTION_DEFAULTS.get(legacy_key, _LEGACY_MOTION_DEFAULTS["static"])

    if d is None:
        return MotionSpec(**base)

    if isinstance(d, MotionSpec):
        raw: dict[str, Any] = {
            "mode": d.mode,
            "axis": d.axis,
            "direction": d.direction,
            "speed_deg_s": d.speed_deg_s,
            "sweep_deg": d.sweep_deg,
            "frame_count": d.frame_count,
            "symmetry_period": d.symmetry_period,
            "pause_sec": d.pause_sec,
            "stroke_px": d.stroke_px,
        }
    elif isinstance(d, dict):
        raw = d
    else:
        return MotionSpec(**base)

    mode = str(raw.get("mode", base["mode"]) or base["mode"]).strip().lower()
    if mode not in ("static", "spin", "sweep", "scan_pause", "piston"):
        mode = base["mode"]

    axis = str(raw.get("axis", base["axis"]) or base["axis"]).strip().lower()
    if axis not in ("z", "x", "y"):
        axis = base["axis"]

    raw_dir = raw.get("direction", base["direction"])
    try:
        direction = -1 if int(raw_dir) < 0 else 1
    except (TypeError, ValueError):
        direction = int(base["direction"])

    raw_speed = raw.get("speed_deg_s", base["speed_deg_s"])
    try:
        speed_deg_s = float(raw_speed)
    except (TypeError, ValueError):
        speed_deg_s = float(base["speed_deg_s"])

    raw_sweep = raw.get("sweep_deg", base["sweep_deg"])
    try:
        sweep_deg = float(raw_sweep)
    except (TypeError, ValueError):
        sweep_deg = float(base["sweep_deg"])

    raw_frames = raw.get("frame_count", base["frame_count"])
    try:
        frame_count = max(1, int(raw_frames))
    except (TypeError, ValueError):
        frame_count = int(base["frame_count"])

    raw_sym = raw.get("symmetry_period", base["symmetry_period"])
    try:
        symmetry_period = int(raw_sym)
    except (TypeError, ValueError):
        symmetry_period = int(base["symmetry_period"])
    if symmetry_period not in (360, 180, 90):
        symmetry_period = 360

    raw_pause = raw.get("pause_sec", 0.6)
    try:
        pause_sec = float(raw_pause) if not isinstance(raw_pause, bool) else 0.6
    except (TypeError, ValueError):
        pause_sec = 0.6
    if not math.isfinite(pause_sec):
        pause_sec = 0.6
    pause_sec = max(0.0, min(30.0, pause_sec))

    raw_stroke = raw.get("stroke_px", 4.0)
    try:
        stroke_px = float(raw_stroke) if not isinstance(raw_stroke, bool) else 4.0
    except (TypeError, ValueError):
        stroke_px = 4.0
    if not math.isfinite(stroke_px):
        stroke_px = 4.0
    stroke_px = max(0.0, min(64.0, stroke_px))

    return MotionSpec(
        mode=mode,
        axis=axis,
        direction=direction,
        speed_deg_s=speed_deg_s,
        sweep_deg=sweep_deg,
        frame_count=frame_count,
        symmetry_period=symmetry_period,
        pause_sec=pause_sec,
        stroke_px=stroke_px,
    )


def motion_spec_to_dict(m: MotionSpec | dict[str, Any] | None) -> dict[str, Any]:
    """Serialize a MotionSpec to a clean JSON-compatible dictionary."""
    spec = motion_spec_from_dict(m)
    out: dict[str, Any] = {
        "mode": str(spec.mode),
        "axis": str(spec.axis),
        "direction": -1 if int(spec.direction) < 0 else 1,
        "speed_deg_s": float(spec.speed_deg_s),
        "sweep_deg": float(spec.sweep_deg),
        "frame_count": max(1, int(spec.frame_count)),
        "symmetry_period": (
            int(spec.symmetry_period) if int(spec.symmetry_period) in (360, 180, 90) else 360
        ),
    }
    if spec.mode == "scan_pause":
        out["pause_sec"] = float(spec.pause_sec)
    elif spec.mode == "piston":
        out["stroke_px"] = float(spec.stroke_px)
    return out


def layer_transform_from_dict(d: dict[str, Any] | LayerTransform | None) -> LayerTransform:
    """Deserialize a LayerTransform from a dictionary or LayerTransform instance."""
    if d is None:
        return LayerTransform()
    if isinstance(d, LayerTransform):
        raw_piv = d.pivot
        piv = (
            (float(raw_piv[0]), float(raw_piv[1]))
            if isinstance(raw_piv, (list, tuple)) and len(raw_piv) >= 2
            else (0.5, 0.5)
        )
        z_f = float(d.z)
        z_val: int | float = int(z_f) if z_f.is_integer() else z_f
        return LayerTransform(
            x=float(d.x),
            y=float(d.y),
            z=z_val,
            scale=max(0.05, float(d.scale)),
            yaw_deg=float(d.yaw_deg),
            pivot=piv,
            pivot_z=max(0.0, min(1.0, float(getattr(d, "pivot_z", 0.5)))),
        )
    if not isinstance(d, dict):
        return LayerTransform()

    raw_piv = d.get("pivot", (0.5, 0.5))
    if isinstance(raw_piv, (list, tuple)) and len(raw_piv) >= 2:
        pivot = (
            max(0.0, min(1.0, float(raw_piv[0]))),
            max(0.0, min(1.0, float(raw_piv[1]))),
        )
    else:
        pivot = (0.5, 0.5)

    try:
        pivot_z = max(0.0, min(1.0, float(d.get("pivot_z", 0.5))))
    except (TypeError, ValueError):
        pivot_z = 0.5

    try:
        z_f = float(d.get("z", 0))
    except (TypeError, ValueError):
        z_f = 0.0
    z_val = int(z_f) if z_f.is_integer() else z_f

    return LayerTransform(
        x=float(d.get("x", 0.0)),
        y=float(d.get("y", 0.0)),
        z=z_val,
        scale=max(0.05, float(d.get("scale", 1.0))),
        yaw_deg=float(d.get("yaw_deg", 0.0)),
        pivot=pivot,
        pivot_z=pivot_z,
    )


def layer_transform_to_dict(t: LayerTransform | dict[str, Any] | None) -> dict[str, Any]:
    """Serialize a LayerTransform to a clean JSON-compatible dictionary."""
    lt = layer_transform_from_dict(t)
    z_f = float(lt.z)
    z_val: int | float = int(z_f) if z_f.is_integer() else z_f
    return {
        "x": float(lt.x),
        "y": float(lt.y),
        "z": z_val,
        "scale": float(lt.scale),
        "yaw_deg": float(lt.yaw_deg),
        "pivot": [float(lt.pivot[0]), float(lt.pivot[1])],
        "pivot_z": float(lt.pivot_z),
    }


def layer_spec_from_dict(d: dict[str, Any] | LayerSpec) -> LayerSpec:
    """Deserialize a LayerSpec from a JSON-compatible dictionary or LayerSpec."""
    if isinstance(d, LayerSpec):
        source_kind = str(d.source_kind or "four_view").strip().lower()
        if source_kind not in ("four_view", "sculta_3d_glb", "vox_3d"):
            source_kind = "four_view"
        return LayerSpec(
            id=str(d.id or "layer_1"),
            name=str(d.name or d.id or "Layer"),
            source_kind=source_kind,
            asset_id=str(d.asset_id or ""),
            source_path=str(d.source_path or ""),
            bundle_dir=str(d.bundle_dir or ""),
            parent_id=str(d.parent_id or "base_hull"),
            visible=bool(d.visible),
            transform=layer_transform_to_dict(d.transform),
            geometry_overrides=(
                copy.deepcopy(d.geometry_overrides)
                if isinstance(d.geometry_overrides, dict)
                else {}
            ),
            motion=motion_spec_from_dict(d.motion),
            mirror_x=bool(getattr(d, "mirror_x", False)),
        )

    if not isinstance(d, dict):
        return LayerSpec()

    lid = str(d.get("id") or "layer_1")
    name = str(d.get("name") or lid)
    source_kind = str(d.get("source_kind", "four_view") or "four_view").strip().lower()
    if source_kind not in ("four_view", "sculta_3d_glb", "vox_3d"):
        source_kind = "four_view"

    geom_ov = d.get("geometry_overrides")
    geometry_overrides = copy.deepcopy(geom_ov) if isinstance(geom_ov, dict) else {}

    legacy_mt = str(d.get("motion_type", "static") or "static")
    motion = motion_spec_from_dict(d.get("motion"), legacy_motion_type=legacy_mt)

    return LayerSpec(
        id=lid,
        name=name,
        source_kind=source_kind,
        asset_id=str(d.get("asset_id", "") or ""),
        source_path=str(d.get("source_path", "") or ""),
        bundle_dir=str(d.get("bundle_dir", "") or ""),
        parent_id=str(d.get("parent_id", "base_hull") or "base_hull"),
        visible=bool(d.get("visible", True)),
        transform=layer_transform_to_dict(d.get("transform")),
        geometry_overrides=geometry_overrides,
        motion=motion,
        mirror_x=bool(d.get("mirror_x", False)),
    )


def layer_spec_to_dict(layer: LayerSpec | dict[str, Any]) -> dict[str, Any]:
    """Serialize a LayerSpec to a clean JSON-compatible dictionary."""
    spec = layer_spec_from_dict(layer)
    return {
        "id": str(spec.id),
        "name": str(spec.name),
        "source_kind": str(spec.source_kind),
        "asset_id": str(spec.asset_id),
        "source_path": str(spec.source_path),
        "bundle_dir": str(spec.bundle_dir),
        "parent_id": str(spec.parent_id),
        "visible": bool(spec.visible),
        "transform": layer_transform_to_dict(spec.transform),
        "geometry_overrides": copy.deepcopy(spec.geometry_overrides),
        "motion": motion_spec_to_dict(spec.motion),
        "mirror_x": bool(spec.mirror_x),
    }


def part_region_from_dict(d: dict[str, Any] | PartRegion) -> PartRegion:
    """Deserialize a PartRegion from a JSON-compatible dictionary."""
    if isinstance(d, PartRegion):
        motion = (
            None
            if d.motion is None
            else motion_spec_from_dict(d.motion, legacy_motion_type=str(d.motion_type))
        )
        return PartRegion(
            id=str(d.id),
            name=str(d.name),
            motion_type=str(d.motion_type),
            pivot=(float(d.pivot[0]), float(d.pivot[1])),
            shapes=[shape_spec_from_dict(s) for s in d.shapes],
            override_rounding=(
                None if d.override_rounding is None else float(d.override_rounding)
            ),
            override_hollow=(
                None if d.override_hollow is None else bool(d.override_hollow)
            ),
            visible=bool(d.visible),
            parent_id=str(getattr(d, "parent_id", "base_hull") or "base_hull"),
            motion=motion,
        )

    raw_pivot = d.get("pivot", (0.5, 0.5))
    if isinstance(raw_pivot, (list, tuple)) and len(raw_pivot) >= 2:
        pivot = (float(raw_pivot[0]), float(raw_pivot[1]))
    else:
        pivot = (0.5, 0.5)

    raw_shapes = d.get("shapes", []) or []
    shapes = [shape_spec_from_dict(s) for s in raw_shapes]

    ov_round = d.get("override_rounding", None)
    override_rounding = None if ov_round is None or ov_round == "" else float(ov_round)

    ov_hollow = d.get("override_hollow", None)
    override_hollow = None if ov_hollow is None or ov_hollow == "" else bool(ov_hollow)

    pid = str(d.get("id", "part"))
    name = str(d.get("name", pid))
    motion_type = str(d.get("motion_type", "turret"))
    if motion_type not in ("static", "turret", "rotor", "radar"):
        motion_type = "turret"

    parent_id = str(d.get("parent_id", "base_hull") or "base_hull")
    raw_motion = d.get("motion", None)
    motion = (
        None
        if raw_motion is None
        else motion_spec_from_dict(raw_motion, legacy_motion_type=motion_type)
    )

    return PartRegion(
        id=pid,
        name=name,
        motion_type=motion_type,
        pivot=pivot,
        shapes=shapes,
        override_rounding=override_rounding,
        override_hollow=override_hollow,
        visible=bool(d.get("visible", True)),
        parent_id=parent_id,
        motion=motion,
    )


def part_region_to_dict(p: PartRegion) -> dict[str, Any]:
    """Serialize a PartRegion to a clean JSON-compatible dictionary."""
    out: dict[str, Any] = {
        "id": str(p.id),
        "name": str(p.name),
        "motion_type": str(p.motion_type),
        "parent_id": str(getattr(p, "parent_id", "base_hull") or "base_hull"),
        "pivot": [float(p.pivot[0]), float(p.pivot[1])],
        "shapes": [shape_spec_to_dict(s) for s in p.shapes],
        "override_rounding": (
            None if p.override_rounding is None else float(p.override_rounding)
        ),
        "override_hollow": (
            None if p.override_hollow is None else bool(p.override_hollow)
        ),
        "visible": bool(p.visible),
    }
    if getattr(p, "motion", None) is not None:
        out["motion"] = motion_spec_to_dict(p.motion)
    return out


_VALID_SOCKET_KINDS = {"muzzle", "exhaust", "light", "custom"}
_VALID_DRAW_LAYERS = {"auto", "front", "back"}


def socket_spec_from_dict(d: dict[str, Any] | SocketSpec | None) -> SocketSpec:
    """Deserialize and validate a SocketSpec from a dictionary or SocketSpec."""
    if d is None:
        return SocketSpec()
    if isinstance(d, SocketSpec):
        raw: dict[str, Any] = {
            "id": d.id,
            "name": d.name,
            "kind": d.kind,
            "parent_id": d.parent_id,
            "offset_1x_px": d.offset_1x_px,
            "z_1x_px": d.z_1x_px,
            "yaw_deg": d.yaw_deg,
            "color": d.color,
            "fire_group": d.fire_group,
            "fire_order": d.fire_order,
            "draw_layer": d.draw_layer,
        }
    elif isinstance(d, dict):
        raw = d
    else:
        return SocketSpec()

    sid = str(raw.get("id") or "socket_1").strip() or "socket_1"
    name = str(raw.get("name") or sid).strip() or sid
    kind = str(raw.get("kind", "muzzle") or "muzzle").strip().lower()
    if kind not in _VALID_SOCKET_KINDS:
        kind = "muzzle"

    parent_id = str(raw.get("parent_id", "base_hull") or "base_hull").strip() or "base_hull"

    raw_off = raw.get("offset_1x_px", (0.0, 0.0))
    offset_1x_px = (0.0, 0.0)
    if isinstance(raw_off, (list, tuple)) and len(raw_off) >= 2:
        try:
            offset_1x_px = (float(raw_off[0]), float(raw_off[1]))
        except (TypeError, ValueError):
            offset_1x_px = (0.0, 0.0)

    try:
        z_1x_px = float(raw.get("z_1x_px", 0.0))
    except (TypeError, ValueError):
        z_1x_px = 0.0

    try:
        yaw_deg = float(raw.get("yaw_deg", 0.0))
    except (TypeError, ValueError):
        yaw_deg = 0.0

    color = str(raw.get("color", "#38e8ff") or "#38e8ff").strip() or "#38e8ff"
    fire_group = str(raw.get("fire_group", "main") or "main").strip() or "main"

    try:
        fire_order = int(raw.get("fire_order", 0))
    except (TypeError, ValueError):
        fire_order = 0

    draw_layer = str(raw.get("draw_layer", "auto") or "auto").strip().lower()
    if draw_layer not in _VALID_DRAW_LAYERS:
        draw_layer = "auto"

    return SocketSpec(
        id=sid,
        name=name,
        kind=kind,
        parent_id=parent_id,
        offset_1x_px=offset_1x_px,
        z_1x_px=z_1x_px,
        yaw_deg=yaw_deg,
        color=color,
        fire_group=fire_group,
        fire_order=fire_order,
        draw_layer=draw_layer,
    )


def socket_spec_to_dict(s: SocketSpec | dict[str, Any] | None) -> dict[str, Any]:
    """Serialize a SocketSpec to a clean JSON-compatible dictionary."""
    spec = socket_spec_from_dict(s)
    return {
        "id": str(spec.id),
        "name": str(spec.name),
        "kind": str(spec.kind),
        "parent_id": str(spec.parent_id),
        "offset_1x_px": [float(spec.offset_1x_px[0]), float(spec.offset_1x_px[1])],
        "z_1x_px": float(spec.z_1x_px),
        "yaw_deg": float(spec.yaw_deg),
        "color": str(spec.color),
        "fire_group": str(spec.fire_group),
        "fire_order": int(spec.fire_order),
        "draw_layer": str(spec.draw_layer),
    }


def recoil_spec_from_dict(d: dict[str, Any] | RecoilSpec | None) -> RecoilSpec:
    """Deserialize and clamp a RecoilSpec from a dictionary or RecoilSpec."""
    if d is None:
        return RecoilSpec()
    if isinstance(d, RecoilSpec):
        raw: dict[str, Any] = {
            "enabled": d.enabled,
            "distance_px": d.distance_px,
            "duration_ms": d.duration_ms,
            "fire_mode": d.fire_mode,
            "rpm": d.rpm,
        }
    elif isinstance(d, dict):
        raw = d
    else:
        return RecoilSpec()

    enabled = bool(raw.get("enabled", False))
    try:
        distance_px = max(0.0, min(64.0, float(raw.get("distance_px", 6.0))))
    except (TypeError, ValueError):
        distance_px = 6.0

    try:
        duration_ms = max(40, min(2000, int(round(float(raw.get("duration_ms", 180))))))
    except (TypeError, ValueError):
        duration_ms = 180

    fire_mode = str(raw.get("fire_mode", "alternate") or "alternate").strip().lower()
    if fire_mode not in ("alternate", "simultaneous"):
        fire_mode = "alternate"

    try:
        rpm = max(10, min(2400, int(round(float(raw.get("rpm", 120))))))
    except (TypeError, ValueError):
        rpm = 120

    return RecoilSpec(
        enabled=enabled,
        distance_px=distance_px,
        duration_ms=duration_ms,
        fire_mode=fire_mode,
        rpm=rpm,
    )


def recoil_spec_to_dict(r: RecoilSpec | dict[str, Any] | None) -> dict[str, Any]:
    """Serialize a RecoilSpec to a clean JSON-compatible dictionary."""
    spec = recoil_spec_from_dict(r)
    return {
        "enabled": bool(spec.enabled),
        "distance_px": float(spec.distance_px),
        "duration_ms": int(spec.duration_ms),
        "fire_mode": str(spec.fire_mode),
        "rpm": int(spec.rpm),
    }
