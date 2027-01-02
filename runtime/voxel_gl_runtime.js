/**
 * VoxelStack Studio v1.0 — WebGL2 Reference Engine (Path B: Hybrid Impostor + 6-DOF 3D SDF Ray-March)
 *
 * Zero-dependency ES6 module implementing the complete frozen contract (v1.0-rc2):
 * - Pure 6-DOF Quaternion hierarchy + corrected Gate 4.1 recoil transform:
 *     T_world^(c) = T_world^(p) + R(q_world^(p)) * attach^(c) + R(q_world^(c)) * recoil^(c)
 * - Handback State Machine (IMPOSTOR <-> RAY_MARCH <-> HANDBACK_SLEW) with:
 *     0.35°/0.15° + 2°/s (80 ms) Hysteresis, 0.15 s Yaw-Slew -> Hard Swap, Pure-Yaw Exemption
 * - Gate 3.3 3D Shadow Projection (+Z_w * k_throw), Asymmetric FBO Overscan (+Z_w * cos E, Z_struct_max),
 *   Separate Sunward Frustum Culling Expansion, Fixed Z_shadow_max (256), and RG8 WebGL2 Core default
 *   with strict dual-extension guard (EXT_color_buffer_float && EXT_float_blend) for optional RG16F.
 * - Gate 3.4 Low-Res 1:1 Art-Pixel FBO (Color + Emissive + EntityID R8UI + Depth24), 1-DC EntityID+Depth
 *   Outline, NEAREST Display Upscale, Dual-Kawase Emissive Bloom, and Instanced OBB Ray-Marching by Part Type.
 * - Offline Snapshot Exporter (`captureOfflineImpostorSnapshot`) using the exact GPU MRT baker shader.
 *
 * Pure math & state-machine exports run in Node.js without DOM for automated Gates V3/V4/V6/V7 tests.
 * Clean-Room MIT presenter viewport & mouse inverse pattern inspired by sp00nznet/tiberiansun-recomp (MIT).
 */

import {
  ATLAS_PAGE_SIZE,
  BucketedAtlasLRU,
  cullPartTwoStage,
  quantizeFacingRad,
  resolveFacingCount,
} from "./voxel_atlas_lru.js";
import { resolveClipFrame, uploadVsvoxToWebGL2 } from "./vsvox_loader.js";
import { buildOklabPaletteLut32, computeShadowThrowVector, evaluateRecoilCurve } from "./sprite_stack_runtime.js";

export const HEIGHT_QUANT_STEP = 0.125;
export const DEFAULT_Z_SHADOW_MAX = 256.0;
export const MAX_SHADOW_OVERSCAN_PX = 128;
const D24_MAX = 16777215.0;

