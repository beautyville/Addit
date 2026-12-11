#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
#include "GlassRoom.h"
#include "GlassLogoData.h"

using namespace metal;

// The library selector's three marks, as solids: Google Drive's and OneDrive's
// logos, and the phone's own (local storage) slab.
//
// The two brand marks are the companies' own logos, made solid — the same
// solids hollowpoint.tv/addit turns in its Fig. 4 (built 2026-11-10, ported
// 2026-11-11). Square on, each is the logo exactly: the outline is the file's
// (`GlassLogoData.h`, baked from the logo files by tools/glasslogo/bake.py),
// the paint is the file's own gradients, and the camera sees every depth at
// its own outline. Turned, they're coloured, half-clear plastic: the far side
// shows through the near, the walls and rims glow from inside, and the lights
// of a room fixed to the camera slide over them. Drive is one slab with the
// gap through it; OneDrive is the file's three shapes as three slabs, the
// dark lobe at the back, each covering the one behind as the file paints it.
//
// These are deliberately *not* lit by `GlassRoom.h` or its tone map, the way
// the eyeball isn't: a tone map moves every colour, and these have to be the
// file's colours square on. The local slab, which is no one's logo, is still
// the tinted glass the three marks used to be (2026-11-11: the brand marks'
// earlier glass — a rounded triangle ring, a four-lobed cloud — was the
// app's approximation of the logos, and was replaced at the user's ask).
//
// One entry point for all three, branching on `shape`, uniform across a draw.

constant int kDrive = 0;    // Google Drive
constant int kCloud = 1;    // OneDrive
constant int kSlab  = 2;    // Local: internal drive

// MARK: - The brand marks' solids

/// The camera's distance from a brand mark, in the mark's widths — the site's.
/// Far enough that a turned mark hardly foreshortens; near enough to see it
/// has depth.
constant float kLogoD = 4.5;

/// The signed distance stored on `g` at `p` (widths), read bilinearly. Each
/// grid has a margin round its logo, so beyond it the outline is further than
/// both the grid's edge and the edge's own distance: a safe lower bound.
static float logoGridAt(constant short *f, LogoGrid g, float2 p) {
    float2 u = (p - g.origin) / g.cell;
    float2 last = float2(g.nx - 1, g.ny - 1);
    float2 c = clamp(u, 0.0, last);
    float2 i0 = min(floor(c), last - 1.0);
    float2 t = c - i0;
    int k = int(i0.y) * g.nx + int(i0.x);
    float v = mix(mix(float(f[k]), float(f[k + 1]), t.x),
                  mix(float(f[k + g.nx]), float(f[k + g.nx + 1]), t.x), t.y) * kLogoQuant;
    float out = length(u - c) * g.cell;
    return out > 0.0 ? sqrt(out * out + v * v) : v;
}

/// iq's triangle, any three corners: negative inside.
static float sdTriangle3(float2 p, float2 p0, float2 p1, float2 p2) {
    float2 e0 = p1 - p0, e1 = p2 - p1, e2 = p0 - p2;
    float2 v0 = p - p0, v1 = p - p1, v2 = p - p2;
    float2 q0 = v0 - e0 * saturate(dot(v0, e0) / dot(e0, e0));
    float2 q1 = v1 - e1 * saturate(dot(v1, e1) / dot(e1, e1));
    float2 q2 = v2 - e2 * saturate(dot(v2, e2) / dot(e2, e2));
    float s = sign(e0.x * e2.y - e0.y * e2.x);
    float2 d = min(min(float2(dot(q0, q0), s * (v0.x * e0.y - v0.y * e0.x)),
                       float2(dot(q1, q1), s * (v1.x * e1.y - v1.y * e1.x))),
                       float2(dot(q2, q2), s * (v2.x * e2.y - v2.y * e2.x)));
    return -sqrt(d.x) * sign(d.y);
}

