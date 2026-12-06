#include "gpu_renderer.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <dlfcn.h>

#include <GLES2/gl2ext.h>
#include <hilog/log.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avformat.h>
#include <vector>

#include "selftest_h264.h"

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3211
#define LOG_TAG "XboxPadGPU"

namespace xboxpad {

namespace {

constexpr GLenum kXegExtensions = 0x01U;
constexpr GLenum kXegSpatialUpscaleSharpness = 0x2U;
constexpr const char* kXegSpatialExtensionName = "XEG_spatial_upscale";

double NowMonotonicSec() {
    auto now = std::chrono::steady_clock::now().time_since_epoch();
    return std::chrono::duration<double>(now).count();
}

// Full-screen triangle-strip quad: (pos.x, pos.y, uv.x, uv.y)
constexpr float kFullscreenQuad[16] = {
    -1.0f, -1.0f, 0.0f, 0.0f,
     1.0f, -1.0f, 1.0f, 0.0f,
    -1.0f,  1.0f, 0.0f, 1.0f,
     1.0f,  1.0f, 1.0f, 1.0f,
};

// --- Shaders ---

const char* kQuadVertexEs3 = R"(#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUv;
uniform vec2 uScale;
out vec2 vUv;
void main() {
    gl_Position = vec4(aPos * uScale, 0.0, 1.0);
    vUv = aUv;
}
)";

const char* kOesBlitVertexEs3 = R"(#version 300 es
layout(location = 0) in vec2 aPos;
layout(location = 1) in vec2 aUv;
uniform mat4 uTexMatrix;
uniform float uFlipY;
out vec2 vUv;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vec2 uvIn = vec2(aUv.x, (uFlipY > 0.5) ? (1.0 - aUv.y) : aUv.y);
    vec4 tc = uTexMatrix * vec4(uvIn, 0.0, 1.0);
    vUv = tc.xy;
}
)";

const char* kOesBlitFragEs3 = R"(#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision mediump float;
uniform samplerExternalOES uOesTex;
in vec2 vUv;
out vec4 fragColor;
void main() {
    fragColor = texture(uOesTex, vUv);
}
)";

// Fallback ES 2.0 OES blit for emulators / drivers lacking ESSL3 external image extension
const char* kOesBlitVertexEs2 = R"(#version 100
attribute vec2 aPos;
attribute vec2 aUv;
uniform mat4 uTexMatrix;
uniform float uFlipY;
varying vec2 vUv;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
    vec2 uvIn = vec2(aUv.x, (uFlipY > 0.5) ? (1.0 - aUv.y) : aUv.y);
    vec4 tc = uTexMatrix * vec4(uvIn, 0.0, 1.0);
    vUv = tc.xy;
}
)";

const char* kOesBlitFragEs2 = R"(#version 100
#extension GL_OES_EGL_image_external : require
precision mediump float;
uniform samplerExternalOES uOesTex;
varying vec2 vUv;
void main() {
    gl_FragColor = texture2D(uOesTex, vUv);
}
)";

// Pass A: 4x Luma Downsample (RGBA -> R8 luma pyramid or R8 -> R8)
const char* kDownsampleLumaFrag = R"(#version 300 es
precision mediump float;
uniform sampler2D uSrc;
uniform vec2 uInvDstSize;
uniform float uSrcIsRgb;
in vec2 vUv;
out vec4 fragColor;

float readLuma(vec2 uv) {
    vec4 c = texture(uSrc, uv);
    if (uSrcIsRgb > 0.5) {
        return dot(c.rgb, vec3(0.2126, 0.7152, 0.0722));
    }
    return c.r;
}

void main() {
    vec2 off = 0.25 * uInvDstSize;
    float v = 0.25 * (
        readLuma(vUv + vec2(-off.x, -off.y)) +
        readLuma(vUv + vec2( off.x, -off.y)) +
        readLuma(vUv + vec2(-off.x,  off.y)) +
        readLuma(vUv + vec2( off.x,  off.y))
    );
    fragColor = vec4(v, 0.0, 0.0, 1.0);
}
)";

// Pass B: Symmetric Bidirectional Midpoint Coarse Optical Flow (±6px on L2 = ±96px @ 1080p)
// Matches prevL2(uv - 0.5 * d) against currL2(uv + 0.5 * d) so motion vectors are natively
// anchored at the midpoint frame t=0.5 (optimal for both full-screen pans and moving objects).
const char* kCoarseFlowFrag = R"(#version 300 es
precision highp float;
uniform sampler2D uSrcL2;
uniform sampler2D uDstL2;
uniform vec2 uL2Size;
uniform float uEncodeUnorm;
in vec2 vUv;
out vec4 fragColor;

float sampleL2(sampler2D tex, vec2 uv) {
    return texture(tex, clamp(uv, vec2(0.0), vec2(1.0))).r;
}

void main() {
    vec2 invL2 = 1.0 / max(uL2Size, vec2(1.0));
    vec2 centerUv = (floor(gl_FragCoord.xy) + 0.5) * invL2;

    float bestCost = 1e9;
    float bestDx = 0.0;
    float bestDy = 0.0;

    // 2-step coarse grid across ±6px
    for (int dy = -6; dy <= 6; dy += 2) {
        for (int dx = -6; dx <= 6; dx += 2) {
            vec2 halfStep = 0.5 * vec2(float(dx), float(dy)) * invL2;
            float sad = 0.0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    vec2 off = vec2(float(px), float(py)) * invL2;
                    float a = sampleL2(uSrcL2, centerUv + off - halfStep);
                    float b = sampleL2(uDstL2, centerUv + off + halfStep);
                    sad += abs(a - b);
                }
            }
            float cost = (sad / 9.0) + 0.0022 * float(abs(dx) + abs(dy));
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = float(dx);
                bestDy = float(dy);
            }
        }
    }

    // ±1px refinement around best coarse candidate
    int cx = int(bestDx);
    int cy = int(bestDy);
    for (int oy = -1; oy <= 1; ++oy) {
        for (int ox = -1; ox <= 1; ++ox) {
            if (ox == 0 && oy == 0) continue;
            int dx = clamp(cx + ox, -6, 6);
            int dy = clamp(cy + oy, -6, 6);
            vec2 halfStep = 0.5 * vec2(float(dx), float(dy)) * invL2;
            float sad = 0.0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    vec2 off = vec2(float(px), float(py)) * invL2;
                    float a = sampleL2(uSrcL2, centerUv + off - halfStep);
                    float b = sampleL2(uDstL2, centerUv + off + halfStep);
                    sad += abs(a - b);
                }
            }
            float cost = (sad / 9.0) + 0.0022 * float(abs(dx) + abs(dy));
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = float(dx);
                bestDy = float(dy);
            }
        }
    }

    if (uEncodeUnorm > 0.5) {
        fragColor = vec4(
            clamp(bestDx / 8.0 * 0.5 + 0.5, 0.0, 1.0),
            clamp(bestDy / 8.0 * 0.5 + 0.5, 0.0, 1.0),
            clamp(bestCost, 0.0, 1.0),
            1.0
        );
    } else {
        fragColor = vec4(bestDx, bestDy, bestCost, 1.0);
    }
}
)";

// Pass C: Fine Symmetric Sub-Pixel Optical Flow with Spatial Consistency Guard + Static HUD Lock
const char* kFineFlowFrag = R"(#version 300 es
precision highp float;
uniform sampler2D uPrevL1;
uniform sampler2D uCurrL1;
uniform sampler2D uCoarseFwd;
uniform sampler2D uCoarseBwd;
uniform vec2 uL1Size;
uniform float uEncodeUnorm;
in vec2 vUv;
out vec4 fragColor;

float evalSymSad(int dx, int dy, vec2 centerUv, vec2 invL1) {
    vec2 halfStep = 0.5 * vec2(float(dx), float(dy)) * invL1;
    float sad = 0.0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            vec2 off = vec2(float(px), float(py)) * invL1;
            float a = texture(uPrevL1, clamp(centerUv + off - halfStep, vec2(0.0), vec2(1.0))).r;
            float b = texture(uCurrL1, clamp(centerUv + off + halfStep, vec2(0.0), vec2(1.0))).r;
            sad += abs(a - b);
        }
    }
    return (sad / 9.0) + 0.0003 * float(abs(dx) + abs(dy));
}

void main() {
    vec2 invL1 = 1.0 / max(uL1Size, vec2(1.0));
    vec2 centerUv = (floor(gl_FragCoord.xy) + 0.5) / max(uL1Size * 0.5, vec2(1.0));
    vec2 clampedUv = clamp(centerUv, vec2(0.0), vec2(1.0));

    vec2 rawFwd = texture(uCoarseFwd, clampedUv).xy;
    vec2 rawBwd = texture(uCoarseBwd, clampedUv).xy;
    vec2 midCoarse = (uEncodeUnorm > 0.5) ? ((rawFwd * 2.0 - 1.0) * 8.0) : rawFwd;
    vec2 revCoarse = (uEncodeUnorm > 0.5) ? ((rawBwd * 2.0 - 1.0) * 8.0) : rawBwd;
    vec2 hint = midCoarse * 4.0;

    // Symmetric Forward-Backward consistency at coarse scale: F_mid(p) + B_mid(p) ≈ 0
    float fbErr = length(midCoarse + revCoarse);
    float occlusionGuard = 1.0 - smoothstep(1.2, 4.0, fbErr);

    int hx = int(round(hint.x));
    int hy = int(round(hint.y));

    // Evaluate zero motion first to lock static HUD/UI elements cleanly
    float zeroSad = evalSymSad(0, 0, centerUv, invL1);

    float bestCost = zeroSad;
    int bestDx = 0;
    int bestDy = 0;

    for (int oy = -2; oy <= 2; ++oy) {
        for (int ox = -2; ox <= 2; ++ox) {
            int dx = hx + ox;
            int dy = hy + oy;
            float cost = evalSymSad(dx, dy, centerUv, invL1);
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = dx;
                bestDy = dy;
            }
        }
    }

    // Parabolic sub-pixel refinement around (bestDx, bestDy) without dynamic local array indexing
    float subX = 0.0;
    float subY = 0.0;
    if (zeroSad > 0.014) {
        float cL = evalSymSad(bestDx - 1, bestDy, centerUv, invL1);
        float cR = evalSymSad(bestDx + 1, bestDy, centerUv, invL1);
        float denomX = (cL - 2.0 * bestCost + cR);
        if (abs(denomX) > 1e-4) {
            subX = clamp(0.5 * (cL - cR) / denomX, -0.5, 0.5);
        }
        float cU = evalSymSad(bestDx, bestDy - 1, centerUv, invL1);
        float cD = evalSymSad(bestDx, bestDy + 1, centerUv, invL1);
        float denomY = (cU - 2.0 * bestCost + cD);
        if (abs(denomY) > 1e-4) {
            subY = clamp(0.5 * (cU - cD) / denomY, -0.5, 0.5);
        }
    }

    vec2 mvUV = vec2(0.0);
    if (zeroSad > 0.014) {
        mvUV = vec2((float(bestDx) + subX) * invL1.x, (float(bestDy) + subY) * invL1.y);
    }
    float baseConf = clamp(1.0 - bestCost * 5.0, 0.0, 1.0);
    float conf = baseConf * mix(0.25, 1.0, occlusionGuard);

    if (uEncodeUnorm > 0.5) {
        fragColor = vec4(
            clamp(mvUV.x / 0.125 * 0.5 + 0.5, 0.0, 1.0),
            clamp(mvUV.y / 0.125 * 0.5 + 0.5, 0.0, 1.0),
            clamp(conf, 0.0, 1.0),
            1.0
        );
    } else {
        fragColor = vec4(mvUV.x, mvUV.y, conf, 1.0);
    }
}
)";

// Pass D: Edge-Aware 3x3 Confidence-Weighted Flow Smoothing
const char* kSmoothFlowFrag = R"(#version 300 es
precision highp float;
uniform sampler2D uInFlow;
uniform vec2 uFlowSize;
uniform float uEncodeUnorm;
in vec2 vUv;
out vec4 fragColor;

vec4 decodeFlow(vec4 raw) {
    if (uEncodeUnorm > 0.5) {
        return vec4((raw.xy * 2.0 - 1.0) * 0.125, raw.z, raw.w);
    }
    return raw;
}

vec4 sampleFlow(vec2 uv) {
    return decodeFlow(texture(uInFlow, clamp(uv, vec2(0.0), vec2(1.0))));
}

void main() {
    vec2 invFlow = 1.0 / max(uFlowSize, vec2(1.0));
    vec2 centerUv = (floor(gl_FragCoord.xy) + 0.5) * invFlow;
    vec4 center = sampleFlow(centerUv);

    vec2 accMv = vec2(0.0);
    float accConf = 0.0;
    float accW = 0.0;

    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            vec4 s = sampleFlow(centerUv + vec2(float(dx), float(dy)) * invFlow);
            float spatial = (dx == 0 && dy == 0) ? 2.0 : ((dx == 0 || dy == 0) ? 1.0 : 0.65);
            float diff = length(s.xy - center.xy) * 120.0;
            float rangeW = exp(-diff * diff);
            float wgt = spatial * rangeW * (0.2 + s.z);
            accMv += s.xy * wgt;
            accConf += s.z * wgt;
            accW += wgt;
        }
    }

    vec2 smoothMv = (accW > 1e-4) ? (accMv / accW) : center.xy;
    float smoothConf = (accW > 1e-4) ? (accConf / accW) : center.z;

    if (uEncodeUnorm > 0.5) {
        fragColor = vec4(
            clamp(smoothMv.x / 0.125 * 0.5 + 0.5, 0.0, 1.0),
            clamp(smoothMv.y / 0.125 * 0.5 + 0.5, 0.0, 1.0),
            clamp(smoothConf, 0.0, 1.0),
            1.0
        );
    } else {
        fragColor = vec4(smoothMv.x, smoothMv.y, smoothConf, 1.0);
    }
}
)";

