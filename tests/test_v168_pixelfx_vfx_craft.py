"""v1.6.8 PixelFX VFX Craft Engine (`vsvfx/1`), Visual QA, Pure-Pillow GIF,
Transparent Straight-Alpha SpriteSheet Export & Ecosystem Contract Tests.

Covers:
1. `engine.vfx_tree` ramps, presets & 3-language math primitives:
   - Exact `25` `VFX_RAMPS` and `121/121` integer half-up `fit_ramp(ramp, n)` pairs
     (including `L=6,n=3->[0,3,5]`, `L=6,n=5->[0,1,3,4,5]`, `L=4,n=7->[0,1,1,2,2,3,3]`,
     and `n<=1`/`L<=1` edge cases).
   - Exact `6` core `BUILTIN_VFX_PRESETS` + `18` `VFX_EXTENDED_PRESETS` (`9` loops +
     `9` one-shots) = `24` `ALL_VFX_PRESETS`; every preset compiles `ok=True`,
     `degraded=False`, `palette_locked=True`, zero Oklab stop collapse
     (`len(set(ramp)) == len(ramp)`).
   - `BAYER4` & `bayer4_keep` (incl. negative coordinates), `eval_vfx_ease` (all 6 curves,
     endpoints `0.0`/`1.0`/`NaN`, `inBack(0.42) < -0.09`, semantic radial-vs-color
     separation), `vfx_cycle` edge cases (`-0.25`, `-1e-17`, `nextafter(1.0, 0.0)`,
     `0.0`, `NaN`, `p<=0`), `vfx_loop_noise` periodicity (`|f(0)-f(1)| < 1e-12`) +
     cross-language golden vectors, canonical `transform_local_xy`/`transform_local_angle`.
2. Compiler rules:
   - `extends` + valid `ramp_preset` clears inherited `palette_id` (`palette_locked=False`).
   - `extends` + invalid `ramp_preset` keeps inherited `palette_id` and sets `degraded=True`.
   - Explicit `palette_id` snaps `ramp_preset` via Oklab.
   - `loop: true` hard-rejects (`loop_period_s <= 0`, `0`-duration omitted, `loop + non-null act`),
     while explicit `"act": null` clears an inherited `act`.
   - `act` validation, ascending `t_s` sorting, `kick_s=0.16` default, clamping,
     `visual_duration_s` & `duration_s = max(visual_duration_s, max_hit_t)`.
3. Rendering craft:
   - Pre-dither `Bayer 4x4` outline (`0` interior `#0b0f14` plugs on one-shot and looping
     `sz=8, outline_px=1, alpha=0.50`).
   - Behind-ink glow (`(11, 15, 20)` exact at `glow_k=0.7`).
   - Unpremultiplied straight-alpha RGBA glow (`(80,40,0) -> (255,128,0,80)` and
     HDR `(320,160,0) -> (255,160,0,255)`).
4. `audit_vfx_visual_qa` at `cell_px=64`:
   - ALL `24/24` presets pass `ok == True`.
   - 5 negative controls: oversized `ring(radius_px=40)` -> `clip_ok == False`;
     empty spec -> `climax_nonempty_ok == False`; `0 ms` & `5 ms` hard-cut one-shots ->
     `end_empty_ok == False`; synthetic broken non-periodic seam -> `loop_seam_ok == False`.
5. Pure-Pillow `render_vfx_gif` (`FASTOCTREE` + `Dither.NONE`, `0` broken `4x4` blocks,
   `0 ResourceWarning`) & `export_vfx_spritesheet` (transparent corners `alpha == 0`,
   `_sheet.json` compatible with `SpriteStack2D.load_spritesheet_as_spriteframes()`,
   `_aseprite.json` with `meta.act`, path-traversal `asset_id` sanitization).
6. CLI E2E subprocess tests:
   - `cli.py author-check <fire_torch.json> --vfx-frames 8 --gif` (`<= 40` lines,
     8-panel PNG, GIF, advisory `visual_qa`).
   - `cli.py export-spritesheet <melee_slash.json> --out <dir> --fps 12 --cell-size 64`
     (transparent PNG + `_sheet.json` + `_aseprite.json`, bad JSON exits `1` without traceback).
7. Ecosystem contract & release guards:
   - `VERSION == "1.6.8"`, `package.json` & `.claude-plugin/{plugin,marketplace}.json`
     (both `metadata.version` & `plugins[0].version`) == `"1.6.8"`.
   - `sw.js` `v285` (`32` `SHELL_URLS`) & `0` `"v283"` / `"?v=283"` in `frontend/`
     (never bare `"283"`).
   - `22` CLI subcommands, `22` JS files, `16` skill `.md` files.
   - `SpriteStackVfx2D.*` symbol anti-drift check on
     `skills/voxelstack-2d-engine/references/unified_2d_api.md`.
   - `verify_g34_v168.gd` registered in BOTH `_GATE_REGISTRY` & `_module_scripts` in
     `verify_vertical_slice.gd`.

Run:
    python3 -W error::ResourceWarning -m unittest -v tests.test_v168_pixelfx_vfx_craft
"""

from __future__ import annotations

import copy
import json
import math
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np
from PIL import Image

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from engine import vfx_tree as vt
from engine.vfx_tree import (
    ALL_VFX_PRESETS,
    BAYER4,
    BUILTIN_VFX_PRESETS,
    MAX_ACT_HITS,
    MAX_CAMERA_KICK_PX,
    MAX_CAMERA_KICK_S,
    MAX_HITSTOP_S,
    MAX_HIT_FLASH_S,
    VFX_EASE_MODES,
    VFX_EXTENDED_PRESETS,
    VFX_FADE_MODES,
    VFX_RAMPS,
    VFX_SCHEMA,
    _composite_glow_on_bg,
    _composite_glow_rgba,
    _render_frame_art,
    audit_vfx_visual_qa,
    bayer4_keep,
    compile_vfx_tree,
    eval_vfx_ease,
    export_vfx_spritesheet,
    fit_ramp,
    get_all_preset_names,
    get_vfx_preset,
    render_vfx_contact_strip,
    render_vfx_gif,
    transform_local_angle,
    transform_local_xy,
    vfx_cycle,
    vfx_loop_noise,
)

