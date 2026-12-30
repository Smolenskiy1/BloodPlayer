#include <metal_stdlib>
using namespace metal;

// MARK: - Shared Uniforms (48 bytes, 16-byte aligned, mirrors Swift VisualUniforms)

struct VisualUniforms {
    float2 resolution;     // viewport size in pixels
    float  time;           // accumulated time in seconds
    float  bass;           // 0..1
    float  mid;            // 0..1
    float  high;           // 0..1
    float  beat;           // 0..1 beat impulse
    float  accentMix;      // 0 = blood (#E0122F), 1 = yandex wave (#FF3B1F -> #FFB800)
    float  speed;          // 0.25..2.0 playback speed multiplier
    float  intensity;      // 0.4..2.0 brightness / glow multiplier
    float  _pad0;
    float  _pad1;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

// Fullscreen triangle without a vertex buffer
vertex VertexOut fullscreenVertex(uint vertexID [[vertex_id]]) {
    float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = positions[vertexID] * 0.5 + 0.5;
    return out;
}

// MARK: - Color Helpers

constant float3 kObsidian = float3(0.067, 0.051, 0.055); // #110D0E
constant float3 kWine     = float3(0.290, 0.024, 0.071); // #4A0612
constant float3 kBlood    = float3(0.878, 0.071, 0.184); // #E0122F
constant float3 kBright   = float3(1.000, 0.208, 0.314); // #FF3550
constant float3 kYMRed    = float3(1.000, 0.231, 0.122); // #FF3B1F
constant float3 kYMGold   = float3(1.000, 0.722, 0.000); // #FFB800

static inline float3 primaryAccent(float accentMix) {
    return mix(kBlood, kYMRed, accentMix);
}

static inline float3 brightAccent(float accentMix) {
    return mix(kBright, kYMGold, accentMix);
}

static inline float2 centeredUV(float2 uv, float2 res) {
    float2 p = uv * 2.0 - 1.0;
    p.x *= res.x / max(res.y, 1.0);
    return p;
}

static inline float3 finishColor(float3 col, float intensity) {
    col *= max(0.35, intensity);
    return col / (1.0 + col * 0.35);
}

// MARK: - Noise / Hash Helpers

static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float noise2D(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);

    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));

    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

static inline float fbm(float2 p) {
    float value = 0.0;
    float amp = 0.5;
    float2x2 rot = float2x2(0.8, 0.6, -0.6, 0.8);
    for (int i = 0; i < 4; i++) {
        value += amp * noise2D(p);
        p = rot * p * 2.03 + float2(1.7, 9.2);
        amp *= 0.5;
    }
    return value;
}

static inline float sampleBand(constant float *bands, float t) {
    float clamped = clamp(t, 0.0, 1.0) * 63.0;
    int i0 = int(floor(clamped));
    int i1 = min(63, i0 + 1);
    float f = fract(clamped);
    return mix(bands[i0], bands[i1], f);
}

// MARK: - 1. Circular Spectrum Halo (Ореол спектра)

fragment float4 circularHaloFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 p = centeredUV(in.uv, u.resolution);
    float len = length(p);
    float angle = atan2(p.y, p.x);

    float sym = abs(angle) / M_PI_F;
    float amp = sampleBand(bands, sym) * 0.24;

    float r = 0.28 + 0.06 * u.bass;
    float ringDist = abs(len - r - amp);
    float glow = exp(-ringDist * 18.0);
    float core = smoothstep(0.018, 0.0, ringDist);

    float innerPulse = exp(-abs(len - (r * 0.72 + u.beat * 0.04)) * 22.0) * (0.35 + u.mid * 0.6);

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);

    float3 col = kObsidian;
    float radialWash = exp(-len * 2.1) * (0.18 + 0.32 * u.bass + 0.25 * u.beat);
    col += mix(kWine, acc1, u.accentMix * 0.5) * radialWash;

    float3 haloCol = mix(acc1, acc2, clamp(amp * 3.5 + sym * 0.35, 0.0, 1.0));
    col += haloCol * glow * (0.9 + 0.5 * u.high);
    col += mix(acc2, float3(1.0), 0.55) * core * 0.9;
    col += acc1 * innerPulse;

    float stars = pow(hash21(floor(p * 110.0) + floor(t * 2.0)), 22.0);
    col += acc2 * stars * u.high * 0.8;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 2. Aurora Flow (Северное сияние)

