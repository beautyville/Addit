import Metal
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// host LIB OUT.png SIDE SPAN HALO TIME [DX DY] — the plus on a SIDE canvas,
// its face SPAN of the width tip to tip, centred but for DX, DY (fractions).
struct PlusArgs { var centre: SIMD2<Float>; var unitsPerPixel: Float; var time: Float; var halo: Int32 }
let a = CommandLine.arguments
let side = Int(a[3])!
let device = MTLCreateSystemDefaultDevice()!
let library = try! device.makeLibrary(URL: URL(fileURLWithPath: a[1]))
let pipeline = try! device.makeComputePipelineState(function: library.makeFunction(name: "plusKernel")!)
let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
desc.usage = [.shaderWrite]
let texture = device.makeTexture(descriptor: desc)!
let span = Float(a[4])! * Float(side)
let dx = (a.count > 7 ? Float(a[7])! : 0) * Float(side), dy = (a.count > 8 ? Float(a[8])! : 0) * Float(side)
var args = PlusArgs(centre: SIMD2(Float(side) / 2 + dx, Float(side) / 2 + dy), unitsPerPixel: 1.2 / span,
                    time: Float(a[6])!, halo: Int32(a[5])!)
let queue = device.makeCommandQueue()!
let buffer = queue.makeCommandBuffer()!
let encoder = buffer.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setTexture(texture, index: 0)
encoder.setBytes(&args, length: MemoryLayout<PlusArgs>.stride, index: 0)
encoder.dispatchThreads(MTLSize(width: side, height: side, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
encoder.endEncoding()
buffer.commit()
buffer.waitUntilCompleted()
var raw = [UInt8](repeating: 0, count: side * side * 4)
texture.getBytes(&raw, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: CGDataProvider(data: Data(raw) as CFData)!, decode: nil, shouldInterpolate: true,
                    intent: .defaultIntent)!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