CLI_PY = REPO_ROOT / "cli.py"
FRONTEND_DIR = REPO_ROOT / "frontend"
VFX_GD_PATH = REPO_ROOT / "adapters" / "godot" / "SpriteStackVfx2D.gd"
UNIFIED_2D_API_PATH = (
    REPO_ROOT / "skills" / "voxelstack-2d-engine" / "references" / "unified_2d_api.md"
)
VERIFY_VS_PATH = (
    REPO_ROOT
    / "adapters"
    / "godot"
    / "vertical_slice"
    / "tests"
    / "verify_vertical_slice.gd"
)
VERIFY_G34_PATH = (
    REPO_ROOT
    / "adapters"
    / "godot"
    / "vertical_slice"
    / "tests"
    / "verify_g34_v168.gd"
)

EXPECTED_RAMP_NAMES: frozenset[str] = frozenset(
    {
        "fire",
        "ember",
        "lava",
        "smoke",
        "dust",
        "ice",
        "water",
        "electric",
        "volt",
        "poison",
        "holy",
        "heal",
        "arcane",
        "shadow",
        "blood",
        "earth",
        "stone",
        "gold",
        "leaf",
        "neon",
        "cyber",
        "plasma",
        "frost",
        "acid",
        "steam",
    }
)

EXPECTED_LOOP_PRESETS: frozenset[str] = frozenset(
    {
        "fire_torch",
        "poison_cloud",
        "heal_aura",
        "rain_splashes",
        "ember_drift",
        "lava_bubble",
        "leaf_gust",
        "steam_vent",
        "portal_vortex",
    }
)

EXPECTED_ONESHOT_PRESETS: frozenset[str] = frozenset(
    {
        "frost_nova",
        "melee_slash",
        "coin_pickup",
        "level_up_burst",
        "laser_beam",
        "shield_break",
        "blood_splat",
        "chain_lightning",
        "shadow_dash",
    }
)


def _run_cli(*args: str, timeout: int = 90) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, "-W", "error::ResourceWarning", str(CLI_PY), *args],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        timeout=timeout,
        check=False,
    )


def _make_single_flash_spec(
    *,
    radius_px: float = 4.0,
    pixel_size: int = 8,
    outline_px: int = 1,
    fade_mode: str = "bayer4",
    glow_k: float = 0.0,
    loop: bool = False,
    loop_period_s: float = 1.0,
    envelope: dict[str, float] | None = None,
    ramp: list[str] | None = None,
) -> dict[str, object]:
    env = envelope or {
        "start_s": 0.0,
        "appear_s": 0.0,
        "climax_s": 0.5,
        "sustain_s": 0.5,
        "dissipate_s": 1.0,
    }
    spec: dict[str, object] = {
        "schema": VFX_SCHEMA,
        "id": "probe_flash",
        "role": "loop_ambient" if loop else "hit_spark",
        "seed": 17,
        "loop": loop,
        "nodes": [
            {
                "id": "n0",
                "kind": "flash",
                "z_layer": "over",
                "count": 1,
                "radius_px": radius_px,
                "pixel_size": pixel_size,
                "outline_px": outline_px,
                "fade_mode": fade_mode,
                "glow_k": glow_k,
                "ramp": ramp or ["#ffffff", "#fee761"],
                "envelope": env,
            }
        ],
    }
    if loop:
        spec["loop_period_s"] = loop_period_s
    return spec


