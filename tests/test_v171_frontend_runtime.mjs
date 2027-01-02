/**
 * VoxelStack Studio v1.7.1 — Frontend Runtime Tests (node --test)
 * Covers:
 * 1. I18N.ar/en key parity, zero empty strings, zero missing keys across index.html & 3 tab modules.
 * 2. TrackBEditorState: VRAM totalBytes === 249418, searchlights (4 modes + step), VPL steps (0/4/8/16),
 *    sonic wave & laser beam, vst2d/1 export/import round-trip, shader uniform hygiene.
 * 3. tab_map_roster.js diffLockstepTraces(): identical, diverged unit field, diverged rng_state_u64 hex,
 *    i64 decimal string, no_overlapping_ticks, diverged_before_window.
 * 4. viewer3d_gl.js: strictly 2 top-level static ES imports (?v=286), setViewMode, setDepthBuckets,
 *    setPresenterMode, setDeformPreview, postMessage actions, 0 leaked listeners on setActive(false)/dispose().
 */

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

import { TrackBEditorState } from "../frontend/modules/track_b_editor_gl.js";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

function loadI18NObject() {
  const src = fs.readFileSync(path.join(REPO_ROOT, "frontend/i18n.js"), "utf8");
  const m = src.match(/export const I18N\s*=\s*(\{[\s\S]*?\n\});/);
  assert.ok(m, "Could not locate export const I18N in frontend/i18n.js");
  return new Function("return " + m[1])();
}

test("i18n: AR/EN parity, zero empty strings, zero missing keys across shell & tabs", () => {
  const I18N = loadI18NObject();
  const arKeys = new Set(Object.keys(I18N.ar));
  const enKeys = new Set(Object.keys(I18N.en));

  assert.deepEqual([...arKeys].filter((k) => !enKeys.has(k)), []);
  assert.deepEqual([...enKeys].filter((k) => !arKeys.has(k)), []);
  for (const k of arKeys) {
    assert.ok(String(I18N.ar[k] ?? "").trim().length > 0, `Empty I18N.ar[${k}]`);
    assert.ok(String(I18N.en[k] ?? "").trim().length > 0, `Empty I18N.en[${k}]`);
  }

  const targets = [
    "frontend/index.html",
    "frontend/modules/tab_csg_ref.js",
    "frontend/modules/tab_universal_export.js",
    "frontend/modules/tab_map_roster.js",
  ];
  for (const rel of targets) {
    const txt = fs.readFileSync(path.join(REPO_ROOT, rel), "utf8");
    const used = new Set();
    for (const re of [/data-i18n(?:-[a-z]+)?="([^"]+)"/g, /\btr\(\s*["']([a-zA-Z0-9_.-]+)["']/g]) {
      let mm;
      while ((mm = re.exec(txt)) !== null) used.add(mm[1]);
    }
    const missing = [...used].filter((k) => !enKeys.has(k)).sort();
    assert.deepEqual(missing, [], `Missing i18n keys in ${rel}: ${missing.join(", ")}`);
  }
});

