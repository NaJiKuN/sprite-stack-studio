"""v1.6.9 Headless Closed-Loop AI Game Craft Studio test suite.

Covers:
1. `engine.aesthetic_qa` positive & negative controls, 0/38 real .vsvox false-positive
   guard, biome contrast (desert vs arctic), neon/muddy/confetti guards, opaque/empty
   RGBA handling, Vision-safe homogeneous `render_candidate_tournament()`, and CLI
   `author-check --biome` / `look-round --biome` integration.
2. `engine.agent_loop` `HeadlessCraftSession` Threshold-Guarded Directional Latch,
   monotonic `eval_<n>/`, post-cap `rollback_to_best()` with corrupt-primary fallback
   and unrecoverable pre-log `RuntimeError`, lossless `load()`, and `auto_repair_spec()`
   for `GROUND_Z_DETACHED` (Probes 5C/5D/5E/5F + `vsply/1`) and 4-stage `vsvfx/1` repair
   (incl. `extends` Ice ramp preservation, monotonicity-safe tail, clipping & joint).
3. Live stdio JSON-RPC 2.0 MCP server (`scripts/voxelstack_mcp.py`) over real subprocess
   pipes: both NDJSON and `Content-Length` framing, multibyte UTF-8, `id: 0` / `id: ""`,
   silent notifications, `-32700`/`-32600`/`-32601`/`-32602`, `NaN` & oversized NDJSON
   rejection, OS `fd=1` `os.write(1)` isolation, exact 8 non-union schemas, `tools/call`
   across all 8 tools, and all path-jail / `sim_run_probe` negative security controls.
4. `scripts/headless_scene_critic.py --mode headless` end-to-end, dynamic version parity
   (`>= 1.6.9`), protected ecosystem counts, and dual-registered `verify_g35_v169.gd`.

Run:
    python3 -W error::ResourceWarning -m unittest -v tests/test_v169_headless_agent_loop.py
"""

from __future__ import annotations

import base64
import copy
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from typing import Any

import numpy as np
from PIL import Image

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import aesthetic_qa as aqa  # noqa: E402
from engine import agent_loop as al  # noqa: E402
from engine import csg_voxel as csg  # noqa: E402
from engine import doc_router  # noqa: E402
from engine import vfx_tree as vt  # noqa: E402
from engine.image_safety import open_image_safe  # noqa: E402
from engine.vsvox import decode_vsvox  # noqa: E402

CLI_PY = REPO_ROOT / "cli.py"
MCP_PY = REPO_ROOT / "scripts" / "voxelstack_mcp.py"
SCENE_CRITIC_PY = REPO_ROOT / "scripts" / "headless_scene_critic.py"
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
GRIZZLY_VSVOX = ASSETS_DIR / "grizzly_v2.vsvox"
POWER_FACTORY_VSVOX = ASSETS_DIR / "power_factory_128.vsvox"
VERIFY_VS_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd"
VERIFY_G35_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_g35_v169.gd"
FRONTEND_DIR = REPO_ROOT / "frontend"


def _run_cli(*args: str, timeout: float = 60.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CLI_PY), *args],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _cube_csg_spec(
    *,
    asset_id: str = "plain_cube",
    size: int = 16,
    color: str = "#6d7f8f",
    canonical_dz: float = 1.0,
    hollow: bool = False,
    nub: bool = False,
    palette_extra: dict[str, str] | None = None,
) -> dict[str, Any]:
    pal = {"body": color, "dark": "#26323c", "light": "#c8d6e2"}
    if palette_extra:
        pal.update(palette_extra)
    grid_x = size + (2 if nub else 0)
    ops: list[dict[str, Any]] = [
        {"op": "add", "type": "box", "min": [0, 0, 0], "max": [size - 1, size - 1, size - 1], "color": color}
    ]
    if hollow and size >= 6:
        ops.append(
            {
                "op": "sub",
                "type": "box",
                "min": [2, 2, 2],
                "max": [size - 3, size - 3, size - 3],
            }
        )
    if nub:
        mid = size // 2
        ops.append(
            {
                "op": "add",
                "type": "box",
                "min": [size, mid, mid],
                "max": [size + 1, mid + 1, mid + 1],
                "color": "light",
            }
        )
    return {
        "schema": "vscsg/2",
        "asset_id": asset_id,
        "canonical_dz": canonical_dz,
        "role": "vehicle",
        "palette": pal,
        "parts": [
            {
                "id": "hull",
                "grid_xyz": [grid_x, size, size],
                "pivot_xyz": [size / 2.0, size / 2.0, 0.0],
                "attach_xyz": [0.0, 0.0, 0.0],
                "caster_layer_default": 0,
                "ops": ops,
            }
        ],
    }


def _articulated_tank_spec(
    *,
    asset_id: str = "art_tank",
    hull_color: str = "#4f6578",
    turret_color: str = "#2f3d4a",
    trim_color: str = "#d9a441",
    barrel_color: str = "#b8c7d4",
    hull_attach_z: float | None = 0.0,
    canonical_dz: float = 1.0,
    role: str = "vehicle",
) -> dict[str, Any]:
    hull: dict[str, Any] = {
        "id": "hull",
        "grid_xyz": [14, 18, 6],
        "pivot_xyz": [7.0, 9.0, 0.0],
        "caster_layer_default": 0,
        "ops": [
            {"op": "add", "type": "box", "min": [0, 0, 0], "max": [3, 17, 4], "color": "dark"},
            {"op": "add", "type": "box", "min": [10, 0, 0], "max": [13, 17, 4], "color": "dark"},
            {"op": "add", "type": "box", "min": [2, 2, 1], "max": [11, 15, 5], "color": "hull"},
            {"op": "add", "type": "box", "min": [3, 14, 3], "max": [10, 16, 4], "color": "trim"},
        ],
    }
    if hull_attach_z is not None:
        hull["attach_xyz"] = [0.0, 0.0, hull_attach_z]
    turret: dict[str, Any] = {
        "id": "turret",
        "parent_id": "hull",
        "grid_xyz": [8, 12, 5],
        "pivot_xyz": [4.0, 4.0, 0.0],
        "attach_xyz": [0.0, 0.0, 5.0],
        "caster_layer_default": 1,
        "ops": [
            {"op": "add", "type": "box", "min": [1, 1, 0], "max": [6, 7, 3], "color": "turret"},
            {"op": "add", "type": "box", "min": [3, 7, 1], "max": [4, 11, 2], "color": "barrel"},
            {"op": "add", "type": "box", "min": [2, 3, 3], "max": [5, 5, 4], "color": "trim"},
        ],
    }
    return {
        "schema": "vscsg/2",
        "asset_id": asset_id,
        "canonical_dz": canonical_dz,
        "role": role,
        "palette": {
            "hull": hull_color,
            "turret": turret_color,
            "trim": trim_color,
            "barrel": barrel_color,
            "dark": "#1f272e",
        },
        "parts": [hull, turret],
    }


def _make_base_vfx(
    *,
    vfx_id: str = "test_fx",
    nodes: list[dict[str, Any]],
    loop: bool = False,
    loop_period_s: float | None = None,
    act: dict[str, Any] | None = None,
) -> dict[str, Any]:
    spec: dict[str, Any] = {
        "schema": "vsvfx/1",
        "id": vfx_id,
        "role": "explosion",
        "seed": 17,
        "loop": loop,
        "nodes": nodes,
    }
    if loop and loop_period_s is not None:
        spec["loop_period_s"] = loop_period_s
    if act is not None:
        spec["act"] = act
    return spec


def _env(s0: float, ap: float, cl: float, su: float, di: float) -> dict[str, float]:
    return {
        "start_s": s0,
        "appear_s": ap,
        "climax_s": cl,
        "sustain_s": su,
        "dissipate_s": di,
    }