// Shared post-processing snippet (AMD FidelityFX CAS + 8-bit Debanding + Auto-HDR Filmic Tone Mapping)
const char* kPresentCommonGlsl = R"(
float luma709(vec3 rgb) {
    return dot(rgb, vec3(0.2126, 0.7152, 0.0722));
}

float ignNoise(vec2 pixCoord) {
    return fract(52.9829189 * fract(dot(pixCoord, vec2(0.06711056, 0.00583715))));
}

vec3 sampleEnhancedRgb(sampler2D tex, vec2 uv, vec2 texelSize, float sharpenStrength, float debandStrength) {
    vec3 c = texture(tex, uv).rgb;
    float baseY = luma709(c);
    float targetY = baseY;

    if (sharpenStrength > 0.01) {
        float t = luma709(texture(tex, uv + vec2(0.0, -texelSize.y)).rgb);
        float b = luma709(texture(tex, uv + vec2(0.0,  texelSize.y)).rgb);
        float l = luma709(texture(tex, uv + vec2(-texelSize.x, 0.0)).rgb);
        float r = luma709(texture(tex, uv + vec2( texelSize.x, 0.0)).rgb);
        float mn = min(baseY, min(min(t, b), min(l, r)));
        float mx = max(baseY, max(max(t, b), max(l, r)));
        float amp = sqrt(clamp(min(mn, 1.0 - mx) / max(mx, 1e-4), 0.0, 1.0));
        float peak = mix(-0.125, -0.20, sharpenStrength);
        float w = amp * peak * sharpenStrength;
        targetY = clamp((baseY + w * (t + b + l + r)) / (1.0 + 4.0 * w), 0.0, 1.0);
    }

    if (debandStrength > 0.01) {
        vec2 pix = uv / max(texelSize, vec2(1e-5));
        float h = ignNoise(pix);
        float angle = h * 6.2831853;
        float radius = mix(5.0, 11.0, ignNoise(pix + vec2(17.3, 31.7)));
        vec2 dir1 = vec2(cos(angle), sin(angle)) * radius * texelSize;
        vec2 dir2 = vec2(-dir1.y, dir1.x);

        float y1 = luma709(texture(tex, uv + dir1).rgb);
        float y2 = luma709(texture(tex, uv - dir1).rgb);
        float y3 = luma709(texture(tex, uv + dir2).rgb);
        float y4 = luma709(texture(tex, uv - dir2).rgb);
        float maxDiff = max(max(abs(y1 - targetY), abs(y2 - targetY)), max(abs(y3 - targetY), abs(y4 - targetY)));
        float bandWeight = (1.0 - smoothstep(0.014, 0.030, maxDiff)) * debandStrength;
        float avg = 0.25 * (y1 + y2 + y3 + y4);
        float dither = (h - 0.5) * (1.0 / 255.0) * bandWeight;
        targetY = clamp(mix(targetY, avg, bandWeight * 0.72) + dither, 0.0, 1.0);
    }

    float deltaY = targetY - baseY;
    return clamp(c + vec3(deltaY), 0.0, 1.0);
}

vec3 srgbToLinear(vec3 c) {
    vec3 safeC = max(c, vec3(0.0));
    vec3 lo = safeC / 12.92;
    vec3 hi = pow((safeC + 0.055) / 1.055, vec3(2.4));
    return mix(hi, lo, step(safeC, vec3(0.04045)));
}

vec3 linearToSrgb(vec3 c) {
    vec3 safeC = clamp(c, vec3(0.0), vec3(1.0));
    vec3 lo = safeC * 12.92;
    vec3 hi = 1.055 * pow(safeC, vec3(1.0 / 2.4)) - 0.055;
    return mix(hi, lo, step(safeC, vec3(0.0031308)));
}

vec3 applyAutoHdrFilmic(vec3 srgb, vec4 hdrParams) {
    // hdrParams: x=active, y=contrast, z=saturation, w=boost
    if (hdrParams.x < 0.5) {
        return srgb;
    }
    vec3 lin = srgbToLinear(srgb);
    lin = pow(max(lin, vec3(0.0)), vec3(hdrParams.y));
    float luma = max(luma709(lin), 1e-5);
    lin = max(mix(vec3(luma), lin, hdrParams.z), vec3(0.0));
    luma = max(luma709(lin), 1e-5);
    float boost = hdrParams.w;
    float shoulder = luma * (1.0 + boost) / (1.0 + boost * luma);
    lin = clamp(lin * (shoulder / luma), vec3(0.0), vec3(1.0));
    return linearToSrgb(lin);
}
)";

std::string BuildPresentRealFrag() {
    return std::string("#version 300 es\nprecision mediump float;\n") +
           "uniform sampler2D uCurrTex;\n"
           "uniform vec2 uTexelSize;\n"
           "uniform float uSharpenStrength;\n"
           "uniform float uDebandStrength;\n"
           "uniform vec4 uHdrParams;\n"
           "in vec2 vUv;\n"
           "out vec4 fragColor;\n" +
           kPresentCommonGlsl +
           R"(
void main() {
    vec3 rgb = sampleEnhancedRgb(uCurrTex, vUv, uTexelSize, uSharpenStrength, uDebandStrength);
    rgb = applyAutoHdrFilmic(rgb, uHdrParams);
    fragColor = vec4(rgb, 1.0);
}
)";
}

std::string BuildPresentInterpFrag() {
    return std::string("#version 300 es\nprecision highp float;\n") +
           "uniform sampler2D uCurrTex;\n"
           "uniform sampler2D uPrevTex;\n"
           "uniform sampler2D uFlowTex;\n"
           "uniform vec2 uTexelSize;\n"
           "uniform float uSharpenStrength;\n"
           "uniform float uDebandStrength;\n"
           "uniform vec4 uHdrParams;\n"
           "uniform float uPhase;\n"
           "uniform float uDecodeUnorm;\n"
           "in vec2 vUv;\n"
           "out vec4 fragColor;\n" +
           kPresentCommonGlsl +
           R"(
void main() {
    vec4 mvRaw = texture(uFlowTex, vUv);
    vec2 mv = (uDecodeUnorm > 0.5) ? ((mvRaw.xy * 2.0 - 1.0) * 0.125) : mvRaw.xy;
    float conf = mvRaw.z;

    float phase = clamp(uPhase, 0.08, 0.92);
    vec2 uvPrev = clamp(vUv - phase * mv, vec2(0.0), vec2(1.0));
    vec2 uvCurr = clamp(vUv + (1.0 - phase) * mv, vec2(0.0), vec2(1.0));

    vec3 rgbPrev = sampleEnhancedRgb(uPrevTex, uvPrev, uTexelSize, uSharpenStrength, uDebandStrength);
    vec3 rgbCurr = sampleEnhancedRgb(uCurrTex, uvCurr, uTexelSize, uSharpenStrength, uDebandStrength);
    vec3 rgbExactPrev = sampleEnhancedRgb(uPrevTex, vUv, uTexelSize, uSharpenStrength, uDebandStrength);
    vec3 rgbExactCurr = sampleEnhancedRgb(uCurrTex, vUv, uTexelSize, uSharpenStrength, uDebandStrength);

    // Photometric occlusion / scene-cut guard + non-destructive static HUD lock
    float staticDiff = length(rgbExactPrev - rgbExactCurr);
    float warpDiff = length(rgbPrev - rgbCurr);
    float consistency = 1.0 - smoothstep(0.12, 0.38, warpDiff);
    float hudMismatch = smoothstep(0.03, 0.14, warpDiff - staticDiff)
        * (1.0 - smoothstep(0.012, 0.045, staticDiff));
    float blendW = conf * consistency * (1.0 - hudMismatch);

    vec3 nearestReal = (phase < 0.5) ? rgbExactPrev : rgbExactCurr;
    vec3 blended = mix(rgbPrev, rgbCurr, phase);
    vec3 outRgb = mix(nearestReal, blended, blendW);
    outRgb = applyAutoHdrFilmic(outRgb, uHdrParams);
    fragColor = vec4(outRgb, 1.0);
}
)";
}

void CreateTextureAndFbo(
    int32_t width,
    int32_t height,
    GLint internalFmt,
    GLenum format,
    GLenum type,
    GLuint& outTex,
    GLuint& outFbo
) {
    glGenTextures(1, &outTex);
    glBindTexture(GL_TEXTURE_2D, outTex);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glTexImage2D(GL_TEXTURE_2D, 0, internalFmt, width, height, 0, format, type, nullptr);

    glGenFramebuffers(1, &outFbo);
    glBindFramebuffer(GL_FRAMEBUFFER, outFbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, outTex, 0);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glBindTexture(GL_TEXTURE_2D, 0);
}

void DeleteTextureAndFbo(GLuint& tex, GLuint& fbo) {
    if (fbo != 0) {
        glDeleteFramebuffers(1, &fbo);
        fbo = 0;
    }
    if (tex != 0) {
        glDeleteTextures(1, &tex);
        tex = 0;
    }
}

void ResetFullscreenPassGlState() {
    // OH_NativeImage_UpdateSurfaceImage() and platform GL drivers may enable GL_BLEND or scissor
    // on the current EGL context; always sanitize state before fullscreen FBO/present passes.
    glDisable(GL_BLEND);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_STENCIL_TEST);
    glDisable(GL_CULL_FACE);
    glDisable(GL_SCISSOR_TEST);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
}

bool TestRgba16fRenderable() {
    // Use universally spec-compliant packed GL_RGBA8 for optical flow textures:
    // halves GPU memory bandwidth, supports hardware GL_LINEAR filtering everywhere,
    // and avoids half-float FBO texture-sampling quirks across mobile GPUs & emulators.
    return false;
}

} // namespace

// --- Static Hardware Capability Prober ---

HardwareCapabilities GpuVideoRenderer::ProbeHardwareCapabilities() {
    static std::once_flag probeOnce;
    static HardwareCapabilities cached{};

    std::call_once(probeOnce, []() {
        // 1. Hardware H.264 Decoder & Low-Latency Feature Probe (AVCodecKit)
        OH_AVCapability* hwCap = OH_AVCodec_GetCapabilityByCategory(
            OH_AVCODEC_MIMETYPE_VIDEO_AVC, false, HARDWARE
        );
        if (hwCap != nullptr) {
            cached.hwDecoderAvailable = OH_AVCapability_IsHardware(hwCap);
            const char* name = OH_AVCapability_GetName(hwCap);
            if (name != nullptr) {
                cached.hwDecoderName = name;
            }
            cached.hwLowLatencySupported = OH_AVCapability_IsFeatureSupported(hwCap, VIDEO_LOW_LATENCY);
        } else {
            OH_AVCapability* anyCap = OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_AVC, false);
            if (anyCap != nullptr) {
                cached.hwDecoderAvailable = OH_AVCapability_IsHardware(anyCap);
                const char* name = OH_AVCapability_GetName(anyCap);
                if (name != nullptr) {
                    cached.hwDecoderName = name;
                }
                cached.hwLowLatencySupported = OH_AVCapability_IsFeatureSupported(anyCap, VIDEO_LOW_LATENCY);
            }
        }

        // 2. Dynamic probe for HMS Graphics Accelerate Kit & OpenHarmony VPE
        if (void* fgLib = dlopen("libframegeneration.so", RTLD_LAZY)) {
            if (dlsym(fgLib, "HMS_FG_CreateContext_GLES") != nullptr) {
                cached.hmsFrameGenAvailable = true;
            }
            dlclose(fgLib);
        }
        if (void* vpeLib = dlopen("libvideo_processing.so", RTLD_LAZY)) {
            if (dlsym(vpeLib, "OH_VideoProcessing_Create") != nullptr) {
                cached.vpeDetailEnhancerAvailable = true;
            }
            dlclose(vpeLib);
        }

        // 3. Lightweight offscreen EGL Pbuffer probe for GLES 3.0 + GPU name + XEngine extensions
        EGLDisplay prevDisp = eglGetCurrentDisplay();
        EGLContext prevCtx = eglGetCurrentContext();
        EGLSurface prevDraw = eglGetCurrentSurface(EGL_DRAW);
        EGLSurface prevRead = eglGetCurrentSurface(EGL_READ);

        EGLDisplay disp = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (disp != EGL_NO_DISPLAY && eglInitialize(disp, nullptr, nullptr)) {
            const EGLint cfgAttribs[] = {
                EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
                EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
                EGL_RED_SIZE, 8,
                EGL_GREEN_SIZE, 8,
                EGL_BLUE_SIZE, 8,
                EGL_ALPHA_SIZE, 8,
                EGL_NONE
            };
            EGLConfig cfg = nullptr;
            EGLint numCfg = 0;
            if (eglChooseConfig(disp, cfgAttribs, &cfg, 1, &numCfg) && numCfg > 0) {
                const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
                const EGLint pbAttribs[] = {EGL_WIDTH, 16, EGL_HEIGHT, 16, EGL_NONE};
                EGLContext ctx = eglCreateContext(disp, cfg, EGL_NO_CONTEXT, ctxAttribs);
                EGLSurface pbuf = eglCreatePbufferSurface(disp, cfg, pbAttribs);
                if (ctx != EGL_NO_CONTEXT && pbuf != EGL_NO_SURFACE && eglMakeCurrent(disp, pbuf, pbuf, ctx)) {
                    cached.gles3Available = true;
                    const GLubyte* vendor = glGetString(GL_VENDOR);
                    const GLubyte* renderer = glGetString(GL_RENDERER);
                    const GLubyte* version = glGetString(GL_VERSION);
                    if (vendor != nullptr) cached.gpuVendor = reinterpret_cast<const char*>(vendor);
                    if (renderer != nullptr) cached.gpuRenderer = reinterpret_cast<const char*>(renderer);
                    if (version != nullptr) cached.gpuVersion = reinterpret_cast<const char*>(version);
                    cached.floatFlowSupported = TestRgba16fRenderable();

                    // Probe Huawei XEngine spatial upscale extension inside active GLES3 context
                    if (void* xegLib = dlopen("libxengine.so", RTLD_LAZY)) {
                        auto getStr = reinterpret_cast<const GLubyte* (*)(GLenum)>(
                            dlsym(xegLib, "HMS_XEG_GetString")
                        );
                        auto renderFn = dlsym(xegLib, "HMS_XEG_RenderSpatialUpscale");
                        if (getStr != nullptr && renderFn != nullptr) {
                            const GLubyte* ext = getStr(kXegExtensions);
                            if (ext != nullptr &&
                                std::strstr(reinterpret_cast<const char*>(ext), kXegSpatialExtensionName) != nullptr) {
                                cached.xengineSpatialAvailable = true;
                            }
                        }
                        dlclose(xegLib);
                    }
                }
                eglMakeCurrent(disp, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
                if (pbuf != EGL_NO_SURFACE) eglDestroySurface(disp, pbuf);
                if (ctx != EGL_NO_CONTEXT) eglDestroyContext(disp, ctx);
            }
            if (prevDisp != EGL_NO_DISPLAY && prevCtx != EGL_NO_CONTEXT) {
                eglMakeCurrent(prevDisp, prevDraw, prevRead, prevCtx);
            }
        }

        // 4. Native VSync availability
        OH_NativeVSync* vsync = OH_NativeVSync_Create("XboxPadProbe", 12);
        if (vsync != nullptr) {
            cached.nativeVSyncAvailable = true;
            OH_NativeVSync_Destroy(vsync);
        }

        OH_LOG_INFO(
            LOG_APP,
            "HW Probe: vdec=%{public}s(hw=%{public}d,ll=%{public}d) gpu=%{public}s gles3=%{public}d "
            "fp16flow=%{public}d xeg=%{public}d fg=%{public}d vpe=%{public}d",
            cached.hwDecoderName.c_str(),
            cached.hwDecoderAvailable ? 1 : 0,
            cached.hwLowLatencySupported ? 1 : 0,
            cached.gpuRenderer.c_str(),
            cached.gles3Available ? 1 : 0,
            cached.floatFlowSupported ? 1 : 0,
            cached.xengineSpatialAvailable ? 1 : 0,
            cached.hmsFrameGenAvailable ? 1 : 0,
            cached.vpeDetailEnhancerAvailable ? 1 : 0
        );
    });

    return cached;
}

