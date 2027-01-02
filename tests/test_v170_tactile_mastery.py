"""v1.7.0 Classic Tactile Mastery test suite.

Covers:
1. C1 Symmetric 4-pass 2x HD baking (`export_vsvox_spritesheet`, `export_vsvox_to_path_a`,
   `subpixel_hd_2x_volume`, `measure_hd_edge_quality`, `audit_clip_loop_seam`, LRU-256
   `_RAY_ORIG_CACHE`, palette-lock compliance, zero cross-frame bleed, zero turret orbit wobble).
2. C1 Presenter HTML exports (`webgl2` & `canvas2d`), CLI flags & clean `vsvfx` rejection,
   FastAPI `/api/v2/export/*` routes, `install-sdk` bundling & `pixel_presenter_2d.gdshader` hygiene.
3. C2 `vst2d/1` `searchlights` & `lighting.vpl_light_steps` Python/REST parity, shader uniform
   budgets (`81`/`131`, `8` samplers, `is_refl_pass` window), and GDScript portability hygiene.
4. C4 `scripts/lockstep_forensics.py` (identical + all 7 subsystems + wraparound + no-overlap),
   `scripts/headless_scene_critic.py:evaluate_static_frame_liveness()`, real `10/10`
   `scripts/mutation_gate_audit.py --json`, Clean-Room MIT 8-file + manifest attribution,
   automated Anti-GPL / Anti-OpenTS scanner, dynamic `>= 1.7.0` release parity, protected
   ecosystem counts, `v286` cache hygiene, and dual-registered `verify_g36_v170.gd`.

Run:
    python3 -W error::ResourceWarning -m unittest -v tests/test_v170_tactile_mastery.py
"""

from __future__ import annotations

import asyncio
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest
from collections import OrderedDict
from typing import Any
from unittest import mock

import numpy as np
from PIL import Image

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import server  # noqa: E402
from engine import csg_voxel as csg  # noqa: E402
from engine import doc_router  # noqa: E402
from engine import exporter as exp  # noqa: E402
from engine import html_exporter as hexp  # noqa: E402
from engine import inverse_ref as iref  # noqa: E402
from engine import map_builder as engine_map  # noqa: E402
from engine import spritesheet_exporter as sexp  # noqa: E402
from engine import tileset_exporter as texp  # noqa: E402
from engine import vsvox  # noqa: E402
from scripts import headless_scene_critic as hsc  # noqa: E402
from scripts import lockstep_forensics as lf  # noqa: E402
from server_routers import spritesheet as ss_router  # noqa: E402

CLI_PY = REPO_ROOT / "cli.py"
ASSETS_DIR = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "assets"
TROOPER_VSVOX = ASSETS_DIR / "trooper.vsvox"
GRIZZLY_VSVOX = ASSETS_DIR / "grizzly_v2.vsvox"
SAMPLE_MAP_REL = "adapters/godot/rts_template/maps/skirmish_valley.vsmap.json"
SAMPLE_MAP_PATH = REPO_ROOT / SAMPLE_MAP_REL
CONFORMANCE_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "conformance_v170.json"
LOCKSTEP_PY = REPO_ROOT / "scripts" / "lockstep_forensics.py"
MUTATION_PY = REPO_ROOT / "scripts" / "mutation_gate_audit.py"
VERIFY_VS_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_vertical_slice.gd"
VERIFY_G36_PATH = REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "tests" / "verify_g36_v170.gd"
FRONTEND_DIR = REPO_ROOT / "frontend"

MIT_8_FILES: tuple[str, ...] = (
    "engine/exporter.py",
    "engine/spritesheet_exporter.py",
    "adapters/godot/pixel_presenter_2d.gdshader",
    "runtime/shaders/voxel_post.glsl",
    "runtime/voxel_gl_runtime.js",
    "adapters/godot/vertical_slice/RtsSyncForensics.gd",
    "scripts/lockstep_forensics.py",
    "scripts/mutation_gate_audit.py",
)

FORBIDDEN_LICENSE_AND_SYMBOL_PATTERNS: tuple[str, ...] = (
    r"GNU General Public License",
    r"SPDX-License-Identifier:\s*(?:A?L?GPL)",
    r"GPL-3",
    r"GPLv3",
    r"GPL-2",
    r"EA Section 7",
    r"OpenTS",
    r"tacos8me",
    r"LocomotionClass",
    r"TunnelLocomotionClass",
    r"JumpjetLocomotionClass",
    r"PiggybackLocomotionClass",
    r"SonicWaveClass",
    r"SpotlightClass",
    r"SyncLogger",
    r"VoxelNormalClass",
    r"VoxelLightTable",
)


def _run_cli(*args: str, timeout: float = 90.0) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(CLI_PY), *args],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _open_rgba_array(path: pathlib.Path) -> np.ndarray:
    with Image.open(path) as im:
        return np.asarray(im.convert("RGBA"), dtype=np.uint8)


def _box_csg_spec(scale: float) -> dict[str, Any]:
    s = float(scale)
    return {
        "schema": "vscsg/2",
        "asset_id": "oblique_box",
        "canonical_size": [int(12 * s), int(8 * s), int(8 * s)],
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
                        "min": [-5.0 * s, -3.0 * s, 0.0],
                        "max": [5.0 * s, 3.0 * s, 6.0 * s],
                        "color": "#5b7d9a",
                    }
                ],
            }
        ],
    }


def _scale2x_mask(mask: np.ndarray) -> np.ndarray:
    """Standard EPX / Scale2x upscaling on a boolean silhouette mask."""
    h, w = mask.shape
    p = np.pad(mask, 1, mode="constant", constant_values=False)
    a = p[:-2, 1:-1]  # up
    b = p[1:-1, 2:]   # right
    c = p[1:-1, :-2]  # left
    d = p[2:, 1:-1]   # down
    e = mask
    out = np.empty((h * 2, w * 2), dtype=bool)
    e1 = np.where((c == a) & (c != d) & (a != b), a, e)
    e2 = np.where((a == b) & (a != c) & (b != d), b, e)
    e3 = np.where((d == c) & (d != b) & (c != a), c, e)
    e4 = np.where((b == d) & (b != a) & (d != c), d, e)
    out[0::2, 0::2] = e1
    out[0::2, 1::2] = e2
    out[1::2, 0::2] = e3
    out[1::2, 1::2] = e4
    return out


