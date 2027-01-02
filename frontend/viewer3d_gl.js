/**
 * VoxelStack Studio v1.0 — Path B WebGL2 Studio Viewport & 6-DOF Diagnostic Lab
 *
 * Mounts inside `#vp-canvas-wrap` when the user switches from Path A (Canvas2D Z-Stack)
 * to Path B (WebGL2 Hybrid Impostor + 6-DOF 3D SDF Ray-March).
 *
 * Features:
 * - Loads live `.vsvox` binary from `/api/vsvox/{build_token}` (or procedural fallback)
 * - 6-DOF Slope/Suspension/Barrel-Elevation test gizmo + Damped Spring Hysteresis tester
 * - Tiberian Worlds telemetry overlay (Cyan RM / Yellow Handback Slew / Amber Impostor,
 *   Ease 0-100% bar, Draw Calls, 2048^2 Bucketed LRU Super-Block Heatmap, RG/Depth/EntityID inspect)
 * - Bit-exact GPU Offline Snapshot (2xRGBA8 PNG) downloader
 */

import { createProceduralVsvoxAsset, loadVsvoxFromUrl } from "/runtime/vsvox_loader.js?v=285";
import { VoxelGLRenderer } from "/runtime/voxel_gl_runtime.js?v=285";

const TOD_PRESETS = {
  studio: { sunAzDeg: 315, sunElevDeg: 52, sunColor: [1.0, 0.98, 0.94], ambientColor: [0.36, 0.38, 0.43], shadowStrength: 0.55, hueShiftStrength: 0.18, bloomStrength: 0.35, groundTheme: 0 },
  noon: { sunAzDeg: 315, sunElevDeg: 56, sunColor: [1.0, 0.97, 0.90], ambientColor: [0.36, 0.40, 0.48], shadowStrength: 0.58, hueShiftStrength: 0.24, bloomStrength: 0.28, groundTheme: 2 },
  dusk: { sunAzDeg: 245, sunElevDeg: 30, sunColor: [1.0, 0.62, 0.34], ambientColor: [0.22, 0.21, 0.34], shadowStrength: 0.65, hueShiftStrength: 0.32, bloomStrength: 0.55, groundTheme: 2 },
  "desert-haze": { sunAzDeg: 305, sunElevDeg: 48, sunColor: [1.0, 0.92, 0.76], ambientColor: [0.38, 0.33, 0.28], shadowStrength: 0.56, hueShiftStrength: 0.36, bloomStrength: 0.32, groundTheme: 1 },
  "cyber-night": { sunAzDeg: 215, sunElevDeg: 40, sunColor: [0.22, 0.32, 0.52], ambientColor: [0.10, 0.14, 0.23], shadowStrength: 0.42, hueShiftStrength: 0.42, bloomStrength: 0.85, groundTheme: 3 },
};

const VIEW_MODES = ["final", "sprite_stack", "normals", "volume_ao", "wipe"];
const PRESENTER_MODES = ["nearest", "sharp_bilinear", "integer", "crt_subtle"];
const VFX_PRESET_NAMES = [
  "armor_hit_spark", "artillery_explosion", "blood_splat", "building_collapse_dust",
  "cannon_muzzle", "chain_lightning", "coin_pickup", "ember_drift",
  "emp_pulse", "fire_torch", "frost_nova", "heal_aura",
  "laser_beam", "lava_bubble", "leaf_gust", "level_up_burst",
  "melee_slash", "poison_cloud", "portal_vortex", "rain_splashes",
  "shadow_dash", "shield_break", "steam_vent", "water_impact",
];
const VFX_RAMP_NAMES = [
  "fire", "ember", "lava", "smoke", "dust",
  "ice", "water", "electric", "volt", "poison",
  "holy", "heal", "arcane", "shadow", "blood",
  "earth", "stone", "gold", "leaf", "neon",
  "cyber", "plasma", "frost", "acid", "steam",
];

function resolveMoodKey(moodName) {
  const raw = String(moodName || "studio").toLowerCase();
  const key = raw === "night" ? "cyber-night" : raw;
  return Object.prototype.hasOwnProperty.call(TOD_PRESETS, key) ? key : "studio";
}

function resolveViewModeKey(mode) {
  const s = String(mode ?? "final").trim().toLowerCase().replace(/-/g, "_");
  if (s === "1" || s === "stack" || s === "sprite_stack") return "sprite_stack";
  if (s === "2" || s === "normal" || s === "normals") return "normals";
  if (s === "3" || s === "ao" || s === "volume_ao") return "volume_ao";
  if (s === "4" || s === "diagonal_wipe" || s === "wipe") return "wipe";
  return "final";
}

function resolvePresenterModeKey(mode) {
  const s = String(mode ?? "nearest").trim().toLowerCase().replace(/-/g, "_");
  if (s === "1" || s === "sharp_bilinear") return "sharp_bilinear";
  if (s === "2" || s === "integer") return "integer";
  if (s === "3" || s === "crt_subtle") return "crt_subtle";
  return "nearest";
}

export class VoxelPathBStudioController {
  constructor(wrapEl) {
    this.wrapEl = wrapEl;
    this.active = false;
    this.renderer = null;
    this.assetId = "studio_asset";
    this.currentVsvoxUrl = null;
    this._raf = 0;
    this._lastTs = 0;
    this._animT = 0;
    this._fps = 0;
    this._lastDustTiltDeg = 0;
    this._lastTelemetryTs = 0;
    this._domCleanups = [];
    this._vfxModPromise = null;
    this._vfxMod = null;
    this._vfxPlayer = null;
    this._vfxPlaySeq = 0;

    this.state = {
      camYawRad: 0.6,
      elevRad: (42.8 * Math.PI) / 180,
      pixelScale: 2,
      isTurning: false,
      slopePitchDeg: 0,
      slopeRollDeg: 0,
      barrelPitchDeg: 0,
      springMode: "off", // "off" | "micro" (±0.20° hysteresis check) | "heavy" (±12° suspension)
      recoilT: 0,
      muzzleFlash: 0,
      tod: "studio",
      debugTint: false,
      inspectMode: 0, // 0=final, 1=shadow_rg, 2=depth, 3=entity_id
      viewMode: "final",
      wipeOffset: 0,
      depthBuckets: false,
      presenterMode: "nearest",
      clipZOffset: 0,
      shearX: 0,
      shearY: 0,
      curvedSoftInk: false,
      outlineMode: 1,
      cutawayZ: -1,
      restackSpacing: 1.0,
      autoOrbit: false,
      flyGunship: false,
      teamPreset: 0, // 0=off, 1=cyan, 2=red, 3=gold
      cursorLight: true,
      cursorLightColor: null,
      cursorLightIntensity: null,
      pointerActive: false,
      cursorSx: 0,
      cursorSyUp: 0,
      dustPreview: false,
      activeClip: "",
      clipPlaying: true,
      clipTime: 0,
      manualFrameIdx: null,
      maxFrames: 1,
    };
    this._activeDec = null;

    this._voxelViewerApi = this._createVoxelViewerApi();
    this._onWindowMessage = (ev) => {
      const msg = ev && ev.data;
      if (!msg || msg.type !== "voxel-viewer:command") return;
      if (msg.action === "setClip") this._voxelViewerApi.setClip(msg.value);
      else if (msg.action === "seek") this._voxelViewerApi.seek(msg.value);
      else if (msg.action === "setMood") this._voxelViewerApi.setMood(msg.value);
      else if (msg.action === "setPlaying") this._voxelViewerApi.setPlaying(msg.value);
      else if (msg.action === "setCursorLight") this._voxelViewerApi.setCursorLight(msg.value, msg.x, msg.y, msg.color, msg.intensity);
      else if (msg.action === "triggerFire") this._voxelViewerApi.triggerFire();
      else if (msg.action === "setDustPreview") this._voxelViewerApi.setDustPreview(msg.value);
      else if (msg.action === "setViewMode") this._voxelViewerApi.setViewMode(msg.value);
      else if (msg.action === "setDepthBuckets") this._voxelViewerApi.setDepthBuckets(msg.value);
      else if (msg.action === "setPresenterMode") this._voxelViewerApi.setPresenterMode(msg.value);
      else if (msg.action === "setDeformPreview") this._voxelViewerApi.setDeformPreview(msg.value);
      if (ev.source && typeof ev.source.postMessage === "function") {
        ev.source.postMessage({ type: "voxel-viewer:state", requestId: msg.requestId || null, metrics: this._voxelViewerApi.getMetrics() }, "*");
      }
    };

    this._buildDom();
  }

