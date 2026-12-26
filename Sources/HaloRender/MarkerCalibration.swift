import Foundation
import HaloCore
import simd

// Printed-marker calibration: where the QR markers go around the vehicle, and the solver that fits each
// camera (angles, position and its own lens) so the known marker corners land where they were seen.

/// The marker kit layout. The vehicle is boxed in by four tape lines on the ground: FRONT and REAR lines
/// touching the bumpers, LEFT and RIGHT lines touching the outside of the tyres. Each marker sits at a
/// measured distance from those lines, its top edge (arrow) toward the front.
/// Vehicle frame: x right, y up, z forward, metres, origin on the ground in the middle of the box.
public enum MarkerLayout {
    public struct Spot: Sendable {
        public let id: Int
        public let name: String
        /// Placement, as printed on the marker's page.
        public let how: String
        let position: @Sendable (_ L: Double, _ S: Double) -> SIMD2<Double>
    }

    /// Box size per vehicle: L = front line to rear line (published length), S = centre to the outside
    /// of the tyres.
    public static let box: [String: (length: Double, halfWidth: Double)] = [
        "R1S": (5.100, 1.00), "R1T": (5.514, 1.00), "R2": (4.722, 0.93),
    ]

    /// QR payload: "HALO:<id>". Anything else is ignored.
    public static func payload(_ id: Int) -> String { "HALO:\(id)" }
    public static func id(fromPayload s: String) -> Int? {
        guard s.hasPrefix("HALO:"), let n = Int(s.dropFirst(5)), spots.indices.contains(n) else { return nil }
        return n
    }

    public static let spots: [Spot] = [
        Spot(id: 0, name: "Front centre", how: "120 cm in front of the FRONT line, on the centre line") { L, _ in [0, L / 2 + 1.20] },
        Spot(id: 1, name: "Front-left corner", how: "80 cm in front of the FRONT line, 60 cm outside the LEFT line") { L, S in [-(S + 0.60), L / 2 + 0.80] },
        Spot(id: 2, name: "Front-right corner", how: "80 cm in front of the FRONT line, 60 cm outside the RIGHT line") { L, S in [S + 0.60, L / 2 + 0.80] },
        Spot(id: 3, name: "Left, front", how: "100 cm outside the LEFT line, 130 cm back from the FRONT line") { L, S in [-(S + 1.00), L / 2 - 1.30] },
        Spot(id: 4, name: "Left, rear", how: "100 cm outside the LEFT line, 130 cm forward of the REAR line") { L, S in [-(S + 1.00), -L / 2 + 1.30] },
        Spot(id: 5, name: "Right, front", how: "100 cm outside the RIGHT line, 130 cm back from the FRONT line") { L, S in [S + 1.00, L / 2 - 1.30] },
        Spot(id: 6, name: "Right, rear", how: "100 cm outside the RIGHT line, 130 cm forward of the REAR line") { L, S in [S + 1.00, -L / 2 + 1.30] },
        Spot(id: 7, name: "Rear-left corner", how: "80 cm behind the REAR line, 60 cm outside the LEFT line") { L, S in [-(S + 0.60), -L / 2 - 0.80] },
        Spot(id: 8, name: "Rear-right corner", how: "80 cm behind the REAR line, 60 cm outside the RIGHT line") { L, S in [S + 0.60, -L / 2 - 0.80] },
        Spot(id: 9, name: "Rear centre", how: "120 cm behind the REAR line, on the centre line") { L, _ in [0, -L / 2 - 1.20] },
        Spot(id: 10, name: "Front-left outer corner", how: "160 cm in front of the FRONT line, 130 cm outside the LEFT line") { L, S in [-(S + 1.30), L / 2 + 1.60] },
        Spot(id: 11, name: "Front-right outer corner", how: "160 cm in front of the FRONT line, 130 cm outside the RIGHT line") { L, S in [S + 1.30, L / 2 + 1.60] },
        Spot(id: 12, name: "Rear-left outer corner", how: "160 cm behind the REAR line, 130 cm outside the LEFT line") { L, S in [-(S + 1.30), -L / 2 - 1.60] },
        Spot(id: 13, name: "Rear-right outer corner", how: "160 cm behind the REAR line, 130 cm outside the RIGHT line") { L, S in [S + 1.30, -L / 2 - 1.60] },
        Spot(id: 14, name: "Left, far", how: "200 cm outside the LEFT line, halfway between the FRONT and REAR lines") { _, S in [-(S + 2.00), 0] },
        Spot(id: 15, name: "Right, far", how: "200 cm outside the RIGHT line, halfway between the FRONT and REAR lines") { _, S in [S + 2.00, 0] },
    ]

