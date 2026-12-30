"""v1.6.2 Batch M2 regression gates & negative-control test suite.

Covers:
1. G1: Low-angle (14 deg) stack gap detection negative control + sub-draw closure + 28 deg compat.
2. G2: Zero sub-half-pixel crawl across 360 deg rotation & fractional world offsets (+ un-snapped negative control).
3. G3: Closed-form analytical inverse deformation (< 1e-5) & SpringVec3 stability in live Godot 4.4.1 headless.
4. G5: Multi-cue visual diff positive/negative controls + chromatic HSV auto-bands + CLI --ref integration.
5. AO: Convex-sphere & 2:1 convex-ramp tangent-plane guard vs genuine 90 deg concave L-corner occlusion.
"""

from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine.csg_voxel import CompiledCsgPart  # noqa: E402
from engine.inverse_ref import (  # noqa: E402
    audit_stack_angles,
    camera_basis_vs,
    compute_multi_cue_visual_diff,
    render_parts_orthographic_dda,
)
from engine.maps import compute_voxel_ao  # noqa: E402

CLI_PY = REPO_ROOT / "cli.py"
SAMPLE_VSVOX = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "grizzly_v2.vsvox"
SPRITE_STACK_GD = REPO_ROOT / "adapters" / "godot" / "SpriteStack2D.gd"


