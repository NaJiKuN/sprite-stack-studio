"""v1.6.7 Declarative Pixel VFX (`vsvfx/1`), Morphology Rigs, Limb Clearance QA,
Chirality-Safe Orientation Review, SDK Packaging & Ecosystem Contract Tests.

Covers:
1. `engine.vfx_tree`:
   - Bit-exact `mulberry32` golden uint32 vectors (`0`, `42`, `0x1337BEEF`, `0xFFFFFFFF`, `-1`).
   - All 6 built-in presets (`water_impact` has no `decal_scorch`; `cannon_muzzle` &
     `artillery_explosion` have `start_s == 0` and `hit_flash_s == 0, hitstop_s == 0`;
     `armor_hit_spark` has `hit_flash_s > 0, hitstop_s > 0`).
   - `"extends"` preset inheritance, `144`-stop `BUILTIN_PALETTES` Oklab lock,
     `palette_colors` > `palette_id` override, unknown `palette_id` degradation
     (`degraded=True, palette_locked=False`), soft clamps (`total_peak_specks <= 192`,
     `duration_s <= 10.0`, per-node `count <= 48`), structural/NaN/Inf/bool rejections.
   - 4-frame Pillow contact strip (`render_vfx_contact_strip`) with zero leaked handles.
   - `cli.py author-check <vsvfx.json>` (`<= 40` lines, valid/degraded/invalid).
2. `engine.spec_kits`:
   - All 5 new `BUILTIN_TEMPLATES` (`quadruped_walker_rig`, `hexapod_crawler_rig`,
     `winged_flyer_rig`, `axial_serpent_rig`, `mechanical_turret_rig`) compiling directly
     AND via `{"extends": ..., "with": {...}}`.
   - Non-dict `defaults` and non-dict `with` raise `ValueError`.
3. `engine.csg_voxel`, `engine.motion_qa` & `engine.ply_dsl`:
   - `audit_limb_clearance()` catches synthetic `smooth_blend` torso+limb, IK
     `hand_r <-> chest`, `shin_l <-> shin_r`, and multi-part collisions while yielding `0`
     false positives on `infantry_humanoid`, `vg_trooper.json`, and all 5 new morphology rigs.
   - `bone_voxel_keys_by_frame` absent from `.vsvox.json` `motion_meta`.
   - `REPAIR_HINTS` registered for `LIMB_SELF_INTERSECTION` and `LIMB_TIGHT_CLEARANCE`.
4. `engine.mesh_voxelizer` & orientation review:
   - All 8 chirality-consistent presets (`det(M)` & `det(P_sw @ M)`), all 24 right-handed
     `(up, front)` pairs, collinear `ValueError` (Direction A, Direction B, explicit `right`
     and `up`/`front`), and `auto_detect_axis_convention` checking all 8 presets.
   - `render_orientation_review_sheet()` at `z=300` (`5/5` views `opaque_px > 0`),
     programmatic axis-only captions (zero `"Front"`/`"Back"`), `"canonical_voxel_front": "+Y"`.
   - `cli.py look-round --orientation-review --category vehicle`.
   - `cli.py import-3d --axis-convention --orientation-sheet` (both `--format dual` and
     `--format stack` with `0` `.vsvox` left in `out_dir` on `stack`).
5. SDK & bundle packaging:
   - `SpriteStackVfx2D.gd` & `SpriteStackMotion2D.gd` copied by `install-sdk`,
     `export_asset_bundle`, `export_vsvox_to_path_a`, and `tileset_exporter.py`
     (`_CANVAS2D_BUNDLE_SCRIPTS`) — NEVER into `voxel_path_b/`.
6. Protected ecosystem counts & release metadata:
   - Exact `22` CLI subcommands, `20` `/api/v2/*` routes, `22` JS files, `32` `SHELL_URLS`,
     `16` skill `.md` (`SKILL.md <= 140`), `LLM_CONTRACT.md == 143`.
   - `0 res://` in `SpriteStackVfx2D.gd` & `SpriteStackMotion2D.gd` (and `voxel_path_b/*.gd`).
   - `0` internal global `SpriteStackVfx2D` self-refs.
   - `0` SDK `class_name` annotations in `adapters/godot/template_2d/*.gd` (including `SpriteStackVfx2D`).
   - `v286` SW cache (`0` stale `282` in `frontend/`).
   - Apache-2.0 clean-room inspiration credit in `engine/vfx_tree.py`, `SpriteStackVfx2D.gd`,
     and `runtime/sprite_stack_runtime.js`.
   - Gate `G33` registered in `verify_vertical_slice.gd` (`verify_g33_v167.gd` exists).
   - `VERSION == package.json == plugin.json == marketplace.json >= 1.6.7`.

Run:
    python3 -W error::ResourceWarning -m unittest -v tests.test_v167_vfx_qa_playtest
"""

from __future__ import annotations

import copy
import json
import math
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

import numpy as np
from PIL import Image

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server
from engine.csg_voxel import (
    CompiledCsgPart,
    compile_csg_spec,
    compiled_csg_to_vsvox_bytes,
)
from engine.exporter import export_asset_bundle
from engine.map_builder import generate_rts_map
from engine.mesh_voxelizer import (
    _AXIS_PRESETS,
    auto_detect_axis_convention,
    parse_axis_convention,
)
from engine.motion_qa import (
    audit_limb_clearance,
    enrich_vsvox_manifest_with_motion_meta,
    render_orientation_review_sheet,
)
from engine.palette import BUILTIN_PALETTES
from engine.ply_dsl import REPAIR_HINTS
from engine.spec_kits import BUILTIN_TEMPLATES, resolve_spec_inheritance
from engine.spritesheet_exporter import export_vsvox_to_path_a
from engine.tileset_exporter import (
    _CANVAS2D_BUNDLE_SCRIPTS,
    export_vsmap_to_canvas2d_bundle,
)
from engine.types import BakedPart, ViewBundle
from engine.vfx_tree import (
    BUILTIN_VFX_PRESETS,
    MAX_DURATION_S,
    MAX_SPECKS_PER_NODE,
    MAX_TOTAL_PEAK_SPECKS,
    Mulberry32,
    VFX_SCHEMA,
    compile_vfx_tree,
    eval_vfx_envelope,
    get_vfx_preset,
    mulberry32_step,
    render_vfx_contact_strip,
    validate_vfx_tree,
)
from engine.vsvox import write_vsvox_file, write_vsvox_manifest

CLI_PY = REPO_ROOT / "cli.py"
FRONTEND_DIR = REPO_ROOT / "frontend"
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
VFX_GD_PATH = REPO_ROOT / "adapters" / "godot" / "SpriteStackVfx2D.gd"
MOTION_GD_PATH = REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd"
RUNTIME_JS_PATH = REPO_ROOT / "runtime" / "sprite_stack_runtime.js"
VERIFY_VS_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd"
VERIFY_G33_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_g33_v167.gd"
VG_TROOPER_PATH = (
    REPO_ROOT
    / "adapters"
    / "godot"
    / "rts_template"
    / "data"
    / "specs"
    / "vanguard"
    / "vg_trooper.json"
)

