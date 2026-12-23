import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import HaloCore
import ImageIO
import MapKit
import SwiftUI
import UniformTypeIdentifiers

/// Makes and caches the small pictures in the clip list: a video frame and a map snippet.
/// Kept in memory and in the Caches folder, so a big drive only pays the cost once.
actor ThumbnailService {
    static let shared = ThumbnailService()

    enum Kind: String { case frame, map }

    private let memory = NSCache<NSString, CGImageBox>()
    private let limiter = AsyncLimiter(limit: 3)
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private let folder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("HaloThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func image(_ kind: Kind, for recording: Recording, location: Coordinate?) async -> CGImage? {
        guard let source = Self.sourceFile(for: recording) else { return nil }
        if kind == .map && location == nil { return nil }
        let key = Self.cacheKey(kind, source: source, location: location)
        if let hit = memory.object(forKey: key as NSString) { return hit.image }
        if let running = inFlight[key] { return await running.value }

        let file = folder.appendingPathComponent(key + ".jpg")
        let task = Task<CGImage?, Never> { [limiter] in
            if let cached = Self.readJPEG(file) { return cached }
            await limiter.wait()
            defer { Task { await limiter.signal() } }
            let made: CGImage?
            switch kind {
            case .frame: made = await Self.makeFrame(source)
            case .map: made = await Self.makeMap(location!)
            }
            if let made { Self.writeJPEG(made, to: file) }
            return made
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { memory.setObject(CGImageBox(result), forKey: key as NSString) }
        return result
    }

    /// Front camera if there is one, otherwise whichever camera the clip has.
    static func sourceFile(for rec: Recording) -> URL? {
        guard let seg = rec.segments.first else { return nil }
        return seg.files[.frontCenter] ?? seg.primaryFile
    }

    static func cacheKey(_ kind: Kind, source: URL, location: Coordinate?) -> String {
        var text = kind.rawValue + "|" + source.path
        if kind == .map, let l = location { text += "|\(l.latitude),\(l.longitude)" }
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// A frame two seconds in, cropped to the middle of the fisheye circle (the road ahead).
    static func makeFrame(_ url: URL) async -> CGImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.maximumSize = CGSize(width: 480, height: 384)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        guard let full = try? await gen.image(at: CMTime(seconds: 2, preferredTimescale: 600)).image else { return nil }
        let w = CGFloat(full.width), h = CGFloat(full.height)
        // Keep a 3:2 window from the centre, a little above the middle where the road and horizon are.
        let cw = w * 0.62, ch = cw * 2 / 3
        let crop = CGRect(x: (w - cw) / 2, y: max(0, h * 0.40 - ch / 2), width: cw, height: ch).integral
        return full.cropping(to: crop) ?? full
    }

    /// A small map around the clip's location with a pin in the middle.
    static func makeMap(_ loc: Coordinate) async -> CGImage? {
        let center = CLLocationCoordinate2D(latitude: loc.latitude, longitude: loc.longitude)
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, latitudinalMeters: 700, longitudinalMeters: 700)
        options.size = CGSize(width: 120, height: 120)
        #if os(iOS)
        options.traitCollection = UITraitCollection(displayScale: 2)
        #endif
        options.pointOfInterestFilter = .excludingAll
        guard let snap = try? await MKMapSnapshotter(options: options).start() else { return nil }
        #if os(macOS)
        guard let base = snap.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        #else
        guard let base = snap.image.cgImage else { return nil }
        #endif
        let scale = CGFloat(base.width) / options.size.width
        guard let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return base }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        let p = snap.point(for: center)
        let pin = CGPoint(x: p.x * scale, y: CGFloat(base.height) - p.y * scale)   // CG origin is bottom-left
        let r = 7 * scale
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: pin.x - r - 2 * scale, y: pin.y - r - 2 * scale, width: (r + 2 * scale) * 2, height: (r + 2 * scale) * 2))
        ctx.setFillColor(CGColor(red: 1.0, green: 0.62, blue: 0.10, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: pin.x - r, y: pin.y - r, width: r * 2, height: r * 2))
        return ctx.makeImage()
    }

    static func readJPEG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func writeJPEG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }
}

final class CGImageBox: NSObject {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// Lets at most `limit` thumbnail jobs run at once.
actor AsyncLimiter {
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) { self.limit = limit }

    func wait() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func signal() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }
}

/// Shows a thumbnail once it's ready, with a quiet placeholder until then.
struct ThumbnailImage: View {
    let kind: ThumbnailService.Kind
    let recording: Recording
    let location: Coordinate?
    var placeholderSymbol: String = "film"
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: placeholderSymbol)
                    .foregroundStyle(.tertiary)
            }
        }
        .clipped()
        .task(id: "\(recording.id)|\(location?.latitude ?? 0)") {
            let img = await ThumbnailService.shared.image(kind, for: recording, location: location)
            withAnimation(.easeOut(duration: 0.2)) { image = img }
        }
    }
}