  _buildDom() {
    const root = document.createElement("div");
    root.id = "vp-pathb-root";
    root.hidden = true;
    root.style.cssText =
      "position:absolute;inset:0;z-index:12;display:flex;flex-direction:column;background:#0f1216;overflow:hidden;";

    const canvas = document.createElement("canvas");
    canvas.id = "vp-pathb-canvas";
    canvas.style.cssText = "width:100%;height:100%;display:block;cursor:grab;image-rendering:pixelated;";
    root.appendChild(canvas);

    const vfxOverlay = document.createElement("canvas");
    vfxOverlay.id = "pb-vfx-overlay";
    vfxOverlay.style.cssText =
      "position:absolute;inset:0;width:100%;height:100%;pointer-events:none;image-rendering:pixelated;";
    root.appendChild(vfxOverlay);

    // Compact Tiberian Worlds Telemetry + 6-DOF Controls HUD
    const hud = document.createElement("div");
    hud.id = "vp-pathb-hud";
    hud.dir = "ltr";
    hud.style.cssText =
      "position:absolute;top:8px;left:8px;right:8px;pointer-events:none;display:flex;justify-content:space-between;align-items:flex-start;gap:8px;font-family:var(--font-mono,monospace);font-size:11px;color:#e2e8f0;";

    hud.innerHTML = `
      <div style="pointer-events:auto;background:rgba(15,18,24,0.88);border:1px solid #2b3442;border-radius:6px;padding:7px 9px;min-width:235px;backdrop-filter:blur(6px);">
        <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;margin-bottom:5px;">
          <strong style="color:#38e8ff;font-size:11px;">PATH B · WebGL2 HYBRID</strong>
          <span id="pb-shadow-fmt" style="background:#1e293b;padding:1px 5px;border-radius:3px;color:#f5a623;">RG8</span>
        </div>
        <div id="pb-stats-line1" style="color:#cbd5e1;">DC: 0 (Imp 0 / RM 0 / Shd 0)</div>
        <div id="pb-stats-line2" style="color:#94a3b8;margin-top:2px;">Parts: 0 | LRU Hit: 100% | Slabs: 0</div>
        <div style="margin-top:5px;display:flex;align-items:center;gap:6px;">
          <span style="color:#94a3b8;font-size:10px;">Ease</span>
          <div style="flex:1;height:6px;background:#1e293b;border-radius:3px;overflow:hidden;">
            <div id="pb-ease-bar" style="width:0%;height:100%;background:linear-gradient(90deg,#f5a623,#38e8ff);transition:width 40ms linear;"></div>
          </div>
          <span id="pb-ease-pct" style="min-width:30px;text-align:right;font-size:10px;">0%</span>
        </div>
        <div id="pb-slab-map" style="margin-top:6px;display:grid;grid-template-columns:repeat(8,1fr);gap:2px;" title="2048² LRU Bucketed Super-Blocks (16×512²)"></div>
        <div id="pb-dust-badge" hidden style="margin-top:5px;color:#fbbf24;font-size:10px;">Dust/Tilt OPRT-8: 0.0° / 6.5°</div>
      </div>

      <div style="pointer-events:auto;background:rgba(15,18,24,0.90);border:1px solid #2b3442;border-radius:6px;padding:8px 10px;width:248px;display:flex;flex-direction:column;gap:6px;backdrop-filter:blur(6px);">
        <div style="display:flex;justify-content:space-between;align-items:center;">
          <strong style="color:#e59b32;font-size:11px;">6-DOF &amp; Debug Lab</strong>
          <button id="pb-btn-snap" type="button" style="background:#1e293b;border:1px solid #3b4656;color:#e2e8f0;border-radius:4px;padding:2px 6px;font-size:10px;cursor:pointer;">Snapshot 2×RGBA8</button>
        </div>
        <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
          <span>Pitch</span>
          <input id="pb-pitch" type="range" min="-30" max="30" step="0.5" value="0" style="flex:1;" />
          <span id="pb-pitch-v" style="min-width:34px;text-align:right;">0°</span>
        </label>
        <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
          <span>Roll</span>
          <input id="pb-roll" type="range" min="-30" max="30" step="0.5" value="0" style="flex:1;" />
          <span id="pb-roll-v" style="min-width:34px;text-align:right;">0°</span>
        </label>
        <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
          <span>Cut Z</span>
          <input id="pb-cutz" type="range" min="-1" max="64" step="1" value="-1" style="flex:1;" />
          <span id="pb-cutz-v" style="min-width:34px;text-align:right;">Off</span>
        </label>
        <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
          <span>Re-stack</span>
          <input id="pb-restack" type="range" min="0.1" max="1" step="0.05" value="1" style="flex:1;" />
          <span id="pb-restack-v" style="min-width:34px;text-align:right;">1.00</span>
        </label>
        <div style="display:flex;gap:4px;flex-wrap:wrap;">
          <select id="pb-tod" style="flex:1;background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10.5px;">
            <option value="studio">Studio</option>
            <option value="noon">Noon</option>
            <option value="dusk">Dusk</option>
            <option value="desert-haze">Desert-Haze</option>
            <option value="cyber-night">Cyber-Night</option>
          </select>
          <select id="pb-inspect" style="flex:1;background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10.5px;">
            <option value="0">Final</option>
            <option value="1">RG Shadow</option>
            <option value="2">Depth</option>
            <option value="3">EntityID</option>
          </select>
        </div>
        <div style="display:flex;gap:4px;flex-wrap:wrap;">
          <button id="pb-btn-tint" type="button" style="flex:1;background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Tint: Off</button>
          <button id="pb-btn-spring" type="button" style="flex:1;background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Spring: Off</button>
          <button id="pb-btn-orbit" type="button" style="flex:1;background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Orbit</button>
          <button id="pb-btn-team" type="button" style="flex:1;background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Team: Off</button>
        </div>
        <div style="display:flex;gap:4px;">
          <button id="pb-btn-fire" type="button" style="flex:1;background:#7c2d12;border:1px solid #ea580c;color:#ffedd5;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Fire 6-DOF Recoil</button>
          <button id="pb-btn-gunship" type="button" style="flex:1;background:#1e3a5f;border:1px solid #38bdf8;color:#e0f2fe;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">+ Fly Gunship</button>
        </div>
        <div style="display:flex;gap:4px;">
          <button id="pb-btn-cursor-light" type="button" style="flex:1;background:#78350f;border:1px solid #f59e0b;color:#fef3c7;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Cursor Light: ON</button>
          <button id="pb-btn-dust-tilt" type="button" style="flex:1;background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Dust/Tilt: Off</button>
        </div>
        <div style="display:flex;gap:4px;flex-wrap:wrap;">
          <select id="pb-view-mode" style="flex:1;background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10.5px;">
            ${VIEW_MODES.map((m) => `<option value="${m}">${m}</option>`).join("")}
          </select>
          <select id="pb-presenter-mode" style="flex:1;background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10.5px;">
            ${PRESENTER_MODES.map((m) => `<option value="${m}">${m}</option>`).join("")}
          </select>
        </div>
        <label id="pb-wipe-wrap" hidden style="display:none;justify-content:space-between;align-items:center;gap:6px;">
          <span>Wipe</span>
          <input id="pb-wipe-offset" type="range" min="0" max="1" step="0.02" value="0" style="flex:1;" />
          <span id="pb-wipe-offset-v" style="min-width:34px;text-align:right;">0.00</span>
        </label>
        <label style="display:flex;align-items:center;gap:6px;font-size:10px;color:#cbd5e1;">
          <input id="pb-depth-buckets" type="checkbox" />
          <span>Depth Buckets (D24)</span>
        </label>
        <div style="display:flex;gap:4px;">
          <button id="pb-btn-import-slices" type="button" style="flex:1;background:#312e81;border:1px solid #818cf8;color:#e0e7ff;border-radius:4px;padding:3px 5px;font-size:10px;cursor:pointer;">Import 2D Slices → .vsvox</button>
          <input id="pb-input-slices" type="file" multiple accept=".png,.zip,image/png,application/zip" style="display:none;" />
        </div>
        <details id="pb-deform-lab" style="border-top:1px solid #2b3442;padding-top:5px;">
          <summary style="cursor:pointer;color:#93c5fd;font-size:10.5px;user-select:none;">Deform &amp; Motion</summary>
          <div style="display:flex;flex-direction:column;gap:4px;margin-top:4px;">
            <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
              <span>Burrow Z</span>
              <input id="pb-burrow-clip" type="range" min="0" max="24" step="1" value="0" style="flex:1;" />
              <span id="pb-burrow-clip-v" style="min-width:28px;text-align:right;">0</span>
            </label>
            <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
              <span>Shear X</span>
              <input id="pb-shear-x" type="range" min="-10" max="10" step="0.5" value="0" style="flex:1;" />
              <span id="pb-shear-x-v" style="min-width:28px;text-align:right;">0</span>
            </label>
            <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
              <span>Shear Y</span>
              <input id="pb-shear-y" type="range" min="-10" max="10" step="0.5" value="0" style="flex:1;" />
              <span id="pb-shear-y-v" style="min-width:28px;text-align:right;">0</span>
            </label>
            <label style="display:flex;align-items:center;gap:6px;font-size:10px;color:#cbd5e1;">
              <input id="pb-curved-soft-ink" type="checkbox" />
              <span>Curved Soft Ink (8n)</span>
            </label>
          </div>
        </details>
        <details id="pb-vfx-lab" style="border-top:1px solid #2b3442;padding-top:5px;">
          <summary style="cursor:pointer;color:#fbbf24;font-size:10.5px;user-select:none;">PixelFX / vsvfx/1</summary>
          <div style="display:flex;flex-direction:column;gap:4px;margin-top:4px;">
            <select id="pb-vfx-preset" style="background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10px;">
              ${VFX_PRESET_NAMES.map((p) => `<option value="${p}">${p}</option>`).join("")}
            </select>
            <select id="pb-vfx-ramp" style="background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10px;">
              <option value="default">default</option>
              ${VFX_RAMP_NAMES.map((r) => `<option value="${r}">${r}</option>`).join("")}
            </select>
            <div style="display:flex;align-items:center;gap:4px;">
              <button id="pb-vfx-play" type="button" style="flex:1;background:#78350f;border:1px solid #f59e0b;color:#fef3c7;border-radius:4px;padding:2px 6px;font-size:10px;cursor:pointer;">Play VFX</button>
              <label style="display:flex;align-items:center;gap:3px;font-size:10px;color:#cbd5e1;">
                <input id="pb-vfx-loop" type="checkbox" />
                <span>Loop</span>
              </label>
              <button id="pb-vfx-clear" type="button" style="background:#1e293b;border:1px solid #3b4656;color:#cbd5e1;border-radius:4px;padding:2px 6px;font-size:10px;cursor:pointer;">Clear</button>
            </div>
          </div>
        </details>
        <div id="pb-anim-bar" hidden style="border-top:1px solid #2b3442;padding-top:6px;display:flex;flex-direction:column;gap:4px;">
          <div style="display:flex;align-items:center;gap:4px;">
            <select id="pb-clip-sel" style="flex:1;background:#11161d;border:1px solid #334155;color:#e2e8f0;border-radius:4px;padding:2px 4px;font-size:10.5px;"></select>
            <button id="pb-clip-play" type="button" style="background:#1e293b;border:1px solid #3b4656;color:#e2e8f0;border-radius:4px;padding:2px 7px;font-size:10px;cursor:pointer;">Pause</button>
          </div>
          <label style="display:flex;justify-content:space-between;align-items:center;gap:6px;">
            <span>Frame</span>
            <input id="pb-clip-frame" type="range" min="0" max="0" step="1" value="0" style="flex:1;" />
            <span id="pb-clip-frame-v" style="min-width:34px;text-align:right;">0/1</span>
          </label>
        </div>
      </div>
    `;
    root.appendChild(hud);
    this.wrapEl.appendChild(root);

    this.rootEl = root;
    this.canvas = canvas;
    this.vfxOverlay = vfxOverlay;
    this._bindEvents();
  }

