#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct RetroUniforms {
    float2 scale;       // NDC quad scale for aspect ratio
    float2 sourceSize;  // Source game texture width/height
    float2 outputSize;  // Output drawable width/height
    uint rotation;      // 0, 1 (90 CCW), 2 (180), 3 (270)
    uint filterMode;    // 0 = Sharp Bilinear, 1 = Nearest, 2 = CRT Scanlines, 3 = Smooth
};

vertex VertexOut retro_vertex(uint vid [[vertex_id]],
                              constant RetroUniforms &u [[buffer(0)]]) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    constexpr float2 baseUV[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };

    float2 uv = baseUV[vid];
    if (u.rotation == 1) {
        uv = float2(1.0 - uv.y, uv.x);
    } else if (u.rotation == 2) {
        uv = float2(1.0 - uv.x, 1.0 - uv.y);
    } else if (u.rotation == 3) {
        uv = float2(uv.y, 1.0 - uv.x);
    }

    VertexOut out;
    out.position = float4(positions[vid] * u.scale, 0.0, 1.0);
    out.uv = uv;
    return out;
}

fragment float4 retro_fragment(VertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]],
                               constant RetroUniforms &u [[buffer(0)]]) {
    constexpr sampler linearSampler(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    constexpr sampler nearestSampler(mag_filter::nearest, min_filter::nearest, address::clamp_to_edge);

    if (u.filterMode == 1) {
        // Raw crisp nearest-neighbor pixel art
        return float4(tex.sample(nearestSampler, in.uv).rgb, 1.0);
    }

    if (u.filterMode == 3) {
        // Classic smooth bilinear
        return float4(tex.sample(linearSampler, in.uv).rgb, 1.0);
    }

    // Sharp Bilinear (also base for CRT mode): crisp pixel edges without shimmer on 4K TVs
    float2 texel = in.uv * u.sourceSize;
    float2 texelCenter = floor(texel) + 0.5;
    float2 dist = texel - texelCenter;
    float2 scaleRatio = max(float2(1.0), floor((u.outputSize * u.scale) / max(u.sourceSize, float2(1.0))));
    float2 sharpDist = clamp(dist * scaleRatio, -0.5, 0.5);
    float2 sharpUV = (texelCenter + sharpDist) / u.sourceSize;

    float3 rgb = tex.sample(linearSampler, sharpUV).rgb;

    if (u.filterMode == 2) {
        // Gentle warm CRT scanlines + subtle vignette (eye-friendly on 4K OLED/MiniLED)
        float scan = sin(in.uv.y * u.sourceSize.y * 3.14159265 * 2.0);
        float scanMask = mix(0.82, 1.04, 0.5 + 0.5 * scan);
        float2 centered = in.uv * 2.0 - 1.0;
        float vig = clamp(1.0 - dot(centered, centered) * 0.14, 0.78, 1.0);
        rgb = saturate(rgb * scanMask * vig * 1.06);
    }

    return float4(rgb, 1.0);
}
