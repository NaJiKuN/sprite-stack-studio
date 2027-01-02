/**
 * VoxelStack Studio v1.6.0 — Track B Interactive WebGL2 Editor Module
 * Zero-dependency ES module (Node-importable for pure CPU unit tests).
 *
 * Implements exact parity with VoxelTerrainCanvas2D.gd + voxel_terrain_canvas2d.gdshader:
 *   - 7 WebGL2 textures matching U3+P1 (heights_wet RG32F, splat RGBA8, scorch R8,
 *     fow R8 pre-split 4-tap, tread R8 2-bit packed, pyr_l1 R32F, pyr_l2 R32F)
 *   - P1 2-level conservative max-height pyramid (FixAABB + analytical 2D grid DDA)
 *   - RFC-1950 ("deflate") concurrent-drain zlib + chunked Base64 + little-endian DataView
 *   - Sculpt brushes (Raise/Lower/Smooth/Flatten/Road/Crater + BFS flood + wet=0 clearing)
 *   - 20-step Undo/Redo with full pyramid rebuild + u_z_min/max update
 *   - Dynamic canvasToWorldPos (clamp(ceil(z_span / eff_step_z), 8, 511))
 */

import { compileVfxTree } from "../../runtime/sprite_stack_runtime.js?v=286";

export const Q10_SCALE = 1024;
export const NO_WATER_Z = -900.0;
export const PYR_B1 = 8;
export const PYR_B2 = 4; // 4 L1 blocks = 32 cells
export const PYR_MARGIN = 0.05;
export const MAX_MARCH_STEPS = 512;
export const MAX_POINT_LIGHTS = 16;
export const MAX_TACTICAL_RINGS = 16;
export const MAX_CRATERS = 64;
export const MAX_UNITS = 128;
export const MAX_WORLD_COORD = 8192.0;
export const MAX_Z_COORD = 512.0;
export const MAX_CRATER_RADIUS_VOX = 512.0;
export const MAX_CRATER_DEPTH_VOX = 256.0;
export const MAX_CRATER_RIM_VOX = 64.0;
export const MAX_RING_WIDTH_VOX = 32.0;
export const MAX_POINT_LIGHT_RADIUS_VOX = 512.0;
export const MAX_POINT_LIGHT_INTENSITY = 4.0;
export const MAX_SEARCHLIGHTS = 4;
export const SEARCHLIGHT_MODES = Object.freeze(["STATIC", "SWEEP", "CIRCLE", "FOLLOW"]);
export const MAX_SEARCHLIGHT_RANGE_VOX = 512.0;
export const MAX_SEARCHLIGHT_INTENSITY = 4.0;
export const MAX_SEARCHLIGHT_ORBIT_VOX = 512.0;
export const MAX_TACTICAL_WAVES = 4;
export const TACTICAL_WAVE_SONIC = 1;
export const TACTICAL_WAVE_LASER = 2;
export const DEFAULT_VPL_LIGHT_STEPS = 0;
export const MAX_VPL_LIGHT_STEPS = 32;
export const VPL_LIGHT_STEP_OPTIONS = Object.freeze([0, 4, 8, 16]);
export const MAX_UNDO_STEPS = 20;
export const BASE64_CHUNK_BYTES = 16384;

export const MAX_WAKE_SOURCES = 8;
export const MAX_WAKE_TRAIL_LEN = 128;
export const DEFAULT_WATER_ENHANCED = false;
export const DEFAULT_WATER_LAYERS_MASK = 63;
export const DEFAULT_WATER_QUANTIZE_LEVELS = 8.0;
export const DEFAULT_CAUSTICS_STRENGTH = 0.32;
export const DEFAULT_RIPPLE_STRENGTH = 0.55;
export const DEFAULT_SHORE_FOAM_RINGS = 3.0;
export const DEFAULT_BED_REFRACTION_STRENGTH = 0.45;
export const DEFAULT_WATER_WAVE_AMP = 0.45;
export const DEFAULT_WAKE_TRAIL_BUDGET = 64;
export const WAKE_LIFETIME_SEC = 9.0;
export const WAKE_FADE_SEC = 0.25;
export const WAKE_MIN_SPACING_VOX = 0.20;
export const WAKE_MAX_SPACING_VOX = 1.0;

export const DEFAULT_WATER_STATE = Object.freeze({
  enhanced: DEFAULT_WATER_ENHANCED,
  layers_mask: DEFAULT_WATER_LAYERS_MASK,
  quantize_levels: DEFAULT_WATER_QUANTIZE_LEVELS,
  caustics_strength: DEFAULT_CAUSTICS_STRENGTH,
  ripple_strength: DEFAULT_RIPPLE_STRENGTH,
  shore_foam_rings: DEFAULT_SHORE_FOAM_RINGS,
  bed_refraction_strength: DEFAULT_BED_REFRACTION_STRENGTH,
  wave_amp: DEFAULT_WATER_WAVE_AMP,
  trail_budget: DEFAULT_WAKE_TRAIL_BUDGET
});

const WATER_STATE_KEYS = new Set(Object.keys(DEFAULT_WATER_STATE));
const DEMO_WAKE_SOURCE_ID = "__demo_craft__";
const WAKE_TEX_RGBA16F_BYTES = MAX_WAKE_TRAIL_LEN * MAX_WAKE_SOURCES * 8; // 8192 B

// v1.6.5 F3: Zero-VRAM unified air force field & interactive pixel grass defaults
export const AIR_MAX_ROTORS = 4;
export const AIR_MAX_BLASTS = 8;
export const AIR_BLAST_MAX_AGE_SEC = 8.0;
export const AIR_BLAST_MIN_ENV = 0.01;
export const DEFAULT_GRASS_ENHANCED = false;
export const DEFAULT_GRASS_DENSITY = 0.65;
export const DEFAULT_GRASS_BLADE_HEIGHT_PX = 3.0;
export const DEFAULT_GRASS_BEND_GAIN = 1.0;
export const DEFAULT_WIND_VEC_XY = Object.freeze([0.0, 0.0]);
export const DEFAULT_WIND_GUST_STRENGTH = 0.35;
export const DEFAULT_WIND_GUST_FREQ = 0.65;

export const DEFAULT_FOLIAGE_STATE = Object.freeze({
  grass_enhanced: DEFAULT_GRASS_ENHANCED,
  grass_density: DEFAULT_GRASS_DENSITY,
  grass_blade_height_px: DEFAULT_GRASS_BLADE_HEIGHT_PX,
  grass_bend_gain: DEFAULT_GRASS_BEND_GAIN,
  wind_vec_xy: DEFAULT_WIND_VEC_XY,
  wind_gust_strength: DEFAULT_WIND_GUST_STRENGTH,
  wind_gust_freq: DEFAULT_WIND_GUST_FREQ
});

const FOLIAGE_STATE_KEYS = new Set(Object.keys(DEFAULT_FOLIAGE_STATE));
const DEMO_ROTOR_SOURCE_ID = "__demo_rotor";

export const BIOME_ALIASES = Object.freeze({
  arid: "desert",
  urban: "urban_ruins"
});

export const BIOME_PRESETS = Object.freeze({
  temperate: Object.freeze({
    c0: [0.32, 0.46, 0.24],
    c1: [0.46, 0.42, 0.28],
    c2: [0.30, 0.31, 0.33],
    c3: [0.42, 0.41, 0.39],
    water_shallow: [0.20, 0.52, 0.62],
    water_deep: [0.07, 0.22, 0.34],
    foam: [0.84, 0.91, 0.94],
    strata_dark: [0.22, 0.21, 0.20],
    water_level_z: 0.0
  }),
  desert: Object.freeze({
    c0: [0.64, 0.54, 0.38],
    c1: [0.54, 0.43, 0.28],
    c2: [0.34, 0.31, 0.28],
    c3: [0.48, 0.38, 0.29],
    water_shallow: [0.24, 0.54, 0.56],
    water_deep: [0.08, 0.24, 0.30],
    foam: [0.90, 0.89, 0.82],
    strata_dark: [0.30, 0.22, 0.16],
    water_level_z: 0.0
  }),
  arctic: Object.freeze({
    c0: [0.66, 0.72, 0.78],
    c1: [0.46, 0.54, 0.62],
    c2: [0.26, 0.29, 0.34],
    c3: [0.34, 0.38, 0.44],
    water_shallow: [0.26, 0.52, 0.68],
    water_deep: [0.08, 0.20, 0.36],
    foam: [0.92, 0.96, 1.00],
    strata_dark: [0.20, 0.24, 0.30],
    water_level_z: 0.0
  }),
  archipelago: Object.freeze({
    c0: [0.58, 0.53, 0.38],
    c1: [0.28, 0.46, 0.26],
    c2: [0.32, 0.32, 0.34],
    c3: [0.42, 0.40, 0.38],
    water_shallow: [0.18, 0.60, 0.68],
    water_deep: [0.05, 0.24, 0.40],
    foam: [0.90, 0.96, 0.98],
    strata_dark: [0.24, 0.22, 0.20],
    water_level_z: 0.0
  }),
  urban_ruins: Object.freeze({
    c0: [0.36, 0.37, 0.38],
    c1: [0.28, 0.34, 0.25],
    c2: [0.22, 0.23, 0.26],
    c3: [0.46, 0.44, 0.41],
    water_shallow: [0.22, 0.36, 0.40],
    water_deep: [0.08, 0.14, 0.20],
    foam: [0.76, 0.80, 0.82],
    strata_dark: [0.16, 0.16, 0.18],
    water_level_z: 0.0
  })
});

function isFiniteNum(v) {
  return typeof v === "number" && Number.isFinite(v);
}

function clamp(v, lo, hi) {
  return v < lo ? lo : v > hi ? hi : v;
}

function clampInt(v, lo, hi) {
  const n = Math.trunc(v);
  return n < lo ? lo : n > hi ? hi : n;
}

export function normalizeTrackBBiome(raw, fallback = "temperate") {
  const key = String(raw ?? "").trim().toLowerCase();
  const mapped = BIOME_ALIASES[key] || key;
  return Object.prototype.hasOwnProperty.call(BIOME_PRESETS, mapped) ? mapped : fallback;
}

export function floatToQ10(x) {
  if (!isFiniteNum(x)) throw new TypeError(`floatToQ10 requires finite number, got ${x}`);
  if (x === 0) return 0;
  const scaled = x * Q10_SCALE;
  if (!Number.isFinite(scaled)) throw new RangeError(`floatToQ10 overflow for ${x}`);
  return Math.sign(x) * Math.floor(Math.abs(scaled) + 0.5);
}

export function rfc1950MaxZlibBytes(expectedRawBytes) {
  return expectedRawBytes + (expectedRawBytes >> 12) + (expectedRawBytes >> 14) + 32;
}

export function rfc1950MaxB64Len(expectedRawBytes) {
  const mz = rfc1950MaxZlibBytes(expectedRawBytes);
  return Math.floor((mz + 2) / 3) * 4 + 16;
}

function toUint8View(data) {
  if (data instanceof Uint8Array) return data;
  if (ArrayBuffer.isView(data)) return new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
  if (data instanceof ArrayBuffer) return new Uint8Array(data);
  throw new TypeError("Expected Uint8Array, ArrayBufferView, or ArrayBuffer");
}

function concatUint8Chunks(chunks, total) {
  const out = new Uint8Array(total);
  let pos = 0;
  for (let i = 0; i < chunks.length; i++) {
    out.set(chunks[i], pos);
    pos += chunks[i].byteLength;
  }
  return out;
}

/**
 * Chunked Base64 encoding (16384 B chunks — avoids spread argument stack overflow).
 */
export function bytesToBase64Chunked(bytes, chunkSize = BASE64_CHUNK_BYTES) {
  const u8 = toUint8View(bytes);
  if (u8.byteLength === 0) return "";
  const step = Math.max(3, Math.floor(chunkSize / 3) * 3 || BASE64_CHUNK_BYTES);
  if (typeof btoa === "function") {
    let out = "";
    for (let i = 0; i < u8.byteLength; i += step) {
      const end = Math.min(u8.byteLength, i + step);
      let bin = "";
      for (let j = i; j < end; j++) {
        bin += String.fromCharCode(u8[j]);
      }
      out += btoa(bin);
    }
    return out;
  }
  return Buffer.from(u8.buffer, u8.byteOffset, u8.byteLength).toString("base64");
}

export function base64ToBytes(b64) {
  if (typeof b64 !== "string" || !b64.length) {
    throw new Error("Base64 payload must be a non-empty string.");
  }
  const clean = b64.replace(/\s+/g, "");
  if (!/^[A-Za-z0-9+/]*={0,2}$/.test(clean) || (clean.length % 4) !== 0) {
    throw new Error("Invalid Base64 characters or padding.");
  }
  if (typeof atob === "function") {
    const bin = atob(clean);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  const buf = Buffer.from(clean, "base64");
  return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
}

/**
 * RFC-1950 ("deflate", header 78 9c) compression with concurrent write/read drain.
 * Prevents Web Streams backpressure deadlock on payloads > 64 KB.
 */
export async function zlibCompressRfc1950(data) {
  const bytes = toUint8View(data);
  if (typeof CompressionStream !== "undefined") {
    const cs = new CompressionStream("deflate");
    const writer = cs.writable.getWriter();
    const writeP = writer.write(bytes).then(() => writer.close()).catch((e) => e);
    const chunks = [];
    const reader = cs.readable.getReader();
    let total = 0;
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        chunks.push(value);
        total += value.byteLength;
      }
    } finally {
      reader.releaseLock();
    }
    const writeErr = await writeP;
    if (writeErr instanceof Error) throw writeErr;
    return concatUint8Chunks(chunks, total);
  }
  const zlibMod = await import("node:zlib");
  const buf = zlibMod.deflateSync(Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength), { level: 6 });
  return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
}

/**
 * RFC-1950 ("deflate") decompression with concurrent write/read drain and optional byte cap.
 */
export async function zlibDecompressRfc1950(data, expectedBytes = -1) {
  const bytes = toUint8View(data);
  if (bytes.byteLength < 6) {
    throw new Error("RFC-1950 zlib payload too short.");
  }
  const cmf = bytes[0];
  const flg = bytes[1];
  if ((cmf & 0x0f) !== 8 || (((cmf << 8) | flg) % 31) !== 0) {
    throw new Error("Invalid RFC-1950 zlib header (expected deflate stream).");
  }
  if (typeof DecompressionStream !== "undefined") {
    const ds = new DecompressionStream("deflate");
    const writer = ds.writable.getWriter();
    const writeP = writer.write(bytes).then(() => writer.close()).catch((e) => e);
    const chunks = [];
    const reader = ds.readable.getReader();
    let total = 0;
    let aborted = false;
    try {
      while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (expectedBytes >= 0 && total > expectedBytes) {
          aborted = true;
          await reader.cancel("Decompressed size exceeds expected byte count").catch(() => {});
          break;
        }
        chunks.push(value);
      }
    } finally {
      reader.releaseLock();
    }
    const writeErr = await writeP;
    if (aborted) {
      throw new Error(`Decompressed byte size exceeds expected ${expectedBytes}.`);
    }
    if (writeErr instanceof Error) throw writeErr;
    const out = concatUint8Chunks(chunks, total);
    if (expectedBytes >= 0 && out.byteLength !== expectedBytes) {
      throw new Error(`Decompressed byte count mismatch (got ${out.byteLength}, expected ${expectedBytes}).`);
    }
    return out;
  }
  const zlibMod = await import("node:zlib");
  const opts = expectedBytes >= 0 ? { maxOutputLength: expectedBytes + 1 } : undefined;
  const buf = zlibMod.inflateSync(Buffer.from(bytes.buffer, bytes.byteOffset, bytes.byteLength), opts);
  if (expectedBytes >= 0 && buf.byteLength !== expectedBytes) {
    throw new Error(`Decompressed byte count mismatch (got ${buf.byteLength}, expected ${expectedBytes}).`);
  }
  return new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
}

/**
 * Encode Float32Array heights (length gw*gd) into RFC-1950 little-endian int32 Q10 Base64.
 */
export async function encodeHeightsQ10B64(heights, gw, gd) {
  const n = gw * gd;
  if (!heights || heights.length !== n) {
    throw new Error(`heights length mismatch (got ${heights?.length}, expected ${n}).`);
  }
  const rawBytes = n * 4;
  const buf = new ArrayBuffer(rawBytes);
  const dv = new DataView(buf);
  for (let i = 0; i < n; i++) {
    dv.setInt32(i * 4, floatToQ10(heights[i]), true);
  }
  const comp = await zlibCompressRfc1950(new Uint8Array(buf));
  return {
    b64: bytesToBase64Chunked(comp, BASE64_CHUNK_BYTES),
    bytes: rawBytes
  };
}

/**
 * Decode RFC-1950 little-endian int32 Q10 Base64 into Float32Array heights (length gw*gd).
 */
export async function decodeHeightsQ10B64(b64, gw, gd) {
  const expectedBytes = gw * gd * 4;
  if (typeof b64 !== "string" || !b64.length || b64.length > rfc1950MaxB64Len(expectedBytes)) {
    throw new Error("heights Base64 length exceeds RFC-1950 cap or is empty.");
  }
  const comp = base64ToBytes(b64);
  if (comp.byteLength === 0 || comp.byteLength > rfc1950MaxZlibBytes(expectedBytes)) {
    throw new Error("Compressed heights size exceeds RFC-1950 cap.");
  }
  const raw = await zlibDecompressRfc1950(comp, expectedBytes);
  const dv = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const n = gw * gd;
  const invQ10 = 1.0 / Q10_SCALE;
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    out[i] = dv.getInt32(i * 4, true) * invQ10;
  }
  return out;
}

export async function encodeSplatRgba8B64(splatBytes, splatSize) {
  const expectedBytes = splatSize * splatSize * 4;
  const u8 = toUint8View(splatBytes);
  if (u8.byteLength !== expectedBytes) {
    throw new Error(`splat byte length mismatch (got ${u8.byteLength}, expected ${expectedBytes}).`);
  }
  const comp = await zlibCompressRfc1950(u8);
  return {
    b64: bytesToBase64Chunked(comp, BASE64_CHUNK_BYTES),
    bytes: expectedBytes
  };
}

export async function decodeSplatRgba8B64(b64, splatSize) {
  const expectedBytes = splatSize * splatSize * 4;
  if (typeof b64 !== "string" || !b64.length || b64.length > rfc1950MaxB64Len(expectedBytes)) {
    throw new Error("splat Base64 length exceeds RFC-1950 cap or is empty.");
  }
  const comp = base64ToBytes(b64);
  if (comp.byteLength === 0 || comp.byteLength > rfc1950MaxZlibBytes(expectedBytes)) {
    throw new Error("Compressed splat size exceeds RFC-1950 cap.");
  }
  return zlibDecompressRfc1950(comp, expectedBytes);
}

/**
 * Axis-independent 2-bit packed tread texture dimensions matching U3 (`VoxelTerrainCanvas2D.gd`).
 */
export function computeTreadDims(gw, gd) {
  const treadW = clampInt(((gw - 1) * 2 + 3) & ~3, 16, 256);
  const treadH = clampInt((gd - 1) * 2, 16, 256);
  const treadPackedW = treadW >> 2;
  return { treadW, treadH, treadPackedW };
}

/**
 * Build or partially rebuild the 2-level conservative max-height pyramid (L1=8x8, L2=32x32).
 * Merges `waterLevelZ` for wet cells and adds `PYR_MARGIN = 0.05` matching P1 verbatim.
 */
export function computePyramidL1L2(heights, wetMask, gw, gd, waterLevelZ = 0.0, existing = null, dirtyBounds = null) {
  const l1W = Math.max(1, Math.ceil((gw - 1) / PYR_B1));
  const l1H = Math.max(1, Math.ceil((gd - 1) / PYR_B1));
  const l2W = Math.max(1, Math.ceil(l1W / PYR_B2));
  const l2H = Math.max(1, Math.ceil(l1H / PYR_B2));
  const hasWater = waterLevelZ > NO_WATER_Z;
  const gwMax = gw - 1;
  const ghMax = gd - 1;

  const canPartial = Boolean(
    existing &&
      dirtyBounds &&
      existing.l1 instanceof Float32Array &&
      existing.l2 instanceof Float32Array &&
      existing.l1W === l1W &&
      existing.l1H === l1H &&
      existing.l2W === l2W &&
      existing.l2H === l2H
  );

  const l1 = canPartial ? existing.l1 : new Float32Array(l1W * l1H);
  const l2 = canPartial ? existing.l2 : new Float32Array(l2W * l2H);

  let bx0 = 0;
  let bx1 = l1W - 1;
  let by0 = 0;
  let by1 = l1H - 1;
  if (canPartial) {
    const cpx0 = clampInt(dirtyBounds.px0, 0, gwMax);
    const cpy0 = clampInt(dirtyBounds.py0, 0, ghMax);
    const cpx1 = clampInt(dirtyBounds.px1, cpx0, gwMax);
    const cpy1 = clampInt(dirtyBounds.py1, cpy0, ghMax);
    bx0 = clampInt(Math.max(0, cpx0 - 1) >> 3, 0, l1W - 1);
    bx1 = clampInt(cpx1 >> 3, bx0, l1W - 1);
    by0 = clampInt(Math.max(0, cpy0 - 1) >> 3, 0, l1H - 1);
    by1 = clampInt(cpy1 >> 3, by0, l1H - 1);
  }

  for (let by = by0; by <= by1; by++) {
    const y0 = by * PYR_B1;
    const y1 = Math.min(ghMax, (by + 1) * PYR_B1);
    const l1Row = by * l1W;
    for (let bx = bx0; bx <= bx1; bx++) {
      const x0 = bx * PYR_B1;
      const x1 = Math.min(gwMax, (bx + 1) * PYR_B1);
      let m = -Infinity;
      for (let iy = y0; iy <= y1; iy++) {
        const hRow = iy * gw;
        for (let ix = x0; ix <= x1; ix++) {
          const idx = hRow + ix;
          const hv = heights[idx];
          if (hv > m) m = hv;
          if (hasWater && wetMask && wetMask[idx] !== 0 && waterLevelZ > m) {
            m = waterLevelZ;
          }
        }
      }
      l1[l1Row + bx] = m + PYR_MARGIN;
    }
  }

  const cx0 = canPartial ? clampInt(bx0 >> 2, 0, l2W - 1) : 0;
  const cx1 = canPartial ? clampInt(bx1 >> 2, cx0, l2W - 1) : l2W - 1;
  const cy0 = canPartial ? clampInt(by0 >> 2, 0, l2H - 1) : 0;
  const cy1 = canPartial ? clampInt(by1 >> 2, cy0, l2H - 1) : l2H - 1;

  for (let cy = cy0; cy <= cy1; cy++) {
    const rby0 = cy * PYR_B2;
    const rby1 = Math.min(l1H - 1, (cy + 1) * PYR_B2 - 1);
    const l2Row = cy * l2W;
    for (let cx = cx0; cx <= cx1; cx++) {
      const rbx0 = cx * PYR_B2;
      const rbx1 = Math.min(l1W - 1, (cx + 1) * PYR_B2 - 1);
      let m2 = -Infinity;
      for (let by = rby0; by <= rby1; by++) {
        const l1Row = by * l1W;
        for (let bx = rbx0; bx <= rbx1; bx++) {
          const v = l1[l1Row + bx];
          if (v > m2) m2 = v;
        }
      }
      l2[l2Row + cx] = m2;
    }
  }

  return { l1, l2, l1W, l1H, l2W, l2H, bx0, by0, bx1, by1, cx0, cy0, cx1, cy1 };
}

// ==================== Strict vst2d/1 Validators (Shared Single Source of Truth) ====================

const SAFE_UNIT_NAME_RE = /^[A-Za-z0-9_-]{1,64}$/;

export function validatePointLightEntry(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "point light entry must be an object" };
  }
  const p = raw.pos_vs;
  if (!Array.isArray(p) || p.length !== 3 || !p.every(isFiniteNum)) {
    return { ok: false, error: "pos_vs must be a 3-element finite numeric array" };
  }
  if (Math.abs(p[0]) > MAX_WORLD_COORD || Math.abs(p[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "pos_vs xy out of bounds [-8192..8192]" };
  }
  if (Math.abs(p[2]) > MAX_Z_COORD) {
    return { ok: false, error: "pos_vs z out of bounds [-512..512]" };
  }
  const rad = raw.radius_vox;
  if (!isFiniteNum(rad) || rad <= 0 || rad > MAX_POINT_LIGHT_RADIUS_VOX) {
    return { ok: false, error: "radius_vox out of range (0..512]" };
  }
  const col = raw.color === undefined ? [1.0, 0.72, 0.35] : raw.color;
  if (!Array.isArray(col) || col.length !== 3 || !col.every((c) => isFiniteNum(c) && c >= 0 && c <= 1)) {
    return { ok: false, error: "color must be [r,g,b] in [0..1]" };
  }
  const inten = raw.intensity === undefined ? 1.0 : raw.intensity;
  if (!isFiniteNum(inten) || inten < 0 || inten > MAX_POINT_LIGHT_INTENSITY) {
    return { ok: false, error: "intensity out of range [0..4]" };
  }
  return {
    ok: true,
    value: {
      pos_vs: [p[0], p[1], p[2]],
      radius_vox: rad,
      color: [col[0], col[1], col[2]],
      intensity: inten
    }
  };
}

export function validatePointLights(raw) {
  if (raw === undefined) return { ok: true, value: [] };
  if (!Array.isArray(raw) || raw.length > MAX_POINT_LIGHTS) {
    return { ok: false, error: `point_lights must be an array of <= ${MAX_POINT_LIGHTS} objects` };
  }
  const out = [];
  for (let i = 0; i < raw.length; i++) {
    const c = validatePointLightEntry(raw[i]);
    if (!c.ok) return { ok: false, error: `point_lights[${i}]: ${c.error}` };
    out.push(c.value);
  }
  return { ok: true, value: out };
}

const SEARCHLIGHT_KEYS = new Set([
  "id",
  "origin_vox",
  "target_xy",
  "cone_rad",
  "range_vox",
  "color",
  "intensity",
  "behavior_mode",
  "sweep_amp_rad",
  "sweep_speed",
  "orbit_radius_vox",
  "phase"
]);

export function validateSearchlightEntry(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "searchlight entry must be an object" };
  }
  const keys = Object.keys(raw);
  for (let i = 0; i < keys.length; i++) {
    if (!SEARCHLIGHT_KEYS.has(keys[i])) {
      return { ok: false, error: `unknown key: ${keys[i]}` };
    }
  }
  if (typeof raw.id !== "string" || !SAFE_UNIT_NAME_RE.test(raw.id)) {
    return { ok: false, error: "id must match ^[A-Za-z0-9_-]{1,64}$" };
  }
  const orig = raw.origin_vox;
  if (!Array.isArray(orig) || orig.length !== 3 || !orig.every(isFiniteNum)) {
    return { ok: false, error: "origin_vox must be a 3-element finite numeric array" };
  }
  if (Math.abs(orig[0]) > MAX_WORLD_COORD || Math.abs(orig[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "origin_vox xy out of bounds [-8192..8192]" };
  }
  if (Math.abs(orig[2]) > MAX_Z_COORD) {
    return { ok: false, error: "origin_vox z out of bounds [-512..512]" };
  }
  const tgt = raw.target_xy;
  if (!Array.isArray(tgt) || tgt.length !== 2 || !tgt.every(isFiniteNum)) {
    return { ok: false, error: "target_xy must be a 2-element finite numeric array" };
  }
  if (Math.abs(tgt[0]) > MAX_WORLD_COORD || Math.abs(tgt[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "target_xy out of bounds [-8192..8192]" };
  }
  const coneRad = raw.cone_rad === undefined ? 0.35 : raw.cone_rad;
  if (!isFiniteNum(coneRad) || coneRad < 0.02 || coneRad > 1.35) {
    return { ok: false, error: "cone_rad out of range [0.02..1.35]" };
  }
  const rangeVox = raw.range_vox === undefined ? 160.0 : raw.range_vox;
  if (!isFiniteNum(rangeVox) || rangeVox <= 0 || rangeVox > MAX_SEARCHLIGHT_RANGE_VOX) {
    return { ok: false, error: "range_vox out of range (0..512]" };
  }
  const col = raw.color === undefined ? [1.0, 0.96, 0.78] : raw.color;
  if (!Array.isArray(col) || col.length !== 3 || !col.every((c) => isFiniteNum(c) && c >= 0 && c <= 1)) {
    return { ok: false, error: "color must be [r,g,b] in [0..1]" };
  }
  const inten = raw.intensity === undefined ? 1.25 : raw.intensity;
  if (!isFiniteNum(inten) || inten < 0 || inten > MAX_SEARCHLIGHT_INTENSITY) {
    return { ok: false, error: "intensity out of range [0..4]" };
  }
  const bmode = raw.behavior_mode === undefined ? 0 : raw.behavior_mode;
  if (typeof bmode !== "number" || !Number.isInteger(bmode) || bmode < 0 || bmode > 3) {
    return { ok: false, error: "behavior_mode must be an integer in [0..3]" };
  }
  const sweepAmp = raw.sweep_amp_rad === undefined ? 0.45 : raw.sweep_amp_rad;
  if (!isFiniteNum(sweepAmp) || sweepAmp < 0 || sweepAmp > Math.PI) {
    return { ok: false, error: "sweep_amp_rad out of range [0..PI]" };
  }
  const sweepSpd = raw.sweep_speed === undefined ? 1.1 : raw.sweep_speed;
  if (!isFiniteNum(sweepSpd) || sweepSpd < -16.0 || sweepSpd > 16.0) {
    return { ok: false, error: "sweep_speed out of range [-16..16]" };
  }
  const orbitR = raw.orbit_radius_vox === undefined ? 0.0 : raw.orbit_radius_vox;
  if (!isFiniteNum(orbitR) || orbitR < 0 || orbitR > MAX_SEARCHLIGHT_ORBIT_VOX) {
    return { ok: false, error: "orbit_radius_vox out of range [0..512]" };
  }
  const phase = raw.phase === undefined ? 0.0 : raw.phase;
  if (!isFiniteNum(phase) || phase < -64.0 || phase > 64.0) {
    return { ok: false, error: "phase out of range [-64..64]" };
  }
  return {
    ok: true,
    value: {
      id: raw.id,
      origin_vox: [orig[0], orig[1], orig[2]],
      target_xy: [tgt[0], tgt[1]],
      cone_rad: coneRad,
      range_vox: rangeVox,
      color: [col[0], col[1], col[2]],
      intensity: inten,
      behavior_mode: bmode,
      sweep_amp_rad: sweepAmp,
      sweep_speed: sweepSpd,
      orbit_radius_vox: orbitR,
      phase
    }
  };
}

export function validateSearchlights(raw) {
  if (raw === undefined) return { ok: true, value: [] };
  if (!Array.isArray(raw) || raw.length > MAX_SEARCHLIGHTS) {
    return { ok: false, error: `searchlights must be an array of <= ${MAX_SEARCHLIGHTS} objects` };
  }
  const out = [];
  for (let i = 0; i < raw.length; i++) {
    const c = validateSearchlightEntry(raw[i]);
    if (!c.ok) return { ok: false, error: `searchlights[${i}]: ${c.error}` };
    out.push(c.value);
  }
  return { ok: true, value: out };
}

export function validateVplLightSteps(raw) {
  if (raw === undefined) return { ok: true, value: DEFAULT_VPL_LIGHT_STEPS };
  if (typeof raw !== "number" || !Number.isFinite(raw) || !Number.isInteger(raw) || raw < 0 || raw > MAX_VPL_LIGHT_STEPS) {
    return { ok: false, error: `lighting.vpl_light_steps must be an integer in [0..${MAX_VPL_LIGHT_STEPS}]` };
  }
  return { ok: true, value: raw };
}

export function validateTacticalRingEntry(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "ring entry must be an object" };
  }
  const p = raw.pos_xy;
  if (!Array.isArray(p) || p.length !== 2 || !p.every(isFiniteNum)) {
    return { ok: false, error: "pos_xy must be a 2-element finite numeric array" };
  }
  if (Math.abs(p[0]) > MAX_WORLD_COORD || Math.abs(p[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "pos_xy out of bounds [-8192..8192]" };
  }
  const rad = raw.radius_vox;
  if (!isFiniteNum(rad) || rad <= 0 || rad > MAX_CRATER_RADIUS_VOX) {
    return { ok: false, error: "radius_vox out of range (0..512]" };
  }
  const wv = raw.width_vox === undefined ? 1.5 : raw.width_vox;
  if (!isFiniteNum(wv) || wv <= 0 || wv > MAX_RING_WIDTH_VOX) {
    return { ok: false, error: "width_vox out of range (0..32]" };
  }
  const col = raw.color === undefined ? [0.25, 0.92, 0.45, 0.85] : raw.color;
  if (!Array.isArray(col) || (col.length !== 3 && col.length !== 4) || !col.every((c) => isFiniteNum(c) && c >= 0 && c <= 1)) {
    return { ok: false, error: "color must be [r,g,b] or [r,g,b,a] in [0..1]" };
  }
  const dashed = raw.dashed === undefined ? false : raw.dashed;
  if (typeof dashed !== "boolean") {
    return { ok: false, error: "dashed must be a boolean" };
  }
  return {
    ok: true,
    value: {
      pos_xy: [p[0], p[1]],
      radius_vox: rad,
      width_vox: wv,
      color: col.slice(),
      dashed
    }
  };
}

export function validateTactical(raw) {
  if (raw === undefined || raw === null) return { ok: true, value: null };
  if (typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "tactical must be an object" };
  }
  const fowEnabled = raw.fow_enabled === undefined ? false : raw.fow_enabled;
  if (typeof fowEnabled !== "boolean") {
    return { ok: false, error: "tactical.fow_enabled must be a boolean" };
  }
  const rawRings = raw.rings === undefined ? [] : raw.rings;
  if (!Array.isArray(rawRings) || rawRings.length > MAX_TACTICAL_RINGS) {
    return { ok: false, error: `tactical.rings must be an array of <= ${MAX_TACTICAL_RINGS} objects` };
  }
  const rings = [];
  for (let i = 0; i < rawRings.length; i++) {
    const c = validateTacticalRingEntry(rawRings[i]);
    if (!c.ok) return { ok: false, error: `tactical.rings[${i}]: ${c.error}` };
    rings.push(c.value);
  }
  if (!fowEnabled && rings.length === 0) {
    return { ok: true, value: null };
  }
  return { ok: true, value: { fow_enabled: fowEnabled, rings } };
}

