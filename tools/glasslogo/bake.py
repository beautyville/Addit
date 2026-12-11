"""Google Drive's and OneDrive's logos for GlassLogo.metal, from the logo files
themselves (src/drive.svg is Drive for desktop's logo_drive_no_border.svg,
src/onedrive.svg the OneDrive app's lightTheme/blue_cloud.svg — the same two
files hollowpoint.tv/addit builds its solids from).

    cd tools/glasslogo && python3 bake.py          # → Addit/Shaders/GlassLogoData.h
    python3 bake.py --report                       # just the numbers

Writes, per logo, in units of the logo's width (x right, y up, the logo's
bounding box centred on the origin):

- the signed distance to its outline (negative inside) on a grid, which the
  shader reads bilinearly and extrudes into a slab with rounded rims — Drive's
  one outline less the gap the three bands leave, OneDrive's three shapes as
  three, each a grid of its own;
- its paint, as Metal: the file's own gradients (stops, opacities, the
  gradient transforms), so the colour at any point of a face is the file's
  colour at that point — Drive's three bands by the convex edges of each,
  OneDrive's shapes each filled the file's several times over;
- its thickness, rounding and, for OneDrive, where each shape sits in depth.

The outline is never moved: the grid samples the exact distance to the files'
curves, flattened to within a hair, and the shader's slab has its wall on the
zero of that distance. --report says how far the grid's zero strays from the
outline, at the largest size the app draws each mark.
"""
import math, os, sys
import numpy as np
import logofiles as L

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.normpath(os.path.join(HERE, "..", "..", "Addit", "Shaders", "GlassLogoData.h"))

# The site's solids, in each file's units (tools/logos/build.py, DRIVE and CLOUD).
DRIVE = dict(depth=24.0, radius=7.0, flat=0.02)
CLOUD = dict(depth=4.4, radius=1.6, flat=0.004, gap=0.4)

CELLS = 128          # grid cells per logo width
QUANT = 8192         # stored distance: widths × QUANT, as a short
# The largest each mark is drawn, in pixels across its width: DriveAccessPrompt's
# StorageSourceLogo at scale 2.6 on a 3× screen (19 pt and 22 pt wide marks).
LARGEST = {"drive": 19 * 2.6 * 3, "cloud": 22 * 2.6 * 3}


def frame(loops):
    xs = np.concatenate([np.asarray(l)[:, 0] for l in loops])
    ys = np.concatenate([np.asarray(l)[:, 1] for l in loops])
    x0, x1, y0, y1 = xs.min(), xs.max(), ys.min(), ys.max()
    return (x0 + x1) / 2, (y0 + y1) / 2, x1 - x0, y1 - y0


def grid(fields, cx, cy, w, h, margin):
    """Each field sampled on one grid covering the logo plus `margin` (widths):
    the distance in widths, negative inside."""
    cell = 1 / CELLS
    hx, hy = 0.5 + margin, h / w / 2 + margin
    nx, ny = int(math.ceil(2 * hx / cell)) + 1, int(math.ceil(2 * hy / cell)) + 1
    x0, y0 = -(nx - 1) * cell / 2, -(ny - 1) * cell / 2
    gx, gy = np.meshgrid(x0 + np.arange(nx) * cell, y0 + np.arange(ny) * cell)
    # back to the file: svgX = cx + x·w, svgY = cy − y·w
    P = np.stack([cx + gx.ravel() * w, cy - gy.ravel() * w], 1)
    out = [(-f(P) / w).reshape(ny, nx) for f in fields]
    return dict(nx=nx, ny=ny, x0=x0, y0=y0, cell=cell), out


def bilinear(G, g, x, y):
    fx, fy = (x - g["x0"]) / g["cell"], (y - g["y0"]) / g["cell"]
    i = np.clip(np.floor(fx).astype(int), 0, g["nx"] - 2)
    j = np.clip(np.floor(fy).astype(int), 0, g["ny"] - 2)
    tx, ty = fx - i, fy - j
    a, b, c, d = G[j, i], G[j, i + 1], G[j + 1, i], G[j + 1, i + 1]
    return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty


def stray(G, g, loops, cx, cy, w):
    """How far the grid's zero is from the outline: the stored distance at
    points along the outline itself (where the true distance is 0), in widths."""
    worst, total, n = 0.0, 0.0, 0
    for loop in loops:
        A = np.asarray(loop, float)
        B = np.roll(A, -1, axis=0)
        for t in np.linspace(0, 1, 9, endpoint=False):
            P = A + (B - A) * t
            x, y = (P[:, 0] - cx) / w, (cy - P[:, 1]) / w
            q = np.round(G * QUANT) / QUANT
            e = np.abs(bilinear(q, g, x, y))
            worst, total, n = max(worst, e.max()), total + e.sum(), n + len(e)
    return worst, total / n


# ── Metal ───────────────────────────────────────────────────────────────────

fl = lambda x: f"{float(x):.7g}" if abs(float(x)) >= 1e-12 else "0.0"