// --- Instance Lifecycle ---

GpuVideoRenderer::GpuVideoRenderer() = default;

GpuVideoRenderer::~GpuVideoRenderer() {
    DetachDisplayWindow();
}

bool GpuVideoRenderer::AttachDisplayWindow(OHNativeWindow* displayWindow, int32_t videoWidth, int32_t videoHeight) {
    DetachDisplayWindow();
    if (displayWindow == nullptr) {
        return false;
    }

    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        if (videoWidth > 0) videoWidth_ = videoWidth;
        if (videoHeight > 0) videoHeight_ = videoHeight;
        initDone_ = false;
        initSuccess_ = false;
        stopRequested_.store(false, std::memory_order_release);
    }

    renderThread_ = std::thread(&GpuVideoRenderer::RenderThreadMain, this, displayWindow, videoWidth_, videoHeight_);

    std::unique_lock<std::mutex> lock(stateMutex_);
    wakeCv_.wait(lock, [this]() { return initDone_; });
    bool ok = initSuccess_;
    lock.unlock();

    if (!ok) {
        DetachDisplayWindow();
    }
    return ok;
}

void GpuVideoRenderer::DetachDisplayWindow() {
    stopRequested_.store(true, std::memory_order_release);
    wakeCv_.notify_all();
    if (renderThread_.joinable()) {
        renderThread_.join();
    }
    running_.store(false, std::memory_order_release);
    decoderInputWindow_ = nullptr;
}

OHNativeWindow* GpuVideoRenderer::GetDecoderInputWindow() const {
    return running_.load(std::memory_order_acquire) ? decoderInputWindow_ : nullptr;
}

void GpuVideoRenderer::UpdateVideoSize(int32_t width, int32_t height) {
    if (width <= 0 || height <= 0) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        videoWidth_ = width;
        videoHeight_ = height;
    }
    redrawRequested_.store(true, std::memory_order_release);
    wakeCv_.notify_one();
}

void GpuVideoRenderer::ResetStreamState() {
    resetRequested_.store(true, std::memory_order_release);
    presentedFrames_.store(0, std::memory_order_relaxed);
    interpolatedFrames_.store(0, std::memory_order_relaxed);
    measuredDisplayFps_.store(0.0, std::memory_order_relaxed);
    interpolationActive_.store(false, std::memory_order_relaxed);
    wakeCv_.notify_one();
}

void GpuVideoRenderer::UpdateEnhancementConfig(const VideoEnhancementConfig& config) {
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        config_ = config;
    }
    redrawRequested_.store(true, std::memory_order_release);
    wakeCv_.notify_one();
}

VideoEnhancementConfig GpuVideoRenderer::GetEnhancementConfig() const {
    std::lock_guard<std::mutex> lock(stateMutex_);
    return config_;
}

GpuRenderTelemetry GpuVideoRenderer::GetTelemetry() const {
    GpuRenderTelemetry t{};
    t.displayFps = measuredDisplayFps_.load(std::memory_order_relaxed);
    t.displayHz = measuredDisplayHz_.load(std::memory_order_relaxed);
    t.interpolationActive = interpolationActive_.load(std::memory_order_relaxed);
    t.xengineActive = xengineActive_.load(std::memory_order_relaxed);
    t.presentedFrames = presentedFrames_.load(std::memory_order_relaxed);
    t.interpolatedFrames = interpolatedFrames_.load(std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(stateMutex_);
    t.accelBackend = accelBackendLocked_;
    return t;
}

bool GpuVideoRenderer::IsRunning() const {
    return running_.load(std::memory_order_acquire);
}

// --- Static Callbacks ---

void GpuVideoRenderer::OnNativeImageFrameAvailable(void* context) {
    if (context == nullptr) return;
    auto* self = reinterpret_cast<GpuVideoRenderer*>(context);
    self->frameAvailableFlag_.store(true, std::memory_order_release);
    self->wakeCv_.notify_one();
}

void GpuVideoRenderer::OnNativeVSyncCallback(long long timestampNs, void* data) {
    if (data == nullptr) return;
    auto* self = reinterpret_cast<GpuVideoRenderer*>(data);
    self->lastVSyncTimestampNs_.store(static_cast<int64_t>(timestampNs), std::memory_order_relaxed);
    self->vsyncTickFlag_.store(true, std::memory_order_release);
    self->wakeCv_.notify_one();
}

// --- GL / EGL Initialization ---

GLuint GpuVideoRenderer::CompileProgram(const char* vsSrc, const char* fsSrc, const char* label) {
    auto compileShader = [&](GLenum type, const char* src) -> GLuint {
        GLuint sh = glCreateShader(type);
        if (sh == 0) return 0;
        glShaderSource(sh, 1, &src, nullptr);
        glCompileShader(sh);
        GLint ok = GL_FALSE;
        glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
        if (!ok) {
            char logBuf[512] = {0};
            glGetShaderInfoLog(sh, sizeof(logBuf) - 1, nullptr, logBuf);
            OH_LOG_ERROR(LOG_APP, "Shader %{public}s (type=%{public}u) compile failed: %{public}s",
                         label, type, logBuf);
            glDeleteShader(sh);
            return 0;
        }
        return sh;
    };

    GLuint vs = compileShader(GL_VERTEX_SHADER, vsSrc);
    if (vs == 0) return 0;
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, fsSrc);
    if (fs == 0) {
        glDeleteShader(vs);
        return 0;
    }

    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs);
    glAttachShader(prog, fs);
    glBindAttribLocation(prog, 0, "aPos");
    glBindAttribLocation(prog, 1, "aUv");
    glLinkProgram(prog);
    glDeleteShader(vs);
    glDeleteShader(fs);

    GLint linked = GL_FALSE;
    glGetProgramiv(prog, GL_LINK_STATUS, &linked);
    if (!linked) {
        char logBuf[512] = {0};
        glGetProgramInfoLog(prog, sizeof(logBuf) - 1, nullptr, logBuf);
        OH_LOG_ERROR(LOG_APP, "Program %{public}s link failed: %{public}s", label, logBuf);
        glDeleteProgram(prog);
        return 0;
    }
    return prog;
}

void GpuVideoRenderer::LoadXEngineFunctions() {
    xengine_.handle = dlopen("libxengine.so", RTLD_LAZY);
    if (xengine_.handle == nullptr) {
        return;
    }
    xengine_.getString = reinterpret_cast<const GLubyte* (*)(GLenum)>(dlsym(xengine_.handle, "HMS_XEG_GetString"));
    xengine_.setParam = reinterpret_cast<void (*)(GLenum, GLvoid*)>(
        dlsym(xengine_.handle, "HMS_XEG_SpatialUpscaleParameter")
    );
    xengine_.render = reinterpret_cast<void (*)(GLuint)>(dlsym(xengine_.handle, "HMS_XEG_RenderSpatialUpscale"));

    if (xengine_.getString != nullptr && xengine_.setParam != nullptr && xengine_.render != nullptr) {
        const GLubyte* ext = xengine_.getString(kXegExtensions);
        if (ext != nullptr &&
            std::strstr(reinterpret_cast<const char*>(ext), kXegSpatialExtensionName) != nullptr) {
            xengine_.spatialSupported = true;
            OH_LOG_INFO(LOG_APP, "Huawei XEngine GPU Spatial Upscaling enabled (%{public}s)",
                        reinterpret_cast<const char*>(ext));
        }
    }
}

bool GpuVideoRenderer::InitEglAndShaders(OHNativeWindow* displayWindow) {
    eglDisplay_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (eglDisplay_ == EGL_NO_DISPLAY) {
        OH_LOG_ERROR(LOG_APP, "eglGetDisplay failed");
        return false;
    }
    EGLint major = 0, minor = 0;
    if (!eglInitialize(eglDisplay_, &major, &minor)) {
        OH_LOG_ERROR(LOG_APP, "eglInitialize failed: 0x%{public}x", eglGetError());
        return false;
    }

    const EGLint attribs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLint numConfigs = 0;
    if (!eglChooseConfig(eglDisplay_, attribs, &eglConfig_, 1, &numConfigs) || numConfigs <= 0) {
        OH_LOG_ERROR(LOG_APP, "eglChooseConfig(ES3) failed: 0x%{public}x", eglGetError());
        return false;
    }

    const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    eglContext_ = eglCreateContext(eglDisplay_, eglConfig_, EGL_NO_CONTEXT, ctxAttribs);
    if (eglContext_ == EGL_NO_CONTEXT) {
        OH_LOG_ERROR(LOG_APP, "eglCreateContext(ES3) failed: 0x%{public}x", eglGetError());
        return false;
    }

    eglSurface_ = eglCreateWindowSurface(
        eglDisplay_, eglConfig_, reinterpret_cast<EGLNativeWindowType>(displayWindow), nullptr
    );
    if (eglSurface_ == EGL_NO_SURFACE) {
        OH_LOG_ERROR(LOG_APP, "eglCreateWindowSurface failed: 0x%{public}x", eglGetError());
        return false;
    }

    if (!eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_)) {
        OH_LOG_ERROR(LOG_APP, "eglMakeCurrent failed: 0x%{public}x", eglGetError());
        return false;
    }

    // Non-blocking swap paced by OH_NativeVSync (avoid double-VSync blocking stalls)
    eglSwapInterval(eglDisplay_, 0);

    // Geometry VAO/VBO
    glGenVertexArrays(1, &quadVao_);
    glGenBuffers(1, &quadVbo_);
    glBindVertexArray(quadVao_);
    glBindBuffer(GL_ARRAY_BUFFER, quadVbo_);
    glBufferData(GL_ARRAY_BUFFER, sizeof(kFullscreenQuad), kFullscreenQuad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(0));
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(2 * sizeof(float)));
    glBindVertexArray(0);

    // Compile OES Blit program (prefer ESSL3, gracefully fallback to ESSL1 for emulators)
    progOesBlit_ = CompileProgram(kOesBlitVertexEs3, kOesBlitFragEs3, "OesBlitES3");
    oesProgIsEs2_ = false;
    if (progOesBlit_ == 0) {
        progOesBlit_ = CompileProgram(kOesBlitVertexEs2, kOesBlitFragEs2, "OesBlitES2");
        oesProgIsEs2_ = true;
    }
    if (progOesBlit_ == 0) {
        return false;
    }

    // Compile Optical Flow & Post-Processing programs
    std::string presentRealSrc = BuildPresentRealFrag();
    std::string presentInterpSrc = BuildPresentInterpFrag();

    progDownsample_ = CompileProgram(kQuadVertexEs3, kDownsampleLumaFrag, "Downsample4x");
    progCoarseFlow_ = CompileProgram(kQuadVertexEs3, kCoarseFlowFrag, "CoarseFlow");
    progFineFlow_ = CompileProgram(kQuadVertexEs3, kFineFlowFrag, "FineFlow");
    progSmoothFlow_ = CompileProgram(kQuadVertexEs3, kSmoothFlowFrag, "SmoothFlow");
    progPresentReal_ = CompileProgram(kQuadVertexEs3, presentRealSrc.c_str(), "PresentReal");
    progPresentInterp_ = CompileProgram(kQuadVertexEs3, presentInterpSrc.c_str(), "PresentInterp");

    if (progPresentReal_ == 0) {
        return false;
    }

    useFloatFlow_ = TestRgba16fRenderable();
    LoadXEngineFunctions();

    // Create zero-copy OH_NativeImage bound to GL_TEXTURE_EXTERNAL_OES
    glGenTextures(1, &oesTexture_);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTexture_);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);

    nativeImage_ = OH_NativeImage_Create(oesTexture_, GL_TEXTURE_EXTERNAL_OES);
    if (nativeImage_ == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_NativeImage_Create failed");
        return false;
    }

    OH_OnFrameAvailableListener listener{};
    listener.context = this;
    listener.onFrameAvailable = &GpuVideoRenderer::OnNativeImageFrameAvailable;
    OH_NativeImage_SetOnFrameAvailableListener(nativeImage_, listener);

    decoderInputWindow_ = OH_NativeImage_AcquireNativeWindow(nativeImage_);
    if (decoderInputWindow_ == nullptr) {
        OH_LOG_ERROR(LOG_APP, "OH_NativeImage_AcquireNativeWindow failed");
        return false;
    }

    nativeVSync_ = OH_NativeVSync_Create("XboxPadGPU", 10);
    if (nativeVSync_ != nullptr) {
        RequestNextVSync();
    }

    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        if (xengine_.spatialSupported) {
            accelBackendLocked_ = useFloatFlow_ ? "XEngine + GLES3 FP16 光流" : "XEngine + GLES3 光流";
        } else {
            accelBackendLocked_ = useFloatFlow_ ? "GLES3 FP16 双向光流" : "GLES3 双向光流";
        }
    }

    OH_LOG_INFO(LOG_APP, "Zero-copy GPU pipeline ready: fp16Flow=%{public}d xengine=%{public}d oesEs2=%{public}d",
                useFloatFlow_ ? 1 : 0, xengine_.spatialSupported ? 1 : 0, oesProgIsEs2_ ? 1 : 0);
    return true;
}

