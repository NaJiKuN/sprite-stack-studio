// VoxelStack Studio v1.0 — Unified Strict Single-Axis 3D DDA + L∞ Slab Jump Shader (GLSL ES 3.00)
// Supports 3 modes via identical ray-marching core (Zero-Pop Handback Law):
//   1) BAKE_IMPOSTOR_VERT / BAKE_IMPOSTOR_FRAG  (MRT 2xRGBA8 View-Relative Impostor Bake)
//   2) BAKE_SHADOW_VERT   / BAKE_SHADOW_FRAG    (Sun-dropped surface-voxel RG8 shadow cell)
//   3) LIVE_OBB_VERT      / LIVE_OBB_FRAG       (Instanced OBB 6-DOF / Yaw-Slew / Cutaway into Low-Res 1:1 RT)

// @STAGE: COMMON_HEADER
#version 300 es
precision highp float;
precision highp int;
precision highp sampler3D;

const float HEIGHT_QUANT_STEP = 0.125; // 1/8 voxel -> 511.75 physical voxels in 12-bit H12
const float D24_MAX = 16777215.0;

float applyDepthBucket(float rawDepth, int slot, int totalSlots) {
    float d = clamp(rawDepth, 0.0, 1.0);
    if (totalSlots <= 1) return d;
    float s = float(totalSlots);
    float k = float(clamp(slot, 0, totalSlots - 1));
    float bucketCount = max(1.0, floor(D24_MAX / s));
    float b = floor(d * (bucketCount - 1.0) + 0.5);
    return clamp((b * s + k) / D24_MAX, 0.0, 1.0);
}

vec2 encodeOctahedral(vec3 n) {
    float len = length(n);
    vec3 u = (len > 1e-5) ? (n / len) : vec3(0.0, 0.0, 1.0);
    float l1 = max(abs(u.x) + abs(u.y) + abs(u.z), 1e-6);
    vec2 o = u.xy / l1;
    if (u.z < 0.0) {
        vec2 s = vec2(o.x >= 0.0 ? 1.0 : -1.0, o.y >= 0.0 ? 1.0 : -1.0);
        o = (1.0 - abs(o.yx)) * s;
    }
    return o * 0.5 + 0.5;
}

vec3 decodeOctahedral(vec2 enc) {
    vec2 f = enc * 2.0 - 1.0;
    float z = 1.0 - abs(f.x) - abs(f.y);
    if (z < 0.0) {
        vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
        f += (-z) * (-s);
    }
    return normalize(vec3(f, z));
}

vec3 quatRotate(vec4 q, vec3 v) {
    vec3 t = 2.0 * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
}

vec3 quatRotateInv(vec4 q, vec3 v) {
    vec4 qi = vec4(-q.xyz, q.w);
    return quatRotate(qi, v);
}

struct VoxelHit {
    bool hit;
    bool isInterior;
    int skinIdx;
    ivec3 voxel;
    float tIndex;
    vec3 posG;
    vec3 faceNormalG;
};

// Decode RG8 (gridMode==0) or RGBA8 (gridMode==1) UNORM8 cell (v1.4.0 Z-stacked frameZOffset!)
// Returns: kind (0=interior, 1=air, 2=skin), payload (L_inf dist or skinIdx)
ivec2 decodeGridCell(sampler3D gridTex, int gridMode, ivec3 c, int frameZOffset) {
    vec4 g = texelFetch(gridTex, ivec3(c.x, c.y, c.z + frameZOffset), 0);
    int r = int(round(g.r * 255.0));
    if (gridMode == 0) {
        int g8 = int(round(g.g * 255.0));
        int v16 = r | (g8 << 8);
        if (v16 == 0) return ivec2(0, 0);
        if (v16 <= 255) return ivec2(1, v16);
        return ivec2(2, v16 - 256);
    }
    if (r == 0) return ivec2(0, 0);
    if (r < 255) return ivec2(1, r);
    int idx = int(round(g.g * 255.0))
            | (int(round(g.b * 255.0)) << 8)
            | (int(round(g.a * 255.0)) << 16);
    return ivec2(2, idx);
}