function _fnv1a32(str) {
  let h = 0x811c9dc5;
  for (let i = 0; i < str.length; i++) {
    h ^= str.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h >>> 0;
}

/**
 * Deterministic order-independent D24 depth-bucket slot in `[0, totalSlots - 1]`.
 */
export function computeStableDepthSlot(entityKey, partKey, totalSlots = 64) {
  const slots = Math.max(1, Math.min(256, Math.round(Number(totalSlots) || 1)));
  if (slots <= 1) return 0;
  return _fnv1a32(`${String(entityKey ?? "")}|${String(partKey ?? "")}`) % slots;
}

/**
 * Deterministic order-independent entityId in `[1, 254]` (255 reserved for selected).
 */
export function computeStableEntityId(entityKey) {
  return (_fnv1a32(String(entityKey ?? "")) % 254) + 1;
}

/**
 * Exact JS parity helper matching GLSL `applyDepthBucket(rawDepth, slot, totalSlots)`.
 */
export function computeD24BucketDepth(rawDepth, slot, totalSlots = 64) {
  const d = Math.max(0, Math.min(1, Number(rawDepth) || 0));
  const slots = Math.max(1, Math.min(256, Math.round(Number(totalSlots) || 1)));
  if (slots <= 1) return d;
  const k = Math.max(0, Math.min(slots - 1, Math.round(Number(slot) || 0)));
  const bucketCount = Math.max(1, Math.floor(D24_MAX / slots));
  const b = Math.floor(d * (bucketCount - 1) + 0.5);
  return Math.max(0, Math.min(1, (b * slots + k) / D24_MAX));
}

/**
 * Resolve view mode string or integer to shader uniform int `0..4`.
 * `0=final, 1=sprite_stack, 2=normals, 3=volume_ao, 4=wipe`
 */
export function resolveViewModeInt(mode) {
  if (typeof mode === "number" && Number.isFinite(mode)) {
    const n = Math.round(mode);
    return n >= 0 && n <= 4 ? n : 0;
  }
  const s = String(mode ?? "final").trim().toLowerCase().replace(/-/g, "_");
  if (s === "sprite_stack" || s === "stack") return 1;
  if (s === "normals" || s === "normal") return 2;
  if (s === "volume_ao" || s === "ao") return 3;
  if (s === "wipe" || s === "diagonal_wipe") return 4;
  return 0;
}

/**
 * Resolve presenter mode string or integer to shader uniform int `0..3`.
 * `0=nearest, 1=sharp_bilinear, 2=integer, 3=crt_subtle`
 */
export function resolvePresenterModeInt(mode) {
  if (typeof mode === "number" && Number.isFinite(mode)) {
    const n = Math.floor(mode + 0.5);
    return n >= 0 && n <= 3 ? n : 0;
  }
  const s = String(mode ?? "nearest").trim().toLowerCase().replace(/-/g, "_");
  if (s === "sharp_bilinear") return 1;
  if (s === "integer") return 2;
  if (s === "crt_subtle") return 3;
  return 0;
}

/**
 * Compute exact presentation rectangle using floor(x + 0.5) (matches GLSL/GDScript/Python).
 */
export function computePresentRect(srcW, srcH, dispW, dispH, mode = 0) {
  const dw = Math.max(1, Number(dispW) || 1);
  const dh = Math.max(1, Number(dispH) || 1);
  const sw = Math.max(1, Number(srcW) || 1);
  const sh = Math.max(1, Number(srcH) || 1);
  const m = resolvePresenterModeInt(mode);
  if (m === 0 || Number(srcW) <= 0 || Number(srcH) <= 0 || Number(dispW) <= 0 || Number(dispH) <= 0) {
    return { x: 0, y: 0, w: dw, h: dh };
  }
  const fitS = Math.min(dw / sw, dh / sh);
  let s = fitS;
  if (m === 2) {
    const sInt = Math.floor(fitS);
    s = sInt >= 1 ? sInt : fitS;
  }
  const rectW = Math.max(1, Math.floor(sw * s + 0.5));
  const rectH = Math.max(1, Math.floor(sh * s + 0.5));
  const rectX = Math.floor((dw - rectW) * 0.5);
  const rectY = Math.floor((dh - rectH) * 0.5);
  return { x: rectX, y: rectY, w: rectW, h: rectH };
}

/**
 * Exact linear inverse of computePresentRect.
 * Returns `{ gameX, gameY, inBounds, rect }`.
 */
export function screenToGamePx(sx, sy, srcW, srcH, dispW, dispH, mode = 0) {
  const dw = Math.max(1, Number(dispW) || 1);
  const dh = Math.max(1, Number(dispH) || 1);
  const sw = Math.max(1, Number(srcW) || 1);
  const sh = Math.max(1, Number(srcH) || 1);
  const m = resolvePresenterModeInt(mode);
  const rect = computePresentRect(sw, sh, dw, dh, m);
  if (m === 0) {
    const inBounds = sx >= 0 && sx <= dw && sy >= 0 && sy <= dh;
    return { gameX: sx * (sw / dw), gameY: sy * (sh / dh), inBounds, rect };
  }
  const ux = (sx - rect.x) / Math.max(1, rect.w);
  const uy = (sy - rect.y) / Math.max(1, rect.h);
  const inBounds = ux >= 0 && ux <= 1 && uy >= 0 && uy <= 1;
  return { gameX: ux * sw, gameY: uy * sh, inBounds, rect };
}

// ---------------------------------------------------------------------------
// 1. Pure 6-DOF Quaternion & Hierarchy Math (Gate 4.1 — Node-testable)
// ---------------------------------------------------------------------------

/**
 * Intrinsic Z(yaw) -> Y(pitch) -> X(roll) unit quaternion `[x, y, z, w]`.
 */
export function quatFromEulerZYX(yawRad = 0, pitchRad = 0, rollRad = 0) {
  const cz = Math.cos(yawRad * 0.5), sz = Math.sin(yawRad * 0.5);
  const cy = Math.cos(pitchRad * 0.5), sy = Math.sin(pitchRad * 0.5);
  const cx = Math.cos(rollRad * 0.5), sx = Math.sin(rollRad * 0.5);
  // q = q_z * q_y * q_x
  return [
    cz * cy * sx - sz * sy * cx,
    cz * sy * cx + sz * cy * sx,
    sz * cy * cx - cz * sy * sx,
    cz * cy * cx + sz * sy * sx,
  ];
}

export function quatMul(a, b) {
  const ax = a[0], ay = a[1], az = a[2], aw = a[3];
  const bx = b[0], by = b[1], bz = b[2], bw = b[3];
  return [
    aw * bx + ax * bw + ay * bz - az * by,
    aw * by - ax * bz + ay * bw + az * bx,
    aw * bz + ax * by - ay * bx + az * bw,
    aw * bw - ax * bx - ay * by - az * bz,
  ];
}

export function quatNormalize(q) {
  const len = Math.hypot(q[0], q[1], q[2], q[3]);
  if (len < 1e-8) return [0, 0, 0, 1];
  return [q[0] / len, q[1] / len, q[2] / len, q[3] / len];
}

export function quatRotateVec3(q, v) {
  const qx = q[0], qy = q[1], qz = q[2], qw = q[3];
  const vx = v[0], vy = v[1], vz = v[2];
  const tx = 2 * (qy * vz - qz * vy);
  const ty = 2 * (qz * vx - qx * vz);
  const tz = 2 * (qx * vy - qy * vx);
  return [
    vx + qw * tx + (qy * tz - qz * ty),
    vy + qw * ty + (qz * tx - qx * tz),
    vz + qw * tz + (qx * ty - qy * tx),
  ];
}

export function quatSlerp(a, b, t) {
  const u = Math.max(0, Math.min(1, t));
  let dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
  let bx = b[0], by = b[1], bz = b[2], bw = b[3];
  if (dot < 0) {
    dot = -dot;
    bx = -bx; by = -by; bz = -bz; bw = -bw;
  }
  if (dot > 0.9995) {
    return quatNormalize([
      a[0] + u * (bx - a[0]),
      a[1] + u * (by - a[1]),
      a[2] + u * (bz - a[2]),
      a[3] + u * (bw - a[3]),
    ]);
  }
  const theta0 = Math.acos(Math.min(1, dot));
  const theta = theta0 * u;
  const sinT0 = Math.sin(theta0);
  const s0 = Math.cos(theta) - (dot * Math.sin(theta)) / sinT0;
  const s1 = Math.sin(theta) / sinT0;
  return quatNormalize([
    s0 * a[0] + s1 * bx,
    s0 * a[1] + s1 * by,
    s0 * a[2] + s1 * bz,
    s0 * a[3] + s1 * bw,
  ]);
}

/**
 * Extract intrinsic Z-Y-X Euler angles `[yawRad, pitchRad, rollRad]` from unit quaternion `q`.
 */
export function eulerZYXFromQuat(q) {
  const [x, y, z, w] = q;
  const sinr = 2 * (w * x + y * z);
  const cosr = 1 - 2 * (x * x + y * y);
  const roll = Math.atan2(sinr, cosr);
  const sinp = Math.max(-1, Math.min(1, 2 * (w * y - z * x)));
  const pitch = Math.asin(sinp);
  const siny = 2 * (w * z + x * y);
  const cosy = 1 - 2 * (y * y + z * z);
  const yaw = Math.atan2(siny, cosy);
  return [yaw, pitch, roll];
}

/**
 * Resolve `(frameIdx, shadowFrameIdx)` for an entity with safe modulo clamping.
 */
export function resolveEntityFrameInfo(asset, entity) {
  if (entity.frameIdx !== undefined && entity.frameIdx !== null) {
    const f = Number(entity.frameIdx) | 0;
    const sf = (entity.shadowFrameIdx !== undefined && entity.shadowFrameIdx !== null)
      ? (Number(entity.shadowFrameIdx) | 0)
      : f;
    return { frameIdx: f, shadowFrameIdx: sf, clipId: String(entity.clip || "") };
  }
  const hasClips = Array.isArray(asset?.clips) && asset.clips.length > 0;
  if (hasClips && (entity.clip !== undefined || entity.clipTime !== undefined)) {
    return resolveClipFrame(asset, String(entity.clip || ""), Number(entity.clipTime) || 0);
  }
  return { frameIdx: 0, shadowFrameIdx: 0, clipId: "" };
}

/**
 * Resolve full 6-DOF part hierarchy transforms & 3D socket positions (Gate 4.1 + v1.4.0 Hip Bobbing & Sparse Socket Deltas).
 *
 * Enforces the EXACT corrected recoil transform:
 *   q_world^(c) = q_world^(p) ⊗ q_local^(c)
 *   T_world^(c) = T_world^(p) + R(q_world^(p)) * attach^(c) + R(q_world^(c)) * recoil^(c)
 *
 * @param {object} asset Decoded `.vsvox` asset
 * @param {object} entity Entity pose `{ x, y, z, yawRad, pitchRad, rollRad, scale, partPoses, recoilByPart, clip, clipTime, frameIdx }`
 */
export function resolveHierarchy6DOF(asset, entity) {
  const parts = asset.parts || [];
  const rootPos = [Number(entity.x) || 0, Number(entity.y) || 0, Number(entity.z) || 0];
  const rootScale = Math.max(0.05, Number(entity.scale ?? 1.0));
  const rootQuat = entity.quat
    ? quatNormalize(entity.quat)
    : quatFromEulerZYX(
        Number(entity.yawRad) || 0,
        Number(entity.pitchRad) || 0,
        Number(entity.rollRad) || 0
      );

  const partPoses = entity.partPoses || {};
  const recoilState = entity.recoilByPart || {};
  const entFrameInfo = resolveEntityFrameInfo(asset, entity);
  const attachDeltaMap = asset.attachDeltaMap instanceof Map ? asset.attachDeltaMap : null;
  const socketDeltaMap = asset.socketDeltaMap instanceof Map ? asset.socketDeltaMap : null;
  const resolved = new Array(parts.length);

  const clampFrame = (f, fc) => (fc <= 1 ? 0 : (((f | 0) % fc) + fc) % fc);

  const resolveIdx = (idx) => {
    if (resolved[idx]) return resolved[idx];
    const p = parts[idx];
    const fc = Math.max(1, Number(p.frameCount ?? 1) | 0);
    const pPose = partPoses[p.id] || {};
    const pFrame = clampFrame(pPose.frameIdx !== undefined ? pPose.frameIdx : entFrameInfo.frameIdx, fc);
    const pShadowFrame = clampFrame(
      pPose.shadowFrameIdx !== undefined
        ? pPose.shadowFrameIdx
        : (pPose.frameIdx !== undefined ? pPose.frameIdx : entFrameInfo.shadowFrameIdx),
      fc
    );

    const localYaw = ((Number(p.baseYawDeg) || 0) * Math.PI) / 180 + (Number(pPose.yawRad) || 0);
    const localPitch = Number(pPose.pitchRad) || 0;
    const localRoll = Number(pPose.rollRad) || 0;
    const qLocal = pPose.quat ? quatNormalize(pPose.quat) : quatFromEulerZYX(localYaw, localPitch, localRoll);

    let parentPos = rootPos;
    let parentQuat = rootQuat;
    let parentFrame = 0;
    if (p.parentIdx >= 0 && p.parentIdx < parts.length && p.parentIdx !== idx) {
      const parentNode = resolveIdx(p.parentIdx);
      parentPos = parentNode.worldPos;
      parentQuat = parentNode.worldQuat;
      parentFrame = parentNode.frameIdx;
    }
    // Contract Gate 4.1 + v1.4.0 Hip Bobbing (sparse attach deltas in parent local space!)
    let attX = p.attachXYZ[0];
    let attY = p.attachXYZ[1];
    let attZ = p.attachXYZ[2];
    if (p.parentIdx >= 0 && parentFrame > 0 && attachDeltaMap) {
      const ad = attachDeltaMap.get((idx << 16) | parentFrame);
      if (ad) {
        attX += ad.deltaXYZ[0];
        attY += ad.deltaXYZ[1];
        attZ += ad.deltaXYZ[2];
      }
    }
    const parentAttachOffset = [attX * rootScale, attY * rootScale, attZ * rootScale];

    const qWorld = quatNormalize(quatMul(parentQuat, qLocal));
    const attachRot = quatRotateVec3(parentQuat, parentAttachOffset);

    // Gate 4.1 EXACT RECOIL: recoil vector in child's local space rotated by R(q_world^(c))!
    let recoilRot = [0, 0, 0];
    const rec = recoilState[p.id];
    if (rec && rec.offsetPx) {
      const aimYaw = Number(rec.aimYawRad) || 0;
      const off = Number(rec.offsetPx) * rootScale;
      // +Y is forward in VoxelStack convention -> -Y is recoil back along barrel bore
      const rLocal = [Math.sin(aimYaw) * off, -Math.cos(aimYaw) * off, 0];
      recoilRot = quatRotateVec3(qWorld, rLocal);
    }

    const worldPos = [
      parentPos[0] + attachRot[0] + recoilRot[0],
      parentPos[1] + attachRot[1] + recoilRot[1],
      parentPos[2] + attachRot[2] + recoilRot[2],
    ];
    const [wYaw, wPitch, wRoll] = eulerZYXFromQuat(qWorld);

    resolved[idx] = {
      partIndex: idx,
      part: p,
      frameIdx: pFrame,
      shadowFrameIdx: pShadowFrame,
      worldPos,
      worldQuat: qWorld,
      scale: rootScale,
      worldYawRad: wYaw,
      worldPitchRad: wPitch,
      worldRollRad: wRoll,
    };
    return resolved[idx];
  };

  for (let i = 0; i < parts.length; i++) resolveIdx(i);

  // Project 3D sockets in exact parent 6-DOF frame (+ v1.4.0 Sparse Socket Deltas!)
  const byId = new Map();
  for (let i = 0; i < resolved.length; i++) byId.set(resolved[i].part.id, resolved[i]);

  const socketsWorld = (asset.sockets || []).map((s, si) => {
    const parentNode = byId.get(s.parentId) || resolved[0];
    let ox = Number(s.localOffsetPx?.[0]) || 0;
    let oy = Number(s.localOffsetPx?.[1]) || 0;
    let lz = Number(s.localZPx) || 0;
    if (parentNode && parentNode.frameIdx > 0 && socketDeltaMap) {
      const sd = socketDeltaMap.get((si << 16) | parentNode.frameIdx);
      if (sd) {
        ox += sd.deltaOffsetPx[0];
        oy += sd.deltaOffsetPx[1];
        lz += sd.deltaZPx;
      }
    }
    const localVec = [ox * rootScale, oy * rootScale, lz * rootScale];
    const rotOff = quatRotateVec3(parentNode.worldQuat, localVec);
    return {
      socket: s,
      worldPos: [
        parentNode.worldPos[0] + rotOff[0],
        parentNode.worldPos[1] + rotOff[1],
        parentNode.worldPos[2] + rotOff[2],
      ],
    };
  });

  return { parts: resolved, sockets: socketsWorld };
}

/**
 * Project a 3D world point to orthographic art-pixel screen coordinates `(sx, sy_up)` and camera depth `dCam`.
 */
export function projectWorldPointOrtho(worldPos, cam) {
  const dx = worldPos[0] - cam.centerX;
  const dy = worldPos[1] - cam.centerY;
  const dz = worldPos[2];
  const cosY = Math.cos(cam.yawRad);
  const sinY = Math.sin(cam.yawRad);
  const sinE = Math.sin(cam.elevRad);
  const cosE = Math.cos(cam.elevRad);

  const rx = dx * cosY - dy * sinY;
  const ry = dx * sinY + dy * cosY;
  const sx = rx;
  const syUp = -ry * sinE + dz * cosE;
  const dCam = ry * cosE + dz * sinE;
  return { sx, syUp, dCam };
}

// ---------------------------------------------------------------------------
// 2. Gate 3.3 Shadow Projection & Asymmetric Overscan Layout (Node-testable)
// ---------------------------------------------------------------------------

/**
 * Compute Asymmetric Overscan FBO bounds (based on Z_struct_max + cos E) AND separate
 * sunward Frustum Culling expansion (based on Z_air_max, zero extra FBO pixels).
 */
export function computeAsymmetricShadowLayout({
  artW,
  artH,
  camYawRad,
  elevRad,
  sunAzDeg,
  sunElevDeg,
  zStructMax = 80,
  zAirMax = 160,
}) {
  const tv = computeShadowThrowVector(sunAzDeg, sunElevDeg);
  const cosY = Math.cos(camYawRad);
  const sinY = Math.sin(camYawRad);
  const sinE = Math.sin(elevRad);
  const cosE = Math.cos(elevRad);

  // Rotate world shadow throw vector into camera horizontal basis
  const kxCam = tv.kX * cosY - tv.kY * sinY;
  const kyCam = tv.kX * sinY + tv.kY * cosY;

  // Exact screen-space displacement (Y-down canvas convention):
  // dsx = Z_w * kxCam, dsy_down = Z_w * (kyCam * sinE + cosE)
  const dispX = zStructMax * kxCam;
  const dispYDown = zStructMax * (kyCam * sinE + cosE);

  // Asymmetric overscan strictly on the active side only, capped at 128 art-px
  const padRight = dispX > 0 ? Math.min(MAX_SHADOW_OVERSCAN_PX, Math.ceil(dispX)) : 0;
  const padLeft = dispX < 0 ? Math.min(MAX_SHADOW_OVERSCAN_PX, Math.ceil(-dispX)) : 0;
  const padBottom = dispYDown > 0 ? Math.min(MAX_SHADOW_OVERSCAN_PX, Math.ceil(dispYDown)) : 0;
  const padTop = dispYDown < 0 ? Math.min(MAX_SHADOW_OVERSCAN_PX, Math.ceil(-dispYDown)) : 0;

  const shadowW = artW + padLeft + padRight;
  const shadowH = artH + padTop + padBottom;

  // Map camera art-pixel coords (sx, sy_up) in [-artW/2..+artW/2, -artH/2..+artH/2]
  // to Shadow FBO UV [0..1]^2 where FBO covers [-artW/2 - padLeft .. +artW/2 + padRight]
  // and Y-up [-artH/2 - padBottom .. +artH/2 + padTop]
  const minX = -artW * 0.5 - padLeft;
  const minYUp = -artH * 0.5 - padBottom;
  const uvScaleX = 1.0 / Math.max(1, shadowW);
  const uvScaleY = 1.0 / Math.max(1, shadowH);
  const uvBiasX = -minX * uvScaleX;
  const uvBiasY = -minYUp * uvScaleY;

  // Separate Sunward Frustum Culling expansion (in Y-down screen coords, toward -k_throw and +Z)
  const airThrowX = -zAirMax * kxCam;
  const airThrowYDown = -zAirMax * (kyCam * sinE + cosE);
  const cullExpandRight = padRight + (airThrowX > 0 ? Math.ceil(airThrowX) : 0);
  const cullExpandLeft = padLeft + (airThrowX < 0 ? Math.ceil(-airThrowX) : 0);
  const cullExpandBottom = padBottom + (airThrowYDown > 0 ? Math.ceil(airThrowYDown) : 0);
  const cullExpandTop = padTop + (airThrowYDown < 0 ? Math.ceil(-airThrowYDown) : 0);

  return {
    kThrowWorld: [tv.kX, tv.kY],
    kThrowCam: [kxCam, kyCam],
    padLeft,
    padRight,
    padTop,
    padBottom,
    shadowW,
    shadowH,
    uvXform: [uvScaleX, uvScaleY, uvBiasX, uvBiasY],
    cullExpand: {
      left: cullExpandLeft,
      right: cullExpandRight,
      top: cullExpandTop,
      bottom: cullExpandBottom,
    },
  };
}

/**
 * Project a 3D surface pixel `(wx, wy, wz)` along sun shadow ray to ground `Z = 0` and return Shadow FBO UV.
 */
export function projectShadowSurfaceUV(wx, wy, wz, cam, shadowLayout) {
  const gx = wx + wz * shadowLayout.kThrowWorld[0];
  const gy = wy + wz * shadowLayout.kThrowWorld[1];
  const proj = projectWorldPointOrtho([gx, gy, 0], cam);
  const [sx, sy, bx, by] = shadowLayout.uvXform;
  return {
    groundWorld: [gx, gy],
    u: proj.sx * sx + bx,
    v: proj.syUp * sy + by,
  };
}

// ---------------------------------------------------------------------------
// 3. Gate 4.2 Handback State Machine with Hysteresis & Pure-Yaw Exemption
// ---------------------------------------------------------------------------

export const PART_MODE_IMPOSTOR = 0;
export const PART_MODE_RAY_MARCH = 1;
export const PART_MODE_HANDBACK_SLEW = 2;

// Phase 4A: 9/9 Strategic Zoom Icon Melt contract (shared bit-for-bit with Godot 4!)
export const STRATEGIC_ZOOM_ENTER = 0.42;
export const STRATEGIC_ZOOM_EXIT = 0.48;
export const ICON_MELT_DURATION_S = 0.32;
export const ICON_CLASS_ARMOR = 0;
export const ICON_CLASS_AIRCRAFT = 1;
export const ICON_CLASS_BUILDING = 2;

export function resolveEntityIconClass(entity) {
  if (entity.iconClass !== undefined && entity.iconClass !== null) {
    if (typeof entity.iconClass === "number") return Math.max(0, Math.min(2, entity.iconClass | 0));
    const s = String(entity.iconClass).toLowerCase();
    if (s === "aircraft" || s === "air") return ICON_CLASS_AIRCRAFT;
    if (s === "building" || s === "structure") return ICON_CLASS_BUILDING;
    return ICON_CLASS_ARMOR;
  }
  if (entity.isStaticBuilding) return ICON_CLASS_BUILDING;
  if (entity.casterLayer === 1) return ICON_CLASS_AIRCRAFT;
  return ICON_CLASS_ARMOR;
}

/**
 * Exact luminance-preserving Oklab (a, b) Hue-Shifted Ramp in Linear RGB (Delta_L == 0.0000).
 * Matches Godot 4 Forward+ (6 .gdshader files), WebGL2 shaders, and Python `engine/maps.py` bit-for-bit!
 */
export function srgbToLinearIec(c) {
  const cl = Math.max(0, Math.min(1, c));
  return cl <= 0.04045 ? cl / 12.92 : Math.pow(Math.max(0, (cl + 0.055) / 1.055), 2.4);
}

export function linearToSrgbIec(c) {
  const cl = Math.max(0, c);
  const out = cl <= 0.0031308 ? cl * 12.92 : 1.055 * Math.pow(cl, 1.0 / 2.4) - 0.055;
  return Math.max(0, Math.min(1, out));
}

export function applyOklabHueShiftLinear(linRgb, lEff, strength) {
  const s = Math.max(0, Math.min(1, Number(strength) || 0));
  if (s <= 0.001) return [Math.max(0, Math.min(1, linRgb[0])), Math.max(0, Math.min(1, linRgb[1])), Math.max(0, Math.min(1, linRgb[2]))];
  const r = Math.max(0, linRgb[0]), g = Math.max(0, linRgb[1]), b = Math.max(0, linRgb[2]);
  const lc = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
  const mc = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
  const sc = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
  const l_ = Math.cbrt(Math.max(0, lc));
  const m_ = Math.cbrt(Math.max(0, mc));
  const s_ = Math.cbrt(Math.max(0, sc));
  const okL = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
  let okA = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
  let okB = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
  const Lc = Math.max(0, Math.min(1, okL));
  const env = 4.0 * Lc * (1.0 - Lc);
  const le = Math.max(0, Math.min(1, Number(lEff) || 0));
  const shW = Math.pow(Math.max(0, 1.0 - le), 1.4);
  const tHi = Math.max(0, Math.min(1, (le - 0.55) / 0.45));
  const hiW = tHi * tHi * (3.0 - 2.0 * tHi);
  okA += (s * env) * (0.012 * hiW - 0.008 * shW);
  okB += (s * env) * (0.032 * hiW - 0.036 * shW);
  const midBoost = 1.0 + 0.12 * s * (4.0 * le * (1.0 - le));
  okA *= midBoost;
  okB *= midBoost;
  const lo = okL + 0.3963377774 * okA + 0.2158037573 * okB;
  const mo = okL - 0.1055613458 * okA - 0.0638541728 * okB;
  const so = okL - 0.0894841775 * okA - 1.2914855480 * okB;
  const l3 = lo * lo * lo, m3 = mo * mo * mo, s3 = so * so * so;
  return [
    Math.max(0, Math.min(1, +4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3)),
    Math.max(0, Math.min(1, -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3)),
    Math.max(0, Math.min(1, -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)),
  ];
}

export function applyOklabHueShiftSrgb(srgb, lEff, strength) {
  if ((Number(strength) || 0) <= 0.001) return [srgb[0], srgb[1], srgb[2]];
  const lin = [srgbToLinearIec(srgb[0]), srgbToLinearIec(srgb[1]), srgbToLinearIec(srgb[2])];
  const out = applyOklabHueShiftLinear(lin, lEff, strength);
  return [linearToSrgbIec(out[0]), linearToSrgbIec(out[1]), linearToSrgbIec(out[2])];
}

/**
 * Pure-CPU 9/9 Strategic Zoom Icon Melt controller (Node-testable, exact Godot 4 parity):
 * - Hysteresis: enter strategic icons when zoom <= 0.42, exit when zoom >= 0.48
 * - 0.32 s smoothstep melt (`meltU`)
 * - Suppresses new LRU bakes (`suppressBakes = meltRaw > 0`) to prevent 2048² Atlas thrashing
 * - Skips 100% of voxel part rendering once melted (`skipModels = meltRaw >= 1.0`)
 */
export class StrategicIconController {
  constructor() {
    this.inStrategic = false;
    this.meltRaw = 0.0;
    this.meltU = 0.0;
  }

  step(camZoom, dtSec) {
    const z = Math.max(0.05, Number(camZoom) || 1.0);
    if (!this.inStrategic && z <= STRATEGIC_ZOOM_ENTER) {
      this.inStrategic = true;
    } else if (this.inStrategic && z >= STRATEGIC_ZOOM_EXIT) {
      this.inStrategic = false;
    }
    const delta = Math.max(0, Number(dtSec) || 0) / ICON_MELT_DURATION_S;
    this.meltRaw = Math.max(0.0, Math.min(1.0, this.meltRaw + (this.inStrategic ? delta : -delta)));
    this.meltU = this.meltRaw * this.meltRaw * (3.0 - 2.0 * this.meltRaw);
    return {
      inStrategic: this.inStrategic,
      meltRaw: this.meltRaw,
      meltU: this.meltU,
      suppressBakes: this.meltRaw > 0.0,
      skipModels: this.meltRaw >= 1.0,
    };
  }

  reset() {
    this.inStrategic = false;
    this.meltRaw = 0.0;
    this.meltU = 0.0;
  }
}

const DEG2RAD = Math.PI / 180;
const ENTER_TILT_RAD = 0.35 * DEG2RAD;
const EXIT_TILT_RAD = 0.15 * DEG2RAD;
const EXIT_OMEGA_RAD_S = 2.0 * DEG2RAD;
const SETTLE_DURATION_S = 0.08; // 80 ms hysteresis settle window
const HANDBACK_DURATION_S = 0.15; // 0.15 s Yaw-Slew -> Hard Swap

export class HandbackController {
  constructor() {
    /** @type {Map<string, object>} key -> state */
    this._states = new Map();
  }

  /**
   * Update and evaluate rendering mode for a single part instance.
   *
   * Enforces:
   * - Pure-Yaw Exemption (rotors, radars, horizontal turrets never trigger RAY_MARCH when flat)
   * - Hysteresis (enter > 0.35°, exit < 0.15° AND |ω| < 2°/s continuously for 80 ms)
   * - 0.15 s Yaw-Slew in RAY_MARCH followed by 1-frame Hard Swap (zero Alpha-Blend ghosting!)
   */
  step(partInstanceKey, {
    dtSec,
    camTurning,
    worldYawRad,
    worldPitchRad,
    worldRollRad,
    cutawayActive,
    restackActive,
    cellResident,
    snappedWorldYawRad,
  }) {
    const dt = Math.max(0, Math.min(0.1, Number(dtSec) || 0));
    let st = this._states.get(partInstanceKey);
    if (!st) {
      st = {
        mode: cellResident ? PART_MODE_IMPOSTOR : PART_MODE_RAY_MARCH,
        prevPitch: worldPitchRad,
        prevRoll: worldRollRad,
        settleTimer: 0,
        slewTimer: 0,
        slewStartQuat: quatFromEulerZYX(worldYawRad, worldPitchRad, worldRollRad),
        ease: cellResident ? 0 : 1,
        budgetDeferOnly: !cellResident && !camTurning && !cutawayActive && !restackActive && Math.max(Math.abs(worldPitchRad), Math.abs(worldRollRad)) <= ENTER_TILT_RAD,
      };
      this._states.set(partInstanceKey, st);
    }

    const tilt = Math.max(Math.abs(worldPitchRad), Math.abs(worldRollRad));
    const omegaPitch = dt > 1e-5 ? Math.abs(worldPitchRad - st.prevPitch) / dt : 0;
    const omegaRoll = dt > 1e-5 ? Math.abs(worldRollRad - st.prevRoll) / dt : 0;
    const maxOmega = Math.max(omegaPitch, omegaRoll);
    st.prevPitch = worldPitchRad;
    st.prevRoll = worldRollRad;

    const geomTrigger = Boolean(camTurning || cutawayActive || restackActive);
    const hardTrigger = Boolean(geomTrigger || !cellResident);
    const enterTilt = tilt > ENTER_TILT_RAD;
    const calmTilt = tilt < EXIT_TILT_RAD && maxOmega < EXIT_OMEGA_RAD_S;
    if (geomTrigger || enterTilt) st.budgetDeferOnly = false;

    if (st.mode === PART_MODE_IMPOSTOR) {
      // Pure-Yaw Exemption: yaw changes alone NEVER trigger RAY_MARCH!
      if (hardTrigger || enterTilt) {
        st.mode = PART_MODE_RAY_MARCH;
        st.settleTimer = 0;
        st.slewTimer = 0;
        st.ease = 1.0;
        st.budgetDeferOnly = (!geomTrigger && !enterTilt && !cellResident);
      } else {
        st.ease = 0.0;
        st.budgetDeferOnly = false;
      }
    } else if (st.mode === PART_MODE_RAY_MARCH) {
      // v1.4.0 budget_defer_only fast path: instant 1-frame snap to IMPOSTOR once resident (0 dwell/slew/chatter!)
      if (cellResident && st.budgetDeferOnly && !geomTrigger && !enterTilt) {
        st.mode = PART_MODE_IMPOSTOR;
        st.settleTimer = 0;
        st.slewTimer = 0;
        st.ease = 0.0;
        st.budgetDeferOnly = false;
      } else if (!hardTrigger && calmTilt) {
        st.settleTimer += dt;
        if (st.settleTimer >= SETTLE_DURATION_S) {
          st.mode = PART_MODE_HANDBACK_SLEW;
          st.slewTimer = 0;
          st.slewStartQuat = quatFromEulerZYX(worldYawRad, worldPitchRad, worldRollRad);
        }
      } else {
        st.settleTimer = 0;
      }
      if (st.mode === PART_MODE_RAY_MARCH) st.ease = 1.0;
    } else if (st.mode === PART_MODE_HANDBACK_SLEW) {
      if (hardTrigger || enterTilt) {
        st.mode = PART_MODE_RAY_MARCH;
        st.settleTimer = 0;
        st.slewTimer = 0;
        st.ease = 1.0;
      } else {
        st.slewTimer += dt;
        const u = Math.min(1.0, st.slewTimer / HANDBACK_DURATION_S);
        const inv = 1.0 - u;
        const easeOut = 1.0 - inv * inv * inv;
        st.ease = 1.0 - easeOut;
        if (st.slewTimer >= HANDBACK_DURATION_S) {
          // 1-frame Hard Swap to bit-exact baked Impostor cell (0% ghosting!)
          st.mode = PART_MODE_IMPOSTOR;
          st.ease = 0.0;
        }
      }
    }

    let renderQuat;
    if (st.mode === PART_MODE_HANDBACK_SLEW) {
      const targetQuat = quatFromEulerZYX(snappedWorldYawRad, 0, 0);
      renderQuat = quatSlerp(st.slewStartQuat, targetQuat, 1.0 - st.ease);
    } else {
      renderQuat = quatFromEulerZYX(worldYawRad, worldPitchRad, worldRollRad);
    }

    return {
      mode: st.mode,
      ease: st.ease,
      renderQuat,
    };
  }

  clear() {
    this._states.clear();
  }
}

// ---------------------------------------------------------------------------
// 4. Shader Stage Parser & WebGL2 Reference Renderer
// ---------------------------------------------------------------------------

function parseShaderStages(src) {
  const stages = {};
  const parts = src.split(/^\/\/\s*@STAGE:\s*([A-Z0-9_]+)\s*$/gm);
  for (let i = 1; i < parts.length; i += 2) {
    stages[parts[i].trim()] = parts[i + 1].trim();
  }
  return stages;
}

function compileProgram(gl, vertSrc, fragSrc, label) {
  const mk = (type, src) => {
    const sh = gl.createShader(type);
    gl.shaderSource(sh, src);
    gl.compileShader(sh);
    if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
      const log = gl.getShaderInfoLog(sh);
      gl.deleteShader(sh);
      throw new Error(`Shader compile error [${label}]:\n${log}`);
    }
    return sh;
  };
  const vs = mk(gl.VERTEX_SHADER, vertSrc);
  const fs = mk(gl.FRAGMENT_SHADER, fragSrc);
  const prog = gl.createProgram();
  gl.attachShader(prog, vs);
  gl.attachShader(prog, fs);
  gl.linkProgram(prog);
  gl.deleteShader(vs);
  gl.deleteShader(fs);
  if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) {
    const log = gl.getProgramInfoLog(prog);
    gl.deleteProgram(prog);
    throw new Error(`Program link error [${label}]:\n${log}`);
  }
  return prog;
}