    /// Marker centres (x, z) for a vehicle, optionally with the user's own box measurements.
    public static func positions(vehicle: String, length: Double? = nil, halfWidth: Double? = nil) -> [Int: SIMD2<Double>] {
        let b = box[vehicle] ?? box["R1S"]!
        let L = length ?? b.length, S = halfWidth ?? b.halfWidth
        return Dictionary(uniqueKeysWithValues: spots.map { ($0.id, $0.position(L, S)) })
    }

    /// Ground corners of a marker's QR symbol in reading order: top-left, top-right, bottom-right,
    /// bottom-left, with the sheet's top toward the front of the vehicle.
    public static func corners(center: SIMD2<Double>, size: Double, yaw: Double = 0) -> [SIMD3<Double>] {
        let h = size / 2
        let local: [SIMD2<Double>] = [[-h, h], [h, h], [h, -h], [-h, -h]]   // (x right, z forward)
        let c = cos(yaw), s = sin(yaw)
        return local.map { p in
            SIMD3(center.x + p.x * c - p.y * s, 0, center.y + p.x * s + p.y * c)
        }
    }

    /// Seams and the markers both of their cameras should see.
    public static let seamMarkers: [(CameraPosition, CameraPosition, [Int])] = [
        (.frontCenter, .sideLeft, [1, 10]), (.frontCenter, .sideRight, [2, 11]),
        (.rearCenter, .sideLeft, [7, 12]), (.rearCenter, .sideRight, [8, 13]),
    ]
}

/// One sighting: a marker's four QR corners in one camera, in that camera's full-resolution pixels
/// (origin top-left, y down), in reading order.
public struct MarkerObservation: Sendable {
    public var camera: CameraPosition
    public var marker: Int
    public var corners: [SIMD2<Double>]
    public init(camera: CameraPosition, marker: Int, corners: [SIMD2<Double>]) {
        self.camera = camera; self.marker = marker; self.corners = corners
    }
}

/// Fisheye camera model in Double, matching the renderer's shader (without the hand touch-up).
public struct FisheyeCamera: Sendable {
    public var x, y, z: SIMD3<Double>
    public var position: SIMD3<Double>
    public var focal: Double, cubic: Double
    public var center: SIMD2<Double>          // principal-point offset from the image centre (px)
    public var size: SIMD2<Double>             // image size (px)

    public init(camera: CameraPosition, yaw: Double, pitch: Double, roll: Double, position: SIMD3<Double>,
                focal: Double, cubic: Double, center: SIMD2<Double>, size: SIMD2<Double>) {
        let f0: SIMD3<Double>, r0: SIMD3<Double>
        switch camera {
        case .frontCenter: (f0, r0) = ([0, 0, 1], [1, 0, 0])
        case .rearCenter: (f0, r0) = ([0, 0, -1], [-1, 0, 0])
        case .sideLeft: (f0, r0) = ([-1, 0, 0], [0, 0, 1])
        case .sideRight, .gearGuard: (f0, r0) = ([1, 0, 0], [0, 0, -1])
        }
        let rad = Double.pi / 180
        let p = pitch * rad, rl = roll * rad, yw = yaw * rad
        let down = SIMD3<Double>(0, -1, 0)
        let zz = f0 * cos(p) + down * sin(p)
        var yy = down * cos(p) - f0 * sin(p)
        var xx = r0
        (xx, yy) = (xx * cos(rl) + yy * sin(rl), -xx * sin(rl) + yy * cos(rl))
        func ry(_ v: SIMD3<Double>) -> SIMD3<Double> { [v.x * cos(yw) + v.z * sin(yw), v.y, -v.x * sin(yw) + v.z * cos(yw)] }
        x = ry(xx); y = ry(yy); z = ry(zz)
        self.position = position; self.focal = focal; self.cubic = cubic; self.center = center; self.size = size
    }

