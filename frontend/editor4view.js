/**
 * VoxelStack Studio Pro — Interactive 4-View Inspector & Canonical Mask Studio
 *
 * Modes:
 *  1. preflight      : Clean BG, Elevation Sky-Holes, SIDE nose, per-view (dx, dy) nudge
 *  2. cavity         : Suggest Cavities overlay (Accept / Clear) + Relief/Through/Lock/Eraser brush
 *  3. emissive_team  : Pixel HSV Eyedropper + Emissive/Team Add/Erase brushes
 *  4. parts          : Interactive 3D Parts (Cylinder + Box + Pivot + crosshair) across TOP/SIDE/FRONT/BACK
 *
 * Precision Viewport Engine:
 *  - Viewport-sized HiDPI canvas per view (zero VRAM blowup up to 12x zoom)
 *  - Per-view camera (zoom, centerX, centerY) with zoom-to-cursor wheel, 2-finger pinch-zoom + pan,
 *    anti-accidental-stroke recovery on touch pinch, Space / Middle / Right / Hand-tool pan,
 *    automatic hairline pixel grid at >= 6x zoom, true 1x1 pixel brush at 1px, and zoom-aware handle hit-testing.
 *
 * ALL masks are maintained strictly at canonical 1.0x native view pixel resolution.
 */

const VIEW_NAMES = ["top", "side", "front", "back"];

const MIN_ZOOM = 0.5;
const MAX_ZOOM = 12.0;
const ZOOM_STEPS = [0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8, 12];
const PIXEL_GRID_MIN_ZOOM = 6.0;
const PINCH_CANCEL_WINDOW_MS = 320;
const PINCH_CANCEL_MAX_TRAVEL_PX = 28;

// Exact pixel RGBA bytes matching server.py thresholds with zero antialias bleed
const BRUSH_RGBA = {
  // Cavity mask
  relief: [40, 140, 255, 192],    // R<100, B>150 -> +1 (relief)
  through: [255, 55, 55, 192],    // R>150, B<100 -> +2 (through)
  lock: [40, 220, 80, 192],       // G>150, R<100, B<100 -> -1 (lock_solid)
  // Emissive mask
  em_add: [255, 220, 40, 204],    // R>150, G>150 -> +1 (force emissive)
  em_erase: [40, 180, 255, 204],  // B>150, R<100 -> -1 (erase emissive)
  // Team mask
  tm_add: [235, 60, 220, 204],    // R>150, B>150 -> +1 (force team)
  tm_erase: [40, 220, 220, 204],  // G>150, B>150, R<100 -> -1 (erase team)
  // Eraser
  eraser: [0, 0, 0, 0]
};

const PART_PALETTE = [
  "#e59b32",
  "#38b2ac",
  "#5aa9f4",
  "#eb6b6b",
  "#78c87a",
  "#e0b44b"
];

function ensureDataUrl(str) {
  if (!str) return null;
  if (str.startsWith("data:")) return str;
  return `data:image/png;base64,${str}`;
}

function loadImage(src) {
  return new Promise((resolve) => {
    if (!src) return resolve(null);
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => resolve(null);
    img.src = ensureDataUrl(src);
  });
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}

function formatZoomLabel(zoom) {
  const z = Number(zoom) || 1;
  if (Math.abs(z - Math.round(z)) < 0.05) {
    return `${Math.round(z)}×`;
  }
  return `${z.toFixed(1)}×`;
}

function rgbToHsv(r, g, b) {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const d = max - min;
  let h = 0;
  if (d > 1e-6) {
    if (max === rn) h = ((gn - bn) / d + (gn < bn ? 6 : 0)) * 60;
    else if (max === gn) h = ((bn - rn) / d + 2) * 60;
    else h = ((rn - gn) / d + 4) * 60;
  }
  const s = max > 1e-6 ? d / max : 0;
  const v = max;
  const luma = 0.299 * rn + 0.587 * gn + 0.114 * bn;
  return { h: Math.round(h) % 360, s, v, luma };
}

function makeCheckerPatternCanvas() {
  const c = document.createElement("canvas");
  c.width = 12;
  c.height = 12;
  const ctx = c.getContext("2d");
  ctx.fillStyle = "#1f1f23";
  ctx.fillRect(0, 0, 12, 12);
  ctx.fillStyle = "#17171a";
  ctx.fillRect(0, 0, 6, 6);
  ctx.fillRect(6, 6, 6, 6);
  return c;
}

function isEditableElement(el) {
  if (!el) return false;
  const tag = (el.tagName || "").toUpperCase();
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || Boolean(el.isContentEditable);
}

const SRGB_LINEAR_LUT = new Float32Array(256);
for (let i = 0; i < 256; i++) {
  const cn = i / 255.0;
  SRGB_LINEAR_LUT[i] = cn <= 0.04045 ? cn / 12.92 : Math.pow((cn + 0.055) / 1.055, 2.4);
}

/**
 * Exact Björn Ottosson sRGB-to-Oklab (L, a, b) conversion matching engine/palette.py.
 */
export function rgbToOklab(r, g, b) {
  const rl = SRGB_LINEAR_LUT[clamp(Math.round(r), 0, 255)];
  const gl = SRGB_LINEAR_LUT[clamp(Math.round(g), 0, 255)];
  const bl = SRGB_LINEAR_LUT[clamp(Math.round(b), 0, 255)];
  const l = Math.cbrt(0.4122214708 * rl + 0.5363325363 * gl + 0.0514459929 * bl);
  const m = Math.cbrt(0.2119034982 * rl + 0.6806995451 * gl + 0.1073969566 * bl);
  const s = Math.cbrt(0.0883024619 * rl + 0.2817188376 * gl + 0.6299787005 * bl);
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
  ];
}

function getShapeDisplayRgb(brushKey) {
  if (!brushKey || brushKey === "eraser") return [235, 235, 240];
  const rgba = BRUSH_RGBA[brushKey];
  return rgba ? [rgba[0], rgba[1], rgba[2]] : [229, 155, 50];
}

export class FourViewInspector {
  constructor(callbacks = {}) {
    this.callbacks = callbacks;

    this.toolMode = "preflight"; // preflight | cavity | emissive_team | parts
    this.zoomMode = "fit";       // fit | numeric string
    this.panMode = false;
    this._spacePan = false;
    this.activeViewName = "top";
    this._hoveredViewName = null;

    this.cavBrush = "relief";    // relief | through | lock | eraser
    this.cavBrushSize = 5;

    this.etTool = "eyedrop_team"; // eyedrop_team | eyedrop_emissive | em_add | em_erase | tm_add | tm_erase | eraser
    this.etBrushSize = 5;

    this.maskShapeTool = "brush"; // brush | wand | rect | polygon
    this.maskMirrorX = false;
    this.wandTolerance = 18;      // 4..60 (deltaOk * 100)
    this._poly = null;            // { viewName, layerKey, brushKey, points: [{x, y}, ...] } | null
    this._rect = null;            // { viewName, layerKey, brushKey, x0, y0, x1, y1, pointerId, pointerType, startClientX, startClientY, screenTravel, startedAt } | null
    this._lastWand = null;        // { opId, viewName, layerKey, brushKey, seedX, seedY, mirrorX, preSnapshots } | null
    this._wandOpSeq = 0;
    this._shiftHeld = false;

    this.partTool = "select";    // select | draw_cyl | draw_box | move_pivot

    // Canonical dimensions & images
    this.dims = { W: 64, D: 64, H: 48 };
    this.views = {};
    this.hasSuggestion = false;

    // Reference to live parts & selection (from Single Source of Truth in app.js)
    this.partsRef = [];
    this.selectedPartId = "base_hull";
    this.crossViewZ = { active: false, z: 36, maxZ: 36, dragging: false, topOverlay: null };

    // Active drag / paint / pan / pinch interaction state
    this._interaction = null;
    this._hover = null; // { viewName, px, py, inBounds }
    this._checkerTile = makeCheckerPatternCanvas();

    for (const name of VIEW_NAMES) {
      const canvas = document.getElementById(`view-canvas-${name}`);
      const host = document.getElementById(`view-host-${name}`);
      const dimsEl = document.getElementById(`view-dims-${name}`);
      const ctx = canvas.getContext("2d");
      this.views[name] = {
        name,
        canvas,
        ctx,
        checkerPattern: ctx.createPattern(this._checkerTile, "repeat"),
        host,
        dimsEl,
        baseImg: null,
        baseData: null,
        baseOklab: null,
        w: 64,
        h: 64,
        hostW: 0,
        hostH: 0,
        dpr: 1,
        zoom: 1,
        fitZoom: 1,
        isFit: true,
        centerX: 32,
        centerY: 32,
        displayScale: 1,
        activePointers: new Map(),
        pinchCooldown: false,
        masks: {
          cavity: this._makeMaskLayer(64, 64),
          emissive: this._makeMaskLayer(64, 64),
          team: this._makeMaskLayer(64, 64)
        },
        suggestedImg: null
      };
      this._bindCanvasEvents(name);
      if (dimsEl) {
        dimsEl.addEventListener("click", () => {
          if (!this.views[name].isFit) {
            this.resetZoom(name);
          }
        });
      }
    }

    this._resizeObserver = new ResizeObserver(() => {
      this.renderAll();
    });
    const grid = document.getElementById("fourview-grid");
    if (grid) this._resizeObserver.observe(grid);
    for (const name of VIEW_NAMES) {
      if (this.views[name].host) {
        this._resizeObserver.observe(this.views[name].host);
      }
    }

    this._bindGlobalKeys();
    this._updateCanvasCursors();
  }

  _bindGlobalKeys() {
    window.addEventListener("keydown", (e) => {
      if (e.key === "Shift" || (e.shiftKey && !this._shiftHeld)) {
        if (!this._shiftHeld) {
          this._shiftHeld = true;
          if (this._poly) this.renderView(this._poly.viewName);
        }
      }
      if (isEditableElement(document.activeElement)) return;
      if (e.key === "Backspace" && this._poly) {
        e.preventDefault();
        this.undoPolygonVertex();
        return;
      }
      if (e.key === "Enter" && this._poly && this._poly.points.length >= 3) {
        e.preventDefault();
        this.closeActivePolygon();
        return;
      }
      if (e.key === "Escape" && (this._poly || this._rect)) {
        e.preventDefault();
        e.stopPropagation();
        this.cancelActiveShape();
        return;
      }
      if (e.code !== "Space" || e.repeat) return;
      if (!this._hoveredViewName) return;
      e.preventDefault();
      this._spacePan = true;
      this._updateCanvasCursors();
    });

    window.addEventListener("keyup", (e) => {
      if (e.key === "Shift" || (!e.shiftKey && this._shiftHeld)) {
        if (this._shiftHeld) {
          this._shiftHeld = false;
          if (this._poly) this.renderView(this._poly.viewName);
        }
      }
      if (e.code !== "Space") return;
      if (!this._spacePan) return;
      this._spacePan = false;
      this._updateCanvasCursors();
    });

    window.addEventListener("blur", () => {
      if (this._shiftHeld) {
        this._shiftHeld = false;
        if (this._poly) this.renderView(this._poly.viewName);
      }
      if (this._spacePan) {
        this._spacePan = false;
        this._updateCanvasCursors();
      }
    });
  }

  _makeMaskLayer(w, h) {
    const c = document.createElement("canvas");
    c.width = Math.max(1, w);
    c.height = Math.max(1, h);
    return {
      canvas: c,
      ctx: c.getContext("2d", { willReadFrequently: true }),
      dirty: false,
      b64: null
    };
  }

  setToolMode(mode) {
    this._lastWand = null;
    this.cancelActiveShape();
    this.toolMode = mode;
    const grid = document.getElementById("fourview-grid");
    if (grid) grid.classList.toggle("show-nudge", mode === "preflight");
    this._updateCanvasCursors();
    this.renderAll();
  }

  setActiveView(viewName) {
    if (VIEW_NAMES.includes(viewName)) {
      this.activeViewName = viewName;
      this._notifyZoomChanged();
    }
  }

  setPanMode(enabled) {
    this.panMode = Boolean(enabled);
    this._updateCanvasCursors();
    this._notifyZoomChanged();
  }

  togglePanMode() {
    this.setPanMode(!this.panMode);
    return this.panMode;
  }

  _isPanActive(e = null) {
    if (this.panMode || this._spacePan) return true;
    if (e && e.pointerType === "mouse" && (e.button === 1 || e.button === 2)) return true;
    if (this.toolMode === "preflight") return true;
    return false;
  }

  _updateCanvasCursors() {
    const isPanning = this._interaction?.kind === "pan";
    const panReady = this.panMode || this._spacePan || this.toolMode === "preflight";
    for (const name of VIEW_NAMES) {
      const c = this.views[name].canvas;
      if (!c) continue;
      c.classList.toggle("is-pan-mode", panReady && !isPanning);
      c.classList.toggle("is-panning", isPanning && this._interaction?.viewName === name);
    }
  }

  _getToolbarTargetViews() {
    const grid = document.getElementById("fourview-grid");
    const isMobile = window.matchMedia && window.matchMedia("(max-width: 768px)").matches;
    const mobView = grid?.dataset?.mobileView || "top";
    if (isMobile && mobView !== "all" && VIEW_NAMES.includes(mobView)) {
      this.activeViewName = mobView;
      return [mobView];
    }
    const focusView = grid?.dataset?.focusView;
    if (!isMobile && focusView && VIEW_NAMES.includes(focusView)) {
      this.activeViewName = focusView;
      return [focusView];
    }
    return [...VIEW_NAMES];
  }

