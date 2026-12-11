#include <metal_stdlib>
using namespace metal;

// The playing-track globe (`GlobeBeatOrb`, `Globe.swift`): a wire globe —
// its outline, and five meridians and five parallels across its near face —
// in one flat grey, its lines carried by the ripples on the GPU
// (`globeCarry`); and inside it, a small core of plasma in the album's
// colours, glowing past its edge in dark mode. The wire is in front of the
// core.

struct GlobeUniforms {
    float2 center;
    float halfWidth;
    float coreRadius;
    float4 ink;
    float4 kick;
    float4 snare;
    float4 body;
    float time;
    float heat;
    float play;
    float halo;
};

struct GlobeVertexOut {
    float4 position [[position]];
};

/// Mirrors `GlobeLines`: ten lines of 32 chords, then the outline's 112.
constant int kGlobeLines = 11;
constant int kGlobeSegments = 32;
constant int kGlobeOutlineSegments = 112;

/// One ripple: where it started (xyz) and its height now (w), in radii, and
/// how far it's run (front.x), radians. Mirrors `GlobeWave`.
struct GlobeWave {
    float4 source;
    float4 front;
};

/// Mirrors `GlobeCarry`: the view's right and up in the globe's frame, its
/// radius in pixels, and the ripples' shape.
struct GlobeCarry {
    float4 right;
    float4 up;
    float radius;
    float wavenumber;
    float width;
    float lift;
    int waveCount;
    int padding0;
    int padding1;
    int padding2;
};

/// Threads a line; mirrors `GlobeRenderer.threads`.
constant uint kGlobeThreads = 128;