// Strict Single-Axis 3D DDA + Exact Integer L∞ Slab Jump (Gate 2.2)
// Guarantees zero 45-deg diagonal teleport and zero epsilon float loops.
VoxelHit traceVoxelGrid(
    sampler3D gridTex,
    int gridMode,
    ivec3 gridDims,
    int cutawayZ,
    vec3 oG,
    vec3 dG,
    bool useDfSkip,
    int frameZOffset
) {
    VoxelHit res;
    res.hit = false;
    res.isInterior = false;
    res.skinIdx = -1;
    res.voxel = ivec3(-1);
    res.tIndex = 0.0;
    res.posG = vec3(0.0);
    res.faceNormalG = vec3(0.0, 0.0, 1.0);

    int zLim = clamp(cutawayZ, 0, gridDims.z);
    if (gridDims.x <= 0 || gridDims.y <= 0 || zLim <= 0) return res;
    ivec3 dims = ivec3(gridDims.x, gridDims.y, zLim);

    vec3 d = normalize(dG);
    vec3 invD = vec3(
        abs(d.x) > 1e-7 ? 1.0 / d.x : 1e20,
        abs(d.y) > 1e-7 ? 1.0 / d.y : 1e20,
        abs(d.z) > 1e-7 ? 1.0 / d.z : 1e20
    );

    // Exact Ray-AABB intersection with [0, dims]
    vec3 bMax = vec3(dims);
    float tEnter = -1e20;
    float tExit = 1e20;
    int enterAxis = -1;

    for (int a = 0; a < 3; a++) {
        float da = (a == 0) ? d.x : ((a == 1) ? d.y : d.z);
        float oa = (a == 0) ? oG.x : ((a == 1) ? oG.y : oG.z);
        float bm = (a == 0) ? bMax.x : ((a == 1) ? bMax.y : bMax.z);
        float id = (a == 0) ? invD.x : ((a == 1) ? invD.y : invD.z);
        if (abs(da) <= 1e-7) {
            if (oa < 0.0 || oa >= bm) return res;
        } else {
            float t0 = (0.0 - oa) * id;
            float t1 = (bm - oa) * id;
            if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
            if (t0 > tEnter) { tEnter = t0; enterAxis = a; }
            if (t1 < tExit) { tExit = t1; }
        }
    }
    if (tExit < max(0.0, tEnter)) return res;

    float t = max(0.0, tEnter);
    ivec3 stepDir = ivec3(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1, d.z >= 0.0 ? 1 : -1);
    vec3 pStart = oG + t * d;
    ivec3 c = clamp(ivec3(floor(pStart)), ivec3(0), dims - ivec3(1));
    if (tEnter > 0.0) {
        if (enterAxis == 0) c.x = (stepDir.x > 0) ? 0 : (dims.x - 1);
        else if (enterAxis == 1) c.y = (stepDir.y > 0) ? 0 : (dims.y - 1);
        else if (enterAxis == 2) c.z = (stepDir.z > 0) ? 0 : (dims.z - 1);
    }

    vec3 faceN = vec3(0.0, 0.0, 1.0);
    if (tEnter > 0.0) {
        if (enterAxis == 0) faceN = vec3(-float(stepDir.x), 0.0, 0.0);
        else if (enterAxis == 1) faceN = vec3(0.0, -float(stepDir.y), 0.0);
        else if (enterAxis == 2) faceN = vec3(0.0, 0.0, -float(stepDir.z));
    }

    vec3 nextB = vec3(
        stepDir.x > 0 ? float(c.x + 1) : float(c.x),
        stepDir.y > 0 ? float(c.y + 1) : float(c.y),
        stepDir.z > 0 ? float(c.z + 1) : float(c.z)
    );
    vec3 tMax = vec3(
        abs(d.x) > 1e-7 ? (nextB.x - oG.x) * invD.x : 1e20,
        abs(d.y) > 1e-7 ? (nextB.y - oG.y) * invD.y : 1e20,
        abs(d.z) > 1e-7 ? (nextB.z - oG.z) * invD.z : 1e20
    );
    vec3 tDelta = vec3(
        abs(d.x) > 1e-7 ? abs(invD.x) : 1e20,
        abs(d.y) > 1e-7 ? abs(invD.y) : 1e20,
        abs(d.z) > 1e-7 ? abs(invD.z) : 1e20
    );

    for (int iter = 0; iter < 384; iter++) {
        if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || c.z < 0 || c.z >= dims.z) {
            return res;
        }
        ivec2 cell = decodeGridCell(gridTex, gridMode, c, frameZOffset);
        if (cell.x == 2) {
            res.hit = true;
            res.isInterior = false;
            res.skinIdx = cell.y;
            res.voxel = c;
            res.tIndex = t;
            res.posG = oG + t * d;
            res.faceNormalG = faceN;
            return res;
        }
        if (cell.x == 0) {
            res.hit = true;
            res.isInterior = true;
            res.skinIdx = -1;
            res.voxel = c;
            res.tIndex = t;
            res.posG = oG + t * d;
            res.faceNormalG = faceN;
            return res;
        }

        int dist = cell.y;
        if (useDfSkip && dist >= 2) {
            // Exact Integer L∞ Slab Jump out of B_empty = [c-(d-1), c+d]
            ivec3 bFar = ivec3(
                stepDir.x > 0 ? (c.x + dist) : (c.x - dist + 1),
                stepDir.y > 0 ? (c.y + dist) : (c.y - dist + 1),
                stepDir.z > 0 ? (c.z + dist) : (c.z - dist + 1)
            );
            float tx = abs(d.x) > 1e-7 ? (float(bFar.x) - oG.x) * invD.x : 1e20;
            float ty = abs(d.y) > 1e-7 ? (float(bFar.y) - oG.y) * invD.y : 1e20;
            float tz = abs(d.z) > 1e-7 ? (float(bFar.z) - oG.z) * invD.z : 1e20;

            int winAxis = 0;
            float tJump = tx;
            if (ty < tJump) { tJump = ty; winAxis = 1; }
            if (tz < tJump) { tJump = tz; winAxis = 2; }

            t = max(t, tJump);
            ivec3 lo = c - ivec3(dist - 1);
            ivec3 hi = c + ivec3(dist - 1);
            vec3 pHit = oG + t * d;
            ivec3 cNew = clamp(ivec3(floor(pHit)), lo, hi);
            if (winAxis == 0) {
                cNew.x = (stepDir.x > 0) ? bFar.x : (bFar.x - 1);
                faceN = vec3(-float(stepDir.x), 0.0, 0.0);
            } else if (winAxis == 1) {
                cNew.y = (stepDir.y > 0) ? bFar.y : (bFar.y - 1);
                faceN = vec3(0.0, -float(stepDir.y), 0.0);
            } else {
                cNew.z = (stepDir.z > 0) ? bFar.z : (bFar.z - 1);
                faceN = vec3(0.0, 0.0, -float(stepDir.z));
            }
            c = cNew;
            nextB = vec3(
                stepDir.x > 0 ? float(c.x + 1) : float(c.x),
                stepDir.y > 0 ? float(c.y + 1) : float(c.y),
                stepDir.z > 0 ? float(c.z + 1) : float(c.z)
            );
            tMax = vec3(
                abs(d.x) > 1e-7 ? (nextB.x - oG.x) * invD.x : 1e20,
                abs(d.y) > 1e-7 ? (nextB.y - oG.y) * invD.y : 1e20,
                abs(d.z) > 1e-7 ? (nextB.z - oG.z) * invD.z : 1e20
            );
        } else {
            // Strict Single-Axis Tie-Break (X <= Y && X <= Z, else Y <= Z, else Z)
            if (tMax.x <= tMax.y && tMax.x <= tMax.z) {
                t = max(t, tMax.x);
                c.x += stepDir.x;
                tMax.x += tDelta.x;
                faceN = vec3(-float(stepDir.x), 0.0, 0.0);
            } else if (tMax.y <= tMax.z) {
                t = max(t, tMax.y);
                c.y += stepDir.y;
                tMax.y += tDelta.y;
                faceN = vec3(0.0, -float(stepDir.y), 0.0);
            } else {
                t = max(t, tMax.z);
                c.z += stepDir.z;
                tMax.z += tDelta.z;
                faceN = vec3(0.0, 0.0, -float(stepDir.z));
            }
        }
    }
    return res;
}