def _mask_iou(a: np.ndarray, b: np.ndarray) -> float:
    inter = int((a & b).sum())
    union = int((a | b).sum())
    return float(inter) / float(max(1, union))


def _make_palette_locked_vsvox_bytes() -> bytes:
    """Build a compact synthetic `.vsvox` with `FLAG_HAS_PALETTE_LOCK`."""
    pal = [(64, 118, 168), (208, 172, 74), (180, 72, 64), (36, 48, 60)]
    occ = np.zeros((6, 8, 10), dtype=bool)
    alb = np.zeros((6, 8, 10, 3), dtype=np.uint8)
    nrm = np.zeros((6, 8, 10, 3), dtype=np.float32)
    tm = np.zeros((6, 8, 10), dtype=np.float32)
    em = np.zeros((6, 8, 10), dtype=np.float32)
    # Hull block
    occ[0:4, 1:7, 1:9] = True
    alb[0:4, 1:7, 1:9] = pal[0]
    occ[4:6, 2:6, 3:7] = True
    alb[4:6, 2:6, 3:7] = pal[1]
    alb[0:2, 1:7, 1:2] = pal[3]
    alb[2:4, 3:5, 8:9] = pal[2]
    nrm[..., 2] = 1.0
    em[2:4, 3:5, 8:9] = 1.0
    part = vsvox.VsvoxPartData(
        part_id="hull",
        parent_idx=-1,
        occ=occ,
        albedo_ao_rgb=alb,
        normals=nrm,
        team_mask=tm,
        emissive_mask=em,
        pivot_xyz=(5.0, 4.0, 0.0),
        attach_xyz=(0.0, 0.0, 0.0),
        caster_layer_default=0,
    )
    return vsvox.encode_vsvox(
        parts=[part],
        canonical_size=(10, 8, 6),
        canonical_dz=1.0,
        default_elev_deg=38.0,
        palette_colors=pal,
        precompute_df="off",
    )


async def _asgi_json(
    app: Any,
    method: str,
    url: str,
    payload: dict[str, Any] | None = None,
) -> tuple[int, dict[str, Any]]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else b""
    hdrs = [(b"content-type", b"application/json")] if payload is not None else []
    scope = {
        "type": "http",
        "asgi": {"version": "3.0"},
        "http_version": "1.1",
        "method": method,
        "scheme": "http",
        "path": url,
        "raw_path": url.encode("ascii"),
        "query_string": b"",
        "headers": hdrs,
        "client": ("127.0.0.1", 50000),
        "server": ("testserver", 80),
    }
    sent = False
    done = asyncio.Event()

    async def receive() -> dict[str, Any]:
        nonlocal sent
        if not sent:
            sent = True
            return {"type": "http.request", "body": body, "more_body": False}
        await done.wait()
        return {"type": "http.disconnect"}

    status_code = 500
    chunks: list[bytes] = []

    async def send(message: dict[str, Any]) -> None:
        nonlocal status_code
        mtype = message.get("type")
        if mtype == "http.response.start":
            status_code = int(message["status"])
        elif mtype == "http.response.body":
            chunks.append(message.get("body", b""))
            if not message.get("more_body", False):
                done.set()

    await app(scope, receive, send)
    done.set()
    return status_code, json.loads(b"".join(chunks).decode("utf-8"))


def _make_base_trace_entry(tick: int) -> dict[str, Any]:
    h0 = f"{tick + 1:016x}"
    unit_fields = {f: 0 for f in lf.UNIT_HASH_FIELDS}
    unit_fields.update({"uid": 1, "alive": 1, "hp_q10": 1000, "cargo_i64": "250"})
    proj_fields = {f: 0 for f in lf.PROJ_HASH_FIELDS}
    proj_fields.update({"pid": 10, "damage_q10": 40})
    return {
        "tick": tick,
        "total_hash": h0,
        "parts": {sub: h0 for sub in lf.SUBSYSTEMS},
        "details": {
            "units": {"1": {"hash": h0, "fields": unit_fields}},
            "projectiles": {"10": {"hash": h0, "fields": proj_fields}},
            "build_queues": {
                "1": {
                    "hash": h0,
                    "fields": {"uid": 1, "build_progress_ticks": 12, "build_queue": ["tank"]},
                }
            },
            "resources": {
                "num_factions": 2,
                "factions": {
                    "0": {
                        "hash": h0,
                        "fields": {
                            "credits_i64": "1500",
                            "harvest_income_total_i64": "500",
                            "power_gen_i64": "100",
                            "power_drain_i64": "40",
                            "low_power_u8": 0,
                            "tech_tier": 1,
                        },
                    }
                },
                "resource_nodes": {
                    "7": {"hash": h0, "fields": {"id": 7, "remaining_i64": "9000"}}
                },
            },
            "craters": {
                "vert_h_q10": {"16": 0},
                "brick_solid_mask_u16": {"16": 65535},
            },
            "flow_meta": {
                "_nav_ver": 3,
                "active_blast_count": 0,
                "touched_blast_nodes_size": 0,
                "dirty_sector_mask_u64": "0000000000000001",
                "_sector_rr_cursor": 2,
                "shadow_mask_u8": {"0": 0},
            },
            "rng": {
                "sim_tick": tick,
                "_next_uid": 5,
                "_next_proj_id": 11,
                "rng_state_u64": "1234567890abcdef",
            },
        },
    }


def _wrap_trace(entries: list[dict[str, Any]], *, capacity: int = 256, dropped: int = 0) -> dict[str, Any]:
    return {
        "schema": lf.SCHEMA_VERSION,
        "capacity": capacity,
        "total_recorded": len(entries) + dropped,
        "dropped_ticks": dropped,
        "oldest_tick": entries[0]["tick"] if entries else -1,
        "newest_tick": entries[-1]["tick"] if entries else -1,
        "entries": entries,
    }