/// The distance to a brand mark's outline at `p` (widths, negative inside):
/// Drive's outline less its gap, or one of OneDrive's three shapes.
static float logoOutline(float2 p, int shape, int part) {
    if (shape == kDrive) {
        float gap = sdTriangle3(p, kLogoDriveGap0, kLogoDriveGap1, kLogoDriveGap2);
        return max(logoGridAt(kLogoDriveField, kLogoDriveGrid, p), -gap);
    }
    if (part == 0) { return logoGridAt(kLogoCloudField0, kLogoCloudGrid, p); }
    if (part == 1) { return logoGridAt(kLogoCloudField1, kLogoCloudGrid, p); }
    return logoGridAt(kLogoCloudField2, kLogoCloudGrid, p);
}

/// A slab of the outline `d2`, `halfDepth` either side of its middle, its rims
/// rounded by `r` without moving the outline: the side wall stands on the
/// outline, and the quarter-round runs from the top of the wall to the face,
/// `r` in. Where the shape is thinner than 2r it's simply thinner there, as
/// the site's mesh is.
static float logoSlab(float d2, float z, float halfDepth, float r) {
    float2 w = float2(d2 + r, abs(z) - (halfDepth - r));
    return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - r;
}

/// The camera's world → the mark's own space (unturned, and undrawn: see the
/// last line). The mark is turned about its middle.
static float3 brandSpace(float3 p, float yaw, float pitch, float twist) {
    p.yz = spin2(p.yz, pitch);
    // twist folded into the yaw by height, as the glass marks did: the slab
    // wrings rather than bends (×2, since these are a width tall, not ±0.95)
    p.xz = spin2(p.xz, yaw + twist * 1.9 * p.y);
    // Each depth drawn in at the camera's distance from it, the site's trick:
    // square on, a perspective camera then sees every depth exactly at its own
    // outline, so the far side lies under the near side and the OneDrive
    // shapes line up as the file has them. (The model is a hair narrower
    // toward the camera than away; turned, nobody could tell.)
    p.xy *= kLogoD / (kLogoD - p.z);
    return p;
}

/// One part of a mark, in its own space: Drive's slab, or a OneDrive shape at
/// its depth.
static float brandPart(float3 q, int shape, int part) {
    if (shape == kDrive) {
        return logoSlab(logoOutline(q.xy, kDrive, 0), q.z, kLogoDriveHalfDepth, kLogoDriveRadius);
    }
    return logoSlab(logoOutline(q.xy, kCloud, part), q.z - float(part - 1) * kLogoCloudStep,
                    kLogoCloudHalfDepth, kLogoCloudRadius);
}

/// How far a step may go for a distance read in the mark's space: the drawing-
/// in stretches it a few percent, the twist rather more.
static float brandStepScale(float twist) {
    return 0.9 / (1.0 + abs(twist) * 0.9);
}

static float brandPartWorld(float3 p, float yaw, float pitch, float twist, int shape, int part) {
    return brandPart(brandSpace(p, yaw, pitch, twist), shape, part) * brandStepScale(twist);
}

/// The whole mark: the nearest part, and which.
static float brandMap(float3 p, float yaw, float pitch, float twist, int shape, thread int &part) {
    float3 q = brandSpace(p, yaw, pitch, twist);
    float s = brandStepScale(twist);
    if (shape == kDrive) { part = 0; return brandPart(q, kDrive, 0) * s; }
    float d = 1e9;
    for (int i = 0; i < 3; i++) {
        float di = brandPart(q, kCloud, i);
        if (di < d) { d = di; part = i; }
    }
    return d * s;
}

static float3 brandNormal(float3 p, float yaw, float pitch, float twist, int shape, int part) {
    // Taps about half a grid cell apart, so a normal on a wall or a rim reads
    // across the cells' seams rather than inside one.
    const float2 e = float2(1.0, -1.0) * 0.003;
    return normalize(
        e.xyy * brandPartWorld(p + e.xyy, yaw, pitch, twist, shape, part) +
        e.yyx * brandPartWorld(p + e.yyx, yaw, pitch, twist, shape, part) +
        e.yxy * brandPartWorld(p + e.yxy, yaw, pitch, twist, shape, part) +
        e.xxx * brandPartWorld(p + e.xxx, yaw, pitch, twist, shape, part));
}

