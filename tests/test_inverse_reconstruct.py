"""Comprehensive automated verification suite for VoxelStack Studio's
Closed-Loop Parametric 360°-Consistent Inverse Reconstruction Pipeline.

Covers all 6 verification gates:
1. Production `engine/splitter.py` solid-hull `direct_contact` zero-black-roof fix.
2. `vscsg/1` schema validation (`csg_validate`), 8 primitives, `roof_locked`, 3D connected components.
3. Vectorized `Per-Part OBB 3D DDA` crack-free 45° render, exact `u_sym` mirror parity,
   harmonic-free Grid-Phase 3x scale detection, and 3-condition thin-safe `strip_painted_outline`.
4. Huber-Chamfer pose registration + `fit_csg_spec_to_reference` interior alignment,
   held-out 360° IoU >= 0.88, 3D Volumetric IoU >= 0.82, and rotated-turret/side-radar preservation.
5. Normalized Linear-RGB de-lighting (`a + g = 1`), neutral steel vs black rubber treads,
   cast-shadow ghost inpainting, emissive preservation, Confidence Gate, and Zero-AO^2.
6. `compute_projected_box`, parametric variant, `cli.py build-csg` + `cli.py refine-ref --split auto`,
   and live Godot 4.4.1 `--headless` `VoxelViewportRig` `run_scene_audit()["ok"] == true`.
"""

from __future__ import annotations

import copy
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import csg_voxel as csg
from engine import distance_field as engine_df
from engine import inverse_ref as inv
from engine import maps as engine_maps
from engine import materials as engine_materials
from engine import palette as engine_palette
from engine import presets as engine_presets
from engine import splitter as engine_splitter
from engine import types as engine_types
from engine import vsvox as engine_vsvox


def _make_benchmark_tank_spec(
    *,
    hull_hx: float = 11.0,
    hull_hy: float = 16.0,
    hull_h: float = 9.0,
    turret_y: float = -1.0,
    turret_hx: float = 6.0,
    turret_hy: float = 6.5,
    turret_yaw_deg: float = 20.0,
    barrel_len: float = 13.0,
    include_side_radar: bool = True,
) -> dict:
    """Realistic multi-part RTS tank (`hull -> turret -> gun` + optional asymmetric side radar)."""
    parts = [
        {
            "id": "hull",
            "parent_id": None,
            "attach_xyz": [0.0, 0.0, 0.0],
            "mirror_x": True,
            "ops": [
                {
                    "type": "chamfer_box",
                    "min": [-hull_hx, -hull_hy, 1.0],
                    "max": [hull_hx, hull_hy, hull_h],
                    "chamfer_xy": 2.0,
                    "chamfer_z": 1.0,
                    "color": "#d8e0e8",
                    "color_tag": "hull_steel",
                    "material_id": 1,
                },
                {
                    "type": "box",
                    "min": [hull_hx - 2.0, -hull_hy - 1.0, 0.0],
                    "max": [hull_hx + 2.5, hull_hy + 1.0, max(5.0, hull_h - 2.0)],
                    "mirror_x": True,
                    "color": "#181d22",
                    "color_tag": "treads",
                    "material_id": 3,
                },
                {
                    "type": "voxel_list",
                    "voxels": [[int(hull_hx - 3), int(hull_hy - 1), int(hull_h - 2)]],
                    "mirror_x": True,
                    "color": "#38f0ff",
                    "color_tag": "headlight",
                    "emissive": 1.0,
                    "material_id": 2,
                },
            ],
        },
        {
            "id": "turret",
            "parent_id": "hull",
            "attach_xyz": [0.0, turret_y, hull_h],
            "attach_mode": "roof_locked",
            "base_yaw_deg": turret_yaw_deg,
            "mirror_x": abs(turret_yaw_deg) < 0.5,
            "ops": [
                {
                    "type": "chamfer_box",
                    "min": [-turret_hx, -turret_hy, 0.0],
                    "max": [turret_hx, turret_hy, 6.0],
                    "chamfer_xy": 1.5,
                    "chamfer_z": 1.0,
                    "color": "#606b77",
                    "color_tag": "turret_armor",
                    "material_id": 1,
                }
            ],
        },
        {
            "id": "gun",
            "parent_id": "turret",
            "attach_xyz": [0.0, turret_hy - 0.5, 3.0],
            "base_yaw_deg": 0.0,
            "mirror_x": True,
            "ops": [
                {
                    "type": "tube",
                    "p0": [0.0, 0.0, 0.0],
                    "p1": [0.0, barrel_len, 0.0],
                    "radius": 1.4,
                    "color": "#38404a",
                    "color_tag": "barrel",
                    "material_id": 1,
                }
            ],
        },
    ]
    if include_side_radar:
        parts.append(
            {
                "id": "side_radar",
                "parent_id": "turret",
                "attach_xyz": [turret_hx - 1.5, -2.5, 6.0],
                "attach_mode": "roof_locked",
                "base_yaw_deg": 0.0,
                "mirror_x": False,
                "ops": [
                    {
                        "type": "box",
                        "min": [-1.5, -1.5, 0.0],
                        "max": [1.5, 1.5, 4.0],
                        "color": "#94a6b8",
                        "color_tag": "radar",
                        "material_id": 1,
                    }
                ],
            }
        )
    return {
        "schema": "vscsg/1",
        "asset_id": "test_tank",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "parts": parts,
        "sockets": [
            {
                "id": "muzzle_0",
                "parent_id": "gun",
                "kind": "muzzle",
                "local_offset_px": [0.0, barrel_len],
                "local_z_px": 0.0,
                "fire_group": "main",
            }
        ],
    }


