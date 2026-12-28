"""Single-File Standalone HTML Exporter (`v1.5.3`) — Zero-CORS `file://` WebGL2 Interactive Viewer.

Bundles:
- The 10 required Oklab / easing / recoil / shadow symbols extracted dynamically by symbol name +
  brace balancing from `runtime/sprite_stack_runtime.js`.
- `runtime/voxel_atlas_lru.js`, `runtime/vsvox_loader.js`, `runtime/voxel_gl_runtime.js` (with imports
  and `export` keywords stripped) inside a single classic IIFE `<script>` (`0` CORS over `file://`).
- Embedded GLSL ES 3.00 shaders (`voxel_dda.glsl`, `voxel_impostor.glsl`, `voxel_post.glsl`).
- Embedded `.vsvox` binary payload (base64) + compact interactive HUD + `window.VoxelViewer`.
"""

from __future__ import annotations

import base64
import html as _html
import json
import os
import re
from pathlib import Path
from typing import Any

from .vsvox import decode_vsvox

STUDIO_ROOT = Path(__file__).resolve().parent.parent
RUNTIME_DIR = STUDIO_ROOT / "runtime"
SHADERS_DIR = RUNTIME_DIR / "shaders"

REQUIRED_RUNTIME_SYMBOLS: tuple[str, ...] = (
    "_OKLAB_LUT32_CACHE",
    "_OKLAB_LUT32_CACHE_MAX",
    "srgbByteToLinear",
    "toHexByte",
    "rgbToOklab",
    "parsePaletteHexColors",
    "buildOklabPaletteLut32",
    "easeInOutCubic",
    "evaluateRecoilCurve",
    "computeShadowThrowVector",
)

_IMPORT_RE = re.compile(r"(?m)^import\s+[\s\S]*?from\s+[\"'][^\"']+[\"'];?\s*\n?")
_EXPORT_RE = re.compile(r"(?m)^export\s+")


def _skip_string_or_comment(src: str, i: int) -> int:
    """If `src[i]` starts a JS string literal or comment, return index just past its end; else `i`."""
    n = len(src)
    ch = src[i]
    if ch in ("'", '"', "`"):
        quote = ch
        i += 1
        while i < n:
            c = src[i]
            if c == "\\":
                i += 2
                continue
            if c == quote:
                return i + 1
            i += 1
        return n
    if ch == "/" and i + 1 < n:
        nxt = src[i + 1]
        if nxt == "/":
            nl = src.find("\n", i + 2)
            return n if nl < 0 else nl + 1
        if nxt == "*":
            end = src.find("*/", i + 2)
            return n if end < 0 else end + 2
    return i


def extract_js_symbol(src: str, symbol: str) -> str:
    """Extract a top-level JS `const`/`let`/`var` or `function` declaration by symbol name + brace balancing."""
    pat_var = re.compile(rf"(?m)^(?:export\s+)?(?:const|let|var)\s+{re.escape(symbol)}\b")
    pat_fn = re.compile(rf"(?m)^(?:export\s+)?(?:async\s+)?function\s+{re.escape(symbol)}\s*\(")

    m_fn = pat_fn.search(src)
    if m_fn is not None:
        start = m_fn.start()
        i = m_fn.end()
        n = len(src)
        # Advance past parameter list (...) to opening '{'
        paren_depth = 1
        while i < n and paren_depth > 0:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            if src[i] == "(":
                paren_depth += 1
            elif src[i] == ")":
                paren_depth -= 1
            i += 1
        while i < n and src[i] != "{":
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            i += 1
        if i >= n or src[i] != "{":
            raise RuntimeError(f"Malformed function declaration for symbol '{symbol}'")
        brace_depth = 0
        while i < n:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            if src[i] == "{":
                brace_depth += 1
            elif src[i] == "}":
                brace_depth -= 1
                if brace_depth == 0:
                    return src[start : i + 1]
            i += 1
        raise RuntimeError(f"Unbalanced braces for function symbol '{symbol}'")

    m_var = pat_var.search(src)
    if m_var is not None:
        start = m_var.start()
        i = m_var.end()
        n = len(src)
        depth = 0
        while i < n:
            nxt_i = _skip_string_or_comment(src, i)
            if nxt_i != i:
                i = nxt_i
                continue
            ch = src[i]
            if ch in "({[":
                depth += 1
            elif ch in ")}]":
                depth = max(0, depth - 1)
            elif ch == ";" and depth == 0:
                return src[start : i + 1]
            elif ch == "\n" and depth == 0:
                # Handle semicolon-less ASI edge case cleanly if needed
                line_tail = src[start:i].rstrip()
                if line_tail.endswith(";"):
                    return line_tail
            i += 1
        return src[start:n].strip()

    raise RuntimeError(f"Required runtime symbol '{symbol}' not found in sprite_stack_runtime.js")