void GpuVideoRenderer::ShutdownEglAndResources() {
    if (nativeVSync_ != nullptr) {
        OH_NativeVSync_Destroy(nativeVSync_);
        nativeVSync_ = nullptr;
        vsyncRequested_ = false;
    }

    if (nativeImage_ != nullptr) {
        OH_NativeImage_UnsetOnFrameAvailableListener(nativeImage_);
        OH_NativeImage_Destroy(&nativeImage_);
        nativeImage_ = nullptr;
        decoderInputWindow_ = nullptr;
    }

    if (eglDisplay_ != EGL_NO_DISPLAY && eglContext_ != EGL_NO_CONTEXT && eglSurface_ != EGL_NO_SURFACE) {
        eglMakeCurrent(eglDisplay_, eglSurface_, eglSurface_, eglContext_);

        DestroyXEngineTarget();
        DestroyOpticalFlowTargets();
        DestroyFramePool();

        if (oesTexture_ != 0) { glDeleteTextures(1, &oesTexture_); oesTexture_ = 0; }
        auto delProg = [](GLuint& p) { if (p != 0) { glDeleteProgram(p); p = 0; } };
        delProg(progOesBlit_);
        delProg(progDownsample_);
        delProg(progCoarseFlow_);
        delProg(progFineFlow_);
        delProg(progSmoothFlow_);
        delProg(progPresentReal_);
        delProg(progPresentInterp_);
        if (quadVbo_ != 0) { glDeleteBuffers(1, &quadVbo_); quadVbo_ = 0; }
        if (quadVao_ != 0) { glDeleteVertexArrays(1, &quadVao_); quadVao_ = 0; }

        eglMakeCurrent(eglDisplay_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }

    if (xengine_.handle != nullptr) {
        dlclose(xengine_.handle);
        xengine_ = XEngineFuncs{};
    }

    if (eglSurface_ != EGL_NO_SURFACE && eglDisplay_ != EGL_NO_DISPLAY) {
        eglDestroySurface(eglDisplay_, eglSurface_);
        eglSurface_ = EGL_NO_SURFACE;
    }
    if (eglContext_ != EGL_NO_CONTEXT && eglDisplay_ != EGL_NO_DISPLAY) {
        eglDestroyContext(eglDisplay_, eglContext_);
        eglContext_ = EGL_NO_CONTEXT;
    }
    eglDisplay_ = EGL_NO_DISPLAY;
    eglConfig_ = nullptr;
}

// --- Offscreen Texture Pools ---

bool GpuVideoRenderer::EnsureFramePool(int32_t width, int32_t height) {
    if (width <= 0 || height <= 0) return false;
    if (poolWidth_ == width && poolHeight_ == height && framePool_[0].texture != 0) {
        return true;
    }
    DestroyFramePool();
    for (int i = 0; i < kFramePoolSize; ++i) {
        framePool_[i].width = width;
        framePool_[i].height = height;
        CreateTextureAndFbo(width, height, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE,
                            framePool_[i].texture, framePool_[i].fbo);
    }
    poolWidth_ = width;
    poolHeight_ = height;
    nextWriteSlot_ = 0;
    pacedQueue_.clear();
    anchorPrevSlot_ = -1;
    anchorNextSlot_ = -1;
    cachedFlowPairSerial_ = 0;
    return true;
}

void GpuVideoRenderer::DestroyFramePool() {
    for (int i = 0; i < kFramePoolSize; ++i) {
        DeleteTextureAndFbo(framePool_[i].texture, framePool_[i].fbo);
        framePool_[i].width = 0;
        framePool_[i].height = 0;
    }
    poolWidth_ = 0;
    poolHeight_ = 0;
}

bool GpuVideoRenderer::EnsureOpticalFlowTargets(int32_t width, int32_t height) {
    if (progDownsample_ == 0 || progCoarseFlow_ == 0 || progFineFlow_ == 0 ||
        progSmoothFlow_ == 0 || progPresentInterp_ == 0) {
        return false;
    }
    if (flowSrcWidth_ == width && flowSrcHeight_ == height && texSmoothFlow_ != 0) {
        return true;
    }

    DestroyOpticalFlowTargets();
    l1Width_ = std::max(width / 4, 64);
    l1Height_ = std::max(height / 4, 36);
    l2Width_ = std::max(l1Width_ / 4, 32);
    l2Height_ = std::max(l1Height_ / 4, 18);
    fineWidth_ = std::max(l1Width_ / 2, 32);
    fineHeight_ = std::max(l1Height_ / 2, 18);

    CreateTextureAndFbo(l1Width_, l1Height_, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texPrevL1_, fboPrevL1_);
    CreateTextureAndFbo(l1Width_, l1Height_, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texCurrL1_, fboCurrL1_);
    CreateTextureAndFbo(l2Width_, l2Height_, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texPrevL2_, fboPrevL2_);
    CreateTextureAndFbo(l2Width_, l2Height_, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texCurrL2_, fboCurrL2_);

    GLint flowIntFmt = useFloatFlow_ ? GL_RGBA16F : GL_RGBA8;
    GLenum flowType = useFloatFlow_ ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE;
    CreateTextureAndFbo(l2Width_, l2Height_, flowIntFmt, GL_RGBA, flowType, texCoarseFwd_, fboCoarseFwd_);
    CreateTextureAndFbo(l2Width_, l2Height_, flowIntFmt, GL_RGBA, flowType, texCoarseBwd_, fboCoarseBwd_);
    CreateTextureAndFbo(fineWidth_, fineHeight_, flowIntFmt, GL_RGBA, flowType, texFineFlow_, fboFineFlow_);
    CreateTextureAndFbo(fineWidth_, fineHeight_, flowIntFmt, GL_RGBA, flowType, texSmoothFlow_, fboSmoothFlow_);

    flowSrcWidth_ = width;
    flowSrcHeight_ = height;
    cachedFlowPairSerial_ = 0;
    return true;
}

void GpuVideoRenderer::DestroyOpticalFlowTargets() {
    DeleteTextureAndFbo(texPrevL1_, fboPrevL1_);
    DeleteTextureAndFbo(texCurrL1_, fboCurrL1_);
    DeleteTextureAndFbo(texPrevL2_, fboPrevL2_);
    DeleteTextureAndFbo(texCurrL2_, fboCurrL2_);
    DeleteTextureAndFbo(texCoarseFwd_, fboCoarseFwd_);
    DeleteTextureAndFbo(texCoarseBwd_, fboCoarseBwd_);
    DeleteTextureAndFbo(texFineFlow_, fboFineFlow_);
    DeleteTextureAndFbo(texSmoothFlow_, fboSmoothFlow_);
    flowSrcWidth_ = 0;
    flowSrcHeight_ = 0;
    cachedFlowPairSerial_ = 0;
}

bool GpuVideoRenderer::EnsureXEngineTarget(int32_t width, int32_t height) {
    if (xegWidth_ == width && xegHeight_ == height && xegInputTex_ != 0) {
        return true;
    }
    DestroyXEngineTarget();
    CreateTextureAndFbo(width, height, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, xegInputTex_, xegInputFbo_);
    xegWidth_ = width;
    xegHeight_ = height;
    return true;
}

void GpuVideoRenderer::DestroyXEngineTarget() {
    DeleteTextureAndFbo(xegInputTex_, xegInputFbo_);
    xegWidth_ = 0;
    xegHeight_ = 0;
}

void GpuVideoRenderer::RequestNextVSync() {
    if (nativeVSync_ != nullptr && !vsyncRequested_) {
        if (OH_NativeVSync_RequestFrame(nativeVSync_, &GpuVideoRenderer::OnNativeVSyncCallback, this) == 0) {
            vsyncRequested_ = true;
        }
    }
}

// --- Main Render Loop ---

void GpuVideoRenderer::RenderThreadMain(OHNativeWindow* displayWindow, int32_t initialVideoW, int32_t initialVideoH) {
    (void)initialVideoW;
    (void)initialVideoH;

    bool ok = InitEglAndShaders(displayWindow);
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        initSuccess_ = ok;
        initDone_ = true;
        running_.store(ok, std::memory_order_release);
    }
    wakeCv_.notify_all();

    if (!ok) {
        ShutdownEglAndResources();
        return;
    }

    while (!stopRequested_.load(std::memory_order_acquire)) {
        {
            std::unique_lock<std::mutex> lock(stateMutex_);
            wakeCv_.wait_for(lock, std::chrono::milliseconds(16), [this]() {
                return stopRequested_.load(std::memory_order_acquire) ||
                       frameAvailableFlag_.load(std::memory_order_acquire) ||
                       vsyncTickFlag_.load(std::memory_order_acquire) ||
                       resetRequested_.load(std::memory_order_acquire) ||
                       redrawRequested_.load(std::memory_order_acquire);
            });
        }

        if (stopRequested_.load(std::memory_order_acquire)) {
            break;
        }

        if (resetRequested_.exchange(false, std::memory_order_acq_rel)) {
            pacedQueue_.clear();
            anchorPrevSlot_ = -1;
            anchorNextSlot_ = -1;
            anchorPairSerial_ = 0;
            cachedFlowPairSerial_ = 0;
            lastRenderedWasAnchorNext_ = true;
            interpPhaseAccum_ = 1.0;
            sourceFrameIntervalSec_ = 1.0 / 60.0;
            lastFrameArrivalSec_ = 0.0;
            lastRealDisplaySec_ = 0.0;
            lastInterpRenderSec_ = 0.0;
            fpsWindowStartSec_ = 0.0;
            fpsWindowFrames_ = 0;
        }

        if (frameAvailableFlag_.exchange(false, std::memory_order_acq_rel)) {
            IngestPendingDecoderFrames();
        }

        bool isVSync = vsyncTickFlag_.exchange(false, std::memory_order_acq_rel);
        if (isVSync) {
            vsyncRequested_ = false;
            RequestNextVSync();
        }

        bool forceRedraw = redrawRequested_.exchange(false, std::memory_order_acq_rel);
        double nowSec = NowMonotonicSec();
        bool fallbackTick = (nativeVSync_ == nullptr) ||
                            (lastDisplayTickSec_ == 0.0 && !pacedQueue_.empty()) ||
                            (lastDisplayTickSec_ > 0.0 && (nowSec - lastDisplayTickSec_) > 0.04);
        if (isVSync || fallbackTick || forceRedraw || !pacedQueue_.empty()) {
            StepPllAndPresent(nowSec, isVSync || fallbackTick);
        }
    }

    running_.store(false, std::memory_order_release);
    ShutdownEglAndResources();
}

void GpuVideoRenderer::IngestPendingDecoderFrames() {
    if (nativeImage_ == nullptr) return;

    int32_t vw = 1920, vh = 1080;
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        vw = videoWidth_;
        vh = videoHeight_;
    }

    if (OH_NativeImage_UpdateSurfaceImage(nativeImage_) != 0) {
        return;
    }

    if (!EnsureFramePool(vw, vh)) {
        return;
    }

    // Pick a free frame slot not currently locked by anchorPrev / anchorNext / pacedQueue
    int chosenSlot = -1;
    for (int tries = 0; tries < kFramePoolSize; ++tries) {
        int cand = (nextWriteSlot_ + tries) % kFramePoolSize;
        if (cand == anchorPrevSlot_ || cand == anchorNextSlot_) {
            continue;
        }
        bool inQueue = false;
        for (const auto& q : pacedQueue_) {
            if (q.slotIndex == cand) {
                inQueue = true;
                break;
            }
        }
        if (!inQueue) {
            chosenSlot = cand;
            break;
        }
    }
    if (chosenSlot < 0) {
        // Queue full under stall: recycle oldest queued frame (never overwrite active anchors)
        if (!pacedQueue_.empty()) {
            chosenSlot = pacedQueue_.front().slotIndex;
            pacedQueue_.pop_front();
        } else {
            chosenSlot = (nextWriteSlot_) % kFramePoolSize;
            if (chosenSlot == anchorNextSlot_) {
                chosenSlot = (chosenSlot + 1) % kFramePoolSize;
            }
        }
    }
    nextWriteSlot_ = (chosenSlot + 1) % kFramePoolSize;

    float texMatrix[16] = {
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1
    };
    bool usedMatrixV2 = (OH_NativeImage_GetTransformMatrixV2(nativeImage_, texMatrix) == 0);
    if (!usedMatrixV2) {
        OH_NativeImage_GetTransformMatrix(nativeImage_, texMatrix);
    }
    // OH_NativeImage_GetTransformMatrixV2 operates in top-left UV coordinates (no implicit GL Y-flip),
    // whereas kFullscreenQuad uses bottom-left GL UV (y=0 bottom, y=1 top). Flip Y before applying V2
    // (or V1 if it didn't already encode a negative Y scale) so video is always right-side up.
    float flipY = (usedMatrixV2 || texMatrix[5] >= 0.0f) ? 1.0f : 0.0f;

    // Zero-copy GPU blit from GL_TEXTURE_EXTERNAL_OES into RGBA8 slot texture
    ResetFullscreenPassGlState();
    glBindFramebuffer(GL_FRAMEBUFFER, framePool_[chosenSlot].fbo);
    glViewport(0, 0, poolWidth_, poolHeight_);
    glUseProgram(progOesBlit_);
    glUniformMatrix4fv(glGetUniformLocation(progOesBlit_, "uTexMatrix"), 1, GL_FALSE, texMatrix);
    glUniform1f(glGetUniformLocation(progOesBlit_, "uFlipY"), flipY);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTexture_);
    glUniform1i(glGetUniformLocation(progOesBlit_, "uOesTex"), 0);

    glBindVertexArray(quadVao_);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glBindVertexArray(0);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);

    double nowSec = NowMonotonicSec();
    if (lastFrameArrivalSec_ > 0.0) {
        double dt = nowSec - lastFrameArrivalSec_;
        if (dt >= 0.008 && dt <= 0.060) {
            sourceFrameIntervalSec_ = sourceFrameIntervalSec_ * 0.90 + dt * 0.10;
        }
    }
    lastFrameArrivalSec_ = nowSec;

    // Cap queued frames at 2 so latency remains ultra-low
    while (pacedQueue_.size() >= 2) {
        pacedQueue_.pop_front();
    }
    pacedQueue_.push_back({chosenSlot, nowSec});
}

