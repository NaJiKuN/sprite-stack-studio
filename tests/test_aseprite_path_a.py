"""Gate G20-PathA Falsification Tests: Lossless Bidirectional `.aseprite` & Material Map Bridge.

Covers:
1. Binary `.aseprite` reader/writer: 32-bit RGBA & 8-bit Indexed (`0x2019` + transparent index),
   Raw (`0`) / Linked (`1`) / Compressed (`2`) cels, hierarchical Group Layer visibility (`flags & 1`),
   `layer.opacity * cel.opacity` multiplication, and un-flipped Y (`occ[z, row_y, col_x]`).
2. RGBA-safe `@team`/`@emissive` (`#1e3a8a` at `alpha=255 -> team_w=1.0`, `8-bit Indexed` / all-opaque
   `max(R,G,B)/255.0`), strict exact RGB LUT + grayscale `0..15` `@material` / `*_material.png`
   (no Euclidean nearest-color), conservative armor protection (white/olive != chrome/foliage),
   and `@pivot` pixel placement on `z = round(pivot_z)`.
3. Full round-trip (`cli.py export-aseprite` -> `cli.py import-slices --watch-once`) on REAL
   `gunship.vsvox` and `mech_walker.vsvox` — including dummy backdrop insertion at index `0`
   before `@meta`, `+2` voxel left-armor expansion, Frame-0 `0x2018 Tags` edit override,
   Linked Cels on static `mech-torso`, Zero-AO^2 (`ao_baked`), `mech-torso` `attach_xyz.z = 12.5`
   & `pivot_xyz.z = 0.0`, `mech-gun-0` `pivot_xyz = [2, 2, 2]`, `motion`, `sockets`,
   `attach_deltas`, and `socket_deltas`.
"""

from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine.aseprite_importer import (
    ASE_FRAME_MAGIC,
    ASE_MAGIC,
    CEL_TYPE_COMPRESSED,
    CEL_TYPE_LINKED,
    CEL_TYPE_RAW,
    CHUNK_CEL,
    CHUNK_LAYER,
    CHUNK_PALETTE,
    CHUNK_TAGS,
    CHUNK_USER_DATA,
    LAYER_FLAG_VISIBLE,
    LAYER_TYPE_GROUP,
    LAYER_TYPE_NORMAL,
    _pack_ase_str,
    _pack_chunk,
    _pack_compressed_cel_chunk,
    _pack_layer_chunk,
    _pack_linked_cel_chunk,
    _pack_tags_chunk,
    _pack_user_data_chunk,
    export_vsvox_to_aseprite,
    import_aseprite_to_vsvox,
    read_aseprite,
)
from engine.distance_field import extract_skin_mask
from engine.materials import (
    MATERIAL_PREVIEW_COLORS_RGB,
    classify_material_ids,
    decode_material_map_rgba,
)
from engine.slice_importer import import_slices_to_vsvox
from engine.vsvox import decode_vsvox, encode_vsvox, VsvoxFrameData, VsvoxPartData, write_vsvox_file


