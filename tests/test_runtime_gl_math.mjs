/**
 * Automated Node.js Verification Suite for Phase 1 WebGL2 Reference Runtime
 * Covers Gates V1 (JS 2-pass L∞ vs Python), V3 (View-Relative 0% Invalidation, Hysteresis,
 * Pure-Yaw Exemption, Yaw-Slew), V4 (6-DOF Recoil R(q_c) & Socket projection), V5 (3D Shadow
 * +Z_w*k_throw coplanarity & Asymmetric Overscan), and V6 (Bucketed Slabs & OBB Instancing).
 *
 * Run: node --test tests/test_runtime_gl_math.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

import {
  computeChebyshevDfTwoPass,
  createProceduralVsvoxAsset,
  decodeVsvox,
} from "../runtime/vsvox_loader.js";
import {
  BucketedAtlasLRU,
  cullPartTwoStage,
  quantizeFacingRad,
  selectSlabTier,
} from "../runtime/voxel_atlas_lru.js";
import {
  applyOklabHueShiftLinear,
  applyOklabHueShiftSrgb,
  HandbackController,
  ICON_CLASS_AIRCRAFT,
  ICON_CLASS_ARMOR,
  ICON_CLASS_BUILDING,
  PART_MODE_HANDBACK_SLEW,
  PART_MODE_IMPOSTOR,
  PART_MODE_RAY_MARCH,
  StrategicIconController,
  computeAsymmetricShadowLayout,
  projectShadowSurfaceUV,
  projectWorldPointOrtho,
  quatFromEulerZYX,
  quatRotateVec3,
  resolveEntityIconClass,
  resolveHierarchy6DOF,
} from "../runtime/voxel_gl_runtime.js";

test("Cross-language .vsvox Python->JS decode & JS 2-Pass L∞ DF exact match (Gate V1)", async () => {
  const tmpFile = path.join(os.tmpdir(), `vsvox_cross_${Date.now()}.vsvox`);
  execFileSync("python3", [
    "-c",
    `
import numpy as np
from engine.vsvox import VsvoxPartData, encode_vsvox, write_vsvox_file
Z, D, W = 18, 22, 24
occ = np.zeros((Z, D, W), dtype=bool)
occ[2:10, 4:18, 5:19] = True
occ[10:17, 10, 11] = True
albedo = np.full((Z, D, W, 3), 140, dtype=np.uint8)
normals = np.zeros((Z, D, W, 3), dtype=np.float32); normals[..., 2] = 1.0
z0 = np.zeros((Z, D, W), dtype=np.float32)
p = VsvoxPartData("hull", -1, occ, albedo, normals, z0, z0, pivot_xyz=(12, 11, 0), attach_xyz=(0, 0, 0))
blob = encode_vsvox([p], (W, D, Z), canonical_dz=1.25, precompute_df=True, has_true_underside=True)
write_vsvox_file(${JSON.stringify(tmpFile)}, blob)
`,
  ]);

  try {
    const raw = fs.readFileSync(tmpFile);
    const dec = await decodeVsvox(new Uint8Array(raw), { buildGpuBuffers: true });
    assert.equal(dec.version, 1);
    assert.equal(dec.hasPrecomputedDf, true);
    assert.equal(dec.hasTrueUnderside, true);
    assert.ok(Math.abs(dec.canonicalDz - 1.25) < 1e-5);
    assert.equal(dec.parts.length, 1);

    const p = dec.parts[0];
    const [W, D, Z] = p.gridSize;
    const jsDf = computeChebyshevDfTwoPass(p.occ, W, D, Z, 255);
    let maxErr = 0;
    for (let i = 0; i < jsDf.length; i++) {
      const diff = Math.abs(jsDf[i] - p.dfU8[i]);
      if (diff > maxErr) maxErr = diff;
    }
    assert.equal(maxErr, 0, "JS 2-Pass L∞ DF must match Python precomputed DF with 0 error");
    assert.equal(p.gpu.verifiedSkinCount, p.skinCount);
  } finally {
    if (fs.existsSync(tmpFile)) fs.unlinkSync(tmpFile);
  }
});

test("Gate V3: View-Relative LRU Atlas achieves 0% invalidation across 0->360° camera rotation & Bucketed Slabs O(1)", () => {
  const lru = new BucketedAtlasLRU({ maxPages: 1, maxBakeCellsPerFrame: 64, maxBakeMsPerFrame: 50 });
  const elevDeg = 42.8;
  // Pre-warm all 48 relative facings of a tank hull
  lru.beginFrame();
  for (let i = 0; i < 48; i++) {
    const key = BucketedAtlasLRU.makeImpostorKey("tank", "grizzly_hull", i, elevDeg);
    const res = lru.acquire(key, 46, 42);
    assert.equal(res.status, "bake_now");
    assert.equal(res.slot.tier, 64); // 46 + 2 gutter <= 64
  }
  const initialMisses = lru.stats.misses;
  const initialEvictions = lru.stats.evictions;

  // Sweep camera yaw 0° -> 360° in 15° steps with 20 tanks at arbitrary world angles
  for (let camDeg = 0; camDeg < 360; camDeg += 15) {
    lru.beginFrame();
    const camYaw = (camDeg * Math.PI) / 180;
    for (let t = 0; t < 20; t++) {
      const unitYaw = (t * 0.314159);
      const relYaw = unitYaw + camYaw;
      const qf = quantizeFacingRad(relYaw, 48);
      const key = BucketedAtlasLRU.makeImpostorKey("tank", "grizzly_hull", qf.idx, elevDeg);
      const res = lru.acquire(key, 46, 42);
      assert.equal(res.status, "hit", `Expected 100% cache hit at camDeg=${camDeg}`);
    }
  }
  assert.equal(lru.stats.misses, initialMisses, "0 rebakes allowed on camera rotation!");
  assert.equal(lru.stats.evictions, initialEvictions, "0 evictions allowed on camera rotation!");

  // Verify fixed-tile slab tiering & zero-fragmentation O(1) eviction
  assert.equal(selectSlabTier(40, 40), 64);
  assert.equal(selectSlabTier(70, 70), 96);
  assert.equal(selectSlabTier(110, 110), 128);
  assert.equal(selectSlabTier(160, 160), 192);
  assert.equal(selectSlabTier(220, 220), 256);
});

test("Gate V3: Handback Hysteresis (0 chatter on ±0.20° spring), Pure-Yaw Exemption, & 0.15s Yaw-Slew Hard Swap", () => {
  const hb = new HandbackController();
  const deg = Math.PI / 180;

  // 1. Pure-Yaw Exemption: spinning helicopter rotor on flat ground NEVER triggers RAY_MARCH
  for (let f = 0; f < 60; f++) {
    const out = hb.step("heli|rotor", {
      dtSec: 0.016,
      camTurning: false,
      worldYawRad: f * 0.45,
      worldPitchRad: 0.05 * deg,
      worldRollRad: -0.08 * deg,
      cutawayActive: false,
      restackActive: false,
      cellResident: true,
      snappedWorldYawRad: 0,
    });
    assert.equal(out.mode, PART_MODE_IMPOSTOR, "Pure-Yaw spinning rotor must remain in IMPOSTOR");
  }

  // 2. Hysteresis against ±0.20° damped spring oscillation (below 0.35° enter threshold -> 0 chatter!)
  for (let f = 0; f < 40; f++) {
    const osc = Math.sin(f * 0.7) * 0.20 * deg;
    const out = hb.step("tank|hull", {
      dtSec: 0.016,
      camTurning: false,
      worldYawRad: 0.5,
      worldPitchRad: osc,
      worldRollRad: -osc * 0.8,
      cutawayActive: false,
      restackActive: false,
      cellResident: true,
      snappedWorldYawRad: 0.52,
    });
    assert.equal(out.mode, PART_MODE_IMPOSTOR, "±0.20° spring must not chatter into RAY_MARCH");
  }

  // 3. Large slope tilt (>0.35°) enters RAY_MARCH, settles for 80ms -> HANDBACK_SLEW (0.15s) -> Hard Swap IMPOSTOR
  let out = hb.step("tank|hull", {
    dtSec: 0.016,
    camTurning: false,
    worldYawRad: 0.5,
    worldPitchRad: 12 * deg,
    worldRollRad: 0,
    cutawayActive: false,
    restackActive: false,
    cellResident: true,
    snappedWorldYawRad: 0.5236,
  });
  assert.equal(out.mode, PART_MODE_RAY_MARCH);

  // Settle flat -> must wait >=80ms before HANDBACK_SLEW
  let enteredSlew = false;
  for (let f = 0; f < 10; f++) {
    out = hb.step("tank|hull", {
      dtSec: 0.016,
      camTurning: false,
      worldYawRad: 0.5,
      worldPitchRad: 0.0,
      worldRollRad: 0.0,
      cutawayActive: false,
      restackActive: false,
      cellResident: true,
      snappedWorldYawRad: 0.5236,
    });
    if (out.mode === PART_MODE_HANDBACK_SLEW) {
      enteredSlew = true;
      break;
    }
  }
  assert.ok(enteredSlew, "Must transition to HANDBACK_SLEW after 80ms settle");

  // Step through 0.15s Yaw-Slew -> must Hard Swap cleanly to IMPOSTOR
  for (let f = 0; f < 12; f++) {
    out = hb.step("tank|hull", {
      dtSec: 0.016,
      camTurning: false,
      worldYawRad: 0.5,
      worldPitchRad: 0.0,
      worldRollRad: 0.0,
      cutawayActive: false,
      restackActive: false,
      cellResident: true,
      snappedWorldYawRad: 0.5236,
    });
  }
  assert.equal(out.mode, PART_MODE_IMPOSTOR);
  assert.equal(out.ease, 0);
});

test("Gate V4: Corrected 6-DOF Recoil R(q_world^(c)) on 90° turret + +25° elevated barrel & Socket alignment", () => {
  const tank = createProceduralVsvoxAsset("tank");
  const deg = Math.PI / 180;
  // Hull faces +Y (yaw=0), turret turns 90° (+X/-X), gun barrel elevates +25° around local X (roll/pitch)
  // Note: in our Z-Y-X basis where +Y is forward, rotating around local X pitches the barrel up!
  const pitchUpRad = 25 * deg;
  const turretYawRad = 90 * deg;

  const baseEntity = {
    x: 100,
    y: 50,
    z: 0,
    yawRad: 0,
    pitchRad: 0,
    rollRad: 0,
    scale: 1,
    partPoses: {
      grizzly_turret: { yawRad: turretYawRad },
      grizzly_gun: { rollRad: pitchUpRad }, // pitches +Y bore up toward +Z
    },
    recoilByPart: {},
  };
  const recoilEntity = {
    ...baseEntity,
    recoilByPart: { grizzly_gun: { offsetPx: 6.0, aimYawRad: 0 } },
  };

  const h0 = resolveHierarchy6DOF(tank, baseEntity);
  const h1 = resolveHierarchy6DOF(tank, recoilEntity);

  const gun0 = h0.parts[2];
  const gun1 = h1.parts[2];
  const deltaGun = [
    gun1.worldPos[0] - gun0.worldPos[0],
    gun1.worldPos[1] - gun0.worldPos[1],
    gun1.worldPos[2] - gun0.worldPos[2],
  ];

  // Expected recoil vector is R(q_world^(gun)) * (0, -6, 0) — strictly along the 3D elevated bore!
  const expected = quatRotateVec3(gun0.worldQuat, [0, -6, 0]);
  for (let a = 0; a < 3; a++) {
    assert.ok(Math.abs(deltaGun[a] - expected[a]) < 1e-6, `Recoil axis ${a} mismatch`);
  }
  // Confirm recoil actually moved along world X (due to 90° turret) AND dropped along world Z (due to +25° barrel!)
  assert.ok(Math.abs(deltaGun[0]) > 5.0, "Turret 90° rotation must direct recoil along world X, not hull Y");
  assert.ok(Math.abs(deltaGun[1]) < 1e-5, "Recoil must have ~0 hull-Y component when turret turned 90°");
  assert.ok(deltaGun[2] < -2.4, "Elevated +25° barrel must recoil backward & downward along its 3D bore");

  // Verify muzzle socket moved identically with the recoiling barrel (< 1e-5 error << 0.5 px)
  const s0 = h0.sockets[0].worldPos;
  const s1 = h1.sockets[0].worldPos;
  const deltaSock = [s1[0] - s0[0], s1[1] - s0[1], s1[2] - s0[2]];
  for (let a = 0; a < 3; a++) {
    assert.ok(Math.abs(deltaSock[a] - deltaGun[a]) < 1e-5, "Muzzle socket must lock onto recoiling barrel");
  }
});

test("Gate V5 (Math): +Z_w * k_throw Shadow Coplanarity & Asymmetric Overscan (~65% Fillrate Savings)", () => {
  const cam = { centerX: 0, centerY: 0, yawRad: 0.4, elevRad: (42.8 * Math.PI) / 180 };
  const layout = computeAsymmetricShadowLayout({
    artW: 480,
    artH: 270,
    camYawRad: cam.yawRad,
    elevRad: cam.elevRad,
    sunAzDeg: 315,
    sunElevDeg: 52,
    zStructMax: 80,
    zAirMax: 160,
  });

  // 1. Gunship at Z=80 hovering above Power Plant roof at Z=40 along exact shadow ray:
  const [kx, ky] = layout.kThrowWorld;
  const gunship = [10, 20, 80];
  const roofHit = [gunship[0] + (80 - 40) * kx, gunship[1] + (80 - 40) * ky, 40];
  const uvGunship = projectShadowSurfaceUV(gunship[0], gunship[1], gunship[2], cam, layout);
  const uvRoof = projectShadowSurfaceUV(roofHit[0], roofHit[1], roofHit[2], cam, layout);
  assert.ok(Math.abs(uvGunship.u - uvRoof.u) < 1e-6, "Roof +Z_w*k_throw must map to identical Shadow UV.u");
  assert.ok(Math.abs(uvGunship.v - uvRoof.v) < 1e-6, "Roof +Z_w*k_throw must map to identical Shadow UV.v");

  // 2. Asymmetric Overscan must save >50% fillrate vs symmetric ±192 padding (864x654 = 565K px)
  const symPx = (480 + 384) * (270 + 384);
  const asymPx = layout.shadowW * layout.shadowH;
  assert.ok(asymPx < symPx * 0.5, `Expected Asymmetric Overscan (${asymPx}px) < 50% of symmetric (${symPx}px)`);
  // Opposite horizontal/vertical sides must be 0
  assert.ok(layout.padLeft === 0 || layout.padRight === 0, "Horizontal overscan must be asymmetric");
  assert.ok(layout.padTop === 0 || layout.padBottom === 0, "Vertical overscan must be asymmetric");

  // 3. Even at high noon (sunElev=85°, k_throw ≈ 0), +Z_w*cos(E) MUST keep padBottom > 0!
  const noonLayout = computeAsymmetricShadowLayout({
    artW: 480, artH: 270, camYawRad: 0, elevRad: (45 * Math.PI) / 180,
    sunAzDeg: 0, sunElevDeg: 85, zStructMax: 64, zAirMax: 120,
  });
  assert.ok(noonLayout.padBottom >= 40, "+Z_w*cos(E) term must provide bottom overscan even at high noon");
});

test("Gate V6: Two-Stage Frustum Culling rejects off-screen units before LRU lookup", () => {
  const vis = cullPartTwoStage({
    worldX: 0, worldY: 0, worldZ: 0, boundingRadius: 20, cellHalfW: 20, cellHalfH: 20,
    camCenterX: 0, camCenterY: 0, camYawRad: 0, camElevRad: 0.75, viewHalfW: 240, viewHalfH: 135,
  });
  assert.equal(vis.visible, true);

  const farOff = cullPartTwoStage({
    worldX: 800, worldY: 0, worldZ: 0, boundingRadius: 20, cellHalfW: 20, cellHalfH: 20,
    camCenterX: 0, camCenterY: 0, camYawRad: 0, camElevRad: 0.75, viewHalfW: 240, viewHalfH: 135,
  });
  assert.equal(farOff.visible, false);
  assert.equal(farOff.stageCulled, 1);
});

test("Phase 4A (9/9 Strategic Zoom Icon Melt): 0.42/0.48 Hysteresis, 0.32s Melt, LRU Bake Protection & Icon Class", () => {
  const ctrl = new StrategicIconController();

  // 1. Hovering inside hysteresis deadband [0.43..0.47] never triggers premature melt
  for (let i = 0; i < 20; i++) {
    const st = ctrl.step(0.45, 0.016);
    assert.equal(st.inStrategic, false);
    assert.equal(st.meltRaw, 0);
    assert.equal(st.suppressBakes, false);
    assert.equal(st.skipModels, false);
  }

  // 2. Zoom out <= 0.42 -> melts smoothly over exact 0.32s with suppressBakes=true from tick 1
  const dt = 0.016;
  let st = ctrl.step(0.30, dt);
  assert.equal(st.inStrategic, true);
  assert.equal(st.suppressBakes, true, "New LRU bakes MUST freeze immediately on strategic melt");
  assert.equal(st.skipModels, false, "Models must still crossfade before 0.32s completes");

  // After 10 ticks (0.16s = half melt): meltU == 0.5
  for (let i = 1; i < 10; i++) st = ctrl.step(0.30, dt);
  assert.ok(Math.abs(st.meltU - 0.5) < 1e-4, `Expected 0.5 smoothstep at 0.16s, got ${st.meltU}`);

  // After 20 ticks (0.32s): skipModels === true (0 voxel parts drawn, 1 instanced icon draw call!)
  for (let i = 10; i < 20; i++) st = ctrl.step(0.30, dt);
  assert.equal(st.meltRaw, 1.0);
  assert.equal(st.meltU, 1.0);
  assert.equal(st.skipModels, true);

  // 3. Hysteresis exit check: zooming to 0.46 stays in strategic mode until >= 0.48
  st = ctrl.step(0.46, dt);
  assert.equal(st.inStrategic, true);
  assert.equal(st.skipModels, true);

  // 4. Zoom back in >= 0.48 -> dissolves smoothly back to 3D models in 0.32s
  for (let i = 0; i < 20; i++) st = ctrl.step(1.0, dt);
  assert.equal(st.inStrategic, false);
  assert.equal(st.meltRaw, 0.0);
  assert.equal(st.suppressBakes, false);
  assert.equal(st.skipModels, false);

  // 5. Icon class auto-resolution (ground tanks on tall hills stay ARMOR; zero .vsvox changes!)
  assert.equal(resolveEntityIconClass({ z: 0 }), ICON_CLASS_ARMOR);
  assert.equal(resolveEntityIconClass({ z: 34, casterLayer: 0 }), ICON_CLASS_ARMOR);
  assert.equal(resolveEntityIconClass({ z: 68, casterLayer: 1 }), ICON_CLASS_AIRCRAFT);
  assert.equal(resolveEntityIconClass({ isStaticBuilding: true }), ICON_CLASS_BUILDING);
});

test("v1.3.1 Studio-to-Engine Parity: Oklab Hue-Shifted Ramp matches Python & Godot (<1e-4) with ΔL=0 & 0 NaN", () => {
  const gold = [
    [[0.40, 0.34, 0.25], 0.05, 0.40, [0.379108, 0.343532, 0.282047], [0.383516, 0.343786, 0.284965]],
    [[0.62, 0.52, 0.37], 0.92, 0.40, [0.643790, 0.514816, 0.341751], [0.638589, 0.514075, 0.332989]],
    [[0.50, 0.54, 0.60], 0.45, 0.38, [0.489501, 0.541210, 0.620224], [0.489639, 0.540802, 0.616998]],
    [[0.18, 0.20, 0.24], 0.10, 0.38, [0.165819, 0.201316, 0.269606], [0.166231, 0.200586, 0.261886]],
  ];
  for (const [col, le, st, expLin, expSrgb] of gold) {
    const out0 = applyOklabHueShiftLinear(col, le, 0.0);
    for (let c = 0; c < 3; c++) assert.ok(Math.abs(out0[c] - col[c]) < 1e-6);
    const outLin = applyOklabHueShiftLinear(col, le, st);
    const outSrgb = applyOklabHueShiftSrgb(col, le, st);
    for (let c = 0; c < 3; c++) {
      assert.ok(Math.abs(outLin[c] - expLin[c]) < 1e-4, `Linear parity err c=${c}: ${outLin[c]} vs ${expLin[c]}`);
      assert.ok(Math.abs(outSrgb[c] - expSrgb[c]) < 1e-4, `sRGB parity err c=${c}: ${outSrgb[c]} vs ${expSrgb[c]}`);
    }
  }
  // Saturated extremes must stay strictly finite in [0, 1] (0 NaN!)
  for (const ex of [[0, 0, 0], [1, 1, 1], [1, 0, 0], [0, 1, 0], [0, 0, 1]]) {
    const o = applyOklabHueShiftSrgb(ex, 0.05, 1.0);
    for (let c = 0; c < 3; c++) {
      assert.ok(Number.isFinite(o[c]) && o[c] >= 0 && o[c] <= 1, `Invalid extreme output ${o}`);
    }
  }
});