// Unit cube [0..1]^3 (36 vertices, CCW outward triangles)
const UNIT_CUBE_VERTS = new Float32Array([
  0,0,1, 1,0,1, 1,1,1,  0,0,1, 1,1,1, 0,1,1, // +Z
  0,0,0, 1,1,0, 1,0,0,  0,0,0, 0,1,0, 1,1,0, // -Z
  1,0,0, 1,1,0, 1,1,1,  1,0,0, 1,1,1, 1,0,1, // +X
  0,0,0, 0,1,1, 0,1,0,  0,0,0, 0,0,1, 0,1,1, // -X
  0,1,0, 0,1,1, 1,1,1,  0,1,0, 1,1,1, 1,1,0, // +Y
  0,0,0, 1,0,0, 1,0,1,  0,0,0, 1,0,1, 0,0,1, // -Y
]);

const UNIT_QUAD_VERTS = new Float32Array([0,0, 1,0, 1,1,  0,0, 1,1, 0,1]);

/**
 * Complete WebGL2 Reference Engine for VoxelStack Path B.
 */
export class VoxelGLRenderer {
  constructor(canvas, options = {}) {
    this.canvas = canvas;
    const gl = canvas.getContext("webgl2", {
      alpha: false,
      antialias: false,
      depth: false,
      stencil: false,
      preserveDrawingBuffer: Boolean(options.preserveDrawingBuffer),
    });
    if (!gl) {
      throw new Error("WebGL2 is required for VoxelStack Path B Renderer");
    }
    this.gl = gl;

    // Gate 3.3 Dual-Extension Guard: RG8 Core is ALWAYS default; RG16F only if BOTH extensions exist
    this.hasFloatColorBuffer = Boolean(gl.getExtension("EXT_color_buffer_float"));
    this.hasFloatBlend = Boolean(gl.getExtension("EXT_float_blend"));
    this.canUseRg16fShadow = this.hasFloatColorBuffer && this.hasFloatBlend;
    this.zShadowMax = Number(options.zShadowMax ?? DEFAULT_Z_SHADOW_MAX);
    this.useRg16fShadow = Boolean(options.preferRg16fShadow && this.canUseRg16fShadow && this.zShadowMax > 256);

    this.shaderBaseUrl = options.shaderBaseUrl || "/runtime/shaders";
    this.ready = false;
    this._disposed = false;
    this._contextLost = false;
    this._onContextLost = (e) => {
      if (e && typeof e.preventDefault === "function") e.preventDefault();
      this._contextLost = true;
      this.ready = false;
    };
    this._onContextRestored = () => {
      this._contextLost = false;
    };
    if (this.canvas && typeof this.canvas.addEventListener === "function") {
      this.canvas.addEventListener("webglcontextlost", this._onContextLost);
      this.canvas.addEventListener("webglcontextrestored", this._onContextRestored);
    }

    this.atlasLRU = new BucketedAtlasLRU({
      maxPages: options.maxAtlasPages || 4,
      maxBakeCellsPerFrame: options.maxBakeCellsPerFrame || 8,
      maxBakeMsPerFrame: options.maxBakeMsPerFrame || 1.5,
      onCreatePage: () => this._createImpostorAtlasPage(),
      onDestroyPage: (h) => this._destroyImpostorAtlasPage(h),
    });
    this.shadowAtlasLRU = new BucketedAtlasLRU({
      maxPages: 1,
      maxBakeCellsPerFrame: 16,
      maxBakeMsPerFrame: 1.0,
      onCreatePage: () => this._createShadowAtlasPage(),
      onDestroyPage: (h) => this._destroyShadowAtlasPage(h),
    });
    this.handback = new HandbackController();
    this.iconMelt = new StrategicIconController();

    this._uploadedAssets = new Map();
    this._programs = {};
    this._vaos = {};
    this._buffers = {};
    this._artFbo = null;
    this._outlineFbo = null;
    this._shadowFbo = null;
    this._bloomFbos = [];
    this._oklabTex = null;
    this._oklabKey = "";
    this._artW = 0;
    this._artH = 0;
    this._shadowW = 0;
    this._shadowH = 0;
    this._prevCamYaw = null;
    this._camTurnCooldown = 0;

    // Live frame telemetry (Tiberian Worlds style!)
    this.telemetry = {
      drawCallsTotal: 0,
      drawCallsImpostor: 0,
      drawCallsRayMarch: 0,
      drawCallsShadow: 0,
      drawCallsIcons: 0,
      drawCallsPost: 0,
      partsVisible: 0,
      partsImpostor: 0,
      partsRayMarch: 0,
      partsHandbackSlew: 0,
      iconsVisible: 0,
      iconMeltU: 0,
      inStrategicZoom: false,
      partsCulledStage1: 0,
      partsCulledStage2: 0,
      bakesThisFrame: 0,
      bakeMsThisFrame: 0,
      artRes: [0, 0],
      shadowRes: [0, 0],
      shadowFormat: this.useRg16fShadow ? "RG16F" : "RG8",
      avgEase: 0,
    };
  }