void GpuVideoRenderer::RunOpticalFlow(int prevSlot, int currSlot, uint64_t pairSerial) {
    if (pairSerial != 0 && pairSerial == cachedFlowPairSerial_ && texSmoothFlow_ != 0) {
        return;
    }
    if (!EnsureOpticalFlowTargets(poolWidth_, poolHeight_)) {
        return;
    }

    const float encodeUnorm = useFloatFlow_ ? 0.0f : 1.0f;
    ResetFullscreenPassGlState();
    glBindVertexArray(quadVao_);

    auto drawDownsample = [&](GLuint srcTex, GLuint dstFbo, int32_t dstW, int32_t dstH, float isRgb) {
        glBindFramebuffer(GL_FRAMEBUFFER, dstFbo);
        glViewport(0, 0, dstW, dstH);
        glUseProgram(progDownsample_);
        glUniform2f(glGetUniformLocation(progDownsample_, "uScale"), 1.0f, 1.0f);
        glUniform2f(glGetUniformLocation(progDownsample_, "uInvDstSize"),
                    1.0f / static_cast<float>(dstW), 1.0f / static_cast<float>(dstH));
        glUniform1f(glGetUniformLocation(progDownsample_, "uSrcIsRgb"), isRgb);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, srcTex);
        glUniform1i(glGetUniformLocation(progDownsample_, "uSrc"), 0);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    };

    // 1. 4x Luma Pyramid: Full -> L1 -> L2
    drawDownsample(framePool_[prevSlot].texture, fboPrevL1_, l1Width_, l1Height_, 1.0f);
    drawDownsample(framePool_[currSlot].texture, fboCurrL1_, l1Width_, l1Height_, 1.0f);
    drawDownsample(texPrevL1_, fboPrevL2_, l2Width_, l2Height_, 0.0f);
    drawDownsample(texCurrL1_, fboCurrL2_, l2Width_, l2Height_, 0.0f);

    // 2. Bidirectional Coarse Optical Flow (prev->curr & curr->prev)
    auto drawCoarse = [&](GLuint srcTex, GLuint dstTex, GLuint outFbo) {
        glBindFramebuffer(GL_FRAMEBUFFER, outFbo);
        glViewport(0, 0, l2Width_, l2Height_);
        glUseProgram(progCoarseFlow_);
        glUniform2f(glGetUniformLocation(progCoarseFlow_, "uScale"), 1.0f, 1.0f);
        glUniform2f(glGetUniformLocation(progCoarseFlow_, "uL2Size"),
                    static_cast<float>(l2Width_), static_cast<float>(l2Height_));
        glUniform1f(glGetUniformLocation(progCoarseFlow_, "uEncodeUnorm"), encodeUnorm);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, srcTex);
        glUniform1i(glGetUniformLocation(progCoarseFlow_, "uSrcL2"), 0);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, dstTex);
        glUniform1i(glGetUniformLocation(progCoarseFlow_, "uDstL2"), 1);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    };
    drawCoarse(texPrevL2_, texCurrL2_, fboCoarseFwd_);
    drawCoarse(texCurrL2_, texPrevL2_, fboCoarseBwd_);

    // 3. Fine Sub-Pixel Flow with Forward-Backward Occlusion Consistency + Static HUD Lock
    glBindFramebuffer(GL_FRAMEBUFFER, fboFineFlow_);
    glViewport(0, 0, fineWidth_, fineHeight_);
    glUseProgram(progFineFlow_);
    glUniform2f(glGetUniformLocation(progFineFlow_, "uScale"), 1.0f, 1.0f);
    glUniform2f(glGetUniformLocation(progFineFlow_, "uL1Size"),
                static_cast<float>(l1Width_), static_cast<float>(l1Height_));
    glUniform1f(glGetUniformLocation(progFineFlow_, "uEncodeUnorm"), encodeUnorm);
    glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, texPrevL1_);
    glUniform1i(glGetUniformLocation(progFineFlow_, "uPrevL1"), 0);
    glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, texCurrL1_);
    glUniform1i(glGetUniformLocation(progFineFlow_, "uCurrL1"), 1);
    glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, texCoarseFwd_);
    glUniform1i(glGetUniformLocation(progFineFlow_, "uCoarseFwd"), 2);
    glActiveTexture(GL_TEXTURE3); glBindTexture(GL_TEXTURE_2D, texCoarseBwd_);
    glUniform1i(glGetUniformLocation(progFineFlow_, "uCoarseBwd"), 3);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    // 4. Edge-Aware 3x3 Confidence-Weighted Flow Smoothing
    for (int u = 0; u < 4; ++u) {
        glActiveTexture(GL_TEXTURE0 + u);
        glBindTexture(GL_TEXTURE_2D, 0);
    }
    glBindFramebuffer(GL_FRAMEBUFFER, fboSmoothFlow_);
    glViewport(0, 0, fineWidth_, fineHeight_);
    glUseProgram(progSmoothFlow_);
    glUniform2f(glGetUniformLocation(progSmoothFlow_, "uScale"), 1.0f, 1.0f);
    glUniform2f(glGetUniformLocation(progSmoothFlow_, "uFlowSize"),
                static_cast<float>(fineWidth_), static_cast<float>(fineHeight_));
    glUniform1f(glGetUniformLocation(progSmoothFlow_, "uEncodeUnorm"), encodeUnorm);
    glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, texFineFlow_);
    glUniform1i(glGetUniformLocation(progSmoothFlow_, "uInFlow"), 0);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

    for (int u = 0; u < 4; ++u) {
        glActiveTexture(GL_TEXTURE0 + u);
        glBindTexture(GL_TEXTURE_2D, 0);
    }
    glActiveTexture(GL_TEXTURE0);
    glBindVertexArray(0);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    cachedFlowPairSerial_ = pairSerial;
}

void GpuVideoRenderer::StepPllAndPresent(double nowSec, bool isVSyncTick) {
    VideoEnhancementConfig cfg{};
    {
        std::lock_guard<std::mutex> lock(stateMutex_);
        cfg = config_;
    }

    double tickDt = 1.0 / std::max(smoothedDisplayHz_, 60.0);
    if (isVSyncTick && lastDisplayTickSec_ > 0.0) {
        double rawDt = nowSec - lastDisplayTickSec_;
        if (rawDt > 0.002 && rawDt < 0.05) {
            double instHz = 1.0 / rawDt;
            smoothedDisplayHz_ = smoothedDisplayHz_ * 0.88 + instHz * 0.12;
            measuredDisplayHz_.store(smoothedDisplayHz_, std::memory_order_relaxed);
            tickDt = std::clamp(rawDt, 0.002, 0.035);
        }
    }
    if (isVSyncTick) {
        lastDisplayTickSec_ = nowSec;
    }

    bool shouldDraw = false;
    bool drawInterpolated = false;
    float drawPhase = 0.5f;
    int drawCurrSlot = anchorNextSlot_;
    int drawPrevSlot = anchorPrevSlot_;

    double sourceFps = 1.0 / std::max(sourceFrameIntervalSec_, 0.008);
    // Engage optical flow only when display refresh genuinely exceeds source FPS:
    // - High-refresh displays (>= 72Hz, e.g. 90/120/144Hz HarmonyOS devices) with 60fps streams
    // - 60Hz+ displays with <= 40fps streams (e.g. 30fps games interpolated smoothly to 60Hz)
    // On a 60Hz display already receiving 60fps, pass through real frames directly with minimal latency.
    bool highRefreshHeadroom = (smoothedDisplayHz_ >= 72.0) && (smoothedDisplayHz_ > sourceFps * 1.18);
    bool lowSourceHeadroom = (sourceFps <= 40.0) && (smoothedDisplayHz_ >= 50.0);
    bool allowInterp = cfg.frameInterpolationEnabled &&
                       progPresentInterp_ != 0 &&
                       (highRefreshHeadroom || lowSourceHeadroom);

    if (!allowInterp) {
        if (!pacedQueue_.empty()) {
            QueuedFrame latest = pacedQueue_.back();
            pacedQueue_.clear();
            anchorPrevSlot_ = anchorNextSlot_;
            anchorNextSlot_ = latest.slotIndex;
            anchorNextArrivedSec_ = latest.arrivedSec;
            lastRenderedWasAnchorNext_ = true;
            interpPhaseAccum_ = 1.0;
            lastRealDisplaySec_ = nowSec;
            drawCurrSlot = anchorNextSlot_;
            drawPrevSlot = -1;
            drawInterpolated = false;
            shouldDraw = (drawCurrSlot >= 0);
        } else if (anchorNextSlot_ >= 0 && !isVSyncTick) {
            // Forced redraw (e.g. sharpening / HDR / aspect ratio live tweak)
            drawCurrSlot = anchorNextSlot_;
            drawPrevSlot = -1;
            drawInterpolated = false;
            shouldDraw = true;
        }
        interpolationActive_.store(false, std::memory_order_relaxed);
    } else {
        // Unified Monotonic Forward Continuous-Phase PLL over [anchorPrev -> anchorNext]
        if (anchorNextSlot_ < 0 && !pacedQueue_.empty()) {
            QueuedFrame first = pacedQueue_.front();
            pacedQueue_.pop_front();
            anchorPrevSlot_ = -1;
            anchorNextSlot_ = first.slotIndex;
            anchorNextArrivedSec_ = first.arrivedSec;
            lastRenderedWasAnchorNext_ = true;
            interpPhaseAccum_ = 1.0;
            lastRealDisplaySec_ = nowSec;
            drawCurrSlot = anchorNextSlot_;
            drawInterpolated = false;
            shouldDraw = true;
        } else if (anchorNextSlot_ >= 0) {
            if (lastRenderedWasAnchorNext_ && !pacedQueue_.empty()) {
                anchorPrevSlot_ = anchorNextSlot_;
                QueuedFrame nextF = pacedQueue_.front();
                pacedQueue_.pop_front();
                anchorNextSlot_ = nextF.slotIndex;
                anchorNextArrivedSec_ = nextF.arrivedSec;
                anchorPairSerial_ += 1;
                lastRenderedWasAnchorNext_ = false;
                interpPhaseAccum_ = 0.0;
            }

            if (!lastRenderedWasAnchorNext_ && anchorPrevSlot_ >= 0 && anchorNextSlot_ >= 0 && isVSyncTick) {
                size_t depth = pacedQueue_.size();
                double rateScale = (depth >= 2) ? 0.94 : ((depth == 1) ? 1.00 : 1.06);
                double stepSec = std::max(sourceFrameIntervalSec_ * rateScale, 0.010);
                interpPhaseAccum_ += tickDt / stepSec;

                if (interpPhaseAccum_ >= 0.93 && interpPhaseAccum_ <= 1.07) {
                    drawCurrSlot = anchorNextSlot_;
                    drawPrevSlot = -1;
                    drawInterpolated = false;
                    shouldDraw = true;
                    lastRealDisplaySec_ = nowSec;

                    if (!pacedQueue_.empty()) {
                        anchorPrevSlot_ = anchorNextSlot_;
                        QueuedFrame nextF = pacedQueue_.front();
                        pacedQueue_.pop_front();
                        anchorNextSlot_ = nextF.slotIndex;
                        anchorNextArrivedSec_ = nextF.arrivedSec;
                        anchorPairSerial_ += 1;
                        interpPhaseAccum_ = std::max(0.0, interpPhaseAccum_ - 1.0);
                        lastRenderedWasAnchorNext_ = false;
                    } else {
                        interpPhaseAccum_ = 1.0;
                        lastRenderedWasAnchorNext_ = true;
                    }
                } else if (interpPhaseAccum_ > 1.07) {
                    int advances = 0;
                    while (interpPhaseAccum_ >= 1.0 && !pacedQueue_.empty() && advances < 2) {
                        anchorPrevSlot_ = anchorNextSlot_;
                        QueuedFrame nextF = pacedQueue_.front();
                        pacedQueue_.pop_front();
                        anchorNextSlot_ = nextF.slotIndex;
                        anchorNextArrivedSec_ = nextF.arrivedSec;
                        anchorPairSerial_ += 1;
                        interpPhaseAccum_ -= 1.0;
                        lastRenderedWasAnchorNext_ = false;
                        advances += 1;
                    }
                    if (interpPhaseAccum_ >= 0.08 && interpPhaseAccum_ <= 0.92 &&
                        anchorPrevSlot_ >= 0 && anchorNextSlot_ >= 0) {
                        drawPrevSlot = anchorPrevSlot_;
                        drawCurrSlot = anchorNextSlot_;
                        drawPhase = static_cast<float>(interpPhaseAccum_);
                        drawInterpolated = true;
                        shouldDraw = true;
                    } else {
                        drawCurrSlot = anchorNextSlot_;
                        drawInterpolated = false;
                        shouldDraw = true;
                        interpPhaseAccum_ = 1.0;
                        lastRenderedWasAnchorNext_ = true;
                        lastRealDisplaySec_ = nowSec;
                    }
                } else {
                    drawPrevSlot = anchorPrevSlot_;
                    drawCurrSlot = anchorNextSlot_;
                    drawPhase = static_cast<float>(std::clamp(interpPhaseAccum_, 0.08, 0.92));
                    drawInterpolated = true;
                    shouldDraw = true;
                }
            }
        }
    }

    if (!shouldDraw || drawCurrSlot < 0 || poolWidth_ <= 0 || poolHeight_ <= 0) {
        return;
    }

    if (drawInterpolated && drawPrevSlot >= 0) {
        RunOpticalFlow(drawPrevSlot, drawCurrSlot, anchorPairSerial_);
        lastInterpRenderSec_ = nowSec;
        interpolatedFrames_.fetch_add(1, std::memory_order_relaxed);
    }
    bool recentInterp = cfg.frameInterpolationEnabled &&
                        lastInterpRenderSec_ > 0.0 &&
                        (nowSec - lastInterpRenderSec_) < 0.75;
    interpolationActive_.store(recentInterp, std::memory_order_relaxed);

    EGLint surfaceW = 0, surfaceH = 0;
    eglQuerySurface(eglDisplay_, eglSurface_, EGL_WIDTH, &surfaceW);
    eglQuerySurface(eglDisplay_, eglSurface_, EGL_HEIGHT, &surfaceH);
    if (surfaceW < 2 || surfaceH < 2) {
        surfaceW = poolWidth_;
        surfaceH = poolHeight_;
    }

    RenderPresentPass(drawCurrSlot, drawPrevSlot, drawInterpolated, drawPhase, cfg, surfaceW, surfaceH);
    eglSwapBuffers(eglDisplay_, eglSurface_);

    presentedFrames_.fetch_add(1, std::memory_order_relaxed);
    fpsWindowFrames_ += 1;
    if (fpsWindowStartSec_ <= 0.0) {
        fpsWindowStartSec_ = nowSec;
    } else if (nowSec - fpsWindowStartSec_ >= 1.0) {
        double fps = static_cast<double>(fpsWindowFrames_) / (nowSec - fpsWindowStartSec_);
        measuredDisplayFps_.store(fps, std::memory_order_relaxed);
        fpsWindowFrames_ = 0;
        fpsWindowStartSec_ = nowSec;
    }
}

