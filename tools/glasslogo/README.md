# The brand marks — Drive's and OneDrive's logos as solids

`Addit/Shaders/GlassLogo.metal` draws the library selector's marks (and,
through `glassLogoKernel`, the menu rows' stills). Since 2026-11-11 the two
brand marks are the companies' own logos made solid, the same solids
hollowpoint.tv/addit turns in its Fig. 4 (`~/HollowpointTv/tools/logos/`,
README there). Square on, each must be the logo exactly — the user's words
for the site's: "looking at them head on, they should look exactly like the
real logos". So nothing here draws a logo by eye.

| | |
|---|---|
| `src/drive.svg` | Google's, from Drive for desktop: `~/Library/Application Support/Google/DriveFS/Resources/logo_drive_no_border.svg` (the 2025 gradient logo). |
| `src/onedrive.svg` | Microsoft's, from the OneDrive app: `/Applications/OneDrive.app/Contents/Resources/images/lightTheme/blue_cloud.svg`. |
| `logofiles.py` | Reads them: outlines as polylines, paint as gradients, signed distance to an outline. Verbatim from the site's `build.py`; keep the two in step. |
| `bake.py` | → `Addit/Shaders/GlassLogoData.h` (generated, ~380 KB — never edit or read it whole). |
| `check.sh` | The head-on check against the files, and `look.png` (lit, turned, at the app's sizes). |

```bash
cd tools/glasslogo
python3 bake.py --report    # how far the grid strays from the outline
python3 bake.py             # write GlassLogoData.h
./check.sh 400              # ./check.sh 400 diff also writes diff-0/1.png
```

## How the shader has them

Raymarched, like the rest of the house, so there's no mesh: each outline's
signed distance is baked onto a grid (128 cells to the logo's width, stored as
shorts in a `constant` array — no textures, so the stitchable function and the
menu kernel read the same data with no plumbing), read bilinearly, and
extruded into a slab whose wall stands on the outline and whose rims round
inward (`logoSlab`: the site's profile — the quarter-round never takes from
the outline). Drive's gap is cut as an exact triangle, since a grid rounds
sharp corners; that took its worst stray from 0.5 px to 0.01 px at the
largest size drawn. OneDrive's three shapes are three slabs at the site's
depths, the dark lobe at the back.

Everything else is the site's `logos.js`, ported: the paint is the files' own
gradients evaluated per point (generated into the header), the camera draws
each depth in by its distance so square on every depth lands on its own
outline, and the plastic is its two passes as two marches — in to the near
side, on through the body to the far side — composited so that square on
they add up to the file's colour. The room is fixed to the camera with nothing
behind it, so a mark at rest reflects nothing. No `GlassRoom` and no tone map:
a tone map would move the file's colours.

Live, SwiftUI's `position` and `size` are in **points**; sub-pixel samples
need the pixel's size, which `StorageSourceLogo` passes as `1 / displayScale`.
`fill` (the share of the canvas's width the mark takes) is the footprint over
the canvas, so the mark fills its footprint exactly; the footprints' heights
are the logos' own proportions.

## Measured, 2026-11-11

- Grid vs outline (`--report`), at the largest size drawn (the Drive-access
  prompt, ~150–170 px wide): mean 0.005–0.02 px, worst 0.01 px on Drive; on
  OneDrive 0.66 px at the big lobe's cusp and the near lobe's tail tip (the
  two sharp convex points; ~0.25 px in the toolbar).
- Rendered area vs the exact outline's, at 400 px: Drive +0.07 px of edge,
  OneDrive +0.01 px.
- Colours square on: the file's, within 1–2 levels at sample points (Drive's
  green `#0ebc5f` is 14 188 95), in the check and in a SwiftUI preview.

## Traps

- **CoreSVG (`NSImage`) isn't a perfect reference.** It reads Drive's mask by
  luminance whatever its `mask-type` says (the check whitens the mask's fill);
  it covers edges ~0.24 px short of the exact area (so the check's "outline off
  by" reads +0.13/+0.25 px where the truth is +0.07/+0.01); and it blends
  Drive's green-to-blue gradient differently from browsers and the SVG spec
  (the wedge of 9–12-level error in the green band). The site's check, against
  a browser, had the paint at mean 0.3 levels.
- Generated colour stops are in sRGB-encoded values, as the files are, and
  SwiftUI shows a `colorEffect`'s output as such — checked by the preview's
  stored pixels, not by eye.
