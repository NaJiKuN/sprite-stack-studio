/**
 * Automated Node.js Verification Suite for v1.6.2 Batch M2:
 *   1. G4 Order-Independence & D24 Depth-Bucket Math + Negative Control
 *   2. Shader Stage & Contract Verification (voxel_dda.glsl, voxel_impostor.glsl, voxel_post.glsl)
 *   3. Closed-Form Analytical Inverse Deformation (G3 JS Mirror Parity) & SpringVec3 Sub-Step Parity
 *   4. Live export-single-html Viewer Contract (--mode webgl2 & --mode canvas2d, --view-mode wipe)
 *
 * Run: node --test tests/test_v162_webgl_deform.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

import {
  computeD24BucketDepth,
  computeStableDepthSlot,
  computeStableEntityId,
  resolveViewModeInt,
} from "../runtime/voxel_gl_runtime.js";

const D24_MAX = 16777215;

// ---------------------------------------------------------------------------
// Helpers: Shader parsing, comment stripping, G3 deform mirror, SpringVec3 mirror
// ---------------------------------------------------------------------------

function parseShaderStages(src) {
  const stages = {};
  const parts = src.split(/^\/\/\s*@STAGE:\s*([A-Z0-9_]+)\s*$/gm);
  for (let i = 1; i < parts.length; i += 2) {
    stages[parts[i].trim()] = parts[i + 1].trim();
  }
  return stages;
}

function stripGlslComments(src) {
  return src
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/\/\/[^\n]*/g, "");
}

function extractInlineScripts(html) {
  const scripts = [];
  const re = /<script\b[^>]*>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    if (m[1].trim().length > 0) scripts.push(m[1]);
  }
  return scripts;
}

function clampf(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}

function safeFinite(v, fallback) {
  const n = Number(v);
  return Number.isFinite(n) ? n : fallback;
}

// Exact mirror of adapters/godot/SpriteStack2D.gd::_extract_deform_params
function extractDeformParams(params = {}) {
  const shear = Array.isArray(params.shear_xy) ? params.shear_xy : [0, 0];
  const waveAmp = Array.isArray(params.wave_amp_xy) ? params.wave_amp_xy : [0, 0];
  return {
    shear_x: safeFinite(shear[0], 0),
    shear_y: safeFinite(shear[1], 0),
    twist_z: safeFinite(params.twist_z, 0),
    squash_z: Math.max(0.05, safeFinite(params.squash_z, 1)),
    wave_amp_x: safeFinite(waveAmp[0], 0),
    wave_amp_y: safeFinite(waveAmp[1], 0),
    wave_freq: safeFinite(params.wave_freq, 1),
    wave_phase: safeFinite(params.wave_phase, 0),
    wave_anchor_z: clampf(safeFinite(params.wave_anchor_z, 0), 0, 0.99),
    z_base: safeFinite(params.z_base, 0),
    z_span: Math.max(1, safeFinite(params.z_span, 1)),
  };
}

// Exact mirror of adapters/godot/SpriteStack2D.gd::deform_point_3d
function deformPoint3d(p, params) {
  const dp = extractDeformParams(params);
  const u = clampf((p[2] - dp.z_base) / dp.z_span, 0, 1);
  const th = dp.twist_z * u;
  const ct = Math.cos(th);
  const st = Math.sin(th);
  const rx = ct * p[0] - st * p[1];
  const ry = st * p[0] + ct * p[1];
  const aw = Math.max(0, u - dp.wave_anchor_z) / Math.max(1e-4, 1 - dp.wave_anchor_z);
  const waveS = aw * Math.sin(2 * Math.PI * (dp.wave_freq * u - dp.wave_phase));
  return [
    rx + dp.shear_x * u + dp.wave_amp_x * waveS,
    ry + dp.shear_y * u + dp.wave_amp_y * waveS,
    dp.z_base + (p[2] - dp.z_base) * dp.squash_z,
  ];
}