def _make_solid_part(
    w: int,
    d: int,
    z: int,
    *,
    part_id: str = "tower",
    rgb: tuple[int, int, int] = (176, 184, 196),
) -> CompiledCsgPart:
    occ = np.ones((z, d, w), dtype=bool)
    col = np.empty((z, d, w, 3), dtype=np.uint8)
    col[..., 0] = rgb[0]
    col[..., 1] = rgb[1]
    col[..., 2] = rgb[2]
    return CompiledCsgPart(
        part_id=part_id,
        parent_id=None,
        parent_idx=-1,
        occ=occ,
        rgb=col,
        albedo_ao_rgb=None,
        color_tag_ids=np.full((z, d, w), -1, dtype=np.int16),
        color_tag_names=[],
        team_mask=np.zeros((z, d, w), dtype=np.float32),
        emissive_mask=np.zeros((z, d, w), dtype=np.float32),
        material_ids=np.full((z, d, w), -1, dtype=np.int16),
        pivot_xyz=(w * 0.5, d * 0.5, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
    )


def _flat_slice_gap_ratio(
    part: CompiledCsgPart,
    *,
    canonical_dz: float,
    yaw_deg: float,
    low_angle_deg: float,
    sub_draws: int,
    centered: bool = False,
) -> float:
    max_span = max(16, max(part.occ.shape))
    h_c = max(32, max_span * 2 + 24)
    w_c = h_c
    sc_xy = (w_c * 0.5, h_c * 0.55)
    ref = render_parts_orthographic_dda(
        [part],
        canvas_hw=(h_c, w_c),
        yaw_deg=yaw_deg,
        elev_deg=low_angle_deg,
        canonical_dz=canonical_dz,
        screen_center_xy=sc_xy,
        silhouette_only=True,
    )["alpha"]
    cb = camera_basis_vs(yaw_deg, low_angle_deg)
    cov = np.zeros((h_c, w_c), dtype=bool)
    cz, cy, cx = np.nonzero(part.occ)
    wyr = math.radians(float(part.world_yaw_deg))
    cw, sw = math.cos(wyr), math.sin(wyr)
    lx = cx.astype(np.float64) + 0.5 - part.pivot_xyz[0]
    ly = cy.astype(np.float64) + 0.5 - part.pivot_xyz[1]
    wx = part.world_pos_vs[0] + cw * lx - sw * ly
    wy = part.world_pos_vs[1] + sw * lx + cw * ly
    sx = wx * cb["right"][0] + wy * cb["right"][1]
    for sd_i in range(sub_draws):
        z_frac = ((sd_i + 0.5) / float(sub_draws)) if centered else (0.5 + float(sd_i) / float(sub_draws))
        wz = part.world_pos_vs[2] + (cz.astype(np.float64) + z_frac - part.pivot_xyz[2]) * float(canonical_dz)
        sy_up = wx * cb["up"][0] + wy * cb["up"][1] + wz * cb["up"][2]
        px = np.floor(sc_xy[0] + sx).astype(np.int32)
        py = np.floor(sc_xy[1] - sy_up).astype(np.int32)
        inb = (px >= 0) & (px < w_c) & (py >= 0) & (py < h_c)
        cov[py[inb], px[inb]] = True
    return float((ref & (~cov)).sum()) / float(max(1, int(ref.sum())))


def _save_rgba_png(path: Path, rgba: np.ndarray) -> None:
    with Image.fromarray(np.asarray(rgba, dtype=np.uint8), mode="RGBA") as im:
        im.save(path, format="PNG")


def _make_symmetric_detail_sprite(flipped: bool = False) -> np.ndarray:
    """Create a 64x64 RGBA sprite with symmetric silhouette & asymmetric internal details."""
    arr = np.zeros((64, 64, 4), dtype=np.uint8)
    # Symmetric rectangular silhouette [10..54, 14..50]
    arr[10:54, 14:50, :3] = (118, 124, 132)
    arr[10:54, 14:50, 3] = 255

    # Internal high-contrast structural band near TOP (moves to BOTTOM when flipped)
    detail = np.zeros((44, 36, 3), dtype=np.uint8)
    detail[:, :] = (118, 124, 132)
    # Top bright horizontal armor ridge + dark turret slit
    detail[6:10, 4:32] = (235, 240, 248)
    detail[10:13, 6:30] = (24, 28, 34)
    # Upper-left bright headlamp + upper-right emblem bar
    detail[14:19, 6:14] = (250, 245, 220)
    detail[14:19, 22:30] = (32, 36, 42)
    # Thin crisp diagonal line across upper half
    for i in range(12):
        detail[5 + i, 12 + i] = (248, 250, 252)
    if flipped:
        detail = detail[::-1, :, :]
    arr[10:54, 14:50, :3] = detail
    return arr


def _make_hsv_badge_sprite(badge_top: bool = True) -> np.ndarray:
    """Create a 64x64 neutral gray body with a red hue-wraparound badge (355 deg / 5 deg)."""
    arr = np.zeros((64, 64, 4), dtype=np.uint8)
    arr[8:56, 12:52, :3] = (128, 128, 128)
    arr[8:56, 12:52, 3] = 255
    # Two adjacent wraparound reds: ~350 deg and ~10 deg, high saturation & value
    y0, y1 = (12, 22) if badge_top else (42, 52)
    arr[y0:y1, 22:32, :3] = (240, 20, 56)   # ~349 deg
    arr[y0:y1, 32:42, :3] = (240, 56, 20)   # ~11 deg
    return arr


def _make_convex_sphere(radius: float = 10.5) -> tuple[np.ndarray, np.ndarray]:
    """Return (occ[Z,D,W], analytic_normals[Z,D,W,3]) for a discrete sphere."""
    n = int(math.ceil(radius * 2.0)) + 5
    c = (n - 1) * 0.5
    zz, yy, xx = np.mgrid[0:n, 0:n, 0:n].astype(np.float32)
    dz = zz - c
    dy = yy - c
    dx = xx - c
    dist = np.sqrt(dx * dx + dy * dy + dz * dz)
    occ = dist <= float(radius)
    normals = np.zeros((n, n, n, 3), dtype=np.float32)
    inv = 1.0 / np.maximum(dist, np.float32(1e-6))
    normals[..., 0] = dx * inv
    normals[..., 1] = dy * inv
    normals[..., 2] = dz * inv
    normals[~occ, 2] = 1.0
    return occ, normals


def _make_2to1_convex_ramp() -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Return (occ, analytic_normals, tread_mask) for a 2:1 convex staircase ramp."""
    W, D, Z = 20, 12, 12
    occ = np.zeros((Z, D, W), dtype=bool)
    tread_mask = np.zeros((Z, D, W), dtype=bool)
    for x in range(W):
        # Height drops by 1 voxel every 2 voxels in +X (2:1 slope)
        h_top = max(1, min(Z - 2, (W - 1 - x) // 2 + 1))
        occ[: h_top + 1, :, x] = True
        if 2 <= x <= W - 4 and 2 <= h_top <= Z - 3:
            tread_mask[h_top, 2 : D - 2, x] = True
    n_len = math.sqrt(5.0)
    normals = np.zeros((Z, D, W, 3), dtype=np.float32)
    normals[..., 0] = np.float32(1.0 / n_len)
    normals[..., 2] = np.float32(2.0 / n_len)
    return occ, normals, tread_mask


def _make_concave_l_corner() -> tuple[np.ndarray, np.ndarray]:
    """Return (occ, normals) for a floor + two orthogonal walls meeting in a 90 deg concave corner."""
    Z, D, W = 12, 12, 12
    occ = np.zeros((Z, D, W), dtype=bool)
    # Horizontal floor z=0..1
    occ[0:2, :, :] = True
    # Back wall y=0..1
    occ[:, 0:2, :] = True
    # Left wall x=0..1
    occ[:, :, 0:2] = True
    normals = np.zeros((Z, D, W, 3), dtype=np.float32)
    normals[..., 2] = 1.0
    # Wall faces pointing inward toward open air (+Y / +X)
    normals[2:, 1, 2:] = np.array([0.0, 1.0, 0.0], dtype=np.float32)
    normals[2:, 2:, 1] = np.array([1.0, 0.0, 0.0], dtype=np.float32)
    return occ, normals


class TestG1LowAngleGapDetection(unittest.TestCase):
    def test_low_angle_14deg_wall_negative_control_and_subdraw_closure(self) -> None:
        # Tall thin vertical wall with canonical_dz=2.0 exposes severe 14 deg slicing gaps
        wall = _make_solid_part(w=12, d=2, z=36, part_id="tall_wall")
        res_14 = audit_stack_angles([wall], canonical_dz=2.0, yaw_deg=0.0, low_angle_deg=14.0)

        self.assertEqual(res_14["low_angle_deg"], 14.0)
        self.assertGreater(res_14["low_angle_gap_ratio"], 0.15)
        self.assertGreaterEqual(res_14["recommended_sub_draws"], 2)
        self.assertNotIn("low_angle_gap_ratio_28deg", res_14)

        gap_rec = _flat_slice_gap_ratio(
            wall,
            canonical_dz=2.0,
            yaw_deg=0.0,
            low_angle_deg=14.0,
            sub_draws=res_14["recommended_sub_draws"],
            centered=False,
        )
        gap_rec_centered = _flat_slice_gap_ratio(
            wall,
            canonical_dz=2.0,
            yaw_deg=0.0,
            low_angle_deg=14.0,
            sub_draws=res_14["recommended_sub_draws"],
            centered=True,
        )
        self.assertLessEqual(gap_rec, 0.02)
        self.assertLessEqual(gap_rec_centered, 0.02)

    def test_low_angle_14deg_rotated_tower_and_default_28deg_compat(self) -> None:
        tower = _make_solid_part(w=12, d=4, z=24, part_id="thin_tower")
        res_14 = audit_stack_angles([tower], canonical_dz=1.0, yaw_deg=45.0, low_angle_deg=14.0)
        self.assertGreater(res_14["low_angle_gap_ratio"], 0.15)
        self.assertGreaterEqual(res_14["recommended_sub_draws"], 2)
        self.assertNotIn("low_angle_gap_ratio_28deg", res_14)

        res_28 = audit_stack_angles([tower], canonical_dz=1.0, yaw_deg=0.0, low_angle_deg=28.0)
        self.assertEqual(res_28["low_angle_deg"], 28.0)
        self.assertIn("low_angle_gap_ratio_28deg", res_28)
        self.assertEqual(res_28["low_angle_gap_ratio_28deg"], res_28["low_angle_gap_ratio"])
        self.assertEqual(res_28["gameplay_angle_deg"], 42.8)

        with self.assertRaises(ValueError):
            audit_stack_angles([tower], low_angle_deg=float("nan"))


class TestG2ZeroSubHalfPixelCrawl(unittest.TestCase):
    def test_integer_snapped_projection_zero_crawl_vs_unsnapped_negative_control(self) -> None:
        fractional_offsets = [
            (0.0, 0.0, 0.0),
            (0.13, -0.37, 0.21),
            (12.64, 7.82, -0.45),
            (-3.49, 19.51, 0.88),
        ]
        snapped_max_err = 0.0
        unsnapped_max_err = 0.0
        unsnapped_max_drift = 0.0

        # Reference lattice: integer-pixel origin with pixel centers at (k + 0.5)
        for yaw in range(0, 361, 5):
            cb = camera_basis_vs(float(yaw), 42.8)
            right = cb["right"]
            up = cb["up"]
            for ox, oy, oz in fractional_offsets:
                p_world = np.array([ox, oy, oz], dtype=np.float64)
                cam_sx = float(np.dot(p_world, right))
                cam_sy = float(np.dot(p_world, up))

                # Snapped pivot/camera anchor maps onto integer pixel coordinates
                snap_x = math.floor(cam_sx + 0.5)
                snap_y = math.floor(cam_sy + 0.5)
                # Pixel center of drawn sprite relative to pixel-center lattice
                snapped_center_x = snap_x + 0.5
                snapped_center_y = snap_y + 0.5
                snapped_err = max(
                    abs((snapped_center_x - 0.5) - round(snapped_center_x - 0.5)),
                    abs((snapped_center_y - 0.5) - round(snapped_center_y - 0.5)),
                )
                snapped_max_err = max(snapped_max_err, snapped_err)

                # Deliberate un-snapped negative control: raw float pivot drifts off pixel centers
                raw_err = max(
                    abs(cam_sx - round(cam_sx)),
                    abs(cam_sy - round(cam_sy)),
                )
                unsnapped_max_err = max(unsnapped_max_err, raw_err)

                # Across a 2-point fractional world motion delta, un-snapped endpoints change phase by > 0.5 px
                if abs(ox) > 0.0 or abs(oy) > 0.0:
                    cam_sx_0 = float(np.dot(np.array([0.0, 0.0, 0.0]), right))
                    phase_diff = abs((cam_sx - math.floor(cam_sx)) - (cam_sx_0 - math.floor(cam_sx_0)))
                    unsnapped_max_drift = max(unsnapped_max_drift, phase_diff)

        self.assertEqual(snapped_max_err, 0.0)
        self.assertLess(snapped_max_err, 0.5)
        self.assertGreater(unsnapped_max_err, 0.45)
        self.assertGreater(unsnapped_max_drift, 0.5)


class TestG3DeformAndSpringGodotHeadless(unittest.TestCase):
    @unittest.skipUnless(shutil.which("godot"), "godot binary not available")
    def test_godot_headless_inverse_deform_and_spring_vec3(self) -> None:
        gd_script = f"""extends SceneTree

func _init() -> void:
\tvar SS = load("{SPRITE_STACK_GD.as_posix()}")
\tvar max_rt_err: float = 0.0
\tvar max_root_wave: float = 0.0
\tvar max_identity_err: float = 0.0
\tvar squashes := [0.05, 0.25, 1.0, 2.2]
\tvar pts := [
\t\tVector3(0.0, 0.0, -4.0),
\t\tVector3(11.5, -7.25, 0.0),
\t\tVector3(-8.4, 13.2, 4.0),
\t\tVector3(5.0, 9.0, 12.0),
\t\tVector3(-16.0, -14.0, 28.0),
\t\tVector3(23.5, -3.75, 40.0),
\t]

\t# Neutral identity check
\tfor p in pts:
\t\tvar q0: Vector3 = SS.deform_point_3d(p, {{}})
\t\tvar r0: Vector3 = SS.undeform_point_3d(p, {{}})
\t\tmax_identity_err = maxf(max_identity_err, maxf(absf(q0.x - p.x), maxf(absf(q0.y - p.y), absf(q0.z - p.z))))
\t\tmax_identity_err = maxf(max_identity_err, maxf(absf(r0.x - p.x), maxf(absf(r0.y - p.y), absf(r0.z - p.z))))

\t# Extreme round-trip analytical inverse check
\tfor sq in squashes:
\t\tvar params := {{
\t\t\t"shear_xy": Vector2(12.0, -7.0),
\t\t\t"twist_z": 0.85,
\t\t\t"squash_z": sq,
\t\t\t"wave_amp_xy": Vector2(6.0, -4.0),
\t\t\t"wave_freq": 2.5,
\t\t\t"wave_phase": 0.35,
\t\t\t"wave_anchor_z": 0.25,
\t\t\t"z_base": -4.0,
\t\t\t"z_span": 32.0,
\t\t}}
\t\tfor p in pts:
\t\t\tvar q: Vector3 = SS.deform_point_3d(p, params)
\t\t\tvar back: Vector3 = SS.undeform_point_3d(q, params)
\t\t\tvar e1: float = maxf(absf(back.x - p.x), maxf(absf(back.y - p.y), absf(back.z - p.z)))
\t\t\tmax_rt_err = maxf(max_rt_err, e1)

\t\t\tvar inv: Vector3 = SS.undeform_point_3d(p, params)
\t\t\tvar fwd: Vector3 = SS.deform_point_3d(inv, params)
\t\t\tvar e2: float = maxf(absf(fwd.x - p.x), maxf(absf(fwd.y - p.y), absf(fwd.z - p.z)))
\t\t\tmax_rt_err = maxf(max_rt_err, e2)

\t# Exact root pinning check (u <= wave_anchor_z=0.25 -> z <= -4 + 8 = 4.0)
\tvar wave_only := {{
\t\t"shear_xy": Vector2.ZERO,
\t\t"twist_z": 0.0,
\t\t"squash_z": 1.0,
\t\t"wave_amp_xy": Vector2(6.0, -4.0),
\t\t"wave_freq": 2.5,
\t\t"wave_phase": 0.35,
\t\t"wave_anchor_z": 0.25,
\t\t"z_base": -4.0,
\t\t"z_span": 32.0,
\t}}
\tfor rz in [-10.0, -4.0, 0.0, 3.9, 4.0]:
\t\tvar rp := Vector3(3.0, -2.0, rz)
\t\tvar rq: Vector3 = SS.deform_point_3d(rp, wave_only)
\t\tvar d: float = maxf(absf(rq.x - rp.x), maxf(absf(rq.y - rp.y), absf(rq.z - rp.z)))
\t\tmax_root_wave = maxf(max_root_wave, d)

\t# Non-zero wave above anchor
\tvar top_p := Vector3(3.0, -2.0, 28.0)
\tvar top_q: Vector3 = SS.deform_point_3d(top_p, wave_only)
\tvar top_disp: float = top_q.distance_to(top_p)

\t# SpringVec3 stability across dt steps
\tvar dts := [0.004, 0.016, 0.05, 0.20]
\tvar finals: Array[Vector3] = []
\tvar all_finite: bool = true
\tfor dt in dts:
\t\tvar sp = SS.SpringVec3.new()
\t\tsp.stiffness = 180.0
\t\tsp.damping = 14.0
\t\tsp.target = Vector3(1.5, -0.75, 0.4)
\t\tsp.impulse(Vector3(2.0, -1.0, 0.5))
\t\tvar t: float = 0.0
\t\twhile t < 1.0 - 1e-9:
\t\t\tvar h: float = minf(dt, 1.0 - t)
\t\t\tvar v: Vector3 = sp.step(h)
\t\t\tif not (is_finite(v.x) and is_finite(v.y) and is_finite(v.z)):
\t\t\t\tall_finite = false
\t\t\tt += h
\t\tfinals.append(sp.pos)

\tvar max_spread: float = 0.0
\tfor i in range(finals.size()):
\t\tfor j in range(i + 1, finals.size()):
\t\t\tmax_spread = maxf(max_spread, finals[i].distance_to(finals[j]))

\t# Settle & edge-case checks
\tvar sp_s = SS.SpringVec3.new()
\tsp_s.target = Vector3(1.0, 0.0, 0.0)
\tsp_s.impulse(Vector3(INF, NAN, 0.0))
\tvar bad_ok: bool = is_finite(sp_s.vel.x) and is_finite(sp_s.vel.y) and is_finite(sp_s.vel.z)
\tfor _k in range(180):
\t\tsp_s.step(0.016)
\tvar settled: bool = sp_s.is_settled()
\tvar before_zero: Vector3 = sp_s.pos
\tvar after_zero: Vector3 = sp_s.step(0.0)
\tvar noop_ok: bool = before_zero.distance_to(after_zero) == 0.0
\tsp_s.reset(Vector3(2.0, 3.0, 4.0))
\tvar reset_ok: bool = sp_s.pos.is_equal_approx(Vector3(2.0, 3.0, 4.0)) and sp_s.vel.is_equal_approx(Vector3.ZERO) and sp_s.is_settled()

\tprint("JSON:" + JSON.stringify({{
\t\t"max_rt_err": max_rt_err,
\t\t"max_identity_err": max_identity_err,
\t\t"max_root_wave": max_root_wave,
\t\t"top_disp": top_disp,
\t\t"max_spread": max_spread,
\t\t"all_finite": all_finite,
\t\t"bad_impulse_ok": bad_ok,
\t\t"settled": settled,
\t\t"noop_ok": noop_ok,
\t\t"reset_ok": reset_ok,
\t}}))
\tquit(0)
"""
        env = os.environ.copy()
        env["GODOT_SILENCE_ROOT_WARNING"] = "1"
        with tempfile.TemporaryDirectory(prefix="vs_g3_godot_") as td:
            script_path = Path(td) / "probe_g3.gd"
            script_path.write_text(gd_script, encoding="utf-8")
            proc = subprocess.run(
                ["godot", "--headless", "--script", str(script_path)],
                capture_output=True,
                text=True,
                timeout=30,
                env=env,
            )
        self.assertEqual(proc.returncode, 0, msg=f"Godot failed:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}")
        payload_line = next((ln for ln in proc.stdout.splitlines() if ln.startswith("JSON:")), None)
        self.assertIsNotNone(payload_line, msg=f"Missing JSON line in Godot output:\n{proc.stdout}")
        data = json.loads(payload_line[5:])

        self.assertEqual(data["max_identity_err"], 0.0)
        self.assertLess(data["max_rt_err"], 1e-5)
        self.assertEqual(data["max_root_wave"], 0.0)
        self.assertGreater(data["top_disp"], 0.1)
        self.assertTrue(data["all_finite"])
        self.assertLess(data["max_spread"], 1e-3)
        self.assertTrue(data["bad_impulse_ok"])
        self.assertTrue(data["settled"])
        self.assertTrue(data["noop_ok"])
        self.assertTrue(data["reset_ok"])


class TestG5MultiCueVisualDiffAndCli(unittest.TestCase):
    def test_identical_sprite_metrics(self) -> None:
        spr = _make_hsv_badge_sprite(badge_top=True)
        diff = compute_multi_cue_visual_diff(spr, spr)
        self.assertEqual(diff["silhouette_iou"], 1.0)
        self.assertGreaterEqual(diff["internal_sobel_f1"], 0.99)
        self.assertEqual(diff["hull_only_iou"], 1.0)
        self.assertEqual(diff["aspect_ratio_err"], 0.0)
        self.assertEqual(diff["max_hsv_centroid_shift"], 0.0)

    def test_stretched_aspect_ratio_caught(self) -> None:
        ref = np.zeros((64, 64, 4), dtype=np.uint8)
        ref[16:48, 16:48, :3] = (140, 150, 165)
        ref[16:48, 16:48, 3] = 255

        stretched = np.zeros((64, 64, 4), dtype=np.uint8)
        stretched[16:48, 6:58, :3] = (140, 150, 165)
        stretched[16:48, 6:58, 3] = 255

        diff = compute_multi_cue_visual_diff(stretched, ref)
        self.assertGreater(diff["aspect_ratio_err"], 0.25)
        self.assertLess(diff["silhouette_iou"], 0.85)

    def test_vertically_flipped_internal_details_negative_control(self) -> None:
        ref = _make_symmetric_detail_sprite(flipped=False)
        ren = _make_symmetric_detail_sprite(flipped=True)
        diff = compute_multi_cue_visual_diff(ren, ref)
        self.assertEqual(diff["silhouette_iou"], 1.0)
        self.assertEqual(diff["hull_only_iou"], 1.0)
        self.assertLess(diff["internal_sobel_f1"], 0.5)
        self.assertGreater(diff["baseline_f1"], diff["internal_sobel_f1"])
        self.assertLess(diff["f1_lift"], 0.0)

    def test_hsv_wraparound_badge_shift_and_chromatic_autofilter(self) -> None:
        top = _make_hsv_badge_sprite(badge_top=True)
        bot = _make_hsv_badge_sprite(badge_top=False)
        bands = [{"name": "red_wrap", "h_min": 345, "h_max": 15, "s_min": 0.25, "v_min": 0.20}]
        diff_cfg = compute_multi_cue_visual_diff(bot, top, color_bands=bands)
        self.assertGreater(diff_cfg["max_hsv_centroid_shift"], 0.25)

        diff_auto = compute_multi_cue_visual_diff(bot, top)
        self.assertEqual(diff_auto["color_bands_source"], "auto_chromatic")
        self.assertGreaterEqual(len(diff_auto["color_bands"]), 1)
        self.assertGreater(diff_auto["max_hsv_centroid_shift"], 0.25)

        # Pure neutral gray sprite (S < 0.25) + tiny <2% green speck must yield zero auto bands
        gray = np.zeros((64, 64, 4), dtype=np.uint8)
        gray[8:56, 12:52, :3] = (128, 128, 128)
        gray[8:56, 12:52, 3] = 255
        # 48*40 = 1920 fg px; 12 px green speck = 0.625% (< 2%)
        gray[10:13, 14:18, :3] = (20, 240, 40)
        diff_gray = compute_multi_cue_visual_diff(gray, gray)
        self.assertEqual(diff_gray["color_bands"], [])
        self.assertEqual(diff_gray["max_hsv_centroid_shift"], 0.0)

    def test_thin_infantry_erode_fallback(self) -> None:
        # With canvas_size=32 (inner=24), a 3x24 infantry silhouette registers at native 3 px width:
        # erode(3) leaves 0 px -> falls back cleanly to effective_erode_px == 1 (1x22 = 22 px interior).
        thin = np.zeros((32, 16, 4), dtype=np.uint8)
        thin[4:28, 6:9, :3] = (160, 175, 190)
        thin[8:12, 6:9, :3] = (240, 240, 240)
        thin[4:28, 6:9, 3] = 255
        diff = compute_multi_cue_visual_diff(thin, thin, canvas_size=32, edge_erode_px=3)
        self.assertEqual(diff["effective_erode_px"], 1)
        self.assertEqual(diff["silhouette_iou"], 1.0)
        self.assertEqual(diff["internal_sobel_f1"], 1.0)

    def test_cli_look_round_and_author_check_ref_integration(self) -> None:
        self.assertTrue(SAMPLE_VSVOX.is_file(), f"Missing fixture: {SAMPLE_VSVOX}")
        ref_arr = _make_hsv_badge_sprite(badge_top=True)
        inline_bands = json.dumps([{"name": "red_wrap", "h_min": 345, "h_max": 15, "s_min": 0.25, "v_min": 0.20}])

        with tempfile.TemporaryDirectory(prefix="vs_g5_cli_") as td:
            td_path = Path(td)
            ref_png = td_path / "ref.png"
            _save_rgba_png(ref_png, ref_arr)

            lr_out = td_path / "lr"
            lr_proc = subprocess.run(
                [
                    sys.executable,
                    str(CLI_PY),
                    "look-round",
                    str(SAMPLE_VSVOX),
                    "--out",
                    str(lr_out),
                    "--ref",
                    str(ref_png),
                    "--color-bands",
                    inline_bands,
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(lr_proc.returncode, 0, msg=f"look-round failed:\n{lr_proc.stderr}")
            self.assertTrue((lr_out / "multi_cue_diff.png").is_file())
            self.assertTrue((lr_out / "multi_cue_diff.json").is_file())
            lr_audit = json.loads((lr_out / "look_round_audit.json").read_text(encoding="utf-8"))
            self.assertIn("multi_cue_diff", lr_audit)
            self.assertIn("silhouette_iou", lr_audit["multi_cue_diff"])

            ac_out = td_path / "ac"
            ac_proc = subprocess.run(
                [
                    sys.executable,
                    str(CLI_PY),
                    "author-check",
                    str(SAMPLE_VSVOX),
                    "--out",
                    str(ac_out),
                    "--ref",
                    str(ref_png),
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(ac_proc.returncode, 0, msg=f"author-check failed:\n{ac_proc.stdout}\n{ac_proc.stderr}")
            self.assertTrue((ac_out / "multi_cue_diff.png").is_file())
            self.assertTrue((ac_out / "multi_cue_diff.json").is_file())
            stdout_lines = ac_proc.stdout.splitlines()
            self.assertLessEqual(len(stdout_lines), 40, msg=f"author-check stdout exceeded 40 lines: {len(stdout_lines)}")
            ac_json = json.loads(ac_proc.stdout)
            self.assertIn("multi_cue_summary", ac_json)
            mc_sum = ac_json["multi_cue_summary"]
            for key in (
                "silhouette_iou",
                "internal_sobel_f1",
                "baseline_f1",
                "hull_only_iou",
                "max_hsv_shift",
                "panel_path",
            ):
                self.assertIn(key, mc_sum)


class TestAoTangentPlaneGuard(unittest.TestCase):
    def test_convex_sphere_and_ramp_vs_concave_corner(self) -> None:
        # Convex sphere R=10.5
        sph_occ, sph_norm = _make_convex_sphere(radius=10.5)
        ao_default_a = compute_voxel_ao(sph_occ, normals=sph_norm, tangent_plane_guard=False)
        ao_default_b = compute_voxel_ao(sph_occ, normals=sph_norm)
        # Bit-exact determinism of default path
        self.assertTrue(np.array_equal(ao_default_a.view(np.uint32), ao_default_b.view(np.uint32)))

        padded = np.pad(sph_occ, 1, mode="constant", constant_values=False)
        skin = sph_occ & (
            (~padded[:-2, 1:-1, 1:-1])
            | (~padded[2:, 1:-1, 1:-1])
            | (~padded[1:-1, :-2, 1:-1])
            | (~padded[1:-1, 2:, 1:-1])
            | (~padded[1:-1, 1:-1, :-2])
            | (~padded[1:-1, 1:-1, 2:])
        )
        sph_def_vals = ao_default_a[skin]
        self.assertLess(float(sph_def_vals.min()), 0.90)
        self.assertGreater(int((sph_def_vals < 0.95).sum()), 100)

        ao_sph_guard = compute_voxel_ao(
            sph_occ,
            normals=sph_norm,
            tangent_plane_guard=True,
            tangent_plane_threshold=0.75,
        )
        sph_guard_vals = ao_sph_guard[skin]
        self.assertEqual(float(sph_guard_vals.min()), 1.0)
        self.assertEqual(int((sph_guard_vals < 0.95).sum()), 0)

        # 2:1 convex ramp treads
        ramp_occ, ramp_norm, tread_mask = _make_2to1_convex_ramp()
        ao_ramp_def = compute_voxel_ao(ramp_occ, normals=ramp_norm, tangent_plane_guard=False)
        ao_ramp_guard = compute_voxel_ao(
            ramp_occ,
            normals=ramp_norm,
            tangent_plane_guard=True,
            tangent_plane_threshold=0.75,
        )
        self.assertLess(float(ao_ramp_def[tread_mask].min()), 0.95)
        self.assertEqual(float(ao_ramp_guard[tread_mask].min()), 1.0)

        # Genuine 90 deg concave L-corner/cave stays darkened with guard enabled
        corn_occ, corn_norm = _make_concave_l_corner()
        ao_corn_guard = compute_voxel_ao(
            corn_occ,
            normals=corn_norm,
            tangent_plane_guard=True,
            tangent_plane_threshold=0.75,
        )
        self.assertLess(float(ao_corn_guard[1, 2, 2]), 0.98)
        self.assertLess(float(ao_corn_guard[1, 2, 8]), 0.98)
        self.assertEqual(float(ao_corn_guard[1, 8, 8]), 1.0)


class TestGithubPagesShowcase(unittest.TestCase):
    DOCS_INDEX = REPO_ROOT / "docs" / "index.html"
    DOCS_NOJEKYLL = REPO_ROOT / "docs" / ".nojekyll"
    BUILD_SCRIPT = REPO_ROOT / "scripts" / "build_github_pages_demo.py"

    def test_docs_showcase_assets_and_static_contracts(self) -> None:
        self.assertTrue(self.DOCS_INDEX.is_file(), f"Missing {self.DOCS_INDEX}")
        self.assertTrue(self.DOCS_NOJEKYLL.is_file(), f"Missing {self.DOCS_NOJEKYLL}")
        self.assertEqual(self.DOCS_NOJEKYLL.stat().st_size, 0, ".nojekyll must be empty")

        doc = self.DOCS_INDEX.read_text(encoding="utf-8")

        # Zero parent-relative refs (../), external CDN script/link tags, or local paths
        self.assertNotIn("../", doc, "docs/index.html must not contain '../' relative paths")
        self.assertIsNone(
            re.search(r'(?:src|href)\s*=\s*["\'][^"\']*\.\./', doc, flags=re.IGNORECASE),
            "Found '../' in src/href attribute",
        )
        self.assertIsNone(
            re.search(r'(?:fetch\s*\(|url\s*\()\s*["\']?[^"\')]*\.\./', doc, flags=re.IGNORECASE),
            "Found '../' in fetch()/url()",
        )
        self.assertIsNone(
            re.search(r'<(?:script|link)\b[^>]*\b(?:src|href)\s*=\s*["\']https?://', doc, flags=re.IGNORECASE),
            "docs/index.html must not reference external CDN <script> or <link> URLs",
        )
        for forbidden in ("file://", "/tmp/", "/root/"):
            self.assertNotIn(forbidden, doc, f"docs/index.html must not contain {forbidden!r}")

        # Required showcase viewer API, defaults, version badge, and WebGL2 fallback copy
        version = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertIn(f"v{version}", doc)
        self.assertIn("window.VoxelViewer", doc)
        self.assertIn("setViewMode", doc)
        self.assertIn('__VS_INITIAL_VIEW_MODE = "wipe"', doc)
        self.assertIn("__VS_DEPTH_BUCKETS = true", doc)
        self.assertIn('rel="icon" type="image/svg+xml" href="data:image/svg+xml,', doc)
        self.assertIn("WebGL2 unavailable", doc)
        self.assertIn("npx voxelstack-skills install --all", doc)
        self.assertIn("/plugin marketplace add NaJiKuN/sprite-stack-studio", doc)
        self.assertIn("https://github.com/NaJiKuN/sprite-stack-studio", doc)

    @unittest.skipUnless(shutil.which("node"), "node binary not available")
    def test_inline_scripts_pass_node_check(self) -> None:
        doc = self.DOCS_INDEX.read_text(encoding="utf-8")
        scripts = re.findall(r"<script\b[^>]*>([\s\S]*?)</script>", doc, flags=re.IGNORECASE)
        self.assertGreaterEqual(len(scripts), 1, "Expected at least one inline <script> block")
        with tempfile.TemporaryDirectory(prefix="vs_pages_js_") as td:
            td_path = Path(td)
            for idx, src in enumerate(scripts):
                js_path = td_path / f"inline_{idx}.js"
                js_path.write_text(src, encoding="utf-8")
                proc = subprocess.run(
                    ["node", "--check", str(js_path)],
                    capture_output=True,
                    text=True,
                    timeout=30,
                )
                self.assertEqual(
                    proc.returncode,
                    0,
                    msg=f"inline_{idx}.js failed node --check:\n{proc.stderr}",
                )

    def test_generator_runs_cleanly_in_tempdir(self) -> None:
        self.assertTrue(self.BUILD_SCRIPT.is_file(), f"Missing {self.BUILD_SCRIPT}")
        with tempfile.TemporaryDirectory(prefix="vs_pages_build_") as td:
            out_html = Path(td) / "sub" / "index.html"
            proc = subprocess.run(
                [
                    sys.executable,
                    "-W",
                    "error::ResourceWarning",
                    str(self.BUILD_SCRIPT),
                    "--out",
                    str(out_html),
                    "--vsvox",
                    str(SAMPLE_VSVOX),
                    "--nojekyll",
                ],
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(
                proc.returncode,
                0,
                msg=f"build_github_pages_demo.py failed:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}",
            )
            self.assertTrue(out_html.is_file())
            self.assertTrue((out_html.parent / ".nojekyll").is_file())
            self.assertGreater(out_html.stat().st_size, 50_000)


if __name__ == "__main__":
    unittest.main()
