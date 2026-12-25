import AVFoundation
import CoreImage
import Foundation
import Vision

// Blurs people, faces and readable text (signs, business names, licence plates) in a video, for the
// sample clips shipped inside Halo. Uses Apple's on-device Vision framework; nothing is uploaded.
// Detections are padded and held for a few frames, so a person or sign stays covered between hits.
//
// Usage: ggprivacy <in.mp4> <out.mov> [start seconds] [duration seconds]

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: ggprivacy <in.mp4> <out.mov> [start] [duration]")
    exit(1)
}
let input = URL(fileURLWithPath: args[1])
let output = URL(fileURLWithPath: args[2])
let start = args.count > 3 ? Double(args[3]) ?? 0 : 0
let duration = args.count > 4 ? Double(args[4]) ?? .infinity : .infinity

/// A region to blur, in normalised image coordinates (origin bottom-left, like Vision and CoreImage).
struct Box { var rect: CGRect; var framesLeft: Int }

func pad(_ r: CGRect, _ f: CGFloat) -> CGRect {
    r.insetBy(dx: -r.width * f, dy: -r.height * f).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
}

/// The whole frame, plus six overlapping sections looked at closer: people near the edge of a fisheye
/// image are small and bent, and Vision misses them at full-frame scale.
let regions: [CGRect] = [CGRect(x: 0, y: 0, width: 1, height: 1)] + [0.0, 0.3, 0.6].flatMap { x in
    [0.0, 0.45].map { y in CGRect(x: x, y: y, width: 0.4, height: 0.55) }
}

func detect(_ pb: CVPixelBuffer) -> [CGRect] {
    let handler = VNImageRequestHandler(cvPixelBuffer: pb, options: [:])
    var out: [CGRect] = []
    for roi in regions {
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let faces = VNDetectFaceRectanglesRequest()
        for r in [people, faces] as [VNImageBasedRequest] { r.regionOfInterest = roi }
        try? handler.perform([people, faces])
        // Results are relative to the region: map them back to the whole frame.
        let toFrame = { (b: CGRect) in CGRect(x: roi.minX + b.minX * roi.width, y: roi.minY + b.minY * roi.height,
                                              width: b.width * roi.width, height: b.height * roi.height) }
        out += (people.results ?? []).filter { $0.confidence > 0.2 }.map { pad(toFrame($0.boundingBox), 0.3) }
        out += (faces.results ?? []).map { pad(toFrame($0.boundingBox), 0.6) }
    }
    return out
}

let textContext = CIContext()

/// Text (signs, business names, licence plates). Vision only finds small, fisheye-curved lettering on an
/// enlarged picture, so: the whole frame at 2x, and each section at 3x.
func textBoxes(_ pb: CVPixelBuffer) -> [CGRect] {
    let full = CIImage(cvPixelBuffer: pb)
    let W = full.extent.width, H = full.extent.height
    var out: [CGRect] = []
    for (roi, scale) in [(regions[0], CGFloat(2))] + regions.dropFirst().map({ ($0, CGFloat(3)) }) {
        let px = CGRect(x: roi.minX * W, y: roi.minY * H, width: roi.width * W, height: roi.height * H)
        let crop = full.cropped(to: px)
            .transformed(by: CGAffineTransform(translationX: -px.minX, y: -px.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let img = textContext.createCGImage(crop, from: crop.extent) else { continue }
        let det = VNDetectTextRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img).perform([det])
        out += (det.results ?? []).map { b in
            pad(CGRect(x: roi.minX + b.boundingBox.minX * roi.width, y: roi.minY + b.boundingBox.minY * roi.height,
                       width: b.boundingBox.width * roi.width, height: b.boundingBox.height * roi.height), 0.5)
        }
    }
    return out
}

/// Every pixel that looks like part of a person (any pose), as a mask the size of the frame, enlarged a little.
func personMask(_ pb: CVPixelBuffer, extent: CGRect) -> CIImage? {
    let seg = VNGeneratePersonSegmentationRequest()
    seg.qualityLevel = .balanced
    try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([seg])
    guard let m = seg.results?.first?.pixelBuffer else { return nil }
    let mask = CIImage(cvPixelBuffer: m)
    let scaled = mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width,
                                                       y: extent.height / mask.extent.height))
    let result = scaled
        .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 18])
        .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.35])
        .cropped(to: extent)
    // A mask covering a large part of the picture is the model mistaking road or buildings for people:
    // ignore it (the person boxes still apply).
    let avg = result.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)])
    var px = [UInt8](repeating: 0, count: 4)
    maskContext.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
    return Double(px[0]) / 255 > 0.12 ? nil : result
}

let maskContext = CIContext()

func run() async throws {
    let asset = AVURLAsset(url: input)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw NSError(domain: "no video", code: 1) }
    let size = try await track.load(.naturalSize)
    let reader = try AVAssetReader(asset: asset)
    let end = duration.isFinite ? CMTime(seconds: start + duration, preferredTimescale: 600) : .positiveInfinity
    reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: end)
    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(out)

    try? FileManager.default.removeItem(at: output)
    let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
    let w = Int(size.width), h = Int(size.height)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000],
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
    ])
    writer.add(input)
    reader.startReading()
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)

    let ci = CIContext()
    var boxes: [Box] = []
    var frame = 0, covered = 0
    let startTime = CMTime(seconds: start, preferredTimescale: 600)
    while let sample = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sample) {
        let pts = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), startTime)
        // Look at every frame; hold each find for 15 frames so nothing flickers into view between hits.
        boxes += detect(pb).map { Box(rect: $0, framesLeft: 15) }
        if frame % 2 == 0 { boxes += textBoxes(pb).map { Box(rect: $0, framesLeft: 20) } }
        let extentAll = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))
        let segMask = personMask(pb, extent: extentAll)
        boxes = boxes.compactMap { b in b.framesLeft > 0 ? Box(rect: b.rect, framesLeft: b.framesLeft - 1) : nil }

        var target = pb
        if !boxes.isEmpty || segMask != nil, let pool = adaptor.pixelBufferPool {
            covered += 1
            let image = CIImage(cvPixelBuffer: pb)
            let extent = image.extent
            // Strong blur: pixellate, then smooth, so faces and letters can't be recovered.
            let hidden = image.clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: max(extent.width / 60, 12)])
                .applyingGaussianBlur(sigma: 18)
                .cropped(to: extent)
            var mask = segMask ?? CIImage(color: .black).cropped(to: extent)
            for b in boxes {
                let r = CGRect(x: b.rect.minX * extent.width, y: b.rect.minY * extent.height,
                               width: b.rect.width * extent.width, height: b.rect.height * extent.height)
                mask = CIImage(color: .white).cropped(to: r).composited(over: mask)
            }
            mask = mask.cropped(to: extent)
            let result = hidden.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask,
            ])
            var outPB: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outPB)
            if let outPB {
                ci.render(result, to: outPB)
                target = outPB
            }
        }
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        adaptor.append(target, withPresentationTime: pts)
        frame += 1
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? NSError(domain: "write failed", code: 2) }
    print("\(output.lastPathComponent): \(frame) frames, blurred something in \(covered)")
}

let done = DispatchSemaphore(value: 0)
Task {
    do { try await run() } catch { print("ggprivacy failed: \(error)"); exit(2) }
    done.signal()
}
done.wait()