// Exact mirror of adapters/godot/SpriteStack2D.gd::undeform_point_3d
function undeformPoint3d(p, params) {
  const dp = extractDeformParams(params);
  const zSrc = dp.z_base + (p[2] - dp.z_base) / dp.squash_z;
  const u = clampf((zSrc - dp.z_base) / dp.z_span, 0, 1);
  const aw = Math.max(0, u - dp.wave_anchor_z) / Math.max(1e-4, 1 - dp.wave_anchor_z);
  const waveS = aw * Math.sin(2 * Math.PI * (dp.wave_freq * u - dp.wave_phase));
  const qx = p[0] - dp.shear_x * u - dp.wave_amp_x * waveS;
  const qy = p[1] - dp.shear_y * u - dp.wave_amp_y * waveS;
  const th = -dp.twist_z * u;
  const ct = Math.cos(th);
  const st = Math.sin(th);
  return [
    ct * qx - st * qy,
    st * qx + ct * qy,
    zSrc,
  ];
}

// Exact mirror of adapters/godot/SpriteStack2D.gd::SpringVec3
class SpringVec3 {
  constructor(stiffness = 180.0, damping = 14.0) {
    this.pos = [0, 0, 0];
    this.vel = [0, 0, 0];
    this.target = [0, 0, 0];
    this.stiffness = stiffness;
    this.damping = damping;
  }

  step(dt) {
    const clampedDt = clampf(dt, 0, 0.25);
    if (clampedDt <= 0) return this.pos.slice();
    const steps = Math.max(1, Math.ceil(clampedDt * 240.0));
    const h = clampedDt / steps;
    for (let i = 0; i < steps; i++) {
      for (let a = 0; a < 3; a++) {
        const acc = (this.target[a] - this.pos[a]) * this.stiffness - this.vel[a] * this.damping;
        this.vel[a] += acc * h;
        this.pos[a] += this.vel[a] * h;
      }
    }
    return this.pos.slice();
  }

  impulse(dv) {
    if (Number.isFinite(dv[0]) && Number.isFinite(dv[1]) && Number.isFinite(dv[2])) {
      this.vel[0] += dv[0];
      this.vel[1] += dv[1];
      this.vel[2] += dv[2];
    }
  }

  reset(p = [0, 0, 0]) {
    this.pos = p.slice();
    this.vel = [0, 0, 0];
    this.target = p.slice();
  }

  isSettled(eps = 1e-4) {
    const dist = Math.hypot(
      this.pos[0] - this.target[0],
      this.pos[1] - this.target[1],
      this.pos[2] - this.target[2],
    );
    const speed = Math.hypot(this.vel[0], this.vel[1], this.vel[2]);
    return dist <= eps && speed <= eps;
  }
}

function permute(arr) {
  if (arr.length <= 1) return [arr.slice()];
  const out = [];
  for (let i = 0; i < arr.length; i++) {
    const head = arr[i];
    const rest = arr.slice(0, i).concat(arr.slice(i + 1));
    for (const p of permute(rest)) out.push([head, ...p]);
  }
  return out;
}

function simulateCoplanarZBuffer(drawList, { width, height, totalSlots, useDepthBuckets, depthFunc }) {
  const colorBuf = new Uint32Array(width * height);
  const entBuf = new Uint8Array(width * height);
  const depthBuf = new Float64Array(width * height);
  depthBuf.fill(1.0);

  for (let idx = 0; idx < drawList.length; idx++) {
    const surf = drawList[idx];
    const entId = useDepthBuckets ? computeStableEntityId(surf.entKey) : ((idx % 254) + 1);
    const slot = useDepthBuckets ? computeStableDepthSlot(surf.entKey, surf.partKey, totalSlots) : 0;
    const z = computeD24BucketDepth(surf.rawDepth, slot, useDepthBuckets ? totalSlots : 1);
    // Quantize to real D24 integer buffer semantics
    const qz = Math.round(z * D24_MAX) / D24_MAX;
    for (let y = surf.y0; y < surf.y1; y++) {
      for (let x = surf.x0; x < surf.x1; x++) {
        const pi = y * width + x;
        const pass = depthFunc === "LEQUAL" ? qz <= depthBuf[pi] : qz < depthBuf[pi];
        if (pass) {
          depthBuf[pi] = qz;
          colorBuf[pi] = surf.colorRgba;
          entBuf[pi] = entId;
        }
      }
    }
  }
  return { colorBuf, entBuf, depthBuf };
}

// ---------------------------------------------------------------------------
// 1. G4 Order-Independence & D24 Depth-Bucket Math + Negative Control
// ---------------------------------------------------------------------------

