import AVFoundation
import CoreGraphics
import Foundation
import HaloCore
import ImageIO
import HaloRender
import Vision

/// Finds the kit's QR markers ("HALO:<id>") in fisheye camera frames with Apple's Vision framework.
/// A fisheye bends the QR's straight edges, so each frame is first cut into several ordinary (pinhole)
/// views; QR codes are read there and their corners mapped back to exact fisheye pixels.
public enum MarkerDetector {
    /// Virtual views as (yaw, pitch) in the camera's own frame, degrees; pitch positive = toward the
    /// image bottom (the ground near the vehicle).
    static let views: [(Double, Double)] = {
        // A grid of narrow views over everything below and around the horizon: zoomed in enough that a
        // small, distant code still has a few pixels per square.
        var v: [(Double, Double)] = []
        for pitch in [-8.0, 14, 36, 58] {
            for yaw in stride(from: -90.0, through: 90.0, by: 30) where !(pitch >= 58 && abs(yaw) > 60) { v.append((yaw, pitch)) }
        }
        return v
    }()
    static let viewSize = 1000
    static let viewFOV = 44.0

    /// Grayscale copy of an image (one byte per pixel).
    struct Gray {
        let width: Int, height: Int
        var pixels: [UInt8]
        init?(_ image: CGImage) {
            width = image.width; height = image.height
            pixels = [UInt8](repeating: 0, count: width * height)
            let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
                guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            if !ok { return nil }
        }
    }

    /// Fisheye pixel for each pixel of one virtual view (or ground tile).
    struct ViewMap {
        let mx: [Float], my: [Float]
        var n: Int = MarkerDetector.viewSize
        func sample(_ u: Double, _ v: Double) -> SIMD2<Double>? {
            guard u >= 0, v >= 0, u < Double(n - 1), v < Double(n - 1) else { return nil }
            let x0 = Int(u), y0 = Int(v), fx = Float(u - Double(x0)), fy = Float(v - Double(y0))
            func at(_ a: [Float]) -> Float {
                let i = y0 * n + x0
                return a[i] * (1 - fx) * (1 - fy) + a[i + 1] * fx * (1 - fy) + a[i + n] * (1 - fx) * fy + a[i + n + 1] * fx * fy
            }
            return SIMD2(Double(at(mx)), Double(at(my)))
        }
    }

    static func makeMap(yaw: Double, pitch: Double, focal: Double, cubic: Double, size: SIMD2<Double>) -> ViewMap {
        let n = viewSize
        let fp = Double(n) / 2 / tan(viewFOV * .pi / 360)
        let yw = yaw * .pi / 180, pt = pitch * .pi / 180
        var mx = [Float](repeating: 0, count: n * n), my = [Float](repeating: 0, count: n * n)
        for j in 0..<n {
            for i in 0..<n {
                var d = SIMD3((Double(i) - Double(n) / 2 + 0.5) / fp, (Double(j) - Double(n) / 2 + 0.5) / fp, 1)
                d = simd_normalize(d)
                // pitch about x (toward image-down), then yaw about y
                let y1 = d.y * cos(pt) + d.z * sin(pt), z1 = -d.y * sin(pt) + d.z * cos(pt)
                let x2 = d.x * cos(yw) + z1 * sin(yw), z2 = -d.x * sin(yw) + z1 * cos(yw)
                let th = acos(max(-1, min(1, z2)))
                let r = focal * th * (1 + cubic * th * th)
                let nn = (x2 * x2 + y1 * y1).squareRoot() + 1e-12
                mx[j * n + i] = Float(size.x / 2 + r * x2 / nn)
                my[j * n + i] = Float(size.y / 2 + r * y1 / nn)
            }
        }
        return ViewMap(mx: mx, my: my)
    }

    // MARK: Top-down ground tiles

    /// Ground tiles, metres: each covers `groundTile` square at `groundRes` per pixel, overlapping so a
    /// marker is always whole in at least one. Seen from straight above, every marker is a nearly square
    /// upright code (sheet top = image top), whatever the camera's angle.
    static let groundRes = 0.0025
    static let groundTile = 2.5
    static let groundStep = 1.9
    static let groundReach = 6.5