def _find_union_schema_violations(node: Any, path: str = "$") -> list[str]:
    violations: list[str] = []
    if isinstance(node, dict):
        for bad_kw in ("oneOf", "anyOf", "allOf"):
            if bad_kw in node:
                violations.append(f"{path}.{bad_kw}")
        t = node.get("type")
        if isinstance(t, list):
            violations.append(f"{path}.type={t!r} (array type forbidden)")
        if t == "object" and path != "$":
            props = node.get("properties")
            if not isinstance(props, dict) or not props:
                violations.append(f"{path}: untyped/empty nested object forbidden")
        for k, v in node.items():
            violations.extend(_find_union_schema_violations(v, f"{path}.{k}"))
    elif isinstance(node, list):
        for i, item in enumerate(node):
            violations.extend(_find_union_schema_violations(item, f"{path}[{i}]"))
    return violations


class _McpSubprocess:
    """Context-managed real subprocess MCP client with ResourceWarning-clean pipe teardown."""

    def __init__(
        self,
        *,
        cmd: list[str] | None = None,
        env_overrides: dict[str, str] | None = None,
    ) -> None:
        self._cmd = cmd or [sys.executable, str(MCP_PY)]
        self._env_overrides = env_overrides or {}
        self._proc: subprocess.Popen[bytes] | None = None
        self.stderr_data: bytes = b""

    def __enter__(self) -> _McpSubprocess:
        env = os.environ.copy()
        env.update(self._env_overrides)
        self._proc = subprocess.Popen(
            self._cmd,
            cwd=str(REPO_ROOT),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
        )
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        proc = self._proc
        if proc is None:
            return
        try:
            if proc.stdin is not None and not proc.stdin.closed:
                try:
                    proc.stdin.close()
                except OSError:
                    pass
            try:
                proc.wait(timeout=5.0)
            except subprocess.TimeoutExpired:
                proc.terminate()
                try:
                    proc.wait(timeout=3.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=3.0)
            if proc.stdout is not None and not proc.stdout.closed:
                try:
                    proc.stdout.read()
                except OSError:
                    pass
            if proc.stderr is not None and not proc.stderr.closed:
                try:
                    self.stderr_data = proc.stderr.read()
                except OSError:
                    pass
        finally:
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None and not stream.closed:
                    try:
                        stream.close()
                    except OSError:
                        pass
            self._proc = None

    def send_raw(self, data: bytes) -> None:
        assert self._proc is not None and self._proc.stdin is not None
        self._proc.stdin.write(data)
        self._proc.stdin.flush()

    def send_ndjson(self, obj: dict[str, Any]) -> None:
        raw = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8") + b"\n"
        self.send_raw(raw)

    def send_cl(self, obj: dict[str, Any]) -> None:
        body = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_raw(f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body)

    def recv_ndjson(self) -> dict[str, Any]:
        assert self._proc is not None and self._proc.stdout is not None
        line = self._proc.stdout.readline()
        if not line:
            raise AssertionError("Unexpected EOF reading NDJSON response from MCP server")
        return json.loads(line.decode("utf-8"))

    def recv_cl(self) -> dict[str, Any]:
        assert self._proc is not None and self._proc.stdout is not None
        content_len: int | None = None
        while True:
            hline = self._proc.stdout.readline()
            if not hline:
                raise AssertionError("Unexpected EOF reading Content-Length header from MCP server")
            if hline in (b"\r\n", b"\n"):
                break
            text = hline.decode("ascii").strip()
            if text.lower().startswith("content-length:"):
                content_len = int(text.split(":", 1)[1].strip())
        if content_len is None:
            raise AssertionError("Missing Content-Length header in MCP server reply")
        chunks: list[bytes] = []
        rem = content_len
        while rem > 0:
            chunk = self._proc.stdout.read(rem)
            if not chunk:
                raise AssertionError(f"Short read waiting for {rem} more Content-Length bytes")
            chunks.append(chunk)
            rem -= len(chunk)
        return json.loads(b"".join(chunks).decode("utf-8"))

    def call_tool_ndjson(self, tool_name: str, arguments: dict[str, Any], req_id: int = 1) -> dict[str, Any]:
        self.send_ndjson(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "method": "tools/call",
                "params": {"name": tool_name, "arguments": arguments},
            }
        )
        resp = self.recv_ndjson()
        if "result" not in resp:
            raise AssertionError(f"Expected result for {tool_name}, got: {resp}")
        return resp["result"]