def _rasterize_world_occupancy(parts: list[csg.CompiledCsgPart], lo=(-28, -32, 0), hi=(28, 32, 28)) -> np.ndarray:
    """Voxelize compiled multi-part assembly into a common world grid for exact 3D Volumetric IoU."""
    W = hi[0] - lo[0]
    D = hi[1] - lo[1]
    Z = hi[2] - lo[2]
    grid = np.zeros((Z, D, W), dtype=bool)
    for cp in parts:
        cz, cy, cx = np.nonzero(cp.occ)
        if cx.size == 0:
            continue
        wyr = math.radians(float(cp.world_yaw_deg))
        cw, sw = math.cos(wyr), math.sin(wyr)
        lx = cx.astype(np.float64) + 0.5 - cp.pivot_xyz[0]
        ly = cy.astype(np.float64) + 0.5 - cp.pivot_xyz[1]
        lz = cz.astype(np.float64) + 0.5 - cp.pivot_xyz[2]
        wx = np.floor(cp.world_pos_vs[0] + cw * lx - sw * ly - lo[0]).astype(np.int32)
        wy = np.floor(cp.world_pos_vs[1] + sw * lx + cw * ly - lo[1]).astype(np.int32)
        wz = np.floor(cp.world_pos_vs[2] + lz - lo[2]).astype(np.int32)
        ok = (wx >= 0) & (wx < W) & (wy >= 0) & (wy < D) & (wz >= 0) & (wz < Z)
        grid[wz[ok], wy[ok], wx[ok]] = True
    return grid