test("G4: Stable depth slots & entity IDs are permutation-invariant and bounded", () => {
  const entities = ["tank_alpha", "tank_bravo", "powerplant_0", "gunship_lead"];
  const parts = ["hull", "turret", "barrel"];

  const baselineSlots = new Map();
  const baselineEnts = new Map();
  for (const e of entities) {
    const eid = computeStableEntityId(e);
    assert.ok(eid >= 1 && eid <= 254, `entityId ${eid} must be in [1..254] (255 reserved)`);
    baselineEnts.set(e, eid);
    for (const p of parts) {
      const slot = computeStableDepthSlot(e, p, 64);
      assert.ok(slot >= 0 && slot < 64, `slot ${slot} must be in [0..63]`);
      baselineSlots.set(`${e}|${p}`, slot);
    }
  }

  // Every permutation of entities x parts produces identical slot and entityId
  for (const ePerm of permute(entities)) {
    for (const pPerm of permute(parts)) {
      for (const e of ePerm) {
        assert.equal(computeStableEntityId(e), baselineEnts.get(e));
        for (const p of pPerm) {
          assert.equal(computeStableDepthSlot(e, p, 64), baselineSlots.get(`${e}|${p}`));
        }
      }
    }
  }

  // totalSlots <= 1 collapses cleanly to slot 0
  assert.equal(computeStableDepthSlot("tank_alpha", "hull", 1), 0);
  assert.equal(computeStableDepthSlot("tank_alpha", "hull", 0), 0);

  // resolveViewModeInt contract
  assert.equal(resolveViewModeInt("final"), 0);
  assert.equal(resolveViewModeInt("sprite_stack"), 1);
  assert.equal(resolveViewModeInt("sprite-stack"), 1);
  assert.equal(resolveViewModeInt("STACK"), 1);
  assert.equal(resolveViewModeInt("normals"), 2);
  assert.equal(resolveViewModeInt("normal"), 2);
  assert.equal(resolveViewModeInt("volume_ao"), 3);
  assert.equal(resolveViewModeInt("ao"), 3);
  assert.equal(resolveViewModeInt("wipe"), 4);
  assert.equal(resolveViewModeInt("diagonal-wipe"), 4);
  assert.equal(resolveViewModeInt("unknown_mode"), 0);
  assert.equal(resolveViewModeInt(3), 3);
  assert.equal(resolveViewModeInt(99), 0);
  assert.equal(resolveViewModeInt(-1), 0);
});