class TestAestheticQAV169(unittest.TestCase):
    """Positive & negative controls for `engine.aesthetic_qa` and `--biome` CLI hooks."""

    def test_boring_brick_detectors_solid_nub_hollow_and_dz15(self) -> None:
        for label, kwargs in (
            ("plain_cube", dict(asset_id="plain_cube", size=16)),
            ("cube_1vox_nub", dict(asset_id="cube_nub", size=16, nub=True)),
            ("hollow_shell", dict(asset_id="hollow_cube", size=16, hollow=True)),
            ("dz15_brick", dict(asset_id="dz15_brick", size=16, canonical_dz=1.5)),
        ):
            with self.subTest(case=label):
                res = aqa.audit_asset_aesthetics(_cube_csg_spec(**kwargs), biome="temperate", role="vehicle")
                sil = res["silhouette_complexity"]
                self.assertTrue(sil["brick_flagged"], f"{label} should be brick_flagged: {sil}")
                self.assertFalse(sil["silhouette_ok"], f"{label} should fail silhouette_ok: {sil}")
                self.assertEqual(sil["brick_detector_mode"], "3d_core_plus_2d_open")

    def test_real_grizzly_and_all_38_vsvox_no_false_brick_or_neon(self) -> None:
        for yaw in (0.0, 45.0):
            res = aqa.audit_asset_aesthetics(GRIZZLY_VSVOX, biome="temperate", role="any", yaw_deg=yaw)
            self.assertFalse(res["silhouette_complexity"]["brick_flagged"], f"grizzly yaw={yaw}")
            self.assertTrue(res["silhouette_complexity"]["silhouette_ok"], f"grizzly yaw={yaw}")
            self.assertTrue(res["gameplay_1x_legibility"]["gameplay_1x_ok"], f"grizzly yaw={yaw}")

        vsvox_files = sorted(ASSETS_DIR.glob("*.vsvox"))
        self.assertEqual(len(vsvox_files), 38, "Expected 38 real .vsvox assets")
        brick_fps: list[str] = []
        neon_fps: list[str] = []
        for vf in vsvox_files:
            res = aqa.audit_asset_aesthetics(vf, biome="temperate", role="any", yaw_deg=45.0)
            if res["silhouette_complexity"]["brick_flagged"]:
                brick_fps.append(vf.name)
            if res["value_hierarchy"]["neon_oversaturation"]:
                neon_fps.append(vf.name)
        self.assertEqual(brick_fps, [], f"False-positive brick flags: {brick_fps}")
        self.assertEqual(neon_fps, [], f"False-positive neon flags: {neon_fps}")

    def test_biome_contrast_sand_tank_desert_vs_arctic(self) -> None:
        sand_tank = _articulated_tank_spec(
            asset_id="sand_tank",
            hull_color="#a38a61",
            turret_color="#a38a61",
            trim_color="#9c845d",
            barrel_color="#aa9168",
        )
        # CSG box ops read literal hex colors directly.
        for part in sand_tank["parts"]:
            for op in part["ops"]:
                ck = op.get("color")
                if ck in sand_tank["palette"]:
                    op["color"] = sand_tank["palette"][ck]
        res_desert = aqa.audit_asset_aesthetics(sand_tank, biome="desert", role="vehicle")
        res_arctic = aqa.audit_asset_aesthetics(sand_tank, biome="arctic", role="vehicle")
        self.assertFalse(
            res_desert["biome_contrast_de"]["biome_contrast_ok"],
            f"Expected desert fail: {res_desert['biome_contrast_de']}",
        )
        self.assertTrue(
            res_arctic["biome_contrast_de"]["biome_contrast_ok"],
            f"Expected arctic pass: {res_arctic['biome_contrast_de']}",
        )

    def test_muddy_confetti_and_neon_guards(self) -> None:
        # 1. Muddy monotone slab
        muddy_rgba = np.zeros((48, 48, 4), dtype=np.uint8)
        muddy_rgba[8:40, 8:40, :3] = (108, 108, 104)
        muddy_rgba[8:40, 8:40, 3] = 255
        res_muddy = aqa.audit_asset_aesthetics(muddy_rgba, biome="temperate")
        self.assertTrue(res_muddy["value_hierarchy"]["muddy_flat"], res_muddy["value_hierarchy"])
        self.assertFalse(res_muddy["value_hierarchy"]["value_hierarchy_ok"])

        # 2. Random RGB checkerboard -> confetti_noise
        rng = np.random.default_rng(12345)
        conf_rgba = np.zeros((48, 48, 4), dtype=np.uint8)
        conf_rgba[6:42, 6:42, :3] = rng.integers(0, 256, size=(36, 36, 3), dtype=np.uint8)
        conf_rgba[6:42, 6:42, 3] = 255
        res_conf = aqa.audit_asset_aesthetics(conf_rgba, biome="temperate")
        self.assertTrue(res_conf["value_hierarchy"]["confetti_noise"], res_conf["value_hierarchy"])
        self.assertFalse(res_conf["value_hierarchy"]["value_hierarchy_ok"])

        # 3. #ff00ff cube -> neon_oversaturation
        neon_spec = _cube_csg_spec(asset_id="neon_cube", size=16, color="#ff00ff")
        res_neon = aqa.audit_asset_aesthetics(neon_spec, biome="temperate")
        self.assertTrue(res_neon["value_hierarchy"]["neon_oversaturation"], res_neon["value_hierarchy"])
        self.assertFalse(res_neon["value_hierarchy"]["value_hierarchy_ok"])

    def test_opaque_empty_rgba_2d_limited_and_scattered_dots(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Opaque RGB PNG
            rgb_p = root / "opaque_rgb.png"
            rgb_im = Image.new("RGB", (32, 32), (100, 120, 140))
            try:
                rgb_im.save(rgb_p)
            finally:
                rgb_im.close()
            with self.assertRaises(ValueError):
                aqa.audit_asset_aesthetics(rgb_p, biome="temperate")

            # Opaque RGBA PNG (alpha == 255 everywhere)
            rgba_p = root / "opaque_rgba.png"
            rgba_im = Image.new("RGBA", (32, 32), (100, 120, 140, 255))
            try:
                rgba_im.save(rgba_p)
            finally:
                rgba_im.close()
            with self.assertRaises(ValueError):
                aqa.audit_asset_aesthetics(rgba_p, biome="temperate")

            # Empty transparent PNG -> ok=False, no crash
            empty_p = root / "empty.png"
            empty_im = Image.new("RGBA", (32, 32), (0, 0, 0, 0))
            try:
                empty_im.save(empty_p)
            finally:
                empty_im.close()
            res_empty = aqa.audit_asset_aesthetics(empty_p, biome="temperate")
            self.assertFalse(res_empty["ok"])
            self.assertEqual(res_empty["gameplay_1x_legibility"]["fg_1x_px"], 0)

            # Raw transparent RGBA -> 2d_only_limited mode
            arr = np.zeros((40, 40, 4), dtype=np.uint8)
            arr[10:30, 12:28, :3] = (80, 110, 140)
            arr[10:20, 15:25, :3] = (210, 220, 230)
            arr[10:30, 12:28, 3] = 255
            res_2d = aqa.audit_asset_aesthetics(arr, biome="temperate")
            self.assertEqual(res_2d["silhouette_complexity"]["brick_detector_mode"], "2d_only_limited")

        # Tiny scattered 1-vox dots -> gameplay_1x_ok == False
        dots = np.zeros((48, 48, 4), dtype=np.uint8)
        for y in range(4, 44, 10):
            for x in range(4, 44, 10):
                dots[y, x] = (220, 180, 90, 255)
        res_dots = aqa.audit_asset_aesthetics(dots, biome="temperate", role="infantry")
        self.assertFalse(res_dots["gameplay_1x_legibility"]["gameplay_1x_ok"])

    def test_candidate_tournaments_and_error_isolation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # 1. 3-asset tournament ranks best #1 (grizzly > neon cube > plain cube)
            good_tank = GRIZZLY_VSVOX
            neon_cube = _cube_csg_spec(asset_id="neon_bad", size=14, color="#ff00ff")
            plain_cube = _cube_csg_spec(asset_id="plain_bad", size=14, color="#7f7f7f")
            rep3 = aqa.render_candidate_tournament(
                [plain_cube, good_tank, neon_cube],
                root / "t3.png",
                biome="temperate",
                role="any",
            )
            self.assertEqual(rep3["schema"], "vstournament/1")
            self.assertEqual(rep3["winner_id"], "grizzly_v2")
            self.assertEqual(rep3["rankings"][0]["id"], "grizzly_v2")
            with open_image_safe(pathlib.Path(rep3["strip_path"])) as im:
                self.assertLessEqual(max(im.size), 1536)

            # 2. power_factory_128 5-candidate tournament fits <= 1536 px
            rep5 = aqa.render_candidate_tournament(
                [POWER_FACTORY_VSVOX] * 5,
                root / "t5_pf.png",
                biome="temperate",
                role="building",
            )
            with open_image_safe(pathlib.Path(rep5["strip_path"])) as im:
                self.assertLessEqual(max(im.size), 1536, f"Expected <= 1536 px, got {im.size}")

            # 3. 3-VFX tournament emits valid PNG + JSON
            v1 = vt.get_vfx_preset("artillery_explosion")
            v2 = vt.get_vfx_preset("frost_nova")
            v3 = vt.get_vfx_preset("fire_torch")
            rep_vfx = aqa.render_candidate_tournament(
                [v1, v2, v3],
                root / "t_vfx.png",
                biome="temperate",
            )
            self.assertEqual(rep_vfx["kind"], "vfx")
            self.assertTrue(pathlib.Path(rep_vfx["report_path"]).is_file())
            with open_image_safe(pathlib.Path(rep_vfx["strip_path"])) as im:
                self.assertLessEqual(max(im.size), 1536)
                self.assertGreater(im.size[0], 0)
            rep_json = json.loads(pathlib.Path(rep_vfx["report_path"]).read_text(encoding="utf-8"))
            self.assertEqual(len(rep_json["rankings"]), 3)

            # 4. Mixed vsvfx/1 + 3D raises ValueError
            with self.assertRaises(ValueError):
                aqa.render_candidate_tournament([v1, good_tank], root / "t_mix.png")

            # 5. 1 broken + 2 valid isolates [INVALID] last with score == -1.0
            broken_p = root / "missing_asset.vsvox"
            rep_iso = aqa.render_candidate_tournament(
                [broken_p, good_tank, plain_cube],
                root / "t_iso.png",
                biome="temperate",
                role="any",
            )
            last = rep_iso["rankings"][-1]
            self.assertFalse(last["valid"])
            self.assertEqual(last["score"], -1.0)
            self.assertIsNotNone(last["error"])
            self.assertEqual(rep_iso["rankings"][0]["valid"], True)

    def test_cli_author_check_and_look_round_biome_flags(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            spec_p = root / "tank.vscsg.json"
            spec_p.write_text(json.dumps(_articulated_tank_spec()), encoding="utf-8")

            # author-check WITH --biome desert
            ac_dir = root / "ac_desert"
            p_ac = _run_cli("author-check", str(spec_p), "--out", str(ac_dir), "--biome", "desert")
            self.assertEqual(p_ac.returncode, 0, p_ac.stderr + p_ac.stdout)
            ac_lines = p_ac.stdout.strip().splitlines()
            self.assertLessEqual(len(ac_lines), 40, f"author-check stdout exceeded 40 lines: {len(ac_lines)}")
            ac_payload = json.loads(p_ac.stdout)
            self.assertIn("aesthetic_summary", ac_payload)
            self.assertTrue((ac_dir / "aesthetic_audit.json").is_file())

            # author-check WITHOUT --biome omits aesthetic_summary
            ac_def_dir = root / "ac_default"
            p_ac_def = _run_cli("author-check", str(spec_p), "--out", str(ac_def_dir))
            self.assertEqual(p_ac_def.returncode, 0, p_ac_def.stderr + p_ac_def.stdout)
            ac_def_payload = json.loads(p_ac_def.stdout)
            self.assertNotIn("aesthetic_summary", ac_def_payload)

            # look-round WITH --biome desert
            lr_dir = root / "lr_desert"
            p_lr = _run_cli("look-round", str(spec_p), "--out", str(lr_dir), "--biome", "desert")
            self.assertEqual(p_lr.returncode, 0, p_lr.stderr + p_lr.stdout)
            self.assertIn("aes_score=", p_lr.stdout)
            lr_aud = json.loads((lr_dir / "look_round_audit.json").read_text(encoding="utf-8"))
            self.assertIn("aesthetic_audit", lr_aud)

            # look-round WITHOUT --biome omits aesthetic_audit
            lr_def_dir = root / "lr_default"
            p_lr_def = _run_cli("look-round", str(spec_p), "--out", str(lr_def_dir))
            self.assertEqual(p_lr_def.returncode, 0, p_lr_def.stderr + p_lr_def.stdout)
            self.assertNotIn("aes_score=", p_lr_def.stdout)
            lr_def_aud = json.loads((lr_def_dir / "look_round_audit.json").read_text(encoding="utf-8"))
            self.assertNotIn("aesthetic_audit", lr_def_aud)


class TestAgentLoopV169(unittest.TestCase):
    """Directional latch, rollback recovery, lossless reload & 4-stage auto-repair."""

    def _eval(
        self,
        *,
        compile_ok: bool = True,
        score: float = 64.0,
        warn_count: int = 0,
        hard_gates: dict[str, bool] | None = None,
        scalars: dict[str, float] | None = None,
    ) -> dict[str, Any]:
        return {
            "ok": compile_ok and all((hard_gates or {}).values()),
            "compile_ok": compile_ok,
            "score": score,
            "warn_count": warn_count,
            "hard_gates": hard_gates
            or {
                "compile_ok": compile_ok,
                "validate_ok": True,
                "gameplay_1x_ok": True,
                "value_hierarchy_ok": True,
                "silhouette_ok": True,
                "biome_contrast_ok": True,
            },
            "scalars": scalars if scalars is not None else {"biome_contrast_de": 0.38, "p25_de": 0.14},
            "diagnostics": ["d1"],
            "strip_path": None,
        }

    def test_directional_latch_budget_rollback_recovery_and_load(self) -> None:
        expected_verdict_keys = {
            "status",
            "iter",
            "accepted",
            "regressions",
            "tradeoff_notes",
            "best_iter",
            "best_score",
            "converged",
            "stop_reason",
            "remaining_iters",
            "next_hints",
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            sess = al.HeadlessCraftSession(root / "sess", max_iters=99, target_score=90.0)
            self.assertEqual(sess.max_iters, 4, "max_iters=99 must clamp to 4")

            # Monotonic eval_<n>/ directories
            e1 = sess.evaluate_spec(_articulated_tank_spec(asset_id="m1"))
            e2 = sess.evaluate_spec(_articulated_tank_spec(asset_id="m2"))
            self.assertTrue((sess.out_dir / "eval_1").is_dir())
            self.assertTrue((sess.out_dir / "eval_2").is_dir())
            self.assertTrue(e1["compile_ok"] and e2["compile_ok"])

            # Iter 1: baseline accepted (score=64, de=0.38, warn=2)
            s1 = {"id": "s1", "v": 1}
            v1 = sess.record_iteration(s1, self._eval(score=64.0, warn_count=2, scalars={"biome_contrast_de": 0.38}))
            self.assertEqual(set(v1.keys()), expected_verdict_keys)
            self.assertEqual(v1["status"], "accepted")
            self.assertTrue(v1["accepted"])

            # Iter 2: equal-score warning cleanup ACCEPTED
            s2 = {"id": "s2", "v": 2}
            v2 = sess.record_iteration(s2, self._eval(score=64.0, warn_count=0, scalars={"biome_contrast_de": 0.38}))
            self.assertEqual(v2["status"], "accepted")
            self.assertEqual(v2["best_iter"], 2)

            # Iter 3: Pareto upgrade (64 -> 89, de: 0.38 -> 0.35, still >= 0.12) ACCEPTED with tradeoff_notes
            s3 = {"id": "s3", "v": 3}
            v3 = sess.record_iteration(s3, self._eval(score=89.0, warn_count=0, scalars={"biome_contrast_de": 0.35}))
            self.assertEqual(v3["status"], "accepted")
            self.assertTrue(v3["tradeoff_notes"], "Expected tradeoff_notes for passing-side drop")
            self.assertEqual(v3["best_iter"], 3)

            # Iter 4: hard-gate True -> False REJECTED
            s4 = {"id": "s4", "v": 4}
            v4 = sess.record_iteration(
                s4,
                self._eval(
                    score=95.0,
                    hard_gates={
                        "compile_ok": True,
                        "validate_ok": False,
                        "gameplay_1x_ok": True,
                        "value_hierarchy_ok": True,
                        "silhouette_ok": True,
                        "biome_contrast_ok": True,
                    },
                    scalars={"biome_contrast_de": 0.35},
                ),
            )
            self.assertEqual(set(v4.keys()), expected_verdict_keys)
            self.assertEqual(v4["status"], "rejected")
            self.assertFalse(v4["accepted"])
            self.assertEqual(v4["best_iter"], 3)
            self.assertEqual(v4["stop_reason"], "max_iters_reached")

            # Iter 5: budget exhausted with uniform keys
            v5 = sess.record_iteration({"id": "s5"}, self._eval(score=99.0))
            self.assertEqual(set(v5.keys()), expected_verdict_keys)
            self.assertEqual(v5["status"], "budget_exhausted")
            self.assertEqual(v5["remaining_iters"], 0)

            # Post-cap repeated rollback_to_best() logs ONLY in events[]
            iters_before = len(sess.get_ledger()["iterations"])
            rb1 = sess.rollback_to_best()
            self.assertEqual(rb1, s3)

            # Corrupt best_spec.json -> recovers from iter_3/spec.json and re-materializes
            best_p = sess.out_dir / "best_spec.json"
            best_p.write_text("{corrupt", encoding="utf-8")
            rb2 = sess.rollback_to_best()
            self.assertEqual(rb2, s3)
            self.assertEqual(json.loads(best_p.read_text(encoding="utf-8")), s3)

            # Delete best_spec.json -> recovers again
            best_p.unlink()
            rb3 = sess.rollback_to_best()
            self.assertEqual(rb3, s3)
            ledger_after_rb = sess.get_ledger()
            self.assertEqual(len(ledger_after_rb["iterations"]), iters_before)
            self.assertEqual(len(ledger_after_rb["events"]), 3)
            self.assertEqual(ledger_after_rb["remaining_iters"], 0)
            self.assertEqual(ledger_after_rb["best_iter"], 3)

            # Lossless load()
            reloaded = al.HeadlessCraftSession.load(sess.ledger_path)
            self.assertEqual(reloaded.get_ledger(), sess.get_ledger())

            # Unrecoverable rollback raises RuntimeError BEFORE logging event
            ev_count_before = len(sess.get_ledger()["events"])
            best_p.write_text('{"tampered": true}', encoding="utf-8")
            (sess.out_dir / "iter_3" / "spec.json").unlink()
            with self.assertRaises(RuntimeError):
                sess.rollback_to_best()
            self.assertEqual(len(sess.get_ledger()["events"]), ev_count_before)

    def test_scalar_threshold_crossing_and_failing_scalar_regression_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # 1. Threshold-crossing regression (0.14 >= 0.12 -> 0.10 < 0.12)
            s_cross = al.HeadlessCraftSession(root / "cross", max_iters=4)
            s_cross.record_iteration({"id": "a"}, self._eval(score=50.0, scalars={"biome_contrast_de": 0.14}))
            v_cross = s_cross.record_iteration({"id": "b"}, self._eval(score=92.0, scalars={"biome_contrast_de": 0.10}))
            self.assertEqual(v_cross["status"], "rejected")
            self.assertTrue(any("crossed failing threshold" in r for r in v_cross["regressions"]))

            # 2. Already-failing scalar worsening beyond SCALAR_REGRESSION_TOL (0.10 -> 0.05)
            s_fail = al.HeadlessCraftSession(root / "fail", max_iters=4)
            s_fail.record_iteration({"id": "a"}, self._eval(score=50.0, scalars={"biome_contrast_de": 0.10}))
            v_fail = s_fail.record_iteration({"id": "b"}, self._eval(score=92.0, scalars={"biome_contrast_de": 0.05}))
            self.assertEqual(v_fail["status"], "rejected")
            self.assertTrue(any("Failing scalar worsened" in r for r in v_fail["regressions"]))

    def test_auto_repair_ground_z_detached_all_probes_and_vsply(self) -> None:
        # 1. canonical_dz=1.5 replace /2 (attach_xyz present) + zero caller mutation
        spec_rep = _articulated_tank_spec(asset_id="float_rep", hull_attach_z=4.0, canonical_dz=1.5)
        snap = copy.deepcopy(spec_rep)
        res_rep = al.auto_repair_spec(spec_rep, role="vehicle")
        self.assertEqual(spec_rep, snap, "Caller dict must not be mutated")
        self.assertTrue(res_rep["ok"] and res_rep["changed"] and res_rep["after_ok"])
        self.assertEqual(res_rep["patch_log"][0]["op"], "replace")
        self.assertEqual(res_rep["patch_log"][0]["path"], "/parts/0/attach_xyz/2")

        # 2. canonical_dz=1.5 add (attach_xyz absent on root owning floating layer-0 child)
        spec_add = {
            "schema": "vscsg/2",
            "asset_id": "float_add",
            "canonical_dz": 1.5,
            "role": "vehicle",
            "parts": [
                {
                    "id": "chassis",
                    "grid_xyz": [12, 14, 6],
                    "pivot_xyz": [6.0, 7.0, 0.0],
                    "caster_layer_default": 1,
                    "ops": [{"op": "add", "type": "box", "min": [1, 1, 0], "max": [10, 12, 4], "color": "#4f6578"}],
                },
                {
                    "id": "skid",
                    "parent_id": "chassis",
                    "grid_xyz": [10, 12, 4],
                    "pivot_xyz": [5.0, 6.0, 0.0],
                    "attach_xyz": [0.0, 0.0, 5.0],
                    "caster_layer_default": 0,
                    "ops": [{"op": "add", "type": "box", "min": [0, 0, 0], "max": [9, 11, 2], "color": "#1f272e"}],
                },
            ],
        }
        res_add = al.auto_repair_spec(spec_add, role="vehicle")
        self.assertTrue(res_add["ok"] and res_add["changed"])
        self.assertEqual(res_add["patch_log"][0]["op"], "add")
        self.assertEqual(res_add["patch_log"][0]["path"], "/parts/0/attach_xyz")

        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            base_tank = _articulated_tank_spec(asset_id="base_tank", hull_attach_z=4.0, canonical_dz=1.0)
            base_path = root / "base_tank.vscsg.json"
            base_path.write_text(json.dumps(base_tank), encoding="utf-8")

            # 3. Probe 5C: inherited root via extends
            child_5c = {
                "schema": "vscsg/2",
                "asset_id": "probe_5c",
                "extends": base_path.name,
                "role": "vehicle",
            }
            res_5c = al.auto_repair_spec(child_5c, role="vehicle", base_dir=root)
            self.assertTrue(res_5c["ok"] and res_5c["changed"], res_5c)
            self.assertEqual(res_5c["repaired_spec"].get("extends"), base_path.name)
            self.assertEqual(res_5c["patch_log"][0]["path"], "/parts/-")

            # 4. Probe 5D: child turret override missing parent_id grounds hull with zero FLOATING_PIVOT
            child_5d = {
                "schema": "vscsg/2",
                "asset_id": "probe_5d",
                "extends": base_path.name,
                "role": "vehicle",
                "parts": [
                    {
                        "id": "turret",
                        "ops": [
                            {"op": "add", "type": "box", "min": [2, 2, 0], "max": [5, 6, 3], "color": "turret"},
                            {"op": "add", "type": "box", "min": [3, 6, 1], "max": [4, 11, 2], "color": "barrel"},
                        ],
                    }
                ],
            }
            res_5d = al.auto_repair_spec(child_5d, role="vehicle", base_dir=root)
            self.assertTrue(res_5d["ok"] and res_5d["changed"], res_5d)
            patched_ids = [p.get("after", {}).get("id") for p in res_5d["patch_log"] if isinstance(p.get("after"), dict)]
            self.assertIn("hull", patched_ids, f"Probe 5D must ground hull, not turret: {res_5d['patch_log']}")
            self.assertNotIn("turret", patched_ids)

        # 5. Probe 5E: split layer (layer-1 root owning layer-0 child)
        spec_5e = {
            "schema": "vscsg/2",
            "asset_id": "probe_5e",
            "canonical_dz": 1.0,
            "role": "vehicle",
            "palette": {"hull": "#4f6578", "dark": "#222a31", "trim": "#d9a441"},
            "parts": [
                {
                    "id": "chassis",
                    "grid_xyz": [12, 14, 6],
                    "pivot_xyz": [6.0, 7.0, 0.0],
                    "attach_xyz": [0.0, 0.0, 5.0],
                    "caster_layer_default": 1,
                    "ops": [{"op": "add", "type": "box", "min": [1, 1, 0], "max": [10, 12, 4], "color": "hull"}],
                },
                {
                    "id": "skid",
                    "parent_id": "chassis",
                    "grid_xyz": [10, 12, 3],
                    "pivot_xyz": [5.0, 6.0, 0.0],
                    "attach_xyz": [0.0, 0.0, -2.0],
                    "caster_layer_default": 0,
                    "ops": [{"op": "add", "type": "box", "min": [0, 0, 0], "max": [9, 11, 2], "color": "dark"}],
                },
            ],
        }
        res_5e = al.auto_repair_spec(spec_5e, role="vehicle")
        self.assertTrue(res_5e["ok"] and res_5e["changed"], res_5e)
        self.assertEqual(res_5e["patch_log"][0]["path"], "/parts/0/attach_xyz/2")

        # 6. Probe 5F: aircraft stays airborne
        spec_5f = _articulated_tank_spec(asset_id="probe_5f", hull_attach_z=8.0, role="aircraft")
        res_5f = al.auto_repair_spec(spec_5f, role="any")
        self.assertFalse(res_5f["changed"], "Aircraft must stay airborne")
        self.assertEqual(res_5f["repaired_spec"]["parts"][0]["attach_xyz"][2], 8.0)

        # 7. vsply/1 grounding
        ply_float = {
            "schema": "vsply/1",
            "asset_id": "ply_float",
            "role": "vehicle",
            "palette": {"hull": "#4f6272", "dark": "#263038", "trim": "#d9a441"},
            "parts": [
                {
                    "id": "hull",
                    "parent_id": None,
                    "size_xyz": [10, 12, 6],
                    "pivot_xyz": [5, 6, 0],
                    "attach_xyz": [0, 0, 4],
                    "caster_layer": 0,
                    "layers": [{"op": "extrude", "z": 0, "height": 5, "rect": [1, 1, 8, 10], "color": "hull"}],
                }
            ],
        }
        res_ply = al.auto_repair_spec(ply_float, role="vehicle")
        self.assertTrue(res_ply["ok"] and res_ply["changed"], res_ply)
        self.assertEqual(res_ply["repaired_spec"]["parts"][0]["attach_xyz"][2], 0.0)

    def test_auto_repair_vfx_4stage_matrix(self) -> None:
        # 1. Stage 1: loop: true + non-null act -> cleared
        loop_act = copy.deepcopy(vt.get_vfx_preset("fire_torch"))
        loop_act["id"] = "loop_with_act"
        loop_act["act"] = {"hit_s": 0.2, "hitstop_s": 0.05}
        res_loop = al.auto_repair_spec(loop_act)
        self.assertTrue(res_loop["ok"] and res_loop["changed"], res_loop)
        self.assertIsNone(res_loop["repaired_spec"]["act"])

        # 2. Stage 2: extends Ice ramp keeps #2ce8f5
        ice_child = {
            "schema": "vsvfx/1",
            "id": "ice_clip",
            "extends": "frost_nova",
            "role": "explosion",
            "seed": 3,
        }
        # Force a clipping override via materialized test? Use a child with extends + bad node?
        # Even better: verify frost_nova child repair preserves #2ce8f5 when extends triggers Stage 2.
        base_frost = vt.get_vfx_preset("frost_nova")
        with mock.patch.object(
            vt,
            "_resolve_extends",
            return_value=(
                {
                    **copy.deepcopy(base_frost),
                    "id": "ice_ext_child",
                    "nodes": [
                        {**copy.deepcopy(base_frost["nodes"][0]), "radius_px": 34.0},
                        copy.deepcopy(base_frost["nodes"][1]),
                    ],
                },
                None,
            ),
        ):
            res_ice = al.auto_repair_spec(ice_child)
        self.assertTrue(res_ice["changed"], res_ice)
        rep_nodes = res_ice["repaired_spec"].get("nodes") or []
        self.assertTrue(rep_nodes, "Expected Stage 2 materialized nodes")
        all_hex = {c.lower() for n in rep_nodes for c in (n.get("ramp") or [])}
        self.assertIn("#2ce8f5", all_hex, f"Ice ramp corrupted: {all_hex}")

        # 3. sustain_s=10.0 burst/flash & climax_s=9.95,sustain_s=10.0 monotonicity
        cases: list[tuple[str, dict[str, Any]]] = [
            (
                "sustain_10_burst",
                _make_base_vfx(
                    vfx_id="s10b",
                    nodes=[
                        {
                            "id": "b",
                            "kind": "burst",
                            "count": 6,
                            "pixel_size": 3,
                            "speed_px_s": 25.0,
                            "ramp_preset": "fire",
                            "envelope": _env(0.0, 0.2, 1.0, 10.0, 10.0),
                        }
                    ],
                ),
            ),
            (
                "climax_995_sustain_10",
                _make_base_vfx(
                    vfx_id="c995",
                    nodes=[
                        {
                            "id": "f",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 10.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.0, 0.1, 9.95, 10.0, 10.0),
                        }
                    ],
                ),
            ),
            (
                "delayed_node",
                _make_base_vfx(
                    vfx_id="delayed",
                    nodes=[
                        {
                            "id": "f1",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 8.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.0, 0.05, 0.1, 0.2, 0.4),
                        },
                        {
                            "id": "f2",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 8.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.5, 0.55, 0.6, 0.78, 0.8),
                        },
                    ],
                ),
            ),
            (
                "zero_span",
                _make_base_vfx(
                    vfx_id="zspan",
                    nodes=[
                        {
                            "id": "f",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 8.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.2, 0.2, 0.2, 0.2, 0.2),
                        }
                    ],
                ),
            ),
            (
                "decal_scorch_ns_dur",
                _make_base_vfx(
                    vfx_id="scorch_ns",
                    nodes=[
                        {
                            "id": "sc",
                            "kind": "decal_scorch",
                            "count": 1,
                            "radius_px": 10.0,
                            "ramp_preset": "smoke",
                            "envelope": _env(0.0, 0.05, 0.1, 1.5, 2.0),
                        },
                        {
                            "id": "fl",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 9.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.0, 0.05, 0.1, 0.38, 0.4),
                        },
                    ],
                ),
            ),
            (
                "flash_r22",
                _make_base_vfx(
                    vfx_id="fl22",
                    nodes=[
                        {
                            "id": "f",
                            "kind": "flash",
                            "count": 1,
                            "radius_px": 22.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.0, 0.04, 0.08, 0.16, 0.35),
                        }
                    ],
                ),
            ),
            (
                "smoke_rise90",
                _make_base_vfx(
                    vfx_id="smk90",
                    nodes=[
                        {
                            "id": "s",
                            "kind": "smoke",
                            "count": 6,
                            "pixel_size": 4,
                            "rise_px_s": 90.0,
                            "ramp_preset": "smoke",
                            "envelope": _env(0.0, 0.05, 0.15, 0.35, 0.65),
                        }
                    ],
                ),
            ),
            (
                "debris_grav220",
                _make_base_vfx(
                    vfx_id="deb220",
                    nodes=[
                        {
                            "id": "d",
                            "kind": "debris",
                            "count": 8,
                            "pixel_size": 3,
                            "speed_px_s": 50.0,
                            "gravity_px_s2": 220.0,
                            "ramp_preset": "stone",
                            "envelope": _env(0.0, 0.04, 0.12, 0.32, 0.6),
                        }
                    ],
                ),
            ),
            (
                "burst_default_speed",
                _make_base_vfx(
                    vfx_id="bdef",
                    nodes=[
                        {
                            "id": "b",
                            "kind": "burst",
                            "count": 8,
                            "pixel_size": 3,
                            "ramp_preset": "fire",
                            "envelope": _env(0.0, 0.04, 0.12, 0.35, 0.7),
                        }
                    ],
                ),
            ),
            (
                "burst_speed400",
                _make_base_vfx(
                    vfx_id="b400",
                    nodes=[
                        {
                            "id": "b",
                            "kind": "burst",
                            "count": 8,
                            "pixel_size": 3,
                            "speed_px_s": 400.0,
                            "ramp_preset": "fire",
                            "envelope": _env(0.0, 0.04, 0.12, 0.25, 0.5),
                        }
                    ],
                ),
            ),
            (
                "ring_offset28",
                _make_base_vfx(
                    vfx_id="ro28",
                    nodes=[
                        {
                            "id": "r",
                            "kind": "ring",
                            "count": 1,
                            "radius_px": 10.0,
                            "offset_xy": [28.0, 0.0],
                            "ramp_preset": "ice",
                            "envelope": _env(0.0, 0.04, 0.12, 0.24, 0.5),
                        }
                    ],
                ),
            ),
            (
                "joint_clip_and_tail",
                _make_base_vfx(
                    vfx_id="joint",
                    nodes=[
                        {
                            "id": "r",
                            "kind": "ring",
                            "count": 1,
                            "radius_px": 30.0,
                            "ramp_preset": "fire",
                            "envelope": _env(0.0, 0.04, 0.12, 0.49, 0.5),
                        },
                        {
                            "id": "b",
                            "kind": "burst",
                            "count": 8,
                            "pixel_size": 3,
                            "speed_px_s": 180.0,
                            "ramp_preset": "gold",
                            "envelope": _env(0.0, 0.04, 0.12, 0.49, 0.5),
                        },
                    ],
                ),
            ),
        ]

        for label, fx_spec in cases:
            with self.subTest(vfx_case=label):
                snap = copy.deepcopy(fx_spec)
                res = al.auto_repair_spec(fx_spec)
                self.assertEqual(fx_spec, snap, f"{label} mutated caller dict")
                self.assertTrue(res["ok"] and res["after_ok"], f"{label} did not converge: {res}")
                # Check envelope monotonicity on every repaired node
                for node in res["repaired_spec"]["nodes"]:
                    env = node["envelope"]
                    self.assertLessEqual(env["start_s"], env["appear_s"] + 1e-9)
                    self.assertLessEqual(env["appear_s"], env["climax_s"] + 1e-9)
                    self.assertLessEqual(env["climax_s"], env["sustain_s"] + 1e-9)
                    self.assertLessEqual(env["sustain_s"], env["dissipate_s"] + 1e-9)


