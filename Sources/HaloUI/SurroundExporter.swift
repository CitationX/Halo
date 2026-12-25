import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import HaloCore
import HaloRender
import Metal
import SwiftUI

/// The last 360° / Top view the user looked at, so Export can render "this view".
@MainActor
final class SurroundViewMemory: ObservableObject {
    static let shared = SurroundViewMemory()
    @Published var viewState = SphereViewState()
    @Published var birdsEye = false
}

/// Something the Export sheet can run.
protocol RecordingExporter: AnyObject {
    @MainActor func export(progress: @escaping (Double) -> Void) async throws -> URL
    func cancel()
}

extension ClipExporter: RecordingExporter {}

/// Renders the stitched surround view of a recording into a video, frame by frame on the GPU:
/// either the full sphere as a 360° (equirectangular) video for 360° players, or a flat video of a
/// 360° / Top view, held still or slowly circling the vehicle.
final class SurroundExporter: RecordingExporter {
    enum Kind {
        case sphere360
        case view(SphereViewState, birdsEye: Bool, orbit: Bool)
    }

    let recording: Recording
    let metadata: RecordingMetadata?
    let kind: Kind
    let range: ExportOptions.Range
    let showOverlay: Bool
    private var cancelled = false

    init(recording: Recording, metadata: RecordingMetadata?, kind: Kind, range: ExportOptions.Range, showOverlay: Bool) {
        self.recording = recording
        self.metadata = metadata
        self.kind = kind
        self.range = range
        self.showOverlay = showOverlay
    }

    func cancel() { cancelled = true }

    var outputSize: CGSize {
        switch kind {
        case .sphere360: return CGSize(width: 3840, height: 1920)
        case .view: return CGSize(width: 1920, height: 1080)
        }
    }

    @MainActor
    func export(progress: @escaping (Double) -> Void) async throws -> URL {
        // Everything that needs the main thread first: settings, the vehicle drawing.
        var settings = SurroundSettings()
        settings.profile = ProfileStore.shared.activeProfile
        let d = UserDefaults.standard
        settings.groundRadius = Float(d.object(forKey: "surround.groundRadius") as? Double ?? 14)
        settings.seamSharpness = Float(d.object(forKey: "surround.seamSharpness") as? Double ?? 4)
        settings.eyeHeight = Float(d.object(forKey: "surround.eyeHeight") as? Double ?? 1.6)
        let autoDistance = d.object(forKey: "surround.autoDistance") as? Bool ?? true
        var vehicleImage: CGImage?
        var view = SphereViewState()
        var orbit = false
        switch kind {
        case .sphere360:
            settings.equirectangular = true
        case .view(let v, let bird, let o):
            view = v
            orbit = o
            settings.birdsEye = bird
            if bird {
                let p = settings.profile
                let s = outputSize.height / (2 * CGFloat(v.birdsEyeHalfExtent))
                let renderer = ImageRenderer(content: VehicleTopView(vehicleID: p.id)
                    .frame(width: CGFloat(p.bodyMax.x - p.bodyMin.x) * s, height: CGFloat(p.bodyMax.z - p.bodyMin.z) * s))
                renderer.scale = 1
                vehicleImage = renderer.cgImage
            }
        }

        let job = Job(recording: recording, metadata: metadata, settings: settings, autoDistance: autoDistance && !settings.birdsEye,
                      view: view, orbit: orbit,
                      vehicle: vehicleImage, size: outputSize, range: timeRange(),
                      overlay: showOverlay && !settings.equirectangular, isCancelled: { [weak self] in self?.cancelled ?? true })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName())
        try? FileManager.default.removeItem(at: url)
        try await Task.detached(priority: .userInitiated) {
            try await job.run(to: url) { p in Task { @MainActor in progress(p) } }
        }.value
        if cancelled { throw CancellationError() }
        if settings.equirectangular { try SphericalMetadata.inject(into: url) }
        progress(1)
        return url
    }

    private func timeRange() -> ClosedRange<Double> {
        let total = metadata?.totalDuration ?? Double(recording.segments.count) * 120
        switch range {
        case .whole:
            return 0...max(total, 0.1)
        case .aroundTrigger(let before, let after):
            guard let t = metadata?.triggerTime else { return 0...max(total, 0.1) }
            return max(0, t - before)...min(total, t + after)
        case .custom(let s, let e):
            let start = max(0, min(s, total))
            return start...max(start + 0.1, min(e, total))
        }
    }

    private func fileName() -> String {
        let stamp = FloatingTime.formatter("yyyy-MM-dd HHmmss").string(from: recording.floatingStart)
        switch kind {
        case .sphere360: return "Halo \(stamp) 360.mp4"
        case .view(_, let bird, _): return "Halo \(stamp) \(bird ? "top view" : "360 view").mp4"
        }
    }
}