export function validateCraterEntry(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "crater entry must be an object" };
  }
  const xy = raw.xy;
  if (!Array.isArray(xy) || xy.length !== 2 || !xy.every(isFiniteNum)) {
    return { ok: false, error: "xy must be [x,y] finite numbers" };
  }
  if (Math.abs(xy[0]) > MAX_WORLD_COORD || Math.abs(xy[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "xy out of bounds [-8192..8192]" };
  }
  if (!isFiniteNum(raw.radius_vox) || raw.radius_vox <= 0 || raw.radius_vox > MAX_CRATER_RADIUS_VOX) {
    return { ok: false, error: "radius_vox out of range (0..512]" };
  }
  if (!isFiniteNum(raw.depth_vox) || raw.depth_vox <= 0 || raw.depth_vox > MAX_CRATER_DEPTH_VOX) {
    return { ok: false, error: "depth_vox out of range (0..256]" };
  }
  const rim = raw.rim_vox === undefined ? 1.5 : raw.rim_vox;
  if (!isFiniteNum(rim) || rim < 0 || rim > MAX_CRATER_RIM_VOX) {
    return { ok: false, error: "rim_vox out of range [0..64]" };
  }
  return { ok: true, value: { xy: [xy[0], xy[1]], radius_vox: raw.radius_vox, depth_vox: raw.depth_vox, rim_vox: rim } };
}

export function validateUnitEntry(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "unit entry must be an object" };
  }
  if (typeof raw.name !== "string" || !SAFE_UNIT_NAME_RE.test(raw.name)) {
    return { ok: false, error: "unit name must match ^[A-Za-z0-9_-]{1,64}$" };
  }
  const xy = raw.world_xy;
  if (!Array.isArray(xy) || xy.length !== 2 || !xy.every(isFiniteNum)) {
    return { ok: false, error: "world_xy must be [x,y] finite numbers" };
  }
  if (Math.abs(xy[0]) > MAX_WORLD_COORD || Math.abs(xy[1]) > MAX_WORLD_COORD) {
    return { ok: false, error: "world_xy out of bounds [-8192..8192]" };
  }
  const uh = raw.unit_height_vox === undefined ? 12.0 : raw.unit_height_vox;
  if (!isFiniteNum(uh) || uh < 1.0 || uh > 256.0) {
    return { ok: false, error: "unit_height_vox out of range [1..256]" };
  }
  return { ok: true, value: { name: raw.name, world_xy: [xy[0], xy[1]], unit_height_vox: uh } };
}

/**
 * Strict vst2d/1 "water" validator matching Godot VoxelTerrainCanvas2D.gd & Python tileset_exporter.py.
 */
export function validateWaterState(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "water must be an object" };
  }
  const keys = Object.keys(raw);
  for (let i = 0; i < keys.length; i++) {
    if (!WATER_STATE_KEYS.has(keys[i])) {
      return { ok: false, error: `water contains unknown key: ${keys[i]}` };
    }
  }
  const out = { ...DEFAULT_WATER_STATE };

  if (Object.prototype.hasOwnProperty.call(raw, "enhanced")) {
    if (typeof raw.enhanced !== "boolean") {
      return { ok: false, error: "water.enhanced must be a boolean" };
    }
    out.enhanced = raw.enhanced;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "layers_mask")) {
    const v = raw.layers_mask;
    if (typeof v !== "number" || !Number.isFinite(v) || !Number.isInteger(v) || v < 0 || v > 63) {
      return { ok: false, error: "water.layers_mask must be an integer in [0..63]" };
    }
    out.layers_mask = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "quantize_levels")) {
    const v = raw.quantize_levels;
    if (!isFiniteNum(v) || v < 0.0 || v > 16.0) {
      return { ok: false, error: "water.quantize_levels must be a finite number in [0..16]" };
    }
    out.quantize_levels = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "caustics_strength")) {
    const v = raw.caustics_strength;
    if (!isFiniteNum(v) || v < 0.0 || v > 1.0) {
      return { ok: false, error: "water.caustics_strength must be a finite number in [0..1]" };
    }
    out.caustics_strength = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "ripple_strength")) {
    const v = raw.ripple_strength;
    if (!isFiniteNum(v) || v < 0.0 || v > 1.0) {
      return { ok: false, error: "water.ripple_strength must be a finite number in [0..1]" };
    }
    out.ripple_strength = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "shore_foam_rings")) {
    const v = raw.shore_foam_rings;
    if (!isFiniteNum(v) || v < 0.0 || v > 6.0) {
      return { ok: false, error: "water.shore_foam_rings must be a finite number in [0..6]" };
    }
    out.shore_foam_rings = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "bed_refraction_strength")) {
    const v = raw.bed_refraction_strength;
    if (!isFiniteNum(v) || v < 0.0 || v > 1.0) {
      return { ok: false, error: "water.bed_refraction_strength must be a finite number in [0..1]" };
    }
    out.bed_refraction_strength = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "wave_amp")) {
    const v = raw.wave_amp;
    if (!isFiniteNum(v) || v < 0.0 || v > 3.0) {
      return { ok: false, error: "water.wave_amp must be a finite number in [0..3]" };
    }
    out.wave_amp = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "trail_budget")) {
    const v = raw.trail_budget;
    if (typeof v !== "number" || !Number.isFinite(v) || !Number.isInteger(v) || v < 20 || v > 128) {
      return { ok: false, error: "water.trail_budget must be an integer in [20..128]" };
    }
    out.trail_budget = v;
  }

  return { ok: true, value: out };
}

function smoothstep(edge0, edge1, x) {
  const t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}

function deterministicPhaseFromId(id) {
  let h = 2166136261;
  const bytes = new TextEncoder().encode(id);
  for (let i = 0; i < bytes.length; i++) {
    h = Math.imul(h ^ bytes[i], 16777619) & 0x7fffffff;
  }
  return (h % 6283) / 1000.0;
}

/**
 * Strict vst2d/1 "foliage" validator matching Godot VoxelTerrainCanvas2D.gd & Python validate_vst2d_foliage.
 */
export function validateFoliageState(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    return { ok: false, error: "foliage must be an object" };
  }
  const keys = Object.keys(raw);
  for (let i = 0; i < keys.length; i++) {
    if (!FOLIAGE_STATE_KEYS.has(keys[i])) {
      return { ok: false, error: `foliage contains unknown key: ${keys[i]}` };
    }
  }
  const out = {
    grass_enhanced: DEFAULT_GRASS_ENHANCED,
    grass_density: DEFAULT_GRASS_DENSITY,
    grass_blade_height_px: DEFAULT_GRASS_BLADE_HEIGHT_PX,
    grass_bend_gain: DEFAULT_GRASS_BEND_GAIN,
    wind_vec_xy: [DEFAULT_WIND_VEC_XY[0], DEFAULT_WIND_VEC_XY[1]],
    wind_gust_strength: DEFAULT_WIND_GUST_STRENGTH,
    wind_gust_freq: DEFAULT_WIND_GUST_FREQ
  };

  if (Object.prototype.hasOwnProperty.call(raw, "grass_enhanced")) {
    if (typeof raw.grass_enhanced !== "boolean") {
      return { ok: false, error: "foliage.grass_enhanced must be a boolean" };
    }
    out.grass_enhanced = raw.grass_enhanced;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "grass_density")) {
    const v = raw.grass_density;
    if (!isFiniteNum(v) || v < 0.0 || v > 1.0) {
      return { ok: false, error: "foliage.grass_density must be a finite number in [0..1]" };
    }
    out.grass_density = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "grass_blade_height_px")) {
    const v = raw.grass_blade_height_px;
    if (!isFiniteNum(v) || v < 1.0 || v > 6.0) {
      return { ok: false, error: "foliage.grass_blade_height_px must be a finite number in [1..6]" };
    }
    out.grass_blade_height_px = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "grass_bend_gain")) {
    const v = raw.grass_bend_gain;
    if (!isFiniteNum(v) || v < 0.0 || v > 3.0) {
      return { ok: false, error: "foliage.grass_bend_gain must be a finite number in [0..3]" };
    }
    out.grass_bend_gain = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "wind_vec_xy")) {
    const v = raw.wind_vec_xy;
    if (!Array.isArray(v) || v.length !== 2 || !v.every((c) => isFiniteNum(c) && c >= -12.0 && c <= 12.0)) {
      return { ok: false, error: "foliage.wind_vec_xy must be a 2-element finite array in [-12..12]" };
    }
    out.wind_vec_xy = [v[0], v[1]];
  }
  if (Object.prototype.hasOwnProperty.call(raw, "wind_gust_strength")) {
    const v = raw.wind_gust_strength;
    if (!isFiniteNum(v) || v < 0.0 || v > 3.0) {
      return { ok: false, error: "foliage.wind_gust_strength must be a finite number in [0..3]" };
    }
    out.wind_gust_strength = v;
  }
  if (Object.prototype.hasOwnProperty.call(raw, "wind_gust_freq")) {
    const v = raw.wind_gust_freq;
    if (!isFiniteNum(v) || v < 0.05 || v > 4.0) {
      return { ok: false, error: "foliage.wind_gust_freq must be a finite number in [0.05..4]" };
    }
    out.wind_gust_freq = v;
  }

  return { ok: true, value: out };
}

/**
 * Exact rotor ground-effect multiplier matching VoxelTerrainCanvas2D.compute_rotor_ground_effect.
 * Equals 1.0 at alt == 0 and strictly decreases with altitude.
 */
export function computeRotorGroundEffect(altVox, geHeightVox) {
  const alt = isFiniteNum(altVox) ? Math.max(0.0, altVox) : 0.0;
  const geH = isFiniteNum(geHeightVox) ? Math.max(0.5, geHeightVox) : 28.0;
  const ratio = alt / geH;
  return 1.0 / (1.0 + ratio * ratio);
}

/**
 * Exact CPU mirror of shader eval_air_force_xy & VoxelTerrainCanvas2D.sample_air_force_xy.
 */
export function evalAirForceXY(state, wx, wy, timeSec = null, phaseSeed = 0.0) {
  if (!state || !isFiniteNum(wx) || !isFiniteNum(wy)) {
    return [0.0, 0.0];
  }
  const t = isFiniteNum(timeSec) && timeSec >= 0.0
    ? timeSec
    : (isFiniteNum(state.airTimeSec) ? state.airTimeSec : 0.0);
  const ps = isFiniteNum(phaseSeed) ? phaseSeed : 0.0;
  const TAU = Math.PI * 2.0;

  const gustStr = isFiniteNum(state.windGustStrength)
    ? clamp(state.windGustStrength, 0.0, 3.0)
    : DEFAULT_WIND_GUST_STRENGTH;
  const gustFreq = isFiniteNum(state.windGustFreq)
    ? clamp(state.windGustFreq, 0.05, 4.0)
    : DEFAULT_WIND_GUST_FREQ;
  const windX = Array.isArray(state.windVecXY) && isFiniteNum(state.windVecXY[0])
    ? clamp(state.windVecXY[0], -12.0, 12.0)
    : 0.0;
  const windY = Array.isArray(state.windVecXY) && isFiniteNum(state.windVecXY[1])
    ? clamp(state.windVecXY[1], -12.0, 12.0)
    : 0.0;

  const ph = wx * 0.045 + wy * 0.031 + ps * TAU;
  const gust = 1.0 + gustStr * (
    0.65 * Math.sin(t * gustFreq * TAU - ph)
    + 0.35 * Math.sin(t * gustFreq * 11.7 + ph * 1.37)
  );
  const gustClamped = Math.max(0.0, gust);
  let fx = windX * gustClamped;
  let fy = windY * gustClamped;

  const rotors = typeof state.getRankedRotorSources === "function"
    ? state.getRankedRotorSources()
    : [];
  const rcnt = Math.min(rotors.length, AIR_MAX_ROTORS);
  for (let i = 0; i < rcnt; i++) {
    const r = rotors[i];
    const strength = Math.max(0.0, r.strength);
    if (strength <= 0.0) continue;
    const ge = computeRotorGroundEffect(r.altVox, r.geHeightVox);
    const safeR = Math.max(1.0, r.radiusVox);
    const dx = wx - r.worldXY[0];
    const dy = wy - r.worldXY[1];
    const dist = Math.hypot(dx, dy);
    const gauss = Math.exp(-(dist * dist) / (safeR * safeR));
    const centerDamp = smoothstep(0.0, 2.0, dist);
    const rx = dist > 1e-4 ? dx / dist : 0.0;
    const ry = dist > 1e-4 ? dy / dist : 0.0;
    const fAmp = isFiniteNum(r.flutterAmp) ? clamp(r.flutterAmp, 0.0, 1.0) : 0.22;
    const flutter = fAmp > 1e-4
      ? 1.0 + fAmp * Math.sin(t * 34.0 + dist * 0.65 + ps * 12.5663706 + r.phaseOff)
      : 1.0;
    const mag = strength * ge * gauss * centerDamp * flutter;
    fx += rx * mag;
    fy += ry * mag;
  }

  const blasts = Array.isArray(state._blastRings) ? state._blastRings : [];
  const bcnt = Math.min(blasts.length, AIR_MAX_BLASTS);
  for (let i = 0; i < bcnt; i++) {
    const b = blasts[i];
    const power = Math.max(0.0, b.power);
    if (power <= 0.0) continue;
    const age = Math.max(0.0, b.ageSec);
    const dx = wx - b.worldXY[0];
    const dy = wy - b.worldXY[1];
    const dist = Math.hypot(dx, dy);
    const ringR = age * Math.max(1.0, b.speedVoxS);
    const dr = (dist - ringR) / Math.max(1.0, b.ringWidthVox);
    const env = Math.exp(-(dr * dr)) * Math.exp(-age * Math.max(0.0, b.decayRate));
    const centerDamp = smoothstep(0.0, 1.5, dist);
    const rx = dist > 1e-4 ? dx / dist : 0.0;
    const ry = dist > 1e-4 ? dy / dist : 0.0;
    const mag = power * env * centerDamp;
    fx += rx * mag;
    fy += ry * mag;
  }

  return [fx, fy];
}

/**
 * Deterministic 3-harmonic wave elevation matching VoxelTerrainCanvas2D.compute_water_wave_offset.
 */
export function computeWaterWaveOffset(wx, wy, timeSec, amp) {
  if (!isFiniteNum(amp) || amp <= 1e-5 || !isFiniteNum(wx) || !isFiniteNum(wy) || !isFiniteNum(timeSec)) {
    return 0;
  }
  const w1 = Math.sin(wx * 0.095 + wy * 0.055 - timeSec * 1.65) * 0.52;
  const w2 = Math.sin(-wx * 0.060 + wy * 0.130 + timeSec * 1.20) * 0.31;
  const w3 = Math.cos(wx * 0.175 - wy * 0.115 - timeSec * 2.35) * 0.17;
  return (w1 + w2 + w3) * amp;
}

/**
 * Deterministic input-order-independent wake slot ranker using (-score, id),
 * honoring up to 2 reserved hero slots.
 */
export function rankWaterWakeSources(sources, camCenterXY = [0, 0], maxSlots = MAX_WAKE_SOURCES, reservedSlots = 2) {
  if (!sources) return [];
  const cap = Math.max(0, Math.trunc(isFiniteNum(maxSlots) ? maxSlots : MAX_WAKE_SOURCES));
  if (cap === 0) return [];
  const resCap = Math.min(cap, Math.max(0, Math.min(2, Math.trunc(isFiniteNum(reservedSlots) ? reservedSlots : 2))));
  const cx = Array.isArray(camCenterXY) && isFiniteNum(camCenterXY[0]) ? camCenterXY[0] : 0;
  const cy = Array.isArray(camCenterXY) && isFiniteNum(camCenterXY[1]) ? camCenterXY[1] : 0;

  const list = [];
  for (const src of sources) {
    if (!src || typeof src !== "object") continue;
    const id = String(src.id ?? "").trim();
    if (!id) continue;
    const xy = Array.isArray(src.worldXY) && src.worldXY.length >= 2
      ? src.worldXY
      : (Array.isArray(src.world_xy) && src.world_xy.length >= 2 ? src.world_xy : [0, 0]);
    const wx = isFiniteNum(xy[0]) ? xy[0] : 0;
    const wy = isFiniteNum(xy[1]) ? xy[1] : 0;
    const dist = Math.hypot(wx - cx, wy - cy);
    const speed = isFiniteNum(src.speed) ? Math.max(0, src.speed) : 0;
    const flux = isFiniteNum(src.flux) ? Math.max(0, src.flux) : 0;
    const score = speed * 2.0 + flux * 1.5 - dist * 0.015;
    list.push({
      id,
      score,
      reserved: Boolean(src.reserved),
      src
    });
  }

  const cmp = (a, b) => {
    if (b.score !== a.score) return b.score - a.score;
    if (a.id < b.id) return -1;
    if (a.id > b.id) return 1;
    return 0;
  };

  const reservedItems = [];
  const normalItems = [];
  for (let i = 0; i < list.length; i++) {
    if (list[i].reserved) reservedItems.push(list[i]);
    else normalItems.push(list[i]);
  }
  reservedItems.sort(cmp);
  const chosenReserved = reservedItems.slice(0, resCap);
  const pool = normalItems.concat(reservedItems.slice(resCap));
  pool.sort(cmp);
  const chosenRest = pool.slice(0, Math.max(0, cap - chosenReserved.length));
  return chosenReserved.concat(chosenRest).map((item) => item.src);
}

// ==================== Projection & Picking Math (Exact P1 Parity) ====================

export function computeMarchParams(cellSize, pitchDeg, voxelStepZ, zMinVox, zMaxVox) {
  const pitchRad = clamp(pitchDeg, 15.0, 80.0) * (Math.PI / 180.0);
  const squashY = Math.sin(pitchRad);
  const cosP = Math.cos(pitchRad);
  const zHi = Math.max(zMaxVox, zMinVox + 1.0);
  const zLo = Math.min(zMinVox, zHi - 1.0);
  const zSpan = zHi - zLo;
  const maxDzXy = (0.5 * Math.max(1.0, cellSize) * Math.max(0.15, squashY)) / Math.max(0.1, cosP);
  const effStepZ = Math.min(Math.max(0.5, voxelStepZ), maxDzXy);
  const steps = clampInt(Math.ceil(zSpan / effStepZ), 8, 511);
  const dz = zSpan / steps;
  return { zLo, zHi, zSpan, squashY, cosP, maxDzXy, effStepZ, steps, dz };
}

function artPxToWorldAtZ(artX, artY, z, centerX, centerY, cosY, sinY, squashY, cosP) {
  const ry = (artY + z * cosP) / Math.max(0.15, squashY);
  return [
    centerX + (artX * cosY + ry * sinY),
    centerY + (-artX * sinY + ry * cosY)
  ];
}

export function sampleHeightBilinear(state, wx, wy) {
  if (!state || !state.loaded || !state.heights || state.heights.length === 0) return 0.0;
  const { gw, gd, cellSize, worldHalfW, worldHalfD, heights } = state;
  const gx = clamp((wx + worldHalfW) / cellSize, 0, gw - 1);
  const gy = clamp((wy + worldHalfD) / cellSize, 0, gd - 1);
  const ix0 = clampInt(Math.floor(gx), 0, gw - 1);
  const iy0 = clampInt(Math.floor(gy), 0, gd - 1);
  const ix1 = Math.min(ix0 + 1, gw - 1);
  const iy1 = Math.min(iy0 + 1, gd - 1);
  const tx = gx - ix0;
  const ty = gy - iy0;
  const h00 = heights[iy0 * gw + ix0];
  const h10 = heights[iy0 * gw + ix1];
  const h01 = heights[iy1 * gw + ix0];
  const h11 = heights[iy1 * gw + ix1];
  const h0 = h00 + (h10 - h00) * tx;
  const h1 = h01 + (h11 - h01) * tx;
  return h0 + (h1 - h0) * ty;
}

export function worldToCanvasPos(state, wx, wy, wz) {
  const yawRad = (state.yawDeg || 0) * (Math.PI / 180.0);
  const pitchRad = clamp(state.pitchDeg ?? 42.8, 15.0, 80.0) * (Math.PI / 180.0);
  const cosY = Math.cos(yawRad);
  const sinY = Math.sin(yawRad);
  const squashY = Math.sin(pitchRad);
  const cosP = Math.cos(pitchRad);
  const dx = wx - (state.centerX || 0);
  const dy = wy - (state.centerY || 0);
  const rx = dx * cosY - dy * sinY;
  const ry = dx * sinY + dy * cosY;
  const sy = ry * squashY - wz * cosP;
  const ps = Math.max(0.001, state.pixelScale ?? 2.0);
  return { x: rx * ps, y: sy * ps };
}

/**
 * Inverse top-down raymarch matching `VoxelTerrainCanvas2D.gd:canvas_to_world_pos` & P1.
 * Uses dynamic `steps = clamp(ceil(z_span / eff_step_z), 8, 511)` + 6-step binary bisection.
 */