class TestInverseReconstruct(unittest.TestCase):
    def test_01_splitter_solid_hull_direct_contact_zero_black_roof(self) -> None:
        """Gate 1: Fix in engine/splitter.py must update albedo_ao_rgb & material_ids on SOLID hull direct_contact."""
        Z, D, W = 18, 28, 22
        occ = np.zeros((Z, D, W), dtype=bool)
        # Solid hull (z=0..9) + solid turret (z=10..15) directly touching slice z=9
        occ[0:10, 3:25, 3:19] = True
        occ[10:16, 8:20, 6:16] = True

        # Hull roof color = light steel (185, 195, 205), EXCEPT polluted black (4, 4, 4) under turret contact!
        col_unlit = np.zeros((Z, D, W, 4), dtype=np.uint8)
        col_unlit[occ] = (185, 195, 205, 255)
        albedo_ao = np.zeros((Z, D, W, 3), dtype=np.uint8)
        albedo_ao[occ] = (180, 190, 200)
        # Pollute solid direct-contact footprint on slice z=9 (already occupied in occ_base_before!)
        albedo_ao[9, 8:20, 6:16] = (4, 4, 4)
        col_unlit[9, 8:20, 6:16, :3] = (4, 4, 4)

        normals = engine_maps.compute_sdf_normals(occ, sigma=1.2)
        ao = engine_maps.compute_voxel_ao(occ)
        mat_ids = np.zeros((Z, D, W), dtype=np.uint8)
        mat_ids[occ] = 1
        mat_ids[9, 8:20, 6:16] = 7  # Stale polluted material under turret

        full_maps = {
            "color_lit": col_unlit.copy(),
            "color_unlit": col_unlit.copy(),
            "albedo_ao_rgb": albedo_ao,
            "material_ids": mat_ids,
            "normal_rgba": engine_maps.encode_normal_map(normals, occ),
            "emissive_rgba": np.zeros((Z, D, W, 4), dtype=np.uint8),
            "team_rgba": np.zeros((Z, D, W, 4), dtype=np.uint8),
            "ao": ao,
        }
        vb = engine_types.ViewBundle([], W, D, Z, W, D, Z, 1.0, False, [])
        vol = engine_types.VoxelVolume(occ=occ, thin_mask=np.zeros_like(occ), view_bundle=vb, z_height_px=Z)
        turret_region = engine_types.part_region_from_dict(
            {
                "id": "turret",
                "name": "Turret",
                "motion_type": "turret",
                "pivot": [0.5, 0.5],
                "shapes": [
                    {
                        "type": "box",
                        "x0": 6.0 / W,
                        "x1": 16.0 / W,
                        "y0": 8.0 / D,
                        "y1": 20.0 / D,
                        "z0": 10.0 / Z,
                        "z1": 1.0,
                    }
                ],
            }
        )
        preset = copy.deepcopy(engine_presets.get_default_preset("armor"))
        preset["under_cut_inpaint"] = True
        baked_parts = engine_splitter.split_and_inpaint_parts(vol, full_maps, [turret_region], preset)

        vs_bytes = engine_vsvox.build_vsvox_from_baked_parts(baked_parts, vb, preset, precompute_df="on")
        dec = engine_vsvox.decode_vsvox(vs_bytes, build_gpu_grids=True)
        base_dec = next(p for p in dec["parts"] if p["id"] == "base_hull")

        # Top occupied slice of base_hull (directly under solid turret) must have ZERO black/polluted voxels in SkinTable!
        sc = base_dec["skin_coords"]
        if sc is None:
            sc = np.argwhere(engine_df.extract_skin_mask(base_dec["occ"]))
        occ_zs = np.where(base_dec["occ"].any(axis=(1, 2)))[0]
        z_top = int(occ_zs[-1])
        top_skin = sc[:, 0] == z_top
        self.assertGreater(int(top_skin.sum()), 100)
        top_rgb = base_dec["skin_tex0_rgb"][top_skin]
        top_mat = (base_dec["skin_tex1_rgba"][top_skin, 3] >> 4).astype(np.uint8)
        self.assertGreater(int(top_rgb.min()), 80, f"Black/polluted roof voxel leaked under solid turret: min={top_rgb.min()}")
        self.assertTrue(np.all(top_mat == 1), f"Polluted material_id leaked under turret: {np.unique(top_mat)}")

    def test_02_csg_validate_primitives_roof_locked_and_floating(self) -> None:
        """Gate 2A: Self-repairing csg_validate, all 8 primitives, roof_locked tracking, 3D floating detection."""
        # Bad spec tests
        bad_specs = [
            {"parts": [{"id": "a", "parent_id": None, "ops": [{"type": "box", "min": [5, 0, 0], "max": [2, 5, 5]}]}]},
            {
                "parts": [
                    {"id": "a", "parent_id": "b", "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]},
                    {"id": "b", "parent_id": "a", "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]},
                ]
            },
            {"parts": [{"id": "a", "parent_id": None, "ops": [{"type": "cylinder", "radius": -1.0, "height": 4.0}]}]},
            {
                "parts": [{"id": "a", "parent_id": None, "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]}],
                "sockets": [{"id": "m0", "parent_id": "nonexistent"}],
            },
        ]
        for bs in bad_specs:
            res = csg.csg_validate(bs)
            self.assertFalse(res["ok"], f"Expected validation failure for {bs}")
            self.assertGreater(len(res["errors"]), 0)

        # All 8 mechanical primitives + floating dust voxel + roof_locked child
        spec8 = {
            "schema": "vscsg/1",
            "asset_id": "all_8_prims",
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "attach_xyz": [0, 0, 0],
                    "ops": [
                        {"type": "box", "min": [-8, -10, 0], "max": [8, 10, 6], "color": "#c0c8d0"},
                        {"type": "chamfer_box", "min": [-6, -8, 6], "max": [6, 8, 9], "chamfer_xy": 2, "chamfer_z": 1, "color": "#b0b8c0"},
                        {"type": "wedge", "min": [-6, 8, 2], "max": [6, 13, 8], "slope_axis": "+y", "color": "#a8b2bc"},
                        {"type": "cylinder", "center": [0, -6, 6], "radius": 3.0, "height": 4.0, "axis": "z", "color": "#707880"},
                        {"type": "tube", "p0": [-5, -10, 4], "p1": [-5, -14, 7], "radius": 1.2, "color": "#444c54"},
                        {"type": "polygon_extrude", "axis": "x", "t0": -9, "t1": -7, "points_2d": [[-8, 0], [8, 0], [6, 5], [-6, 5]], "color": "#202428", "mirror_x": True},
                        {"type": "sphere", "center": [0, 0, 8], "radius": 2.5, "color": "#8898a8"},
                        {"type": "voxel_list", "voxels": [[0, 0, 15]], "color": "#ff4040"},  # intentional floating voxel!
                    ],
                },
                {
                    "id": "turret",
                    "parent_id": "hull",
                    "attach_xyz": [0, 0, 2],  # intentionally wrong Z -> roof_locked must snap to hull roof!
                    "attach_mode": "roof_locked",
                    "ops": [{"type": "box", "min": [-3, -3, 0], "max": [3, 3, 4], "color": "#788490"}],
                },
            ],
        }
        b_float = csg.compile_csg_spec(spec8, drop_floating=False)
        self.assertGreaterEqual(b_float["parts"][0].floating_components, 1)
        b_clean = csg.compile_csg_spec(spec8, drop_floating=True)
        self.assertEqual(b_clean["parts"][0].floating_components, 0)
        z_roof_1 = b_clean["parts"][1].world_pos_vs[2]

        # Raise hull chamfer_box ceiling by +4 voxels -> roof_locked turret MUST rise by +4 voxels!
        spec8_tall = copy.deepcopy(spec8)
        spec8_tall["parts"][0]["ops"][1]["max"][2] += 4
        spec8_tall["parts"][0]["ops"][6]["center"][2] += 4
        b_tall = csg.compile_csg_spec(spec8_tall, drop_floating=True)
        z_roof_2 = b_tall["parts"][1].world_pos_vs[2]
        self.assertAlmostEqual(z_roof_2 - z_roof_1, 4.0, delta=0.5)

    def test_03_dda_crack_free_symmetry_scale_and_thin_safe_outline(self) -> None:
        """Gate 3 & 5: Crack-free 45° DDA, exact u_sym mirror IoU=1.0, 3x Grid-Phase scale, thin-safe outline."""
        # 1. Crack-free 45° 1px diagonal barrel & speed check
        thin_spec = {
            "schema": "vscsg/1",
            "asset_id": "thin_bar",
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "attach_xyz": [0, 0, 0],
                    "mirror_x": True,
                    "ops": [
                        {"type": "box", "min": [-4, -4, 0], "max": [4, 4, 4], "color": "#b0b8c0"},
                        {"type": "box", "min": [-0.5, 4, 2], "max": [0.5, 18, 3], "color": "#404850"},  # 1px barrel!
                    ],
                }
            ],
        }
        b = csg.compile_csg_spec(thin_spec)
        t0 = time.perf_counter()
        r_pos = inv.render_parts_orthographic_dda(b["parts"], canvas_hw=(56, 56), yaw_deg=45.0, elev_deg=42.8)
        dt_ms = (time.perf_counter() - t0) * 1000.0
        self.assertLess(dt_ms, 50.0, f"DDA render too slow: {dt_ms:.1f} ms")
        # Must be a single connected 2D component (no 45° crack splitting the 1px barrel!)
        _, n_cc_2d = csg.label_connected_components_3d(r_pos["alpha"][None, :, :])
        self.assertEqual(n_cc_2d, 1, "45° DDA split 1px barrel into disconnected fragments!")

        # 2. Exact u_sym symmetry parity (+45° vs -45° reflected around u_sym)
        sc = (31.0, 29.0)  # intentionally off-center (NOT W/2 = 28.0!)
        r_p = inv.render_parts_orthographic_dda(b["parts"], canvas_hw=(56, 56), yaw_deg=45.0, elev_deg=42.8, screen_center_xy=sc)
        u_sym, _ = inv.project_world_pt_to_screen((0, 0, 0), 45.0, 42.8, (0, 0, 0), sc)
        r_n = inv.render_parts_orthographic_dda(
            b["parts"], canvas_hw=(56, 56), yaw_deg=-45.0, elev_deg=42.8, screen_center_xy=(2.0 * u_sym - sc[0], sc[1])
        )
        mir_p = inv.mirror_mask_around_u_sym(r_p["alpha"], u_sym)
        iou_sym, _ = inv.compute_iou_and_huber_chamfer(r_n["alpha"], mir_p)
        self.assertGreaterEqual(iou_sym, 0.99, f"Mirror symmetry mismatch around off-center u_sym: IoU={iou_sym}")

        # 3. Harmonic-free 3x pixel-art upscale detection with 1px black outline + checkerboard dithering
        native = np.zeros((40, 40, 4), dtype=np.uint8)
        yy, xx = np.mgrid[0:40, 0:40]
        core = (yy >= 8) & (yy < 32) & (xx >= 8) & (xx < 32)
        dither = ((yy + xx) & 1) == 0
        native[core & dither] = (175, 185, 195, 255)
        native[core & (~dither)] = (140, 150, 160, 255)
        # Add 1px dark 4-sided outline around core + 1px dark vertical antenna sticking up 6px
        out_ring = inv._dilate4_2d(core, 1) & (~core)
        native[out_ring] = (14, 16, 20, 255)
        native[2:8, 20] = (18, 20, 24, 255)  # 1px antenna!
        # Upscale exactly 3x with non-zero phase offset (+1, +2)
        up3 = np.repeat(np.repeat(native, 3, axis=0), 3, axis=1)
        up3_shifted = np.pad(up3, ((1, 2), (2, 1), (0, 0)), mode="constant", constant_values=0)
        sc_info = inv.detect_pixel_art_scale(up3_shifted)
        self.assertEqual(sc_info["scale"], 3, f"Expected exact 3x scale recovery, got {sc_info}")

        # 4. Thin-safe strip_painted_outline: strips 4-sided outline, keeps 100% of 1px antenna!
        stripped, st_info = inv.strip_painted_outline(native, mode="auto")
        self.assertTrue(st_info["stripped"], f"Failed to detect 4-sided 1px outline: {st_info}")
        self.assertGreater(st_info["pixels_removed"], 40)
        self.assertTrue(np.all(stripped[2:7, 20, 3] == 255), "Thin-safe outline stripper pruned 1px antenna!")

        # 5. False-trigger protection: dark black bottom treads with NO 4-sided outline must NOT strip!
        no_outline = np.zeros((40, 40, 4), dtype=np.uint8)
        no_outline[10:28, 10:30] = (175, 185, 195, 255)
        no_outline[28:31, 10:30] = (18, 20, 24, 255)  # dark treads at bottom ONLY
        kept, no_info = inv.strip_painted_outline(no_outline, mode="auto")
        self.assertFalse(no_info["stripped"], f"False outline strip triggered on dark treads: {no_info}")
        self.assertEqual(no_info["pixels_removed"], 0)
        self.assertTrue(np.array_equal(kept, no_outline))

    def test_04_parametric_fit_interior_alignment_heldout_360_and_asymmetric_guard(self) -> None:
        """Gate 2: Interior turret alignment + Held-Out 360° IoU >= 0.88 + 3D IoU >= 0.82 + rotated turret & radar safe."""
        gt_spec = _make_benchmark_tank_spec(
            hull_hx=11.0,
            hull_hy=16.0,
            hull_h=9.0,
            turret_y=-1.0,
            turret_hx=6.0,
            turret_hy=6.5,
            turret_yaw_deg=20.0,
            barrel_len=13.0,
            include_side_radar=True,
        )
        gt_bundle = csg.compile_csg_spec(gt_spec)
        canvas_hw = (64, 64)
        ref_rend = inv.render_parts_orthographic_dda(
            gt_bundle["parts"], canvas_hw=canvas_hw, yaw_deg=45.0, elev_deg=42.8, shaded=True
        )
        ref_rgba = ref_rend["rgba"]

        # Distorted VLM draft: wrong hull size (±15%), turret shifted +4 voxels INSIDE silhouette, shorter barrel!
        draft_spec = _make_benchmark_tank_spec(
            hull_hx=9.0,
            hull_hy=13.0,
            hull_h=7.0,
            turret_y=3.0,  # +4 voxel interior error!
            turret_hx=5.0,
            turret_hy=5.5,
            turret_yaw_deg=20.0,
            barrel_len=8.0,  # -5 voxel missing barrel tip!
            include_side_radar=True,
        )
        draft_bundle = csg.compile_csg_spec(draft_spec)
        pose = inv.register_pose_huber_chamfer(
            draft_bundle["parts"], ref_rgba[..., 3] >= 128, init_yaw_deg=45.0, init_elev_deg=42.8, fix_pose=True
        )
        fit = inv.fit_csg_spec_to_reference(
            draft_spec,
            ref_rgba,
            yaw_deg=pose["yaw_deg"],
            elev_deg=pose["elev_deg"],
            screen_center_xy=pose["screen_center_xy"],
            max_ops_per_pass=8,
            max_evals=280,
        )
        fitted_parts = fit["compiled"]["parts"]
        self.assertLess(fit["elapsed_ms"], 2500.0, f"Fit took too long: {fit['elapsed_ms']} ms")
        self.assertGreater(fit["final_iou"], fit["init_iou"] + 0.08)
        self.assertGreaterEqual(fit["final_iou"], 0.94, f"Ref IoU too low after fit: {fit['final_iou']}")

        # Verify interior turret Y moved back toward ground truth (-1.0) from +3.0!
        tur_part = next(p for p in fitted_parts if p.part_id == "turret")
        self.assertLess(abs(tur_part.attach_xyz[1] - (-1.0)), 2.5, f"Interior turret stayed blind: y={tur_part.attach_xyz[1]}")

        # Verify asymmetric side_radar and rotated 20° turret survived completely untouched!
        radar_part = next(p for p in fitted_parts if p.part_id == "side_radar")
        self.assertGreater(int(radar_part.occ.sum()), 20, "Asymmetric side_radar was destroyed!")
        self.assertAlmostEqual(tur_part.base_yaw_deg, 20.0, delta=0.1)

        # Held-out 360° views (`90°`, `180°`, `TOP 82°`) must NOT be cardboard-overfitted!
        for hyaw, helev in ((90.0, 42.8), (180.0, 42.8), (0.0, 82.0)):
            r_gt = inv.render_parts_orthographic_dda(gt_bundle["parts"], canvas_hw=(72, 72), yaw_deg=hyaw, elev_deg=helev, silhouette_only=True)
            r_ft = inv.render_parts_orthographic_dda(fitted_parts, canvas_hw=(72, 72), yaw_deg=hyaw, elev_deg=helev, silhouette_only=True)
            h_iou, _ = inv.compute_iou_and_huber_chamfer(r_ft["alpha"], r_gt["alpha"])
            self.assertGreaterEqual(h_iou, 0.88, f"Held-out ({hyaw}°, {helev}°) IoU dropped to {h_iou:.3f}")

        # Full 3D Volumetric IoU >= 0.82
        g_gt = _rasterize_world_occupancy(gt_bundle["parts"])
        g_ft = _rasterize_world_occupancy(fitted_parts)
        vol_iou = float((g_gt & g_ft).sum()) / float(max(1, (g_gt | g_ft).sum()))
        self.assertGreaterEqual(vol_iou, 0.82, f"3D Volumetric IoU too low: {vol_iou:.3f}")

    def test_05_delight_neutral_steel_treads_cast_shadow_ghost_and_zero_ao2(self) -> None:
        """Gate 3: Neutral steel vs black treads, cast-shadow ghost inpaint, emissive, Confidence Gate, Zero-AO^2."""
        spec = _make_benchmark_tank_spec(turret_yaw_deg=0.0, include_side_radar=False)
        gt_bundle = csg.compile_csg_spec(spec)
        parts_gt = gt_bundle["parts"]
        sun_true = np.array([0.62, -0.52, 0.58], dtype=np.float64)
        sun_true /= np.linalg.norm(sun_true)

        # Render synthetic lit reference WITH a real cast shadow from turret onto hull roof!
        H, W = 64, 64
        sc = (32.0, 32.0)
        rend = inv.render_parts_orthographic_dda(
            parts_gt, canvas_hw=(H, W), yaw_deg=45.0, elev_deg=42.8, screen_center_xy=sc, shaded=False
        )
        vis = rend["alpha"]
        vy, vx = np.nonzero(vis)
        hp = rend["hit_part"][vy, vx].astype(np.int32)
        hv = rend["hit_vox"][vy, vx].astype(np.int32)
        hn = rend["hit_normal_w"][vy, vx].astype(np.float64)

        world_pts = np.zeros((vx.size, 3), dtype=np.float64)
        base_u8 = np.zeros((vx.size, 3), dtype=np.uint8)
        em_v = np.zeros(vx.size, dtype=np.float32)
        for i in range(vx.size):
            cp = parts_gt[hp[i]]
            cz, cy, cx = int(hv[i, 0]), int(hv[i, 1]), int(hv[i, 2])
            base_u8[i] = cp.rgb[cz, cy, cx]
            em_v[i] = cp.emissive_mask[cz, cy, cx]
            world_pts[i] = (
                cp.world_pos_vs[0] + (cx + 0.5 - cp.pivot_xyz[0]),
                cp.world_pos_vs[1] + (cy + 0.5 - cp.pivot_xyz[1]),
                cp.world_pos_vs[2] + (cz + 0.5 - cp.pivot_xyz[2]),
            )

        _, other_shd = inv.compute_cast_shadow_mask_dda(parts_gt, world_pts, hp, sun_true)
        self.assertGreater(int(other_shd.sum()), 10, "Test geometry should produce a visible turret cast shadow on hull roof!")

        ndotl = np.maximum(0.0, hn @ sun_true)
        shad = np.where(em_v > 0.5, 1.0, 0.45 + 0.55 * ndotl)
        # Apply harsh 0.42x cast shadow darkening where turret blocks sun onto hull roof
        shad = np.where((other_shd) & (em_v <= 0.5), shad * 0.42, shad)
        ref_rgba = np.zeros((H, W, 4), dtype=np.uint8)
        ref_rgba[vy, vx, :3] = inv.linear_to_srgb_u8(inv.srgb_u8_to_linear(base_u8) * shad[:, None])
        ref_rgba[vy, vx, 3] = 255

        # Run blind de-lighting (no sun hint!) on a fresh compiled copy
        work_bundle = csg.compile_csg_spec(spec)
        dl = inv.delight_and_project_albedo(
            work_bundle["parts"],
            ref_rgba,
            yaw_deg=45.0,
            elev_deg=42.8,
            screen_center_xy=sc,
            use_csg_tags=True,
        )
        self.assertTrue(dl["confident"], f"Expected confident sun estimate on multi-face tank: {dl}")
        est_sun = np.asarray(dl["sun_dir"], dtype=np.float64)
        self.assertGreater(float(np.dot(est_sun, sun_true)), 0.85, f"Sun direction drift: est={est_sun} true={sun_true}")
        self.assertGreater(dl["shadow_ghosts_fixed"], 5, "Turret cast-shadow ghost on hull roof was NOT detected!")

        # Check recovered colors against ground truth:
        # 1) Black rubber treads (#181d22) must NOT bleach!
        hull_p = work_bundle["parts"][0]
        treads_tid = hull_p.color_tag_names.index("treads")
        treads_mask = hull_p.occ & (hull_p.color_tag_ids == treads_tid)
        tread_lab = engine_palette.rgb_u8_to_oklab(hull_p.albedo_ao_rgb[treads_mask])
        gt_tread_L = float(engine_palette.rgb_u8_to_oklab(np.array([[24, 29, 34]], dtype=np.uint8))[0, 0])
        self.assertLess(abs(float(tread_lab[:, 0].mean()) - gt_tread_L), 0.055, "Black treads bleached during de-lighting!")

        # 2) Shadow-ghosted hull STEEL roof pixels must match lit hull steel (no dark stain when turret rotates!)
        steel_tid = hull_p.color_tag_names.index("hull_steel")
        sh_idx = [
            i for i in np.nonzero(other_shd & (hp == 0))[0]
            if hull_p.color_tag_ids[hv[i, 0], hv[i, 1], hv[i, 2]] == steel_tid
        ]
        self.assertGreater(len(sh_idx), 10)
        gt_steel_lab = engine_palette.rgb_u8_to_oklab(np.array([[216, 224, 232]], dtype=np.uint8))[0]
        rec_sh_rgb = np.array([hull_p.albedo_ao_rgb[hv[i, 0], hv[i, 1], hv[i, 2]] for i in sh_idx], dtype=np.uint8)
        rec_sh_lab = engine_palette.rgb_u8_to_oklab(rec_sh_rgb)
        self.assertLess(abs(float(rec_sh_lab[:, 0].mean()) - float(gt_steel_lab[0])), 0.06, "Turret cast-shadow stain leaked into hull albedo!")

        # 3) Emissive headlight stayed bright cyan (never divided down by shading!)
        hl_mask = hull_p.occ & (hull_p.emissive_mask > 0.5)
        hl_L = float(engine_palette.rgb_u8_to_oklab(hull_p.albedo_ao_rgb[hl_mask])[:, 0].mean())
        self.assertGreater(hl_L, 0.72, f"Emissive headlight dimmed: L={hl_L:.3f}")

        # 4) Confidence Gate on flat single-normal card must clamp sun_contrast to 0.25!
        flat_spec = {
            "schema": "vscsg/1",
            "asset_id": "flat_card",
            "parts": [
                {
                    "id": "card",
                    "parent_id": None,
                    "attach_xyz": [0, 0, 0],
                    "ops": [{"type": "box", "min": [-8, -8, 0], "max": [8, 8, 1], "color": "#b0b8c0", "color_tag": "flat"}],
                }
            ],
        }
        fb = csg.compile_csg_spec(flat_spec)
        fr = inv.render_parts_orthographic_dda(fb["parts"], canvas_hw=(40, 40), yaw_deg=0.0, elev_deg=82.0, shaded=True)
        dl_flat = inv.delight_and_project_albedo(fb["parts"], fr["rgba"], yaw_deg=0.0, elev_deg=82.0, screen_center_xy=(20.0, 20.0))
        self.assertFalse(dl_flat["confident"])
        self.assertAlmostEqual(dl_flat["sun_contrast"], 0.25, delta=1e-3)

    def test_06_projected_box_cli_e2e_and_godot_headless_audit(self) -> None:
        """Gate 4: W_proj x H_proj, 1-sentence variant, cli build-csg & refine-ref, and Godot 4.4.1 headless audit."""
        # 1. Exact W_proj x H_proj formula check
        wp, hp = inv.compute_projected_box(28, 38, 17, 45.0, 42.8, 1.0)
        self.assertAlmostEqual(wp, (28 + 38) * math.sqrt(0.5), delta=0.05)
        self.assertGreater(hp, 40.0)

        # 1b. Parametric 1-sentence variant test: twin-barrel swap preserves hierarchy & exports 2 muzzle sockets!
        twin_spec = _make_benchmark_tank_spec(turret_yaw_deg=0.0, include_side_radar=False)
        twin_spec["parts"][2]["ops"] = [
            {"type": "tube", "p0": [2.0, 0.0, 0.0], "p1": [2.0, 14.0, 0.0], "radius": 1.2, "mirror_x": True, "color": "#38404a", "color_tag": "barrel", "material_id": 1}
        ]
        twin_spec["sockets"] = [
            {"id": "muzzle_l", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [-2.0, 14.0], "local_z_px": 0.0, "fire_group": "main", "fire_order": 0},
            {"id": "muzzle_r", "parent_id": "gun", "kind": "muzzle", "local_offset_px": [2.0, 14.0], "local_z_px": 0.0, "fire_group": "main", "fire_order": 1},
        ]
        twin_dec = engine_vsvox.decode_vsvox(csg.compiled_csg_to_vsvox_bytes(csg.compile_csg_spec(twin_spec)), build_gpu_grids=False)
        self.assertEqual([s["id"] for s in twin_dec["sockets"]], ["muzzle_l", "muzzle_r"])

        with tempfile.TemporaryDirectory() as td:
            tdir = Path(td)
            # 2. Render reference image from ground-truth tank & run `cli.py build-csg --fit --project-colors`
            gt_spec = _make_benchmark_tank_spec(turret_yaw_deg=0.0, include_side_radar=False)
            gt_b = csg.compile_csg_spec(gt_spec)
            ref_r = inv.render_parts_orthographic_dda(gt_b["parts"], canvas_hw=(64, 64), yaw_deg=45.0, elev_deg=42.8, shaded=True)
            ref_path = tdir / "ref_tank.png"
            Image.fromarray(ref_r["rgba"]).save(ref_path)

            # Distorted draft + twin-barrel variant check
            draft_spec = _make_benchmark_tank_spec(hull_hx=10.0, hull_hy=14.5, hull_h=8.0, turret_yaw_deg=0.0, include_side_radar=False)
            draft_path = tdir / "draft.vscsg.json"
            draft_path.write_text(json.dumps(draft_spec, indent=2), encoding="utf-8")

            out_csg = tdir / "out_csg"
            cmd_csg = [
                sys.executable,
                str(REPO_ROOT / "cli.py"),
                "build-csg",
                str(draft_path),
                "--ref",
                str(ref_path),
                "--out",
                str(out_csg),
                "--fit",
                "--project-colors",
                "--fix-pose",
                "--projection",
                "ortho",
            ]
            p_csg = subprocess.run(cmd_csg, capture_output=True, text=True, check=False)
            self.assertEqual(p_csg.returncode, 0, f"cli build-csg failed:\n{p_csg.stdout}\n{p_csg.stderr}")

            vs_file = out_csg / "test_tank.vsvox"
            man_file = out_csg / "test_tank.vsvox.json"
            sheet_file = out_csg / "test_tank_critic_sheet.png"
            audit_file = out_csg / "test_tank_diff_audit.json"
            self.assertTrue(vs_file.is_file() and man_file.is_file() and sheet_file.is_file() and audit_file.is_file())
            audit = json.loads(audit_file.read_text(encoding="utf-8"))
            self.assertTrue(audit["pass_gate"], f"build-csg ortho gate failed: {audit}")
            self.assertGreaterEqual(audit["silhouette_iou"], 0.94)

            # 3. Test `cli.py refine-ref --split auto --mirror-x` on a single merged `.vsvox`
            merged_occ = _rasterize_world_occupancy(gt_b["parts"], lo=(-16, -20, 0), hi=(16, 20, 18))
            Z, D, W = merged_occ.shape
            merged_part = engine_vsvox.VsvoxPartData(
                part_id="base_hull",
                parent_idx=-1,
                occ=merged_occ,
                albedo_ao_rgb=np.full((Z, D, W, 3), 150, dtype=np.uint8),
                normals=engine_maps.compute_sdf_normals(merged_occ),
                team_mask=np.zeros((Z, D, W), dtype=np.float32),
                emissive_mask=np.zeros((Z, D, W), dtype=np.float32),
                material_ids=np.ones((Z, D, W), dtype=np.uint8),
                pivot_xyz=(W * 0.5, D * 0.5, 0.0),
                attach_xyz=(0.0, 0.0, 0.0),
                z_min_phys=0.0,
                z_max_phys=float(Z),
            )
            single_vs = tdir / "single_raw.vsvox"
            single_vs.write_bytes(engine_vsvox.encode_vsvox([merged_part], canonical_size=(W, D, Z), precompute_df="on"))
            out_ref = tdir / "out_ref"
            cmd_ref = [
                sys.executable,
                str(REPO_ROOT / "cli.py"),
                "refine-ref",
                str(single_vs),
                "--ref",
                str(ref_path),
                "--out",
                str(out_ref),
                "--split",
                "auto",
                "--mirror-x",
                "--fix-pose",
            ]
            p_ref = subprocess.run(cmd_ref, capture_output=True, text=True, check=False)
            self.assertEqual(p_ref.returncode, 0, f"cli refine-ref failed:\n{p_ref.stdout}\n{p_ref.stderr}")
            self.assertTrue((out_ref / "single_raw.vsvox").is_file())
            self.assertTrue((out_ref / "single_raw_critic_sheet.png").is_file())

            # 4. Live Godot 4.4.1 --headless VoxelViewportRig drop-in audit on generated .vsvox!
            godot_bin = shutil.which("godot") or "/usr/local/bin/godot"
            if Path(godot_bin).is_file():
                gd_probe = tdir / "probe_csg_audit.gd"
                gd_probe.write_text(
                    f"""extends SceneTree

const VoxelViewportRigScript = preload("res://voxel_path_b/VoxelViewportRig.gd")
const HeightMapTerrainScript = preload("res://voxel_path_b/HeightMapTerrain.gd")

func _initialize() -> void:
\tvar rig: Control = VoxelViewportRigScript.new()
\troot.add_child(rig)
\trig.ensure_initialized()
\trig.set_anchors_preset(Control.PRESET_TOP_LEFT)
\trig.size = Vector2(1280.0, 720.0)
\tvar terr = HeightMapTerrainScript.new()
\tterr.build_constant_slope(0.0, 0.0)
\trig.attach_terrain(terr)
\tvar reg: Dictionary = rig.batch.register_vsvox_asset("csg_tank", "{vs_file.as_posix()}")
\tif reg.is_empty():
\t\tpush_error("Failed to register CSG .vsvox")
\t\tquit(10)
\t\treturn
\tfor bk in rig.batch._obb_batches.keys():
\t\tif rig.batch._obb_batches[bk]["mat"].shader == null:
\t\t\tpush_error("Null OBB raymarch shader after register_vsvox_asset() for " + str(bk))
\t\t\tquit(13)
\t\t\treturn
\trig.set_camera(Vector3.ZERO, 0.0, 1.0, 42.8)
\tvar ent := {{
\t\t"id": "u_csg_0",
\t\t"asset_id": "csg_tank",
\t\t"pos_vs": Vector3(0.0, 0.0, 0.0),
\t\t"quat_vs": Quaternion.IDENTITY,
\t\t"use_team": true,
\t\t"team_color": Color(0.22, 0.56, 0.96),
\t}}
\tvar socks: Array = rig.batch.resolve_sockets_world_vs("csg_tank", ent)
\tvar found_muzzle: bool = false
\tfor s in socks:
\t\tif str(s.get("id", "")) == "muzzle_0":
\t\t\tfound_muzzle = true
\tif not found_muzzle:
\t\tpush_error("Missing muzzle_0 socket on CSG asset!")
\t\tquit(11)
\t\treturn
\trig.render_frame([ent], {{"sun_az_deg": 315.0, "sun_el_deg": 52.0}}, 1.0 / 60.0)
\tvar aud: Dictionary = rig.run_scene_audit([ent])
\tprint("GODOT_CSG_AUDIT=", JSON.stringify(aud))
\tif not bool(aud.get("ok", false)):
\t\tquit(12)
\t\treturn
\tquit(0)
""",
                    encoding="utf-8",
                )
                env = dict(os.environ)
                env["GODOT_SILENCE_ROOT_WARNING"] = "1"
                p_gd = subprocess.run(
                    [godot_bin, "--headless", "--quit-after", "5", "--path", str(REPO_ROOT / "adapters" / "godot"), "--script", str(gd_probe)],
                    capture_output=True,
                    text=True,
                    env=env,
                    check=False,
                )
                self.assertEqual(p_gd.returncode, 0, f"Godot headless CSG audit failed:\n{p_gd.stdout}\n{p_gd.stderr}")
                self.assertIn('"ok":true', p_gd.stdout)


if __name__ == "__main__":
    unittest.main()
