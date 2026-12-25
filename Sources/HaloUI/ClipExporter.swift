import AVFoundation
import CoreImage
import Foundation
import HaloCore

/// What to put in an exported video.
struct ExportOptions: Equatable {
    enum Layout: Hashable {
        /// All cameras where they sit on the vehicle.
        case allCameras
        /// One camera, full frame.
        case single(CameraPosition)
    }

    enum Range: Hashable {
        case whole
        /// From `before` seconds ahead of the trigger to `after` seconds past it.
        case aroundTrigger(before: Double, after: Double)
        /// A trimmed part of the clip, in seconds from its start.
        case custom(start: Double, end: Double)
    }

    var layout: Layout = .allCameras
    var range: Range = .whole
    var showOverlay = true
}

/// Renders a recording into one shareable MP4.
///
/// Each camera becomes a track in a composition; a custom compositor draws every output frame:
/// the cameras in their places plus a bar with the date, a running clock and the location.
final class ClipExporter {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    let recording: Recording
    let metadata: RecordingMetadata?
    let options: ExportOptions
    private var session: AVAssetExportSession?

    /// Stops an export in progress; `export` then throws CancellationError.
    func cancel() { session?.cancelExport() }

    init(recording: Recording, metadata: RecordingMetadata?, options: ExportOptions) {
        self.recording = recording
        self.metadata = metadata
        self.options = options
    }

    /// Exports to a temporary file and returns its URL. `progress` is called on the main thread (0...1).
    @MainActor
    func export(progress: @escaping (Double) -> Void) async throws -> URL {
        let built = try await buildComposition()
        let timeRange = exportRange(total: built.duration)

        let layout = Self.layout(for: options.layout, cameras: built.tracks.keys.sorted())
        let instruction = GridInstruction(
            timeRange: timeRange,
            tiles: layout.tiles.compactMap { tile in built.tracks[tile.camera].map { GridInstruction.Tile(trackID: $0, rect: tile.rect, label: tile.camera.displayName) } },
            renderSize: layout.renderSize,
            barHeight: options.showOverlay ? layout.barHeight : 0,
            floatingStart: recording.floatingStart,
            subtitle: subtitle())

        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = GridCompositor.self
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.renderSize = layout.renderSize
        video.instructions = [instruction]

        guard let session = AVAssetExportSession(asset: built.composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure(message: "This device can't export video right now.")
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(fileName())
        try? FileManager.default.removeItem(at: url)
        session.outputURL = url
        session.outputFileType = .mp4
        session.videoComposition = video
        session.timeRange = timeRange
        session.shouldOptimizeForNetworkUse = true
        self.session = session

        let poll = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { poll.cancel() }

        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { done.resume() }
        }
        _ = built.sources   // keep the source assets alive until the export has finished
        switch session.status {
        case .completed:
            progress(1)
            return url
        case .cancelled:
            throw CancellationError()
        default:
            throw Failure(message: session.error?.localizedDescription ?? "The export didn't finish.")
        }
    }

    // MARK: Composition

    private struct Built {
        var composition: AVMutableComposition
        var tracks: [CameraPosition: CMPersistentTrackID]
        var duration: CMTime
        var sources: [AVURLAsset]
    }

    /// One video track per camera, segments laid end to end, gaps left empty.
    private func buildComposition() async throws -> Built {
        let wanted: [CameraPosition]
        switch options.layout {
        case .allCameras: wanted = recording.cameras
        case .single(let cam): wanted = [cam]
        }
        let comp = AVMutableComposition()
        var tracks: [CameraPosition: AVMutableCompositionTrack] = [:]
        for cam in wanted {
            tracks[cam] = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        }
        var cursor = CMTime.zero
        var sources: [AVURLAsset] = []
        for segment in recording.segments {
            var loaded: [CameraPosition: (AVAssetTrack, CMTimeRange)] = [:]
            for cam in wanted {
                guard let url = segment.files[cam] else { continue }
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                sources.append(asset)
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let range = try? await track.load(.timeRange) {
                    loaded[cam] = (track, range)
                }
            }
            let segDuration = loaded.values.map(\.1.duration).max() ?? .zero
            guard segDuration > .zero else { continue }
            for (cam, compTrack) in tracks {
                var inserted = CMTime.zero
                if let (track, range) = loaded[cam], (try? compTrack.insertTimeRange(range, of: track, at: cursor)) != nil {
                    inserted = range.duration
                }
                if inserted < segDuration {
                    compTrack.insertEmptyTimeRange(CMTimeRange(start: cursor + inserted, duration: segDuration - inserted))
                }
            }
            cursor = cursor + segDuration
        }
        guard cursor > .zero else { throw Failure(message: "Couldn't read the video files for this clip.") }
        return Built(composition: comp, tracks: tracks.mapValues(\.trackID), duration: cursor, sources: sources)
    }