// Hardened 6-DOF Sprite-Stack Card Ray-Marcher (handles dG.z >= 0, |dG.z| < 1e-5, cell.x == 0 interior cutaway,
// and 1-voxel detail rescue at slice midplane so thin barrels/antennas never drop out between air gaps).
VoxelHit marchStack(
    sampler3D gridTex,
    int gridMode,
    ivec3 gridDims,
    int cutawayZ,
    vec3 oG,
    vec3 dG,
    int frameZOffset,
    float stackGap
) {
    VoxelHit res;
    res.hit = false;
    res.isInterior = false;
    res.skinIdx = -1;
    res.voxel = ivec3(-1);
    res.tIndex = 0.0;
    res.posG = vec3(0.0);
    res.faceNormalG = vec3(0.0, 0.0, 1.0);

    int zLim = clamp(cutawayZ, 0, gridDims.z);
    if (gridDims.x <= 0 || gridDims.y <= 0 || zLim <= 0) return res;
    ivec3 dims = ivec3(gridDims.x, gridDims.y, zLim);

    vec3 d = normalize(dG);
    vec3 invD = vec3(
        abs(d.x) > 1e-7 ? 1.0 / d.x : 1e20,
        abs(d.y) > 1e-7 ? 1.0 / d.y : 1e20,
        abs(d.z) > 1e-7 ? 1.0 / d.z : 1e20
    );

    vec3 bMax = vec3(dims);
    float tEnter = -1e20;
    float tExit = 1e20;
    int enterAxis = -1;
    for (int a = 0; a < 3; a++) {
        float da = (a == 0) ? d.x : ((a == 1) ? d.y : d.z);
        float oa = (a == 0) ? oG.x : ((a == 1) ? oG.y : oG.z);
        float bm = (a == 0) ? bMax.x : ((a == 1) ? bMax.y : bMax.z);
        float id = (a == 0) ? invD.x : ((a == 1) ? invD.y : invD.z);
        if (abs(da) <= 1e-7) {
            if (oa < 0.0 || oa >= bm) return res;
        } else {
            float t0 = (0.0 - oa) * id;
            float t1 = (bm - oa) * id;
            if (t0 > t1) { float tmp = t0; t0 = t1; t1 = tmp; }
            if (t0 > tEnter) { tEnter = t0; enterAxis = a; }
            if (t1 < tExit) { tExit = t1; }
        }
    }
    float tStart = max(0.0, tEnter);
    if (tExit < tStart) return res;

    float halfGap = clamp(stackGap, 0.0, 0.75) * 0.5;

    // Near-horizontal rays: test single slice Z if within card thickness [halfGap, 1 - halfGap] via 2D DDA
    if (abs(d.z) < 1e-5) {
        float zAtStart = oG.z + tStart * d.z;
        int z = clamp(int(floor(zAtStart)), 0, dims.z - 1);
        float fz = fract(zAtStart);
        if (fz < halfGap || fz > 1.0 - halfGap) return res;

        float t = tStart;
        ivec2 stepDir = ivec2(d.x >= 0.0 ? 1 : -1, d.y >= 0.0 ? 1 : -1);
        vec3 pStart = oG + t * d;
        ivec2 c = clamp(ivec2(floor(pStart.xy)), ivec2(0), dims.xy - ivec2(1));
        vec3 faceN = vec3(0.0, 0.0, 1.0);
        if (tEnter > 0.0) {
            if (enterAxis == 0) {
                c.x = (stepDir.x > 0) ? 0 : (dims.x - 1);
                faceN = vec3(-float(stepDir.x), 0.0, 0.0);
            } else if (enterAxis == 1) {
                c.y = (stepDir.y > 0) ? 0 : (dims.y - 1);
                faceN = vec3(0.0, -float(stepDir.y), 0.0);
            }
        }
        vec2 nextB = vec2(
            stepDir.x > 0 ? float(c.x + 1) : float(c.x),
            stepDir.y > 0 ? float(c.y + 1) : float(c.y)
        );
        vec2 tMax = vec2(
            abs(d.x) > 1e-7 ? (nextB.x - oG.x) * invD.x : 1e20,
            abs(d.y) > 1e-7 ? (nextB.y - oG.y) * invD.y : 1e20
        );
        vec2 tDelta = vec2(
            abs(d.x) > 1e-7 ? abs(invD.x) : 1e20,
            abs(d.y) > 1e-7 ? abs(invD.y) : 1e20
        );
        for (int iter = 0; iter < 256; iter++) {
            if (c.x < 0 || c.x >= dims.x || c.y < 0 || c.y >= dims.y || t > tExit) return res;
            ivec2 cell = decodeGridCell(gridTex, gridMode, ivec3(c.x, c.y, z), frameZOffset);
            if (cell.x == 2 || cell.x == 0) {
                res.hit = true;
                res.isInterior = (cell.x == 0);
                res.skinIdx = (cell.x == 2) ? cell.y : -1;
                res.voxel = ivec3(c.x, c.y, z);
                res.tIndex = t;
                res.posG = oG + t * d;
                res.faceNormalG = faceN;
                return res;
            }
            if (tMax.x <= tMax.y) {
                t = max(t, tMax.x);
                c.x += stepDir.x;
                tMax.x += tDelta.x;
                faceN = vec3(-float(stepDir.x), 0.0, 0.0);
            } else {
                t = max(t, tMax.y);
                c.y += stepDir.y;
                tMax.y += tDelta.y;
                faceN = vec3(0.0, -float(stepDir.y), 0.0);
            }
        }
        return res;
    }

    // Tilted / vertical rays (handles both d.z < 0 and d.z > 0 for 6-DOF inverted rigs)
    int zStep = (d.z < 0.0) ? -1 : 1;
    int zStart = clamp(int(floor(oG.z + tStart * d.z)), 0, dims.z - 1);
    int zEnd = clamp(int(floor(oG.z + tExit * d.z)), 0, dims.z - 1);
    vec3 cardNormal = vec3(0.0, 0.0, (d.z < 0.0) ? 1.0 : -1.0);

    for (int iter = 0; iter < 256; iter++) {
        int z = zStart + iter * zStep;
        if ((zStep > 0 && z > zEnd) || (zStep < 0 && z < zEnd)) break;

        float tzA = (float(z) + halfGap - oG.z) * invD.z;
        float tzB = (float(z) + 1.0 - halfGap - oG.z) * invD.z;
        float tCard0 = min(tzA, tzB);
        float tCard1 = max(tzA, tzB);
        float tEntry = max(tStart, tCard0);
        float tLeave = min(tExit, tCard1);

        if (tEntry <= tLeave) {
            vec3 p = oG + tEntry * d;
            int vx = int(floor(p.x));
            int vy = int(floor(p.y));
            if (tEntry == tStart && tEnter > 0.0) {
                vx = clamp(vx, 0, dims.x - 1);
                vy = clamp(vy, 0, dims.y - 1);
                if (enterAxis == 0) vx = (d.x >= 0.0) ? 0 : (dims.x - 1);
                else if (enterAxis == 1) vy = (d.y >= 0.0) ? 0 : (dims.y - 1);
            }
            if (vx >= 0 && vx < dims.x && vy >= 0 && vy < dims.y) {
                ivec2 cell = decodeGridCell(gridTex, gridMode, ivec3(vx, vy, z), frameZOffset);
                if (cell.x == 2 || cell.x == 0) {
                    vec3 fn = cardNormal;
                    if (tEntry == tStart && tEnter > 0.0) {
                        if (enterAxis == 0) fn = vec3(d.x >= 0.0 ? -1.0 : 1.0, 0.0, 0.0);
                        else if (enterAxis == 1) fn = vec3(0.0, d.y >= 0.0 ? -1.0 : 1.0, 0.0);
                    }
                    res.hit = true;
                    res.isInterior = (cell.x == 0);
                    res.skinIdx = (cell.x == 2) ? cell.y : -1;
                    res.voxel = ivec3(vx, vy, z);
                    res.tIndex = tEntry;
                    res.posG = p;
                    res.faceNormalG = fn;
                    return res;
                }
            }
        }

        // 1-voxel detail rescue at slice midplane (z + 0.5)
        float tMid = (float(z) + 0.5 - oG.z) * invD.z;
        if (tMid >= tStart && tMid <= tExit) {
            vec3 pm = oG + tMid * d;
            int mx = int(floor(pm.x));
            int my = int(floor(pm.y));
            if (mx >= 0 && mx < dims.x && my >= 0 && my < dims.y) {
                ivec2 mcell = decodeGridCell(gridTex, gridMode, ivec3(mx, my, z), frameZOffset);
                if (mcell.x == 2 || mcell.x == 0) {
                    res.hit = true;
                    res.isInterior = (mcell.x == 0);
                    res.skinIdx = (mcell.x == 2) ? mcell.y : -1;
                    res.voxel = ivec3(mx, my, z);
                    res.tIndex = tMid;
                    res.posG = pm;
                    res.faceNormalG = cardNormal;
                    return res;
                }
            }
        }
    }
    return res;
}

