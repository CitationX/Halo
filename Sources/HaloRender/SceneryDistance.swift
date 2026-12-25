import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import HaloCore
import simd

/// A small grayscale copy of one camera frame, for measuring (not for display).
public struct LumaImage: Sendable {
    public let width: Int
    public let height: Int
    /// Full-frame width the camera model is defined for (the video's own width).
    public let sourceWidth: Int
    public let sourceHeight: Int
    let pixels: [UInt8]

    /// Quarter-size luma from a BGRA video frame. Shrunk with Accelerate (fast in any build); the shrink
    /// also blurs, on purpose, so small differences in sharpness and calibration between cameras count less.
    public init?(pixelBuffer pb: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let sw = CVPixelBufferGetWidth(pb), sh = CVPixelBufferGetHeight(pb)
        let w = sw / 4, h = sh / 4
        var src = vImage_Buffer(data: base, height: vImagePixelCount(sh), width: vImagePixelCount(sw),
                                rowBytes: CVPixelBufferGetBytesPerRow(pb))
        var small = [UInt8](repeating: 0, count: w * h * 4)
        var out = [UInt8](repeating: 0, count: w * h)
        let ok = small.withUnsafeMutableBytes { sbuf -> Bool in
            var dst = vImage_Buffer(data: sbuf.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            guard vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError else { return false }
            return out.withUnsafeMutableBytes { obuf -> Bool in
                var gray = vImage_Buffer(data: obuf.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w)
                // BGRA -> luma (Rec. 601): weights for B, G, R, A, scaled by 256.
                let coeffs: [Int16] = [29, 150, 77, 0]
                return vImageMatrixMultiply_ARGB8888ToPlanar8(&dst, &gray, coeffs, 256, nil, 0, vImage_Flags(kvImageNoFlags)) == kvImageNoError
            }
        }
        guard ok else { return nil }
        self.init(width: w, height: h, sourceWidth: sw, sourceHeight: sh, pixels: out)
    }

    /// Quarter-size luma from a still image (tools and tests).
    public init?(cgImage img: CGImage) {
        let sw = img.width, sh = img.height, w = sw / 4, h = sh / 4
        var out = [UInt8](repeating: 0, count: w * h)
        let ok = out.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(width: w, height: h, sourceWidth: sw, sourceHeight: sh, pixels: out)
    }

    init(width: Int, height: Int, sourceWidth: Int, sourceHeight: Int, pixels: [UInt8]) {
        self.width = width; self.height = height; self.sourceWidth = sourceWidth; self.sourceHeight = sourceHeight
        self.pixels = pixels
    }

    /// Bilinear sample at normalised image coordinates (0…1, origin top-left).
    func sample(_ uv: SIMD2<Float>) -> Float {
        let x = uv.x * Float(width - 1), y = uv.y * Float(height - 1)
        let x0 = Int(x), y0 = Int(y)
        guard x0 >= 0, y0 >= 0, x0 < width - 1, y0 < height - 1 else { return -1 }
        let fx = x - Float(x0), fy = y - Float(y0)
        let i = y0 * width + x0
        let a = Float(pixels[i]), b = Float(pixels[i + 1]), c = Float(pixels[i + width]), d = Float(pixels[i + width + 1])
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }
}

/// Finds, at each corner where two cameras overlap, how far away the scenery is, by trying distances
/// and keeping the one at which both cameras' pictures agree best. Distant mountains then line up
/// as distant, and a car beside the truck as near.
public enum SceneryDistance {
    /// The four corner overlaps, in the order the shader takes them, with their centre azimuth (degrees).
    public static let corners: [(CameraPosition, CameraPosition, Float)] = [
        (.frontCenter, .sideLeft, -50), (.frontCenter, .sideRight, 50),
        (.rearCenter, .sideLeft, -130), (.rearCenter, .sideRight, 130),
    ]
    /// Print the match score for every candidate distance (tools only).
    nonisolated(unsafe) public static var debug = false
    public static let candidates: [Float] = [6, 10, 16, 25, 40, 65, 120, 300, 1000]

    public struct Estimate: Sendable {
        /// Metres for each corner (front-left, front-right, rear-left, rear-right); nil where unsure.
        public var distances: [Float?]
    }

    /// One measurement from the current frames of each camera.
    public static func estimate(frames: [CameraPosition: LumaImage], profile: VehicleProfile, eyeHeight: Float) -> Estimate {
        let eye = SIMD3<Float>(0, eyeHeight, 0)
        var result: [Float?] = []
        for (a, b, az0) in corners {
            guard let ia = frames[a], let ib = frames[b],
                  let ca = CameraModel(a, profile: profile, image: ia), let cb = CameraModel(b, profile: profile, image: ib) else {
                result.append(nil); continue
            }
            // Directions around the corner, from a little below the horizon to well above it.
            var dirs: [SIMD3<Float>] = []
            for az in stride(from: az0 - 14, through: az0 + 14, by: 2) {
                for el in stride(from: Float(-4), through: 12, by: 1.6) {
                    let A = az * .pi / 180, E = el * .pi / 180
                    dirs.append(SIMD3(sin(A) * cos(E), sin(E), cos(A) * cos(E)))
                }
            }
            var scores: [Float] = []
            for D in candidates {
                var va: [Float] = [], vb: [Float] = []
                va.reserveCapacity(dirs.count); vb.reserveCapacity(dirs.count)
                for d in dirs {
                    let p = bowlPoint(eye: eye, d: d, R: D)
                    guard !blocked(ca.position, p, profile), !blocked(cb.position, p, profile),
                          let ua = ca.project(p), let ub = cb.project(p) else { continue }
                    let sa = ia.sample(ua), sb = ib.sample(ub)
                    if sa < 0 || sb < 0 { continue }
                    va.append(sa); vb.append(sb)
                }
                scores.append(va.count >= 40 ? ncc(va, vb) : -1)
            }
            if debug { print("  \(a.rawValue)/\(b.rawValue): " + zip(candidates, scores).map { "\(Int($0)):\(String(format: "%.2f", $1))" }.joined(separator: " ")) }
            guard let top = scores.indices.max(by: { scores[$0] < scores[$1] }) else { result.append(nil); continue }
            // Where the score levels off (distant scenery), take the farthest distance that's about as good.
            let best = scores.indices.last(where: { $0 >= top && scores[$0] >= scores[top] - 0.015 }) ?? top
            let spread = scores[top] - (scores.filter { $0 > -1 }.min() ?? scores[top])
            // Only trust a clear answer: enough agreement, and distances that make a difference.
            result.append(scores[top] > 0.5 && spread > 0.04 ? candidates[best] : nil)
        }
        return Estimate(distances: result)
    }