    /// A top-down map of one ground tile, through the starting calibration of one camera. Nil if the
    /// camera doesn't see enough of it.
    static func groundMap(_ cam: FisheyeCamera, x0: Double, z1: Double) -> ViewMap? {
        let n = Int(groundTile / groundRes)
        var mx = [Float](repeating: -1, count: n * n), my = [Float](repeating: -1, count: n * n)
        var seen = 0
        for j in 0..<n {
            for i in 0..<n {
                let p = SIMD3(x0 + (Double(i) + 0.5) * groundRes, 0, z1 - (Double(j) + 0.5) * groundRes)
                guard let px = cam.project(p), px.x >= 1, px.y >= 1, px.x < cam.size.x - 2, px.y < cam.size.y - 2,
                      simd_length(p - cam.position) < 9 else { continue }
                mx[j * n + i] = Float(px.x); my[j * n + i] = Float(px.y)
                seen += 1
            }
        }
        return seen > n * n / 6 ? ViewMap(mx: mx, my: my, n: n) : nil
    }

    /// Ground-tile maps for one camera, built once and reused for every frame.
    final class Maps: @unchecked Sendable {
        let maps: [ViewMap]
        init(camera cam: FisheyeCamera, body: (SIMD3<Float>, SIMD3<Float>)) {
            var origins: [(Double, Double)] = []
            var x = -MarkerDetector.groundReach
            while x < MarkerDetector.groundReach {
                var z = MarkerDetector.groundReach
                while z > -MarkerDetector.groundReach {
                    // Skip tiles entirely under the vehicle.
                    let inside = x >= Double(body.0.x) && x + MarkerDetector.groundTile <= Double(body.1.x)
                        && z <= Double(body.1.z) && z - MarkerDetector.groundTile >= Double(body.0.z)
                    if !inside { origins.append((x, z)) }
                    z -= MarkerDetector.groundStep
                }
                x += MarkerDetector.groundStep
            }
            var out = [ViewMap?](repeating: nil, count: origins.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: origins.count) { k in
                let m = MarkerDetector.groundMap(cam, x0: origins[k].0, z1: origins[k].1)
                lock.lock(); out[k] = m; lock.unlock()
            }
            maps = out.compactMap { $0 }
        }
        init(focal: Double, cubic: Double, size: SIMD2<Double>) {
            var out = [ViewMap?](repeating: nil, count: MarkerDetector.views.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: MarkerDetector.views.count) { k in
                let (yw, pt) = MarkerDetector.views[k]
                let m = MarkerDetector.makeMap(yaw: yw, pitch: pt, focal: focal, cubic: cubic, size: size)
                lock.lock(); out[k] = m; lock.unlock()
            }
            maps = out.map { $0! }
        }
    }

    /// Marker id -> its four corners (reading order) in fisheye pixels, top-left origin.
    public static func detect(in image: CGImage, focal: Double, cubic: Double) -> [Int: [SIMD2<Double>]] {
        let size = SIMD2(Double(image.width), Double(image.height))
        return detect(in: image, maps: Maps(focal: focal, cubic: cubic, size: size))
    }