  _listen(target, type, fn, opts) {
    if (!target || typeof target.addEventListener !== "function") return;
    target.addEventListener(type, fn, opts);
    this._domCleanups.push(() => {
      if (typeof target.removeEventListener === "function") {
        target.removeEventListener(type, fn, opts);
      }
    });
  }

  _unbindDomEvents() {
    while (this._domCleanups.length > 0) {
      const cleanup = this._domCleanups.pop();
      try { cleanup(); } catch (_) {}
    }
  }

  _bindEvents() {
    this._unbindDomEvents();
    let dragging = false, lastX = 0, lastY = 0;
    this._listen(this.canvas, "pointerdown", (e) => {
      dragging = true;
      lastX = e.clientX;
      lastY = e.clientY;
      this.canvas.setPointerCapture?.(e.pointerId);
      this.canvas.style.cursor = "grabbing";
    });
    this._listen(this.canvas, "pointermove", (e) => {
      const rect = this.canvas.getBoundingClientRect();
      const artW = Math.max(32, Math.ceil(this.canvas.width / this.state.pixelScale));
      const artH = Math.max(32, Math.ceil(this.canvas.height / this.state.pixelScale));
      this.state.pointerActive = true;
      this.state.cursorSx = ((e.clientX - rect.left) / Math.max(1, rect.width) - 0.5) * artW;
      this.state.cursorSyUp = (0.5 - (e.clientY - rect.top) / Math.max(1, rect.height)) * artH;
      if (!dragging) return;
      const dx = e.clientX - lastX;
      const dy = e.clientY - lastY;
      lastX = e.clientX;
      lastY = e.clientY;
      this.state.camYawRad += dx * 0.012;
      this.state.elevRad = Math.max(0.30, Math.min(1.38, this.state.elevRad + dy * 0.008));
      this.state.isTurning = true;
    });
    const endDrag = () => {
      dragging = false;
      this.state.isTurning = false;
      this.canvas.style.cursor = "grab";
    };
    this._listen(this.canvas, "pointerup", endDrag);
    this._listen(this.canvas, "pointercancel", endDrag);
    this._listen(this.canvas, "wheel", (e) => {
      e.preventDefault();
      this.state.pixelScale = Math.max(1, Math.min(6, this.state.pixelScale + (e.deltaY < 0 ? 1 : -1)));
    }, { passive: false });

    const q = (id) => this.rootEl?.querySelector(`#${id}`) || null;
    this._listen(q("pb-pitch"), "input", (e) => {
      this.state.slopePitchDeg = Number(e.target.value);
      const lbl = q("pb-pitch-v");
      if (lbl) lbl.textContent = `${this.state.slopePitchDeg}°`;
    });
    this._listen(q("pb-roll"), "input", (e) => {
      this.state.slopeRollDeg = Number(e.target.value);
      const lbl = q("pb-roll-v");
      if (lbl) lbl.textContent = `${this.state.slopeRollDeg}°`;
    });
    this._listen(q("pb-cutz"), "input", (e) => {
      const v = Number(e.target.value);
      this.state.cutawayZ = v;
      const lbl = q("pb-cutz-v");
      if (lbl) lbl.textContent = v < 0 ? "Off" : `Z${v}`;
    });
    this._listen(q("pb-restack"), "input", (e) => {
      this.state.restackSpacing = Number(e.target.value);
      const lbl = q("pb-restack-v");
      if (lbl) lbl.textContent = this.state.restackSpacing.toFixed(2);
    });
    this._listen(q("pb-tod"), "change", (e) => { this.state.tod = resolveMoodKey(e.target.value); });
    this._listen(q("pb-inspect"), "change", (e) => { this.state.inspectMode = Number(e.target.value); });
    this._listen(q("pb-view-mode"), "change", (e) => { this.setViewMode(e.target.value); });
    this._listen(q("pb-wipe-offset"), "input", (e) => {
      this.state.wipeOffset = Math.max(0, Math.min(1, Number(e.target.value) || 0));
      const lbl = q("pb-wipe-offset-v");
      if (lbl) lbl.textContent = this.state.wipeOffset.toFixed(2);
      this._renderImmediate();
    });
    this._listen(q("pb-depth-buckets"), "change", (e) => { this.setDepthBuckets(Boolean(e.target.checked)); });
    this._listen(q("pb-presenter-mode"), "change", (e) => { this.setPresenterMode(e.target.value); });
    this._listen(q("pb-burrow-clip"), "input", (e) => { this.setDeformPreview({ clipZOffset: Number(e.target.value) }); });
    this._listen(q("pb-shear-x"), "input", (e) => { this.setDeformPreview({ shearX: Number(e.target.value) }); });
    this._listen(q("pb-shear-y"), "input", (e) => { this.setDeformPreview({ shearY: Number(e.target.value) }); });
    this._listen(q("pb-curved-soft-ink"), "change", (e) => { this.setDeformPreview({ curvedSoftInk: Boolean(e.target.checked) }); });
    this._listen(q("pb-vfx-play"), "click", () => { this._playVfxPreview(); });
    this._listen(q("pb-vfx-clear"), "click", () => { this._clearVfxOverlay(); });
    this._listen(q("pb-btn-tint"), "click", (e) => {
      this.state.debugTint = !this.state.debugTint;
      e.target.textContent = this.state.debugTint ? "Tint: Cyan/Amb" : "Tint: Off";
      e.target.style.borderColor = this.state.debugTint ? "#38e8ff" : "#3b4656";
    });
    this._listen(q("pb-btn-spring"), "click", (e) => {
      const order = ["off", "micro", "heavy"];
      const next = order[(order.indexOf(this.state.springMode) + 1) % order.length];
      this.state.springMode = next;
      e.target.textContent = next === "off" ? "Spring: Off" : (next === "micro" ? "Spring ±0.2°" : "Spring ±12°");
    });
    this._listen(q("pb-btn-orbit"), "click", (e) => {
      this.state.autoOrbit = !this.state.autoOrbit;
      e.target.style.borderColor = this.state.autoOrbit ? "#e59b32" : "#3b4656";
    });
    this._listen(q("pb-btn-team"), "click", (e) => {
      this.state.teamPreset = (this.state.teamPreset + 1) % 4;
      const labels = ["Team: Off", "Team: Cyan", "Team: Red", "Team: Gold"];
      const cols = ["#3b4656", "#38e8ff", "#ef4444", "#eab308"];
      e.target.textContent = labels[this.state.teamPreset];
      e.target.style.borderColor = cols[this.state.teamPreset];
    });
    this._listen(q("pb-btn-fire"), "click", () => {
      this.state.recoilT = 0.001;
      this.state.muzzleFlash = 1.0;
    });
    this._listen(q("pb-btn-gunship"), "click", (e) => {
      this.state.flyGunship = !this.state.flyGunship;
      e.target.style.borderColor = this.state.flyGunship ? "#2ee86c" : "#38bdf8";
    });
    this._listen(q("pb-btn-cursor-light"), "click", () => {
      this.state.cursorLight = !this.state.cursorLight;
      this._syncCursorLightBtn();
    });
    this._listen(q("pb-btn-dust-tilt"), "click", () => {
      this.state.dustPreview = !this.state.dustPreview;
      this._syncDustTiltBtn();
    });
    this._listen(q("pb-btn-snap"), "click", () => this.downloadOfflineSnapshot());
    this._listen(q("pb-btn-import-slices"), "click", () => {
      const inp = q("pb-input-slices");
      if (inp) { inp.value = ""; inp.click(); }
    });
    this._listen(q("pb-input-slices"), "change", async (e) => {
      const files = Array.from(e.target.files || []);
      if (files.length === 0) return;
      const fd = new FormData();
      for (const f of files) fd.append("files", f, f.name);
      try {
        const res = await fetch("/api/import-slices", { method: "POST", body: fd });
        if (!res.ok) throw new Error(await res.text());
        const data = await res.json();
        if (data.vsvox_url) await this.setVsvoxUrl(data.vsvox_url);
      } catch (err) {
        console.warn("2D Slice import failed:", err);
      }
    });
    this._listen(q("pb-clip-sel"), "change", (e) => {
      this.state.activeClip = e.target.value;
      this.state.clipTime = 0;
      this.state.manualFrameIdx = null;
    });
    this._listen(q("pb-clip-play"), "click", (e) => {
      this.state.clipPlaying = !this.state.clipPlaying;
      if (this.state.clipPlaying) this.state.manualFrameIdx = null;
      e.target.textContent = this.state.clipPlaying ? "Pause" : "Play";
    });
    this._listen(q("pb-clip-frame"), "input", (e) => {
      this.state.clipPlaying = false;
      this.state.manualFrameIdx = Number(e.target.value);
      const pbBtn = q("pb-clip-play");
      if (pbBtn) pbBtn.textContent = "Play";
      const fv = q("pb-clip-frame-v");
      if (fv) fv.textContent = `${this.state.manualFrameIdx}/${this.state.maxFrames}`;
    });
  }