class TestMcpServerV169(unittest.TestCase):
    """Live stdio JSON-RPC 2.0 MCP server tests over real subprocess pipes."""

    def test_framing_utf8_ids_notifications_errors_and_schemas(self) -> None:
        utf8_marker = "ΔE-مرحبا-🚀"
        with _McpSubprocess() as cli:
            # 1. NDJSON initialize
            cli.send_ndjson({"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {}})
            r0 = cli.recv_ndjson()
            self.assertEqual(r0["id"], 0, "id=0 must receive a reply")
            self.assertEqual(r0["result"]["protocolVersion"], "2024-11-05")

            # 2. id="" must reply
            cli.send_ndjson({"jsonrpc": "2.0", "id": "", "method": "ping"})
            r_empty = cli.recv_ndjson()
            self.assertEqual(r_empty["id"], "")
            self.assertEqual(r_empty["result"], {})

            # 3. Silent notification (no bytes emitted before next response)
            cli.send_ndjson({"jsonrpc": "2.0", "method": "notifications/initialized"})

            # 4. Content-Length framing with multibyte UTF-8
            cli.send_cl(
                {
                    "jsonrpc": "2.0",
                    "id": utf8_marker,
                    "method": "ping",
                }
            )
            r_cl = cli.recv_cl()
            self.assertEqual(r_cl["id"], utf8_marker)
            self.assertEqual(r_cl["result"], {})

            # 5. Parse error (-32700): bad JSON, NaN, invalid UTF-8
            cli.send_raw(b"{not-json\n")
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32700)
            cli.send_raw(b'{"jsonrpc":"2.0","id":1,"method":"ping","x":NaN}\n')
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32700)
            cli.send_raw(b'{"jsonrpc":"2.0","id":1,"method":"\xff\xfe"}\n')
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32700)

            # 6. Invalid request (-32600) & oversized NDJSON (> 2 MiB)
            cli.send_ndjson({"jsonrpc": "1.0", "id": 2, "method": "ping"})
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32600)

            # 7. Unknown method (-32601)
            cli.send_ndjson({"jsonrpc": "2.0", "id": 3, "method": "no/such/method"})
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32601)

            # 8. Invalid params (-32602): non-object params, unknown tool, bad arg type
            cli.send_ndjson({"jsonrpc": "2.0", "id": 4, "method": "ping", "params": [1, 2]})
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32602)
            cli.send_ndjson({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "bogus"}})
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32602)
            cli.send_ndjson(
                {
                    "jsonrpc": "2.0",
                    "id": 6,
                    "method": "tools/call",
                    "params": {"name": "studio_route_doc", "arguments": {"topic": 123}},
                }
            )
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32602)

            # 9. tools/list: exact 12 non-union additionalProperties:false tools
            cli.send_ndjson({"jsonrpc": "2.0", "id": 7, "method": "tools/list"})
            tools_res = cli.recv_ndjson()["result"]["tools"]
            self.assertEqual(len(tools_res), 12)
            for tool in tools_res:
                schema = tool["inputSchema"]
                self.assertIs(schema.get("additionalProperties"), False, tool["name"])
                violations = _find_union_schema_violations(schema)
                self.assertEqual(violations, [], f"{tool['name']} schema violations: {violations}")

            # 10. Oversized NDJSON line (> 2 MiB) -> -32600
            cli.send_raw(b'{"a":"' + (b"x" * (2 * 1024 * 1024 + 64)) + b'"}\n')
            self.assertEqual(cli.recv_ndjson()["error"]["code"], -32600)

    def test_os_fd1_isolation(self) -> None:
        wrapper = (
            "import os, sys\n"
            f"sys.path.insert(0, {str(REPO_ROOT / 'scripts')!r})\n"
            "import voxelstack_mcp as m\n"
            "orig = m.McpServer.handle_request\n"
            "def noisy(self, req):\n"
            "    os.write(1, b'RAW_FD1_NOISE\\n')\n"
            "    print('PY_STDOUT_NOISE')\n"
            "    return orig(self, req)\n"
            "m.McpServer.handle_request = noisy\n"
            "raise SystemExit(m.main([]))\n"
        )
        with _McpSubprocess(cmd=[sys.executable, "-c", wrapper]) as cli:
            cli.send_ndjson({"jsonrpc": "2.0", "id": 1, "method": "ping"})
            resp = cli.recv_ndjson()
            self.assertEqual(resp["id"], 1)
            self.assertEqual(resp["result"], {})
        self.assertIn(b"RAW_FD1_NOISE", cli.stderr_data)
        self.assertIn(b"PY_STDOUT_NOISE", cli.stderr_data)

    def test_tools_call_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            with _McpSubprocess(env_overrides={"VOXELSTACK_MCP_ALLOWED_DIRS": str(root)}) as cli:
                # 1. studio_route_doc
                r_doc = cli.call_tool_ndjson("studio_route_doc", {"topic": "skills", "schema_json": True}, req_id=1)
                self.assertFalse(r_doc["isError"], r_doc)

                # 2. craft_tournament
                t_out = root / "mcp_t"
                r_t = cli.call_tool_ndjson(
                    "craft_tournament",
                    {
                        "candidate_paths": [str(GRIZZLY_VSVOX), str(POWER_FACTORY_VSVOX)],
                        "biome": "temperate",
                        "out_dir": str(t_out),
                    },
                    req_id=2,
                )
                self.assertFalse(r_t["isError"], r_t)
                self.assertEqual(r_t["content"][1]["type"], "image")

                # 3. craft_audit_asset on power_factory_128.vsvox -> re-wrapped <= 1536 px
                r_asset = cli.call_tool_ndjson(
                    "craft_audit_asset",
                    {"source_path": str(POWER_FACTORY_VSVOX), "biome": "temperate", "role": "building"},
                    req_id=3,
                )
                self.assertFalse(r_asset["isError"], r_asset)
                img_blocks = [c for c in r_asset["content"] if c.get("type") == "image"]
                self.assertEqual(len(img_blocks), 1, f"Expected image block: {r_asset['content'][0]}")
                png_bytes = base64.b64decode(img_blocks[0]["data"])
                self.assertTrue(png_bytes.startswith(b"\x89PNG\r\n\x1a\n"))
                tmp_png = root / "pf_decoded.png"
                tmp_png.write_bytes(png_bytes)
                with open_image_safe(tmp_png) as im:
                    self.assertLessEqual(max(im.size), 1536)

                # 4. craft_audit_vfx -> <= 30-line text AND valid decoded Base64 PNG signature
                vfx_json = json.dumps(vt.get_vfx_preset("artillery_explosion"))
                r_vfx = cli.call_tool_ndjson(
                    "craft_audit_vfx",
                    {"inline_spec_json": vfx_json, "frames": 8},
                    req_id=4,
                )
                self.assertFalse(r_vfx["isError"], r_vfx)
                vfx_text = r_vfx["content"][0]["text"]
                self.assertLessEqual(len(vfx_text.splitlines()), 30, f"Too many lines: {len(vfx_text.splitlines())}")
                vfx_png = base64.b64decode(r_vfx["content"][1]["data"])
                self.assertTrue(vfx_png.startswith(b"\x89PNG\r\n\x1a\n"))

                # 5. craft_auto_repair include_spec toggle
                bad_tank = json.dumps(_articulated_tank_spec(asset_id="mcp_float", hull_attach_z=4.0))
                r_rep_false = cli.call_tool_ndjson(
                    "craft_auto_repair",
                    {"inline_spec_json": bad_tank, "role": "vehicle", "include_spec": False},
                    req_id=5,
                )
                self.assertFalse(r_rep_false["isError"], r_rep_false)
                self.assertNotIn("repaired_spec", json.loads(r_rep_false["content"][0]["text"]))

                r_rep_true = cli.call_tool_ndjson(
                    "craft_auto_repair",
                    {"inline_spec_json": bad_tank, "role": "vehicle", "include_spec": True},
                    req_id=6,
                )
                self.assertFalse(r_rep_true["isError"], r_rep_true)
                self.assertIn("repaired_spec", json.loads(r_rep_true["content"][0]["text"]))

                # 6. craft_export_bundle
                exp_dir = root / "exp_html"
                r_exp = cli.call_tool_ndjson(
                    "craft_export_bundle",
                    {
                        "source_path": str(GRIZZLY_VSVOX),
                        "format": "single_html",
                        "out_dir": str(exp_dir),
                    },
                    req_id=7,
                )
                self.assertFalse(r_exp["isError"], r_exp)
                self.assertTrue(json.loads(r_exp["content"][0]["text"])["ok"])

                # 7. scene_headless_capture (headless mode)
                sc_dir = root / "mcp_sc"
                r_sc = cli.call_tool_ndjson(
                    "scene_headless_capture",
                    {"mode": "headless", "out_dir": str(sc_dir), "include_image": False},
                    req_id=8,
                )
                self.assertFalse(r_sc["isError"], r_sc)
                sc_payload = json.loads(r_sc["content"][0]["text"])
                self.assertTrue(sc_payload["ok"])
                self.assertEqual(sc_payload["boot_vram_bytes"], 249418)

                # 8. sim_run_probe -> <= 30 lines JSON
                r_sim = cli.call_tool_ndjson(
                    "sim_run_probe",
                    {"factions": "vanguard,synapse", "ticks": 120, "map": "skirmish_valley.vsmap.json", "seed": 1337},
                    req_id=9,
                )
                self.assertFalse(r_sim["isError"], r_sim)
                sim_text = r_sim["content"][0]["text"]
                self.assertLessEqual(len(sim_text.splitlines()), 30)
                self.assertTrue(json.loads(sim_text)["ok"])

    def test_security_negative_controls(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            # Create broken write-target symlink & symlink loop inside allowed dir
            broken_link = root / "broken_out.json"
            broken_link.symlink_to(root / "nonexistent_target.json")
            loop_a = root / "loop_a.json"
            loop_b = root / "loop_b.json"
            loop_a.symlink_to(loop_b)
            loop_b.symlink_to(loop_a)

            bad_tank = json.dumps(_articulated_tank_spec(asset_id="sec_t", hull_attach_z=4.0))
            with _McpSubprocess(env_overrides={"VOXELSTACK_MCP_ALLOWED_DIRS": f":/:{root}"}) as cli:
                cases: list[tuple[str, str, dict[str, Any]]] = [
                    ("repo_evil", "craft_audit_asset", {"source_path": "/repo_evil/x.vsvox"}),
                    ("dotdot", "craft_audit_asset", {"source_path": "../../etc/passwd"}),
                    ("backslash", "craft_audit_asset", {"source_path": "adapters\\godot\\x.vsvox"}),
                    ("broken_symlink_write", "craft_auto_repair", {"inline_spec_json": bad_tank, "out_path": str(broken_link)}),
                    ("symlink_loop", "craft_audit_asset", {"source_path": str(loop_a)}),
                    ("root_dir_ignored", "craft_audit_asset", {"source_path": "/etc/passwd"}),
                    ("docs_media_write", "craft_auto_repair", {"inline_spec_json": bad_tank, "out_path": str(REPO_ROOT / "docs" / "media" / "evil.json")}),
                    ("frozen_vsvox_write", "craft_auto_repair", {"inline_spec_json": bad_tank, "out_path": str(REPO_ROOT / "engine" / "vsvox.py")}),
                    ("frozen_skills_write", "craft_auto_repair", {"inline_spec_json": bad_tank, "out_path": str(REPO_ROOT / "skills" / "evil.json")}),
                    ("frozen_rts_write", "craft_auto_repair", {"inline_spec_json": bad_tank, "out_path": str(REPO_ROOT / "adapters" / "godot" / "rts_template" / "evil.json")}),
                    ("sim_map_passwd", "sim_run_probe", {"map": "/etc/passwd"}),
                    ("sim_ticks_99999", "sim_run_probe", {"ticks": 99999}),
                ]
                for idx, (label, tool, args) in enumerate(cases, start=1):
                    with self.subTest(control=label):
                        res = cli.call_tool_ndjson(tool, args, req_id=idx)
                        self.assertIs(res.get("isError"), True, f"{label} was NOT rejected: {res}")


class TestSceneCriticAndReleaseContractsV169(unittest.TestCase):
    """Headless scene critic E2E, dynamic >= 1.6.9 parity, protected counts & G35."""

    def test_headless_scene_critic_e2e_and_docs_media_reject(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = pathlib.Path(tmp) / "sc_headless"
            proc = subprocess.run(
                [sys.executable, str(SCENE_CRITIC_PY), "--mode", "headless", "--out", str(out_dir)],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                timeout=90,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            rep = json.loads(proc.stdout)
            self.assertTrue(rep["ok"], rep)
            self.assertEqual(rep["boot_vram_bytes"], 249418)
            self.assertEqual(rep["dc"], 1)
            self.assertEqual(rep["leaked_rids"], 0)
            self.assertEqual(rep["orphans_delta"], 0)
            self.assertGreater(rep["scale_ratios"]["tank_to_trooper_ratio"], 1.0)

        # Reject docs/media out_dir
        bad_proc = subprocess.run(
            [
                sys.executable,
                str(SCENE_CRITIC_PY),
                "--mode",
                "headless",
                "--out",
                str(REPO_ROOT / "docs" / "media" / "forbidden_sc"),
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        self.assertNotEqual(bad_proc.returncode, 0)
        bad_rep = json.loads(bad_proc.stdout)
        self.assertFalse(bad_rep["ok"])

    def test_protected_counts_and_g35_dual_registration(self) -> None:
        # 22 CLI subcommands
        cli_text = CLI_PY.read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)), 22)

        # 20 /api/v2/* routes
        routes = []
        for rp in sorted((REPO_ROOT / "server_routers").glob("*.py")):
            rt = rp.read_text(encoding="utf-8")
            routes.extend(re.findall(r'@(?:router|app)\.(?:get|post|put|delete|patch)\("([^"]*)"', rt))
        self.assertEqual(len(routes), 20)

        # 22 JS files
        js_files = (
            list(FRONTEND_DIR.glob("*.js"))
            + list((FRONTEND_DIR / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22)

        # 32 SHELL_URLS (v287)
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v287";', sw_text)
        shell_m = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_m)
        assert shell_m is not None
        self.assertEqual(len(re.findall(r'"([^"]+)"', shell_m.group(1))), 32)

        # >= 16 skill MDs & >= 21 doc-route topics (every SKILL.md <= 140 lines)
        self.assertGreaterEqual(len(list((REPO_ROOT / "skills").rglob("*.md"))), 16)
        self.assertGreaterEqual(len(doc_router.DOC_ROUTE_TOPICS), 21)

        # verify_g35_v169.gd dual-registered in BOTH _GATE_REGISTRY & _module_scripts
        self.assertTrue(VERIFY_G35_PATH.is_file(), f"Missing {VERIFY_G35_PATH}")
        vs_txt = VERIFY_VS_PATH.read_text(encoding="utf-8")
        self.assertIn("verify_g35_v169.gd", vs_txt)
        reg_m = re.search(r"const\s+_GATE_REGISTRY[^=]*=\s*\[([\s\S]*?)\n\]", vs_txt)
        self.assertIsNotNone(reg_m, "Could not locate _GATE_REGISTRY")
        assert reg_m is not None
        self.assertIn("_GatesG35", reg_m.group(1), "_GatesG35 missing from _GATE_REGISTRY")
        mod_m = re.search(r"_module_scripts\s*(?::[^=]+)?=\s*\[([\s\S]*?)\]", vs_txt)
        self.assertIsNotNone(mod_m, "Could not locate _module_scripts")
        assert mod_m is not None
        self.assertIn("_GatesG35", mod_m.group(1), "_GatesG35 missing from _module_scripts")

    def test_release_version_parity_ge_169(self) -> None:
        ver_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        self.assertEqual(ver_txt, pkg.get("version"))
        self.assertEqual(ver_txt, plugin.get("version"))
        self.assertEqual(ver_txt, mkt.get("metadata", {}).get("version"))
        self.assertEqual(ver_txt, mkt.get("plugins", [{}])[0].get("version"))
        parsed = tuple(int(x) for x in ver_txt.split("."))
        self.assertGreaterEqual(parsed, (1, 6, 9), f"Expected version >= 1.6.9, got {ver_txt}")


if __name__ == "__main__":
    unittest.main()