  getHoveredViewName() {
    return this._hoveredViewName || null;
  }

  getActiveZoomInfo() {
    const targets = this._getToolbarTargetViews();
    const primaryName = targets.length === 1 ? targets[0] : (VIEW_NAMES.includes(this.activeViewName) ? this.activeViewName : "top");
    const v = this.views[primaryName] || this.views.top;
    const allFit = targets.every((n) => this.views[n].isFit);
    return {
      viewName: primaryName,
      zoom: v.zoom,
      fitZoom: v.fitZoom,
      isFit: v.isFit,
      allFit,
      panMode: this.panMode,
      label: formatZoomLabel(v.zoom)
    };
  }

  _notifyZoomChanged() {
    if (this.callbacks.onZoomChanged) {
      this.callbacks.onZoomChanged(this.getActiveZoomInfo());
    }
  }

  _computeFitZoom(v) {
    if (v.hostW < 8 || v.hostH < 8) return v.fitZoom || 1;
    const availW = Math.max(32, v.hostW - 16);
    const availH = Math.max(32, v.hostH - 16);
    return clamp(Math.min(availW / Math.max(1, v.w), availH / Math.max(1, v.h)), 0.25, 8.0);
  }

  _clampViewCenter(v) {
    if (v.hostW < 8 || v.hostH < 8) return;
    const drawW = v.w * v.zoom;
    const drawH = v.h * v.zoom;
    if (drawW <= v.hostW - 12) {
      v.centerX = v.w / 2;
    } else {
      v.centerX = clamp(v.centerX, 0, v.w);
    }
    if (drawH <= v.hostH - 12) {
      v.centerY = v.h / 2;
    } else {
      v.centerY = clamp(v.centerY, 0, v.h);
    }
  }

  _applyZoomToView(v, nextZoom, anchorSx = null, anchorSy = null) {
    const clamped = clamp(nextZoom, MIN_ZOOM, MAX_ZOOM);
    if (anchorSx !== null && anchorSy !== null && v.hostW >= 8 && v.hostH >= 8) {
      const anchorImgX = v.centerX + (anchorSx - v.hostW / 2) / Math.max(0.01, v.zoom);
      const anchorImgY = v.centerY + (anchorSy - v.hostH / 2) / Math.max(0.01, v.zoom);
      v.zoom = clamped;
      v.isFit = false;
      v.centerX = anchorImgX - (anchorSx - v.hostW / 2) / clamped;
      v.centerY = anchorImgY - (anchorSy - v.hostH / 2) / clamped;
    } else {
      if (v.isFit) {
        v.centerX = v.w / 2;
        v.centerY = v.h / 2;
      }
      v.zoom = clamped;
      v.isFit = false;
    }
    v.displayScale = v.zoom;
    this._clampViewCenter(v);
  }

  setZoomMode(zm) {
    this.zoomMode = String(zm);
    if (zm === "fit") {
      this.resetZoom(null);
      return;
    }
    const targetZoom = clamp(Number(zm) || 1, MIN_ZOOM, MAX_ZOOM);
    const targets = this._getToolbarTargetViews();
    for (const name of targets) {
      this._applyZoomToView(this.views[name], targetZoom);
      this.renderView(name);
    }
    this._notifyZoomChanged();
  }

  zoomIn(viewName = null) {
    const targets = viewName ? [viewName] : this._getToolbarTargetViews();
    const ref = this.views[viewName || targets[0]] || this.views.top;
    if (ref.isFit && ref.hostW >= 8) {
      ref.fitZoom = this._computeFitZoom(ref);
      ref.zoom = ref.fitZoom;
    }
    const cur = ref.zoom;
    const next = ZOOM_STEPS.find((s) => s > cur * 1.04) ?? MAX_ZOOM;
    this.zoomMode = String(next);
    for (const name of targets) {
      this._applyZoomToView(this.views[name], next);
      this.renderView(name);
    }
    this._notifyZoomChanged();
  }

  zoomOut(viewName = null) {
    const targets = viewName ? [viewName] : this._getToolbarTargetViews();
    const ref = this.views[viewName || targets[0]] || this.views.top;
    if (ref.hostW >= 8) {
      ref.fitZoom = this._computeFitZoom(ref);
    }
    const cur = ref.zoom;
    let prev = MIN_ZOOM;
    for (let i = ZOOM_STEPS.length - 1; i >= 0; i--) {
      if (ZOOM_STEPS[i] < cur * 0.96) {
        prev = ZOOM_STEPS[i];
        break;
      }
    }
    // Snap cleanly back to Fit when stepping across fitZoom from above
    if (!ref.isFit && cur > ref.fitZoom * 1.05 && prev <= ref.fitZoom * 1.04) {
      this.resetZoom(viewName);
      return;
    }
    this.zoomMode = String(prev);
    for (const name of targets) {
      this._applyZoomToView(this.views[name], prev);
      this.renderView(name);
    }
    this._notifyZoomChanged();
  }

  cycleQuickZoom() {
    const targets = this._getToolbarTargetViews();
    const ref = this.views[targets[0]] || this.views.top;
    const presets = [2, 4, 8];
    if (ref.isFit) {
      const first = presets.find((p) => p > ref.fitZoom * 1.15) ?? 4;
      this.setZoomMode(String(first));
      return;
    }
    const next = presets.find((p) => p > ref.zoom * 1.05);
    if (next) {
      this.setZoomMode(String(next));
    } else {
      this.resetZoom(null);
    }
  }

  resetZoom(viewName = null) {
    const targets = viewName ? [viewName] : VIEW_NAMES;
    if (!viewName) this.zoomMode = "fit";
    for (const name of targets) {
      const v = this.views[name];
      v.isFit = true;
      v.centerX = v.w / 2;
      v.centerY = v.h / 2;
      if (v.hostW >= 8 && v.hostH >= 8) {
        v.fitZoom = this._computeFitZoom(v);
        v.zoom = v.fitZoom;
        v.displayScale = v.zoom;
      }
      this.renderView(name);
    }
    this._notifyZoomChanged();
  }

  setCavityBrush(brush) {
    this._lastWand = null;
    this.cancelActiveShape();
    this.cavBrush = brush;
  }

  setCavityBrushSize(sz) {
    this.cavBrushSize = Math.max(1, Math.min(24, Number(sz) || 5));
    this.renderAll();
  }

  setEtTool(tool) {
    this._lastWand = null;
    this.cancelActiveShape();
    this.etTool = tool;
    this.renderAll();
  }

  setEtBrushSize(sz) {
    this.etBrushSize = Math.max(1, Math.min(24, Number(sz) || 5));
    this.renderAll();
  }

  _resolveActiveMaskTarget() {
    if (this.toolMode === "cavity") {
      return { layerKey: "cavity", brushKey: this.cavBrush };
    }
    if (this.toolMode === "emissive_team" && !this.etTool.startsWith("eyedrop")) {
      if (this.etTool === "eraser") {
        return { layerKey: "emissive_team_both", brushKey: "eraser" };
      }
      if (this.etTool === "em_add" || this.etTool === "em_erase") {
        return { layerKey: "emissive", brushKey: this.etTool };
      }
      if (this.etTool === "tm_add" || this.etTool === "tm_erase") {
        return { layerKey: "team", brushKey: this.etTool };
      }
    }
    return null;
  }

  _notifyPolygonState() {
    this.callbacks.onPolygonStateChange?.({
      active: Boolean(this._poly),
      count: this._poly ? this._poly.points.length : 0,
      canClose: Boolean(this._poly && this._poly.points.length >= 3),
      viewName: this._poly?.viewName || null
    });
  }

  setMaskShapeTool(tool) {
    const next = (tool === "wand" || tool === "rect" || tool === "polygon") ? tool : "brush";
    this._lastWand = null;
    const changed = this.maskShapeTool !== next;
    this.maskShapeTool = next;
    if (changed && this.cancelActiveShape()) {
      return;
    }
    this.renderAll();
  }

  setMaskMirrorX(enabled) {
    this.maskMirrorX = Boolean(enabled);
    this.renderAll();
  }

  setWandTolerance(val) {
    const parsed = (val === null || val === undefined || val === "") ? 18 : Number(val);
    this.wandTolerance = clamp(Number.isFinite(parsed) ? parsed : 18, 4, 60);
  }

  _isMirrorActiveForView(viewName) {
    return Boolean(this.maskMirrorX && viewName !== "side");
  }

  _mirrorXCoord(v, x) {
    return (v.w - 1) - x;
  }

  _resolveMaskLayers(v, layerKey) {
    if (!v || !v.masks) return [];
    if (layerKey === "emissive_team_both") {
      return [v.masks.emissive, v.masks.team].filter(Boolean);
    }
    return v.masks[layerKey] ? [v.masks[layerKey]] : [];
  }

  _snapAnglePoint(origin, target, v) {
    if (!origin || !target || !v) return target;
    const dx = target.x - origin.x;
    const dy = target.y - origin.y;
    if (dx === 0 && dy === 0) return { x: target.x, y: target.y };
    const oct = Math.round(Math.atan2(dy, dx) / (Math.PI / 4));
    const maxX = Math.max(0, v.w - 1);
    const maxY = Math.max(0, v.h - 1);
    if (Math.abs(oct) % 4 === 0) {
      return { x: clamp(target.x, 0, maxX), y: clamp(origin.y, 0, maxY) };
    }
    if (Math.abs(oct) === 2) {
      return { x: clamp(origin.x, 0, maxX), y: clamp(target.y, 0, maxY) };
    }
    const d = Math.round(Math.max(Math.abs(dx), Math.abs(dy)));
    return {
      x: clamp(origin.x + Math.sign(dx || 1) * d, 0, maxX),
      y: clamp(origin.y + Math.sign(dy || 1) * d, 0, maxY)
    };
  }

  hasActiveShape() {
    return Boolean(this._poly || this._rect);
  }

  undoPolygonVertex() {
    if (this._poly && this._poly.points.length > 0) {
      this._poly.points.pop();
      if (this._poly.points.length === 0) {
        this._poly = null;
      }
      this._notifyPolygonState();
      this.renderAll();
      return true;
    }
    return false;
  }

  closeActivePolygon() {
    if (!this._poly || this._poly.points.length < 3) return false;
    this._lastWand = null;
    const { viewName, layerKey, brushKey, points } = this._poly;
    const ptsCopy = points.map((p) => ({ x: p.x, y: p.y }));
    this._poly = null;
    this._fillPolygonOnMask(viewName, layerKey, brushKey, ptsCopy, this._isMirrorActiveForView(viewName));
    this._notifyPolygonState();
    if (this.callbacks.onMaskStrokeCommit) {
      this.callbacks.onMaskStrokeCommit(layerKey, viewName);
    }
    if (this.callbacks.onMasksChanged) {
      this.callbacks.onMasksChanged(this.exportMasksB64(), layerKey, viewName);
    }
    this.renderAll();
    return true;
  }

  cancelActiveShape() {
    if (!this._poly && !this._rect) return false;
    this._poly = null;
    this._rect = null;
    if (this._interaction?.kind === "rect") {
      this._interaction = null;
      this._updateCanvasCursors();
    }
    this._notifyPolygonState();
    this.renderAll();
    return true;
  }

  setPartTool(tool) {
    this.partTool = tool;
    this.renderAll();
  }

  setPartsState(parts, selectedPartId) {
    this.partsRef = parts || [];
    this.selectedPartId = selectedPartId || "base_hull";
    this.renderAll();
  }

  /**
   * Load canonical 4 views from POST /api/inspect-views response
   * and restore saved masks_b64 (if any) at exact canonical 1.0x dimensions.
   */
  async loadViews(inspectResp, savedMasksB64 = null) {
    this._lastWand = null;
    this.cancelActiveShape();
    this.dims = {
      W: inspectResp.W || 64,
      D: inspectResp.D || 64,
      H: inspectResp.H || 48
    };
    const viewsB64 = inspectResp.views_b64 || {};
    this.hasSuggestion = false;

    await Promise.all(VIEW_NAMES.map(async (name) => {
      const v = this.views[name];
      const img = await loadImage(viewsB64[name]);
      v.baseImg = img;
      v.baseOklab = null;
      v.suggestedImg = null;
      if (img) {
        v.w = img.naturalWidth || img.width;
        v.h = img.naturalHeight || img.height;
        const tmp = document.createElement("canvas");
        tmp.width = v.w;
        tmp.height = v.h;
        const tctx = tmp.getContext("2d", { willReadFrequently: true });
        tctx.drawImage(img, 0, 0);
        v.baseData = tctx.getImageData(0, 0, v.w, v.h);
      } else {
        v.w = name === "side" ? this.dims.D : this.dims.W;
        v.h = name === "top" ? this.dims.D : this.dims.H;
        v.baseData = null;
      }

      // Reset camera cleanly to Fit & Centered on newly loaded asset
      v.isFit = true;
      v.centerX = v.w / 2;
      v.centerY = v.h / 2;

      // Recreate canonical 1.0x mask canvases matching exact view dimensions
      for (const layerKey of ["cavity", "emissive", "team"]) {
        v.masks[layerKey] = this._makeMaskLayer(v.w, v.h);
      }
    }));

    this.zoomMode = "fit";

    if (savedMasksB64) {
      await this.loadMasksFromB64(savedMasksB64);
    }

    this.renderAll();
    this._notifyZoomChanged();
  }

