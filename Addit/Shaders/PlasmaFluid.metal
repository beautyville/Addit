#include <metal_stdlib>
#include "GlassRoom.h"

using namespace metal;

// The playing track's orb in an album's tracklist (PlasmaBeatOrb.swift): a
// drop of glassy liquid with plasma swirling inside, simulated as a real fluid
// every frame and struck by the drums — kick-like hits throw it out sideways,
// snare-like hits up and down — and pulled round again by its own surface
// tension, overshooting and wobbling the way a drop does.
//
// Stable fluids (Stam 1999; on the GPU, GPU Gems 1 ch. 38) on an 88² grid that
// spans the orb's canvas: semi-Lagrangian velocity, MacCormack dye (which is
// what keeps the drop's edge and the plasma's folds crisp at this size), mild
// vorticity confinement, and a pressure solve that runs in one dispatch.
//
// The drop is a phase field (dye.b: 1 inside, 0 outside), and what holds it
// together is gravity toward the centre, in proportion to the phase: a heavy
// liquid in a radial field, the way water sits in a bowl. A plain central pull
// would be the gradient of a potential, and in an incompressible fluid the
// pressure solve cancels a gradient completely — nothing would move. Scaled by
// the phase it isn't one wherever the drop isn't round, so a round drop is the
// one shape it leaves alone, and a stretched one falls back, overshoots and
// sloshes like a drop. (Surface tension is the textbook way to hold a drop,
// and was tried first: as an explicit force on an 88-cell grid it's only
// stable under ~0.5 ms steps, a 37th of a frame, and at 60 Hz it shattered.)
//
// Units: the canvas is [-1, 1]² in "domain units" (1 = half the canvas, 24pt),
// y down like the texture rows. Velocity is domain units per second.
//
// Every struct below is mirrored field for field in PlasmaFluidSim.swift.

struct FluidParams {
    float dt;
    float time;
    float h;              // cell size, domain units
    float gravity;        // pull toward the centre per unit of phase, 1/s²
    float damping;        // velocity decay inside the drop, 1/s
    float vorticity;      // confinement strength
    float swirl;          // ambient curl-noise acceleration
    float bodyRadius;     // the drop's radius at rest
    float bodyFeed;       // how fast its core refills, 1/s
    float bodyErode;      // how fast phase far outside its rest size wears away, 1/s
    float tintDecay;      // kick/snare colour fade, 1/s
    float heatDecay;      // flash fade, 1/s
    float airDamping;     // velocity decay outside it, 1/s
    float relaxation;     // SOR over-relaxation in the pressure solve
    uint  splatCount;
    uint  sweeps;         // red-black sweeps of the pressure solve
};

/// One impulse: a gaussian push and/or a gaussian of dye.
struct FluidSplat {
    float4 placeForce;    // xy centre, zw Δv at the centre
    float4 dye;           // r kick tint, g snare tint, b phase, a heat
    float4 radii;         // x push radius, y dye radius (0 = none)
};

struct OrbStyle {
    float time;           // seconds, drifts the room
    float playing;        // 1 playing … 0 paused (greyed)
    float halo;           // 1 dark mode … 0 light mode
    float texel;          // 1 / grid size
    float4 kick;          // rgb: what a kick leaves in the drop, and the room's warm side
    float4 snare;         // rgb: what a snare leaves, and the room's cool side
    float4 body;          // rgb: the drop's own plasma, at rest
};

static inline int2 clampCell(int2 c, int n) {
    return clamp(c, int2(0), int2(n - 1));
}

static inline float2 cellPosition(uint2 gid, float h) {
    return (float2(gid) + 0.5) * h - 1.0;
}

/// The curl of a slowly moving stream function: divergence-free by
/// construction, so it stirs without pumping the drop up or draining it.
static inline float2 swirlField(float2 p, float t) {
    float a = 2.3 * p.x + 1.7 * t, b = 2.9 * p.y - 1.3 * t;
    float c = 4.1 * p.x - 3.7 * p.y + 2.1 * t;
    float dpsiDx = 2.3 * cos(a) * sin(b) + 0.5 * 4.1 * cos(c);
    float dpsiDy = 2.9 * sin(a) * cos(b) - 0.5 * 3.7 * cos(c);
    return float2(dpsiDy, -dpsiDx);
}

// MARK: - Simulation

