"""Commit 4B tests: AI_MODEL_BUILDER_CONTRACT.md MaterialLUT sync, vscsg/2 smooth_blend,
ST-AN smoothness on smooth_blend, and objective cli.py validate-asset structural lints.
"""

from __future__ import annotations

import json
import math
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine.csg_voxel import (
    _expand_ops_side_split,
    _op_bounds_local,
    _resolve_bone_xform,
    compile_csg_spec,
    compiled_csg_to_vsvox_bytes,
    csg_validate,
)
from engine.maps import compute_sdf_normals
from engine.materials import DEFAULT_MATERIAL_SPECS, decode_octahedral_u8
from engine.vsvox import VsvoxPartData, decode_vsvox, encode_vsvox, write_vsvox_file


def _skin_mask(occ: np.ndarray) -> np.ndarray:
    p = np.pad(occ, 1, mode="constant", constant_values=False)
    adj_air = (
        (~p[:-2, 1:-1, 1:-1])
        | (~p[2:, 1:-1, 1:-1])
        | (~p[1:-1, :-2, 1:-1])
        | (~p[1:-1, 2:, 1:-1])
        | (~p[1:-1, 1:-1, :-2])
        | (~p[1:-1, 1:-1, 2:])
    )
    return occ & adj_air


def _analytical_two_sphere_smin_grad(
    x: np.ndarray,
    y: np.ndarray,
    z: np.ndarray,
    c1: tuple[float, float, float],
    r1: float,
    c2: tuple[float, float, float],
    r2: float,
    k: float,
) -> np.ndarray:
    """Exact analytical unit gradient of polynomial `smin(d1, d2, k)` for two spheres."""
    dx1, dy1, dz1 = x - c1[0], y - c1[1], z - c1[2]
    dx2, dy2, dz2 = x - c2[0], y - c2[1], z - c2[2]
    l1 = np.sqrt(dx1 * dx1 + dy1 * dy1 + dz1 * dz1)
    l2 = np.sqrt(dx2 * dx2 + dy2 * dy2 + dz2 * dz2)
    d1 = l1 - r1
    d2 = l2 - r2
    g1 = np.stack((dx1 / np.maximum(l1, 1e-8), dy1 / np.maximum(l1, 1e-8), dz1 / np.maximum(l1, 1e-8)), axis=-1)
    g2 = np.stack((dx2 / np.maximum(l2, 1e-8), dy2 / np.maximum(l2, 1e-8), dz2 / np.maximum(l2, 1e-8)), axis=-1)
    h = np.clip(0.5 + 0.5 * (d2 - d1) / k, 0.0, 1.0)[..., None]
    # d(smin)/dp = h * grad(d1) + (1 - h) * grad(d2) (since dh terms cancel identically!)
    g = h * g1 + (1.0 - h) * g2
    gn = np.sqrt(np.sum(g * g, axis=-1, keepdims=True))
    return (g / np.maximum(gn, 1e-8)).astype(np.float32)