void GpuVideoRenderer::RenderPresentPass(
    int currSlot,
    int prevSlot,
    bool interpolated,
    float phase,
    const VideoEnhancementConfig& cfg,
    int32_t surfaceW,
    int32_t surfaceH
) {
    float sharpenStrength = 0.0f;
    if (cfg.sharpeningLevel == 1) sharpenStrength = 0.28f;
    else if (cfg.sharpeningLevel == 2) sharpenStrength = 0.55f;
    else if (cfg.sharpeningLevel >= 3) sharpenStrength = 0.85f;

    float debandStrength = cfg.debandingEnabled ? 1.0f : 0.0f;

    // HDR filmic curve parameters: (active, contrast, saturation, highlightBoost)
    float hdrActive = 0.0f, hdrContrast = 1.0f, hdrSat = 1.0f, hdrBoost = 0.0f;
    if (cfg.hdrToneMode == 1) {       // Natural
        hdrActive = 1.0f; hdrContrast = 1.10f; hdrSat = 1.12f; hdrBoost = 0.14f;
    } else if (cfg.hdrToneMode == 2) { // Vivid
        hdrActive = 1.0f; hdrContrast = 1.18f; hdrSat = 1.24f; hdrBoost = 0.22f;
    } else if (cfg.hdrToneMode == 3) { // Cinema
        hdrActive = 1.0f; hdrContrast = 1.24f; hdrSat = 1.16f; hdrBoost = 0.28f;
    }

    // Compute aspect-preserving scale
    float viewAspect = static_cast<float>(surfaceW) / static_cast<float>(std::max(surfaceH, 1));
    float videoAspect = static_cast<float>(poolWidth_) / static_cast<float>(std::max(poolHeight_, 1));
    float scaleX = 1.0f, scaleY = 1.0f;
    if (cfg.aspectMode == 0) { // FIT
        if (videoAspect > viewAspect) scaleY = viewAspect / videoAspect;
        else scaleX = videoAspect / viewAspect;
    } else if (cfg.aspectMode == 2) { // FILL
        if (videoAspect > viewAspect) scaleX = videoAspect / viewAspect;
        else scaleY = viewAspect / videoAspect;
    }

    // Check if Huawei XEngine GPU Spatial Upscaling should run (when upscaling to higher-res display)
    bool useXEngine = cfg.xengineUpscalingEnabled &&
                      xengine_.spatialSupported &&
                      (surfaceW > poolWidth_ + 16 || surfaceH > poolHeight_ + 16) &&
                      EnsureXEngineTarget(poolWidth_, poolHeight_);

    ResetFullscreenPassGlState();
    if (useXEngine) {
        glBindFramebuffer(GL_FRAMEBUFFER, xegInputFbo_);
        glViewport(0, 0, poolWidth_, poolHeight_);
    } else {
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, surfaceW, surfaceH);
    }

    glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);

    bool runInterpShader = interpolated && prevSlot >= 0 && texSmoothFlow_ != 0 && progPresentInterp_ != 0;
    GLuint prog = runInterpShader ? progPresentInterp_ : progPresentReal_;
    glUseProgram(prog);

    glUniform2f(glGetUniformLocation(prog, "uScale"), useXEngine ? 1.0f : scaleX, useXEngine ? 1.0f : scaleY);
    glUniform2f(glGetUniformLocation(prog, "uTexelSize"),
                1.0f / static_cast<float>(poolWidth_), 1.0f / static_cast<float>(poolHeight_));
    // When XEngine spatial upscale runs in Pass 2, avoid double-sharpening in Pass 1
    glUniform1f(glGetUniformLocation(prog, "uSharpenStrength"), useXEngine ? 0.0f : sharpenStrength);
    glUniform1f(glGetUniformLocation(prog, "uDebandStrength"), debandStrength);
    glUniform4f(glGetUniformLocation(prog, "uHdrParams"), hdrActive, hdrContrast, hdrSat, hdrBoost);

    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, framePool_[currSlot].texture);
    glUniform1i(glGetUniformLocation(prog, "uCurrTex"), 0);

    if (runInterpShader) {
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, framePool_[prevSlot].texture);
        glUniform1i(glGetUniformLocation(prog, "uPrevTex"), 1);

        glActiveTexture(GL_TEXTURE2);
        glBindTexture(GL_TEXTURE_2D, texSmoothFlow_);
        glUniform1i(glGetUniformLocation(prog, "uFlowTex"), 2);

        glUniform1f(glGetUniformLocation(prog, "uPhase"), phase);
        glUniform1f(glGetUniformLocation(prog, "uDecodeUnorm"), useFloatFlow_ ? 0.0f : 1.0f);
    }

    glBindVertexArray(quadVao_);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glBindVertexArray(0);

    // Optional Pass 2: Huawei XEngine GPU Spatial Upscaling onto display surface
    if (useXEngine) {
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        int32_t drawW = static_cast<int32_t>(std::round(static_cast<float>(surfaceW) * std::min(scaleX, 1.0f)));
        int32_t drawH = static_cast<int32_t>(std::round(static_cast<float>(surfaceH) * std::min(scaleY, 1.0f)));
        int32_t drawX = (surfaceW - drawW) / 2;
        int32_t drawY = (surfaceH - drawH) / 2;
        glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        glViewport(drawX, drawY, drawW, drawH);

        float xegSharp = std::clamp(sharpenStrength > 0.01f ? sharpenStrength : 0.35f, 0.0f, 1.0f);
        xengine_.setParam(kXegSpatialUpscaleSharpness, &xegSharp);
        xengine_.render(xegInputTex_);
        xengineActive_.store(true, std::memory_order_relaxed);
    } else {
        xengineActive_.store(false, std::memory_order_relaxed);
    }
}

// --- Full Live Hardware + GPU Optical-Flow Self-Test ---

namespace {

GLuint CompileProgramStandalone(const char* vsSrc, const char* fsSrc, const char* label) {
    auto compile = [&](GLenum type, const char* src) -> GLuint {
        GLuint sh = glCreateShader(type);
        if (sh == 0) return 0;
        glShaderSource(sh, 1, &src, nullptr);
        glCompileShader(sh);
        GLint ok = GL_FALSE;
        glGetShaderiv(sh, GL_COMPILE_STATUS, &ok);
        if (!ok) {
            char logBuf[512] = {0};
            glGetShaderInfoLog(sh, sizeof(logBuf) - 1, nullptr, logBuf);
            OH_LOG_ERROR(LOG_APP, "SelfTest shader %{public}s failed: %{public}s", label, logBuf);
            glDeleteShader(sh);
            return 0;
        }
        return sh;
    };
    GLuint vs = compile(GL_VERTEX_SHADER, vsSrc);
    if (vs == 0) return 0;
    GLuint fs = compile(GL_FRAGMENT_SHADER, fsSrc);
    if (fs == 0) {
        glDeleteShader(vs);
        return 0;
    }
    GLuint prog = glCreateProgram();
    glAttachShader(prog, vs);
    glAttachShader(prog, fs);
    glBindAttribLocation(prog, 0, "aPos");
    glBindAttribLocation(prog, 1, "aUv");
    glLinkProgram(prog);
    glDeleteShader(vs);
    glDeleteShader(fs);
    GLint linked = GL_FALSE;
    glGetProgramiv(prog, GL_LINK_STATUS, &linked);
    if (!linked) {
        char logBuf[512] = {0};
        glGetProgramInfoLog(prog, sizeof(logBuf) - 1, nullptr, logBuf);
        OH_LOG_ERROR(LOG_APP, "SelfTest program %{public}s link failed: %{public}s", label, logBuf);
        glDeleteProgram(prog);
        return 0;
    }
    return prog;
}

double ComputeBarCentroidX(const std::vector<uint8_t>& rgba, int32_t w, int32_t row, int32_t xMin, int32_t xMax) {
    double sumWx = 0.0;
    double sumW = 0.0;
    for (int32_t x = xMin; x <= xMax; ++x) {
        size_t idx = (static_cast<size_t>(row) * static_cast<size_t>(w) + static_cast<size_t>(x)) * 4;
        double luma = 0.2126 * rgba[idx] + 0.7152 * rgba[idx + 1] + 0.0722 * rgba[idx + 2];
        if (luma > 130.0) {
            double wt = luma - 130.0;
            sumWx += wt * static_cast<double>(x);
            sumW += wt;
        }
    }
    return sumW > 1.0 ? (sumWx / sumW) : -1.0;
}

double SampleBoxMeanLuma(const std::vector<uint8_t>& rgba, int32_t w, int32_t h, int32_t cx, int32_t cy, int32_t rad) {
    double sum = 0.0;
    int count = 0;
    for (int32_t y = std::max(0, cy - rad); y <= std::min(h - 1, cy + rad); ++y) {
        for (int32_t x = std::max(0, cx - rad); x <= std::min(w - 1, cx + rad); ++x) {
            size_t idx = (static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)) * 4;
            sum += 0.2126 * rgba[idx] + 0.7152 * rgba[idx + 1] + 0.0722 * rgba[idx + 2];
            count += 1;
        }
    }
    return count > 0 ? (sum / static_cast<double>(count)) : 0.0;
}

struct SelfTestVDecCtx {
    std::mutex mu;
    std::condition_variable cv;
    int nextSendStep = 0; // 0=frame0, 1=frame1, 2=eos, 3=done
    bool waitingConsume = false;
    bool frameReadyOnImage = false;
    bool hadError = false;
    int renderedCount = 0;
    double firstDecodeStartSec = 0.0;
    double totalDecodeMs = 0.0;
    int decodeMsSamples = 0;
    double frameStartSec[2] = {0.0, 0.0};
};

void OnSelfTestNativeImageFrame(void* context) {
    auto* ctx = reinterpret_cast<SelfTestVDecCtx*>(context);
    if (!ctx) return;
    {
        std::lock_guard<std::mutex> lk(ctx->mu);
        ctx->frameReadyOnImage = true;
    }
    ctx->cv.notify_all();
}

void OnSelfTestVDecError(OH_AVCodec* codec, int32_t err, void* userData) {
    (void)codec;
    OH_LOG_ERROR(LOG_APP, "SelfTest OH_VideoDecoder error=%{public}d", err);
    auto* ctx = reinterpret_cast<SelfTestVDecCtx*>(userData);
    if (!ctx) return;
    {
        std::lock_guard<std::mutex> lk(ctx->mu);
        ctx->hadError = true;
    }
    ctx->cv.notify_all();
}

void OnSelfTestVDecStreamChanged(OH_AVCodec* codec, OH_AVFormat* fmt, void* userData) {
    (void)codec;
    (void)fmt;
    (void)userData;
}