  async loadMasksFromB64(masksB64) {
    if (!masksB64) return;
    this._lastWand = null;
    for (const layerKey of ["cavity", "emissive", "team"]) {
      const layerMap = masksB64[layerKey] || {};
      await Promise.all(VIEW_NAMES.map(async (name) => {
        const b64 = layerMap[name] || null;
        const v = this.views[name];
        const m = v.masks[layerKey];
        if (m.b64 === b64 && ((b64 === null && !m.dirty) || b64 !== null)) {
          return;
        }
        m.ctx.clearRect(0, 0, m.canvas.width, m.canvas.height);
        m.dirty = false;
        m.b64 = null;
        if (!b64) return;
        const img = await loadImage(b64);
        if (img) {
          m.ctx.imageSmoothingEnabled = false;
          m.ctx.drawImage(img, 0, 0, m.canvas.width, m.canvas.height);
          m.dirty = true;
          m.b64 = b64;
        }
      }));
    }
    this.renderAll();
  }

  async setSuggestedCavityMasks(masksB64) {
    let anyLoaded = false;
    await Promise.all(VIEW_NAMES.map(async (name) => {
      const v = this.views[name];
      const b64 = masksB64 ? masksB64[name] : null;
      v.suggestedImg = await loadImage(b64);
      if (v.suggestedImg) anyLoaded = true;
    }));
    this.hasSuggestion = anyLoaded;
    this.renderAll();
  }

  clearSuggestion() {
    for (const name of VIEW_NAMES) {
      this.views[name].suggestedImg = null;
    }
    this.hasSuggestion = false;
    this.renderAll();
  }

  /**
   * Merge suggested cavity overlay pixels into canonical cavity mask canvases
   * while preserving user's Lock Solid (green) strokes.
   */
  acceptSuggestion() {
    if (!this.hasSuggestion) return false;
    this._lastWand = null;
    for (const name of VIEW_NAMES) {
      const v = this.views[name];
      if (!v.suggestedImg) continue;
      const m = v.masks.cavity;
      const w = m.canvas.width;
      const h = m.canvas.height;

      const tmp = document.createElement("canvas");
      tmp.width = w;
      tmp.height = h;
      const tctx = tmp.getContext("2d", { willReadFrequently: true });
      tctx.imageSmoothingEnabled = false;
      tctx.drawImage(v.suggestedImg, 0, 0, w, h);
      const sug = tctx.getImageData(0, 0, w, h).data;

      const curImg = m.ctx.getImageData(0, 0, w, h);
      const cur = curImg.data;
      let wrote = false;

      for (let i = 0; i < sug.length; i += 4) {
        if (sug[i + 3] < 20) continue;
        // Preserve existing user Lock Solid (Green) pixels
        if (cur[i + 3] > 20 && cur[i + 1] > 150 && cur[i] < 100 && cur[i + 2] < 100) {
          continue;
        }
        const sr = sug[i], sg = sug[i + 1], sb = sug[i + 2];
        let rgba = BRUSH_RGBA.relief;
        if (sr > 150 && sb < 100) {
          rgba = BRUSH_RGBA.through;
        } else if (sg > 150 && sr < 100 && sb < 100) {
          rgba = BRUSH_RGBA.lock;
        }
        cur[i] = rgba[0];
        cur[i + 1] = rgba[1];
        cur[i + 2] = rgba[2];
        cur[i + 3] = rgba[3];
        wrote = true;
      }

      if (wrote) {
        m.ctx.putImageData(curImg, 0, 0);
        m.dirty = true;
        m.b64 = null;
      }
      v.suggestedImg = null;
    }
    this.hasSuggestion = false;
    this.renderAll();
    const masksB64 = this.exportMasksB64();
    if (this.callbacks.onMaskStrokeCommit) {
      this.callbacks.onMaskStrokeCommit("cavity", null, masksB64);
    }
    if (this.callbacks.onMasksChanged) {
      this.callbacks.onMasksChanged(masksB64, "cavity", null);
    }
    return true;
  }

  clearMaskLayer(layerKey) {
    this._lastWand = null;
    const keys = layerKey === "emissive_team" ? ["emissive", "team"] : [layerKey];
    for (const k of keys) {
      for (const name of VIEW_NAMES) {
        const m = this.views[name].masks[k];
        m.ctx.clearRect(0, 0, m.canvas.width, m.canvas.height);
        m.dirty = false;
        m.b64 = null;
      }
    }
    this.renderAll();
    const masksB64 = this.exportMasksB64();
    if (this.callbacks.onMaskStrokeCommit) {
      this.callbacks.onMaskStrokeCommit(layerKey, null, masksB64);
    }
    if (this.callbacks.onMasksChanged) {
      this.callbacks.onMasksChanged(masksB64, layerKey, null);
    }
  }

  exportSingleMaskB64(layerKey, viewName) {
    const m = this.views[viewName]?.masks?.[layerKey];
    if (!m || !m.dirty) {
      if (m) m.b64 = null;
      return null;
    }
    if (m.b64 !== null) {
      return m.b64;
    }
    const data = m.ctx.getImageData(0, 0, m.canvas.width, m.canvas.height).data;
    let hasPixel = false;
    for (let i = 3; i < data.length; i += 4) {
      if (data[i] > 0) {
        hasPixel = true;
        break;
      }
    }
    if (hasPixel) {
      m.b64 = m.canvas.toDataURL("image/png");
    } else {
      m.dirty = false;
      m.b64 = null;
    }
    return m.b64;
  }

  exportMasksB64() {
    const out = {
      cavity: { top: null, side: null, front: null, back: null },
      emissive: { top: null, side: null, front: null, back: null },
      team: { top: null, side: null, front: null, back: null }
    };
    for (const layerKey of ["cavity", "emissive", "team"]) {
      for (const name of VIEW_NAMES) {
        out[layerKey][name] = this.exportSingleMaskB64(layerKey, name);
      }
    }
    return out;
  }

  // ==================== COORDINATE CONVERSION ====================

  _getViewDrawRect(v) {
    const zoom = Math.max(0.01, v.zoom);
    const drawW = v.w * zoom;
    const drawH = v.h * zoom;
    const drawX = v.hostW / 2 - v.centerX * zoom;
    const drawY = v.hostH / 2 - v.centerY * zoom;
    return { drawX, drawY, drawW, drawH, zoom };
  }

  _eventToCanonical(viewName, e) {
    const v = this.views[viewName];
    const rect = v.canvas.getBoundingClientRect();
    const sx = e.clientX - rect.left;
    const sy = e.clientY - rect.top;
    const hostW = v.hostW > 0 ? v.hostW : Math.max(1, rect.width);
    const hostH = v.hostH > 0 ? v.hostH : Math.max(1, rect.height);
    const zoom = Math.max(0.01, v.zoom);
    const imgX = v.centerX + (sx - hostW / 2) / zoom;
    const imgY = v.centerY + (sy - hostH / 2) / zoom;
    const rx = imgX / Math.max(1, v.w);
    const ry = imgY / Math.max(1, v.h);
    return {
      sx,
      sy,
      imgX,
      imgY,
      inBounds: imgX >= 0 && imgX <= v.w && imgY >= 0 && imgY <= v.h,
      nx: clamp(rx, 0, 1),
      ny: clamp(ry, 0, 1),
      px: clamp(Math.floor(imgX), 0, Math.max(0, v.w - 1)),
      py: clamp(Math.floor(imgY), 0, Math.max(0, v.h - 1))
    };
  }

  // ==================== POINTER & GESTURE INTERACTION ====================

  _cancelAccidentalTouchInteraction() {
    const act = this._interaction;
    if (!act) return;
    if (act.kind === "paint" && act.preStrokeSnapshots) {
      for (const snap of act.preStrokeSnapshots) {
        snap.layer.ctx.putImageData(snap.imageData, 0, 0);
        snap.layer.dirty = snap.dirty;
        snap.layer.b64 = snap.b64;
      }
      this.renderView(act.viewName);
    } else if (act.kind === "rect") {
      this._rect = null;
      this.renderView(act.viewName);
    } else if (act.kind === "part") {
      if (act.createdShape && act.part && Array.isArray(act.part.shapes)) {
        const idx = act.part.shapes.indexOf(act.createdShape);
        if (idx >= 0) act.part.shapes.splice(idx, 1);
      }
      if (act.origShape && act.shape) {
        Object.assign(act.shape, act.origShape);
      }
      if (act.origPivot && act.part) {
        act.part.pivot = [...act.origPivot];
      }
      this.renderAll();
      if (this.callbacks.onPartsChanged) this.callbacks.onPartsChanged(false);
    }
    this._interaction = null;
  }

  _beginPinch(viewName) {
    const v = this.views[viewName];
    const pts = Array.from(v.activePointers.values());
    if (pts.length < 2) return;
    const rect = v.canvas.getBoundingClientRect();
    const p1x = pts[0].clientX - rect.left;
    const p1y = pts[0].clientY - rect.top;
    const p2x = pts[1].clientX - rect.left;
    const p2y = pts[1].clientY - rect.top;
    const midX = (p1x + p2x) * 0.5;
    const midY = (p1y + p2y) * 0.5;
    const dist = Math.max(8, Math.hypot(p2x - p1x, p2y - p1y));
    const anchorImgX = v.centerX + (midX - v.hostW / 2) / Math.max(0.01, v.zoom);
    const anchorImgY = v.centerY + (midY - v.hostH / 2) / Math.max(0.01, v.zoom);

    this._interaction = {
      kind: "pinch",
      viewName,
      startDist: dist,
      startZoom: v.zoom,
      anchorImgX,
      anchorImgY
    };
    this._hover = null;
    v.pinchCooldown = true;
    this.activeViewName = viewName;
    this._updateCanvasCursors();
  }

  _updatePinch(viewName) {
    const it = this._interaction;
    if (!it || it.kind !== "pinch" || it.viewName !== viewName) return;
    const v = this.views[viewName];
    const pts = Array.from(v.activePointers.values());
    if (pts.length < 2) return;
    const rect = v.canvas.getBoundingClientRect();
    const p1x = pts[0].clientX - rect.left;
    const p1y = pts[0].clientY - rect.top;
    const p2x = pts[1].clientX - rect.left;
    const p2y = pts[1].clientY - rect.top;
    const curMidX = (p1x + p2x) * 0.5;
    const curMidY = (p1y + p2y) * 0.5;
    const curDist = Math.max(8, Math.hypot(p2x - p1x, p2y - p1y));

    const nextZoom = clamp(it.startZoom * (curDist / it.startDist), MIN_ZOOM, MAX_ZOOM);
    v.zoom = nextZoom;
    v.displayScale = nextZoom;
    v.isFit = false;
    v.centerX = it.anchorImgX - (curMidX - v.hostW / 2) / nextZoom;
    v.centerY = it.anchorImgY - (curMidY - v.hostH / 2) / nextZoom;
    this._clampViewCenter(v);
    this.zoomMode = String(Number(nextZoom.toFixed(2)));
    this.renderView(viewName);
    this._notifyZoomChanged();
  }

