/**
 * VoxelStack Studio Pro — WYSIWYG 360° 2D Sprite-Stacking Viewport Engine (v2.2)
 *
 * GOLDEN RULE: Renders the ACTUAL generated PNG slices stacked slice-by-slice
 * bottom-to-top on HTML5 Canvas 2D with true sprite-stacking Z-offset,
 * 1:1 Low-Res Offscreen Buffer + Integer Scaling (1×..6×), Post-Stack Silhouette
 * Outline (4n/8n on final composite buffer ONLY), RTS Ground Terrain Backdrops,
 * Live Re-stack Construction/Demolition animation, real-time normal-driven
 * Dynamic Sun, Emissive Glow, Live Team Color Swap, Z-Cutaway, Articulated
 * Turret/Rotor/Radar animation, and Hide Upper Parts.
 */

import {
  createUnitState,
  stepUnitState,
  evaluatePartRecoil,
  resolvePartHierarchyTransforms,
  resolveSocketWorldPos,
  computeSocketOcclusionRayAABB,
  projectSocketToScreen,
  triggerFire,
  buildOklabPaletteLut32,
  computeShadowThrowVector
} from "/runtime/sprite_stack_runtime.js?v=267";

const TEAM_COLORS = {
  original: null,
  cyan: [46, 196, 214],
  red: [220, 68, 55],
  blue: [59, 130, 246],
  gold: [229, 168, 35],
  green: [46, 168, 101],
  olive: [122, 143, 70]
};

const OUTLINE_COLORS = {
  off: null,
  dark: [11, 14, 20, 255],
  select: [46, 232, 108, 255],
  enemy: [255, 66, 66, 255],
  amber: [245, 166, 35, 255]
};

const GROUND_THEMES = new Set(["studio", "desert", "concrete", "night"]);

// Re-stack animation cycle timings (ms): 0->1 build (750), hold (650), 1->0 demolish (650), hold (300)
const RESTACK_BUILD_MS = 750;
const RESTACK_HOLD_TOP_MS = 650;
const RESTACK_DEMOLISH_MS = 650;
const RESTACK_HOLD_BOT_MS = 300;
const RESTACK_CYCLE_MS = RESTACK_BUILD_MS + RESTACK_HOLD_TOP_MS + RESTACK_DEMOLISH_MS + RESTACK_HOLD_BOT_MS;

// Auto Slice-Spread (Exploded View) cycle timings (ms): 1.0->maxSpread expand, hold, maxSpread->1.0 restore, hold
const SLICE_SPREAD_MAX = 4.8;
const SLICE_SPREAD_EXPAND_MS = 1600;
const SLICE_SPREAD_HOLD_TOP_MS = 850;
const SLICE_SPREAD_COLLAPSE_MS = 1600;
const SLICE_SPREAD_HOLD_BOT_MS = 700;
const SLICE_SPREAD_CYCLE_MS =
  SLICE_SPREAD_EXPAND_MS + SLICE_SPREAD_HOLD_TOP_MS + SLICE_SPREAD_COLLAPSE_MS + SLICE_SPREAD_HOLD_BOT_MS;
const SLICE_SPREAD_RETURN_MS = 500;

function easeOutCubic(t) {
  const c = Math.max(0, Math.min(1, t));
  const inv = 1 - c;
  return 1 - inv * inv * inv;
}

function easeInOutCubic(t) {
  const c = Math.max(0, Math.min(1, t));
  return c < 0.5 ? 4 * c * c * c : 1 - Math.pow(-2 * c + 2, 3) / 2;
}

function hash2d(x, y, seed) {
  let h = (x * 374761393 + y * 668265263 + seed * 1442695041) | 0;
  h = Math.imul(h ^ (h >>> 13), 1274126177);
  return ((h ^ (h >>> 16)) >>> 0) / 4294967295;
}

/**
 * Generates a small 128×128 seamlessly tileable procedural RTS ground tile canvas.
 * Cached once per theme so per-frame rendering performs zero allocations.
 */
function buildGroundTileCanvas(theme) {
  const size = 128;
  const c = document.createElement("canvas");
  c.width = size;
  c.height = size;
  const g = c.getContext("2d");

  if (theme === "desert") {
    const img = g.createImageData(size, size);
    const d = img.data;
    const tau = Math.PI * 2;
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) {
        // Seamless periodic wind-rippled sand dunes (#b89c72 <-> #a68a62)
        const wave1 = Math.sin((x / size) * tau * 2 + (y / size) * tau * 3);
        const wave2 = Math.sin((x / size) * tau * 4 - (y / size) * tau * 2 + 1.1) * 0.45;
        const dune = 0.5 + 0.34 * wave1 + 0.16 * wave2;
        const grain = (hash2d(x, y, 17) - 0.5) * 9.0;
        const finePebble = hash2d(x >> 1, y >> 1, 53) > 0.965 ? -8 : 0;

        const r = Math.max(0, Math.min(255, Math.round(166 + dune * 19 + grain + finePebble)));
        const gr = Math.max(0, Math.min(255, Math.round(138 + dune * 18 + grain * 0.9 + finePebble)));
        const b = Math.max(0, Math.min(255, Math.round(98 + dune * 16 + grain * 0.75 + finePebble * 0.8)));

        const idx = (y * size + x) * 4;
        d[idx] = r;
        d[idx + 1] = gr;
        d[idx + 2] = b;
        d[idx + 3] = 255;
      }
    }
    g.putImageData(img, 0, 0);
    return c;
  }

  if (theme === "concrete") {
    const img = g.createImageData(size, size);
    const d = img.data;
    const tau = Math.PI * 2;
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) {
        // Industrial RTS concrete base slab (#5d646b) with subtle weathering
        const blotch =
          Math.sin((x / size) * tau * 2 + 0.6) * Math.cos((y / size) * tau * 2 - 0.4) * 3.5;
        const grit = (hash2d(x, y, 89) - 0.5) * 8.0;
        const v = blotch + grit;
        const idx = (y * size + x) * 4;
        d[idx] = Math.max(0, Math.min(255, Math.round(93 + v)));
        d[idx + 1] = Math.max(0, Math.min(255, Math.round(100 + v)));
        d[idx + 2] = Math.max(0, Math.min(255, Math.round(107 + v)));
        d[idx + 3] = 255;
      }
    }
    g.putImageData(img, 0, 0);

    // Subtle 64×64 expansion slab seam lines + light bevel highlight
    g.fillStyle = "rgba(32, 37, 43, 0.38)";
    g.fillRect(0, 0, size, 1);
    g.fillRect(0, 64, size, 1);
    g.fillRect(0, 0, 1, size);
    g.fillRect(64, 0, 1, size);

    g.fillStyle = "rgba(182, 192, 204, 0.14)";
    g.fillRect(0, 1, size, 1);
    g.fillRect(0, 65, size, 1);
    g.fillRect(1, 0, 1, size);
    g.fillRect(65, 0, 1, size);

    // Tiny corner expansion joint ticks
    g.fillStyle = "rgba(30, 35, 40, 0.42)";
    for (const cy of [4, 68]) {
      for (const cx of [4, 68]) {
        g.fillRect(cx, cy, 2, 2);
      }
    }
    return c;
  }

  // "night" — Tactical night steel (#1a2330) so emissive glow & cyan/amber lights pop
  const img = g.createImageData(size, size);
  const d = img.data;
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const brush = (hash2d(x >> 2, y, 131) - 0.5) * 4.5 + (hash2d(x, y, 211) - 0.5) * 3.5;
      const idx = (y * size + x) * 4;
      d[idx] = Math.max(0, Math.min(255, Math.round(26 + brush)));
      d[idx + 1] = Math.max(0, Math.min(255, Math.round(35 + brush)));
      d[idx + 2] = Math.max(0, Math.min(255, Math.round(48 + brush * 1.1)));
      d[idx + 3] = 255;
    }
  }
  g.putImageData(img, 0, 0);

  // Subtle steel deck plating seams
  g.fillStyle = "rgba(10, 15, 22, 0.48)";
  g.fillRect(0, 0, size, 1);
  g.fillRect(0, 64, size, 1);
  g.fillRect(0, 0, 1, size);
  g.fillRect(64, 0, 1, size);

  g.fillStyle = "rgba(82, 114, 152, 0.10)";
  g.fillRect(0, 1, size, 1);
  g.fillRect(0, 65, size, 1);
  g.fillRect(1, 0, 1, size);
  g.fillRect(65, 0, 1, size);

  return c;
}

function loadImage(src) {
  return new Promise((resolve, reject) => {
    if (!src) {
      resolve(null);
      return;
    }
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = (e) => reject(e);
    img.src = src;
  });
}

function getImageDataFromImg(img) {
  if (!img) return null;
  const c = document.createElement("canvas");
  c.width = img.naturalWidth || img.width;
  c.height = img.naturalHeight || img.height;
  const ctx = c.getContext("2d", { willReadFrequently: true });
  ctx.drawImage(img, 0, 0);
  return ctx.getImageData(0, 0, c.width, c.height);
}

function buildShadowSilhouetteCanvas(colorImg) {
  if (!colorImg) return null;
  const w = colorImg.naturalWidth || colorImg.width || 0;
  const h = colorImg.naturalHeight || colorImg.height || 0;
  if (w <= 0 || h <= 0) return null;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const g = c.getContext("2d");
  g.drawImage(colorImg, 0, 0);
  g.globalCompositeOperation = "source-in";
  g.fillStyle = "#000000";
  g.fillRect(0, 0, w, h);
  g.globalCompositeOperation = "source-over";
  return c;
}

/**
 * Self-consistent atlas grid stride & origin resolver.
 * Works cleanly whether pack_slice_atlas uses inner gutters, outer+inner padding, or 2*pad per cell.
 */
function resolveAtlasCellGeometry(imgW, imgH, cols, rows, sw, sh, pad) {
  const safeCols = Math.max(1, cols || 1);
  const safeRows = Math.max(1, rows || 1);
  const p = Math.max(0, pad || 0);

  let originX = 0;
  let strideX = sw;
  if (p > 0) {
    if (imgW === safeCols * (sw + 2 * p)) {
      originX = p;
      strideX = sw + 2 * p;
    } else if (imgW === safeCols * sw + (safeCols + 1) * p) {
      originX = p;
      strideX = sw + p;
    } else if (imgW === safeCols * sw + Math.max(0, safeCols - 1) * p) {
      originX = 0;
      strideX = sw + p;
    } else if (safeCols > 1) {
      strideX = Math.floor((imgW - sw) / (safeCols - 1));
      originX = 0;
    } else {
      originX = Math.floor((imgW - sw) / 2);
      strideX = sw;
    }
  }

  let originY = 0;
  let strideY = sh;
  if (p > 0) {
    if (imgH === safeRows * (sh + 2 * p)) {
      originY = p;
      strideY = sh + 2 * p;
    } else if (imgH === safeRows * sh + (safeRows + 1) * p) {
      originY = p;
      strideY = sh + p;
    } else if (imgH === safeRows * sh + Math.max(0, safeRows - 1) * p) {
      originY = 0;
      strideY = sh + p;
    } else if (safeRows > 1) {
      strideY = Math.floor((imgH - sh) / (safeRows - 1));
      originY = 0;
    } else {
      originY = Math.floor((imgH - sh) / 2);
      strideY = sh;
    }
  }

  return { originX, originY, strideX, strideY };
}