    /// Pixel where a vehicle-frame point appears, or nil if it's behind the lens (> 100° off axis).
    public func project(_ p: SIMD3<Double>) -> SIMD2<Double>? {
        let d = simd_normalize(p - position)
        let cx = simd_dot(d, x), cy = simd_dot(d, y), cz = simd_dot(d, z)
        let theta = acos(max(-1, min(1, cz)))
        if theta > 100 * .pi / 180 { return nil }
        let r = focal * theta * (1 + cubic * theta * theta)
        let n = (cx * cx + cy * cy).squareRoot() + 1e-12
        return size / 2 + center + SIMD2(cx, cy) / n * r
    }
}

/// Fits every camera's angles, position and lens (focal, curve, centre) to the marker sightings, with
/// the marker positions refined too, so a sheet a few cm off its mark doesn't skew the result.
public enum MarkerSolver {
    public struct Result: Sendable {
        public var profile: VehicleProfile
        /// Reprojection error per camera, pixels (RMS), and how many markers each camera saw.
        public var rms: [CameraPosition: Double]
        public var markersSeen: [CameraPosition: [Int]]
        /// Refined marker positions (x, z, yaw radians).
        public var markers: [Int: SIMD3<Double>]
        /// Plain-language problems worth fixing before trusting the result.
        public var warnings: [String]
    }

    static let cams: [CameraPosition] = [.frontCenter, .rearCenter, .sideLeft, .sideRight]
    static let perCam = 10   // yaw, pitch, roll, dx, dy, dz, ppx, ppy, focal, cubic