// Live 18-neighbor Volume AO with tangent-plane guard (dot(offset, nLoc) > 0.75)
float evalVolumeAoGrid(
    sampler3D gridTex,
    int gridMode,
    ivec3 dims,
    ivec3 c,
    vec3 nLoc,
    int frameZOffset
) {
    float occSum = 0.0;
    float wSum = 0.0;
    for (int dz = -1; dz <= 1; dz++) {
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
                int manh = abs(dx) + abs(dy) + abs(dz);
                if (manh != 1 && manh != 2) continue;
                vec3 off = vec3(float(dx), float(dy), float(dz));
                if (dot(off, nLoc) <= 0.75) continue;
                float w = (manh == 1) ? 1.0 : 0.70710678;
                wSum += w;
                ivec3 nc = c + ivec3(dx, dy, dz);
                if (nc.x >= 0 && nc.x < dims.x && nc.y >= 0 && nc.y < dims.y && nc.z >= 0 && nc.z < dims.z) {
                    ivec2 cell = decodeGridCell(gridTex, gridMode, nc, frameZOffset);
                    if (cell.x == 0 || cell.x == 2) {
                        occSum += w;
                    }
                }
            }
        }
    }
    if (wSum <= 0.0) return 1.0;
    return clamp(1.0 - (occSum / wSum) * 0.85, 0.15, 1.0);
}

// @STAGE: BAKE_IMPOSTOR_VERT
layout(location = 0) in vec2 aQuadPos; // [0..1]^2
out vec2 vCellPx;
uniform vec2 uCellSize;

void main() {
    vCellPx = aQuadPos * uCellSize;
    gl_Position = vec4(aQuadPos * 2.0 - 1.0, 0.0, 1.0);
}

// @STAGE: BAKE_IMPOSTOR_FRAG
in vec2 vCellPx;
layout(location = 0) out vec4 oTex0; // RGB = Albedo*eff_AO, A = Height_Lo[7:0]
layout(location = 1) out vec4 oTex1; // RG = ViewRel OctNormal, B = [Team4|Em4], A = [Mat4|Height_Hi[11:8]]

uniform sampler3D uGrid3D;
uniform sampler2D uSkinTex0;
uniform sampler2D uSkinTex1;
uniform int uGridMode;
uniform ivec3 uGridDims;
uniform vec3 uPivotGrid;
uniform float uCanonicalDz;
uniform float uZMinLocal;
uniform vec2 uCellCenterPx; // pivot screen center inside cell (in art-px, Y-up)
uniform float uRelYawRad;   // theta_rel = theta_world - cam_yaw
uniform float uElevRad;     // camera elevation E
uniform int uFrameZOffset;  // v1.4.0 Z-stacked frame offset = frameIdx * uGridDims.z