/// The frame-by-frame work, off the main thread.
private struct Job: @unchecked Sendable {
    let recording: Recording
    let metadata: RecordingMetadata?
    let settings: SurroundSettings
    /// Measure the scenery distance from the video as it goes, like the live view.
    let autoDistance: Bool
    let view: SphereViewState
    let orbit: Bool
    let vehicle: CGImage?
    let size: CGSize
    let range: ClosedRange<Double>
    let overlay: Bool
    let isCancelled: @Sendable () -> Bool

    static let fps: Int32 = 30

    func run(to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let renderer = SphereRenderer(device: device) else {
            throw ClipExporter.Failure(message: "This device can't render the 360° view.")
        }
        var cacheRef: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cacheRef)
        guard let cache = cacheRef else { throw ClipExporter.Failure(message: "Couldn't set up video rendering.") }

        // Writer
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let bitrate = settings.equirectangular ? 28_000_000 : 14_000_000
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ClipExporter.Failure(message: "Couldn't start writing.") }
        writer.startSession(atSourceTime: .zero)

        // Render target (then copied into the writer's buffer).
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width),
                                                          height: Int(size.height), mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .private
        guard let target = device.makeTexture(descriptor: td) else { throw ClipExporter.Failure(message: "Out of video memory.") }

        let ci = CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        let painter = ExportOverlay()
        let subtitle = ExportOverlay.subtitle(for: recording, metadata: metadata)
        let durations = metadata?.segmentDurations ?? []
        let totalFrames = max(1, Int((range.upperBound - range.lowerBound) * Double(Self.fps)))
        var frameIndex = 0
        var lastFrames: [CameraPosition: CVPixelBuffer] = [:]
        let smoother = SceneryDistanceSmoother(fallback: settings.groundRadius)

        var segStart = 0.0
        for (i, segment) in recording.segments.enumerated() {
            let segLength = i < durations.count && durations[i] > 0 ? durations[i] : 120
            defer { segStart += segLength }
            // The part of this segment inside the export range.
            let from = max(range.lowerBound, segStart), to = min(range.upperBound, segStart + segLength)
            guard to > from else { continue }

            var readers: [CameraPosition: (AVAssetReader, AVAssetReaderTrackOutput)] = [:]
            for cam in SphereRenderer.cameraOrder {
                guard let file = segment.files[cam] else { continue }
                let asset = AVURLAsset(url: file)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let reader = try AVAssetReader(asset: asset)
                reader.timeRange = CMTimeRange(start: CMTime(seconds: from - segStart, preferredTimescale: 600),
                                               end: CMTime(seconds: to - segStart, preferredTimescale: 600))
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ])
                out.alwaysCopiesSampleData = false
                reader.add(out)
                reader.startReading()
                readers[cam] = (reader, out)
            }
            guard !readers.isEmpty else { continue }

            let framesHere = Int((to - from) * Double(Self.fps))
            for _ in 0..<framesHere {
                if isCancelled() {
                    readers.values.forEach { $0.0.cancelReading() }
                    writer.cancelWriting()
                    return
                }
                // One frame from each camera, in step (all cameras record at 30 fps from the same start).
                var anyNew = false
                for (cam, (_, out)) in readers {
                    if let sample = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sample) {
                        lastFrames[cam] = pb
                        anyNew = true
                    }
                }
                if !anyNew { break }

                var textures: [CameraPosition: MTLTexture] = [:]
                var held: [CVMetalTexture] = []
                for (cam, pb) in lastFrames {
                    var tex: CVMetalTexture?
                    CVMetalTextureCacheCreateTextureFromImage(nil, cache, pb, nil, .bgra8Unorm,
                                                              CVPixelBufferGetWidth(pb), CVPixelBufferGetHeight(pb), 0, &tex)
                    if let tex, let t = CVMetalTextureGetTexture(tex) { textures[cam] = t; held.append(tex) }
                }

                let t = Double(frameIndex) / Double(Self.fps)
                var v = view
                if orbit { v.yaw = view.yaw + Float(t * 18) }   // a full circle every 20 s

                guard let pool = adaptor.pixelBufferPool else { throw ClipExporter.Failure(message: "Video writer isn't ready.") }
                var outBuffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outBuffer)
                guard let outBuffer else { throw ClipExporter.Failure(message: "Out of memory.") }

                // Render the stitched view, then copy it into the writer's buffer.
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = target
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                guard let cb = queue.makeCommandBuffer(), let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { continue }
                var frameSettings = settings
                if autoDistance {
                    if frameIndex % 30 == 0 {
                        let lumas = lastFrames.compactMapValues { LumaImage(pixelBuffer: $0) }
                        smoother.update(SceneryDistance.estimate(frames: lumas, profile: settings.profile,
                                                                 eyeHeight: settings.eyeHeight),
                                        fallback: settings.groundRadius, rate: frameIndex == 0 ? 1 : 0.35)
                    }
                    frameSettings.sceneryCorners = smoother.current
                }
                renderer.encode(into: enc, textures: textures, view: v, settings: frameSettings,
                                aspect: Float(size.width / size.height))
                enc.endEncoding()
                var outTex: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, outBuffer, nil, .bgra8Unorm,
                                                          Int(size.width), Int(size.height), 0, &outTex)
                if let outTex, let dst = CVMetalTextureGetTexture(outTex), let blit = cb.makeBlitCommandEncoder() {
                    blit.copy(from: target, to: dst)
                    blit.endEncoding()
                }
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    cb.addCompletedHandler { _ in done.resume() }
                    cb.commit()
                }
                _ = held

                // Flat views: the vehicle drawing (Top view) and the date / time / location bar.
                if overlay || vehicle != nil {
                    var image = CIImage(cvPixelBuffer: outBuffer)
                    if let vehicle, settings.birdsEye {
                        image = placedVehicle(vehicle, yaw: v.yaw, view: v).composited(over: image)
                    }
                    if overlay {
                        let now = recording.floatingStart.addingTimeInterval(range.lowerBound + t)
                        image = painter.bar(size: size, height: 56, now: now, subtitle: subtitle, translucent: true)
                            .composited(over: image)
                    }
                    ci.render(image, to: outBuffer, bounds: CGRect(origin: .zero, size: size), colorSpace: CGColorSpaceCreateDeviceRGB())
                }

                while !input.isReadyForMoreMediaData {
                    if isCancelled() { writer.cancelWriting(); return }
                    try await Task.sleep(for: .milliseconds(5))
                }
                if !adaptor.append(outBuffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: Self.fps)) {
                    throw writer.error ?? ClipExporter.Failure(message: "Couldn't write a frame.")
                }
                frameIndex += 1
                if frameIndex % 10 == 0 { progress(min(0.99, Double(frameIndex) / Double(totalFrames))) }
            }
            readers.values.forEach { $0.0.cancelReading() }
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw writer.error ?? ClipExporter.Failure(message: "The export didn't finish.")
        }
        if frameIndex == 0 { throw ClipExporter.Failure(message: "Couldn't read the video files for this clip.") }
    }

    /// The vehicle drawing placed over its footprint, like the live Top view (CoreImage: origin bottom-left).
    private func placedVehicle(_ cg: CGImage, yaw: Float, view: SphereViewState) -> CIImage {
        let p = settings.profile
        let s = size.height / (2 * CGFloat(view.birdsEyeHalfExtent))
        let a = Double(yaw) * .pi / 180
        let cx = CGFloat((p.bodyMin.x + p.bodyMax.x) / 2), cz = CGFloat((p.bodyMin.z + p.bodyMax.z) / 2)
        let gx = cx * CGFloat(cos(a)) - cz * CGFloat(sin(a))
        let gy = cx * CGFloat(sin(a)) + cz * CGFloat(cos(a))
        let img = CIImage(cgImage: cg)
        let w = img.extent.width, h = img.extent.height
        // Centre on the origin, turn (counter-clockwise on screen for positive yaw), then move into place.
        return img
            .transformed(by: CGAffineTransform(translationX: -w / 2, y: -h / 2))
            .transformed(by: CGAffineTransform(rotationAngle: CGFloat(a)))
            .transformed(by: CGAffineTransform(translationX: size.width / 2 + gx * s, y: size.height / 2 + gy * s))
    }
}
