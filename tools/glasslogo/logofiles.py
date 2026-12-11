"""The two logo files, read: their outlines as polylines, their paint as
gradients, and the signed distance to an outline. Copied verbatim from the
site's tools/logos/build.py (~/HollowpointTv), which builds the same two logos
as meshes for hollowpoint.tv/addit; keep the two in step. bake.py turns these
into GlassLogoData.h.
"""
import math, os, re

HERE = os.path.dirname(os.path.abspath(__file__))

NUM = r"[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?"
TOK = re.compile(r"[MmLlHhVvCcZz]|" + NUM)


def parse(d):
    """SVG path data → subpaths, each a list of ("L", p0, p1) and
    ("C", p0, c1, c2, p1) segments in the file's own units (y down)."""
    toks = TOK.findall(d)
    i = 0
    subs, cur = [], None
    pos = start = (0.0, 0.0)
    cmd = None

    def num():
        nonlocal i
        v = float(toks[i])
        i += 1
        return v

    while i < len(toks):
        if toks[i].isalpha():
            cmd = toks[i]
            i += 1
            if cmd in "Zz":
                if cur is not None and (pos[0] - start[0]) ** 2 + (pos[1] - start[1]) ** 2 > 1e-18:
                    cur.append(("L", pos, start))
                pos = start
                continue
        rel = cmd.islower()
        c = cmd.upper()
        ox, oy = pos if rel else (0.0, 0.0)
        if c == "M":
            pos = start = (num() + ox, num() + oy)
            cur = []
            subs.append(cur)
            cmd = "l" if rel else "L"
        elif c == "L":
            p = (num() + ox, num() + oy)
            cur.append(("L", pos, p))
            pos = p
        elif c == "H":
            p = (num() + ox, pos[1])
            cur.append(("L", pos, p))
            pos = p
        elif c == "V":
            p = (pos[0], num() + oy)
            cur.append(("L", pos, p))
            pos = p
        elif c == "C":
            a = (num() + ox, num() + oy)
            b = (num() + ox, num() + oy)
            p = (num() + ox, num() + oy)
            cur.append(("C", pos, a, b, p))
            pos = p
        else:
            raise ValueError(f"path command {cmd}")
    return subs


def flatten(sub, tol):
    """A subpath as a closed polyline, every cubic split until its control
    points are within tol of the chord (so the curve is, too)."""
    pts = [sub[0][1]]

    def cubic(p0, p1, p2, p3, depth):
        dx, dy = p3[0] - p0[0], p3[1] - p0[1]
        L = math.hypot(dx, dy)
        if L < 1e-12:
            d = max(math.hypot(p1[0] - p0[0], p1[1] - p0[1]), math.hypot(p2[0] - p0[0], p2[1] - p0[1]))
        else:
            d = max(abs((p1[0] - p0[0]) * dy - (p1[1] - p0[1]) * dx),
                    abs((p2[0] - p0[0]) * dy - (p2[1] - p0[1]) * dx)) / L
        if d <= tol or depth > 20:
            pts.append(p3)
            return
        m = lambda a, b: ((a[0] + b[0]) / 2, (a[1] + b[1]) / 2)
        a, b, c = m(p0, p1), m(p1, p2), m(p2, p3)
        e, f = m(a, b), m(b, c)
        g = m(e, f)
        cubic(p0, a, e, g, depth + 1)
        cubic(g, f, c, p3, depth + 1)

    for s in sub:
        if s[0] == "L":
            pts.append(s[2])
        else:
            cubic(s[1], s[2], s[3], s[4], 0)
    return clean(pts)


def clean(pts, eps=1e-7):
    out = []
    for p in pts:
        if not out or math.hypot(p[0] - out[-1][0], p[1] - out[-1][1]) > eps:
            out.append(p)
    if len(out) > 1 and math.hypot(out[0][0] - out[-1][0], out[0][1] - out[-1][1]) <= eps:
        out.pop()
    # A spike — the outline running out and straight back along itself, as
    # both files do once (zero area, invisible in the file) — would be a fin
    # of no thickness here. Unzip it: drop any point the outline doubles
    # back at, until none is left.
    changed = True
    while changed and len(out) > 3:
        changed = False
        for i in range(len(out)):
            a, b, c = out[i - 1], out[i], out[(i + 1) % len(out)]
            u = (a[0] - b[0], a[1] - b[1])
            v = (c[0] - b[0], c[1] - b[1])
            lu, lv = math.hypot(*u), math.hypot(*v)
            if lu < eps or lv < eps or (u[0] * v[0] + u[1] * v[1]) / (lu * lv) > math.cos(math.radians(2)):
                out.pop(i)
                changed = True
                break
    return out


def area(poly):
    return 0.5 * sum(poly[i - 1][0] * poly[i][1] - poly[i][0] * poly[i - 1][1] for i in range(len(poly)))