test("G4: Software D24 Z-buffer achieves 0 diff pixels on reversed coplanar draw order (with negative control)", () => {
  const surfA = {
    entKey: "tank_alpha",
    partKey: "hull",
    rawDepth: 0.42,
    x0: 2, y0: 2, x1: 14, y1: 14,
    colorRgba: 0x33aaffff >>> 0,
  };
  const surfB = {
    entKey: "tank_bravo",
    partKey: "hull",
    rawDepth: 0.42, // strictly coplanar
    x0: 6, y0: 4, x1: 16, y1: 15,
    colorRgba: 0xff5533ff >>> 0,
  };
  const slotA = computeStableDepthSlot(surfA.entKey, surfA.partKey, 64);
  const slotB = computeStableDepthSlot(surfB.entKey, surfB.partKey, 64);
  assert.notEqual(slotA, slotB, "Test pair must occupy distinct D24 depth-bucket slots");

  const opts = { width: 20, height: 20, totalSlots: 64, useDepthBuckets: true, depthFunc: "LESS" };
  const fwd = simulateCoplanarZBuffer([surfA, surfB], opts);
  const rev = simulateCoplanarZBuffer([surfB, surfA], opts);

  let diffColor = 0;
  let diffEnt = 0;
  for (let i = 0; i < fwd.colorBuf.length; i++) {
    if (fwd.colorBuf[i] !== rev.colorBuf[i]) diffColor++;
    if (fwd.entBuf[i] !== rev.entBuf[i]) diffEnt++;
  }
  assert.equal(diffColor, 0, `Expected 0 differing color pixels with depthBuckets=true, got ${diffColor}`);
  assert.equal(diffEnt, 0, `Expected 0 differing entityId pixels with depthBuckets=true, got ${diffEnt}`);

  // Confirm the overlap region actually had winners drawn (non-vacuous!)
  const overlapPixels = (14 - 6) * (14 - 4);
  const nonOverlapPixels = ((14 - 2) * (14 - 2) - overlapPixels) + ((16 - 6) * (15 - 4) - overlapPixels);
  const expectedWinner = slotA < slotB ? surfA.colorRgba : surfB.colorRgba;
  let matchedWinner = 0;
  for (let y = 4; y < 14; y++) {
    for (let x = 6; x < 14; x++) {
      if (fwd.colorBuf[y * 20 + x] === expectedWinner) matchedWinner++;
    }
  }
  assert.equal(matchedWinner, overlapPixels, "All overlapping coplanar pixels must pick the lower-slot winner");

  // Negative control 1: legacy depthBuckets=false + gl.LEQUAL tie changes winner color & sequential entityId on reversal
  const negLequal = { width: 20, height: 20, totalSlots: 1, useDepthBuckets: false, depthFunc: "LEQUAL" };
  const nFwd = simulateCoplanarZBuffer([surfA, surfB], negLequal);
  const nRev = simulateCoplanarZBuffer([surfB, surfA], negLequal);
  let negColorDiff = 0;
  let negEntDiff = 0;
  for (let i = 0; i < nFwd.colorBuf.length; i++) {
    if (nFwd.colorBuf[i] !== nRev.colorBuf[i]) negColorDiff++;
    if (nFwd.entBuf[i] !== nRev.entBuf[i]) negEntDiff++;
  }
  assert.equal(negColorDiff, overlapPixels, "Legacy LEQUAL coplanar tie must flip every overlapping pixel on draw reversal");
  assert.equal(negEntDiff, nonOverlapPixels, "Legacy sequential entityId flips every non-overlapping pixel on draw reversal");

  // Negative control 2: legacy depthBuckets=false + gl.LESS flips winner & sequential entityId on reversal
  const negLess = { width: 20, height: 20, totalSlots: 1, useDepthBuckets: false, depthFunc: "LESS" };
  const lFwd = simulateCoplanarZBuffer([surfA, surfB], negLess);
  const lRev = simulateCoplanarZBuffer([surfB, surfA], negLess);
  let lessColorDiff = 0;
  let lessEntDiff = 0;
  for (let i = 0; i < lFwd.colorBuf.length; i++) {
    if (lFwd.colorBuf[i] !== lRev.colorBuf[i]) lessColorDiff++;
    if (lFwd.entBuf[i] !== lRev.entBuf[i]) lessEntDiff++;
  }
  assert.equal(lessColorDiff, overlapPixels, "Legacy LESS coplanar draw must flip color winner on reversal");
  assert.equal(lessEntDiff, nonOverlapPixels, "Legacy sequential entityId flips every non-overlapping pixel on draw reversal");
});

test("G4: computeD24BucketDepth monotonicity, [0,1] bounds, identity at totalSlots<=1, and f32 aInstMeta.x round-trip", () => {
  // Identity when totalSlots <= 1
  for (const d of [0, 0.001, 0.123456, 0.5, 0.999999, 1]) {
    assert.equal(computeD24BucketDepth(d, 0, 1), d);
    assert.equal(computeD24BucketDepth(d, 5, 0), d);
  }
  // Clamping out-of-range inputs
  assert.equal(computeD24BucketDepth(-0.5, 0, 64), 0);
  assert.ok(computeD24BucketDepth(1.5, 63, 64) <= 1.0);

  // Strict monotonicity across coarse depth buckets for any fixed slot, and strict ordering across slots within same bucket
  const totalSlots = 64;
  const bucketStep = totalSlots / D24_MAX;
  for (let slot = 0; slot < totalSlots; slot += 7) {
    let prev = -1;
    for (let i = 0; i <= 200; i++) {
      const raw = i / 200;
      const bd = computeD24BucketDepth(raw, slot, totalSlots);
      assert.ok(bd >= 0 && bd <= 1, `bucket depth ${bd} out of [0,1]`);
      assert.ok(bd > prev, `expected strict monotonicity at i=${i}, slot=${slot}: ${bd} <= ${prev}`);
      prev = bd;
    }
  }
  // Within one coarse bucket, higher slot strictly increases quantized depth by exact slot delta / D24_MAX
  const d0 = computeD24BucketDepth(0.5, 0, totalSlots);
  for (let slot = 1; slot < totalSlots; slot++) {
    const ds = computeD24BucketDepth(0.5, slot, totalSlots);
    const diffInt = Math.round((ds - d0) * D24_MAX);
    assert.equal(diffInt, slot, `Expected D24 integer offset ${slot}, got ${diffInt}`);
  }
  // Coarse bucket separation >= 1 bucket preserves original depth ordering regardless of slot
  const nearWorst = computeD24BucketDepth(0.3, totalSlots - 1, totalSlots);
  const farBest = computeD24BucketDepth(0.3 + bucketStep * 2, 0, totalSlots);
  assert.ok(nearWorst < farBest, "Coarse depth delta must beat worst-case slot tiebreak");

  // Exact float32 packing/unpacking round-trip: aInstMeta.x = entityId + stableSlot * 256.0
  // (16-bit integer fits losslessly in IEEE-754 float32's 24-bit significand)
  for (let entityId = 1; entityId <= 255; entityId++) {
    for (let stableSlot = 0; stableSlot <= 255; stableSlot++) {
      const packed = Math.fround(entityId + stableSlot * 256.0);
      const mx = Math.floor(packed + 0.5);
      const unpackedEnt = mx & 255;
      const unpackedSlot = (mx >> 8) & 255;
      assert.equal(unpackedEnt, entityId, `entId round-trip failed for (${entityId}, ${stableSlot})`);
      assert.equal(unpackedSlot, stableSlot, `slot round-trip failed for (${entityId}, ${stableSlot})`);
    }
  }
});