/// The file's colour at a point of the mark's space.
static float3 brandPaint(float2 q, int shape, int part) {
    if (shape == kDrive) {
        return logoDrivePaint(kLogoDriveFile + float2(q.x, -q.y) * kLogoDriveWidth);
    }
    return logoCloudPaint(kLogoCloudFile + float2(q.x, -q.y) * kLogoCloudWidth, part);
}

// MARK: - The brand marks' plastic

/// How much of the near side covers, square on — the rest is the far side
/// showing through.
constant float kPlasticCover = 0.6;
/// The far side's light, seen through.
constant float kPlasticFar = 0.62;
constant float kPlasticF0 = 0.04;

/// A soft-edged box light in direction `dir`, as reflected along `R`.
static float plasticBox(float3 R, float3 dir, float2 halfSize, float soft) {
    float d = dot(R, dir);
    if (d <= 0.0) { return 0.0; }
    float3 right = normalize(cross(float3(0.0, 1.0, 0.0), dir));
    float3 up = cross(dir, right);
    float2 q = abs(float2(dot(R, right), dot(R, up)) / d);
    float2 e = 1.0 - smoothstep(halfSize - soft, halfSize + soft, q);
    return e.x * e.y;
}

/// The room's lights, fixed to the camera: a soft box high on the left, a
/// strip down each side behind, a window right, the ceiling. Nothing behind
/// the camera, so a face square on to it reflects nothing — which is what
/// lets a mark at rest be the file's colours and nothing else.
static float3 plasticRoom(float3 R) {
    float l = 6.0 * plasticBox(R, normalize(float3(-0.55, 0.62, 0.56)), float2(0.55, 0.36), 0.20)  // key, high left
            + 5.0 * plasticBox(R, normalize(float3( 0.97, 0.10, -0.22)), float2(0.07, 1.30), 0.05) // strip, right
            + 3.0 * plasticBox(R, normalize(float3(-0.94, 0.05, -0.34)), float2(0.05, 1.10), 0.04) // strip, left
            + 2.5 * plasticBox(R, normalize(float3( 0.75, 0.30, 0.60)), float2(0.50, 0.45), 0.25)  // window, right
            + 1.2 * plasticBox(R, normalize(float3(-0.80, 0.10, 0.55)), float2(0.35, 0.50), 0.25)  // fill, left
            + 1.2 * smoothstep(0.12, 0.95, R.y);                                                    // ceiling
    return float3(l);
}