  _clearVfxOverlay() {
    this._vfxPlaySeq += 1;
    this._vfxPlayer = null;
    const ov = this.vfxOverlay;
    if (!ov || typeof ov.getContext !== "function") return;
    const ctx2d = ov.getContext("2d");
    if (ctx2d && typeof ctx2d.clearRect === "function") {
      ctx2d.clearRect(0, 0, ov.width || 0, ov.height || 0);
    }
  }

  async _playVfxPreview() {
    const seq = ++this._vfxPlaySeq;
    const preset = this.rootEl?.querySelector("#pb-vfx-preset")?.value || VFX_PRESET_NAMES[0];
    const ramp = this.rootEl?.querySelector("#pb-vfx-ramp")?.value || "default";
    const loop = Boolean(this.rootEl?.querySelector("#pb-vfx-loop")?.checked);
    try {
      if (!this._vfxModPromise) {
        this._vfxModPromise = import("/runtime/sprite_stack_runtime.js?v=285");
      }
      const mod = await this._vfxModPromise;
      if (seq !== this._vfxPlaySeq || !this.active) return;
      this._vfxMod = mod;
      const spec = {
        extends: preset,
        ...(ramp && ramp !== "default" ? { ramp_preset: ramp } : {}),
        ...(loop ? { loop: true, act: null } : {}),
      };
      const compiledRes = mod.compileVfxTree(spec);
      if (!compiledRes?.ok || !compiledRes.compiled) {
        console.warn("PixelFX compile failed:", compiledRes?.report?.errors);
        return;
      }
      this._vfxPlayer = new mod.VfxTreePlayer2D(compiledRes.compiled, { originX: 0, originY: 0 });
    } catch (err) {
      this._vfxModPromise = null;
      console.warn("PixelFX preview failed:", err);
    }
  }

