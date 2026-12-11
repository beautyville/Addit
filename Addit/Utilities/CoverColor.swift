import SwiftUI
import UIKit
import simd

/// Picks one representative colour out of album art, for UI that should take on
/// the record's character instead of the app's accent.
///
/// This looks for the *vibrant* swatch, not the average and not the most
/// common one. Averaging a cover gives mud — opposing hues cancel, and every
/// busy sleeve converges on the same grey-brown. The most common colour is
/// usually the background: black, white, or a near-grey that no amount of
/// correction turns back into an accent. So pixels are binned by hue and each
/// bin scored on population *and* colourfulness, which is what lets the small
/// saturated area of a cover beat the large dull one.
///
/// `nonisolated` and free of state: it's a pure pass over pixels, and the
/// project's default `MainActor` isolation would otherwise pin it to the main
/// thread for no reason.
nonisolated enum CoverColor {
    /// Side length the cover is resampled to before counting. 32×32 is 1024
    /// pixels — enough for the histogram to be stable, few enough that the
    /// whole pass costs well under a millisecond and can sit inline with the
    /// artwork load.
    private static let sampleSide = 32

    /// Hue bins. 24 gives 15° each: fine enough to keep a red apart from an
    /// orange, coarse enough that dithering and JPEG ringing don't split one
    /// region of the cover across two neighbouring bins.
    private static let hueBins = 24

    /// Pixels this dark, this bright, or this colourless are dropped before
    /// counting. They make up the background of most covers, and none of them
    /// survives being pushed to a legible luminance with its hue intact.
    private static let minBrightness: CGFloat = 0.15
    private static let maxBrightness: CGFloat = 0.95
    private static let minSaturation: CGFloat = 0.20

    /// The cover's accent, or `nil` when the art has no usable colour in it at
    /// all — a monochrome sleeve, a scan of plain card. Callers should keep
    /// whatever they were using rather than render the grey that a
    /// "closest match" would hand back.
    static func accent(from image: UIImage) -> Color? {
        guard let best = swatches(in: image)?.first else { return nil }
        return Color(hue: Double(best.hue), saturation: Double(best.saturation), brightness: Double(best.brightness))
    }

    /// The cover's two colours, for the playing-track orb (`PlasmaOrbColors`):
    /// the accent, and the next most vibrant hue at least 45° round the wheel
    /// from it — a second colour the eye finds on the sleeve, not a shade of
    /// the first — so long as it carries a little of the cover (scored at
    /// least 0.15 of the accent: a few pixels of a strong colour, a few more of
    /// a dull one). A cover with one colour in it gets that colour turned 40°
    /// for its second, toward its next hue if it has one, so there are always
    /// two. `nil` where `accent` is.
    static func palette(from image: UIImage) -> CoverPalette? {
        guard let swatches = swatches(in: image), let first = swatches.first else { return nil }
        let apart = swatches.dropFirst().first {
            hueDistance($0.hue, first.hue) >= 45.0 / 360 && $0.score >= 0.15 * first.score
        }
        var second = first
        if let apart {
            second = apart
        } else {
            var way: CGFloat = 1
            if let next = swatches.dropFirst().first {
                var toward = next.hue - first.hue
                if toward > 0.5 { toward -= 1 } else if toward < -0.5 { toward += 1 }
                way = toward < 0 ? -1 : 1
            }
            second.hue = (first.hue + way * 40.0 / 360 + 1).truncatingRemainder(dividingBy: 1)
        }
        return CoverPalette(primary: rgb(first), secondary: rgb(second))
    }

    /// One hue bin's pixels: how many, and their mean hue, saturation and
    /// brightness.
    private struct Swatch {
        var bin: Int
        var count: Int
        var hue: CGFloat
        var saturation: CGFloat
        var brightness: CGFloat

        /// Population picks the region, saturation breaks the tie between
        /// regions of similar size. The square root is the important part:
        /// against a raw count, a washed-out sky covering half the sleeve
        /// outvotes everything, and every cover with a sky returns blue.
        var score: CGFloat { sqrt(CGFloat(count)) * (0.35 + saturation) }
    }

    /// Every hue bin that kept any pixels, most vibrant first (ties to the
    /// lower bin); `nil` when the image can't be read.
    private static func swatches(in image: UIImage) -> [Swatch]? {
        guard let cgImage = image.cgImage else { return nil }

        let side = sampleSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)

        // `withUnsafeMutableBytes`, not `&pixels`: an inout-to-pointer
        // conversion is only valid for the duration of the call it's passed
        // to, and `CGContext` keeps the buffer well past its own initializer.
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bytesPerRow: side * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      // Alpha ignored rather than premultiplied: cover art is
                      // opaque in practice, and any transparent region lands on
                      // the zeroed (black) buffer, where the brightness floor
                      // discards it anyway.
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  )
            else { return false }

            // Averages each source cell into one sample, so the downscale
            // itself does the first round of noise reduction.
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        var counts = [Int](repeating: 0, count: hueBins)
        var hueTotals = [CGFloat](repeating: 0, count: hueBins)
        var saturationTotals = [CGFloat](repeating: 0, count: hueBins)
        var brightnessTotals = [CGFloat](repeating: 0, count: hueBins)

        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let (hue, saturation, brightness) = hsb(
                red: CGFloat(pixels[offset]) / 255,
                green: CGFloat(pixels[offset + 1]) / 255,
                blue: CGFloat(pixels[offset + 2]) / 255
            )
            guard brightness >= minBrightness,
                  brightness <= maxBrightness,
                  saturation >= minSaturation else { continue }

            let bin = min(hueBins - 1, Int(hue * CGFloat(hueBins)))
            counts[bin] += 1
            hueTotals[bin] += hue
            saturationTotals[bin] += saturation
            brightnessTotals[bin] += brightness
        }

        var swatches: [Swatch] = []
        for bin in 0..<hueBins where counts[bin] > 0 {
            let n = CGFloat(counts[bin])
            // Averaging hue is only safe because it happens *within* one bin —
            // there's no wraparound to fall foul of inside a 15° window.
            swatches.append(Swatch(bin: bin, count: counts[bin], hue: hueTotals[bin] / n,
                                   saturation: saturationTotals[bin] / n, brightness: brightnessTotals[bin] / n))
        }
        return swatches.sorted { $0.score != $1.score ? $0.score > $1.score : $0.bin < $1.bin }
    }

    /// How far apart two hues are round the wheel, in turns (0…0.5).
    private static func hueDistance(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let d = abs(a - b)
        return min(d, 1 - d)
    }

    /// A swatch as sRGB components.
    private static func rgb(_ swatch: Swatch) -> SIMD3<Float> {
        let v = Float(swatch.brightness), s = Float(swatch.saturation), h = Float(swatch.hue)
        let k = SIMD3<Float>(5, 3, 1) + SIMD3(repeating: h * 6)
        let f = SIMD3<Float>(k.x.truncatingRemainder(dividingBy: 6), k.y.truncatingRemainder(dividingBy: 6),
                             k.z.truncatingRemainder(dividingBy: 6))
        let ramp = simd_clamp(simd_min(f, SIMD3(repeating: 4) - f), SIMD3(repeating: 0), SIMD3(repeating: 1))
        return SIMD3(repeating: v) - v * s * ramp
    }

    /// Inline RGB→HSB. `UIColor.getHue` would allocate an object per pixel.
    private static func hsb(
        red: CGFloat,
        green: CGFloat,
        blue: CGFloat
    ) -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        let high = max(red, green, blue)
        let low = min(red, green, blue)
        let delta = high - low

        var hue: CGFloat = 0
        if delta > 0 {
            if high == red {
                hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if high == green {
                hue = (blue - red) / delta + 2
            } else {
                hue = (red - green) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }

        return (hue, high == 0 ? 0 : delta / high, high)
    }
}

/// A cover's two colours, as sRGB components (0…1): its accent and a second
/// hue (`CoverColor.palette(from:)`).
nonisolated struct CoverPalette: Equatable, Sendable {
    var primary: SIMD3<Float>
    var secondary: SIMD3<Float>
}
