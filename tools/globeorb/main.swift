// The playing-track globe, off the phone: runs the app's own `GlobeMotion`,
// `GlobeFrame` and `Globe.metal` and writes contact sheets of what the
// tracklist would show — at the true 3x size, beside a mocked row in the
// app's own fonts, on its dark and light grounds — plus what a frame costs
// the GPU and the CPU. Development only; see preview.sh.
//
//   main <Globe.metallib> <out dir> <app source dir>
//
// globe-poses.png: the globe at 24pt beside a mocked row, playing, dark ground
// then light, in the standard colours and an orange-and-teal album's; across
// it, the row's place on an 874pt screen — 100pt down, a quarter, the middle,
// three quarters, 780pt down.
// globe-hits.png: at twice the true size, every 1/30 s: the frames after a
// kick (top), after a snare (middle), and half a second of a busy bar (bottom).

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
let outDir = URL(fileURLWithPath: arguments[2])
let appDir = URL(fileURLWithPath: arguments[3])

let device = MTLCreateSystemDefaultDevice()!
let library = try! device.makeLibrary(URL: URL(fileURLWithPath: arguments[1]))
let renderer = GlobeRenderer(device: device, library: library, pixelFormat: .bgra8Unorm)!
let queue = device.makeCommandQueue()!
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

let scale: CGFloat = 3
/// Inter Regular's stems at the numbers' 12pt, measured off the font.
let numberStroke: CGFloat = 1.08
let diameter: CGFloat = 24

struct Ground {
    var color: CGColor
    /// `UIColor.secondaryLabel` on this ground: the numbers' grey.
    var ink: SIMD4<Float>
    var title: CGColor
    var halo: Bool
}
let dark = Ground(color: CGColor(srgbRed: 18 / 255, green: 18 / 255, blue: 18 / 255, alpha: 1),
                  ink: SIMD4(235 / 255, 235 / 255, 245 / 255, 0.6),
                  title: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), halo: true)
let light = Ground(color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                   ink: SIMD4(60 / 255, 60 / 255, 67 / 255, 0.6),
                   title: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), halo: false)
let albums: [PlasmaOrbColors] = [
    .standard,
    PlasmaOrbColors(primary: SIMD3(0.95, 0.55, 0.15), secondary: SIMD3(0.10, 0.60, 0.65)),
]

func font(_ name: String, _ size: CGFloat) -> CTFont {
    let url = appDir.appendingPathComponent("\(name).otf")
    let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as! [CTFontDescriptor])[0]
    return CTFontCreateWithFontDescriptor(descriptor, size, nil)
}
let titleFont = font("Inter-Medium", 17)
let captionFont = font("Inter-Regular", 12)

// MARK: - The globe, drawn

/// The canvas's side, as `GlobeBeatOrb.canvas` has it.
func canvasSide(_ diameter: CGFloat) -> CGFloat { (diameter * 1.12 + numberStroke + 2).rounded(.up) }

/// The globe's centre on screen for a row `y` points down, from the screen's
/// middle (y up): it sits 30.7pt in, centred on the number's text.
func place(rowAt y: CGFloat) -> SIMD2<Float> {
    SIMD2(Float(30.7 - 402.0 / 2), Float(874.0 / 2 - y))
}

func frame(_ motion: GlobeMotion, at offset: SIMD2<Float>, ground: Ground, colors: PlasmaOrbColors,
           pixelScale: CGFloat, side: Int) -> GlobeFrame {
    GlobeFrame(motion: motion, orientation: globeOrientation(seenAt: offset),
               radius: Float(diameter / 2 * pixelScale), halfWidth: Float(numberStroke / 2 * pixelScale),
               center: SIMD2(Float(side) / 2, Float(side) / 2), ink: ground.ink, colors: colors, halo: ground.halo)
}

func texture(side: Int) -> MTLTexture {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side,
                                                              mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    return device.makeTexture(descriptor: descriptor)!
}

/// The globe as `motion` has it, drawn at `zoom` × the true 3x.
func globe(_ motion: GlobeMotion, at offset: SIMD2<Float>, ground: Ground, colors: PlasmaOrbColors,
           zoom: CGFloat = 1) -> CGImage {
    let pixelScale = scale * zoom
    let side = Int((canvasSide(diameter) * pixelScale).rounded())
    let target = texture(side: side)
    let commandBuffer = queue.makeCommandBuffer()!
    renderer.encode(commandBuffer, into: target,
                    frame: frame(motion, at: offset, ground: ground, colors: colors, pixelScale: pixelScale, side: side))
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    target.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                   space: srgb, bitmapInfo: CGBitmapInfo(rawValue: info),
                   provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)!
}

// MARK: - Sheets

/// A sheet `columns` × `rows` cells of `cell` points at `pixelScale`, drawn by
/// `draw` with each cell's origin (bottom left, y up) and its place.
func sheet(columns: Int, rows: Int, cell: CGSize, pixelScale: CGFloat = scale, name: String,
           draw: (CGContext, CGPoint, _ column: Int, _ row: Int) -> Void) {
    let width = Int(CGFloat(columns) * cell.width * pixelScale)
    let height = Int(CGFloat(rows) * cell.height * pixelScale)
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: pixelScale, y: pixelScale)
    for row in 0..<rows {
        for column in 0..<columns {
            draw(context, CGPoint(x: CGFloat(column) * cell.width, y: CGFloat(rows - 1 - row) * cell.height),
                 column, row)
        }
    }
    let url = outDir.appendingPathComponent(name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    print("  wrote \(name)")
}

