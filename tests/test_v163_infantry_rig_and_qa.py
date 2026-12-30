"""Comprehensive regression & negative-control test suite for v1.6.3 (Batch I4):
- Hierarchical bones, auto _l/_r mirroring, cycle rejection, and 2-Bone Analytic IK stability
- Zero-eval AST math expression security & Pose-to-Pose keys[] / tween / ease / events
- Organic SDF primitives (revolve, spline_tube, shell, blend_mode) & extends/remove/use Kits
- 100% backward compatibility (vg_trooper.json read-only + frozen 5 BODY_PLANS keys)
- ground_speed accuracy (<= 2%), boil reduction via snap_voxel_bob & emissive exclusion
- Floating component rejection, review.keep/hidden occlusion audit, --arcs/--focus/--changes
- Cross-pipeline exports: build-csg motion_meta, export-path-a, export-spritesheet, WebGL2 HTML
"""

from __future__ import annotations

import copy
import json
import math
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import csg_voxel as cv
from engine import motion_qa as mqa
from engine import rig_kinematics as rk
from engine import roster_builder as rb
from engine import spec_kits as sk
from engine import vsvox as vx

CLI_PATH = REPO_ROOT / "cli.py"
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


def _run_cli(*args: str, timeout: int = 120) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-W", "error::ResourceWarning", str(CLI_PATH), *args],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
    )


def _make_custom_infantry_spec(
    *,
    asset_id: str = "v163_ranger",
    helmet_color: str = "#5f6e7e",
    backpack_color: str = "#3d4856",
    use_head: bool = True,
) -> dict[str, Any]:
    """Build a compact (<= 80 lines pretty JSON) infantry spec using extends + 5 built-in kits."""
    uses: list[dict[str, Any]] = []
    if use_head:
        uses.append({"kit": "sculpted_head", "as": "head", "at_bone": "head"})
    uses.extend(
        [
            {"kit": "combat_helmet", "as": "helmet", "at_bone": "head", "with": {"color": helmet_color}},
            {"kit": "assault_rifle", "as": "rifle", "at_bone": "hand_r", "offset": [0.0, 0.2, 0.0]},
            {"kit": "shoulder_pauldron", "as": "pauldron_l", "at_bone": "upper_arm_l"},
            {"kit": "field_backpack", "as": "backpack", "at_bone": "chest", "offset": [0.0, -2.5, 0.2], "with": {"color": backpack_color}},
        ]
    )
    return {
        "schema": "vscsg/2",
        "asset_id": asset_id,
        "role": "infantry",
        "extends": "infantry_humanoid",
        "remove": ["head"],
        "use": uses,
    }


def _compile_to_vsvox(
    spec: dict[str, Any],
    out_dir: Path,
    *,
    asset_id: str | None = None,
    base_dir: Path | None = None,
    drop_floating: bool = False,
) -> tuple[dict[str, Any], Path]:
    bundle = cv.compile_csg_spec(spec, drop_floating=drop_floating, strict=False, base_dir=base_dir)
    aid = asset_id or str(bundle.get("asset_id") or spec.get("asset_id") or "asset")
    vs_bytes = cv.compiled_csg_to_vsvox_bytes(bundle, precompute_df="off")
    vs_path = out_dir / f"{aid}.vsvox"
    vs_path.write_bytes(vs_bytes)
    vx.write_vsvox_manifest(vs_path, vs_bytes)
    mqa.enrich_vsvox_manifest_with_motion_meta(vs_path, bundle)
    return bundle, vs_path


