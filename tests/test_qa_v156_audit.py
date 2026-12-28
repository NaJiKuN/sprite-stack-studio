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

    def test_csg_validate_rejects_nonfinite_and_oversized_bounds(self) -> None:
        from engine.csg_voxel import compile_csg_spec, csg_validate

        def _base_spec(op: dict[str, object], **part_kw: object) -> dict[str, object]:
            part: dict[str, object] = {"id": "hull", "parent_id": None, "ops": [op]}
            part.update(part_kw)
            return {"schema": "vscsg/2", "asset_id": "bad_csg", "parts": [part]}

        cases = [
            ("nan_min", _base_spec({"type": "box", "min": [float("nan"), 0, 0], "max": [2, 2, 2]})),
            ("nan_cyl_radius", _base_spec({"type": "cylinder", "radius": float("nan"), "height": 4})),
            ("inf_max", _base_spec({"type": "box", "min": [0, 0, 0], "max": [float("inf"), 2, 2]})),
            ("huge_100k_box", _base_spec({"type": "box", "min": [0, 0, 0], "max": [100000, 100000, 100000]})),
            ("attach_nan", _base_spec({"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}, attach_xyz=[float("nan"), 0, 0])),
            ("bool_radius", _base_spec({"type": "cylinder", "radius": True, "height": 4})),
            ("bad_voxel_size", {**_base_spec({"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}), "voxel_size": 0}),
            ("huge_voxel_size", {**_base_spec({"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}), "voxel_size": 32}),
            ("sum_part_overflow", {
                "schema": "vscsg/2",
                "asset_id": "wide_csg",
                "parts": [{
                    "id": "hull",
                    "parent_id": None,
                    "ops": [
                        {"type": "box", "min": [-200, 0, 0], "max": [-190, 2, 2]},
                        {"type": "box", "min": [190, 0, 0], "max": [200, 2, 2]},
                    ],
                }],
            }),
        ]
        for name, spec in cases:
            with self.subTest(case=name):
                res = csg_validate(spec)
                self.assertFalse(res["ok"], f"Expected ok=False for {name}")
                self.assertGreater(len(res["errors"]), 0)
        # Even with strict=False, oversized box raises clean ValueError (never MemoryError/OverflowError)
        with self.assertRaises(ValueError):
            compile_csg_spec(_base_spec({"type": "box", "min": [0, 0, 0], "max": [100000, 100000, 100000]}), strict=False)
        with self.assertRaises(ValueError):
            compile_csg_spec(_base_spec({"type": "box", "min": [0, 0, 0], "max": [float("inf"), 2, 2]}), strict=False)

    def test_ply_validate_rejects_nonfinite_and_invalid_height(self) -> None:
        from engine.ply_dsl import ply_validate

        def _ply_spec(layer: dict[str, object], **part_kw: object) -> dict[str, object]:
            part: dict[str, object] = {"id": "hull", "parent_id": None, "layers": [layer]}
            part.update(part_kw)
            return {"schema": "vsply/1", "asset_id": "bad_ply", "parts": [part]}

        cases = [
            ("height_100000", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": 100000})),
            ("height_zero", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": 0})),
            ("height_negative", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": -3})),
            ("rect_inf", _ply_spec({"op": "extrude", "rect": [0, 0, float("inf"), 4], "height": 2})),
            ("rect_huge", _ply_spec({"op": "extrude", "rect": [0, 0, 300, 4], "height": 2})),
            ("attach_nan", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": 2}, attach_xyz=[float("nan"), 0, 0])),
            ("attach_inf", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": 2}, attach_xyz=[float("inf"), 0, 0])),
            ("bool_height", _ply_spec({"op": "extrude", "rect": [0, 0, 4, 4], "height": True})),
        ]
        for name, spec in cases:
            with self.subTest(case=name):
                res = ply_validate(spec)
                self.assertFalse(res["ok"], f"Expected ok=False for {name}")
                self.assertGreater(len(res["errors"]), 0)
                for d in res["diagnostics"]:
                    self.assertTrue(bool(d.get("repair_hint")), f"Missing repair_hint in {d}")

    def test_aseprite_importer_rejects_corrupt_chunks_and_zlib(self) -> None:
        import struct
        from engine.aseprite_importer import (
            ASE_FRAME_MAGIC,
            ASE_MAGIC,
            CEL_TYPE_COMPRESSED,
            CHUNK_CEL,
            _CEL_HDR_FMT,
            _FRAME_HDR_FMT,
            _HEADER_FMT,
            read_aseprite,
        )

        def _make_ase(chunk_bytes: bytes) -> bytes:
            frame_sz = 16 + len(chunk_bytes)
            file_sz = 128 + frame_sz
            hdr = struct.pack(
                _HEADER_FMT,
                file_sz, ASE_MAGIC, 1, 8, 8, 32, 1, 100, 0, 0, 0, b"\x00" * 3,
                1, 1, 1, 0, 0, 8, 8, b"\x00" * 84,
            )
            fhdr = struct.pack(_FRAME_HDR_FMT, frame_sz, ASE_FRAME_MAGIC, 1, 100, b"\x00\x00", 1)
            return hdr + fhdr + chunk_bytes

        # chunk_sz < 6
        with self.subTest(case="chunk_sz_lt_6"):
            bad = _make_ase(struct.pack("<IH", 4, CHUNK_CEL))
            with self.assertRaises(ValueError):
                read_aseprite(bad)

        # chunk_sz > frame_end
        with self.subTest(case="chunk_sz_gt_frame"):
            bad = _make_ase(struct.pack("<IH", 9999, CHUNK_CEL) + b"\x00" * 4)
            with self.assertRaises(ValueError):
                read_aseprite(bad)

        # truncated cel header
        with self.subTest(case="truncated_cel_header"):
            bad = _make_ase(struct.pack("<IH", 10, CHUNK_CEL) + b"\x00" * 4)
            with self.assertRaises(ValueError):
                read_aseprite(bad)

        # corrupt zlib payload
        with self.subTest(case="corrupt_zlib_cel"):
            cel_body = struct.pack(_CEL_HDR_FMT, 0, 0, 0, 255, CEL_TYPE_COMPRESSED, b"\x00" * 7)
            cel_body += struct.pack("<HH", 2, 2) + b"not-valid-zlib-stream!!!"
            chunk = struct.pack("<IH", 6 + len(cel_body), CHUNK_CEL) + cel_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

    def test_roster_builder_validates_duplicates_sources_and_units_schema(self) -> None:
        from engine.roster_builder import ROSTER_SCHEMA, build_faction_roster

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_dir = tmp_dir / "out"
            mpath = tmp_dir / "roster.json"

            # 1. Duplicate asset_id
            mpath.write_text(json.dumps({
                "schema": ROSTER_SCHEMA,
                "units": [
                    {"asset_id": "dup_u", "source_type": "vsvox", "source": str(SAMPLE_VSVOX), "require_team_mask": False},
                    {"asset_id": "dup_u", "source_type": "vsvox", "source": str(SAMPLE_VSVOX), "require_team_mask": False},
                ],
            }), encoding="utf-8")
            rep_dup = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep_dup["ok"])
            self.assertTrue(any("Duplicate asset_id" in e for e in rep_dup["errors"]))

            # 2. Directory source (must NOT raise IsADirectoryError)
            mpath.write_text(json.dumps({
                "schema": ROSTER_SCHEMA,
                "units": [
                    {"asset_id": "dir_u", "source_type": "vsvox", "source": str(tmp_dir), "require_team_mask": False},
                ],
            }), encoding="utf-8")
            rep_dir = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep_dir["ok"])

            # 3. Missing source
            mpath.write_text(json.dumps({
                "schema": ROSTER_SCHEMA,
                "units": [
                    {"asset_id": "miss_u", "source_type": "vsvox", "source": str(tmp_dir / "nope.vsvox"), "require_team_mask": False},
                ],
            }), encoding="utf-8")
            rep_miss = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep_miss["ok"])

            # 4. Invalid units type (not a list)
            mpath.write_text(json.dumps({
                "schema": ROSTER_SCHEMA,
                "units": {"bad": "shape"},
            }), encoding="utf-8")
            rep_shape = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep_shape["ok"])

            # 5. Non-dict entry inside units list
            mpath.write_text(json.dumps({
                "schema": ROSTER_SCHEMA,
                "units": ["not-a-dict"],
            }), encoding="utf-8")
            rep_item = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep_item["ok"])

    def test_spritesheet_exporter_validates_dirs_and_export_scale(self) -> None:
        from engine.spritesheet_exporter import export_vsvox_spritesheet

        with tempfile.TemporaryDirectory() as tmp:
            out_dir = pathlib.Path(tmp) / "exp"
            for bad_dirs in (0, -4, 129, True):
                with self.subTest(dirs=bad_dirs):
                    with self.assertRaises(ValueError):
                        export_vsvox_spritesheet(SAMPLE_VSVOX, out_dir, dirs=bad_dirs)  # type: ignore[arg-type]
            for bad_scale in (0.0, -1.0, float("inf"), float("nan"), True):
                with self.subTest(export_scale=bad_scale):
                    with self.assertRaises(ValueError):
                        export_vsvox_to_path_a(SAMPLE_VSVOX, out_dir, export_scale=bad_scale)  # type: ignore[arg-type]

    def test_cli_exits_cleanly_without_tracebacks_on_corrupt_inputs(self) -> None:
        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            bad_json = tmp_dir / "bad.json"
            bad_json.write_text("{not valid json", encoding="utf-8")
            bad_vsvox = tmp_dir / "corrupt.vsvox"
            bad_vsvox.write_bytes(b"NOT_A_VSVOX_FILE")
            out_dir = tmp_dir / "out"

            cmds = [
                ("build-ply", [sys.executable, cli_py, "build-ply", str(bad_json), "--out", str(out_dir)]),
                ("build-ply-json", [sys.executable, cli_py, "build-ply", str(bad_json), "--out", str(out_dir), "--json"]),
                ("build-csg", [sys.executable, cli_py, "build-csg", str(bad_json), "--out", str(out_dir)]),
                ("author-check-json", [sys.executable, cli_py, "author-check", str(bad_json), "--out", str(out_dir)]),
                ("author-check-vsvox", [sys.executable, cli_py, "author-check", str(bad_vsvox), "--out", str(out_dir)]),
                ("export-spritesheet", [sys.executable, cli_py, "export-spritesheet", str(bad_vsvox), "--out", str(out_dir)]),
                ("export-path-a", [sys.executable, cli_py, "export-path-a", str(bad_vsvox), "--out", str(out_dir)]),
                ("export-single-html", [sys.executable, cli_py, "export-single-html", str(bad_vsvox), "--out", str(tmp_dir / "x.html")]),
            ]
            for label, cmd in cmds:
                with self.subTest(cmd=label):
                    res = subprocess.run(cmd, capture_output=True, text=True)
                    self.assertEqual(res.returncode, 1, f"{label}: rc={res.returncode} out={res.stdout} err={res.stderr}")
                    combined = res.stdout + res.stderr
                    self.assertNotIn("Traceback (most recent call last)", combined, f"{label} leaked traceback:\n{combined}")

    def test_maps_generate_handles_exports_dir_outside_studio_root(self) -> None:
        from unittest.mock import patch
        from fastapi.testclient import TestClient
        import server
        import server_routers.maps_roster as maps_roster_mod

        with tempfile.TemporaryDirectory() as tmp:
            ext_exports = pathlib.Path(tmp) / "external_exports"
            ext_exports.mkdir(parents=True, exist_ok=True)
            with patch.object(maps_roster_mod, "EXPORTS_DIR", ext_exports):
                client = TestClient(server.app)
                resp = client.post("/api/v2/maps/generate", json={"biome": "temperate", "players": 2, "seed": 42})
                self.assertEqual(resp.status_code, 200, resp.text)
                data = resp.json()
                self.assertEqual(data["map_rel_path"], pathlib.Path(data["map_path"]).name)


if __name__ == "__main__":
    unittest.main()