    static func detect(in image: CGImage, maps: Maps) -> [Int: [SIMD2<Double>]] {
        guard let gray = Gray(image) else { return [:] }
        var found: [Int: (corners: [SIMD2<Double>], margin: Double)] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: maps.maps.count) { k in
            let map = maps.maps[k]
            let n = map.n
            // Resample the fisheye into this flat view (bilinear).
            var view = [UInt8](repeating: 0, count: n * n)
            gray.pixels.withUnsafeBufferPointer { src in
                for idx in 0..<(n * n) {
                    let x = map.mx[idx], y = map.my[idx]
                    guard x >= 0, y >= 0, x < Float(gray.width - 1), y < Float(gray.height - 1) else { continue }
                    let x0 = Int(x), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0)
                    let i = y0 * gray.width + x0
                    let v = Float(src[i]) * (1 - fx) * (1 - fy) + Float(src[i + 1]) * fx * (1 - fy)
                        + Float(src[i + gray.width]) * (1 - fx) * fy + Float(src[i + gray.width + 1]) * fx * fy
                    view[idx] = UInt8(min(255, max(0, v)))
                }
            }
            guard let cg = view.withUnsafeMutableBytes({ buf -> CGImage? in
                CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
            }) else { return }
            // HALO_MARKER_DEBUG=<folder> saves every flat view, for checking detection.
            if let dir = ProcessInfo.processInfo.environment["HALO_MARKER_DEBUG"],
               let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "\(dir)/view\(k)_\(image.width)_\(UInt(bitPattern: ObjectIdentifier(image).hashValue) % 1000).png") as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d)
            }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
            for obs in request.results ?? [] {
                guard let text = obs.payloadStringValue, let id = MarkerLayout.id(fromPayload: text) else { continue }
                // Vision: normalised, origin bottom-left. To view pixels (origin top-left), then to fisheye.
                let pts = [obs.topLeft, obs.topRight, obs.bottomRight, obs.bottomLeft].map {
                    (Double($0.x) * Double(n), (1 - Double($0.y)) * Double(n))
                }
                let mapped = pts.compactMap { map.sample($0.0, $0.1) }
                guard mapped.count == 4 else { continue }
                // Prefer the sighting nearest the middle of a view (least stretched).
                let margin = pts.map { min($0.0, $0.1, Double(n) - $0.0, Double(n) - $0.1) }.min() ?? 0
                lock.lock()
                if found[id] == nil || margin > found[id]!.margin { found[id] = (mapped, margin) }
                lock.unlock()
            }
        }
        return found.mapValues(\.corners)
    }

    // MARK: Whole calibration

    /// Detect, solve, then detect again through the solved settings (its top-down ground pictures are then
    /// nearly exact, so more markers read) and solve once more. The solver's priors stay the built-in
    /// profile's.
    public static func calibrate(frames: [CameraPosition: [CGImage]], start: VehicleProfile,
                                 markerPositions: [Int: SIMD2<Double>], markerSize: Double,
                                 progress: (@Sendable (Double) -> Void)? = nil) -> (MarkerSolver.Result, [MarkerObservation])? {
        guard let first = frames.values.first?.first else { return nil }
        let size = SIMD2(Double(first.width), Double(first.height))
        var detectWith = start
        var result: MarkerSolver.Result?
        var obs: [MarkerObservation] = []
        for round in 0..<2 {
            obs = observations(frames: frames, start: detectWith, progress: { p in progress?((Double(round) + p) / 2) })
            let r = MarkerSolver.solve(obs, start: start, imageSize: size, markerPositions: markerPositions, markerSize: markerSize)
            result = r
            detectWith = r.profile
        }
        return result.map { ($0, obs) }
    }

    // MARK: Reading a clip

    /// Still frames from one camera's first file, at these times (seconds).
    public static func frames(from url: URL, at times: [Double]) async -> [CGImage] {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        var out: [CGImage] = []
        for t in times {
            if let (img, _) = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) { out.append(img) }
        }
        return out
    }

    /// Detects markers in several frames per camera and keeps the median corners of markers seen in at
    /// least half the frames (steadier than one frame).
    public static func observations(frames: [CameraPosition: [CGImage]], start: VehicleProfile,
                                    progress: (@Sendable (Double) -> Void)? = nil) -> [MarkerObservation] {
        var out: [MarkerObservation] = []
        let total = Double(frames.values.reduce(0) { $0 + $1.count })
        var done = 0.0
        for (cam, imgs) in frames.sorted(by: { $0.key < $1.key }) {
            guard let first = imgs.first, let pose = start.cameras[cam] else { continue }
            let size = SIMD2(Double(first.width), Double(first.height))
            let scale = size.x / 960
            let model = FisheyeCamera(camera: cam, yaw: Double(pose.yaw), pitch: Double(pose.pitch), roll: Double(pose.roll),
                                      position: SIMD3(Double(pose.position.x), Double(pose.position.y), Double(pose.position.z)),
                                      focal: Double(pose.focalAt960 ?? start.focalAt960) * scale,
                                      cubic: Double(pose.cubic ?? start.cubic),
                                      center: SIMD2(Double(pose.principalPoint.x), Double(pose.principalPoint.y)) * scale,
                                      size: size)
            let maps = Maps(camera: model, body: (start.bodyMin, start.bodyMax))
            var per: [Int: [[SIMD2<Double>]]] = [:]
            for img in imgs {
                for (id, c) in detect(in: img, maps: maps) { per[id, default: []].append(c) }
                done += 1
                progress?(done / max(total, 1))
            }
            for (id, list) in per where list.count >= max(1, imgs.count / 2) {
                let med = (0..<4).map { j -> SIMD2<Double> in
                    let xs = list.map { $0[j].x }.sorted(), ys = list.map { $0[j].y }.sorted()
                    return SIMD2(xs[xs.count / 2], ys[ys.count / 2])
                }
                out.append(MarkerObservation(camera: cam, marker: id, corners: med))
            }
        }
        return out
    }
}
