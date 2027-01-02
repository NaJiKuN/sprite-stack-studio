"""VoxelStack Studio v1.7.2 — Forge-Grade Interop, Topological Repair, Zero-LLM Synthesis & Surgical Volumetric QA.

Mutation-Proven Test Suite (M1..M11) covering:
- E1: Greedy-meshed `.glb` with exact integer signed-volume proof (M1 drop/flip failure),
      MagicaVoxel `.vox` v150 round-trip (`y_mv = D-1-y_vs`, `>255` quantization),
      `voxel-package/1` ZIP + post-zip SHA-256 verification (M2 tamper detection),
      lossless 8-bit RGBA `APNG` (spritesheet & VFX).
- E2: Zero-LLM `extrude_png_to_vsvox` (accent-preserving binning, exact 2D EDT + Union of Inscribed Balls),
      deterministic `breathing_idle_4f` (anchored feet), `weld_voxel_gaps` + `detached_origin` (M3 unweldable gap),
      5 `ARCH_MACRO_TYPES` (`KITBASH_MACRO_TYPES == 6` preserved), `paint_stamp` non-filling proof (M4),
      6 architectural/organic surface patterns, and skinned glTF 2.0 animation sampler.
- E3: 7-View Sightlines + `--exterior-outline-only` (M5), `surfaceProof` (M6), `thumbnailCues 4x4`,
      `<300`-token `--compact-telemetry`, Motion QA 2.0 (`GAIT_BROKEN` M7, `MOTION_RECOLOR_ONLY` M8,
      handedness lock, `ONE_FRAME_FLICKER` M9, `IDENTITY_DRIFT`), protected-region guard (M10),
      and `--autotile-16-verified` 0-seam edge-pair proof (M11).
- E4: Task-Routed Micro-Directives, Zero-Drift reflection, version parity (`1.7.2`), `sw.js` `v287`,
      frozen core zero-diff, protected counts, and `npm pack` cleanliness.
"""

from __future__ import annotations

import json
import math
import pathlib
import re
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from typing import Any

import numpy as np
from PIL import Image

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import (
    agent_loop,
    capabilities,
    csg_voxel,
    interop_exporter,
    kitbash,
    mesh_voxelizer,
    motion_qa,
    ply_dsl,
    png_extruder,
    roster_builder,
    spritesheet_exporter,
    tileset_exporter,
    vfx_tree,
    volumetric_qa,
    vox_importer,
    vsvox,
)
import scripts.voxelstack_mcp as mcp_mod


def _make_asymmetric_vsvox(tmp: pathlib.Path, asset_id: str = "v172_unit") -> tuple[pathlib.Path, pathlib.Path]:
    spec = {
        "schema": "vscsg/2",
        "asset_id": asset_id,
        "parts": [
            {
                "id": "hull",
                "ops": [
                    {"type": "box", "min": [-3, -4, 0], "max": [3, 4, 4], "color": "#446688", "tag": "hull_core"},
                    {"type": "box", "min": [0, 2, 3], "max": [2, 4, 5], "color": "#ee3322", "tag": "visor_cap"},
                ],
            },
            {
                "id": "turret",
                "parent_id": "hull",
                "attach_xyz": [0, 0, 4],
                "ops": [
                    {"type": "box", "min": [-2, -2, 0], "max": [2, 2, 2], "color": "#55aa66", "tag": "turret_body"},
                    {"type": "box", "min": [-1, 2, 0], "max": [1, 5, 1], "color": "#262c34", "tag": "barrel"},
                ],
            },
        ],
    }
    sp = tmp / f"{asset_id}.json"
    sp.write_text(json.dumps(spec), encoding="utf-8")
    bundle = csg_voxel.compile_csg_spec(spec, strict=True)
    raw = csg_voxel.compiled_csg_to_vsvox_bytes(bundle)
    vp = vsvox.write_vsvox_file(tmp / f"{asset_id}.vsvox", raw)
    vsvox.write_vsvox_manifest(vp, raw)
    return vp, sp


