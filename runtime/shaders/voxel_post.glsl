// VoxelStack Studio v1.0 — Ground, 1-DC EntityID+Depth Outline, NEAREST Upscale & Dual-Kawase Emissive Bloom
// Implements Gates 3.3, 3.4 & 4.3 of the frozen contract (v1.0-rc2).
// Clean-Room MIT presenter composite pattern inspired by sp00nznet/tiberiansun-recomp (MIT).

// @STAGE: FULLSCREEN_VERT
#version 300 es
precision highp float;
out vec2 vUv;
void main() {
    vec2 pos = vec2((gl_VertexID == 1) ? 3.0 : -1.0, (gl_VertexID == 2) ? 3.0 : -1.0);
    vUv = pos * 0.5 + 0.5;
    gl_Position = vec4(pos, 0.0, 1.0);
}

// @STAGE: GROUND_FRAG
#version 300 es
precision highp float;
precision highp int;

in vec2 vUv;
layout(location = 0) out vec4 oColor;
layout(location = 1) out vec4 oEmissive;
layout(location = 2) out uint oEntityId;

uniform sampler2D uShadowMask;
uniform vec2 uArtSize;
uniform vec3 uCamCenter;
uniform float uCamYawRad;
uniform float uElevRad;
uniform vec4 uShadowUvXform;
uniform float uShadowStrength;
uniform int uGroundTheme; // 0=studio, 1=desert, 2=concrete, 3=night
uniform vec3 uAmbientColor;
uniform vec3 uSunColor;
uniform int uPointLightCount;
uniform vec4 uPointLightPosRad[32];
uniform vec4 uPointLightColInt[32];