fragment float4 auroraFlowFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 uv = in.uv;
    float2 p = centeredUV(uv, u.resolution);

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);
    float3 topBase = mix(kWine, kYMRed * 0.45, u.accentMix);

    float3 col = mix(kObsidian, topBase, smoothstep(0.0, 0.85, uv.y) * (0.55 + 0.25 * u.bass));

    for (int i = 0; i < 4; i++) {
        float fi = float(i);
        float bandVal = sampleBand(bands, fi * 0.22 + 0.08);
        float spd = 0.28 + fi * 0.11;
        float freq = 2.0 + fi * 0.85;
        float energy = (i == 0 ? u.bass : (i == 1 ? u.mid : (i == 2 ? u.high : (u.bass + u.mid) * 0.5)));

        float n = fbm(float2(p.x * 1.4 + fi * 3.1, uv.y * 2.5 + t * 0.2));
        float waveY = 0.25 + fi * 0.15 + 0.14 * sin(p.x * freq + t * spd + n * 3.0) * (0.6 + energy);
        float dist = abs(uv.y - waveY);
        float curtain = exp(-dist * (7.0 - energy * 2.5)) * (0.35 + energy * 0.75 + bandVal * 0.35);

        float3 layerCol = mix(acc1, acc2, clamp(fi / 3.0 + n * 0.35, 0.0, 1.0));
        col += layerCol * curtain * 0.72;
    }

    col += acc2 * u.beat * 0.10 * smoothstep(0.2, 0.9, uv.y);
    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 3. Synthwave Grid (Ретро-сетка)

fragment float4 synthwaveGridFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 uv = centeredUV(in.uv, u.resolution);
    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);

    float horizonY = -0.05;
    float y = uv.y - horizonY;
    float3 col = kObsidian;

    if (y >= 0.0) {
        col = mix(mix(kWine, acc1 * 0.55, u.accentMix * 0.6), kObsidian, smoothstep(0.0, 0.9, y));

        float2 sunPos = float2(0.0, 0.26 + u.bass * 0.02);
        float sunDist = length(uv - sunPos);
        float sunRadius = 0.28 + u.beat * 0.015;
        if (sunDist < sunRadius) {
            float st = clamp((uv.y - (sunPos.y - sunRadius)) / (2.0 * sunRadius), 0.0, 1.0);
            float3 sunCol = mix(acc1, mix(acc2, float3(1.0, 0.92, 0.55), 0.65), st);
            float stripe = step(0.18 + (1.0 - st) * 0.32, fract((uv.y - t * 0.04) * 14.0));
            float mask = st > 0.55 ? 1.0 : stripe;
            col = mix(col, sunCol, mask);
        }
        col += mix(acc1, acc2, 0.5) * exp(-max(0.0, sunDist - sunRadius) * 6.0) * (0.45 + 0.45 * u.high);
    } else {
        float2 p = float2(uv.x, 1.0) / abs(y - 0.001);
        float zSpeed = 1.5 + u.bass * 2.5;
        float z = p.y + t * zSpeed;

        float gx = abs(fract(p.x * 0.55) - 0.5);
        float gz = abs(fract(z * 0.35) - 0.5);
        float lineX = smoothstep(0.045, 0.0, gx);
        float lineZ = smoothstep(0.055, 0.0, gz);
        float grid = max(lineX, lineZ);

        float fade = smoothstep(0.0, 0.35, abs(y)) * exp(-abs(p.y) * 0.06);
        float eqBoost = sampleBand(bands, clamp(abs(uv.x) * 0.7, 0.0, 1.0));
        float3 gridCol = mix(acc1, acc2, 0.4 + 0.4 * eqBoost);

        col = mix(kObsidian, gridCol, grid * fade * (0.9 + 0.6 * u.mid));
        col += acc1 * exp(-abs(y) * 18.0) * (0.35 + 0.35 * u.bass);
    }

    float horizonGlow = exp(-abs(y) * 42.0) * (0.85 + 0.7 * u.high + 0.4 * u.beat);
    col += mix(acc2, float3(1.0), 0.35) * horizonGlow;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 4. Black Hole Accretion (Аккреционный диск)

