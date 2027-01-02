import assert from "node:assert/strict";
import test from "node:test";
import {
  applyRegionRecolorPreview,
  clampRegionRect,
  createRegionPreviewState,
  stepRegionSelectionKey,
} from "../frontend/modules/tab_csg_ref.js";

test("RegionPreview state initializes inside bounds and clamps Shift+Arrow resize strictly (M12)", () => {
  let st = createRegionPreviewState(32, 24, 6);
  assert.equal(st.width, 32);
  assert.equal(st.height, 24);
  assert.equal(st.sliceCount, 6);
  assert.equal(st.sliceIndex, 0);

  // Move to right/bottom edge by nudging repeatedly -> never overflows
  for (let i = 0; i < 40; i++) {
    st = stepRegionSelectionKey(st, "ArrowRight", false);
    st = stepRegionSelectionKey(st, "ArrowDown", false);
  }
  assert.equal(st.rect.x + st.rect.w, 32);
  assert.equal(st.rect.y + st.rect.h, 24);

  // Shift+ArrowRight at right boundary must NOT overflow width
  const beforeW = st.rect.w;
  st = stepRegionSelectionKey(st, "ArrowRight", true);
  assert.equal(st.rect.w, beforeW);
  assert.equal(st.rect.x + st.rect.w, 32);

  // Shift+ArrowLeft shrinks down to minimum 1 px
  for (let i = 0; i < 40; i++) {
    st = stepRegionSelectionKey(st, "ArrowLeft", true);
  }
  assert.equal(st.rect.w, 1);

  // [ and ] step slices cyclically while preserving selected region rect
  const rectSnap = { ...st.rect };
  st = stepRegionSelectionKey(st, "]", false);
  assert.equal(st.sliceIndex, 1);
  assert.deepEqual(st.rect, rectSnap);
  st = stepRegionSelectionKey(st, "[", false);
  assert.equal(st.sliceIndex, 0);
  st = stepRegionSelectionKey(st, "[", false);
  assert.equal(st.sliceIndex, 5);
});

test("RegionPreview applyRegionRecolorPreview uses source-atop and never mutates source buffer (M12)", () => {
  const ops = [];
  const mockCtx = {
    globalCompositeOperation: "source-over",
    globalAlpha: 1,
    fillStyle: "",
    save() { ops.push("save"); },
    restore() { ops.push("restore"); },
    clearRect(...a) { ops.push(["clearRect", ...a]); },
    drawImage(...a) { ops.push(["drawImage", this.globalCompositeOperation, ...a]); },
    beginPath() { ops.push("beginPath"); },
    rect(...a) { ops.push(["rect", ...a]); },
    clip() { ops.push("clip"); },
    fillRect(...a) { ops.push(["fillRect", this.globalCompositeOperation, this.fillStyle, this.globalAlpha, ...a]); },
  };
  const sourceBuf = Object.freeze({ width: 32, height: 32, pixels: "IMMUTABLE_SOURCE_HASH" });
  const res = applyRegionRecolorPreview(mockCtx, sourceBuf, { x: 4, y: 6, w: 10, h: 8 }, "#ff5500", 0.6);

  assert.equal(res.ok, true);
  assert.equal(res.composite, "source-atop");
  assert.deepEqual(res.rect, { x: 4, y: 6, w: 10, h: 8 });
  const fillCall = ops.find((e) => Array.isArray(e) && e[0] === "fillRect");
  assert.ok(fillCall, "Expected fillRect call");
  assert.equal(fillCall[1], "source-atop");
  assert.equal(fillCall[2], "#ff5500");
  assert.equal(sourceBuf.pixels, "IMMUTABLE_SOURCE_HASH");

  // Clamping oversized rect
  assert.deepEqual(clampRegionRect({ x: -5, y: 99, w: 200, h: 10 }, 32, 24), { x: 0, y: 14, w: 32, h: 10 });
});