  _bindCanvasEvents(viewName) {
    const v = this.views[viewName];
    const canvas = v.canvas;

    // Prevent context menu on right-click pan
    canvas.addEventListener("contextmenu", (e) => {
      e.preventDefault();
    });

    // Smooth Mouse-Wheel & Trackpad Pinch Zoom anchored at cursor
    canvas.addEventListener("wheel", (e) => {
      e.preventDefault();
      this.activeViewName = viewName;
      const rect = canvas.getBoundingClientRect();
      const sx = e.clientX - rect.left;
      const sy = e.clientY - rect.top;
      if (v.isFit && v.hostW >= 8) {
        v.fitZoom = this._computeFitZoom(v);
        v.zoom = v.fitZoom;
      }
      const deltaNorm = e.deltaMode === 1 ? e.deltaY * 18 : e.deltaY;
      const factor = clamp(Math.exp(-deltaNorm * (e.ctrlKey ? 0.008 : 0.0018)), 0.72, 1.38);
      const nextZoom = clamp(v.zoom * factor, MIN_ZOOM, MAX_ZOOM);

      if (factor < 1 && !v.isFit && v.zoom > v.fitZoom * 1.03 && nextZoom <= v.fitZoom * 1.02) {
        this.resetZoom(viewName);
        return;
      }

      this._applyZoomToView(v, nextZoom, sx, sy);
      this.zoomMode = String(Number(v.zoom.toFixed(2)));
      this.renderView(viewName);
      this._notifyZoomChanged();
    }, { passive: false });

    // Double-click quick zoom toggle in Pan or Preflight mode, or close polygon
    canvas.addEventListener("dblclick", (e) => {
      if (!this.panMode && this.toolMode !== "preflight" &&
          this.maskShapeTool === "polygon" &&
          this._poly?.viewName === viewName &&
          this._poly.points.length >= 3) {
        e.preventDefault();
        this.closeActivePolygon();
        return;
      }
      if (!this.panMode && this.toolMode !== "preflight") return;
      e.preventDefault();
      this.activeViewName = viewName;
      if (!v.isFit && v.zoom > v.fitZoom * 1.15) {
        this.resetZoom(viewName);
      } else {
        const rect = canvas.getBoundingClientRect();
        const sx = e.clientX - rect.left;
        const sy = e.clientY - rect.top;
        const target = Math.max(4, Math.ceil(v.fitZoom * 2.5));
        this._applyZoomToView(v, clamp(target, 2, 8), sx, sy);
        this.zoomMode = String(Number(v.zoom.toFixed(2)));
        this.renderView(viewName);
        this._notifyZoomChanged();
      }
    });

    canvas.addEventListener("pointerdown", (e) => {
      this.activeViewName = viewName;
      if (e.pointerType === "mouse" && e.button !== 0 && e.button !== 1 && e.button !== 2) return;

      v.activePointers.set(e.pointerId, {
        clientX: e.clientX,
        clientY: e.clientY,
        pointerType: e.pointerType
      });
      try {
        canvas.setPointerCapture(e.pointerId);
      } catch (_) {}

      // 2-finger pinch-zoom + pan takes priority over everything on touch
      if (v.activePointers.size >= 2) {
        if (this._interaction && this._interaction.kind !== "pinch") {
          const dt = Date.now() - (this._interaction.startedAt || 0);
          const travel = this._interaction.screenTravel || 0;
          if (
            this._interaction.pointerType === "touch" &&
            (this._interaction.kind === "rect" ||
              this._interaction.kind === "wand_pending" ||
              dt <= PINCH_CANCEL_WINDOW_MS ||
              travel <= PINCH_CANCEL_MAX_TRAVEL_PX)
          ) {
            this._cancelAccidentalTouchInteraction();
          } else {
            this._commitActiveInteraction();
          }
        }
        this._beginPinch(viewName);
        return;
      }

      if (v.pinchCooldown) return;
      if (e.isPrimary === false) return;

      const pt = this._eventToCanonical(viewName, e);

      // Pan mode (Hand button, Spacebar, Middle/Right mouse, or Preflight drag)
      if (this._isPanActive(e)) {
        this._interaction = {
          kind: "pan",
          viewName,
          pointerId: e.pointerId,
          pointerType: e.pointerType,
          startClientX: e.clientX,
          startClientY: e.clientY,
          startCenterX: v.centerX,
          startCenterY: v.centerY,
          startedAt: Date.now(),
          screenTravel: 0
        };
        this._updateCanvasCursors();
        return;
      }

      // Precision shape & selection tools (polygon | rect | wand) when mask target is active
      const maskTarget = this._resolveActiveMaskTarget();
      if (maskTarget && this.maskShapeTool === "polygon") {
        let prevViewName = null;
        if (this._poly && this._poly.viewName !== viewName) {
          prevViewName = this._poly.viewName;
          this._poly = null;
        }
        if (this._poly && this._poly.points.length >= 3) {
          const { drawX, drawY, zoom } = this._getViewDrawRect(v);
          const rx = Math.round(drawX);
          const ry = Math.round(drawY);
          const v0 = this._poly.points[0];
          const v0sx = rx + (v0.x + 0.5) * zoom;
          const v0sy = ry + (v0.y + 0.5) * zoom;
          const snapRadius = e.pointerType === "touch" ? 18 : 12;
          if (Math.hypot(pt.sx - v0sx, pt.sy - v0sy) <= snapRadius) {
            this.closeActivePolygon();
            return;
          }
        }
        if (!this._poly) {
          this._poly = {
            viewName,
            layerKey: maskTarget.layerKey,
            brushKey: maskTarget.brushKey,
            points: [{ x: pt.px, y: pt.py }]
          };
        } else {
          const last = this._poly.points[this._poly.points.length - 1];
          let nextPt = { x: pt.px, y: pt.py };
          if ((e.shiftKey || this._shiftHeld) && last) {
            nextPt = this._snapAnglePoint(last, nextPt, v);
          }
          if (!last || last.x !== nextPt.x || last.y !== nextPt.y) {
            this._poly.points.push(nextPt);
          }
        }
        this._notifyPolygonState();
        if (prevViewName) this.renderView(prevViewName);
        this.renderView(viewName);
        return;
      }

      if (maskTarget && this.maskShapeTool === "rect") {
        this._rect = {
          viewName,
          layerKey: maskTarget.layerKey,
          brushKey: maskTarget.brushKey,
          x0: pt.px,
          y0: pt.py,
          x1: pt.px,
          y1: pt.py,
          pointerId: e.pointerId,
          pointerType: e.pointerType,
          startClientX: e.clientX,
          startClientY: e.clientY,
          screenTravel: 0,
          startedAt: Date.now()
        };
        this._interaction = {
          kind: "rect",
          viewName,
          pointerId: e.pointerId,
          pointerType: e.pointerType,
          startClientX: e.clientX,
          startClientY: e.clientY,
          screenTravel: 0,
          startedAt: Date.now()
        };
        this.renderView(viewName);
        return;
      }

      if (maskTarget && this.maskShapeTool === "wand") {
        if (!pt.inBounds) return;
        if (e.pointerType === "touch") {
          // Defer touch wand to pointerup so 2-finger pinch never triggers accidental flood fill
          this._interaction = {
            kind: "wand_pending",
            viewName,
            layerKey: maskTarget.layerKey,
            brushKey: maskTarget.brushKey,
            pointerId: e.pointerId,
            pointerType: "touch",
            px: pt.px,
            py: pt.py,
            startClientX: e.clientX,
            startClientY: e.clientY,
            screenTravel: 0,
            startedAt: Date.now()
          };
        } else {
          this._runWandFill(viewName, maskTarget.layerKey, maskTarget.brushKey, pt.px, pt.py);
        }
        return;
      }

      if (this.toolMode === "cavity") {
        if (!pt.inBounds && Math.min(Math.abs(pt.imgX), Math.abs(pt.imgX - v.w)) > this.cavBrushSize) return;
        this._startBrushStroke(viewName, "cavity", this.cavBrush, this.cavBrushSize, pt.px, pt.py, e);
        return;
      }

      if (this.toolMode === "emissive_team") {
        if (this.etTool === "eyedrop_team" || this.etTool === "eyedrop_emissive") {
          if (!pt.inBounds) return;
          if (e.pointerType === "touch") {
            // Defer touch eyedrop to pointerup so 2-finger pinch never triggers accidental HSV pick
            this._interaction = {
              kind: "eyedrop_pending",
              viewName,
              pointerId: e.pointerId,
              pointerType: "touch",
              px: pt.px,
              py: pt.py,
              startClientX: e.clientX,
              startClientY: e.clientY,
              screenTravel: 0,
              startedAt: Date.now(),
              target: this.etTool === "eyedrop_team" ? "team" : "emissive"
            };
          } else {
            this._runEyedropper(viewName, pt.px, pt.py, this.etTool === "eyedrop_team" ? "team" : "emissive");
          }
          return;
        }
        if (!pt.inBounds && Math.min(Math.abs(pt.imgX), Math.abs(pt.imgX - v.w)) > this.etBrushSize) return;
        if (this.etTool === "eraser") {
          this._startBrushStroke(viewName, "emissive_team_both", "eraser", this.etBrushSize, pt.px, pt.py, e);
        } else if (this.etTool === "em_add" || this.etTool === "em_erase") {
          this._startBrushStroke(viewName, "emissive", this.etTool, this.etBrushSize, pt.px, pt.py, e);
        } else if (this.etTool === "tm_add" || this.etTool === "tm_erase") {
          this._startBrushStroke(viewName, "team", this.etTool, this.etBrushSize, pt.px, pt.py, e);
        }
        return;
      }

      if (this.toolMode === "parts") {
        this._startPartInteraction(viewName, pt, e);
      }
    });

    canvas.addEventListener("pointermove", (e) => {
      if (v.activePointers.has(e.pointerId)) {
        v.activePointers.set(e.pointerId, {
          clientX: e.clientX,
          clientY: e.clientY,
          pointerType: e.pointerType
        });
      }

      if (this._interaction?.kind === "pinch" && this._interaction.viewName === viewName) {
        this._updatePinch(viewName);
        return;
      }

      if (v.pinchCooldown) return;
      if (e.isPrimary === false) return;

      this._hoveredViewName = viewName;
      const pt = this._eventToCanonical(viewName, e);
      this._hover = {
        viewName,
        px: pt.px,
        py: pt.py,
        sx: pt.sx,
        sy: pt.sy,
        pointerType: e.pointerType,
        inBounds: pt.inBounds
      };

      if (!this._interaction) {
        if (this.toolMode === "cavity" || this.toolMode === "emissive_team") {
          this.renderView(viewName);
        }
        return;
      }

      if (this._interaction.viewName !== viewName) return;

      if (this._interaction.startClientX !== undefined) {
        this._interaction.screenTravel = Math.max(
          this._interaction.screenTravel || 0,
          Math.hypot(e.clientX - this._interaction.startClientX, e.clientY - this._interaction.startClientY)
        );
      }

      if (this._interaction.kind === "pan") {
        const dxScreen = e.clientX - this._interaction.startClientX;
        const dyScreen = e.clientY - this._interaction.startClientY;
        const zoom = Math.max(0.01, v.zoom);
        v.centerX = this._interaction.startCenterX - dxScreen / zoom;
        v.centerY = this._interaction.startCenterY - dyScreen / zoom;
        this._clampViewCenter(v);
        this.renderView(viewName);
      } else if (this._interaction.kind === "paint") {
        this._continueBrushStroke(pt.px, pt.py);
      } else if (this._interaction.kind === "rect") {
        if (this._rect && this._rect.viewName === viewName) {
          this._rect.x1 = pt.px;
          this._rect.y1 = pt.py;
          this._rect.screenTravel = this._interaction.screenTravel || 0;
          this.renderView(viewName);
        }
      } else if (this._interaction.kind === "part") {
        this._continuePartInteraction(pt);
      }
    });

    const finish = (e) => {
      v.activePointers.delete(e.pointerId);
      try {
        if (canvas.hasPointerCapture?.(e.pointerId)) {
          canvas.releasePointerCapture(e.pointerId);
        }
      } catch (_) {}

      const isTouch = e.pointerType === "touch";
      if (isTouch) {
        this._hover = null;
      }

      if (this._interaction?.kind === "pinch" && this._interaction.viewName === viewName) {
        if (v.activePointers.size < 2) {
          this._interaction = null;
          this._updateCanvasCursors();
        }
        if (v.activePointers.size === 0) {
          v.pinchCooldown = false;
        }
        return;
      }

      if (v.activePointers.size === 0) {
        v.pinchCooldown = false;
      }

      if (e.isPrimary === false) return;
      if (!this._interaction) {
        if (isTouch) this.renderView(viewName);
        return;
      }
      if (this._interaction.viewName !== viewName) return;

      this._commitActiveInteraction();
    };

    canvas.addEventListener("pointerup", finish);
    canvas.addEventListener("pointercancel", finish);
    canvas.addEventListener("pointerenter", () => {
      this._hoveredViewName = viewName;
    });
    canvas.addEventListener("pointerleave", () => {
      if (this._hoveredViewName === viewName) {
        this._hoveredViewName = null;
      }
      if (!this._interaction) {
        this._hover = null;
        this.renderView(viewName);
      }
    });
  }

  _commitActiveInteraction() {
    const act = this._interaction;
    if (!act) return;
    this._interaction = null;
    this._updateCanvasCursors();

    if (act.kind === "paint") {
      if (this.callbacks.onMaskStrokeCommit) {
        this.callbacks.onMaskStrokeCommit(act.layerKey, act.viewName);
      }
      if (this.callbacks.onMasksChanged) {
        this.callbacks.onMasksChanged(this.exportMasksB64(), act.layerKey, act.viewName);
      }
    } else if (act.kind === "rect") {
      const rect = this._rect;
      this._rect = null;
      if (rect && rect.viewName === act.viewName) {
        this._lastWand = null;
        this._fillRectOnMask(rect.viewName, rect.layerKey, rect.brushKey, rect.x0, rect.y0, rect.x1, rect.y1);
        if (this.callbacks.onMaskStrokeCommit) {
          this.callbacks.onMaskStrokeCommit(rect.layerKey, rect.viewName);
        }
        if (this.callbacks.onMasksChanged) {
          this.callbacks.onMasksChanged(this.exportMasksB64(), rect.layerKey, rect.viewName);
        }
      }
    } else if (act.kind === "wand_pending") {
      if ((act.screenTravel || 0) <= 18) {
        this._runWandFill(act.viewName, act.layerKey, act.brushKey, act.px, act.py);
      }
    } else if (act.kind === "part") {
      if (this.callbacks.onPartsChanged) {
        this.callbacks.onPartsChanged(true);
      }
    } else if (act.kind === "eyedrop_pending") {
      if ((act.screenTravel || 0) <= 18) {
        this._runEyedropper(act.viewName, act.px, act.py, act.target);
      }
    }
    this.renderAll();
  }

  // ==================== CRISP PIXEL BRUSH ENGINE ====================

  _startBrushStroke(viewName, layerKey, brushKey, radius, px, py, e = null) {
    this._lastWand = null;
    const v = this.views[viewName];
    let preStrokeSnapshots = null;
    if (e && e.pointerType === "touch") {
      const layers = this._resolveMaskLayers(v, layerKey);
      preStrokeSnapshots = layers.map((m) => ({
        layer: m,
        imageData: m.ctx.getImageData(0, 0, m.canvas.width, m.canvas.height),
        dirty: m.dirty,
        b64: m.b64
      }));
    }

    this._interaction = {
      kind: "paint",
      viewName,
      layerKey,
      brushKey,
      radius,
      lastX: px,
      lastY: py,
      pointerType: e?.pointerType || "mouse",
      startClientX: e?.clientX ?? 0,
      startClientY: e?.clientY ?? 0,
      screenTravel: 0,
      startedAt: Date.now(),
      preStrokeSnapshots
    };
    this._stampLine(viewName, layerKey, brushKey, radius, px, py, px, py);
    this.renderView(viewName);
  }