  /**
   * Load and compile GLSL ES 3.00 shaders from `shaderBaseUrl` (or provided source map).
   */
  async init(shaderSources = null) {
    let ddaSrc, impSrc, postSrc;
    if (shaderSources) {
      ddaSrc = shaderSources.dda;
      impSrc = shaderSources.impostor;
      postSrc = shaderSources.post;
    } else {
      const [r1, r2, r3] = await Promise.all([
        fetch(`${this.shaderBaseUrl}/voxel_dda.glsl`),
        fetch(`${this.shaderBaseUrl}/voxel_impostor.glsl`),
        fetch(`${this.shaderBaseUrl}/voxel_post.glsl`),
      ]);
      if (!r1.ok || !r2.ok || !r3.ok) {
        throw new Error(`Failed loading GLSL shaders from ${this.shaderBaseUrl}`);
      }
      [ddaSrc, impSrc, postSrc] = await Promise.all([r1.text(), r2.text(), r3.text()]);
    }

    const dda = parseShaderStages(ddaSrc);
    const imp = parseShaderStages(impSrc);
    const post = parseShaderStages(postSrc);
    const gl = this.gl;

    const ddaHdr = dda.COMMON_HEADER + "\n";
    this._programs.bakeImpostor = compileProgram(gl, ddaHdr + dda.BAKE_IMPOSTOR_VERT, ddaHdr + dda.BAKE_IMPOSTOR_FRAG, "bakeImpostor");
    this._programs.bakeShadow = compileProgram(gl, ddaHdr + dda.BAKE_IMPOSTOR_VERT, ddaHdr + dda.BAKE_SHADOW_FRAG, "bakeShadow");
    this._programs.liveObb = compileProgram(gl, ddaHdr + dda.LIVE_OBB_VERT, ddaHdr + dda.LIVE_OBB_FRAG, "liveObb");
    this._programs.impostor = compileProgram(gl, imp.IMPOSTOR_VERT, imp.IMPOSTOR_FRAG, "impostor");
    this._programs.shadowQuad = compileProgram(gl, imp.SHADOW_QUAD_VERT, imp.SHADOW_QUAD_FRAG, "shadowQuad");
    this._programs.strategicIcon = compileProgram(gl, imp.STRATEGIC_ICON_VERT, imp.STRATEGIC_ICON_FRAG, "strategicIcon");
    this._programs.ground = compileProgram(gl, post.FULLSCREEN_VERT, post.GROUND_FRAG, "ground");
    this._programs.outline = compileProgram(gl, post.FULLSCREEN_VERT, post.OUTLINE_FRAG, "outline");
    this._programs.kawase = compileProgram(gl, post.FULLSCREEN_VERT, post.KAWASE_FRAG, "kawase");
    this._programs.composite = compileProgram(gl, post.FULLSCREEN_VERT, post.DISPLAY_COMPOSITE_FRAG, "composite");

    this._initGeometryBuffers();
    this._initDefaultOklabTex();
    this.ready = true;
    return this;
  }

  _initGeometryBuffers() {
    const gl = this.gl;

    // 1. Bake quad VAO
    const quadVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo);
    gl.bufferData(gl.ARRAY_BUFFER, UNIT_QUAD_VERTS, gl.STATIC_DRAW);
    this._buffers.quadVbo = quadVbo;

    const bakeVao = gl.createVertexArray();
    gl.bindVertexArray(bakeVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    this._vaos.bake = bakeVao;

    // 2. Instanced Impostor VAO (max 4096 instances per draw call, 20 floats/instance)
    const impInstVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, impInstVbo);
    gl.bufferData(gl.ARRAY_BUFFER, 4096 * 20 * 4, gl.DYNAMIC_DRAW);
    this._buffers.impInstVbo = impInstVbo;