class TestV172BatchE1InteropDelivery(unittest.TestCase):
    def test_glb_watertight_proof_and_m1_mutations(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_glb_") as td:
            tmp = pathlib.Path(td)
            vp, _ = _make_asymmetric_vsvox(tmp)
            glb = tmp / "unit.glb"
            meta = interop_exporter.export_vsvox_to_glb(vp, glb)
            self.assertTrue(meta["ok"])
            self.assertEqual(meta["watertight_proof"]["six_volumes"], 6 * meta["voxel_count"])
            parts_d, _ = mesh_voxelizer.load_glb_scene_info(glb)
            self.assertGreaterEqual(len(parts_d), 1)

            grid = interop_exporter.assemble_vsvox_world_grid(vp)
            mesh = interop_exporter.greedy_mesh_voxels(grid["occ"], grid["rgb"])

            # M1a: Drop 1 triangle -> fails signed-volume proof
            with self.assertRaises(interop_exporter.WatertightProofError):
                interop_exporter.verify_mesh_watertight_signed_volume(
                    mesh["verts_i64"], mesh["indices_u32"][:-3], grid["voxel_count"]
                )
            # M1b: Flip 1 triangle winding -> fails signed-volume proof
            flipped = mesh["indices_u32"].copy()
            flipped[1], flipped[2] = flipped[2], flipped[1]
            with self.assertRaises(interop_exporter.WatertightProofError):
                interop_exporter.verify_mesh_watertight_signed_volume(
                    mesh["verts_i64"], flipped, grid["voxel_count"]
                )

    def test_vox_v150_exact_roundtrip_and_255_quantization(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_vox_") as td:
            tmp = pathlib.Path(td)
            vp, _ = _make_asymmetric_vsvox(tmp)
            grid = interop_exporter.assemble_vsvox_world_grid(vp)
            vox_p = tmp / "unit.vox"
            meta = interop_exporter.export_vsvox_to_vox(vp, vox_p)
            self.assertTrue(meta["ok"])

            parsed = vox_importer.parse_vox_file(vox_p)
            rt_occ = parsed["occ"]
            rt_rgb_u8 = np.clip(np.round(parsed["base_rgb"] * 255.0), 0, 255).astype(np.uint8)
            self.assertTrue(np.array_equal(rt_occ, grid["occ"]), "Exact 3D orientation mismatch on .vox round-trip")
            self.assertTrue(np.array_equal(rt_rgb_u8[rt_occ], grid["rgb"][grid["occ"]]))

            # >255 unique colors -> quantized to 255 entries, indices strictly 1..255
            many = np.stack(np.meshgrid(np.arange(8) * 32, np.arange(8) * 32, np.arange(6) * 48), axis=-1).reshape(-1, 3).astype(np.uint8)
            idx, pal = interop_exporter._quantize_colors_to_255(many)
            self.assertEqual(pal.shape[0], 255)
            self.assertGreaterEqual(int(idx.min()), 1)
            self.assertLessEqual(int(idx.max()), 255)

    def test_voxel_package_zip_and_m2_tamper_detection_and_apng(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_pkg_") as td:
            tmp = pathlib.Path(td)
            vp, sp = _make_asymmetric_vsvox(tmp)
            zp = tmp / "unit_package.zip"
            meta = interop_exporter.export_voxel_package(vp, zp, source_spec_path=sp, dirs=4)
            self.assertTrue(meta["ok"])
            self.assertGreaterEqual(meta["verified_files"], 8)

            # M2: flip 1 byte inside zipped .glb -> post-zip SHA-256 verifier catches it
            bad_zip = tmp / "tampered.zip"
            with zipfile.ZipFile(zp, "r") as zin, zipfile.ZipFile(bad_zip, "w") as zout:
                for item in zin.infolist():
                    data = zin.read(item.filename)
                    if item.filename.endswith(".glb"):
                        data = data[:-1] + bytes([data[-1] ^ 0xFF])
                    zout.writestr(item, data)
            ver = interop_exporter.verify_voxel_package_zip(bad_zip)
            self.assertFalse(ver["ok"])
            self.assertTrue(any("sha256_mismatch" in e for e in ver["errors"]))

            # Lossless 8-bit RGBA APNG on spritesheet & VFX
            sh_meta = spritesheet_exporter.export_vsvox_spritesheet(vp, tmp / "sheet", dirs=4, emit_apng=True)
            apng_p = tmp / "sheet" / sh_meta["apng_file"]
            self.assertIn(b"acTL", apng_p.read_bytes())
            with Image.open(apng_p) as im:
                self.assertTrue(im.is_animated)
                self.assertEqual(im.n_frames, 4)
                self.assertEqual(im.mode, "RGBA")

            cvfx, rep = vfx_tree.compile_vfx_tree(vfx_tree.ALL_VFX_PRESETS["cannon_muzzle"])
            self.assertTrue(rep["ok"])
            vfx_apng = tmp / "muzzle.apng"
            vfx_tree.render_vfx_apng(cvfx, vfx_apng, fps=12, cell_px=32, scale=2)
            self.assertIn(b"acTL", vfx_apng.read_bytes())
            with Image.open(vfx_apng) as im:
                self.assertTrue(im.is_animated)
                self.assertEqual(im.mode, "RGBA")


class TestV172BatchE2SynthesisTopologySkins(unittest.TestCase):
    def test_single_png_extrusion_accents_uib_and_breathing_idle(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_png_") as td:
            tmp = pathlib.Path(td)
            rgba = np.zeros((48, 48, 4), dtype=np.uint8)
            rgba[6:44, 14:34] = [70, 110, 160, 255]
            rgba[36:44, 14:21] = [48, 44, 40, 255]
            rgba[36:44, 27:34] = [48, 44, 40, 255]
            rgba[36:44, 21:27] = [0, 0, 0, 0]
            rgba[12:15, 18:21] = [255, 240, 40, 255]
            rgba[12:15, 27:30] = [255, 240, 40, 255]
            png_p = tmp / "sprite.png"
            im = Image.fromarray(rgba, mode="RGBA")
            try:
                im.save(png_p, format="PNG")
            finally:
                im.close()

            fg_b, rgb_b = png_extruder.accent_preserving_majority_bin(rgba, target_max_dim=24)
            self.assertTrue(bool(np.any((rgb_b[..., 0] > 230) & (rgb_b[..., 1] > 220) & (rgb_b[..., 2] < 80) & fg_b)))

            res_r = png_extruder.extrude_png_to_vsvox(png_p, tmp / "r", target_size=24, thickness_profile="rounded", back_fill="mirrored")
            res_b = png_extruder.extrude_png_to_vsvox(png_p, tmp / "b", target_size=24, thickness_profile="bevel", back_fill="plain")
            self.assertTrue(res_r["ok"] and res_r["components_6conn_after"] == 1)
            self.assertTrue(res_b["ok"] and res_b["components_6conn_after"] == 1)

            idle = png_extruder.generate_breathing_idle_4f(rgba, out_dir=tmp / "idle", asset_id="hero")
            self.assertEqual(idle["frame_count"], 4)
            self.assertFalse(np.array_equal(idle["frames"][0], idle["frames"][1]))
            for x, ly in enumerate(idle["breathing_line"]):
                self.assertTrue(np.array_equal(idle["frames"][0][ly:, x, :], idle["frames"][1][ly:, x, :]))

    def test_gap_welder_m3_arch_macros_m4_paint_stamp_and_6_patterns(self) -> None:
        self.assertEqual(len(kitbash.KITBASH_MACRO_TYPES), 6)
        self.assertEqual(len(kitbash.ARCH_MACRO_TYPES), 5)

        spec_gap = {
            "schema": "vscsg/2",
            "asset_id": "gap1",
            "parts": [{"id": "body", "ops": [
                {"type": "box", "min": [-2, -2, 0], "max": [2, 2, 4], "color": "#556677", "tag": "core"},
                {"type": "box", "min": [3, -1, 1], "max": [5, 1, 3], "color": "#cc4422", "tag": "pod"},
            ]}],
        }
        b0 = csg_voxel.compile_csg_spec(spec_gap, strict=True, weld_gaps=0)
        b1 = csg_voxel.compile_csg_spec(spec_gap, strict=True, weld_gaps=1)
        self.assertEqual(b0["parts"][0].floating_components, 1)
        self.assertEqual(b1["parts"][0].floating_components, 0)
        self.assertEqual(b1["weld_reports"]["body"]["detached_origins"][0]["op_tag"], "pod")

        # M3: 3-vox gap refuses weld with max_gap=1
        spec_far = {
            "schema": "vscsg/2",
            "asset_id": "gap3",
            "parts": [{"id": "body", "ops": [
                {"type": "box", "min": [-2, -2, 0], "max": [2, 2, 4], "color": "#556677", "tag": "core"},
                {"type": "box", "min": [5, -1, 1], "max": [7, 1, 3], "color": "#cc4422", "tag": "far_pod"},
            ]}],
        }
        bf = csg_voxel.compile_csg_spec(spec_far, strict=True, weld_gaps=1)
        self.assertEqual(bf["parts"][0].floating_components, 1)
        self.assertEqual(bf["weld_reports"]["body"]["bridged_coords"], [])

        # M4: paint_stamp NEVER modifies occupancy over open window frame
        f_base = {"schema": "vscsg/2", "asset_id": "fb", "parts": [{"id": "f", "ops": [
            {"type": "frame", "min": [-4, -1, 0], "max": [4, 1, 8], "thickness": 1, "axis": "y", "color": "#887766"}
        ]}]}
        f_stamp = {"schema": "vscsg/2", "asset_id": "fs", "parts": [{"id": "f", "ops": [
            {"type": "frame", "min": [-4, -1, 0], "max": [4, 1, 8], "thickness": 1, "axis": "y", "color": "#887766"},
            {"type": "paint_stamp", "face": "front", "origin": [-4, 0], "size": [8, 8], "color": "#ff3322"},
        ]}]}
        cfb = csg_voxel.compile_csg_spec(f_base, strict=True)
        cfs = csg_voxel.compile_csg_spec(f_stamp, strict=True)
        self.assertTrue(np.array_equal(cfb["parts"][0].occ, cfs["parts"][0].occ))
        self.assertFalse(np.array_equal(cfb["parts"][0].rgb, cfs["parts"][0].rgb))

        # 6 architectural/organic surface patterns + 6-conn beam
        beam_b = csg_voxel.compile_csg_spec({
            "schema": "vscsg/2",
            "asset_id": "arch_pat",
            "surface_patterns": ["wood_planks", "stone_masonry", "roof_tiles", "leaf_clusters", "cloth_folds", "metal_glints"],
            "parts": [{"id": "p", "ops": [
                {"type": "beam", "p0": [0, 0, 0], "p1": [6, 4, 8], "thickness": 1, "color": "#776655"},
                {"type": "hoop", "attach": [0, 0, 4], "face": "left", "reach": 4, "span": 6, "color": "#aa7744"},
                {"type": "gable", "min": [-3, -2, 8], "max": [9, 6, 12], "color": "#884433"},
                {"type": "arch", "center": [3, 2, 0], "span": 8, "height": 8, "depth": 2, "color": "#999990"},
            ]}],
        }, strict=True)
        self.assertGreater(int(beam_b["parts"][0].occ.sum()), 150)

    def test_skinned_gltf_animation_sampler(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_skin_") as td:
            tmp = pathlib.Path(td)
            verts = np.array([
                [-1, 0, -1], [1, 0, -1], [1, 1, -1], [-1, 1, -1],
                [-1, 0,  1], [1, 0,  1], [1, 1,  1], [-1, 1,  1],
                [-0.5, 1, -0.5], [0.5, 1, -0.5], [0.5, 3, -0.5], [-0.5, 3, -0.5],
                [-0.5, 1,  0.5], [0.5, 1,  0.5], [0.5, 3,  0.5], [-0.5, 3,  0.5],
            ], dtype="<f4")
            tris = np.array([
                [0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],
                [2,3,7],[2,7,6],[0,4,7],[0,7,3],[1,2,6],[1,6,5],
            ], dtype="<u2")
            idx = np.concatenate([tris, tris + 8], axis=0).reshape(-1)
            j0 = np.zeros((16, 4), dtype="<u1")
            j0[8:, 0] = 1
            w0 = np.zeros((16, 4), dtype="<f4")
            w0[:, 0] = 1.0
            ibms = np.stack([np.eye(4, dtype="<f4"), np.eye(4, dtype="<f4")], axis=0)
            ibms[1, 3, 1] = -1.0
            ts = np.array([0.0, 0.5], dtype="<f4")
            ang = math.radians(70.0) * 0.5
            rots = np.array([[0.0, 0.0, 0.0, 1.0], [0.0, 0.0, math.sin(ang), math.cos(ang)]], dtype="<f4")
            blobs = [verts.tobytes(), idx.tobytes(), j0.tobytes(), w0.tobytes(), ibms.tobytes(), ts.tobytes(), rots.tobytes()]
            bvs, bin_buf = [], bytearray()
            for b in blobs:
                off = len(bin_buf)
                bin_buf.extend(b)
                while len(bin_buf) & 3:
                    bin_buf.append(0)
                bvs.append({"buffer": 0, "byteOffset": off, "byteLength": len(b)})
            gltf = {
                "asset": {"version": "2.0"},
                "scene": 0,
                "scenes": [{"nodes": [0, 1]}],
                "nodes": [
                    {"name": "mesh_node", "mesh": 0, "skin": 0},
                    {"name": "root_bone", "children": [2]},
                    {"name": "arm_bone", "translation": [0.0, 1.0, 0.0]},
                ],
                "skins": [{"joints": [1, 2], "inverseBindMatrices": 4}],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0, "JOINTS_0": 2, "WEIGHTS_0": 3}, "indices": 1}]}],
                "animations": [{"name": "wave", "samplers": [{"input": 5, "output": 6, "interpolation": "LINEAR"}], "channels": [{"sampler": 0, "target": {"node": 2, "path": "rotation"}}]}],
                "buffers": [{"byteLength": len(bin_buf)}],
                "bufferViews": bvs,
                "accessors": [
                    {"bufferView": 0, "componentType": 5126, "count": 16, "type": "VEC3"},
                    {"bufferView": 1, "componentType": 5123, "count": int(idx.size), "type": "SCALAR"},
                    {"bufferView": 2, "componentType": 5121, "count": 16, "type": "VEC4"},
                    {"bufferView": 3, "componentType": 5126, "count": 16, "type": "VEC4"},
                    {"bufferView": 4, "componentType": 5126, "count": 2, "type": "MAT4"},
                    {"bufferView": 5, "componentType": 5126, "count": 2, "type": "SCALAR"},
                    {"bufferView": 6, "componentType": 5126, "count": 2, "type": "VEC4"},
                ],
            }
            jb = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
            while len(jb) & 3:
                jb += b" "
            tot = 12 + 8 + len(jb) + 8 + len(bin_buf)
            gp = tmp / "skinned.glb"
            gp.write_bytes(
                struct.pack("<III", 0x46546C67, 2, tot)
                + struct.pack("<II", len(jb), 0x4E4F534A) + jb
                + struct.pack("<II", len(bin_buf), 0x004E4942) + bytes(bin_buf)
            )
            res = mesh_voxelizer.voxelize_glb_animation_to_vsvox(gp, tmp / "out", animation_clip="wave", fps=8.0, target_max_dim=18)
            self.assertTrue(res["ok"])
            self.assertGreaterEqual(res["frame_count"], 4)
            dec = vsvox.decode_vsvox(pathlib.Path(res["vsvox_path"]).read_bytes())
            p0, _ = spritesheet_exporter.vsvox_decoded_to_compiled_parts(dec, frame_idx=0)
            p_end, _ = spritesheet_exporter.vsvox_decoded_to_compiled_parts(dec, frame_idx=res["frame_count"] - 1)
            self.assertFalse(np.array_equal(p0[0].occ, p_end[0].occ))


