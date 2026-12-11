// The brand marks posed by hand, for check.swift — development only, nothing
// here ships. Includes the app's shader whole, so what's checked is what ships.
#include "../../Addit/Shaders/GlassLogo.metal"

struct LogoCheck {
    int shape;
    int flat;
    int samples;
    float yaw;
    float pitch;
    float fill;
};

kernel void glassLogoCheckKernel(texture2d<half, access::write> out [[texture(0)]],
                                 constant LogoCheck &c [[buffer(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    uint w = out.get_width(), h = out.get_height();
    if (gid.x >= w || gid.y >= h) { return; }
    out.write(renderMark(float2(gid) + 0.5, float2(w, h), 1.0, c.yaw, c.pitch, 0.0, c.shape,
                         c.fill, c.samples, c.flat != 0), gid);
}
