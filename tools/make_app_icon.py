#!/usr/bin/env python3
"""Regenerate Addit/AppIcon.icon.

    python3 tools/make_app_icon.py [--span 0.25] [--preview out.png]

The icon is white with a plus in its bottom-right corner, made of the launch
screen's ADDIT wordmark (2026-12-03): `Addit/Shaders/Wordmark.metal` with the
letters swapped for the plus, so it has the mark's extrusion, domed face,
colour readout and cyan-and-magenta glow. It's "Glow, no shadow" on the icon
page: the shader's contact shadow is off and its glow only lightens, as on the
site's favicon (HollowpointTv/tools/favicon/plus), because on white both read
as a grey haze. Before that the plus was flat black (2026-10-27), and before
that the icon was the dot field `AdditStructure` describes; both are in
history.

`--span` is the plus's width as a share of the icon's. Its arms are `WEIGHT`
of that thick, round-ended, and its face's tips sit `MARGIN` in from the right
and bottom edges whatever its size, so a bigger plus grows in from the corner.
The extrusion reaches past the face, right and down.

The plus is a picture: Metal renders it on the Mac (`tools/appicon/`) into a
1024 px layer. So the icon follows the wordmark only when this is run: run it
after changing the mark's material or colours. It patches the shader by exact
text, and stops if a line it patches has changed.

Left to Icon Composer, the home screen's other styles lose the plus:

* Dark turns a solid fill dark. The fill is pinned white in dark too, through
  `fill-specializations` — which is ignored when a plain `fill` is also there,
  so there isn't one.
* Tinted and Clear lay their own ground and read the layer by its colour,
  which turns the readout to muddy greys. In those the plus is solid white,
  which they tint or glaze.

And no drop shadow: Icon Composer's own puts a grey patch back under the plus.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile

CANVAS = 1024.0
SPAN = 0.25       # the plus's width, as a share of the icon's
WEIGHT = 0.2      # its arms' thickness, as a share of its width
MARGIN = 0.11     # its face's tips' distance from the right and bottom edges, of the icon's
ACROSS = 1.2      # its face tip to tip in the wordmark's units; host.swift scales by the same
GLOW_TIME = 2.1   # the glow's pulse, as the icon page showed it

WHITE = "srgb:1.00000,1.00000,1.00000,1.00000"

TOOLS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TOOLS)
SHADERS = os.path.join(ROOT, "Addit", "Shaders")
ICON_PATH = os.path.join(ROOT, "Addit", "AppIcon.icon")


def swap(text, old, new):
    if text.count(old) != 1:
        sys.exit("Wordmark.metal has changed where the icon patches it:\n" + old)
    return text.replace(old, new)


def patch_wordmark(path):
    """The wordmark shader with the plus in place of the letters, no contact
    shadow, and the glow as light only."""
    with open(path) as f:
        s = f.read()
    # Two capsules crossed. At WEIGHT 0.2 the arms are the letters' own stroke.
    head = "static float wordProfile(float2 p) {"
    swap(s, head, head)
    start = s.index(head)
    end = s.index("\n}\n", start) + 3
    r = ACROSS * WEIGHT / 2
    arm = ACROSS / 2 - r
    s = s[:start] + (
        "static float wordProfile(float2 p) {\n"
        "    float across = length(float2(p.x - clamp(p.x, -%.4f, %.4f), p.y)) - %.4f;\n"
        "    float down = length(float2(p.x, p.y - clamp(p.y, -%.4f, %.4f))) - %.4f;\n"
        "    return min(across, down);\n"
        "}\n" % (arm, arm, r, arm, arm, r)) + s[end:]
    # On white, the contact shadow (black at up to 60%) and the glow laid over
    # the ground (dim colour at high alpha) read as a grey haze. So no shadow,
    # and the glow as light only: its alpha is its brightest channel, so it
    # can only brighten, and on white it's a tint.
    s = swap(s, "float shadowAlpha = 0.60 * exp(-max(shadow, 0.0) * 14.0);",
             "float shadowAlpha = 0.0 * shadow;")
    s = swap(s, "    outCol = glow * glowAlpha + outCol * (1.0 - glowAlpha);\n"
                "    outA = glowAlpha + outA * (1.0 - glowAlpha);",
             "    float3 light = saturate(glow * glowAlpha);\n"
             "    outCol = light;\n"
             "    outA = max(light.r, max(light.g, light.b));")
    with open(path, "w") as f:
        f.write(s)


def render_plus(out, span):
    """The plus on a transparent CANVAS-sized layer, its face where `span`
    puts it."""
    here = os.path.join(TOOLS, "appicon")
    with tempfile.TemporaryDirectory() as work:
        for name in ("Wordmark.metal", "Colorways.h", "GlassRoom.h"):
            shutil.copy(os.path.join(SHADERS, name), work)
        shutil.copy(os.path.join(here, "Plus.metal"), work)
        patch_wordmark(os.path.join(work, "Wordmark.metal"))

        def run(*cmd):
            subprocess.run(cmd, check=True, cwd=work)

        run("xcrun", "-sdk", "macosx", "metal", "-Wno-unused-function", "-c", "Plus.metal",
            "-I", work, "-o", "Plus.air")
        run("xcrun", "-sdk", "macosx", "metallib", "Plus.air", "-o", "Plus.metallib")
        run("swiftc", "-O", os.path.join(here, "host.swift"), "-o", "host")
        # host places the face's centre by its offset from the canvas's centre,
        # as a share of the canvas.
        offset = (1 - MARGIN - span / 2) - 0.5
        run("./host", "Plus.metallib", os.path.abspath(out), "%d" % CANVAS, "%.6f" % span,
            "1", "%.2f" % GLOW_TIME, "%.6f" % offset, "%.6f" % offset)


def write_icon(path, span=SPAN):
    with tempfile.TemporaryDirectory() as scratch:
        # Rendered first, so a failed render leaves the icon as it was.
        plus = os.path.join(scratch, "plus.png")
        render_plus(plus, span)
        if os.path.exists(path):
            shutil.rmtree(path)
        os.makedirs(os.path.join(path, "Assets"))
        shutil.move(plus, os.path.join(path, "Assets", "plus.png"))
    with open(os.path.join(path, "icon.json"), "w") as f:
        json.dump({
            "fill-specializations": [
                {"value": {"solid": WHITE}},
                {"appearance": "dark", "value": {"solid": WHITE}},
            ],
            "groups": [{
                "layers": [{
                    "image-name": "plus.png",
                    "name": "Plus",
                    "fill-specializations": [
                        {"appearance": "tinted", "value": {"solid": WHITE}},
                    ],
                }],
                "shadow": {"kind": "none", "opacity": 0.5},
                "translucency": {"enabled": False, "value": 0.5},
            }],
            "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
        }, f, indent=2)


def ictool():
    developer = subprocess.check_output(["xcode-select", "-p"]).decode().strip()
    return os.path.join(developer, "..", "Applications", "Icon Composer.app",
                        "Contents", "Executables", "ictool")


def preview(path, out, size=512, rendition="Default"):
    subprocess.run([ictool(), path, "--export-image", "--output-file", out,
                    "--platform", "iOS", "--rendition", rendition,
                    "--width", str(size), "--height", str(size), "--scale", "1"],
                   check=True, capture_output=True)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--path", default=ICON_PATH, help="icon bundle to write")
    ap.add_argument("--span", type=float, default=SPAN,
                    help="the plus's width as a share of the icon's")
    ap.add_argument("--preview", help="also export a PNG here")
    ap.add_argument("--size", type=int, default=512)
    ap.add_argument("--rendition", default="Default",
                    help="Default, Dark, TintedLight, TintedDark, ClearLight, ClearDark")
    args = ap.parse_args()

    write_icon(args.path, args.span)
    print("wrote %s" % args.path, file=sys.stderr)
    if args.preview:
        preview(args.path, args.preview, args.size, args.rendition)
        print("preview %s" % args.preview, file=sys.stderr)