  _continueBrushStroke(px, py) {
    const it = this._interaction;
    this._stampLine(it.viewName, it.layerKey, it.brushKey, it.radius, it.lastX, it.lastY, px, py);
    it.lastX = px;
    it.lastY = py;
    this.renderView(it.viewName);
  }

  _stampLine(viewName, layerKey, brushKey, radius, x0, y0, x1, y1) {
    const v = this.views[viewName];
    const layers = this._resolveMaskLayers(v, layerKey);
    if (layers.length === 0) return;
    const rgba = BRUSH_RGBA[brushKey] || BRUSH_RGBA.eraser;
    const singlePixel = Number(radius) <= 1;
    const rFloat = singlePixel ? 0 : Math.max(1, Number(radius) - 0.5);
    const rCeil = Math.ceil(rFloat);
    const r2 = rFloat * rFloat;
    const mirrorActive = this._isMirrorActiveForView(viewName);

    const dx = x1 - x0;
    const dy = y1 - y0;
    const steps = Math.max(1, Math.ceil(Math.hypot(dx, dy)));

    for (const m of layers) {
      const w = m.canvas.width;
      const h = m.canvas.height;
      const img = m.ctx.getImageData(0, 0, w, h);
      const data = img.data;

      const writePx = (px, py) => {
        if (px >= 0 && px < w && py >= 0 && py < h) {
          const idx = (py * w + px) * 4;
          data[idx] = rgba[0];
          data[idx + 1] = rgba[1];
          data[idx + 2] = rgba[2];
          data[idx + 3] = rgba[3];
        }
        if (mirrorActive) {
          const mpx = (w - 1) - px;
          if (mpx >= 0 && mpx < w && py >= 0 && py < h) {
            const midx = (py * w + mpx) * 4;
            data[midx] = rgba[0];
            data[midx + 1] = rgba[1];
            data[midx + 2] = rgba[2];
            data[midx + 3] = rgba[3];
          }
        }
      };

      for (let s = 0; s <= steps; s++) {
        const cx = Math.round(x0 + (dx * s) / steps);
        const cy = Math.round(y0 + (dy * s) / steps);
        if (singlePixel) {
          writePx(cx, cy);
          continue;
        }
        const minX = Math.max(0, cx - rCeil);
        const maxX = Math.min(w - 1, cx + rCeil);
        const minY = Math.max(0, cy - rCeil);
        const maxY = Math.min(h - 1, cy + rCeil);

        for (let py = minY; py <= maxY; py++) {
          const oy = py - cy;
          for (let px = minX; px <= maxX; px++) {
            const ox = px - cx;
            if (ox * ox + oy * oy <= r2) {
              writePx(px, py);
            }
          }
        }
      }

      m.ctx.putImageData(img, 0, 0);
      m.dirty = true;
      m.b64 = null;
    }
  }

  _fillRectOnMask(viewName, layerKey, brushKey, x0, y0, x1, y1) {
    const v = this.views[viewName];
    if (!v) return;
    const layers = this._resolveMaskLayers(v, layerKey);
    if (layers.length === 0) return;

    const rgba = BRUSH_RGBA[brushKey] || BRUSH_RGBA.eraser;
    const [r, g, b, a] = rgba;
    const mirrorActive = this._isMirrorActiveForView(viewName);

    for (const m of layers) {
      const w = m.canvas.width;
      const h = m.canvas.height;
      if (w <= 0 || h <= 0) continue;

      const minX = clamp(Math.min(x0, x1), 0, w - 1);
      const maxX = clamp(Math.max(x0, x1), 0, w - 1);
      const minY = clamp(Math.min(y0, y1), 0, h - 1);
      const maxY = clamp(Math.max(y0, y1), 0, h - 1);

      const img = m.ctx.getImageData(0, 0, w, h);
      const data = img.data;

      const fillBox = (bx0, bx1) => {
        for (let y = minY; y <= maxY; y++) {
          const rowOff = y * w * 4;
          for (let x = bx0; x <= bx1; x++) {
            const idx = rowOff + x * 4;
            data[idx] = r;
            data[idx + 1] = g;
            data[idx + 2] = b;
            data[idx + 3] = a;
          }
        }
      };

      fillBox(minX, maxX);
      if (mirrorActive) {
        const mMinX = clamp((w - 1) - maxX, 0, w - 1);
        const mMaxX = clamp((w - 1) - minX, 0, w - 1);
        fillBox(mMinX, mMaxX);
      }

      m.ctx.putImageData(img, 0, 0);
      m.dirty = true;
      m.b64 = null;
    }
  }

  // ==================== OKLAB MAGIC WAND ENGINE ====================

  _ensureBaseOklab(v) {
    if (!v || !v.baseData) return null;
    const total = v.w * v.h;
    if (v.baseOklab && v.baseOklab.length === total * 3) {
      return v.baseOklab;
    }
    const src = v.baseData.data;
    const lab = new Float32Array(total * 3);
    for (let i = 0; i < total; i++) {
      const p = i * 4;
      const rl = SRGB_LINEAR_LUT[src[p]];
      const gl = SRGB_LINEAR_LUT[src[p + 1]];
      const bl = SRGB_LINEAR_LUT[src[p + 2]];
      const l = Math.cbrt(0.4122214708 * rl + 0.5363325363 * gl + 0.0514459929 * bl);
      const m = Math.cbrt(0.2119034982 * rl + 0.6806995451 * gl + 0.1073969566 * bl);
      const s = Math.cbrt(0.0883024619 * rl + 0.2817188376 * gl + 0.6299787005 * bl);
      const o = i * 3;
      lab[o] = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
      lab[o + 1] = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
      lab[o + 2] = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;
    }
    v.baseOklab = lab;
    return lab;
  }

  _floodFillMask(v, targetData, seedX, seedY, rgba, tolerance) {
    if (!v || !v.baseData || !targetData) return 0;
    const w = v.w;
    const h = v.h;
    if (seedX < 0 || seedX >= w || seedY < 0 || seedY >= h) return 0;

    const base = v.baseData.data;
    const total = w * h;
    const seedIdx = seedY * w + seedX;
    const seedA = base[seedIdx * 4 + 3];
    const [r, g, b, a] = rgba;

    const visited = new Uint8Array(total);
    const queue = new Int32Array(total);
    let head = 0;
    let tail = 0;

    visited[seedIdx] = 1;
    queue[tail++] = seedIdx;

    if (seedA >= 16) {
      // Case A: Solid seed -> 4-neighbor Oklab BFS strictly within alpha >= 16
      const oklab = this._ensureBaseOklab(v);
      const sOff = seedIdx * 3;
      const L0 = oklab[sOff];
      const a0 = oklab[sOff + 1];
      const b0 = oklab[sOff + 2];

      while (head < tail) {
        const idx = queue[head++];
        const p = idx * 4;
        targetData[p] = r;
        targetData[p + 1] = g;
        targetData[p + 2] = b;
        targetData[p + 3] = a;

        const x = idx % w;
        const y = (idx - x) / w;

        if (x > 0) {
          const n = idx - 1;
          if (!visited[n] && base[n * 4 + 3] >= 16) {
            const no = n * 3;
            if (Math.hypot(oklab[no] - L0, oklab[no + 1] - a0, oklab[no + 2] - b0) * 100.0 <= tolerance) {
              visited[n] = 1;
              queue[tail++] = n;
            }
          }
        }
        if (x + 1 < w) {
          const n = idx + 1;
          if (!visited[n] && base[n * 4 + 3] >= 16) {
            const no = n * 3;
            if (Math.hypot(oklab[no] - L0, oklab[no + 1] - a0, oklab[no + 2] - b0) * 100.0 <= tolerance) {
              visited[n] = 1;
              queue[tail++] = n;
            }
          }
        }
        if (y > 0) {
          const n = idx - w;
          if (!visited[n] && base[n * 4 + 3] >= 16) {
            const no = n * 3;
            if (Math.hypot(oklab[no] - L0, oklab[no + 1] - a0, oklab[no + 2] - b0) * 100.0 <= tolerance) {
              visited[n] = 1;
              queue[tail++] = n;
            }
          }
        }
        if (y + 1 < h) {
          const n = idx + w;
          if (!visited[n] && base[n * 4 + 3] >= 16) {
            const no = n * 3;
            if (Math.hypot(oklab[no] - L0, oklab[no + 1] - a0, oklab[no + 2] - b0) * 100.0 <= tolerance) {
              visited[n] = 1;
              queue[tail++] = n;
            }
          }
        }
      }
      return tail;
    }

    // Case B: Transparent seed -> 4-neighbor BFS within alpha < 16 with exterior-sky guard
    let touchesTop = false;
    let touchesBottom = false;
    let touchesLeft = false;
    let touchesRight = false;

    while (head < tail) {
      const idx = queue[head++];
      const x = idx % w;
      const y = (idx - x) / w;
      if (x === 0) touchesLeft = true;
      if (x === w - 1) touchesRight = true;
      if (y === 0) touchesTop = true;
      if (y === h - 1) touchesBottom = true;

      if (x > 0) {
        const n = idx - 1;
        if (!visited[n] && base[n * 4 + 3] < 16) {
          visited[n] = 1;
          queue[tail++] = n;
        }
      }
      if (x + 1 < w) {
        const n = idx + 1;
        if (!visited[n] && base[n * 4 + 3] < 16) {
          visited[n] = 1;
          queue[tail++] = n;
        }
      }
      if (y > 0) {
        const n = idx - w;
        if (!visited[n] && base[n * 4 + 3] < 16) {
          visited[n] = 1;
          queue[tail++] = n;
        }
      }
      if (y + 1 < h) {
        const n = idx + w;
        if (!visited[n] && base[n * 4 + 3] < 16) {
          visited[n] = 1;
          queue[tail++] = n;
        }
      }
    }

    const count = tail;
    const edgeCount = (touchesTop ? 1 : 0) + (touchesBottom ? 1 : 0) + (touchesLeft ? 1 : 0) + (touchesRight ? 1 : 0);
    if (edgeCount >= 2 || (edgeCount >= 1 && count > total * 0.40)) {
      return 0;
    }

    for (let i = 0; i < count; i++) {
      const p = queue[i] * 4;
      targetData[p] = r;
      targetData[p + 1] = g;
      targetData[p + 2] = b;
      targetData[p + 3] = a;
    }
    return count;
  }

  _applyWandToSnapshots(v, preSnapshots, seedX, seedY, rgba, tolerance, mirrorX) {
    let totalFilled = 0;
    for (const snap of preSnapshots) {
      const m = snap.layer;
      const w = m.canvas.width;
      const h = m.canvas.height;
      const workImg = m.ctx.createImageData(w, h);
      workImg.data.set(snap.imageData.data);

      let filled = this._floodFillMask(v, workImg.data, seedX, seedY, rgba, tolerance);
      if (mirrorX) {
        const mx = this._mirrorXCoord(v, seedX);
        if (mx !== seedX) {
          filled += this._floodFillMask(v, workImg.data, mx, seedY, rgba, tolerance);
        }
      }

      if (filled > 0) {
        m.ctx.putImageData(workImg, 0, 0);
        m.dirty = true;
        m.b64 = null;
        totalFilled += filled;
      } else {
        m.ctx.putImageData(snap.imageData, 0, 0);
        m.dirty = snap.dirty;
        m.b64 = snap.b64;
      }
    }
    return totalFilled;
  }

  _runWandFill(viewName, layerKey, brushKey, px, py) {
    const v = this.views[viewName];
    if (!v || !v.baseData) return false;
    const layers = this._resolveMaskLayers(v, layerKey);
    if (layers.length === 0) return false;

    const rgba = BRUSH_RGBA[brushKey] || BRUSH_RGBA.eraser;
    const mirrorX = this._isMirrorActiveForView(viewName);
    const preSnapshots = layers.map((m) => ({
      layer: m,
      imageData: m.ctx.getImageData(0, 0, m.canvas.width, m.canvas.height),
      dirty: m.dirty,
      b64: m.b64
    }));

    const totalFilled = this._applyWandToSnapshots(v, preSnapshots, px, py, rgba, this.wandTolerance, mirrorX);
    if (totalFilled <= 0) {
      this._lastWand = null;
      return false;
    }

    const opId = ++this._wandOpSeq;
    this._lastWand = {
      opId,
      viewName,
      layerKey,
      brushKey,
      seedX: px,
      seedY: py,
      mirrorX,
      preSnapshots
    };

    this.renderView(viewName);
    if (this.callbacks.onMaskStrokeCommit) {
      this.callbacks.onMaskStrokeCommit(layerKey, viewName, {
        coalesceKey: "wand:" + opId,
        coalesceMs: 120000
      });
    }
    if (this.callbacks.onMasksChanged) {
      this.callbacks.onMasksChanged(this.exportMasksB64(), layerKey, viewName);
    }
    return true;
  }

  retuneLastWand(tolerance, commit = false) {
    this.setWandTolerance(tolerance);
    if (!this._lastWand) return false;
    const wOp = this._lastWand;
    const v = this.views[wOp.viewName];
    if (!v || !v.baseData) return false;

    const rgba = BRUSH_RGBA[wOp.brushKey] || BRUSH_RGBA.eraser;
    this._applyWandToSnapshots(v, wOp.preSnapshots, wOp.seedX, wOp.seedY, rgba, this.wandTolerance, wOp.mirrorX);
    this.renderView(wOp.viewName);

    if (commit) {
      if (this.callbacks.onMaskStrokeCommit) {
        this.callbacks.onMaskStrokeCommit(wOp.layerKey, wOp.viewName, {
          coalesceKey: "wand:" + wOp.opId,
          coalesceMs: 120000
        });
      }
      if (this.callbacks.onMasksChanged) {
        this.callbacks.onMasksChanged(this.exportMasksB64(), wOp.layerKey, wOp.viewName);
      }
    }
    return true;
  }