export function canvasToWorldPos(state, canvasX, canvasY) {
  const yawDeg = state.yawDeg || 0;
  const pitchDeg = clamp(state.pitchDeg ?? 42.8, 15.0, 80.0);
  const yawRad = yawDeg * (Math.PI / 180.0);
  const cosY = Math.cos(yawRad);
  const sinY = Math.sin(yawRad);
  const ps = Math.max(0.001, state.pixelScale ?? 2.0);
  const artX = canvasX / ps;
  const artY = canvasY / ps;
  const cx = state.centerX || 0;
  const cy = state.centerY || 0;

  if (!state.loaded) {
    const pitchRad = pitchDeg * (Math.PI / 180.0);
    const [wx, wy] = artPxToWorldAtZ(artX, artY, 0.0, cx, cy, cosY, sinY, Math.sin(pitchRad), Math.cos(pitchRad));
    return { x: wx, y: wy, z: 0.0, hit: false, steps: 0 };
  }

  const mp = computeMarchParams(state.cellSize, pitchDeg, state.voxelStepZ ?? 1.5, state.zMinVox, state.zMaxVox);
  const hw = state.worldHalfW;
  const hd = state.worldHalfD;
  let zPrev = mp.zHi;

  for (let i = 0; i <= mp.steps; i++) {
    const zCurr = mp.zHi - i * mp.dz;
    const [wx, wy] = artPxToWorldAtZ(artX, artY, zCurr, cx, cy, cosY, sinY, mp.squashY, mp.cosP);
    if (wx >= -hw && wx <= hw && wy >= -hd && wy <= hd) {
      const hCurr = sampleHeightBilinear(state, wx, wy);
      if (hCurr >= zCurr) {
        let lo = zCurr;
        let hi = zPrev;
        for (let b = 0; b < 6; b++) {
          const mid = 0.5 * (lo + hi);
          const [mx, my] = artPxToWorldAtZ(artX, artY, mid, cx, cy, cosY, sinY, mp.squashY, mp.cosP);
          if (mx >= -hw && mx <= hw && my >= -hd && my <= hd && sampleHeightBilinear(state, mx, my) >= mid) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        const hitZ = 0.5 * (lo + hi);
        const [hx, hy] = artPxToWorldAtZ(artX, artY, hitZ, cx, cy, cosY, sinY, mp.squashY, mp.cosP);
        return { x: hx, y: hy, z: hitZ, hit: true, steps: mp.steps };
      }
    }
    zPrev = zCurr;
  }

  const fallbackZ = state.waterLevelZ > NO_WATER_Z ? state.waterLevelZ : 0.0;
  const [fx, fy] = artPxToWorldAtZ(artX, artY, fallbackZ, cx, cy, cosY, sinY, mp.squashY, mp.cosP);
  return { x: fx, y: fy, z: fallbackZ, hit: false, steps: mp.steps };
}

// ==================== Live Sculpt Brushes + BFS Flood + Wet Clearing ====================

function expandBounds(b, ix, iy) {
  if (ix < b.px0) b.px0 = ix;
  if (ix > b.px1) b.px1 = ix;
  if (iy < b.py0) b.py0 = iy;
  if (iy > b.py1) b.py1 = iy;
}

function updateZBoundsForHeight(state, nh) {
  let changed = false;
  if (nh - 4.0 < state.zMinVox) {
    state.zMinVox = nh - 4.0;
    changed = true;
  }
  if (nh + 4.0 > state.zMaxVox) {
    state.zMaxVox = nh + 4.0;
    changed = true;
  }
  return changed;
}

function runBfsWaterFlood(state, ix0, iy0, ix1, iy1, bounds) {
  const { gw, gd, heights, wetMask, heightWet, waterLevelZ } = state;
  if (!(waterLevelZ > NO_WATER_Z)) return 0;
  const bx0 = Math.max(0, ix0 - 1);
  const bx1 = Math.min(gw - 1, ix1 + 1);
  const by0 = Math.max(0, iy0 - 1);
  const by1 = Math.min(gd - 1, iy1 + 1);
  const queue = [];
  for (let iy = by0; iy <= by1; iy++) {
    const rowOff = iy * gw;
    for (let ix = bx0; ix <= bx1; ix++) {
      const idx = rowOff + ix;
      if (wetMask[idx] !== 0 && heights[idx] < waterLevelZ) {
        queue.push(idx);
      }
    }
  }
  let head = 0;
  let flooded = 0;
  while (head < queue.length) {
    const cur = queue[head++];
    const cx = cur % gw;
    const cy = (cur - cx) / gw;
    // 4-neighbor BFS matching VoxelTerrainCanvas2D.gd
    const nbs = [
      cx + 1 < gw ? cur + 1 : -1,
      cx - 1 >= 0 ? cur - 1 : -1,
      cy + 1 < gd ? cur + gw : -1,
      cy - 1 >= 0 ? cur - gw : -1
    ];
    for (let k = 0; k < 4; k++) {
      const nidx = nbs[k];
      if (nidx < 0) continue;
      if (wetMask[nidx] === 0 && heights[nidx] < waterLevelZ) {
        wetMask[nidx] = 1;
        heightWet[nidx * 2 + 1] = 1.0;
        const nx = nidx % gw;
        const ny = (nidx - nx) / gw;
        expandBounds(bounds, nx, ny);
        flooded++;
        queue.push(nidx);
      }
    }
  }
  return flooded;
}

/**
 * Apply a terrain sculpt brush to `state` in place.
 * Tools: "raise", "lower", "smooth", "flatten", "road", "crater".
 * Every height-mutating brush clears wet=0 whenever nh >= waterLevelZ,
 * expands dirty bounds across BFS flood cells, and partially rebuilds pyr_l1/pyr_l2.
 */
export function applySculptBrush(state, tool, worldX, worldY, opts = {}) {
  const empty = {
    changed: false,
    touched: 0,
    breachedWater: false,
    floodedCells: 0,
    dirtyBounds: null,
    splatDirty: false,
    scorchDirty: false,
    treadDirty: false,
    zBoundsChanged: false,
    pyramidUpdate: null
  };
  if (!state || !state.loaded || !isFiniteNum(worldX) || !isFiniteNum(worldY)) return empty;
  if (Math.abs(worldX) > MAX_WORLD_COORD || Math.abs(worldY) > MAX_WORLD_COORD) return empty;

  const { gw, gd, cellSize, worldHalfW, worldHalfD, heights, wetMask, heightWet, waterLevelZ } = state;
  const hasWater = waterLevelZ > NO_WATER_Z;
  const radius = clamp(isFiniteNum(opts.radiusVox) ? opts.radiusVox : 20.0, 1.0, MAX_CRATER_RADIUS_VOX);
  const strength = clamp(isFiniteNum(opts.strength) ? opts.strength : 2.5, 0.05, 64.0);
  const outerR = tool === "crater" ? radius * 1.35 : radius;

  const ix0 = clampInt(Math.floor((worldX - outerR + worldHalfW) / cellSize), 0, gw - 1);
  const ix1 = clampInt(Math.ceil((worldX + outerR + worldHalfW) / cellSize), 0, gw - 1);
  const iy0 = clampInt(Math.floor((worldY - outerR + worldHalfD) / cellSize), 0, gd - 1);
  const iy1 = clampInt(Math.ceil((worldY + outerR + worldHalfD) / cellSize), 0, gd - 1);

  const bounds = { px0: gw, py0: gd, px1: -1, py1: -1 };
  let touched = 0;
  let heightMutated = false;
  let splatDirty = false;
  let scorchDirty = false;
  let treadDirty = false;
  let zBoundsChanged = false;
  let floodedCells = 0;

  if (tool === "road") {
    const sSz = state.splatSize;
    const mapW = Math.max(1.0, (gw - 1) * cellSize);
    const mapD = Math.max(1.0, (gd - 1) * cellSize);
    const sx0 = clampInt(Math.floor(((worldX - radius + worldHalfW) / mapW) * (sSz - 1)), 0, sSz - 1);
    const sx1 = clampInt(Math.ceil(((worldX + radius + worldHalfW) / mapW) * (sSz - 1)), 0, sSz - 1);
    const sy0 = clampInt(Math.floor(((worldY - radius + worldHalfD) / mapD) * (sSz - 1)), 0, sSz - 1);
    const sy1 = clampInt(Math.ceil(((worldY + radius + worldHalfD) / mapD) * (sSz - 1)), 0, sSz - 1);
    const blend = clamp(isFiniteNum(opts.roadAlpha) ? opts.roadAlpha : 0.75, 0.05, 1.0);
    for (let sy = sy0; sy <= sy1; sy++) {
      const wy = -worldHalfD + (sy / Math.max(1, sSz - 1)) * mapD;
      const dy = wy - worldY;
      for (let sx = sx0; sx <= sx1; sx++) {
        const wx = -worldHalfW + (sx / Math.max(1, sSz - 1)) * mapW;
        const dx = wx - worldX;
        const rn = Math.sqrt(dx * dx + dy * dy) / radius;
        if (rn > 1.0) continue;
        const w = blend * (1.0 - rn * rn * 0.5);
        const o = (sy * sSz + sx) * 4;
        const splat = state.splat;
        splat[o] = Math.round(splat[o] * (1.0 - w));
        splat[o + 1] = Math.round(splat[o + 1] * (1.0 - w));
        splat[o + 2] = clampInt(Math.round(splat[o + 2] * (1.0 - w) + 255.0 * w), 0, 255);
        splat[o + 3] = Math.round(splat[o + 3] * (1.0 - w));
        touched++;
        splatDirty = true;
      }
    }
    if (touched > 0) state.sculptDirty = true;
    return { ...empty, changed: touched > 0, touched, splatDirty };
  }

  if (tool === "crater") {
    const depth = clamp(isFiniteNum(opts.depthVox) ? opts.depthVox : 10.0, 0.1, MAX_CRATER_DEPTH_VOX);
    const rim = clamp(isFiniteNum(opts.rimVox) ? opts.rimVox : 1.5, 0.0, MAX_CRATER_RIM_VOX);
    const invR = 1.0 / Math.max(1e-4, radius);
    for (let iy = iy0; iy <= iy1; iy++) {
      const wy = iy * cellSize - worldHalfD;
      const dy = wy - worldY;
      const rowOff = iy * gw;
      for (let ix = ix0; ix <= ix1; ix++) {
        const wx = ix * cellSize - worldHalfW;
        const dx = wx - worldX;
        const rn = Math.sqrt(dx * dx + dy * dy) * invR;
        if (rn >= 1.35) continue;
        const idx = rowOff + ix;
        touched++;
        expandBounds(bounds, ix, iy);
        if (rn < 1.0) {
          const bowl = Math.pow(1.0 - rn * rn, 1.5);
          const nh = Math.min(heights[idx], Math.max(-56.0, heights[idx] - depth * bowl));
          heights[idx] = nh;
          heightWet[idx * 2] = nh;
          heightMutated = true;
          if (updateZBoundsForHeight(state, nh)) zBoundsChanged = true;
        } else if (rim > 0.001) {
          const rimU = (rn - 1.0) / 0.35;
          const nh = Math.max(heights[idx], Math.min(180.0, heights[idx] + rim * (4.0 * rimU * (1.0 - rimU))));
          heights[idx] = nh;
          heightWet[idx * 2] = nh;
          heightMutated = true;
          if (hasWater && nh >= waterLevelZ && wetMask[idx] !== 0) {
            wetMask[idx] = 0;
            heightWet[idx * 2 + 1] = 0.0;
          }
          if (updateZBoundsForHeight(state, nh)) zBoundsChanged = true;
        }
        if (rn < 1.25 && state.scorch) {
          const scVal = clampInt(Math.round(255.0 * (1.0 - rn / 1.25)), 0, 255);
          if (scVal > state.scorch[idx]) {
            state.scorch[idx] = scVal;
            scorchDirty = true;
          }
        }
      }
    }
    if (touched > 0 && state.tread && state.treadW > 0 && state.treadH > 0) {
      const mapW = Math.max(1, gw - 1) * cellSize;
      const mapD = Math.max(1, gd - 1) * cellSize;
      const tcx = Math.max(1e-4, mapW / state.treadW);
      const tcy = Math.max(1e-4, mapD / state.treadH);
      const tr2 = radius * radius;
      const tx0 = clampInt(Math.floor((worldX - radius + worldHalfW) / tcx), 0, state.treadW - 1);
      const tx1 = clampInt(Math.floor((worldX + radius + worldHalfW) / tcx), 0, state.treadW - 1);
      const ty0 = clampInt(Math.floor((worldY - radius + worldHalfD) / tcy), 0, state.treadH - 1);
      const ty1 = clampInt(Math.floor((worldY + radius + worldHalfD) / tcy), 0, state.treadH - 1);
      for (let ty = ty0; ty <= ty1; ty++) {
        const cwy = -worldHalfD + (ty + 0.5) * tcy;
        const tdy = cwy - worldY;
        const trow = ty * state.treadPackedW;
        for (let tx = tx0; tx <= tx1; tx++) {
          const cwx = -worldHalfW + (tx + 0.5) * tcx;
          const tdx = cwx - worldX;
          if (tdx * tdx + tdy * tdy < tr2) {
            const bIdx = trow + (tx >> 2);
            const mask = ~(3 << ((tx & 3) * 2)) & 0xff;
            const oldB = state.tread[bIdx];
            const newB = oldB & mask;
            if (newB !== oldB) {
              state.tread[bIdx] = newB;
              treadDirty = true;
            }
          }
        }
      }
    }
    if (touched > 0) {
      floodedCells = runBfsWaterFlood(state, ix0, iy0, ix1, iy1, bounds);
      state.craterLog.push({ xy: [worldX, worldY], radius_vox: radius, depth_vox: depth, rim_vox: rim });
    }
  } else {
    // Height sculpt tools: raise, lower, smooth, flatten
    const targetH = isFiniteNum(opts.targetHeight) ? opts.targetHeight : sampleHeightBilinear(state, worldX, worldY);
    const snapHeights = tool === "smooth" ? new Float32Array(heights) : null;
    for (let iy = iy0; iy <= iy1; iy++) {
      const wy = iy * cellSize - worldHalfD;
      const dy = wy - worldY;
      const rowOff = iy * gw;
      for (let ix = ix0; ix <= ix1; ix++) {
        const wx = ix * cellSize - worldHalfW;
        const dx = wx - worldX;
        const rn = Math.sqrt(dx * dx + dy * dy) / radius;
        if (rn >= 1.0) continue;
        const falloff = (1.0 - rn * rn);
        const w = falloff * falloff;
        const idx = rowOff + ix;
        const curH = heights[idx];
        let nh = curH;
        if (tool === "raise") {
          nh = clamp(curH + strength * w, -56.0, 180.0);
        } else if (tool === "lower") {
          nh = clamp(curH - strength * w, -56.0, 180.0);
        } else if (tool === "flatten") {
          const blend = clamp((strength / 10.0) * w, 0.0, 1.0);
          nh = clamp(curH + (targetH - curH) * blend, -56.0, 180.0);
        } else if (tool === "smooth") {
          let sum = 0.0;
          let cnt = 0;
          for (let oy = -1; oy <= 1; oy++) {
            const ny = iy + oy;
            if (ny < 0 || ny >= gd) continue;
            for (let ox = -1; ox <= 1; ox++) {
              const nx = ix + ox;
              if (nx < 0 || nx >= gw) continue;
              sum += snapHeights[ny * gw + nx];
              cnt++;
            }
          }
          const avg = cnt > 0 ? sum / cnt : curH;
          const blend = clamp((strength / 10.0) * w, 0.0, 1.0);
          nh = clamp(curH + (avg - curH) * blend, -56.0, 180.0);
        } else {
          return empty;
        }
        if (nh !== curH) {
          heights[idx] = nh;
          heightWet[idx * 2] = nh;
          // Clear wet=0 whenever ANY height-mutating brush raises a wet cell to >= water_level_z
          if (hasWater && nh >= waterLevelZ && wetMask[idx] !== 0) {
            wetMask[idx] = 0;
            heightWet[idx * 2 + 1] = 0.0;
          }
          if (updateZBoundsForHeight(state, nh)) zBoundsChanged = true;
          expandBounds(bounds, ix, iy);
          touched++;
          heightMutated = true;
        }
      }
    }
    if (heightMutated && (tool === "lower" || tool === "smooth" || tool === "flatten")) {
      floodedCells = runBfsWaterFlood(state, ix0, iy0, ix1, iy1, bounds);
    }
  }

  let pyramidUpdate = null;
  if (heightMutated && bounds.px1 >= bounds.px0 && bounds.py1 >= bounds.py0) {
    state.sculptDirty = true;
    pyramidUpdate = computePyramidL1L2(
      state.heights,
      state.wetMask,
      gw,
      gd,
      waterLevelZ,
      { l1: state.pyrL1, l2: state.pyrL2, l1W: state.l1W, l1H: state.l1H, l2W: state.l2W, l2H: state.l2H },
      bounds
    );
    state.pyrL1 = pyramidUpdate.l1;
    state.pyrL2 = pyramidUpdate.l2;
    state.l1W = pyramidUpdate.l1W;
    state.l1H = pyramidUpdate.l1H;
    state.l2W = pyramidUpdate.l2W;
    state.l2H = pyramidUpdate.l2H;
  }

  return {
    changed: touched > 0 || floodedCells > 0,
    touched,
    breachedWater: floodedCells > 0,
    floodedCells,
    dirtyBounds: bounds.px1 >= bounds.px0 ? bounds : null,
    splatDirty,
    scorchDirty,
    treadDirty,
    zBoundsChanged,
    pyramidUpdate
  };
}

// ==================== TrackBEditorState (CPU Model + 20-Step Undo/Redo) ====================

function cloneJsonList(arr) {
  return arr.map((item) => JSON.parse(JSON.stringify(item)));
}

export class TrackBEditorState {
  constructor() {
    this.loaded = false;
    this.mapData = null;
    this.sourceMapPath = "";
    this.biome = "temperate";
    this.gw = 0;
    this.gd = 0;
    this.splatSize = 0;
    this.cellSize = 8.0;
    this.worldHalfW = 0.0;
    this.worldHalfD = 0.0;
    this.waterLevelZ = 0.0;
    this.zMinVox = -32.0;
    this.zMaxVox = 64.0;
    this.baseZMinVox = -32.0;
    this.baseZMaxVox = 64.0;

    this.baseHeights = null;
    this.baseWetMask = null;
    this.baseSplat = null;
    this.heights = null;
    this.wetMask = null;
    this.heightWet = null;
    this.splat = null;
    this.scorch = null;
    this.fow = null;
    this.treadW = 0;
    this.treadH = 0;
    this.treadPackedW = 0;
    this.tread = null;
    this.pyrL1 = null;
    this.pyrL2 = null;
    this.l1W = 0;
    this.l1H = 0;
    this.l2W = 0;
    this.l2H = 0;

    this.centerX = 0.0;
    this.centerY = 0.0;
    this.yawDeg = 35.0;
    this.pitchDeg = 42.8;
    this.pixelScale = 2.0;
    this.voxelSnapXy = 2.0;
    this.voxelStepZ = 1.5;

    this.sunAzDeg = 315.0;
    this.sunElevDeg = 56.5;
    this.shadowStrength = 0.56;
    this.shadingBands = 5;
    this.hueShiftStrength = 0.34;
    this.animateWater = true;

    this.waterEnhanced = DEFAULT_WATER_ENHANCED;
    this.waterLayersMask = DEFAULT_WATER_LAYERS_MASK;
    this.waterQuantizeLevels = DEFAULT_WATER_QUANTIZE_LEVELS;
    this.causticsStrength = DEFAULT_CAUSTICS_STRENGTH;
    this.rippleStrength = DEFAULT_RIPPLE_STRENGTH;
    this.shoreFoamRings = DEFAULT_SHORE_FOAM_RINGS;
    this.bedRefractionStrength = DEFAULT_BED_REFRACTION_STRENGTH;
    this.waterWaveAmp = DEFAULT_WATER_WAVE_AMP;
    this.wakeTrailBudget = DEFAULT_WAKE_TRAIL_BUDGET;
    this.waterWipeX = 0.0;
    this.demoWakeEnabled = false;
    this._wakeSources = new Map();
    this._wakeTextureAllocated = false;

    this.grassEnhanced = DEFAULT_GRASS_ENHANCED;
    this.grassDensity = DEFAULT_GRASS_DENSITY;
    this.grassBladeHeightPx = DEFAULT_GRASS_BLADE_HEIGHT_PX;
    this.grassBendGain = DEFAULT_GRASS_BEND_GAIN;
    this.windVecXY = [DEFAULT_WIND_VEC_XY[0], DEFAULT_WIND_VEC_XY[1]];
    this.windGustStrength = DEFAULT_WIND_GUST_STRENGTH;
    this.windGustFreq = DEFAULT_WIND_GUST_FREQ;
    this.airTimeSec = 0.0;
    this.animateAirField = true;
    this.rotorDemoEnabled = false;
    this._rotorSources = new Map();
    this._blastRings = [];

    this.useHeightPyramid = true;
    this.fowEnabled = false;
    this.treadEnabled = true;

    this.tool = "orbit";
    this.brushRadius = 22.0;
    this.brushStrength = 3.0;
    this.craterDepth = 10.0;
    this.craterRim = 1.5;
    this.selectedPropId = "grizzly_v2";
    this.selectedPropHeight = 27.0;
    this.selectedPropIndex = -1;
    this.selectedLightIndex = -1;
    this.selectedSearchlightIndex = -1;

    this.props = [];
    this.pointLights = [];
    this.searchlights = [];
    this._searchlightBaseTargets = [];
    this._searchlightLiveTargets = [];
    this.vplLightSteps = DEFAULT_VPL_LIGHT_STEPS;
    this._tacticalWaves = [];
    this._tacticalWaveSeq = 0;
    this._vfxLights = [];
    this.rings = [];
    this.craterLog = [];
    this.sculptDirty = false;

    this.undoStack = [];
    this.redoStack = [];
    this.maxUndo = MAX_UNDO_STEPS;
  }

  _rebuildHeightWetAndZ() {
    const n = this.gw * this.gd;
    if (!this.heightWet || this.heightWet.length !== n * 2) {
      this.heightWet = new Float32Array(n * 2);
    }
    const hasWater = this.waterLevelZ > NO_WATER_Z;
    let hMin = Infinity;
    let hMax = -Infinity;
    for (let i = 0; i < n; i++) {
      const hv = this.heights[i];
      this.heightWet[i * 2] = hv;
      this.heightWet[i * 2 + 1] = this.wetMask[i] !== 0 ? 1.0 : 0.0;
      if (hv < hMin) hMin = hv;
      if (hv > hMax) hMax = hv;
    }
    this.zMinVox = Math.min(hMin - 8.0, hasWater ? this.waterLevelZ - 8.0 : hMin - 8.0);
    this.zMaxVox = Math.max(hMax + 4.0, hasWater ? this.waterLevelZ + 8.0 : hMax + 4.0);
  }

  rebuildPyramidFull() {
    if (!this.loaded) return null;
    const p = computePyramidL1L2(this.heights, this.wetMask, this.gw, this.gd, this.waterLevelZ);
    this.pyrL1 = p.l1;
    this.pyrL2 = p.l2;
    this.l1W = p.l1W;
    this.l1H = p.l1H;
    this.l2W = p.l2W;
    this.l2H = p.l2H;
    return p;
  }

  async loadVsmap(mapData, sourcePath = "") {
    if (!mapData || typeof mapData !== "object" || mapData.schema !== "vsmap/1") {
      throw new Error(`Unsupported map schema: ${mapData?.schema}`);
    }
    const gw = Math.trunc(mapData.grid_w);
    const gd = Math.trunc(mapData.grid_d);
    if (gw < 2 || gd < 2 || gw > 513 || gd > 513) {
      throw new Error(`grid_w/grid_d out of bounds [2..513]: ${gw}x${gd}`);
    }
    const cellQ10 = Math.trunc(mapData.cell_size_q10);
    if (!Number.isFinite(cellQ10) || cellQ10 <= 0) {
      throw new Error(`Invalid cell_size_q10: ${mapData.cell_size_q10}`);
    }
    const splatSize = Math.trunc(mapData.splat_size);
    if (splatSize < 16 || splatSize > 512) {
      throw new Error(`splat_size out of bounds [16..512]: ${splatSize}`);
    }
    const expectedH = gw * gd * 4;
    if (Math.trunc(mapData.heights_q10_bytes) !== expectedH) {
      throw new Error("heights_q10_bytes mismatch");
    }
    const expectedS = splatSize * splatSize * 4;
    if (Math.trunc(mapData.splat_rgba8_bytes) !== expectedS) {
      throw new Error("splat_rgba8_bytes mismatch");
    }

    const heights = await decodeHeightsQ10B64(mapData.heights_q10_i32_zlib_b64, gw, gd);
    const splat = await decodeSplatRgba8B64(mapData.splat_rgba8_zlib_b64, splatSize);

    const biome = normalizeTrackBBiome(mapData.biome, "temperate");
    const preset = BIOME_PRESETS[biome];
    const wlQ10 = isFiniteNum(mapData.water_level_q10)
      ? Math.trunc(mapData.water_level_q10)
      : floatToQ10(preset.water_level_z);
    const waterLevelZ = wlQ10 / Q10_SCALE;
    const hasWater = waterLevelZ > NO_WATER_Z;
    const n = gw * gd;
    const wetMask = new Uint8Array(n);
    for (let i = 0; i < n; i++) {
      wetMask[i] = hasWater && heights[i] < waterLevelZ ? 1 : 0;
    }

    const { treadW, treadH, treadPackedW } = computeTreadDims(gw, gd);

    this.mapData = JSON.parse(JSON.stringify(mapData));
    this.mapData.biome = biome;
    this.sourceMapPath = String(sourcePath || "");
    this.biome = biome;
    this.gw = gw;
    this.gd = gd;
    this.splatSize = splatSize;
    this.cellSize = cellQ10 / Q10_SCALE;
    this.worldHalfW = (gw - 1) * this.cellSize * 0.5;
    this.worldHalfD = (gd - 1) * this.cellSize * 0.5;
    this.waterLevelZ = waterLevelZ;

    this.baseHeights = new Float32Array(heights);
    this.baseWetMask = new Uint8Array(wetMask);
    this.baseSplat = new Uint8Array(splat);
    this.heights = new Float32Array(heights);
    this.wetMask = new Uint8Array(wetMask);
    this.splat = new Uint8Array(splat);
    this.scorch = new Uint8Array(n);
    this.fow = new Uint8Array(n);
    this.fow.fill(255);
    this.treadW = treadW;
    this.treadH = treadH;
    this.treadPackedW = treadPackedW;
    this.tread = new Uint8Array(treadPackedW * treadH);

    this._rebuildHeightWetAndZ();
    this.baseZMinVox = this.zMinVox;
    this.baseZMaxVox = this.zMaxVox;
    this.loaded = true;
    this.rebuildPyramidFull();

    if (mapData.lighting && typeof mapData.lighting === "object") {
      const ld = mapData.lighting;
      if (isFiniteNum(ld.sun_az_deg)) this.sunAzDeg = ld.sun_az_deg;
      if (isFiniteNum(ld.sun_el_deg)) this.sunElevDeg = clamp(ld.sun_el_deg, 5, 89);
      if (isFiniteNum(ld.shadow_strength)) this.shadowStrength = clamp(ld.shadow_strength, 0, 1);
      if (isFiniteNum(ld.shading_bands)) this.shadingBands = clampInt(ld.shading_bands, 0, 8);
      if (isFiniteNum(ld.hue_shift_strength)) this.hueShiftStrength = clamp(ld.hue_shift_strength, 0, 1);
    }

    this.props = [];
    this.pointLights = [];
    this.searchlights = [];
    this._searchlightBaseTargets = [];
    this._searchlightLiveTargets = [];
    this.vplLightSteps = DEFAULT_VPL_LIGHT_STEPS;
    this._tacticalWaves = [];
    this._vfxLights = [];
    this.rings = [];
    this.fowEnabled = false;
    this.craterLog = [];
    this.sculptDirty = false;
    this.selectedPropIndex = -1;
    this.selectedLightIndex = -1;
    this.selectedSearchlightIndex = -1;
    this.undoStack = [];
    this.redoStack = [];
    this.clearWaterWakes(false);
    this.clearAirField();
    return {
      ok: true,
      biome: this.biome,
      gw: this.gw,
      gd: this.gd,
      splatSize: this.splatSize,
      treadW: this.treadW,
      treadH: this.treadH,
      waterLevelZ: this.waterLevelZ
    };
  }

  /**
   * Load directly from raw Float32 heights + Uint8 splat (ideal for Node unit tests).
   */
  loadRaw({
    heights,
    splat = null,
    gw,
    gd,
    splatSize = 64,
    cellSize = 8.0,
    waterLevelZ = 0.0,
    biome = "temperate"
  }) {
    const n = gw * gd;
    if (!heights || heights.length !== n) {
      throw new Error(`heights length mismatch (${heights?.length} vs ${n})`);
    }
    const normBiome = normalizeTrackBBiome(biome, "temperate");
    const sp = splat ? new Uint8Array(splat) : new Uint8Array(splatSize * splatSize * 4);
    if (!splat) {
      for (let i = 0; i < splatSize * splatSize; i++) sp[i * 4] = 255;
    }
    const wetMask = new Uint8Array(n);
    const hasWater = waterLevelZ > NO_WATER_Z;
    for (let i = 0; i < n; i++) wetMask[i] = hasWater && heights[i] < waterLevelZ ? 1 : 0;
    const { treadW, treadH, treadPackedW } = computeTreadDims(gw, gd);

    this.mapData = {
      schema: "vsmap/1",
      name: "raw_test_map",
      biome: normBiome,
      grid_w: gw,
      grid_d: gd,
      cell_size_q10: floatToQ10(cellSize),
      splat_size: splatSize,
      water_level_q10: floatToQ10(waterLevelZ)
    };
    this.biome = normBiome;
    this.gw = gw;
    this.gd = gd;
    this.splatSize = splatSize;
    this.cellSize = cellSize;
    this.worldHalfW = (gw - 1) * cellSize * 0.5;
    this.worldHalfD = (gd - 1) * cellSize * 0.5;
    this.waterLevelZ = waterLevelZ;

    this.baseHeights = new Float32Array(heights);
    this.baseWetMask = new Uint8Array(wetMask);
    this.baseSplat = new Uint8Array(sp);
    this.heights = new Float32Array(heights);
    this.wetMask = new Uint8Array(wetMask);
    this.splat = new Uint8Array(sp);
    this.scorch = new Uint8Array(n);
    this.fow = new Uint8Array(n);
    this.fow.fill(255);
    this.treadW = treadW;
    this.treadH = treadH;
    this.treadPackedW = treadPackedW;
    this.tread = new Uint8Array(treadPackedW * treadH);

    this._rebuildHeightWetAndZ();
    this.baseZMinVox = this.zMinVox;
    this.baseZMaxVox = this.zMaxVox;
    this.loaded = true;
    this.rebuildPyramidFull();
    this.craterLog = [];
    this.sculptDirty = false;
    this.undoStack = [];
    this.redoStack = [];
    this.clearSearchlights();
    this.clearTacticalWaves();
    this.vplLightSteps = DEFAULT_VPL_LIGHT_STEPS;
    this.clearAirField();
  }

  _captureSnapshot() {
    return {
      heights: new Float32Array(this.heights),
      wetMask: new Uint8Array(this.wetMask),
      splat: new Uint8Array(this.splat),
      scorch: new Uint8Array(this.scorch),
      tread: new Uint8Array(this.tread),
      props: cloneJsonList(this.props),
      pointLights: cloneJsonList(this.pointLights),
      searchlights: cloneJsonList(this.searchlights),
      searchlightBaseTargets: this._searchlightBaseTargets.map((t) => [t[0], t[1]]),
      searchlightLiveTargets: this._searchlightLiveTargets.map((t) => [t[0], t[1]]),
      rings: cloneJsonList(this.rings),
      craterLog: cloneJsonList(this.craterLog),
      sculptDirty: this.sculptDirty
    };
  }

  _restoreSnapshot(snap) {
    this.heights = new Float32Array(snap.heights);
    this.wetMask = new Uint8Array(snap.wetMask);
    this.splat = new Uint8Array(snap.splat);
    this.scorch = new Uint8Array(snap.scorch);
    this.tread = new Uint8Array(snap.tread);
    this.props = cloneJsonList(snap.props);
    this.pointLights = cloneJsonList(snap.pointLights);
    this.searchlights = cloneJsonList(snap.searchlights || []);
    this._searchlightBaseTargets = (snap.searchlightBaseTargets || []).map((t) => [t[0], t[1]]);
    this._searchlightLiveTargets = (snap.searchlightLiveTargets || []).map((t) => [t[0], t[1]]);
    if (this.selectedSearchlightIndex >= this.searchlights.length) {
      this.selectedSearchlightIndex = this.searchlights.length - 1;
    }
    this.rings = cloneJsonList(snap.rings);
    this.craterLog = cloneJsonList(snap.craterLog);
    this.sculptDirty = Boolean(snap.sculptDirty);
    this._rebuildHeightWetAndZ();
    this.rebuildPyramidFull();
  }

  pushUndo() {
    if (!this.loaded) return;
    this.undoStack.push(this._captureSnapshot());
    if (this.undoStack.length > this.maxUndo) {
      this.undoStack.shift();
    }
    this.redoStack.length = 0;
  }

  undo() {
    if (!this.loaded || this.undoStack.length === 0) return { ok: false };
    this.redoStack.push(this._captureSnapshot());
    const snap = this.undoStack.pop();
    this._restoreSnapshot(snap);
    return { ok: true, undoDepth: this.undoStack.length, redoDepth: this.redoStack.length };
  }

  redo() {
    if (!this.loaded || this.redoStack.length === 0) return { ok: false };
    this.undoStack.push(this._captureSnapshot());
    const snap = this.redoStack.pop();
    this._restoreSnapshot(snap);
    return { ok: true, undoDepth: this.undoStack.length, redoDepth: this.redoStack.length };
  }

  resetToBaseHeights() {
    if (!this.loaded || !this.baseHeights) return;
    this.heights = new Float32Array(this.baseHeights);
    this.wetMask = new Uint8Array(this.baseWetMask);
    this.splat = new Uint8Array(this.baseSplat);
    this.scorch.fill(0);
    this.tread.fill(0);
    this.craterLog = [];
    this.sculptDirty = false;
    this._rebuildHeightWetAndZ();
    this.rebuildPyramidFull();
    this.clearAirField();
  }

  replayCraters(craters) {
    if (!this.loaded) return;
    this.resetToBaseHeights();
    if (!Array.isArray(craters)) return;
    for (let i = 0; i < Math.min(craters.length, MAX_CRATERS); i++) {
      const c = validateCraterEntry(craters[i]);
      if (!c.ok) continue;
      applySculptBrush(this, "crater", c.value.xy[0], c.value.xy[1], {
        radiusVox: c.value.radius_vox,
        depthVox: c.value.depth_vox,
        rimVox: c.value.rim_vox
      });
    }
    this.sculptDirty = false;
  }

  sampleHeight(wx, wy) {
    return sampleHeightBilinear(this, wx, wy);
  }

  isFlooded(wx, wy) {
    if (!this.loaded || !(this.waterLevelZ > NO_WATER_Z)) return false;
    const ix = clampInt(Math.round((wx + this.worldHalfW) / this.cellSize), 0, this.gw - 1);
    const iy = clampInt(Math.round((wy + this.worldHalfD) / this.cellSize), 0, this.gd - 1);
    const idx = iy * this.gw + ix;
    return this.wetMask[idx] !== 0 && this.heights[idx] < this.waterLevelZ;
  }

  setBiome(biome) {
    this.biome = normalizeTrackBBiome(biome, this.biome);
    if (this.mapData) this.mapData.biome = this.biome;
  }

  setFowEnabled(enabled) {
    this.fowEnabled = Boolean(enabled);
  }

  // ---- v1.7.0 C2: Unified Searchlights, Tactical Waves & VPL ----

  _nextSearchlightId() {
    const used = new Set(this.searchlights.map((s) => s.id));
    for (let i = 0; i < 64; i++) {
      const cand = `sl_${i}`;
      if (!used.has(cand)) return cand;
    }
    return `sl_${Date.now()}`;
  }

  getLiveSearchlightTarget(idx) {
    if (idx < 0 || idx >= this.searchlights.length) return [0, 0];
    const live = this._searchlightLiveTargets[idx];
    if (Array.isArray(live) && live.length === 2) return [live[0], live[1]];
    const tgt = this.searchlights[idx].target_xy;
    return [tgt[0], tgt[1]];
  }

  setSearchlights(list) {
    const chk = validateSearchlights(list);
    if (!chk.ok) return chk;
    this.searchlights = chk.value;
    this._searchlightBaseTargets = chk.value.map((s) => [s.target_xy[0], s.target_xy[1]]);
    this._searchlightLiveTargets = chk.value.map((s) => [s.target_xy[0], s.target_xy[1]]);
    if (this.searchlights.length === 0) {
      this.selectedSearchlightIndex = -1;
    } else if (this.selectedSearchlightIndex < 0 || this.selectedSearchlightIndex >= this.searchlights.length) {
      this.selectedSearchlightIndex = 0;
    }
    return { ok: true, value: cloneJsonList(this.searchlights) };
  }

  addSearchlight(spec = {}) {
    if (this.searchlights.length >= MAX_SEARCHLIGHTS) {
      return { ok: false, error: `Maximum ${MAX_SEARCHLIGHTS} searchlights reached.` };
    }
    const baseOrig = Array.isArray(spec.origin_vox) && spec.origin_vox.length === 3
      ? spec.origin_vox
      : [Number(this.centerX.toFixed(2)), Number(this.centerY.toFixed(2)), Number(((this.loaded ? this.sampleHeight(this.centerX, this.centerY) : 0.0) + 24.0).toFixed(2))];
    const baseTgt = Array.isArray(spec.target_xy) && spec.target_xy.length === 2
      ? spec.target_xy
      : [Number((baseOrig[0] + 64.0).toFixed(2)), Number(baseOrig[1].toFixed(2))];
    const candidate = {
      id: typeof spec.id === "string" && spec.id ? spec.id : this._nextSearchlightId(),
      origin_vox: [baseOrig[0], baseOrig[1], baseOrig[2]],
      target_xy: [baseTgt[0], baseTgt[1]],
      cone_rad: spec.cone_rad ?? 0.35,
      range_vox: spec.range_vox ?? 160.0,
      color: Array.isArray(spec.color) ? spec.color.slice() : [1.0, 0.96, 0.78],
      intensity: spec.intensity ?? 1.25,
      behavior_mode: spec.behavior_mode ?? 0,
      sweep_amp_rad: spec.sweep_amp_rad ?? 0.45,
      sweep_speed: spec.sweep_speed ?? 1.1,
      orbit_radius_vox: spec.orbit_radius_vox ?? 0.0,
      phase: spec.phase ?? 0.0
    };
    const chk = validateSearchlightEntry(candidate);
    if (!chk.ok) return chk;
    this.searchlights.push(chk.value);
    this._searchlightBaseTargets.push([chk.value.target_xy[0], chk.value.target_xy[1]]);
    this._searchlightLiveTargets.push([chk.value.target_xy[0], chk.value.target_xy[1]]);
    this.selectedSearchlightIndex = this.searchlights.length - 1;
    return { ok: true, index: this.selectedSearchlightIndex, entry: JSON.parse(JSON.stringify(chk.value)) };
  }

  updateSearchlight(idx, patch = {}) {
    if (idx < 0 || idx >= this.searchlights.length) {
      return { ok: false, error: "searchlight index out of bounds" };
    }
    if (!patch || typeof patch !== "object" || Array.isArray(patch)) {
      return { ok: false, error: "searchlight patch must be an object" };
    }
    const merged = { ...this.searchlights[idx], ...patch };
    const chk = validateSearchlightEntry(merged);
    if (!chk.ok) return chk;
    this.searchlights[idx] = chk.value;
    if (patch.target_xy !== undefined || chk.value.behavior_mode === 0 || chk.value.behavior_mode === 3) {
      this._searchlightBaseTargets[idx] = [chk.value.target_xy[0], chk.value.target_xy[1]];
      this._searchlightLiveTargets[idx] = [chk.value.target_xy[0], chk.value.target_xy[1]];
    }
    return { ok: true, entry: JSON.parse(JSON.stringify(chk.value)) };
  }

  removeSearchlight(idx) {
    if (idx < 0 || idx >= this.searchlights.length) return false;
    this.searchlights.splice(idx, 1);
    this._searchlightBaseTargets.splice(idx, 1);
    this._searchlightLiveTargets.splice(idx, 1);
    if (this.searchlights.length === 0) {
      this.selectedSearchlightIndex = -1;
    } else if (this.selectedSearchlightIndex >= this.searchlights.length) {
      this.selectedSearchlightIndex = this.searchlights.length - 1;
    } else if (this.selectedSearchlightIndex > idx) {
      this.selectedSearchlightIndex -= 1;
    }
    return true;
  }

  clearSearchlights() {
    this.searchlights = [];
    this._searchlightBaseTargets = [];
    this._searchlightLiveTargets = [];
    this.selectedSearchlightIndex = -1;
  }

  stepSearchlights(dt) {
    if (this.searchlights.length === 0 || !isFiniteNum(dt) || dt <= 0.0) return false;
    const safeDt = clamp(dt, 0.0, 0.25);
    const TAU = Math.PI * 2.0;
    let moved = false;
    for (let i = 0; i < this.searchlights.length; i++) {
      const entry = this.searchlights[i];
      const bmode = entry.behavior_mode;
      if (bmode !== 1 && bmode !== 2) continue;
      let ph = entry.phase + entry.sweep_speed * safeDt;
      if (Math.abs(ph) > TAU * 4.0) ph %= TAU;
      entry.phase = ph;
      const ox = entry.origin_vox[0];
      const oy = entry.origin_vox[1];
      const baseT = this._searchlightBaseTargets[i] || entry.target_xy;
      if (bmode === 1) {
        const dx = baseT[0] - ox;
        const dy = baseT[1] - oy;
        const rlen = Math.hypot(dx, dy);
        if (rlen > 1e-4) {
          const ang = Math.atan2(dy, dx) + Math.sin(ph) * entry.sweep_amp_rad;
          this._searchlightLiveTargets[i] = [ox + Math.cos(ang) * rlen, oy + Math.sin(ang) * rlen];
          moved = true;
        }
      } else if (bmode === 2) {
        const orbitR = entry.orbit_radius_vox > 0.001
          ? entry.orbit_radius_vox
          : Math.max(16.0, Math.hypot(baseT[0] - ox, baseT[1] - oy) * 0.45);
        this._searchlightLiveTargets[i] = [baseT[0] + Math.cos(ph) * orbitR, baseT[1] + Math.sin(ph) * orbitR];
        moved = true;
      }
    }
    return moved;
  }

  setVplLightSteps(steps) {
    if (!isFiniteNum(steps)) return this.vplLightSteps;
    this.vplLightSteps = clampInt(Math.round(steps), 0, MAX_VPL_LIGHT_STEPS);
    return this.vplLightSteps;
  }

  triggerSonicWave(originXY, dirXY, opts = {}) {
    if (!Array.isArray(originXY) || originXY.length < 2 || !Array.isArray(dirXY) || dirXY.length < 2) return "";
    const ox = originXY[0], oy = originXY[1], dx = dirXY[0], dy = dirXY[1];
    const speed = opts.speed_vox_s ?? 140.0;
    const maxRange = opts.max_range_vox ?? 180.0;
    const halfWidth = opts.half_width_vox ?? 14.0;
    const refractAmp = opts.refract_amp_vox ?? 5.0;
    const col = Array.isArray(opts.color) && opts.color.length >= 3
      ? [clamp(opts.color[0], 0, 1), clamp(opts.color[1], 0, 1), clamp(opts.color[2], 0, 1), clamp(opts.color[3] ?? 1.0, 0, 1)]
      : [0.55, 0.92, 1.0, 1.0];
    if (![ox, oy, dx, dy, speed, maxRange, halfWidth, refractAmp].every(isFiniteNum)) return "";
    const dlen = Math.hypot(dx, dy);
    if (speed <= 0.0 || maxRange <= 0.0 || dlen <= 1e-4) return "";
    if (this._tacticalWaves.length >= MAX_TACTICAL_WAVES) this._tacticalWaves.shift();
    this._tacticalWaveSeq += 1;
    const wid = `wave_sonic_${this._tacticalWaveSeq}`;
    this._tacticalWaves.push({
      id: wid,
      kind: TACTICAL_WAVE_SONIC,
      origin_xy: [ox, oy],
      dir_xy: [dx / dlen, dy / dlen],
      dist_vox: 0.0,
      speed_vox_s: speed,
      max_range_vox: maxRange,
      half_width_vox: Math.max(2.0, halfWidth),
      refract_amp_vox: Math.max(0.0, refractAmp),
      color: col
    });
    return wid;
  }

  triggerLaserBeam(originXY, endXY, opts = {}) {
    if (!Array.isArray(originXY) || originXY.length < 2 || !Array.isArray(endXY) || endXY.length < 2) return "";
    const p0x = originXY[0], p0y = originXY[1], p1x = endXY[0], p1y = endXY[1];
    const duration = opts.duration_s ?? 0.35;
    const coreW = opts.core_w ?? 1.8;
    const haloW = opts.halo_w ?? 5.5;
    const col = Array.isArray(opts.color) && opts.color.length >= 3
      ? [clamp(opts.color[0], 0, 1), clamp(opts.color[1], 0, 1), clamp(opts.color[2], 0, 1), clamp(opts.color[3] ?? 1.0, 0, 1)]
      : [1.0, 0.22, 0.18, 1.0];
    if (![p0x, p0y, p1x, p1y, duration, coreW, haloW].every(isFiniteNum)) return "";
    if (duration <= 0.0 || coreW <= 0.0) return "";
    if (this._tacticalWaves.length >= MAX_TACTICAL_WAVES) this._tacticalWaves.shift();
    this._tacticalWaveSeq += 1;
    const wid = `wave_laser_${this._tacticalWaveSeq}`;
    const effCore = Math.max(0.25, coreW);
    this._tacticalWaves.push({
      id: wid,
      kind: TACTICAL_WAVE_LASER,
      p0_xy: [p0x, p0y],
      p1_xy: [p1x, p1y],
      age_s: 0.0,
      duration_s: duration,
      core_w: effCore,
      halo_w: Math.max(effCore + 0.5, haloW),
      color: col
    });
    return wid;
  }

  stepTacticalWaves(dt) {
    if (this._tacticalWaves.length === 0 || !isFiniteNum(dt) || dt <= 0.0) return false;
    const safeDt = clamp(dt, 0.0, 0.25);
    const kept = [];
    for (let i = 0; i < this._tacticalWaves.length; i++) {
      const w = this._tacticalWaves[i];
      if (w.kind === TACTICAL_WAVE_SONIC) {
        const nd = w.dist_vox + w.speed_vox_s * safeDt;
        if (nd < w.max_range_vox) {
          w.dist_vox = nd;
          kept.push(w);
        }
      } else {
        const na = w.age_s + safeDt;
        if (na < w.duration_s) {
          w.age_s = na;
          kept.push(w);
        }
      }
    }
    this._tacticalWaves = kept;
    return true;
  }

  clearTacticalWaves() {
    this._tacticalWaves = [];
  }

  clearFow(val = 0) {
    if (!this.loaded || !this.fow) return;
    this.fow.fill(clampInt(val, 0, 255));
  }

  revealFowCircle(wx, wy, rad, val = 255) {
    if (!this.loaded || !this.fow || !isFiniteNum(wx) || !isFiniteNum(wy) || !isFiniteNum(rad) || rad <= 0) return;
    const v = clampInt(val, 0, 255);
    const ix0 = clampInt(Math.floor((wx - rad + this.worldHalfW) / this.cellSize), 0, this.gw - 1);
    const ix1 = clampInt(Math.ceil((wx + rad + this.worldHalfW) / this.cellSize), 0, this.gw - 1);
    const iy0 = clampInt(Math.floor((wy - rad + this.worldHalfD) / this.cellSize), 0, this.gd - 1);
    const iy1 = clampInt(Math.ceil((wy + rad + this.worldHalfD) / this.cellSize), 0, this.gd - 1);
    const r2 = rad * rad;
    for (let iy = iy0; iy <= iy1; iy++) {
      const dy = iy * this.cellSize - this.worldHalfD - wy;
      const rowOff = iy * this.gw;
      for (let ix = ix0; ix <= ix1; ix++) {
        const dx = ix * this.cellSize - this.worldHalfW - wx;
        if (dx * dx + dy * dy <= r2 && v > this.fow[rowOff + ix]) {
          this.fow[rowOff + ix] = v;
        }
      }
    }
  }

  stampTreadMark(wx, wy, radiusVox = 3.0, strength = 0.75) {
    if (!this.loaded || !this.tread || !isFiniteNum(wx) || !isFiniteNum(wy) || radiusVox <= 0 || strength <= 0) return false;
    const lvl = clampInt(Math.round(clamp(strength, 0, 1) * 3.0), 0, 3);
    if (lvl <= 0) return false;
    const mapW = Math.max(1, this.gw - 1) * this.cellSize;
    const mapD = Math.max(1, this.gd - 1) * this.cellSize;
    const tcx = Math.max(1e-4, mapW / this.treadW);
    const tcy = Math.max(1e-4, mapD / this.treadH);
    const setMax = (tx, ty) => {
      const shift = (tx & 3) * 2;
      const bIdx = ty * this.treadPackedW + (tx >> 2);
      const cur = this.tread[bIdx];
      const oldL = (cur >> shift) & 3;
      if (lvl > oldL) {
        this.tread[bIdx] = (cur & ~(3 << shift)) | (lvl << shift);
        return true;
      }
      return false;
    };
    let changed = false;
    if (wx >= -this.worldHalfW && wx <= this.worldHalfW && wy >= -this.worldHalfD && wy <= this.worldHalfD) {
      const ctx = clampInt(Math.floor((wx + this.worldHalfW) / tcx), 0, this.treadW - 1);
      const cty = clampInt(Math.floor((wy + this.worldHalfD) / tcy), 0, this.treadH - 1);
      if (setMax(ctx, cty)) changed = true;
    }
    const r2 = radiusVox * radiusVox;
    const tx0 = clampInt(Math.floor((wx - radiusVox + this.worldHalfW) / tcx), 0, this.treadW - 1);
    const tx1 = clampInt(Math.floor((wx + radiusVox + this.worldHalfW) / tcx), 0, this.treadW - 1);
    const ty0 = clampInt(Math.floor((wy - radiusVox + this.worldHalfD) / tcy), 0, this.treadH - 1);
    const ty1 = clampInt(Math.floor((wy + radiusVox + this.worldHalfD) / tcy), 0, this.treadH - 1);
    for (let ty = ty0; ty <= ty1; ty++) {
      const dy = -this.worldHalfD + (ty + 0.5) * tcy - wy;
      for (let tx = tx0; tx <= tx1; tx++) {
        const dx = -this.worldHalfW + (tx + 0.5) * tcx - wx;
        if (dx * dx + dy * dy <= r2 && setMax(tx, ty)) changed = true;
      }
    }
    return changed;
  }

  resetWaterDefaults() {
    this.waterEnhanced = DEFAULT_WATER_ENHANCED;
    this.waterLayersMask = DEFAULT_WATER_LAYERS_MASK;
    this.waterQuantizeLevels = DEFAULT_WATER_QUANTIZE_LEVELS;
    this.causticsStrength = DEFAULT_CAUSTICS_STRENGTH;
    this.rippleStrength = DEFAULT_RIPPLE_STRENGTH;
    this.shoreFoamRings = DEFAULT_SHORE_FOAM_RINGS;
    this.bedRefractionStrength = DEFAULT_BED_REFRACTION_STRENGTH;
    this.waterWaveAmp = DEFAULT_WATER_WAVE_AMP;
    this.wakeTrailBudget = DEFAULT_WAKE_TRAIL_BUDGET;
  }

  isWaterDefault() {
    return (
      this.waterEnhanced === DEFAULT_WATER_ENHANCED &&
      this.waterLayersMask === DEFAULT_WATER_LAYERS_MASK &&
      Math.abs(this.waterQuantizeLevels - DEFAULT_WATER_QUANTIZE_LEVELS) < 1e-6 &&
      Math.abs(this.causticsStrength - DEFAULT_CAUSTICS_STRENGTH) < 1e-6 &&
      Math.abs(this.rippleStrength - DEFAULT_RIPPLE_STRENGTH) < 1e-6 &&
      Math.abs(this.shoreFoamRings - DEFAULT_SHORE_FOAM_RINGS) < 1e-6 &&
      Math.abs(this.bedRefractionStrength - DEFAULT_BED_REFRACTION_STRENGTH) < 1e-6 &&
      Math.abs(this.waterWaveAmp - DEFAULT_WATER_WAVE_AMP) < 1e-6 &&
      this.wakeTrailBudget === DEFAULT_WAKE_TRAIL_BUDGET
    );
  }

  getWaterStateDict() {
    return {
      enhanced: Boolean(this.waterEnhanced),
      layers_mask: clampInt(this.waterLayersMask, 0, 63),
      quantize_levels: clamp(this.waterQuantizeLevels, 0.0, 16.0),
      caustics_strength: clamp(this.causticsStrength, 0.0, 1.0),
      ripple_strength: clamp(this.rippleStrength, 0.0, 1.0),
      shore_foam_rings: clamp(this.shoreFoamRings, 0.0, 6.0),
      bed_refraction_strength: clamp(this.bedRefractionStrength, 0.0, 1.0),
      wave_amp: clamp(this.waterWaveAmp, 0.0, 3.0),
      trail_budget: clampInt(this.wakeTrailBudget, 20, 128)
    };
  }

  applyWaterStateDict(w) {
    this.waterEnhanced = Boolean(w.enhanced);
    this.waterLayersMask = clampInt(w.layers_mask, 0, 63);
    this.waterQuantizeLevels = clamp(w.quantize_levels, 0.0, 16.0);
    this.causticsStrength = clamp(w.caustics_strength, 0.0, 1.0);
    this.rippleStrength = clamp(w.ripple_strength, 0.0, 1.0);
    this.shoreFoamRings = clamp(w.shore_foam_rings, 0.0, 6.0);
    this.bedRefractionStrength = clamp(w.bed_refraction_strength, 0.0, 1.0);
    this.waterWaveAmp = clamp(w.wave_amp, 0.0, 3.0);
    this.wakeTrailBudget = clampInt(w.trail_budget, 20, 128);
  }

  // ---- v1.6.5 F3: Zero-VRAM Unified Air Force Field & Interactive Grass ----

  resetFoliageDefaults() {
    this.grassEnhanced = DEFAULT_GRASS_ENHANCED;
    this.grassDensity = DEFAULT_GRASS_DENSITY;
    this.grassBladeHeightPx = DEFAULT_GRASS_BLADE_HEIGHT_PX;
    this.grassBendGain = DEFAULT_GRASS_BEND_GAIN;
    this.windVecXY = [DEFAULT_WIND_VEC_XY[0], DEFAULT_WIND_VEC_XY[1]];
    this.windGustStrength = DEFAULT_WIND_GUST_STRENGTH;
    this.windGustFreq = DEFAULT_WIND_GUST_FREQ;
  }

  isFoliageDefault() {
    const wx = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[0]) ? this.windVecXY[0] : 0.0;
    const wy = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[1]) ? this.windVecXY[1] : 0.0;
    return (
      Boolean(this.grassEnhanced) === DEFAULT_GRASS_ENHANCED &&
      Math.abs(this.grassDensity - DEFAULT_GRASS_DENSITY) < 1e-6 &&
      Math.abs(this.grassBladeHeightPx - DEFAULT_GRASS_BLADE_HEIGHT_PX) < 1e-6 &&
      Math.abs(this.grassBendGain - DEFAULT_GRASS_BEND_GAIN) < 1e-6 &&
      Math.abs(wx - DEFAULT_WIND_VEC_XY[0]) < 1e-6 &&
      Math.abs(wy - DEFAULT_WIND_VEC_XY[1]) < 1e-6 &&
      Math.abs(this.windGustStrength - DEFAULT_WIND_GUST_STRENGTH) < 1e-6 &&
      Math.abs(this.windGustFreq - DEFAULT_WIND_GUST_FREQ) < 1e-6
    );
  }

  getFoliageStateDict() {
    const wx = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[0]) ? this.windVecXY[0] : 0.0;
    const wy = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[1]) ? this.windVecXY[1] : 0.0;
    return {
      grass_enhanced: Boolean(this.grassEnhanced),
      grass_density: clamp(isFiniteNum(this.grassDensity) ? this.grassDensity : DEFAULT_GRASS_DENSITY, 0.0, 1.0),
      grass_blade_height_px: clamp(isFiniteNum(this.grassBladeHeightPx) ? this.grassBladeHeightPx : DEFAULT_GRASS_BLADE_HEIGHT_PX, 1.0, 6.0),
      grass_bend_gain: clamp(isFiniteNum(this.grassBendGain) ? this.grassBendGain : DEFAULT_GRASS_BEND_GAIN, 0.0, 3.0),
      wind_vec_xy: [clamp(wx, -12.0, 12.0), clamp(wy, -12.0, 12.0)],
      wind_gust_strength: clamp(isFiniteNum(this.windGustStrength) ? this.windGustStrength : DEFAULT_WIND_GUST_STRENGTH, 0.0, 3.0),
      wind_gust_freq: clamp(isFiniteNum(this.windGustFreq) ? this.windGustFreq : DEFAULT_WIND_GUST_FREQ, 0.05, 4.0)
    };
  }

  applyFoliageStateDict(f) {
    this.grassEnhanced = Boolean(f.grass_enhanced);
    this.grassDensity = clamp(f.grass_density, 0.0, 1.0);
    this.grassBladeHeightPx = clamp(f.grass_blade_height_px, 1.0, 6.0);
    this.grassBendGain = clamp(f.grass_bend_gain, 0.0, 3.0);
    this.windVecXY = [clamp(f.wind_vec_xy[0], -12.0, 12.0), clamp(f.wind_vec_xy[1], -12.0, 12.0)];
    this.windGustStrength = clamp(f.wind_gust_strength, 0.0, 3.0);
    this.windGustFreq = clamp(f.wind_gust_freq, 0.05, 4.0);
  }

  getRankedRotorSources() {
    const ranked = [];
    for (const src of this._rotorSources.values()) {
      const effStrength = Math.max(0.0, src.strength) * computeRotorGroundEffect(src.altVox, src.geHeightVox);
      ranked.push({ id: src.id, effStrength, src });
    }
    ranked.sort((a, b) => {
      if (a.effStrength !== b.effStrength) return b.effStrength - a.effStrength;
      if (a.id < b.id) return -1;
      if (a.id > b.id) return 1;
      return 0;
    });
    return ranked.slice(0, AIR_MAX_ROTORS).map((item) => item.src);
  }

  registerRotorDownwashSource(id, worldXY, altVox, strength, radiusVox = 42.0, geHeightVox = 28.0, flutterAmp = 0.22) {
    const cleanId = String(id ?? "").trim();
    if (!cleanId) return false;
    if (
      !Array.isArray(worldXY) ||
      worldXY.length < 2 ||
      !isFiniteNum(worldXY[0]) ||
      !isFiniteNum(worldXY[1]) ||
      !isFiniteNum(altVox) ||
      !isFiniteNum(strength) ||
      !isFiniteNum(radiusVox) ||
      !isFiniteNum(geHeightVox) ||
      !isFiniteNum(flutterAmp)
    ) {
      return false;
    }
    this._rotorSources.set(cleanId, {
      id: cleanId,
      worldXY: [worldXY[0], worldXY[1]],
      altVox: Math.max(0.0, altVox),
      strength: Math.max(0.0, strength),
      radiusVox: Math.max(1.0, radiusVox),
      geHeightVox: Math.max(0.5, geHeightVox),
      phaseOff: deterministicPhaseFromId(cleanId),
      flutterAmp: clamp(flutterAmp, 0.0, 1.0)
    });
    return true;
  }

  registerBrushPartingSource(id, worldX, worldY, radiusVox = 10.0, strength = 2.4) {
    return this.registerRotorDownwashSource(id, [worldX, worldY], 0.0, strength, radiusVox, 28.0, 0.0);
  }

  unregisterRotorDownwashSource(id) {
    const cleanId = String(id ?? "").trim();
    return this._rotorSources.delete(cleanId);
  }

  triggerBlastShockwave(worldXY, power = 4.0, speedVoxS = 95.0, ringWidthVox = 14.0, decayRate = 1.65) {
    if (
      !Array.isArray(worldXY) ||
      worldXY.length < 2 ||
      !isFiniteNum(worldXY[0]) ||
      !isFiniteNum(worldXY[1]) ||
      !isFiniteNum(power) ||
      !isFiniteNum(speedVoxS) ||
      !isFiniteNum(ringWidthVox) ||
      !isFiniteNum(decayRate)
    ) {
      return false;
    }
    if (power <= 0.0) return false;
    if (this._blastRings.length >= AIR_MAX_BLASTS) {
      this._blastRings.shift();
    }
    this._blastRings.push({
      worldXY: [worldXY[0], worldXY[1]],
      ageSec: 0.0,
      power,
      speedVoxS: Math.max(1.0, speedVoxS),
      ringWidthVox: Math.max(1.0, ringWidthVox),
      decayRate: Math.max(0.0, decayRate)
    });
    return true;
  }

  playVfxTree(specOrPreset, worldXY) {
    const res = compileVfxTree(specOrPreset);
    if (!res.ok || !res.compiled) {
      return {
        ok: false,
        report: res.report,
        triggered_shockwaves: 0,
        triggered_lights: 0,
        act_summary: { hit_count: 0, peak_kick_px: 0, duration_s: 0 }
      };
    }
    if (
      !Array.isArray(worldXY) ||
      worldXY.length < 2 ||
      !isFiniteNum(worldXY[0]) ||
      !isFiniteNum(worldXY[1]) ||
      Math.abs(worldXY[0]) > MAX_WORLD_COORD ||
      Math.abs(worldXY[1]) > MAX_WORLD_COORD
    ) {
      res.report.ok = false;
      res.report.errors = res.report.errors.concat(["worldXY must be a finite [x, y] pair within [-8192..8192]"]);
      return {
        ok: false,
        report: res.report,
        triggered_shockwaves: 0,
        triggered_lights: 0,
        act_summary: { hit_count: 0, peak_kick_px: 0, duration_s: 0 }
      };
    }

    const wx = worldXY[0];
    const wy = worldXY[1];
    const hz = this.loaded ? this.sampleHeight(wx, wy) : 0.0;
    const nodes = res.compiled.nodes || [];
    const act = res.compiled.act && typeof res.compiled.act === "object" ? res.compiled.act : null;
    const hits = act && Array.isArray(act.hits) ? act.hits : [];
    const actEndS = act
      ? Math.max(
          0.0,
          (isFiniteNum(act.release_s) ? act.release_s : 0.0) +
            (isFiniteNum(act.recovery_s) ? act.recovery_s : 0.0),
          ...hits.map((h) => (h && isFiniteNum(h.t_s) ? h.t_s : 0.0))
        )
      : 0.0;
    let peakKickPx = 0.0;
    for (let i = 0; i < hits.length; i++) {
      const k = hits[i] && isFiniteNum(hits[i].kick_px) ? hits[i].kick_px : 0.0;
      if (k > peakKickPx) peakKickPx = k;
    }
    const rawDurS = Number(res.compiled.budget?.duration_s || 0);
    const actSummary = {
      hit_count: act ? hits.length : 0,
      peak_kick_px: act ? peakKickPx : 0,
      duration_s: Number.isFinite(rawDurS) ? rawDurS : 0
    };
    let triggeredShockwaves = 0;
    let triggeredLights = 0;

    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (!node || typeof node !== "object") continue;
      const radiusPx = isFiniteNum(node.radius_px) ? node.radius_px : 12.0;
      if (node.kind === "shockwave") {
        const fired = this.triggerBlastShockwave(
          [wx, wy],
          Math.max(1.5, radiusPx * 0.12),
          Math.max(45.0, radiusPx * 3.8),
          Math.max(6.0, radiusPx * 0.45),
          1.65
        );
        if (fired) triggeredShockwaves += 1;
      } else if (node.kind === "light_pulse") {
        const hex = Array.isArray(node.ramp) && typeof node.ramp[0] === "string"
          ? node.ramp[0].replace(/^#/, "")
          : "fee761";
        const r = parseInt(hex.slice(0, 2), 16) / 255.0;
        const g = parseInt(hex.slice(2, 4), 16) / 255.0;
        const b = parseInt(hex.slice(4, 6), 16) / 255.0;
        const env = node.envelope || {};
        const rawDissS = Number(env.dissipate_s || 0.2);
        const dissS = Number.isFinite(rawDissS) ? rawDissS : 0.2;
        const durS = Math.min(10.0, Math.max(0.05, Math.max(dissS, actEndS)));
        const light = {
          pos_vs: [wx, wy, clamp(hz + 10.0, -MAX_Z_COORD, MAX_Z_COORD)],
          radius_vox: Math.min(MAX_POINT_LIGHT_RADIUS_VOX, Math.max(8.0, radiusPx * 1.4)),
          color: [clamp(Number.isFinite(r) ? r : 1.0, 0.0, 1.0), clamp(Number.isFinite(g) ? g : 0.9, 0.0, 1.0), clamp(Number.isFinite(b) ? b : 0.4, 0.0, 1.0)],
          intensity: Math.min(MAX_POINT_LIGHT_INTENSITY, 1.65)
        };
        if (this.pointLights.length >= MAX_POINT_LIGHTS) {
          this.pointLights.shift();
        }
        this.pointLights.push(light);
        if (Array.isArray(this._vfxLights)) {
          this._vfxLights.push({ light, ttl: durS });
        }
        triggeredLights += 1;
      }
    }

    return {
      ok: true,
      report: res.report,
      triggered_shockwaves: triggeredShockwaves,
      triggered_lights: triggeredLights,
      act_summary: actSummary
    };
  }

  stepAirField(dt) {
    const safeDt = isFiniteNum(dt) ? clamp(dt, 0.0, 0.25) : 0.0;
    if (this.animateAirField) {
      this.airTimeSec += safeDt;
    }
    if (this._blastRings.length > 0) {
      const kept = [];
      for (let i = 0; i < this._blastRings.length; i++) {
        const b = this._blastRings[i];
        const newAge = b.ageSec + safeDt;
        const decay = Math.max(0.0, b.decayRate);
        if (newAge <= AIR_BLAST_MAX_AGE_SEC && Math.exp(-newAge * decay) >= AIR_BLAST_MIN_ENV) {
          b.ageSec = newAge;
          kept.push(b);
        }
      }
      this._blastRings = kept;
    }
    if (Array.isArray(this._vfxLights) && this._vfxLights.length > 0 && safeDt > 0.0) {
      const keptLights = [];
      const expired = new Set();
      for (let i = 0; i < this._vfxLights.length; i++) {
        const entry = this._vfxLights[i];
        entry.ttl -= safeDt;
        if (entry.ttl > 0.0 && this.pointLights.includes(entry.light)) {
          keptLights.push(entry);
        } else {
          expired.add(entry.light);
        }
      }
      this._vfxLights = keptLights;
      if (expired.size > 0) {
        this.pointLights = this.pointLights.filter((l) => !expired.has(l));
      }
    }
    return this.getAirFieldStats();
  }

  clearAirField() {
    this._rotorSources.clear();
    this._blastRings.length = 0;
    if (Array.isArray(this._vfxLights) && this._vfxLights.length > 0) {
      const vfxSet = new Set(this._vfxLights.map((e) => e.light));
      this.pointLights = this.pointLights.filter((l) => !vfxSet.has(l));
      this._vfxLights.length = 0;
    }
    this.airTimeSec = 0.0;
  }

  getAirFieldStats() {
    const ranked = this.getRankedRotorSources();
    const wx = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[0]) ? this.windVecXY[0] : 0.0;
    const wy = Array.isArray(this.windVecXY) && isFiniteNum(this.windVecXY[1]) ? this.windVecXY[1] : 0.0;
    return {
      rotorCount: ranked.length,
      blastCount: Math.min(this._blastRings.length, AIR_MAX_BLASTS),
      rankedRotorIds: ranked.map((r) => r.id),
      airTimeSec: this.airTimeSec,
      grassEnhanced: Boolean(this.grassEnhanced),
      windVecXY: [wx, wy]
    };
  }

  findGrassyLandAnchor() {
    if (!this.loaded) {
      return { x: this.centerX, y: this.centerY, radius: 18.0, found: false };
    }
    const { gw, gd, splat, splatSize, heights, wetMask, waterLevelZ, cellSize, worldHalfW, worldHalfD } = this;
    const mapW = Math.max(1, gw - 1) * cellSize;
    const mapD = Math.max(1, gd - 1) * cellSize;
    let bestScore = Infinity;
    let bestX = this.centerX;
    let bestY = this.centerY;
    let found = false;

    const stride = Math.max(1, Math.floor(Math.min(gw, gd) / 24));
    for (let iy = stride; iy < gd - stride; iy += stride) {
      for (let ix = stride; ix < gw - stride; ix += stride) {
        const idx = iy * gw + ix;
        if (waterLevelZ > NO_WATER_Z && (wetMask[idx] !== 0 || heights[idx] < waterLevelZ + 0.5)) continue;
        const wx = ix * cellSize - worldHalfW;
        const wy = iy * cellSize - worldHalfD;
        const u = clamp((wx + worldHalfW) / mapW, 0, 1);
        const v = clamp((wy + worldHalfD) / mapD, 0, 1);
        const sx = clampInt(Math.floor(u * (splatSize - 1) + 0.5), 0, splatSize - 1);
        const sy = clampInt(Math.floor(v * (splatSize - 1) + 0.5), 0, splatSize - 1);
        const o = (sy * splatSize + sx) * 4;
        const spR = splat[o] / 255.0;
        const spB = splat[o + 2] / 255.0;
        if (spR <= 0.35 || spB > 0.35) continue;
        const distCenter = Math.hypot(wx - this.centerX, wy - this.centerY);
        const score = distCenter - spR * 25.0;
        if (score < bestScore) {
          bestScore = score;
          bestX = wx;
          bestY = wy;
          found = true;
        }
      }
    }
    const radius = found ? clamp(Math.min(mapW, mapD) * 0.08, 12.0, 34.0) : 18.0;
    return { x: bestX, y: bestY, radius, found };
  }

  registerWaterWakeSource(id, worldXY, dirXY = [1, 0], speed = 0, halfLen = 8, halfW = 4, reserved = false) {
    const key = String(id ?? "").trim();
    if (!key || !Array.isArray(worldXY) || worldXY.length < 2 || !isFiniteNum(worldXY[0]) || !isFiniteNum(worldXY[1])) {
      return false;
    }
    const wx = worldXY[0];
    const wy = worldXY[1];
    let dx = Array.isArray(dirXY) && isFiniteNum(dirXY[0]) ? dirXY[0] : 1.0;
    let dy = Array.isArray(dirXY) && isFiniteNum(dirXY[1]) ? dirXY[1] : 0.0;
    const dlen = Math.hypot(dx, dy);
    if (dlen > 1e-5) {
      dx /= dlen;
      dy /= dlen;
    } else {
      dx = 1.0;
      dy = 0.0;
    }
    const spd = isFiniteNum(speed) ? Math.max(0.0, speed) : 0.0;
    const hl = isFiniteNum(halfLen) ? clamp(halfLen, 1.0, 64.0) : 8.0;
    const hw = isFiniteNum(halfW) ? clamp(halfW, 1.0, 32.0) : 4.0;
    const flux = clamp(spd / 24.0, 0.0, 2.0);
    let entry = this._wakeSources.get(key);
    if (!entry) {
      entry = {
        id: key,
        worldXY: [wx, wy],
        dirXY: [dx, dy],
        speed: spd,
        halfLen: hl,
        halfW: hw,
        reserved: Boolean(reserved),
        active: true,
        fade: 0.0,
        flux,
        trail: [{ x: wx, y: wy, age: 0.0, intensity: clamp(spd / 20.0, 0.15, 1.5) }]
      };
      this._wakeSources.set(key, entry);
    } else {
      entry.worldXY[0] = wx;
      entry.worldXY[1] = wy;
      entry.dirXY[0] = dx;
      entry.dirXY[1] = dy;
      entry.speed = spd;
      entry.halfLen = hl;
      entry.halfW = hw;
      entry.reserved = Boolean(reserved);
      entry.active = true;
      entry.flux = flux;
    }
    return true;
  }

  unregisterWaterWakeSource(id) {
    const key = String(id ?? "").trim();
    const entry = this._wakeSources.get(key);
    if (!entry) return false;
    entry.active = false;
    entry.speed = 0.0;
    entry.flux = 0.0;
    return true;
  }

  stepWaterWakes(dt) {
    if (!isFiniteNum(dt) || dt <= 0) {
      return { activeCount: this._wakeSources.size, ranked: this.getRankedWakeSources() };
    }
    const stepDt = Math.min(dt, 0.25);
    const fadeDelta = stepDt / WAKE_FADE_SEC;
    const budget = clampInt(this.wakeTrailBudget, 20, 128);

    for (const src of this._wakeSources.values()) {
      const nextTrail = [];
      for (let i = 0; i < src.trail.length; i++) {
        const pt = src.trail[i];
        const age = pt.age + stepDt;
        if (age < WAKE_LIFETIME_SEC) {
          pt.age = age;
          nextTrail.push(pt);
        }
      }
      src.trail = nextTrail;

      if (src.active && src.speed > 0.05) {
        const spacing = clamp(WAKE_MIN_SPACING_VOX + src.speed * 0.025, WAKE_MIN_SPACING_VOX, WAKE_MAX_SPACING_VOX);
        const wx = src.worldXY[0];
        const wy = src.worldXY[1];
        const headPt = src.trail.length > 0 ? src.trail[0] : null;
        if (!headPt || Math.hypot(wx - headPt.x, wy - headPt.y) >= spacing) {
          const effFade = Math.max(0.15, src.fade);
          src.trail.unshift({
            x: wx,
            y: wy,
            age: 0.0,
            intensity: clamp(src.speed / 20.0, 0.15, 1.5) * effFade
          });
        }
      }

      if (src.trail.length > budget) {
        src.trail.length = budget;
      }
    }

    const ranked = this.getRankedWakeSources(MAX_WAKE_SOURCES, 2);
    const topIds = new Set(ranked.map((r) => String(r.id ?? "").trim()));
    const toDelete = [];

    for (const [key, src] of this._wakeSources.entries()) {
      const target = (topIds.has(key) && src.active) ? 1.0 : 0.0;
      if (src.fade < target) src.fade = Math.min(target, src.fade + fadeDelta);
      else if (src.fade > target) src.fade = Math.max(target, src.fade - fadeDelta);
      if (!src.active && src.fade <= 1e-4) {
        toDelete.push(key);
      }
    }

    for (let i = 0; i < toDelete.length; i++) {
      this._wakeSources.delete(toDelete[i]);
    }
    const activeRanked = ranked.filter((r) => this._wakeSources.has(String(r.id ?? "").trim()));
    return { activeCount: this._wakeSources.size, ranked: activeRanked };
  }

  getActiveWakeCount() {
    return this._wakeSources.size;
  }

  getRankedWakeSources(maxSlots = MAX_WAKE_SOURCES, reservedSlots = 2) {
    return rankWaterWakeSources(this._wakeSources.values(), [this.centerX, this.centerY], maxSlots, reservedSlots);
  }

  clearWaterWakes(freeGpu = false) {
    this._wakeSources.clear();
    if (freeGpu) {
      this._wakeTextureAllocated = false;
    }
  }

  findLargestWaterRegion() {
    if (!this.loaded || !(this.waterLevelZ > NO_WATER_Z)) {
      return { x: this.centerX, y: this.centerY, radius: 18.0, found: false };
    }
    const { gw, gd, wetMask, heights, waterLevelZ, cellSize, worldHalfW, worldHalfD } = this;
    const visited = new Uint8Array(gw * gd);
    let bestCount = 0;
    let bestSumX = 0;
    let bestSumY = 0;
    let bestMinX = gw;
    let bestMaxX = 0;
    let bestMinY = gd;
    let bestMaxY = 0;

    for (let iy = 0; iy < gd; iy++) {
      for (let ix = 0; ix < gw; ix++) {
        const start = iy * gw + ix;
        if (visited[start] || wetMask[start] === 0 || heights[start] >= waterLevelZ) continue;
        const q = [start];
        visited[start] = 1;
        let head = 0;
        let sumX = 0;
        let sumY = 0;
        let minX = ix;
        let maxX = ix;
        let minY = iy;
        let maxY = iy;
        while (head < q.length) {
          const cur = q[head++];
          const cx = cur % gw;
          const cy = (cur - cx) / gw;
          sumX += cx;
          sumY += cy;
          if (cx < minX) minX = cx;
          if (cx > maxX) maxX = cx;
          if (cy < minY) minY = cy;
          if (cy > maxY) maxY = cy;
          const nbs = [
            cx + 1 < gw ? cur + 1 : -1,
            cx - 1 >= 0 ? cur - 1 : -1,
            cy + 1 < gd ? cur + gw : -1,
            cy - 1 >= 0 ? cur - gw : -1
          ];
          for (let k = 0; k < 4; k++) {
            const ni = nbs[k];
            if (ni >= 0 && !visited[ni] && wetMask[ni] !== 0 && heights[ni] < waterLevelZ) {
              visited[ni] = 1;
              q.push(ni);
            }
          }
        }
        if (q.length > bestCount) {
          bestCount = q.length;
          bestSumX = sumX;
          bestSumY = sumY;
          bestMinX = minX;
          bestMaxX = maxX;
          bestMinY = minY;
          bestMaxY = maxY;
        }
      }
    }

    if (bestCount === 0) {
      return { x: this.centerX, y: this.centerY, radius: 18.0, found: false };
    }
    const cx = (bestSumX / bestCount) * cellSize - worldHalfW;
    const cy = (bestSumY / bestCount) * cellSize - worldHalfD;
    const spanX = (bestMaxX - bestMinX) * cellSize * 0.5;
    const spanY = (bestMaxY - bestMinY) * cellSize * 0.5;
    const radius = clamp(Math.min(spanX, spanY) * 0.55, 10.0, 48.0);
    return { x: cx, y: cy, radius, found: true };
  }

  exportVst2dState() {
    const out = {
      schema: "vst2d/1",
      map_path: this.sourceMapPath || `${this.mapData?.name || "map"}.vsmap.json`,
      biome: normalizeTrackBBiome(this.biome, "temperate"),
      camera: {
        center_vs: [this.centerX, this.centerY],
        yaw_deg: this.yawDeg,
        pitch_deg: this.pitchDeg,
        pixel_scale: this.pixelScale
      },
      craters: cloneJsonList(this.craterLog),
      units: cloneJsonList(this.props)
    };
    if (this.pointLights.length > 0) {
      out.point_lights = cloneJsonList(this.pointLights);
    }
    if (this.searchlights.length > 0) {
      out.searchlights = cloneJsonList(this.searchlights);
    }
    if (this.vplLightSteps !== 0) {
      out.lighting = { vpl_light_steps: this.vplLightSteps };
    }
    if (this.fowEnabled || this.rings.length > 0) {
      out.tactical = {
        fow_enabled: Boolean(this.fowEnabled),
        rings: cloneJsonList(this.rings)
      };
    }
    if (!this.isWaterDefault()) {
      out.water = this.getWaterStateDict();
    }
    if (!this.isFoliageDefault()) {
      out.foliage = this.getFoliageStateDict();
    }
    return out;
  }

  importVst2dState(raw) {
    if (!raw || typeof raw !== "object" || Array.isArray(raw) || raw.schema !== "vst2d/1") {
      return { ok: false, error: 'schema must be "vst2d/1"' };
    }
    let nextBiome = null;
    if (raw.biome !== undefined) {
      if (typeof raw.biome !== "string" || !raw.biome.trim()) {
        return { ok: false, error: "invalid biome" };
      }
      nextBiome = normalizeTrackBBiome(raw.biome, "");
      if (!nextBiome) return { ok: false, error: `unknown biome: ${raw.biome}` };
    }
    let nextCam = null;
    if (raw.camera !== undefined && raw.camera !== null) {
      if (typeof raw.camera !== "object" || Array.isArray(raw.camera)) {
        return { ok: false, error: "camera must be an object" };
      }
      const c = raw.camera;
      nextCam = {};
      if (c.yaw_deg !== undefined) {
        if (!isFiniteNum(c.yaw_deg)) return { ok: false, error: "camera.yaw_deg must be finite" };
        nextCam.yawDeg = ((c.yaw_deg % 360) + 360) % 360;
      }
      if (c.pitch_deg !== undefined) {
        if (!isFiniteNum(c.pitch_deg) || c.pitch_deg < 15 || c.pitch_deg > 80) {
          return { ok: false, error: "camera.pitch_deg must be in [15..80]" };
        }
        nextCam.pitchDeg = c.pitch_deg;
      }
      if (c.pixel_scale !== undefined) {
        if (!isFiniteNum(c.pixel_scale) || c.pixel_scale < 1.0 || c.pixel_scale > 8.0) {
          return { ok: false, error: "camera.pixel_scale must be in [1..8]" };
        }
        nextCam.pixelScale = c.pixel_scale;
      }
      if (c.center_vs !== undefined) {
        if (!Array.isArray(c.center_vs) || c.center_vs.length !== 2 || !c.center_vs.every(isFiniteNum)) {
          return { ok: false, error: "camera.center_vs must be [x,y] finite numbers" };
        }
        nextCam.centerX = c.center_vs[0];
        nextCam.centerY = c.center_vs[1];
      }
    }
    let nextCraters = null;
    if (raw.craters !== undefined) {
      if (!Array.isArray(raw.craters) || raw.craters.length > MAX_CRATERS) {
        return { ok: false, error: `craters must be an array of <= ${MAX_CRATERS} objects` };
      }
      nextCraters = [];
      for (let i = 0; i < raw.craters.length; i++) {
        const chk = validateCraterEntry(raw.craters[i]);
        if (!chk.ok) return { ok: false, error: `craters[${i}]: ${chk.error}` };
        nextCraters.push(chk.value);
      }
    }
    let nextUnits = null;
    if (raw.units !== undefined) {
      if (!Array.isArray(raw.units) || raw.units.length > MAX_UNITS) {
        return { ok: false, error: `units must be an array of <= ${MAX_UNITS} objects` };
      }
      nextUnits = [];
      for (let i = 0; i < raw.units.length; i++) {
        const chk = validateUnitEntry(raw.units[i]);
        if (!chk.ok) return { ok: false, error: `units[${i}]: ${chk.error}` };
        nextUnits.push(chk.value);
      }
    }
    const plCheck = validatePointLights(raw.point_lights);
    if (!plCheck.ok) return { ok: false, error: plCheck.error };
    const slCheck = validateSearchlights(raw.searchlights);
    if (!slCheck.ok) return { ok: false, error: slCheck.error };
    let nextVplSteps = DEFAULT_VPL_LIGHT_STEPS;
    if (raw.lighting !== undefined && raw.lighting !== null) {
      if (typeof raw.lighting !== "object" || Array.isArray(raw.lighting)) {
        return { ok: false, error: "lighting must be an object" };
      }
      if (Object.prototype.hasOwnProperty.call(raw.lighting, "vpl_light_steps")) {
        const vplChk = validateVplLightSteps(raw.lighting.vpl_light_steps);
        if (!vplChk.ok) return { ok: false, error: vplChk.error };
        nextVplSteps = vplChk.value;
      }
    }
    const tacCheck = validateTactical(raw.tactical);
    if (!tacCheck.ok) return { ok: false, error: tacCheck.error };

    let nextWater = { ...DEFAULT_WATER_STATE };
    if (raw.water !== undefined && raw.water !== null) {
      const wCheck = validateWaterState(raw.water);
      if (!wCheck.ok) return { ok: false, error: wCheck.error };
      nextWater = wCheck.value;
    }

    let nextFoliage = {
      grass_enhanced: DEFAULT_GRASS_ENHANCED,
      grass_density: DEFAULT_GRASS_DENSITY,
      grass_blade_height_px: DEFAULT_GRASS_BLADE_HEIGHT_PX,
      grass_bend_gain: DEFAULT_GRASS_BEND_GAIN,
      wind_vec_xy: [DEFAULT_WIND_VEC_XY[0], DEFAULT_WIND_VEC_XY[1]],
      wind_gust_strength: DEFAULT_WIND_GUST_STRENGTH,
      wind_gust_freq: DEFAULT_WIND_GUST_FREQ
    };
    if (raw.foliage !== undefined && raw.foliage !== null) {
      const fCheck = validateFoliageState(raw.foliage);
      if (!fCheck.ok) return { ok: false, error: fCheck.error };
      nextFoliage = fCheck.value;
    }

    // Phase 2: atomic commit
    this.clearAirField();
    if (nextBiome) this.setBiome(nextBiome);
    if (nextCam) {
      if (nextCam.yawDeg !== undefined) this.yawDeg = nextCam.yawDeg;
      if (nextCam.pitchDeg !== undefined) this.pitchDeg = nextCam.pitchDeg;
      if (nextCam.pixelScale !== undefined) this.pixelScale = nextCam.pixelScale;
      if (nextCam.centerX !== undefined) this.centerX = nextCam.centerX;
      if (nextCam.centerY !== undefined) this.centerY = nextCam.centerY;
    }
    if (nextUnits !== null) this.props = nextUnits;
    this.pointLights = plCheck.value;
    if (slCheck.value.length > 0) {
      this.setSearchlights(slCheck.value);
    } else {
      this.clearSearchlights();
    }
    this.vplLightSteps = nextVplSteps;
    this.clearTacticalWaves();
    this.fowEnabled = Boolean(tacCheck.value?.fow_enabled);
    this.rings = tacCheck.value?.rings || [];
    if (nextCraters !== null && this.loaded) {
      this.replayCraters(nextCraters);
    } else if (nextCraters !== null) {
      this.craterLog = nextCraters;
    }
    if (raw.water !== undefined && raw.water !== null) {
      this.applyWaterStateDict(nextWater);
    } else {
      this.resetWaterDefaults();
    }
    if (raw.foliage !== undefined && raw.foliage !== null) {
      this.applyFoliageStateDict(nextFoliage);
    } else {
      this.resetFoliageDefaults();
    }
    return {
      ok: true,
      water: this.getWaterStateDict(),
      foliage: this.getFoliageStateDict(),
      searchlights: cloneJsonList(this.searchlights),
      vpl_light_steps: this.vplLightSteps
    };
  }

  getVramStats() {
    if (!this.loaded) return { totalBytes: 0, wakeBytes: 0 };
    const hwBytes = this.heightWet.byteLength;
    const splatBytes = this.splat.byteLength;
    const scorchBytes = this.scorch.byteLength;
    const fowBytes = this.fow.byteLength;
    const treadBytes = this.tread.byteLength;
    const l1Bytes = this.pyrL1.byteLength;
    const l2Bytes = this.pyrL2.byteLength;
    const wakeBytes = this._wakeTextureAllocated ? WAKE_TEX_RGBA16F_BYTES : 0;
    return {
      hwBytes,
      splatBytes,
      scorchBytes,
      fowBytes,
      treadBytes,
      l1Bytes,
      l2Bytes,
      wakeBytes,
      totalBytes: hwBytes + splatBytes + scorchBytes + fowBytes + treadBytes + l1Bytes + l2Bytes + wakeBytes
    };
  }

  async exportVsmap() {
    if (!this.loaded || !this.mapData) {
      throw new Error("No map loaded in Track B editor.");
    }
    const hEnc = await encodeHeightsQ10B64(this.heights, this.gw, this.gd);
    const sEnc = await encodeSplatRgba8B64(this.splat, this.splatSize);
    const out = JSON.parse(JSON.stringify(this.mapData));
    out.schema = "vsmap/1";
    out.biome = normalizeTrackBBiome(this.biome, "temperate");
    out.grid_w = this.gw;
    out.grid_d = this.gd;
    out.splat_size = this.splatSize;
    out.heights_q10_i32_zlib_b64 = hEnc.b64;
    out.heights_q10_bytes = hEnc.bytes;
    out.splat_rgba8_zlib_b64 = sEnc.b64;
    out.splat_rgba8_bytes = sEnc.bytes;
    return out;
  }
}

