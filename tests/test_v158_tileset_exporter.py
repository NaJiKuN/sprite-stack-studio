"""Tests for v1.5.8-s1 Procedural Voxel Tileset Exporter & vsmap/1 -> Godot 4.4 2D."""

from __future__ import annotations

import json
import re
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image

from engine.map_builder import BIOME_CONFIGS, load_rts_map
from engine.tileset_exporter import (
    BLOB47_MASKS,
    BLOB_E,
    BLOB_N,
    BLOB_NE,
    BLOB_NW,
    BLOB_S,
    BLOB_SE,
    BLOB_SW,
    BLOB_W,
    SUPPORTED_BIOMES,
    WANG16_MASKS,
    build_biome_tile_volumes,
    canonicalize_blob47_mask,
    decode_tile_map_data,
    encode_tile_map_data,
    export_voxel_tileset,
    export_vsmap_to_godot_2d,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
MAPS_DIR = REPO_ROOT / "adapters" / "godot" / "rts_template" / "maps"


class TestTilesetExporter(unittest.TestCase):
    def test_blob47_canonical_table_exact_47(self) -> None:
        self.assertEqual(len(BLOB47_MASKS), 47)
        self.assertEqual(len(set(BLOB47_MASKS)), 47)
        # Corners must ONLY be active when BOTH adjacent cardinals are set
        for m in BLOB47_MASKS:
            if m & BLOB_NE:
                self.assertTrue((m & BLOB_N) and (m & BLOB_E))
            if m & BLOB_SE:
                self.assertTrue((m & BLOB_S) and (m & BLOB_E))
            if m & BLOB_SW:
                self.assertTrue((m & BLOB_S) and (m & BLOB_W))
            if m & BLOB_NW:
                self.assertTrue((m & BLOB_N) and (m & BLOB_W))
        # Redundant corner without cardinal strips cleanly
        self.assertEqual(canonicalize_blob47_mask(BLOB_NE), 0)
        self.assertEqual(canonicalize_blob47_mask(BLOB_N | BLOB_NE), BLOB_N)
        self.assertEqual(canonicalize_blob47_mask(BLOB_N | BLOB_E | BLOB_NE), BLOB_N | BLOB_E | BLOB_NE)
        self.assertEqual(len(WANG16_MASKS), 16)

    def test_build_biome_tile_volumes_all_5_biomes(self) -> None:
        self.assertEqual(set(SUPPORTED_BIOMES), set(BIOME_CONFIGS.keys()))
        for biome in ("temperate", "desert", "arctic", "archipelago", "urban_ruins"):
            vol = build_biome_tile_volumes(biome, tile_vox=16, floors=2, mode="wang16", seed=42)
            self.assertEqual(vol["biome"], biome)
            self.assertEqual(vol["mode"], "wang16")
            self.assertEqual(len(vol["tiles"]), 16 + 16 + 16 + 10)  # 58 tiles
            cats = {t["category"] for t in vol["tiles"]}
            self.assertEqual(cats, {"cliff", "water", "road", "ground", "ramp", "bridge"})
            # All volumes are real 3D numpy arrays with valid AO in [0.35, 1.0]
            for t in vol["tiles"]:
                self.assertEqual(t["occ"].ndim, 3)
                self.assertEqual(t["rgb"].shape, (*t["occ"].shape, 3))
                self.assertEqual(t["ao"].shape, t["occ"].shape)
                self.assertTrue(t["occ"].any())
                self.assertGreaterEqual(float(t["ao"].min()), 0.34)
                self.assertLessEqual(float(t["ao"].max()), 1.01)

    def test_validation_rejects_bad_inputs(self) -> None:
        with self.assertRaises(ValueError):
            build_biome_tile_volumes("lava_world")
        with self.assertRaises(ValueError):
            build_biome_tile_volumes("temperate", tile_vox=4)
        with self.assertRaises(ValueError):
            build_biome_tile_volumes("temperate", floors=4)
        with self.assertRaises(ValueError):
            build_biome_tile_volumes("temperate", mode="hex6")
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(ValueError):
                export_voxel_tileset("temperate", tmp, angles=8)
            with self.assertRaises(ValueError):
                export_vsmap_to_godot_2d({"schema": "bad/0"}, tmp)

    def test_wang16_and_blob47_exports_maps_and_even_delta(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            w_dir = Path(tmp) / "w16"
            rw = export_voxel_tileset(
                "temperate",
                w_dir,
                mode="wang16",
                tile_vox=16,
                floors=2,
                elev_deg=42.8,
                maps=("normal", "depth", "ao"),
                seed=42,
            )
            self.assertTrue(rw["ok"])
            self.assertEqual(rw["tile_count"], 58)
            self.assertEqual(rw["tile_w_px"], 16)
            self.assertEqual(rw["tile_d_px"], 11)
            self.assertEqual((rw["atlas_cell_h"] - rw["tile_d_px"]) % 2, 0)
            self.assertGreater(rw["texture_origin_y"], 0)
            self.assertEqual(rw["texture_origin_y"], (rw["atlas_cell_h"] - rw["tile_d_px"]) // 2)
            self.assertLessEqual(rw["elapsed_ms"], 1500.0)

            # Matching dimensions across Diffuse, Normal, Depth, AO
            dims = {}
            for key in ("diffuse", "normal", "depth", "ao"):
                p = Path(rw["files"][key])
                self.assertTrue(p.is_file(), f"missing {key}")
                with Image.open(p) as im:
                    dims[key] = im.size
                    arr = np.asarray(im)
                    self.assertEqual(arr.shape[2], 4)
                    self.assertTrue((arr[..., 3] > 0).any())
            self.assertEqual(len(set(dims.values())), 1, f"map dims mismatch: {dims}")

            # Verify preview & standalone .tres structure
            self.assertTrue(Path(rw["files"]["preview"]).is_file())
            tres_txt = Path(rw["tileset_tres"]).read_text(encoding="utf-8")
            self.assertIn('[gd_resource type="TileSet"', tres_txt)
            self.assertIn('type="Image"', tres_txt)
            self.assertIn('type="ImageTexture"', tres_txt)
            self.assertIn('type="CanvasTexture"', tres_txt)
            self.assertIn("physics_layer_0/collision_layer = 1", tres_txt)
            self.assertIn("navigation_layer_0/layers = 1", tres_txt)
            self.assertIn("terrain_set_0/mode = 0", tres_txt)
            self.assertIn("terrains_peering_bit/top_side", tres_txt)
            self.assertIn(f"texture_origin = Vector2i(0, {rw['texture_origin_y']})", tres_txt)
            self.assertNotIn("[ext_resource", tres_txt)

            # Blob-47 export
            b_dir = Path(tmp) / "b47"
            rb = export_voxel_tileset(
                "desert",
                b_dir,
                mode="blob47",
                tile_vox=16,
                floors=2,
                elev_deg=42.8,
                maps=("normal", "depth", "ao"),
                seed=7,
            )
            self.assertEqual(rb["tile_count"], 89)
            self.assertEqual((rb["atlas_cell_h"] - rb["tile_d_px"]) % 2, 0)
            self.assertLessEqual(rb["elapsed_ms"], 3500.0)
            b_cliff_masks = {t["mask"] for t in rb["tiles"] if t["category"] == "cliff"}
            self.assertEqual(b_cliff_masks, set(BLOB47_MASKS))

            # Explicit godot_res_dir switches to ExtResource res:// references
            r_dir = Path(tmp) / "res_mode"
            rr = export_voxel_tileset(
                "arctic",
                r_dir,
                mode="wang16",
                godot_res_dir="res://my_tiles",
            )
            res_tres = Path(rr["tileset_tres"]).read_text(encoding="utf-8")
            self.assertIn('[ext_resource type="Texture2D" path="res://my_tiles/arctic_wang16_diffuse.png"', res_tres)
            self.assertIn('[ext_resource type="Texture2D" path="res://my_tiles/arctic_wang16_normal.png"', res_tres)
            self.assertNotIn('type="Image"', res_tres)

    def test_elevations_and_4_angle_export(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            r48 = export_voxel_tileset("arctic", Path(tmp) / "e48", elev_deg=48.59)
            self.assertEqual(r48["tile_d_px"], 12)
            self.assertEqual((r48["atlas_cell_h"] - r48["tile_d_px"]) % 2, 0)

            r90 = export_voxel_tileset("urban_ruins", Path(tmp) / "e90", elev_deg=90.0)
            self.assertEqual(r90["tile_d_px"], 16)
            self.assertEqual(r90["atlas_cell_h"], 16)
            self.assertEqual(r90["texture_origin_y"], 0)

            r4a = export_voxel_tileset("archipelago", Path(tmp) / "ang4", angles=4, elev_deg=42.8)
            self.assertEqual(r4a["angles"], 4)
            self.assertEqual(list(r4a["angle_rows"].keys()), ["0", "90", "180", "270"])
            self.assertEqual(r4a["total_cells_exported"], r4a["tile_count"] * 4)
            with Image.open(r4a["files"]["diffuse"]) as im:
                self.assertEqual(im.size, (r4a["atlas_size"][0], r4a["atlas_size"][1]))
                self.assertEqual(im.height, r4a["base_rows"] * 4 * r4a["atlas_cell_h"])

    def test_tile_map_data_roundtrip(self) -> None:
        cells = [(2, 3, 0, 1, 4, 0), (-1, 5, 0, 3, 2, 0), (127, 127, 0, 15, 3, 0)]
        raw = encode_tile_map_data(cells)
        self.assertEqual(len(raw), 2 + 12 * len(cells))
        self.assertEqual(struct.unpack_from("<H", raw, 0)[0], 0)
        self.assertEqual(decode_tile_map_data(raw), cells)

    def test_export_vsmap_skirmish_and_desert(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            sk_path = MAPS_DIR / "skirmish_valley.vsmap.json"
            dc_path = MAPS_DIR / "desert_canyon.vsmap.json"

            rs = export_vsmap_to_godot_2d(sk_path, Path(tmp) / "sk", mode="blob47", tile_vox=16, floors=2, elev_deg=42.8)
            self.assertTrue(rs["ok"])
            self.assertEqual(rs["biome"], "temperate")
            self.assertEqual(rs["tile_count"], 89)
            self.assertGreater(rs["used_cells"]["WaterLayer"], 100)
            self.assertGreater(rs["used_cells"]["GroundLayer"], 1000)
            self.assertGreater(rs["used_cells"]["RoadLayer"], 50)
            self.assertGreater(rs["used_cells"]["CliffLayer1"], 50)
            self.assertGreater(rs["used_cells"]["CliffLayer2"], 0)
            self.assertGreater(rs["bridge_cells"], 0)
            self.assertEqual(rs["prop_count"], 4)
            self.assertTrue(Path(rs["preview_png"]).is_file())
            self.assertTrue(Path(rs["manifest_json"]).is_file())

            # Decode WaterLayer tile_map_data directly from the .tscn text
            tscn = Path(rs["scene_tscn"]).read_text(encoding="utf-8")
            root_block = tscn.split('[node name="WaterLayer"', 1)[0]
            self.assertNotIn("y_sort_enabled = true", root_block)
            self.assertIn('[node name="WaterLayer" type="TileMapLayer"', tscn)
            self.assertIn('[node name="GroundLayer" type="TileMapLayer"', tscn)
            self.assertIn('[node name="RoadLayer" type="TileMapLayer"', tscn)
            road_block = tscn.split('[node name="RoadLayer"', 1)[1].split('[node name="', 1)[0]
            self.assertIn("navigation_enabled = false", road_block)
            self.assertIn('[node name="CliffLayer1" type="TileMapLayer"', tscn)
            self.assertIn('[node name="CliffLayer2" type="TileMapLayer"', tscn)
            self.assertIn('metadata/node_class = "SpriteStackBatch2D"', tscn)
            m = re.search(
                r'name="WaterLayer".*?tile_map_data = PackedByteArray\(([0-9,]+)\)',
                tscn,
                flags=re.DOTALL,
            )
            self.assertIsNotNone(m)
            raw_bytes = bytes(int(x) for x in m.group(1).split(","))
            decoded = decode_tile_map_data(raw_bytes)
            self.assertEqual(len(decoded), rs["used_cells"]["WaterLayer"])

            # Dict input test on desert_canyon
            dc_dict = load_rts_map(dc_path)
            rd = export_vsmap_to_godot_2d(dc_dict, Path(tmp) / "dc", mode="wang16", tile_vox=16, floors=2, elev_deg=42.8)
            self.assertTrue(rd["ok"])
            self.assertEqual(rd["biome"], "desert")
            self.assertGreater(rd["used_cells"]["WaterLayer"], 100)
            self.assertGreater(rd["used_cells"]["RoadLayer"], 100)
            self.assertGreater(rd["bridge_cells"], 0)
            man = json.loads(Path(rd["manifest_json"]).read_text(encoding="utf-8"))
            self.assertEqual(man["biome"], "desert")

    def test_cli_invocations_and_doc_router(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ts_out = Path(tmp) / "cli_ts"
            r1 = subprocess.run(
                [
                    sys.executable,
                    str(REPO_ROOT / "cli.py"),
                    "export-tileset",
                    "--biome",
                    "temperate",
                    "--mode",
                    "wang16",
                    "--out",
                    str(ts_out),
                ],
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
                timeout=30,
            )
            self.assertEqual(r1.returncode, 0, f"stderr={r1.stderr}")
            self.assertTrue((ts_out / "temperate_wang16_tileset.tres").is_file())

            m_out = Path(tmp) / "cli_m2d"
            r2 = subprocess.run(
                [
                    sys.executable,
                    str(REPO_ROOT / "cli.py"),
                    "export-map-2d",
                    str(MAPS_DIR / "skirmish_valley.vsmap.json"),
                    "--mode",
                    "wang16",
                    "--out",
                    str(m_out),
                ],
                capture_output=True,
                text=True,
                cwd=str(REPO_ROOT),
                timeout=30,
            )
            self.assertEqual(r2.returncode, 0, f"stderr={r2.stderr}")
            self.assertTrue((m_out / "skirmish_valley_2d.tscn").is_file())
            self.assertIn("58 tiles", r2.stdout)

            for topic in ("tileset", "terrain2d", "tilemap"):
                r3 = subprocess.run(
                    [sys.executable, str(REPO_ROOT / "cli.py"), "doc-route", topic],
                    capture_output=True,
                    text=True,
                    cwd=str(REPO_ROOT),
                    timeout=15,
                )
                self.assertEqual(r3.returncode, 0, f"doc-route {topic} failed: {r3.stderr}")


if __name__ == "__main__":
    unittest.main()