  _fillPolygonOnMask(viewName, layerKey, brushKey, points, mirrorX = false) {
    const v = this.views[viewName];
    if (!v || !Array.isArray(points) || points.length < 3) return;
    const layers = this._resolveMaskLayers(v, layerKey);
    if (layers.length === 0) return;

    const rgba = BRUSH_RGBA[brushKey] || BRUSH_RGBA.eraser;
    const [r, g, b, a] = rgba;
    const n = points.length;

    let rawMinY = Infinity;
    let rawMaxY = -Infinity;
    for (let i = 0; i < n; i++) {
      if (points[i].y < rawMinY) rawMinY = points[i].y;
      if (points[i].y > rawMaxY) rawMaxY = points[i].y;
    }

    for (const m of layers) {
      const w = m.canvas.width;
      const h = m.canvas.height;
      if (w <= 0 || h <= 0) continue;
      const img = m.ctx.getImageData(0, 0, w, h);
      const data = img.data;

      const writePx = (px, py) => {
        if (px >= 0 && px < w && py >= 0 && py < h) {
          const idx = (py * w + px) * 4;
          data[idx] = r;
          data[idx + 1] = g;
          data[idx + 2] = b;
          data[idx + 3] = a;
        }
        if (mirrorX) {
          const mpx = (w - 1) - px;
          if (mpx >= 0 && mpx < w && py >= 0 && py < h) {
            const midx = (py * w + mpx) * 4;
            data[midx] = r;
            data[midx + 1] = g;
            data[midx + 2] = b;
            data[midx + 3] = a;
          }
        }
      };

      const minY = Math.max(0, Math.floor(rawMinY));
      const maxY = Math.min(h - 1, Math.ceil(rawMaxY));

      // 1. Even-odd pure-byte pixel-center scanline fill (zero anti-aliasing, unclipped)
      for (let y = minY; y <= maxY; y++) {
        const sy = y + 0.5;
        const xs = [];
        for (let i = 0; i < n; i++) {
          const p0 = points[i];
          const p1 = points[(i + 1) % n];
          const x0 = p0.x + 0.5;
          const y0 = p0.y + 0.5;
          const x1 = p1.x + 0.5;
          const y1 = p1.y + 0.5;
          if ((y0 <= sy && y1 > sy) || (y1 <= sy && y0 > sy)) {
            const ix = x0 + ((sy - y0) * (x1 - x0)) / (y1 - y0);
            xs.push(ix);
          }
        }
        if (xs.length < 2) continue;
        xs.sort((u, wv) => u - wv);
        for (let k = 0; k + 1 < xs.length; k += 2) {
          const xStart = Math.max(0, Math.ceil(xs[k] - 0.5));
          const xEnd = Math.min(w - 1, Math.floor(xs[k + 1] - 0.5));
          for (let x = xStart; x <= xEnd; x++) {
            writePx(x, y);
          }
        }
      }

      // 2. Integer Bresenham 1px edge pass along every closed segment
      for (let i = 0; i < n; i++) {
        const p0 = points[i];
        const p1 = points[(i + 1) % n];
        let x0 = Math.round(p0.x);
        let y0 = Math.round(p0.y);
        const x1 = Math.round(p1.x);
        const y1 = Math.round(p1.y);
        const dx = Math.abs(x1 - x0);
        const dy = Math.abs(y1 - y0);
        const sx = x0 < x1 ? 1 : -1;
        const sy = y0 < y1 ? 1 : -1;
        let err = dx - dy;
        while (true) {
          writePx(x0, y0);
          if (x0 === x1 && y0 === y1) break;
          const e2 = 2 * err;
          if (e2 > -dy) {
            err -= dy;
            x0 += sx;
          }
          if (e2 < dx) {
            err += dx;
            y0 += sy;
          }
        }
      }

      m.dirty = true;
      m.b64 = null;
      m.ctx.putImageData(img, 0, 0);
    }
  }

  // ==================== EYEDROPPER (PIXEL HSV) ====================

  _runEyedropper(viewName, px, py, target) {
    const v = this.views[viewName];
    if (!v.baseData) return;
    const idx = (py * v.w + px) * 4;
    const d = v.baseData.data;
    const r = d[idx], g = d[idx + 1], b = d[idx + 2], a = d[idx + 3];
    if (a < 16) return;
    const hsv = rgbToHsv(r, g, b);
    if (this.callbacks.onEyedropperPick) {
      this.callbacks.onEyedropperPick({ target, r, g, b, ...hsv });
    }
  }

  // ==================== INTERACTIVE 3D PARTS (CYLINDER + BOX + PIVOT) ====================

  _ensureActivePart(defaultShapeType = "cylinder") {
    let part = this.partsRef.find((p) => p.id === this.selectedPartId);
    if (!part && this.callbacks.onRequestCreatePart) {
      part = this.callbacks.onRequestCreatePart(defaultShapeType);
      if (part) this.selectedPartId = part.id;
    }
    return part;
  }

  _getShapeRectOnView(viewName, shape) {
    const z0 = clamp(shape.z0 ?? 0.5, 0, 1);
    const z1 = clamp(shape.z1 ?? 1.0, 0, 1);
    let x0, x1, y0, y1;
    if (shape.type === "cylinder") {
      const cx = shape.cx ?? 0.5;
      const cy = shape.cy ?? 0.5;
      const rad = shape.radius ?? 0.2;
      x0 = cx - rad; x1 = cx + rad;
      y0 = cy - rad; y1 = cy + rad;
    } else {
      x0 = shape.x0 ?? 0.3; x1 = shape.x1 ?? 0.7;
      y0 = shape.y0 ?? 0.3; y1 = shape.y1 ?? 0.7;
    }

    if (viewName === "top") {
      return { u0: x0, u1: x1, v0: y0, v1: y1 };
    }
    if (viewName === "side") {
      return { u0: 1 - y1, u1: 1 - y0, v0: 1 - z1, v1: 1 - z0 };
    }
    if (viewName === "front") {
      return { u0: x0, u1: x1, v0: 1 - z1, v1: 1 - z0 };
    }
    // back: col 0 = right (x=1), col W-1 = left (x=0)
    return { u0: 1 - x1, u1: 1 - x0, v0: 1 - z1, v1: 1 - z0 };
  }

  _startPartInteraction(viewName, pt, e = null) {
    const nx = pt.nx;
    const ny = pt.ny;
    const meta = {
      pointerType: e?.pointerType || "mouse",
      startClientX: e?.clientX ?? 0,
      startClientY: e?.clientY ?? 0,
      screenTravel: 0,
      startedAt: Date.now()
    };

    // 1. Move Pivot mode (on TOP)
    if (this.partTool === "move_pivot" && viewName === "top") {
      const part = this._ensureActivePart("cylinder");
      if (!part) return;
      const origPivot = part.pivot ? [...part.pivot] : [0.5, 0.5];
      part.pivot = [Number(nx.toFixed(3)), Number(ny.toFixed(3))];
      this._interaction = { kind: "part", viewName, mode: "move_pivot", part, origPivot, ...meta };
      this.renderAll();
      if (this.callbacks.onPartsChanged) this.callbacks.onPartsChanged(false);
      return;
    }

    // 2. Draw new Cylinder on TOP
    if (this.partTool === "draw_cyl" && viewName === "top") {
      const part = this._ensureActivePart("cylinder");
      if (!part) return;
      const origPivot = part.pivot ? [...part.pivot] : [0.5, 0.5];
      const newShape = {
        type: "cylinder",
        cx: Number(nx.toFixed(3)),
        cy: Number(ny.toFixed(3)),
        radius: 0.06,
        z0: 0.55,
        z1: 1.0
      };
      part.shapes.push(newShape);
      if (part.shapes.length === 1) {
        part.pivot = [newShape.cx, newShape.cy];
      }
      this._interaction = {
        kind: "part",
        viewName,
        mode: "draw_cyl",
        part,
        shape: newShape,
        createdShape: newShape,
        origPivot,
        startX: nx,
        startY: ny,
        ...meta
      };
      this.renderAll();
      if (this.callbacks.onPartsChanged) this.callbacks.onPartsChanged(false);
      return;
    }

    // 3. Draw new Box on TOP
    if (this.partTool === "draw_box" && viewName === "top") {
      const part = this._ensureActivePart("box");
      if (!part) return;
      const newShape = {
        type: "box",
        x0: Number(nx.toFixed(3)),
        x1: Number(clamp(nx + 0.05, 0, 1).toFixed(3)),
        y0: Number(ny.toFixed(3)),
        y1: Number(clamp(ny + 0.05, 0, 1).toFixed(3)),
        z0: 0.55,
        z1: 1.0
      };
      part.shapes.push(newShape);
      this._interaction = {
        kind: "part",
        viewName,
        mode: "draw_box",
        part,
        shape: newShape,
        createdShape: newShape,
        startX: nx,
        startY: ny,
        ...meta
      };
      this.renderAll();
      if (this.callbacks.onPartsChanged) this.callbacks.onPartsChanged(false);
      return;
    }

    // 4. Select & Drag existing pivot, shape handles, or Z-band edges
    const hit = this._hitTestParts(viewName, nx, ny, e);
    if (!hit) return;

    if (hit.part.id !== this.selectedPartId) {
      this.selectedPartId = hit.part.id;
      if (this.callbacks.onSelectPart) this.callbacks.onSelectPart(hit.part.id);
    }

    this._interaction = {
      kind: "part",
      viewName,
      mode: hit.handle,
      part: hit.part,
      shape: hit.shape,
      startX: nx,
      startY: ny,
      origShape: hit.shape ? { ...hit.shape } : null,
      origPivot: hit.part?.pivot ? [...hit.part.pivot] : null,
      ...meta
    };
    this.renderAll();
  }

  _hitTestParts(viewName, nx, ny, e = null) {
    const v = this.views[viewName];
    const drawW = Math.max(1, v.w * v.zoom);
    const drawH = Math.max(1, v.h * v.zoom);
    const hitPx = e && e.pointerType === "touch" ? 22 : 11;
    const tolX = clamp(hitPx / drawW, 0.008, 0.12);
    const tolY = clamp(hitPx / drawH, 0.008, 0.12);
    const tol = Math.max(tolX, tolY);

    // Prioritize selected part first
    const ordered = [...this.partsRef].sort((a, b) => (a.id === this.selectedPartId ? -1 : b.id === this.selectedPartId ? 1 : 0));

    // Check pivot crosshair on TOP first
    if (viewName === "top") {
      for (const part of ordered) {
        if (!part.visible) continue;
        const px = part.pivot?.[0] ?? 0.5;
        const py = part.pivot?.[1] ?? 0.5;
        if (Math.hypot((nx - px) * drawW, (ny - py) * drawH) <= hitPx) {
          return { part, shape: null, handle: "move_pivot" };
        }
      }
    }

    // Check shapes
    for (const part of ordered) {
      if (!part.visible) continue;
      for (const shape of part.shapes || []) {
        if (viewName === "top") {
          if (shape.type === "cylinder") {
            const d = Math.hypot(nx - shape.cx, ny - shape.cy);
            if (Math.abs(d - shape.radius) <= tol) {
              return { part, shape, handle: "cyl_radius" };
            }
            if (d <= shape.radius) {
              return { part, shape, handle: "top_move" };
            }
          } else {
            const nearL = Math.abs(nx - shape.x0) <= tolX;
            const nearR = Math.abs(nx - shape.x1) <= tolX;
            const nearT = Math.abs(ny - shape.y0) <= tolY;
            const nearB = Math.abs(ny - shape.y1) <= tolY;
            if (ny >= shape.y0 - tolY && ny <= shape.y1 + tolY && nx >= shape.x0 - tolX && nx <= shape.x1 + tolX) {
              if (nearR && nearB) return { part, shape, handle: "box_rb" };
              if (nearL && nearT) return { part, shape, handle: "box_lt" };
              if (nearR) return { part, shape, handle: "box_r" };
              if (nearL) return { part, shape, handle: "box_l" };
              if (nearB) return { part, shape, handle: "box_b" };
              if (nearT) return { part, shape, handle: "box_t" };
              return { part, shape, handle: "top_move" };
            }
          }
        } else {
          // SIDE / FRONT / BACK elevation views -> Z-band handles
          const r = this._getShapeRectOnView(viewName, shape);
          if (nx >= r.u0 - tolX && nx <= r.u1 + tolX && ny >= r.v0 - tolY && ny <= r.v1 + tolY) {
            if (Math.abs(ny - r.v0) <= tolY) return { part, shape, handle: "z_top" };
            if (Math.abs(ny - r.v1) <= tolY) return { part, shape, handle: "z_bot" };
            return { part, shape, handle: "z_move" };
          }
        }
      }
    }
    return null;
  }

