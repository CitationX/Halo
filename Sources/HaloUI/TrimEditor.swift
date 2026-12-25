import AVFoundation
import HaloCore
import SwiftUI

/// Interactive trim for exports: a video preview above a strip of frames with a draggable start and end.
/// Dragging either end shows that exact frame; play runs just the selected part, then stops.
struct TrimEditor: View {
    let recording: Recording
    /// The cameras the preview shows: the one being exported, or all of them (2 × 2) for all-camera
    /// and 360° exports. The first is used for the filmstrip.
    let cameras: [CameraPosition]
    let total: Double
    @Binding var start: Double
    @Binding var end: Double

    @StateObject private var preview = TrimPreview()
    @State private var frames: [CGImage] = []
    @State private var dragging: Handle?
    /// Where on the handle the finger landed, so the handle doesn't jump under it.
    @State private var grabOffset: CGFloat = 0

    private enum Handle { case start, end }
    private static let minLength = 1.0
    private static let frameCount = 10

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                if cameras.count > 1 {
                    Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                        ForEach(Array(stride(from: 0, to: cameras.count, by: 2)), id: \.self) { i in
                            GridRow {
                                tile(cameras[i])
                                if i + 1 < cameras.count { tile(cameras[i + 1]) } else { Color.black.aspectRatio(5.0 / 4.0, contentMode: .fit) }
                            }
                        }
                    }
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .frame(maxHeight: 320)
                } else if let cam = cameras.first {
                    tile(cam)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxHeight: 260)
                }
                if let dragging {
                    Text(dragging == .end ? "End" : "Start")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.haloAmber, in: Capsule())
                        .foregroundStyle(.black)
                        .padding(6)
                }
            }
            .frame(maxWidth: .infinity)

            strip
                .frame(height: 52)

            HStack(spacing: 12) {
                Button {
                    preview.togglePlay(from: start, to: end)
                } label: {
                    Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderedProminent).tint(.haloAmber)
                .accessibilityLabel(preview.isPlaying ? "Pause" : "Play selection")
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(clock(start)) – \(clock(end))").font(.caption.monospacedDigit())
                    Text(Format.duration(end - start)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .task(id: cameras) {
            await preview.load(recording, cameras: cameras)
            preview.show(start)
            frames = await preview.frames(count: Self.frameCount, total: total)
        }
        .onDisappear { preview.stop() }
        .onChange(of: start) { _, v in if dragging == nil && !preview.isPlaying { preview.show(v) } }
    }

    // MARK: Filmstrip with handles

    private var strip: some View {
        GeometryReader { g in
            let w = g.size.width
            let handleW: CGFloat = 14
            let x0 = CGFloat(start / total) * w
            let x1 = CGFloat(end / total) * w
            ZStack(alignment: .leading) {
                // Frames across the whole clip.
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(decorative: frames[i], scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: w / CGFloat(max(frames.count, 1)), height: g.size.height)
                            .clipped()
                    }
                }
                .frame(width: w, height: g.size.height, alignment: .leading)
                .background(Color.gray.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                // Dim what's left out.
                Color.black.opacity(0.55).frame(width: max(0, x0), height: g.size.height)
                Color.black.opacity(0.55).frame(width: max(0, w - x1), height: g.size.height).offset(x: x1)

                // Selection frame.
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.haloAmber, lineWidth: 3)
                    .frame(width: max(handleW * 2, x1 - x0 + handleW * 2), height: g.size.height)
                    .offset(x: x0 - handleW)
                    .allowsHitTesting(false)

                // Playhead while playing.
                if preview.isPlaying {
                    Rectangle().fill(.white)
                        .frame(width: 2, height: g.size.height + 6)
                        .offset(x: CGFloat(preview.time / total) * w - 1)
                        .allowsHitTesting(false)
                }

                handle(.start, x: x0 - handleW, width: handleW, height: g.size.height, stripWidth: w)
                handle(.end, x: x1, width: handleW, height: g.size.height, stripWidth: w)
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: "trimStrip")
        }
        .padding(.horizontal, 14)
    }

    private func handle(_ which: Handle, x: CGFloat, width: CGFloat, height: CGFloat, stripWidth: CGFloat) -> some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: which == .start ? 6 : 0, bottomLeadingRadius: which == .start ? 6 : 0,
                                   bottomTrailingRadius: which == .end ? 6 : 0, topTrailingRadius: which == .end ? 6 : 0)
                .fill(Color.haloAmber)
            Image(systemName: which == .start ? "chevron.compact.left" : "chevron.compact.right")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.black.opacity(0.7))
        }
        .frame(width: width, height: height)
        // A wider invisible area makes the handle easy to grab with a finger.
        .contentShape(Rectangle().inset(by: -14))
        .offset(x: x)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("trimStrip"))
                .onChanged { value in
                    // The edge this handle stands for: the start handle's right side, the end handle's left.
                    let edge = CGFloat((which == .start ? start : end) / total) * stripWidth
                    if dragging == nil {
                        dragging = which
                        grabOffset = value.startLocation.x - edge
                        preview.pause()
                    }
                    let px = value.location.x - grabOffset
                    let t = min(max(Double(px / stripWidth) * total, 0), total)
                    if which == .start {
                        start = min((t * 2).rounded() / 2, end - Self.minLength)
                        start = max(0, start)
                        preview.scrub(to: start)
                    } else {
                        end = max((t * 2).rounded() / 2, start + Self.minLength)
                        end = min(total, end)
                        preview.scrub(to: end)
                    }
                }
                .onEnded { _ in dragging = nil }
        )
        .sensoryFeedback(.selection, trigger: which == .start ? start : end)
        .accessibilityElement()
        .accessibilityLabel(which == .start ? "Start" : "End")
        .accessibilityValue(clock(which == .start ? start : end))
        .accessibilityAdjustableAction { dir in
            let step = dir == .increment ? 0.5 : -0.5
            if which == .start { start = min(max(0, start + step), end - Self.minLength); preview.show(start) }
            else { end = max(min(total, end + step), start + Self.minLength); preview.show(end) }
        }
    }

    private func tile(_ cam: CameraPosition) -> some View {
        PlayerLayerView(player: preview.players[cam])
            .aspectRatio(5.0 / 4.0, contentMode: .fit)
            .overlay(alignment: .bottomLeading) {
                Text(cam.displayName)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(4)
            }
    }

    private func clock(_ t: Double) -> String { Format.clock(recording.floatingStart.addingTimeInterval(t)) }
}