  setPresenterMode(mode) {
    const key = resolvePresenterModeKey(mode);
    this.state.presenterMode = key;
    const sel = this.rootEl?.querySelector("#pb-presenter-mode");
    if (sel) sel.value = key;
    this._renderImmediate();
    this._emitTelemetry(null, true);
    return key;
  }

  setViewMode(mode) {
    const key = resolveViewModeKey(mode);
    this.state.viewMode = key;
    const sel = this.rootEl?.querySelector("#pb-view-mode");
    if (sel) sel.value = key;
    const wipeWrap = this.rootEl?.querySelector("#pb-wipe-wrap");
    if (wipeWrap) {
      const showWipe = key === "wipe";
      wipeWrap.hidden = !showWipe;
      wipeWrap.style.display = showWipe ? "flex" : "none";
    }
    this._renderImmediate();
    this._emitTelemetry(null, true);
    return key;
  }

  setDepthBuckets(on) {
    const val = Boolean(on);
    this.state.depthBuckets = val;
    const chk = this.rootEl?.querySelector("#pb-depth-buckets");
    if (chk) chk.checked = val;
    this._renderImmediate();
    return val;
  }

  setDeformPreview(opts = {}) {
    if (opts && typeof opts === "object") {
      if (opts.clipZOffset !== undefined && Number.isFinite(Number(opts.clipZOffset))) {
        this.state.clipZOffset = Math.max(0, Math.min(24, Number(opts.clipZOffset)));
        const el = this.rootEl?.querySelector("#pb-burrow-clip");
        if (el) el.value = String(this.state.clipZOffset);
        const lbl = this.rootEl?.querySelector("#pb-burrow-clip-v");
        if (lbl) lbl.textContent = String(this.state.clipZOffset);
      }
      if (opts.shearX !== undefined && Number.isFinite(Number(opts.shearX))) {
        this.state.shearX = Math.max(-10, Math.min(10, Number(opts.shearX)));
        const el = this.rootEl?.querySelector("#pb-shear-x");
        if (el) el.value = String(this.state.shearX);
        const lbl = this.rootEl?.querySelector("#pb-shear-x-v");
        if (lbl) lbl.textContent = String(this.state.shearX);
      }
      if (opts.shearY !== undefined && Number.isFinite(Number(opts.shearY))) {
        this.state.shearY = Math.max(-10, Math.min(10, Number(opts.shearY)));
        const el = this.rootEl?.querySelector("#pb-shear-y");
        if (el) el.value = String(this.state.shearY);
        const lbl = this.rootEl?.querySelector("#pb-shear-y-v");
        if (lbl) lbl.textContent = String(this.state.shearY);
      }
      if (opts.curvedSoftInk !== undefined) {
        this.state.curvedSoftInk = Boolean(opts.curvedSoftInk);
        this.state.outlineMode = this.state.curvedSoftInk ? 2 : 1;
        const el = this.rootEl?.querySelector("#pb-curved-soft-ink");
        if (el) el.checked = this.state.curvedSoftInk;
      }
    }
    this._renderImmediate();
    return {
      clipZOffset: this.state.clipZOffset,
      shearX: this.state.shearX,
      shearY: this.state.shearY,
      curvedSoftInk: this.state.curvedSoftInk,
    };
  }

  async ensureInit() {
    if (this.renderer) return;
    this.renderer = new VoxelGLRenderer(this.canvas, { preserveDrawingBuffer: true });
    await this.renderer.init();
    this.renderer.registerAsset("demo_tank", createProceduralVsvoxAsset("tank"));
    this.renderer.registerAsset("demo_gunship", createProceduralVsvoxAsset("gunship"));
    const fmtEl = this.rootEl.querySelector("#pb-shadow-fmt");
    if (fmtEl) fmtEl.textContent = this.renderer.telemetry.shadowFormat;
  }

  async setVsvoxUrl(url) {
    this.currentVsvoxUrl = url || null;
    if (!this.active || !url) return;
    try {
      await this.ensureInit();
      const dec = await loadVsvoxFromUrl(url);
      this.renderer.registerAsset("studio_asset", dec);
      this.assetId = "studio_asset";
      this._activeDec = dec;
      const maxZ = Math.max(...dec.parts.map((p) => p.gridSize[2]), 16);
      const cutInput = this.rootEl.querySelector("#pb-cutz");
      if (cutInput) cutInput.max = String(maxZ);
      this._syncClipBar(dec);
    } catch (err) {
      console.warn("Path B .vsvox load fallback:", err);
      this.assetId = "demo_tank";
      this._activeDec = null;
      this._syncClipBar(null);
    }
  }

  _syncClipBar(dec) {
    const bar = this.rootEl.querySelector("#pb-anim-bar");
    const sel = this.rootEl.querySelector("#pb-clip-sel");
    const slider = this.rootEl.querySelector("#pb-clip-frame");
    const fv = this.rootEl.querySelector("#pb-clip-frame-v");
    const clips = dec?.clips || [];
    const maxF = dec ? Math.max(1, ...dec.parts.map((p) => p.frameCount || 1)) : 1;
    this.state.maxFrames = maxF;
    this.state.clipTime = 0;
    this.state.manualFrameIdx = null;
    this.state.clipPlaying = true;
    const pbBtn = this.rootEl.querySelector("#pb-clip-play");
    if (pbBtn) pbBtn.textContent = "Pause";

    if (!bar) return;
    if (clips.length === 0 && maxF <= 1) {
      bar.hidden = true;
      bar.style.display = "none";
      this.state.activeClip = "";
      return;
    }
    bar.hidden = false;
    bar.style.display = "flex";
    if (sel) {
      sel.innerHTML = "";
      const list = clips.length > 0 ? clips : [{ id: "all", start: 0, count: maxF, fps: 8 }];
      for (const c of list) {
        const opt = document.createElement("option");
        opt.value = c.id;
        opt.textContent = `${c.id} (${c.count}f · ${Math.round(c.fps || 8)}fps)`;
        sel.appendChild(opt);
      }
      this.state.activeClip = list[0].id;
    }
    if (slider) {
      slider.max = String(Math.max(0, maxF - 1));
      slider.value = "0";
    }
    if (fv) fv.textContent = `0/${maxF}`;
  }

