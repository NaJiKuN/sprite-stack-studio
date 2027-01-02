/**
 * Automated Node.js Verification Suite for v1.7.0 PixelPresenter2D Runtime,
 * Present Rect / Mouse Unprojection Inverse Parity, `voxel_post.glsl` Composite Contract,
 * and `VoxelGLRenderer` Integer Art Sizing.
 *
 * Run:
 *   node --check tests/test_v170_presenter_runtime.mjs && node --test tests/test_v170_presenter_runtime.mjs
 */

import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  VoxelGLRenderer,
  computePresentRect,
  screenToGamePx,
} from "../runtime/voxel_gl_runtime.js";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, "..");

const CONFORMANCE_PATH = path.join(
  REPO_ROOT,
  "adapters",
  "godot",
  "vertical_slice",
  "conformance_v170.json",
);
const VOXEL_POST_PATH = path.join(REPO_ROOT, "runtime", "shaders", "voxel_post.glsl");
const VOXEL_GL_RUNTIME_PATH = path.join(REPO_ROOT, "runtime", "voxel_gl_runtime.js");

const conformance = JSON.parse(fs.readFileSync(CONFORMANCE_PATH, "utf8"));
const VIEWPORTS = conformance.presenter.viewports;
const MAX_ERR_PX = conformance.presenter.max_coord_inverse_err_px;

test("conformance_v170.json presenter viewports match expected contract", () => {
  assert.equal(conformance.schema, "vsconformance/1");
  assert.equal(conformance.license, "MIT");
  assert.ok(MAX_ERR_PX <= 1e-4, `Expected max_coord_inverse_err_px <= 1e-4, got ${MAX_ERR_PX}`);
  assert.deepEqual(VIEWPORTS, [
    [1920, 1080],
    [2560, 1440],
    [3840, 2160],
    [3440, 1440],
    [1000, 700],
  ]);
});

test("computePresentRect and screenToGamePx exact < 1e-4 px round-trip across all viewports and modes", () => {
  const srcW = 640;
  const srcH = 360;
  const testViewports = [...VIEWPORTS, [320, 180]];
  const sampleFracs = [
    [0.0, 0.0],
    [0.125, 0.25],
    [0.5, 0.5],
    [0.75, 0.625],
    [1.0, 1.0],
    [0.3125, 0.875],
  ];

  for (const [dispW, dispH] of testViewports) {
    for (const mode of [0, 1, 2, 3]) {
      const rect = computePresentRect(srcW, srcH, dispW, dispH, mode);
      assert.ok(rect.w > 0 && rect.h > 0, `rect must be positive for ${dispW}x${dispH} mode ${mode}`);
      assert.ok(
        rect.w <= dispW && rect.h <= dispH,
        `rect (${rect.w}x${rect.h}) exceeds display (${dispW}x${dispH}) in mode ${mode}`,
      );
      if (mode === 0) {
        assert.deepEqual(rect, { x: 0, y: 0, w: dispW, h: dispH });
      }
      if (mode === 2 && dispW < srcW) {
        // Integer downscale aspect-fit fallback must stay positive and fit display bounds
        assert.equal(rect.w, dispW);
        assert.equal(rect.h, dispH);
      }

      for (const [fx, fy] of sampleFracs) {
        const gameX = fx * srcW;
        const gameY = fy * srcH;
        const sx = rect.x + (gameX / srcW) * rect.w;
        const sy = rect.y + (gameY / srcH) * rect.h;
        const inv = screenToGamePx(sx, sy, srcW, srcH, dispW, dispH, mode);
        assert.equal(inv.inBounds, true, `Expected inBounds at (${sx},${sy}) for ${dispW}x${dispH} mode ${mode}`);
        assert.ok(
          Math.abs(inv.gameX - gameX) < MAX_ERR_PX,
          `X round-trip drift ${Math.abs(inv.gameX - gameX)} >= ${MAX_ERR_PX} at ${dispW}x${dispH} mode ${mode}`,
        );
        assert.ok(
          Math.abs(inv.gameY - gameY) < MAX_ERR_PX,
          `Y round-trip drift ${Math.abs(inv.gameY - gameY)} >= ${MAX_ERR_PX} at ${dispW}x${dispH} mode ${mode}`,
        );
      }

      // Letterbox / pillarbox margin rejection for non-stretch modes
      if (mode !== 0) {
        if (rect.x >= 2) {
          assert.equal(
            screenToGamePx(rect.x - 1, rect.y + rect.h * 0.5, srcW, srcH, dispW, dispH, mode).inBounds,
            false,
            `Left pillarbox margin should be rejected at ${dispW}x${dispH} mode ${mode}`,
          );
          assert.equal(
            screenToGamePx(rect.x + rect.w + 1, rect.y + rect.h * 0.5, srcW, srcH, dispW, dispH, mode).inBounds,
            false,
            `Right pillarbox margin should be rejected at ${dispW}x${dispH} mode ${mode}`,
          );
        }
        if (rect.y >= 2) {
          assert.equal(
            screenToGamePx(rect.x + rect.w * 0.5, rect.y - 1, srcW, srcH, dispW, dispH, mode).inBounds,
            false,
            `Top letterbox margin should be rejected at ${dispW}x${dispH} mode ${mode}`,
          );
          assert.equal(
            screenToGamePx(rect.x + rect.w * 0.5, rect.y + rect.h + 1, srcW, srcH, dispW, dispH, mode).inBounds,
            false,
            `Bottom letterbox margin should be rejected at ${dispW}x${dispH} mode ${mode}`,
          );
        }
      }
    }
  }
});

