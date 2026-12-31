/**
 * Automated Node.js Verification Suite for v1.6.6 Universal 2D Motion Runtime & Brush-Parting Parity.
 *
 * Run:
 *   node --check tests/test_v166_motion_runtime.mjs && node --test tests/test_v166_motion_runtime.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  Actuator2D,
  BallisticHopBody2D,
  ChainBody2D,
  DistanceGait2D,
  OrganicWave2D,
  OrbitPath2D,
  RotorBlurState,
  SecondOrderScalar,
  SecondOrderVec2,
  SignalBeacon2D,
  TurretController2D,
  drawRotorBlurDisc2D,
  drawSignalArc2D,
  evaluatePartMotion,
  normalizeMotionSpec,
  resolvePartHierarchyTransforms,
} from "../runtime/sprite_stack_runtime.js";

import {
  TrackBEditorState,
  evalAirForceXY,
} from "../frontend/modules/track_b_editor_gl.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

function makeCanvasMockCtx() {
  const rects = [];
  let saved = 0;
  let restored = 0;
  return {
    globalAlpha: 1.0,
    fillStyle: "#ffffff",
    save() {
      saved += 1;
    },
    restore() {
      restored += 1;
    },
    fillRect(x, y, w, h) {
      rects.push({ x, y, w, h, alpha: this.globalAlpha, fillStyle: this.fillStyle });
    },
    rects,
    getBalance() {
      return { saved, restored };
    },
  };
}

function makeTerrainState(gw = 129, gd = 129, splatSize = 128) {
  const heights = new Float32Array(gw * gd);
  heights.fill(4.0);
  const st = new TrackBEditorState();
  st.loadRaw({ heights, gw, gd, splatSize, cellSize: 4.0, waterLevelZ: 0.0, biome: "temperate" });
  return st;
}

test("SecondOrderScalar & SecondOrderVec2: 20/60/144Hz convergence, overshoot, overdamped, anticipation, fault guards", () => {
  // Multi-rate convergence to unit step
  for (const hz of [20, 60, 144]) {
    const dt = 1.0 / hz;
    const s = new SecondOrderScalar(2.6, 0.85, 0.0, 0.0);
    const v = new SecondOrderVec2(2.6, 0.85, 0.0, { x: 0.0, y: 0.0 });
    for (let i = 0; i < Math.ceil(hz * 2.5); i++) {
      s.step(1.0, dt);
      v.step({ x: 3.0, y: -2.0 }, dt);
    }
    assert.ok(Math.abs(s.y - 1.0) < 0.01, `Scalar ${hz}Hz failed to converge: ${s.y}`);
    assert.ok(Math.hypot(v.y.x - 3.0, v.y.y + 2.0) < 0.02, `Vec2 ${hz}Hz failed to converge`);
  }

  // Underdamped overshoot (z < 1) vs overdamped monotonic (z >= 1)
  const under = new SecondOrderScalar(3.0, 0.35, 0.0, 0.0);
  const over = new SecondOrderScalar(3.0, 1.35, 0.0, 0.0);
  let maxUnder = 0.0;
  let maxOver = 0.0;
  for (let i = 0; i < 180; i++) {
    maxUnder = Math.max(maxUnder, under.step(1.0, 1.0 / 60.0));
    maxOver = Math.max(maxOver, over.step(1.0, 1.0 / 60.0));
  }
  assert.ok(maxUnder > 1.15, `Expected underdamped overshoot > 1.15, got ${maxUnder}`);
  assert.ok(maxOver <= 1.005, `Expected overdamped no overshoot <= 1.005, got ${maxOver}`);

  // Anticipation (r < 0) dips negative initially on positive step (semi-implicit Euler shows on step >= 2)
  const antic = new SecondOrderScalar(2.5, 0.8, -1.5, 0.0);
  let minAntic = 0.0;
  for (let i = 0; i < 6; i++) {
    minAntic = Math.min(minAntic, antic.step(1.0, 1.0 / 60.0));
  }
  assert.ok(minAntic < 0.0, `Expected anticipation initial dip < 0, got ${minAntic}`);

  // Stability under NaN, Infinity, dt=0, huge dt=100
  const sFault = new SecondOrderScalar(2.5, 0.65, 0.0, 1.0);
  assert.equal(sFault.step(10.0, 0.0), 1.0);
  for (const [tgt, dt] of [
    [NaN, 0.016],
    [Infinity, 0.016],
    [-Infinity, 0.016],
    [2.0, NaN],
    [2.0, Infinity],
    [2.0, -1.0],
    [2.0, 100.0],
  ]) {
    const out = sFault.step(tgt, dt);
    assert.ok(Number.isFinite(out), `Non-finite scalar result for (${tgt}, ${dt})`);
  }

  const vFault = new SecondOrderVec2(2.5, 0.65, 0.0, { x: 1.0, y: -1.0 });
  assert.deepEqual(vFault.step({ x: 5.0, y: 5.0 }, 0.0), { x: 1.0, y: -1.0 });
  for (const [tgt, dt] of [
    [{ x: NaN, y: 2.0 }, 0.016],
    [{ x: 1.0, y: Infinity }, 0.016],
    [{ x: 3.0, y: -4.0 }, NaN],
    [{ x: 3.0, y: -4.0 }, 100.0],
  ]) {
    const out = vFault.step(tgt, dt);
    assert.ok(Number.isFinite(out.x) && Number.isFinite(out.y), `Non-finite vec2 result`);
  }
});

test("TurretController2D: unwrapped +/-180 crossing, slew ceiling, arc clamp, isOnTarget", () => {
  const deg = (r) => (r * 180.0) / Math.PI;
  const rad = (d) => (d * Math.PI) / 180.0;

  // +178° -> -178° must move +4° across +180°, NEVER -356°!
  const tc = new TurretController2D({ maxSlewDegS: 120.0, settleFreq: 6.0, settleDamp: 0.9 });
  tc.reset(rad(178.0), 0.0);
  assert.equal(tc.isOnTarget(1.0), true);

  let prevCmd = deg(tc.cmdRelYaw);
  for (let i = 0; i < 12; i++) {
    tc.step(rad(-178.0), 0.0, 1.0 / 60.0);
    const curCmd = deg(tc.cmdRelYaw);
    const stepDeg = curCmd - prevCmd;
    assert.ok(stepDeg >= -1e-6, `Turret whipped backward across +/-180°: step=${stepDeg}`);
    assert.ok(stepDeg <= 120.0 / 60.0 + 1e-4, `Turret exceeded slew ceiling: step=${stepDeg}`);
    prevCmd = curCmd;
  }
  assert.ok(Math.abs(deg(tc.cmdRelYaw) - 182.0) < 0.05, `Expected unwrapped ~182°, got ${deg(tc.cmdRelYaw)}`);
  for (let i = 0; i < 90; i++) tc.step(rad(-178.0), 0.0, 1.0 / 60.0);
  assert.equal(tc.isOnTarget(1.0), true);

  // Hull-local arc clamping
  const tcArc = new TurretController2D({
    maxSlewDegS: 360.0,
    arcLimited: true,
    arcMinDeg: -30.0,
    arcMaxDeg: 45.0,
    settleFreq: 8.0,
    settleDamp: 1.0,
  });
  tcArc.reset(0.0, 0.0);
  for (let i = 0; i < 90; i++) tcArc.step(rad(140.0), 0.0, 1.0 / 60.0);
  assert.ok(Math.abs(deg(tcArc.cmdRelYaw) - 45.0) < 0.01);
  assert.ok(Math.abs(deg(tcArc.relYawRad) - 45.0) < 0.5);
  assert.equal(tcArc.isOnTarget(1.0), true);

  for (let i = 0; i < 90; i++) tcArc.step(rad(-120.0), 0.0, 1.0 / 60.0);
  assert.ok(Math.abs(deg(tcArc.cmdRelYaw) - -30.0) < 0.01);
  assert.ok(Math.abs(deg(tcArc.relYawRad) - -30.0) < 0.5);
});

test("DistanceGait2D: stride-locked zero slip, clipTime map, double-freq bob/twist, instant stop plant", () => {
  const gait = new DistanceGait2D({
    strideVox: 20.0,
    groundSpeedVoxS: 40.0,
    bobAmpPx: 1.5,
    shoulderTwistRad: 0.2,
  });

  // Move exactly 5 vox -> phase = 0.25 -> clipTime = 0.25 * (8 / 16) = 0.125s
  const r1 = gait.step(5.0, 0.1, 8, 16.0);
  assert.equal(r1.moving, true);
  assert.ok(Math.abs(r1.phase - 0.25) < 1e-6);
  assert.ok(Math.abs(r1.clipTime - 0.125) < 1e-6);
  assert.ok(Math.abs(r1.bobPx - 1.5) < 1e-6); // |sin(pi/2)| = 1
  assert.ok(Math.abs(r1.twistRad - 0.2) < 1e-6); // sin(pi/2) = 1

  // Move another 5 vox -> phase = 0.5 -> bob hits 0 (double-freq |sin|)
  const r2 = gait.step(5.0, 0.1, 8, 16.0);
  assert.ok(Math.abs(r2.phase - 0.5) < 1e-6);
  assert.ok(Math.abs(r2.bobPx) < 1e-6);
  assert.ok(Math.abs(r2.twistRad) < 1e-6);

  // Instant stop plant
  const rStop = gait.step(0.0, 0.05, 8, 16.0);
  assert.equal(rStop.moving, false);
  assert.equal(rStop.phase, 0.0);
  assert.equal(rStop.clipTime, 0.0);
  assert.equal(rStop.bobPx, 0.0);
  assert.equal(rStop.twistRad, 0.0);
});

test("ChainBody2D: TOPOLOGY_TRAILING anti-flip + exact lengths; TOPOLOGY_TETHERED Verlet, wind, pinTail, dt=0 freeze", () => {
  // Trailing topology
  const segLens = [10.0, 12.0, 8.0];
  const trail = new ChainBody2D(segLens, ChainBody2D.TOPOLOGY_TRAILING, { maxTurnRad: 0.65 });
  trail.reset({ x: 0.0, y: 0.0 }, 0.0);
  // Reverse straight into body while keeping head facing +X (dot = -1.0 < -0.95)
  const nodesRev = trail.step({ x: -20.0, y: 0.0 }, 0.0, 1.0 / 60.0);
  for (let i = 1; i < nodesRev.length; i++) {
    const dx = nodesRev[i - 1].posXY.x - nodesRev[i].posXY.x;
    const dy = nodesRev[i - 1].posXY.y - nodesRev[i].posXY.y;
    const d = Math.hypot(dx, dy);
    assert.ok(Math.abs(d - segLens[i - 1]) < 1e-4, `Segment ${i - 1} length drifted: ${d}`);
    assert.ok(Number.isFinite(nodesRev[i].yawRad));
    // Anti-flip guarantees perpendicular turn <= maxTurnRad relative to previous segment
    const prevYaw = nodesRev[i - 1].yawRad;
    const turn = Math.abs(Math.atan2(Math.sin(nodesRev[i].yawRad - prevYaw), Math.cos(nodesRev[i].yawRad - prevYaw)));
    assert.ok(turn <= 0.65 + 1e-4, `Segment ${i} exceeded maxTurnRad: ${turn}`);
  }
  // Confirm lateral deflection occurred (not collapsed onto x-axis)
  assert.ok(Math.abs(nodesRev[1].posXY.y) > 0.5, "Reverse anti-flip must bend perpendicularly");

  // Tethered topology with pinTail + wind + dt===0 zero drift
  const tether = new ChainBody2D([10.0, 10.0, 10.0, 10.0], ChainBody2D.TOPOLOGY_TETHERED, {
    pinTail: true,
    tailPosXY: { x: 32.0, y: 0.0 },
    constraintIters: 4,
    damping: 0.96,
  });
  tether.reset({ x: 0.0, y: 0.0 }, 0.0);
  let res;
  for (let i = 0; i < 40; i++) {
    res = tether.step({ x: 0.0, y: 0.0 }, 0.0, 1.0 / 60.0, { x: 0.0, y: 120.0 });
  }
  assert.ok(Math.hypot(res[0].posXY.x, res[0].posXY.y) < 1e-6, "Head must remain pinned at (0,0)");
  assert.ok(Math.hypot(res[4].posXY.x - 32.0, res[4].posXY.y) < 1e-6, "Tail must remain pinned at (32,0)");
  assert.ok(res[2].posXY.y > 1.0, `Expected wind sag along +Y, got ${res[2].posXY.y}`);

  // dt === 0 must produce strictly zero drift
  const snap = res.map((n) => ({ x: n.posXY.x, y: n.posXY.y, yaw: n.yawRad }));
  const frozen = tether.step({ x: 0.0, y: 0.0 }, 0.0, 0.0, { x: 999.0, y: -999.0 });
  for (let i = 0; i < frozen.length; i++) {
    assert.equal(frozen[i].posXY.x, snap[i].x);
    assert.equal(frozen[i].posXY.y, snap[i].y);
    assert.equal(frozen[i].yawRad, snap[i].yaw);
  }
});

test("BallisticHopBody2D: bounce, debris tumble friction, volume preservation, landed event", () => {
  const hop = new BallisticHopBody2D({
    gravityVoxS2: 180.0,
    restitution: 0.55,
    bounceFriction: 0.65,
    angularDamping: 0.70,
    minBounceVelZ: 15.0,
  });
  hop.reset({ x: 0.0, y: 0.0 }, 0.0, 0.0);
  hop.launch({ x: 60.0, y: 0.0 }, 90.0, 8.0, false);

  let landedCount = 0;
  let firstBounceVx = null;
  let firstBounceAng = null;
  for (let i = 0; i < 240; i++) {
    const r = hop.step(1.0 / 60.0);
    // Exact volume preservation: xyScale = 1 / sqrt(squashZ)
    assert.ok(Math.abs(r.xyScale - 1.0 / Math.sqrt(r.squashZ)) < 1e-6);
    if (r.landed) {
      landedCount += 1;
      if (landedCount === 1) {
        firstBounceVx = r.velXY.x;
        firstBounceAng = r.angularVel;
      }
    }
  }
  assert.ok(landedCount >= 2, `Expected multiple bounces, got ${landedCount}`);
  assert.ok(firstBounceVx < 60.0 && Math.abs(firstBounceVx - 60.0 * 0.65) < 1e-4);
  assert.ok(firstBounceAng < 8.0 && Math.abs(firstBounceAng - 8.0 * 0.70) < 1e-4);
  assert.equal(hop.airborne, false);
  assert.equal(hop.altVox, 0.0);
});

test("OrganicWave2D, OrbitPath2D, Actuator2D, RotorBlurState, SignalBeacon2D", () => {
  // OrganicWave2D
  const org = new OrganicWave2D({ baseFreqHz: 1.0, speedFreqGain: 0.1, baseAmpXY: 1.0, speedAmpGain: 0.1, maxAmpXY: 5.0 });
  org.impulseSquash(0.64);
  assert.ok(Math.abs(org.xyScale - 1.25) < 1e-6); // 1/sqrt(0.64) = 1.25
  const orgIdle = org.step(0.0, 0.02);
  const orgFast = org.step(20.0, 0.02);
  assert.ok(orgFast.waveAmpXY > orgIdle.waveAmpXY);
  assert.ok(orgFast.waveFreq > orgIdle.waveFreq);
  assert.ok(Math.abs(orgFast.xyScale - 1.0 / Math.sqrt(orgFast.squashZ)) < 1e-6);

  // OrbitPath2D
  const orb = new OrbitPath2D({ radiusX: 20, radiusY: 10, freqX: 0.5, freqY: 0.5, altBase: 12, altAmp: 4 });
  orb.reset({ x: 10.0, y: -5.0 });
  const o0 = orb.step({ x: 10.0, y: -5.0 }, 0.0);
  assert.ok(Math.abs(o0.posXY.x - 30.0) < 1e-4 && Math.abs(o0.posXY.y + 5.0) < 1e-4);
  assert.equal(o0.altVox, 12.0);
  const o1 = orb.step({ x: 20.0, y: 5.0 }, 0.25);
  assert.ok(Number.isFinite(o1.yawRad) && Math.hypot(o1.offsetXY.x, o1.offsetXY.y) > 0.0);

  // Actuator2D (0 <-> 1 + lock events)
  const act = new Actuator2D({ openDeltaXYZ: [10, 0, 4], openDeltaYawRad: Math.PI * 0.5, freq: 3.5, damp: 0.9 });
  act.reset(0.0);
  act.setTarget(1.0);
  let opened = false;
  let lastOpen;
  for (let i = 0; i < 120; i++) {
    lastOpen = act.step(1.0 / 60.0);
    if (lastOpen.lockedOpen) opened = true;
  }
  assert.equal(opened, true);
  assert.equal(lastOpen.progress, 1.0);
  assert.equal(lastOpen.deltaXYZ.x, 10.0);
  assert.equal(lastOpen.deltaXYZ.z, 4.0);
  assert.ok(Math.abs(lastOpen.deltaYawRad - Math.PI * 0.5) < 1e-6);

  act.setTarget(0.0);
  let closed = false;
  let lastClosed;
  for (let i = 0; i < 120; i++) {
    lastClosed = act.step(1.0 / 60.0);
    if (lastClosed.lockedClosed) closed = true;
  }
  assert.equal(closed, true);
  assert.equal(lastClosed.progress, 0.0);

  // RotorBlurState
  const rotor = new RotorBlurState({ spinUpRate: 2.0, blurStartRpm: 0.3, blurFullRpm: 0.8 });
  assert.equal(rotor.blurAlpha, 0.0);
  let rState;
  for (let i = 0; i < 40; i++) rState = rotor.step(1.0, 1.0 / 60.0);
  assert.equal(rState.rpmNorm, 1.0);
  assert.equal(rState.blurAlpha, 1.0);
  assert.ok(rState.solidBladeAlpha < 0.2);

  // SignalBeacon2D
  const beacon = new SignalBeacon2D({ intervalSec: 0.5, pauseSec: 0.2, burstCount: 2, burstGapSec: 0.08 });
  let pulseCount = 0;
  let sawPause = false;
  for (let i = 0; i < 60; i++) {
    const b = beacon.step(1.0 / 60.0);
    pulseCount += b.pulses.length;
    if (b.inPause) sawPause = true;
  }
  assert.equal(sawPause, true);
  assert.ok(pulseCount >= 2, `Expected >=2 burst pulses, got ${pulseCount}`);
});

test("scan_pause & piston: normalizeMotionSpec, evaluatePartMotion, resolvePartHierarchyTransforms zOffsetPx", () => {
  // Normalization & legacy omission
  const sp = normalizeMotionSpec({ mode: "scan_pause", speed_deg_s: 90, sweep_deg: 45, pause_sec: 1.0 });
  assert.equal(sp.mode, "scan_pause");
  assert.equal(sp.pause_sec, 1.0);
  assert.equal("stroke_px" in sp, false);

  const spBad = normalizeMotionSpec({ mode: "scan_pause", pause_sec: NaN });
  assert.equal(spBad.pause_sec, 0.6);
  assert.equal(normalizeMotionSpec({ mode: "scan_pause", pause_sec: 999 }).pause_sec, 30.0);

  const pi = normalizeMotionSpec({ mode: "piston", speed_deg_s: 90, stroke_px: 6.0 });
  assert.equal(pi.mode, "piston");
  assert.equal(pi.stroke_px, 6.0);
  assert.equal("pause_sec" in pi, false);

  const piBad = normalizeMotionSpec({ mode: "piston", stroke_px: true });
  assert.equal(piBad.stroke_px, 4.0);
  assert.equal(normalizeMotionSpec({ mode: "piston", stroke_px: 200 }).stroke_px, 64.0);

  for (const mode of ["static", "spin", "sweep"]) {
    const leg = normalizeMotionSpec({ mode, pause_sec: 3.0, stroke_px: 8.0 });
    assert.equal("pause_sec" in leg, false);
    assert.equal("stroke_px" in leg, false);
  }

  // evaluatePartMotion("scan_pause"): dwell stays flat at +sweep_deg during pause window
  const spPart = { id: "radar", motion: sp };
  // swDur = (2 * 45) / 90 = 1.0s, pause_sec = 1.0s -> dwell covers [1.0, 2.0) at +45°
  const dwellA = evaluatePartMotion(spPart, { timeSec: 1.15 });
  const dwellB = evaluatePartMotion(spPart, { timeSec: 1.85 });
  assert.ok(Math.abs(dwellA.yawRad - Math.PI / 4) < 1e-6);
  assert.ok(Math.abs(dwellB.yawRad - Math.PI / 4) < 1e-6);

  // evaluatePartMotion("piston") & resolvePartHierarchyTransforms zOffsetPx propagation
  const parts = [
    { id: "hull", parent_id: null, z_offset: 0, slices_per_frame: 8, motion: normalizeMotionSpec({ mode: "static" }) },
    { id: "piston_rod", parent_id: "hull", z_offset: 4, slices_per_frame: 4, motion: pi },
  ];
  // t = 1.0s with speed_deg_s = 90°/s -> sin(pi/2) * 6.0 = +6.0 px
  const ev = evaluatePartMotion(parts[1], { timeSec: 1.0 });
  assert.ok(Math.abs(ev.zOffsetPx - 6.0) < 1e-6);

  const resolved = resolvePartHierarchyTransforms(parts, (p) => evaluatePartMotion(p, { timeSec: 1.0 }));
  assert.ok(Math.abs(resolved.get("piston_rod").effZOffset - 10.0) < 1e-6);
});

test("drawRotorBlurDisc2D & drawSignalArc2D: Canvas2D pixel-snapped smoke tests", () => {
  const ctxRotor = makeCanvasMockCtx();
  drawRotorBlurDisc2D(ctxRotor, 32.4, 18.6, 12.2, 0.85, 0.5, { pixelScale: 1, bladeCount: 2 });
  assert.ok(ctxRotor.rects.length > 20, `Expected non-zero rotor blur draws, got ${ctxRotor.rects.length}`);
  assert.deepEqual(ctxRotor.getBalance(), { saved: 1, restored: 1 });
  for (const r of ctxRotor.rects) {
    assert.ok(Number.isInteger(r.x) && Number.isInteger(r.y) && Number.isInteger(r.w) && Number.isInteger(r.h));
  }

  const ctxArc = makeCanvasMockCtx();
  drawSignalArc2D(ctxArc, 50.3, 40.7, 0.25, 16.4, 1.1, 0.9, "#5ce6ff");
  assert.ok(ctxArc.rects.length > 8, `Expected non-zero signal arc draws, got ${ctxArc.rects.length}`);
  assert.deepEqual(ctxArc.getBalance(), { saved: 1, restored: 1 });
  for (const r of ctxArc.rects) {
    assert.ok(Number.isInteger(r.x) && Number.isInteger(r.y) && r.w === 1 && r.h === 1);
  }

  // Zero / NaN inputs are clean no-ops
  const ctxNoop = makeCanvasMockCtx();
  drawRotorBlurDisc2D(ctxNoop, 10, 10, 12, 0.0, 0.0);
  drawRotorBlurDisc2D(ctxNoop, NaN, 10, 12, 1.0, 0.0);
  drawSignalArc2D(ctxNoop, 10, 10, 0.0, 0.0, 1.0, 0.9);
  drawSignalArc2D(ctxNoop, 10, 10, NaN, 12.0, 1.0, 0.9);
  assert.equal(ctxNoop.rects.length, 0);
});

test("track_b_editor_gl.js: brush-parting flutter=0 time-invariant radial push vs rotor flutter=0.22, 249418 B VRAM, +0 uniforms", () => {
  const st = makeTerrainState();
  st.windVecXY = [0.0, 0.0];
  st.windGustStrength = 0.0;
  assert.equal(st.getVramStats().totalBytes, 249418);

  // Brush parting source packs flutterAmp = 0.0 -> strictly time-invariant radial push
  assert.equal(st.registerBrushPartingSource("walker_0", 0.0, 0.0, 14.0, 2.5), true);
  const bSrc = st._rotorSources.get("walker_0");
  assert.equal(bSrc.flutterAmp, 0.0);
  const fBrushT0 = evalAirForceXY(st, 6.0, 0.0, 0.0, 0.0);
  const fBrushT1 = evalAirForceXY(st, 6.0, 0.0, 0.17, 0.0);
  const fBrushT2 = evalAirForceXY(st, 6.0, 0.0, 0.63, 0.0);
  assert.ok(fBrushT0[0] > 0.5 && Math.abs(fBrushT0[1]) < 1e-6);
  assert.deepEqual(fBrushT1, fBrushT0);
  assert.deepEqual(fBrushT2, fBrushT0);
  assert.equal(st.getVramStats().totalBytes, 249418);

  // Rotor downwash defaults to flutterAmp = 0.22 -> time-varying flutter
  st.unregisterRotorDownwashSource("walker_0");
  assert.equal(st.registerRotorDownwashSource("heli_0", [0.0, 0.0], 0.0, 2.5, 14.0, 28.0), true);
  assert.equal(st._rotorSources.get("heli_0").flutterAmp, 0.22);
  const fRotT0 = evalAirForceXY(st, 6.0, 0.0, 0.0, 0.0);
  const fRotT1 = evalAirForceXY(st, 6.0, 0.0, 0.05, 0.0);
  assert.ok(Math.abs(fRotT1[0] - fRotT0[0]) > 0.05, "Rotor flutterAmp=0.22 must vary over time");
  assert.equal(st.getVramStats().totalBytes, 249418);

  // Confirm +0 new air-field uniforms in GLSL source (reuses u_rotor_rad_ge_ph.w)
  const glSrc = fs.readFileSync(
    path.join(REPO_ROOT, "frontend", "modules", "track_b_editor_gl.js"),
    "utf8"
  );
  assert.match(glSrc, /u_rotor_rad_ge_ph/);
  assert.equal(/u_flutter|u_brush_parting/.test(glSrc), false, "No new flutter/brush uniforms allowed");
});
