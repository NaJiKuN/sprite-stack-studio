/**
 * Automated Node.js Verification Suite for v1.6.4 Water, Wakes & Track B WebGL2 Editor Parity.
 *
 * Run:
 *   node --check tests/test_v164_water_editor.mjs && node --test tests/test_v164_water_editor.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";

import {
  DEFAULT_WATER_STATE,
  MAX_WAKE_SOURCES,
  MAX_WAKE_TRAIL_LEN,
  TrackBEditorGL,
  TrackBEditorState,
  computeWaterWaveOffset,
  rankWaterWakeSources,
  validateWaterState,
} from "../frontend/modules/track_b_editor_gl.js";

function makeSeededRng(seed) {
  let s = seed >>> 0;
  return () => {
    s = (Math.imul(1664525, s) + 1013904223) >>> 0;
    return s / 4294967296;
  };
}

function shuffledCopy(items, seed) {
  const rng = makeSeededRng(seed);
  const out = items.slice();
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(rng() * (i + 1));
    const tmp = out[i];
    out[i] = out[j];
    out[j] = tmp;
  }
  return out;
}

function makeMockWakeGL() {
  let nextTexId = 1;
  const createdTextures = [];
  const deletedTextures = [];
  const texImages = [];
  const texSubImages = [];
  return {
    UNPACK_ALIGNMENT: 0x0cf5,
    UNPACK_FLIP_Y_WEBGL: 0x9240,
    TEXTURE7: 0x84c7,
    TEXTURE_2D: 0x0de1,
    TEXTURE_MIN_FILTER: 0x2801,
    TEXTURE_MAG_FILTER: 0x2800,
    TEXTURE_WRAP_S: 0x2802,
    TEXTURE_WRAP_T: 0x2803,
    TEXTURE_BASE_LEVEL: 0x813c,
    TEXTURE_MAX_LEVEL: 0x813d,
    NEAREST: 0x2600,
    CLAMP_TO_EDGE: 0x812f,
    RGBA16F: 0x881a,
    RGBA: 0x1908,
    FLOAT: 0x1406,
    createdTextures,
    deletedTextures,
    texImages,
    texSubImages,
    pixelStorei() {},
    activeTexture() {},
    bindTexture() {},
    texParameteri() {},
    createTexture() {
      const id = nextTexId++;
      createdTextures.push(id);
      return id;
    },
    deleteTexture(tex) {
      deletedTextures.push(tex);
    },
    texImage2D(target, level, internalformat, width, height, border, format, type, data) {
      texImages.push({ target, level, internalformat, width, height, border, format, type, len: data?.length ?? 0 });
    },
    texSubImage2D(target, level, xoffset, yoffset, width, height, format, type, data) {
      texSubImages.push({ target, level, xoffset, yoffset, width, height, format, type, len: data?.length ?? 0 });
    },
  };
}

function makeWaterMapState(gw = 129, gd = 129, splatSize = 128) {
  const heights = new Float32Array(gw * gd);
  heights.fill(-6.0);
  const st = new TrackBEditorState();
  st.loadRaw({ heights, gw, gd, splatSize, cellSize: 4.0, waterLevelZ: 0.0, biome: "archipelago" });
  return st;
}

test("validateWaterState: defaults, bounds, and strict rejections", () => {
  const defRes = validateWaterState({});
  assert.equal(defRes.ok, true);
  assert.deepEqual(defRes.value, DEFAULT_WATER_STATE);
  assert.equal(Object.keys(defRes.value).length, 9);

  const low = {
    enhanced: false,
    layers_mask: 0,
    quantize_levels: 0,
    caustics_strength: 0,
    ripple_strength: 0,
    shore_foam_rings: 0,
    bed_refraction_strength: 0,
    wave_amp: 0,
    trail_budget: 20,
  };
  const high = {
    enhanced: true,
    layers_mask: 63,
    quantize_levels: 16,
    caustics_strength: 1,
    ripple_strength: 1,
    shore_foam_rings: 6,
    bed_refraction_strength: 1,
    wave_amp: 3,
    trail_budget: 128,
  };
  assert.deepEqual(validateWaterState(low), { ok: true, value: low });
  assert.deepEqual(validateWaterState(high), { ok: true, value: high });

  const invalidCases = [
    null,
    undefined,
    "water",
    42,
    true,
    [],
    { unknown_key: 1 },
    { enhanced: 1 },
    { enhanced: 0 },
    { enhanced: "true" },
    { layers_mask: true },
    { layers_mask: false },
    { layers_mask: -1 },
    { layers_mask: 64 },
    { layers_mask: 1.5 },
    { quantize_levels: NaN },
    { quantize_levels: Infinity },
    { quantize_levels: -Infinity },
    { quantize_levels: -0.1 },
    { quantize_levels: 16.1 },
    { caustics_strength: NaN },
    { caustics_strength: -0.1 },
    { caustics_strength: 1.1 },
    { ripple_strength: Infinity },
    { ripple_strength: -0.1 },
    { ripple_strength: 1.1 },
    { shore_foam_rings: -0.1 },
    { shore_foam_rings: 6.1 },
    { bed_refraction_strength: -0.1 },
    { bed_refraction_strength: 1.1 },
    { wave_amp: NaN },
    { wave_amp: -0.1 },
    { wave_amp: 3.1 },
    { trail_budget: true },
    { trail_budget: false },
    { trail_budget: 19 },
    { trail_budget: 129 },
    { trail_budget: 64.5 },
  ];
  for (const bad of invalidCases) {
    const res = validateWaterState(bad);
    assert.equal(res.ok, false, `Expected rejection for ${String(bad)}`);
    assert.equal(typeof res.error, "string");
  }
});

test("computeWaterWaveOffset: zero threshold, bounds across 200 samples, exact formula", () => {
  assert.equal(computeWaterWaveOffset(10, 20, 1.5, 0), 0);
  assert.equal(computeWaterWaveOffset(10, 20, 1.5, 1e-5), 0);
  assert.equal(computeWaterWaveOffset(10, 20, 1.5, 0.5e-5), 0);
  assert.equal(computeWaterWaveOffset(10, 20, 1.5, -1), 0);
  assert.equal(computeWaterWaveOffset(NaN, 20, 1.5, 0.5), 0);
  assert.equal(computeWaterWaveOffset(10, Infinity, 1.5, 0.5), 0);

  const amp = 0.75;
  for (let i = 0; i < 200; i++) {
    const wx = -250 + i * 2.7;
    const wy = 180 - i * 1.9;
    const t = i * 0.13;
    const actual = computeWaterWaveOffset(wx, wy, t, amp);
    const w1 = Math.sin(wx * 0.095 + wy * 0.055 - t * 1.65) * 0.52;
    const w2 = Math.sin(-wx * 0.060 + wy * 0.130 + t * 1.20) * 0.31;
    const w3 = Math.cos(wx * 0.175 - wy * 0.115 - t * 2.35) * 0.17;
    const expected = (w1 + w2 + w3) * amp;
    assert.ok(Math.abs(actual) <= amp + 1e-12, `Sample ${i} out of bounds: ${actual}`);
    assert.equal(actual, expected, `Formula mismatch at sample ${i}`);
  }
});

test("rankWaterWakeSources: permutation invariance, 2 reserved slots, empty ID filtering", () => {
  const sources = [
    { id: "", worldXY: [0, 0], speed: 999, flux: 99, reserved: true },
    { id: "   ", worldXY: [0, 0], speed: 999, flux: 99, reserved: false },
    { id: "hero_slow_a", worldXY: [200, 200], speed: 0.1, flux: 0.0, reserved: true },
    { id: "hero_slow_b", worldXY: [210, 210], speed: 0.2, flux: 0.0, reserved: true },
    { id: "hero_extra_c", worldXY: [220, 220], speed: 0.05, flux: 0.0, reserved: true },
  ];
  for (let i = 0; i < 13; i++) {
    sources.push({
      id: `fast_${String(i).padStart(2, "0")}`,
      worldXY: [i * 2, i],
      speed: 20 + i,
      flux: 1.0,
      reserved: false,
    });
  }
  // 16 valid sources + 2 invalid empty/whitespace IDs
  const baseline = rankWaterWakeSources(sources, [0, 0], MAX_WAKE_SOURCES, 2).map((s) => s.id);
  assert.equal(baseline.length, MAX_WAKE_SOURCES);
  assert.ok(baseline.includes("hero_slow_a"), "reserved slot 1 must be protected");
  assert.ok(baseline.includes("hero_slow_b"), "reserved slot 2 must be protected");
  assert.ok(!baseline.includes("hero_extra_c"), "3rd reserved source must not bypass 2-slot cap");
  assert.ok(!baseline.includes(""), "empty ID must be filtered");
  assert.ok(!baseline.includes("   "), "whitespace ID must be filtered");

  for (let p = 0; p < 5; p++) {
    const perm = shuffledCopy(sources, 1001 + p * 7919);
    const ids = rankWaterWakeSources(perm, [0, 0], MAX_WAKE_SOURCES, 2).map((s) => s.id);
    assert.deepEqual(ids, baseline, `Permutation ${p} changed ranking`);
  }
});

test("TrackBEditorState: 0.25 s smooth fade, immediate prune, and evicted top-8 fade-out", () => {
  const st = makeWaterMapState();
  assert.equal(st.registerWaterWakeSource("hero_a", [0, 0], [1, 0], 18, 8, 4, true), true);
  assert.equal(st.getActiveWakeCount(), 1);
  assert.equal(st._wakeSources.get("hero_a").fade, 0.0);

  st.stepWaterWakes(0.125);
  assert.ok(Math.abs(st._wakeSources.get("hero_a").fade - 0.5) < 1e-6);
  st.stepWaterWakes(0.125);
  assert.ok(Math.abs(st._wakeSources.get("hero_a").fade - 1.0) < 1e-6);

  assert.equal(st.unregisterWaterWakeSource("hero_a"), true);
  st.stepWaterWakes(0.125);
  assert.equal(st.getActiveWakeCount(), 1, "still fading at 0.125 s post-unregister");
  assert.ok(Math.abs(st._wakeSources.get("hero_a").fade - 0.5) < 1e-6);

  st.stepWaterWakes(0.125);
  assert.equal(st.getActiveWakeCount(), 0, "must prune immediately when fade <= 1e-4 (no 9 s ghost)");

  // Evicted top-8 smooth fade-out test with 10 active competitors
  for (let i = 0; i < 10; i++) {
    st.registerWaterWakeSource(`s_${i}`, [0, 0], [1, 0], 10 + i * 2, 8, 4, false);
  }
  st.stepWaterWakes(0.125);
  st.stepWaterWakes(0.125);
  for (let i = 0; i < 2; i++) {
    assert.ok(
      Math.abs(st._wakeSources.get(`s_${i}`).fade - 0.0) < 1e-6,
      `evicted source s_${i} must fade to 0`
    );
  }
  for (let i = 2; i < 10; i++) {
    assert.ok(
      Math.abs(st._wakeSources.get(`s_${i}`).fade - 1.0) < 1e-6,
      `top-8 source s_${i} must stay at 1.0`
    );
  }

  // Promote s_0 above s_2 and confirm s_2 fades smoothly (1.0 -> 0.5 -> 0.0)
  st.registerWaterWakeSource("s_0", [0, 0], [1, 0], 60, 8, 4, false);
  st.stepWaterWakes(0.125);
  assert.ok(Math.abs(st._wakeSources.get("s_0").fade - 0.5) < 1e-6);
  assert.ok(Math.abs(st._wakeSources.get("s_2").fade - 0.5) < 1e-6);
  st.stepWaterWakes(0.125);
  assert.ok(Math.abs(st._wakeSources.get("s_0").fade - 1.0) < 1e-6);
  assert.ok(Math.abs(st._wakeSources.get("s_2").fade - 0.0) < 1e-6);
});

test("TrackBEditorState: tight 180-deg U-turn trail budget 20 vs 128", () => {
  const runTurn = (budget) => {
    const st = makeWaterMapState();
    st.wakeTrailBudget = budget;
    const radius = 14.0;
    const steps = 100;
    for (let i = 0; i <= steps; i++) {
      const ang = (i / steps) * Math.PI; // 0 -> 180 deg U-turn
      const x = Math.cos(ang) * radius;
      const y = Math.sin(ang) * radius;
      const dx = -Math.sin(ang);
      const dy = Math.cos(ang);
      st.registerWaterWakeSource("turner", [x, y], [dx, dy], 16.0, 8, 4, true);
      st.stepWaterWakes(0.05);
    }
    return st._wakeSources.get("turner").trail.slice();
  };

  const t20 = runTurn(20);
  const t128 = runTurn(128);
  assert.equal(t20.length, 20, "budget=20 must cap trail at 20 points");
  assert.ok(t128.length > t20.length, "budget=128 must retain more arc points than 20");
  assert.ok(t128.length <= MAX_WAKE_TRAIL_LEN);

  // Full curved 180-deg turn spans from start (+radius, 0) to end (-radius, 0)
  const oldest128 = t128[t128.length - 1];
  const newest128 = t128[0];
  const oldest20 = t20[t20.length - 1];
  assert.ok(oldest128.x > 10.0, `128-pt trail should retain early start arc (x=${oldest128.x})`);
  assert.ok(newest128.x < -10.0, `128-pt trail should end at reversed U-turn tip (x=${newest128.x})`);
  assert.ok(oldest20.x < oldest128.x, "20-pt cap must truncate earlier turn points compared to 128-pt");
});

test("TrackBEditorState: vst2d/1 water export omission, round-trip, atomic reject, absent reset", () => {
  const st = makeWaterMapState();
  const defExport = st.exportVst2dState();
  assert.equal(Object.prototype.hasOwnProperty.call(defExport, "water"), false);

  st.waterEnhanced = true;
  st.waterLayersMask = 47;
  st.waterQuantizeLevels = 4.0;
  st.wakeTrailBudget = 112;
  const modExport = st.exportVst2dState();
  assert.equal(Object.prototype.hasOwnProperty.call(modExport, "water"), true);
  assert.deepEqual(modExport.water, {
    ...DEFAULT_WATER_STATE,
    enhanced: true,
    layers_mask: 47,
    quantize_levels: 4.0,
    trail_budget: 112,
  });

  const st2 = makeWaterMapState();
  assert.deepEqual(st2.importVst2dState(modExport).ok, true);
  assert.equal(st2.waterEnhanced, true);
  assert.equal(st2.waterLayersMask, 47);
  assert.equal(st2.waterQuantizeLevels, 4.0);
  assert.equal(st2.wakeTrailBudget, 112);

  // Atomic rejection: must NOT mutate biome, camera, or existing water state
  const beforeWater = st2.getWaterStateDict();
  const beforeYaw = st2.yawDeg;
  const beforeBiome = st2.biome;
  for (const badWater of [
    { unknown: 1 },
    { wave_amp: NaN },
    { trail_budget: 5 },
    { layers_mask: true },
    { enhanced: 1 },
  ]) {
    const badDoc = {
      ...modExport,
      biome: "desert",
      camera: { ...modExport.camera, yaw_deg: 123.0 },
      water: badWater,
    };
    const res = st2.importVst2dState(badDoc);
    assert.equal(res.ok, false);
    assert.deepEqual(st2.getWaterStateDict(), beforeWater);
    assert.equal(st2.yawDeg, beforeYaw);
    assert.equal(st2.biome, beforeBiome);
  }

  // Omitted water resets settings back to defaults
  const noWaterDoc = { ...modExport };
  delete noWaterDoc.water;
  assert.equal(st2.importVst2dState(noWaterDoc).ok, true);
  assert.deepEqual(st2.getWaterStateDict(), DEFAULT_WATER_STATE);
});

test("getVramStats: lazy RGBA16F wakeBytes accounting on 129x129", () => {
  const editor = new TrackBEditorGL(null);
  editor.state = makeWaterMapState(129, 129, 128);
  editor.gl = makeMockWakeGL();
  editor.textures = { pyr_l2: 99 };

  const idle = editor.state.getVramStats();
  assert.equal(idle.wakeBytes, 0);
  assert.equal(idle.totalBytes, 249418);
  assert.equal(editor.gl.createdTextures.length, 0);

  editor.registerWaterWakeSource("craft_1", [0, 0], [1, 0], 18, 8, 4, true);
  const active = editor.state.getVramStats();
  assert.equal(active.wakeBytes, 8192);
  assert.equal(active.totalBytes, 257610);
  assert.ok(active.totalBytes <= 262144);
  assert.equal(editor.gl.createdTextures.length, 1);
  assert.equal(editor.gl.texImages.length, 1);
  assert.equal(editor.gl.texImages[0].internalformat, editor.gl.RGBA16F);
  assert.equal(editor.gl.texImages[0].width, MAX_WAKE_TRAIL_LEN);
  assert.equal(editor.gl.texImages[0].height, MAX_WAKE_SOURCES);

  editor.stepWaterWakes(0.125);
  assert.equal(editor.gl.createdTextures.length, 1, "must reuse wake texture via texSubImage2D");
  assert.ok(editor.gl.texSubImages.length >= 1);

  editor.clearWaterWakes(true);
  const cleared = editor.state.getVramStats();
  assert.equal(cleared.wakeBytes, 0);
  assert.equal(cleared.totalBytes, 249418);
  assert.deepEqual(editor.gl.deletedTextures, [1]);
});
