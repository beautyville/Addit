import simd

// The playing-track orb's colours, from the album's cover. Made for the fluid
// orb (`PlasmaBeatOrb`, unused since 2026-12-10); the globe's plasma core
// (`GlobeBeatOrb`) is lit in them now, so they live apart from the fluid.

/// What the orb is lit in: what a kick leaves swirling in the drop (and the
/// warm side of the room it reflects), what a snare leaves (the cool side),
/// and the drop's own plasma at rest. Display values, past 1 where a glow
/// should bloom; the shader tonemaps.
nonisolated struct PlasmaOrbColors: Equatable, Sendable {
    var kick: SIMD4<Float>
    var snare: SIMD4<Float>
    var body: SIMD4<Float>

    init(kick: SIMD3<Float>, snare: SIMD3<Float>, body: SIMD3<Float>) {
        self.kick = SIMD4(kick, 1)
        self.snare = SIMD4(snare, 1)
        self.body = SIMD4(body, 1)
    }

    /// The orb's own: the toolbar orb's magenta and cyan, with a violet body
    /// between them. For a cover with no colour to take.
    static let standard = PlasmaOrbColors(kick: [1.00, 0.14, 0.72], snare: [0.12, 0.86, 1.30],
                                          body: [0.26, 0.12, 0.80])

    /// An album's, from its cover's two colours (sRGB; `CoverColor.palette`):
    /// kicks in the first, snares in the second, and the body a deep shade of
    /// the first, so the drop at rest is the album's colour. Not turned toward
    /// the second, as the standard set's violet sits between its magenta and
    /// cyan: from orange to teal the way runs through olive. Each colour is
    /// pushed to a glow — well saturated however muted the sleeve, and evened
    /// out in luminance, so a yellow doesn't blaze and a navy doesn't sink
    /// into the glass.
    init(primary: SIMD3<Float>, secondary: SIMD3<Float>) {
        let p = Self.hsv(primary), q = Self.hsv(secondary)
        self.init(kick: Self.glow(p, value: 1, luminance: 0.42),
                  snare: Self.glow(q, value: 1, luminance: 0.42),
                  body: Self.glow((p.h, min(1, 0.3 + 0.7 * p.s), p.v), value: 0.8, luminance: 0.3))
    }

    private static func glow(_ c: (h: Float, s: Float, v: Float), value: Float, luminance target: Float) -> SIMD3<Float> {
        let rgb = Self.rgb(h: c.h, s: 0.55 + 0.45 * c.s, v: value)
        let luminance = simd_dot(rgb, SIMD3(0.2126, 0.7152, 0.0722))
        return rgb * min(1.45, max(0.8, (target / max(luminance, 0.01)).squareRoot()))
    }

    /// Hue in turns (0…1), saturation and value.
    private static func hsv(_ c: SIMD3<Float>) -> (h: Float, s: Float, v: Float) {
        let high = c.max(), low = c.min(), delta = high - low
        guard delta > 0 else { return (0, 0, high) }
        var h: Float
        if high == c.x { h = (c.y - c.z) / delta } else if high == c.y { h = (c.z - c.x) / delta + 2 } else { h = (c.x - c.y) / delta + 4 }
        h /= 6
        if h < 0 { h += 1 }
        return (h, delta / high, high)
    }

    private static func rgb(h: Float, s: Float, v: Float) -> SIMD3<Float> {
        let k = SIMD3<Float>(5, 3, 1) + SIMD3(repeating: h * 6)
        let f = SIMD3<Float>(k.x.truncatingRemainder(dividingBy: 6), k.y.truncatingRemainder(dividingBy: 6),
                             k.z.truncatingRemainder(dividingBy: 6))
        let ramp = simd_clamp(simd_min(f, SIMD3(repeating: 4) - f), SIMD3(repeating: 0), SIMD3(repeating: 1))
        return SIMD3(repeating: v) - v * s * ramp
    }
}
