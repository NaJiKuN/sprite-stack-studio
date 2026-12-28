"""Stage S3 (`v1.5.3-s3`) Tests: Spritesheet/Path-A Exporters, Per-Slice Tight Rect,
BODY_PLANS, Oklab Surface Patterning, Loop-Seam Audit, and SDK Trio Isolation.

Pure Python `unittest` + NumPy + Pillow (zero `pytest`/`httpx`).
"""

from __future__ import annotations

import copy
import json
import re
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

from engine.csg_voxel import (
    BODY_PLANS,
    apply_procedural_surface_pattern,
    build_csg_from_body_plan,
    compile_csg_spec,
    compiled_csg_to_vsvox_bytes,
    csg_validate,
)
from engine.exporter import export_asset_bundle, pack_slice_atlas
from engine.inverse_ref import compute_cast_shadow_mask_dda
from engine.palette import BUILTIN_PALETTES, oklab_to_rgb_u8, rgb_u8_to_oklab
from engine.spritesheet_exporter import (
    audit_clip_loop_seam,
    export_vsvox_spritesheet,
    export_vsvox_to_path_a,
    vsvox_decoded_to_compiled_parts,
)
from engine.types import BakedPart, ViewBundle
from engine.vsvox import decode_vsvox

ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"


class TestSpritesheetAndPathAV153(unittest.TestCase):
    def test_01_oklab_roundtrip_and_ground_shadow_origin_bias(self) -> None:
        rng = np.random.default_rng(7)
        rgb = rng.integers(0, 256, size=(256, 3), dtype=np.uint8)
        lab = rgb_u8_to_oklab(rgb)
        rgb_back = oklab_to_rgb_u8(lab)
        self.assertEqual(rgb_back.dtype, np.uint8)
        self.assertEqual(rgb_back.shape, rgb.shape)
        self.assertLessEqual(int(np.max(np.abs(rgb_back.astype(np.int32) - rgb.astype(np.int32)))), 1)
        self.assertEqual(oklab_to_rgb_u8(np.zeros((0, 3), dtype=np.float32)).shape, (0, 3))
        self.assertEqual(oklab_to_rgb_u8(lab[0]).shape, (3,))

        # origin_bias=0.0 catches immediate base contact shadows on z=0.0 ground plane
        spec = build_csg_from_body_plan("tracked_hull")
        parts = compile_csg_spec(spec, strict=True)["parts"]
        sun_dir = np.array([0.42, 0.48, 0.77], dtype=np.float64)
        # Point right under/beside the front-right tread at z=0.0
        pts = np.array([[0.0, 0.0, 0.0], [5.0, 5.0, 0.0]], dtype=np.float64)
        pids = np.full(2, -1, dtype=np.int32)
        occ_0, _ = compute_cast_shadow_mask_dda(parts, pts, pids, sun_dir, canonical_dz=1.0, origin_bias=0.0)
        occ_def, _ = compute_cast_shadow_mask_dda(parts, pts, pids, sun_dir, canonical_dz=1.0)
        self.assertTrue(bool(occ_0.all()))
        self.assertTrue(bool(occ_def.all()))

    def test_02_body_plans_and_procedural_surface_pattern(self) -> None:
        expected_plans = ("biped_trooper", "quadruped_mech", "tracked_hull", "vtol_craft", "turret_bunker")
        self.assertEqual(set(BODY_PLANS.keys()), set(expected_plans))

        for pname in expected_plans:
            spec = build_csg_from_body_plan(pname)
            val = csg_validate(spec)
            self.assertTrue(val["ok"], f"{pname} failed csg_validate: {val['errors']}")
            bundle = compile_csg_spec(spec, drop_floating=False, strict=True)
            self.assertGreater(len(bundle["parts"]), 0)
            for cp in bundle["parts"]:
                self.assertGreater(int(cp.occ.sum()), 20, f"{pname}/{cp.part_id} compiled empty")
                self.assertEqual(cp.floating_components, 0, f"{pname}/{cp.part_id} has floating dust")
            raw = compiled_csg_to_vsvox_bytes(bundle, precompute_df="on")
            dec = decode_vsvox(raw)
            self.assertEqual(len(dec["parts"]), len(bundle["parts"]))

        # Overrides + surface_patterns + determinism + |ΔL| <= 0.07 + geometry/masks preserved
        pal_colors = BUILTIN_PALETTES["steel_command"]["colors"]
        spec_ov = build_csg_from_body_plan(
            "tracked_hull",
            overrides={
                "asset_id": "custom_tank",
                "scale": 1.1,
                "palette": "steel_command",
                "surface_patterns": True,
                "surface_pattern_seed": 19,
            },
        )
        self.assertEqual(spec_ov["asset_id"], "custom_tank")
        self.assertTrue(csg_validate(spec_ov)["ok"])
        bundle_pat = compile_csg_spec(spec_ov, strict=True)
        self.assertGreater(len(bundle_pat["parts"]), 1)

        # Direct determinism & strict |ΔL| <= 0.07 check on un-paletted and paletted parts
        raw_hull = compile_csg_spec(build_csg_from_body_plan("tracked_hull"), strict=True)["parts"][0]
        p_a = copy.deepcopy(raw_hull)
        p_b = copy.deepcopy(raw_hull)
        p_c = copy.deepcopy(raw_hull)

        apply_procedural_surface_pattern(p_a, max_delta_l=0.07, seed=42)
        apply_procedural_surface_pattern(p_b, max_delta_l=0.07, seed=42)
        apply_procedural_surface_pattern(p_c, max_delta_l=0.07, seed=99)

        self.assertTrue(np.array_equal(p_a.rgb, p_b.rgb))
        self.assertFalse(np.array_equal(p_a.rgb, p_c.rgb))
        self.assertTrue(np.array_equal(p_a.occ, raw_hull.occ))
        self.assertTrue(np.array_equal(p_a.emissive_mask, raw_hull.emissive_mask))
        self.assertTrue(np.array_equal(p_a.team_mask, raw_hull.team_mask))

        # Emissive and team voxels untouched
        special = raw_hull.occ & ((raw_hull.emissive_mask > 0.15) | (raw_hull.team_mask > 0.15))
        self.assertTrue(special.any())
        self.assertTrue(np.array_equal(p_a.rgb[special], raw_hull.rgb[special]))

        # |ΔL| <= 0.07 on all occupied voxels
        lab_orig = rgb_u8_to_oklab(raw_hull.rgb[raw_hull.occ])
        lab_new = rgb_u8_to_oklab(p_a.rgb[raw_hull.occ])
        max_dl = float(np.max(np.abs(lab_new[:, 0] - lab_orig[:, 0])))
        self.assertLessEqual(max_dl, 0.07 + 1e-6)

        # Palette-locked surface pattern stays inside palette_colors
        pal_hull = compile_csg_spec(
            build_csg_from_body_plan("tracked_hull", {"palette": "steel_command"}),
            strict=True,
        )["parts"][0]
        pal_orig = copy.deepcopy(pal_hull)
        apply_procedural_surface_pattern(pal_hull, palette_colors=pal_colors, max_delta_l=0.07, seed=7)
        pal_set = {
            (int(h[1:3], 16), int(h[3:5], 16), int(h[5:7], 16))
            for h in pal_colors
        }
        non_spec = pal_hull.occ & (pal_hull.emissive_mask <= 0.15) & (pal_hull.team_mask <= 0.15)
        uniq_out = {tuple(int(c) for c in row) for row in np.unique(pal_hull.rgb[non_spec], axis=0)}
        self.assertTrue(uniq_out.issubset(pal_set))
        dl_pal = np.abs(rgb_u8_to_oklab(pal_hull.rgb[pal_hull.occ])[:, 0] - rgb_u8_to_oklab(pal_orig.rgb[pal_hull.occ])[:, 0])
        self.assertLessEqual(float(np.max(dl_pal)), 0.07 + 1e-6)

    def test_03_tight_rects_and_exporter_edge_cases(self) -> None:
        slices = np.zeros((3, 8, 10, 4), dtype=np.uint8)
        slices[0, 2:5, 3:8, :] = (200, 120, 40, 255)  # ox=3, oy=2, tw=5, th=3
        # slice 1 intentionally empty -> [0, 0, 0, 0]
        slices[2, 0:2, 1:3, :] = (80, 90, 100, 255)   # ox=1, oy=0, tw=2, th=2

        _img, info = pack_slice_atlas(slices, layout="horizontal", cell_padding=1, export_scale=1.0)
        self.assertEqual(info["tight_rects"], [[3, 2, 5, 3], [0, 0, 0, 0], [1, 0, 2, 2]])

        norm_sl = np.zeros((3, 8, 10, 4), dtype=np.uint8)
        norm_sl[:, 1:7, 1:9, :] = (128, 128, 255, 255)  # larger bbox than color!
        empty_sl = np.zeros((3, 8, 10, 4), dtype=np.uint8)
        bp = BakedPart(
            id="hull",
            name="hull",
            motion_type="static",
            color=slices,
            normal=norm_sl,
            emissive=empty_sl,
            team_mask=empty_sl,
            ao=np.ones((3, 8, 10), dtype=np.float32),
            tight_box_xy=(0, 0, 10, 8),
            z_start=0,
            z_end=3,
            pivot_xy=(5.0, 4.0),
            attach_offset_xy=(0.0, 0.0),
            z_offset=0,
        )
        vb = ViewBundle(
            views=[np.zeros((8, 10, 4), dtype=np.uint8)] * 4,
            W=10, D=8, H=3, orig_W=10, orig_D=8, orig_H=3,
            scale_used=1.0, had_bg=False, raw_bboxes=[(0, 0, 10, 8)] * 4,
        )
        preset = {"slice_count": 3, "atlas_layout": "horizontal", "cell_padding": 1}

        with tempfile.TemporaryDirectory() as td:
            # 1) write_stack=False (export_format="vsvox") -> no KeyError, no tight_rects
            m_vsvox = export_asset_bundle(
                [bp], vb, preset, Path(td) / "vsvox_only", "t_vsvox",
                include_runtime=False, include_godot_adapter=False, export_format="vsvox",
            )
            self.assertNotIn("tight_rects", m_vsvox["parts"][0]["atlas"])

            # 2) maps_cfg["color"] = False -> normal tight_rects must NOT leak into atlas!
            m_nocol = export_asset_bundle(
                [bp], vb, preset, Path(td) / "no_color", "t_nocolor",
                include_maps={"color": False, "normal": True, "emissive": False, "team_mask": False},
                include_runtime=False, include_godot_adapter=False, export_format="stack",
            )
            self.assertNotIn("tight_rects", m_nocol["parts"][0]["atlas"])

            # 3) maps_cfg["color"] = True -> color tight_rects present and exact
            m_col = export_asset_bundle(
                [bp], vb, preset, Path(td) / "with_color", "t_col",
                include_runtime=False, include_godot_adapter=False, export_format="stack",
            )
            self.assertEqual(m_col["parts"][0]["atlas"]["tight_rects"], [[3, 2, 5, 3], [0, 0, 0, 0], [1, 0, 2, 2]])

    def test_04_vsvox_decoded_to_compiled_parts_mixed_frames_and_stan(self) -> None:
        for asset_name in ("grizzly_v2.vsvox", "trooper.vsvox", "mech_walker.vsvox"):
            dec = decode_vsvox((ASSETS_DIR / asset_name).read_bytes())
            parts0, norms0 = vsvox_decoded_to_compiled_parts(dec, frame_idx=0)
            self.assertEqual(len(parts0), len(dec["parts"]))
            self.assertEqual(len(norms0), len(dec["parts"]))
            for cp, nw in zip(parts0, norms0):
                self.assertEqual(nw.shape, cp.occ.shape + (3,))
                if cp.occ.any():
                    lens = np.linalg.norm(nw[cp.occ], axis=-1)
                    self.assertTrue(bool(np.allclose(lens, 1.0, atol=1e-3)))

        # Verify mech_walker mixed frames (frame_idx=0..5) + attach_deltas vertical shift
        mech_dec = decode_vsvox((ASSETS_DIR / "mech_walker.vsvox").read_bytes())
        z_positions: list[float] = []
        for fi in range(6):
            mparts, _ = vsvox_decoded_to_compiled_parts(mech_dec, frame_idx=fi)
            z_positions.append(float(mparts[2].world_pos_vs[2]))  # mech-gun-0 grandchild
        self.assertGreater(max(z_positions) - min(z_positions), 0.1, "attach_deltas must move child/grandchild Z")

    def test_05_spritesheet_export_maps_tres_and_loop_seam_audit(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            # 1) trooper with all maps + relative .tres
            t_dir = td_path / "trooper_rel"
            t_meta = export_vsvox_spritesheet(
                ASSETS_DIR / "trooper.vsvox",
                t_dir,
                dirs=8,
                shadow="projected",
                outline=1,
                maps=("normal", "emissive", "depth"),
            )
            for key in ("diffuse", "normal", "emissive", "depth"):
                self.assertIn(key, t_meta["maps"])
                self.assertTrue((t_dir / t_meta["maps"][key]).is_file())

            # Verify CanvasTexture & exact load_steps in .tres
            tres_txt = (t_dir / t_meta["frames_tres"]).read_text(encoding="utf-8")
            m_ls = re.search(r"load_steps=(\d+)", tres_txt)
            self.assertIsNotNone(m_ls)
            n_ext = len(re.findall(r"^\[ext_resource ", tres_txt, flags=re.MULTILINE))
            n_sub = len(re.findall(r"^\[sub_resource ", tres_txt, flags=re.MULTILINE))
            self.assertEqual(int(m_ls.group(1)), 1 + n_ext + n_sub)
            self.assertIn('[sub_resource type="CanvasTexture" id="CanvasTexture_sheet"]', tres_txt)
            self.assertIn('diffuse_texture = ExtResource("1_diffuse")', tres_txt)
            self.assertIn('normal_texture = ExtResource("2_normal")', tres_txt)
            self.assertIn("texture_filter = 1", tres_txt)
            self.assertIn('atlas = SubResource("CanvasTexture_sheet")', tres_txt)
            self.assertIn('"name": &"walk_d00"', tres_txt)
            self.assertIn('path="trooper_sheet.png"', tres_txt)

            # Verify normal map uses +cb["up"] and ST-AN smooth normals (> 10 distinct colors, top helmet G > 150)
            norm_img = np.asarray(Image.open(t_dir / t_meta["maps"]["normal"]).convert("RGBA"))
            fg_n = norm_img[..., 3] > 0
            self.assertTrue(fg_n.any())
            cell_n = norm_img[: t_meta["cell_size"][1], : t_meta["cell_size"][0]]
            cy_n, _ = np.nonzero(cell_n[..., 3] > 0)
            top_y = int(cy_n.min())
            top_strip = cell_n[top_y : top_y + 2]
            self.assertGreater(float(top_strip[top_strip[..., 3] > 0, 1].mean()), 150.0)
            self.assertGreater(len(np.unique(cell_n[cell_n[..., 3] > 0, :3], axis=0)), 10)

            # Verify loop_seam_audit on trooper looping clips
            self.assertIn("walk", t_meta["loop_seam_audit"])
            self.assertTrue(t_meta["loop_seam_audit"]["walk"]["seam_ok"])
            self.assertNotIn("die", t_meta["loop_seam_audit"])  # loop=False excluded

            # 2) godot_res_dir option + mech_walker + grizzly_v2
            m_dir = td_path / "mech_res"
            m_meta = export_vsvox_spritesheet(
                ASSETS_DIR / "mech_walker.vsvox",
                m_dir,
                dirs=4,
                maps=("normal",),
                godot_res_dir="assets/mech_walker",
            )
            m_tres = (m_dir / m_meta["frames_tres"]).read_text(encoding="utf-8")
            self.assertIn('path="res://assets/mech_walker/mech_walker_sheet.png"', m_tres)
            self.assertIn('path="res://assets/mech_walker/mech_walker_normal.png"', m_tres)
            self.assertTrue(m_meta["loop_seam_audit"]["walk"]["seam_ok"])

            g_dir = td_path / "grizzly_sheet"
            g_meta = export_vsvox_spritesheet(ASSETS_DIR / "grizzly_v2.vsvox", g_dir, dirs=4)
            self.assertTrue((g_dir / g_meta["sheet_file"]).is_file())
            g_tres = (g_dir / g_meta["frames_tres"]).read_text(encoding="utf-8")
            self.assertNotIn("CanvasTexture", g_tres)
            self.assertIn('atlas = ExtResource("1_diffuse")', g_tres)

        # Synthetic seam audit check: smooth loop vs broken jump
        smooth = []
        for x0 in (10, 11, 12, 11):
            fr = np.zeros((32, 32, 4), dtype=np.uint8)
            fr[10:20, x0 : x0 + 6, :] = (200, 200, 200, 255)
            smooth.append(fr)
        ok_rep = audit_clip_loop_seam(smooth)
        self.assertTrue(ok_rep["seam_ok"])

        broken = list(smooth[:3])
        fr_jump = np.zeros((32, 32, 4), dtype=np.uint8)
        fr_jump[10:20, 22:28, :] = (200, 200, 200, 255)
        broken.append(fr_jump)
        bad_rep = audit_clip_loop_seam(broken)
        self.assertFalse(bad_rep["seam_ok"])
        self.assertGreater(bad_rep["com_delta_px"], 10.0)

    def test_06_export_path_a_and_cli_install_sdk(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            mech_1x = td_path / "mech_1x"
            meta1 = export_vsvox_to_path_a(ASSETS_DIR / "mech_walker.vsvox", mech_1x, export_scale=1.0)
            self.assertEqual([p["id"] for p in meta1["parts"]], ["mech-legs", "mech-torso", "mech-gun-0"])
            p_legs, p_torso, p_gun = meta1["parts"]
            self.assertEqual(p_legs["z_base_local"], 1.0)
            self.assertEqual(p_legs["pivot_z_local"], 1.0)
            self.assertEqual(p_legs["z_offset"], -1)
            self.assertEqual(p_torso["z_offset"], 12)
            self.assertEqual(p_gun["z_base_local"], 2.0)
            self.assertEqual(p_gun["z_offset"], 16)
            self.assertIn("tight_rects", p_legs["atlas"])
            self.assertEqual(len(meta1["clips"]), 1)
            self.assertTrue(all("part_id" in ad for ad in meta1["attach_deltas"]))

            # Scale 2.0 scales horizontal (dx, dy) while keeping physical dz intact
            mech_2x = td_path / "mech_2x"
            meta2 = export_vsvox_to_path_a(ASSETS_DIR / "mech_walker.vsvox", mech_2x, export_scale=2.0)
            self.assertAlmostEqual(
                meta2["parts"][2]["attach_offset_xy"][0],
                meta1["parts"][2]["attach_offset_xy"][0] * 2.0,
                places=3,
            )
            if meta1["attach_deltas"]:
                self.assertAlmostEqual(
                    meta2["attach_deltas"][0]["delta_xyz"][2],
                    meta1["attach_deltas"][0]["delta_xyz"][2],
                    places=4,
                )

            # Grizzly Path A check
            griz_dir = td_path / "grizzly_pa"
            g_meta = export_vsvox_to_path_a(ASSETS_DIR / "grizzly_v2.vsvox", griz_dir, export_scale=1.0)
            self.assertEqual([p["id"] for p in g_meta["parts"]], ["grizzly-hull", "grizzly-turret", "grizzly-gun-0"])

            # CLI smoke: export-spritesheet, export-path-a, install-sdk
            cli_sheet = td_path / "cli_sheet"
            res_sh = subprocess.run(
                [
                    sys.executable, str(REPO_ROOT / "cli.py"), "export-spritesheet",
                    str(ASSETS_DIR / "trooper.vsvox"), "--dirs", "4", "--maps", "normal",
                    "--out", str(cli_sheet),
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res_sh.returncode, 0, res_sh.stderr)
            self.assertTrue((cli_sheet / "trooper_sheet.json").is_file())
            self.assertTrue((cli_sheet / "trooper_frames.tres").is_file())

            cli_pa = td_path / "cli_pa"
            res_pa = subprocess.run(
                [
                    sys.executable, str(REPO_ROOT / "cli.py"), "export-path-a",
                    str(ASSETS_DIR / "mech_walker.vsvox"), "--scale", "1.0", "--out", str(cli_pa),
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res_pa.returncode, 0, res_pa.stderr)
            self.assertTrue((cli_pa / "metadata.json").is_file())

            sdk_root = td_path / "sdk_proj" / "addons" / "voxel_path_b"
            res_sdk = subprocess.run(
                [
                    sys.executable, str(REPO_ROOT / "cli.py"), "install-sdk",
                    "--out", str(sdk_root), "--clean",
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res_sdk.returncode, 0, res_sdk.stderr)
            sibling_pa = sdk_root.parent / "sprite_stack_2d"
            self.assertTrue((sibling_pa / "SpriteStack2D.gd").is_file())
            self.assertTrue((sibling_pa / "SpriteStackBatch2D.gd").is_file())
            self.assertTrue((sibling_pa / "sprite_stack.gdshader").is_file())
            # Zero Path A files inside voxel_path_b/
            self.assertFalse((sdk_root / "path_a").exists())
            self.assertFalse((sdk_root / "SpriteStack2D.gd").exists())
            self.assertFalse((sdk_root / "SpriteStackBatch2D.gd").exists())
            self.assertFalse((sdk_root / "sprite_stack.gdshader").exists())


if __name__ == "__main__":
    unittest.main()
