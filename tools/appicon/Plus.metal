// The app icon's plus in the launch wordmark's material: Wordmark.metal, patched by
// tools/make_app_icon.py (the letters swapped for the plus, no contact shadow, the glow
// as light only), rendered whole by plusKernel. The same as the site's favicon
// (HollowpointTv/tools/favicon/plus).
#include <metal_stdlib>
using namespace metal;
#include "Wordmark.metal"

struct PlusArgs {
    float2 centre;
    float unitsPerPixel;
    float time;
    int halo;
};

kernel void plusKernel(texture2d<float, access::write> out [[texture(0)]],
                       constant PlusArgs &args [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    float2 q = ((float2(gid) + 0.5) - args.centre) * args.unitsPerPixel;
    q.y = -q.y;
    Colorway palette = colorwayAt(kColorway);
    if (args.halo == 0) { palette.haloNear = 0; palette.haloFar = 0; }
    half4 mark = renderWordmark(q, args.time, 0.0, args.unitsPerPixel,
                                palette, markPaletteAt(kMarkColorway));
    out.write(float4(mark), gid);
}