/// Players for the trim preview, one per camera, kept in step for scrubbing and playback.
@MainActor
final class TrimPreview: ObservableObject {
    @Published private(set) var players: [CameraPosition: AVPlayer] = [:]
    @Published var isPlaying = false
    @Published var time = 0.0
    /// The first camera's composition, for the filmstrip.
    private var stripComposition: AVComposition?
    /// The compositions only point at their source files: keep them alive while in use.
    private var sourceAssets: [AVURLAsset] = []
    private var observer: (player: AVPlayer, token: Any)?
    private var stopAt = 0.0
    // Scrubbing: one round of seeks at a time; the newest request waits its turn.
    private var seeksInFlight = 0
    private var pendingSeek: Double?

    func load(_ recording: Recording, cameras: [CameraPosition]) async {
        stop()
        sourceAssets = []
        var comps: [CameraPosition: (AVMutableComposition, AVMutableCompositionTrack)] = [:]
        for cam in cameras {
            let comp = AVMutableComposition()
            if let track = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                comps[cam] = (comp, track)
            }
        }
        // Segments end to end; a camera missing from a segment gets a gap, so all cameras stay aligned.
        var cursor = CMTime.zero
        for segment in recording.segments {
            var tracks: [CameraPosition: (AVAssetTrack, CMTimeRange)] = [:]
            var segDuration = CMTime.zero
            for (cam, url) in segment.files {
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                sourceAssets.append(asset)
                guard let t = try? await asset.loadTracks(withMediaType: .video).first,
                      let r = try? await t.load(.timeRange) else { continue }
                segDuration = max(segDuration, r.duration)
                tracks[cam] = (t, r)
            }
            guard segDuration > .zero else { continue }
            for (cam, (_, track)) in comps {
                var inserted = CMTime.zero
                if let (t, r) = tracks[cam] {
                    if (try? track.insertTimeRange(r, of: t, at: cursor)) != nil { inserted = r.duration }
                    if inserted > .zero, let tf = try? await t.load(.preferredTransform) { track.preferredTransform = tf }
                }
                if inserted < segDuration {
                    track.insertEmptyTimeRange(CMTimeRange(start: cursor + inserted, duration: segDuration - inserted))
                }
            }
            cursor = cursor + segDuration
        }
        var made: [CameraPosition: AVPlayer] = [:]
        for cam in cameras {
            guard let (comp, _) = comps[cam] else { continue }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: comp))
            p.automaticallyWaitsToMinimizeStalling = false
            p.isMuted = true
            made[cam] = p
        }
        stripComposition = cameras.first.flatMap { comps[$0]?.0 }
        players = made
        // A seek before an item is ready shows nothing: wait for them (a few seconds at most).
        for _ in 0..<100 where made.values.contains(where: { $0.currentItem?.status != .readyToPlay }) {
            if made.values.contains(where: { $0.currentItem?.status == .failed }) { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        if let lead = cameras.first.flatMap({ made[$0] }) {
            let token = lead.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, self.isPlaying else { return }
                    self.time = t.seconds
                    if t.seconds >= self.stopAt { self.pause(); self.show(self.stopAt) }
                }
            }
            observer = (lead, token)
        }
    }

    /// Frames spread across the clip (first camera), for the filmstrip.
    func frames(count: Int, total: Double) async -> [CGImage] {
        guard let stripComposition else { return [] }
        let gen = AVAssetImageGenerator(asset: stripComposition)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 128)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var out: [CGImage] = []
        for i in 0..<count {
            let t = (Double(i) + 0.5) / Double(count) * total
            if let (img, _) = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) { out.append(img) }
        }
        return out
    }

    /// Exact frame on every camera, for a handle being dragged. Coalesces seeks so the pictures keep up.
    func scrub(to seconds: Double) {
        if seeksInFlight > 0 { pendingSeek = seconds; return }
        let all = Array(players.values)
        guard !all.isEmpty else { return }
        seeksInFlight = all.count
        let t = CMTime(seconds: seconds, preferredTimescale: 600)
        for p in all {
            p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.seeksInFlight -= 1
                    if self.seeksInFlight == 0, let next = self.pendingSeek { self.pendingSeek = nil; self.scrub(to: next) }
                }
            }
        }
    }

    func show(_ seconds: Double) { time = seconds; scrub(to: seconds) }

    func togglePlay(from start: Double, to end: Double) {
        if isPlaying { pause(); return }
        stopAt = end
        // Resume where it paused if that's inside the selection; otherwise from the start.
        let from = (time > start + 0.05 && time < end - 0.1) ? time : start
        time = from
        isPlaying = true
        let t = CMTime(seconds: from, preferredTimescale: 600)
        let all = Array(players.values)
        var left = all.count
        for p in all {
            p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    left -= 1
                    guard left == 0, let self, self.isPlaying else { return }
                    // Start every camera at the same instant so they stay in step.
                    let at = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(value: 1, timescale: 20)
                    for p in all { p.setRate(1, time: t, atHostTime: at) }
                }
            }
        }
    }

    func pause() {
        for p in players.values { p.pause() }
        isPlaying = false
    }

    func stop() {
        pause()
        if let observer { observer.player.removeTimeObserver(observer.token) }
        observer = nil
    }
}