fragment float4 blackHoleFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 p = centeredUV(in.uv, u.resolution);
    float r = length(p);
    float angle = atan2(p.y, p.x);

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);

    float sphereRadius = 0.18 + 0.02 * u.beat;

    float swirlAngle = angle + 1.2 / (r + 0.15) + t * 0.6;
    float2 swirlUV = float2(cos(swirlAngle), sin(swirlAngle)) * (r * 3.0);

    float disk = fbm(swirlUV + float2(t * 0.15, -t * 0.12));
    float ringBand = sampleBand(bands, clamp((r - sphereRadius) * 1.4, 0.0, 1.0));

    float accretionEnv = exp(-abs(r - (sphereRadius + 0.13 + u.bass * 0.04)) * 7.5);
    float outerHalo = exp(-abs(r - sphereRadius) * 4.5) * 0.5;
    float photonRing = exp(-abs(r - (sphereRadius + 0.015)) * 48.0) * (0.9 + 0.7 * u.beat);

    float3 hotWhite = float3(1.0, 0.94, 0.78);
    float3 diskColor = mix(kBlood, mix(acc2, hotWhite, clamp(disk * 1.35 + u.high * 0.25, 0.0, 1.0)), clamp(accretionEnv * 1.1, 0.0, 1.0));

    float3 col = float3(0.018, 0.012, 0.016);
    float stars = pow(hash21(floor(p * 140.0)), 26.0);
    col += float3(0.85, 0.78, 0.80) * stars * (0.35 + 0.65 * u.high);

    col += diskColor * (accretionEnv * (0.75 + disk * 1.1 + ringBand * 0.6));
    col += acc1 * outerHalo * disk * (0.6 + u.mid * 0.7);
    col += mix(acc2, hotWhite, 0.55) * photonRing;

    float eventHorizon = smoothstep(sphereRadius, sphereRadius + 0.012, r);
    col *= eventHorizon;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 5. Feedback Vortex (Воронка импульсов, ping-pong feedback)

fragment float4 feedbackVortexFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]],
    texture2d<float, access::sample> prevFrame [[texture(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float t = u.time * max(0.2, u.speed);

    float2 uv = in.uv;
    float2 p = centeredUV(uv, u.resolution);
    float r = length(p);
    float angle = atan2(p.y, p.x);

    float2 dir = uv - 0.5;
    float rot = (0.012 + u.bass * 0.018) * max(0.3, u.speed);
    float c = cos(rot);
    float sn = sin(rot);
    float2 prevUV = float2(dir.x * c - dir.y * sn, dir.x * sn + dir.y * c) * (0.985 - u.beat * 0.012) + 0.5;
    float3 trail = prevFrame.sample(s, prevUV).rgb * 0.92;

    float wave = sin(r * 22.0 - t * 5.0 + sin(angle * 4.0) * (0.4 + u.mid * 2.0));
    float ring = pow(max(0.0, wave), 8.0);
    float bandBoost = sampleBand(bands, fract(r * 1.4));

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);

    float3 fresh = mix(acc1, acc2, clamp(bandBoost + u.beat * 0.5, 0.0, 1.0)) * ring * exp(-r * 1.45);
    fresh += mix(acc2, float3(1.0), 0.4) * exp(-r * 6.5) * u.beat * 0.55;

    float3 col = max(trail, kObsidian * 0.25) + fresh * 0.55 * max(0.4, u.intensity);
    col = min(col, float3(1.4));
    return float4(col, 1.0);
}

// MARK: - 6. Rain on Glass (Дождь на стекле)

static inline float dropLayer(float2 uv, float t, float scale) {
    float2 aspect = float2(2.0, 1.0);
    float2 st = uv * scale * aspect;
    st.y += t * 0.25;
    float2 gv = fract(st) - 0.5;
    float2 id = floor(st);

    float n = hash21(id);
    t += n * 6.2831;

    float w = uv.y * 10.0;
    float x = (n - 0.5) * 0.8;
    x += (0.4 - abs(x)) * sin(3.0 * w) * pow(sin(w), 6.0) * 0.45;
    float y = -sin(t + sin(t + sin(t) * 0.5)) * 0.45;
    y -= (gv.x - x) * (gv.x - x);

    float2 dropPos = (gv - float2(x, y)) / aspect;
    float drop = smoothstep(0.055, 0.025, length(dropPos));

    float2 trailPos = (gv - float2(x, t * 0.25)) / aspect;
    trailPos.y = (fract(trailPos.y * 8.0) - 0.5) / 8.0;
    float trail = smoothstep(0.032, 0.01, length(trailPos));
    float fogTrail = smoothstep(-0.05, 0.05, dropPos.y);
    fogTrail *= smoothstep(0.5, y, gv.y);
    trail *= fogTrail;

    return max(drop, trail * 0.65);
}

fragment float4 rainOnGlassFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float tRaw = u.time * max(0.2, u.speed);
    float2 uv = in.uv;
    float t = tRaw * (0.65 + u.mid * 0.4);

    float d1 = dropLayer(uv, t, 5.5);
    float d2 = dropLayer(uv + float2(0.37, 0.19), t * 1.15, 9.0);
    float drops = clamp(d1 + d2 * 0.75, 0.0, 1.0);

    float2 refractOffset = float2(d1 - d2, d1 * 0.5 - d2 * 0.3) * 0.06;
    float2 bgUV = uv + refractOffset;

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);

    float3 bg = mix(kObsidian, mix(kWine, acc1 * 0.5, u.accentMix * 0.6), smoothstep(0.0, 0.9, bgUV.y) * (0.55 + 0.35 * u.bass));
    float bokeh1 = exp(-length(bgUV - float2(0.30 + sin(tRaw * 0.2) * 0.05, 0.68)) * 4.5);
    float bokeh2 = exp(-length(bgUV - float2(0.74 - cos(tRaw * 0.17) * 0.05, 0.38)) * 5.2);
    float eqLight = sampleBand(bands, clamp(bgUV.x, 0.0, 1.0));

    bg += acc1 * bokeh1 * (0.45 + u.bass * 0.55);
    bg += acc2 * bokeh2 * (0.35 + u.mid * 0.55 + eqLight * 0.25);

    float3 spec = mix(acc2, float3(1.0, 0.96, 0.96), 0.75) * drops * (0.42 + 0.65 * u.high + 0.25 * u.beat);
    float3 col = bg + spec;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 7. Blocks (Блоки — Swiss geometric poster snapping on beat)

