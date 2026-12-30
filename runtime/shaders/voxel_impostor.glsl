// VoxelStack Studio v1.0 — Instanced 2×RGBA8 Impostor Quad & RG8 Shadow Pass Shaders (GLSL ES 3.00)
// Implements Gates 1.1, 3.1, 3.2, 3.3, 3.4 & 4.3 of the frozen contract (v1.0-rc2).

// @STAGE: IMPOSTOR_VERT
#version 300 es
precision highp float;
precision highp int;

layout(location = 0) in vec2 aQuad;          // [0..1]^2 unit quad
layout(location = 1) in vec4 aInstScreen;    // xy = pivot screen pos (art-px, Y-up), zw = cell size (art-px)
layout(location = 2) in vec4 aInstUvRect;    // xy = uvMin, zw = uvSize inside 2048^2 page
layout(location = 3) in vec4 aInstPivotZ;    // xyz = worldPivotPos, w = zMinLocal
layout(location = 4) in vec4 aInstTeamRgb;   // rgb = teamColor, a = useTeam
layout(location = 5) in vec4 aInstMeta;      // x = entityId, y = cellCenterOffsetX, z = cellCenterOffsetY, w = debugFlag

uniform vec2 uArtHalfSize;
uniform vec3 uCamCenter;
uniform vec3 uCamToCam;
uniform vec2 uDepthRange; // (dFar, dNear)

out vec2 vUv;
out vec2 vDeltaScreen; // (dsx, dsy_up) relative to projected pivot in art-px
flat out vec4 vPivotZ;
flat out vec4 vTeamRgb;
flat out vec4 vMeta;
flat out float vPivotDepth;

void main() {
    vec2 localPx = aQuad * aInstScreen.zw - aInstMeta.yz;
    vec2 screenPx = aInstScreen.xy + localPx;
    vec2 ndcXY = screenPx / uArtHalfSize;

    vDeltaScreen = localPx;
    vUv = aInstUvRect.xy + aQuad * aInstUvRect.zw;
    vPivotZ = aInstPivotZ;
    vTeamRgb = aInstTeamRgb;
    vMeta = aInstMeta;
    vPivotDepth = dot(aInstPivotZ.xyz - uCamCenter, uCamToCam);

    float uDepth = clamp((uDepthRange.y - vPivotDepth) / max(1e-4, uDepthRange.y - uDepthRange.x), 0.0, 1.0);
    gl_Position = vec4(ndcXY, uDepth * 2.0 - 1.0, 1.0);
}

// @STAGE: IMPOSTOR_FRAG
#version 300 es
precision highp float;
precision highp int;
precision highp sampler3D;

const float HEIGHT_QUANT_STEP = 0.125;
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

in vec2 vUv;
in vec2 vDeltaScreen;
flat in vec4 vPivotZ;
flat in vec4 vTeamRgb;
flat in vec4 vMeta;
flat in float vPivotDepth;

layout(location = 0) out vec4 oColor;
layout(location = 1) out vec4 oEmissive;
layout(location = 2) out uint oEntityId;

uniform sampler2D uAtlasTex0;
uniform sampler2D uAtlasTex1;
uniform sampler2D uShadowMask;
uniform sampler3D uOklabLut;

uniform vec3 uCamCenter;
uniform vec3 uCamRight;
uniform vec3 uCamToCam;
uniform vec2 uDepthRange; // (dFar, dNear)
uniform float uCamYawRad;
uniform float uElevRad;

uniform vec3 uSunDirVR;
uniform vec3 uSunColor;
uniform vec3 uAmbientColor;
uniform float uShadowStrength;
uniform float uZShadowMax;
uniform vec2 uKThrowWorld;
uniform vec4 uShadowUvXform;
uniform vec4 uMaterialLut[16];
uniform int uPointLightCount;
uniform vec4 uPointLightPosRad[32];
uniform vec4 uPointLightColInt[32];
uniform bool uUseOklabLut;
uniform int uDebugTintMode;
uniform float uHueShiftStrength;
uniform int uDepthSlots;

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