def _build_custom_aseprite(
    *,
    width: int,
    height: int,
    color_depth: int,
    num_frames: int,
    layers: list[dict],
    cels_per_frame: list[list[dict]],
    tags: list[dict] | None = None,
    palette: list[tuple[int, int, int, int]] | None = None,
    transparent_index: int = 0,
    grid_w: int = 0,
    grid_h: int = 0,
) -> bytes:
    """Helper to craft arbitrary valid `.aseprite` binaries (RGBA or 8-bit Indexed, Raw/Linked/Compressed)."""
    frame_blobs: list[bytes] = []
    for f_idx in range(num_frames):
        chunks: list[bytes] = []
        if f_idx == 0:
            if palette is not None:
                pal_entries = []
                for pr, pg, pb, pa in palette:
                    pal_entries.append(struct.pack("<H4B", 0, pr, pg, pb, pa))
                pal_body = struct.pack("<III8s", len(palette), 0, len(palette) - 1, b"\x00" * 8) + b"".join(pal_entries)
                chunks.append(_pack_chunk(CHUNK_PALETTE, pal_body))

            for lyr in layers:
                chunks.append(
                    _pack_layer_chunk(
                        lyr["name"],
                        flags=lyr.get("flags", LAYER_FLAG_VISIBLE),
                        layer_type=lyr.get("layer_type", LAYER_TYPE_NORMAL),
                        child_level=lyr.get("child_level", 0),
                        opacity=lyr.get("opacity", 255),
                    )
                )
                if lyr.get("user_data"):
                    chunks.append(_pack_user_data_chunk(lyr["user_data"]))

            if tags:
                chunks.append(_pack_tags_chunk(tags))

        for cel in cels_per_frame[f_idx]:
            ctype = cel.get("cel_type", CEL_TYPE_COMPRESSED)
            l_idx = int(cel["layer_idx"])
            c_op = int(cel.get("opacity", 255))
            if ctype == CEL_TYPE_LINKED:
                chunks.append(_pack_linked_cel_chunk(l_idx, linked_frame=int(cel["linked_frame"]), opacity=c_op))
            else:
                arr = cel["pixels"]
                ch, cw = arr.shape[0], arr.shape[1]
                raw = np.ascontiguousarray(arr, dtype=np.uint8).tobytes(order="C")
                if ctype == CEL_TYPE_RAW:
                    body = (
                        struct.pack("<HhhBH7s", l_idx, int(cel.get("x", 0)), int(cel.get("y", 0)), c_op, CEL_TYPE_RAW, b"\x00" * 7)
                        + struct.pack("<HH", cw, ch)
                        + raw
                    )
                else:
                    body = (
                        struct.pack("<HhhBH7s", l_idx, int(cel.get("x", 0)), int(cel.get("y", 0)), c_op, CEL_TYPE_COMPRESSED, b"\x00" * 7)
                        + struct.pack("<HH", cw, ch)
                        + zlib.compress(raw, level=6)
                    )
                chunks.append(_pack_chunk(CHUNK_CEL, body))

        f_body = b"".join(chunks)
        f_len = 16 + len(f_body)
        f_hdr = struct.pack("<IHHH2sI", f_len, ASE_FRAME_MAGIC, min(0xFFFF, len(chunks)), 100, b"\x00\x00", len(chunks))
        frame_blobs.append(f_hdr + f_body)

    all_f = b"".join(frame_blobs)
    hdr = struct.pack(
        "<IHHHHHIHIIB3sHBBhhHH84s",
        128 + len(all_f),
        ASE_MAGIC,
        num_frames,
        width,
        height,
        color_depth,
        1,  # valid layer opacity
        100,
        0,
        0,
        transparent_index,
        b"\x00\x00\x00",
        len(palette) if palette else 0,
        1,
        1,
        0,
        0,
        grid_w,
        grid_h,
        b"\x00" * 84,
    )
    return hdr + all_f