fragment float4 blocksFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 uv = centeredUV(in.uv, u.resolution);

    float3 paper = float3(0.945, 0.918, 0.859); // #F1EADB
    float3 ink   = float3(0.078, 0.071, 0.067); // #141211
    float3 acc1  = primaryAccent(u.accentMix);
    float3 acc2  = mix(float3(0.949, 0.655, 0.106), kYMGold, u.accentMix);

    float cols = 4.0;
    float2 grid = uv * (cols * 0.5) + float2(cols * 0.5);
    float2 id = floor(grid);
    float2 f = fract(grid) - 0.5;

    float cellSeed = hash21(id + floor(t * 0.65));
    float quarter = floor((cellSeed * 4.0) + floor(t * 0.8) + u.beat * 1.4);
    float angle = quarter * (M_PI_F * 0.5);
    float c = cos(angle);
    float sn = sin(angle);
    float2 rf = float2(f.x * c - f.y * sn, f.x * sn + f.y * c);

    float band = sampleBand(bands, fract(hash21(id)));
    int shape = int(floor(hash21(id + 13.7) * 4.0));
    float mask = 0.0;

    if (shape == 0) {
        // Quarter-circle arc
        float d = length(rf - float2(-0.5, -0.5));
        mask = smoothstep(0.96, 0.93, d);
    } else if (shape == 1) {
        // Diagonal split triangle
        mask = smoothstep(0.01, -0.01, rf.x + rf.y);
    } else if (shape == 2) {
        // Breathing circle
        float rad = 0.28 + 0.16 * (u.bass + band) * 0.6;
        mask = smoothstep(rad + 0.015, rad - 0.015, length(rf));
    } else {
        // Split twin bars
        mask = smoothstep(0.01, -0.01, abs(rf.y) - (0.14 + band * 0.18));
    }

    float palettePick = hash21(id + 3.1 + floor(t * 0.35));
    float3 bgCol = (palettePick > 0.65) ? ink : (palettePick > 0.35 ? kObsidian * 1.8 : paper * 0.12);
    float3 fgCol = (palettePick > 0.68) ? acc1 : (palettePick > 0.38 ? acc2 : paper);

    float3 col = mix(bgCol, fgCol, mask);
    // Subtle hairline grid frame
    float edge = smoothstep(0.49, 0.475, max(abs(f.x), abs(f.y)));
    col = mix(ink, col, edge);
    col += acc1 * u.beat * 0.12 * mask;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 8. Light Show (Световое шоу — concert lasers & haze)