class TestRampsPresetsAndMathV168(unittest.TestCase):
    """25 VFX_RAMPS, 121/121 fit_ramp, 6+18=24 presets, Bayer4, easing, cycle, noise, transforms."""

    def test_25_ramps_and_121_fit_ramp_pairs(self) -> None:
        self.assertEqual(len(VFX_RAMPS), 25)
        self.assertEqual(set(VFX_RAMPS.keys()), EXPECTED_RAMP_NAMES)
        for name, stops in VFX_RAMPS.items():
            self.assertGreaterEqual(len(stops), 4, name)
            self.assertLessEqual(len(stops), 6, name)
            self.assertEqual(len(set(stops)), len(stops), f"Duplicate stop in ramp {name}")

        # Exact integer half-up specification across all 121 (L, n) pairs in [2..12] x [2..12]
        checked = 0
        for L in range(2, 13):
            ramp = [f"#{i:02x}0000" for i in range(L)]
            for n in range(2, 13):
                out = fit_ramp(ramp, n)
                self.assertEqual(len(out), n)
                self.assertEqual(out[0], ramp[0])
                self.assertEqual(out[-1], ramp[-1])
                expected = [ramp[0]]
                for i in range(1, n - 1):
                    idx = (i * (L - 1) * 2 + (n - 1)) // (2 * (n - 1))
                    expected.append(ramp[idx])
                expected.append(ramp[-1])
                self.assertEqual(out, expected, f"Mismatch for L={L}, n={n}")
                checked += 1
        self.assertEqual(checked, 121)

        # Named golden index checks
        r6 = [f"#{i:02x}1111" for i in range(6)]
        self.assertEqual(fit_ramp(r6, 3), [r6[0], r6[3], r6[5]])
        self.assertEqual(fit_ramp(r6, 5), [r6[0], r6[1], r6[3], r6[4], r6[5]])
        r4 = [f"#{i:02x}2222" for i in range(4)]
        self.assertEqual(fit_ramp(r4, 7), [r4[0], r4[1], r4[1], r4[2], r4[2], r4[3], r4[3]])

        # Degenerate n<=1 and L<=1 edge cases
        self.assertEqual(fit_ramp([], 4), [])
        self.assertEqual(fit_ramp(r4, 0), [])
        self.assertEqual(fit_ramp(r4, -3), [])
        self.assertEqual(fit_ramp(r4, 1), [r4[0]])
        self.assertEqual(fit_ramp(["#abcdef"], 5), ["#abcdef"] * 5)

    def test_24_presets_split_and_zero_oklab_stop_collapse(self) -> None:
        self.assertEqual(len(BUILTIN_VFX_PRESETS), 6)
        self.assertEqual(len(VFX_EXTENDED_PRESETS), 18)
        self.assertEqual(len(ALL_VFX_PRESETS), 24)
        self.assertEqual(len(get_all_preset_names()), 24)
        self.assertEqual(set(get_all_preset_names()), set(ALL_VFX_PRESETS.keys()))

        loops = {k for k, v in VFX_EXTENDED_PRESETS.items() if v.get("loop", False)}
        oneshots = {k for k, v in VFX_EXTENDED_PRESETS.items() if not v.get("loop", False)}
        self.assertEqual(len(loops), 9)
        self.assertEqual(len(oneshots), 9)
        self.assertEqual(loops, EXPECTED_LOOP_PRESETS)
        self.assertEqual(oneshots, EXPECTED_ONESHOT_PRESETS)

        for name in sorted(ALL_VFX_PRESETS.keys()):
            with self.subTest(preset=name):
                spec = get_vfx_preset(name)
                compiled, rep = compile_vfx_tree(spec)
                self.assertTrue(rep["ok"], rep["errors"])
                self.assertIsNotNone(compiled)
                self.assertFalse(rep["degraded"], f"{name} degraded: {rep['schema_notes']}")
                self.assertTrue(rep["palette_locked"], f"{name} not palette_locked")
                for node in compiled["nodes"]:
                    ramp = node["ramp"]
                    self.assertEqual(
                        len(set(ramp)),
                        len(ramp),
                        f"Oklab stop collapse in {name}.{node['id']}: {ramp}",
                    )

    def test_bayer4_ease_cycle_noise_and_canonical_transform(self) -> None:
        # BAYER4 grid + bayer4_keep incl. negative coordinates
        self.assertEqual(VFX_FADE_MODES, ("alpha", "bayer4", "shrink"))
        self.assertEqual(
            BAYER4,
            (0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5),
        )
        for y in range(-8, 8):
            for x in range(-8, 8):
                thr = (BAYER4[((y & 3) << 2) | (x & 3)] + 0.5) / 16.0
                self.assertTrue(bayer4_keep(x, y, thr + 1e-6))
                self.assertFalse(bayer4_keep(x, y, thr - 1e-6))
        kept_half = sum(1 for y in range(4) for x in range(4) if bayer4_keep(x, y, 0.5))
        self.assertEqual(kept_half, 8)
        self.assertFalse(bayer4_keep(-1, -1, 0.0))
        self.assertTrue(bayer4_keep(-1, -1, 1.0))

        # eval_vfx_ease: all 6 curves, endpoints, NaN, inBack dip
        self.assertEqual(
            VFX_EASE_MODES,
            ("linear", "outQuad", "outQuart", "outExpo", "inBack", "outBounce"),
        )
        for mode in VFX_EASE_MODES:
            with self.subTest(ease=mode):
                self.assertEqual(eval_vfx_ease(mode, 0.0), 0.0)
                self.assertEqual(eval_vfx_ease(mode, -0.5), 0.0)
                self.assertEqual(eval_vfx_ease(mode, math.nan), 0.0)
                self.assertEqual(eval_vfx_ease(mode, -math.inf), 0.0)
                self.assertEqual(eval_vfx_ease(mode, 1.0), 1.0)
                self.assertEqual(eval_vfx_ease(mode, 1.5), 1.0)
                self.assertEqual(eval_vfx_ease(mode, math.inf), 1.0)
        self.assertLess(eval_vfx_ease("inBack", 0.42), -0.09)
        for k in range(21):
            t = k / 20.0
            v_b = eval_vfx_ease("outBounce", t)
            self.assertGreaterEqual(v_b, 0.0)
            self.assertLessEqual(v_b, 1.0)
        # Semantic separation: ease shifts radial distance while keeping linear ramp/gravity
        self.assertNotAlmostEqual(eval_vfx_ease("outExpo", 0.25), 0.25, places=2)
        self.assertNotAlmostEqual(eval_vfx_ease("inBack", 0.42), 0.42, places=2)

        # vfx_cycle edge cases
        self.assertAlmostEqual(vfx_cycle(-0.25, 1.0), 0.75, places=15)
        self.assertEqual(vfx_cycle(-1e-17, 1.0), 0.0)
        self.assertEqual(vfx_cycle(math.nextafter(1.0, 0.0), 1.0), math.nextafter(1.0, 0.0))
        self.assertEqual(vfx_cycle(0.0, 1.0), 0.0)
        self.assertEqual(vfx_cycle(math.nan, 1.0), 0.0)
        self.assertEqual(vfx_cycle(0.5, 0.0), 0.0)
        self.assertEqual(vfx_cycle(0.5, -2.0), 0.0)
        self.assertEqual(vfx_cycle(0.5, math.nan), 0.0)
        for sample in (-0.25, -1e-17, math.nextafter(1.0, 0.0), 0.0, 1.0, 3.7):
            r = vfx_cycle(sample, 1.0)
            self.assertGreaterEqual(r, 0.0)
            self.assertLess(r, 1.0)

        # vfx_loop_noise periodicity & cross-language golden vectors
        goldens = [
            ((0.0, 0.0, 0.0, 0), 0.04318333880892441),
            ((0.0, 0.0, 1.0, 0), 0.04318333880892441),
            ((1.5, -2.25, 0.37, 42), -0.9564611712878985),
            ((-3.0, 4.0, 0.75, 0x1337BEEF), 0.9017242128736526),
            ((2.0, 2.0, 0.5, -1), -0.14554986178208434),
        ]
        for args, expected in goldens:
            self.assertAlmostEqual(vfx_loop_noise(*args), expected, delta=1e-12)
        for px, py, seed in ((0.0, 0.0, 0), (1.5, -2.25, 42), (-3.0, 4.0, 0x1337BEEF)):
            self.assertLess(
                abs(vfx_loop_noise(px, py, 0.0, seed) - vfx_loop_noise(px, py, 1.0, seed)),
                1e-12,
            )

        # Canonical flip -> rotate -> yaw (non-commutative check: flip_x then rotate +90)
        rx, ry = transform_local_xy(1.0, 0.0, True, False, math.pi / 2.0)
        self.assertAlmostEqual(rx, 0.0, delta=1e-12)
        self.assertAlmostEqual(ry, -1.0, delta=1e-12)
        self.assertAlmostEqual(
            transform_local_angle(0.25, True, False, math.pi / 2.0),
            math.atan2(math.sin(0.25), -math.cos(0.25)) + math.pi / 2.0,
            delta=1e-12,
        )