  _continuePartInteraction(pt) {
    const it = this._interaction;
    const nx = pt.nx;
    const ny = pt.ny;
    const dx = nx - it.startX;
    const dy = ny - it.startY;
    const s = it.shape;
    const o = it.origShape;

    if (it.mode === "move_pivot") {
      it.part.pivot = [Number(nx.toFixed(3)), Number(ny.toFixed(3))];
    } else if (it.mode === "draw_cyl") {
      s.radius = Number(clamp(Math.hypot(dx, dy), 0.03, 0.5).toFixed(3));
    } else if (it.mode === "draw_box") {
      s.x0 = Number(Math.min(it.startX, nx).toFixed(3));
      s.x1 = Number(Math.max(it.startX, nx).toFixed(3));
      s.y0 = Number(Math.min(it.startY, ny).toFixed(3));
      s.y1 = Number(Math.max(it.startY, ny).toFixed(3));
    } else if (it.mode === "cyl_radius") {
      s.radius = Number(clamp(Math.hypot(nx - s.cx, ny - s.cy), 0.03, 0.5).toFixed(3));
    } else if (it.mode === "top_move") {
      if (s.type === "cylinder") {
        s.cx = Number(clamp(o.cx + dx, 0, 1).toFixed(3));
        s.cy = Number(clamp(o.cy + dy, 0, 1).toFixed(3));
      } else {
        const bw = o.x1 - o.x0;
        const bh = o.y1 - o.y0;
        const nx0 = clamp(o.x0 + dx, 0, 1 - bw);
        const ny0 = clamp(o.y0 + dy, 0, 1 - bh);
        s.x0 = Number(nx0.toFixed(3));
        s.x1 = Number((nx0 + bw).toFixed(3));
        s.y0 = Number(ny0.toFixed(3));
        s.y1 = Number((ny0 + bh).toFixed(3));
      }
    } else if (it.mode === "box_l") {
      s.x0 = Number(clamp(nx, 0, s.x1 - 0.02).toFixed(3));
    } else if (it.mode === "box_r") {
      s.x1 = Number(clamp(nx, s.x0 + 0.02, 1).toFixed(3));
    } else if (it.mode === "box_t") {
      s.y0 = Number(clamp(ny, 0, s.y1 - 0.02).toFixed(3));
    } else if (it.mode === "box_b") {
      s.y1 = Number(clamp(ny, s.y0 + 0.02, 1).toFixed(3));
    } else if (it.mode === "box_lt") {
      s.x0 = Number(clamp(nx, 0, s.x1 - 0.02).toFixed(3));
      s.y0 = Number(clamp(ny, 0, s.y1 - 0.02).toFixed(3));
    } else if (it.mode === "box_rb") {
      s.x1 = Number(clamp(nx, s.x0 + 0.02, 1).toFixed(3));
      s.y1 = Number(clamp(ny, s.y0 + 0.02, 1).toFixed(3));
    } else if (it.mode === "z_top") {
      const nz1 = clamp(1 - ny, (s.z0 ?? 0) + 0.03, 1);
      s.z1 = Number(nz1.toFixed(3));
    } else if (it.mode === "z_bot") {
      const nz0 = clamp(1 - ny, 0, (s.z1 ?? 1) - 0.03);
      s.z0 = Number(nz0.toFixed(3));
    } else if (it.mode === "z_move") {
      const dz = -dy;
      const span = (o.z1 ?? 1) - (o.z0 ?? 0);
      const nz0 = clamp((o.z0 ?? 0) + dz, 0, 1 - span);
      s.z0 = Number(nz0.toFixed(3));
      s.z1 = Number((nz0 + span).toFixed(3));
    }

    this.renderAll();
    if (this.callbacks.onPartsChanged) this.callbacks.onPartsChanged(false);
  }

  // ==================== RENDERING ====================

  _updateDimsReadout(v) {
    if (!v.dimsEl || !v.baseImg) return;
    if (v.isFit) {
      v.dimsEl.textContent = `${v.w}×${v.h}`;
      v.dimsEl.classList.remove("is-zoomed");
      v.dimsEl.removeAttribute("title");
    } else {
      v.dimsEl.textContent = `${v.w}×${v.h} · ${formatZoomLabel(v.zoom)}`;
      v.dimsEl.classList.add("is-zoomed");
      v.dimsEl.title = "Fit";
    }
  }

  setCrossViewZ(info) {
    const maxZ = Math.max(1, Number(info?.maxZ) || 1);
    const z = Math.max(1, Math.min(maxZ, Number(info?.z) || 1));
    this.crossViewZ = {
      active: Boolean(info?.active),
      z,
      maxZ,
      dragging: Boolean(info?.dragging),
      topOverlay: info?.topOverlay || null
    };
    this.renderAll();
  }

  renderAll() {
    for (const name of VIEW_NAMES) {
      this.renderView(name);
    }
    this._notifyZoomChanged();
  }

  renderView(viewName) {
    const v = this.views[viewName];
    if (!v || !v.canvas || !v.host) return;

    const hostRect = v.host.getBoundingClientRect();
    const hostW = Math.floor(hostRect.width);
    const hostH = Math.floor(hostRect.height);
    if (hostW < 8 || hostH < 8) {
      // Hidden view (e.g. inactive mobile tab/focus) — keep existing zoom state intact
      this._updateDimsReadout(v);
      return;
    }

    v.hostW = hostW;
    v.hostH = hostH;
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    v.dpr = dpr;

    v.fitZoom = this._computeFitZoom(v);
    if (v.isFit) {
      v.zoom = v.fitZoom;
      v.centerX = v.w / 2;
      v.centerY = v.h / 2;
    } else {
      this._clampViewCenter(v);
    }
    v.displayScale = v.zoom;
    this._updateDimsReadout(v);

    const backingW = Math.max(1, Math.round(hostW * dpr));
    const backingH = Math.max(1, Math.round(hostH * dpr));
    if (v.canvas.width !== backingW || v.canvas.height !== backingH) {
      v.canvas.width = backingW;
      v.canvas.height = backingH;
    }

    const ctx = v.ctx;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, hostW, hostH);
    ctx.imageSmoothingEnabled = false;

    const { drawX, drawY, drawW, drawH, zoom } = this._getViewDrawRect(v);
    const rx = Math.round(drawX);
    const ry = Math.round(drawY);
    const rw = Math.max(1, Math.round(drawW));
    const rh = Math.max(1, Math.round(drawH));

    // 1. Checkerboard strictly behind image bounds
    ctx.save();
    if (v.checkerPattern) {
      ctx.fillStyle = v.checkerPattern;
    } else {
      ctx.fillStyle = "#17171a";
    }
    ctx.fillRect(rx, ry, rw, rh);
    ctx.restore();

    // 2. Canonical extracted view (crisp nearest-neighbor)
    if (v.baseImg) {
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(v.baseImg, rx, ry, rw, rh);
    }

    // 3. Active mask overlays (strictly crisp nearest-neighbor from 1.0x canvases)
    if (this.toolMode === "cavity") {
      if (v.suggestedImg) {
        ctx.save();
        ctx.imageSmoothingEnabled = false;
        ctx.globalAlpha = 0.85;
        ctx.drawImage(v.suggestedImg, rx, ry, rw, rh);
        ctx.restore();
      }
      if (v.masks.cavity.dirty) {
        ctx.imageSmoothingEnabled = false;
        ctx.drawImage(v.masks.cavity.canvas, rx, ry, rw, rh);
      }
    } else if (this.toolMode === "emissive_team") {
      ctx.imageSmoothingEnabled = false;
      if (v.masks.emissive.dirty) {
        ctx.drawImage(v.masks.emissive.canvas, rx, ry, rw, rh);
      }
      if (v.masks.team.dirty) {
        ctx.drawImage(v.masks.team.canvas, rx, ry, rw, rh);
      }
    } else if (this.toolMode === "preflight") {
      // Subtle center crosshairs to aid (dx, dy) pixel alignment
      ctx.save();
      ctx.strokeStyle = "rgba(229, 155, 50, 0.35)";
      ctx.lineWidth = 1;
      ctx.setLineDash([3, 3]);
      ctx.beginPath();
      ctx.moveTo(rx + rw / 2, ry);
      ctx.lineTo(rx + rw / 2, ry + rh);
      ctx.moveTo(rx, ry + rh / 2);
      ctx.lineTo(rx + rw, ry + rh / 2);
      ctx.stroke();
      ctx.restore();
    }

    // 3.5. Tomographic TOP baked cross-section overlay when Z-line is active
    if (
      viewName === "top" &&
      this.crossViewZ?.active &&
      this.crossViewZ.topOverlay?.canvas &&
      this.crossViewZ.topOverlay.hasPixels
    ) {
      ctx.save();
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(this.crossViewZ.topOverlay.canvas, rx, ry, rw, rh);
      ctx.restore();
    }

    // 4. Subtle pixel grid at high zoom (>= 6x) for pixel-by-pixel accuracy
    if (zoom >= PIXEL_GRID_MIN_ZOOM) {
      const startX = Math.max(1, Math.floor((0 - rx) / zoom));
      const endX = Math.min(v.w - 1, Math.ceil((hostW - rx) / zoom));
      const startY = Math.max(1, Math.floor((0 - ry) / zoom));
      const endY = Math.min(v.h - 1, Math.ceil((hostH - ry) / zoom));
      const gridAlpha = clamp((zoom - PIXEL_GRID_MIN_ZOOM) * 0.025 + 0.07, 0.07, 0.16);
      ctx.save();
      ctx.strokeStyle = `rgba(255, 255, 255, ${gridAlpha.toFixed(3)})`;
      ctx.lineWidth = 1;
      ctx.beginPath();
      const yTop = Math.max(0, ry);
      const yBot = Math.min(hostH, ry + rh);
      for (let gx = startX; gx <= endX; gx++) {
        const px = Math.round(rx + gx * zoom) + 0.5;
        ctx.moveTo(px, yTop);
        ctx.lineTo(px, yBot);
      }
      const xLeft = Math.max(0, rx);
      const xRight = Math.min(hostW, rx + rw);
      for (let gy = startY; gy <= endY; gy++) {
        const py = Math.round(ry + gy * zoom) + 0.5;
        ctx.moveTo(xLeft, py);
        ctx.lineTo(xRight, py);
      }
      ctx.stroke();
      ctx.restore();
    }

    // 5. Image border
    ctx.save();
    ctx.strokeStyle = "rgba(255, 255, 255, 0.14)";
    ctx.lineWidth = 1;
    ctx.strokeRect(rx + 0.5, ry + 0.5, Math.max(0, rw - 1), Math.max(0, rh - 1));
    ctx.restore();

    const isCavPaint = this.toolMode === "cavity";
    const isEtPaint = this.toolMode === "emissive_team" && !this.etTool.startsWith("eyedrop");
    const mirrorActive = this._isMirrorActiveForView(viewName);

    // 5.5. Center Symmetry Axis guide when Mirror L/R is active for this view
    if ((isCavPaint || isEtPaint) && mirrorActive) {
      const axisX = rx + (v.w * 0.5) * zoom;
      ctx.save();
      ctx.strokeStyle = "rgba(56, 178, 172, 0.55)";
      ctx.lineWidth = 1;
      ctx.setLineDash([4, 3]);
      ctx.beginPath();
      ctx.moveTo(axisX, ry);
      ctx.lineTo(axisX, ry + rh);
      ctx.stroke();
      ctx.restore();
    }

    // 6. Draw 3D Parts overlays
    if (this.partsRef.length > 0 && (this.toolMode === "parts" || this.toolMode === "preflight")) {
      const alphaMul = this.toolMode === "parts" ? 1.0 : 0.35;
      this._drawPartsOverlay(ctx, viewName, rx, ry, rw, rh, alphaMul);
    }

    // 6.5. Live Rect / Polygon Preview Overlay (display canvas only)
    this._drawShapeOverlay(ctx, viewName, rx, ry, zoom);

    // 6.8. Tomographic Cross-View Z-Line on SIDE / FRONT / BACK
    if (
      this.crossViewZ?.active &&
      (viewName === "side" || viewName === "front" || viewName === "back")
    ) {
      this._drawCrossViewZLine(ctx, v, rx, ry, rw, rh, zoom);
    }