class TestAsepritePathA(unittest.TestCase):
    def test_01_conservative_materials_and_strict_decode_lut(self) -> None:
        """Bright white & olive armor stay mat_id=0; strict RGB/grayscale decode has no Euclidean fallback."""
        occ = np.ones((2, 4, 4), dtype=bool)
        albedo = np.zeros((2, 4, 4, 3), dtype=np.uint8)
        albedo[0, :, :] = (248, 250, 252)  # bright white armor (would be Chrome=3 if non-conservative!)
        albedo[1, :, :] = (85, 107, 47)    # olive drab armor (would be Foliage=8 if non-conservative!)

        mat_noncons = classify_material_ids(occ, albedo, conservative=False)
        self.assertEqual(int(mat_noncons[0, 0, 0]), 3)
        self.assertEqual(int(mat_noncons[1, 0, 0]), 8)

        mat_cons = classify_material_ids(occ, albedo, conservative=True)
        self.assertTrue(np.all(mat_cons == 0), f"Conservative armor misclassified: {np.unique(mat_cons)}")

        # Strict decode_material_map_rgba: exact LUT, raw grayscale <= 15, NO Euclidean fallback!
        mat_rgba = np.zeros((2, 4, 4, 4), dtype=np.uint8)
        mat_rgba[0, 0, 0] = (*MATERIAL_PREVIEW_COLORS_RGB[3], 255)   # exact Polished Chrome
        mat_rgba[0, 0, 1] = (8, 8, 8, 255)                           # raw grayscale index 8 (Foliage)
        mat_rgba[0, 0, 2] = (247, 250, 252, 255)                     # 1-LSB off Chrome -> MUST NOT nearest-match!
        mat_rgba[0, 0, 3] = (16, 16, 16, 255)                        # grayscale > 15 -> MUST stay -1!
        mat_rgba[1, 1, 1] = (*MATERIAL_PREVIEW_COLORS_RGB[13], 255)  # exact Copper / Brass

        ov = decode_material_map_rgba(mat_rgba, occ)
        self.assertEqual(int(ov[0, 0, 0]), 3)
        self.assertEqual(int(ov[0, 0, 1]), 8)
        self.assertEqual(int(ov[0, 0, 2]), -1)
        self.assertEqual(int(ov[0, 0, 3]), -1)
        self.assertEqual(int(ov[1, 1, 1]), 13)

        # Explicit user override beats team & emissive!
        em = np.ones((2, 4, 4), dtype=np.float32)
        tm = np.ones((2, 4, 4), dtype=np.float32)
        final_m = classify_material_ids(occ, albedo, em, tm, user_material_override=ov, conservative=True)
        self.assertEqual(int(final_m[0, 0, 0]), 3)
        self.assertEqual(int(final_m[0, 0, 1]), 8)
        self.assertEqual(int(final_m[1, 1, 1]), 13)
        self.assertEqual(int(final_m[0, 0, 2]), 15)  # unspecified fell back to emissive=15

    def test_02_png_material_sidecar_and_conservative_import(self) -> None:
        """slice_importer loads *_material.png sidecar and protects white/olive armor."""
        with tempfile.TemporaryDirectory(prefix="g20_sidecar_") as td:
            root = Path(td)
            # 2 slices of 6x6 (Z=2, D=6, W=6)
            col = np.zeros((6, 12, 4), dtype=np.uint8)
            col[1:5, 1:5] = (245, 248, 250, 255)       # z=0 bright white
            col[1:5, 6 + 1 : 6 + 5] = (85, 107, 47, 255)  # z=1 olive armor
            Image.fromarray(col, mode="RGBA").save(root / "armor.png")

            mat = np.zeros((6, 12, 4), dtype=np.uint8)
            mat[2, 2] = (*MATERIAL_PREVIEW_COLORS_RGB[2], 255)      # Brushed Metal on (z=0,y=2,x=2)
            mat[3, 6 + 3] = (*MATERIAL_PREVIEW_COLORS_RGB[4], 255)  # Glass on (z=1,y=3,x=3)
            Image.fromarray(mat, mode="RGBA").save(root / "armor_material.png")

            blob, _ = import_slices_to_vsvox(root / "armor.png", ao_strength=0.0)
            dec = decode_vsvox(blob)
            p0 = dec["parts"][0]
            # Look up material_ids from SkinTable1
            sc = p0["skin_coords"]
            if sc is None:
                sc = np.argwhere(extract_skin_mask(p0["occ"]))
            mat_by_zyx = {tuple(map(int, c)): int((p0["skin_tex1_rgba"][i, 3] >> 4) & 0xF) for i, c in enumerate(sc)}
            # `slice_importer.py` preserves full 6x6x2 slice grid -> coordinates stay (0, 2, 2) & (1, 3, 3)
            self.assertEqual(mat_by_zyx[(0, 2, 2)], 2)
            self.assertEqual(mat_by_zyx[(1, 3, 3)], 4)
            self.assertEqual(mat_by_zyx[(0, 1, 1)], 0)  # bright white stayed Matte Armor (0)
            self.assertEqual(mat_by_zyx[(1, 1, 1)], 0)  # olive stayed Matte Armor (0)

    def test_03_rgba_multi_group_hidden_draft_opacity_y_axis_pivot_and_team(self) -> None:
        """32-bit RGBA: hidden draft group=0 voxels, opacity multiply, un-flipped Y, @pivot, #1e3a8a team=1.0."""
        # 4 slices of 8x8 -> 32x8 canvas, 2 frames (frame 1 uses Linked Cel!)
        W, D, Z = 8, 8, 4
        # Layers:
        # 0: DraftGroup (hidden flags=0, child_level=0)
        # 1:   draft_sketch (flags=1, child_level=1) -> MUST produce 0 voxels!
        # 2: VisibleGroup (flags=1, child_level=0, opacity=255)
        # 3:   hull_color (flags=1, child_level=1, opacity=255)
        # 4:   @team (flags=1, child_level=1, opacity=255)
        # 5:   @emissive (flags=1, child_level=1, opacity=128) -> * cel opacity 128 -> ~0.25!
        # 6:   @material (flags=1, child_level=1, opacity=255)
        # 7:   @pivot (flags=1, child_level=1, opacity=255)
        layers = [
            {"name": "DraftGroup", "flags": 0, "layer_type": LAYER_TYPE_GROUP, "child_level": 0},
            {"name": "draft_sketch", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
            {"name": "VisibleGroup", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_GROUP, "child_level": 0},
            {"name": "hull_color", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
            {"name": "@team", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
            {"name": "@emissive", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1, "opacity": 128},
            {"name": "@material", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
            {"name": "@pivot", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
        ]

        # Draft sketch tries to paint slice 3 at (x=0,y=0) — MUST be ignored!
        draft_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        draft_px[0:2, 3 * W : 3 * W + 2] = (255, 0, 255, 255)

        # Hull occupies z=[0..2], row_y=[1..4] (un-flipped Y!), col_x=[2..6]
        # Notice row_y=1 is distinct color (200, 50, 50), row_y=3 is (50, 200, 50) to verify zero Y-flip!
        hull_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        for z in range(3):
            hull_px[1:4, z * W + 2 : z * W + 6] = (240, 240, 240, 255)
            hull_px[1, z * W + 2] = (200, 40, 40, 255)  # y=1 in canvas -> y_local=0 after crop!

        # Saturated team blue #1e3a8a (30, 58, 138) at alpha=255 on skin voxel (z=1, row_y=1, col_x=3 -> local (1,0,1)) MUST decode team_w == 1.0!
        team_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        team_px[1, 1 * W + 3] = (0x1E, 0x3A, 0x8A, 255)

        # Emissive with cel opacity=128 & layer opacity=128 -> effective opacity ~ 0.25 (em4 ~ 4)
        em_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        em_px[2, 2 * W + 4] = (255, 200, 80, 255)

        # Material override on z=0, row_y=2, col_x=3 -> Polished Chrome (3)
        mat_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        mat_px[2, 0 * W + 3] = (*MATERIAL_PREVIEW_COLORS_RGB[3], 255)

        # Pivot pixel on slice z=2 at (col_x=4, row_y=2) -> local (4-2, 2-1, 2-0) = (2.0, 1.0, 2.0)!
        piv_px = np.zeros((D, Z * W, 4), dtype=np.uint8)
        piv_px[2, 2 * W + 4] = (255, 0, 0, 255)

        cels_f0 = [
            {"layer_idx": 1, "cel_type": CEL_TYPE_RAW, "pixels": draft_px},
            {"layer_idx": 3, "cel_type": CEL_TYPE_COMPRESSED, "pixels": hull_px},
            {"layer_idx": 4, "cel_type": CEL_TYPE_COMPRESSED, "pixels": team_px},
            {"layer_idx": 5, "cel_type": CEL_TYPE_COMPRESSED, "pixels": em_px, "opacity": 128},
            {"layer_idx": 6, "cel_type": CEL_TYPE_COMPRESSED, "pixels": mat_px},
            {"layer_idx": 7, "cel_type": CEL_TYPE_COMPRESSED, "pixels": piv_px},
        ]
        cels_f1 = [
            {"layer_idx": idx, "cel_type": CEL_TYPE_LINKED, "linked_frame": 0}
            for idx in (1, 3, 4, 5, 6, 7)
        ]

        ase_bytes = _build_custom_aseprite(
            width=Z * W,
            height=D,
            color_depth=32,
            num_frames=2,
            layers=layers,
            cels_per_frame=[cels_f0, cels_f1],
            tags=[{"id": "stand", "start": 0, "count": 2}],
            grid_w=W,
            grid_h=D,
        )

        with tempfile.TemporaryDirectory(prefix="g20_rgba_") as td:
            p = Path(td) / "unit.aseprite"
            p.write_bytes(ase_bytes)
            vs_bytes, info = import_aseprite_to_vsvox(p, ao_strength=0.0)
            dec = decode_vsvox(vs_bytes)
            p0 = dec["parts"][0]

            # Hidden draft group produced 0 voxels: occ shape is (3, 3, 4) -> 36 voxels, NOT slice 3!
            self.assertEqual(p0["grid_size"], (4, 3, 3))
            self.assertEqual(int(p0["occ"].sum()), 36)
            self.assertEqual(p0["frame_count"], 2)  # linked cel carried into frame 1!
            self.assertEqual(dec["clips"][0]["id"], "stand")
            self.assertEqual(dec["clips"][0]["count"], 2)

            # Pivot reconstructed from @pivot slice z=2 -> (2.0, 1.0, 2.0)
            self.assertAlmostEqual(p0["pivot_xyz"][0], 2.0, places=4)
            self.assertAlmostEqual(p0["pivot_xyz"][1], 1.0, places=4)
            self.assertAlmostEqual(p0["pivot_xyz"][2], 2.0, places=4)

            # Verify un-flipped Y & skin attributes
            sc = np.argwhere(extract_skin_mask(p0["occ"]))
            idx_map = {tuple(map(int, c)): i for i, c in enumerate(sc)}
            # (z=0, y=0, x=0) came from row_y=1, col_x=2 -> RGB (200, 40, 40)
            self.assertEqual(tuple(map(int, p0["skin_tex0_rgb"][idx_map[(0, 0, 0)]])), (200, 40, 40))

            # (z=1, y=0, x=1) came from (z=1, row_y=1, col_x=3) -> #1e3a8a team_w == 1.0 (tm4 == 15)
            tm4 = (int(p0["skin_tex1_rgba"][idx_map[(1, 0, 1)], 2]) >> 4) & 0xF
            self.assertEqual(tm4, 15, f"Expected #1e3a8a alpha=255 -> tm4=15, got {tm4}")

            # (z=2, y=1, x=2) came from (z=2, row_y=2, col_x=4) -> layer(128)*cel(128) ~ 0.25 (em4 in 3..4)
            em4 = int(p0["skin_tex1_rgba"][idx_map[(2, 1, 2)], 2]) & 0xF
            self.assertIn(em4, (3, 4), f"Expected multiplied opacity em4 in 3..4, got {em4}")

            # (z=0, y=1, x=1) came from (z=0, row_y=2, col_x=3) -> explicit Chrome (3)
            mat4 = (int(p0["skin_tex1_rgba"][idx_map[(0, 1, 1)], 3]) >> 4) & 0xF
            self.assertEqual(mat4, 3)

    def test_04_indexed_8bit_grayscale_4bit_team_and_emissive(self) -> None:
        """8-bit Indexed (0x2019 Palette + transparent index 0) decodes 4-bit grayscale @team/@emissive."""
        W, D, Z = 6, 6, 2
        # Palette: 0=transparent, 1=white armor, 2=gray(136 -> 8/15), 3=white(255 -> 15/15), 4=gray(51 -> 3/15)
        palette = [(0, 0, 0, 0)] * 256
        palette[1] = (240, 240, 240, 255)
        palette[2] = (136, 136, 136, 255)
        palette[3] = (255, 255, 255, 255)
        palette[4] = (51, 51, 51, 255)

        layers = [
            {"name": "color", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 0},
            {"name": "@team", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 0},
            {"name": "@emissive", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 0},
        ]
        col_idx = np.zeros((D, Z * W), dtype=np.uint8)
        col_idx[1:5, 1:5] = 1
        col_idx[1:5, W + 1 : W + 5] = 1

        tm_idx = np.zeros((D, Z * W), dtype=np.uint8)
        tm_idx[1, 1] = 2  # 136/255 -> 8
        tm_idx[1, 2] = 3  # 255/255 -> 15

        em_idx = np.zeros((D, Z * W), dtype=np.uint8)
        em_idx[2, W + 2] = 4  # 51/255 -> 3

        ase_bytes = _build_custom_aseprite(
            width=Z * W,
            height=D,
            color_depth=8,
            num_frames=1,
            layers=layers,
            cels_per_frame=[[
                {"layer_idx": 0, "cel_type": CEL_TYPE_COMPRESSED, "pixels": col_idx},
                {"layer_idx": 1, "cel_type": CEL_TYPE_COMPRESSED, "pixels": tm_idx},
                {"layer_idx": 2, "cel_type": CEL_TYPE_COMPRESSED, "pixels": em_idx},
            ]],
            palette=palette,
            transparent_index=0,
            grid_w=W,
            grid_h=D,
        )

        with tempfile.TemporaryDirectory(prefix="g20_idx8_") as td:
            p = Path(td) / "idx.aseprite"
            p.write_bytes(ase_bytes)
            vs_bytes, _ = import_aseprite_to_vsvox(p, ao_strength=0.0)
            dec = decode_vsvox(vs_bytes)
            p0 = dec["parts"][0]
            self.assertEqual(p0["grid_size"], (4, 4, 2))
            sc = np.argwhere(extract_skin_mask(p0["occ"]))
            idx_map = {tuple(map(int, c)): i for i, c in enumerate(sc)}

            self.assertEqual((int(p0["skin_tex1_rgba"][idx_map[(0, 0, 0)], 2]) >> 4) & 0xF, 8)
            self.assertEqual((int(p0["skin_tex1_rgba"][idx_map[(0, 0, 1)], 2]) >> 4) & 0xF, 15)
            self.assertEqual(int(p0["skin_tex1_rgba"][idx_map[(1, 1, 1)], 2]) & 0xF, 3)

    def test_05_real_gunship_and_mech_walker_roundtrip_plus_edits(self) -> None:
        """Full round-trip on REAL gunship.vsvox & mech_walker.vsvox + backdrop@0 + armor+2 + tag edit."""
        assets_dir = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
        gunship_path = assets_dir / "gunship.vsvox"
        mech_path = assets_dir / "mech_walker.vsvox"

        orig_gun = decode_vsvox(gunship_path.read_bytes())
        orig_mech = decode_vsvox(mech_path.read_bytes())

        with tempfile.TemporaryDirectory(prefix="g20_roundtrip_") as td:
            root = Path(td)

            # ---- Part A: Gunship CLI export -> CLI import-slices --watch-once -> exact round-trip ----
            gun_ase = root / "gunship.aseprite"
            res_exp = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "export-aseprite", str(gunship_path), "-o", str(gun_ase)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res_exp.returncode, 0, msg=res_exp.stderr + res_exp.stdout)

            gun_out = root / "gun_out"
            res_imp = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "import-slices", str(gun_ase), "--out", str(gun_out), "--watch-once"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res_imp.returncode, 0, msg=res_imp.stderr + res_imp.stdout)
            rt_gun = decode_vsvox((gun_out / "gunship.vsvox").read_bytes())

            self.assertEqual(rt_gun["has_true_underside"], orig_gun["has_true_underside"])
            self.assertEqual(rt_gun["sockets"], orig_gun["sockets"])
            for op, rp in zip(orig_gun["parts"], rt_gun["parts"]):
                self.assertEqual(rp["id"], op["id"])
                self.assertEqual(rp["parent_idx"], op["parent_idx"])
                self.assertEqual(int(rp["occ"].sum()), int(op["occ"].sum()), f"{op['id']} lost interior/occ voxels!")
                self.assertEqual(rp["motion"], op["motion"])
                self.assertAlmostEqual(rp["base_yaw_deg"], op["base_yaw_deg"], places=5)
                self.assertEqual(rp["caster_layer_default"], op["caster_layer_default"])
                self.assertEqual(rp["recoil"], op["recoil"])
                # Zero AO^2: skin RGB preserved bit-for-bit when re-imported!
                self.assertTrue(
                    np.array_equal(rp["skin_tex0_rgb"], op["skin_tex0_rgb"]),
                    f"{op['id']} skin_tex0_rgb drifted (AO^2 check failed!)",
                )

            # ---- Part B: Gunship mutation: insert dummy backdrop at index 0 before @meta + expand left armor +2 ----
            doc_gun = read_aseprite(gun_ase)
            meta_layer = next(l for l in doc_gun.layers if l.name == "@meta")
            meta_info = json.loads(meta_layer.user_data_text)
            hull_meta = next(pm for pm in meta_info["parts"] if pm["id"] == "gunship-hull")
            hull_x0_exp = int(hull_meta["origin_canvas_i"][0])  # 3
            W_u, D_u = int(meta_info["slice_size"][0]), int(meta_info["slice_size"][1])

            # Locate gunship-hull color layer and expand left armor by 2 voxels (`x = 2, 3` in slice z=2)
            hull_grp = next(l for l in doc_gun.layers if l.name == "gunship-hull")
            hull_col_idx = next(
                l.index for l in doc_gun.layers if l.parent_index == hull_grp.index and l.name == "color"
            )
            # Reconstruct modified aseprite with dummy backdrop layer at index 0 + hidden draft group!
            new_layers = [
                {"name": "dummy_backdrop_idx0", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 0},
                {"name": "hidden_draft_grp", "flags": 0, "layer_type": LAYER_TYPE_GROUP, "child_level": 0},
                {"name": "hidden_draft_paint", "flags": LAYER_FLAG_VISIBLE, "layer_type": LAYER_TYPE_NORMAL, "child_level": 1},
            ]
            idx_shift = 3
            for lyr in doc_gun.layers:
                new_layers.append(
                    {
                        "name": lyr.name,
                        "flags": lyr.flags,
                        "layer_type": lyr.layer_type,
                        "child_level": lyr.child_level,
                        "opacity": lyr.opacity,
                        "user_data": lyr.user_data_text,
                    }
                )

            from engine.aseprite_importer import _rasterize_layer_frame_rgba

            new_cels_f0: list[dict] = []
            # Paint loud pixels into dummy backdrop & hidden draft -> MUST NOT enter gunship parts!
            dummy_px = np.full((doc_gun.height, doc_gun.width, 4), (255, 0, 255, 255), dtype=np.uint8)
            new_cels_f0.append({"layer_idx": 0, "cel_type": CEL_TYPE_COMPRESSED, "pixels": dummy_px})
            new_cels_f0.append({"layer_idx": 2, "cel_type": CEL_TYPE_COMPRESSED, "pixels": dummy_px})

            for lyr in doc_gun.layers:
                if lyr.layer_type != LAYER_TYPE_NORMAL or lyr.name == "@meta":
                    continue
                rgba_2d = _rasterize_layer_frame_rgba(doc_gun, 0, lyr)
                if lyr.index == hull_col_idx:
                    # Expand left armor by 2 voxels (`x = 2, 3` where previously x_occ started at 4!)
                    rgba_2d[18, 2 * W_u + 2 : 2 * W_u + 4] = (180, 190, 200, 255)
                if np.any(rgba_2d[..., 3] > 0):
                    new_cels_f0.append({"layer_idx": lyr.index + idx_shift, "cel_type": CEL_TYPE_COMPRESSED, "pixels": rgba_2d})

            edited_gun_ase = root / "gunship_edited.aseprite"
            edited_gun_ase.write_bytes(
                _build_custom_aseprite(
                    width=doc_gun.width,
                    height=doc_gun.height,
                    color_depth=32,
                    num_frames=1,
                    layers=new_layers,
                    cels_per_frame=[new_cels_f0],
                    grid_w=W_u,
                    grid_h=D_u,
                )
            )
            ed_gun_bytes, _ = import_aseprite_to_vsvox(edited_gun_ase)
            ed_gun = decode_vsvox(ed_gun_bytes)
            ed_hull = ed_gun["parts"][0]
            # Unmodified hull x_occ started at 4 (`x0_unmod=4`, pivot_x=11.0 -> canvas x=15.0).
            # After +2 left armor expansion (`x'_0=2`), grid width grew by +2 and pivot_x MUST be 13.0 (canvas x=2+13.0=15.0 -> 0.0000 shift)!
            rt_hull = rt_gun["parts"][0]
            self.assertEqual(ed_hull["grid_size"][0], rt_hull["grid_size"][0] + 2)
            self.assertAlmostEqual(ed_hull["pivot_xyz"][0], rt_hull["pivot_xyz"][0] + 2.0, places=5)
            self.assertEqual(int(ed_hull["occ"].sum()), int(rt_hull["occ"].sum()) + 2)
            self.assertEqual(int(ed_gun["parts"][1]["occ"].sum()), int(orig_gun["parts"][1]["occ"].sum()))
            self.assertAlmostEqual(hull_x0_exp + float(hull_meta["pivot_xyz"][0]) - (2.0 + ed_hull["pivot_xyz"][0]), 0.0, places=5)

            # ---- Part C: Mech Walker export -> verify Linked Cels + exact round-trip + Frame-0 Tag edit override ----
            mech_ase = root / "mech_walker.aseprite"
            export_vsvox_to_aseprite(mech_path, mech_ase)
            doc_mech = read_aseprite(mech_ase)

            # Verify static mech-torso has Linked Cels (`cel_type == 1 -> frame 0`) on frames 1..5 AND decodes cleanly!
            torso_grp = next(l for l in doc_mech.layers if l.name == "mech-torso")
            torso_col_idx = next(
                l.index for l in doc_mech.layers if l.parent_index == torso_grp.index and l.name == "color"
            )
            torso_f0_rgba = _rasterize_layer_frame_rgba(doc_mech, 0, doc_mech.layers[torso_col_idx])
            for fi in range(1, 6):
                cel_fi = doc_mech.cels[fi].get(torso_col_idx)
                self.assertIsNotNone(cel_fi, f"mech-torso missing cel on frame {fi}")
                self.assertEqual(cel_fi.cel_type, CEL_TYPE_LINKED)
                self.assertEqual(cel_fi.linked_frame, 0)
                torso_fi_rgba = _rasterize_layer_frame_rgba(doc_mech, fi, doc_mech.layers[torso_col_idx])
                self.assertTrue(np.array_equal(torso_fi_rgba, torso_f0_rgba))

            rt_mech_bytes, _ = import_aseprite_to_vsvox(mech_ase)
            rt_mech = decode_vsvox(rt_mech_bytes)

            self.assertEqual(rt_mech["has_true_underside"], orig_mech["has_true_underside"])
            self.assertEqual(rt_mech["sockets"], orig_mech["sockets"])
            self.assertEqual(rt_mech["clips"], orig_mech["clips"])
            self.assertEqual(len(rt_mech["attach_deltas"]), len(orig_mech["attach_deltas"]))
            for oa, ra in zip(orig_mech["attach_deltas"], rt_mech["attach_deltas"]):
                self.assertEqual(ra["part_idx"], oa["part_idx"])
                self.assertEqual(ra["parent_frame_idx"], oa["parent_frame_idx"])
                self.assertEqual(ra["delta_xyz"], oa["delta_xyz"])

            # Verify exact mech-torso attach_xyz.z == 12.5, pivot_xyz.z == 0.0, mech-gun-0 pivot_xyz == [2, 2, 2]
            self.assertEqual(rt_mech["parts"][0]["frame_count"], 6)
            self.assertEqual(rt_mech["parts"][1]["frame_count"], 1)  # static mech-torso factorized via Linked Cels
            self.assertEqual(rt_mech["parts"][2]["frame_count"], 1)
            self.assertAlmostEqual(rt_mech["parts"][1]["attach_xyz"][2], 12.5, places=5)
            self.assertAlmostEqual(rt_mech["parts"][1]["pivot_xyz"][2], 0.0, places=5)
            self.assertEqual(list(rt_mech["parts"][2]["pivot_xyz"]), [2.0, 2.0, 2.0])

            for op, rp in zip(orig_mech["parts"], rt_mech["parts"]):
                self.assertEqual(int(rp["occ"].sum()), int(op["occ"].sum()), f"{op['id']} occ mismatch!")
                self.assertTrue(np.array_equal(rp["skin_tex0_rgb"], op["skin_tex0_rgb"]), f"{op['id']} AO^2 check failed!")
                self.assertEqual(rp["recoil"], op["recoil"])

            # Frame-0 0x2018 Tags edit override: edit walk tag -> frames 0..3 & add "dash" tag -> frames 4..5
            tag_layers = [
                {
                    "name": l.name,
                    "flags": l.flags,
                    "layer_type": l.layer_type,
                    "child_level": l.child_level,
                    "opacity": l.opacity,
                    "user_data": l.user_data_text,
                }
                for l in doc_mech.layers
            ]
            tag_cels: list[list[dict]] = []
            for fi in range(doc_mech.num_frames):
                fc_list = []
                for l_idx, cel in doc_mech.cels[fi].items():
                    if cel.cel_type == CEL_TYPE_LINKED:
                        fc_list.append({"layer_idx": l_idx, "cel_type": CEL_TYPE_LINKED, "linked_frame": cel.linked_frame, "opacity": cel.opacity})
                    else:
                        px = np.frombuffer(cel.raw_pixels, dtype=np.uint8).reshape((cel.height, cel.width, 4))
                        fc_list.append({"layer_idx": l_idx, "cel_type": CEL_TYPE_COMPRESSED, "x": cel.x_pos, "y": cel.y_pos, "opacity": cel.opacity, "pixels": px})
                tag_cels.append(fc_list)

            mech_tag_ase = root / "mech_tag_edited.aseprite"
            mech_tag_ase.write_bytes(
                _build_custom_aseprite(
                    width=doc_mech.width,
                    height=doc_mech.height,
                    color_depth=32,
                    num_frames=doc_mech.num_frames,
                    layers=tag_layers,
                    cels_per_frame=tag_cels,
                    tags=[
                        {"id": "walk", "start": 0, "count": 4},
                        {"id": "dash", "start": 4, "count": 2},
                    ],
                    grid_w=doc_mech.grid_w,
                    grid_h=doc_mech.grid_h,
                )
            )
            tag_dec = decode_vsvox(import_aseprite_to_vsvox(mech_tag_ase)[0])
            self.assertEqual(
                [(c["id"], c["start"], c["count"]) for c in tag_dec["clips"]],
                [("walk", 0, 4), ("dash", 4, 2)],
            )
            # fps/shadow_stride preserved from @meta clip_props for "walk"
            self.assertAlmostEqual(tag_dec["clips"][0]["fps"], 10.0, places=4)
            self.assertEqual(tag_dec["clips"][0]["shadow_stride"], 2)

            # ---- Part D: Synthetic socket_deltas round-trip via export-aseprite -> import-slices ----
            Z_s, D_s, W_s = 4, 4, 4
            occ_s = np.ones((Z_s, D_s, W_s), dtype=bool)
            alb_s = np.full((Z_s, D_s, W_s, 3), 160, dtype=np.uint8)
            nrm_s = np.zeros((Z_s, D_s, W_s, 3), dtype=np.float32)
            nrm_s[..., 2] = 1.0
            zf_s = np.zeros((Z_s, D_s, W_s), dtype=np.float32)
            sd_part = VsvoxPartData(
                part_id="drone",
                parent_idx=-1,
                occ=occ_s,
                albedo_ao_rgb=alb_s,
                normals=nrm_s,
                team_mask=zf_s,
                emissive_mask=zf_s,
                pivot_xyz=(2.0, 2.0, 0.0),
                extra_frames=[VsvoxFrameData(occ=occ_s, albedo_ao_rgb=alb_s, normals=nrm_s, team_mask=zf_s, emissive_mask=zf_s)],
            )
            sd_vsvox = root / "sd.vsvox"
            sd_bytes = encode_vsvox(
                [sd_part],
                canonical_size=(W_s, D_s, Z_s),
                sockets=[{"id": "muz", "parent_id": "drone", "kind": "muzzle", "local_offset_px": [0.0, 2.0], "local_z_px": 2.0}],
                clips=[{"id": "pulse", "start": 0, "count": 2, "fps": 6.0, "loop": True, "shadow_stride": 1}],
                socket_deltas=[{"socket_idx": 0, "frame_idx": 1, "delta_offset_px": [1.0, -0.5], "delta_z_px": 0.25, "delta_yaw_deg": 15.0}],
            )
            write_vsvox_file(sd_vsvox, sd_bytes)
            sd_ase = root / "sd.aseprite"
            export_vsvox_to_aseprite(sd_vsvox, sd_ase)
            sd_rt = decode_vsvox(import_aseprite_to_vsvox(sd_ase)[0])
            self.assertEqual(len(sd_rt["socket_deltas"]), 1)
            self.assertAlmostEqual(sd_rt["socket_deltas"][0]["delta_z_px"], 0.25, places=5)
            self.assertAlmostEqual(sd_rt["socket_deltas"][0]["delta_yaw_deg"], 15.0, places=4)


if __name__ == "__main__":
    unittest.main()