def crossings(poly):
    """Pairs of edges of a closed polyline that cross (not counting
    neighbours): there should be none."""
    n, hits = len(poly), []

    def cross(o, a, b):
        return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])

    for i in range(n):
        a, b = poly[i], poly[(i + 1) % n]
        for j in range(i + 2, n):
            if i == 0 and j == n - 1:
                continue
            c, d = poly[j], poly[(j + 1) % n]
            if max(a[0], b[0]) < min(c[0], d[0]) or max(c[0], d[0]) < min(a[0], b[0]):
                continue
            if max(a[1], b[1]) < min(c[1], d[1]) or max(c[1], d[1]) < min(a[1], b[1]):
                continue
            d1, d2 = cross(c, d, a), cross(c, d, b)
            d3, d4 = cross(a, b, c), cross(a, b, d)
            if (d1 > 0) != (d2 > 0) and (d3 > 0) != (d4 > 0):
                hits.append((i, j))
    return hits


def svg_paths(name):
    with open(os.path.join(HERE, "src", name)) as f:
        text = f.read()
    return re.findall(r'<path\b[^>]*?\bd="([^"]+)"', text)


# ── The two logos, in the files' units ───────────────────────────────────────

def drive_outlines(tol):
    paths = svg_paths("drive.svg")
    outer = flatten(parse(paths[0])[0], tol)          # the mask: the logo's outline
    # The gap in the middle is no path of its own: it is what the three bands
    # (yellow, blue, green, in that order) leave uncovered. Its corners are
    # the bands' own: blue's top-right, green's bottom-right, yellow's
    # left-hand point.
    yellow, blue, green = (parse(p)[0] for p in paths[1:4])
    bl = blue[3][2]          # L31.032 92.422 h38.02 → (69.052, 92.422)
    gr = green[1][2]         # l-19.011 32.928      → (122.943, 92.428)
    ye = yellow[1][2]        # l-19.015-32.934      → (96.002, 139.086)
    # blue's top edge sits 0.006 below green's bottom, and green is painted
    # over it, so the gap's top is green's edge
    hole = [(bl[0], gr[1]), gr, ye]
    return outer, [hole]


def onedrive_outlines(tol):
    paths = svg_paths("onedrive.svg")
    # paths 1–5 are one shape filled five times over, 6–8 another three times
    back, main, near = (flatten(parse(paths[k])[0], tol) for k in (0, 1, 6))
    return [back, main, near]


# ── The files' paint ────────────────────────────────────────────────────────
#
# The page paints the solids from these: every fill of every shape, in the
# file's order, its gradient as the file gives it (stops, opacities, the
# gradient's own transform), so the colour at any point of the face is the
# file's colour at that point.

import xml.etree.ElementTree as ET

NAMED = {"white": "#ffffff", "black": "#000000"}