    private func exportRange(total: CMTime) -> CMTimeRange {
        switch options.range {
        case .whole:
            return CMTimeRange(start: .zero, duration: total)
        case .aroundTrigger(let before, let after):
            guard let t = metadata?.triggerTime else { return CMTimeRange(start: .zero, duration: total) }
            let start = max(0, t - before)
            let end = min(total.seconds, t + after)
            return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                               end: CMTime(seconds: end, preferredTimescale: 600))
        case .custom(let s, let e):
            let start = max(0, min(s, total.seconds)), end = max(start + 0.1, min(e, total.seconds))
            return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                               end: CMTime(seconds: end, preferredTimescale: 600))
        }
    }

    private func subtitle() -> String {
        var parts = [recording.category.displayName]
        if let loc = metadata?.location {
            parts.append(String(format: "%.5f, %.5f", loc.latitude, loc.longitude))
        }
        if let tz = Format.utcOffset(metadata?.utcOffsetSeconds) { parts.append(tz) }
        return parts.joined(separator: "   ·   ")
    }

    private func fileName() -> String {
        let stamp = FloatingTime.formatter("yyyy-MM-dd HHmmss").string(from: recording.floatingStart)
        switch options.layout {
        case .allCameras: return "Halo \(stamp) all cameras.mp4"
        case .single(let cam): return "Halo \(stamp) \(cam.displayName.lowercased()).mp4"
        }
    }

    // MARK: Layout

    struct Layout {
        struct Tile { var camera: CameraPosition; var rect: CGRect }   // rect: top-left origin, pixels
        var renderSize: CGSize
        var barHeight: CGFloat
        var tiles: [Tile]
    }

    /// All cameras: left | front over rear | right, 640x512 tiles, 1920x1024 plus a 56 px bar.
    static func layout(for layout: ExportOptions.Layout, cameras: [CameraPosition]) -> Layout {
        switch layout {
        case .single(let cam):
            return Layout(renderSize: CGSize(width: 1440, height: 1152 + 56), barHeight: 56,
                          tiles: [.init(camera: cam, rect: CGRect(x: 0, y: 0, width: 1440, height: 1152))])
        case .allCameras:
            let w: CGFloat = 640, h: CGFloat = 512
            let spots: [CameraPosition: CGRect] = [
                .frontCenter: CGRect(x: w, y: 0, width: w, height: h),
                .rearCenter: CGRect(x: w, y: h, width: w, height: h),
                .sideLeft: CGRect(x: 0, y: h / 2, width: w, height: h),
                .sideRight: CGRect(x: 2 * w, y: h / 2, width: w, height: h),
                .gearGuard: CGRect(x: 0, y: 0, width: w * 0.5, height: h * 0.5),
            ]
            if cameras.count == 1, let only = cameras.first {
                return self.layout(for: .single(only), cameras: cameras)
            }
            return Layout(renderSize: CGSize(width: 3 * w, height: 2 * h + 56), barHeight: 56,
                          tiles: cameras.compactMap { cam in spots[cam].map { .init(camera: cam, rect: $0) } })
        }
    }
}

// MARK: - Compositor

/// What the compositor needs to draw each frame.
final class GridInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    struct Tile {
        var trackID: CMPersistentTrackID
        var rect: CGRect      // top-left origin
        var label: String
    }

    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let tiles: [Tile]
    let renderSize: CGSize
    let barHeight: CGFloat
    let floatingStart: Date
    let subtitle: String

    init(timeRange: CMTimeRange, tiles: [Tile], renderSize: CGSize, barHeight: CGFloat, floatingStart: Date, subtitle: String) {
        self.timeRange = timeRange
        self.tiles = tiles
        self.renderSize = renderSize
        self.barHeight = barHeight
        self.floatingStart = floatingStart
        self.subtitle = subtitle
        self.requiredSourceTrackIDs = tiles.map { NSNumber(value: $0.trackID) }
    }
}