void main() {
    float sx = vCellPx.x - uCellCenterPx.x;
    float syUp = vCellPx.y - uCellCenterPx.y;

    float sinE = sin(uElevRad);
    float cosE = cos(uElevRad);
    // View-relative camera basis at psi = 0:
    // u_right = (1, 0, 0), v_up = (0, -sinE, cosE), c_toCam = (0, cosE, sinE)
    vec3 rayOriginVR = vec3(sx, -syUp * sinE, syUp * cosE) + 256.0 * vec3(0.0, cosE, sinE);
    vec3 rayDirVR = vec3(0.0, -cosE, -sinE);

    // Rotate ray into part-local physical space by R_z(-relYaw)
    float cY = cos(-uRelYawRad);
    float sY = sin(-uRelYawRad);
    vec3 oLoc = vec3(cY * rayOriginVR.x - sY * rayOriginVR.y, sY * rayOriginVR.x + cY * rayOriginVR.y, rayOriginVR.z);
    vec3 dLoc = vec3(cY * rayDirVR.x - sY * rayDirVR.y, sY * rayDirVR.x + cY * rayDirVR.y, rayDirVR.z);

    float invDz = 1.0 / max(1e-4, uCanonicalDz);
    vec3 oG = vec3(oLoc.x, oLoc.y, oLoc.z * invDz) + uPivotGrid;
    vec3 dG = normalize(vec3(dLoc.x, dLoc.y, dLoc.z * invDz));

    VoxelHit h = traceVoxelGrid(uGrid3D, uGridMode, uGridDims, uGridDims.z, oG, dG, true, uFrameZOffset);
    if (!h.hit || h.isInterior) {
        oTex0 = vec4(0.0);
        oTex1 = vec4(0.0);
        return;
    }

    ivec2 st = ivec2(h.skinIdx & 1023, h.skinIdx >> 10);
    vec4 s0 = texelFetch(uSkinTex0, st, 0);
    vec4 s1 = texelFetch(uSkinTex1, st, 0);

    // Rotate Part-Local physical normal into View-Relative space by R_z(+relYaw) (Fix 3!)
    vec3 nLoc = decodeOctahedral(s1.rg);
    float cp = cos(uRelYawRad);
    float sp = sin(uRelYawRad);
    vec3 nVR = normalize(vec3(cp * nLoc.x - sp * nLoc.y, sp * nLoc.x + cp * nLoc.y, nLoc.z));
    vec2 octVR = encodeOctahedral(nVR);

    // Exact physical local Z height -> 12-bit H12 in [1..4095] (0 reserved for transparent!)
    float localZPhys = (h.posG.z - uPivotGrid.z) * uCanonicalDz;
    int h12 = clamp(int(round((localZPhys - uZMinLocal) / HEIGHT_QUANT_STEP)) + 1, 1, 4095);
    int hLo = h12 & 255;
    int hHi = (h12 >> 8) & 15;
    int matByte = int(round(s1.a * 255.0)) & 0xF0;

    oTex0 = vec4(s0.rgb, float(hLo) / 255.0);
    oTex1 = vec4(octVR, s1.b, float(matByte | hHi) / 255.0);
}

// @STAGE: BAKE_SHADOW_FRAG
in vec2 vCellPx;
layout(location = 0) out vec4 oShadow; // R = surface-voxel shadow coverage (1.0) in Sun-Relative ground space

uniform sampler3D uGrid3D;
uniform int uGridMode;
uniform ivec3 uGridDims;
uniform vec3 uPivotGrid;
uniform float uCanonicalDz;
uniform vec2 uCellCenterPx; // ground pivot position inside sun-aligned cell (px)
uniform float uSunRelYawRad; // partWorldYaw - sunAzRad (0% invalidation on camera turn!)
uniform float uSunElevRad;
uniform int uFrameZOffset;   // v1.4.0 Z-stacked frame offset = frameIdx * uGridDims.z

void main() {
    // Pixel coordinates in Sun-Aligned ground plane Z = 0:
    // +gu points toward sun horizontal direction, +gv is perpendicular on ground.
    float gu = vCellPx.x - uCellCenterPx.x;
    float gv = vCellPx.y - uCellCenterPx.y;

    float el = clamp(uSunElevRad, 0.4887, 1.4835); // [28°, 85°] matching computeShadowThrowVector
    vec3 sunDirRel = vec3(cos(el), 0.0, sin(el));
    // Start well below part bottom along -sunDirRel so any pivot_z_local hits cleanly
    vec3 oSun = vec3(gu, gv, 0.0) - 256.0 * sunDirRel;

    float cY = cos(-uSunRelYawRad);
    float sY = sin(-uSunRelYawRad);
    vec3 oLoc = vec3(cY * oSun.x - sY * oSun.y, sY * oSun.x + cY * oSun.y, oSun.z);
    vec3 dLoc = vec3(cY * sunDirRel.x - sY * sunDirRel.y, sY * sunDirRel.x + cY * sunDirRel.y, sunDirRel.z);

    float invDz = 1.0 / max(1e-4, uCanonicalDz);
    vec3 oG = vec3(oLoc.x, oLoc.y, oLoc.z * invDz) + uPivotGrid;
    vec3 dG = normalize(vec3(dLoc.x, dLoc.y, dLoc.z * invDz));

    VoxelHit h = traceVoxelGrid(uGrid3D, uGridMode, uGridDims, uGridDims.z, oG, dG, true, uFrameZOffset);
    if (!h.hit) {
        oShadow = vec4(0.0);
        return;
    }
    oShadow = vec4(1.0, 0.0, 0.0, 1.0);
}

// @STAGE: LIVE_OBB_VERT
layout(location = 0) in vec3 aCubePos;       // [0..1]^3 unit cube
layout(location = 1) in vec4 aInstPosScale;  // xyz = worldPos, w = scale
layout(location = 2) in vec4 aInstQuat;      // world quaternion (x,y,z,w)
layout(location = 3) in vec4 aInstMeta;      // x = entityId, y = cutawayZ, z = dzSpacing, w = debugEase (0..1)
layout(location = 4) in vec4 aInstTeamRgb;   // rgb = teamColor, a = useTeam (0/1)

