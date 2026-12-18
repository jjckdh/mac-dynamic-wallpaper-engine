import Foundation

enum MetalShaderSources {
    static let librarySource = """
#include <metal_stdlib>
using namespace metal;

struct ShaderUniforms {
    float time;
    float2 resolution;
    float speed;
    float intensity;
    float colorShift;
    float scale;
    float padding;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(positions[vid], 0.0, 1.0);
    out.uv = positions[vid] * 0.5 + 0.5;
    return out;
}

static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float valueNoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static inline float3 hueShift(float3 col, float shift) {
    const float3 k = float3(0.57735, 0.57735, 0.57735);
    float cosA = cos(shift * 6.2831853);
    return col * cosA + cross(k, col) * sin(shift * 6.2831853) + k * dot(k, col) * (1.0 - cosA);
}

fragment float4 aurora_fragment(VertexOut in [[stage_in]], constant ShaderUniforms &u [[buffer(0)]]) {
    float aspect = max(0.5, u.resolution.x / max(1.0, u.resolution.y));
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0) * u.scale;
    float t = u.time * u.speed * 0.42;

    float3 bg = mix(float3(0.035, 0.055, 0.095), float3(0.075, 0.115, 0.165), in.uv.y);
    float wave1 = sin(p.x * 2.4 + t + sin(p.y * 1.8 - t * 0.7)) * 0.25;
    float wave2 = cos(p.x * 3.7 - t * 1.2 + valueNoise(p * 1.8 + t * 0.25)) * 0.22;
    float band1 = exp(-abs(p.y - wave1 + 0.06) * 5.2);
    float band2 = exp(-abs(p.y - wave2 - 0.10) * 6.0);

    float3 c1 = float3(0.14, 0.78, 0.65);
    float3 c2 = float3(0.32, 0.52, 0.92);
    float3 c3 = float3(0.84, 0.40, 0.24);

    float3 glow = c1 * band1 * 0.85 + c2 * band2 * 0.70 + c3 * band1 * band2 * 0.55;
    float3 col = bg + glow * u.intensity * (0.75 + 0.25 * valueNoise(p * 3.0 - t));
    col = hueShift(col, u.colorShift);
    return float4(clamp(col, 0.0, 1.0), 1.0);
}

fragment float4 liquid_silk_fragment(VertexOut in [[stage_in]], constant ShaderUniforms &u [[buffer(0)]]) {
    float aspect = max(0.5, u.resolution.x / max(1.0, u.resolution.y));
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0) * (1.4 * u.scale);
    float t = u.time * u.speed * 0.35;

    for (int i = 0; i < 4; i++) {
        float fi = float(i + 1);
        p += float2(
            0.28 / fi * sin(fi * 1.6 * p.y + t + fi * 0.7),
            0.28 / fi * cos(fi * 1.4 * p.x - t * 0.9 + fi * 1.1)
        );
    }

    float fold = 0.5 + 0.5 * sin(p.x * 2.2 + p.y * 1.9 + t);
    float sheen = pow(max(0.0, 0.5 + 0.5 * cos(p.x * 3.1 - p.y * 2.4)), 2.5);

    float3 baseWarm = float3(0.11, 0.09, 0.08);
    float3 copper = float3(0.77, 0.35, 0.20);
    float3 amber = float3(0.90, 0.68, 0.44);

    float3 col = mix(baseWarm, copper * u.intensity, smoothstep(0.15, 0.88, fold));
    col += amber * sheen * 0.38 * u.intensity;
    col = hueShift(col, u.colorShift);
    return float4(clamp(col, 0.0, 1.0), 1.0);
}

fragment float4 deep_nebula_fragment(VertexOut in [[stage_in]], constant ShaderUniforms &u [[buffer(0)]]) {
    float aspect = max(0.5, u.resolution.x / max(1.0, u.resolution.y));
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0) * u.scale;
    float t = u.time * u.speed * 0.22;

    float n1 = valueNoise(p * 2.2 + float2(t, -t * 0.6));
    float n2 = valueNoise(p * 4.5 - float2(t * 0.8, t * 0.4));
    float cloud = smoothstep(0.25, 0.90, n1 * 0.65 + n2 * 0.35);

    float3 space = float3(0.03, 0.035, 0.065);
    float3 indigo = float3(0.22, 0.31, 0.62);
    float3 teal = float3(0.12, 0.52, 0.49);

    float3 col = space + mix(indigo, teal, n2) * cloud * u.intensity * 0.95;

    float2 grid = floor(p * 32.0);
    float2 local = fract(p * 32.0) - 0.5;
    float starRnd = hash21(grid);
    if (starRnd > 0.92) {
        float dist = length(local);
        float twinkle = 0.55 + 0.45 * sin(t * 9.0 + starRnd * 50.0);
        float star = smoothstep(0.18, 0.01, dist) * twinkle;
        col += float3(0.95, 0.92, 0.85) * star * u.intensity;
    }

    col = hueShift(col, u.colorShift);
    return float4(clamp(col, 0.0, 1.0), 1.0);
}

fragment float4 topo_lines_fragment(VertexOut in [[stage_in]], constant ShaderUniforms &u [[buffer(0)]]) {
    float aspect = max(0.5, u.resolution.x / max(1.0, u.resolution.y));
    float2 p = (in.uv - 0.5) * float2(aspect, 1.0) * (1.8 * u.scale);
    float t = u.time * u.speed * 0.20;

    float elevation = valueNoise(p * 1.4 + float2(t, t * 0.5)) * 0.65
        + valueNoise(p * 2.8 - float2(t * 0.6, t * 0.3)) * 0.35;

    float contour = abs(fract(elevation * 11.0) - 0.5);
    float line = 1.0 - smoothstep(0.015, 0.065, contour);

    float3 paperDark = float3(0.085, 0.090, 0.088);
    float3 lineTint = mix(float3(0.24, 0.62, 0.56), float3(0.84, 0.45, 0.28), elevation);
    float3 col = paperDark + lineTint * line * 0.85 * u.intensity;
    col = hueShift(col, u.colorShift);
    return float4(clamp(col, 0.0, 1.0), 1.0);
}

fragment float4 cyber_horizon_fragment(VertexOut in [[stage_in]], constant ShaderUniforms &u [[buffer(0)]]) {
    float2 uv = in.uv;
    float t = u.time * u.speed;
    float3 sky = mix(float3(0.12, 0.07, 0.16), float3(0.04, 0.05, 0.10), smoothstep(0.45, 1.0, uv.y));

    if (uv.y >= 0.45) {
        float2 sunPos = float2(0.5, 0.56);
        float aspect = max(0.5, u.resolution.x / max(1.0, u.resolution.y));
        float2 d = (uv - sunPos) * float2(aspect, 1.0);
        float dist = length(d);
        float sunMask = smoothstep(0.17, 0.16, dist);
        float scan = step(0.28, fract(uv.y * 28.0 - t * 0.4)) + step(0.62, uv.y);
        float3 sunCol = mix(float3(0.92, 0.34, 0.24), float3(0.98, 0.74, 0.30), smoothstep(0.45, 0.72, uv.y));
        sky = mix(sky, sunCol * clamp(scan, 0.0, 1.0) * u.intensity, sunMask);
        return float4(clamp(hueShift(sky, u.colorShift), 0.0, 1.0), 1.0);
    }

    float depth = 0.48 - uv.y;
    float px = (uv.x - 0.5) / max(0.04, depth) * u.scale;
    float pz = 0.35 / max(0.04, depth) + t * 1.1;

    float gx = abs(fract(px) - 0.5);
    float gz = abs(fract(pz) - 0.5);
    float line = max(1.0 - smoothstep(0.02, 0.07, gx), 1.0 - smoothstep(0.02, 0.07, gz));
    float fade = smoothstep(0.02, 0.25, depth);

    float3 floorCol = float3(0.04, 0.04, 0.08) + float3(0.24, 0.75, 0.85) * line * fade * 0.9 * u.intensity;
    return float4(clamp(hueShift(floorCol, u.colorShift), 0.0, 1.0), 1.0);
}
"""
}