test("track_b_editor_gl: VRAM 249418, searchlights 4 modes, VPL, waves, vst2d/1 round-trip & uniform hygiene", () => {
  const st = new TrackBEditorState();
  st.loadRaw({
    heights: new Float32Array(129 * 129),
    gw: 129,
    gd: 129,
    splatSize: 128,
    cellSize: 8.0,
    waterLevelZ: 0.0,
    biome: "temperate",
  });
  assert.equal(st.getVramStats().totalBytes, 249418);

  // All 4 searchlight modes (0=STATIC, 1=SWEEP, 2=CIRCLE, 3=FOLLOW)
  const modes = [0, 1, 2, 3];
  for (let i = 0; i < modes.length; i++) {
    const res = st.addSearchlight({
      behavior_mode: modes[i],
      origin_vox: [i * 10, 0, 18],
      target_xy: [i * 10 + 16, 20],
      cone_rad: 0.35,
      range_vox: 96,
      orbit_radius_vox: 24,
      sweep_amp_rad: 0.45,
      sweep_speed: 1.5,
    });
    assert.equal(res.ok, true, `addSearchlight(mode=${modes[i]}) failed: ${res.error}`);
  }
  assert.equal(st.searchlights.length, 4);
  const tBefore = st.getLiveSearchlightTarget(1).slice();
  const stepped = st.stepSearchlights(0.2);
  assert.equal(stepped, true);
  assert.notDeepEqual(st.getLiveSearchlightTarget(1), tBefore);

  // VPL light steps 0/4/8/16
  for (const steps of [0, 4, 8, 16]) {
    assert.equal(st.setVplLightSteps(steps), steps);
    assert.equal(st.vplLightSteps, steps);
  }

  // Sonic wave & laser beam
  const sonic = st.triggerSonicWave([0, 0], [1, 0], { speed_vox_s: 120, range_vox: 180 });
  assert.ok(sonic);
  const laser = st.triggerLaserBeam([0, 0], [64, 32], { duration_s: 0.6 });
  assert.ok(laser);
  assert.equal(st._tacticalWaves.length, 2);

  // vst2d/1 export/import round-trip
  const exported = st.exportVst2dState();
  assert.equal(exported.schema, "vst2d/1");
  assert.equal(exported.searchlights.length, 4);
  assert.equal(exported.lighting.vpl_light_steps, 16);

  const st2 = new TrackBEditorState();
  st2.loadRaw({ heights: new Float32Array(129 * 129), gw: 129, gd: 129, splatSize: 128 });
  const imp = st2.importVst2dState(exported);
  assert.equal(imp.ok, true, imp.error);
  assert.equal(st2.searchlights.length, 4);
  assert.deepEqual(st2.searchlights.map((s) => s.behavior_mode), modes);
  assert.equal(st2.vplLightSteps, 16);

  // Shader uniform hygiene
  const src = fs.readFileSync(path.join(REPO_ROOT, "frontend/modules/track_b_editor_gl.js"), "utf8");
  assert.equal(/u_flutter|u_brush_parting/.test(src), false, "Forbidden foliage uniform found");
  assert.equal(/u_vfx_|u_hit_flash/.test(src), false, "Forbidden VFX uniform found");
});