uniform ivec3 uGridDims;
uniform vec3 uPivotGrid;
uniform float uCanonicalDz;
uniform vec3 uCamCenter;   // (camCenterX, camCenterY, 0)
uniform vec3 uCamRight;
uniform vec3 uCamUp;
uniform vec3 uCamToCam;
uniform vec2 uArtHalfSize; // (artW * 0.5, artH * 0.5)
uniform vec2 uDepthRange;  // (dFar, dNear)

flat out vec4 vPosScale;
flat out vec4 vQuat;
flat out vec4 vMeta;
flat out vec4 vTeamRgb;

void main() {
    float effDz = uCanonicalDz * max(0.05, aInstMeta.z);
    vec3 localVox = aCubePos * vec3(uGridDims) - uPivotGrid;
    // Slight 0.5-voxel conservative OBB expansion so grazing silhouette pixels are never clipped
    vec3 padDir = (aCubePos - 0.5) * 2.0;
    vec3 localPhys = vec3(localVox.x, localVox.y, localVox.z * effDz) + padDir * 1.0;
    vec3 worldPos = aInstPosScale.xyz + quatRotate(aInstQuat, localPhys * aInstPosScale.w);

    vec3 rel = worldPos - uCamCenter;
    float sx = dot(rel, uCamRight);
    float syUp = dot(rel, uCamUp);
    float dCam = dot(rel, uCamToCam);

    vec2 ndcXY = vec2(sx / uArtHalfSize.x, syUp / uArtHalfSize.y);
    float uDepth = clamp((uDepthRange.y - dCam) / max(1e-4, uDepthRange.y - uDepthRange.x), 0.0, 1.0);
    gl_Position = vec4(ndcXY, uDepth * 2.0 - 1.0, 1.0);

    vPosScale = aInstPosScale;
    vQuat = aInstQuat;
    vMeta = aInstMeta;
    vTeamRgb = aInstTeamRgb;
}

// @STAGE: LIVE_OBB_FRAG
flat in vec4 vPosScale;
flat in vec4 vQuat;
flat in vec4 vMeta;
flat in vec4 vTeamRgb;

layout(location = 0) out vec4 oColor;
layout(location = 1) out vec4 oEmissive;
layout(location = 2) out uint oEntityId;

uniform sampler3D uGrid3D;
uniform sampler2D uSkinTex0;
uniform sampler2D uSkinTex1;
uniform sampler2D uShadowMask;
uniform sampler3D uOklabLut;
uniform int uGridMode;
uniform ivec3 uGridDims;
uniform vec3 uPivotGrid;
uniform float uCanonicalDz;
uniform vec3 uInteriorRgb;
uniform vec3 uCamCenter;
uniform vec3 uCamRight;
uniform vec3 uCamUp;
uniform vec3 uCamToCam;
uniform vec2 uArtSize;
uniform vec2 uDepthRange; // (dFar, dNear)
uniform float uCamYawRad;

// Shared lighting uniforms (View-Relative!)
uniform vec3 uSunDirVR;
uniform vec3 uSunColor;
uniform vec3 uAmbientColor;
uniform float uShadowStrength;
uniform float uZShadowMax;
uniform vec2 uKThrowWorld;
uniform vec4 uShadowUvXform; // xy = scale, zw = bias from world ground (rx, ry_down) to shadow FBO UV
uniform float uElevRad;
uniform vec4 uMaterialLut[16];
uniform int uPointLightCount;
uniform vec4 uPointLightPosRad[32]; // xyz = View-Relative pos, w = radius
uniform vec4 uPointLightColInt[32]; // rgb = color, w = intensity
uniform bool uUseOklabLut;
uniform int uDebugTintMode; // 0 = off, 1 = Tiberian Worlds tint (Cyan RM / Yellow Slew / Amber Impostor)
uniform float uHueShiftStrength;
uniform int uDepthSlots;
uniform int uViewMode;     // 0=final, 1=sprite_stack, 2=normals, 3=volume_ao, 4=wipe
uniform float uStackGap;   // default 0.38
uniform float uWipeOffset; // default 0.0

vec3 srgbToLinearIec(vec3 c) {
    vec3 cl = clamp(c, 0.0, 1.0);
    vec3 lo = cl / 12.92;
    vec3 hi = pow(max(vec3(0.0), (cl + 0.055) / 1.055), vec3(2.4));
    return mix(hi, lo, step(cl, vec3(0.04045)));
}

vec3 linearToSrgbIec(vec3 c) {
    vec3 cl = max(vec3(0.0), c);
    vec3 lo = cl * 12.92;
    vec3 hi = 1.055 * pow(cl, vec3(1.0 / 2.4)) - 0.055;
    return clamp(mix(hi, lo, step(cl, vec3(0.0031308))), 0.0, 1.0);
}

vec3 applyOklabHueShiftSrgb(vec3 srgb, float lEff, float strength) {
    if (strength <= 0.001) return srgb;
    vec3 cl = srgbToLinearIec(srgb);
    float lc = 0.4122214708 * cl.r + 0.5363325363 * cl.g + 0.0514459929 * cl.b;
    float mc = 0.2119034982 * cl.r + 0.6806995451 * cl.g + 0.1073969566 * cl.b;
    float sc = 0.0883024619 * cl.r + 0.2817188376 * cl.g + 0.6299787005 * cl.b;
    float l_ = pow(max(0.0, lc), 0.3333333333);
    float m_ = pow(max(0.0, mc), 0.3333333333);
    float s_ = pow(max(0.0, sc), 0.3333333333);
    vec3 ok = vec3(
        0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    );
    float L = clamp(ok.x, 0.0, 1.0);
    float env = 4.0 * L * (1.0 - L);
    float s = clamp(strength, 0.0, 1.0);
    float le = clamp(lEff, 0.0, 1.0);
    float shW = pow(max(0.0, 1.0 - le), 1.4);
    float hiW = smoothstep(0.55, 1.0, le);
    ok.y += (s * env) * (0.012 * hiW - 0.008 * shW);
    ok.z += (s * env) * (0.032 * hiW - 0.036 * shW);
    ok.yz *= (1.0 + 0.12 * s * (4.0 * le * (1.0 - le)));
    float lo = ok.x + 0.3963377774 * ok.y + 0.2158037573 * ok.z;
    float mo = ok.x - 0.1055613458 * ok.y - 0.0638541728 * ok.z;
    float so = ok.x - 0.0894841775 * ok.y - 1.2914855480 * ok.z;
    float l3 = lo * lo * lo;
    float m3 = mo * mo * mo;
    float s3 = so * so * so;
    vec3 linOut = max(vec3(0.0), vec3(
        +4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
        -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
        -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
    ));
    return linearToSrgbIec(linOut);
}