/// Starting state: still fluid, no pressure, the drop already formed.
kernel void fluidSeed(texture2d<float, access::write> velocity [[texture(0)]],
                      texture2d<float, access::write> pressure [[texture(1)]],
                      texture2d<float, access::write> dye      [[texture(2)]],
                      constant FluidParams& P [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (any(gid >= uint2(velocity.get_width(), velocity.get_height()))) { return; }
    float r = length(cellPosition(gid, P.h));
    float phase = 1.0 - smoothstep(P.bodyRadius - 1.5 * P.h, P.bodyRadius + 1.5 * P.h, r);
    velocity.write(float4(0.0), gid);
    pressure.write(float4(0.0), gid);
    dye.write(float4(0.0, 0.0, phase, 0.0), gid);
}

kernel void fluidCurl(texture2d<float, access::read>  velocity [[texture(0)]],
                      texture2d<float, access::write> curl     [[texture(1)]],
                      constant FluidParams& P [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int n = velocity.get_width();
    if (any(gid >= uint2(n))) { return; }
    int2 c = int2(gid);
    float2 L = velocity.read(uint2(clampCell(c + int2(-1, 0), n))).xy;
    float2 R = velocity.read(uint2(clampCell(c + int2( 1, 0), n))).xy;
    float2 U = velocity.read(uint2(clampCell(c + int2( 0,-1), n))).xy;
    float2 D = velocity.read(uint2(clampCell(c + int2( 0, 1), n))).xy;
    curl.write(float4(((R.y - L.y) - (D.x - U.x)) / (2.0 * P.h)), gid);
}

/// Everything that accelerates the fluid this step: the drop's gravity,
/// vorticity confinement, the ambient stir, and the hits.
kernel void fluidForces(texture2d<float, access::read>  velocity [[texture(0)]],
                        texture2d<float, access::read>  dye      [[texture(1)]],
                        texture2d<float, access::read>  curl     [[texture(2)]],
                        texture2d<float, access::write> out      [[texture(3)]],
                        constant FluidParams& P [[buffer(0)]],
                        constant FluidSplat* splats [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    int n = velocity.get_width();
    if (any(gid >= uint2(n))) { return; }
    int2 c = int2(gid);
    float2 p = cellPosition(gid, P.h);
    float2 v = velocity.read(gid).xy;

    // The drop's gravity (see the top of the file).
    float phase = dye.read(gid).b;
    float2 f = -P.gravity * phase * p;

    // Vorticity confinement, inside the drop only: puts back the eddies the
    // grid smooths away, which are the plasma's swirl.
    float w  = curl.read(gid).x;
    float wl = abs(curl.read(uint2(clampCell(c + int2(-1, 0), n))).x);
    float wr = abs(curl.read(uint2(clampCell(c + int2( 1, 0), n))).x);
    float wu = abs(curl.read(uint2(clampCell(c + int2( 0,-1), n))).x);
    float wd = abs(curl.read(uint2(clampCell(c + int2( 0, 1), n))).x);
    float2 g = float2(wr - wl, wd - wu);
    g /= length(g) + 1e-5;
    f += P.vorticity * phase * w * float2(g.y, -g.x);

    f += P.swirl * swirlField(p, P.time);
    v += P.dt * f;

    for (uint i = 0; i < P.splatCount; i++) {
        float r = splats[i].radii.x;
        if (r <= 0.0) { continue; }
        float2 q = p - splats[i].placeForce.xy;
        v += splats[i].placeForce.zw * exp(-dot(q, q) / (r * r));
    }

    // Thick air, thin liquid: the air round the drop soaks up its sloshing,
    // so it settles in a few swings, while the swirl inside it lives on.
    v *= exp(-mix(P.airDamping, P.damping, phase) * P.dt);
    // A sponge round the edge, so nothing ever reaches a wall: a fluid that
    // bounced off the canvas would show its square.
    float edge = max(abs(p.x), abs(p.y));
    v *= 1.0 - smoothstep(0.80, 0.97, edge);
    out.write(float4(v, 0.0, 0.0), gid);
}

static inline float divergenceAt(texture2d<float, access::read> v, int x, int y, int n, float h) {
    float2 C = v.read(uint2(x, y)).xy;
    // Walls reflect: a neighbour past the edge mirrors this cell.
    float L = x > 0     ? v.read(uint2(x - 1, y)).x : -C.x;
    float R = x < n - 1 ? v.read(uint2(x + 1, y)).x : -C.x;
    float U = y > 0     ? v.read(uint2(x, y - 1)).y : -C.y;
    float D = y < n - 1 ? v.read(uint2(x, y + 1)).y : -C.y;
    return (R - L + D - U) / (2.0 * h);
}

/// The whole projection in one dispatch: divergence, a red-black SOR solve of
/// the pressure Poisson equation, and the gradient subtracted — with the
/// pressure held in threadgroup memory throughout (88² floats is 31 KB of the
/// 32 the GPU gives a threadgroup). One threadgroup on one core: as separate
/// dispatches, 28 Jacobi sweeps cost ~28 dispatches' overhead, which at this
/// size was most of the frame; SOR also converges in a fraction of the sweeps.
///
/// Each thread keeps the right-hand side of its own cells (at most
/// `kSolveCellsPerThread` of each colour) in registers. Warm-started from the
/// last step's pressure, which is written back for the next one.
constant int kSolveCellsPerThread = 8;

kernel void fluidSolve(texture2d<float, access::read>  velocity  [[texture(0)]],
                       texture2d<float, access::read>  previous  [[texture(1)]],
                       texture2d<float, access::write> pressure  [[texture(2)]],
                       texture2d<float, access::write> projected [[texture(3)]],
                       constant FluidParams& P [[buffer(0)]],
                       threadgroup float* p [[threadgroup(0)]],
                       uint tid [[thread_index_in_threadgroup]],
                       uint threads [[threads_per_threadgroup]]) {
    const int n = velocity.get_width();
    const int cells = n * n;
    const int perColour = cells / 2;
    const int perRow = n / 2;
    const int t0 = int(tid), stride = int(threads);

    for (int i = t0; i < cells; i += stride) {
        p[i] = previous.read(uint2(i % n, i / n)).x * 0.95;
    }

    float rhs[2][kSolveCellsPerThread];
    for (int colour = 0; colour < 2; colour++) {
        for (int j = 0; j < kSolveCellsPerThread; j++) {
            int k = t0 + j * stride;
            rhs[colour][j] = 0.0;
            if (k < perColour) {
                int y = k / perRow;
                int x = 2 * (k % perRow) + ((y + colour) & 1);
                rhs[colour][j] = -P.h * P.h * divergenceAt(velocity, x, y, n, P.h);
            }
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    for (uint sweep = 0; sweep < P.sweeps; sweep++) {
        for (int colour = 0; colour < 2; colour++) {
            for (int j = 0; j < kSolveCellsPerThread; j++) {
                int k = t0 + j * stride;
                if (k >= perColour) { break; }
                int y = k / perRow;
                int x = 2 * (k % perRow) + ((y + colour) & 1);
                int i = y * n + x;
                float pc = p[i];
                // Neumann edges: a neighbour past the edge reads as this cell.
                float L = x > 0     ? p[i - 1] : pc;
                float R = x < n - 1 ? p[i + 1] : pc;
                float U = y > 0     ? p[i - n] : pc;
                float D = y < n - 1 ? p[i + n] : pc;
                p[i] = pc + P.relaxation * ((L + R + U + D + rhs[colour][j]) * 0.25 - pc);
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }

    for (int i = t0; i < cells; i += stride) {
        int x = i % n, y = i / n;
        float pc = p[i];
        float L = x > 0     ? p[i - 1] : pc;
        float R = x < n - 1 ? p[i + 1] : pc;
        float U = y > 0     ? p[i - n] : pc;
        float D = y < n - 1 ? p[i + n] : pc;
        pressure.write(float4(pc), uint2(x, y));
        float2 v = velocity.read(uint2(x, y)).xy - float2(R - L, D - U) / (2.0 * P.h);
        projected.write(float4(v, 0.0, 0.0), uint2(x, y));
    }
}

kernel void fluidAdvectVelocity(texture2d<float, access::sample> velocity [[texture(0)]],
                                texture2d<float, access::write>  out      [[texture(1)]],
                                constant FluidParams& P [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    if (any(gid >= uint2(velocity.get_width()))) { return; }
    float2 p = cellPosition(gid, P.h);
    float2 from = p - P.dt * velocity.read(gid).xy;
    out.write(float4(velocity.sample(s, (from + 1.0) * 0.5).xy, 0.0, 0.0), gid);
}

/// MacCormack, first half: the plain semi-Lagrangian step.
kernel void fluidAdvectDye(texture2d<float, access::sample> dye      [[texture(0)]],
                           texture2d<float, access::read>   velocity [[texture(1)]],
                           texture2d<float, access::write>  out      [[texture(2)]],
                           constant FluidParams& P [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    if (any(gid >= uint2(velocity.get_width()))) { return; }
    float2 p = cellPosition(gid, P.h);
    float2 from = p - P.dt * velocity.read(gid).xy;
    out.write(dye.sample(s, (from + 1.0) * 0.5, level(0.0)), gid);
}

/// MacCormack, second half: carry the result back, take half the round trip's
/// error off it, and clamp to what the first step interpolated between so the
/// correction can't ring. Then the dye's sources and sinks: the drop's core
/// refilling and anything flung far past its rest size wearing away (together
/// they hold its volume, so it rests at `bodyRadius` however it's been
/// thrown), colours and flashes fading, this step's hits, the sponge.
kernel void fluidCorrectDye(texture2d<float, access::sample> dye      [[texture(0)]],
                            texture2d<float, access::sample> ahead    [[texture(1)]],
                            texture2d<float, access::read>   velocity [[texture(2)]],
                            texture2d<float, access::write>  out      [[texture(3)]],
                            constant FluidParams& P [[buffer(0)]],
                            constant FluidSplat* splats [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    int n = velocity.get_width();
    if (any(gid >= uint2(n))) { return; }
    float2 p = cellPosition(gid, P.h);
    float2 v = velocity.read(gid).xy;

    float4 forward = ahead.read(gid);
    float4 back = ahead.sample(s, (p + P.dt * v + 1.0) * 0.5, level(0.0));
    float4 phi = forward + 0.5 * (dye.read(gid) - back);

    float2 src = ((p - P.dt * v) + 1.0) * 0.5 * float(n) - 0.5;
    int2 i0 = int2(floor(src));
    float4 lo = float4(1e9), hi = float4(-1e9);
    for (int j = 0; j < 2; j++) {
        for (int i = 0; i < 2; i++) {
            float4 t = dye.read(uint2(clampCell(i0 + int2(i, j), n)));
            lo = min(lo, t);
            hi = max(hi, t);
        }
    }
    phi = clamp(phi, lo, hi);

    float r = length(p);
    float core = 1.0 - smoothstep(P.bodyRadius * 0.45, P.bodyRadius * 0.75, r);
    phi.b += P.dt * P.bodyFeed * max(core - phi.b, 0.0);
    phi.b *= exp(-P.dt * P.bodyErode * smoothstep(P.bodyRadius * 1.1, P.bodyRadius * 1.7, r));
    phi.rg *= exp(-P.dt * P.tintDecay);
    phi.a *= exp(-P.dt * P.heatDecay);

    for (uint i = 0; i < P.splatCount; i++) {
        float rd = splats[i].radii.y;
        if (rd <= 0.0) { continue; }
        float2 q = p - splats[i].placeForce.xy;
        phi += splats[i].dye * exp(-dot(q, q) / (rd * rd));
    }

    float edge = max(abs(p.x), abs(p.y));
    phi *= 1.0 - smoothstep(0.78, 0.96, edge);
    // Colour and heat only live inside the drop.
    phi.rga = min(phi.rga, float3(phi.b * 1.5));
    out.write(clamp(phi, 0.0, 2.0), gid);
}

// MARK: - Drawing

struct OrbVertexOut {
    float4 position [[position]];
    float2 uv;
};

/// One triangle that covers the canvas.
vertex OrbVertexOut plasmaOrbVertex(uint vid [[vertex_id]]) {
    float2 corner = float2((vid << 1) & 2, vid & 2);
    OrbVertexOut out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(corner.x, 1.0 - corner.y);
    return out;
}

/// The room the drop reflects: the toolbar orb's (PlasmaOrb.metal) — a sweep
/// between two colours cut into softbox strips, a coloured source on either
/// side and a white key — so the two read as one family, lit in the orb's own
/// colours: the album's, or the toolbar orb's magenta and cyan (with which
/// this is the toolbar orb's room, to a few hundredths). It drifts round
/// slowly, so the reflections move a little while the music plays.
static float3 plasmaRoom(float3 d, float drift, float3 kick, float3 snare, float3 body) {
    d = normalize(d);
    d.xz = spin2(d.xz, drift);
    float k = 0.55 * d.x + 0.42 * d.y + 0.30 * d.z;
    float sweep = 0.5 + 0.5 * sin(6.28318 * 1.15 * k);
    float3 hue = mix(snare * 1.04, kick, sweep);
    hue = mix(hue, body * 1.38, 0.28 * (0.5 + 0.5 * sin(2.30 * (d.y * 1.5 - d.z * 0.8) + 1.7)));
    float3 col = hue * softbox(d, 1.15, 0.015) * 2.05;
    col += kick * 1.55 * pow(saturate(dot(d, normalize(float3(-0.55, 0.62, 0.55)))), 4.0);
    col += snare * 1.35 * pow(saturate(dot(d, normalize(float3( 0.70, -0.28, 0.66)))), 3.6);
    col += float3(9.00) * pow(saturate(dot(d, normalize(float3(-0.35, 0.88, 0.32)))), 140.0);
    return col;
}

/// How steep the drop's dome is: its height is a blurred copy of the phase,
/// scaled by this, so a round drop domes like a bead and a stretched one like
/// a ridge.
constant float kDome = 0.42;

static inline float blurredPhase(texture2d<float> dye, sampler s, float2 uv) {
    return dye.sample(s, uv, level(2.0)).b;
}

/// The drop drawn as glass with plasma inside, lit like the other ornaments:
/// mirror first, the plasma showing through where the surface faces you —
/// shifted by the surface's slope, so the swirl inside bends at the edge as if
/// seen through a lens — each hit's colour in it, and a flash on top. Dark
/// mode adds a halo from a blurred mip of the colour and heat.
fragment half4 plasmaOrbFragment(OrbVertexOut in [[stage_in]],
                                 texture2d<float> dye [[texture(0)]],
                                 constant OrbStyle& S [[buffer(0)]]) {
    constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float phase = dye.sample(s, uv, level(0.0)).b;
    float aa = max(fwidth(phase), 1e-4);
    float cover = smoothstep(0.5 - aa, 0.5 + aa, phase);

    float3 kickGlow = S.kick.rgb, snareGlow = S.snare.rgb, bodyGlow = S.body.rgb;
    float3 halo = float3(0.0);
    if (S.halo > 0.0) {
        float4 g = dye.sample(s, uv, level(2.6));
        halo = (g.r * kickGlow + g.g * snareGlow + g.a * float3(1.0, 0.85, 1.0) * 0.8 + g.b * bodyGlow * 0.10)
             * 0.55 * S.halo * mix(0.3, 1.0, S.playing);
    }
    float haloAlpha = saturate(dot(halo, float3(0.3333))) * 0.6;
    if (cover <= 0.0) {
        return half4(half3(halo), half(haloAlpha));
    }

    float t = S.texel * 1.5;
    float2 grad = float2(blurredPhase(dye, s, uv + float2(t, 0)) - blurredPhase(dye, s, uv - float2(t, 0)),
                         blurredPhase(dye, s, uv + float2(0, t)) - blurredPhase(dye, s, uv - float2(0, t))) / (2.0 * t);
    // World is y-up; the texture is y-down.
    float3 n = normalize(float3(-grad.x * kDome, grad.y * kDome, 1.0));
    float3 view = float3(0.0, 0.0, 1.0);
    float facing = saturate(n.z);
    float fresnel = mix(0.22, 1.0, pow(1.0 - facing, 2.6));

    float drift = S.time * 0.15;
    float3 mirror = reflect(-view, n);
    float3 room = plasmaRoom(mirror, drift, kickGlow, snareGlow, bodyGlow);

    // What's inside, seen through the surface: sampled where the slope bends
    // the line of sight.
    float4 inside = dye.sample(s, uv + float2(n.x, -n.y) * 0.035, level(0.0));
    float heat = inside.a;
    // A core that glows brighter toward the middle of the drop's mass.
    float core = smoothstep(0.35, 0.95, dye.sample(s, uv, level(3.0)).b);
    float3 plasma = bodyGlow * (0.45 + 0.9 * core) + inside.r * kickGlow * 1.5 + inside.g * snareGlow * 1.5;
    plasma *= 0.65 + 1.5 * heat;
    plasma += float3(1.0, 0.9, 1.05) * heat * heat * 0.9;
    float3 through = plasmaRoom(refract(-view, n, 1.0 / 1.45), drift, kickGlow, snareGlow, bodyGlow) * 0.22;

    float3 col = mix(plasma + through, room, fresnel);
    col *= iridescence(facing, 0.20);
    col += float3(1.70, 1.70, 1.62) * pow(saturate(dot(mirror, normalize(float3(-0.35, 0.88, 0.32)))), 90.0);
    col += kickGlow * pow(saturate(dot(mirror, normalize(float3(-0.62, 0.30, 0.72)))), 14.0) * 0.5;
    col = glassTonemap(col, 1.40, 1.50);

    // Paused: the same glass, greyed, the way the meter's pixels went grey.
    float grey = dot(col, float3(0.299, 0.587, 0.114));
    col = mix(float3(grey) * 0.9, col, S.playing);

    float3 rgb = col * cover + halo * (1.0 - cover);
    float alpha = cover + haloAlpha * (1.0 - cover);
    return half4(half3(rgb), half(alpha));
}