    /// - Parameters:
    ///   - start: the vehicle's built-in profile (starting guess; its positions are the nominal spots).
    ///   - imageSize: full-resolution camera image size.
    ///   - markerSize: printed QR symbol size, metres.
    public static func solve(_ obs: [MarkerObservation], start: VehicleProfile, imageSize: SIMD2<Double>,
                             markerPositions: [Int: SIMD2<Double>], markerSize: Double,
                             rejectOutliers: Bool = true) -> Result {
        let scale = imageSize.x / 960
        let mids = markerPositions.keys.sorted()
        // Starting vector.
        var x0: [Double] = []
        var f0: [Double] = [], k0: [Double] = []
        for c in cams {
            let p = start.cameras[c] ?? VehicleCameraPose(yaw: 0, pitch: 30, roll: 0, position: .zero)
            let f = Double(p.focalAt960 ?? start.focalAt960) * scale, k = Double(p.cubic ?? start.cubic)
            f0.append(f); k0.append(k)
            x0 += [Double(p.yaw), Double(p.pitch), Double(p.roll), 0, 0, 0,
                   Double(p.principalPoint.x) * scale, Double(p.principalPoint.y) * scale, f, k]
        }
        for m in mids { x0 += [markerPositions[m]!.x, markerPositions[m]!.y, 0] }
        let mBase = perCam * cams.count
        let mIndex = Dictionary(uniqueKeysWithValues: mids.enumerated().map { ($1, $0) })
        let nominal = cams.map { c -> SIMD3<Double> in
            let p = start.cameras[c]?.position ?? .zero
            return SIMD3(Double(p.x), Double(p.y), Double(p.z))
        }
        let useObs = obs.filter { mIndex[$0.marker] != nil && cams.contains($0.camera) }

        func camera(_ i: Int, _ x: [Double]) -> FisheyeCamera {
            let b = perCam * i
            return FisheyeCamera(camera: cams[i], yaw: x[b], pitch: x[b + 1], roll: x[b + 2],
                                 position: nominal[i] + SIMD3(x[b + 3], x[b + 4], x[b + 5]),
                                 focal: x[b + 8], cubic: x[b + 9], center: SIMD2(x[b + 6], x[b + 7]), size: imageSize)
        }

        // Residuals: observation pixels (robustly weighted later), then priors.
        func residuals(_ x: [Double]) -> [Double] {
            var r: [Double] = []
            r.reserveCapacity(useObs.count * 8 + mids.count * 3 + cams.count * 7)
            let models = (0..<cams.count).map { camera($0, x) }
            for o in useObs {
                let ci = cams.firstIndex(of: o.camera)!, mi = mBase + 3 * mIndex[o.marker]!
                let world = MarkerLayout.corners(center: SIMD2(x[mi], x[mi + 1]), size: markerSize, yaw: x[mi + 2])
                for (w, seen) in zip(world, o.corners) {
                    if let p = models[ci].project(w) { r += [p.x - seen.x, p.y - seen.y] } else { r += [200, 200] }
                }
            }
            for (j, m) in mids.enumerated() {
                let b = mBase + 3 * j
                r += [(x[b] - markerPositions[m]!.x) / 0.05, (x[b + 1] - markerPositions[m]!.y) / 0.05, x[b + 2] / (8 * .pi / 180)]
            }
            for i in 0..<cams.count {
                let b = perCam * i
                r += [x[b + 3] / 0.08, x[b + 4] / 0.08, x[b + 5] / 0.08,      // near the nominal mounting spot
                      x[b + 6] / (30 * scale), x[b + 7] / (30 * scale),       // lens centre near the image centre
                      (x[b + 8] - f0[i]) / (0.35 * f0[i]), (x[b + 9] - k0[i]) / 0.10]   // lens near the start, loosely
            }
            return r
        }

        let nObs = useObs.count * 8
        let x = levenbergMarquardt(x0, residuals: residuals, robustCount: nObs, robustScale: 2.0)

        // Report.
        let final = residuals(x)
        var perCamErr: [CameraPosition: [Double]] = [:]
        for (k, o) in useObs.enumerated() {
            for j in 0..<4 {
                let dx = final[k * 8 + 2 * j], dy = final[k * 8 + 2 * j + 1]
                perCamErr[o.camera, default: []].append((dx * dx + dy * dy).squareRoot())
            }
        }
        // A misread sighting (wrong spot, wrong corners) fits far worse than the rest: drop it and solve again.
        if rejectOutliers {
            let limit = 12 * scale
            let good = useObs.enumerated().filter { k, _ in
                (0..<4).map { j in (final[k * 8 + 2 * j] * final[k * 8 + 2 * j] + final[k * 8 + 2 * j + 1] * final[k * 8 + 2 * j + 1]).squareRoot() }.max()! < limit
            }.map(\.element)
            if good.count < useObs.count {
                var r = solve(good, start: start, imageSize: imageSize, markerPositions: markerPositions,
                              markerSize: markerSize, rejectOutliers: false)
                let n = useObs.count - good.count
                r.warnings.append("Ignored \(n) marker sighting\(n == 1 ? "" : "s") that didn't fit the others (likely misread).")
                return r
            }
        }
        let rms = perCamErr.mapValues { v in (v.map { $0 * $0 }.reduce(0, +) / Double(v.count)).squareRoot() }
        var seen: [CameraPosition: [Int]] = [:]
        for o in useObs { seen[o.camera, default: []].append(o.marker) }
        seen = seen.mapValues { Array(Set($0)).sorted() }

        var warnings: [String] = []
        for c in cams where (seen[c]?.count ?? 0) < 2 {
            warnings.append("\(c.displayName) camera found \(seen[c]?.count ?? 0) marker\(seen[c]?.count == 1 ? "" : "s"); it needs at least 2, so it keeps its starting settings.")
        }
        for (a, b, hint) in MarkerLayout.seamMarkers {
            let shared = Set(seen[a] ?? []).intersection(seen[b] ?? [])
            if shared.isEmpty {
                warnings.append("No marker seen by both \(a.displayName) and \(b.displayName) cameras; that seam may stay a little off. Marker \(hint.map(String.init).joined(separator: " or ")) should show in both: check it lies flat and isn't in glare or deep shadow.")
            }
        }
        for (c, e) in rms where e > 4 * scale {
            warnings.append(String(format: "%@ camera fits loosely (%.1f px). A marker may be off its mark or mis-measured.", c.displayName, e))
        }

        var profile = start
        for (i, c) in cams.enumerated() where (seen[c]?.count ?? 0) >= 2 {
            let b = perCam * i
            var pose = start.cameras[c] ?? VehicleCameraPose(yaw: 0, pitch: 0, roll: 0, position: .zero)
            pose.yaw = Float(x[b]); pose.pitch = Float(x[b + 1]); pose.roll = Float(x[b + 2])
            let pos = nominal[i] + SIMD3(x[b + 3], x[b + 4], x[b + 5])
            pose.position = SIMD3(Float(pos.x), Float(pos.y), Float(pos.z))
            pose.principalPoint = SIMD2(Float(x[b + 6] / scale), Float(x[b + 7] / scale))
            pose.focalAt960 = Float(x[b + 8] / scale)
            pose.cubic = Float(x[b + 9])
            pose.stretch = [1, 1]; pose.skew = 0
            profile.cameras[c] = pose
        }
        profile.calibrated = true
        let markers = Dictionary(uniqueKeysWithValues: mids.enumerated().map { j, m in
            (m, SIMD3(x[mBase + 3 * j], x[mBase + 3 * j + 1], x[mBase + 3 * j + 2]))
        })
        return Result(profile: profile, rms: rms, markersSeen: seen, markers: markers, warnings: warnings)
    }