class TestCompilerRulesV168(unittest.TestCase):
    """extends + ramp_preset + palette_id, loop:true hard-rejects, act validation/sorting/clamping."""

    def test_extends_ramp_preset_palette_precedence(self) -> None:
        # 1. extends + valid ramp_preset clears inherited palette_id (true-hue)
        c_true, r_true = compile_vfx_tree(
            {"extends": "armor_hit_spark", "ramp_preset": "arcane"}
        )
        self.assertTrue(r_true["ok"], r_true["errors"])
        self.assertFalse(r_true["palette_locked"])
        self.assertEqual(r_true["palette_id"], "")
        self.assertFalse(r_true["degraded"])
        self.assertEqual(c_true["nodes"][0]["ramp"][0].lower(), VFX_RAMPS["arcane"][0].lower())

        # 2. extends + invalid ramp_preset keeps inherited palette_id + degraded=True
        c_bad, r_bad = compile_vfx_tree(
            {"extends": "armor_hit_spark", "ramp_preset": "no_such_ramp_xyz"}
        )
        self.assertTrue(r_bad["ok"], r_bad["errors"])
        self.assertIsNotNone(c_bad)
        self.assertTrue(r_bad["degraded"])
        self.assertTrue(r_bad["palette_locked"])
        self.assertEqual(r_bad["palette_id"], "endesga32")

        # 3. explicit palette_id snaps ramp_preset via Oklab
        c_snap, r_snap = compile_vfx_tree(
            {
                "extends": "armor_hit_spark",
                "ramp_preset": "arcane",
                "palette_id": "endesga32",
            }
        )
        self.assertTrue(r_snap["ok"], r_snap["errors"])
        self.assertTrue(r_snap["palette_locked"])
        self.assertEqual(r_snap["palette_id"], "endesga32")
        pal_set = {hx.lower() for hx in r_snap["resolved_palette_colors"]}
        for node in c_snap["nodes"]:
            for hx in node["ramp"]:
                self.assertIn(hx.lower(), pal_set)

    def test_loop_hard_rejects_and_act_null_clear(self) -> None:
        base_node = {
            "id": "n0",
            "kind": "flash",
            "count": 1,
            "radius_px": 4,
            "ramp": ["#ffffff", "#fee761"],
            "envelope": {
                "start_s": 0.0,
                "appear_s": 0.05,
                "climax_s": 0.1,
                "sustain_s": 0.2,
                "dissipate_s": 0.4,
            },
        }
        # loop_period_s <= 0 hard-rejected
        for bad_lp in (0.0, -0.5, math.nan):
            with self.subTest(loop_period_s=bad_lp):
                c, r = compile_vfx_tree(
                    {
                        "schema": VFX_SCHEMA,
                        "role": "loop_ambient",
                        "loop": True,
                        "loop_period_s": bad_lp,
                        "nodes": [copy.deepcopy(base_node)],
                    }
                )
                self.assertIsNone(c)
                self.assertFalse(r["ok"])

        # Omitted loop_period_s with 0-duration nodes hard-rejected
        zero_node = copy.deepcopy(base_node)
        zero_node["envelope"] = {
            "start_s": 0.0,
            "appear_s": 0.0,
            "climax_s": 0.0,
            "sustain_s": 0.0,
            "dissipate_s": 0.0,
        }
        c_z, r_z = compile_vfx_tree(
            {
                "schema": VFX_SCHEMA,
                "role": "loop_ambient",
                "loop": True,
                "nodes": [zero_node],
            }
        )
        self.assertIsNone(c_z)
        self.assertFalse(r_z["ok"])

        # loop + non-null act hard-rejected
        c_la, r_la = compile_vfx_tree(
            {
                "extends": "melee_slash",
                "loop": True,
                "loop_period_s": 0.6,
            }
        )
        self.assertIsNone(c_la)
        self.assertFalse(r_la["ok"])

        # Explicit "act": null clears inherited act so loop:true succeeds
        c_ok, r_ok = compile_vfx_tree(
            {
                "extends": "melee_slash",
                "loop": True,
                "loop_period_s": 0.6,
                "act": None,
            }
        )
        self.assertTrue(r_ok["ok"], r_ok["errors"])
        self.assertIsNotNone(c_ok)
        self.assertTrue(c_ok["loop"])
        self.assertIsNone(c_ok["act"])

    def test_act_validation_sorting_kick_default_clamping_and_duration(self) -> None:
        base = get_vfx_preset("armor_hit_spark")
        # Valid act: unsorted hits, omitted kick_s defaults to 0.16, oversized fields clamped,
        # late hit extends duration_s beyond visual_duration_s
        spec = copy.deepcopy(base)
        spec["act"] = {
            "windup_s": 0.05,
            "release_s": 0.10,
            "recovery_s": 0.20,
            "hits": [
                {
                    "t_s": 1.25,
                    "tag": "late_hit",
                    "kick_px": 99.0,  # clamped to MAX_CAMERA_KICK_PX, kick_s defaults to 0.16
                    "freeze_s": 5.0,  # clamped to MAX_HITSTOP_S
                    "flash_s": 5.0,  # clamped to MAX_HIT_FLASH_S
                },
                {
                    "t_s": 0.10,
                    "tag": "early_hit",
                    "kick_px": 3.0,  # kick_s defaults to 0.16
                    "kick_s": None,
                },
            ],
        }
        comp, rep = compile_vfx_tree(spec)
        self.assertTrue(rep["ok"], rep["errors"])
        self.assertTrue(rep["degraded"])
        hits = comp["act"]["hits"]
        self.assertEqual([h["tag"] for h in hits], ["early_hit", "late_hit"])
        self.assertAlmostEqual(hits[0]["kick_s"], 0.16, places=6)
        self.assertAlmostEqual(hits[1]["kick_s"], 0.16, places=6)
        self.assertLessEqual(hits[1]["kick_px"], MAX_CAMERA_KICK_PX)
        self.assertLessEqual(hits[1]["kick_s"], MAX_CAMERA_KICK_S)
        self.assertLessEqual(hits[1]["freeze_s"], MAX_HITSTOP_S)
        self.assertLessEqual(hits[1]["flash_s"], MAX_HIT_FLASH_S)
        self.assertGreater(rep["budget"]["duration_s"], rep["budget"]["visual_duration_s"])
        self.assertAlmostEqual(rep["budget"]["duration_s"], 1.25, places=6)

        # Invalid act rejections
        bad_acts = [
            {"windup_s": -0.1, "release_s": 0.1, "recovery_s": 0.1, "hits": []},
            {"windup_s": 0.3, "release_s": 0.1, "recovery_s": 0.1, "hits": []},
            {
                "windup_s": 0.0,
                "release_s": 0.1,
                "recovery_s": 0.1,
                "hits": [{"t_s": i * 0.05, "tag": f"h{i}"} for i in range(MAX_ACT_HITS + 1)],
            },
            {
                "windup_s": 0.0,
                "release_s": 0.1,
                "recovery_s": 0.1,
                "hits": [{"t_s": math.nan, "tag": "bad"}],
            },
        ]
        for idx, bad_act in enumerate(bad_acts):
            with self.subTest(bad_act=idx):
                s = copy.deepcopy(base)
                s["act"] = bad_act
                c_b, r_b = compile_vfx_tree(s)
                self.assertIsNone(c_b)
                self.assertFalse(r_b["ok"])


