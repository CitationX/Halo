import CoreGraphics
import Foundation
import HaloCore
import HaloRender
import HaloUI
import ImageIO

// Marker calibration from the command line, for testing.
//   ggmarker kit <R1S|R1T|R2> <out.pdf> [marker mm]
//   ggmarker synth <R1S|R1T|R2> <out dir> [marker mm]   renders fake camera frames of the kit around a vehicle with
//                                               known settings, then detects and solves, and compares
//   ggmarker solve <drive folder> <clip MM_DD_YY_HHMMSS> <vehicle> [box length cm] [box width cm] [marker mm]

let a = CommandLine.arguments
func usage() -> Never {
    print("usage: ggmarker kit <vehicle> <out.pdf> [mm] | synth <vehicle> <outdir> | solve <drive> <clip> <vehicle> [lengthCm widthCm mm]")
    exit(1)
}
guard a.count >= 3 else { usage() }

func writePNG(_ img: CGImage, _ path: String) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
}

func report(_ r: MarkerSolver.Result, truth: VehicleProfile? = nil) {
    for cam in [CameraPosition.frontCenter, .rearCenter, .sideLeft, .sideRight] {
        guard let p = r.profile.cameras[cam] else { continue }
        var line = String(format: "%-11@ yaw %7.2f pitch %6.2f roll %6.2f pos (%.2f %.2f %.2f) f %.1f k %+.3f pp (%.1f %.1f)  rms %.2f px  markers %@",
                          cam.displayName, p.yaw, p.pitch, p.roll, p.position.x, p.position.y, p.position.z,
                          p.focalAt960 ?? r.profile.focalAt960, p.cubic ?? r.profile.cubic, p.principalPoint.x, p.principalPoint.y,
                          r.rms[cam] ?? .nan, (r.markersSeen[cam] ?? []).map(String.init).joined(separator: ","))
        if let t = truth?.cameras[cam] {
            line += String(format: "\n            truth yaw %7.2f pitch %6.2f roll %6.2f pos (%.2f %.2f %.2f) f %.1f k %+.3f pp (%.1f %.1f)",
                           t.yaw, t.pitch, t.roll, t.position.x, t.position.y, t.position.z,
                           t.focalAt960 ?? truth!.focalAt960, t.cubic ?? truth!.cubic, t.principalPoint.x, t.principalPoint.y)
        }
        print(line)
    }
    for w in r.warnings { print("WARNING:", w) }
}

