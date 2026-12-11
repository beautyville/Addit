import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
// MARK: - Randomness

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

// MARK: - Covers

typealias RGB = (r: Double, g: Double, b: Double)

func hsb(_ h: Double, _ s: Double, _ v: Double) -> RGB {
    let h6 = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
    let c = v * s, x = c * (1 - abs(h6.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
    let (r, g, b): (Double, Double, Double) = switch Int(h6) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
    }
    return (r + m, g + m, b + m)
}

func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
    (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
}

/// Full-size render. Draws exactly as many values from `rng` as the 96px
/// preview does, so every later cover keeps the preview's parameters, and
/// takes its grain from a generator seeded off that stream.
func makeCover(side _: Int, noise: Double, rng: inout SplitMix, _ scene: (Double, Double) -> RGB) -> CGImage {
    for _ in 0..<(96 * 96) { _ = Double.random(in: -1...1, using: &rng) }
    var grain = SplitMix(state: rng.state ^ 0xA5A5_5A5A_D1CE_F00D)
    let side = BIG
    var pixels = [UInt8](repeating: 255, count: side * side * 4)
    for y in 0..<side {
        for x in 0..<side {
            let c = scene((Double(x) + 0.5) / Double(side), (Double(y) + 0.5) / Double(side))
            let n = noise * 0.6 * Double.random(in: -1...1, using: &grain)
            let i = (y * side + x) * 4
            pixels[i] = UInt8(max(0, min(1, c.r + n)) * 255)
            pixels[i + 1] = UInt8(max(0, min(1, c.g + n)) * 255)
            pixels[i + 2] = UInt8(max(0, min(1, c.b + n)) * 255)
        }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(
        width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
    )!
}
/// One random cover, drawn from the kinds real libraries are made of.
func randomCover(rng: inout SplitMix) -> CGImage {
    let side = 96
    let hue = Double.random(in: 0..<1, using: &rng)
    let kind = Double.random(in: 0..<1, using: &rng)
    // A centred disc or a block, for the "mark" on a sleeve.
    let cx = Double.random(in: 0.3...0.7, using: &rng), cy = Double.random(in: 0.3...0.7, using: &rng)
    let radius = Double.random(in: 0.12...0.35, using: &rng)
    let inMark: (Double, Double) -> Bool = { x, y in hypot(x - cx, y - cy) < radius }

    switch kind {
    case ..<0.20: // Flat colour field with a small light or dark block.
        let field = hsb(hue, .random(in: 0.55...1, using: &rng), .random(in: 0.5...1, using: &rng))
        let block: RGB = Bool.random(using: &rng) ? (0.95, 0.95, 0.93) : (0.05, 0.05, 0.06)
        let top = Double.random(in: 0.6...0.8, using: &rng)
        return makeCover(side: side, noise: 0.02, rng: &rng) { _, y in y > top ? block : field }
    case ..<0.40: // Dark sleeve, coloured mark of any size.
        let dark = hsb(hue, .random(in: 0...0.3, using: &rng), .random(in: 0.03...0.14, using: &rng))
        let mark = hsb(.random(in: 0..<1, using: &rng), .random(in: 0.6...1, using: &rng), .random(in: 0.6...1, using: &rng))
        return makeCover(side: side, noise: 0.03, rng: &rng) { x, y in inMark(x, y) ? mark : dark }
    case ..<0.55: // Photo: a gradient between two neighbouring hues.
        let spread = Double.random(in: -0.1...0.1, using: &rng)
        let s = Double.random(in: 0.3...0.8, using: &rng)
        let a = hsb(hue, s, .random(in: 0.2...0.6, using: &rng))
        let b = hsb(hue + spread, s * 0.8, .random(in: 0.5...0.95, using: &rng))
        return makeCover(side: side, noise: 0.06, rng: &rng) { _, y in mix(a, b, y) }
    case ..<0.65: // Two-tone split, unrelated hues.
        let a = hsb(hue, .random(in: 0.5...1, using: &rng), .random(in: 0.4...1, using: &rng))
        let b = hsb(.random(in: 0..<1, using: &rng), .random(in: 0.5...1, using: &rng), .random(in: 0.4...1, using: &rng))
        let split = Double.random(in: 0.3...0.7, using: &rng)
        return makeCover(side: side, noise: 0.02, rng: &rng) { x, _ in x < split ? a : b }
    case ..<0.75: // Pale sleeve, coloured mark.
        let pale = hsb(.random(in: 0.08...0.15, using: &rng), .random(in: 0...0.1, using: &rng), .random(in: 0.88...1, using: &rng))
        let mark = hsb(hue, .random(in: 0.5...1, using: &rng), .random(in: 0.4...0.9, using: &rng))
        return makeCover(side: side, noise: 0.02, rng: &rng) { x, y in inMark(x, y) ? mark : pale }
    case ..<0.85: // Earthy and muted: browns, tans, olives.
        let earth = Double.random(in: 0.04...0.2, using: &rng)
        let a = hsb(earth, .random(in: 0.25...0.6, using: &rng), .random(in: 0.2...0.45, using: &rng))
        let b = hsb(earth + 0.03, .random(in: 0.2...0.5, using: &rng), .random(in: 0.45...0.75, using: &rng))
        return makeCover(side: side, noise: 0.07, rng: &rng) { x, y in mix(a, b, (x + y) / 2) }
    case ..<0.95: // Greyscale photo.
        let lo = Double.random(in: 0.05...0.5, using: &rng), hi = Double.random(in: 0.5...0.95, using: &rng)
        return makeCover(side: side, noise: 0.08, rng: &rng) { x, y in
            let v = lo + (hi - lo) * (0.5 + 0.5 * sin(x * 5 + y * 3))
            return (v, v, v)
        }
    default: // Pastel field.
        let field = hsb(hue, .random(in: 0.15...0.35, using: &rng), .random(in: 0.88...1, using: &rng))
        return makeCover(side: side, noise: 0.02, rng: &rng) { _, _ in field }
    }
}

// MARK: - Sheet

let tile = 64, gap = 6, padding = 28, heading = 34

let BIG = 1200
import ImageIO
import UniformTypeIdentifiers
let out = CommandLine.arguments[1]
var rng = SplitMix(state: 7)
for i in 0..<60 {
    let image = randomCover(rng: &rng)
    let url = URL(fileURLWithPath: out).appendingPathComponent(String(format: "cover-%02d.jpg", i))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    CGImageDestinationFinalize(dest)
}
print("wrote 60")
