/**
 * VoxelStack Studio Pro v3.1 — Standalone Z-Slice Touch-Up Studio (`slice_editor.js`)
 *
 * Isolated from editor4view.js (Voxel Slice Space vs 4-View Projection Space).
 * Server-truth raw voxel slices (alpha > 0 === vol.occ[z] bit-exact) via bounded LRU
 * `POST /api/raw-slice-bundle`, idempotent canonical 1.0x Row-RLE final-state patches,
 * unlit-only eyedropper (zero double-shading), Onion Skin, Hollow/1px-wall tint,
 * TOP 20% reference ghost, Flipbook Q/E navigation, Hold-to-Peek, and live 3D preview.
 */

const MIN_ZOOM = 0.5;
const MAX_ZOOM = 16;
const GRID_MIN_ZOOM = 5;

function clamp(val, lo, hi, fallback = lo) {
  const n = Number(val);
  if (!Number.isFinite(n)) return fallback;
  return Math.max(lo, Math.min(hi, n));
}

function rgbToHex(r, g, b) {
  const to2 = (v) => clamp(Math.round(v), 0, 255, 0).toString(16).padStart(2, "0");
  return `#${to2(r)}${to2(g)}${to2(b)}`;
}

function hexToRgb(hex) {
  if (typeof hex !== "string") return null;
  const m = hex.trim().match(/^#?([0-9a-fA-F]{6})$/);
  if (!m) return null;
  const s = m[1];
  return [parseInt(s.slice(0, 2), 16), parseInt(s.slice(2, 4), 16), parseInt(s.slice(4, 6), 16)];
}

function deepClone(obj) {
  if (obj === null || typeof obj !== "object") return obj;
  try {
    return structuredClone(obj);
  } catch (_) {
    return JSON.parse(JSON.stringify(obj));
  }
}

function loadImage(src) {
  return new Promise((resolve) => {
    if (!src) {
      resolve(null);
      return;
    }
    const img = new Image();
    img.onload = () => resolve(img);
    img.onerror = () => resolve(null);
    img.src = src;
  });
}

function imageToCanvas(img, tintRgb = null, tintAlpha = 1.0) {
  if (!img) return null;
  const w = img.naturalWidth || img.width || 0;
  const h = img.naturalHeight || img.height || 0;
  if (w <= 0 || h <= 0) return null;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const ctx = c.getContext("2d");
  ctx.imageSmoothingEnabled = false;
  ctx.drawImage(img, 0, 0, w, h);
  if (tintRgb) {
    ctx.globalCompositeOperation = "source-in";
    ctx.fillStyle = `rgba(${tintRgb[0]}, ${tintRgb[1]}, ${tintRgb[2]}, ${tintAlpha})`;
    ctx.fillRect(0, 0, w, h);
    ctx.globalCompositeOperation = "source-over";
  }
  return c;
}

function imageToImageData(img) {
  if (!img) return null;
  const w = img.naturalWidth || img.width || 0;
  const h = img.naturalHeight || img.height || 0;
  if (w <= 0 || h <= 0) return null;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const ctx = c.getContext("2d");
  ctx.imageSmoothingEnabled = false;
  ctx.drawImage(img, 0, 0, w, h);
  return ctx.getImageData(0, 0, w, h);
}

/**
 * Canonical Row-RLE normalization matching engine/slice_patch.py 1:1.
 * Run format: [x_start, count, op ("E"|"A"|"C"), hex_or_null, target_part_id_or_null]
 */
function normalizeRowRuns(rawRuns, refW) {
  if (!Array.isArray(rawRuns) || refW <= 0) return [];
  const cells = new Map();
  for (const run of rawRuns) {
    if (!Array.isArray(run) || run.length < 3) continue;
    const xStart = Math.trunc(Number(run[0]));
    const count = Math.trunc(Number(run[1]));
    if (!Number.isFinite(xStart) || !Number.isFinite(count) || count <= 0) continue;
    let op = String(run[2] || "").trim().toUpperCase();
    if (op !== "E" && op !== "A" && op !== "C") continue;
    let hexVal = null;
    if (op === "C") {
      const rgb = hexToRgb(run[3]);
      if (!rgb) op = "A";
      else hexVal = rgbToHex(rgb[0], rgb[1], rgb[2]);
    }
    const partVal = (op === "A" || op === "C") && run[4] ? String(run[4]).trim() || null : null;
    const x0 = Math.max(0, xStart);
    const x1 = Math.min(refW, xStart + count);
    if (x1 <= x0) continue;
    const key = `${op}|${hexVal || ""}|${partVal || ""}`;
    for (let x = x0; x < x1; x++) {
      cells.set(x, { op, hex: hexVal, part: partVal, key });
    }
  }
  if (cells.size === 0) return [];
  const xs = Array.from(cells.keys()).sort((a, b) => a - b);
  const out = [];
  let cx0 = xs[0];
  let cCnt = 1;
  let cSt = cells.get(cx0);
  for (let i = 1; i < xs.length; i++) {
    const x = xs[i];
    const st = cells.get(x);
    if (x === cx0 + cCnt && st.key === cSt.key) {
      cCnt++;
    } else {
      out.push([cx0, cCnt, cSt.op, cSt.hex, cSt.part]);
      cx0 = x;
      cCnt = 1;
      cSt = st;
    }
  }
  out.push([cx0, cCnt, cSt.op, cSt.hex, cSt.part]);
  return out;
}

function normalizeClientSlicePatches(raw) {
  if (!raw || typeof raw !== "object") return null;
  if (!Array.isArray(raw.ref_grid) || raw.ref_grid.length < 3) return null;
  const refW = Math.max(1, Math.trunc(Number(raw.ref_grid[0]) || 0));
  const refD = Math.max(1, Math.trunc(Number(raw.ref_grid[1]) || 0));
  const refZ = Math.max(1, Math.trunc(Number(raw.ref_grid[2]) || 0));
  if (!Array.isArray(raw.slices) || raw.slices.length === 0) return null;

  const map = new Map();
  for (const sl of raw.slices) {
    if (!sl || typeof sl !== "object" || !sl.rows || typeof sl.rows !== "object") continue;
    let refZIdx = sl.ref_z_idx != null ? Math.trunc(Number(sl.ref_z_idx)) : null;
    let z0 = sl.z0_norm != null ? clamp(sl.z0_norm, 0, 1, 0) : null;
    let z1 = sl.z1_norm != null ? clamp(sl.z1_norm, 0, 1, 1) : null;
    if (z0 === null || z1 === null) {
      if (refZIdx === null) continue;
      refZIdx = clamp(refZIdx, 0, refZ - 1, 0);
      z0 = refZIdx / refZ;
      z1 = (refZIdx + 1) / refZ;
    }
    if (z1 < z0) z1 = z0;
    if (refZIdx === null) {
      refZIdx = clamp(Math.floor(0.5 * (z0 + z1) * refZ), 0, refZ - 1, 0);
    }
    const layerId = sl.layer_id ? String(sl.layer_id).trim() || null : null;
    const z0r = Number(z0.toFixed(8));
    const z1r = Number(z1.toFixed(8));
    const key = `${z0r}|${z1r}|${layerId || ""}`;
    if (!map.has(key)) {
      map.set(key, { z0_norm: z0r, z1_norm: z1r, ref_z_idx: refZIdx, layer_id: layerId, rowsRaw: new Map() });
    }
    const entry = map.get(key);
    entry.ref_z_idx = refZIdx;
    for (const [yStr, runs] of Object.entries(sl.rows)) {
      const y = Math.trunc(Number(yStr));
      if (!Number.isFinite(y) || y < 0 || y >= refD || !Array.isArray(runs)) continue;
      if (!entry.rowsRaw.has(y)) entry.rowsRaw.set(y, []);
      entry.rowsRaw.get(y).push(...runs);
    }
  }

  const slices = [];
  for (const entry of Array.from(map.values()).sort((a, b) => a.z0_norm - b.z0_norm || a.z1_norm - b.z1_norm)) {
    const rows = {};
    for (const y of Array.from(entry.rowsRaw.keys()).sort((a, b) => a - b)) {
      const normRuns = normalizeRowRuns(entry.rowsRaw.get(y), refW);
      if (normRuns.length > 0) rows[String(y)] = normRuns;
    }
    if (Object.keys(rows).length > 0) {
      slices.push({
        z0_norm: entry.z0_norm,
        z1_norm: entry.z1_norm,
        ref_z_idx: entry.ref_z_idx,
        layer_id: entry.layer_id,
        rows
      });
    }
  }

  if (slices.length === 0) return null;
  return {
    version: 2,
    ref_grid: [refW, refD, refZ],
    preflight_sig: raw.preflight_sig ? deepClone(raw.preflight_sig) : null,
    slices
  };
}

function getSliceEntryForZ(patches, zIdx, refZ) {
  if (!patches || !Array.isArray(patches.slices)) return null;
  const z0Target = Number((zIdx / refZ).toFixed(8));
  const z1Target = Number(((zIdx + 1) / refZ).toFixed(8));
  for (const sl of patches.slices) {
    if (sl.layer_id) continue;
    if (sl.ref_z_idx === zIdx && Math.abs(sl.z0_norm - z0Target) < 1e-5 && Math.abs(sl.z1_norm - z1Target) < 1e-5) {
      return sl;
    }
  }
  return null;
}

function resolveTargetZIndicesClient(z0Norm, z1Norm, targetZ) {
  const tz = Math.max(1, Math.trunc(targetZ));
  const z0 = clamp(z0Norm, 0, 1, 0);
  const z1 = clamp(z1Norm, z0, 1, z0);
  const eps = 1e-9;
  const hits = [];
  for (let k = 0; k < tz; k++) {
    const center = (k + 0.5) / tz;
    if (center >= z0 - eps && center < z1 - eps) hits.push(k);
  }
  if (hits.length === 0) {
    hits.push(clamp(Math.floor(0.5 * (z0 + z1) * tz), 0, tz - 1, 0));
  }
  return hits;
}

export function createSliceEditorController({
  getState,
  getViewport,
  fetchRawSliceBundle,
  resolveSlicePatchOnServer,
  commitSlicePatches,
  getTopReferenceImage,
  getI18n,
  onUndo,
  onRedo,
  showToast
} = {}) {
  const modal = document.getElementById("slice-editor-modal");
  const closeBtn = document.getElementById("btn-slice-ed-close");
  const prevBtn = document.getElementById("btn-slice-ed-prev");
  const nextBtn = document.getElementById("btn-slice-ed-next");
  const zLabel = document.getElementById("slice-ed-z-label");
  const patchedDot = document.getElementById("slice-ed-patched-dot");
  const peekBtn = document.getElementById("btn-slice-ed-peek");

  const noticeBar = document.getElementById("slice-ed-notice-bar");
  const noticeText = document.getElementById("slice-ed-notice-text");
  const mismatchBar = document.getElementById("slice-ed-mismatch-bar");
  const mismatchText = document.getElementById("slice-ed-mismatch-text");
  const mismatchShiftBtn = document.getElementById("btn-slice-ed-shift");
  const mismatchRescaleBtn = document.getElementById("btn-slice-ed-rescale");
  const mismatchClearBtn = document.getElementById("btn-slice-ed-mismatch-clear");
  const thinWallWarn = document.getElementById("slice-ed-thin-warn");

  const toolGroup = document.getElementById("slice-ed-tool-group");
  const colorSwatch = document.getElementById("slice-ed-color-swatch");
  const colorHexLabel = document.getElementById("slice-ed-color-hex");
  const mirrorBtn = document.getElementById("btn-slice-ed-mirror");
  const brushSizeInput = document.getElementById("slice-ed-brush-size");
  const brushSizeVal = document.getElementById("slice-ed-brush-val");
  const panBtn = document.getElementById("btn-slice-ed-pan");
  const zoomOutBtn = document.getElementById("btn-slice-ed-zoom-out");
  const zoomValBtn = document.getElementById("btn-slice-ed-zoom-val");
  const zoomInBtn = document.getElementById("btn-slice-ed-zoom-in");
  const zoomFitBtn = document.getElementById("btn-slice-ed-zoom-fit");

  const onionChk = document.getElementById("slice-ed-onion");
  const topGhostWrap = document.getElementById("slice-ed-top-ghost-wrap");
  const topGhostChk = document.getElementById("slice-ed-top-ghost");
  const unlitToggleBtn = document.getElementById("btn-slice-ed-unlit");

  const stageEl = document.getElementById("slice-ed-stage");
  const canvasEl = document.getElementById("slice-ed-canvas");
  const loadingEl = document.getElementById("slice-ed-loading");
  const mini3dWrap = document.getElementById("slice-ed-3d-wrap");
  const mini3dCanvas = document.getElementById("slice-ed-3d-preview");
  const coordsEl = document.getElementById("slice-ed-coords");

  const undoBtn = document.getElementById("btn-slice-ed-undo");
  const redoBtn = document.getElementById("btn-slice-ed-redo");
  const clearSliceBtn = document.getElementById("btn-slice-ed-clear-slice");
  const clearAllBtn = document.getElementById("btn-slice-ed-clear-all");

  let active = false;
  let fetchSeq = 0;
  let currentZ = 0;
  let zCount = 1;
  let baseZStart = 0;
  let workW = 1;
  let workD = 1;
  let origW = 1;
  let origD = 1;
  let origH = 1;
  let scaleUsed = 1.0;
  let sourceMode = "four_view";
  let currentPreflightSig = null;
  let currentPatchStatus = { state: "none", delta_xy: [0, 0] };

  let tool = "auto"; // "auto" | "color" | "erase" | "eyedrop"
  let activeColorHex = "#7be9ff";
  let brushSize = 1;
  let mirrorX = false;
  let panMode = false;
  let spaceHeld = false;
  let showOnion = true;
  let showTopGhost = false;
  let viewUnlit = false;

  // Camera view state (preserved across Q/E slice navigation!)
  let camZoom = 4;
  let camX = 0;
  let camY = 0;
  let isFit = true;

  // Decoded server-truth slice bitmaps
  let prevCanvas = null;
  let nextCanvas = null;
  let currLitCanvas = null;
  let currUnlitCanvas = null;
  let currUnlitData = null;
  let hollowCanvas = null;
  let thinWallData = null;
  let hasHollow = false;

  // Working canonical slice delta (pending uncommitted stroke edits on currentZ)
  let workingPatches = null;
  let activeStrokePending = false;
  let strokeHitThinWall = false;
  let lastPointerCoord = null;
  let lastStrokePt = null;
  let thinWarnTimer = null;

  // Pointer & pinch tracking
  const activePointers = new Map();
  let pointerMode = null; // "draw" | "pan" | "pinch"
  let drawPointerId = null;
  let panStart = { x: 0, y: 0, cx: 0, cy: 0 };
  let pinchStart = null;
  let strokeRollbackSnapshot = null;

  // Reusable checkerboard pattern
  let checkerPattern = null;

  function tr(key, vars) {
    const i18n = typeof getI18n === "function" ? getI18n() : getI18n;
    const fn = typeof i18n === "function" ? i18n : i18n?.t;
    return typeof fn === "function" ? fn(key, vars) : key;
  }

  function isOpen() {
    return active && Boolean(modal?.classList.contains("open"));
  }

  function showNotice(msg, tone = "warn") {
    if (!noticeBar || !noticeText) return;
    if (!msg) {
      noticeBar.hidden = true;
      noticeText.textContent = "";
      return;
    }
    noticeText.textContent = msg;
    noticeBar.dataset.tone = tone;
    noticeBar.hidden = false;
  }

  function triggerThinWallWarning() {
    if (!thinWallWarn) return;
    thinWallWarn.hidden = false;
    if (thinWarnTimer) clearTimeout(thinWarnTimer);
    thinWarnTimer = setTimeout(() => {
      if (thinWallWarn) thinWallWarn.hidden = true;
    }, 3200);
  }

  function syncToolbarUI() {
    if (toolGroup) {
      toolGroup.querySelectorAll("[data-slice-tool]").forEach((btn) => {
        const isAct = btn.dataset.sliceTool === tool;
        btn.classList.toggle("active", isAct);
        btn.setAttribute("aria-pressed", isAct ? "true" : "false");
      });
    }
    if (colorSwatch) colorSwatch.style.background = activeColorHex;
    if (colorHexLabel) colorHexLabel.textContent = activeColorHex.toUpperCase();
    if (mirrorBtn) {
      mirrorBtn.classList.toggle("active", mirrorX);
      mirrorBtn.setAttribute("aria-pressed", mirrorX ? "true" : "false");
    }
    if (brushSizeInput) brushSizeInput.value = String(brushSize);
    if (brushSizeVal) brushSizeVal.textContent = `${brushSize}px`;
    if (panBtn) {
      const pOn = panMode || spaceHeld;
      panBtn.classList.toggle("active", pOn);
      panBtn.setAttribute("aria-pressed", pOn ? "true" : "false");
    }
    if (onionChk) onionChk.checked = showOnion;
    if (topGhostWrap) {
      const allowTop = sourceMode !== "sculta_3d_glb" && sourceMode !== "vox";
      topGhostWrap.hidden = !allowTop;
    }
    if (topGhostChk) topGhostChk.checked = showTopGhost;
    if (unlitToggleBtn) {
      unlitToggleBtn.classList.toggle("active", viewUnlit);
      unlitToggleBtn.setAttribute("aria-pressed", viewUnlit ? "true" : "false");
    }
    if (zoomValBtn) {
      zoomValBtn.textContent = `${Number(camZoom.toFixed(1))}×`;
    }
    if (zLabel) {
      zLabel.textContent = `Z ${currentZ + 1} / ${zCount}`;
    }
    if (prevBtn) prevBtn.disabled = currentZ <= 0;
    if (nextBtn) nextBtn.disabled = currentZ >= zCount - 1;

    const st = getState?.();
    const patches = st?.project?.asset_overrides?.slice_patches || null;
    const hasAnyPatch = Boolean(patches && Array.isArray(patches.slices) && patches.slices.length > 0);
    const hasCurrPatch = Boolean(findMatchingPatchSlice(patches, currentZ, zCount));
    if (patchedDot) patchedDot.hidden = !hasCurrPatch;
    if (clearSliceBtn) clearSliceBtn.disabled = !hasCurrPatch;
    if (clearAllBtn) clearAllBtn.disabled = !hasAnyPatch;

    if (mismatchBar) {
      const pState = currentPatchStatus?.state || "none";
      const showMm = hasAnyPatch && (pState === "mismatch_offset" || pState === "mismatch_grid");
      mismatchBar.hidden = !showMm;
      if (showMm) {
        if (pState === "mismatch_offset") {
          const dxy = currentPatchStatus.delta_xy || [0, 0];
          if (mismatchText) mismatchText.textContent = tr("slice_mismatch_offset", { dx: dxy[0], dy: dxy[1] });
          if (mismatchShiftBtn) mismatchShiftBtn.hidden = false;
          if (mismatchRescaleBtn) mismatchRescaleBtn.hidden = true;
        } else {
          if (mismatchText) mismatchText.textContent = tr("slice_mismatch_grid");
          if (mismatchShiftBtn) mismatchShiftBtn.hidden = true;
          if (mismatchRescaleBtn) mismatchRescaleBtn.hidden = false;
        }
      }
    }

    if (canvasEl) {
      if (panMode || spaceHeld) canvasEl.style.cursor = pointerMode === "pan" ? "grabbing" : "grab";
      else if (tool === "eyedrop") canvasEl.style.cursor = "crosshair";
      else canvasEl.style.cursor = "crosshair";
    }
  }

  function findMatchingPatchSlice(patches, zIdx, tz) {
    if (!patches || !Array.isArray(patches.slices)) return null;
    const refZ = Math.max(1, Number(patches.ref_grid?.[2]) || tz);
    if (refZ === tz) {
      return getSliceEntryForZ(patches, zIdx, tz);
    }
    for (const sl of patches.slices) {
      if (sl.layer_id) continue;
      if (resolveTargetZIndicesClient(sl.z0_norm, sl.z1_norm, tz).includes(zIdx)) {
        return sl;
      }
    }
    return null;
  }

  function syncUndoRedoButtons(canUndo, canRedo) {
    if (undoBtn) undoBtn.disabled = !canUndo;
    if (redoBtn) redoBtn.disabled = !canRedo;
  }

  function resizeCanvas() {
    if (!stageEl || !canvasEl) return { w: 1, h: 1, dpr: 1 };
    const rect = stageEl.getBoundingClientRect();
    const w = Math.max(1, Math.round(rect.width));
    const h = Math.max(1, Math.round(rect.height));
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    const pw = Math.round(w * dpr);
    const ph = Math.round(h * dpr);
    if (canvasEl.width !== pw || canvasEl.height !== ph) {
      canvasEl.width = pw;
      canvasEl.height = ph;
    }
    return { w, h, dpr };
  }

  function fitViewToStage(force = false) {
    if (!force && !isFit) return;
    const { w, h } = resizeCanvas();
    const pad = 24;
    const zx = (w - pad) / Math.max(1, workW);
    const zy = (h - pad) / Math.max(1, workD);
    camZoom = clamp(Math.min(zx, zy), MIN_ZOOM, MAX_ZOOM, 4);
    camX = workW * 0.5;
    camY = workD * 0.5;
    isFit = true;
    syncToolbarUI();
  }

  function zoomByFactor(factor, anchorClientX = null, anchorClientY = null) {
    if (!canvasEl) return;
    const rect = canvasEl.getBoundingClientRect();
    const sx = anchorClientX !== null ? (anchorClientX - rect.left) : rect.width * 0.5;
    const sy = anchorClientY !== null ? (anchorClientY - rect.top) : rect.height * 0.5;
    const before = screenToWorkFloat(sx, sy);
    camZoom = clamp(camZoom * factor, MIN_ZOOM, MAX_ZOOM, camZoom);
    isFit = false;
    camX = before.wx - (sx - rect.width * 0.5) / camZoom;
    camY = before.wy - (sy - rect.height * 0.5) / camZoom;
    syncToolbarUI();
    render();
  }

  function screenToWorkFloat(sx, sy) {
    const rect = canvasEl.getBoundingClientRect();
    return {
      wx: camX + (sx - rect.width * 0.5) / camZoom,
      wy: camY + (sy - rect.height * 0.5) / camZoom
    };
  }

  function clientToWorkPixel(clientX, clientY) {
    if (!canvasEl) return null;
    const rect = canvasEl.getBoundingClientRect();
    const f = screenToWorkFloat(clientX - rect.left, clientY - rect.top);
    const wx = Math.floor(f.wx);
    const wy = Math.floor(f.wy);
    if (wx < 0 || wx >= workW || wy < 0 || wy >= workD) return null;
    return { wx, wy };
  }

  function getCheckerPattern(ctx) {
    if (checkerPattern) return checkerPattern;
    const tile = document.createElement("canvas");
    tile.width = 16;
    tile.height = 16;
    const tc = tile.getContext("2d");
    tc.fillStyle = "#17171a";
    tc.fillRect(0, 0, 16, 16);
    tc.fillStyle = "#1f1f23";
    tc.fillRect(0, 0, 8, 8);
    tc.fillRect(8, 8, 8, 8);
    checkerPattern = ctx.createPattern(tile, "repeat");
    return checkerPattern;
  }

  function render() {
    if (!isOpen() || !canvasEl) return;
    const { w, h, dpr } = resizeCanvas();
    const ctx = canvasEl.getContext("2d");
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, w, h);
    ctx.fillStyle = "#111113";
    ctx.fillRect(0, 0, w, h);

    const drawW = workW * camZoom;
    const drawH = workD * camZoom;
    const left = Math.round(w * 0.5 - camX * camZoom);
    const top = Math.round(h * 0.5 - camY * camZoom);

    // 1. Neutral Graphite Checkerboard clipped to slice bounds
    ctx.save();
    ctx.beginPath();
    ctx.rect(left, top, drawW, drawH);
    ctx.clip();
    ctx.fillStyle = getCheckerPattern(ctx);
    ctx.fillRect(left, top, drawW, drawH);

    // 2. Optional TOP 20% Reference Ghost (hidden for .vox / Sculta 3D)
    if (showTopGhost && sourceMode !== "sculta_3d_glb" && sourceMode !== "vox") {
      const topRef = getTopReferenceImage?.();
      if (topRef) {
        ctx.save();
        ctx.globalAlpha = 0.22;
        ctx.imageSmoothingEnabled = false;
        ctx.drawImage(topRef, left, top, drawW, drawH);
        ctx.restore();
      }
    }

    // 3. Optional Hollow Interior Tint
    if (hasHollow && hollowCanvas) {
      ctx.save();
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(hollowCanvas, left, top, drawW, drawH);
      ctx.restore();
    }

    // 4. Optional Onion Skin (z-1 cyan, z+1 amber)
    if (showOnion) {
      ctx.save();
      ctx.imageSmoothingEnabled = false;
      if (prevCanvas) {
        ctx.globalAlpha = 0.34;
        ctx.drawImage(prevCanvas, left, top, drawW, drawH);
      }
      if (nextCanvas) {
        ctx.globalAlpha = 0.30;
        ctx.drawImage(nextCanvas, left, top, drawW, drawH);
      }
      ctx.restore();
    }

    // 5. Server-truth Current Slice (lit or raw unlit)
    const baseSlice = viewUnlit ? currUnlitCanvas : currLitCanvas;
    if (baseSlice) {
      ctx.imageSmoothingEnabled = false;
      ctx.drawImage(baseSlice, left, top, drawW, drawH);
    }

    // 6. Live 0ms Local Overlay of pending/active canonical RLE edits on currentZ
    if (activeStrokePending && workingPatches) {
      const sl = getSliceEntryForZ(workingPatches, currentZ, zCount);
      if (sl && sl.rows) {
        const refW = Math.max(1, workingPatches.ref_grid[0]);
        const refD = Math.max(1, workingPatches.ref_grid[1]);
        for (const [yStr, runs] of Object.entries(sl.rows)) {
          const cy = Number(yStr);
          const wy0 = (cy / refD) * drawH;
          const wh = Math.max(1, (1 / refD) * drawH);
          for (const run of runs) {
            const [cx0, cnt, op, hexVal] = run;
            const wx0 = (cx0 / refW) * drawW;
            const ww = Math.max(1, (cnt / refW) * drawW);
            if (op === "E") {
              ctx.fillStyle = "rgba(224, 82, 82, 0.42)";
              ctx.fillRect(left + wx0, top + wy0, ww, wh);
            } else if (op === "A") {
              ctx.fillStyle = "rgba(56, 178, 172, 0.72)";
              ctx.fillRect(left + wx0, top + wy0, ww, wh);
            } else if (op === "C") {
              ctx.fillStyle = hexVal || activeColorHex;
              ctx.fillRect(left + wx0, top + wy0, ww, wh);
            }
          }
        }
      }
    }

    // 7. Hairline pixel grid when zoom >= 6x
    if (camZoom >= GRID_MIN_ZOOM) {
      ctx.strokeStyle = "rgba(255, 255, 255, 0.08)";
      ctx.lineWidth = 1;
      ctx.beginPath();
      for (let x = 0; x <= workW; x++) {
        const sx = Math.round(left + x * camZoom) + 0.5;
        ctx.moveTo(sx, top);
        ctx.lineTo(sx, top + drawH);
      }
      for (let y = 0; y <= workD; y++) {
        const sy = Math.round(top + y * camZoom) + 0.5;
        ctx.moveTo(left, sy);
        ctx.lineTo(left + drawW, sy);
      }
      ctx.stroke();
    }

    // 8. Mirror L/R teal symmetry guide
    if (mirrorX) {
      const mx = Math.round(left + drawW * 0.5) + 0.5;
      ctx.save();
      ctx.strokeStyle = "rgba(56, 178, 172, 0.72)";
      ctx.lineWidth = 1.5;
      ctx.setLineDash([5, 4]);
      ctx.beginPath();
      ctx.moveTo(mx, top);
      ctx.lineTo(mx, top + drawH);
      ctx.stroke();
      ctx.restore();
    }

    ctx.restore();

    // Slice outer border
    ctx.strokeStyle = "rgba(255, 255, 255, 0.16)";
    ctx.lineWidth = 1;
    ctx.strokeRect(left - 0.5, top - 0.5, drawW + 1, drawH + 1);

    // 9. Brush hover cursor
    if (lastPointerCoord && !panMode && !spaceHeld && pointerMode !== "pan" && pointerMode !== "pinch") {
      const { wx, wy } = lastPointerCoord;
      const r = Math.max(0, Math.floor((brushSize - 1) / 2));
      const bx0 = wx - r;
      const by0 = wy - r;
      const sz = tool === "eyedrop" ? 1 : brushSize;
      const drawCursorAt = (gx, gy) => {
        ctx.strokeStyle = tool === "erase" ? "#e05252" : (tool === "eyedrop" ? "#f0c93d" : "#e59b32");
        ctx.lineWidth = 1.5;
        ctx.strokeRect(left + gx * camZoom + 0.5, top + gy * camZoom + 0.5, sz * camZoom - 1, sz * camZoom - 1);
      };
      drawCursorAt(tool === "eyedrop" ? wx : bx0, tool === "eyedrop" ? wy : by0);
      if (mirrorX && tool !== "eyedrop") {
        const mStart = (workW - 1) - (bx0 + sz - 1);
        drawCursorAt(mStart, by0);
      }
    }
  }

  function refreshMini3DPreview() {
    if (!isOpen() || !mini3dCanvas || !mini3dWrap) return;
    if (window.getComputedStyle(mini3dWrap).display === "none") return;
    const vp = getViewport?.();
    const srcCanvas = vp?.canvas || document.getElementById("viewport-canvas");
    if (!srcCanvas || srcCanvas.width <= 0 || srcCanvas.height <= 0) return;

    const dstW = mini3dCanvas.width;
    const dstH = mini3dCanvas.height;
    const ctx = mini3dCanvas.getContext("2d");
    ctx.clearRect(0, 0, dstW, dstH);
    ctx.fillStyle = "#111113";
    ctx.fillRect(0, 0, dstW, dstH);

    // Center-crop square from live 3D viewport canvas
    const sw = srcCanvas.width;
    const sh = srcCanvas.height;
    const sq = Math.min(sw, sh);
    const sx = Math.round((sw - sq) * 0.5);
    const sy = Math.round((sh - sq) * 0.5);
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(srcCanvas, sx, sy, sq, sq, 0, 0, dstW, dstH);
  }

  function migrateClientPatchesToRefZ(patches, targetZ) {
    const norm = normalizeClientSlicePatches(patches);
    if (!norm) return null;
    const tz = Math.max(1, Math.trunc(targetZ));
    const [refW, refD, oldZ] = norm.ref_grid;
    if (oldZ === tz) return deepClone(norm);

    const bins = new Map();
    for (const sl of norm.slices) {
      if (sl.layer_id) continue;
      const targets = resolveTargetZIndicesClient(sl.z0_norm, sl.z1_norm, tz);
      for (const k of targets) {
        const bKey = String(k);
        if (!bins.has(bKey)) bins.set(bKey, { k, rowsRaw: new Map() });
        const b = bins.get(bKey);
        for (const [yStr, runs] of Object.entries(sl.rows || {})) {
          const y = Math.trunc(Number(yStr));
          if (!Number.isFinite(y) || y < 0 || y >= refD || !Array.isArray(runs)) continue;
          if (!b.rowsRaw.has(y)) b.rowsRaw.set(y, []);
          b.rowsRaw.get(y).push(...runs);
        }
      }
    }

    const newSlices = [];
    for (const b of Array.from(bins.values()).sort((a, c) => a.k - c.k)) {
      const rowsOut = {};
      for (const [y, runs] of Array.from(b.rowsRaw.entries()).sort((a, c) => a[0] - c[0])) {
        if (runs.length > 0) rowsOut[String(y)] = runs;
      }
      if (Object.keys(rowsOut).length > 0) {
        newSlices.push({
          z0_norm: Number((b.k / tz).toFixed(8)),
          z1_norm: Number(((b.k + 1) / tz).toFixed(8)),
          ref_z_idx: b.k,
          layer_id: null,
          rows: rowsOut
        });
      }
    }

    return normalizeClientSlicePatches({
      version: 2,
      ref_grid: [refW, refD, tz],
      preflight_sig: norm.preflight_sig ? deepClone(norm.preflight_sig) : null,
      slices: newSlices
    });
  }

  function prepareWorkingPatchesSync() {
    const st = getState?.();
    let existing = normalizeClientSlicePatches(st?.project?.asset_overrides?.slice_patches);
    if (!existing) {
      return {
        version: 2,
        ref_grid: [origW, origD, zCount],
        preflight_sig: currentPreflightSig ? deepClone(currentPreflightSig) : null,
        slices: []
      };
    }
    if (existing.ref_grid[2] !== zCount) {
      const migrated = migrateClientPatchesToRefZ(existing, zCount);
      existing = migrated || {
        version: 2,
        ref_grid: [origW, origD, zCount],
        preflight_sig: currentPreflightSig ? deepClone(currentPreflightSig) : null,
        slices: []
      };
    }
    return existing;
  }

  function stampBresenhamLine(x0, y0, x1, y1) {
    let ix0 = Math.trunc(x0);
    let iy0 = Math.trunc(y0);
    const ix1 = Math.trunc(x1);
    const iy1 = Math.trunc(y1);
    const dx = Math.abs(ix1 - ix0);
    const dy = Math.abs(iy1 - iy0);
    const sx = ix0 < ix1 ? 1 : -1;
    const sy = iy0 < iy1 ? 1 : -1;
    let err = dx - dy;
    while (true) {
      stampWorkingBrush(ix0, iy0);
      if (ix0 === ix1 && iy0 === iy1) break;
      const e2 = 2 * err;
      if (e2 > -dy) {
        err -= dy;
        ix0 += sx;
      }
      if (e2 < dx) {
        err += dx;
        iy0 += sy;
      }
    }
  }

  function applyCanonicalRectToWorking(cx0, cy0, cx1, cy1, op, hexVal) {
    if (!workingPatches) return;
    const refW = workingPatches.ref_grid[0];
    const refD = workingPatches.ref_grid[1];
    const refZ = workingPatches.ref_grid[2];
    const x0 = clamp(cx0, 0, refW, 0);
    const x1 = clamp(cx1, 0, refW, 0);
    const y0 = clamp(cy0, 0, refD, 0);
    const y1 = clamp(cy1, 0, refD, 0);
    if (x1 <= x0 || y1 <= y0) return;

    let sl = getSliceEntryForZ(workingPatches, currentZ, refZ);
    if (!sl) {
      sl = {
        z0_norm: Number((currentZ / refZ).toFixed(8)),
        z1_norm: Number(((currentZ + 1) / refZ).toFixed(8)),
        ref_z_idx: currentZ,
        layer_id: null,
        rows: {}
      };
      workingPatches.slices.push(sl);
    }

    const cnt = x1 - x0;
    const run = [x0, cnt, op, op === "C" ? hexVal : null, null];
    for (let y = y0; y < y1; y++) {
      const yKey = String(y);
      if (!Array.isArray(sl.rows[yKey])) sl.rows[yKey] = [];
      sl.rows[yKey].push(run);
      sl.rows[yKey] = normalizeRowRuns(sl.rows[yKey], refW);
    }
  }

  function stampWorkingBrush(wx, wy) {
    if (!workingPatches) return;
    const op = tool === "erase" ? "E" : (tool === "color" ? "C" : "A");
    const r = Math.max(0, Math.floor((brushSize - 1) / 2));
    const bx0 = wx - r;
    const by0 = wy - r;
    const bx1 = bx0 + brushSize;
    const by1 = by0 + brushSize;

    const refW = workingPatches.ref_grid[0];
    const refD = workingPatches.ref_grid[1];

    const writeBox = (gx0, gy0, gx1, gy1) => {
      const x0 = clamp(gx0, 0, workW, 0);
      const x1 = clamp(gx1, 0, workW, 0);
      const y0 = clamp(gy0, 0, workD, 0);
      const y1 = clamp(gy1, 0, workD, 0);
      if (x1 <= x0 || y1 <= y0) return;

      // Exact canonical block mapping (e.g. 2x2 canonical block when erasing in 0.5x draft!)
      const cx0 = Math.floor((x0 * refW) / workW);
      const cx1 = Math.max(cx0 + 1, Math.ceil((x1 * refW) / workW));
      const cy0 = Math.floor((y0 * refD) / workD);
      const cy1 = Math.max(cy0 + 1, Math.ceil((y1 * refD) / workD));
      applyCanonicalRectToWorking(cx0, cy0, cx1, cy1, op, activeColorHex);

      if (op === "E" && thinWallData && !strokeHitThinWall) {
        const tw = thinWallData.width;
        const th = thinWallData.height;
        const td = thinWallData.data;
        for (let ty = y0; ty < Math.min(y1, th); ty++) {
          for (let tx = x0; tx < Math.min(x1, tw); tx++) {
            if (td[(ty * tw + tx) * 4 + 3] > 0) {
              strokeHitThinWall = true;
              triggerThinWallWarning();
              break;
            }
          }
          if (strokeHitThinWall) break;
        }
      }
    };

    writeBox(bx0, by0, bx1, by1);
    if (mirrorX) {
      const mx0 = (workW - 1) - (bx1 - 1);
      const mx1 = (workW - 1) - bx0 + 1;
      writeBox(mx0, by0, mx1, by1);
    }
  }

  function sampleRawUnlitColor(wx, wy) {
    if (!currUnlitData) return false;
    const w = currUnlitData.width;
    const h = currUnlitData.height;
    if (wx < 0 || wx >= w || wy < 0 || wy >= h) return false;
    const idx = (wy * w + wx) * 4;
    const a = currUnlitData.data[idx + 3];
    if (a <= 0) {
      showToast?.(tr("slice_eyedrop_empty"), "info", 1600);
      return false;
    }
    const r = currUnlitData.data[idx];
    const g = currUnlitData.data[idx + 1];
    const b = currUnlitData.data[idx + 2];
    activeColorHex = rgbToHex(r, g, b);
    tool = "color";
    syncToolbarUI();
    showToast?.(`${tr("slice_eyedrop_picked")}: ${activeColorHex.toUpperCase()}`, "info", 1500);
    return true;
  }

  async function loadSlice(targetZ, opts = {}) {
    const seq = ++fetchSeq;
    if (loadingEl) loadingEl.hidden = false;
    try {
      const bundle = await fetchRawSliceBundle?.(targetZ);
      if (seq !== fetchSeq || !isOpen()) return;
      if (!bundle || !bundle.curr) return;

      const sizeChanged = bundle.working_size?.[0] !== workW || bundle.working_size?.[1] !== workD;
      currentZ = clamp(bundle.z, 0, Math.max(0, (bundle.z_count || 1) - 1), 0);
      zCount = Math.max(1, Number(bundle.z_count) || 1);
      baseZStart = Number(bundle.base_z_start) || 0;
      workW = Math.max(1, Number(bundle.working_size?.[0]) || 1);
      workD = Math.max(1, Number(bundle.working_size?.[1]) || 1);
      origW = Math.max(1, Number(bundle.canonical_size?.[0]) || workW);
      origD = Math.max(1, Number(bundle.canonical_size?.[1]) || workD);
      origH = Math.max(1, Number(bundle.canonical_size?.[2]) || zCount);
      scaleUsed = Number(bundle.scale_used) || 1.0;
      sourceMode = String(bundle.source_mode || "four_view");
      currentPreflightSig = bundle.preflight_sig || null;
      currentPatchStatus = bundle.patch_status || { state: "none", delta_xy: [0, 0] };
      hasHollow = Boolean(bundle.has_hollow);

      if (sourceMode === "sculta_3d_glb" || sourceMode === "vox") {
        showTopGhost = false;
      }

      const [pImg, cLitImg, cUnlitImg, nImg, hImg, twImg] = await Promise.all([
        loadImage(bundle.prev?.lit_b64),
        loadImage(bundle.curr?.lit_b64),
        loadImage(bundle.curr?.unlit_b64),
        loadImage(bundle.next?.lit_b64),
        loadImage(bundle.hollow_b64),
        loadImage(bundle.thin_wall_b64)
      ]);
      if (seq !== fetchSeq || !isOpen()) return;

      prevCanvas = imageToCanvas(pImg, [56, 200, 230], 0.9);
      nextCanvas = imageToCanvas(nImg, [235, 165, 55], 0.9);
      currLitCanvas = imageToCanvas(cLitImg);
      currUnlitCanvas = imageToCanvas(cUnlitImg);
      currUnlitData = imageToImageData(cUnlitImg);
      hollowCanvas = imageToCanvas(hImg);
      thinWallData = imageToImageData(twImg);

      activeStrokePending = false;
      if (opts.forceFit || sizeChanged) {
        fitViewToStage(true);
      } else {
        syncToolbarUI();
      }
      render();
      refreshMini3DPreview();
    } catch (err) {
      if (seq === fetchSeq && isOpen()) {
        showToast?.(err?.message || tr("slice_load_error"), "error");
      }
    } finally {
      if (seq === fetchSeq && loadingEl) loadingEl.hidden = true;
    }
  }

  async function open(zRail1Based) {
    if (!modal) return;
    const st = getState?.();
    if (!st?.project?.source_path && st?.sourceMode !== "sculta_3d_glb") {
      showToast?.(tr("no_asset"), "info");
      return;
    }
    const mainZ = st.lastMainVolumeZ || {
      base_z_start: 0,
      z_count: Math.max(1, Number(getViewport?.()?.maxZ) || 1)
    };
    baseZStart = Number(mainZ.base_z_start) || 0;
    zCount = Math.max(1, Number(mainZ.z_count) || 1);

    // Initialize mirrorX automatically from p-symmetry on every open
    mirrorX = Boolean(st.project?.pipeline_preset?.symmetry);
    active = true;
    panMode = false;
    spaceHeld = false;
    tool = "auto";
    showNotice("");
    if (thinWallWarn) thinWallWarn.hidden = true;

    const rawRail = Math.max(1, Math.trunc(Number(zRail1Based) || 1));
    const zVolRaw = (rawRail - 1) - baseZStart;
    let targetZ = zVolRaw;
    if (zVolRaw < 0 || zVolRaw >= zCount) {
      targetZ = clamp(zVolRaw, 0, zCount - 1, 0);
      showNotice(
        tr("slice_out_of_main_range", {
          zRail: rawRail,
          zClamped: targetZ + 1,
          zMax: zCount
        }),
        "warn"
      );
    }

    currentZ = targetZ;
    modal.classList.add("open");
    modal.classList.remove("is-peeking");
    syncToolbarUI();
    await loadSlice(targetZ, { forceFit: true });
    closeBtn?.focus?.();
  }

  function close() {
    if (!modal) return;
    active = false;
    fetchSeq++;
    pointerMode = null;
    drawPointerId = null;
    activePointers.clear();
    activeStrokePending = false;
    modal.classList.remove("is-peeking");
    modal.classList.remove("open");
    document.getElementById("btn-zrail-edit-slice")?.focus?.();
  }

  function stepSlice(delta) {
    if (!isOpen()) return;
    const nextZ = clamp(currentZ + delta, 0, Math.max(0, zCount - 1), currentZ);
    if (nextZ === currentZ) return;
    // Flipbook Flow: preserve camZoom, camX, camY!
    loadSlice(nextZ, { forceFit: false });
  }

  function onBuildUpdated(meta = {}) {
    if (!isOpen()) return;
    if (meta.preflight_sig) currentPreflightSig = meta.preflight_sig;
    if (meta.patch_status) currentPatchStatus = meta.patch_status;
    if (meta.main_volume_z) {
      baseZStart = Number(meta.main_volume_z.base_z_start) || 0;
      zCount = Math.max(1, Number(meta.main_volume_z.z_count) || zCount);
    }
    loadSlice(clamp(currentZ, 0, Math.max(0, zCount - 1), 0), { forceFit: false });
  }

  async function resolveMismatch(action) {
    const st = getState?.();
    const curPatches = normalizeClientSlicePatches(st?.project?.asset_overrides?.slice_patches);
    if (!curPatches) return;
    if (action === "clear") {
      commitSlicePatches?.(null, "slice-clear-all");
      return;
    }
    const req = {
      slice_patches: curPatches,
      action,
      new_sig: currentPreflightSig
    };
    if (action === "shift") {
      const dxy = currentPatchStatus?.delta_xy || [0, 0];
      req.dx = Number(dxy[0]) || 0;
      req.dy = Number(dxy[1]) || 0;
    } else if (action === "rescale") {
      req.new_w = origW;
      req.new_d = origD;
      req.new_z = zCount;
    }
    try {
      const res = await resolveSlicePatchOnServer?.(req);
      const next = normalizeClientSlicePatches(res?.slice_patches || null);
      commitSlicePatches?.(next, `slice-resolve:${action}`);
      showToast?.(tr(action === "shift" ? "slice_resolved_shift" : "slice_resolved_rescale"), "info", 2000);
    } catch (err) {
      showToast?.(err?.message || "Resolve failed", "error");
    }
  }

  function clearCurrentSlice() {
    const st = getState?.();
    const patches = normalizeClientSlicePatches(st?.project?.asset_overrides?.slice_patches);
    if (!patches) return;
    const refZ = patches.ref_grid[2];
    const remaining = patches.slices.filter((sl) => {
      if (sl.layer_id) return true;
      if (refZ === zCount) return sl.ref_z_idx !== currentZ;
      return !resolveTargetZIndicesClient(sl.z0_norm, sl.z1_norm, zCount).includes(currentZ);
    });
    const next = remaining.length > 0 ? normalizeClientSlicePatches({ ...patches, slices: remaining }) : null;
    commitSlicePatches?.(next, "slice-clear-curr");
  }

  function clearAllPatches() {
    commitSlicePatches?.(null, "slice-clear-all");
  }

  // ==================== EVENT BINDINGS ====================

  closeBtn?.addEventListener("click", close);
  modal?.addEventListener("click", (e) => {
    if (e.target === modal) close();
  });

  prevBtn?.addEventListener("click", () => stepSlice(-1));
  nextBtn?.addEventListener("click", () => stepSlice(1));

  toolGroup?.querySelectorAll("[data-slice-tool]").forEach((btn) => {
    btn.addEventListener("click", () => {
      tool = btn.dataset.sliceTool || "auto";
      panMode = false;
      syncToolbarUI();
      render();
    });
  });

  mirrorBtn?.addEventListener("click", () => {
    mirrorX = !mirrorX;
    syncToolbarUI();
    render();
  });

  brushSizeInput?.addEventListener("input", () => {
    brushSize = clamp(brushSizeInput.value, 1, 6, 1);
    syncToolbarUI();
    render();
  });

  panBtn?.addEventListener("click", () => {
    panMode = !panMode;
    syncToolbarUI();
  });

  zoomInBtn?.addEventListener("click", () => zoomByFactor(1.4));
  zoomOutBtn?.addEventListener("click", () => zoomByFactor(1 / 1.4));
  zoomFitBtn?.addEventListener("click", () => {
    fitViewToStage(true);
    render();
  });
  zoomValBtn?.addEventListener("click", () => {
    const cycle = [2, 4, 8, 12];
    const next = cycle.find((z) => z > camZoom + 0.3);
    if (next) {
      isFit = false;
      camZoom = next;
      syncToolbarUI();
      render();
    } else {
      fitViewToStage(true);
      render();
    }
  });

  onionChk?.addEventListener("change", () => {
    showOnion = Boolean(onionChk.checked);
    render();
  });
  topGhostChk?.addEventListener("change", () => {
    showTopGhost = Boolean(topGhostChk.checked);
    render();
  });
  unlitToggleBtn?.addEventListener("click", () => {
    viewUnlit = !viewUnlit;
    syncToolbarUI();
    render();
  });

  mismatchShiftBtn?.addEventListener("click", () => resolveMismatch("shift"));
  mismatchRescaleBtn?.addEventListener("click", () => resolveMismatch("rescale"));
  mismatchClearBtn?.addEventListener("click", () => resolveMismatch("clear"));

  undoBtn?.addEventListener("click", () => onUndo?.());
  redoBtn?.addEventListener("click", () => onRedo?.());
  clearSliceBtn?.addEventListener("click", clearCurrentSlice);
  clearAllBtn?.addEventListener("click", clearAllPatches);

  // Hold-to-Peek Eye Button (Mobile & Desktop)
  if (peekBtn) {
    const startPeek = (e) => {
      e.preventDefault();
      try {
        peekBtn.setPointerCapture(e.pointerId);
      } catch (_) {}
      modal?.classList.add("is-peeking");
      peekBtn.classList.add("active");
    };
    const endPeek = (e) => {
      try {
        if (peekBtn.hasPointerCapture?.(e.pointerId)) {
          peekBtn.releasePointerCapture(e.pointerId);
        }
      } catch (_) {}
      modal?.classList.remove("is-peeking");
      peekBtn.classList.remove("active");
    };
    peekBtn.addEventListener("pointerdown", startPeek);
    peekBtn.addEventListener("pointerup", endPeek);
    peekBtn.addEventListener("pointercancel", endPeek);
    peekBtn.addEventListener("lostpointercapture", () => {
      modal?.classList.remove("is-peeking");
      peekBtn.classList.remove("active");
    });
    peekBtn.addEventListener("contextmenu", (e) => e.preventDefault());
  }

  // Canvas pointer / wheel / pinch-zoom / drawing
  if (canvasEl) {
    canvasEl.addEventListener("contextmenu", (e) => e.preventDefault());
    canvasEl.addEventListener("wheel", (e) => {
      if (!isOpen()) return;
      e.preventDefault();
      const factor = e.deltaY < 0 ? 1.18 : 1 / 1.18;
      zoomByFactor(factor, e.clientX, e.clientY);
    }, { passive: false });

    canvasEl.addEventListener("pointerdown", (e) => {
      if (!isOpen()) return;
      activePointers.set(e.pointerId, { x: e.clientX, y: e.clientY });

      // 2-finger pinch-zoom cancels accidental draw stroke cleanly
      if (activePointers.size === 2) {
        if (pointerMode === "draw") {
          workingPatches = strokeRollbackSnapshot;
          activeStrokePending = false;
          strokeRollbackSnapshot = null;
          drawPointerId = null;
          lastStrokePt = null;
          render();
        }
        const pts = Array.from(activePointers.values());
        const midX = (pts[0].x + pts[1].x) * 0.5;
        const midY = (pts[0].y + pts[1].y) * 0.5;
        const dist = Math.max(8, Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y));
        const rect = canvasEl.getBoundingClientRect();
        const anchor = screenToWorkFloat(midX - rect.left, midY - rect.top);
        pinchStart = { dist, zoom: camZoom, anchorX: anchor.wx, anchorY: anchor.wy };
        pointerMode = "pinch";
        return;
      }

      if (e.button === 1 || e.button === 2 || panMode || spaceHeld) {
        pointerMode = "pan";
        panStart = { x: e.clientX, y: e.clientY, cx: camX, cy: camY };
        try { canvasEl.setPointerCapture(e.pointerId); } catch (_) {}
        syncToolbarUI();
        return;
      }

      const pt = clientToWorkPixel(e.clientX, e.clientY);
      if (!pt) return;
      lastPointerCoord = pt;
      if (tool === "eyedrop") {
        sampleRawUnlitColor(pt.wx, pt.wy);
        render();
        return;
      }

      // Guard against painting silently while preflight_sig mismatches
      if (currentPatchStatus?.state === "mismatch_offset" || currentPatchStatus?.state === "mismatch_grid") {
        showToast?.(tr("slice_resolve_mismatch_first"), "info", 2200);
        return;
      }

      pointerMode = "draw";
      drawPointerId = e.pointerId;
      strokeHitThinWall = false;
      try { canvasEl.setPointerCapture(e.pointerId); } catch (_) {}

      const st = getState?.();
      strokeRollbackSnapshot = deepClone(st?.project?.asset_overrides?.slice_patches || null);
      workingPatches = prepareWorkingPatchesSync();
      activeStrokePending = true;
      lastStrokePt = { wx: pt.wx, wy: pt.wy };
      stampWorkingBrush(pt.wx, pt.wy);
      render();
    });

    canvasEl.addEventListener("pointermove", (e) => {
      if (!isOpen()) return;
      if (activePointers.has(e.pointerId)) {
        activePointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
      }
      const pt = clientToWorkPixel(e.clientX, e.clientY);
      lastPointerCoord = pt;
      if (coordsEl) {
        coordsEl.textContent = pt
          ? `X ${pt.wx} · Y ${pt.wy} · Z ${currentZ + 1}/${zCount}`
          : `— · Z ${currentZ + 1}/${zCount}`;
      }

      if (pointerMode === "pinch" && activePointers.size >= 2 && pinchStart) {
        const pts = Array.from(activePointers.values());
        const dist = Math.max(8, Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y));
        const midX = (pts[0].x + pts[1].x) * 0.5;
        const midY = (pts[0].y + pts[1].y) * 0.5;
        const rect = canvasEl.getBoundingClientRect();
        camZoom = clamp(pinchStart.zoom * (dist / pinchStart.dist), MIN_ZOOM, MAX_ZOOM, camZoom);
        isFit = false;
        camX = pinchStart.anchorX - (midX - rect.left - rect.width * 0.5) / camZoom;
        camY = pinchStart.anchorY - (midY - rect.top - rect.height * 0.5) / camZoom;
        syncToolbarUI();
        render();
        return;
      }

      if (pointerMode === "pan") {
        camX = panStart.cx - (e.clientX - panStart.x) / camZoom;
        camY = panStart.cy - (e.clientY - panStart.y) / camZoom;
        isFit = false;
        render();
        return;
      }

      if (pointerMode === "draw" && e.pointerId === drawPointerId && pt && activeStrokePending) {
        if (lastStrokePt) {
          stampBresenhamLine(lastStrokePt.wx, lastStrokePt.wy, pt.wx, pt.wy);
        } else {
          stampWorkingBrush(pt.wx, pt.wy);
        }
        lastStrokePt = { wx: pt.wx, wy: pt.wy };
      }
      render();
    });

    const endPointer = (e, cancelled = false) => {
      activePointers.delete(e.pointerId);
      if (pointerMode === "pinch" && activePointers.size < 2) {
        pointerMode = null;
        pinchStart = null;
        return;
      }
      if (pointerMode === "pan") {
        pointerMode = null;
        syncToolbarUI();
        return;
      }
      if (pointerMode === "draw" && e.pointerId === drawPointerId) {
        drawPointerId = null;
        pointerMode = null;
        lastStrokePt = null;
        if (cancelled) {
          workingPatches = strokeRollbackSnapshot;
          activeStrokePending = false;
          strokeRollbackSnapshot = null;
          render();
          return;
        }
        const committed = normalizeClientSlicePatches(workingPatches);
        strokeRollbackSnapshot = null;
        if (committed) {
          committed.preflight_sig = currentPreflightSig ? deepClone(currentPreflightSig) : committed.preflight_sig;
          commitSlicePatches?.(committed, null);
        }
        syncToolbarUI();
        render();
      }
    };

    canvasEl.addEventListener("pointerup", (e) => endPointer(e, false));
    canvasEl.addEventListener("pointercancel", (e) => endPointer(e, true));
    canvasEl.addEventListener("pointerleave", () => {
      lastPointerCoord = null;
      if (pointerMode !== "draw") render();
    });
  }

  // Keyboard shortcuts while slice editor modal is open
  document.addEventListener("keydown", (e) => {
    if (!isOpen()) return;
    const el = document.activeElement;
    if (el && el.matches("input, textarea, select, [contenteditable='true']")) return;

    if (e.code === "Escape") {
      e.preventDefault();
      close();
      return;
    }
    if (e.code === "Space" && !e.repeat) {
      e.preventDefault();
      spaceHeld = true;
      syncToolbarUI();
      return;
    }
    if ((e.ctrlKey || e.metaKey) && !e.altKey) {
      const k = e.key.toLowerCase();
      if (k === "z" && !e.shiftKey) {
        e.preventDefault();
        onUndo?.();
        return;
      }
      if (k === "y" || (k === "z" && e.shiftKey)) {
        e.preventDefault();
        onRedo?.();
        return;
      }
    }
    if (!e.ctrlKey && !e.metaKey && !e.altKey) {
      const k = e.key.toLowerCase();
      if (k === "q" || e.key === "[") {
        e.preventDefault();
        stepSlice(-1);
      } else if (k === "e" || e.key === "]") {
        e.preventDefault();
        stepSlice(1);
      }
    }
  });

  document.addEventListener("keyup", (e) => {
    if (e.code === "Space") {
      spaceHeld = false;
      if (isOpen()) syncToolbarUI();
    }
  });

  window.addEventListener("resize", () => {
    if (isOpen()) {
      if (isFit) fitViewToStage(true);
      render();
      refreshMini3DPreview();
    }
  });

  return {
    open,
    close,
    isOpen,
    onBuildUpdated,
    refreshMini3DPreview,
    syncUndoRedoButtons,
    syncToolbarUI
  };
}
