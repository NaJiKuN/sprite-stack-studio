#!/usr/bin/env python3
"""VoxelStack Studio v1.7.0 — Real Cross-Runtime Mutation Gate Audit (`mutation_gate_audit.py`).

Clean-Room MIT licensed implementation inspired by algorithmic concepts from
`sp00nznet/tiberiansun-recomp` (MIT).

Runs BOTH an unmutated positive control (`PASS`) AND a targeted mutant (`FAIL` with exact
expected diagnostic code) for all 10 conformance mutations `M01..M10` against the real
production Python, Node.js ESM, and Godot 4.4.1 headless runtimes inside a temporary
directory cleaned unconditionally in `try/finally` (0 B repo writes).

CLI:
    python3 scripts/mutation_gate_audit.py [--json]
    Exits 0 iff 10/10 positive controls PASS and 10/10 mutants are KILLED with exact codes.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest.mock
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

CONFORMANCE_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "conformance_v170.json"
GODOT_PROJECT_DIR = REPO_ROOT / "adapters" / "godot"
LOCKSTEP_CLI = REPO_ROOT / "scripts" / "lockstep_forensics.py"
RUNTIME_SS_JS = REPO_ROOT / "runtime" / "sprite_stack_runtime.js"
RUNTIME_GL_JS = REPO_ROOT / "runtime" / "voxel_gl_runtime.js"
MOTION_GD = REPO_ROOT / "adapters" / "godot" / "SpriteStackMotion2D.gd"
CAMERA_RIG_GD = REPO_ROOT / "adapters" / "godot" / "template_2d" / "Game2DCameraRig.gd"


def _load_conformance() -> dict[str, Any]:
    return json.loads(CONFORMANCE_PATH.read_text(encoding="utf-8"))


def _strip_class_name(src: str) -> str:
    lines = []
    for line in src.splitlines():
        if line.startswith("class_name "):
            lines.append("# " + line)
        else:
            lines.append(line)
    return "\n".join(lines) + ("\n" if src.endswith("\n") else "")


def _check_m01_mulberry32(tmp_dir: Path) -> dict[str, Any]:
    from engine.vfx_tree import mulberry32_step

    py_seq: list[int] = []
    st = 1337
    for _ in range(8):
        st, raw, _u = mulberry32_step(st)
        py_seq.append(int(raw))

    def _run_node(js_path: Path) -> tuple[bool, str]:
        script = (
            f"import {{ mulberry32Step }} from {json.dumps(js_path.as_uri())};\n"
            "let st = 1337;\n"
            "const out = [];\n"
            "for (let i = 0; i < 8; i++) {\n"
            "  const r = mulberry32Step(st);\n"
            "  st = r.state;\n"
            "  out.push(r.u32);\n"
            "}\n"
            "console.log(JSON.stringify(out));\n"
        )
        proc = subprocess.run(
            ["node", "--input-type=module", "-e", script],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        if proc.returncode != 0:
            return False, "ERR_MULBERRY32_PARITY"
        js_seq = json.loads(proc.stdout.strip())
        ok = (len(js_seq) == len(py_seq)) and all(int(a) == int(b) for a, b in zip(py_seq, js_seq))
        return ok, "" if ok else "ERR_MULBERRY32_PARITY"

    src_text = RUNTIME_SS_JS.read_text(encoding="utf-8")
    pos_js = tmp_dir / "ss_pos.mjs"
    mut_js = tmp_dir / "ss_mut.mjs"
    pos_js.write_text(src_text, encoding="utf-8")
    needle = "0x6D2B79F5"
    if needle not in src_text:
        return {
            "id": "M01_MULBERRY32_DRIFT",
            "expected_code": "ERR_MULBERRY32_PARITY",
            "positive_ok": False,
            "mutant_killed": False,
            "mutant_code": "ERR_MUTATION_ANCHOR_MISSING",
            "detail": f"Anchor {needle} missing",
        }
    mut_js.write_text(src_text.replace(needle, "0x6D2B79F4", 1), encoding="utf-8")

    pos_ok, pos_code = _run_node(pos_js)
    mut_ok, mut_code = _run_node(mut_js)
    return {
        "id": "M01_MULBERRY32_DRIFT",
        "expected_code": "ERR_MULBERRY32_PARITY",
        "positive_ok": pos_ok and pos_code == "",
        "mutant_killed": (not mut_ok) and mut_code == "ERR_MULBERRY32_PARITY",
        "mutant_code": mut_code,
    }


def _check_m02_ground_z_detached() -> dict[str, Any]:
    from engine.csg_voxel import compile_csg_spec
    from engine.ply_dsl import audit_rig_geometry

    def _run_spec(attach_z: float) -> tuple[bool, str]:
        spec = {
            "schema": "vscsg/2",
            "asset_id": "mut_m02_vehicle",
            "canonical_size": [12, 12, 10],
            "canonical_dz": 1.0,
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "layer_id": 0,
                    "attach_xyz": [0.0, 0.0, attach_z],
                    "pivot_xyz": [0.0, 0.0, 0.0],
                    "ops": [
                        {
                            "op": "add",
                            "type": "box",
                            "min": [-4.0, -3.0, 0.0],
                            "max": [4.0, 3.0, 4.0],
                            "color": "#6b7b8c",
                        }
                    ],
                }
            ],
        }
        compiled = compile_csg_spec(spec, strict=True)
        diags = audit_rig_geometry(compiled["parts"], canonical_dz=1.0, role="vehicle")
        codes = [str(d.get("code", "")) for d in diags]
        if "GROUND_Z_DETACHED" in codes:
            return False, "GROUND_Z_DETACHED"
        return True, ""

    pos_ok, pos_code = _run_spec(0.0)
    mut_ok, mut_code = _run_spec(5.0)
    return {
        "id": "M02_GROUND_Z_DETACHED",
        "expected_code": "GROUND_Z_DETACHED",
        "positive_ok": pos_ok and pos_code == "",
        "mutant_killed": (not mut_ok) and mut_code == "GROUND_Z_DETACHED",
        "mutant_code": mut_code,
    }


def _check_m03_subpixel_2x_misalign(tmp_dir: Path, conf: dict[str, Any]) -> dict[str, Any]:
    from engine.csg_voxel import compile_csg_spec, compiled_csg_to_vsvox_bytes
    from engine.inverse_ref import render_parts_orthographic_dda
    from engine.spritesheet_exporter import export_vsvox_spritesheet

    min_iou = float(conf["subpixel_2x"]["min_iou_vs_gt_2x"])

    def _box_spec(scale: float) -> dict[str, Any]:
        return {
            "schema": "vscsg/2",
            "asset_id": "m03_oblique_box",
            "canonical_size": [int(12 * scale), int(8 * scale), int(8 * scale)],
            "canonical_dz": 1.0,
            "default_elev_deg": 35.0,
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "attach_xyz": [0.0, 0.0, 0.0],
                    "pivot_xyz": [0.0, 0.0, 0.0],
                    "ops": [
                        {
                            "op": "add",
                            "type": "box",
                            "min": [-5.0 * scale, -3.0 * scale, 0.0],
                            "max": [5.0 * scale, 3.0 * scale, 6.0 * scale],
                            "color": "#8caac8",
                        }
                    ],
                }
            ],
        }

    comp_1x = compile_csg_spec(_box_spec(1.0), strict=True)
    comp_2x = compile_csg_spec(_box_spec(2.0), strict=True)
    raw = compiled_csg_to_vsvox_bytes(comp_1x)
    vsvox_path = tmp_dir / "m03_box.vsvox"
    vsvox_path.write_bytes(raw)
    gt_parts = comp_2x["parts"]

    def _eval_iou(out_dir: Path, patch_offsets: tuple[tuple[float, float], ...] | None) -> tuple[bool, str, float]:
        out_dir.mkdir(parents=True, exist_ok=True)
        if patch_offsets is not None:
            with unittest.mock.patch(
                "engine.spritesheet_exporter.SUBPIXEL_4PASS_DDA_OFFSETS", patch_offsets
            ):
                res = export_vsvox_spritesheet(
                    vsvox_path,
                    out_dir,
                    dirs=24,
                    shadow="none",
                    outline=0,
                    maps=(),
                    hd_subpixel_2x=True,
                    emit_aseprite_json=False,
                )
        else:
            res = export_vsvox_spritesheet(
                vsvox_path,
                out_dir,
                dirs=24,
                shadow="none",
                outline=0,
                maps=(),
                hd_subpixel_2x=True,
                emit_aseprite_json=False,
            )

        meta = res
        sheet = np.asarray(Image.open(out_dir / meta["sheet_file"]).convert("RGBA"), dtype=np.uint8)
        cell_w, cell_h = int(meta["cell_size"][0]), int(meta["cell_size"][1])
        stride_y = int(meta["stride"][1])
        cx2 = float(meta["anchor_px"][0])
        cy2 = float(meta["anchor_px"][1])
        elev = float(meta.get("elev_deg", 35.0))

        # Test exact 15, 30, 45 deg (dir row indices 1, 2, 3 at dirs=24)
        ious: list[float] = []
        for d_idx, yaw_deg in ((1, 15.0), (2, 30.0), (3, 45.0)):
            y0 = d_idx * stride_y
            crop = sheet[y0 : y0 + cell_h, 0:cell_w]
            m_pred = crop[..., 3] > 0
            dda_gt = render_parts_orthographic_dda(
                gt_parts,
                canvas_hw=(cell_h, cell_w),
                yaw_deg=yaw_deg,
                elev_deg=elev,
                canonical_dz=1.0,
                cam_center_vs=(0.0, 0.0, 0.0),
                screen_center_xy=(cx2, cy2),
                shaded=False,
            )
            m_gt = np.asarray(dda_gt["alpha"], dtype=np.float32) > 0.5
            inter = int((m_pred & m_gt).sum())
            union = int((m_pred | m_gt).sum())
            ious.append(float(inter) / float(max(1, union)))
        worst_iou = min(ious)
        ok = worst_iou >= min_iou
        return ok, "" if ok else "ERR_SUBPIXEL_2X_ALIGN", worst_iou

    pos_ok, pos_code, pos_iou = _eval_iou(tmp_dir / "m03_pos", None)
    mut_ok, mut_code, mut_iou = _eval_iou(
        tmp_dir / "m03_mut", ((0.0, 0.0), (-0.5, 0.0), (0.0, -0.5), (-0.5, -0.5))
    )
    return {
        "id": "M03_SUBPIXEL_2X_MISALIGN",
        "expected_code": "ERR_SUBPIXEL_2X_ALIGN",
        "positive_ok": pos_ok and pos_code == "",
        "mutant_killed": (not mut_ok) and mut_code == "ERR_SUBPIXEL_2X_ALIGN",
        "mutant_code": mut_code,
        "positive_min_iou": round(pos_iou, 6),
        "mutant_min_iou": round(mut_iou, 6),
    }


def _check_m04_palette_leak(conf: dict[str, Any]) -> dict[str, Any]:
    from engine.exporter import measure_hd_edge_quality, subpixel_hd_2x_volume

    max_off = int(conf["subpixel_2x"]["max_off_palette_pixels"])
    pal = [(60, 120, 180), (200, 180, 90)]
    c_vol = np.zeros((4, 8, 8, 4), dtype=np.uint8)
    c_vol[0:4, 2:6, 2:6] = (60, 120, 180, 255)
    c_vol[2:4, 3:5, 3:5] = (200, 180, 90, 255)
    n_vol = np.zeros_like(c_vol)
    n_vol[c_vol[..., 3] > 0] = (128, 128, 255, 255)

    c2, _n2, _cs2, _stats = subpixel_hd_2x_volume(c_vol, n_vol)
    img_pos = c2[2].copy()
    q_pos = measure_hd_edge_quality(img_pos, ref_palette_rgb=pal)
    pos_ok = int(q_pos["off_palette_pixels"]) <= max_off

    img_mut = c2[2].copy()
    # Inject 1 blended off-palette pixel on an opaque body pixel.
    ys, xs = np.where(img_mut[..., 3] == 255)
    img_mut[ys[0], xs[0], :3] = (123, 45, 67)
    q_mut = measure_hd_edge_quality(img_mut, ref_palette_rgb=pal)
    mut_ok = int(q_mut["off_palette_pixels"]) <= max_off
    mut_code = "" if mut_ok else "ERR_PALETTE_LEAK"

    return {
        "id": "M04_SUBPIXEL_PALETTE_LEAK",
        "expected_code": "ERR_PALETTE_LEAK",
        "positive_ok": pos_ok,
        "mutant_killed": (not mut_ok) and mut_code == "ERR_PALETTE_LEAK",
        "mutant_code": mut_code,
    }


def _check_m06_vfx_hard_cut_tail() -> dict[str, Any]:
    from engine.vfx_tree import audit_vfx_visual_qa, compile_vfx_tree, get_vfx_preset

    def _run(mutate: bool) -> tuple[bool, str]:
        spec = get_vfx_preset("armor_hit_spark")
        if mutate:
            for node in spec.get("nodes", []):
                env = node.get("envelope")
                if isinstance(env, dict) and node.get("kind") != "light_pulse":
                    env["dissipate_s"] = round(float(env["sustain_s"]) + 0.005, 6)
        compiled, report = compile_vfx_tree(spec)
        if not report.get("ok") or compiled is None:
            return False, "ERR_VFX_COMPILE"
        qa = audit_vfx_visual_qa(compiled)
        if qa.get("hard_cut_tail") or not qa.get("end_empty_ok", True):
            return False, "ERR_VFX_HARD_CUT_TAIL"
        return bool(qa.get("ok")), ""

    pos_ok, pos_code = _run(False)
    mut_ok, mut_code = _run(True)
    return {
        "id": "M06_VFX_HARD_CUT_TAIL",
        "expected_code": "ERR_VFX_HARD_CUT_TAIL",
        "positive_ok": pos_ok and pos_code == "",
        "mutant_killed": (not mut_ok) and mut_code == "ERR_VFX_HARD_CUT_TAIL",
        "mutant_code": mut_code,
    }


def _check_m09_node_presenter(tmp_dir: Path, conf: dict[str, Any]) -> tuple[bool, bool, str]:
    max_err = float(conf["presenter"]["max_coord_inverse_err_px"])
    viewports = conf["presenter"]["viewports"]

    rt_src = REPO_ROOT / "runtime"
    rt_pos = tmp_dir / "rt_pos"
    rt_mut = tmp_dir / "rt_mut"
    shutil.copytree(rt_src, rt_pos)
    shutil.copytree(rt_src, rt_mut)

    pos_js = rt_pos / "voxel_gl_runtime.js"
    mut_js = rt_mut / "voxel_gl_runtime.js"
    src_text = pos_js.read_text(encoding="utf-8")
    needle = "const ux = (sx - rect.x) / Math.max(1, rect.w);"
    if needle not in src_text:
        return False, False, "ERR_MUTATION_ANCHOR_MISSING"
    mut_js.write_text(
        src_text.replace(needle, "const ux = sx / Math.max(1, rect.w);", 1),
        encoding="utf-8",
    )

    def _run_node(js_path: Path) -> tuple[bool, str]:
        script = (
            f"import {{ computePresentRect, screenToGamePx }} from {json.dumps(js_path.as_uri())};\n"
            f"const viewports = {json.dumps(viewports)};\n"
            f"const maxErr = {max_err!r};\n"
            "const srcW = 640, srcH = 360;\n"
            "let ok = true;\n"
            "for (const [dw, dh] of viewports) {\n"
            "  for (const mode of [1, 2, 3]) {\n"
            "    const r = computePresentRect(srcW, srcH, dw, dh, mode);\n"
            "    const gx = 123.5, gy = 217.25;\n"
            "    const sx = r.x + (gx / srcW) * r.w;\n"
            "    const sy = r.y + (gy / srcH) * r.h;\n"
            "    const inv = screenToGamePx(sx, sy, srcW, srcH, dw, dh, mode);\n"
            "    const err = Math.hypot(inv.gameX - gx, inv.gameY - gy);\n"
            "    if (!inv.inBounds || err > maxErr) ok = false;\n"
            "  }\n"
            "}\n"
            "console.log(ok ? 'OK' : 'DRIFT');\n"
        )
        proc = subprocess.run(
            ["node", "--input-type=module", "-e", script],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"M09 Node import/runtime error: {proc.stderr.strip()}")
        is_ok = proc.stdout.strip() == "OK"
        return is_ok, "" if is_ok else "ERR_PRESENTER_COORD_DRIFT"

    pos_ok, pos_code = _run_node(pos_js)
    mut_ok, mut_code = _run_node(mut_js)
    return (pos_ok and pos_code == ""), ((not mut_ok) and mut_code == "ERR_PRESENTER_COORD_DRIFT"), mut_code


def _run_godot_batch(tmp_dir: Path, conf: dict[str, Any]) -> dict[str, Any]:
    """Run M05, M07, M08, and M09 (Godot side) in one fast headless Godot invocation."""
    motion_src = _strip_class_name(MOTION_GD.read_text(encoding="utf-8"))
    cam_src = _strip_class_name(CAMERA_RIG_GD.read_text(encoding="utf-8"))

    motion_pos = tmp_dir / "motion_pos.gd"
    motion_m07 = tmp_dir / "motion_m07_mut.gd"
    motion_m08 = tmp_dir / "motion_m08_mut.gd"
    cam_pos = tmp_dir / "cam_pos.gd"
    cam_m09 = tmp_dir / "cam_m09_mut.gd"

    motion_pos.write_text(motion_src, encoding="utf-8")
    cam_pos.write_text(cam_src, encoding="utf-8")

    # M07 mutant: freeze burrow clip_z_offset to 0.0 during DIGGING_IN
    m07_needle = "\t\t\t\t\t\tclip_z_offset = burrow_depth_vox"
    if m07_needle not in motion_src:
        raise RuntimeError("M07 anchor missing in SpriteStackMotion2D.gd")
    motion_m07.write_text(
        motion_src.replace(m07_needle, "\t\t\t\t\t\tclip_z_offset = 0.0", 1),
        encoding="utf-8",
    )

    # M08 mutant: bypass limit_length in JumpjetBody2D
    m08_needle = "shear_xy = _Math.safe_v2(fwd * pitch_lean + rgt * bank_lean, Vector2.ZERO).limit_length(safe_max)"
    if m08_needle not in motion_src:
        raise RuntimeError("M08 anchor missing in SpriteStackMotion2D.gd")
    motion_m08.write_text(
        motion_src.replace(
            m08_needle,
            "shear_xy = _Math.safe_v2(fwd * pitch_lean + rgt * bank_lean, Vector2.ZERO) * 4.0",
            1,
        ),
        encoding="utf-8",
    )

    # M09 Godot mutant: drop letterbox offset in screen_to_game_px
    m09_needle = "var ux: float = (screen_xy.x - pr.position.x) / maxf(1.0, pr.size.x)"
    if m09_needle not in cam_src:
        raise RuntimeError("M09 anchor missing in Game2DCameraRig.gd")
    cam_m09.write_text(
        cam_src.replace(
            m09_needle,
            "var ux: float = screen_xy.x / maxf(1.0, pr.size.x)",
            1,
        ),
        encoding="utf-8",
    )

    trace_a_path = tmp_dir / "m05_trace_a.json"
    trace_b_pos_path = tmp_dir / "m05_trace_b_pos.json"
    trace_b_mut_path = tmp_dir / "m05_trace_b_mut.json"
    viewports_gd = ", ".join(f"Vector2({int(w)}, {int(h)})" for w, h in conf["presenter"]["viewports"])
    max_err_gd = float(conf["presenter"]["max_coord_inverse_err_px"])

    harness = f'''extends SceneTree

const _Sim := preload("res://rts_template/RtsUnitSim.gd")
const _Terrain := preload("res://voxel_path_b/HeightMapTerrain.gd")
const _Forensics := preload("res://vertical_slice/RtsSyncForensics.gd")

func _build_tiny_sim(terr: Node) -> RefCounted:
\tvar lr: Dictionary = terr.call("load_map", "res://rts_template/maps/skirmish_valley.vsmap.json")
\tvar sim: RefCounted = _Sim.new()
\tsim.call("init_empty_sim", terr, lr.get("map", {{}}))
\tvar u0: int = int(sim.call("spawn_unit_q10", {{"asset_id": "grizzly", "faction": 0, "x_q10": -64 * 1024, "y_q10": 0, "hp_q10": 327680, "speed_q10": 43008}}))
\tsim.call("spawn_unit_q10", {{"asset_id": "trooper", "faction": 1, "x_q10": 64 * 1024, "y_q10": 0, "hp_q10": 92160, "speed_q10": 26624}})
\tsim.call("command_move_unit_q10", u0, 0, 0)
\treturn sim

func _test_burrow(path: String) -> bool:
\tvar s: Script = load(path) as Script
\tif s == null:
\t\treturn false
\tvar m_inst: RefCounted = s.new()
\tvar b: RefCounted = m_inst.get("SubterraneanBurrow2D").new()
\tb.set("unit_height_vox", 18.0)
\tb.call("command_burrow_to", Vector2(40.0, 0.0))
\tvar saw_dig: bool = false
\tfor _i in range(40):
\t\tvar snap: Dictionary = b.call("step", 0.05)
\t\tif int(snap.get("state", -1)) == int(b.get("STATE_DIGGING_IN")):
\t\t\tsaw_dig = true
\t\t\tif float(snap.get("clip_z_offset", 0.0)) <= 0.1:
\t\t\t\treturn false
\treturn saw_dig

func _test_jumpjet(path: String) -> bool:
\tvar s: Script = load(path) as Script
\tif s == null:
\t\treturn false
\tvar m_inst: RefCounted = s.new()
\tvar j: RefCounted = m_inst.get("JumpjetBody2D").new()
\tj.set("max_shear_px", 5.5)
\tj.call("command_fly_to", Vector2(80.0, 60.0))
\tvar max_len: float = 0.0
\tfor _i in range(40):
\t\tvar snap: Dictionary = j.call("step", 0.05)
\t\tvar sh: Vector2 = snap.get("shear_xy", Vector2.ZERO)
\t\tmax_len = maxf(max_len, sh.length())
\treturn max_len > 0.01 and max_len <= 5.5 + 1e-4

func _test_cam(path: String) -> bool:
\tvar s: Script = load(path) as Script
\tif s == null:
\t\treturn false
\tvar src_sz := Vector2(640.0, 360.0)
\tvar viewports: Array[Vector2] = [{viewports_gd}]
\tvar max_err: float = {max_err_gd}
\tfor dv in viewports:
\t\tfor mode in [1, 2, 3]:
\t\t\tvar g_pt := Vector2(123.5, 217.25)
\t\t\tvar sc_pt: Vector2 = s.call("game_to_screen_px", g_pt, src_sz, dv, mode)
\t\t\tvar inv: Dictionary = s.call("screen_to_game_px", sc_pt, src_sz, dv, mode)
\t\t\tvar back: Vector2 = inv.get("game_px", Vector2(-999.0, -999.0))
\t\t\tif not bool(inv.get("in_bounds", false)) or g_pt.distance_to(back) > max_err:
\t\t\t\treturn false
\treturn true

func _initialize() -> void:
\tvar terr_a := _Terrain.new()
\tvar terr_bp := _Terrain.new()
\tvar terr_bm := _Terrain.new()
\tvar sim_a: RefCounted = _build_tiny_sim(terr_a)
\tvar sim_bp: RefCounted = _build_tiny_sim(terr_bp)
\tvar sim_bm: RefCounted = _build_tiny_sim(terr_bm)
\tvar ring_a: RefCounted = _Forensics.SyncHistoryRing.new(64, true, 16)
\tvar ring_bp: RefCounted = _Forensics.SyncHistoryRing.new(64, true, 16)
\tvar ring_bm: RefCounted = _Forensics.SyncHistoryRing.new(64, true, 16)
\tfor t in range(15):
\t\tsim_a.call("step_fixed_tick")
\t\tsim_bp.call("step_fixed_tick")
\t\tsim_bm.call("step_fixed_tick")
\t\tif t == 10:
\t\t\tvar us: Array = sim_bm.get("units") as Array
\t\t\tvar u0_d: Dictionary = us[0] as Dictionary
\t\t\tu0_d["hp_q10"] = int(u0_d["hp_q10"]) ^ 1
\t\tring_a.call("record_tick", sim_a)
\t\tring_bp.call("record_tick", sim_bp)
\t\tring_bm.call("record_tick", sim_bm)
\tring_a.call("save_trace_json", {json.dumps(str(trace_a_path))})
\tring_bp.call("save_trace_json", {json.dumps(str(trace_b_pos_path))})
\tring_bm.call("save_trace_json", {json.dumps(str(trace_b_mut_path))})
\tfor tr in [terr_a, terr_bp, terr_bm]:
\t\ttr.call("cleanup_gpu")
\t\ttr.free()
\tsim_a = null; sim_bp = null; sim_bm = null

\tvar out := {{
\t\t"m07_pos": _test_burrow({json.dumps(str(motion_pos))}),
\t\t"m07_mut": _test_burrow({json.dumps(str(motion_m07))}),
\t\t"m08_pos": _test_jumpjet({json.dumps(str(motion_pos))}),
\t\t"m08_mut": _test_jumpjet({json.dumps(str(motion_m08))}),
\t\t"m09_gd_pos": _test_cam({json.dumps(str(cam_pos))}),
\t\t"m09_gd_mut": _test_cam({json.dumps(str(cam_m09))}),
\t}}
\tprint("MUT_BATCH_JSON:" + JSON.stringify(out))
\tquit(0)
'''
    harness_path = tmp_dir / "mut_godot_batch.gd"
    harness_path.write_text(harness, encoding="utf-8")

    env = dict(os.environ)
    env["GODOT_SILENCE_ROOT_WARNING"] = "1"
    proc = subprocess.run(
        [
            "godot",
            "--headless",
            "--quit",
            "--path",
            str(GODOT_PROJECT_DIR),
            "--script",
            str(harness_path),
        ],
        capture_output=True,
        text=True,
        timeout=30,
        env=env,
        check=False,
    )
    gd_res: dict[str, Any] = {}
    for line in proc.stdout.splitlines():
        if line.startswith("MUT_BATCH_JSON:"):
            gd_res = json.loads(line[len("MUT_BATCH_JSON:") :])
            break
    if not gd_res:
        raise RuntimeError(
            f"Godot mutation batch failed (rc={proc.returncode}): {proc.stdout}\n{proc.stderr}"
        )

    # Run real scripts/lockstep_forensics.py CLI for M05
    p_pos = subprocess.run(
        [sys.executable, str(LOCKSTEP_CLI), str(trace_a_path), str(trace_b_pos_path), "--json"],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    p_mut = subprocess.run(
        [sys.executable, str(LOCKSTEP_CLI), str(trace_a_path), str(trace_b_mut_path), "--json"],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    mut_json = json.loads(p_mut.stdout) if p_mut.stdout.strip().startswith("{") else {}
    m05_pos_ok = p_pos.returncode == 0
    m05_mut_killed = (
        p_mut.returncode == 2
        and bool(mut_json.get("diverged"))
        and mut_json.get("first_subsystem") == "units"
        and any(d.get("field") == "hp_q10" for d in (mut_json.get("field_diffs") or []))
    )

    gd_res["m05_pos"] = m05_pos_ok
    gd_res["m05_mut_killed"] = m05_mut_killed
    return gd_res


def _check_m10_static_frame_liveness(conf: dict[str, Any]) -> dict[str, Any]:
    from engine.vfx_tree import _render_frame_art, compile_vfx_tree, get_vfx_preset
    from scripts.headless_scene_critic import evaluate_static_frame_liveness

    sfl = conf["static_frame_liveness"]
    min_ratio = float(sfl["min_changed_pixel_ratio"])
    min_delta_u8 = float(sfl["min_luma_delta_u8"])

    spec = get_vfx_preset("armor_hit_spark")
    compiled, report = compile_vfx_tree(spec)
    if not report.get("ok") or compiled is None:
        return {
            "id": "M10_STATIC_FRAME_LIVENESS",
            "expected_code": "ERR_STATIC_FRAME_LIVENESS",
            "positive_ok": False,
            "mutant_killed": False,
            "mutant_code": "ERR_VFX_COMPILE",
        }
    f_05, _m1, _p1 = _render_frame_art(compiled, 0.05, 64)
    f_20, _m2, _p2 = _render_frame_art(compiled, 0.20, 64)

    pos = evaluate_static_frame_liveness(
        f_05, f_20, min_changed_pixel_ratio=min_ratio, min_luma_delta_u8=min_delta_u8
    )
    mut = evaluate_static_frame_liveness(
        f_05, f_05, min_changed_pixel_ratio=min_ratio, min_luma_delta_u8=min_delta_u8
    )
    return {
        "id": "M10_STATIC_FRAME_LIVENESS",
        "expected_code": "ERR_STATIC_FRAME_LIVENESS",
        "positive_ok": bool(pos["ok"]) and pos["diagnostic_code"] == "",
        "mutant_killed": (not bool(mut["ok"])) and mut["diagnostic_code"] == "ERR_STATIC_FRAME_LIVENESS",
        "mutant_code": mut["diagnostic_code"],
    }


def run_mutation_audit() -> dict[str, Any]:
    conf = _load_conformance()
    results: list[dict[str, Any]] = []
    tmp_ctx = tempfile.TemporaryDirectory(prefix="v170_mut_")
    try:
        tmp_dir = Path(tmp_ctx.name)
        m01 = _check_m01_mulberry32(tmp_dir)
        m02 = _check_m02_ground_z_detached()
        m03 = _check_m03_subpixel_2x_misalign(tmp_dir, conf)
        m04 = _check_m04_palette_leak(conf)
        m06 = _check_m06_vfx_hard_cut_tail()
        m09_js_pos, m09_js_killed, m09_js_code = _check_m09_node_presenter(tmp_dir, conf)
        gd_res = _run_godot_batch(tmp_dir, conf)
        m10 = _check_m10_static_frame_liveness(conf)

        m05 = {
            "id": "M05_LOCKSTEP_1BIT_DESYNC",
            "expected_code": "ERR_DESYNC_DETECTED",
            "positive_ok": bool(gd_res["m05_pos"]),
            "mutant_killed": bool(gd_res["m05_mut_killed"]),
            "mutant_code": "ERR_DESYNC_DETECTED" if gd_res["m05_mut_killed"] else "",
        }
        m07 = {
            "id": "M07_BURROW_CLIP_VIOLATION",
            "expected_code": "ERR_BURROW_CLIP_INVARIANT",
            "positive_ok": bool(gd_res["m07_pos"]),
            "mutant_killed": not bool(gd_res["m07_mut"]),
            "mutant_code": "ERR_BURROW_CLIP_INVARIANT" if not bool(gd_res["m07_mut"]) else "",
        }
        m08 = {
            "id": "M08_JUMPJET_SHEAR_OVERFLOW",
            "expected_code": "ERR_JUMPJET_SHEAR_CEILING",
            "positive_ok": bool(gd_res["m08_pos"]),
            "mutant_killed": not bool(gd_res["m08_mut"]),
            "mutant_code": "ERR_JUMPJET_SHEAR_CEILING" if not bool(gd_res["m08_mut"]) else "",
        }
        m09_pos = bool(m09_js_pos) and bool(gd_res["m09_gd_pos"])
        m09_killed = bool(m09_js_killed) and (not bool(gd_res["m09_gd_mut"]))
        m09 = {
            "id": "M09_PRESENTER_INVERSE_DRIFT",
            "expected_code": "ERR_PRESENTER_COORD_DRIFT",
            "positive_ok": m09_pos,
            "mutant_killed": m09_killed,
            "mutant_code": "ERR_PRESENTER_COORD_DRIFT" if m09_killed else m09_js_code,
        }

        results = [m01, m02, m03, m04, m05, m06, m07, m08, m09, m10]
    finally:
        tmp_ctx.cleanup()

    pos_passed = sum(1 for r in results if r["positive_ok"])
    killed = sum(
        1 for r in results if r["mutant_killed"] and r["mutant_code"] == r["expected_code"]
    )
    total = len(results)
    kill_rate = float(killed) / float(max(1, total))
    ok = (
        total == int(conf["required_mutations"])
        and pos_passed == total
        and killed == total
        and kill_rate >= float(conf["mutation_kill_rate_min"])
    )
    return {
        "schema": "vsmutationaudit/1",
        "ok": ok,
        "total_mutations": total,
        "positive_controls_passed": pos_passed,
        "mutants_killed": killed,
        "kill_rate": round(kill_rate, 6),
        "mutations": results,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run VoxelStack Studio v1.7.0 cross-runtime mutation gate audit."
    )
    parser.add_argument("--json", dest="as_json", action="store_true", help="Print JSON output")
    args = parser.parse_args(argv)

    summary = run_mutation_audit()
    if args.as_json:
        print(json.dumps(summary, indent=2, ensure_ascii=False))
    else:
        print(
            f"MUTATION AUDIT: ok={summary['ok']} pos={summary['positive_controls_passed']}/"
            f"{summary['total_mutations']} killed={summary['mutants_killed']}/{summary['total_mutations']} "
            f"rate={summary['kill_rate']:.4f}"
        )
        for m in summary["mutations"]:
            print(
                f"  {m['id']}: pos={m['positive_ok']} killed={m['mutant_killed']} "
                f"code={m['mutant_code']} (expected {m['expected_code']})"
            )
    return 0 if summary["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