    /// Levenberg–Marquardt with a numeric Jacobian. The first `robustCount` residuals get a soft-L1
    /// weight (large outliers count less), like scipy's least_squares(loss="soft_l1").
    static func levenbergMarquardt(_ start: [Double], residuals: ([Double]) -> [Double],
                                   robustCount: Int, robustScale: Double, iterations: Int = 80) -> [Double] {
        func weighted(_ r: [Double]) -> [Double] {
            var w = r
            for i in 0..<min(robustCount, r.count) {
                let z = r[i] / robustScale
                // rho(z^2) = 2(sqrt(1+z^2)-1); use the equivalent residual sqrt(rho) * scale with sign.
                let rho = 2 * ((1 + z * z).squareRoot() - 1)
                w[i] = (r[i] >= 0 ? 1 : -1) * rho.squareRoot() * robustScale
            }
            return w
        }
        func cost(_ r: [Double]) -> Double { r.reduce(0) { $0 + $1 * $1 } }

        var x = start
        var r = weighted(residuals(x))
        var c = cost(r)
        var lambda = 1e-3
        let n = x.count
        for _ in 0..<iterations {
            // Jacobian (m x n), forward differences.
            let m = r.count
            var J = [Double](repeating: 0, count: m * n)
            for j in 0..<n {
                let h = 1e-6 * max(1, abs(x[j]))
                var xp = x; xp[j] += h
                let rp = weighted(residuals(xp))
                for i in 0..<m { J[i * n + j] = (rp[i] - r[i]) / h }
            }
            // Normal equations.
            var A = [Double](repeating: 0, count: n * n), g = [Double](repeating: 0, count: n)
            for i in 0..<m {
                let row = i * n, ri = r[i]
                for a in 0..<n {
                    let ja = J[row + a]
                    if ja == 0 { continue }
                    g[a] += ja * ri
                    for b in a..<n { A[a * n + b] += ja * J[row + b] }
                }
            }
            for a in 0..<n { for b in 0..<a { A[a * n + b] = A[b * n + a] } }
            var improved = false
            for _ in 0..<10 {
                var M = A
                for a in 0..<n { M[a * n + a] += lambda * max(A[a * n + a], 1e-9) }
                guard let step = solveLinear(M, g.map { -$0 }, n) else { lambda *= 10; continue }
                let xn = zip(x, step).map { $0 + $1 }
                let rn = weighted(residuals(xn))
                let cn = cost(rn)
                if cn < c {
                    let gain = (c - cn) / max(c, 1e-12)
                    x = xn; r = rn; c = cn
                    lambda = max(lambda / 3, 1e-9)
                    improved = true
                    if gain < 1e-10 { return x }
                    break
                }
                lambda *= 4
            }
            if !improved { break }
        }
        return x
    }

    /// Gaussian elimination with partial pivoting (n is small: under ~100).
    static func solveLinear(_ A: [Double], _ b: [Double], _ n: Int) -> [Double]? {
        var M = A, v = b
        for col in 0..<n {
            var piv = col, best = abs(M[col * n + col])
            for r in (col + 1)..<n where abs(M[r * n + col]) > best { best = abs(M[r * n + col]); piv = r }
            if best < 1e-14 { return nil }
            if piv != col {
                for k in 0..<n { M.swapAt(col * n + k, piv * n + k) }
                v.swapAt(col, piv)
            }
            let d = M[col * n + col]
            for r in (col + 1)..<n {
                let f = M[r * n + col] / d
                if f == 0 { continue }
                for k in col..<n { M[r * n + k] -= f * M[col * n + k] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for k in (r + 1)..<n { s -= M[r * n + k] * x[k] }
            x[r] = s / M[r * n + r]
        }
        return x
    }
}