func text(_ string: String, _ font: CTFont, _ color: CGColor, at point: CGPoint, in context: CGContext) {
    let attributed = NSAttributedString(string: string, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
    context.textPosition = point
    CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
}

/// The width of a "3" in the numbers' font: the globe centres on its text.
let numberWidth: CGFloat = {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "3", attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): captionFont,
    ]))
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
}()

/// A track row as the album page lays it out: 60pt tall, the number column
/// 24pt wide from 20pt in, the name 12pt after it — with the globe in the
/// number's place, centred on its text.
func drawRow(_ context: CGContext, at origin: CGPoint, size: CGSize, ground: Ground, image: CGImage) {
    context.setFillColor(ground.color)
    context.fill(CGRect(origin: origin, size: size))
    let center = CGPoint(x: origin.x + 20 + numberWidth / 2, y: origin.y + size.height / 2)
    let side = canvasSide(diameter)
    context.draw(image, in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
    let nameX = origin.x + 20 + 24 + 12
    text("Blue Hour, Take 4", titleFont, ground.title, at: CGPoint(x: nameX, y: origin.y + 32), in: context)
    let grey = CGColor(srgbRed: CGFloat(ground.ink.x), green: CGFloat(ground.ink.y), blue: CGFloat(ground.ink.z),
                       alpha: CGFloat(ground.ink.w))
    text("4.2 MB", captionFont, grey, at: CGPoint(x: nameX, y: origin.y + 14), in: context)
}

/// `motion` played on for `seconds` with no hits: the core swirling, the
/// faint ripples landing.
func playing(_ seconds: Float, from start: GlobeMotion = GlobeMotion(), loudness: Float = 0.6) -> GlobeMotion {
    var motion = start
    for _ in 0..<Int(seconds * 60) {
        motion.advance(elapsed: 1 / 60, playing: true, calm: false, hits: [], loudness: loudness)
    }
    return motion
}

// MARK: - Poses

let rowsDown: [CGFloat] = [100, 218, 437, 655, 780]
let warm = playing(1.5)
print("▸ Poses")
sheet(columns: rowsDown.count, rows: 4, cell: CGSize(width: 150, height: 60), name: "globe-poses.png") {
    context, origin, column, row in
    let ground = row < 2 ? dark : light
    let colors = albums[row % 2]
    let image = globe(warm, at: place(rowAt: rowsDown[column]), ground: ground, colors: colors)
    drawRow(context, at: origin, size: CGSize(width: 150, height: 60), ground: ground, image: image)
}

// MARK: - Hits

/// Every 1/30 s for `count` frames from a warmed-up globe, with `hits` landing
/// on the frames given (60 a second).
func strip(count: Int, hits: [Int: [TransientEvent]]) -> [GlobeMotion] {
    var motion = playing(1.0, loudness: 0.5)
    var shots: [GlobeMotion] = []
    for frame in 0..<(count * 2) {
        motion.advance(elapsed: 1 / 60, playing: true, calm: false, hits: hits[frame] ?? [], loudness: 0.5)
        if frame % 2 == 0 { shots.append(motion) }
    }
    return shots
}
let count = 14
let kick = TransientEvent(kind: .kick, time: 0, strength: 0.8)
let snare = TransientEvent(kind: .snare, time: 0, strength: 0.8)
let hat = TransientEvent(kind: .hat, time: 0, strength: 0.6)
let strips = [
    strip(count: count, hits: [0: [kick]]),
    strip(count: count, hits: [0: [snare]]),
    strip(count: count, hits: [0: [kick, hat], 8: [hat], 15: [snare, hat], 22: [hat]]),
]
print("▸ Hits")
let zoom: CGFloat = 2
let cell = canvasSide(diameter) + 4
sheet(columns: count, rows: strips.count, cell: CGSize(width: cell, height: cell), pixelScale: scale * zoom,
      name: "globe-hits.png") { context, origin, column, row in
    context.setFillColor(dark.color)
    context.fill(CGRect(x: origin.x, y: origin.y, width: cell, height: cell))
    let image = globe(strips[row][column], at: place(rowAt: 655), ground: dark, colors: albums[0], zoom: zoom)
    let side = canvasSide(diameter)
    context.draw(image, in: CGRect(x: origin.x + cell / 2 - side / 2, y: origin.y + cell / 2 - side / 2,
                                   width: side, height: side))
}

// MARK: - Time

let side = Int((canvasSide(diameter) * scale).rounded())
let target = texture(side: side)
var motion = playing(1)
var gpu = 0.0, cpu = 0.0
let runs = 300
for n in 0..<runs {
    let began = CACurrentMediaTime()
    motion.advance(elapsed: 1 / 60, playing: true, calm: false,
                   hits: n % 15 == 0 ? [n % 30 == 0 ? kick : snare, hat] : (n % 8 == 0 ? [hat] : []), loudness: 0.7)
    let built = frame(motion, at: place(rowAt: 300), ground: dark, colors: albums[0], pixelScale: scale, side: side)
    cpu += CACurrentMediaTime() - began
    let commandBuffer = queue.makeCommandBuffer()!
    renderer.encode(commandBuffer, into: target, frame: built)
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    gpu += commandBuffer.gpuEndTime - commandBuffer.gpuStartTime
}
print(String(format: "▸ A frame: %.3f ms of GPU at %d px (carry and draw), %.3f ms of CPU to set it up (Mac, -O); %d ripples at the end",
             gpu / Double(runs) * 1000, side, cpu / Double(runs) * 1000, motion.ripples.count))