test("tab_map_roster: diffLockstepTraces handles all 6 forensics cases", async () => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "vs_v171_roster_"));
  try {
    const src = fs.readFileSync(path.join(REPO_ROOT, "frontend/modules/tab_map_roster.js"), "utf8");
    const rewritten = src
      .replace('"../i18n.js?v=286"', '"./i18n_stub.mjs"')
      .replace('"./api_client.js?v=286"', '"./api_stub.mjs"')
      .replace('"./track_b_editor_gl.js?v=286"', '"./tb_stub.mjs"');

    fs.writeFileSync(
      path.join(tmpDir, "i18n_stub.mjs"),
      "export const t = (k) => k; export const applyI18nToContainer = () => {};\n"
    );
    fs.writeFileSync(
      path.join(tmpDir, "api_stub.mjs"),
      [
        "export const mapsGenerate = async () => ({});",
        "export const mapsValidate = async () => ({});",
        "export const mapsExport2d = async () => ({});",
        "export const mapsExportCanvas2d = async () => ({});",
        "export const mapsLoad = async () => ({});",
        "export const mapsProps = async () => ({});",
        "export const rosterBuild = async () => ({});",
        "export const simProbe = async () => ({});",
        "export const toPngDataUrl = () => '';",
        "export const safeAssetUrl = (u) => u;",
      ].join("\n") + "\n"
    );
    fs.writeFileSync(
      path.join(tmpDir, "tb_stub.mjs"),
      [
        "export class TrackBEditorGL {}",
        "export const DEFAULT_WATER_STATE = {};",
        "export const DEFAULT_FOLIAGE_STATE = {};",
        "export const MAX_SEARCHLIGHTS = 4;",
        "export const SEARCHLIGHT_MODES = ['STATIC', 'SWEEP', 'CIRCLE', 'FOLLOW'];",
        "export const VPL_LIGHT_STEP_OPTIONS = [0, 4, 8, 16];",
        "export const normalizeTrackBBiome = (b) => b;",
        "export const validateCraterEntry = () => ({ ok: true });",
        "export const validatePointLights = () => ({ ok: true });",
        "export const validateSearchlights = () => ({ ok: true });",
        "export const validateTactical = () => ({ ok: true });",
        "export const validateUnitEntry = () => ({ ok: true });",
        "export const validateVplLightSteps = () => ({ ok: true });",
        "export const validateWaterState = () => ({ ok: true });",
        "export const validateFoliageState = () => ({ ok: true });",
      ].join("\n") + "\n"
    );
    const modPath = path.join(tmpDir, "tab_map_roster.mjs");
    fs.writeFileSync(modPath, rewritten);
    const { diffLockstepTraces } = await import(pathToFileURL(modPath).href);

    const baseParts = {
      units: "0000000000000001",
      projectiles: "0000000000000002",
      build_queues: "0000000000000003",
      resources: "0000000000000004",
      craters: "0000000000000005",
      flow_meta: "0000000000000006",
      rng: "0000000000000007",
    };

    // 1. identical
    const same = { entries: [{ tick: 10, total_hash: "abcd", parts: baseParts, details: {} }] };
    assert.equal(diffLockstepTraces(same, same).diverged, false);
    assert.equal(diffLockstepTraces(same, same).status, "identical");

    // 2. diverged unit field + i64 decimal string
    const uA = {
      entries: [{
        tick: 11,
        total_hash: "1111",
        parts: { ...baseParts, units: "aaaa" },
        details: {
          units: {
            "7": {
              hash: "aa07",
              fields: { uid: 7, x_q10: 1024, cargo_i64: "9007199254740993" },
            },
          },
        },
      }],
    };
    const uB = {
      entries: [{
        tick: 11,
        total_hash: "2222",
        parts: { ...baseParts, units: "bbbb" },
        details: {
          units: {
            "7": {
              hash: "bb07",
              fields: { uid: 7, x_q10: 2048, cargo_i64: "9007199254740994" },
            },
          },
        },
      }],
    };
    const uDiff = diffLockstepTraces(uA, uB);
    assert.equal(uDiff.diverged, true);
    assert.equal(uDiff.first_subsystem, "units");
    assert.equal(uDiff.entity_kind, "unit");
    assert.equal(uDiff.entity_id, "7");
    assert.deepEqual(uDiff.field_diffs.map((d) => d.field), ["x_q10", "cargo_i64"]);
    assert.equal(uDiff.field_diffs[1].value_a, "9007199254740993");
    assert.equal(uDiff.field_diffs[1].value_b, "9007199254740994");

    // 3. diverged rng_state_u64 hex
    const rA = {
      entries: [{
        tick: 12,
        total_hash: "3333",
        parts: { ...baseParts, rng: "aaaa" },
        details: { rng: { sim_tick: 12, rng_state_u64: "0xdeadbeef00000001" } },
      }],
    };
    const rB = {
      entries: [{
        tick: 12,
        total_hash: "4444",
        parts: { ...baseParts, rng: "bbbb" },
        details: { rng: { sim_tick: 12, rng_state_u64: "0xdeadbeef00000009" } },
      }],
    };
    const rDiff = diffLockstepTraces(rA, rB);
    assert.equal(rDiff.first_subsystem, "rng");
    assert.equal(rDiff.field_diffs[0].field, "rng_state_u64");

    // 4. no_overlapping_ticks
    const noOv = diffLockstepTraces(
      { entries: [{ tick: 1, total_hash: "1", parts: baseParts }] },
      { entries: [{ tick: 2, total_hash: "2", parts: baseParts }] }
    );
    assert.equal(noOv.diverged, true);
    assert.equal(noOv.status, "no_overlapping_ticks");

    // 5. diverged_before_window
    const winDiff = diffLockstepTraces(
      { dropped_ticks: 5, entries: [{ tick: 50, total_hash: "1", parts: baseParts }] },
      { dropped_ticks: 0, entries: [{ tick: 50, total_hash: "2", parts: baseParts }] }
    );
    assert.equal(winDiff.diverged, true);
    assert.equal(winDiff.status, "diverged_before_window");
    assert.equal(winDiff.truncated_before_divergence, true);
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});

