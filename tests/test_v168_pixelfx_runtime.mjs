/**
 * Automated Node.js Verification Suite for v1.6.8 PixelFX Craft Engine (`vsvfx/1`),
 * 25 VFX_RAMPS, 121/121 Integer Half-Up fitRamp, 24 Presets (6+18), Bayer 4x4,
 * Behind-Ink Additive Glow, Anti-Blink Loops, Act Choreography & Track B v287 Parity.
 *
 * Run:
 *   node --check tests/test_v168_pixelfx_runtime.mjs && node --test tests/test_v168_pixelfx_runtime.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";

import {
  ALL_VFX_PRESETS,
  BAYER4,
  BUILTIN_VFX_PRESETS,
  VFX_EASE_MODES,
  VFX_EXTENDED_PRESETS,
  VFX_FADE_MODES,
  VFX_RAMPS,
  VfxTreePlayer2D,
  bayer4Keep,
  compileVfxTree,
  drawVfxTree2D,
  evalVfxEase,
  fitRamp,
  getAllVfxPresetNames,
  getVfxPreset,
  transformLocalAngle,
  transformLocalXY,
  vfxCycle,
  vfxLoopNoise,
} from "../runtime/sprite_stack_runtime.js?v=287";

import {
  TrackBEditorState,
} from "../frontend/modules/track_b_editor_gl.js";

function makeCanvasMockCtx() {
  const ops = [];
  const rects = [];
  let saved = 0;
  let restored = 0;
  let compOp = "source-over";
  return {
    globalAlpha: 1.0,
    fillStyle: "#ffffff",
    get globalCompositeOperation() {
      return compOp;
    },
    set globalCompositeOperation(v) {
      compOp = v;
      ops.push({ type: "comp", value: v });
    },
    save() {
      saved += 1;
      ops.push({ type: "save" });
    },
    restore() {
      restored += 1;
      compOp = "source-over";
      ops.push({ type: "restore" });
    },
    fillRect(x, y, w, h) {
      const rec = { x, y, w, h, alpha: this.globalAlpha, fillStyle: this.fillStyle, compOp };
      rects.push(rec);
      ops.push({ type: "rect", ...rec });
    },
    ops,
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

test("VFX_RAMPS (25) & integer half-up fitRamp (121/121 pairs + edge cases)", () => {
  const expectedRamps = [
    "fire", "ember", "lava", "smoke", "dust",
    "ice", "water", "electric", "volt", "poison",
    "holy", "heal", "arcane", "shadow", "blood",
    "earth", "stone", "gold", "leaf", "neon",
    "cyber", "plasma", "frost", "acid", "steam",
  ].sort();
  assert.equal(Object.keys(VFX_RAMPS).length, 25);
  assert.deepEqual(Object.keys(VFX_RAMPS).sort(), expectedRamps);

  let checked = 0;
  for (let L = 2; L <= 12; L++) {
    const ramp = Array.from({ length: L }, (_, i) => `#${i.toString(16).padStart(2, "0")}0000`);
    for (let n = 2; n <= 12; n++) {
      const out = fitRamp(ramp, n);
      assert.equal(out.length, n);
      assert.equal(out[0], ramp[0]);
      assert.equal(out[n - 1], ramp[L - 1]);
      const expected = [ramp[0]];
      for (let i = 1; i < n - 1; i++) {
        const idx = Math.floor((i * (L - 1) * 2 + (n - 1)) / (2 * (n - 1)));
        expected.push(ramp[idx]);
      }
      expected.push(ramp[L - 1]);
      assert.deepEqual(out, expected, `fitRamp divergence at L=${L}, n=${n}`);
      checked += 1;
    }
  }
  assert.equal(checked, 121);

  const r6 = ["#00", "#11", "#22", "#33", "#44", "#55"];
  assert.deepEqual(fitRamp(r6, 3), ["#00", "#33", "#55"]);
  assert.deepEqual(fitRamp(r6, 5), ["#00", "#11", "#33", "#44", "#55"]);
  const r4 = ["#aa", "#bb", "#cc", "#dd"];
  assert.deepEqual(fitRamp(r4, 7), ["#aa", "#bb", "#bb", "#cc", "#cc", "#dd", "#dd"]);
  assert.deepEqual(fitRamp([], 4), []);
  assert.deepEqual(fitRamp(r4, 0), []);
  assert.deepEqual(fitRamp(r4, 1), ["#aa"]);
  assert.deepEqual(fitRamp(["#123456"], 4), ["#123456", "#123456", "#123456", "#123456"]);
});

test("6 core + 18 extended = 24 ALL_VFX_PRESETS compile cleanly with zero Oklab stop collapse", () => {
  assert.equal(Object.keys(BUILTIN_VFX_PRESETS).length, 6);
  assert.equal(Object.keys(VFX_EXTENDED_PRESETS).length, 18);
  assert.equal(Object.keys(ALL_VFX_PRESETS).length, 24);
  assert.equal(getAllVfxPresetNames().length, 24);

  const extEntries = Object.entries(VFX_EXTENDED_PRESETS);
  assert.equal(extEntries.filter(([, v]) => Boolean(v.loop)).length, 9);
  assert.equal(extEntries.filter(([, v]) => !v.loop).length, 9);

  for (const name of getAllVfxPresetNames()) {
    const spec = getVfxPreset(name);
    const res = compileVfxTree(spec);
    assert.equal(res.ok, true, `${name} failed: ${res.report.errors.join("; ")}`);
    assert.equal(res.report.degraded, false, `${name} degraded`);
    assert.equal(res.report.palette_locked, true, `${name} unlocked`);
    for (const node of res.compiled.nodes) {
      assert.equal(
        new Set(node.ramp).size,
        node.ramp.length,
        `Oklab stop collapse in ${name}.${node.id}`
      );
    }
  }
});

test("bayer4Keep, evalVfxEase, vfxCycle, vfxLoopNoise goldens & canonical transforms", () => {
  assert.deepEqual(VFX_FADE_MODES, ["alpha", "bayer4", "shrink"]);
  assert.deepEqual(VFX_EASE_MODES, ["linear", "outQuad", "outQuart", "outExpo", "inBack", "outBounce"]);
  assert.deepEqual(BAYER4, [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]);

  for (let y = -8; y < 8; y++) {
    for (let x = -8; x < 8; x++) {
      const thr = (BAYER4[((y & 3) << 2) | (x & 3)] + 0.5) / 16.0;
      assert.equal(bayer4Keep(x, y, thr + 1e-6), true);
      assert.equal(bayer4Keep(x, y, thr - 1e-6), false);
    }
  }

  for (const mode of VFX_EASE_MODES) {
    assert.equal(evalVfxEase(mode, 0.0), 0.0);
    assert.equal(evalVfxEase(mode, -0.5), 0.0);
    assert.equal(evalVfxEase(mode, NaN), 0.0);
    assert.equal(evalVfxEase(mode, 1.0), 1.0);
    assert.equal(evalVfxEase(mode, 1.5), 1.0);
  }
  assert.ok(evalVfxEase("inBack", 0.42) < -0.09);

  assert.ok(Math.abs(vfxCycle(-0.25, 1.0) - 0.75) < 1e-15);
  assert.equal(vfxCycle(-1e-17, 1.0), 0.0);
  assert.equal(vfxCycle(0.0, 1.0), 0.0);
  assert.equal(vfxCycle(NaN, 1.0), 0.0);
  assert.equal(vfxCycle(0.5, 0.0), 0.0);
  assert.equal(vfxCycle(0.5, -1.0), 0.0);
  assert.ok(vfxCycle(1.0 - Number.EPSILON, 1.0) < 1.0);

  // Exact cross-language golden vectors matching Python/Godot (< 1e-9)
  const goldens = [
    [[0.0, 0.0, 0.0, 0], 0.04318333880892441],
    [[0.0, 0.0, 1.0, 0], 0.04318333880892441],
    [[1.5, -2.25, 0.37, 42], -0.9564611712878985],
    [[-3.0, 4.0, 0.75, 0x1337BEEF], 0.9017242128736526],
    [[2.0, 2.0, 0.5, -1], -0.14554986178208434],
  ];
  for (const [args, exp] of goldens) {
    assert.ok(Math.abs(vfxLoopNoise(...args) - exp) < 1e-9, `Golden mismatch for ${args}`);
  }
  assert.ok(Math.abs(vfxLoopNoise(1.5, -2.25, 0.0, 42) - vfxLoopNoise(1.5, -2.25, 1.0, 42)) < 1e-12);

  // Canonical flip -> rotate -> yaw
  const xy = transformLocalXY(1.0, 0.0, true, false, Math.PI / 2);
  assert.ok(Math.abs(xy[0]) < 1e-12 && Math.abs(xy[1] + 1.0) < 1e-12);
  assert.ok(
    Math.abs(
      transformLocalAngle(0.25, true, false, Math.PI / 2) -
        (Math.atan2(Math.sin(0.25), -Math.cos(0.25)) + Math.PI / 2)
    ) < 1e-12
  );
});

test("compileVfxTree: extends+ramp_preset+palette_id, loop hard-rejects & act rules", () => {
  // extends + valid ramp_preset clears inherited palette_id
  const rpOk = compileVfxTree({ extends: "armor_hit_spark", ramp_preset: "arcane" });
  assert.equal(rpOk.ok, true);
  assert.equal(rpOk.report.palette_locked, false);
  assert.equal(rpOk.report.degraded, false);
  assert.equal(rpOk.compiled.nodes[0].ramp[0].toLowerCase(), VFX_RAMPS.arcane[0].toLowerCase());

  // extends + invalid ramp_preset keeps inherited palette_id + degraded
  const rpBad = compileVfxTree({ extends: "armor_hit_spark", ramp_preset: "bogus_ramp" });
  assert.equal(rpBad.ok, true);
  assert.equal(rpBad.report.degraded, true);
  assert.equal(rpBad.report.palette_locked, true);

  // loop:true hard-rejects
  assert.equal(
    compileVfxTree({
      schema: "vsvfx/1",
      role: "loop_ambient",
      loop: true,
      loop_period_s: 0.0,
      nodes: [{ id: "f", kind: "flash", ramp: ["#fff", "#f00"], envelope: { start_s: 0, appear_s: 0.1, climax_s: 0.2, sustain_s: 0.3, dissipate_s: 0.4 } }],
    }).ok,
    false
  );
  assert.equal(compileVfxTree({ extends: "melee_slash", loop: true, loop_period_s: 0.6 }).ok, false);
  assert.equal(
    compileVfxTree({ extends: "melee_slash", loop: true, loop_period_s: 0.6, act: null }).ok,
    true
  );

  // act validation, sorting, kick_s=0.16 default, duration_s extension
  const actRes = compileVfxTree({
    extends: "armor_hit_spark",
    act: {
      windup_s: 0.02,
      release_s: 0.08,
      recovery_s: 0.2,
      hits: [
        { t_s: 1.1, tag: "second", kick_px: 4.0 },
        { t_s: 0.08, tag: "first", kick_px: 2.0 },
      ],
    },
  });
  assert.equal(actRes.ok, true);
  assert.deepEqual(actRes.compiled.act.hits.map((h) => h.tag), ["first", "second"]);
  assert.equal(actRes.compiled.act.hits[0].kick_s, 0.16);
  assert.equal(actRes.compiled.act.hits[1].kick_s, 0.16);
  assert.ok(actRes.report.budget.duration_s >= 1.1);
  assert.ok(actRes.report.budget.duration_s > actRes.report.budget.visual_duration_s);

  // malformed act rejected
  assert.equal(
    compileVfxTree({
      extends: "armor_hit_spark",
      act: { windup_s: 0.3, release_s: 0.1, recovery_s: 0.1, hits: [] },
    }).ok,
    false
  );
});

test("VfxTreePlayer2D: looping monotonic _elapsed, anti-blink, stop() fade & act_hit lifecycle", () => {
  // 1. Loop monotonicity, anti-blink, stop(fadeOutS) mid-fade & full decay
  const torch = compileVfxTree("fire_torch");
  const lp = new VfxTreePlayer2D(torch.compiled);
  assert.equal(lp.isLooping(), true);
  assert.equal(lp.isStopping(), false);
  lp.step(0.4);
  const e1 = lp._elapsed;
  lp.step(1.2); // crosses period
  assert.ok(lp._elapsed > e1 + 1.0, "Monotonic _elapsed must not be wrapped by fposmod");
  assert.ok(lp.getActiveCount() > 0, "Looping VFX must remain non-empty across period");
  assert.equal(lp.isFinished(), false);

  lp.stop(0.2);
  assert.equal(lp.isStopping(), true);
  lp.step(0.1);
  assert.equal(lp.isFinished(), false, "Mid-fade must not finish early");
  assert.ok(lp.getActiveCount() > 0, "Mid-fade must still emit primitives");
  lp.step(0.15);
  assert.equal(lp.isFinished(), true);
  assert.equal(lp.getActiveCount(), 0);

  // 2. act_hit supersedes game_feel, drains after _finished, and suppresses on _stopping
  const lateSpec = compileVfxTree({
    extends: "armor_hit_spark",
    act: {
      windup_s: 0.0,
      release_s: 0.05,
      recovery_s: 0.1,
      hits: [{ t_s: 1.0, tag: "finisher", kick_px: 3.0 }],
    },
  });
  const ap = new VfxTreePlayer2D(lateSpec.compiled);
  const ev0 = ap.popDueEvents(0.0);
  assert.equal(ev0.filter((e) => e.kind === "game_feel").length, 0, "act.hits must supersede game_feel");
  assert.equal(ev0.filter((e) => e.kind === "act_hit").length, 0);
  ap.step(2.0); // finishes AND crosses hit at t=1.0
  assert.equal(ap.isFinished(), true);
  const lateEvs = ap.popDueEvents();
  assert.equal(lateEvs.filter((e) => e.kind === "act_hit").length, 1, "Terminal hit must drain after _finished");

  // Suppressed on _stopping
  const sp = new VfxTreePlayer2D(lateSpec.compiled);
  sp.stop(0.5);
  sp.step(1.2);
  assert.equal(sp.popDueEvents().filter((e) => e.kind === "act_hit").length, 0);
});

test("drawVfxTree2D: behind-ink lighter glow pass order, artillery balance, pre-dither bayer4 & det-signed arc", () => {
  // 1. artillery_explosion (glow_k == 0) preserves {saved: 1, restored: 1}
  const art = compileVfxTree("artillery_explosion");
  const artP = new VfxTreePlayer2D(art.compiled);
  artP.step(0.05);
  const artCtx = makeCanvasMockCtx();
  assert.ok(drawVfxTree2D(artCtx, artP, 64, 32, 2, "all") > 0);
  assert.deepEqual(artCtx.getBalance(), { saved: 1, restored: 1 });

  // 2. glow_k > 0 runs lighter pass BEFORE crisp #0b0f14 ink outline & fill
  const glow = compileVfxTree({
    schema: "vsvfx/1",
    role: "hit_spark",
    seed: 3,
    nodes: [
      {
        id: "gf",
        kind: "flash",
        radius_px: 5,
        pixel_size: 2,
        outline_px: 1,
        glow_k: 0.7,
        ramp: ["#ffffff", "#feae34"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.1, sustain_s: 0.2, dissipate_s: 0.4 },
      },
    ],
  });
  const glowP = new VfxTreePlayer2D(glow.compiled);
  glowP.step(0.1);
  const glowCtx = makeCanvasMockCtx();
  assert.ok(drawVfxTree2D(glowCtx, glowP, 64, 32, 2, "over") > 0);
  const firstLighterIdx = glowCtx.rects.findIndex((r) => r.compOp === "lighter");
  const firstInkIdx = glowCtx.rects.findIndex((r) => r.fillStyle.toLowerCase() === "#0b0f14");
  assert.ok(firstLighterIdx >= 0, "Expected lighter glow pass rects");
  assert.ok(firstInkIdx > firstLighterIdx, "lighter glow pass must execute strictly BEFORE ink outline");

  // 3. Pre-dither 4-edge exterior bayer4 outline (zero opaque interior ink plugs)
  const bay = compileVfxTree({
    schema: "vsvfx/1",
    role: "hit_spark",
    seed: 7,
    nodes: [
      {
        id: "bf",
        kind: "flash",
        radius_px: 5,
        pixel_size: 2,
        outline_px: 1,
        fade_mode: "bayer4",
        ramp: ["#ffffff", "#fee761"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.5, sustain_s: 0.5, dissipate_s: 1.0 },
      },
    ],
  });
  const bayP = new VfxTreePlayer2D(bay.compiled);
  bayP.step(0.75); // alpha = 0.50
  const bayCtx = makeCanvasMockCtx();
  assert.ok(drawVfxTree2D(bayCtx, bayP, 64, 32, 1, "over") > 0);
  const inkCells = new Set();
  const fillCells = new Set();
  for (const r of bayCtx.rects) {
    for (let dy = 0; dy < r.h; dy++) {
      for (let dx = 0; dx < r.w; dx++) {
        const key = `${r.x + dx},${r.y + dy}`;
        if (r.fillStyle.toLowerCase() === "#0b0f14") inkCells.add(key);
        else fillCells.add(key);
      }
    }
  }
  assert.ok(inkCells.size > 0 && fillCells.size > 0);
  for (const k of inkCells) {
    assert.equal(fillCells.has(k), false, `Bayer4 ink overlaps fill at ${k}`);
  }

  // 4. det-signed arc reflection (flip_x flips jitter sign -> non-identical arc geometry)
  const arcBase = {
    schema: "vsvfx/1",
    role: "melee_slash",
    seed: 19,
    nodes: [
      {
        id: "a0",
        kind: "arc",
        count: 1,
        radius_px: 12,
        spread_deg: 60,
        flip_x: false,
        ramp: ["#ffffff", "#2ce8f5"],
        envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.1, sustain_s: 0.2, dissipate_s: 0.4 },
      },
    ],
  };
  const arcN = new VfxTreePlayer2D(compileVfxTree(arcBase).compiled);
  const arcF = new VfxTreePlayer2D(
    compileVfxTree({ ...arcBase, nodes: [{ ...arcBase.nodes[0], flip_x: true }] }).compiled
  );
  arcN.step(0.1);
  arcF.step(0.1);
  const pn = arcN.getDrawPrimitives("over")[0];
  const pf = arcF.getDrawPrimitives("over")[0];
  assert.ok(pn && pf);
  assert.ok(Math.abs(pn.jitter + pf.jitter) < 1e-9, `Expected det=-1 jitter negation: ${pn.jitter} vs ${pf.jitter}`);
});

test("TrackBEditorState.playVfxTree: all 24 presets, finite light_pulse TTL, act_summary & 249418 B VRAM", () => {
  const st = makeTerrainState();
  assert.equal(st.getVramStats().totalBytes, 249418);

  for (const name of getAllVfxPresetNames()) {
    const res = st.playVfxTree(name, [0, 0]);
    assert.equal(res.ok, true, `playVfxTree failed for ${name}`);
    assert.equal(st.getVramStats().totalBytes, 249418);
  }
  // Clear lights triggered by loop above
  for (let i = 0; i < 60; i++) st.stepAirField(0.2);

  // fire_torch: valid loop playback; also extend fire_torch with light_pulse to prove finite TTL reap
  const torchRes = st.playVfxTree("fire_torch", [0, 0]);
  assert.equal(torchRes.ok, true);
  assert.equal(torchRes.act_summary.hit_count, 0);
  const torchLitSpec = getVfxPreset("fire_torch");
  torchLitSpec.nodes.push({
    id: "torch_lp",
    kind: "light_pulse",
    z_layer: "ground",
    radius_px: 14,
    ramp: ["#feae34", "#f77622"],
    envelope: { start_s: 0.0, appear_s: 0.0, climax_s: 0.3, sustain_s: 0.6, dissipate_s: 1.2 },
  });
  const torchLitRes = st.playVfxTree(torchLitSpec, [2, 2]);
  assert.equal(torchLitRes.ok, true);
  assert.equal(torchLitRes.triggered_lights, 1);
  assert.equal(st._vfxLights.length, 1);
  assert.ok(Number.isFinite(st._vfxLights[0].ttl) && st._vfxLights[0].ttl > 0 && st._vfxLights[0].ttl <= 10.0);
  for (let i = 0; i < 10; i++) st.stepAirField(0.2);
  assert.equal(st._vfxLights.length, 0, "Finite light_pulse TTL must be reaped by stepAirField()");
  assert.equal(st.pointLights.length, 0);

  // melee_slash act_summary
  const slashRes = st.playVfxTree("melee_slash", [0, 0]);
  assert.equal(slashRes.ok, true);
  assert.equal(slashRes.act_summary.hit_count, 1);
  assert.equal(slashRes.act_summary.peak_kick_px, 3);
  assert.ok(slashRes.act_summary.duration_s > 0);
  assert.equal(st.getVramStats().totalBytes, 249418);
});
