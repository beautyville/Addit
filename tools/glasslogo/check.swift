// The head-on check for GlassLogo.metal's brand marks — development only.
//
//   cd tools/glasslogo && ./check.sh
//
// Renders each mark square on and unlit (the file's colour and nothing else),
// and the logo's own file drawn by macOS the same size in the same place, and
// says how far apart they are: overlap of the two shapes, how far the outline
// is off on average, and the colour error inside. Then writes look.png: the
// marks lit, at a few turns, large and at the sizes the app draws them.

import AppKit
import Metal
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let library = try! MTLCreateSystemDefaultDevice()!.makeLibrary(URL: URL(fileURLWithPath: args[1]))
let device = library.device
let queue = device.makeCommandQueue()!
let pipeline = try! device.makeComputePipelineState(function: library.makeFunction(name: "glassLogoCheckKernel")!)

struct LogoCheck { var shape: Int32; var flat: Int32; var samples: Int32; var yaw: Float; var pitch: Float; var fill: Float }

/// Premultiplied RGBA, row 0 at the top.
func render(_ c: LogoCheck, side: Int) -> [UInt8] {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
    d.usage = [.shaderWrite, .shaderRead]
    let tex = device.makeTexture(descriptor: d)!
    let buf = queue.makeCommandBuffer()!
    let enc = buf.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pipeline)
    enc.setTexture(tex, index: 0)
    var c = c
    enc.setBytes(&c, length: MemoryLayout<LogoCheck>.stride, index: 0)
    enc.dispatchThreadgroups(MTLSize(width: (side + 7) / 8, height: (side + 7) / 8, depth: 1),
                             threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    enc.endEncoding()
    buf.commit()
    buf.waitUntilCompleted()
    var px = [UInt8](repeating: 0, count: side * side * 4)
    px.withUnsafeMutableBytes { tex.getBytes($0.baseAddress!, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0) }
    return px
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

/// The file drawn by macOS: its width `fill` of the picture, its centre in the middle.
struct Logo { let file: String; let box: CGFloat; let cx: CGFloat; let cy: CGFloat; let w: CGFloat }
// the centres and widths GlassLogoData.h was baked with (kLogo*File, kLogo*Width)
let logos = [Logo(file: "src/drive.svg", box: 192, cx: 95.9995, cy: 95.00044, w: 166.1713),
             Logo(file: "src/onedrive.svg", box: 48, cx: 24.00029, cy: 23.03754, w: 47.99942)]

func reference(_ logo: Logo, side: Int, fill: CGFloat) -> [UInt8] {
    // CoreSVG reads Drive's mask by luminance whatever its mask-type says; the
    // mask is one opaque fill, so white is the same mask read either way
    var text = try! String(contentsOfFile: logo.file, encoding: .utf8)
    text = text.replacingOccurrences(of: "fill=\"#b43333\"", with: "fill=\"#ffffff\"")
    let image = NSImage(data: text.data(using: .utf8)!)!
    var px = [UInt8](repeating: 0, count: side * side * 4)
    px.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let s = fill * CGFloat(side) / logo.w
        // CG is y-up; the file is y-down: place the file's top at the picture's top
        let x = CGFloat(side) / 2 - logo.cx * s
        let yTop = CGFloat(side) / 2 - logo.cy * s
        let rect = CGRect(x: x, y: CGFloat(side) - yTop - logo.box * s, width: logo.box * s, height: logo.box * s)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: rect)
        NSGraphicsContext.current = nil
    }
    return px     // CGContext memory is row 0 at the top
}