/// One ray at a brand mark: premultiplied colour, alpha the ray's cover.
///
/// `uv` is the canvas's ±1 (the short side), `fill` the share of the canvas
/// width the mark's width takes, `pixel` one pixel in uv. `flat` returns the
/// file's colour and nothing else (the head-on check, tools/glasslogo).
static half4 renderBrandMark(float2 uv, float yaw, float pitch, float twist,
                             int shape, float fill, float pixel, bool flat) {
    float span = 0.5 / fill;            // the canvas's half-width, in mark widths
    float3 ro = float3(0.0, 0.0, kLogoD);
    float3 rd = normalize(float3(uv * span / kLogoD, -1.0));

    // In to the near side. The marks fit well inside a unit of the middle.
    float t = kLogoD - 1.0;
    float closest = 1e9;
    int part = 0;
    bool hit = false;
    for (int i = 0; i < 96; i++) {
        float d = brandMap(ro + rd * t, yaw, pitch, twist, shape, part);
        closest = min(closest, d);
        if (d < 2e-5) { hit = true; break; }
        t += d;
        if (t > kLogoD + 1.0) { break; }
    }
    // A ray that only grazed the mark gets a sliver of cover — half a pixel of
    // soft edge, so the outline sits within a quarter-pixel of the file's.
    float edge = 0.5 * pixel * span;
    float alpha = hit ? 1.0 : 1.0 - smoothstep(0.0, edge, closest);
    if (alpha <= 0.002) { return half4(0.0h); }

    float3 pn = ro + rd * t;
    float3 qn = brandSpace(pn, yaw, pitch, twist);
    float3 c = brandPaint(qn.xy, shape, part);
    if (flat) { return half4(half3(c) * half(alpha), half(alpha)); }

    // Through the body to the far side: the inside of its back (or, turned,
    // of a wall), which is what shows through.
    float tf = t + 4e-4;
    for (int i = 0; i < 48; i++) {
        float d = -brandPartWorld(ro + rd * tf, yaw, pitch, twist, shape, part);
        if (d < 2e-5) { break; }
        tf += max(d, 1e-4);
    }
    float3 pf = ro + rd * tf;
    float3 cf = brandPaint(brandSpace(pf, yaw, pitch, twist).xy, shape, part);
    float3 V = -rd;

    // The far side: square on, its colour at kPlasticFar; on the slant (the
    // walls and rims seen from inside) lit up the way an acrylic edge is by
    // the light it carries; past the critical angle a mirror from inside, the
    // room caught in it, tinted by the body.
    float3 Nf = -brandNormal(pf, yaw, pitch, twist, shape, part);
    float ndvf = saturate(dot(Nf, V));
    float3 far = cf * kPlasticFar * mix(1.45, 1.0, ndvf);
    float tir = smoothstep(0.8, 0.6, ndvf);
    far += (cf * 0.8 + 0.2) * plasticRoom(reflect(-V, Nf)) * tir * 0.22;
    far = min(far, float3(1.0));

    // The near side over it, covering more as it slants. `kf` makes the two
    // add up to the file's colour square on.
    float3 N = brandNormal(pn, yaw, pitch, twist, shape, part);
    float ndv = saturate(dot(N, V));
    float a = mix(kPlasticCover, 1.0, pow(1.0 - ndv, 2.5));
    float F = kPlasticF0 + (0.5 - kPlasticF0) * pow(1.0 - ndv, 4.0);
    float kf = (1.0 - kPlasticFar * (1.0 - kPlasticCover)) / (kPlasticCover * (1.0 - kPlasticF0));
    float3 body = c * kf * mix(0.8, 1.0, ndv);
    float3 glow = c * 0.45 * pow(1.0 - ndv, 3.0);        // a thin rim lit from behind
    float3 spec = plasticRoom(reflect(-V, N)) * F;
    float3 near = min(body * a * (1.0 - F) + glow * a + spec, float3(1.0));

    float3 col = near + (1.0 - a) * far;
    return half4(half3(col) * half(alpha), half(alpha));
}

// MARK: - The local slab's profile

static float sdCircle(float2 p, float2 c, float r) {
    return length(p - c) - r;
}