vec3 decodeOctahedral(vec2 enc) {
    vec2 f = enc * 2.0 - 1.0;
    float z = 1.0 - abs(f.x) - abs(f.y);
    if (z < 0.0) {
        vec2 s = vec2(f.x >= 0.0 ? 1.0 : -1.0, f.y >= 0.0 ? 1.0 : -1.0);
        f += (-z) * (-s);
    }
    return normalize(vec3(f, z));
}

void main() {
    vec4 t0 = texture(uAtlasTex0, vUv);
    vec4 t1 = texture(uAtlasTex1, vUv);

    int hLo = int(round(t0.a * 255.0));
    int metaA = int(round(t1.a * 255.0));
    int metaB = int(round(t1.b * 255.0));
    int h12 = ((metaA & 15) << 8) | hLo;
    if (h12 == 0) discard;

    // Gate 3.1: Exact depth & 3D world position recovery from 12-bit Local Z-Height
    float localZ = vPivotZ.w + float(h12 - 1) * HEIGHT_QUANT_STEP;
    float sinE = max(0.15, sin(uElevRad));
    float cosE = cos(uElevRad);
    float deltaYCam = (localZ * cosE - vDeltaScreen.y) / sinE;
    float deltaDCam = (localZ - vDeltaScreen.y * cosE) / sinE;
    float dCam = vPivotDepth + deltaDCam;
    float rawDepth = clamp((uDepthRange.y - dCam) / max(1e-4, uDepthRange.y - uDepthRange.x), 0.0, 1.0);
    int instSlot = int(floor(vMeta.w + 0.5));
    gl_FragDepth = applyDepthBucket(rawDepth, instSlot, uDepthSlots);

    // Exact 3D world position for Socket Point Lights & +Z_w * k_throw Shadow Lookup
    vec2 camHorizF = vec2(sin(uCamYawRad), cos(uCamYawRad));
    vec3 hitWorld = vPivotZ.xyz
                  + vDeltaScreen.x * uCamRight
                  + vec3(deltaYCam * camHorizF.x, deltaYCam * camHorizF.y, localZ);

    vec3 nVR = decodeOctahedral(t1.rg);
    float teamW = float((metaB >> 4) & 15) / 15.0;
    float emW = float(metaB & 15) / 15.0;
    int matId = (metaA >> 4) & 15;

    // 2. Team Color Swap
    vec3 rgb = t0.rgb;
    if (vTeamRgb.a > 0.5 && teamW > 0.02) {
        float lum = dot(rgb, vec3(0.299, 0.587, 0.114));
        float shade = 0.22 + 1.28 * lum;
        float hi = (lum > 0.78) ? ((lum - 0.78) * 0.55) : 0.0;
        vec3 teamShaded = clamp(vTeamRgb.rgb * shade + vec3(hi), 0.0, 1.0);
        rgb = mix(rgb, teamShaded, teamW);
    }

    // 3. View-Relative Sun + MaterialLUT + Socket Point Lights + RG8 Max-Height Shadow
    vec4 matP = uMaterialLut[clamp(matId, 0, 15)];
    float roughness = matP.x;
    float specStr = matP.y;
    float metallic = matP.z;
    float fresStr = matP.w;

    float ndotl = max(0.0, dot(nVR, uSunDirVR));
    vec3 viewVR = normalize(vec3(0.0, cosE, sinE));
    vec3 halfRaw = uSunDirVR + viewVR;
    float halfLen = length(halfRaw);
    vec3 halfV = halfLen > 1e-4 ? (halfRaw / halfLen) : nVR;
    float specPow = mix(64.0, 6.0, roughness);
    float spec = pow(max(0.0, dot(nVR, halfV)), specPow) * specStr * step(0.01, ndotl);
    float fresQ = floor(pow(clamp(1.0 - max(0.0, dot(nVR, viewVR)), 0.0, 1.0), 2.5) * 3.0 + 0.5) / 3.0 * fresStr;

    // Gate 3.3: Ground-projected +Z_w * k_throw shadow check (elevated casters G > 0 only)
    float shadowMul = 1.0;
    if (uShadowStrength > 0.001 && hitWorld.z > 0.25) {
        vec2 gProj = hitWorld.xy + hitWorld.z * uKThrowWorld;
        vec2 relG = gProj - uCamCenter.xy;
        float rxg = relG.x * cos(uCamYawRad) - relG.y * sin(uCamYawRad);
        float ryg = relG.x * sin(uCamYawRad) + relG.y * cos(uCamYawRad);
        vec2 gScreen = vec2(rxg, -ryg * sinE);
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

    // View-Relative Socket Point Lights
    vec3 relHit = hitWorld - uCamCenter;
    float cCam = cos(uCamYawRad);
    float sCam = sin(uCamYawRad);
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

    float ptLum = dot(ptAccum, vec3(0.299, 0.587, 0.114));
    float lEff = clamp(ndotl * shadowMul + ptLum * 0.85, 0.0, 1.0);
    lit = applyOklabHueShiftSrgb(clamp(lit, 0.0, 1.0), lEff, uHueShiftStrength);

    vec3 finalRgb = mix(lit, rgb + rgb * (0.42 * emW), emW);
    finalRgb = clamp(finalRgb, 0.0, 1.0);

    if (uUseOklabLut && emW <= 0.15 && teamW <= 0.15) {
        finalRgb = texture(uOklabLut, finalRgb * (31.0 / 32.0) + (0.5 / 32.0)).rgb;
    }

    // Optional Tiberian Worlds debug tint: Amber = Baked Impostor Cell
    if (uDebugTintMode == 1) {
        vec3 amber = vec3(1.0, 0.72, 0.24);
        finalRgb = mix(finalRgb, finalRgb * amber + amber * 0.12, 0.48);
    }

    oColor = vec4(finalRgb, 1.0);
    oEmissive = vec4(rgb * emW, emW);
    oEntityId = uint(clamp(int(round(vMeta.x)), 0, 255));
}

// @STAGE: SHADOW_QUAD_VERT
#version 300 es
precision highp float;

layout(location = 0) in vec2 aQuad;        // [0..1]^2
layout(location = 1) in vec4 aInstRect;    // xy = ground shadow screen pos (art-px, Y-up), zw = halfSize (art-px)
layout(location = 2) in vec4 aInstUvRect;  // xy = uvMin, zw = uvSize (or negative width for procedural ellipse)
layout(location = 3) in vec4 aInstShadow;  // x = altitudeNorm (0 for GROUND, >0 for ELEVATED), y = sunCamYawRad

uniform vec4 uShadowUvXform; // xy = scale, zw = bias -> [0..1] UV inside asymmetric shadow FBO
uniform float uElevRad;      // camera elevation E (squashes ground Y by -sin(E))

out vec2 vUv;
out vec2 vLocalQuad;
flat out float vAltNorm;
flat out float vUseTex;

void main() {
    vec2 cPos = (aQuad - 0.5) * 2.0;
    float useTex = (aInstUvRect.z > 0.0) ? 1.0 : 0.0;
    vec2 screenPos;
    if (useTex > 0.5) {
        // Rotate Sun-Aligned ground quad offset (du, dv) into camera horizontal ground space
        float du = cPos.x * aInstRect.z;
        float dv = cPos.y * aInstRect.w;
        float cS = cos(aInstShadow.y);
        float sS = sin(aInstShadow.y);
        float drx = du * cS - dv * sS;
        float dry = du * sS + dv * cS;
        screenPos = aInstRect.xy + vec2(drx, -dry * max(0.15, sin(uElevRad)));
    } else {
        screenPos = aInstRect.xy + cPos * aInstRect.zw;
    }
    vec2 sUv = screenPos * uShadowUvXform.xy + uShadowUvXform.zw;
    gl_Position = vec4(sUv * 2.0 - 1.0, 0.0, 1.0);
    vUv = aInstUvRect.xy + aQuad * aInstUvRect.zw;
    vLocalQuad = cPos;
    vAltNorm = aInstShadow.x;
    vUseTex = useTex;
}

// @STAGE: SHADOW_QUAD_FRAG
#version 300 es
precision highp float;

in vec2 vUv;
in vec2 vLocalQuad;
flat in float vAltNorm;
flat in float vUseTex;

layout(location = 0) out vec4 oMask; // RG8 with gl.MAX blend: R = coverage, G = elevated altitude (0 for ground!)

uniform sampler2D uShadowAtlas;

void main() {
    float cov = 0.0;
    if (vUseTex > 0.5) {
        cov = texture(uShadowAtlas, vUv).r;
    } else {
        cov = (dot(vLocalQuad, vLocalQuad) <= 1.0) ? 1.0 : 0.0;
    }
    if (cov < 0.5) discard;
    oMask = vec4(1.0, vAltNorm, 0.0, 1.0);
}

// @STAGE: STRATEGIC_ICON_VERT
#version 300 es
precision highp float;

// Phase 4A: 9/9 Strategic Zoom Instanced Icon Pass (1 drawArraysInstanced for all 150-400+ units!)
layout(location = 0) in vec2 aQuad;        // [0..1]^2
layout(location = 1) in vec4 aInstRect;    // xy = screen center (art-px, Y-up), zw = halfSize (art-px)
layout(location = 2) in vec4 aInstColor;   // rgb = teamColor, a = meltAlpha
layout(location = 3) in vec4 aInstMeta;    // x = iconClass (0=armor,1=air,2=building), y = relHeadingRad, z = selected

uniform vec2 uArtHalfSize;

out vec2 vLocal;
flat out vec4 vColor;
flat out vec4 vMeta;

void main() {
    vec2 cPos = (aQuad - 0.5) * 2.0;
    vec2 screenPx = aInstRect.xy + cPos * aInstRect.zw;
    gl_Position = vec4(screenPx / uArtHalfSize, 0.0, 1.0);
    vLocal = cPos;
    vColor = aInstColor;
    vMeta = aInstMeta;
}

// @STAGE: STRATEGIC_ICON_FRAG
#version 300 es
precision highp float;

in vec2 vLocal;
flat in vec4 vColor;
flat in vec4 vMeta;

layout(location = 0) out vec4 oColor;

float sdBox(vec2 p, vec2 b) {
    vec2 d = abs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float sdDiamond(vec2 p, float r) {
    return (abs(p.x) + abs(p.y)) - r;
}

float sdHex(vec2 p, float r) {
    vec2 q = abs(p);
    return max(q.x * 0.8660254 + q.y * 0.5, q.y) - r;
}

void main() {
    if (vColor.a <= 0.01) discard;
    int iconCls = int(round(vMeta.x));
    float heading = vMeta.y;
    bool isSel = vMeta.z > 0.5;
    vec2 p = vLocal;

    float dOuter = 1.0;
    float dGlyph = 1.0;
    if (iconCls == 1) {
        dOuter = sdDiamond(p, 0.72);
        dGlyph = min(sdBox(p - vec2(0.0, 0.04), vec2(0.38, 0.08)), sdBox(p, vec2(0.10, 0.34)));
    } else if (iconCls == 2) {
        dOuter = sdHex(p, 0.78);
        dGlyph = max(sdBox(p, vec2(0.28, 0.28)), -sdBox(p, vec2(0.14, 0.14)));
    } else {
        dOuter = sdBox(p, vec2(0.68, 0.56)) - 0.08;
        float r = length(vec2(p.x * 0.78, p.y * 1.15));
        dGlyph = max(r - 0.30, -(r - 0.17));
    }

    float dArrow = 1.0;
    if (iconCls != 2) {
        float ch = cos(-heading);
        float sh = sin(-heading);
        vec2 rp = vec2(ch * p.x - sh * p.y, sh * p.x + ch * p.y);
        vec2 ap = rp - vec2(0.0, 0.80);
        dArrow = max(abs(ap.x) * 1.35 + ap.y, -ap.y - 0.16) - 0.12;
    }

    float dShape = min(dOuter, dArrow);
    float borderW = isSel ? 0.14 : 0.11;
    if (dShape > borderW) discard;

    vec3 borderCol = isSel ? vec3(0.20, 0.96, 0.46) : vec3(0.05, 0.07, 0.10);
    vec3 fillCol = mix(vColor.rgb * 0.82, vColor.rgb * 1.12, clamp(p.y * 0.5 + 0.5, 0.0, 1.0));
    vec3 col = borderCol;
    if (dShape <= 0.0) {
        col = (dArrow <= 0.0) ? vec3(0.96, 0.98, 1.0) : fillCol;
        if (dOuter <= 0.0 && dGlyph <= 0.0) col = vec3(0.95, 0.97, 1.0);
    }
    oColor = vec4(clamp(col, 0.0, 1.0), vColor.a);
}