    static func bowlPoint(eye: SIMD3<Float>, d: SIMD3<Float>, R: Float) -> SIMD3<Float> {
        if d.y < -1e-5 {
            let g = eye + (eye.y / -d.y) * d
            if simd_length(SIMD2(g.x, g.z)) <= R { return g }
        }
        let dxz = max(simd_length(SIMD2(d.x, d.z)), 1e-4)
        return eye + (R / dxz) * d
    }

    static func blocked(_ cam: SIMD3<Float>, _ p: SIMD3<Float>, _ profile: VehicleProfile) -> Bool {
        var c = cam
        let lo = profile.bodyMin, hi = profile.bodyMax
        if all(c .> lo) && all(c .< hi) { c.z = c.z < 0 ? lo.z - 0.02 : hi.z + 0.02 }
        for f: Float in [0.08, 0.2, 0.4, 0.7] {
            let q = c + f * (p - c)
            if all(q .> lo) && all(q .< hi) { return true }
        }
        return false
    }

    static func ncc(_ a: [Float], _ b: [Float]) -> Float {
        let n = Float(a.count)
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var sab: Float = 0, saa: Float = 0, sbb: Float = 0
        for i in a.indices {
            let x = a[i] - ma, y = b[i] - mb
            sab += x * y; saa += x * x; sbb += y * y
        }
        return saa > 1 && sbb > 1 ? sab / (saa * sbb).squareRoot() : -1
    }

    /// The same fisheye model as the shader, on the CPU.
    struct CameraModel {
        let position: SIMD3<Float>
        let x, y, z: SIMD3<Float>
        let focal, cubic, maxR: Float
        let w, h: Float
        let center: SIMD2<Float>
        let stretch: SIMD2<Float>
        let skew: Float

        init?(_ cam: CameraPosition, profile: VehicleProfile, image: LumaImage) {
            guard let pose = profile.cameras[cam] else { return nil }
            (x, y, z) = VehicleProfile.axes(for: cam, pose: pose)
            position = pose.position
            w = Float(image.sourceWidth); h = Float(image.sourceHeight)
            let scale = w / 960
            focal = (pose.focalAt960 ?? profile.focalAt960) * scale
            cubic = pose.cubic ?? profile.cubic
            maxR = w / 2 * 0.97
            center = pose.principalPoint * scale
            stretch = simd_max(pose.stretch, SIMD2(repeating: 0.2))
            skew = pose.skew
        }

        func project(_ p: SIMD3<Float>) -> SIMD2<Float>? {
            let d = simd_normalize(p - position)
            let cx = simd_dot(d, x), cy = simd_dot(d, y), cz = simd_dot(d, z)
            let theta = acos(max(-1, min(1, cz)))
            if theta >= 100 * .pi / 180 { return nil }
            let r = focal * theta * (1 + cubic * theta * theta)
            if r >= maxR * 0.95 { return nil }
            let len = (cx * cx + cy * cy).squareRoot()
            let dir = len > 1e-6 ? SIMD2(cx, cy) / len : .zero
            var o = dir * r
            let oy = o.y / stretch.y
            o = SIMD2((o.x - skew * oy) / stretch.x, oy)   // same touch-up as the renderer
            let uv = (SIMD2(w, h) * 0.5 + center + o) / SIMD2(w, h)
            return (uv.x > 0.02 && uv.y > 0.02 && uv.x < 0.98 && uv.y < 0.98) ? uv : nil
        }
    }
}

/// Eases measured distances in over time. Where a measurement is unsure, drifts slowly back to the
/// fallback (the Scenery distance setting), so a far value from open country doesn't linger in town.
public final class SceneryDistanceSmoother: @unchecked Sendable {
    public private(set) var current: SIMD4<Float>

    public init(fallback: Float) {
        current = SIMD4(repeating: fallback)
    }

    public func reset(to fallback: Float) { current = SIMD4(repeating: fallback) }

    /// `rate`: how far to move toward a confident measurement (0…1) per update.
    public func update(_ e: SceneryDistance.Estimate, fallback: Float, rate: Float = 0.35, drift: Float = 0.06) {
        for i in 0..<4 {
            let target: Float, r: Float
            if i < e.distances.count, let d = e.distances[i] { target = d; r = rate } else { target = fallback; r = drift }
            current[i] = exp(log(current[i]) + (log(max(target, 1)) - log(current[i])) * r)
        }
    }
}