void OnSelfTestVDecNeedInput(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    auto* ctx = reinterpret_cast<SelfTestVDecCtx*>(userData);
    if (!ctx || !buffer) return;
    std::unique_lock<std::mutex> lk(ctx->mu);
    if (ctx->nextSendStep >= 3) {
        return;
    }
    int step = ctx->nextSendStep++;
    uint8_t* dst = OH_AVBuffer_GetAddr(buffer);
    int32_t cap = OH_AVBuffer_GetCapacity(buffer);
    OH_AVCodecBufferAttr attr{};
    if (step == 0 && dst != nullptr && cap >= static_cast<int32_t>(sizeof(kSelfTestH264Frame0))) {
        std::memcpy(dst, kSelfTestH264Frame0, sizeof(kSelfTestH264Frame0));
        attr.offset = 0;
        attr.size = static_cast<int32_t>(sizeof(kSelfTestH264Frame0));
        attr.pts = 0;
        attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
        ctx->frameStartSec[0] = NowMonotonicSec();
    } else if (step == 1 && dst != nullptr && cap >= static_cast<int32_t>(sizeof(kSelfTestH264Frame1))) {
        std::memcpy(dst, kSelfTestH264Frame1, sizeof(kSelfTestH264Frame1));
        attr.offset = 0;
        attr.size = static_cast<int32_t>(sizeof(kSelfTestH264Frame1));
        attr.pts = 16667;
        attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
        ctx->frameStartSec[1] = NowMonotonicSec();
    } else {
        attr.offset = 0;
        attr.size = 0;
        attr.pts = 33334;
        attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
    }
    OH_AVBuffer_SetBufferAttr(buffer, &attr);
    lk.unlock();
    OH_VideoDecoder_PushInputBuffer(codec, index);
}

void OnSelfTestVDecNewOutput(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    auto* ctx = reinterpret_cast<SelfTestVDecCtx*>(userData);
    if (!ctx) return;
    OH_AVCodecBufferAttr attr{};
    if (buffer != nullptr && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK) {
        if ((attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0) {
            OH_VideoDecoder_FreeOutputBuffer(codec, index);
            ctx->cv.notify_all();
            return;
        }
    }

    std::unique_lock<std::mutex> lk(ctx->mu);
    // Wait until EGL thread consumed the previous frame from OH_NativeImage
    ctx->cv.wait_for(lk, std::chrono::milliseconds(600), [&]() {
        return !ctx->waitingConsume || ctx->hadError;
    });
    if (ctx->hadError) {
        lk.unlock();
        OH_VideoDecoder_FreeOutputBuffer(codec, index);
        return;
    }
    int frameIdx = ctx->renderedCount;
    if (frameIdx >= 0 && frameIdx < 2 && ctx->frameStartSec[frameIdx] > 0.0) {
        double ms = (NowMonotonicSec() - ctx->frameStartSec[frameIdx]) * 1000.0;
        if (ms >= 0.0 && ms < 2000.0) {
            ctx->totalDecodeMs += ms;
            ctx->decodeMsSamples += 1;
        }
    }
    ctx->waitingConsume = true;
    ctx->frameReadyOnImage = false;
    lk.unlock();

    if (OH_VideoDecoder_RenderOutputBuffer(codec, index) == AV_ERR_OK) {
        std::lock_guard<std::mutex> lk2(ctx->mu);
        ctx->renderedCount += 1;
        ctx->cv.notify_all();
    } else {
        std::lock_guard<std::mutex> lk2(ctx->mu);
        ctx->waitingConsume = false;
        ctx->hadError = true;
        ctx->cv.notify_all();
    }
}

struct SelfTestVSyncCtx {
    std::mutex mu;
    std::condition_variable cv;
    int ticks = 0;
    long long firstTs = 0;
    long long lastTs = 0;
    OH_NativeVSync* vsync = nullptr;
};

void OnSelfTestVSync(long long ts, void* data) {
    auto* ctx = reinterpret_cast<SelfTestVSyncCtx*>(data);
    if (!ctx) return;
    bool needMore = false;
    {
        std::lock_guard<std::mutex> lk(ctx->mu);
        if (ctx->ticks == 0) ctx->firstTs = ts;
        ctx->lastTs = ts;
        ctx->ticks += 1;
        needMore = (ctx->ticks < 4);
    }
    if (needMore && ctx->vsync != nullptr) {
        OH_NativeVSync_RequestFrame(ctx->vsync, &OnSelfTestVSync, ctx);
    } else {
        ctx->cv.notify_all();
    }
}

} // namespace