fragment float4 lightShowFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 p = centeredUV(in.uv, u.resolution);

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);
    float3 cyan = mix(float3(0.10, 0.72, 1.0), acc2, 0.35);

    float3 col = float3(0.02, 0.014, 0.018);

    // 7 volumetric beams sweeping from ceiling rigs
    for (int i = 0; i < 7; i++) {
        float fi = float(i);
        float originX = (fi - 3.0) * 0.34;
        float2 origin = float2(originX, 1.15);
        float2 d = p - origin;
        float dist = length(d);
        float a = atan2(d.y, d.x) + M_PI_F * 0.5;

        float band = sampleBand(bands, fi / 6.0);
        float sweep = sin(t * (0.7 + fi * 0.18) + fi * 1.4) * (0.55 + u.mid * 0.45);
        float beamWidth = 0.02 + 0.04 * (u.beat + band * 0.5);
        float core = exp(-abs(a - sweep) / max(0.008, beamWidth * 0.45));
        float haze = exp(-abs(a - sweep) / max(0.02, beamWidth * 3.5)) * 0.25;
        float atten = exp(-dist * 0.85);

        float3 lampCol = (i % 3 == 0) ? acc1 : ((i % 3 == 1) ? acc2 : cyan);
        float energy = 0.18 + u.bass * 0.85 + band * 0.55 + u.beat * 0.45;
        col += lampCol * (core + haze) * atten * energy * 0.52;
    }

    // Center strobe kick star
    float r = length(p);
    float ang = atan2(p.y, p.x);
    float star = pow(max(0.0, cos(ang * 6.0 + t * 1.4)), 12.0) * exp(-r * 3.2) * u.beat;
    col += mix(acc2, float3(1.0), 0.5) * star * 0.85;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 9. Melt (Расплав — liquid domain-warped FBM folds)

fragment float4 meltFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 p = centeredUV(in.uv, u.resolution) * (1.5 + u.bass * 0.35);

    // Double domain warp stirred by mids and pulled by bass
    float2 q = float2(
        fbm(p + float2(t * 0.18, -t * 0.12)),
        fbm(p + float2(5.2, 1.3) + t * 0.15)
    );
    float swirl = 1.6 + u.mid * 1.6 + u.beat * 0.5;
    float2 r = float2(
        fbm(p + swirl * q + float2(1.7, 9.2) + t * 0.12),
        fbm(p + swirl * q + float2(8.3, 2.8) - t * 0.14)
    );
    float f = fbm(p + r * (1.4 + u.bass * 0.6));

    float3 night  = float3(0.071, 0.024, 0.145);
    float3 violet = mix(float3(0.420, 0.169, 0.620), kWine, 0.55);
    float3 hot    = primaryAccent(u.accentMix);
    float3 gold   = mix(float3(1.0, 0.698, 0.243), brightAccent(u.accentMix), 0.45);
    float3 sea    = mix(float3(0.071, 0.827, 0.769), hot, u.accentMix * 0.4);

    float3 col = mix(night, violet, smoothstep(0.0, 0.45, f));
    col = mix(col, hot, smoothstep(0.32, 0.68, f + q.x * 0.25));
    col = mix(col, gold, smoothstep(0.58, 0.92, f * r.y * 1.35 + u.beat * 0.18));
    col += sea * smoothstep(0.65, 1.0, r.x) * (0.18 + u.high * 0.45);

    float eqBoost = sampleBand(bands, fract(f * 2.0));
    col += hot * eqBoost * 0.16;

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 10. Minimal (Минимал — crisp stacked spectrum ridge lines)

fragment float4 minimalFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 uv = in.uv;
    float2 p = centeredUV(uv, u.resolution);

    float3 bg   = kObsidian;
    float3 ink  = float3(0.95, 0.93, 0.92);
    float3 acc  = brightAccent(u.accentMix);

    float3 col = bg;
    const int kLines = 22;

    for (int i = 0; i < kLines; i++) {
        float fi = float(i) / float(kLines - 1);
        float baseY = 0.14 + fi * 0.72;
        float xNorm = clamp(uv.x, 0.0, 1.0);
        float edgeEnv = sin(xNorm * M_PI_F);
        edgeEnv = pow(edgeEnv, 1.6);

        float band = sampleBand(bands, abs(xNorm * 2.0 - 1.0) * 0.85 + fi * 0.15);
        float wave = sin(xNorm * 14.0 - t * 2.2 + fi * 6.0) * 0.012 * (0.5 + u.mid);
        float ridgeY = baseY + (band * (0.095 + 0.05 * u.bass) + wave) * edgeEnv;

        float dist = abs(uv.y - ridgeY);
        float line = smoothstep(0.0055, 0.0012, dist);
        // Occlude lines behind foreground ridges
        if (uv.y < ridgeY) {
            col = mix(col, bg, 0.88);
        }
        float3 lineCol = mix(ink * 0.65, acc, clamp(band * 1.1 + u.beat * 0.3, 0.0, 1.0));
        col = mix(col, lineCol, line);
    }

    // Minimalist orbiting beat dot
    float orbitAng = t * 1.25;
    float2 dotPos = float2(cos(orbitAng), sin(orbitAng)) * 0.68;
    float dotDist = length(p - dotPos);
    col += acc * smoothstep(0.032 + u.beat * 0.018, 0.008, dotDist);

    return float4(finishColor(col, u.intensity), 1.0);
}