NEW_MORPHOLOGY_RIGS: tuple[str, ...] = (
    "quadruped_walker_rig",
    "hexapod_crawler_rig",
    "winged_flyer_rig",
    "axial_serpent_rig",
    "mechanical_turret_rig",
)

P_SW = np.array([[1.0, 0.0, 0.0], [0.0, 0.0, 1.0], [0.0, 1.0, 0.0]], dtype=np.float64)


def _run_cli(*args: str, timeout: int = 90) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-W", "error::ResourceWarning", str(CLI_PY), *args],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _strip_gd_comments(text: str) -> str:
    return "\n".join(line.split("#", 1)[0] for line in text.splitlines())


def _strip_gd_comments_and_strings(text: str) -> str:
    out_lines: list[str] = []
    for line in text.splitlines():
        cleaned = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
        cleaned = re.sub(r"'(?:\\.|[^'\\])*'", "''", cleaned)
        cleaned = cleaned.split("#", 1)[0]
        out_lines.append(cleaned)
    return "\n".join(out_lines)


def _make_minimal_dual_bundle_inputs() -> tuple[list[BakedPart], ViewBundle]:
    blank = np.zeros((4, 4, 4), dtype=np.uint8)
    blank[1:3, 1:3, 3] = 255
    color = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    color[:, 1:3, 1:3, 0] = 200
    color[:, 1:3, 1:3, 1] = 120
    color[:, 1:3, 1:3, 2] = 60
    color[:, 1:3, 1:3, 3] = 255
    normal = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    normal[:, :, :, 2] = 255
    normal[:, :, :, 3] = 255
    emissive = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    team = np.zeros((2, 4, 4, 4), dtype=np.uint8)
    ao = np.ones((2, 4, 4), dtype=np.float32)
    part = BakedPart(
        id="base_hull",
        name="Hull",
        motion_type="static",
        color=color,
        normal=normal,
        emissive=emissive,
        team_mask=team,
        ao=ao,
        tight_box_xy=(0, 0, 4, 4),
        z_start=0,
        z_end=2,
        pivot_xy=(2.0, 2.0),
        attach_offset_xy=(0.0, 0.0),
        z_offset=0,
        grid_size=(4, 4),
    )
    vb = ViewBundle(
        views=[blank.copy(), blank.copy(), blank.copy(), blank.copy()],
        W=4,
        D=4,
        H=4,
        orig_W=4,
        orig_D=4,
        orig_H=4,
        scale_used=1.0,
        had_bg=False,
        raw_bboxes=[(1, 1, 3, 3)] * 4,
    )
    return [part], vb