switch a[1] {
case "kit":
    guard a.count >= 4 else { usage() }
    let mm = a.count > 4 ? Double(a[4]) ?? MarkerKit.defaultMarkerMM : MarkerKit.defaultMarkerMM
    try MarkerKit.pdf(vehicle: a[2], markerMM: mm).write(to: URL(fileURLWithPath: a[3]))
    print("wrote \(a[3])")

case "synth":
    guard a.count >= 4 else { usage() }
    let vehicle = a[2], outDir = a[3]
    try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let start = VehicleProfile.named(vehicle)
    // Truth: the built-in profile, moved around, with the front camera on its own, narrower-centred lens.
    var truth = start
    func nudge(_ c: CameraPosition, _ dy: Float, _ dp: Float, _ dr: Float, _ dpos: SIMD3<Float>, pp: SIMD2<Float> = .zero,
               f: Float? = nil, k: Float? = nil) {
        guard var p = truth.cameras[c] else { return }
        p.yaw += dy; p.pitch += dp; p.roll += dr; p.position += dpos; p.principalPoint = pp
        if let f { p.focalAt960 = f }; if let k { p.cubic = k }
        truth.cameras[c] = p
    }
    nudge(.frontCenter, 1.5, -2.0, 1.0, [0, 0.04, -0.03], pp: [4, -3], f: 470, k: -0.11)
    nudge(.rearCenter, -2.0, 3.0, -1.5, [0.02, -0.05, 0.02], pp: [-5, 2])
    nudge(.sideLeft, 3.0, -2.5, 2.0, [-0.03, 0.06, 0.05])
    nudge(.sideRight, -2.5, 2.0, -2.5, [0.02, -0.04, -0.06], pp: [3, 3])

    // Ground: grey with a little texture; white paper sheets with the QR codes.
    let markerSize = (a.count > 4 ? Double(a[4]) ?? 180 : 180) / 1000
    // Paper around the code: one Letter sheet for 180 mm, 2 x 2 sheets for larger codes.
    let sheet = markerSize > 0.2 ? SIMD2(0.432, 0.558) : SIMD2(0.216, 0.279)
    let pos = MarkerLayout.positions(vehicle: vehicle)
    let mods = Dictionary(uniqueKeysWithValues: MarkerLayout.spots.map { ($0.id, MarkerKit.modules($0.id)) })
    func ground(_ x: Double, _ z: Double) -> UInt8 {
        for (id, c) in pos {
            let dx = x - c.x, dz = z - c.y
            guard abs(dx) < sheet.x / 2, abs(dz) < sheet.y / 2 else { continue }
            let h = markerSize / 2
            guard abs(dx) < h, abs(dz) < h, let m = mods[id] else { return 235 }
            let n = Double(m.count)
            let col = Int((dx + h) / markerSize * n), row = Int((h - dz) / markerSize * n)
            return m[min(row, m.count - 1)][min(col, m.count - 1)] ? 25 : 235
        }
        let t = sin(x * 7.1) * cos(z * 5.3) + 0.5 * sin(x * 23 + z * 17)
        return UInt8(95 + 20 * t)
    }
    let W = 1920, H = 1536
    var frames: [CameraPosition: [CGImage]] = [:]
    for cam in [CameraPosition.frontCenter, .rearCenter, .sideLeft, .sideRight] {
        guard let p = truth.cameras[cam] else { continue }
        let sc = Double(W) / 960
        let model = FisheyeCamera(camera: cam, yaw: Double(p.yaw), pitch: Double(p.pitch), roll: Double(p.roll),
                                  position: SIMD3(Double(p.position.x), Double(p.position.y), Double(p.position.z)),
                                  focal: Double(p.focalAt960 ?? truth.focalAt960) * sc, cubic: Double(p.cubic ?? truth.cubic),
                                  center: SIMD2(Double(p.principalPoint.x), Double(p.principalPoint.y)) * sc,
                                  size: SIMD2(Double(W), Double(H)))
        var px = [UInt8](repeating: 0, count: W * H)
        DispatchQueue.concurrentPerform(iterations: H) { j in
            for i in 0..<W {
                let u = Double(i) + 0.5 - Double(W) / 2 - model.center.x, v = Double(j) + 0.5 - Double(H) / 2 - model.center.y
                let r = (u * u + v * v).squareRoot()
                var th = r / model.focal
                for _ in 0..<8 { th -= (model.focal * th * (1 + model.cubic * th * th) - r) / (model.focal * (1 + 3 * model.cubic * th * th)) }
                guard th < 98 * .pi / 180, th > 0 || r == 0 else { continue }
                let s = sin(th), c = cos(th)
                let dir = model.z * c + (r > 0 ? (model.x * (u / r) + model.y * (v / r)) * s : .zero)
                var g: UInt8 = 200   // sky
                if dir.y < -1e-4 {
                    let t = -model.position.y / dir.y
                    let hit = model.position + dir * t
                    g = ground(hit.x, hit.z)
                }
                px.withUnsafeMutableBufferPointer { $0[j * W + i] = g }
            }
        }
        let img = px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!.makeImage()!
        }
        writePNG(img, "\(outDir)/\(cam.rawValue).png")
        frames[cam] = [img]
    }
    let t0 = Date()
    guard let (r, obs) = MarkerDetector.calibrate(frames: frames, start: start, markerPositions: pos, markerSize: markerSize) else { exit(1) }
    print(String(format: "detected %d sightings (second pass), detect + solve twice in %.1f s", obs.count, Date().timeIntervalSince(t0)))
    report(r, truth: truth)
    try r.profile.calibrationJSON(name: "synthetic", method: "printed markers").write(to: URL(fileURLWithPath: "\(outDir)/solved.halocal"))

case "export-builtins":
    // Writes the code-defined profiles as .halocal files (to seed Sources/HaloRender/Profiles).
    for p in VehicleProfile.fallbacks {
        let method = p.calibrated ? "footage and lane lines (Dec 24, 2026 drives)" : "estimated from published dimensions; not yet calibrated"
        try p.calibrationJSON(name: "\(p.name) (built-in)", method: method).write(to: URL(fileURLWithPath: "\(a[2])/\(p.id).halocal"))
        print("wrote \(a[2])/\(p.id).halocal")
    }

case "solve":
    guard a.count >= 5 else { usage() }
    let recs = DriveScanner.scan(root: URL(fileURLWithPath: a[2]))
    guard let rec = recs.first(where: { $0.segments.contains { $0.timestampKey.hasPrefix(a[3]) } }),
          let seg = rec.segments.first(where: { $0.timestampKey.hasPrefix(a[3]) }) else { print("clip \(a[3]) not found"); exit(1) }
    let vehicle = a[4]
    let start = VehicleProfile.named(vehicle)
    let length = a.count > 5 ? Double(a[5]).map { $0 / 100 } : nil
    let half = a.count > 6 ? Double(a[6]).map { $0 / 200 } : nil
    let mm = a.count > 7 ? Double(a[7]) ?? MarkerKit.defaultMarkerMM : MarkerKit.defaultMarkerMM
    var frames: [CameraPosition: [CGImage]] = [:]
    let sem = DispatchSemaphore(value: 0)
    Task {
        for (cam, url) in seg.files { frames[cam] = await MarkerDetector.frames(from: url, at: [1.0, 2.5, 4.0, 5.5, 7.0]) }
        sem.signal()
    }
    sem.wait()
    guard let size = frames.values.first?.first.map({ SIMD2(Double($0.width), Double($0.height)) }) else { print("no frames"); exit(1) }
    _ = size
    guard let (r, obs) = MarkerDetector.calibrate(frames: frames, start: start,
                                                  markerPositions: MarkerLayout.positions(vehicle: vehicle, length: length, halfWidth: half),
                                                  markerSize: mm / 1000) else { print("no frames"); exit(1) }
    print("\(obs.count) sightings")
    report(r)
    let out = "build/marker-\(a[3]).halocal"
    try r.profile.calibrationJSON(name: "\(vehicle) markers", method: "printed markers").write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")

default: usage()
}
