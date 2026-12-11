import SwiftUI

/// Compact brand mark for a storage source, as a solid — the library
/// selector's collapsed label shows this instead of a text title.
///
/// The mark itself is `GlassLogo.metal`: Google Drive's and OneDrive's own
/// logos as half-clear plastic, the phone's slab as glass. This view only
/// decides how it is turned and how much room it takes up. Face-on it is the
/// logo exactly, so the selector still reads at a glance; the scroll turns it
/// far enough to show that it has a back, and no further.
struct StorageSourceLogo: View {
    let source: StorageSource
    /// Content offset of the library's list or grid, in a box so that reading
    /// it doesn't re-render the library — see `ScrollOffsetBox`. The mark rests
    /// square on with the content at the top, so it turns from `scrolled`, not
    /// `value` (which rests at minus the top inset, and had it start ~30°
    /// turned). Left at its default it simply sits face-on, which is what any
    /// non-scrolling caller wants.
    var offset = ScrollOffsetBox()
    /// Multiplies both the canvas and the footprint. A plain `scaleEffect`
    /// would blow up the rendered pixels; this re-marches at the larger size,
    /// so a big mark is actually sharp.
    var scale: CGFloat = 1

    /// Sub-pixel sampling on the brand marks needs to know what a pixel is.
    @Environment(\.displayScale) private var displayScale

    /// Radians of phase per point scrolled — about a screen and a half per
    /// full rock.
    private static let radiansPerPoint: Double = 0.0085
    /// Yaw is a *rock*, not a spin, and this is the whole difference between
    /// this and the orb. Position-driven rotation that keeps going would put
    /// the mark edge-on for a good part of every scroll, and a selector that
    /// periodically becomes an unreadable sliver is a worse selector. Running
    /// the same offset through a sine keeps every bit of the tie to the
    /// gesture — the same tracking, the same coast to a stop — while never
    /// turning past the angle where the mark still names itself.
    private static let maxYaw: Double = 0.70            // ~40°
    /// A little pitch as well, at half the rate so the two never quite line up
    /// and the motion doesn't read as a mechanism. Both are sines through zero
    /// at the top, so the mark starts square on.
    private static let maxPitch: Double = 0.16          // ~9°
    /// Far less twist than the orb takes: enough to see the solid is soft,
    /// not enough to bend the mark out of shape.
    private static let maxTwist: Double = 0.55

    var body: some View {
        // Read once per update — see the note in `PlasmaOrb`. The twist only
        // takes the velocity, so the same distance serves it too.
        let scroll = offset.scrolled
        let phase = Double(scroll) * Self.radiansPerPoint

        return ScrollTorque(scrollOffset: scroll, maxTwist: Self.maxTwist) { twist in
            Rectangle()
                .fill(.white)
                .frame(width: canvas, height: canvas)
                .colorEffect(
                    ShaderLibrary.glassLogo(
                        .float2(canvas, canvas),
                        .float(Self.maxYaw * sin(phase)),
                        .float(Self.maxPitch * sin(phase * 0.5)),
                        .float(twist),
                        .float(shapeId),
                        .float(fill),
                        .float(1 / displayScale)
                    )
                )
        }
        .frame(width: canvas, height: canvas)
        // Two frames on purpose. The inner one is the canvas the shader needs:
        // square, and roomy enough that a mark turning inside it never touches
        // the edge. The outer one is the space the mark actually *occupies*, so
        // the selector capsule stays as tight around it as it was around the
        // flat artwork — the spare canvas is transparent and simply overhangs.
        .frame(width: footprint.width, height: footprint.height)
        .accessibilityLabel(name)
    }

    private var shapeId: Float {
        switch source {
        case .googleDrive: 0
        case .oneDrive: 1
        case .localStorage: 2
        }
    }

    /// The share of the canvas's width the mark's width takes — how the brand
    /// marks, which the shader draws to whatever size it's told, are made to
    /// fill exactly their footprint. (The slab sizes itself.)
    private var fill: Float {
        Float(footprint.width / canvas)
    }

    /// Side of the square the shader draws into.
    private var canvas: CGFloat {
        let side: CGFloat = switch source {
        case .googleDrive: 25
        case .oneDrive: 26
        case .localStorage: 24
        }
        return side * scale
    }

    /// What the mark measures inside that canvas, which is what the layout is
    /// told about. The widths match the flat artwork's, per mark — the wide
    /// OneDrive cloud reads bigger than its box at equal height; the heights
    /// are the logos' own proportions (`kLogo*Height` in `GlassLogoData.h`:
    /// 0.927 and 0.665 of the width).
    private var footprint: CGSize {
        let size = Self.footprint(source)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// The footprint at `scale` 1 — for a caller sizing the mark by height.
    static func footprint(_ source: StorageSource) -> CGSize {
        switch source {
        case .googleDrive: CGSize(width: 19, height: 17.6)
        case .oneDrive: CGSize(width: 22, height: 14.6)
        case .localStorage: CGSize(width: 17, height: 12)
        }
    }

    private var name: String {
        switch source {
        case .googleDrive: "Google Drive"
        case .oneDrive: "OneDrive"
        case .localStorage: "Local Library"
        }
    }
}

#Preview("Marks") {
    @Previewable @State var box = ScrollOffsetBox()

    VStack(spacing: 36) {
        HStack(spacing: 28) {
            ForEach([StorageSource.googleDrive, .oneDrive, .localStorage], id: \.self) { source in
                StorageSourceLogo(source: source, offset: box, scale: 5)
            }
        }
        HStack(spacing: 14) {
            ForEach([StorageSource.googleDrive, .oneDrive, .localStorage], id: \.self) { source in
                HStack(spacing: 6) {
                    StorageSourceLogo(source: source, offset: box)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
            }
        }
        // The slider stands in for the scroll view: same box, driven by hand.
        Slider(value: Binding(get: { box.value }, set: { box.value = $0 }),
               in: -600...600)
    }
    .padding(40)
    .background(Color(red: 0.06, green: 0.06, blue: 0.07))
}