static float sdRoundBox(float2 p, float2 halfSize, float r) {
    float2 q = abs(p) - halfSize + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

/// Signed distance to the slab's face at `p`, in a frame where it spans ±0.80
/// across.
static float slabProfile(float2 p) {
    float d = sdRoundBox(p, float2(0.80, 0.56), 0.16);
    return max(d, -sdCircle(p, float2(0.42, 0.0), 0.115));   // the drive's eye
}

constant float kSlabDepth = 0.24;   // half-thickness
constant float kSlabBevel = 0.10;   // under half the thinnest part, or it eats the face

// MARK: - The slab

/// World space → the slab's own space. Shading needs this as well as the
/// marcher does.
static float3 slabSpace(float3 p, float yaw, float pitch, float twist) {
    p.yz = spin2(p.yz, pitch);
    // Twist folded into the yaw as a function of height: the slab wrings along
    // its own axis instead of a finished shape being bent afterwards.
    p.xz = spin2(p.xz, yaw + twist * p.y);
    return p;
}

static float mapSlab(float3 p, float yaw, float pitch, float twist) {
    p = slabSpace(p, yaw, pitch, twist);
    // Rounded extrusion: shrink the profile and the depth by the bevel, then
    // give the result a radius back. The silhouette lands exactly where the
    // flat profile is, with the edge rolled over.
    float2 w = float2(slabProfile(p.xy) + kSlabBevel, abs(p.z) - (kSlabDepth - kSlabBevel));
    float d = min(max(w.x, w.y), 0.0) + length(max(w, 0.0)) - kSlabBevel;
    // The twist stretches the field; understating the step is far cheaper than
    // the banding that shows up when a ray tunnels through a thin slab.
    return d * 0.62 / (1.0 + abs(twist) * 0.50);
}

static float3 slabNormal(float3 p, float yaw, float pitch, float twist) {
    // Tetrahedral gradient: four taps instead of the six a central difference
    // costs, which matters when this runs for every pixel that hits.
    const float2 e = float2(1.0, -1.0) * 0.0018;
    return normalize(
        e.xyy * mapSlab(p + e.xyy, yaw, pitch, twist) +
        e.yyx * mapSlab(p + e.yyx, yaw, pitch, twist) +
        e.yxy * mapSlab(p + e.yxy, yaw, pitch, twist) +
        e.xxx * mapSlab(p + e.xxx, yaw, pitch, twist)
    );
}

/// The room the slab is lit by: a neutral base, a cool key and a warm fill —
/// the split that reads as polished metal rather than as coloured plastic.
static float3 slabRoom(float3 d) {
    d = normalize(d);
    // Few, broad strips: the outline has to stay the loudest thing in the
    // frame at 20-odd points.
    float3 col = float3(0.22, 0.24, 0.30) * softbox(d, 0.62, 0.10) * 1.40;
    col += float3(0.70, 0.82, 1.05) * pow(saturate(dot(d, normalize(float3(-0.50,  0.75, 0.42)))), 3.0);
    col += float3(1.00, 0.80, 0.62) * pow(saturate(dot(d, normalize(float3( 0.70, -0.35, 0.60)))), 3.0);
    // Hard key, far over 1.0 so the tone map has something to blow out into a
    // hotspot as an edge rolls past it.
    col += float3(7.00) * pow(saturate(dot(d, normalize(float3(-0.32, 0.86, 0.40)))), 130.0);
    return col;
}

/// The slab, for a square canvas `pixelSpan` pixels across.
static half4 renderGlassSlab(float2 uv, float yaw, float pitch, float twist, float pixelSpan) {
    float3 ro = float3(0.0, 0.0, 3.0);
    float3 rd = normalize(float3(uv * 0.38, -1.0));

    float t = 0.0;
    float closest = 1e9;                // closest approach, for the soft edge

    // The hit threshold is far tighter than it looks like it needs to be: a
    // loose one stops each ray a slightly different distance short of the
    // surface, and the high-contrast lighting turns a fraction of a percent of
    // normal error into visible terracing across the flat faces.
    for (int i = 0; i < 90; i++) {
        float3 p = ro + rd * t;
        float d = mapSlab(p, yaw, pitch, twist);
        closest = min(closest, d);
        if (d < 0.00012) { break; }
        t += d;
        if (t > 5.0) { break; }
    }

    // Rays that only grazed the slab get a sliver of coverage instead of being
    // dropped: that is the whole antialiasing scheme.
    float aa = 0.6 * (2.0 * 0.38 * 2.6) / pixelSpan;
    float alpha = 1.0 - smoothstep(0.0, aa, closest);
    if (alpha <= 0.002) { return half4(0.0h); }

    float3 p = ro + rd * t;
    float3 n = slabNormal(p, yaw, pitch, twist);
    float3 v = -rd;
    float facing = saturate(dot(n, v));

    float3 tint = float3(0.36, 0.43, 0.58);     // graphite, faintly cool

    // Schlick, with a low floor: a flat extruded face is nearly all facing the
    // camera, so the floor decides almost the whole slab, and a high one
    // drowns the colour in reflected room.
    float fresnel = mix(0.30, 1.0, pow(1.0 - facing, 3.0));

    float3 mirror = reflect(rd, n);
    float3 reflected = slabRoom(mirror);
    float3 col = mix(reflected, reflected * tint, 0.65);

    // Transmission, dispersed across three indices for the rainbow fringing
    // along the bevel.
    float3 through = float3(slabRoom(refract(rd, n, 1.0 / 1.38)).r,
                            slabRoom(refract(rd, n, 1.0 / 1.46)).g,
                            slabRoom(refract(rd, n, 1.0 / 1.54)).b);
    col = mix(through * tint * 1.25, col, fresnel);

    col *= iridescence(facing, 0.12);

    col += float3(1.65, 1.65, 1.58) * pow(saturate(dot(mirror, normalize(float3(-0.32,  0.86, 0.40)))), 220.0);
    col += tint * 0.55 * pow(saturate(dot(mirror, normalize(float3(-0.60,  0.28, 0.75)))), 18.0);

    // Rim: white rather than tinted so the slab keeps a legible outline
    // against any toolbar background.
    col += pow(1.0 - facing, 4.0) * 0.50;

    col = glassTonemap(col, 1.25, 1.55);
    return half4(half3(col) * half(alpha), half(alpha));
}

// MARK: - Entry points

/// Samples per axis on a brand mark, live. Two: a mark in the toolbar is a
/// few thousand pixels, and the file's seams want the softening. The slab,
/// live, takes one, its own soft edge doing the rest (as it always has).
constant int kBrandLiveSamples = 2;

/// Any mark at the pixel centred on `position`, `pixel` across (both in the
/// units of `size`), from `samples`² rays.
static half4 renderMark(float2 position, float2 size, float pixel, float yaw, float pitch,
                        float twist, int shape, float fill, int samples, bool flat) {
    float half_ = min(size.x, size.y) * 0.5;
    half4 sum = half4(0.0h);
    for (int sy = 0; sy < samples; sy++) {
        for (int sx = 0; sx < samples; sx++) {
            float2 pos = position + ((float2(sx, sy) + 0.5) / float(samples) - 0.5) * pixel;
            float2 uv = (pos - size * 0.5) / half_;
            uv.y = -uv.y;               // SwiftUI is y-down; the mark is y-up.
            sum += shape == kSlab
                ? renderGlassSlab(uv, yaw, pitch, twist, min(size.x, size.y) * float(samples))
                : renderBrandMark(uv, yaw, pitch, twist, shape, fill,
                                  pixel / (half_ * float(samples)), flat);
        }
    }
    return sum / half(samples * samples);
}

/// `fill` is the share of the canvas's width the mark's width takes (the
/// brand marks; the slab sizes itself), `pixel` one pixel in points.
[[ stitchable ]] half4 glassLogo(float2 position,
                                 half4 currentColor,
                                 float2 size,
                                 float yaw,
                                 float pitch,
                                 float twist,
                                 float shapeId,
                                 float fill,
                                 float pixel) {
    int shape = int(shapeId + 0.5);
    return renderMark(position, size, pixel, yaw, pitch, twist, shape, fill,
                      shape == kSlab ? 1 : kBrandLiveSamples, false);
}

/// Samples per axis for the offscreen render. Matches `MenuIcons.metal` — the
/// two kernels' output sits in one menu and has to be equally crisp.
constant int kLogoSamples = 3;

/// Offscreen twin of the above, for `MenuIconRenderer`.
///
/// Posed nearly face-on, unlike the library selector's, which rocks with the
/// scroll. A mark in a menu row has one job — to be recognised as Drive or
/// OneDrive or this phone — and the small fixed turn here is only enough to
/// show it has thickness, and to catch a light.
kernel void glassLogoKernel(texture2d<half, access::write> out [[texture(0)]],
                            constant int &shape [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    uint w = out.get_width();
    uint h = out.get_height();
    if (gid.x >= w || gid.y >= h) { return; }
    // Square icons: the wide cloud may take more of the width than Drive.
    float fill = shape == kCloud ? 0.90 : 0.84;
    float twist = shape == kSlab ? 0.10 : 0.0;
    out.write(renderMark(float2(gid) + 0.5, float2(w, h), 1.0, 0.30, 0.12, twist, shape, fill,
                         kLogoSamples, false), gid);
}