class TestRenderingCraftAndVisualQAV168(unittest.TestCase):
    """Pre-dither Bayer4 outline, behind-ink glow, straight-alpha RGBA & 24+5 visual QA checks."""

    def test_pre_dither_bayer4_outline_zero_interior_ink_plugs(self) -> None:
        # Both one-shot (at alpha == 0.50 in dissipation) and looping flash (sz=8, outline_px=1)
        oneshot_spec = _make_single_flash_spec(
            radius_px=6.0, pixel_size=8, outline_px=1, fade_mode="bayer4", loop=False
        )
        c_one, r_one = compile_vfx_tree(oneshot_spec)
        self.assertTrue(r_one["ok"], r_one["errors"])
        # At t=0.75 in [sustain=0.5, dissipate=1.0], alpha == 0.50 (climax=1.0 -> 0.0)
        rgb_o, mask_o, _ = _render_frame_art(c_one, 0.75, 48, clamp_radius=False)
        ink = np.array([11, 15, 20], dtype=np.uint8)
        ink_mask_o = mask_o & np.all(rgb_o == ink, axis=-1)
        self.assertTrue(ink_mask_o.any(), "Expected exterior #0b0f14 outline pixels")
        # Non-ink interior pixels must exist (Bayer4 checkerboard keeps ~50% fill)
        fill_mask_o = mask_o & (~ink_mask_o)
        self.assertTrue(fill_mask_o.any(), "Expected kept interior fill pixels")
        # No ink pixel may be fully enclosed by 4-neighbor (mask_o) pixels — all ink is exterior!
        padded = np.pad(mask_o, 1, mode="constant", constant_values=False)
        all_four_nbrs = (
            padded[:-2, 1:-1] & padded[2:, 1:-1] & padded[1:-1, :-2] & padded[1:-1, 2:]
        )
        interior_ink_o = int((ink_mask_o & all_four_nbrs).sum())
        self.assertEqual(interior_ink_o, 0, "Bayer4 one-shot plugged interior holes with #0b0f14")

        # Also test a looping bayer4 burst/smoke particle node with sz=8, outline_px=1
        loop_spec = {
            "schema": VFX_SCHEMA,
            "id": "probe_loop_bayer",
            "role": "loop_ambient",
            "seed": 5,
            "loop": True,
            "loop_period_s": 1.0,
            "nodes": [
                {
                    "id": "p0",
                    "kind": "smoke",
                    "count": 1,
                    "radius_px": 2.0,
                    "pixel_size": 8,
                    "outline_px": 1,
                    "fade_mode": "bayer4",
                    "ramp": ["#ffffff", "#fee761"],
                    "envelope": {
                        "start_s": 0.0,
                        "appear_s": 0.0,
                        "climax_s": 0.2,
                        "sustain_s": 0.4,
                        "dissipate_s": 1.0,
                    },
                }
            ],
        }
        c_lp, r_lp = compile_vfx_tree(loop_spec)
        self.assertTrue(r_lp["ok"], r_lp["errors"])
        # Sweep across loop period to hit ~50% dissipation alpha
        checked_dither = False
        for k in range(20):
            ts = k / 20.0
            rgb_l, mask_l, _ = _render_frame_art(c_lp, ts, 48, clamp_radius=False)
            if not mask_l.any():
                continue
            ink_mask_l = mask_l & np.all(rgb_l == ink, axis=-1)
            fill_mask_l = mask_l & (~ink_mask_l)
            if ink_mask_l.any() and fill_mask_l.any():
                pad_l = np.pad(mask_l, 1, mode="constant", constant_values=False)
                # Verify zero interior ink plugs inside the 8x8 dithered block (no 4-nbr ink surrounded by fill/mask)
                non_ink_box = np.pad(fill_mask_l, 1, mode="constant", constant_values=False)
                # An interior plug touches fill on >= 3 sides and is enclosed by mask_l
                enclosed = pad_l[:-2, 1:-1] & pad_l[2:, 1:-1] & pad_l[1:-1, :-2] & pad_l[1:-1, 2:]
                fill_nbrs = (
                    non_ink_box[:-2, 1:-1].astype(np.int32)
                    + non_ink_box[2:, 1:-1].astype(np.int32)
                    + non_ink_box[1:-1, :-2].astype(np.int32)
                    + non_ink_box[1:-1, 2:].astype(np.int32)
                )
                self.assertEqual(
                    int((ink_mask_l & enclosed & (fill_nbrs >= 2)).sum()),
                    0,
                    f"Looping bayer4 plugged interior holes at t={ts}",
                )
                checked_dither = True
        self.assertTrue(checked_dither, "Never observed active ink+fill frame in looping bayer4 probe")

    def test_behind_ink_glow_and_unpremultiplied_straight_alpha_rgba(self) -> None:
        # 1. Exact behind-ink glow on opaque background: (11,15,20) remains exact at glow_k=0.7
        glow_spec = _make_single_flash_spec(
            radius_px=5.0,
            pixel_size=2,
            outline_px=1,
            fade_mode="alpha",
            glow_k=0.7,
            ramp=["#ffaa00", "#ff6600"],
        )
        c_g, r_g = compile_vfx_tree(glow_spec)
        self.assertTrue(r_g["ok"], r_g["errors"])
        bg_rgb = (20, 25, 35)
        rgb_g, mask_g, _ = _render_frame_art(c_g, 0.5, 48, clamp_radius=False)
        ink = np.array([11, 15, 20], dtype=np.uint8)
        ink_px = mask_g & np.all(rgb_g == ink, axis=-1)
        self.assertTrue(ink_px.any(), "Expected #0b0f14 ink outline pixels")

        # Direct unit check of _composite_glow_on_bg keeping ink exact even with high light_buf
        color_test = np.zeros((4, 4, 3), dtype=np.uint8)
        color_test[1, 1] = ink
        opaque_test = np.zeros((4, 4), dtype=bool)
        opaque_test[1, 1] = True
        light_test = np.full((4, 4, 3), 200, dtype=np.uint16)
        comp_bg = _composite_glow_on_bg(bg_rgb, color_test, opaque_test, light_test)
        self.assertEqual(tuple(int(x) for x in comp_bg[1, 1]), (11, 15, 20))
        self.assertEqual(tuple(int(x) for x in comp_bg[0, 0]), (220, 225, 235))

        # 2. Unpremultiplied straight-alpha RGBA glow math:
        #    (80, 40, 0) -> (255, 128, 0, 80)
        #    HDR (320, 160, 0) -> (255, 160, 0, 255)
        c0 = np.zeros((1, 2, 3), dtype=np.uint8)
        m0 = np.zeros((1, 2), dtype=bool)
        l0 = np.array([[[80, 40, 0], [320, 160, 0]]], dtype=np.uint16)
        rgba = _composite_glow_rgba(c0, m0, l0)
        self.assertEqual(tuple(int(x) for x in rgba[0, 0]), (255, 128, 0, 80))
        self.assertEqual(tuple(int(x) for x in rgba[0, 1]), (255, 160, 0, 255))

    def test_visual_qa_all_24_presets_and_5_negative_controls(self) -> None:
        # Positive: ALL 24/24 presets pass ok == True at cell_px = 64
        for name in sorted(ALL_VFX_PRESETS.keys()):
            with self.subTest(preset=name):
                comp, rep = compile_vfx_tree(get_vfx_preset(name))
                self.assertTrue(rep["ok"], rep["errors"])
                qa = audit_vfx_visual_qa(comp, cell_px=64, sample_frames=8)
                self.assertTrue(qa["ok"], f"QA failed for {name}: {qa}")
                self.assertTrue(qa["clip_ok"], f"clip_ok failed for {name}: {qa}")
                self.assertTrue(qa["climax_nonempty_ok"], f"climax empty for {name}: {qa}")
                if comp.get("loop"):
                    self.assertTrue(qa["loop_seam_ok"], f"loop_seam_ok failed for {name}: {qa}")
                else:
                    self.assertTrue(qa["end_empty_ok"], f"end_empty_ok failed for {name}: {qa}")

        # Negative Control 1: oversized ring(radius_px=40) -> clip_ok == False
        oversized_spec = {
            "schema": VFX_SCHEMA,
            "id": "neg_clip",
            "role": "hit_spark",
            "nodes": [
                {
                    "id": "big_ring",
                    "kind": "ring",
                    "radius_px": 40.0,
                    "pixel_size": 2,
                    "outline_px": 1,
                    "ramp": ["#ffffff", "#fee761"],
                    "envelope": {
                        "start_s": 0.0,
                        "appear_s": 0.05,
                        "climax_s": 0.2,
                        "sustain_s": 0.3,
                        "dissipate_s": 0.5,
                    },
                }
            ],
        }
        c_clip, r_clip = compile_vfx_tree(oversized_spec)
        self.assertTrue(r_clip["ok"])
        qa_clip = audit_vfx_visual_qa(c_clip, cell_px=64)
        self.assertFalse(qa_clip["clip_ok"], qa_clip)
        self.assertFalse(qa_clip["ok"], qa_clip)

        # Negative Control 2: empty spec (0 rendered foreground px) -> climax_nonempty_ok == False
        empty_compiled = {
            "schema": VFX_SCHEMA,
            "id": "neg_empty",
            "role": "hit_spark",
            "seed": 0,
            "loop": False,
            "nodes": [],
            "budget": {"visual_duration_s": 0.5, "duration_s": 0.5},
        }
        qa_empty = audit_vfx_visual_qa(empty_compiled, cell_px=64)
        self.assertFalse(qa_empty["climax_nonempty_ok"], qa_empty)
        self.assertFalse(qa_empty["ok"], qa_empty)

        # Negative Controls 3 & 4: 0 ms and 5 ms hard-cut one-shots -> end_empty_ok == False
        for tail_label, tail_s in (("0ms", 0.0), ("5ms", 0.005)):
            with self.subTest(hard_cut=tail_label):
                hc_spec = {
                    "schema": VFX_SCHEMA,
                    "id": f"neg_hc_{tail_label}",
                    "role": "hit_spark",
                    "nodes": [
                        {
                            "id": "hc_flash",
                            "kind": "flash",
                            "radius_px": 8.0,
                            "pixel_size": 2,
                            "outline_px": 1,
                            "ramp": ["#ffffff", "#fee761"],
                            "envelope": {
                                "start_s": 0.0,
                                "appear_s": 0.0,
                                "climax_s": 0.1,
                                "sustain_s": 0.5,
                                "dissipate_s": 0.5 + tail_s,
                            },
                        }
                    ],
                }
                c_hc, r_hc = compile_vfx_tree(hc_spec)
                self.assertTrue(r_hc["ok"])
                qa_hc = audit_vfx_visual_qa(c_hc, cell_px=64)
                self.assertFalse(qa_hc["end_empty_ok"], qa_hc)
                self.assertFalse(qa_hc["ok"], qa_hc)

        # Negative Control 5: synthetic broken non-periodic seam -> loop_seam_ok == False
        loop_comp, loop_rep = compile_vfx_tree(get_vfx_preset("fire_torch"))
        self.assertTrue(loop_rep["ok"])
        orig_render = vt._render_frame_art

        def _broken_seam_render(compiled, t_s, cell_px, **kwargs):
            rgb, mask, cnt = orig_render(compiled, t_s, cell_px, **kwargs)
            if abs(t_s - float(compiled["loop_period_s"])) < 1e-6:
                rgb = rgb.copy()
                mask = mask.copy()
                mask[10:20, 10:20] = True
                rgb[10:20, 10:20] = (255, 0, 255)
            return rgb, mask, cnt

        with mock.patch.object(vt, "_render_frame_art", side_effect=_broken_seam_render):
            qa_seam = audit_vfx_visual_qa(loop_comp, cell_px=64)
        self.assertFalse(qa_seam["loop_seam_ok"], qa_seam)
        self.assertFalse(qa_seam["ok"], qa_seam)