    const impVao = gl.createVertexArray();
    gl.bindVertexArray(impVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, impInstVbo);
    const impStride = 20 * 4;
    for (let loc = 1; loc <= 5; loc++) {
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 4, gl.FLOAT, false, impStride, (loc - 1) * 16);
      gl.vertexAttribDivisor(loc, 1);
    }
    this._vaos.impostor = impVao;

    // 3. Instanced Shadow Quad VAO (12 floats/instance)
    const shdInstVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, shdInstVbo);
    gl.bufferData(gl.ARRAY_BUFFER, 4096 * 12 * 4, gl.DYNAMIC_DRAW);
    this._buffers.shdInstVbo = shdInstVbo;

    const shdVao = gl.createVertexArray();
    gl.bindVertexArray(shdVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, shdInstVbo);
    const shdStride = 12 * 4;
    for (let loc = 1; loc <= 3; loc++) {
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 4, gl.FLOAT, false, shdStride, (loc - 1) * 16);
      gl.vertexAttribDivisor(loc, 1);
    }
    this._vaos.shadow = shdVao;

    // 4. Instanced OBB Ray-March VAO (unit cube + 16 floats/instance)
    const cubeVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, cubeVbo);
    gl.bufferData(gl.ARRAY_BUFFER, UNIT_CUBE_VERTS, gl.STATIC_DRAW);
    this._buffers.cubeVbo = cubeVbo;

    const obbInstVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, obbInstVbo);
    gl.bufferData(gl.ARRAY_BUFFER, 1024 * 16 * 4, gl.DYNAMIC_DRAW);
    this._buffers.obbInstVbo = obbInstVbo;

    const obbVao = gl.createVertexArray();
    gl.bindVertexArray(obbVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, cubeVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, obbInstVbo);
    const obbStride = 16 * 4;
    for (let loc = 1; loc <= 4; loc++) {
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 4, gl.FLOAT, false, obbStride, (loc - 1) * 16);
      gl.vertexAttribDivisor(loc, 1);
    }
    this._vaos.obb = obbVao;

    // 5. Instanced Strategic Icon VAO (9/9 Icon Melt, max 4096 icons in 1 draw call, 12 floats/inst)
    const iconInstVbo = gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER, iconInstVbo);
    gl.bufferData(gl.ARRAY_BUFFER, 4096 * 12 * 4, gl.DYNAMIC_DRAW);
    this._buffers.iconInstVbo = iconInstVbo;

    const iconVao = gl.createVertexArray();
    gl.bindVertexArray(iconVao);
    gl.bindBuffer(gl.ARRAY_BUFFER, quadVbo);
    gl.enableVertexAttribArray(0);
    gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    gl.bindBuffer(gl.ARRAY_BUFFER, iconInstVbo);
    const iconStride = 12 * 4;
    for (let loc = 1; loc <= 3; loc++) {
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 4, gl.FLOAT, false, iconStride, (loc - 1) * 16);
      gl.vertexAttribDivisor(loc, 1);
    }
    this._vaos.strategicIcon = iconVao;

    // 6. Empty VAO for fullscreen triangle passes
    this._vaos.empty = gl.createVertexArray();
    gl.bindVertexArray(null);
  }

  _initDefaultOklabTex() {
    const gl = this.gl;
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_3D, t);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_3D, gl.TEXTURE_WRAP_R, gl.CLAMP_TO_EDGE);
    const dummy = new Uint8Array([255, 255, 255, 255]);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA8, 1, 1, 1, 0, gl.RGBA, gl.UNSIGNED_BYTE, dummy);
    gl.bindTexture(gl.TEXTURE_3D, null);
    this._oklabTex = t;
  }

  setOklabPalette(hexColors) {
    if (!hexColors || hexColors.length < 2) {
      this._oklabKey = "";
      return;
    }
    const built = buildOklabPaletteLut32(hexColors);
    if (!built || built.key === this._oklabKey) return;
    this._oklabKey = built.key;
    const rgba = new Uint8Array(32 * 32 * 32 * 4);
    for (let i = 0; i < 32 * 32 * 32; i++) {
      rgba[i * 4] = built.lut[i * 3];
      rgba[i * 4 + 1] = built.lut[i * 3 + 1];
      rgba[i * 4 + 2] = built.lut[i * 3 + 2];
      rgba[i * 4 + 3] = 255;
    }
    const gl = this.gl;
    gl.bindTexture(gl.TEXTURE_3D, this._oklabTex);
    gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
    gl.texImage3D(gl.TEXTURE_3D, 0, gl.RGBA8, 32, 32, 32, 0, gl.RGBA, gl.UNSIGNED_BYTE, rgba);
    gl.bindTexture(gl.TEXTURE_3D, null);
  }

  _mkTex2D(internalFmt, fmt, type, w, h, filter) {
    const gl = this.gl;
    const tex = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tex);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D, 0, internalFmt, w, h, 0, fmt, type, null);
    gl.bindTexture(gl.TEXTURE_2D, null);
    return tex;
  }

  _createImpostorAtlasPage() {
    const gl = this.gl;
    const tex0 = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, ATLAS_PAGE_SIZE, ATLAS_PAGE_SIZE, gl.NEAREST);
    const tex1 = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, ATLAS_PAGE_SIZE, ATLAS_PAGE_SIZE, gl.NEAREST);
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex0, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT1, gl.TEXTURE_2D, tex1, 0);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return { fbo, tex0, tex1 };
  }

  _destroyImpostorAtlasPage(h) {
    if (!h) return;
    const gl = this.gl;
    gl.deleteFramebuffer(h.fbo);
    gl.deleteTexture(h.tex0);
    gl.deleteTexture(h.tex1);
  }

  _createShadowAtlasPage() {
    const gl = this.gl;
    const tex = this._mkTex2D(gl.R8, gl.RED, gl.UNSIGNED_BYTE, ATLAS_PAGE_SIZE, ATLAS_PAGE_SIZE, gl.NEAREST);
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    return { fbo, tex };
  }

  _destroyShadowAtlasPage(h) {
    if (!h) return;
    const gl = this.gl;
    gl.deleteFramebuffer(h.fbo);
    gl.deleteTexture(h.tex);
  }

  _ensureArtBuffers(artW, artH) {
    if (this._artFbo && this._artW === artW && this._artH === artH) return;
    const gl = this.gl;
    if (this._artFbo) {
      gl.deleteFramebuffer(this._artFbo.fbo);
      gl.deleteTexture(this._artFbo.colorTex);
      gl.deleteTexture(this._artFbo.emissiveTex);
      gl.deleteTexture(this._artFbo.entityIdTex);
      gl.deleteTexture(this._artFbo.depthTex);
      gl.deleteFramebuffer(this._outlineFbo.fbo);
      gl.deleteTexture(this._outlineFbo.tex);
      for (const b of this._bloomFbos) {
        gl.deleteFramebuffer(b.fbo);
        gl.deleteTexture(b.tex);
      }
      this._bloomFbos = [];
    }

    this._artW = artW;
    this._artH = artH;

    // Gate 3.4: Low-Res 1:1 Art-Pixel FBO (Color RGBA8 + Emissive RGBA8 + EntityID R8UI + Depth24)
    const colorTex = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, artW, artH, gl.NEAREST);
    const emissiveTex = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, artW, artH, gl.LINEAR);
    const entityIdTex = this._mkTex2D(gl.R8UI, gl.RED_INTEGER, gl.UNSIGNED_BYTE, artW, artH, gl.NEAREST);
    const depthTex = this._mkTex2D(gl.DEPTH_COMPONENT24, gl.DEPTH_COMPONENT, gl.UNSIGNED_INT, artW, artH, gl.NEAREST);

    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, colorTex, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT1, gl.TEXTURE_2D, emissiveTex, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT2, gl.TEXTURE_2D, entityIdTex, 0);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, depthTex, 0);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1, gl.COLOR_ATTACHMENT2]);
    this._artFbo = { fbo, colorTex, emissiveTex, entityIdTex, depthTex };

    // Post-outline Low-Res target (NEAREST upscaled to display)
    const outTex = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, artW, artH, gl.NEAREST);
    const outFbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, outFbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, outTex, 0);
    this._outlineFbo = { fbo: outFbo, tex: outTex };

    // 2-level Dual-Kawase Emissive Bloom targets
    const bw1 = Math.max(4, artW >> 1), bh1 = Math.max(4, artH >> 1);
    const bw2 = Math.max(4, artW >> 2), bh2 = Math.max(4, artH >> 2);
    for (const [w, h] of [[bw1, bh1], [bw2, bh2], [bw1, bh1]]) {
      const bt = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, w, h, gl.LINEAR);
      const bf = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, bf);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, bt, 0);
      this._bloomFbos.push({ fbo: bf, tex: bt, w, h });
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  }

  _ensureShadowFbo(sw, sh) {
    if (this._shadowFbo && this._shadowW === sw && this._shadowH === sh) return;
    const gl = this.gl;
    if (this._shadowFbo) {
      gl.deleteFramebuffer(this._shadowFbo.fbo);
      gl.deleteTexture(this._shadowFbo.tex);
    }
    this._shadowW = sw;
    this._shadowH = sh;
    const tex = this.useRg16fShadow
      ? this._mkTex2D(gl.RG16F, gl.RG, gl.HALF_FLOAT, sw, sh, gl.NEAREST)
      : this._mkTex2D(gl.RG8, gl.RG, gl.UNSIGNED_BYTE, sw, sh, gl.NEAREST);
    const fbo = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    this._shadowFbo = { fbo, tex };
  }

  unregisterAsset(assetId) {
    const prev = this._uploadedAssets.get(assetId);
    if (prev) {
      const gl = this.gl;
      for (const up of prev.parts || []) {
        if (up.gridTex) gl.deleteTexture(up.gridTex);
        if (up.skinTex0) gl.deleteTexture(up.skinTex0);
        if (up.skinTex1) gl.deleteTexture(up.skinTex1);
      }
      this._uploadedAssets.delete(assetId);
    }
    if (this.atlasLRU) {
      this.atlasLRU.invalidatePrefix(`imp|${assetId}|`);
    }
    if (this.shadowAtlasLRU) {
      this.shadowAtlasLRU.invalidatePrefix(`shd|${assetId}|`);
    }
  }

  registerAsset(assetId, decodedVsvox) {
    if (this._uploadedAssets.has(assetId)) {
      this.unregisterAsset(assetId);
    }
    const uploaded = uploadVsvoxToWebGL2(this.gl, decodedVsvox);
    this._uploadedAssets.set(assetId, uploaded);
    return uploaded;
  }

  _getPartFrameBounds(part, frameIdx = 0) {
    const [W, D, Z] = part.gridSize;
    const fbs = part.frameBounds;
    if (Array.isArray(fbs) && fbs.length > 0) {
      const fi = Math.max(0, Math.min(fbs.length - 1, frameIdx | 0));
      const b = fbs[fi];
      if (Array.isArray(b) && b.length === 6) return b;
    }
    return [0, 0, 0, W, D, Z];
  }

  _computeSunShadowBounds(uploadedPart, canonicalDz, sunRelYawRad, sunElevRad, frameIdx = 0) {
    const [x0, y0, z0, x1, y1, z1] = this._getPartFrameBounds(uploadedPart.part, frameIdx);
    const [px, py, pz] = uploadedPart.part.pivotXYZ;
    const el = Math.max(28 * DEG2RAD, Math.min(85 * DEG2RAD, sunElevRad));
    const cotEl = Math.cos(el) / Math.sin(el);
    const cY = Math.cos(sunRelYawRad);
    const sY = Math.sin(sunRelYawRad);
    const xs = [x0 - px, x1 - px];
    const ys = [y0 - py, y1 - py];
    const zs = [(z0 - pz) * canonicalDz, (z1 - pz) * canonicalDz];
    let minU = Infinity, maxU = -Infinity, minV = Infinity, maxV = -Infinity;
    for (const lx of xs) {
      for (const ly of ys) {
        const rx = cY * lx - sY * ly;
        const ry = sY * lx + cY * ly;
        for (const lz of zs) {
          const u = rx - lz * cotEl;
          const v = ry;
          if (u < minU) minU = u;
          if (u > maxU) maxU = u;
          if (v < minV) minV = v;
          if (v > maxV) maxV = v;
        }
      }
    }
    minU -= 2.0; maxU += 2.0;
    minV -= 2.0; maxV += 2.0;
    return {
      cellW: Math.max(4, Math.ceil(maxU - minU)),
      cellH: Math.max(4, Math.ceil(maxV - minV)),
      centerOffsetU: 0.5 * (minU + maxU),
      centerOffsetV: 0.5 * (minV + maxV),
    };
  }

  _computeImpostorBounds(uploadedPart, canonicalDz, relYawRad, elevRad, frameIdx = 0) {
    // v1.4.0 tight per-frame AABB -> fits infantry into 32 px tier directly via aInstMeta.yz (ZERO vPivotZ shift!)
    const [x0, y0, z0, x1, y1, z1] = this._getPartFrameBounds(uploadedPart.part, frameIdx);
    const [px, py, pz] = uploadedPart.part.pivotXYZ;
    const sinE = Math.sin(elevRad);
    const cosE = Math.cos(elevRad);
    const cY = Math.cos(relYawRad);
    const sY = Math.sin(relYawRad);
    const xs = [x0 - px, x1 - px];
    const ys = [y0 - py, y1 - py];
    const zs = [(z0 - pz) * canonicalDz, (z1 - pz) * canonicalDz];
    let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
    for (const lx of xs) {
      for (const ly of ys) {
        const rx = cY * lx - sY * ly;
        const ry = sY * lx + cY * ly;
        for (const lz of zs) {
          const sx = rx;
          const sy = -ry * sinE + lz * cosE;
          if (sx < minX) minX = sx;
          if (sx > maxX) maxX = sx;
          if (sy < minY) minY = sy;
          if (sy > maxY) maxY = sy;
        }
      }
    }
    minX = Math.floor(minX) - 1;
    maxX = Math.ceil(maxX) + 1;
    minY = Math.floor(minY) - 1;
    maxY = Math.ceil(maxY) + 1;
    return {
      cellW: Math.max(4, maxX - minX),
      cellH: Math.max(4, maxY - minY),
      centerOffsetX: -minX,
      centerOffsetY: -minY,
    };
  }

  _bakeShadowSlot(uploadedPart, canonicalDz, slot, sunRelYawRad, sunElevRad, bounds, frameIdx = 0) {
    const t0 = performance.now();
    const gl = this.gl;
    const page = this.shadowAtlasLRU.pages[slot.pageId].gpuHandle;
    const [W, D, Z] = uploadedPart.part.gridSize;
    const cellW = slot.cellW;
    const cellH = slot.cellH;
    slot.shdOffsetU = bounds.centerOffsetU;
    slot.shdOffsetV = bounds.centerOffsetV;

    gl.bindFramebuffer(gl.FRAMEBUFFER, page.fbo);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0]);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.BLEND);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(slot.outerX, slot.outerY, slot.outerSize, slot.outerSize);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.disable(gl.SCISSOR_TEST);

    gl.viewport(slot.x, slot.y, cellW, cellH);
    const prog = this._programs.bakeShadow;
    gl.useProgram(prog);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_3D, uploadedPart.gridTex);
    gl.uniform1i(gl.getUniformLocation(prog, "uGrid3D"), 0);
    gl.uniform1i(gl.getUniformLocation(prog, "uGridMode"), uploadedPart.gridMode);
    gl.uniform3i(gl.getUniformLocation(prog, "uGridDims"), W, D, Z);
    gl.uniform3fv(gl.getUniformLocation(prog, "uPivotGrid"), uploadedPart.part.pivotXYZ);
    gl.uniform1f(gl.getUniformLocation(prog, "uCanonicalDz"), canonicalDz);
    gl.uniform2f(gl.getUniformLocation(prog, "uCellSize"), cellW, cellH);
    gl.uniform2f(
      gl.getUniformLocation(prog, "uCellCenterPx"),
      cellW * 0.5 - bounds.centerOffsetU,
      cellH * 0.5 - bounds.centerOffsetV
    );
    gl.uniform1f(gl.getUniformLocation(prog, "uSunRelYawRad"), sunRelYawRad);
    gl.uniform1f(gl.getUniformLocation(prog, "uSunElevRad"), sunElevRad);
    gl.uniform1i(gl.getUniformLocation(prog, "uFrameZOffset"), (frameIdx | 0) * Z);

    gl.bindVertexArray(this._vaos.bake);
    gl.drawArrays(gl.TRIANGLES, 0, 6);
    gl.bindVertexArray(null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);

    const ms = performance.now() - t0;
    this.shadowAtlasLRU.recordBakeDuration(ms);
  }

  _bakeImpostorSlot(uploadedPart, canonicalDz, slot, relYawRad, elevRad, bounds = null, frameIdx = 0) {
    const t0 = performance.now();
    const gl = this.gl;
    const page = this.atlasLRU.pages[slot.pageId].gpuHandle;
    const [W, D, Z] = uploadedPart.part.gridSize;
    const b = bounds || this._computeImpostorBounds(uploadedPart, canonicalDz, relYawRad, elevRad, frameIdx);
    const cellW = slot.cellW;
    const cellH = slot.cellH;
    const zMinLocal = -uploadedPart.part.pivotXYZ[2] * canonicalDz;

    gl.bindFramebuffer(gl.FRAMEBUFFER, page.fbo);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
    gl.disable(gl.DEPTH_TEST);
    gl.disable(gl.BLEND);
    gl.enable(gl.SCISSOR_TEST);
    gl.scissor(slot.outerX, slot.outerY, slot.outerSize, slot.outerSize);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.disable(gl.SCISSOR_TEST);

    gl.viewport(slot.x, slot.y, cellW, cellH);
    const prog = this._programs.bakeImpostor;
    gl.useProgram(prog);

    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_3D, uploadedPart.gridTex);
    gl.uniform1i(gl.getUniformLocation(prog, "uGrid3D"), 0);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, uploadedPart.skinTex0);
    gl.uniform1i(gl.getUniformLocation(prog, "uSkinTex0"), 1);
    gl.activeTexture(gl.TEXTURE2);
    gl.bindTexture(gl.TEXTURE_2D, uploadedPart.skinTex1);
    gl.uniform1i(gl.getUniformLocation(prog, "uSkinTex1"), 2);

    gl.uniform1i(gl.getUniformLocation(prog, "uGridMode"), uploadedPart.gridMode);
    gl.uniform3i(gl.getUniformLocation(prog, "uGridDims"), W, D, Z);
    gl.uniform3fv(gl.getUniformLocation(prog, "uPivotGrid"), uploadedPart.part.pivotXYZ);
    gl.uniform1f(gl.getUniformLocation(prog, "uCanonicalDz"), canonicalDz);
    gl.uniform1f(gl.getUniformLocation(prog, "uZMinLocal"), zMinLocal);
    gl.uniform2f(gl.getUniformLocation(prog, "uCellSize"), cellW, cellH);
    gl.uniform2f(gl.getUniformLocation(prog, "uCellCenterPx"), b.centerOffsetX, b.centerOffsetY);
    gl.uniform1f(gl.getUniformLocation(prog, "uRelYawRad"), relYawRad);
    gl.uniform1f(gl.getUniformLocation(prog, "uElevRad"), elevRad);
    gl.uniform1i(gl.getUniformLocation(prog, "uFrameZOffset"), (frameIdx | 0) * Z);

    gl.bindVertexArray(this._vaos.bake);
    gl.drawArrays(gl.TRIANGLES, 0, 6);
    gl.bindVertexArray(null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);

    slot.zMinPhys = zMinLocal;
    slot.centerOffsetX = b.centerOffsetX;
    slot.centerOffsetY = b.centerOffsetY;
    const dur = performance.now() - t0;
    this.atlasLRU.recordBakeDuration(dur);
    this.telemetry.bakesThisFrame += 1;
    this.telemetry.bakeMsThisFrame += dur;
  }

  _setSharedLightingUniforms(prog, state) {
    const gl = this.gl;
    gl.uniform3fv(gl.getUniformLocation(prog, "uCamCenter"), state.camCenter);
    gl.uniform3fv(gl.getUniformLocation(prog, "uCamRight"), state.camRight);
    gl.uniform3fv(gl.getUniformLocation(prog, "uCamToCam"), state.camToCam);
    gl.uniform2fv(gl.getUniformLocation(prog, "uDepthRange"), state.depthRange);
    gl.uniform1f(gl.getUniformLocation(prog, "uCamYawRad"), state.camYawRad);
    gl.uniform1f(gl.getUniformLocation(prog, "uElevRad"), state.elevRad);
    gl.uniform3fv(gl.getUniformLocation(prog, "uSunDirVR"), state.sunDirVR);
    gl.uniform3fv(gl.getUniformLocation(prog, "uSunColor"), state.sunColor);
    gl.uniform3fv(gl.getUniformLocation(prog, "uAmbientColor"), state.ambientColor);
    gl.uniform1f(gl.getUniformLocation(prog, "uShadowStrength"), state.shadowStrength);
    gl.uniform1f(gl.getUniformLocation(prog, "uZShadowMax"), this.zShadowMax);
    gl.uniform2fv(gl.getUniformLocation(prog, "uKThrowWorld"), state.shadowLayout.kThrowWorld);
    gl.uniform4fv(gl.getUniformLocation(prog, "uShadowUvXform"), state.shadowLayout.uvXform);
    gl.uniform4fv(gl.getUniformLocation(prog, "uMaterialLut"), state.materialLut);
    gl.uniform1i(gl.getUniformLocation(prog, "uPointLightCount"), state.pointLightCount);
    if (state.pointLightCount > 0) {
      gl.uniform4fv(gl.getUniformLocation(prog, "uPointLightPosRad"), state.pointLightPosRad);
      gl.uniform4fv(gl.getUniformLocation(prog, "uPointLightColInt"), state.pointLightColInt);
    }
    gl.uniform1i(gl.getUniformLocation(prog, "uUseOklabLut"), state.useOklabLut ? 1 : 0);
    gl.uniform1i(gl.getUniformLocation(prog, "uDebugTintMode"), state.debugTintMode | 0);
    gl.uniform1f(gl.getUniformLocation(prog, "uHueShiftStrength"), Number(state.hueShiftStrength ?? 0.0));
  }

  /**
   * Release all GPU resources and detach context lifecycle listeners (idempotent).
   */
  dispose() {
    if (this._disposed) return;
    this._disposed = true;
    this.ready = false;
    if (this.canvas && typeof this.canvas.removeEventListener === "function") {
      this.canvas.removeEventListener("webglcontextlost", this._onContextLost);
      this.canvas.removeEventListener("webglcontextrestored", this._onContextRestored);
    }
    const gl = this.gl;
    const canDelete = Boolean(gl && (typeof gl.isContextLost !== "function" || !gl.isContextLost()));
    if (canDelete) {
      for (const assetId of Array.from(this._uploadedAssets.keys())) {
        this.unregisterAsset(assetId);
      }
      if (this.atlasLRU) {
        for (const page of this.atlasLRU.pages || []) {
          this._destroyImpostorAtlasPage(page.gpuHandle);
          page.gpuHandle = null;
        }
        this.atlasLRU.pages = [];
        if (this.atlasLRU._byKey && typeof this.atlasLRU._byKey.clear === "function") this.atlasLRU._byKey.clear();
      }
      if (this.shadowAtlasLRU) {
        for (const page of this.shadowAtlasLRU.pages || []) {
          this._destroyShadowAtlasPage(page.gpuHandle);
          page.gpuHandle = null;
        }
        this.shadowAtlasLRU.pages = [];
        if (this.shadowAtlasLRU._byKey && typeof this.shadowAtlasLRU._byKey.clear === "function") this.shadowAtlasLRU._byKey.clear();
      }
      if (this._artFbo) {
        gl.deleteFramebuffer(this._artFbo.fbo);
        gl.deleteTexture(this._artFbo.colorTex);
        gl.deleteTexture(this._artFbo.emissiveTex);
        gl.deleteTexture(this._artFbo.entityIdTex);
        gl.deleteTexture(this._artFbo.depthTex);
      }
      if (this._outlineFbo) {
        gl.deleteFramebuffer(this._outlineFbo.fbo);
        gl.deleteTexture(this._outlineFbo.tex);
      }
      if (this._shadowFbo) {
        gl.deleteFramebuffer(this._shadowFbo.fbo);
        gl.deleteTexture(this._shadowFbo.tex);
      }
      for (const b of this._bloomFbos || []) {
        gl.deleteFramebuffer(b.fbo);
        gl.deleteTexture(b.tex);
      }
      if (this._oklabTex) gl.deleteTexture(this._oklabTex);
      for (const vao of Object.values(this._vaos || {})) {
        if (vao) gl.deleteVertexArray(vao);
      }
      for (const buf of Object.values(this._buffers || {})) {
        if (buf) gl.deleteBuffer(buf);
      }
      for (const prog of Object.values(this._programs || {})) {
        if (prog) gl.deleteProgram(prog);
      }
    }
    this._uploadedAssets.clear();
    this._artFbo = null;
    this._outlineFbo = null;
    this._shadowFbo = null;
    this._bloomFbos = [];
    this._oklabTex = null;
    this._vaos = {};
    this._buffers = {};
    this._programs = {};
    if (this.handback && typeof this.handback.clear === "function") this.handback.clear();
    if (this.iconMelt && typeof this.iconMelt.reset === "function") this.iconMelt.reset();
    this.gl = null;
  }

  /**
   * Render a complete frame of mixed entities (`Path B` Dual-Mode GPU Pipeline).
   *
   * @param {object} scene `{ entities, camera, lighting, options, dtSec }`
   */
  renderFrame(scene) {
    if (this._disposed || !this.ready || !this.gl || this._contextLost || (typeof this.gl.isContextLost === "function" && this.gl.isContextLost())) {
      return this.telemetry;
    }
    const gl = this.gl;
    const cam = scene.camera || {};
    const lighting = scene.lighting || {};
    const opts = scene.options || {};
    const dtSec = Number(scene.dtSec ?? 0.016);

    const dispW = this.canvas.width;
    const dispH = this.canvas.height;
    const pixelScale = Math.max(1, Math.min(6, Math.round(Number(cam.pixelScale ?? 2))));
    const presenterMode = resolvePresenterModeInt(opts.presenterMode ?? 0);
    const crtStrength = Number.isFinite(Number(opts.crtStrength)) ? Math.max(0, Math.min(0.5, Number(opts.crtStrength))) : 0.22;
    let artW;
    let artH;
    if (Array.isArray(opts.artSize) && opts.artSize.length >= 2 && Number(opts.artSize[0]) > 0 && Number(opts.artSize[1]) > 0) {
      artW = Math.max(1, Math.floor(Number(opts.artSize[0])));
      artH = Math.max(1, Math.floor(Number(opts.artSize[1])));
    } else if (presenterMode === 2) {
      artW = Math.max(1, Math.floor(dispW / pixelScale));
      artH = Math.max(1, Math.floor(dispH / pixelScale));
    } else {
      artW = Math.max(32, Math.ceil(dispW / pixelScale));
      artH = Math.max(32, Math.ceil(dispH / pixelScale));
    }
    this._ensureArtBuffers(artW, artH);

    const camYawRad = Number(cam.yawRad ?? 0);
    const elevRad = Math.max(0.26, Math.min(1.48, Number(cam.elevRad ?? (42.8 * Math.PI) / 180)));
    const elevDeg = (elevRad * 180) / Math.PI;
    const camCenterX = Number(cam.centerX ?? 0);
    const camCenterY = Number(cam.centerY ?? 0);

    // Detect active camera turn
    if (this._prevCamYaw !== null && Math.abs(camYawRad - this._prevCamYaw) > 1e-4) {
      this._camTurnCooldown = 0.05;
    } else {
      this._camTurnCooldown = Math.max(0, this._camTurnCooldown - dtSec);
    }
    this._prevCamYaw = camYawRad;
    const camTurning = Boolean(cam.isTurning || this._camTurnCooldown > 0);

    // Camera orthonormal basis (matching VoxelStack Studio +X right, +Y front, +Z up)
    const cosY = Math.cos(camYawRad), sinY = Math.sin(camYawRad);
    const sinE = Math.sin(elevRad), cosE = Math.cos(elevRad);
    const camRight = [cosY, -sinY, 0];
    const camUp = [-sinY * sinE, -cosY * sinE, cosE];
    const camToCam = [sinY * cosE, cosY * cosE, sinE];
    const camCenter = [camCenterX, camCenterY, 0];
    const depthRange = [-1024.0, 1024.0];

    // View-Relative Sun vector rotated ONCE per frame on CPU (Fix 3!)
    const sunAzDeg = Number(lighting.sunAzDeg ?? 45);
    const sunElevDeg = Number(lighting.sunElevDeg ?? 55);
    const sunAzRad = (sunAzDeg * Math.PI) / 180;
    const sunElRad = (sunElevDeg * Math.PI) / 180;
    const lxW = Math.cos(sunElRad) * Math.cos(sunAzRad);
    const lyW = Math.cos(sunElRad) * Math.sin(sunAzRad);
    const lzW = Math.sin(sunElRad);
    const sunDirVR = [
      lxW * cosY - lyW * sinY,
      lxW * sinY + lyW * cosY,
      lzW,
    ];

    const shadowLayout = computeAsymmetricShadowLayout({
      artW,
      artH,
      camYawRad,
      elevRad,
      sunAzDeg,
      sunElevDeg,
      zStructMax: Number(opts.zStructMax ?? 80),
      zAirMax: Number(opts.zAirMax ?? 160),
    });

    // Reset per-frame telemetry & budgets
    this.atlasLRU.beginFrame();
    this.shadowAtlasLRU.beginFrame();
    const camZoom = Math.max(0.1, Number(cam.zoom ?? 1.0));
    const meltSt = opts.enableIconMelt === false
      ? { inStrategic: false, meltRaw: 0, meltU: 0, suppressBakes: false, skipModels: false }
      : this.iconMelt.step(camZoom, dtSec);
    const suppressNewBakes = meltSt.suppressBakes;
    const skipModels = meltSt.skipModels;
    const iconMeltU = meltSt.meltU;
    const modelScaleMul = iconMeltU > 0.001 ? (1.0 - 0.28 * iconMeltU) : 1.0;

    if (!skipModels) {
      this._ensureShadowFbo(shadowLayout.shadowW, shadowLayout.shadowH);
    } else if (!this._shadowFbo) {
      this._ensureShadowFbo(8, 8);
    }

    const tel = this.telemetry;
    tel.drawCallsTotal = 0; tel.drawCallsImpostor = 0; tel.drawCallsRayMarch = 0;
    tel.drawCallsShadow = 0; tel.drawCallsIcons = 0; tel.drawCallsPost = 0;
    tel.partsVisible = 0; tel.partsImpostor = 0; tel.partsRayMarch = 0; tel.partsHandbackSlew = 0;
    tel.iconsVisible = 0; tel.iconMeltU = iconMeltU; tel.inStrategicZoom = meltSt.inStrategic;
    tel.partsCulledStage1 = 0; tel.partsCulledStage2 = 0;
    tel.bakesThisFrame = 0; tel.bakeMsThisFrame = 0;
    tel.artRes = [artW, artH]; tel.shadowRes = [shadowLayout.shadowW, shadowLayout.shadowH];

    // Collect instanced buckets
    const impostorByPage = new Map(); // pageId -> float[]
    const rayMarchByPartKey = new Map(); // `${assetId}|${partIdx}` -> { uploaded, part, canonicalDz, insts: float[] }
    const shadowQuads = []; // float[]
    const iconQuads = []; // float[] (12 floats/icon -> 1 instanced draw call!)
    const pointLightPosRad = new Float32Array(32 * 4);
    const pointLightColInt = new Float32Array(32 * 4);
    let pointLightCount = 0;
    if (Array.isArray(lighting.pointLights)) {
      for (const pl of lighting.pointLights) {
        if (!pl || pointLightCount >= 32) break;
        const dx = (Number(pl.x) || 0) - (pl.viewRelative ? 0 : camCenterX), dy = (Number(pl.y) || 0) - (pl.viewRelative ? 0 : camCenterY);
        const rx = pl.viewRelative ? dx : (cosY * dx - sinY * dy), ry = pl.viewRelative ? dy : (sinY * dx + cosY * dy);
        pointLightPosRad.set([rx, ry, Number(pl.z) || 0, Math.max(1, Number(pl.radius) || 120)], pointLightCount * 4);
        pointLightColInt.set([Number(pl.r ?? 1), Number(pl.g ?? 1), Number(pl.b ?? 1), Number(pl.intensity ?? 1)], pointLightCount * 4);
        pointLightCount++;
      }
    }
    let activeMatLut = null;
    let easeSum = 0, easeCount = 0;

    const entities = scene.entities || [];
    const viewHalfW = artW * 0.5;
    const viewHalfH = artH * 0.5;
    const viewModeInt = resolveViewModeInt(opts.viewMode);
    const stackGap = Math.max(0, Math.min(0.75, Number(opts.stackGap ?? 0.38)));
    const wipeOffset = Number.isFinite(Number(opts.wipeOffset)) ? Number(opts.wipeOffset) : 0.0;
    const depthBuckets = Boolean(opts.depthBuckets);
    const depthSlots = depthBuckets ? Math.max(2, Math.min(256, Math.round(Number(opts.depthSlots ?? 64)) || 64)) : 1;
    const forceRayMarch = Boolean(opts.forceRayMarch) || viewModeInt !== 0;

    for (let ei = 0; ei < entities.length; ei++) {
      const ent = entities[ei];
      const upAsset = this._uploadedAssets.get(ent.assetId);
      if (!upAsset) continue;
      if (!activeMatLut) activeMatLut = upAsset.asset.materialLut;

      const teamRgb = ent.teamRgb || [0.18, 0.77, 0.84];

      // Phase 4A: 9/9 Strategic Icon collection (1 instanced quad per visible entity!)
      if (iconMeltU > 0.001) {
        const icCls = resolveEntityIconClass(ent);
        const baseHalf = (icCls === ICON_CLASS_BUILDING ? 9.5 : 6.0) * (0.68 + 0.32 * iconMeltU);
        const wx = Number(ent.x) || 0, wy = Number(ent.y) || 0, wz = Number(ent.z) || 0;
        const icCull = cullPartTwoStage({
          worldX: wx, worldY: wy, worldZ: wz,
          boundingRadius: baseHalf * 1.4, cellHalfW: baseHalf, cellHalfH: baseHalf,
          camCenterX, camCenterY, camYawRad, camElevRad: elevRad, viewHalfW, viewHalfH,
        });
        if (icCull.visible) {
          const proj = projectWorldPointOrtho([wx, wy, wz + 6.0], { centerX: camCenterX, centerY: camCenterY, yawRad: camYawRad, elevRad });
          const relHeading = (Number(ent.yawRad) || 0) + camYawRad;
          iconQuads.push(
            proj.sx, proj.syUp, baseHalf, baseHalf,
            teamRgb[0], teamRgb[1], teamRgb[2], iconMeltU,
            icCls, relHeading, ent.selected ? 1.0 : 0.0, 0.0
          );
          tel.iconsVisible += 1;
        } else if (skipModels) {
          tel.partsCulledStage1 += 1;
        }
      }

      if (skipModels) continue;

      const entityId = ent.selected
        ? 255
        : (depthBuckets ? computeStableEntityId(ent.id ?? ent.assetId) : ((ei % 254) + 1));
      const hier = resolveHierarchy6DOF(upAsset.asset, ent);
      const useTeam = ent.useTeam ? 1.0 : 0.0;
      const cutawayZ = ent.cutawayZ != null ? Number(ent.cutawayZ) : -1;
      const restackSpacing = ent.restackSpacing != null ? Number(ent.restackSpacing) : 1.0;

      // Collect View-Relative Socket Point Lights (up to 32)
      if (opts.socketLights !== false) {
        for (let si = 0; si < hier.sockets.length && pointLightCount < 32; si++) {
          const sw = hier.sockets[si];
          const isLight = sw.socket.kind === "light" || (sw.socket.kind === "muzzle" && ent.muzzleFlash > 0.05);
          if (!isLight) continue;
          const relX = sw.worldPos[0] - camCenterX;
          const relY = sw.worldPos[1] - camCenterY;
          const vrX = relX * cosY - relY * sinY;
          const vrY = relX * sinY + relY * cosY;
          const off = pointLightCount * 4;
          pointLightPosRad[off] = vrX;
          pointLightPosRad[off + 1] = vrY;
          pointLightPosRad[off + 2] = sw.worldPos[2];
          pointLightPosRad[off + 3] = sw.socket.kind === "muzzle" ? 54.0 : 42.0;
          pointLightColInt[off] = sw.socket.colorRgb[0];
          pointLightColInt[off + 1] = sw.socket.colorRgb[1];
          pointLightColInt[off + 2] = sw.socket.colorRgb[2];
          pointLightColInt[off + 3] = sw.socket.kind === "muzzle" ? (1.4 * ent.muzzleFlash) : 0.85;
          pointLightCount++;
        }
      }

      for (let pi = 0; pi < hier.parts.length; pi++) {
        const node = hier.parts[pi];
        const upPart = upAsset.parts[pi];
        const [W, D, Z] = upPart.part.gridSize;
        const canDz = upAsset.asset.canonicalDz;
        const sc = node.scale * modelScaleMul;
        const cellW = Math.ceil((Math.hypot(W, D) + 4) * sc);
        const cellH = Math.ceil((Math.hypot(W, D) * sinE + Z * canDz * cosE + 6) * sc);

        // Shadow Pass sunward frustum culling (independent of main viewport culling!)
        const shdCull = cullPartTwoStage({
          worldX: node.worldPos[0],
          worldY: node.worldPos[1],
          worldZ: node.worldPos[2],
          boundingRadius: upPart.boundingRadius * sc,
          cellHalfW: cellW * 0.5,
          cellHalfH: cellH * 0.5,
          camCenterX,
          camCenterY,
          camYawRad,
          camElevRad: elevRad,
          viewHalfW,
          viewHalfH,
          expandLeft: shadowLayout.cullExpand.left,
          expandRight: shadowLayout.cullExpand.right,
          expandTop: shadowLayout.cullExpand.top,
          expandBottom: shadowLayout.cullExpand.bottom,
        });

        if (shdCull.visible && opts.shadows !== false) {
          const isElevated = Boolean(ent.casterLayer === 1 || upPart.part.casterLayerDefault === 1 || node.worldPos[2] > 16.0);
          // Gate 3.3: G = 0 for grounded units/buildings (zero Acne!), G = altitude / Z_shadow_max for aircraft!
          const altNorm = isElevated ? Math.max(1 / 255, Math.min(1.0, (node.worldPos[2] + 2.0) / this.zShadowMax)) : 0.0;
          const sunAzRad = sunAzDeg * DEG2RAD;
          const sunElRad = Math.max(28, Math.min(85, sunElevDeg)) * DEG2RAD;
          const sunRelYaw = node.worldYawRad - sunAzRad;
          const isAnimPart = (upPart.part.frameCount || 1) > 1;
          const shdFacings = isAnimPart ? 16 : (ent.isStaticBuilding ? 96 : 48);
          const qShd = quantizeFacingRad(sunRelYaw, shdFacings);
          const shdKey = BucketedAtlasLRU.makeShadowKey(ent.assetId, upPart.part.id, qShd.idx, sunElevDeg, node.shadowFrameIdx || 0);

          let shdSlot = this.shadowAtlasLRU._byKey.get(shdKey) || null;
          if (!shdSlot && !suppressNewBakes) {
            const bounds = this._computeSunShadowBounds(upPart, canDz, qShd.snappedRad, sunElRad, node.shadowFrameIdx || 0);
            const acqS = this.shadowAtlasLRU.acquire(shdKey, bounds.cellW, bounds.cellH);
            if (acqS.status === "bake_now") {
              this._bakeShadowSlot(upPart, canDz, acqS.slot, qShd.snappedRad, sunElRad, bounds, node.shadowFrameIdx || 0);
              shdSlot = acqS.slot;
            } else if (acqS.status === "hit") {
              shdSlot = acqS.slot;
            }
          } else if (shdSlot) {
            this.shadowAtlasLRU.acquire(shdKey, shdSlot.cellW, shdSlot.cellH);
          }

          if (shdSlot) {
            // Exact Sun-Dropped Surface-Voxel Shadow Silhouette (0% invalidation on camera turn!)
            const gProjX = node.worldPos[0] + node.worldPos[2] * shadowLayout.kThrowWorld[0];
            const gProjY = node.worldPos[1] + node.worldPos[2] * shadowLayout.kThrowWorld[1];
            const cSun = Math.cos(sunAzRad);
            const sSun = Math.sin(sunAzRad);
            const offU = (shdSlot.shdOffsetU || 0) * sc;
            const offV = (shdSlot.shdOffsetV || 0) * sc;
            const wCenterX = gProjX + cSun * offU - sSun * offV;
            const wCenterY = gProjY + sSun * offU + cSun * offV;
            const gScr = projectWorldPointOrtho([wCenterX, wCenterY, 0], { centerX: camCenterX, centerY: camCenterY, yawRad: camYawRad, elevRad });
            const invP = 1.0 / ATLAS_PAGE_SIZE;
            const sunCamYaw = sunAzRad + camYawRad;
            shadowQuads.push(
              gScr.sx, gScr.syUp, shdSlot.cellW * 0.5 * sc, shdSlot.cellH * 0.5 * sc,
              shdSlot.x * invP, shdSlot.y * invP, shdSlot.cellW * invP, shdSlot.cellH * invP,
              altNorm, sunCamYaw, 0, 0
            );
          } else {
            // Budget-deferred frame fallback ellipse
            const midZ = node.worldPos[2] + (Z * canDz * 0.5) * sc;
            const gProjX = node.worldPos[0] + midZ * shadowLayout.kThrowWorld[0];
            const gProjY = node.worldPos[1] + midZ * shadowLayout.kThrowWorld[1];
            const gScr = projectWorldPointOrtho([gProjX, gProjY, 0], { centerX: camCenterX, centerY: camCenterY, yawRad: camYawRad, elevRad });
            const rX = Math.max(4, Math.hypot(W, D) * 0.44 * sc);
            const rY = Math.max(3, rX * sinE);
            shadowQuads.push(
              gScr.sx, gScr.syUp, rX, rY,
              0, 0, -1, 0,
              altNorm, 0, 0, 0
            );
          }
        }

        // Main Pass Mandatory Two-Stage Frustum Culling BEFORE LRU lookup!
        const cull = cullPartTwoStage({
          worldX: node.worldPos[0],
          worldY: node.worldPos[1],
          worldZ: node.worldPos[2],
          boundingRadius: upPart.boundingRadius * sc,
          cellHalfW: cellW * 0.5,
          cellHalfH: cellH * 0.5,
          camCenterX,
          camCenterY,
          camYawRad,
          camElevRad: elevRad,
          viewHalfW,
          viewHalfH,
        });
        if (!cull.visible) {
          if (cull.stageCulled === 1) tel.partsCulledStage1 += 1;
          else tel.partsCulledStage2 += 1;
          continue;
        }
        tel.partsVisible += 1;

        // View-Relative facing quantization (0% Atlas invalidation on camera turn!)
        const isStatic = Boolean(ent.isStaticBuilding);
        const isAnimPart = (upPart.part.frameCount || 1) > 1;
        const pFrameIdx = node.frameIdx || 0;
        const nFacings = resolveFacingCount(Math.hypot(W, D) * 0.5 * sc, isStatic, Boolean(opts.adaptiveFacings), isAnimPart);
        const relYawRad = node.worldYawRad + camYawRad;
        const qf = quantizeFacingRad(relYawRad, nFacings);
        const snappedWorldYawRad = qf.snappedRad - camYawRad;
        const impKey = BucketedAtlasLRU.makeImpostorKey(ent.assetId, upPart.part.id, qf.idx, elevDeg, pFrameIdx);

        const cutawayActive = cutawayZ >= 0 && cutawayZ < Z;
        const restackActive = restackSpacing < 0.999;

        // Only bake when camera is NOT actively turning and part is flat (avoid Atlas Thrashing!)
        let slot = null;
        if (!forceRayMarch && !camTurning && !cutawayActive && !restackActive &&
            Math.max(Math.abs(node.worldPitchRad), Math.abs(node.worldRollRad)) <= 0.35 * DEG2RAD) {
          const existingSlot = this.atlasLRU._byKey.get(impKey) || null;
          if (existingSlot) {
            slot = this.atlasLRU.acquire(impKey, existingSlot.cellW, existingSlot.cellH).slot;
          } else if (!suppressNewBakes) {
            const impBounds = this._computeImpostorBounds(upPart, canDz, qf.snappedRad, elevRad, pFrameIdx);
            const acq = this.atlasLRU.acquire(impKey, impBounds.cellW, impBounds.cellH);
            if (acq.status === "hit") {
              slot = acq.slot;
            } else if (acq.status === "bake_now") {
              this._bakeImpostorSlot(upPart, canDz, acq.slot, qf.snappedRad, elevRad, impBounds, pFrameIdx);
              slot = acq.slot;
            }
          }
        }

        const instKey = `${ent.id ?? ei}|${upPart.part.id}`;
        const stableSlot = depthBuckets
          ? computeStableDepthSlot(ent.id ?? ent.assetId, upPart.part.id, depthSlots)
          : 0;
        const hb = this.handback.step(instKey, {
          dtSec,
          camTurning: forceRayMarch || camTurning,
          worldYawRad: node.worldYawRad,
          worldPitchRad: node.worldPitchRad,
          worldRollRad: node.worldRollRad,
          cutawayActive,
          restackActive,
          cellResident: slot !== null,
          snappedWorldYawRad,
        });
        easeSum += hb.ease;
        easeCount += 1;

        if (hb.mode === PART_MODE_IMPOSTOR && slot !== null) {
          tel.partsImpostor += 1;
          const proj = projectWorldPointOrtho(node.worldPos, { centerX: camCenterX, centerY: camCenterY, yawRad: camYawRad, elevRad });
          let arr = impostorByPage.get(slot.pageId);
          if (!arr) { arr = []; impostorByPage.set(slot.pageId, arr); }
          const invP = 1.0 / ATLAS_PAGE_SIZE;
          arr.push(
            proj.sx, proj.syUp, slot.cellW * sc, slot.cellH * sc,
            slot.x * invP, slot.y * invP, slot.cellW * invP, slot.cellH * invP,
            node.worldPos[0], node.worldPos[1], node.worldPos[2], slot.zMinPhys * sc,
            teamRgb[0], teamRgb[1], teamRgb[2], useTeam,
            entityId, slot.centerOffsetX * sc, slot.centerOffsetY * sc, stableSlot
          );
        } else {
          if (hb.mode === PART_MODE_HANDBACK_SLEW) tel.partsHandbackSlew += 1;
          else tel.partsRayMarch += 1;
          // Group by unique Part Template for Instanced OBB Ray-Marching (Fix 6!)
          const bucketKey = `${ent.assetId}|${pi}`;
          let bucket = rayMarchByPartKey.get(bucketKey);
          if (!bucket) {
            bucket = { upPart, canonicalDz: canDz, insts: [] };
            rayMarchByPartKey.set(bucketKey, bucket);
          }
          bucket.insts.push(
            node.worldPos[0], node.worldPos[1], node.worldPos[2], sc,
            hb.renderQuat[0], hb.renderQuat[1], hb.renderQuat[2], hb.renderQuat[3],
            entityId + stableSlot * 256.0, cutawayActive ? cutawayZ : -1, restackSpacing, (pFrameIdx | 0) + Math.min(0.999, Math.max(0.0, hb.ease)),
            teamRgb[0], teamRgb[1], teamRgb[2], useTeam
          );
        }
      }
    }
    tel.avgEase = easeCount > 0 ? easeSum / easeCount : 0;

    const materialLut = activeMatLut || new Float32Array(64);
    const frameLightState = {
      camCenter,
      camRight,
      camToCam,
      depthRange,
      camYawRad,
      elevRad,
      sunDirVR,
      sunColor: lighting.sunColor || [1.0, 0.96, 0.88],
      ambientColor: lighting.ambientColor || [0.34, 0.37, 0.44],
      shadowStrength: (opts.shadows === false || skipModels) ? 0.0 : Number(lighting.shadowStrength ?? 0.58) * (1.0 - iconMeltU),
      shadowLayout,
      materialLut,
      pointLightCount,
      pointLightPosRad,
      pointLightColInt,
      useOklabLut: Boolean(opts.paletteLock && this._oklabKey),
      debugTintMode: opts.debugTint ? 1 : 0,
      hueShiftStrength: Math.max(0, Math.min(1, Number(lighting.hueShiftStrength ?? 0.0))),
    };

    // --- PASS 1: Unified RG8 (or dual-guarded RG16F) Max-Height Shadow Mask ---
    if (!skipModels) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, this._shadowFbo.fbo);
      gl.viewport(0, 0, shadowLayout.shadowW, shadowLayout.shadowH);
      gl.disable(gl.DEPTH_TEST);
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT);
      if (shadowQuads.length > 0 && frameLightState.shadowStrength > 0.001) {
        gl.enable(gl.BLEND);
        gl.blendEquation(gl.MAX);
        gl.blendFunc(gl.ONE, gl.ONE);
        const sp = this._programs.shadowQuad;
        gl.useProgram(sp);
        gl.activeTexture(gl.TEXTURE0);
        if (this.shadowAtlasLRU.pages.length > 0) {
          gl.bindTexture(gl.TEXTURE_2D, this.shadowAtlasLRU.pages[0].gpuHandle.tex);
        }
        gl.uniform1i(gl.getUniformLocation(sp, "uShadowAtlas"), 0);
        gl.uniform4fv(gl.getUniformLocation(sp, "uShadowUvXform"), shadowLayout.uvXform);
        gl.uniform1f(gl.getUniformLocation(sp, "uElevRad"), elevRad);
        gl.bindBuffer(gl.ARRAY_BUFFER, this._buffers.shdInstVbo);
        gl.bufferSubData(gl.ARRAY_BUFFER, 0, new Float32Array(shadowQuads));
        gl.bindVertexArray(this._vaos.shadow);
        gl.drawArraysInstanced(gl.TRIANGLES, 0, 6, shadowQuads.length / 12);
        gl.bindVertexArray(null);
        gl.disable(gl.BLEND);
        tel.drawCallsShadow += 1;
      }
    }

    // --- PASS 2: Low-Res 1:1 Art-Pixel Scene FBO (Ground + Instanced Impostors + Instanced OBB Ray-March) ---
    gl.bindFramebuffer(gl.FRAMEBUFFER, this._artFbo.fbo);
    gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1, gl.COLOR_ATTACHMENT2]);
    gl.viewport(0, 0, artW, artH);
    gl.disable(gl.BLEND); // Mandatory in WebGL2 with R8UI MRT!
    gl.enable(gl.DEPTH_TEST);
    gl.depthFunc(gl.LESS);
    gl.depthMask(true);
    gl.clearBufferfv(gl.COLOR, 0, [0.11, 0.125, 0.15, 1.0]);
    gl.clearBufferfv(gl.COLOR, 1, [0, 0, 0, 0]);
    gl.clearBufferuiv(gl.COLOR, 2, [0, 0, 0, 0]);
    gl.clearBufferfv(gl.DEPTH, 0, [1.0]);

    // 2A. Ground pass (writes EntityID = 0, applies RG8 shadow coverage R > 0.5)
    {
      const gp = this._programs.ground;
      gl.useProgram(gp);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this._shadowFbo.tex);
      gl.uniform1i(gl.getUniformLocation(gp, "uShadowMask"), 0);
      gl.uniform2f(gl.getUniformLocation(gp, "uArtSize"), artW, artH);
      gl.uniform3fv(gl.getUniformLocation(gp, "uCamCenter"), camCenter);
      gl.uniform1f(gl.getUniformLocation(gp, "uCamYawRad"), camYawRad);
      gl.uniform1f(gl.getUniformLocation(gp, "uElevRad"), elevRad);
      gl.uniform4fv(gl.getUniformLocation(gp, "uShadowUvXform"), shadowLayout.uvXform);
      gl.uniform1f(gl.getUniformLocation(gp, "uShadowStrength"), frameLightState.shadowStrength);
      gl.uniform1i(gl.getUniformLocation(gp, "uGroundTheme"), Number(opts.groundTheme ?? 0));
      gl.uniform3fv(gl.getUniformLocation(gp, "uAmbientColor"), frameLightState.ambientColor);
      gl.uniform3fv(gl.getUniformLocation(gp, "uSunColor"), frameLightState.sunColor);
      gl.uniform1i(gl.getUniformLocation(gp, "uPointLightCount"), pointLightCount);
      if (pointLightCount > 0) {
        gl.uniform4fv(gl.getUniformLocation(gp, "uPointLightPosRad"), pointLightPosRad);
        gl.uniform4fv(gl.getUniformLocation(gp, "uPointLightColInt"), pointLightColInt);
      }
      gl.bindVertexArray(this._vaos.empty);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      tel.drawCallsPost += 1;
    }

    // 2B. Instanced Impostors (1 drawArraysInstanced per active 2048² Atlas Page!)
    if (impostorByPage.size > 0) {
      const ip = this._programs.impostor;
      gl.useProgram(ip);
      gl.uniform2f(gl.getUniformLocation(ip, "uArtHalfSize"), viewHalfW, viewHalfH);
      this._setSharedLightingUniforms(ip, frameLightState);
      gl.uniform1i(gl.getUniformLocation(ip, "uDepthSlots"), depthSlots);

      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D, this._shadowFbo.tex);
      gl.uniform1i(gl.getUniformLocation(ip, "uShadowMask"), 2);
      gl.activeTexture(gl.TEXTURE3);
      gl.bindTexture(gl.TEXTURE_3D, this._oklabTex);
      gl.uniform1i(gl.getUniformLocation(ip, "uOklabLut"), 3);

      gl.bindVertexArray(this._vaos.impostor);
      for (const [pageId, dataArr] of impostorByPage.entries()) {
        const pageGpu = this.atlasLRU.pages[pageId].gpuHandle;
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, pageGpu.tex0);
        gl.uniform1i(gl.getUniformLocation(ip, "uAtlasTex0"), 0);
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, pageGpu.tex1);
        gl.uniform1i(gl.getUniformLocation(ip, "uAtlasTex1"), 1);

        gl.bindBuffer(gl.ARRAY_BUFFER, this._buffers.impInstVbo);
        gl.bufferSubData(gl.ARRAY_BUFFER, 0, new Float32Array(dataArr));
        gl.drawArraysInstanced(gl.TRIANGLES, 0, 6, dataArr.length / 20);
        tel.drawCallsImpostor += 1;
      }
      gl.bindVertexArray(null);
    }

    // 2C. Instanced OBB Live Ray-Marching (1 drawArraysInstanced per unique Part Template!)
    if (rayMarchByPartKey.size > 0) {
      const rp = this._programs.liveObb;
      gl.useProgram(rp);
      gl.uniform3fv(gl.getUniformLocation(rp, "uCamUp"), camUp);
      gl.uniform2f(gl.getUniformLocation(rp, "uArtHalfSize"), viewHalfW, viewHalfH);
      gl.uniform2f(gl.getUniformLocation(rp, "uArtSize"), artW, artH);
      this._setSharedLightingUniforms(rp, frameLightState);
      gl.uniform1i(gl.getUniformLocation(rp, "uDepthSlots"), depthSlots);
      gl.uniform1i(gl.getUniformLocation(rp, "uViewMode"), viewModeInt);
      gl.uniform1f(gl.getUniformLocation(rp, "uStackGap"), stackGap);
      gl.uniform1f(gl.getUniformLocation(rp, "uWipeOffset"), wipeOffset);

      gl.activeTexture(gl.TEXTURE3);
      gl.bindTexture(gl.TEXTURE_2D, this._shadowFbo.tex);
      gl.uniform1i(gl.getUniformLocation(rp, "uShadowMask"), 3);
      gl.activeTexture(gl.TEXTURE4);
      gl.bindTexture(gl.TEXTURE_3D, this._oklabTex);
      gl.uniform1i(gl.getUniformLocation(rp, "uOklabLut"), 4);

      gl.bindVertexArray(this._vaos.obb);
      for (const bucket of rayMarchByPartKey.values()) {
        const { upPart, canonicalDz, insts } = bucket;
        const [W, D, Z] = upPart.part.gridSize;
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_3D, upPart.gridTex);
        gl.uniform1i(gl.getUniformLocation(rp, "uGrid3D"), 0);
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, upPart.skinTex0);
        gl.uniform1i(gl.getUniformLocation(rp, "uSkinTex0"), 1);
        gl.activeTexture(gl.TEXTURE2);
        gl.bindTexture(gl.TEXTURE_2D, upPart.skinTex1);
        gl.uniform1i(gl.getUniformLocation(rp, "uSkinTex1"), 2);

        gl.uniform1i(gl.getUniformLocation(rp, "uGridMode"), upPart.gridMode);
        gl.uniform3i(gl.getUniformLocation(rp, "uGridDims"), W, D, Z);
        gl.uniform3fv(gl.getUniformLocation(rp, "uPivotGrid"), upPart.part.pivotXYZ);
        gl.uniform1f(gl.getUniformLocation(rp, "uCanonicalDz"), canonicalDz);
        gl.uniform3fv(gl.getUniformLocation(rp, "uInteriorRgb"), upPart.part.interiorRgb);

        gl.bindBuffer(gl.ARRAY_BUFFER, this._buffers.obbInstVbo);
        gl.bufferSubData(gl.ARRAY_BUFFER, 0, new Float32Array(insts));
        gl.drawArraysInstanced(gl.TRIANGLES, 0, 36, insts.length / 16);
        tel.drawCallsRayMarch += 1;
      }
      gl.bindVertexArray(null);
    }

    // --- PASS 3: 1-DC EntityID + Depth Silhouette Outline inside Low-Res 1:1 RT ---
    gl.disable(gl.DEPTH_TEST);
    gl.bindFramebuffer(gl.FRAMEBUFFER, this._outlineFbo.fbo);
    gl.viewport(0, 0, artW, artH);
    {
      const op = this._programs.outline;
      gl.useProgram(op);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this._artFbo.colorTex);
      gl.uniform1i(gl.getUniformLocation(op, "uSceneColor"), 0);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, this._artFbo.depthTex);
      gl.uniform1i(gl.getUniformLocation(op, "uSceneDepth"), 1);
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D, this._artFbo.entityIdTex);
      gl.uniform1i(gl.getUniformLocation(op, "uEntityIdTex"), 2);
      gl.uniform1i(gl.getUniformLocation(op, "uOutlineMode"), skipModels ? 0 : Number(opts.outlineMode ?? 1));
      gl.uniform4fv(gl.getUniformLocation(op, "uOutlineColor"), opts.outlineColor || [0.043, 0.055, 0.078, 0.92]);
      gl.uniform4fv(gl.getUniformLocation(op, "uSelectOutlineColor"), [0.18, 0.91, 0.42, 1.0]);
      gl.uniform1i(gl.getUniformLocation(op, "uViewMode"), viewModeInt);
      gl.uniform1f(gl.getUniformLocation(op, "uWipeOffset"), wipeOffset);
      gl.uniform2f(gl.getUniformLocation(op, "uArtSize"), artW, artH);
      gl.bindVertexArray(this._vaos.empty);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      tel.drawCallsPost += 1;
    }

    // --- PASS 3B: 9/9 Strategic Zoom Instanced Icons (1 drawArraysInstanced for all units!) ---
    if (iconQuads.length > 0 && this._programs.strategicIcon) {
      gl.enable(gl.BLEND);
      gl.blendEquation(gl.FUNC_ADD);
      gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
      const icp = this._programs.strategicIcon;
      gl.useProgram(icp);
      gl.uniform2f(gl.getUniformLocation(icp, "uArtHalfSize"), viewHalfW, viewHalfH);
      gl.bindBuffer(gl.ARRAY_BUFFER, this._buffers.iconInstVbo);
      gl.bufferSubData(gl.ARRAY_BUFFER, 0, new Float32Array(iconQuads));
      gl.bindVertexArray(this._vaos.strategicIcon);
      gl.drawArraysInstanced(gl.TRIANGLES, 0, 6, iconQuads.length / 12);
      gl.bindVertexArray(null);
      gl.disable(gl.BLEND);
      tel.drawCallsIcons += 1;
    }

    // --- PASS 4: Lightweight Dual-Kawase Emissive Bloom (skipped when models melted to icons!) ---
    const bloomStrength = skipModels ? 0.0 : Number(opts.bloomStrength ?? 0.55);
    let bloomFinalTex = this._artFbo.emissiveTex;
    if (bloomStrength > 0.01 && this._bloomFbos.length >= 3) {
      const kp = this._programs.kawase;
      gl.useProgram(kp);
      gl.bindVertexArray(this._vaos.empty);
      let srcTex = this._artFbo.emissiveTex;
      let srcW = artW, srcH = artH;
      const offsets = [1.0, 2.0, 1.5];
      for (let i = 0; i < 3; i++) {
        const dst = this._bloomFbos[i];
        gl.bindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
        gl.viewport(0, 0, dst.w, dst.h);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, srcTex);
        gl.uniform1i(gl.getUniformLocation(kp, "uSrcTex"), 0);
        gl.uniform2f(gl.getUniformLocation(kp, "uTexelSize"), 1 / srcW, 1 / srcH);
        gl.uniform1f(gl.getUniformLocation(kp, "uOffset"), offsets[i]);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        srcTex = dst.tex;
        srcW = dst.w;
        srcH = dst.h;
        tel.drawCallsPost += 1;
      }
      bloomFinalTex = srcTex;
    }

    // --- PASS 5: NEAREST Upscale to Display Swapchain + Emissive Bloom Composite ---
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.viewport(0, 0, dispW, dispH);
    {
      const cp = this._programs.composite;
      gl.useProgram(cp);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, this._outlineFbo.tex);
      gl.uniform1i(gl.getUniformLocation(cp, "uArtColorTex"), 0);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, bloomFinalTex);
      gl.uniform1i(gl.getUniformLocation(cp, "uBloomTex"), 1);
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D, this._shadowFbo.tex);
      gl.uniform1i(gl.getUniformLocation(cp, "uShadowMask"), 2);
      gl.activeTexture(gl.TEXTURE3);
      gl.bindTexture(gl.TEXTURE_2D, this._artFbo.depthTex);
      gl.uniform1i(gl.getUniformLocation(cp, "uDepthTex"), 3);
      gl.activeTexture(gl.TEXTURE4);
      gl.bindTexture(gl.TEXTURE_2D, this._artFbo.entityIdTex);
      gl.uniform1i(gl.getUniformLocation(cp, "uEntityIdTex"), 4);
      gl.uniform1f(gl.getUniformLocation(cp, "uBloomStrength"), bloomStrength);
      gl.uniform1i(gl.getUniformLocation(cp, "uInspectMode"), Number(opts.inspectMode ?? 0));
      gl.uniform1i(gl.getUniformLocation(cp, "uViewMode"), viewModeInt);
      gl.uniform1f(gl.getUniformLocation(cp, "uWipeOffset"), wipeOffset);
      gl.uniform2f(gl.getUniformLocation(cp, "uArtSize"), artW, artH);
      gl.uniform1i(gl.getUniformLocation(cp, "uPresenterMode"), presenterMode);
      gl.uniform2f(gl.getUniformLocation(cp, "uDisplaySize"), dispW, dispH);
      gl.uniform1f(gl.getUniformLocation(cp, "uCrtStrength"), crtStrength);
      gl.bindVertexArray(this._vaos.empty);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      gl.bindVertexArray(null);
      tel.drawCallsPost += 1;
    }

    tel.drawCallsTotal =
      tel.drawCallsShadow + tel.drawCallsImpostor + tel.drawCallsRayMarch + tel.drawCallsIcons + tel.drawCallsPost;
    return tel;
  }

  /**
   * Capture bit-exact Offline 2×RGBA8 Impostor Snapshot PNGs directly from the unified GPU MRT shader
   * (zero secondary CPU rasterizer!).
   */
  captureOfflineImpostorSnapshot(assetId, { facings = 16, elevDeg = 42.8 } = {}) {
    const upAsset = this._uploadedAssets.get(assetId);
    if (this._disposed || !upAsset || !this.ready || !this.gl || this._contextLost || (typeof this.gl.isContextLost === "function" && this.gl.isContextLost())) return null;
    const gl = this.gl;
    const elevRad = (elevDeg * Math.PI) / 180;
    const sinE = Math.sin(elevRad), cosE = Math.cos(elevRad);
    const canDz = upAsset.asset.canonicalDz;
    const snapshots = [];

    for (const upPart of upAsset.parts) {
      const [W, D, Z] = upPart.part.gridSize;
      const cellW = Math.ceil(Math.hypot(W, D) + 4);
      const cellH = Math.ceil(Math.hypot(W, D) * sinE + Z * canDz * cosE + 6);
      const cols = Math.ceil(Math.sqrt(facings));
      const rows = Math.ceil(facings / cols);
      const sheetW = cols * cellW;
      const sheetH = rows * cellH;

      const t0 = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, sheetW, sheetH, gl.NEAREST);
      const t1 = this._mkTex2D(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, sheetW, sheetH, gl.NEAREST);
      const fbo = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t0, 0);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT1, gl.TEXTURE_2D, t1, 0);
      gl.drawBuffers([gl.COLOR_ATTACHMENT0, gl.COLOR_ATTACHMENT1]);
      gl.clearColor(0, 0, 0, 0);
      gl.clear(gl.COLOR_BUFFER_BIT);

      const prog = this._programs.bakeImpostor;
      gl.useProgram(prog);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_3D, upPart.gridTex);
      gl.uniform1i(gl.getUniformLocation(prog, "uGrid3D"), 0);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, upPart.skinTex0);
      gl.uniform1i(gl.getUniformLocation(prog, "uSkinTex0"), 1);
      gl.activeTexture(gl.TEXTURE2);
      gl.bindTexture(gl.TEXTURE_2D, upPart.skinTex1);
      gl.uniform1i(gl.getUniformLocation(prog, "uSkinTex1"), 2);
      gl.uniform1i(gl.getUniformLocation(prog, "uGridMode"), upPart.gridMode);
      gl.uniform3i(gl.getUniformLocation(prog, "uGridDims"), W, D, Z);
      gl.uniform3fv(gl.getUniformLocation(prog, "uPivotGrid"), upPart.part.pivotXYZ);
      gl.uniform1f(gl.getUniformLocation(prog, "uCanonicalDz"), canDz);
      const zMinLocal = -upPart.part.pivotXYZ[2] * canDz;
      gl.uniform1f(gl.getUniformLocation(prog, "uZMinLocal"), zMinLocal);
      gl.uniform2f(gl.getUniformLocation(prog, "uCellSize"), cellW, cellH);
      const centerY = Math.min(cellH - 4, Math.max(4, Math.floor(Math.hypot(W, D) * 0.5 * sinE + 4)));
      gl.uniform2f(gl.getUniformLocation(prog, "uCellCenterPx"), cellW * 0.5, centerY);
      gl.uniform1f(gl.getUniformLocation(prog, "uElevRad"), elevRad);
      gl.uniform1i(gl.getUniformLocation(prog, "uFrameZOffset"), 0);
      gl.bindVertexArray(this._vaos.bake);

      for (let fi = 0; fi < facings; fi++) {
        const col = fi % cols;
        const row = (fi / cols) | 0;
        gl.viewport(col * cellW, row * cellH, cellW, cellH);
        gl.uniform1f(gl.getUniformLocation(prog, "uRelYawRad"), (fi / facings) * Math.PI * 2);
        gl.drawArrays(gl.TRIANGLES, 0, 6);
      }

      const px0 = new Uint8Array(sheetW * sheetH * 4);
      const px1 = new Uint8Array(sheetW * sheetH * 4);
      gl.readBuffer(gl.COLOR_ATTACHMENT0);
      gl.readPixels(0, 0, sheetW, sheetH, gl.RGBA, gl.UNSIGNED_BYTE, px0);
      gl.readBuffer(gl.COLOR_ATTACHMENT1);
      gl.readPixels(0, 0, sheetW, sheetH, gl.RGBA, gl.UNSIGNED_BYTE, px1);

      gl.bindVertexArray(null);
      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      gl.deleteFramebuffer(fbo);
      gl.deleteTexture(t0);
      gl.deleteTexture(t1);

      snapshots.push({
        partId: upPart.part.id,
        facings,
        elevDeg,
        cols,
        rows,
        cellW,
        cellH,
        sheetW,
        sheetH,
        zMinLocal,
        centerOffsetY: centerY,
        tex0Rgba: px0,
        tex1Rgba: px1,
      });
    }
    return snapshots;
  }
}