def f2(a, b):
    return f"float2({fl(a)}, {fl(b)})"


def v4(s):
    return f"float4({fl(s[1])}, {fl(s[2])}, {fl(s[3])}, {fl(s[4])})"


def gradient(name, g):
    if g["kind"] == "linear":
        x1, y1, x2, y2 = g["p"]
        dx, dy = x2 - x1, y2 - y1
        L2 = dx * dx + dy * dy
        t = f"dot(p - {f2(x1, y1)}, {f2(dx / L2, dy / L2)})"
    else:
        a, b, c, d = g["inv"]           # column-major: columns (a, b), (c, d)
        o = g["o"]
        t = (f"length(float2({fl(a)} * (p.x - {fl(o[0])}) + {fl(c)} * (p.y - {fl(o[1])}), "
             f"{fl(b)} * (p.x - {fl(o[0])}) + {fl(d)} * (p.y - {fl(o[1])})))")
    s = g["stops"]
    body = f"    float t = {t};\n    if (t <= {fl(s[0][0])}) {{ return {v4(s[0])}; }}\n"
    for i in range(1, len(s)):
        span = max(s[i][0] - s[i - 1][0], 1e-6)
        body += (f"    if (t <= {fl(s[i][0])}) {{ return mix({v4(s[i - 1])}, {v4(s[i])}, "
                 f"(t - {fl(s[i - 1][0])}) / {fl(span)}); }}\n")
    return f"static float4 {name}(float2 p) {{\n{body}    return {v4(s[-1])};\n}}\n\n"


def drive_paint(bands):
    out = ""
    for i, b in enumerate(bands):
        out += gradient(f"logoDriveBandPaint{i}", b["grad"])
        out += f"static float logoDriveBand{i}(float2 p) {{\n    float s = -1e9;\n"
        for nx, ny, c in b["edges"]:
            out += f"    s = max(s, dot(p, {f2(nx, ny)}) + {fl(c)});\n"
        out += "    return s;\n}\n\n"
    out += ("/// Drive's colour at the file's point `p`: the last band (in the file's\n"
            "/// order — yellow, blue, green) that holds `p`, or failing any, the nearest.\n"
            "/// The nearest rule is what gives the gap's three walls their own band's\n"
            "/// colour: each wall runs exactly along a seam.\n"
            "static float3 logoDrivePaint(float2 p) {\n    int k = 0;\n    float best = 1e9;\n")
    for i in range(len(bands)):
        out += f"    float s{i} = logoDriveBand{i}(p);\n    if (s{i} < best) {{ best = s{i}; k = {i}; }}\n"
    for i in range(len(bands)):
        out += f"    if (s{i} <= 0.0) {{ k = {i}; }}\n"
    for i, b in enumerate(bands):
        out += f"    if (k == {i}) {{ return logoDriveBandPaint{i}(p).rgb; }}\n"
    return out + "    return float3(0.0);\n}\n\n"


def cloud_paint(layers):
    out = ""
    for li, fills in enumerate(layers):
        for fi, f in enumerate(fills):
            out += gradient(f"logoCloudFill{li}_{fi}", f["grad"])
        out += (f"static float3 logoCloudPaint{li}(float2 p) {{\n    float3 c = float3(0.0);\n    float4 s;\n")
        for fi, f in enumerate(fills):
            out += f"    s = logoCloudFill{li}_{fi}(p);\n    c = mix(c, s.rgb, s.a * {fl(f['opacity'])});\n"
        out += "    return c;\n}\n\n"
    names = ["the dark lobe at the back", "the big one", "the near one"]
    out += ("/// OneDrive's colour at the file's point `p` on `layer` (0 back, 1, 2 front):\n"
            "/// each shape filled the file's several times over, each fill over the last.\n"
            "static float3 logoCloudPaint(float2 p, int layer) {\n")
    for li in range(len(layers)):
        out += f"    if (layer == {li}) {{ return logoCloudPaint{li}(p); }}   // {names[li]}\n"
    return out + "    return float3(0.0);\n}\n\n"


def array(name, G, comment):
    q = np.clip(np.round(G * QUANT), -32767, 32767).astype(int).ravel()
    lines = [", ".join(str(v) for v in q[i:i + 24]) for i in range(0, len(q), 24)]
    return f"// {comment}\nconstant short {name}[{len(q)}] = {{\n" + ",\n".join(lines) + "\n};\n\n"


