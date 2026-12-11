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
    // Project ripples onto the lake. The reflected sunlight breaks into
    // narrower bands as the water approaches the horizon.
    float below = max(y - 0.51, 0.001);
    float z = 2.4 / below;
    float x = p.x * z;
    float wave = sin(8 * z + 1.2 * sin(2 * x + z) + frame.z * 3)
               + 0.6 * sin(19 * z - 3 * x - frame.z * 2);
    float glint = smoothstep(0.35, 1.6, wave) * smoothstep(0.06, 0.24, below);
    float3 water = mix(float3(0.61, 0.13, 0.43), float3(0.026, 0.022, 0.16),
                       smoothstep(0.0, 0.42, below));
    water += float3(0.16, 0.24, 0.56) * glint;
    water += float3(1.0, 0.39, 0.13) * exp(-abs(p.x) * (9 + 9 * below))
           * (0.18 + glint + 0.66 * exp(-6 * below)) * (1 + bass);
    sky = mix(sky, water, smoothstep(0.51, 0.52, y));
    sky += (hashCell(position.xy) - 0.5) / 110;
    return float4(sky, 1);
}

struct Ridge {
    float4 position [[position]];
    float3 world;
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
    // Each strip joins two adjacent history samples. Move the mesh one
    // row per sample so its shape stays fixed as the camera pulls back.
    uint age = instance + id % 2;
    float sampleAge = age + frame.w;
    float z = 1.5 + 0.5 * sampleAge;
    float along = z - 5 * frame.z;
    float u = float(id / 2) / (grid.x * 4) - 1;
    float x = u * (14 + 88 * u * u);
    // Spread the full spectrum over the banks. Blend in the live signal
    // so the foreground reacts before a new row enters the frame.
    float band = (0.5 + 0.5 * sign(x) * saturate((abs(x) - 1.5) / 7)) * (grid.x - 1);
    float energy = 0;
    if (age < grid.y) {
        float past = spectrum(history + age * grid.x, grid.x, band);
        float live = spectrum(history, grid.x, band);
        energy = mix(past, live, 0.55 * (1 - smoothstep(4.0, 12.0, z)))
               * (1 - smoothstep(12.0, float(grid.y - 1), sampleAge));
    }

    float bank = abs(x - 0.52 * sin(along * 0.42)) - 2.1;
    float peaks = 0.48 + 0.23 * sin(x * 0.68 + along * 0.72)
                + 0.18 * cos(x * 1.17 - along * 0.38)
                + 0.09 * sin(x * 2.4 + along * 1.32);
    float height = min(12.0, max(0.0, bank)) * (peaks + 0.42 * energy * energy)
                 + 0.24 * sin(x * 3 + along * 2) - 0.24 + min(bank, 0.0)
                 + 1.6 * energy * energy * smoothstep(-1.2, 1.5, bank);
    // Keep the leading edge under water even on ultrawide displays.
    height = mix(-0.5, height, smoothstep(2.0, 3.8, z));
    float cameraX = 0.8 * sin(frame.z * 0.38);
    float4 clip = float4(2 * (x - cameraX) * frame.y / frame.x,
                         2 * (height - 2.4) - 0.02 * z, z - 1, z);
    return { clip, float3(x, height, z), energy };
}

fragment float4 afterglowRidgeFragment(Ridge ridge [[stage_in]]) {
    float3 p = ridge.world;
    float3 normal = normalize(cross(dfdx(p), dfdy(p)));
    float sunlight = saturate(dot(normal, normalize(float3(-0.08 * p.x, 0.45, 1))));
    float near = 1 - smoothstep(4.0, 22.0, p.z);
    float3 ink = mix(float3(1, 0.18, 0.53), float3(0.06, 0.87, 1), near);
    float3 rock = float3(0.025, 0.014, 0.12) + float3(0.29, 0.052, 0.34) * sunlight;
    rock += float3(0.52, 0.14, 0.09) * pow(sunlight, 5.0);
    rock += ink * (0.08 + ridge.energy * 0.32) * saturate(normal.y);

    // Light the elevation contours and the shore, fading subpixel lines.
    float level = p.y * 1.5;
    float width = max(fwidth(level), 0.001);
    float d = abs(fract(level + 0.5) - 0.5) / width;
    float line = (1 - smoothstep(0.25, 1.5, d)) * (1 - smoothstep(0.15, 0.5, width));
    rock += ink * (0.42 + ridge.energy) * (line + 0.24 * exp(-d * 0.35));
    rock += ink * exp(-abs(level) * 9);
    if (p.y < 0) discard_fragment();
    float haze = smoothstep(7.0, 57.0, p.z);
    return float4(mix(rock, float3(0.95, 0.32, 0.42), haze), 1);
}