class TestGroup1BonesAndTwoBoneIK(unittest.TestCase):
    """Group 1: Hierarchical FK continuity, auto _l/_r mirroring, cycle rejection, 2-Bone IK stability."""

    def test_fk_joint_continuity_and_inherit_rot(self) -> None:
        bones_raw = {
            "root": {"parent": None, "pivot": [0.0, 0.0, 6.0]},
            "mid": {"parent": "root", "pivot": [1.5, -0.5, 10.0], "inherit_rot": True},
            "tip_inherit": {"parent": "mid", "pivot": [2.0, 1.0, 13.0], "inherit_rot": True},
            "tip_free": {"parent": "mid", "pivot": [-1.0, 0.5, 13.0], "inherit_rot": False},
        }
        bones_norm, topo = rk.normalize_bone_skeleton(bones_raw)
        frame_bones = {
            "root": {"rot": [18.0, -12.0, 35.0], "pos": [0.5, -0.3, 0.7]},
            "mid": {"rot": [-25.0, 15.0, 22.0]},
            "tip_inherit": {"rot": [10.0, 5.0, -15.0]},
            "tip_free": {"rot": [5.0, -7.0, 11.0]},
        }
        xf = rk.solve_fk_chain(bones_norm, topo, frame_bones, root_bob_xyz=(0.2, -0.4, 0.6))

        for child_name, parent_name in (
            ("mid", "root"),
            ("tip_inherit", "mid"),
            ("tip_free", "mid"),
        ):
            Rp, Pp, tp, _ = xf[parent_name]
            Rc, Pc, tc, _ = xf[child_name]
            # Parent's transformed position of child's rest pivot MUST match child's solved pivot world pos
            expected_joint_w = Rp.astype(np.float64) @ (Pc.astype(np.float64) - Pp.astype(np.float64)) + Pp.astype(np.float64) + tp.astype(np.float64)
            actual_joint_w = Pc.astype(np.float64) + tc.astype(np.float64)
            err = float(np.linalg.norm(expected_joint_w - actual_joint_w))
            self.assertLess(err, 1e-5, f"Joint discontinuity on {child_name}: {err}")
            self.assertAlmostEqual(float(np.linalg.det(Rc.astype(np.float64))), 1.0, places=5)

        # inherit_rot=True composes parent rotation; inherit_rot=False keeps only local rotation
        Rm = xf["mid"][0].astype(np.float64)
        R_ti = xf["tip_inherit"][0].astype(np.float64)
        R_tf = xf["tip_free"][0].astype(np.float64)
        R_ti_loc = rk._rot_mat_zyx_f64(10.0, 5.0, -15.0)
        R_tf_loc = rk._rot_mat_zyx_f64(5.0, -7.0, 11.0)
        self.assertLess(float(np.max(np.abs(R_ti - (Rm @ R_ti_loc)))), 1e-5)
        self.assertLess(float(np.max(np.abs(R_tf - R_tf_loc))), 1e-5)

    def test_auto_mirror_lr_and_cycle_rejection(self) -> None:
        # Suffixed _l + unsuffixed base mirror_x
        bones_raw = {
            "hips": {"parent": None, "pivot": [0.0, 0.0, 7.0]},
            "thigh_l": {"parent": "hips", "pivot": [2.0, 0.2, 6.8], "pos": [0.1, 0.0, 0.0], "rot": [10.0, 5.0, -8.0], "mirror_x": True},
            "shin_l": {"parent": "thigh_l", "pivot": [2.1, -0.1, 3.5], "mirror_x": True},
            "pad": {"parent": "hips", "pivot": [3.0, 0.0, 10.0], "mirror_x": True},
        }
        bones_norm, topo = rk.normalize_bone_skeleton(bones_raw)
        self.assertIn("thigh_r", bones_norm)
        self.assertIn("shin_r", bones_norm)
        self.assertIn("pad_l", bones_norm)
        self.assertIn("pad_r", bones_norm)
        self.assertEqual(bones_norm["thigh_r"]["parent"], "hips")
        self.assertEqual(bones_norm["shin_r"]["parent"], "thigh_r")
        self.assertEqual(bones_norm["thigh_r"]["pivot"], [-2.0, 0.2, 6.8])
        self.assertEqual(bones_norm["thigh_r"]["pos"], [-0.1, 0.0, 0.0])
        self.assertEqual(bones_norm["thigh_r"]["rot"], [10.0, -5.0, 8.0])
        self.assertEqual(bones_norm["pad_r"]["pivot"], [-3.0, 0.0, 10.0])
        # Parent always precedes child in topological order
        self.assertLess(topo.index("hips"), topo.index("thigh_r"))
        self.assertLess(topo.index("thigh_r"), topo.index("shin_r"))

        # Negative controls: self-cycle, 2-cycle, 3-cycle, missing parent
        bad_cases = [
            ("self", {"a": {"parent": "a", "pivot": [0, 0, 0]}}),
            ("2-cycle", {"a": {"parent": "b", "pivot": [0, 0, 0]}, "b": {"parent": "a", "pivot": [1, 0, 0]}}),
            ("3-cycle", {"a": {"parent": "c", "pivot": [0, 0, 0]}, "b": {"parent": "a", "pivot": [1, 0, 0]}, "c": {"parent": "b", "pivot": [2, 0, 0]}}),
            ("missing", {"a": {"parent": "ghost_parent", "pivot": [0, 0, 0]}}),
        ]
        for label, bad in bad_cases:
            with self.subTest(case=label):
                with self.assertRaises(ValueError):
                    rk.normalize_bone_skeleton(bad)

    def test_two_bone_ik_edge_cases_and_determinant(self) -> None:
        A = np.array([0.0, 0.0, 10.0])
        pole = np.array([0.0, 5.0, 5.0])
        l1, l2 = 4.0, 3.0

        # 1. Reachable
        T_ok = np.array([0.5, 1.0, 4.5])
        sol = rk.solve_two_bone_ik(A, T_ok, pole, l1, l2)
        self.assertAlmostEqual(float(np.linalg.norm(sol["joint"] - A)), l1, places=5)
        self.assertAlmostEqual(float(np.linalg.norm(sol["end"] - sol["joint"])), l2, places=5)
        self.assertLess(float(np.linalg.norm(sol["end"] - T_ok)), 1e-3)
        self.assertFalse(sol["clamped"])

        # 2. Over-extension (d > l1 + l2)
        T_far = np.array([0.0, 0.0, -50.0])
        sol_far = rk.solve_two_bone_ik(A, T_far, pole, l1, l2)
        self.assertTrue(sol_far["clamped"])
        self.assertTrue(np.all(np.isfinite(sol_far["joint"])))
        self.assertTrue(np.all(np.isfinite(sol_far["end"])))
        self.assertAlmostEqual(float(np.linalg.norm(sol_far["joint"] - A)), l1, places=4)
        self.assertAlmostEqual(float(np.linalg.norm(sol_far["end"] - sol_far["joint"])), l2, places=3)

        # 3. Full collapse (d < |l1 - l2|)
        T_near = np.array([0.0, 0.1, 9.8])
        sol_near = rk.solve_two_bone_ik(A, T_near, pole, l1, l2)
        self.assertTrue(sol_near["clamped"])
        self.assertTrue(np.all(np.isfinite(sol_near["joint"])))
        self.assertAlmostEqual(float(np.linalg.norm(sol_near["joint"] - A)), l1, places=4)
        self.assertAlmostEqual(float(np.linalg.norm(sol_near["end"] - sol_near["joint"])), l2, places=3)

        # 4. Zero-distance (T == A)
        sol_zero = rk.solve_two_bone_ik(A, A.copy(), pole, l1, l2, rest_upper_dir=[0.0, 0.0, -1.0])
        self.assertTrue(np.all(np.isfinite(sol_zero["joint"])))
        self.assertTrue(np.all(np.isfinite(sol_zero["end"])))
        self.assertAlmostEqual(float(np.linalg.norm(sol_zero["joint"] - A)), l1, places=4)

        # 5. Parallel pole (pole - A || T - A)
        T_par = np.array([0.0, 0.0, 5.0])
        P_par = np.array([0.0, 0.0, 0.0])
        sol_par = rk.solve_two_bone_ik(A, T_par, P_par, l1, l2)
        self.assertTrue(np.all(np.isfinite(sol_par["joint"])))
        self.assertAlmostEqual(float(np.linalg.norm(sol_par["joint"] - A)), l1, places=4)
        self.assertAlmostEqual(float(np.linalg.norm(sol_par["end"] - sol_par["joint"])), l2, places=4)
        self.assertLess(float(np.linalg.norm(sol_par["end"] - T_par)), 1e-3)

        # 6. Extreme unequal lengths (l1=100, l2=0.001)
        sol_ext = rk.solve_two_bone_ik(A, np.array([0.0, 0.0, -50.0]), pole, 100.0, 0.001)
        self.assertTrue(np.all(np.isfinite(sol_ext["joint"])))
        self.assertTrue(np.all(np.isfinite(sol_ext["end"])))
        self.assertAlmostEqual(float(np.linalg.norm(sol_ext["joint"] - A)), 100.0, places=3)
        self.assertAlmostEqual(float(np.linalg.norm(sol_ext["end"] - sol_ext["joint"])), 0.001, places=4)

        # Check proper rotation determinants == +1 in solve_frame_rig
        bones_norm, topo = rk.normalize_bone_skeleton(sk.BUILTIN_TEMPLATES["infantry_humanoid"]["bones"])
        ik_norm = rk.normalize_ik_list(
            sk.BUILTIN_TEMPLATES["infantry_humanoid"]["ik"],
            bones_norm,
            sk.BUILTIN_TEMPLATES["infantry_humanoid"]["bones"],
        )
        solved = rk.solve_frame_rig(
            bones_norm,
            topo,
            ik_norm,
            frame_bones={"spine": {"rot": [12.0, -8.0, 20.0]}},
            frame_ik={"ik_arm_r": {"target": [-3.2, 2.6, 10.2]}},
        )
        for bn, (Rw, _Pb, _tw, _is_r) in solved["xforms"].items():
            self.assertAlmostEqual(float(np.linalg.det(Rw.astype(np.float64))), 1.0, places=5, msg=f"det(R)!=+1 on {bn}")

    def test_descendant_hand_and_muzzle_socket_delta_accuracy(self) -> None:
        spec = _make_custom_infantry_spec(asset_id="ik_muzzle_test")
        spec["clips"] = [
            {
                "id": "aim",
                "part_id": "body",
                "fps": 10.0,
                "loop": False,
                "frames": [
                    {"hip_bob_z": 0.0, "bones": {"spine": {"rot": [0.0, 0.0, 0.0]}}},
                    {
                        "hip_bob_z": 0.0,
                        "bones": {"spine": {"rot": [14.0, -6.0, 28.0]}},
                        "ik": {"ik_arm_r": {"target": [-3.0, 3.0, 11.0]}},
                    },
                ],
            }
        ]
        val = cv.csg_validate(spec)
        self.assertTrue(val["ok"], val["errors"])
        bundle = cv.compile_csg_spec(spec, strict=False)
        mm = bundle["motion_meta"]
        aim_clip = next(c for c in mm["clips"] if c["id"] == "aim")
        s_idx = int(aim_clip["start"])
        rf0 = mm["rig_frames"][s_idx]
        rf1 = mm["rig_frames"][s_idx + 1]

        # Resolve expected hand_r transform from rig_frames and compare socket_world_pos["muzzle_0"]
        muzzle_sock = next(s for s in bundle["sockets"] if s["id"] == "muzzle_0")
        self.assertIn("muzzle_0", rf1["socket_world_pos"])
        # Confirm muzzle_0 actually moved significantly relative to frame 0 under spine rot + arm IK
        p0 = np.asarray(rf0["socket_world_pos"]["muzzle_0"], dtype=np.float64)
        p1 = np.asarray(rf1["socket_world_pos"]["muzzle_0"], dtype=np.float64)
        self.assertGreater(float(np.linalg.norm(p1 - p0)), 1.0)

        # Verify socket delta matches hand_r FK/IK rigid transform of muzzle_0 rest position
        resolved, _ = sk.resolve_spec_inheritance(spec)
        bones_norm, topo = rk.normalize_bone_skeleton(resolved["bones"])
        ik_norm = rk.normalize_ik_list(resolved["ik"], bones_norm, resolved["bones"])
        solved_f1 = rk.solve_frame_rig(
            bones_norm,
            topo,
            ik_norm,
            frame_bones={"spine": {"rot": [14.0, -6.0, 28.0]}},
            frame_ik={"ik_arm_r": {"target": [-3.0, 3.0, 11.0]}},
        )
        Rh, Ph, th, _ = solved_f1["xforms"]["hand_r"]
        base_m = np.array(
            [muzzle_sock["local_offset_px"][0], muzzle_sock["local_offset_px"][1], muzzle_sock["local_z_px"]],
            dtype=np.float64,
        )
        expected_p1 = Rh.astype(np.float64) @ (base_m - Ph.astype(np.float64)) + Ph.astype(np.float64) + th.astype(np.float64)
        self.assertLess(float(np.linalg.norm(p1 - expected_p1)), 1e-3)