void main() {
    // Exact art-pixel center ray (bit-exact match with Bake Impostor pass!)
    vec2 artCoord = gl_FragCoord.xy - 0.5 * uArtSize;
    vec3 rayOriginW = uCamCenter + artCoord.x * uCamRight + artCoord.y * uCamUp + uDepthRange.y * uCamToCam;
    vec3 rayDirW = -uCamToCam;

    float effDz = uCanonicalDz * max(0.05, vMeta.z);
    float invScale = 1.0 / max(1e-4, vPosScale.w);
    float invDz = 1.0 / max(1e-4, effDz);

    vec3 oLoc = quatRotateInv(vQuat, (rayOriginW - vPosScale.xyz) * invScale);
    vec3 dLoc = quatRotateInv(vQuat, rayDirW);
    vec3 oG = vec3(oLoc.x, oLoc.y, oLoc.z * invDz) + uPivotGrid;
    vec3 dG = normalize(vec3(dLoc.x, dLoc.y, dLoc.z * invDz));

    int cutZ = (vMeta.y > 0.0) ? int(round(vMeta.y)) : uGridDims.z;
    int frameIdx = max(0, int(floor(vMeta.w)));
    float hbEase = fract(vMeta.w);
    int mx = int(floor(vMeta.x + 0.5));
    int entId = mx & 255;
    int instSlot = (mx >> 8) & 255;

    int effMode = uViewMode;
    if (uViewMode == 4) {
        vec2 artUv = gl_FragCoord.xy / max(vec2(1.0), uArtSize);
        float diag = fract(artUv.x * 0.75 + (1.0 - artUv.y) * 0.25 + uWipeOffset);
        if (diag < 0.25) effMode = 0;
        else if (diag < 0.50) effMode = 1;
        else if (diag < 0.75) effMode = 2;
        else effMode = 3;
    }

    VoxelHit h;
    if (effMode == 1) {
        h = marchStack(uGrid3D, uGridMode, uGridDims, cutZ, oG, dG, frameIdx * uGridDims.z, uStackGap);
    } else {
        h = traceVoxelGrid(uGrid3D, uGridMode, uGridDims, cutZ, oG, dG, true, frameIdx * uGridDims.z);
    }
    if (!h.hit) discard;

    // Reconstruct exact 3D world hit position and exact gl_FragDepth (Gate 3.1/3.2 + optional D24 Depth-Bucket)
    vec3 hitLocPhys = vec3(h.posG.x - uPivotGrid.x, h.posG.y - uPivotGrid.y, (h.posG.z - uPivotGrid.z) * effDz);
    vec3 hitWorld = vPosScale.xyz + quatRotate(vQuat, hitLocPhys * vPosScale.w);
    float dCam = dot(hitWorld - uCamCenter, uCamToCam);
    float rawDepth = clamp((uDepthRange.y - dCam) / max(1e-4, uDepthRange.y - uDepthRange.x), 0.0, 1.0);
    gl_FragDepth = applyDepthBucket(rawDepth, instSlot, uDepthSlots);

    vec3 albedo;
    vec3 nLoc;
    float teamW = 0.0;
    float emW = 0.0;
    int matId = 0;

    if (h.isInterior) {
        // Gate 2.3: Structural cross-section shading for v == 0 interior on Z-Cutaway / Re-stack
        albedo = uInteriorRgb;
        nLoc = normalize(h.faceNormalG);
    } else {
        ivec2 st = ivec2(h.skinIdx & 1023, h.skinIdx >> 10);
        vec4 s0 = texelFetch(uSkinTex0, st, 0);
        vec4 s1 = texelFetch(uSkinTex1, st, 0);
        albedo = s0.rgb;
        nLoc = decodeOctahedral(s1.rg);
        int mb = int(round(s1.b * 255.0));
        int ma = int(round(s1.a * 255.0));
        teamW = float((mb >> 4) & 15) / 15.0;
        emW = float(mb & 15) / 15.0;
        matId = (ma >> 4) & 15;
    }

    // Rotate normal into View-Relative space: R_z(+camYaw) * R(q_world) * nLoc
    vec3 nWorld = normalize(quatRotate(vQuat, nLoc));
    float cCam = cos(uCamYawRad);
    float sCam = sin(uCamYawRad);
    vec3 nVR = normalize(vec3(cCam * nWorld.x - sCam * nWorld.y, sCam * nWorld.x + cCam * nWorld.y, nWorld.z));

    if (effMode == 2) {
        oColor = vec4(nVR * 0.5 + 0.5, 1.0);
        oEmissive = vec4(0.0);
        oEntityId = uint(clamp(entId, 0, 255));
        return;
    }
    if (effMode == 3) {
        ivec3 aoDims = ivec3(uGridDims.x, uGridDims.y, clamp(cutZ, 0, uGridDims.z));
        float ao = evalVolumeAoGrid(uGrid3D, uGridMode, aoDims, h.voxel, nLoc, frameIdx * uGridDims.z);
        oColor = vec4(vec3(ao), 1.0);
        oEmissive = vec4(0.0);
        oEntityId = uint(clamp(entId, 0, 255));
        return;
    }

    // 2. Team Color Swap
    vec3 rgb = albedo;
    if (vTeamRgb.a > 0.5 && teamW > 0.02) {
        float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
        float shade = 0.22 + 1.28 * lum;
        float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
        vec3 teamShaded = clamp(vTeamRgb.rgb * shade + vec3(hi), 0.0, 1.0);
        rgb = mix(rgb, teamShaded, teamW);
    }

    // 3. Dynamic Sun + MaterialLUT + Socket Point Lights + RG8 Max-Height Shadow (+Z_w * k_throw)
    vec4 matP = uMaterialLut[clamp(matId, 0, 15)];
    float roughness = matP.x;
    float specStr = matP.y;
    float metallic = matP.z;
    float fresStr = matP.w;

    float ndotl = max(0.0, dot(nVR, uSunDirVR));
    vec3 viewVR = normalize(vec3(0.0, cos(uElevRad), sin(uElevRad)));
    vec3 halfRaw = uSunDirVR + viewVR;
    float halfLen = length(halfRaw);
    vec3 halfV = halfLen > 1e-4 ? (halfRaw / halfLen) : nVR;
    float specPow = mix(64.0, 6.0, roughness);
    float spec = pow(max(0.0, dot(nVR, halfV)), specPow) * specStr * step(0.01, ndotl);
    float fresQ = floor(pow(clamp(1.0 - max(0.0, dot(nVR, viewVR)), 0.0, 1.0), 2.5) * 3.0 + 0.5) / 3.0 * fresStr;

    // Ground-projected 3D shadow lookup (Gate 3.3: + Z_w * k_throw, G > 0 elevated casters only)
    float shadowMul = 1.0;
    if (uShadowStrength > 0.001 && hitWorld.z > 0.25) {
        vec2 gProj = hitWorld.xy + hitWorld.z * uKThrowWorld;
        vec2 relG = gProj - uCamCenter.xy;
        float rxg = relG.x * cos(uCamYawRad) - relG.y * sin(uCamYawRad);
        float ryg = relG.x * sin(uCamYawRad) + relG.y * cos(uCamYawRad);
        vec2 gScreen = vec2(rxg, -ryg * sin(uElevRad));
        vec2 sUv = gScreen * uShadowUvXform.xy + uShadowUvXform.zw;
        if (sUv.x >= 0.0 && sUv.x <= 1.0 && sUv.y >= 0.0 && sUv.y <= 1.0) {
            vec2 sm = texture(uShadowMask, sUv).rg;
            if (sm.g > 0.002 && hitWorld.z < (sm.g * uZShadowMax - 1.25)) {
                shadowMul = 1.0 - uShadowStrength;
            }
        }
    }

    float diffGain = mix(1.0, 0.58, metallic);
    vec3 specCol = mix(uSunColor, uSunColor * rgb, metallic) * (spec * 0.45 * shadowMul);
    vec3 fresCol = mix(vec3(0.75, 0.82, 0.92), rgb, metallic) * (fresQ * 0.35);
    vec3 lit = rgb * (uAmbientColor + uSunColor * (0.38 + 0.82 * ndotl) * shadowMul) * diffGain + specCol + fresCol;

    // View-Relative Socket Point Lights (up to 32)
    vec3 relHit = hitWorld - uCamCenter;
    vec3 hitVR = vec3(cCam * relHit.x - sCam * relHit.y, sCam * relHit.x + cCam * relHit.y, relHit.z);
    vec3 ptAccum = vec3(0.0);
    for (int i = 0; i < 32; i++) {
        if (i >= uPointLightCount) break;
        vec3 toL = uPointLightPosRad[i].xyz - hitVR;
        float dist = length(toL);
        float rad = max(1.0, uPointLightPosRad[i].w);
        if (dist < rad) {
            float atten = 1.0 - (dist / rad);
            atten *= atten;
            float pNdotL = max(0.15, dot(nVR, toL / max(1e-4, dist)));
            vec3 plC = uPointLightColInt[i].rgb * (uPointLightColInt[i].w * atten * pNdotL);
            ptAccum += plC;
            lit += rgb * plC;
            vec3 pHalfRaw = toL / max(1e-4, dist) + viewVR;
            float pHalfLen = length(pHalfRaw);
            vec3 pHalf = pHalfLen > 1e-4 ? (pHalfRaw / pHalfLen) : nVR;
            lit += mix(vec3(1.0), rgb, metallic) * uPointLightColInt[i].rgb * (pow(max(0.0, dot(nVR, pHalf)), specPow) * specStr * uPointLightColInt[i].w * atten * step(0.0, dot(nVR, toL)) * 0.65);
        }
    }

    // sRGB-wrapped Oklab Hue-Shifted Ramp matching Godot 4 Forward+ post-OETF output!
    float ptLum = dot(ptAccum, vec3(0.299, 0.587, 0.114));
    float lEff = clamp(ndotl * shadowMul + ptLum * 0.85, 0.0, 1.0);
    lit = applyOklabHueShiftSrgb(clamp(lit, 0.0, 1.0), lEff, uHueShiftStrength);

    // Gate emissive exemption from directional/AO darkening
    vec3 finalRgb = mix(lit, rgb + rgb * (0.42 * emW), emW);
    finalRgb = clamp(finalRgb, 0.0, 1.0);

    // 5. Optional Oklab 3D-LUT Lock (exempting Emissive > 0.15 & Team > 0.15)
    if (uUseOklabLut && emW <= 0.15 && teamW <= 0.15) {
        finalRgb = texture(uOklabLut, finalRgb * (31.0 / 32.0) + (0.5 / 32.0)).rgb;
    }

    // Optional Tiberian Worlds debug tint: Cyan = Ray-March, Yellow = Handback Slew
    if (uDebugTintMode == 1) {
        vec3 tint = (hbEase > 0.01 && hbEase < 0.99) ? vec3(1.0, 0.88, 0.25) : vec3(0.20, 0.90, 1.0);
        finalRgb = mix(finalRgb, finalRgb * tint + tint * 0.18, 0.55);
    }

    oColor = vec4(finalRgb, 1.0);
    oEmissive = vec4(rgb * emW, emW);
    oEntityId = uint(clamp(entId, 0, 255));
}