// ---------------------------------------------------------------------------
// 2. Shader Stage & Contract Verification
// ---------------------------------------------------------------------------

test("Shader contracts: zero ESSL struct ternaries & required v1.6.2 symbols across all 3 GLSL files", () => {
  const ddaRaw = fs.readFileSync("runtime/shaders/voxel_dda.glsl", "utf8");
  const impRaw = fs.readFileSync("runtime/shaders/voxel_impostor.glsl", "utf8");
  const postRaw = fs.readFileSync("runtime/shaders/voxel_post.glsl", "utf8");

  // 1. ZERO ESSL-forbidden struct ternaries across all 3 files
  for (const [name, raw] of [["voxel_dda.glsl", ddaRaw], ["voxel_impostor.glsl", impRaw], ["voxel_post.glsl", postRaw]]) {
    const code = stripGlslComments(raw);
    assert.doesNotMatch(
      code,
      /\bVoxelHit\s+[A-Za-z_]\w*\s*=\s*[^;]*\?/,
      `${name} must not initialize a VoxelHit struct via ternary operator (ESSL 3.00 error)`,
    );
    assert.doesNotMatch(
      code,
      /\?\s*(?:marchStack|traceVoxelGrid)\s*\(/,
      `${name} must not select marchStack/traceVoxelGrid via ternary operator`,
    );
  }

  // 2. voxel_dda.glsl stage contracts
  const ddaStages = parseShaderStages(ddaRaw);
  const ddaCommon = stripGlslComments(ddaStages.COMMON_HEADER || "");
  const liveObbFrag = stripGlslComments(ddaStages.LIVE_OBB_FRAG || "");

  assert.match(ddaCommon, /float\s+applyDepthBucket\s*\(\s*float\s+rawDepth\s*,\s*int\s+slot\s*,\s*int\s+totalSlots\s*\)/);
  assert.match(ddaCommon, /VoxelHit\s+marchStack\s*\(/);
  assert.match(ddaCommon, /abs\s*\(\s*d\.z\s*\)\s*<\s*1e-5/, "marchStack must guard near-horizontal |d.z| < 1e-5 rays");
  assert.match(ddaCommon, /oG\.z\s*\+\s*tStart\s*\*\s*d\.z/, "near-horizontal branch must evaluate z at AABB entry tStart");
  assert.match(ddaCommon, /int\s+zStep\s*=\s*\(\s*d\.z\s*<\s*0\.0\s*\)\s*\?\s*-1\s*:\s*1\s*;/, "marchStack must handle bidirectional zStep");
  assert.match(ddaCommon, /if\s*\(\s*enterAxis\s*==\s*0\s*\)[\s\S]*else\s+if\s*\(\s*enterAxis\s*==\s*1\s*\)/, "marchStack must pin enterAxis boundaries");
  assert.match(ddaCommon, /cell\.x\s*==\s*2\s*\|\|\s*cell\.x\s*==\s*0/, "marchStack must handle interior cutaway cell.x == 0");
  assert.match(ddaCommon, /float\s+evalVolumeAoGrid\s*\(/);
  assert.match(ddaCommon, /dot\s*\(\s*off\s*,\s*nLoc\s*\)\s*(?:<=\s*0\.75\s*\)\s*continue|>\s*0\.75)/, "evalVolumeAoGrid must apply 0.75 tangent-plane guard");

  for (const sym of ["uViewMode", "uStackGap", "uWipeOffset", "uDepthSlots"]) {
    assert.ok(liveObbFrag.includes(sym), `LIVE_OBB_FRAG missing uniform ${sym}`);
  }
  assert.match(liveObbFrag, /\(\s*mx\s*>>\s*8\s*\)\s*&\s*255/, "LIVE_OBB_FRAG must unpack instSlot via (mx >> 8) & 255");
  assert.match(liveObbFrag, /if\s*\(\s*effMode\s*==\s*1\s*\)\s*\{\s*h\s*=\s*marchStack\s*\(/, "LIVE_OBB_FRAG must dispatch marchStack with if/else");
  assert.match(liveObbFrag, /gl_FragDepth\s*=\s*applyDepthBucket\s*\(/);

  // 3. voxel_impostor.glsl stage contracts
  const impStages = parseShaderStages(impRaw);
  const impFrag = stripGlslComments(impStages.IMPOSTOR_FRAG || "");
  assert.match(impFrag, /float\s+applyDepthBucket\s*\(\s*float\s+rawDepth\s*,\s*int\s+slot\s*,\s*int\s+totalSlots\s*\)/);
  assert.ok(impFrag.includes("uDepthSlots"), "IMPOSTOR_FRAG missing uDepthSlots");
  assert.match(impFrag, /int\s+instSlot\s*=\s*int\s*\(\s*floor\s*\(\s*vMeta\.w\s*\+\s*0\.5\s*\)\s*\)/, "IMPOSTOR_FRAG must unpack instSlot from vMeta.w");
  assert.match(impFrag, /gl_FragDepth\s*=\s*applyDepthBucket\s*\(\s*rawDepth\s*,\s*instSlot\s*,\s*uDepthSlots\s*\)/);

  // 4. voxel_post.glsl stage contracts (BOTH OUTLINE_FRAG and DISPLAY_COMPOSITE_FRAG)
  const postStages = parseShaderStages(postRaw);
  const outlineFrag = stripGlslComments(postStages.OUTLINE_FRAG || "");
  const compFrag = stripGlslComments(postStages.DISPLAY_COMPOSITE_FRAG || "");

  for (const sym of ["uViewMode", "uWipeOffset", "uArtSize"]) {
    assert.ok(outlineFrag.includes(sym), `OUTLINE_FRAG missing ${sym}`);
    assert.ok(compFrag.includes(sym), `DISPLAY_COMPOSITE_FRAG missing ${sym}`);
  }
  assert.match(
    outlineFrag,
    /uViewMode\s*==\s*1\s*\|\|\s*uViewMode\s*==\s*2\s*\|\|\s*uViewMode\s*==\s*3/,
    "OUTLINE_FRAG must suppress outlines in modes 1/2/3",
  );
  assert.match(
    outlineFrag,
    /if\s*\(\s*uViewMode\s*==\s*4\s*\)[\s\S]*?diag\s*>=\s*0\.25[\s\S]*?return;/,
    "OUTLINE_FRAG must mask wipe mode (4) to diag < 0.25",
  );
  assert.match(
    compFrag,
    /floor\s*\(\s*vUv\s*\*\s*[A-Za-z_]\w*\s*\)/,
    "DISPLAY_COMPOSITE_FRAG must quantize art-pixel coordinates with floor(vUv * ...)",
  );

  // 5. Demo wiring sanity check
  const demoHtml = fs.readFileSync("runtime/path_b_demo.html", "utf8");
  assert.ok(demoHtml.includes("depthBuckets: true"), "path_b_demo.html must enable depthBuckets");
  for (const mode of ["sprite_stack", "normals", "volume_ao", "wipe"]) {
    assert.ok(demoHtml.includes(`value="${mode}"`), `path_b_demo.html missing view mode option ${mode}`);
  }
});

// ---------------------------------------------------------------------------
// 3. Closed-Form Analytical Inverse Deformation (G3 JS Mirror) & SpringVec3
// ---------------------------------------------------------------------------

test("G3: Analytical deform_point_3d / undeform_point_3d round-trip (<1e-5) & exact root anchoring", () => {
  const squashCases = [0.05, 0.25, 0.7, 1.0, 1.6, 2.5];
  const points = [
    [0, 0, 0],
    [12.5, -7.25, 0],
    [12.5, -7.25, 10],
    [-18.0, 21.5, 20],
    [6.0, 9.0, 32],
    [-3.5, -14.2, 48],
  ];

  let maxErr = 0;
  for (const squashZ of squashCases) {
    const params = {
      shear_xy: [14.5, -9.25],
      twist_z: 1.85,
      squash_z: squashZ,
      wave_amp_xy: [7.5, -5.0],
      wave_freq: 2.25,
      wave_phase: 0.37,
      wave_anchor_z: 0.25,
      z_base: 0,
      z_span: 48,
    };
    for (const p of points) {
      const deformed = deformPoint3d(p, params);
      const recovered = undeformPoint3d(deformed, params);
      for (let a = 0; a < 3; a++) {
        const err = Math.abs(recovered[a] - p[a]);
        if (err > maxErr) maxErr = err;
      }
      // Also verify reverse direction: deform(undeform(q)) == q
      const back = deformPoint3d(recovered, params);
      for (let a = 0; a < 3; a++) {
        const err = Math.abs(back[a] - deformed[a]);
        if (err > maxErr) maxErr = err;
      }
    }
  }
  assert.ok(maxErr < 1e-5, `Expected deform/undeform round-trip max error < 1e-5, got ${maxErr}`);

  // Exact 0.0 displacement for wave & twist/shear when u <= anchor_z (with wave-only and full anchor tests)
  const waveOnlyParams = {
    shear_xy: [0, 0],
    twist_z: 0,
    squash_z: 1.0,
    wave_amp_xy: [12.0, -9.5],
    wave_freq: 3.0,
    wave_phase: 0.19,
    wave_anchor_z: 0.35,
    z_base: 4.0,
    z_span: 40.0,
  };
  const zeroWaveParams = { ...waveOnlyParams, wave_amp_xy: [0, 0] };
  for (const zFrac of [-0.1, 0.0, 0.15, 0.35]) {
    const p = [9.0, -4.0, 4.0 + zFrac * 40.0];
    const dw = deformPoint3d(p, waveOnlyParams);
    const d0 = deformPoint3d(p, zeroWaveParams);
    assert.deepEqual(dw, p, `Wave displacement must be exact 0.0 at u <= anchor_z (zFrac=${zFrac})`);
    assert.deepEqual(dw, d0);
  }
  // Above anchor_z, wave displacement must be strictly non-zero
  const pAbove = [9.0, -4.0, 4.0 + 0.65 * 40.0];
  const dAbove = deformPoint3d(pAbove, waveOnlyParams);
  assert.ok(Math.hypot(dAbove[0] - pAbove[0], dAbove[1] - pAbove[1]) > 0.5, "Wave must displace points above anchor_z");

  // squash_z clamps strictly to >= 0.05
  const clampedLo = deformPoint3d([1, 2, 20], { squash_z: -3.0, z_base: 0, z_span: 20 });
  const explicitMin = deformPoint3d([1, 2, 20], { squash_z: 0.05, z_base: 0, z_span: 20 });
  assert.deepEqual(clampedLo, explicitMin);
});

test("G3: SpringVec3 240Hz sub-step invariance across dt, impulse, settle, and reset", () => {
  const dts = [0.004, 0.016, 0.05, 0.2];
  const totalTime = 1.0;
  const finals = [];

  for (const dt of dts) {
    const s = new SpringVec3(180.0, 14.0);
    s.target = [1.0, -0.5, 0.75];
    s.impulse([2.5, -1.2, 0.8]);
    assert.equal(s.isSettled(), false);
    const steps = Math.round(totalTime / dt);
    for (let i = 0; i < steps; i++) {
      s.step(dt);
    }
    finals.push(s.pos);
  }

  let maxSpread = 0;
  for (let i = 1; i < finals.length; i++) {
    for (let a = 0; a < 3; a++) {
      const diff = Math.abs(finals[i][a] - finals[0][a]);
      if (diff > maxSpread) maxSpread = diff;
    }
  }
  assert.ok(maxSpread < 1e-3, `Expected SpringVec3 sub-step spread < 1e-3 across dt=${dts}, got ${maxSpread}`);

  // Settle convergence, reset, non-finite impulse guard, dt=0 no-op
  const sp = new SpringVec3(180.0, 14.0);
  sp.target = [0.5, 0.0, -0.25];
  for (let i = 0; i < 40; i++) sp.step(0.1);
  assert.equal(sp.isSettled(1e-4), true, "SpringVec3 should settle at target after 4s");
  sp.impulse([Number.NaN, 1.0, 0.0]);
  assert.equal(sp.isSettled(1e-4), true, "Non-finite impulse must be ignored");
  const snap = sp.step(0.0);
  assert.deepEqual(snap, sp.pos);
  sp.reset([0, 0, 0]);
  assert.equal(sp.isSettled(), true);
  assert.deepEqual(sp.pos, [0, 0, 0]);
});

// ---------------------------------------------------------------------------
// 4. Live export-single-html Viewer Contract (webgl2 & canvas2d)
// ---------------------------------------------------------------------------

test("export-single-html (--mode webgl2 & --mode canvas2d, --view-mode wipe) emits valid JS & contracts", () => {
  const assetPath = "adapters/godot/vertical_slice/assets/grizzly_v2.vsvox";
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "v162_webgl_deform_"));

  try {
    // 1. WebGL2 export with --view-mode wipe
    const webglOut = path.join(tmpDir, "grizzly_webgl2.html");
    execFileSync(
      "python3",
      ["cli.py", "export-single-html", assetPath, "--out", webglOut, "--mode", "webgl2", "--view-mode", "wipe"],
      { encoding: "utf8" },
    );
    const webglHtml = fs.readFileSync(webglOut, "utf8");
    const webglScripts = extractInlineScripts(webglHtml);
    assert.ok(webglScripts.length >= 1, "webgl2 export must contain inline <script>");
    for (let i = 0; i < webglScripts.length; i++) {
      const checkFile = path.join(tmpDir, `check_webgl2_${i}.js`);
      fs.writeFileSync(checkFile, webglScripts[i], "utf8");
      execFileSync(process.execPath, ["--check", checkFile], { encoding: "utf8" });
    }
    assert.ok(webglHtml.includes("setViewMode"), "webgl2 HTML missing setViewMode");
    assert.ok(webglHtml.includes("depthBuckets"), "webgl2 HTML missing depthBuckets");
    assert.ok(webglHtml.includes("viewMode"), "webgl2 HTML missing viewMode");
    assert.match(webglHtml, /const\s+__VS_INITIAL_VIEW_MODE\s*=\s*"wipe"/, "webgl2 HTML must bake initial wipe viewMode");
    assert.match(webglHtml, /const\s+__VS_DEPTH_BUCKETS\s*=\s*true/, "webgl2 HTML must enable depthBuckets by default");
    assert.match(webglHtml, /<option\s+value="wipe"\s+selected>/, "webgl2 HUD select must preselect wipe");

    // 2. Canvas2D export with --view-mode wipe (must emit valid JS and degrade cleanly)
    const c2dOut = path.join(tmpDir, "grizzly_canvas2d.html");
    execFileSync(
      "python3",
      ["cli.py", "export-single-html", assetPath, "--out", c2dOut, "--mode", "canvas2d", "--view-mode", "wipe"],
      { encoding: "utf8" },
    );
    const c2dHtml = fs.readFileSync(c2dOut, "utf8");
    const c2dScripts = extractInlineScripts(c2dHtml);
    assert.ok(c2dScripts.length >= 1, "canvas2d export must contain inline <script>");
    for (let i = 0; i < c2dScripts.length; i++) {
      const checkFile = path.join(tmpDir, `check_canvas2d_${i}.js`);
      fs.writeFileSync(checkFile, c2dScripts[i], "utf8");
      execFileSync(process.execPath, ["--check", checkFile], { encoding: "utf8" });
    }
    assert.ok(c2dHtml.includes("setViewMode"), "canvas2d HTML missing setViewMode");
    assert.ok(c2dHtml.includes("viewMode"), "canvas2d HTML missing viewMode");
    assert.match(c2dHtml, /const\s+__VS_INITIAL_VIEW_MODE\s*=\s*"final"/, "canvas2d HTML must degrade wipe cleanly to final");
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