// ==================== WebGL2 Shaders (GLSL ES 3.00, Verbatim P1 Parity) ====================

const VERT_SRC = `#version 300 es
precision highp float;
layout(location = 0) in vec2 a_pos;
void main() {
  gl_Position = vec4(a_pos, 0.0, 1.0);
}
`;

const FRAG_SRC = `#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;

out vec4 outColor;

uniform vec2 u_vp;

// Exact 7 textures matching U3+P1 (NEAREST, CLAMP_TO_EDGE, BASE/MAX_LEVEL=0)
uniform sampler2D heights_wet_tex; // RG32F: R=height_vox, G=wet 0/1
uniform sampler2D splat_tex;       // RGBA8: R=c0, G=c1, B=road, A=cliff
uniform sampler2D scorch_tex;      // R8: scorch [0..1]
uniform sampler2D fow_tex;         // R8: 0=SHROUD, 128=EXPLORED, 255=VISIBLE
uniform sampler2D tread_tex;       // R8: 2-bit packed tread marks
uniform sampler2D pyr_l1_tex;      // R32F: L1 8x8 conservative max height
uniform sampler2D pyr_l2_tex;      // R32F: L2 32x32 conservative max height

uniform vec2 map_min_xy;
uniform vec2 map_size_xy;
uniform vec2 grid_dims;
uniform float cell_size_vox;
uniform float u_z_min_vox;
uniform float u_z_max_vox;
uniform float water_level_z;

uniform vec2 cam_center_xy;
uniform float cam_yaw_rad;
uniform float pitch_rad;
uniform float pixel_scale;
uniform float voxel_snap_xy;
uniform float voxel_step_z;

uniform vec3 sun_dir_world;
uniform float shadow_strength;
uniform int shading_bands;
uniform float hue_shift_strength;
uniform float time_sec;
uniform bool animate_water;

uniform bool use_height_pyramid;
uniform vec2 pyr_l1_dims;
uniform vec2 pyr_l2_dims;

uniform bool fow_enabled;
uniform bool tread_enabled;

// v1.6.4 W3: 6-layer pixel water + curved sailed-path wake + A/B wipe parity
uniform bool water_enhanced;
uniform int water_layers_mask;
uniform float water_quantize_levels;
uniform float caustics_strength;
uniform float ripple_strength;
uniform float shore_foam_rings;
uniform float bed_refraction_strength;
uniform float water_wave_amp;
uniform float u_water_wipe_x;

uniform int u_wake_slot_count;
uniform vec4 u_wake_slot_meta[8]; // xy=head_world_xy, z=half_len, w=half_width
uniform vec4 u_wake_slot_dir[8];  // xy=dir_unit, z=fade, w=point_count
uniform sampler2D u_wake_trail_tex; // 128x8 RGBA16F: R=rel_x, G=rel_y, B=age_s, A=intensity

// v1.6.5 F3: Zero-VRAM unified air force field & interactive pixel grass
uniform bool grass_enhanced;
uniform float grass_density;
uniform float grass_blade_height_px;
uniform float grass_bend_gain;
uniform float u_air_time_sec;
uniform vec2 u_wind_vec_xy;
uniform float u_wind_gust_strength;
uniform float u_wind_gust_freq;
uniform int u_rotor_count;
uniform vec4 u_rotor_pos_alt_str[4];
uniform vec4 u_rotor_rad_ge_ph[4];
uniform int u_blast_count;
uniform vec4 u_blast_pos_age_pow[8];
uniform vec4 u_blast_spd_wid_dec[8];

uniform int u_point_light_count;
uniform vec4 u_point_light_pos_rad[16];
uniform vec4 u_point_light_col_int[16];

// v1.7.0 C2: Unified Searchlights, Chroma-Preserving VPL & FoW-Safe Tactical Waves
uniform int u_searchlight_count;
uniform vec4 u_searchlight_origin_cone[4];
uniform vec4 u_searchlight_target_range[4];
uniform vec4 u_searchlight_col_int[4];
uniform int vpl_light_steps;

uniform int u_tactical_wave_count;
uniform vec4 u_tactical_wave_p0_p1[4];
uniform vec4 u_tactical_wave_params[4];
uniform vec4 u_tactical_wave_col_int[4];

uniform int u_ring_count;
uniform vec4 u_ring_pos_rad_w[16];
uniform vec4 u_ring_col_style[16];

uniform vec3 biome_c0;
uniform vec3 biome_c1;
uniform vec3 biome_c2;
uniform vec3 biome_c3;
uniform vec3 water_shallow_rgb;
uniform vec3 water_deep_rgb;
uniform vec3 foam_rgb;
uniform vec3 strata_dark_rgb;

const int MAX_MARCH_STEPS = 512;
const int SHADOW_MARCH_STEPS = 10;

float srgb_to_linear_c(float c) {
  float cc = clamp(c, 0.0, 1.0);
  return (cc <= 0.04045) ? (cc / 12.92) : pow((cc + 0.055) / 1.055, 2.4);
}

float linear_to_srgb_c(float c) {
  float cc = clamp(c, 0.0, 1.0);
  return (cc <= 0.0031308) ? (cc * 12.92) : (1.055 * pow(cc, 1.0 / 2.4) - 0.055);
}

vec3 rgb_to_oklab(vec3 srgb) {
  float r = srgb_to_linear_c(srgb.r);
  float g = srgb_to_linear_c(srgb.g);
  float b = srgb_to_linear_c(srgb.b);
  float l_lin = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
  float m_lin = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
  float s_lin = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
  float l = pow(max(l_lin, 0.0), 1.0 / 3.0);
  float m = pow(max(m_lin, 0.0), 1.0 / 3.0);
  float s = pow(max(s_lin, 0.0), 1.0 / 3.0);
  return vec3(
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
  );
}

vec3 oklab_to_srgb(vec3 ok) {
  float l_ = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
  float m_ = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
  float s_ = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
  float l = l_ * l_ * l_;
  float m = m_ * m_ * m_;
  float s = s_ * s_ * s_;
  vec3 lin = max(vec3(0.0), vec3(
    +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
  ));
  return clamp(vec3(linear_to_srgb_c(lin.r), linear_to_srgb_c(lin.g), linear_to_srgb_c(lin.b)), 0.0, 1.0);
}

float bayer4x4(ivec2 px) {
  int x = px.x & 3;
  int y = px.y & 3;
  int idx = (y << 2) | x;
  const int M[16] = int[16](
    0, 8, 2, 10,
    12, 4, 14, 6,
    3, 11, 1, 9,
    15, 7, 13, 5
  );
  return (float(M[idx]) + 0.5) / 16.0;
}

float quantize_light_scalar(float v, int bands, float dither) {
  if (bands <= 1) return v;
  float bf = float(bands);
  return clamp(floor(clamp(v, 0.0, 1.5) * bf + (dither - 0.5) * 0.45) / bf, 0.0, 1.5);
}

vec3 eval_unified_point_lights(vec3 world_pos, vec3 n_world, int bands, float dither) {
  int cnt = clamp(u_point_light_count, 0, 16);
  if (cnt <= 0) return vec3(0.0);
  vec3 acc = vec3(0.0);
  for (int i = 0; i < 16; i++) {
    if (i >= cnt) break;
    vec4 pr = u_point_light_pos_rad[i];
    vec4 ci = u_point_light_col_int[i];
    float rad = max(1.0, pr.w);
    vec3 to_l = pr.xyz - world_pos;
    float dist = length(to_l);
    if (dist >= rad || ci.a <= 0.001) continue;
    vec3 l_dir = (dist > 1e-4) ? (to_l / dist) : vec3(0.0, 0.0, 1.0);
    float t = 1.0 - (dist / rad);
    float ndl = max(0.18, dot(n_world, l_dir));
    float att_norm = t * t * ndl;
    if (bands > 1) {
      att_norm = floor(clamp(att_norm, 0.0, 1.0) * float(bands) + dither) / float(bands);
    }
    acc += ci.rgb * (att_norm * ci.a);
  }
  return acc;
}

// v1.7.0 C2: Unified Searchlights (single quantization site: NO vpl_steps param)
vec3 eval_searchlights(vec3 world_pos, vec3 n_world) {
  int cnt = clamp(u_searchlight_count, 0, 4);
  if (cnt <= 0) return vec3(0.0);
  vec3 acc = vec3(0.0);
  for (int i = 0; i < 4; i++) {
    if (i >= cnt) break;
    vec4 oc = u_searchlight_origin_cone[i];
    vec4 tr = u_searchlight_target_range[i];
    vec4 ci = u_searchlight_col_int[i];
    if (ci.a <= 0.001) continue;
    vec2 orig_xy = oc.xy;
    float cone_rad = clamp(oc.w, 0.02, 1.35);
    float range_vox = max(1.0, tr.z);
    vec2 to_tgt = tr.xy - orig_xy;
    float t_len = length(to_tgt);
    if (t_len <= 1e-4) continue;
    vec2 dir_2d = to_tgt / t_len;
    vec2 rel_xy = world_pos.xy - orig_xy;
    float dist_xy = length(rel_xy);
    if (dist_xy > range_vox) continue;
    float cone_w = 1.0;
    if (dist_xy > 1e-4) {
      float ang_cos = dot(rel_xy / dist_xy, dir_2d);
      float cos_outer = cos(cone_rad);
      float cos_inner = cos(cone_rad * 0.72);
      cone_w = smoothstep(cos_outer, cos_inner, ang_cos);
    }
    float r_t = 1.0 - (dist_xy / range_vox);
    float beam_att = cone_w * r_t * (0.45 + 0.55 * r_t);
    float pool_d_along = min(t_len, range_vox);
    vec2 pool_center = orig_xy + dir_2d * pool_d_along;
    float pool_r = max(4.0, pool_d_along * tan(cone_rad));
    float pool_dist = length(world_pos.xy - pool_center);
    float pool_w = smoothstep(pool_r, pool_r * 0.25, pool_dist);
    float beam_or_pool = max(beam_att, pool_w * 0.85);
    if (beam_or_pool <= 0.0001) continue;
    vec3 to_l = oc.xyz - world_pos;
    float l3_len = length(to_l);
    vec3 l_dir = (l3_len > 1e-4) ? (to_l / l3_len) : vec3(0.0, 0.0, 1.0);
    float ndl = max(0.18, dot(n_world, l_dir));
    acc += ci.rgb * (beam_or_pool * ndl * ci.a);
  }
  return acc;
}

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

// v1.6.4 W3: Pixel-art water helpers (Cozywater 0.3.3 MIT clean reimplementation)
float crush(float v, float levels) {
  return (levels >= 1.5) ? floor(clamp(v, 0.0, 1.0) * levels + 0.5) / levels : v;
}

float eval_water_wave_z(vec2 wxy, float t, float amp) {
  if (amp <= 1e-5) return 0.0;
  float w1 = sin(wxy.x * 0.095 + wxy.y * 0.055 - t * 1.65) * 0.52;
  float w2 = sin(-wxy.x * 0.060 + wxy.y * 0.130 + t * 1.20) * 0.31;
  float w3 = cos(wxy.x * 0.175 - wxy.y * 0.115 - t * 2.35) * 0.17;
  return (w1 + w2 + w3) * amp;
}

vec2 hash22(vec2 p) {
  p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
  return fract(sin(p) * 43758.5453123);
}

float warped_voronoi_caustics(vec2 wp_s, float t_w) {
  vec2 p = wp_s * 0.11;
  p += vec2(
    sin(wp_s.y * 0.13 + t_w * 0.85) * 0.38 + cos(wp_s.x * 0.07 - t_w * 0.55) * 0.22,
    cos(wp_s.x * 0.12 - t_w * 0.72) * 0.38 + sin(wp_s.y * 0.08 + t_w * 0.62) * 0.22
  );
  vec2 n = floor(p);
  vec2 f = fract(p);
  float d1 = 8.0;
  float d2 = 8.0;
  for (int j = -1; j <= 1; j++) {
    for (int i = -1; i <= 1; i++) {
      vec2 g = vec2(float(i), float(j));
      vec2 o = hash22(n + g);
      o = 0.5 + 0.42 * sin(t_w * 0.95 + 6.2831853 * o);
      vec2 r = g + o - f;
      float d = dot(r, r);
      if (d < d1) {
        d2 = d1;
        d1 = d;
      } else if (d < d2) {
        d2 = d;
      }
    }
  }
  float edge = sqrt(d2) - sqrt(d1);
  float ca = smoothstep(0.32, 0.02, edge);
  return crush(ca, max(2.0, water_quantize_levels));
}

// Curved sailed-path double-arm wake + stern wash + hull collar rings with max() turn-seam prevention
vec2 eval_water_wakes(vec2 hit_w, vec2 wp_s, float t_w) {
  int scnt = clamp(u_wake_slot_count, 0, 8);
  if (scnt <= 0) return vec2(0.0);
  float total_foam = 0.0;
  float total_flux = 0.0;
  for (int s = 0; s < 8; s++) {
    if (s >= scnt) break;
    vec4 meta = u_wake_slot_meta[s];
    vec4 dinfo = u_wake_slot_dir[s];
    float fade = dinfo.z;
    if (fade <= 0.005) continue;
    vec2 head = meta.xy;
    float half_len = max(2.0, meta.z);
    float half_w = max(1.5, meta.w);
    int pcnt = clamp(int(dinfo.w + 0.5), 0, 128);
    vec2 rel_h = hit_w - head;
    float max_r = max(128.0, float(pcnt) * 1.6 + half_len + 48.0);
    if (dot(rel_h, rel_h) > max_r * max_r) continue;

    float slot_foam = 0.0;
    float slot_flux = 0.0;
    vec2 fwd = dinfo.xy;
    vec2 perp = vec2(-fwd.y, fwd.x);
    float along = dot(rel_h, fwd);
    float side = dot(rel_h, perp);
    float hull_d = length(vec2(along / half_len, side / half_w));
    if (hull_d >= 0.65 && hull_d <= 2.45) {
      float ring_wave = sin((hull_d - 1.0) * 10.5 - t_w * 4.5);
      float collar = smoothstep(0.35, 0.85, ring_wave)
        * smoothstep(2.45, 1.02, hull_d)
        * smoothstep(0.65, 0.98, hull_d);
      slot_foam = max(slot_foam, collar * fade * 0.72);
      slot_flux = max(slot_flux, smoothstep(2.2, 0.9, hull_d) * fade * 0.55);
    }

    if (pcnt >= 2) {
      vec4 prev_p = texelFetch(u_wake_trail_tex, ivec2(0, s), 0);
      vec2 a = head + prev_p.rg;
      for (int k = 1; k < 128; k++) {
        if (k >= pcnt) break;
        vec4 cur_p = texelFetch(u_wake_trail_tex, ivec2(k, s), 0);
        vec2 b = head + cur_p.rg;
        vec2 ab = b - a;
        float ab2 = dot(ab, ab);
        float seg_t = (ab2 > 1e-4) ? clamp(dot(hit_w - a, ab) / ab2, 0.0, 1.0) : 0.0;
        vec2 proj = a + ab * seg_t;
        float dist = length(hit_w - proj);
        float age = mix(prev_p.b, cur_p.b, seg_t);
        float inten = mix(prev_p.a, cur_p.a, seg_t);
        if (age < 9.0 && inten > 0.005) {
          float age_t = clamp(age / 9.0, 0.0, 1.0);
          float env = (1.0 - age_t) * (1.0 - age_t) * inten;
          float arm_off = half_w * 0.72 + age * 2.15;
          float arm_w = 1.15 + age * 0.35;
          float arm_d = abs(dist - arm_off);
          float arm_f = smoothstep(arm_w, 0.15, arm_d);
          float brk = 0.65 + 0.35 * sin(wp_s.x * 0.6 + wp_s.y * 0.5 - t_w * 3.0 + age * 2.2);
          arm_f *= brk * env * fade * 0.88;

          float wash_w = half_w * (0.58 + age_t * 0.35);
          float wash_env = pow(max(0.0, 1.0 - age_t * 1.45), 1.6) * inten;
          float wash_f = smoothstep(wash_w, 0.0, dist) * wash_env * fade * 0.62
            * (0.6 + 0.4 * hash21(wp_s + vec2(floor(t_w * 4.0), 0.0)));

          slot_foam = max(slot_foam, max(arm_f, wash_f));
          slot_flux = max(slot_flux, smoothstep(arm_off + arm_w * 2.5, 0.0, dist) * env * fade);
        }
        prev_p = cur_p;
        a = b;
      }
    }

    total_foam = max(total_foam, slot_foam);
    total_flux = max(total_flux, slot_flux);
  }
  return vec2(clamp(total_foam, 0.0, 1.0), clamp(total_flux, 0.0, 1.0));
}

// v1.6.5 F3: Unified zero-VRAM air force field (exact parity with VoxelTerrainCanvas2D & evalAirForceXY)
vec2 eval_air_force_xy(vec2 wxy, float t_air, float phase_seed) {
  const float TAU_F = 6.28318530718;
  float ph = wxy.x * 0.045 + wxy.y * 0.031 + phase_seed * TAU_F;
  float gust = 1.0 + u_wind_gust_strength * (
    0.65 * sin(t_air * u_wind_gust_freq * TAU_F - ph)
    + 0.35 * sin(t_air * u_wind_gust_freq * 11.7 + ph * 1.37)
  );
  vec2 force = u_wind_vec_xy * max(0.0, gust);

  int rcnt = clamp(u_rotor_count, 0, 4);
  for (int i = 0; i < 4; i++) {
    if (i >= rcnt) break;
    vec4 p = u_rotor_pos_alt_str[i];
    vec4 rg = u_rotor_rad_ge_ph[i];
    float strength = max(0.0, p.w);
    if (strength <= 0.0) continue;
    float alt = max(0.0, p.z);
    float ge_h = max(0.5, rg.y);
    float ratio = alt / ge_h;
    float ge = 1.0 / (1.0 + ratio * ratio);
    float safe_r = max(1.0, rg.x);
    vec2 d = wxy - p.xy;
    float dist = length(d);
    float gauss = exp(-(dist * dist) / (safe_r * safe_r));
    float center_damp = smoothstep(0.0, 2.0, dist);
    vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
    float f_amp = clamp(rg.w, 0.0, 1.0);
    float flutter = (f_amp > 1e-4) ? (1.0 + f_amp * sin(t_air * 34.0 + dist * 0.65 + phase_seed * 12.5663706 + rg.z)) : 1.0;
    force += rad_dir * (strength * ge * gauss * center_damp * flutter);
  }

  int bcnt = clamp(u_blast_count, 0, 8);
  for (int i = 0; i < 8; i++) {
    if (i >= bcnt) break;
    vec4 bp = u_blast_pos_age_pow[i];
    vec4 bs = u_blast_spd_wid_dec[i];
    float power = max(0.0, bp.w);
    if (power <= 0.0) continue;
    float age = max(0.0, bp.z);
    vec2 d = wxy - bp.xy;
    float dist = length(d);
    float ring_r = age * max(1.0, bs.x);
    float dr = (dist - ring_r) / max(1.0, bs.y);
    float env = exp(-(dr * dr)) * exp(-age * max(0.0, bs.z));
    float center_damp = smoothstep(0.0, 1.5, dist);
    vec2 rad_dir = (dist > 1e-4) ? (d / dist) : vec2(0.0);
    force += rad_dir * (power * env * center_damp);
  }

  return force;
}

vec2 snap_xy(vec2 w) {
  float s = max(0.05, voxel_snap_xy);
  return floor(w / s + 0.5) * s;
}

vec2 world_to_uv(vec2 w) {
  return (w - map_min_xy) / max(vec2(1.0), map_size_xy);
}

bool uv_in_bounds(vec2 uv) {
  return (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0);
}

vec2 canvas_to_world_at_z(vec2 art_px, float z, vec2 center_xy, float cos_y, float sin_y, float squash_y, float cos_p) {
  float ry = (art_px.y + z * cos_p) / max(0.15, squash_y);
  float rx = art_px.x;
  return center_xy + vec2(rx * cos_y + ry * sin_y, -rx * sin_y + ry * cos_y);
}

vec2 sample_height_wet_raw(vec2 w) {
  vec2 uv = world_to_uv(w);
  if (!uv_in_bounds(uv)) return vec2(-1e5, 0.0);
  vec2 gmax = max(vec2(1.0), grid_dims - vec2(1.0));
  ivec2 imax = ivec2(int(gmax.x + 0.5), int(gmax.y + 0.5));
  vec2 gf = uv * gmax;
  ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), imax);
  ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), imax);
  vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

  float h00 = texelFetch(heights_wet_tex, ivec2(i0.x, i0.y), 0).r;
  float h10 = texelFetch(heights_wet_tex, ivec2(i1.x, i0.y), 0).r;
  float h01 = texelFetch(heights_wet_tex, ivec2(i0.x, i1.y), 0).r;
  float h11 = texelFetch(heights_wet_tex, ivec2(i1.x, i1.y), 0).r;
  float h = mix(mix(h00, h10, fr.x), mix(h01, h11, fr.x), fr.y);

  ivec2 inear = clamp(ivec2(floor(gf + 0.5)), ivec2(0), imax);
  float wet = texelFetch(heights_wet_tex, inear, 0).g;
  return vec2(h, wet);
}

vec4 sample_splat_at(vec2 w) {
  vec2 uv = world_to_uv(w);
  if (!uv_in_bounds(uv)) return vec4(1.0, 0.0, 0.0, 0.0);
  ivec2 sdim = textureSize(splat_tex, 0);
  vec2 smax = max(vec2(1.0), vec2(sdim - ivec2(1)));
  ivec2 isp = clamp(ivec2(floor(uv * smax + 0.5)), ivec2(0), max(ivec2(0), sdim - ivec2(1)));
  return texelFetch(splat_tex, isp, 0);
}

float sample_scorch_at(vec2 w) {
  vec2 uv = world_to_uv(w);
  if (!uv_in_bounds(uv)) return 0.0;
  ivec2 cdim = textureSize(scorch_tex, 0);
  vec2 cmax = max(vec2(1.0), vec2(cdim - ivec2(1)));
  ivec2 ic = clamp(ivec2(floor(uv * cmax + 0.5)), ivec2(0), max(ivec2(0), cdim - ivec2(1)));
  return texelFetch(scorch_tex, ic, 0).r;
}

// U3: 4-tap pre-split FoW (prevents false EXPLORED halo on 255 <-> 0 borders)
vec2 sample_fow_presplit(vec2 w) {
  vec2 uv = clamp((w - map_min_xy) / max(vec2(1.0), map_size_xy), vec2(0.0), vec2(1.0));
  ivec2 fdim = max(ivec2(1), textureSize(fow_tex, 0));
  ivec2 fmax = fdim - ivec2(1);
  vec2 gf = uv * vec2(fmax);
  ivec2 i0 = clamp(ivec2(floor(gf)), ivec2(0), fmax);
  ivec2 i1 = clamp(i0 + ivec2(1, 1), ivec2(0), fmax);
  vec2 fr = clamp(gf - vec2(i0), vec2(0.0), vec2(1.0));

  float r00 = texelFetch(fow_tex, ivec2(i0.x, i0.y), 0).r;
  float r10 = texelFetch(fow_tex, ivec2(i1.x, i0.y), 0).r;
  float r01 = texelFetch(fow_tex, ivec2(i0.x, i1.y), 0).r;
  float r11 = texelFetch(fow_tex, ivec2(i1.x, i1.y), 0).r;

  float exp00 = step(0.25, r00);
  float exp10 = step(0.25, r10);
  float exp01 = step(0.25, r01);
  float exp11 = step(0.25, r11);
  float vis00 = step(0.75, r00);
  float vis10 = step(0.75, r10);
  float vis01 = step(0.75, r01);
  float vis11 = step(0.75, r11);

  float exp_f = mix(mix(exp00, exp10, fr.x), mix(exp01, exp11, fr.x), fr.y);
  float vis_f = mix(mix(vis00, vis10, fr.x), mix(vis01, vis11, fr.x), fr.y);
  return vec2(exp_f, vis_f);
}

// U3: 2-bit packed tread unpack
float sample_tread_at(vec2 w) {
  vec2 uv = clamp((w - map_min_xy) / max(vec2(1.0), map_size_xy), vec2(0.0), vec2(1.0));
  ivec2 tdim = textureSize(tread_tex, 0);
  int tw = max(4, tdim.x * 4);
  int th = max(1, tdim.y);
  int tx = clamp(int(floor(uv.x * float(tw))), 0, tw - 1);
  int ty = clamp(int(floor(uv.y * float(th))), 0, th - 1);
  int b = int(round(texelFetch(tread_tex, ivec2(tx >> 2, ty), 0).r * 255.0));
  return float((b >> ((tx & 3) * 2)) & 3) / 3.0;
}

void main() {
  // Top-down signed canvas_px matching Godot CanvasItem VERTEX
  vec2 canvas_px = vec2(gl_FragCoord.x - 0.5 * u_vp.x, (u_vp.y - gl_FragCoord.y) - 0.5 * u_vp.y);
  float ps = max(0.001, pixel_scale);
  vec2 art_px = floor(canvas_px / ps) + 0.5;
  ivec2 art_ipx = ivec2(floor(canvas_px / ps));

  float p_rad = clamp(pitch_rad, 0.26, 1.40);
  float squash_y = sin(p_rad);
  float cos_p = cos(p_rad);
  float cos_y = cos(cam_yaw_rad);
  float sin_y = sin(cam_yaw_rad);

  float z_hi = max(u_z_max_vox, u_z_min_vox + 1.0);
  float z_lo = min(u_z_min_vox, z_hi - 1.0);
  float z_span = z_hi - z_lo;
  float max_dz_xy = 0.5 * max(1.0, cell_size_vox) * max(0.15, squash_y) / max(0.1, cos_p);
  float eff_step_z = min(max(0.5, voxel_step_z), max_dz_xy);
  int step_count = clamp(int(ceil(z_span / eff_step_z)), 8, MAX_MARCH_STEPS - 1);
  float step_dz = z_span / float(step_count);

  int i_start = 0;
  int i_end = step_count;
  bool use_pyr = use_height_pyramid && (pyr_l1_dims.x >= 1.0 && pyr_l1_dims.y >= 1.0 && pyr_l2_dims.x >= 1.0 && pyr_l2_dims.y >= 1.0);
  vec2 gmax = max(vec2(1.0), grid_dims - vec2(1.0));
  vec2 inv_map_to_gf = gmax / max(vec2(1.0), map_size_xy);
  vec2 ray_dgf_per_dz = vec2(-sin_y, -cos_y) * (cos_p / max(0.15, squash_y)) * inv_map_to_gf;
  ivec2 l1_idims = ivec2(int(pyr_l1_dims.x + 0.5), int(pyr_l1_dims.y + 0.5));
  ivec2 l2_idims = ivec2(int(pyr_l2_dims.x + 0.5), int(pyr_l2_dims.y + 0.5));

  if (use_pyr) {
    vec2 w_start = canvas_to_world_at_z(art_px, z_hi, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
    vec2 gf0 = (w_start - map_min_xy) * inv_map_to_gf;
    vec2 bmin = vec2(-1e-3);
    vec2 bmax = gmax + vec2(1e-3);
    float t_enter = 0.0;
    float t_exit = z_span;
    bool miss = false;
    if (abs(ray_dgf_per_dz.x) < 1e-7) {
      if (gf0.x < bmin.x || gf0.x > bmax.x) miss = true;
    } else {
      float tx1 = (bmin.x - gf0.x) / ray_dgf_per_dz.x;
      float tx2 = (bmax.x - gf0.x) / ray_dgf_per_dz.x;
      t_enter = max(t_enter, min(tx1, tx2));
      t_exit = min(t_exit, max(tx1, tx2));
    }
    if (!miss) {
      if (abs(ray_dgf_per_dz.y) < 1e-7) {
        if (gf0.y < bmin.y || gf0.y > bmax.y) miss = true;
      } else {
        float ty1 = (bmin.y - gf0.y) / ray_dgf_per_dz.y;
        float ty2 = (bmax.y - gf0.y) / ray_dgf_per_dz.y;
        t_enter = max(t_enter, min(ty1, ty2));
        t_exit = min(t_exit, max(ty1, ty2));
      }
    }
    if (miss || t_enter > t_exit) {
      outColor = vec4(0.055, 0.067, 0.086, 1.0);
      return;
    }
    i_start = max(0, int(floor(t_enter / step_dz)) - 1);
    i_end = min(step_count, int(ceil(t_exit / step_dz)) + 1);
  }

  bool hit = false;
  float hit_z = z_lo;
  float hit_wet = 0.0;
  vec2 hit_w = vec2(0.0);
  float z_prev = z_hi + step_dz;
  float h_prev = z_lo;
  bool prev_valid = false;

  int step_idx = i_start;
  for (int iter = 0; iter < MAX_MARCH_STEPS; iter++) {
    if (step_idx > i_end) break;
    float z_curr = z_hi - float(step_idx) * step_dz;
    vec2 w_curr = canvas_to_world_at_z(art_px, z_curr, cam_center_xy, cos_y, sin_y, squash_y, cos_p);

    if (use_pyr) {
      vec2 uv_c = world_to_uv(w_curr);
      if (uv_in_bounds(uv_c)) {
        vec2 gf = uv_c * gmax;
        int k_skip = 0;

        // L2 coarse block (B = 32.0 cells)
        const float B2 = 32.0;
        int b2x = (ray_dgf_per_dz.x < -1e-7) ? (int(ceil(gf.x / B2)) - 1) : int(floor(gf.x / B2));
        int b2y = (ray_dgf_per_dz.y < -1e-7) ? (int(ceil(gf.y / B2)) - 1) : int(floor(gf.y / B2));
        if (b2x >= 0 && b2x < l2_idims.x && b2y >= 0 && b2y < l2_idims.y) {
          float blk_max2 = texelFetch(pyr_l2_tex, ivec2(b2x, b2y), 0).r;
          if (z_curr > blk_max2) {
            float dx_edge = (ray_dgf_per_dz.x > 1e-7) ? ((float(b2x + 1) * B2 - gf.x - 1e-3) / ray_dgf_per_dz.x)
              : ((ray_dgf_per_dz.x < -1e-7) ? ((float(b2x) * B2 - gf.x + 1e-3) / ray_dgf_per_dz.x) : 1e9);
            float dy_edge = (ray_dgf_per_dz.y > 1e-7) ? ((float(b2y + 1) * B2 - gf.y - 1e-3) / ray_dgf_per_dz.y)
              : ((ray_dgf_per_dz.y < -1e-7) ? ((float(b2y) * B2 - gf.y + 1e-3) / ray_dgf_per_dz.y) : 1e9);
            float dz_exit = max(0.0, min(dx_edge, dy_edge));
            float dz_vert = max(0.0, z_curr - blk_max2 - 1e-3);
            float dz_safe = min(dz_exit, dz_vert);
            k_skip = int(floor(max(0.0, dz_safe) / step_dz));
          }
        }

        // L1 fine block (B = 8.0 cells) — only if L2 did not skip
        if (k_skip == 0) {
          const float B1 = 8.0;
          int b1x = (ray_dgf_per_dz.x < -1e-7) ? (int(ceil(gf.x / B1)) - 1) : int(floor(gf.x / B1));
          int b1y = (ray_dgf_per_dz.y < -1e-7) ? (int(ceil(gf.y / B1)) - 1) : int(floor(gf.y / B1));
          if (b1x >= 0 && b1x < l1_idims.x && b1y >= 0 && b1y < l1_idims.y) {
            float blk_max1 = texelFetch(pyr_l1_tex, ivec2(b1x, b1y), 0).r;
            if (z_curr > blk_max1) {
              float dx_edge = (ray_dgf_per_dz.x > 1e-7) ? ((float(b1x + 1) * B1 - gf.x - 1e-3) / ray_dgf_per_dz.x)
                : ((ray_dgf_per_dz.x < -1e-7) ? ((float(b1x) * B1 - gf.x + 1e-3) / ray_dgf_per_dz.x) : 1e9);
              float dy_edge = (ray_dgf_per_dz.y > 1e-7) ? ((float(b1y + 1) * B1 - gf.y - 1e-3) / ray_dgf_per_dz.y)
                : ((ray_dgf_per_dz.y < -1e-7) ? ((float(b1y) * B1 - gf.y + 1e-3) / ray_dgf_per_dz.y) : 1e9);
              float dz_exit = max(0.0, min(dx_edge, dy_edge));
              float dz_vert = max(0.0, z_curr - blk_max1 - 1e-3);
              float dz_safe = min(dz_exit, dz_vert);
              k_skip = int(floor(max(0.0, dz_safe) / step_dz));
            }
          }
        }

        if (k_skip >= 1) {
          step_idx += k_skip;
          prev_valid = false;
          continue;
        }
      }
    }

    vec2 hw = sample_height_wet_raw(w_curr);
    if (hw.x > -1e4) {
      float h_curr = hw.x;
      if (h_curr >= z_curr) {
        hit = true;
        hit_wet = hw.y;
        if (step_idx > 0 && prev_valid) {
          float z_hi_b = z_prev;
          float h_hi_b = h_prev;
          float z_lo_b = z_curr;
          float h_lo_b = h_curr;
          float z_mid = 0.5 * (z_hi_b + z_lo_b);
          vec2 w_mid = canvas_to_world_at_z(art_px, z_mid, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
          vec2 hw_mid = sample_height_wet_raw(w_mid);
          if (hw_mid.x > -1e4) {
            if (hw_mid.x >= z_mid) {
              z_lo_b = z_mid;
              h_lo_b = hw_mid.x;
              hit_wet = hw_mid.y;
            } else {
              z_hi_b = z_mid;
              h_hi_b = hw_mid.x;
            }
          }
          float f_hi = h_hi_b - z_hi_b;
          float f_lo = h_lo_b - z_lo_b;
          float t_cross = clamp(-f_hi / max(0.001, f_lo - f_hi), 0.0, 1.0);
          hit_z = mix(z_hi_b, z_lo_b, t_cross);
          hit_w = canvas_to_world_at_z(art_px, hit_z, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
          vec2 hw_hit = sample_height_wet_raw(hit_w);
          if (hw_hit.x > -1e4) hit_wet = hw_hit.y;
        } else {
          hit_z = h_curr;
          hit_w = w_curr;
        }
        break;
      }
      prev_valid = true;
      h_prev = h_curr;
    } else {
      prev_valid = false;
    }
    z_prev = z_curr;
    step_idx += 1;
  }

  if (!hit) {
    outColor = vec4(0.055, 0.067, 0.086, 1.0);
    return;
  }

  bool is_water = false;
  float water_depth = 0.0;
  if (hit_z < water_level_z && hit_wet >= 0.5) {
    is_water = true;
    vec2 w_water = canvas_to_world_at_z(art_px, water_level_z, cam_center_xy, cos_y, sin_y, squash_y, cos_p);
    vec2 hw_w = sample_height_wet_raw(w_water);
    if (hw_w.x > -1e4 && hw_w.y >= 0.5 && hw_w.x < water_level_z) {
      hit_w = w_water;
      water_depth = max(0.0, water_level_z - hw_w.x);
    } else {
      water_depth = max(0.0, water_level_z - hit_z);
    }
    hit_z = water_level_z;
  }

  vec3 n_w = vec3(0.0, 0.0, 1.0);
  float slope_mag = 0.0;
  float wall_n_blend = 0.0;
  float local_max_h = hit_z;
  if (!is_water) {
    float eps = max(1.0, cell_size_vox * 0.25);
    float h_xp = sample_height_wet_raw(hit_w + vec2(eps, 0.0)).x;
    float h_xm = sample_height_wet_raw(hit_w - vec2(eps, 0.0)).x;
    float h_yp = sample_height_wet_raw(hit_w + vec2(0.0, eps)).x;
    float h_ym = sample_height_wet_raw(hit_w - vec2(0.0, eps)).x;
    if (h_xp < -1e4) h_xp = hit_z;
    if (h_xm < -1e4) h_xm = hit_z;
    if (h_yp < -1e4) h_yp = hit_z;
    if (h_ym < -1e4) h_ym = hit_z;
    local_max_h = max(hit_z, max(max(h_xp, h_xm), max(h_yp, h_ym)));
    vec2 g = vec2(h_xm - h_xp, h_ym - h_yp);
    slope_mag = length(g) / max(1.0, 2.0 * eps);
    wall_n_blend = smoothstep(0.35, 0.90, slope_mag);
    if (dot(g, g) > 1e-4) {
      vec3 wall_n = normalize(vec3(normalize(g), 0.12));
      n_w = normalize(mix(vec3(0.0, 0.0, 1.0), wall_n, wall_n_blend));
    }
  }
  bool is_cliff_face = (!is_water) && (slope_mag >= 0.45);

  // v1.7.0 C2: Hoist FoW evaluation BEFORE WAVE_SONIC and lighting (zero SHROUD/EXPLORED leaks!)
  bool fow_is_vis = true;
  bool fow_is_exp = true;
  if (fow_enabled) {
    vec2 fv = sample_fow_presplit(hit_w);
    float d_fow = bayer4x4(art_ipx);
    fow_is_vis = fv.y >= d_fow;
    fow_is_exp = fv.x >= d_fow;
  }

  vec2 wp_s = floor(snap_xy(hit_w) / max(0.5, voxel_snap_xy));

  // v1.7.0 C2: WAVE_SONIC (kind == 1) ramp-safe ground refraction (strictly gated on fow_is_vis)
  vec2 shade_w = hit_w;
  vec3 sonic_shimmer_col = vec3(0.0);
  float sonic_shimmer_amt = 0.0;
  if (u_tactical_wave_count > 0 && fow_is_vis) {
    vec2 sonic_disp = vec2(0.0);
    int wcnt_t = clamp(u_tactical_wave_count, 0, 4);
    for (int wi = 0; wi < 4; wi++) {
      if (wi >= wcnt_t) break;
      vec4 wpar = u_tactical_wave_params[wi];
      int wkind = int(floor(wpar.x + 0.5));
      if (wkind != 1) continue;
      vec4 wp01 = u_tactical_wave_p0_p1[wi];
      vec4 wci = u_tactical_wave_col_int[wi];
      if (wci.a <= 0.001) continue;
      vec2 orig_xy = wp01.xy;
      vec2 raw_dir = wp01.zw;
      float d_len = length(raw_dir);
      if (d_len <= 1e-4) continue;
      vec2 dir_xy = raw_dir / d_len;
      vec2 perp_xy = vec2(-dir_xy.y, dir_xy.x);
      float front_d = wpar.y;
      float band_hw = max(2.0, wpar.z);
      float amp = wpar.w;
      if (amp <= 0.001) continue;
      vec2 rel = hit_w - orig_xy;
      float along = dot(rel, dir_xy);
      float across = dot(rel, perp_xy);
      float band_u = (along - front_d) / band_hw;
      if (abs(band_u) > 1.0) continue;
      float lat_lim = max(band_hw * 2.0, front_d * 0.45 + band_hw);
      if (abs(across) > lat_lim) continue;
      float h_orig = sample_height_wet_raw(orig_xy).x;
      if (h_orig <= -1e4) continue;
      float hm1 = sample_height_wet_raw(mix(orig_xy, hit_w, 0.33)).x;
      float hm2 = sample_height_wet_raw(mix(orig_xy, hit_w, 0.67)).x;
      float b1 = (hm1 > -1e4) ? max(0.0, hm1 - mix(h_orig, hit_z, 0.33)) : 0.0;
      float b2 = (hm2 > -1e4) ? max(0.0, hm2 - mix(h_orig, hit_z, 0.67)) : 0.0;
      float ramp_pass = smoothstep(10.0, 2.5, max(b1, b2));
      float cliff_pass = (1.0 - wall_n_blend) * ramp_pass;
      if (cliff_pass <= 0.001) continue;
      float band_env = smoothstep(1.0, 0.0, abs(band_u));
      float lat_env = smoothstep(lat_lim, lat_lim * 0.45, abs(across));
      float env = band_env * lat_env * cliff_pass;
      float osc = sin(band_u * 6.2831853);
      sonic_disp += dir_xy * (osc * amp * env);
      float shim = smoothstep(0.35, 0.98, abs(osc)) * env * wci.a;
      if (shim > sonic_shimmer_amt) {
        sonic_shimmer_amt = shim;
        sonic_shimmer_col = wci.rgb;
      }
    }
    if (length(sonic_disp) > 1e-4) {
      vec2 refr_w = snap_xy(hit_w + sonic_disp);
      bool refr_ok = uv_in_bounds(world_to_uv(refr_w));
      if (refr_ok && fow_enabled) {
        if (sample_fow_presplit(refr_w).y < 0.5) refr_ok = false;
      }
      if (refr_ok) {
        vec2 hw_r = sample_height_wet_raw(refr_w);
        if (hw_r.x <= -1e4) {
          refr_ok = false;
        } else {
          bool r_is_water = (hw_r.y >= 0.5 && hw_r.x < water_level_z);
          if (r_is_water != is_water || abs(hw_r.x - hit_z) > 4.0) refr_ok = false;
        }
      }
      if (refr_ok) shade_w = refr_w;
    }
  }
  vec2 shade_wp_s = floor(snap_xy(shade_w) / max(0.5, voxel_snap_xy));

  vec3 albedo = biome_c0;
  if (is_water) {
    bool use_enh = water_enhanced;
    if (use_enh && u_water_wipe_x > 0.001 && gl_FragCoord.x < u_water_wipe_x * u_vp.x) {
      use_enh = false;
    }
    if (!use_enh) {
      float depth_t = clamp(water_depth / 14.0, 0.0, 1.0);
      albedo = mix(water_shallow_rgb, water_deep_rgb, depth_t);
      float t_w = animate_water ? time_sec : 0.0;
      float flow = sin(shade_wp_s.x * 0.14 + t_w * 1.1) * 1.7 + sin(shade_wp_s.x * 0.07 - t_w * 0.6) * 0.9;
      float w1 = sin(shade_wp_s.y * 0.42 + flow - t_w * 1.8);
      float w2 = sin(shade_wp_s.y * 0.22 - shade_wp_s.x * 0.06 + t_w * 1.2);
      float ripple = w1 * 0.65 + w2 * 0.35;
      float glint = step(0.84, ripple) * step(0.52, hash21(vec2(floor(shade_wp_s.x * 0.25), floor(shade_wp_s.y * 0.5))));
      if (glint > 0.5) albedo = mix(albedo, foam_rgb, 0.28);
      else if (ripple > 0.58) albedo = mix(albedo, water_shallow_rgb * 1.16, 0.32);
      else if (ripple < -0.58) albedo *= 0.92;
      float foam_edge = 1.9 + 0.5 * sin(shade_wp_s.y * 0.45 + shade_wp_s.x * 0.25 + t_w * 2.2);
      if (water_depth < foam_edge) {
        float f_amt = smoothstep(foam_edge, 0.2, water_depth);
        albedo = mix(albedo, foam_rgb, 0.72 * f_amt);
      }
    } else {
      float depth_t = clamp(water_depth / 14.0, 0.0, 1.0);
      float ql = water_quantize_levels;
      albedo = mix(water_shallow_rgb, water_deep_rgb, crush(depth_t, ql));
      float t_w = animate_water ? time_sec : 0.0;

      // L6 pre-eval (bit 5): curved sailed-path wake feeds flux into L3 wavelets & foam into albedo
      vec2 wake_res = ((water_layers_mask & 32) != 0 && u_wake_slot_count > 0)
        ? eval_water_wakes(shade_w, shade_wp_s, t_w)
        : vec2(0.0);

      // L1 (bit 0): Subsurface Bed Refraction
      if ((water_layers_mask & 1) != 0 && bed_refraction_strength > 0.001) {
        float shore_fade = smoothstep(0.0, 2.5, water_depth);
        vec2 refr_off = vec2(
          sin(shade_wp_s.y * 0.24 + t_w * 1.9),
          cos(shade_wp_s.x * 0.21 - t_w * 1.5)
        ) * (bed_refraction_strength * 2.4 * shore_fade);
        vec2 bed_w = shade_w + refr_off;
        vec2 hw_bed = sample_height_wet_raw(bed_w);
        if (hw_bed.x > -1e4 && hw_bed.y >= 0.5 && hw_bed.x < water_level_z) {
          vec4 sp_bed = sample_splat_at(bed_w);
          float bsum = sp_bed.r + sp_bed.g + sp_bed.b + sp_bed.a;
          vec3 bed_col = biome_c0;
          if (bsum > 0.001) {
            bed_col = (biome_c0 * sp_bed.r + biome_c1 * sp_bed.g + biome_c2 * sp_bed.b + biome_c3 * sp_bed.a) / bsum;
          }
          vec2 bed_wp_s = floor(snap_xy(bed_w) / max(0.5, voxel_snap_xy));
          float bed_grain = (hash21(bed_wp_s) - 0.5) * 0.04;
          bed_col = clamp(bed_col * 0.72 + bed_grain, 0.0, 1.0);
          float refr_w = clamp(exp(-water_depth * 0.22) * bed_refraction_strength, 0.0, 0.92);
          albedo = mix(albedo, bed_col, refr_w);
        }
      }

      // L2 (bit 1): Warped Voronoi Caustics (shallow water only)
      if ((water_layers_mask & 2) != 0 && water_depth < 12.0 && caustics_strength > 0.001) {
        float ca_mask = smoothstep(12.0, 1.0, water_depth) * smoothstep(0.0, 0.8, water_depth);
        float ca_val = warped_voronoi_caustics(shade_wp_s, t_w);
        vec3 ca_col = clamp(mix(water_shallow_rgb * 1.45, foam_rgb, 0.45), 0.0, 1.0);
        albedo = mix(albedo, ca_col, clamp(ca_val * ca_mask * caustics_strength, 0.0, 0.85));
      }

      // L3 (bit 2): Quantized Pixel Wavelets + wake flux boost
      float eff_ripple = clamp(ripple_strength + wake_res.y * 0.45, 0.0, 1.0);
      bool has_wavelets = (water_layers_mask & 4) != 0 && eff_ripple > 0.001;
      float wavelet_h = 0.5;
      vec2 wavelet_grad = vec2(0.0);
      if (has_wavelets) {
        float w_a = sin(shade_wp_s.x * 0.28 + shade_wp_s.y * 0.14 - t_w * 1.75) * 0.50;
        float w_b = sin(-shade_wp_s.x * 0.19 + shade_wp_s.y * 0.36 + t_w * 1.35) * 0.32;
        float w_c = cos(shade_wp_s.x * 0.43 - shade_wp_s.y * 0.29 - t_w * 2.40) * 0.18;
        wavelet_h = crush(clamp(0.5 + 0.5 * (w_a + w_b + w_c), 0.0, 1.0), ql);

        float w_ax = sin((shade_wp_s.x + 1.0) * 0.28 + shade_wp_s.y * 0.14 - t_w * 1.75) * 0.50
          + sin(-(shade_wp_s.x + 1.0) * 0.19 + shade_wp_s.y * 0.36 + t_w * 1.35) * 0.32
          + cos((shade_wp_s.x + 1.0) * 0.43 - shade_wp_s.y * 0.29 - t_w * 2.40) * 0.18;
        float w_ay = sin(shade_wp_s.x * 0.28 + (shade_wp_s.y + 1.0) * 0.14 - t_w * 1.75) * 0.50
          + sin(-shade_wp_s.x * 0.19 + (shade_wp_s.y + 1.0) * 0.36 + t_w * 1.35) * 0.32
          + cos(shade_wp_s.x * 0.43 - (shade_wp_s.y + 1.0) * 0.29 - t_w * 2.40) * 0.18;
        float wx_q = crush(clamp(0.5 + 0.5 * w_ax, 0.0, 1.0), ql);
        float wy_q = crush(clamp(0.5 + 0.5 * w_ay, 0.0, 1.0), ql);
        wavelet_grad = vec2(wavelet_h - wx_q, wavelet_h - wy_q);

        float crest = smoothstep(0.62, 0.92, wavelet_h);
        float trough = smoothstep(0.38, 0.08, wavelet_h);
        albedo = mix(albedo, clamp(water_shallow_rgb * 1.24, 0.0, 1.0), crest * eff_ripple * 0.48);
        albedo = mix(albedo, albedo * 0.84, trough * eff_ripple * 0.42);
      }

      // L4 (bit 3): Concentric Shore Lapping Rings
      if ((water_layers_mask & 8) != 0 && shore_foam_rings > 0.01) {
        float wobble = sin(shade_wp_s.y * 0.33 + shade_wp_s.x * 0.27 + t_w * 2.1) * 0.38
          + cos(shade_wp_s.x * 0.19 - shade_wp_s.y * 0.23 - t_w * 1.4) * 0.24;
        float shore_d = max(0.0, water_depth + wobble);
        float ring_span = max(2.2, shore_foam_rings * 1.85);
        float rim = smoothstep(1.45, 0.25, water_depth + wobble * 0.5);
        albedo = mix(albedo, foam_rgb, rim * 0.82);
        if (shore_d < ring_span) {
          float ring_env = smoothstep(ring_span, 0.4, shore_d);
          float phase = shore_d * (shore_foam_rings / max(1.0, ring_span * 0.45)) - t_w * 1.65;
          float band = smoothstep(0.62, 0.88, sin(phase * 6.2831853));
          float band_q = crush(band * ring_env, max(2.0, ql));
          albedo = mix(albedo, foam_rgb, band_q * 0.58);
        }
      }

      // L5 (bit 4): Pulsing Pixel Sun Glint aligned to sun_dir_world.xy on wave crests
      if ((water_layers_mask & 16) != 0) {
        vec2 s_xy = sun_dir_world.xy;
        float s_len = length(s_xy);
        vec2 s_dir = (s_len > 1e-4) ? (s_xy / s_len) : vec2(0.7071, -0.7071);
        float wg_len = length(wavelet_grad);
        float sun_align = (wg_len > 1e-4)
          ? clamp(0.5 + 0.5 * dot(wavelet_grad / wg_len, s_dir), 0.0, 1.0)
          : (0.55 + 0.45 * sin(dot(shade_wp_s, s_dir) * 0.22 - t_w * 2.2));
        float crest_src = has_wavelets ? wavelet_h : (0.5 + 0.5 * eval_water_wave_z(shade_w, t_w, 1.0));
        float sparkle_cell = hash21(floor(shade_wp_s * 0.5) + vec2(floor(t_w * 2.5), floor(t_w * 1.7)));
        float pulse = 0.5 + 0.5 * sin(t_w * 3.8 + shade_wp_s.x * 0.37 - shade_wp_s.y * 0.29);
        float crest_gate = smoothstep(0.60, 0.86, crest_src);
        float glint_mask = step(0.82, sparkle_cell) * step(0.45, pulse) * crest_gate * smoothstep(0.35, 0.90, sun_align);
        albedo = mix(albedo, mix(foam_rgb, vec3(1.0, 0.98, 0.92), 0.65), glint_mask * (0.45 + 0.50 * pulse));
      }

      // L6 (bit 5): Quantized curved wake foam composite
      if (wake_res.x > 0.01) {
        float wake_q = crush(wake_res.x, max(2.0, ql));
        albedo = mix(albedo, foam_rgb, clamp(wake_q * 0.90, 0.0, 0.92));
      }

      // Subtle water surface normal tilt (<= 0.18 slope) from quantized wavelet gradient
      if (length(wavelet_grad) > 1e-4) {
        vec2 g_tilt = wavelet_grad * (1.2 * eff_ripple);
        float g_len = length(g_tilt);
        if (g_len > 0.18) g_tilt *= (0.18 / g_len);
        n_w = normalize(vec3(g_tilt, 1.0));
      }
    }
  } else {
    vec4 sp = sample_splat_at(shade_w);
    float wsum = sp.r + sp.g + sp.b + sp.a;
    vec3 ground_col = biome_c0;
    if (wsum > 0.001) {
      ground_col = (biome_c0 * sp.r + biome_c1 * sp.g + biome_c2 * sp.b + biome_c3 * sp.a) / wsum;
    }
    float grain = (hash21(shade_wp_s) - 0.5) * 0.032;
    float macro = (sin(shade_wp_s.x * 0.09) * cos(shade_wp_s.y * 0.09)) * 0.025;
    ground_col = clamp(ground_col + grain + macro, 0.0, 1.0);
    if (is_cliff_face) {
      float band_h = max(1.8, voxel_step_z * 2.4);
      float strata_id = floor(hit_z / band_h);
      float strata_var = hash21(vec2(strata_id, 17.3));
      float strata_seam = smoothstep(0.18, 0.0, fract(hit_z / band_h));
      vec3 rock_base = mix(biome_c3, strata_dark_rgb, 0.14 + 0.24 * strata_var);
      rock_base = mix(rock_base, strata_dark_rgb, strata_seam * 0.22);
      rock_base = clamp(rock_base + grain * 0.65, 0.0, 1.0);
      float face_ao = mix(1.0, 0.84, clamp((local_max_h - hit_z) / 14.0, 0.0, 1.0));
      rock_base *= face_ao;
      float rock_mask = smoothstep(0.45, 1.15, slope_mag);
      albedo = mix(ground_col, rock_base, rock_mask);
    } else {
      albedo = ground_col;
      if (sp.b > 0.35) {
        float pebble = (hash21(shade_wp_s + vec2(9.1, 3.7)) - 0.5) * 0.05;
        albedo = clamp(mix(albedo, biome_c2, 0.65) + pebble, 0.0, 1.0);
      }
    }
    float tread_val = 0.0;
    if (tread_enabled && !is_cliff_face && sp.b <= 0.35) {
      tread_val = sample_tread_at(shade_w);
      if (tread_val > 0.01) {
        vec3 tread_col = mix(albedo * 0.48, strata_dark_rgb * 0.72, 0.35);
        albedo = mix(albedo, tread_col, clamp(tread_val * 0.72, 0.0, 0.72));
      }
    }
    float scorch = sample_scorch_at(shade_w);
    if (scorch > 0.01) {
      albedo = mix(albedo, vec3(0.09, 0.08, 0.07), clamp(scorch * 0.85, 0.0, 0.88));
    }

    // v1.6.5 F3: Interactive pixel-art grass blades & unified air-field deflection (0 B VRAM)
    if (grass_enhanced && !is_cliff_face && sp.r > 0.35 && sp.b <= 0.35 && scorch <= 0.15) {
      float flatten = clamp(tread_val * 1.15, 0.0, 1.0);
      float stand = 1.0 - flatten * 0.85;
      float blade_h = clamp(grass_blade_height_px, 1.0, 6.0);
      float gain = clamp(grass_bend_gain, 0.0, 3.0);
      float active_thr = 1.0 - clamp(grass_density, 0.0, 1.0);
      float max_bend = blade_h * 0.95 + 0.5;
      vec2 base_air = eval_air_force_xy(hit_w, u_air_time_sec, 0.0);
      vec2 up_dir = vec2(-sin_y, -cos_y);
      vec2 sun_opp = (length(sun_dir_world.xy) > 1e-4) ? -normalize(sun_dir_world.xy) : vec2(-0.7071, 0.7071);

      vec2 tuft_cell = floor(wp_s / 3.0);
      bool hit_blade = false;
      bool hit_shadow = false;
      float best_u = -1.0;
      float best_var = 0.0;
      vec2 best_bend = vec2(0.0);

      for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
          vec2 nc = tuft_cell + vec2(float(dx), float(dy));
          float nh = hash21(nc + vec2(3.17, 7.91));
          if (nh < active_thr) continue;
          vec2 anchor = nc * 3.0 + vec2(
            0.5 + floor(hash21(nc + vec2(11.3, 2.7)) * 2.0),
            0.5 + floor(hash21(nc + vec2(5.1, 13.9)) * 2.0)
          );
          float gust_var = 1.0 + 0.18 * u_wind_gust_strength * sin(u_air_time_sec * u_wind_gust_freq * 6.2831853 + nc.x * 0.71 + nc.y * 0.53 + nh * 6.2831853);
          vec2 air_f = base_air * gust_var;
          vec2 raw_bend = air_f * (0.28 * gain * stand * (blade_h / 3.0));
          float blen = length(raw_bend);
          vec2 bend_px = (blen > max_bend && blen > 1e-4) ? (raw_bend * (max_bend / blen)) : raw_bend;

          float eff_h = max(0.6, blade_h * (0.65 + 0.45 * hash21(nc + vec2(29.1, 1.3))) * stand);
          float upright_h = eff_h * clamp(1.0 - length(bend_px) / max(1.0, blade_h * 1.45), 0.22, 1.0);
          vec2 tip_off = up_dir * (upright_h * 0.65) + bend_px;
          vec2 rel = (wp_s + vec2(0.5)) - anchor;

          vec2 sh_px = floor(anchor + sun_opp * 0.8 + bend_px * 0.25);
          if (all(equal(wp_s, sh_px))) {
            hit_shadow = true;
          }

          float seg_l2 = dot(tip_off, tip_off);
          float u = (seg_l2 > 1e-4) ? clamp(dot(rel, tip_off) / seg_l2, 0.0, 1.0) : 0.0;
          vec2 closest = tip_off * u;
          float d_px = length(rel - closest);
          if (d_px <= 0.62 && u > best_u) {
            hit_blade = true;
            best_u = u;
            best_var = nh;
            best_bend = bend_px;
          }
        }
      }

      if (hit_shadow && !hit_blade) {
        albedo *= mix(0.76, 0.90, flatten);
      }
      if (hit_blade) {
        vec3 g_root = mix(biome_c0, biome_c1, 0.45) * 0.74;
        vec3 g_mid = mix(biome_c0 * 0.92, biome_c1 * 1.08, 0.55);
        vec3 g_tip = clamp(mix(biome_c0, biome_c1, 0.50) * 1.28 + vec3(0.03, 0.05, 0.01), 0.0, 1.0);
        vec3 blade_col = (best_u < 0.5)
          ? mix(g_root, g_mid, best_u * 2.0)
          : mix(g_mid, g_tip, (best_u - 0.5) * 2.0);
        blade_col = clamp(blade_col + (best_var - 0.5) * 0.08, 0.0, 1.0);
        if (flatten > 0.01) {
          vec3 crushed_col = mix(blade_col * 0.58, strata_dark_rgb, 0.40);
          blade_col = mix(blade_col, crushed_col, flatten * 0.85);
        }
        albedo = mix(albedo, blade_col, clamp(0.78 + 0.20 * best_u, 0.0, 0.98));

        vec2 g_tilt = best_bend * (0.09 * best_u * stand);
        float gt_len = length(g_tilt);
        if (gt_len > 0.14) {
          g_tilt *= (0.14 / gt_len);
        }
        if (gt_len > 1e-4) {
          n_w = normalize(vec3(g_tilt, 1.0));
        }
      }
    }
  }

  float l_len = length(sun_dir_world);
  vec3 l_unit = (l_len > 1e-4) ? (sun_dir_world / l_len) : vec3(0.390, -0.390, 0.834);
  float ndotl = max(0.0, dot(n_w, l_unit));
  float shadow_occ = 0.0;
  if (shadow_strength > 0.001 && l_unit.z > 0.05) {
    vec3 s_origin = vec3(hit_w, hit_z + 0.5 * max(0.5, voxel_step_z));
    if (wall_n_blend > 0.1) s_origin.xy += n_w.xy * max(1.0, cell_size_vox * 0.25) * wall_n_blend;
    float s_step = max(1.5, cell_size_vox * 0.45);
    for (int s = 1; s <= SHADOW_MARCH_STEPS; s++) {
      vec3 sp_pos = s_origin + l_unit * (float(s) * s_step);
      vec2 s_hw = sample_height_wet_raw(sp_pos.xy);
      if (s_hw.x < -1e4) break;
      if (s_hw.x > sp_pos.z + 0.35) {
        shadow_occ = 1.0;
        break;
      }
    }
  }

  bool use_vpl = (vpl_light_steps >= 2);
  int eff_bands = use_vpl ? 0 : shading_bands;

  float ndotl_lit = ndotl * (1.0 - shadow_occ * clamp(shadow_strength, 0.0, 1.0));
  if (eff_bands > 1) {
    ndotl_lit = quantize_light_scalar(ndotl_lit, eff_bands, bayer4x4(art_ipx));
  }
  float wall_amb = mix(1.0, 0.86, wall_n_blend);
  float sun_mul = (0.62 + 0.52 * ndotl_lit) * wall_amb;
  vec3 rgb = albedo * sun_mul;

  // v1.7.0 C2: Chroma-preserving classic VPL stepped lighting (bypasses Bayer dither when >= 2)
  if (use_vpl) {
    vec3 pt_light = vec3(0.0);
    vec3 sl_light = vec3(0.0);
    if (fow_is_vis) {
      if (u_point_light_count > 0) {
        pt_light = eval_unified_point_lights(vec3(hit_w, hit_z), n_w, 0, 0.0);
      }
      if (u_searchlight_count > 0) {
        sl_light = eval_searchlights(vec3(hit_w, hit_z), n_w);
      }
    }
    vec3 lit = vec3(sun_mul) + (pt_light + sl_light);
    float lum = dot(lit, vec3(0.299, 0.587, 0.114));
    float half_s = float(vpl_light_steps) * 0.5;
    float q = floor(clamp(lum, 0.0, 2.0) * half_s + 0.5) / half_s;
    lit *= (q / max(1e-4, lum));
    rgb = albedo * lit;
  }

  if (hue_shift_strength > 0.001) {
    float eff_str = clamp(hue_shift_strength, 0.0, 1.0);
    vec3 ok = rgb_to_oklab(clamp(rgb, 0.0, 1.0));
    float L = clamp(ok.x, 0.0, 1.0);
    float env = 4.0 * L * (1.0 - L);
    float le = clamp(ndotl_lit, 0.0, 1.0);
    float sh_w = pow(max(0.0, 1.0 - le), 1.4);
    float hi_w = smoothstep(0.55, 1.0, le);
    ok.y += (eff_str * env) * (0.012 * hi_w - 0.008 * sh_w);
    ok.z += (eff_str * env) * (0.032 * hi_w - 0.036 * sh_w);
    ok.yz *= (1.0 + 0.12 * eff_str * (4.0 * le * (1.0 - le)));
    rgb = oklab_to_srgb(ok);
  }

  // v1.6.0 U1 / v1.7.0 C2: Unified Dynamic Point Lights & Searchlights (default vpl_light_steps < 2 path verbatim)
  if (!use_vpl && fow_is_vis) {
    if (u_point_light_count > 0) {
      float pt_dither = (shading_bands > 1) ? bayer4x4(art_ipx) : 0.0;
      rgb += albedo * eval_unified_point_lights(vec3(hit_w, hit_z), n_w, shading_bands, pt_dither);
    }
    if (u_searchlight_count > 0) {
      rgb += albedo * eval_searchlights(vec3(hit_w, hit_z), n_w);
    }
  }

  if (fow_enabled) {
    if (!fow_is_exp) rgb *= vec3(0.11, 0.135, 0.175);
    else if (!fow_is_vis) rgb *= vec3(0.44, 0.51, 0.61);
  }

  if (u_ring_count > 0 && fow_is_exp) {
    int rcnt = clamp(u_ring_count, 0, 16);
    for (int ri = 0; ri < 16; ri++) {
      if (ri >= rcnt) break;
      vec4 rpr = u_ring_pos_rad_w[ri];
      vec4 rci = u_ring_col_style[ri];
      float rad = rpr.z;
      float lw = max(0.25, rpr.w);
      float r_alpha = abs(rci.a);
      if (rad <= 0.01 || r_alpha <= 0.001) continue;
      vec2 rd = hit_w - rpr.xy;
      float rdist = length(rd);
      if (abs(rdist - rad) <= lw * 0.5) {
        bool draw_px = true;
        if (rci.a < 0.0) {
          float ang = atan(rd.y, rd.x);
          float segs = max(8.0, round(rad * 0.35));
          draw_px = fract((ang / 6.2831853 + 0.5) * segs) < 0.55;
        }
        if (draw_px) rgb = mix(rgb, rci.rgb, clamp(r_alpha, 0.0, 1.0));
      }
    }
  }

  // v1.7.0 C2: Sonic wave rim shimmer & WAVE_LASER (kind == 2), strictly gated on fow_is_vis
  if (fow_is_vis) {
    if (sonic_shimmer_amt > 0.001) {
      rgb = mix(rgb, mix(rgb, sonic_shimmer_col, 0.65) + sonic_shimmer_col * 0.25, clamp(sonic_shimmer_amt * 0.55, 0.0, 0.85));
    }
    if (u_tactical_wave_count > 0) {
      vec2 q_w = snap_xy(hit_w);
      int wcnt_l = clamp(u_tactical_wave_count, 0, 4);
      for (int wi = 0; wi < 4; wi++) {
        if (wi >= wcnt_l) break;
        vec4 wpar = u_tactical_wave_params[wi];
        int wkind = int(floor(wpar.x + 0.5));
        if (wkind != 2) continue;
        vec4 wp01 = u_tactical_wave_p0_p1[wi];
        vec4 wci = u_tactical_wave_col_int[wi];
        float fade = clamp(wpar.w, 0.0, 1.0);
        if (fade <= 0.001 || wci.a <= 0.001) continue;
        vec2 p0 = wp01.xy;
        vec2 p1 = wp01.zw;
        vec2 seg = p1 - p0;
        float seg_l2 = dot(seg, seg);
        float u = (seg_l2 > 1e-4) ? clamp(dot(q_w - p0, seg) / seg_l2, 0.0, 1.0) : 0.0;
        float d = length(q_w - (p0 + seg * u));
        float core_w = max(0.25, wpar.y);
        float halo_w = max(core_w + 0.5, wpar.z);
        if (d <= core_w) {
          vec3 core_col = mix(wci.rgb, vec3(1.0, 0.98, 0.96), 0.78);
          rgb = mix(rgb, core_col, clamp(fade * wci.a, 0.0, 1.0));
        } else if (d <= halo_w) {
          float ht = 1.0 - (d - core_w) / max(1e-4, halo_w - core_w);
          float h_step = floor(clamp(ht, 0.0, 1.0) * 3.0 + 0.5) / 3.0;
          rgb = mix(rgb, wci.rgb, clamp(h_step * 0.65 * fade * wci.a, 0.0, 0.85));
        }
      }
    }
  }

  if (water_enhanced && u_water_wipe_x > 0.001 && abs(gl_FragCoord.x - u_water_wipe_x * u_vp.x) <= 0.55) {
    rgb = vec3(0.94, 0.99, 1.0);
  }

  outColor = vec4(clamp(rgb, 0.0, 1.0), 1.0);
}
`;