def _rgb(c):
    c = NAMED.get(c.lower(), c)
    n = int(c.lstrip("#"), 16)
    return [((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255]


def _transform(s):
    """An SVG transform list as matrix(a b c d e f)."""
    m = [1, 0, 0, 1, 0, 0]

    def mul(m, n):
        a, b, c, d, e, f = m
        A, B, C, D, E, F = n
        return [a * A + c * B, b * A + d * B, a * C + c * D, b * C + d * D, a * E + c * F + e, b * E + d * F + f]

    for name, args in re.findall(r"(\w+)\s*\(([^)]*)\)", s or ""):
        v = [float(x) for x in re.findall(NUM, args)]
        if name == "matrix":
            n = v
        elif name == "translate":
            n = [1, 0, 0, 1, v[0], v[1] if len(v) > 1 else 0]
        elif name == "scale":
            n = [v[0], 0, 0, v[1] if len(v) > 1 else v[0], 0, 0]
        elif name == "rotate":
            r = math.radians(v[0])
            n = [math.cos(r), math.sin(r), -math.sin(r), math.cos(r), 0, 0]
        else:
            raise ValueError(name)
        m = mul(m, n)
    return m


def paint(name):
    root = ET.parse(os.path.join(HERE, "src", name)).getroot()
    tag = lambda e: e.tag.split("}")[-1]
    grads = {}
    for g in root.iter():
        if tag(g) not in ("linearGradient", "radialGradient"):
            continue
        assert g.get("gradientUnits") == "userSpaceOnUse", g.get("id")
        stops = []
        for s in g:
            if tag(s) == "stop":
                stops.append([float(s.get("offset", 0)), *_rgb(s.get("stop-color", "#000")),
                              float(s.get("stop-opacity", 1))])
        if tag(g) == "linearGradient":
            grads[g.get("id")] = dict(kind="linear", stops=stops,
                                      p=[float(g.get(k, 0)) for k in ("x1", "y1", "x2", "y2")])
        else:
            m = _transform(g.get("gradientTransform"))
            cx, cy, r = (float(g.get(k, d)) for k, d in (("cx", 0), ("cy", 0), ("r", 1)))
            a, b, c, d, e, f = m
            # the unit circle at (cx, cy), radius r, through the transform
            M = [a * r, b * r, c * r, d * r, a * cx + c * cy + e, b * cx + d * cy + f]
            det = M[0] * M[3] - M[1] * M[2]
            # its inverse's linear part, as GLSL's column-major mat2
            grads[g.get("id")] = dict(kind="radial", stops=stops,
                                      inv=[M[3] / det, -M[1] / det, -M[2] / det, M[0] / det], o=M[4:6])
    fills = []
    for p in root.iter():
        ref = re.match(r"url\(#([^)]+)\)", p.get("fill", "")) if tag(p) == "path" else None
        if not ref:
            continue
        fills.append(dict(d=p.get("d"), grad=grads[ref.group(1)], opacity=float(p.get("fill-opacity", 1))))
    return fills


def convex_edges(poly):
    """A band as edge lines (nx, ny, c), nx·x + ny·y + c > 0 outside. Its
    convex hull: blue's path runs up its own left edge and straight back
    down (a spike of no area), and the hull swallows it — the triangle it
    adds above blue is green's, and green is painted later."""
    pts = sorted(set(poly))
    cross = lambda o, a, b: (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0])
    lo, hi = [], []
    for p in pts:
        while len(lo) >= 2 and cross(lo[-2], lo[-1], p) <= 1e-9:
            lo.pop()
        lo.append(p)
    for p in reversed(pts):
        while len(hi) >= 2 and cross(hi[-2], hi[-1], p) <= 1e-9:
            hi.pop()
        hi.append(p)
    poly = lo[:-1] + hi[:-1]
    s = 1 if area(poly) > 0 else -1
    out = []
    for i in range(len(poly)):
        (x0, y0), (x1, y1) = poly[i - 1], poly[i]
        nx, ny = (y1 - y0) * s, -(x1 - x0) * s
        L = math.hypot(nx, ny)
        nx, ny = nx / L, ny / L
        out.append([nx, ny, -(nx * x0 + ny * y0)])
    return out


def drive_paint():
    fills = paint("drive.svg")
    bands = []
    for f in fills:        # yellow, blue, green: the file's order, later on top
        poly = [s[1] for s in parse(f["d"])[0]]
        bands.append(dict(grad=f["grad"], opacity=f["opacity"], edges=convex_edges(poly)))
    return bands


def onedrive_paint():
    fills = paint("onedrive.svg")
    # the three shapes, each filled one or more times
    layers, last = [], None
    for f in fills:
        if f["d"] != last:
            layers.append([])
            last = f["d"]
        layers[-1].append(dict(grad=f["grad"], opacity=f["opacity"]))
    return layers


import numpy as np


class Field:
    """Signed distance to closed polylines (positive inside, even–odd)."""

    def __init__(self, loops):
        a = np.concatenate([np.asarray(l, float) for l in loops])
        b = np.concatenate([np.roll(np.asarray(l, float), -1, axis=0) for l in loops])
        self.a, self.d = a, b - a
        self.l2 = np.maximum((self.d ** 2).sum(1), 1e-30)
        self.b = b

    def __call__(self, P):
        P = np.asarray(P, float).reshape(-1, 2)
        out = np.empty(len(P))
        for i in range(0, len(P), 4096):
            p = P[i:i + 4096]
            px, py = p[:, 0:1], p[:, 1:2]
            ax, ay = self.a[None, :, 0], self.a[None, :, 1]
            dx, dy = self.d[None, :, 0], self.d[None, :, 1]
            t = np.clip(((px - ax) * dx + (py - ay) * dy) / self.l2[None, :], 0, 1)
            dist = np.sqrt((ax + t * dx - px) ** 2 + (ay + t * dy - py) ** 2).min(1)
            by = self.b[None, :, 1]
            cond = (ay > py) != (by > py)
            with np.errstate(divide="ignore", invalid="ignore"):
                xi = ax + (py - ay) * dx / dy
            inside = ((cond & (px < xi)).sum(1) % 2).astype(bool)
            out[i:i + 4096] = np.where(inside, dist, -dist)
        return out

    def grad(self, P, h=1e-4):
        P = np.asarray(P, float).reshape(-1, 2)
        gx = (self(P + [h, 0]) - self(P - [h, 0])) / (2 * h)
        gy = (self(P + [0, h]) - self(P - [0, h])) / (2 * h)
        g = np.stack([gx, gy], 1)
        return g / np.maximum(np.linalg.norm(g, axis=1, keepdims=True), 1e-12)