class TestGroup2SafeASTAndPoseClips(unittest.TestCase):
    """Group 2: Safe AST expressions, negative security controls, and Pose-to-Pose keys[]."""

    def test_valid_functions_channels_and_time_vars(self) -> None:
        env = {"f": 1.0, "n": 4.0, "t": 0.25, "p": 0.5 * math.pi, "pi": math.pi, "tau": math.tau}
        self.assertAlmostEqual(rk.eval_safe_expr("sin(p) + cos(0)", env), 2.0, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("abs(-3.5) + sqrt(9)", env), 6.5, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("min(5, 2, 8) + max(1, 4, 3)", env), 6.0, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("clamp(1.5, 0.0, 1.0)", env), 1.0, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("smoothstep(0.0, 1.0, 0.5)", env), 0.5, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("pulse(0.5, 0.5, 0.2)", env), 1.0, places=6)
        self.assertAlmostEqual(rk.eval_safe_expr("tau / pi", env), 2.0, places=6)

        # Sequential channels expansion
        spec = {
            "schema": "vscsg/2",
            "asset_id": "chan_test",
            "bones": {"hips": {"parent": None, "pivot": [0, 0, 5]}},
            "parts": [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": [{"type": "box", "min": [-1, -1, 0], "max": [1, 1, 2], "color": "#8899aa"}]}],
            "clips": [
                {
                    "id": "wave",
                    "part_id": "body",
                    "fps": 10.0,
                    "loop": True,
                    "frames": 4,
                    "channels": {
                        "a": "sin(p)",
                        "b": "2.0 * a + cos(p)",
                    },
                    "hip_bob_z": "clamp(b, -2.0, 2.0)",
                }
            ],
        }
        self.assertTrue(cv.csg_validate(spec)["ok"])
        flat, meta = rk.expand_clips_with_rig(spec)
        self.assertEqual(len(flat), 4)
        self.assertEqual(meta[0]["count"], 4)
        self.assertAlmostEqual(flat[1]["bob_xyz"][2], 2.0, places=5)
        self.assertAlmostEqual(flat[2]["bob_xyz"][2], -1.0, places=5)

    def test_ast_security_negative_controls(self) -> None:
        bad_exprs = [
            "__import__('os')",
            "(1).__class__",
            "().__class__.__mro__",
            "10**10**9",
            "2**100",
            "(-2)**0.5",
            "1/0",
            "1//0",
            "1%0",
            "True + 1",
            "clamp(0.5, 2.0, 1.0)",
            "pulse(0.5, 0.5, 0)",
            "1 + " * 130 + "1",  # len > 256
            "+".join(["1"] * 40),  # AST nodes > 64 (BinOp + Constant per term)
        ]
        for expr in bad_exprs:
            with self.subTest(expr=expr[:40]):
                with self.assertRaises(ValueError, msg=f"Should reject unsafe expr: {expr!r}"):
                    rk.eval_safe_expr(expr, {"f": 0.0, "n": 4.0, "t": 0.0, "p": 0.0})

        # Bool in env MUST raise ValueError
        with self.assertRaises(ValueError):
            rk.eval_safe_expr("x + 1", {"x": True})  # type: ignore[dict-item]

        # Validate that >64 total frames fails csg_validate
        over_frames_spec = {
            "schema": "vscsg/2",
            "asset_id": "too_many_frames",
            "parts": [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": [{"type": "box", "min": [-1, -1, 0], "max": [1, 1, 2], "color": "#8899aa"}]}],
            "clips": [
                {"id": "c1", "part_id": "body", "fps": 10.0, "loop": True, "frames": 40},
                {"id": "c2", "part_id": "body", "fps": 10.0, "loop": True, "frames": 30},
            ],
        }
        vr = cv.csg_validate(over_frames_spec)
        self.assertFalse(vr["ok"])
        self.assertTrue(any("64" in e for e in vr["errors"]), vr["errors"])

    def test_pose_to_pose_keys_tween_ease_duration_and_events(self) -> None:
        eases = ("linear", "in", "out", "inout")
        for ease in eases:
            spec = {
                "schema": "vscsg/2",
                "asset_id": f"pose_{ease}",
                "bones": {"arm": {"parent": None, "pivot": [0, 0, 5]}},
                "parts": [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": [{"type": "box", "min": [-1, -1, 0], "max": [1, 1, 2], "color": "#8899aa"}]}],
                "clips": [
                    {
                        "id": "swing",
                        "part_id": "body",
                        "fps": 10.0,
                        "loop": False,
                        "keys": [
                            {"pose": {"bones": {"arm": {"rot": [0, 0, 0]}}}, "tween": 3, "ease": ease, "duration_ms": 200.0, "events": ["start"]},
                            {"pose": {"bones": {"arm": {"rot": [100, 0, 0]}}}, "tween": 0, "ease": "linear", "duration_ms": 80.0, "events": ["impact"]},
                        ],
                    }
                ],
            }
            vr = cv.csg_validate(spec)
            self.assertTrue(vr["ok"], vr["errors"])
            flat, meta = rk.expand_clips_with_rig(spec)
            self.assertEqual(len(flat), 5)  # (1 + 3) + (1 + 0)
            self.assertAlmostEqual(sum(meta[0]["durations_ms"]), 280.0, places=5)
            self.assertEqual(meta[0]["events"]["0"], ["start"])
            self.assertEqual(meta[0]["events"]["4"], ["impact"])
            # Check easing curve shape at u = 0.25 (frame 1 of 4)
            r1 = flat[1]["bones"]["arm"]["rot"][0]
            if ease == "linear":
                self.assertAlmostEqual(r1, 25.0, places=3)
            elif ease == "in":
                self.assertLess(r1, 25.0)
            elif ease == "out":
                self.assertGreater(r1, 25.0)
            elif ease == "inout":
                self.assertAlmostEqual(r1, 100.0 * (0.25 * 0.25 * (3.0 - 0.5)), places=3)


class TestGroup3OrganicSDFAndKits(unittest.TestCase):
    """Group 3: revolve, spline_tube, shell, blend_mode, extends/remove/use kits + negative controls."""

    def _compile_single_op(self, op: dict[str, Any]) -> np.ndarray:
        spec = {
            "schema": "vscsg/2",
            "asset_id": "op_test",
            "parts": [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": [op]}],
        }
        vr = cv.csg_validate(spec)
        self.assertTrue(vr["ok"], vr["errors"])
        return cv.compile_csg_spec(spec, drop_floating=False, strict=False)["parts"][0].occ

    def test_revolve_modes_and_shell(self) -> None:
        prof = [[0.0, 0.0], [4.0, 0.0], [4.0, 3.0], [2.5, 5.0], [0.0, 5.5]]
        occ_full = self._compile_single_op({"type": "revolve", "axis": "z", "center": [0, 0, 0], "angle_range": [0, 360], "profile": prof, "color": "#8899aa"})
        occ_90 = self._compile_single_op({"type": "revolve", "axis": "z", "center": [0, 0, 0], "angle_range": [0, 90], "profile": prof, "color": "#8899aa"})
        occ_270 = self._compile_single_op({"type": "revolve", "axis": "z", "center": [0, 0, 0], "angle_range": [0, 270], "profile": prof, "color": "#8899aa"})
        self.assertGreater(int(occ_full.sum()), int(occ_270.sum()))
        self.assertGreater(int(occ_270.sum()), int(occ_90.sum()))
        self.assertGreater(int(occ_90.sum()), 10)

        for ax in ("x", "y"):
            occ_ax = self._compile_single_op({"type": "revolve", "axis": ax, "center": [0, 0, 3], "angle_range": [0, 360], "profile": prof, "color": "#8899aa"})
            self.assertGreater(int(occ_ax.sum()), 50)

        # mirror_x on sector revolve creates symmetric occupancy
        occ_mir = self._compile_single_op({"type": "revolve", "axis": "z", "center": [2.0, 0.0, 0.0], "angle_range": [0, 90], "mirror_x": True, "profile": [[1.0, 0.0], [3.0, 0.0], [3.0, 4.0], [1.0, 4.0]], "color": "#8899aa"})
        self.assertGreater(int(occ_mir.sum()), 20)
        self.assertTrue(np.array_equal(occ_mir, occ_mir[:, :, ::-1]), "mirror_x revolve must be X-symmetric")

        # Closed r==0 profile under shell MUST be hollow inside
        occ_shell = self._compile_single_op({"type": "revolve", "axis": "z", "center": [0, 0, 0], "angle_range": [0, 360], "profile": [[0.0, 0.0], [5.0, 0.0], [5.0, 8.0], [0.0, 8.0]], "shell": {"thickness": 1.4}, "color": "#8899aa"})
        self.assertLess(int(occ_shell.sum()), int(self._compile_single_op({"type": "revolve", "axis": "z", "center": [0, 0, 0], "angle_range": [0, 360], "profile": [[0.0, 0.0], [5.0, 0.0], [5.0, 8.0], [0.0, 8.0]], "color": "#8899aa"}).sum()))
        cz, cy, cx = occ_shell.shape[0] // 2, occ_shell.shape[1] // 2, occ_shell.shape[2] // 2
        self.assertFalse(bool(occ_shell[cz, cy, cx]), "Closed revolve shell center must be hollow")

    def test_spline_tube_and_round_cone_sign(self) -> None:
        pts_list = [
            [[0, 0, 0], [0, 0, 6]],
            [[0, 0, 0], [2, 1, 3], [0, 0, 6]],
            [[0, 0, 0], [2, 1, 2], [-1, 2, 4], [0, 0, 7]],
            [[0, 0, 0], [1, 0, 2], [2, 1, 4], [1, 2, 6], [0, 1, 8]],
        ]
        for pts in pts_list:
            op = {"type": "spline_tube", "points": pts, "radius": [2.2, 1.0], "samples": 16, "color": "#8899aa"}
            occ = self._compile_single_op(op)
            self.assertGreater(int(occ.sum()), 20)

        # Explicit radii list
        occ_r = self._compile_single_op({"type": "spline_tube", "points": [[0, 0, 0], [0, 0, 4], [0, 0, 8]], "radii": [2.5, 1.5, 0.8], "samples": 16, "color": "#8899aa"})
        self.assertGreater(int(occ_r.sum()), 20)

        # Exact sdRoundCone sign check: center inside (<0), far outside (>0), tapered radius check
        taper_op = {"type": "spline_tube", "points": [[0.0, 0.0, 0.0], [0.0, 0.0, 10.0]], "radius": [3.0, 1.0], "samples": 20, "color": "#8899aa"}
        rx = np.array([0.0, 2.0, 2.0, 0.0], dtype=np.float32)
        ry = np.array([0.0, 0.0, 0.0, 0.0], dtype=np.float32)
        rz = np.array([5.0, 0.0, 10.0, 20.0], dtype=np.float32)
        sdf = cv._sdf_op_on_3d_coords(taper_op, rx, ry, rz, mirror_flip=False)
        self.assertLess(float(sdf[0]), 0.0, "Midpoint on axis must be inside")
        self.assertLess(float(sdf[1]), 0.0, "r=2 near base (R=3) must be inside")
        self.assertGreater(float(sdf[2]), 0.0, "r=2 near tip (R=1) must be outside")
        self.assertGreater(float(sdf[3]), 5.0, "Far point must have large positive distance")

    def test_shell_allowed_and_rejected_ops(self) -> None:
        # Allowed: sphere & smooth_blend hollow center
        sph_solid = self._compile_single_op({"type": "sphere", "center": [0, 0, 5], "radius": 5.0, "color": "#8899aa"})
        sph_shell = self._compile_single_op({"type": "sphere", "center": [0, 0, 5], "radius": 5.0, "shell": 1.4, "color": "#8899aa"})
        self.assertLess(int(sph_shell.sum()), int(sph_solid.sum()))
        cz, cy, cx = sph_shell.shape[0] // 2, sph_shell.shape[1] // 2, sph_shell.shape[2] // 2
        self.assertFalse(bool(sph_shell[cz, cy, cx]))

        sb_op = {
            "type": "smooth_blend",
            "k": 1.5,
            "shell": {"thickness": 1.5},
            "children": [
                {"type": "sphere", "center": [-2, 0, 5], "radius": 4.0, "color": "#8899aa"},
                {"type": "sphere", "center": [2, 0, 5], "radius": 4.0, "color": "#8899aa"},
            ],
        }
        sb_shell = self._compile_single_op(sb_op)
        self.assertFalse(bool(sb_shell[sb_shell.shape[0] // 2, sb_shell.shape[1] // 2, sb_shell.shape[2] // 2]))

        # Rejected ops: wedge, polygon_extrude, voxel_list
        bad_shell_ops = [
            {"type": "wedge", "min": [0, 0, 0], "max": [3, 3, 3], "shell": 1.0, "color": "#8899aa"},
            {"type": "polygon_extrude", "axis": "z", "points_2d": [[0, 0], [3, 0], [0, 3]], "t0": 0, "t1": 3, "shell": 1.0, "color": "#8899aa"},
            {"type": "voxel_list", "voxels": [[0, 0, 0]], "shell": 1.0, "color": "#8899aa"},
        ]
        for bop in bad_shell_ops:
            with self.subTest(op_type=bop["type"]):
                spec = {"schema": "vscsg/2", "asset_id": "bad_shell", "parts": [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": [bop]}]}
                vr = cv.csg_validate(spec)
                self.assertFalse(vr["ok"])
                self.assertTrue(any("shell" in e.lower() for e in vr["errors"]), vr["errors"])

    def test_blend_modes_smooth_chamfer_groove(self) -> None:
        def _blend(mode: str, **extra: Any) -> np.ndarray:
            op = {
                "type": "smooth_blend",
                "k": 2.4,
                "blend_mode": mode,
                "children": [
                    {"type": "box", "min": [-4, -3, 0], "max": [1, 3, 6], "color": "#8899aa"},
                    {"type": "box", "min": [-1, -3, 0], "max": [4, 3, 6], "color": "#667788"},
                ],
            }
            op.update(extra)
            return self._compile_single_op(op)

        occ_smooth = _blend("smooth")
        occ_chamfer = _blend("chamfer")
        occ_groove = _blend("groove", groove_depth=1.8)
        self.assertGreater(int(occ_smooth.sum()), 0)
        self.assertGreater(int(occ_chamfer.sum()), 0)
        self.assertGreater(int(occ_groove.sum()), 0)
        # Groove MUST carve measurable seam voxels relative to smooth
        self.assertNotEqual(int(occ_groove.sum()), int(occ_smooth.sum()))
        self.assertLess(int(occ_groove.sum()), int(occ_smooth.sum()))
        self.assertFalse(np.array_equal(occ_chamfer, occ_smooth))

    def test_custom_infantry_5_kits_under_80_lines_and_valid(self) -> None:
        spec = _make_custom_infantry_spec(asset_id="v163_ranger")
        pretty = json.dumps(spec, indent=2)
        self.assertLessEqual(len(pretty.splitlines()), 80, f"Spec JSON too long: {len(pretty.splitlines())} lines")

        vr = cv.csg_validate(spec)
        self.assertTrue(vr["ok"], vr["errors"])

        with tempfile.TemporaryDirectory() as td:
            bundle, vs_path = _compile_to_vsvox(spec, Path(td))
            self.assertEqual(bundle["parts"][0].floating_components, 0)
            rep = rb.validate_vsvox_file(vs_path, role="infantry")
            self.assertTrue(rep["ok"], f"validate_vsvox_file failed: {rep}")
            self.assertLessEqual(rep["max_dim"], 28)

    def test_spec_kits_negative_controls_and_origin_tracking(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            # 1. Path traversal
            with self.assertRaises(ValueError):
                sk.resolve_spec_inheritance({"schema": "vscsg/2", "asset_id": "x", "extends": "../secret.json"}, base_dir=root)

            # 2. extends cycle
            (root / "a.json").write_text(json.dumps({"schema": "vscsg/2", "asset_id": "a", "extends": "b.json"}), encoding="utf-8")
            (root / "b.json").write_text(json.dumps({"schema": "vscsg/2", "asset_id": "b", "extends": "a.json"}), encoding="utf-8")
            with self.assertRaises(ValueError) as ctx_cyc:
                sk.resolve_spec_inheritance({"schema": "vscsg/2", "asset_id": "top", "extends": "a.json"}, base_dir=root)
            self.assertIn("cycl", str(ctx_cyc.exception).lower())

            # 3. Depth > 8
            for i in range(10):
                d: dict[str, Any] = {"schema": "vscsg/2", "asset_id": f"d{i}"}
                if i > 0:
                    d["extends"] = f"d{i - 1}.json"
                else:
                    d["parts"] = [{"id": "body", "parent_id": None, "attach_xyz": [0, 0, 0], "ops": []}]
                (root / f"d{i}.json").write_text(json.dumps(d), encoding="utf-8")
            with self.assertRaises(ValueError) as ctx_dep:
                sk.resolve_spec_inheritance({"schema": "vscsg/2", "asset_id": "deep", "extends": "d9.json"}, base_dir=root)
            self.assertIn("depth", str(ctx_dep.exception).lower())

            # 4. Unknown "$param"
            (root / "param.kit.json").write_text(
                json.dumps({"defaults": {}, "ops": [{"type": "box", "min": [0, 0, 0], "max": [1, 1, 1], "color": "$missing_col"}]}),
                encoding="utf-8",
            )
            with self.assertRaises(ValueError) as ctx_par:
                sk.resolve_spec_inheritance(
                    {"schema": "vscsg/2", "asset_id": "up", "extends": "infantry_humanoid", "use": [{"kit": "param.kit.json", "as": "badp"}]},
                    base_dir=root,
                )
            self.assertIn("missing_col", str(ctx_par.exception))

            # 5. Broken kit op reports exact [origin: kit:...]
            (root / "broken.kit.json").write_text(
                json.dumps({"defaults": {}, "ops": [{"type": "wedge", "min": [0, 0, 0], "max": [2, 2, 2], "shell": 1.0, "color": "#8899aa"}]}),
                encoding="utf-8",
            )
            bad_spec = {
                "schema": "vscsg/2",
                "asset_id": "bk",
                "extends": "infantry_humanoid",
                "use": [{"kit": "broken.kit.json", "as": "badwedge", "at_bone": "head"}],
            }
            vr = cv.csg_validate(bad_spec, base_dir=root)
            self.assertFalse(vr["ok"])
            self.assertTrue(
                any("[origin: kit:broken.kit.json" in e for e in vr["errors"]),
                f"Expected [origin: kit:broken.kit.json...] in {vr['errors']}",
            )


class TestGroup4BackwardCompatibility(unittest.TestCase):
    """Group 4: Read-only vg_trooper.json + exact 5 BODY_PLANS keys preserved."""

    def test_vg_trooper_and_body_plans_frozen(self) -> None:
        self.assertEqual(
            set(cv.BODY_PLANS.keys()),
            {"biped_trooper", "quadruped_mech", "tracked_hull", "vtol_craft", "turret_bunker"},
        )
        self.assertTrue(VG_TROOPER_PATH.is_file(), f"Missing {VG_TROOPER_PATH}")
        spec = json.loads(VG_TROOPER_PATH.read_text(encoding="utf-8"))
        vr = cv.csg_validate(spec)
        self.assertTrue(vr["ok"], vr["errors"])
        with tempfile.TemporaryDirectory() as td:
            _bundle, vs_path = _compile_to_vsvox(spec, Path(td))
            rep = rb.validate_vsvox_file(vs_path, role="infantry")
            self.assertTrue(rep["ok"], rep)


class TestGroup5GroundSpeed(unittest.TestCase):
    """Group 5: ground_speed accuracy (<= 2%), built-in infantry clips, and negative controls."""

    def test_synthetic_constant_speed_uniform_and_nonuniform_durations(self) -> None:
        expected_v = 12.0
        # Uniform 10 fps -> dt = 0.1s -> step = 1.2 vox
        rig_u = [
            {"ik_solved": {"ik_leg_l": {"end": [1.8, k * 1.2, 1.0]}, "ik_leg_r": {"end": [-1.8, k * 1.2, 1.0]}}}
            for k in range(5)
        ]
        clips_u = [{"id": "walk", "start": 0, "count": 5, "fps": 10.0, "loop": False}]
        gs_u = mqa.compute_ground_speed(rig_u, clips_u)["walk"]
        self.assertLessEqual(abs(gs_u["vox_per_s"] - expected_v) / expected_v, 0.02)
        self.assertEqual(gs_u["uneven"], 0.0)

        # Non-uniform durations_ms with same constant velocity 12.0 vox/s
        durs = [50.0, 150.0, 100.0, 200.0, 100.0]
        ys = [0.0]
        for d in durs[:-1]:
            ys.append(ys[-1] + expected_v * (d / 1000.0))
        rig_n = [
            {"ik_solved": {"ik_leg_l": {"end": [1.8, y, 1.0]}, "ik_leg_r": {"end": [-1.8, y, 1.0]}}}
            for y in ys
        ]
        clips_n = [{"id": "walk", "start": 0, "count": 5, "fps": 10.0, "loop": False, "durations_ms": durs}]
        gs_n = mqa.compute_ground_speed(rig_n, clips_n)["walk"]
        self.assertLessEqual(abs(gs_n["vox_per_s"] - expected_v) / expected_v, 0.02)
        self.assertEqual(gs_n["uneven"], 0.0)

    def test_builtin_infantry_walk_run_idle_and_negative_controls(self) -> None:
        spec = copy.deepcopy(sk.BUILTIN_TEMPLATES["infantry_humanoid"])
        bundle = cv.compile_csg_spec(spec, strict=False)
        gs = mqa.compute_ground_speed(bundle["motion_meta"]["rig_frames"], bundle["motion_meta"]["clips"])
        self.assertGreater(gs["walk"]["vox_per_s"], 15.0)
        self.assertEqual(gs["walk"]["uneven"], 0.0)
        self.assertGreater(gs["run"]["vox_per_s"], gs["walk"]["vox_per_s"])
        self.assertEqual(gs["run"]["uneven"], 0.0)
        self.assertEqual(gs["idle"]["vox_per_s"], 0.0)

        # Negative control 1: asymmetric L/R stride flags uneven > 0.25 & warning_flagged=True
        rig_asym = [
            {"ik_solved": {"ik_leg_l": {"end": [1.8, k * 2.0, 1.0]}, "ik_leg_r": {"end": [-1.8, k * 0.5, 1.0]}}}
            for k in range(4)
        ]
        gs_asym = mqa.compute_ground_speed(rig_asym, [{"id": "limp", "start": 0, "count": 4, "fps": 10.0, "loop": False}])["limp"]
        self.assertGreater(gs_asym["uneven"], 0.25)
        self.assertTrue(gs_asym["warning_flagged"])

        # Negative control 2: non-finite coords (inf/nan) and None handled cleanly without NaN/crash
        rig_bad = [
            {"ik_solved": {"ik_leg_l": {"end": [1.8, float("nan"), 1.0]}, "ik_leg_r": {"end": None}}},
            {"ik_solved": {"ik_leg_l": {"end": [1.8, float("inf"), 1.0]}, "ik_leg_r": {"end": [float("-inf"), 0.0, 1.0]}}},
            {"ik_solved": {"ik_leg_l": {"end": [1.8, 0.0, 1.0]}}},
        ]
        gs_bad = mqa.compute_ground_speed(rig_bad, [{"id": "bad", "start": 0, "count": 3, "fps": 10.0, "loop": False}])["bad"]
        self.assertTrue(math.isfinite(gs_bad["vox_per_s"]))
        self.assertTrue(math.isfinite(gs_bad["uneven"]))


class TestGroup6BoilAndEmissiveExclusion(unittest.TestCase):
    """Group 6: snap_voxel_bob reduces idle boil; emissive > 0.15 pixels excluded."""

    def test_snap_voxel_bob_strictly_reduces_boil(self) -> None:
        s_off = copy.deepcopy(sk.BUILTIN_TEMPLATES["infantry_humanoid"])
        s_off["clips"] = [copy.deepcopy(s_off["clips"][0])]
        s_off["clips"][0]["snap_voxel_bob"] = False

        s_on = copy.deepcopy(s_off)
        s_on["clips"][0]["snap_voxel_bob"] = True

        q_off = mqa.run_motion_qa_bundle(cv.compile_csg_spec(s_off, strict=False))["boil"]["idle"]
        q_on = mqa.run_motion_qa_bundle(cv.compile_csg_spec(s_on, strict=False))["boil"]["idle"]
        self.assertGreater(q_off["boil_ratio"], 0.0)
        self.assertLess(q_on["boil_ratio"], q_off["boil_ratio"])

    def test_emissive_exclusion_from_boil(self) -> None:
        # 16x16 opaque patch with pulsing 4x4 center (A-B-A flicker)
        frame_a = np.full((16, 16, 4), [80, 90, 100, 255], dtype=np.uint8)
        frame_b = frame_a.copy()
        frame_b[6:10, 6:10, :3] = [240, 250, 255]
        frames = [frame_a, frame_b, frame_a, frame_b]

        # Non-emissive A-B-A flicker MUST be caught
        res_plain = mqa.compute_boil_metric(frames, frames_emissive=None, loop=True, is_idle=True)
        self.assertGreater(res_plain["boil_ratio"], 0.0)

        # Emissive (> 0.15) pulsing center MUST be excluded -> boil_ratio == 0.0
        em_mask = np.zeros((16, 16), dtype=np.float32)
        em_mask[6:10, 6:10] = 0.85
        res_em = mqa.compute_boil_metric(frames, frames_emissive=[em_mask] * 4, loop=True, is_idle=True)
        self.assertEqual(res_em["boil_ratio"], 0.0)


class TestGroup7FloatingKeepHiddenAndCLI(unittest.TestCase):
    """Group 7: floating parts, review.keep/hidden occlusion, --arcs/--focus/--changes."""

    def test_floating_component_rejected(self) -> None:
        spec = {
            "schema": "vscsg/2",
            "asset_id": "floater",
            "role": "infantry",
            "parts": [
                {
                    "id": "body",
                    "parent_id": None,
                    "attach_xyz": [0, 0, 0],
                    "ops": [
                        {"type": "box", "min": [-2, -2, 0], "max": [2, 2, 4], "color": "#8899aa"},
                        {"type": "box", "min": [-1, -1, 10], "max": [1, 1, 12], "color": "#ff3355"},
                    ],
                }
            ],
        }
        bundle = cv.compile_csg_spec(spec, drop_floating=False, strict=False)
        self.assertGreater(bundle["parts"][0].floating_components, 0)
        with tempfile.TemporaryDirectory() as td:
            _, vs_path = _compile_to_vsvox(spec, Path(td), drop_floating=False)
            rep = rb.validate_vsvox_file(vs_path, role="infantry")
            self.assertGreater(rep["floating_components"], 0)
            self.assertTrue(any(d["code"] == "FLOATING_COMPONENT" for d in rep["diagnostics"]), rep["diagnostics"])

    def test_review_keep_hidden_strict_vs_advisory(self) -> None:
        def _make_hidden_spec(strict: bool) -> dict[str, Any]:
            return {
                "schema": "vscsg/2",
                "asset_id": "hidden_core",
                "role": "infantry",
                "parts": [
                    {
                        "id": "body",
                        "parent_id": None,
                        "attach_xyz": [0, 0, 0],
                        "ops": [
                            {"type": "box", "tag": "torso", "min": [-4, -4, 0], "max": [4, 4, 10], "color": "#556677"},
                            {"type": "box", "tag": "secret_core", "min": [-1, -1, 4], "max": [1, 1, 6], "color": "#45e6ff", "emissive": 0.9},
                        ],
                    }
                ],
                "review": {
                    "strict": strict,
                    "keep": [{"name": "secret_core", "tag": "secret_core", "min_px": 2, "views": [0, 90, 180, 270]}],
                },
            }

        bundle = cv.compile_csg_spec(_make_hidden_spec(True), strict=False)
        aud = mqa.audit_keep_and_hidden(bundle, bundle["review"], dirs=4)
        self.assertFalse(aud["keep_ok"])
        codes = {d["code"] for d in aud["diagnostics"]}
        self.assertIn("HIDDEN_CRITICAL_FEATURE", codes)
        self.assertIn("KEEP_FEATURE_BELOW_MIN", codes)
        self.assertTrue(all(h.get("occluded_by") for h in aud["hidden_findings"]))

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            sp_strict = root / "strict.json"
            sp_adv = root / "adv.json"
            sp_strict.write_text(json.dumps(_make_hidden_spec(True)), encoding="utf-8")
            sp_adv.write_text(json.dumps(_make_hidden_spec(False)), encoding="utf-8")

            r_strict = _run_cli("author-check", str(sp_strict), "--role", "infantry", "--out", str(root / "o_strict"))
            self.assertEqual(r_strict.returncode, 1, r_strict.stdout + r_strict.stderr)
            j_strict = json.loads(r_strict.stdout)
            self.assertFalse(j_strict["ok"])
            self.assertFalse(j_strict["motion_qa_summary"]["keep_ok"])

            r_adv = _run_cli("author-check", str(sp_adv), "--role", "infantry", "--out", str(root / "o_adv"))
            self.assertEqual(r_adv.returncode, 0, r_adv.stdout + r_adv.stderr)
            j_adv = json.loads(r_adv.stdout)
            self.assertTrue(j_adv["ok"])
            self.assertFalse(j_adv["motion_qa_summary"]["keep_ok"])

    def test_author_check_arcs_focus_changes_and_invalid_args(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            out_dir = root / "qa_out"
            spec_path = root / "ranger.json"

            # Run 1 (baseline)
            spec1 = _make_custom_infantry_spec(asset_id="ranger_cli", backpack_color="#3d4856")
            spec_path.write_text(json.dumps(spec1, indent=2), encoding="utf-8")
            r1 = _run_cli(
                "author-check", str(spec_path),
                "--role", "infantry",
                "--out", str(out_dir),
                "--arcs", "walk",
                "--focus", "head",
                "--changes",
            )
            self.assertEqual(r1.returncode, 0, r1.stdout + r1.stderr)
            self.assertLessEqual(len(r1.stdout.splitlines()), 40)
            j1 = json.loads(r1.stdout)
            self.assertTrue(j1["ok"])
            self.assertTrue((out_dir / "motion_arcs_walk.png").is_file())
            self.assertTrue((out_dir / "focus_head.png").is_file())
            self.assertTrue((out_dir / ".look_round_cache").is_dir())

            # Run 2: mutate backpack color on back -> changes_strip.png created showing changed angles only
            spec2 = _make_custom_infantry_spec(asset_id="ranger_cli", backpack_color="#d94f30")
            spec_path.write_text(json.dumps(spec2, indent=2), encoding="utf-8")
            r2 = _run_cli(
                "author-check", str(spec_path),
                "--role", "infantry",
                "--out", str(out_dir),
                "--arcs", "walk",
                "--focus", "head",
                "--changes",
            )
            self.assertEqual(r2.returncode, 0, r2.stdout + r2.stderr)
            self.assertLessEqual(len(r2.stdout.splitlines()), 40)
            strip_path = out_dir / "changes_strip.png"
            self.assertTrue(strip_path.is_file())
            with Image.open(strip_path) as im:
                self.assertGreater(im.width, 0)
                self.assertGreater(im.height, 0)
            lr_audit = json.loads((out_dir / "look_round_audit.json").read_text(encoding="utf-8"))
            chg = lr_audit["motion_qa"]["changes"]
            self.assertFalse(chg["is_baseline"])
            self.assertGreater(len(chg["changed_angles"]), 0)
            self.assertIn(180.0, chg["changed_angles"])

            # Invalid --arcs and --focus MUST exit 1
            r_bad_arc = _run_cli("author-check", str(spec_path), "--out", str(out_dir), "--arcs", "nonexistent_clip")
            self.assertEqual(r_bad_arc.returncode, 1)
            r_bad_foc = _run_cli("author-check", str(spec_path), "--out", str(out_dir), "--focus", "nonexistent_part")
            self.assertEqual(r_bad_foc.returncode, 1)


class TestGroup8CrossPipelineExports(unittest.TestCase):
    """Group 8: build-csg -> export-path-a, export-spritesheet (+ --no-aseprite-json), export-single-html."""

    def test_full_pipeline_exports_and_webgl2_syntax(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            spec_path = root / "ranger.json"
            build_dir = root / "build"
            path_a_dir = root / "path_a"
            sheet_dir = root / "sheet"
            sheet_no_ase_dir = root / "sheet_no_ase"
            html_path = root / "viewer.html"

            spec_path.write_text(json.dumps(_make_custom_infantry_spec(asset_id="v163_export"), indent=2), encoding="utf-8")

            # 1. build-csg -> .vsvox.json["motion_meta"]
            rbld = _run_cli("build-csg", str(spec_path), "--out", str(build_dir))
            self.assertEqual(rbld.returncode, 0, rbld.stdout + rbld.stderr)
            vs_path = build_dir / "v163_export.vsvox"
            manifest_path = build_dir / "v163_export.vsvox.json"
            self.assertTrue(vs_path.is_file())
            self.assertTrue(manifest_path.is_file())
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertIn("motion_meta", manifest)
            self.assertIn("ground_speed", manifest["motion_meta"])

            # 2. export-path-a -> metadata.json + C/N/E/T slice atlases
            rpa = _run_cli("export-path-a", str(vs_path), "--out", str(path_a_dir))
            self.assertEqual(rpa.returncode, 0, rpa.stdout + rpa.stderr)
            meta_pa = path_a_dir / "metadata.json"
            self.assertTrue(meta_pa.is_file())
            pa_json = json.loads(meta_pa.read_text(encoding="utf-8"))
            self.assertIn("parts", pa_json)
            pngs = list(path_a_dir.rglob("*.png"))
            self.assertGreaterEqual(len(pngs), 4, f"Expected C/N/E/T atlases, got {pngs}")

            # 3. export-spritesheet -> _aseprite.json, _frames.tres, _sheet.json
            rs = _run_cli("export-spritesheet", str(vs_path), "--out", str(sheet_dir), "--dirs", "4")
            self.assertEqual(rs.returncode, 0, rs.stdout + rs.stderr)
            ase_path = sheet_dir / "v163_export_aseprite.json"
            tres_path = sheet_dir / "v163_export_frames.tres"
            sjson_path = sheet_dir / "v163_export_sheet.json"
            self.assertTrue(ase_path.is_file())
            self.assertTrue(tres_path.is_file())
            self.assertTrue(sjson_path.is_file())

            ase = json.loads(ase_path.read_text(encoding="utf-8"))
            self.assertIsInstance(ase["frames"], list)
            self.assertGreater(len(ase["frames"]), 0)
            tags = ase["meta"]["frameTags"]
            self.assertGreater(len(tags), 0)
            # Contiguous frameTags verification
            expected_from = 0
            for tg in tags:
                self.assertEqual(tg["from"], expected_from, f"Non-contiguous frameTag: {tg}")
                self.assertGreaterEqual(tg["to"], tg["from"])
                expected_from = tg["to"] + 1
            self.assertEqual(expected_from, len(ase["frames"]))
            self.assertIn("events", ase["meta"])
            self.assertGreater(len(ase["meta"]["events"]), 0)
            self.assertIn("ground_speed", ase["meta"])
            self.assertIn("walk", ase["meta"]["ground_speed"])
            # Non-uniform frame durations present (fire clip uses 90/70/110ms)
            durs_set = {round(float(fr["duration"]), 2) for fr in ase["frames"]}
            self.assertGreater(len(durs_set), 1, f"Expected non-uniform durations, got {durs_set}")

            tres_txt = tres_path.read_text(encoding="utf-8")
            dur_matches = re.findall(r'"duration":\s*([0-9.]+)', tres_txt)
            self.assertGreater(len(dur_matches), 0)
            self.assertGreater(len({float(d) for d in dur_matches}), 1, "Expected non-uniform .tres durations")

            sjson = json.loads(sjson_path.read_text(encoding="utf-8"))
            self.assertIn("events", sjson)
            self.assertIn("ground_speed", sjson)
            self.assertTrue(any("durations_ms" in c for c in sjson["clips"]))

            # --no-aseprite-json MUST suppress _aseprite.json
            rs_no = _run_cli("export-spritesheet", str(vs_path), "--out", str(sheet_no_ase_dir), "--dirs", "4", "--no-aseprite-json")
            self.assertEqual(rs_no.returncode, 0, rs_no.stdout + rs_no.stderr)
            self.assertFalse((sheet_no_ase_dir / "v163_export_aseprite.json").exists())

            # 4. export-single-html --mode webgl2 -> valid HTML + node --check on inline <script>
            rh = _run_cli("export-single-html", str(vs_path), "--out", str(html_path), "--mode", "webgl2")
            self.assertEqual(rh.returncode, 0, rh.stdout + rh.stderr)
            html_txt = html_path.read_text(encoding="utf-8")
            self.assertIn("<html", html_txt.lower())
            scripts = [
                m.group(1)
                for m in re.finditer(r"<script(?![^>]*type=['\"]application/json['\"])[^>]*>(.*?)</script>", html_txt, re.S | re.I)
                if m.group(1).strip()
            ]
            self.assertGreater(len(scripts), 0, "No executable inline <script> found in exported HTML")
            for idx, js in enumerate(scripts):
                js_file = root / f"inline_{idx}.js"
                js_file.write_text(js, encoding="utf-8")
                nc = subprocess.run(["node", "--check", str(js_file)], capture_output=True, text=True, timeout=30)
                self.assertEqual(nc.returncode, 0, f"node --check failed on script {idx}: {nc.stderr}")


if __name__ == "__main__":
    unittest.main()
