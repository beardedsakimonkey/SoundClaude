#include <metal_stdlib>
using namespace metal;

vertex float4 afterglowSkyVertex(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 0, 1);
}

static float hashCell(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.1030, 0.0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

fragment float4 afterglowSkyFragment(float4 position [[position]],
                                     constant float4 &frame [[buffer(0)]],
                                     constant float2 &pulse [[buffer(1)]]) {
    float2 size = frame.xy;
    float y = position.y / size.y;
    float2 p = (position.xy - size * float2(0.5, 0.36)) / min(size.x, size.y);
    float bass = saturate(pulse.x * 1.7);
    float treble = saturate(pulse.y * 5);
    float radius = 0.187 + 0.022 * bass;
    float r = length(p);
    float3 sky = mix(float3(0.018, 0.017, 0.084), float3(0.43, 0.105, 0.39),
                     smoothstep(0.0, 0.56, y));
    sky += float3(0.62, 0.17, 0.035) * exp(-4.5 * r) * (1.0 + bass);
    sky += float3(0.42, 0.15, 0.09) * exp(-18.0 * abs(y - 0.51));

    float2 cell = p * 34.0;
    float seed = hashCell(floor(cell));
    float2 offset = float2(seed, hashCell(floor(cell) + 13.0));
    float d = length(fract(cell) - 0.15 - offset * 0.7);
    float twinkle = 0.6 + 0.4 * sin(frame.z * 2 + 130 * seed);
    sky += float3(0.7, 0.84, 1) * (twinkle + treble) * exp(-d * 50)
        * smoothstep(0.53, 0.96, seed) * (1 - smoothstep(0.18, 0.49, y));

    float h = p.y / radius;
    float3 sun = mix(float3(1, 0.95, 0.59), float3(1, 0.13, 0.35), saturate(h * 0.62 + 0.48));
    float gap = smoothstep(-0.35, 1.0, h) * 0.43;
    float stripe = abs(fract(h * 7.0) - 0.5);
    float aa = fwidth(h) * 3.5;
    float mask = smoothstep(gap - aa, gap + aa, stripe);
    mask = mix(1.0, mask, smoothstep(-0.35, -0.17, h));
    sky = mix(sky, sun, mask * (1 - smoothstep(radius - fwidth(r), radius, r)));
    sky += (hashCell(position.xy) - 0.5) / 110;
    return float4(sky, 1);
}

struct Ridge {
    float4 position [[position]];
    float distance;
    float depth;
    float energy;
};

// A cubic B-spline smooths the spectrum without overshooting narrow peaks.
static float spectrum(constant float *row, int count, float x) {
    int i = int(x);
    float t = fract(x);
    float s = 1 - t;
    float4 weights = float4(s*s*s, 4 - 6*t*t + 3*t*t*t, 4 - 6*s*s + 3*s*s*s, t*t*t);
    int4 indices = clamp(i + int4(-1, 0, 1, 2), 0, count - 1);
    return dot(weights, float4(row[indices.x], row[indices.y], row[indices.z], row[indices.w])) / 6;
}

vertex Ridge afterglowRidgeVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                  constant float4 &frame [[buffer(0)]],
                                  constant float *history [[buffer(1)]],
                                  constant uint2 &grid [[buffer(2)]]) {
    float u = float(id / 2) / (grid.x * 8);
    float depth = float(instance) / (grid.y - 1);
    uint age = grid.y - instance - 1;
    float x = (u - 0.5) * (1 + 0.85 * u * (1 - u) * (1 - depth));
    float band = saturate(x + 0.5) * (grid.x - 1);
    constant float *row = history + age * grid.x;
    float energy = spectrum(row, grid.x, band);
    if (age > 0) {
        energy = mix(spectrum(row + grid.x, grid.x, band), energy, frame.w);
    }

    float base = 0.55 + 0.45 * depth * depth;
    float valley = smoothstep(0.0, 0.47, abs(x));
    float crest = base - valley * 0.10 - (0.10 + 0.20 * depth) * energy * energy;
    float y = id % 2 == 0 ? crest - 0.035 : base + 0.09;
    return { float4(u * 2 - 1, 1 - y * 2, 0, 1), (y - crest) * frame.y, depth, energy };
}

fragment float4 afterglowRidgeFragment(Ridge ridge [[stage_in]]) {
    float d = ridge.distance / length(float2(dfdx(ridge.distance), 1.0));
    float z = ridge.depth;
    float3 ink = mix(float3(1, 0.36, 0.31), float3(0.74, 0.29, 1), smoothstep(0.05, 0.58, z));
    ink = mix(ink, float3(0.10, 0.94, 1), smoothstep(0.55, 0.98, z));
    float3 rock = mix(float3(0.25, 0.048, 0.24), float3(0.012, 0.014, 0.065), smoothstep(0.0, 0.72, z));
    float edge = 1 - smoothstep(0.25, 1.55 + z, abs(d));
    float glow = exp(-abs(d) * 0.19);
    float light = 0.48 + 0.80 * ridge.energy;
    float alpha = smoothstep(-1.1, 0.0, d);
    float3 color = rock * alpha + ink * light * (edge + 0.32 * glow);
    return float4(color, max(alpha, edge));
}