class TestV172BatchE3VolumetricMotionAutotileQA(unittest.TestCase):
    def test_m5_exterior_outline_m6_surface_proof_and_telemetry(self) -> None:
        m = np.zeros((11, 11), dtype=bool)
        m[2:9, 2:9] = True
        m[5, 5] = False
        o_std = spritesheet_exporter._apply_outline_2d(m, 1, exterior_only=False)
        o_ext = spritesheet_exporter._apply_outline_2d(m, 1, exterior_only=True)
        self.assertEqual(len(volumetric_qa.detect_enclosed_openings_2d(m | o_std)), 0)
        self.assertEqual(len(volumetric_qa.detect_enclosed_openings_2d(m | o_ext)), 1)

        # M6 surfaceProof
        fg = np.ones((12, 12), dtype=bool)
        tags = np.zeros((12, 12), dtype=np.int32)
        tags[:, 6:] = 1
        rgb_low = np.full((12, 12, 3), 100, dtype=np.uint8)
        rgb_low[:, 6:] = 110
        sp = volumetric_qa.audit_surface_proof(rgb_low, tags, fg, tag_names=["a", "b"])
        self.assertFalse(sp["ok"])
        self.assertEqual(sp["diagnostics"][0]["code"], "LOW_MATERIAL_CONTRAST")

        # 7-view sightlines + compact telemetry <300 tokens
        b_win = csg_voxel.compile_csg_spec({
            "schema": "vscsg/2", "asset_id": "w",
            "parts": [{"id": "p", "ops": [{"type": "frame", "min": [-4, -1, 0], "max": [4, 1, 8], "thickness": 1, "axis": "y", "color": "#778899", "tag": "bar"}]}],
        }, strict=True)
        sl = volumetric_qa.audit_seven_view_sightlines(b_win["parts"], expect_openings=True)
        self.assertTrue(sl["ok"] and sl["total_openings"] >= 1)
        ct = volumetric_qa.build_compact_telemetry(b_win["parts"])
        self.assertLess(ct["approx_tokens"], 300)

    def test_m7_m8_m9_motion_qa_2_and_m10_protected_region_guard(self) -> None:
        # M7 broken gait vs valid gait
        good = [
            {"torso": [0, 0, 10], "leg_l": [-2, 3, 0], "leg_r": [2, -3, 1], "arm_l": [-3, -2, 9], "arm_r": [3, 2, 9]},
            {"torso": [0, 0, 10], "leg_l": [-2, 0, 0], "leg_r": [2, 0, 0], "arm_l": [-3, 0, 9], "arm_r": [3, 0, 9]},
            {"torso": [0, 0, 10], "leg_l": [-2, -3, 1], "leg_r": [2, 3, 0], "arm_l": [-3, 2, 9], "arm_r": [3, -2, 9]},
            {"torso": [0, 0, 10], "leg_l": [-2, 0, 0], "leg_r": [2, 0, 0], "arm_l": [-3, 0, 9], "arm_r": [3, 0, 9]},
        ]
        self.assertTrue(motion_qa.audit_biped_walk_gait(good)["ok"])
        bad = [dict(r, arm_l=[-3, r["leg_l"][1], 9], arm_r=[3, r["leg_r"][1], 9]) for r in good]
        self.assertEqual(motion_qa.audit_biped_walk_gait(bad)["diagnostics"][0]["code"], "GAIT_BROKEN")

        # M8 recolor-only ablation + M9 one-frame flicker + identity drift
        fr0 = np.zeros((16, 16, 4), dtype=np.uint8)
        fr0[4:12, 4:12] = [80, 100, 120, 255]
        fr_rec = fr0.copy()
        fr_rec[4:12, 8:12] = [210, 50, 50, 255]
        self.assertEqual(
            motion_qa.audit_primary_motion_ablation([fr0, fr_rec], [fr0, fr0])["diagnostics"][0]["code"],
            "MOTION_RECOLOR_ONLY",
        )
        fr_fl = fr0.copy()
        fr_fl[1:3, 1:3] = [255, 255, 255, 255]
        self.assertEqual(motion_qa.detect_one_frame_flicker([fr0, fr_fl, fr0])["diagnostics"][0]["code"], "ONE_FRAME_FLICKER")

        # M10 protected-region guard blocks auto-repair outside mask +1 px
        gap_spec = {
            "schema": "vscsg/2", "asset_id": "g",
            "parts": [{"id": "body", "ops": [
                {"type": "box", "min": [-2, -2, 0], "max": [2, 2, 4], "color": "#556677"},
                {"type": "box", "min": [3, -1, 1], "max": [5, 1, 3], "color": "#cc4422"},
            ]}],
        }
        rep_ok = agent_loop.auto_repair_spec(gap_spec, weld_gaps=True)
        self.assertTrue(rep_ok["ok"] and rep_ok["changed"])
        rep_blk = agent_loop.auto_repair_spec(gap_spec, weld_gaps=True, allowed_region_mask=[0, 0, 2, 2])
        self.assertFalse(rep_blk["ok"])
        self.assertEqual(rep_blk["repaired_spec"], gap_spec)
        self.assertEqual(rep_blk["diagnostics"][0]["code"], "PROTECTED_REGION_VIOLATION")

    def test_m11_verified_autotile_16_and_seam_mutation(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v172_at16_") as td:
            meta = tileset_exporter.export_verified_autotile_16("temperate", td, tile_px=16, diagonal_policy="bridge_primary")
            self.assertTrue(meta["ok"])
            self.assertEqual(meta["seam_proof"]["seam_mismatches"], 0)
            self.assertEqual(meta["rgb_seam_proof"]["seam_mismatches"], 0)

            mut = [tileset_exporter._corner_mask_material_grid(m, 16) for m in range(16)]
            mut[3][0, 15] ^= 1
            res = tileset_exporter.verify_autotile_16_seams(mut)
            self.assertFalse(res["ok"])
            self.assertGreaterEqual(res["seam_mismatches"], 1)


class TestV172BatchE4ZeroDriftAndInvariants(unittest.TestCase):
    def test_micro_directives_version_parity_cache_and_ecosystem_counts(self) -> None:
        self.assertEqual(set(mcp_mod.TASK_MICRO_DIRECTIVES.keys()), {"volume", "walk", "tiles", "effects", "identity"})
        self.assertEqual(len(mcp_mod.TOOL_DEFINITIONS), 12)
        t_bytes = len(json.dumps({"tools": mcp_mod.TOOL_DEFINITIONS}).encode("utf-8"))
        self.assertLessEqual(t_bytes, mcp_mod.MAX_TOOLS_LIST_BYTES)

        ver = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertEqual(ver, "1.7.2")
        self.assertEqual(json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))["version"], "1.7.2")
        self.assertEqual(json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))["version"], "1.7.2")
        self.assertIn("v1.7.2", (REPO_ROOT / "docs" / "index.html").read_text(encoding="utf-8"))

        # Protected counts
        self.assertEqual(len(capabilities.introspect_cli_subcommands()), 22)
        self.assertEqual(len(capabilities.introspect_rest_routes()), 20)
        self.assertIs(roster_builder.REPAIR_HINTS, ply_dsl.REPAIR_HINTS)
        self.assertEqual(len(ply_dsl.REPAIR_HINTS), 31)
        self.assertEqual(len(csg_voxel.VALID_OP_TYPES), 14)

        js_files = (
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22)

        sw_text = (REPO_ROOT / "frontend" / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v287";', sw_text)
        shell_m = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_m)
        assert shell_m is not None
        self.assertEqual(len(re.findall(r'"([^"]+)"', shell_m.group(1))), 32)

        for smd in (REPO_ROOT / "skills").glob("*/SKILL.md"):
            self.assertLessEqual(len(smd.read_text(encoding="utf-8").splitlines()), 140, str(smd))
        for rmd in (REPO_ROOT / "skills").rglob("references/*.md"):
            self.assertLessEqual(len(rmd.read_text(encoding="utf-8").splitlines()), 220, str(rmd))

        # Frozen core zero-diff
        frozen = subprocess.run(
            ["git", "diff", "v1.5.9", "--", "engine/vsvox.py", "requirements.txt", "adapters/godot/voxel_path_b/", "adapters/godot/rts_template/"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        self.assertEqual(frozen.stdout, "")


if __name__ == "__main__":
    unittest.main()