test("integer downscale aspect-fit fallback handles non-matching aspect ratio", () => {
  const rect = computePresentRect(640, 360, 320, 240, 2);
  assert.ok(rect.w > 0 && rect.h > 0);
  assert.ok(rect.w <= 320 && rect.h <= 240);
  assert.equal(rect.w, 320);
  assert.equal(rect.h, 180);
  assert.equal(rect.y, 30);
  assert.equal(screenToGamePx(160, 10, 640, 360, 320, 240, 2).inBounds, false);
  assert.equal(screenToGamePx(160, 120, 640, 360, 320, 240, 2).inBounds, true);
});

test("voxel_post.glsl presenter uniforms, mode-0 parity, zero UB ops, Y-flip & Clean-Room MIT", () => {
  const src = fs.readFileSync(VOXEL_POST_PATH, "utf8");
  assert.match(src, /uniform\s+int\s+uPresenterMode\s*;/);
  assert.match(src, /uniform\s+vec2\s+uDisplaySize\s*;/);
  assert.match(src, /uniform\s+float\s+uCrtStrength\s*;/);
  assert.match(src, /if\s*\(\s*uPresenterMode\s*==\s*0\s*\)/);
  assert.match(src, /floor\s*\(\s*vUv\s*\*\s*safeArt\s*\)/);
  assert.match(src, /dispTop\s*=\s*vec2\s*\(\s*gl_FragCoord\.x\s*,\s*safeDisp\.y\s*-\s*gl_FragCoord\.y\s*\)/);
  assert.equal(
    /\b(?:fwidth|dFdx|dFdy)\b|\bround\s*\(/.test(src),
    false,
    "voxel_post.glsl must not use fwidth/dFdx/dFdy/round()",
  );
  assert.ok(src.includes("sp00nznet/tiberiansun-recomp"), "Missing sp00nznet/tiberiansun-recomp attribution");
  assert.ok(src.includes("MIT"), "Missing MIT license marker");
});

test("voxel_gl_runtime.js uses inline exports, opts.artSize, Math.floor integer sizing & Clean-Room MIT", () => {
  assert.equal(typeof VoxelGLRenderer, "function");
  const src = fs.readFileSync(VOXEL_GL_RUNTIME_PATH, "utf8");
  assert.equal(/\bexport\s*\{/.test(src), false, "voxel_gl_runtime.js must use inline export declarations, not export { ... }");
  assert.ok(src.includes("export function computePresentRect("));
  assert.ok(src.includes("export function screenToGamePx("));
  assert.ok(src.includes("opts.artSize"), "VoxelGLRenderer must support opts.artSize");
  assert.match(
    src,
    /presenterMode\s*===\s*2[\s\S]{0,180}Math\.floor\(dispW\s*\/\s*pixelScale\)/,
    "integer presenter mode must compute artW via Math.floor(dispW / pixelScale)",
  );
  assert.ok(src.includes("sp00nznet/tiberiansun-recomp"), "Missing sp00nznet/tiberiansun-recomp attribution");
  assert.ok(src.includes("MIT"), "Missing MIT license marker");
});
