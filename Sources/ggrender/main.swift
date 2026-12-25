import CoreGraphics
import Foundation
import HaloCore
import HaloRender
import ImageIO
import Metal
import MetalKit

// Renders the 360° view from still frames, for checking calibration without the app.
// Usage: ggrender <frames dir with frontCenter.png rearCenter.png sideLeft.png sideRight.png> <out.png>
//                 [yaw pitch fov] [profile groundRadius sharpness]

let a = CommandLine.arguments
guard a.count >= 3 else {
    print("usage: ggrender <framesDir> <out.png> [yaw pitch fov] [profile groundRadius sharpness]")
    exit(1)
}
func f(_ i: Int, _ d: Float) -> Float { a.count > i ? Float(a[i]) ?? d : d }
let view = SphereViewState(yaw: f(3, 0), pitch: f(4, -20), fov: f(5, 95))
var settings = SurroundSettings()
if a.count > 6 { settings.profile = VehicleProfile.named(a[6]) }
// HALO_CALIBRATION=/path/calibration.json renders with that calibration instead of the built-in one.
if let path = ProcessInfo.processInfo.environment["HALO_CALIBRATION"] {
    settings.profile = try settings.profile.applying(calibrationJSON: Data(contentsOf: URL(fileURLWithPath: path)))
}
settings.groundRadius = f(7, settings.groundRadius)
settings.seamSharpness = f(8, settings.seamSharpness)
settings.eyeHeight = f(9, settings.eyeHeight)   // 9th argument: viewpoint height (m)
// HALO_BIRDSEYE=1 renders the top-down view (fov sets the zoom).
settings.birdsEye = ProcessInfo.processInfo.environment["HALO_BIRDSEYE"] != nil
// HALO_EQUIRECT=1 renders the whole sphere as a 2:1 360° frame (use a 2:1 output).
settings.equirectangular = ProcessInfo.processInfo.environment["HALO_EQUIRECT"] != nil

let device = MTLCreateSystemDefaultDevice()!
let renderer = SphereRenderer(device: device)!
let loader = MTKTextureLoader(device: device)
var textures: [CameraPosition: MTLTexture] = [:]
for cam in SphereRenderer.cameraOrder {
    let url = URL(fileURLWithPath: a[1]).appendingPathComponent("\(cam.rawValue).png")
    if FileManager.default.fileExists(atPath: url.path) {
        textures[cam] = try loader.newTexture(URL: url, options: [.SRGB: false])
    }
}

// HALO_AUTODIST=1 measures the scenery distance at each corner from these frames, as the app does.
if ProcessInfo.processInfo.environment["HALO_AUTODIST"] != nil {
    var lumas: [CameraPosition: LumaImage] = [:]
    for cam in SphereRenderer.cameraOrder {
        let url = URL(fileURLWithPath: a[1]).appendingPathComponent("\(cam.rawValue).png")
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            lumas[cam] = LumaImage(cgImage: img)
        }
    }
    SceneryDistance.debug = ProcessInfo.processInfo.environment["HALO_AUTODIST"] == "debug"
    let t0 = Date()
    let e = SceneryDistance.estimate(frames: lumas, profile: settings.profile, eyeHeight: settings.eyeHeight)
    let ms = Date().timeIntervalSince(t0) * 1000
    let names = ["front-left", "front-right", "rear-left", "rear-right"]
    print("scenery distance (\(String(format: "%.0f", ms)) ms): " + zip(names, e.distances).map { "\($0) \($1.map { "\(Int($0)) m" } ?? "unsure")" }.joined(separator: ", "))
    let d = e.distances.map { $0 ?? settings.groundRadius }
    settings.sceneryCorners = SIMD4(d[0], d[1], d[2], d[3])
}

let width = settings.equirectangular ? 2048 : 1600, height = settings.equirectangular ? 1024 : 900
let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
td.usage = [.renderTarget, .shaderRead]
td.storageMode = .shared
let target = device.makeTexture(descriptor: td)!
let rpd = MTLRenderPassDescriptor()
rpd.colorAttachments[0].texture = target
rpd.colorAttachments[0].loadAction = .clear
rpd.colorAttachments[0].storeAction = .store
let cb = device.makeCommandQueue()!.makeCommandBuffer()!
let enc = cb.makeRenderCommandEncoder(descriptor: rpd)!
renderer.encode(into: enc, textures: textures, view: view, settings: settings, aspect: Float(width) / Float(height))
enc.endEncoding()
cb.commit()
cb.waitUntilCompleted()

var bytes = [UInt8](repeating: 0, count: width * height * 4)
target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("wrote \(a[2])")