let side = args.count > 2 ? Int(args[2])! : 400
let fill: Float = 0.8
for (i, logo) in logos.enumerated() {
    let a = render(LogoCheck(shape: Int32(i), flat: 1, samples: 4, yaw: 0, pitch: 0, fill: fill), side: side)
    let b = reference(logo, side: side, fill: CGFloat(fill))
    var inA = 0, inB = 0, both = 0, n = 0, over8 = 0, maxE = 0.0, sumE = 0.0, covA = 0.0, covB = 0.0
    for k in stride(from: 0, to: a.count, by: 4) {
        let aa = Double(a[k + 3]) / 255, ab = Double(b[k + 3]) / 255
        covA += aa; covB += ab
        let ia = aa > 0.5, ib = ab > 0.5
        inA += ia ? 1 : 0; inB += ib ? 1 : 0; both += ia && ib ? 1 : 0
        if aa > 0.99 && ab > 0.99 {
            var e = 0.0
            for ch in 0..<3 { e = max(e, abs(Double(a[k + ch]) / aa - Double(b[k + ch]) / ab)) }
            sumE += e; n += 1; maxE = max(maxE, e); over8 += e > 8 ? 1 : 0
        }
    }
    // where they differ: red where only one covers, grey by colour error
    var diff = [UInt8](repeating: 255, count: a.count)
    for k in stride(from: 0, to: a.count, by: 4) {
        let aa = Double(a[k + 3]) / 255, ab = Double(b[k + 3]) / 255
        if (aa > 0.5) != (ab > 0.5) { diff[k] = 255; diff[k + 1] = 0; diff[k + 2] = 0 }
        else if aa > 0.99 && ab > 0.99 {
            var e = 0.0
            for ch in 0..<3 { e = max(e, abs(Double(a[k + ch]) / aa - Double(b[k + ch]) / ab)) }
            let g = UInt8(max(0, 255 - min(255, e * 20))); diff[k] = g; diff[k + 1] = g; diff[k + 2] = g
        }
        // print a few samples of the error inside
    }
    if args.count > 3 {
        let img = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: sRGB,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                          provider: CGDataProvider(data: Data(diff) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "diff-\(i).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
        // colours at a few points: render vs file
        for (fx, fy) in [(0.5, 0.25), (0.3, 0.7), (0.7, 0.7), (0.5, 0.85), (0.2, 0.55), (0.8, 0.55)] {
            let k = (Int(fy * Double(side)) * side + Int(fx * Double(side))) * 4
            print("   at (\(fx), \(fy)): render \(a[k]) \(a[k+1]) \(a[k+2]) \(a[k+3])   file \(b[k]) \(b[k+1]) \(b[k+2]) \(b[k+3])")
        }
    }
    // the outline's length, from the reference's edge pixels (partly covered)
    var edge = 0.0
    for k in stride(from: 3, to: b.count, by: 4) where b[k] > 12 && b[k] < 243 { edge += 1 }
    print(String(format: "%@  %d px: overlap %.5f, outline off by %+.3f px on average (cover %.0f vs %.0f), colour inside mean %.2f max %.0f, %d of %d over 8",
                 ["drive", "onedrive"][i], side, Double(both) / Double(inA + inB - both),
                 (covA - covB) / max(edge, 1), covA, covB, sumE / Double(n), maxE, over8, n))
}

// look.png: lit, turned; big, then at the sizes the app draws them
let turns: [(Float, Float)] = [(0, 0), (0.35, 0.10), (-0.7, 0.16), (0.7, -0.12), (1.3, 0.05), (2.6, 0.1)]
let big = 260, pad = 12
let small = [57, 75, 120, 148]   // toolbar cloud/Drive-ish, a 3× toolbar canvas, menu, access prompt
let W = pad + turns.count * (big + pad), H = pad + 2 * (big + pad) + 2 * (small.max()! + pad)
let sheet = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)); sheet.fill(CGRect(x: 0, y: 0, width: W, height: H))
sheet.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.96, alpha: 1))
sheet.fill(CGRect(x: 0, y: 0, width: W, height: pad + small.max()! + pad / 2))
func put(_ px: [UInt8], _ s: Int, _ x: Int, _ yTop: Int) {
    let img = CGImage(width: s, height: s, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: s * 4, space: sRGB,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    sheet.draw(img, in: CGRect(x: x, y: H - yTop - s, width: s, height: s))
}
for i in 0..<2 {
    for (j, t) in turns.enumerated() {
        put(render(LogoCheck(shape: Int32(i), flat: 0, samples: 3, yaw: t.0, pitch: t.1, fill: 0.84), side: big),
            big, pad + j * (big + pad), pad + i * (big + pad))
    }
    var x = pad
    for s in small {
        for t in [turns[0], turns[2]] {
            put(render(LogoCheck(shape: Int32(i), flat: 0, samples: 2, yaw: t.0, pitch: t.1, fill: 0.80), side: s),
                s, x, pad + 2 * (big + pad) + i * (small.max()! + pad))
            x += s + pad
        }
    }
}
let out = URL(fileURLWithPath: "look.png")
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, sheet.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote look.png")