function compileShader(gl, type, src) {
  const sh = gl.createShader(type);
  gl.shaderSource(sh, src);
  gl.compileShader(sh);
  if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
    const info = gl.getShaderInfoLog(sh) || "Shader compile failed";
    gl.deleteShader(sh);
    throw new Error(info);
  }
  return sh;
}

function linkProgram(gl, vsrc, fsrc) {
  const vs = compileShader(gl, gl.VERTEX_SHADER, vsrc);
  const fs = compileShader(gl, gl.FRAGMENT_SHADER, fsrc);
  const prog = gl.createProgram();
  gl.attachShader(prog, vs);
  gl.attachShader(prog, fs);
  gl.linkProgram(prog);
  gl.deleteShader(vs);
  gl.deleteShader(fs);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
    const info = gl.getProgramInfoLog(prog) || "Program link failed";
    gl.deleteProgram(prog);
    throw new Error(info);
  }
  return prog;
}

function configureNearestTexture(gl, tex) {
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_BASE_LEVEL, 0);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAX_LEVEL, 0);
}

// ==================== TrackBEditorGL (Interactive WebGL2 Live Viewport) ====================

export class TrackBEditorGL {
  constructor(container, callbacks = {}) {
    this.container = container;
    this.callbacks = callbacks || {};
    this.state = new TrackBEditorState();

    // Lifecycle: starts inactive until explicitly activated via setActive(true)
    this.active = false;
    this._disposed = false;
    this._contextLost = false;
    this._rafId = 0;
    this._lastTimeMs = 0;
    this._timeSec = 0;
    this._needsRender = true;
    this._width = 0;
    this._height = 0;

    this.glCanvas = null;
    this.overlayCanvas = null;
    this.overlayCtx = null;
    this.gl = null;
    this.program = null;
    this.vao = null;
    this.vbo = null;
    this.textures = {};
    this.texDims = {};
    this.uniforms = {};
    this._plPosRad = new Float32Array(MAX_POINT_LIGHTS * 4);
    this._plColInt = new Float32Array(MAX_POINT_LIGHTS * 4);
    this._slOriginCone = new Float32Array(MAX_SEARCHLIGHTS * 4);
    this._slTargetRange = new Float32Array(MAX_SEARCHLIGHTS * 4);
    this._slColInt = new Float32Array(MAX_SEARCHLIGHTS * 4);
    this._twP0P1 = new Float32Array(MAX_TACTICAL_WAVES * 4);
    this._twParams = new Float32Array(MAX_TACTICAL_WAVES * 4);
    this._twColInt = new Float32Array(MAX_TACTICAL_WAVES * 4);
    this._rgPosRadW = new Float32Array(MAX_TACTICAL_RINGS * 4);
    this._rgColStyle = new Float32Array(MAX_TACTICAL_RINGS * 4);
    this._wakeTex = null;
    this._wakeBuf = new Float32Array(MAX_WAKE_TRAIL_LEN * MAX_WAKE_SOURCES * 4);
    this._wakeSlotMeta = new Float32Array(MAX_WAKE_SOURCES * 4);
    this._wakeSlotDir = new Float32Array(MAX_WAKE_SOURCES * 4);
    this._demoPhase = 0.0;
    this._demoRegion = null;
    this._rotorPosAltStr = new Float32Array(AIR_MAX_ROTORS * 4);
    this._rotorRadGePh = new Float32Array(AIR_MAX_ROTORS * 4);
    this._blastPosAgePow = new Float32Array(AIR_MAX_BLASTS * 4);
    this._blastSpdWidDec = new Float32Array(AIR_MAX_BLASTS * 4);
    this._rotorDemoPhase = 0.0;
    this._rotorDemoAnchor = null;

    this._drag = null;
    this._hoverWorld = null;
    this._resizeObserver = null;
    this._bound = {};

    if (typeof document !== "undefined" && container) {
      this._mountDom();
      this._initGL();
      this._bindEvents();
    }
  }