def _make_simple_part(
    part_id: str,
    occ_slice: tuple[slice, slice, slice],
    grid_shape: tuple[int, int, int] = (12, 12, 12),
    *,
    parent_id: str | None = None,
    parent_idx: int = -1,
    world_pos_vs: tuple[float, float, float] = (0.0, 0.0, 0.0),
    rgb_val: tuple[int, int, int] = (160, 180, 200),
) -> CompiledCsgPart:
    Z, D, W = grid_shape
    occ = np.zeros((Z, D, W), dtype=bool)
    occ[occ_slice] = True
    rgb = np.zeros((Z, D, W, 3), dtype=np.uint8)
    rgb[occ] = np.asarray(rgb_val, dtype=np.uint8)
    return CompiledCsgPart(
        part_id=part_id,
        parent_id=parent_id,
        parent_idx=parent_idx,
        occ=occ,
        rgb=rgb,
        albedo_ao_rgb=None,
        color_tag_ids=np.full((Z, D, W), -1, dtype=np.int16),
        color_tag_names=[],
        team_mask=np.zeros((Z, D, W), dtype=np.float32),
        emissive_mask=np.zeros((Z, D, W), dtype=np.float32),
        material_ids=np.full((Z, D, W), -1, dtype=np.int16),
        pivot_xyz=(W / 2.0, D / 2.0, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        world_pos_vs=world_pos_vs,
    )


def _write_synthetic_asymmetric_obj_bundle(root: pathlib.Path) -> pathlib.Path:
    """Create a tiny self-contained asymmetric Sculta bundle (hull.obj + part_metadata.json)."""
    bundle_dir = root / "sculta_arrow"
    bundle_dir.mkdir(parents=True, exist_ok=True)
    # Asymmetric box elongated along +Z (for glTF Y-up) and wider in X than Z/Y height
    # Vertices define a closed cuboid x in [-1, 1], y in [0, 1.2], z in [-2, 3.5]
    verts = [
        (-1.0, 0.0, -2.0),
        (1.0, 0.0, -2.0),
        (1.0, 1.2, -2.0),
        (-1.0, 1.2, -2.0),
        (-0.5, 0.0, 3.5),
        (0.5, 0.0, 3.5),
        (0.5, 0.8, 3.5),
        (-0.5, 0.8, 3.5),
    ]
    faces = [
        (1, 3, 2), (1, 4, 3),
        (5, 6, 7), (5, 7, 8),
        (1, 2, 6), (1, 6, 5),
        (2, 3, 7), (2, 7, 6),
        (3, 4, 8), (3, 8, 7),
        (4, 1, 5), (4, 5, 8),
    ]
    lines = ["# synthetic asymmetric arrow"]
    for x, y, z in verts:
        lines.append(f"v {x:.4f} {y:.4f} {z:.4f}")
    for a, b, c in faces:
        lines.append(f"f {a} {b} {c}")
    (bundle_dir / "hull.obj").write_text("\n".join(lines) + "\n", encoding="utf-8")
    meta = {
        "asset_id": "arrow_test",
        "W": 16,
        "D": 24,
        "H": 12,
        "axis_convention": "gltf_y_up_pos_z",
        "parts": [
            {
                "id": "hull",
                "name": "Hull",
                "motion_type": "static",
                "parent_id": None,
                "attach_offset": [0.0, 0.0, 0.0],
                "z_offset": 0,
                "pivot": [0.0, 0.0],
            }
        ],
    }
    (bundle_dir / "part_metadata.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    return bundle_dir


class TestVfxTreeV167(unittest.TestCase):
    """`engine.vfx_tree`: mulberry32, presets, Oklab lock, clamping, rejection, strip & author-check."""

    def test_mulberry32_golden_u32_vectors_and_negative_seed(self) -> None:
        goldens: list[tuple[int, list[int]]] = [
            (0, [1144304738, 1416247, 958946056]),
            (42, [0x99E1EF7C, 0x72C32B8A, 0xDA3B32C0, 0xAB73B0AD]),
            (0x1337BEEF, [0x469D145E, 0xDD56A8C5, 0x117735C1, 0x36365668]),
            (0xFFFFFFFF, [3850105811, 813802916, 3073704848]),
            (-1, [3850105811, 813802916, 3073704848]),
        ]
        for seed, expected in goldens:
            with self.subTest(seed=seed):
                st = seed
                rng = Mulberry32(seed)
                got: list[int] = []
                for exp_u in expected:
                    st, u, f = mulberry32_step(st)
                    self.assertEqual(u, exp_u)
                    self.assertAlmostEqual(f, exp_u / 4294967296.0, places=15)
                    self.assertEqual(rng.next_u32(), exp_u)
                    got.append(u)
                self.assertEqual(got, expected)

    def test_all_six_presets_and_semantics(self) -> None:
        expected_presets = {
            "cannon_muzzle",
            "artillery_explosion",
            "armor_hit_spark",
            "emp_pulse",
            "water_impact",
            "building_collapse_dust",
        }
        self.assertEqual(set(BUILTIN_VFX_PRESETS.keys()), expected_presets)

        for name in sorted(expected_presets):
            with self.subTest(preset=name):
                spec = get_vfx_preset(name)
                compiled, rep = compile_vfx_tree(spec)
                self.assertTrue(rep["ok"], rep["errors"])
                self.assertIsNotNone(compiled)
                self.assertFalse(rep["degraded"])
                self.assertTrue(rep["palette_locked"])
                self.assertEqual(rep["budget"]["vram_bytes"], 0)
                self.assertEqual(rep["budget"]["extra_dc"], 0)
                self.assertLessEqual(rep["budget"]["total_peak_specks"], MAX_TOTAL_PEAK_SPECKS)
                self.assertLessEqual(rep["budget"]["duration_s"], MAX_DURATION_S)

                # Locked ramp stops must all belong to resolved palette
                pal_set = {c.lower() for c in rep["resolved_palette_colors"]}
                for node in compiled["nodes"]:
                    for hx in node["ramp"]:
                        self.assertIn(hx.lower(), pal_set)

        # water_impact has NO decal_scorch
        water = BUILTIN_VFX_PRESETS["water_impact"]
        self.assertNotIn("decal_scorch", [n["kind"] for n in water["nodes"]])

        # cannon_muzzle & artillery_explosion: start_s==0 & hit_flash_s==0, hitstop_s==0
        for zero_feel_name in ("cannon_muzzle", "artillery_explosion"):
            p = BUILTIN_VFX_PRESETS[zero_feel_name]
            self.assertEqual(p["game_feel"]["hit_flash_s"], 0.0)
            self.assertEqual(p["game_feel"]["hitstop_s"], 0.0)
            self.assertTrue(any(n["envelope"]["start_s"] == 0.0 for n in p["nodes"]))
        art_nodes = {n["kind"]: n for n in BUILTIN_VFX_PRESETS["artillery_explosion"]["nodes"]}
        for k in ("shockwave", "light_pulse", "decal_scorch", "flash"):
            self.assertEqual(art_nodes[k]["envelope"]["start_s"], 0.0)

        # armor_hit_spark: hit_flash_s > 0, hitstop_s > 0
        spark_gf = BUILTIN_VFX_PRESETS["armor_hit_spark"]["game_feel"]
        self.assertGreater(spark_gf["hit_flash_s"], 0.0)
        self.assertGreater(spark_gf["hitstop_s"], 0.0)

        # Synchronous t==0 envelope check
        ev0 = eval_vfx_envelope(
            {"start_s": 0.0, "appear_s": 0.0, "climax_s": 0.05, "sustain_s": 0.1, "dissipate_s": 0.2},
            0.0,
        )
        self.assertTrue(ev0["active"])
        self.assertGreater(ev0["alpha"], 0.0)

    def test_extends_palette_oklab_lock_override_and_degraded(self) -> None:
        total_stops = sum(len(v["colors"]) for v in BUILTIN_PALETTES.values())
        self.assertEqual(total_stops, 144)

        # extends inherits nodes and merges game_feel
        ext_spec = {
            "extends": "armor_hit_spark",
            "id": "heavy_spark",
            "game_feel": {"camera_kick_px": 4.5},
        }
        compiled, rep = compile_vfx_tree(ext_spec)
        self.assertTrue(rep["ok"], rep["errors"])
        self.assertEqual(compiled["id"], "heavy_spark")
        self.assertEqual(compiled["extends"], "armor_hit_spark")
        self.assertEqual(compiled["game_feel"]["camera_kick_px"], 4.5)
        self.assertGreater(compiled["game_feel"]["hitstop_s"], 0.0)

        # Unknown extends rejected
        bad_ext, bad_rep = compile_vfx_tree({"extends": "no_such_preset"})
        self.assertIsNone(bad_ext)
        self.assertFalse(bad_rep["ok"])

        # palette_colors > palette_id override (even with unknown palette_id)
        override_pal = ["#101820", "#f0b429", "#e03131"]
        ovr_spec = {
            "extends": "cannon_muzzle",
            "palette_id": "nonexistent_palette_id",
            "palette_colors": override_pal,
        }
        ovr_comp, ovr_rep = compile_vfx_tree(ovr_spec)
        self.assertTrue(ovr_rep["ok"], ovr_rep["errors"])
        self.assertTrue(ovr_rep["palette_locked"])
        self.assertFalse(ovr_rep["degraded"])
        self.assertEqual(ovr_rep["palette_source"], "override")
        for node in ovr_comp["nodes"]:
            for hx in node["ramp"]:
                self.assertIn(hx.lower(), override_pal)

        # Unknown palette_id without palette_colors degrades cleanly
        deg_spec = {
            "extends": "cannon_muzzle",
            "palette_id": "mystery_palette_xyz",
        }
        deg_comp, deg_rep = compile_vfx_tree(deg_spec)
        self.assertTrue(deg_rep["ok"], deg_rep["errors"])
        self.assertIsNotNone(deg_comp)
        self.assertTrue(deg_rep["degraded"])
        self.assertFalse(deg_rep["palette_locked"])
        self.assertTrue(len(deg_rep["schema_notes"]) >= 1)

    def test_soft_clamps_and_structural_nan_inf_bool_rejections(self) -> None:
        # Soft clamps: per-node count > 48, peak specks > 192, duration > 10.0
        heavy_nodes = []
        for i in range(6):
            heavy_nodes.append(
                {
                    "id": f"burst_{i}",
                    "kind": "burst",
                    "count": 80,  # clamped to 48 -> 6*48=288 -> capped to 192
                    "radius_px": 240.0,  # clamped to 128
                    "pixel_size": 20,  # clamped to 8
                    "outline_px": 5,  # clamped to 2
                    "ramp": ["#ffffff", "#fee761", "#f77622"],
                    "envelope": {
                        "start_s": 0.0,
                        "appear_s": 1.0,
                        "climax_s": 5.0,
                        "sustain_s": 10.0,
                        "dissipate_s": 20.0,  # scaled down to 10.0
                    },
                }
            )
        clamped_spec = {
            "schema": VFX_SCHEMA,
            "id": "clamped_fx",
            "role": "explosion",
            "palette_id": "endesga32",
            "seed": 7,
            "game_feel": {
                "hit_flash_s": 5.0,
                "hitstop_s": 2.0,
                "camera_kick_px": 99.0,
                "camera_kick_s": 5.0,
            },
            "nodes": heavy_nodes,
        }
        c_out, c_rep = compile_vfx_tree(clamped_spec)
        self.assertTrue(c_rep["ok"], c_rep["errors"])
        self.assertTrue(c_rep["degraded"])
        self.assertLessEqual(c_rep["budget"]["total_peak_specks"], MAX_TOTAL_PEAK_SPECKS)
        self.assertLessEqual(c_rep["budget"]["duration_s"], MAX_DURATION_S)
        for node in c_out["nodes"]:
            self.assertLessEqual(node["count"], MAX_SPECKS_PER_NODE)
            self.assertLessEqual(node["radius_px"], 128.0)
            self.assertLessEqual(node["pixel_size"], 8)
            self.assertLessEqual(node["outline_px"], 2)
        self.assertLessEqual(c_out["game_feel"]["hit_flash_s"], 0.4)
        self.assertLessEqual(c_out["game_feel"]["hitstop_s"], 0.15)
        self.assertLessEqual(c_out["game_feel"]["camera_kick_px"], 12.0)
        self.assertLessEqual(c_out["game_feel"]["camera_kick_s"], 0.5)

        # Rejections: structural / NaN / Inf / bool
        base_valid = get_vfx_preset("armor_hit_spark")
        bad_specs: list[tuple[str, object]] = [
            ("non_dict", ["not", "a", "dict"]),
            ("bad_schema", {**copy.deepcopy(base_valid), "schema": "vsvfx/99"}),
            ("bad_role", {**copy.deepcopy(base_valid), "role": "teleport"}),
            ("bool_seed", {**copy.deepcopy(base_valid), "seed": True}),
            ("float_seed", {**copy.deepcopy(base_valid), "seed": 1.5}),
            ("empty_nodes", {**copy.deepcopy(base_valid), "nodes": []}),
            (
                "too_many_nodes",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [
                        {**copy.deepcopy(base_valid["nodes"][0]), "id": f"n{i}"}
                        for i in range(17)
                    ],
                },
            ),
            (
                "dup_node_id",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [
                        copy.deepcopy(base_valid["nodes"][0]),
                        copy.deepcopy(base_valid["nodes"][0]),
                    ],
                },
            ),
            (
                "bad_kind",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [{**copy.deepcopy(base_valid["nodes"][0]), "kind": "laser_cats"}],
                },
            ),
            (
                "bad_z_layer",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [{**copy.deepcopy(base_valid["nodes"][0]), "z_layer": "sky"}],
                },
            ),
            (
                "non_monotonic_env",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [
                        {
                            **copy.deepcopy(base_valid["nodes"][0]),
                            "envelope": {
                                "start_s": 0.2,
                                "appear_s": 0.1,
                                "climax_s": 0.3,
                                "sustain_s": 0.4,
                                "dissipate_s": 0.5,
                            },
                        }
                    ],
                },
            ),
            (
                "neg_env",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [
                        {
                            **copy.deepcopy(base_valid["nodes"][0]),
                            "envelope": {
                                "start_s": -0.1,
                                "appear_s": 0.0,
                                "climax_s": 0.1,
                                "sustain_s": 0.2,
                                "dissipate_s": 0.3,
                            },
                        }
                    ],
                },
            ),
            (
                "nan_env",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [
                        {
                            **copy.deepcopy(base_valid["nodes"][0]),
                            "envelope": {
                                "start_s": 0.0,
                                "appear_s": math.nan,
                                "climax_s": 0.1,
                                "sustain_s": 0.2,
                                "dissipate_s": 0.3,
                            },
                        }
                    ],
                },
            ),
            (
                "inf_radius",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [{**copy.deepcopy(base_valid["nodes"][0]), "radius_px": math.inf}],
                },
            ),
            (
                "bool_count",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [{**copy.deepcopy(base_valid["nodes"][0]), "count": True}],
                },
            ),
            (
                "bad_hex",
                {
                    **copy.deepcopy(base_valid),
                    "nodes": [{**copy.deepcopy(base_valid["nodes"][0]), "ramp": ["not-a-color"]}],
                },
            ),
            (
                "nan_game_feel",
                {
                    **copy.deepcopy(base_valid),
                    "game_feel": {"hit_flash_s": math.nan},
                },
            ),
            (
                "bool_game_feel",
                {
                    **copy.deepcopy(base_valid),
                    "game_feel": {"hitstop_s": True},
                },
            ),
        ]
        for label, bad in bad_specs:
            with self.subTest(case=label):
                vrep = validate_vfx_tree(bad)  # type: ignore[arg-type]
                self.assertFalse(vrep["ok"], f"Expected rejection for {label}")
                self.assertTrue(len(vrep["errors"]) >= 1)

    def test_contact_strip_and_cli_author_check_vsvfx(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_v167_vfx_") as td:
            root = pathlib.Path(td)

            # 1. Pillow 4-frame contact strip
            comp, rep = compile_vfx_tree(get_vfx_preset("artillery_explosion"))
            self.assertTrue(rep["ok"])
            strip_path = root / "artillery_strip.png"
            sinfo = render_vfx_contact_strip(comp, strip_path)
            self.assertTrue(strip_path.is_file())
            self.assertEqual(len(sinfo["milestones_s"]), 4)
            self.assertGreater(sinfo["peak_active_primitives"], 0)
            with Image.open(strip_path) as im:
                self.assertEqual(im.size, tuple(sinfo["size_wh"]))
                arr = np.asarray(im.convert("RGB"), dtype=np.uint8)
                self.assertGreater(int(arr.std()), 10.0)

            # 2. cli.py author-check on valid, degraded, and invalid vsvfx/1 JSON
            valid_json = root / "valid_fx.json"
            valid_json.write_text(json.dumps(get_vfx_preset("armor_hit_spark")), encoding="utf-8")
            p_ok = _run_cli("author-check", str(valid_json), "--out", str(root / "ac_ok"))
            self.assertEqual(p_ok.returncode, 0, p_ok.stderr or p_ok.stdout)
            lines_ok = [ln for ln in p_ok.stdout.splitlines() if ln.strip()]
            self.assertLessEqual(len(lines_ok), 40)
            j_ok = json.loads(p_ok.stdout)
            self.assertTrue(j_ok["ok"])
            self.assertFalse(j_ok["degraded"])
            self.assertTrue(j_ok["palette_locked"])

            deg_spec = get_vfx_preset("cannon_muzzle")
            deg_spec["palette_id"] = "unknown_pal_999"
            deg_json = root / "deg_fx.json"
            deg_json.write_text(json.dumps(deg_spec), encoding="utf-8")
            p_deg = _run_cli("author-check", str(deg_json), "--out", str(root / "ac_deg"))
            self.assertEqual(p_deg.returncode, 0, p_deg.stderr or p_deg.stdout)
            self.assertLessEqual(len(p_deg.stdout.splitlines()), 40)
            j_deg = json.loads(p_deg.stdout)
            self.assertTrue(j_deg["ok"])
            self.assertTrue(j_deg["degraded"])
            self.assertFalse(j_deg["palette_locked"])

            inv_spec = {"schema": VFX_SCHEMA, "role": "invalid_role", "nodes": []}
            inv_json = root / "inv_fx.json"
            inv_json.write_text(json.dumps(inv_spec), encoding="utf-8")
            p_inv = _run_cli("author-check", str(inv_json), "--out", str(root / "ac_inv"))
            self.assertNotEqual(p_inv.returncode, 0)
            self.assertLessEqual(len(p_inv.stdout.splitlines()), 40)
            j_inv = json.loads(p_inv.stdout)
            self.assertFalse(j_inv["ok"])


class TestMorphologyTemplatesAndClearanceV167(unittest.TestCase):
    """5 new BUILTIN_TEMPLATES, bone+part `audit_limb_clearance()`, sidecar isolation & REPAIR_HINTS."""

    def test_five_new_templates_direct_and_extends_with_and_nondict_errors(self) -> None:
        overrides: dict[str, dict[str, object]] = {
            "quadruped_walker_rig": {"body_color": "#cc4422", "stride_len": 1.8},
            "hexapod_crawler_rig": {"shell_color": "#226688", "lift_h": 1.1},
            "winged_flyer_rig": {"wing_color": "#ddaa33", "flap_deg": 20.0},
            "axial_serpent_rig": {"body_color": "#8833aa", "slither_deg": 12.0},
            "mechanical_turret_rig": {"turret_color": "#5588aa", "radar_speed": 120.0},
        }
        for rig_name in NEW_MORPHOLOGY_RIGS:
            with self.subTest(rig=rig_name):
                self.assertIn(rig_name, BUILTIN_TEMPLATES)

                # 1. Direct compilation
                direct_spec = copy.deepcopy(BUILTIN_TEMPLATES[rig_name])
                resolved_d, _ = resolve_spec_inheritance(direct_spec)
                bundle_d = compile_csg_spec(resolved_d)
                self.assertGreaterEqual(len(bundle_d["parts"]), 1)

                # 2. Via {"extends": rig_name, "with": {...}}
                child_spec = {
                    "schema": "vscsg/2",
                    "asset_id": f"child_{rig_name}",
                    "extends": rig_name,
                    "with": dict(overrides[rig_name]),
                }
                resolved_c, _ = resolve_spec_inheritance(child_spec)
                self.assertNotIn("defaults", resolved_c)
                self.assertNotIn("with", resolved_c)
                # Confirm override actually propagated into resolved spec JSON
                res_txt = json.dumps(resolved_c).lower()
                first_hex = next(
                    v.lower() for v in overrides[rig_name].values() if isinstance(v, str)
                )
                self.assertIn(first_hex, res_txt)

                bundle_c = compile_csg_spec(resolved_c)
                clr = audit_limb_clearance(bundle_c)
                self.assertTrue(clr["ok"], f"False positive on {rig_name}: {clr['failures']}")

        # Non-dict defaults / with raise ValueError
        for bad_val in ([1, 2], "oops", 42, True):
            with self.subTest(bad_defaults=bad_val):
                with self.assertRaises(ValueError):
                    resolve_spec_inheritance(
                        {"schema": "vscsg/2", "asset_id": "x", "defaults": bad_val, "parts": []}
                    )
            with self.subTest(bad_with=bad_val):
                with self.assertRaises(ValueError):
                    resolve_spec_inheritance(
                        {
                            "schema": "vscsg/2",
                            "asset_id": "x",
                            "extends": "quadruped_walker_rig",
                            "with": bad_val,
                        }
                    )

    def test_limb_clearance_zero_false_positives_and_synthetic_catches(self) -> None:
        # 1. REPAIR_HINTS registered for both codes
        self.assertIn("LIMB_SELF_INTERSECTION", REPAIR_HINTS)
        self.assertIn("LIMB_TIGHT_CLEARANCE", REPAIR_HINTS)

        # 2. Zero false positives on infantry_humanoid, vg_trooper.json, and all 5 morphology rigs
        for name in ("infantry_humanoid", *NEW_MORPHOLOGY_RIGS):
            with self.subTest(zero_fp=name):
                res_spec, _ = resolve_spec_inheritance(copy.deepcopy(BUILTIN_TEMPLATES[name]))
                bundle = compile_csg_spec(res_spec)
                clr = audit_limb_clearance(bundle)
                self.assertTrue(clr["ok"], f"{name} clearance failed: {clr['failures']}")
                self.assertEqual(clr["failures"], [])

        if VG_TROOPER_PATH.is_file():
            vg_spec = json.loads(VG_TROOPER_PATH.read_text(encoding="utf-8"))
            vg_res, _ = resolve_spec_inheritance(vg_spec, base_dir=VG_TROOPER_PATH.parent)
            vg_bundle = compile_csg_spec(vg_res)
            vg_clr = audit_limb_clearance(vg_bundle)
            self.assertTrue(vg_clr["ok"], f"vg_trooper clearance failed: {vg_clr['failures']}")
            self.assertEqual(vg_clr["failures"], [])

        # 3. bone_voxel_keys_by_frame absent from .vsvox.json motion_meta
        inf_res, _ = resolve_spec_inheritance(copy.deepcopy(BUILTIN_TEMPLATES["infantry_humanoid"]))
        inf_bundle = compile_csg_spec(inf_res)
        self.assertIn("bone_voxel_keys_by_frame", inf_bundle)
        self.assertNotIn("bone_voxel_keys_by_frame", inf_bundle.get("motion_meta") or {})
        vs_bytes = compiled_csg_to_vsvox_bytes(inf_bundle, precompute_df=False)
        with tempfile.TemporaryDirectory(prefix="vs_v167_meta_") as td:
            vp = write_vsvox_file(pathlib.Path(td) / "inf.vsvox", vs_bytes)
            write_vsvox_manifest(vp, vs_bytes)
            man = enrich_vsvox_manifest_with_motion_meta(vp, inf_bundle)
            self.assertNotIn("bone_voxel_keys_by_frame", man.get("motion_meta") or {})
            disk_man = json.loads((pathlib.Path(td) / "inf.vsvox.json").read_text(encoding="utf-8"))
            self.assertNotIn("bone_voxel_keys_by_frame", disk_man.get("motion_meta") or {})

        # 4. Catch synthetic smooth_blend torso+limb collision
        sb_spec = copy.deepcopy(BUILTIN_TEMPLATES["infantry_humanoid"])
        sb_spec["asset_id"] = "syn_smooth_blend_hit"
        sb_spec["parts"][0]["ops"].append(
            {
                "type": "box",
                "tag": "arms",
                "min": [-2.0, -1.5, 9.0],
                "max": [2.0, 1.5, 13.0],
                "bone": "hand_l",
                "bone_pivot": [3.8, 0.2, 7.4],
                "color": "#ff3333",
            }
        )
        sb_res, _ = resolve_spec_inheritance(sb_spec)
        sb_clr = audit_limb_clearance(compile_csg_spec(sb_res))
        self.assertFalse(sb_clr["ok"], "Expected smooth_blend torso+limb collision catch")
        self.assertTrue(any("chest" in f["pair"] or "hand_l" in f["pair"] for f in sb_clr["failures"]))

        # 5. Catch synthetic IK hand_r <-> chest collision (keep neutral idle clip at frame 0)
        ik_spec = copy.deepcopy(BUILTIN_TEMPLATES["infantry_humanoid"])
        ik_spec["asset_id"] = "syn_ik_hand_chest"
        ik_spec["clips"] = [
            ik_spec["clips"][0],
            {
                "id": "bad_punch",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "frames": 4,
                "ik": {
                    "ik_arm_r": {
                        "target": ["-3.8 + 3.8 * abs(sin(p))", 0.2, "7.4 + 3.6 * abs(sin(p))"]
                    },
                },
            },
        ]
        ik_res, _ = resolve_spec_inheritance(ik_spec)
        ik_clr = audit_limb_clearance(compile_csg_spec(ik_res))
        self.assertFalse(ik_clr["ok"], "Expected IK hand_r <-> chest collision catch")
        self.assertTrue(
            any("chest" in f["pair"] and ("hand_r" in f["pair"] or "forearm_r" in f["pair"]) for f in ik_clr["failures"]),
            f"Unexpected failures: {ik_clr['failures']}",
        )

        # 6. Catch synthetic shin_l <-> shin_r collision
        shin_spec = copy.deepcopy(BUILTIN_TEMPLATES["infantry_humanoid"])
        shin_spec["asset_id"] = "syn_shin_cross"
        shin_spec["clips"] = [
            {
                "id": "bad_cross",
                "part_id": "body",
                "fps": 10.0,
                "loop": True,
                "frames": 4,
                "ik": {
                    "ik_leg_l": {"target": [0.0, 0.0, 1.5]},
                    "ik_leg_r": {"target": [0.0, 0.0, 1.5]},
                },
            }
        ]
        shin_res, _ = resolve_spec_inheritance(shin_spec)
        shin_clr = audit_limb_clearance(compile_csg_spec(shin_res))
        self.assertFalse(shin_clr["ok"], "Expected shin_l <-> shin_r collision catch")
        self.assertTrue(
            any("shin_l" in f["pair"] and "shin_r" in f["pair"] for f in shin_clr["failures"]),
            f"Unexpected failures: {shin_clr['failures']}",
        )

        # 7. Catch synthetic multi-part collision
        hull = _make_simple_part("hull", (slice(0, 6), slice(2, 10), slice(2, 10)))
        turret_bad = _make_simple_part(
            "turret",
            (slice(1, 7), slice(3, 9), slice(3, 9)),
            parent_id=None,
            parent_idx=-1,
        )
        mp_clr = audit_limb_clearance(
            {"asset_id": "syn_multipart", "parts": [hull, turret_bad], "canonical_dz": 1.0}
        )
        self.assertFalse(mp_clr["ok"], "Expected multi-part collision catch")
        self.assertTrue(any(f["scope"] == "part" for f in mp_clr["failures"]))


class TestMeshChiralityAndOrientationReviewV167(unittest.TestCase):
    """8 chirality-clean presets, 24 RH pairs, collinear errors, auto-detect, z=300 sheet & CLI."""

    def test_eight_presets_chirality_and_24_right_handed_pairs(self) -> None:
        z_up_presets = ("z_up_pos_y", "z_up_rot180", "z_up_pos_x", "z_up_neg_x")
        gltf_presets = (
            "gltf_y_up_pos_z",
            "gltf_y_up_rot180",
            "gltf_y_up_pos_x",
            "gltf_y_up_neg_x",
        )
        for name in z_up_presets:
            with self.subTest(preset=name):
                mat = parse_axis_convention(name)
                self.assertAlmostEqual(float(np.linalg.det(mat)), 1.0, places=6)
                self.assertAlmostEqual(float(np.linalg.det(P_SW @ mat)), -1.0, places=6)
                np.testing.assert_allclose(mat, _AXIS_PRESETS[name], atol=1e-9)

        for name in gltf_presets:
            with self.subTest(preset=name):
                mat = parse_axis_convention(name)
                self.assertAlmostEqual(float(np.linalg.det(mat)), -1.0, places=6)
                self.assertAlmostEqual(float(np.linalg.det(P_SW @ mat)), 1.0, places=6)
                np.testing.assert_allclose(mat, _AXIS_PRESETS[name], atol=1e-9)

        # All 24 right-handed orthogonal (up, front) pairs
        signed_axes = ("+x", "-x", "+y", "-y", "+z", "-z")
        pair_count = 0
        for u in signed_axes:
            for f in signed_axes:
                if u[1] == f[1]:
                    continue
                pair_count += 1
                with self.subTest(up=u, front=f):
                    mat = parse_axis_convention({"up": u, "front": f})
                    self.assertAlmostEqual(float(np.linalg.det(mat)), -1.0, places=6)
                    self.assertAlmostEqual(float(np.linalg.det(P_SW @ mat)), 1.0, places=6)
        self.assertEqual(pair_count, 24)

        # Collinear ValueError: Direction A, Direction B, explicit right, and up/front
        for bad_conv in (
            {"x": "+x", "y": "-x", "z": "+z"},
            {"glb_x": "+x", "glb_y": "+x", "glb_z": "+z"},
            {"right": "+x", "front": "+x", "up": "+z"},
            {"up": "+y", "front": "-y"},
        ):
            with self.subTest(collinear=bad_conv):
                with self.assertRaises(ValueError):
                    parse_axis_convention(bad_conv)

    def test_auto_detect_axis_convention_checks_all_eight_presets(self) -> None:
        # Construct an asymmetric box elongated in X=2, Y=6, Z=1 (Z-up) and test target_views
        # that match z_up_rot180 / z_up_pos_x / z_up_neg_x orientations (missed by old candidates[:4]).
        rng = np.random.default_rng(123)
        pts = np.column_stack(
            [
                rng.uniform(-1.0, 1.0, 200),
                rng.uniform(-3.0, 3.0, 200),
                rng.uniform(0.0, 1.0, 200),
            ]
        ).astype(np.float32)
        # Mark asymmetric lobe at (+1, +2.5, +0.9) so yaw rotations are distinguishable
        lobe = np.array([[0.9, 2.8, 0.9]] * 40, dtype=np.float32)
        verts = np.vstack([pts, lobe])
        faces = np.zeros((1, 3), dtype=np.int32)

        W, D, H = 20, 10, 8
        target_mat = _AXIS_PRESETS["z_up_pos_x"]
        tpts = verts @ target_mat.T
        bmin = tpts.min(axis=0)
        bmax = tpts.max(axis=0)
        span = np.maximum(bmax - bmin, 1e-6)
        top = np.zeros((D, W, 4), dtype=np.uint8)
        side = np.zeros((H, D, 4), dtype=np.uint8)
        front = np.zeros((H, W, 4), dtype=np.uint8)
        ux = np.clip(((tpts[:, 0] - bmin[0]) / span[0] * (W - 1)).astype(np.int32), 0, W - 1)
        uy = np.clip(((tpts[:, 1] - bmin[1]) / span[1] * (D - 1)).astype(np.int32), 0, D - 1)
        uz = np.clip(((tpts[:, 2] - bmin[2]) / span[2] * (H - 1)).astype(np.int32), 0, H - 1)
        top[uy, ux, 3] = 255
        side[(H - 1) - uz, (D - 1) - uy, 3] = 255
        front[(H - 1) - uz, ux, 3] = 255

        _, chosen = auto_detect_axis_convention({"hull": (verts, faces)}, target_views=[top, side, front])
        self.assertTrue(
            chosen.startswith("z_up_"),
            f"Expected z_up_* candidate (all 8 checked), got {chosen}",
        )
        self.assertEqual(chosen, "z_up_pos_x")

    def test_orientation_review_z300_and_cli_look_round_and_import_3d(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_v167_orient_") as td:
            root = pathlib.Path(td)

            # 1. z=300 centered orientation review sheet (5/5 opaque_px > 0, no "Front"/"Back")
            part_hi = _make_simple_part(
                "hi_alt",
                (slice(2, 10), slice(2, 10), slice(2, 10)),
                world_pos_vs=(0.0, 0.0, 300.0),
            )
            res = render_orientation_review_sheet(
                [part_hi],
                root / "z300",
                asset_id="high_alt_test",
                category="vehicle",
            )
            self.assertEqual(res["canonical_voxel_front"], "+Y")
            self.assertEqual(len(res["views"]), 5)
            for v in res["views"]:
                self.assertGreater(v["opaque_px"], 0, f"Blank panel at z=300: {v}")
                self.assertNotIn("front", v["caption"].lower())
                self.assertNotIn("back", v["caption"].lower())
            self.assertTrue(pathlib.Path(res["sheet_path"]).is_file())
            self.assertTrue(pathlib.Path(res["json_path"]).is_file())

            # 2. cli.py look-round --orientation-review --category vehicle
            lr_out = root / "lr_out"
            p_lr = _run_cli(
                "look-round",
                str(ASSETS_DIR / "grizzly_v2.vsvox"),
                "--out",
                str(lr_out),
                "--orientation-review",
                "--category",
                "vehicle",
            )
            self.assertEqual(p_lr.returncode, 0, p_lr.stderr or p_lr.stdout)
            lr_jsons = list(lr_out.glob("*_orientation_review.json"))
            lr_pngs = list(lr_out.glob("*_orientation_review.png"))
            self.assertEqual(len(lr_jsons), 1)
            self.assertEqual(len(lr_pngs), 1)
            lr_meta = json.loads(lr_jsons[0].read_text(encoding="utf-8"))
            self.assertEqual(lr_meta["canonical_voxel_front"], "+Y")
            self.assertEqual(lr_meta["category"], "vehicle")
            for v in lr_meta["views"]:
                self.assertGreater(v["opaque_px"], 0)
                self.assertNotIn("front", v["caption"].lower())
                self.assertNotIn("back", v["caption"].lower())

            # 3. cli.py import-3d --axis-convention --orientation-sheet (--format dual & --format stack)
            sculta_dir = _write_synthetic_asymmetric_obj_bundle(root)

            dual_out = root / "imp_dual"
            p_dual = _run_cli(
                "import-3d",
                str(sculta_dir),
                "--out",
                str(dual_out),
                "--format",
                "dual",
                "--axis-convention",
                "gltf_y_up_pos_z",
                "--orientation-sheet",
                "--category",
                "vehicle",
                "--no-runtime",
            )
            self.assertEqual(p_dual.returncode, 0, p_dual.stderr or p_dual.stdout)
            self.assertGreaterEqual(len(list(dual_out.glob("*.vsvox"))), 1)
            self.assertEqual(len(list(dual_out.glob("*_orientation_review.png"))), 1)
            self.assertEqual(len(list(dual_out.glob("*_orientation_review.json"))), 1)

            stack_out = root / "imp_stack"
            p_stack = _run_cli(
                "import-3d",
                str(sculta_dir),
                "--out",
                str(stack_out),
                "--format",
                "stack",
                "--axis-convention",
                "z_up_pos_y",
                "--orientation-sheet",
                "--category",
                "vehicle",
                "--no-runtime",
            )
            self.assertEqual(p_stack.returncode, 0, p_stack.stderr or p_stack.stdout)
            self.assertEqual(list(stack_out.glob("*.vsvox")), [], "Expected 0 .vsvox files on --format stack")
            self.assertEqual(len(list(stack_out.glob("*_orientation_review.png"))), 1)
            self.assertEqual(len(list(stack_out.glob("*_orientation_review.json"))), 1)


class TestSdkPackagingAndEcosystemV167(unittest.TestCase):
    """SDK/bundle script copying, protected counts, cache v286, Apache-2.0 credit, G33 & VERSION."""

    def test_vfx_and_motion_gd_copied_everywhere_never_voxel_path_b(self) -> None:
        self.assertIn("SpriteStackMotion2D.gd", _CANVAS2D_BUNDLE_SCRIPTS)
        self.assertIn("SpriteStackVfx2D.gd", _CANVAS2D_BUNDLE_SCRIPTS)

        with tempfile.TemporaryDirectory(prefix="vs_v167_sdk_") as td:
            root = pathlib.Path(td)

            # 1. install-sdk --clean --with-2d-template
            sdk_out = root / "addons" / "voxel_path_b"
            proc = _run_cli("install-sdk", "--out", str(sdk_out), "--clean", "--with-2d-template")
            self.assertEqual(proc.returncode, 0, proc.stderr or proc.stdout)
            pa_dir = root / "addons" / "sprite_stack_2d"
            for fn in ("SpriteStackMotion2D.gd", "SpriteStackVfx2D.gd"):
                self.assertTrue((pa_dir / fn).is_file())
                self.assertFalse((sdk_out / fn).exists())

            # 2. export_vsvox_to_path_a(..., include_godot_adapter=True)
            pa_bundle = root / "pa_bundle"
            export_vsvox_to_path_a(
                ASSETS_DIR / "grizzly_v2.vsvox",
                pa_bundle,
                include_godot_adapter=True,
            )
            for fn in ("SpriteStackMotion2D.gd", "SpriteStackVfx2D.gd"):
                self.assertTrue((pa_bundle / "godot" / fn).is_file())
                self.assertFalse((pa_bundle / "godot" / "voxel_path_b" / fn).exists())

            # 3. export_asset_bundle(..., export_format="dual", include_godot_adapter=True)
            parts, vb = _make_minimal_dual_bundle_inputs()
            dual_bundle = root / "dual_bundle"
            export_asset_bundle(
                parts,
                vb,
                {"slice_count": 2},
                dual_bundle,
                "vfx_smoke",
                include_runtime=False,
                include_godot_adapter=True,
                export_format="dual",
                precompute_df="off",
            )
            for fn in ("SpriteStackMotion2D.gd", "SpriteStackVfx2D.gd"):
                self.assertTrue((dual_bundle / "godot" / fn).is_file())
                self.assertFalse((dual_bundle / "godot" / "voxel_path_b" / fn).exists())

            # 4. tileset_exporter.export_vsmap_to_canvas2d_bundle
            mini_map = generate_rts_map(
                name="vfx_pkg_map",
                biome="temperate",
                players=2,
                seed=7,
                grid_w=33,
                grid_d=33,
                cell_size=8.0,
                splat_size=32,
            )
            t2d_bundle = root / "t2d_bundle"
            export_vsmap_to_canvas2d_bundle(mini_map, t2d_bundle, bundle_scripts=True)
            for fn in ("SpriteStackMotion2D.gd", "SpriteStackVfx2D.gd"):
                found = list(t2d_bundle.rglob(fn))
                self.assertTrue(len(found) >= 1, f"Missing {fn} in export-terrain-2d bundle")
                self.assertFalse(any("voxel_path_b" in p.parts for p in found))

    def test_protected_counts_self_refs_cache_attribution_g33_and_version(self) -> None:
        # 22 CLI subcommands
        cli_text = CLI_PY.read_text(encoding="utf-8")
        cli_cmds = re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)
        self.assertEqual(len(cli_cmds), 22, f"Expected 22 CLI subcommands, got {len(cli_cmds)}: {cli_cmds}")

        # 20 /api/v2/* routes
        v2_routes = sorted(
            p for p in server.app.openapi().get("paths", {}).keys() if p.startswith("/api/v2/")
        )
        self.assertEqual(len(v2_routes), 20, f"Expected 20 /api/v2/* routes, got {len(v2_routes)}")

        # 22 JS files
        js_files = sorted(
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22, f"Expected 22 JS files, got {len(js_files)}")
        self.assertEqual([p.name for p in js_files if "three" in p.name.lower()], [])

        # 32 SHELL_URLS + v286 cache + 0 stale 282 in frontend/
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        shell_match = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_match)
        shell_urls = re.findall(r'"([^"]+)"', shell_match.group(1))
        self.assertEqual(len(shell_urls), 32, f"Expected 32 SHELL_URLS, got {len(shell_urls)}")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v286";', sw_text)
        self.assertIn("?v=286", (FRONTEND_DIR / "index.html").read_text(encoding="utf-8"))
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if fp.is_file() and fp.suffix in {".js", ".html", ".css", ".webmanifest"}:
                txt = fp.read_text(encoding="utf-8")
                self.assertNotIn("282", txt, f"Stale 282 reference in {fp}")

        # >= 16 skill .md files, every SKILL.md <= 140
        skills_md = sorted((REPO_ROOT / "skills").rglob("*.md"))
        self.assertGreaterEqual(len(skills_md), 16, f"Expected >= 16 skills/**/*.md files, got {len(skills_md)}")
        skill_entries = sorted((REPO_ROOT / "skills").glob("*/SKILL.md"))
        self.assertGreaterEqual(len(skill_entries), 5)
        for sp in skill_entries:
            self.assertLessEqual(len(sp.read_text(encoding="utf-8").splitlines()), 140, str(sp))

        # LLM_CONTRACT.md == 143
        llm_contract = REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md"
        self.assertEqual(len(llm_contract.read_text(encoding="utf-8").splitlines()), 143)

        # 0 res:// in SpriteStackVfx2D.gd, SpriteStackMotion2D.gd, and voxel_path_b/*.gd
        vfx_gd_text = VFX_GD_PATH.read_text(encoding="utf-8")
        motion_gd_text = MOTION_GD_PATH.read_text(encoding="utf-8")
        self.assertNotIn("res://", vfx_gd_text)
        self.assertNotIn("res://", motion_gd_text)
        for vp in sorted((REPO_ROOT / "adapters" / "godot" / "voxel_path_b").glob("*.gd")):
            self.assertNotIn("res://", vp.read_text(encoding="utf-8"), str(vp))

        # 0 internal global SpriteStackVfx2D self-refs
        vfx_code = _strip_gd_comments_and_strings(vfx_gd_text)
        vfx_code_no_decl = re.sub(
            r"^\s*class_name\s+SpriteStackVfx2D\b.*$", "", vfx_code, flags=re.MULTILINE
        )
        self.assertIsNone(
            re.search(r"\bSpriteStackVfx2D\b", vfx_code_no_decl),
            "Internal global self-reference to SpriteStackVfx2D breaks class_name stripping",
        )

        # 0 SDK class_name annotations in template_2d/*.gd (including SpriteStackVfx2D)
        sdk_names = (
            r"VoxelTerrainCanvas2D|SpriteStack2D|SpriteStackMotion2D|SpriteStackVfx2D|"
            r"SpriteStackBatch2D|BuoyancyBody2D|VoxelWorldBatch3D|VoxelViewportRig|HeightMapTerrain"
        )
        type_annot_re = re.compile(rf"(?::\s*|\bas\s+|\bis\s+)(?:{sdk_names})\b")
        sdk_class_re = re.compile(rf"\b(?:{sdk_names})\b")
        for gp in sorted((REPO_ROOT / "adapters" / "godot" / "template_2d").glob("*.gd")):
            code = _strip_gd_comments(gp.read_text(encoding="utf-8"))
            self.assertIsNone(type_annot_re.search(code), f"Forbidden SDK annotation in {gp.name}")
            self.assertFalse(
                re.search(r"^\s*class_name\s+", code, flags=re.MULTILINE) and sdk_class_re.search(code),
                f"Unexpected SDK class_name declaration in {gp.name}",
            )

        # Apache-2.0 clean-room inspiration credit in Python, GDScript & JS
        vfx_py_text = (REPO_ROOT / "engine" / "vfx_tree.py").read_text(encoding="utf-8")
        runtime_js_text = RUNTIME_JS_PATH.read_text(encoding="utf-8")
        for label, txt in (
            ("engine/vfx_tree.py", vfx_py_text),
            ("adapters/godot/SpriteStackVfx2D.gd", vfx_gd_text),
            ("runtime/sprite_stack_runtime.js", runtime_js_text),
        ):
            self.assertIn("OpenDCAI/GameFactory-3A", txt, f"Missing GameFactory-3A credit in {label}")
            self.assertIn("Apache-2.0", txt, f"Missing Apache-2.0 credit in {label}")

        # Gate G33 registered
        self.assertTrue(VERIFY_G33_PATH.is_file(), f"Missing gate script {VERIFY_G33_PATH}")
        vs_text = VERIFY_VS_PATH.read_text(encoding="utf-8")
        self.assertIn("verify_g33_v167.gd", vs_text)
        self.assertIn("G33", vs_text)

        # Version parity >= 1.6.7
        ver_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        self.assertEqual(ver_txt, pkg.get("version"))
        self.assertEqual(ver_txt, plugin.get("version"))
        self.assertEqual(ver_txt, mkt.get("metadata", {}).get("version"))
        self.assertEqual(ver_txt, mkt.get("plugins", [{}])[0].get("version"))
        parsed = tuple(int(x) for x in ver_txt.split("."))
        self.assertGreaterEqual(parsed, (1, 6, 7), f"Expected version >= 1.6.7, got {ver_txt}")


if __name__ == "__main__":
    unittest.main()
