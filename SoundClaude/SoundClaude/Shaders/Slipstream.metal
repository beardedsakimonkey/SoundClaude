#include <metal_stdlib>
using namespace metal;

struct SlipstreamTunnel {
    float bendAmount;
    float twist;
    float zoom;
    float radius;
    float contraction;
    float displacement;
    float bassGain;
    float trebleGain;
    float lineWidth;
    float railWidth;
    float rails;
    float stars;
    float exposure;
    float fogDistance;
};

struct SlipstreamVertex {
    float4 position [[position]];
    float lane;
    float depth;
    float level;
    float travel;
};

static float2 bend(float z) {
    return float2(3.1 * sin(z * 0.132) + 1.3 * sin(z * 0.21),
                  2.3 * cos(z * 0.168));
}

vertex SlipstreamVertex slipstreamVertex(uint id [[vertex_id]], uint row [[instance_id]],
                                         constant float4 &frame [[buffer(0)]],
                                         constant float *contour [[buffer(1)]],
                                         constant SlipstreamTunnel &settings [[buffer(2)]]) {
    float travel = frame.z;
    int halfRing = int(frame.w);
    int sampleIndex = int(id / 2);
    float turn = float(sampleIndex) / (2 * halfRing);
    float lane = turn * 128; // Keep star and rail spacing independent of mesh resolution.
    float level = contour[abs(sampleIndex - halfRing)];

    // Anchor the mesh to the tunnel so that each illuminated rib passes the camera.
    float z = 0.5 * (floor(2 * travel) + float(row + id % 2));
    float depth = z - travel;
    float twist = 0.5 * sin(z * 0.15) + 0.22 * sin(travel * 0.23);
    // Peaks pull the circular wall inward at the same angles as the glowing contours.
    float angle = turn * 2 * M_PI_F + settings.twist * twist;
    float radius = max(0.25, settings.radius - settings.contraction * level * level);
    float2 wall = radius * float2(cos(angle), sin(angle));
    float2 heading = (bend(travel + 7) - bend(travel)) / 7;
    float2 xy = wall + settings.bendAmount * (bend(z) - bend(travel) - heading * depth);
    float2 projection = settings.zoom * min(frame.x, frame.y) / frame.xy;
    float4 clip = float4(xy * projection, depth - 0.05, depth);
    return {clip, lane, depth, level, travel};
}

// Keep the thin cores visible as the rings recede.
static float neon(float d, float width, float pixel) {
    float aa = max(pixel, 0.001);
    float core = saturate((width - d) / aa + 0.5) * min(1.0, 2 * width / aa);
    return core + 0.38 * exp(-d / (4 * width)) + 0.12 * exp(-d / (16 * width));
}

// Seed stars in mesh coordinates so they follow the wall through each bend.
static float wallStars(float2 grid) {
    float2 cell = floor(grid);
    float3 seed = fract(cell.xyx * float3(0.1031, 0.1030, 0.0973));
    seed += dot(seed, seed.yxz + 33.33);
    seed = fract((seed.xxy + seed.yxx) * seed.zyx);

    float2 offset = fract(grid) - (0.16 + 0.68 * seed.xy);
    // Widen subpixel stars and reduce their intensity as they recede.
    float radius = 0.033 + 0.03 * seed.z;
    float2 pixel = 0.4 * fwidth(grid);
    float2 width = sqrt(radius * radius + pixel * pixel);
    float2 d = offset / width;
    float intensity = radius * radius / (width.x * width.y);
    float glow = exp(-dot(d, d)) + 0.09 * exp(-0.18 * dot(d, d));
    return glow * intensity * smoothstep(0.36, 1.0, seed.z);
}

fragment float4 slipstreamFragment(SlipstreamVertex in [[stage_in]],
                                    constant float2 &pulse [[buffer(0)]],
                                    constant SlipstreamTunnel &settings [[buffer(1)]]) {
    float z = in.depth + in.travel;
    float bass = saturate(pulse.x * settings.bassGain);
    float highs = saturate(pulse.y * settings.trebleGain);
    float lane = in.lane;
    float ring = 4 * fract(z * 0.25);
    float rail = abs(fract(lane / 16) - 0.5) * 16;
    float dx = fwidth(lane);

    // Blend the wall and rails into the next ring.
    constexpr float3 palette[] = {
        float3(0.04, 0.86, 1.0),
        float3(0.68, 0.08, 1.0),
        float3(1.0, 0.24, 0.04),
        float3(0.04, 1.0, 0.48),
        float3(0.12, 0.32, 1.0),
        float3(1.0, 0.05, 0.42),
        float3(1.0, 0.64, 0.04)
    };
    uint index = uint(z * 0.25) % 7;
    float3 tint = palette[index];
    float3 wallTint = mix(tint, palette[(index + 1) % 7], smoothstep(1.0, 3.6, ring));
    float3 color = float3(0.008, 0.012, 0.032);
    float stars = wallStars(float2(lane, z * 6));
    color += mix(float3(0.76, 0.85, 1.0), wallTint, 0.32) * stars * settings.stars;

    // Shift all contours together to keep them one tunnel unit apart at every lane.
    float phase = z - settings.displacement * in.level * in.level;
    float contour = abs(phase - round(phase));
    color += wallTint * (0.04 + 0.09 * in.level) * exp(-contour * 5);
    color += (wallTint + 0.16 * highs) * neon(contour, settings.lineWidth, fwidth(phase)) * (0.62 + bass);

    float beam = settings.rails * neon(rail, settings.railWidth, dx);
    color += (wallTint + 0.35) * beam * (1.1 + 0.35 * cos(z * 2.1));

    // Fade after tone mapping so even the brightest rails disappear into the view's clear color.
    float fogDepth = max(in.depth - 6.0, 0.0) / settings.fogDistance;
    float visibility = exp(-fogDepth * fogDepth);
    return float4((1 - exp(-color * settings.exposure)) * visibility, 1);
}
