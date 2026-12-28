"""Unit tests for Commit F4.1 (v1.5.4): vsply/1 compiler, 4-map dedup, JS z_remap_lut,
lossless export-path-a <-> slice_importer round-trip, LLM author-check, doc-route, & SKILL.md.
"""

from __future__ import annotations

import ast
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

STUDIO_ROOT = Path(__file__).resolve().parent.parent
if str(STUDIO_ROOT) not in sys.path:
    sys.path.insert(0, str(STUDIO_ROOT))

from engine import exporter as engine_exporter
from engine import inverse_ref as engine_inv
from engine import ply_dsl as engine_ply
from engine import roster_builder as engine_roster
from engine import slice_importer as engine_slices
from engine import spritesheet_exporter as engine_sheet
from engine import types as engine_types
from engine import vsvox as engine_vsvox


def _sample_ply_spec(*, include_thin_run: bool = False) -> dict:
    tower_layers: list[dict] = [
        {
            "op": "ascii_grid",
            "grid": [
                "####",
                "#..#",
                "#..#",
            ],
            "mirror_x": True,
            "mirror_xy": True,
            "extrude": 3,
            "taper": 1,
        },
        {
            "op": "extrude",
            "rect": [-2, -2, 2, 2],
            "height": 2,
            "color": "#7b8794",
            "material_id": 2,
        },
        {
            "op": "loft",
            "grid_a": ["##", "##"],
            "grid_b": ["#", "#"],
            "mirror_x": True,
            "mirror_xy": True,
            "z_height": 3,
        },
        {
            "op": "cut",
            "z_range": [1, 2],
            "rect": [-1, -1, 1, 1],
        },
        {
            "op": "engrave",
            "z_range": [2, 3],
            "rect": [-1, -1, 1, 1],
            "depth": 1,
            "color": "#38e8ff",
            "emissive": 1.0,
        },
        {
            "op": "chamfer",
            "steps": 1,
        },
    ]
    if include_thin_run:
        tower_layers.append(
            {
                "op": "ascii_grid",
                "grid": ["E"],
                "extrude": 2,
                "solid_interior": False,
            }
        )

    return {
        "schema": "vsply/1",
        "asset_id": "test_watchtower",
        "canonical_dz": 1.0,
        "default_elev_deg": 42.8,
        "solid_interior": True,
        "interior_color": "#374151",
        "legend": {
            ".": None,
            "#": {"color": "#6e7681", "material_id": 6},
            "T": {"color": "#3b82f6", "team": 1.0, "material_id": 1},
            "E": {"color": "#38e8ff", "emissive": 1.0, "material_id": 15},
        },
        "parts": [
            {
                "id": "base_hull",
                "parent_id": None,
                "attach_xyz": [0, 0, 0],
                "anchor_pins": {"roof_center": [0, 0, 6]},
                "layers": tower_layers,
            },
            {
                "id": "cap_turret",
                "parent_id": "base_hull",
                "attach_pin": "roof_center",
                "layers": [
                    {
                        "op": "ascii_grid",
                        "grid": ["TT", "TT"],
                        "mirror_x": True,
                        "mirror_xy": True,
                        "extrude": 2,
                    },
                    {
                        "op": "extrude",
                        "copy_prev": True,
                        "height": 2,
                    },
                ],
                "anchor_pins": {"muzzle_tip": [2, 0, 2]},
            },
        ],
        "sockets": [
            {
                "id": "muzzle_0",
                "parent_id": "cap_turret",
                "anchor_pin": "muzzle_tip",
                "kind": "muzzle",
                "yaw_deg": 0.0,
            }
        ],
    }