class TestGifSpritesheetAndCliV168(unittest.TestCase):
    """Pure-Pillow GIF, transparent RGBA spritesheet + Aseprite JSON, and CLI E2E subprocesses."""

    def test_render_vfx_gif_and_export_vfx_spritesheet(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_v168_media_") as td:
            root = pathlib.Path(td)

            # 1. Pure-Pillow GIF (FASTOCTREE + Dither.NONE, 0 broken 4x4 blocks)
            comp_t, rep_t = compile_vfx_tree(get_vfx_preset("fire_torch"))
            self.assertTrue(rep_t["ok"])
            gif_path = root / "fire_torch.gif"
            gif_info = render_vfx_gif(comp_t, gif_path, fps=12, cell_px=48, scale=4)
            self.assertTrue(gif_path.is_file())
            self.assertEqual(gif_info["size_wh"], [192, 192])
            self.assertGreaterEqual(gif_info["saved_frames"], 8)
            with Image.open(gif_path) as im:
                self.assertEqual(im.format, "GIF")
                self.assertEqual(im.size, (192, 192))
                for fi in range(min(3, im.n_frames)):
                    im.seek(fi)
                    arr = np.asarray(im.convert("RGB"), dtype=np.uint8)
                    # Every 4x4 NEAREST-upscaled block must be solid uniform color (0 broken blocks)
                    blocks = arr.reshape(48, 4, 48, 4, 3)
                    ref = blocks[:, :1, :, :1, :]
                    broken = int(np.any(blocks != ref, axis=(1, 3, 4)).sum())
                    self.assertEqual(broken, 0, f"Broken 4x4 block in GIF frame {fi}")

            # 2. export_vfx_spritesheet on melee_slash + path-traversal asset_id sanitization
            comp_m, rep_m = compile_vfx_tree(get_vfx_preset("melee_slash"))
            self.assertTrue(rep_m["ok"])
            sheet_dir = root / "sheet_out"
            meta = export_vfx_spritesheet(
                comp_m,
                sheet_dir,
                asset_id="../../evil/slash",
                fps=12,
                cell_px=64,
                emit_aseprite_json=True,
            )
            aid = meta["asset_id"]
            self.assertNotIn("/", aid)
            self.assertNotIn("..", aid)
            png_path = sheet_dir / meta["sheet_file"]
            sheet_json_path = sheet_dir / f"{aid}_sheet.json"
            ase_json_path = sheet_dir / meta["aseprite_json"]
            self.assertTrue(png_path.is_file())
            self.assertTrue(sheet_json_path.is_file())
            self.assertTrue(ase_json_path.is_file())

            with Image.open(png_path) as sim:
                self.assertEqual(sim.mode, "RGBA")
                sarr = np.asarray(sim, dtype=np.uint8)
                n_frames = len(meta["animations"]["default"]["frames"])
                cols = meta["cols"]
                for fi in range(n_frames):
                    cx0 = (fi % cols) * 64
                    cy0 = (fi // cols) * 64
                    for dx, dy in ((0, 0), (63, 0), (0, 63), (63, 63)):
                        self.assertEqual(int(sarr[cy0 + dy, cx0 + dx, 3]), 0)

            sj = json.loads(sheet_json_path.read_text(encoding="utf-8"))
            for key in ("sheet_file", "cell_size", "cols", "rows", "animations"):
                self.assertIn(key, sj)
            self.assertIn("default", sj["animations"])
            self.assertIn("frames", sj["animations"]["default"])
            self.assertIn("act", sj)

            aj = json.loads(ase_json_path.read_text(encoding="utf-8"))
            self.assertIn("meta", aj)
            self.assertIn("act", aj["meta"])
            self.assertEqual(len(aj["meta"]["act"]["hits"]), 1)

    def test_cli_author_check_vfx_frames_gif_and_export_spritesheet(self) -> None:
        with tempfile.TemporaryDirectory(prefix="vs_v168_cli_") as td:
            root = pathlib.Path(td)

            # 1. cli.py author-check <fire_torch.json> --vfx-frames 8 --gif
            torch_json = root / "fire_torch.json"
            torch_json.write_text(json.dumps(get_vfx_preset("fire_torch")), encoding="utf-8")
            ac_out = root / "ac_torch"
            p_ac = _run_cli(
                "author-check",
                str(torch_json),
                "--out",
                str(ac_out),
                "--vfx-frames",
                "8",
                "--gif",
            )
            self.assertEqual(p_ac.returncode, 0, p_ac.stderr or p_ac.stdout)
            lines = [ln for ln in p_ac.stdout.splitlines() if ln.strip()]
            self.assertLessEqual(len(lines), 40)
            payload = json.loads(p_ac.stdout)
            self.assertTrue(payload["ok"])
            self.assertIn("visual_qa", payload)
            self.assertTrue(payload["visual_qa"]["ok"])
            self.assertTrue(pathlib.Path(payload["strip"]).is_file())
            self.assertTrue(pathlib.Path(payload["gif"]).is_file())
            with Image.open(payload["gif"]) as gim:
                self.assertEqual(gim.format, "GIF")
                self.assertGreaterEqual(gim.n_frames, 8)
            # Confirm visual_qa written to report JSON and 8-frame 2-row strip rendered
            rep_json = json.loads(pathlib.Path(payload["report"]).read_text(encoding="utf-8"))
            self.assertTrue(rep_json["visual_qa"]["ok"])
            with Image.open(payload["strip"]) as st_im:
                # 8 frames at 48px*4=192px arranged in 4x2 grid -> height strictly > 1-row 4-panel strip
                self.assertGreater(st_im.height, 360)
                self.assertGreater(st_im.width, 700)

            # 2. cli.py export-spritesheet <melee_slash.json> --out <dir> --fps 12 --cell-size 64
            slash_json = root / "melee_slash.json"
            slash_json.write_text(json.dumps(get_vfx_preset("melee_slash")), encoding="utf-8")
            ss_out = root / "ss_slash"
            p_ss = _run_cli(
                "export-spritesheet",
                str(slash_json),
                "--out",
                str(ss_out),
                "--fps",
                "12",
                "--cell-size",
                "64",
            )
            self.assertEqual(p_ss.returncode, 0, p_ss.stderr or p_ss.stdout)
            pngs = list(ss_out.glob("*_sheet.png"))
            sjs = list(ss_out.glob("*_sheet.json"))
            ajs = list(ss_out.glob("*_aseprite.json"))
            self.assertEqual(len(pngs), 1)
            self.assertEqual(len(sjs), 1)
            self.assertEqual(len(ajs), 1)
            with Image.open(pngs[0]) as sim:
                self.assertEqual(sim.mode, "RGBA")
                self.assertEqual(int(np.asarray(sim)[0, 0, 3]), 0)
            self.assertIn("act", json.loads(ajs[0].read_text(encoding="utf-8"))["meta"])

            # 3. Bad JSON exits 1 without Python traceback
            bad_json = root / "corrupt.json"
            bad_json.write_text("{not valid json", encoding="utf-8")
            p_bad = _run_cli("export-spritesheet", str(bad_json), "--out", str(root / "ss_bad"))
            self.assertEqual(p_bad.returncode, 1)
            self.assertNotIn("Traceback (most recent call last)", p_bad.stderr)
            self.assertNotIn("Traceback (most recent call last)", p_bad.stdout)


class TestEcosystemContractsV168(unittest.TestCase):
    """VERSION 1.6.8, v285 SW cache, counts, unified_2d_api anti-drift & dual-registered G34."""

    def test_release_version_cache_counts_skill_symbols_and_g34_registration(self) -> None:
        # 1. VERSION, package.json, plugin.json, marketplace.json (both metadata & plugins[0]) parity >= 1.6.8
        ver_txt = (REPO_ROOT / "VERSION").read_text(encoding="utf-8").strip()
        pkg = json.loads((REPO_ROOT / "package.json").read_text(encoding="utf-8"))
        plugin = json.loads((REPO_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        mkt = json.loads((REPO_ROOT / ".claude-plugin" / "marketplace.json").read_text(encoding="utf-8"))
        self.assertEqual(ver_txt, pkg.get("version"))
        self.assertEqual(ver_txt, plugin.get("version"))
        self.assertEqual(ver_txt, mkt.get("metadata", {}).get("version"))
        self.assertEqual(ver_txt, mkt.get("plugins", [{}])[0].get("version"))
        parsed = tuple(int(x) for x in ver_txt.split("."))
        self.assertGreaterEqual(parsed, (1, 6, 8), f"Expected version >= 1.6.8, got {ver_txt}")

        # 2. sw.js v285 (32 SHELL_URLS) & 0 "v283" / "?v=283" in frontend/ (NEVER bare "283"!)
        sw_text = (FRONTEND_DIR / "sw.js").read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v285";', sw_text)
        shell_match = re.search(r"const SHELL_URLS\s*=\s*\[(.*?)\];", sw_text, flags=re.DOTALL)
        self.assertIsNotNone(shell_match)
        shell_urls = re.findall(r'"([^"]+)"', shell_match.group(1))
        self.assertEqual(len(shell_urls), 32)
        for fp in sorted(FRONTEND_DIR.rglob("*")):
            if fp.is_file() and fp.suffix in {".js", ".html", ".css", ".webmanifest"}:
                txt = fp.read_text(encoding="utf-8")
                self.assertNotIn("v283", txt, f"Stale v283 in {fp}")
                self.assertNotIn("?v=283", txt, f"Stale ?v=283 in {fp}")

        # 3. Protected counts: 22 CLI subcommands, 22 JS files, 16 skill .md files
        cli_text = CLI_PY.read_text(encoding="utf-8")
        cli_cmds = re.findall(r'raw_argv\[0\]\s*==\s*"([^"]+)"', cli_text)
        self.assertEqual(len(cli_cmds), 22)

        js_files = sorted(
            list((REPO_ROOT / "frontend").glob("*.js"))
            + list((REPO_ROOT / "frontend" / "modules").glob("*.js"))
            + list((REPO_ROOT / "runtime").glob("*.js"))
        )
        self.assertEqual(len(js_files), 22)

        skills_md = sorted((REPO_ROOT / "skills").rglob("*.md"))
        self.assertEqual(len(skills_md), 16)

        # 4. SpriteStackVfx2D.* & §6 documented symbol anti-drift check on unified_2d_api.md
        gd_src = VFX_GD_PATH.read_text(encoding="utf-8")
        gd_syms = set(re.findall(r"^\s*(?:static\s+)?func\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", gd_src, flags=re.MULTILINE))
        gd_syms |= set(re.findall(r"^\s*(?:const|var)\s+([A-Za-z_][A-Za-z0-9_]*)\b", gd_src, flags=re.MULTILINE))
        gd_syms |= set(re.findall(r"^\s*class\s+([A-Za-z_][A-Za-z0-9_]*)\b", gd_src, flags=re.MULTILINE))
        doc_txt = UNIFIED_2D_API_PATH.read_text(encoding="utf-8")
        dotted_refs = {
            sym
            for sym in re.findall(r"\bSpriteStackVfx2D\.([A-Za-z_][A-Za-z0-9_]*)", doc_txt)
            if sym != "gd"
        }
        sec6_m = re.search(r"## 6\.[^\n]*\n([\s\S]*?)(?:\n## |\Z)", doc_txt)
        self.assertIsNotNone(sec6_m, "Missing §6 SpriteStackVfx2D section in unified_2d_api.md")
        sec6_txt = sec6_m.group(1)
        sec6_fn_refs = set(re.findall(r"`([a-z_][a-z0-9_]*)\s*\(", sec6_txt)) - {"_mul32"}
        sec6_const_refs = set(re.findall(r"`([A-Z][A-Z0-9_]{2,})\b", sec6_txt)) - {"BUILTIN_PALETTES"}
        doc_refs = sorted(dotted_refs | sec6_fn_refs | sec6_const_refs)
        self.assertGreaterEqual(len(doc_refs), 15, f"Expected §6 SpriteStackVfx2D symbols, got {doc_refs}")
        missing = [sym for sym in doc_refs if sym not in gd_syms]
        self.assertEqual(missing, [], f"Drifted SpriteStackVfx2D symbols in unified_2d_api.md: {missing}")

        # 5. verify_g34_v168.gd registered in BOTH _GATE_REGISTRY & _module_scripts
        self.assertTrue(VERIFY_G34_PATH.is_file(), f"Missing {VERIFY_G34_PATH}")
        vs_txt = VERIFY_VS_PATH.read_text(encoding="utf-8")
        self.assertIn("verify_g34_v168.gd", vs_txt)
        reg_m = re.search(r"const\s+_GATE_REGISTRY[^=]*=\s*\[([\s\S]*?)\n\]", vs_txt)
        self.assertIsNotNone(reg_m, "Could not locate _GATE_REGISTRY")
        self.assertIn("_GatesG34", reg_m.group(1), "_GatesG34 missing from _GATE_REGISTRY")
        mod_m = re.search(r"_module_scripts\s*(?::[^=]+)?=\s*\[([\s\S]*?)\]", vs_txt)
        self.assertIsNotNone(mod_m, "Could not locate _module_scripts")
        self.assertIn("_GatesG34", mod_m.group(1), "_GatesG34 missing from _module_scripts")


if __name__ == "__main__":
    unittest.main()
