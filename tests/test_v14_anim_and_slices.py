"""Stage 1 (v1.4.0) Automated Tests:
- VSVX v1 + TLV ("ANIM") container, ext_offset/ext_count, CHUNK_CRITICAL reject vs ADVISORY skip
- Tight per-frame `frame_bounds[f]`, isolated per-frame L∞ DF, unified RG8/RGBA8 promotion, Z*F<=2048
- Path A / Aseprite / Pixelorama `import-slices` Modes A/B/C, z-order, Zero-AO^2, union box & CLI
- `vscsg/1 + clips` side-split (no Bunny-Hop), rotated-8-corners union box, 26-conn `(z-1, y+1)` guard,
  Hip Bobbing Attach Deltas (`delta(frame 0) === 0`), and reference `trooper.vsvox` + `mech_walker.vsvox`.
"""

from __future__ import annotations

import io
import json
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

from engine.csg_voxel import compile_csg_spec, compiled_csg_to_vsvox_bytes, label_connected_components_3d
from engine.distance_field import RG8_MAX_SKIN_VOXELS
from engine.slice_importer import import_slices_to_vsvox
from engine.vsvox import (
    CHUNK_CRITICAL,
    FLAG_HAS_EXT_CHUNKS,
    VsvoxFrameData,
    VsvoxPartData,
    build_vsvox_manifest,
    decode_vsvox,
    encode_vsvox,
    resolve_clip_frame,
)