float hash21(vec2 p) {
    p = fract(p * vec2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

void main() {
    vec2 artCoord = gl_FragCoord.xy - 0.5 * uArtSize;
    float sinE = max(0.15, sin(uElevRad));
    // Project screen pixel onto ground plane Z = 0
    float rx = artCoord.x;
    float ry = -artCoord.y / sinE;
    float cY = cos(-uCamYawRad);
    float sY = sin(-uCamYawRad);
    vec2 worldXY = uCamCenter.xy + vec2(cY * rx - sY * ry, sY * rx + cY * ry);

    vec3 baseCol = vec3(0.16, 0.18, 0.21);
    vec2 cell = floor(worldXY / 64.0);
    vec2 f = fract(worldXY / 64.0);
    float gridLine = step(f.x, 0.025) + step(f.y, 0.025);
    float grain = (hash21(floor(worldXY)) - 0.5) * 0.04;

    if (uGroundTheme == 1) {
        // Desert sand
        float wave = sin(worldXY.x * 0.05 + worldXY.y * 0.07) * 0.035;
        baseCol = vec3(0.67, 0.56, 0.40) + vec3(wave + grain);
        baseCol = mix(baseCol, baseCol * 0.90, clamp(gridLine, 0.0, 1.0) * 0.35);
    } else if (uGroundTheme == 2) {
        // Concrete slabs
        baseCol = vec3(0.37, 0.40, 0.43) + vec3(grain * 0.8);
        baseCol = mix(baseCol, vec3(0.18, 0.20, 0.23), clamp(gridLine, 0.0, 1.0) * 0.45);
    } else if (uGroundTheme == 3) {
        // Tactical night steel
        baseCol = vec3(0.10, 0.14, 0.19) + vec3(grain * 0.5);
        baseCol = mix(baseCol, vec3(0.05, 0.08, 0.12), clamp(gridLine, 0.0, 1.0) * 0.55);
    } else {
        // Studio neutral graphite with subtle 64px RTS grid
        float chk = mod(cell.x + cell.y, 2.0);
        baseCol = mix(vec3(0.15, 0.165, 0.19), vec3(0.17, 0.185, 0.215), chk) + vec3(grain * 0.4);
        baseCol = mix(baseCol, vec3(0.24, 0.27, 0.31), clamp(gridLine, 0.0, 1.0) * 0.45);
    }

    // Apply unified RG8 Max-Height Shadow Mask (ground checks R > 0.5!)
    vec2 sUv = artCoord * uShadowUvXform.xy + uShadowUvXform.zw;
    float shadowMul = 1.0;
    if (uShadowStrength > 0.001 && sUv.x >= 0.0 && sUv.x <= 1.0 && sUv.y >= 0.0 && sUv.y <= 1.0) {
        float cov = texture(uShadowMask, sUv).r;
        if (cov > 0.5) shadowMul = 1.0 - uShadowStrength;
    }

    vec3 lit = baseCol * (uAmbientColor + uSunColor * 0.72 * shadowMul);

    // Ground also receives View-Relative Socket Point Lights
    vec3 hitVR = vec3(rx, ry, 0.0);
    for (int i = 0; i < 32; i++) {
        if (i >= uPointLightCount) break;
        vec3 toL = uPointLightPosRad[i].xyz - hitVR;
        float dist = length(toL);
        float rad = max(1.0, uPointLightPosRad[i].w);
        if (dist < rad) {
            float atten = 1.0 - (dist / rad);
            atten *= atten;
            lit += baseCol * uPointLightColInt[i].rgb * (uPointLightColInt[i].w * atten * 0.65);
        }
    }

    gl_FragDepth = 0.9995;
    oColor = vec4(clamp(lit, 0.0, 1.0), 1.0);
    oEmissive = vec4(0.0);
    oEntityId = 0u; // 0 = Ground / Background (Gate 3.4)
}

// @STAGE: OUTLINE_FRAG
#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;

in vec2 vUv;
layout(location = 0) out vec4 oColor;

uniform sampler2D uSceneColor;
uniform sampler2D uSceneDepth;
uniform usampler2D uEntityIdTex;
uniform int uOutlineMode; // 0=off, 1=4n, 2=8n
uniform vec4 uOutlineColor;
uniform vec4 uSelectOutlineColor;
uniform int uViewMode;
uniform float uWipeOffset;
uniform vec2 uArtSize;

void main() {
    ivec2 sz = textureSize(uSceneColor, 0);
    ivec2 px = clamp(ivec2(gl_FragCoord.xy), ivec2(0), sz - ivec2(1));
    vec4 base = texelFetch(uSceneColor, px, 0);
    if (uOutlineMode <= 0 || uViewMode == 1 || uViewMode == 2 || uViewMode == 3) {
        oColor = base;
        return;
    }
    if (uViewMode == 4) {
        vec2 artUv = gl_FragCoord.xy / max(vec2(1.0), uArtSize);
        float diag = fract(artUv.x * 0.75 + (1.0 - artUv.y) * 0.25 + uWipeOffset);
        if (diag >= 0.25) {
            oColor = base;
            return;
        }
    }

    uint myId = texelFetch(uEntityIdTex, px, 0).r;
    float myDepth = texelFetch(uSceneDepth, px, 0).r;

    const ivec2 off4[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
    const ivec2 off8[4] = ivec2[4](ivec2(-1, -1), ivec2(1, -1), ivec2(-1, 1), ivec2(1, 1));

    bool hitOutline = false;
    bool hitSelected = false;

    for (int i = 0; i < 4; i++) {
        ivec2 np = clamp(px + off4[i], ivec2(0), sz - ivec2(1));
        uint nid = texelFetch(uEntityIdTex, np, 0).r;
        if (nid != myId && nid > 0u) {
            float nd = texelFetch(uSceneDepth, np, 0).r;
            // Draw outline on ground (myId==0) OR on farther unit behind closer distinct unit!
            if (myId == 0u || nd < myDepth - 1e-5) {
                hitOutline = true;
                if (nid == 255u) hitSelected = true;
            }
        }
    }
    if (!hitOutline && uOutlineMode >= 2) {
        for (int i = 0; i < 4; i++) {
            ivec2 np = clamp(px + off8[i], ivec2(0), sz - ivec2(1));
            uint nid = texelFetch(uEntityIdTex, np, 0).r;
            if (nid != myId && nid > 0u) {
                float nd = texelFetch(uSceneDepth, np, 0).r;
                if (myId == 0u || nd < myDepth - 1e-5) {
                    hitOutline = true;
                    if (nid == 255u) hitSelected = true;
                }
            }
        }
    }

    if (hitOutline) {
        vec4 oc = hitSelected ? uSelectOutlineColor : uOutlineColor;
        oColor = vec4(mix(base.rgb, oc.rgb, oc.a), 1.0);
    } else {
        oColor = base;
    }
}

// @STAGE: KAWASE_FRAG
#version 300 es
precision highp float;
in vec2 vUv;
layout(location = 0) out vec4 oColor;
uniform sampler2D uSrcTex;
uniform vec2 uTexelSize;
uniform float uOffset;
void main() {
    vec2 d = uTexelSize * uOffset;
    vec4 sum = texture(uSrcTex, vUv) * 4.0;
    sum += texture(uSrcTex, vUv + vec2(-d.x, -d.y));
    sum += texture(uSrcTex, vUv + vec2( d.x, -d.y));
    sum += texture(uSrcTex, vUv + vec2(-d.x,  d.y));
    sum += texture(uSrcTex, vUv + vec2( d.x,  d.y));
    oColor = sum * 0.125;
}

// @STAGE: DISPLAY_COMPOSITE_FRAG
#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;

in vec2 vUv;
layout(location = 0) out vec4 oColor;

uniform sampler2D uArtColorTex;   // NEAREST-filtered Low-Res 1:1 Art-Pixel buffer
uniform sampler2D uBloomTex;      // LINEAR-filtered Dual-Kawase Emissive Bloom
uniform sampler2D uShadowMask;    // Debug inspector
uniform sampler2D uDepthTex;      // Debug inspector
uniform usampler2D uEntityIdTex;  // Debug inspector
uniform float uBloomStrength;
uniform int uInspectMode; // 0=final, 1=shadow_rg, 2=depth, 3=entity_id
uniform int uViewMode;
uniform float uWipeOffset;
uniform vec2 uArtSize;
uniform int uPresenterMode; // 0=nearest, 1=sharp_bilinear, 2=integer, 3=crt_subtle
uniform vec2 uDisplaySize;
uniform float uCrtStrength;

void main() {
    if (uPresenterMode == 0) {
        if (uInspectMode == 1) {
            vec2 sm = texture(uShadowMask, vUv).rg;
            oColor = vec4(sm.r, sm.g, 0.0, 1.0);
            return;
        }
        if (uInspectMode == 2) {
            float d = texture(uDepthTex, vUv).r;
            oColor = vec4(vec3(1.0 - d), 1.0);
            return;
        }
        if (uInspectMode == 3) {
            ivec2 sz = textureSize(uEntityIdTex, 0);
            ivec2 px = clamp(ivec2(vUv * vec2(sz)), ivec2(0), sz - ivec2(1));
            uint eid = texelFetch(uEntityIdTex, px, 0).r;
            if (eid == 0u) { oColor = vec4(0.06, 0.07, 0.09, 1.0); return; }
            if (eid == 255u) { oColor = vec4(0.18, 0.91, 0.42, 1.0); return; }
            float h = fract(float(eid) * 0.6180339887);
            vec3 col = clamp(abs(fract(h + vec3(0.0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
            oColor = vec4(col * 0.85 + 0.15, 1.0);
            return;
        }

        vec3 art = texture(uArtColorTex, vUv).rgb;
        float effBloom = (uViewMode == 2 || uViewMode == 3) ? 0.0 : uBloomStrength;
        if (uViewMode == 4) {
            vec2 safeArt = max(vec2(1.0), uArtSize);
            vec2 artPx = floor(vUv * safeArt);
            vec2 artUv = (artPx + 0.5) / safeArt;
            float diag = fract(artUv.x * 0.75 + (1.0 - artUv.y) * 0.25 + uWipeOffset);
            if (diag >= 0.50) {
                effBloom = 0.0;
            }
            vec2 artUvNextX = (artPx + vec2(1.5, 0.5)) / safeArt;
            vec2 artUvNextY = (artPx + vec2(0.5, 1.5)) / safeArt;
            float dX = fract(artUvNextX.x * 0.75 + (1.0 - artUvNextX.y) * 0.25 + uWipeOffset);
            float dY = fract(artUvNextY.x * 0.75 + (1.0 - artUvNextY.y) * 0.25 + uWipeOffset);
            int b0 = int(floor(diag * 4.0));
            int bX = int(floor(dX * 4.0));
            int bY = int(floor(dY * 4.0));
            if (b0 != bX || b0 != bY) {
                oColor = vec4(0.95, 0.97, 1.0, 1.0);
                return;
            }
        }
        vec3 bloom = texture(uBloomTex, vUv).rgb * effBloom;
        oColor = vec4(clamp(art + bloom, 0.0, 1.0), 1.0);
        return;
    }

    vec2 safeArt = max(vec2(1.0), uArtSize);
    vec2 safeDisp = max(vec2(1.0), uDisplaySize);
    vec2 dispTop = vec2(gl_FragCoord.x, safeDisp.y - gl_FragCoord.y);
    vec2 scaleXY = safeDisp / safeArt;
    float fitS = min(scaleXY.x, scaleXY.y);
    float s = fitS;
    if (uPresenterMode == 2) {
        float sInt = floor(fitS);
        s = (sInt >= 1.0) ? sInt : fitS;
    }
    vec2 rectSz = max(vec2(1.0), floor(safeArt * s + vec2(0.5)));
    vec2 rectPos = floor((safeDisp - rectSz) * 0.5);
    vec2 uvTop = (dispTop - rectPos) / rectSz;
    if (uvTop.x < 0.0 || uvTop.x > 1.0 || uvTop.y < 0.0 || uvTop.y > 1.0) {
        oColor = vec4(0.03, 0.04, 0.055, 1.0);
        return;
    }

    vec2 glUv = vec2(uvTop.x, 1.0 - uvTop.y);
    if (uInspectMode == 1) {
        vec2 sm = texture(uShadowMask, glUv).rg;
        oColor = vec4(sm.r, sm.g, 0.0, 1.0);
        return;
    }
    if (uInspectMode == 2) {
        float d = texture(uDepthTex, glUv).r;
        oColor = vec4(vec3(1.0 - d), 1.0);
        return;
    }
    if (uInspectMode == 3) {
        ivec2 sz = textureSize(uEntityIdTex, 0);
        ivec2 px = clamp(ivec2(glUv * vec2(sz)), ivec2(0), sz - ivec2(1));
        uint eid = texelFetch(uEntityIdTex, px, 0).r;
        if (eid == 0u) { oColor = vec4(0.06, 0.07, 0.09, 1.0); return; }
        if (eid == 255u) { oColor = vec4(0.18, 0.91, 0.42, 1.0); return; }
        float h = fract(float(eid) * 0.6180339887);
        vec3 col = clamp(abs(fract(h + vec3(0.0, 2.0/3.0, 1.0/3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
        oColor = vec4(col * 0.85 + 0.15, 1.0);
        return;
    }

    ivec2 artSz = max(textureSize(uArtColorTex, 0), ivec2(1, 1));
    vec2 texel = glUv * vec2(artSz);
    vec2 p = texel - vec2(0.5);
    vec2 p0 = floor(p);
    vec2 f = p - p0;
    vec2 fw = clamp(vec2(artSz) / max(rectSz, vec2(1.0)), vec2(1e-5), vec2(1.0));
    vec2 w = clamp((f - vec2(0.5)) / fw + vec2(0.5), vec2(0.0), vec2(1.0));
    ivec2 maxI = artSz - ivec2(1);
    ivec2 i0 = clamp(ivec2(p0), ivec2(0), maxI);
    ivec2 i1 = clamp(ivec2(p0) + ivec2(1), ivec2(0), maxI);
    vec3 c00 = texelFetch(uArtColorTex, ivec2(i0.x, i0.y), 0).rgb;
    vec3 c10 = texelFetch(uArtColorTex, ivec2(i1.x, i0.y), 0).rgb;
    vec3 c01 = texelFetch(uArtColorTex, ivec2(i0.x, i1.y), 0).rgb;
    vec3 c11 = texelFetch(uArtColorTex, ivec2(i1.x, i1.y), 0).rgb;
    vec3 art = mix(mix(c00, c10, w.x), mix(c01, c11, w.x), w.y);

    float effBloom = (uViewMode == 2 || uViewMode == 3) ? 0.0 : uBloomStrength;
    if (uViewMode == 4) {
        vec2 artPx = floor(glUv * safeArt);
        vec2 artUv = (artPx + 0.5) / safeArt;
        float diag = fract(artUv.x * 0.75 + (1.0 - artUv.y) * 0.25 + uWipeOffset);
        if (diag >= 0.50) {
            effBloom = 0.0;
        }
        vec2 artUvNextX = (artPx + vec2(1.5, 0.5)) / safeArt;
        vec2 artUvNextY = (artPx + vec2(0.5, 1.5)) / safeArt;
        float dX = fract(artUvNextX.x * 0.75 + (1.0 - artUvNextX.y) * 0.25 + uWipeOffset);
        float dY = fract(artUvNextY.x * 0.75 + (1.0 - artUvNextY.y) * 0.25 + uWipeOffset);
        int b0 = int(floor(diag * 4.0));
        int bX = int(floor(dX * 4.0));
        int bY = int(floor(dY * 4.0));
        if (b0 != bX || b0 != bY) {
            oColor = vec4(0.95, 0.97, 1.0, 1.0);
            return;
        }
    }
    vec3 bloom = texture(uBloomTex, glUv).rgb * effBloom;
    vec3 outCol = clamp(art + bloom, 0.0, 1.0);
    if (uPresenterMode == 3) {
        float scaleY = rectSz.y / max(safeArt.y, 1.0);
        float scanFade = smoothstep(1.0, 2.0, scaleY);
        float scanWave = 0.5 - 0.5 * cos((uvTop.y * safeArt.y) * 6.28318530718);
        float scanMul = 1.0 - clamp(uCrtStrength, 0.0, 0.5) * scanFade * scanWave;
        float ms = 0.07;
        float pxCol = mod(floor(dispTop.x), 3.0);
        vec3 mask = vec3(1.0 - ms, 1.0 - ms, 1.0 + ms * 0.5);
        if (pxCol < 0.5) {
            mask = vec3(1.0 + ms * 0.5, 1.0 - ms, 1.0 - ms);
        } else if (pxCol < 1.5) {
            mask = vec3(1.0 - ms, 1.0 + ms * 0.5, 1.0 - ms);
        }
        vec2 vOff = (uvTop - vec2(0.5)) * 2.0;
        float vig = 1.0 - 0.12 * clamp(dot(vOff, vOff) * 0.5, 0.0, 1.0);
        outCol = clamp(outCol * scanMul * mask * vig, 0.0, 1.0);
    }
    oColor = vec4(outCol, 1.0);
}
