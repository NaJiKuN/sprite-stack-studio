/**
 * VoxelStack Studio v0.01 — Zero-Dependency RTS Sprite-Stack Runtime Kit
 *
 * Clean ES6 module usable directly in browsers (`<script type="module">`) and
 * importable in Node.js (for automated verification of easing, silhouette
 * outline, ancestor-aware depth sorting, hierarchy transforms, multi-frame
 * atlas indexing, socket world/screen projection, recoil curves, and Ray-AABB
 * occlusion without requiring a DOM).
 *
 * Exports:
 *  - easeOutCubic(t)
 *  - easeInOutCubic(t)
 *  - computeRestackState(progress, options)
 *  - applySilhouetteOutline(imageData, mode, color)
 *  - sortRenderables(entities, cameraYawRad)
 *  - normalizeMotionSpec(motion, legacyMotionType)
 *  - evaluatePartMotion(part, options)
 *  - createUnitState()
 *  - evaluateRecoilCurve(u)
 *  - stepUnitState(unitState, dtSec)
 *  - evaluatePartRecoil(partId, unitState)
 *  - resolvePartHierarchyTransforms(parts, evalMotionFn, options)
 *  - sortPartCacheAncestorAware(partCache, resolvedById)
 *  - normalizeAssetMeta(meta, overrides)
 *  - resolveSocketWorldPos(socket, resolvedById, options)
 *  - computeSocketOcclusionRayAABB(socketWorld, resolvedById, options)
 *  - projectSocketToScreen(socketWorld, resolvedById, options)
 *  - getSocketWorldPos(asset, socketId, options)
 *  - getSocketScreenPos(asset, socketId, screenX, screenY, options)
 *  - triggerFire(asset, unitState, options)
 *  - loadStackedAsset(metadataUrl)
 *  - loadStackedAssetFromPreview(previewPayload, overrides)
 *  - loadStackedAssetFromFiles(filesOrMap)
 *  - createProceduralStackedAsset(options)
 *  - SpriteStackRenderer
 *  - computeShadowThrowVector(sunAzDeg, sunElevDeg)
 *  - OUTLINE_PRESETS
 *  - TEAM_COLOR_PRESETS
 *  - rgbToOklab(r, g, b)
 *  - parsePaletteHexColors(colors)
 *  - buildOklabPaletteLut32(hexColors)
 *  - applyPaletteLut32Pixel(lut, r, g, b)
 *  - drawRotorBlurDisc2D(ctx, cx, cy, radiusPx, blurAlpha, angleRad, opts)
 *  - drawSignalArc2D(ctx, cx, cy, dirRad, radiusPx, arcSpreadRad, alpha, color)
 *  - SecondOrderScalar, SecondOrderVec2, DistanceGait2D, TurretController2D,
 *    RotorBlurState, ChainBody2D, BallisticHopBody2D, OrganicWave2D,
 *    OrbitPath2D, Actuator2D, SignalBeacon2D
 *  - BUILTIN_PALETTES, mulberry32Step, BUILTIN_VFX_PRESETS, getVfxPreset,
 *    evalVfxEnvelope, validateVfxTree, compileVfxTree, VfxTreePlayer2D,
 *    drawVfxTree2D
 *
 * Apache-2.0 Clean-Room Architecture Attribution:
 *  - OpenDCAI/GameFactory-3A (declarative effect-tree pattern, 5-stage temporal
 *    envelope, and explicit degraded/schema_notes verification reporting; zero
 *    code copied, zero external dependencies).
 *
 * MIT-Licensed Motion Algorithm Attributions (matching SpriteStackMotion2D.gd):
 *  - Xerako/2DSecondOrderDynamics (t3ssel8r second-order spring dynamics & pole stability)
 *  - loktar00/sprite-stack-animation (procedural stack motion & gait modulation)
 *  - loktar00/sprite-stack-engine (sprite-stack heading/tilt basis conventions)
 *  - n00begon/godot-2d-tank-tracks (differential track tread phase integration)
 *  - vi4hu/godot-procedural-recoil (turret recoil impulse & settling)
 *  - paperjack93/GodotNothkeBlur (smoothstep rotor blade blur alpha cross-fade)
 *  - AryanRajMaurya/fighter-fly (coordinated banking roll & climb pitch)
 *  - bzdghf/godot-spider (distance-triggered multi-leg procedural stepping & body counter-tilt)
 *  - GDQuest/godot-visual-effects (squash/stretch volume preservation & anticipation staging)
 *  - Clean 2D port of VoxelStack Studio's frozen ChassisSpringODE.gd
 */

// ---------------------------------------------------------------------------
// Constants & Color Presets
// ---------------------------------------------------------------------------

export const OUTLINE_PRESETS = Object.freeze({
  off: null,
  dark: [11, 14, 20, 255],
  select: [46, 232, 108, 255],
  enemy: [255, 66, 66, 255],
  amber: [245, 166, 35, 255],
});

export const TEAM_COLOR_PRESETS = Object.freeze({
  original: null,
  cyan: [46, 196, 214],
  red: [220, 68, 55],
  blue: [59, 130, 246],
  gold: [229, 168, 35],
  green: [46, 168, 101],
  olive: [122, 143, 70],
});

const EPS = 1e-6;

// ---------------------------------------------------------------------------
// 0. Oklab Color Space & Shared 32x32x32 3D-LUT (Palette Lock)
// ---------------------------------------------------------------------------

const _OKLAB_LUT32_CACHE = new Map();
const _OKLAB_LUT32_CACHE_MAX = 16;

function srgbByteToLinear(u8) {
  const c = (u8 < 0 ? 0 : u8 > 255 ? 255 : u8) / 255;
  return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

/**
 * Convert sRGB bytes `(r, g, b)` in `[0..255]` to Björn Ottosson's Oklab `[L, a, b]`.
 * @param {number} r
 * @param {number} g
 * @param {number} b
 * @returns {[number, number, number]}
 */
export function rgbToOklab(r, g, b) {
  const R = srgbByteToLinear(r);
  const G = srgbByteToLinear(g);
  const B = srgbByteToLinear(b);
  const l = Math.cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B);
  const m = Math.cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B);
  const s = Math.cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B);
  return [
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  ];
}

function toHexByte(n) {
  const v = Math.max(0, Math.min(255, Math.round(Number(n) || 0)));
  return v.toString(16).padStart(2, "0");
}

/**
 * Parse a palette specification (array of `#rrggbb`/`#rgb`/`[r,g,b]`, or delimited
 * hex string) into `{ rgb: Uint8Array(K*3), count, key, hexList }`.
 *
 * @param {Array<string|number[]>|string|null|undefined} colors
 * @returns {{ rgb: Uint8Array, count: number, key: string, hexList: string[] }}
 */
export function parsePaletteHexColors(colors) {
  let rawList = [];
  if (Array.isArray(colors)) {
    rawList = colors;
  } else if (typeof colors === "string") {
    rawList = colors.split(/[\s,;]+/).filter(Boolean);
  }

  const seen = new Set();
  const triples = [];
  const hexList = [];

  for (let i = 0; i < rawList.length; i++) {
    const item = rawList[i];
    let r = 0;
    let g = 0;
    let b = 0;
    let valid = false;

    if (typeof item === "string") {
      let hex = item.trim().replace(/^#/, "");
      if (/^[0-9a-f]{3}$/i.test(hex)) {
        hex = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
      }
      if (/^[0-9a-f]{6}([0-9a-f]{2})?$/i.test(hex)) {
        r = parseInt(hex.slice(0, 2), 16);
        g = parseInt(hex.slice(2, 4), 16);
        b = parseInt(hex.slice(4, 6), 16);
        valid = true;
      }
    } else if (Array.isArray(item) || ArrayBuffer.isView(item)) {
      if (item.length >= 3) {
        r = Math.max(0, Math.min(255, Math.round(Number(item[0]) || 0)));
        g = Math.max(0, Math.min(255, Math.round(Number(item[1]) || 0)));
        b = Math.max(0, Math.min(255, Math.round(Number(item[2]) || 0)));
        valid = true;
      }
    }

    if (!valid) continue;
    const normHex = `#${toHexByte(r)}${toHexByte(g)}${toHexByte(b)}`;
    if (seen.has(normHex)) continue;
    seen.add(normHex);
    hexList.push(normHex);
    triples.push(r, g, b);
  }

  return {
    rgb: new Uint8Array(triples),
    count: hexList.length,
    key: hexList.join(","),
    hexList,
  };
}

/**
 * Build (and memoize) a 32×32×32 Oklab 3D-LUT (`Uint8Array(32*32*32*3)`) mapping
 * every quantized RGB cell `(ri, gi, bi)` to its nearest palette entry in Oklab.
 *
 * @param {Array<string|number[]>|string} hexColors
 * @returns {{ lut: Uint8Array, key: string, count: number } | null}
 */
export function buildOklabPaletteLut32(hexColors) {
  const parsed = parsePaletteHexColors(hexColors);
  if (parsed.count === 0) return null;

  const cached = _OKLAB_LUT32_CACHE.get(parsed.key);
  if (cached) {
    _OKLAB_LUT32_CACHE.delete(parsed.key);
    _OKLAB_LUT32_CACHE.set(parsed.key, cached);
    return cached;
  }

  const k = parsed.count;
  const palRgb = parsed.rgb;
  const palL = new Float64Array(k);
  const palA = new Float64Array(k);
  const palB = new Float64Array(k);

  for (let i = 0; i < k; i++) {
    const [L, a, b] = rgbToOklab(palRgb[i * 3], palRgb[i * 3 + 1], palRgb[i * 3 + 2]);
    palL[i] = L;
    palA[i] = a;
    palB[i] = b;
  }

  const lin32 = new Float64Array(32);
  for (let i = 0; i < 32; i++) {
    lin32[i] = srgbByteToLinear((i << 3) | 4);
  }

  const lut = new Uint8Array(32 * 32 * 32 * 3);
  let outIdx = 0;
  for (let ri = 0; ri < 32; ri++) {
    const R = lin32[ri];
    for (let gi = 0; gi < 32; gi++) {
      const G = lin32[gi];
      for (let bi = 0; bi < 32; bi++) {
        const B = lin32[bi];
        const l = Math.cbrt(0.4122214708 * R + 0.5363325363 * G + 0.0514459929 * B);
        const m = Math.cbrt(0.2119034982 * R + 0.6806995451 * G + 0.1073969566 * B);
        const s = Math.cbrt(0.0883024619 * R + 0.2817188376 * G + 0.6299787005 * B);
        const L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s;
        const a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s;
        const b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s;

        let bestIdx = 0;
        let bestDist = Infinity;
        for (let p = 0; p < k; p++) {
          const dL = L - palL[p];
          const da = a - palA[p];
          const db = b - palB[p];
          const d = dL * dL + da * da + db * db;
          if (d < bestDist) {
            bestDist = d;
            bestIdx = p;
          }
        }

        const pOff = bestIdx * 3;
        lut[outIdx++] = palRgb[pOff];
        lut[outIdx++] = palRgb[pOff + 1];
        lut[outIdx++] = palRgb[pOff + 2];
      }
    }
  }

  const entry = { lut, key: parsed.key, count: k };
  _OKLAB_LUT32_CACHE.set(parsed.key, entry);
  while (_OKLAB_LUT32_CACHE.size > _OKLAB_LUT32_CACHE_MAX) {
    const oldest = _OKLAB_LUT32_CACHE.keys().next().value;
    if (oldest === undefined) break;
    _OKLAB_LUT32_CACHE.delete(oldest);
  }
  return entry;
}

/**
 * Look up a single RGB pixel in a 32×32×32 LUT built by `buildOklabPaletteLut32`.
 * @param {Uint8Array} lut
 * @param {number} r
 * @param {number} g
 * @param {number} b
 * @returns {[number, number, number]}
 */
export function applyPaletteLut32Pixel(lut, r, g, b) {
  const ri = r > 255 ? 255 : r < 0 ? 0 : Math.round(r);
  const gi = g > 255 ? 255 : g < 0 ? 0 : Math.round(g);
  const bi = b > 255 ? 255 : b < 0 ? 0 : Math.round(b);
  const idx = (((ri >> 3) << 10) | ((gi >> 3) << 5) | (bi >> 3)) * 3;
  return [lut[idx], lut[idx + 1], lut[idx + 2]];
}

// ---------------------------------------------------------------------------
// 1. Easing & Re-stack (Construction / Demolition) Helpers
// ---------------------------------------------------------------------------

/**
 * Cubic ease-out curve mapping `[0, 1] -> [0, 1]`.
 * @param {number} t
 * @returns {number}
 */
export function easeOutCubic(t) {
  const u = Math.max(0, Math.min(1, Number.isFinite(t) ? t : 0));
  const inv = 1 - u;
  return 1 - inv * inv * inv;
}

/**
 * Cubic ease-in-out curve mapping `[0, 1] -> [0, 1]`.
 * @param {number} t
 * @returns {number}
 */
export function easeInOutCubic(t) {
  const u = Math.max(0, Math.min(1, Number.isFinite(t) ? t : 0));
  if (u < 0.5) {
    return 4 * u * u * u;
  }
  const f = -2 * u + 2;
  return 1 - (f * f * f) / 2;
}

/**
 * Compute Re-stack vertical slice spacing and visible slice ceiling for RTS
 * construction ("build": 0 -> 1) or demolition ("demolish": 1 -> 0).
 *
 * @param {number} progress Normalized progress in [0, 1]
 * @param {object} [options]
 * @param {"build"|"demolish"} [options.mode="build"]
 * @param {boolean} [options.progressiveReveal=false]
 * @param {number} [options.totalSlices=36]
 * @returns {{ spacing: number, visibleSlices: number }}
 */
export function computeRestackState(
  progress,
  { mode = "build", progressiveReveal = false, totalSlices = 36 } = {}
) {
  const p = Math.max(0, Math.min(1, Number.isFinite(progress) ? progress : 0));
  const total = Math.max(1, Math.round(Number(totalSlices) || 36));
  const isDemolish = String(mode || "build").toLowerCase() === "demolish";

  let spacing = isDemolish ? 1 - easeInOutCubic(p) : easeOutCubic(p);
  if (spacing <= 1e-12) spacing = 0;
  else if (spacing >= 1 - 1e-12) spacing = 1;

  let visibleSlices = total;
  if (progressiveReveal) {
    visibleSlices = Math.max(1, Math.min(total, Math.ceil(spacing * total)));
  }

  return { spacing, visibleSlices };
}

// ---------------------------------------------------------------------------
// 2. Post-Stack Pixel-Exact Silhouette Outline (Browser ImageData + Node-safe)
// ---------------------------------------------------------------------------

/**
 * Parse an RGBA color specified as `[r,g,b,a]`, `[r,g,b]`, preset key, or `#rrggbb`.
 * @param {number[]|string|null|undefined} color
 * @returns {number[]|null}
 */
function parseRgbaColor(color) {
  if (color == null) return null;
  if (typeof color === "string") {
    const key = color.trim().toLowerCase();
    if (key in OUTLINE_PRESETS) return OUTLINE_PRESETS[key];
    const hex = key.replace(/^#/, "");
    if (/^[0-9a-f]{3}$/i.test(hex)) {
      const h6 = hex[0] + hex[0] + hex[1] + hex[1] + hex[2] + hex[2];
      return [
        parseInt(h6.slice(0, 2), 16),
        parseInt(h6.slice(2, 4), 16),
        parseInt(h6.slice(4, 6), 16),
        255,
      ];
    }
    if (/^[0-9a-f]{6}$/i.test(hex)) {
      return [
        parseInt(hex.slice(0, 2), 16),
        parseInt(hex.slice(2, 4), 16),
        parseInt(hex.slice(4, 6), 16),
        255,
      ];
    }
    if (/^[0-9a-f]{8}$/i.test(hex)) {
      return [
        parseInt(hex.slice(0, 2), 16),
        parseInt(hex.slice(2, 4), 16),
        parseInt(hex.slice(4, 6), 16),
        parseInt(hex.slice(6, 8), 16),
      ];
    }
    return OUTLINE_PRESETS.dark;
  }
  if (Array.isArray(color) || ArrayBuffer.isView(color)) {
    const r = Math.max(0, Math.min(255, Math.round(Number(color[0]) || 0)));
    const g = Math.max(0, Math.min(255, Math.round(Number(color[1]) || 0)));
    const b = Math.max(0, Math.min(255, Math.round(Number(color[2]) || 0)));
    const a =
      color.length >= 4
        ? Math.max(0, Math.min(255, Math.round(Number(color[3]))))
        : 255;
    return [r, g, b, a];
  }
  return OUTLINE_PRESETS.dark;
}

/**
 * Pure pixel post-process applying a crisp 1px silhouette outline directly onto
 * an `ImageData` (or plain Node `{ width, height, data }` buffer).
 *
 * Strictly writes ONLY to transparent pixels (`alpha === 0`) that neighbor an
 * opaque pixel (`alpha >= 128`). Never alters interior or semi-transparent pixels.
 *
 * @param {{ width: number, height: number, data: Uint8ClampedArray|Uint8Array|number[] }} imageData
 * @param {"off"|"4n"|"8n"} [mode="4n"]
 * @param {number[]|string} [color=[11, 14, 20, 255]]
 * @returns {typeof imageData}
 */
export function applySilhouetteOutline(
  imageData,
  mode = "4n",
  color = [11, 14, 20, 255]
) {
  if (!imageData || !imageData.data) return imageData;
  const effMode = String(mode || "off").toLowerCase();
  if (effMode !== "4n" && effMode !== "8n") return imageData;

  const rgba = parseRgbaColor(color);
  if (!rgba) return imageData;

  const w = Math.max(0, Math.floor(imageData.width || 0));
  const h = Math.max(0, Math.floor(imageData.height || 0));
  const data = imageData.data;
  if (w === 0 || h === 0 || data.length < w * h * 4) return imageData;

  const pixelCount = w * h;
  const opaque = new Uint8Array(pixelCount);
  let anyOpaque = false;

  for (let i = 0; i < pixelCount; i++) {
    if (data[i * 4 + 3] >= 128) {
      opaque[i] = 1;
      anyOpaque = true;
    }
  }
  if (!anyOpaque) return imageData;

  const [cr, cg, cb, ca] = rgba;
  const use8 = effMode === "8n";

  for (let y = 0; y < h; y++) {
    const rowOff = y * w;
    const hasUp = y > 0;
    const hasDn = y + 1 < h;

    for (let x = 0; x < w; x++) {
      const idx = rowOff + x;
      const off = idx * 4;
      if (data[off + 3] !== 0) continue;

      const hasL = x > 0;
      const hasR = x + 1 < w;

      let hit =
        (hasL && opaque[idx - 1]) ||
        (hasR && opaque[idx + 1]) ||
        (hasUp && opaque[idx - w]) ||
        (hasDn && opaque[idx + w]);

      if (!hit && use8) {
        hit =
          (hasL && hasUp && opaque[idx - w - 1]) ||
          (hasR && hasUp && opaque[idx - w + 1]) ||
          (hasL && hasDn && opaque[idx + w - 1]) ||
          (hasR && hasDn && opaque[idx + w + 1]);
      }

      if (hit) {
        data[off] = cr;
        data[off + 1] = cg;
        data[off + 2] = cb;
        data[off + 3] = ca;
      }
    }
  }

  return imageData;
}

// ---------------------------------------------------------------------------
// 3. Hybrid RTS Depth Sorter (Fast pos.y + Exact Isometric Footprint Topo Sort)
// ---------------------------------------------------------------------------

/**
 * Evaluate exact vertical depth interval `[minY, maxY]` of a convex 4-gon in
 * camera space at horizontal screen coordinate `qx`.
 * @param {Array<{x:number, y:number}>} corners
 * @param {number} qx
 * @returns {{ minY: number, maxY: number } | null}
 */
function verticalSpanAtX(corners, qx) {
  let minY = Infinity;
  let maxY = -Infinity;
  const n = corners.length;

  for (let i = 0; i < n; i++) {
    const a = corners[i];
    const b = corners[(i + 1) % n];
    const loX = a.x < b.x ? a.x : b.x;
    const hiX = a.x < b.x ? b.x : a.x;
    if (qx < loX - 1e-9 || qx > hiX + 1e-9) continue;

    const dx = b.x - a.x;
    if (Math.abs(dx) < 1e-9) {
      if (a.y < minY) minY = a.y;
      if (a.y > maxY) maxY = a.y;
      if (b.y < minY) minY = b.y;
      if (b.y > maxY) maxY = b.y;
    } else {
      const t = Math.max(0, Math.min(1, (qx - a.x) / dx));
      const y = a.y + t * (b.y - a.y);
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }

  return minY <= maxY ? { minY, maxY } : null;
}

/**
 * Determine strict back-to-front depth order between two oriented rectangular
 * footprints whose camera-X projections overlap.
 *
 * Returns:
 *  -1 if `a` lies strictly behind `b` (`a` must draw before `b`)
 *  +1 if `b` lies strictly behind `a` (`b` must draw before `a`)
 *   0 if the two footprints overlap in ground space (caller falls back to midpoint depth)
 */
function compareCameraFootprints(a, b) {
  const overlapMin = a.minX > b.minX ? a.minX : b.minX;
  const overlapMax = a.maxX < b.maxX ? a.maxX : b.maxX;
  if (overlapMax <= overlapMin + EPS) return 0;

  // Fast vertical AABB separation check
  if (a.maxY <= b.minY + EPS) return -1;
  if (b.maxY <= a.minY + EPS) return 1;

  // Collect piecewise-linear breakpoints of both convex envelopes inside (overlapMin, overlapMax)
  const xs = [overlapMin, overlapMax];
  for (let i = 0; i < 4; i++) {
    const ax = a.corners[i].x;
    if (ax > overlapMin + EPS && ax < overlapMax - EPS) xs.push(ax);
    const bx = b.corners[i].x;
    if (bx > overlapMin + EPS && bx < overlapMax - EPS) xs.push(bx);
  }
  xs.sort((u, v) => u - v);

  // Deduplicate close x breakpoints
  const uniq = [xs[0]];
  for (let i = 1; i < xs.length; i++) {
    if (xs[i] - uniq[uniq.length - 1] > 1e-5) {
      uniq.push(xs[i]);
    }
  }

  let aStrictlyBehind = true;
  let bStrictlyBehind = true;
  let sampled = false;
  const tol = 1e-3;

  // On each open sub-interval (uniq[k], uniq[k+1]), upper and lower envelopes are affine,
  // so sampling near both ends and the midpoint certifies strict separation everywhere on the interval.
  for (let k = 0; k < uniq.length - 1; k++) {
    const x0 = uniq[k];
    const x1 = uniq[k + 1];
    const span = x1 - x0;
    if (span <= 1e-6) continue;

    const probes = [x0 + span * 0.05, x0 + span * 0.5, x1 - span * 0.05];
    for (let p = 0; p < probes.length; p++) {
      const qx = probes[p];
      const sa = verticalSpanAtX(a.corners, qx);
      const sb = verticalSpanAtX(b.corners, qx);
      if (!sa || !sb) continue;
      sampled = true;

      if (sa.maxY > sb.minY + tol) aStrictlyBehind = false;
      if (sb.maxY > sa.minY + tol) bStrictlyBehind = false;
    }
  }

  if (!sampled) return 0;
  if (aStrictlyBehind && !bStrictlyBehind) return -1;
  if (bStrictlyBehind && !aStrictlyBehind) return 1;
  return 0;
}

/**
 * Min-heap helper keyed by node `(screenY, screenX, idx)` for deterministic Kahn's sort.
 */
class DepthMinHeap {
  constructor(nodes) {
    this._nodes = nodes;
    this._heap = [];
  }

  get size() {
    return this._heap.length;
  }

  _less(i, j) {
    const a = this._nodes[this._heap[i]];
    const b = this._nodes[this._heap[j]];
    if (a.screenY !== b.screenY) return a.screenY < b.screenY;
    if (a.screenX !== b.screenX) return a.screenX < b.screenX;
    return a.idx < b.idx;
  }

  push(val) {
    const h = this._heap;
    h.push(val);
    let i = h.length - 1;
    while (i > 0) {
      const p = (i - 1) >> 1;
      if (!this._less(i, p)) break;
      const tmp = h[i];
      h[i] = h[p];
      h[p] = tmp;
      i = p;
    }
  }

  pop() {
    const h = this._heap;
    if (h.length === 0) return -1;
    const top = h[0];
    const last = h.pop();
    if (h.length > 0) {
      h[0] = last;
      let i = 0;
      const n = h.length;
      while (true) {
        const l = i * 2 + 1;
        const r = l + 1;
        let smallest = i;
        if (l < n && this._less(l, smallest)) smallest = l;
        if (r < n && this._less(r, smallest)) smallest = r;
        if (smallest === i) break;
        const tmp = h[i];
        h[i] = h[smallest];
        h[smallest] = tmp;
        i = smallest;
      }
    }
    return top;
  }
}

/**
 * Hybrid RTS Depth Sorter returning a new array ordered back-to-front for drawing.
 *
 * - Fast Path: When no entity has a rectangular footprint (`is_rectangular`,
 *   `recommended_sort === "iso_footprint"`, or footprint aspect >= 1.25), sorts
 *   directly by ascending rotated `screenY = x * sin(yaw) + y * cos(yaw)`.
 * - Hybrid Isometric Footprint Path: Transforms each entity's oriented footprint
 *   `[-fw/2..+fw/2] x [-fd/2..+fd/2]` around `(x, y)` into camera space, resolves
 *   exact front/behind constraints for horizontally overlapping pairs, and runs
 *   deterministic Kahn's topological sort with a `screenY` min-heap (and graceful
 *   `screenY` cycle breaking).
 *
 * @template T
 * @param {T[]} entities
 * @param {number} [cameraYawRad=0]
 * @returns {T[]}
 */
export function sortRenderables(entities, cameraYawRad = 0) {
  if (!Array.isArray(entities) || entities.length <= 1) {
    return Array.isArray(entities) ? entities.slice() : [];
  }

  const yaw = Number.isFinite(cameraYawRad) ? cameraYawRad : 0;
  const cosY = Math.cos(yaw);
  const sinY = Math.sin(yaw);
  const n = entities.length;

  let hasRectangular = false;
  const nodes = new Array(n);

  for (let i = 0; i < n; i++) {
    const e = entities[i];
    const x = Number(e?.x ?? e?.pos?.[0] ?? 0) || 0;
    const y = Number(e?.y ?? e?.pos?.[1] ?? 0) || 0;
    const fp =
      e?.footprint ||
      e?.sorting?.footprint_xy ||
      e?.asset?.sorting?.footprint_xy ||
      e?.asset?.workingSize ||
      [64, 64];
    const fw = Math.max(1, Number(fp[0]) || 64);
    const fd = Math.max(1, Number(fp[1]) || 64);
    const aspect = Math.max(fw, fd) / Math.max(1, Math.min(fw, fd));

    const sorting = e?.sorting || e?.asset?.sorting || null;
    const isRect = Boolean(
      sorting?.is_rectangular ||
        sorting?.recommended_sort === "iso_footprint" ||
        aspect >= 1.25
    );
    if (isRect) hasRectangular = true;

    const screenX = x * cosY - y * sinY;
    const screenY = x * sinY + y * cosY;

    nodes[i] = {
      idx: i,
      entity: e,
      x,
      y,
      fw,
      fd,
      angle: Number(e?.angle ?? e?.rotation ?? 0) || 0,
      screenX,
      screenY,
      minX: screenX,
      maxX: screenX,
      minY: screenY,
      maxY: screenY,
      corners: null,
    };
  }

  // Fast Path: purely square / compact units & buildings -> classic pos.y sort
  if (!hasRectangular) {
    nodes.sort(
      (a, b) =>
        a.screenY - b.screenY || a.screenX - b.screenX || a.idx - b.idx
    );
    return nodes.map((nd) => nd.entity);
  }

  // Hybrid Isometric Footprint Topological Sort Path
  for (let i = 0; i < n; i++) {
    const nd = nodes[i];
    const hw = nd.fw * 0.5;
    const hd = nd.fd * 0.5;
    const cosE = nd.angle ? Math.cos(nd.angle) : 1;
    const sinE = nd.angle ? Math.sin(nd.angle) : 0;

    // 4 local rectangle corners in CCW order
    const lx = [-hw, hw, hw, -hw];
    const ly = [-hd, -hd, hd, hd];
    const corners = new Array(4);
    let minX = Infinity;
    let maxX = -Infinity;
    let minY = Infinity;
    let maxY = -Infinity;

    for (let c = 0; c < 4; c++) {
      const wx = nd.x + lx[c] * cosE - ly[c] * sinE;
      const wy = nd.y + lx[c] * sinE + ly[c] * cosE;
      const cx = wx * cosY - wy * sinY;
      const cy = wx * sinY + wy * cosY;
      corners[c] = { x: cx, y: cy };
      if (cx < minX) minX = cx;
      if (cx > maxX) maxX = cx;
      if (cy < minY) minY = cy;
      if (cy > maxY) maxY = cy;
    }

    nd.corners = corners;
    nd.minX = minX;
    nd.maxX = maxX;
    nd.minY = minY;
    nd.maxY = maxY;
  }

  const adj = Array.from({ length: n }, () => []);
  const inDeg = new Int32Array(n);

  for (let i = 0; i < n; i++) {
    const a = nodes[i];
    for (let j = i + 1; j < n; j++) {
      const b = nodes[j];
      // Skip non-overlapping horizontal screen intervals
      if (a.maxX <= b.minX + EPS || b.maxX <= a.minX + EPS) continue;

      let cmp = compareCameraFootprints(a, b);
      if (cmp === 0) {
        // Overlapping footprints: fall back to rotated midpoint depth
        if (Math.abs(a.screenY - b.screenY) > EPS) {
          cmp = a.screenY < b.screenY ? -1 : 1;
        }
      }

      if (cmp < 0) {
        adj[i].push(j);
        inDeg[j]++;
      } else if (cmp > 0) {
        adj[j].push(i);
        inDeg[i]++;
      }
    }
  }

  const heap = new DepthMinHeap(nodes);
  const placed = new Uint8Array(n);
  const ordered = new Array(n);
  let outIdx = 0;

  for (let i = 0; i < n; i++) {
    if (inDeg[i] === 0) heap.push(i);
  }

  while (outIdx < n) {
    if (heap.size === 0) {
      // Gracefully break any cycle by smallest screenY (deterministic tie-break)
      let best = -1;
      for (let i = 0; i < n; i++) {
        if (placed[i]) continue;
        if (best === -1) {
          best = i;
        } else {
          const cur = nodes[i];
          const prev = nodes[best];
          if (
            cur.screenY < prev.screenY - EPS ||
            (Math.abs(cur.screenY - prev.screenY) <= EPS &&
              (inDeg[i] < inDeg[best] ||
                (inDeg[i] === inDeg[best] && cur.idx < prev.idx)))
          ) {
            best = i;
          }
        }
      }
      if (best === -1) break;
      heap.push(best);
    }

    const u = heap.pop();
    if (u < 0 || placed[u]) continue;
    placed[u] = 1;
    ordered[outIdx++] = nodes[u].entity;

    const neighbors = adj[u];
    for (let k = 0; k < neighbors.length; k++) {
      const v = neighbors[k];
      if (placed[v]) continue;
      inDeg[v]--;
      if (inDeg[v] <= 0) {
        heap.push(v);
      }
    }
  }

  return ordered;
}

// ---------------------------------------------------------------------------
// 3b. v2.5 Motion, Parent-Child Hierarchy & Local-Anchor Depth Sort Helpers
// ---------------------------------------------------------------------------

const LEGACY_MOTION_DEFAULTS = Object.freeze({
  static: { mode: "static", axis: "z", direction: 1, speed_deg_s: 0, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
  turret: { mode: "sweep", axis: "z", direction: 1, speed_deg_s: 83, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
  rotor: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 470, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
  radar: { mode: "spin", axis: "z", direction: 1, speed_deg_s: 106, sweep_deg: 60, frame_count: 1, symmetry_period: 360 },
});

/**
 * Normalize a v2.5 `motion` object (with fallback to legacy `motion_type`).
 */
export function normalizeMotionSpec(motion, legacyMotionType = "static") {
  const legacyKey = String(legacyMotionType || "static").trim().toLowerCase();
  const base = LEGACY_MOTION_DEFAULTS[legacyKey] || LEGACY_MOTION_DEFAULTS.static;
  if (!motion || typeof motion !== "object") {
    return { ...base };
  }
  const modeRaw = String(motion.mode ?? base.mode).trim().toLowerCase();
  const mode =
    modeRaw === "static" ||
    modeRaw === "spin" ||
    modeRaw === "sweep" ||
    modeRaw === "scan_pause" ||
    modeRaw === "piston"
      ? modeRaw
      : base.mode;
  const axisRaw = String(motion.axis ?? base.axis).trim().toLowerCase();
  const axis = axisRaw === "z" || axisRaw === "x" || axisRaw === "y" ? axisRaw : base.axis;
  const dirNum = Number(motion.direction ?? base.direction);
  const direction = Number.isFinite(dirNum) && dirNum < 0 ? -1 : 1;
  const speedNum = Number(motion.speed_deg_s ?? base.speed_deg_s);
  const speed_deg_s = Number.isFinite(speedNum) ? speedNum : base.speed_deg_s;
  const sweepNum = Number(motion.sweep_deg ?? base.sweep_deg);
  const sweep_deg = Number.isFinite(sweepNum) ? sweepNum : base.sweep_deg;
  const fcNum = Number(motion.frame_count ?? base.frame_count);
  const frame_count = Number.isFinite(fcNum) ? Math.max(1, Math.round(fcNum)) : base.frame_count;
  const symNum = Number(motion.symmetry_period ?? base.symmetry_period);
  const symmetry_period = symNum === 90 || symNum === 180 || symNum === 360 ? symNum : 360;
  const out = { mode, axis, direction, speed_deg_s, sweep_deg, frame_count, symmetry_period };
  if (mode === "scan_pause") {
    const rawPause = motion.pause_sec;
    const pNum =
      rawPause === undefined || rawPause === null || rawPause === "" || typeof rawPause === "boolean"
        ? 0.6
        : Number(rawPause);
    out.pause_sec = Number.isFinite(pNum) ? Math.max(0.0, Math.min(30.0, pNum)) : 0.6;
  } else if (mode === "piston") {
    const rawStroke = motion.stroke_px;
    const sNum =
      rawStroke === undefined || rawStroke === null || rawStroke === "" || typeof rawStroke === "boolean"
        ? 4.0
        : Number(rawStroke);
    out.stroke_px = Number.isFinite(sNum) ? Math.max(0.0, Math.min(64.0, sNum)) : 4.0;
  }
  return out;
}

function computeFrameIdxFromDeg(angleDeg, symmetryPeriod, frameCount) {
  const fc = Math.max(1, Number(frameCount) || 1);
  if (fc <= 1) return 0;
  const sym = symmetryPeriod === 90 || symmetryPeriod === 180 ? symmetryPeriod : 360;
  const wrapped = ((angleDeg % sym) + sym) % sym;
  return Math.floor((wrapped / sym) * fc) % fc;
}

function quantizeXYAngleRad(angleDeg, symmetryPeriod, frameCount) {
  const fc = Math.max(1, Number(frameCount) || 1);
  const sym = symmetryPeriod === 90 || symmetryPeriod === 180 ? symmetryPeriod : 360;
  const stepDeg = sym / fc;
  const full360 = ((angleDeg % 360) + 360) % 360;
  const snappedDeg = Math.floor(full360 / stepDeg) * stepDeg;
  return (snappedDeg * Math.PI) / 180;
}

/**
 * Evaluate a part's motion at a given time or explicit angle overrides.
 * Returns `{ yawRad, frameIdx, xyAxis, xyAngleRad }`.
 */
export function evaluatePartMotion(part, opts = {}) {
  const motion = part?.motion || normalizeMotionSpec(null, part?.motionType || part?.motion_type || "static");
  const frameCount = Math.max(1, Number(part?.frameCount ?? part?.frame_count ?? motion.frame_count ?? 1) || 1);
  const isXY = motion.axis === "x" || motion.axis === "y";

  if (opts.partAngles && part?.id in opts.partAngles) {
    const angRad = Number(opts.partAngles[part.id]) || 0;
    if (isXY) {
      const angleDeg = (angRad * 180) / Math.PI;
      return {
        yawRad: 0,
        frameIdx: computeFrameIdxFromDeg(angleDeg, motion.symmetry_period, frameCount),
        xyAxis: motion.axis,
        xyAngleRad: quantizeXYAngleRad(angleDeg, motion.symmetry_period, frameCount),
      };
    }
    return { yawRad: angRad, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
  }

  if (opts.timeSec !== undefined || opts.animTime !== undefined) {
    if (motion.mode === "static") {
      return { yawRad: 0, frameIdx: 0, xyAxis: isXY ? motion.axis : null, xyAngleRad: 0 };
    }
    const t = Number(opts.timeSec ?? opts.animTime) || 0;
    const autoAnim = opts.autoAnim !== false;
    const manualDeg =
      opts.turretAngleDeg !== undefined
        ? Number(opts.turretAngleDeg) || 0
        : ((Number(opts.turretAngle) || 0) * 180) / Math.PI;
    const manualRad = (manualDeg * Math.PI) / 180;
    const dir = motion.direction < 0 ? -1 : 1;
    const speedDegS = Number(motion.speed_deg_s) || 0;
    const sweepDeg = Number(motion.sweep_deg) || 60;
    const speedRad = (speedDegS * Math.PI) / 180;
    const sweepRad = (sweepDeg * Math.PI) / 180;
    const omega = speedRad / Math.max(0.15, sweepRad);

    if (motion.mode === "piston") {
      const rawStroke = motion.stroke_px;
      const strokeNum = rawStroke === undefined || rawStroke === null || rawStroke === "" || typeof rawStroke === "boolean" ? 4.0 : Number(rawStroke);
      const strokePx = Number.isFinite(strokeNum) ? Math.max(0.0, Math.min(64.0, strokeNum)) : 4.0;
      const zOffsetPx = autoAnim ? dir * Math.sin(t * speedRad) * strokePx : 0.0;
      return {
        yawRad: 0,
        frameIdx: 0,
        xyAxis: isXY ? motion.axis : null,
        xyAngleRad: 0,
        zOffsetPx,
      };
    }

    if (motion.mode === "scan_pause") {
      let spDeg = manualDeg;
      if (autoAnim) {
        const halfSw = Math.abs(sweepDeg);
        const swDur = Math.max(0.05, (2.0 * halfSw) / Math.max(1.0, Math.abs(speedDegS)));
        const rawPause = motion.pause_sec;
        const pauseNum = rawPause === undefined || rawPause === null || rawPause === "" || typeof rawPause === "boolean" ? 0.6 : Number(rawPause);
        const pauseDur = Number.isFinite(pauseNum) ? Math.max(0.0, Math.min(30.0, pauseNum)) : 0.6;
        const halfCyc = swDur + pauseDur;
        const fullCyc = Math.max(0.05, 2.0 * halfCyc);
        const tc = _motionFposmod(t, fullCyc);
        let localSw = 0.0;
        if (tc < swDur) {
          const e = 0.5 - 0.5 * Math.cos(Math.PI * (tc / swDur));
          localSw = -halfSw + 2.0 * halfSw * e;
        } else if (tc < halfCyc) {
          localSw = halfSw;
        } else if (tc < halfCyc + swDur) {
          const e = 0.5 - 0.5 * Math.cos(Math.PI * ((tc - halfCyc) / swDur));
          localSw = halfSw - 2.0 * halfSw * e;
        } else {
          localSw = -halfSw;
        }
        spDeg = manualDeg + dir * localSw;
      }
      if (isXY) {
        return {
          yawRad: 0,
          frameIdx: computeFrameIdxFromDeg(spDeg, motion.symmetry_period, frameCount),
          xyAxis: motion.axis,
          xyAngleRad: quantizeXYAngleRad(spDeg, motion.symmetry_period, frameCount),
        };
      }
      return { yawRad: (spDeg * Math.PI) / 180, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
    }

    if (isXY) {
      let angleDeg = manualDeg;
      if (motion.mode === "spin") {
        angleDeg = autoAnim ? dir * speedDegS * t : manualDeg;
      } else if (motion.mode === "sweep") {
        angleDeg = autoAnim ? manualDeg + dir * Math.sin(t * omega) * sweepDeg : manualDeg;
      }
      return {
        yawRad: 0,
        frameIdx: computeFrameIdxFromDeg(angleDeg, motion.symmetry_period, frameCount),
        xyAxis: motion.axis,
        xyAngleRad: quantizeXYAngleRad(angleDeg, motion.symmetry_period, frameCount),
      };
    }

    let yawRad = 0;
    if (motion.mode === "spin") {
      yawRad = autoAnim ? dir * speedRad * t : manualRad;
    } else if (motion.mode === "sweep") {
      yawRad = autoAnim ? manualRad + dir * Math.sin(t * omega) * sweepRad : manualRad;
    }
    return { yawRad, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
  }

  // Legacy caller fallback using turretAngle / rotorAngle / radarAngle
  const mt = String(part?.motionType || part?.motion_type || "static").toLowerCase();
  if (motion.mode === "static" && mt === "static") {
    return { yawRad: 0, frameIdx: 0, xyAxis: isXY ? motion.axis : null, xyAngleRad: 0 };
  }
  if (motion.mode === "piston") {
    return { yawRad: 0, frameIdx: 0, xyAxis: isXY ? motion.axis : null, xyAngleRad: 0, zOffsetPx: 0 };
  }
  let fallbackRad = 0;
  if (mt === "rotor") fallbackRad = Number(opts.rotorAngle) || 0;
  else if (mt === "radar") fallbackRad = Number(opts.radarAngle) || 0;
  else if (mt === "turret") fallbackRad = Number(opts.turretAngle) || 0;
  else if (motion.mode === "spin") fallbackRad = Number(opts.rotorAngle) || 0;
  else if (motion.mode === "sweep") fallbackRad = Number(opts.turretAngle) || 0;

  if (isXY) {
    const angleDeg = (fallbackRad * 180) / Math.PI;
    return {
      yawRad: 0,
      frameIdx: computeFrameIdxFromDeg(angleDeg, motion.symmetry_period, frameCount),
      xyAxis: motion.axis,
      xyAngleRad: quantizeXYAngleRad(angleDeg, motion.symmetry_period, frameCount),
    };
  }
  return { yawRad: fallbackRad, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
}

// ---------------------------------------------------------------------------
// 3c. Stateless Per-Unit State & Recoil Evaluation
// ---------------------------------------------------------------------------

/**
 * Create an isolated per-unit runtime state for recoil & alternating fire.
 * @returns {{ recoilByPart: Record<string, object>, fireCursorByKey: Record<string, number> }}
 */
export function createUnitState() {
  return { recoilByPart: {}, fireCursorByKey: {} };
}

/**
 * Recoil curve over normalized time `u in [0, 1]`:
 *  - Crisp kick-out (`u < 0.16`): `1 - (1 - u/0.16)^2`
 *  - Smooth ease-out recovery (`u >= 0.16`): `1 - easeInOutCubic((u - 0.16) / 0.84)`
 */
export function evaluateRecoilCurve(u) {
  if (!Number.isFinite(u) || u <= 0 || u >= 1) return 0;
  if (u < 0.16) {
    const k = 1 - u / 0.16;
    return 1 - k * k;
  }
  return 1 - easeInOutCubic((u - 0.16) / 0.84);
}

/**
 * Advance all active recoil timers on `unitState` by `dtSec` seconds.
 * @param {object} unitState
 * @param {number} dtSec
 */
export function stepUnitState(unitState, dtSec) {
  if (!unitState || !unitState.recoilByPart) return unitState;
  const dtMs = Math.max(0, Number(dtSec) || 0) * 1000;
  for (const pid of Object.keys(unitState.recoilByPart)) {
    const rec = unitState.recoilByPart[pid];
    if (!rec) {
      delete unitState.recoilByPart[pid];
      continue;
    }
    rec.elapsedMs = (Number(rec.elapsedMs) || 0) + dtMs;
    const dur = Math.max(1, Number(rec.durationMs) || 180);
    if (rec.elapsedMs >= dur) {
      delete unitState.recoilByPart[pid];
    }
  }
  return unitState;
}

/**
 * Evaluate current horizontal recoil displacement for `partId` on `unitState`.
 * @param {string} partId
 * @param {object|null|undefined} unitState
 * @returns {{ offsetPx: number, aimYawRad: number }}
 */
export function evaluatePartRecoil(partId, unitState) {
  if (!unitState || !unitState.recoilByPart || !partId) {
    return { offsetPx: 0, aimYawRad: 0 };
  }
  const rec = unitState.recoilByPart[partId];
  if (!rec) return { offsetPx: 0, aimYawRad: 0 };
  const dur = Math.max(1, Number(rec.durationMs) || 180);
  const u = (Number(rec.elapsedMs) || 0) / dur;
  const offsetPx = (Number(rec.distancePx) || 0) * evaluateRecoilCurve(u);
  return { offsetPx, aimYawRad: Number(rec.aimYawRad) || 0 };
}

/**
 * Resolve top-down world transforms `(worldX, worldY, worldYaw, anchorWorldX, anchorWorldY)`
 * across arbitrary parent-child nesting depths (cycle-safe), with optional
 * per-part local override callback `getLocal(part)` and per-unit horizontal recoil.
 * Supports both runtime camelCase and studio snake_case part fields.
 */
export function resolvePartHierarchyTransforms(
  parts,
  evalMotionFn = () => ({ yawRad: 0, frameIdx: 0 }),
  opts = {}
) {
  const { unitState = null, recoilScale = 1.0, getLocal = null } = opts || {};
  const hasGetLocal = typeof getLocal === "function";
  const byId = new Map();
  for (const p of parts || []) {
    byId.set(p.id, p);
  }
  const resolved = new Map();
  const visiting = new Set();

  const resolveOne = (partId) => {
    if (resolved.has(partId)) return resolved.get(partId);
    const part = byId.get(partId);
    if (!part) return null;

    const loc = hasGetLocal ? getLocal(part) || {} : null;
    const baseZOffset = Number(part.zOffset ?? part.z_offset ?? 0) || 0;
    const effZOffset =
      loc && loc.zOffset !== undefined
        ? Number(loc.zOffset) || 0
        : loc && loc.dz !== undefined
          ? baseZOffset + Math.round(Number(loc.dz) || 0)
          : baseZOffset;
    const scaleRatio =
      loc && loc.scaleRatio !== undefined
        ? Math.max(0.05, Number(loc.scaleRatio) || 1)
        : 1;
    const slicesPerFrame = Math.max(
      1,
      Number(part.slicesPerFrame ?? part.slices_per_frame ?? part.sliceCount ?? part.slice_count ?? 1)
    );

    if (visiting.has(partId)) {
      const fallback = {
        part,
        parentId: null,
        worldX: 0,
        worldY: 0,
        worldYaw: 0,
        anchorWorldX: 0,
        anchorWorldY: 0,
        effZOffset,
        frameIdx: 0,
        slicesPerFrame,
        xyAxis: null,
        xyAngleRad: 0,
        scaleRatio,
        localYaw: 0,
      };
      resolved.set(partId, fallback);
      return fallback;
    }

    visiting.add(partId);
    const rawParentId =
      loc && loc.parentId !== undefined
        ? loc.parentId
        : part.parentId !== undefined
          ? part.parentId
          : part.parent_id;
    const effParentId =
      rawParentId && rawParentId !== part.id && byId.has(rawParentId) ? rawParentId : null;

    let pWorldX = 0;
    let pWorldY = 0;
    let pYaw = 0;
    if (effParentId) {
      const pNode = resolveOne(effParentId);
      if (pNode) {
        pWorldX = pNode.worldX;
        pWorldY = pNode.worldY;
        pYaw = pNode.worldYaw;
      }
    }

    const attach = part.attachOffsetXY || part.attach_offset_xy || [0, 0];
    const lx = (Number(attach[0]) || 0) + (loc && loc.dx !== undefined ? Number(loc.dx) || 0 : 0);
    const ly = (Number(attach[1]) || 0) + (loc && loc.dy !== undefined ? Number(loc.dy) || 0 : 0);
    const anchor =
      loc && Array.isArray(loc.localAnchorXy)
        ? loc.localAnchorXy
        : loc && Array.isArray(loc.localAnchorXY)
          ? loc.localAnchorXY
          : part.localAnchorXY || part.local_anchor_xy || [0, 0];
    const anchorLx = Number(anchor[0]) || 0;
    const anchorLy = Number(anchor[1]) || 0;

    const cosP = Math.cos(pYaw);
    const sinP = Math.sin(pYaw);
    let worldX = pWorldX + lx * cosP - ly * sinP;
    let worldY = pWorldY + lx * sinP + ly * cosP;
    const anchorWorldX = pWorldX + anchorLx * cosP - anchorLy * sinP;
    const anchorWorldY = pWorldY + anchorLx * sinP + anchorLy * cosP;

    const baseYawDeg =
      (Number(part.baseYawDeg ?? part.base_yaw_deg ?? part.yaw_deg ?? 0) || 0) +
      (loc && loc.yawDeg !== undefined ? Number(loc.yawDeg) || 0 : 0);
    const baseYawRad = (baseYawDeg * Math.PI) / 180;
    const evalRes = evalMotionFn(part) || { yawRad: 0, frameIdx: 0, xyAxis: null, xyAngleRad: 0 };
    const pistonZOff =
      typeof evalRes.zOffsetPx === "number" && Number.isFinite(evalRes.zOffsetPx)
        ? evalRes.zOffsetPx
        : 0;
    const finalZOffset = effZOffset + pistonZOff;
    const motionYawRad = Number(evalRes.yawRad) || 0;
    const localYaw = baseYawRad + motionYawRad;
    const worldYaw = pYaw + localYaw;

    // Horizontal-only recoil applied along negative aim vector before child/socket inheritance
    const rec = evaluatePartRecoil(part.id, unitState);
    if (rec.offsetPx !== 0 && recoilScale !== 0) {
      const kick = rec.offsetPx * recoilScale;
      worldX += Math.sin(worldYaw + rec.aimYawRad) * kick;
      worldY -= Math.cos(worldYaw + rec.aimYawRad) * kick;
    }

    visiting.delete(partId);
    const node = {
      part,
      parentId: effParentId,
      worldX,
      worldY,
      worldYaw,
      anchorWorldX,
      anchorWorldY,
      effZOffset: finalZOffset,
      frameIdx: Number(evalRes.frameIdx) || 0,
      slicesPerFrame,
      xyAxis: evalRes.xyAxis || null,
      xyAngleRad: Number(evalRes.xyAngleRad) || 0,
      scaleRatio,
      localYaw,
    };
    resolved.set(partId, node);
    return node;
  };

  for (const p of parts || []) {
    resolveOne(p.id);
  }
  return resolved;
}

/**
 * Order `partCache` cleanly using ancestor-aware local-anchor lateral depth sorting.
 * Whenever `C` is a descendant of `P`, `C` draws AFTER `P` if `C.sortY >= C.anchorSortY`,
 * and BEFORE `P` if `C.sortY < C.anchorSortY`. Unrelated parts sort by `sortY`.
 */
export function sortPartCacheAncestorAware(entries, resolvedById) {
  const n = entries.length;
  if (n <= 1) return entries.slice();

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
        if (ej.sortY >= ej.anchorSortY - EPS) {
          adj[i].push(j);
          inDeg[j]++;
        } else {
          adj[j].push(i);
          inDeg[i]++;
        }
      } else if (isAncestor(ej.part.id, ei.part.id)) {
        if (ei.sortY >= ei.anchorSortY - EPS) {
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
        const aZ = Number(a.effZOffset ?? a.part?.zOffset ?? a.part?.z_offset ?? 0) || 0;
        const bZ = Number(b.effZOffset ?? b.part?.zOffset ?? b.part?.z_offset ?? 0) || 0;
        if (
          a.sortY < b.sortY - EPS ||
          (Math.abs(a.sortY - b.sortY) <= EPS &&
            (aZ < bZ || (aZ === bZ && i < best)))
        ) {
          best = i;
        }
      }
    }
    if (best === -1) {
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

// ---------------------------------------------------------------------------
// 4. Atlas Geometry & Asset Loaders (Browser)
// ---------------------------------------------------------------------------

function resolveAtlasCellGeometry(imgW, imgH, cols, rows, sw, sh, pad, atlasMeta = null) {
  const safeCols = Math.max(1, Number(cols) || 1);
  const safeRows = Math.max(1, Number(rows) || 1);
  const p = Math.max(0, Number(pad) || 0);

  if (
    atlasMeta &&
    Number.isFinite(atlasMeta.stride_x) &&
    Number.isFinite(atlasMeta.stride_y) &&
    atlasMeta.stride_x >= sw &&
    atlasMeta.stride_y >= sh
  ) {
    const sx = Number(atlasMeta.stride_x);
    const sy = Number(atlasMeta.stride_y);
    const expectedInnerW = safeCols * sw + Math.max(0, safeCols - 1) * p;
    const expectedOuterW = safeCols * sw + (safeCols + 1) * p;
    const originX = imgW === expectedOuterW && imgW !== expectedInnerW ? p : 0;
    const expectedInnerH = safeRows * sh + Math.max(0, safeRows - 1) * p;
    const expectedOuterH = safeRows * sh + (safeRows + 1) * p;
    const originY = imgH === expectedOuterH && imgH !== expectedInnerH ? p : 0;
    return { originX, originY, strideX: sx, strideY: sy };
  }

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
    } else {
      originX = Math.floor((imgW - sw) / 2);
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
    } else {
      originY = Math.floor((imgH - sh) / 2);
    }
  }

  return { originX, originY, strideX, strideY };
}

function loadImageElement(url) {
  return new Promise((resolve, reject) => {
    if (!url) {
      resolve(null);
      return;
    }
    if (typeof Image === "undefined") {
      reject(new Error("Image loading requires a browser DOM environment"));
      return;
    }
    const img = new Image();
    if (!String(url).startsWith("data:") && !String(url).startsWith("blob:")) {
      img.crossOrigin = "anonymous";
    }
    img.onload = () => resolve(img);
    img.onerror = (err) => reject(new Error(`Failed to load image: ${url} (${err?.type || "error"})`));
    img.src = url;
  });
}

function extractImageData(source) {
  if (!source || typeof document === "undefined") return null;
  const w = source.naturalWidth || source.width || 0;
  const h = source.naturalHeight || source.height || 0;
  if (w === 0 || h === 0) return null;
  const c = document.createElement("canvas");
  c.width = w;
  c.height = h;
  const ctx = c.getContext("2d", { willReadFrequently: true });
  ctx.drawImage(source, 0, 0);
  return ctx.getImageData(0, 0, w, h);
}

function buildDefaultSorting(workingSize, exportScale = 1.0, pivotOrigin = "center") {
  const fw = Math.max(1, Math.round((workingSize?.[0] || 64) * exportScale));
  const fd = Math.max(1, Math.round((workingSize?.[1] || 64) * exportScale));
  const aspect = Number((Math.max(fw, fd) / Math.max(1, Math.min(fw, fd))).toFixed(3));
  const isRect = aspect >= 1.25;
  let anchor = [Number((fw / 2).toFixed(3)), Number((fd / 2).toFixed(3))];
  if (pivotOrigin === "bottom-center") anchor = [Number((fw / 2).toFixed(3)), fd];
  else if (pivotOrigin === "top-left") anchor = [0, 0];

  return {
    base_anchor_xy: anchor,
    footprint_xy: [fw, fd],
    aspect_ratio: aspect,
    is_rectangular: isRect,
    recommended_sort: isRect ? "iso_footprint" : "pos_y",
    restack_default_duration_ms: 650,
    outline_mode_recommended: "post_stack_lowres_4n",
    outline_baked_in_slices: false,
  };
}

const VALID_SOCKET_KINDS = new Set(["muzzle", "exhaust", "light", "custom"]);
const VALID_DRAW_LAYERS = new Set(["auto", "front", "back"]);

function normalizeRecoilSpec(raw) {
  const r = raw && typeof raw === "object" ? raw : {};
  const rawDist = r.distance_px ?? r.distancePx ?? 6.0;
  const distNum = Number(rawDist);
  const rawDur = r.duration_ms ?? r.durationMs ?? 180;
  const durNum = Number(rawDur);
  const rawRpm = r.rpm ?? 120;
  const rpmNum = Number(rawRpm);
  const fm = String(r.fire_mode ?? r.fireMode ?? "alternate").trim().toLowerCase();
  return {
    enabled: Boolean(r.enabled),
    distancePx: Math.max(0, Math.min(64, Number.isFinite(distNum) ? distNum : 6.0)),
    durationMs: Math.max(40, Math.min(2000, Math.round(Number.isFinite(durNum) ? durNum : 180))),
    fireMode: fm === "simultaneous" ? "simultaneous" : "alternate",
    rpm: Math.max(10, Math.min(2400, Math.round(Number.isFinite(rpmNum) ? rpmNum : 120))),
  };
}

function normalizeSocketSpec(raw, index = 0) {
  const s = raw && typeof raw === "object" ? raw : {};
  const kindRaw = String(s.kind || "muzzle").trim().toLowerCase();
  const kind = VALID_SOCKET_KINDS.has(kindRaw) ? kindRaw : "muzzle";
  const dlRaw = String(s.draw_layer ?? s.drawLayer ?? "auto").trim().toLowerCase();
  const drawLayer = VALID_DRAW_LAYERS.has(dlRaw) ? dlRaw : "auto";
  const parentId = String(s.parent_id ?? s.parentId ?? "base_hull") || "base_hull";
  const rawOff = Array.isArray(s.offset_1x_px)
    ? s.offset_1x_px
    : Array.isArray(s.offset1xPx)
      ? s.offset1xPx
      : [0, 0];
  const offset1xPx = [Number(rawOff[0]) || 0, Number(rawOff[1]) || 0];
  const rawLocalOff = Array.isArray(s.local_offset_px)
    ? s.local_offset_px
    : Array.isArray(s.localOffsetPx)
      ? s.localOffsetPx
      : null;
  const localOffsetPx = rawLocalOff ? [Number(rawLocalOff[0]) || 0, Number(rawLocalOff[1]) || 0] : null;
  const z1xPx = Number(s.z_1x_px ?? s.z1xPx ?? 0) || 0;
  const localZPx =
    s.local_z_px != null || s.localZPx != null ? Number(s.local_z_px ?? s.localZPx) || 0 : null;
  const localZSlice =
    s.local_z_slice != null || s.localZSlice != null
      ? Number(s.local_z_slice ?? s.localZSlice) || 0
      : null;
  const zSlice =
    s.z_slice != null || s.zSlice != null ? Number(s.z_slice ?? s.zSlice) || 0 : null;
  const yawDeg = Number(s.yaw_deg ?? s.yawDeg ?? 0) || 0;
  const fireOrder = Math.round(Number(s.fire_order ?? s.fireOrder ?? index) || 0);
  const fireGroup = String(s.fire_group ?? s.fireGroup ?? "main") || "main";
  const id = String(s.id || `sock_${index}`);
  const name = String(s.name || id);
  const color = String(s.color || "#38e8ff");
  const out = {
    id,
    name,
    kind,
    parent_id: parentId,
    parentId,
    offset_1x_px: offset1xPx,
    offset1xPx,
    z_1x_px: z1xPx,
    z1xPx,
    yaw_deg: yawDeg,
    yawDeg,
    color,
    fire_group: fireGroup,
    fireGroup,
    fire_order: fireOrder,
    fireOrder,
    draw_layer: drawLayer,
    drawLayer,
  };
  if (localOffsetPx) {
    out.local_offset_px = localOffsetPx;
    out.localOffsetPx = localOffsetPx;
  }
  if (localZPx !== null) {
    out.local_z_px = localZPx;
    out.localZPx = localZPx;
  }
  if (localZSlice !== null) {
    out.local_z_slice = localZSlice;
    out.localZSlice = localZSlice;
  }
  if (zSlice !== null) {
    out.z_slice = zSlice;
    out.zSlice = zSlice;
  }
  return out;
}

/**
 * Normalize top-level asset metadata (`sockets`, `scaleUsed`, `exportScale`, etc.)
 * across `metadata.json`, live `/api/preview` payloads, and overrides.
 */
export function normalizeAssetMeta(meta = {}, overrides = {}) {
  const m = meta && typeof meta === "object" ? meta : {};
  const ov = overrides && typeof overrides === "object" ? overrides : {};
  const rawSockets = Array.isArray(ov.sockets)
    ? ov.sockets
    : Array.isArray(m.sockets)
      ? m.sockets
      : [];
  const sockets = rawSockets.map((s, idx) => normalizeSocketSpec(s, idx));
  const canonicalSize = m.canonical_size || [96, 96, 48];
  const workingSize = m.working_size || canonicalSize;
  const exportScale = Number(ov.exportScale ?? m.export_scale ?? m.exportScale ?? 1.0) || 1.0;
  const scaleUsed = Number(ov.scaleUsed ?? m.scale_used ?? m.scaleUsed ?? 1.0) || 1.0;
  const canonicalDz = Number(m.canonical_dz) > 0 ? Number(m.canonical_dz) : 0;
  const baseZScale = Number(m.z_scale ?? ov.zScale ?? 1.0) || 1.0;
  const rawPl = ov.paletteLock ?? m.palette_lock ?? m.paletteLock ?? null;
  let paletteLock = null;
  if (rawPl && typeof rawPl === "object") {
    paletteLock = {
      enabled: Boolean(rawPl.enabled),
      paletteId: rawPl.paletteId ?? rawPl.palette_id ?? null,
      colors: Array.isArray(rawPl.colors) ? rawPl.colors.slice() : [],
    };
  } else if (m.palette_lock_enabled !== undefined || Array.isArray(m.palette_lock_colors)) {
    paletteLock = {
      enabled: Boolean(m.palette_lock_enabled),
      paletteId: m.palette_lock_id ?? null,
      colors: Array.isArray(m.palette_lock_colors) ? m.palette_lock_colors.slice() : [],
    };
  }
  return {
    canonicalSize,
    workingSize,
    exportScale,
    scaleUsed,
    canonicalDz,
    baseZScale,
    sockets,
    paletteLock,
  };
}

export function sanitizeZRemapLut(rawLut, maxCells) {
  if (!Array.isArray(rawLut)) return null;
  const limit = Math.max(1, Math.floor(Number(maxCells) || 1));
  return rawLut.map((entry, idx) =>
    typeof entry === "number" && Number.isInteger(entry) && entry >= 0 && entry < limit
      ? entry
      : (idx < limit ? idx : 0)
  );
}

export function clampSliceIdx(part, rawIdx) {
  const maxCells = Math.max(1, Math.floor(Number(part?.gridCols) || 1) * Math.floor(Number(part?.gridRows) || 1));
  return typeof rawIdx === "number" && Number.isInteger(rawIdx) && rawIdx >= 0 && rawIdx < maxCells
    ? rawIdx
    : 0;
}

export function resolveRemappedSliceIdx(part, atlasSliceIdx) {
  const maxCells = Math.max(1, Math.floor(Number(part?.gridCols) || 1) * Math.floor(Number(part?.gridRows) || 1));
  const safeIdx = clampSliceIdx(part, atlasSliceIdx);
  const lut = part?.zRemapLut;
  if (
    Array.isArray(lut) &&
    typeof atlasSliceIdx === "number" &&
    Number.isInteger(atlasSliceIdx) &&
    atlasSliceIdx >= 0 &&
    atlasSliceIdx < lut.length
  ) {
    const mapped = lut[atlasSliceIdx];
    if (typeof mapped === "number" && Number.isInteger(mapped) && mapped >= 0 && mapped < maxCells) {
      return mapped;
    }
  }
  return safeIdx;
}

function createNormalizedPart(partSpec, images) {
  const { colorImg, normalImg, emissiveImg, teamImg } = images;
  const refImg = colorImg || normalImg || emissiveImg || teamImg;
  const sliceW = Number(partSpec.slice_w ?? partSpec.slice_size?.[0] ?? 64);
  const sliceH = Number(partSpec.slice_h ?? partSpec.slice_size?.[1] ?? 64);
  const imgW = refImg ? refImg.naturalWidth || refImg.width : sliceW;
  const imgH = refImg ? refImg.naturalHeight || refImg.height : sliceH;

  const atlas = partSpec.atlas || null;
  const zRemapLut = Array.isArray(atlas?.z_remap_lut) ? atlas.z_remap_lut : null;
  const gridCols = Math.max(1, Number(atlas?.cols ?? partSpec.grid_cols ?? 1));
  const gridRows = Math.max(1, Number(atlas?.rows ?? partSpec.grid_rows ?? 1));
  const safeZRemapLut = sanitizeZRemapLut(zRemapLut, gridCols * gridRows);
  const cellPad = Math.max(0, Number(atlas?.cell_padding ?? partSpec.cell_padding ?? 0));
  const geom = resolveAtlasCellGeometry(
    imgW,
    imgH,
    gridCols,
    gridRows,
    sliceW,
    sliceH,
    cellPad,
    atlas
  );

  const zOffset = Number(partSpec.z_offset ?? partSpec.z_start ?? 0);
  const sliceCount = Math.max(1, Number(partSpec.slice_count || 1));
  const frameCount = Math.max(1, Number(partSpec.frame_count ?? partSpec.motion?.frame_count ?? 1) || 1);
  const slicesPerFrame = Math.max(
    1,
    Number(partSpec.slices_per_frame || Math.floor(sliceCount / frameCount) || 1)
  );
  const motion = normalizeMotionSpec(partSpec.motion, partSpec.motion_type || "static");
  const rawParent = partSpec.parent_id;
  const idStr = String(partSpec.id || "base_hull");
  const parentId =
    rawParent === null || rawParent === ""
      ? null
      : rawParent !== undefined
        ? String(rawParent)
        : idStr === "base_hull"
          ? null
          : "base_hull";
  const localAnchorXY =
    Array.isArray(partSpec.local_anchor_xy) && partSpec.local_anchor_xy.length >= 2
      ? [Number(partSpec.local_anchor_xy[0]) || 0, Number(partSpec.local_anchor_xy[1]) || 0]
      : [0, 0];

  const rawGridSize = Array.isArray(partSpec.grid_size)
    ? partSpec.grid_size
    : Array.isArray(partSpec.gridSize)
      ? partSpec.gridSize
      : [0, 0];
  const gridSize = [Number(rawGridSize[0]) || 0, Number(rawGridSize[1]) || 0];

  const rawTightBox = Array.isArray(partSpec.tight_box_xy)
    ? partSpec.tight_box_xy
    : Array.isArray(partSpec.tightBoxXY)
      ? partSpec.tightBoxXY
      : null;
  const tightBoxXY =
    rawTightBox && rawTightBox.length >= 4
      ? [
          Number(rawTightBox[0]) || 0,
          Number(rawTightBox[1]) || 0,
          Number(rawTightBox[2]) || 0,
          Number(rawTightBox[3]) || 0,
        ]
      : [0, 0, sliceW, sliceH];

  const bakedLayerScale =
    Number(partSpec.baked_layer_scale ?? partSpec.bakedLayerScale ?? 1.0) || 1.0;

  const rawPivotZ = partSpec.pivot_z_local ?? partSpec.pivotZLocal;
  const pivotZLocal =
    rawPivotZ != null && Number.isFinite(Number(rawPivotZ))
      ? Number(rawPivotZ)
      : slicesPerFrame * 0.5;

  const zBaseLocal = Number(partSpec.z_base_local ?? partSpec.zBaseLocal ?? 0.0) || 0.0;
  const recoil = normalizeRecoilSpec(partSpec.recoil);

  return {
    id: idStr,
    name: String(partSpec.name || partSpec.id || "Base Hull"),
    motionType: String(partSpec.motion_type || "static"),
    parentId,
    localAnchorXY,
    baseYawDeg: Number(partSpec.base_yaw_deg ?? partSpec.yaw_deg ?? 0) || 0,
    motion,
    frameCount,
    slicesPerFrame,
    sourceKind: String(partSpec.source_kind || "cut_part"),
    sliceW,
    sliceH,
    sliceCount,
    zStart: Number(partSpec.z_start ?? zOffset),
    zEnd: Number(partSpec.z_end ?? zOffset + slicesPerFrame),
    zOffset,
    gridSize,
    tightBoxXY,
    bakedLayerScale,
    pivotZLocal,
    zBaseLocal,
    recoil,
    pivotXY: [
      Number(partSpec.pivot_xy?.[0] ?? sliceW * 0.5),
      Number(partSpec.pivot_xy?.[1] ?? sliceH * 0.5),
    ],
    attachOffsetXY: [
      Number(partSpec.attach_offset_xy?.[0] ?? 0),
      Number(partSpec.attach_offset_xy?.[1] ?? 0),
    ],
    gridCols,
    gridRows,
    zRemapLut: safeZRemapLut,
    cellPadding: cellPad,
    geom,
    colorImg: colorImg || null,
    normalImg: normalImg || null,
    emissiveImg: emissiveImg || null,
    teamImg: teamImg || null,
    _colorData: null,
    _normalData: null,
    _emissiveData: null,
    _teamData: null,
    _dataExtracted: false,
    _compCanvas: null,
    _compCtx: null,
    _compSig: null,
  };
}

/**
 * Fetch an exported VoxelStack `metadata.json` bundle, resolve relative image
 * paths (`color`, `normal`, `emissive`, `team_mask`) for every part, load all
 * `HTMLImageElement`s in parallel, and return a render-ready asset object.
 *
 * @param {string} metadataUrl
 * @returns {Promise<object>}
 */
export async function loadStackedAsset(metadataUrl) {
  const res = await fetch(metadataUrl);
  if (!res.ok) {
    throw new Error(`Failed to fetch metadata (${res.status}): ${metadataUrl}`);
  }
  const metadata = await res.json();
  const baseHref =
    typeof window !== "undefined" && window.location
      ? window.location.href
      : "http://localhost/";
  const resolvedMetaUrl = new URL(metadataUrl, baseHref);

  const resolveRel = (relPath) => {
    if (!relPath) return null;
    return new URL(relPath, resolvedMetaUrl).href;
  };

  const rawParts = Array.isArray(metadata.parts) ? metadata.parts : [];
  let maxZ = Math.max(1, Number(metadata.slice_count) || 1);

  const parts = await Promise.all(
    rawParts.map(async (p) => {
      const files = p.files || {};
      const [colorImg, normalImg, emissiveImg, teamImg] = await Promise.all([
        loadImageElement(resolveRel(files.color)),
        loadImageElement(resolveRel(files.normal)),
        loadImageElement(resolveRel(files.emissive)),
        loadImageElement(resolveRel(files.team_mask)),
      ]);
      const part = createNormalizedPart(p, {
        colorImg,
        normalImg,
        emissiveImg,
        teamImg,
      });
      maxZ = Math.max(maxZ, part.zOffset + part.slicesPerFrame);
      return part;
    })
  );

  const metaNorm = normalizeAssetMeta(metadata);
  const baseSliceCount = Math.max(1, Number(metadata.base_slice_count || metadata.slice_count || maxZ) || maxZ);
  const sorting =
    metadata.sorting ||
    buildDefaultSorting(metaNorm.workingSize, metaNorm.exportScale, metadata.pivot_origin || "center");

  return {
    id: String(metadata.asset_id || "stacked_asset"),
    name: String(metadata.asset_id || "Stacked Asset"),
    metadata,
    canonicalSize: metaNorm.canonicalSize,
    workingSize: metaNorm.workingSize,
    exportScale: metaNorm.exportScale,
    scaleUsed: metaNorm.scaleUsed,
    canonicalDz: metaNorm.canonicalDz,
    baseZScale: metaNorm.baseZScale,
    baseSliceCount,
    normalConvention: String(metadata.normal_convention || "opengl"),
    pivotOrigin: String(metadata.pivot_origin || "center"),
    sliceCount: maxZ,
    sorting,
    sockets: metaNorm.sockets,
    paletteLock: metaNorm.paletteLock,
    parts,
  };
}

/**
 * Convert a live Studio `/api/build-preview` JSON payload into the exact same
 * render-ready asset structure returned by `loadStackedAsset()`.
 *
 * @param {object} previewPayload
 * @param {object} [overrides]
 * @returns {Promise<object>}
 */
export async function loadStackedAssetFromPreview(previewPayload, overrides = {}) {
  const rawParts = Array.isArray(previewPayload?.parts) ? previewPayload.parts : [];
  let maxZ = Math.max(1, Number(previewPayload?.slice_count) || 0);

  const parts = await Promise.all(
    rawParts.map(async (p) => {
      const [colorImg, normalImg, emissiveImg, teamImg] = await Promise.all([
        loadImageElement(p.color_url),
        loadImageElement(p.normal_url),
        loadImageElement(p.emissive_url),
        loadImageElement(p.team_url),
      ]);
      const part = createNormalizedPart(p, {
        colorImg,
        normalImg,
        emissiveImg,
        teamImg,
      });
      maxZ = Math.max(maxZ, part.zOffset + part.slicesPerFrame);
      return part;
    })
  );

  const metaNorm = normalizeAssetMeta(previewPayload, overrides);
  const baseSliceCount = Math.max(
    1,
    Number(previewPayload.base_slice_count || previewPayload.slice_count || maxZ) || maxZ
  );
  const sorting =
    overrides.sorting ||
    previewPayload.sorting ||
    buildDefaultSorting(metaNorm.workingSize, metaNorm.exportScale, overrides.pivotOrigin || "center");

  return {
    id: String(overrides.id || previewPayload.asset_id || "preview_asset"),
    name: String(overrides.name || overrides.id || "Preview Asset"),
    metadata: previewPayload,
    canonicalSize: metaNorm.canonicalSize,
    workingSize: metaNorm.workingSize,
    exportScale: metaNorm.exportScale,
    scaleUsed: metaNorm.scaleUsed,
    canonicalDz: metaNorm.canonicalDz,
    baseZScale: metaNorm.baseZScale,
    baseSliceCount,
    normalConvention: String(overrides.normalConvention || "opengl"),
    pivotOrigin: String(overrides.pivotOrigin || "center"),
    sliceCount: maxZ,
    sorting,
    sockets: metaNorm.sockets,
    paletteLock: metaNorm.paletteLock,
    parts,
  };
}

/**
 * Load an exported asset bundle from dropped/selected browser `File` objects
 * (containing `metadata.json` + associated slice PNGs).
 *
 * @param {FileList|File[]|Map<string, File>} filesInput
 * @returns {Promise<object>}
 */
export async function loadStackedAssetFromFiles(filesInput) {
  const fileEntries = [];
  if (filesInput instanceof Map) {
    for (const [relPath, file] of filesInput.entries()) {
      fileEntries.push({
        path: String(relPath).replace(/\\/g, "/").replace(/^\/+/, ""),
        file,
      });
    }
  } else {
    const list = Array.from(filesInput || []);
    for (const file of list) {
      const p = (file.webkitRelativePath || file.name || "")
        .replace(/\\/g, "/")
        .replace(/^\/+/, "");
      fileEntries.push({ path: p, file });
    }
  }

  const metaEntry = fileEntries.find((e) => /(^|\/)metadata\.json$/i.test(e.path));
  if (!metaEntry) {
    throw new Error("Dropped folder does not contain metadata.json");
  }

  const metaDir = metaEntry.path.includes("/")
    ? metaEntry.path.slice(0, metaEntry.path.lastIndexOf("/") + 1)
    : "";

  const metadata = JSON.parse(await metaEntry.file.text());

  const findFile = (relPath) => {
    if (!relPath) return null;
    const cleanRel = String(relPath).replace(/\\/g, "/").replace(/^\.\//, "");
    const target = (metaDir + cleanRel).toLowerCase();
    const exact = fileEntries.find((e) => e.path.toLowerCase() === target);
    if (exact) return exact.file;
    const suffix = fileEntries.find((e) =>
      e.path.toLowerCase().endsWith("/" + cleanRel.toLowerCase()) ||
      e.path.toLowerCase() === cleanRel.toLowerCase()
    );
    return suffix ? suffix.file : null;
  };

  const blobUrls = [];
  const loadRelFile = async (relPath) => {
    const f = findFile(relPath);
    if (!f) return null;
    const url = URL.createObjectURL(f);
    blobUrls.push(url);
    return loadImageElement(url);
  };

  try {
    const rawParts = Array.isArray(metadata.parts) ? metadata.parts : [];
    let maxZ = Math.max(1, Number(metadata.slice_count) || 1);

    const parts = await Promise.all(
      rawParts.map(async (p) => {
        const files = p.files || {};
        const [colorImg, normalImg, emissiveImg, teamImg] = await Promise.all([
          loadRelFile(files.color),
          loadRelFile(files.normal),
          loadRelFile(files.emissive),
          loadRelFile(files.team_mask),
        ]);
        const part = createNormalizedPart(p, {
          colorImg,
          normalImg,
          emissiveImg,
          teamImg,
        });
        maxZ = Math.max(maxZ, part.zOffset + part.slicesPerFrame);
        return part;
      })
    );

    const metaNorm = normalizeAssetMeta(metadata);
    const baseSliceCount = Math.max(1, Number(metadata.base_slice_count || metadata.slice_count || maxZ) || maxZ);
    const sorting =
      metadata.sorting ||
      buildDefaultSorting(metaNorm.workingSize, metaNorm.exportScale, metadata.pivot_origin || "center");

    return {
      id: String(metadata.asset_id || "dropped_asset"),
      name: String(metadata.asset_id || "Dropped Asset"),
      metadata,
      canonicalSize: metaNorm.canonicalSize,
      workingSize: metaNorm.workingSize,
      exportScale: metaNorm.exportScale,
      scaleUsed: metaNorm.scaleUsed,
      canonicalDz: metaNorm.canonicalDz,
      baseZScale: metaNorm.baseZScale,
      baseSliceCount,
      normalConvention: String(metadata.normal_convention || "opengl"),
      pivotOrigin: String(metadata.pivot_origin || "center"),
      sliceCount: maxZ,
      sorting,
      sockets: metaNorm.sockets,
      paletteLock: metaNorm.paletteLock,
      parts,
      dispose() {
        for (const u of blobUrls) {
          try {
            URL.revokeObjectURL(u);
          } catch (_) {}
        }
        blobUrls.length = 0;
      },
    };
  } catch (err) {
    for (const u of blobUrls) {
      try {
        URL.revokeObjectURL(u);
      } catch (_) {}
    }
    throw err;
  }
}

/**
 * Create a self-contained procedural stacked RTS asset directly on offscreen
 * canvases (with genuine color, normal, emissive, and team-mask slice atlases).
 * Ideal for rectangular footprint stress-tests (e.g. 192x80 Naval Frigate /
 * Armored Wall Fortification) or offline demo fallback.
 *
 * @param {object} [options]
 * @returns {object}
 */
export function createProceduralStackedAsset({
  id = "naval_bastion_192x80",
  name = "Naval Frigate / Bastion Wall (192x80)",
  width = 192,
  depth = 80,
  height = 48,
  slices = 32,
  archetype = "naval_wall",
  accentRgb = [46, 196, 214],
  emissiveRgb = [64, 224, 255],
  hullRgb = [96, 108, 122],
} = {}) {
  if (typeof document === "undefined") {
    throw new Error("createProceduralStackedAsset requires a browser DOM environment");
  }

  const W = Math.max(16, Math.round(width));
  const D = Math.max(16, Math.round(depth));
  const H = Math.max(12, Math.round(height));
  const N = Math.max(8, Math.round(slices));

  const packAtlasFromDrawer = (partW, partH, count, drawSliceFn) => {
    const pad = 1;
    const cols = Math.max(1, Math.ceil(Math.sqrt((count * partH) / partW)));
    const rows = Math.max(1, Math.ceil(count / cols));
    const strideX = partW + pad;
    const strideY = partH + pad;
    const atlasW = cols * partW + Math.max(0, cols - 1) * pad;
    const atlasH = rows * partH + Math.max(0, rows - 1) * pad;

    const makeCanvas = () => {
      const c = document.createElement("canvas");
      c.width = atlasW;
      c.height = atlasH;
      return c;
    };

    const colorC = makeCanvas();
    const normC = makeCanvas();
    const emisC = makeCanvas();
    const teamC = makeCanvas();

    const cCtx = colorC.getContext("2d");
    const nCtx = normC.getContext("2d");
    const eCtx = emisC.getContext("2d");
    const tCtx = teamC.getContext("2d");

    for (let z = 0; z < count; z++) {
      const col = z % cols;
      const row = Math.floor(z / cols);
      const ox = col * strideX;
      const oy = row * strideY;

      cCtx.save();
      nCtx.save();
      eCtx.save();
      tCtx.save();
      cCtx.translate(ox, oy);
      nCtx.translate(ox, oy);
      eCtx.translate(ox, oy);
      tCtx.translate(ox, oy);
      cCtx.beginPath();
      cCtx.rect(0, 0, partW, partH);
      cCtx.clip();
      nCtx.beginPath();
      nCtx.rect(0, 0, partW, partH);
      nCtx.clip();
      eCtx.beginPath();
      eCtx.rect(0, 0, partW, partH);
      eCtx.clip();
      tCtx.beginPath();
      tCtx.rect(0, 0, partW, partH);
      tCtx.clip();

      drawSliceFn({ z, count, w: partW, h: partH, cCtx, nCtx, eCtx, tCtx });

      cCtx.restore();
      nCtx.restore();
      eCtx.restore();
      tCtx.restore();
    }

    return {
      colorImg: colorC,
      normalImg: normC,
      emissiveImg: emisC,
      teamImg: teamC,
      atlas: {
        layout: "grid",
        cols,
        rows,
        width: atlasW,
        height: atlasH,
        cell_padding: pad,
        stride_x: strideX,
        stride_y: strideY,
      },
    };
  };

  const rgbStr = (rgb, mul = 1, alpha = 1) =>
    `rgba(${Math.min(255, Math.round(rgb[0] * mul))},${Math.min(
      255,
      Math.round(rgb[1] * mul)
    )},${Math.min(255, Math.round(rgb[2] * mul))},${alpha})`;

  const drawBox = (ctx, x, y, w, h, fill) => {
    ctx.fillStyle = fill;
    ctx.fillRect(Math.round(x), Math.round(y), Math.round(w), Math.round(h));
  };

  const parts = [];

  if (archetype === "naval_wall") {
    // 1. Long rectangular 192x80 Armored Naval Bastion / Warship Hull
    const hullSlices = N;
    const hullMaps = packAtlasFromDrawer(W, D, hullSlices, ({ z, count, w, h, cCtx, nCtx, eCtx, tCtx }) => {
      const zt = z / Math.max(1, count - 1);
      const shade = 0.72 + zt * 0.36;

      // Tapered armored hull / fortified wall body
      if (zt <= 0.62) {
        const bevel = zt < 0.14 ? (0.14 - zt) * 14 : zt > 0.5 ? (zt - 0.5) * 18 : 0;
        const bowTaper = Math.max(8, 20 + bevel);
        const padY = Math.max(4, 6 + bevel * 0.7);
        const drawHullPoly = (ctx, fill) => {
          ctx.fillStyle = fill;
          ctx.beginPath();
          ctx.moveTo(bowTaper, padY);
          ctx.lineTo(w - bowTaper, padY);
          ctx.lineTo(w - 5, h * 0.5);
          ctx.lineTo(w - bowTaper, h - padY);
          ctx.lineTo(bowTaper, h - padY);
          ctx.lineTo(6, h * 0.5);
          ctx.closePath();
          ctx.fill();
        };

        drawHullPoly(cCtx, rgbStr(hullRgb, shade));
        // Normal map: flat top normal on deck, bevel normals on flanks
        drawHullPoly(nCtx, zt > 0.52 ? "rgb(128,128,250)" : "rgb(142,155,210)");

        // Armored armor ribs along the long axis
        for (let rx = 28; rx <= w - 36; rx += 22) {
          drawBox(cCtx, rx, padY + 2, 6, h - padY * 2 - 4, rgbStr(hullRgb, shade * 0.84));
        }

        // Deck plate top detail
        if (zt >= 0.44 && zt <= 0.62) {
          drawBox(cCtx, 28, padY + 8, w - 56, h - padY * 2 - 16, rgbStr(hullRgb, 1.04));
          // Team-color tactical stripe running down deck
          drawBox(cCtx, 36, h * 0.5 - 4, w - 72, 8, rgbStr(accentRgb, 0.95));
          drawBox(tCtx, 36, h * 0.5 - 4, w - 72, 8, "rgba(255,255,255,0.92)");
          // Edge running lights (emissive)
          if (zt >= 0.52) {
            for (let lx = 34; lx <= w - 42; lx += 30) {
              drawBox(eCtx, lx, padY + 3, 5, 3, rgbStr(emissiveRgb, 1));
              drawBox(eCtx, lx, h - padY - 6, 5, 3, rgbStr(emissiveRgb, 1));
              drawBox(cCtx, lx, padY + 3, 5, 3, rgbStr(emissiveRgb, 1));
              drawBox(cCtx, lx, h - padY - 6, 5, 3, rgbStr(emissiveRgb, 1));
            }
          }
        }
      }

      // Armored bridge superstructure (offset slightly toward stern)
      if (zt >= 0.48 && zt <= 0.96) {
        const localT = (zt - 0.48) / 0.48;
        const bw = 46 - localT * 12;
        const bd = 34 - localT * 8;
        const bx = w * 0.34 - bw * 0.5;
        const by = h * 0.5 - bd * 0.5;
        drawBox(cCtx, bx, by, bw, bd, rgbStr(hullRgb, 0.92 + localT * 0.25));
        drawBox(nCtx, bx, by, bw, bd, localT > 0.8 ? "rgb(128,128,252)" : "rgb(155,140,215)");
        // Glowing bridge visor strip
        if (localT > 0.48 && localT < 0.78) {
          drawBox(cCtx, bx + bw - 4, by + 5, 4, bd - 10, rgbStr(emissiveRgb, 1));
          drawBox(eCtx, bx + bw - 4, by + 5, 4, bd - 10, rgbStr(emissiveRgb, 1));
        }
        // Team insignia band on superstructure
        if (localT > 0.12 && localT < 0.38) {
          drawBox(cCtx, bx + 4, by + 2, bw - 8, 4, rgbStr(accentRgb, 1));
          drawBox(tCtx, bx + 4, by + 2, bw - 8, 4, "rgba(255,255,255,0.95)");
          drawBox(cCtx, bx + 4, by + bd - 6, bw - 8, 4, rgbStr(accentRgb, 1));
          drawBox(tCtx, bx + 4, by + bd - 6, bw - 8, 4, "rgba(255,255,255,0.95)");
        }
      }
    });

    parts.push(
      createNormalizedPart(
        {
          id: "base_hull",
          name: "Armored Hull",
          motion_type: "static",
          slice_w: W,
          slice_h: D,
          slice_count: hullSlices,
          z_start: 0,
          z_end: hullSlices,
          z_offset: 0,
          pivot_xy: [W * 0.5, D * 0.5],
          attach_offset_xy: [0, 0],
          atlas: hullMaps.atlas,
        },
        hullMaps
      )
    );

    // 2. Articulated Fore Twin-Rail Turret mounted on bow deck
    const tSize = 52;
    const tSlices = 10;
    const tZOff = Math.round(hullSlices * 0.56);
    const turretMaps = packAtlasFromDrawer(tSize, tSize, tSlices, ({ z, count, w, h, cCtx, nCtx, eCtx, tCtx }) => {
      const zt = z / Math.max(1, count - 1);
      const cx = w * 0.5;
      const cy = h * 0.5;
      const r = 13 - zt * 3;
      cCtx.fillStyle = rgbStr(hullRgb, 0.95 + zt * 0.25);
      cCtx.beginPath();
      cCtx.arc(cx, cy, r, 0, Math.PI * 2);
      cCtx.fill();

      nCtx.fillStyle = zt > 0.75 ? "rgb(128,128,252)" : "rgb(148,148,220)";
      nCtx.beginPath();
      nCtx.arc(cx, cy, r, 0, Math.PI * 2);
      nCtx.fill();

      // Twin railgun barrels extending along +X
      if (zt >= 0.25 && zt <= 0.75) {
        drawBox(cCtx, cx + 4, cy - 6, 19, 4, rgbStr([160, 172, 186], 0.95));
        drawBox(cCtx, cx + 4, cy + 2, 19, 4, rgbStr([160, 172, 186], 0.95));
        drawBox(nCtx, cx + 4, cy - 6, 19, 4, "rgb(128,128,240)");
        drawBox(nCtx, cx + 4, cy + 2, 19, 4, "rgb(128,128,240)");
        // Glowing rail core
        drawBox(eCtx, cx + 10, cy - 5, 11, 2, rgbStr(emissiveRgb, 1));
        drawBox(eCtx, cx + 10, cy + 3, 11, 2, rgbStr(emissiveRgb, 1));
      }

      if (zt >= 0.65) {
        drawBox(cCtx, cx - 6, cy - 4, 8, 8, rgbStr(accentRgb, 1));
        drawBox(tCtx, cx - 6, cy - 4, 8, 8, "rgba(255,255,255,0.95)");
      }
    });

    parts.push(
      createNormalizedPart(
        {
          id: "fore_turret",
          name: "Fore Rail Turret",
          motion_type: "turret",
          slice_w: tSize,
          slice_h: tSize,
          slice_count: tSlices,
          z_start: tZOff,
          z_end: tZOff + tSlices,
          z_offset: tZOff,
          pivot_xy: [tSize * 0.5, tSize * 0.5],
          attach_offset_xy: [W * 0.22, 0],
          atlas: turretMaps.atlas,
        },
        turretMaps
      )
    );
  } else {
    // Generic compact RTS building / turret bunker fallback
    const bMaps = packAtlasFromDrawer(W, D, N, ({ z, count, w, h, cCtx, nCtx, eCtx, tCtx }) => {
      const zt = z / Math.max(1, count - 1);
      const inset = 6 + Math.max(0, zt - 0.55) * 18;
      drawBox(cCtx, inset, inset, w - inset * 2, h - inset * 2, rgbStr(hullRgb, 0.78 + zt * 0.34));
      drawBox(nCtx, inset, inset, w - inset * 2, h - inset * 2, zt > 0.85 ? "rgb(128,128,250)" : "rgb(142,148,220)");
      if (zt > 0.3 && zt < 0.5) {
        drawBox(cCtx, inset + 4, inset + 4, w - inset * 2 - 8, 6, rgbStr(accentRgb, 1));
        drawBox(tCtx, inset + 4, inset + 4, w - inset * 2 - 8, 6, "rgba(255,255,255,0.95)");
      }
      if (zt > 0.75) {
        drawBox(cCtx, w * 0.5 - 6, h * 0.5 - 6, 12, 12, rgbStr(emissiveRgb, 1));
        drawBox(eCtx, w * 0.5 - 6, h * 0.5 - 6, 12, 12, rgbStr(emissiveRgb, 1));
      }
    });
    parts.push(
      createNormalizedPart(
        {
          id: "base_hull",
          name: "Base Hull",
          motion_type: "static",
          slice_w: W,
          slice_h: D,
          slice_count: N,
          z_start: 0,
          z_end: N,
          z_offset: 0,
          pivot_xy: [W * 0.5, D * 0.5],
          attach_offset_xy: [0, 0],
          atlas: bMaps.atlas,
        },
        bMaps
      )
    );
  }

  let maxZ = N;
  for (const p of parts) {
    maxZ = Math.max(maxZ, p.zOffset + p.sliceCount);
  }

  const workingSize = [W, D, H];
  const sorting = buildDefaultSorting(workingSize, 1.0, "center");

  return {
    id,
    name,
    metadata: {
      schema_version: "2.0",
      asset_id: id,
      canonical_size: workingSize,
      working_size: workingSize,
      slice_count: maxZ,
      export_scale: 1.0,
      scale_used: 1.0,
      normal_convention: "opengl",
      pivot_origin: "center",
      sorting,
      sockets: [],
    },
    canonicalSize: workingSize,
    workingSize,
    exportScale: 1.0,
    scaleUsed: 1.0,
    canonicalDz: 0,
    baseZScale: 1.0,
    baseSliceCount: maxZ,
    normalConvention: "opengl",
    pivotOrigin: "center",
    sliceCount: maxZ,
    sorting,
    sockets: [],
    parts,
  };
}

// ---------------------------------------------------------------------------
// 4b. Socket World/Screen Projection, Ray-AABB Occlusion & TriggerFire
// ---------------------------------------------------------------------------

function resolveWorldDzPerSlice(asset, opts = {}) {
  if (Number(opts.worldDzPerSlice) > 0) return Number(opts.worldDzPerSlice);
  const zScale = Math.max(0.1, Number(opts.zScale ?? 1.0));
  const wH = Number(asset?.workingSize?.[2] || 48);
  const maxZ = Math.max(1, Number(asset?.sliceCount) || 1);
  return asset?.canonicalDz > 0
    ? asset.canonicalDz * (zScale / (asset.baseZScale || 1.0))
    : (wH / Math.max(1, asset?.baseSliceCount || maxZ)) * zScale;
}

/**
 * Resolve a socket's 3D world position and 3D aim vector relative to its parent part.
 */
export function resolveSocketWorldPos(socket, resolvedById, opts = {}) {
  if (!socket) return null;
  const worldDzPerSlice = Math.max(1e-4, Number(opts.worldDzPerSlice) || 1.0);
  const scaleUsed = Number(opts.scaleUsed ?? 1.0) || 1.0;
  const zScale = Math.max(0.1, Number(opts.zScale ?? 1.0));
  const canonicalDz = opts.canonicalDz > 0 ? Number(opts.canonicalDz) : null;

  const requestedPid = String(socket.parent_id ?? socket.parentId ?? "base_hull") || "base_hull";
  const parentNode =
    resolvedById?.get(requestedPid) ||
    resolvedById?.get("base_hull") ||
    resolvedById?.values().next().value ||
    null;

  const socketYawRad = ((Number(socket.yaw_deg ?? socket.yawDeg ?? 0) || 0) * Math.PI) / 180;
  let aimLx = -Math.sin(socketYawRad);
  let aimLy = Math.cos(socketYawRad);
  let aimLz = 0;

  if (!parentNode) {
    return {
      socket,
      parentId: requestedPid,
      worldX: 0,
      worldY: 0,
      zSlice: 0,
      aimWorldX: aimLx,
      aimWorldY: aimLy,
      aimWorldZ: aimLz,
      aimYawRad: socketYawRad,
    };
  }

  const parentPart = parentNode.part || {};
  const scaleRatio = Number(parentNode.scaleRatio ?? 1) || 1;
  const rawLocalOffset = socket.local_offset_px || socket.localOffsetPx;
  const rawOffset1x = socket.offset_1x_px || socket.offset1xPx;
  const hasLocalOffset = Array.isArray(rawLocalOffset);
  const hasOffset1x = Array.isArray(rawOffset1x);
  const useExported =
    opts.useExportedLocal !== undefined
      ? Boolean(opts.useExportedLocal) && hasLocalOffset
      : hasLocalOffset && !hasOffset1x;

  let lx = 0;
  let ly = 0;
  let zLocal = 0;

  if (useExported) {
    lx = (Number(rawLocalOffset[0]) || 0) * scaleRatio;
    ly = (Number(rawLocalOffset[1]) || 0) * scaleRatio;
    const rawLocalZSlice = socket.local_z_slice ?? socket.localZSlice;
    if (rawLocalZSlice != null && Number.isFinite(Number(rawLocalZSlice))) {
      zLocal = Number(rawLocalZSlice);
    } else {
      const zBase = Number(parentPart.z_base_local ?? parentPart.zBaseLocal ?? 0) || 0;
      const localZPx = Number(socket.local_z_px ?? socket.localZPx ?? 0) || 0;
      const dzRef = canonicalDz > 0 ? canonicalDz : worldDzPerSlice;
      zLocal = zBase + (localZPx * zScale) / Math.max(1e-4, dzRef);
    }
  } else {
    const off = hasOffset1x ? rawOffset1x : [0, 0];
    const partBakedScale = Number(parentPart.baked_layer_scale ?? parentPart.bakedLayerScale ?? 1.0) || 1.0;
    const effLayerScale = partBakedScale * scaleRatio;
    lx = (Number(off[0]) || 0) * scaleUsed * effLayerScale;
    ly = (Number(off[1]) || 0) * scaleUsed * effLayerScale;
    const dzRef = canonicalDz > 0 ? canonicalDz : worldDzPerSlice;
    const zBase = Number(parentPart.z_base_local ?? parentPart.zBaseLocal ?? 0) || 0;
    const z1xPx = Number(socket.z_1x_px ?? socket.z1xPx ?? 0) || 0;
    zLocal = zBase + (z1xPx * scaleUsed * effLayerScale * zScale) / Math.max(1e-4, dzRef);
  }

  // Apply exact rotator.py 3D X/Y rotation around local Z pivot in isotropic dz space
  if (parentNode.xyAxis === "x" || parentNode.xyAxis === "y") {
    const rawPivZ = parentPart.pivot_z_local ?? parentPart.pivotZLocal;
    const zPiv =
      rawPivZ != null && Number.isFinite(Number(rawPivZ))
        ? Number(rawPivZ)
        : parentNode.slicesPerFrame * 0.5;
    const dzRatio = Math.max(1e-4, worldDzPerSlice);
    const dzPhys = (zLocal - zPiv) * dzRatio;
    const ang = Number(parentNode.xyAngleRad) || 0;
    const c = Math.cos(ang);
    const s = Math.sin(ang);

    if (parentNode.xyAxis === "x") {
      const ry = ly * c - dzPhys * s;
      const rz = ly * s + dzPhys * c;
      ly = ry;
      zLocal = zPiv + rz / dzRatio;

      const ary = aimLy * c - aimLz * s;
      const arz = aimLy * s + aimLz * c;
      aimLy = ary;
      aimLz = arz;
    } else {
      const rx = lx * c + dzPhys * s;
      const rz = -lx * s + dzPhys * c;
      lx = rx;
      zLocal = zPiv + rz / dzRatio;

      const arx = aimLx * c + aimLz * s;
      const arz = -aimLx * s + aimLz * c;
      aimLx = arx;
      aimLz = arz;
    }
  }

  const cosW = Math.cos(parentNode.worldYaw);
  const sinW = Math.sin(parentNode.worldYaw);
  const worldX = parentNode.worldX + (lx * cosW - ly * sinW);
  const worldY = parentNode.worldY + (lx * sinW + ly * cosW);
  const zSlice = parentNode.effZOffset + zLocal;

  const aimWorldX = aimLx * cosW - aimLy * sinW;
  const aimWorldY = aimLx * sinW + aimLy * cosW;
  const aimWorldZ = aimLz;

  return {
    socket,
    parentId: parentNode.part?.id || requestedPid,
    worldX,
    worldY,
    zSlice,
    aimWorldX,
    aimWorldY,
    aimWorldZ,
    aimYawRad: parentNode.worldYaw + socketYawRad,
  };
}

/**
 * Single Source of Truth Ray-AABB Slab occlusion test in isotropic pixel space.
 */
export function computeSocketOcclusionRayAABB(socketWorld, resolvedById, opts = {}) {
  if (!socketWorld) return false;
  const rawLayer = opts.drawLayer ?? socketWorld.socket?.draw_layer ?? socketWorld.socket?.drawLayer ?? "auto";
  const drawLayer = String(rawLayer || "auto").trim().toLowerCase();
  if (drawLayer === "front") return false;
  if (drawLayer === "back") return true;

  if (!resolvedById || resolvedById.size === 0) return false;

  const totalYaw = Number(opts.totalYaw) || 0;
  const pitchRad = Number(opts.pitchRad ?? Math.PI / 4);
  const worldDzPerSlice = Math.max(1e-4, Number(opts.worldDzPerSlice) || 1.0);
  const pxScale = Math.max(0.05, Number(opts.pxScale ?? 1.0));
  const inset = Number(opts.inset ?? 2.0);
  const eps = Number(opts.eps ?? 3.5);
  const getPivotXy = typeof opts.getPivotXy === "function" ? opts.getPivotXy : null;

  const candidates = [];
  if (resolvedById.has("base_hull")) candidates.push("base_hull");
  if (socketWorld.parentId && socketWorld.parentId !== "base_hull") {
    candidates.push(socketWorld.parentId);
  }

  const sinP = Math.sin(pitchRad);
  const cosP = Math.cos(pitchRad);
  const epsHit = eps * pxScale;
  const ins = inset * pxScale;

  for (let ci = 0; ci < candidates.length; ci++) {
    const occ = resolvedById.get(candidates[ci]);
    if (!occ || !occ.part) continue;

    // Skip union boxes of X/Y multi-frame parts (mostly empty air across frames)
    const m = occ.part.motion || {};
    const axis = String(m.axis || "z").trim().toLowerCase();
    const fc = Math.max(1, Number(occ.part.frameCount ?? occ.part.frame_count ?? m.frame_count ?? 1) || 1);
    if ((axis === "x" || axis === "y") && fc > 1) continue;

    const sw = Number(occ.part.sliceW ?? occ.part.slice_w ?? 0) || 0;
    const sh = Number(occ.part.sliceH ?? occ.part.slice_h ?? 0) || 0;
    if (sw <= 0 || sh <= 0) continue;

    const rawPiv = getPivotXy
      ? getPivotXy(occ.part)
      : occ.part.pivotXY || occ.part.pivot_xy || [sw * 0.5, sh * 0.5];
    const pivX = Number(rawPiv?.[0] ?? sw * 0.5) || 0;
    const pivY = Number(rawPiv?.[1] ?? sh * 0.5) || 0;
    const sr = Number(occ.scaleRatio ?? 1) || 1;

    const insZ = Math.min(ins, 0.25 * occ.slicesPerFrame * worldDzPerSlice);
    const xMin = -pivX * sr + ins;
    const xMax = (sw - pivX) * sr - ins;
    const yMin = -pivY * sr + ins;
    const yMax = (sh - pivY) * sr - ins;
    const zMin = occ.effZOffset * worldDzPerSlice + insZ;
    const zMax = (occ.effZOffset + occ.slicesPerFrame) * worldDzPerSlice - insZ;
    if (xMax <= xMin || yMax <= yMin || zMax <= zMin) continue;

    const dx = socketWorld.worldX - occ.worldX;
    const dy = socketWorld.worldY - occ.worldY;
    const cosO = Math.cos(occ.worldYaw);
    const sinO = Math.sin(occ.worldYaw);
    const ox = dx * cosO + dy * sinO;
    const oy = -dx * sinO + dy * cosO;
    const oz = socketWorld.zSlice * worldDzPerSlice;

    const a = totalYaw + occ.worldYaw;
    const dirX = Math.sin(a) * cosP;
    const dirY = Math.cos(a) * cosP;
    const dirZ = sinP;

    let tEnter = -Infinity;
    let tExit = Infinity;
    let hit = true;
    const axes = [
      [ox, dirX, xMin, xMax],
      [oy, dirY, yMin, yMax],
      [oz, dirZ, zMin, zMax],
    ];

    for (let ai = 0; ai < 3; ai++) {
      const [o, d, bMin, bMax] = axes[ai];
      if (Math.abs(d) < 1e-9) {
        if (o < bMin || o > bMax) {
          hit = false;
          break;
        }
      } else {
        let t1 = (bMin - o) / d;
        let t2 = (bMax - o) / d;
        if (t1 > t2) {
          const tmp = t1;
          t1 = t2;
          t2 = tmp;
        }
        if (t1 > tEnter) tEnter = t1;
        if (t2 < tExit) tExit = t2;
        if (tEnter > tExit) {
          hit = false;
          break;
        }
      }
    }

    if (hit) {
      const tStart = Math.max(tEnter, 0);
      if (tExit >= tStart && tExit - tStart > epsHit) {
        return true;
      }
    }
  }

  return false;
}

/**
 * Project a resolved world socket into screen space with 3D `screenAngle`, `depth`, and `occluded`.
 */
export function projectSocketToScreen(socketWorld, resolvedById, opts = {}) {
  if (!socketWorld) return null;
  const cx = Number(opts.cx) || 0;
  const cy = Number(opts.cy) || 0;
  const totalYaw = Number(opts.totalYaw) || 0;
  const pitchRad = Number(opts.pitchRad ?? Math.PI / 4);
  const zoom = Number(opts.zoom ?? 1) || 1;
  const worldDzPerSlice = Math.max(1e-4, Number(opts.worldDzPerSlice) || 1.0);
  const screenEffStep =
    opts.screenEffStep !== undefined
      ? Number(opts.screenEffStep)
      : worldDzPerSlice * Math.cos(pitchRad) * zoom;
  const pxScale = Math.max(0.05, Number(opts.pxScale ?? 1.0));
  const getPivotXy = typeof opts.getPivotXy === "function" ? opts.getPivotXy : null;

  const cosY = Math.cos(totalYaw);
  const sinY = Math.sin(totalYaw);
  const sinP = Math.sin(pitchRad);
  const cosP = Math.cos(pitchRad);

  const wx = socketWorld.worldX;
  const wy = socketWorld.worldY;
  const rx = wx * cosY - wy * sinY;
  const ry = wx * sinY + wy * cosY;

  const x = cx + rx * zoom;
  const y = cy + ry * sinP * zoom - socketWorld.zSlice * screenEffStep;

  const fx = socketWorld.aimWorldX * cosY - socketWorld.aimWorldY * sinY;
  const fy = socketWorld.aimWorldX * sinY + socketWorld.aimWorldY * cosY;
  const fz = socketWorld.aimWorldZ;
  const screenAngle = Math.atan2(fy * sinP - fz * cosP, fx);
  const depth = ry * cosP + socketWorld.zSlice * worldDzPerSlice * sinP;

  const occluded = computeSocketOcclusionRayAABB(socketWorld, resolvedById, {
    totalYaw,
    pitchRad,
    worldDzPerSlice,
    pxScale,
    drawLayer: opts.drawLayer ?? socketWorld.socket?.draw_layer ?? socketWorld.socket?.drawLayer ?? "auto",
    inset: opts.inset ?? 2.0,
    eps: opts.eps ?? 3.5,
    getPivotXy,
  });

  return {
    x,
    y,
    rx,
    ry,
    worldX: wx,
    worldY: wy,
    zSlice: socketWorld.zSlice,
    aimYawRad: socketWorld.aimYawRad,
    screenAngle,
    depth,
    occluded,
  };
}

/**
 * Resolve a socket's world position by `socketId` on an asset.
 */
export function getSocketWorldPos(asset, socketId, opts = {}) {
  if (!asset || !Array.isArray(asset.sockets)) return null;
  const socket = asset.sockets.find((s) => s.id === socketId);
  if (!socket) return null;

  const resolvedById =
    opts.resolvedById ||
    resolvePartHierarchyTransforms(asset.parts, (p) => evaluatePartMotion(p, opts), {
      unitState: opts.unitState || opts.state || null,
      recoilScale: opts.recoilScale ?? 1.0,
      getLocal: opts.getLocal || null,
    });

  const worldDzPerSlice = resolveWorldDzPerSlice(asset, opts);
  const scaleUsed = Number(opts.scaleUsed ?? asset.scaleUsed ?? 1.0) || 1.0;
  const zScale = Math.max(0.1, Number(opts.zScale ?? 1.0));
  const canonicalDz =
    opts.canonicalDz > 0
      ? Number(opts.canonicalDz)
      : asset.canonicalDz > 0
        ? asset.canonicalDz
        : worldDzPerSlice;
  const hasLocalOffset = Array.isArray(socket.local_offset_px || socket.localOffsetPx);
  const useExportedLocal =
    opts.useExportedLocal !== undefined
      ? Boolean(opts.useExportedLocal)
      : hasLocalOffset && opts.scaleUsed === undefined;

  return resolveSocketWorldPos(socket, resolvedById, {
    worldDzPerSlice,
    scaleUsed,
    zScale,
    canonicalDz,
    useExportedLocal,
  });
}

/**
 * Resolve a socket's projected screen position, `screenAngle`, `depth`, and `occluded`.
 */
export function getSocketScreenPos(asset, socketId, screenX, screenY, opts = {}) {
  if (!asset || !Array.isArray(asset.sockets)) return null;
  const resolvedById =
    opts.resolvedById ||
    resolvePartHierarchyTransforms(asset.parts, (p) => evaluatePartMotion(p, opts), {
      unitState: opts.unitState || opts.state || null,
      recoilScale: opts.recoilScale ?? 1.0,
      getLocal: opts.getLocal || null,
    });

  const sw = getSocketWorldPos(asset, socketId, { ...opts, resolvedById });
  if (!sw) return null;

  const yawRad = Number(opts.yawRad) || 0;
  const entityAngle = Number(opts.entityAngle) || 0;
  const totalYaw = opts.totalYaw !== undefined ? Number(opts.totalYaw) || 0 : yawRad + entityAngle;
  const pitchRad = Math.max(0.25, Math.min(1.45, Number(opts.pitchRad ?? Math.PI / 4)));
  const integerMode = opts.integerScale !== false;
  const rawScale = Math.max(0.25, Number(opts.scale ?? 2));
  const effScale =
    opts.zoom !== undefined
      ? Number(opts.zoom) || 1
      : integerMode
        ? Math.max(1, Math.min(6, Math.round(rawScale)))
        : rawScale;
  const spacing = Math.max(0, Math.min(1, Number(opts.spacing ?? 1.0)));
  const worldDzPerSlice = resolveWorldDzPerSlice(asset, opts);
  const nativeStep = worldDzPerSlice * Math.cos(pitchRad) * spacing;
  const screenEffStep =
    opts.screenEffStep !== undefined ? Number(opts.screenEffStep) : nativeStep * effScale;
  const pxScale = Number(opts.pxScale ?? opts.scaleUsed ?? asset.scaleUsed ?? 1.0) || 1.0;

  const proj = projectSocketToScreen(sw, resolvedById, {
    cx: screenX,
    cy: screenY,
    totalYaw,
    pitchRad,
    zoom: effScale,
    worldDzPerSlice,
    screenEffStep,
    pxScale,
    drawLayer: opts.drawLayer,
    inset: opts.inset ?? 2.0,
    eps: opts.eps ?? 3.5,
    getPivotXy: opts.getPivotXy || null,
  });

  return proj
    ? {
        ...proj,
        socket: sw.socket,
        parentId: sw.parentId,
      }
    : null;
}

/**
 * Fire muzzle sockets on an asset using `unitState`, advancing alternating cursors
 * and triggering horizontal part recoil without storing any state on `asset` or renderer.
 */
export function triggerFire(asset, unitState, opts = {}) {
  if (!asset || !unitState) return { firedSockets: [] };
  if (!unitState.recoilByPart) unitState.recoilByPart = {};
  if (!unitState.fireCursorByKey) unitState.fireCursorByKey = {};

  const allSockets = Array.isArray(asset.sockets) ? asset.sockets : [];
  const filterPid = opts.partId ? String(opts.partId) : null;
  const filterGroup = opts.fireGroup ? String(opts.fireGroup) : null;

  const muzzles = allSockets.filter((s) => {
    if (String(s.kind || "muzzle").toLowerCase() !== "muzzle") return false;
    const pid = String(s.parent_id ?? s.parentId ?? "base_hull") || "base_hull";
    if (filterPid && pid !== filterPid) return false;
    const fg = String(s.fire_group ?? s.fireGroup ?? "main") || "main";
    if (filterGroup && fg !== filterGroup) return false;
    return true;
  });

  if (muzzles.length === 0) return { firedSockets: [] };

  const byParent = new Map();
  for (const s of muzzles) {
    const pid = String(s.parent_id ?? s.parentId ?? "base_hull") || "base_hull";
    if (!byParent.has(pid)) byParent.set(pid, []);
    byParent.get(pid).push(s);
  }

  const chosenSockets = [];
  for (const [pid, group] of byParent.entries()) {
    group.sort((a, b) => {
      const oa = Number(a.fire_order ?? a.fireOrder ?? 0) || 0;
      const ob = Number(b.fire_order ?? b.fireOrder ?? 0) || 0;
      if (oa !== ob) return oa - ob;
      return String(a.id).localeCompare(String(b.id));
    });

    const parentPart = (asset.parts || []).find((p) => p.id === pid);
    const recoil = parentPart?.recoil ? normalizeRecoilSpec(parentPart.recoil) : normalizeRecoilSpec(null);
    const fireMode = String(opts.fireMode || recoil.fireMode || "alternate").toLowerCase();

    let firedGroup;
    if (fireMode === "simultaneous") {
      firedGroup = group;
    } else {
      const cursorKey = `${pid}:${filterGroup || "all"}`;
      const curIdx = (Number(unitState.fireCursorByKey[cursorKey]) || 0) % group.length;
      firedGroup = [group[curIdx]];
      unitState.fireCursorByKey[cursorKey] = (curIdx + 1) % group.length;
    }

    chosenSockets.push(...firedGroup);

    if (recoil.enabled || opts.forceRecoil) {
      const dist =
        opts.distancePx !== undefined ? Math.max(0, Number(opts.distancePx) || 0) : recoil.distancePx;
      const dur =
        opts.durationMs !== undefined ? Math.max(40, Number(opts.durationMs) || 180) : recoil.durationMs;
      if (dist > 0) {
        let sinSum = 0;
        let cosSum = 0;
        for (const ms of firedGroup) {
          const rad = ((Number(ms.yaw_deg ?? ms.yawDeg ?? 0) || 0) * Math.PI) / 180;
          sinSum += Math.sin(rad);
          cosSum += Math.cos(rad);
        }
        const avgYawRad = Math.atan2(sinSum, cosSum);
        unitState.recoilByPart[pid] = {
          elapsedMs: 0,
          durationMs: dur,
          distancePx: dist,
          aimYawRad: avgYawRad,
        };
      }
    }
  }

  const resolvedById = resolvePartHierarchyTransforms(asset.parts, (p) => evaluatePartMotion(p, opts), {
    unitState,
    recoilScale: opts.recoilScale ?? 1.0,
    getLocal: opts.getLocal || null,
  });

  const hasScreen =
    (opts.screenX !== undefined && opts.screenY !== undefined) ||
    (opts.cx !== undefined && opts.cy !== undefined);
  const sx = Number(opts.screenX ?? opts.cx ?? 0);
  const sy = Number(opts.screenY ?? opts.cy ?? 0);

  const firedSockets = chosenSockets.map((sock) => {
    const wp = getSocketWorldPos(asset, sock.id, { ...opts, unitState, resolvedById });
    if (hasScreen) {
      const sp = getSocketScreenPos(asset, sock.id, sx, sy, { ...opts, unitState, resolvedById });
      if (sp) return { socketId: sock.id, ...sp };
    }
    return { socketId: sock.id, ...wp };
  });

  return { firedSockets };
}

// ---------------------------------------------------------------------------
// 5. SpriteStackRenderer — 1:1 Low-Res Offscreen Buffer + Integer Scale Engine
// ---------------------------------------------------------------------------

/**
 * Compute directional ground-shadow throw vector `(kX, kY)` matching `_getPartDrawable`'s
 * exact light vector convention (`lx = cos(el)*cos(az)`, `ly = cos(el)*sin(az)`, `lz = sin(el)`),
 * clamping sun elevation to `[28°, 85°]` so shadows remain crisp and bounded.
 *
 * A voxel at physical height `zPhys` casts onto ground plane `z = 0` at:
 * `(wx + zPhys * kX, wy + zPhys * kY)` — strictly opposite the lit side.
 *
 * @param {number} [sunAzDeg=45]
 * @param {number} [sunElevDeg=55]
 * @returns {{ kX: number, kY: number, lx: number, ly: number, lz: number, elevDeg: number }}
 */
export function computeShadowThrowVector(sunAzDeg = 45, sunElevDeg = 55) {
  const rawAz =
    sunAzDeg !== null && sunAzDeg !== "" && Number.isFinite(Number(sunAzDeg))
      ? Number(sunAzDeg)
      : 45;
  const rawEl =
    sunElevDeg !== null && sunElevDeg !== "" && Number.isFinite(Number(sunElevDeg))
      ? Number(sunElevDeg)
      : 55;
  const azRad = (rawAz * Math.PI) / 180;
  const elClamped = Math.max(28, Math.min(85, rawEl));
  const elRad = (elClamped * Math.PI) / 180;
  const lx = Math.cos(elRad) * Math.cos(azRad);
  const ly = Math.cos(elRad) * Math.sin(azRad);
  const lz = Math.sin(elRad);
  return {
    kX: -lx / lz,
    kY: -ly / lz,
    lx,
    ly,
    lz,
    elevDeg: elClamped,
  };
}

/**
 * Zero-dependency 2D Canvas Sprite-Stack Renderer implementing:
 *  - 1:1 Low-Res Offscreen Buffer + Integer Scaling (`1x..6x`, zero mixels!)
 *    with optional smooth fractional zoom fallback
 *  - Post-Stack Silhouette Outline (`off` / `4n` / `8n` + RTS color presets)
 *  - Re-stack (`spacing: 0..1` + `progressiveReveal` / `visibleSlices`)
 *  - Multi-Part Articulation (`turretAngle`, `rotorAngle`, `radarAngle`) around
 *    exact canonical `pivot_xy` + `attach_offset_xy` + `z_offset`
 *  - Cached Dynamic Normal-Map Sun Lighting + Emissive Glow + Team Color Swap
 *  - Projected Directional Ground Shadow (`projected` / `oval` / `off`)
 */
export class SpriteStackRenderer {
  constructor(defaults = {}) {
    this.defaults = {
      integerScale: true,
      crispPixels: true,
      outlineMode: "4n",
      outlineColor: OUTLINE_PRESETS.dark,
      dynamicSun: true,
      sunAzDeg: 45,
      sunElevDeg: 55,
      emissiveGlow: true,
      teamColor: null,
      zScale: 1.0,
      drawShadow: true,
      shadowMode: "projected",
      shadowColor: "#000000",
      shadowAlpha: 0.44,
      angleCache: true,
      angleSteps: 32,
      angleCacheMaxEntries: 256,
      ...defaults,
    };

    // Reusable offscreen low-res buffer (lazy initialized on first draw)
    this._bufCanvas = null;
    this._bufCtx = null;

    // Reusable offscreen projected-shadow composite buffer (prevents double-darkening)
    this._shadowBufCanvas = null;
    this._shadowBufCtx = null;

    // Lazy Per-Part Angle Cache (1:1 native offscreen canvases keyed by LRU)
    this._angleCache = new Map();
    this._angleCacheHits = 0;
    this._angleCacheMisses = 0;

    // Lazy Per-Part Projected Shadow Angle Cache
    this._shadowAngleCache = new Map();
    this._shadowAngleCacheHits = 0;
    this._shadowAngleCacheMisses = 0;
  }

  /**
   * Return current Per-Part Angle Cache statistics.
   * @returns {{ size: number, maxEntries: number, hits: number, misses: number, hitRate: number, shadowSize: number, shadowHits: number, shadowMisses: number }}
   */
  getAngleCacheStats() {
    const maxEntries = Math.max(16, Math.round(Number(this.defaults.angleCacheMaxEntries) || 256));
    const hits = this._angleCacheHits;
    const misses = this._angleCacheMisses;
    const total = hits + misses;
    return {
      size: this._angleCache.size,
      maxEntries,
      hits,
      misses,
      hitRate: total > 0 ? hits / total : 0,
      shadowSize: this._shadowAngleCache.size,
      shadowHits: this._shadowAngleCacheHits,
      shadowMisses: this._shadowAngleCacheMisses,
    };
  }

  /**
   * Clear all cached per-part angle and shadow-angle entries and reset hit/miss counters.
   */
  clearAngleCache() {
    this._angleCache.clear();
    this._angleCacheHits = 0;
    this._angleCacheMisses = 0;
    this._shadowAngleCache.clear();
    this._shadowAngleCacheHits = 0;
    this._shadowAngleCacheMisses = 0;
  }

  _ensureShadowBuffer(w, h) {
    if (typeof document === "undefined") {
      throw new Error("SpriteStackRenderer.drawEntity requires a browser Canvas DOM");
    }
    if (!this._shadowBufCanvas) {
      this._shadowBufCanvas = document.createElement("canvas");
      this._shadowBufCtx = this._shadowBufCanvas.getContext("2d", { willReadFrequently: false });
    }
    const needW = Math.max(8, Math.ceil(w));
    const needH = Math.max(8, Math.ceil(h));
    if (this._shadowBufCanvas.width < needW || this._shadowBufCanvas.height < needH) {
      this._shadowBufCanvas.width = Math.max(this._shadowBufCanvas.width, needW);
      this._shadowBufCanvas.height = Math.max(this._shadowBufCanvas.height, needH);
    }
    this._shadowBufCtx.clearRect(0, 0, needW, needH);
    return { canvas: this._shadowBufCanvas, ctx: this._shadowBufCtx, w: needW, h: needH };
  }

  _resolveShadowMode(opts) {
    if (opts.drawShadow === false) return "off";
    const mode = String(opts.shadowMode || "projected").trim().toLowerCase();
    if (mode === "oval" || mode === "off") return mode;
    if (mode === "none" || mode === "false") return "off";
    return "projected";
  }

  _resolveShadowColor(color) {
    if (color == null || color === "") {
      return { rgb: [0, 0, 0], css: "#000000", key: "0,0,0", isBlack: true };
    }
    const rgba = parseRgbaColor(color);
    if (!rgba) {
      return { rgb: [0, 0, 0], css: "#000000", key: "0,0,0", isBlack: true };
    }
    const r = rgba[0];
    const g = rgba[1];
    const b = rgba[2];
    const isBlack = r === 0 && g === 0 && b === 0;
    return {
      rgb: [r, g, b],
      css: isBlack ? "#000000" : `rgb(${r},${g},${b})`,
      key: `${r},${g},${b}`,
      isBlack,
    };
  }

  _getPartShadowCanvas(part) {
    if (!part || !part.colorImg) return null;
    if (part._shadowCanvas && part._shadowColorImgRef === part.colorImg) {
      return part._shadowCanvas;
    }
    if (!part._dataExtracted) {
      part._colorData = extractImageData(part.colorImg);
      part._normalData = extractImageData(part.normalImg);
      part._emissiveData = extractImageData(part.emissiveImg);
      part._teamData = extractImageData(part.teamImg);
      part._dataExtracted = true;
    }
    const srcData = part._colorData;
    const w = srcData?.width || part.colorImg.naturalWidth || part.colorImg.width || 0;
    const h = srcData?.height || part.colorImg.naturalHeight || part.colorImg.height || 0;
    if (w <= 0 || h <= 0) return null;
    if (typeof document === "undefined") {
      throw new Error("SpriteStackRenderer.drawEntity requires a browser Canvas DOM");
    }

    const sc = document.createElement("canvas");
    sc.width = w;
    sc.height = h;
    const sCtx = sc.getContext("2d");

    if (srcData && srcData.data) {
      const outImg = sCtx.createImageData(w, h);
      const src = srcData.data;
      const dst = outImg.data;
      for (let i = 0; i < src.length; i += 4) {
        if (src[i + 3] >= 128) {
          dst[i] = 0;
          dst[i + 1] = 0;
          dst[i + 2] = 0;
          dst[i + 3] = 255;
        }
      }
      sCtx.putImageData(outImg, 0, 0);
    } else {
      sCtx.drawImage(part.colorImg, 0, 0);
      sCtx.save();
      sCtx.globalCompositeOperation = "source-in";
      sCtx.fillStyle = "#000000";
      sCtx.fillRect(0, 0, w, h);
      sCtx.restore();
    }

    part._shadowCanvas = sc;
    part._shadowColorImgRef = part.colorImg;
    return sc;
  }

  _ensureOffscreenBuffer(w, h) {
    if (typeof document === "undefined") {
      throw new Error("SpriteStackRenderer.drawEntity requires a browser Canvas DOM");
    }
    if (!this._bufCanvas) {
      this._bufCanvas = document.createElement("canvas");
      this._bufCtx = this._bufCanvas.getContext("2d", { willReadFrequently: true });
    }
    const needW = Math.max(8, Math.ceil(w));
    const needH = Math.max(8, Math.ceil(h));
    if (this._bufCanvas.width < needW || this._bufCanvas.height < needH) {
      this._bufCanvas.width = Math.max(this._bufCanvas.width, needW);
      this._bufCanvas.height = Math.max(this._bufCanvas.height, needH);
    }
    this._bufCtx.clearRect(0, 0, needW, needH);
    return { canvas: this._bufCanvas, ctx: this._bufCtx, w: needW, h: needH };
  }

  _resolveTeamRgb(teamColor) {
    if (!teamColor || teamColor === "original") return null;
    if (typeof teamColor === "string") {
      const k = teamColor.trim().toLowerCase();
      if (k in TEAM_COLOR_PRESETS) return TEAM_COLOR_PRESETS[k];
      const parsed = parseRgbaColor(teamColor);
      return parsed ? parsed.slice(0, 3) : null;
    }
    if (Array.isArray(teamColor) && teamColor.length >= 3) {
      return [Number(teamColor[0]) || 0, Number(teamColor[1]) || 0, Number(teamColor[2]) || 0];
    }
    return null;
  }

  _resolvePaletteLut(asset, opts) {
    const raw =
      opts && opts.paletteLock != null ? opts.paletteLock : asset?.paletteLock;
    if (!raw || typeof raw !== "object" || !raw.enabled) return null;
    const colors = Array.isArray(raw.colors) ? raw.colors : [];
    if (colors.length < 2) return null;
    return buildOklabPaletteLut32(colors);
  }

  /**
   * Ensure a part's lit/team-swapped composite atlas canvas matches current
   * lighting parameters. Cached per part so 60 FPS orbiting & animation do zero
   * per-frame pixel loops.
   */
  _getPartDrawable(part, asset, opts) {
    if (!part.colorImg) return null;

    const teamRgb = this._resolveTeamRgb(opts.teamColor);
    const wantSun = Boolean(opts.dynamicSun && part.normalImg);
    const wantEmissive = Boolean(opts.emissiveGlow && part.emissiveImg);
    const wantTeam = Boolean(teamRgb && part.teamImg);
    const paletteLut = this._resolvePaletteLut(asset, opts);
    const lut = paletteLut ? paletteLut.lut : null;

    if (!wantSun && !wantEmissive && !wantTeam && !lut) {
      return part.colorImg;
    }

    const az = Math.round(Number(opts.sunAzDeg) || 0);
    const el = Math.round(Number(opts.sunElevDeg) || 55);
    const conv = asset.normalConvention || "opengl";
    const lutKey = paletteLut ? paletteLut.key : "none";
    const sig = `${teamRgb ? teamRgb.join(",") : "0"}|${wantSun ? 1 : 0}|${az}|${el}|${wantEmissive ? 1 : 0}|${conv}|${lutKey}`;

    if (part._compCanvas && part._compSig === sig) {
      return part._compCanvas;
    }

    if (!part._dataExtracted) {
      part._colorData = extractImageData(part.colorImg);
      part._normalData = extractImageData(part.normalImg);
      part._emissiveData = extractImageData(part.emissiveImg);
      part._teamData = extractImageData(part.teamImg);
      part._dataExtracted = true;
    }

    if (!part._colorData) return part.colorImg;

    const w = part._colorData.width;
    const h = part._colorData.height;
    if (!part._compCanvas) {
      part._compCanvas = document.createElement("canvas");
      part._compCanvas.width = w;
      part._compCanvas.height = h;
      part._compCtx = part._compCanvas.getContext("2d");
    } else if (part._compCanvas.width !== w || part._compCanvas.height !== h) {
      part._compCanvas.width = w;
      part._compCanvas.height = h;
    }

    const ctx = part._compCtx;
    const outImg = ctx.createImageData(w, h);
    const dst = outImg.data;
    const src = part._colorData.data;
    const norm = wantSun && part._normalData ? part._normalData.data : null;
    const rawEmis = part._emissiveData ? part._emissiveData.data : null;
    const rawTeam = part._teamData ? part._teamData.data : null;
    const emis = wantEmissive ? rawEmis : null;
    const team = wantTeam ? rawTeam : null;

    const azRad = (az * Math.PI) / 180;
    const elRad = (el * Math.PI) / 180;
    const lx = Math.cos(elRad) * Math.cos(azRad);
    const ly = Math.cos(elRad) * Math.sin(azRad);
    const lz = Math.sin(elRad);
    const flipY = conv === "directx";

    const len = src.length;
    for (let i = 0; i < len; i += 4) {
      const a = src[i + 3];
      if (a === 0) continue;

      let r = src[i];
      let g = src[i + 1];
      let b = src[i + 2];

      // 1. Live Team Color Swap
      if (team && team[i + 3] > 0) {
        const tStr = team[i + 3] / 255;
        if (tStr > 0.02) {
          const lum = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
          const shade = 0.22 + 1.28 * lum;
          const hi = lum > 0.78 ? (lum - 0.78) * 140 : 0;
          const tr = Math.min(255, teamRgb[0] * shade + hi);
          const tg = Math.min(255, teamRgb[1] * shade + hi);
          const tb = Math.min(255, teamRgb[2] * shade + hi);
          const inv = 1 - tStr;
          r = r * inv + tr * tStr;
          g = g * inv + tg * tStr;
          b = b * inv + tb * tStr;
        }
      }

      // Emissive mask (protects lights from directional darkening)
      let emStr = 0;
      let er = 0;
      let eg = 0;
      let eb = 0;
      if (emis && emis[i + 3] > 0) {
        er = emis[i];
        eg = emis[i + 1];
        eb = emis[i + 2];
        emStr = emis[i + 3] / 255;
      }

      // 2. Dynamic Normal-Map Sun Shading
      if (norm && norm[i + 3] > 0) {
        const nx = norm[i] / 127.5 - 1.0;
        let ny = norm[i + 1] / 127.5 - 1.0;
        if (flipY) ny = -ny;
        const nz = norm[i + 2] / 127.5 - 1.0;
        const ndotl = Math.max(0, nx * lx + ny * ly + nz * lz);
        const rim = Math.max(0, 1.0 - Math.abs(nz)) * 0.08;
        const sunMul = 0.68 + 0.56 * ndotl + rim;
        const finalMul = sunMul * (1.0 - emStr) + emStr;
        r *= finalMul;
        g *= finalMul;
        b *= finalMul;
      }

      // 3. Emissive Glow Lift
      if (emStr > 0.04) {
        r += er * 0.36 * emStr;
        g += eg * 0.36 * emStr;
        b += eb * 0.36 * emStr;
      }

      // 4. Oklab 3D-LUT Palette Lock (protecting emissive > 0.15 and team_mask > 0.15)
      if (lut) {
        const emAlpha = rawEmis ? rawEmis[i + 3] : 0;
        const tmAlpha = rawTeam ? rawTeam[i + 3] : 0;
        if (emAlpha <= 38 && tmAlpha <= 38) {
          const ri = r >= 255 ? 255 : r <= 0 ? 0 : (r + 0.5) | 0;
          const gi = g >= 255 ? 255 : g <= 0 ? 0 : (g + 0.5) | 0;
          const bi = b >= 255 ? 255 : b <= 0 ? 0 : (b + 0.5) | 0;
          const lIdx = (((ri >> 3) << 10) | ((gi >> 3) << 5) | (bi >> 3)) * 3;
          r = lut[lIdx];
          g = lut[lIdx + 1];
          b = lut[lIdx + 2];
        }
      }

      dst[i] = r > 255 ? 255 : r < 0 ? 0 : r;
      dst[i + 1] = g > 255 ? 255 : g < 0 ? 0 : g;
      dst[i + 2] = b > 255 ? 255 : b < 0 ? 0 : b;
      dst[i + 3] = a;
    }

    ctx.putImageData(outImg, 0, 0);
    part._compSig = sig;
    return part._compCanvas;
  }

  _getPartLocalAngle(part, opts) {
    if (opts.partAngles && part.id in opts.partAngles) {
      return Number(opts.partAngles[part.id]) || 0;
    }
    const mt = part.motionType || "static";
    if (mt === "turret") return Number(opts.turretAngle) || 0;
    if (mt === "rotor") return Number(opts.rotorAngle) || 0;
    if (mt === "radar") return Number(opts.radarAngle) || 0;
    return 0;
  }

  /**
   * Draw a single stacked RTS entity onto `targetCtx` anchored at ground center
   * `(screenX, screenY)`.
   *
   * Uses a tight 1:1 native low-res offscreen buffer -> post-stack silhouette
   * outline -> integer upscale (`1x..6x`) so every rendered pixel is crisp with
   * zero mixels.
   *
   * @param {CanvasRenderingContext2D} targetCtx
   * @param {object} asset Asset from `loadStackedAsset*()` or `createProceduralStackedAsset()`
   * @param {number} screenX Ground center X on target canvas
   * @param {number} screenY Ground center Y on target canvas
   * @param {object} [options]
   * @returns {{ x: number, y: number, width: number, height: number, scale: number, bufW: number, bufH: number }}
   */
  drawEntity(targetCtx, asset, screenX, screenY, options = {}) {
    if (!targetCtx || !asset || !Array.isArray(asset.parts) || asset.parts.length === 0) {
      return { x: screenX, y: screenY, width: 0, height: 0, scale: 1, bufW: 0, bufH: 0 };
    }

    const opts = { ...this.defaults, ...options };
    const yawRad = Number(opts.yawRad) || 0;
    const entityAngle = Number(opts.entityAngle) || 0;
    const totalYaw = yawRad + entityAngle;
    const pitchRad = Math.max(0.25, Math.min(1.45, Number(opts.pitchRad ?? Math.PI / 4)));
    const squashY = Math.sin(pitchRad);
    const cosP = Math.cos(pitchRad);
    const cosY = Math.cos(totalYaw);
    const sinY = Math.sin(totalYaw);

    const integerMode = opts.integerScale !== false;
    const rawScale = Math.max(0.25, Number(opts.scale ?? 2));
    const effScale = integerMode ? Math.max(1, Math.min(6, Math.round(rawScale))) : rawScale;
    const crisp = integerMode ? true : opts.crispPixels !== false;

    const spacing = Math.max(0, Math.min(1, Number(opts.spacing ?? 1.0)));
    const zScale = Math.max(0.1, Number(opts.zScale ?? 1.0));
    const wW = Number(asset.workingSize?.[0] || 64);
    const wD = Number(asset.workingSize?.[1] || 64);
    const wH = Number(asset.workingSize?.[2] || 48);
    const maxZ = Math.max(1, Number(asset.sliceCount) || 1);

    const visibleSlices =
      opts.visibleSlices != null
        ? Math.max(1, Math.min(maxZ, Math.round(Number(opts.visibleSlices))))
        : maxZ;

    // 1:1 native pixel vertical step per slice
    const worldDzPerSlice =
      asset.canonicalDz > 0
        ? asset.canonicalDz * (zScale / (asset.baseZScale || 1.0))
        : (wH / Math.max(1, asset.baseSliceCount || maxZ)) * zScale;
    const nativeStep = worldDzPerSlice * cosP * spacing;
    const totalStackPx = (visibleSlices - 1) * nativeStep;

    const effShadowMode = this._resolveShadowMode(opts);

    // 1. Resolve hierarchy world transforms & compute tight 1:1 offscreen buffer bounds
    const outlineMode = String(opts.outlineMode || "off").toLowerCase();
    const outlineMargin = outlineMode === "4n" || outlineMode === "8n" ? 4 : 2;
    const useAngleCache =
      opts.angleCache !== false && spacing >= 0.999 && visibleSlices >= maxZ;

    let maxReachX = Math.hypot(wW, wD) * 0.52;
    let maxReachDownY = maxReachX * squashY;
    let maxReachUpY = maxReachX * squashY;

    const resolvedById = resolvePartHierarchyTransforms(
      asset.parts,
      (p) => evaluatePartMotion(p, opts),
      { unitState: opts.unitState || opts.state || null, recoilScale: 1.0 }
    );

    const rawEntries = [];
    for (let i = 0; i < asset.parts.length; i++) {
      const part = asset.parts[i];
      if (opts.partVisibility && opts.partVisibility[part.id] === false) continue;

      let drawable = null;
      if (useAngleCache) {
        if (!part.colorImg) continue;
      } else {
        drawable = this._getPartDrawable(part, asset, opts);
        if (!drawable) continue;
      }

      const node = resolvedById.get(part.id);
      const worldX = node ? node.worldX : 0;
      const worldY = node ? node.worldY : 0;
      const worldYaw = node ? node.worldYaw : 0;
      const anchorWorldX = node ? node.anchorWorldX : 0;
      const anchorWorldY = node ? node.anchorWorldY : 0;

      const rx = worldX * cosY - worldY * sinY;
      const ry = worldX * sinY + worldY * cosY;
      const anchorSortY = anchorWorldX * sinY + anchorWorldY * cosY;

      const maxCornerR = Math.hypot(
        Math.max(part.pivotXY[0], part.sliceW - part.pivotXY[0]),
        Math.max(part.pivotXY[1], part.sliceH - part.pivotXY[1])
      );

      maxReachX = Math.max(maxReachX, Math.abs(rx) + maxCornerR);
      maxReachDownY = Math.max(maxReachDownY, ry * squashY + maxCornerR * squashY);
      maxReachUpY = Math.max(maxReachUpY, -ry * squashY + maxCornerR * squashY);

      rawEntries.push({
        part,
        drawable,
        rx,
        ry,
        sortY: ry,
        anchorSortY,
        worldYaw,
        angle: totalYaw + worldYaw,
        effZOffset: node ? node.effZOffset : part.zOffset,
        scaleRatio: node ? node.scaleRatio : 1,
        frameIdx: node ? node.frameIdx : 0,
        slicesPerFrame: node ? node.slicesPerFrame : part.slicesPerFrame || part.sliceCount,
      });
    }

    if (rawEntries.length === 0) {
      return { x: screenX, y: screenY, width: 0, height: 0, scale: effScale, bufW: 0, bufH: 0 };
    }

    // Back-to-front part ordering with ancestor-aware local-anchor depth sorting
    const partCache = sortPartCacheAncestorAware(rawEntries, resolvedById);

    let minZ = 0;
    for (let i = 0; i < partCache.length; i++) {
      const entry = partCache[i];
      if (entry.effZOffset < minZ) minZ = entry.effZOffset;
    }
    maxReachDownY += Math.max(0, -minZ) * nativeStep;

    const pad = outlineMargin + 2;
    const bufCx = Math.ceil(maxReachX + pad);
    const bufCy = Math.ceil(maxReachUpY + totalStackPx + pad);
    const bufW = Math.ceil(bufCx + maxReachX + pad);
    const bufH = Math.ceil(bufCy + maxReachDownY + pad);

    if (effShadowMode === "oval") {
      this._drawOvalShadow(targetCtx, screenX, screenY, wW, wD, effScale, squashY, totalYaw, opts);
    }

    if (useAngleCache) {
      return this._drawEntityAngleCached(targetCtx, asset, screenX, screenY, opts, {
        totalYaw,
        cosY,
        sinY,
        pitchRad,
        squashY,
        effScale,
        crisp,
        integerMode,
        zScale,
        worldDzPerSlice,
        nativeStep,
        partCache,
        outlineMode,
        outlineMargin,
        effShadowMode,
        bufCx,
        bufCy,
        bufW,
        bufH,
      });
    }

    if (effShadowMode === "projected") {
      this._drawProjectedShadowLive(targetCtx, partCache, opts, {
        cosY,
        sinY,
        squashY,
        effScale,
        crisp,
        integerMode,
        worldDzPerSlice,
        spacing,
        minZ,
        visibleSlices,
        screenX,
        screenY,
      });
    }

    const { canvas: bufCanvas, ctx: bCtx } = this._ensureOffscreenBuffer(bufW, bufH);
    bCtx.imageSmoothingEnabled = false;

    // Sub-slice fill prevents Venetian-blind gaps at low pitch angles
    const subDraws =
      nativeStep > 0.001 ? Math.min(4, Math.max(1, Math.ceil(nativeStep / 0.95))) : 1;

    // 3. Stack all visible slices bottom-to-top onto 1:1 offscreen buffer
    for (let z = minZ; z < visibleSlices; z++) {
      const zY = z * nativeStep;

      for (let pi = 0; pi < partCache.length; pi++) {
        const entry = partCache[pi];
        const part = entry.part;
        const localZ = z - entry.effZOffset;
        if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
        const safePhysIdx = clampSliceIdx(part, physIdx);
        const col = safePhysIdx % part.gridCols;
        const row = Math.floor(safePhysIdx / part.gridCols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;
        const bx = bufCx + entry.rx;
        const byBase = bufCy + entry.ry * squashY;
        const drawX = crisp ? Math.round(bx) : bx;

        let lastDrawY = NaN;
        for (let s = 0; s < subDraws; s++) {
          const subOffset = (s / subDraws) * nativeStep;
          const rawDrawY = byBase - zY - subOffset;
          const drawY = crisp ? Math.round(rawDrawY) : rawDrawY;
          if (crisp) {
            if (drawY === lastDrawY) continue;
            lastDrawY = drawY;
          }
          bCtx.save();
          bCtx.translate(drawX, drawY);
          bCtx.scale(1, squashY);
          bCtx.rotate(entry.angle);
          if (entry.scaleRatio && entry.scaleRatio !== 1) {
            bCtx.scale(entry.scaleRatio, entry.scaleRatio);
          }
          bCtx.drawImage(
            entry.drawable,
            sxAtlas,
            syAtlas,
            part.sliceW,
            part.sliceH,
            -part.pivotXY[0],
            -part.pivotXY[1],
            part.sliceW,
            part.sliceH
          );
          bCtx.restore();
        }
      }
    }

    // 4. Post-Stack Silhouette Outline strictly on the 1:1 low-res buffer BEFORE upscale!
    if (outlineMode === "4n" || outlineMode === "8n") {
      const imgData = bCtx.getImageData(0, 0, bufW, bufH);
      applySilhouetteOutline(imgData, outlineMode, opts.outlineColor);
      bCtx.putImageData(imgData, 0, 0);
    }

    // 5. Blit crisp upscaled offscreen buffer to main target canvas
    const destW = integerMode ? bufW * effScale : bufW * effScale;
    const destH = integerMode ? bufH * effScale : bufH * effScale;
    const destX = integerMode
      ? Math.round(screenX - bufCx * effScale)
      : screenX - bufCx * effScale;
    const destY = integerMode
      ? Math.round(screenY - bufCy * effScale)
      : screenY - bufCy * effScale;

    targetCtx.save();
    targetCtx.imageSmoothingEnabled = !crisp;
    targetCtx.drawImage(bufCanvas, 0, 0, bufW, bufH, destX, destY, destW, destH);
    targetCtx.restore();

    // 6. Optional subtle additive emissive bloom pass on target canvas (does not bloat outline)
    if (opts.emissiveGlow) {
      let hasEmissive = false;
      for (let i = 0; i < partCache.length; i++) {
        if (partCache[i].part.emissiveImg) {
          hasEmissive = true;
          break;
        }
      }
      if (hasEmissive) {
        targetCtx.save();
        targetCtx.globalCompositeOperation = "lighter";
        targetCtx.globalAlpha = 0.22;
        targetCtx.imageSmoothingEnabled = !crisp;
        for (let z = minZ; z < visibleSlices; z += 2) {
          const zY = z * nativeStep;
          for (let pi = 0; pi < partCache.length; pi++) {
            const entry = partCache[pi];
            const part = entry.part;
            if (!part.emissiveImg) continue;
            const localZ = z - entry.effZOffset;
            if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

            const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
            const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
            const safePhysIdx = clampSliceIdx(part, physIdx);
            const col = safePhysIdx % part.gridCols;
            const row = Math.floor(safePhysIdx / part.gridCols);
            const sxAtlas = part.geom.originX + col * part.geom.strideX;
            const syAtlas = part.geom.originY + row * part.geom.strideY;
            const bx = bufCx + entry.rx;
            const byBase = bufCy + entry.ry * squashY;
            const drawX = crisp ? Math.round(bx) : bx;
            const drawY = crisp ? Math.round(byBase - zY) : byBase - zY;

            targetCtx.save();
            targetCtx.translate(
              destX + drawX * effScale,
              destY + drawY * effScale
            );
            targetCtx.scale(effScale, effScale * squashY);
            targetCtx.rotate(entry.angle);
            targetCtx.drawImage(
              part.emissiveImg,
              sxAtlas,
              syAtlas,
              part.sliceW,
              part.sliceH,
              -part.pivotXY[0],
              -part.pivotXY[1],
              part.sliceW,
              part.sliceH
            );
            targetCtx.restore();
          }
        }
        targetCtx.restore();
      }
    }

    return {
      x: destX,
      y: destY,
      width: destW,
      height: destH,
      scale: effScale,
      bufW,
      bufH,
    };
  }

  _drawOvalShadow(targetCtx, screenX, screenY, wW, wD, effScale, squashY, totalYaw, opts) {
    const sAlpha = Math.max(0, Math.min(0.85, Number(opts.shadowAlpha ?? 0.44)));
    if (sAlpha <= 0) return;
    const shadowColorInfo = this._resolveShadowColor(opts.shadowColor);
    const [sr, sg, sb] = shadowColorInfo.rgb;
    const shRx = Math.max(wW, wD) * 0.46 * effScale;
    const shRy = Math.min(wW, wD) * 0.46 * effScale;
    targetCtx.save();
    targetCtx.translate(screenX, screenY + 2 * effScale * 0.5);
    targetCtx.scale(1, squashY);
    targetCtx.rotate(totalYaw);
    const radMax = Math.max(shRx, shRy) * 1.15;
    const grad = targetCtx.createRadialGradient(0, 0, radMax * 0.12, 0, 0, radMax);
    grad.addColorStop(0, `rgba(${sr},${sg},${sb},${sAlpha})`);
    grad.addColorStop(0.65, `rgba(${sr},${sg},${sb},${(sAlpha * 0.45).toFixed(3)})`);
    grad.addColorStop(1, `rgba(${sr},${sg},${sb},0)`);
    targetCtx.fillStyle = grad;
    targetCtx.scale(shRx / Math.max(1, radMax), shRy / Math.max(1, radMax));
    targetCtx.beginPath();
    targetCtx.arc(0, 0, radMax, 0, Math.PI * 2);
    targetCtx.fill();
    targetCtx.restore();
  }

  _drawProjectedShadowLive(targetCtx, partCache, opts, state) {
    const sAlpha = Math.max(0, Math.min(0.85, Number(opts.shadowAlpha ?? 0.44)));
    if (sAlpha <= 0) return;

    const {
      cosY,
      sinY,
      squashY,
      effScale,
      crisp,
      integerMode,
      worldDzPerSlice,
      spacing,
      minZ,
      visibleSlices,
      screenX,
      screenY,
    } = state;

    const throwVec = computeShadowThrowVector(opts.sunAzDeg, opts.sunElevDeg);
    const kRotX = throwVec.kX * cosY - throwVec.kY * sinY;
    const kRotY = throwVec.kX * sinY + throwVec.kY * cosY;
    const shadowColorInfo = this._resolveShadowColor(opts.shadowColor);
    const dzSpacing = worldDzPerSlice * spacing;

    let minX = 0;
    let maxX = 0;
    let minY = 0;
    let maxY = 0;
    let anyPart = false;

    for (let pi = 0; pi < partCache.length; pi++) {
      const entry = partCache[pi];
      const part = entry.part;
      const shAtlas = this._getPartShadowCanvas(part);
      if (!shAtlas) continue;
      entry.shadowCanvas = shAtlas;

      const zStart = Math.max(minZ, entry.effZOffset);
      const zEnd = Math.min(visibleSlices - 1, entry.effZOffset + entry.slicesPerFrame - 1);
      if (zEnd < zStart) continue;
      anyPart = true;

      const sr = entry.scaleRatio || 1;
      const partR =
        Math.hypot(
          Math.max(part.pivotXY[0], part.sliceW - part.pivotXY[0]),
          Math.max(part.pivotXY[1], part.sliceH - part.pivotXY[1])
        ) * sr;

      const zMinPhys = zStart * dzSpacing;
      const zMaxPhys = (zEnd + 1) * dzSpacing;
      const xA = entry.rx + zMinPhys * kRotX;
      const xB = entry.rx + zMaxPhys * kRotX;
      const yA = (entry.ry + zMinPhys * kRotY) * squashY;
      const yB = (entry.ry + zMaxPhys * kRotY) * squashY;

      minX = Math.min(minX, Math.min(xA, xB) - partR);
      maxX = Math.max(maxX, Math.max(xA, xB) + partR);
      minY = Math.min(minY, Math.min(yA, yB) - partR * squashY);
      maxY = Math.max(maxY, Math.max(yA, yB) + partR * squashY);
    }
    if (!anyPart) return;

    const shPad = 4;
    const shBufCx = Math.ceil(Math.max(4, -minX + shPad));
    const shBufCy = Math.ceil(Math.max(4, -minY + shPad));
    const shBufW = Math.ceil(shBufCx + Math.max(4, maxX + shPad));
    const shBufH = Math.ceil(shBufCy + Math.max(4, maxY + shPad));

    const { canvas: shBuf, ctx: sCtx } = this._ensureShadowBuffer(shBufW, shBufH);
    sCtx.imageSmoothingEnabled = false;

    const shadowStepPx = Math.hypot(dzSpacing * kRotX, dzSpacing * kRotY * squashY);
    const shSubDraws =
      shadowStepPx > 0.001 ? Math.min(4, Math.max(1, Math.ceil(shadowStepPx / 0.95))) : 1;

    for (let z = minZ; z < visibleSlices; z++) {
      for (let pi = 0; pi < partCache.length; pi++) {
        const entry = partCache[pi];
        const part = entry.part;
        const shAtlas = entry.shadowCanvas;
        if (!shAtlas) continue;

        const localZ = z - entry.effZOffset;
        if (localZ < 0 || localZ >= entry.slicesPerFrame) continue;

        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
        const safePhysIdx = clampSliceIdx(part, physIdx);
        const col = safePhysIdx % part.gridCols;
        const row = Math.floor(safePhysIdx / part.gridCols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;

        let lastDrawX = NaN;
        let lastDrawY = NaN;
        for (let s = 0; s < shSubDraws; s++) {
          const zPhys = (z + s / shSubDraws) * dzSpacing;
          const rawDrawX = shBufCx + entry.rx + zPhys * kRotX;
          const rawDrawY = shBufCy + (entry.ry + zPhys * kRotY) * squashY;
          const drawX = crisp ? Math.round(rawDrawX) : rawDrawX;
          const drawY = crisp ? Math.round(rawDrawY) : rawDrawY;
          if (crisp) {
            if (drawX === lastDrawX && drawY === lastDrawY) continue;
            lastDrawX = drawX;
            lastDrawY = drawY;
          }
          sCtx.save();
          sCtx.translate(drawX, drawY);
          sCtx.scale(1, squashY);
          sCtx.rotate(entry.angle);
          if (entry.scaleRatio && entry.scaleRatio !== 1) {
            sCtx.scale(entry.scaleRatio, entry.scaleRatio);
          }
          sCtx.drawImage(
            shAtlas,
            sxAtlas,
            syAtlas,
            part.sliceW,
            part.sliceH,
            -part.pivotXY[0],
            -part.pivotXY[1],
            part.sliceW,
            part.sliceH
          );
          sCtx.restore();
        }
      }
    }

    if (!shadowColorInfo.isBlack) {
      sCtx.save();
      sCtx.globalCompositeOperation = "source-in";
      sCtx.fillStyle = shadowColorInfo.css;
      sCtx.fillRect(0, 0, shBufW, shBufH);
      sCtx.restore();
    }

    const shDestX = integerMode
      ? Math.round(screenX - shBufCx * effScale)
      : screenX - shBufCx * effScale;
    const shDestY = integerMode
      ? Math.round(screenY - shBufCy * effScale)
      : screenY - shBufCy * effScale;

    targetCtx.save();
    targetCtx.globalAlpha *= sAlpha;
    targetCtx.imageSmoothingEnabled = !crisp;
    targetCtx.drawImage(
      shBuf,
      0,
      0,
      shBufW,
      shBufH,
      shDestX,
      shDestY,
      shBufW * effScale,
      shBufH * effScale
    );
    targetCtx.restore();
  }

  _buildPartShadowAngleCacheEntry(
    part,
    shAtlas,
    entry,
    quantAngleRad,
    quantTotalYawRad,
    squashY,
    worldDzPerSlice,
    throwVec,
    shadowColorInfo,
    crisp
  ) {
    if (typeof document === "undefined") {
      throw new Error("SpriteStackRenderer.drawEntity requires a browser Canvas DOM");
    }
    const sr = entry.scaleRatio || 1;
    const maxCornerR =
      Math.hypot(
        Math.max(part.pivotXY[0], part.sliceW - part.pivotXY[0]),
        Math.max(part.pivotXY[1], part.sliceH - part.pivotXY[1])
      ) * sr;

    const cosTY = Math.cos(quantTotalYawRad);
    const sinTY = Math.sin(quantTotalYawRad);
    const kRotX = throwVec.kX * cosTY - throwVec.kY * sinTY;
    const kRotY = throwVec.kX * sinTY + throwVec.kY * cosTY;

    const maxLocalZPhys = Math.max(1, entry.slicesPerFrame) * worldDzPerSlice;
    const endX = maxLocalZPhys * kRotX;
    const endY = maxLocalZPhys * kRotY * squashY;

    const pad = 3;
    const minX = Math.min(0, endX) - maxCornerR;
    const maxX = Math.max(0, endX) + maxCornerR;
    const minY = Math.min(0, endY) - maxCornerR * squashY;
    const maxY = Math.max(0, endY) + maxCornerR * squashY;

    const bufCx = Math.ceil(Math.max(3, -minX + pad));
    const bufCy = Math.ceil(Math.max(3, -minY + pad));
    const bufW = Math.max(8, Math.ceil(bufCx + Math.max(3, maxX + pad)));
    const bufH = Math.max(8, Math.ceil(bufCy + Math.max(3, maxY + pad)));

    const canvas = document.createElement("canvas");
    canvas.width = bufW;
    canvas.height = bufH;
    const pCtx = canvas.getContext("2d");
    pCtx.imageSmoothingEnabled = false;

    const shadowStepPx = Math.hypot(worldDzPerSlice * kRotX, worldDzPerSlice * kRotY * squashY);
    const shSubDraws =
      shadowStepPx > 0.001 ? Math.min(4, Math.max(1, Math.ceil(shadowStepPx / 0.95))) : 1;

    let lastDrawX = NaN;
    let lastDrawY = NaN;
    for (let localZ = 0; localZ < entry.slicesPerFrame; localZ++) {
      const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
      const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
      const safePhysIdx = clampSliceIdx(part, physIdx);
      const col = safePhysIdx % part.gridCols;
      const row = Math.floor(safePhysIdx / part.gridCols);
      const sxAtlas = part.geom.originX + col * part.geom.strideX;
      const syAtlas = part.geom.originY + row * part.geom.strideY;

      for (let s = 0; s < shSubDraws; s++) {
        const zPhys = (localZ + s / shSubDraws) * worldDzPerSlice;
        const rawDrawX = bufCx + zPhys * kRotX;
        const rawDrawY = bufCy + zPhys * kRotY * squashY;
        const drawX = crisp ? Math.round(rawDrawX) : rawDrawX;
        const drawY = crisp ? Math.round(rawDrawY) : rawDrawY;
        if (crisp) {
          if (drawX === lastDrawX && drawY === lastDrawY) continue;
          lastDrawX = drawX;
          lastDrawY = drawY;
        }
        pCtx.save();
        pCtx.translate(drawX, drawY);
        pCtx.scale(1, squashY);
        pCtx.rotate(quantAngleRad);
        if (sr !== 1) {
          pCtx.scale(sr, sr);
        }
        pCtx.drawImage(
          shAtlas,
          sxAtlas,
          syAtlas,
          part.sliceW,
          part.sliceH,
          -part.pivotXY[0],
          -part.pivotXY[1],
          part.sliceW,
          part.sliceH
        );
        pCtx.restore();
      }
    }

    if (!shadowColorInfo.isBlack) {
      pCtx.save();
      pCtx.globalCompositeOperation = "source-in";
      pCtx.fillStyle = shadowColorInfo.css;
      pCtx.fillRect(0, 0, bufW, bufH);
      pCtx.restore();
    }

    return { canvas, bufW, bufH, bufCx, bufCy };
  }

  _buildPartAngleCacheEntry(
    part,
    drawable,
    entry,
    quantAngleRad,
    squashY,
    nativeStep,
    subDraws,
    outlineMode,
    outlineMargin,
    crisp,
    opts
  ) {
    if (typeof document === "undefined") {
      throw new Error("SpriteStackRenderer.drawEntity requires a browser Canvas DOM");
    }
    const sr = entry.scaleRatio || 1;
    const maxCornerR =
      Math.hypot(
        Math.max(part.pivotXY[0], part.sliceW - part.pivotXY[0]),
        Math.max(part.pivotXY[1], part.sliceH - part.pivotXY[1])
      ) * sr;
    const partStackPx = Math.max(0, entry.slicesPerFrame - 1) * nativeStep;
    const pad = outlineMargin + 2;
    const bufCx = Math.ceil(maxCornerR + pad);
    const bufCy = Math.ceil(maxCornerR * squashY + partStackPx + pad);
    const bufW = Math.max(8, Math.ceil(bufCx + maxCornerR + pad));
    const bufH = Math.max(8, Math.ceil(bufCy + maxCornerR * squashY + pad));

    const canvas = document.createElement("canvas");
    canvas.width = bufW;
    canvas.height = bufH;
    const pCtx =
      canvas.getContext("2d", {
        willReadFrequently: outlineMode === "4n" || outlineMode === "8n",
      }) || canvas.getContext("2d");
    pCtx.imageSmoothingEnabled = false;

    const drawX = bufCx;
    let lastDrawY = NaN;
    for (let localZ = 0; localZ < entry.slicesPerFrame; localZ++) {
      const zY = localZ * nativeStep;
      const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
      const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
      const safePhysIdx = clampSliceIdx(part, physIdx);
      const col = safePhysIdx % part.gridCols;
      const row = Math.floor(safePhysIdx / part.gridCols);
      const sxAtlas = part.geom.originX + col * part.geom.strideX;
      const syAtlas = part.geom.originY + row * part.geom.strideY;

      for (let s = 0; s < subDraws; s++) {
        const subOffset = (s / subDraws) * nativeStep;
        const rawDrawY = bufCy - zY - subOffset;
        const drawY = crisp ? Math.round(rawDrawY) : rawDrawY;
        if (crisp) {
          if (drawY === lastDrawY) continue;
          lastDrawY = drawY;
        }
        pCtx.save();
        pCtx.translate(drawX, drawY);
        pCtx.scale(1, squashY);
        pCtx.rotate(quantAngleRad);
        if (sr !== 1) {
          pCtx.scale(sr, sr);
        }
        pCtx.drawImage(
          drawable,
          sxAtlas,
          syAtlas,
          part.sliceW,
          part.sliceH,
          -part.pivotXY[0],
          -part.pivotXY[1],
          part.sliceW,
          part.sliceH
        );
        pCtx.restore();
      }
    }

    if (outlineMode === "4n" || outlineMode === "8n") {
      const imgData = pCtx.getImageData(0, 0, bufW, bufH);
      applySilhouetteOutline(imgData, outlineMode, opts.outlineColor);
      pCtx.putImageData(imgData, 0, 0);
    }

    if (opts.emissiveGlow !== false && part.emissiveImg) {
      pCtx.save();
      pCtx.globalCompositeOperation = "lighter";
      pCtx.globalAlpha = 0.22;
      pCtx.imageSmoothingEnabled = false;
      for (let localZ = 0; localZ < entry.slicesPerFrame; localZ += 2) {
        const zY = localZ * nativeStep;
        const atlasSliceIdx = entry.frameIdx * entry.slicesPerFrame + localZ;
        const physIdx = (part.zRemapLut && atlasSliceIdx < part.zRemapLut.length) ? part.zRemapLut[atlasSliceIdx] : atlasSliceIdx;
        const safePhysIdx = clampSliceIdx(part, physIdx);
        const col = safePhysIdx % part.gridCols;
        const row = Math.floor(safePhysIdx / part.gridCols);
        const sxAtlas = part.geom.originX + col * part.geom.strideX;
        const syAtlas = part.geom.originY + row * part.geom.strideY;
        const drawY = crisp ? Math.round(bufCy - zY) : bufCy - zY;

        pCtx.save();
        pCtx.translate(drawX, drawY);
        pCtx.scale(1, squashY);
        pCtx.rotate(quantAngleRad);
        if (sr !== 1) {
          pCtx.scale(sr, sr);
        }
        pCtx.drawImage(
          part.emissiveImg,
          sxAtlas,
          syAtlas,
          part.sliceW,
          part.sliceH,
          -part.pivotXY[0],
          -part.pivotXY[1],
          part.sliceW,
          part.sliceH
        );
        pCtx.restore();
      }
      pCtx.restore();
    }

    return { canvas, bufW, bufH, bufCx, bufCy };
  }

  _orderPartCacheZTiered(partCache) {
    if (!Array.isArray(partCache) || partCache.length <= 1) return partCache;
    const indexed = partCache.map((entry, idx) => ({
      entry,
      idx,
      z: Number(entry.effZOffset) || 0,
    }));
    indexed.sort((a, b) => a.z - b.z || a.idx - b.idx);

    const ordered = [];
    let tierStart = 0;
    let tierAnchorZ = indexed[0].z;
    for (let i = 1; i <= indexed.length; i++) {
      if (i === indexed.length || indexed[i].z - tierAnchorZ > 2) {
        const tier = indexed.slice(tierStart, i);
        tier.sort((a, b) => a.idx - b.idx);
        for (let k = 0; k < tier.length; k++) {
          ordered.push(tier[k].entry);
        }
        if (i < indexed.length) {
          tierStart = i;
          tierAnchorZ = indexed[i].z;
        }
      }
    }
    return ordered;
  }

  _drawEntityAngleCached(targetCtx, asset, screenX, screenY, opts, state) {
    const {
      totalYaw,
      cosY,
      sinY,
      pitchRad,
      squashY,
      effScale,
      crisp,
      integerMode,
      zScale,
      worldDzPerSlice,
      nativeStep,
      partCache,
      outlineMode,
      outlineMargin,
      effShadowMode,
      bufCx,
      bufCy,
      bufW,
      bufH,
    } = state;

    const steps = Math.max(4, Math.round(Number(opts.angleSteps) || 32));
    const stepRad = (Math.PI * 2) / steps;
    const maxEntries = Math.max(16, Math.round(Number(opts.angleCacheMaxEntries) || 256));
    const assetKey = asset.assetId || asset.id || "asset";
    const pitchQ = Math.round(pitchRad * 1000);
    const zScaleQ = Math.round(zScale * 100);

    let outlineColorKey = "none";
    if (outlineMode === "4n" || outlineMode === "8n") {
      const oc = parseRgbaColor(opts.outlineColor);
      outlineColorKey = oc ? oc.join(",") : String(opts.outlineColor ?? "default");
    }

    const teamRgb = this._resolveTeamRgb(opts.teamColor);
    const teamKey = teamRgb ? teamRgb.join(",") : "original";
    const sunKey = opts.dynamicSun
      ? `${Math.round(Number(opts.sunAzDeg ?? 45))}:${Math.round(Number(opts.sunElevDeg ?? 55))}`
      : "static";
    const emisKey = opts.emissiveGlow !== false ? 1 : 0;
    const paletteLut = this._resolvePaletteLut(asset, opts);
    const lutKey = opts.paletteLutKey || (paletteLut ? paletteLut.key : "none");
    const subDraws =
      nativeStep > 0.001 ? Math.min(4, Math.max(1, Math.ceil(nativeStep / 0.95))) : 1;
    const blitParts = this._orderPartCacheZTiered(partCache);

    if (effShadowMode === "projected") {
      const sAlpha = Math.max(0, Math.min(0.85, Number(opts.shadowAlpha ?? 0.44)));
      if (sAlpha > 0) {
        const throwVec = computeShadowThrowVector(opts.sunAzDeg, opts.sunElevDeg);
        const shadowColorInfo = this._resolveShadowColor(opts.shadowColor);
        const shSunAzQ = Math.round(Number(opts.sunAzDeg ?? 45));
        const shSunElQ = Math.round(throwVec.elevDeg);
        const qTotalYaw = ((Math.round(totalYaw / stepRad) % steps) + steps) % steps;
        const quantTotalYawRad = qTotalYaw * stepRad;
        const kRotXExact = throwVec.kX * cosY - throwVec.kY * sinY;
        const kRotYExact = throwVec.kX * sinY + throwVec.kY * cosY;

        const shPlacements = [];
        let shMinX = 0;
        let shMaxX = 0;
        let shMinY = 0;
        let shMaxY = 0;

        for (let i = 0; i < blitParts.length; i++) {
          const entry = blitParts[i];
          const part = entry.part;
          const partTotalAngle = totalYaw + entry.worldYaw;
          const qAngle = ((Math.round(partTotalAngle / stepRad) % steps) + steps) % steps;
          const quantAngleRad = qAngle * stepRad;
          const srTag =
            entry.scaleRatio && entry.scaleRatio !== 1
              ? `|sr=${Math.round(entry.scaleRatio * 1000)}`
              : "";
          const shSunKey =
            qTotalYaw === qAngle
              ? `${shSunAzQ}:${shSunElQ}`
              : `${shSunAzQ}:${shSunElQ}:ty=${qTotalYaw}`;

          const shKey =
            [
              assetKey,
              part.id,
              `${steps}:${qAngle}`,
              entry.frameIdx,
              pitchQ,
              zScaleQ,
              shSunKey,
              shadowColorInfo.key,
            ].join("|") + srTag;

          let cachedSh = this._shadowAngleCache.get(shKey);
          if (cachedSh) {
            this._shadowAngleCache.delete(shKey);
            this._shadowAngleCache.set(shKey, cachedSh);
            this._shadowAngleCacheHits++;
          } else {
            this._shadowAngleCacheMisses++;
            const shAtlas = this._getPartShadowCanvas(part);
            if (!shAtlas) continue;
            cachedSh = this._buildPartShadowAngleCacheEntry(
              part,
              shAtlas,
              entry,
              quantAngleRad,
              quantTotalYawRad,
              squashY,
              worldDzPerSlice,
              throwVec,
              shadowColorInfo,
              crisp
            );
            this._shadowAngleCache.set(shKey, cachedSh);
            while (this._shadowAngleCache.size > maxEntries) {
              const oldestShKey = this._shadowAngleCache.keys().next().value;
              if (oldestShKey === undefined) break;
              this._shadowAngleCache.delete(oldestShKey);
            }
          }

          const effZPhys = entry.effZOffset * worldDzPerSlice;
          const rawOffX = entry.rx + effZPhys * kRotXExact;
          const rawOffY = (entry.ry + effZPhys * kRotYExact) * squashY;
          const offX = crisp ? Math.round(rawOffX) : rawOffX;
          const offY = crisp ? Math.round(rawOffY) : rawOffY;
          const left = offX - cachedSh.bufCx;
          const top = offY - cachedSh.bufCy;
          shMinX = Math.min(shMinX, left);
          shMaxX = Math.max(shMaxX, left + cachedSh.bufW);
          shMinY = Math.min(shMinY, top);
          shMaxY = Math.max(shMaxY, top + cachedSh.bufH);
          shPlacements.push({ cachedSh, left, top });
        }

        if (shPlacements.length > 0) {
          const shBufCx = Math.ceil(Math.max(2, -shMinX + 2));
          const shBufCy = Math.ceil(Math.max(2, -shMinY + 2));
          const shBufW = Math.ceil(shBufCx + Math.max(2, shMaxX + 2));
          const shBufH = Math.ceil(shBufCy + Math.max(2, shMaxY + 2));
          const { canvas: shBuf, ctx: sCtx } = this._ensureShadowBuffer(shBufW, shBufH);
          sCtx.imageSmoothingEnabled = false;

          for (let i = 0; i < shPlacements.length; i++) {
            const pl = shPlacements[i];
            sCtx.drawImage(
              pl.cachedSh.canvas,
              shBufCx + pl.left,
              shBufCy + pl.top
            );
          }

          const shDestX = integerMode
            ? Math.round(screenX - shBufCx * effScale)
            : screenX - shBufCx * effScale;
          const shDestY = integerMode
            ? Math.round(screenY - shBufCy * effScale)
            : screenY - shBufCy * effScale;

          targetCtx.save();
          targetCtx.globalAlpha *= sAlpha;
          targetCtx.imageSmoothingEnabled = !crisp;
          targetCtx.drawImage(
            shBuf,
            0,
            0,
            shBufW,
            shBufH,
            shDestX,
            shDestY,
            shBufW * effScale,
            shBufH * effScale
          );
          targetCtx.restore();
        }
      }
    }

    for (let i = 0; i < blitParts.length; i++) {
      const entry = blitParts[i];
      const part = entry.part;
      const partTotalAngle = totalYaw + entry.worldYaw;
      const qAngle = ((Math.round(partTotalAngle / stepRad) % steps) + steps) % steps;
      const quantAngleRad = qAngle * stepRad;
      const srTag = entry.scaleRatio && entry.scaleRatio !== 1 ? `|sr=${Math.round(entry.scaleRatio * 1000)}` : "";

      const key =
        [
          assetKey,
          part.id,
          `${steps}:${qAngle}`,
          entry.frameIdx,
          pitchQ,
          zScaleQ,
          outlineMode,
          outlineColorKey,
          teamKey,
          sunKey,
          emisKey,
          lutKey,
        ].join("|") + srTag;

      let cached = this._angleCache.get(key);
      if (cached) {
        this._angleCache.delete(key);
        this._angleCache.set(key, cached);
        this._angleCacheHits++;
      } else {
        this._angleCacheMisses++;
        const drawable = this._getPartDrawable(part, asset, opts);
        if (!drawable) continue;
        cached = this._buildPartAngleCacheEntry(
          part,
          drawable,
          entry,
          quantAngleRad,
          squashY,
          nativeStep,
          subDraws,
          outlineMode,
          outlineMargin,
          crisp,
          opts
        );
        this._angleCache.set(key, cached);
        while (this._angleCache.size > maxEntries) {
          const oldestKey = this._angleCache.keys().next().value;
          if (oldestKey === undefined) break;
          this._angleCache.delete(oldestKey);
        }
      }

      const rawPartScreenX = screenX + entry.rx * effScale;
      const rawPartScreenY =
        screenY + (entry.ry * squashY - entry.effZOffset * nativeStep) * effScale;
      const partScreenX = crisp ? Math.round(rawPartScreenX) : rawPartScreenX;
      const partScreenY = crisp ? Math.round(rawPartScreenY) : rawPartScreenY;
      const blitX = crisp
        ? Math.round(partScreenX - cached.bufCx * effScale)
        : partScreenX - cached.bufCx * effScale;
      const blitY = crisp
        ? Math.round(partScreenY - cached.bufCy * effScale)
        : partScreenY - cached.bufCy * effScale;

      targetCtx.save();
      targetCtx.imageSmoothingEnabled = !crisp;
      targetCtx.drawImage(
        cached.canvas,
        0,
        0,
        cached.bufW,
        cached.bufH,
        blitX,
        blitY,
        cached.bufW * effScale,
        cached.bufH * effScale
      );
      targetCtx.restore();
    }

    const destW = bufW * effScale;
    const destH = bufH * effScale;
    const destX = integerMode ? Math.round(screenX - bufCx * effScale) : screenX - bufCx * effScale;
    const destY = integerMode ? Math.round(screenY - bufCy * effScale) : screenY - bufCy * effScale;

    return {
      x: destX,
      y: destY,
      width: destW,
      height: destH,
      scale: effScale,
      bufW,
      bufH,
    };
  }

  getSocketWorldPos(asset, socketId, opts = {}) {
    return getSocketWorldPos(asset, socketId, { ...this.defaults, ...opts });
  }

  getSocketScreenPos(asset, socketId, screenX, screenY, opts = {}) {
    return getSocketScreenPos(asset, socketId, screenX, screenY, { ...this.defaults, ...opts });
  }

  triggerFire(asset, unitState, opts = {}) {
    return triggerFire(asset, unitState, { ...this.defaults, ...opts });
  }
}

// ---------------------------------------------------------------------------
// 6. Universal 2D Motion Controllers & Pixel-Snapped FX Helpers (v1.6.6)
//    Pure-JS parity mirror of adapters/godot/SpriteStackMotion2D.gd
// ---------------------------------------------------------------------------

const MOTION_TAU = Math.PI * 2.0;
const MOTION_MAX_SUBSTEP = 0.02;
const MOTION_MAX_DT = 0.25;

function _motionSafeF(v, fallback = 0.0) {
  return typeof v === "number" && Number.isFinite(v) ? v : fallback;
}

function _motionSafeDt(dt) {
  if (typeof dt !== "number" || !Number.isFinite(dt) || dt <= 0.0) return 0.0;
  return dt > MOTION_MAX_DT ? MOTION_MAX_DT : dt;
}

function _motionSafeVec2(v, fbX = 0.0, fbY = 0.0) {
  if (Array.isArray(v)) {
    return { x: _motionSafeF(v[0], fbX), y: _motionSafeF(v[1], fbY) };
  }
  if (v && typeof v === "object") {
    return { x: _motionSafeF(v.x, fbX), y: _motionSafeF(v.y, fbY) };
  }
  return { x: fbX, y: fbY };
}

function _motionSafeVec3(v, fbX = 0.0, fbY = 0.0, fbZ = 0.0) {
  if (Array.isArray(v)) {
    return {
      x: _motionSafeF(v[0], fbX),
      y: _motionSafeF(v[1], fbY),
      z: _motionSafeF(v[2], fbZ),
    };
  }
  if (v && typeof v === "object") {
    return {
      x: _motionSafeF(v.x, fbX),
      y: _motionSafeF(v.y, fbY),
      z: _motionSafeF(v.z, fbZ),
    };
  }
  return { x: fbX, y: fbY, z: fbZ };
}

function _motionClamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

function _motionLerp(a, b, t) {
  return a + (b - a) * t;
}

function _motionFposmod(x, m) {
  const sm = Math.max(1e-9, m);
  const r = x % sm;
  return r < 0 ? r + sm : r;
}

function _motionWrapPi(rad) {
  if (typeof rad !== "number" || !Number.isFinite(rad)) return 0.0;
  return _motionFposmod(rad + Math.PI, MOTION_TAU) - Math.PI;
}

function _motionDegToRad(deg) {
  return (deg * Math.PI) / 180.0;
}

function _motionSmoothstep(edge0, edge1, x) {
  const sx = _motionSafeF(x, 0.0);
  if (edge1 <= edge0 + 1e-6) return sx >= edge1 ? 1.0 : 0.0;
  const t = _motionClamp((sx - edge0) / (edge1 - edge0), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

function _motionMoveToward(cur, tgt, maxDelta) {
  if (Math.abs(tgt - cur) <= maxDelta) return tgt;
  return cur + Math.sign(tgt - cur) * maxDelta;
}

function _motionEvalHeight(heightFn, x, y, fallback = 0.0) {
  if (typeof heightFn !== "function") return fallback;
  const v = heightFn(x, y);
  return typeof v === "number" && Number.isFinite(v) ? v : fallback;
}

/**
 * t3ssel8r pole-matched 1D second-order spring dynamics with substepping (h <= 0.02s).
 */
export class SecondOrderScalar {
  constructor(f = 2.5, z = 0.65, r = 0.0, initial = 0.0) {
    this.f = 2.5;
    this.z = 0.65;
    this.r = 0.0;
    this.k1 = 0.0;
    this.k2 = 0.0;
    this.k3 = 0.0;
    this.xp = 0.0;
    this.y = 0.0;
    this.yd = 0.0;
    this.setParams(f, z, r);
    this.reset(initial);
  }

  setParams(f, z, r) {
    this.f = Math.max(1e-4, _motionSafeF(f, 2.5));
    this.z = Math.max(0.0, _motionSafeF(z, 0.65));
    this.r = _motionSafeF(r, 0.0);
    const w = MOTION_TAU * this.f;
    this.k1 = this.z / (Math.PI * this.f);
    this.k2 = 1.0 / (w * w);
    this.k3 = (this.r * this.z) / w;
  }

  reset(val = 0.0) {
    const sv = _motionSafeF(val, 0.0);
    this.xp = sv;
    this.y = sv;
    this.yd = 0.0;
  }

  step(target, dt, targetVelOpt = NaN) {
    const safeTarget = _motionSafeF(target, _motionSafeF(this.xp, 0.0));
    if (!Number.isFinite(this.y)) this.y = safeTarget;
    if (!Number.isFinite(this.yd)) this.yd = 0.0;
    if (!Number.isFinite(this.xp)) this.xp = safeTarget;

    const safeDt = _motionSafeDt(dt);
    if (safeDt <= 1e-9) return this.y;

    const xd =
      typeof targetVelOpt === "number" && Number.isFinite(targetVelOpt)
        ? targetVelOpt
        : (safeTarget - this.xp) / safeDt;
    this.xp = safeTarget;

    const steps = Math.max(1, Math.ceil(safeDt / MOTION_MAX_SUBSTEP));
    const h = safeDt / steps;
    const k2Stable = Math.max(this.k2, h * h * 0.5 + h * this.k1 * 0.5, h * this.k1);
    for (let i = 0; i < steps; i++) {
      this.y = this.y + h * this.yd;
      this.yd = this.yd + (h * (safeTarget + this.k3 * xd - this.y - this.k1 * this.yd)) / k2Stable;
      if (!Number.isFinite(this.y) || !Number.isFinite(this.yd)) {
        this.y = safeTarget;
        this.yd = 0.0;
        break;
      }
    }
    return this.y;
  }
}

/**
 * t3ssel8r pole-matched 2D second-order spring dynamics with substepping (h <= 0.02s).
 */
export class SecondOrderVec2 {
  constructor(f = 2.5, z = 0.65, r = 0.0, initial = { x: 0.0, y: 0.0 }) {
    this.f = 2.5;
    this.z = 0.65;
    this.r = 0.0;
    this.k1 = 0.0;
    this.k2 = 0.0;
    this.k3 = 0.0;
    this.xp = { x: 0.0, y: 0.0 };
    this.y = { x: 0.0, y: 0.0 };
    this.yd = { x: 0.0, y: 0.0 };
    this.setParams(f, z, r);
    this.reset(initial);
  }

  setParams(f, z, r) {
    this.f = Math.max(1e-4, _motionSafeF(f, 2.5));
    this.z = Math.max(0.0, _motionSafeF(z, 0.65));
    this.r = _motionSafeF(r, 0.0);
    const w = MOTION_TAU * this.f;
    this.k1 = this.z / (Math.PI * this.f);
    this.k2 = 1.0 / (w * w);
    this.k3 = (this.r * this.z) / w;
  }

  reset(val = { x: 0.0, y: 0.0 }) {
    const sv = _motionSafeVec2(val, 0.0, 0.0);
    this.xp = { x: sv.x, y: sv.y };
    this.y = { x: sv.x, y: sv.y };
    this.yd = { x: 0.0, y: 0.0 };
  }

  step(target, dt, targetVelOpt = null) {
    const fbX = _motionSafeF(this.xp?.x, 0.0);
    const fbY = _motionSafeF(this.xp?.y, 0.0);
    const safeTarget = _motionSafeVec2(target, fbX, fbY);
    if (!Number.isFinite(this.y.x) || !Number.isFinite(this.y.y)) {
      this.y.x = safeTarget.x;
      this.y.y = safeTarget.y;
    }
    if (!Number.isFinite(this.yd.x) || !Number.isFinite(this.yd.y)) {
      this.yd.x = 0.0;
      this.yd.y = 0.0;
    }
    if (!Number.isFinite(this.xp.x) || !Number.isFinite(this.xp.y)) {
      this.xp.x = safeTarget.x;
      this.xp.y = safeTarget.y;
    }

    const safeDt = _motionSafeDt(dt);
    if (safeDt <= 1e-9) return { x: this.y.x, y: this.y.y };

    let xdX;
    let xdY;
    if (
      targetVelOpt !== null &&
      targetVelOpt !== undefined &&
      ((Array.isArray(targetVelOpt) &&
        typeof targetVelOpt[0] === "number" &&
        Number.isFinite(targetVelOpt[0]) &&
        typeof targetVelOpt[1] === "number" &&
        Number.isFinite(targetVelOpt[1])) ||
        (typeof targetVelOpt === "object" &&
          typeof targetVelOpt.x === "number" &&
          Number.isFinite(targetVelOpt.x) &&
          typeof targetVelOpt.y === "number" &&
          Number.isFinite(targetVelOpt.y)))
    ) {
      const sv = _motionSafeVec2(targetVelOpt, 0.0, 0.0);
      xdX = sv.x;
      xdY = sv.y;
    } else {
      xdX = (safeTarget.x - this.xp.x) / safeDt;
      xdY = (safeTarget.y - this.xp.y) / safeDt;
    }
    this.xp.x = safeTarget.x;
    this.xp.y = safeTarget.y;

    const steps = Math.max(1, Math.ceil(safeDt / MOTION_MAX_SUBSTEP));
    const h = safeDt / steps;
    const k2Stable = Math.max(this.k2, h * h * 0.5 + h * this.k1 * 0.5, h * this.k1);
    for (let i = 0; i < steps; i++) {
      this.y.x += h * this.yd.x;
      this.y.y += h * this.yd.y;
      this.yd.x += (h * (safeTarget.x + this.k3 * xdX - this.y.x - this.k1 * this.yd.x)) / k2Stable;
      this.yd.y += (h * (safeTarget.y + this.k3 * xdY - this.y.y - this.k1 * this.yd.y)) / k2Stable;
      if (
        !Number.isFinite(this.y.x) ||
        !Number.isFinite(this.y.y) ||
        !Number.isFinite(this.yd.x) ||
        !Number.isFinite(this.yd.y)
      ) {
        this.y.x = safeTarget.x;
        this.y.y = safeTarget.y;
        this.yd.x = 0.0;
        this.yd.y = 0.0;
        break;
      }
    }
    return { x: this.y.x, y: this.y.y };
  }
}

/**
 * Zero-slip stride-locked bipedal/infantry gait driver.
 */
export class DistanceGait2D {
  constructor(opts = {}) {
    this.strideVox = _motionSafeF(opts.strideVox, 18.0);
    this.groundSpeedVoxS = _motionSafeF(opts.groundSpeedVoxS, 18.0);
    this.stopSpeedEps = _motionSafeF(opts.stopSpeedEps, 0.5);
    this.bobAmpPx = _motionSafeF(opts.bobAmpPx, 1.2);
    this.shoulderTwistRad = _motionSafeF(opts.shoulderTwistRad, 0.14);
    this.reset();
  }

  reset() {
    this.phase = 0.0;
    this.clipTime = 0.0;
    this.bobPx = 0.0;
    this.twistRad = 0.0;
    this.moving = false;
    this.speedVoxS = 0.0;
  }

  step(distMovedVox, dt, clipFrameCount = 8, clipFps = 12.0) {
    const safeDist = Math.max(0.0, _motionSafeF(distMovedVox, 0.0));
    const safeDt = _motionSafeDt(dt);
    const effStride = Math.max(1e-3, _motionSafeF(this.strideVox, 18.0));
    const effGround = Math.max(1e-3, _motionSafeF(this.groundSpeedVoxS, 18.0));
    const eps = Math.max(0.0, _motionSafeF(this.stopSpeedEps, 0.5));

    this.speedVoxS = safeDt > 1e-6 ? safeDist / safeDt : 0.0;
    if (safeDist > 1e-4 && (safeDt <= 1e-6 || this.speedVoxS >= eps)) {
      this.moving = true;
      this.phase = _motionFposmod(this.phase + safeDist / effStride, 1.0);
      const fc = Math.max(1, Math.round(_motionSafeF(clipFrameCount, 8)));
      const clipDur = fc / Math.max(1e-3, _motionSafeF(clipFps, 12.0));
      this.clipTime = this.phase * clipDur;
      this.bobPx = Math.abs(Math.sin(this.phase * MOTION_TAU)) * _motionSafeF(this.bobAmpPx, 1.2);
      this.twistRad = Math.sin(this.phase * MOTION_TAU) * _motionSafeF(this.shoulderTwistRad, 0.14);
    } else {
      this.moving = false;
      this.phase = 0.0;
      this.clipTime = 0.0;
      this.bobPx = 0.0;
      this.twistRad = 0.0;
    }

    return {
      phase: this.phase,
      clipTime: this.clipTime,
      bobPx: this.bobPx,
      twistRad: this.twistRad,
      moving: this.moving,
      speedVoxS: this.speedVoxS,
      speedRatio: this.speedVoxS / effGround,
    };
  }
}

/**
 * Unwrapped continuous-radian turret slew/arc/settle controller (zero +/-180 whip).
 */
export class TurretController2D {
  constructor(opts = {}) {
    this.maxSlewDegS = _motionSafeF(opts.maxSlewDegS, 110.0);
    this.arcLimited = Boolean(opts.arcLimited);
    this.arcMinDeg = _motionSafeF(opts.arcMinDeg, -60.0);
    this.arcMaxDeg = _motionSafeF(opts.arcMaxDeg, 60.0);
    this.settleFreq = _motionSafeF(opts.settleFreq, 4.2);
    this.settleDamp = _motionSafeF(opts.settleDamp, 0.58);
    this.settleResp = _motionSafeF(opts.settleResp, 0.0);

    this.cmdRelYaw = 0.0;
    this.relYawRad = 0.0;
    this.worldYawRad = 0.0;
    this._lastDesiredRel = 0.0;
    this._spring = new SecondOrderScalar(this.settleFreq, this.settleDamp, this.settleResp, 0.0);
  }

  reset(newRelYawRad = 0.0, hullYawRad = 0.0) {
    const sr = _motionSafeF(newRelYawRad, 0.0);
    const sh = _motionSafeF(hullYawRad, 0.0);
    this.cmdRelYaw = sr;
    this.relYawRad = sr;
    this.worldYawRad = sh + sr;
    this._lastDesiredRel = sr;
    this._spring.setParams(this.settleFreq, this.settleDamp, this.settleResp);
    this._spring.reset(sr);
  }

  step(targetWorldYawRad, hullYawRad, dt) {
    const safeTarget = _motionSafeF(targetWorldYawRad, 0.0);
    const safeHull = _motionSafeF(hullYawRad, 0.0);
    const safeDt = _motionSafeDt(dt);

    this._spring.setParams(this.settleFreq, this.settleDamp, this.settleResp);
    const rawRel = _motionWrapPi(safeTarget - safeHull);
    let delta;
    if (this.arcLimited) {
      const lo = _motionDegToRad(Math.min(_motionSafeF(this.arcMinDeg, -60.0), _motionSafeF(this.arcMaxDeg, 60.0)));
      const hi = _motionDegToRad(Math.max(_motionSafeF(this.arcMinDeg, -60.0), _motionSafeF(this.arcMaxDeg, 60.0)));
      const desiredRel = _motionClamp(rawRel, lo, hi);
      this._lastDesiredRel = desiredRel;
      delta = desiredRel - this.cmdRelYaw;
    } else {
      this._lastDesiredRel = rawRel;
      delta = _motionWrapPi(rawRel - this.cmdRelYaw);
    }

    const maxStep = _motionDegToRad(Math.max(0.0, _motionSafeF(this.maxSlewDegS, 110.0))) * safeDt;
    this.cmdRelYaw += _motionClamp(delta, -maxStep, maxStep);
    this.relYawRad = this._spring.step(this.cmdRelYaw, safeDt);
    this.worldYawRad = safeHull + this.relYawRad;
    return this.relYawRad;
  }

  isOnTarget(tolDeg = 2.5) {
    const tolRad = _motionDegToRad(Math.max(0.0, _motionSafeF(tolDeg, 2.5)));
    if (this.arcLimited) {
      return Math.abs(this._lastDesiredRel - this.relYawRad) <= tolRad;
    }
    return Math.abs(_motionWrapPi(this._lastDesiredRel - this.relYawRad)) <= tolRad;
  }
}

/**
 * Smooth RPM spin-up/down and Nothke blade-blur smoothstep cross-fade state.
 */
export class RotorBlurState {
  constructor(opts = {}) {
    this.spinUpRate = _motionSafeF(opts.spinUpRate, 1.2);
    this.spinDownRate = _motionSafeF(opts.spinDownRate, 0.55);
    this.maxOmegaRadS = _motionSafeF(opts.maxOmegaRadS, 42.0);
    this.blurStartRpm = _motionSafeF(opts.blurStartRpm, 0.30);
    this.blurFullRpm = _motionSafeF(opts.blurFullRpm, 0.80);
    this.reset(0.0);
  }

  reset(initialRpmNorm = 0.0) {
    this.rpmNorm = _motionClamp(_motionSafeF(initialRpmNorm, 0.0), 0.0, 1.0);
    this.angleRad = 0.0;
    this.blurAlpha = _motionSmoothstep(this.blurStartRpm, this.blurFullRpm, this.rpmNorm);
    this.solidBladeAlpha = 1.0 - this.blurAlpha * 0.85;
  }

  step(targetRpmNorm, dt) {
    const tgt = _motionClamp(_motionSafeF(targetRpmNorm, 0.0), 0.0, 1.0);
    const safeDt = _motionSafeDt(dt);
    const rate = Math.max(0.0, _motionSafeF(tgt >= this.rpmNorm ? this.spinUpRate : this.spinDownRate, 1.0));
    this.rpmNorm = _motionMoveToward(this.rpmNorm, tgt, rate * safeDt);
    this.angleRad = _motionFposmod(
      this.angleRad + this.rpmNorm * _motionSafeF(this.maxOmegaRadS, 42.0) * safeDt,
      MOTION_TAU
    );
    this.blurAlpha = _motionSmoothstep(this.blurStartRpm, this.blurFullRpm, this.rpmNorm);
    this.solidBladeAlpha = 1.0 - this.blurAlpha * 0.85;
    return {
      rpmNorm: this.rpmNorm,
      angleRad: this.angleRad,
      blurAlpha: this.blurAlpha,
      solidBladeAlpha: this.solidBladeAlpha,
    };
  }
}

/**
 * Dual-topology articulated chain:
 *  - TOPOLOGY_TRAILING (0): follow-the-leader with maxTurnRad & reverse anti-flip (dot < -0.95)
 *  - TOPOLOGY_TETHERED (1): PBD Verlet (2-4 iters) + airForceXY wind + pinTail (dt==0 strictly frozen)
 */
export class ChainBody2D {
  static TOPOLOGY_TRAILING = 0;
  static TOPOLOGY_TETHERED = 1;

  constructor(segmentLengths = [10.0, 10.0, 10.0], topology = ChainBody2D.TOPOLOGY_TRAILING, opts = {}) {
    this.topology = topology === ChainBody2D.TOPOLOGY_TETHERED ? ChainBody2D.TOPOLOGY_TETHERED : ChainBody2D.TOPOLOGY_TRAILING;
    this.maxTurnRad = _motionSafeF(opts.maxTurnRad, 0.85);
    this.constraintIters = Math.max(1, Math.min(8, Math.round(_motionSafeF(opts.constraintIters, 3))));
    this.damping = _motionSafeF(opts.damping, 0.96);
    this.pinTail = Boolean(opts.pinTail);
    this.tailPosXY = _motionSafeVec2(opts.tailPosXY, 0.0, 0.0);

    const srcLens = Array.isArray(segmentLengths) && segmentLengths.length > 0 ? segmentLengths : [10.0, 10.0, 10.0];
    this.segmentLengths = srcLens.map((len) => Math.max(0.5, _motionSafeF(len, 10.0)));
    this.positions = [];
    this.prevPositions = [];
    this.yaws = [];
    this._initialized = false;
    this.reset({ x: 0.0, y: 0.0 }, 0.0);
  }

  reset(headXY = { x: 0.0, y: 0.0 }, headYawRad = 0.0) {
    const sh = _motionSafeVec2(headXY, 0.0, 0.0);
    const sy = _motionSafeF(headYawRad, 0.0);
    const fwdX = Math.cos(sy);
    const fwdY = Math.sin(sy);
    const nodeCount = this.segmentLengths.length + 1;
    this.positions = new Array(nodeCount);
    this.prevPositions = new Array(nodeCount);
    this.yaws = new Array(nodeCount);
    this.positions[0] = { x: sh.x, y: sh.y };
    this.prevPositions[0] = { x: sh.x, y: sh.y };
    this.yaws[0] = sy;

    if (this.topology === ChainBody2D.TOPOLOGY_TETHERED && this.pinTail && nodeCount > 1) {
      const st = _motionSafeVec2(this.tailPosXY, 0.0, 0.0);
      for (let i = 1; i < nodeCount; i++) {
        const t = i / (nodeCount - 1);
        const px = _motionLerp(sh.x, st.x, t);
        const py = _motionLerp(sh.y, st.y, t);
        this.positions[i] = { x: px, y: py };
        this.prevPositions[i] = { x: px, y: py };
        const dx = this.positions[i - 1].x - px;
        const dy = this.positions[i - 1].y - py;
        this.yaws[i] = dx * dx + dy * dy > 1e-8 ? Math.atan2(dy, dx) : sy;
      }
    } else {
      let cx = sh.x;
      let cy = sh.y;
      for (let i = 1; i < nodeCount; i++) {
        const segLen = Math.max(0.5, this.segmentLengths[i - 1]);
        cx -= fwdX * segLen;
        cy -= fwdY * segLen;
        this.positions[i] = { x: cx, y: cy };
        this.prevPositions[i] = { x: cx, y: cy };
        this.yaws[i] = sy;
      }
    }
    this._initialized = true;
  }

  step(headXY, headYawRad, dt, airForceXY = { x: 0.0, y: 0.0 }) {
    const sh = _motionSafeVec2(headXY, 0.0, 0.0);
    const sy = _motionSafeF(headYawRad, 0.0);
    const safeDt = _motionSafeDt(dt);
    const safeAir = _motionSafeVec2(airForceXY, 0.0, 0.0);
    const nodeCount = this.segmentLengths.length + 1;
    if (!this._initialized || this.positions.length !== nodeCount) {
      this.reset(sh, sy);
    }

    if (this.topology === ChainBody2D.TOPOLOGY_TRAILING) {
      const effMaxTurn = _motionClamp(_motionSafeF(this.maxTurnRad, 0.85), 0.05, Math.PI * 0.92);
      this.positions[0].x = sh.x;
      this.positions[0].y = sh.y;
      this.prevPositions[0].x = sh.x;
      this.prevPositions[0].y = sh.y;
      this.yaws[0] = sy;

      for (let i = 1; i < nodeCount; i++) {
        const segLen = Math.max(0.5, this.segmentLengths[i - 1]);
        const prevYaw = this.yaws[i - 1];
        const prevDirX = Math.cos(prevYaw);
        const prevDirY = Math.sin(prevYaw);
        const toX = this.positions[i - 1].x - this.positions[i].x;
        const toY = this.positions[i - 1].y - this.positions[i].y;
        const lenSq = toX * toX + toY * toY;
        let segDirX;
        let segDirY;
        if (lenSq < 1e-8) {
          segDirX = prevDirX;
          segDirY = prevDirY;
        } else {
          const invLen = 1.0 / Math.sqrt(lenSq);
          segDirX = toX * invLen;
          segDirY = toY * invLen;
          const dot = segDirX * prevDirX + segDirY * prevDirY;
          if (dot < -0.95) {
            const perpX = -prevDirY;
            const perpY = prevDirX;
            const side = segDirX * perpX + segDirY * perpY >= 0.0 ? 1.0 : -1.0;
            const rx = prevDirX * Math.cos(effMaxTurn) + perpX * side * Math.sin(effMaxTurn);
            const ry = prevDirY * Math.cos(effMaxTurn) + perpY * side * Math.sin(effMaxTurn);
            const rLen = Math.hypot(rx, ry) || 1.0;
            segDirX = rx / rLen;
            segDirY = ry / rLen;
          } else {
            const angDiff = _motionWrapPi(Math.atan2(segDirY, segDirX) - prevYaw);
            if (Math.abs(angDiff) > effMaxTurn) {
              const clampedAng = prevYaw + _motionClamp(angDiff, -effMaxTurn, effMaxTurn);
              segDirX = Math.cos(clampedAng);
              segDirY = Math.sin(clampedAng);
            }
          }
        }
        const nx = this.positions[i - 1].x - segDirX * segLen;
        const ny = this.positions[i - 1].y - segDirY * segLen;
        this.positions[i].x = nx;
        this.positions[i].y = ny;
        this.prevPositions[i].x = nx;
        this.prevPositions[i].y = ny;
        this.yaws[i] = Math.atan2(segDirY, segDirX);
      }
    } else {
      const lastIdx = nodeCount - 1;
      if (safeDt > 0.0) {
        const damp = _motionClamp(_motionSafeF(this.damping, 0.96), 0.0, 1.0);
        const dt2 = safeDt * safeDt;
        const st = _motionSafeVec2(this.tailPosXY, 0.0, 0.0);

        this.positions[0].x = sh.x;
        this.positions[0].y = sh.y;
        this.prevPositions[0].x = sh.x;
        this.prevPositions[0].y = sh.y;
        if (this.pinTail && lastIdx >= 1) {
          this.positions[lastIdx].x = st.x;
          this.positions[lastIdx].y = st.y;
          this.prevPositions[lastIdx].x = st.x;
          this.prevPositions[lastIdx].y = st.y;
        }

        for (let i = 1; i < nodeCount; i++) {
          if (this.pinTail && i === lastIdx) continue;
          const vx = (this.positions[i].x - this.prevPositions[i].x) * damp;
          const vy = (this.positions[i].y - this.prevPositions[i].y) * damp;
          this.prevPositions[i].x = this.positions[i].x;
          this.prevPositions[i].y = this.positions[i].y;
          this.positions[i].x += vx + safeAir.x * dt2;
          this.positions[i].y += vy + safeAir.y * dt2;
        }

        const iters = Math.max(1, Math.min(8, Math.round(_motionSafeF(this.constraintIters, 3))));
        const fbX = -Math.cos(sy);
        const fbY = -Math.sin(sy);
        for (let it = 0; it < iters; it++) {
          this.positions[0].x = sh.x;
          this.positions[0].y = sh.y;
          if (this.pinTail && lastIdx >= 1) {
            this.positions[lastIdx].x = st.x;
            this.positions[lastIdx].y = st.y;
          }
          for (let i = 1; i < nodeCount; i++) {
            const segLen = Math.max(0.5, this.segmentLengths[i - 1]);
            const aFixed = i - 1 === 0;
            const bFixed = this.pinTail && i === lastIdx;
            let dx = this.positions[i].x - this.positions[i - 1].x;
            let dy = this.positions[i].y - this.positions[i - 1].y;
            let dist = Math.hypot(dx, dy);
            if (dist < 1e-6) {
              dx = fbX;
              dy = fbY;
              dist = 1.0;
            }
            const diff = (dist - segLen) / dist;
            if (aFixed && bFixed) {
              continue;
            } else if (aFixed) {
              this.positions[i].x -= dx * diff;
              this.positions[i].y -= dy * diff;
            } else if (bFixed) {
              this.positions[i - 1].x += dx * diff;
              this.positions[i - 1].y += dy * diff;
            } else {
              const half = diff * 0.5;
              this.positions[i - 1].x += dx * half;
              this.positions[i - 1].y += dy * half;
              this.positions[i].x -= dx * half;
              this.positions[i].y -= dy * half;
            }
          }
        }
        this.positions[0].x = sh.x;
        this.positions[0].y = sh.y;
        if (this.pinTail && lastIdx >= 1) {
          this.positions[lastIdx].x = st.x;
          this.positions[lastIdx].y = st.y;
        }
        this.yaws[0] = sy;
        for (let i = 1; i < nodeCount; i++) {
          const vx = this.positions[i - 1].x - this.positions[i].x;
          const vy = this.positions[i - 1].y - this.positions[i].y;
          this.yaws[i] = vx * vx + vy * vy > 1e-8 ? Math.atan2(vy, vx) : this.yaws[i - 1];
        }
      }
      // When safeDt === 0 in TOPOLOGY_TETHERED, keep positions & yaws strictly frozen (zero drift).
    }

    const out = new Array(nodeCount);
    for (let i = 0; i < nodeCount; i++) {
      if (!Number.isFinite(this.positions[i].x) || !Number.isFinite(this.positions[i].y)) {
        this.positions[i].x = sh.x;
        this.positions[i].y = sh.y;
      }
      if (!Number.isFinite(this.yaws[i])) this.yaws[i] = sy;
      out[i] = {
        posXY: { x: this.positions[i].x, y: this.positions[i].y },
        yawRad: this.yaws[i],
      };
    }
    return out;
  }
}

/**
 * Parabolic jump/dash/drop-pod/bounce & debris tumble with volume-preserving squash/stretch.
 */
export class BallisticHopBody2D {
  constructor(opts = {}) {
    this.gravityVoxS2 = _motionSafeF(opts.gravityVoxS2, 160.0);
    this.restitution = _motionSafeF(opts.restitution, 0.45);
    this.bounceFriction = _motionSafeF(opts.bounceFriction, 0.72);
    this.angularDamping = _motionSafeF(opts.angularDamping, 0.70);
    this.minBounceVelZ = _motionSafeF(opts.minBounceVelZ, 12.0);
    this.groundDrag = _motionSafeF(opts.groundDrag, 8.0);
    this.anticipationDuration = _motionSafeF(opts.anticipationDuration, 0.08);
    this.anticipationSquashZ = _motionSafeF(opts.anticipationSquashZ, 0.78);
    this.stretchVelGain = _motionSafeF(opts.stretchVelGain, 0.0045);
    this.maxStretchZ = _motionSafeF(opts.maxStretchZ, 1.38);
    this.landingSquashZ = _motionSafeF(opts.landingSquashZ, 0.72);
    this.squashRecoverRate = _motionSafeF(opts.squashRecoverRate, 12.0);
    this.reset({ x: 0.0, y: 0.0 }, 0.0, 0.0);
  }

  reset(startXY = { x: 0.0, y: 0.0 }, startAlt = 0.0, startYaw = 0.0) {
    this.posXY = _motionSafeVec2(startXY, 0.0, 0.0);
    this.velXY = { x: 0.0, y: 0.0 };
    this.altVox = _motionSafeF(startAlt, 0.0);
    this.velZ = 0.0;
    this.yawRad = _motionSafeF(startYaw, 0.0);
    this.angularVel = 0.0;
    this.squashZ = 1.0;
    this.airborne = false;
    this.groundZ = this.altVox;
    this._anticipationTimer = 0.0;
    this._pendingVelXY = { x: 0.0, y: 0.0 };
    this._pendingVelZ = 0.0;
    this._pendingAngVel = 0.0;
  }

  launch(initVelXY, initVelZ, initAngularVel = 0.0, useAnticipation = false) {
    const svXY = _motionSafeVec2(initVelXY, 0.0, 0.0);
    const svZ = _motionSafeF(initVelZ, 0.0);
    const sAng = _motionSafeF(initAngularVel, 0.0);
    const antDur = _motionSafeF(this.anticipationDuration, 0.0);
    if (useAnticipation && antDur > 1e-4) {
      this._anticipationTimer = antDur;
      this._pendingVelXY = { x: svXY.x, y: svXY.y };
      this._pendingVelZ = svZ;
      this._pendingAngVel = sAng;
      this.squashZ = _motionClamp(_motionSafeF(this.anticipationSquashZ, 0.78), 0.25, 1.0);
    } else {
      this._anticipationTimer = 0.0;
      this.velXY = { x: svXY.x, y: svXY.y };
      this.velZ = svZ;
      this.angularVel = sAng;
      this.airborne = true;
      this.squashZ = _motionClamp(
        1.0 + Math.abs(svZ) * _motionSafeF(this.stretchVelGain, 0.0045),
        1.0,
        Math.max(1.0, _motionSafeF(this.maxStretchZ, 1.38))
      );
    }
  }

  step(dt, heightFn = null) {
    const safeDt = _motionSafeDt(dt);
    const g = Math.max(0.0, _motionSafeF(this.gravityVoxS2, 160.0));
    const rest = _motionClamp(_motionSafeF(this.restitution, 0.45), 0.0, 0.99);
    const bf = _motionClamp(_motionSafeF(this.bounceFriction, 0.72), 0.0, 1.0);
    const ad = _motionClamp(_motionSafeF(this.angularDamping, 0.70), 0.0, 1.0);
    const recK = 1.0 - Math.exp(-Math.max(0.1, _motionSafeF(this.squashRecoverRate, 12.0)) * safeDt);

    let landed = false;
    let bounceSpeed = 0.0;

    if (this._anticipationTimer > 0.0) {
      this._anticipationTimer -= safeDt;
      this.squashZ = _motionLerp(this.squashZ, _motionClamp(_motionSafeF(this.anticipationSquashZ, 0.78), 0.25, 1.0), recK);
      if (this._anticipationTimer <= 0.0) {
        this._anticipationTimer = 0.0;
        this.velXY = { x: this._pendingVelXY.x, y: this._pendingVelXY.y };
        this.velZ = this._pendingVelZ;
        this.angularVel = this._pendingAngVel;
        this.airborne = true;
        this.squashZ = _motionClamp(
          1.0 + Math.abs(this.velZ) * _motionSafeF(this.stretchVelGain, 0.0045),
          1.0,
          Math.max(1.0, _motionSafeF(this.maxStretchZ, 1.38))
        );
      }
    } else {
      this.posXY.x += this.velXY.x * safeDt;
      this.posXY.y += this.velXY.y * safeDt;
      this.yawRad = _motionWrapPi(this.yawRad + this.angularVel * safeDt);
      if (typeof heightFn === "function") {
        this.groundZ = _motionEvalHeight(heightFn, this.posXY.x, this.posXY.y, this.groundZ);
      }

      if (this.airborne || this.altVox > this.groundZ + 1e-4 || this.velZ > 0.0) {
        this.airborne = true;
        this.velZ -= g * safeDt;
        this.altVox += this.velZ * safeDt;
        const targetSq = _motionClamp(
          1.0 + Math.abs(this.velZ) * _motionSafeF(this.stretchVelGain, 0.0045),
          1.0,
          Math.max(1.0, _motionSafeF(this.maxStretchZ, 1.38))
        );
        this.squashZ = _motionLerp(this.squashZ, targetSq, recK);

        if (this.altVox <= this.groundZ && this.velZ < 0.0) {
          this.altVox = this.groundZ;
          bounceSpeed = Math.abs(this.velZ);
          landed = true;
          this.squashZ = _motionClamp(_motionSafeF(this.landingSquashZ, 0.72), 0.25, 1.0);
          if (bounceSpeed * rest >= Math.max(0.0, _motionSafeF(this.minBounceVelZ, 12.0))) {
            this.velZ = bounceSpeed * rest;
            this.velXY.x *= bf;
            this.velXY.y *= bf;
            this.angularVel *= ad;
            this.airborne = true;
          } else {
            this.velZ = 0.0;
            this.velXY.x *= bf;
            this.velXY.y *= bf;
            this.angularVel *= 0.25;
            this.airborne = false;
          }
        }
      } else {
        this.altVox = this.groundZ;
        const dragK = Math.exp(-Math.max(0.0, _motionSafeF(this.groundDrag, 8.0)) * safeDt);
        this.velXY.x *= dragK;
        this.velXY.y *= dragK;
        this.angularVel *= dragK;
        this.squashZ = _motionLerp(this.squashZ, 1.0, recK);
      }
    }

    this.squashZ = _motionClamp(_motionSafeF(this.squashZ, 1.0), 0.25, 2.5);
    const xyScale = 1.0 / Math.sqrt(Math.max(0.25, this.squashZ));
    return {
      posXY: { x: this.posXY.x, y: this.posXY.y },
      velXY: { x: this.velXY.x, y: this.velXY.y },
      altVox: this.altVox,
      velZ: this.velZ,
      yawRad: this.yawRad,
      angularVel: this.angularVel,
      squashZ: this.squashZ,
      xyScale,
      airborne: this.airborne,
      landed,
      bounceSpeed,
    };
  }
}

/**
 * Volume-preserving gelatinous squash + speed-driven S-wave modulator.
 */
export class OrganicWave2D {
  constructor(opts = {}) {
    this.baseFreqHz = _motionSafeF(opts.baseFreqHz, 1.4);
    this.speedFreqGain = _motionSafeF(opts.speedFreqGain, 0.06);
    this.baseAmpXY = _motionSafeF(opts.baseAmpXY, 1.0);
    this.speedAmpGain = _motionSafeF(opts.speedAmpGain, 0.08);
    this.maxAmpXY = _motionSafeF(opts.maxAmpXY, 6.0);
    this.squashRecoverRate = _motionSafeF(opts.squashRecoverRate, 10.0);
    this.reset();
  }

  reset() {
    this.wavePhase = 0.0;
    this.squashZ = 1.0;
    this.xyScale = 1.0;
  }

  impulseSquash(targetSquashZ) {
    this.squashZ = _motionClamp(_motionSafeF(targetSquashZ, 1.0), 0.25, 2.5);
    this.xyScale = 1.0 / Math.sqrt(Math.max(0.25, this.squashZ));
  }

  step(speedVoxS, dt) {
    const safeSpeed = Math.abs(_motionSafeF(speedVoxS, 0.0));
    const safeDt = _motionSafeDt(dt);
    const effFreq =
      Math.max(0.0, _motionSafeF(this.baseFreqHz, 1.4)) +
      safeSpeed * Math.max(0.0, _motionSafeF(this.speedFreqGain, 0.06));
    this.wavePhase = _motionFposmod(this.wavePhase + effFreq * MOTION_TAU * safeDt, MOTION_TAU);
    const waveAmpXY = _motionClamp(
      Math.max(0.0, _motionSafeF(this.baseAmpXY, 1.0)) +
        safeSpeed * Math.max(0.0, _motionSafeF(this.speedAmpGain, 0.08)),
      0.0,
      Math.max(0.0, _motionSafeF(this.maxAmpXY, 6.0))
    );
    const recK = 1.0 - Math.exp(-Math.max(0.1, _motionSafeF(this.squashRecoverRate, 10.0)) * safeDt);
    this.squashZ = _motionClamp(_motionLerp(this.squashZ, 1.0, recK), 0.25, 2.5);
    this.xyScale = 1.0 / Math.sqrt(Math.max(0.25, this.squashZ));
    return {
      squashZ: this.squashZ,
      xyScale: this.xyScale,
      waveAmpXY,
      waveFreq: effFreq,
      wavePhase: this.wavePhase,
    };
  }
}

/**
 * 3D elliptical/Lissajous orbit with SecondOrderVec2 parent follow lag.
 */
export class OrbitPath2D {
  constructor(opts = {}) {
    this.radiusX = _motionSafeF(opts.radiusX, 24.0);
    this.radiusY = _motionSafeF(opts.radiusY, 18.0);
    this.freqX = _motionSafeF(opts.freqX, 0.5);
    this.freqY = _motionSafeF(opts.freqY, 0.5);
    this.altBase = _motionSafeF(opts.altBase, 12.0);
    this.altAmp = _motionSafeF(opts.altAmp, 3.0);
    this.altFreq = _motionSafeF(opts.altFreq, 0.7);
    this.phaseOffsetRad = _motionSafeF(opts.phaseOffsetRad, 0.0);
    this.lagFreq = _motionSafeF(opts.lagFreq, 3.0);
    this.lagDamp = _motionSafeF(opts.lagDamp, 0.85);
    this.lagResp = _motionSafeF(opts.lagResp, 0.0);
    this.timeSec = 0.0;
    this._follow = new SecondOrderVec2(this.lagFreq, this.lagDamp, this.lagResp, { x: 0.0, y: 0.0 });
  }

  reset(parentXY = { x: 0.0, y: 0.0 }) {
    this.timeSec = 0.0;
    this._follow.setParams(this.lagFreq, this.lagDamp, this.lagResp);
    this._follow.reset(parentXY);
  }

  step(parentXY, dt) {
    const safeParent = _motionSafeVec2(parentXY, 0.0, 0.0);
    const safeDt = _motionSafeDt(dt);
    this._follow.setParams(this.lagFreq, this.lagDamp, this.lagResp);
    const anchorXY = this._follow.step(safeParent, safeDt);
    this.timeSec = _motionFposmod(this.timeSec + safeDt, 10000.0);
    const fx = _motionSafeF(this.freqX, 0.5);
    const fy = _motionSafeF(this.freqY, 0.5);
    const rx = _motionSafeF(this.radiusX, 24.0);
    const ry = _motionSafeF(this.radiusY, 18.0);
    const po = _motionSafeF(this.phaseOffsetRad, 0.0);
    const ox = Math.cos(this.timeSec * fx * MOTION_TAU + po) * rx;
    const oy = Math.sin(this.timeSec * fy * MOTION_TAU) * ry;
    const oz =
      _motionSafeF(this.altBase, 12.0) +
      Math.sin(this.timeSec * _motionSafeF(this.altFreq, 0.7) * MOTION_TAU) * _motionSafeF(this.altAmp, 3.0);
    const tx = -Math.sin(this.timeSec * fx * MOTION_TAU + po) * rx * fx;
    const ty = Math.cos(this.timeSec * fy * MOTION_TAU) * ry * fy;
    const yawRad = tx * tx + ty * ty > 1e-8 ? Math.atan2(ty, tx) : 0.0;
    return {
      posXY: { x: anchorXY.x + ox, y: anchorXY.y + oy },
      anchorXY,
      offsetXY: { x: ox, y: oy },
      altVox: oz,
      yawRad,
    };
  }
}

/**
 * State-driven 0.0 <-> 1.0 articulated mechanism with lock events.
 */
export class Actuator2D {
  constructor(opts = {}) {
    this.openDeltaXYZ = _motionSafeVec3(opts.openDeltaXYZ, 0.0, 0.0, 0.0);
    this.openDeltaYawRad = _motionSafeF(opts.openDeltaYawRad, 0.0);
    this.openDeltaXYRad = _motionSafeF(opts.openDeltaXYRad, 0.0);
    this.freq = _motionSafeF(opts.freq, 2.8);
    this.damp = _motionSafeF(opts.damp, 0.85);
    this.resp = _motionSafeF(opts.resp, 0.0);
    this.lockEps = _motionSafeF(opts.lockEps, 0.01);
    this.lockVelEps = _motionSafeF(opts.lockVelEps, 0.05);
    this.targetOpen = 0.0;
    this.progress = 0.0;
    this._spring = new SecondOrderScalar(this.freq, this.damp, this.resp, 0.0);
  }

  setTarget(openState) {
    this.targetOpen = _motionClamp(_motionSafeF(openState, 0.0), 0.0, 1.0);
  }

  reset(initialProgress = 0.0) {
    const sp = _motionClamp(_motionSafeF(initialProgress, 0.0), 0.0, 1.0);
    this.targetOpen = sp;
    this.progress = sp;
    this._spring.setParams(this.freq, this.damp, this.resp);
    this._spring.reset(sp);
  }

  step(dt, targetOverride = NaN) {
    if (typeof targetOverride === "number" && Number.isFinite(targetOverride)) {
      this.targetOpen = _motionClamp(targetOverride, 0.0, 1.0);
    }
    const safeDt = _motionSafeDt(dt);
    this._spring.setParams(this.freq, this.damp, this.resp);
    this.progress = _motionClamp(this._spring.step(this.targetOpen, safeDt), -0.25, 1.25);

    const eps = Math.max(1e-4, _motionSafeF(this.lockEps, 0.01));
    const veps = Math.max(1e-4, _motionSafeF(this.lockVelEps, 0.05));
    const lockedOpen =
      this.targetOpen >= 0.999 &&
      Math.abs(this.progress - 1.0) <= eps &&
      Math.abs(this._spring.yd) <= veps;
    const lockedClosed =
      this.targetOpen <= 0.001 &&
      Math.abs(this.progress) <= eps &&
      Math.abs(this._spring.yd) <= veps;
    if (lockedOpen) this.progress = 1.0;
    else if (lockedClosed) this.progress = 0.0;

    const dxyz = _motionSafeVec3(this.openDeltaXYZ, 0.0, 0.0, 0.0);
    return {
      progress: this.progress,
      deltaXYZ: {
        x: dxyz.x * this.progress,
        y: dxyz.y * this.progress,
        z: dxyz.z * this.progress,
      },
      deltaYawRad: this.openDeltaYawRad * this.progress,
      deltaXYRad: this.openDeltaXYRad * this.progress,
      lockedOpen,
      lockedClosed,
    };
  }
}

/**
 * Periodic / scan-pause-lock beacon & pulse scheduler.
 */
export class SignalBeacon2D {
  constructor(opts = {}) {
    this.intervalSec = _motionSafeF(opts.intervalSec, 2.0);
    this.sweepDeg = _motionSafeF(opts.sweepDeg, 360.0);
    this.pauseSec = _motionSafeF(opts.pauseSec, 0.5);
    this.burstCount = Math.max(1, Math.round(_motionSafeF(opts.burstCount, 1)));
    this.burstGapSec = _motionSafeF(opts.burstGapSec, 0.15);
    this.blinkDuty = _motionSafeF(opts.blinkDuty, 0.25);
    this.reset();
  }

  reset() {
    this.timer = 0.0;
    this.yawRad = 0.0;
    this.blinkOn = false;
    this._totalTime = 0.0;
    this._inPause = false;
    this._burstRemaining = 0;
    this._burstTimer = 0.0;
    this._burstIdx = 0;
    this._sweepDir = 1.0;
  }

  step(dt) {
    const safeDt = _motionSafeDt(dt);
    const effInterval = Math.max(0.05, _motionSafeF(this.intervalSec, 2.0));
    const effPause = Math.max(0.0, _motionSafeF(this.pauseSec, 0.5));
    const effSweep = Math.max(0.0, _motionSafeF(this.sweepDeg, 360.0));
    const effBurst = Math.max(1, Math.round(_motionSafeF(this.burstCount, 1)));
    const effGap = Math.max(0.01, _motionSafeF(this.burstGapSec, 0.15));
    const effDuty = _motionClamp(_motionSafeF(this.blinkDuty, 0.25), 0.01, 0.99);

    this._totalTime += safeDt;
    this.timer += safeDt;
    const pulses = [];

    if (this._inPause) {
      if (this._burstRemaining > 0) {
        this._burstTimer -= safeDt;
        if (this._burstTimer <= 0.0) {
          pulses.push({ idx: this._burstIdx, yawRad: this.yawRad, timeSec: this._totalTime });
          this._burstIdx += 1;
          this._burstRemaining -= 1;
          this._burstTimer += effGap;
        }
      }
      if (this.timer >= effPause) {
        this.timer = 0.0;
        this._inPause = false;
        this._burstRemaining = 0;
        if (effSweep < 359.5) this._sweepDir = -this._sweepDir;
      }
    } else {
      const frac = _motionClamp(this.timer / effInterval, 0.0, 1.0);
      if (effSweep >= 359.5) {
        this.yawRad = _motionFposmod(this.yawRad + (MOTION_TAU / effInterval) * safeDt, MOTION_TAU);
      } else {
        const halfRad = _motionDegToRad(effSweep * 0.5);
        this.yawRad = _motionLerp(-halfRad, halfRad, this._sweepDir > 0.0 ? frac : 1.0 - frac);
      }
      if (this.timer >= effInterval) {
        this.timer = 0.0;
        this._inPause = true;
        this._burstIdx = 0;
        pulses.push({ idx: this._burstIdx, yawRad: this.yawRad, timeSec: this._totalTime });
        this._burstIdx += 1;
        this._burstRemaining = effBurst - 1;
        this._burstTimer = effGap;
      }
    }

    const cycleDur = effInterval + effPause;
    const cyclePhase = _motionFposmod(this._totalTime, cycleDur) / cycleDur;
    this.blinkOn = cyclePhase < effDuty;

    return {
      pulses,
      blinkOn: this.blinkOn,
      yawRad: this.yawRad,
      inPause: this._inPause,
      phase: this._inPause ? 1.0 : _motionClamp(this.timer / effInterval, 0.0, 1.0),
    };
  }
}

/**
 * Pixel-snapped Canvas2D Nothke rotor blur disc overlay.
 */
export function drawRotorBlurDisc2D(ctx, cx, cy, radiusPx, blurAlpha, angleRad, opts = {}) {
  if (
    !ctx ||
    !Number.isFinite(cx) ||
    !Number.isFinite(cy) ||
    !Number.isFinite(radiusPx) ||
    !Number.isFinite(blurAlpha) ||
    radiusPx <= 0 ||
    blurAlpha <= 0.005
  ) {
    return;
  }
  const scx = Math.round(cx);
  const scy = Math.round(cy);
  const r = Math.max(1, Math.round(radiusPx));
  const alpha = _motionClamp(blurAlpha, 0.0, 1.0);
  const ang = Number.isFinite(angleRad) ? angleRad : 0.0;
  const px = Math.max(1, Math.round(_motionSafeF(opts.pixelScale, 1)));
  const bladeCount = Math.max(1, Math.min(8, Math.round(_motionSafeF(opts.bladeCount, 2))));
  const arcSpanRad = _motionClamp(_motionSafeF(opts.arcSpanRad, 0.72), 0.12, Math.PI);
  const color = typeof opts.color === "string" && opts.color ? opts.color : "#dbe8f5";
  const ringColor = typeof opts.ringColor === "string" && opts.ringColor ? opts.ringColor : color;
  const discAlphaScale = _motionClamp(_motionSafeF(opts.discAlphaScale, 0.24), 0.0, 1.0);
  const sweepAlphaScale = _motionClamp(_motionSafeF(opts.sweepAlphaScale, 0.62), 0.0, 1.0);

  ctx.save();
  const baseAlpha = ctx.globalAlpha ?? 1.0;

  ctx.fillStyle = color;
  ctx.globalAlpha = baseAlpha * alpha * discAlphaScale;
  const r2 = r * r;
  for (let dy = -r; dy <= r; dy += px) {
    const hw = Math.floor(Math.sqrt(Math.max(0, r2 - dy * dy)) / px) * px;
    if (hw > 0) ctx.fillRect(scx - hw, scy + dy, hw * 2 + px, px);
  }

  const radSteps = Math.max(2, Math.ceil(r / px));
  const angSteps = Math.max(3, Math.ceil((arcSpanRad * r * 0.5) / px));
  for (let b = 0; b < bladeCount; b++) {
    const bAng = ang + (b * MOTION_TAU) / bladeCount;
    for (let s = 0; s < angSteps; s++) {
      const frac = s / angSteps;
      const a = bAng - frac * arcSpanRad;
      const ca = Math.cos(a);
      const sa = Math.sin(a);
      ctx.globalAlpha = baseAlpha * alpha * sweepAlphaScale * (1.0 - frac * 0.78);
      for (let ri = 1; ri <= radSteps; ri++) {
        const dist = ri * px;
        if (dist > r) break;
        const ix = Math.round((scx + ca * dist) / px) * px;
        const iy = Math.round((scy + sa * dist) / px) * px;
        ctx.fillRect(ix, iy, px, px);
      }
    }
  }

  ctx.fillStyle = ringColor;
  ctx.globalAlpha = baseAlpha * alpha * 0.48;
  const rimSteps = Math.max(12, Math.ceil((MOTION_TAU * r) / px));
  let prevX = NaN;
  let prevY = NaN;
  for (let i = 0; i < rimSteps; i++) {
    const a = (i * MOTION_TAU) / rimSteps;
    const ix = Math.round((scx + Math.cos(a) * r) / px) * px;
    const iy = Math.round((scy + Math.sin(a) * r) / px) * px;
    if (ix === prevX && iy === prevY) continue;
    prevX = ix;
    prevY = iy;
    ctx.fillRect(ix, iy, px, px);
  }

  ctx.restore();
}

/**
 * Pixel-snapped Canvas2D directional radio/sonar signal arc overlay.
 */
export function drawSignalArc2D(
  ctx,
  cx,
  cy,
  dirRad,
  radiusPx,
  arcSpreadRad,
  alpha,
  color = "#5ce6ff"
) {
  if (
    !ctx ||
    !Number.isFinite(cx) ||
    !Number.isFinite(cy) ||
    !Number.isFinite(dirRad) ||
    !Number.isFinite(radiusPx) ||
    !Number.isFinite(arcSpreadRad) ||
    !Number.isFinite(alpha) ||
    radiusPx <= 0 ||
    arcSpreadRad <= 0 ||
    alpha <= 0.005
  ) {
    return;
  }
  const scx = Math.round(cx);
  const scy = Math.round(cy);
  const r = Math.max(1, Math.round(radiusPx));
  const halfSpread = _motionClamp(arcSpreadRad, 0.05, MOTION_TAU) * 0.5;
  const aClamp = _motionClamp(alpha, 0.0, 1.0);
  const steps = Math.max(4, Math.ceil(halfSpread * 2.0 * r * 1.5));

  ctx.save();
  ctx.fillStyle = typeof color === "string" && color ? color : "#5ce6ff";
  ctx.globalAlpha = (ctx.globalAlpha ?? 1.0) * aClamp;
  let prevX = NaN;
  let prevY = NaN;
  for (let i = 0; i <= steps; i++) {
    const u = i / steps;
    const ang = dirRad - halfSpread + u * halfSpread * 2.0;
    const ix = Math.round(scx + Math.cos(ang) * r);
    const iy = Math.round(scy + Math.sin(ang) * r);
    if (ix === prevX && iy === prevY) continue;
    prevX = ix;
    prevY = iy;
    ctx.fillRect(ix, iy, 1, 1);
  }
  ctx.restore();
}

// ---------------------------------------------------------------------------
// v1.6.7 / v1.6.8 — Declarative Pixel-Art VFX (`vsvfx/1`), Bit-Exact
// `mulberry32`, Embedded 6 Studio Palettes (144 hex stops), Oklab Ramp Lock,
// 25 VFX_RAMPS, 24 Presets (6 Core + 18 Extended), Bayer 4x4, Loops & Act
//
// Clean-room architecture inspired by:
//   - `OpenDCAI/GameFactory-3A` (Apache-2.0): declarative effect-tree schema
//     and 5-stage monotonic temporal envelope.
//   - `patch-gg/pixelfx` (MIT): pixel-art ramp fitting, Bayer 4x4 screen-door
//     fading, behind-ink additive glow halos, easing curves, seamless anti-blink
//     loops, and performance choreography (`act`).
// Zero code was copied from either project.
// ---------------------------------------------------------------------------

const VFX_SCHEMA = "vsvfx/1";

export const VFX_ROLES = Object.freeze([
  "muzzle_flash",
  "explosion",
  "hit_spark",
  "impact_dust",
  "beam_pulse",
  "signal_beacon",
  "aura_ring",
  "heal_shimmer",
  "smoke_plume",
  "water_splash",
  "debris_burst",
  "melee_slash",
  "magic_burst",
  "loop_ambient",
  "weather",
  "ui_feedback",
]);

export const VFX_FADE_MODES = Object.freeze(["alpha", "bayer4", "shrink"]);

export const VFX_EASE_MODES = Object.freeze([
  "linear",
  "outQuad",
  "outQuart",
  "outExpo",
  "inBack",
  "outBounce",
]);

export const BAYER4 = Object.freeze([
  0, 8, 2, 10,
  12, 4, 14, 6,
  3, 11, 1, 9,
  15, 7, 13, 5,
]);

export const VFX_RAMPS = Object.freeze({
  fire: Object.freeze(["#fff7d6", "#fee761", "#f77622", "#be4a2f", "#5e1c1c"]),
  ember: Object.freeze(["#fee761", "#feae34", "#f77622", "#be4a2f", "#3e2731"]),
  lava: Object.freeze(["#fff1a8", "#feae34", "#e43b44", "#a22633", "#3e2731"]),
  smoke: Object.freeze(["#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988", "#262b44"]),
  dust: Object.freeze(["#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"]),
  ice: Object.freeze(["#ffffff", "#c7f2ff", "#2ce8f5", "#0099db", "#124e89"]),
  water: Object.freeze(["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"]),
  electric: Object.freeze(["#ffffff", "#c7dbff", "#94c4db", "#7a95cc", "#364570"]),
  volt: Object.freeze(["#ffffff", "#fee761", "#feae34", "#2ce8f5", "#124e89"]),
  poison: Object.freeze(["#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"]),
  holy: Object.freeze(["#ffffff", "#fff7d6", "#fee761", "#feae34", "#d77643"]),
  heal: Object.freeze(["#ffffff", "#c6ffb3", "#63c74d", "#3e8948", "#265c42"]),
  arcane: Object.freeze(["#f2dcff", "#c7dbff", "#9183cf", "#7264ad", "#3d3466"]),
  shadow: Object.freeze(["#b55088", "#68386c", "#3a4466", "#262b44", "#181425"]),
  blood: Object.freeze(["#f6757a", "#e43b44", "#a22633", "#733e39", "#3e2731"]),
  earth: Object.freeze(["#ead4aa", "#e4a672", "#b86f50", "#733e39", "#3e2731"]),
  stone: Object.freeze(["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466"]),
  gold: Object.freeze(["#ffffff", "#fee761", "#feae34", "#d77643", "#733e39"]),
  leaf: Object.freeze(["#d8ff8a", "#63c74d", "#3e8948", "#265c42", "#193c3e"]),
  neon: Object.freeze(["#ff77a8", "#ff0044", "#b55088", "#68386c", "#262b44"]),
  cyber: Object.freeze(["#c7dbff", "#94c4db", "#719fb8", "#547c96", "#294052"]),
  plasma: Object.freeze(["#ffffff", "#f6757a", "#b55088", "#68386c", "#262b44"]),
  frost: Object.freeze(["#ffffff", "#c0cbdc", "#2ce8f5", "#5a6988", "#3a4466"]),
  acid: Object.freeze(["#fee761", "#63c74d", "#3e8948", "#265c42", "#181425"]),
  steam: Object.freeze(["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"]),
});

const VFX_NODE_KINDS = Object.freeze([
  "flash",
  "burst",
  "ring",
  "arc",
  "trail",
  "shockwave",
  "smoke",
  "debris",
  "light_pulse",
  "decal_scorch",
]);

const VFX_Z_LAYERS = Object.freeze(["over", "ground"]);

const VFX_GROUND_DEFAULT_KINDS = new Set([
  "ring",
  "shockwave",
  "decal_scorch",
  "water_splash",
]);

const VFX_SPECK_KINDS = new Set(["burst", "smoke", "debris", "trail", "arc"]);

const VFX_ENVELOPE_KEYS = Object.freeze([
  "start_s",
  "appear_s",
  "climax_s",
  "sustain_s",
  "dissipate_s",
]);

const VFX_ROLE_SET = new Set(VFX_ROLES);
const VFX_FADE_MODE_SET = new Set(VFX_FADE_MODES);
const VFX_EASE_MODE_SET = new Set(VFX_EASE_MODES);
const VFX_KIND_SET = new Set(VFX_NODE_KINDS);
const VFX_Z_LAYER_SET = new Set(VFX_Z_LAYERS);

const VFX_MAX_NODES = 16;
const VFX_MAX_SPECKS_PER_NODE = 48;
const VFX_MAX_TOTAL_PEAK_SPECKS = 192;
const VFX_MAX_DURATION_S = 10.0;
const VFX_MAX_HIT_FLASH_S = 0.4;
const VFX_MAX_HITSTOP_S = 0.15;
const VFX_MAX_CAMERA_KICK_PX = 12.0;
const VFX_MAX_CAMERA_KICK_S = 0.5;
const VFX_MAX_RADIUS_PX = 128.0;
const VFX_MAX_PIXEL_SIZE = 8;
const VFX_MAX_OUTLINE_PX = 2;
const VFX_MAX_RAMP_STOPS = 12;
const VFX_MAX_GLOW_K = 1.5;
const VFX_MAX_ACT_HITS = 8;
const VFX_MAX_FADE_OUT_S = 2.0;
const VFX_MIN_LOOP_PERIOD_S = 0.05;
const VFX_MAX_BAYER_RECTS_PER_UNIT = 2048;

const VFX_DEFAULT_HIT_FLASH_COLOR = "#fff7e6";
const VFX_DEFAULT_INK_OUTLINE_HEX = "#0b0f14";
const VFX_HEX_COLOR_RE = /^#?(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/;
const VFX_TAU = Math.PI * 2.0;

/**
 * All 6 built-in studio palettes (144 hex stops verbatim from `engine/palette.py`).
 */
export const BUILTIN_PALETTES = Object.freeze({
  steel_command: Object.freeze([
    "#0b0f14", "#151c24", "#222c38", "#324050", "#46586b", "#5d7287",
    "#7990a6", "#9bb1c4", "#c2d2e0", "#e6eef5", "#1b2128", "#2d353e",
    "#444e59", "#606b77", "#808b96", "#a4aeb8", "#2a312d", "#454f49",
    "#68746c", "#4b382a", "#75563f", "#a37856", "#3d5466", "#6c8aa1",
  ]),
  desert_armor: Object.freeze([
    "#14100d", "#241b15", "#382a20", "#4f3b2c", "#694e38", "#856548",
    "#a37f5a", "#bf9b71", "#d9b88c", "#edd2ab", "#f7e5c8", "#332c22",
    "#4f4534", "#6e6149", "#8e7e60", "#afa07d", "#cdc09e", "#4d2318",
    "#733624", "#9c4e33", "#c26c48", "#363b40", "#5b6269", "#878f96",
  ]),
  cyber_neon: Object.freeze([
    "#090a14", "#121526", "#1c223b", "#283254", "#364570", "#485c8f",
    "#5e76ad", "#7a95cc", "#9cb7e6", "#c7dbff", "#171429", "#282245",
    "#3d3466", "#564a8a", "#7264ad", "#9183cf", "#1a2936", "#294052",
    "#3c5c73", "#547c96", "#719fb8", "#94c4db", "#3a253d", "#5e3c63",
  ]),
  olive_ops: Object.freeze([
    "#0d110c", "#1a2117", "#293323", "#3b4731", "#4f5e40", "#657851",
    "#7e9465", "#9bb07d", "#bacca0", "#dae6c3", "#26241c", "#3d392c",
    "#57513f", "#736c54", "#91896d", "#b0a78b", "#24292b", "#394042",
    "#535c5e", "#717b7d", "#939ea1", "#4a3525", "#6e4f36", "#966d4b",
  ]),
  endesga32: Object.freeze([
    "#be4a2f", "#d77643", "#ead4aa", "#e4a672", "#b86f50", "#733e39",
    "#3e2731", "#a22633", "#e43b44", "#f77622", "#feae34", "#fee761",
    "#63c74d", "#3e8948", "#265c42", "#193c3e", "#124e89", "#0099db",
    "#2ce8f5", "#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988", "#3a4466",
    "#262b44", "#181425", "#ff0044", "#68386c", "#b55088", "#f6757a",
    "#e8b796", "#c28569",
  ]),
  pico8: Object.freeze([
    "#000000", "#1d2b53", "#7e2553", "#008751",
    "#ab5236", "#5f574f", "#c2c3c7", "#fff1e8",
    "#ff004d", "#ffa300", "#ffec27", "#00e436",
    "#29adff", "#83769c", "#ff77a8", "#ffccaa",
  ]),
});

/**
 * Bit-exact uint32 `mulberry32` PRNG step matching Python `engine/vfx_tree.py`
 * and Godot `SpriteStackVfx2D.gd`.
 * @param {number} state
 * @returns {{ state: number, u32: number, unit: number }}
 */
export function mulberry32Step(state) {
  const a = ((Number(state) >>> 0) + 0x6D2B79F5) >>> 0;
  let t = Math.imul(a ^ (a >>> 15), 1 | a);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  const u = (t ^ (t >>> 14)) >>> 0;
  return { state: a, u32: u, unit: u / 4294967296 };
}

/**
 * Ordered Bayer 4x4 screen-door dither threshold test matching Python & Godot.
 * @param {number} px
 * @param {number} py
 * @param {number} alpha
 * @returns {boolean}
 */
export function bayer4Keep(px, py, alpha) {
  const ix = Math.trunc(px) & 3;
  const iy = Math.trunc(py) & 3;
  const thr = (BAYER4[(iy << 2) | ix] + 0.5) / 16.0;
  return Number(alpha) > thr;
}

/**
 * Resample a color ramp to exactly `n` stops with pinned endpoints and pure
 * integer half-up rounding matching Python `fit_ramp` and Godot `_Core.fit_ramp`.
 * @param {readonly string[]} ramp
 * @param {number} n
 * @returns {string[]}
 */
export function fitRamp(ramp, n) {
  const src = Array.isArray(ramp) ? ramp : [];
  const L = src.length;
  const nI = Math.trunc(n);
  if (nI <= 0 || L === 0) return [];
  if (nI === 1) return [src[0]];
  if (L === 1) {
    const filled = new Array(nI);
    filled.fill(src[0]);
    return filled;
  }
  const out = new Array(nI);
  for (let i = 0; i < nI; i++) {
    if (i === 0) {
      out[i] = src[0];
    } else if (i === nI - 1) {
      out[i] = src[L - 1];
    } else {
      const idx = Math.floor((i * (L - 1) * 2 + (nI - 1)) / (2 * (nI - 1)));
      out[i] = src[idx];
    }
  }
  return out;
}

/**
 * Evaluate one of 6 Penner easing curves with exact `0.0` / `1.0` clamps.
 * @param {string} mode
 * @param {number} t
 * @returns {number}
 */
export function evalVfxEase(mode, t) {
  const tf = Number(t);
  if (Number.isNaN(tf) || tf <= 0.0) return 0.0;
  if (tf >= 1.0) return 1.0;
  if (mode === "outQuad") {
    const u = 1.0 - tf;
    return 1.0 - u * u;
  }
  if (mode === "outQuart") {
    const u = 1.0 - tf;
    return 1.0 - u * u * u * u;
  }
  if (mode === "outExpo") {
    return 1.0 - Math.pow(2.0, -10.0 * tf);
  }
  if (mode === "inBack") {
    const c1 = 1.70158;
    const c3 = c1 + 1.0;
    return c3 * tf * tf * tf - c1 * tf * tf;
  }
  if (mode === "outBounce") {
    const n1 = 7.5625;
    const d1 = 2.75;
    if (tf < 1.0 / d1) {
      return n1 * tf * tf;
    }
    if (tf < 2.0 / d1) {
      const u = tf - 1.5 / d1;
      return n1 * u * u + 0.75;
    }
    if (tf < 2.5 / d1) {
      const u = tf - 2.25 / d1;
      return n1 * u * u + 0.9375;
    }
    const u = tf - 2.625 / d1;
    return n1 * u * u + 0.984375;
  }
  return tf;
}

/**
 * Return periodic phase in `[0.0, 1.0)` using pure floor arithmetic.
 * @param {number} t
 * @param {number} periodS
 * @returns {number}
 */
export function vfxCycle(t, periodS) {
  if (!_vfxIsFiniteNum(t) || !_vfxIsFiniteNum(periodS) || periodS <= 1e-6) {
    return 0.0;
  }
  const u = t / periodS;
  const r = u - Math.floor(u);
  if (r < 0.0 || r >= 1.0) return 0.0;
  return r;
}

/**
 * Closed-form 2-octave pure-float64 periodic loop noise in `[-1.0, 1.0]`.
 * Matches Python `vfx_loop_noise` and Godot `_Core.loop_noise`.
 * @param {number} px
 * @param {number} py
 * @param {number} phase
 * @param {number} [seed=0]
 * @returns {number}
 */
export function vfxLoopNoise(px, py, phase, seed = 0) {
  let st = ((Math.trunc(Number(seed)) >>> 0) ^ 0x517CC1B7) >>> 0;
  let step;
  step = mulberry32Step(st); st = step.state; const v0 = step.unit;
  step = mulberry32Step(st); st = step.state; const v1 = step.unit;
  step = mulberry32Step(st); st = step.state; const v2 = step.unit;
  step = mulberry32Step(st); st = step.state;
  step = mulberry32Step(st); st = step.state; const v4 = step.unit;
  step = mulberry32Step(st); st = step.state; const v5 = step.unit;
  step = mulberry32Step(st); st = step.state; const v6 = step.unit;
  step = mulberry32Step(st); st = step.state;
  const ang = VFX_TAU * vfxCycle(phase, 1.0);
  const cx = Math.cos(ang);
  const sy = Math.sin(ang);
  const pxF = Number(px);
  const pyF = Number(py);
  const o1 = Math.sin(
    pxF * 0.37 + pyF * 0.29 + cx * (1.2 + v0) + sy * (1.2 + v1) + v2 * VFX_TAU
  );
  const o2 = Math.sin(
    pxF * 0.73
      - pyF * 0.61
      + (2.0 * cx * cx - 1.0) * (1.5 + v4)
      + (2.0 * cx * sy) * (1.5 + v5)
      + v6 * VFX_TAU
  );
  return (2.0 * o1 + o2) / 3.0;
}

/**
 * Canonical local transform: flip `(flipX, flipY)` then rotate by `angleRad`.
 * @param {number} dx
 * @param {number} dy
 * @param {boolean} [flipX=false]
 * @param {boolean} [flipY=false]
 * @param {number} [angleRad=0.0]
 * @returns {[number, number]}
 */
export function transformLocalXY(dx, dy, flipX = false, flipY = false, angleRad = 0.0) {
  const fx = flipX ? -Number(dx) : Number(dx);
  const fy = flipY ? -Number(dy) : Number(dy);
  const a = Number(angleRad);
  const ca = Math.cos(a);
  const sa = Math.sin(a);
  return [fx * ca - fy * sa, fx * sa + fy * ca];
}

/**
 * Canonical local angle transform: reflect by `(flipX, flipY)` then add `angleRad`.
 * @param {number} a
 * @param {boolean} [flipX=false]
 * @param {boolean} [flipY=false]
 * @param {number} [angleRad=0.0]
 * @returns {number}
 */
export function transformLocalAngle(a, flipX = false, flipY = false, angleRad = 0.0) {
  const sx = flipX ? -1.0 : 1.0;
  const sy = flipY ? -1.0 : 1.0;
  const af = Number(a);
  return Math.atan2(sy * Math.sin(af), sx * Math.cos(af)) + Number(angleRad);
}

function _vfxDeepFreeze(val) {
  if (val && typeof val === "object" && !Object.isFrozen(val)) {
    Object.freeze(val);
    const keys = Object.keys(val);
    for (let i = 0; i < keys.length; i++) {
      _vfxDeepFreeze(val[keys[i]]);
    }
  }
  return val;
}

function _vfxDeepClone(val) {
  if (val === null || typeof val !== "object") return val;
  if (Array.isArray(val)) {
    const out = new Array(val.length);
    for (let i = 0; i < val.length; i++) out[i] = _vfxDeepClone(val[i]);
    return out;
  }
  const out = {};
  const keys = Object.keys(val);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    out[k] = _vfxDeepClone(val[k]);
  }
  return out;
}

function _vfxIsFiniteNum(v) {
  return typeof v === "number" && Number.isFinite(v);
}

function _vfxIsPlainObject(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v);
}

function _vfxClamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

function _vfxNormalizeHex(v) {
  if (typeof v !== "string") return null;
  const s = v.trim();
  if (!VFX_HEX_COLOR_RE.test(s)) return null;
  let h = s.replace(/^#/, "").toLowerCase();
  if (h.length === 3) {
    h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
  }
  return `#${h}`;
}

function _vfxHexToRgb(hex) {
  const h = hex.replace(/^#/, "");
  return [
    parseInt(h.slice(0, 2), 16),
    parseInt(h.slice(2, 4), 16),
    parseInt(h.slice(4, 6), 16),
  ];
}

function _vfxSnapRampOklab(ramp, paletteHexes) {
  if (!ramp.length || paletteHexes.length < 2) return ramp.slice();
  const palLabs = new Array(paletteHexes.length);
  for (let i = 0; i < paletteHexes.length; i++) {
    const [pr, pg, pb] = _vfxHexToRgb(paletteHexes[i]);
    palLabs[i] = rgbToOklab(pr, pg, pb);
  }
  const out = new Array(ramp.length);
  for (let ri = 0; ri < ramp.length; ri++) {
    const [r, g, b] = _vfxHexToRgb(ramp[ri]);
    const srcLab = rgbToOklab(r, g, b);
    let bestIdx = 0;
    let bestD2 = Infinity;
    for (let pi = 0; pi < palLabs.length; pi++) {
      const p = palLabs[pi];
      const dL = srcLab[0] - p[0];
      const dA = srcLab[1] - p[1];
      const dB = srcLab[2] - p[2];
      const d2 = dL * dL + dA * dA + dB * dB;
      if (d2 < bestD2) {
        bestD2 = d2;
        bestIdx = pi;
      }
    }
    out[ri] = paletteHexes[bestIdx];
  }
  return out;
}

function _vfxDefaultZLayer(kind) {
  return VFX_GROUND_DEFAULT_KINDS.has(kind) ? "ground" : "over";
}

function _vfxDefaultCountForKind(kind) {
  if (kind === "light_pulse" || kind === "decal_scorch") return 0;
  if (kind === "flash" || kind === "ring" || kind === "shockwave") return 1;
  return 8;
}

function _vfxComputePeakSpecks(nodes) {
  if (!nodes.length) return 0;
  const eventSet = new Set();
  for (let i = 0; i < nodes.length; i++) {
    const env = nodes[i].envelope;
    eventSet.add(env.start_s);
    eventSet.add(env.dissipate_s);
  }
  const events = Array.from(eventSet).sort((a, b) => a - b);
  let peak = 0;
  for (let ei = 0; ei < events.length; ei++) {
    const ts = events[ei];
    let total = 0;
    for (let ni = 0; ni < nodes.length; ni++) {
      const nd = nodes[ni];
      if (nd.envelope.start_s <= ts && ts <= nd.envelope.dissipate_s) {
        total += nd.count;
      }
    }
    if (total > peak) peak = total;
  }
  return peak;
}

function _vfxComputeTotalDuration(nodes) {
  let best = 0.0;
  for (let i = 0; i < nodes.length; i++) {
    const d = nodes[i].envelope.dissipate_s;
    if (d > best) best = d;
  }
  return best;
}

/**
 * All 6 canonical built-in `vsvfx/1` presets matching Python & Godot.
 */
export const BUILTIN_VFX_PRESETS = _vfxDeepFreeze({
  cannon_muzzle: {
    schema: VFX_SCHEMA,
    id: "cannon_muzzle",
    role: "muzzle_flash",
    palette_id: "endesga32",
    seed: 1001,
    game_feel: {
      hit_flash_s: 0.0,
      hit_flash_color: "#ffffff",
      hitstop_s: 0.0,
      camera_kick_px: 2.5,
      camera_kick_s: 0.10,
    },
    nodes: [
      {
        id: "core_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 9.0,
        pixel_size: 2,
        outline_px: 1,
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.04, sustain_s: 0.08, dissipate_s: 0.14 },
      },
      {
        id: "muzzle_light",
        kind: "light_pulse",
        z_layer: "over",
        count: 0,
        radius_px: 28.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.05, sustain_s: 0.09, dissipate_s: 0.18 },
      },
      {
        id: "sparks",
        kind: "burst",
        z_layer: "over",
        count: 12,
        radius_px: 18.0,
        pixel_size: 1,
        outline_px: 1,
        spread_deg: 55.0,
        speed_px_s: 90.0,
        gravity_px_s2: 30.0,
        ramp: ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.06, sustain_s: 0.14, dissipate_s: 0.24 },
      },
      {
        id: "muzzle_smoke",
        kind: "smoke",
        z_layer: "over",
        count: 8,
        radius_px: 14.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 24.0,
        ramp: ["#ead4aa", "#c0cbdc", "#8b9bb4", "#5a6988"],
        envelope: { start_s: 0.03, appear_s: 0.08, climax_s: 0.16, sustain_s: 0.30, dissipate_s: 0.52 },
      },
    ],
  },
  artillery_explosion: {
    schema: VFX_SCHEMA,
    id: "artillery_explosion",
    role: "explosion",
    palette_id: "endesga32",
    seed: 2002,
    game_feel: {
      hit_flash_s: 0.0,
      hit_flash_color: "#fee761",
      hitstop_s: 0.0,
      camera_kick_px: 7.0,
      camera_kick_s: 0.28,
    },
    nodes: [
      {
        id: "ground_shockwave",
        kind: "shockwave",
        z_layer: "ground",
        count: 1,
        radius_px: 24.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#fee761", "#ead4aa", "#8b9bb4"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.09, sustain_s: 0.18, dissipate_s: 0.36 },
      },
      {
        id: "blast_light",
        kind: "light_pulse",
        z_layer: "over",
        count: 0,
        radius_px: 46.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.08, sustain_s: 0.18, dissipate_s: 0.38 },
      },
      {
        id: "scorch_mark",
        kind: "decal_scorch",
        z_layer: "ground",
        count: 0,
        radius_px: 14.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#181425", "#262b44", "#3e2731"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.12, sustain_s: 1.20, dissipate_s: 1.60 },
      },
      {
        id: "core_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 13.0,
        pixel_size: 2,
        outline_px: 1,
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.06, sustain_s: 0.14, dissipate_s: 0.24 },
      },
      {
        id: "blast_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 20.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#f77622", "#be4a2f", "#3e2731"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.14, sustain_s: 0.24, dissipate_s: 0.44 },
      },
      {
        id: "ember_burst",
        kind: "burst",
        z_layer: "over",
        count: 20,
        radius_px: 22.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 88.0,
        gravity_px_s2: 75.0,
        ramp: ["#ffffff", "#fee761", "#f77622", "#e43b44", "#733e39"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.14, sustain_s: 0.30, dissipate_s: 0.56 },
      },
      {
        id: "shrapnel",
        kind: "debris",
        z_layer: "over",
        count: 10,
        radius_px: 22.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 72.0,
        gravity_px_s2: 140.0,
        ramp: ["#733e39", "#3e2731", "#262b44", "#181425"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.20, sustain_s: 0.46, dissipate_s: 0.78 },
      },
      {
        id: "smoke_column",
        kind: "smoke",
        z_layer: "over",
        count: 16,
        radius_px: 18.0,
        pixel_size: 3,
        outline_px: 1,
        rise_px_s: 32.0,
        ramp: ["#feae34", "#b86f50", "#5a6988", "#3a4466", "#262b44"],
        envelope: { start_s: 0.06, appear_s: 0.16, climax_s: 0.32, sustain_s: 0.65, dissipate_s: 1.10 },
      },
    ],
  },
  armor_hit_spark: {
    schema: VFX_SCHEMA,
    id: "armor_hit_spark",
    role: "hit_spark",
    palette_id: "endesga32",
    seed: 3003,
    game_feel: {
      hit_flash_s: 0.08,
      hit_flash_color: "#ffffff",
      hitstop_s: 0.045,
      camera_kick_px: 2.0,
      camera_kick_s: 0.08,
    },
    nodes: [
      {
        id: "impact_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 7.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.03, sustain_s: 0.06, dissipate_s: 0.12 },
      },
      {
        id: "ricochet_sparks",
        kind: "burst",
        z_layer: "over",
        count: 14,
        radius_px: 16.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 96.0,
        gravity_px_s2: 95.0,
        ramp: ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.07, sustain_s: 0.14, dissipate_s: 0.26 },
      },
      {
        id: "spark_light",
        kind: "light_pulse",
        z_layer: "over",
        count: 0,
        radius_px: 20.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.04, sustain_s: 0.07, dissipate_s: 0.14 },
      },
    ],
  },
  emp_pulse: {
    schema: VFX_SCHEMA,
    id: "emp_pulse",
    role: "aura_ring",
    palette_id: "cyber_neon",
    seed: 4004,
    game_feel: {
      hit_flash_s: 0.06,
      hit_flash_color: "#c7dbff",
      hitstop_s: 0.0,
      camera_kick_px: 3.0,
      camera_kick_s: 0.14,
    },
    nodes: [
      {
        id: "emp_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 24.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#c7dbff", "#94c4db", "#719fb8", "#547c96"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.12, sustain_s: 0.26, dissipate_s: 0.48 },
      },
      {
        id: "electric_arcs",
        kind: "arc",
        z_layer: "over",
        count: 8,
        radius_px: 18.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.10, sustain_s: 0.24, dissipate_s: 0.42 },
      },
      {
        id: "emp_light",
        kind: "light_pulse",
        z_layer: "over",
        count: 0,
        radius_px: 38.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#c7dbff", "#7a95cc"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.10, sustain_s: 0.22, dissipate_s: 0.44 },
      },
      {
        id: "static_specks",
        kind: "burst",
        z_layer: "over",
        count: 12,
        radius_px: 20.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 56.0,
        gravity_px_s2: -10.0,
        ramp: ["#c7dbff", "#94c4db", "#7a95cc"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.14, sustain_s: 0.28, dissipate_s: 0.46 },
      },
    ],
  },
  water_impact: {
    schema: VFX_SCHEMA,
    id: "water_impact",
    role: "water_splash",
    palette_id: "endesga32",
    seed: 5005,
    game_feel: {
      hit_flash_s: 0.0,
      hit_flash_color: "#c0cbdc",
      hitstop_s: 0.0,
      camera_kick_px: 2.0,
      camera_kick_s: 0.10,
    },
    nodes: [
      {
        id: "splash_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 18.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.12, sustain_s: 0.26, dissipate_s: 0.50 },
      },
      {
        id: "ripple_wave",
        kind: "shockwave",
        z_layer: "ground",
        count: 1,
        radius_px: 24.0,
        pixel_size: 1,
        outline_px: 0,
        ramp: ["#c0cbdc", "#2ce8f5", "#124e89"],
        envelope: { start_s: 0.04, appear_s: 0.10, climax_s: 0.22, sustain_s: 0.40, dissipate_s: 0.68 },
      },
      {
        id: "droplets",
        kind: "burst",
        z_layer: "over",
        count: 18,
        radius_px: 18.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 76.0,
        gravity_px_s2: 150.0,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.14, sustain_s: 0.30, dissipate_s: 0.54 },
      },
      {
        id: "spray_mist",
        kind: "smoke",
        z_layer: "over",
        count: 8,
        radius_px: 14.0,
        pixel_size: 2,
        outline_px: 0,
        rise_px_s: 18.0,
        ramp: ["#ffffff", "#c0cbdc", "#8b9bb4"],
        envelope: { start_s: 0.04, appear_s: 0.12, climax_s: 0.24, sustain_s: 0.42, dissipate_s: 0.68 },
      },
    ],
  },
  building_collapse_dust: {
    schema: VFX_SCHEMA,
    id: "building_collapse_dust",
    role: "impact_dust",
    palette_id: "desert_armor",
    seed: 6006,
    game_feel: {
      hit_flash_s: 0.0,
      hit_flash_color: "#edd2ab",
      hitstop_s: 0.0,
      camera_kick_px: 5.5,
      camera_kick_s: 0.35,
    },
    nodes: [
      {
        id: "dust_shockwave",
        kind: "shockwave",
        z_layer: "ground",
        count: 1,
        radius_px: 26.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#edd2ab", "#d9b88c", "#a37f5a", "#6e6149"],
        envelope: { start_s: 0.0, appear_s: 0.05, climax_s: 0.18, sustain_s: 0.42, dissipate_s: 0.85 },
      },
      {
        id: "dust_skirt",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 22.0,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#cdc09e", "#afa07d", "#6e6149"],
        envelope: { start_s: 0.04, appear_s: 0.12, climax_s: 0.28, sustain_s: 0.56, dissipate_s: 0.96 },
      },
      {
        id: "dust_plume",
        kind: "smoke",
        z_layer: "over",
        count: 22,
        radius_px: 20.0,
        pixel_size: 3,
        outline_px: 1,
        rise_px_s: 22.0,
        ramp: ["#f7e5c8", "#d9b88c", "#afa07d", "#8e7e60", "#4f4534"],
        envelope: { start_s: 0.02, appear_s: 0.14, climax_s: 0.36, sustain_s: 0.78, dissipate_s: 1.35 },
      },
      {
        id: "rubble_chunks",
        kind: "debris",
        z_layer: "over",
        count: 14,
        radius_px: 22.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 62.0,
        gravity_px_s2: 135.0,
        ramp: ["#a37f5a", "#694e38", "#4f3b2c", "#382a20"],
        envelope: { start_s: 0.0, appear_s: 0.05, climax_s: 0.20, sustain_s: 0.52, dissipate_s: 0.92 },
      },
    ],
  },
});

/**
 * 18 extended `vsvfx/1` presets (9 seamless loops + 9 one-shots) verbatim from `engine/vfx_tree.py`.
 */
export const VFX_EXTENDED_PRESETS = _vfxDeepFreeze({
  // --- 9 Seamless Looping Presets (loop: true, act omitted) ---
  fire_torch: {
    schema: VFX_SCHEMA,
    id: "fire_torch",
    role: "loop_ambient",
    palette_id: "endesga32",
    seed: 7001,
    loop: true,
    loop_period_s: 1.2,
    fade_out_s: 0.25,
    nodes: [
      {
        id: "torch_core",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 5.0,
        pixel_size: 1,
        outline_px: 1,
        fade_mode: "bayer4",
        glow_k: 0.45,
        ramp: ["#ffffff", "#fee761", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.1, climax_s: 0.4, sustain_s: 0.8, dissipate_s: 1.2 },
      },
      {
        id: "torch_flames",
        kind: "smoke",
        z_layer: "over",
        count: 10,
        radius_px: 6.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 22.0,
        fade_mode: "bayer4",
        glow_k: 0.35,
        ramp: ["#fee761", "#feae34", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.1, climax_s: 0.4, sustain_s: 0.8, dissipate_s: 1.2 },
      },
      {
        id: "torch_sparks",
        kind: "burst",
        z_layer: "over",
        count: 6,
        radius_px: 10.0,
        pixel_size: 2,
        outline_px: 0,
        speed_px_s: 16.0,
        gravity_px_s2: -18.0,
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.1, climax_s: 0.45, sustain_s: 0.85, dissipate_s: 1.2 },
      },
    ],
  },
  poison_cloud: {
    schema: VFX_SCHEMA,
    id: "poison_cloud",
    role: "smoke_plume",
    palette_id: "endesga32",
    seed: 7002,
    loop: true,
    loop_period_s: 1.6,
    fade_out_s: 0.30,
    nodes: [
      {
        id: "poison_pool",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 12.0,
        pixel_size: 2,
        outline_px: 1,
        fade_mode: "bayer4",
        ramp: ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
      {
        id: "poison_puffs",
        kind: "smoke",
        z_layer: "over",
        count: 12,
        radius_px: 10.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 12.0,
        fade_mode: "bayer4",
        ramp: ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
    ],
  },
  heal_aura: {
    schema: VFX_SCHEMA,
    id: "heal_aura",
    role: "heal_shimmer",
    palette_id: "endesga32",
    seed: 7003,
    loop: true,
    loop_period_s: 1.4,
    fade_out_s: 0.25,
    nodes: [
      {
        id: "heal_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 12.0,
        pixel_size: 2,
        outline_px: 1,
        fade_mode: "bayer4",
        glow_k: 0.40,
        ramp: ["#ffffff", "#63c74d", "#3e8948", "#265c42"],
        envelope: { start_s: 0.0, appear_s: 0.15, climax_s: 0.55, sustain_s: 1.0, dissipate_s: 1.4 },
      },
      {
        id: "heal_motes",
        kind: "smoke",
        z_layer: "over",
        count: 10,
        radius_px: 10.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 18.0,
        fade_mode: "bayer4",
        glow_k: 0.35,
        ramp: ["#ffffff", "#63c74d", "#3e8948"],
        envelope: { start_s: 0.0, appear_s: 0.15, climax_s: 0.55, sustain_s: 1.0, dissipate_s: 1.4 },
      },
    ],
  },
  rain_splashes: {
    schema: VFX_SCHEMA,
    id: "rain_splashes",
    role: "weather",
    palette_id: "endesga32",
    seed: 7004,
    loop: true,
    loop_period_s: 1.2,
    fade_out_s: 0.20,
    nodes: [
      {
        id: "rain_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 13.0,
        pixel_size: 2,
        outline_px: 0,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
        envelope: { start_s: 0.0, appear_s: 0.1, climax_s: 0.45, sustain_s: 0.85, dissipate_s: 1.2 },
      },
      {
        id: "rain_drops",
        kind: "burst",
        z_layer: "over",
        count: 8,
        radius_px: 12.0,
        pixel_size: 2,
        outline_px: 0,
        speed_px_s: 14.0,
        gravity_px_s2: 32.0,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
        envelope: { start_s: 0.0, appear_s: 0.1, climax_s: 0.45, sustain_s: 0.85, dissipate_s: 1.2 },
      },
    ],
  },
  ember_drift: {
    schema: VFX_SCHEMA,
    id: "ember_drift",
    role: "loop_ambient",
    palette_id: "endesga32",
    seed: 7005,
    loop: true,
    loop_period_s: 1.6,
    fade_out_s: 0.30,
    nodes: [
      {
        id: "ember_glow",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 4.0,
        pixel_size: 1,
        outline_px: 1,
        fade_mode: "bayer4",
        glow_k: 0.35,
        ramp: ["#fee761", "#feae34", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
      {
        id: "ember_motes",
        kind: "smoke",
        z_layer: "over",
        count: 12,
        radius_px: 10.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 14.0,
        fade_mode: "bayer4",
        glow_k: 0.35,
        ramp: ["#fee761", "#feae34", "#f77622", "#be4a2f"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
    ],
  },
  lava_bubble: {
    schema: VFX_SCHEMA,
    id: "lava_bubble",
    role: "loop_ambient",
    palette_id: "endesga32",
    seed: 7006,
    loop: true,
    loop_period_s: 1.4,
    fade_out_s: 0.25,
    nodes: [
      {
        id: "lava_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 12.0,
        pixel_size: 2,
        outline_px: 1,
        glow_k: 0.40,
        ramp: ["#feae34", "#f77622", "#e43b44", "#a22633"],
        envelope: { start_s: 0.0, appear_s: 0.15, climax_s: 0.5, sustain_s: 1.0, dissipate_s: 1.4 },
      },
      {
        id: "lava_core",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 5.0,
        pixel_size: 1,
        outline_px: 1,
        glow_k: 0.40,
        ramp: ["#fee761", "#feae34", "#e43b44", "#a22633"],
        envelope: { start_s: 0.0, appear_s: 0.15, climax_s: 0.5, sustain_s: 1.0, dissipate_s: 1.4 },
      },
    ],
  },
  leaf_gust: {
    schema: VFX_SCHEMA,
    id: "leaf_gust",
    role: "weather",
    palette_id: "endesga32",
    seed: 7007,
    loop: true,
    loop_period_s: 1.6,
    fade_out_s: 0.30,
    nodes: [
      {
        id: "gust_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 13.0,
        pixel_size: 2,
        outline_px: 0,
        ramp: ["#ead4aa", "#c0cbdc", "#8b9bb4"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
      {
        id: "leaves",
        kind: "smoke",
        z_layer: "over",
        count: 10,
        radius_px: 11.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 10.0,
        ramp: ["#63c74d", "#3e8948", "#265c42", "#193c3e"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
    ],
  },
  steam_vent: {
    schema: VFX_SCHEMA,
    id: "steam_vent",
    role: "smoke_plume",
    palette_id: "endesga32",
    seed: 7008,
    loop: true,
    loop_period_s: 1.6,
    fade_out_s: 0.25,
    nodes: [
      {
        id: "vent_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 12.0,
        pixel_size: 2,
        outline_px: 1,
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
        envelope: { start_s: 0.0, appear_s: 0.16, climax_s: 0.56, sustain_s: 1.12, dissipate_s: 1.6 },
      },
      {
        id: "steam_puffs",
        kind: "smoke",
        z_layer: "over",
        count: 12,
        radius_px: 8.0,
        pixel_size: 2,
        outline_px: 1,
        rise_px_s: 14.0,
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
        envelope: { start_s: 0.0, appear_s: 0.16, climax_s: 0.56, sustain_s: 1.12, dissipate_s: 1.6 },
      },
    ],
  },
  portal_vortex: {
    schema: VFX_SCHEMA,
    id: "portal_vortex",
    role: "aura_ring",
    palette_id: "cyber_neon",
    seed: 7009,
    loop: true,
    loop_period_s: 1.6,
    fade_out_s: 0.30,
    nodes: [
      {
        id: "vortex_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 15.0,
        pixel_size: 2,
        outline_px: 1,
        fade_mode: "bayer4",
        glow_k: 0.50,
        ramp: ["#c7dbff", "#9183cf", "#7264ad", "#3d3466"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
      {
        id: "vortex_core",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 5.0,
        pixel_size: 1,
        outline_px: 1,
        fade_mode: "bayer4",
        glow_k: 0.50,
        ramp: ["#c7dbff", "#9cb7e6", "#9183cf", "#564a8a"],
        envelope: { start_s: 0.0, appear_s: 0.2, climax_s: 0.6, sustain_s: 1.1, dissipate_s: 1.6 },
      },
    ],
  },
  // --- 9 One-Shot Presets (loop: false) ---
  frost_nova: {
    schema: VFX_SCHEMA,
    id: "frost_nova",
    role: "magic_burst",
    palette_id: "endesga32",
    seed: 8001,
    loop: false,
    act: {
      windup_s: 0.05,
      release_s: 0.12,
      recovery_s: 0.42,
      hits: [
        { t_s: 0.12, tag: "freeze_pulse", freeze_s: 0.04, flash_s: 0.08, flash_color: "#c0cbdc", kick_px: 2.5, kick_s: 0.16 },
      ],
    },
    nodes: [
      {
        id: "frost_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 18.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outExpo",
        glow_k: 0.35,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db", "#124e89"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.14, sustain_s: 0.28, dissipate_s: 0.54 },
      },
      {
        id: "frost_shards",
        kind: "burst",
        z_layer: "over",
        count: 14,
        radius_px: 14.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 72.0,
        gravity_px_s2: 10.0,
        ease: "outExpo",
        glow_k: 0.35,
        ramp: ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.16, sustain_s: 0.30, dissipate_s: 0.50 },
      },
    ],
  },
  melee_slash: {
    schema: VFX_SCHEMA,
    id: "melee_slash",
    role: "melee_slash",
    palette_id: "endesga32",
    seed: 8002,
    loop: false,
    act: {
      windup_s: 0.04,
      release_s: 0.09,
      recovery_s: 0.28,
      hits: [
        { t_s: 0.09, tag: "slash_hit", freeze_s: 0.05, flash_s: 0.08, flash_color: "#ffffff", kick_px: 3.0, kick_s: 0.14 },
      ],
    },
    nodes: [
      {
        id: "slash_arcs",
        kind: "arc",
        z_layer: "over",
        count: 6,
        radius_px: 16.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outExpo",
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#c0cbdc", "#8b9bb4", "#5a6988"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.09, sustain_s: 0.18, dissipate_s: 0.36 },
      },
      {
        id: "slash_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 6.0,
        pixel_size: 1,
        outline_px: 1,
        ease: "outExpo",
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#fee761", "#f77622"],
        envelope: { start_s: 0.02, appear_s: 0.04, climax_s: 0.09, sustain_s: 0.14, dissipate_s: 0.26 },
      },
    ],
  },
  coin_pickup: {
    schema: VFX_SCHEMA,
    id: "coin_pickup",
    role: "ui_feedback",
    palette_id: "endesga32",
    seed: 8003,
    loop: false,
    nodes: [
      {
        id: "coin_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 6.0,
        pixel_size: 1,
        outline_px: 1,
        ease: "outBounce",
        glow_k: 0.50,
        ramp: ["#ffffff", "#fee761", "#feae34", "#d77643"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.10, sustain_s: 0.20, dissipate_s: 0.38 },
      },
      {
        id: "coin_sparkles",
        kind: "burst",
        z_layer: "over",
        count: 10,
        radius_px: 14.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 62.0,
        gravity_px_s2: -25.0,
        ease: "outBounce",
        glow_k: 0.45,
        ramp: ["#ffffff", "#fee761", "#feae34", "#d77643"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.12, sustain_s: 0.24, dissipate_s: 0.44 },
      },
    ],
  },
  level_up_burst: {
    schema: VFX_SCHEMA,
    id: "level_up_burst",
    role: "ui_feedback",
    palette_id: "endesga32",
    seed: 8004,
    loop: false,
    act: {
      windup_s: 0.04,
      release_s: 0.14,
      recovery_s: 0.48,
      hits: [
        { t_s: 0.14, tag: "chime_peak", freeze_s: 0.03, flash_s: 0.10, flash_color: "#fee761", kick_px: 2.0, kick_s: 0.16 },
      ],
    },
    nodes: [
      {
        id: "lvl_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 17.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outQuart",
        glow_k: 0.55,
        ramp: ["#ffffff", "#fee761", "#feae34", "#f77622"],
        envelope: { start_s: 0.0, appear_s: 0.06, climax_s: 0.18, sustain_s: 0.36, dissipate_s: 0.62 },
      },
      {
        id: "lvl_stars",
        kind: "burst",
        z_layer: "over",
        count: 14,
        radius_px: 14.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 54.0,
        gravity_px_s2: -30.0,
        ease: "outQuart",
        glow_k: 0.50,
        ramp: ["#ffffff", "#fee761", "#63c74d", "#2ce8f5"],
        envelope: { start_s: 0.02, appear_s: 0.08, climax_s: 0.22, sustain_s: 0.40, dissipate_s: 0.60 },
      },
    ],
  },
  laser_beam: {
    schema: VFX_SCHEMA,
    id: "laser_beam",
    role: "beam_pulse",
    palette_id: "endesga32",
    seed: 8005,
    loop: false,
    act: {
      windup_s: 0.04,
      release_s: 0.10,
      recovery_s: 0.30,
      hits: [
        { t_s: 0.10, tag: "beam_impact", freeze_s: 0.04, flash_s: 0.09, flash_color: "#f6757a", kick_px: 3.5, kick_s: 0.16 },
      ],
    },
    nodes: [
      {
        id: "beam_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 8.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outExpo",
        glow_k: 0.70,
        ramp: ["#ffffff", "#f6757a", "#e43b44", "#a22633"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.10, sustain_s: 0.20, dissipate_s: 0.36 },
      },
      {
        id: "beam_trail",
        kind: "trail",
        z_layer: "over",
        count: 12,
        radius_px: 16.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outExpo",
        glow_k: 0.65,
        ramp: ["#ffffff", "#f6757a", "#e43b44", "#ff0044"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.12, sustain_s: 0.24, dissipate_s: 0.40 },
      },
    ],
  },
  shield_break: {
    schema: VFX_SCHEMA,
    id: "shield_break",
    role: "hit_spark",
    palette_id: "endesga32",
    seed: 8006,
    loop: false,
    act: {
      windup_s: 0.03,
      release_s: 0.08,
      recovery_s: 0.42,
      hits: [
        { t_s: 0.08, tag: "shatter", freeze_s: 0.06, flash_s: 0.10, flash_color: "#2ce8f5", kick_px: 4.0, kick_s: 0.18 },
      ],
    },
    nodes: [
      {
        id: "shield_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 16.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "outQuart",
        glow_k: 0.45,
        ramp: ["#ffffff", "#2ce8f5", "#0099db", "#124e89"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.10, sustain_s: 0.24, dissipate_s: 0.48 },
      },
      {
        id: "shield_shards",
        kind: "debris",
        z_layer: "over",
        count: 12,
        radius_px: 16.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 70.0,
        gravity_px_s2: 95.0,
        ease: "outQuart",
        glow_k: 0.40,
        ramp: ["#ffffff", "#c0cbdc", "#2ce8f5", "#0099db"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.16, sustain_s: 0.30, dissipate_s: 0.50 },
      },
    ],
  },
  blood_splat: {
    schema: VFX_SCHEMA,
    id: "blood_splat",
    role: "debris_burst",
    palette_id: "endesga32",
    seed: 8007,
    loop: false,
    nodes: [
      {
        id: "splat_drops",
        kind: "debris",
        z_layer: "over",
        count: 14,
        radius_px: 15.0,
        pixel_size: 2,
        outline_px: 1,
        speed_px_s: 66.0,
        gravity_px_s2: 120.0,
        ease: "outQuad",
        fade_mode: "shrink",
        ramp: ["#f6757a", "#e43b44", "#a22633", "#733e39"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.12, sustain_s: 0.28, dissipate_s: 0.48 },
      },
      {
        id: "splat_flash",
        kind: "flash",
        z_layer: "over",
        count: 1,
        radius_px: 5.0,
        pixel_size: 1,
        outline_px: 1,
        ease: "outQuad",
        fade_mode: "shrink",
        ramp: ["#f6757a", "#e43b44", "#a22633"],
        envelope: { start_s: 0.0, appear_s: 0.02, climax_s: 0.06, sustain_s: 0.12, dissipate_s: 0.22 },
      },
    ],
  },
  chain_lightning: {
    schema: VFX_SCHEMA,
    id: "chain_lightning",
    role: "magic_burst",
    palette_id: "cyber_neon",
    seed: 8008,
    loop: false,
    act: {
      windup_s: 0.03,
      release_s: 0.08,
      recovery_s: 0.36,
      hits: [
        { t_s: 0.08, tag: "zap_1", freeze_s: 0.03, flash_s: 0.06, flash_color: "#c7dbff", kick_px: 2.0, kick_s: 0.12 },
        { t_s: 0.22, tag: "zap_2", freeze_s: 0.03, flash_s: 0.06, flash_color: "#94c4db", kick_px: 2.5, kick_s: 0.14 },
      ],
    },
    nodes: [
      {
        id: "zap_arcs",
        kind: "arc",
        z_layer: "over",
        count: 8,
        radius_px: 17.0,
        pixel_size: 1,
        outline_px: 1,
        ease: "outQuart",
        glow_k: 0.65,
        ramp: ["#c7dbff", "#9cb7e6", "#9183cf", "#7264ad"],
        envelope: { start_s: 0.0, appear_s: 0.03, climax_s: 0.12, sustain_s: 0.26, dissipate_s: 0.44 },
      },
      {
        id: "zap_sparks",
        kind: "burst",
        z_layer: "over",
        count: 10,
        radius_px: 14.0,
        pixel_size: 1,
        outline_px: 1,
        speed_px_s: 60.0,
        gravity_px_s2: 0.0,
        ease: "outQuart",
        glow_k: 0.60,
        ramp: ["#c7dbff", "#94c4db", "#7a95cc"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.14, sustain_s: 0.28, dissipate_s: 0.42 },
      },
    ],
  },
  shadow_dash: {
    schema: VFX_SCHEMA,
    id: "shadow_dash",
    role: "aura_ring",
    palette_id: "cyber_neon",
    seed: 8009,
    loop: false,
    nodes: [
      {
        id: "dash_ring",
        kind: "ring",
        z_layer: "ground",
        count: 1,
        radius_px: 15.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "inBack",
        fade_mode: "bayer4",
        ramp: ["#9183cf", "#7264ad", "#564a8a", "#282245"],
        envelope: { start_s: 0.0, appear_s: 0.04, climax_s: 0.14, sustain_s: 0.26, dissipate_s: 0.42 },
      },
      {
        id: "dash_trail",
        kind: "trail",
        z_layer: "over",
        count: 10,
        radius_px: 14.0,
        pixel_size: 2,
        outline_px: 1,
        ease: "inBack",
        fade_mode: "bayer4",
        ramp: ["#9183cf", "#7264ad", "#3d3466", "#171429"],
        envelope: { start_s: 0.02, appear_s: 0.06, climax_s: 0.16, sustain_s: 0.28, dissipate_s: 0.44 },
      },
    ],
  },
});

/**
 * Combined frozen map of all 24 `vsvfx/1` presets (6 core + 18 extended).
 */
export const ALL_VFX_PRESETS = Object.freeze({
  ...BUILTIN_VFX_PRESETS,
  ...VFX_EXTENDED_PRESETS,
});

/**
 * Return sorted names of all 24 built-in + extended `vsvfx/1` presets.
 * @returns {string[]}
 */
export function getAllVfxPresetNames() {
  return Object.keys(ALL_VFX_PRESETS).sort();
}

/**
 * Return a deep clone of any `vsvfx/1` preset (core or extended), or `null` if unknown.
 * @param {string} name
 * @returns {object|null}
 */
export function getVfxPreset(name) {
  const key = String(name ?? "").trim();
  if (!Object.prototype.hasOwnProperty.call(ALL_VFX_PRESETS, key)) {
    return null;
  }
  return _vfxDeepClone(ALL_VFX_PRESETS[key]);
}

/**
 * Evaluate a 5-stage monotonic `vsvfx/1` temporal envelope at time `t` seconds.
 * `start_s === 0` triggers synchronously at `t === 0`.
 * @param {object} env
 * @param {number} t
 * @returns {{ active: boolean, stage: string, alpha: number, scale: number, progress: number }}
 */
export function evalVfxEnvelope(env, t) {
  if (!_vfxIsPlainObject(env) || !_vfxIsFiniteNum(t)) {
    return { active: false, stage: "idle", alpha: 0.0, scale: 0.0, progress: 0.0 };
  }
  const vals = new Array(5);
  for (let i = 0; i < 5; i++) {
    const v = env[VFX_ENVELOPE_KEYS[i]];
    if (!_vfxIsFiniteNum(v)) {
      return { active: false, stage: "idle", alpha: 0.0, scale: 0.0, progress: 0.0 };
    }
    vals[i] = v;
  }
  const [startS, appearS, climaxS, sustainS, dissipateS] = vals;
  if (t < startS) {
    return { active: false, stage: "idle", alpha: 0.0, scale: 0.0, progress: 0.0 };
  }
  if (t > dissipateS) {
    return { active: false, stage: "done", alpha: 0.0, scale: 0.0, progress: 1.0 };
  }
  const total = dissipateS - startS;
  const progress = total <= 1e-9 ? 1.0 : _vfxClamp((t - startS) / total, 0.0, 1.0);
  if (total <= 1e-9) {
    return { active: true, stage: "climax", alpha: 1.0, scale: 1.0, progress: 1.0 };
  }
  if (t < appearS) {
    const span = appearS - startS;
    const u = span <= 1e-9 ? 1.0 : _vfxClamp((t - startS) / span, 0.0, 1.0);
    const eased = u * (2.0 - u);
    return { active: true, stage: "appearance", alpha: eased, scale: 0.35 + 0.65 * eased, progress };
  }
  if (t <= climaxS) {
    const span = climaxS - appearS;
    const u = span <= 1e-9 ? 1.0 : _vfxClamp((t - appearS) / span, 0.0, 1.0);
    return { active: true, stage: "climax", alpha: 1.0, scale: 1.0 + 0.15 * Math.sin(u * Math.PI), progress };
  }
  if (t <= sustainS) {
    const span = sustainS - climaxS;
    const u = span <= 1e-9 ? 1.0 : _vfxClamp((t - climaxS) / span, 0.0, 1.0);
    return { active: true, stage: "sustain", alpha: 1.0 - 0.15 * u, scale: 1.0 - 0.05 * u, progress };
  }
  const span = dissipateS - sustainS;
  const u = span <= 1e-9 ? 1.0 : _vfxClamp((t - sustainS) / span, 0.0, 1.0);
  const fade = (1.0 - u) * (1.0 - u);
  return { active: true, stage: "dissipation", alpha: 0.85 * fade, scale: 0.95 + 0.25 * u, progress };
}

function _vfxEmptyBudget() {
  return {
    node_count: 0,
    max_nodes: VFX_MAX_NODES,
    max_specks_per_node: VFX_MAX_SPECKS_PER_NODE,
    total_peak_specks: 0,
    max_total_peak_specks: VFX_MAX_TOTAL_PEAK_SPECKS,
    visual_duration_s: 0.0,
    duration_s: 0.0,
    total_duration_s: 0.0,
    max_duration_s: VFX_MAX_DURATION_S,
    uses_light: false,
    uses_shockwave: false,
    vram_bytes: 0,
    extra_dc: 0,
  };
}

function _vfxResolveExtends(specObj) {
  if (specObj.extends === undefined || specObj.extends === null) {
    return { ok: true, merged: _vfxDeepClone(specObj), error: null };
  }
  const parentName = specObj.extends;
  if (typeof parentName !== "string" || !Object.prototype.hasOwnProperty.call(ALL_VFX_PRESETS, parentName)) {
    return {
      ok: false,
      merged: null,
      error: `Unknown extends preset '${String(parentName)}'`,
    };
  }
  const merged = _vfxDeepClone(ALL_VFX_PRESETS[parentName]);
  const keys = Object.keys(specObj);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === "extends") continue;
    const val = specObj[k];
    if (k === "game_feel" && _vfxIsPlainObject(val) && _vfxIsPlainObject(merged.game_feel)) {
      merged.game_feel = { ...merged.game_feel, ..._vfxDeepClone(val) };
    } else {
      merged[k] = _vfxDeepClone(val);
    }
  }
  // When child specifies extends + valid ramp_preset without explicit palette_id/palette_colors,
  // clear inherited palette_id so the requested ramp_preset renders true-hue.
  const rawChildRp = specObj.ramp_preset;
  const hasChildRp = typeof rawChildRp === "string"
    && Object.prototype.hasOwnProperty.call(VFX_RAMPS, rawChildRp.trim().toLowerCase());
  const hasChildPalette = Object.prototype.hasOwnProperty.call(specObj, "palette_id")
    || Object.prototype.hasOwnProperty.call(specObj, "palette_colors");
  if (hasChildRp && !hasChildPalette) {
    merged.palette_id = null;
  }
  merged.extends = parentName;
  return { ok: true, merged, error: null };
}

function _vfxLookupBuiltinPalette(id) {
  if (!id) return null;
  if (Object.prototype.hasOwnProperty.call(BUILTIN_PALETTES, id)) {
    return { id, colors: BUILTIN_PALETTES[id].slice() };
  }
  const low = id.toLowerCase();
  if (Object.prototype.hasOwnProperty.call(BUILTIN_PALETTES, low)) {
    return { id: low, colors: BUILTIN_PALETTES[low].slice() };
  }
  return null;
}

/**
 * Compile a `vsvfx/1` spec object (or built-in preset name) into `{ ok, compiled, report }`.
 * Enforces closed budgets (`max_nodes=16`, `max_specks_per_node=48`, `total_peak_specks<=192`,
 * `max_duration=10.0`, `vram_bytes=0`, `extra_dc=0`) and Oklab palette ramp locking.
 * @param {string|object} spec
 * @returns {{ ok: boolean, compiled: object|null, report: object }}
 */
export function compileVfxTree(spec) {
  const errors = [];
  const warnings = [];
  const schemaNotes = [];
  let degraded = false;

  const fail = () => ({
    ok: false,
    compiled: null,
    report: {
      ok: false,
      errors,
      warnings,
      degraded,
      schema_notes: schemaNotes,
      budget: _vfxEmptyBudget(),
      palette_locked: false,
      palette_id: "",
      palette_source: "none",
      resolved_palette_colors: [],
      schema: VFX_SCHEMA,
    },
  });

  let rawSpec = null;
  if (typeof spec === "string") {
    const preset = getVfxPreset(spec);
    if (!preset) {
      errors.push(`Unknown VFX preset '${spec.trim()}'`);
      return fail();
    }
    rawSpec = preset;
  } else if (_vfxIsPlainObject(spec)) {
    rawSpec = spec;
  } else {
    errors.push("spec must be a preset name string or vsvfx/1 object");
    return fail();
  }

  const ext = _vfxResolveExtends(rawSpec);
  if (!ext.ok || !ext.merged) {
    errors.push(ext.error || "failed to resolve extends");
    return fail();
  }
  const merged = ext.merged;
  const inheritedNodes = Object.prototype.hasOwnProperty.call(rawSpec, "extends")
    && rawSpec.extends !== null
    && rawSpec.extends !== undefined
    && !Object.prototype.hasOwnProperty.call(rawSpec, "nodes");

  const schema = merged.schema === undefined ? VFX_SCHEMA : merged.schema;
  if (schema !== VFX_SCHEMA) {
    errors.push(`Unsupported schema '${String(schema)}'; expected '${VFX_SCHEMA}'`);
  }

  const role = merged.role;
  if (typeof role !== "string" || !VFX_ROLE_SET.has(role)) {
    errors.push(`Invalid role '${String(role)}'`);
  }

  let seed = 0;
  const seedRaw = merged.seed === undefined ? 0 : merged.seed;
  if (typeof seedRaw !== "number" || !Number.isFinite(seedRaw) || !Number.isInteger(seedRaw)) {
    errors.push(`Invalid seed '${String(seedRaw)}'; expected integer`);
  } else {
    seed = seedRaw >>> 0;
  }

  const assetId = String(merged.id || role || "vfx_effect").trim() || "vfx_effect";

  // Palette resolution: palette_colors override > BUILTIN_PALETTES[palette_id]
  let paletteId = "";
  if (merged.palette_id !== undefined && merged.palette_id !== null) {
    if (typeof merged.palette_id !== "string") {
      errors.push("palette_id must be a string");
    } else {
      paletteId = merged.palette_id.trim();
    }
  }

  let resolvedPaletteColors = [];
  let paletteLocked = false;
  let paletteSource = "none";

  if (merged.palette_colors !== undefined && merged.palette_colors !== null) {
    if (!Array.isArray(merged.palette_colors)) {
      errors.push("palette_colors must be an array of hex strings");
    } else {
      const parsed = parsePaletteHexColors(merged.palette_colors);
      const limited = parsed.hexList.slice(0, 64);
      if (limited.length < 2) {
        errors.push("palette_colors must contain at least 2 valid hex colors");
      } else {
        resolvedPaletteColors = limited;
        paletteLocked = true;
        paletteSource = "override";
      }
    }
  } else if (paletteId) {
    const found = _vfxLookupBuiltinPalette(paletteId);
    if (found) {
      paletteId = found.id;
      resolvedPaletteColors = found.colors;
      paletteLocked = true;
      paletteSource = "builtin";
    } else {
      degraded = true;
      paletteLocked = false;
      paletteSource = "unlocked";
      const note = `Unknown palette_id '${paletteId}' without palette_colors override; kept original ramp stops unlocked`;
      schemaNotes.push(note);
      warnings.push(note);
    }
  }

  // Root-level v1.6.8 craft fields
  let loopFlag = false;
  if (merged.loop !== undefined && merged.loop !== null) {
    if (typeof merged.loop !== "boolean") {
      errors.push("loop must be a boolean");
    } else {
      loopFlag = merged.loop;
    }
  }

  let fadeOutS = 0.25;
  if (merged.fade_out_s !== undefined && merged.fade_out_s !== null) {
    if (!_vfxIsFiniteNum(merged.fade_out_s)) {
      errors.push("fade_out_s must be a finite number");
    } else {
      const fv = merged.fade_out_s;
      if (fv < 0.0 || fv > VFX_MAX_FADE_OUT_S) {
        fadeOutS = _vfxClamp(fv, 0.0, VFX_MAX_FADE_OUT_S);
        degraded = true;
        schemaNotes.push(`Clamped fade_out_s from ${fv} to ${fadeOutS} (range [0, ${VFX_MAX_FADE_OUT_S}])`);
      } else {
        fadeOutS = fv;
      }
    }
  }

  let rootRpKey = "";
  if (merged.ramp_preset !== undefined && merged.ramp_preset !== null) {
    if (typeof merged.ramp_preset !== "string") {
      degraded = true;
      schemaNotes.push(`Unknown ramp_preset '${String(merged.ramp_preset)}'; ignored`);
    } else {
      const cand = merged.ramp_preset.trim().toLowerCase();
      if (cand && Object.prototype.hasOwnProperty.call(VFX_RAMPS, cand)) {
        rootRpKey = cand;
      } else if (cand) {
        degraded = true;
        schemaNotes.push(`Unknown ramp_preset '${String(merged.ramp_preset)}'; ignored`);
      }
    }
  }

  let rootFadeMode = "alpha";
  if (merged.fade_mode !== undefined && merged.fade_mode !== null) {
    if (typeof merged.fade_mode === "string" && VFX_FADE_MODE_SET.has(merged.fade_mode)) {
      rootFadeMode = merged.fade_mode;
    } else {
      degraded = true;
      schemaNotes.push(`Unknown fade_mode '${String(merged.fade_mode)}'; defaulted to 'alpha'`);
    }
  }

  let rootEase = "linear";
  if (merged.ease !== undefined && merged.ease !== null) {
    if (typeof merged.ease === "string" && VFX_EASE_MODE_SET.has(merged.ease)) {
      rootEase = merged.ease;
    } else {
      degraded = true;
      schemaNotes.push(`Unknown ease '${String(merged.ease)}'; defaulted to 'linear'`);
    }
  }

  let rootGlowK = 0.0;
  if (merged.glow_k !== undefined && merged.glow_k !== null) {
    if (!_vfxIsFiniteNum(merged.glow_k)) {
      errors.push("glow_k must be a finite number");
    } else {
      const gv = merged.glow_k;
      if (gv < 0.0 || gv > VFX_MAX_GLOW_K) {
        rootGlowK = _vfxClamp(gv, 0.0, VFX_MAX_GLOW_K);
        degraded = true;
        schemaNotes.push(`Clamped glow_k from ${gv} to ${rootGlowK} (range [0, ${VFX_MAX_GLOW_K}])`);
      } else {
        rootGlowK = gv;
      }
    }
  }

  let rootFlipX = false;
  if (merged.flip_x !== undefined && merged.flip_x !== null) {
    if (typeof merged.flip_x !== "boolean") {
      errors.push("flip_x must be a boolean");
    } else {
      rootFlipX = merged.flip_x;
    }
  }

  let rootFlipY = false;
  if (merged.flip_y !== undefined && merged.flip_y !== null) {
    if (typeof merged.flip_y !== "boolean") {
      errors.push("flip_y must be a boolean");
    } else {
      rootFlipY = merged.flip_y;
    }
  }

  let rootAngleDeg = 0.0;
  if (merged.angle_deg !== undefined && merged.angle_deg !== null) {
    if (!_vfxIsFiniteNum(merged.angle_deg)) {
      errors.push("angle_deg must be a finite number");
    } else {
      rootAngleDeg = merged.angle_deg;
    }
  }

  // game_feel validation
  const gfOut = {
    hit_flash_s: 0.0,
    hit_flash_color: VFX_DEFAULT_HIT_FLASH_COLOR,
    hitstop_s: 0.0,
    camera_kick_px: 0.0,
    camera_kick_s: 0.0,
  };
  if (merged.game_feel !== undefined && merged.game_feel !== null) {
    if (!_vfxIsPlainObject(merged.game_feel)) {
      errors.push("game_feel must be an object");
    } else {
      const gf = merged.game_feel;
      const caps = [
        ["hit_flash_s", VFX_MAX_HIT_FLASH_S],
        ["hitstop_s", VFX_MAX_HITSTOP_S],
        ["camera_kick_px", VFX_MAX_CAMERA_KICK_PX],
        ["camera_kick_s", VFX_MAX_CAMERA_KICK_S],
      ];
      for (let ci = 0; ci < caps.length; ci++) {
        const [fieldName, maxVal] = caps[ci];
        if (gf[fieldName] === undefined || gf[fieldName] === null) continue;
        const val = gf[fieldName];
        if (!_vfxIsFiniteNum(val)) {
          errors.push(`game_feel.${fieldName} must be a finite number`);
          continue;
        }
        if (val < 0.0 || val > maxVal) {
          const cl = _vfxClamp(val, 0.0, maxVal);
          gfOut[fieldName] = cl;
          degraded = true;
          schemaNotes.push(`Clamped game_feel.${fieldName} from ${val} to ${cl} (range [0, ${maxVal}])`);
        } else {
          gfOut[fieldName] = val;
        }
      }
      if (gf.hit_flash_color !== undefined && gf.hit_flash_color !== null) {
        const normC = _vfxNormalizeHex(gf.hit_flash_color);
        if (!normC) {
          errors.push(`Invalid game_feel.hit_flash_color '${String(gf.hit_flash_color)}'`);
        } else {
          gfOut.hit_flash_color = normC;
        }
      }
    }
  }

  // nodes validation
  if (!Array.isArray(merged.nodes) || merged.nodes.length === 0) {
    errors.push("nodes must be a non-empty array");
    return fail();
  }
  if (merged.nodes.length > VFX_MAX_NODES) {
    errors.push(`nodes count ${merged.nodes.length} exceeds max_nodes=${VFX_MAX_NODES}`);
    return fail();
  }

  const compiledNodes = [];
  const seenIds = new Set();
  let usesLight = false;
  let usesShockwave = false;

  for (let idx = 0; idx < merged.nodes.length; idx++) {
    const prefix = `nodes[${idx}]`;
    const node = merged.nodes[idx];
    if (!_vfxIsPlainObject(node)) {
      errors.push(`${prefix} must be an object`);
      continue;
    }

    const nid = String(node.id || `node_${idx}`).trim() || `node_${idx}`;
    if (seenIds.has(nid)) {
      errors.push(`${prefix}.id '${nid}' is duplicated`);
      continue;
    }
    seenIds.add(nid);

    const kind = node.kind;
    if (typeof kind !== "string" || !VFX_KIND_SET.has(kind)) {
      errors.push(`${prefix}.kind '${String(kind)}' invalid`);
      continue;
    }

    let zLayer = _vfxDefaultZLayer(kind);
    if (node.z_layer !== undefined && node.z_layer !== null) {
      if (typeof node.z_layer !== "string" || !VFX_Z_LAYER_SET.has(node.z_layer)) {
        errors.push(`${prefix}.z_layer '${String(node.z_layer)}' invalid; expected 'over' or 'ground'`);
        continue;
      }
      zLayer = node.z_layer;
    }

    // Envelope validation
    if (!_vfxIsPlainObject(node.envelope)) {
      errors.push(`${prefix}.envelope must be an object`);
      continue;
    }
    const envVals = new Array(5);
    let envOk = true;
    for (let ei = 0; ei < 5; ei++) {
      const ek = VFX_ENVELOPE_KEYS[ei];
      if (!Object.prototype.hasOwnProperty.call(node.envelope, ek)) {
        errors.push(`${prefix}.envelope.${ek} is required`);
        envOk = false;
        break;
      }
      const ev = node.envelope[ek];
      if (!_vfxIsFiniteNum(ev)) {
        errors.push(`${prefix}.envelope.${ek} must be a finite number`);
        envOk = false;
        break;
      }
      if (ev < 0.0) {
        errors.push(`${prefix}.envelope.${ek} must be non-negative (got ${ev})`);
        envOk = false;
        break;
      }
      envVals[ei] = ev;
    }
    if (!envOk) continue;

    for (let ei = 1; ei < 5; ei++) {
      if (envVals[ei] < envVals[ei - 1]) {
        errors.push(`${prefix}.envelope must be monotonic: ${VFX_ENVELOPE_KEYS[ei]} < ${VFX_ENVELOPE_KEYS[ei - 1]}`);
        envOk = false;
        break;
      }
    }
    if (!envOk) continue;

    if (envVals[4] > VFX_MAX_DURATION_S) {
      const origEnd = envVals[4];
      const scale = VFX_MAX_DURATION_S / origEnd;
      for (let ei = 0; ei < 5; ei++) {
        envVals[ei] = Math.min(VFX_MAX_DURATION_S, envVals[ei] * scale);
      }
      envVals[4] = VFX_MAX_DURATION_S;
      for (let ei = 1; ei < 5; ei++) {
        if (envVals[ei] < envVals[ei - 1]) envVals[ei] = envVals[ei - 1];
      }
      degraded = true;
      schemaNotes.push(`Scaled ${prefix}.envelope from ${origEnd}s down to ${VFX_MAX_DURATION_S}s`);
    }

    const envelope = {
      start_s: Math.round(envVals[0] * 1e6) / 1e6,
      appear_s: Math.round(envVals[1] * 1e6) / 1e6,
      climax_s: Math.round(envVals[2] * 1e6) / 1e6,
      sustain_s: Math.round(envVals[3] * 1e6) / 1e6,
      dissipate_s: Math.round(envVals[4] * 1e6) / 1e6,
    };

    // Count validation / soft clamping
    let count = _vfxDefaultCountForKind(kind);
    if (node.count !== undefined && node.count !== null) {
      if (!_vfxIsFiniteNum(node.count)) {
        errors.push(`${prefix}.count must be a finite number`);
        continue;
      }
      const cInt = Math.round(node.count);
      if (cInt < 0 || cInt > VFX_MAX_SPECKS_PER_NODE) {
        const clC = Math.max(0, Math.min(VFX_MAX_SPECKS_PER_NODE, cInt));
        degraded = true;
        schemaNotes.push(`Clamped ${prefix}.count from ${cInt} to ${clC} (range [0, ${VFX_MAX_SPECKS_PER_NODE}])`);
        count = clC;
      } else {
        count = cInt;
      }
    }

    // Ramp validation + 5-level extends/ramp_preset precedence + Oklab palette lock
    let existingRampNorm = null;
    if (node.ramp !== undefined && node.ramp !== null) {
      if (!Array.isArray(node.ramp) || node.ramp.length === 0) {
        errors.push(`${prefix}.ramp must be a non-empty array of hex colors`);
        continue;
      }
      const tmpNorm = [];
      let badHex = false;
      for (let ci = 0; ci < node.ramp.length; ci++) {
        const nc = _vfxNormalizeHex(node.ramp[ci]);
        if (!nc) {
          errors.push(`${prefix}.ramp[${ci}] invalid hex color '${String(node.ramp[ci])}'`);
          badHex = true;
          break;
        }
        tmpNorm.push(nc);
      }
      if (badHex) continue;
      existingRampNorm = tmpNorm;
    }

    let nodeRpKey = "";
    if (node.ramp_preset !== undefined && node.ramp_preset !== null) {
      if (typeof node.ramp_preset !== "string") {
        degraded = true;
        schemaNotes.push(`Unknown ${prefix}.ramp_preset '${String(node.ramp_preset)}'; ignored`);
      } else {
        const candNrp = node.ramp_preset.trim().toLowerCase();
        if (candNrp && Object.prototype.hasOwnProperty.call(VFX_RAMPS, candNrp)) {
          nodeRpKey = candNrp;
        } else if (candNrp) {
          degraded = true;
          schemaNotes.push(`Unknown ${prefix}.ramp_preset '${String(node.ramp_preset)}'; ignored`);
        }
      }
    }

    let rampNorm;
    if (nodeRpKey) {
      const srcRp = VFX_RAMPS[nodeRpKey];
      const targetLen = existingRampNorm !== null
        ? Math.max(2, Math.min(VFX_MAX_RAMP_STOPS, existingRampNorm.length))
        : srcRp.length;
      rampNorm = fitRamp(srcRp, targetLen);
    } else if (!inheritedNodes && existingRampNorm !== null) {
      rampNorm = existingRampNorm.slice();
    } else if (rootRpKey) {
      const srcRp = VFX_RAMPS[rootRpKey];
      const targetLen = existingRampNorm !== null
        ? Math.max(2, Math.min(VFX_MAX_RAMP_STOPS, existingRampNorm.length))
        : srcRp.length;
      rampNorm = fitRamp(srcRp, targetLen);
    } else if (existingRampNorm !== null) {
      rampNorm = existingRampNorm.slice();
    } else {
      rampNorm = ["#ffffff", "#c0cbdc"];
      warnings.push(`${prefix}.ramp omitted; defaulted to ['#ffffff', '#c0cbdc']`);
    }

    if (rampNorm.length > VFX_MAX_RAMP_STOPS) {
      degraded = true;
      schemaNotes.push(`Truncated ${prefix}.ramp from ${rampNorm.length} to ${VFX_MAX_RAMP_STOPS} stops`);
      rampNorm = rampNorm.slice(0, VFX_MAX_RAMP_STOPS);
    }

    const rampOriginal = rampNorm.slice();
    const rampLocked = paletteLocked && resolvedPaletteColors.length >= 2
      ? _vfxSnapRampOklab(rampNorm, resolvedPaletteColors)
      : rampNorm.slice();

    // Node-level craft fields (inherit root defaults when omitted)
    let nFadeMode = rootFadeMode;
    if (node.fade_mode !== undefined && node.fade_mode !== null) {
      if (typeof node.fade_mode === "string" && VFX_FADE_MODE_SET.has(node.fade_mode)) {
        nFadeMode = node.fade_mode;
      } else {
        degraded = true;
        schemaNotes.push(`Unknown ${prefix}.fade_mode '${String(node.fade_mode)}'; defaulted to '${rootFadeMode}'`);
      }
    }

    let nEase = rootEase;
    if (node.ease !== undefined && node.ease !== null) {
      if (typeof node.ease === "string" && VFX_EASE_MODE_SET.has(node.ease)) {
        nEase = node.ease;
      } else {
        degraded = true;
        schemaNotes.push(`Unknown ${prefix}.ease '${String(node.ease)}'; defaulted to '${rootEase}'`);
      }
    }

    let nGlowK = rootGlowK;
    if (node.glow_k !== undefined && node.glow_k !== null) {
      if (!_vfxIsFiniteNum(node.glow_k)) {
        errors.push(`${prefix}.glow_k must be a finite number`);
        continue;
      }
      const gv = node.glow_k;
      if (gv < 0.0 || gv > VFX_MAX_GLOW_K) {
        nGlowK = _vfxClamp(gv, 0.0, VFX_MAX_GLOW_K);
        degraded = true;
        schemaNotes.push(`Clamped ${prefix}.glow_k from ${gv} to ${nGlowK} (range [0, ${VFX_MAX_GLOW_K}])`);
      } else {
        nGlowK = gv;
      }
    }

    let nFlipX = rootFlipX;
    if (node.flip_x !== undefined && node.flip_x !== null) {
      if (typeof node.flip_x !== "boolean") {
        errors.push(`${prefix}.flip_x must be a boolean`);
        continue;
      }
      nFlipX = node.flip_x;
    }

    let nFlipY = rootFlipY;
    if (node.flip_y !== undefined && node.flip_y !== null) {
      if (typeof node.flip_y !== "boolean") {
        errors.push(`${prefix}.flip_y must be a boolean`);
        continue;
      }
      nFlipY = node.flip_y;
    }

    let nAngleDeg = rootAngleDeg;
    if (node.angle_deg !== undefined && node.angle_deg !== null) {
      if (!_vfxIsFiniteNum(node.angle_deg)) {
        errors.push(`${prefix}.angle_deg must be a finite number`);
        continue;
      }
      nAngleDeg = node.angle_deg;
    }

    // Geometry / motion numeric fields with soft bounds
    let radiusPx = 12.0;
    if (node.radius_px !== undefined && node.radius_px !== null) {
      if (!_vfxIsFiniteNum(node.radius_px)) {
        errors.push(`${prefix}.radius_px must be a finite number`);
        continue;
      }
      radiusPx = node.radius_px;
      if (radiusPx < 1.0 || radiusPx > VFX_MAX_RADIUS_PX) {
        const clR = _vfxClamp(radiusPx, 1.0, VFX_MAX_RADIUS_PX);
        degraded = true;
        schemaNotes.push(`Clamped ${prefix}.radius_px from ${radiusPx} to ${clR} (range [1, ${VFX_MAX_RADIUS_PX}])`);
        radiusPx = clR;
      }
    }

    let pixelSize = 1;
    if (node.pixel_size !== undefined && node.pixel_size !== null) {
      if (!_vfxIsFiniteNum(node.pixel_size)) {
        errors.push(`${prefix}.pixel_size must be a finite number`);
        continue;
      }
      pixelSize = Math.round(node.pixel_size);
      if (pixelSize < 1 || pixelSize > VFX_MAX_PIXEL_SIZE) {
        const clPs = Math.max(1, Math.min(VFX_MAX_PIXEL_SIZE, pixelSize));
        degraded = true;
        schemaNotes.push(`Clamped ${prefix}.pixel_size from ${pixelSize} to ${clPs} (range [1, ${VFX_MAX_PIXEL_SIZE}])`);
        pixelSize = clPs;
      }
    }

    let outlinePx = kind === "light_pulse" || kind === "decal_scorch" ? 0 : 1;
    if (node.outline_px !== undefined && node.outline_px !== null) {
      if (!_vfxIsFiniteNum(node.outline_px)) {
        errors.push(`${prefix}.outline_px must be a finite number`);
        continue;
      }
      outlinePx = Math.round(node.outline_px);
      if (outlinePx < 0 || outlinePx > VFX_MAX_OUTLINE_PX) {
        const clO = Math.max(0, Math.min(VFX_MAX_OUTLINE_PX, outlinePx));
        degraded = true;
        schemaNotes.push(`Clamped ${prefix}.outline_px from ${outlinePx} to ${clO} (range [0, ${VFX_MAX_OUTLINE_PX}])`);
        outlinePx = clO;
      }
    }

    const nodeEntry = {
      id: nid,
      kind,
      z_layer: zLayer,
      count,
      radius_px: radiusPx,
      pixel_size: pixelSize,
      outline_px: outlinePx,
      fade_mode: nFadeMode,
      glow_k: Math.round(nGlowK * 1e6) / 1e6,
      ease: nEase,
      flip_x: nFlipX,
      flip_y: nFlipY,
      angle_deg: Math.round(nAngleDeg * 1e6) / 1e6,
      ramp: rampLocked,
      ramp_original: rampOriginal,
      envelope,
    };
    if (nodeRpKey) {
      nodeEntry.ramp_preset = nodeRpKey;
    } else if (rootRpKey && (inheritedNodes || existingRampNorm === null)) {
      nodeEntry.ramp_preset = rootRpKey;
    }

    const optKeys = ["speed_px_s", "gravity_px_s2", "rise_px_s", "spread_deg"];
    for (let oi = 0; oi < optKeys.length; oi++) {
      const okKey = optKeys[oi];
      if (node[okKey] !== undefined && node[okKey] !== null) {
        if (!_vfxIsFiniteNum(node[okKey])) {
          errors.push(`${prefix}.${okKey} must be a finite number`);
          break;
        }
        nodeEntry[okKey] = node[okKey];
      }
    }

    if (node.offset_xy !== undefined && node.offset_xy !== null) {
      const oxy = node.offset_xy;
      if (Array.isArray(oxy) && oxy.length === 2 && _vfxIsFiniteNum(oxy[0]) && _vfxIsFiniteNum(oxy[1])) {
        nodeEntry.offset_xy = [oxy[0], oxy[1]];
      } else {
        errors.push(`${prefix}.offset_xy must be a pair of finite numbers`);
      }
    }

    if (kind === "light_pulse") usesLight = true;
    else if (kind === "shockwave") usesShockwave = true;

    compiledNodes.push(nodeEntry);
  }

  if (errors.length > 0) return fail();

  // Enforce closed total_peak_specks <= 192
  let peakSpecks = _vfxComputePeakSpecks(compiledNodes);
  if (peakSpecks > VFX_MAX_TOTAL_PEAK_SPECKS) {
    const origPeak = peakSpecks;
    while (peakSpecks > VFX_MAX_TOTAL_PEAK_SPECKS) {
      const evSet = new Set();
      for (let i = 0; i < compiledNodes.length; i++) {
        evSet.add(compiledNodes[i].envelope.start_s);
        evSet.add(compiledNodes[i].envelope.dissipate_s);
      }
      const events = Array.from(evSet).sort((a, b) => a - b);
      let worstT = events[0];
      let worstSum = -1;
      for (let ei = 0; ei < events.length; ei++) {
        const ts = events[ei];
        let s = 0;
        for (let ni = 0; ni < compiledNodes.length; ni++) {
          const nd = compiledNodes[ni];
          if (nd.envelope.start_s <= ts && ts <= nd.envelope.dissipate_s) s += nd.count;
        }
        if (s > worstSum) {
          worstSum = s;
          worstT = ts;
        }
      }
      let victim = null;
      let victimCnt = 0;
      for (let ni = 0; ni < compiledNodes.length; ni++) {
        const nd = compiledNodes[ni];
        if (nd.envelope.start_s <= worstT && worstT <= nd.envelope.dissipate_s) {
          const minKeep = nd.kind === "light_pulse" || nd.kind === "decal_scorch" ? 0 : 1;
          if (nd.count > minKeep && nd.count > victimCnt) {
            victimCnt = nd.count;
            victim = nd;
          }
        }
      }
      if (!victim) {
        for (let ni = 0; ni < compiledNodes.length; ni++) {
          const nd = compiledNodes[ni];
          if (nd.envelope.start_s <= worstT && worstT <= nd.envelope.dissipate_s && nd.count > victimCnt) {
            victimCnt = nd.count;
            victim = nd;
          }
        }
      }
      if (!victim) break;
      const excess = worstSum - VFX_MAX_TOTAL_PEAK_SPECKS;
      victim.count = Math.max(0, victim.count - Math.max(1, Math.min(excess, victim.count)));
      peakSpecks = _vfxComputePeakSpecks(compiledNodes);
    }
    degraded = true;
    schemaNotes.push(
      `Reduced node counts so total_peak_specks dropped from ${origPeak} to ${peakSpecks} (budget <= ${VFX_MAX_TOTAL_PEAK_SPECKS})`
    );
  }

  const nodesDurationS = _vfxComputeTotalDuration(compiledNodes);

  // Validate loop_period_s
  let loopPeriodS = 0.0;
  const lpRaw = merged.loop_period_s;
  if (loopFlag) {
    if (lpRaw !== undefined && lpRaw !== null) {
      if (!_vfxIsFiniteNum(lpRaw) || lpRaw <= 0.0) {
        errors.push(`loop_period_s must be a positive finite number (got ${String(lpRaw)})`);
      } else if (lpRaw < VFX_MIN_LOOP_PERIOD_S) {
        loopPeriodS = VFX_MIN_LOOP_PERIOD_S;
        degraded = true;
        schemaNotes.push(`Clamped loop_period_s from ${lpRaw}s to ${VFX_MIN_LOOP_PERIOD_S}s`);
      } else if (lpRaw > VFX_MAX_DURATION_S) {
        loopPeriodS = VFX_MAX_DURATION_S;
        degraded = true;
        schemaNotes.push(`Clamped loop_period_s from ${lpRaw}s to ${VFX_MAX_DURATION_S}s`);
      } else {
        loopPeriodS = lpRaw;
      }
    } else if (nodesDurationS <= 0.0) {
      errors.push("loop: true requires loop_period_s > 0 or positive node duration");
    } else if (nodesDurationS < VFX_MIN_LOOP_PERIOD_S) {
      loopPeriodS = VFX_MIN_LOOP_PERIOD_S;
      degraded = true;
      schemaNotes.push(`Clamped loop_period_s from ${nodesDurationS}s to ${VFX_MIN_LOOP_PERIOD_S}s`);
    } else if (nodesDurationS > VFX_MAX_DURATION_S) {
      loopPeriodS = VFX_MAX_DURATION_S;
      degraded = true;
      schemaNotes.push(`Clamped loop_period_s from ${nodesDurationS}s to ${VFX_MAX_DURATION_S}s`);
    } else {
      loopPeriodS = nodesDurationS;
    }
  } else if (lpRaw !== undefined && lpRaw !== null && _vfxIsFiniteNum(lpRaw) && lpRaw > 0.0) {
    loopPeriodS = _vfxClamp(lpRaw, VFX_MIN_LOOP_PERIOD_S, VFX_MAX_DURATION_S);
  }

  // Validate act choreography (hard-rejected with loop: true)
  let compiledAct = null;
  let maxHitT = 0.0;
  const actRaw = merged.act;
  if (actRaw !== undefined && actRaw !== null) {
    if (loopFlag) {
      errors.push("loop: true cannot be combined with non-null act");
    } else if (!_vfxIsPlainObject(actRaw)) {
      errors.push("act must be an object or null");
    } else {
      const phaseVals = { windup_s: 0.0, release_s: 0.0, recovery_s: 0.0 };
      const phaseKeys = ["windup_s", "release_s", "recovery_s"];
      for (let pi = 0; pi < phaseKeys.length; pi++) {
        const pk = phaseKeys[pi];
        const pv = actRaw[pk] === undefined ? 0.0 : actRaw[pk];
        if (!_vfxIsFiniteNum(pv) || pv < 0.0) {
          errors.push(`act.${pk} must be a non-negative finite number (got ${String(pv)})`);
        } else {
          phaseVals[pk] = pv;
        }
      }
      if (phaseVals.release_s < phaseVals.windup_s) {
        errors.push(`act.release_s (${phaseVals.release_s}) < act.windup_s (${phaseVals.windup_s})`);
      }
      if (phaseVals.release_s + phaseVals.recovery_s > VFX_MAX_DURATION_S) {
        errors.push(`act.release_s + act.recovery_s (${phaseVals.release_s + phaseVals.recovery_s}s) exceeds max_duration_s=${VFX_MAX_DURATION_S}s`);
      }

      const hitsRaw = actRaw.hits === undefined ? [] : actRaw.hits;
      const compiledHits = [];
      if (!Array.isArray(hitsRaw)) {
        errors.push("act.hits must be an array");
      } else if (hitsRaw.length > VFX_MAX_ACT_HITS) {
        errors.push(`act.hits count ${hitsRaw.length} exceeds MAX_ACT_HITS=${VFX_MAX_ACT_HITS}`);
      } else {
        for (let hi = 0; hi < hitsRaw.length; hi++) {
          const hp = `act.hits[${hi}]`;
          const hItem = hitsRaw[hi];
          if (!_vfxIsPlainObject(hItem)) {
            errors.push(`${hp} must be an object`);
            continue;
          }
          const ht = hItem.t_s;
          if (!_vfxIsFiniteNum(ht)) {
            errors.push(`${hp}.t_s must be a finite number`);
            continue;
          }
          if (ht < 0.0 || ht > VFX_MAX_DURATION_S) {
            errors.push(`${hp}.t_s (${ht}) out of range [0, ${VFX_MAX_DURATION_S}]`);
            continue;
          }
          const hTag = String(hItem.tag || `hit_${hi}`).trim() || `hit_${hi}`;
          const hFeel = {
            freeze_s: 0.0,
            flash_s: 0.0,
            flash_color: VFX_DEFAULT_HIT_FLASH_COLOR,
            kick_px: 0.0,
            kick_s: 0.0,
          };
          const fCaps = [
            ["freeze_s", VFX_MAX_HITSTOP_S],
            ["flash_s", VFX_MAX_HIT_FLASH_S],
            ["kick_px", VFX_MAX_CAMERA_KICK_PX],
            ["kick_s", VFX_MAX_CAMERA_KICK_S],
          ];
          for (let fi = 0; fi < fCaps.length; fi++) {
            const [fk, fmax] = fCaps[fi];
            if (hItem[fk] === undefined || hItem[fk] === null) continue;
            const fv = hItem[fk];
            if (!_vfxIsFiniteNum(fv)) {
              errors.push(`${hp}.${fk} must be a finite number`);
              continue;
            }
            if (fv < 0.0 || fv > fmax) {
              const clampedFv = _vfxClamp(fv, 0.0, fmax);
              hFeel[fk] = clampedFv;
              degraded = true;
              schemaNotes.push(`Clamped ${hp}.${fk} from ${fv} to ${clampedFv} (range [0, ${fmax}])`);
            } else {
              hFeel[fk] = fv;
            }
          }
          if (hFeel.kick_px > 0.0 && (hItem.kick_s === undefined || hItem.kick_s === null)) {
            hFeel.kick_s = 0.16;
          }
          if (hItem.flash_color !== undefined && hItem.flash_color !== null) {
            const ncFc = _vfxNormalizeHex(hItem.flash_color);
            if (!ncFc) {
              errors.push(`Invalid ${hp}.flash_color '${String(hItem.flash_color)}'`);
            } else {
              hFeel.flash_color = ncFc;
            }
          }
          compiledHits.push({
            t_s: Math.round(ht * 1e6) / 1e6,
            tag: hTag,
            ...hFeel,
          });
          if (ht > maxHitT) maxHitT = ht;
        }
        // Stable sort ascending by t_s
        compiledHits.sort((a, b) => a.t_s - b.t_s);
      }

      compiledAct = {
        windup_s: Math.round(phaseVals.windup_s * 1e6) / 1e6,
        release_s: Math.round(phaseVals.release_s * 1e6) / 1e6,
        recovery_s: Math.round(phaseVals.recovery_s * 1e6) / 1e6,
        hits: compiledHits,
      };
      if (
        merged.game_feel !== undefined
        && merged.game_feel !== null
        && compiledHits.length > 0
        && (gfOut.hit_flash_s > 0.0 || gfOut.hitstop_s > 0.0 || gfOut.camera_kick_px > 0.0)
      ) {
        warnings.push("Both root game_feel and non-empty act.hits are specified; act.hits supersedes root game_feel at runtime");
      }
      if (maxHitT > nodesDurationS) {
        warnings.push(`act hit at ${maxHitT}s extends past visual duration ${nodesDurationS}s`);
      }
    }
  }

  if (errors.length > 0) return fail();

  const visualDurationS = Math.round((loopFlag ? loopPeriodS : nodesDurationS) * 1e6) / 1e6;
  const effectiveDurationS = Math.round(
    (compiledAct !== null ? Math.max(nodesDurationS, maxHitT) : visualDurationS) * 1e6
  ) / 1e6;
  const budget = {
    node_count: compiledNodes.length,
    max_nodes: VFX_MAX_NODES,
    max_specks_per_node: VFX_MAX_SPECKS_PER_NODE,
    total_peak_specks: peakSpecks,
    max_total_peak_specks: VFX_MAX_TOTAL_PEAK_SPECKS,
    visual_duration_s: visualDurationS,
    duration_s: effectiveDurationS,
    total_duration_s: effectiveDurationS,
    max_duration_s: VFX_MAX_DURATION_S,
    uses_light: usesLight,
    uses_shockwave: usesShockwave,
    vram_bytes: 0,
    extra_dc: 0,
  };

  const compiled = {
    schema: VFX_SCHEMA,
    id: assetId,
    role,
    seed,
    palette_id: paletteId,
    palette_locked: paletteLocked,
    palette_source: paletteSource,
    palette_colors: resolvedPaletteColors.slice(),
    loop: loopFlag,
    loop_period_s: Math.round(loopPeriodS * 1e6) / 1e6,
    fade_out_s: Math.round(fadeOutS * 1e6) / 1e6,
    fade_mode: rootFadeMode,
    glow_k: Math.round(rootGlowK * 1e6) / 1e6,
    ease: rootEase,
    flip_x: rootFlipX,
    flip_y: rootFlipY,
    angle_deg: Math.round(rootAngleDeg * 1e6) / 1e6,
    game_feel: gfOut,
    act: compiledAct,
    nodes: compiledNodes,
    budget: { ...budget },
  };
  if (rootRpKey) {
    compiled.ramp_preset = rootRpKey;
  }
  if (Object.prototype.hasOwnProperty.call(merged, "extends")) {
    compiled.extends = merged.extends;
  }

  const report = {
    ok: true,
    errors,
    warnings,
    degraded,
    schema_notes: schemaNotes,
    budget: { ...budget },
    palette_locked: paletteLocked,
    palette_id: paletteId,
    palette_source: paletteSource,
    resolved_palette_colors: resolvedPaletteColors.slice(),
    schema: VFX_SCHEMA,
  };
  return { ok: true, compiled, report };
}

/**
 * Validate a `vsvfx/1` spec object (or built-in preset name).
 * @param {string|object} spec
 * @returns {{ ok: boolean, errors: string[], warnings: string[], degraded: boolean, schema_notes: string[], budget: object }}
 */
export function validateVfxTree(spec) {
  const { report } = compileVfxTree(spec);
  return {
    ok: Boolean(report.ok),
    errors: report.errors.slice(),
    warnings: report.warnings.slice(),
    degraded: Boolean(report.degraded),
    schema_notes: report.schema_notes.slice(),
    budget: { ...report.budget },
  };
}

/**
 * Deterministic `vsvfx/1` runtime player matching Godot `SpriteStackVfx2D.VfxInstance`.
 */
export class VfxTreePlayer2D {
  constructor(compiled, opts = {}) {
    if (!compiled || typeof compiled !== "object" || !Array.isArray(compiled.nodes)) {
      throw new TypeError("VfxTreePlayer2D requires a compiled vsvfx/1 object");
    }
    this._compiled = _vfxDeepClone(compiled);
    this._nodes = this._compiled.nodes;
    this._originX = _vfxIsFiniteNum(opts.originX) ? opts.originX : 0.0;
    this._originY = _vfxIsFiniteNum(opts.originY) ? opts.originY : 0.0;
    this._groundOriginX = _vfxIsFiniteNum(opts.groundOriginX) ? opts.groundOriginX : this._originX;
    this._groundOriginY = _vfxIsFiniteNum(opts.groundOriginY) ? opts.groundOriginY : this._originY;
    this._yawRad = _vfxIsFiniteNum(opts.yawRad) ? opts.yawRad : 0.0;
    this._elapsed = 0.0;
    const rawDur = this._compiled.budget?.total_duration_s
      ?? this._compiled.budget?.duration_s
      ?? _vfxComputeTotalDuration(this._nodes);
    this._duration = _vfxIsFiniteNum(rawDur) && rawDur >= 0.0 ? rawDur : 0.0;
    this._loop = Boolean(this._compiled.loop);
    const rawLp = this._compiled.loop_period_s;
    this._loopPeriod = _vfxIsFiniteNum(rawLp) && rawLp > 1e-6
      ? rawLp
      : (this._loop ? Math.max(VFX_MIN_LOOP_PERIOD_S, this._duration) : 0.0);
    const rawFo = this._compiled.fade_out_s;
    this._fadeOutS = _vfxClamp(_vfxIsFiniteNum(rawFo) ? rawFo : 0.25, 0.0, VFX_MAX_FADE_OUT_S);
    this._stopping = false;
    this._stopElapsed = 0.0;
    this._prevCycleIdx = 0;
    this._act = _vfxIsPlainObject(this._compiled.act) ? this._compiled.act : null;
    this._actHits = this._act && Array.isArray(this._act.hits) ? this._act.hits : [];
    this._firedActHits = new Set();
    this._finished = false;
    // Non-empty act.hits strictly supersedes root game_feel
    this._gameFeelFired = this._actHits.length > 0;
    this._firedNodes = new Set();
    this._particleSeeds = [];
    this._groundPrims = [];
    this._overPrims = [];

    this._precomputeParticleSpecs();
    this._rebuildPrimitives();
  }

  _precomputeParticleSpecs() {
    this._particleSeeds = [];
    const baseSeed = Number(this._compiled.seed ?? 0) >>> 0;
    for (let ni = 0; ni < this._nodes.length; ni++) {
      const node = this._nodes[ni];
      const kind = node.kind;
      const count = Math.max(0, Math.trunc(_vfxIsFiniteNum(node.count) ? node.count : 0));
      const hasSpread = _vfxIsFiniteNum(node.spread_deg);
      const spreadDeg = hasSpread ? node.spread_deg : 360.0;
      const spreadRad = (_vfxClamp(spreadDeg, 1.0, 360.0) * Math.PI) / 180.0;
      const useCone = hasSpread && spreadDeg < 359.0;
      const flipX = Boolean(node.flip_x);
      const flipY = Boolean(node.flip_y);
      const angleRad = (_vfxIsFiniteNum(node.angle_deg) ? node.angle_deg : 0.0) * (Math.PI / 180.0);
      const det = (flipX ? -1.0 : 1.0) * (flipY ? -1.0 : 1.0);
      let st = (baseSeed ^ Math.imul((ni + 1) | 0, 0x9E3779B1)) >>> 0;
      const specs = new Array(count);
      for (let pi = 0; pi < count; pi++) {
        const r0 = mulberry32Step(st); st = r0.state;
        const r1 = mulberry32Step(st); st = r1.state;
        const r2 = mulberry32Step(st); st = r2.state;
        const r3 = mulberry32Step(st); st = r3.state;
        let uP = 0.0;
        if (this._loop) {
          const r4 = mulberry32Step(st); st = r4.state;
          uP = r4.unit;
        }
        const baseAng = useCone
          ? (r0.unit - 0.5) * spreadRad
          : r0.unit * VFX_TAU;
        const ang = transformLocalAngle(baseAng, flipX, flipY, angleRad) + this._yawRad;
        specs[pi] = {
          ang,
          spdMul: kind === "smoke" ? 0.6 + 0.6 * r1.unit : 0.35 + 0.80 * r1.unit,
          colJit: r2.unit * 0.25,
          fadeRoll: r3.unit,
          uP,
          radMul: r2.unit,
          arcJit: (r2.unit - 0.5) * 5.0 * det,
        };
      }
      this._particleSeeds.push(specs);
    }
  }

  _sampleRamp(node, u) {
    const ramp = Array.isArray(node.ramp) && node.ramp.length > 0 ? node.ramp : ["#ffffff"];
    const idx = Math.max(0, Math.min(ramp.length - 1, Math.round(_vfxClamp(u, 0.0, 1.0) * (ramp.length - 1))));
    return ramp[idx];
  }

  _rebuildPrimitives() {
    this._groundPrims = [];
    this._overPrims = [];
    if (this._finished) return;

    let stopAlpha = 1.0;
    if (this._stopping) {
      if (this._fadeOutS <= 0.0) return;
      stopAlpha = _vfxClamp(1.0 - this._stopElapsed / this._fadeOutS, 0.0, 1.0);
      if (stopAlpha <= 0.001) return;
    }

    const evalT = this._loop ? vfxCycle(this._elapsed, this._loopPeriod) * this._loopPeriod : this._elapsed;
    const baseSeed = Number(this._compiled.seed ?? 0) >>> 0;

    for (let ni = 0; ni < this._nodes.length; ni++) {
      const node = this._nodes[ni];
      const kind = node.kind;
      if (kind === "light_pulse" || kind === "decal_scorch") continue;

      const env = node.envelope;
      const startS = env.start_s;
      const dissipateS = env.dissipate_s;
      const nodeSpan = Math.max(1e-6, dissipateS - startS);
      const isParticle = VFX_SPECK_KINDS.has(kind);

      let prog = 0.0;
      let alpha = 1.0;
      let sc = 1.0;
      if (this._loop && isParticle) {
        prog = 0.0;
        alpha = stopAlpha;
        sc = 1.0;
      } else if (this._loop && !isParticle) {
        const phase = vfxCycle(evalT, this._loopPeriod);
        const sWave = Math.sin(VFX_TAU * phase);
        const cWave = 0.5 - 0.5 * Math.cos(VFX_TAU * phase);
        if (kind === "ring" || kind === "shockwave") {
          alpha = (0.70 + 0.30 * cWave) * stopAlpha;
          sc = 1.0;
          prog = cWave;
        } else {
          alpha = (0.72 + 0.28 * sWave) * stopAlpha;
          sc = 0.90 + 0.15 * sWave;
          prog = cWave;
        }
        if (alpha <= 0.01) continue;
      } else {
        const ev = evalVfxEnvelope(env, evalT);
        if (!ev.active || ev.alpha <= 0.01) continue;
        prog = ev.progress;
        alpha = _vfxClamp(ev.alpha * stopAlpha, 0.0, 1.0);
        sc = ev.scale;
        if (alpha <= 0.01) continue;
      }

      const fadeMode = typeof node.fade_mode === "string" && VFX_FADE_MODE_SET.has(node.fade_mode)
        ? node.fade_mode
        : "alpha";
      const glowK = _vfxIsFiniteNum(node.glow_k) ? node.glow_k : 0.0;
      const easeMode = typeof node.ease === "string" && VFX_EASE_MODE_SET.has(node.ease)
        ? node.ease
        : "linear";
      const easeProg = evalVfxEase(easeMode, prog);
      const flipX = Boolean(node.flip_x);
      const flipY = Boolean(node.flip_y);
      const angleRad = (_vfxIsFiniteNum(node.angle_deg) ? node.angle_deg : 0.0) * (Math.PI / 180.0);
      const det = (flipX ? -1.0 : 1.0) * (flipY ? -1.0 : 1.0);

      const zLayer = node.z_layer === "ground" ? "ground" : "over";
      const target = zLayer === "ground" ? this._groundPrims : this._overPrims;
      const baseX = zLayer === "ground" ? this._groundOriginX : this._originX;
      const baseY = zLayer === "ground" ? this._groundOriginY : this._originY;
      const rawOffX = Array.isArray(node.offset_xy) ? node.offset_xy[0] : 0.0;
      const rawOffY = Array.isArray(node.offset_xy) ? node.offset_xy[1] : 0.0;
      const [offX, offY] = transformLocalXY(rawOffX, rawOffY, flipX, flipY, angleRad);
      const ncx = baseX + offX;
      const ncy = baseY + offY;
      const radius = _vfxIsFiniteNum(node.radius_px) ? node.radius_px : 12.0;
      const ps = Math.max(1, Math.trunc(_vfxIsFiniteNum(node.pixel_size) ? node.pixel_size : 1));
      const outlinePx = Math.max(0, Math.trunc(_vfxIsFiniteNum(node.outline_px) ? node.outline_px : 0));
      const outline = outlinePx > 0 ? VFX_DEFAULT_INK_OUTLINE_HEX : null;
      const col = this._sampleRamp(node, prog);
      const dtLocal = Math.max(0.0, evalT - startS);
      const pspecs = this._particleSeeds[ni] || [];

      if (kind === "flash") {
        let r;
        let outA = alpha;
        if (fadeMode === "shrink") {
          const rF = radius * sc * alpha;
          if (rF < 0.5) continue;
          r = Math.max(1, Math.floor(rF + 0.5));
          outA = 1.0;
        } else {
          r = Math.max(1, Math.round(radius * sc * Math.max(0.25, alpha)));
        }
        target.push({
          kind: "flash",
          z_layer: zLayer,
          x: Math.round(ncx),
          y: Math.round(ncy),
          size: ps,
          radius: r,
          angle: this._yawRad + angleRad,
          spread: 0.0,
          color: col,
          coreColor: this._sampleRamp(node, 0.0),
          outline,
          alpha: outA,
          fade_mode: fadeMode,
          glow_k: glowK,
          speck_index: 0,
        });
      } else if (kind === "ring" || kind === "shockwave") {
        const curR = this._loop
          ? Math.max(2, Math.round(radius * (0.75 + 0.25 * prog)))
          : Math.max(2, Math.round(radius * Math.max(0.05, 0.20 + 0.80 * easeProg)));
        let szR = ps;
        let outAR = alpha;
        if (fadeMode === "shrink") {
          if (szR * alpha < 0.5) continue;
          szR = Math.max(1, Math.floor(szR * alpha + 0.5));
          outAR = 1.0;
        }
        target.push({
          kind,
          z_layer: zLayer,
          x: Math.round(ncx),
          y: Math.round(ncy),
          size: szR,
          radius: curR,
          angle: this._yawRad + angleRad,
          spread: 0.0,
          color: col,
          outline,
          alpha: outAR,
          fade_mode: fadeMode,
          glow_k: glowK,
          speck_index: 0,
        });
      } else if (kind === "arc") {
        const spreadRad = (((_vfxIsFiniteNum(node.spread_deg) ? node.spread_deg : 360.0) * Math.PI) / 180.0) * det;
        const nArcs = pspecs.length;
        for (let pi = 0; pi < nArcs; pi++) {
          const pd = pspecs[pi];
          let pAlpha = alpha;
          let pProg = prog;
          let pEase = easeProg;
          if (this._loop) {
            const phaseOff = (pi + pd.uP) / Math.max(1, nArcs);
            const pPhase = vfxCycle(evalT / this._loopPeriod + phaseOff, 1.0);
            const evP = evalVfxEnvelope(env, startS + pPhase * nodeSpan);
            pAlpha = _vfxClamp(evP.alpha * stopAlpha, 0.0, 1.0);
            if (pAlpha <= 0.01) continue;
            pProg = pPhase;
            pEase = evalVfxEase(easeMode, pProg);
          }
          let szA = ps;
          let outAA = pAlpha;
          if (fadeMode === "shrink") {
            if (szA * pAlpha < 0.5) continue;
            szA = Math.max(1, Math.floor(szA * pAlpha + 0.5));
            outAA = 1.0;
          }
          const segLen = Math.max(2.0, radius * Math.max(0.05, 0.35 + 0.65 * pEase));
          const acol = this._sampleRamp(node, _vfxClamp(pProg * 0.4 + pd.colJit * 2.4, 0.0, 1.0));
          target.push({
            kind: "arc",
            z_layer: zLayer,
            x: Math.round(ncx + Math.cos(pd.ang) * segLen * 0.5),
            y: Math.round(ncy + Math.sin(pd.ang) * segLen * 0.5),
            originX: Math.round(ncx),
            originY: Math.round(ncy),
            size: szA,
            radius: Math.max(2, Math.round(segLen)),
            angle: pd.ang,
            spread: spreadRad,
            jitter: pd.arcJit,
            color: acol,
            outline,
            alpha: outAA,
            fade_mode: fadeMode,
            glow_k: glowK,
            speck_index: pi,
          });
        }
      } else {
        const speed = (_vfxIsFiniteNum(node.speed_px_s) ? node.speed_px_s : 55.0) * 0.35;
        const grav = (_vfxIsFiniteNum(node.gravity_px_s2) ? node.gravity_px_s2 : (kind === "debris" ? 40.0 : 0.0)) * 0.25;
        const rise = (_vfxIsFiniteNum(node.rise_px_s) ? node.rise_px_s : (kind === "smoke" ? 22.0 : 0.0)) * 0.45;
        const spreadRad = (((_vfxIsFiniteNum(node.spread_deg) ? node.spread_deg : 360.0) * Math.PI) / 180.0) * det;
        const nPts = pspecs.length;
        for (let pi = 0; pi < nPts; pi++) {
          const pd = pspecs[pi];
          let pAlpha = alpha;
          let pSc = sc;
          let pProg = prog;
          let pEase = easeProg;
          let dtP = dtLocal;
          if (this._loop) {
            const phaseOff = (pi + pd.uP) / Math.max(1, nPts);
            const pPhase = vfxCycle(evalT / this._loopPeriod + phaseOff, 1.0);
            const evP = evalVfxEnvelope(env, startS + pPhase * nodeSpan);
            pAlpha = _vfxClamp(evP.alpha * stopAlpha, 0.0, 1.0);
            if (pAlpha <= 0.01) continue;
            pSc = evP.scale;
            pProg = pPhase;
            pEase = evalVfxEase(easeMode, pProg);
            dtP = pPhase * nodeSpan;
          }
          if (fadeMode === "alpha" && pAlpha < 0.30 && pd.fadeRoll > pAlpha * 2.5) continue;
          const dtTravel = pEase * nodeSpan;
          const spd = speed * pd.spdMul;
          const pcol = this._sampleRamp(node, _vfxClamp(pProg * 0.8 + pd.colJit, 0.0, 1.0));
          let px = ncx;
          let py = ncy;
          let sz = ps;
          if (kind === "smoke") {
            const rad0 = pd.radMul * Math.min(radius * 0.45, 9.0);
            const noiseDx = this._loop
              ? vfxLoopNoise(pi, ni, pProg, (baseSeed + pi) >>> 0) * 1.5
              : 0.0;
            px = ncx + Math.cos(pd.ang) * (rad0 + Math.max(0.0, pEase) * 5.0) + noiseDx;
            py = ncy + Math.sin(pd.ang) * (rad0 * 0.5) - dtP * rise * pd.spdMul;
            sz = Math.max(1, Math.round(ps * (0.7 + 0.7 * pSc)));
          } else if (kind === "trail") {
            px = ncx + Math.cos(pd.ang) * Math.min(radius, 18.0) * pEase;
            py = ncy + Math.sin(pd.ang) * Math.min(radius, 18.0) * pEase;
          } else {
            px = ncx + Math.cos(pd.ang) * spd * dtTravel;
            py = ncy + Math.sin(pd.ang) * spd * dtTravel + 0.5 * grav * dtP * dtP;
          }
          let outAP = pAlpha;
          if (fadeMode === "shrink") {
            if (sz * pAlpha < 0.5) continue;
            sz = Math.max(1, Math.floor(sz * pAlpha + 0.5));
            outAP = 1.0;
          }
          target.push({
            kind,
            z_layer: zLayer,
            x: Math.round(px),
            y: Math.round(py),
            size: sz,
            radius: sz,
            angle: pd.ang,
            spread: spreadRad,
            color: pcol,
            outline,
            alpha: outAP,
            fade_mode: fadeMode,
            glow_k: glowK,
            speck_index: pi,
          });
        }
      }
    }
  }

  /**
   * Drain due trigger events (`game_feel`, `act_hit`, `shockwave`, `decal_scorch`, `light_pulse`).
   * Nodes with `start_s === 0` fire synchronously at `tNow === 0`.
   * Never short-circuits on `_finished` so terminal-step `act_hit` events drain cleanly.
   * @param {number} [tNow=-1]
   * @returns {object[]}
   */
  popDueEvents(tNow = -1) {
    const out = [];
    const tCheck = tNow < 0 || !_vfxIsFiniteNum(tNow) ? this._elapsed : Math.max(0.0, tNow);

    if (!this._gameFeelFired && tCheck >= 0.0) {
      this._gameFeelFired = true;
      const gf = this._compiled.game_feel || {};
      const flashS = _vfxIsFiniteNum(gf.hit_flash_s) ? gf.hit_flash_s : 0.0;
      const stopS = _vfxIsFiniteNum(gf.hitstop_s) ? gf.hitstop_s : 0.0;
      const kickPx = _vfxIsFiniteNum(gf.camera_kick_px) ? gf.camera_kick_px : 0.0;
      const kickS = _vfxIsFiniteNum(gf.camera_kick_s) ? gf.camera_kick_s : 0.0;
      if (flashS > 0.0 || stopS > 0.0 || kickPx > 0.0) {
        out.push({
          kind: "game_feel",
          hit_flash_s: flashS,
          hit_flash_color: gf.hit_flash_color || VFX_DEFAULT_HIT_FLASH_COLOR,
          hitstop_s: stopS,
          camera_kick_px: kickPx,
          camera_kick_s: kickS,
          t: tCheck,
        });
      }
    }

    if (!this._loop && !this._stopping && this._actHits.length > 0) {
      for (let hi = 0; hi < this._actHits.length; hi++) {
        if (this._firedActHits.has(hi)) continue;
        const h = this._actHits[hi];
        const ht = _vfxIsFiniteNum(h.t_s) ? h.t_s : 0.0;
        if (ht <= tCheck + 1e-6) {
          this._firedActHits.add(hi);
          out.push({
            kind: "act_hit",
            hit_index: hi,
            tag: String(h.tag || `hit_${hi}`),
            t: ht,
            hit_flash_s: _vfxIsFiniteNum(h.flash_s) ? h.flash_s : 0.0,
            hit_flash_color: h.flash_color || VFX_DEFAULT_HIT_FLASH_COLOR,
            hitstop_s: _vfxIsFiniteNum(h.freeze_s) ? h.freeze_s : 0.0,
            camera_kick_px: _vfxIsFiniteNum(h.kick_px) ? h.kick_px : 0.0,
            camera_kick_s: _vfxIsFiniteNum(h.kick_s) ? h.kick_s : 0.0,
          });
        }
      }
    }

    const tNodeCheck = this._loop ? vfxCycle(tCheck, this._loopPeriod) * this._loopPeriod : tCheck;
    for (let ni = 0; ni < this._nodes.length; ni++) {
      const node = this._nodes[ni];
      const nid = String(node.id || `node_${ni}`);
      if (this._firedNodes.has(nid)) continue;
      const kind = node.kind;
      if (kind !== "shockwave" && kind !== "decal_scorch" && kind !== "light_pulse") continue;
      const startS = node.envelope.start_s;
      if (startS <= tNodeCheck + 1e-6) {
        this._firedNodes.add(nid);
        const radiusPx = _vfxIsFiniteNum(node.radius_px) ? node.radius_px : 12.0;
        const col0 = this._sampleRamp(node, 0.0);
        if (kind === "shockwave") {
          out.push({
            kind: "shockwave",
            id: nid,
            z_layer: "ground",
            radius_px: radiusPx,
            power: Math.max(1.5, radiusPx * 0.12),
            speed: Math.max(45.0, radiusPx * 3.8),
            width: Math.max(6.0, radiusPx * 0.45),
            decay: 1.65,
            color: col0,
            t: tCheck,
          });
        } else if (kind === "decal_scorch") {
          out.push({
            kind: "decal_scorch",
            id: nid,
            z_layer: "ground",
            radius_px: radiusPx,
            radius_vox: _vfxClamp(radiusPx * 0.85, 2.0, 48.0),
            strength: 0.78,
            color: col0,
            t: tCheck,
          });
        } else if (kind === "light_pulse") {
          const durS = Math.max(0.05, node.envelope.dissipate_s - startS);
          out.push({
            kind: "light_pulse",
            id: nid,
            z_layer: node.z_layer === "ground" ? "ground" : "over",
            radius_px: radiusPx,
            radius_vox: Math.max(8.0, radiusPx * 1.4),
            color: col0,
            intensity: 1.65,
            duration_s: durS,
            t: tCheck,
          });
        }
      }
    }
    return out;
  }

  /**
   * Stop playback with an optional smooth fade-out duration in seconds.
   * Passing `0` finishes immediately; passing `< 0` uses the compiled `fade_out_s`.
   * @param {number} [fadeOutS=-1]
   */
  stop(fadeOutS = -1) {
    if (this._finished) return;
    const effFade = fadeOutS < 0 || !_vfxIsFiniteNum(fadeOutS)
      ? this._fadeOutS
      : _vfxClamp(fadeOutS, 0.0, VFX_MAX_FADE_OUT_S);
    this._fadeOutS = effFade;
    if (effFade <= 0.0) {
      this._finished = true;
      this._stopping = false;
      this._groundPrims = [];
      this._overPrims = [];
      return;
    }
    if (!this._stopping) {
      this._stopping = true;
      this._stopElapsed = 0.0;
    }
    this._rebuildPrimitives();
  }

  /**
   * Advance the VFX playback timer by `dt` seconds (NaN/Inf/`dt<=0` safe).
   * @param {number} dt
   */
  step(dt) {
    if (this._finished || !_vfxIsFiniteNum(dt) || dt <= 0.0) return;
    const safeDt = Math.min(dt, VFX_MAX_DURATION_S + 1.0);
    this._elapsed += safeDt;
    if (this._stopping) {
      this._stopElapsed += safeDt;
      if (this._stopElapsed >= this._fadeOutS - 1e-9) {
        this._finished = true;
        this._groundPrims = [];
        this._overPrims = [];
        return;
      }
    }
    if (this._loop) {
      const cycIdx = Math.floor(this._elapsed / Math.max(1e-6, this._loopPeriod));
      if (cycIdx > this._prevCycleIdx) {
        this._prevCycleIdx = cycIdx;
        for (let ni = 0; ni < this._nodes.length; ni++) {
          const nd = this._nodes[ni];
          if (nd.kind === "light_pulse") {
            this._firedNodes.delete(String(nd.id || `node_${ni}`));
          }
        }
      }
      this._rebuildPrimitives();
      return;
    }
    if (this._elapsed > this._duration + 1e-6) {
      this._elapsed = this._duration;
      this._finished = true;
      this._groundPrims = [];
      this._overPrims = [];
      return;
    }
    this._rebuildPrimitives();
  }

  /**
   * Return current draw primitives for `"ground"`, `"over"`, or `"all"`.
   * @param {"ground"|"over"|"all"} [zLayer="over"]
   * @returns {object[]}
   */
  getDrawPrimitives(zLayer = "over") {
    if (zLayer === "ground") return this._groundPrims.slice();
    if (zLayer === "all") return this._groundPrims.concat(this._overPrims);
    return this._overPrims.slice();
  }

  isFinished() {
    return this._finished;
  }

  isLooping() {
    return this._loop;
  }

  isStopping() {
    return this._stopping;
  }

  getActiveCount() {
    if (this._finished) return 0;
    return this._groundPrims.length + this._overPrims.length;
  }
}

/**
 * Draw active `VfxTreePlayer2D` primitives onto a Canvas2D context using
 * integer art-pixel snapped `fillRect` calls, optional pre-dither Bayer 4x4
 * exterior outline, and isolated behind-ink `"lighter"` additive glow halos.
 * When `glow_k == 0`, zero extra `save/restore` calls are emitted.
 * @param {CanvasRenderingContext2D|object} ctx
 * @param {VfxTreePlayer2D} player
 * @param {number} cx
 * @param {number} cy
 * @param {number} [pixelScale=2]
 * @param {"ground"|"over"|"all"} [zFilter="all"]
 * @returns {number} Number of `fillRect` stamps drawn
 */
export function drawVfxTree2D(ctx, player, cx, cy, pixelScale = 2, zFilter = "all") {
  if (
    !ctx ||
    !player ||
    typeof player.getDrawPrimitives !== "function" ||
    !_vfxIsFiniteNum(cx) ||
    !_vfxIsFiniteNum(cy) ||
    (typeof player.isFinished === "function" && player.isFinished())
  ) {
    return 0;
  }

  const ps = Math.max(1, Math.round(_vfxIsFiniteNum(pixelScale) ? pixelScale : 2));
  const scx = Math.round(cx);
  const scy = Math.round(cy);
  const mode = zFilter === "ground" || zFilter === "over" ? zFilter : "all";
  const layers = mode === "all" ? ["ground", "over"] : [mode];

  const baseAlpha = _vfxIsFiniteNum(ctx.globalAlpha) ? ctx.globalAlpha : 1.0;
  let drawCount = 0;
  let bayerBudget = 0;

  const snapRect = (ax, ay, aw, ah) => {
    const x = scx + Math.round(ax) * ps;
    const y = scy + Math.round(ay) * ps;
    const w = Math.max(1, Math.round(aw)) * ps;
    const h = Math.max(1, Math.round(ah)) * ps;
    ctx.fillRect(x, y, w, h);
    drawCount += 1;
  };

  const collectPrimArtRects = (p, capFlashForBayer = false) => {
    const rects = [];
    const kind = p.kind;
    const sz = Math.max(1, Math.round(_vfxIsFiniteNum(p.size) ? p.size : 1));
    const px = Math.round(p.x);
    const py = Math.round(p.y);

    if (kind === "flash") {
      let r = Math.max(1, Math.round(_vfxIsFiniteNum(p.radius) ? p.radius : 4));
      if (capFlashForBayer) r = Math.min(r, 24);
      for (let dy = -r; dy <= r; dy++) {
        const hw = Math.floor(Math.sqrt(Math.max(0, r * r - dy * dy)));
        rects.push([px - hw, py + dy, hw * 2 + 1, 1, p.color]);
      }
      const arm = r + Math.max(2, Math.floor(r * 0.5));
      const half = Math.floor(sz * 0.5);
      rects.push([px - arm, py - half, arm * 2 + 1, sz, p.color]);
      rects.push([px - half, py - arm, sz, arm * 2 + 1, p.color]);
      if (p.coreColor && p.coreColor !== p.color) {
        const cr = Math.max(1, Math.floor(r * 0.5));
        for (let dy = -cr; dy <= cr; dy++) {
          const hw = Math.floor(Math.sqrt(Math.max(0, cr * cr - dy * dy)));
          rects.push([px - hw, py + dy, hw * 2 + 1, 1, p.coreColor]);
        }
      }
    } else if (kind === "ring" || kind === "shockwave") {
      const rx = Math.max(2, Math.round(_vfxIsFiniteNum(p.radius) ? p.radius : 8));
      const ry = Math.max(1, Math.round(rx * 0.55));
      const steps = Math.max(12, Math.ceil(VFX_TAU * rx));
      const seen = new Set();
      for (let i = 0; i < steps; i++) {
        const a = (i * VFX_TAU) / steps;
        const ix = px + Math.round(Math.cos(a) * rx);
        const iy = py + Math.round(Math.sin(a) * ry);
        const key = `${ix},${iy}`;
        if (seen.has(key)) continue;
        seen.add(key);
        rects.push([ix, iy, sz, sz, p.color]);
      }
    } else if (kind === "arc") {
      const ox = _vfxIsFiniteNum(p.originX) ? Math.round(p.originX) : px;
      const oy = _vfxIsFiniteNum(p.originY) ? Math.round(p.originY) : py;
      const segLen = Math.max(2, Math.round(_vfxIsFiniteNum(p.radius) ? p.radius : 8));
      const ang = _vfxIsFiniteNum(p.angle) ? p.angle : 0.0;
      const jit = _vfxIsFiniteNum(p.jitter) ? p.jitter : 0.0;
      const ca = Math.cos(ang);
      const sa = Math.sin(ang);
      for (let si = 0; si < 4; si++) {
        const f0 = si / 4;
        const j = (si & 1 ? jit : -jit * 0.6);
        const ix = ox + Math.round(ca * segLen * f0 - sa * j);
        const iy = oy + Math.round(sa * segLen * f0 + ca * j);
        rects.push([ix, iy, sz, sz, p.color]);
      }
    } else {
      const half = Math.floor(sz * 0.5);
      rects.push([px - half, py - half, sz, sz, p.color]);
    }
    return rects;
  };

  const drawGlowPrim = (p) => {
    const glowK = _vfxClamp(_vfxIsFiniteNum(p.glow_k) ? p.glow_k : 0.0, 0.0, VFX_MAX_GLOW_K);
    if (glowK <= 0.001) return;
    const alpha = _vfxClamp(_vfxIsFiniteNum(p.alpha) ? p.alpha : 1.0, 0.0, 1.0);
    const gAlpha = _vfxClamp(glowK * alpha, 0.0, 1.0);
    if (gAlpha <= 0.01) return;
    const kind = p.kind;
    const sz = Math.max(1, Math.round(_vfxIsFiniteNum(p.size) ? p.size : 1));
    const fadeMode = typeof p.fade_mode === "string" ? p.fade_mode : "alpha";
    if (fadeMode === "bayer4") {
      if (alpha <= 0.5 / 16.0) return;
      if (
        sz === 1
        && kind !== "flash"
        && kind !== "ring"
        && kind !== "shockwave"
        && kind !== "arc"
        && alpha < 15.5 / 16.0
      ) {
        const spi = Math.trunc(_vfxIsFiniteNum(p.speck_index) ? p.speck_index : 0);
        if (!bayer4Keep(spi & 3, (spi >> 2) & 3, alpha)) return;
      }
    }
    const rects = collectPrimArtRects(p, fadeMode === "bayer4");
    if (!rects.length) return;
    ctx.globalAlpha = baseAlpha * gAlpha;
    ctx.fillStyle = p.color;
    const pad = kind === "flash" ? 3 : 2;
    for (let ri = 0; ri < rects.length; ri++) {
      const [ax, ay, aw, ah] = rects[ri];
      snapRect(ax - pad, ay - pad, aw + pad * 2, ah + pad * 2);
    }
  };

  const drawBayerRectCells = (x0, y0, w, h, alpha) => {
    if (w <= 0 || h <= 0) return;
    const rem = VFX_MAX_BAYER_RECTS_PER_UNIT - bayerBudget;
    if (rem <= 0) {
      if (bayer4Keep(x0, y0, alpha)) {
        snapRect(x0, y0, w, h);
        bayerBudget += 1;
      }
      return;
    }
    let step = 1;
    if (w * h > rem) {
      step = 2;
      if (Math.ceil(w / 2) * Math.ceil(h / 2) > rem) step = 4;
    }
    const yEnd = y0 + h;
    const xEnd = x0 + w;
    for (let y = y0; y < yEnd; y += step) {
      const ch = Math.min(step, yEnd - y);
      for (let x = x0; x < xEnd; x += step) {
        const cw = Math.min(step, xEnd - x);
        if (bayer4Keep(x, y, alpha)) {
          snapRect(x, y, cw, ch);
          bayerBudget += 1;
        }
      }
    }
  };

  const drawBayerPrim = (p) => {
    const alpha = _vfxClamp(p.alpha, 0.0, 1.0);
    if (alpha <= 0.5 / 16.0) return;
    const kind = p.kind;
    const sz = Math.max(1, Math.round(_vfxIsFiniteNum(p.size) ? p.size : 1));
    const isSpeck1 = sz === 1
      && kind !== "flash"
      && kind !== "ring"
      && kind !== "shockwave"
      && kind !== "arc";

    if (alpha >= 15.5 / 16.0) {
      const rects = collectPrimArtRects(p, false);
      if (!rects.length) return;
      ctx.globalAlpha = baseAlpha;
      if (p.outline) {
        ctx.fillStyle = p.outline;
        for (let ri = 0; ri < rects.length; ri++) {
          const [ax, ay, aw, ah] = rects[ri];
          snapRect(ax - 1, ay, aw + 2, ah);
          snapRect(ax, ay - 1, aw, ah + 2);
        }
      }
      for (let ri = 0; ri < rects.length; ri++) {
        const [ax, ay, aw, ah, col] = rects[ri];
        ctx.fillStyle = col;
        snapRect(ax, ay, aw, ah);
      }
      return;
    }

    if (isSpeck1) {
      const spi = Math.trunc(_vfxIsFiniteNum(p.speck_index) ? p.speck_index : 0);
      if (!bayer4Keep(spi & 3, (spi >> 2) & 3, alpha)) return;
      const px = Math.round(p.x);
      const py = Math.round(p.y);
      ctx.globalAlpha = baseAlpha;
      if (p.outline) {
        ctx.fillStyle = p.outline;
        snapRect(px - 1, py, 1, 1);
        snapRect(px + 1, py, 1, 1);
        snapRect(px, py - 1, 1, 1);
        snapRect(px, py + 1, 1, 1);
      }
      ctx.fillStyle = p.color;
      snapRect(px, py, 1, 1);
      return;
    }

    const rects = collectPrimArtRects(p, true);
    if (!rects.length) return;
    ctx.globalAlpha = baseAlpha;

    // Fast path for single-rect particle: strictly exterior 4-edge outline + Bayer cells
    if (rects.length === 1) {
      const [ax, ay, aw, ah, col] = rects[0];
      if (p.outline) {
        ctx.fillStyle = p.outline;
        drawBayerRectCells(ax - 1, ay - 1, aw + 2, 1, alpha);
        drawBayerRectCells(ax - 1, ay + ah, aw + 2, 1, alpha);
        drawBayerRectCells(ax - 1, ay, 1, ah, alpha);
        drawBayerRectCells(ax + aw, ay, 1, ah, alpha);
      }
      ctx.fillStyle = col;
      drawBayerRectCells(ax, ay, aw, ah, alpha);
      return;
    }

    // Multi-rect primitive (flash/ring/shockwave/arc): build pre-dither solid mask
    // so interior overlaps never plug checkerboard holes with #0b0f14 ink.
    const solidCoords = new Set();
    const fillMap = new Map();
    for (let ri = 0; ri < rects.length; ri++) {
      const [ax, ay, aw, ah, col] = rects[ri];
      for (let yy = ay; yy < ay + ah; yy++) {
        for (let xx = ax; xx < ax + aw; xx++) {
          const key = `${xx},${yy}`;
          solidCoords.add(key);
          fillMap.set(key, [xx, yy, col]);
        }
      }
    }
    if (p.outline) {
      const outSeen = new Set();
      ctx.fillStyle = p.outline;
      const dirs = [[-1, 0], [1, 0], [0, -1], [0, 1]];
      for (const [xx, yy] of fillMap.values()) {
        for (let di = 0; di < 4; di++) {
          const nx = xx + dirs[di][0];
          const ny = yy + dirs[di][1];
          const nkey = `${nx},${ny}`;
          if (solidCoords.has(nkey) || outSeen.has(nkey)) continue;
          outSeen.add(nkey);
          if (bayer4Keep(nx, ny, alpha)) {
            if (bayerBudget < VFX_MAX_BAYER_RECTS_PER_UNIT) {
              snapRect(nx, ny, 1, 1);
              bayerBudget += 1;
            }
          }
        }
      }
    }
    for (const [xx, yy, col] of fillMap.values()) {
      if (bayer4Keep(xx, yy, alpha)) {
        if (bayerBudget < VFX_MAX_BAYER_RECTS_PER_UNIT) {
          ctx.fillStyle = col;
          snapRect(xx, yy, 1, 1);
          bayerBudget += 1;
        }
      }
    }
  };

  ctx.save?.();
  try {
    for (let li = 0; li < layers.length; li++) {
      const prims = player.getDrawPrimitives(layers[li]);
      let hasGlow = false;
      for (let pi = 0; pi < prims.length; pi++) {
        const p = prims[pi];
        if (!p || p.alpha <= 0.01) continue;
        const gk = _vfxIsFiniteNum(p.glow_k) ? p.glow_k : 0.0;
        if (gk > 0.001) {
          hasGlow = true;
          break;
        }
      }

      // Isolated behind-ink additive glow pass ONLY when at least one prim has glow_k > 0
      if (hasGlow) {
        ctx.save?.();
        try {
          ctx.globalCompositeOperation = "lighter";
          for (let pi = 0; pi < prims.length; pi++) {
            const p = prims[pi];
            if (!p || p.alpha <= 0.01) continue;
            drawGlowPrim(p);
          }
        } finally {
          ctx.restore?.();
        }
      }

      for (let pi = 0; pi < prims.length; pi++) {
        const p = prims[pi];
        if (!p || p.alpha <= 0.01) continue;
        if (p.fade_mode === "bayer4") {
          drawBayerPrim(p);
          continue;
        }
        const rects = collectPrimArtRects(p, false);
        if (!rects.length) continue;

        ctx.globalAlpha = baseAlpha * _vfxClamp(p.alpha, 0.0, 1.0);
        if (p.outline) {
          ctx.fillStyle = p.outline;
          for (let ri = 0; ri < rects.length; ri++) {
            const [ax, ay, aw, ah] = rects[ri];
            snapRect(ax - 1, ay, aw + 2, ah);
            snapRect(ax, ay - 1, aw, ah + 2);
          }
        }
        for (let ri = 0; ri < rects.length; ri++) {
          const [ax, ay, aw, ah, col] = rects[ri];
          ctx.fillStyle = col;
          snapRect(ax, ay, aw, ah);
        }
      }
    }
  } finally {
    ctx.restore?.();
  }
  return drawCount;
}