/// Carries every line's points with the ripples, as water carries what floats
/// on it — round in little loops, up off the surface and along it — then
/// projects them onto the screen; one threadgroup a line, which also finds
/// that line's box for the drawing to skip it by.
kernel void globeCarry(constant GlobeCarry &C [[buffer(0)]],
                       constant GlobeWave *waves [[buffer(1)]],
                       constant float4 *base [[buffer(2)]],
                       device float2 *points [[buffer(3)]],
                       device float4 *bounds [[buffer(4)]],
                       uint line [[threadgroup_position_in_grid]],
                       uint t [[thread_position_in_threadgroup]]) {
    threadgroup float2 lows[kGlobeThreads];
    threadgroup float2 highs[kGlobeThreads];
    int first = line < 10 ? int(line) * (kGlobeSegments + 1) : 10 * (kGlobeSegments + 1);
    int count = (line < 10 ? kGlobeSegments : kGlobeOutlineSegments) + 1;
    float2 low = float2(1e9);
    float2 high = float2(-1e9);
    if (int(t) < count) {
        float3 p = base[first + int(t)].xyz;
        float3 moved = p;
        float reach = 3.0 * C.width;
        for (int i = 0; i < C.waveCount; i++) {
            float3 s = waves[i].source.xyz;
            float c = clamp(dot(p, s), -1.0, 1.0);
            float theta = acos(c);
            float d = theta - waves[i].front.x;
            if (abs(d) > reach) { continue; }
            float a = waves[i].source.w * exp(-(d * d) / (C.width * C.width));
            float phase = C.wavenumber * d;
            moved += p * (a * sin(phase) * C.lift);
            float sn = sin(theta);
            if (sn > 1e-3) {
                // Along the surface, away from where it started — faded in
                // near that point, where "away" turns every way at once.
                moved += (p * c - s) / sn * (a * cos(phase) * min(1.0, theta / 0.3));
            }
        }
        float2 q = float2(dot(C.right.xyz, moved), dot(C.up.xyz, moved)) * C.radius;
        points[first + int(t)] = q;
        low = q;
        high = q;
    }
    lows[t] = low;
    highs[t] = high;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = kGlobeThreads / 2; stride > 0; stride >>= 1) {
        if (t < stride) {
            lows[t] = min(lows[t], lows[t + stride]);
            highs[t] = max(highs[t], highs[t + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (t == 0) { bounds[line] = float4(lows[0], highs[0]); }
}

/// One triangle that covers the canvas.
vertex GlobeVertexOut globeVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    GlobeVertexOut out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

/// The core's plasma at the point `n` of its surface, 0…1: three bands of
/// sines, each bent by another, drifting at their own speeds.
static float globePlasma(float3 n, float t) {
    float3 p = n * 2.6;
    float a = sin(p.x * 1.7 + t * 1.1 + sin(p.y * 2.3 - t * 0.7));
    float b = sin(p.y * 1.9 - t * 0.9 + sin(p.z * 2.1 + t * 1.3));
    float c = sin((p.x - p.z) * 1.3 + t * 1.6 + sin(p.x * 2.9 + t * 0.5));
    return 0.5 + (a + b + c) / 6.0;
}

/// Display values past 1 brought under it, keeping their hue.
static float3 globeTonemap(float3 c) {
    return 1.0 - exp(-c * 1.25);
}

fragment half4 globeFragment(GlobeVertexOut in [[stage_in]],
                             constant GlobeUniforms &U [[buffer(0)]],
                             constant float2 *points [[buffer(1)]],
                             constant float4 *bounds [[buffer(2)]]) {
    float2 q = float2(in.position.x - U.center.x, U.center.y - in.position.y);

    // The wire: the nearest chord of any line near enough to matter.
    float reach = U.halfWidth + 1.0;
    float best = 1e9;
    for (int line = 0; line < kGlobeLines; line++) {
        float4 box = bounds[line];
        float2 outside = max(max(box.xy - q, q - box.zw), 0.0);
        if (dot(outside, outside) > reach * reach) { continue; }
        int first = line < 10 ? line * (kGlobeSegments + 1) : 10 * (kGlobeSegments + 1);
        int chords = line < 10 ? kGlobeSegments : kGlobeOutlineSegments;
        float2 previous = points[first];
        for (int i = 1; i <= chords; i++) {
            float2 point = points[first + i];
            float2 along = point - previous;
            float h = saturate(dot(q - previous, along) / max(dot(along, along), 1e-6));
            best = min(best, length(q - previous - along * h));
            previous = point;
        }
    }
    // A box filter a pixel wide across the wire.
    float wire = U.ink.a * saturate(U.halfWidth + 0.5 - best);

    // The core: a ball of plasma, deeper toward its edge, a hot spot in its
    // middle, flaring with the hits; grey once paused.
    float2 o = q / U.coreRadius;
    float r2 = dot(o, o);
    float r = sqrt(r2);
    float3 core = float3(0.0);
    float coreAlpha = 0.0;
    if (r < 1.0 + 1.5 / U.coreRadius) {
        float z = sqrt(max(1.0 - r2, 0.0));
        float v = globePlasma(float3(o, z), U.time);
        float3 col = mix(U.kick.rgb, U.snare.rgb, smoothstep(0.3, 0.7, v));
        col = mix(U.body.rgb, col, 0.4 + 0.6 * z);
        col *= 0.85 + 0.6 * U.heat + 0.3 * (1.0 - z) * (1.0 - z);
        col += float3(1.0, 0.96, 1.0) * pow(z, 6.0) * (0.3 + 0.5 * U.heat);
        float grey = dot(col, float3(0.299, 0.587, 0.114));
        col = mix(float3(grey) * 0.8, col, U.play);
        core = globeTonemap(col);
        coreAlpha = saturate((1.0 - r) * U.coreRadius + 0.5);
    }
    // Its glow past its edge, in dark mode: its kick colour, fading across
    // the globe, brighter for a moment after a hit.
    float glowAlpha = 0.0;
    float3 glow = float3(0.0);
    if (U.halo > 0.0) {
        float g = exp(-max(r - 1.0, 0.0) * 1.4) * (0.3 + 0.4 * min(U.heat, 1.0));
        glowAlpha = saturate(g * mix(0.45, 1.0, U.play));
        float3 tint = mix(float3(dot(U.kick.rgb, float3(0.299, 0.587, 0.114))) * 0.8, U.kick.rgb, U.play);
        glow = globeTonemap(tint * 1.2);
    }

    // Glow, then the core over it, then the wire over both; premultiplied.
    float3 rgb = glow * glowAlpha;
    float alpha = glowAlpha;
    rgb = core * coreAlpha + rgb * (1.0 - coreAlpha);
    alpha = coreAlpha + alpha * (1.0 - coreAlpha);
    rgb = U.ink.rgb * wire + rgb * (1.0 - wire);
    alpha = wire + alpha * (1.0 - wire);
    return half4(half3(rgb), half(alpha));
}
