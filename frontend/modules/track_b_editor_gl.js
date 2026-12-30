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
export const MAX_UNDO_STEPS = 20;
export const BASE64_CHUNK_BYTES = 16384;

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

    this.props = [];
    this.pointLights = [];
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
    this.rings = [];
    this.fowEnabled = false;
    this.craterLog = [];
    this.sculptDirty = false;
    this.selectedPropIndex = -1;
    this.selectedLightIndex = -1;
    this.undoStack = [];
    this.redoStack = [];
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

  getVramStats() {
    if (!this.loaded) return { totalBytes: 0 };
    const hwBytes = this.heightWet.byteLength;
    const splatBytes = this.splat.byteLength;
    const scorchBytes = this.scorch.byteLength;
    const fowBytes = this.fow.byteLength;
    const treadBytes = this.tread.byteLength;
    const l1Bytes = this.pyrL1.byteLength;
    const l2Bytes = this.pyrL2.byteLength;
    return {
      hwBytes,
      splatBytes,
      scorchBytes,
      fowBytes,
      treadBytes,
      l1Bytes,
      l2Bytes,
      totalBytes: hwBytes + splatBytes + scorchBytes + fowBytes + treadBytes + l1Bytes + l2Bytes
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

uniform int u_point_light_count;
uniform vec4 u_point_light_pos_rad[16];
uniform vec4 u_point_light_col_int[16];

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

float hash21(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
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
  vec2 wp_s = floor(snap_xy(hit_w) / max(0.5, voxel_snap_xy));

  vec3 albedo = biome_c0;
  if (is_water) {
    float depth_t = clamp(water_depth / 14.0, 0.0, 1.0);
    albedo = mix(water_shallow_rgb, water_deep_rgb, depth_t);
    float t_w = animate_water ? time_sec : 0.0;
    float flow = sin(wp_s.x * 0.14 + t_w * 1.1) * 1.7 + sin(wp_s.x * 0.07 - t_w * 0.6) * 0.9;
    float w1 = sin(wp_s.y * 0.42 + flow - t_w * 1.8);
    float w2 = sin(wp_s.y * 0.22 - wp_s.x * 0.06 + t_w * 1.2);
    float ripple = w1 * 0.65 + w2 * 0.35;
    float glint = step(0.84, ripple) * step(0.52, hash21(vec2(floor(wp_s.x * 0.25), floor(wp_s.y * 0.5))));
    if (glint > 0.5) albedo = mix(albedo, foam_rgb, 0.28);
    else if (ripple > 0.58) albedo = mix(albedo, water_shallow_rgb * 1.16, 0.32);
    else if (ripple < -0.58) albedo *= 0.92;
    float foam_edge = 1.9 + 0.5 * sin(wp_s.y * 0.45 + wp_s.x * 0.25 + t_w * 2.2);
    if (water_depth < foam_edge) {
      float f_amt = smoothstep(foam_edge, 0.2, water_depth);
      albedo = mix(albedo, foam_rgb, 0.72 * f_amt);
    }
  } else {
    vec4 sp = sample_splat_at(hit_w);
    float wsum = sp.r + sp.g + sp.b + sp.a;
    vec3 ground_col = biome_c0;
    if (wsum > 0.001) {
      ground_col = (biome_c0 * sp.r + biome_c1 * sp.g + biome_c2 * sp.b + biome_c3 * sp.a) / wsum;
    }
    float grain = (hash21(wp_s) - 0.5) * 0.032;
    float macro = (sin(wp_s.x * 0.09) * cos(wp_s.y * 0.09)) * 0.025;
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
        float pebble = (hash21(wp_s + vec2(9.1, 3.7)) - 0.5) * 0.05;
        albedo = clamp(mix(albedo, biome_c2, 0.65) + pebble, 0.0, 1.0);
      }
    }
    if (tread_enabled && !is_cliff_face && sp.b <= 0.35) {
      float tread = sample_tread_at(hit_w);
      if (tread > 0.01) {
        vec3 tread_col = mix(albedo * 0.48, strata_dark_rgb * 0.72, 0.35);
        albedo = mix(albedo, tread_col, clamp(tread * 0.72, 0.0, 0.72));
      }
    }
    float scorch = sample_scorch_at(hit_w);
    if (scorch > 0.01) {
      albedo = mix(albedo, vec3(0.09, 0.08, 0.07), clamp(scorch * 0.85, 0.0, 0.88));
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

  float ndotl_lit = ndotl * (1.0 - shadow_occ * clamp(shadow_strength, 0.0, 1.0));
  if (shading_bands > 1) {
    ndotl_lit = quantize_light_scalar(ndotl_lit, shading_bands, bayer4x4(art_ipx));
  }
  float wall_amb = mix(1.0, 0.86, wall_n_blend);
  vec3 rgb = albedo * ((0.62 + 0.52 * ndotl_lit) * wall_amb);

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

  bool fow_is_vis = true;
  bool fow_is_exp = true;
  if (fow_enabled) {
    vec2 fv = sample_fow_presplit(hit_w);
    float d_fow = bayer4x4(art_ipx);
    fow_is_vis = fv.y >= d_fow;
    fow_is_exp = fv.x >= d_fow;
  }

  if (u_point_light_count > 0 && fow_is_vis) {
    float pt_dither = (shading_bands > 1) ? bayer4x4(art_ipx) : 0.0;
    rgb += albedo * eval_unified_point_lights(vec3(hit_w, hit_z), n_w, shading_bands, pt_dither);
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
    this._rgPosRadW = new Float32Array(MAX_TACTICAL_RINGS * 4);
    this._rgColStyle = new Float32Array(MAX_TACTICAL_RINGS * 4);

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
      "u_point_light_count", "u_point_light_pos_rad", "u_point_light_col_int",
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
    this.uploadAllTextures();
    this._syncSize();
    this.requestRender();
    this.callbacks.onStateChange?.("map_loaded", res);
    this.callbacks.onCameraChange?.(this.getCamera());
    return res;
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
    const animate = this.state.loaded && this.state.animateWater;
    if (animate) {
      this._timeSec += dt;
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
      for (const tex of Object.values(this.textures)) {
        if (tex) gl.deleteTexture(tex);
      }
      if (this.vbo) gl.deleteBuffer(this.vbo);
      if (this.vao) gl.deleteVertexArray(this.vao);
      if (this.program) gl.deleteProgram(this.program);
    }
    this.textures = {};
    this.gl = null;
    this.program = null;
    if (this.container) {
      this.container.innerHTML = "";
    }
  }
}