HardwareSelfTestReport GpuVideoRenderer::RunHardwareSelfTest() {
    HardwareSelfTestReport report{};
    const int32_t W = kSelfTestWidth;
    const int32_t H = kSelfTestHeight;

    // 1. Test OH_NativeVSync real ticks
    {
        SelfTestVSyncCtx vctx{};
        vctx.vsync = OH_NativeVSync_Create("XboxPadSelfTest", 15);
        if (vctx.vsync != nullptr) {
            if (OH_NativeVSync_RequestFrame(vctx.vsync, &OnSelfTestVSync, &vctx) == 0) {
                std::unique_lock<std::mutex> lk(vctx.mu);
                vctx.cv.wait_for(lk, std::chrono::milliseconds(500), [&]() { return vctx.ticks >= 4; });
                if (vctx.ticks >= 2 && vctx.lastTs > vctx.firstTs) {
                    double elapsedSec = static_cast<double>(vctx.lastTs - vctx.firstTs) / 1e9;
                    report.measuredVSyncHz = static_cast<double>(vctx.ticks - 1) / elapsedSec;
                    report.nativeVSyncOk = true;
                }
            }
            OH_NativeVSync_Destroy(vctx.vsync);
        }
    }

    // 2. Create isolated offscreen EGL 1.4 + OpenGL ES 3.0 context
    EGLDisplay disp = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (disp == EGL_NO_DISPLAY || !eglInitialize(disp, nullptr, nullptr)) {
        report.detail = "EGL initialize failed";
        return report;
    }

    const EGLint cfgAttribs[] = {
        EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8,
        EGL_NONE
    };
    EGLConfig cfg = nullptr;
    EGLint numCfg = 0;
    if (!eglChooseConfig(disp, cfgAttribs, &cfg, 1, &numCfg) || numCfg <= 0) {
        report.detail = "EGL choose ES3 config failed";
        return report;
    }
    const EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
    const EGLint pbAttribs[] = {EGL_WIDTH, W, EGL_HEIGHT, H, EGL_NONE};
    EGLContext ctx = eglCreateContext(disp, cfg, EGL_NO_CONTEXT, ctxAttribs);
    EGLSurface pbuf = eglCreatePbufferSurface(disp, cfg, pbAttribs);
    if (ctx == EGL_NO_CONTEXT || pbuf == EGL_NO_SURFACE || !eglMakeCurrent(disp, pbuf, pbuf, ctx)) {
        if (pbuf != EGL_NO_SURFACE) eglDestroySurface(disp, pbuf);
        if (ctx != EGL_NO_CONTEXT) eglDestroyContext(disp, ctx);
        report.detail = "EGL makeCurrent failed";
        return report;
    }

    report.eglGles3Ok = true;
    const GLubyte* rendererStr = glGetString(GL_RENDERER);
    if (rendererStr != nullptr) {
        report.gpuRenderer = reinterpret_cast<const char*>(rendererStr);
    }

    // 3. Compile all 7 production shaders
    GLuint quadVao = 0, quadVbo = 0;
    glGenVertexArrays(1, &quadVao);
    glGenBuffers(1, &quadVbo);
    glBindVertexArray(quadVao);
    glBindBuffer(GL_ARRAY_BUFFER, quadVbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(kFullscreenQuad), kFullscreenQuad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(0));
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), reinterpret_cast<void*>(2 * sizeof(float)));
    glBindVertexArray(0);

    GLuint progOes = CompileProgramStandalone(kOesBlitVertexEs3, kOesBlitFragEs3, "ST_OesES3");
    if (progOes == 0) {
        progOes = CompileProgramStandalone(kOesBlitVertexEs2, kOesBlitFragEs2, "ST_OesES2");
    }
    std::string realFrag = BuildPresentRealFrag();
    std::string interpFrag = BuildPresentInterpFrag();
    GLuint progDown = CompileProgramStandalone(kQuadVertexEs3, kDownsampleLumaFrag, "ST_Down");
    GLuint progCoarse = CompileProgramStandalone(kQuadVertexEs3, kCoarseFlowFrag, "ST_Coarse");
    GLuint progFine = CompileProgramStandalone(kQuadVertexEs3, kFineFlowFrag, "ST_Fine");
    GLuint progSmooth = CompileProgramStandalone(kQuadVertexEs3, kSmoothFlowFrag, "ST_Smooth");
    GLuint progReal = CompileProgramStandalone(kQuadVertexEs3, realFrag.c_str(), "ST_Real");
    GLuint progInterp = CompileProgramStandalone(kQuadVertexEs3, interpFrag.c_str(), "ST_Interp");

    report.shadersOk = (progOes != 0 && progDown != 0 && progCoarse != 0 &&
                        progFine != 0 && progSmooth != 0 && progReal != 0 && progInterp != 0);

    bool useFloatFlow = TestRgba16fRenderable();
    report.floatFlowUsed = useFloatFlow;

    // Allocate frame0, frame1, output, and optical flow targets
    GLuint texF0 = 0, fboF0 = 0, texF1 = 0, fboF1 = 0, texOut = 0, fboOut = 0;
    CreateTextureAndFbo(W, H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texF0, fboF0);
    CreateTextureAndFbo(W, H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texF1, fboF1);
    CreateTextureAndFbo(W, H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, texOut, fboOut);

    // 4. Real OH_VideoDecoder -> OH_NativeImage zero-copy decode of 2 real H.264 IDR frames
    GLuint oesTex = 0;
    glGenTextures(1, &oesTex);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTex);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);

    OH_NativeImage* nativeImage = OH_NativeImage_Create(oesTex, GL_TEXTURE_EXTERNAL_OES);
    OHNativeWindow* decWindow = nativeImage != nullptr ? OH_NativeImage_AcquireNativeWindow(nativeImage) : nullptr;
    report.nativeImageOk = (nativeImage != nullptr && decWindow != nullptr);

    std::vector<uint8_t> bufF0(static_cast<size_t>(W) * static_cast<size_t>(H) * 4, 0);
    std::vector<uint8_t> bufF1(static_cast<size_t>(W) * static_cast<size_t>(H) * 4, 0);

    if (report.nativeImageOk && progOes != 0) {
        SelfTestVDecCtx dctx{};
        OH_OnFrameAvailableListener imgListener{};
        imgListener.context = &dctx;
        imgListener.onFrameAvailable = &OnSelfTestNativeImageFrame;
        OH_NativeImage_SetOnFrameAvailableListener(nativeImage, imgListener);

        OH_AVCodec* dec = nullptr;
        OH_AVCapability* cap = OH_AVCodec_GetCapabilityByCategory(OH_AVCODEC_MIMETYPE_VIDEO_AVC, false, HARDWARE);
        if (cap != nullptr) {
            const char* name = OH_AVCapability_GetName(cap);
            if (name != nullptr) {
                dec = OH_VideoDecoder_CreateByName(name);
                if (dec != nullptr) {
                    report.decoderName = name;
                    report.hwDecoderUsed = OH_AVCapability_IsHardware(cap);
                }
            }
        }
        if (dec == nullptr) {
            OH_AVCapability* anyCap = OH_AVCodec_GetCapability(OH_AVCODEC_MIMETYPE_VIDEO_AVC, false);
            if (anyCap != nullptr) {
                const char* name = OH_AVCapability_GetName(anyCap);
                if (name != nullptr) report.decoderName = name;
                report.hwDecoderUsed = OH_AVCapability_IsHardware(anyCap);
            }
            dec = OH_VideoDecoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
        }

        if (dec != nullptr) {
            OH_AVCodecCallback cb{};
            cb.onError = &OnSelfTestVDecError;
            cb.onStreamChanged = &OnSelfTestVDecStreamChanged;
            cb.onNeedInputBuffer = &OnSelfTestVDecNeedInput;
            cb.onNewOutputBuffer = &OnSelfTestVDecNewOutput;
            OH_VideoDecoder_RegisterCallback(dec, cb, &dctx);

            OH_AVFormat* fmt = OH_AVFormat_Create();
            OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_WIDTH, W);
            OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_HEIGHT, H);
            OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_NV12);
            OH_AVFormat_SetDoubleValue(fmt, OH_MD_KEY_FRAME_RATE, 60.0);
            OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, 1);

            bool started = (OH_VideoDecoder_Configure(dec, fmt) == AV_ERR_OK) &&
                           (OH_VideoDecoder_SetSurface(dec, decWindow) == AV_ERR_OK) &&
                           (OH_VideoDecoder_Prepare(dec) == AV_ERR_OK) &&
                           (OH_VideoDecoder_Start(dec) == AV_ERR_OK);
            OH_AVFormat_Destroy(fmt);

            if (started) {
                int captured = 0;
                double deadline = NowMonotonicSec() + 3.0;
                while (captured < 2 && NowMonotonicSec() < deadline) {
                    std::unique_lock<std::mutex> lk(dctx.mu);
                    bool got = dctx.cv.wait_for(lk, std::chrono::milliseconds(300), [&]() {
                        return dctx.frameReadyOnImage || dctx.hadError;
                    });
                    if (dctx.hadError) break;
                    if (!got || !dctx.frameReadyOnImage) continue;
                    dctx.frameReadyOnImage = false;
                    lk.unlock();

                    if (OH_NativeImage_UpdateSurfaceImage(nativeImage) == 0) {
                        float mat[16] = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1};
                        bool usedV2 = (OH_NativeImage_GetTransformMatrixV2(nativeImage, mat) == 0);
                        if (!usedV2) {
                            OH_NativeImage_GetTransformMatrix(nativeImage, mat);
                        }
                        float flipY = (usedV2 || mat[5] >= 0.0f) ? 1.0f : 0.0f;
                        GLuint dstFbo = (captured == 0) ? fboF0 : fboF1;
                        ResetFullscreenPassGlState();
                        glBindFramebuffer(GL_FRAMEBUFFER, dstFbo);
                        glViewport(0, 0, W, H);
                        glUseProgram(progOes);
                        glUniformMatrix4fv(glGetUniformLocation(progOes, "uTexMatrix"), 1, GL_FALSE, mat);
                        glUniform1f(glGetUniformLocation(progOes, "uFlipY"), flipY);
                        glActiveTexture(GL_TEXTURE0);
                        glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTex);
                        glUniform1i(glGetUniformLocation(progOes, "uOesTex"), 0);
                        glBindVertexArray(quadVao);
                        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
                        glBindVertexArray(0);
                        glReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE,
                                     (captured == 0) ? bufF0.data() : bufF1.data());
                        glBindFramebuffer(GL_FRAMEBUFFER, 0);
                        captured += 1;
                    }

                    {
                        std::lock_guard<std::mutex> lk2(dctx.mu);
                        dctx.waitingConsume = false;
                    }
                    dctx.cv.notify_all();
                }

                report.decodedFrames = captured;
                if (dctx.decodeMsSamples > 0) {
                    report.decodeMs = dctx.totalDecodeMs / static_cast<double>(dctx.decodeMsSamples);
                }
                report.frame0BarCenterX = ComputeBarCentroidX(bufF0, W, H / 2, 180, 340);
                report.frame1BarCenterX = ComputeBarCentroidX(bufF1, W, H / 2, 180, 340);
                report.videoDecoderOk = (captured >= 2 &&
                                         std::fabs(report.frame0BarCenterX - 240.0) <= 6.0 &&
                                         std::fabs(report.frame1BarCenterX - 272.0) <= 6.0);
            }

            {
                std::lock_guard<std::mutex> lk(dctx.mu);
                dctx.hadError = true;
                dctx.waitingConsume = false;
            }
            dctx.cv.notify_all();
            OH_VideoDecoder_Stop(dec);
            OH_VideoDecoder_Destroy(dec);
        }
        OH_NativeImage_UnsetOnFrameAvailableListener(nativeImage);
    }

    // 5. Run full 4-pass GLES 3.0 Bidirectional Optical Flow + PresentInterp (phase=0.5, CAS, Deband, Auto-HDR)
    if (report.shadersOk && report.videoDecoderOk) {
        int32_t l1W = std::max(W / 4, 64), l1H = std::max(H / 4, 36);
        int32_t l2W = std::max(l1W / 4, 32), l2H = std::max(l1H / 4, 18);
        int32_t fW = std::max(l1W / 2, 32), fH = std::max(l1H / 2, 18);

        GLuint tPL1 = 0, fPL1 = 0, tCL1 = 0, fCL1 = 0, tPL2 = 0, fPL2 = 0, tCL2 = 0, fCL2 = 0;
        GLuint tCFwd = 0, fCFwd = 0, tCBwd = 0, fCBwd = 0, tFine = 0, fFine = 0, tSmooth = 0, fSmooth = 0;
        CreateTextureAndFbo(l1W, l1H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, tPL1, fPL1);
        CreateTextureAndFbo(l1W, l1H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, tCL1, fCL1);
        CreateTextureAndFbo(l2W, l2H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, tPL2, fPL2);
        CreateTextureAndFbo(l2W, l2H, GL_RGBA8, GL_RGBA, GL_UNSIGNED_BYTE, tCL2, fCL2);
        GLint flFmt = useFloatFlow ? GL_RGBA16F : GL_RGBA8;
        GLenum flType = useFloatFlow ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE;
        CreateTextureAndFbo(l2W, l2H, flFmt, GL_RGBA, flType, tCFwd, fCFwd);
        CreateTextureAndFbo(l2W, l2H, flFmt, GL_RGBA, flType, tCBwd, fCBwd);
        CreateTextureAndFbo(fW, fH, flFmt, GL_RGBA, flType, tFine, fFine);
        CreateTextureAndFbo(fW, fH, flFmt, GL_RGBA, flType, tSmooth, fSmooth);

        const float encUnorm = useFloatFlow ? 0.0f : 1.0f;

        auto unbindAllTex = []() {
            for (int u = 0; u < 4; ++u) {
                glActiveTexture(GL_TEXTURE0 + u);
                glBindTexture(GL_TEXTURE_2D, 0);
            }
            glActiveTexture(GL_TEXTURE0);
        };

        auto runFullPipelineOnce = [&]() {
            ResetFullscreenPassGlState();
            glBindVertexArray(quadVao);
            auto down = [&](GLuint src, GLuint dstFbo, int32_t dw, int32_t dh, float isRgb) {
                unbindAllTex();
                glBindFramebuffer(GL_FRAMEBUFFER, dstFbo);
                glViewport(0, 0, dw, dh);
                glUseProgram(progDown);
                glUniform2f(glGetUniformLocation(progDown, "uScale"), 1.0f, 1.0f);
                glUniform2f(glGetUniformLocation(progDown, "uInvDstSize"),
                            1.0f / static_cast<float>(dw), 1.0f / static_cast<float>(dh));
                glUniform1f(glGetUniformLocation(progDown, "uSrcIsRgb"), isRgb);
                glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, src);
                glUniform1i(glGetUniformLocation(progDown, "uSrc"), 0);
                glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            };
            down(texF0, fPL1, l1W, l1H, 1.0f);
            down(texF1, fCL1, l1W, l1H, 1.0f);
            down(tPL1, fPL2, l2W, l2H, 0.0f);
            down(tCL1, fCL2, l2W, l2H, 0.0f);

            auto coarse = [&](GLuint s, GLuint d, GLuint outFbo) {
                unbindAllTex();
                glBindFramebuffer(GL_FRAMEBUFFER, outFbo);
                glViewport(0, 0, l2W, l2H);
                glUseProgram(progCoarse);
                glUniform2f(glGetUniformLocation(progCoarse, "uScale"), 1.0f, 1.0f);
                glUniform2f(glGetUniformLocation(progCoarse, "uL2Size"),
                            static_cast<float>(l2W), static_cast<float>(l2H));
                glUniform1f(glGetUniformLocation(progCoarse, "uEncodeUnorm"), encUnorm);
                glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, s);
                glUniform1i(glGetUniformLocation(progCoarse, "uSrcL2"), 0);
                glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, d);
                glUniform1i(glGetUniformLocation(progCoarse, "uDstL2"), 1);
                glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            };
            coarse(tPL2, tCL2, fCFwd);
            coarse(tCL2, tPL2, fCBwd);

            unbindAllTex();
            glBindFramebuffer(GL_FRAMEBUFFER, fFine);
            glViewport(0, 0, fW, fH);
            glUseProgram(progFine);
            glUniform2f(glGetUniformLocation(progFine, "uScale"), 1.0f, 1.0f);
            glUniform2f(glGetUniformLocation(progFine, "uL1Size"),
                        static_cast<float>(l1W), static_cast<float>(l1H));
            glUniform1f(glGetUniformLocation(progFine, "uEncodeUnorm"), encUnorm);
            glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, tPL1);
            glUniform1i(glGetUniformLocation(progFine, "uPrevL1"), 0);
            glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, tCL1);
            glUniform1i(glGetUniformLocation(progFine, "uCurrL1"), 1);
            glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, tCFwd);
            glUniform1i(glGetUniformLocation(progFine, "uCoarseFwd"), 2);
            glActiveTexture(GL_TEXTURE3); glBindTexture(GL_TEXTURE_2D, tCBwd);
            glUniform1i(glGetUniformLocation(progFine, "uCoarseBwd"), 3);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

            unbindAllTex();
            glBindFramebuffer(GL_FRAMEBUFFER, fSmooth);
            glViewport(0, 0, fW, fH);
            glUseProgram(progSmooth);
            glUniform2f(glGetUniformLocation(progSmooth, "uScale"), 1.0f, 1.0f);
            glUniform2f(glGetUniformLocation(progSmooth, "uFlowSize"),
                        static_cast<float>(fW), static_cast<float>(fH));
            glUniform1f(glGetUniformLocation(progSmooth, "uEncodeUnorm"), encUnorm);
            glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, tFine);
            glUniform1i(glGetUniformLocation(progSmooth, "uInFlow"), 0);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);

            // PresentInterpolated at phase=0.5 with CAS Medium + Debanding + Natural Auto-HDR
            unbindAllTex();
            glBindFramebuffer(GL_FRAMEBUFFER, fboOut);
            glViewport(0, 0, W, H);
            glUseProgram(progInterp);
            glUniform2f(glGetUniformLocation(progInterp, "uScale"), 1.0f, 1.0f);
            glUniform2f(glGetUniformLocation(progInterp, "uTexelSize"),
                        1.0f / static_cast<float>(W), 1.0f / static_cast<float>(H));
            glUniform1f(glGetUniformLocation(progInterp, "uSharpenStrength"), 0.55f);
            glUniform1f(glGetUniformLocation(progInterp, "uDebandStrength"), 1.0f);
            glUniform4f(glGetUniformLocation(progInterp, "uHdrParams"), 1.0f, 1.10f, 1.12f, 0.14f);
            glUniform1f(glGetUniformLocation(progInterp, "uPhase"), 0.5f);
            glUniform1f(glGetUniformLocation(progInterp, "uDecodeUnorm"), encUnorm);
            glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, texF1);
            glUniform1i(glGetUniformLocation(progInterp, "uCurrTex"), 0);
            glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, texF0);
            glUniform1i(glGetUniformLocation(progInterp, "uPrevTex"), 1);
            glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, tSmooth);
            glUniform1i(glGetUniformLocation(progInterp, "uFlowTex"), 2);
            glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
            unbindAllTex();
            glBindVertexArray(0);
        };

        // Warmup + 10 timed iterations for realistic GPU per-frame latency
        runFullPipelineOnce();
        glFinish();
        double t0 = NowMonotonicSec();
        constexpr int kBenchIters = 10;
        for (int i = 0; i < kBenchIters; ++i) {
            runFullPipelineOnce();
        }
        glFinish();
        report.gpuFlowMs = ((NowMonotonicSec() - t0) * 1000.0) / static_cast<double>(kBenchIters);

        // Read back interpolated frame & verify optical-flow midpoint + static HUD lock
        std::vector<uint8_t> bufOut(static_cast<size_t>(W) * static_cast<size_t>(H) * 4, 0);
        glBindFramebuffer(GL_FRAMEBUFFER, fboOut);
        glReadPixels(0, 0, W, H, GL_RGBA, GL_UNSIGNED_BYTE, bufOut.data());
        glBindFramebuffer(GL_FRAMEBUFFER, 0);

        report.interpBarCenterX = ComputeBarCentroidX(bufOut, W, H / 2, 180, 340);
        report.interpMidpointLuma = SampleBoxMeanLuma(bufOut, W, H, 256, H / 2, 4);
        double leftEdge = SampleBoxMeanLuma(bufOut, W, H, 224, H / 2, 3);
        double rightEdge = SampleBoxMeanLuma(bufOut, W, H, 288, H / 2, 3);
        report.interpGhostEdgeLuma = 0.5 * (leftEdge + rightEdge);

        // Verify upright video orientation: top-left HUD box (y=28..72 in H.264) must land at GL top (y=H-50),
        // while GL bottom (y=50) must stay dark background (regression guard against OES Y-flip).
        double glTopHud = SampleBoxMeanLuma(bufOut, W, H, 72, H - 50, 6);
        double glBotBg = SampleBoxMeanLuma(bufOut, W, H, 72, 50, 6);
        report.staticHudLuma = glTopHud;

        GLenum glErr = glGetError();
        report.opticalFlowOk = (glErr == GL_NO_ERROR) &&
                               (std::fabs(report.interpBarCenterX - 256.0) <= 6.0) &&
                               (report.interpMidpointLuma >= 165.0);
        report.hudLockOk = (glTopHud >= 180.0 && glBotBg < 80.0);

        DeleteTextureAndFbo(tPL1, fPL1); DeleteTextureAndFbo(tCL1, fCL1);
        DeleteTextureAndFbo(tPL2, fPL2); DeleteTextureAndFbo(tCL2, fCL2);
        DeleteTextureAndFbo(tCFwd, fCFwd); DeleteTextureAndFbo(tCBwd, fCBwd);
        DeleteTextureAndFbo(tFine, fFine); DeleteTextureAndFbo(tSmooth, fSmooth);
    }

    // Cleanup all GL & EGL resources cleanly
    if (nativeImage != nullptr) {
        OH_NativeImage_Destroy(&nativeImage);
    }
    if (oesTex != 0) glDeleteTextures(1, &oesTex);
    DeleteTextureAndFbo(texF0, fboF0);
    DeleteTextureAndFbo(texF1, fboF1);
    DeleteTextureAndFbo(texOut, fboOut);
    auto delP = [](GLuint& p) { if (p != 0) { glDeleteProgram(p); p = 0; } };
    delP(progOes); delP(progDown); delP(progCoarse); delP(progFine);
    delP(progSmooth); delP(progReal); delP(progInterp);
    if (quadVbo != 0) glDeleteBuffers(1, &quadVbo);
    if (quadVao != 0) glDeleteVertexArrays(1, &quadVao);

    eglMakeCurrent(disp, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroySurface(disp, pbuf);
    eglDestroyContext(disp, ctx);

    report.allPassed = report.eglGles3Ok && report.shadersOk && report.nativeImageOk &&
                       report.videoDecoderOk && report.opticalFlowOk && report.hudLockOk;

    OH_LOG_WARN(
        LOG_APP,
        "SelfTest done pass=%{public}d vdec=%{public}s(hw=%{public}d,frames=%{public}d,ms=%{public}.2f) "
        "flowMs=%{public}.2f bar(%{public}.1f->%{public}.1f mid=%{public}.1f luma=%{public}.0f ghost=%{public}.0f) hud=%{public}.0f vsyncHz=%{public}.1f",
        report.allPassed ? 1 : 0,
        report.decoderName.c_str(),
        report.hwDecoderUsed ? 1 : 0,
        report.decodedFrames,
        report.decodeMs,
        report.gpuFlowMs,
        report.frame0BarCenterX,
        report.frame1BarCenterX,
        report.interpBarCenterX,
        report.interpMidpointLuma,
        report.interpGhostEdgeLuma,
        report.staticHudLuma,
        report.measuredVSyncHz
    );
    return report;
}

} // namespace xboxpad