def main():
    report = "--report" in sys.argv

    outer, holes = L.drive_outlines(DRIVE["flat"])
    dloops = [outer] + holes
    dcx, dcy, dw, dh = frame([outer])
    dmargin = DRIVE["radius"] / dw + 0.03
    # The outline alone: the gap is a triangle, and the shader cuts it exactly
    # (a grid rounds its sharp corners by up to half a pixel at the largest size)
    dg, (dG,) = grid([L.Field([outer])], dcx, dcy, dw, dh, dmargin)
    gap = [((x - dcx) / dw, (dcy - y) / dw) for x, y in holes[0]]

    lobes = L.onedrive_outlines(CLOUD["flat"])
    ccx, ccy, cw, ch = frame(lobes)
    cmargin = CLOUD["radius"] / cw + 0.03
    cg, cG = grid([L.Field([l]) for l in lobes], ccx, ccy, cw, ch, cmargin)

    for name, G, g, loops, cx, cy, w in [("drive", dG, dg, [outer], dcx, dcy, dw)] + \
            [(f"cloud {i}", cG[i], cg, [lobes[i]], ccx, ccy, cw) for i in range(3)]:
        worst, mean = stray(G, g, loops, cx, cy, w)
        px = LARGEST["drive" if name == "drive" else "cloud"]
        print(f"{name:8s} grid {g['nx']}×{g['ny']}  outline off by mean {mean * px:.3f} px, "
              f"worst {worst * px:.3f} px at {px:.0f} px wide")
    if report:
        return

    step = (CLOUD["depth"] + CLOUD["gap"]) / cw
    h = []
    h.append("// GENERATED by tools/glasslogo/bake.py from tools/glasslogo/src — don't edit;\n"
             "// change the bake and run it again.\n//\n"
             "// Google Drive's and OneDrive's logos, from the logo files themselves, for\n"
             "// GlassLogo.metal: each outline's signed distance on a grid, the files' own\n"
             "// gradients as paint, and the solids' sizes. Units are the logo's width\n"
             "// (x right, y up, the logo's box centred on the origin); a point (x, y) is\n"
             "// the file's (cx + x·w, cy − y·w).\n\n"
             "#pragma once\n\n#include <metal_stdlib>\nusing namespace metal;\n\n")
    h.append(f"/// A grid of signed distances: sample (i, j) is at origin + (i, j)·cell, row j\n"
             f"/// at [j·nx], the distance in widths × {QUANT}, negative inside.\n"
             "struct LogoGrid {\n    int nx;\n    int ny;\n    float2 origin;\n    float cell;\n};\n\n"
             f"constant float kLogoQuant = {fl(1 / QUANT)};\n\n")
    h.append("// ── Google Drive ─────────────────────────────────────────────────────────────\n\n"
             f"constant float2 kLogoDriveFile = {f2(dcx, dcy)};   // the logo's centre in the file\n"
             f"constant float kLogoDriveWidth = {fl(dw)};          // its width in the file's units\n"
             f"constant float kLogoDriveHeight = {fl(dh / dw)};    // its height, in widths\n"
             f"constant float kLogoDriveHalfDepth = {fl(DRIVE['depth'] / 2 / dw)};\n"
             f"constant float kLogoDriveRadius = {fl(DRIVE['radius'] / dw)};      // the rims' rounding\n"
             f"constant LogoGrid kLogoDriveGrid = {{ {dg['nx']}, {dg['ny']}, {f2(dg['x0'], dg['y0'])}, {fl(dg['cell'])} }};\n\n")
    h.append(array("kLogoDriveField", dG, "The outline (the file's mask)."))
    h.append("/// The gap in the middle: no path in the file, only what the three bands leave\n"
             "/// uncovered — blue's top-right corner, green's bottom-right, yellow's point.\n"
             "/// Cut exactly by the shader, since a grid would round its corners.\n"
             + "".join(f"constant float2 kLogoDriveGap{i} = {f2(*q)};\n" for i, q in enumerate(gap)) + "\n")
    h.append(drive_paint(L.drive_paint()))
    h.append("// ── OneDrive ─────────────────────────────────────────────────────────────────\n\n"
             f"constant float2 kLogoCloudFile = {f2(ccx, ccy)};\n"
             f"constant float kLogoCloudWidth = {fl(cw)};\n"
             f"constant float kLogoCloudHeight = {fl(ch / cw)};\n"
             f"constant float kLogoCloudHalfDepth = {fl(CLOUD['depth'] / 2 / cw)};   // each shape's\n"
             f"constant float kLogoCloudRadius = {fl(CLOUD['radius'] / cw)};\n"
             f"/// Where each shape's middle sits in depth: the dark lobe at the back, the big\n"
             f"/// one, the near one, each its thickness and a hair in front of the last.\n"
             f"constant float kLogoCloudStep = {fl(step)};\n"
             f"constant LogoGrid kLogoCloudGrid = {{ {cg['nx']}, {cg['ny']}, {f2(cg['x0'], cg['y0'])}, {fl(cg['cell'])} }};\n\n")
    for i, nm in enumerate(["The dark lobe at the back.", "The big lobe.", "The near lobe."]):
        h.append(array(f"kLogoCloudField{i}", cG[i], nm))
    h.append(cloud_paint(L.onedrive_paint()))
    with open(OUT, "w") as f:
        f.write("".join(h))
    print(f"wrote {os.path.relpath(OUT, os.path.join(HERE, '..', '..'))}  {os.path.getsize(OUT) // 1024} KB")


main()