test("viewer3d_gl: strictly 2 static ES imports (?v=286), view/deform/presenter API, postMessage & 0 leaked listeners", async () => {
  const src = fs.readFileSync(path.join(REPO_ROOT, "frontend/viewer3d_gl.js"), "utf8");
  const imports = [...src.matchAll(/^import\s+[\s\S]*?\s+from\s+"([^"]+)";/gm)].map((m) => m[1]);
  assert.deepEqual(imports, [
    "/runtime/vsvox_loader.js?v=286",
    "/runtime/voxel_gl_runtime.js?v=286",
  ]);

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "vs_v171_v3d_"));
  const origWindow = globalThis.window;
  const origDoc = globalThis.document;
  const origRaf = globalThis.requestAnimationFrame;
  const origCancelRaf = globalThis.cancelAnimationFrame;
  const origPerf = globalThis.performance;
  const origCustomEvent = globalThis.CustomEvent;

  try {
    const rewritten = src
      .replace('"/runtime/vsvox_loader.js?v=286"', '"./vsvox_stub.mjs"')
      .replace('"/runtime/voxel_gl_runtime.js?v=286"', '"./gl_stub.mjs"');
    fs.writeFileSync(
      path.join(tmpDir, "vsvox_stub.mjs"),
      "export const createProceduralVsvoxAsset = () => ({ id: 'demo', parts: [] }); export const loadVsvoxFromUrl = async () => ({ id: 'demo', parts: [] });\n"
    );
    fs.writeFileSync(
      path.join(tmpDir, "gl_stub.mjs"),
      [
        "export class VoxelGLRenderer {",
        "  constructor() {",
        "    this._uploadedAssets = new Map();",
        "    this.disposed = false;",
        "    this.ready = true;",
        "    this.telemetry = { shadowFormat: 'RG16F' };",
        "    this.atlasLRU = { getTelemetry: () => ({ hitRate: 1.0, pageSuperBlocks: [] }) };",
        "  }",
        "  async init() {}",
        "  registerAsset(id, asset) { this._uploadedAssets.set(id, { asset }); }",
        "  uploadVsvoxAsset() {}",
        "  renderFrame() {",
        "    return {",
        "      drawCallsTotal: 1, drawCallsImpostor: 0, drawCallsRayMarch: 1, drawCallsShadow: 0,",
        "      partsImpostor: 0, partsRayMarch: 1, partsHandbackSlew: 0, avgEase: 1, artRes: [64, 64]",
        "    };",
        "  }",
        "  render() {}",
        "  captureOfflineImpostorSnapshot() { return {}; }",
        "  dispose() { this.disposed = true; }",
        "}",
      ].join("\n") + "\n"
    );
    const modPath = path.join(tmpDir, "viewer3d_gl.mjs");
    fs.writeFileSync(modPath, rewritten);

    const listeners = new Map();
    const makeEl = (tag = "div") => {
      const elListeners = new Map();
      const children = new Map();
      return {
        tagName: tag.toUpperCase(),
        hidden: false,
        style: {},
        value: "",
        checked: false,
        textContent: "",
        width: 320,
        height: 240,
        clientWidth: 320,
        clientHeight: 240,
        classList: { add() {}, remove() {}, toggle() {}, contains: () => false },
        setAttribute() {},
        getAttribute() { return ""; },
        appendChild() {},
        remove() {},
        querySelector(sel) {
          if (!children.has(sel)) children.set(sel, makeEl("input"));
          return children.get(sel);
        },
        querySelectorAll() { return []; },
        getBoundingClientRect() { return { left: 0, top: 0, width: 320, height: 240 }; },
        addEventListener(type, fn) {
          if (!elListeners.has(type)) elListeners.set(type, new Set());
          elListeners.get(type).add(fn);
        },
        removeEventListener(type, fn) {
          elListeners.get(type)?.delete(fn);
        },
      };
    };

    globalThis.window = {
      addEventListener(type, fn) {
        if (!listeners.has(type)) listeners.set(type, new Set());
        listeners.get(type).add(fn);
      },
      removeEventListener(type, fn) {
        listeners.get(type)?.delete(fn);
      },
      dispatchEvent() {},
    };
    globalThis.document = {
      createElement: (t) => makeEl(t),
      querySelector: () => null,
      querySelectorAll: () => [],
    };
    globalThis.requestAnimationFrame = () => 1;
    globalThis.cancelAnimationFrame = () => {};
    globalThis.performance = { now: () => 0 };
    globalThis.CustomEvent = class { constructor(type, opts) { this.type = type; this.detail = opts?.detail; } };

    const { VoxelPathBStudioController } = await import(pathToFileURL(modPath).href);
    const rootEl = makeEl("div");
    const ctrl = new VoxelPathBStudioController(rootEl);

    await ctrl.setActive(true);
    assert.ok((listeners.get("message")?.size ?? 0) >= 1, "message listener should be bound when active");

    assert.equal(ctrl.setViewMode("normals"), "normals");
    assert.equal(ctrl.setDepthBuckets(true), true);
    assert.equal(ctrl.setPresenterMode("sharp_bilinear"), "sharp_bilinear");
    const deform = ctrl.setDeformPreview({ clipZOffset: 6, shearX: 2, shearY: -1, curvedSoftInk: true });
    assert.deepEqual(deform, { clipZOffset: 6, shearX: 2, shearY: -1, curvedSoftInk: true });

    // postMessage actions
    const msgHandler = [...listeners.get("message")][0];
    const replies = [];
    const fakeSource = { postMessage: (msg) => replies.push(msg) };
    msgHandler({ source: fakeSource, data: { type: "voxel-viewer:command", action: "setViewMode", value: "volume_ao", requestId: 1 } });
    msgHandler({ source: fakeSource, data: { type: "voxel-viewer:command", action: "setDepthBuckets", value: false, requestId: 2 } });
    msgHandler({ source: fakeSource, data: { type: "voxel-viewer:command", action: "setPresenterMode", value: "integer", requestId: 3 } });
    assert.equal(ctrl.state.viewMode, "volume_ao");
    assert.equal(ctrl.state.depthBuckets, false);
    assert.equal(ctrl.state.presenterMode, "integer");

    // setActive(false) + dispose() leave 0 leaked window listeners
    await ctrl.setActive(false);
    assert.equal(listeners.get("message")?.size ?? 0, 0, "message listener leaked after setActive(false)");
    assert.equal(globalThis.window.VoxelViewer, undefined);

    await ctrl.setActive(true);
    globalThis.window.VoxelViewer.dispose();
    assert.equal(listeners.get("message")?.size ?? 0, 0, "message listener leaked after dispose()");
  } finally {
    globalThis.window = origWindow;
    globalThis.document = origDoc;
    globalThis.requestAnimationFrame = origRaf;
    globalThis.cancelAnimationFrame = origCancelRaf;
    globalThis.performance = origPerf;
    globalThis.CustomEvent = origCustomEvent;
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
});
