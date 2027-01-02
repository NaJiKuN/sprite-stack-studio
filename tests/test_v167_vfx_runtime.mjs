/**
 * Automated Node.js Verification Suite for v1.6.7 Declarative Pixel VFX (`vsvfx/1`),
 * Bit-Exact `mulberry32Step`, Oklab Ramp Lock, Canvas2D Renderer & WebGL2 `playVfxTree`.
 *
 * Run:
 *   node --check tests/test_v167_vfx_runtime.mjs && node --test tests/test_v167_vfx_runtime.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  BUILTIN_PALETTES,
  BUILTIN_VFX_PRESETS,
  VfxTreePlayer2D,
  compileVfxTree,
  drawVfxTree2D,
  evalVfxEnvelope,
  getVfxPreset,
  mulberry32Step,
  validateVfxTree,
} from "../runtime/sprite_stack_runtime.js";

import {
  MAX_POINT_LIGHTS,
  TrackBEditorState,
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

test("mulberry32Step: exact 14/14 golden uint32 hex vectors and -1 == 0xFFFFFFFF", () => {
  const goldens = [
    [0, [0x4434B462, 0x00159C37, 0x39285B08]],
    [42, [0x99E1EF7C, 0x72C32B8A, 0xDA3B32C0, 0xAB73B0AD]],
    [0x1337BEEF, [0x469D145E, 0xDD56A8C5, 0x117735C1, 0x36365668]],
    [0xFFFFFFFF, [0xE57BF3D3, 0x3081A5A4, 0xB7350390]],
    [-1, [0xE57BF3D3, 0x3081A5A4, 0xB7350390]],
  ];

  let checked = 0;
  for (const [seed, expected] of goldens) {
    let st = seed;
    for (const expU of expected) {
      const step = mulberry32Step(st);
      st = step.state;
      assert.equal(step.u32, expU, `Mismatch for seed=${seed}: got 0x${step.u32.toString(16)}`);
      assert.ok(Math.abs(step.unit - expU / 4294967296) < 1e-15);
      if (seed !== -1) checked += 1;
    }
  }
  assert.equal(checked, 14);
});

test("BUILTIN_PALETTES (144 stops) & all 6 BUILTIN_VFX_PRESETS compile cleanly", () => {
  const palKeys = Object.keys(BUILTIN_PALETTES);
  assert.equal(palKeys.length, 6);
  const totalStops = palKeys.reduce((acc, k) => acc + BUILTIN_PALETTES[k].length, 0);
  assert.equal(totalStops, 144);

  const expectedPresets = [
    "cannon_muzzle",
    "artillery_explosion",
    "armor_hit_spark",
    "emp_pulse",
    "water_impact",
    "building_collapse_dust",
  ];
  assert.deepEqual(Object.keys(BUILTIN_VFX_PRESETS).sort(), expectedPresets.slice().sort());

  for (const name of expectedPresets) {
    const spec = getVfxPreset(name);
    const res = compileVfxTree(spec);
    assert.equal(res.ok, true, `${name} failed: ${res.report.errors.join("; ")}`);
    assert.ok(res.compiled);
    assert.equal(res.report.degraded, false);
    assert.equal(res.report.palette_locked, true);
    assert.equal(res.report.budget.vram_bytes, 0);
    assert.equal(res.report.budget.extra_dc, 0);
    assert.ok(res.report.budget.total_peak_specks <= 192);
    assert.ok(res.report.budget.duration_s <= 10.0);

    const palSet = new Set(res.report.resolved_palette_colors.map((c) => c.toLowerCase()));
    for (const node of res.compiled.nodes) {
      for (const hex of node.ramp) {
        assert.ok(palSet.has(hex.toLowerCase()), `${name}.${node.id} unlocked stop ${hex}`);
      }
    }
  }

  assert.equal(
    BUILTIN_VFX_PRESETS.water_impact.nodes.some((n) => n.kind === "decal_scorch"),
    false
  );
  assert.equal(BUILTIN_VFX_PRESETS.cannon_muzzle.game_feel.hit_flash_s, 0);
  assert.equal(BUILTIN_VFX_PRESETS.cannon_muzzle.game_feel.hitstop_s, 0);
  assert.equal(BUILTIN_VFX_PRESETS.artillery_explosion.game_feel.hit_flash_s, 0);
  assert.equal(BUILTIN_VFX_PRESETS.artillery_explosion.game_feel.hitstop_s, 0);
  assert.ok(BUILTIN_VFX_PRESETS.armor_hit_spark.game_feel.hit_flash_s > 0);
  assert.ok(BUILTIN_VFX_PRESETS.armor_hit_spark.game_feel.hitstop_s > 0);
});

test("evalVfxEnvelope covers all 5 stages synchronously and handles bad input", () => {
  const env = {
    start_s: 0.1,
    appear_s: 0.2,
    climax_s: 0.4,
    sustain_s: 0.7,
    dissipate_s: 1.0,
  };
  assert.equal(evalVfxEnvelope(env, 0.05).stage, "idle");
  assert.equal(evalVfxEnvelope(env, 0.05).active, false);

  const app = evalVfxEnvelope(env, 0.15);
  assert.equal(app.stage, "appearance");
  assert.equal(app.active, true);
  assert.ok(app.alpha > 0 && app.alpha < 1);

  const clx = evalVfxEnvelope(env, 0.30);
  assert.equal(clx.stage, "climax");
  assert.equal(clx.alpha, 1.0);

  const sus = evalVfxEnvelope(env, 0.55);
  assert.equal(sus.stage, "sustain");
  assert.ok(sus.alpha > 0.8 && sus.alpha <= 1.0);

  const dis = evalVfxEnvelope(env, 0.85);
  assert.equal(dis.stage, "dissipation");
  assert.ok(dis.alpha > 0 && dis.alpha < 0.85);

  const done = evalVfxEnvelope(env, 1.2);
  assert.equal(done.stage, "done");
  assert.equal(done.active, false);

  // Synchronous start_s === 0 trigger
  const syncEnv = { start_s: 0.0, appear_s: 0.0, climax_s: 0.05, sustain_s: 0.1, dissipate_s: 0.2 };
  const t0 = evalVfxEnvelope(syncEnv, 0.0);
  assert.equal(t0.active, true);
  assert.ok(t0.alpha > 0);

  assert.equal(evalVfxEnvelope(env, NaN).active, false);
  assert.equal(evalVfxEnvelope(null, 0.2).active, false);
});

test("validateVfxTree / compileVfxTree: Oklab snap, extends, degraded, soft clamp & rejection", () => {
  // extends + palette_colors > palette_id override
  const overridePal = ["#101820", "#f0b429", "#e03131"];
  const ovr = compileVfxTree({
    extends: "armor_hit_spark",
    id: "custom_spark",
    palette_id: "unknown_pal_ignored",
    palette_colors: overridePal,
    game_feel: { camera_kick_px: 4.0 },
  });
  assert.equal(ovr.ok, true);
  assert.equal(ovr.compiled.id, "custom_spark");
  assert.equal(ovr.report.palette_locked, true);
  assert.equal(ovr.report.degraded, false);
  assert.equal(ovr.compiled.game_feel.camera_kick_px, 4.0);
  assert.ok(ovr.compiled.game_feel.hitstop_s > 0);
  for (const node of ovr.compiled.nodes) {
    for (const hex of node.ramp) {
      assert.ok(overridePal.includes(hex.toLowerCase()), `Unlocked stop ${hex}`);
    }
  }

  // Unknown palette_id degrades cleanly
  const deg = compileVfxTree({
    extends: "cannon_muzzle",
    palette_id: "nonexistent_palette_v167",
  });
  assert.equal(deg.ok, true);
  assert.equal(deg.report.degraded, true);
  assert.equal(deg.report.palette_locked, false);
  assert.ok(deg.report.schema_notes.length >= 1);

  // Soft clamps
  const heavyNodes = Array.from({ length: 6 }, (_, i) => ({
    id: `b${i}`,
    kind: "burst",
    count: 90,
    radius_px: 250,
    pixel_size: 16,
    outline_px: 4,
    ramp: ["#ffffff", "#fee761", "#f77622"],
    envelope: { start_s: 0.0, appear_s: 1.0, climax_s: 5.0, sustain_s: 10.0, dissipate_s: 20.0 },
  }));
  const clamped = compileVfxTree({
    schema: "vsvfx/1",
    role: "explosion",
    palette_id: "endesga32",
    seed: 9,
    game_feel: { hit_flash_s: 3.0, hitstop_s: 1.0, camera_kick_px: 50.0, camera_kick_s: 4.0 },
    nodes: heavyNodes,
  });
  assert.equal(clamped.ok, true);
  assert.equal(clamped.report.degraded, true);
  assert.ok(clamped.report.budget.total_peak_specks <= 192);
  assert.ok(clamped.report.budget.duration_s <= 10.0);
  for (const n of clamped.compiled.nodes) {
    assert.ok(n.count <= 48);
    assert.ok(n.radius_px <= 128);
    assert.ok(n.pixel_size <= 8);
    assert.ok(n.outline_px <= 2);
  }
  assert.ok(clamped.compiled.game_feel.hit_flash_s <= 0.4);
  assert.ok(clamped.compiled.game_feel.hitstop_s <= 0.15);
  assert.ok(clamped.compiled.game_feel.camera_kick_px <= 12.0);
  assert.ok(clamped.compiled.game_feel.camera_kick_s <= 0.5);

  // Structural / NaN / Inf / bool rejections
  const base = getVfxPreset("armor_hit_spark");
  const badCases = [
    null,
    123,
    { ...base, schema: "vsvfx/9" },
    { ...base, role: "invalid_role" },
    { ...base, extends: "no_such_preset" },
    { ...base, seed: true },
    { ...base, seed: 1.25 },
    { ...base, nodes: [] },
    { ...base, nodes: [{ ...base.nodes[0], kind: "bad_kind" }] },
    { ...base, nodes: [{ ...base.nodes[0], z_layer: "orbit" }] },
    { ...base, nodes: [{ ...base.nodes[0], count: true }] },
    { ...base, nodes: [{ ...base.nodes[0], radius_px: Infinity }] },
    { ...base, nodes: [{ ...base.nodes[0], ramp: ["nope"] }] },
    {
      ...base,
      nodes: [
        {
          ...base.nodes[0],
          envelope: { start_s: 0.2, appear_s: 0.1, climax_s: 0.3, sustain_s: 0.4, dissipate_s: 0.5 },
        },
      ],
    },
    {
      ...base,
      nodes: [
        {
          ...base.nodes[0],
          envelope: { start_s: 0.0, appear_s: NaN, climax_s: 0.1, sustain_s: 0.2, dissipate_s: 0.3 },
        },
      ],
    },
    { ...base, game_feel: { hit_flash_s: NaN } },
    { ...base, game_feel: { hitstop_s: true } },
  ];
  for (const bad of badCases) {
    const v = validateVfxTree(bad);
    assert.equal(v.ok, false);
    assert.ok(v.errors.length >= 1);
  }
});

test("VfxTreePlayer2D: sync t==0 events, delayed start_s>0, NaN/Inf/dt=0/dt=100 resilience", () => {
  const art = compileVfxTree("artillery_explosion");
  assert.equal(art.ok, true);
  const player = new VfxTreePlayer2D(art.compiled);

  // Sync t==0 events fire immediately
  const ev0 = player.popDueEvents(0.0);
  const kinds0 = new Set(ev0.map((e) => e.kind));
  assert.ok(kinds0.has("shockwave"));
  assert.ok(kinds0.has("decal_scorch"));
  assert.ok(kinds0.has("light_pulse"));
  // Draining again at t=0 yields nothing
  assert.equal(player.popDueEvents(0.0).length, 0);

  // Delayed start_s > 0 event
  const delayed = compileVfxTree({
    schema: "vsvfx/1",
    role: "explosion",
    palette_id: "endesga32",
    seed: 11,
    nodes: [
      {
        id: "late_sw",
        kind: "shockwave",
        z_layer: "ground",
        count: 1,
        radius_px: 18,
        pixel_size: 1,
        outline_px: 1,
        ramp: ["#fee761", "#f77622"],
        envelope: { start_s: 0.2, appear_s: 0.25, climax_s: 0.35, sustain_s: 0.5, dissipate_s: 0.7 },
      },
    ],
  });
  const dp = new VfxTreePlayer2D(delayed.compiled);
  assert.equal(dp.popDueEvents(0.0).filter((e) => e.kind === "shockwave").length, 0);
  dp.step(0.1);
  assert.equal(dp.popDueEvents().filter((e) => e.kind === "shockwave").length, 0);
  dp.step(0.15);
  assert.equal(dp.popDueEvents().filter((e) => e.kind === "shockwave").length, 1);

  // NaN / Inf / dt=0 / negative dt do not corrupt state
  const countBefore = dp.getActiveCount();
  dp.step(0.0);
  dp.step(-1.0);
  dp.step(NaN);
  dp.step(Infinity);
  assert.equal(dp.getActiveCount(), countBefore);
  assert.equal(dp.isFinished(), false);

  // dt=100 finishes cleanly
  dp.step(100.0);
  assert.equal(dp.isFinished(), true);
  assert.equal(dp.getActiveCount(), 0);
});

test("drawVfxTree2D: ground/over/all integer art-pixel snapping and #0b0f14 outline", () => {
  const art = compileVfxTree("artillery_explosion");
  const player = new VfxTreePlayer2D(art.compiled);
  player.step(0.05);

  const ctxGround = makeCanvasMockCtx();
  const nGround = drawVfxTree2D(ctxGround, player, 64.4, 32.7, 2, "ground");
  assert.ok(nGround > 0);
  assert.deepEqual(ctxGround.getBalance(), { saved: 1, restored: 1 });
  for (const r of ctxGround.rects) {
    assert.ok(Number.isInteger(r.x) && Number.isInteger(r.y) && Number.isInteger(r.w) && Number.isInteger(r.h));
    assert.equal(Math.abs((r.x - Math.round(64.4)) % 2), 0);
    assert.equal(Math.abs((r.y - Math.round(32.7)) % 2), 0);
  }
  assert.ok(ctxGround.rects.some((r) => r.fillStyle.toLowerCase() === "#0b0f14"));

  const ctxOver = makeCanvasMockCtx();
  const nOver = drawVfxTree2D(ctxOver, player, 64, 32, 2, "over");
  assert.ok(nOver > 0);
  assert.deepEqual(ctxOver.getBalance(), { saved: 1, restored: 1 });
  assert.ok(ctxOver.rects.some((r) => r.fillStyle.toLowerCase() === "#0b0f14"));

  const ctxAll = makeCanvasMockCtx();
  const nAll = drawVfxTree2D(ctxAll, player, 64, 32, 2, "all");
  assert.equal(nAll, nGround + nOver);
  assert.deepEqual(ctxAll.getBalance(), { saved: 1, restored: 1 });
});

test("track_b_editor_gl.js: playVfxTree keeps 249418 B VRAM, +0 uniforms, <=16 light cap & preserves static lights", () => {
  const st = makeTerrainState();
  assert.equal(MAX_POINT_LIGHTS, 16);
  assert.equal(st.getVramStats().totalBytes, 249418);

  const staticLight = { pos_vs: [10, 10, 12], radius_vox: 24, color: [1, 1, 1], intensity: 1.0 };
  st.pointLights.push(staticLight);

  const res = st.playVfxTree("artillery_explosion", [0, 0]);
  assert.equal(res.ok, true);
  assert.equal(res.triggered_shockwaves, 1);
  assert.equal(res.triggered_lights, 1);
  assert.equal(st.getVramStats().totalBytes, 249418);
  assert.equal(st.pointLights.length, 2);

  // Advance past expiry -> transient VFX light removed, static light preserved
  for (let i = 0; i < 6; i++) st.stepAirField(0.2);
  assert.equal(st.pointLights.length, 1);
  assert.equal(st.pointLights[0], staticLight);

  // Flood with >16 VFX lights -> capped strictly at MAX_POINT_LIGHTS (16)
  for (let i = 0; i < 20; i++) {
    st.playVfxTree("artillery_explosion", [i * 2, 0]);
  }
  assert.equal(st.pointLights.length, MAX_POINT_LIGHTS);
  assert.equal(st.getVramStats().totalBytes, 249418);

  // Confirm invalid worldXY or spec fails cleanly
  assert.equal(st.playVfxTree("artillery_explosion", [NaN, 0]).ok, false);
  assert.equal(st.playVfxTree("no_such_preset", [0, 0]).ok, false);

  // Confirm +0 new VFX uniforms & relative ?v=285 import
  const glSrc = fs.readFileSync(
    path.join(REPO_ROOT, "frontend", "modules", "track_b_editor_gl.js"),
    "utf8"
  );
  assert.match(glSrc, /from "\.\.\/\.\.\/runtime\/sprite_stack_runtime\.js\?v=285"/);
  assert.equal(/u_vfx_|u_hit_flash/.test(glSrc), false, "No new VFX uniforms allowed in track_b_editor_gl.js");
});