  _syncCursorLightBtn() {
    const btn = this.rootEl?.querySelector("#pb-btn-cursor-light");
    if (!btn) return;
    const on = Boolean(this.state.cursorLight);
    btn.textContent = on ? "Cursor Light: ON" : "Cursor Light: OFF";
    btn.style.background = on ? "#78350f" : "#1e293b";
    btn.style.borderColor = on ? "#f59e0b" : "#3b4656";
    btn.style.color = on ? "#fef3c7" : "#cbd5e1";
  }

  _syncDustTiltBtn() {
    const btn = this.rootEl?.querySelector("#pb-btn-dust-tilt");
    if (btn) {
      const on = Boolean(this.state.dustPreview);
      btn.textContent = on ? "Dust/Tilt: On" : "Dust/Tilt: Off";
      btn.style.background = on ? "#422006" : "#1e293b";
      btn.style.borderColor = on ? "#fbbf24" : "#3b4656";
      btn.style.color = on ? "#fef3c7" : "#cbd5e1";
    }
    const badge = this.rootEl?.querySelector("#pb-dust-badge");
    if (badge) badge.hidden = !this.state.dustPreview;
  }

  _renderImmediate() {
    if (this.active && this.renderer && this.renderer.ready) {
      this._renderStep(0.016);
    }
  }

  _createVoxelViewerApi() {
    const ctrl = this;
    return {
      setClip(clipId) {
        const target = String(clipId || "");
        const clipIds = (ctrl._activeDec?.clips || []).map((c) => c.id);
        const avail = clipIds.length > 0 ? clipIds : (ctrl.state.maxFrames > 1 ? ["all"] : []);
        if (!avail.includes(target)) return false;
        ctrl.state.activeClip = target;
        ctrl.state.clipTime = 0;
        ctrl.state.manualFrameIdx = null;
        ctrl.state.clipPlaying = true;
        const sel = ctrl.rootEl?.querySelector("#pb-clip-sel");
        if (sel) sel.value = target;
        const pbBtn = ctrl.rootEl?.querySelector("#pb-clip-play");
        if (pbBtn) pbBtn.textContent = "Pause";
        ctrl._renderImmediate();
        return true;
      },
      seek(timeSec) {
        ctrl.state.clipTime = Math.max(0, Number(timeSec) || 0);
        ctrl.state.clipPlaying = false;
        ctrl.state.manualFrameIdx = null;
        const pbBtn = ctrl.rootEl?.querySelector("#pb-clip-play");
        if (pbBtn) pbBtn.textContent = "Play";
        ctrl._renderImmediate();
        return ctrl.state.clipTime;
      },
      setMood(moodName) {
        const key = resolveMoodKey(moodName);
        ctrl.state.tod = key;
        const sel = ctrl.rootEl?.querySelector("#pb-tod");
        if (sel) sel.value = key;
        ctrl._renderImmediate();
        return key;
      },
      setPlaying(playing) {
        ctrl.state.clipPlaying = Boolean(playing);
        if (ctrl.state.clipPlaying) ctrl.state.manualFrameIdx = null;
        const pbBtn = ctrl.rootEl?.querySelector("#pb-clip-play");
        if (pbBtn) pbBtn.textContent = ctrl.state.clipPlaying ? "Pause" : "Play";
        ctrl._renderImmediate();
        return ctrl.state.clipPlaying;
      },
      setCursorLight(enabled, x, y, color, intensity) {
        ctrl.state.cursorLight = Boolean(enabled);
        if (Number.isFinite(x) && Number.isFinite(y)) {
          ctrl.state.pointerActive = true;
          ctrl.state.cursorSx = Number(x);
          ctrl.state.cursorSyUp = Number(y);
        }
        ctrl.state.cursorLightColor = (Array.isArray(color) && color.length >= 3 && color.slice(0, 3).every(Number.isFinite))
          ? color.slice(0, 3).map((c) => Math.max(0, Math.min(1, Number(c))))
          : null;
        ctrl.state.cursorLightIntensity = Number.isFinite(intensity) ? Math.max(0, Number(intensity)) : null;
        ctrl._syncCursorLightBtn();
        ctrl._renderImmediate();
        return ctrl.state.cursorLight;
      },
      triggerFire() {
        ctrl.state.recoilT = 0.001;
        ctrl.state.muzzleFlash = 1.0;
        ctrl._renderImmediate();
        return true;
      },
      setDustPreview(enabled) {
        ctrl.state.dustPreview = Boolean(enabled);
        ctrl._syncDustTiltBtn();
        ctrl._renderImmediate();
        return ctrl.state.dustPreview;
      },
      setViewMode(mode) {
        return ctrl.setViewMode(mode);
      },
      setDepthBuckets(on) {
        return ctrl.setDepthBuckets(on);
      },
      setPresenterMode(mode) {
        return ctrl.setPresenterMode(mode);
      },
      setDeformPreview(opts) {
        return ctrl.setDeformPreview(opts);
      },
      getMetrics() {
        const clips = (ctrl._activeDec?.clips || []).map((c) => c.id);
        const upAsset = ctrl.renderer?._uploadedAssets?.get(ctrl.assetId);
        const partCount = upAsset?.asset?.parts?.length ?? ctrl._activeDec?.parts?.length ?? 0;
        return {
          assetId: ctrl.assetId,
          clips,
          activeClip: ctrl.state.activeClip,
          clipTime: Number(ctrl.state.clipTime.toFixed(4)),
          paused: !ctrl.state.clipPlaying,
          mood: resolveMoodKey(ctrl.state.tod),
          partCount,
          fps: Math.round(ctrl._fps || 0),
          cursorLight: ctrl.state.cursorLight,
          dustPreview: ctrl.state.dustPreview,
          muzzleFlash: Number(ctrl.state.muzzleFlash.toFixed(3)),
          viewMode: ctrl.state.viewMode,
          depthBuckets: Boolean(ctrl.state.depthBuckets),
          presenterMode: ctrl.state.presenterMode,
        };
      },
      dispose() {
        ctrl.setActive(false);
        ctrl._unbindDomEvents();
        ctrl._clearVfxOverlay();
        if (ctrl.renderer && typeof ctrl.renderer.dispose === "function") {
          ctrl.renderer.dispose();
        }
        ctrl.renderer = null;
      },
    };
  }