class TestV14AnimAndSlices(unittest.TestCase):
    def test_01_tlv_anim_roundtrip_critical_advisory_and_isolated_df(self) -> None:
        """TLV roundtrip, CHUNK_CRITICAL strict reject, ADVISORY skip, tight frame_bounds & isolated per-frame DF."""
        Z, D, W = 10, 8, 8
        occ0 = np.zeros((Z, D, W), dtype=bool)
        occ0[0:4, 2:6, 2:6] = True
        occ1 = np.zeros((Z, D, W), dtype=bool)
        occ1[6:10, 1:7, 1:7] = True

        alb0 = np.full((Z, D, W, 3), 180, dtype=np.uint8)
        alb1 = np.full((Z, D, W, 3), 90, dtype=np.uint8)
        norms = np.zeros((Z, D, W, 3), dtype=np.float32)
        norms[..., 2] = 1.0
        zero_f = np.zeros((Z, D, W), dtype=np.float32)

        part = VsvoxPartData(
            part_id="hero",
            parent_idx=-1,
            occ=occ0,
            albedo_ao_rgb=alb0,
            normals=norms,
            team_mask=zero_f,
            emissive_mask=zero_f,
            pivot_xyz=(4.0, 4.0, 0.0),
            extra_frames=[
                VsvoxFrameData(occ=occ1, albedo_ao_rgb=alb1, normals=norms, team_mask=zero_f, emissive_mask=zero_f)
            ],
        )

        # 1. Valid ANIM + unknown ADVISORY chunk -> succeeds and records skipped advisory tag!
        payload = encode_vsvox(
            [part],
            canonical_size=(W, D, Z),
            precompute_df="on",
            clips=[{"id": "step", "start": 0, "count": 2, "fps": 10.0, "loop": True, "shadow_stride": 2}],
            socket_deltas=[{"socket_idx": 0, "frame_idx": 1, "delta_offset_px": [1.5, -2.0], "delta_z_px": 3.0, "delta_yaw_deg": 5.0}],
            attach_deltas=[
                {"part_idx": 1, "parent_frame_idx": 0, "delta_xyz": [0.0, 0.0, 99.0]},  # frame 0 MUST be stripped!
                {"part_idx": 1, "parent_frame_idx": 1, "delta_xyz": [0.0, 0.0, 2.0]},
            ],
            extra_chunks=[(b"TEST", 0, b"advisory-bytes")],
        )
        dec = decode_vsvox(payload)
        self.assertTrue(dec["has_ext_chunks"])
        self.assertEqual(dec["unknown_advisory_chunks"], ["TEST"])
        p0 = dec["parts"][0]
        self.assertEqual(p0["frame_count"], 2)
        self.assertEqual(p0["frame_bounds"][0], (2, 2, 0, 6, 6, 4))
        self.assertEqual(p0["frame_bounds"][1], (1, 1, 6, 7, 7, 10))
        self.assertEqual(p0["gpu_grid_stacked"].shape, (2 * Z, D, W, 2))
        self.assertEqual(len(dec["attach_deltas"]), 1)  # frame 0 delta stripped cleanly!
        self.assertEqual(dec["attach_deltas"][0]["parent_frame_idx"], 1)
        self.assertAlmostEqual(dec["attach_deltas"][0]["delta_xyz"][2], 2.0, places=5)

        # Verify DF isolation: top of frame 0 (z=9) is >= 6 away from frame 0 solid [0..3], NOT leaking to frame 1 [6..9]!
        self.assertGreaterEqual(int(p0["df_u8"][9, 4, 4]), 6)
        self.assertGreaterEqual(int(p0["extra_frames"][0]["df_u8"][0, 4, 4]), 6)

        # Verify resolve_clip_frame Lockstep (+1e-6)
        self.assertEqual(resolve_clip_frame(dec["clips"], "step", 0.1, 2), (1, 2))
        self.assertEqual(resolve_clip_frame(dec["clips"], "step", 0.2, 2), (0, 2))

        # 2. Unknown CRITICAL chunk -> MUST raise ValueError immediately!
        crit_payload = encode_vsvox(
            [part],
            canonical_size=(W, D, Z),
            precompute_df="on",
            extra_chunks=[(b"BRCK", CHUNK_CRITICAL, b"future-bricks")],
        )
        with self.assertRaises(ValueError):
            decode_vsvox(crit_payload)

        # 3. Static v1 file has NO FLAG_HAS_EXT_CHUNKS and 0 ext_offset/ext_count!
        static_part = VsvoxPartData(
            part_id="box", parent_idx=-1, occ=occ0, albedo_ao_rgb=alb0, normals=norms, team_mask=zero_f, emissive_mask=zero_f
        )
        static_bytes = encode_vsvox([static_part], canonical_size=(W, D, Z), precompute_df="on")
        sdec = decode_vsvox(static_bytes)
        self.assertFalse(sdec["has_ext_chunks"])
        self.assertEqual(sdec["flags"] & FLAG_HAS_EXT_CHUNKS, 0)

    def test_02_rgba8_promotion_across_frames_and_z_limit(self) -> None:
        """If sum(skin_count_k) > 65,279 across frames, ALL frames including frame 0 promote to RGBA8 uniformly."""
        # Construct a 3D checkerboard where EVERY solid voxel is a skin voxel (~16,384/frame x 5 frames = 81,920 > 65,279!)
        Z, D, W = 32, 32, 32
        zz, yy, xx = np.indices((Z, D, W))
        occ = ((zz + yy + xx) & 1) == 0  # exactly 16,384 isolated skin voxels per frame!
        alb = np.full((Z, D, W, 3), 128, dtype=np.uint8)
        norms = np.zeros((Z, D, W, 3), dtype=np.float32)
        norms[..., 2] = 1.0
        zf = np.zeros((Z, D, W), dtype=np.float32)
        ef = [VsvoxFrameData(occ=occ, albedo_ao_rgb=alb, normals=norms, team_mask=zf, emissive_mask=zf) for _ in range(4)]
        part = VsvoxPartData(
            part_id="dense_anim", parent_idx=-1, occ=occ, albedo_ao_rgb=alb, normals=norms, team_mask=zf, emissive_mask=zf, extra_frames=ef
        )
        raw = encode_vsvox([part], canonical_size=(W, D, Z), precompute_df="on")
        dec = decode_vsvox(raw)
        p0 = dec["parts"][0]
        self.assertGreater(p0["total_skin_count"], RG8_MAX_SKIN_VOXELS)
        self.assertEqual(p0["grid_mode"], 1)  # Unified RGBA8 across ALL frames!
        self.assertEqual(p0["gpu_grid_stacked"].shape, (5 * Z, D, W, 4))

    def test_03_import_slices_modes_and_cli_roundtrip(self) -> None:
        """Test Mode B (raw PNG strip + top-to-bottom), Mode C (named clips dir), Mode A (Path A metadata.json), and CLI."""
        with tempfile.TemporaryDirectory(prefix="v14_slices_test_") as td:
            root = Path(td)
            # Mode B: 1-frame 8x8x6 horizontal strip with distinct top vs bottom colors
            strip = np.zeros((8, 6 * 8, 4), dtype=np.uint8)
            for z in range(6):
                c_val = 40 + z * 35
                strip[2:6, z * 8 + 2 : z * 8 + 6, :3] = [c_val, 120, 200]
                strip[2:6, z * 8 + 2 : z * 8 + 6, 3] = 255
            p_strip = root / "crate.png"
            Image.fromarray(strip, mode="RGBA").save(p_strip)

            b_bot, _ = import_slices_to_vsvox(p_strip, z_order="bottom-to-top", ao_strength=0.0)
            b_top, _ = import_slices_to_vsvox(p_strip, z_order="top-to-bottom", ao_strength=0.0)
            d_bot, d_top = decode_vsvox(b_bot), decode_vsvox(b_top)
            # Top-to-bottom reverses Z colors cleanly!
            self.assertLess(int(d_bot["parts"][0]["skin_tex0_rgb"][0, 0]), int(d_top["parts"][0]["skin_tex0_rgb"][0, 0]))

            # Mode C: named clips dir with differing sizes (tall idle 8x8x10 vs wide prone die 12x12x4) -> union box!
            cdir = root / "clips_unit"
            cdir.mkdir()
            idle_img = np.zeros((2 * 8, 10 * 8, 4), dtype=np.uint8)
            idle_img[:, :, :] = 0
            for f in range(2):
                for z in range(10):
                    idle_img[f * 8 + 2 : f * 8 + 6, z * 8 + 2 : z * 8 + 6] = [140, 160, 180, 255]
            Image.fromarray(idle_img, mode="RGBA").save(cdir / "idle.png")

            die_img = np.zeros((2 * 12, 4 * 12, 4), dtype=np.uint8)
            for f in range(2):
                for z in range(4):
                    die_img[f * 12 + 2 : f * 12 + 10, z * 12 + 2 : z * 12 + 10] = [110, 110, 120, 255]
            Image.fromarray(die_img, mode="RGBA").save(cdir / "die.png")

            out_cli = root / "out_cli"
            res = subprocess.run(
                [sys.executable, str(REPO_ROOT / "cli.py"), "import-slices", str(cdir), "--out", str(out_cli), "--frames", "2"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, msg=res.stderr + res.stdout)
            vs_file = out_cli / "clips_unit.vsvox"
            self.assertTrue(vs_file.is_file())
            man = json.loads((out_cli / "clips_unit.vsvox.json").read_text(encoding="utf-8"))
            self.assertEqual(man["clip_ids"], ["idle", "die"])
            self.assertEqual(man["parts"][0]["frame_count"], 4)
            self.assertEqual(man["parts"][0]["grid_size"], [12, 12, 10])

            # Mode A: Path A metadata.json bundle
            pa_dir = root / "path_a_bundle"
            pa_dir.mkdir()
            Image.fromarray(strip, mode="RGBA").save(pa_dir / "hull_color.png")
            meta_a = {
                "schema_version": "3.0",
                "working_size": [8, 8],
                "world_dz_per_slice": 1.0,
                "parts": [
                    {
                        "id": "hull",
                        "slice_w": 8,
                        "slice_h": 8,
                        "slice_count": 6,
                        "slices_per_frame": 6,
                        "frame_count": 1,
                        "pivot_xy": [4.0, 4.0],
                        "atlas": {"cols": 6, "rows": 1, "origin_x": 0, "origin_y": 0, "stride_x": 8, "stride_y": 8},
                        "maps": {"color": "hull_color.png"},
                    }
                ],
                "sockets": [],
            }
            (pa_dir / "metadata.json").write_text(json.dumps(meta_a), encoding="utf-8")
            pa_bytes, pa_info = import_slices_to_vsvox(pa_dir)
            self.assertEqual(pa_info["mode"], "path_a_metadata")
            self.assertEqual(decode_vsvox(pa_bytes)["parts"][0]["id"], "hull")

    def test_04_csg_26conn_side_split_hip_bob_and_reference_assets(self) -> None:
        """Verify 26-conn `(z-1, y+1)` diagonal preservation, anti-phase `leg_l/leg_r`, Hip Bobbing, and shipped assets."""
        # 1. Explicit backward-diagonal `(z-1, y+1)` 26-connected staircase test!
        occ_diag = np.zeros((4, 4, 4), dtype=bool)
        occ_diag[0, 3, 1] = True
        occ_diag[1, 2, 2] = True  # connects to (z-1=0, y+1=3, x-1=1)!
        occ_diag[2, 1, 1] = True
        _l6, n6 = label_connected_components_3d(occ_diag, connectivity=6)
        _l26, n26 = label_connected_components_3d(occ_diag, connectivity=26)
        self.assertEqual(n6, 3)
        self.assertEqual(n26, 1)

        # 2. Verify generated reference assets `trooper.vsvox` and `mech_walker.vsvox`!
        assets_dir = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
        tr_bytes = (assets_dir / "trooper.vsvox").read_bytes()
        mw_bytes = (assets_dir / "mech_walker.vsvox").read_bytes()

        tr_dec = decode_vsvox(tr_bytes)
        tr_p0 = tr_dec["parts"][0]
        self.assertEqual(tr_p0["frame_count"], 16)
        self.assertEqual(tr_p0["grid_mode"], 0)
        self.assertEqual([c["id"] for c in tr_dec["clips"]], ["idle", "walk", "fire", "die"])
        self.assertGreaterEqual(len(tr_dec["socket_deltas"]), 3)
        # Prove EVERY single one of the 16 trooper frames projects inside <= 30x30 px (32 px Slab Tier!)
        sin_e, cos_e = np.sin(np.deg2rad(42.8)), np.cos(np.deg2rad(42.8))
        for fi, fb in enumerate(tr_p0["frame_bounds"]):
            dx, dy, dz = fb[3] - fb[0], fb[4] - fb[1], fb[5] - fb[2]
            hx = 0.5 * dx
            hy = 0.5 * dy
            hz = 0.5 * dz
            max_cw, max_ch = 0, 0
            for deg in range(0, 360, 15):
                r = np.deg2rad(deg)
                c, s = abs(np.cos(r)), abs(np.sin(r))
                rx_ext = hx * c + hy * s
                ry_ext = hx * s + hy * c
                cw = int(np.ceil(rx_ext) + 2) * 2
                ch = int(np.ceil(ry_ext * sin_e + hz * cos_e) + 2) * 2
                max_cw = max(max_cw, cw)
                max_ch = max(max_ch, ch)
            self.assertLessEqual(max_cw, 30, f"Trooper frame {fi} cell_w={max_cw} > 30 (breaks 32px slab tier!)")
            self.assertLessEqual(max_ch, 30, f"Trooper frame {fi} cell_h={max_ch} > 30 (breaks 32px slab tier!)")

        mw_dec = decode_vsvox(mw_bytes)
        self.assertEqual([p["id"] for p in mw_dec["parts"]], ["mech-legs", "mech-torso", "mech-gun-0"])
        self.assertEqual(mw_dec["parts"][0]["frame_count"], 6)
        self.assertEqual(mw_dec["parts"][1]["frame_count"], 1)  # Factorized: rigid 360 torso stays 1 frame!
        self.assertEqual(mw_dec["parts"][2]["frame_count"], 1)
        # Verify anti-phase stride (left leg vs right leg move in opposite Y directions on frame 2!)
        f2_occ = mw_dec["parts"][0]["extra_frames"][1]["occ"]
        W_m = f2_occ.shape[2]
        mid_x = W_m // 2
        y_left = np.where(f2_occ[:8, :, mid_x + 1 :])[1].mean()
        y_right = np.where(f2_occ[:8, :, :mid_x])[1].mean()
        self.assertGreater(abs(float(y_left - y_right)), 2.5, "Mech legs MUST stride in anti-phase (zero Bunny-Hop!)")
        # Verify Hip Bobbing Attach Deltas exist for mech-torso (`part_idx == 1`) with frame 2 dz == +2.0!
        bob_by_f = {d["parent_frame_idx"]: d["delta_xyz"][2] for d in mw_dec["attach_deltas"] if d["part_idx"] == 1}
        self.assertNotIn(0, bob_by_f)
        self.assertAlmostEqual(bob_by_f.get(2, 0.0), 2.0, places=4)

    def test_api_import_slices_endpoint(self) -> None:
        """Verify POST /api/import-slices accepts raw PNG strips & named clips -> serves live .vsvox via /api/vsvox/{token}."""
        from fastapi.testclient import TestClient
        import server as studio_server

        client = TestClient(studio_server.app)
        # Build a 2-frame x 6-slice 8x8 PNG grid in memory
        img = Image.new("RGBA", (8 * 6, 8 * 2), (0, 0, 0, 0))
        px = img.load()
        for f in range(2):
            for z in range(6):
                for y in range(2, 6):
                    for x in range(2 + f, 5 + f):
                        px[z * 8 + x, f * 8 + y] = (180, 120, 60, 255)
        buf = io.BytesIO()
        img.save(buf, format="PNG")
        png_bytes = buf.getvalue()

        r = client.post(
            "/api/import-slices",
            files=[("files", ("walk.png", png_bytes, "image/png"))],
            data={"asset_id": "test_runner", "slice_w": "8", "slice_h": "8", "frames": "2"},
        )
        self.assertEqual(r.status_code, 200, r.text)
        body = r.json()
        self.assertTrue(body["ok"])
        self.assertEqual(body["asset_id"], "test_runner")
        self.assertEqual(len(body["clips"]), 1)
        self.assertEqual(body["clips"][0]["id"], "walk")
        self.assertEqual(body["clips"][0]["count"], 2)

        r_bin = client.get(body["vsvox_url"])
        self.assertEqual(r_bin.status_code, 200)
        dec = decode_vsvox(r_bin.content)
        self.assertEqual(dec["parts"][0]["frame_count"], 2)
        self.assertEqual(dec["clips"][0]["id"], "walk")


if __name__ == "__main__":
    unittest.main()
