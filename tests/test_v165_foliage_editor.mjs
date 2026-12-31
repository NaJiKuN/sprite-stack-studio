/**
 * Automated Node.js Verification Suite for v1.6.5 Air Field, Interactive Grass & Track B WebGL2 Editor Parity.
 *
 * Run:
 *   node --check tests/test_v165_foliage_editor.mjs && node --test tests/test_v165_foliage_editor.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";

import {
  AIR_BLAST_MAX_AGE_SEC,
  AIR_MAX_BLASTS,
  AIR_MAX_ROTORS,
  DEFAULT_FOLIAGE_STATE,
  TrackBEditorState,
  computeRotorGroundEffect,
  evalAirForceXY,
  validateFoliageState,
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

function makeGrassMapState(gw = 129, gd = 129, splatSize = 128) {
  const heights = new Float32Array(gw * gd);
  heights.fill(4.0);
  const st = new TrackBEditorState();
  st.loadRaw({ heights, gw, gd, splatSize, cellSize: 4.0, waterLevelZ: 0.0, biome: "temperate" });
  return st;
}

test("validateFoliageState: defaults, bounds, and strict rejections", () => {
  const defRes = validateFoliageState({});
  assert.equal(defRes.ok, true);
  assert.deepEqual(defRes.value, DEFAULT_FOLIAGE_STATE);
  assert.equal(Object.keys(defRes.value).length, 7);

  const low = {
    grass_enhanced: false,
    grass_density: 0.0,
    grass_blade_height_px: 1.0,
    grass_bend_gain: 0.0,
    wind_vec_xy: [-12.0, -12.0],
    wind_gust_strength: 0.0,
    wind_gust_freq: 0.05,
  };
  const high = {
    grass_enhanced: true,
    grass_density: 1.0,
    grass_blade_height_px: 6.0,
    grass_bend_gain: 3.0,
    wind_vec_xy: [12.0, 12.0],
    wind_gust_strength: 3.0,
    wind_gust_freq: 4.0,
  };
  assert.deepEqual(validateFoliageState(low), { ok: true, value: low });
  assert.deepEqual(validateFoliageState(high), { ok: true, value: high });

  const invalidCases = [
    null,
    undefined,
    "foliage",
    42,
    true,
    [],
    { unknown_key: 1 },
    { grass_enhanced: 1 },
    { grass_enhanced: 0 },
    { grass_enhanced: "true" },
    { grass_density: true },
    { grass_density: false },
    { grass_density: NaN },
    { grass_density: Infinity },
    { grass_density: -Infinity },
    { grass_density: -0.1 },
    { grass_density: 1.1 },
    { grass_blade_height_px: true },
    { grass_blade_height_px: NaN },
    { grass_blade_height_px: 0.9 },
    { grass_blade_height_px: 6.1 },
    { grass_bend_gain: false },
    { grass_bend_gain: Infinity },
    { grass_bend_gain: -0.1 },
    { grass_bend_gain: 3.1 },
    { wind_vec_xy: [] },
    { wind_vec_xy: [1.0] },
    { wind_vec_xy: [1.0, 2.0, 3.0] },
    { wind_vec_xy: "1,2" },
    { wind_vec_xy: [true, 0.0] },
    { wind_vec_xy: [NaN, 0.0] },
    { wind_vec_xy: [0.0, Infinity] },
    { wind_vec_xy: [-12.1, 0.0] },
    { wind_vec_xy: [12.1, 0.0] },
    { wind_gust_strength: true },
    { wind_gust_strength: NaN },
    { wind_gust_strength: -0.1 },
    { wind_gust_strength: 3.1 },
    { wind_gust_freq: false },
    { wind_gust_freq: -Infinity },
    { wind_gust_freq: 0.04 },
    { wind_gust_freq: 4.1 },
  ];
  for (const bad of invalidCases) {
    const res = validateFoliageState(bad);
    assert.equal(res.ok, false, `Expected rejection for ${JSON.stringify(bad)}`);
    assert.equal(typeof res.error, "string");
  }
});

test("computeRotorGroundEffect: exact 1.0 at alt=0, monotonic decay, finite guard", () => {
  assert.equal(computeRotorGroundEffect(0.0, 28.0), 1.0);
  const alts = [0, 10, 28, 56, 120];
  const vals = alts.map((a) => computeRotorGroundEffect(a, 28.0));
  for (let i = 0; i < vals.length; i++) {
    assert.ok(Number.isFinite(vals[i]), `Non-finite ground effect at alt=${alts[i]}`);
    assert.ok(vals[i] > 0.0 && vals[i] <= 1.0);
  }
  for (let i = 1; i < vals.length; i++) {
    assert.ok(
      vals[i] < vals[i - 1],
      `Expected strict decay: alt=${alts[i]} (${vals[i]}) < alt=${alts[i - 1]} (${vals[i - 1]})`
    );
  }

  for (const badGe of [0, -10, NaN, Infinity, -Infinity]) {
    const v = computeRotorGroundEffect(14.0, badGe);
    assert.ok(Number.isFinite(v), `Non-finite ground effect for geHeight=${badGe}`);
    assert.ok(v > 0.0 && v <= 1.0);
  }
  assert.equal(computeRotorGroundEffect(NaN, 28.0), 1.0);
  assert.equal(computeRotorGroundEffect(-5.0, 28.0), 1.0);
});

test("evalAirForceXY & rotor downwash: zero hub singularity, top-4 ranking invariance, promotion, empty-ID reject", () => {
  const st = makeGrassMapState();
  st.windVecXY = [0.0, 0.0];
  assert.equal(st.registerRotorDownwashSource("", [0, 0], 4, 8, 42, 28), false);
  assert.equal(st.registerRotorDownwashSource("   ", [0, 0], 4, 8, 42, 28), false);
  assert.equal(st.registerRotorDownwashSource("nan_pos", [NaN, 0], 4, 8, 42, 28), false);

  st.registerRotorDownwashSource("hub", [10, -10], 4.0, 9.0, 42.0, 28.0);
  const atHub = evalAirForceXY(st, 10.0, -10.0, 0.5, 0.0);
  assert.deepEqual(atHub, [0.0, 0.0], "Hub center must be exact [0, 0] with zero singularity");

  const nearHub = evalAirForceXY(st, 10.0005, -10.0, 0.5, 0.0);
  assert.ok(Number.isFinite(nearHub[0]) && Number.isFinite(nearHub[1]));
  assert.ok(Math.hypot(nearHub[0], nearHub[1]) < 0.01, "Force must damp smoothly near dist -> 0");

  // Deterministic top-4 ranking across 4 shuffled insertion permutations among 10 rotors
  const defs = [];
  for (let i = 0; i < 10; i++) {
    defs.push({
      id: `rotor_${String(i).padStart(2, "0")}`,
      worldXY: [i * 5, -i * 3],
      altVox: 4.0,
      strength: 1.0 + i * 0.75,
      radiusVox: 42.0,
      geHeightVox: 28.0,
    });
  }
  const stBase = makeGrassMapState();
  for (const d of defs) {
    stBase.registerRotorDownwashSource(d.id, d.worldXY, d.altVox, d.strength, d.radiusVox, d.geHeightVox);
  }
  const expectedTop4 = stBase.getAirFieldStats().rankedRotorIds;
  assert.equal(expectedTop4.length, AIR_MAX_ROTORS);
  assert.deepEqual(expectedTop4, ["rotor_09", "rotor_08", "rotor_07", "rotor_06"]);

  for (let p = 0; p < 4; p++) {
    const stPerm = makeGrassMapState();
    for (const d of shuffledCopy(defs, 4099 + p * 1777)) {
      stPerm.registerRotorDownwashSource(d.id, d.worldXY, d.altVox, d.strength, d.radiusVox, d.geHeightVox);
    }
    assert.deepEqual(
      stPerm.getAirFieldStats().rankedRotorIds,
      expectedTop4,
      `Permutation ${p} changed top-4 rotor ranking`
    );
  }

  // Unregistering top rotor promotes rotor_05 into top 4
  assert.equal(stBase.unregisterRotorDownwashSource("rotor_09"), true);
  assert.deepEqual(stBase.getAirFieldStats().rankedRotorIds, [
    "rotor_08",
    "rotor_07",
    "rotor_06",
    "rotor_05",
  ]);
  assert.equal(stBase.unregisterRotorDownwashSource("does_not_exist"), false);
});

test("blast shockwaves: causal peak arrival (t_near < t_far), cap-8 FIFO eviction, auto expiry", () => {
  const st = makeGrassMapState();
  st.windVecXY = [0.0, 0.0];
  st.animateAirField = true;
  assert.equal(st.triggerBlastShockwave([0, 0], 5.0, 100.0, 12.0, 1.5), true);

  let peakNearT = 0.0;
  let peakNearMag = -1.0;
  let peakFarT = 0.0;
  let peakFarMag = -1.0;
  const dt = 0.02;
  for (let step = 0; step < 60; step++) {
    const fNear = evalAirForceXY(st, 25.0, 0.0, null, 0.0);
    const fFar = evalAirForceXY(st, 75.0, 0.0, null, 0.0);
    const mNear = Math.hypot(fNear[0], fNear[1]);
    const mFar = Math.hypot(fFar[0], fFar[1]);
    if (mNear > peakNearMag) {
      peakNearMag = mNear;
      peakNearT = st.airTimeSec;
    }
    if (mFar > peakFarMag) {
      peakFarMag = mFar;
      peakFarT = st.airTimeSec;
    }
    st.stepAirField(dt);
  }
  assert.ok(peakNearMag > 0.5 && peakFarMag > 0.1);
  assert.ok(
    peakNearT < peakFarT,
    `Expected causal arrival t_near (${peakNearT}) < t_far (${peakFarT})`
  );

  // Cap-8 FIFO eviction: insert 10 blasts with distinct x positions, verify oldest 2 evicted
  const stFifo = makeGrassMapState();
  for (let i = 0; i < 10; i++) {
    assert.equal(stFifo.triggerBlastShockwave([i * 10, 0], 4.0, 95.0, 14.0, 1.65), true);
  }
  assert.equal(stFifo.getAirFieldStats().blastCount, AIR_MAX_BLASTS);
  assert.equal(stFifo._blastRings[0].worldXY[0], 20, "Oldest 2 blasts must be FIFO evicted");
  assert.equal(stFifo._blastRings[AIR_MAX_BLASTS - 1].worldXY[0], 90);

  // Automatic expiry via envelope threshold exp(-age * decay) < 0.01
  const stExpEnv = makeGrassMapState();
  stExpEnv.triggerBlastShockwave([0, 0], 4.0, 95.0, 14.0, 1.65);
  for (let i = 0; i < 20; i++) {
    stExpEnv.stepAirField(0.2);
  }
  assert.equal(stExpEnv.getAirFieldStats().blastCount, 0, "Blast must expire when envelope < 0.01");

  // Automatic expiry via age > 8.0 even with zero decay (0.25 is exact in IEEE-754)
  const stExpAge = makeGrassMapState();
  stExpAge.triggerBlastShockwave([0, 0], 4.0, 95.0, 14.0, 0.0);
  for (let i = 0; i < 32; i++) {
    stExpAge.stepAirField(0.25);
  }
  assert.equal(stExpAge.getAirFieldStats().blastCount, 1, "Still alive at exact age=8.0");
  stExpAge.stepAirField(0.25);
  assert.ok(stExpAge._blastRings.length === 0 && AIR_BLAST_MAX_AGE_SEC === 8.0);
  assert.equal(stExpAge.getAirFieldStats().blastCount, 0, "Blast must expire when age > 8.0");
});

test("TrackBEditorState: vst2d/1 foliage omission, round-trip, atomic reject, absent reset & air clear", () => {
  const st = makeGrassMapState();
  const defExport = st.exportVst2dState();
  assert.equal(Object.prototype.hasOwnProperty.call(defExport, "foliage"), false);

  const modified = {
    grass_enhanced: true,
    grass_density: 0.9,
    grass_blade_height_px: 4.5,
    grass_bend_gain: 1.75,
    wind_vec_xy: [2.2, 0.8],
    wind_gust_strength: 0.5,
    wind_gust_freq: 0.9,
  };
  st.applyFoliageStateDict(modified);
  const modExport = st.exportVst2dState();
  assert.equal(Object.prototype.hasOwnProperty.call(modExport, "foliage"), true);
  assert.deepEqual(modExport.foliage, modified);

  const st2 = makeGrassMapState();
  assert.equal(st2.importVst2dState(modExport).ok, true);
  assert.deepEqual(st2.getFoliageStateDict(), modified);

  // Atomic rejection: malformed foliage must not mutate biome, camera, or foliage state
  const beforeFoliage = st2.getFoliageStateDict();
  const beforeBiome = st2.biome;
  const beforeYaw = st2.yawDeg;
  for (const badFoliage of [
    { unknown: 1 },
    { grass_bend_gain: NaN },
    { wind_vec_xy: [20, 0] },
    { grass_density: true },
    { grass_enhanced: 1 },
  ]) {
    const badDoc = {
      ...modExport,
      biome: "desert",
      camera: { ...modExport.camera, yaw_deg: 111.0 },
      foliage: badFoliage,
    };
    const res = st2.importVst2dState(badDoc);
    assert.equal(res.ok, false);
    assert.deepEqual(st2.getFoliageStateDict(), beforeFoliage);
    assert.equal(st2.biome, beforeBiome);
    assert.equal(st2.yawDeg, beforeYaw);
  }

  // Omitted foliage resets defaults AND clears active air field
  st2.registerRotorDownwashSource("active_rotor", [0, 0], 8.0, 6.0, 42.0, 28.0);
  st2.triggerBlastShockwave([0, 0], 4.0);
  assert.equal(st2.getAirFieldStats().rotorCount, 1);
  assert.equal(st2.getAirFieldStats().blastCount, 1);
  const noFoliageDoc = { ...modExport };
  delete noFoliageDoc.foliage;
  assert.equal(st2.importVst2dState(noFoliageDoc).ok, true);
  assert.deepEqual(st2.getFoliageStateDict(), DEFAULT_FOLIAGE_STATE);
  assert.equal(st2.getAirFieldStats().rotorCount, 0);
  assert.equal(st2.getAirFieldStats().blastCount, 0);
});

test("Zero-VRAM guard: 129x129 remains 249418 B with grass, wind, 4 rotors, and 8 blasts active", () => {
  const st = makeGrassMapState(129, 129, 128);
  assert.equal(st.getVramStats().totalBytes, 249418);

  st.grassEnhanced = true;
  st.grassDensity = 1.0;
  st.grassBladeHeightPx = 6.0;
  st.grassBendGain = 3.0;
  st.windVecXY = [6.0, -3.5];
  st.windGustStrength = 2.0;
  st.windGustFreq = 2.0;
  for (let i = 0; i < AIR_MAX_ROTORS; i++) {
    st.registerRotorDownwashSource(`r_${i}`, [i * 12, -i * 8], 6.0, 8.0, 42.0, 28.0);
  }
  for (let i = 0; i < AIR_MAX_BLASTS; i++) {
    st.triggerBlastShockwave([i * 15, i * 5], 5.0, 95.0, 14.0, 1.65);
  }
  assert.equal(st.getAirFieldStats().rotorCount, 4);
  assert.equal(st.getAirFieldStats().blastCount, 8);
  assert.equal(st.getVramStats().totalBytes, 249418);
});

test("replayCraters does NOT emit shockwaves while interactive triggerBlastShockwave does", () => {
  const st = makeGrassMapState();
  st.replayCraters([
    { xy: [0, 0], radius_vox: 10, depth_vox: 3, rim_vox: 1 },
    { xy: [24, 16], radius_vox: 8, depth_vox: 2, rim_vox: 1 },
  ]);
  assert.equal(st.getAirFieldStats().blastCount, 0, "Static crater replay must not emit shockwaves");

  assert.equal(st.triggerBlastShockwave([0, 0], 4.5, 95.0, 14.0, 1.65), true);
  assert.equal(st.getAirFieldStats().blastCount, 1);
});