class TestV150CsgContract(unittest.TestCase):
    def test_01_contract_material_table_and_examples_sync(self) -> None:
        """Exact drift test: AI_MODEL_BUILDER_CONTRACT.md 0..15 table MUST match DEFAULT_MATERIAL_SPECS 100%."""
        doc_path = REPO_ROOT / "docs" / "AI_MODEL_BUILDER_CONTRACT.md"
        text = doc_path.read_text(encoding="utf-8")

        row_re = re.compile(
            r"^\|\s*`?(\d+)`?\s*\|\s*([^|]+?)\s*\|\s*`?([0-9]+\.[0-9]+)`?\s*\|\s*`?([0-9]+\.[0-9]+)`?\s*\|\s*`?([0-9]+\.[0-9]+)`?\s*\|\s*`?([0-9]+\.[0-9]+)`?\s*\|$"
        )
        parsed: list[tuple[int, str, float, float, float, float]] = []
        for line in text.splitlines():
            m = row_re.match(line.strip())
            if m:
                parsed.append(
                    (
                        int(m.group(1)),
                        m.group(2).strip(),
                        float(m.group(3)),
                        float(m.group(4)),
                        float(m.group(5)),
                        float(m.group(6)),
                    )
                )

        self.assertEqual(len(parsed), 16, f"Expected 16 material rows in {doc_path}, found {len(parsed)}")
        for exp, got in zip(DEFAULT_MATERIAL_SPECS, parsed):
            self.assertEqual(got[0], exp[0])
            self.assertEqual(got[1], exp[1], f"Material ID {exp[0]} name mismatch")
            for idx, field_name in ((2, "roughness"), (3, "specular"), (4, "metallic"), (5, "fresnel")):
                self.assertAlmostEqual(
                    got[idx], exp[idx], places=4, msg=f"Material ID {exp[0]} {field_name} mismatch"
                )

        # Verify VoxelVfxDirector 5-axis reference table & compilable JSON examples in contract
        self.assertIn("VoxelVfxDirector", text)
        self.assertIn("smooth_blend", text)
        json_blocks = re.findall(r"```json\s*(\{.*?\})\s*```", text, flags=re.DOTALL)
        self.assertGreaterEqual(len(json_blocks), 3, "Contract must contain vscsg/1 + 2 canonical clips[] JSON examples")
        for jb in json_blocks:
            spec = json.loads(jb)
            val = csg_validate(spec)
            self.assertTrue(val["ok"], f"Contract JSON example failed csg_validate: {val['errors']}")
            bundle = compile_csg_spec(spec, strict=True)
            self.assertGreater(len(bundle["parts"]), 0)

    def test_02_smooth_blend_symmetry_zero_seam_zero_clipping_and_all_primitives(self) -> None:
        """(a) mirror_x smooth_blend: _op_bounds_local padded by ceil(0.5*k)+1, 0 seam, 0 bulge clipping, 6 SDF primitives."""
        k = 3.0
        sb_sym = {
            "type": "smooth_blend",
            "k": k,
            "children": [
                {
                    "type": "sphere",
                    "center": [4.5, 0.0, 8.0],
                    "radius": 5.0,
                    "mirror_x": True,
                    "color": "#7a9e6a",
                    "material_id": 8,
                }
            ],
        }
        # _op_bounds_local MUST pad by ceil(0.5 * k) + 1 = 3 around [-9.5..9.5, -5..5, 3..13]
        bx0, bx1, by0, by1, bz0, bz1 = _op_bounds_local(sb_sym, False)
        pad = math.ceil(0.5 * k) + 1
        self.assertAlmostEqual(bx0, -9.5 - pad, places=4)
        self.assertAlmostEqual(bx1, 9.5 + pad, places=4)
        self.assertAlmostEqual(bz0, 3.0 - pad, places=4)
        self.assertAlmostEqual(bz1, 13.0 + pad, places=4)

        spec = {
            "schema": "vscsg/2",
            "asset_id": "sym_blend_test",
            "parts": [{"id": "body", "parent_id": None, "ops": [sb_sym]}],
        }
        self.assertTrue(csg_validate(spec)["ok"])
        bundle = compile_csg_spec(spec, drop_floating=False, strict=True)
        part = bundle["parts"][0]
        occ = part.occ
        self.assertEqual(part.floating_components, 0)
        # Exact X mirror symmetry
        self.assertTrue(np.array_equal(occ, occ[:, :, ::-1]), "mirror_x smooth_blend must be 100% X-symmetric")

        # Compare against unblended union (k=0) to prove organic bulge exists AND is unclipped!
        sb_hard = json.loads(json.dumps(sb_sym))
        sb_hard["k"] = 0.0
        hard_bundle = compile_csg_spec(
            {"schema": "vscsg/2", "asset_id": "hard", "parts": [{"id": "body", "parent_id": None, "ops": [sb_hard]}]}
        )
        self.assertGreater(int(occ.sum()), int(hard_bundle["parts"][0].occ.sum()))

        # Check 0 center-plane symmetry seam: normals straddling x=0 must match smoothly (nx near 0, no crease!)
        W = occ.shape[2]
        self.assertEqual(W % 2, 0)
        mid_r = W // 2
        mid_l = mid_r - 1
        norms = compute_sdf_normals(occ, sigma=1.2, canonical_dz=1.0, material_ids=np.full(occ.shape, 8, dtype=np.uint8))
        skin = _skin_mask(occ)
        center_skin = skin[:, :, mid_l] & skin[:, :, mid_r]
        self.assertTrue(bool(center_skin.any()))
        nl = norms[:, :, mid_l][center_skin]
        nr = norms[:, :, mid_r][center_skin]
        # Mirror across X=0: nx flips sign (should be small near seam), ny/nz match smoothly
        nr_mir = nr.copy()
        nr_mir[:, 0] = -nr_mir[:, 0]
        seam_ang_deg = np.degrees(np.arccos(np.clip(np.sum(nl * nr_mir, axis=-1), -1.0, 1.0)))
        self.assertLess(float(np.max(seam_ang_deg)), 20.0, f"Center-plane seam detected: max={seam_ang_deg.max():.2f} deg")
        self.assertLess(float(np.max(np.abs(nl[:, 0]))), 0.25, "Seam normals should not tilt sharply into X=0")

        # Exercise ALL 6 supported analytical SDF primitives inside smooth_blend + 3D Bayer 4x4 material zone
        all6_spec = {
            "schema": "vscsg/2",
            "asset_id": "all6_sdf",
            "parts": [
                {
                    "id": "creature",
                    "parent_id": None,
                    "ops": [
                        {
                            "type": "smooth_blend",
                            "k": 2.0,
                            "children": [
                                {"type": "box", "min": [-5, -5, 0], "max": [5, 5, 8], "color": "#556677", "material_id": 1},
                                {"type": "chamfer_box", "min": [-4, -4, 7], "max": [4, 4, 14], "chamfer_xy": 1.5, "chamfer_z": 1.0, "color": "#99aabb", "material_id": 2},
                                {"type": "cylinder", "center": [0, 0, 13], "radius": 3.5, "height": 5.0, "axis": "z", "color": "#44aa55", "material_id": 8},
                                {"type": "capsule", "p0": [4, 0, 10], "p1": [8, 2, 4], "radius": 2.2, "mirror_x": True, "color": "#cc6633", "material_id": 9},
                                {"type": "ellipsoid", "center": [0, 2, 18], "radius": [3.5, 4.5, 3.0], "color": "#38bdf8", "material_id": 4},
                                {"type": "sphere", "center": [0, -4, 10], "radius": 3.0, "color": "#eab308", "material_id": 14},
                            ],
                        }
                    ],
                }
            ],
        }
        self.assertTrue(csg_validate(all6_spec)["ok"])
        b6 = compile_csg_spec(all6_spec, drop_floating=True, strict=True)
        p6 = b6["parts"][0]
        self.assertGreater(int(p6.occ.sum()), 400)
        # Multiple materials preserved in blended output (3D Bayer 4x4 in blend zone)
        used_mats = set(int(m) for m in np.unique(p6.material_ids[p6.occ]))
        self.assertGreaterEqual(len(used_mats), 4)

        # Verify 3D Bayer 4x4 applies ONLY inside blend zone h in [0.25, 0.75] for >= 4 vox features
        bayer_spec = {
            "schema": "vscsg/2",
            "asset_id": "bayer_zone_test",
            "parts": [
                {
                    "id": "p",
                    "parent_id": None,
                    "ops": [
                        {
                            "type": "smooth_blend",
                            "k": 4.0,
                            "children": [
                                {"type": "box", "min": [-6, -8, 0], "max": [6, 0, 8], "color": "#cc3333", "material_id": 1},
                                {"type": "box", "min": [-6, 0, 0], "max": [6, 8, 8], "color": "#3366cc", "material_id": 2},
                            ],
                        }
                    ],
                }
            ],
        }
        bp = compile_csg_spec(bayer_spec, strict=True)["parts"][0]
        # Far from y=0 seam (h > 0.75 or h < 0.25): pure mat 1 or pure mat 2!
        self.assertTrue(bool((bp.material_ids[:, :3, :] == 1)[bp.occ[:, :3, :]].all()))
        self.assertTrue(bool((bp.material_ids[:, -3:, :] == 2)[bp.occ[:, -3:, :]].all()))
        # Near y=0 seam (h in [0.25, 0.75]): BOTH mat 1 and mat 2 interleaved via 3D Bayer 4x4!
        mid_y = bp.occ.shape[1] // 2
        seam_mats = bp.material_ids[:, mid_y - 1 : mid_y + 1, :][bp.occ[:, mid_y - 1 : mid_y + 1, :]]
        self.assertTrue(bool((seam_mats == 1).any() and (seam_mats == 2).any()))

        # Verify recursive _expand_ops_side_split & _resolve_bone_xform on smooth_blend
        rec_ops = _expand_ops_side_split(
            [
                {
                    "type": "smooth_blend",
                    "k": 2.0,
                    "bone": "limb",
                    "mirror_x": True,
                    "bone_pivot": [3.0, 0.0, 8.0],
                    "children": [{"type": "capsule", "p0": [3, 0, 8], "p1": [3, 0, 1], "radius": 2.0}],
                }
            ]
        )
        self.assertEqual(len(rec_ops), 2)
        self.assertEqual([o["bone"] for o in rec_ops], ["limb_l", "limb_r"])
        self.assertEqual(rec_ops[1]["children"][0]["bone"], "limb_r")
        R_r, piv_r, _t_r, rot_r = _resolve_bone_xform(
            "limb_r", rec_ops[1], {"limb_r": {"rot_x": 30.0}}, (0.0, 0.0, 0.0)
        )
        self.assertTrue(rot_r)
        self.assertAlmostEqual(float(piv_r[0]), -3.0, places=4)
        self.assertAlmostEqual(float(R_r[1, 1]), math.cos(math.radians(30.0)), places=4)

    def test_03_smooth_blend_animated_clips_and_1vox_twin_barrels(self) -> None:
        """(b) Animated clips[] deform bone children inside smooth_blend; (c) 1-vox twin barrels stay separated."""
        anim_spec = {
            "schema": "vscsg/2",
            "asset_id": "organic_walker",
            "parts": [
                {
                    "id": "body",
                    "parent_id": None,
                    "ops": [
                        {
                            "type": "smooth_blend",
                            "k": 2.0,
                            "children": [
                                {"type": "ellipsoid", "center": [0, 0, 11], "radius": [4.5, 3.5, 5.0], "color": "#648252", "material_id": 8},
                                {"type": "capsule", "p0": [4.5, 0, 10], "p1": [5.5, 0, 1], "radius": 2.0, "mirror_x": True, "bone": "leg", "bone_pivot": [4.5, 0, 10], "color": "#4f6b41", "material_id": 8},
                            ],
                        }
                    ],
                }
            ],
            "clips": [
                {
                    "id": "walk",
                    "part_id": "body",
                    "fps": 10.0,
                    "loop": True,
                    "frames": [
                        {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": 0.0}, "leg_r": {"rot_x": 0.0}}},
                        {"hip_bob_z": 1.0, "bones": {"leg_l": {"rot_x": 35.0}, "leg_r": {"rot_x": -35.0}}},
                        {"hip_bob_z": 0.0, "bones": {"leg_l": {"rot_x": -35.0}, "leg_r": {"rot_x": 35.0}}},
                    ],
                }
            ],
        }
        self.assertTrue(csg_validate(anim_spec)["ok"])
        bundle = compile_csg_spec(anim_spec, drop_floating=True, strict=True)
        bp = bundle["parts"][0]
        self.assertEqual(len(bp.extra_frames), 2)

        f0 = bp.occ
        f1 = bp.extra_frames[0]["occ"]
        f2 = bp.extra_frames[1]["occ"]
        # Voxels genuinely move/deform across frames (0 frozen limbs!)
        self.assertGreater(int(np.logical_xor(f0, f1).sum()), 80)
        self.assertGreater(int(np.logical_xor(f1, f2).sum()), 120)

        # Anti-phase stride inside smooth_blend: left vs right lower leg centroids shift in opposite Y!
        mid_x = f1.shape[2] // 2
        y_l = float(np.where(f1[:7, :, mid_x + 1 :])[1].mean())
        y_r = float(np.where(f1[:7, :, :mid_x])[1].mean())
        self.assertGreater(abs(y_l - y_r), 3.0, f"Blended limbs did not swing in anti-phase: y_l={y_l}, y_r={y_r}")

        # Verify .vsvox encode/decode round-trip works for vscsg/2 animated smooth_blend
        raw = compiled_csg_to_vsvox_bytes(bundle, precompute_df="on")
        dec = decode_vsvox(raw)
        self.assertEqual(dec["parts"][0]["frame_count"], 3)

        # (c) 1-vox twin barrels separated by 1-vox air gap -> ZERO destructive morphological close!
        # Note: voxel centers are half-integers (..., -1.5, -0.5, +0.5, +1.5, ...), so
        # [-2, -1] hits x=-1.5 (1 vox), [-1, 0] is air at x=-0.5 (1 vox gap), [0, 1] hits x=+0.5 (1 vox).
        twin_spec = {
            "schema": "vscsg/2",
            "asset_id": "twin_barrel_test",
            "parts": [
                {
                    "id": "gun",
                    "parent_id": None,
                    "ops": [
                        {"type": "box", "min": [-2.0, -2.0, 0.0], "max": [1.0, 2.0, 3.0], "color": "#475569", "material_id": 12},
                        {"type": "box", "min": [-2.0, 2.0, 1.0], "max": [-1.0, 11.0, 2.0], "color": "#334155", "material_id": 12},
                        {"type": "box", "min": [0.0, 2.0, 1.0], "max": [1.0, 11.0, 2.0], "color": "#334155", "material_id": 12},
                        {
                            "type": "smooth_blend",
                            "k": 0.5,
                            "children": [
                                {"type": "box", "min": [-2.0, 2.0, 1.0], "max": [-1.0, 11.0, 2.0], "color": "#334155", "material_id": 12},
                                {"type": "box", "min": [0.0, 2.0, 1.0], "max": [1.0, 11.0, 2.0], "color": "#334155", "material_id": 12},
                            ],
                        },
                    ],
                }
            ],
        }
        tb = compile_csg_spec(twin_spec, drop_floating=False, strict=True)["parts"][0]
        # Grid X centers: [-1.5, -0.5, +0.5] -> W=3; tip_slice has col 0 solid, col 1 (gap) EMPTY, col 2 solid!
        self.assertEqual(tb.occ.shape[2], 3)
        tip_slice = tb.occ[:, -5:, :]
        self.assertTrue(bool(tip_slice[:, :, 0].any()))
        self.assertFalse(bool(tip_slice[:, :, 1].any()), "1-vox air gap between twin barrels was closed!")
        self.assertTrue(bool(tip_slice[:, :, 2].any()))

    def test_04_stan_normals_on_smooth_blend_under_2_5_deg(self) -> None:
        """(d) ST-AN normals on smooth_blend achieve < 2.5 deg mean error vs analytical sphere-blend."""
        c1 = (0.0, -5.0, 11.0)
        c2 = (0.0, 5.0, 11.0)
        r = 11.0
        k = 3.0
        for mid in (1, 8):  # Test both hard-surface Painted Steel (1) and organic Foliage (8)
            spec = {
                "schema": "vscsg/2",
                "asset_id": f"sphere_blend_m{mid}",
                "parts": [
                    {
                        "id": "blob",
                        "parent_id": None,
                        "ops": [
                            {
                                "type": "smooth_blend",
                                "k": k,
                                "children": [
                                    {"type": "sphere", "center": list(c1), "radius": r, "color": "#88aa66", "material_id": mid},
                                    {"type": "sphere", "center": list(c2), "radius": r, "color": "#88aa66", "material_id": mid},
                                ],
                            }
                        ],
                    }
                ],
            }
            bundle = compile_csg_spec(spec, drop_floating=True, strict=True)
            vbytes = compiled_csg_to_vsvox_bytes(bundle, normal_sigma=1.2, precompute_df="on")
            dec = decode_vsvox(vbytes)
            pt = dec["parts"][0]
            occ = pt["occ"]
            skin = _skin_mask(occ)
            sz, sy, sx = np.nonzero(skin)

            # Reconstruct local voxel centers in CSG coordinate frame
            px, py, pz = pt["pivot_xyz"]
            lx = sx.astype(np.float32) + np.float32(0.5 - px)
            ly = sy.astype(np.float32) + np.float32(0.5 - py)
            lz = sz.astype(np.float32) + np.float32(0.5 - pz)
            gt_norms = _analytical_two_sphere_smin_grad(lx, ly, lz, c1, r, c2, r, k)

            # Decode quantized octahedral normals stored in .vsvox (full pipeline including ST-AN + Oct8!)
            grid = pt["gpu_grid_stacked"]
            s1 = pt["skin_tex1_stacked_rgba"]
            g_idx = (grid[sz, sy, sx, 0].astype(np.int32) | (grid[sz, sy, sx, 1].astype(np.int32) << 8)) - 256
            pred_norms = decode_octahedral_u8(s1[g_idx, :2])

            ang_deg = np.degrees(np.arccos(np.clip(np.sum(pred_norms * gt_norms, axis=-1), -1.0, 1.0)))
            mean_err = float(np.mean(ang_deg))
            self.assertLess(
                mean_err,
                2.5,
                f"ST-AN smooth_blend (mat={mid}) mean angular error {mean_err:.3f} deg >= 2.5 deg!",
            )

    def test_05_validate_asset_objective_lints_floating_and_dark_snow_palettes(self) -> None:
        """(e) validate-asset catches floating islands & bad sockets/budgets AND accepts dark/snow palettes cleanly."""
        with tempfile.TemporaryDirectory(prefix="v150_qa_") as td:
            root = Path(td)

            # 1. Floating island detection (26-connected)
            Z, D, W = 10, 10, 10
            occ_flt = np.zeros((Z, D, W), dtype=bool)
            occ_flt[0:4, 2:8, 2:8] = True
            occ_flt[7:9, 4:6, 4:6] = True  # disconnected floating island!
            alb = np.full((Z, D, W, 3), 140, dtype=np.uint8)
            norms = compute_sdf_normals(occ_flt, sigma=1.0)
            zf = np.zeros((Z, D, W), dtype=np.float32)
            p_flt = VsvoxPartData(
                part_id="hull", parent_idx=-1, occ=occ_flt, albedo_ao_rgb=alb, normals=norms, team_mask=zf, emissive_mask=zf
            )
            flt_path = write_vsvox_file(
                root / "floating.vsvox", encode_vsvox([p_flt], canonical_size=(W, D, Z), precompute_df="on")
            )
            proc_flt = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "validate-asset", str(flt_path), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            rep_flt = json.loads(proc_flt.stdout)
            self.assertGreater(rep_flt["floating_components"], 0)
            self.assertTrue(any("26-connected" in w for w in rep_flt["warnings"]))

            # 2. Dark stealth (#080a0e) AND white snow (#f8fafc) factions MUST pass with 0 errors and 0 warnings!
            for label, hex_col in (("dark_stealth", "#080a0e"), ("white_snow", "#f8fafc")):
                spec = {
                    "schema": "vscsg/2",
                    "asset_id": label,
                    "parts": [
                        {
                            "id": "hull",
                            "parent_id": None,
                            "ops": [
                                {
                                    "type": "chamfer_box",
                                    "min": [-6, -8, 0],
                                    "max": [6, 8, 7],
                                    "chamfer_xy": 1.5,
                                    "color": hex_col,
                                    "material_id": 0,
                                }
                            ],
                        }
                    ],
                    "sockets": [
                        {"id": "muzzle_0", "parent_id": "hull", "kind": "muzzle", "local_offset_px": [0, 8], "local_z_px": 4}
                    ],
                }
                vbytes = compiled_csg_to_vsvox_bytes(compile_csg_spec(spec, drop_floating=True), precompute_df="on")
                vp = write_vsvox_file(root / f"{label}.vsvox", vbytes)
                for role in ("infantry", "vehicle"):
                    proc = subprocess.run(
                        [sys.executable, str(REPO_ROOT / "cli.py"), "validate-asset", str(vp), "--role", role, "--json"],
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                    self.assertEqual(proc.returncode, 0, f"{label} ({role}) failed: {proc.stdout}\n{proc.stderr}")
                    rep = json.loads(proc.stdout)
                    self.assertTrue(rep["ok"])
                    self.assertEqual(rep["errors"], [])
                    self.assertEqual(rep["warnings"], [])

            # 3. Objective structural failure: invalid socket parent_id
            bad_bytes = encode_vsvox(
                [VsvoxPartData(part_id="hull", parent_idx=-1, occ=occ_flt[:4].copy(), albedo_ao_rgb=alb[:4].copy(), normals=norms[:4].copy(), team_mask=zf[:4].copy(), emissive_mask=zf[:4].copy())],
                canonical_size=(W, D, 4),
                sockets=[{"id": "muzzle_0", "parent_id": "missing_turret", "kind": "muzzle", "local_offset_px": [0, 4], "local_z_px": 2}],
                precompute_df="on",
            )
            bad_sock_path = write_vsvox_file(root / "bad_sock.vsvox", bad_bytes)
            proc_bad = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "validate-asset", str(bad_sock_path), "--json"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_bad.returncode, 1)
            rep_bad = json.loads(proc_bad.stdout)
            self.assertFalse(rep_bad["ok"])
            self.assertTrue(any("missing_turret" in e for e in rep_bad["errors"]))


if __name__ == "__main__":
    unittest.main()