def _make_articulated_vsvox_bytes() -> bytes:
    """Create a 2-part, 2-frame .vsvox with duplicate slices, attach_deltas, socket_deltas, & nonzero z."""
    W, D, Z_hull = 8, 8, 6
    occ_f0 = np.zeros((Z_hull, D, W), dtype=bool)
    occ_f0[:, 1:7, 1:7] = True
    # Frame 1 identical shape with slight shift so frames differ
    occ_f1 = np.zeros((Z_hull, D, W), dtype=bool)
    occ_f1[:, 1:7, 1:7] = True
    occ_f1[0, 1, 1] = False

    def _mk_frame(occ_arr: np.ndarray, rgb_val: tuple[int, int, int]) -> engine_vsvox.VsvoxFrameData:
        z, d, w = occ_arr.shape
        rgb = np.zeros((z, d, w, 3), dtype=np.uint8)
        rgb[occ_arr] = rgb_val
        norms = np.zeros((z, d, w, 3), dtype=np.float32)
        norms[..., 2] = 1.0
        tm = np.zeros((z, d, w), dtype=np.float32)
        tm[occ_arr] = 0.5
        em = np.zeros((z, d, w), dtype=np.float32)
        mids = np.zeros((z, d, w), dtype=np.int16)
        return engine_vsvox.VsvoxFrameData(occ_arr, rgb, norms, tm, em, mids)

    hf0 = _mk_frame(occ_f0, (120, 130, 140))
    hf1 = _mk_frame(occ_f1, (120, 130, 140))
    hull = engine_vsvox.VsvoxPartData(
        part_id="base_hull",
        parent_idx=-1,
        occ=hf0.occ,
        albedo_ao_rgb=hf0.albedo_ao_rgb,
        normals=hf0.normals,
        team_mask=hf0.team_mask,
        emissive_mask=hf0.emissive_mask,
        material_ids=hf0.material_ids,
        pivot_xyz=(4.0, 4.0, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        z_min_phys=0.0,
        z_max_phys=float(Z_hull),
        extra_frames=[hf1],
    )

    occ_t = np.zeros((4, 6, 6), dtype=bool)
    occ_t[:, 1:5, 1:5] = True
    tf0 = _mk_frame(occ_t, (80, 110, 160))
    turret = engine_vsvox.VsvoxPartData(
        part_id="turret",
        parent_idx=0,
        occ=tf0.occ,
        albedo_ao_rgb=tf0.albedo_ao_rgb,
        normals=tf0.normals,
        team_mask=tf0.team_mask,
        emissive_mask=tf0.emissive_mask,
        material_ids=tf0.material_ids,
        pivot_xyz=(3.0, 3.0, 0.0),
        attach_xyz=(0.0, 0.0, float(Z_hull)),
        z_min_phys=float(Z_hull),
        z_max_phys=float(Z_hull + 4),
        extra_frames=[],
    )

    sockets = [
        {
            "id": "muzzle_main",
            "parent_id": "turret",
            "local_offset_px": [2.0, -1.0],
            "local_z_px": 2.5,
            "yaw_deg": 15.0,
            "kind": "muzzle",
        }
    ]
    attach_deltas = [
        {"part_idx": 1, "parent_frame_idx": 1, "delta_xyz": [1.0, -0.5, 0.5]},
    ]
    socket_deltas = [
        {"socket_idx": 0, "frame_idx": 1, "delta_offset_px": [0.5, -1.0], "delta_z_px": 0.25, "delta_yaw_deg": 5.0},
    ]
    clips = [{"id": "walk", "start": 0, "count": 2, "fps": 8.0, "loop": True, "shadow_stride": 1}]
    return engine_vsvox.encode_vsvox(
        [hull, turret],
        canonical_size=(W, D, Z_hull + 4),
        canonical_dz=1.0,
        default_elev_deg=42.8,
        sockets=sockets,
        clips=clips,
        attach_deltas=attach_deltas,
        socket_deltas=socket_deltas,
        precompute_df="on",
        has_true_underside=True,
    )


class TestPlyAndPathAPipelineV154(unittest.TestCase):
    def test_ply_dsl_no_eval_exec(self) -> None:
        src = (STUDIO_ROOT / "engine" / "ply_dsl.py").read_text(encoding="utf-8")
        tree = ast.parse(src)
        for node in ast.walk(tree):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
                self.assertNotIn(node.func.id, ("eval", "exec", "compile"))

    def test_ply_compile_solid_interior_and_ops(self) -> None:
        spec = _sample_ply_spec(include_thin_run=False)
        val = engine_ply.ply_validate(spec)
        self.assertTrue(val["ok"], f"Unexpected validation errors: {val}")
        self.assertIsInstance(val["errors"], list)
        self.assertIsInstance(val["diagnostics"], list)

        with tempfile.TemporaryDirectory() as td:
            built = engine_ply.build_vsvox_from_ply(spec, out_dir=td)
            self.assertTrue(built["ok"])
            self.assertTrue(Path(built["vsvox_path"]).is_file())
            dec = engine_vsvox.decode_vsvox(built["vsvox_bytes"])
            self.assertEqual(len(dec["parts"]), 2)
            # Solid interior filled the `#..#` ring in base_hull slice 0!
            p0 = dec["parts"][0]
            occ0 = np.asarray(p0["occ"], dtype=bool)
            self.assertTrue(occ0[0].all(), "Expected solid_interior=True to fill hollow ring on z=0")
            # Child part attached via anchor_pin 'roof_center' -> z=6
            p1 = dec["parts"][1]
            self.assertAlmostEqual(float(p1["attach_xyz"][2]), 6.0, places=3)
            # Socket resolved via anchor_pin 'muzzle_tip'
            self.assertEqual(len(dec["sockets"]), 1)
            self.assertAlmostEqual(float(dec["sockets"][0]["local_offset_px"][0]), 2.0, places=3)

            rep = engine_roster.validate_vsvox_file(built["vsvox_path"], role="building")
            self.assertTrue(rep["ok"], f"Asset validation failed: {rep}")

    def test_ply_solid_interior_preserves_cut_and_engrave_cavities(self) -> None:
        spec = {
            "schema": "vsply/1",
            "asset_id": "cavity_test",
            "solid_interior": True,
            "interior_color": "#374151",
            "parts": [
                {
                    "id": "block",
                    "parent_id": None,
                    "layers": [
                        {"op": "extrude", "rect": [-4, -4, 4, 4], "height": 4, "color": "#6e7681"},
                        {"op": "cut", "z_range": [1, 3], "rect": [-1, -1, 1, 1]},
                    ],
                }
            ],
        }
        bundle = engine_ply.compile_ply_spec(spec, strict=True)
        occ = np.asarray(bundle["parts"][0].occ, dtype=bool)
        self.assertEqual(occ.shape, (4, 8, 8))
        # Floor (z=0) and ceiling (z=3) remain solid 8x8 = 64 voxels
        self.assertEqual(int(occ[0].sum()), 64)
        self.assertEqual(int(occ[3].sum()), 64)
        # Enclosed cut cavity on z=1,2 stays carved (center 2x2 is False, 60 voxels filled)
        for z in (1, 2):
            self.assertEqual(int(occ[z].sum()), 60)
            self.assertFalse(occ[z, 3:5, 3:5].any())

        # Also verify hollow ascii_grid still gets filled on untouched slices while engrave stays carved
        spec_eng = {
            "schema": "vsply/1",
            "asset_id": "engrave_cavity_test",
            "solid_interior": True,
            "parts": [
                {
                    "id": "ring",
                    "parent_id": None,
                    "layers": [
                        {
                            "op": "ascii_grid",
                            "grid": ["######", "#....#", "#....#", "#....#", "#....#", "######"],
                            "extrude": 3,
                        },
                        {"op": "engrave", "z_range": [1, 2], "rect": [-1, -1, 1, 1], "depth": 1, "color": "#38e8ff"},
                    ],
                }
            ],
        }
        b_eng = engine_ply.compile_ply_spec(spec_eng, strict=True)
        occ_e = np.asarray(b_eng["parts"][0].occ, dtype=bool)
        self.assertEqual(int(occ_e[0].sum()), 36)
        self.assertEqual(int(occ_e[2].sum()), 36)
        self.assertEqual(int(occ_e[1].sum()), 32)
        self.assertFalse(occ_e[1, 2:4, 2:4].any())

    def test_ply_thin_run_and_error_diagnostics(self) -> None:
        spec_thin = _sample_ply_spec(include_thin_run=True)
        bundle = engine_ply.compile_ply_spec(spec_thin, strict=True)
        codes = {d["code"] for d in bundle["diagnostics"]}
        self.assertIn("THIN_RUN", codes)

        bad_spec = {"schema": "vsply/1", "parts": [{"id": "p0", "parent_id": None, "layers": [{"op": "ascii_grid", "grid": ["?"]}]}]}
        bad_val = engine_ply.ply_validate(bad_spec)
        self.assertFalse(bad_val["ok"])
        self.assertTrue(len(bad_val["errors"]) >= 1)
        self.assertTrue(any(d["code"] == "UNKNOWN_GLYPH" and d["part_id"] == "p0" and d["op_idx"] == 0 for d in bad_val["diagnostics"]))

    def test_4map_composite_dedup_slices(self) -> None:
        # 4 logical slices: 0 and 1 identical across ALL 4 maps; 2 same color/normal/emissive as 0
        # but DIFFERENT team_mask; 3 identical to 2. Expected unique_slice_count == 2, lut == [0, 0, 1, 1].
        H, W = 4, 4
        col = np.zeros((4, H, W, 4), dtype=np.uint8)
        col[:, :, :, :] = (100, 120, 140, 255)
        norm = np.zeros((4, H, W, 4), dtype=np.uint8)
        norm[:, :, :, :] = (128, 128, 255, 255)
        em = np.zeros((4, H, W, 4), dtype=np.uint8)
        tm = np.zeros((4, H, W, 4), dtype=np.uint8)
        tm[2:, :, :, :] = 255

        bp = engine_types.BakedPart(
            id="dedup_part",
            name="dedup_part",
            motion_type="static",
            color=col,
            normal=norm,
            emissive=em,
            team_mask=tm,
            ao=np.ones((4, H, W), dtype=np.float32),
            tight_box_xy=(0, 0, W, H),
            z_start=0,
            z_end=4,
            pivot_xy=(2.0, 2.0),
            attach_offset_xy=(0.0, 0.0),
            z_offset=0,
            grid_size=(W, H),
        )
        vb = engine_types.ViewBundle(
            views=[np.zeros((H, W, 4), dtype=np.uint8) for _ in range(4)],
            W=W, D=H, H=4, orig_W=W, orig_D=H, orig_H=4,
            scale_used=1.0, had_bg=False, raw_bboxes=[(0, 0, W, H)] * 4,
        )
        with tempfile.TemporaryDirectory() as td:
            meta = engine_exporter.export_asset_bundle(
                [bp], vb, {"slice_count": 4, "emissive_enabled": True, "team_enabled": True},
                td, "dedup_test", include_runtime=False, include_godot_adapter=False,
                export_format="stack", dedup_slices=True,
            )
            pm = meta["parts"][0]
            self.assertEqual(pm["slice_count"], 4)
            am = pm["atlas"]
            self.assertEqual(am["unique_slice_count"], 2)
            self.assertEqual(am["z_remap_lut"], [0, 0, 1, 1])
            self.assertEqual(len(am["tight_rects"]), 2)

            meta_nodedup = engine_exporter.export_asset_bundle(
                [bp], vb, {"slice_count": 4, "emissive_enabled": True, "team_enabled": True},
                Path(td) / "nodedup", "dedup_test", include_runtime=False, include_godot_adapter=False,
                export_format="stack", dedup_slices=False,
            )
            am_nd = meta_nodedup["parts"][0]["atlas"]
            self.assertNotIn("z_remap_lut", am_nd)

    def test_lossless_path_a_roundtrip_scales(self) -> None:
        raw_vs = _make_articulated_vsvox_bytes()
        orig_dec = engine_vsvox.decode_vsvox(raw_vs)

        for exp_scale in (1.0, 2.0):
            with tempfile.TemporaryDirectory() as td:
                src_vs = Path(td) / "art_unit.vsvox"
                src_vs.write_bytes(raw_vs)
                pa_dir = Path(td) / "path_a"
                meta = engine_sheet.export_vsvox_to_path_a(
                    src_vs, pa_dir, export_scale=exp_scale, dedup_slices=True
                )
                # Verify dedup actually compressed identical hull/turret slices
                hull_meta = next(p for p in meta["parts"] if p["id"] == "base_hull")
                self.assertIn("z_remap_lut", hull_meta["atlas"])
                self.assertLess(hull_meta["atlas"]["unique_slice_count"], hull_meta["slice_count"])

                re_bytes, info = engine_slices.import_slices_to_vsvox(pa_dir, asset_id="art_unit")
                self.assertEqual(info["mode"], "path_a_metadata")
                re_dec = engine_vsvox.decode_vsvox(re_bytes)

                # canonical_size XY scaled by exp_scale, Z preserved
                self.assertEqual(re_dec["canonical_size"][0], int(round(orig_dec["canonical_size"][0] * exp_scale)))
                self.assertEqual(re_dec["canonical_size"][1], int(round(orig_dec["canonical_size"][1] * exp_scale)))
                self.assertEqual(re_dec["canonical_size"][2], orig_dec["canonical_size"][2])

                # Exact voxel shape & Z parity (at 1.0, exact bit-level occ match!)
                for op, rp in zip(orig_dec["parts"], re_dec["parts"]):
                    o_occ = np.asarray(op["occ"], dtype=bool)
                    r_occ = np.asarray(rp["occ"], dtype=bool)
                    self.assertEqual(r_occ.shape[0], o_occ.shape[0])
                    self.assertEqual(r_occ.shape[1], int(round(o_occ.shape[1] * exp_scale)))
                    self.assertEqual(r_occ.shape[2], int(round(o_occ.shape[2] * exp_scale)))
                    if exp_scale == 1.0:
                        self.assertTrue(np.array_equal(o_occ, r_occ), f"Part {op['id']} occ mismatch on 1x round-trip")

                # attach_deltas translated back to part_idx at exp_scale XY, unscaled Z
                self.assertEqual(len(re_dec["attach_deltas"]), 1)
                rad = re_dec["attach_deltas"][0]
                self.assertEqual(rad["part_idx"], 1)
                self.assertAlmostEqual(rad["delta_xyz"][0], 1.0 * exp_scale, places=3)
                self.assertAlmostEqual(rad["delta_xyz"][1], -0.5 * exp_scale, places=3)
                self.assertAlmostEqual(rad["delta_xyz"][2], 0.5, places=3)

                # socket_deltas translated back to socket_idx at exp_scale XY, unscaled Z & yaw
                self.assertEqual(len(re_dec["socket_deltas"]), 1)
                rsd = re_dec["socket_deltas"][0]
                self.assertEqual(rsd["socket_idx"], 0)
                self.assertAlmostEqual(rsd["delta_offset_px"][0], 0.5 * exp_scale, places=3)
                self.assertAlmostEqual(rsd["delta_offset_px"][1], -1.0 * exp_scale, places=3)
                self.assertAlmostEqual(rsd["delta_z_px"], 0.25, places=3)
                self.assertAlmostEqual(rsd["delta_yaw_deg"], 5.0, places=3)

                # socket local_z_px normalized to z_1x_px (2.5) regardless of export_scale!
                self.assertEqual(len(re_dec["sockets"]), 1)
                self.assertAlmostEqual(float(re_dec["sockets"][0]["local_z_px"]), 2.5, places=3)

    def test_js_runtime_z_remap_lut_and_syntax(self) -> None:
        js_path = STUDIO_ROOT / "runtime" / "sprite_stack_runtime.js"
        txt = js_path.read_text(encoding="utf-8")
        self.assertIn("const zRemapLut = Array.isArray(atlas?.z_remap_lut) ? atlas.z_remap_lut : null;", txt)
        self.assertGreaterEqual(txt.count("const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;"), 6)
        chk = subprocess.run(["node", "--check", str(js_path)], capture_output=True, text=True)
        self.assertEqual(chk.returncode, 0, f"node --check failed: {chk.stderr}")

    def test_inverse_ref_ply_branch(self) -> None:
        spec = _sample_ply_spec()
        with tempfile.TemporaryDirectory() as td:
            res = engine_inv.render_look_round_strip(spec, td, asset_id="ply_lr")
            self.assertTrue(Path(res["strip_path"]).is_file())
            self.assertEqual(res["audit"]["source_kind"], "vsply/1")

    def test_cli_build_ply_author_check_doc_route_and_skill(self) -> None:
        skill_path = STUDIO_ROOT / "skills" / "voxelstack-sprite-stacking" / "SKILL.md"
        skill_lines = skill_path.read_text(encoding="utf-8").splitlines()
        self.assertLessEqual(len(skill_lines), 145, f"SKILL.md too long: {len(skill_lines)} lines")

        with tempfile.TemporaryDirectory() as td:
            spec_p = Path(td) / "tower.json"
            spec_p.write_text(json.dumps(_sample_ply_spec(), indent=2), encoding="utf-8")
            out_p = Path(td) / "out"

            r_build = subprocess.run(
                [sys.executable, str(STUDIO_ROOT / "cli.py"), "build-ply", str(spec_p), "--out", str(out_p), "--json"],
                capture_output=True, text=True,
            )
            self.assertEqual(r_build.returncode, 0, f"build-ply failed: {r_build.stdout}\n{r_build.stderr}")
            b_data = json.loads(r_build.stdout)
            self.assertTrue(b_data["ok"])
            self.assertTrue(Path(b_data["vsvox_path"]).is_file())

            r_ac = subprocess.run(
                [sys.executable, str(STUDIO_ROOT / "cli.py"), "author-check", str(spec_p), "--out", str(out_p / "ac"), "--role", "building"],
                capture_output=True, text=True,
            )
            self.assertEqual(r_ac.returncode, 0, f"author-check failed: {r_ac.stdout}\n{r_ac.stderr}")
            ac_lines = r_ac.stdout.strip().splitlines()
            self.assertLessEqual(len(ac_lines), 40, f"author-check JSON exceeded 40 lines: {len(ac_lines)}")
            ac_data = json.loads(r_ac.stdout)
            self.assertEqual(ac_data["baked_mode"], "vsvox_ndotl")

            r_dr = subprocess.run(
                [sys.executable, str(STUDIO_ROOT / "cli.py"), "doc-route", "ply", "--schema-json"],
                capture_output=True, text=True,
            )
            self.assertEqual(r_dr.returncode, 0, f"doc-route ply failed: {r_dr.stderr}")
            dr_data = json.loads(r_dr.stdout)
            self.assertEqual(dr_data["schema"], "vsply/1")

            r_pa = subprocess.run(
                [sys.executable, str(STUDIO_ROOT / "cli.py"), "export-path-a", b_data["vsvox_path"], "--out", str(out_p / "pa_nd"), "--no-dedup"],
                capture_output=True, text=True,
            )
            self.assertEqual(r_pa.returncode, 0, f"export-path-a --no-dedup failed: {r_pa.stderr}")
            pa_meta = json.loads((out_p / "pa_nd" / "metadata.json").read_text(encoding="utf-8"))
            self.assertNotIn("z_remap_lut", pa_meta["parts"][0]["atlas"])

    def test_fastapi_routes_registered(self) -> None:
        from server_routers import csg_ref as router_mod
        paths = {r.path for r in router_mod.router.routes}
        self.assertIn("/api/v2/ply/build", paths)
        self.assertIn("/api/v2/llm/author-check", paths)


if __name__ == "__main__":
    unittest.main()
