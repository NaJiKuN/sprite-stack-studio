"""Batch V3 (`v1.5.7-s3`) Web FX & Cache-Consistency Contract Tests.

Covers:
1. Standalone WebGL2 HTML exporter (`engine/html_exporter.py`) structural & Node.js runtime execution.
2. Standalone Canvas2D HTML exporter unified 5 moods, `"night"` alias, and zero-WebGL guarantee.
3. Studio Path B WebGL2 FX Lab (`frontend/viewer3d_gl.js`) syntax & live ES module DOM-stub contract.
4. Service worker `voxelstack-shell-v281` atomic cache consistency + live ASGI HTTP 200 on every `SHELL_URLS` entry.

Uses only Python stdlib + `server.py` (no `pytest`, no `httpx`).
"""

from __future__ import annotations

import asyncio
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parent.parent
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

import server
from engine.html_exporter import export_vsvox_single_html

SAMPLE_VSVOX = ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "vg_siege_mech.vsvox"
TROOPER_VSVOX = ROOT / "adapters" / "godot" / "vertical_slice" / "assets" / "trooper.vsvox"
VIEWER3D_GL_JS = ROOT / "frontend" / "viewer3d_gl.js"
SW_JS = ROOT / "frontend" / "sw.js"

SCRIPT_RE = re.compile(r"<script[^>]*>(.*?)</script>", re.DOTALL | re.IGNORECASE)
SELECT_RE = re.compile(r'<select\s+id="vx-mood"[^>]*>(.*?)</select>', re.DOTALL | re.IGNORECASE)
OPTION_VAL_RE = re.compile(r'<option\s+value="([^"]+)"', re.IGNORECASE)
SHELL_URLS_RE = re.compile(r"const\s+SHELL_URLS\s*=\s*(\[[\s\S]*?\]);")

EXPECTED_MOODS: dict[str, dict[str, int | float]] = {
    "studio": {"hueShiftStrength": 0.18, "bloomStrength": 0.35, "groundTheme": 0},
    "noon": {"hueShiftStrength": 0.24, "bloomStrength": 0.28, "groundTheme": 2},
    "dusk": {"hueShiftStrength": 0.32, "bloomStrength": 0.55, "groundTheme": 2},
    "desert-haze": {"hueShiftStrength": 0.36, "bloomStrength": 0.32, "groundTheme": 1},
    "cyber-night": {"hueShiftStrength": 0.42, "bloomStrength": 0.85, "groundTheme": 3},
}

EXPECTED_V281_FILES: tuple[str, ...] = (
    "sw.js",
    "index.html",
    "app.js",
    "viewer3d.js",
    "viewer3d_gl.js",
    "modules/tab_csg_ref.js",
    "modules/tab_map_roster.js",
    "modules/tab_universal_export.js",
)


async def _asgi_get(app: Any, url: str) -> tuple[int, bytes]:
    if "?" in url:
        path, qs = url.split("?", 1)
    else:
        path, qs = url, ""
    scope = {
        "type": "http",
        "asgi": {"version": "3.0", "spec_version": "2.3"},
        "http_version": "1.1",
        "method": "GET",
        "scheme": "http",
        "path": path,
        "raw_path": path.encode("ascii"),
        "query_string": qs.encode("ascii"),
        "root_path": "",
        "headers": [(b"host", b"127.0.0.1:8765")],
        "client": ("127.0.0.1", 51570),
        "server": ("127.0.0.1", 8765),
    }

    sent_req = False
    response_done = asyncio.Event()

    async def receive() -> dict[str, Any]:
        nonlocal sent_req
        if not sent_req:
            sent_req = True
            return {"type": "http.request", "body": b"", "more_body": False}
        await response_done.wait()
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
                response_done.set()

    await app(scope, receive, send)
    response_done.set()
    return status_code, b"".join(chunks)


def _extract_mood_options(html: str) -> list[str]:
    m = SELECT_RE.search(html)
    if not m:
        return []
    return OPTION_VAL_RE.findall(m.group(1))


