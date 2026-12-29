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
                    end = js.find(");", start)
                    self.assertNotEqual(end, -1, f"Unterminated lightBtn click handler in {mode}")
                    handler_reg = js[start : end + 2]
                    if "onLightClick" in handler_reg:
                        fn_marker = "const onLightClick ="
                        fn_start = js.find(fn_marker)
                        self.assertNotEqual(fn_start, -1, f"Missing onLightClick definition in {mode}")
                        fn_end = js.find("};", fn_start)
                        self.assertNotEqual(fn_end, -1, f"Unterminated onLightClick definition in {mode}")
                        handler_body = js[fn_start : fn_end + 2]
                    else:
                        handler_body = handler_reg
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

    def test_aseprite_importer_caps_palette_and_compressed_cel(self) -> None:
        import struct
        import zlib
        from engine.aseprite_importer import (
            ASE_FRAME_MAGIC,
            ASE_MAGIC,
            CEL_TYPE_COMPRESSED,
            CEL_TYPE_RAW,
            CHUNK_CEL,
            CHUNK_PALETTE,
            _CEL_HDR_FMT,
            _FRAME_HDR_FMT,
            _HEADER_FMT,
            read_aseprite,
        )

        def _make_ase(chunk_bytes: bytes, w: int = 8, h: int = 8) -> bytes:
            frame_sz = 16 + len(chunk_bytes)
            file_sz = 128 + frame_sz
            hdr = struct.pack(
                _HEADER_FMT,
                file_sz, ASE_MAGIC, 1, w, h, 32, 1, 100, 0, 0, 0, b"\x00" * 3,
                1, 1, 1, 0, 0, w, h, b"\x00" * 84,
            )
            fhdr = struct.pack(_FRAME_HDR_FMT, frame_sz, ASE_FRAME_MAGIC, 1, 100, b"\x00\x00", 1)
            return hdr + fhdr + chunk_bytes

        # 1. Unbounded CHUNK_PALETTE (new_sz = 10_000_000)
        with self.subTest(case="palette_oom"):
            pal_body = struct.pack("<III8s", 10_000_000, 0, 0, b"\x00" * 8)
            chunk = struct.pack("<IH", 6 + len(pal_body), CHUNK_PALETTE) + pal_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

        # 2. Invalid CHUNK_PALETTE range (first_i > last_i)
        with self.subTest(case="palette_bad_range"):
            pal_body = struct.pack("<III8s", 16, 10, 2, b"\x00" * 8)
            chunk = struct.pack("<IH", 6 + len(pal_body), CHUNK_PALETTE) + pal_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

        # 3. Zip-bomb CEL_TYPE_COMPRESSED (2x2 header, 4 MB compressed zeros!)
        with self.subTest(case="zip_bomb_compressed_cel"):
            bomb = zlib.compress(b"\x00" * (4 * 1024 * 1024), level=9)
            cel_body = struct.pack(_CEL_HDR_FMT, 0, 0, 0, 255, CEL_TYPE_COMPRESSED, b"\x00" * 7)
            cel_body += struct.pack("<HH", 2, 2) + bomb
            chunk = struct.pack("<IH", 6 + len(cel_body), CHUNK_CEL) + cel_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

        # 4. Oversized CEL_TYPE_RAW dimensions (65535x65535 with tiny payload)
        with self.subTest(case="oversized_raw_cel"):
            cel_body = struct.pack(_CEL_HDR_FMT, 0, 0, 0, 255, CEL_TYPE_RAW, b"\x00" * 7)
            cel_body += struct.pack("<HH", 65535, 65535) + b"\x00" * 4
            chunk = struct.pack("<IH", 6 + len(cel_body), CHUNK_CEL) + cel_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

        # 5. Truncated CEL_TYPE_RAW payload (4x4 requires 64 B, only 4 B provided)
        with self.subTest(case="truncated_raw_cel"):
            cel_body = struct.pack(_CEL_HDR_FMT, 0, 0, 0, 255, CEL_TYPE_RAW, b"\x00" * 7)
            cel_body += struct.pack("<HH", 4, 4) + b"\x00" * 4
            chunk = struct.pack("<IH", 6 + len(cel_body), CHUNK_CEL) + cel_body
            with self.assertRaises(ValueError):
                read_aseprite(_make_ase(chunk))

    def test_csg_validate_caps_op_depth_and_validates_clips(self) -> None:
        from engine.csg_voxel import compile_csg_spec, csg_validate

        # Depth-600 nested smooth_blend must NOT raise RecursionError
        leaf: dict[str, object] = {"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}
        deep_op: dict[str, object] = leaf
        for _ in range(600):
            deep_op = {"type": "smooth_blend", "k": 1.0, "children": [deep_op]}
        deep_spec = {"schema": "vscsg/2", "asset_id": "deep", "parts": [{"id": "hull", "parent_id": None, "ops": [deep_op]}]}
        val_deep = csg_validate(deep_spec)
        self.assertFalse(val_deep["ok"])
        self.assertTrue(any("depth" in e.lower() for e in val_deep["errors"]), val_deep["errors"])
        with self.assertRaises(ValueError):
            compile_csg_spec(deep_spec, strict=False)

        base_parts = [{"id": "hull", "parent_id": None, "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]}]
        bad_clips_cases = [
            ("neg_frame_count", [{"name": "walk", "frame_count": -5}]),
            ("huge_frame_count", [{"name": "walk", "frame_count": 999999}]),
            ("non_dict_entries", ["bogus", 123]),
            ("nan_keyframe_frame", [{"name": "walk", "keyframes": [{"frame": float("nan")}]}]),
            ("neg_start", [{"id": "walk", "start": -1}]),
            ("bool_count", [{"id": "walk", "count": True}]),
            ("clips_not_list", {"bad": True}),
            ("missing_name_id", [{"frame_count": 4}]),
        ]
        for label, bad_clips in bad_clips_cases:
            with self.subTest(case=label):
                res = csg_validate({"schema": "vscsg/2", "asset_id": "clip_test", "parts": base_parts, "clips": bad_clips})
                self.assertFalse(res["ok"], f"Expected ok=False for {label}: {res}")
                self.assertGreater(len(res["errors"]), 0)

        # Valid clip with `id` remains accepted
        ok_res = csg_validate({
            "schema": "vscsg/2",
            "asset_id": "clip_ok",
            "parts": base_parts,
            "clips": [{"id": "walk", "fps": 8.0, "frames": [{"hip_bob_z": 0.0, "bones": {}}]}],
        })
        self.assertTrue(ok_res["ok"], ok_res["errors"])

    def test_cli_pass3_six_subcommands_exit_cleanly_without_tracebacks(self) -> None:
        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            bad_png = tmp_dir / "corrupt.png"
            bad_png.write_bytes(b"NOT_A_PNG_FILE")
            bad_vsvox = tmp_dir / "corrupt.vsvox"
            bad_vsvox.write_bytes(b"NOT_A_VSVOX_FILE")
            out_dir = tmp_dir / "out"

            cmds = [
                ("import-slices", [sys.executable, cli_py, "import-slices", str(bad_png), "--out", str(out_dir)]),
                ("export-aseprite", [sys.executable, cli_py, "export-aseprite", str(bad_vsvox), "--out", str(tmp_dir / "x.aseprite")]),
                ("validate-asset", [sys.executable, cli_py, "validate-asset", str(bad_vsvox)]),
                ("validate-asset-json", [sys.executable, cli_py, "validate-asset", str(bad_vsvox), "--json"]),
                ("look-round", [sys.executable, cli_py, "look-round", str(bad_vsvox), "--out", str(out_dir)]),
                ("generate-map-grid0", [sys.executable, cli_py, "generate-map", "--grid", "0", "--out", str(tmp_dir / "m.vsmap.json")]),
                ("generate-map-grid0-json", [sys.executable, cli_py, "generate-map", "--grid", "0", "--out", str(tmp_dir / "m.vsmap.json"), "--json"]),
                ("refine-ref", [sys.executable, cli_py, "refine-ref", str(bad_vsvox), "--ref", str(bad_png), "--out", str(out_dir)]),
            ]
            for label, cmd in cmds:
                with self.subTest(cmd=label):
                    res = subprocess.run(cmd, capture_output=True, text=True)
                    self.assertEqual(res.returncode, 1, f"{label}: rc={res.returncode} out={res.stdout} err={res.stderr}")
                    combined = res.stdout + res.stderr
                    self.assertNotIn("Traceback (most recent call last)", combined, f"{label} leaked traceback:\n{combined}")

    def test_csg_ref_and_ply_handle_exports_dir_outside_studio_root(self) -> None:
        import io
        from unittest.mock import patch
        from fastapi.testclient import TestClient
        from PIL import Image
        import server
        import server_routers.csg_ref as csg_ref_mod

        csg_spec = {
            "schema": "vscsg/2",
            "asset_id": "ext_csg_box",
            "parts": [{"id": "hull", "parent_id": None, "ops": [{"type": "box", "min": [-2, -2, 0], "max": [2, 2, 3], "color": "#8090a0"}]}],
        }
        ply_spec = {
            "schema": "vsply/1",
            "asset_id": "ext_ply_box",
            "parts": [{"id": "hull", "parent_id": None, "layers": [{"op": "extrude", "rect": [-2, -2, 2, 2], "height": 3, "color": "#8090a0"}]}],
        }
        im = Image.new("RGBA", (24, 24), (0, 0, 0, 0))
        im.paste((120, 140, 160, 255), (6, 6, 18, 18))
        im_buf = io.BytesIO()
        im.save(im_buf, format="PNG")
        ref_png = im_buf.getvalue()

        with tempfile.TemporaryDirectory() as tmp:
            ext_exports = pathlib.Path(tmp) / "external_exports"
            ext_exports.mkdir(parents=True, exist_ok=True)
            with patch.object(csg_ref_mod, "EXPORTS_DIR", ext_exports):
                client = TestClient(server.app)

                r_csg = client.post("/api/v2/csg/build", json={"spec": csg_spec})
                self.assertEqual(r_csg.status_code, 200, r_csg.text)
                d_csg = r_csg.json()
                self.assertEqual(d_csg["vsvox_rel_path"], pathlib.Path(d_csg["vsvox_path"]).name)

                r_ply = client.post("/api/v2/ply/build", json={"spec": ply_spec})
                self.assertEqual(r_ply.status_code, 200, r_ply.text)
                d_ply = r_ply.json()
                self.assertEqual(d_ply["vsvox_rel_path"], pathlib.Path(d_ply["vsvox_path"]).name)

                r_ref = client.post(
                    "/api/v2/ref/refine",
                    data={"spec_json": json.dumps(csg_spec), "asset_id": "ext_ref_box"},
                    files={"ref_file": ("ref.png", ref_png, "image/png")},
                )
                self.assertEqual(r_ref.status_code, 200, r_ref.text)
                d_ref = r_ref.json()
                self.assertEqual(d_ref["vsvox_rel_path"], pathlib.Path(d_ref["vsvox_path"]).name)

    def test_pass4_vox_importer_bounds_and_scene_graph_caps(self) -> None:
        import struct
        from engine.vox_importer import parse_vox_file

        def _chunk(cid: bytes, content: bytes, children: bytes = b"") -> bytes:
            return cid + struct.pack("<II", len(content), len(children)) + content + children

        def _vox_str(s: str) -> bytes:
            b = s.encode("utf-8")
            return struct.pack("<i", len(b)) + b

        def _vox_dict(d: dict[str, str]) -> bytes:
            out = bytearray(struct.pack("<i", len(d)))
            for k, v in d.items():
                out.extend(_vox_str(k))
                out.extend(_vox_str(v))
            return bytes(out)

        def _build_vox(children: bytes) -> bytes:
            return b"VOX " + struct.pack("<I", 150) + _chunk(b"MAIN", b"", children)

        # 1. Distant nTRN translation -> bbox cap ValueError (no OOM)
        size_c = _chunk(b"SIZE", struct.pack("<iii", 1, 1, 1))
        xyzi_c = _chunk(b"XYZI", struct.pack("<I4B", 1, 0, 0, 0, 1))
        grp_c = _chunk(b"nGRP", struct.pack("<i", 0) + _vox_dict({}) + struct.pack("<iii", 2, 1, 2))
        trn1_c = _chunk(b"nTRN", struct.pack("<i", 1) + _vox_dict({}) + struct.pack("<iiii", 3, -1, 0, 1) + _vox_dict({"_t": "0 0 0"}))
        trn2_c = _chunk(b"nTRN", struct.pack("<i", 2) + _vox_dict({}) + struct.pack("<iiii", 4, -1, 0, 1) + _vox_dict({"_t": "10000 0 0"}))
        shp3_c = _chunk(b"nSHP", struct.pack("<i", 3) + _vox_dict({}) + struct.pack("<ii", 1, 0) + _vox_dict({}))
        shp4_c = _chunk(b"nSHP", struct.pack("<i", 4) + _vox_dict({}) + struct.pack("<ii", 1, 0) + _vox_dict({}))
        distant_vox = _build_vox(size_c + xyzi_c + grp_c + trn1_c + trn2_c + shp3_c + shp4_c)

        # 2. Truncated nTRN / nGRP / huge nGRP.num_children / truncated nSHP -> ValueError (not struct.error)
        cases = [
            ("distant_ntrn_bbox", distant_vox),
            ("trunc_ntrn_node_id", _build_vox(size_c + xyzi_c + _chunk(b"nTRN", b"\x00\x00"))),
            ("trunc_ntrn_header", _build_vox(size_c + xyzi_c + _chunk(b"nTRN", struct.pack("<i", 0) + _vox_dict({}) + b"\x01\x02"))),
            ("trunc_ngrp_count", _build_vox(size_c + xyzi_c + _chunk(b"nGRP", struct.pack("<i", 0) + _vox_dict({})))),
            ("huge_ngrp_children", _build_vox(size_c + xyzi_c + _chunk(b"nGRP", struct.pack("<i", 0) + _vox_dict({}) + struct.pack("<i", 0x7FFFFFFF)))),
            ("trunc_ngrp_children", _build_vox(size_c + xyzi_c + _chunk(b"nGRP", struct.pack("<i", 0) + _vox_dict({}) + struct.pack("<ii", 3, 1)))),
            ("trunc_nshp_model", _build_vox(size_c + xyzi_c + _chunk(b"nSHP", struct.pack("<i", 0) + _vox_dict({}) + struct.pack("<i", 1)))),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            for label, payload in cases:
                with self.subTest(case=label):
                    p = tmp_dir / f"{label}.vox"
                    p.write_bytes(payload)
                    with self.assertRaises(ValueError, msg=f"Expected ValueError for {label}"):
                        parse_vox_file(p)

    def test_pass4_cli_import_vox_and_3d_exit_cleanly(self) -> None:
        import struct

        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            bad_vox = tmp_dir / "bad.vox"
            bad_vox.write_bytes(b"NOT_A_VOX")

            trunc_ntrn_vox = tmp_dir / "trunc_ntrn.vox"
            ntrn = b"nTRN" + struct.pack("<II", 2, 0) + b"\x00\x00"
            trunc_ntrn_vox.write_bytes(b"VOX " + struct.pack("<I", 150) + b"MAIN" + struct.pack("<II", 0, len(ntrn)) + ntrn)

            empty_dir = tmp_dir / "empty_bundle"
            empty_dir.mkdir()
            corrupt_glb_dir = tmp_dir / "corrupt_glb_bundle"
            corrupt_glb_dir.mkdir()
            (corrupt_glb_dir / "model.glb").write_bytes(b"SHORT_GLB")

            out_dir = tmp_dir / "out"
            cmds = [
                ("import-vox-bad-magic", [sys.executable, cli_py, "import-vox", str(bad_vox), "--out", str(out_dir)]),
                ("import-vox-trunc-ntrn", [sys.executable, cli_py, "import-vox", str(trunc_ntrn_vox), "--out", str(out_dir)]),
                ("import-3d-empty-dir", [sys.executable, cli_py, "import-3d", str(empty_dir), "--out", str(out_dir)]),
                ("import-3d-corrupt-glb", [sys.executable, cli_py, "import-3d", str(corrupt_glb_dir), "--out", str(out_dir)]),
            ]
            for label, cmd in cmds:
                with self.subTest(cmd=label):
                    res = subprocess.run(cmd, capture_output=True, text=True)
                    self.assertEqual(res.returncode, 1, f"{label}: rc={res.returncode} err={res.stderr}")
                    combined = res.stdout + res.stderr
                    self.assertIn("[error]", combined, f"{label} missing [error]:\n{combined}")
                    self.assertNotIn("Traceback (most recent call last)", combined, f"{label} leaked traceback:\n{combined}")

    def test_pass4_aseprite_mesh_and_csg_validation(self) -> None:
        import struct
        from engine.aseprite_importer import ASE_FRAME_MAGIC, ASE_MAGIC, read_aseprite
        from engine.csg_voxel import csg_validate
        from engine.mesh_voxelizer import load_obj_meshes

        def _ase_hdr(num_frames: int, total_size: int = 128) -> bytes:
            return struct.pack(
                "<IHHHHHIHIIB3sHBBhhHH84s",
                total_size, ASE_MAGIC, num_frames, 8, 8, 32, 0, 100, 0, 0, 0,
                b"\x00" * 3, 0, 1, 1, 0, 0, 8, 8, b"\x00" * 84,
            )

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            # 1. Truncated num_frames=65535 on 128B header -> ValueError
            p_trunc = tmp_dir / "trunc_65535.aseprite"
            p_trunc.write_bytes(_ase_hdr(65535))
            with self.assertRaises(ValueError):
                read_aseprite(p_trunc)

            # 2. f_bytes=0 frame header -> ValueError (cannot re-read frame 0 5000x)
            p_zero = tmp_dir / "fbytes_zero.aseprite"
            frame0 = struct.pack("<IHHH2sI", 0, ASE_FRAME_MAGIC, 0, 100, b"\x00\x00", 0)
            p_zero.write_bytes(_ase_hdr(5000, 128 + len(frame0)) + frame0)
            with self.assertRaises(ValueError):
                read_aseprite(p_zero)

            # 3. OBJ non-finite vertices -> ValueError
            for bad_tok in ("nan", "inf", "-inf"):
                with self.subTest(obj_coord=bad_tok):
                    p_obj = tmp_dir / f"bad_{bad_tok}.obj"
                    p_obj.write_text(f"v 0 0 0\nv {bad_tok} 1 0\nv 0 1 0\nf 1 2 3\n", encoding="utf-8")
                    with self.assertRaises(ValueError):
                        load_obj_meshes(p_obj)

        # 4. CSG voxel_list > 65536 -> ok=False
        big_spec = {
            "schema": "vscsg/2",
            "asset_id": "huge_vox_list",
            "parts": [{"id": "hull", "parent_id": None, "ops": [{"type": "voxel_list", "voxels": [[0, 0, 0]] * 65537}]}],
        }
        res = csg_validate(big_spec)
        self.assertFalse(res["ok"])
        self.assertTrue(any("65536" in e for e in res["errors"]), res["errors"])

    def test_pass4_server_validation_and_sculta_session_isolation(self) -> None:
        import io
        from unittest.mock import patch
        from fastapi.testclient import TestClient
        from PIL import Image
        import server

        im = Image.new("RGBA", (16, 16), (120, 140, 160, 255))
        im_buf = io.BytesIO()
        im.save(im_buf, format="PNG")
        png_bytes = im_buf.getvalue()

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            sculta_dir = tmp_dir / "sculta_uploads"
            sculta_dir.mkdir()
            projects_dir = tmp_dir / "projects"
            projects_dir.mkdir()

            sentinel_dir = sculta_dir / "sculta_existing"
            sentinel_dir.mkdir()
            sentinel_file = sentinel_dir / "model.glb"
            sentinel_file.write_bytes(b"KEEP_ME")

            with patch.object(server, "SCULTA_UPLOADS_DIR", sculta_dir), patch.object(server, "PROJECTS_DIR", projects_dir):
                client = TestClient(server.app)

                # 1. Corrupt GLB -> HTTP 400 (not 500) and does NOT overwrite sculta_existing
                r_glb = client.post(
                    "/api/import-sculta-bundle",
                    data={"asset_id": "sculta_existing"},
                    files={
                        "glb_file": ("model.glb", b"SHORT_GLB", "application/octet-stream"),
                        "texture_sheet": ("views_hd.png", png_bytes, "image/png"),
                    },
                )
                self.assertEqual(r_glb.status_code, 400, r_glb.text)
                self.assertEqual(sentinel_file.read_bytes(), b"KEEP_ME")

                # 2. /api/import-slices invalid numeric/enum bounds -> HTTP 400
                bad_slice_cases = [
                    ("dz_nan", {"canonical_dz": "NaN"}),
                    ("dz_neg", {"canonical_dz": "-5"}),
                    ("dz_zero", {"canonical_dz": "0"}),
                    ("ao_nan", {"ao_strength": "NaN"}),
                    ("ao_neg", {"ao_strength": "-0.5"}),
                    ("slice_w_neg", {"slice_w": "-1"}),
                    ("frames_huge", {"frames": "999"}),
                    ("z_order_evil", {"z_order": "../../evil"}),
                ]
                for label, form_data in bad_slice_cases:
                    with self.subTest(slices=label):
                        r_slc = client.post(
                            "/api/import-slices",
                            data=form_data,
                            files=[("files", ("strip.png", png_bytes, "image/png"))],
                        )
                        self.assertEqual(r_slc.status_code, 400, f"{label}: {r_slc.status_code} {r_slc.text}")

                # Valid canonical z_order still succeeds
                r_slc_ok = client.post(
                    "/api/import-slices",
                    data={"z_order": "bottom-to-top", "canonical_dz": "1.0", "ao_strength": "0.5"},
                    files=[("files", ("strip.png", png_bytes, "image/png"))],
                )
                self.assertEqual(r_slc_ok.status_code, 200, r_slc_ok.text)

                # 3. /api/project/save with non-standard JSON NaN -> HTTP 400
                r_proj = client.post(
                    "/api/project/save",
                    content='{"asset_id":"nan_proj","source_path":"","pipeline_preset":{"scale":NaN},"asset_overrides":{}}',
                    headers={"Content-Type": "application/json"},
                )
                self.assertEqual(r_proj.status_code, 400, r_proj.text)
                self.assertFalse((projects_dir / "nan_proj.ssproj").exists())

    def test_pass5_doc_route_all_topics_content_accuracy(self) -> None:
        cli_py = str(ROOT / "cli.py")
        expectations: dict[str, tuple[list[str], list[str]]] = {
            "ply": (["vsply/1", "build-ply", "Ops:"], []),
            "csg": (["vscsg/1", "Hard Rules", "BODY_PLANS:"], []),
            "aseprite": (["Bidirectional `.aseprite`", "export-aseprite", "import-slices", "--watch"], ['"parts": [{']),
            "map": (["### 16. Production RTS Maps", "vsmap/1", "generate-map"], ['"parts": [{']),
            "roster": (["vsroster/1", "build-roster", "16 SB"], ["elastic_flex", "capture_filmstrip_png"]),
            "vfx": (["VoxelVfxDirector", "Muzzle Flash", "Shield / EMP Pulse"], ["## 7. Closed-Loop Workflow"]),
            "spritesheet": (["SpriteStack2D", "SpriteStackBatch2D", "SpriteStackAngleCache2D"], []),
            "skill": (["voxelstack-sprite-stacking", "doc-route", "stacking"], []),
            "stacking": (["voxelstack-sprite-stacking", "doc-route", "stacking"], []),
        }
        for topic, (must_have, must_not_have) in expectations.items():
            with self.subTest(topic=topic):
                res = subprocess.run([sys.executable, cli_py, "doc-route", topic], capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, f"{topic}: {res.stderr}")
                self.assertNotEqual(res.stdout, "", f"{topic}: empty output")
                self.assertTrue(res.stdout.lstrip() == res.stdout, f"{topic}: leading blank line drift")
                for needle in must_have:
                    self.assertIn(needle, res.stdout, f"{topic}: missing {needle!r}")
                for forbidden in must_not_have:
                    self.assertNotIn(forbidden, res.stdout, f"{topic}: unexpected bleed {forbidden!r}")

    def test_pass5_cli_hardening_no_tracebacks(self) -> None:
        from PIL import Image

        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_dir = tmp_dir / "out"

            target_file = tmp_dir / "existing_file.txt"
            target_file.write_bytes(b"KEEP_INTACT")
            corrupt_png = tmp_dir / "corrupt.png"
            corrupt_png.write_bytes(b"NOT_A_PNG")
            valid_png = tmp_dir / "valid.png"
            Image.new("RGBA", (16, 16), (120, 160, 200, 255)).save(valid_png)
            corrupt_proj = tmp_dir / "corrupt.ssproj"
            corrupt_proj.write_text("{bad json", encoding="utf-8")
            null_json = tmp_dir / "null.json"
            null_json.write_text("null", encoding="utf-8")
            list_json = tmp_dir / "list.json"
            list_json.write_text("[]", encoding="utf-8")
            valid_csg = tmp_dir / "valid_csg.json"
            valid_csg.write_text(json.dumps({
                "schema": "vscsg/2",
                "asset_id": "tiny_box",
                "parts": [{"id": "hull", "parent_id": None, "ops": [{"type": "box", "min": [-2, -2, 0], "max": [2, 2, 4]}]}],
            }), encoding="utf-8")

            cases = [
                ("install-sdk-file", [sys.executable, cli_py, "install-sdk", "--out", str(target_file)]),
                ("install-sdk-clean-file", [sys.executable, cli_py, "install-sdk", "--out", str(target_file), "--clean"]),
                ("single-corrupt-png", [sys.executable, cli_py, "--input", str(corrupt_png), "--out", str(out_dir)]),
                ("single-corrupt-proj", [sys.executable, cli_py, "--input", str(valid_png), "--project", str(corrupt_proj), "--out", str(out_dir)]),
                ("single-neg-slices", [sys.executable, cli_py, "--input", str(valid_png), "--slices", "-5", "--out", str(out_dir)]),
                ("single-nan-scale", [sys.executable, cli_py, "--input", str(valid_png), "--scale", "nan", "--out", str(out_dir)]),
                ("batch-missing-dir", [sys.executable, cli_py, "--batch-dir", str(tmp_dir / "no_such_dir"), "--out", str(out_dir)]),
                ("build-csg-ref-corrupt", [sys.executable, cli_py, "build-csg", str(valid_csg), "--ref", str(corrupt_png), "--out", str(out_dir)]),
                ("build-csg-ref-bad-size", [sys.executable, cli_py, "build-csg", str(valid_csg), "--ref", str(valid_png), "--target-size", "bad", "--out", str(out_dir)]),
                ("build-csg-ref-nan-yaw", [sys.executable, cli_py, "build-csg", str(valid_csg), "--ref", str(valid_png), "--yaw", "nan", "--out", str(out_dir)]),
                ("build-csg-ref-neg-scale", [sys.executable, cli_py, "build-csg", str(valid_csg), "--ref", str(valid_png), "--art-scale", "-2", "--out", str(out_dir)]),
                ("build-csg-null", [sys.executable, cli_py, "build-csg", str(null_json), "--out", str(out_dir)]),
                ("build-csg-list", [sys.executable, cli_py, "build-csg", str(list_json), "--out", str(out_dir)]),
                ("build-ply-list", [sys.executable, cli_py, "build-ply", str(list_json), "--out", str(out_dir)]),
                ("build-ply-null-json", [sys.executable, cli_py, "build-ply", str(null_json), "--out", str(out_dir), "--json"]),
                ("author-check-null", [sys.executable, cli_py, "author-check", str(null_json), "--out", str(out_dir)]),
                ("import-slices-zero-size", [sys.executable, cli_py, "import-slices", str(valid_png), "--slice-size", "0x0", "--out", str(out_dir)]),
                ("import-slices-neg-frames", [sys.executable, cli_py, "import-slices", str(valid_png), "--frames", "-1", "--out", str(out_dir)]),
                ("generate-map-zero-splat", [sys.executable, cli_py, "generate-map", "--splat-size", "0", "--out", str(tmp_dir / "m.vsmap.json")]),
                ("export-html-zero-steps", [sys.executable, cli_py, "export-single-html", str(SAMPLE_VSVOX), "--mode", "canvas2d", "--steps", "0", "--out", str(tmp_dir / "v.html")]),
            ]
            for label, cmd in cases:
                with self.subTest(case=label):
                    res = subprocess.run(cmd, capture_output=True, text=True)
                    self.assertEqual(res.returncode, 1, f"{label}: rc={res.returncode} out={res.stdout} err={res.stderr}")
                    combined = res.stdout + res.stderr
                    self.assertNotIn("Traceback (most recent call last)", combined, f"{label} leaked traceback:\n{combined}")
            self.assertEqual(target_file.read_bytes(), b"KEEP_INTACT")

    def test_pass5_generate_rts_map_rejects_invalid_cell_size(self) -> None:
        from engine.map_builder import generate_rts_map

        for bad_cell_size in (0.0, -8.0, float("nan"), float("inf"), float("-inf"), True):
            with self.subTest(cell_size=bad_cell_size):
                with self.assertRaises(ValueError):
                    generate_rts_map(grid_w=33, grid_d=33, cell_size=bad_cell_size)  # type: ignore[arg-type]

    def test_pass5_html_viewer_exposes_set_cursor_light(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to syntax-check exported HTML viewer scripts")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            for mode in ("webgl2", "canvas2d"):
                with self.subTest(mode=mode):
                    out_html = tmp_dir / f"viewer_p5_{mode}.html"
                    export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode=mode)
                    scripts = SCRIPT_RE.findall(out_html.read_text(encoding="utf-8"))
                    self.assertEqual(len(scripts), 1)
                    js = scripts[0]
                    self.assertIn("setCursorLight(enabled, x, y, color, intensity)", js)
                    self.assertIn('window.VoxelViewer.setCursorLight(msg.value', js)
                    js_path = tmp_dir / f"viewer_p5_{mode}.js"
                    js_path.write_text(js, encoding="utf-8")
                    res = subprocess.run([node_bin, "--check", str(js_path)], capture_output=True, text=True)
                    self.assertEqual(res.returncode, 0, f"node --check failed for {mode}: {res.stderr}")

    def test_pass6_roster_builder_rejects_malformed_factions(self) -> None:
        from engine.roster_builder import ROSTER_SCHEMA, _check_rival_oklab_separation, build_faction_roster

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_dir = tmp_dir / "out"
            mpath = tmp_dir / "roster.json"

            for label, bad_factions in (
                ("dict_factions", {"v": {"assets": []}}),
                ("string_factions", "vanguard"),
                ("list_with_str", ["vanguard"]),
                ("list_with_int", [123]),
            ):
                with self.subTest(case=label):
                    mpath.write_text(json.dumps({
                        "schema": ROSTER_SCHEMA,
                        "factions": bad_factions,
                        "units": [],
                    }), encoding="utf-8")
                    rep = build_faction_roster(mpath, out_dir=out_dir, force=True)
                    self.assertFalse(rep["ok"], f"Expected ok=False for {label}")
                    self.assertGreater(len(rep["errors"]), 0)
                    pairs, errs = _check_rival_oklab_separation(bad_factions)  # type: ignore[arg-type]
                    self.assertEqual(pairs, [])
                    self.assertGreater(len(errs), 0)

    def test_pass6_float_to_q10_rejects_nonfinite_bool_and_int64_overflow(self) -> None:
        from engine.map_builder import float_to_q10

        self.assertEqual(float_to_q10(0.0), 0)
        self.assertEqual(float_to_q10(1.5), 1536)
        self.assertEqual(float_to_q10(-1.5), -1536)

        for bad_val in (
            float("inf"),
            float("-inf"),
            float("nan"),
            True,
            False,
            1e20,
            -1e20,
            1e308,
        ):
            with self.subTest(val=bad_val):
                with self.assertRaises(ValueError, msg=f"Expected ValueError for float_to_q10({bad_val!r})"):
                    float_to_q10(bad_val)  # type: ignore[arg-type]

    def test_pass6_doc_router_missing_and_non_utf8_consistent(self) -> None:
        from engine.doc_router import resolve_doc_route

        file_topics = ("skill", "stacking", "csg", "aseprite", "map", "roster", "vfx", "spritesheet")
        with tempfile.TemporaryDirectory() as tmp:
            empty_root = pathlib.Path(tmp) / "empty"
            empty_root.mkdir()
            for topic in file_topics:
                with self.subTest(missing_topic=topic):
                    with self.assertRaises(FileNotFoundError, msg=f"Expected FileNotFoundError for missing {topic}"):
                        resolve_doc_route(topic, empty_root)

            bad_root = pathlib.Path(tmp) / "bad_utf8"
            (bad_root / "docs").mkdir(parents=True)
            (bad_root / "adapters" / "godot").mkdir(parents=True)
            (bad_root / "skills" / "voxelstack-sprite-stacking").mkdir(parents=True)
            for rel in (
                "README.md",
                "docs/AI_MODEL_BUILDER_CONTRACT.md",
                "adapters/godot/README_GODOT4.md",
                "skills/voxelstack-sprite-stacking/SKILL.md",
            ):
                (bad_root / rel).write_bytes(b"\xff\xfe\x80invalid")
            for topic in file_topics:
                with self.subTest(non_utf8_topic=topic):
                    with self.assertRaises(ValueError, msg=f"Expected ValueError for non-UTF-8 {topic}"):
                        resolve_doc_route(topic, bad_root)

    def test_pass6_voxel_gl_runtime_dispose_and_context_loss(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to test runtime/voxel_gl_runtime.js")
        runtime_url = (ROOT / "runtime" / "voxel_gl_runtime.js").resolve().as_uri()
        script = f"""
import assert from "node:assert/strict";
import {{ VoxelGLRenderer }} from {json.dumps(runtime_url)};

const listeners = new Map();
const deleted = {{ tex: 0, buf: 0, vao: 0, prog: 0, fbo: 0 }};
let contextLost = false;
const gl = {{
  getExtension: () => null,
  isContextLost: () => contextLost,
  deleteTexture: () => {{ deleted.tex++; }},
  deleteBuffer: () => {{ deleted.buf++; }},
  deleteVertexArray: () => {{ deleted.vao++; }},
  deleteProgram: () => {{ deleted.prog++; }},
  deleteFramebuffer: () => {{ deleted.fbo++; }},
}};
const canvas = {{
  width: 64,
  height: 64,
  getContext: () => gl,
  addEventListener: (k, fn) => listeners.set(k, fn),
  removeEventListener: (k, fn) => {{ if (listeners.get(k) === fn) listeners.delete(k); }},
}};

const r = new VoxelGLRenderer(canvas);
assert.equal(typeof r.dispose, "function");
assert.ok(listeners.has("webglcontextlost"));
assert.ok(listeners.has("webglcontextrestored"));

r.ready = true;
r._oklabTex = {{}};
r._buffers = {{ q: {{}} }};
r._vaos = {{ v: {{}} }};
r._programs = {{ p: {{}} }};
r._shadowFbo = {{ fbo: {{}}, tex: {{}} }};

// Context loss pauses renderFrame without throwing
let prevented = false;
contextLost = true;
listeners.get("webglcontextlost")({{ preventDefault: () => {{ prevented = true; }} }});
assert.equal(prevented, true);
assert.equal(r.ready, false);
r.renderFrame({{ entities: [], camera: {{}}, lighting: {{}}, options: {{}} }});

// Restore & dispose cleanly (idempotent)
contextLost = false;
listeners.get("webglcontextrestored")();
r.dispose();
assert.equal(listeners.size, 0);
assert.equal(r.gl, null);
assert.equal(deleted.tex, 2);
assert.equal(deleted.buf, 1);
assert.equal(deleted.vao, 1);
assert.equal(deleted.prog, 1);
assert.equal(deleted.fbo, 1);
r.dispose(); // second call must be a no-op
assert.equal(deleted.tex, 2);
r.renderFrame({{ entities: [], camera: {{}}, lighting: {{}}, options: {{}} }});
"""
        res = subprocess.run([node_bin, "--input-type=module", "-e", script], capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, f"voxel_gl_runtime lifecycle test failed:\n{res.stderr}")

    def test_pass6_html_exporter_lifecycle_clamp_and_rle_bounds(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to check exported HTML viewer scripts")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            for mode in ("webgl2", "canvas2d"):
                with self.subTest(mode=mode):
                    out_html = tmp_dir / f"viewer_p6_{mode}.html"
                    export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode=mode)
                    scripts = SCRIPT_RE.findall(out_html.read_text(encoding="utf-8"))
                    self.assertEqual(len(scripts), 1)
                    js = scripts[0]

                    self.assertIn("try {", js)
                    self.assertIn("catch (err)", js)
                    self.assertIn("dispose() {", js)
                    self.assertIn("cancelAnimationFrame(rafId)", js)
                    self.assertIn('"pointercancel"', js)
                    self.assertIn("Math.max(0, Math.min(1, Number(c)))", js)
                    if mode == "webgl2":
                        self.assertIn('"webglcontextlost"', js)
                        self.assertIn('"webglcontextrestored"', js)
                        self.assertIn("renderer.dispose()", js)
                    else:
                        self.assertIn("state.cursorLightX = Number(x)", js)
                        self.assertIn("state.cursorLightY = Number(y)", js)
                        self.assertIn("state.cursorLightColor =", js)
                        self.assertIn("state.cursorLightIntensity =", js)
                        self.assertIn("Truncated RLE stream", js)
                        self.assertIn("RLE run out of bounds", js)

                        # Execute extracted decodeRleFrames in Node against truncated & OOB buffers
                        fn_start = js.find("function decodeRleFrames(")
                        self.assertNotEqual(fn_start, -1)
                        fn_end = js.find("\nfunction bakeSpanSprite(", fn_start)
                        self.assertNotEqual(fn_end, -1)
                        rle_fn_js = js[fn_start:fn_end]
                        check_script = (
                            rle_fn_js
                            + "\nconst assert = require('node:assert/strict');"
                            + "\nassert.throws(() => decodeRleFrames('', 4, 4, 2, 1), /Truncated RLE/);"
                            + "\nassert.throws(() => decodeRleFrames(Buffer.from([5, 0, 0, 0]).toString('base64'), 4, 4, 1, 1), /Truncated RLE runs/);"
                            + "\nassert.throws(() => decodeRleFrames(Buffer.from([1, 0, 0, 3, 4, 1]).toString('base64'), 4, 4, 1, 1), /out of bounds/);"
                        )
                        r_node = subprocess.run([node_bin, "-e", check_script], capture_output=True, text=True)
                        self.assertEqual(r_node.returncode, 0, f"decodeRleFrames bounds test failed:\n{r_node.stderr}")

                    js_path = tmp_dir / f"viewer_p6_{mode}.js"
                    js_path.write_text(js, encoding="utf-8")
                    res = subprocess.run([node_bin, "--check", str(js_path)], capture_output=True, text=True)
                    self.assertEqual(res.returncode, 0, f"node --check failed for {mode}: {res.stderr}")

    def test_pass7_slice_importer_blocks_path_traversal(self) -> None:
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            secret_png = tmp_dir / "outside_secret.png"
            Image.new("RGBA", (8, 8), (255, 0, 0, 255)).save(secret_png)

            pkg_dir = tmp_dir / "pkg"
            pkg_dir.mkdir()
            valid_png = pkg_dir / "color.png"
            Image.new("RGBA", (8, 8), (0, 255, 0, 255)).save(valid_png)

            symlink_png = pkg_dir / "escape_link.png"
            try:
                symlink_png.symlink_to(secret_png)
                has_symlink = True
            except OSError:
                has_symlink = False

            base_meta = {
                "version": "3.0",
                "slice_size": [8, 8],
                "parts": [
                    {
                        "id": "hull",
                        "slice_size": [8, 8],
                        "slice_count": 1,
                        "frame_count": 1,
                        "slices_per_frame": 1,
                        "atlas": {"cols": 1, "rows": 1},
                        "files": {"color": "color.png"},
                    }
                ],
            }
            meta_path = pkg_dir / "metadata.json"

            # Baseline valid in-dir path still works
            meta_path.write_text(json.dumps(base_meta), encoding="utf-8")
            ok_bytes, _ = import_slices_to_vsvox(pkg_dir)
            self.assertGreater(len(ok_bytes), 0)

            cases: list[tuple[str, str, str, str]] = [
                ("dotdot_color", "color", "../outside_secret.png", "escapes package directory"),
                ("abs_color", "color", str(secret_png.resolve()), "escapes package directory"),
                ("null_color", "color", "color.png\x00.png", "null byte"),
                ("dotdot_normal", "normal", "../outside_secret.png", "escapes package directory"),
                ("abs_normal", "normal", str(secret_png.resolve()), "escapes package directory"),
            ]
            if has_symlink:
                cases.append(("symlink_color", "color", "escape_link.png", "escapes package directory"))

            for name, field, bad_path, expected in cases:
                with self.subTest(case=name):
                    bad_meta = copy.deepcopy(base_meta)
                    bad_meta["parts"][0]["files"][field] = bad_path
                    meta_path.write_text(json.dumps(bad_meta), encoding="utf-8")
                    with self.assertRaises(ValueError) as ctx:
                        import_slices_to_vsvox(pkg_dir)
                    self.assertIn(expected, str(ctx.exception))

    def test_pass7_canvas2d_html_exporter_uses_cursor_light_params(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to check exported Canvas2D viewer script")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_html = tmp_dir / "viewer_p7_canvas2d.html"
            export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode="canvas2d")
            scripts = SCRIPT_RE.findall(out_html.read_text(encoding="utf-8"))
            self.assertEqual(len(scripts), 1)
            js = scripts[0]

            fn_start = js.find("function renderOnce() {")
            self.assertNotEqual(fn_start, -1)
            fn_end = js.find("\n  window.VoxelViewer =", fn_start)
            self.assertNotEqual(fn_end, -1)
            render_fn = js[fn_start:fn_end]
            for token in (
                "state.cursorLight",
                "state.pointerActive",
                "state.cursorLightX",
                "state.cursorLightY",
                "state.cursorLightColor",
                "state.cursorLightIntensity",
                "createRadialGradient",
            ):
                self.assertIn(token, render_fn, f"Canvas2D renderOnce missing {token}")

            # Verify runtime behavior of renderOnce with stubbed canvas context
            test_js = f"""
const assert = require('node:assert/strict');
const calls = [];
const stops = [];
const ctx = {{
  imageSmoothingEnabled: true,
  fillStyle: '',
  globalCompositeOperation: 'source-over',
  fillRect(x, y, w, h) {{ calls.push(['fillRect', this.globalCompositeOperation, x, y, w, h]); }},
  drawImage() {{ calls.push(['drawImage']); }},
  save() {{ calls.push(['save']); }},
  restore() {{ calls.push(['restore']); }},
  createRadialGradient(x0, y0, r0, x1, y1, r1) {{
    calls.push(['grad', x0, y0, r0, x1, y1, r1]);
    return {{ addColorStop(o, c) {{ stops.push([o, c]); }} }};
  }},
}};
const canvas = {{ width: 400, height: 300 }};
const MOODS = {{ noon: {{ bg: '#111' }}, 'cyber-night': {{ bg: '#000' }} }};
const state = {{
  mood: 'noon', camYawRad: 0, elevRad: 0.7, pixelScale: 4,
  cursorLight: true, pointerActive: true,
  cursorLightX: 10, cursorLightY: 5,
  cursorLightColor: [0.2, 0.5, 1.0], cursorLightIntensity: 1.5,
  lastSpanCount: 0,
}};
function resizeCanvas() {{}}
function activeFrameIndex() {{ return 0; }}
const turntable = {{ get() {{ return {{ canvas: {{}}, pivotX: 8, pivotY: 8, w: 16, h: 16, spanCount: 4 }}; }} }};
{render_fn}
renderOnce();
const g = calls.find((c) => c[0] === 'grad');
assert.ok(g, 'Expected createRadialGradient call when cursorLight is true');
assert.equal(g[1], 400 * 0.5 + 10 * 4);
assert.equal(g[2], 300 * 0.56 - 5 * 4);
assert.match(stops[0][1], /^rgba\\(51,128,255,/);

calls.length = 0; stops.length = 0;
state.cursorLightIntensity = 0;
renderOnce();
assert.equal(calls.find((c) => c[0] === 'grad'), undefined, 'Zero intensity should skip radial gradient');

calls.length = 0; stops.length = 0;
state.cursorLight = false;
state.cursorLightIntensity = 1.5;
renderOnce();
assert.equal(calls.find((c) => c[0] === 'grad'), undefined, 'Disabled cursorLight should skip radial gradient');
"""
            r_node = subprocess.run([node_bin, "-e", test_js], capture_output=True, text=True)
            self.assertEqual(r_node.returncode, 0, f"Canvas2D renderOnce check failed:\n{r_node.stderr}")

            js_path = tmp_dir / "viewer_p7_canvas2d.js"
            js_path.write_text(js, encoding="utf-8")
            r_chk = subprocess.run([node_bin, "--check", str(js_path)], capture_output=True, text=True)
            self.assertEqual(r_chk.returncode, 0, f"node --check failed:\n{r_chk.stderr}")

    def test_pass7_glsl_shaders_guard_fresnel_and_half_vector(self) -> None:
        for rel in ("runtime/shaders/voxel_dda.glsl", "runtime/shaders/voxel_impostor.glsl"):
            with self.subTest(shader=rel):
                src = (ROOT / rel).read_text(encoding="utf-8")
                self.assertIn("pow(clamp(1.0 - max(0.0, dot(nVR, viewVR)), 0.0, 1.0), 2.5)", src)
                self.assertIn("halfLen > 1e-4 ? (halfRaw / halfLen) : nVR", src)
                self.assertIn("pHalfLen > 1e-4 ? (pHalfRaw / pHalfLen) : nVR", src)
                self.assertNotIn("normalize(uSunDirVR + viewVR)", src)
                self.assertNotIn("normalize(toL / max(1e-4, dist) + viewVR)", src)

    def test_pass7_sprite_stack_runtime_validates_z_remap_lut(self) -> None:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required to test runtime/sprite_stack_runtime.js")
        mod_url = (ROOT / "runtime" / "sprite_stack_runtime.js").resolve().as_uri()
        script = f"""
import assert from "node:assert/strict";
import {{ sanitizeZRemapLut, resolveRemappedSliceIdx }} from {json.dumps(mod_url)};

assert.equal(sanitizeZRemapLut(null, 8), null);
assert.equal(sanitizeZRemapLut("bad", 8), null);
assert.deepEqual(
  sanitizeZRemapLut([3, -1, 8, NaN, Infinity, 1.5, true, "2", null, 5, 99], 8),
  [3, 1, 2, 3, 4, 5, 6, 7, 0, 5, 0]
);

// Deduplicated atlas: 12 logical slices mapped into 4x2 (8 physical cells)
const part = {{
  gridCols: 4,
  gridRows: 2,
  zRemapLut: [0, 1, 2, 3, 4, 5, 6, 7, 2, 5, 7, 1],
}};
assert.equal(resolveRemappedSliceIdx(part, 10), 7);
assert.equal(resolveRemappedSliceIdx(part, -1), 0);
assert.equal(resolveRemappedSliceIdx(part, NaN), 0);
assert.equal(resolveRemappedSliceIdx(part, 99), 0);

// Even if zRemapLut is mutated after parse time, lookups remain bounded
part.zRemapLut = [-5, 999, NaN, Infinity, 1.5, true, "3", 4];
assert.equal(resolveRemappedSliceIdx(part, 0), 0);
assert.equal(resolveRemappedSliceIdx(part, 1), 1);
assert.equal(resolveRemappedSliceIdx(part, 2), 2);
assert.equal(resolveRemappedSliceIdx(part, 3), 3);
assert.equal(resolveRemappedSliceIdx(part, 4), 4);
assert.equal(resolveRemappedSliceIdx(part, 5), 5);
assert.equal(resolveRemappedSliceIdx(part, 6), 6);
assert.equal(resolveRemappedSliceIdx(part, 7), 4);
"""
        res = subprocess.run([node_bin, "--input-type=module", "-e", script], capture_output=True, text=True)
        self.assertEqual(res.returncode, 0, f"zRemapLut validation test failed:\n{res.stderr}")

    def test_pass8_roster_builder_blocks_asset_id_traversal(self) -> None:
        from engine.roster_builder import ROSTER_SCHEMA, build_faction_roster

        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_dir = tmp_dir / "out"
            escaped_dir = tmp_dir / "escaped"
            mpath = tmp_dir / "roster_asset_esc.json"
            mpath.write_text(
                json.dumps(
                    {
                        "schema": ROSTER_SCHEMA,
                        "units": [
                            {
                                "asset_id": "../escaped/cli_unit",
                                "source_type": "vsvox",
                                "source": str(SAMPLE_VSVOX),
                                "require_team_mask": False,
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rep = build_faction_roster(mpath, out_dir=out_dir, force=True)
            self.assertFalse(rep["ok"])
            self.assertTrue(any("Unsafe asset_id" in e for e in rep["errors"]))
            self.assertFalse(escaped_dir.exists())

            proc = subprocess.run(
                [sys.executable, "-W", "default", cli_py, "build-roster", str(mpath), "--out", str(out_dir)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertNotIn("Traceback", proc.stderr)
            self.assertFalse(escaped_dir.exists())

    def test_pass8_roster_builder_blocks_faction_id_traversal(self) -> None:
        from engine.roster_builder import ROSTER_SCHEMA, _emit_match_manifests, build_faction_roster

        cli_py = str(ROOT / "cli.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_dir = tmp_dir / "out"
            escaped_dir = tmp_dir / "escaped"
            mpath = tmp_dir / "roster_fac_esc.json"
            mpath.write_text(
                json.dumps(
                    {
                        "schema": ROSTER_SCHEMA,
                        "budget_mode": "match_partitioned",
                        "factions": [{"id": "../../escaped/cli_fac", "team_color": "#ff3300"}],
                        "units": [
                            {
                                "asset_id": "legit_unit",
                                "faction": "../../escaped/cli_fac",
                                "source_type": "vsvox",
                                "source": str(SAMPLE_VSVOX),
                                "require_team_mask": False,
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            rep = build_faction_roster(mpath, out_dir=out_dir, force=True, budget_mode="match_partitioned")
            self.assertFalse(rep["ok"])
            self.assertTrue(any("Unsafe faction.id" in e for e in rep["errors"]))
            self.assertTrue(any("Unsafe unit.faction" in e for e in rep["errors"]))
            self.assertFalse(escaped_dir.exists())

            proc = subprocess.run(
                [sys.executable, "-W", "default", cli_py, "build-roster", str(mpath), "--out", str(out_dir)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertNotIn("Traceback", proc.stderr)
            self.assertFalse(escaped_dir.exists())

            with self.assertRaises(ValueError):
                _emit_match_manifests(out_dir, [{"id": "../../escaped/direct_fac"}], [])
            self.assertFalse(escaped_dir.exists())

    def test_pass8_ply_build_blocks_traversal_and_absolute_asset_id(self) -> None:
        from engine.ply_dsl import build_vsvox_from_ply

        base_spec = {
            "schema": "vsply/1",
            "asset_id": "../escape/pwn_ply",
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "layers": [{"op": "extrude", "rect": [0, 0, 4, 4], "height": 2}],
                }
            ],
        }
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            ply_out = tmp_dir / "ply_out"
            abs_target = str(tmp_dir / "abs_pwn")
            for bad_id in ("../escape/pwn_ply", abs_target, "bad\\win", "a\x00b", ".hidden"):
                with self.subTest(asset_id=bad_id):
                    spec = copy.deepcopy(base_spec)
                    spec["asset_id"] = bad_id
                    with self.assertRaises(ValueError):
                        build_vsvox_from_ply(spec, out_dir=str(ply_out), strict=False)
            self.assertFalse((tmp_dir / "escape").exists())
            self.assertFalse((tmp_dir / "abs_pwn.vsvox").exists())
            self.assertFalse((tmp_dir / "abs_pwn.vsvox.json").exists())

    def test_pass8_batch_blocks_projects_dir_traversal(self) -> None:
        from engine.batch import run_batch_export

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            proj_dir = tmp_dir / "projects"
            outside_dir = tmp_dir / "outside"
            out_dir = tmp_dir / "batch_out"
            proj_dir.mkdir()
            outside_dir.mkdir()
            (outside_dir / "secret.ssproj").write_text(json.dumps({"asset_overrides": {}}), encoding="utf-8")

            report = run_batch_export(
                [{"asset_id": "../outside/secret", "source_path": str(tmp_dir / "missing_src")}],
                {},
                out_dir,
                projects_dir=proj_dir,
                respect_asset_overrides=True,
                include_godot_adapter=False,
            )
            self.assertEqual(report["failed"], 1)
            self.assertEqual(report["succeeded"], 0)
            entry = report["results"][0]
            self.assertFalse(entry["ok"])
            self.assertFalse(entry["used_asset_overrides"])
            self.assertIn("Unsafe asset_id", entry["error"])

    def test_pass8_slice_importer_watch_blocks_traversal_asset_id(self) -> None:
        from engine.slice_importer import _validate_safe_asset_id, watch_and_import_slices

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            dest_dir = tmp_dir / "dest"
            for bad_id in ("../escape", "sub/name", "a\\b", ".dot", "a..b", "C:drive", "x\x00y"):
                with self.subTest(asset_id=bad_id):
                    with self.assertRaises(ValueError):
                        _validate_safe_asset_id(bad_id)
                    with self.assertRaises(ValueError):
                        watch_and_import_slices(tmp_dir, dest_dir, bad_id, max_rebuilds=1)
            self.assertFalse((tmp_dir / "escape.vsvox").exists())
            self.assertFalse(dest_dir.exists())

    def test_pass9_mesh_voxelizer_blocks_external_uri_traversal(self) -> None:
        from engine.mesh_voxelizer import _read_buffer_bytes

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            gltf_dir = tmp_dir / "gltf"
            outside_dir = tmp_dir / "outside"
            gltf_dir.mkdir()
            outside_dir.mkdir()
            secret = outside_dir / "secret.bin"
            secret.write_bytes(b"SECRET_CANARY_12345")
            safe_bin = gltf_dir / "mesh.bin"
            safe_bin.write_bytes(b"OK_MESH")

            # Valid relative URI inside base_dir still succeeds
            self.assertEqual(_read_buffer_bytes({"buffers": [{"uri": "mesh.bin"}]}, None, gltf_dir), [b"OK_MESH"])

            # Traversal, absolute path, and null-byte URIs raise ValueError
            for bad_uri in ("../outside/secret.bin", str(secret), "mesh.bin\x00.txt"):
                with self.subTest(uri=bad_uri):
                    with self.assertRaises(ValueError):
                        _read_buffer_bytes({"buffers": [{"uri": bad_uri}]}, None, gltf_dir)

    def test_pass9_ply_csg_validate_reject_unsafe_ids_and_roster_null_bytes(self) -> None:
        from engine.csg_voxel import csg_validate
        from engine.ply_dsl import ply_validate
        from engine.roster_builder import ROSTER_SCHEMA, build_faction_roster

        for bad_id in ("../escape", "sub/part", "a\\b", "a\x00b", "C:drive", ".hidden"):
            with self.subTest(dsl="ply", bad_id=bad_id):
                r_asset = ply_validate({
                    "schema": "vsply/1",
                    "asset_id": bad_id,
                    "parts": [{"id": "hull", "parent_id": None, "layers": [{"op": "extrude", "rect": [0, 0, 4, 4], "height": 2}]}],
                })
                self.assertFalse(r_asset["ok"])
                self.assertTrue(any("Unsafe asset_id" in e for e in r_asset["errors"]))

                r_part = ply_validate({
                    "schema": "vsply/1",
                    "asset_id": "ok_asset",
                    "parts": [{"id": bad_id, "parent_id": None, "layers": [{"op": "extrude", "rect": [0, 0, 4, 4], "height": 2}]}],
                })
                self.assertFalse(r_part["ok"])
                self.assertTrue(any("Unsafe parts[0].id" in e for e in r_part["errors"]))

            with self.subTest(dsl="csg", bad_id=bad_id):
                r_asset = csg_validate({
                    "schema": "vscsg/2",
                    "asset_id": bad_id,
                    "parts": [{"id": "hull", "parent_id": None, "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]}],
                })
                self.assertFalse(r_asset["ok"])
                self.assertTrue(any("Unsafe asset_id" in e for e in r_asset["errors"]))

                r_part = csg_validate({
                    "schema": "vscsg/2",
                    "asset_id": "ok_asset",
                    "parts": [{"id": bad_id, "parent_id": None, "ops": [{"type": "box", "min": [0, 0, 0], "max": [2, 2, 2]}]}],
                })
                self.assertFalse(r_part["ok"])
                self.assertTrue(any("Unsafe parts[0].id" in e for e in r_part["errors"]))

        with tempfile.TemporaryDirectory() as tmp:
            mpath = pathlib.Path(tmp) / "null_out.vsroster.json"
            mpath.write_text(json.dumps({"schema": ROSTER_SCHEMA, "out_dir": "bad\x00dir", "units": []}), encoding="utf-8")
            with self.assertRaises(ValueError):
                build_faction_roster(mpath)

    def test_pass10_glb_security_and_memory_safety(self) -> None:
        import struct
        import numpy as np
        from engine.mesh_voxelizer import _read_buffer_view_array, load_glb_meshes

        def _make_glb(gltf_obj: object, bin_data: bytes = b"") -> bytes:
            json_raw = json.dumps(gltf_obj).encode("utf-8")
            jpad = (4 - (len(json_raw) % 4)) % 4
            json_raw += b" " * jpad
            chunks = struct.pack("<II", len(json_raw), 0x4E4F534A) + json_raw
            if bin_data:
                bpad = (4 - (len(bin_data) % 4)) % 4
                bin_padded = bin_data + b"\x00" * bpad
                chunks += struct.pack("<II", len(bin_padded), 0x004E4942) + bin_padded
            return struct.pack("<III", 0x46546C67, 2, 12 + len(chunks)) + chunks

        tri_bin = np.array(
            [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype="<f4"
        ).tobytes()

        # 1. Negative / undersized / oversized / bool byteStride & negative offset/count
        with self.subTest(case="neg_stride_direct"):
            buf48 = bytes(48)
            for bad_stride in (-12, 0, 4, 70000, True):
                with self.assertRaises(ValueError):
                    _read_buffer_view_array(buf48, 0, bad_stride, 3, np.dtype("<f4"), 3)
            with self.assertRaises(ValueError):
                _read_buffer_view_array(buf48, -4, None, 3, np.dtype("<f4"), 3)
            with self.assertRaises(ValueError):
                _read_buffer_view_array(buf48, 0, None, -1, np.dtype("<f4"), 3)

        with self.subTest(case="glb_neg_byte_stride"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "buffers": [{"byteLength": 48}],
                    "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": 48, "byteStride": -12}],
                    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                },
                bytes(48),
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        # 2. Huge bufferView-less accessor count (OOM DoS)
        with self.subTest(case="glb_huge_bvless_count"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "accessors": [{"componentType": 5126, "count": 1_000_000_000, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                }
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        # 3. OOB accessor / bufferView / buffer / sparse indices
        with self.subTest(case="glb_oob_accessor_idx"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "accessors": [],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 99}}]}],
                }
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        with self.subTest(case="glb_oob_bufferview_idx"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "bufferViews": [],
                    "accessors": [{"bufferView": 99, "componentType": 5126, "count": 3, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                }
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        with self.subTest(case="glb_oob_buffer_idx"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "buffers": [],
                    "bufferViews": [{"buffer": 99, "byteOffset": 0, "byteLength": 36}],
                    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                }
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        with self.subTest(case="glb_oob_sparse_idx"):
            sparse_bin = struct.pack("<I", 999) + np.array([1.0, 2.0, 3.0], dtype="<f4").tobytes()
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "buffers": [{"byteLength": len(sparse_bin)}],
                    "bufferViews": [
                        {"buffer": 0, "byteOffset": 0, "byteLength": 4},
                        {"buffer": 0, "byteOffset": 4, "byteLength": 12},
                    ],
                    "accessors": [{
                        "componentType": 5126,
                        "count": 3,
                        "type": "VEC3",
                        "sparse": {
                            "count": 1,
                            "indices": {"bufferView": 0, "componentType": 5125},
                            "values": {"bufferView": 1},
                        },
                    }],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                },
                sparse_bin,
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        # 4. Non-finite GLB POSITION (NaN / Inf)
        for label, val in (("nan", float("nan")), ("inf", float("inf"))):
            with self.subTest(case=f"glb_nonfinite_pos_{label}"):
                bad_pos = np.array(
                    [[val, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype="<f4"
                ).tobytes()
                glb = _make_glb(
                    {
                        "asset": {"version": "2.0"},
                        "buffers": [{"byteLength": len(bad_pos)}],
                        "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": len(bad_pos)}],
                        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                    },
                    bad_pos,
                )
                with self.assertRaises(ValueError):
                    load_glb_meshes(glb)

        # 5. Non-dict GLB JSON root [1,2,3]
        with self.subTest(case="glb_nondict_json"):
            with self.assertRaises(ValueError):
                load_glb_meshes(_make_glb([1, 2, 3]))

        # 6. Malformed node transforms (rotation / translation / scale / matrix)
        bad_transforms = [
            ("rotation_short", {"rotation": [1, 2]}),
            ("translation_short", {"translation": [1, 2]}),
            ("scale_nan", {"scale": [1, float("nan"), 1]}),
            ("matrix_short", {"matrix": [1, 2, 3]}),
        ]
        for label, xform in bad_transforms:
            with self.subTest(case=f"glb_{label}"):
                glb = _make_glb(
                    {
                        "asset": {"version": "2.0"},
                        "buffers": [{"byteLength": len(tri_bin)}],
                        "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": len(tri_bin)}],
                        "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                        "nodes": [{**xform, "mesh": 0}],
                        "scene": 0,
                        "scenes": [{"nodes": [0]}],
                    },
                    tri_bin,
                )
                with self.assertRaises(ValueError):
                    load_glb_meshes(glb)

        # 7. Deep 1200-node GLB chain & cycle
        with self.subTest(case="glb_deep_1200_node_chain"):
            nodes = [{"children": [i + 1]} for i in range(1199)] + [{"mesh": 0}]
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "buffers": [{"byteLength": len(tri_bin)}],
                    "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": len(tri_bin)}],
                    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                    "nodes": nodes,
                    "scene": 0,
                    "scenes": [{"nodes": [0]}],
                },
                tri_bin,
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

        with self.subTest(case="glb_node_cycle"):
            glb = _make_glb(
                {
                    "asset": {"version": "2.0"},
                    "buffers": [{"byteLength": len(tri_bin)}],
                    "bufferViews": [{"buffer": 0, "byteOffset": 0, "byteLength": len(tri_bin)}],
                    "accessors": [{"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"}],
                    "meshes": [{"primitives": [{"attributes": {"POSITION": 0}}]}],
                    "nodes": [{"children": [1]}, {"children": [0]}],
                    "scene": 0,
                    "scenes": [{"nodes": [0]}],
                },
                tri_bin,
            )
            with self.assertRaises(ValueError):
                load_glb_meshes(glb)

    def test_pass10_vox_depth_aseprite_canvas_and_cli_banner(self) -> None:
        import struct
        from engine.aseprite_importer import ASE_MAGIC, _HEADER_FMT, read_aseprite
        from engine.vox_importer import parse_vox_file

        # 1. 1200-node VOX nTRN chain -> ValueError (never RecursionError)
        def _chunk(cid: bytes, content: bytes, children: bytes = b"") -> bytes:
            return cid + struct.pack("<II", len(content), len(children)) + content + children

        parts = [
            _chunk(b"SIZE", struct.pack("<iii", 1, 1, 1)),
            _chunk(b"XYZI", struct.pack("<I4B", 1, 0, 0, 0, 1)),
        ]
        for i in range(1200):
            # node_id, attrs_count=0, child_id=i+1, reserved=-1, layer_id=0, num_frames=1, frame_dict_count=0
            body = struct.pack("<i", i) + struct.pack("<i", 0) + struct.pack("<iiii", i + 1, -1, 0, 1) + struct.pack("<i", 0)
            parts.append(_chunk(b"nTRN", body))
        # Terminal nSHP node_id=1200 pointing to model 0
        shp_body = struct.pack("<i", 1200) + struct.pack("<i", 0) + struct.pack("<ii", 1, 0) + struct.pack("<i", 0)
        parts.append(_chunk(b"nSHP", shp_body))
        vox_bytes = b"VOX " + struct.pack("<I", 150) + _chunk(b"MAIN", b"", b"".join(parts))
        with self.subTest(case="vox_deep_1200_ntrn_chain"):
            with self.assertRaises(ValueError):
                parse_vox_file(vox_bytes)

        # 2. Oversized / zero .aseprite canvas dimensions -> ValueError before allocation
        for w, h in ((16384, 16384), (0, 8), (8, 0), (5000, 8)):
            with self.subTest(case=f"aseprite_bad_canvas_{w}x{h}"):
                hdr = struct.pack(
                    _HEADER_FMT,
                    128, ASE_MAGIC, 0, w, h, 32, 1, 100, 0, 0, 0, b"\x00" * 3,
                    1, 1, 1, 0, 0, 8, 8, b"\x00" * 84,
                )
                with self.assertRaises(ValueError):
                    read_aseprite(hdr)

        # 3. cli.py Subcommands banner lists validate-asset and all dispatched subcommands
        with self.subTest(case="cli_subcommands_banner"):
            cli_py = ROOT / "cli.py"
            res = subprocess.run([sys.executable, str(cli_py)], capture_output=True, text=True)
            self.assertIn("Subcommands:", res.stdout)
            self.assertIn("validate-asset", res.stdout)
            cli_src = cli_py.read_text(encoding="utf-8")
            dispatched = re.findall(r'raw_argv\[0\] == "([^"]+)"', cli_src)
            self.assertEqual(len(dispatched), 19)
            banner = res.stdout.split("Subcommands:", 1)[1]
            for cmd_name in dispatched:
                self.assertIn(cmd_name, banner, f"Missing {cmd_name} in cli.py Subcommands banner")

    def test_pass11_image_decompression_bomb_guards(self) -> None:
        import struct
        import tempfile
        import warnings
        import zlib
        from pathlib import Path
        from PIL import Image
        from engine.image_safety import MAX_IMAGE_DIM, MAX_IMAGE_PIXELS, open_image_safe, validate_image_dimensions
        from engine import inverse_ref, pipeline, preflight, slice_importer

        def _write_solid_rgba_png(path: Path, width: int, height: int) -> None:
            def _chunk(ctype: bytes, data: bytes) -> bytes:
                crc = zlib.crc32(ctype + data) & 0xFFFFFFFF
                return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", crc)

            ihdr = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
            row = b"\x00" + b"\x00" * (width * 4)
            comp = zlib.compressobj(level=1)
            idat_parts = [comp.compress(row) for _ in range(height)]
            idat_parts.append(comp.flush())
            idat = b"".join(idat_parts)
            png = b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", idat) + _chunk(b"IEND", b"")
            path.write_bytes(png)

        # Direct helper boundary checks
        with self.subTest(case="validate_image_dimensions"):
            self.assertEqual(validate_image_dimensions(MAX_IMAGE_DIM, 4096), (MAX_IMAGE_DIM, 4096))
            for bad_w, bad_h in ((0, 16), (16, 0), (-4, 16), (MAX_IMAGE_DIM + 1, 1), (8000, 8000), (True, 16)):
                with self.assertRaises(ValueError):
                    validate_image_dimensions(bad_w, bad_h)

        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            p_8k = td_path / "bomb_8000.png"
            p_16k = td_path / "bomb_16384.png"
            _write_solid_rgba_png(p_8k, 8000, 8000)
            _write_solid_rgba_png(p_16k, 16384, 16384)
            self.assertGreater(8000 * 8000, MAX_IMAGE_PIXELS)

            def _open_with_cm(p: Path) -> None:
                with open_image_safe(p):
                    pass

            for label, png_path in (("8000x8000", p_8k), ("16384x16384", p_16k)):
                for entry_name, fn in (
                    ("open_image_safe", _open_with_cm),
                    ("preflight.inspect_sheet", lambda p: preflight.inspect_sheet(p)),
                    ("slice_importer.import_slices_to_vsvox", lambda p: slice_importer.import_slices_to_vsvox(p, slice_size=(64, 64))),
                    ("inverse_ref.normalize_reference_image", lambda p: inverse_ref.normalize_reference_image(str(p))),
                    ("pipeline.run_pipeline", lambda p: pipeline.run_pipeline(str(p))),
                ):
                    with self.subTest(bomb=label, entry=entry_name):
                        with warnings.catch_warnings(record=True) as caught:
                            warnings.simplefilter("always", Image.DecompressionBombWarning)
                            with self.assertRaises(ValueError):
                                fn(png_path)
                        bomb_warns = [w for w in caught if issubclass(w.category, Image.DecompressionBombWarning)]
                        self.assertEqual(bomb_warns, [], f"Unexpected DecompressionBombWarning in {entry_name} ({label})")

    def test_pass11_glb_indices_voxelize_bounds_and_obj_text(self) -> None:
        import json
        import struct
        import warnings
        import numpy as np
        from engine.mesh_voxelizer import load_glb_scene_info, load_obj_meshes, voxelize_mesh_to_grid

        def _make_glb(gltf_obj: dict, bin_bytes: bytes) -> bytes:
            j = json.dumps(gltf_obj, separators=(",", ":")).encode("utf-8")
            j += b" " * ((4 - len(j) % 4) % 4)
            b = bin_bytes + b"\x00" * ((4 - len(bin_bytes) % 4) % 4)
            total = 12 + 8 + len(j) + 8 + len(b)
            return (
                struct.pack("<III", 0x46546C67, 2, total)
                + struct.pack("<II", len(j), 0x4E4F534A)
                + j
                + struct.pack("<II", len(b), 0x004E4942)
                + b
            )

        verts_bin = np.array(
            [[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]],
            dtype="<f4",
        ).tobytes()

        def _glb_with_indices(idx_bytes: bytes, comp_type: int, bcf: list | None = None) -> bytes:
            buf = verts_bin + idx_bytes
            gltf: dict = {
                "asset": {"version": "2.0"},
                "buffers": [{"byteLength": len(buf)}],
                "bufferViews": [
                    {"buffer": 0, "byteOffset": 0, "byteLength": len(verts_bin)},
                    {"buffer": 0, "byteOffset": len(verts_bin), "byteLength": len(idx_bytes)},
                ],
                "accessors": [
                    {"bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3"},
                    {"bufferView": 1, "componentType": comp_type, "count": 3, "type": "SCALAR"},
                ],
                "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1}]}],
                "nodes": [{"name": "tri", "mesh": 0}],
                "scene": 0,
                "scenes": [{"nodes": [0]}],
            }
            if bcf is not None:
                gltf["materials"] = [{"pbrMetallicRoughness": {"baseColorFactor": bcf}}]
                gltf["meshes"][0]["primitives"][0]["material"] = 0
            return _make_glb(gltf, buf)

        # 1. OOB index [0, 1, 999999] -> ValueError
        with self.subTest(case="glb_oob_index"):
            idx_oob = np.array([0, 1, 999999], dtype="<u4").tobytes()
            with self.assertRaises(ValueError):
                load_glb_scene_info(_glb_with_indices(idx_oob, 5125))

        # 2. uint32 0xFFFFFFFF wrap -> ValueError (never casts to -1)
        with self.subTest(case="glb_uint32_max_wrap"):
            idx_wrap = np.array([0, 1, 0xFFFFFFFF], dtype="<u4").tobytes()
            with self.assertRaises(ValueError):
                load_glb_scene_info(_glb_with_indices(idx_wrap, 5125))

        # 3. FLOAT (5126) indices -> ValueError
        with self.subTest(case="glb_float_indices"):
            idx_flt = np.array([0.0, 1.0, 2.0], dtype="<f4").tobytes()
            with self.assertRaises(ValueError):
                load_glb_scene_info(_glb_with_indices(idx_flt, 5126))

        # 4. baseColorFactor extreme finite values clamped in float64 -> 0 RuntimeWarning
        with self.subTest(case="glb_extreme_base_color_factor"):
            idx_ok = np.array([0, 1, 2], dtype="<u2").tobytes()
            with warnings.catch_warnings(record=True) as caught:
                warnings.simplefilter("always", RuntimeWarning)
                parts, cols = load_glb_scene_info(_glb_with_indices(idx_ok, 5123, [1e308, -1e308, 0.5, 1.0]))
            rt_warns = [w for w in caught if issubclass(w.category, RuntimeWarning)]
            self.assertEqual(rt_warns, [])
            self.assertIn("tri", parts)
            self.assertAlmostEqual(cols["tri"][0], 1.0, places=5)
            self.assertAlmostEqual(cols["tri"][1], 0.0, places=5)
            self.assertAlmostEqual(cols["tri"][2], 0.5, places=5)

        # 5. Long raw OBJ text (> 5000 chars) does not raise OSError ENAMETOOLONG
        with self.subTest(case="obj_long_raw_text"):
            comment = "# " + ("a" * 5200) + "\n"
            obj_text = comment + "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
            self.assertGreater(len(obj_text), 5000)
            obj_parts = load_obj_meshes(obj_text)
            self.assertIn("mesh", obj_parts)
            self.assertEqual(obj_parts["mesh"][1].shape, (1, 3))

        # 6. voxelize_mesh_to_grid shape / finiteness guards -> ValueError
        tri_v = np.array([[0.0, 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float32)
        tri_f = np.array([[0, 1, 2]], dtype=np.int32)
        for label, verts, wmin, wmax, gshape in (
            ("grid_1000", tri_v, [0, 0, 0], [1, 1, 1], (1000, 1000, 1000)),
            ("grid_zero", tri_v, [0, 0, 0], [1, 1, 1], (0, 0, 0)),
            ("nan_verts", np.array([[float("nan"), 0.0, 0.0], [1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], dtype=np.float32), [0, 0, 0], [1, 1, 1], (8, 8, 8)),
            ("nan_wmin", tri_v, [float("nan"), 0, 0], [1, 1, 1], (8, 8, 8)),
            ("nan_wmax", tri_v, [0, 0, 0], [1, float("inf"), 1], (8, 8, 8)),
        ):
            with self.subTest(case=f"voxelize_{label}"):
                with self.assertRaises(ValueError):
                    voxelize_mesh_to_grid(verts, tri_f, wmin, wmax, gshape)

    def test_pass11_slice_importer_rejects_nan_params(self) -> None:
        import tempfile
        from pathlib import Path
        from PIL import Image
        from engine.slice_importer import import_slices_to_vsvox

        with tempfile.TemporaryDirectory() as td:
            png_path = Path(td) / "strip.png"
            Image.new("RGBA", (8, 8), (200, 100, 50, 255)).save(png_path)
            for label, kwargs in (
                ("nan_canonical_dz", {"canonical_dz": float("nan")}),
                ("inf_canonical_dz", {"canonical_dz": float("inf")}),
                ("zero_canonical_dz", {"canonical_dz": 0.0}),
                ("nan_ao_strength", {"ao_strength": float("nan")}),
                ("neg_ao_strength", {"ao_strength": -0.1}),
                ("nan_normal_sigma", {"normal_sigma": float("nan")}),
                ("neg_normal_sigma", {"normal_sigma": -0.5}),
            ):
                with self.subTest(case=label):
                    with self.assertRaises(ValueError):
                        import_slices_to_vsvox(png_path, slice_size=(4, 4), **kwargs)


if __name__ == "__main__":
    unittest.main()