  async setActive(enabled) {
    this.active = Boolean(enabled);
    this.rootEl.hidden = !this.active;
    if (!this.active) {
      if (this._raf) cancelAnimationFrame(this._raf);
      this._raf = 0;
      this._clearVfxOverlay();
      window.removeEventListener("message", this._onWindowMessage);
      if (window.VoxelViewer === this._voxelViewerApi) {
        try {
          delete window.VoxelViewer;
        } catch {
          window.VoxelViewer = undefined;
        }
      }
      return;
    }
    if (this._domCleanups.length === 0) {
      this._bindEvents();
    }
    window.VoxelViewer = this._voxelViewerApi;
    window.removeEventListener("message", this._onWindowMessage);
    window.addEventListener("message", this._onWindowMessage);
    await this.ensureInit();
    if (!this.active) return;
    if (this.currentVsvoxUrl) {
      await this.setVsvoxUrl(this.currentVsvoxUrl);
      if (!this.active) return;
    } else {
      this.assetId = "demo_tank";
    }
    this._lastTs = performance.now();
    const tick = (ts) => {
      if (!this.active) return;
      const dt = Math.min(0.05, Math.max(0.001, (ts - this._lastTs) / 1000));
      this._lastTs = ts;
      this._renderStep(dt);
      this._raf = requestAnimationFrame(tick);
    };
    this._raf = requestAnimationFrame(tick);
  }

  _renderStep(dt) {
    if (!this.renderer || !this.renderer.ready) return;
    const rect = this.wrapEl.getBoundingClientRect();
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const cw = Math.max(64, Math.round(rect.width * dpr));
    const ch = Math.max(64, Math.round(rect.height * dpr));
    if (this.canvas.width !== cw || this.canvas.height !== ch) {
      this.canvas.width = cw;
      this.canvas.height = ch;
    }

    const instFps = 1.0 / Math.max(0.001, dt);
    this._fps = this._fps ? this._fps * 0.85 + instFps * 0.15 : instFps;
    this._animT += dt;
    if (this.state.clipPlaying && this.state.maxFrames > 1) {
      this.state.clipTime += dt;
    }
    if (this.state.autoOrbit) this.state.camYawRad += dt * 0.55;

    let effPitchDeg = this.state.slopePitchDeg;
    let effRollDeg = this.state.slopeRollDeg;
    if (this.state.shearX !== 0 || this.state.shearY !== 0) {
      effPitchDeg += this.state.shearY * 1.5;
      effRollDeg += this.state.shearX * 1.5;
    }
    if (this.state.springMode === "micro") {
      effPitchDeg += Math.sin(this._animT * 7.5) * 0.20;
      effRollDeg += Math.cos(this._animT * 6.2) * 0.18;
    } else if (this.state.springMode === "heavy") {
      effPitchDeg += Math.sin(this._animT * 3.0) * 12.0;
      effRollDeg += Math.cos(this._animT * 2.4) * 9.0;
    }

    let dustPitchDeg = 0;
    let dustRollDeg = 0;
    if (this.state.dustPreview) {
      dustPitchDeg = Math.sin(this._animT * 3.8) * 3.8 + Math.sin(this._animT * 7.6) * 0.9;
      dustRollDeg = Math.cos(this._animT * 2.7) * 3.2;
      const dustHyp = Math.hypot(dustPitchDeg, dustRollDeg);
      if (dustHyp > 6.5) {
        const k = 6.5 / dustHyp;
        dustPitchDeg *= k;
        dustRollDeg *= k;
      }
      effPitchDeg += dustPitchDeg;
      effRollDeg += dustRollDeg;
    }
    this._lastDustTiltDeg = this.state.dustPreview ? Math.hypot(dustPitchDeg, dustRollDeg) : 0;

    let recoilOff = 0;
    if (this.state.recoilT > 0) {
      this.state.recoilT += dt;
      const u = this.state.recoilT / 0.24;
      if (u >= 1.0) this.state.recoilT = 0;
      else recoilOff = 6.0 * (u < 0.16 ? (1 - Math.pow(1 - u / 0.16, 2)) : Math.pow(1 - (u - 0.16) / 0.84, 2));
    }
    this.state.muzzleFlash = Math.max(0, this.state.muzzleFlash - dt * 5.0);

    const deg = Math.PI / 180;
    const teamPal = [null, [0.18, 0.77, 0.84], [0.88, 0.22, 0.22], [0.92, 0.72, 0.16]];
    const teamRgb = teamPal[this.state.teamPreset] || [0.18, 0.77, 0.84];
    const upAsset = this.renderer._uploadedAssets.get(this.assetId);
    const activeAsset = upAsset?.asset || this._activeDec;
    const parts = activeAsset?.parts || [];
    const canDz = Number(activeAsset?.canonicalDz) || 1.0;
    const activeAssetHeight = parts.length > 0
      ? Math.max(...parts.map((p) => (p.gridSize?.[2] || 0) * canDz), 0)
      : 0;
    const recoilByPart = {};
    if (recoilOff > 0) {
      let matched = 0;
      for (const p of parts) {
        if (p.recoil?.enabled) {
          recoilByPart[p.id] = { offsetPx: recoilOff, aimYawRad: 0 };
          matched += 1;
        }
      }
      if (matched === 0 && parts.length > 0) {
        const targetPart = parts[parts.length - 1];
        recoilByPart[targetPart.id] = { offsetPx: recoilOff, aimYawRad: 0 };
      }
    }
    const entities = [
      {
        id: "studio_main",
        assetId: this.assetId,
        x: 0,
        y: 0,
        z: this.state.clipZOffset > 0 ? -this.state.clipZOffset : 0,
        yawRad: 0,
        pitchRad: effPitchDeg * deg,
        rollRad: effRollDeg * deg,
        scale: 1.0,
        useTeam: this.state.teamPreset > 0,
        teamRgb,
        cutawayZ: this.state.cutawayZ,
        restackSpacing: this.state.restackSpacing,
        muzzleFlash: this.state.muzzleFlash,
        recoilByPart,
        ...(this.state.maxFrames > 1
          ? (this.state.manualFrameIdx !== null
              ? { frameIdx: this.state.manualFrameIdx }
              : { clip: this.state.activeClip, clipTime: this.state.clipTime })
          : {}),
      },
    ];

    if (this.state.flyGunship) {
      const a = this._animT * 0.85;
      entities.push({
        id: "overfly_gunship",
        assetId: "demo_gunship",
        casterLayer: 1,
        x: Math.cos(a) * 34,
        y: Math.sin(a) * 24,
        z: 58,
        yawRad: a + Math.PI * 0.5,
        pitchRad: 6 * deg,
        useTeam: true,
        teamRgb: [0.18, 0.77, 0.84],
        partPoses: { gunship_rotor: { yawRad: this._animT * 9.0 } },
      });
    }

    const moodKey = resolveMoodKey(this.state.tod);
    const tod = TOD_PRESETS[moodKey];
    const pointLights = [];
    if (this.state.cursorLight) {
      const sinE = Math.max(0.15, Math.sin(this.state.elevRad));
      const cosE = Math.cos(this.state.elevRad);
      const zLight = activeAssetHeight > 0 ? Math.max(6.0, activeAssetHeight * 0.55) : 18.0;
      const sx = this.state.pointerActive ? this.state.cursorSx : 14.0;
      const syUp = this.state.pointerActive ? this.state.cursorSyUp : 6.0;
      const vrY = (zLight * cosE - syUp) / sinE;
      const col = this.state.cursorLightColor || [1.0, 0.78, 0.42];
      const intensity = this.state.cursorLightIntensity !== null && this.state.cursorLightIntensity !== undefined
        ? this.state.cursorLightIntensity
        : (moodKey === "cyber-night" ? 2.1 : 1.35);
      pointLights.push({
        x: sx,
        y: vrY,
        z: zLight,
        radius: 110,
        r: Number(col[0]),
        g: Number(col[1]),
        b: Number(col[2]),
        intensity: Number(intensity),
        viewRelative: true,
      });
    }
    if (this.state.dustPreview) {
      const dustPulse = 0.45 + 0.55 * (0.5 + 0.5 * Math.sin(this._animT * 5.2));
      pointLights.push({
        x: Math.sin(this._animT * 2.7) * 4.0,
        y: -12.0 + Math.cos(this._animT * 3.8) * 2.0,
        z: 2.0,
        radius: 42,
        r: 0.95,
        g: 0.72,
        b: 0.44,
        intensity: 0.42 + dustPulse * 0.48,
        viewRelative: false,
      });
    }

    const tel = this.renderer.renderFrame({
      entities,
      camera: {
        centerX: 0,
        centerY: 0,
        yawRad: this.state.camYawRad,
        elevRad: this.state.elevRad,
        pixelScale: this.state.pixelScale,
        isTurning: this.state.isTurning || this.state.autoOrbit,
      },
      lighting: {
        sunAzDeg: tod.sunAzDeg,
        sunElevDeg: tod.sunElevDeg,
        sunColor: tod.sunColor,
        ambientColor: tod.ambientColor,
        shadowStrength: tod.shadowStrength,
        hueShiftStrength: tod.hueShiftStrength,
        pointLights,
      },
      options: {
        groundTheme: tod.groundTheme,
        outlineMode: this.state.outlineMode,
        bloomStrength: tod.bloomStrength,
        shadows: true,
        socketLights: true,
        debugTint: this.state.debugTint,
        inspectMode: this.state.inspectMode,
        viewMode: this.state.viewMode,
        wipeOffset: this.state.wipeOffset,
        depthBuckets: this.state.depthBuckets,
        presenterMode: this.state.presenterMode,
      },
      dtSec: dt,
    });

    if (this._vfxPlayer && this._vfxMod && this.vfxOverlay && typeof this.vfxOverlay.getContext === "function") {
      if (this.vfxOverlay.width !== cw || this.vfxOverlay.height !== ch) {
        this.vfxOverlay.width = cw;
        this.vfxOverlay.height = ch;
      }
      const ctx2d = this.vfxOverlay.getContext("2d");
      if (ctx2d) {
        this._vfxPlayer.step(dt);
        ctx2d.clearRect(0, 0, cw, ch);
        if (this._vfxPlayer.isFinished()) {
          this._vfxPlayer = null;
        } else {
          this._vfxMod.drawVfxTree2D(
            ctx2d,
            this._vfxPlayer,
            Math.round(cw * 0.5),
            Math.round(ch * 0.5),
            this.state.pixelScale,
            "all"
          );
        }
      }
    }

    this._updateHud(tel);
  }