final class GridCompositor: NSObject, AVVideoCompositing {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "halo.export.compositor")
    private var textCache: [String: CIImage] = [:]
    private static let clock = FloatingTime.formatter("EEE, MMM d, yyyy  ·  h:mm:ss a")

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            guard let instruction = request.videoCompositionInstruction as? GridInstruction,
                  let out = request.renderContext.newPixelBuffer() else {
                request.finish(with: ClipExporter.Failure(message: "Export frame failed."))
                return
            }
            let size = instruction.renderSize
            var image = CIImage(color: CIColor(red: 0.055, green: 0.067, blue: 0.086)).cropped(to: CGRect(origin: .zero, size: size))

            for tile in instruction.tiles {
                // CoreImage has its origin at the bottom left; tiles are laid out from the top.
                let r = CGRect(x: tile.rect.minX, y: size.height - tile.rect.maxY, width: tile.rect.width, height: tile.rect.height)
                if let buffer = request.sourceFrame(byTrackID: tile.trackID) {
                    let src = CIImage(cvPixelBuffer: buffer)
                    let scale = min(r.width / src.extent.width, r.height / src.extent.height)
                    let w = src.extent.width * scale, h = src.extent.height * scale
                    let placed = src
                        .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        .transformed(by: CGAffineTransform(translationX: r.midX - w / 2, y: r.midY - h / 2))
                    image = placed.composited(over: image)
                }
                if instruction.tiles.count > 1, let label = text(tile.label, size: 22, weight: "HelveticaNeue-Bold") {
                    let pad: CGFloat = 8
                    let bg = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.55))
                        .cropped(to: CGRect(x: r.minX + 10, y: r.maxY - label.extent.height - 2 * pad - 10,
                                            width: label.extent.width + 2 * pad, height: label.extent.height + 2 * pad))
                    image = bg.composited(over: image)
                    image = label.transformed(by: CGAffineTransform(translationX: bg.extent.minX + pad, y: bg.extent.minY + pad))
                        .composited(over: image)
                }
            }

            if instruction.barHeight > 0 {
                let bar = CIImage(color: CIColor(red: 0.10, green: 0.12, blue: 0.15)).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: instruction.barHeight))
                image = bar.composited(over: image)
                let accent = CIImage(color: CIColor(red: 0.961, green: 0.651, blue: 0.137))
                    .cropped(to: CGRect(x: 0, y: instruction.barHeight - 3, width: size.width, height: 3))
                image = accent.composited(over: image)
                let now = instruction.floatingStart.addingTimeInterval(request.compositionTime.seconds)
                if let clock = text(Self.clock.string(from: now), size: 26, weight: "HelveticaNeue-Bold") {
                    image = clock.transformed(by: CGAffineTransform(translationX: 20, y: (instruction.barHeight - clock.extent.height) / 2))
                        .composited(over: image)
                    if let sub = text(instruction.subtitle, size: 20, weight: "HelveticaNeue") {
                        image = sub.transformed(by: CGAffineTransform(translationX: 20 + clock.extent.width + 36,
                                                                      y: (instruction.barHeight - sub.extent.height) / 2))
                            .composited(over: image)
                    }
                }
                if let mark = text("Halo", size: 24, weight: "HelveticaNeue-Bold", amber: true) {
                    image = mark.transformed(by: CGAffineTransform(translationX: size.width - mark.extent.width - 20,
                                                                   y: (instruction.barHeight - mark.extent.height) / 2))
                        .composited(over: image)
                }
            }

            context.render(image, to: out, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpaceCreateDeviceRGB())
            request.finish(withComposedVideoFrame: out)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {}

    /// White (or amber) text as an image, cached (the clock changes once a second).
    private func text(_ string: String, size: CGFloat, weight: String, amber: Bool = false) -> CIImage? {
        let key = "\(string)|\(size)|\(weight)|\(amber)"
        if let hit = textCache[key] { return hit }
        guard let filter = CIFilter(name: "CITextImageGenerator") else { return nil }
        filter.setValue(string, forKey: "inputText")
        filter.setValue(weight, forKey: "inputFontName")
        filter.setValue(size, forKey: "inputFontSize")
        filter.setValue(1.0, forKey: "inputScaleFactor")
        guard var img = filter.outputImage else { return nil }
        // The generator draws black text on clear; tint it.
        let color = amber ? CIColor(red: 0.961, green: 0.651, blue: 0.137) : CIColor(red: 1, green: 1, blue: 1)
        img = CIImage(color: color).cropped(to: img.extent)
            .applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: img])
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        if textCache.count > 200 { textCache.removeAll() }
        textCache[key] = img
        return img
    }
}