  _mountDom() {
    this.container.innerHTML = "";
    this.container.style.position = "relative";
    this.container.style.overflow = "hidden";
    this.container.style.touchAction = "none";

    const glCanvas = document.createElement("canvas");
    glCanvas.style.width = "100%";
    glCanvas.style.height = "100%";
    glCanvas.style.display = "block";
    glCanvas.style.imageRendering = "pixelated";

    const ovCanvas = document.createElement("canvas");
    ovCanvas.style.position = "absolute";
    ovCanvas.style.inset = "0";
    ovCanvas.style.width = "100%";
    ovCanvas.style.height = "100%";
    ovCanvas.style.pointerEvents = "none";
    ovCanvas.style.display = "block";

    this.container.appendChild(glCanvas);
    this.container.appendChild(ovCanvas);
    this.glCanvas = glCanvas;
    this.overlayCanvas = ovCanvas;
    this.overlayCtx = ovCanvas.getContext("2d");
  }

  _initGL() {
    if (!this.glCanvas) return;
    const gl = this.glCanvas.getContext("webgl2", {
      antialias: false,
      depth: false,
      stencil: false,
      alpha: false,
      preserveDrawingBuffer: false
    });
    if (!gl) {
      this.callbacks.onError?.("WebGL2 is unavailable in this browser.");
      return;
    }
    this.gl = gl;

    let program;
    try {
      program = linkProgram(gl, VERT_SRC, FRAG_SRC);
    } catch (err) {
      this.callbacks.onError?.(`Track B WebGL2 shader compile failed: ${err.message}`);
      this.gl = null;
      return;
    }
    this.program = program;
    gl.useProgram(program);

    // Fullscreen triangle
    const vao = gl.createVertexArray();
    const vbo = gl.createBuffer();
    gl.bindVertexArray(vao);
    gl.bindBuffer(gl.ARRAY_BUFFER, vbo);
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    gl.bindVertexArray(null);
    this.vao = vao;
    this.vbo = vbo;

    const uniformNames = [
      "u_vp",
      "heights_wet_tex", "splat_tex", "scorch_tex", "fow_tex", "tread_tex", "pyr_l1_tex", "pyr_l2_tex",
      "map_min_xy", "map_size_xy", "grid_dims", "cell_size_vox", "u_z_min_vox", "u_z_max_vox", "water_level_z",
      "cam_center_xy", "cam_yaw_rad", "pitch_rad", "pixel_scale", "voxel_snap_xy", "voxel_step_z",
      "sun_dir_world", "shadow_strength", "shading_bands", "hue_shift_strength", "time_sec", "animate_water",
      "use_height_pyramid", "pyr_l1_dims", "pyr_l2_dims",
      "fow_enabled", "tread_enabled",
      "water_enhanced", "water_layers_mask", "water_quantize_levels",
      "caustics_strength", "ripple_strength", "shore_foam_rings",
      "bed_refraction_strength", "water_wave_amp", "u_water_wipe_x",
      "u_wake_slot_count", "u_wake_slot_meta", "u_wake_slot_dir", "u_wake_trail_tex",
      "grass_enhanced", "grass_density", "grass_blade_height_px", "grass_bend_gain",
      "u_air_time_sec", "u_wind_vec_xy", "u_wind_gust_strength", "u_wind_gust_freq",
      "u_rotor_count", "u_rotor_pos_alt_str", "u_rotor_rad_ge_ph",
      "u_blast_count", "u_blast_pos_age_pow", "u_blast_spd_wid_dec",
      "u_point_light_count", "u_point_light_pos_rad", "u_point_light_col_int",
      "u_searchlight_count", "u_searchlight_origin_cone", "u_searchlight_target_range", "u_searchlight_col_int",
      "vpl_light_steps",
      "u_tactical_wave_count", "u_tactical_wave_p0_p1", "u_tactical_wave_params", "u_tactical_wave_col_int",
      "u_ring_count", "u_ring_pos_rad_w", "u_ring_col_style",
      "biome_c0", "biome_c1", "biome_c2", "biome_c3",
      "water_shallow_rgb", "water_deep_rgb", "foam_rgb", "strata_dark_rgb"
    ];
    this.uniforms = {};
    for (const name of uniformNames) {
      this.uniforms[name] = gl.getUniformLocation(program, name);
    }

    // Bind exact 7 texture units matching U3+P1
    const texKeys = ["heights_wet", "splat", "scorch", "fow", "tread", "pyr_l1", "pyr_l2"];
    this.textures = {};
    this.texDims = {};
    texKeys.forEach((key, unit) => {
      const tex = gl.createTexture();
      gl.activeTexture(gl.TEXTURE0 + unit);
      configureNearestTexture(gl, tex);
      this.textures[key] = tex;
      gl.uniform1i(this.uniforms[`${key}_tex`], unit);
    });

    this._uploadPlaceholderTextures();
    // Unit 7 stays aliased to existing dummy/pyr_l2 texture until active wake sources > 0
    this._wakeTex = null;
    this.state._wakeTextureAllocated = false;
    gl.activeTexture(gl.TEXTURE7);
    gl.bindTexture(gl.TEXTURE_2D, this.textures.pyr_l2);
    gl.uniform1i(this.uniforms.u_wake_trail_tex, 7);
    if (this.state.loaded) {
      this.uploadAllTextures();
    }
    this._syncSize();
    this._needsRender = true;
  }