// MARK: - 11. Pulse Ring (Импульс — ping-pong waveform ring, starter.wgsl)

fragment float4 pulseRingFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]],
    texture2d<float, access::sample> prevFrame [[texture(0)]]
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = in.uv;
    float2 p = centeredUV(uv, u.resolution);
    float angle = atan2(p.y, p.x);

    float wave = sampleBand(bands, abs(angle) / M_PI_F);
    float r = 0.22 * (1.0 + 0.32 * u.bass) + 0.08 * wave;
    float ring = smoothstep(0.016, 0.0, abs(length(p) - r));
    float halo = exp(-abs(length(p) - r) * 24.0) * 0.45;

    float2 prevUV = (uv - 0.5) * (0.985 - u.beat * 0.008) + 0.5;
    float3 trail = prevFrame.sample(s, prevUV).rgb * 0.94;

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = brightAccent(u.accentMix);
    float3 fresh = mix(acc1, acc2, clamp(wave + u.beat * 0.5, 0.0, 1.0)) * (ring + halo) * (0.5 + 0.8 * u.beat + 0.4 * u.high) * max(0.4, u.intensity);

    float3 col = max(trail, fresh);
    col = min(col, float3(1.35));
    return float4(col, 1.0);
}

// MARK: - 12. Tunnel (Тоннель — infinite curved lamp tunnel)

fragment float4 tunnelFragment(
    VertexOut in [[stage_in]],
    constant VisualUniforms &u [[buffer(0)]],
    constant float *bands [[buffer(1)]]
) {
    float t = u.time * max(0.2, u.speed);
    float2 p = centeredUV(in.uv, u.resolution);

    // Subtle tunnel curve swaying with time
    p += float2(sin(t * 0.55) * 0.14, cos(t * 0.42) * 0.09);

    float r = max(length(p), 0.001);
    float angle = atan2(p.y, p.x);

    float zSpeed = 1.2 + u.bass * 2.4;
    float z = 0.45 / r + t * zSpeed;

    float ringWave = abs(fract(z * 0.55) - 0.5);
    float lampRing = smoothstep(0.08 + u.beat * 0.03, 0.0, ringWave);

    float spokeWave = abs(fract((angle / (2.0 * M_PI_F)) * 8.0) - 0.5);
    float lampSpoke = smoothstep(0.04, 0.0, spokeWave) * smoothstep(0.35, 0.05, ringWave);

    float depthFade = smoothstep(0.04, 0.65, r);
    float band = sampleBand(bands, fract(z * 0.15));

    float3 acc1 = primaryAccent(u.accentMix);
    float3 acc2 = mix(float3(0.353, 0.490, 1.0), brightAccent(u.accentMix), 0.5 + 0.5 * u.accentMix);
    float3 lampColor = mix(acc1, acc2, 0.5 + 0.5 * sin(z * 0.7));

    float3 col = float3(0.015, 0.011, 0.015);
    // Running kick pulse wave down the tunnel
    float kickPulse = exp(-abs(fract(z * 0.18 - t * 0.8) - 0.5) * 14.0) * (0.4 + 0.9 * u.beat);

    col += lampColor * lampRing * (0.65 + band * 0.75 + kickPulse) * depthFade;
    col += mix(lampColor, float3(1.0), 0.35) * lampSpoke * (0.35 + u.high * 0.65) * depthFade;
    col += acc1 * exp(-r * 3.8) * (0.28 + 0.4 * u.beat);

    return float4(finishColor(col, u.intensity), 1.0);
}