  _emitTelemetry(tel, force = false) {
    if (typeof CustomEvent !== "function" || typeof window.dispatchEvent !== "function") return;
    const now = typeof performance !== "undefined" && typeof performance.now === "function" ? performance.now() : Date.now();
    if (!force && now - this._lastTelemetryTs < 100) return;
    this._lastTelemetryTs = now;
    const lru = this.renderer?.atlasLRU?.getTelemetry?.();
    const sbs = lru?.pageSuperBlocks?.[0];
    const usedSb = Array.isArray(sbs) ? sbs.filter((v) => v > 0).length : 0;
    window.dispatchEvent(
      new CustomEvent("voxelstack:telemetry", {
        detail: {
          source: "path_b",
          drawCalls: tel?.drawCallsTotal ?? 0,
          shadowSB: usedSb,
          shadowCapSB: Array.isArray(sbs) ? sbs.length : 16,
          artRes: tel?.artRes || [0, 0],
          pixelScale: this.state.pixelScale,
          presenterMode: this.state.presenterMode,
          viewMode: this.state.viewMode,
        },
      })
    );
  }

  _updateHud(tel) {
    const q = (id) => this.rootEl.querySelector(`#${id}`);
    const lru = this.renderer.atlasLRU.getTelemetry();
    const l1 = q("pb-stats-line1");
    const l2 = q("pb-stats-line2");
    if (l1) {
      l1.textContent = `DC: ${tel.drawCallsTotal} (Imp ${tel.drawCallsImpostor} | OBB ${tel.drawCallsRayMarch} | Shd ${tel.drawCallsShadow})`;
    }
    if (l2) {
      l2.textContent = `Parts: ${tel.partsImpostor}i/${tel.partsRayMarch}r/${tel.partsHandbackSlew}s | LRU ${(lru.hitRate * 100).toFixed(1)}% | ${tel.artRes[0]}×${tel.artRes[1]}`;
    }
    const pct = Math.round(tel.avgEase * 100);
    const bar = q("pb-ease-bar");
    const pctEl = q("pb-ease-pct");
    if (bar) bar.style.width = `${pct}%`;
    if (pctEl) pctEl.textContent = `${pct}%`;

    const mapEl = q("pb-slab-map");
    if (mapEl && lru.pageSuperBlocks && lru.pageSuperBlocks[0]) {
      const sbs = lru.pageSuperBlocks[0];
      if (mapEl.children.length !== 16) {
        mapEl.innerHTML = "";
        for (let i = 0; i < 16; i++) {
          const cell = document.createElement("div");
          cell.style.cssText = "height:9px;border-radius:2px;font-size:7px;text-align:center;line-height:9px;";
          mapEl.appendChild(cell);
        }
      }
      const colors = { 0: "#1e293b", 32: "#a855f7", 64: "#0ea5e9", 96: "#10b981", 128: "#f59e0b", 192: "#f97316", 256: "#ef4444" };
      for (let i = 0; i < 16; i++) {
        const tier = sbs[i] || 0;
        const c = mapEl.children[i];
        c.style.background = colors[tier] || "#64748b";
        c.textContent = tier ? String(tier) : "";
        c.style.color = tier ? "#0b0f14" : "transparent";
      }
    }
    const dustBadge = q("pb-dust-badge");
    if (dustBadge && !dustBadge.hidden) {
      dustBadge.textContent = `Dust/Tilt OPRT-8: ${this._lastDustTiltDeg.toFixed(1)}° / 6.5°`;
    }
    this._emitTelemetry(tel);
  }

  downloadOfflineSnapshot() {
    if (!this.renderer || !this.renderer.ready) return;
    const snaps = this.renderer.captureOfflineImpostorSnapshot(this.assetId, { facings: 16, elevDeg: (this.state.elevRad * 180) / Math.PI });
    if (!snaps || snaps.length === 0) return;
    const s = snaps[0];
    const saveRgba = (rgba, w, h, name) => {
      const c = document.createElement("canvas");
      c.width = w; c.height = h;
      const ctx = c.getContext("2d");
      const img = ctx.createImageData(w, h);
      // Flip Y from OpenGL readPixels
      for (let y = 0; y < h; y++) {
        const srcRow = (h - 1 - y) * w * 4;
        const dstRow = y * w * 4;
        img.data.set(rgba.subarray(srcRow, srcRow + w * 4), dstRow);
      }
      ctx.putImageData(img, 0, 0);
      const a = document.createElement("a");
      a.href = c.toDataURL("image/png");
      a.download = name;
      a.click();
    };
    saveRgba(s.tex0Rgba, s.sheetW, s.sheetH, `${this.assetId}_${s.partId}_impostor_tex0.png`);
    saveRgba(s.tex1Rgba, s.sheetW, s.sheetH, `${this.assetId}_${s.partId}_impostor_tex1.png`);
  }
}
