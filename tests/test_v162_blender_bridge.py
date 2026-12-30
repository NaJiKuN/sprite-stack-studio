"""Unit tests for the v1.6.2 Blender-to-VoxelStack bridge (zero `bpy` required)."""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np

from engine.mesh_voxelizer import voxelize_mesh_to_grid
from engine.vsvox import decode_vsvox

_REPO_ROOT = Path(__file__).resolve().parents[1]
_ADAPTER_PATH = _REPO_ROOT / "adapters" / "blender" / "export_vsvox_from_blender.py"


def _load_bridge_module():
    spec = importlib.util.spec_from_file_location("export_vsvox_from_blender", _ADAPTER_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


def _make_box_mesh(
    x0: float,
    y0: float,
    z0: float,
    x1: float,
    y1: float,
    z1: float,
) -> tuple[np.ndarray, np.ndarray]:
    """Return outward-wound watertight box `(vertices (8,3), faces (12,3))`."""
    verts = np.array(
        [
            [x0, y0, z0],  # 0
            [x1, y0, z0],  # 1
            [x1, y1, z0],  # 2
            [x0, y1, z0],  # 3
            [x0, y0, z1],  # 4
            [x1, y0, z1],  # 5
            [x1, y1, z1],  # 6
            [x0, y1, z1],  # 7
        ],
        dtype=np.float64,
    )
    faces = np.array(
        [
            [0, 2, 1], [0, 3, 2],  # -Z
            [4, 5, 6], [4, 6, 7],  # +Z
            [0, 1, 5], [0, 5, 4],  # -Y
            [2, 3, 7], [2, 7, 6],  # +Y
            [0, 4, 7], [0, 7, 3],  # -X
            [1, 2, 6], [1, 6, 5],  # +X
        ],
        dtype=np.int32,
    )
    return verts, faces


def _make_flat_quad(x0: float, x1: float, y: float, z0: float, z1: float) -> tuple[np.ndarray, np.ndarray]:
    verts = np.array(
        [
            [x0, y, z0],
            [x1, y, z0],
            [x1, y, z1],
            [x0, y, z1],
        ],
        dtype=np.float64,
    )
    faces = np.array([[0, 1, 2], [0, 2, 3]], dtype=np.int32)
    return verts, faces


class TestV162BlenderBridge(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.bridge = _load_bridge_module()

    def test_imports_cleanly_without_bpy(self) -> None:
        self.assertIsNone(self.bridge.bpy)
        self.assertTrue(callable(self.bridge.compute_island_bbox_volume))
        self.assertTrue(callable(self.bridge.voxelize_islands_to_volume))
        self.assertTrue(callable(self.bridge.extract_sockets_from_records))
        self.assertTrue(callable(self.bridge.compile_blender_parts_to_vsvox))
        with self.assertRaises(RuntimeError):
            self.bridge.main(["--", "--out", "/tmp/unused_no_bpy"])

    def test_island_bbox_volume_and_flat_fallback(self) -> None:
        hv, hf = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        vv, vf = _make_box_mesh(0.3, 0.7, 0.3, 0.7, 1.0, 0.6)
        qv, qf = _make_flat_quad(0.0, 0.5, 1.0, 0.0, 0.4)

        self.assertAlmostEqual(self.bridge.compute_island_bbox_volume(hv, hf), 1.0, places=6)
        self.assertAlmostEqual(self.bridge.compute_island_bbox_volume(vv, vf), 0.4 * 0.3 * 0.3, places=6)
        # Flat 2D quad falls back to surface area (0.5 * 0.4 = 0.2)
        self.assertAlmostEqual(self.bridge.compute_island_bbox_volume(qv, qf), 0.2, places=6)

    def test_smallest_island_color_priority_order_invariant(self) -> None:
        # Large gray helmet cube + small red glowing visor cube embedded/overlapping its +Y front face.
        helmet_v, helmet_f = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        visor_v, visor_f = _make_box_mesh(0.25, 0.70, 0.35, 0.75, 1.0, 0.65)

        helmet_island = {
            "name": "helmet",
            "vertices": helmet_v,
            "faces": helmet_f,
            "rgb": (110, 118, 128),
            "material_id": 2,
            "emissive": 0.0,
            "team_mask": 0.0,
        }
        visor_island = {
            "name": "visor",
            "vertices": visor_v,
            "faces": visor_f,
            "rgb": (255, 24, 24),
            "material_id": 7,
            "emissive": 1.0,
            "team_mask": 0.5,
        }

        w_min = np.array([0.0, 0.0, 0.0], dtype=np.float64)
        w_max = np.array([1.0, 1.0, 1.0], dtype=np.float64)
        grid_shape = (16, 16, 16)
        visor_occ = voxelize_mesh_to_grid(visor_v, visor_f, w_min, w_max, grid_shape)
        helmet_occ = voxelize_mesh_to_grid(helmet_v, helmet_f, w_min, w_max, grid_shape)
        overlap = visor_occ & helmet_occ
        self.assertGreater(int(np.count_nonzero(overlap)), 0, "Test geometry must overlap on grid")

        for label, order in [("visor_first", [visor_island, helmet_island]), ("helmet_first", [helmet_island, visor_island])]:
            with self.subTest(order=label):
                vol = self.bridge.voxelize_islands_to_volume(order, w_min, w_max, grid_shape)
                # Solid watertight interior preserved from union of ray-parity voxelizations
                self.assertTrue(np.array_equal(vol["occ"], helmet_occ | visor_occ))
                # Smallest island (visor) MUST win EVERY overlapping voxel regardless of input order
                self.assertEqual(vol["sorted_names"].tolist(), ["helmet", "visor"])
                self.assertTrue(np.all(vol["rgb"][overlap] == np.array([255, 24, 24], dtype=np.uint8)))
                self.assertTrue(np.all(vol["material_ids"][overlap] == 7))
                self.assertTrue(np.all(vol["emissive_mask"][overlap] > 0.5))
                self.assertTrue(np.allclose(vol["team_mask"][overlap], 0.5))

                # Non-overlapping helmet voxels remain gray/non-emissive
                helmet_only = helmet_occ & (~visor_occ)
                self.assertGreater(int(np.count_nonzero(helmet_only)), 0)
                self.assertTrue(np.all(vol["rgb"][helmet_only] == np.array([110, 118, 128], dtype=np.uint8)))
                self.assertTrue(np.all(vol["material_ids"][helmet_only] == 2))
                self.assertTrue(np.all(vol["emissive_mask"][helmet_only] == 0.0))

    def test_smallest_island_priority_survives_vsvox_roundtrip(self) -> None:
        helmet_v, helmet_f = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        visor_v, visor_f = _make_box_mesh(0.25, 0.70, 0.35, 0.75, 1.0, 0.65)
        parts = [
            {
                "id": "head",
                "islands": [
                    {
                        "name": "visor",
                        "vertices": visor_v,
                        "faces": visor_f,
                        "rgb": (255, 20, 20),
                        "material_id": 7,
                        "emissive": 1.0,
                        "team_mask": 0.0,
                    },
                    {
                        "name": "helmet",
                        "vertices": helmet_v,
                        "faces": helmet_f,
                        "rgb": (100, 104, 110),
                        "material_id": 1,
                        "emissive": 0.0,
                        "team_mask": 0.0,
                    },
                ],
                "world_min": [0.0, 0.0, 0.0],
                "world_max": [1.0, 1.0, 1.0],
            }
        ]
        with tempfile.TemporaryDirectory() as tmp:
            res = self.bridge.compile_blender_parts_to_vsvox(
                parts, tmp, asset_id="visor_unit", voxel_size=0.0625, tangent_plane_guard=True
            )
            raw = Path(res["vsvox_path"]).read_bytes()
            dec = decode_vsvox(raw)
            self.assertTrue(dec["has_precomputed_df"])
            p = dec["parts"][0]
            skin0 = p["skin_tex0_stacked_rgb"]
            skin1 = p["skin_tex1_stacked_rgba"]
            em_v = (skin1[:, 2] & 0x0F).astype(np.float32) / 15.0
            mat_v = (skin1[:, 3] >> 4).astype(np.uint8)
            red_mask = (skin0[:, 0] > 220) & (skin0[:, 1] < 40) & (skin0[:, 2] < 40)
            self.assertGreater(int(np.count_nonzero(red_mask)), 0)
            self.assertTrue(np.all(em_v[red_mask] > 0.5))
            self.assertTrue(np.all(mat_v[red_mask] == 7))

    def test_hierarchy_sockets_clips_and_path_a_export(self) -> None:
        hull_v, hull_f = _make_box_mesh(0.0, 0.0, 0.0, 0.8, 0.8, 0.4)
        turret_v, turret_f = _make_box_mesh(0.2, 0.2, 0.4, 0.6, 0.6, 0.7)
        turret_v_f1 = turret_v + np.array([0.05, 0.0, 0.0], dtype=np.float64)

        empty_records = [
            {"name": "socket_muzzle", "position_xyz": [0.4, 0.85, 0.55], "parent_id": "turret", "yaw_deg": 0.0},
            {"name": "VS_SOCKET_headlight_l", "position_xyz": [0.15, 0.82, 0.20], "parent_id": "hull"},
            {"name": "camera_helper", "position_xyz": [5.0, 5.0, 5.0]},
        ]
        sockets = self.bridge.extract_sockets_from_records(
            empty_records, origin_xyz=[0.0, 0.0, 0.0], voxel_size=0.05, canonical_dz=1.0
        )
        self.assertEqual([s["id"] for s in sockets], ["muzzle", "headlight_l"])
        self.assertEqual(sockets[0]["kind"], "muzzle")
        self.assertAlmostEqual(sockets[0]["local_offset_px"][0], 8.0, places=3)
        self.assertAlmostEqual(sockets[0]["local_offset_px"][1], 17.0, places=3)
        self.assertAlmostEqual(sockets[0]["local_z_px"], 11.0, places=3)
        self.assertEqual(sockets[1]["kind"], "light")
        self.assertEqual(sockets[1]["parent_id"], "hull")

        clips = [
            {"id": "idle", "start": 0, "count": 1, "fps": 6.0, "loop": True, "shadow_stride": 1},
            {"id": "fire", "start": 0, "count": 2, "fps": 12.0, "loop": False, "shadow_stride": 1},
        ]
        # Intentionally place child ("turret") BEFORE parent ("hull") to verify parent_idx resolution
        parts = [
            {
                "id": "turret",
                "parent_id": "hull",
                "attach_xyz": [0.0, 0.0, 8.0],
                "pivot_xyz": [4.0, 4.0, 0.0],
                "z_base_local": 8.0,
                "motion": {"mode": "sweep", "axis": "z", "speed_deg_s": 45.0, "sweep_deg": 90.0},
                "frames": [
                    [{"name": "turret_body", "vertices": turret_v, "faces": turret_f, "rgb": (90, 120, 150), "material_id": 3}],
                    [{"name": "turret_body", "vertices": turret_v_f1, "faces": turret_f, "rgb": (90, 120, 150), "material_id": 3}],
                ],
            },
            {
                "id": "hull",
                "parent_id": None,
                "attach_xyz": [0.0, 0.0, 0.0],
                "pivot_xyz": [8.0, 8.0, 0.0],
                "z_base_local": 0.0,
                "islands": [
                    {"name": "hull_body", "vertices": hull_v, "faces": hull_f, "rgb": (70, 80, 90), "material_id": 1}
                ],
            },
        ]

        with tempfile.TemporaryDirectory() as tmp:
            res = self.bridge.compile_blender_parts_to_vsvox(
                parts,
                tmp,
                asset_id="tank_blender",
                voxel_size=0.05,
                canonical_dz=1.0,
                sockets=sockets,
                clips=clips,
                export_path_a=True,
                export_scale=1.0,
            )
            self.assertEqual(res["part_count"], 2)
            self.assertEqual(res["socket_count"], 2)
            self.assertEqual(res["clip_count"], 2)

            vsvox_path = Path(res["vsvox_path"])
            manifest_path = Path(res["manifest_path"])
            self.assertTrue(vsvox_path.is_file())
            self.assertTrue(manifest_path.is_file())

            dec = decode_vsvox(vsvox_path.read_bytes())
            by_id = {p["id"]: p for p in dec["parts"]}
            self.assertEqual(by_id["hull"]["parent_idx"], -1)
            self.assertEqual(by_id["turret"]["parent_idx"], 1)  # "hull" is at index 1
            self.assertEqual(by_id["turret"]["frame_count"], 2)
            self.assertEqual(by_id["turret"]["attach_xyz"], (0.0, 0.0, 8.0))
            self.assertEqual(by_id["turret"]["pivot_xyz"], (4.0, 4.0, 0.0))
            self.assertEqual([s["id"] for s in dec["sockets"]], ["muzzle", "headlight_l"])
            self.assertEqual([c["id"] for c in dec["clips"]], ["idle", "fire"])

            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["clip_ids"], ["idle", "fire"])
            self.assertEqual(manifest["socket_ids"], ["muzzle", "headlight_l"])
            turret_m = next(pm for pm in manifest["parts"] if pm["id"] == "turret")
            self.assertEqual(turret_m["parent_id"], "hull")
            self.assertEqual(turret_m["z_base_local"], 8.0)

            # Verify Path A output via engine.spritesheet_exporter.export_vsvox_to_path_a
            path_a_dir = Path(res["path_a_dir"])
            meta_json = path_a_dir / "metadata.json"
            self.assertTrue(meta_json.is_file())
            meta = json.loads(meta_json.read_text(encoding="utf-8"))
            self.assertEqual(len(meta["parts"]), 2)
            self.assertEqual([c["id"] for c in meta["clips"]], ["idle", "fire"])
            png_files = list(path_a_dir.rglob("*.png"))
            self.assertGreaterEqual(len(png_files), 8)
            for pid in ("hull", "turret"):
                for map_name in ("slices.png", "normal.png", "emissive.png", "team_mask.png"):
                    self.assertTrue((path_a_dir / pid / map_name).is_file(), f"Missing {pid}/{map_name}")

    def test_flat_decal_and_per_vertex_face_colors(self) -> None:
        hull_v, hull_f = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        badge_v, badge_f = _make_flat_quad(0.3, 0.7, 0.99, 0.3, 0.7)
        # Per-vertex colors (8, 3) on hull, per-face float colors (2, 3) on flat badge
        hull_v_colors = np.full((8, 3), [80, 90, 100], dtype=np.uint8)
        badge_f_colors = np.array([[0.0, 1.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float32)

        vol = self.bridge.voxelize_islands_to_volume(
            [
                {"name": "badge", "vertices": badge_v, "faces": badge_f, "rgb": badge_f_colors, "material_id": 9, "emissive": 0.6},
                {"name": "hull", "vertices": hull_v, "faces": hull_f, "rgb": hull_v_colors, "material_id": 1},
            ],
            np.array([0.0, 0.0, 0.0]),
            np.array([1.0, 1.0, 1.0]),
            (16, 16, 16),
        )
        self.assertEqual(vol["sorted_names"].tolist(), ["hull", "badge"])
        badge_mask = vol["material_ids"] == 9
        self.assertGreater(int(np.count_nonzero(badge_mask)), 0)
        self.assertTrue(np.all(vol["rgb"][badge_mask] == np.array([0, 255, 0], dtype=np.uint8)))
        self.assertTrue(np.allclose(vol["emissive_mask"][badge_mask], 0.6))

    def test_error_handling_on_empty_or_degenerate_inputs(self) -> None:
        hv, hf = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox([], tmp)
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox([{"id": "empty", "islands": []}], tmp)
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    [{"id": "bad", "islands": [{"vertices": np.zeros((2, 3)), "faces": np.zeros((0, 3), dtype=np.int32)}]}],
                    tmp,
                )
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    [{"id": "bad_vs", "islands": [{"vertices": hv, "faces": hf}]}], tmp, voxel_size=0.0
                )
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    [
                        {"id": "dup", "islands": [{"vertices": hv, "faces": hf}]},
                        {"id": "dup", "islands": [{"vertices": hv, "faces": hf}]},
                    ],
                    tmp,
                )
            with self.assertRaises(ValueError):
                self.bridge.voxelize_islands_to_volume([], np.zeros(3), np.ones(3), (8, 8, 8))
            with self.assertRaises(ValueError):
                self.bridge.extract_sockets_from_records([], [0.0, 0.0, 0.0], voxel_size=-1.0)

    def test_verifier_regressions_cycles_bounds_clips_and_strict_numerics(self) -> None:
        hv, hf = _make_box_mesh(0.0, 0.0, 0.0, 1.0, 1.0, 1.0)
        box_isl = [{"name": "b", "vertices": hv, "faces": hf, "rgb": (100, 120, 140)}]

        # 1) Cyclic parent_id graphs (self, 2-node, 3-node) MUST raise ValueError
        with tempfile.TemporaryDirectory() as tmp:
            for label, parts in [
                ("self", [{"id": "a", "parent_id": "a", "islands": box_isl}]),
                (
                    "two_node",
                    [
                        {"id": "a", "parent_id": "b", "islands": box_isl},
                        {"id": "b", "parent_id": "a", "islands": box_isl},
                    ],
                ),
                (
                    "three_node",
                    [
                        {"id": "a", "parent_id": "b", "islands": box_isl},
                        {"id": "b", "parent_id": "c", "islands": box_isl},
                        {"id": "c", "parent_id": "a", "islands": box_isl},
                    ],
                ),
            ]:
                with self.subTest(cycle=label), self.assertRaises(ValueError):
                    self.bridge.compile_blender_parts_to_vsvox(parts, tmp)

        # 2) Inverted world bounds, partial bounds, and invalid grid_shape rejected immediately
        with self.assertRaises(ValueError):
            self.bridge.voxelize_islands_to_volume(box_isl, [1.0, 1.0, 1.0], [0.0, 0.0, 0.0], (8, 8, 8))
        with self.assertRaises(ValueError):
            self.bridge.voxelize_islands_to_volume(box_isl, [0.0, 0.0, 0.0], [1.0, 0.0, 1.0], (8, 8, 8))
        for bad_shape in [(True, 8, 8), (0, 8, 8), (513, 8, 8), (8, 8), (400, 400, 400)]:
            with self.subTest(bad_shape=bad_shape), self.assertRaises(ValueError):
                self.bridge.voxelize_islands_to_volume(box_isl, [0.0, 0.0, 0.0], [1.0, 1.0, 1.0], bad_shape)
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    [{"id": "inv", "islands": box_isl, "world_min": [1.0, 1.0, 1.0], "world_max": [0.0, 0.0, 0.0]}],
                    tmp,
                )
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    [{"id": "half", "islands": box_isl, "world_min": [0.0, 0.0, 0.0]}],
                    tmp,
                )

        # 3) _load_clips_arg handles >255-byte inline JSON without ENAMETOOLONG and rejects empty string
        long_clips = [
            {"id": f"clip_{i:02d}", "start": i, "count": 4, "fps": 12.0, "loop": True, "shadow_stride": 1}
            for i in range(10)
        ]
        long_json = json.dumps(long_clips)
        self.assertGreater(len(long_json), 255)
        parsed = self.bridge._load_clips_arg(long_json)
        self.assertEqual(len(parsed), 10)
        self.assertEqual(parsed[0]["id"], "clip_00")
        with self.assertRaises(ValueError):
            self.bridge._load_clips_arg("")
        with self.assertRaises(ValueError):
            self.bridge._load_clips_arg("   ")
        with self.assertRaises(ValueError):
            self.bridge._load_clips_arg("nonexistent_clips_file.json")

        # 4) Strict numeric validation rejects bool / NaN / Inf / out-of-range ao_strength
        with tempfile.TemporaryDirectory() as tmp:
            valid_part = [{"id": "p", "islands": box_isl}]
            for bad_kwargs in [
                {"voxel_size": True},
                {"canonical_dz": True},
                {"export_scale": True},
                {"ao_strength": float("nan")},
                {"ao_strength": 1.5},
                {"ao_strength": -0.1},
                {"default_elev_deg": float("nan")},
                {"default_elev_deg": float("inf")},
            ]:
                with self.subTest(bad_kwargs=bad_kwargs), self.assertRaises(ValueError):
                    self.bridge.compile_blender_parts_to_vsvox(valid_part, tmp, **bad_kwargs)
            for bad_part in [
                {"id": "p", "islands": box_isl, "z_base_local": float("nan")},
                {"id": "p", "islands": box_isl, "base_yaw_deg": float("inf")},
                {"id": "p", "islands": box_isl, "pivot_xyz": [True, 0.0, 0.0]},
                {"id": "p", "islands": [{"name": "b", "vertices": hv, "faces": hf, "rgb": [True, False, True]}]},
                {"id": "p", "islands": [{"name": "b", "vertices": hv, "faces": hf, "material_id": True}]},
                {"id": "p", "islands": [{"name": "b", "vertices": hv, "faces": hf, "emissive": True}]},
                {"id": "p", "islands": [{"name": "b", "vertices": hv, "faces": hf, "team_mask": False}]},
            ]:
                with self.subTest(bad_part=bad_part["id"]), self.assertRaises(ValueError):
                    self.bridge.compile_blender_parts_to_vsvox([bad_part], tmp)
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    valid_part,
                    tmp,
                    sockets=[{"id": "s", "local_offset_px": [float("nan"), 0.0]}],
                )
            with self.assertRaises(ValueError):
                self.bridge.compile_blender_parts_to_vsvox(
                    valid_part,
                    tmp,
                    sockets=[{"id": "s", "yaw_deg": float("inf")}],
                )


if __name__ == "__main__":
    unittest.main()