class TestC1SubpixelHdBakeV170(unittest.TestCase):
    """C1 Symmetric 4-pass 2x HD bake, palette lock, memoization, LRU & Path A."""

    def test_c1_spritesheet_hd_2x_iou_beats_nearest_and_scale2x(self) -> None:
        comp_1x = csg.compile_csg_spec(_box_csg_spec(1.0), strict=True)
        comp_2x = csg.compile_csg_spec(_box_csg_spec(2.0), strict=True)
        raw = csg.compiled_csg_to_vsvox_bytes(comp_1x)
        gt_parts = comp_2x["parts"]

        with tempfile.TemporaryDirectory(prefix="v170_hd2x_") as tmp:
            tdir = pathlib.Path(tmp)
            vp = tdir / "oblique_box.vsvox"
            vp.write_bytes(raw)
            out_1x = tdir / "s1x"
            out_2x = tdir / "s2x"
            meta_1x = sexp.export_vsvox_spritesheet(
                vp, out_1x, dirs=24, shadow="none", outline=0, maps=(), hd_subpixel_2x=False, emit_aseprite_json=True
            )
            meta_2x = sexp.export_vsvox_spritesheet(
                vp, out_2x, dirs=24, shadow="none", outline=0, maps=(), hd_subpixel_2x=True, emit_aseprite_json=True
            )
            self.assertIs(meta_2x.get("hd_subpixel_2x"), True)
            self.assertEqual(meta_2x["cell_size"], [meta_1x["cell_size"][0] * 2, meta_1x["cell_size"][1] * 2])
            self.assertEqual(meta_2x["anchor_px"], [meta_1x["anchor_px"][0] * 2, meta_1x["anchor_px"][1] * 2])
            pad = int(meta_2x.get("cell_padding", 1))
            self.assertEqual(meta_2x["stride"], [meta_2x["cell_size"][0] + pad, meta_2x["cell_size"][1] + pad])

            ase_doc = json.loads((out_2x / meta_2x["aseprite_json"]).read_text(encoding="utf-8"))
            self.assertEqual(ase_doc["meta"]["scale"], "2")

            sheet_1x = _open_rgba_array(out_1x / meta_1x["sheet_file"])
            sheet_2x = _open_rgba_array(out_2x / meta_2x["sheet_file"])
            cw1, ch1 = int(meta_1x["cell_size"][0]), int(meta_1x["cell_size"][1])
            sy1 = int(meta_1x["stride"][1])
            cw2, ch2 = int(meta_2x["cell_size"][0]), int(meta_2x["cell_size"][1])
            sy2 = int(meta_2x["stride"][1])
            cx2, cy2 = float(meta_2x["anchor_px"][0]), float(meta_2x["anchor_px"][1])
            elev = float(meta_2x.get("elev_deg", 35.0))

            for d_idx, yaw_deg in ((1, 15.0), (2, 30.0), (3, 45.0)):
                crop_1x = sheet_1x[d_idx * sy1 : d_idx * sy1 + ch1, 0:cw1]
                crop_2x = sheet_2x[d_idx * sy2 : d_idx * sy2 + ch2, 0:cw2]
                m_1x = crop_1x[..., 3] > 0
                m_nearest = np.repeat(np.repeat(m_1x, 2, axis=0), 2, axis=1)
                m_scale2x = _scale2x_mask(m_1x)
                m_hd2x = crop_2x[..., 3] > 0

                dda_gt = iref.render_parts_orthographic_dda(
                    gt_parts,
                    canvas_hw=(ch2, cw2),
                    yaw_deg=yaw_deg,
                    elev_deg=elev,
                    canonical_dz=1.0,
                    cam_center_vs=(0.0, 0.0, 0.0),
                    screen_center_xy=(cx2, cy2),
                    shaded=False,
                )
                m_gt = np.asarray(dda_gt["alpha"], dtype=np.float32) > 0.5
                iou_hd = _mask_iou(m_hd2x, m_gt)
                iou_nn = _mask_iou(m_nearest, m_gt)
                iou_s2x = _mask_iou(m_scale2x, m_gt)
                self.assertGreaterEqual(iou_hd, 0.995, f"yaw={yaw_deg}: hd IoU {iou_hd:.6f} < 0.995")
                self.assertGreater(iou_hd, iou_nn, f"yaw={yaw_deg}: hd ({iou_hd}) must beat nearest ({iou_nn})")
                self.assertGreater(iou_hd, iou_s2x, f"yaw={yaw_deg}: hd ({iou_hd}) must beat scale2x ({iou_s2x})")

                q = exp.measure_hd_edge_quality(crop_2x)
                self.assertEqual(q["pinhole_count"], 0, f"yaw={yaw_deg}: pinhole detected")

    def test_c1_spritesheet_hd_2x_palette_lock_maps_and_oval_shadow(self) -> None:
        raw = _make_palette_locked_vsvox_bytes()
        dec = vsvox.decode_vsvox(raw)
        self.assertTrue(dec["has_palette_lock"])
        pal = dec["palette_rgb"]

        with tempfile.TemporaryDirectory(prefix="v170_pal_") as tmp:
            tdir = pathlib.Path(tmp)
            vp = tdir / "pal_locked.vsvox"
            vp.write_bytes(raw)
            out_dir = tdir / "out"
            meta = sexp.export_vsvox_spritesheet(
                vp,
                out_dir,
                dirs=8,
                shadow="oval",
                outline=1,
                maps=("normal", "emissive", "depth"),
                hd_subpixel_2x=True,
            )
            sheet = _open_rgba_array(out_dir / meta["sheet_file"])
            q = exp.measure_hd_edge_quality(sheet, ref_palette_rgb=pal)
            self.assertEqual(q["off_palette_pixels"], 0)
            self.assertEqual(q["pinhole_count"], 0)

            self.assertIn("normal", meta["maps"])
            self.assertIn("emissive", meta["maps"])
            self.assertIn("depth", meta["maps"])
            n_arr = _open_rgba_array(out_dir / meta["maps"]["normal"])
            e_arr = _open_rgba_array(out_dir / meta["maps"]["emissive"])
            d_arr = _open_rgba_array(out_dir / meta["maps"]["depth"])
            self.assertEqual(n_arr.shape[:2], sheet.shape[:2])
            self.assertEqual(e_arr.shape[:2], sheet.shape[:2])
            self.assertEqual(d_arr.shape[:2], sheet.shape[:2])

    def test_c1_trooper_memoization_loop_seam_and_lru_cache(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v170_trooper_") as tmp:
            out_dir = pathlib.Path(tmp) / "trooper_2x"
            meta = sexp.export_vsvox_spritesheet(
                TROOPER_VSVOX,
                out_dir,
                dirs=4,
                shadow="none",
                outline=0,
                maps=(),
                hd_subpixel_2x=True,
                emit_aseprite_json=False,
            )
            memo = meta.get("subpixel_memo_stats") or {}
            self.assertGreater(int(memo.get("hits", 0)), 0, f"Expected memo hits > 0 on trooper, got {memo}")

        # Loop seam audit at pixel_scale=2.0
        f0 = np.zeros((32, 32, 4), dtype=np.uint8)
        f0[10:22, 10:22] = (120, 140, 180, 255)
        f1 = np.zeros((32, 32, 4), dtype=np.uint8)
        f1[10:22, 11:23] = (120, 140, 180, 255)
        f2 = np.zeros((32, 32, 4), dtype=np.uint8)
        f2[10:22, 12:24] = (120, 140, 180, 255)
        f3 = f1.copy()
        seam = sexp.audit_clip_loop_seam([f0, f1, f2, f3], pixel_scale=2.0)
        self.assertTrue(seam["seam_ok"], f"Expected seam_ok=True, got {seam}")

        # _RAY_ORIG_CACHE LRU-256 & 64 MiB guard
        self.assertIsInstance(iref._RAY_ORIG_CACHE, OrderedDict)
        self.assertEqual(iref._RAY_ORIG_CACHE_MAX_ENTRIES, 256)
        self.assertEqual(iref._RAY_ORIG_CACHE_MAX_BYTES, 64 * 1024 * 1024)
        saved = OrderedDict(iref._RAY_ORIG_CACHE)
        try:
            iref._RAY_ORIG_CACHE.clear()
            for idx in range(260):
                iref._get_cached_ray_orig_w(2, 2, float(idx), 35.0, (0.0, 0.0, 0.0), 1.0, 1.0)
            self.assertLessEqual(len(iref._RAY_ORIG_CACHE), 256)
        finally:
            iref._RAY_ORIG_CACHE.clear()
            iref._RAY_ORIG_CACHE.update(saved)

    def test_c1_path_a_hd_2x_always_emits_2x_and_normal_parity(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v170_path_a_") as tmp:
            tdir = pathlib.Path(tmp)
            for label, s2x_arg in (("none", None), ("s15", [1.5])):
                out_dir = tdir / label
                meta = sexp.export_vsvox_to_path_a(
                    GRIZZLY_VSVOX,
                    out_dir,
                    scale2x_sizes=s2x_arg,
                    hd_subpixel_2x=True,
                )
                variants = meta.get("size_variants") or []
                v2_matches = [v for v in variants if v.get("tag") == "2x"]
                self.assertEqual(len(v2_matches), 1, f"Expected @2x variant for scale2x_sizes={s2x_arg}, got {variants}")
                v2_manifest_path = out_dir / v2_matches[0]["manifest"]
                v2_meta = json.loads(v2_manifest_path.read_text(encoding="utf-8"))
                self.assertIs(v2_meta.get("hd_subpixel_2x"), True)
                self.assertEqual(v2_meta.get("bake_mode"), "subpixel_4pass_2x")

                base_parts = {p["id"]: p for p in meta["parts"]}
                v2_dir = v2_manifest_path.parent
                for p2 in v2_meta["parts"]:
                    pid = p2["id"]
                    p1 = base_parts[pid]
                    self.assertAlmostEqual(float(p2["pivot_xy"][0]), float(p1["pivot_xy"][0]) * 2.0, places=4)
                    self.assertAlmostEqual(float(p2["pivot_xy"][1]), float(p1["pivot_xy"][1]) * 2.0, places=4)
                    self.assertAlmostEqual(
                        float(p2["attach_z_phys"]),
                        float(p1["attach_z_phys"]),
                        places=4,
                    )
                    col1 = _open_rgba_array(out_dir / p1["files"]["color"])
                    col2 = _open_rgba_array(v2_dir / p2["files"]["color"])
                    nrm2 = _open_rgba_array(v2_dir / p2["files"]["normal"])
                    self.assertEqual(nrm2.shape[:2], col2.shape[:2])
                    # Verify 0 off-palette pixels in @2x color atlas vs base 1x palette
                    m1 = col1[..., 3] > 0
                    pal_rgb = np.unique(col1[m1][:, :3], axis=0)
                    q = exp.measure_hd_edge_quality(col2, ref_palette_rgb=pal_rgb, ignore_rgb=())
                    self.assertEqual(q["off_palette_pixels"], 0, f"{label}/{pid} off-palette leak")

    def test_c1_path_a_no_cross_frame_bleed_and_zero_turret_orbit_wobble(self) -> None:
        # Frame 0 occupied, Frame 1 strictly empty -> zero cross-frame bleed across slices_per_frame=2
        c_vol = np.zeros((4, 8, 8, 4), dtype=np.uint8)
        n_vol = np.zeros((4, 8, 8, 4), dtype=np.uint8)
        e_vol = np.zeros((4, 8, 8, 4), dtype=np.uint8)
        c_vol[0:2, 2:6, 2:6] = (90, 140, 200, 255)
        n_vol[0:2, 2:6, 2:6] = (128, 128, 255, 255)
        e_vol[1, 3:5, 3:5] = (255, 120, 40, 255)

        c2, n2, [e2], stats = exp.subpixel_hd_2x_volume(c_vol, n_vol, [e_vol], slices_per_frame=2)
        self.assertEqual(c2.shape, (4, 16, 16, 4))
        self.assertEqual(n2.shape, (4, 16, 16, 4))
        self.assertEqual(e2.shape, (4, 16, 16, 4))
        self.assertEqual(int(c2[2:4, ..., 3].sum()), 0, "Frame 1 leaked voxels from Frame 0")
        self.assertEqual(int(e2[2:4, ..., 3].sum()), 0, "Frame 1 leaked emissive from Frame 0")
        self.assertGreater(stats["cache_hits"], 0, "Duplicate empty slices should hit memo cache")

        # Symmetric quarter-pixel slice offsets: 0 deg vs 180 deg centroid wobble == 0.000
        offs = np.asarray(exp.SUBPIXEL_4PASS_SLICE_OFFSETS, dtype=np.float64)
        self.assertEqual(offs.shape, (4, 2))
        c0 = offs.mean(axis=0)
        c180 = (-offs).mean(axis=0)
        self.assertAlmostEqual(float(np.linalg.norm(c0 - c180)), 0.0, places=6)


class TestC1PresenterCliRestAndBundlerV170(unittest.TestCase):
    """C1 single-HTML presenter modes, CLI flags, FastAPI routes, install-sdk & shader hygiene."""

    def test_c1_single_html_presenter_webgl2_and_canvas2d(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v170_html_") as tmp:
            tdir = pathlib.Path(tmp)
            compact_vsvox = tdir / "compact.vsvox"
            compact_vsvox.write_bytes(_make_palette_locked_vsvox_bytes())

            out_gl = tdir / "viewer_gl.html"
            info_gl = hexp.export_vsvox_single_html(
                compact_vsvox, out_gl, mode="webgl2", presenter="sharp_bilinear"
            )
            self.assertEqual(info_gl["mode"], "webgl2")
            self.assertIn("sharp_bilinear", out_gl.read_text(encoding="utf-8"))

            for pmode in ("nearest", "sharp_bilinear", "integer", "crt_subtle"):
                out_c2d = tdir / f"viewer_c2d_{pmode}.html"
                info_c2d = hexp.export_vsvox_single_html(
                    compact_vsvox, out_c2d, mode="canvas2d", turntable_steps=8, presenter=pmode
                )
                txt = out_c2d.read_text(encoding="utf-8")
                low = txt.lower()
                self.assertNotIn("webgl", low)
                self.assertNotIn("webgl2", low)
                self.assertNotIn("voxelglrenderer", low)
                self.assertLess(int(info_c2d["bytes"]), 45 * 1024, f"Canvas2D HTML too large: {info_c2d['bytes']}")

            with self.assertRaises(ValueError):
                hexp.export_vsvox_single_html(
                    compact_vsvox, tdir / "bad.html", mode="webgl2", presenter="invalid_mode"
                )

    def test_c1_cli_presenter_and_vsvfx_hd_subpixel_reject(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v170_cli_") as tmp:
            tdir = pathlib.Path(tmp)
            vp = tdir / "compact.vsvox"
            vp.write_bytes(_make_palette_locked_vsvox_bytes())
            out_html = tdir / "cli_out.html"
            p_ok = _run_cli("export-single-html", str(vp), "--out", str(out_html), "--presenter", "crt_subtle")
            self.assertEqual(p_ok.returncode, 0, p_ok.stderr)
            self.assertTrue(out_html.is_file())

            fx_path = tdir / "fx.json"
            fx_path.write_text(json.dumps({"schema": "vsvfx/1", "id": "fx1", "role": "explosion", "nodes": []}), encoding="utf-8")
            p_bad = _run_cli("export-spritesheet", str(fx_path), "--out", str(tdir / "fx_out"), "--hd-subpixel-2x")
            self.assertEqual(p_bad.returncode, 1)
            self.assertNotIn("Traceback", p_bad.stderr)

    def test_c1_rest_export_presenter_and_hd_subpixel_2x(self) -> None:
        rel_vsvox = "adapters/godot/vertical_slice/assets/trooper.vsvox"
        with tempfile.TemporaryDirectory(prefix="v170_api_exp_") as tmp:
            tmp_exp = pathlib.Path(tmp)
            with mock.patch.object(ss_router, "EXPORTS_DIR", tmp_exp):
                st_bad, _ = asyncio.run(
                    _asgi_json(
                        server.app,
                        "POST",
                        "/api/v2/export/single-html",
                        {"vsvox_path": rel_vsvox, "mode": "webgl2", "presenter": "not_a_mode"},
                    )
                )
                self.assertEqual(st_bad, 400)

                st_ok, body_ok = asyncio.run(
                    _asgi_json(
                        server.app,
                        "POST",
                        "/api/v2/export/single-html",
                        {"vsvox_path": rel_vsvox, "mode": "webgl2", "presenter": "sharp_bilinear"},
                    )
                )
                self.assertEqual(st_ok, 200, body_ok)
                self.assertTrue(body_ok["ok"])

                st_ss, body_ss = asyncio.run(
                    _asgi_json(
                        server.app,
                        "POST",
                        "/api/v2/export/spritesheet",
                        {"vsvox_path": rel_vsvox, "dirs": 4, "hd_subpixel_2x": True},
                    )
                )
                self.assertEqual(st_ss, 200, body_ss)
                self.assertIs(body_ss["metadata"].get("hd_subpixel_2x"), True)

                st_pa, body_pa = asyncio.run(
                    _asgi_json(
                        server.app,
                        "POST",
                        "/api/v2/export/path-a",
                        {
                            "vsvox_path": "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox",
                            "hd_subpixel_2x": True,
                        },
                    )
                )
                self.assertEqual(st_pa, 200, body_pa)
                self.assertTrue(body_pa["ok"])

    def test_c1_install_sdk_and_pixel_presenter_shader_hygiene(self) -> None:
        with tempfile.TemporaryDirectory(prefix="v170_sdk_") as tmp:
            sdk_out = pathlib.Path(tmp) / "addons" / "voxel_path_b"
            proc = _run_cli("install-sdk", "--out", str(sdk_out), "--clean", "--with-template", "--with-2d-template")
            self.assertEqual(proc.returncode, 0, proc.stderr)
            sdk_2d = pathlib.Path(tmp) / "addons" / "sprite_stack_2d"
            self.assertTrue((sdk_2d / "pixel_presenter_2d.gdshader").is_file())
            self.assertFalse((sdk_out / "pixel_presenter_2d.gdshader").exists())

        sh_txt = (REPO_ROOT / "adapters" / "godot" / "pixel_presenter_2d.gdshader").read_text(encoding="utf-8")
        self.assertNotIn("res://", sh_txt)
        self.assertIsNone(re.search(r"\b(?:fwidth|dFdx|dFdy)\b|\bround\s*\(", sh_txt))


class TestC2Vst2dParityAndShaderBudgetsV170(unittest.TestCase):
    """C2 vst2d/1 searchlight/VPL parity, shader uniform budgets & GDScript portability."""

    def test_c2_vst2d_searchlights_and_vpl_validator_roundtrip(self) -> None:
        sample_lights = [
            {
                "id": "sl_sweep",
                "origin_vox": [10.0, 20.0, 18.0],
                "target_xy": [40.0, 20.0],
                "cone_rad": 0.35,
                "range_vox": 120.0,
                "color": [1.0, 0.95, 0.8],
                "intensity": 1.6,
                "behavior_mode": 1,
                "sweep_amp_rad": 0.4,
                "sweep_speed": 1.1,
                "orbit_radius_vox": 0.0,
                "phase": 0.25,
            }
        ]
        validated = texp.validate_vst2d_searchlights(sample_lights)
        self.assertEqual(len(validated), 1)
        self.assertEqual(validated[0]["id"], "sl_sweep")
        self.assertEqual(texp.validate_vst2d_searchlights([]), [])

        with self.assertRaises(ValueError):
            texp.validate_vst2d_searchlights([dict(sample_lights[0], id=f"s{i}") for i in range(5)])
        with self.assertRaises(ValueError):
            texp.validate_vst2d_searchlights([dict(sample_lights[0], bad_key=1)])
        with self.assertRaises(ValueError):
            texp.validate_vst2d_searchlights([dict(sample_lights[0], cone_rad=float("nan"))])

        raw_map = engine_map.load_rts_map(SAMPLE_MAP_PATH)
        cell_q10 = int(raw_map.get("cell_size_q10", 1024))
        st_full = texp._build_validated_vst2d_state(
            raw_map,
            "skirmish_valley.vsmap.json",
            {"searchlights": sample_lights, "lighting": {"vpl_light_steps": 8}},
            cell_q10=cell_q10,
        )
        self.assertEqual(len(st_full["searchlights"]), 1)
        self.assertEqual(st_full["lighting"]["vpl_light_steps"], 8)

        st_empty = texp._build_validated_vst2d_state(
            raw_map,
            "skirmish_valley.vsmap.json",
            {"searchlights": [], "lighting": {"vpl_light_steps": 0}},
            cell_q10=cell_q10,
        )
        self.assertNotIn("searchlights", st_empty)
        self.assertNotIn("vpl_light_steps", st_empty["lighting"])

    def test_c2_rest_export_canvas2d_searchlights_and_vpl(self) -> None:
        exports_dir = REPO_ROOT / "exports"
        pre = {p.name for p in exports_dir.iterdir()} if exports_dir.is_dir() else set()
        try:
            sl = [
                {
                    "id": "tower_sl",
                    "origin_vox": [0.0, 0.0, 20.0],
                    "target_xy": [32.0, 12.0],
                    "cone_rad": 0.4,
                    "range_vox": 100.0,
                    "color": [1.0, 0.9, 0.7],
                    "intensity": 1.4,
                    "behavior_mode": 0,
                }
            ]
            st_ok, res_ok = asyncio.run(
                _asgi_json(
                    server.app,
                    "POST",
                    "/api/v2/maps/export-canvas2d",
                    {"map_path": SAMPLE_MAP_REL, "state": {"searchlights": sl, "lighting": {"vpl_light_steps": 8}}},
                )
            )
            self.assertEqual(st_ok, 200, res_ok)
            self.assertEqual(len(res_ok["state_json"]["searchlights"]), 1)
            self.assertEqual(res_ok["state_json"]["lighting"]["vpl_light_steps"], 8)

            st_om, res_om = asyncio.run(
                _asgi_json(
                    server.app,
                    "POST",
                    "/api/v2/maps/export-canvas2d",
                    {"map_path": SAMPLE_MAP_REL, "state": {"searchlights": [], "lighting": {"vpl_light_steps": 0}}},
                )
            )
            self.assertEqual(st_om, 200, res_om)
            self.assertNotIn("searchlights", res_om["state_json"])
            self.assertNotIn("vpl_light_steps", res_om["state_json"]["lighting"])

            for bad_state in (
                {"searchlights": [dict(sl[0], cone_rad=9.0)]},
                {"lighting": {"vpl_light_steps": 33}},
                {"lighting": {"vpl_light_steps": -1}},
                {"lighting": {"vpl_light_steps": True}},
            ):
                st_bad, _ = asyncio.run(
                    _asgi_json(
                        server.app,
                        "POST",
                        "/api/v2/maps/export-canvas2d",
                        {"map_path": SAMPLE_MAP_REL, "state": bad_state},
                    )
                )
                self.assertEqual(st_bad, 400, f"Expected 400 for {bad_state}")
        finally:
            if exports_dir.is_dir():
                for p in exports_dir.iterdir():
                    if p.name not in pre:
                        if p.is_dir():
                            import shutil

                            shutil.rmtree(p, ignore_errors=True)
                        else:
                            p.unlink(missing_ok=True)

    def test_c2_shader_uniform_budgets_and_refl_window(self) -> None:
        for rel, exp_total, exp_samplers in (
            ("adapters/godot/voxel_terrain_canvas2d.gdshader", 81, 8),
            ("adapters/godot/sprite_stack_fast.gdshader", 131, 8),
        ):
            txt = (REPO_ROOT / rel).read_text(encoding="utf-8")
            txt_nc = re.sub(r"//.*", "", txt)
            txt_nc = re.sub(r"/\*.*?\*/", "", txt_nc, flags=re.DOTALL)
            unifs = re.findall(r"\buniform\s+([A-Za-z0-9_]+)\s+([A-Za-z0-9_]+)", txt_nc)
            samplers = [u for u in unifs if "sampler" in u[0]]
            self.assertEqual(len(unifs), exp_total, f"{rel} uniform count mismatch")
            self.assertEqual(len(samplers), exp_samplers, f"{rel} sampler count mismatch")

        fast_txt = (REPO_ROOT / "adapters" / "godot" / "sprite_stack_fast.gdshader").read_text(encoding="utf-8")
        idx_refl = fast_txt.find("if (is_refl_pass)")
        self.assertGreaterEqual(idx_refl, 0)
        idx_zout = fast_txt.find("z_out +=", idx_refl)
        self.assertGreater(idx_zout, idx_refl)
        self.assertLess(idx_zout - idx_refl, 5000)

    def test_c2_gdscript_portability_no_res_or_self_refs(self) -> None:
        for rel, self_tok in (
            ("adapters/godot/SpriteStackVfx2D.gd", "SpriteStackVfx2D."),
            ("adapters/godot/SpriteStackMotion2D.gd", "SpriteStackMotion2D."),
        ):
            txt = (REPO_ROOT / rel).read_text(encoding="utf-8")
            self.assertNotIn("res://", txt, f"{rel} contains res://")
            self.assertNotIn(self_tok, txt, f"{rel} contains forbidden self-ref {self_tok}")


class TestC4ForensicsConformanceMutationAndReleaseV170(unittest.TestCase):
    """C4 forensics, static-frame liveness, real 10/10 mutation audit, MIT/GPL, v286 & v1.7.0."""

    def test_c4_lockstep_forensics_identical_and_all_7_subsystems(self) -> None:
        base_a = _wrap_trace([_make_base_trace_entry(0), _make_base_trace_entry(1)])
        base_b = json.loads(json.dumps(base_a))

        res_eq = lf.diff_traces(base_a, base_b)
        self.assertFalse(res_eq["diverged"])
        self.assertEqual(res_eq["status"], "identical")

        cases = (
            ("units", "unit", "1", lambda d: d["units"]["1"]["fields"].__setitem__("hp_q10", 999), "hp_q10"),
            ("projectiles", "projectile", "10", lambda d: d["projectiles"]["10"]["fields"].__setitem__("damage_q10", 41), "damage_q10"),
            ("build_queues", "unit", "1", lambda d: d["build_queues"]["1"]["fields"].__setitem__("build_progress_ticks", 13), "build_progress_ticks"),
            ("resources", "faction", "0", lambda d: d["resources"]["factions"]["0"]["fields"].__setitem__("credits_i64", "1501"), "credits_i64"),
            ("craters", "terrain_cell", "16", lambda d: d["craters"]["vert_h_q10"].__setitem__("16", 1), "vert_h_q10"),
            ("flow_meta", "global", "flow_meta", lambda d: d["flow_meta"].__setitem__("dirty_sector_mask_u64", "0000000000000003"), "dirty_sector_mask_u64"),
            ("rng", "global", "rng", lambda d: d["rng"].__setitem__("rng_state_u64", "1234567890abcdee"), "rng_state_u64"),
        )

        with tempfile.TemporaryDirectory(prefix="v170_lf_") as tmp:
            tdir = pathlib.Path(tmp)
            pa = tdir / "a.json"
            pb = tdir / "b.json"
            pa.write_text(json.dumps(base_a), encoding="utf-8")
            pb.write_text(json.dumps(base_b), encoding="utf-8")
            p_eq = subprocess.run([sys.executable, str(LOCKSTEP_PY), str(pa), str(pb), "--json"], capture_output=True, text=True, check=False)
            self.assertEqual(p_eq.returncode, 0, p_eq.stderr)
            self.assertFalse(json.loads(p_eq.stdout)["diverged"])

            for sub, exp_kind, exp_id, mutate_fn, exp_field in cases:
                tb = json.loads(json.dumps(base_a))
                e1 = tb["entries"][1]
                flipped = f"{int(e1['total_hash'], 16) ^ 1:016x}"
                e1["total_hash"] = flipped
                e1["parts"][sub] = flipped
                if sub in ("units", "projectiles", "build_queues"):
                    e1["details"][sub][exp_id]["hash"] = flipped
                elif sub == "resources":
                    e1["details"]["resources"]["factions"][exp_id]["hash"] = flipped
                mutate_fn(e1["details"])
                pb.write_text(json.dumps(tb), encoding="utf-8")

                proc = subprocess.run([sys.executable, str(LOCKSTEP_PY), str(pa), str(pb), "--json"], capture_output=True, text=True, check=False)
                self.assertEqual(proc.returncode, 2, f"{sub}: expected rc=2, got {proc.returncode}")
                out = json.loads(proc.stdout)
                self.assertTrue(out["diverged"])
                self.assertEqual(out["first_divergent_tick"], 1)
                self.assertEqual(out["first_subsystem"], sub)
                self.assertEqual(out["entity_kind"], exp_kind)
                self.assertEqual(out["entity_id"], exp_id)
                self.assertTrue(any(d["field"] == exp_field for d in out["field_diffs"]), f"{sub}: missing {exp_field} in {out}")

    def test_c4_lockstep_forensics_wraparound_and_no_overlap(self) -> None:
        # 600-tick ring wraparound: capacity=256, dropped=344, ticks 345..600
        ea = [_make_base_trace_entry(t) for t in range(345, 601)]
        eb = json.loads(json.dumps(ea))
        eb[0]["total_hash"] = f"{int(eb[0]['total_hash'], 16) ^ 1:016x}"
        eb[0]["parts"]["rng"] = eb[0]["total_hash"]
        res_wrap = lf.diff_traces(_wrap_trace(ea, capacity=256, dropped=344), _wrap_trace(eb, capacity=256, dropped=344))
        self.assertTrue(res_wrap["diverged"])
        self.assertTrue(res_wrap["truncated_before_divergence"])
        self.assertEqual(res_wrap["status"], "diverged_before_window")

        # Disjoint non-overlapping tick ranges fail closed
        ta = _wrap_trace([_make_base_trace_entry(1), _make_base_trace_entry(2)])
        tb = _wrap_trace([_make_base_trace_entry(10), _make_base_trace_entry(11)])
        res_no = lf.diff_traces(ta, tb)
        self.assertTrue(res_no["diverged"])
        self.assertEqual(res_no["reason"], "no_overlapping_ticks")

    def test_c4_static_frame_liveness_validator(self) -> None:
        conf = json.loads(CONFORMANCE_PATH.read_text(encoding="utf-8"))
        min_luma = conf["static_frame_liveness"]["min_luma_delta_u8"]
        min_ratio = conf["static_frame_liveness"]["min_changed_pixel_ratio"]
        self.assertEqual(min_luma, 4)

        frame_a = np.full((64, 64, 3), 80, dtype=np.uint8)
        frame_same = frame_a.copy()
        frame_sub = frame_a.copy()
        frame_sub[10:20, 10:20] = 82  # delta 2 < 4
        frame_live = frame_a.copy()
        frame_live[10:20, 10:20] = 120  # delta 40 >= 4, 100/4096 = 2.4% >= 0.2%

        r_live = hsc.evaluate_static_frame_liveness(
            frame_a, frame_live, min_changed_pixel_ratio=min_ratio, min_luma_delta_u8=min_luma
        )
        self.assertTrue(r_live["ok"], r_live)

        r_same = hsc.evaluate_static_frame_liveness(
            frame_a, frame_same, min_changed_pixel_ratio=min_ratio, min_luma_delta_u8=min_luma
        )
        self.assertFalse(r_same["ok"])
        self.assertEqual(r_same["diagnostic_code"], "ERR_STATIC_FRAME_LIVENESS")

        r_sub = hsc.evaluate_static_frame_liveness(
            frame_a, frame_sub, min_changed_pixel_ratio=min_ratio, min_luma_delta_u8=min_luma
        )
        self.assertFalse(r_sub["ok"])
        self.assertEqual(r_sub["diagnostic_code"], "ERR_STATIC_FRAME_LIVENESS")

    def test_c4_mutation_gate_audit_real_10_of_10(self) -> None:
        conf = json.loads(CONFORMANCE_PATH.read_text(encoding="utf-8"))
        expected_map = {m["id"]: m["expected_code"] for m in conf["mutations"]}
        self.assertEqual(len(expected_map), 10)

        proc = subprocess.run(
            [sys.executable, str(MUTATION_PY), "--json"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr or proc.stdout)
        rep = json.loads(proc.stdout)
        self.assertTrue(rep["ok"], rep)
        self.assertEqual(rep["kill_rate"], 1.0)
        results = rep["mutations"]
        self.assertEqual(len(results), 10)
        for item in results:
            mid = item["id"]
            self.assertIn(mid, expected_map)
            self.assertTrue(item["positive_ok"], f"{mid} positive control failed: {item}")
            self.assertTrue(item["mutant_killed"], f"{mid} mutant survived: {item}")
            self.assertEqual(item["mutant_code"], expected_map[mid], f"{mid} wrong diagnostic code")

    def test_c4_clean_room_mit_attribution_all_8_files_and_manifest(self) -> None:
        for rel in MIT_8_FILES:
            txt = (REPO_ROOT / rel).read_text(encoding="utf-8")
            self.assertIn("sp00nznet/tiberiansun-recomp", txt, f"{rel} missing sp00nznet/tiberiansun-recomp attribution")
            self.assertIn("MIT", txt, f"{rel} missing MIT attribution")
        conf = json.loads(CONFORMANCE_PATH.read_text(encoding="utf-8"))
        self.assertEqual(conf.get("license"), "MIT")
        forensics_gd = (REPO_ROOT / "adapters" / "godot" / "vertical_slice" / "RtsSyncForensics.gd").read_text(encoding="utf-8")
        self.assertNotIn("res://", forensics_gd)

    def test_c4_anti_gpl_anti_opents_scanner(self) -> None:
        ls_out = subprocess.check_output(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard"],
            cwd=str(REPO_ROOT),
            text=True,
        )
        exts = {".py", ".gd", ".gdshader", ".glsl", ".js", ".mjs", ".json"}
        rx = re.compile("|".join(f"(?:{p})" for p in FORBIDDEN_LICENSE_AND_SYMBOL_PATTERNS))
        hits: list[tuple[str, str]] = []
        for rel in ls_out.splitlines():
            if rel == "tests/test_v170_tactile_mastery.py":
                continue
            p = REPO_ROOT / rel
            if p.suffix not in exts or not p.is_file():
                continue
            m = rx.search(p.read_text(encoding="utf-8", errors="ignore"))
            if m:
                hits.append((rel, m.group(0)))
        self.assertEqual(hits, [], f"Forbidden GPL/OpenTS/C++ symbol hits: {hits}")

    def test_c4_release_version_parity_ge_170(self) -> None:
        ver_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        docs_html = (REPO_ROOT / "docs" / "index.html").read_text(encoding="utf-8")

        self.assertEqual(ver_txt, pkg.get("version"))
        self.assertEqual(ver_txt, plugin.get("version"))
        self.assertEqual(ver_txt, mkt.get("metadata", {}).get("version"))
        self.assertEqual(ver_txt, mkt.get("plugins", [{}])[0].get("version"))
        self.assertIn(f"v{ver_txt}", docs_html)
        parsed = tuple(int(x) for x in ver_txt.split("."))
        self.assertGreaterEqual(parsed, (1, 7, 0), f"Expected version >= 1.7.0, got {ver_txt}")

    def test_c4_protected_counts_v286_and_g36_dual_registration(self) -> None:
        # 22 CLI subcommands
        cli_text = CLI_PY.read_text(encoding="utf-8")
        self.assertEqual(len(re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)), 22)

        # 20 /api/v2/* routes
        routes: list[str] = []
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

        # >= 16 skill MDs (each SKILL.md <= 140 lines)
        skill_mds = list((REPO_ROOT / "skills").rglob("*.md"))
        self.assertGreaterEqual(len(skill_mds), 16)
        for smd in (REPO_ROOT / "skills").glob("*/SKILL.md"):
            lines = smd.read_text(encoding="utf-8").splitlines()
            self.assertLessEqual(len(lines), 140, f"{smd} exceeded 140 lines: {len(lines)}")

        # >= 21 doc_router topics
        self.assertGreaterEqual(len(doc_router.DOC_ROUTE_TOPICS), 21)

        # 32 SHELL_URLS + voxelstack-shell-v286 + ZERO "v284" / "?v=284" in frontend/ (NEVER bare "284")
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v286";', sw_text)
        shell_m = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_m)
        assert shell_m is not None
        self.assertEqual(len(re.findall(r'"([^"]+)"', shell_m.group(1))), 32)
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if not fp.is_file() or fp.suffix not in {".html", ".js", ".mjs", ".css", ".json"}:
                continue
            ftxt = fp.read_text(encoding="utf-8", errors="ignore")
            self.assertNotIn("v284", ftxt, f"Stale v284 in {fp}")
            self.assertNotIn("?v=284", ftxt, f"Stale ?v=284 in {fp}")

        # Frozen LLM_CONTRACT.md == 143 lines & requirements.txt == 6 packages
        llm_lines = (REPO_ROOT / "adapters" / "godot" / "voxel_path_b" / "LLM_CONTRACT.md").read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(llm_lines), 143)
        req_pkgs = [
            ln.strip()
            for ln in (REPO_ROOT / "requirements.txt").read_text(encoding="utf-8").splitlines()
            if ln.strip() and not ln.strip().startswith("#")
        ]
        self.assertEqual(len(req_pkgs), 6)

        # Dual-registered verify_g36_v170.gd in verify_vertical_slice.gd (G1-G36)
        self.assertTrue(VERIFY_G36_PATH.is_file(), f"Missing {VERIFY_G36_PATH}")
        vs_txt = VERIFY_VS_PATH.read_text(encoding="utf-8")
        self.assertIn("verify_g36_v170.gd", vs_txt)
        self.assertIn("G1-G36", vs_txt)
        reg_m = re.search(r"const\s+_GATE_REGISTRY[^=]*=\s*\[([\s\S]*?)\n\]", vs_txt)
        self.assertIsNotNone(reg_m, "Could not locate _GATE_REGISTRY")
        assert reg_m is not None
        self.assertIn("_GatesG36", reg_m.group(1), "_GatesG36 missing from _GATE_REGISTRY")
        mod_m = re.search(r"_module_scripts\s*(?::[^=]+)?=\s*\[([\s\S]*?)\]", vs_txt)
        self.assertIsNotNone(mod_m, "Could not locate _module_scripts")
        assert mod_m is not None
        self.assertIn("_GatesG36", mod_m.group(1), "_GatesG36 missing from _module_scripts")


if __name__ == "__main__":
    unittest.main()
