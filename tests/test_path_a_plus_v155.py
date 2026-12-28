"""Unit tests for VoxelStack Studio v1.5.5 (Path A+ Kinetics, Canvas2D Span-RLE HTML, Scale2x, Rig Audit, SDK)."""

from __future__ import annotations

import json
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
CLI_PY = REPO_ROOT / "cli.py"
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))


class TestPathAPlusV155(unittest.TestCase):
    def test_version_and_doc_caps(self) -> None:
        version_text = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        self.assertGreaterEqual(tuple(int(x) for x in version_text.split(".")), (1, 5, 5))
        import engine

        self.assertEqual(engine.APP_VERSION, version_text)

        skill_lines = (REPO_ROOT / "skills" / "voxelstack-sprite-stacking" / "SKILL.md").read_text(encoding="utf-8").splitlines()
        self.assertLessEqual(len(skill_lines), 145, f"SKILL.md too long: {len(skill_lines)} lines")
        llm_lines = (REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md").read_text(encoding="utf-8").splitlines()
        self.assertLessEqual(len(llm_lines), 145, f"LLM_CONTRACT.md too long: {len(llm_lines)} lines")

    def test_export_single_html_canvas2d_and_node_runtime(self) -> None:
        grizzly = ASSETS_DIR / "grizzly_v2.vsvox"
        self.assertTrue(grizzly.is_file())
        with tempfile.TemporaryDirectory(prefix="vs_c2d_v155_") as td:
            out_html = Path(td) / "grizzly_2d.html"
            proc = subprocess.run(
                [sys.executable, str(CLI_PY), "export-single-html", str(grizzly), "--out", str(out_html), "--mode", "canvas2d", "--steps", "36"],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=f"stdout={proc.stdout}\nstderr={proc.stderr}")
            self.assertTrue(out_html.is_file())

            html_text = out_html.read_text(encoding="utf-8")
            size_kb = out_html.stat().st_size / 1024.0
            self.assertLess(size_kb, 45.0, f"canvas2d HTML unexpectedly bloated: {size_kb:.1f} KB")

            # Strict zero-WebGL guarantee
            low = html_text.lower()
            self.assertNotIn("webgl2", low)
            self.assertNotIn("webgl", low)
            self.assertNotIn("voxelglrenderer", low)

            # Contract parity
            for token in ("window.VoxelViewer", "setClip", "seek", "setMood", "getMetrics", "voxel-viewer:command", "createTurntableCache", "bakeSpanSprite"):
                self.assertIn(token, html_text)

            # Extract <script> and validate syntax + execute Span-RLE turntable cache in Node
            m = re.search(r"<script>\s*([\s\S]*?)\s*</script>", html_text)
            self.assertIsNotNone(m, "Missing <script> block in canvas2d HTML")
            js_src = m.group(1)
            js_file = Path(td) / "viewer_c2d.js"
            js_file.write_text(js_src, encoding="utf-8")

            node_bin = shutil.which("node")
            if node_bin:
                chk = subprocess.run([node_bin, "--check", str(js_file)], capture_output=True, text=True, check=False)
                self.assertEqual(chk.returncode, 0, msg=f"node --check failed:\n{chk.stderr}")

                # Execute inner helper functions directly in Node to prove Span-RLE decode + turntable cache work live
                inner_js = js_src.replace("(function() {", "", 1)
                idx_end = inner_js.rfind("})();")
                self.assertGreater(idx_end, 0)
                inner_js = inner_js[:idx_end]
                harness = inner_js + """
const _f = decodeRleFrames(__VS_DATA.rleB64, __VS_DATA.w, __VS_DATA.d, __VS_DATA.z, __VS_DATA.frameCount);
const _tc = createTurntableCache(_f, __VS_DATA, __VS_TURNTABLE_STEPS, 48);
const e1 = _tc.get(0, 0.0, 0.75, "noon", true);
const e2 = _tc.get(0, 0.01, 0.75, "noon", true);
const e3 = _tc.get(0, 1.57, 0.75, "cyber-night", false);
const st = _tc.stats();
console.log(JSON.stringify({ frames: _f.length, w: e1.w, h: e1.h, spans1: e1.spanCount, spans3: e3.spanCount, hits: st.cacheHits, misses: st.cacheMisses, cached: st.cachedAngles }));
"""
                run_n = subprocess.run([node_bin, "-e", harness], capture_output=True, text=True, check=False)
                self.assertEqual(run_n.returncode, 0, msg=f"Node execution failed:\n{run_n.stderr}")
                out_j = json.loads(run_n.stdout.strip().splitlines()[-1])
                self.assertGreaterEqual(out_j["frames"], 1)
                self.assertGreater(out_j["spans1"], 10)
                self.assertGreater(out_j["spans3"], 10)
                self.assertEqual(out_j["hits"], 1)
                self.assertEqual(out_j["misses"], 2)
                self.assertEqual(out_j["cached"], 2)

            # Confirm default webgl2 mode still works unchanged
            out_gl = Path(td) / "grizzly_gl.html"
            proc_gl = subprocess.run(
                [sys.executable, str(CLI_PY), "export-single-html", str(grizzly), "--out", str(out_gl)],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            self.assertEqual(proc_gl.returncode, 0, msg=proc_gl.stderr)
            self.assertIn("VoxelGLRenderer", out_gl.read_text(encoding="utf-8"))

    def test_scale2x_diagonal_preservation_and_path_a_multi_size(self) -> None:
        from engine.exporter import scale2x_guided_volume, scale2x_slice_rgba

        # 3x3 diagonal red line on transparent background -> Scale2x must smooth diagonal with ZERO invented colors
        red = np.array([220, 40, 40, 255], dtype=np.uint8)
        src = np.zeros((3, 3, 4), dtype=np.uint8)
        src[0, 2] = red
        src[1, 1] = red
        src[2, 0] = red

        up = scale2x_slice_rgba(src)
        self.assertEqual(up.shape, (6, 6, 4))
        # At pixel (0, 1) -> bottom-right E3=(1, 3) should become red because B=(0,2)==red and D=(1,1)==red
        self.assertTrue(np.array_equal(up[1, 3], red), "Scale2x failed diagonal smoothing at E3")
        # At pixel (1, 2) -> top-left E0=(2, 4) should become red because A=(0,2)==red and C=(1,1)==red
        self.assertTrue(np.array_equal(up[2, 4], red), "Scale2x failed diagonal smoothing at E0")
        # Zero newly invented colors (only transparent and red)
        uniq = np.unique(up.reshape(-1, 4), axis=0)
        self.assertEqual(uniq.shape[0], 2)

        # Guided companion volume stays 100% silhouette-locked at fractional 1.5x
        norm = np.zeros((1, 4, 4, 4), dtype=np.uint8)
        col = np.zeros((1, 4, 4, 4), dtype=np.uint8)
        col[0, 1:3, 1:3] = red
        norm[0, 1:3, 1:3] = np.array([128, 128, 255, 255], dtype=np.uint8)
        sc_c, [sc_n] = scale2x_guided_volume(col, [norm], scale=1.5)
        self.assertEqual(sc_c.shape, (1, 6, 6, 4))
        self.assertTrue(np.array_equal(sc_c[..., 3] > 0, sc_n[..., 3] > 0))

        # CLI export-path-a --scale2x-sizes 1.5,2
        grizzly = ASSETS_DIR / "grizzly_v2.vsvox"
        with tempfile.TemporaryDirectory(prefix="vs_s2x_v155_") as td:
            proc = subprocess.run(
                [sys.executable, str(CLI_PY), "export-path-a", str(grizzly), "--out", td, "--scale2x-sizes", "1.5,2"],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=60,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=f"stdout={proc.stdout}\nstderr={proc.stderr}")
            root_meta = json.loads((Path(td) / "metadata.json").read_text(encoding="utf-8"))
            variants = root_meta.get("size_variants") or []
            self.assertEqual([v["tag"] for v in variants], ["1.5x", "2x"])

            m2_path = Path(td) / variants[1]["manifest"]
            self.assertTrue(m2_path.is_file())
            m2 = json.loads(m2_path.read_text(encoding="utf-8"))
            self.assertEqual(m2["scale2x_factor"], 2.0)
            base_sz = root_meta["parts"][0]["slice_size"]
            x2_sz = m2["parts"][0]["slice_size"]
            self.assertEqual(x2_sz, [base_sz[0] * 2, base_sz[1] * 2])

            # Confirm color atlas of 2x variant introduces ZERO new RGB colors compared to 1x color atlas
            im1 = np.asarray(Image.open(Path(td) / root_meta["parts"][0]["files"]["color"]).convert("RGBA"))
            im2 = np.asarray(Image.open(m2_path.parent / m2["parts"][0]["files"]["color"]).convert("RGBA"))
            c1 = set(map(tuple, im1[im1[..., 3] > 0, :3].tolist()))
            c2 = set(map(tuple, im2[im2[..., 3] > 0, :3].tolist()))
            self.assertTrue(c2.issubset(c1), f"Scale2x invented {len(c2 - c1)} non-palette colors!")

    def test_rig_structural_diagnostics_clean_assets_and_faults(self) -> None:
        from engine.ply_dsl import build_vsvox_from_ply
        from engine.roster_builder import validate_vsvox_file

        # 1. All 8 shipped production vertical-slice assets must have ZERO rig structural false positives
        rig_codes = {"FLOATING_PIVOT", "GROUND_Z_DETACHED", "SIBLING_REST_OVERLAP"}
        for vp in sorted(ASSETS_DIR.glob("*.vsvox")):
            res = validate_vsvox_file(vp)
            found = {d["code"] for d in res.get("diagnostics", []) if d.get("code") in rig_codes}
            self.assertEqual(found, set(), f"Unexpected rig warning(s) {found} on valid asset {vp.name}")

        # 2. Synthetic broken vsply/1 spec triggers FLOATING_PIVOT, GROUND_Z_DETACHED, SIBLING_REST_OVERLAP
        broken_spec = {
            "schema": "vsply/1",
            "asset_id": "broken_rig_test",
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "attach_xyz": [0, 0, 5],  # floats 5 vox above z=0 -> GROUND_Z_DETACHED
                    "layers": [
                        {"op": "ascii_grid", "grid": ["####", "####", "####", "####"], "extrude": 4},
                    ],
                },
                {
                    "id": "floating_pod",
                    "parent_id": "hull",
                    "attach_xyz": [14, 0, 2],  # 14 vox away from 4x4 hull -> FLOATING_PIVOT
                    "layers": [
                        {"op": "ascii_grid", "grid": ["####", "####", "####", "####"], "extrude": 3},
                    ],
                },
                {
                    "id": "sib_a",
                    "parent_id": "hull",
                    "attach_xyz": [0, 0, 4],
                    "layers": [
                        {"op": "ascii_grid", "grid": ["######", "######", "######", "######", "######", "######"], "extrude": 4},
                    ],
                },
                {
                    "id": "sib_b",
                    "parent_id": "hull",
                    "attach_xyz": [0, 0, 4],  # identical placement to sibling sib_a -> SIBLING_REST_OVERLAP
                    "layers": [
                        {"op": "ascii_grid", "grid": ["######", "######", "######", "######", "######", "######"], "extrude": 4},
                    ],
                },
            ],
        }
        with tempfile.TemporaryDirectory(prefix="vs_rig_v155_") as td:
            built = build_vsvox_from_ply(broken_spec, out_dir=td, strict=True)
            self.assertTrue(built["ok"])
            self.assertEqual(built["errors"], [])
            ply_codes = {d["code"] for d in built["diagnostics"]}
            self.assertIn("FLOATING_PIVOT", ply_codes)
            self.assertIn("GROUND_Z_DETACHED", ply_codes)
            self.assertIn("SIBLING_REST_OVERLAP", ply_codes)

            # Same 3 structural diagnostics must also fire via validate_vsvox_file() without mutating errors[]
            val = validate_vsvox_file(built["vsvox_path"])
            self.assertTrue(val["ok"])
            self.assertEqual(val["errors"], [])
            val_codes = {d["code"] for d in val["diagnostics"]}
            self.assertIn("FLOATING_PIVOT", val_codes)
            self.assertIn("GROUND_Z_DETACHED", val_codes)
            self.assertIn("SIBLING_REST_OVERLAP", val_codes)

    def test_sdk_install_and_adapter_bundle_include_angle_cache(self) -> None:
        from engine.spritesheet_exporter import export_vsvox_to_path_a

        with tempfile.TemporaryDirectory(prefix="vs_sdk_v155_") as td:
            sdk_out = Path(td) / "addons" / "voxel_path_b"
            proc = subprocess.run(
                [sys.executable, str(CLI_PY), "install-sdk", "--out", str(sdk_out)],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr)
            pa_dir = Path(td) / "addons" / "sprite_stack_2d"
            self.assertTrue((pa_dir / "SpriteStackAngleCache2D.gd").is_file())
            self.assertTrue((pa_dir / "SpriteStack2D.gd").is_file())
            self.assertTrue((pa_dir / "sprite_stack_fast.gdshader").is_file())

            # Also verify export_vsvox_to_path_a(include_godot_adapter=True) copies SpriteStackAngleCache2D.gd
            pa_out = Path(td) / "bundle"
            export_vsvox_to_path_a(ASSETS_DIR / "grizzly_v2.vsvox", pa_out, include_godot_adapter=True)
            self.assertTrue((pa_out / "godot" / "SpriteStackAngleCache2D.gd").is_file())

    def test_api_v2_export_canvas2d_scale2x_and_frontend_js(self) -> None:
        import asyncio
        import server
        from tests.test_studio_v153_api import _asgi_call

        async def _post_json(path: str, payload: dict[str, object]) -> tuple[int, dict[str, object]]:
            raw = json.dumps(payload).encode("utf-8")
            st, _hdrs, body = await _asgi_call(
                server.app,
                "POST",
                path,
                body=raw,
                headers=[(b"content-type", b"application/json"), (b"content-length", str(len(raw)).encode("ascii"))],
            )
            return st, json.loads(body.decode("utf-8"))

        async def _run() -> None:
            # 1. /api/v2/export/single-html with mode=canvas2d & steps=36
            st1, d1 = await _post_json(
                "/api/v2/export/single-html",
                {
                    "vsvox_path": "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox",
                    "mode": "canvas2d",
                    "steps": 36,
                },
            )
            self.assertEqual(st1, 200, msg=d1)
            self.assertEqual(d1.get("mode"), "canvas2d")
            self.assertEqual(d1.get("turntable_steps"), 36)
            self.assertNotIn("webgl", str(d1.get("html", "")).lower())

            # Invalid mode -> 400
            st_bad, _ = await _post_json(
                "/api/v2/export/single-html",
                {"vsvox_path": "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox", "mode": "bad_mode"},
            )
            self.assertEqual(st_bad, 400)

            # 2. /api/v2/export/path-a with scale2x_sizes="1.5,2"
            st2, d2 = await _post_json(
                "/api/v2/export/path-a",
                {
                    "vsvox_path": "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox",
                    "scale2x_sizes": "1.5,2",
                    "dedup_slices": True,
                },
            )
            self.assertEqual(st2, 200, msg=d2)
            tags = [v["tag"] for v in (d2.get("size_variants") or [])]
            self.assertEqual(tags, ["1.5x", "2x"])

            # Invalid scale2x_sizes -> 400
            st_bad2, _ = await _post_json(
                "/api/v2/export/path-a",
                {"vsvox_path": "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox", "scale2x_sizes": "abc"},
            )
            self.assertEqual(st_bad2, 400)

        asyncio.run(_run())

        # 3. Verify updated frontend/modules/tab_universal_export.js parses cleanly under node --check
        node_bin = shutil.which("node")
        if node_bin:
            tab_js = REPO_ROOT / "frontend" / "modules" / "tab_universal_export.js"
            chk = subprocess.run([node_bin, "--check", str(tab_js)], capture_output=True, text=True, check=False)
            self.assertEqual(chk.returncode, 0, msg=chk.stderr)


if __name__ == "__main__":
    unittest.main()