  _uploadPlaceholderTextures() {
    const gl = this.gl;
    if (!gl) return;
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);

    const alloc = (key, unit, ifmt, fmt, type, data) => {
      gl.activeTexture(gl.TEXTURE0 + unit);
      configureNearestTexture(gl, this.textures[key]);
      gl.texImage2D(gl.TEXTURE_2D, 0, ifmt, 1, 1, 0, fmt, type, data);
      this.texDims[key] = [1, 1];
    };
    alloc("heights_wet", 0, gl.RG32F, gl.RG, gl.FLOAT, new Float32Array([0, 0]));
    alloc("splat", 1, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array([255, 0, 0, 0]));
    alloc("scorch", 2, gl.R8, gl.RED, gl.UNSIGNED_BYTE, new Uint8Array([0]));
    alloc("fow", 3, gl.R8, gl.RED, gl.UNSIGNED_BYTE, new Uint8Array([255]));
    alloc("tread", 4, gl.R8, gl.RED, gl.UNSIGNED_BYTE, new Uint8Array([0]));
    alloc("pyr_l1", 5, gl.R32F, gl.RED, gl.FLOAT, new Float32Array([0.05]));
    alloc("pyr_l2", 6, gl.R32F, gl.RED, gl.FLOAT, new Float32Array([0.05]));
  }

  _uploadTex(key, unit, ifmt, fmt, type, w, h, data) {
    const gl = this.gl;
    if (!gl || !this.textures[key] || this._contextLost) return;
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, this.textures[key]);
    const prev = this.texDims[key];
    if (prev && prev[0] === w && prev[1] === h) {
      gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, w, h, fmt, type, data);
    } else {
      configureNearestTexture(gl, this.textures[key]);
      gl.texImage2D(gl.TEXTURE_2D, 0, ifmt, w, h, 0, fmt, type, data);
      this.texDims[key] = [w, h];
    }
  }

  uploadAllTextures() {
    const gl = this.gl;
    const st = this.state;
    if (!gl || !st.loaded || this._contextLost) return;
    this._uploadTex("heights_wet", 0, gl.RG32F, gl.RG, gl.FLOAT, st.gw, st.gd, st.heightWet);
    this._uploadTex("splat", 1, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, st.splatSize, st.splatSize, st.splat);
    this._uploadTex("scorch", 2, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.gw, st.gd, st.scorch);
    this._uploadTex("fow", 3, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.gw, st.gd, st.fow);
    this._uploadTex("tread", 4, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.treadPackedW, st.treadH, st.tread);
    this._uploadTex("pyr_l1", 5, gl.R32F, gl.RED, gl.FLOAT, st.l1W, st.l1H, st.pyrL1);
    this._uploadTex("pyr_l2", 6, gl.R32F, gl.RED, gl.FLOAT, st.l2W, st.l2H, st.pyrL2);
    this._needsRender = true;
  }

  uploadPyramidFull() {
    const gl = this.gl;
    const st = this.state;
    if (!gl || !st.loaded || this._contextLost) return;
    // Always upload FULL (0, 0, lw, lh) and (0, 0, cw, ch) via texSubImage2D (zero stride risk)
    this._uploadTex("pyr_l1", 5, gl.R32F, gl.RED, gl.FLOAT, st.l1W, st.l1H, st.pyrL1);
    this._uploadTex("pyr_l2", 6, gl.R32F, gl.RED, gl.FLOAT, st.l2W, st.l2H, st.pyrL2);
    this._needsRender = true;
  }

  uploadFowAndTread() {
    const gl = this.gl;
    const st = this.state;
    if (!gl || !st.loaded || this._contextLost) return;
    this._uploadTex("fow", 3, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.gw, st.gd, st.fow);
    this._uploadTex("tread", 4, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.treadPackedW, st.treadH, st.tread);
    this._needsRender = true;
  }

  hasLoadedMap() {
    return this.state.loaded;
  }

  async loadVsmap(mapData, sourcePath = "") {
    const res = await this.state.loadVsmap(mapData, sourcePath);
    this._demoRegion = null;
    this._demoPhase = 0.0;
    this._rotorDemoAnchor = null;
    this._rotorDemoPhase = 0.0;
    this.clearWaterWakes(true);
    this.uploadAllTextures();
    this._syncSize();
    if (this.state.demoWakeEnabled) {
      this._demoRegion = this.state.findLargestWaterRegion();
    }
    if (this.state.rotorDemoEnabled) {
      this._rotorDemoAnchor = this.state.findGrassyLandAnchor();
      this._stepDemoRotor(0.0);
    }
    this.requestRender();
    this.callbacks.onStateChange?.("map_loaded", res);
    this.callbacks.onCameraChange?.(this.getCamera());
    return res;
  }

  _syncWakeTexture() {
    const st = this.state;
    const ranked = st.getRankedWakeSources(MAX_WAKE_SOURCES, 2);
    this._wakeSlotMeta.fill(0);
    this._wakeSlotDir.fill(0);
    if (ranked.length === 0) {
      return 0;
    }

    const budget = clampInt(st.wakeTrailBudget, 20, MAX_WAKE_TRAIL_LEN);
    this._wakeBuf.fill(0);
    for (let s = 0; s < ranked.length; s++) {
      const src = ranked[s];
      const hx = src.worldXY[0];
      const hy = src.worldXY[1];
      const cnt = Math.min(budget, src.trail.length);
      this._wakeSlotMeta[s * 4 + 0] = hx;
      this._wakeSlotMeta[s * 4 + 1] = hy;
      this._wakeSlotMeta[s * 4 + 2] = src.halfLen;
      this._wakeSlotMeta[s * 4 + 3] = src.halfW;
      this._wakeSlotDir[s * 4 + 0] = src.dirXY[0];
      this._wakeSlotDir[s * 4 + 1] = src.dirXY[1];
      this._wakeSlotDir[s * 4 + 2] = src.fade;
      this._wakeSlotDir[s * 4 + 3] = cnt;
      const rowOff = s * MAX_WAKE_TRAIL_LEN * 4;
      for (let k = 0; k < cnt; k++) {
        const pt = src.trail[k];
        const o = rowOff + k * 4;
        this._wakeBuf[o + 0] = pt.x - hx;
        this._wakeBuf[o + 1] = pt.y - hy;
        this._wakeBuf[o + 2] = pt.age;
        this._wakeBuf[o + 3] = pt.intensity;
      }
    }

    const gl = this.gl;
    if (gl && !this._contextLost) {
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.activeTexture(gl.TEXTURE7);
      if (!this._wakeTex) {
        const tex = gl.createTexture();
        configureNearestTexture(gl, tex);
        gl.texImage2D(
          gl.TEXTURE_2D,
          0,
          gl.RGBA16F,
          MAX_WAKE_TRAIL_LEN,
          MAX_WAKE_SOURCES,
          0,
          gl.RGBA,
          gl.FLOAT,
          this._wakeBuf
        );
        this._wakeTex = tex;
        st._wakeTextureAllocated = true;
      } else {
        gl.bindTexture(gl.TEXTURE_2D, this._wakeTex);
        gl.texSubImage2D(
          gl.TEXTURE_2D,
          0,
          0,
          0,
          MAX_WAKE_TRAIL_LEN,
          MAX_WAKE_SOURCES,
          gl.RGBA,
          gl.FLOAT,
          this._wakeBuf
        );
      }
    }
    return ranked.length;
  }

  registerWaterWakeSource(id, worldXY, dirXY = [1, 0], speed = 0, halfLen = 8, halfW = 4, reserved = false) {
    const ok = this.state.registerWaterWakeSource(id, worldXY, dirXY, speed, halfLen, halfW, reserved);
    if (ok) {
      this._syncWakeTexture();
      this.requestRender();
    }
    return ok;
  }

  unregisterWaterWakeSource(id) {
    const ok = this.state.unregisterWaterWakeSource(id);
    if (ok) {
      this._syncWakeTexture();
      this.requestRender();
    }
    return ok;
  }

  stepWaterWakes(dt) {
    const res = this.state.stepWaterWakes(dt);
    this._syncWakeTexture();
    this.requestRender();
    return res;
  }

  clearWaterWakes(freeGpu = true) {
    this.state.clearWaterWakes(freeGpu);
    if (freeGpu && this._wakeTex) {
      const gl = this.gl;
      if (gl && !this._contextLost) {
        gl.activeTexture(gl.TEXTURE7);
        gl.bindTexture(gl.TEXTURE_2D, this.textures.pyr_l2 || null);
        gl.deleteTexture(this._wakeTex);
      }
      this._wakeTex = null;
      this.state._wakeTextureAllocated = false;
    }
    this._wakeSlotMeta.fill(0);
    this._wakeSlotDir.fill(0);
    this.requestRender();
  }

  setDemoWakeEnabled(enabled) {
    const next = Boolean(enabled);
    this.state.demoWakeEnabled = next;
    if (next) {
      this._demoRegion = this.state.loaded ? this.state.findLargestWaterRegion() : null;
      this._demoPhase = 0.0;
    } else {
      this.state.unregisterWaterWakeSource(DEMO_WAKE_SOURCE_ID);
      if (this.state.getActiveWakeCount() <= 1 && this.state._wakeSources.has(DEMO_WAKE_SOURCE_ID)) {
        this.clearWaterWakes(true);
      }
    }
    this.requestRender();
  }

  _stepDemoWake(dt) {
    const st = this.state;
    if (!st.loaded || !st.demoWakeEnabled) return;
    if (!this._demoRegion) {
      this._demoRegion = st.findLargestWaterRegion();
    }
    const reg = this._demoRegion;
    const omega = 0.95;
    this._demoPhase += dt * omega;
    const u = this._demoPhase;
    const rx = reg.radius;
    const ry = reg.radius * 0.58;
    let x = reg.x + Math.sin(u) * rx;
    let y = reg.y + Math.sin(u * 2.0) * ry;
    let vx = Math.cos(u) * rx * omega;
    let vy = Math.cos(u * 2.0) * 2.0 * ry * omega;
    if (reg.found && !st.isFlooded(x, y)) {
      const altR = Math.max(6.0, rx * 0.45);
      x = reg.x + Math.cos(u) * altR;
      y = reg.y + Math.sin(u) * altR;
      vx = -Math.sin(u) * altR * omega;
      vy = Math.cos(u) * altR * omega;
    }
    const spd = dt > 1e-5 ? Math.max(12.0, Math.hypot(vx, vy)) : 18.0;
    st.registerWaterWakeSource(DEMO_WAKE_SOURCE_ID, [x, y], [vx, vy], spd, 10.0, 5.0, true);
  }

  setRotorDemoEnabled(enabled) {
    const next = Boolean(enabled);
    this.state.rotorDemoEnabled = next;
    if (next) {
      this._rotorDemoAnchor = this.state.loaded ? this.state.findGrassyLandAnchor() : null;
      this._rotorDemoPhase = 0.0;
      if (this.state.loaded) {
        this._stepDemoRotor(0.0);
      }
    } else {
      this.state.unregisterRotorDownwashSource(DEMO_ROTOR_SOURCE_ID);
    }
    this.requestRender();
  }

  _stepDemoRotor(dt) {
    const st = this.state;
    if (!st.loaded || !st.rotorDemoEnabled) return;
    if (!this._rotorDemoAnchor) {
      this._rotorDemoAnchor = st.findGrassyLandAnchor();
    }
    const anc = this._rotorDemoAnchor;
    this._rotorDemoPhase += dt * 0.72;
    const u = this._rotorDemoPhase;
    const rOrbit = anc.radius;
    const x = anc.x + Math.cos(u) * rOrbit;
    const y = anc.y + Math.sin(u) * rOrbit * 0.72;
    const alt = 12.0 + Math.sin(u * 1.9) * 2.0; // alt in [10..14] vox
    st.registerRotorDownwashSource(DEMO_ROTOR_SOURCE_ID, [x, y], alt, 4.2, 42.0, 28.0);
  }

  async exportVsmap() {
    return this.state.exportVsmap();
  }

  getCamera() {
    return {
      center_vs: [this.state.centerX, this.state.centerY],
      yaw_deg: this.state.yawDeg,
      pitch_deg: this.state.pitchDeg,
      pixel_scale: this.state.pixelScale
    };
  }

  setCamera({ yaw_deg, pitch_deg, pixel_scale, center_vs } = {}) {
    if (isFiniteNum(yaw_deg)) this.state.yawDeg = ((yaw_deg % 360) + 360) % 360;
    if (isFiniteNum(pitch_deg)) this.state.pitchDeg = clamp(pitch_deg, 15.0, 80.0);
    if (isFiniteNum(pixel_scale)) this.state.pixelScale = clamp(pixel_scale, 1.0, 8.0);
    if (Array.isArray(center_vs) && center_vs.length === 2 && center_vs.every(isFiniteNum)) {
      this.state.centerX = center_vs[0];
      this.state.centerY = center_vs[1];
    }
    this.requestRender();
  }

  setTool(tool) {
    this.state.tool = String(tool || "orbit");
    this.requestRender();
  }

  setSelectedProp(id, unitHeightVox = 12.0) {
    this.state.selectedPropId = String(id || "grizzly_v2");
    this.state.selectedPropHeight = isFiniteNum(unitHeightVox) ? clamp(unitHeightVox, 1.0, 256.0) : 12.0;
  }

  setEntities({ props, pointLights, rings, fowEnabled } = {}) {
    if (Array.isArray(props)) this.state.props = cloneJsonList(props);
    if (Array.isArray(pointLights)) this.state.pointLights = cloneJsonList(pointLights);
    if (Array.isArray(rings)) this.state.rings = cloneJsonList(rings);
    if (typeof fowEnabled === "boolean") this.state.fowEnabled = fowEnabled;
    this.requestRender();
  }

  playVfxTree(specOrPreset, worldXY) {
    const res = this.state.playVfxTree(specOrPreset, worldXY);
    if (res.ok && (res.triggered_shockwaves > 0 || res.triggered_lights > 0)) {
      this.requestRender();
    }
    return res;
  }

  undo() {
    const res = this.state.undo();
    if (res.ok) {
      this.uploadAllTextures();
      this.requestRender();
      this.callbacks.onStateChange?.("undo", res);
    }
    return res;
  }

  redo() {
    const res = this.state.redo();
    if (res.ok) {
      this.uploadAllTextures();
      this.requestRender();
      this.callbacks.onStateChange?.("redo", res);
    }
    return res;
  }

  replayCraters(craters) {
    this.state.replayCraters(craters);
    this.uploadAllTextures();
    this.requestRender();
    this.callbacks.onStateChange?.("craters_replayed", { count: this.state.craterLog.length });
  }

  _syncSize() {
    if (!this.container || !this.glCanvas || !this.overlayCanvas) return;
    const rect = this.container.getBoundingClientRect();
    const w = Math.floor(rect.width);
    const h = Math.floor(rect.height);
    if (w < 2 || h < 2) {
      this._width = w;
      this._height = h;
      return;
    }
    if (w !== this._width || h !== this._height || this.glCanvas.width !== w || this.glCanvas.height !== h) {
      this._width = w;
      this._height = h;
      this.glCanvas.width = w;
      this.glCanvas.height = h;
      this.overlayCanvas.width = w;
      this.overlayCanvas.height = h;
      if (this.gl) {
        this.gl.viewport(0, 0, w, h);
      }
      this._needsRender = true;
    }
  }

  _shouldRender() {
    if (this._disposed || !this.active || !this.gl || this._contextLost || !this.container) return false;
    if (typeof document !== "undefined" && document.hidden) return false;
    if (this.container.offsetParent === null) return false;
    this._syncSize();
    return this._width >= 2 && this._height >= 2;
  }

  requestRender() {
    this._needsRender = true;
    if (this.active && !this._disposed && !this._rafId && typeof requestAnimationFrame === "function") {
      this._rafId = requestAnimationFrame(this._bound.raf);
    }
  }

  setActive(flag) {
    const next = Boolean(flag) && !this._disposed;
    if (this.active === next) {
      if (next) this.requestRender();
      return;
    }
    this.active = next;
    if (next) {
      this._lastTimeMs = 0;
      this._needsRender = true;
      this._syncSize();
      this.requestRender();
    } else if (this._rafId && typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(this._rafId);
      this._rafId = 0;
    }
  }

  _onRaf(ts) {
    this._rafId = 0;
    if (!this._shouldRender()) {
      return;
    }
    const dt = this._lastTimeMs > 0 ? Math.min(0.1, (ts - this._lastTimeMs) / 1000.0) : 0.0;
    this._lastTimeMs = ts;
    const windLen = Math.hypot(this.state.windVecXY[0], this.state.windVecXY[1]);
    const hasAirForce = this.state._rotorSources.size > 0 || this.state._blastRings.length > 0 || (this.state._vfxLights && this.state._vfxLights.length > 0);
    const animateAir = this.state.rotorDemoEnabled || (this.state.grassEnhanced && (windLen > 1e-4 || hasAirForce)) || this.state._blastRings.length > 0 || (this.state._vfxLights && this.state._vfxLights.length > 0);
    const hasWakes = this.state.demoWakeEnabled || this.state.getActiveWakeCount() > 0;
    const hasDynamicSearchlights = this.state.searchlights.some((s) => s.behavior_mode === 1 || s.behavior_mode === 2);
    const hasTacticalWaves = this.state._tacticalWaves.length > 0;
    const animate = this.state.loaded && (this.state.animateWater || hasWakes || animateAir || hasDynamicSearchlights || hasTacticalWaves);
    if (animate) {
      this._timeSec += dt;
      if (this.state.demoWakeEnabled && dt > 0) {
        this._stepDemoWake(dt);
      }
      if (hasWakes && dt > 0) {
        this.state.stepWaterWakes(dt);
      }
      if (this.state.rotorDemoEnabled && dt > 0) {
        this._stepDemoRotor(dt);
      }
      if (animateAir && dt > 0) {
        this.state.stepAirField(dt);
      }
      if (hasDynamicSearchlights && dt > 0) {
        this.state.stepSearchlights(dt);
      }
      if (hasTacticalWaves && dt > 0) {
        this.state.stepTacticalWaves(dt);
      }
      this._needsRender = true;
    }
    if (this._needsRender) {
      this._needsRender = false;
      this._renderFrame();
    }
    if (this.active && animate && !this._disposed && typeof requestAnimationFrame === "function") {
      this._rafId = requestAnimationFrame(this._bound.raf);
    }
  }

  _renderFrame() {
    const gl = this.gl;
    const st = this.state;
    const u = this.uniforms;
    if (!gl || !this.program || this._contextLost) return;

    gl.viewport(0, 0, this._width, this._height);
    if (!st.loaded) {
      gl.clearColor(0.055, 0.067, 0.086, 1.0);
      gl.clear(gl.COLOR_BUFFER_BIT);
      this._renderOverlay();
      return;
    }

    gl.useProgram(this.program);
    gl.uniform2f(u.u_vp, this._width, this._height);
    gl.uniform2f(u.map_min_xy, -st.worldHalfW, -st.worldHalfD);
    gl.uniform2f(u.map_size_xy, Math.max(1, st.gw - 1) * st.cellSize, Math.max(1, st.gd - 1) * st.cellSize);
    gl.uniform2f(u.grid_dims, st.gw, st.gd);
    gl.uniform1f(u.cell_size_vox, st.cellSize);
    gl.uniform1f(u.u_z_min_vox, st.zMinVox);
    gl.uniform1f(u.u_z_max_vox, st.zMaxVox);
    gl.uniform1f(u.water_level_z, st.waterLevelZ);

    gl.uniform2f(u.cam_center_xy, st.centerX, st.centerY);
    gl.uniform1f(u.cam_yaw_rad, st.yawDeg * (Math.PI / 180.0));
    gl.uniform1f(u.pitch_rad, clamp(st.pitchDeg, 15.0, 80.0) * (Math.PI / 180.0));
    gl.uniform1f(u.pixel_scale, clamp(st.pixelScale, 1.0, 8.0));
    gl.uniform1f(u.voxel_snap_xy, st.voxelSnapXy);
    gl.uniform1f(u.voxel_step_z, st.voxelStepZ);

    const azRad = st.sunAzDeg * (Math.PI / 180.0);
    const elRad = st.sunElevDeg * (Math.PI / 180.0);
    gl.uniform3f(u.sun_dir_world, Math.cos(elRad) * Math.cos(azRad), Math.cos(elRad) * Math.sin(azRad), Math.sin(elRad));
    gl.uniform1f(u.shadow_strength, st.shadowStrength);
    gl.uniform1i(u.shading_bands, st.shadingBands);
    gl.uniform1f(u.hue_shift_strength, st.hueShiftStrength);
    gl.uniform1f(u.time_sec, this._timeSec);
    gl.uniform1i(u.animate_water, st.animateWater ? 1 : 0);

    gl.uniform1i(u.use_height_pyramid, st.useHeightPyramid ? 1 : 0);
    gl.uniform2f(u.pyr_l1_dims, st.l1W, st.l1H);
    gl.uniform2f(u.pyr_l2_dims, st.l2W, st.l2H);

    gl.uniform1i(u.fow_enabled, st.fowEnabled ? 1 : 0);
    gl.uniform1i(u.tread_enabled, st.treadEnabled ? 1 : 0);

    gl.uniform1i(u.water_enhanced, st.waterEnhanced ? 1 : 0);
    gl.uniform1i(u.water_layers_mask, clampInt(st.waterLayersMask, 0, 63));
    gl.uniform1f(u.water_quantize_levels, clamp(st.waterQuantizeLevels, 0.0, 16.0));
    gl.uniform1f(u.caustics_strength, clamp(st.causticsStrength, 0.0, 1.0));
    gl.uniform1f(u.ripple_strength, clamp(st.rippleStrength, 0.0, 1.0));
    gl.uniform1f(u.shore_foam_rings, clamp(st.shoreFoamRings, 0.0, 6.0));
    gl.uniform1f(u.bed_refraction_strength, clamp(st.bedRefractionStrength, 0.0, 1.0));
    gl.uniform1f(u.water_wave_amp, clamp(st.waterWaveAmp, 0.0, 3.0));
    gl.uniform1f(u.u_water_wipe_x, clamp(st.waterWipeX, 0.0, 1.0));

    const wakeSlotCount = this._syncWakeTexture();
    gl.activeTexture(gl.TEXTURE7);
    gl.bindTexture(gl.TEXTURE_2D, this._wakeTex || this.textures.pyr_l2);
    gl.uniform1i(u.u_wake_trail_tex, 7);
    gl.uniform1i(u.u_wake_slot_count, wakeSlotCount);
    gl.uniform4fv(u.u_wake_slot_meta, this._wakeSlotMeta);
    gl.uniform4fv(u.u_wake_slot_dir, this._wakeSlotDir);

    // v1.6.5 F3: Zero-VRAM unified air force field & interactive pixel grass uniforms
    gl.uniform1i(u.grass_enhanced, st.grassEnhanced ? 1 : 0);
    gl.uniform1f(u.grass_density, clamp(st.grassDensity, 0.0, 1.0));
    gl.uniform1f(u.grass_blade_height_px, clamp(st.grassBladeHeightPx, 1.0, 6.0));
    gl.uniform1f(u.grass_bend_gain, clamp(st.grassBendGain, 0.0, 3.0));
    gl.uniform1f(u.u_air_time_sec, isFiniteNum(st.airTimeSec) ? st.airTimeSec : 0.0);
    const windX = Array.isArray(st.windVecXY) && isFiniteNum(st.windVecXY[0]) ? clamp(st.windVecXY[0], -12.0, 12.0) : 0.0;
    const windY = Array.isArray(st.windVecXY) && isFiniteNum(st.windVecXY[1]) ? clamp(st.windVecXY[1], -12.0, 12.0) : 0.0;
    gl.uniform2f(u.u_wind_vec_xy, windX, windY);
    gl.uniform1f(u.u_wind_gust_strength, clamp(st.windGustStrength, 0.0, 3.0));
    gl.uniform1f(u.u_wind_gust_freq, clamp(st.windGustFreq, 0.05, 4.0));

    const rankedRotors = st.getRankedRotorSources();
    this._rotorPosAltStr.fill(0);
    this._rotorRadGePh.fill(0);
    for (let i = 0; i < rankedRotors.length; i++) {
      const r = rankedRotors[i];
      this._rotorPosAltStr[i * 4 + 0] = r.worldXY[0];
      this._rotorPosAltStr[i * 4 + 1] = r.worldXY[1];
      this._rotorPosAltStr[i * 4 + 2] = r.altVox;
      this._rotorPosAltStr[i * 4 + 3] = r.strength;
      this._rotorRadGePh[i * 4 + 0] = r.radiusVox;
      this._rotorRadGePh[i * 4 + 1] = r.geHeightVox;
      this._rotorRadGePh[i * 4 + 2] = r.phaseOff;
      this._rotorRadGePh[i * 4 + 3] = clamp(isFiniteNum(r.flutterAmp) ? r.flutterAmp : 0.22, 0.0, 1.0);
    }
    gl.uniform1i(u.u_rotor_count, rankedRotors.length);
    gl.uniform4fv(u.u_rotor_pos_alt_str, this._rotorPosAltStr);
    gl.uniform4fv(u.u_rotor_rad_ge_ph, this._rotorRadGePh);

    const blastCount = Math.min(st._blastRings.length, AIR_MAX_BLASTS);
    this._blastPosAgePow.fill(0);
    this._blastSpdWidDec.fill(0);
    for (let i = 0; i < blastCount; i++) {
      const b = st._blastRings[i];
      this._blastPosAgePow[i * 4 + 0] = b.worldXY[0];
      this._blastPosAgePow[i * 4 + 1] = b.worldXY[1];
      this._blastPosAgePow[i * 4 + 2] = b.ageSec;
      this._blastPosAgePow[i * 4 + 3] = b.power;
      this._blastSpdWidDec[i * 4 + 0] = b.speedVoxS;
      this._blastSpdWidDec[i * 4 + 1] = b.ringWidthVox;
      this._blastSpdWidDec[i * 4 + 2] = b.decayRate;
      this._blastSpdWidDec[i * 4 + 3] = 0.0;
    }
    gl.uniform1i(u.u_blast_count, blastCount);
    gl.uniform4fv(u.u_blast_pos_age_pow, this._blastPosAgePow);
    gl.uniform4fv(u.u_blast_spd_wid_dec, this._blastSpdWidDec);

    const plCount = Math.min(st.pointLights.length, MAX_POINT_LIGHTS);
    this._plPosRad.fill(0);
    this._plColInt.fill(0);
    for (let i = 0; i < plCount; i++) {
      const l = st.pointLights[i];
      this._plPosRad[i * 4 + 0] = l.pos_vs[0];
      this._plPosRad[i * 4 + 1] = l.pos_vs[1];
      this._plPosRad[i * 4 + 2] = l.pos_vs[2];
      this._plPosRad[i * 4 + 3] = l.radius_vox;
      this._plColInt[i * 4 + 0] = l.color[0];
      this._plColInt[i * 4 + 1] = l.color[1];
      this._plColInt[i * 4 + 2] = l.color[2];
      this._plColInt[i * 4 + 3] = l.intensity;
    }
    gl.uniform1i(u.u_point_light_count, plCount);
    gl.uniform4fv(u.u_point_light_pos_rad, this._plPosRad);
    gl.uniform4fv(u.u_point_light_col_int, this._plColInt);

    // v1.7.0 C2: Unified searchlights, VPL light steps & tactical waves (0 B VRAM)
    const slCount = Math.min(st.searchlights.length, MAX_SEARCHLIGHTS);
    this._slOriginCone.fill(0);
    this._slTargetRange.fill(0);
    this._slColInt.fill(0);
    for (let i = 0; i < slCount; i++) {
      const s = st.searchlights[i];
      const live = st.getLiveSearchlightTarget(i);
      this._slOriginCone[i * 4 + 0] = s.origin_vox[0];
      this._slOriginCone[i * 4 + 1] = s.origin_vox[1];
      this._slOriginCone[i * 4 + 2] = s.origin_vox[2];
      this._slOriginCone[i * 4 + 3] = s.cone_rad;
      this._slTargetRange[i * 4 + 0] = live[0];
      this._slTargetRange[i * 4 + 1] = live[1];
      this._slTargetRange[i * 4 + 2] = s.range_vox;
      this._slTargetRange[i * 4 + 3] = s.behavior_mode;
      this._slColInt[i * 4 + 0] = s.color[0];
      this._slColInt[i * 4 + 1] = s.color[1];
      this._slColInt[i * 4 + 2] = s.color[2];
      this._slColInt[i * 4 + 3] = s.intensity;
    }
    gl.uniform1i(u.u_searchlight_count, slCount);
    gl.uniform4fv(u.u_searchlight_origin_cone, this._slOriginCone);
    gl.uniform4fv(u.u_searchlight_target_range, this._slTargetRange);
    gl.uniform4fv(u.u_searchlight_col_int, this._slColInt);
    gl.uniform1i(u.vpl_light_steps, clampInt(st.vplLightSteps, 0, MAX_VPL_LIGHT_STEPS));

    const twCount = Math.min(st._tacticalWaves.length, MAX_TACTICAL_WAVES);
    this._twP0P1.fill(0);
    this._twParams.fill(0);
    this._twColInt.fill(0);
    for (let i = 0; i < twCount; i++) {
      const w = st._tacticalWaves[i];
      if (w.kind === TACTICAL_WAVE_SONIC) {
        const maxR = Math.max(1.0, w.max_range_vox);
        const fade = clamp((maxR - w.dist_vox) / Math.max(1.0, maxR * 0.25), 0.0, 1.0);
        this._twP0P1[i * 4 + 0] = w.origin_xy[0];
        this._twP0P1[i * 4 + 1] = w.origin_xy[1];
        this._twP0P1[i * 4 + 2] = w.dir_xy[0];
        this._twP0P1[i * 4 + 3] = w.dir_xy[1];
        this._twParams[i * 4 + 0] = TACTICAL_WAVE_SONIC;
        this._twParams[i * 4 + 1] = w.dist_vox;
        this._twParams[i * 4 + 2] = w.half_width_vox;
        this._twParams[i * 4 + 3] = w.refract_amp_vox * fade;
        this._twColInt[i * 4 + 0] = w.color[0];
        this._twColInt[i * 4 + 1] = w.color[1];
        this._twColInt[i * 4 + 2] = w.color[2];
        this._twColInt[i * 4 + 3] = clamp(w.color[3] ?? 1.0, 0.0, 1.0) * fade;
      } else {
        const dur = Math.max(0.01, w.duration_s);
        const fade = clamp(1.0 - w.age_s / dur, 0.0, 1.0);
        this._twP0P1[i * 4 + 0] = w.p0_xy[0];
        this._twP0P1[i * 4 + 1] = w.p0_xy[1];
        this._twP0P1[i * 4 + 2] = w.p1_xy[0];
        this._twP0P1[i * 4 + 3] = w.p1_xy[1];
        this._twParams[i * 4 + 0] = TACTICAL_WAVE_LASER;
        this._twParams[i * 4 + 1] = w.core_w;
        this._twParams[i * 4 + 2] = w.halo_w;
        this._twParams[i * 4 + 3] = fade;
        this._twColInt[i * 4 + 0] = w.color[0];
        this._twColInt[i * 4 + 1] = w.color[1];
        this._twColInt[i * 4 + 2] = w.color[2];
        this._twColInt[i * 4 + 3] = clamp(w.color[3] ?? 1.0, 0.0, 1.0);
      }
    }
    gl.uniform1i(u.u_tactical_wave_count, twCount);
    gl.uniform4fv(u.u_tactical_wave_p0_p1, this._twP0P1);
    gl.uniform4fv(u.u_tactical_wave_params, this._twParams);
    gl.uniform4fv(u.u_tactical_wave_col_int, this._twColInt);

    const rgCount = Math.min(st.rings.length, MAX_TACTICAL_RINGS);
    this._rgPosRadW.fill(0);
    this._rgColStyle.fill(0);
    for (let i = 0; i < rgCount; i++) {
      const r = st.rings[i];
      const alpha = Math.abs(r.color.length >= 4 ? r.color[3] : 1.0);
      this._rgPosRadW[i * 4 + 0] = r.pos_xy[0];
      this._rgPosRadW[i * 4 + 1] = r.pos_xy[1];
      this._rgPosRadW[i * 4 + 2] = r.radius_vox;
      this._rgPosRadW[i * 4 + 3] = r.width_vox;
      this._rgColStyle[i * 4 + 0] = r.color[0];
      this._rgColStyle[i * 4 + 1] = r.color[1];
      this._rgColStyle[i * 4 + 2] = r.color[2];
      this._rgColStyle[i * 4 + 3] = r.dashed ? -alpha : alpha;
    }
    gl.uniform1i(u.u_ring_count, rgCount);
    gl.uniform4fv(u.u_ring_pos_rad_w, this._rgPosRadW);
    gl.uniform4fv(u.u_ring_col_style, this._rgColStyle);

    const preset = BIOME_PRESETS[st.biome] || BIOME_PRESETS.temperate;
    gl.uniform3fv(u.biome_c0, preset.c0);
    gl.uniform3fv(u.biome_c1, preset.c1);
    gl.uniform3fv(u.biome_c2, preset.c2);
    gl.uniform3fv(u.biome_c3, preset.c3);
    gl.uniform3fv(u.water_shallow_rgb, preset.water_shallow);
    gl.uniform3fv(u.water_deep_rgb, preset.water_deep);
    gl.uniform3fv(u.foam_rgb, preset.foam);
    gl.uniform3fv(u.strata_dark_rgb, preset.strata_dark);

    gl.bindVertexArray(this.vao);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.bindVertexArray(null);

    this._renderOverlay();
  }

  _worldToScreen(wx, wy, wz) {
    const c = worldToCanvasPos(this.state, wx, wy, wz);
    return { x: this._width * 0.5 + c.x, y: this._height * 0.5 + c.y };
  }

  _renderOverlay() {
    const ctx = this.overlayCtx;
    if (!ctx) return;
    ctx.clearRect(0, 0, this._width, this._height);
    const st = this.state;
    if (!st.loaded) return;

    // Brush reticle
    if (this._hoverWorld && ["raise", "lower", "smooth", "flatten", "road", "crater"].includes(st.tool)) {
      const h = st.sampleHeight(this._hoverWorld.x, this._hoverWorld.y);
      const center = this._worldToScreen(this._hoverWorld.x, this._hoverWorld.y, h);
      const rx = st.brushRadius * st.pixelScale;
      const ry = rx * Math.sin(clamp(st.pitchDeg, 15, 80) * (Math.PI / 180));
      ctx.save();
      ctx.strokeStyle = st.tool === "crater" ? "rgba(255,112,67,0.9)" : st.tool === "road" ? "rgba(218,195,120,0.9)" : "rgba(56,201,240,0.9)";
      ctx.lineWidth = 1.5;
      ctx.setLineDash([4, 3]);
      ctx.beginPath();
      ctx.ellipse(center.x, center.y, Math.max(4, rx), Math.max(2, ry), 0, 0, Math.PI * 2);
      ctx.stroke();
      ctx.restore();
    }

    // Placed prop markers
    ctx.save();
    ctx.font = "600 10px ui-monospace, SFMono-Regular, monospace";
    ctx.textAlign = "center";
    ctx.textBaseline = "bottom";
    for (let i = 0; i < st.props.length; i++) {
      const p = st.props[i];
      const wx = p.world_xy[0];
      const wy = p.world_xy[1];
      let wz = st.sampleHeight(wx, wy);
      if (st.isFlooded(wx, wy)) wz = st.waterLevelZ;
      const s = this._worldToScreen(wx, wy, wz);
      const top = this._worldToScreen(wx, wy, wz + (p.unit_height_vox || 12));
      const sel = i === st.selectedPropIndex;
      ctx.strokeStyle = sel ? "#f6c959" : "#38c9f0";
      ctx.fillStyle = sel ? "rgba(246,201,89,0.28)" : "rgba(56,201,240,0.22)";
      ctx.lineWidth = sel ? 2 : 1.2;
      ctx.beginPath();
      ctx.arc(s.x, s.y, 5, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.beginPath();
      ctx.moveTo(s.x, s.y);
      ctx.lineTo(top.x, top.y);
      ctx.stroke();
      ctx.fillStyle = sel ? "#ffe082" : "#e6f4f8";
      ctx.fillText(p.name, top.x, top.y - 3);
    }

    // Point light markers
    for (let i = 0; i < st.pointLights.length; i++) {
      const l = st.pointLights[i];
      const s = this._worldToScreen(l.pos_vs[0], l.pos_vs[1], l.pos_vs[2]);
      const col = `rgb(${Math.round(l.color[0] * 255)},${Math.round(l.color[1] * 255)},${Math.round(l.color[2] * 255)})`;
      const sel = i === st.selectedLightIndex;
      ctx.strokeStyle = sel ? "#ffffff" : col;
      ctx.fillStyle = col;
      ctx.lineWidth = sel ? 2 : 1.2;
      ctx.beginPath();
      ctx.arc(s.x, s.y, 5.5, 0, Math.PI * 2);
      ctx.fill();
      ctx.stroke();
      ctx.fillStyle = "#fff8e1";
      ctx.fillText(`L${i + 1}`, s.x, s.y - 7);
    }

    // Searchlight 2D overlay gizmos (origin pin, target crosshair, cone wedge outline)
    if (st.tool === "orbit" || st.tool === "searchlight") {
      for (let i = 0; i < st.searchlights.length; i++) {
        const sl = st.searchlights[i];
        const [ox, oy, oz] = sl.origin_vox;
        const [tx, ty] = st.getLiveSearchlightTarget(i);
        const ogz = st.isFlooded(ox, oy) ? st.waterLevelZ : st.sampleHeight(ox, oy);
        const tgz = st.isFlooded(tx, ty) ? st.waterLevelZ : st.sampleHeight(tx, ty);
        const sOrig = this._worldToScreen(ox, oy, oz);
        const sOrigG = this._worldToScreen(ox, oy, ogz);
        const sTgt = this._worldToScreen(tx, ty, tgz);
        const sel = i === st.selectedSearchlightIndex;
        const strokeCol = sel ? "#ffe082" : "rgba(255,240,178,0.82)";
        const fillCol = sel ? "rgba(255,224,130,0.13)" : "rgba(255,240,178,0.07)";

        const dx = tx - ox;
        const dy = ty - oy;
        const dlen = Math.hypot(dx, dy);
        if (dlen > 1e-4) {
          const baseAng = Math.atan2(dy, dx);
          const coneRad = clamp(sl.cone_rad, 0.02, 1.35);
          const rangeVox = Math.max(8.0, sl.range_vox);
          const segs = 12;
          ctx.beginPath();
          ctx.moveTo(sOrigG.x, sOrigG.y);
          for (let k = 0; k <= segs; k++) {
            const ang = baseAng - coneRad + (2.0 * coneRad * k) / segs;
            const wx = ox + Math.cos(ang) * rangeVox;
            const wy = oy + Math.sin(ang) * rangeVox;
            const wz = st.isFlooded(wx, wy) ? st.waterLevelZ : st.sampleHeight(wx, wy);
            const sp = this._worldToScreen(wx, wy, wz);
            ctx.lineTo(sp.x, sp.y);
          }
          ctx.closePath();
          ctx.fillStyle = fillCol;
          ctx.fill();
          ctx.strokeStyle = strokeCol;
          ctx.lineWidth = sel ? 1.8 : 1.1;
          ctx.setLineDash(sel ? [] : [5, 3]);
          ctx.stroke();
          ctx.setLineDash([]);
        }

        // Origin vertical stalk & pin
        ctx.strokeStyle = strokeCol;
        ctx.lineWidth = sel ? 2 : 1.2;
        ctx.beginPath();
        ctx.moveTo(sOrigG.x, sOrigG.y);
        ctx.lineTo(sOrig.x, sOrig.y);
        ctx.stroke();
        ctx.beginPath();
        ctx.arc(sOrig.x, sOrig.y, sel ? 6.5 : 5, 0, Math.PI * 2);
        ctx.fillStyle = `rgb(${Math.round(sl.color[0] * 255)},${Math.round(sl.color[1] * 255)},${Math.round(sl.color[2] * 255)})`;
        ctx.fill();
        ctx.strokeStyle = sel ? "#ffffff" : "#263238";
        ctx.stroke();

        // Target crosshair handle
        ctx.strokeStyle = sel ? "#38c9f0" : strokeCol;
        ctx.lineWidth = sel ? 2 : 1.3;
        ctx.beginPath();
        ctx.arc(sTgt.x, sTgt.y, sel ? 6 : 4.5, 0, Math.PI * 2);
        ctx.moveTo(sTgt.x - 8, sTgt.y);
        ctx.lineTo(sTgt.x + 8, sTgt.y);
        ctx.moveTo(sTgt.x, sTgt.y - 8);
        ctx.lineTo(sTgt.x, sTgt.y + 8);
        ctx.stroke();

        // Axis guide line
        ctx.strokeStyle = sel ? "rgba(56,201,240,0.55)" : "rgba(255,240,178,0.35)";
        ctx.lineWidth = 1;
        ctx.setLineDash([3, 3]);
        ctx.beginPath();
        ctx.moveTo(sOrig.x, sOrig.y);
        ctx.lineTo(sTgt.x, sTgt.y);
        ctx.stroke();
        ctx.setLineDash([]);

        ctx.fillStyle = sel ? "#ffe082" : "#fff8e1";
        ctx.fillText(`SL${i + 1}`, sOrig.x, sOrig.y - 8);
      }
    }
    ctx.restore();
  }

  _eventToCanvasCoords(ev) {
    const rect = this.glCanvas.getBoundingClientRect();
    return {
      cx: (ev.clientX - rect.left) - rect.width * 0.5,
      cy: (ev.clientY - rect.top) - rect.height * 0.5
    };
  }

  _findNearestProp(wx, wy, maxDistVox = 22) {
    let best = -1;
    let bestD2 = maxDistVox * maxDistVox;
    for (let i = 0; i < this.state.props.length; i++) {
      const p = this.state.props[i];
      const dx = p.world_xy[0] - wx;
      const dy = p.world_xy[1] - wy;
      const d2 = dx * dx + dy * dy;
      if (d2 <= bestD2) {
        bestD2 = d2;
        best = i;
      }
    }
    return best;
  }

  _findNearestLight(wx, wy, maxDistVox = 22) {
    let best = -1;
    let bestD2 = maxDistVox * maxDistVox;
    for (let i = 0; i < this.state.pointLights.length; i++) {
      const l = this.state.pointLights[i];
      const dx = l.pos_vs[0] - wx;
      const dy = l.pos_vs[1] - wy;
      const d2 = dx * dx + dy * dy;
      if (d2 <= bestD2) {
        bestD2 = d2;
        best = i;
      }
    }
    return best;
  }

  _findSearchlightHandle(canvasX, canvasY, maxScreenPx = 14) {
    const sx = this._width * 0.5 + canvasX;
    const sy = this._height * 0.5 + canvasY;
    const st = this.state;
    let best = null;
    let bestD2 = maxScreenPx * maxScreenPx;
    for (let i = 0; i < st.searchlights.length; i++) {
      const sl = st.searchlights[i];
      const [tx, ty] = st.getLiveSearchlightTarget(i);
      const tgz = st.isFlooded(tx, ty) ? st.waterLevelZ : st.sampleHeight(tx, ty);
      const stPt = this._worldToScreen(tx, ty, tgz);
      const td2 = (stPt.x - sx) * (stPt.x - sx) + (stPt.y - sy) * (stPt.y - sy);
      if (td2 <= bestD2) {
        bestD2 = td2;
        best = { index: i, part: "target" };
      }
      const [ox, oy, oz] = sl.origin_vox;
      const soPt = this._worldToScreen(ox, oy, oz);
      const od2 = (soPt.x - sx) * (soPt.x - sx) + (soPt.y - sy) * (soPt.y - sy);
      if (od2 <= bestD2) {
        bestD2 = od2;
        best = { index: i, part: "origin" };
      }
    }
    return best;
  }

  _applyBrushAt(wx, wy) {
    const st = this.state;
    const res = applySculptBrush(st, st.tool, wx, wy, {
      radiusVox: st.brushRadius,
      strength: st.brushStrength,
      depthVox: st.craterDepth,
      rimVox: st.craterRim,
      targetHeight: this._drag?.flattenTarget
    });
    if (!res.changed) return;
    if (st.tool === "crater") {
      st.triggerBlastShockwave(
        [wx, wy],
        Math.max(1.5, st.brushRadius * 0.22),
        95.0,
        Math.max(8.0, st.brushRadius * 0.65),
        1.65
      );
    }
    const gl = this.gl;
    if (gl && !this._contextLost) {
      if (st.tool === "road" || res.splatDirty) {
        this._uploadTex("splat", 1, gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, st.splatSize, st.splatSize, st.splat);
      } else {
        this._uploadTex("heights_wet", 0, gl.RG32F, gl.RG, gl.FLOAT, st.gw, st.gd, st.heightWet);
        if (res.scorchDirty) this._uploadTex("scorch", 2, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.gw, st.gd, st.scorch);
        if (res.treadDirty) this._uploadTex("tread", 4, gl.R8, gl.RED, gl.UNSIGNED_BYTE, st.treadPackedW, st.treadH, st.tread);
        if (res.pyramidUpdate) this.uploadPyramidFull();
      }
    }
    this.requestRender();
    this.callbacks.onStateChange?.("sculpt", res);
  }

  _onPointerDown(ev) {
    if (!this.state.loaded || this._disposed) return;
    this.glCanvas.setPointerCapture?.(ev.pointerId);
    const { cx, cy } = this._eventToCanvasCoords(ev);
    const pick = canvasToWorldPos(this.state, cx, cy);
    this._hoverWorld = pick;

    const isOrbitBtn = ev.button === 1 || ev.button === 2;
    const isPanMod = ev.shiftKey && ev.button === 0 && this.state.tool === "orbit";

    if (isPanMod || ev.button === 1) {
      this._drag = {
        mode: "pan",
        pointerId: ev.pointerId,
        startX: ev.clientX,
        startY: ev.clientY,
        origCenterX: this.state.centerX,
        origCenterY: this.state.centerY
      };
      return;
    }

    if (isOrbitBtn || (this.state.tool === "orbit" && ev.button === 0)) {
      if (ev.button === 0 && !isOrbitBtn && this.state.searchlights.length > 0) {
        const slHit = this._findSearchlightHandle(cx, cy, 12);
        if (slHit) {
          this.state.pushUndo();
          this.state.selectedSearchlightIndex = slHit.index;
          this._drag = {
            mode: slHit.part === "origin" ? "drag_sl_origin" : "drag_sl_target",
            pointerId: ev.pointerId,
            index: slHit.index
          };
          this.requestRender();
          this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
          return;
        }
      }
      this._drag = {
        mode: "orbit",
        pointerId: ev.pointerId,
        startX: ev.clientX,
        startY: ev.clientY,
        origYaw: this.state.yawDeg,
        origPitch: this.state.pitchDeg
      };
      return;
    }

    if (ev.button !== 0) return;

    const tool = this.state.tool;
    if (tool === "prop") {
      const hitIdx = this._findNearestProp(pick.x, pick.y, 24);
      if (hitIdx >= 0 && ev.altKey) {
        this.state.pushUndo();
        this.state.props.splice(hitIdx, 1);
        this.state.selectedPropIndex = -1;
        this.requestRender();
        this.callbacks.onStateChange?.("props_changed", this.state.props);
        return;
      }
      if (hitIdx >= 0) {
        this.state.pushUndo();
        this.state.selectedPropIndex = hitIdx;
        this._drag = { mode: "drag_prop", pointerId: ev.pointerId, index: hitIdx };
        this.requestRender();
        return;
      }
      if (this.state.props.length >= MAX_UNITS) {
        this.callbacks.onError?.(`Maximum ${MAX_UNITS} units/props reached.`);
        return;
      }
      this.state.pushUndo();
      const entry = {
        name: this.state.selectedPropId || "grizzly_v2",
        world_xy: [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2))],
        unit_height_vox: this.state.selectedPropHeight
      };
      this.state.props.push(entry);
      this.state.selectedPropIndex = this.state.props.length - 1;
      this.requestRender();
      this.callbacks.onStateChange?.("props_changed", this.state.props);
      return;
    }

    if (tool === "light") {
      const hitIdx = this._findNearestLight(pick.x, pick.y, 24);
      if (hitIdx >= 0 && ev.altKey) {
        this.state.pushUndo();
        this.state.pointLights.splice(hitIdx, 1);
        this.state.selectedLightIndex = -1;
        this.requestRender();
        this.callbacks.onStateChange?.("lights_changed", this.state.pointLights);
        return;
      }
      if (hitIdx >= 0) {
        this.state.pushUndo();
        this.state.selectedLightIndex = hitIdx;
        this._drag = { mode: "drag_light", pointerId: ev.pointerId, index: hitIdx };
        this.requestRender();
        return;
      }
      if (this.state.pointLights.length >= MAX_POINT_LIGHTS) {
        this.callbacks.onError?.(`Maximum ${MAX_POINT_LIGHTS} point lights reached.`);
        return;
      }
      this.state.pushUndo();
      const hz = this.state.sampleHeight(pick.x, pick.y);
      this.state.pointLights.push({
        pos_vs: [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2)), Number((hz + 14.0).toFixed(2))],
        radius_vox: 72.0,
        color: [1.0, 0.72, 0.32],
        intensity: 1.6
      });
      this.state.selectedLightIndex = this.state.pointLights.length - 1;
      this.requestRender();
      this.callbacks.onStateChange?.("lights_changed", this.state.pointLights);
      return;
    }

    if (tool === "searchlight") {
      const slHit = this._findSearchlightHandle(cx, cy, 14);
      if (slHit && ev.altKey) {
        this.state.pushUndo();
        this.state.removeSearchlight(slHit.index);
        this.requestRender();
        this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
        return;
      }
      if (slHit) {
        this.state.pushUndo();
        this.state.selectedSearchlightIndex = slHit.index;
        this._drag = {
          mode: slHit.part === "origin" ? "drag_sl_origin" : "drag_sl_target",
          pointerId: ev.pointerId,
          index: slHit.index
        };
        this.requestRender();
        this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
        return;
      }
      if (this.state.searchlights.length >= MAX_SEARCHLIGHTS) {
        this.callbacks.onError?.(`Maximum ${MAX_SEARCHLIGHTS} searchlights reached.`);
        return;
      }
      this.state.pushUndo();
      const hz = this.state.sampleHeight(pick.x, pick.y);
      const added = this.state.addSearchlight({
        origin_vox: [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2)), Number((hz + 24.0).toFixed(2))],
        target_xy: [Number((pick.x + 64.0).toFixed(2)), Number(pick.y.toFixed(2))]
      });
      if (!added.ok) {
        this.callbacks.onError?.(added.error);
        return;
      }
      this.requestRender();
      this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
      return;
    }

    if (["raise", "lower", "smooth", "flatten", "road", "crater"].includes(tool)) {
      this.state.pushUndo();
      const flattenTarget = tool === "flatten" ? this.state.sampleHeight(pick.x, pick.y) : undefined;
      this._drag = { mode: "sculpt", pointerId: ev.pointerId, flattenTarget };
      this._applyBrushAt(pick.x, pick.y);
      if (tool === "crater") {
        this._drag = null;
      }
    }
  }

  _onPointerMove(ev) {
    if (!this.state.loaded || this._disposed) return;
    const { cx, cy } = this._eventToCanvasCoords(ev);
    const pick = canvasToWorldPos(this.state, cx, cy);
    this._hoverWorld = pick;

    if (!this._drag) {
      if (["raise", "lower", "smooth", "flatten", "road", "crater"].includes(this.state.tool)) {
        this.requestRender();
      }
      return;
    }

    if (this._drag.mode === "orbit") {
      const dx = ev.clientX - this._drag.startX;
      const dy = ev.clientY - this._drag.startY;
      this.state.yawDeg = ((this._drag.origYaw + dx * 0.45) % 360 + 360) % 360;
      this.state.pitchDeg = clamp(this._drag.origPitch + dy * 0.25, 15.0, 80.0);
      this.callbacks.onCameraChange?.(this.getCamera());
      this.requestRender();
    } else if (this._drag.mode === "pan") {
      const dx = (ev.clientX - this._drag.startX) / Math.max(0.5, this.state.pixelScale);
      const dy = (ev.clientY - this._drag.startY) / Math.max(0.5, this.state.pixelScale);
      const yawRad = this.state.yawDeg * (Math.PI / 180.0);
      const sqY = Math.max(0.15, Math.sin(clamp(this.state.pitchDeg, 15, 80) * (Math.PI / 180.0)));
      const cosY = Math.cos(yawRad);
      const sinY = Math.sin(yawRad);
      const ry = -dy / sqY;
      const rx = -dx;
      this.state.centerX = clamp(this._drag.origCenterX + (rx * cosY + ry * sinY), -MAX_WORLD_COORD, MAX_WORLD_COORD);
      this.state.centerY = clamp(this._drag.origCenterY + (-rx * sinY + ry * cosY), -MAX_WORLD_COORD, MAX_WORLD_COORD);
      this.callbacks.onCameraChange?.(this.getCamera());
      this.requestRender();
    } else if (this._drag.mode === "sculpt") {
      this._applyBrushAt(pick.x, pick.y);
    } else if (this._drag.mode === "drag_prop") {
      const p = this.state.props[this._drag.index];
      if (p) {
        p.world_xy = [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2))];
        this.callbacks.onStateChange?.("props_changed", this.state.props);
        this.requestRender();
      }
    } else if (this._drag.mode === "drag_light") {
      const l = this.state.pointLights[this._drag.index];
      if (l) {
        const hz = this.state.sampleHeight(pick.x, pick.y);
        l.pos_vs = [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2)), Number((hz + 14.0).toFixed(2))];
        this.callbacks.onStateChange?.("lights_changed", this.state.pointLights);
        this.requestRender();
      }
    } else if (this._drag.mode === "drag_sl_origin") {
      const idx = this._drag.index;
      if (idx >= 0 && idx < this.state.searchlights.length) {
        const hz = this.state.sampleHeight(pick.x, pick.y);
        const curOz = this.state.searchlights[idx].origin_vox[2];
        const nextOz = clamp(isFiniteNum(curOz) ? Math.max(hz + 12.0, Math.min(hz + 48.0, curOz)) : hz + 24.0, -MAX_Z_COORD, MAX_Z_COORD);
        this.state.updateSearchlight(idx, {
          origin_vox: [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2)), Number(nextOz.toFixed(2))]
        });
        this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
        this.requestRender();
      }
    } else if (this._drag.mode === "drag_sl_target") {
      const idx = this._drag.index;
      if (idx >= 0 && idx < this.state.searchlights.length) {
        this.state.updateSearchlight(idx, {
          target_xy: [Number(pick.x.toFixed(2)), Number(pick.y.toFixed(2))]
        });
        this.callbacks.onStateChange?.("searchlights_changed", this.state.searchlights);
        this.requestRender();
      }
    }
  }

  _onPointerUp(ev) {
    if (this._drag && ev?.pointerId !== undefined) {
      this.glCanvas?.releasePointerCapture?.(ev.pointerId);
    }
    this._drag = null;
  }

  _onPointerLeave() {
    this._hoverWorld = null;
    if (!this._drag) this.requestRender();
  }

  _onWheel(ev) {
    if (!this.state.loaded || this._disposed) return;
    ev.preventDefault();
    const delta = ev.deltaY < 0 ? 0.5 : -0.5;
    this.state.pixelScale = clamp(this.state.pixelScale + delta, 1.0, 8.0);
    this.callbacks.onCameraChange?.(this.getCamera());
    this.requestRender();
  }

  _onVisibilityChange() {
    if (typeof document !== "undefined" && !document.hidden && this.active) {
      this.requestRender();
    }
  }

  _onContextLost(ev) {
    ev.preventDefault();
    this._contextLost = true;
    if (this._rafId && typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(this._rafId);
      this._rafId = 0;
    }
  }

  _onContextRestored() {
    this._contextLost = false;
    if (!this._disposed) {
      this._initGL();
      this.requestRender();
    }
  }

  _bindEvents() {
    this._bound = {
      raf: (ts) => this._onRaf(ts),
      down: (e) => this._onPointerDown(e),
      move: (e) => this._onPointerMove(e),
      up: (e) => this._onPointerUp(e),
      leave: () => this._onPointerLeave(),
      wheel: (e) => this._onWheel(e),
      ctxMenu: (e) => e.preventDefault(),
      vis: () => this._onVisibilityChange(),
      ctxLost: (e) => this._onContextLost(e),
      ctxRestored: () => this._onContextRestored()
    };

    const gc = this.glCanvas;
    gc.addEventListener("pointerdown", this._bound.down);
    gc.addEventListener("pointermove", this._bound.move);
    gc.addEventListener("pointerup", this._bound.up);
    gc.addEventListener("pointercancel", this._bound.up);
    gc.addEventListener("pointerleave", this._bound.leave);
    gc.addEventListener("wheel", this._bound.wheel, { passive: false });
    gc.addEventListener("contextmenu", this._bound.ctxMenu);
    gc.addEventListener("webglcontextlost", this._bound.ctxLost);
    gc.addEventListener("webglcontextrestored", this._bound.ctxRestored);

    if (typeof document !== "undefined") {
      document.addEventListener("visibilitychange", this._bound.vis);
    }

    if (typeof ResizeObserver !== "undefined") {
      this._resizeObserver = new ResizeObserver(() => {
        this._syncSize();
        if (this.active) this.requestRender();
      });
      this._resizeObserver.observe(this.container);
    }
  }

  dispose() {
    if (this._disposed) return;
    this._disposed = true;
    this.active = false;
    if (this._rafId && typeof cancelAnimationFrame === "function") {
      cancelAnimationFrame(this._rafId);
      this._rafId = 0;
    }
    if (this._resizeObserver) {
      this._resizeObserver.disconnect();
      this._resizeObserver = null;
    }
    if (this.glCanvas && this._bound.down) {
      const gc = this.glCanvas;
      gc.removeEventListener("pointerdown", this._bound.down);
      gc.removeEventListener("pointermove", this._bound.move);
      gc.removeEventListener("pointerup", this._bound.up);
      gc.removeEventListener("pointercancel", this._bound.up);
      gc.removeEventListener("pointerleave", this._bound.leave);
      gc.removeEventListener("wheel", this._bound.wheel);
      gc.removeEventListener("contextmenu", this._bound.ctxMenu);
      gc.removeEventListener("webglcontextlost", this._bound.ctxLost);
      gc.removeEventListener("webglcontextrestored", this._bound.ctxRestored);
    }
    if (typeof document !== "undefined" && this._bound.vis) {
      document.removeEventListener("visibilitychange", this._bound.vis);
    }
    const gl = this.gl;
    if (gl && !this._contextLost) {
      if (this._wakeTex) {
        gl.deleteTexture(this._wakeTex);
      }
      for (const tex of Object.values(this.textures)) {
        if (tex) gl.deleteTexture(tex);
      }
      if (this.vbo) gl.deleteBuffer(this.vbo);
      if (this.vao) gl.deleteVertexArray(this.vao);
      if (this.program) gl.deleteProgram(this.program);
    }
    this._wakeTex = null;
    this.state._wakeTextureAllocated = false;
    this.state.clearWaterWakes(true);
    this.state.unregisterRotorDownwashSource(DEMO_ROTOR_SOURCE_ID);
    this.state.rotorDemoEnabled = false;
    this.state.clearAirField();
    this.state.clearTacticalWaves();
    this.textures = {};
    this.gl = null;
    this.program = null;
    if (this.container) {
      this.container.innerHTML = "";
    }
  }
}