class TestV157WebFxContracts(unittest.TestCase):
    def _require_node(self) -> str:
        node_bin = shutil.which("node")
        self.assertIsNotNone(node_bin, "node is required for JS contract verification")
        return str(node_bin)

    def _run_node(self, node_bin: str, script_path: pathlib.Path) -> str:
        res = subprocess.run([node_bin, str(script_path)], capture_output=True, text=True, timeout=30)
        self.assertEqual(
            res.returncode,
            0,
            f"Node execution failed for {script_path.name}:\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}",
        )
        return res.stdout

    def test_webgl2_html_exporter_contracts_and_runtime_execution(self) -> None:
        node_bin = self._require_node()
        self.assertTrue(SAMPLE_VSVOX.is_file(), f"Missing sample asset: {SAMPLE_VSVOX}")
        self.assertTrue(TROOPER_VSVOX.is_file(), f"Missing sample asset: {TROOPER_VSVOX}")

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_html = tmp_dir / "siege_mech_webgl2.html"
            export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode="webgl2")
            html = out_html.read_text(encoding="utf-8")

            # HTML control presence & unified 5-mood <select>
            for dom_id in ("vx-canvas", "vx-clip", "vx-mood", "vx-play", "vx-frame", "vx-frame-v", "vx-fire", "vx-dust", "vx-light", "vx-meta"):
                self.assertIn(f'id="{dom_id}"', html, f"Missing control #{dom_id} in WebGL2 HTML")
            self.assertEqual(_extract_mood_options(html), list(EXPECTED_MOODS.keys()))

            scripts = SCRIPT_RE.findall(html)
            self.assertEqual(len(scripts), 1, "Expected exactly one inline <script> in WebGL2 HTML")
            js_raw = scripts[0]

            # Syntax check exact exported JS
            raw_js_path = tmp_dir / "exported_webgl2.js"
            raw_js_path.write_text(js_raw, encoding="utf-8")
            chk = subprocess.run([node_bin, "--check", str(raw_js_path)], capture_output=True, text=True, timeout=20)
            self.assertEqual(chk.returncode, 0, f"node --check failed: {chk.stderr}")

            # Structural contract checks on exported bootstrap
            self.assertIn("groundTheme: moodCfg.groundTheme", js_raw)
            self.assertIn("bloomStrength: moodCfg.bloomStrength", js_raw)
            self.assertIn("hueShiftStrength: moodCfg.hueShiftStrength", js_raw)
            self.assertIsNone(re.search(r"options\s*:\s*\{[^}]*\bbloom\s*:", js_raw), "Dead boolean `bloom:` must not exist in options")
            self.assertIsNone(re.search(r"lighting\s*:\s*\{[^}]*\bgroundTheme\s*:", js_raw), "`groundTheme` must not leak into lighting")

            # Runtime execution in Node.js (real decodeVsvox + evaluateRecoilCurve + mock DOM/VoxelGLRenderer)
            self.assertIn("new VoxelGLRenderer(", js_raw)
            patched_js = js_raw.replace("new VoxelGLRenderer(", "new __MockVoxelGLRenderer(", 1)
            harness_path = tmp_dir / "run_webgl2_harness.js"
            harness = f"""
const assert = require("node:assert/strict");
const EXPECTED_MOODS = {json.dumps(EXPECTED_MOODS)};

const listenerRegistry = new Map();
function addListener(target, type, fn) {{
  let map = listenerRegistry.get(target);
  if (!map) {{ map = new Map(); listenerRegistry.set(target, map); }}
  let arr = map.get(type);
  if (!arr) {{ arr = []; map.set(type, arr); }}
  arr.push(fn);
}}
function removeListener(target, type, fn) {{
  const map = listenerRegistry.get(target);
  if (!map) return;
  const arr = map.get(type);
  if (!arr) return;
  const idx = arr.indexOf(fn);
  if (idx >= 0) arr.splice(idx, 1);
}}
function dispatch(target, type, ev) {{
  const map = listenerRegistry.get(target);
  const arr = map ? (map.get(type) || []).slice() : [];
  for (const fn of arr) fn(ev);
}}
function totalListeners(target) {{
  const map = listenerRegistry.get(target);
  if (!map) return 0;
  let n = 0;
  for (const arr of map.values()) n += arr.length;
  return n;
}}

function makeEl(id, tag = "div") {{
  const classes = new Set();
  const el = {{
    id,
    tagName: tag.toUpperCase(),
    value: "",
    min: "",
    max: "",
    textContent: "",
    innerHTML: "",
    width: 640,
    height: 360,
    clientWidth: 640,
    clientHeight: 360,
    children: [],
    style: {{}},
    classList: {{
      toggle(cls, force) {{
        const on = force === undefined ? !classes.has(cls) : Boolean(force);
        if (on) classes.add(cls); else classes.delete(cls);
        return on;
      }},
      contains(cls) {{ return classes.has(cls); }},
    }},
    appendChild(child) {{ el.children.push(child); return child; }},
    setAttribute() {{}},
    getBoundingClientRect() {{ return {{ left: 0, top: 0, width: 640, height: 360 }}; }},
    setPointerCapture() {{}},
    hasPointerCapture() {{ return false; }},
    releasePointerCapture() {{}},
    addEventListener(type, fn) {{ addListener(el, type, fn); }},
    removeEventListener(type, fn) {{ removeListener(el, type, fn); }},
  }};
  return el;
}}

const els = new Map([
  ["vx-canvas", makeEl("vx-canvas", "canvas")],
  ["vx-clip", makeEl("vx-clip", "select")],
  ["vx-mood", makeEl("vx-mood", "select")],
  ["vx-play", makeEl("vx-play", "button")],
  ["vx-frame", makeEl("vx-frame", "input")],
  ["vx-frame-v", makeEl("vx-frame-v", "span")],
  ["vx-fire", makeEl("vx-fire", "button")],
  ["vx-dust", makeEl("vx-dust", "button")],
  ["vx-light", makeEl("vx-light", "button")],
  ["vx-meta", makeEl("vx-meta", "span")],
]);
const bodyEl = makeEl("body", "body");

globalThis.document = {{
  body: bodyEl,
  getElementById(id) {{ return els.get(id) || null; }},
  createElement(tag) {{ return makeEl("", tag); }},
}};

const rafQueue = [];
let rafSeq = 1;
globalThis.requestAnimationFrame = (cb) => {{
  const id = rafSeq++;
  rafQueue.push({{ id, cb }});
  return id;
}};
globalThis.cancelAnimationFrame = (id) => {{
  const idx = rafQueue.findIndex((x) => x.id === id);
  if (idx >= 0) rafQueue.splice(idx, 1);
}};

const win = {{
  devicePixelRatio: 1,
  innerWidth: 640,
  innerHeight: 360,
  addEventListener(type, fn) {{ addListener(win, type, fn); }},
  removeEventListener(type, fn) {{ removeListener(win, type, fn); }},
}};
globalThis.window = win;

const frames = [];
let disposeCalls = 0;
class __MockVoxelGLRenderer {{
  constructor(canvas, opts) {{
    this.canvas = canvas;
    this.opts = opts;
    this.assets = new Map();
    this.ready = false;
  }}
  async init(shaders) {{
    assert.ok(shaders && shaders.dda && shaders.impostor && shaders.post);
    this.ready = true;
  }}
  registerAsset(id, decoded) {{
    this.assets.set(id, decoded);
  }}
  renderFrame(call) {{
    frames.push(call);
    return {{}};
  }}
  dispose() {{
    disposeCalls += 1;
  }}
}}
globalThis.__MockVoxelGLRenderer = __MockVoxelGLRenderer;

{patched_js}

(async () => {{
  // Wait for async bootVoxelViewer() -> init() -> decodeVsvox() -> initial renderOnce()
  for (let i = 0; i < 400 && !win.VoxelViewer && bodyEl.children.length === 0; i++) {{
    await new Promise((r) => setTimeout(r, 5));
  }}
  assert.equal(
    bodyEl.children.length,
    0,
    `Unexpected viewer error banner: ${{bodyEl.children[0] ? bodyEl.children[0].textContent : ""}}`
  );
  assert.ok(win.VoxelViewer, "window.VoxelViewer was not initialized");
  assert.ok(frames.length >= 1, "Expected initial renderFrame call");

  const api = win.VoxelViewer;
  for (const name of ["setPlaying", "triggerFire", "setDustPreview", "setClip", "seek", "setMood", "setCursorLight", "getMetrics", "dispose"]) {{
    assert.equal(typeof api[name], "function", `Missing API method: ${{name}}`);
  }}

  // 1. All 5 unified moods + contract keys
  for (const [mood, exp] of Object.entries(EXPECTED_MOODS)) {{
    assert.equal(api.setMood(mood), mood);
    const f = frames[frames.length - 1];
    assert.equal(f.options.groundTheme, exp.groundTheme, `${{mood}} options.groundTheme`);
    assert.equal("groundTheme" in f.lighting, false, `${{mood}} groundTheme leaked into lighting`);
    assert.equal(f.options.bloomStrength, exp.bloomStrength, `${{mood}} options.bloomStrength`);
    assert.equal("bloom" in f.options, false, `${{mood}} dead bloom boolean present`);
    assert.equal(f.lighting.hueShiftStrength, exp.hueShiftStrength, `${{mood}} lighting.hueShiftStrength`);
  }}
  assert.equal(api.setMood("night"), "cyber-night");
  assert.equal(frames[frames.length - 1].options.groundTheme, 3);
  assert.equal(frames[frames.length - 1].options.bloomStrength, 0.85);
  assert.equal(api.setMood("nonexistent-mood"), "noon");

  // 2. Cursor PointLight enabled / pointermove / disabled
  assert.equal(api.setCursorLight(true, 10, 5), true);
  let pl = frames[frames.length - 1].lighting.pointLights;
  assert.equal(pl.length, 1);
  assert.equal(pl[0].viewRelative, true);
  assert.equal(pl[0].x, 10);
  assert.ok(Number.isFinite(pl[0].y));
  const elevRad = frames[frames.length - 1].camera.elevRad;
  const expectedVrY = (__VS_CURSOR_LIGHT_Z_PLACEHOLDER__) || ((pl[0].z * Math.cos(elevRad) - 5) / Math.sin(elevRad));
  assert.ok(Math.abs(pl[0].y - expectedVrY) < 1e-4, `vrY mismatch: ${{pl[0].y}} vs ${{expectedVrY}}`);

  // Non-dragging pointermove updates cursor light on next frame
  dispatch(els.get("vx-canvas"), "pointermove", {{ clientX: 480, clientY: 90 }});
  api.setPlaying(true);
  pl = frames[frames.length - 1].lighting.pointLights;
  assert.equal(pl.length, 1);
  assert.equal(pl[0].viewRelative, true);
  assert.notEqual(pl[0].x, 10);

  assert.equal(api.setCursorLight(false), false);
  assert.deepEqual(frames[frames.length - 1].lighting.pointLights, []);

  // 3. Clip, playing, seek & frame scrubber controls
  const m0 = api.getMetrics();
  assert.ok(m0.clips.includes("walk"), "Expected walk clip on vg_siege_mech.vsvox");
  assert.equal(api.setClip("walk"), true);
  assert.equal(api.setPlaying(false), false);
  assert.equal(api.getMetrics().paused, true);
  assert.equal(api.seek(0.25), 0.25);
  assert.equal(api.getMetrics().clipTime, 0.25);
  dispatch(els.get("vx-frame"), "input", {{ target: {{ value: "2" }} }});
  assert.equal(frames[frames.length - 1].entities[0].frameIdx, 2);
  assert.ok(els.get("vx-frame-v").textContent.startsWith("2/"));

  // 4. triggerFire() recoilByPart + muzzleFlash
  assert.equal(api.triggerFire(), true);
  let ent = frames[frames.length - 1].entities[0];
  assert.ok(ent.muzzleFlash > 0, "muzzleFlash must be > 0 immediately after triggerFire()");
  assert.ok(ent.recoilByPart && Object.keys(ent.recoilByPart).length >= 1, "recoilByPart must be populated");
  assert.ok("gun" in ent.recoilByPart, "vg_siege_mech recoil-enabled part 'gun' expected");
  const prevFlash = ent.muzzleFlash;
  const nowStart = 1000;
  // Advance one RAF tick (~16ms) to verify recoil offsetPx > 0 and muzzleFlash decay
  const cb1 = rafQueue.pop().cb;
  cb1(nowStart);
  const cb2 = rafQueue.pop().cb;
  cb2(nowStart + 25);
  ent = frames[frames.length - 1].entities[0];
  assert.ok(ent.recoilByPart.gun.offsetPx > 0, "Expected recoil offsetPx > 0 during kick");
  assert.ok(ent.muzzleFlash < prevFlash, "muzzleFlash must decay");

  // 5. setDustPreview(true) radial tilt <= 6.5 deg
  assert.equal(api.setDustPreview(true), true);
  const maxAllowedRad = (6.5 * Math.PI) / 180 + 1e-3;
  let maxObservedRad = 0;
  let simMs = nowStart + 40;
  for (let i = 0; i < 200; i++) {{
    simMs += 20;
    const item = rafQueue.pop();
    assert.ok(item, "Expected active RAF loop");
    item.cb(simMs);
    const e = frames[frames.length - 1].entities[0];
    const tilt = Math.hypot(e.pitchRad || 0, e.rollRad || 0);
    assert.ok(tilt <= maxAllowedRad, `Dust tilt exceeded 6.5 deg: ${{tilt * 180 / Math.PI}} deg`);
    if (tilt > maxObservedRad) maxObservedRad = tilt;
  }}
  assert.ok(maxObservedRad > 0.01, "Expected dustPreview to produce non-zero tilt");
  assert.equal(api.setDustPreview(false), false);
  const eOff = frames[frames.length - 1].entities[0];
  assert.equal(eOff.pitchRad, 0);
  assert.equal(eOff.rollRad, 0);

  // 6. postMessage voxel-viewer:command -> voxel-viewer:state
  const replies = [];
  const source = {{ postMessage(data, origin) {{ replies.push({{ data, origin }}); }} }};
  for (const [idx, msg] of [
    {{ type: "voxel-viewer:command", requestId: "r1", action: "setMood", value: "dusk" }},
    {{ type: "voxel-viewer:command", requestId: "r2", action: "setPlaying", value: false }},
    {{ type: "voxel-viewer:command", requestId: "r3", action: "triggerFire" }},
    {{ type: "voxel-viewer:command", requestId: "r4", action: "setDustPreview", value: true }},
    {{ type: "voxel-viewer:command", requestId: "r5", action: "setCursorLight", value: true, x: 4, y: 2 }},
    {{ type: "voxel-viewer:command", requestId: "r6", action: "setClip", value: "walk" }},
    {{ type: "voxel-viewer:command", requestId: "r7", action: "seek", value: 0.1 }},
  ].entries()) {{
    dispatch(win, "message", {{ data: msg, source }});
    assert.equal(replies.length, idx + 1);
    assert.equal(replies[idx].data.type, "voxel-viewer:state");
    assert.equal(replies[idx].data.requestId, msg.requestId);
    assert.ok(typeof replies[idx].data.metrics.paused === "boolean");
    assert.ok(typeof replies[idx].data.metrics.dustPreview === "boolean");
    assert.ok(typeof replies[idx].data.metrics.muzzleFlash === "number");
  }}

  // 7. dispose() removes all listeners cleanly without throwing
  api.dispose();
  assert.equal(disposeCalls, 1);
  assert.equal(rafQueue.length, 0);
  for (const target of [win, ...els.values()]) {{
    assert.equal(totalListeners(target), 0, `Leaked listeners on ${{target.id || "window"}}`);
  }}
  console.log("WEBGL2_HTML_OK");
}})().catch((err) => {{
  console.error(err);
  process.exit(1);
}});
""".replace("__VS_CURSOR_LIGHT_Z_PLACEHOLDER__", "0")
            harness_path.write_text(harness, encoding="utf-8")
            out = self._run_node(node_bin, harness_path)
            self.assertIn("WEBGL2_HTML_OK", out)

            # Secondary recoil-fallback verification using trooper.vsvox (16 frames, no recoil-enabled part)
            trooper_html = tmp_dir / "trooper_webgl2.html"
            export_vsvox_single_html(TROOPER_VSVOX, trooper_html, mode="webgl2")
            t_scripts = SCRIPT_RE.findall(trooper_html.read_text(encoding="utf-8"))
            self.assertEqual(len(t_scripts), 1)
            t_patched = t_scripts[0].replace("new VoxelGLRenderer(", "new __MockVoxelGLRenderer(", 1)
            t_harness = tmp_dir / "run_trooper_recoil_fallback.js"
            t_harness.write_text(
                harness.replace(patched_js, t_patched)
                .replace('assert.ok("gun" in ent.recoilByPart, "vg_siege_mech recoil-enabled part \'gun\' expected");', 'assert.ok("trooper-body" in ent.recoilByPart, "Expected fallback recoil part trooper-body");')
                .replace('ent.recoilByPart.gun.offsetPx', 'ent.recoilByPart["trooper-body"].offsetPx'),
                encoding="utf-8",
            )
            t_out = self._run_node(node_bin, t_harness)
            self.assertIn("WEBGL2_HTML_OK", t_out)

    def test_canvas2d_html_exporter_unified_5_moods_and_zero_webgl(self) -> None:
        node_bin = self._require_node()
        self.assertTrue(SAMPLE_VSVOX.is_file())

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            out_html = tmp_dir / "siege_mech_canvas2d.html"
            export_vsvox_single_html(SAMPLE_VSVOX, out_html, mode="canvas2d")
            html = out_html.read_text(encoding="utf-8")

            low_html = html.lower()
            for forbidden in ("webgl", "webgl2", "voxelglrenderer"):
                self.assertNotIn(forbidden, low_html, f"Canvas2D export must not contain '{forbidden}'")

            self.assertEqual(_extract_mood_options(html), list(EXPECTED_MOODS.keys()))

            scripts = SCRIPT_RE.findall(html)
            self.assertEqual(len(scripts), 1)
            js_raw = scripts[0]

            raw_js_path = tmp_dir / "exported_canvas2d.js"
            raw_js_path.write_text(js_raw, encoding="utf-8")
            chk = subprocess.run([node_bin, "--check", str(raw_js_path)], capture_output=True, text=True, timeout=20)
            self.assertEqual(chk.returncode, 0, f"node --check failed for canvas2d: {chk.stderr}")

            # Verify all 5 moods and "night" -> "cyber-night" alias at runtime
            harness_path = tmp_dir / "run_canvas2d_harness.js"
            harness = f"""
const assert = require("node:assert/strict");
const listeners = new Map();
function addL(t, type, fn) {{
  let m = listeners.get(t); if (!m) {{ m = new Map(); listeners.set(t, m); }}
  let a = m.get(type); if (!a) {{ a = []; m.set(type, a); }}
  a.push(fn);
}}
function remL(t, type, fn) {{
  const m = listeners.get(t); if (!m) return;
  const a = m.get(type); if (!a) return;
  const i = a.indexOf(fn); if (i >= 0) a.splice(i, 1);
}}
function countL(t) {{
  const m = listeners.get(t); if (!m) return 0;
  let n = 0; for (const a of m.values()) n += a.length; return n;
}}
const fakeCtx = {{
  fillStyle: "",
  imageSmoothingEnabled: false,
  globalCompositeOperation: "source-over",
  fillRect() {{}},
  drawImage() {{}},
  putImageData() {{}},
  save() {{}},
  restore() {{}},
  createRadialGradient() {{ return {{ addColorStop() {{}} }}; }},
}};
function makeEl(id) {{
  const cls = new Set();
  return {{
    id, value: "", textContent: "", innerHTML: "", width: 320, height: 240, clientWidth: 320, clientHeight: 240, style: {{}},
    classList: {{ toggle(c, f) {{ const on = f === undefined ? !cls.has(c) : Boolean(f); if (on) cls.add(c); else cls.delete(c); }} }},
    appendChild() {{}},
    setAttribute() {{}},
    getContext() {{ return fakeCtx; }},
    setPointerCapture() {{}},
    hasPointerCapture() {{ return false; }},
    releasePointerCapture() {{}},
    addEventListener(type, fn) {{ addL(this, type, fn); }},
    removeEventListener(type, fn) {{ remL(this, type, fn); }},
  }};
}}
const els = new Map([
  ["vx-canvas", makeEl("vx-canvas")],
  ["vx-clip", makeEl("vx-clip")],
  ["vx-mood", makeEl("vx-mood")],
  ["vx-light", makeEl("vx-light")],
  ["vx-meta", makeEl("vx-meta")],
]);
globalThis.ImageData = class ImageData {{ constructor(data, w, h) {{ this.data = data; this.width = w; this.height = h; }} }};
globalThis.document = {{
  body: makeEl("body"),
  getElementById(id) {{ return els.get(id) || null; }},
  createElement(tag) {{ return makeEl(tag); }},
}};
const rafs = [];
let seq = 1;
globalThis.requestAnimationFrame = (cb) => {{ const id = seq++; rafs.push({{ id, cb }}); return id; }};
globalThis.cancelAnimationFrame = (id) => {{ const i = rafs.findIndex((x) => x.id === id); if (i >= 0) rafs.splice(i, 1); }};
const win = {{
  devicePixelRatio: 1, innerWidth: 320, innerHeight: 240,
  addEventListener(type, fn) {{ addL(win, type, fn); }},
  removeEventListener(type, fn) {{ remL(win, type, fn); }},
}};
globalThis.window = win;

{js_raw}

assert.ok(win.VoxelViewer, "Canvas2D window.VoxelViewer missing");
for (const mood of {json.dumps(list(EXPECTED_MOODS.keys()))}) {{
  assert.equal(win.VoxelViewer.setMood(mood), mood);
  assert.equal(win.VoxelViewer.getMetrics().mood, mood);
}}
assert.equal(win.VoxelViewer.setMood("night"), "cyber-night");
assert.equal(win.VoxelViewer.getMetrics().mood, "cyber-night");
assert.equal(win.VoxelViewer.setMood("unknown-mood"), "noon");
win.VoxelViewer.dispose();
assert.equal(rafs.length, 0);
for (const t of [win, ...els.values()]) {{
  assert.equal(countL(t), 0, `Leaked listener on ${{t.id || "window"}}`);
}}
console.log("CANVAS2D_HTML_OK");
"""
            harness_path.write_text(harness, encoding="utf-8")
            out = self._run_node(node_bin, harness_path)
            self.assertIn("CANVAS2D_HTML_OK", out)

    def test_viewer3d_gl_unified_fx_lab_contracts(self) -> None:
        node_bin = self._require_node()
        self.assertTrue(VIEWER3D_GL_JS.is_file())

        chk = subprocess.run([node_bin, "--check", str(VIEWER3D_GL_JS)], capture_output=True, text=True, timeout=20)
        self.assertEqual(chk.returncode, 0, f"node --check failed on viewer3d_gl.js: {chk.stderr}")

        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = pathlib.Path(tmp)
            src = VIEWER3D_GL_JS.read_text(encoding="utf-8")
            # Redirect only the 2 ES imports to local mock modules in tmp_dir
            loader_stub = tmp_dir / "vsvox_loader_stub.mjs"
            loader_stub.write_text(
                """
export function createProceduralVsvoxAsset(kind) {
  return {
    canonicalDz: 1.0,
    parts: kind === "gunship"
      ? [{ id: "gunship_hull", gridSize: [8, 8, 8] }, { id: "gunship_rotor", gridSize: [12, 2, 2] }]
      : [{ id: "hull", gridSize: [16, 16, 10] }, { id: "turret", gridSize: [10, 10, 8], recoil: { enabled: true } }],
    clips: [],
  };
}
export async function loadVsvoxFromUrl(url) {
  return {
    url,
    canonicalDz: 1.0,
    parts: [
      { id: "legs", gridSize: [12, 12, 10], frameCount: 4 },
      { id: "torso", gridSize: [14, 14, 12], frameCount: 1 },
      { id: "gun", gridSize: [10, 4, 4], frameCount: 1, recoil: { enabled: true } },
    ],
    clips: [{ id: "walk", start: 0, count: 4, fps: 8, loop: true }],
  };
}
""",
                encoding="utf-8",
            )
            gl_stub = tmp_dir / "voxel_gl_runtime_stub.mjs"
            gl_stub.write_text(
                """
export const __captured = { frames: [], disposed: 0, registered: [] };
export class VoxelGLRenderer {
  constructor(canvas, opts) {
    this.canvas = canvas;
    this.opts = opts;
    this.ready = false;
    this._uploadedAssets = new Map();
    this.telemetry = { shadowFormat: "RG8" };
    this.atlasLRU = { getTelemetry: () => ({ hitRate: 1.0, pageSuperBlocks: [new Array(16).fill(0)] }) };
  }
  async init() { this.ready = true; }
  registerAsset(id, dec) {
    this._uploadedAssets.set(id, { asset: dec });
    __captured.registered.push(id);
  }
  renderFrame(call) {
    __captured.frames.push(call);
    return {
      drawCallsTotal: 1,
      drawCallsImpostor: 1,
      drawCallsRayMarch: 0,
      drawCallsShadow: 0,
      partsImpostor: 1,
      partsRayMarch: 0,
      partsHandbackSlew: 0,
      avgEase: 0,
      artRes: [320, 180],
    };
  }
  captureOfflineImpostorSnapshot() { return []; }
  dispose() { __captured.disposed += 1; this.ready = false; }
}
""",
                encoding="utf-8",
            )

            rewritten = (
                src.replace('"/runtime/vsvox_loader.js?v=281"', '"./vsvox_loader_stub.mjs"')
                .replace('"/runtime/voxel_gl_runtime.js?v=281"', '"./voxel_gl_runtime_stub.mjs"')
            )
            self.assertIn("./vsvox_loader_stub.mjs", rewritten)
            self.assertIn("./voxel_gl_runtime_stub.mjs", rewritten)
            patched_gl = tmp_dir / "viewer3d_gl_under_test.mjs"
            patched_gl.write_text(rewritten, encoding="utf-8")

            test_mjs = tmp_dir / "run_viewer3d_gl_test.mjs"
            test_mjs.write_text(
                f"""
import assert from "node:assert/strict";

const EXPECTED_MOODS = {json.dumps(EXPECTED_MOODS)};

const listenerMap = new Map();
function addL(t, type, fn) {{
  let m = listenerMap.get(t); if (!m) {{ m = new Map(); listenerMap.set(t, m); }}
  let a = m.get(type); if (!a) {{ a = []; m.set(type, a); }}
  a.push(fn);
}}
function remL(t, type, fn) {{
  const m = listenerMap.get(t); if (!m) return;
  const a = m.get(type); if (!a) return;
  const i = a.indexOf(fn); if (i >= 0) a.splice(i, 1);
}}
function dispatch(t, type, ev) {{
  const m = listenerMap.get(t);
  const a = m ? (m.get(type) || []).slice() : [];
  for (const fn of a) fn(ev);
}}
function countL(t, type) {{
  const m = listenerMap.get(t);
  if (!m) return 0;
  if (type) return (m.get(type) || []).length;
  let n = 0; for (const a of m.values()) n += a.length; return n;
}}

const idRegistry = new Map();
function makeEl(tag = "div") {{
  const el = {{
    tagName: tag.toUpperCase(),
    id: "",
    hidden: false,
    value: "0",
    min: "0",
    max: "1",
    textContent: "",
    width: 640,
    height: 360,
    children: [],
    style: {{}},
    _innerHTML: "",
    get innerHTML() {{ return el._innerHTML; }},
    set innerHTML(html) {{
      el._innerHTML = String(html);
      const re = /id="([^"]+)"/g;
      let match;
      while ((match = re.exec(el._innerHTML)) !== null) {{
        if (!idRegistry.has(match[1])) {{
          const child = makeEl("control");
          child.id = match[1];
          idRegistry.set(match[1], child);
        }}
      }}
    }},
    appendChild(child) {{
      el.children.push(child);
      if (child && child.id) idRegistry.set(child.id, child);
      return child;
    }},
    querySelector(sel) {{
      if (sel.startsWith("#")) return idRegistry.get(sel.slice(1)) || null;
      return null;
    }},
    getBoundingClientRect() {{ return {{ left: 0, top: 0, width: 640, height: 360 }}; }},
    setPointerCapture() {{}},
    addEventListener(type, fn) {{ addL(el, type, fn); }},
    removeEventListener(type, fn) {{ remL(el, type, fn); }},
  }};
  return el;
}}

globalThis.document = {{
  createElement(tag) {{ return makeEl(tag); }},
}};
const rafs = [];
let seq = 1;
globalThis.requestAnimationFrame = (cb) => {{ const id = seq++; rafs.push({{ id, cb }}); return id; }};
globalThis.cancelAnimationFrame = (id) => {{ const i = rafs.findIndex((x) => x.id === id); if (i >= 0) rafs.splice(i, 1); }};

const win = {{
  devicePixelRatio: 1,
  addEventListener(type, fn) {{ addL(win, type, fn); }},
  removeEventListener(type, fn) {{ remL(win, type, fn); }},
}};
globalThis.window = win;

const {{ __captured }} = await import("./voxel_gl_runtime_stub.mjs");
const {{ VoxelPathBStudioController }} = await import("./viewer3d_gl_under_test.mjs");

const wrap = makeEl("div");
const ctrl = new VoxelPathBStudioController(wrap);
const foreignApi = {{ tag: "foreign" }};
win.VoxelViewer = foreignApi;

// Inactive controller must not overwrite foreign API
await ctrl.setActive(false);
assert.equal(win.VoxelViewer, foreignApi);
assert.equal(countL(win, "message"), 0);

// Activate twice -> message listener deduped
await ctrl.setActive(true);
const api = win.VoxelViewer;
assert.notEqual(api, foreignApi);
await ctrl.setActive(true);
assert.equal(countL(win, "message"), 1, "message listener must be deduped");

await ctrl.setVsvoxUrl("/api/vsvox/test_token");
const frames = __captured.frames;

// 1. All 5 unified moods + "night" alias + unknown fallback
for (const [mood, exp] of Object.entries(EXPECTED_MOODS)) {{
  assert.equal(api.setMood(mood), mood);
  const f = frames[frames.length - 1];
  assert.equal(f.lighting.hueShiftStrength, exp.hueShiftStrength, `${{mood}} hueShiftStrength`);
  assert.ok(f.lighting.hueShiftStrength > 0);
  assert.equal("groundTheme" in f.lighting, false, `${{mood}} groundTheme leaked into lighting`);
  assert.equal(f.options.groundTheme, exp.groundTheme, `${{mood}} options.groundTheme`);
  assert.equal(f.options.bloomStrength, exp.bloomStrength, `${{mood}} options.bloomStrength`);
  assert.equal("bloom" in f.options, false, `${{mood}} dead bloom flag present`);
}}
assert.equal(api.setMood("night"), "cyber-night");
assert.equal(api.setMood("unknown"), "studio");

// 2. Interactive Cursor PointLight on non-dragging pointermove
dispatch(ctrl.canvas, "pointermove", {{ clientX: 512, clientY: 90 }});
api.setPlaying(true);
let pl = frames[frames.length - 1].lighting.pointLights;
assert.equal(pl.length, 1);
assert.equal(pl[0].viewRelative, true);
assert.ok(Math.abs(pl[0].x - ((512 / 640 - 0.5) * 320)) < 1e-4);
const fLast = frames[frames.length - 1];
const expectedVrY = (pl[0].z * Math.cos(fLast.camera.elevRad) - ((0.5 - 90 / 360) * 180)) / Math.sin(fLast.camera.elevRad);
assert.ok(Math.abs(pl[0].y - expectedVrY) < 1e-4);

assert.equal(api.setCursorLight(false), false);
assert.deepEqual(frames[frames.length - 1].lighting.pointLights, []);

// 3. dustPreview tilt clamp <= 6.5 deg + ground bounce light at z=2.0
assert.equal(api.setDustPreview(true), true);
const maxAllowedRad = (6.5 * Math.PI) / 180 + 1e-6;
let maxTilt = 0;
let ts = 2000;
for (let i = 0; i < 200; i++) {{
  ts += 25;
  const item = rafs.pop();
  assert.ok(item, "Expected active RAF callback");
  item.cb(ts);
  const f = frames[frames.length - 1];
  const e = f.entities[0];
  const tilt = Math.hypot(e.pitchRad || 0, e.rollRad || 0);
  assert.ok(tilt <= maxAllowedRad, `dustPreview tilt exceeded 6.5 deg: ${{tilt * 180 / Math.PI}}`);
  if (tilt > maxTilt) maxTilt = tilt;
  const dustLights = f.lighting.pointLights.filter((l) => l.viewRelative === false && l.z === 2.0);
  assert.equal(dustLights.length, 1, "Expected ground dust bounce light at z=2.0");
}}
assert.ok(maxTilt > 0.01);
assert.equal(api.setDustPreview(false), false);
assert.equal(frames[frames.length - 1].entities[0].pitchRad, 0);
assert.equal(frames[frames.length - 1].entities[0].rollRad, 0);
assert.equal(frames[frames.length - 1].lighting.pointLights.length, 0);

// 4. triggerFire() drives recoilByPart & muzzleFlash
assert.equal(api.triggerFire(), true);
let fe = frames[frames.length - 1].entities[0];
assert.ok(fe.muzzleFlash > 0);
assert.ok(fe.recoilByPart && "gun" in fe.recoilByPart && fe.recoilByPart.gun.offsetPx > 0);

// 5. postMessage parity across all 7 commands
const replies = [];
const source = {{ postMessage(data) {{ replies.push(data); }} }};
const cmds = [
  {{ type: "voxel-viewer:command", requestId: "c1", action: "setClip", value: "walk" }},
  {{ type: "voxel-viewer:command", requestId: "c2", action: "seek", value: 0.2 }},
  {{ type: "voxel-viewer:command", requestId: "c3", action: "setMood", value: "dusk" }},
  {{ type: "voxel-viewer:command", requestId: "c4", action: "setPlaying", value: false }},
  {{ type: "voxel-viewer:command", requestId: "c5", action: "setCursorLight", value: true, x: 12, y: 6 }},
  {{ type: "voxel-viewer:command", requestId: "c6", action: "triggerFire" }},
  {{ type: "voxel-viewer:command", requestId: "c7", action: "setDustPreview", value: true }},
];
for (const [i, msg] of cmds.entries()) {{
  dispatch(win, "message", {{ data: msg, source }});
  assert.equal(replies.length, i + 1);
  assert.equal(replies[i].type, "voxel-viewer:state");
  assert.equal(replies[i].requestId, msg.requestId);
  assert.ok(typeof replies[i].metrics.paused === "boolean");
  assert.ok(typeof replies[i].metrics.dustPreview === "boolean");
  assert.ok(typeof replies[i].metrics.muzzleFlash === "number");
}}

// 6. Clean unbind on setActive(false)
await ctrl.setActive(false);
assert.equal(countL(win, "message"), 0);
assert.equal(win.VoxelViewer, undefined);

// 7. Foreign API guard when overwritten before setActive(false)
await ctrl.setActive(true);
win.VoxelViewer = foreignApi;
await ctrl.setActive(false);
assert.equal(win.VoxelViewer, foreignApi, "Must not clobber foreign window.VoxelViewer");
assert.equal(countL(win, "message"), 0);

// 8. dispose()
await ctrl.setActive(true);
const owned = win.VoxelViewer;
owned.dispose();
assert.equal(countL(win, "message"), 0);
assert.equal(win.VoxelViewer, undefined);
assert.ok(__captured.disposed >= 1);

console.log("VIEWER3D_GL_OK");
""",
                encoding="utf-8",
            )
            out = self._run_node(node_bin, test_mjs)
            self.assertIn("VIEWER3D_GL_OK", out)

    def test_frontend_sw_v281_atomic_cache_consistency_and_asgi_200(self) -> None:
        self.assertTrue(SW_JS.is_file())
        sw_text = SW_JS.read_text(encoding="utf-8")
        self.assertIn('const CACHE_NAME = "voxelstack-shell-v281";', sw_text)

        frontend_dir = ROOT / "frontend"
        stale_hits: list[str] = []
        for path in sorted(frontend_dir.rglob("*")):
            if not path.is_file() or path.suffix.lower() not in {".js", ".mjs", ".html", ".css", ".json", ".webmanifest"}:
                continue
            text = path.read_text(encoding="utf-8")
            if "v278" in text or "v=278" in text:
                stale_hits.append(str(path.relative_to(ROOT)))
        self.assertEqual(stale_hits, [], f"Found stale v278 references in: {stale_hits}")

        for rel in EXPECTED_V281_FILES:
            fpath = frontend_dir / rel
            self.assertTrue(fpath.is_file(), f"Missing expected frontend file: {fpath}")
            self.assertIn("?v=281", fpath.read_text(encoding="utf-8"), f"Expected ?v=281 in frontend/{rel}")

        m = SHELL_URLS_RE.search(sw_text)
        self.assertIsNotNone(m, "Could not parse SHELL_URLS from frontend/sw.js")
        shell_urls = json.loads(m.group(1))
        self.assertIsInstance(shell_urls, list)
        self.assertGreater(len(shell_urls), 0)

        async def _check_all() -> list[tuple[str, int, int]]:
            results: list[tuple[str, int, int]] = []
            for url in shell_urls:
                status, body = await _asgi_get(server.app, url)
                results.append((url, status, len(body)))
            return results

        results = asyncio.run(_check_all())
        failures = [r for r in results if r[1] != 200 or r[2] == 0]
        self.assertEqual(failures, [], f"SHELL_URLS ASGI failures: {failures}")


if __name__ == "__main__":
    unittest.main()