function normalizeMotionSpec(motion, legacyMotionType = "static") {
  const legacyKey = String(legacyMotionType || "static").trim().toLowerCase();
  const LEGACY = {
    static: { mode: "static", axis: "z", direction: 1, speed_deg_s: 0, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
    turret: { mode: "sweep", axis: "z", direction: 1, speed_deg_s: 83, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
    rotor: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 470, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
    radar: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 106, sweep_deg: 60, frame_count: 1, symmetry_period: 360 }
  };
  const base = LEGACY[legacyKey] || LEGACY.static;
  if (!motion || typeof motion !== "object") {
    return { ...base };
  }
  const modeRaw = String(motion.mode ?? base.mode).trim().toLowerCase();
  const mode = (modeRaw === "static" || modeRaw === "spin" || modeRaw === "sweep") ? modeRaw : base.mode;
  const axisRaw = String(motion.axis ?? base.axis).trim().toLowerCase();
  const axis = (axisRaw === "z" || axisRaw === "x" || axisRaw === "y") ? axisRaw : base.axis;
  const dirNum = Number(motion.direction ?? base.direction);
  const direction = Number.isFinite(dirNum) && dirNum < 0 ? -1 : 1;
  const speedNum = Number(motion.speed_deg_s ?? base.speed_deg_s);
  const speed_deg_s = Number.isFinite(speedNum) ? speedNum : base.speed_deg_s;
  const sweepNum = Number(motion.sweep_deg ?? base.sweep_deg);
  const sweep_deg = Number.isFinite(sweepNum) ? sweepNum : base.sweep_deg;
  const fcNum = Number(motion.frame_count ?? base.frame_count);
  const frame_count = Number.isFinite(fcNum) ? Math.max(1, Math.round(fcNum)) : base.frame_count;
  const symNum = Number(motion.symmetry_period ?? base.symmetry_period);
  const symmetry_period = (symNum === 90 || symNum === 180 || symNum === 360) ? symNum : 360;
  return { mode, axis, direction, speed_deg_s, sweep_deg, frame_count, symmetry_period };
}

export class SpriteStackViewport {
  constructor(canvas, wrapEl, callbacks = {}) {
    this.canvas = canvas;
    this.ctx = canvas.getContext("2d");
    this.wrapEl = wrapEl;
    this.callbacks = callbacks;

    // Camera state
    this.yawDeg = 35;
    this.yawSnapDirs = 0; // 0 (free) | 8 | 16
    this._rawYawDeg = this.yawDeg;
    this.pitchDeg = 45;
    this.zoom = 2; // Exact integer scale when crispPixels === true
    this.panX = 0;
    this.panY = 0;
    this.viewInsets = { left: 0, right: 0 };

    // Rendering options
    this.mapMode = "final"; // final | diffuse | normal | emissive | team
    this.teamColor = "original";
    this.crispPixels = true; // True 1:1 Low-Res Offscreen Buffer + Integer Scaling (1x..6x)
    this.dynamicSun = true;
    this.sunAzDeg = 45;
    this.sunElevDeg = 55;
    this.normalConvention = "opengl";
    this.zScale = 1.0;
    this.paletteLock = { enabled: false, paletteId: "", colors: [] };
    this._paletteLut = null;

    // v2.2 Pro Viewport features: Silhouette Outline, RTS Ground Backdrops, Live Re-stack
    this.outlineColor = "dark"; // off | dark | select | enemy | amber
    this.outlineMode = "4n";    // off | 4n | 8n
    this.groundTheme = "studio"; // studio | desert | concrete | night
    this.shadowMode = "projected"; // projected | oval | off
    this.restackSpacing = 1.0;  // 0.00 .. 1.00
    this.restackPlaying = false;
    this.restackProgressive = false;
    this._restackElapsedMs = 0;

    // Auto Slice-Spread (Exploded View) state
    this.sliceSpread = 1.0;     // 1.00 .. SLICE_SPREAD_MAX
    this.sliceSpreadPlaying = false;
    this._sliceSpreadElapsedMs = 0;
    this._sliceSpreadReturning = false;
    this._sliceSpreadReturnFrom = 1.0;
    this._sliceSpreadReturnMs = 0;

    // Articulation & inspection state
    this.zCutaway = 64;
    this.maxZ = 36;
    this.turretAngleDeg = 0;
    this.autoAnim = false;
    this.hideUpperParts = false;
    this.partVisibility = {}; // id -> bool override from Parts panel

    // 1:1 In-Game Truth PiP lens state
    this.pipEnabled = false;
    this.pipGroundTheme = "desert";
    this.pipCanvas = null;
    this.pipBadgeEl = null;
    this.exportScale = 1.0;
    this.pipGroundLabelFn = null;
    this._pipCtx = null;
    this._pipCtxCanvas = null;
    this._pipGroundPatterns = {};
    this._lastCrispRect = null;

    // Live 0ms Hold A/B Snapshot state
    this._currentAssetId = null;
    this._prevSnapshot = null;
    this._savedCurrentSnapshot = null;
    this._compareABActive = false;
    this.onCompareAvailabilityChange = null;
    this._lastRawData = null;

    // Tomographic TOP slice scratch buffers
    this._topSliceCanvas = document.createElement("canvas");
    this._topSliceCanvas.width = 64;
    this._topSliceCanvas.height = 64;
    this._topSliceCtx = this._topSliceCanvas.getContext("2d");
    this._topSliceOcc = new Uint8Array(64 * 64);
    this._topSliceImgData = null;

    // Loaded build payload
    this.workingSize = [96, 96, 48];
    this.canonicalSize = [96, 96, 48];
    this.scaleUsed = 1.0;
    this.canonicalDz = 0;
    this._baseZScale = 1.0;
    this._baseSliceCount = 36;
    this._payloadSliceCount = 0;
    this.parts = []; // enriched parts with decoded ImageData + cached composite canvas
    this._loadToken = 0;

    // Shared runtime unit state & socket/recoil data (v2.6)
    this._unitState = createUnitState();
    this.sockets = [];
    this.recoilByPart = {};
    this.selectedSocketId = null;
    this.showSocketPins = false;
    this.vfxPreviewEnabled = false;
    this._muzzleFlashes = [];
    this._smokeParticles = [];
    this._smokeSpawnAccumMs = 0;
    this._continuousFire = false;
    this._fireTimerMs = 0;
    this._interactionMode = "camera";
    this.scaleCube = {
      enabled: false,
      sizePx: [128, 128, 96],
      extraGapPx: 16,
      opacity: 0.35
    };

    // Live layer drag mode state
    this._layerDragState = { enabled: false, partId: null, callbacks: {} };
    // Live 3D pivot crosshair overlay state
    this._pivotOverlay = { enabled: false, partId: null, pivotZFrac: 0.5 };
    this._lastResolvedById = null;

    // Reusable zero-per-frame-allocation offscreen buffers & scratch memory
    this._bufCanvas = document.createElement("canvas");
    this._bufCanvas.width = 256;
    this._bufCanvas.height = 256;
    this._bufCtx = this._bufCanvas.getContext("2d", { willReadFrequently: true });

    this._smoothCanvas = document.createElement("canvas");
    this._smoothCanvas.width = 64;
    this._smoothCanvas.height = 64;
    this._smoothCtx = this._smoothCanvas.getContext("2d", { willReadFrequently: true });

    this._shadowBufCanvas = document.createElement("canvas");
    this._shadowBufCanvas.width = 256;
    this._shadowBufCanvas.height = 256;
    this._shadowBufCtx = this._shadowBufCanvas.getContext("2d");

    this._alphaScratch = new Uint8Array(256 * 256);
    this._groundTiles = {};
    this._groundPatterns = {};

    // Animation loop state
    this._animTime = 0;
    this._lastTs = 0;
    this._rafId = null;
    this._needsRender = true;

    // Pointer interaction (single + multi-touch)
    this._activePointers = new Map();
    this._prevPinchState = null;
    this._pinchVirtualZoom = this.zoom;
    this._wasMultiTouchGesture = false;
    this._lastTap = null;
    this._boundWindowHandlers = null;

    this._bindEvents();
    this._resizeCanvas();
    this._startLoop();
  }

  _notifyCameraChange() {
    if (this.callbacks.onCameraChange) {
      this.callbacks.onCameraChange({
        yawDeg: this.yawDeg,
        pitchDeg: this.pitchDeg,
        zoom: this.zoom,
        crispPixels: this.crispPixels
      });
    }
  }

  _notifyRestackChange() {
    if (this.callbacks.onRestackChange) {
      this.callbacks.onRestackChange({
        spacing: this.restackSpacing,
        playing: this.restackPlaying,
        progressive: this.restackProgressive,
        spread: this.sliceSpread,
        spreadFrac: this.getSliceSpreadFraction(),
        spreadPlaying: this.sliceSpreadPlaying
      });
    }
  }

  _computePinchState() {
    if (this._activePointers.size < 2) return null;
    const it = this._activePointers.values();
    const p1 = it.next().value;
    const p2 = it.next().value;
    if (!p1 || !p2) return null;
    return {
      cx: (p1.x + p2.x) * 0.5,
      cy: (p1.y + p2.y) * 0.5,
      dist: Math.hypot(p2.x - p1.x, p2.y - p1.y)
    };
  }

  _bindEvents() {
    this._resizeObserver = new ResizeObserver(() => {
      this._resizeCanvas();
      this.requestRender();
    });
    this._resizeObserver.observe(this.wrapEl);

    const onDown = (e) => {
      if (e.pointerType === "mouse" && e.button !== 0 && e.button !== 1 && e.button !== 2) return;
      const activeDrag = this._interactionMode !== "camera"
        ? this._interactionMode
        : (this._layerDragState.enabled ? "layer" : "orbit");
      const mode = (e.shiftKey || e.button === 1 || e.button === 2) ? "pan" : activeDrag;
      if (this._activePointers.size === 0) {
        this._wasMultiTouchGesture = false;
      }
      this._activePointers.set(e.pointerId, {
        x: e.clientX,
        y: e.clientY,
        startX: e.clientX,
        startY: e.clientY,
        movedDist: 0,
        didLayerDrag: false,
        pointerType: e.pointerType || "mouse",
        mode
      });
      if (this._activePointers.size === 2) {
        this._wasMultiTouchGesture = true;
        this._lastTap = null;
        this._pinchVirtualZoom = this.zoom;
        this._prevPinchState = this._computePinchState();
      } else if (this._activePointers.size > 2) {
        this._prevPinchState = this._computePinchState();
      }
      try {
        this.canvas.setPointerCapture(e.pointerId);
      } catch (_) {}
    };

    const onMove = (e) => {
      const ptr = this._activePointers.get(e.pointerId);
      if (!ptr) return;

      const stepDist = Math.hypot(e.clientX - ptr.x, e.clientY - ptr.y);
      ptr.movedDist += stepDist;

      if (this._activePointers.size === 1) {
        const dx = e.clientX - ptr.x;
        const dy = e.clientY - ptr.y;
        ptr.x = e.clientX;
        ptr.y = e.clientY;

        if (ptr.mode === "pan") {
          this.panX += dx;
          this.panY += dy;
          this.requestRender();
        } else if (ptr.mode === "layer" || ptr.mode === "pivot" || ptr.mode === "socket") {
          const { dWorldX, dWorldY } = this._projectScreenDeltaToWorld(dx, dy);
          ptr.didLayerDrag = true;
          if (ptr.mode === "layer") {
            this.callbacks.onLayerDrag?.(dWorldX, dWorldY, false);
            if (this._layerDragState.enabled && this._layerDragState.callbacks?.onDrag) {
              const { dLocalX, dLocalY } = this._projectScreenDeltaToPartLocal(
                dx,
                dy,
                this._layerDragState.partId
              );
              this._layerDragState.callbacks.onDrag(dLocalX, dLocalY);
            }
          } else if (ptr.mode === "pivot") {
            this.callbacks.onPivotDrag?.(dWorldX, dWorldY, false);
          } else if (ptr.mode === "socket") {
            this.callbacks.onSocketDrag?.(dWorldX, dWorldY, false);
          }
        } else {
          this._rawYawDeg = ((this._rawYawDeg + dx * 0.65) % 360 + 360) % 360;
          if (this.yawSnapDirs > 0) {
            const step = 360 / this.yawSnapDirs;
            this.yawDeg = ((Math.round(this._rawYawDeg / step) * step) % 360 + 360) % 360;
          } else {
            this.yawDeg = this._rawYawDeg;
          }
          this.pitchDeg = Math.max(20, Math.min(75, this.pitchDeg + dy * 0.35));
          this._notifyCameraChange();
          this.requestRender();
        }
        return;
      }

      // 2+ pointers: pinch-to-zoom + midpoint pan
      ptr.x = e.clientX;
      ptr.y = e.clientY;
      const cur = this._computePinchState();
      const prev = this._prevPinchState;
      if (cur && prev) {
        this.panX += cur.cx - prev.cx;
        this.panY += cur.cy - prev.cy;
        if (prev.dist > 8 && cur.dist > 8) {
          const ratio = cur.dist / prev.dist;
          if (this.crispPixels) {
            this._pinchVirtualZoom = Math.max(1, Math.min(6, this._pinchVirtualZoom * ratio));
            const snapped = Math.round(this._pinchVirtualZoom);
            if (snapped !== this.zoom) {
              this.setZoom(snapped);
            }
          } else {
            this.setZoom(this.zoom * ratio);
          }
        }
        this.requestRender();
      }
      this._prevPinchState = cur;
    };

    const endPointer = (e, allowTap) => {
      const ptr = this._activePointers.get(e.pointerId);
      if (!ptr) return;
      this._activePointers.delete(e.pointerId);

      try {
        if (this.canvas.hasPointerCapture?.(e.pointerId)) {
          this.canvas.releasePointerCapture(e.pointerId);
        }
      } catch (_) {}

      const isCustomDrag = ptr.mode === "layer" || ptr.mode === "pivot" || ptr.mode === "socket";
      if (isCustomDrag && (ptr.didLayerDrag || (allowTap && !this._wasMultiTouchGesture))) {
        if (ptr.mode === "layer") {
          this._layerDragState.callbacks?.onDragEnd?.();
          this.callbacks.onLayerDrag?.(0, 0, true);
        } else if (ptr.mode === "pivot") {
          this.callbacks.onPivotDrag?.(0, 0, true);
        } else if (ptr.mode === "socket") {
          this.callbacks.onSocketDrag?.(0, 0, true);
        }
      }

      if (this._activePointers.size >= 2) {
        this._pinchVirtualZoom = this.zoom;
        this._prevPinchState = this._computePinchState();
      } else {
        this._prevPinchState = null;
        if (this._activePointers.size === 1) {
          // Re-anchor remaining pointer cleanly to prevent jump
          const remaining = this._activePointers.values().next().value;
          if (remaining && remaining.pointerType !== "mouse") {
            remaining.mode = this._interactionMode !== "camera"
              ? this._interactionMode
              : (this._layerDragState.enabled ? "layer" : "orbit");
          }
        } else if (
          allowTap &&
          !this._wasMultiTouchGesture &&
          ptr.pointerType !== "mouse" &&
          ptr.movedDist < 8 &&
          !isCustomDrag
        ) {
          const now = performance.now();
          if (
            this._lastTap &&
            (now - this._lastTap.time) < 300 &&
            Math.hypot(ptr.x - this._lastTap.x, ptr.y - this._lastTap.y) < 24
          ) {
            this._lastTap = null;
            this.resetCamera();
          } else {
            this._lastTap = { time: now, x: ptr.x, y: ptr.y };
          }
        }
      }
    };

    const onUp = (e) => endPointer(e, true);
    const onCancel = (e) => endPointer(e, false);
    const onLostCapture = (e) => endPointer(e, false);

    this._boundWindowHandlers = { onMove, onUp, onCancel };
    this.canvas.addEventListener("pointerdown", onDown);
    this.canvas.addEventListener("lostpointercapture", onLostCapture);
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    window.addEventListener("pointercancel", onCancel);
    this.canvas.addEventListener("contextmenu", (e) => e.preventDefault());

    this.canvas.addEventListener("wheel", (e) => {
      e.preventDefault();
      if (this.crispPixels) {
        const step = e.deltaY < 0 ? 1 : -1;
        this.setZoom(Math.round(this.zoom) + step);
      } else {
        const factor = e.deltaY < 0 ? 1.12 : 1 / 1.12;
        this.setZoom(this.zoom * factor);
      }
    }, { passive: false });

    this.canvas.addEventListener("dblclick", () => {
      this.resetCamera();
    });
  }

  resize() {
    this._resizeCanvas();
    this.requestRender();
  }

  _resizeCanvas() {
    const rect = this.wrapEl.getBoundingClientRect();
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const w = Math.max(1, Math.floor(rect.width));
    const h = Math.max(1, Math.floor(rect.height));
    if (this.canvas.width !== Math.floor(w * dpr) || this.canvas.height !== Math.floor(h * dpr)) {
      this.canvas.width = Math.floor(w * dpr);
      this.canvas.height = Math.floor(h * dpr);
    }
    this._cssW = w;
    this._cssH = h;
    this._dpr = dpr;
  }

  setViewInsets({ left = 0, right = 0 } = {}) {
    const lNum = Number(left);
    const rNum = Number(right);
    const nextLeft = Math.max(0, Math.round(Number.isFinite(lNum) ? lNum : 0));
    const nextRight = Math.max(0, Math.round(Number.isFinite(rNum) ? rNum : 0));
    if (this.viewInsets.left !== nextLeft || this.viewInsets.right !== nextRight) {
      this.viewInsets = { left: nextLeft, right: nextRight };
      this.requestRender();
    }
  }

  _getUncoveredRect(cssW = this._cssW || 1, cssH = this._cssH || 1) {
    const rawLeft = this.viewInsets?.left || 0;
    const rawRight = this.viewInsets?.right || 0;
    const left = Math.max(0, Math.min(Math.max(0, cssW - 120), rawLeft));
    const right = Math.max(0, Math.min(Math.max(0, cssW - left - 120), rawRight));
    const availW = Math.max(120, cssW - left - right);
    return {
      left,
      right,
      availW,
      centerX: left + availW * 0.5,
      availH: cssH
    };
  }

  fitToView() {
    this.panX = 0;
    this.panY = 0;
    this._autoFitZoom();
    this._notifyCameraChange();
    this.requestRender();
  }

  resetCamera() {
    this.yawDeg = 35;
    this._rawYawDeg = 35;
    this.pitchDeg = 45;
    this.panX = 0;
    this.panY = 0;
    this._autoFitZoom();
    this._notifyCameraChange();
    this.requestRender();
  }

  /**
   * Mechanical yaw detent mode: 0 (free), 8 (45deg steps), or 16 (22.5deg steps).
   */
  setYawSnapDirs(dirs) {
    this.yawSnapDirs = (dirs === 8 || dirs === 16) ? dirs : 0;
    if (this.yawSnapDirs > 0) {
      const step = 360 / this.yawSnapDirs;
      this.yawDeg = ((Math.round(this.yawDeg / step) * step) % 360 + 360) % 360;
    }
    this._rawYawDeg = this.yawDeg;
    this._notifyCameraChange();
    this.requestRender();
  }

  stepYawSnap(deltaSteps) {
    const step = 360 / (this.yawSnapDirs || 8);
    const snapped = Math.round(this.yawDeg / step) * step + deltaSteps * step;
    this.yawDeg = ((snapped % 360) + 360) % 360;
    this._rawYawDeg = this.yawDeg;
    this._notifyCameraChange();
    this.requestRender();
  }

  attachPipElements(canvasEl, badgeEl, labelFn) {
    this.pipCanvas = canvasEl || null;
    this.pipBadgeEl = badgeEl || null;
    this.pipGroundLabelFn = typeof labelFn === "function" ? labelFn : null;
    if (this._pipCtxCanvas !== this.pipCanvas) {
      this._pipCtxCanvas = this.pipCanvas;
      this._pipCtx = this.pipCanvas ? this.pipCanvas.getContext("2d") : null;
      this._pipGroundPatterns = {};
    }
    if (this.pipEnabled) {
      if (this.pipCanvas && this._lastCrispRect) {
        this._renderPiP(Boolean(this.parts && this.parts.length > 0));
      }
      this.requestRender();
    }
  }

  setPipEnabled(enabled) {
    this.pipEnabled = Boolean(enabled);
    if (this.pipEnabled) {
      this.requestRender();
    }
  }

  cyclePipGroundTheme() {
    const order = ["desert", "concrete", "night", "studio"];
    const idx = order.indexOf(this.pipGroundTheme);
    this.pipGroundTheme = order[(idx + 1) % order.length];
    if (this.pipEnabled && this.pipCanvas && this._lastCrispRect) {
      this._renderPiP(Boolean(this.parts && this.parts.length > 0));
    }
    this.requestRender();
    return this.pipGroundTheme;
  }

  setExportScale(scale) {
    const num = Number(scale);
    this.exportScale = (Number.isFinite(num) && num > 0) ? num : 1.0;
    if (this.pipEnabled) {
      if (this.pipCanvas && this._lastCrispRect) {
        this._renderPiP(Boolean(this.parts && this.parts.length > 0));
      }
      this.requestRender();
    }
  }

  _autoFitZoom() {
    const w = this._cssW || 560;
    const h = this._cssH || 340;
    const { availW } = this._getUncoveredRect(w, h);
    const wW = this.workingSize[0] || 64;
    const wD = this.workingSize[1] || 64;
    const wH = (this.workingSize[2] || 48) * this.zScale;
    const pitchRad = (this.pitchDeg * Math.PI) / 180;
    const diag = Math.hypot(wW, wD);
    const estNativeW = Math.max(32, diag * 0.92 + 12);
    const estNativeH = Math.max(32, diag * Math.sin(pitchRad) * 0.92 + wH * Math.cos(pitchRad) + 12);
    const ideal = Math.min((availW * 0.72) / estNativeW, (h * 0.76) / estNativeH);

    if (this.crispPixels) {
      this.zoom = Math.max(1, Math.min(6, Math.floor(ideal)));
    } else {
      this.zoom = Math.max(0.5, Math.min(8.0, Number(ideal.toFixed(2))));
    }
  }

  setZoom(z) {
    if (this.crispPixels) {
      this.zoom = Math.max(1, Math.min(6, Math.round(Number(z) || 1)));
    } else {
      this.zoom = Math.max(0.5, Math.min(8.0, Number(z) || 1));
    }
    this._notifyCameraChange();
    this.requestRender();
  }

  stepZoom(dir) {
    if (this.crispPixels) {
      this.setZoom(Math.round(this.zoom) + (dir > 0 ? 1 : -1));
    } else {
      this.setZoom(this.zoom * (dir > 0 ? 1.2 : 1 / 1.2));
    }
  }

  setPitch(deg) {
    this.pitchDeg = Math.max(20, Math.min(75, Number(deg) || 45));
    this.requestRender();
  }

  setMapMode(mode) {
    this.mapMode = mode;
    this._recompositeAllParts();
    this.requestRender();
  }

  setTeamColor(key) {
    this.teamColor = key;
    this._recompositeAllParts();
    this.requestRender();
  }

  setCrispPixels(enabled) {
    this.crispPixels = !!enabled;
    if (this.crispPixels) {
      this.zoom = Math.max(1, Math.min(6, Math.round(this.zoom)));
    }
    this._notifyCameraChange();
    this.requestRender();
  }

  setOutlineColor(key) {
    if (Object.prototype.hasOwnProperty.call(OUTLINE_COLORS, key)) {
      this.outlineColor = key;
      this.requestRender();
    }
  }

  setOutlineMode(mode) {
    if (mode === "off" || mode === "4n" || mode === "8n") {
      this.outlineMode = mode;
      this.requestRender();
    }
  }

  setGroundTheme(theme) {
    if (GROUND_THEMES.has(theme)) {
      this.groundTheme = theme;
      this.requestRender();
    }
  }

  setShadowMode(mode) {
    const next = (mode === "projected" || mode === "oval" || mode === "off") ? mode : "projected";
    this.shadowMode = next;
    this.requestRender();
  }

  getSliceSpreadFraction() {
    const raw = (this.sliceSpread - 1.0) / Math.max(0.001, SLICE_SPREAD_MAX - 1.0);
    return Math.max(0, Math.min(1, raw));
  }

  setSliceSpreadFraction(frac, opts = {}) {
    const clamped = Math.max(0, Math.min(1, Number(frac)));
    if (Number.isNaN(clamped)) return;
    if (!opts.fromAnim) {
      this.sliceSpreadPlaying = false;
      this._sliceSpreadReturning = false;
      if (this.restackPlaying || this.restackSpacing < 0.999) {
        this.restackPlaying = false;
        this.restackSpacing = 1.0;
      }
    }
    this.sliceSpread = 1.0 + (SLICE_SPREAD_MAX - 1.0) * clamped;
    this._notifyRestackChange();
    this.requestRender();
  }

  setRestackSpacing(val, opts = {}) {
    const clamped = Math.max(0, Math.min(1, Number(val)));
    if (Number.isNaN(clamped)) return;
    if (!opts.fromAnim && this.restackPlaying) {
      this.restackPlaying = false;
    }
    if (!opts.fromAnim && (this.sliceSpreadPlaying || this._sliceSpreadReturning || this.sliceSpread > 1.001)) {
      this.sliceSpreadPlaying = false;
      this._sliceSpreadReturning = false;
      this.sliceSpread = 1.0;
    }
    this.restackSpacing = clamped;
    this._notifyRestackChange();
    this.requestRender();
  }

  setRestackPlaying(enabled, opts = {}) {
    const next = !!enabled;
    if (next) {
      this.sliceSpreadPlaying = false;
      this._sliceSpreadReturning = false;
      this.sliceSpread = 1.0;
      this.restackPlaying = true;
      if (this.restackSpacing >= 0.99 || this.restackSpacing <= 0.01) {
        this._restackElapsedMs = 0;
        this.restackSpacing = 0.0;
      } else {
        const t = Math.max(0, Math.min(1, this.restackSpacing));
        const invEase = 1 - Math.cbrt(1 - t);
        this._restackElapsedMs = invEase * RESTACK_BUILD_MS;
      }
      this._lastTs = performance.now();
    } else {
      this.restackPlaying = false;
      if (opts.resetOnStop === true) {
        this.restackSpacing = 1.0;
      }
    }
    this._notifyRestackChange();
    this.requestRender();
  }

  setSliceSpreadPlaying(enabled, opts = {}) {
    const next = !!enabled;
    if (next) {
      if (this.restackPlaying || this.restackSpacing < 0.999) {
        this.restackPlaying = false;
        this.restackSpacing = 1.0;
      }
      this.sliceSpreadPlaying = true;
      this._sliceSpreadReturning = false;
      const frac = this.getSliceSpreadFraction();
      if (frac <= 0.01) {
        this._sliceSpreadElapsedMs = 0;
        this.sliceSpread = 1.0;
      } else {
        const invEase = frac < 0.5
          ? Math.cbrt(frac * 0.25)
          : 1 - Math.cbrt((1 - frac) * 0.25);
        this._sliceSpreadElapsedMs = invEase * SLICE_SPREAD_EXPAND_MS;
      }
      this._lastTs = performance.now();
    } else {
      this.sliceSpreadPlaying = false;
      if (opts.resetOnStop === true) {
        if (opts.immediate) {
          this._sliceSpreadReturning = false;
          this.sliceSpread = 1.0;
        } else if (this.sliceSpread > 1.002) {
          this._sliceSpreadReturning = true;
          this._sliceSpreadReturnFrom = this.sliceSpread;
          this._sliceSpreadReturnMs = 0;
          this._lastTs = performance.now();
        } else {
          this._sliceSpreadReturning = false;
          this.sliceSpread = 1.0;
        }
      } else {
        this._sliceSpreadReturning = false;
      }
    }
    this._notifyRestackChange();
    this.requestRender();
  }

  setRestackProgressive(enabled) {
    this.restackProgressive = !!enabled;
    this._notifyRestackChange();
    this.requestRender();
  }

  setDynamicSun(enabled) {
    this.dynamicSun = !!enabled;
    this._recompositeAllParts();
    this.requestRender();
  }

  setSunAngles(azDeg, elevDeg = 55) {
    this.sunAzDeg = Number(azDeg);
    this.sunElevDeg = Number(elevDeg);
    if (this.mapMode === "final" && this.dynamicSun) {
      this._recompositeAllParts();
    }
    this.requestRender();
  }

  setZScale(val) {
    this.zScale = Number(val) || 1.0;
    this.requestRender();
  }

  setNormalConvention(conv) {
    if (this.normalConvention !== conv) {
      this.normalConvention = conv || "opengl";
      this._recompositeAllParts();
      this.requestRender();
    }
  }

  setPaletteLock(cfg) {
    const src = cfg && typeof cfg === "object" ? cfg : {};
    const enabled = Boolean(src.enabled);
    const paletteId = String(src.paletteId ?? src.palette_id ?? "");
    const colors = Array.isArray(src.colors) ? src.colors.slice() : [];
    const nextLut = enabled && colors.length >= 2 ? buildOklabPaletteLut32(colors) : null;
    const prevKey = this._paletteLut?.key || "";
    const nextKey = nextLut?.key || "";
    const changed =
      this.paletteLock.enabled !== enabled ||
      this.paletteLock.paletteId !== paletteId ||
      prevKey !== nextKey;
    this.paletteLock = { enabled, paletteId, colors };
    this._paletteLut = nextLut;
    if (changed) {
      this._recompositeAllParts();
      this.requestRender();
    }
  }

  setZCutaway(z) {
    this.zCutaway = Math.max(1, Math.min(this.maxZ, Math.round(z)));
    this.requestRender();
  }

  getZRailMetrics() {
    const maxZ = Math.max(1, Number(this.maxZ) || 1);
    const zCutaway = Math.max(1, Math.min(maxZ, Number(this.zCutaway) || maxZ));
    const parts = Array.isArray(this.parts)
      ? this.parts.map((p) => {
          const rawZ0 = this._getEffectiveZOffset(p);
          const rawSpf = Number(p.slices_per_frame) || Number(p.slice_count) || Number(p.slices?.length) || 0;
          const z0 = Math.max(0, Math.min(maxZ, Number(rawZ0) || 0));
          const z1 = Math.max(0, Math.min(maxZ, (Number(rawZ0) || 0) + Math.max(0, rawSpf)));
          return {
            id: String(p.id || ""),
            name: String(p.name || p.id || ""),
            color: String(p.color || ""),
            z0,
            z1
          };
        })
      : [];
    return { maxZ, zCutaway, parts };
  }

  setTurretAngle(deg) {
    this.turretAngleDeg = Number(deg) || 0;
    this.requestRender();
  }

  setAutoAnim(enabled) {
    this.autoAnim = !!enabled;
    if (this.autoAnim) {
      this._lastTs = performance.now();
    }
    this.requestRender();
  }

  setHideUpperParts(hidden) {
    this.hideUpperParts = !!hidden;
    this.requestRender();
  }

  setPartVisibilityMap(mapObj) {
    this.partVisibility = mapObj || {};
    this.requestRender();
  }

  _getEffectivePivotXy(part) {
    const live = part._liveTransform;
    if (live && Array.isArray(live.pivotXy) && live.pivotXy.length >= 2) {
      return [Number(live.pivotXy[0]) || 0, Number(live.pivotXy[1]) || 0];
    }
    return [
      Number(part.pivot_xy?.[0] ?? part.slice_w * 0.5),
      Number(part.pivot_xy?.[1] ?? part.slice_h * 0.5)
    ];
  }

  setPivotOverlay(partId, enabled = true, pivotZFrac = 0.5) {
    this._pivotOverlay = {
      enabled: Boolean(enabled && partId),
      partId: enabled && partId ? String(partId) : null,
      pivotZFrac: Math.max(0, Math.min(1, Number(pivotZFrac ?? 0.5)))
    };
    this.requestRender();
  }

  _drawSocketVfxPass(ctx, socketScreens, metrics, resolvedById, isBackPass) {
    const snap = (v) => (this.crispPixels ? Math.round(v) : v);
    const zoom = metrics.effectiveZoom;
    const pxUnit = Math.max(1, zoom * this.scaleUsed);

    // 1. Exhaust smoke puffs
    if (this.vfxPreviewEnabled && this._smokeParticles.length > 0 && resolvedById) {
      for (let i = 0; i < this._smokeParticles.length; i++) {
        const sp = this._smokeParticles[i];
        const proj = projectSocketToScreen(
          {
            socket: { draw_layer: sp.drawLayer },
            parentId: sp.parentId,
            worldX: sp.worldX,
            worldY: sp.worldY,
            zSlice: sp.zSlice,
            aimWorldX: 0,
            aimWorldY: 1,
            aimWorldZ: 0,
            aimYawRad: 0
          },
          resolvedById,
          {
            cx: metrics.cx,
            cy: metrics.cy,
            totalYaw: metrics.yawRad,
            pitchRad: metrics.pitchRad,
            zoom,
            worldDzPerSlice: metrics.worldDzPerSlice,
            screenEffStep: metrics.screenEffStep,
            pxScale: this.scaleUsed,
            drawLayer: sp.drawLayer,
            getPivotXy: (p) => this._getEffectivePivotXy(p)
          }
        );
        if (!proj || Boolean(proj.occluded) !== isBackPass) continue;
        const u = Math.max(0, Math.min(1, sp.ageMs / sp.lifeMs));
        const alpha = (1 - u) * 0.52;
        const r = Math.max(1.5, sp.size * (0.8 + u * 1.3) * pxUnit);
        const sx = snap(proj.x);
        const sy = snap(proj.y);
        ctx.save();
        ctx.globalAlpha = alpha;
        ctx.fillStyle = sp.color || "#9aa8b8";
        if (this.crispPixels) {
          const ir = Math.max(2, Math.round(r * 1.6));
          ctx.fillRect(sx - Math.round(ir * 0.5), sy - Math.round(ir * 0.5), ir, ir);
        } else {
          ctx.beginPath();
          ctx.arc(sx, sy, r, 0, Math.PI * 2);
          ctx.fill();
        }
        ctx.restore();
      }
    }

    // 2. Headlight / signal light glows
    if (this.vfxPreviewEnabled && socketScreens.length > 0) {
      for (let i = 0; i < socketScreens.length; i++) {
        const proj = socketScreens[i];
        if (proj.kind !== "light" || Boolean(proj.occluded) !== isBackPass) continue;
        const sx = snap(proj.x);
        const sy = snap(proj.y);
        const col = proj.color || "#ffd24d";
        const rGlow = Math.max(6, 9 * pxUnit);
        ctx.save();
        ctx.translate(sx, sy);
        const grad = ctx.createRadialGradient(0, 0, 0.5, 0, 0, rGlow);
        grad.addColorStop(0, "rgba(255, 255, 255, 0.9)");
        grad.addColorStop(0.32, col);
        grad.addColorStop(1, "rgba(0, 0, 0, 0)");
        ctx.globalCompositeOperation = "lighter";
        ctx.globalAlpha = 0.72;
        ctx.fillStyle = grad;
        ctx.beginPath();
        ctx.arc(0, 0, rGlow, 0, Math.PI * 2);
        ctx.fill();

        // Subtle forward beam cone along screenAngle
        ctx.rotate(proj.screenAngle);
        ctx.globalAlpha = 0.24;
        ctx.fillStyle = col;
        ctx.beginPath();
        ctx.moveTo(0, -1.5 * pxUnit);
        ctx.lineTo(18 * pxUnit, -6.5 * pxUnit);
        ctx.lineTo(18 * pxUnit, 6.5 * pxUnit);
        ctx.lineTo(0, 1.5 * pxUnit);
        ctx.closePath();
        ctx.fill();
        ctx.restore();
      }
    }

    // 3. Muzzle flashes
    if (this._muzzleFlashes.length > 0 && socketScreens.length > 0) {
      const byId = new Map();
      for (const s of socketScreens) {
        byId.set(s.id, s);
      }
      for (let i = 0; i < this._muzzleFlashes.length; i++) {
        const fl = this._muzzleFlashes[i];
        const proj = byId.get(fl.socketId);
        if (!proj || Boolean(proj.occluded) !== isBackPass) continue;
        const u = Math.max(0, Math.min(1, fl.elapsedMs / fl.durationMs));
        const fade = 1 - u * u;
        const len = (10 + 5 * (1 - u)) * pxUnit;
        const halfW = (3.4 + 1.4 * (1 - u)) * pxUnit;
        const sx = snap(proj.x);
        const sy = snap(proj.y);

        ctx.save();
        ctx.translate(sx, sy);
        ctx.rotate(proj.screenAngle);
        ctx.globalCompositeOperation = "lighter";
        ctx.globalAlpha = 0.92 * fade;
        ctx.fillStyle = fl.color || "#38e8ff";
        ctx.beginPath();
        ctx.moveTo(-1.5 * pxUnit, 0);
        ctx.lineTo(len * 0.28, -halfW);
        ctx.lineTo(len, 0);
        ctx.lineTo(len * 0.28, halfW);
        ctx.closePath();
        ctx.fill();

        // Side star fins + white hot core
        ctx.beginPath();
        ctx.moveTo(0, -halfW * 1.15);
        ctx.lineTo(len * 0.18, 0);
        ctx.lineTo(0, halfW * 1.15);
        ctx.lineTo(-len * 0.12, 0);
        ctx.closePath();
        ctx.fill();

        ctx.fillStyle = "#ffffff";
        ctx.globalAlpha = fade;
        ctx.beginPath();
        ctx.ellipse(len * 0.18, 0, len * 0.22, halfW * 0.42, 0, 0, Math.PI * 2);
        ctx.fill();
        ctx.restore();
      }
    }
  }

  _drawSocketPins(ctx, socketScreens) {
    const showAll = Boolean(this.showSocketPins);
    for (let i = 0; i < socketScreens.length; i++) {
      const proj = socketScreens[i];
      const isSelected = Boolean(this.selectedSocketId && proj.id === this.selectedSocketId);
      if (!showAll && !isSelected) continue;

      const x = proj.x;
      const y = proj.y;
      const col = proj.color || "#38e8ff";

      ctx.save();
      ctx.translate(x, y);

      // Directional aim arrow along 3D projected screenAngle
      const arrLen = isSelected ? 15 : 11;
      ctx.save();
      ctx.rotate(proj.screenAngle);
      ctx.strokeStyle = isSelected ? "#f2a93b" : col;
      ctx.lineWidth = isSelected ? 2 : 1.5;
      ctx.beginPath();
      ctx.moveTo(0, 0);
      ctx.lineTo(arrLen, 0);
      ctx.lineTo(arrLen - 4, -3);
      ctx.moveTo(arrLen, 0);
      ctx.lineTo(arrLen - 4, 3);
      ctx.stroke();
      ctx.restore();

      // Occluded subtle dashed ring
      if (proj.occluded) {
        ctx.strokeStyle = "rgba(255, 255, 255, 0.55)";
        ctx.lineWidth = 1.2;
        ctx.setLineDash([3, 2]);
        ctx.beginPath();
        ctx.arc(0, 0, isSelected ? 8.5 : 6.5, 0, Math.PI * 2);
        ctx.stroke();
        ctx.setLineDash([]);
      }

      // Selection highlight ring
      if (isSelected) {
        ctx.strokeStyle = "#f2a93b";
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.arc(0, 0, 7, 0, Math.PI * 2);
        ctx.stroke();
      }

      // Pin core
      ctx.fillStyle = col;
      ctx.strokeStyle = "#0b0e14";
      ctx.lineWidth = 1.4;
      ctx.beginPath();
      ctx.arc(0, 0, isSelected ? 4.2 : 3.4, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.restore();
    }
  }

  _drawPivotOverlay(ctx, cx, cy, yawRad, squashY, zoom, screenEffStep) {
    if (!this._pivotOverlay?.enabled || !this._pivotOverlay.partId || !this._lastResolvedById) return;
    const node = this._lastResolvedById.get(this._pivotOverlay.partId);
    if (!node || !this._isPartVisible(node.part)) return;

    const cosY = Math.cos(yawRad);
    const sinY = Math.sin(yawRad);
    const rx = node.worldX * cosY - node.worldY * sinY;
    const ry = node.worldX * sinY + node.worldY * cosY;
    const sx = cx + rx * zoom;
    const syGround = cy + ry * squashY * zoom;

    const z0 = node.effZOffset;
    const spf = Math.max(1, node.slicesPerFrame || 1);
    const z1 = z0 + spf;
    const zMid = z0 + this._pivotOverlay.pivotZFrac * spf;

    const yBot = syGround - z0 * screenEffStep;
    const yMid = syGround - zMid * screenEffStep;
    const yTop = syGround - (z1 + 2) * screenEffStep;

    ctx.save();
    ctx.strokeStyle = "rgba(242, 169, 59, 0.88)";
    ctx.lineWidth = 1.6;
    ctx.setLineDash([4, 3]);
    ctx.beginPath();
    ctx.moveTo(sx, yBot + 4);
    ctx.lineTo(sx, yTop - 6);
    ctx.stroke();
    ctx.setLineDash([]);

    const ringR = Math.max(12, Math.min(28, 16 * Math.sqrt(Math.max(0.5, zoom))));
    ctx.strokeStyle = "rgba(45, 212, 240, 0.85)";
    ctx.lineWidth = 1.4;
    ctx.beginPath();
    ctx.ellipse(sx, yMid, ringR, Math.max(4, ringR * squashY), 0, 0, Math.PI * 2);
    ctx.stroke();

    const totalAngle = yawRad + (node.worldYaw || 0);
    const hx = -Math.sin(totalAngle) * (ringR + 6);
    const hy = Math.cos(totalAngle) * (ringR + 6) * squashY;
    ctx.strokeStyle = "rgba(242, 169, 59, 0.95)";
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.moveTo(sx, yMid);
    ctx.lineTo(sx + hx, yMid + hy);
    ctx.stroke();

    ctx.strokeStyle = "rgba(255, 255, 255, 0.92)";
    ctx.lineWidth = 1.4;
    ctx.beginPath();
    ctx.moveTo(sx - 7, yMid);
    ctx.lineTo(sx + 7, yMid);
    ctx.moveTo(sx, yMid - 7);
    ctx.lineTo(sx, yMid + 7);
    ctx.stroke();

    ctx.fillStyle = "#f2a93b";
    ctx.strokeStyle = "#0e1116";
    ctx.lineWidth = 1.6;
    ctx.beginPath();
    ctx.arc(sx, yMid, 4.2, 0, Math.PI * 2);
    ctx.fill();
    ctx.stroke();
    ctx.restore();
  }

  _getEffectiveZOffset(part) {
    const live = part._liveTransform;
    return (Number(part.z_offset) || 0) + (live && live.dz !== undefined ? Math.round(Number(live.dz) || 0) : 0);
  }

  _getEffectiveMotion(part) {
    const live = part._liveTransform;
    return (live && live.motion) ? live.motion : part.motion;
  }

  _isPartVisible(part) {
    if (!part) return false;
    const seen = new Set();
    let cur = part;
    while (cur && !seen.has(cur.id)) {
      seen.add(cur.id);
      if (this.hideUpperParts && cur.id !== "base_hull") return false;
      if (this.partVisibility[cur.id] === false) return false;
      const live = cur._liveTransform || null;
      const rawParentId = live && live.parentId !== undefined ? live.parentId : cur.parent_id;
      if (!rawParentId) break;
      const parentPart = this.parts.find((p) => p.id === rawParentId);
      if (!parentPart) {
        if (this.partVisibility[rawParentId] === false) return false;
        break;
      }
      cur = parentPart;
    }
    return true;
  }

  _recomputeMaxZ() {
    let computedMaxZ = Math.max(1, Number(this._payloadSliceCount) || 0);
    for (const part of this.parts) {
      const zTop = this._getEffectiveZOffset(part) + (part.slices_per_frame || part.slice_count || 1);
      if (zTop > computedMaxZ) computedMaxZ = zTop;
    }
    this.maxZ = Math.max(1, computedMaxZ);
    return this.maxZ;
  }

  /**
   * Live 0ms transform preview override for a part/layer during slider drag.
   * Cleared automatically on next full setPreviewData() load.
   */
  setLayerLiveTransform(partId, patch) {
    if (!partId) return;
    const prevMaxZ = this.maxZ;
    const wasAtTop = this.zCutaway >= prevMaxZ;
    let matched = false;

    for (const part of this.parts) {
      if (part.id !== partId) continue;
      matched = true;
      if (patch === null) {
        part._liveTransform = null;
      } else {
        const next = { ...(part._liveTransform || {}), ...patch };
        if (patch.motion !== undefined) {
          next.motion = patch.motion
            ? normalizeMotionSpec(patch.motion, part.motion_type)
            : null;
        }
        part._liveTransform = next;
      }
    }
    if (!matched) return;

    this._recomputeMaxZ();
    if (wasAtTop || this.zCutaway > this.maxZ) {
      this.zCutaway = this.maxZ;
    }
    if (this.maxZ !== prevMaxZ && this.callbacks.onSliceRangeChange) {
      this.callbacks.onSliceRangeChange(this.zCutaway, this.maxZ);
    }
    this.requestRender();
  }

  clearLayerLiveTransforms() {
    const prevMaxZ = this.maxZ;
    const wasAtTop = this.zCutaway >= prevMaxZ;
    for (const part of this.parts) {
      part._liveTransform = null;
    }
    this._recomputeMaxZ();
    if (wasAtTop || this.zCutaway > this.maxZ) {
      this.zCutaway = this.maxZ;
    }
    if (this.maxZ !== prevMaxZ && this.callbacks.onSliceRangeChange) {
      this.callbacks.onSliceRangeChange(this.zCutaway, this.maxZ);
    }
    this.requestRender();
  }

  setInteractionMode(mode = "camera") {
    const valid = (mode === "layer" || mode === "pivot" || mode === "socket") ? mode : "camera";
    this._interactionMode = valid;
    this.canvas.classList.toggle("layer-drag-active", valid !== "camera");
    if (this.canvas.dataset) this.canvas.dataset.dragMode = valid;
    if (valid === "camera") {
      for (const ptr of this._activePointers.values()) {
        if (ptr.mode === "layer" || ptr.mode === "pivot" || ptr.mode === "socket") {
          ptr.mode = "orbit";
        }
      }
    }
  }

  setLayerXyDragMode(enabled) {
    this.setInteractionMode(enabled ? "layer" : "camera");
  }

  setLayerDragMode(enabled, partId = null, callbacks = {}) {
    const nextEnabled = !!enabled;
    this._layerDragState = nextEnabled
      ? { enabled: true, partId: partId || null, callbacks: callbacks || {} }
      : { enabled: false, partId: null, callbacks: {} };
    this.setInteractionMode(nextEnabled ? "layer" : "camera");
  }

  getPartBoundsInfo(partId) {
    const part = this.parts.find((p) => p.id === partId);
    if (!part) return null;
    const live = part._liveTransform;
    const zOffset = this._getEffectiveZOffset(part);
    const spf = part.slices_per_frame || part.slice_count || 1;
    const ax = (part.attach_offset_xy[0] || 0) + (Number(live?.dx) || 0);
    const ay = (part.attach_offset_xy[1] || 0) + (Number(live?.dy) || 0);
    const anchor = (live && Array.isArray(live.localAnchorXy))
      ? [Number(live.localAnchorXy[0]) || 0, Number(live.localAnchorXy[1]) || 0]
      : [...(part.local_anchor_xy || [0, 0])];
    return {
      z_offset: zOffset,
      slices_per_frame: spf,
      z_top: zOffset + spf,
      pivot_xy: [...part.pivot_xy],
      attach_offset_xy: [ax, ay],
      local_anchor_xy: anchor,
      parent_id: live && live.parentId !== undefined ? live.parentId : part.parent_id,
      frame_count: part.frame_count || 1,
      slice_count: part.slice_count || 1
    };
  }

  _projectScreenDeltaToWorld(dx, dy) {
    const effectiveZoom = this.crispPixels
      ? Math.max(1, Math.min(6, Math.round(this.zoom)))
      : Math.max(0.25, this.zoom);
    const yawRad = (this.yawDeg * Math.PI) / 180;
    const pitchRad = (this.pitchDeg * Math.PI) / 180;
    const cosY = Math.cos(yawRad);
    const sinY = Math.sin(yawRad);
    const squashY = Math.max(0.15, Math.sin(pitchRad));

    const dRx = dx / effectiveZoom;
    const dRy = dy / (effectiveZoom * squashY);
    return {
      dWorldX: dRx * cosY + dRy * sinY,
      dWorldY: -dRx * sinY + dRy * cosY
    };
  }

  _projectScreenDeltaToPartLocal(dx, dy, partId) {
    const { dWorldX, dWorldY } = this._projectScreenDeltaToWorld(dx, dy);

    let pYaw = 0;
    if (partId) {
      const resolved = this._lastResolvedById || this._resolveWorldTransforms();
      const node = resolved.get(partId);
      if (node && node.parentId) {
        const pNode = resolved.get(node.parentId);
        if (pNode) pYaw = pNode.worldYaw || 0;
      }
    }
    const cosP = Math.cos(pYaw);
    const sinP = Math.sin(pYaw);
    return {
      dLocalX: dWorldX * cosP + dWorldY * sinP,
      dLocalY: -dWorldX * sinP + dWorldY * cosP
    };
  }

  /**
   * Capture a shallow decoded-state snapshot for 0ms Hold A/B comparison (zero pixel copying).
   */
  _captureDecodedSnapshot() {
    return {
      parts: this.parts ? this.parts.slice() : [],
      maxZ: this.maxZ,
      minZ: 0,
      scaleUsed: this.scaleUsed,
      canonicalDz: this.canonicalDz,
      canonicalSize: Array.isArray(this.canonicalSize) ? this.canonicalSize.slice() : [96, 96, 48],
      workingSize: Array.isArray(this.workingSize) ? this.workingSize.slice() : [96, 96, 48],
      worldW: this.workingSize?.[0] || 64,
      worldD: this.workingSize?.[1] || 64,
      worldH: this.workingSize?.[2] || 48,
      baseZScale: this._baseZScale,
      baseSliceCount: this._baseSliceCount,
      payloadSliceCount: this._payloadSliceCount,
      zScale: this.zScale,
      normalConvention: this.normalConvention,
      paletteLock: this.paletteLock
        ? { ...this.paletteLock, colors: Array.isArray(this.paletteLock.colors) ? this.paletteLock.colors.slice() : [] }
        : { enabled: false, paletteId: "", colors: [] },
      paletteLut: this._paletteLut,
      pivotOrigin: null,
      rawData: this._lastRawData || null
    };
  }

  _applyDecodedSnapshot(snap) {
    if (!snap) return;
    this.parts = snap.parts ? snap.parts.slice() : [];
    this.maxZ = Math.max(1, Number(snap.maxZ) || 1);
    this.scaleUsed = Number(snap.scaleUsed) || 1.0;
    this.canonicalDz = Number(snap.canonicalDz) > 0 ? Number(snap.canonicalDz) : 0;
    if (Array.isArray(snap.canonicalSize)) this.canonicalSize = snap.canonicalSize.slice();
    if (Array.isArray(snap.workingSize)) this.workingSize = snap.workingSize.slice();
    this._baseZScale = Number(snap.baseZScale) || 1.0;
    this._baseSliceCount = Math.max(1, Number(snap.baseSliceCount) || this.maxZ);
    this._payloadSliceCount = Number(snap.payloadSliceCount) || 0;
    if (snap.zScale !== undefined) this.zScale = Number(snap.zScale) || 1.0;
    if (snap.normalConvention) this.normalConvention = snap.normalConvention;
    if (snap.paletteLock) {
      this.paletteLock = {
        ...snap.paletteLock,
        colors: Array.isArray(snap.paletteLock.colors) ? snap.paletteLock.colors.slice() : []
      };
    }
    this._paletteLut = snap.paletteLut || null;
    this._lastRawData = snap.rawData || null;
    this._lastResolvedById = null;
  }

  hasCompareSnapshot() {
    return Boolean(this._prevSnapshot);
  }

  clearCompareSnapshot() {
    if (this._compareABActive) {
      this.setCompareAB(false);
    }
    this._prevSnapshot = null;
    this._savedCurrentSnapshot = null;
    this.onCompareAvailabilityChange?.(false);
  }

  setCompareAB(active) {
    if (active) {
      if (!this._prevSnapshot || this._compareABActive) return false;
      this._savedCurrentSnapshot = this._captureDecodedSnapshot();
      this._applyDecodedSnapshot(this._prevSnapshot);
      this._compareABActive = true;
      this._needsRender = false;
      this.render();
      return true;
    }
    if (!this._compareABActive) return false;
    if (this._savedCurrentSnapshot) {
      this._applyDecodedSnapshot(this._savedCurrentSnapshot);
    }
    this._savedCurrentSnapshot = null;
    this._compareABActive = false;
    this._needsRender = false;
    this.render();
    return true;
  }

  /**
   * Composite occupied alpha across visible parts at 1-based z onto a reusable RGBA scratch canvas
   * for the Tomographic TOP view cross-section overlay.
   */
  getBakedSliceOverlayForTop(zOneBased) {
    const baseHull =
      this.parts.find((p) => p.id === "base_hull" && p.grid_size?.[0] > 0 && p.grid_size?.[1] > 0) ||
      this.parts.find((p) => p.grid_size?.[0] > 0 && p.grid_size?.[1] > 0) ||
      null;
    const gw = Math.max(1, Math.round(baseHull ? baseHull.grid_size[0] : (this.workingSize?.[0] || 64)));
    const gd = Math.max(1, Math.round(baseHull ? baseHull.grid_size[1] : (this.workingSize?.[1] || 64)));
    const total = gw * gd;

    if (this._topSliceCanvas.width !== gw || this._topSliceCanvas.height !== gd) {
      this._topSliceCanvas.width = gw;
      this._topSliceCanvas.height = gd;
      this._topSliceImgData = null;
    }
    if (this._topSliceOcc.length !== total) {
      this._topSliceOcc = new Uint8Array(total);
    } else {
      this._topSliceOcc.fill(0);
    }
    if (!this._topSliceImgData || this._topSliceImgData.width !== gw || this._topSliceImgData.height !== gd) {
      this._topSliceImgData = this._topSliceCtx.createImageData(gw, gd);
    }

    const occ = this._topSliceOcc;
    const out = this._topSliceImgData.data;
    out.fill(0);

    if (!this.parts || this.parts.length === 0) {
      this._topSliceCtx.putImageData(this._topSliceImgData, 0, 0);
      return { canvas: this._topSliceCanvas, gridW: gw, gridD: gd, hasPixels: false };
    }

    const maxZ = Math.max(1, Number(this.maxZ) || 1);
    const z = Math.max(1, Math.min(maxZ, Math.round(Number(zOneBased) || 1)));
    const resolved = this._lastResolvedById || this._resolveWorldTransforms();
    let hasPixels = false;

    for (const part of this.parts) {
      if (!this._isPartVisible(part) || !part.colorData || !part.geom) continue;
      const zOff = Math.round(this._getEffectiveZOffset(part) || 0);
      const spf = Math.max(1, Number(part.slices_per_frame || part.slice_count || 1));
      const localZ = (z - 1) - zOff;
      if (localZ < 0 || localZ >= spf) continue;

      const cols = Math.max(1, part.grid_cols || 1);
      const col = localZ % cols;
      const row = Math.floor(localZ / cols);
      const sx0 = part.geom.originX + col * part.geom.strideX;
      const sy0 = part.geom.originY + row * part.geom.strideY;
      const atlasW = part.colorData.width;
      const atlasH = part.colorData.height;
      const sw = Math.max(0, Math.min(part.slice_w, atlasW - sx0));
      const sh = Math.max(0, Math.min(part.slice_h, atlasH - sy0));
      if (sw <= 0 || sh <= 0) continue;

      // Cut parts share the base grid directly via tight_box_xy; external layers fall back to world placement
      const sameGrid =
        part.id === "base_hull" ||
        part.source_kind === "cut_part" ||
        (part.grid_size?.[0] === gw && part.grid_size?.[1] === gd);
      let ox;
      let oy;
      if (sameGrid) {
        ox = Math.round(Number(part.tight_box_xy?.[0]) || 0);
        oy = Math.round(Number(part.tight_box_xy?.[1]) || 0);
      } else {
        const node = resolved?.get(part.id);
        const wx = node ? node.worldX : (Number(part.attach_offset_xy?.[0]) || 0);
        const wy = node ? node.worldY : (Number(part.attach_offset_xy?.[1]) || 0);
        const [px, py] = this._getEffectivePivotXy(part);
        ox = Math.round(gw * 0.5 + wx - px);
        oy = Math.round(gd * 0.5 + wy - py);
      }

      const src = part.colorData.data;
      for (let py = 0; py < sh; py++) {
        const gy = oy + py;
        if (gy < 0 || gy >= gd) continue;
        const atlasRow = (sy0 + py) * atlasW;
        const gridRow = gy * gw;
        for (let px = 0; px < sw; px++) {
          const gx = ox + px;
          if (gx < 0 || gx >= gw) continue;
          if (src[((atlasRow + sx0 + px) << 2) + 3] > 0) {
            occ[gridRow + gx] = 1;
            hasPixels = true;
          }
        }
      }
    }

    if (hasPixels) {
      for (let y = 0; y < gd; y++) {
        const rowOff = y * gw;
        for (let x = 0; x < gw; x++) {
          const idx = rowOff + x;
          if (!occ[idx]) continue;
          const isEdge =
            x === 0 || occ[idx - 1] === 0 ||
            x === gw - 1 || occ[idx + 1] === 0 ||
            y === 0 || occ[idx - gw] === 0 ||
            y === gd - 1 || occ[idx + gw] === 0;
          const p = idx << 2;
          if (isEdge) {
            out[p] = 245;
            out[p + 1] = 178;
            out[p + 2] = 72;
            out[p + 3] = 242;
          } else {
            out[p] = 229;
            out[p + 1] = 155;
            out[p + 2] = 50;
            out[p + 3] = 41;
          }
        }
      }
    }

    this._topSliceCtx.putImageData(this._topSliceImgData, 0, 0);
    return { canvas: this._topSliceCanvas, gridW: gw, gridD: gd, hasPixels };
  }

  /**
   * Direct zero-fetch atlas metadata + already-loaded Image references for the Live Atlas Inspector.
   */
  getAtlasInspectorData() {
    const parts = (this.parts || []).map((p) => ({
      id: p.id,
      name: p.name || p.id,
      slice_w: Number(p.slice_w) || 0,
      slice_h: Number(p.slice_h) || 0,
      slice_count: Number(p.slice_count) || 0,
      frame_count: Math.max(1, Number(p.frame_count) || 1),
      slices_per_frame: Math.max(1, Number(p.slices_per_frame || p.slice_count || 1)),
      z_offset: Math.round(this._getEffectiveZOffset(p) || 0),
      grid_cols: Math.max(1, Number(p.grid_cols) || 1),
      grid_rows: Math.max(1, Number(p.grid_rows) || 1),
      cell_padding: Number(p.cell_padding) || 0,
      geom: p.geom ? { ...p.geom } : null,
      images: {
        color: p.colorImg || null,
        normal: p.normalImg || null,
        emissive: p.emissiveImg || null,
        team: p.teamImg || null
      }
    }));
    return {
      maxZ: Math.max(1, Number(this.maxZ) || 1),
      scaleUsed: Number(this.scaleUsed) || 1.0,
      parts
    };
  }

  /**
   * Load actual server-baked preview response containing slice atlas PNGs for every BakedPart.
   */
  async setPreviewData(data, options = {}) {
    const assetId = options?.assetId || data?.asset_id || null;
    if (this._compareABActive) {
      this.setCompareAB(false);
    }
    const isAssetSwitch = Boolean(assetId && this._currentAssetId && assetId !== this._currentAssetId);
    if (isAssetSwitch) {
      this._prevSnapshot = null;
      this._savedCurrentSnapshot = null;
      this._currentAssetId = assetId;
      this.onCompareAvailabilityChange?.(false);
    }

    const token = ++this._loadToken;
    const prevMaxZ = this.maxZ;
    const wasAtTop = this.zCutaway >= prevMaxZ;

    const rawParts = Array.isArray(data.parts) ? data.parts : [];

    const loaded = await Promise.all(rawParts.map(async (p) => {
      const [colorImg, normalImg, emissiveImg, teamImg] = await Promise.all([
        loadImage(p.color_url),
        loadImage(p.normal_url),
        loadImage(p.emissive_url),
        loadImage(p.team_url)
      ]);
      if (token !== this._loadToken) return null;

      const zOff = Number(p.z_offset ?? p.z_start ?? 0);
      const sCount = Math.max(1, Number(p.slice_count || 1));
      const frameCount = Math.max(1, Number(p.frame_count ?? p.motion?.frame_count ?? 1) || 1);
      const slicesPerFrame = Math.max(
        1,
        Number(p.slices_per_frame || Math.floor(sCount / frameCount) || 1)
      );
      const motion = normalizeMotionSpec(p.motion, p.motion_type || "static");
      const rawParent = p.parent_id;
      const parentId = (rawParent === null || rawParent === "")
        ? null
        : (rawParent !== undefined ? String(rawParent) : (p.id === "base_hull" ? null : "base_hull"));
      const localAnchorXy = (Array.isArray(p.local_anchor_xy) && p.local_anchor_xy.length >= 2)
        ? [Number(p.local_anchor_xy[0]) || 0, Number(p.local_anchor_xy[1]) || 0]
        : [0, 0];
      const gridSize = (Array.isArray(p.grid_size) && p.grid_size.length >= 2)
        ? [Number(p.grid_size[0]) || 0, Number(p.grid_size[1]) || 0]
        : [0, 0];
      const tightBoxXy = (Array.isArray(p.tight_box_xy) && p.tight_box_xy.length >= 4)
        ? [
            Number(p.tight_box_xy[0]) || 0,
            Number(p.tight_box_xy[1]) || 0,
            Number(p.tight_box_xy[2]) || 0,
            Number(p.tight_box_xy[3]) || 0
          ]
        : [0, 0, Number(p.slice_w) || 0, Number(p.slice_h) || 0];
      const bakedLayerScale = (Number.isFinite(Number(p.baked_layer_scale)) && Number(p.baked_layer_scale) > 0)
        ? Number(p.baked_layer_scale)
        : 1.0;
      const pivotZLocal = (p.pivot_z_local !== null && p.pivot_z_local !== undefined && Number.isFinite(Number(p.pivot_z_local)))
        ? Number(p.pivot_z_local)
        : null;
      const zBaseLocal = Number.isFinite(Number(p.z_base_local)) ? Number(p.z_base_local) : 0.0;

      const refImg = colorImg || normalImg || emissiveImg || teamImg;
      const imgW = refImg ? (refImg.naturalWidth || refImg.width) : p.slice_w;
      const imgH = refImg ? (refImg.naturalHeight || refImg.height) : p.slice_h;
      const geom = resolveAtlasCellGeometry(
        imgW,
        imgH,
        p.grid_cols || 1,
        p.grid_rows || 1,
        p.slice_w,
        p.slice_h,
        p.cell_padding || 0
      );

      const compCanvas = document.createElement("canvas");
      compCanvas.width = imgW;
      compCanvas.height = imgH;

      return {
        id: p.id,
        name: p.name || p.id,
        color: p.color ? String(p.color) : "",
        motion_type: p.motion_type || "static",
        parent_id: parentId,
        local_anchor_xy: localAnchorXy,
        base_yaw_deg: Number(p.base_yaw_deg ?? p.yaw_deg ?? 0) || 0,
        motion,
        frame_count: frameCount,
        slices_per_frame: slicesPerFrame,
        source_kind: String(p.source_kind || "cut_part"),
        _liveTransform: null,
        slice_w: p.slice_w,
        slice_h: p.slice_h,
        slice_count: sCount,
        z_start: Number(p.z_start ?? zOff),
        z_end: Number(p.z_end ?? (zOff + slicesPerFrame)),
        z_offset: zOff,
        pivot_xy: p.pivot_xy || [p.slice_w / 2, p.slice_h / 2],
        attach_offset_xy: p.attach_offset_xy || [0, 0],
        grid_size: gridSize,
        tight_box_xy: tightBoxXy,
        baked_layer_scale: bakedLayerScale,
        pivot_z_local: pivotZLocal,
        z_base_local: zBaseLocal,
        grid_cols: Math.max(1, p.grid_cols || 1),
        grid_rows: Math.max(1, p.grid_rows || 1),
        cell_padding: p.cell_padding || 0,
        geom,
        colorImg,
        normalImg,
        emissiveImg,
        teamImg,
        colorData: getImageDataFromImg(colorImg),
        normalData: getImageDataFromImg(normalImg),
        emissiveData: getImageDataFromImg(emissiveImg),
        teamData: getImageDataFromImg(teamImg),
        shadowCanvas: buildShadowSilhouetteCanvas(colorImg),
        compCanvas,
        compCtx: compCanvas.getContext("2d")
      };
    }));

    if (token !== this._loadToken) return;

    if (!isAssetSwitch && this.parts && this.parts.length > 0 && !options?.skipSnapshot) {
      this._prevSnapshot = this._captureDecodedSnapshot();
    }
    if (assetId) {
      this._currentAssetId = assetId;
    }

    this.canonicalSize = data.canonical_size || [96, 96, 48];
    this.workingSize = data.working_size || this.canonicalSize;
    this.scaleUsed = Number(data.scale_used) || 1.0;
    if (options.zScale !== undefined) this.zScale = Number(options.zScale) || 1.0;
    if (options.normalConvention) this.normalConvention = options.normalConvention;

    this.canonicalDz = Number(data.canonical_dz) > 0 ? Number(data.canonical_dz) : 0;
    this._baseZScale = Number(data.z_scale ?? options.zScale ?? this.zScale) || 1.0;
    this._payloadSliceCount = Number(data.slice_count) || 0;
    if (data.palette_lock && typeof data.palette_lock === "object") {
      const pl = data.palette_lock;
      const enabled = Boolean(pl.enabled);
      const colors = Array.isArray(pl.colors) ? pl.colors.slice() : [];
      this.paletteLock = {
        enabled,
        paletteId: String(pl.palette_id ?? pl.paletteId ?? ""),
        colors
      };
      this._paletteLut = enabled && colors.length >= 2 ? buildOklabPaletteLut32(colors) : null;
    }
    this._lastRawData = data;

    this.parts = loaded.filter(Boolean);
    this._lastResolvedById = null;
    this._recomputeMaxZ();
    this._baseSliceCount = Math.max(1, Number(data.base_slice_count || data.slice_count || this.maxZ));
    if (wasAtTop || this.zCutaway > this.maxZ) {
      this.zCutaway = this.maxZ;
    }

    if (options.autoFit) {
      this._autoFitZoom();
    }

    this._recompositeAllParts();
    if (this.callbacks.onSliceRangeChange) {
      this.callbacks.onSliceRangeChange(this.zCutaway, this.maxZ);
    }
    this.onCompareAvailabilityChange?.(Boolean(this._prevSnapshot));
    this._notifyCameraChange();
    this.requestRender();
  }

  /**
   * Pre-composites each part's active atlas canvas according to:
   * mapMode, Live Team Color Swap, real-time Normal-driven Dynamic Sun, and Emissive Glow.
   * Keeps 360° orbiting locked at a silky-smooth 60 FPS!
   */
  _recompositeAllParts() {
    const teamRgb = TEAM_COLORS[this.teamColor] || null;
    const azRad = (this.sunAzDeg * Math.PI) / 180;
    const elRad = (this.sunElevDeg * Math.PI) / 180;
    const lx = Math.cos(elRad) * Math.cos(azRad);
    const ly = Math.cos(elRad) * Math.sin(azRad);
    const lz = Math.sin(elRad);
    const flipY = this.normalConvention === "directx";

    for (const part of this.parts) {
      const ctx = part.compCtx;
      const w = part.compCanvas.width;
      const h = part.compCanvas.height;
      ctx.clearRect(0, 0, w, h);

      if (this.mapMode === "normal") {
        if (part.normalImg) ctx.drawImage(part.normalImg, 0, 0);
        continue;
      }
      if (this.mapMode === "emissive") {
        if (part.emissiveImg) ctx.drawImage(part.emissiveImg, 0, 0);
        continue;
      }
      if (this.mapMode === "team") {
        if (part.teamImg) ctx.drawImage(part.teamImg, 0, 0);
        continue;
      }

      // Diffuse or Final Lit mode
      if (!part.colorData) {
        if (part.colorImg) ctx.drawImage(part.colorImg, 0, 0);
        continue;
      }

      const useSun = this.mapMode === "final" && this.dynamicSun && !!part.normalData;
      const useEmissive = this.mapMode === "final" && !!part.emissiveData;
      const useTeam = !!teamRgb && !!part.teamData;
      const lut = (useSun && this._paletteLut?.lut) ? this._paletteLut.lut : null;

      // Fast path when no per-pixel modulation is active
      if (!useSun && !useEmissive && !useTeam) {
        ctx.drawImage(part.colorImg, 0, 0);
        continue;
      }

      const src = part.colorData.data;
      const norm = part.normalData ? part.normalData.data : null;
      const emis = part.emissiveData ? part.emissiveData.data : null;
      const team = part.teamData ? part.teamData.data : null;

      const outImg = ctx.createImageData(w, h);
      const dst = outImg.data;
      const len = src.length;

      for (let i = 0; i < len; i += 4) {
        const a = src[i + 3];
        if (a === 0) continue;

        let r = src[i];
        let g = src[i + 1];
        let b = src[i + 2];

        // 1. Live Team Color Swap through team_url mask
        if (useTeam && team[i + 3] > 0) {
          const tStrength = team[i + 3] / 255;
          if (tStrength > 0.02) {
            const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
            const shade = 0.22 + 1.28 * lum;
            const hi = lum > 0.78 ? (lum - 0.78) * 140 : 0;
            const tr = Math.min(255, teamRgb[0] * shade + hi);
            const tg = Math.min(255, teamRgb[1] * shade + hi);
            const tb = Math.min(255, teamRgb[2] * shade + hi);
            const inv = 1 - tStrength;
            r = r * inv + tr * tStrength;
            g = g * inv + tg * tStrength;
            b = b * inv + tb * tStrength;
          }
        }

        // Emissive strength (protects glowing parts from directional darkening)
        let emStr = 0;
        let er = 0, eg = 0, eb = 0;
        if (useEmissive && emis[i + 3] > 0) {
          er = emis[i];
          eg = emis[i + 1];
          eb = emis[i + 2];
          emStr = emis[i + 3] / 255;
        }

        // 2. Real-time Normal-Driven Dynamic Sun Modulation
        if (useSun && norm[i + 3] > 0) {
          const nx = norm[i] / 127.5 - 1.0;
          let ny = norm[i + 1] / 127.5 - 1.0;
          if (flipY) ny = -ny;
          const nz = norm[i + 2] / 127.5 - 1.0;
          const ndotl = Math.max(0, nx * lx + ny * ly + nz * lz);
          const rim = Math.max(0, 1.0 - Math.abs(nz)) * 0.08;
          const sunMul = 0.68 + 0.56 * ndotl + rim;
          const finalMul = sunMul * (1.0 - emStr) + 1.0 * emStr;
          r *= finalMul;
          g *= finalMul;
          b *= finalMul;
        }

        // 3. Subtle Emissive Glow Boost
        if (emStr > 0.04) {
          r += er * 0.34 * emStr;
          g += eg * 0.34 * emStr;
          b += eb * 0.34 * emStr;
        }

        let rr = r > 255 ? 255 : (r < 0 ? 0 : Math.round(r));
        let gg = g > 255 ? 255 : (g < 0 ? 0 : Math.round(g));
        let bb = b > 255 ? 255 : (b < 0 ? 0 : Math.round(b));

        // 4. Oklab 32x32x32 3D-LUT snap for Dynamic Sun + Palette Lock (protecting emissive & team > 0.15)
        if (lut) {
          const emAlpha = emis ? emis[i + 3] : 0;
          const tmAlpha = team ? team[i + 3] : 0;
          if (emAlpha <= 38 && tmAlpha <= 38) {
            const lutIdx = (((rr >> 3) << 10) | ((gg >> 3) << 5) | (bb >> 3)) * 3;
            rr = lut[lutIdx];
            gg = lut[lutIdx + 1];
            bb = lut[lutIdx + 2];
          }
        }

        dst[i] = rr;
        dst[i + 1] = gg;
        dst[i + 2] = bb;
        dst[i + 3] = a;
      }

      ctx.putImageData(outImg, 0, 0);
    }
  }

  _evalPartMotion(part) {
    const motion = this._getEffectiveMotion(part);
    if (!motion || motion.mode === "static") {
      return { yawRad: 0, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
    }

    const dir = motion.direction < 0 ? -1 : 1;
    const speedDegS = Number(motion.speed_deg_s) || 0;
    const sweepDeg = Number(motion.sweep_deg) || 60;
    const speedRad = (speedDegS * Math.PI) / 180;
    const sweepRad = (sweepDeg * Math.PI) / 180;
    const manualRad = (this.turretAngleDeg * Math.PI) / 180;
    const omega = speedRad / Math.max(0.15, sweepRad);

    if (motion.axis === "x" || motion.axis === "y") {
      let angleDeg = 0;
      if (motion.mode === "spin") {
        angleDeg = this.autoAnim ? (dir * speedDegS * this._animTime) : this.turretAngleDeg;
      } else if (motion.mode === "sweep") {
        angleDeg = this.autoAnim
          ? (this.turretAngleDeg + dir * Math.sin(this._animTime * omega) * sweepDeg)
          : this.turretAngleDeg;
      }
      const sym = (motion.symmetry_period === 90 || motion.symmetry_period === 180)
        ? motion.symmetry_period
        : 360;
      const wrapped = ((angleDeg % sym) + sym) % sym;
      const fc = Math.max(1, part.frame_count || 1);
      const frameIdx = fc > 1 ? (Math.floor((wrapped / sym) * fc) % fc) : 0;
      const stepDeg = sym / fc;
      const full360 = ((angleDeg % 360) + 360) % 360;
      const xyAngleRad = ((Math.floor(full360 / stepDeg) * stepDeg) * Math.PI) / 180;
      return { yawRad: 0, frameIdx, xyAxis: motion.axis, xyAngleRad };
    }

    // Z-axis live Canvas rotation
    let yawRad = 0;
    if (motion.mode === "spin") {
      yawRad = this.autoAnim ? (dir * speedRad * this._animTime) : manualRad;
    } else if (motion.mode === "sweep") {
      yawRad = this.autoAnim
        ? (manualRad + dir * Math.sin(this._animTime * omega) * sweepRad)
        : manualRad;
    }
    return { yawRad, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
  }

  _getLocalTransformOverride(part) {
    const live = part._liveTransform || null;
    if (!live) {
      return { zOffset: this._getEffectiveZOffset(part) };
    }
    const loc = {
      zOffset: this._getEffectiveZOffset(part)
    };
    if (live.parentId !== undefined) loc.parentId = live.parentId;
    if (live.dx !== undefined) loc.dx = live.dx;
    if (live.dy !== undefined) loc.dy = live.dy;
    if (live.yawDeg !== undefined) loc.yawDeg = live.yawDeg;
    if (live.scaleRatio !== undefined) loc.scaleRatio = live.scaleRatio;
    if (Array.isArray(live.localAnchorXy)) loc.localAnchorXy = live.localAnchorXy;
    return loc;
  }

  _resolveWorldTransforms() {
    const resolved = resolvePartHierarchyTransforms(
      this.parts,
      (p) => this._evalPartMotion(p),
      {
        unitState: this._unitState,
        recoilScale: this.scaleUsed,
        getLocal: (part) => this._getLocalTransformOverride(part)
      }
    );
    this._lastResolvedById = resolved;
    return resolved;
  }

  setSocketsData(sockets, recoilByPart, selectedSocketId) {
    this.sockets = Array.isArray(sockets) ? sockets.map((s) => ({ ...s })) : [];
    this.recoilByPart = (recoilByPart && typeof recoilByPart === "object") ? { ...recoilByPart } : {};
    if (selectedSocketId !== undefined) {
      this.selectedSocketId = selectedSocketId ? String(selectedSocketId) : null;
    }
    this.requestRender();
  }

  getUnitState() {
    return this._unitState;
  }

  stepRecoil(dtSec) {
    const recMap = this._unitState?.recoilByPart;
    const hadActive = Boolean(recMap && Object.keys(recMap).length > 0);
    stepUnitState(this._unitState, dtSec);
    const stillActive = Boolean(recMap && Object.keys(recMap).length > 0);
    if (hadActive || stillActive) {
      this._needsRender = true;
    }
    return stillActive;
  }

  _computeCameraMetrics(cssW = this._cssW || 1, cssH = this._cssH || 1) {
    const yawRad = (this.yawDeg * Math.PI) / 180;
    const pitchRad = (this.pitchDeg * Math.PI) / 180;
    const cosY = Math.cos(yawRad);
    const sinY = Math.sin(yawRad);
    const squashY = Math.sin(pitchRad);
    const cosP = Math.cos(pitchRad);

    const wW = this.workingSize[0] || 64;
    const wD = this.workingSize[1] || 64;
    const wH = this.workingSize[2] || 48;

    const effectiveZoom = this.crispPixels
      ? Math.max(1, Math.min(6, Math.round(this.zoom)))
      : this.zoom;

    // Physical height per slice in working pixels
    const worldDzPerSlice = (this.canonicalDz > 0)
      ? this.canonicalDz * (this.zScale / (this._baseZScale || 1.0))
      : (wH / Math.max(1, this._baseSliceCount || this.maxZ)) * this.zScale;
    const nativeFullStep = worldDzPerSlice * cosP;
    const screenFullStep = nativeFullStep * effectiveZoom;
    const screenFullStackH = this.maxZ * screenFullStep;
    // Adaptively cap peak visual spread so tall/zoomed stacks remain cleanly framed while normal views open dramatically
    const maxFitSpread = Math.max(2.5, Math.min(SLICE_SPREAD_MAX, (cssH * 0.88) / Math.max(1, screenFullStackH)));
    const spreadFrac = (this.sliceSpread - 1.0) / Math.max(0.001, SLICE_SPREAD_MAX - 1.0);
    const effectiveSpread = 1.0 + spreadFrac * (maxFitSpread - 1.0);
    const nativeEffStep = nativeFullStep * this.restackSpacing * effectiveSpread;
    const screenEffStep = nativeEffStep * effectiveZoom;
    const spreadExtraH = Math.max(0, this.maxZ * screenEffStep - screenFullStackH);

    // Ground center anchored firmly to full-height footprint, smoothly lowering slightly during Slice-Spread so top slices stay framed
    const { centerX } = this._getUncoveredRect(cssW, cssH);
    const rawCx = centerX + this.panX;
    const rawCy = cssH * 0.52 + screenFullStackH * 0.34 + Math.min(cssH * 0.38, spreadExtraH * 0.48) + this.panY;
    const cx = this.crispPixels ? Math.round(rawCx) : rawCx;
    const cy = this.crispPixels ? Math.round(rawCy) : rawCy;

    return {
      cssW,
      cssH,
      yawRad,
      pitchRad,
      cosY,
      sinY,
      squashY,
      cosP,
      wW,
      wD,
      wH,
      effectiveZoom,
      worldDzPerSlice,
      nativeFullStep,
      screenFullStep,
      screenFullStackH,
      effectiveSpread,
      nativeEffStep,
      screenEffStep,
      cx,
      cy
    };
  }

  resolveSocketScreenPositions(opts = {}) {
    const sockets = Array.isArray(opts.sockets) ? opts.sockets : this.sockets;
    if (!sockets || sockets.length === 0 || !this.parts || this.parts.length === 0) {
      return [];
    }
    const metrics = this._computeCameraMetrics(opts.cssW ?? (this._cssW || 1), opts.cssH ?? (this._cssH || 1));
    const yawRad = opts.yawDeg !== undefined ? (Number(opts.yawDeg) * Math.PI) / 180 : metrics.yawRad;
    const pitchRad = opts.pitchDeg !== undefined ? (Number(opts.pitchDeg) * Math.PI) / 180 : metrics.pitchRad;
    const zoom = opts.zoom !== undefined ? Number(opts.zoom) : metrics.effectiveZoom;
    const cx = opts.cx !== undefined ? Number(opts.cx) : metrics.cx;
    const cy = opts.cy !== undefined ? Number(opts.cy) : metrics.cy;
    const worldDzPerSlice = opts.worldDzPerSlice !== undefined ? Number(opts.worldDzPerSlice) : metrics.worldDzPerSlice;
    const screenEffStep = opts.screenEffStep !== undefined ? Number(opts.screenEffStep) : metrics.screenEffStep;
    const pxScale = opts.pxScale !== undefined ? Number(opts.pxScale) : this.scaleUsed;
    const resolvedById = opts.resolvedById || this._resolveWorldTransforms();

    const out = [];
    for (const sock of sockets) {
      const worldPos = resolveSocketWorldPos(sock, resolvedById, {
        worldDzPerSlice,
        scaleUsed: this.scaleUsed,
        zScale: this.zScale,
        canonicalDz: this.canonicalDz,
        useExportedLocal: false
      });
      if (!worldPos) continue;
      const pNode = resolvedById.get(worldPos.parentId);
      if (pNode && pNode.part && !this._isPartVisible(pNode.part)) continue;
      const proj = projectSocketToScreen(worldPos, resolvedById, {
        cx,
        cy,
        totalYaw: yawRad,
        pitchRad,
        zoom,
        worldDzPerSlice,
        screenEffStep,
        pxScale,
        drawLayer: sock.draw_layer ?? sock.drawLayer ?? "auto",
        getPivotXy: (p) => this._getEffectivePivotXy(p)
      });
      if (!proj) continue;
      out.push({
        id: String(sock.id || ""),
        name: String(sock.name || sock.id || ""),
        kind: String(sock.kind || "muzzle"),
        color: String(sock.color || "#38e8ff"),
        draw_layer: String(sock.draw_layer ?? sock.drawLayer ?? "auto"),
        fire_group: String(sock.fire_group ?? sock.fireGroup ?? "main"),
        fire_order: Number(sock.fire_order ?? sock.fireOrder ?? 0) || 0,
        parentId: worldPos.parentId,
        ...proj,
        socket: sock
      });
    }
    return out;
  }

  triggerTestFire(opts = {}) {
    const { partId = null, fireGroup = null, ...restOpts } = opts || {};
    const metrics = this._computeCameraMetrics(restOpts.cssW ?? (this._cssW || 1), restOpts.cssH ?? (this._cssH || 1));
    const assetAdapter = {
      parts: this.parts.map((p) => ({
        ...p,
        motion: this._getEffectiveMotion(p),
        recoil: this.recoilByPart[p.id] ?? p.recoil ?? null
      })),
      sockets: this.sockets,
      workingSize: this.workingSize,
      canonicalDz: this.canonicalDz,
      baseZScale: this._baseZScale,
      baseSliceCount: this._baseSliceCount,
      sliceCount: this.maxZ,
      scaleUsed: this.scaleUsed,
      zScale: this.zScale
    };

    const res = triggerFire(assetAdapter, this._unitState, {
      partId,
      fireGroup,
      turretAngleDeg: this.turretAngleDeg,
      autoAnim: this.autoAnim,
      timeSec: this._animTime,
      recoilScale: this.scaleUsed,
      scaleUsed: this.scaleUsed,
      zScale: this.zScale,
      canonicalDz: this.canonicalDz,
      worldDzPerSlice: metrics.worldDzPerSlice,
      screenX: restOpts.cx ?? metrics.cx,
      screenY: restOpts.cy ?? metrics.cy,
      totalYaw: restOpts.yawDeg !== undefined ? (Number(restOpts.yawDeg) * Math.PI) / 180 : metrics.yawRad,
      pitchRad: restOpts.pitchDeg !== undefined ? (Number(restOpts.pitchDeg) * Math.PI) / 180 : metrics.pitchRad,
      zoom: restOpts.zoom ?? metrics.effectiveZoom,
      screenEffStep: restOpts.screenEffStep ?? metrics.screenEffStep,
      pxScale: restOpts.pxScale ?? this.scaleUsed,
      useExportedLocal: false,
      getLocal: (p) => this._getLocalTransformOverride(p),
      getPivotXy: (p) => this._getEffectivePivotXy(p),
      ...restOpts
    });

    if (res && Array.isArray(res.firedSockets)) {
      for (const fs of res.firedSockets) {
        this._muzzleFlashes.push({
          socketId: String(fs.socketId || fs.socket?.id || ""),
          color: String(fs.socket?.color || "#38e8ff"),
          elapsedMs: 0,
          durationMs: 120
        });
      }
      if (this._muzzleFlashes.length > 64) {
        this._muzzleFlashes.splice(0, this._muzzleFlashes.length - 64);
      }
    }

    this.requestRender();
    return res;
  }

  setContinuousFire(enabled) {
    const next = Boolean(enabled);
    if (this._continuousFire === next) return;
    this._continuousFire = next;
    this._fireTimerMs = 0;
    if (next && this.parts.length > 0) {
      this.triggerTestFire();
    }
    this.requestRender();
  }

  setVfxPreviewEnabled(enabled) {
    this.vfxPreviewEnabled = Boolean(enabled);
    if (!this.vfxPreviewEnabled) {
      this._smokeParticles = [];
    }
    this.requestRender();
  }

  setShowSocketPins(enabled) {
    this.showSocketPins = Boolean(enabled);
    this.requestRender();
  }

  setScaleCubeConfig(cfg = {}) {
    if (!cfg || typeof cfg !== "object") return;
    const cur = this.scaleCube || { enabled: false, sizePx: [128, 128, 96], extraGapPx: 16, opacity: 0.35 };
    const nextSize = (Array.isArray(cfg.sizePx) && cfg.sizePx.length >= 3)
      ? [
          Math.max(16, Math.min(512, Number(cfg.sizePx[0]) || 128)),
          Math.max(16, Math.min(512, Number(cfg.sizePx[1]) || 128)),
          Math.max(16, Math.min(512, Number(cfg.sizePx[2]) || 96))
        ]
      : [...cur.sizePx];
    this.scaleCube = {
      enabled: cfg.enabled !== undefined ? Boolean(cfg.enabled) : cur.enabled,
      sizePx: nextSize,
      extraGapPx: cfg.extraGapPx !== undefined ? Math.max(0, Math.min(240, Number(cfg.extraGapPx) || 0)) : cur.extraGapPx,
      opacity: cfg.opacity !== undefined ? Math.max(0.05, Math.min(0.9, Number(cfg.opacity) || 0.35)) : cur.opacity
    };
    this.requestRender();
  }

  _computeScaleCubeLayout(metrics) {
    const cfg = this.scaleCube || { enabled: false, sizePx: [128, 128, 96], extraGapPx: 16, opacity: 0.35 };
    const scale = this.scaleUsed || 1.0;
    const [refW, refD, refH] = cfg.sizePx || [128, 128, 96];
    const boxW = refW * scale;
    const boxD = refD * scale;
    // Solid 1.0x ruler lock: height comes directly from physical refH pixels (ignores restack, spread, cutaway)
    const boxScreenH = refH * scale * this.zScale * metrics.cosP * metrics.effectiveZoom;

    let maxPartReach = 0;
    const resolvedById = this._lastResolvedById || (this.parts.length > 0 ? this._resolveWorldTransforms() : null);
    for (const part of this.parts) {
      if (!this._isPartVisible(part)) continue;
      const node = resolvedById?.get(part.id);
      const [pivX, pivY] = this._getEffectivePivotXy(part);
      const sr = node ? (Number(node.scaleRatio) || 1) : 1;
      const cornerR = Math.hypot(
        Math.max(pivX, (Number(part.slice_w) || 0) - pivX),
        Math.max(pivY, (Number(part.slice_h) || 0) - pivY)
      ) * sr;
      const reach = (node ? Math.hypot(node.worldX, node.worldY) : 0) + cornerR;
      if (reach > maxPartReach) maxPartReach = reach;
    }
    const activeR = Math.max(Math.hypot(metrics.wW, metrics.wD) * 0.5, maxPartReach);
    const cubeR = Math.hypot(boxW, boxD) * 0.5;
    const minGapWorking = Math.max(16, Number(cfg.extraGapPx) || 16) * scale;
    const offsetScreenX = (activeR + cubeR + minGapWorking) * metrics.effectiveZoom;

    return {
      refW,
      refD,
      refH,
      boxW,
      boxD,
      boxScreenH,
      activeR,
      cubeR,
      offsetScreenX,
      cubeCx: metrics.cx + offsetScreenX,
      cubeCy: metrics.cy,
      opacity: cfg.opacity
    };
  }

  getScaleCubeBounds() {
    const metrics = this._computeCameraMetrics(this._cssW || 1, this._cssH || 1);
    const layout = this._computeScaleCubeLayout(metrics);
    return {
      enabled: Boolean(this.scaleCube?.enabled),
      cubeCx: layout.cubeCx,
      cubeCy: layout.cubeCy,
      activeR: layout.activeR,
      cubeR: layout.cubeR,
      offsetScreenX: layout.offsetScreenX,
      boxScreenH: layout.boxScreenH,
      sizePx: [...(this.scaleCube?.sizePx || [128, 128, 96])]
    };
  }

  _renderScaleReferenceCube(ctx, metrics) {
    if (!this.scaleCube?.enabled) return;
    const layout = this._computeScaleCubeLayout(metrics);
    const { refW, refD, refH, boxW, boxD, boxScreenH, cubeCx, cubeCy, opacity } = layout;
    const hw = boxW * 0.5;
    const hd = boxD * 0.5;
    const { cosY, sinY, squashY, effectiveZoom } = metrics;

    const cornersLocal = [
      [-hw, -hd],
      [hw, -hd],
      [hw, hd],
      [-hw, hd]
    ];
    const basePts = [];
    const topPts = [];
    let maxBaseY = -Infinity;
    for (let i = 0; i < 4; i++) {
      const [lx, ly] = cornersLocal[i];
      const rx = lx * cosY - ly * sinY;
      const ry = lx * sinY + ly * cosY;
      const bx = cubeCx + rx * effectiveZoom;
      const by = cubeCy + ry * squashY * effectiveZoom;
      if (by > maxBaseY) maxBaseY = by;
      basePts.push({ x: bx, y: by, ry });
      topPts.push({ x: bx, y: by - boxScreenH, ry });
    }

    ctx.save();

    // Subtle ground footprint shadow
    ctx.fillStyle = "rgba(8, 14, 22, 0.28)";
    ctx.beginPath();
    ctx.moveTo(basePts[0].x, basePts[0].y + 2);
    for (let i = 1; i < 4; i++) ctx.lineTo(basePts[i].x, basePts[i].y + 2);
    ctx.closePath();
    ctx.fill();

    // Sort 4 vertical faces back-to-front by midpoint ry
    const faces = [];
    for (let i = 0; i < 4; i++) {
      const j = (i + 1) % 4;
      const midRy = (basePts[i].ry + basePts[j].ry) * 0.5;
      faces.push({ i, j, midRy, isFront: midRy > 0 });
    }
    faces.sort((a, b) => a.midRy - b.midRy);

    for (const f of faces) {
      const b0 = basePts[f.i];
      const b1 = basePts[f.j];
      const t1 = topPts[f.j];
      const t0 = topPts[f.i];

      ctx.beginPath();
      ctx.moveTo(b0.x, b0.y);
      ctx.lineTo(b1.x, b1.y);
      ctx.lineTo(t1.x, t1.y);
      ctx.lineTo(t0.x, t0.y);
      ctx.closePath();

      ctx.fillStyle = f.isFront
        ? `rgba(45, 212, 191, ${(opacity * 0.52).toFixed(3)})`
        : `rgba(28, 130, 138, ${(opacity * 0.26).toFixed(3)})`;
      ctx.fill();

      ctx.strokeStyle = f.isFront ? "rgba(94, 234, 212, 0.88)" : "rgba(94, 234, 212, 0.34)";
      ctx.lineWidth = f.isFront ? 1.3 : 1.0;
      ctx.setLineDash(f.isFront ? [] : [4, 3]);
      ctx.stroke();
    }

    // Top face
    ctx.beginPath();
    ctx.moveTo(topPts[0].x, topPts[0].y);
    for (let i = 1; i < 4; i++) ctx.lineTo(topPts[i].x, topPts[i].y);
    ctx.closePath();
    ctx.fillStyle = `rgba(94, 234, 212, ${(opacity * 0.72).toFixed(3)})`;
    ctx.fill();
    ctx.setLineDash([]);
    ctx.strokeStyle = "rgba(153, 246, 228, 0.94)";
    ctx.lineWidth = 1.4;
    ctx.stroke();

    // Ground dimension badge (1.0x reference size)
    const label = `${Math.round(refW)}×${Math.round(refD)}×${Math.round(refH)}px`;
    ctx.direction = "ltr";
    ctx.font = "600 10.5px ui-monospace, SFMono-Regular, Menlo, monospace";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    const tw = ctx.measureText(label).width;
    const badgeW = tw + 12;
    const badgeH = 18;
    const badgeX = cubeCx - badgeW * 0.5;
    const badgeY = maxBaseY + 12;

    ctx.fillStyle = "rgba(14, 18, 26, 0.82)";
    ctx.strokeStyle = "rgba(56, 178, 172, 0.65)";
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.roundRect(badgeX, badgeY - badgeH * 0.5, badgeW, badgeH, 4);
    ctx.fill();
    ctx.stroke();

    ctx.fillStyle = "#8cf3ea";
    ctx.fillText(label, cubeCx, badgeY);
    ctx.restore();
  }

  _getActiveContinuousRpm() {
    const muzzles = (this.sockets || []).filter((s) => String(s.kind || "muzzle").toLowerCase() === "muzzle");
    for (const s of muzzles) {
      const pid = String(s.parent_id || s.parentId || "base_hull");
      const rec = this.recoilByPart?.[pid] || this.parts.find((p) => p.id === pid)?.recoil;
      if (rec && Number(rec.rpm) > 0) {
        return Math.max(10, Math.min(2400, Number(rec.rpm)));
      }
    }
    return 180;
  }

  _advanceVfx(dtSec) {
    const dtMs = dtSec * 1000;
    if (this._muzzleFlashes.length > 0) {
      const nextFlashes = [];
      for (let i = 0; i < this._muzzleFlashes.length; i++) {
        const f = this._muzzleFlashes[i];
        f.elapsedMs += dtMs;
        if (f.elapsedMs < f.durationMs) {
          nextFlashes.push(f);
        }
      }
      this._muzzleFlashes = nextFlashes;
      this._needsRender = true;
    }

    if (this._continuousFire) {
      const intervalMs = 60000 / this._getActiveContinuousRpm();
      this._fireTimerMs += dtMs;
      if (this._fireTimerMs >= intervalMs) {
        this._fireTimerMs %= intervalMs;
        this.triggerTestFire();
      }
      this._needsRender = true;
    }

    if (this._smokeParticles.length > 0) {
      const nextSmoke = [];
      for (let i = 0; i < this._smokeParticles.length; i++) {
        const sp = this._smokeParticles[i];
        sp.ageMs += dtMs;
        if (sp.ageMs < sp.lifeMs) {
          sp.worldX += sp.vx * dtSec;
          sp.worldY += sp.vy * dtSec;
          sp.zSlice += sp.vzSlices * dtSec;
          nextSmoke.push(sp);
        }
      }
      this._smokeParticles = nextSmoke;
      this._needsRender = true;
    }

    if (this.vfxPreviewEnabled && this.sliceSpread <= 1.005 && this.restackSpacing >= 0.995) {
      const exhausts = (this.sockets || []).filter((s) => String(s.kind || "").toLowerCase() === "exhaust");
      if (exhausts.length > 0) {
        this._smokeSpawnAccumMs += dtMs;
        if (this._smokeSpawnAccumMs >= 95) {
          this._smokeSpawnAccumMs %= 95;
          const resolvedById = this._lastResolvedById || this._resolveWorldTransforms();
          const metrics = this._computeCameraMetrics(this._cssW || 1, this._cssH || 1);
          for (const ex of exhausts) {
            const wp = resolveSocketWorldPos(ex, resolvedById, {
              worldDzPerSlice: metrics.worldDzPerSlice,
              scaleUsed: this.scaleUsed,
              zScale: this.zScale,
              canonicalDz: this.canonicalDz,
              useExportedLocal: false
            });
            if (!wp) continue;
            const pNode = resolvedById.get(wp.parentId);
            if (pNode && pNode.part && !this._isPartVisible(pNode.part)) continue;
            const jitX = (Math.random() - 0.5) * 4.0 * this.scaleUsed;
            const jitY = (Math.random() - 0.5) * 4.0 * this.scaleUsed;
            this._smokeParticles.push({
              worldX: wp.worldX,
              worldY: wp.worldY,
              zSlice: wp.zSlice,
              parentId: wp.parentId,
              drawLayer: ex.draw_layer ?? ex.drawLayer ?? "auto",
              vx: wp.aimWorldX * 14 * this.scaleUsed + jitX,
              vy: wp.aimWorldY * 14 * this.scaleUsed + jitY,
              vzSlices: 9 + Math.random() * 5,
              ageMs: 0,
              lifeMs: 650,
              size: 2.2 + Math.random() * 1.4,
              color: ex.color || "#9aa8b8"
            });
          }
          if (this._smokeParticles.length > 120) {
            this._smokeParticles.splice(0, this._smokeParticles.length - 120);
          }
          this._needsRender = true;
        }
      }
    }
  }

  _sortPartCacheAncestorAware(entries, resolvedById) {
    const n = entries.length;
    if (n <= 1) return entries;

    const isAncestor = (ancId, descId) => {
      const seen = new Set();
      let cur = resolvedById.get(descId);
      while (cur && cur.parentId && !seen.has(cur.parentId)) {
        if (cur.parentId === ancId) return true;
        seen.add(cur.parentId);
        cur = resolvedById.get(cur.parentId);
      }
      return false;
    };

    const adj = Array.from({ length: n }, () => []);
    const inDeg = new Int32Array(n);

    for (let i = 0; i < n; i++) {
      for (let j = i + 1; j < n; j++) {
        const ei = entries[i];
        const ej = entries[j];
        if (isAncestor(ei.part.id, ej.part.id)) {
          if (ej.sortY >= ej.anchorSortY - 1e-6) {
            adj[i].push(j);
            inDeg[j]++;
          } else {
            adj[j].push(i);
            inDeg[i]++;
          }
        } else if (isAncestor(ej.part.id, ei.part.id)) {
          if (ei.sortY >= ei.anchorSortY - 1e-6) {
            adj[j].push(i);
            inDeg[i]++;
          } else {
            adj[i].push(j);
            inDeg[j]++;
          }
        }
      }
    }

    const placed = new Uint8Array(n);
    const ordered = new Array(n);
    for (let step = 0; step < n; step++) {
      let best = -1;
      for (let i = 0; i < n; i++) {
        if (placed[i] || inDeg[i] > 0) continue;
        if (best === -1) {
          best = i;
        } else {
          const a = entries[i];
          const b = entries[best];
          if (
            a.sortY < b.sortY - 1e-6 ||
            (Math.abs(a.sortY - b.sortY) <= 1e-6 &&
              (a.effZOffset < b.effZOffset || (a.effZOffset === b.effZOffset && i < best)))
          ) {
            best = i;
          }
        }
      }
      if (best === -1) {
        // Defensive cycle fallback
        for (let i = 0; i < n; i++) {
          if (!placed[i] && (best === -1 || entries[i].sortY < entries[best].sortY)) {
            best = i;
          }
        }
      }
      placed[best] = 1;
      ordered[step] = entries[best];
      const neighbors = adj[best];
      for (let k = 0; k < neighbors.length; k++) {
        inDeg[neighbors[k]]--;
      }
    }
    return ordered;
  }

  _buildPartRenderCache(activeParts, yawRad, cosY, sinY, resolvedById = null) {
    const resolved = resolvedById || this._resolveWorldTransforms();
    this._lastResolvedById = resolved;

    const entries = activeParts.map((part) => {
      const node = resolved.get(part.id);
      const worldX = node ? node.worldX : 0;
      const worldY = node ? node.worldY : 0;
      const worldYaw = node ? node.worldYaw : 0;
      const anchorWorldX = node ? node.anchorWorldX : 0;
      const anchorWorldY = node ? node.anchorWorldY : 0;

      const rx = worldX * cosY - worldY * sinY;
      const ry = worldX * sinY + worldY * cosY;
      const anchorSortY = anchorWorldX * sinY + anchorWorldY * cosY;

      return {
        part,
        worldX,
        worldY,
        worldYaw,
        rx,
        ry,
        sortY: ry,
        anchorSortY,
        angle: yawRad + worldYaw,
        effZOffset: node ? node.effZOffset : (part.z_offset || 0),
        scaleRatio: node ? node.scaleRatio : 1,
        frameIdx: node ? node.frameIdx : 0,
        slicesPerFrame: node ? node.slicesPerFrame : (part.slices_per_frame || part.slice_count || 1),
        pivotX: this._getEffectivePivotXy(part)[0],
        pivotY: this._getEffectivePivotXy(part)[1]
      };
    });

    return this._sortPartCacheAncestorAware(entries, resolved);
  }

  requestRender() {
    this._needsRender = true;
  }

  _advanceRestackAnim(dtMs) {
    this._restackElapsedMs = (this._restackElapsedMs + dtMs) % RESTACK_CYCLE_MS;
    const e = this._restackElapsedMs;
    let t;
    if (e < RESTACK_BUILD_MS) {
      t = easeOutCubic(e / RESTACK_BUILD_MS);
    } else if (e < RESTACK_BUILD_MS + RESTACK_HOLD_TOP_MS) {
      t = 1.0;
    } else if (e < RESTACK_BUILD_MS + RESTACK_HOLD_TOP_MS + RESTACK_DEMOLISH_MS) {
      const u = (e - RESTACK_BUILD_MS - RESTACK_HOLD_TOP_MS) / RESTACK_DEMOLISH_MS;
      t = 1.0 - easeOutCubic(u);
    } else {
      t = 0.0;
    }
    this.restackSpacing = t;
    this._notifyRestackChange();
  }

  _advanceSliceSpreadAnim(dtMs) {
    if (this.sliceSpreadPlaying) {
      this._sliceSpreadElapsedMs = (this._sliceSpreadElapsedMs + dtMs) % SLICE_SPREAD_CYCLE_MS;
      const e = this._sliceSpreadElapsedMs;
      let u;
      if (e < SLICE_SPREAD_EXPAND_MS) {
        u = easeInOutCubic(e / SLICE_SPREAD_EXPAND_MS);
      } else if (e < SLICE_SPREAD_EXPAND_MS + SLICE_SPREAD_HOLD_TOP_MS) {
        u = 1.0;
      } else if (e < SLICE_SPREAD_EXPAND_MS + SLICE_SPREAD_HOLD_TOP_MS + SLICE_SPREAD_COLLAPSE_MS) {
        const p = (e - SLICE_SPREAD_EXPAND_MS - SLICE_SPREAD_HOLD_TOP_MS) / SLICE_SPREAD_COLLAPSE_MS;
        u = 1.0 - easeInOutCubic(p);
      } else {
        u = 0.0;
      }
      this.sliceSpread = 1.0 + (SLICE_SPREAD_MAX - 1.0) * u;
    } else if (this._sliceSpreadReturning) {
      this._sliceSpreadReturnMs += dtMs;
      const p = Math.min(1, this._sliceSpreadReturnMs / SLICE_SPREAD_RETURN_MS);
      this.sliceSpread = 1.0 + (this._sliceSpreadReturnFrom - 1.0) * (1 - easeOutCubic(p));
      if (p >= 1) {
        this.sliceSpread = 1.0;
        this._sliceSpreadReturning = false;
      }
    }
    this._notifyRestackChange();
  }

  _startLoop() {
    const tick = (ts) => {
      const dtSec = this._lastTs ? Math.min(0.05, Math.max(0, (ts - this._lastTs) / 1000)) : 0.016;
      this._lastTs = ts;

      if (this.parts.length > 0) {
        this.stepRecoil(dtSec);
        this._advanceVfx(dtSec);
        const hasAnimatedVisiblePart =
          this.autoAnim &&
          this.parts.some((p) => this._isPartVisible(p) && this._getEffectiveMotion(p).mode !== "static");
        if (hasAnimatedVisiblePart) {
          this._animTime += dtSec;
          this._needsRender = true;
        } else if (this.autoAnim && this._activePointers.size === 0) {
          // Single static model (no articulated parts/layers): smoothly rotate 360° turntable
          this._rawYawDeg = ((this._rawYawDeg + 34 * dtSec) % 360 + 360) % 360;
          if (this.yawSnapDirs > 0) {
            const step = 360 / this.yawSnapDirs;
            this.yawDeg = ((Math.round(this._rawYawDeg / step) * step) % 360 + 360) % 360;
          } else {
            this.yawDeg = this._rawYawDeg;
          }
          this._needsRender = true;
        }
        if (this.restackPlaying) {
          this._advanceRestackAnim(dtSec * 1000);
          this._needsRender = true;
        }
        if (this.sliceSpreadPlaying || this._sliceSpreadReturning) {
          this._advanceSliceSpreadAnim(dtSec * 1000);
          this._needsRender = true;
        }
      }

      if (this._needsRender) {
        this._needsRender = false;
        this.render();
      }
      this._rafId = requestAnimationFrame(tick);
    };
    this._rafId = requestAnimationFrame(tick);
  }

  _ensureBufCapacity(w, h) {
    if (this._bufCanvas.width < w || this._bufCanvas.height < h) {
      this._bufCanvas.width = Math.max(this._bufCanvas.width, Math.ceil(w / 64) * 64);
      this._bufCanvas.height = Math.max(this._bufCanvas.height, Math.ceil(h / 64) * 64);
    }
  }

  _ensureShadowBufCapacity(w, h) {
    if (this._shadowBufCanvas.width < w || this._shadowBufCanvas.height < h) {
      this._shadowBufCanvas.width = Math.max(this._shadowBufCanvas.width, Math.ceil(w / 64) * 64);
      this._shadowBufCanvas.height = Math.max(this._shadowBufCanvas.height, Math.ceil(h / 64) * 64);
    }
  }

  _ensurePartShadowCanvas(part) {
    if (!part) return null;
    if (!part.shadowCanvas && part.colorImg) {
      part.shadowCanvas = buildShadowSilhouetteCanvas(part.colorImg);
    }
    return part.shadowCanvas || null;
  }

  _ensureSmoothSize(w, h) {
    const iw = Math.max(1, Math.ceil(w));
    const ih = Math.max(1, Math.ceil(h));
    if (this._smoothCanvas.width !== iw || this._smoothCanvas.height !== ih) {
      this._smoothCanvas.width = iw;
      this._smoothCanvas.height = ih;
    }
  }

  /**
   * Fast pixel-exact Post-Stack Silhouette Outline (ONLY on final offscreen buffer,
   * NEVER baked into exported slices). Uses a reusable scratch alpha buffer for zero GC.
   */
  _applySilhouetteOutline(targetCtx, bx, by, bw, bh, mode, rgba, crispCleanFringe = false) {
    if (!rgba || mode === "off" || bw <= 0 || bh <= 0) return;

    const img = targetCtx.getImageData(bx, by, bw, bh);
    const data = img.data;
    const total = bw * bh;

    if (this._alphaScratch.length < total) {
      this._alphaScratch = new Uint8Array(Math.max(total, this._alphaScratch.length * 2));
    }
    const alphaBuf = this._alphaScratch;
    for (let i = 0; i < total; i++) {
      alphaBuf[i] = data[(i << 2) + 3];
    }

    const r = rgba[0];
    const g = rgba[1];
    const b = rgba[2];
    const check8 = mode === "8n";

    for (let y = 0; y < bh; y++) {
      const rowOff = y * bw;
      const hasUp = y > 0;
      const hasDn = y + 1 < bh;
      for (let x = 0; x < bw; x++) {
        const idx = rowOff + x;
        const a = alphaBuf[idx];
        // Never overwrite opaque interior pixels
        if (a >= 128) continue;
        // Strict transparent check in smooth mode; in crisp 1:1 buffer also bridge Canvas2D quad-edge AA (<128)
        if (!crispCleanFringe && a !== 0) continue;

        const hasL = x > 0;
        const hasR = x + 1 < bw;

        let hit =
          (hasL && alphaBuf[idx - 1] >= 128) ||
          (hasR && alphaBuf[idx + 1] >= 128) ||
          (hasUp && alphaBuf[idx - bw] >= 128) ||
          (hasDn && alphaBuf[idx + bw] >= 128);

        if (!hit && check8) {
          hit =
            (hasL && hasUp && alphaBuf[idx - bw - 1] >= 128) ||
            (hasR && hasUp && alphaBuf[idx - bw + 1] >= 128) ||
            (hasL && hasDn && alphaBuf[idx + bw - 1] >= 128) ||
            (hasR && hasDn && alphaBuf[idx + bw + 1] >= 128);
        }

        const p = idx << 2;
        if (hit) {
          data[p] = r;
          data[p + 1] = g;
          data[p + 2] = b;
          data[p + 3] = 255;
        } else if (crispCleanFringe && a > 0) {
          // Strip stray semi-transparent quad-edge fringe outside the silhouette in crisp mode
          data[p + 3] = 0;
        }
      }
    }

    targetCtx.putImageData(img, bx, by);
  }

  _getGroundPattern(ctx, theme) {
    if (!this._groundTiles[theme]) {
      this._groundTiles[theme] = buildGroundTileCanvas(theme);
    }
    if (!this._groundPatterns[theme]) {
      this._groundPatterns[theme] = ctx.createPattern(this._groundTiles[theme], "repeat");
    }
    return this._groundPatterns[theme];
  }

  _drawGroundBackdrop(ctx, cssW, cssH, panX, panY) {
    const theme = this.groundTheme || "studio";
    if (theme === "studio") {
      const grad = ctx.createRadialGradient(
        cssW * 0.5, cssH * 0.56, Math.min(cssW, cssH) * 0.04,
        cssW * 0.5, cssH * 0.56, Math.max(cssW, cssH) * 0.68
      );
      grad.addColorStop(0, "#18181b");
      grad.addColorStop(1, "#101012");
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, cssW, cssH);
      return;
    }

    const pattern = this._getGroundPattern(ctx, theme);
    if (pattern) {
      const ox = ((Math.round(panX) % 128) + 128) % 128;
      const oy = ((Math.round(panY) % 128) + 128) % 128;
      ctx.save();
      ctx.translate(ox - 128, oy - 128);
      ctx.fillStyle = pattern;
      ctx.fillRect(0, 0, cssW + 256, cssH + 256);
      ctx.restore();
    }

    // Gentle perimeter vignette keeps focus squarely on the sprite stack
    const vig = ctx.createRadialGradient(
      cssW * 0.5, cssH * 0.54, Math.min(cssW, cssH) * 0.24,
      cssW * 0.5, cssH * 0.54, Math.max(cssW, cssH) * 0.74
    );
    if (theme === "desert") {
      vig.addColorStop(0, "rgba(255, 240, 210, 0.04)");
      vig.addColorStop(1, "rgba(42, 30, 14, 0.28)");
    } else if (theme === "concrete") {
      vig.addColorStop(0, "rgba(255, 255, 255, 0.02)");
      vig.addColorStop(1, "rgba(12, 16, 22, 0.34)");
    } else {
      vig.addColorStop(0, "rgba(40, 72, 110, 0.05)");
      vig.addColorStop(1, "rgba(6, 10, 16, 0.44)");
    }
    ctx.fillStyle = vig;
    ctx.fillRect(0, 0, cssW, cssH);
  }

  render() {
    const ctx = this.ctx;
    const dpr = this._dpr || 1;
    const cssW = this._cssW || 1;
    const cssH = this._cssH || 1;

    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, cssW, cssH);

    // 0. RTS Ground Terrain Backdrop (always visible, even before first asset loads)
    this._drawGroundBackdrop(ctx, cssW, cssH, this.panX, this.panY);

    if (!this.parts || this.parts.length === 0) {
      ctx.restore();
      if (this.pipEnabled && this.pipCanvas) {
        this._renderPiP(false);
      }
      return;
    }

    const metrics = this._computeCameraMetrics(cssW, cssH);
    const {
      yawRad,
      cosY,
      sinY,
      squashY,
      wW,
      wD,
      effectiveZoom,
      worldDzPerSlice,
      nativeFullStep,
      screenFullStep,
      effectiveSpread,
      nativeEffStep,
      screenEffStep,
      cx,
      cy
    } = metrics;

    // Determine visible parts & resolve transforms ONCE for shadow, slices, and sockets
    const activeParts = this.parts.filter((p) => this._isPartVisible(p));

    // Apply Z-Cutaway and optional Progressive Reveal during Re-stack < 1.0
    const cutMaxZ = Math.min(this.maxZ, this.zCutaway);
    const drawMaxZ = (this.restackProgressive && this.restackSpacing < 0.999)
      ? Math.max(1, Math.ceil(cutMaxZ * this.restackSpacing))
      : cutMaxZ;

    const resolvedById = activeParts.length > 0 ? this._resolveWorldTransforms() : null;
    if (resolvedById) {
      this._lastResolvedById = resolvedById;
    }

    // 1. Ground Drop Shadow + Precision CAD Turntable Disc
    this._drawGroundStage(
      ctx,
      cx,
      cy,
      wW,
      wD,
      yawRad,
      cosY,
      sinY,
      squashY,
      effectiveZoom,
      worldDzPerSlice,
      activeParts,
      drawMaxZ,
      resolvedById
    );

    // 1b. RTS Scale Reference Cube (solid 1.0x ruler, non-overlapping at all 360° yaws)
    if (this.scaleCube?.enabled) {
      this._renderScaleReferenceCube(ctx, metrics);
    }

    const outlineRgba = OUTLINE_COLORS[this.outlineColor] || null;
    const outlineActive = !!outlineRgba && this.outlineMode !== "off";

    const vfxSpreadOk = this.sliceSpread <= 1.005 && this.restackSpacing >= 0.995;
    const hasSockets = Array.isArray(this.sockets) && this.sockets.length > 0;
    const hasVfx = vfxSpreadOk && (
      this._muzzleFlashes.length > 0 ||
      this._smokeParticles.length > 0 ||
      (this.vfxPreviewEnabled && hasSockets)
    );
    const needSocketScreens = activeParts.length > 0 && (
      hasVfx ||
      (hasSockets && (this.showSocketPins || Boolean(this.selectedSocketId)))
    );
    const socketScreens = needSocketScreens
      ? this.resolveSocketScreenPositions({ ...metrics, resolvedById })
      : [];

    if (activeParts.length > 0) {
      if (hasVfx) {
        this._drawSocketVfxPass(ctx, socketScreens, metrics, resolvedById, true);
      }

      if (this.crispPixels) {
        this._renderCrispInteger({
          ctx,
          cx,
          cy,
          wW,
          wD,
          yawRad,
          cosY,
          sinY,
          squashY,
          intScale: effectiveZoom,
          nativeFullStep,
          nativeEffStep,
          drawMaxZ,
          activeParts,
          resolvedById,
          outlineActive,
          outlineRgba
        });
      } else {
        this._renderSmooth({
          ctx,
          cssW,
          cssH,
          cx,
          cy,
          wW,
          wD,
          yawRad,
          cosY,
          sinY,
          squashY,
          zoom: effectiveZoom,
          screenFullStep,
          screenEffStep,
          drawMaxZ,
          activeParts,
          resolvedById,
          outlineActive,
          outlineRgba
        });
        if (this.pipEnabled && this.pipCanvas) {
          const { bufW, bufH } = this._renderCrispToBuf({
            wW,
            wD,
            yawRad,
            cosY,
            sinY,
            squashY,
            nativeFullStep,
            nativeEffStep,
            drawMaxZ,
            activeParts,
            resolvedById,
            outlineActive,
            outlineRgba
          });
          this._lastCrispRect = { w: bufW, h: bufH };
        }
      }

      if (hasVfx) {
        this._drawSocketVfxPass(ctx, socketScreens, metrics, resolvedById, false);
      }

      if ((this.showSocketPins || this.selectedSocketId) && socketScreens.length > 0) {
        this._drawSocketPins(ctx, socketScreens, metrics);
      }
    }

    // 4. Cutaway Plane Indicator when user slices below maxZ
    if (this.zCutaway < this.maxZ) {
      const cutY = cy - Math.max(0, drawMaxZ - 0.5) * screenEffStep;
      const radX = Math.max(wW, wD) * 0.58 * effectiveZoom;
      const radY = radX * squashY;
      ctx.save();
      ctx.strokeStyle = "rgba(229, 155, 50, 0.76)";
      ctx.lineWidth = 1.2;
      ctx.setLineDash([5, 4]);
      ctx.beginPath();
      ctx.ellipse(cx, cutY, radX, radY, 0, 0, Math.PI * 2);
      ctx.stroke();
      ctx.restore();
    }

    // 5. Live 3D Pivot Point Crosshair Overlay
    this._drawPivotOverlay(ctx, cx, cy, yawRad, squashY, effectiveZoom, screenEffStep);

    ctx.restore();

    if (this.pipEnabled && this.pipCanvas) {
      this._renderPiP(activeParts.length > 0);
    }

    if (this.callbacks.onTelemetry) {
      const zoomTag = this.crispPixels ? `INT ${effectiveZoom}×` : `${effectiveZoom.toFixed(2)}×`;
      const rsTag = this.restackSpacing < 0.995 ? ` · RS ${Math.round(this.restackSpacing * 100)}%` : "";
      const spTag = effectiveSpread > 1.005 ? ` · SPREAD ${effectiveSpread.toFixed(2)}×` : "";
      const snapTag = this.yawSnapDirs > 0 ? ` · ${this.yawSnapDirs}-DIR` : "";
      this.callbacks.onTelemetry(
        `YAW ${Math.round(this.yawDeg)}° · PITCH ${Math.round(this.pitchDeg)}° · ${zoomTag} · Z ${drawMaxZ}/${this.maxZ}${rsTag}${spTag}${snapTag}`
      );
    }
  }

  /**
   * Renders the 1:1 native sprite-stack pass into this._bufCanvas and returns its bounds.
   */
  _renderCrispToBuf({
    wW,
    wD,
    yawRad,
    cosY,
    sinY,
    squashY,
    nativeFullStep,
    nativeEffStep,
    drawMaxZ,
    activeParts,
    resolvedById = null,
    outlineActive,
    outlineRgba
  }) {
    // Build hierarchical world transforms + ancestor-aware depth order
    const sortedEntries = this._buildPartRenderCache(activeParts, yawRad, cosY, sinY, resolvedById);

    // Tight rotation-invariant native pixel footprint + >=6px margin (covers 4px outline margin cleanly)
    let maxPartR = Math.hypot(wW, wD) * 0.5;
    let minZ = 0;
    for (let i = 0; i < sortedEntries.length; i++) {
      const entry = sortedEntries[i];
      const p = entry.part;
      const px = entry.pivotX;
      const py = entry.pivotY;
      const cornerR = Math.hypot(Math.max(px, p.slice_w - px), Math.max(py, p.slice_h - py)) * entry.scaleRatio;
      const totalR = Math.hypot(entry.worldX, entry.worldY) + cornerR;
      if (totalR > maxPartR) maxPartR = totalR;
      if (entry.effZOffset < minZ) minZ = entry.effZOffset;
    }

    const margin = 6;
    const halfW = Math.ceil(maxPartR) + margin;
    const downH = Math.ceil(maxPartR * squashY + Math.max(0, -minZ) * nativeEffStep) + margin;
    const stackSpan = Math.max(0, (drawMaxZ - 1) * nativeEffStep);
    const upH = Math.ceil(maxPartR * squashY + stackSpan) + margin;

    const bufW = Math.max(16, halfW * 2);
    const bufH = Math.max(16, upH + downH);
    const bufCx = halfW; // exact integer
    const bufCy = upH;   // exact integer

    this._ensureBufCapacity(bufW, bufH);
    const bctx = this._bufCtx;
    bctx.setTransform(1, 0, 0, 1, 0, 0);
    bctx.clearRect(0, 0, bufW, bufH);
    bctx.imageSmoothingEnabled = false;

    const partCache = sortedEntries.map((entry) => ({
      ...entry,
      bx: Math.round(bufCx + entry.rx),
      byBase: bufCy + entry.ry * squashY
    }));

    // Sub-slice fill at 1:1 native scale eliminates Venetian-blind gaps at low pitch.
    // During Slice-Spread (>1.0), smoothly detach sub-draws to 1 so clean air gaps open between slices!
    const spreadDetach = Math.max(0, Math.min(1, (this.sliceSpread - 1.0) / 0.22));
    const subFillSpan = nativeFullStep * Math.min(1, this.restackSpacing) * (1 - spreadDetach);
    const subDraws = subFillSpan > 0.001
      ? Math.min(4, Math.max(1, Math.ceil(subFillSpan / 0.85)))
      : 1;

    // 2. Stack actual PNG slices bottom-to-top onto 1:1 offscreen buffer
    for (let z = minZ; z < drawMaxZ; z++) {
      const zY = z * nativeEffStep;
      for (let pi = 0; pi < partCache.length; pi++) {
        const entry = partCache[pi];
        const part = entry.part;
        const localZ = z - entry.effZOffset;
        if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const col = atlasSliceIdx % part.grid_cols;
        const row = Math.floor(atlasSliceIdx / part.grid_cols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;

        let lastDrawY = NaN;
        for (let s = 0; s < subDraws; s++) {
          const subOffset = (s / subDraws) * subFillSpan;
          const drawY = Math.round(entry.byBase - zY - subOffset);
          if (drawY === lastDrawY) continue;
          lastDrawY = drawY;

          bctx.save();
          bctx.translate(entry.bx, drawY);
          bctx.scale(1, squashY);
          bctx.rotate(entry.angle);
          if (entry.scaleRatio !== 1) {
            bctx.scale(entry.scaleRatio, entry.scaleRatio);
          }
          bctx.drawImage(
            part.compCanvas,
            sxAtlas,
            syAtlas,
            part.slice_w,
            part.slice_h,
            -entry.pivotX,
            -entry.pivotY,
            part.slice_w,
            part.slice_h
          );
          bctx.restore();
        }
      }
    }

    // 3. Subtle Additive Emissive Bloom Pass on 1:1 buffer (before outline so outline stays crisp!)
    if (this.mapMode === "final") {
      bctx.save();
      bctx.globalCompositeOperation = "lighter";
      bctx.globalAlpha = 0.24;
      bctx.imageSmoothingEnabled = false;
      for (let z = minZ; z < drawMaxZ; z += 2) {
        const zY = z * nativeEffStep;
        for (let pi = 0; pi < partCache.length; pi++) {
          const entry = partCache[pi];
          const part = entry.part;
          if (!part.emissiveImg) continue;
          const localZ = z - entry.effZOffset;
          if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;
          const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
          const col = atlasSliceIdx % part.grid_cols;
          const row = Math.floor(atlasSliceIdx / part.grid_cols);
          const sxAtlas = part.geom.originX + col * part.geom.strideX;
          const syAtlas = part.geom.originY + row * part.geom.strideY;

          bctx.save();
          bctx.translate(entry.bx, Math.round(entry.byBase - zY));
          bctx.scale(1, squashY);
          bctx.rotate(entry.angle);
          if (entry.scaleRatio !== 1) {
            bctx.scale(entry.scaleRatio, entry.scaleRatio);
          }
          bctx.drawImage(
            part.emissiveImg,
            sxAtlas,
            syAtlas,
            part.slice_w,
            part.slice_h,
            -entry.pivotX,
            -entry.pivotY,
            part.slice_w,
            part.slice_h
          );
          bctx.restore();
        }
      }
      bctx.restore();
    }

    // 3b. Post-Stack Silhouette Outline directly on 1:1 native buffer BEFORE integer upscale
    if (outlineActive) {
      this._applySilhouetteOutline(bctx, 0, 0, bufW, bufH, this.outlineMode, outlineRgba, true);
    }

    return { bufW, bufH, bufCx, bufCy };
  }

  /**
   * True 1:1 Low-Res Offscreen Buffer + Post-Stack Silhouette Outline + Exact Integer Blit (1×..6×).
   * Guarantees zero mixels and razor-sharp pixel-art outlines on RTS terrains.
   */
  _renderCrispInteger({
    ctx,
    cx,
    cy,
    wW,
    wD,
    yawRad,
    cosY,
    sinY,
    squashY,
    intScale,
    nativeFullStep,
    nativeEffStep,
    drawMaxZ,
    activeParts,
    resolvedById = null,
    outlineActive,
    outlineRgba
  }) {
    const { bufW, bufH, bufCx, bufCy } = this._renderCrispToBuf({
      wW,
      wD,
      yawRad,
      cosY,
      sinY,
      squashY,
      nativeFullStep,
      nativeEffStep,
      drawMaxZ,
      activeParts,
      resolvedById,
      outlineActive,
      outlineRgba
    });
    this._lastCrispRect = { w: bufW, h: bufH };

    // 3c. Blit 1:1 buffer to main viewport at exact integer pixel scale
    const dx = cx - bufCx * intScale;
    const dy = cy - bufCy * intScale;
    const prevSmooth = ctx.imageSmoothingEnabled;
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(
      this._bufCanvas,
      0,
      0,
      bufW,
      bufH,
      dx,
      dy,
      bufW * intScale,
      bufH * intScale
    );
    ctx.imageSmoothingEnabled = prevSmooth;
  }

  /**
   * Renders the 1:1 In-Game Truth PiP lens onto this.pipCanvas with compensated draft/export scaling.
   */
  _renderPiP(hasContent = true) {
    const canvas = this.pipCanvas;
    if (!canvas) return;
    if (canvas.width <= 0 || canvas.height <= 0) {
      canvas.width = 108;
      canvas.height = 108;
    }
    const pw = canvas.width;
    const ph = canvas.height;
    if (this._pipCtxCanvas !== canvas) {
      this._pipCtxCanvas = canvas;
      this._pipCtx = canvas.getContext("2d");
      this._pipGroundPatterns = {};
    }
    const pctx = this._pipCtx;
    if (!pctx) return;

    pctx.setTransform(1, 0, 0, 1, 0, 0);
    pctx.clearRect(0, 0, pw, ph);

    const theme = GROUND_THEMES.has(this.pipGroundTheme) ? this.pipGroundTheme : "desert";
    if (theme === "studio") {
      pctx.fillStyle = "#121214";
      pctx.fillRect(0, 0, pw, ph);
    } else {
      if (!this._groundTiles[theme]) {
        this._groundTiles[theme] = buildGroundTileCanvas(theme);
      }
      if (!this._pipGroundPatterns[theme]) {
        this._pipGroundPatterns[theme] = pctx.createPattern(this._groundTiles[theme], "repeat");
      }
      if (this._pipGroundPatterns[theme]) {
        pctx.fillStyle = this._pipGroundPatterns[theme];
        pctx.fillRect(0, 0, pw, ph);
      } else {
        pctx.fillStyle = "#121214";
        pctx.fillRect(0, 0, pw, ph);
      }
    }

    let scaleTag = "1:1";
    const rect = this._lastCrispRect;
    if (hasContent && rect && rect.w > 0 && rect.h > 0) {
      const bufW = rect.w;
      const bufH = rect.h;
      const imgData = this._bufCtx.getImageData(0, 0, bufW, bufH);
      const d = imgData.data;
      let minX = bufW;
      let minY = bufH;
      let maxX = -1;
      let maxY = -1;
      for (let y = 0; y < bufH; y++) {
        const rowOff = y * bufW;
        for (let x = 0; x < bufW; x++) {
          if (d[((rowOff + x) << 2) + 3] > 0) {
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
          }
        }
      }

      if (maxX >= minX && maxY >= minY) {
        const bx0 = minX;
        const by0 = minY;
        const bw = maxX - minX + 1;
        const bh = maxY - minY + 1;
        const scaleUsed = Math.max(0.1, Number(this.scaleUsed) || 1.0);
        const exportScale = Math.max(0.25, Number(this.exportScale) || 1.0);
        const trueRatio = (1.0 / scaleUsed) * exportScale;
        const targetW = Math.max(1, Math.round(bw * trueRatio));
        const targetH = Math.max(1, Math.round(bh * trueRatio));
        const maxDim = Math.max(targetW, targetH);
        const maxFit = Math.max(16, Math.min(pw, ph) - 8);
        let drawW = targetW;
        let drawH = targetH;
        if (maxDim > maxFit) {
          const fitMul = maxFit / maxDim;
          drawW = Math.max(1, Math.round(targetW * fitMul));
          drawH = Math.max(1, Math.round(targetH * fitMul));
          scaleTag = `${Math.round(fitMul * 100)}%`;
        }
        const dx = Math.round((pw - drawW) * 0.5);
        const dy = Math.round((ph - drawH) * 0.5);
        pctx.imageSmoothingEnabled = false;
        pctx.drawImage(this._bufCanvas, bx0, by0, bw, bh, dx, dy, drawW, drawH);
      }
    }

    if (this.pipBadgeEl) {
      const groundLabel = (typeof this.pipGroundLabelFn === "function"
        ? this.pipGroundLabelFn(theme)
        : null) || theme;
      this.pipBadgeEl.textContent = `${scaleTag} · ${groundLabel}`;
    }
  }

  /**
   * Free Hi-Res Smooth mode (0.5×–8.0×) for fine inspection of giant 4×4 models.
   * Composites through a reusable offscreen buffer whenever Silhouette Outline is active.
   */
  _renderSmooth({
    ctx,
    cssW,
    cssH,
    cx,
    cy,
    wW,
    wD,
    yawRad,
    cosY,
    sinY,
    squashY,
    zoom,
    screenFullStep,
    screenEffStep,
    drawMaxZ,
    activeParts,
    resolvedById = null,
    outlineActive,
    outlineRgba
  }) {
    let targetCtx = ctx;
    if (outlineActive) {
      this._ensureSmoothSize(cssW, cssH);
      targetCtx = this._smoothCtx;
      targetCtx.setTransform(1, 0, 0, 1, 0, 0);
      targetCtx.clearRect(0, 0, this._smoothCanvas.width, this._smoothCanvas.height);
    }

    targetCtx.imageSmoothingEnabled = true;

    const spreadDetach = Math.max(0, Math.min(1, (this.sliceSpread - 1.0) / 0.22));
    const subFillSpan = screenFullStep * Math.min(1, this.restackSpacing) * (1 - spreadDetach);
    const subDraws = subFillSpan > 0.001
      ? Math.min(4, Math.max(1, Math.ceil(subFillSpan / 1.05)))
      : 1;

    const sortedEntries = this._buildPartRenderCache(activeParts, yawRad, cosY, sinY, resolvedById);
    let minZ = 0;
    const partCache = sortedEntries.map((entry) => {
      if (entry.effZOffset < minZ) minZ = entry.effZOffset;
      return {
        ...entry,
        sx: cx + entry.rx * zoom,
        syBase: cy + entry.ry * squashY * zoom
      };
    });

    // Stack actual PNG slices bottom-to-top
    for (let z = minZ; z < drawMaxZ; z++) {
      const zY = z * screenEffStep;
      for (let pi = 0; pi < partCache.length; pi++) {
        const entry = partCache[pi];
        const part = entry.part;
        const localZ = z - entry.effZOffset;
        if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const col = atlasSliceIdx % part.grid_cols;
        const row = Math.floor(atlasSliceIdx / part.grid_cols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;

        for (let s = 0; s < subDraws; s++) {
          const subOffset = (s / subDraws) * subFillSpan;
          targetCtx.save();
          targetCtx.translate(entry.sx, entry.syBase - zY - subOffset);
          targetCtx.scale(zoom * entry.scaleRatio, zoom * entry.scaleRatio * squashY);
          targetCtx.rotate(entry.angle);
          targetCtx.drawImage(
            part.compCanvas,
            sxAtlas,
            syAtlas,
            part.slice_w,
            part.slice_h,
            -entry.pivotX,
            -entry.pivotY,
            part.slice_w,
            part.slice_h
          );
          targetCtx.restore();
        }
      }
    }

    // Subtle Additive Emissive Bloom Pass in Final Lit mode
    if (this.mapMode === "final") {
      targetCtx.save();
      targetCtx.globalCompositeOperation = "lighter";
      targetCtx.globalAlpha = 0.24;
      for (let z = minZ; z < drawMaxZ; z += 2) {
        const zY = z * screenEffStep;
        for (let pi = 0; pi < partCache.length; pi++) {
          const entry = partCache[pi];
          const part = entry.part;
          if (!part.emissiveImg) continue;
          const localZ = z - entry.effZOffset;
          if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;
          const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
          const col = atlasSliceIdx % part.grid_cols;
          const row = Math.floor(atlasSliceIdx / part.grid_cols);
          const sxAtlas = part.geom.originX + col * part.geom.strideX;
          const syAtlas = part.geom.originY + row * part.geom.strideY;

          targetCtx.save();
          targetCtx.translate(entry.sx, entry.syBase - zY);
          targetCtx.scale(zoom * entry.scaleRatio, zoom * entry.scaleRatio * squashY);
          targetCtx.rotate(entry.angle);
          targetCtx.drawImage(
            part.emissiveImg,
            sxAtlas,
            syAtlas,
            part.slice_w,
            part.slice_h,
            -entry.pivotX,
            -entry.pivotY,
            part.slice_w,
            part.slice_h
          );
          targetCtx.restore();
        }
      }
      targetCtx.restore();
    }

    if (outlineActive) {
      // Crop outline scan strictly to the rendered model bounds for 60 FPS performance
      let maxPartR = Math.hypot(wW, wD) * 0.5;
      for (let i = 0; i < partCache.length; i++) {
        const entry = partCache[i];
        const p = entry.part;
        const px = p.pivot_xy[0] || p.slice_w * 0.5;
        const py = p.pivot_xy[1] || p.slice_h * 0.5;
        const cornerR = Math.hypot(Math.max(px, p.slice_w - px), Math.max(py, p.slice_h - py)) * entry.scaleRatio;
        const totalR = Math.hypot(entry.worldX, entry.worldY) + cornerR;
        if (totalR > maxPartR) maxPartR = totalR;
      }
      const pad = 8;
      const rx = Math.ceil(maxPartR * zoom) + pad;
      const ryDown = Math.ceil((maxPartR * squashY + Math.max(0, -minZ) * (screenEffStep / Math.max(0.01, zoom))) * zoom) + pad;
      const ryUp = Math.ceil(maxPartR * squashY * zoom + Math.max(0, (drawMaxZ - 1) * screenEffStep)) + pad;
      const bx = Math.max(0, Math.floor(cx - rx));
      const by = Math.max(0, Math.floor(cy - ryUp));
      const bx2 = Math.min(this._smoothCanvas.width, Math.ceil(cx + rx));
      const by2 = Math.min(this._smoothCanvas.height, Math.ceil(cy + ryDown));
      const bw = bx2 - bx;
      const bh = by2 - by;

      if (bw > 0 && bh > 0) {
        this._applySilhouetteOutline(targetCtx, bx, by, bw, bh, this.outlineMode, outlineRgba, false);
        ctx.drawImage(this._smoothCanvas, bx, by, bw, bh, bx, by, bw, bh);
      }
    }
  }

  _drawProjectedGroundShadow(
    ctx,
    cx,
    cy,
    yawRad,
    cosY,
    sinY,
    squashY,
    effectiveZoom,
    worldDzPerSlice,
    activeParts,
    drawMaxZ,
    resolvedById
  ) {
    if (!activeParts || activeParts.length === 0 || drawMaxZ <= 0) return;

    const { kX, kY } = computeShadowThrowVector(this.sunAzDeg, this.sunElevDeg);
    const throwUnitRx = kX * cosY - kY * sinY;
    const throwUnitRy = kX * sinY + kY * cosY;

    const resolved = resolvedById || this._resolveWorldTransforms();
    const wW = this.workingSize[0] || 64;
    const wD = this.workingSize[1] || 64;
    let maxPartR = Math.hypot(wW, wD) * 0.5;
    let minZ = 0;

    const shadowEntries = [];
    for (let i = 0; i < activeParts.length; i++) {
      const part = activeParts[i];
      const shadowCanvas = this._ensurePartShadowCanvas(part);
      if (!shadowCanvas) continue;
      const node = resolved.get(part.id);
      const worldX = node ? node.worldX : 0;
      const worldY = node ? node.worldY : 0;
      const worldYaw = node ? node.worldYaw : 0;
      const effZOffset = node ? node.effZOffset : (part.z_offset || 0);
      const scaleRatio = node ? node.scaleRatio : 1;
      const frameIdx = node ? node.frameIdx : 0;
      const slicesPerFrame = node ? node.slicesPerFrame : (part.slices_per_frame || part.slice_count || 1);
      const [pivotX, pivotY] = this._getEffectivePivotXy(part);
      const cornerR = Math.hypot(
        Math.max(pivotX, part.slice_w - pivotX),
        Math.max(pivotY, part.slice_h - pivotY)
      ) * scaleRatio;
      const totalR = Math.hypot(worldX, worldY) + cornerR;
      if (totalR > maxPartR) maxPartR = totalR;
      if (effZOffset < minZ) minZ = effZOffset;

      shadowEntries.push({
        part,
        shadowCanvas,
        rx: worldX * cosY - worldY * sinY,
        ry: worldX * sinY + worldY * cosY,
        angle: yawRad + worldYaw,
        effZOffset,
        scaleRatio,
        frameIdx,
        slicesPerFrame,
        pivotX,
        pivotY
      });
    }

    if (shadowEntries.length === 0) return;

    const zPhysMin = Math.min(0, minZ) * worldDzPerSlice * this.restackSpacing;
    const zPhysMax = Math.max(0, drawMaxZ) * worldDzPerSlice * this.restackSpacing;
    const minThrowX = Math.min(0, zPhysMin * throwUnitRx, zPhysMax * throwUnitRx);
    const maxThrowX = Math.max(0, zPhysMin * throwUnitRx, zPhysMax * throwUnitRx);
    const minThrowY = Math.min(0, zPhysMin * throwUnitRy * squashY, zPhysMax * throwUnitRy * squashY);
    const maxThrowY = Math.max(0, zPhysMin * throwUnitRy * squashY, zPhysMax * throwUnitRy * squashY);

    const margin = 4;
    const leftW = Math.ceil(maxPartR - minThrowX) + margin;
    const rightW = Math.ceil(maxPartR + maxThrowX) + margin;
    const upH = Math.ceil(maxPartR * squashY - minThrowY) + margin;
    const downH = Math.ceil(maxPartR * squashY + maxThrowY) + margin;

    const bufW = Math.max(16, leftW + rightW);
    const bufH = Math.max(16, upH + downH);
    const bufCx = leftW;
    const bufCy = upH;

    this._ensureShadowBufCapacity(bufW, bufH);
    const sctx = this._shadowBufCtx;
    sctx.setTransform(1, 0, 0, 1, 0, 0);
    sctx.globalCompositeOperation = "source-over";
    sctx.globalAlpha = 1.0;
    sctx.clearRect(0, 0, bufW, bufH);
    sctx.imageSmoothingEnabled = !this.crispPixels;

    const sliceThrowPx = worldDzPerSlice * this.restackSpacing * Math.hypot(throwUnitRx, throwUnitRy * squashY);
    const subDraws = sliceThrowPx > 0.95 ? Math.min(3, Math.ceil(sliceThrowPx / 0.9)) : 1;

    for (let z = minZ; z < drawMaxZ; z++) {
      for (let pi = 0; pi < shadowEntries.length; pi++) {
        const entry = shadowEntries[pi];
        const part = entry.part;
        const localZ = z - entry.effZOffset;
        if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const col = atlasSliceIdx % part.grid_cols;
        const row = Math.floor(atlasSliceIdx / part.grid_cols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;

        let lastBx = NaN;
        let lastBy = NaN;
        for (let s = 0; s < subDraws; s++) {
          const zPhys = (z + s / subDraws) * worldDzPerSlice * this.restackSpacing;
          const shRx = entry.rx + zPhys * throwUnitRx;
          const shRy = entry.ry + zPhys * throwUnitRy;
          const bx = this.crispPixels ? Math.round(bufCx + shRx) : (bufCx + shRx);
          const by = this.crispPixels ? Math.round(bufCy + shRy * squashY) : (bufCy + shRy * squashY);
          if (this.crispPixels && bx === lastBx && by === lastBy) continue;
          lastBx = bx;
          lastBy = by;

          sctx.save();
          sctx.translate(bx, by);
          sctx.scale(1, squashY);
          sctx.rotate(entry.angle);
          if (entry.scaleRatio !== 1) {
            sctx.scale(entry.scaleRatio, entry.scaleRatio);
          }
          sctx.drawImage(
            entry.shadowCanvas,
            sxAtlas,
            syAtlas,
            part.slice_w,
            part.slice_h,
            -entry.pivotX,
            -entry.pivotY,
            part.slice_w,
            part.slice_h
          );
          sctx.restore();
        }
      }
    }

    const theme = this.groundTheme || "studio";
    const shadowColor = theme === "desert" ? "#30220e" : (theme === "concrete" ? "#0c1014" : "#000000");
    if (shadowColor !== "#000000") {
      sctx.globalCompositeOperation = "source-in";
      sctx.fillStyle = shadowColor;
      sctx.fillRect(0, 0, bufW, bufH);
      sctx.globalCompositeOperation = "source-over";
    }

    const shadowAlphaScale = (0.78 + 0.22 * this.restackSpacing) * Math.max(0.58, 1.0 - (this.sliceSpread - 1.0) * 0.18);
    const themeAlpha = theme === "desert" ? 0.38 : (theme === "concrete" ? 0.42 : 0.46);
    ctx.save();
    ctx.globalAlpha = themeAlpha * shadowAlphaScale;
    const prevSmooth = ctx.imageSmoothingEnabled;
    ctx.imageSmoothingEnabled = !this.crispPixels;
    ctx.drawImage(
      this._shadowBufCanvas,
      0,
      0,
      bufW,
      bufH,
      cx - bufCx * effectiveZoom,
      cy - bufCy * effectiveZoom,
      bufW * effectiveZoom,
      bufH * effectiveZoom
    );
    ctx.imageSmoothingEnabled = prevSmooth;
    ctx.restore();
  }

  _drawGroundStage(
    ctx,
    cx,
    cy,
    wW,
    wD,
    yawRad,
    cosY,
    sinY,
    squashY,
    effectiveZoom,
    worldDzPerSlice,
    activeParts,
    drawMaxZ,
    resolvedById
  ) {
    const r = Math.hypot(wW, wD) * 0.44 * effectiveZoom;
    const theme = this.groundTheme || "studio";
    const shadowAlphaScale = (0.78 + 0.22 * this.restackSpacing) * Math.max(0.58, 1.0 - (this.sliceSpread - 1.0) * 0.18);

    if (this.shadowMode === "projected") {
      this._drawProjectedGroundShadow(
        ctx,
        cx,
        cy,
        yawRad,
        cosY,
        sinY,
        squashY,
        effectiveZoom,
        worldDzPerSlice,
        activeParts,
        drawMaxZ,
        resolvedById
      );
    }

    // Soft elliptical ground drop shadow (oval mode) + Precision CAD turntable ring
    ctx.save();
    ctx.translate(cx, cy + 3);
    ctx.scale(1, squashY);

    if (this.shadowMode === "oval") {
      const shadowGrad = ctx.createRadialGradient(0, 0, r * 0.12, 0, 0, r * 1.15);
      if (theme === "desert") {
        shadowGrad.addColorStop(0, `rgba(48, 34, 14, ${(0.44 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(0.62, `rgba(48, 34, 14, ${(0.20 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(1, "rgba(48, 34, 14, 0.0)");
      } else if (theme === "concrete") {
        shadowGrad.addColorStop(0, `rgba(12, 16, 20, ${(0.52 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(0.62, `rgba(12, 16, 20, ${(0.24 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(1, "rgba(12, 16, 20, 0.0)");
      } else {
        shadowGrad.addColorStop(0, `rgba(0, 0, 0, ${(0.58 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(0.62, `rgba(0, 0, 0, ${(0.28 * shadowAlphaScale).toFixed(3)})`);
        shadowGrad.addColorStop(1, "rgba(0, 0, 0, 0.0)");
      }
      ctx.fillStyle = shadowGrad;
      ctx.beginPath();
      ctx.arc(0, 0, r * 1.15, 0, Math.PI * 2);
      ctx.fill();
    }

    // Precision CAD turntable ring (adapted for theme contrast)
    const ringColor = theme === "desert"
      ? "rgba(64, 46, 22, 0.28)"
      : theme === "concrete"
        ? "rgba(220, 230, 240, 0.24)"
        : theme === "studio"
          ? "rgba(255, 255, 255, 0.08)"
          : "rgba(139, 151, 168, 0.22)";
    const tickColor = theme === "desert"
      ? "rgba(64, 46, 22, 0.22)"
      : theme === "concrete"
        ? "rgba(220, 230, 240, 0.18)"
        : theme === "studio"
          ? "rgba(255, 255, 255, 0.08)"
          : "rgba(139, 151, 168, 0.16)";
    const headingColor = theme === "desert"
      ? "rgba(168, 84, 18, 0.85)"
      : "rgba(229, 155, 50, 0.78)";

    ctx.strokeStyle = ringColor;
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.arc(0, 0, r * 1.18, 0, Math.PI * 2);
    ctx.stroke();

    // Subtle rotated front/back/left/right axis ticks on turntable
    ctx.rotate(yawRad);
    ctx.strokeStyle = tickColor;
    ctx.beginPath();
    ctx.moveTo(-r * 1.24, 0);
    ctx.lineTo(-r * 1.12, 0);
    ctx.moveTo(r * 1.12, 0);
    ctx.lineTo(r * 1.24, 0);
    ctx.moveTo(0, -r * 1.24);
    ctx.lineTo(0, -r * 1.12);
    ctx.stroke();

    // Front (+Y) tactical amber heading notch
    ctx.strokeStyle = headingColor;
    ctx.lineWidth = 2;
    ctx.beginPath();
    ctx.moveTo(0, r * 1.08);
    ctx.lineTo(0, r * 1.28);
    ctx.stroke();
    ctx.restore();
  }

  destroy() {
    if (this._rafId) cancelAnimationFrame(this._rafId);
    if (this._resizeObserver) this._resizeObserver.disconnect();
    if (this._boundWindowHandlers) {
      window.removeEventListener("pointermove", this._boundWindowHandlers.onMove);
      window.removeEventListener("pointerup", this._boundWindowHandlers.onUp);
      window.removeEventListener("pointercancel", this._boundWindowHandlers.onCancel);
      this._boundWindowHandlers = null;
    }
    this._activePointers.clear();
  }

  dispose() {
    this.destroy();
  }
}
