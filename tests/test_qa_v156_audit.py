"""Regression tests for v1.5.6 QA audit fixes (Python engine, CLI, and docs hygiene)."""

from __future__ import annotations

import copy
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from engine.html_exporter import export_vsvox_single_html
from engine.inverse_ref import normalize_reference_image
from engine.slice_importer import import_slices_to_vsvox
from engine.spritesheet_exporter import export_vsvox_to_path_a

SAMPLE_VSVOX = ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "vg_siege_mech.vsvox"
SCRIPT_RE = re.compile(r"<script[^>]*>(.*?)</script>", re.DOTALL | re.IGNORECASE)
MD_LINK_RE = re.compile(r"\]\(([^)]+)\)")


class TestQaV156Audit(unittest.TestCase):
    def test_slice_importer_validates_atlas_and_z_remap_lut(self) -> None:
        self.assertTrue(SAMPLE_VSVOX.is_file(), f"Missing sample asset: {SAMPLE_VSVOX}")
        with tempfile.TemporaryDirectory() as tmp:
            path_a_dir = pathlib.Path(tmp) / "path_a"
            export_vsvox_to_path_a(SAMPLE_VSVOX, path_a_dir, dedup_slices=True)
            meta_path = path_a_dir / "metadata.json"
            orig_meta = json.loads(meta_path.read_text(encoding="utf-8"))

            # Valid deduplicated Path A round-trip still succeeds
            valid_bytes, _ = import_slices_to_vsvox(path_a_dir)
            self.assertGreater(len(valid_bytes), 0)

            # Pick a part that actually has a z_remap_lut (or synthesize one cleanly from the first part)
            lut_part_idx = next(
                (i for i, p in enumerate(orig_meta["parts"]) if isinstance((p.get("atlas") or {}).get("z_remap_lut"), list)),
                0,
            )

            cases: list[tuple[str, object]] = [
                ("neg_index", lambda p: p["atlas"]["z_remap_lut"].__setitem__(0, -1)),
                ("oob_index", lambda p: p["atlas"]["z_remap_lut"].__setitem__(0, 9999)),
                ("short_lut", lambda p: p["atlas"].__setitem__("z_remap_lut", [0, 1])),
                ("bool_entry", lambda p: p["atlas"]["z_remap_lut"].__setitem__(0, True)),
                ("stride_x_zero", lambda p: p["atlas"].__setitem__("stride_x", 0)),
                ("stride_y_zero", lambda p: p["atlas"].__setitem__("stride_y", 0)),
                ("slice_size_zero", lambda p: p.__setitem__("slice_size", [0, 0])),
            ]
            for name, mutator in cases:
                with self.subTest(case=name):
                    bad_meta = copy.deepcopy(orig_meta)
                    part = bad_meta["parts"][lut_part_idx]
                    atlas = part.setdefault("atlas", {})
                    if not isinstance(atlas.get("z_remap_lut"), list):
                        fc = int(part.get("frame_count", 1) or 1)
                        spf = int(part.get("slices_per_frame", part.get("slice_count", 1)) or 1)
                        atlas["z_remap_lut"] = list(range(fc * spf))
                    mutator(part)
                    meta_path.write_text(json.dumps(bad_meta), encoding="utf-8")
                    with self.assertRaises(ValueError, msg=f"Expected ValueError for {name}"):
                        import_slices_to_vsvox(path_a_dir)

    def test_single_html_exports_render_on_light_toggle_and_pass_node_check(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to syntax-check exported HTML viewer scripts")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            for mode in ("webgl2", "canvas2d"):
                with self.subTest(mode=mode):
                    out_html = tmp_dir / f"viewer_{mode}.html"
                    export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode=mode)
                    html = out_html.read_text(encoding="utf-8")
                    scripts = SCRIPT_RE.findall(html)
                    self.assertEqual(len(scripts), 1, f"Expected 1 inline <script> for {mode}")
                    js = scripts[0]

                    marker = 'lightBtn.addEventListener("click"'
                    start = js.find(marker)
                    self.assertNotEqual(start, -1, f"Missing lightBtn click handler in {mode}")
                    end = js.find("});", start)
                    self.assertNotEqual(end, -1, f"Unterminated lightBtn click handler in {mode}")
                    handler_body = js[start : end + 3]
                    self.assertIn("renderOnce", handler_body, f"{mode} lightBtn click handler must call renderOnce")

                    js_path = tmp_dir / f"viewer_{mode}.js"
                    js_path.write_text(js, encoding="utf-8")
                    res = subprocess.run([node_bin, "--check", str(js_path)], capture_output=True, text=True)
                    self.assertEqual(res.returncode, 0, f"node --check failed for {mode}: {res.stderr}")

    def test_install_sdk_clean_with_template_refreshes_assets_and_manifests(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            project_dir = pathlib.Path(tmp) / "game"
            out_dir = project_dir / "addons" / "voxel_path_b"
            cli_py = str(ROOT / "cli.py")

            r1 = subprocess.run(
                [sys.executable, cli_py, "install-sdk", "--out", str(out_dir), "--clean", "--with-template"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(r1.returncode, 0, r1.stderr)

            asset_file = project_dir / "assets" / "vg_siege_mech.vsvox"
            manifest_file = project_dir / "assets" / "match_manifests" / "vanguard.json"
            self.assertTrue(asset_file.is_file())
            self.assertTrue(manifest_file.is_file())
            orig_asset = asset_file.read_bytes()
            orig_manifest = manifest_file.read_bytes()

            sentinel = b"STALE_SENTINEL"
            asset_file.write_bytes(sentinel)
            manifest_file.write_bytes(sentinel)

            # Without --clean, existing files are preserved (non-destructive)
            r2 = subprocess.run(
                [sys.executable, cli_py, "install-sdk", "--out", str(out_dir), "--with-template"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(r2.returncode, 0, r2.stderr)
            self.assertEqual(asset_file.read_bytes(), sentinel)
            self.assertEqual(manifest_file.read_bytes(), sentinel)

            # With --clean, existing .vsvox and match_manifests/*.json are refreshed
            r3 = subprocess.run(
                [sys.executable, cli_py, "install-sdk", "--out", str(out_dir), "--clean", "--with-template"],
                capture_output=True,
                text=True,
            )
            self.assertEqual(r3.returncode, 0, r3.stderr)
            self.assertEqual(asset_file.read_bytes(), orig_asset)
            self.assertEqual(manifest_file.read_bytes(), orig_manifest)

    def test_docs_links_and_line_budgets(self) -> None:
        ls = subprocess.run(["git", "ls-files", "*.md"], cwd=str(ROOT), capture_output=True, text=True, check=True)
        md_files = [line.strip() for line in ls.stdout.splitlines() if line.strip()]
        self.assertGreater(len(md_files), 0)

        bad_links: list[str] = []
        for rel_md in md_files:
            text = (ROOT / rel_md).read_text(encoding="utf-8")
            for lineno, line in enumerate(text.splitlines(), 1):
                for target in MD_LINK_RE.findall(line):
                    if "file:///root/.gemini" in target or "/tmp/" in target:
                        bad_links.append(f"{rel_md}:{lineno}: {target}")
        self.assertEqual(bad_links, [], f"Found non-portable markdown links: {bad_links}")

        skill_md = ROOT / "skills" / "voxelstack-sprite-stacking" / "SKILL.md"
        skill_text = skill_md.read_text(encoding="utf-8")
        self.assertLessEqual(len(skill_text.splitlines()), 145)
        self.assertNotIn("v1.5.5", skill_text)

        llm_contract = ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        self.assertLessEqual(len(llm_contract.read_text(encoding="utf-8").splitlines()), 145)

    def test_normalize_reference_image_handles_opaque_png(self) -> None:
        import numpy as np
        from PIL import Image

        arr = np.full((32, 32, 4), (255, 255, 255, 255), dtype=np.uint8)
        arr[8:24, 10:22, :3] = (40, 140, 220)
        with tempfile.TemporaryDirectory() as tmp:
            png_path = pathlib.Path(tmp) / "opaque_ref.png"
            Image.fromarray(arr, mode="RGBA").save(png_path)
            for label, inp in (("path", str(png_path)), ("ndarray", arr)):
                with self.subTest(input_kind=label):
                    res = normalize_reference_image(inp)
                    rgba = res["rgba"]
                    self.assertIsInstance(rgba, np.ndarray)
                    self.assertEqual(rgba.ndim, 3)
                    self.assertEqual(rgba.shape[2], 4)
                    self.assertGreater(int((rgba[..., 3] == 255).sum()), 0)
                    self.assertLess(rgba.shape[0], 32)
                    self.assertLess(rgba.shape[1], 32)


if __name__ == "__main__":
    unittest.main()