def _strip_es_module_syntax(src: str) -> str:
    no_imp = _IMPORT_RE.sub("", src)
    return _EXPORT_RE.sub("", no_imp)


def _escape_script_close(js_src: str) -> str:
    return js_src.replace("</", "<\\/")


def export_vsvox_single_html(
    vsvox_path: str | os.PathLike[str],
    out_html_path: str | os.PathLike[str],
    title: str | None = None,
) -> dict[str, Any]:
    """Bundle a `.vsvox` asset + WebGL2 runtime + GLSL shaders into one standalone `file://` HTML viewer."""
    vp = Path(vsvox_path).expanduser().resolve()
    if not vp.is_file():
        raise FileNotFoundError(f".vsvox file not found: {vp}")
    out_p = Path(out_html_path).expanduser().resolve()
    out_p.parent.mkdir(parents=True, exist_ok=True)

    raw_vsvox = vp.read_bytes()
    dec = decode_vsvox(raw_vsvox, build_gpu_grids=False)
    asset_id = vp.stem
    viewer_title = str(title or f"VoxelStack Viewer — {asset_id}")

    # 1. Extract the 10 required symbols from sprite_stack_runtime.js & strip `export ` on every chunk
    ssr_src = (RUNTIME_DIR / "sprite_stack_runtime.js").read_text(encoding="utf-8")
    extracted_chunks: list[str] = []
    for sym in REQUIRED_RUNTIME_SYMBOLS:
        chunk = extract_js_symbol(ssr_src, sym)
        extracted_chunks.append(_EXPORT_RE.sub("", chunk))
    ssr_bundle = "\n\n".join(extracted_chunks)

    # 2. Load & strip ES module syntax from the 3 Path B JS runtime files
    lru_bundle = _strip_es_module_syntax((RUNTIME_DIR / "voxel_atlas_lru.js").read_text(encoding="utf-8"))
    loader_bundle = _strip_es_module_syntax((RUNTIME_DIR / "vsvox_loader.js").read_text(encoding="utf-8"))
    gl_bundle = _strip_es_module_syntax((RUNTIME_DIR / "voxel_gl_runtime.js").read_text(encoding="utf-8"))

    # 3. Embed the 3 GLSL shaders + .vsvox base64
    shader_map = {
        "dda": (SHADERS_DIR / "voxel_dda.glsl").read_text(encoding="utf-8"),
        "impostor": (SHADERS_DIR / "voxel_impostor.glsl").read_text(encoding="utf-8"),
        "post": (SHADERS_DIR / "voxel_post.glsl").read_text(encoding="utf-8"),
    }
    vsvox_b64 = base64.b64encode(raw_vsvox).decode("ascii")
    can_w, can_d, can_h = dec.get("canonical_size", (16, 16, 16))
    can_dz = float(dec.get("canonical_dz", 1.0))
    light_z = round(max(6.0, float(can_h) * can_dz * 0.55), 3)
    default_elev_deg = float(dec.get("default_elev_deg", 42.8))

    viewer_bootstrap = f"""
// --- Embedded Asset & Interactive WebGL2 Viewer Bootstrap ---
const __VS_ASSET_ID = {json.dumps(asset_id)};
const __VS_VSVOX_B64 = {json.dumps(vsvox_b64)};
const __VS_SHADERS = {json.dumps(shader_map)};
const __VS_DEFAULT_ELEV_DEG = {default_elev_deg:.4f};
const __VS_CURSOR_LIGHT_Z = {light_z:.3f};

const MOODS = {{
  noon: {{ sunAzDeg: 315, sunElevDeg: 52, sunColor: [1.0, 0.96, 0.88], ambientColor: [0.34, 0.38, 0.45], shadowStrength: 0.58, groundTheme: 0 }},
  dusk: {{ sunAzDeg: 245, sunElevDeg: 30, sunColor: [1.0, 0.62, 0.34], ambientColor: [0.22, 0.21, 0.34], shadowStrength: 0.65, groundTheme: 2 }},
  "cyber-night": {{ sunAzDeg: 215, sunElevDeg: 40, sunColor: [0.22, 0.32, 0.52], ambientColor: [0.10, 0.14, 0.23], shadowStrength: 0.42, groundTheme: 3 }}
}};

function _decodeB64ToBytes(b64) {{
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}}

(async function bootVoxelViewer() {{
  const canvas = document.getElementById("vx-canvas");
  const clipSel = document.getElementById("vx-clip");
  const moodSel = document.getElementById("vx-mood");
  const lightBtn = document.getElementById("vx-light");
  const metaEl = document.getElementById("vx-meta");
  const state = {{
    assetId: __VS_ASSET_ID,
    clips: [],
    activeClip: "default",
    clipTime: 0,
    paused: false,
    mood: "noon",
    camYawRad: 0.785398,
    elevRad: (__VS_DEFAULT_ELEV_DEG * Math.PI) / 180,
    pixelScale: 2,
    cursorLight: true,
    pointerActive: false,
    sx: 0,
    syUp: 0,
    partCount: 0,
    fps: 0,
    dragging: false,
    lastX: 0,
    lastY: 0,
  }};

  const renderer = new VoxelGLRenderer(canvas, {{ maxBakeCellsPerFrame: 12, maxBakeMsPerFrame: 2.0 }});
  await renderer.init({{
    dda: __VS_SHADERS.dda,
    impostor: __VS_SHADERS.impostor,
    post: __VS_SHADERS.post,
  }});

  const bytes = _decodeB64ToBytes(__VS_VSVOX_B64);
  const decoded = await decodeVsvox(bytes);
  renderer.registerAsset(state.assetId, decoded);
  state.partCount = Array.isArray(decoded.parts) ? decoded.parts.length : 0;

  const rawClips = Array.isArray(decoded.clips) && decoded.clips.length > 0
    ? decoded.clips.map((c) => String(c.id || "default"))
    : ["default"];
  state.clips = rawClips;
  state.activeClip = rawClips[0];
  clipSel.innerHTML = "";
  for (const cid of rawClips) {{
    const opt = document.createElement("option");
    opt.value = cid;
    opt.textContent = cid;
    clipSel.appendChild(opt);
  }}
  clipSel.value = state.activeClip;

  function resizeCanvas() {{
    const dpr = Math.max(1, Math.min(2, window.devicePixelRatio || 1));
    const w = Math.max(128, Math.floor((canvas.clientWidth || window.innerWidth) * dpr));
    const h = Math.max(128, Math.floor((canvas.clientHeight || window.innerHeight) * dpr));
    if (canvas.width !== w || canvas.height !== h) {{
      canvas.width = w;
      canvas.height = h;
    }}
  }}
  window.addEventListener("resize", resizeCanvas);
  resizeCanvas();

  function renderOnce(dtSec) {{
    resizeCanvas();
    const moodCfg = MOODS[state.mood] || MOODS.noon;
    const pointLights = [];
    if (state.cursorLight) {{
      const sinE = Math.max(0.15, Math.sin(state.elevRad));
      const cosE = Math.cos(state.elevRad);
      const z_light = __VS_CURSOR_LIGHT_Z;
      const sx = state.pointerActive ? state.sx : 14.0;
      const syUp = state.pointerActive ? state.syUp : 6.0;
      const vrY = (z_light * cosE - syUp) / sinE;
      pointLights.push({{
        x: sx,
        y: vrY,
        z: z_light,
        radius: 110,
        r: 1.0,
        g: 0.78,
        b: 0.42,
        intensity: state.mood === "cyber-night" ? 2.1 : 1.35,
        viewRelative: true,
      }});
    }}
    renderer.renderFrame({{
      entities: [{{
        id: state.assetId,
        assetId: state.assetId,
        x: 0,
        y: 0,
        z: 0,
        yawRad: 0,
        pitchRad: 0,
        rollRad: 0,
        clip: state.activeClip,
        clipTime: state.clipTime,
        useTeam: true,
        teamRgb: [0.18, 0.77, 0.84],
      }}],
      camera: {{
        centerX: 0,
        centerY: 0,
        yawRad: state.camYawRad,
        elevRad: state.elevRad,
        pixelScale: state.pixelScale,
      }},
      lighting: {{
        sunAzDeg: moodCfg.sunAzDeg,
        sunElevDeg: moodCfg.sunElevDeg,
        sunColor: moodCfg.sunColor,
        ambientColor: moodCfg.ambientColor,
        shadowStrength: moodCfg.shadowStrength,
        groundTheme: moodCfg.groundTheme,
        hueShiftStrength: state.mood === "cyber-night" ? 0.35 : 0.18,
        pointLights,
      }},
      options: {{
        shadows: true,
        outlineMode: 1,
        bloom: state.mood === "cyber-night",
      }},
      dtSec: Math.max(0.001, dtSec || 0.016),
    }});
  }}

  window.VoxelViewer = {{
    setClip(clipId) {{
      const target = String(clipId || "default");
      if (state.clips.includes(target)) {{
        state.activeClip = target;
        state.clipTime = 0;
        state.paused = false;
        clipSel.value = target;
        renderOnce(0.016);
        return true;
      }}
      return false;
    }},
    seek(timeSec) {{
      state.clipTime = Math.max(0, Number(timeSec) || 0);
      state.paused = true;
      renderOnce(0.016);
      return state.clipTime;
    }},
    setMood(moodName) {{
      const key = String(moodName || "noon").toLowerCase();
      state.mood = MOODS[key] ? key : "noon";
      moodSel.value = state.mood;
      renderOnce(0.016);
      return state.mood;
    }},
    getMetrics() {{
      return {{
        assetId: state.assetId,
        clips: state.clips.slice(),
        activeClip: state.activeClip,
        clipTime: Number(state.clipTime.toFixed(4)),
        mood: state.mood,
        partCount: state.partCount,
        fps: Math.round(state.fps),
        cursorLight: state.cursorLight,
      }};
    }},
  }};

  window.addEventListener("message", (ev) => {{
    const msg = ev && ev.data;
    if (!msg || msg.type !== "voxel-viewer:command") return;
    if (msg.action === "setClip") window.VoxelViewer.setClip(msg.value);
    else if (msg.action === "seek") window.VoxelViewer.seek(msg.value);
    else if (msg.action === "setMood") window.VoxelViewer.setMood(msg.value);
    else if (msg.action === "setCursorLight") {{
      state.cursorLight = Boolean(msg.value);
      lightBtn.classList.toggle("on", state.cursorLight);
      lightBtn.textContent = state.cursorLight ? "Cursor Light: ON" : "Cursor Light: OFF";
      renderOnce(0.016);
    }}
    if (ev.source && typeof ev.source.postMessage === "function") {{
      ev.source.postMessage({{ type: "voxel-viewer:state", requestId: msg.requestId || null, metrics: window.VoxelViewer.getMetrics() }}, "*");
    }}
  }});

  clipSel.addEventListener("change", (e) => window.VoxelViewer.setClip(e.target.value));
  moodSel.addEventListener("change", (e) => window.VoxelViewer.setMood(e.target.value));
  lightBtn.addEventListener("click", () => {{
    state.cursorLight = !state.cursorLight;
    lightBtn.classList.toggle("on", state.cursorLight);
    lightBtn.textContent = state.cursorLight ? "Cursor Light: ON" : "Cursor Light: OFF";
  }});

  canvas.addEventListener("pointerdown", (e) => {{
    state.dragging = true;
    state.lastX = e.clientX;
    state.lastY = e.clientY;
    canvas.setPointerCapture(e.pointerId);
  }});
  canvas.addEventListener("pointermove", (e) => {{
    const rect = canvas.getBoundingClientRect();
    const artW = Math.max(32, Math.ceil(canvas.width / state.pixelScale));
    const artH = Math.max(32, Math.ceil(canvas.height / state.pixelScale));
    state.pointerActive = true;
    state.sx = ((e.clientX - rect.left) / Math.max(1, rect.width) - 0.5) * artW;
    state.syUp = (0.5 - (e.clientY - rect.top) / Math.max(1, rect.height)) * artH;
    if (state.dragging) {{
      state.camYawRad += (e.clientX - state.lastX) * 0.012;
      state.elevRad = Math.max(0.30, Math.min(1.42, state.elevRad + (e.clientY - state.lastY) * 0.008));
      state.lastX = e.clientX;
      state.lastY = e.clientY;
    }}
  }});
  canvas.addEventListener("pointerup", () => {{ state.dragging = false; }});
  canvas.addEventListener("wheel", (e) => {{
    e.preventDefault();
    state.pixelScale = Math.max(1, Math.min(6, state.pixelScale + (e.deltaY < 0 ? 1 : -1)));
  }}, {{ passive: false }});

  let prevMs = performance.now();
  let fpsAccum = 0;
  let fpsFrames = 0;
  function tick(nowMs) {{
    const dt = Math.min(0.1, Math.max(0.001, (nowMs - prevMs) * 0.001));
    prevMs = nowMs;
    if (!state.paused) state.clipTime += dt;
    fpsAccum += dt;
    fpsFrames += 1;
    if (fpsAccum >= 0.4) {{
      state.fps = fpsFrames / fpsAccum;
      fpsAccum = 0;
      fpsFrames = 0;
      metaEl.textContent = `${{state.partCount}} parts · ${{Math.round(state.fps)}} fps · ${{state.pixelScale}}x`;
    }}
    renderOnce(dt);
    requestAnimationFrame(tick);
  }}
  renderOnce(0.016);
  requestAnimationFrame(tick);
}})();
"""

    combined_script = "\n\n".join(
        [
            ssr_bundle,
            lru_bundle,
            loader_bundle,
            gl_bundle,
            viewer_bootstrap,
        ]
    )
    safe_script = _escape_script_close(combined_script)
    safe_title = _html.escape(viewer_title, quote=True)

    html_doc = f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{safe_title}</title>
  <style>
    :root {{ --bg:#0d1016; --panel:rgba(15,20,28,0.88); --border:#2b3442; --cyan:#38e8ff; --amber:#f59e0b; --ink:#edf2f7; }}
    * {{ box-sizing:border-box; }}
    html,body {{ margin:0; padding:0; width:100%; height:100%; overflow:hidden; background:var(--bg); color:var(--ink); font-family:system-ui,-apple-system,sans-serif; font-size:12px; }}
    #vx-canvas {{ width:100%; height:100%; display:block; cursor:grab; image-rendering:pixelated; }}
    #vx-hud {{ position:fixed; top:10px; left:10px; right:10px; display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:8px; pointer-events:none; }}
    .vx-bar {{ pointer-events:auto; display:flex; flex-wrap:wrap; align-items:center; gap:8px; background:var(--panel); border:1px solid var(--border); border-radius:8px; padding:6px 10px; backdrop-filter:blur(6px); }}
    .vx-badge {{ background:var(--amber); color:#0b0f14; font-weight:700; padding:2px 6px; border-radius:4px; font-size:11px; }}
    select,button {{ background:#1e293b; color:var(--ink); border:1px solid #3b4656; border-radius:5px; padding:4px 8px; font-size:11px; cursor:pointer; }}
    button.on {{ border-color:var(--cyan); color:var(--cyan); background:rgba(56,232,255,0.12); }}
    #vx-meta {{ color:#94a3b8; font-family:ui-monospace,Consolas,monospace; font-size:11px; }}
  </style>
</head>
<body>
  <canvas id="vx-canvas"></canvas>
  <div id="vx-hud">
    <div class="vx-bar">
      <span class="vx-badge">VSVX</span>
      <strong>{_html.escape(asset_id)}</strong>
      <span id="vx-meta">{len(dec.get("parts") or [])} parts · drag=orbit · wheel=zoom</span>
    </div>
    <div class="vx-bar">
      <label>Clip <select id="vx-clip"></select></label>
      <label>Mood <select id="vx-mood">
        <option value="noon" selected>Noon</option>
        <option value="dusk">Dusk</option>
        <option value="cyber-night">Cyber-Night</option>
      </select></label>
      <button id="vx-light" class="on">Cursor Light: ON</button>
    </div>
  </div>
  <script>
(function() {{
{safe_script}
}})();
  </script>
</body>
</html>
"""
    out_p.write_text(html_doc, encoding="utf-8")
    return {
        "file": str(out_p),
        "bytes": out_p.stat().st_size,
        "asset_id": asset_id,
        "parts": len(dec.get("parts") or []),
        "clips": [str(c.get("id", "default")) for c in (dec.get("clips") or [])],
    }