    // 7. Live Brush / Shape Cursor Preview (hidden in pan mode)
    if (!this.panMode && !this._spacePan && this._hover && this._hover.viewName === viewName && this._hover.inBounds) {
      if (isCavPaint || isEtPaint) {
        const reticles = [{ px: this._hover.px, py: this._hover.py, isMirror: false }];
        if (mirrorActive) {
          const mx = this._mirrorXCoord(v, this._hover.px);
          if (mx !== this._hover.px) {
            reticles.push({ px: mx, py: this._hover.py, isMirror: true });
          }
        }
        if (this.maskShapeTool !== "brush") {
          const arm = 7;
          for (const ret of reticles) {
            const cx = Math.round(rx + (ret.px + 0.5) * zoom) + 0.5;
            const cy = Math.round(ry + (ret.py + 0.5) * zoom) + 0.5;
            ctx.save();
            if (ret.isMirror) ctx.globalAlpha = 0.55;
            ctx.strokeStyle = "rgba(0, 0, 0, 0.75)";
            ctx.lineWidth = 2.6;
            ctx.beginPath();
            ctx.moveTo(cx - arm, cy);
            ctx.lineTo(cx + arm, cy);
            ctx.moveTo(cx, cy - arm);
            ctx.lineTo(cx, cy + arm);
            ctx.stroke();
            ctx.strokeStyle = ret.isMirror ? "rgba(56, 178, 172, 0.95)" : "rgba(255, 255, 255, 0.95)";
            ctx.lineWidth = 1.2;
            ctx.beginPath();
            ctx.moveTo(cx - arm, cy);
            ctx.lineTo(cx + arm, cy);
            ctx.moveTo(cx, cy - arm);
            ctx.lineTo(cx, cy + arm);
            ctx.stroke();
            ctx.restore();
          }
        } else {
          const bSize = isCavPaint ? this.cavBrushSize : this.etBrushSize;
          for (const ret of reticles) {
            ctx.save();
            if (ret.isMirror) ctx.globalAlpha = 0.6;
            ctx.strokeStyle = ret.isMirror ? "rgba(56, 178, 172, 0.95)" : "rgba(255, 255, 255, 0.9)";
            ctx.lineWidth = 1.2;
            if (bSize <= 1) {
              const pxX = rx + ret.px * zoom;
              const pxY = ry + ret.py * zoom;
              ctx.strokeRect(pxX + 0.5, pxY + 0.5, Math.max(2, zoom - 1), Math.max(2, zoom - 1));
            } else {
              const bRadius = Math.max(2, (bSize - 0.5) * zoom);
              const cx = rx + (ret.px + 0.5) * zoom;
              const cy = ry + (ret.py + 0.5) * zoom;
              ctx.beginPath();
              ctx.arc(cx, cy, bRadius, 0, Math.PI * 2);
              ctx.stroke();
            }
            ctx.restore();
          }
        }
      }
    }
  }

  _drawCrossViewZLine(ctx, v, rx, ry, rw, rh, zoom) {
    const maxZ = Math.max(1, Number(this.crossViewZ?.maxZ) || 1);
    const zVal = Math.max(1, Math.min(maxZ, Number(this.crossViewZ?.z) || 1));
    const yImg = (1 - (zVal - 0.5) / maxZ) * v.h;
    const lineY = Math.round(ry + yImg * zoom) + 0.5;
    const xLeft = rx;
    const xRight = rx + rw;

    ctx.save();
    ctx.strokeStyle = "#f0ab48";
    ctx.lineWidth = 1.5;
    ctx.setLineDash([5, 4]);
    ctx.beginPath();
    ctx.moveTo(xLeft, lineY);
    ctx.lineTo(xRight, lineY);
    ctx.stroke();

    const label = `Z ${zVal}`;
    ctx.setLineDash([]);
    ctx.direction = "ltr";
    ctx.textAlign = "left";
    ctx.font = "600 10px ui-monospace, SFMono-Regular, Menlo, monospace";
    const textW = Math.ceil(ctx.measureText(label).width);
    const pillW = textW + 8;
    const pillH = 14;
    const pillX = xLeft + 4;
    const pillY = Math.round(Math.max(ry + 2, Math.min(ry + rh - pillH - 2, lineY - pillH * 0.5)));
    ctx.fillStyle = "rgba(16, 16, 18, 0.88)";
    ctx.strokeStyle = "#f0ab48";
    ctx.lineWidth = 1;
    ctx.beginPath();
    if (typeof ctx.roundRect === "function") {
      ctx.roundRect(pillX + 0.5, pillY + 0.5, pillW, pillH, 3);
    } else {
      ctx.rect(pillX + 0.5, pillY + 0.5, pillW, pillH);
    }
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = "#f0ab48";
    ctx.textBaseline = "middle";
    ctx.fillText(label, pillX + 4.5, pillY + pillH * 0.5 + 0.5);
    ctx.restore();
  }

  _drawShapeOverlay(ctx, viewName, rx, ry, zoom) {
    const v = this.views[viewName];
    const mirrorActive = this._isMirrorActiveForView(viewName);

    if (this._rect && this._rect.viewName === viewName) {
      const r = this._rect;
      const [cr, cg, cb] = getShapeDisplayRgb(r.brushKey);
      const colStr = `rgb(${cr}, ${cg}, ${cb})`;
      const minX = Math.min(r.x0, r.x1);
      const maxX = Math.max(r.x0, r.x1);
      const minY = Math.min(r.y0, r.y1);
      const maxY = Math.max(r.y0, r.y1);

      const drawRectPreview = (bx0, bx1, isMirror) => {
        const sx = rx + bx0 * zoom;
        const sy = ry + minY * zoom;
        const sw = (bx1 - bx0 + 1) * zoom;
        const sh = (maxY - minY + 1) * zoom;
        ctx.save();
        if (isMirror) ctx.globalAlpha = 0.55;
        ctx.fillStyle = `rgba(${cr}, ${cg}, ${cb}, 0.18)`;
        ctx.fillRect(sx, sy, sw, sh);
        ctx.strokeStyle = "rgba(255, 255, 255, 0.85)";
        ctx.lineWidth = isMirror ? 2.0 : 2.6;
        ctx.strokeRect(sx, sy, sw, sh);
        ctx.strokeStyle = colStr;
        ctx.lineWidth = isMirror ? 1.2 : 1.5;
        ctx.strokeRect(sx, sy, sw, sh);
        ctx.restore();
      };

      drawRectPreview(minX, maxX, false);
      if (mirrorActive && v) {
        drawRectPreview(this._mirrorXCoord(v, maxX), this._mirrorXCoord(v, minX), true);
      }
    }

    if (this._poly && this._poly.viewName === viewName && this._poly.points.length > 0) {
      const pts = this._poly.points;
      const [cr, cg, cb] = getShapeDisplayRgb(this._poly.brushKey);
      const colStr = `rgb(${cr}, ${cg}, ${cb})`;

      let hoverPt = null;
      if (this._hover && this._hover.viewName === viewName && !this._isPanActive()) {
        hoverPt = { x: this._hover.px, y: this._hover.py };
        if (this._shiftHeld && v) {
          hoverPt = this._snapAnglePoint(pts[pts.length - 1], hoverPt, v);
        }
      }

      const drawPolyPreview = (polyPts, previewHover, isMirror) => {
        ctx.save();
        if (isMirror) ctx.globalAlpha = 0.55;
        ctx.lineJoin = "round";
        ctx.lineCap = "round";

        if (polyPts.length >= 2) {
          const tracePoly = () => {
            ctx.beginPath();
            ctx.moveTo(rx + (polyPts[0].x + 0.5) * zoom, ry + (polyPts[0].y + 0.5) * zoom);
            for (let i = 1; i < polyPts.length; i++) {
              ctx.lineTo(rx + (polyPts[i].x + 0.5) * zoom, ry + (polyPts[i].y + 0.5) * zoom);
            }
          };
          tracePoly();
          ctx.strokeStyle = "rgba(255, 255, 255, 0.88)";
          ctx.lineWidth = isMirror ? 2.4 : 3.2;
          ctx.stroke();
          tracePoly();
          ctx.strokeStyle = colStr;
          ctx.lineWidth = isMirror ? 1.4 : 1.8;
          ctx.stroke();
        }

        const last = polyPts[polyPts.length - 1];
        const v0x = rx + (polyPts[0].x + 0.5) * zoom;
        const v0y = ry + (polyPts[0].y + 0.5) * zoom;
        const lastX = rx + (last.x + 0.5) * zoom;
        const lastY = ry + (last.y + 0.5) * zoom;

        if (polyPts.length >= 2) {
          ctx.save();
          ctx.setLineDash([4, 4]);
          ctx.beginPath();
          ctx.moveTo(lastX, lastY);
          ctx.lineTo(v0x, v0y);
          ctx.strokeStyle = "rgba(255, 255, 255, 0.65)";
          ctx.lineWidth = 2.2;
          ctx.stroke();
          ctx.strokeStyle = colStr;
          ctx.lineWidth = 1.2;
          ctx.stroke();
          ctx.restore();
        }

        if (previewHover) {
          const hx = rx + (previewHover.x + 0.5) * zoom;
          const hy = ry + (previewHover.y + 0.5) * zoom;
          ctx.save();
          ctx.setLineDash([5, 3]);
          ctx.beginPath();
          ctx.moveTo(lastX, lastY);
          ctx.lineTo(hx, hy);
          ctx.strokeStyle = "rgba(255, 255, 255, 0.78)";
          ctx.lineWidth = 2.4;
          ctx.stroke();
          ctx.strokeStyle = colStr;
          ctx.lineWidth = 1.4;
          ctx.stroke();
          ctx.restore();
        }

        for (let i = 0; i < polyPts.length; i++) {
          const vx = rx + (polyPts[i].x + 0.5) * zoom;
          const vy = ry + (polyPts[i].y + 0.5) * zoom;
          const half = i === 0 ? 3.5 : 2.5;
          ctx.fillStyle = "#ffffff";
          ctx.strokeStyle = colStr;
          ctx.lineWidth = 1.4;
          ctx.fillRect(vx - half, vy - half, half * 2, half * 2);
          ctx.strokeRect(vx - half, vy - half, half * 2, half * 2);
        }

        if (!isMirror && polyPts.length >= 3 && this._hover && this._hover.viewName === viewName && !this._isPanActive()) {
          const snapRadius = this._hover.pointerType === "touch" ? 18 : 12;
          const dist = Math.hypot((this._hover.sx ?? 0) - v0x, (this._hover.sy ?? 0) - v0y);
          if (dist <= snapRadius) {
            ctx.beginPath();
            ctx.arc(v0x, v0y, 9, 0, Math.PI * 2);
            ctx.strokeStyle = "rgba(255, 255, 255, 0.95)";
            ctx.lineWidth = 2.4;
            ctx.stroke();
            ctx.beginPath();
            ctx.arc(v0x, v0y, 6, 0, Math.PI * 2);
            ctx.strokeStyle = colStr;
            ctx.lineWidth = 2.0;
            ctx.stroke();
          }
        }

        ctx.restore();
      };

      drawPolyPreview(pts, hoverPt, false);
      if (mirrorActive && v) {
        const mPts = pts.map((p) => ({ x: this._mirrorXCoord(v, p.x), y: p.y }));
        const mHover = hoverPt ? { x: this._mirrorXCoord(v, hoverPt.x), y: hoverPt.y } : null;
        drawPolyPreview(mPts, mHover, true);
      }
    }
  }

  _drawPartsOverlay(ctx, viewName, ox, oy, dispW, dispH, alphaMul) {
    ctx.save();
    ctx.globalAlpha = alphaMul;

    this.partsRef.forEach((part, pIdx) => {
      if (!part.visible) return;
      const isSel = part.id === this.selectedPartId;
      const col = PART_PALETTE[pIdx % PART_PALETTE.length];

      for (const shape of part.shapes || []) {
        ctx.save();
        ctx.strokeStyle = col;
        ctx.fillStyle = col;
        ctx.lineWidth = isSel ? 2 : 1.2;
        if (!isSel) ctx.setLineDash([4, 3]);

        if (viewName === "top" && shape.type === "cylinder") {
          const cx = ox + (shape.cx ?? 0.5) * dispW;
          const cy = oy + (shape.cy ?? 0.5) * dispH;
          const rx = (shape.radius ?? 0.2) * dispW;
          const ry = (shape.radius ?? 0.2) * dispH;

          ctx.save();
          ctx.globalAlpha = (isSel ? 0.20 : 0.10) * alphaMul;
          ctx.beginPath();
          ctx.ellipse(cx, cy, rx, ry, 0, 0, Math.PI * 2);
          ctx.fill();
          ctx.restore();

          ctx.beginPath();
          ctx.ellipse(cx, cy, rx, ry, 0, 0, Math.PI * 2);
          ctx.stroke();

          if (isSel && this.toolMode === "parts") {
            ctx.fillStyle = "#ffffff";
            ctx.fillRect(cx + rx - 3, cy - 3, 6, 6);
            ctx.strokeRect(cx + rx - 3, cy - 3, 6, 6);
          }
        } else {
          const r = this._getShapeRectOnView(viewName, shape);
          const x = ox + r.u0 * dispW;
          const y = oy + r.v0 * dispH;
          const w = (r.u1 - r.u0) * dispW;
          const h = (r.v1 - r.v0) * dispH;

          ctx.save();
          ctx.globalAlpha = (isSel ? 0.18 : 0.09) * alphaMul;
          ctx.fillRect(x, y, w, h);
          ctx.restore();

          ctx.strokeRect(x, y, w, h);

          if (isSel && this.toolMode === "parts") {
            ctx.fillStyle = "#ffffff";
            if (viewName === "top") {
              ctx.fillRect(x - 3, y - 3, 6, 6);
              ctx.fillRect(x + w - 3, y + h - 3, 6, 6);
            } else {
              // Z-top and Z-bottom drag bars
              ctx.fillRect(x + w / 2 - 6, y - 2.5, 12, 5);
              ctx.fillRect(x + w / 2 - 6, y + h - 2.5, 12, 5);
            }
          }
        }
        ctx.restore();
      }

      // Draw draggable Pivot + Crosshair on TOP view
      if (viewName === "top") {
        const px = ox + (part.pivot?.[0] ?? 0.5) * dispW;
        const py = oy + (part.pivot?.[1] ?? 0.5) * dispH;
        const arm = isSel ? 9 : 6;

        ctx.save();
        ctx.strokeStyle = isSel ? "#e59b32" : col;
        ctx.lineWidth = isSel ? 2 : 1.3;
        ctx.beginPath();
        ctx.moveTo(px - arm, py);
        ctx.lineTo(px + arm, py);
        ctx.moveTo(px, py - arm);
        ctx.lineTo(px, py + arm);
        ctx.stroke();

        ctx.beginPath();
        ctx.arc(px, py, isSel ? 4 : 2.5, 0, Math.PI * 2);
        ctx.fillStyle = "#111113";
        ctx.fill();
        ctx.stroke();
        ctx.restore();
      }
    });

    ctx.restore();
  }
}
